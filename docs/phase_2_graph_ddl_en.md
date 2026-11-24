# Phase 2: Graph-Type DDL

[日本語](phase_2_graph_ddl_ja.md)

`gql.execute_ddl(text)` runs one GQL catalog statement as the calling role and
returns SQL `void`. Unlike `gql.execute`, it takes no graph argument or result
column definition. The DDL participates in the caller's transaction.

```sql
SELECT gql.execute_ddl($gql$
    CREATE GRAPH directory {
        (:Person {name :: STRING NOT NULL, age :: INTEGER}),
        (:Team {name :: STRING}),
        (:Person)-[:MEMBER_OF {since :: BIGINT}]->(:Team)
    }
$gql$);

SELECT * FROM gql.execute('directory',
    'INSERT (p:Person {name: ''Ana'', age: 31}) RETURN GRAPH_ID(p)')
    AS t(id gql.graphid);
```

`CREATE GRAPH scratch ANY` creates an open graph (`GG01`), just as
`gql.create_graph('scratch')` does. `ANY GRAPH` and `ANY PROPERTY GRAPH` are
equivalent to `ANY`. `CREATE GRAPH name { ... }` creates a closed graph with
an inline type (`GG03`). The braces contain an optional, comma-separated list of
element types. `CREATE GRAPH name {}` creates a closed graph that admits no
nodes or edges; it is not equivalent to `ANY`. The inline braces may be
introduced by `GRAPH` or `PROPERTY GRAPH`.
`TYPED` or `::` may precede the open or inline type. Names are case-sensitive.
Graph, schema, type and alias names remain bare. Node and edge labels and
property keys can also be backtick-delimited, for example
`` (:`Cost center` {`employee count` INTEGER}) ``. Double an embedded backtick;
use `\\`, `\n` and `\r` for a backslash, newline and carriage return. A label
or key must be nonempty and fit in 63 bytes after decoding. The statement
may end with one semicolon. The limits are 65,536 bytes per statement,
64 element types in total and 64 properties per type.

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
  `INTEGER`, `BIGINT`, `DECIMAL`, and `STRING`, with the same
  [strict JSONB rules](phase_2i_property_constraints_en.md) as explicit SQL
  constraints. The `::` or `TYPED` before a property type is optional. For an
  optional property, a missing key or JSON null is valid. `NOT NULL` rejects
  both. Declarations of the same key across types must agree on the scalar
  type, but need not agree on nullability. Stored values are not coerced.
- A node declaration can have an explicit name: `NODE TYPE EmployeeType
  (:Person & Employee {name STRING NOT NULL})`. `TYPE` is optional and `VERTEX`
  is a synonym for `NODE`. A name is a bare, case-sensitive identifier local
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
  no properties. In a phrase, the local alias follows `AS`. To use `TYPE`
  itself as the name, write `NODE TYPE TYPE ...`.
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
  In ambiguous declarations, existing uses of `IMPLIES` as a name, alias, or
  label take precedence. `(IMPLIES :B)` has alias `IMPLIES`, and
  `NODE IMPLIES :B` has type name `IMPLIES`. Use `(=> :B)` or `NODE => :B`
  for an anonymous implication with no key. `NODE LABEL LABEL IMPLIES`
  still names a type `LABEL` with label `IMPLIES`, and `NODE LABELS IS AS
  IMPLIES` still declares label `IS` with alias `IMPLIES`. Use `=>` when
  `IMPLIES` would otherwise be read as an identifier.
- A directed edge pattern may be prefixed with `[DIRECTED] EDGE [TYPE] name`
  or `[DIRECTED] RELATIONSHIP [TYPE] name`. Without the prefix the edge type
  is anonymous. Edge type names are bare, case-sensitive identifiers and may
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
  be combined with a type name or alias in the same endpoint. `IMPLIES`
  remains an identifier at the start of an endpoint, so use `=>` there
  to omit the key. `LIKE` and `COPY OF` preserve the saved spelling.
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
  Existing meanings take precedence in ambiguous phrases:
  `DIRECTED EDGE IMPLIES :E CONNECTING (...)` names the type `IMPLIES`.
  Use `DIRECTED EDGE => :E CONNECTING (...)` for an anonymous implied-only
  declaration. `DIRECTED EDGE LABELS LABEL IMPLIES CONNECTING (...)` still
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
    CREATE GRAPH TYPE graph_types.Directory AS {
        (:Person {name :: STRING NOT NULL}),
        (:Team {name :: STRING}),
        (:Person)-[:MEMBER_OF]->(:Team)
    }
$gql$);

SELECT gql.execute_ddl('CREATE GRAPH staff TYPED graph_types.Directory');
SELECT gql.execute_ddl('CREATE GRAPH contractors TYPED graph_types.Directory');
```

`AS` is optional before the definition; `TYPED` or `::` before the reference
is also optional. Use `CREATE GRAPH TYPE graph_types.Empty {}` to define a
named type with no element types. A bare type name means `public.name`,
regardless of SQL `search_path`; `schema.name` selects a different persistent
PostgreSQL schema. Both identifiers are case-sensitive. Creating a type requires
`CREATE` on its schema. Binding it requires `USAGE` on the schema and type,
in addition to the database `CREATE` privilege for the new graph schema.
The type uses ordinary PostgreSQL domain privileges (normally `USAGE` is
granted to `PUBLIC` by default; use `GRANT` or `REVOKE USAGE ON DOMAIN` to
control it). Graph data, ownership and policies are not shared.

`DROP GRAPH TYPE graph_types.Directory` uses PostgreSQL `DROP DOMAIN ...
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
    'CREATE GRAPH TYPE graph_types.Contractors AS COPY OF graph_types.Directory');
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
`IF EXISTS` skips an absent target with a notice. Neither form ignores an
unrelated SQL object with the same name, a permission failure, or a live
dependency that prevents dropping a graph type.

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
and policies do not carry over. Replacement uses PostgreSQL `RESTRICT`:
unrelated objects in the graph schema and blocking dependencies (for example,
an external view or a graph using the named type) cause an error rather than
being dropped. Objects owned by the graph storage, such as its ID sequence,
are dropped with it. An error or transaction rollback preserves the old object.

GQL create, replace and drop operations for the same name wait for competing
calls to finish their transactions before checking existence. Graph replacement
also waits for transactions already holding a GQL access lock on the graph.
The same-name DDL lock covers `gql.create_graph` and `gql.drop_graph`, but not
raw SQL DDL such as `CREATE SCHEMA` or `CREATE DOMAIN`.

## Dropping graphs and current limits

`DROP GRAPH directory` delegates to `gql.drop_graph`: it requires graph
ownership (or equivalent rights) and drops the PostgreSQL schema **with
`CASCADE`**, including dependent objects outside the schema. Keep shared
types in a separate schema so that dropping a graph cannot drop them.
In-place type alteration, undirected edge types, edge types with
zero or multiple labels, and copying data from an existing graph are not
implemented. Multiple endpoint pairs for an edge label must be disjoint
and share one property declaration.
See the [feature matrix](phase_2_features_en.md#iso-gql-and-sqlpgq-crosswalk) for partial ISO
coverage. The supported syntax was cross-checked against the published
[OpenGQL grammar](https://github.com/opengql/grammar/blob/main/GQL.g4);
this is not a conformance claim.
