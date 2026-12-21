# Phase 2: Graph-Type DDL

[日本語](phase_2_graph_ddl_ja.md)

`gql.execute_ddl(text)` runs one GQL catalog statement as the calling role and
returns SQL `void`. Unlike `gql.execute`, it takes no graph argument or result
column definition. The DDL participates in the caller's transaction.

```sql
SELECT gql.execute_ddl($gql$
    CREATE GRAPH "directory" {
        (:Person {name :: STRING NOT NULL, age :: INTEGER}),
        (:Team {name :: STRING}),
        (:Person)-[:MEMBER_OF {since :: BIGINT}]->(:Team)
    }
$gql$);

SELECT * FROM gql.execute('directory',
    'INSERT (p:Person {name: ''Ana'', age: 31}) RETURN GRAPH_ID(p)')
    AS t(id gql.graphid);
```

`CREATE GRAPH scratch ANY` creates an open graph (`GG01`).
`gql.request` creates it with [lossless typed storage](phase_2g_property_types_en.md#typed-open-graphs).
Direct `gql.execute_ddl` uses JSONB by default, like `gql.create_graph('scratch')`.
`ANY GRAPH` and `ANY PROPERTY GRAPH` are
equivalent to `ANY`. `CREATE GRAPH name { ... }` creates a closed graph with
an inline type (`GG03`). The braces contain an optional, comma-separated list of
element types. `CREATE GRAPH name {}` creates a closed graph that admits no
nodes or edges; it is not equivalent to `ANY`. The inline braces may be
introduced by `GRAPH` or `PROPERTY GRAPH`.
`TYPED` or `::` may precede the open or inline type. Names are case-sensitive.
Graph names, graph and element type names, PostgreSQL schema qualifiers, node and
edge labels, and property keys can be bare or delimited with double quotes or
backticks, for example `` (:`Cost center` {`employee count` INTEGER}) ``.
They use the [same escapes as query literals](phase_2a_query_en.md#supported-feature-matrix).
Names must be nonempty. Graph names, labels, property keys, element type names
and local aliases allow up to 127 characters after decoding. ISO GQL requires
bare local node type aliases and endpoint alias references. pggql also accepts
delimited forms; `gql.flag` reports `PGGQL_DELIMITED_NODE_TYPE_ALIAS` at each
opening delimiter. Named graph types and their PostgreSQL schema qualifiers
still use PostgreSQL's identifier limit (63 bytes by default).
Use delimiters for reserved words in names and labels, and rename local
aliases that use reserved words for portable GQL. Saved declarations with
bare reserved names must be redeclared before replay by `LIKE` or `COPY OF`.
Open-graph `LIKE` inference adds the delimiters automatically.
Declarations with characters now forbidden in decoded names also require
renaming before replay. `LIKE` on an open graph rejects observed labels or
keys containing these characters rather than generating an invalid declaration.
`gql.execute_ddl` accepts consecutive `CREATE` and `DROP` clauses in a single
catalog-modifying statement, with no semicolons between clauses. Clauses run
in order and see prior clauses' changes. An error rolls back the whole
statement. Read-only transactions reject it with `25G03`, even if a conditional
clause would make no change. The statement may end with one semicolon. The limits
are 65,536 bytes per statement, 64 element types per declaration and 64 properties per type.

The [GQL request interface](phase_2a_query_en.md#request-sessions) also
accepts these statements. Use `SELECT gql.request('CREATE GRAPH scratch ANY')`
without a column definition list; it returns no result rows.
Requests made up of open-graph creates (including replacement) and graph
drops share the 2 MiB query text budget, as does `gql.flag` for these statements.
Catalog sequences with other forms retain the 64 KiB budget.
Requests check the syntax of the entire statement before running any clause
or rejecting a SQL column definition list.
Misplaced delimiters, stray tokens after a graph declaration or drop, and an
incomplete `AS COPY OF` prefix report `42000` with its status description.
The same applies to a graph name with an unresolved catalog parent, even for `DROP GRAPH IF EXISTS`
(§12.4–§12.5, §17.1, §17.6). In a read-only transaction, `gql.request` checks
graph existence and permissions before rejecting execution with `25G03`
(§4.7.3, §12.1). An unconditional create of an existing graph or drop of a
missing graph still reports `42000`, as does denied access. The check accounts
for earlier clauses in the sequence without applying any catalog changes.
In writable transactions, sequences of open-graph creates and graph drops also
check existence and permissions before executing any clause. An invalid later
clause therefore cannot cause an earlier clause to emit a warning or fire a SQL
DDL event trigger. If a create would run but the role lacks `EXECUTE` on the
storage helper `gql.create_graph(text)`, the request reports SQL `42501`
before any drop in the sequence or replacement starts. The precheck takes
the graph-name locks used by catalog DDL; execution still checks storage
and privileges. Mixed graph and graph-type
sequences also check for cross-kind root name conflicts before execution.
For `gql.request`, `DROP GRAPH` on a name that identifies a graph type reports
`42000` with its status description, even with `IF EXISTS` (§17.2).
Only a genuinely absent graph name can produce the `01G03` warning.
Graph data copying and optional catalog calls remain unsupported (`0A000`).
Direct `gql.execute_ddl` does not attach GQL status descriptions.

For this SQL entry point the GQL catalog presents a single root schema, also
used as the home and current schema. Its owner is the current database
owner (`pg_database.datdba`). A database `CREATE` grant allows creation
without transferring ownership of the root or another graph.
`scratch`, `/scratch`, `./scratch`,
`CURRENT_SCHEMA/scratch`, and `HOME_SCHEMA/scratch` address the same graph.
These prefixes also work on names in `LIKE` and on graph type names, which
map to `public` by default. Write `CREATE GRAPH /scratch TYPED /MyType` to
distinguish the type from a longer catalog path. Without `TYPED`, an
ambiguous `/MyType` or `./MyType` is unsupported (`0A000`), including before
a terminal `SESSION CLOSE`. The existing PostgreSQL
`schema.type` extension still addresses a type outside `public`. Graphs and
root graph types share a name dictionary (§4.2.5.3). Creation fails with
`42000` if a root object of the other kind owns the name, even with
`IF NOT EXISTS` or `OR REPLACE`. Drop that object before reusing its name.
An ordinary SQL type or a graph type outside `public` does not occupy a root
graph name. Other catalog paths and GQL session schema changes are not
supported. Pass the exact
decoded graph name (without quotes or a path prefix) to `gql.query` and `gql.execute`.

Short names normally use a PostgreSQL schema of the same name. GQL DDL uses a
separate storage schema when the name belongs to an unrelated SQL schema,
exceeds PostgreSQL's byte limit, starts with `pg_`, or has the generated alias
spelling. A graph stays mapped if the unrelated schema is later renamed or
removed. `gql.graphs` shows the logical `graph_name` and its `storage_schema`.
Use `storage_schema` for SQL `GRANT`, RLS policies and lower-level storage
functions such as `gql.nodes`. Do not rename a mapped storage schema or edit
its managed `_graph.format` column comment. The comment stores the decoded
name and is preserved by `pg_dump`/`pg_restore`. If an unrelated SQL schema
occupies the generated alias, `gql.request` allocates another. It continues
to resolve the graph by its logical name even after the earlier aliases are
freed. Dropping a missing logical graph reports `42000`, or `01G03` with
`IF EXISTS`, regardless of occupancy. Direct `gql.execute_ddl` still reports
a physical collision when it would need to create storage at an occupied alias.
Use GQL DDL to create or replace a mapped graph; the SQL `gql.create_graph` helper creates a physical
schema and cannot create a second graph with the same logical name.

New graphs also store a random 128-bit instance identifier in the comment
on `_graph.generation`. The column value can change without affecting this
identifier. Keep both managed comments when dumping and restoring graphs.
Changing or removing the identifier invalidates existing session references.
Using such a reference raises `22G11`, even if the name and metadata OID
still match. Rebind the graph by name to select the current instance.

Older graphs without this identifier remain usable without a migration or
a write on first access. Sessions distinguish them by the OIDs of the storage
schema and the `_graph`, `nodes` and `edges` tables. Restart sessions running
an older extension binary after upgrading. Simultaneous reuse of all four
OIDs cannot distinguish two unmarked graphs.

If another connection creates or replaces a graph after the snapshot was
taken, catalog lookup can resolve a graph whose metadata is invisible to
that snapshot. Reads and drops then fail with SQLSTATE `40001`. For such
a request the [libpq adapter](../src/pggql_client.h) adds GQLSTATUS `40000`.
Retry the entire transaction. Missing metadata that is still absent in
the current graph or a storage format mismatch raises `55000`.

- Under pggql's exact-label policy, a node must match exactly one declared
  label set, with no missing or extra labels. Omitting all labels from a node type
  declares the empty set, which matches only unlabeled nodes. In a node type
  declaration, `:`, `IS`, and `LABELS` introduce a set of one to 16 labels
  separated by `&`; `LABEL` introduces a single label. Sets
  are case-sensitive and order-independent: a label cannot repeat within a
  set, and two node types cannot declare the same set, even if it is empty.
  Different sets may share labels. Edges still have one label, introduced by
  `:`, `IS`, `LABEL`, or `LABELS`. If one kind has no declarations, its
  table accepts no rows.
- Only declared property keys are allowed. The scalar types are `BOOLEAN`,
  `INTEGER`, `BIGINT`, `DECIMAL`, `FLOAT`, and `STRING`. The aliases `BOOL`,
  `INT`, `SIGNED INTEGER`, and `VARCHAR` are also accepted, with the same
  [strict JSONB rules](phase_2i_property_constraints_en.md) as explicit SQL
  constraints. The `::` or `TYPED` before a property type is optional. For an
  optional property, a missing key or JSON null is valid. `NOT NULL` rejects
  both. Declarations of the same key across types must agree on the scalar
  type, but need not agree on nullability. Stored values are not coerced.
- A node declaration can have an explicit name: `NODE TYPE EmployeeType
  (:Person & Employee {name STRING NOT NULL})`. `TYPE` is optional and `VERTEX`
  is a synonym for `NODE`. A name is a case-sensitive identifier local
  to the graph type. Names must be unique among its node types, independently
  of labels, graph names, or named graph types. Naming a node type does not
  add a label or allow two types to have the same label set.
  In a pattern, a named or anonymous node type can declare a local alias
  before its labels, as in `(employee :Person & Employee)`. The alias is used for
  endpoint references instead of the name; without an alias, the name
  serves as the endpoint reference. These references must be unique. A node
  type pattern may omit both labels and properties, as in `()` or
  `NODE TYPE Unlabeled (local)`, or specify only properties, as in
  `({note STRING NOT NULL})`.
- A node type can also be declared as a phrase (`GG02`):
  `{NODE|VERTEX} [TYPE] [name] [label clause] [properties] [AS alias]`.
  An anonymous phrase must specify a label set or a property declaration block. For example,
  `VERTEX {note STRING NOT NULL} AS local` declares an unlabeled node type
  with a required property, whereas `NODE TYPE Unlabeled` declares one with
  no properties. In a phrase, the local alias follows `AS`. For a delimited
  type name such as `NODE TYPE "Type"`, supply a regular local alias if an
  endpoint needs to refer to it.
- Both node declaration forms accept `[key label set phrase] IMPLIES
  [implied label set phrase]` (`=>` is a synonym). Each specified set has its
  own `:`, `IS`, `LABEL`, or `LABELS` introducer. The sets must be disjoint,
  with at most 16 labels in total. The final set is their union, or just the
  one specified set. For example,
  `(:A IMPLIES {p STRING})` has only a key set; `(=> :A & B)` and
  `NODE TYPE EmployeeType IMPLIES IS Person & Employee` have only implied
  labels. Omitting both sets declares the empty final set. For example,
  `(=> {note STRING NOT NULL})` and `NODE => {note STRING NOT NULL} AS local`
  declare only a required property. A bare implication with no sets or property
  block is allowed in a pattern (`(=>)`) or a named phrase (`NODE Blank =>`),
  but not in an anonymous phrase (`NODE =>` or `NODE => AS local`).
  Omitting the key does not create an unlabeled endpoint key. The property
  declaration and any name or alias work as in other node types.
  Under pggql DDL rules, both GQL and direct SQL writes must supply the entire set, and
  no labels are added automatically. A type's key or final set cannot
  equal another type's explicit key or final set; otherwise a label-set
  endpoint reference would be ambiguous.
  Saved declarations retain the original spelling, including when replayed by
  `LIKE` or `COPY OF`.
  Use `(=> :B)` or `NODE => :B` for an anonymous implication with no key.
  To use `IMPLIES` as a type name or label, write `NODE "IMPLIES" :B` or
  `NODE LABEL LABEL "IMPLIES"`. Regular aliases cannot use reserved words.
- A directed edge pattern may be prefixed with `[DIRECTED] EDGE [TYPE] name`
  or `[DIRECTED] RELATIONSHIP [TYPE] name`. Without the prefix the edge type
  is anonymous. Edge type names are case-sensitive identifiers and may
  be reused only for alternatives of the same edge label. They may share a spelling
  with node type names, aliases, or labels. Naming an edge type does not add
  a label or create a reference usable in endpoints or queries; writes and
  queries still use the declared edge label.
- Each directed pattern endpoint can be a node type reference `(employee)`, an
  exact label-set reference `(:Person)`, or `()` for any existing node in
  the graph. A named reference resolves to the node type's exact final label
  set and never falls back to a label of the same spelling. A label-set
  reference must match a type's entire final set or explicit key set. Either
  way the endpoint enforces the final set, not a subset. References can point
  forward within the same graph type. An endpoint does not declare properties
  or introduce a node type.
  The `MEMBER_OF` edge above goes from `Person` to `Team`, not the reverse.
  The equivalent left-pointing declaration
  is `(:Team)<-[:MEMBER_OF {since :: BIGINT}]-(:Person)`. An edge label may
  declare multiple directed pairs if they do not overlap and declare the same
  property keys, types and nullability. A write must match one whole pair:
  `A -> B` and `C -> D` do not also allow `A -> D`.
- Either pattern endpoint can also use the node label implication syntax,
  for example `(:Employee IMPLIES :Person)` or `(:Employee => :Person)`.
  This references a single node declaration with exactly the specified key
  set (or no key if omitted) and exactly the resulting final set. For a type
  declared as `(:Employee IMPLIES :Person)`, use `(:Employee)` to refer to its
  key alone; `(:Employee =>)` would instead require the final set to be just
  `Employee`. `(=> :Person)` requires a keyless type with exactly `Person`,
  including a plain `(:Person)` declaration. `(=>)` requires a declared
  unlabeled type, whereas `()` is still unrestricted. An implication cannot
  be combined with a type name or alias in the same endpoint. Use `=>`
  at the beginning of an endpoint to omit the key. `LIKE` and `COPY OF`
  preserve the saved spelling.
- A directed edge can also be declared as a phrase (`GG02`):
  `DIRECTED {EDGE|RELATIONSHIP} [TYPE] [name] <label clause> [properties] CONNECTING (source TO destination)`.
  The label and property syntax is the same as inside the brackets of an edge
  pattern. Use `source -> destination` or `destination <- source` as alternatives
  to `source TO destination`. Phrase endpoints must be node type names or
  aliases, not label sets or `()`. They can refer to later declarations and
  follow the same resolution and enforcement rules as pattern endpoints.
- In either directed edge form, the label clause may be
  `[key label phrase] IMPLIES [implied label phrase]` (`=>` is equivalent).
  Exactly one side must specify a single label with `:`, `IS`, `LABEL`, or
  `LABELS`. For example, `-[:E IMPLIES {p STRING}]->` has only a key label,
  and `-[IMPLIES :E]->` has only an implied label. The sole label is the exact
  label used for writes and queries; the declaration adds no labels or aliases.
  Properties and endpoints are enforced as for edges without an implication.
  Saved declarations retain their spelling when replayed by `LIKE` or `COPY OF`.
  `DIRECTED EDGE "IMPLIES" :E CONNECTING (...)` names the type `IMPLIES`.
  Use `DIRECTED EDGE => :E CONNECTING (...)` for an anonymous implied-only
  declaration. `DIRECTED EDGE LABELS LABEL "IMPLIES" CONNECTING (...)`
  names a type `LABELS` with label `IMPLIES`; use `DIRECTED EDGE LABELS LABEL =>
  CONNECTING (...)` for an anonymous key-only declaration with label `LABEL`.

```sql
SELECT gql.execute_ddl($gql$
    CREATE GRAPH staffing {
        DIRECTED EDGE TYPE Assignment IMPLIES LABEL ASSIGNED_TO CONNECTING (employee TO TeamType),
        NODE TYPE EmployeeType LABEL Employee IMPLIES :Person {name STRING NOT NULL} AS employee,
        (:Person),
        NODE TeamType (:Team)
    }
$gql$);
```

In `staffing`, a `Person` without `Employee` is a valid node but cannot be the
source of `ASSIGNED_TO`. The `employee` alias and the label-set references
`(:Employee)` and `(:Person & Employee)` would all require both labels in a
pattern endpoint. `(:Person)` instead references the separate singleton type.
Closed graphs with a multi-label declaration
canonicalize node label arrays to `C` collation order on GQL and direct SQL
writes. Open graphs and closed graphs without multi-label declarations
retain their existing behavior.

PostgreSQL `CHECK` constraints enforce labels and property rules (`23514`).
For graphs with typed endpoints, a private heap table mirrors the edge IDs,
endpoints, labels and, where applicable, the matching endpoint variant.
Composite foreign keys to `(id, labels)` on the native
node table enforce endpoint types in both directions. An invalid edge insert
or relabel raises `23503`; a node relabel that would invalidate an incident
edge is restricted (`23001`), even if RLS hides that edge from the caller.
The same locks and constraints apply to GQL and direct SQL, including
concurrent writes. Existing ACLs and endpoint visibility checks still apply.

The private table adds one key row per edge in such graphs, not a new
catalog or a change to `native-v2`. Full logical dumps restore the private
table and its constraints. Open graphs and closed graphs with only
unrestricted endpoints do not create the table. There is no automatic
property typing in queries. As with other SQL constraints, an authorized
table owner can change or remove them via SQL.

## Named graph types

```sql
CREATE SCHEMA graph_types;

SELECT gql.execute_ddl($gql$
    CREATE GRAPH TYPE graph_types."Directory" AS {
        (:Person {name :: STRING NOT NULL}),
        (:Team {name :: STRING}),
        (:Person)-[:MEMBER_OF]->(:Team)
    }
$gql$);

SELECT gql.execute_ddl('CREATE GRAPH staff TYPED graph_types."Directory"');
SELECT gql.execute_ddl('CREATE GRAPH contractors TYPED graph_types."Directory"');
```

`AS` is optional before the definition; `TYPED` or `::` before the reference
is also optional. Use `CREATE GRAPH TYPE graph_types.Empty {}` to define a
named type with no element types. An empty `{}` in a named or inline graph
type is a pggql extension; `gql.flag` reports `PGGQL_EMPTY_GRAPH_TYPE` at
its opening brace. A bare type name means `public.name`,
regardless of SQL `search_path`; `schema.name` selects a different persistent
PostgreSQL schema. Both identifiers are case-sensitive. Creating a type requires
`CREATE` on its schema. Binding it requires `USAGE` on the schema and type,
in addition to the database `CREATE` privilege for the new graph schema.
The type uses ordinary PostgreSQL domain privileges (normally `USAGE` is
granted to `PUBLIC` by default; use `GRANT` or `REVOKE USAGE ON DOMAIN` to
control it). Graph data, ownership and policies are not shared.

`DROP GRAPH TYPE graph_types."Directory"` uses PostgreSQL `DROP DOMAIN ...
RESTRICT`. It requires the type owner, the owning role of its schema, or
equivalent rights, and fails with `2BP01` while any graph depends on it.
Dropping a graph removes its binding but not the type. The definition and
bindings persist in ordinary PostgreSQL metadata and survive full logical
dump and restore. There is no per-node or per-edge overhead beyond the
constraints used for inline types. Raw SQL changes to the backing domain
definition or cascade removal of a binding are outside the GQL API.

### Copying a named type

```sql
SELECT gql.execute_ddl(
    'CREATE GRAPH TYPE graph_types.Contractors AS COPY OF graph_types."Directory"');
```

`AS` is optional. `COPY OF` copies the node, edge, property and endpoint
declarations, including element type names, node aliases, and the distinction
between key and implied label sets, not graph data, SQL domain ACLs, ownership,
or other SQL metadata.
The caller needs `USAGE` on the source schema and type and `CREATE` on the
destination schema. The source type is locked against concurrent drop until
the copy transaction ends, but the new type has no dependency on it. It can
be used, copied again, or dumped and restored after the source has been dropped.

## Deriving a type from a graph

```sql
SELECT gql.execute_ddl('CREATE GRAPH staff_test LIKE staff');
SELECT gql.execute_ddl('CREATE GRAPH TYPE graph_types.StaffSnapshot LIKE staff');
```

`LIKE` takes a bare graph name and produces an empty closed graph or a named
type. It does not copy data, RLS policies or direct SQL constraints. The result
does not depend on the source graph or any type it uses.

For a **closed graph**, `LIKE` replays the saved creation-time declaration
without reading node or edge data. This preserves element type names, node
aliases, label sets (including the distinction between key and implied sets),
and property and endpoint rules, whether the source was created with an inline
type, a named type or `LIKE`. Legacy closed graphs with recognizable type
metadata or enforcement objects but no saved declaration are rejected, not
treated as open.

For an **open graph**, `LIKE` infers the rules from the data visible in one
MVCC snapshot of the calling statement. If that snapshot contains no nodes
or edges, the inferred declaration is `{}` and admits neither. For a
nonempty snapshot:

- Each distinct exact set of node labels, including the empty set, becomes a
  node type. Label order does not matter. For each edge label the declaration
  keeps all observed directed pairs of endpoint label sets, without taking
  their Cartesian product. Each pair counts toward the 64-declaration limit.
  An empty endpoint label set is enforced as unlabeled, not widened to any node type.
- Each node type and each edge label admits only its observed property keys.
  All endpoint alternatives for one edge label share the same keys.
  A JSON boolean, number or string supplies type evidence for `BOOLEAN`,
  exact `DECIMAL` or `STRING`, respectively. Missing keys and JSON null do
  not supply type evidence. A key observed only with null on one element type
  can take its scalar type from any other node or edge type in the same
  snapshot. That type must be consistent across the graph. Keys with only
  null values throughout the graph, arrays and objects, and conflicting
  scalar types are rejected. All inferred properties are optional and
  nullable, even if present and non-null in every observed row.
- The result is a deterministic inline declaration, not a record of any
  observed property values. Inference keeps bare spellings where possible
  and emits escaped backtick-delimited names otherwise. Labels and property
  keys are compared as decoded names: a label such as `` `A&B` `` is not
  the two-label set `A&B`. Empty or oversized names, declarations exceeding
  the normal type, label, property or statement limits, and other data
  not representable by the closed type rules are rejected.

This is pggql's supported inference subset, not a claim of full ISO GQL
conformance. For comparison, [Ultipa's graph type
documentation](https://www.ultipa.com/docs/gql/graph-types) gives a vendor
example of using `LIKE` to infer types from observed open-graph data.

The caller needs `USAGE` on the source schema and `SELECT` on its `_graph`,
`nodes` and `edges` tables, plus the usual destination `CREATE` privileges.
No privilege on the source graph's named type is needed. Open-graph inference
is rejected if row-level security is active on either data table for the
caller; it never infers from a policy-filtered subset. This does not block
closed declaration replay. PostgreSQL locks keep the source available until
the transaction ends. The resulting declaration is saved in the derived graph
or named type, survives a full logical dump and restore, and can be replayed
through subsequent `LIKE` or `COPY OF`. The native record formats are unchanged.

## Conditional DDL

```sql
SELECT gql.execute_ddl('CREATE PROPERTY GRAPH TYPE IF NOT EXISTS graph_types.Small { (:Person) }');
SELECT gql.execute_ddl('CREATE GRAPH IF NOT EXISTS scratch TYPED graph_types.Small');
SELECT gql.execute_ddl('DROP PROPERTY GRAPH IF EXISTS scratch');
SELECT gql.execute_ddl('DROP GRAPH TYPE IF EXISTS graph_types.Small');
```

`PROPERTY` before `GRAPH` is optional in all supported create and drop forms.
`IF NOT EXISTS` skips creation with a PostgreSQL notice when an object of the
requested kind already exists. The statement is still parsed, but a skipped
create does not resolve a referenced type, compare definitions, or replace
the existing object. Creation privileges are required even when it skips.
`DROP GRAPH IF EXISTS` skips an absent graph with warning `01G03`.
`DROP GRAPH TYPE IF EXISTS` still uses a PostgreSQL notice. These clauses do
not suppress graph type name collisions with SQL objects, permission failures,
or dependencies that prevent a drop.

For `gql.execute_ddl` and `gql.request`, an unconditional `CREATE GRAPH` of an existing
logical graph and an unconditional `DROP GRAPH` of a missing graph report
`42000` (§4.7.3, §12.4–§12.5). `gql.request` also attaches the status description
to `DETAIL` (§4.9.2). Creation privileges are checked before reporting a
duplicate. Direct SQL collision diagnostics are unchanged.

For `gql.request`, denial of database `CREATE` for graph creation also
reports `42000` (§4.2.4.2, §4.7.3), as does denial of graph schema
ownership, schema `USAGE`, or table `SELECT` on `_graph`, `nodes`, or
`edges` for drop or replacement. The status description is in `DETAIL`
(§4.9.2); missing database or graph storage privileges are identified in
`HINT`. The same checks in the direct SQL API report `42501`.
Denial of `EXECUTE` on `gql.execute_ddl` is a PostgreSQL error (`42501`)
even for a request. All checks still use the effective SQL role.

## Replacing graphs and types

```sql
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH scratch { (:Person) }');
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH TYPE graph_types.Small { (:Person) }');
```

`OR REPLACE` creates the object if it is absent and cannot be combined with
`IF NOT EXISTS`. Replacement requires ownership (or equivalent rights) and
the usual creation privileges. Referenced declarations are resolved before
the old object is dropped, so a graph can use `LIKE` with itself if its type
can be derived, and a named type can use `COPY OF` with itself.

Replacing a graph creates a **new empty graph**. Existing data, IDs, grants
and policies do not carry over. Direct `gql.execute_ddl` and legacy storage
use PostgreSQL `RESTRICT`: blocking dependencies cause an error rather than
being dropped. For `native-typed-v3` storage, `gql.request` can instead
remove the old graph from the GQL catalog while retaining its SQL objects.
An error or transaction rollback preserves the old graph. Named graph
types still use PostgreSQL `RESTRICT`.

GQL create, replace and drop operations for the same name wait for competing
calls to finish their transactions before checking existence. Graph replacement
and removal also wait for transactions already holding a GQL access lock on the graph.
The same-name DDL lock covers `gql.create_graph` and `gql.drop_graph`, but not
raw SQL DDL such as `CREATE SCHEMA` or `CREATE DOMAIN`.

## Dropping graphs and current limits

`DROP GRAPH "directory"` requires graph ownership (or equivalent rights),
but not database `CREATE`. For `native-typed-v3` storage, if a SQL dependency
or another object in the schema prevents physical removal with `RESTRICT`,
`gql.request` retires the storage rather than failing the catalog operation.
The old graph disappears from `gql.graphs`, its GQL references become invalid,
and any replacement uses a different storage schema. The old SQL schema,
tables, and dependent views remain usable under their existing SQL privileges.
The same transaction also controls retirement: rolling it back restores the
old GQL graph and its references. An unrelated error, including one raised by
SQL event-trigger code, still aborts the request.

Retired storage consumes disk space until a SQL administrator removes it.
Record `gql.graphs.storage_schema` before removing a graph whose SQL objects
must later be cleaned up. Check that the retained schema and its dependents
are no longer needed before using `gql.drop_graph(storage_schema)`: that
separate SQL helper still performs `DROP SCHEMA ... CASCADE`, including
dependents outside the schema. Without a blocking dependency,
both request and direct DDL remove the storage with `RESTRICT`.

In-place type alteration, undirected edge types, edge types with
zero or multiple labels, and copying data from an existing graph are not
implemented. Multiple endpoint pairs for an edge label must be disjoint
and share one property declaration.
See the [feature matrix](phase_2_features_en.md#iso-gql-feature-matrix) for partial ISO
coverage. The supported syntax was cross-checked against the published
[OpenGQL grammar](https://github.com/opengql/grammar/blob/main/GQL.g4);
this is not a conformance claim.
