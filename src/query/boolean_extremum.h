/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_BOOLEAN_EXTREMUM_H
#define PG_GQL_BOOLEAN_EXTREMUM_H

/*@ requires \valid_read(expr);
    requires expr->kind == GQL_EXPR_AGGREGATE &&
             (expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX) &&
             expr->operand != \null ==> \valid_read(expr->operand);
    requires expr->kind == GQL_EXPR_AGGREGATE &&
             (expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX) &&
             expr->operand != \null && expr->operand->type != BOOLOID &&
             expr->operand->kind == GQL_EXPR_COMPOUND && expr->operand->compound != \null ==>
               \valid_read(expr->operand->compound);
    assigns \nothing;
    ensures \result <==>
      expr->kind == GQL_EXPR_AGGREGATE &&
      (expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX) &&
      expr->operand != \null &&
      (expr->operand->type == BOOLOID ||
       (expr->operand->kind == GQL_EXPR_COMPOUND &&
        extremum_boolean_syntax(expr->operand->compound)));
*/
static bool
boolean_extremum(const GqlExpr *expr)
{
	const GqlExpr *operand = expr->operand;

	return expr->kind == GQL_EXPR_AGGREGATE &&
		(expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX) &&
		operand != NULL && (operand->type == BOOLOID ||
			(operand->kind == GQL_EXPR_COMPOUND && boolean_result_syntax(operand->compound)));
}

#endif /* PG_GQL_BOOLEAN_EXTREMUM_H */
