/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_RESULT_COLUMN_ORDINAL_H
#define PG_GQL_RESULT_COLUMN_ORDINAL_H

/* A visible RETURN alias takes precedence over structural equivalence.
 * The fallback uses the first equivalent projection in producer order. */
/*@ predicate result_column_alias{L}(GqlExpr *expr, GqlExpr *item, boolean allow_alias) =
      allow_alias && expr->kind == GQL_EXPR_VARIABLE &&
      expr->variable != \null && item->alias != \null &&
      key_cmp(expr->variable,item->alias) == 0;
    predicate result_column_match{L}(GqlExpr *expr, List *projections,
                                        boolean allow_alias, integer i) =
      result_column_alias(expr,projection_at(projections,i),allow_alias);
*/
/*@ requires \valid_read(query) && \valid_read(expr);
    requires \forall integer i; 0 <= i < type_count(query->projections) ==>
             \valid_read(projection_at(query->projections,i));
    requires allow_alias && expr->kind == GQL_EXPR_VARIABLE && expr->variable != \null ==>
             valid_read_string(expr->variable) &&
             (\forall integer i; 0 <= i < type_count(query->projections) &&
                  projection_at(query->projections,i)->alias != \null ==>
                  valid_read_string(projection_at(query->projections,i)->alias));
    requires \forall integer i,j; 0 <= i < j < type_count(query->projections) ==>
             !result_column_match(expr,query->projections,allow_alias != 0,i) ||
             !result_column_match(expr,query->projections,allow_alias != 0,j);
    assigns \nothing;
    ensures 0 <= \result <= type_count(query->projections);
    ensures \forall integer i; 0 <= i < type_count(query->projections) &&
             result_column_match(expr,query->projections,allow_alias != 0,i) ==> \result == i + 1;
    ensures (\forall integer i; 0 <= i < type_count(query->projections) ==>
             !result_column_match(expr,query->projections,allow_alias != 0,i)) ==>
             ((\result > 0 ==> result_column_equivalent(expr,projection_at(query->projections,\result-1))) &&
              (\forall integer i; 0 <= i < (\result == 0 ? type_count(query->projections) : \result-1) ==>
                 !result_column_equivalent(expr,projection_at(query->projections,i))));
*/
static int
find_result_column(const GqlQuery *query, const GqlExpr *expr, const char *clause, bool allow_alias)
{
	int			n = list_length(query->projections);
	int			alias = 0;
	int			equivalent = 0;

	/*@ loop invariant 0 <= i <= n == type_count(query->projections);
	    loop invariant 0 <= alias <= i && 0 <= equivalent <= i;
	    loop invariant \forall integer j; 0 <= j < i &&
	                   result_column_match(expr,query->projections,allow_alias != 0,j) ==> alias == j + 1;
	    loop invariant alias > 0 ==> result_column_match(expr,query->projections,allow_alias != 0,alias - 1);
	    loop invariant equivalent > 0 ==>
	                   result_column_equivalent(expr,projection_at(query->projections,equivalent - 1));
	    loop invariant \forall integer j; 0 <= j < (equivalent == 0 ? i : equivalent-1) ==>
	                   !result_column_equivalent(expr,projection_at(query->projections,j));
	    loop assigns i, alias, equivalent;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlExpr *projection = list_nth(query->projections, i);
		int			column = i + 1;

		if (allow_alias && expr->kind == GQL_EXPR_VARIABLE && same_name(expr->variable, projection->alias))
		{
			if (alias != 0)
				ereport(ERROR,
						(errcode(ERRCODE_AMBIGUOUS_COLUMN),
						 errmsg("GQL %s key \"%s\" matches more than one RETURN alias", clause, expr->variable),
						 internalerrquery(query->source),
						 internalerrposition(expr->position)));
			alias = column;
		}
		if (equivalent == 0 && equivalent_result_expr(expr, projection))
			equivalent = column;
	}
	return alias != 0 ? alias : equivalent;
}

#endif /* PG_GQL_RESULT_COLUMN_ORDINAL_H */
