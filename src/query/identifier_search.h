/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_IDENTIFIER_SEARCH_H
#define PG_GQL_IDENTIFIER_SEARCH_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct GqlXidRange
{
	uint32_t	first;
	uint32_t	last;
	bool		start;
} GqlXidRange;

/* §21.3. Return a hit or the insertion point. The two inequalities
 * bracketing a miss are sufficient even at the ends of the table.
 * xid_position_matches in Lean discharges the ordering argument. */
// codeql[cpp/commented-out-code]
/*@ requires n == 0 || \valid_read(table + (0 .. n-1)); // @{
    assigns \nothing; // @{
    ensures \result <= n; // @{
    ensures (\result < n && table[\result].first <= cp <= table[\result].last) || // @{
            ((\result == 0 || table[\result - 1].last < cp) && // @{
             (\result == n || cp < table[\result].first)); // @{
*/
static inline size_t
xid_position(const GqlXidRange *table, size_t n, uint32_t cp)
{
	size_t		lo = 0;
	size_t		hi = n;

	// codeql[cpp/commented-out-code]
	/*@ loop invariant 0 <= lo <= hi <= n; // @{
	    loop invariant lo == 0 || table[lo - 1].last < cp; // @{
	    loop invariant hi == n || cp < table[hi].first; // @{
	    loop assigns lo, hi; // @{
	    loop variant hi - lo; // @{
	*/
	while (lo < hi)
	{
		size_t		mid = lo + (hi - lo) / 2;

		if (cp < table[mid].first)
			hi = mid;
		else if (cp > table[mid].last)
			lo = mid + 1;
		else
			return mid;
	}
	return lo;
}

/* After a miss the next range begins strictly after cp. */
// codeql[cpp/commented-out-code]
/*@ requires i <= n; // @{
    requires n == 0 || \valid_read(table + (0 .. n-1)); // @{
    assigns \nothing; // @{
    ensures \result <==> i < n && table[i].first <= cp && (!start || table[i].start); // @{
*/
static inline bool
xid_accept_position(const GqlXidRange *table, size_t n, uint32_t cp, bool start, size_t i)
{
	return i < n && table[i].first <= cp && (!start || table[i].start);
}

#endif
