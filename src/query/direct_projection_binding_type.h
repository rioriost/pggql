/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DIRECT_PROJECTION_BINDING_TYPE_H
#define PG_GQL_DIRECT_PROJECTION_BINDING_TYPE_H

/* A direct projection takes its type from the bound name in the
 * evaluation row. The RETURN alias is applied at publication. */
// codeql[cpp/commented-out-code]
/*@ predicate direct_projection_binding{L}(GqlExpr *ref) =
      ref != \null && ref->variable != \null &&
      (ref->kind == GQL_EXPR_SOURCE_COLUMN || ref->kind == GQL_EXPR_PATH_VALUE ||
       ref->kind == GQL_EXPR_GROUP_ELEMENTS || ref->kind == GQL_EXPR_GROUP_PATHS ||
       ref->kind == GQL_EXPR_ELEMENT || ref->kind == GQL_EXPR_ELEMENT_REFERENCE); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires ref == \null || \valid_read(ref); // @{
    requires direct_projection_binding(ref) ==> searchable_row(row,ref->variable); // @{
    assigns \result \from ref,*ref,row,*row,
      { *record_field(row->fields,i) | integer i; direct_projection_binding(ref) &&
        closed_row(row) && 0 <= i < type_count(row->fields) }; // @{
    ensures !direct_projection_binding(ref) ==> \result == \null; // @{
    ensures direct_projection_binding(ref) ==> field_result(row,ref->variable,\result); // @{
*/
static inline GqlValueType *
direct_projection_binding_type(const GqlExpr *ref, const GqlValueType *row)
{
	if (ref && ref->variable && (ref->kind == GQL_EXPR_SOURCE_COLUMN ||
								ref->kind == GQL_EXPR_PATH_VALUE ||
								ref->kind == GQL_EXPR_GROUP_ELEMENTS ||
								ref->kind == GQL_EXPR_GROUP_PATHS ||
								ref->kind == GQL_EXPR_ELEMENT || ref->kind == GQL_EXPR_ELEMENT_REFERENCE))
		return gql_closed_field_type(row, ref->variable);
	return NULL;
}

#endif
