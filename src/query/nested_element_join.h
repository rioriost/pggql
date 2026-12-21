/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_NESTED_ELEMENT_JOIN_H
#define PG_GQL_NESTED_ELEMENT_JOIN_H

static const char nested_join_witness[] = "witnesses.g%d_id";
static const char nested_join_ambient[] = "g%d.id";
static const char nested_join_and[] = " AND ";
static const char nested_join_where[] = " WHERE ";
static const char nested_join_equality[] = " OPERATOR(gql.=) ";

/* The join proof uses the ordinary witness column, with no packed source. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(sql) && sql->count == 1 && index >= 0 && packed_origin < 0; // @{
    assigns sql->count,sql->argument[1]; // @{
    ensures sql->count == 2 && sql->argument[1] == index; // @{
*/
static void
emit_nested_witness_id(StringInfo sql, const GqlBinding *binding, int index, int packed_origin)
{
	if (packed_origin < 0)
		appendStringInfo(sql, nested_join_witness, index);
	else
		emit_packed_identity(sql, binding->node, index, packed_origin, "witnesses");
}

/* For ordinary inherited NODE bindings, the SQL filter compares the
 * current witness ID with the current ambient row's ID. PostgreSQL
 * supplies the strict equality and WHERE semantics for NULL. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(sql) && sql->count == 0 && \valid(has_condition); // @{
    requires inner != \null;
    requires \valid_read(inner) && \valid_read(ambient) && \valid_read(inner->query); // @{
    requires \valid_read(&inner->entities) && \valid_read(&ambient->entities); // @{
    requires \valid_read(&inner->query) && \valid_read(&inner->query->batched_fixed_match); // @{
    requires 0 <= local < inner->count && 0 <= outer < ambient->count; // @{
    requires \valid_read(inner->entities+local) && \valid_read(ambient->entities+outer); // @{
    requires \valid_read(&inner->entities[local].graph) && \valid_read(&ambient->entities[outer].graph); // @{
    requires inner->entities[local].node && ambient->entities[outer].node; // @{
    requires column == \null && !inner->query->batched_fixed_match && !inner->packed_ambient; // @{
    requires native_reference_graphs_readable(inner->entities[local].graph,ambient->entities[outer].graph); // @{
    requires native_reference_same_graph(inner->entities[local].graph,ambient->entities[outer].graph); // @{
    requires \separated(sql,has_condition,inner,ambient,inner->query, // @{
                        inner->entities+local,ambient->entities+outer); // @{
    requires \separated(sql,inner->entities[local].graph) && \separated(sql,ambient->entities[outer].graph); // @{
    assigns sql->count,sql->argument[0..3],*has_condition; // @{
    ensures sql->count == 4 && *has_condition; // @{
    ensures sql->argument[0] == 1 <==> \old(*has_condition); // @{
    ensures sql->argument[1] == local && sql->argument[3] == outer; // @{
*/
static void
emit_nested_element_join(StringInfo sql, const GqlBindings *inner, const GqlBindings *ambient,
						 int local, int outer, const GqlExpr *column, bool *has_condition)
{
	const GqlBinding *binding = &inner->entities[local];
	int			origin = inner->query->batched_fixed_match ? inner->first_local : -1;

	appendStringInfoString(sql, *has_condition ? nested_join_and : nested_join_where);
	if (column != NULL)
		emit_source_element_match(sql, binding, column, local, true, origin, NULL);
	else if (same_graph(binding->graph, ambient->entities[outer].graph))
	{
		GqlPackedProgramSource packed = {.scope = inner, .bindings = inner->entities};

		emit_nested_witness_id(sql, binding, local, origin);
		appendStringInfoString(sql, nested_join_equality);
		if (packed_ambient_origin(inner, outer) >= 0)
			emit_packed_program_column(sql, &packed, outer, GQL_FIXED_ID, "id");
		else
			appendStringInfo(sql, nested_join_ambient, outer);
	}
	else
		appendStringInfoString(sql, "false");
	*has_condition = true;
}

#endif /* PG_GQL_NESTED_ELEMENT_JOIN_H */
