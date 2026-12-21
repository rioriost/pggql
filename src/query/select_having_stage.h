/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_SELECT_HAVING_STAGE_H
#define PG_GQL_SELECT_HAVING_STAGE_H

/* §14.12 SR 27b. Non-aggregating scalar items are evaluated in the
 * last RETURN, after HAVING has eliminated rows. Carry their raw inputs
 * across the first projection, just as for a deferred row expression. */
/*@ requires \valid_read(plan) && \valid_read(expr);
    requires (plan->unit_return_aggregates ||
              (plan->grouped_result && !expr->group_key)) &&
             expr->row_scalar && expr->kind == GQL_EXPR_COMPOUND &&
             !expr->unit_scalar && !expr->has_horizontal_aggregate ==>
               expr->compound == \null || \valid_read(expr->compound);
    assigns \nothing;
    ensures \result <==>
      (plan->unit_return_aggregates || (plan->grouped_result && !expr->group_key)) &&
      expr->row_scalar && expr->kind == GQL_EXPR_COMPOUND &&
      !expr->unit_scalar && !expr->has_horizontal_aggregate &&
      (plan->late_select_exists || !select_having_has_exists(expr->compound));
*/
static bool
select_after_having(const GqlQueryPlan *plan, const GqlExpr *expr)
{
	return (plan->unit_return_aggregates || (plan->grouped_result && !expr->group_key)) &&
		expr->row_scalar &&
		expr->kind == GQL_EXPR_COMPOUND && !expr->unit_scalar &&
		!expr->has_horizontal_aggregate && (!scalar_has_exists(expr->compound) || plan->late_select_exists);
}

#endif /* PG_GQL_SELECT_HAVING_STAGE_H */
