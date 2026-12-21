/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PROPERTY_SHAPE_H
#define PG_GQL_PROPERTY_SHAPE_H

#include "site_domain.h"

/* A required property can implement an optional one of the same
 * declared type. Change only the copy's outer nullability. */
// codeql[cpp/commented-out-code]
/*@ predicate property_compatible{L}(GqlValueType *r, GqlValueType *x) =
      (!x->nullable || r->nullable) && adjusted_rank(x,r) == 0; // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(required) && \valid_read(actual); // @{
    assigns \nothing; // @{
    ensures actual->nullable && !required->nullable ==> !\result; // @{
    ensures !actual->nullable || required->nullable ==>
            (\result <==> adjusted_rank(actual,required) == 0); // @{
*/
static inline bool
property_type_matches(const GqlValueType *required, const GqlValueType *actual)
{
	GqlValueType value;

	if (!gql_nullability_aligned(actual->nullable, required->nullable))
		return false;
	value = *actual;
	value.nullable = required->nullable;
	//@ assert value == { *actual \with .nullable = required->nullable };
	return gql_type_precedence(&value, required) == 0;
}

/* Search in the remaining suffix. Both records are in increasing
 * order. A successful match consumes the field and all prior names.
 * An unsuccessful match ends the entire comparison. */
// codeql[cpp/commented-out-code]
/*@ requires 0 <= cursor <= type_count(fields); // @{
    requires valid_read_string(name) && named_fields(fields); // @{
    requires sorted_for(fields,name); // @{
    requires key_position(fields,name) == -1 || cursor <= key_position(fields,name); // @{
    assigns \nothing; // @{
    ensures \result == key_position(fields,name); // @{
    ensures \result < 2147483647; // @{
    ensures \result == -1 || cursor <= \result < type_count(fields); // @{
*/
static int
next_property_index(const List *fields, const char *name, int cursor)
{
	int			n = list_length(fields);

	/*@ loop invariant cursor <= i <= type_count(fields);
	    loop invariant key_position(fields,name) == -1 || i <= key_position(fields,name);
	    loop assigns i;
	    loop variant type_count(fields) - i;
	*/
	for (int i = cursor; i < n; i++)
	{
		const GqlTypeField *field = list_nth(fields, i);
		int			diff = strcmp(name, field->name);

		if (diff < 0)
			break;
		if (diff == 0)
		{
			//@ assert key_position(fields,name) == i;
			return i;
		}
	}
	return -1;
}

/* Names in both canonical sets are unique. For each required name
 * its position in the candidate is -1 on a miss. All common names
 * occur in the same order, so one cursor suffices for both records.
 * first_mismatch is a specification witness: the least unsatisfied
 * field, or the arity if all fields match. Neither the search nor the
 * definition of property_found reads this witness. */
// codeql[cpp/commented-out-code]
/*@ logic integer actual_pos{L}(List *a, List *b, integer i) =
       key_position(b,record_field(a,i)->name); // @{
    predicate property_lists{L}(List *a, List *b) =
      0 <= type_count(b) && named_fields(a) && named_fields(b) &&
      (\forall integer i; 0 <= i < type_count(a) ==>
          \valid_read(record_field(a,i)->type) && sorted_for(b,record_field(a,i)->name)) &&
      (\forall integer j; 0 <= j < type_count(b) ==> \valid_read(record_field(b,j)->type)) &&
      (\forall integer i,k; 0 <= i < k < type_count(a) && actual_pos(a,b,i) >= 0 &&
          actual_pos(a,b,k) >= 0 ==> actual_pos(a,b,i) < actual_pos(a,b,k)); // @{
    predicate property_found{L}(List *a, List *b, integer i) =
      actual_pos(a,b,i) >= 0 &&
      property_compatible(record_field(a,i)->type,record_field(b,actual_pos(a,b,i))->type); // @{
    predicate mismatch_index{L}(List *a, List *b) =
       0 <= first_mismatch(a,b) <= type_count(a) &&
       (\forall integer k; 0 <= k < first_mismatch(a,b) ==> property_found(a,b,k)) &&
       (first_mismatch(a,b) < type_count(a) ==> !property_found(a,b,first_mismatch(a,b))); // @{
    predicate accepts_properties{L}(GqlValueType *required, GqlValueType *actual) =
      \forall integer i; 0 <= i < type_count(required->fields) ==>
            property_found(required->fields,actual->fields,i); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(required) && \valid_read(actual); // @{
    requires property_lists(required->fields, actual->fields); // @{
    requires mismatch_index(required->fields, actual->fields); // @{
    assigns \nothing; // @{
    ensures \result <==> accepts_properties(required,actual); // @{
*/
static bool
property_shape_matches(const GqlValueType *required, const GqlValueType *actual)
{
	const List *a = required->fields;
	const List *b = actual->fields;
	int			n = list_length(a);
	int			next = 0;

	/*@ loop invariant 0 <= i <= type_count(a);
	    loop invariant 0 <= next <= type_count(b);
	    loop invariant i <= first_mismatch(a,b);
	    loop invariant i < type_count(a) ==> actual_pos(a,b,i) == -1 || next <= actual_pos(a,b,i);
	    loop assigns i,next;
	    loop variant type_count(a) - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlTypeField *field = list_nth(a, i);
		int			j = next_property_index(b, field->name, next);
		const GqlTypeField *other;

		//@ assert j == actual_pos(a,b,i);
		if (j < 0)
		{
			//@ assert !property_found(a,b,i);
			return false;
		}
		//@ assert named_fields(b);
		//@ assert \valid_read(record_field(b,j));
		other = list_nth(b, j);
		if (!property_type_matches(field->type, other->type))
		{
			//@ assert !property_found(a,b,i);
			return false;
		}
		next = j + 1;
		//@ assert property_found(a,b,i);
		//@ assert i < first_mismatch(a,b);
	}
	return true;
}

#endif
