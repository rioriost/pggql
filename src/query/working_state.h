/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_WORKING_STATE_H
#define PG_GQL_WORKING_STATE_H

#include <stdbool.h>

/* §4.8.1. One explicit site disables the entire corresponding default.
 * Unary describes the grammar production, not the runtime row count. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> !record && !table; // @{
*/
static inline bool
gql_implicit_input(bool record, bool table)
{
	return !(record || table);
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> unary && !record && !table && !result; // @{
*/
static inline bool
gql_implicit_output(bool unary, bool record, bool table, bool result)
{
	return unary && !(record || table || result);
}

/* The empty type is distinct from both the null type and an unspecified
 * site. A material table with no rows still has a result type. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> immaterial && !nullable; // @{
*/
static inline bool
gql_empty_result(bool immaterial, bool nullable)
{
	return immaterial && !nullable;
}

/* §4.15.4. Merge two sorted, unique name sequences. Advance the left
 * cursor on bit 0 and the right on bit 1. If both advance the incoming
 * field wins. Never compare a field beyond the end of either sequence. */
// codeql[cpp/commented-out-code]
/*@ requires left || right; // @{
    assigns \nothing; // @{
    ensures 1 <= \result <= 3; // @{
    ensures (\result == 1) <==> left && (!right || order < 0); // @{
    ensures (\result == 2) <==> right && (!left || order > 0); // @{
    ensures (\result == 3) <==> left && right && order == 0; // @{
*/
static inline int
gql_record_merge_step(bool left, bool right, int order)
{
	if (!left)
		return 2;
	if (!right || order < 0)
		return 1;
	return order == 0 ? 3 : 2;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures !\result <==> !original && !incoming; // @{
*/
static inline bool
gql_amended_nullable(bool original, bool incoming)
{
	return original || incoming;
}

/* Closed record descriptors and binding layouts use half-open ranges. */
// codeql[cpp/commented-out-code]
/*@ requires 0 <= lo < hi; // @{
    assigns \nothing; // @{
    ensures lo <= \result < hi; // @{
    ensures \result - lo == (hi - lo) / 2; // @{
*/
static inline int
gql_field_midpoint(int lo, int hi)
{
	return lo + (hi - lo) / 2;
}

/* Retain exactly the searched half, excluding the failed comparison. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(lo) && \valid(hi) && \separated(lo, hi); // @{
    requires 0 <= *lo <= mid < *hi && cmp != 0; // @{
    assigns *lo, *hi; // @{
    ensures \old(*lo) <= *lo <= *hi <= \old(*hi); // @{
    ensures *hi - *lo < \old(*hi) - \old(*lo); // @{
    ensures cmp < 0 ==> *lo == \old(*lo) && *hi == mid; // @{
    ensures cmp > 0 ==> *lo == mid + 1 && *hi == \old(*hi); // @{
*/
static inline void
gql_field_narrow(int *lo, int *hi, int mid, int cmp)
{
	if (cmp < 0)
		*hi = mid;
	else
		*lo = mid + 1;
}

#endif
