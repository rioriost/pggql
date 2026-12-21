# Frama-C WP contracts for graph storage, numeric tokens and client diagnostics

The verification units include the production implementations directly.
[`adjacency_varint_wp.c`](adjacency_varint_wp.c) covers
[`adjacency_varint.h`](../../src/adjacency_varint.h) used by `src/adjacency.c`.
[`query_wp.c`](query_wp.c) covers [`record_layout.h`](../../src/record_layout.h),
[`property_bytes.h`](../../src/property_bytes.h),
[`property_map.h`](../../src/property_map.h)
and [`exact_scalar.h`](../../src/exact_scalar.h) used by the record codec.
The contracts and loop annotations live alongside the code. All units
build without PostgreSQL headers. The query unit supplies local type and allocator adapters.

## Run

With [Frama-C](https://www.frama-c.com/) and Z3 installed, register Z3 with
Frama-C's bundled or installed Why3 (`why3 config detect`), then run from the
repository root.

```sh
make test-frama-c
```

The default C machine model is `x86_64`. For Apple Silicon use
`make test-frama-c FRAMA_C_MACHDEP=macos_arm`. Set `FRAMA_C` to the executable
path if it is not on `PATH`. This target is independent of the regular build
and `make test-formal`.

The [descriptor compaction scan](../../src/query/rank_compaction.h)
returns the number of adjacent runs in the original canonical sequence.
The layout model supplies an initialized contiguous list and the
comparator's equality relation on immutable descriptors. The rank measure
is supplied for this scan through its local contract. Its zero base and
increment condition range over the input prefix. The proof
tracks the last retained key and checks that a retained slot receives
the current original descriptor. The Lean model and cross-language
checks cover the sequence of retained representatives.

With Debian bookworm, Frama-C 25.0-beta (Manganese), Why3 1.5.1, Z3 4.8.12,
and the default model, **13,931 of 13,931 proof obligations were discharged**
across 659 compiled functions with local contracts. PostgreSQL 18 has
2,941 compiled definitions and PostgreSQL 19 has 2,947. The local contracts
cover 22.4073% and 22.3617% of those definitions, respectively.
The [status lookup](../../src/query/status.c) proves the table length
and the first matching index for any array of that length, including
duplicate or absent codes. SQL tests check the deployed descriptions.
The [plan argument append](../../src/query/plan_argument_slots.h) returns
the one-based position of the supplied carrier OID, Datum and NULL marker.
It preserves every earlier position in the three arrays. The caller supplies
a growable plan with its own allocated arrays and available capacity.
Initial allocation, growth and delegation to a parent plan are outside
this contract.
The [read-side storage descriptor](../../src/query/query_graph_storage.h)
derives the typed-property and edge-direction flags from one of the
four supported formats. The current native format sets the graph OID
from the resolved metadata relation. Older formats keep the input OID.
All formats preserve the logical name, physical schema and authorization
role. The model supplies successful storage and catalog lookups.
The [direct projection binding](../../src/query/direct_projection_binding_type.h)
uses the evaluation record's bound name to retrieve its descriptor.
On a hit it returns the same descriptor pointer for the caller to
publish under the RETURN alias. The lookup contract supplies a readable
closed row with uniquely ordered field names when a closed row is present.
The [unit RETURN transition](../../src/query/result_checks.h) computes
the final grouping mode and flags after applying the existing RETURN
policy. Under that policy an implicit group becomes a unit aggregate.
The plan reports grouping from the resulting mode. Explicit grouping and
earlier unit-aggregate choices retain their state.
The [existing MATCH field refinement](../../src/query/match_column_refinement.h)
retains an optional occurrence's type pointer. A mandatory occurrence of
the same NODE or EDGE family can replace a nullable descriptor with its
material variant. The model supplies a prefix-owned field and a separate
allocated descriptor for that variant.
The string suffix check allows an empty suffix in strict mode and
only U+0020 bytes in space-truncation mode. The caller supplies the
character boundary. A nested frame cannot publish an outcome that
loses or replaces a previously recorded warning.
The unit child input check excludes inherited table fields, order and
column preferences. The Boolean comparator orders false before true
for non-null operands across stored and decoded representations.
The scalar DISTINCT domain check treats a null as unconstrained.
A matching container tag still requires checks on nested values.
The constructor check identifies nonempty request constructors.
The proof does not cover SQL generation or execution.
The program must be current before publication. Restoring a saved
caller does not inspect the abandoned child. Other local contracts
cover the packed sort slot and the form of an element predicate operand.
Two additional contracts cover merging known sort families and
testing which predicates can consume a union.
Additional contracts cover conditional result positions, retention of
sort names and the decision to evaluate repeated aggregate keys separately.
The binding visibility contract excludes the private prefix, which
the source identifier validator rejects even before a non-ASCII suffix.
A separate predicate recognizes terminal aggregate keys.
Two further contracts specify the eligibility of DISTINCT grouping
columns for ORDER BY and the name retained after LET substitution.
Seven more contracts cover selection of condition descriptions by index,
the first matching property alias or SQL type, label validity including
the ASCII case, graph table visibility and two result paging decisions.
The three wrappers passing actual tables count toward the denominator only.
Server tests check the actual 30 aliases, 13 OIDs and diagnostic text.
Eight further contracts cover projection collation, path budget checks
and charging, request dispatch, catalog claims, warnings and completion.
The budget contracts assume normal return. PostgreSQL interrupts and
nonlocal transfers remain outside the model.
Additional contracts cover union member lookup, length propagation,
numeric precedence, assignment and list decisions before recursion, and
the consistency of intermediate working types. The contracts for single
steps do not establish recursive assignment correctness.
The table constructor preserves a closed material row and sets the
reference nullability independently. The root input and unit working
types use separate typed storage for the row and the table. Field and
label lookup contracts assume the specified list model, key ordering
and valid elements. They do not prove the implementation of PostgreSQL
lists, string comparison, allocation, or arbitrary label inclusion.
The label and endpoint checks use ordered lists of canonical names.
The DDL sequence contract covers the choice of open graph commands.
The [property checks](../../src/query/property_shape.h) scan sorted fields
once. Each required name must occur in the candidate. A required value
can satisfy a nullable constraint of the same type. The comparison uses
a copy with only its outer nullability adjusted. The proof assumes
canonical name positions, a first mismatch index (the field count if
all match), and the contract of the recursive type comparator.
The [endpoint refinement check](../../src/query/edge_implication.h)
accepts an unrestricted destination. For a resolved destination it
requires a resolved source that contains every required label and
satisfies the property constraints. An empty declared shape still
counts as resolved. These results assume the same ordered labels and
property comparison contracts. The edge contracts check when a key triggers
the implication, matching direction, the shared-key comparison, and
the property and endpoint requirements for different keys. Reversed
endpoints can satisfy an undirected edge. Key inference and resolution
of the endpoint declarations are outside these local contracts.
The target allows Z3 up to 90 seconds per goal. The nested frame and
catalog contracts previously approached the 30-second limit. The full run used a 10 GiB guest. At 4 GiB,
several UTF-8 obligations timed out under memory pressure. Unknown proof obligations,
including timeouts, fail the target.
The goal count can depend on the tool versions.

The inventory requires a distinct valid result for every obligation
in the WP summary. A missing or duplicated safety check invalidates
the report even if the postconditions and summary are present.

## Identifier validation

[The identifier checks](../../src/labels.h) prove the length cutoff relative
to the server's character count, the excluded category set, and the exact
control-byte test on ASCII input. The scan checks the remaining length
before decoding a multibyte character. [The adapters](labels_wp.c) assume
valid server encoding and abstract PostgreSQL's character width, decoding,
count and category routines. The proof does not verify those routines or
validate arbitrary byte sequences. The working type tests exercise the
server with 1–4 byte characters and truncated buffers.

## Planner predicates

The seven additional predicates distinguish status codes for binding
and overlap errors, locate node and edge names in a pattern, identify
row scalar tests, select the owning graph for a path operand, decide
which update projections require witnesses and choose the row guard
for nullable set functions. They assume initialized plan fields and
valid pattern arrays. The tests also exercise the server error codes.

[The planner predicates](../../src/query/plan_domain.h) cover 88 decisions
about typed updates and groups, expression scope, numeric and datetime
carriers, EXISTS, ORDER BY, DISTINCT, group inputs, path lengths,
dispatch, mutation targets, inserts, local bindings, staging, fixed
projection masks, literal slots, binding names, type error codes and
the policy for unit RETURN groups. The program input limit assumes
PostgreSQL's MaxTupleAttributeNumber of 1664. The fixed mapping from
label and property flags to bits 1 and 2 is checked for all four cases. The contracts assume readable
objects and valid child pointers where required. For example, the timestamp
rule checks that adding an interval commutes at the type level and that
subtracting it preserves the timestamp carrier. The tests use real server
OIDs. Plan generation and evaluation are outside the proofs.

## Parser predicates

[The parser predicates](../../src/query/parse_domain.h) classify tokens,
label filters, value expression primaries and scalar expression contexts.
The 31 contracts cover path prefixes, simplified path factor starts,
edge and subpath quantifiers, outer aggregates, capture of literals
and the precedence of scalar operators. They describe the accepted sets
and how flags and nesting affect arithmetic, EXISTS and aggregate inputs. They assume valid input
structures, including a readable reference for a reference expression.
They do not establish that the lexer, parser state transitions or the
accepted grammar agree with ISO GQL.

The [keyword checks](../../src/query/token_checks.h) require an
identifier token before the case-insensitive comparison. WP checks path
modes, page and update clauses, session commands, graph DDL and type
labels. For a page followed by MATCH or OPTIONAL, request syntax permits
a quantified or selective input. A page feeding RETURN still requires a
fixed input without path selection.
The linear query check also recognizes a block and the clause keywords.
The OPTIONAL prefix check tracks the matching closing delimiter and
requires MATCH or OPTIONAL at the start of either supported wrapper.
The LABELED test records whether IS was followed by NOT.

The [token adapter](token_model.h) supplies PostgreSQL case comparisons
and scanner observations under fixed session settings. Each cursor and
path mode determine the next token upon normal return. The lookahead
and token-consumption contracts cover ordinary parsing with the
feature-flag sink absent. Malformed tokens and separators may terminate
the operation through the error handler.


[Record width](../../src/query/record_width.h) checks the IL015 bound
on the sum of two field counts without overflowing signed arithmetic.
The proof assumes the caller has already removed overlapping names.
The SQL suite separately tests replacement at capacity and the rejection
of an additional field.

## Path counts

[The count helpers](../../src/query/count_domain.h) compute the sum of
two prefix counts or the product of a partial count and a degree. They
preserve exact values through INT64_MAX and use 2^63 to represent any
larger count. A subsequent factor of zero gives zero even after that
limit is reached. The proofs assume partial counts in [0, 2^63].
They do not verify the scan, the multiplicity of edges or the optimizer's
choice of plan. The SQL regression exercises both a missing suffix and
an overflowing completed count.

## Literal and nullable descriptors

[The table literal constructor](../../src/query/table_literal_field.h)
selects the value family, outer nullability, scale and default bounds.
Its contract assumes fresh zeroed bounds and the decoded exact numeric
scale supplied by PostgreSQL.

[The descriptor copy](../../src/query/descriptor_constructors.h)
preserves the type family, bounds, scale, length and references to
nested components when changing outer nullability. A closed union's
recursive member updates are handled separately by the caller.

For [closed unions](../../src/query/variant_members.h), the member
fold preserves length and applies the requested nullability at each
original position. The proof uses a fixed but arbitrary index.
The [member adapter](variant_members_model.h) represents each direct
member conversion by a stable observation at that position. It assumes
the input is normalized and direct alternatives are static types.
A member record or list shares its unchanged descendants. The
PostgreSQL allocation and list operations are abstracted. The tests
exercise the production wrapper and constructed members directly.

The [static partition scan](../../src/query/static_type_summary.h)
rejects a prefix without a common family. For an accepted input the
result gives the exact family and scale folds and records whether
any descriptor is nullable. The fold keeps an unspecified scale
after it has encountered one. The
[adapter](static_summary_model.h) observes one stable answer to
the recursive reference comparison on each pair of descriptors.
The scan requires a nonempty list of readable descriptors with
stable length and ordering. It does not establish the recursive
reference comparison, construct the result descriptor, or form
static partitions from dynamic types.

[Descriptor child comparison](../../src/query/descriptor_children.h)
chooses the first nonzero comparison in the order element, source,
target. The mode supplied by the caller applies to each pair. This
checks the combination of child results used by both precedence and
canonical identity. The [adapter](descriptor_children_model.h) assumes
one stable result per pair and mode. The recursive comparison inside
each child, stack limits, and the earlier label and field comparisons
are outside this contract.

## Runtime assignment nullability

The [runtime assignment check](../../src/query/assignment_check.h)
implements the nullability decision of §4.17.3 and §22.10 GR 4 a.
A null source is accepted unless the target is marked NOT NULL.
With a present source, the supplied compatibility result distinguishes
an absent compatible type from a failed reference constraint.
The [adapter](assignment_check_model.h) checks that the decision only
reads Boolean values from present argument slots. The proof assumes a
three-argument PostgreSQL call. SQL tests check the returned value and
SQLSTATE at the actual server entry point. Target selection, descriptor
construction, and conversion of present values are outside this contract.

The [assignment leaf interpreter](../../src/query/assignment_leaf.h)
checks the planner's encoded NULL and constraint statuses and skips the
scalar conversion for a NULL input. A visit that checks compatibility
only leaves the output slots intact. On an active write, the interpreter
records the tag and marks the slot empty until a converted value is
available. The leaf takes a read-only view of the interpreter metadata.
WP proves that it leaves the cursor, end and width intact. The four
candidate words and the remaining program are preserved when the
writable output slots are disjoint from their respective ranges.
The [conversion adapter](assignment_leaf_model.h) observes
the result of a normally completed scalar conversion for a well-formed
candidate. The proof assumes valid slots and does not verify the tree
parser, selection among alternatives or the scalar conversion itself.

[Assignment candidate validation](../../src/query/assignment_domain.h)
decodes one family and three bounds from four readable words. The
validator checks every component before conversion begins. WP verifies
the span and exact fields, acceptance at an arbitrary component index,
and the existence of an invalid component on rejection. The tree leaf
and its conversion adapter use the same four-word precondition. Datum
detoasting, scalar codecs, and conversion arithmetic remain separate.

[Assignment candidate traversal](../../src/query/assignment_scan.h)
visits the prevalidated candidate groups in order. Every visit receives
only a complete four-word slice. The scan returns as soon as a visit
succeeds and preserves the caller's error slot on that path. Exhaustion
produces a nonzero diagnostic. The proof observes the converter's
decision and returned frame, and assumes its writes are confined to
the trial state. It covers traversal and the selected prefix. It leaves
conversion validity, numeric caching and rounding to their own proofs.

[Assignment cursor checks](../../src/query/assignment_word.h) validate
leaf markers, output slot indices and encoded statuses. The slice reader
requires a cursor and end pointer within the same `int32` allocation
and a readable remaining window. It rejects a short window without
reading its contents or changing the cursor. A successful read hands
the leaf interpreter a complete slice and consumes exactly its length.
These contracts start with the window supplied by PostgreSQL and do
not prove the recursive walk, stack limit or scratch-array allocation.

[Assignment input preparation](../../src/query/assignment_inputs.h)
accepts one-dimensional input and program arrays with a NULL-free
program. It uses the program dimension to initialize the complete word
window and PostgreSQL's deconstruction result to initialize the input
width and slots. Their counts are independent of one another and of the
SQL lower bounds. The [array adapter](assignment_inputs_model.h)
assumes valid PostgreSQL arrays and observes successful deconstruction
for the input dimension. It does not verify the array layout,
deconstruction internals, or allocation.

The output-slot installer in the same header binds the three arrays
allocated by `pg_gql_assign_tree`. It preserves the program window,
cursor, width and input slots, and establishes the writable ranges and
distinct allocation bases in the interpreter state. These guarantees
assume that PostgreSQL supplies the three valid, independent allocations.
The recursive traversal still uses the cursor observer for leaf calls.

The site prologue rejects a nonpositive alternative count. The branch
prologue consumes the discarded-suffix flag whether the alternative is
active or skipped. Each successful one-word read preserves the remaining
program window and reduces its length by one. For the first child of a
branch, the site count, child count, and suffix flag account for three
words before traversal descends. These local contracts assume normal
return from PostgreSQL's stack check.

The [site traversal](../../src/query/assignment_site.h) preserves the
readable program window and reduces its remaining word count on each
normal return. Every recursive call starts with fewer remaining words
than its enclosing site and consumes at least one word before returning.
After a leaf marker it consumes three header words, with four additional
words for a scalar candidate, including NULL and skipped value visits.
The [WP unit](query_wp.c) observes the leaf's status and projects away
its output writes. It uses the same cursor and program-word relations
proved on the actual leaf. The recursive proof still assumes each leaf's
storage validity and separation, and uses the scalar conversion adapter.
PostgreSQL's actual stack bound remains outside these contracts.

The [candidate retry rules](../../src/query/assignment_retry.h) are
shared by the flat and recursive constructor executors. A failed
conversion permits checking later children for compatibility. A type
incompatibility excludes the entire candidate, even after another child
has failed to convert. Across candidates the first compatible
candidate's failure takes precedence over incompatibility and subsequent
failures. These contracts cover one decision or diagnostic update at a
time. The surrounding traversal, candidate ordering, and conversion
outcomes are supplied by the respective callers.

## JSONB comparison classification

[The comparison classifier](../../src/query/jsonb_comparison.h) selects
Unknown for a JSON null, orders scalar pairs in the numeric, string or
Boolean domain, and routes container pairs only when the caller permits
them. A missing view represents a container. The model reuses the JSONB
type tags from the table-literal adapter and requires an initialized
tag only for a present view. The proof establishes the dispatch and the
memory safety of its tag reads. PostgreSQL's extraction, collation and
numeric comparison, recursive container equality, and parser rules are
outside this contract.

## Working types and byte counts

[Working types](../../src/query/working_types.h) checks input and output
defaults for unary sites, the effective column order and omitted results.
For linear reads the contracts check propagation of the input record,
table, order and preferred columns. Each MATCH has an omitted result,
including after multiple clauses are fused. A page has one result site
per original statement even when multiple sorts share a stage. On success
a separate initial page batch omits its result and preserves warnings.
RETURN itself has the empty type. Its enclosing primitive result statement
and the linear query have the type of the final working table. A composite expression
without a set operation returns the final working table. The inputs are
metadata and clause counts supplied by the planner. SQL tests check
the count before and after compacting a chain of 129 statements.
The [request guard](../../src/query/request_context.h) checks that
inactive, nested catalog and repeated completions cannot publish a new
status. It also checks declared result shapes against observed row counts
and isolates nested evaluations. The working type contracts cover closed
records, material rows and the input and output types of catalog statements.
The [byte helpers](../../src/query/character_domain.h) bound the
source window and determine the copy and padding counts. The proofs do
not cover the PostgreSQL memory allocator or delivery of client messages.

## Query planning

[Pattern membership](../../src/query/binding_checks.h) translates
relative bitmap positions to absolute pattern indices and checks
half-open ranges and MATCH clause boundaries. PostgreSQL supplies
membership and the next set bit of one immutable bitmap. The base and
all absolute indices must fit in a nonnegative signed integer.
Marking a scalar WHERE updates the query and the selected clause
while preserving the flags on other clauses.

The parser appends a subpath filter to its final node, preserving
any previous predicate as the left operand of AND.

The [input type checks](../../src/query/input_types.h) identify node,
edge, path and reference carriers. They cover grouping of numeric
types, comparison and string operand checks, the eligibility of
compiled references and constants, and fixed fields of EXISTS probes.
The planner stringifies each extension type name for the server.
The harness observes one arbitrary nonzero OID per name, a stable type kind
per OID and the existing array-type operation. It checks the local
decisions for those observations. Catalog lookup and the identity or
distinctness of installed OIDs are outside the model.

Element-valued MIN and MAX retain their typed input in the projection
test. COUNT does not satisfy that test. The checks on frame layouts
follow the existing readable alias chains and require an internal
projection of a property-scalar array. Constructor and binding name
comparisons use the same stable comparator as the record checks.
The flagger retains unsupported character dimensions separately.
The [declaration lookup](../../src/query/declaration_fields.h) checks
closed property records on nodes before searching edges. Each
canonical row must satisfy the existing field comparison order.
The [constructor lookup](../../src/query/field_inputs.h) also checks
the key and the table family of a named field.

The [character limits](../../src/query/character_assignment.h) use the
verified UTF-8 prefix reader for framed inputs. PostgreSQL supplies
the clipping boundary for database text. On normal return, a discarded
suffix must consist of spaces and truncation must be allowed.

The [parser checks](../../src/query/parse_capture.h) verify comparison
boundaries, filter limits, result and write budgets, and grouping of
scalar terms by expression context. They also cover type dimensions,
graph and table family conflicts and identifier matching. Counters must
have room for an increment. The flagger can leave oversized bounds
unchanged. The lower bound must fit an int when the upper bound fits.
The [expression checks](../../src/query/expression_checks.h) cover
SQL CASE run selection and the §14.12 first DISTINCT decision. The
verification harness traverses an immutable list of typed projections.
It models the SELECT grouping setting by an arbitrary Boolean and
covers both modes. Reading the PostgreSQL configuration variable
itself is outside this proof.

The [operand checks](../../src/query/property_checks.h) cover the numeric
and string guards, Boolean extraction, string character counts and
byte equality for cache key slices. The harness renames the Boolean
union member because its name is an ACSL keyword. Decoded payloads
must correspond to their tags.
The [record comparison](../../src/record_checks.h) covers equality
and the order of strict prefixes. For unequal common spans the byte
comparator's ordering is external.
The [program reader](../../src/query/property_program.h) checks compiled
operand boundaries, signed operand flags and widths, arithmetic spans,
constant columns, NULL slots, and the bounds and source of property keys.
The harness assumes the cursor movements, network byte order and
truncation behavior of PostgreSQL message primitives. It requires a
positive arithmetic step width and readable buffers and arrays of the
declared sizes. The guarantees apply to normal returns. Invalid
programs and type errors must leave the operation, with PostgreSQL
diagnostics and exception handling outside this proof.

The [capture checks](../../src/query/parse_capture.h) cover when EXISTS
records source spans, which additive CASE leaves are eligible for capture,
and when a quoted literal fits the remaining ASCII concatenation budget.
The decimal check accepts a nonempty numeric token containing up to 19
ASCII digits. The shorthand EXISTS check reports when MATCH clauses,
OPTIONAL, WHERE or node and edge predicates require an explicit result.
The byte comparisons cover exact operand and span equality. The harness
uses a read-only byte comparator whose zero result is equivalent to
equality at every position. Input spans must belong to a common source
buffer for each pointer subtraction and lengths must fit the stored type.

The planner checks the legacy grouping setting, fixed MATCH completion,
scalar ordering, and open inputs to vertical extrema or list collection.
The harness models each policy decision with an arbitrary Boolean value
of the grouping setting. Both outcomes are covered. Reading the PostgreSQL
configuration variable itself is outside this proof.
The planner follows readable chains of enclosing queries for EXISTS and the
left operands of unparenthesized concatenations, with at most INT_MAX
steps. The proofs cover these local decisions and their termination.
They do not establish that the parser builds the required chains.

The [path checks](../../src/query/path_checks.h) and parser share an
immutable typed list model for local path modes. They check half-open
term coverage, when node identifiers are needed and the increments to
the three mode counters. Walk history checks cover saturation at one
past the work limit, prefix lengths, and witness offsets and slice
counts. Products and counter increments must fit their C types before
clipping. The fixed-pattern checks cover width detection and the conditions
for a split with at most one variable edge. They assume readable arrays
for the declared pattern sizes.

The [result checks](../../src/query/result_checks.h) recognize a monadic
sign separately from a binary operation or arithmetic program, and
distinguish character operations from byte operations. For NEXT, one
check selects the producer's published row and another searches for
the variable and optional nested property. The latter returns the
original type pointer on a hit, with no sample value or guessed index.
The caller connects these checks for both direct and nested lookups.
Missing inputs, absent columns and failed property lookups yield no
descriptor. The scalar filter retains numeric types and permits boolean
or string types only for a direct source column. The numeric filter
retains precisely the numeric descriptors. The filters require readable
family fields on non-null inputs. WP verifies lookup and filtering
separately and does not prove that their callers connect them correctly.

The child-use decision retains dynamic operands for assignments, selected
operators and casts, with the side of the operand taken into account.
The carrier check identifies exactly the five date and time OIDs whose
family intersects the temporal mask. A generic interval has no unique
duration family.
The NULLIF and NOT loops classify the first unwrapped expression by its
carrier mask and two-valued predicate shape, respectively. Their contracts
require readable finite chains with at most INT_MAX wrappers. The same
bound on parent links protects the group-depth counter. These are local
planner decisions and do not prove expression evaluation.

The page checks detect a chain with more than 64 stages on the input or
after any MATCH. Only the first 64 links of each chain need to be readable.
The contract checks the width of the linked sequence, including a
possible 65th stage. It does not evaluate individual page expressions.

A separate ordinal check follows a plain rename only within the producer's
projection list and stops at a cast or a composite query. WP also checks
the final origin reached by a chain of renames, and locates the import
record beneath internal stages of an inline procedure. Both searches
require a readable chain with at most INT_MAX steps.

The term check inspects only strict ancestors of the active iteration.
The packed binding checks give priority to a local row and otherwise
follow enclosing scopes to the first one containing the slot. A slot
in that scope is usable only in a batched fixed match. The contracts
bound the number of enclosing links and require readable scopes for
each visited binding.

The proofs require readable planner structures and selected descriptors,
canonical closed rows and the existing string comparison model. They do
not establish the construction of these inputs, the absence of cycles in
the planner or the complete expression descriptor.

The same header checks the binding, graph and kind of a matched
reference, the need for a deferred image key for DISTINCT or ordering,
and equality of plain single labels.

The [binding checks](../../src/query/binding_checks.h) cover node and
edge filters, scalar and group inputs, deferred casts, result fields,
page bounds and the visible MATCH range for EXISTS. The
[sort checks](../../src/query/sort_checks.h) distinguish projection
identity, aggregate and checked keys, and two separate observable sort
occurrences, including two keys with the same expression pointer.

The [member checks](../../src/query/member_checks.h) classify immediate
collection and numeric alternatives and determine which choices retain
a temporal or reference tag. The [constructor checks](../../src/query/constructor_checks.h)
return the first matching field and check outer array bounds or ordered
record field names. The frame checks follow nested constructors to
the first physical column and detect a nullable member on the trailing
branch. They require nonempty lists when reading an item and a bounded
number of nested constructors. The harness uses the same typed list
model for the first and last items as for indexed access.

The [assignment reader](../../src/query/assignment_word.h)
returns one program word, advances the cursor once on normal return
and cannot return normally at the end. Its numeric predicate recognizes
integer, float and exact property tags.

These contracts rely on readable planner structures and immutable,
typed list contents, the existing byte comparison model and nonreturning
server errors. The cursor must point to a readable word when away from
the end. The proofs do not establish that callers build these structures,
execute an entire assignment program, convert the selected values or
evaluate SQL correctly.

The [ORDER BY checks](../../src/query/order_checks.h) identify a single
unmodified property key, compare direction and null placement as well as
names, and search every projected alias. The enclosing expression must
be a variable for that alias rule to apply. The
[projection checks](../../src/query/projection_checks.h) preserve both
working descriptors and column preferences for each original statement
in a fused page. They select its clause context, recognize aggregate
inputs and the fixed COUNT shortcut, and check the carrier decisions for
nested groups, exact columns, NULLIF and zoned timestamps. The graph
source of an image, EXISTS label slot counts and fixed path ranking
are also checked. The row bound holds on every normal return, with a
separate check before the page counter advances.

These proofs assume readable planner structures, typed immutable lists,
a stable byte comparison and the server's array type lookup. They do
not determine the returned array OID, construct the lists, prove SQL
evaluation or verify the server's exception mechanism.

[`query_wp.c`](query_wp.c) includes the production types and inline
definitions from [`query.h`](../../src/query/query.h). Twenty-five local
contracts cover projection and aggregate classification, truth tests,
paging, endpoint constraints, path streaming, selection quotas and the
breadth-first search strategy. Two of the contracts check the width
and argument indices of captured inputs, including invalid ranges.
The query structures must be readable.
A horizontal aggregate needs a readable operand. The edge and pattern
accesses require a valid first entry where specified. SQL regressions
exercise these functions with both server versions and compare 2,160
path routing cases with a separate table of expected choices.

The harness supplies opaque PostgreSQL types and the zero values for
invalid OIDs and empty lists. Server-specific numeric wrappers are
outside this unit. For predicate combinations and iteration filters,
the harness supplies a separate writable object of the requested type
for one successful call. The predicate contract assumes zeroed metadata.
WP checks the stored fields under those assumptions. Server tests also
exercise aliased operands and the sentinel edge position.
The proof does not cover the parser, caller invariants, server memory
allocation or the correctness of the selected search algorithm.

The [descriptor constructors](../../src/query/descriptor_constructors.h)
use dedicated storage for one successful construction. Their contracts check
the family, openness, nullability and scale, including the Boolean default
for NULL and the implicit bounds of signed integers. The field constructor
retains its name and type pointers. The PostgreSQL regression also checks
that successive allocations are distinct and unused fields are zero.
WP assumes valid storage and leaves allocator behavior outside the proof.

The shared initializer sets the family, nullability, scale and default
bounds. WP uses the production [record constructor](../../src/query/record_constructor.h)
for the empty working record and the same initializer for the default ANY
element of a list. The record contract checks width and strict field order.
The [reference and graph constructors](../../src/query/reference_constructor.h)
check label order, the orientation of endpoint pairs and storage of the
normalized graph elements. These results assume successful allocation,
the contracts of PostgreSQL list operations, sorting, comparison and graph
normalization. They do not establish lifetime, a complete permutation
proof for sorting or recursive type precedence.

The [working record contracts](../../src/query/working_records.h)
cover amendment, selection, table construction and removal of columns.
Amendment retains the incoming fields and combines outer nullability.
For an arbitrary source index, WP also checks that an original field
survives when no incoming name matches it by byte comparison.
Selection checks which field pointers survive the name filter. When
the source field pointers have unique positions, the selected positions
increase strictly, including for removal from a preferred sequence.
Removal preserves the table's ordering flag. The proofs assume the
specified list and allocation behavior. Establishing canonical order for
all merged inputs remains open.

The [closed field lookup](../../src/query/descriptor_fields.h) and
the tests for disjoint names and selected columns use comparison signs
directly. If a name matches, all earlier names must compare smaller
and all later names larger. Every matching index stays inside the
binary search interval. A hit returns that field's type by identity.
A miss requires no precomputed position. The separate property suffix
scan still assumes a consistent position for each key.

The [cached child input](../../src/query/cached_child_input.h) consults
the fixed MATCH prefix before using its cached record. On a hit it makes
that record fixed and installs a material unit table without ordering or
preferred columns. On a miss it preserves the entire previous child input.
The proof uses the unit constructor and child-record contracts. The
planner regression exercises two different prefix lengths in one query.

The [table operand classifier](../../src/query/table_operand.h) reads the
pretyped slot for a simple CASE or uses the resolved carrier and comparison
family for an ordinary expression. A missing CASE slot cannot identify a
table, and a JSONB carrier requires the TABLE family. The contract assumes
valid type resolution and covers the decision to use the identity field.
It leaves identity generation and evaluation to the existing executor.

The [equality operand emitter](../../src/query/equality_operand.h)
forwards the same expression, source and conditional flag once. It
adds the opening parenthesis before the expression and the reference
selector after it only for TABLE comparisons. WP checks the append
sequence with successful StringInfo operations modeled by a trace.
PostgreSQL regressions and emitter traces check the generated suffix.

The [table publication step](../../src/query/table_projection_metadata.h)
leaves public values and nonmatching strings at the current iterator
position. A valid table marker consumes exactly the adjacent metadata
element. The proof assumes a readable marker and a normal iterator
result for that element. The reconstructed arrays, including empty
tables and tables nested in records, are checked in PostgreSQL.

The [TABLE row test emitter](../../src/query/table_row_type_test.h)
passes the declared row shape, mask and constraints to one record type
test, between the two SQL fragments. The PostgreSQL tests and SQL traces
check that the emitted condition skips the two metadata slots and
rejects a row whose test is false or unknown.

The [projected field helper](../../src/query/projected_field_type.h)
uses that lookup directly. It returns no descriptor on a miss, reuses
the declared descriptor when widening is unnecessary, and returns a
nullable descriptor for a selected field of a nullable record. The
frame preserves both the original record and the declared field. For
an arbitrary matching index the result preserves the type family and
the nested element. On widening, it also preserves the static descriptor
shape and the member count of a closed union. The
[variant adapter](projected_field_model.h) specifies this result for
normalized descriptors and assumes immutable source storage. Separate
contracts cover descriptor copying, material table construction and
direct union members. The [type variant wrapper](../../src/query/descriptor_variant.h)
preserves the descriptor for Boolean, string, node, and edge types with
unchanged nullability. When nullability changes, the new descriptor
retains every other stored field and child pointer. Its allocator
contract gives the new descriptor storage separate from the source.
The wrapper proof covers those four static families.

The [child record helpers](../../src/query/child_records.h) reuse an
existing descriptor when either heading is empty and otherwise preserve
the incoming row fields and unmatched original fields in the amended
record. A separate allocation for the unit row keeps the child table
empty of columns, ordering and preferences. Rebinding an existing child
preserves that table and replaces its working record. These results
assume valid material input records and fresh allocations.

The [CALL heading](../../src/query/call_heading.h) publishes a closed
material table with the input column sequence as its preference. The
same table descriptor is used as the statement result. The fixed
record has no fields. The proof composes the working-table constructor
with a unit constructor using separate allocation slots. Its inputs are
named field descriptors with valid list and allocation storage.

For §15.2 SR 3, [implicit CALL inputs](../../src/query/implicit_call_inputs.h)
enumerate fixed names only when the ambient binding context exists and
the declared input is a closed record. The proof checks that the return
list has the length and ordered entries of the visible inherited names.
Each entry is checked at an arbitrary position, so a canonical input
with unique names retains each selected name once. The
[adapter](implicit_call_inputs_model.h) assumes stable lookup results at
the supplied pattern boundary and ordered append operations. The proof
uses the production visibility predicate. Scope lookup, allocation and
the subsequent generation of SQL projections remain outside it.

For Cor.1 §15.1 SR 9, [the CALL result gate](../../src/query/call_result_checks.h)
rejects an output alias found in the caller table, closed fixed record,
or available inherited bindings. It checks the declared fixed record
irrespective of the CALL import list. FOR retains the table check at this
stage, after its separate earlier binding check. The proof uses the
closed record lookup contract and assumes stable table and inherited
lookup outcomes. The inherited lookup is evaluated at the caller's
ambient pattern boundary. Planning the result heading and reporting the
diagnostic remain outside the local helper.

The [item helpers](../../src/query/item_sites.h) select
the original input for each present page clause and distinguish
ungrouped row and aggregate operand contexts. These contracts check
descriptor routing within the helpers. They leave the caller's
construction of each site and runtime row evaluation open.

The four [descriptor inspection helpers](../../src/query/descriptor_inspection.h)
cover family order, base type, numeric descriptors and simple descriptors.
The contracts assume valid families and valid signed widths. They cover
successful paths, with symbolic storage for formatted names. They do not
verify PostgreSQL error handling or the bytes produced by `psprintf`.
The PostgreSQL tests check 3,360 directed comparisons across families and
nullabilities.

Twelve [planner checks](../../src/query/plan_domain.h) cover the
shapes of property and identity operands, arithmetic primaries and
string and Boolean expressions accepted by the compiled evaluator.
A [target check](../../src/query/assignment_domain.h) verifies the
family and dimensions of a decoded assignment component. These
contracts assume readable syntax nodes where required. They do not
prove compilation, evaluation, or conversion of the source value.

Six [UTF-8 helpers](../../src/query/utf8_domain.h) bound cursor movement
and prefix lengths, count leading bytes and search explicit trim sets.
The [adapter](utf8_wp.c) assumes a character width of one to four bytes,
one for ASCII, and the byte equality contract of memcmp. PostgreSQL
validates the encoding. The trim search contract covers bounds, successful
matches and selected absence cases. It does not prove Unicode normalization.

Four [planner functions](../../src/query/plan_domain.h) check eligibility
for fixed predicates, compiled probes and deferred aggregates, and locate
a pattern between consecutive exclusive MATCH boundaries. For ordered
boundaries this bracket identifies the containing clause. The last boundary
must exceed the requested nonnegative pattern index.

The five [truth table functions](../../src/query/truth_domain.h) cover
six comparisons over a supplied ordering, three-valued negation, XOR,
conjunction and disjunction, and the six truth tests. The contracts assume
valid operators and truth values. The evaluator still has to decode its
operands, decide when to skip a branch and propagate errors.

## Token classification

[`lexical_profile.h`](../../src/query/lexical_profile.h) specifies the
ASCII initial and continuation sets, whitespace and line breaks,
the two Unicode intervals for comment controls, and uppercase folding
for Latin letters. Quoted text checks cover the escape requirement,
short escapes, hexadecimal width, digit accumulation without wraparound
and rejection of surrogate or out-of-range values. The category flags
and decoded hexadecimal digit are inputs. The WP goals use numeric code points independently
of C character literals.

[The XID search](../../src/query/identifier_search.h) returns a hit or
an insertion point bracketed by the adjacent range endpoints. WP checks
the interval bounds, termination and the test at that position. Under
the sorted, disjoint table premise, Lean's xid_position_matches connects
these conditions to the lookup specification. The correspondence between
the ACSL and Lean predicates was checked by hand. Both generated tables
are checked independently, including every boundary. Decoding, Unicode
expansions and the rest of tokenization remain outside these proofs.

## Working types

[`working_state.h`](../../src/query/working_state.h) checks the conditions
for default incoming and outgoing types and identifies the empty result
type from its family and nullability. These local proofs assume correct
classification of grammar productions and presence of the explicit sites.
Two additional contracts check outer nullability and the single merge step
that selects the incoming field on a name collision. They assume a correct
name comparison. Two more contracts prove that the midpoint lies inside
a nonempty half-open search range and that a failed comparison strictly
shrinks that range without discarding the indicated half. Both the
binding layout and closed row lookup use these steps.
The complete list traversal, descriptor construction and
SQL execution remain outside these proofs.

## Type constraints

[`site_domain.h`](../../src/query/site_domain.h) covers assignment alignment
of nullability, the open and constrained reference cases, the distinction
between an unbounded list and an omitted element type, list bound ordering,
the combined maximum and the number of retained items. The reference proof
takes equality of constraints as an input. The length proof does not
establish that discarded elements are null.

## Request state and parameter checks

[`request_context.h`](../../src/query/request_context.h) covers fresh
state including an absent timestamp, copying an outcome to a separate
child, single consumption of a pending catalog dispatch, retention of
the first warning, and completion priority for an empty table, a warning,
an omitted result and ordinary success. A separate contract compares
the scales of two general exact decimals with equal integer capacity.
Six additional contracts check the current outcome and plan, plan
replacement, entry with a fresh frame, the top-of-stack predicate and
guarded return. Publication and discard have separate frame conditions.
A nested frame may publish a warning only while its result is omitted.
The parent retains its result and active plan on a successful return.
Discard remains possible after an invalid child result. The linear plan
check also requires an omitted projection result.
They assume valid live parent links and non-aliasing frame storage.
The SQL tests exercise cleanup on PostgreSQL errors. Long jumps and the
equivalence of arbitrary inlined subqueries remain outside WP.

[Executor predicates](../../src/query/execute_domain.h) bound the insert
stage width from its counts and flags and classify the ASCII identifier
bytes used by the row estimate hook. The width proof assumes both counts
are nonnegative and bounded by MaxTupleAttributeNumber.

Two additional contracts cover decoding two ASCII digits and the supported
session offset interval including the sign of zero. They assume the caller
has checked the width, sign character and separators.
The SQLSTATE encodings and scales are inputs. These contracts do not
establish correct extraction of the inputs, exception unwinding or
subtyping for arbitrary descriptors.

## Ordering and paging

[`page_order.h`](../../src/query/page_order.h) specifies null placement,
a signed 64-bit comparison for the grouped leaf plan, the initial position
and length of a page and the streaming limit test. Page length is bounded
by the input size even when the requested offset and limit would overflow
if added together. WP assumes valid counts, with -1 for an absent limit.
For every representable row count the bound used in the generated
EXISTS comparison selects exactly a nonempty page. The planner
contract checks when a fixed MATCH must finish before DISTINCT.
Parser validation, row enumeration and PostgreSQL execution of the
generated query are outside these contracts.

## Character length and assignment

[`character_domain.h`](../../src/query/character_domain.h) contains
the dimension validator, the inclusive membership test, the adjustment
in characters for a bounded assignment, and the U+0020 suffix scan.
WP proves the scan tests every byte of a supplied span and accepts
the empty span. The adjustment proof assumes valid bounds and an
input of at most 131072 characters. UTF-8 character counting and
the mapping from characters to the byte cut point remain obligations
of the callers.

[Character assignment](../../src/query/character_assignment.h)
checks the length passed to the packer, the copied prefix and the U+0020
padding. For a clipped value the proof uses the bounds of the UTF-8
reader and checks the discarded bytes. The decoder supplies the
character count and validates the encoding.
The result packer checks the framed length and the truncation policy
independently of the target dimensions.
[Byte assignment](../../src/query/byte_assignment.h) reuses an
in-range input. Extending the value retains the prefix and fills the
suffix with zero octets within the allocation limit. A nonzero octet
beyond the upper bound prevents truncation.
The [adapter](assignment_model.h) tracks the size of one successful
allocation and models copying into disjoint storage. The proofs exclude
PostgreSQL memory management, serialization and physical varlena headers.
The decoder wrapper checks the observed kind on normal return.
The frame is an opaque handle and decoding itself is external.

## Numeric precision

[`valid_decimal_dimensions`](../../src/query/decimal_domain.h) checks
signed 64-bit precision and scale arguments before narrowing. The
parser, scalar checks and target vector validator share this predicate.
WP proves the domain equivalence and the maximum precision of 147455
without a precondition on either argument.

[`query_wp.c`](query_wp.c) also includes the six helpers from
[`numeric_precision.h`](../../src/query/numeric_precision.h). WP checks the
integer digit budget plus scale, the two FLOAT precisions and scales,
three-way comparison and the bounds and exact results of the two rank
multiplications. The binary width bound and valid scale are caller
preconditions. Lean checks the radix comparison separately.

The integer correction in [exact AVG rounding](../../src/query/count_domain.h)
returns one, zero or minus one from the signed remainder and positive
operand count. The proof checks the half-unit boundaries and signed
arithmetic through `INT64_MAX`, without doubling the remainder in C.
PostgreSQL supplies the truncated quotient and signed remainder and
applies the correction to the numeric fraction. Lean's `divideAtScale`
is checked against PostgreSQL in the existing exact AVG cases.

The exact AVG implementation divides twice, shifting only the first
remainder. WP checks that the second remainder fits the signed integer
input of the rounding helper, that the corrected coefficient is scaled
back, and that the integral part is restored at the target scale. It
assumes exact Numeric quotients, remainders, decimal shifts and sums on
normal return, with the divisor equal to the positive operand count.
Numeric internals and the surrounding aggregate state remain outside the
contract. [Production functions](../../src/query/average_scale.h)
[Numeric adapter](average_scale_model.h)

[Descriptor ranking](../../src/query/descriptor_rank.h) uses those helpers
to compute the precision and rank from the descriptor, including the
sentinel for an unresolved scale. WP checks the results for both integer
sign conventions, decimal bounds and both floating formats. It also
checks recognition of the full string domain and lexicographic comparison
of maximum length, minimum length and nullability. Callers must supply
valid binary widths. The record and descriptor contracts share one
translation unit so that WP sees each common layout helper exactly once.

For §22.20, [the pair rank accumulator](../../src/query/pair_ranks.h)
compares one later position with each earlier position exactly once.
It increments the earlier rank for a negative comparator result and
the later rank for a nonnegative result. WP checks both exact rank
updates, bounded indexing, signed increment safety, termination and
the frame. The [adapter](pair_ranks_model.h) assumes stable list entries
and comparator signs. The caller supplies zero at the later position
and bounded ranks for the prefix. Canonical sorting and deduplication,
the comparator's recursive semantics and cycle diagnostics are outside
this proof. `make test-formal` compares the accumulator with Lean's
`pairRank` on all 729 four-position matrices of negative, zero and
positive results.

## Numeric tokens

[`numeric_lexeme_wp.c`](numeric_lexeme_wp.c) checks the parser's
[`digit`, `integer_digit` and `integer_base`](../../src/query/numeric_lexeme.h).
Their contracts describe the ASCII decimal set, the hexadecimal digit
value or sentinel 16, and the radix selected by a lowercase prefix.
Only a leading ASCII zero requires a second readable byte. The caller
must provide those bytes. Unicode normalization, complete token scanning
and decimal conversion are outside these contracts.

## Adjacency varints

For `value <= INT64_MAX`, `put_varint` requires enough writable bytes for
that value's base-128 encoding. WP proves that each write stays within that
prefix and that the returned cursor points immediately past it. This matters
because `pg_gql_pack_adjacency` budgets only two bytes for the chunk count.

Given a readable input span, `get_varint` reads at most nine bytes, writes
no input, and returns a value within 63 bits. A successful result consumes
a prefix ending at the first byte without the continuation bit, with no
redundant high zero digit. A rejected prefix has no terminator within the
limit or contains such a redundant digit. WP proves termination of both
loops without an unroll bound. The [CBMC harness](../cbmc/README.md) checks
the decoded numeric value and byte-for-byte round trips separately.

## Property maps

- `property_map_header_size` computes the exact end of the offset table for
  counts that can fit in a 16 MiB map.
- `map_uint32` and `map_write_uint32` read and write four network-order bytes,
  including at unaligned offsets.
- `map_count` checks the version, frame length, space for the declared count
  at ten bytes per entry, and exact length for an empty map.
- Given the count bound and a valid index, `map_entry` accepts structurally
  valid spans. A successful read yields positive, readable name and value
  lengths. The first entry starts at the header boundary and each value
  ends at the next offset or the end of the frame.
- `map_entry_is_null` accepts exactly a one-byte zero payload.
- `property_byte_order` preserves the sign and value of a nonzero common-span
  comparison and breaks ties using the full lengths. Map keys and string
  properties share this rule.

The output objects for the count and entry must be writable and disjoint
from the input frame.

## Record tags, scalars and parameter frames

Four record layout predicates check the tag against the version in its
high nibble and the element kind in its low nibble. The contracts cover
edge tags, the direction flag, incarnation identifiers and the versions
eligible for storage, including rejection of unknown tags.

- `gql_property_is_numeric` identifies exactly the integer, floating-point
  and exact-decimal tags.
- `scalar_bool_payload` accepts only a single byte equal to zero or one.
  `scalar_int_payload` requires four bytes and decodes their signed two's
  complement value in network order. Both return the specified value on
  success.
- `scalar_finite_bits` accepts a binary64 bit pattern precisely when its
  11-bit exponent differs from 2047, independently of sign or significand.
- `write_request_null` encodes a legal type and scale as four bytes.
  `request_null_payload` recognizes exactly those frames, permitting scales
  through 16383 for exact decimals and only zero for the six other tags.

[The typed NULL view](../../src/request_null_view.h) passes the
detoasted bytea payload and length to the verified decoder. A rejected
frame leaves the two output slots intact. When the request accepts the
frame, [the binding helper](../../src/query/parameter_binding.h)
records its declared carrier, null state, scale and reference category.
The proof uses the observed bytea payload and named catalog OIDs.
PostgreSQL's bytea layout and catalog lookups, source selection in the
parser, and downstream type propagation are outside these contracts.

For a readable input span, `exact_scalar_digit`, `exact_digit_end` and
`valid_exact_scalar` check the ASCII decimal payload without a terminator.
WP proves the digit scan terminates at the first non-digit or the end.
The accepted format permits a leading minus sign, one to 131072 integer
digits with no redundant leading zero, and an optional decimal point
followed by one to 16383 digits. The contract also requires acceptance of
every payload in that format, including signed zero.

## Scalar type combination

[Type selection](../../src/query/type_domain.h) checks the numeric
families, pairwise combination, scalar carrier mapping and choice of a
shared PostgreSQL carrier. The proof uses distinct nonzero constants for
the OIDs and checks the cases for an absent or unrecognized type. The
functions only compare OIDs for equality. The regression test also checks
all ordered pairs of 16 inputs using PostgreSQL's own OIDs. Recursive
descriptors, scale inference and execution of conversions remain outside
these contracts.

## Client diagnostics

The [client selector](../../src/client_status.h) consumes six Boolean
observations. WP proves necessary and sufficient conditions for each
of the six outcomes. Commit failure takes priority over access and
serialization errors. A definite reply takes precedence over a subsequent
disconnect. An interrupted statement and an interrupted commit are
distinct. WP also checks the [libpq adapter](../../src/pggql_client.h)
against the result kind, severity, SQLSTATE, command tag and connection
state, including the paired code and description selected for each outcome.
The [harness](client_wp.c) represents accessor results as stable observations
of a completed request. It assumes valid diagnostic and comparison strings
and the library contract for `strcmp`. TAP checks the diagnostic text and
the actual libpq calls. WP does not verify the protocol or libpq itself.

## Limits

These local proofs exclude callers' allocation, the implementation of
`memcmp`, UTF-8 validation, scalar dispatch, host floating-point representation,
sorting and uniqueness, chunk layout, and PostgreSQL integration.
Indirect-call checks are disabled
because none of these helpers use indirect calls.

## Measuring contract coverage

In a clean PGXS build environment with GCC and server headers, run the
first command once per PostgreSQL version. Run WP on the same revision
and keep its complete log. From the repository root, for example

```sh
python3 formal/frama-c/coverage.py --emit-definitions > pg18.aux
make test-frama-c > wp.log 2>&1 &&
python3 formal/frama-c/coverage.py --definitions pg18.aux --wp-log wp.log > pg18.csv
```

GCC's `-aux-info` identifies function definitions after preprocessing.
Include the public client header in a separate C translation unit. Count
each source path and name once, including inline helpers, excluding
server headers, generated `pg_finfo_*` and `Pg_magic_func` metadata. A name
counts toward the numerator only if it is unique, is selected for WP and
runtime-error annotation, has a valid postcondition and the entire WP
run succeeds. The script checks the set against the Makefile.
The target uses Python 3 to record the verification input digest before
and after WP. The collector rejects a stale or incomplete log. Run
`python3 formal/frama-c/test_coverage.py` to check rejection of
mismatched inputs, including nested headers. Keep
the input files together with the source revision. The logs alone cannot
prove their provenance. A proof for a helper only establishes its stated
contract under the specified machine model and preconditions. The count
of WP goals is a separate metric.
