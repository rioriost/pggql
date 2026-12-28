# Phase 2g: Explicit Scalar Property Types

`gql.query` and `gql.execute` support strict `CAST(variable.key AS type)` for
selected JSONB scalars. This is an experimental query expression, not a
schema declaration, a storage change, or a claim of ISO GQL cast conformance.
Plain `variable.key` still returns JSONB. Fixed, non-selective reads use
scalar comparison rules for supported uncast property predicates.

## Types and comparisons

| CAST target | Exact SQL type | Accepted non-null JSON value |
| --- | --- | --- |
| `BOOLEAN`, `BOOL` | `boolean` | `true` or `false` |
| `INTEGER`, `INT`, `SIGNED INTEGER` | `integer` | An integral number in the signed 32-bit range |
| `BIGINT` | `bigint` | An integral number in the signed 64-bit range |
| `DECIMAL` | `numeric` | A JSON number, with PostgreSQL numeric precision and no typmod |
| `FLOAT` | `double precision` | A JSON number that converts to a finite binary64 value without underflow to zero |
| `STRING`, `VARCHAR` | `text` | A JSON string, without JSON quoting |

`CAST` and the target names are case-insensitive. Graph type declarations
accept the same spellings without length, precision, or scale arguments.
Missing properties and JSON
null become SQL NULL. The JSON string `"null"` is a string, not a null.
Scalar property evaluation enforces the 131,072-character limit (`22001`)
without truncating even a trailing space. This includes direct `IS [NOT] NULL`
tests in clause and inline predicates of fixed, non-selective reads.
There is no coercion among numbers, strings and booleans. Arrays and objects
are not scalars. A mismatched JSON type raises `42804`, a fractional integer
cast `22023`, and numeric overflow `22003`. For example, `1.0` fits
INTEGER, but `1.5` and `"1"` do not; integer casts do not round. Precision/scale
arguments, domains and alternate SQL result types are not accepted.

Unsigned integer tokens have a limit of 131,072 digits (`IL010`), counting
leading zeros but not `_` separators or a radix prefix. Exceeding this spelling
limit reports `42000` in `gql.request` and `54000` in direct SQL and `gql.flag`.
Integer counts still have their own value ranges. If an exact decimal
literal exceeds the supported `numeric` precision or scale, `gql.request`
reports `42000` with the status description, even in an unselected branch
(§21.2 SR18, IE005). Direct SQL and `gql.flag` retain `22003`.
At runtime, converting an out-of-range string to an integer raises
`22003` when the conversion is evaluated.

For the regular ISO GQL `FLOAT` and unsuffixed scientific literals such
as `.125E+1` and `1.E0`, pggql selects IEEE binary64 (ISO/IEC 39075:2024
§4.16.5 and §21.2, `ID037` and `ID079`). In UTF-8 databases, decimal
literals and integer counts accept all Unicode `Nd` digits (§21.4),
including mixed scripts. `_` can separate digits, including in an exponent.
Base-prefixed counts and hexadecimal escape digits remain ASCII-only.
An approximate literal whose magnitude exceeds the largest finite
binary64 value violates §21.2 SR20 even if it would round to that value.
A request reports `42000`. Direct SQL and the Flagger report `22003`. Conversion rounds to nearest, ties to even (`IA004`–`IA006`), and
accepts subnormals. In requests and the Flagger this includes rounding a
nonzero literal to signed zero. Direct SQL query and write entry points
retain `22003` for that underflow.
`NaN` and infinities are not supported.
Arithmetic with a typed `FLOAT` operand uses binary64 (§20.21, `ID063`);
unary `+` and `-` preserve the operand's type when known, including `INTEGER`
results of `CASE`, `COALESCE`, and `NULLIF`. Negating the minimum `INTEGER`
raises `22003` rather than widening to `numeric`. Requests include the status
description in `DETAIL` for `INTEGER` and `BIGINT` negation overflow. Direct SQL
and explicit cast diagnostics are unchanged.
Mixed `FLOAT` and exact arithmetic uses the actual values of both operands
and rounds only the result to binary64. For example,
`9007199254740993 - 9007199254740992e0` returns `1`, and
`9007199254740993 / 3e0` returns `3002399751580331`. Mixed products and
quotients use exact integer ratios, including for halfway and subnormal
results. A zero divisor raises `22012`; a result that overflows or rounds
from nonzero to zero raises `22003`.
For `gql.request` scalar arithmetic, a nonzero result smaller in magnitude
than `2^-1074` raises `22003` even if it would round to the least subnormal
(§20.21, `IL023`). In-range subnormals, signed zero, direct SQL rounding,
and set-function results are unchanged.
Binary arithmetic with only exact operands normally uses `numeric`. In `gql.request`,
an exact product's declared scale is the sum of the operand scales (§20.21 SR 1).
Addition and subtraction declare the larger operand scale. Supported direct, statically
typed trees of multiplication and binary addition/subtraction retain wider intermediate values
without rounding, including for `IS NULL` tests, closed exact equality/ordering
comparisons, and later operations in the same tree. Addition/subtraction align decimal
coefficients with virtual trailing zeros and visit each result position once. Monadic
`+` and `-` on supported wider exact expressions retain the primary's declared type
and scale. Ordinary-width signs and bounded unsigned negation keep their existing
range checks. Closed searched `CASE` and `COALESCE` results with identical static
exact types and scales, and the operands and result of closed exact `NULLIF`,
retain supported wider values through selection, NULL tests, comparison, and
as primaries of supported wider exact multiplication or binary addition/subtraction.
`NULLIF` binds its left value once; the existing lazy selection of result arms is
unchanged. Unequal-scale choices and general unions are not covered by this path. The SQL
carrier holds up to 16,383 fractional digits: when a numeric result is required,
it delivers the exact value if all digits beyond that limit are zero, and raises
`22003` if any are nonzero. Division consuming wider values, captured replay,
open operands and values crossing a projected/stored boundary do not generally use this intermediate
representation. Each parenthesized arithmetic scope retains its own primary NULL gate;
an unparenthesized division in a product is not moved outside that gate. The left numeric
expression of binary addition/subtraction remains independent and runs only after the
right term's primary NULL gate permits the operation. Comparisons
evaluate both predicands, including a NULL-producing one. An existing `1.0.2-alpha1`
catalog retains the previous execution path for any private helpers it lacks; no
same-version catalog migration is performed.
A request exact quotient has
precision 132,072 and scale 1,000 (`ID067`), independent of the operand values.
It rounds once to nearest, with ties away from zero (`IA011`). A quotient
that overflows or rounds from nonzero to zero raises `22003`. A statically
exact quotient contributes scale 1,000 to conditional result typing even
when its arm is not evaluated. Direct SQL retains PostgreSQL's variable
quotient scale. A `FLOAT` value written as
JSONB uses a decimal that round trips to the same binary64 number,
independent of `extra_float_digits`. JSONB does not retain the FLOAT type
or the sign of zero. String-to-number casts, automatic schema-typed property
access and general numeric type inference remain
unsupported.

For supported `gql.request` reads, a null numeric primary makes its enclosing
numeric expression null before applying that expression's arithmetic operators
(§20.21). For example, `1 / 0 * NULL` and `1 / 0 + NULL` yield null. A
parenthesized primary is evaluated separately, and the left operand of
binary `+`/`-` is a separate numeric expression; `(1 / 0) * NULL` and
`NULL + 1 / 0` still report division by zero. Direct SQL query behavior is unchanged.

In `gql.request`, `CASE` and `COALESCE` preserve the largest declared scale
when the exact numeric scales of their arms are known (§22.19). For example,
`CASE WHEN TRUE THEN 1 ELSE 2.000 END` returns `1.000`, with either a `numeric`
or a legacy `jsonb` result column. The scale also carries through to arithmetic
that uses the conditional result. Exact `SUM`, `MIN`, and `MAX` with a known
operand scale can also contribute that scale. Unselected arms are not evaluated.
Exact quotients and `AVG` also contribute their declared result scales.
This does not infer operand scales for dynamic properties, and does not
change `FLOAT` or the direct `gql.query` interface.

In direct typed WHERE filters, a literal or JSONB parameter is normally
converted under the same rules as the left operand. In compound
comparisons and fixed reads with a typed `FLOAT` operand, numeric comparison
instead uses the actual binary64 value, without rounding the exact operand
or comparing the shortest JSON spelling. For example, `0.1E0 > 0.1` is true.
Supported scalar types allow `=`, `<>`, `<`, `<=`, `>`, and `>=`, with
`FALSE < TRUE` for Boolean values. `SUM`, `AVG`, `MIN` and `MAX` of typed FLOAT values
return `double precision`. `SUM` preserves exact operand values through
accumulation and checks the final range before rounding (§20.9, `ID097`).
`AVG` divides the exact total by the number of retained non-null operands
and rounds once to binary64 (nearest, ties to even). A nonzero mean that
rounds to zero reports `22003`, with the standard status description in
`gql.request` (§4.9.2). Both use exact accumulation for vertical and
horizontal aggregates. Null comparisons remain unknown. Typed text
uses bytewise comparison (`UCS_BASIC` in UTF-8), without padding or implicit
normalization. In-query text `ORDER BY` and `DISTINCT` do not use the caller's
SQL column collation. [Ordering uncast properties](phase_2a_query_en.md#compound-comparisons-in-fixed-match-where)
in fixed, non-selective read clauses compares compatible scalar values,
not the PostgreSQL JSONB type order.

After the [Phase 2a setup](phase_2a_query_en.md), for example:

```sql
SELECT gql.set_properties('query_example', '1', '{"name":"Ada","age":36}');

SELECT *
FROM gql.query(
    'query_example',
    'MATCH (n) WHERE CAST(n.age AS INTEGER) >= $"min"
     RETURN GRAPH_ID(n), CAST(n.name AS STRING), CAST(n.age AS INTEGER)',
    '{"min":30}'
) AS t(id gql.graphid, name text, age integer);
```

## Lossless SQL transport

`gql.property_scalar` is a PostgreSQL type that preserves `BOOLEAN`, signed
32-bit `INTEGER`, signed 64-bit `BIGINT`, exact `DECIMAL` (`numeric` up to
scale 16,383), finite binary64 `FLOAT`, and UTF-8 `STRING`. Use
`gql.pack_property_scalar` with `boolean`, `integer`, `bigint`, `numeric`,
`double precision`, or `bytea` (UTF-8 bytes). `bigint` inputs in
`[-2147483647, 2147483647]` are encoded in the compact 5-byte `INTEGER`
frame; wider `bigint` and `numeric` inputs use the exact numeric frame.
`gql.unpack_property_scalar` exposes `boolean`, 32-bit `integer`,
`double precision`, or `bytea` in the corresponding one of four fields (the
other fields are NULL); use `gql.unpack_numeric_scalar` to extract wider
`bigint` and `numeric` values. Strings may
contain U+0000 and are limited to 131,072 Unicode characters. Text and binary
`COPY` and logical dump/restore preserve both the type and the value,
including the sign of binary64 zero.

On a UTF-8 database, a bare GQL string literal containing `\u0000` or `\U000000`
projects as `gql.property_scalar` rather than `jsonb`. Focused `SELECT` can
pass such a value through from a nested `SELECT`. Direct comparisons use
`UCS_BASIC` and `CHAR_LENGTH`/`CHARACTER_LENGTH` count the embedded zero as
one character. Concatenation preserves the carrier even when only one
operand uses it and applies the same NFC and length rules as ordinary GQL
string concatenation. `NORMALIZE`, `IS [NOT] NORMALIZED`, `UPPER`, `LOWER`,
default `TRIM`, `LEFT`, and `RIGHT` also operate directly on these values:

```sql
SELECT s.utf8, q.characters
FROM gql.query(NULL, $gql$RETURN 'A\u0000B' AS payload,
                                CHAR_LENGTH('A\u0000' || 'B') AS characters$gql$)
     AS q(payload gql.property_scalar, characters integer)
CROSS JOIN LATERAL gql.unpack_property_scalar(q.payload) AS s;
```

`CAST(... AS STRING)` preserves the carrier. When a result branch of `CASE`
or `COALESCE` uses it, a selected ordinary string is also returned in the
carrier. `NULLIF` retains the representation of its first operand. Vertical
`MIN` and `MAX` return the selected string without conversion, including
with `DISTINCT`.

SQL orders the carrier by kind, then by value within a kind, so it can also
use `DISTINCT` and `ORDER BY`. This SQL order does not make different GQL
kinds comparable. [`gql.query_typed`](phase_2a_query_en.md#parameters-and-types)
binds named read parameters using this carrier. Property assignment and the
original JSONB parameter API are unchanged. Casting
framed strings to other types and horizontal extrema over them are not
supported. Data already lost to JSONB conversion cannot be recovered.

`gql.property_map` stores nullable scalars under exact UTF-8 property names.
Use `gql.pack_property_map(text[], gql.property_scalar[])` to supply parallel
arrays and `gql.get_property_scalar(map, name)` to look up a key. A NULL
array element in the values array stores an explicit NULL property. Lookup
returns SQL NULL for both explicit NULL and missing keys, but only the
explicit member counts toward the property limit. Duplicate or NULL names
are errors. Keys are decoded GQL identifiers of 1–127 Unicode characters,
and a map frame is limited to 16 MiB.
Packing and lookup require a UTF-8 database. The canonical sorted frame and
its scalar values survive text and binary `COPY`. Maps with explicit NULLs
use a new frame version; all other maps keep the original encoding. Native
SQL node and edge tables can declare `properties gql.property_map`.

### Typed open graphs

`gql.request` uses `native-typed-v3` for `CREATE GRAPH ... ANY` and
`CREATE OR REPLACE GRAPH ... ANY`. Direct `gql.execute_ddl` continues to use
`native-typed-v2` with `pg_gql.typed_open_graphs = on`. Neither changes the format of
existing graphs in place, closed graphs, or graphs created by `gql.create_graph`.
Version 3 adds the internal `_incarnation` UUID so deletion and reinsertion
of an ID in its allocating transaction can be distinguished. It does not
change the node and edge result types. Omit the UUID when loading elements.
In a UTF-8 database, load typed
properties with SQL: reserve the ID in the graph's `_ids` table (`kind = 'n'`
or `'e'`), then insert the node or edge in the same transaction with a
`gql.property_map` in its normal `properties` column.
An edge's `directed` column defaults to true. To load an undirected edge,
set it to false and use `source` and `target` for its two stored endpoints,
in either order. The earlier `native-typed-v1` layout remains directed-only.
New typed open graphs enforce the GQL identifier repertoire and the
127-character limit on each stored label, including SQL inserts, updates,
and COPY. Nodes have zero to 16 labels and edges have one (`IL001`).
New typed open graphs also allow at most 65,536 properties per node or edge
(`IL002`), subject to the separate 16 MiB map frame limit. The count limit
does not change the SQL carrier, legacy JSONB graphs, or existing typed tables.

Fixed, non-selective reads can project a stored property directly in an
ungrouped `RETURN` item, including in an `EXISTS` query. In the SQL result definition, use
`gql.property_scalar` for that column; a missing property or optional binding
is SQL NULL. RLS and permissions still apply to the underlying graph tables.
Comparisons in predicates and scalar expressions use the stored kinds,
report `22G04` for incomparable values, and compare `FLOAT` with exact
numbers without rounding the exact operand. Direct properties can be used
in Boolean conditions and truth or null tests. `CHAR_LENGTH`, `TRIM`,
`UPPER`/`LOWER`, `LEFT`/`RIGHT`, `NORMALIZE`, normalization tests, and `||`
accept direct property operands. String results use `gql.property_scalar`
and preserve U+0000. `LEFT` and `RIGHT` also accept a numeric property as
the length. A property can be the selector of a simple `CASE` or either
operand of `NULLIF`. A non-null result from a typed first operand keeps its
stored type and value; compatible scalar consumers can use it without JSONB.
`CASE` and `COALESCE` can also return such a value, with Boolean, exact numeric,
`FLOAT`, string, or null fallbacks of known type.
Unary `+` and `-` accept dynamic numeric properties in fixed read
projections and predicates (§20.21). They keep the operand's `INTEGER`
or binary64 `FLOAT` kind in `gql.property_scalar`; unary `+` preserves
signed zero and unary `-` flips its sign. Negating the minimum `INTEGER`
reports `22003` with the status description in requests. When a dynamically
typed factor evaluates to a computed exact numeric value in a native typed
request, unary `+` and `-` try `INTEGER`, then `BIGINT`, then the general
exact numeric type (§4.14.4, §22.20). A candidate must contain the value
without rounding; trailing fractional zeroes do not prevent an integer fit.
Negation uses the selected type's range. Statically typed factors, approximate
values, and JSONB and direct SQL reads do not enter this selection. Binary
`+`, `-`, `*`, and `/` accept dynamic numeric operands in fixed reads, including
in predicates and property maps. In a native typed request the same selection
applies to each dynamic exact operand before exact arithmetic: an integer
candidate contributes scale zero, while a general exact numeric candidate or a
statically exact operand retains its scale. For example, a dynamic exact
`7.000` multiplied by a statically exact `0.1` yields `0.7`, not `0.7000`.
NULL primaries still guard their operators before curing.
Two exact operands use `numeric`; a runtime `FLOAT` operand produces binary64
without rounding the exact operand first. A statically `FLOAT` operand still
gives a SQL `double precision` result column. Otherwise use `gql.property_scalar`
for a dynamic result column. `gql.unpack_numeric_scalar(result)` returns
the value in either `exact` (`numeric`) or `approximate` (`double precision`),
with the other field NULL. Exact result frames preserve the computed
precision and scale and can also be stored in property maps or passed as
typed parameters.
Division by either sign of zero reports `22012`.
For `gql.request` scalar arithmetic, this error includes the status
description in `DETAIL` (§4.9.2), whether the operands are exact, `FLOAT`,
mixed, or read from typed properties. Direct SQL keeps its existing detail.
For exact binary arithmetic in requests, precision overflow, excess product
scale, and a nonzero quotient rounding to zero also include the `22003`
description. Direct SQL retains its existing diagnostics and division rules.
The supported Boolean, string, slice-length, and numeric operators
reject a non-null value of the wrong kind with `22G03`
(§4.14.4, as corrected by Cor. 1:2026). NULL operands still propagate
according to the operator, and a skipped `CASE` arm does not trigger a
runtime type error. Incomparable values retain `22G04`.
`CASE` and `COALESCE` still evaluate a selected expression whose only
possible result is NULL, so it can report an error such as division by zero.

For fixed reads through `gql.request`, the default JSONB layout also reports
`22G03` for wrong runtime Boolean, string, slice-length, and arithmetic
operands. These operand checks report `42000` for a statically incompatible
type in `gql.request`, even in an unused expression. The same applies to
statically incomparable scalar operands and incompatible `CASE` or `COALESCE`
result types detected by the planner. Direct SQL query calls retain `42804`
for these static mismatches. Explicit `CAST` diagnostics are unchanged.
When a fixed request combines a dynamic JSONB result arm with a lossless
string or `FLOAT` arm in `CASE` or `COALESCE`, the SQL result carrier is
`gql.property_scalar`. A selected Boolean, exact number, string, or `FLOAT`
retains its scalar kind. An unused U+0000 fallback does not impose a
string type on the selected value; a selected `FLOAT` does not become an
exact JSONB number before a subsequent operation. A string-only consumer
still rejects a reached non-string with `22G03`. This carrier does not
represent JSONB arrays or objects.
For a mixed JSONB and `FLOAT` choice without lossless string arms, a
compatible `jsonb` SQL result descriptor converts the selected scalar
after evaluation. Use `gql.property_scalar` when the result must retain its
numeric kind or the sign of zero.

In fixed ambient `gql.request` reads, the value domain of an open-graph
property excludes element references in both the native typed and JSONB
layouts (§20.11, `IV011`). A property cannot be compared with a node or
edge, including a reference-typed parameter in `NULLIF`, used as the source
of another property access, or combined with an element result in `CASE`
or `COALESCE`. The same applies to the result of a unit-table `MIN` or `MAX`
over a property. These mismatches produce `42000` with its status
description during annotation, even on empty input or in an unused branch.
This does not infer the kind of any stored property. Comparisons among
supported dynamic scalars still check actual values at runtime.
When a nested `CASE` or `COALESCE` selects a supplied or matched reference
as a property source, the request checks its declared result type before
reading the property. Mixing nodes and edges, or references and scalars,
reports `42000` even on empty input or in a skipped arm. A source with a
valid reference type can still be NULL.

Exponent-range errors from supported scalar `FLOAT` arithmetic include the
`22003` status description in request `DETAIL`. This includes native `FLOAT`
overflow in addition or subtraction and range failures when converting a
mixed exact/`FLOAT` sum or difference to binary64. Direct SQL, explicit casts,
and aggregates are unchanged.
When a request encounters incomparable runtime values in a supported scalar
comparison, typed property-pattern comparison, sort, `DISTINCT` (including
`COUNT(DISTINCT ...)`), or `MIN`/`MAX`, its `22G04` error includes the
status description in `DETAIL` (§4.9.2). Direct SQL calls retain their
existing details.

`COUNT` emits `01G11` for each eliminated null. `COUNT(DISTINCT ...)` counts numerically equal
exact numbers and FLOATs once and reports `22G04` for incomparable values.
`COUNT` accepts the supported dynamic conditionals and arithmetic as operands in fixed reads.
With legacy grouping off, vertical `MIN` and `MAX` in `RETURN` accept stored
properties and these expressions, also with `DISTINCT` on the operand.
They return the selected `gql.property_scalar` unchanged, with warnings for
eliminated nulls on both unit tables and explicit groups. Within a unit-table
scalar result, compatible consumers such as `CHAR_LENGTH` can use the extremum.
With legacy grouping off, `RETURN DISTINCT` compares these results by GQL
equality. `ORDER BY` can use their terminal
`RETURN` aliases or a direct property key in fixed reads, including between
`MATCH` stages, before `RETURN`, and in supported nested reads. These keys use the same
comparisons; a terminal or intermediate `LIMIT 0` does not suppress
incomparable-key errors. `SUM` and `AVG` still require an operand with a
statically known numeric type (§20.9). Fixed ambient `gql.request` reads
report `42000` with its status description for operands whose declared
type remains dynamic, even with no matches or in an unused branch. This
includes direct properties and expressions that still yield an open
scalar. Direct SQL retains `0A000` for unsupported open operands and `42804`
for a resolved nonnumeric type. Casts on
dynamic properties and GQL mutations on this typed layout remain unsupported.

Fixed reads can also return whole nodes, edges, and paths without converting
their properties to JSONB. Use `gql.typed_node_value`, `gql.typed_edge_value`,
and `gql.typed_path_value` for those columns, and `gql.typed_node_value[]`,
`gql.typed_edge_value[]`, and `gql.typed_path_element[]` for `NODES`, `EDGES`,
and `ELEMENTS`. The experimental typed edge composite has a trailing `directed`
field, which is always true for edges read from `native-typed-v1`. For an
undirected edge, `source` and `target` report the stored endpoint order, not
the direction of traversal or a GQL source/destination relationship.
Direct ungrouped `RETURN` projections, including in fixed
`EXISTS` queries, support `DISTINCT` on these snapshots by element identity
or the ordered sequence of member identities rather than property contents.
The same identity rule applies to unit-table `MIN` and `MAX` of nodes or edges.
These extrema also accept `CASE`, `COALESCE`, and `NULLIF` operands over
singleton references of the same kind from the same graph. In a unit table,
the chosen reference is the result; a null reference emits one `01G11`.
Comparisons, null tests, and property access can use the extremum without
fetching the whole element.
Terminal `ORDER BY` can use a node or edge alias and orders by graph-local ID;
ordering by a path or path-member list is not yet supported. Path members follow
traversal order, edges retain their stored endpoints, and an unmatched
optional binding yields SQL NULL. JSONB graphs retain their existing SQL types.

In fixed, non-selective ungrouped `RETURN` with legacy grouping off, `CASE`,
`COALESCE`, and `NULLIF` can select node or edge images, including unit-table
extrema of the same kind from the same graph. Typed images preserve the stored
property map. `DISTINCT` and terminal alias sorting use the selected image's
ID, not its property contents.

Fixed, non-selective reads also support property access on a parenthesized
binding such as `(n).name` and on same-graph, same-kind references chosen by
`CASE`, `COALESCE`, or `NULLIF`. Unit-table extrema such as `MIN(n).name`
are also supported in fixed ungrouped `RETURN` with legacy grouping off, and
in fixed request input `ORDER BY` keys, including between matches and inside
`EXISTS`. In `ORDER BY MIN(n).name`, the sort uses the selected property's
value, not the reference ID. The expression selects the reference once and
looks up the property under the caller's table permissions and RLS. A missing
key yields SQL NULL even if another conditional arm has the key. Typed
properties keep their scalar frames; legacy properties still return JSONB.

## Scope and evaluation

- **RETURN:** Supported for singleton node and edge bindings in fixed and
  [bounded quantified paths](phase_2b_paths_en.md), including named interior
  nodes and fixed edges. Quantified reads convert only selected matches that
  survive clause WHERE, before `DISTINCT`. Group variables are lists, not
  individual elements with properties. Return images of
  [mutations](phase_2e_mutations_en.md) and [INSERT](phase_2f_insert_en.md)
  support casts within their existing scope.
- **WHERE:** Non-selective fixed reads, including chains, support casts in
  clause and inline predicates on nodes and edges. For multiple patterns or
  a path with edges, direct casts run only on visible structural matches.
  Simple cast predicates also work in supported single-node writes. SQL does
  not guarantee evaluation order within a Boolean condition; do not use a
  conjunct as a short-circuit guard for another.
- **Writes:** SET values and pattern INSERT maps can cast an eligible MATCH
  property, including in quantified matches, without extending the scope of
  property references. The scalar is stored as JSONB. A missing or null source
  removes the key in SET and omits it in INSERT. CAST cannot be an assignment
  target. GQL assignments, including whole-object replacement, reject strings
  over the character limit even inside a JSON object or array. A failed cast
  or length check aborts the whole write statement. For storage-level type
  checks, declare a [Phase 2i constraint](phase_2i_property_constraints_en.md).

SQL expressions use a qualified, non-leakproof converter. Quantified read
projections use the same conversion rules after matching, whether the plan
uses enumeration or automatic BFS. Arbitrary SQL types and expressions are
not accepted. The graph's invoker ACL, RLS, snapshots, and resource limits
remain in effect. CAST does not imply index use.
`query_property_types` exercises exact types, numeric bounds, invalid values,
TOAST text, deferred casts after path selection and WHERE, RLS, and write rollback.
`query_shortest` checks typed projection with a state budget that requires BFS.
`storage_query_mutations` checks concurrent re-evaluation of a cast predicate
and conversion of the current target's value after waiting for an update.
GQL schema DDL and storage/index specialization remain separate work.
