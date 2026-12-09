# Phase 2i: Label-Scoped Property Constraints

Declare stored-property rules with ordinary PostgreSQL `CHECK` constraints on
the native node or edge table. `gql.property_satisfies(jsonb, regtype, bool
DEFAULT false)` uses the same strict scalar rules as [GQL property
casts](phase_2g_property_types_en.md). A CHECK applies to GQL and native SQL
writes, including writes that do not project or cast the property.

```sql
SELECT gql.create_graph('rules');

ALTER TABLE rules.nodes ADD CONSTRAINT person_age
    CHECK (CASE WHEN labels @> ARRAY['Person']
                THEN gql.property_satisfies(properties->'age', 'pg_catalog.int4', true)
                ELSE true END);

ALTER TABLE rules.edges ADD CONSTRAINT link_weight
    CHECK (CASE WHEN label COLLATE pg_catalog."C" = 'LINK'
                THEN gql.property_satisfies(properties->'weight', 'pg_catalog.numeric')
                ELSE true END);

SELECT * FROM gql.execute('rules',
    'INSERT (n:Person {age: 36}) RETURN CAST(n.age AS INTEGER)') AS t(age integer);
```

In this example every `Person` node needs an exact 32-bit integer `age`. A
`LINK` edge may omit `weight` but cannot store it as a string. `CASE` limits the
check to the selected label and avoids extracting the value for other labels.
A node with several labels must satisfy every applicable constraint, including
when its labels change.

The supported base types are `boolean`, `integer`, `bigint`, `numeric`,
`double precision`, and `text`. Missing keys (SQL NULL from `->`) and JSON `null` satisfy an optional
rule only. The JSON string `"null"` is a string. The predicate returns `false`
for a type mismatch, fractional integer, or numeric overflow. The
[`FLOAT` conversion rules](phase_2g_property_types_en.md#types-and-comparisons)
also reject underflow to zero for `double precision`. A CHECK failure raises
`23514` and rolls back the statement. A null type or required flag raises
`22004`, and an unsupported type raises `0A000`. `regtype` identifies a base
type and cannot express precision or scale. Neither the predicate nor the CHECK
coerces stored values.

## Validation and permissions

`ADD CONSTRAINT` normally scans existing rows under an `ACCESS EXCLUSIVE`
lock. For a populated graph, use `ADD CONSTRAINT ... CHECK (...) NOT VALID`
to skip that scan and enforce the rule for new inserts and updates right away.
Repair any legacy rows, then run `ALTER TABLE rules.nodes VALIDATE CONSTRAINT
person_age`. Validation scans under `SHARE UPDATE EXCLUSIVE`, allowing
ordinary concurrent DML. It checks stored rows, not just those visible through
SELECT RLS policies. `ALTER TABLE ... DROP CONSTRAINT` removes the rule.

PostgreSQL uses native ownership, transactional DDL and dump/restore for these
constraints. GQL remains invoker; write permissions and RLS still apply, and a
visible row must satisfy its CHECK constraints. [Inline graph-type
DDL](phase_2_graph_ddl_en.md) generates similar constraints for new closed
graphs. There is no separate graph schema catalog or automatic property
typing in `RETURN`. Properties remain JSONB in `native-v2`; the on-disk
format does not change.
