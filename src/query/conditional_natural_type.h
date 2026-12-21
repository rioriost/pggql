/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_CONDITIONAL_NATURAL_TYPE_H
#define PG_GQL_CONDITIONAL_NATURAL_TYPE_H

/* A local model of searched CASE and COALESCE with Boolean or
 * undetermined arms. Each form uses its own links for the result
 * expressions. The resolver observes the given carrier context. */
// codeql[cpp/commented-out-code]
/*@ axiomatic BooleanConditional {
      logic integer case_arm_count(GqlScalarExpr *root);
      logic GqlScalarExpr *case_node(GqlScalarExpr *root, integer i);
    }
    predicate has_boolean_case_carrier(Oid type) = type == BOOLOID || type == 0;
    logic GqlScalarExpr *boolean_choice_arm{L}(GqlScalarExpr *root, GqlScalarExpr *node) =
        root->kind == GQL_SCALAR_CASE ? node->right : node->left;
    logic GqlScalarExpr *boolean_choice_next{L}(GqlScalarExpr *root, GqlScalarExpr *node) =
        root->kind == GQL_SCALAR_CASE ? node->otherwise : node->right;
    predicate valid_boolean_case{L}(GqlScalarExpr *root, boolean projection) =
        0 < case_arm_count(root) <= 2147483647 &&
        case_node(root,0) == root && \valid_read(&root->kind) &&
        (root->kind == GQL_SCALAR_CASE || root->kind == GQL_SCALAR_COALESCE) &&
        (\forall integer i; 0 <= i < case_arm_count(root) ==>
          \valid_read(&case_node(root,i)->left) &&
          \valid_read(&case_node(root,i)->right) &&
          \valid_read(&case_node(root,i)->otherwise) &&
          \valid_read(&case_node(root,i)->continues_conditional) &&
          boolean_choice_next(root,case_node(root,i)) == case_node(root,i+1) &&
          (case_node(root,i)->continues_conditional != 0 <==> i+1 < case_arm_count(root)) &&
          has_boolean_case_carrier(case_resolved_carrier(boolean_choice_arm(root,case_node(root,i)),projection))) &&
        has_boolean_case_carrier(case_resolved_carrier(case_node(root,case_arm_count(root)),projection));
    predicate seen_boolean_arm{L}(GqlScalarExpr *root, boolean projection, integer prefix) =
        \exists integer i; 0 <= i < prefix &&
          case_resolved_carrier(boolean_choice_arm(root,case_node(root,i)),projection) == BOOLOID;
*/

// codeql[cpp/commented-out-code]
/*@ requires valid_boolean_case(expr,projection_carrier != 0);
    assigns \nothing;
    ensures has_boolean_case_carrier(\result);
    ensures (\result == BOOLOID) <==>
        seen_boolean_arm(\old(expr),projection_carrier != 0,case_arm_count(\old(expr))) ||
        case_resolved_carrier(case_node(\old(expr),case_arm_count(\old(expr))),projection_carrier != 0) == BOOLOID;
*/
static Oid
conditional_natural_type(const GqlScalarExpr *expr, bool projection_carrier)
{
	GqlScalarKind kind = expr->kind;
	Oid			type = InvalidOid;
	bool		more;

	//@ ghost const GqlScalarExpr *root = expr;
	//@ ghost int visited = 0;
	/*@ loop invariant 0 <= visited < case_arm_count(root);
        loop invariant kind == root->kind;
        loop invariant expr == case_node(root,visited);
        loop invariant has_boolean_case_carrier(type);
        loop invariant (type == BOOLOID) <==> seen_boolean_arm(root,projection_carrier != 0,visited);
        loop assigns expr,type,more,visited;
        loop variant case_arm_count(root)-visited;
    */
	do
	{
		const GqlScalarExpr *arm = kind == GQL_SCALAR_CASE ? expr->right : expr->left;

		//@ ghost Oid previous = type;
		/*@ assert arm == boolean_choice_arm(root,case_node(root,visited)); */
		/*@ assert has_boolean_case_carrier(case_resolved_carrier(arm,projection_carrier != 0)); */
		type = gql_combined_carrier(type, scalar_type_for_context(arm, projection_carrier));
		/*@ assert has_boolean_case_carrier(type); */
		/*@ assert (type == BOOLOID) <==> previous == BOOLOID ||
		           case_resolved_carrier(arm,projection_carrier != 0) == BOOLOID; */
		/*@ assert \forall integer i; 0 <= i < visited+1 ==> i < visited || i == visited; */
		/*@ assert seen_boolean_arm(root,projection_carrier != 0,visited) ==>
		           seen_boolean_arm(root,projection_carrier != 0,visited+1); */
		/*@ assert case_resolved_carrier(arm,projection_carrier != 0) == BOOLOID ==>
		           seen_boolean_arm(root,projection_carrier != 0,visited+1); */
		/*@ assert seen_boolean_arm(root,projection_carrier != 0,visited+1) ==>
		           seen_boolean_arm(root,projection_carrier != 0,visited) ||
		           case_resolved_carrier(arm,projection_carrier != 0) == BOOLOID; */
		if (type == JSONBOID)
			return type;
		more = expr->continues_conditional;
		expr = kind == GQL_SCALAR_CASE ? expr->otherwise : expr->right;
		//@ ghost visited++;
	} while (more);
	/*@ assert visited == case_arm_count(root) && expr == case_node(root,visited); */
	/*@ assert (type == BOOLOID) <==> seen_boolean_arm(root,projection_carrier != 0,visited); */
	/*@ assert has_boolean_case_carrier(case_resolved_carrier(expr,projection_carrier != 0)); */
	return gql_combined_carrier(type, scalar_type_for_context(expr, projection_carrier));
}

#endif
