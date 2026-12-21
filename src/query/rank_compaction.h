/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RANK_COMPACTION_H
#define PG_GQL_RANK_COMPACTION_H

/* Keep the first of each adjacent run of equal canonical descriptors. */
/*@ requires 0 <= count <= INT32_MAX; // @{
    requires \valid(cells+(0..count-1)) && \valid(pairs); // @{
    requires \separated(cells+(0..count-1),pairs); // @{
    requires rank_compact_measure(cells,count); // @{
    assigns cells[0..count-1], *pairs; // @{
    ensures 0 <= \result <= count; // @{
    ensures count > 0 ==> \result > 0; // @{
    ensures \old(*pairs) ==> *pairs; // @{
    ensures \result == rank_compact_length{Pre}(cells,count); // @{
*/
static int
gql_compact_rank_candidates(ListCell *cells, int count, bool *pairs)
{
	int			kept = 0;

	/*@ loop invariant 0 <= kept <= i <= count;
	    loop invariant i > 0 ==> kept > 0;
	    loop invariant \at(*pairs,Pre) ==> *pairs;
	    loop invariant kept == rank_compact_length{Pre}(cells,i);
	    loop invariant \forall integer j; i <= j < count ==>
	                   rank_slot_at(cells,j) == rank_slot_at{Pre}(cells,j);
	    loop invariant i > 0 ==> canonical_key(rank_slot_at(cells,kept-1)) ==
	                             canonical_key(rank_slot_at{Pre}(cells,i-1));
	    loop assigns i,kept,cells[0..count-1],*pairs;
	    loop variant count-i;
	*/
	for (int i = 0; i < count; i++)
	{
		/*@ assert rank_slot_at(cells,i) == rank_slot_at{Pre}(cells,i); */
		if (kept)
		{
			int comparison = canonical_order(&cells[kept - 1], &cells[i]);

			/*@ assert comparison == 0 <==> !rank_run_start{Pre}(cells,i); */
			if (!comparison)
			{
				/*@ assert canonical_key(rank_slot_at(cells,kept-1)) ==
				           canonical_key(rank_slot_at{Pre}(cells,i)); */
				/*@ assert rank_compact_length{Pre}(cells,i+1) == kept; */
				continue;
			}
		}
		/*@ assert rank_run_start{Pre}(cells,i); */
		/*@ assert rank_compact_length{Pre}(cells,i+1) == kept + 1; */
		*pairs |= needs_pair_order(lfirst(&cells[i]));
		lfirst(&cells[kept]) = lfirst(&cells[i]);
		/*@ assert rank_slot_at(cells,kept) == rank_slot_at{Pre}(cells,i); */
		kept++;
		/*@ assert canonical_key(rank_slot_at(cells,kept-1)) ==
		           canonical_key(rank_slot_at{Pre}(cells,i)); */
	}
	return kept;
}

#endif
