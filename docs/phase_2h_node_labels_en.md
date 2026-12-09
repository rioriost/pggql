# Phase 2h: Native Node Labels

This experimental subset adds labels to native nodes, without declaring graph
types or claiming ISO GQL conformance.
[Phase 2i](phase_2i_property_constraints_en.md) adds label-scoped property checks.

```sql
SELECT gql.create_graph('label_example');

SELECT labels FROM gql.execute('label_example',
    'INSERT (n:Person&Member {name: ''Ada''}) RETURN LABELS(n)')
AS t(labels text[]);

SELECT id FROM gql.query('label_example',
    'MATCH (n:(Member|Person)&!Suspended) RETURN GRAPH_ID(n)')
AS t(id gql.graphid);
```

- In `MATCH`, `:Label` and `IS Label` test membership. `!` (not) binds tighter than `&`
  (and), which binds tighter than `|` (or). Parentheses override precedence.
  A negation takes a label name, wildcard, or parenthesized expression (§16.8):
  use `!(!Label)`, not `!!Label`, for nested negation.
  An element matching multiple alternatives does not produce extra bindings.
  For example, `[e:KNOWS|FOLLOWS]` matches either stored edge label; an edge
  still stores exactly one label. An unlabeled node satisfies `:!Label`.
- The `G074` wildcard `%` matches an element with at least one label.
  `(IS !%)` or `(:!%)` matches unlabeled nodes; `[IS %]` or `[:%]`
  matches any visible edge because every edge has a label.
- A labeled predicate (`G111`) is `n IS [NOT] LABELED Person|Member`
  or `n:Person|Member`. `IS NOT LABELED` negates the entire label expression.
  The operand must be a named node or edge, not a path or a
  [group variable](phase_2b_paths_en.md#group-variables) outside its term.
  In clause or inline `WHERE` it filters; in `RETURN` it produces a SQL
  `boolean` without dropping false rows, including in `gql.execute`.
  For example, `MATCH (n) RETURN n IS LABELED % AS has_label` returns false
  for unlabeled nodes. Input sort keys, supported terminal sort keys, read
  grouping keys, and `COUNT` arguments also accept labeled predicates.
  General Boolean result expressions and property assignment from a labeled
  predicate are not supported.
- `gql.request` and `gql.flag` accept flat and nested label expressions under
  the shared 2 MiB source budget, without a separate label nesting limit.
  This budget is independent of the number of labels stored on an element.
  Direct SQL query and write entry points retain the 16-term and 32-level
  limits. Names are [GQL identifiers](phase_2a_query_en.md#supported-feature-matrix)
  of at most 127 characters. Membership compares exact decoded names, without
  case folding or Unicode normalization, even if an edge column's SQL
  collation compares those spellings as equal. Where all matched edge columns
  have deterministic collations, their existing label indexes remain eligible.
  Repeating a name in a match conjunction, such as
  `:Person&Person`, does not change which nodes match. Conditions work on anonymous elements too;
  when a variable is reused, all its label conditions must hold.
- Label expressions work in fixed and bounded quantified reads and write
  input matches. Put conditions on existing endpoints in MATCH, not INSERT.
  The INSERT pattern still declares labels using `:Label&Other` on new
  nodes (with distinct names) or a single `:Label` on a new edge. A match with no binding does not
  reserve IDs.
- In quantified paths, the start label condition controls seed admission.
  The edge condition applies to every hop of its term.
  The terminal condition controls completion, including zero-hop paths, and
  applies before shortest selection. An admitted prefix that fails the
  terminal condition counts toward `max_states` and can still be extended.
  Clause `WHERE` label tests follow the existing post-selection rules;
  for example, rejecting a selected path never promotes a longer one.
  Label tests do not disable eligible automatic BFS. Quantified mutations
  recheck target-only label conditions on the tuple they modify.
- `LABELS(node)` is a project-specific `text[]` projection.
  It preserves storage order and returns an empty array for an unlabeled node.
  Pattern matching ignores label order; SQL array equality and DISTINCT do not.
  Single-term quantified reads still do not support `LABELS`.
  GQL changes to existing labels are not supported.

## Storage, indexing and privileges

The `native-v2` format stores `nodes.labels` as a non-null `text[]` in the
native node record (tag `0x31`). The edge body and adjacency format are
unchanged. The default is an empty array; `gql.create_node` still creates an
unlabeled node and `gql.nodes` keeps its existing result shape. Direct SQL can
write labels with the relevant column privileges. A table CHECK rejects
duplicate, null, empty and oversized labels, more than 16 labels, and arrays
with a shape other than empty or one-dimensional and 1-based.

Node membership uses bytewise equality, with a single indexable `@>` test
for a simple label or conjunction. Long uniform runs can use an array
operator or an array slice. Large mixed expressions are evaluated from a
single compiled argument, avoiding one PostgreSQL predicate per name.
No label index is created automatically.
For selective queries a graph owner can add
`CREATE INDEX ON label_example.nodes USING gin (labels)`; the PostgreSQL
planner chooses when to use it. Labels are stored as text, not compact catalog IDs.

Matching, projection and writes use the caller's access privileges, RLS and
ordinary MVCC snapshots. Labeled INSERT requires INSERT on `labels` as well
as the existing grants. If a policy relies on labels, use column privileges
and WITH CHECK to control who can set them. Endpoint labels are MATCH conditions,
not constraints on the stored edge's endpoints after creation.

Recreate development databases from `native-v1`. There is no in-place upgrade
for this unreleased format.
