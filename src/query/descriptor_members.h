/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_MEMBERS_H
#define PG_GQL_DESCRIPTOR_MEMBERS_H

/* IW021. For an unconstrained pair use the first member that can
 * distinguish material types within its family. Otherwise keep the
 * first member. BOOL must not hide FLOAT in BOOL|FLOAT: falling back
 * to BOOL creates a cycle with INT and BOOL|STRING. */
// codeql[cpp/commented-out-code]
/*@ predicate informative_member{L}(List *m, integer i) =
        !type_member(m,i)->open && type_member(m,i)->family != GQL_TYPED_BOOL &&
        type_member(m,i)->family != GQL_TYPED_PATH; // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(type); // @{
    requires type->family == GQL_TYPED_ANY ==> type_count(type->members) > 0; // @{
    requires type->family == GQL_TYPED_ANY ==>
             (\forall integer i; 0 <= i < type_count(type->members) ==>
              \valid_read(type_member(type->members,i))); // @{
    assigns \result \from type, *type,
            { *type_member(type->members,i) | integer i;
              type->family == GQL_TYPED_ANY && 0 <= i < type_count(type->members) }; // @{
    ensures type->family != GQL_TYPED_ANY ==> \result == type; // @{
    ensures type->family == GQL_TYPED_ANY &&
            (\forall integer i; 0 <= i < type_count(type->members) ==>
             !informative_member(type->members,i)) ==> \result == type_member(type->members,0); // @{
    ensures type->family == GQL_TYPED_ANY ==>
            (\forall integer i; 0 <= i < type_count(type->members) && informative_member(type->members,i) &&
             (\forall integer j; 0 <= j < i ==> !informative_member(type->members,j))
             ==> \result == type_member(type->members,i)); // @{
*/
static const GqlValueType *
union_anchor(const GqlValueType *type)
{
	if (type->family != GQL_TYPED_ANY)
		return type;
	/*@ loop invariant 0 <= i <= type_count(type->members);
	    loop invariant \forall integer j; 0 <= j < i ==> !informative_member(type->members,j);
	    loop assigns i;
	    loop variant type_count(type->members) - i;
	*/
	for (int i = 0; i < list_length(type->members); i++)
	{
		const GqlValueType *t = list_nth(type->members, i);

		if (!t->open && t->family != GQL_TYPED_BOOL && t->family != GQL_TYPED_PATH)
			return t;
	}
	return list_nth(type->members, 0);
}

/* A request for ANY denotes the original union. Otherwise a closed
 * union can have multiple matching families. Respect its stored order. */
// codeql[cpp/commented-out-code]
/*@ requires type == \null || \valid_read(type); // @{
    requires type != \null && type->family == GQL_TYPED_ANY ==>
             (\forall integer i; 0 <= i < type_count(type->members) ==>
              \valid_read(type_member(type->members,i))); // @{
    assigns \result \from family, type, *type,
            { *type_member(type->members,i) | integer i;
              type != \null && type->family == GQL_TYPED_ANY && 0 <= i < type_count(type->members) }; // @{
    ensures type == \null ==> \result == \null; // @{
    ensures type != \null && type->family == family ==> \result == type; // @{
    ensures type != \null && type->family != family && type->family != GQL_TYPED_ANY ==>
            \result == \null; // @{
    ensures type != \null && type->family != family && type->family == GQL_TYPED_ANY &&
            (\forall integer i; 0 <= i < type_count(type->members) ==>
             type_member(type->members,i)->family != family) ==> \result == \null; // @{
    ensures type != \null && type->family != family && type->family == GQL_TYPED_ANY ==>
            (\forall integer i; 0 <= i < type_count(type->members) &&
             type_member(type->members,i)->family == family &&
             (\forall integer j; 0 <= j < i ==> type_member(type->members,j)->family != family)
             ==> \result == type_member(type->members,i)); // @{
*/
GqlValueType *
gql_type_component(GqlValueType *type, uint32 family)
{
	if (!type)
		return NULL;
	if (type->family == family)
		return type;
	if (type->family == GQL_TYPED_ANY)
	{
		int			n = list_length(type->members);

		/*@ loop invariant 0 <= i <= type_count(type->members);
		    loop invariant \forall integer j; 0 <= j < i ==> type_member(type->members,j)->family != family;
		    loop assigns i;
		    loop variant type_count(type->members) - i;
		*/
		for (int i = 0; i < n; i++)
		{
			GqlValueType *component = list_nth(type->members, i);

			if (component->family == family)
				return component;
		}
	}
	return NULL;
}

/* Keep the narrowest length interval containing all the input intervals.
 * A member with no length constraint makes the result unbounded. */
// codeql[cpp/commented-out-code]
/*@ requires type_count(types) > 0 && wp_value.bounds.kind == GQL_BOUND_NONE; // @{
    requires family == GQL_TYPED_STRING || family == GQL_TYPED_BYTES; // @{
    requires \forall integer i; 0 <= i < type_count(types) ==>
             \valid_read(type_member(types,i)) && \separated(type_member(types,i), &wp_value) &&
             0 <= type_member(types,i)->bounds.lower <= type_member(types,i)->bounds.upper; // @{
    assigns \result \from \nothing; // @{
    assigns wp_value.family, wp_value.open, wp_value.scale, wp_value.max_items,
            wp_value.nullable, wp_value.bounds; // @{
    ensures \result == &wp_value && \result->family == family && \result->nullable == nullable; // @{
    ensures (\result->bounds.kind == GQL_BOUND_LENGTH) <==>
            (\forall integer i; 0 <= i < type_count(types) ==> type_member(types,i)->bounds.kind == GQL_BOUND_LENGTH); // @{
    ensures \result->bounds.kind == GQL_BOUND_LENGTH ==>
            (\forall integer i; 0 <= i < type_count(types) ==>
             \result->bounds.lower <= type_member(types,i)->bounds.lower &&
             type_member(types,i)->bounds.upper <= \result->bounds.upper); // @{
    ensures \result->bounds.kind == GQL_BOUND_NONE || \result->bounds.kind == GQL_BOUND_LENGTH; // @{
*/
static GqlValueType *
combine_lengths(const List *types, uint32 family, bool nullable)
{
	GqlValueType *result = gql_value_type(family, nullable);
	GqlTypeBounds bounds = {GQL_BOUND_LENGTH, PG_INT32_MAX, 0};

	/*@ loop invariant 0 <= i <= type_count(types);
	    loop invariant bounds.kind == GQL_BOUND_LENGTH;
	    loop invariant \forall integer j; 0 <= j < i ==>
	        type_member(types,j)->bounds.kind == GQL_BOUND_LENGTH &&
	        bounds.lower <= type_member(types,j)->bounds.lower &&
	        type_member(types,j)->bounds.upper <= bounds.upper;
	    loop assigns i, bounds.lower, bounds.upper;
	    loop variant type_count(types) - i;
	*/
	for (int i = 0; i < list_length(types); i++)
	{
		const GqlValueType *t = list_nth(types, i);

		if (t->bounds.kind != GQL_BOUND_LENGTH)
			return result;
		bounds.lower = Min(bounds.lower, t->bounds.lower);
		bounds.upper = Max(bounds.upper, t->bounds.upper);
	}
	result->bounds = bounds;
	return result;
}

#endif
