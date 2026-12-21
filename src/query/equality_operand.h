/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_EQUALITY_OPERAND_H
#define PG_GQL_EQUALITY_OPERAND_H

/* A material TABLE expression carries its identity in the last slot.
 * Both operands must have the declared TABLE reference base type. */
/*@ requires \valid(sql) && sql->count == 0;
    assigns sql->count, sql->steps[0..2], sql->conditional;
    assigns sql->expression \from expr;
    assigns sql->source \from source;
    ensures sql->expression == expr && sql->source == source &&
            sql->conditional == conditional;
    ensures !table_refs ==> sql->count == 1 && sql->steps[0] == WP_EQSQL_EXPRESSION;
    ensures table_refs ==> sql->count == 3 && sql->steps[0] == WP_EQSQL_OPEN &&
            sql->steps[1] == WP_EQSQL_EXPRESSION && sql->steps[2] == WP_EQSQL_SUFFIX;
*/
static void
emit_scalar_equality_operand(StringInfo sql, const GqlScalarExpr *expr,
							 const GqlScalarSource *source, bool conditional, bool table_refs)
{
	if (table_refs)
		appendStringInfoChar(sql, '(');
	emit_scalar_value(sql, expr, source, conditional);
	if (table_refs)
		appendStringInfoString(sql, " OPERATOR(pg_catalog.->) (-1))");
}

#endif /* PG_GQL_EQUALITY_OPERAND_H */
