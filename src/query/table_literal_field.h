/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_TABLE_LITERAL_FIELD_H
#define PG_GQL_TABLE_LITERAL_FIELD_H

/* §4.13.3. The columns of the table literal have the same types
 * as the corresponding values of a RETURN statement. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(scalar) && \separated(scalar,&wp_value); // @{
    requires approximate || scalar->type == jbvNull || scalar->type == jbvBool || // @{
             scalar->type == jbvString || scalar->type == jbvNumeric; // @{
    requires wp_value.bounds.kind == GQL_BOUND_NONE && wp_value.bounds.lower == 0 && // @{
             wp_value.bounds.upper == 0; // @{
    assigns \result \from \nothing; // @{
    assigns wp_value.family,wp_value.open,wp_value.nullable,wp_value.scale,wp_value.max_items; // @{
    assigns wp_value.bounds; // @{
    ensures \result == &wp_value && \valid(\result); // @{
    ensures !\result->open && \result->max_items == -1; // @{
    ensures (\result->nullable != 0) <==> !approximate && scalar->type == jbvNull; // @{
    ensures approximate ==> \result->family == GQL_TYPED_FLOAT && \result->scale == 10; // @{
    ensures !approximate && scalar->type == jbvNumeric ==> // @{
            \result->family == GQL_TYPED_DEC && \result->scale == literal_numeric_scale(scalar->val.numeric); // @{
    ensures !approximate && scalar->type == jbvNumeric ==> 0 <= \result->scale <= 16383; // @{
    ensures !approximate && scalar->type == jbvString ==> \result->family == GQL_TYPED_STRING && \result->scale == -1; // @{
    ensures !approximate && (scalar->type == jbvBool || scalar->type == jbvNull) ==> // @{
            \result->family == GQL_TYPED_BOOL && \result->scale == -1; // @{
    ensures \result->bounds.kind == GQL_BOUND_NONE && \result->bounds.lower == 0 && \result->bounds.upper == 0; // @{
*/
static GqlValueType *
table_literal_field(const JsonbValue *scalar, bool approximate)
{
	if (approximate)
		return gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {0}, 0, false);
	switch (scalar->type)
	{
		case jbvNull:
			return gql_null_static_type();
		case jbvBool:
			return gql_value_type(GQL_TYPED_BOOL, false);
		case jbvString:
			return gql_value_type(GQL_TYPED_STRING, false);
		case jbvNumeric:
		{
			int			scale = DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(scalar->val.numeric)));

			return gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scale, false);
		}
		default:
			elog(ERROR, "invalid GQL table literal field");
	}
	pg_unreachable();
}

#endif
