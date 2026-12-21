/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_VARIANT_MEMBERS_H
#define PG_GQL_VARIANT_MEMBERS_H

/* The normalized union constructor flattens closed unions. Changing
 * the outer nullability of a member therefore preserves its descendants. */
// codeql[cpp/commented-out-code]
/*@ requires type_count(\null) == 0; // @{
    requires 0 <= type_count(members) <= INT32_MAX; // @{
    requires \forall integer k; 0 <= k < type_count(members) ==>
             static_variant_input(type_member(members,k)); // @{
    assigns \result \from members,nullable; // @{
    ensures type_count(\result) == type_count(members); // @{
    ensures 0 <= wp_variant_slot < type_count(members) ==>
            type_member(\result,wp_variant_slot) == variant_observation(members,wp_variant_slot,nullable); // @{
    ensures 0 <= wp_variant_slot < type_count(members) ==>
            variant_member_shape(type_member(members,wp_variant_slot),variant_observation(members,wp_variant_slot,nullable),nullable); // @{
*/
static List *
nullable_union_members(const List *members, bool nullable)
{
	List	   *result = NIL;
	int			count = list_length(members);

	/*@ loop invariant 0 <= i <= count;
	    loop invariant type_count(result) == i;
	    loop invariant 0 <= wp_variant_slot < i ==>
	          type_member(result,wp_variant_slot) == variant_observation(members,wp_variant_slot,nullable);
	    loop invariant 0 <= wp_variant_slot < i ==>
	          variant_member_shape(type_member(members,wp_variant_slot),variant_observation(members,wp_variant_slot,nullable),nullable);
	    loop assigns i,result;
	    loop variant count-i;
	*/
	for (int i = 0; i < count; i++)
	{
		GqlValueType *source = list_nth(members, i);
		GqlValueType *target = gql_type_variant(source, nullable);

		//@ ghost List *prior = result;
		result = lappend(result, target);
		//@ assert type_member(result,i) == target;
		/*@ assert 0 <= wp_variant_slot < i ==>
		           type_member(result,wp_variant_slot) == type_member(prior,wp_variant_slot); */
		//@ assert wp_variant_slot == i ==> variant_observation(members,wp_variant_slot,nullable) == target;
		/*@ assert wp_variant_slot == i ==>
		      variant_member_shape(type_member(members,wp_variant_slot),variant_observation(members,wp_variant_slot,nullable),nullable); */
	}
	return result;
}

#endif
