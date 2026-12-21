/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_SORT_CHECKS_H
#define PG_GQL_SORT_CHECKS_H

/* The logical sort key remains distinct from its projected column. */

// codeql[cpp/commented-out-code]
/*@ predicate readable_keys{L}(List *keys) =
      \forall integer i; 0 <= i < type_count(keys) ==>
        \valid_read(sort_key_at(keys,i)) && \valid_read(sort_key_at(keys,i)->expr); // @{
    predicate checked_key{L}(GqlOrderKey *key, integer scalar) =
      key->expr->map_property || (scalar && key->expr->type == JSONBOID); // @{
    predicate aggregate_key{L}(GqlOrderKey *key) =
      key->column == 0 && key->contains_aggregate && key->expr->kind == GQL_EXPR_COMPOUND; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires readable_keys(keys); // @{
    assigns \nothing; // @{
    ensures \result <==> (\exists integer i; 0 <= i < type_count(keys) && checked_key(sort_key_at(keys,i),scalar_sort)); // @{
*/
static bool
has_checked_order_key(const List *keys, bool scalar_sort)
{
	int			n = list_length(keys);

	/*@ loop invariant 0 <= i <= n == type_count(keys);
	    loop invariant \forall integer j; 0 <= j < i ==> !checked_key(sort_key_at(keys,j),scalar_sort);
	    loop assigns i;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlOrderKey *key = list_nth(keys, i);

		if (checked_scalar_order(key->expr, scalar_sort))
			return true;
	}
	return false;
}

/* The value of a deferred aggregate key belongs to the amended
 * RETURN, even when every operand reused a visible result column. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires !query->is_select ==> \valid_read(plan) && readable_keys(plan->projected_order); // @{
    assigns \nothing; // @{
    ensures \result <==> !query->is_select && (\exists integer i; 0 <= i < type_count(plan->projected_order) &&
            aggregate_key(sort_key_at(plan->projected_order,i))); // @{
*/
static bool
projected_aggregate_keys(const GqlQuery *query, const GqlQueryPlan *plan)
{
	if (!query->is_select)
	{
		int			n = list_length(plan->projected_order);

		/*@ loop invariant 0 <= i <= n == type_count(plan->projected_order);
		    loop invariant \forall integer j; 0 <= j < i ==> !aggregate_key(sort_key_at(plan->projected_order,j));
		    loop assigns i;
		    loop variant n - i;
		*/
		for (int i = 0; i < n; i++)
		{
			const GqlOrderKey *key = list_nth(plan->projected_order, i);

			if (!key->column && key->contains_aggregate && key->expr->kind == GQL_EXPR_COMPOUND)
				return true;
		}
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ predicate orders_item{L}(GqlOrderKey *key, List *items, GqlExpr *e) =
      1 <= key->column <= type_count(items) && projection_at(items,key->column-1) == e; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \forall integer i; 0 <= i < type_count(query->result_page.order_by) ==>
             \valid_read(sort_key_at(query->result_page.order_by,i)); // @{
    assigns \nothing; // @{
    ensures \result <==> (\exists integer i; 0 <= i < type_count(query->result_page.order_by) &&
            orders_item(sort_key_at(query->result_page.order_by,i),query->projections,expr)); // @{
*/
static bool
ordered_result_item(const GqlQuery *query, const GqlExpr *expr)
{
	int			n = list_length(query->result_page.order_by);

	/*@ loop invariant 0 <= i <= n == type_count(query->result_page.order_by);
	    loop invariant \forall integer j; 0 <= j < i ==> !orders_item(sort_key_at(query->result_page.order_by,j),query->projections,expr);
	    loop assigns i;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlOrderKey *key = list_nth(query->result_page.order_by, i);

		if (key->column > 0 && key->column <= list_length(query->projections) &&
			(const GqlExpr *) lfirst(list_nth_cell(query->projections, key->column - 1)) == expr)
			return true;
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ predicate observed_key{L}(GqlQuery *q, List *keys, integer i) =
      sort_key_at(keys,i)->expr->deferred_sort_key ||
      (q->has_byte_cast && sort_key_at(keys,i)->expr->kind == GQL_EXPR_COMPOUND); // @{
    predicate two_observed{L}(GqlQuery *q, List *keys, integer n) =
      \exists integer i,j; 0 <= i < j < n && observed_key(q,keys,i) && observed_key(q,keys,j); // @{
*/

/* SQL can merge identical sort expressions, even volatile calls.
 * With two potentially observable occurrences, assign independent
 * columns. Comparing the expression trees here would miss different
 * GQL spellings that lower to the same SQL. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && readable_keys(keys); // @{
    assigns \nothing; // @{
    ensures \result <==> two_observed(query,keys,type_count(keys)); // @{
*/
static bool
separate_sort_occurrences(const GqlQuery *query, const List *keys)
{
	bool		seen = false;
	int			n = list_length(keys);

	/*@ loop invariant 0 <= i <= n == type_count(keys);
	    loop invariant \forall integer j,k; 0 <= j < k < i ==>
	                   !observed_key(query,keys,j) || !observed_key(query,keys,k);
	    loop invariant seen <==> (\exists integer j; 0 <= j < i && observed_key(query,keys,j));
	    loop assigns i, seen;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlOrderKey *key = list_nth(keys, i);

		if (gql_observable_sort_key(key->expr, query->has_byte_cast))
		{
			//@ assert observed_key(query,keys,i);
			if (seen)
				return true;
			//@ assert \forall integer k; 0 <= k < i ==> !observed_key(query,keys,k);
			seen = true;
		}
	}
	return false;
}

#endif
