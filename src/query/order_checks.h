/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ORDER_CHECKS_H
#define PG_GQL_ORDER_CHECKS_H

/* Binding and property-key checks before resolving ORDER BY. */

// codeql[cpp/commented-out-code]
/*@ requires a != \null ==> valid_read_string(a); // @{
    requires b != \null ==> valid_read_string(b); // @{
    assigns \nothing; // @{
    ensures \result <==> (a == \null && b == \null) ||
            (a != \null && b != \null && key_cmp(a,b) == 0); // @{
*/
static bool
same_binding_name(const char *a, const char *b)
{
	return a == NULL || b == NULL ? a == b : strcmp(a, b) == 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(page); // @{
    requires type_count(page->order_by) == 1 ==>
             \valid_read(first_order_key(page->order_by)) &&
             \valid_read(first_order_key(page->order_by)->expr); // @{
    assigns \result \from page, *page,
            { *first_order_key(m) | List *m; m == page->order_by && type_count(m) == 1 },
            { *first_order_key(m)->expr | List *m; m == page->order_by && type_count(m) == 1 }; // @{
    ensures \result != \null <==>
            page->offset == \null && page->limit == \null && type_count(page->order_by) == 1 &&
            first_order_key(page->order_by)->expr->kind == GQL_EXPR_PROPERTY &&
            !first_order_key(page->order_by)->expr->nested_value_expression &&
            first_order_key(page->order_by)->expr->type == 0; // @{
    ensures \result != \null ==> \result == first_order_key(page->order_by); // @{
*/
static const GqlOrderKey *
plain_property_order(const GqlPageClause *page)
{
	const GqlOrderKey *key;

	if (page->offset != NULL || page->limit != NULL || list_length(page->order_by) != 1)
		return NULL;
	key = linitial(page->order_by);
	if (key->expr->kind != GQL_EXPR_PROPERTY || key->expr->nested_value_expression ||
		OidIsValid(key->expr->type))
		return NULL;
	return key;
}

// codeql[cpp/commented-out-code]
/*@ requires left != \null && right != \null ==>
             \valid_read(left) && \valid_read(right) &&
             \valid_read(left->expr) && \valid_read(right->expr) &&
             valid_read_string(left->expr->variable) && valid_read_string(right->expr->variable) &&
             valid_read_string(left->expr->property) && valid_read_string(right->expr->property); // @{
    assigns \nothing; // @{
    ensures \result <==> left != \null && right != \null &&
            left->descending == right->descending && left->nulls_first == right->nulls_first &&
            key_cmp(left->expr->variable,right->expr->variable) == 0 &&
            key_cmp(left->expr->property,right->expr->property) == 0; // @{
*/
static bool
same_property_order(const GqlOrderKey *left, const GqlOrderKey *right)
{
	return left != NULL && right != NULL &&
		left->descending == right->descending && left->nulls_first == right->nulls_first &&
		strcmp(left->expr->variable, right->expr->variable) == 0 &&
		strcmp(left->expr->property, right->expr->property) == 0;
}

// codeql[cpp/commented-out-code]
/*@ predicate named_projection{L}(List *m) =
      \forall integer i; 0 <= i < type_count(m) ==>
        \valid_read(projection_at(m,i)) &&
        (projection_at(m,i)->alias == \null || valid_read_string(projection_at(m,i)->alias)); // @{
    predicate alias_hit{L}(List *m, char *name, integer i) =
      projection_at(m,i)->alias != \null && key_cmp(name,projection_at(m,i)->alias) == 0; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires valid_read_string(name) && named_projection(projections); // @{
    assigns \nothing; // @{
    ensures \result <==> (\exists integer i; 0 <= i < type_count(projections) && alias_hit(projections,name,i)); // @{
*/
static bool
is_result_alias_name(const char *name, const List *projections)
{
	int			n = list_length(projections);

	/*@ loop invariant 0 <= i <= type_count(projections);
	    loop invariant \forall integer j; 0 <= j < i ==> !alias_hit(projections,name,j);
	    loop assigns i;
	    loop variant type_count(projections) - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlExpr *item = list_nth(projections, i);

		if (item->alias != NULL && strcmp(name, item->alias) == 0)
			return true;
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_EXPR_VARIABLE ==> valid_read_string(expr->variable) && named_projection(projections); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_EXPR_VARIABLE &&
            (\exists integer i; 0 <= i < type_count(projections) && alias_hit(projections,expr->variable,i)); // @{
*/
static bool
is_result_alias(const GqlExpr *expr, const List *projections)
{
	return expr->kind == GQL_EXPR_VARIABLE &&
		is_result_alias_name(expr->variable, projections);
}

#endif
