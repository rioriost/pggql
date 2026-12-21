/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_TABLE_OPERAND_H
#define PG_GQL_TABLE_OPERAND_H

/* CASE compares against its pretyped operand slot. An ordinary JSONB
 * carrier alone gives no evidence that its value denotes a TABLE. */
/*@ requires \valid_read(&expr->kind);
    requires expr->kind == GQL_SCALAR_CASE_OPERAND && source != \null ==>
             \valid_read(&source->case_operand_table);
    assigns \nothing;
    ensures expr->kind == GQL_SCALAR_CASE_OPERAND && source == \null ==> !\result;
    ensures expr->kind == GQL_SCALAR_CASE_OPERAND && source != \null ==>
            (\result <==> source->case_operand_table);
    ensures expr->kind != GQL_SCALAR_CASE_OPERAND ==>
            (\result <==> table_operand_carrier(expr) == JSONBOID &&
                          table_operand_family(expr) == GQL_TYPED_TABLE);
*/
static bool
scalar_operand_is_table(const GqlScalarExpr *expr, const GqlScalarSource *source)
{
	if (expr->kind == GQL_SCALAR_CASE_OPERAND)
		return source != NULL && source->case_operand_table;
	return scalar_natural_type(expr) == JSONBOID &&
		comparison_descriptor(expr)->family == GQL_TYPED_TABLE;
}

#endif /* PG_GQL_TABLE_OPERAND_H */
