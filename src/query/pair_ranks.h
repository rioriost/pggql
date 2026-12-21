/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PAIR_RANKS_H
#define PG_GQL_PAIR_RANKS_H

/* Compare the later canonical descriptor to the earlier one exactly once.
 * A zero sign places the earlier position first. */
/*@ requires 0 <= left < type_count(types) && 0 <= right < type_count(types); // @{
    assigns \nothing; // @{
    ensures \result <==> ranked_before(types,left,right); // @{
    ensures left > right ==> later_type_precedes(types,left,right) == (\result ? 1 : 0); // @{
    ensures left < right ==> later_type_precedes(types,right,left) == (\result ? 0 : 1); // @{
*/
static inline bool
gql_rank_precedes(const List *types, int left, int right)
{
	if (left > right)
		return gql_type_precedence(list_nth(types, left), list_nth(types, right)) < 0;
	if (left < right)
		return gql_type_precedence(list_nth(types, right), list_nth(types, left)) >= 0;
	return false;
}

/* Find the first canonical position of this accumulated rank. */
/*@ requires 0 <= member < INT32_MAX; // @{
    requires \valid_read(rank+(0..member)); // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= member && rank[\result] == rank[member]; // @{
    ensures \forall integer k; 0 <= k < \result ==> rank[k] != rank[member]; // @{
*/
static int
gql_first_rank_member(const int *rank, int member)
{
	int			first = 0;

	/*@ loop invariant 0 <= first <= member;
	    loop invariant \forall integer k; 0 <= k < first ==> rank[k] != rank[member];
	    loop assigns first;
	    loop variant member-first;
	*/
	while (rank[first] != rank[member])
		first++;
	return first;
}

/* Look for the third edge in the accumulated orientation. */
/*@ requires 0 <= a < count && 0 <= b < count <= INT32_MAX; // @{
    requires count == type_count(types); // @{
    assigns \nothing; // @{
    ensures -1 <= \result < count; // @{
    ensures \result >= 0 ==> ranked_before(types,b,\result) && ranked_before(types,\result,a); // @{
    ensures \forall integer k; 0 <= k < (\result < 0 ? count : \result) ==>
             !(ranked_before(types,b,k) && ranked_before(types,k,a)); // @{
*/
static int
gql_rank_cycle_member(const List *types, int count, int a, int b)
{
	/*@ loop invariant 0 <= c <= count;
	    loop invariant \forall integer k; 0 <= k < c ==>
	                   !(ranked_before(types,b,k) && ranked_before(types,k,a));
	    loop assigns c;
	    loop variant count-c;
	*/
	for (int c = 0; c < count; c++)
	{
		CHECK_FOR_INTERRUPTS();
		if (gql_rank_precedes(types, b, c) && gql_rank_precedes(types, c, a))
			return c;
	}
	return -1;
}

/* Count the incoming edges from every earlier canonical position.
 * Zero follows the same branch as a positive comparison. */
// codeql[cpp/commented-out-code]
/*@ requires 0 <= later < type_count(types) <= INT32_MAX; // @{
    requires \valid(rank + (0 .. later)); // @{
    requires rank[later] == 0; // @{
    requires \forall integer k; 0 <= k < later ==> 0 <= rank[k] < later; // @{
    assigns rank[0 .. later]; // @{
    ensures 0 <= rank[later] <= later; // @{
    ensures rank[later] == later_rank_prefix(types,later,later); // @{
    ensures \forall integer k; 0 <= k < later ==> 0 <= rank[k] <= later; // @{
    ensures \forall integer k; 0 <= k < later ==> rank[k] == \old(rank[k]) +
             later_type_precedes(types,later,k); // @{
*/
static void
gql_accumulate_pair_ranks(const List *types, int *rank, int later)
{
	/*@ loop invariant 0 <= earlier <= later;
	    loop invariant 0 <= rank[later] <= earlier;
	    loop invariant rank[later] == later_rank_prefix(types,later,earlier);
	    loop invariant \forall integer k; 0 <= k < later ==> rank[k] ==
	         \at(rank[k],Pre) + (k < earlier ? later_type_precedes(types,later,k) : 0);
	    loop invariant \forall integer k; 0 <= k < earlier ==> 0 <= rank[k] <= later;
	    loop assigns earlier, rank[0 .. later];
	    loop variant later - earlier;
	*/
	for (int earlier = 0; earlier < later; earlier++)
	{
		if (gql_type_precedence(list_nth(types, later), list_nth(types, earlier)) < 0)
			rank[earlier]++;
		else
			rank[later]++;
	}
}

/* Build all predecessor counts and reserve the output positions. */
/*@ requires 0 <= count <= INT32_MAX && count == type_count(types); // @{
    requires \valid(rank+(0..count-1)); // @{
    requires \forall integer k; 0 <= k < count ==>
      ranked_prefix(types,k,k+1) == later_rank_prefix(types,k,k); // @{
    requires \forall integer k, n; 0 <= k < n < count ==>
      ranked_prefix(types,k,n+1) == ranked_prefix(types,k,n) +
        later_type_precedes(types,n,k); // @{
    requires \valid(output) && *output == \null; // @{
    requires \separated(output,rank+(0..count-1)); // @{
    assigns rank[0..count-1]; // @{
    assigns *output \from *output, count; // @{
    ensures rank_output_size(*output) == count; // @{
    ensures \forall integer k; 0 <= k < count ==> 0 <= rank[k] < count; // @{
    ensures \forall integer k; 0 <= k < count ==> rank[k] == ranked_prefix(types,k,count); // @{
*/
static void
gql_build_pair_ranks(const List *types, int *rank, int count, List **output)
{
	/*@ loop invariant 0 <= i <= count;
	    loop invariant rank_output_size(*output) == i;
	    loop invariant \forall integer k; 0 <= k < i ==> 0 <= rank[k] < i;
	    loop invariant \forall integer k; 0 <= k < i ==> rank[k] == ranked_prefix(types,k,i);
	    loop assigns i,*output,rank[0..count-1];
	    loop variant count-i;
	*/
	for (int i = 0; i < count; i++)
	{
		CHECK_FOR_INTERRUPTS();
		rank[i] = 0;
		gql_accumulate_pair_ranks(types, rank, i);
		//@ assert rank[i] == ranked_prefix(types,i,i+1);
		/*@ assert \forall integer k; 0 <= k < i ==>
		    ranked_prefix(types,k,i+1) == ranked_prefix(types,k,i) + later_type_precedes(types,i,k);
		*/
		*output = lappend(*output, NULL);
	}
}

#endif
