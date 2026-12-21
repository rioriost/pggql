/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_BINDING_COLUMN_ORDER_H
#define PG_GQL_BINDING_COLUMN_ORDER_H

#include "working_state.h"

#ifndef GQL_BINDING_COLUMN_ARG
#define GQL_BINDING_COLUMN_ARG void
#endif

/* A layout is ordered by alias. The producer ordinal travels with the
 * original column, independently of that order. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(left) && // @{
             \valid_read(right); // @{
    requires \valid_read(left->field) && // @{
             \valid_read(right->field); // @{
    requires valid_read_string(left->field->alias) && // @{
             valid_read_string(right->field->alias); // @{
    assigns \nothing; // @{
    ensures \result == key_cmp(left->field->alias, // @{
                               right->field->alias); // @{
*/
static int
binding_column_order(const GQL_BINDING_COLUMN_ARG *left, const GQL_BINDING_COLUMN_ARG *right)
{
	const GqlBindingColumn *a = left;
	const GqlBindingColumn *b = right;

	return strcmp(a->field->alias, b->field->alias);
}

#undef GQL_BINDING_COLUMN_ARG

/* Index of the matching alias in the heading, or -1 if absent.
 * binding_layout supplies readable columns with sorted, unique aliases.
 * The model uses their comparison signs to locate that index. */
// codeql[cpp/commented-out-code]
/*@ axiomatic BindingColumnPosition {
      logic integer binding_column_position(GqlBindingColumn *columns, integer count, char *name);
    }
    predicate binding_slot_readable{L}(GqlBindingColumn *item) =
      \valid_read(item) && \valid_read(item->field) && valid_read_string(item->field->alias); // @{
    predicate binding_column_ordered{L}(GqlBindingColumn *columns, integer count, char *name) =
      \let at = binding_column_position(columns,count,name);
      -1 <= at < count &&
      (\forall integer i; 0 <= i < count ==>
        ((key_cmp(name,columns[i].field->alias) == 0 <==> i == at) &&
         (0 <= at < i ==> key_cmp(name,columns[i].field->alias) < 0) &&
         (i < at ==> key_cmp(name,columns[i].field->alias) > 0))); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires 0 <= i < count && valid_read_string(name); // @{
    requires \forall integer k; 0 <= k < count ==> binding_slot_readable(columns + k); // @{
    requires binding_column_ordered(columns,count,name); // @{
    assigns \nothing; // @{
    ensures \result == key_cmp(name,columns[i].field->alias); // @{
    ensures \result == 0 <==> i == binding_column_position(columns,count,name); // @{
    ensures 0 <= binding_column_position(columns,count,name) < i ==> \result < 0; // @{
    ensures i < binding_column_position(columns,count,name) ==> \result > 0; // @{
*/
static inline int
binding_lookup_cmp(const GqlBindingColumn *columns, int count pg_attribute_unused(),
				   const char *name, int i)
{
	Assert(i >= 0 && i < count);
	return strcmp(name, columns[i].field->alias);
}

// codeql[cpp/commented-out-code]
/*@ requires count >= 0; // @{
    requires count == 0 || \valid_read(columns + (0 .. count - 1)); // @{
    requires valid_read_string(name); // @{
    requires \forall integer i; 0 <= i < count ==> binding_slot_readable(columns + i); // @{
    requires binding_column_ordered(columns,count,name); // @{
    assigns \nothing; // @{
    ensures -1 <= \result < count; // @{
    ensures \result == binding_column_position(columns,count,name); // @{
*/
static int
find_binding_column(const GqlBindingColumn *columns, int count, const char *name)
{
	int			lo = 0;
	int			hi = count;

	/*@ loop invariant 0 <= lo <= hi <= count;
	    loop invariant binding_column_position(columns,count,name) == -1 ||
	                   lo <= binding_column_position(columns,count,name) < hi;
	    loop assigns lo, hi;
	    loop variant hi - lo;
	*/
	while (lo < hi)
	{
		int			mid = gql_field_midpoint(lo, hi);
		int			cmp = binding_lookup_cmp(columns, count, name, mid);

		if (!cmp)
			return mid;
		gql_field_narrow(&lo, &hi, mid, cmp);
	}
	//@ assert binding_column_position(columns,count,name) == -1;
	return -1;
}

#endif /* PG_GQL_BINDING_COLUMN_ORDER_H */
