# Minimum conformance review

This ledger tracks the GC04 + GG01 profile on UTF-8 databases. The scope
is [ISO/IEC 39075:2024](https://www.iso.org/standard/76120.html) with
[Cor.1](https://www.iso.org/standard/93701.html). See the
[review notes in Japanese](../../docs/iso_24_2_ja.md) for decisions,
implementation choices and open issues.

## Reproduce the report

`prerequisites.csv` connects the opening obligations of §24.2 to the
individual checks in `rules.csv`. Filter on a claim and results other than
`pass` to see unresolved prerequisites. For language semantics the review
uses all required or pending rules outside §24.2. For the data model it
checks at least §§4.2–4.4, 4.12–4.17, 5.3 and 18.8–18.9. This subset is
a project review choice. The lists overlap and never add to the rule
count. Passing every prerequisite does not establish either claim.
Each still needs its own review and evidence on both servers.
The `open_model_probe` and `syntax_semantics_probe` blocks of
`query_minimum` provide examples for those two claims. Both claims remain
partial. Even if all required items have observed examples, the completion
gate rejects unresolved rules and leaves the conformance percentage unset.

The generated `site-arities.csv` records the possible counts of immediate
children for each grammar production before profile selection. The counts
are saturated at two (0, 1, 2 or more). Opaque productions need manual
review. The report joins these shapes to rule decisions in `sites.csv`.
Even a single child does not establish that a parent inherits its output.
These observations alone never promote a rule to pass.

The hand-reviewed [site-overrides.csv](site-overrides.csv) maps §4.8.1
exceptions to required syntax rules under GC04 and GG01 with Cor.1.
Each row identifies the rule, subdivision (a dash for the whole rule),
and one path of production numbers from its clause to a target occurrence.
A path is an example of containment. Repetition, recursion and rewrites
can yield further occurrences. The final column identifies a check that
would be needed to connect the path to the implementation.

* `set` identifies a descriptor declaration on the given route.
  `case` also needs the indicated branch or evaluation context.
  Keep distinct alternatives separate. The input pair `ir it` names
  record and table, and the output triple `or ot result` also includes the
  expression or statement type. One declaration blocks the default for its
  entire group. A declared empty type still counts.
* `require` constrains an existing type. `rewrite` and `derive` identify
  relevant substitutions and intermediate constructions. These entries
  alone supply no declaration.
* The generated `site-review.csv` covers all 327 required productions.
  References have the form `kind:rule/part@path`. Each of the five site
  columns records known declarations only. `mapped-paths` applies to those
  occurrences only. An empty cell leaves the question open. In particular,
  `review-unary` calls for checking the absence of explicit declarations.
  `non-unary` rules out the joint output default even for a parse with
  one child. `unknown-arity` needs a separate grammar review.

The `runtime` column tracks per-occurrence execution evidence separately
from individual rule decisions. The `probes` column links specific
declarations in `site-probes.csv` to SQL blocks that call C descriptor
checks. Each listed block must belong to its source rule. A paired run
marks a production `sampled` only when every listed probe has associated
evidence on both servers. This covers just the named examples. All other
productions and static runs stay `unverified`. Neither the probe links
nor the optional XML and Lean checks affect the score.

The `query_minimum/result_sites` block compares logical field descriptors
at the planned projection and result. A PostgreSQL carrier such as JSONB
can represent several distinct GQL types. The page probes also follow
the source column in projection order before looking up its alias in
the normalized input record. Neither check establishes that an unlisted
occurrence inherits a default site.

The separate `site-defaults.csv` records reviewed immediate edges.
The XML audit checks direct containment. For output probes the
`absent` column selects the individual rules for missing working records
(`or`), working tables (`ot`) and results (`result`). A dash means that all
three descriptors exist, including an empty type for an omitted result.
Input probes always use a dash. Input inheritance requires
both incoming sites to be unspecified at the child. Output inheritance
also requires a unary parent in the full grammar and all three parent
outputs to be unspecified. An input override on a terminal page does
not apply to a page contained in a primitive query statement. When
statements are fused, the C check reconstructs the boundary and compares
it with adjacent sites of the actual plan.

Read `inherited_inputs`, `inherited_outputs` and `inheritance_runtime`
independently of the explicit declaration columns. Only the listed edges
are sampled. Count a production once if either runtime column is sampled.
These checks do not promote a partial clause to a pass.

With a local copy of the 2024 annex, add
`--site-xml "docs/iso39075/ISO_IEC_39075(en).bnf.xml"` to the commands
below that invoke `tools/iso_coverage.py`. The optional `site-routes.csv`
reports numeric parent and child IDs after Cor.1. It groups immediate
references by pair and direction, recording the number of references
before expansion of repetitions. Output candidates require a unary
parent in the full grammar. Both endpoints must be in the selected profile.

* `override` records an explicit declaration on a known route. Its
  conditions may hold only for some occurrences.
* `sampled` and `unverified` distinguish probes with and without runtime
  evidence for the relevant rules.
* `review` includes lexical productions and optional alternatives whose
  endpoints are required elsewhere. No default is inferred for these rows.

The route counts are a review inventory. They do not enter the rule
denominator. The report includes hashes for the source XML and route CSV.

Run from the repository root. A static run checks references and reports
zero observed passes. It requires neither database images nor ISO files.

```sh
python3 -B test/check_conformance.py
python3 -B tools/iso_coverage.py /tmp/pggql-index
python3 -B tools/iso_coverage.py /tmp/pggql-paired --container container \
    --bases "$IMAGE18" "$IMAGE19" --unicode-data "$UCD16" "$UCD17"
python3 -B tools/iso_coverage.py /tmp/pggql-bookworm --container container \
    --bases "$BOOKWORM18" "$BOOKWORM19" --unicode-data "$UCD16" "$UCD17" \
    --bookworm-icu /inputs/icu_76.1.orig.tar.gz /inputs/icu_78.3.orig.tar.gz
python3 -B tools/iso_coverage.py /tmp/pggql-bookworm-host --container container \
    --bases "$BOOKWORM18" "$BOOKWORM19" --unicode-data "$UCD16" "$UCD17" --unicode-server-only
```

Supply local, trusted Linux build images containing PGXS for each major,
a C compiler, libpq development headers and library, Perl TAP dependencies, Python 3, `runuser` and a
`postgres` user. Use `--container docker` for Docker. Images must provide a
working `pg_config` on PATH. The paired run rebuilds the extension in
two disposable containers without network access. Set `--jobs 1` to run
them in sequence when disk space is limited. Both versions must pass
the same checks in either mode. The run includes regression,
isolation and TAP tests. `--unicode-data` then runs the [Unicode checks](unicode.sh)
with version-matched PostgreSQL and ICU. Use the pinned corpora for Unicode
16.0 with CLDR 46 and Unicode 17.0 with CLDR 48 respectively. See
[Unicode test inputs](../../docs/development_en.md).

The Bookworm runtime image and Debian package build ICU into the extension.
Supply the two original Debian ICU source archives from
[the Debian pool](https://deb.debian.org/debian/pool/main/i/icu/) locally
for `--bookworm-icu`. The [build script](../../tools/build-private-icu.sh)
checks the SHA-256 for each PG major. This requires a C++ compiler and GNU
binutils. The ledger records both source hashes, checks the installed license,
library dependencies and module digest, and validates the ICU, Unicode, UCA
and CLDR versions in the loaded extension. The host still uses Unicode 15.0
in ICU 72. Both synchronized suites require every corpus and NFD tie check.

Use `--unicode-server-only` with both corpora for the separate shared-library
control on Bookworm with older ICU data. The full normalization and lexer sweeps, together
with the required SQL witnesses, attest §4.16.3.1 P2 and the four §21.3 XID
rules. The four §24.2(2) claims require the synchronized suite. In
`result.json`, `server_unicode` records verified server evidence and
`unicode` records verified synchronized evidence. Both are false when
`--unicode-data` is omitted.
Use a new output directory for each run.

With access to licensed local sources, reproduce the numeric 2024 index
with `python3 test/conformance/index.py docs/ISO_IEC_39075_2024.pdf docs/iso39075 | cmp - test/conformance/2024.csv`.
This also checks the reserved table and the non-reserved binding tests
against the annex after applying the Cor.1 correction for TYPE.
The [indexer](index.py) applies the grammar corrections to a copy of the
XML tree before computing arities, checking keyword classes or recognizing
derivations. Twelve branch checks exercise the corrected alternatives and
repetitions. The [collector](../../tools/iso_coverage.py) tracks rule changes.
The optional [Lean cross-check](../../formal/check_sites.py) compares
the structural counts with the executable model after a local Lean build.
Review the changes to individual alternatives inside a numbered rule
under the same identifier. The ledger contains no ISO text.

The index check also compiles the XML productions into a recognition grammar
and runs an Earley chart over the 43 programs in `grammar_derivation` and the
26 programs in `literal_derivation`. The literal corpus derives decimal integers,
scientific literals and both quote styles from XML before deriving
the complete program. Quoted cases exercise letters, space, doubled quotes
and a newline escape. Its ASCII cases also compare lexer categories and
half-open byte ranges with the C tokenizer against one shared fixture.
The fixture distinguishes lexical failure from grammatical rejection of
valid tokens.
The nine programs in `case_derivation` compare named XML CASE productions
with the C parser's branch order and explicit ELSE before planning.
The arithmetic corpus checks 50 accepted and five rejected integer programs.
For each accepted program a numeric derivation of the XML yields an operator
tree and an exact rational result. The SQL fixture checks the C tree before
planning, the result of the public request and the feature flags.
The character function corpus checks 13 accepted and six rejected ASCII
programs. It compares written token ranges and parsed operands, including
the comma and the explicit form in NORMALIZE. The AST and the public
result also confirm NFC as the effective default.
The sort corpus compares seven accepted and three rejected programs with
the corrected XML and the C parse tree. It checks ordered keys and all four
direction spellings, omitted direction, and the public single-row result.
The XML recognizer folds ordinary identifiers to a generic token, so the C
tree and SQL fixture independently check the specific key names.
Across the six original corpora, unrestricted program derivations plus the
focused arithmetic, character and sort derivations reach 137 of the 327
required production IDs. The simple-CASE fixture adds the five previously
unvisited IDs 466, 468, 471, 472 and 473, for 142 of 327 in the earlier
seven-corpus report. This counts distinct required IDs appearing in at least
one derivation; it is not production coverage or a conformance score.
The pattern corpus below increases that count to 181 using the same audit.
The increase is 39 derived production IDs; it is not a count of newly
implemented productions. Production 202 already had a derivation.
The aggregate corpus increases it to 184, adding 479, 480 and 482;
483 was already derived. These counts do not measure implementation coverage.
The examples use no aggregate sort key, so the Cor.1 §14.10 restriction
concerning aggregate keys is not exercised by these examples.
Each accepted program supplies an expansion tree. The checker replays its
leftmost expansions and verifies that their terminal sequence is the source.
The SQL request tests independently check the same acceptance decisions.
The flag parser also accepts every valid witness. The corpus covers
case-insensitive ASCII keywords, regular ASCII identifiers and parentheses,
braces and commas. It checks that a contiguous word such as `ASx` is
one token and that a non-reserved keyword can act as an identifier.
Fixed MATCH witnesses exercise mandatory and optional clauses and nested
predicates in the same corpus.
External lexical predicates are opaque. The correspondence between SQL
parser decisions and leftmost derivations remains open.

### Derivation audit and remaining §5.2 obligations

The six original fixtures retain their 162 inputs (118 accepted, 44 rejected).
A focused four-input simple-CASE fixture adds the previously unvisited
§20.7 required productions 466, 468, 471, 472 and 473. It checks the
simple-CASE production's repeated clauses and optional ELSE, the operand-list
group and repetition, and the selected mandatory value-expression alternatives
against the corrected XML and a pre-planning C AST serializer. It includes
one rejected missing-operand input. The combined runtime evidence therefore
contains 166 rows (121 accepted, 45 rejected). A further 18-input MATCH
pattern fixture contains 15 accepted and three rejected programs, for 184
rows. A 22-input aggregate fixture adds 16 accepted and six rejected programs,
for 206 total rows. A 24-input lexical fixture adds 22 accepted and two rejected
programs, for 230 rows. The required-site report contains 1,072 XML-site rows across all
327 required productions: 208 production rows have XML derivations, and
123 have explicit pre-planning C AST subtree witnesses validated against
PG18 and PG19 runtime CSVs. A missing
`xml_witnesses` value means the corpus has no derivation for that production;
a missing `c_ast_witnesses` value means no checked AST subtree links it to
the corpus. Neither absence establishes that the parser lacks the syntax.
Using the same audit, the 1,072 site rows change from 281 sampled, 65 partial,
708 unverified and 18 external to 362 sampled, 66 partial, 626 unverified
and 18 external. These site statuses describe corpus observations, not rule
verdicts. The aggregate corpus changes those states to 373 sampled, 68 partial,
613 unverified and 18 external. The 327 production rows are counted separately.
Site-level `expected`, `observed` and `status` columns expose unvisited XML
alternatives and repetitions separately from production derivations.
In these earlier fixtures, production 471 only samples choice 1 of 2, and
production 473 only samples choice 1 of 9. The expression fixture below also
samples 471's element-reference alternative; 473's other alternatives remain open.

The lexical audit now also descends into the selected children of bounded
external substitutions. Reinterpreting the earlier 206 inputs this way changes
the derived production count from 184 to 190; the 24 new inputs increase it
to 208. The corresponding site states are 373/68/613/18, 380/71/603/18 and
435/70/549/18 (sampled/partial/unverified/external), respectively. These are
not comparable as fixture-only gains across the audit-method change. Under the
new method 119 production IDs lack an XML derivation and 204 lack a checked
C AST subtree. Token witnesses are separate: 37 production rows and 94
non-production site rows have a same-input XML/token intersection.

The lexical fixture connects corrected XML quoted-string and delimited-name
derivations with the real C lexer token spelling, byte span and decoded bytes,
and with public values. It samples the nine short escapes, four- and six-digit
Unicode escapes, doubled delimiters, and the empty, single and repeated
representation cases applicable to each quoted form. It uses required label
and property names, rather than a delimited binding variable. The optional
`no escape` specification is not exercised. The opaque character-representation
and string-literal-character productions are instantiated only for this bounded
ASCII repertoire and the selected escape route; their external conditions and
Unicode repertoire are not proven. The double-quoted-name recognition after
`.` or `:` is specific to these fixtures, not a general lexer specification.
Existing numeric fixtures cover selected sign and scientific-token boundaries;
Unicode identifier classes, numeric suffixes, other delimiters and lexical prose
conditions remain open. The two rejected escape examples do not establish a
required diagnostic for all nonconforming literals.

The fixed 230-input baseline's 119 missing required IDs are partitioned by
[syntax-groups.csv](syntax-groups.csv), not reclassified as implementation
defects. `--syntax-group-report` emits each ID, every direct parent XML-site
path, the existing ledger's parent scope/reason, parser entry, limits, and
separate XML/AST/token witnesses. The checker rejects a partition that differs
from the missing set derived from the original 230 inputs. A required parent
does not make all its optional-feature alternatives mandatory.

The expression fixture adds 50 inputs (42 accepted, eight rejected). It
connects all six comparisons, Boolean precedence/grouping and truth suffixes,
normalized predicates and forms, character length, LEFT/RIGHT, concatenation,
quoted parameters, SESSION_USER, node/edge/property references, and a node
CASE operand. The node/edge graph has distinct endpoints and values; the
two element-CASE queries have opposite results. XML expression-family
selection uses the independently checked SQL carrier, rather than allowing
the ambiguous unrestricted grammar to select an optional list expression.
The C AST retains operators, decoded literals/parameter names, reference
kind, normal form and operands. Token spans distinguish written syntax from
effective AST defaults. ASCII and one escaped character do not prove the
Unicode repertoire, and quoted parameters do not prove external XID classes.

An 18-input catalog fixture (13 accepted, five rejected) connects open graph
creation/drop, replacement, PROPERTY and TYPED/`::` spellings, selected root
paths, and statement repetition. Its real pre-planning C statement list
checks order/kind/name/replacement; public execution checks graph presence.
The fixture does not prove replacement of an existing graph's contents.
Written type markers/root spellings are token/XML evidence, not preserved
AST fields. CREATE/DROP feature flags are limited to the selected GC04/GG01
profile. Conditional IF [NOT] EXISTS needs excluded GC05 and is deliberately
not used to claim a mandatory optionality branch. No non-root schema,
explicit named graph type, CAST, type predicate or optional string/list
function is needed by these new fixtures.

The resulting corpus has 298 inputs (229 accepted, 69 rejected). Under the
unchanged audit, XML-derived required IDs increase from 208 to 249, leaving
78. Replaying only the old 230 inputs yields a byte-identical required-site
report; these 41 additions are input evidence, not an audit reinterpretation
or newly implemented syntax. The 1,072 non-production site states change
from 435/70/549/18 to 536/76/442/18
(sampled/partial/unverified/external); the separate 327 production rows do
not enter that total. The five §5.2 verdicts remain partial.
On the paired candidate runs, checked AST production rows increase from
123 to 161 (166 remain unconnected), and token production rows from 37 to 41.
Same-input AST/site intersections increase from 277 to 384, and token/site
intersections from 94 to 99. These remain subtree/input intersections, not
occurrence-level C traces. The old-input runtime subset is rechecked on the
candidate; it is not an unverified transfer of a prior binary's evidence.

### Bounded token-occurrence bridge

The separate `TokenOccurrenceAudit` now checks individual lexical occurrences,
not the older same-input intersections. The original 298 inputs, fixed 13-group
baseline and 327/1,072 inventories are unchanged. The old atomic program chart
folds ordinary names to `id`, inserts recognized literals as indivisible
lexemes, drops separators, and reports a shared `punctuation` category. Those
steps lose the lexical-wrapper choice, original spelling/decoded value,
individual punctuation kind and skipped byte intervals.

The regression-only C token helper's detailed form records, for every
`next_token` call, the preceding cursor, returned token start and end, actual
token kind, source bytes and decoded `parser.text` bytes. Quoted values use
the actual decoded length; numeric `parser.text` is scanner spelling, not
an evaluated number. Distinct multi-character tokens retain separate
kinds; single-character punctuation records the actual ASCII token code.
An EOF record checks trailing skipped input. No production lexer behavior
is changed. The new CSV contains the old 298 sources and three **separate**
boundary probes: leading/trailing whitespace, a UTF-8 string/comment, tab
and newline separators, and an unterminated bracketed comment. These probes
do not increase the old grammar corpus or its coverage counts.

Expected token boundaries/kinds/values come from fixture source spelling,
not C token categories. A source-selected literal/name expansion is inserted
into a separately derived `token` wrapper, and the existing independent XML
interpreter checks the expanded tree against Cor.1-corrected XML. Keyword
spelling chooses the keyword route even when a non-reserved keyword could
also be an identifier. A report row identifies the exact token byte span,
spelling, decoded value and selected numeric production/site outcomes.
Only this opt-in audit also emits exact matched XML terminal paths; the
older production/site audit keeps its existing event model and counts.
Choices within a token are associated with that token occurrence; individual
repeated characters inside it are not a complete sub-token occurrence trace.
Names and the bounded literal-character predicates remain explicit external
substitutions, not proofs of XID or the general character repertoire.

Paired PG18.7/19.0 evidence checks 2,581 token occurrences, 1,361 skipped
intervals and 293 EOF records. Eight sources reject lexically; their partial
prefixes are not exported or counted as observed tokens. The source scanner
is deliberately bounded to the witnessed ASCII repertoire and U+00E9; it
fails explicitly outside that scope rather than predicting a C rejection.
The byte-offset regression distinguishes a multibyte character from one
character position and rejects wrong spans, previous cursors, spelling,
decoded values, token kinds and missing EOF.

Of the old token-repertoire21, this connects selected occurrence routes in
704–705, 716–717, 719, 721 and 783 (token/non-delimiter, keyword classes,
delimiter and special-character routes). It does not prove all their arms,
nor make optional-feature tokens mandatory. IDs 718, 755–756, 759, 763–767,
773–776 and 784 still have no such XML occurrence connection. In particular,
the gap rows observe real lexer skipping using before/after cursors and
source bytes, but carry `unexpanded-separator`: whitespace/comment contents,
nesting, newline and general separator grammar/prose are **not** derived.
All 78 missing IDs in the old program audit remain missing there; the
separate seven-ID lexical bridge is not a reduction of that denominator.
§5.2 remains partial.

Export both kinds of evidence from the same disposable server:

```sh
psql -Xq -v ON_ERROR_STOP=1 \
    -v derivation_evidence="$work/pg18.csv" \
    -v token_evidence="$work/tokens18.csv" \
    -f test/sql/query_binding_tables.sql
# Repeat against PG19, writing pg19.csv and tokens19.csv.
python3 -B - "$work" <<'PY'
import sys
from pathlib import Path
import xml.etree.ElementTree as ET
sys.path.insert(0, "test/conformance")
import index
work = Path(sys.argv[1])
index.check_token_occurrences(
    ET.parse(work / "original.bnf.xml").getroot(),
    [work / "tokens18.csv", work / "tokens19.csv"],
    work / "token-occurrences.csv")
PY
```

The original BNF download/hash check is documented below. For a full local
index invocation, add `--token-evidence "$work/tokens18.csv"` and the PG19
equivalent plus `--token-occurrence-report "$work/token-occurrences.csv"`.
Neither a missing export nor a duplicated/foreign source is accepted.
Token evidence does not establish profile admissibility of its enclosing
program; syntactically rejected inputs can still contain valid tokens.

### Written type descriptors and implicit result types

The ten type-descriptor productions in `syntax-groups.csv` describe type
families needed semantically; their required classification does not make
every enclosing written grammar branch required. `descriptor_profile`
checks their corrected-XML ordinals, direct parent references and existing
required/excluded scope decisions. In particular every direct written parent
of `value type` 359 is excluded: 47 (typed initializer), 357 (property type),
403 (list), 414 (union component), 416 (record field), 427 (type predicate)
and 478 (cast). Parent 427 is also referenced from required `when operand`
473, but that particular type-predicate branch remains excluded. Written
CAST and type predicates use optional GA05 and GA06. Explicit typed graph
declarations, constructed types, type bounds and nullability have their own
feature gates; an optional feature cannot be promoted merely because its
child type family is required.

The remaining parents are 361←359, 362/363/368←361, 369/377←368,
370←369, 371←370 and 373←371/372; parent 372 is excluded unsigned syntax.
These are grammar links, not evidence that every alternative is mandatory.
See `types.csv` and the feature-specific scope decisions for the applicable
minimum domain, widths, bounds and external rules. The official BNF does not
itself establish those prose/feature decisions. In particular this guard does
not claim a written mandatory witness, parser rejection, or a full proof of
§18.9 or §5.2.

The existing required implicit boundary is independent of written type names:
`query_minimum` invokes `pg_gql_test_result_sites`, whose
`check_unit_result_type_names` inspects planned result descriptors before SQL
coercion and executes the same source through `gql.flag` and `gql.request`.
It checks Boolean, string, integer and floating families and numeric metadata.
Its additional decimal/aggregate cases have their own conditions. This is
semantic descriptor evidence, not an XML occurrence of 359 or its children.
The same suite also compares material Boolean, string and floating literal
descriptors across unit, populated MATCH and empty MATCH inputs, and checks
the public values or zero rows with no optional feature flags.
The scope guard fails if a parent or its recorded classification changes,
prompting a fresh reachability and prose review; it does not change any
coverage numerator or verdict.

### Bounded separator skip intervals

The separate `separator_occurrences` fixture tests 12 sources without changing
the 298-program corpus or the existing 301-source token-occurrence metric.
It checks whitespace, adjacent bracketed comments, a UTF-8 comment, a
multiline bracketed comment, LF and CRLF, and token adjacency or rejection.
The nine lexically accepted sources yield 30 nonempty skip intervals: 29
bounded XML derivations and one optional EOF extension.
The successful `//` and `--` examples are optional GB03 and GB02 respectively;
the fixture enables GB02 only within its transaction and checks the actual
feature flags. A final unterminated `//` comment is an accepted implementation
extension, not a derivation of the standard's required newline.

`check_separator_occurrences` independently determines each expected token
boundary from its source and matches the actual test collector's pre-skip
cursor and post-skip token start in bytes. For each nonempty gap it instantiates
only the finite whitespace, comment-body and newline atoms in these fixtures,
then verifies a `separator` derivation against corrected XML productions
755, 756, 759–767 and their terminal sites. These atoms stand for `seeTheRules`
and are explicitly reported as external prose assumptions, not as proof of
all whitespace, comment content or Unicode classes. Rejected lexer inputs
have no complete trace; a parser rejection with a valid token stream remains
separate. Skipping and XML derivation are not a full prose conformance proof.

In disposable PG18 and PG19 databases, export the focused fixture with
`psql -Xq -v ON_ERROR_STOP=1 -v separator_evidence="$work/separator18.csv" -f test/sql/query_binding_tables.sql`
and repeat for `separator19.csv`. With the official BNF downloaded and
hash-checked as below, run:

```sh
python3 -B - "$work" <<'PY'
import sys, xml.etree.ElementTree as ET
from pathlib import Path
sys.path.insert(0, "test/conformance")
import index
work = Path(sys.argv[1])
index.check_separator_occurrences(
    ET.parse(work / "original.bnf.xml").getroot(),
    [work / "separator18.csv", work / "separator19.csv"],
    work / "separator-report.csv")
PY
```

The full index also accepts repeated `--separator-evidence` options and one
`--separator-report`. Their report and counters are independent of program
coverage and the original token-occurrence report; §5.2 remains partial.

### White_Space repertoire bridge

The existing `query_minimum` token-separation loop now exports its actual
source, public outcome, flags and detailed C token trace when psql variable
`whitespace_evidence` is set. The same loop still asserts public behavior;
there is no second list of positive SQL examples. The checker extracts the
fixture's 25 code points, compares them with the complete `White_Space`
property in hash-pinned Unicode 16.0 and 17.0 PropList files, and matches
each byte cursor/start/end and spelling to the same runtime input. It also
checks the three existing U+001C, U+200B and U+FEFF rejection controls.
The files must be separate consistent PG18/Unicode 16 and PG19/Unicode 17
observations; patch releases are not fixed.

The nonempty one- and two-character gaps select corrected XML 755's
whitespace branch and 756's external prose predicate, not comment 759.
The predicate is instantiated only for the fixed UCD property; this does not
make 756 a written XML terminal. Each positive source has one leading gap,
two characters between RETURN and TRUE, one between the remaining tokens,
and one trailing EOF gap. The first RETURN token has cursor 0, start equal
to the gap's UTF-8 byte length, and end six bytes later. All five skip
intervals per source (125 per server) are checked independently, including
25 leading and 25 EOF intervals. Old nonleading sources and incorrect
leading cursor/start/end spans are rejected. Leading comments remain a
separate example in the bounded separator fixture above.
Under the coordinator's independent
§21.3 SR1/2, SR6/7 and Cor.1 review, these characters are separators;
the newline predicate for byte-literal continuation is narrower and remains
separately tested by `line_separators`. This bridge does not prove all
separator prose, update the fixed coverage metrics, or change §5.2's verdict.

After running the instrumented SQL in disposable PG18 and PG19 databases:

```sh
psql -Xq -v ON_ERROR_STOP=1 -v whitespace_evidence="$work/whitespace18.csv" -f test/sql/query_minimum.sql
# Repeat against PG19 with whitespace19.csv.
curl -fsSL https://www.unicode.org/Public/16.0.0/ucd/PropList.txt -o "$work/PropList16.txt"
curl -fsSL https://www.unicode.org/Public/17.0.0/ucd/PropList.txt -o "$work/PropList17.txt"
python3 -B test/conformance/whitespace_bridge.py "$work/original.bnf.xml" \
  "$work/PropList16.txt" "$work/PropList17.txt" "$work/whitespace18.csv" "$work/whitespace19.csv"
```

The checker verifies the official BNF SHA-256
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`,
and the Unicode 16/17 file hashes
`53d614508e2a0b2305a8aa21cd60d993de9326cdf65993660dfcce4503548583` and
`130dcddcaadaf071008bdfce1e7743e04fdfbc910886f017d9f9ac931d8c64dd`.

### Root-only directory and object-parent evidence

The directory group is not seven unimplemented parser productions. Its
existing required classification includes rejection obligations under
IL020=0 and GC04. `check_directory_evidence` separately reuses 22 existing
`query_graph_ddl` inputs: the 14 rejected catalog-parent spellings, six
`directory_boundary` requests and two root controls. No program is added to
the 298-input corpus, and the 78 missing IDs there remain 78.

| ID | Direct parent and applicability | Observed boundary and limit |
| --- | --- | --- |
| 294 | 290 is required; 291 is excluded GC01 schema management | Named absolute schemas fail §17.1 SR5 at IL020=0, including zero/one/multiple directory steps |
| 295 | Required 292, with the Cor.1 parent-step correction | One/repeated ascents fail §17.1 SR6 before any §22.9 start directory exists |
| 296 | Required 294/295 | Selected written directory repetitions derive from XML; rejection does not supply a successful traversal |
| 606 | Required 306 | Object-name chains cannot provide the schema parent required by GC04 CREATE/DROP; this schema-kind condition is not merely IL020 |
| 608 | Required 296 | Directory identifier syntax can derive, but the root has no directory dictionaries |
| 609 | Required 290/292; excluded 291 is also a parent | A nonempty identifier cannot name the sole empty-named root schema |
| 728 | Required 295 and lexical 721 | Real C `double-period` tokens have two-byte spans; this does not make other range/path features mandatory |

The BNF/program derivation, profile rejection and actual C behavior stay
separate. Nineteen sources derive with open CREATE/DROP selected and optional
graph-type/source routes disabled. They comprise seven absolute-path rejects,
three corrected relative-path rejects, three object-chain rejects, four
§17.6 SR1 separator/prose rejects and two accepted root controls. The other
three rejected sources have no complete program derivation and are not
counted as directory-production witnesses. In particular, a BNF option can
permit a missing or doubled slash even though §17.6 SR1 disallows it.
Existing tracked scope/decision records supply these prose conditions; the
public BNF alone does not reproduce or prove the prose.

The real request supplies the public exception and message. A regression-only
call to `parse_graph_ddls(..., request_syntax=true)` independently records
parser success/AST or exception; the existing detailed token collector
checks each source spelling, decoded value and byte span, including `..`
and comment-separated controls. `00000` in this CSV denotes successful
PostgreSQL function completion, **not** the GQL omitted-result completion
diagnostic. Public controls also assert graph presence/absence. For required
absolute/relative/object-parent failures, the checker verifies the expected
diagnostic; the fixture also asserts unchanged public graph/storage state.

Rejected requests have no C AST: the parser deliberately stops at an
impossible parent. The full-source XML/token derivation does not establish
that C traverses or resolves every rejected suffix. The selected object-chain
witnesses have missing first objects; existing `private_type_targets` tests
existing graph/type parents separately. Optional USE inputs in
`root_components` are not borrowed as mandatory GC04 evidence. §22.9's
directory traversal remains unreachable/excluded under this configuration,
and Unicode identifier classes, arbitrary path combinations and a nonzero
directory-depth implementation remain outside this bridge.

The report emits the exact source, complete-derivation decision, selected
seven-ID XML sites, direct parent scopes, profile condition, parser/public
states and messages. Duplicate/missing/foreign sources, altered token
boundaries, wrong states or graph ASTs and wrong profile diagnostics fail
the check. The fixed 230/119 classification still has the same ID partition;
its directory condition and parser anchors now distinguish IL020 from object kind.
Neither it nor the separate token-occurrence metric is rescored, and §5.2
remains partial.

```sh
psql -Xq -v ON_ERROR_STOP=1 -v directory_evidence="$work/directory18.csv" \
    -f test/sql/query_graph_ddl.sql
# Repeat in another disposable PG19 database, writing directory19.csv.
python3 -B - "$work" <<'PY'
import sys
from pathlib import Path
import xml.etree.ElementTree as ET
sys.path.insert(0, "test/conformance")
import index
work = Path(sys.argv[1])
index.check_directory_evidence(
    ET.parse(work / "original.bnf.xml").getroot(),
    [work / "directory18.csv", work / "directory19.csv"],
    work / "directory-report.csv")
PY
```

Use the official BNF download/hash check below. A full local index invocation
also accepts repeated `--directory-evidence` options and a `--directory-report`.
These limited commands need no PDF and do not claim a fresh prose/index audit.

The separate `query_minimum` parameter evidence uses the same source
`U&'RETURN $\0301 AS v'` for the C token's UTF-8 byte span and decoded name,
the pre-plan expression tree and the bound public value. It also checks
rejection of U+0378 without claiming a mandated diagnostic for invalid input. The
corrected XML checker connects the required dynamic parameter path to
715 → 621 → 707 → 710 → 713 and instantiates only U+0301 for the external
`identifier extend` rule. Both Unicode 16.0 and 17.0 list U+0301 in
XID_Continue as Mn; the versioned generated tables are checked separately
against the published DerivedCoreProperties files. Neither this single
instantiation nor the rejection establishes all XID/prose conditions.

To collect the evidence, run the following on the database server as the OS
user running a fresh isolated test cluster, with a fresh test database selected:

```sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pggql-parameter.XXXXXXXX")
psql -X -v ON_ERROR_STOP=1 -v parameter_evidence="$work/parameter.csv" \
  -f test/sql/query_minimum.sql
```

The path must be writable by the database server. For each server, keep that
CSV separately until the audit below completes, then remove `"$work/parameter.csv"`
and its dedicated directory. Use the official BNF with the existing bounded
checker (no PDF needed), substituting the two actual evidence paths:

```python
import sys, xml.etree.ElementTree as ET
from pathlib import Path
sys.path.insert(0, "test/conformance")
import index
index.check_extended_parameter(
    ET.parse("original.bnf.xml").getroot(),
    [Path("parameter18.csv"), Path("parameter19.csv")])
```

This bridge is outside the fixed 298-program corpus and does not change
249/327, the 78 missing IDs, the 1,072 site denominator, or the token and
separator reports. The full index also accepts repeated `--parameter-evidence`
options. No §5.2 verdict follows from this bounded example.

### Bounded non-ASCII decimal digit bridge

The separate `other_digit_bridge.sql` checks `RETURN 5 AS v`, the same source
with U+0665, and the same source with U+104A5. The corrected original XML
derives a query specification and the required RETURN/numeric path through
629 → 664 → 665 → 671 → 673 → 778; the two non-ASCII occurrences instantiate
external production 782. The ASCII control selects standard digit instead.
This is a written unsigned decimal integer, without optional numeric suffix,
scientific notation or optional expression parents. The checker verifies the
official XML hash and the Unicode 16 and 17 UnicodeData hashes, then checks
the selected code points are `Nd` with decimal value 5. U+00B2 is `No`,
and its separate public rejection does not establish a prescribed diagnostic.

The same source is collected from the real C scanner, pre-plan C expression
tree and public `gql.request`; the integer carrier here is JSONB. Expected
byte spans, scanner kind, original spelling, normalized scanner text and
integer value are fixed independently of those observations. The two
non-ASCII numeric spans are `[7,9)` and `[7,11)`, respectively, and their
scanner text, AST numeric and public value are all 5. The fixture checks
`gql.flag` is empty, but that alone does not establish mandatory status; its
graph context uses an independently created ANY graph. This is not a
Unicode-version-wide test, nor does it test Unicode synchronization.

Every CSV row also records the observed `server_version_num` and
`unicode_version()`. The public checker requires exactly two files, one
consistent PG18/Unicode16.0 observation and one PG19/Unicode17.0 observation,
in either order; patch versions are not fixed. Missing files, duplicated
observations and inconsistent or mismatched versions are rejected regardless
of file names. The three sources and their byte/value expectations remain
identical across these two independently collected observations.

From the repository root, with the two existing test images available:

```sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pggql-other-digit.XXXXXXXX")
curl -fsSL 'https://standards.iso.org/iso-iec/39075/ed-1/en/ISO_IEC_39075(en).bnf.xml' -o "$work/original.bnf.xml"
curl -fsSL https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt -o "$work/UnicodeData16.txt"
curl -fsSL https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt -o "$work/UnicodeData17.txt"
for pg in 18 19; do
  TMPDIR="$work" ISOLATION= TAP_TESTS= TEST_BASE_IMAGE="pggql-q196-resume:$pg-bookworm" \
    sh tools/run-container-test.sh psql -Xq -v ON_ERROR_STOP=1 \
    -f test/sql/other_digit_bridge.sql > "$work/pg$pg.log" 2>&1 || exit 1
  sed -n '/^OTHER_DIGIT_EVIDENCE_BEGIN$/,/^OTHER_DIGIT_EVIDENCE_END$/p' "$work/pg$pg.log" |
    sed '1d;$d' > "$work/pg$pg.csv"
done
python3 -B - "$work" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "test/conformance")
import index
work = Path(sys.argv[1])
index.check_other_digit(work / "original.bnf.xml",
                        [work / "UnicodeData16.txt", work / "UnicodeData17.txt"],
                        [work / "pg18.csv", work / "pg19.csv"])
PY
```

Remove this dedicated directory after checking it. The bridge adds no entries
to the existing 298-input, 249/327, 78-missing, 1,072-site or token/separator
metrics. It does not cover the remaining Nd repertoire, other numeric
positions, full prose conditions or §5.2; its verdict stays partial.

### Bounded implicit RETURN alias bridge

`return_alias_bridge.sql` connects `MATCH (n:N) RETURN n` and its explicit
`AS n` counterpart to the corrected XML branch 131 `rhs/2` (absent/present),
the real pre-plan C expression and alias, and the same public node values.
The existing public implicit-name regression does not expose that C alias.
The expression observer's optional second argument reports it without adding
ORDER BY, NEXT, LET or a new observer. Its original one-argument form is unchanged.

The checker pins the original official BNF hash and replays both complete
query derivations through 33/38/101/107 and 128/129/130/131. In both cases the
C observation is `VAR[n] AS n`, corresponding to the §14.11 SR8(a) rewrite.
`MATCH (n:N) RETURN TRUE` also derives in BNF, but must be rejected under
SR8(b), not by pretending its optional alias is syntactically mandatory.
The normative classification is based on the coordinator's separate 2024
and complete Cor.1 review; Cor.1 does not change SR8–9.

The fixture creates two N nodes with values 7 and 11 and an unrelated node.
It compares projected identities to the stored N identities and checks the
public property values. Both flagger forms must report only GA04 at position
1 for the named MATCH. The alias itself adds no diagnostic. These programs
serve as extension controls for the syntax bridge.
The checker requires independently collected, internally consistent PG18
and PG19 server versions, all three cases and their exact observations.
This tests the RETURN syntax boundary only, not the unresolved interpretation
of the initial named MATCH heading in §§16.3/22.13.

From the repository root, collect each ordinary Bookworm image sequentially:

```sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pggql-return-alias.XXXXXXXX")
curl -fsSL 'https://standards.iso.org/iso-iec/39075/ed-1/en/ISO_IEC_39075(en).bnf.xml' -o "$work/original.bnf.xml"
for pg in 18 19; do
  TMPDIR="$work" ISOLATION= TAP_TESTS= TEST_BASE_IMAGE="pggql-q196-resume:$pg-bookworm" \
    sh tools/run-container-test.sh psql -Xq -v ON_ERROR_STOP=1 \
    -f test/sql/return_alias_bridge.sql > "$work/pg$pg.log" 2>&1 || exit 1
  sed -n '/^RETURN_ALIAS_EVIDENCE_BEGIN$/,/^RETURN_ALIAS_EVIDENCE_END$/p' "$work/pg$pg.log" |
    sed '1d;$d' > "$work/pg$pg.csv"
done
python3 -B - "$work" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "test/conformance")
import index
work = Path(sys.argv[1])
index.check_return_alias(work / "original.bnf.xml",
                         [work / "pg18.csv", work / "pg19.csv"])
PY
```

Remove this dedicated directory after checking it. The bridge is separate
from the fixed 298 inputs, 249/327 production IDs, 78 missing IDs, 1,072
sites and the token/separator metrics. It changes no scope or verdict.

### Bounded quoted-character repertoire bridge

The separate `quoted_repertoire_bridge.sql` connects the same mandatory
source to a corrected XML program, actual C token spelling/UTF-8 byte spans
and decoded bytes, pre-plan C expression/alias, public value, and graph-free
and graph-aware flags. It uses two string delimiters and two delimited-alias
forms without a delimited-variable reference, ORDER BY or optional GL11.
Its 432 cases comprise all 95 printable ASCII characters in each form,
raw U+00E9 and U+1F600, raw and escaped TAB/LF/U+FEFF/U+0378, and
comment-looking contents, separated quote pairs and a separated escape.
Matching delimiters are doubled and reverse solidus escaped; other printable
characters are written directly. The successful cases are 210 string and
196 identifier inputs; 26 cases reject at the lexer or parser. In particular,
the double-quoted identifier's lexer can accept a decoded forbidden character
which its identifier parser then rejects. This is not a scanner rejection.

The XML derivation selects query/RETURN parents and 632 or 711. Raw selected
GQL language characters expand through 772/773 and, where applicable, 783
to the named terminal; doubled and escaped characters follow their own branches.
For raw spaces, 784 is checked against its U+0020 `unicode` attribute:
the official XML spells its text using a nonbreaking display placeholder,
which this *local derivation copy* normalizes to U+0020 after checking both.
Other selected raw characters instantiate opaque 814; 643/647 likewise require
bounded external substitutions. These substitutions reflect the separate
coordinator review of 2024 §21.2 SR23–42, §21.3 SR4–8 and §21.4 SR1–3,
with no applicable Cor.1 change, and do not purport to derive prose from XML.
UnicodeData 16/17 hashes and categories independently check the bounded
non-ASCII/control choices. They are not a full Unicode repertoire proof.

The raw ASCII loop covers each special character as quoted content where
allowed, not as evidence that an excluded optional production containing
that token is mandatory. The backslash and the active quote instead follow
the escape/doubling branch. U+FEFF is allowed here in string contents and
rejected in decoded identifiers; raw U+0378 is rejected in both, while
its escape is accepted only in strings. U+0000 is excluded from this
observer because it requires a framed carrier; the existing `quoted_literals`
test separately covers it. The comment-looking sequence stays within one
quoted token; split tokens and whitespace within an escape are negative
controls. This does not close the §5.2 prose or full scanner proof.

With the ordinary Bookworm images, from the repository root:

```sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pggql-quoted-repertoire.XXXXXXXX")
curl -fsSL 'https://standards.iso.org/iso-iec/39075/ed-1/en/ISO_IEC_39075(en).bnf.xml' -o "$work/original.bnf.xml"
curl -fsSL https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt -o "$work/UnicodeData16.txt"
curl -fsSL https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt -o "$work/UnicodeData17.txt"
for pg in 18 19; do
  TMPDIR="$work" ISOLATION= TAP_TESTS= TEST_BASE_IMAGE="pggql-q196-resume:$pg-bookworm" \
    sh tools/run-container-test.sh psql -Xq -v ON_ERROR_STOP=1 \
    -f test/sql/quoted_repertoire_bridge.sql > "$work/pg$pg.log" 2>&1 || exit 1
  sed -n '/^QUOTED_REPERTOIRE_BEGIN$/,/^QUOTED_REPERTOIRE_END$/p' "$work/pg$pg.log" |
    sed '1d;$d' > "$work/pg$pg.csv"
done
python3 -B test/conformance/quoted_repertoire_bridge.py "$work/original.bnf.xml" \
  "$work/UnicodeData16.txt" "$work/UnicodeData17.txt" "$work/pg18.csv" "$work/pg19.csv"
```

The checker requires consistent distinct PG18/Unicode16 and PG19/Unicode17
observations and rejects changed sources, states, token spans, decoded bytes,
ASTs, values and flags. Remove the dedicated directory afterwards. This bridge
is separate from the fixed 298/249/327/78/1,072 and token/separator metrics;
no verdict or scope changes follow.

### Bounded regular-identifier bridge

`identifier_bridge.sql` uses one graph-independent mandatory query family:
`RETURN TRUE AS <name> ORDER BY <name>`. Its material Boolean result is
exactly one true row. A terminal bare-alias sort needs neither GQ14 nor
GQ16 here, and there is no MATCH, open property, graph setup or GA04 domain.
The corrected XML selects query/ambient-query parents and expands both the
written RETURN alias (132) and sort key (283) through identifier 706 and
regular identifier 709 into external start 712 and extend 713. The bounded
external substitutions come from hash-pinned UnicodeData and
DerivedCoreProperties, not Python's identifier rules or C token kinds.

The four names are ASCII `a`, U+03B1 U+0308, U+10940 U+0308, and
continuation-only U+0308 followed by `a`. Greek alpha is XID_Start and
combining diaeresis is XID_Continue but not XID_Start in both versions.
Sidetic U+10940 is unassigned in Unicode16 but Lo/XID_Start in Unicode17.
Thus the same Sidetic source must reject on PG18/Unicode16 and accept on
PG19/Unicode17; the leading combining mark rejects on both. Two additional
controls define each non-ASCII alias but reference the different valid name
`a`. Where that alias is supported, the real scanner and C parser accept
the whole source, but public planning rejects the undefined reference.
This distinguishes actual alias resolution from merely returning a constant
or accepting any sort name on a one-row input. Rejection codes are recorded
as observations, not prescribed diagnostics for invalid input.

Detailed real C tokens retain both alias occurrences. The Greek name spans
bytes `[15,19)` and `[29,33)`; the Sidetic name spans `[15,21)` and `[31,37)`.
The optional detailed form of the existing regression-only sort helper
records the actual projection expression/alias and sort reference before
planning. Its old one-argument form is unchanged. The checker compares all
spelling, byte spans, AST names, public Boolean values and separate
scanner/parser/public states, and requires one internally consistent
observed PG18/16.0 CSV and one PG19/17.0 CSV regardless of filenames.
The public SQL carrier is Boolean. The corrected mandatory Boolean and
alias-reference derivations, not an empty feature list alone, establish the
bounded syntax scope.

Collect with the same two-image runner and dedicated `mktemp` pattern above,
replacing the SQL filename with `test/sql/identifier_bridge.sql` and the
CSV markers with `IDENTIFIER_EVIDENCE_BEGIN`/`IDENTIFIER_EVIDENCE_END`. Also
download the official
`https://www.unicode.org/Public/16.0.0/ucd/DerivedCoreProperties.txt` and
`https://www.unicode.org/Public/17.0.0/ucd/DerivedCoreProperties.txt` as
`DerivedCoreProperties16.txt` and `DerivedCoreProperties17.txt` inside that
directory. Then run:

```python
index.check_identifier_bridge(
    work / "original.bnf.xml",
    [work / "UnicodeData16.txt", work / "UnicodeData17.txt"],
    [work / "DerivedCoreProperties16.txt", work / "DerivedCoreProperties17.txt"],
    [work / "pg18.csv", work / "pg19.csv"])
```

This is neither the existing parameter-710 witness nor an XID repertoire
sweep. It checks finite external-condition instantiations and exact regular
identifier spellings; it does not prove all identifier/prose conditions or
collect prefixes for rejected scans. The 298 inputs, 249/327, 78 missing,
1,072 sites, other occurrence metrics and §5.2 partial verdict are unchanged.

The same observer also carries two separate, ASCII-only probes for the
previously unconnected **pre-reserved word** alternative 718: `ABSTRACT`
and the longer regular identifier `ABSTRACTx`, each in both alias positions
of `RETURN TRUE AS <name> ORDER BY <name>`. The first is a valid lexical token
but not a valid bare alias; its real scanner succeeds while its C parser and
public request reject. The second must remain one complete identifier and
return true. The independent token audit expands 704 → 705 → 716 → 717 →
718 for each `ABSTRACT` occurrence and the competing 705 → 709 route for
`ABSTRACTx`, checking both complete spellings and byte intervals. The
accepted longer-name query also has its complete mandatory Boolean/alias
XML derivation checked. No accepted program derivation through 718 is claimed:
pre-reserved words are excluded from required bare-name positions.

The existing keyword regression already checked public rejection; this adds
the missing individual lexical-branch, C token and parser correspondence,
not a product fix or a new pass verdict. The fixed 78-ID program inventory
still includes 718. Earlier parameter710, Nd782, XID712/713 and catalog
bridges likewise remain separately scoped evidence rather than changes to
that fixed denominator. Separator and other token bridges do not establish
this pre-reserved alternative.

### ASCII non-reserved keyword family

`keyword_bridge.py` reuses the non-reserved binding-name list in
`query_minimum.sql` and the existing `identifier_bridge.sql` observer template,
without introducing a second positive list or changing either SQL fixture.
It selects one existing ASCII spelling of each of the 47 words in corrected
BNF719. The extra NaN and non-ASCII names in that fixture are outside this
family. Each word supplies a graph-free `RETURN TRUE AS name ORDER BY name`.
Thus named MATCH, graph property domains and Unicode-version-specific
identifier predicates do not supply the acceptance oracle.

The checker derives both alias/reference token occurrences through
704 → 705 → 716 → 719 and checks the exact keyword terminal choice for all
47 alternatives (94 occurrences). It separately derives each whole program,
including the explicit alias in 131/132, the ORDER BY option, single sort
key and omitted direction/null ordering in 281/282. The program chart's
regular-identifier substitution remains bounded ASCII evidence, not an XID
proof. There is no repetition inside a BNF719 keyword alternative.
The existing detailed scanner and pre-planning sort-AST observer compare
source spans/spelling with the alias and variable-reference names; public
execution must produce exactly one true Boolean and no optional flags.
This connects `next_token`, `reserved_identifier`, `parse_result_items`
and `parse_sort_key` without changing those implementations.

Two controls distinguish lexical classification from name admissibility
and resolution: Cor.1's reserved `TYPE` is a valid token but fails parsing
as a bare alias; a valid non-reserved alias followed by a different valid
reference passes tokenization and the syntax observer but fails public
planning. The latter diagnostic is a local observation, not a normative
diagnostic-code assignment. Existing same-input token evidence covered only
some BNF719 alternatives, while `check_keywords` checked set membership
against the broader named-MATCH regression, not this occurrence/AST bridge.

With the pinned official BNF downloaded as above, generate into a dedicated
temporary directory and run in fresh normal PG18 and PG19 databases:

```sh
python3 -B test/conformance/keyword_bridge.py "$work/original.bnf.xml" --write-sql "$work/keywords.sql"
psql -Xq -v ON_ERROR_STOP=1 -f "$work/keywords.sql" > "$work/keywords18.log"
# Repeat against PG19, writing keywords19.log.
for pg in 18 19; do
  sed -n '/^IDENTIFIER_EVIDENCE_BEGIN$/,/^IDENTIFIER_EVIDENCE_END$/{ /^IDENTIFIER_EVIDENCE_/d; p; }' \
    "$work/keywords$pg.log" > "$work/keywords$pg.csv"
done
python3 -B test/conformance/keyword_bridge.py "$work/original.bnf.xml" "$work/keywords18.csv" "$work/keywords19.csv"
```

Each export has 49 rows: 47 positive names and two controls. The schema and
observer are unchanged from the identifier bridge. Unicode version is
informational metadata, not a pass/fail gate in this ASCII-only check.
This finite family does not cover all keyword casings, all identifier
contexts, source derivations or §5.2. It neither recounts nor reduces the
fixed 298/249/327/78/1,072 baseline, and §5.2 remains partial.

### Fixed missing-set inventory

| Fixed baseline group | IDs | Still without an XML derivation |
| --- | --- | --- |
| Open catalog | 11 | None |
| Root catalog paths | 5 | None |
| Reference contexts | 3 | None; 234 is reached by mandatory CASE operand 471 choice 2 |
| Predicates | 10 | None |
| String functions | 6 | None |
| Parameters | 7 | 710: unquoted extended identifier/XID condition |
| Non-root catalog paths | 7 | 294–296, 606, 608–609, 728: directory/schema facilities and IL020=0 |
| Generated catalog names | 2 | 301, 612: implicit open type construction is not an explicit named-type input |
| Type descriptors | 10 | 359, 361–363, 368–371, 373, 377: required type semantics do not make excluded written type contexts mandatory |
| External/prose roots | 8 | 605, 622, 628, 662, 708, 757–758, 772: no required written-parent derivation established |
| Token repertoire | 21 | 704–705, 716–719, 721, 755–756, 759, 763–767, 773–776, 783–784: atomic program tokens do not expand the full token grammar |
| Unicode external | 4 | 712–713, 782, 814: versioned XID/Nd/language-character conditions |
| Feature-token arms | 25 | 720, 723, 731–732, 734–737, 741, 743, 745–748, 749–753, 789, 797, 801, 804, 808, 811: inspect each reported written-parent scope; lexical union membership alone does not establish a minimum program |

This is a fixed missing-set inventory, not a new coverage denominator.
Unconnected IDs include both external proof obligations and optional-parent
contexts; absence is not evidence of a parser defect. The new fixtures exposed
no mandatory parser defect, so production parser/lexer behavior is unchanged.
Only regression-only token/AST collectors were extended.

#### External/prose root parent inventory

`external_root_profile` runs with the fixed GC04/GG01 profile. It verifies
the corrected official XML's exact incoming and outgoing BNF-reference
paths, the explicit `seeTheRules` RHS for both 757 and 758, the fixed
eight-ID group, and the existing scope gates. The reference-path check does
not interpret choice, option, repeat or group wrappers, prove a syntax
derivation, or independently establish the scope decisions. It distinguishes
a required child used elsewhere from a derivation of the unparented wrapper
itself:

| ID | Corrected XML route and selected-profile stop |
| --- | --- |
| 605 | `authorization identifier -> identifier`; no incoming BNF parent. IV015 and 4.2.4.2 D1 use the SQL session principal; `authorization_name` tests that environment, not written GQL authorization-name syntax. |
| 622 | No incoming parent. Its choice is `element variable` or `path or subpath variable`; the element variable is also used by required 203, while 623 is excluded by G004/G048. That separate use does not derive wrapper 622. |
| 628 | `value specification (456) -> literal (choice 1 or 2)` is its only incoming route. 456 is excluded because its value-specification contexts are optional session/procedure bindings under ID061/ID062. Mandatory numeric and general literal inputs elsewhere do not derive 628. |
| 662 | `456 -> 628 (choice 1) -> signed numeric literal`; 628 is required in isolation but its only incoming path is the excluded 456. Mandatory numeric-expression routes use other productions, so they do not witness 662. |
| 708 | No incoming parent. Its alternatives are regular or extended identifier. Those children also enter required 706 (`identifier`) and 707 (`general parameter reference`) respectively; the paths bypass wrapper 708, and token observations alone do not derive it. |
| 757 | Opaque `seeTheRules` RHS and no incoming parent. IV023 with §21.3 SR7 selects U+0020 truncation in the fixed-width string carrier; existing `query_type_resolution/string_sites` evidence exercises the value rule, not GQL syntax for 757. |
| 758 | Opaque `seeTheRules` RHS and no incoming parent. §21.3 SR10 constrains bidi controls in comment content on the required 755 → 759 → 763 → 766 route. Existing token/line-separator evidence checks first-closer behavior and all nine forbidden controls as prose constraints; it does not derive 758. |
| 772 | No incoming parent. Its choice is GQL language character or other language character. §21.4 SR1 and the existing terminal/repertoire probes exercise the external scalar predicate through lexical input, not a program production that references 772. |

Thus 628 and 662 have an XML parent chain, but it stops at excluded 456;
622's element-variable child and 708's identifier branches have required uses
outside their wrappers. The other four are external/prose constraints with no
incoming BNF parent. Existing `identifier-decisions.csv`,
`literal-decisions.csv`, `quoted-decisions.csv`, `delimiter-decisions.csv`
and `prose-session.csv` retain their separate runtime/prose evidence. This
inventory neither reruns those probes nor promotes their evidence into a
program derivation. No root in this group was shown to have a new mandatory
written entry; the eight IDs remain in the fixed missing set.

For the 25 feature-token arms, `feature_arm_profile` checks all 76 direct
references in the corrected official XML against the fixed parent names,
occurrence paths and existing scope/reason decisions under the selected
GC04/GG01 profile. Each ID has one reference in required lexical union 721
or character repertoire 783; the other 51 references are in parents the
existing ledger excludes. This is a direct-parent inventory, not an
independent proof of every scope decision. The separate scope analysis below
addresses parents 338, 346, 348, 349 and 771.
Membership in 721 or 783 alone does not establish a written minimum-program
witness. Conversely, these checks do not exclude indirect occurrences through
opaque character predicates, such as quoted text. Those routes remain open.

The normal XML derivation check runs this audit; to inspect its complete
per-ID partition independently, with the original official XML as `BNF_XML`:

```sh
PYTHONDONTWRITEBYTECODE=1 BNF_XML=/path/to/official.bnf.xml python3 - <<'PY'
import os
import sys
import xml.etree.ElementTree as ET
sys.path.insert(0, "test/conformance")
import index
for ordinal, (name, lexical, excluded) in index.feature_arm_profile(
        ET.parse(os.environ["BNF_XML"]).getroot()).items():
    print(ordinal, name, "lexical:", *lexical, "excluded:", *excluded)
PY
```

This static audit is not a new runtime or XML derivation witness and does not
change the 298-input, 249/327, 78-missing or 1,072-site baseline. No conclusion
is drawn about §5.2 as a whole.

#### Edge and key-label parent scope

The corrected XML routes 338 through undirected edge pattern 335, and 349
through undirected endpoint pair 347. Section 18.3 CR1 requires GH02 for
both. Directed endpoint pair 346, and the arrow alternative of connector
348, occur through the edge type phrase 325. Its two endpoint references
are aliases; section 18.3 SR2(b) prohibits those aliases in an edge type
specification directly inside a closed edge reference type. This does not
exclude the separate directed edge *pattern* with inline node references.

Both edge forms can occur in an explicit nested graph type 309: CREATE
GRAPH's `of graph type` route needs GG02 and the inline route additionally
needs GG03 under section 12.4 CR4–5; CREATE GRAPH TYPE needs GG02 under
section 12.6 CR1. A nested type inside an explicit closed graph reference
type needs GV60 under section 18.9 CR45. Other closed edge reference routes
must be considered separately; no blanket GG02 or GV60 gate is asserted
for written closed node or edge reference types.

Production 771 `implies` has exactly two direct XML parents: node key label
set 320 and edge key label set 329. Written key label sets require GG21
under sections 18.2 CR2 and 18.3 CR3, even when the optional label phrase
is absent. In addition, sections 18.2 SR2 and 18.3 SR2(a,c,d) restrict
key label sets in the directly enclosing closed node or edge reference
contexts. Neither optional MATCH modes nor a separate inference feature
are direct parents of 771. The arrow's separate presence in lexical union
721 does not establish a written key-label-set witness.

Cor.1 section 24.7 requires GC04 to imply at least one of GG01/GG02, and
GG02 to imply at least one of GG20–GG23; it does not make GG02, GG21 or
GH02 follow from this selected GC04/GG01 profile. Cor.1 also changes nearby
alias and type-label rules but does not change the cited restrictions.
The scope reasoning does not cover opaque character predicates or prove
every possible lexical occurrence, and adds no program or runtime witness.

The MATCH fixture derives the written nodes, full-edge directions, label
operator tree and property pairs from XML and compares them with the C
tree before planning. For WHERE it compares the XML-derived condition's
tokens with a restricted C equality tree. Its graph has distinct endpoint
and label sets, so
reversing a direction or changing the precedence of `&`, `|` and `!` changes
the public values. It includes a two-edge concatenation, both `IS` and `:`,
WHERE and property-list fillers, zero/one/multiple extra property pairs, and
three malformed inputs. The valid inputs also check that the flagger reports
no feature, but an empty flag list is not proof of minimum-profile status.
The tested required productions include 195, 202,
204–213, 215, 219, 224–230 and 232. The single derivation chosen by the
recognizer does not visit required 234 (element variable reference); it
remains unconnected by this fixture, but is connected by the element-CASE
expression fixture. The mandatory implicit YIELD use of 234
is a semantic construction, not a written reference. Explicit labeled,
directed, same-element, element-ID and related predicate routes are
classified outside the minimum profile (G100 and G110–G115).
Production 212's tested alternatives are left, right and any direction;
undirected, mixed-direction and abbreviated forms require excluded features
G043–G045. Production 230's wildcard is excluded by G074. Unvisited syntax,
other combinations and prose constraints remain open.

The aggregate fixture connects required productions 479, 480, 482 and 483:
COUNT star, the five minimum general functions, both quantifiers and omission,
their delimiters and the numeric operand. It checks six malformed forms.
The XML-selected numeric subtree and the C AST agree on function, operand
tree and effective quantifier, and SQL checks each public value. Both omitted
and explicit ALL have `distinct == false` in C; their written distinction is
checked by XML and C token spans, not preserved in the AST. Each aggregate
receives a unit input, so these results do not prove duplicate elimination
over a multirow group. No bare NULL, CAST or explicit GROUP is used; ID085
and grouped behavior remain separate. Binary set functions are excluded by
GF11; COLLECT_LIST and STDDEV alternatives are outside the minimum profile
(GF10/GV50 and GF11). There is no repetition in the four aggregate
productions themselves; expression repetitions and other operands remain open.
One strict extractor supplies recognition, AST/value checks and runtime
evidence checks. A malformed, duplicated or unrecognized fixture row fails
the extraction instead of disappearing from a regular-expression subset.

The expansion replay alone checks a compiled CFG against itself. A separate
interpreter now checks each selected named expansion directly against the
corrected XML: it flattens only synthetic CFG nodes, preserves named child
boundaries and interprets XML choices, one-or-more repetition of the preceding
atom, optional portions and nested groups without calling the CFG compiler.
A regression supplies a self-consistent corrupted CFG to ensure the XML
audit rejects the missing required group. Lexemes are audited before their
atomic insertion into the program chart. Identifier folding and the bounded
ASCII character predicates remain explicit external substitutions; scientific
case equivalence and doubled-quote adjacency constraints are not new proofs of
the corresponding prose rules.

| Rule | Evidence now available | Remaining condition |
| --- | --- | --- |
| L1.1: selection | Every accepted fixture's selected XML alternatives; CASE, arithmetic, character and sort AST checks before planning | Every reachable mandatory alternative, including ambiguity and its concrete C parser branch |
| L1.2: repetition | Independent XML repetition-unit checks; ordered CASE branches and COALESCE arguments, sort lists and decimal lexemes | Every reachable repetition, unbounded sizes and nullable repeated portions |
| L1.3: optionality | Omitted/present XML-site observations; CASE ELSE, numeric signs, direction and NORMALIZE defaults in the C fixtures | Every optional arm and its interactions; no inference from an unvisited arm |
| L1.4: groups | Direct interpretation of nested XML groups; ordered operands, grouping and nested character-function C trees | All mandatory nested groups and their C boundaries |
| L1.5: re-expansion | Named XML child boundaries and leftmost CFG replay; C token categories/byte spans on all 298 inputs, public acceptance and existing value assertions | Complete source repertoire/tokenization, original identifier spelling outside the selected fixtures, complete C production trace and all derivations |

All five verdicts remain **partial**. The initial grammar fixture supplies
public acceptance decisions, not a complete C AST or a value oracle for every
program. Literal examples compare lexical boundaries and public values but
not the complete program AST. AST probes cover selected expression subtrees,
not every enclosing production. Negative fixtures are individual counterexamples
and do not establish rejection completeness. Empty feature flags do not
discharge any of these missing conditions.

To inspect every operator site, including unobserved ones, run the usual index
command with `--derivation-report "$work/operators.csv"`, where `work` is a
fresh `mktemp -d` directory below `$TMPDIR`. The CSV contains numeric production
ordinals and XML child-index paths, not standard text. `parent_scope` comes from
the current ledger; a required parent may still contain optional-feature arms.
`sampled` means only that the expected local outcomes occurred in selected
expansions. `partial`, `unverified` and `external` retain the missing outcomes
or opaque constraints. These are audit states, never rule verdicts. Witness IDs
identify the corpus, one-based row and expected validity; lexical observations
from rejected programs can also appear. Neither this inventory nor its counts
establish exhaustive branch coverage.

Add `--required-site-report "$work/required-sites.csv"` to emit one row per
XML site of each required production, including the corrected production
ordinal, XML child path, expected/observed branch outcomes and the fixture
witnesses. `c_ast_witnesses` is populated only when the supplied runtime CSVs
have passed validation, and means the production occurs inside a subtree
checked by an explicit pre-planning C AST fixture. A blank cell means this
corpus does not connect that production to such an AST witness; it does not
mean the parser lacks the production. Conversely, an XML `sampled` site is
not proof that every alternative is implemented. The simple-CASE fixture
connects productions 466, 468, 471, 472 and 473 and samples the listed
selection, repetition, grouping and ELSE-option sites; unselected optional
predicate alternatives remain visible as unverified.
`site_c_ast_witnesses` intersects that production-level list with the XML
site's witnesses. It requires the same fixture input on both sides, but does
not identify a particular occurrence when a production appears more than
once; a nonempty value is not a full C trace of that site.
`token_witnesses` and `site_token_witnesses` similarly record the bounded
quoted-token fixture and its same-input intersection with XML site witnesses.
They are lexer evidence, not AST witnesses, and do not trace an individual
occurrence when a production appears repeatedly.

In a disposable database with the candidate installed, export the actual C
token traces and existing pre-planning AST results from the same SQL loops:

```sh
psql -Xq -v ON_ERROR_STOP=1 -v derivation_evidence="$work/pg18.csv" \
    -f test/sql/query_binding_tables.sql
# Repeat against PG19, writing "$work/pg19.csv".
python3 -B test/conformance/index.py "$ISO_PDF" "$ANNEX" \
    --derivation-report "$work/operators.csv" \
    --required-site-report "$work/required-sites.csv" \
    --runtime-evidence "$work/pg18.csv" --runtime-evidence "$work/pg19.csv" \
    > "$work/index.csv"
cmp "$work/index.csv" test/conformance/2024.csv
```

For the bounded grammar audit alone, the PDF and other annexes are unnecessary.
Download the unchanged public BNF directly into the dedicated temporary
directory, not from another checkout:

```sh
curl --fail --location \
    'https://standards.iso.org/iso-iec/39075/ed-1/en/ISO_IEC_39075(en).bnf.xml' \
    -o "$work/original.bnf.xml"
printf '%s  %s\n' \
    24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f \
    "$work/original.bnf.xml" | shasum -a 256 -c -
python3 -B - "$work" <<'PY'
import sys
from pathlib import Path
import xml.etree.ElementTree as ET
sys.path.insert(0, "test/conformance")
import index
work = Path(sys.argv[1])
grammar = ET.parse(work / "original.bnf.xml").getroot()
cases = list(index.corpus_cases(Path("test/sql/query_binding_tables.sql").read_text()))
old = [case for case in cases if case.corpus not in ("expression", "catalog")]
index.check_derivations(grammar, cases=old,
                        required_site_report=work / "old230.csv")
index.check_derivations(grammar,
                        runtime=[work / "pg18.csv", work / "pg19.csv"],
                        required_site_report=work / "required-sites.csv",
                        syntax_group_report=work / "syntax-groups.csv")
PY
```

This uses the preceding actual PG18/19 exports. For a static-only audit,
explicitly omit `runtime`; AST/token witness columns then remain blank.
The existing correction interpreter still applies Cor.1 to its in-memory
copy. This limited command does not claim a fresh PDF/prose/ledger-index audit.
`old230.csv` can be compared byte-for-byte with a saved report from the
230-input baseline; do not compare static and runtime-populated columns.
Remove the dedicated temporary directory after inspecting the reports.

The export uses server-side `COPY`, so its absolute path must be writable by
the disposable server. SQL assertions compare public values with the existing
fixture oracles. The indexer requires all 298 runtime rows exactly once, checks
both public acceptance and rejection, compares all C lexeme ranges with the
independently recognized source, checks decoded bytes for the lexical fixture,
and compares available C shapes with the
XML-checked fixtures. Evidence CSVs do not attest the installed library or the
server version: record the candidate fingerprint, version and successful
targeted regression separately. Delete the temporary directory after review.

The same index check derives the English descriptions of the server
conditions from the condition XML. Its digest is compared with the one
used by `query_minimum/status_descriptions` on the actual C lookup. Client
overrides are checked separately. The private commit subclass 40PGA is
outside the standard dictionary.

## Unit aggregate execution

Under §14.11 GR3b and §4.8.2, an ungrouped RETURN evaluates its items in
a child context for each incoming binding occurrence. The aggregate sees
a unit table; multiple MATCH rows do not form one implicit group. Explicit
GROUP BY requires GQ15. §20.9 GR5b eliminates each reached NULL operand
with 01G11 before RETURN DISTINCT (§14.11 GR4); ordering by a projected
alias does not reevaluate the aggregate. Terminal aggregate sort keys
require GF20 and are not minimum-profile evidence.

The libpq `request_unit_averages` check in `test/client.c`, run by
`test/t/005_client.pl`, verifies values and per-occurrence warnings for
constant exact AVG operands inside arithmetic, implicit ALL, explicit ALL
and DISTINCT, an empty input, a skipped CASE condition, RETURN DISTINCT
with alias ordering, and a completed EXISTS child. Exact unit AVG uses
the same local-table reduction as other aggregates rather than an
uncorrelated scalar shortcut. These checks do not establish exhaustive
operand descriptors, intermediate ranges or all nested diagnostic paths;
§20.9 SR6, SR8, GR3 and GR5 remain partial.

## Counting

- `BNF` is a production in document order. `SR`, `GR` and `CR` identify
  top-level numbered syntax, general and conformance rules. A compound
  rule only earns a pass once its applicable branches have been reviewed.
  A single observed branch cannot discharge the other branches.
- `L` identifies numbered concept lists by list and item. `P` identifies
  independent obligations in unnumbered prose using local ordinals.
  `TEXT` is a temporary index marker for a leaf section. Each marker
  is replaced by its individually classified `D` rows from the three
  `prose-*.csv` files. Each section starts at D1. An entry with scope
  `reference` explains descriptive text or cross-references an existing
  obligation. These rows have no verdict and earn no credit. Missing
  sections, duplicate keys and gaps in numbering fail validation.
- §23.1 uses condition codes. §24.2 has separate items for the overall
  model, semantics, feature selection, synchronized Unicode standards,
  supported property types and the four mandatory property families.
  The GC04/GG01 verdict depends on the required rules in §§12.1, 12.4,
  12.5, 17.1–3 and 17.6. The property set also requires each of the four
  mandatory families to pass. A missing prerequisite blocks the claim.
- Feature-dependent restrictions, including two implicit `ICR` gates,
  are recorded separately. Three restrictions are relaxed by the profile.
  Exclusions apply to specific optional paths, including their dependency
  chains. Support for an extension does not itself select that feature.
  The five unconditional restrictions count as requirements.
- `section_choices` lists implementation decisions referenced by the section.
  It does not imply each decision applies to every rule in the section.

The scope tables and `*decisions.csv` serve different purposes. The first
link rules to specific SQL assertion blocks or TAP files. The second give
the reviewer's verdict and rationale. Audit these links whenever a rule,
test or implementation changes. A witness only means its suite passed
on **both** servers. Unicode witnesses also require synchronized corpus
logs. A `pass` needs both a witness and a favorable review. A `partial`
or `fail` verdict remains visible without a successful test run.

`rules.csv` records the join by rule. `sections.csv` groups it by section.
`result.json` records the test input fingerprint, review input digest, rule table digest,
log digests and counts. The input digest covers the engine and test inputs, not the
reviewer's judgment or external images. The following ratios are separate.

| Metric | Numerator | Denominator |
| --- | --- | --- |
| observed_percent | Required items with an executed witness | Classified required items |
| classified_pass_percent | Confirmed passes | Classified required items |
| progress_percent | Confirmed passes | Classified required items plus pending review units |
| conformance_percent | Confirmed passes | Final required items after review |

The last value remains `null` until scope review is complete and every
required item has a final pass or fail verdict on a paired run. The denominator changes when a review identifies new obligations or corrects the scope. `--require-complete` exits
unsuccessfully unless every required item passes and no review unit is
pending. These are project metrics and do not establish certification.

## Binary64 midpoint corpus

In a fresh disposable database with the candidate library installed,
run `python3 test/conformance/float_midpoints.py | psql -Xq`. The test
rolls back the extension and graph after checking both signs of exact
decimal midpoints and their neighbours across 2,047 finite exponent
bins. It exercises the numeric suffix of a dynamic COALESCE. It does
not enumerate all significands or count as another conformance rule.

Run the additional transition corpus separately in a fresh database with
`python3 test/conformance/float_midpoints.py --transitions | psql -Xq`.
Its 12,282 signed cases cover each of the 2,046 changes between finite
exponent fields and the last adjacent finite pair. For each pair the
generator takes the exact midpoint and one decimal neighbour on each
side. The same expected bytes check searched CASE, simple CASE, static
COALESCE and an open property followed by a numeric suffix. A comparison
in a wide Boolean expression checks the compiled result against that
verified binary64 value. The `binary64_endpoints` regression checks
underflow and overflow separately at the outer half-unit boundaries.
