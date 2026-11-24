# Phase 2g: Explicit Scalar Property Types

`gql.query` and `gql.execute` support strict `CAST(variable.key AS type)` for
selected JSONB scalars. This is an experimental query expression, not a
schema declaration, a storage change, or a claim of ISO GQL cast conformance.
Plain `variable.key` still returns JSONB and uses the existing JSONB equality
rules.

## Types and comparisons

| CAST target | Exact SQL type | Accepted non-null JSON value |
| --- | --- | --- |
| `BOOLEAN` | `boolean` | `true` or `false` |
| `INTEGER` | `integer` | An integral number in the signed 32-bit range |
| `BIGINT` | `bigint` | An integral number in the signed 64-bit range |
| `DECIMAL` | `numeric` | A JSON number, with PostgreSQL numeric precision and no typmod |
| `STRING` | `text` | A JSON string, without JSON quoting |

`CAST` and the target names are case-insensitive. Missing properties and JSON
null become SQL NULL. The JSON string `"null"` is a string, not a null.
There is no coercion among numbers, strings and booleans. Arrays and objects
are not scalars. A mismatched JSON type raises `42804`, a fractional integer
cast `22023`, and an integral overflow `22003`. For example, `1.0` fits
INTEGER, but `1.5` and `"1"` do not; nothing is rounded. Precision/scale
arguments, domains and alternate SQL result types are not accepted.

In WHERE, the right operand is a scalar literal or named JSONB parameter
converted under the same rules as the left operand. All five types support
`=` and `<>`; INTEGER, BIGINT and DECIMAL additionally support `<`, `<=`, `>`,
and `>=`. Null comparisons remain unknown. Text comparisons follow
PostgreSQL collation rules. RETURN DISTINCT compares the projected SQL values.

After the [Phase 2a setup](phase_2a_query_en.md), for example:

```sql
SELECT gql.set_properties('query_example', '1', '{"name":"Ada","age":36}');

SELECT *
FROM gql.query(
    'query_example',
    'MATCH (n) WHERE CAST(n.age AS INTEGER) >= $min
     RETURN GRAPH_ID(n), CAST(n.name AS STRING), CAST(n.age AS INTEGER)',
    '{"min":30}'
) AS t(id gql.graphid, name text, age integer);
```

## Scope and evaluation

- **RETURN:** Supported for singleton node and edge bindings in fixed and
  [bounded quantified paths](phase_2b_paths_en.md), including named interior
  nodes and fixed edges. Quantified reads convert only selected matches that
  survive clause WHERE, before `DISTINCT`. Group variables are lists, not
  individual elements with properties. Return images of
  [mutations](phase_2e_mutations_en.md) and [INSERT](phase_2f_insert_en.md)
  support casts within their existing scope.
- **WHERE:** Supported for a single node pattern, including node mutations.
  CAST predicates in edge and multi-pattern matches are rejected so a type
  error cannot precede the visibility checks for the full match. For a visible
  node, SQL does not guarantee evaluation order among Boolean predicates; do not use
  another predicate as a short-circuit guard.
- **Writes:** SET values and pattern INSERT maps can cast an eligible MATCH
  property, including in quantified matches, without extending the scope of
  property references. The scalar is stored as JSONB. A missing or null source
  removes the key in SET and omits it in INSERT. CAST cannot be an assignment
  target. A failed cast aborts the whole write statement. To also validate
  stored JSONB properties, declare a [Phase 2i constraint](phase_2i_property_constraints_en.md).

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
