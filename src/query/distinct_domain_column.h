/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DISTINCT_DOMAIN_COLUMN_H
#define PG_GQL_DISTINCT_DOMAIN_COLUMN_H

static const char distinct_domain_where[] = " WHERE (SELECT ";
static const char distinct_domain_and[] = " AND ";

/* Check an unframed column of an already materialized DISTINCT input.
 * The closed Boolean column needs no scalar-domain check. A checked
 * CASE sends its materialized column to the existing delayed emitter. */
// codeql[cpp/commented-out-code]
/*@ predicate distinct_native_bool{L}(GqlExpr *expr) = // @{
      expr->type == BOOLOID && !expr->map_property; // @{
    predicate distinct_deferred_case{L}(GqlExpr *expr) = // @{
      (expr->type == JSONBOID || expr->map_property) && // @{
      expr->kind == GQL_EXPR_COMPOUND && \valid_read(expr->compound) && // @{
      expr->compound->kind == GQL_SCALAR_CASE; // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid(sql) && sql->count == 0; // @{
    requires \valid_read(query) && \valid_read(&query->is_select) && !query->is_select; // @{
    requires \valid_read(plan) && \valid_read(&plan->request_semantics) && plan->request_semantics; // @{
    requires \valid_read(expr) && \valid(first) && \valid(drain_projection); // @{
    requires \separated(sql,query,plan,expr,first,drain_projection); // @{
    requires column > 0 && (distinct_native_bool(expr) || distinct_deferred_case(expr)); // @{

    behavior native_bool:
      assumes distinct_native_bool(expr); // @{
      assigns \nothing; // @{
      ensures sql->count == 0; // @{
      ensures *first == \old(*first) && *drain_projection == \old(*drain_projection); // @{

    behavior deferred_case:
      assumes distinct_deferred_case(expr) && !distinct_native_bool(expr); // @{
      requires \separated(sql,expr->compound); // @{
      assigns sql->count,sql->and_branch,sql->column,sql->request,*first; // @{
      ensures sql->count == 2 && !*first && *drain_projection == \old(*drain_projection); // @{
      ensures sql->and_branch <==> !\old(*first); // @{
      ensures sql->column == column && sql->request == plan->request_semantics; // @{

    complete behaviors;
    disjoint behaviors;
*/
static void
emit_unframed_distinct_domain(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan,
							  const GqlExpr *expr, int column, bool *first, bool *drain_projection)
{
	if (checked_scalar_order(expr, !query->is_select))
	{
		appendStringInfoString(sql, *first ? distinct_domain_where : distinct_domain_and);
		if (plan->request_semantics && gql_distinct_constructor(expr))
		{
			char	   *input = psprintf("c%d", column);

			appendStringInfo(sql, "gql._distinct_scalar_domain(c%d, true) IS NOT NULL", column);
			emit_constructor_domain_checks(sql, expr->compound->constructor_items, input);
			pfree(input);
			*drain_projection = true;
		}
		else
			emit_scalar_domain_after_projection(sql, column, plan->request_semantics);
		*first = false;
	}
}

#endif /* PG_GQL_DISTINCT_DOMAIN_COLUMN_H */
