/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RANK_PLACEMENT_H
#define PG_GQL_RANK_PLACEMENT_H

/* Keep an occupied position intact and let the caller report a collision. */
/*@ requires \valid(slot) && member != \null; // @{
    assigns *slot; // @{
    ensures \result <==> \old(rank_slot_at(slot,0)) == \null; // @{
    ensures \result ==> rank_slot_at(slot,0) == member; // @{
    ensures !\result ==> rank_slot_at(slot,0) == \old(rank_slot_at(slot,0)); // @{
*/
static inline bool
gql_place_rank_slot(ListCell *slot, GqlValueType *member)
{
	if (lfirst(slot))
		return false;
	lfirst(slot) = member;
	return true;
}

/* The result is the first encountered occupied rank or count. */
/*@ requires 0 <= count <= INT32_MAX && count == type_count(types); // @{
    requires \valid(slots+(0..count-1)) && \valid_read(rank+(0..count-1)); // @{
    requires \separated(slots+(0..count-1),rank+(0..count-1)); // @{
    requires \forall integer k; 0 <= k < count ==> 0 <= rank[k] < count; // @{
    requires \forall integer k; 0 <= k < count ==> type_member(types,k) != \null; // @{
    assigns slots[0..count-1]; // @{
    ensures 0 <= \result <= count; // @{
    ensures \result < count ==> rank_slot_at(slots,rank[\result]) != \null; // @{
*/
static int
gql_place_ranked_types(const List *types, const int *rank, ListCell *slots, int count)
{
	/*@ loop invariant 0 <= i <= count;
	    loop assigns i,slots[0..count-1];
	    loop variant count-i;
	*/
	for (int i = 0; i < count; i++)
	{
		int			position = rank[i];
		ListCell   *slot;

		//@ assert 0 <= position < count;
		slot = &slots[position];
		//@ assert \valid(slot);
		if (!gql_place_rank_slot(slot, list_nth(types, i)))
			return i;
	}
	return count;
}

#endif
