/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_UNION_VOTES_H
#define PG_GQL_UNION_VOTES_H

/* A zero comparison is neutral. Opposite signs give no direction. */
/*@ requires \valid(current); // @{
    assigns *current; // @{
    ensures \result <==> next == 0 || \old(*current) == 0 ||
             (next < 0 && \old(*current) < 0) ||
             (next > 0 && \old(*current) > 0); // @{
    ensures (next == 0 || !\result) ==> *current == \old(*current); // @{
    ensures next != 0 && \result ==> *current == next; // @{
*/
static inline bool
gql_union_vote(int *current, int next)
{
	if (next == 0)
		return true;
	if (*current != 0 && (*current < 0) != (next < 0))
		return false;
	*current = next;
	return true;
}

#endif
