/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_SITE_DOMAIN_H
#define PG_GQL_SITE_DOMAIN_H

#include <stdbool.h>
#include <stdint.h>

/* §4.12.7. An explicit cardinality constrains a list even when its
 * element type was omitted. A maximum of -1 denotes no explicit limit.
 * Zero is used internally for the type of an empty list constructor. */
// codeql[cpp/commented-out-code]
/*@ requires maximum >= -1; // @{
    assigns \nothing; // @{
    ensures \result <==> !has_element && maximum == -1; // @{
*/
static inline bool
gql_list_is_open(bool has_element, int64_t maximum)
{
	return !has_element && maximum < 0;
}

/* The absence of a bound dominates all finite bounds. Never turn
 * infinity into a machine integer by adding one to the largest bound. */
// codeql[cpp/commented-out-code]
/*@ requires a >= -1 && b >= -1; // @{
    assigns \nothing; // @{
    ensures (\result == -1) <==> (a == -1 || b == -1); // @{
    ensures a >= 0 && b >= 0 ==> \result >= a && \result >= b; // @{
    ensures \result == a || \result == b; // @{
*/
static inline int64_t
gql_list_join_max(int64_t a, int64_t b)
{
	return a < 0 || b < 0 ? -1 : a > b ? a : b;
}

// codeql[cpp/commented-out-code]
/*@ requires a >= -1 && b >= -1; // @{
    assigns \nothing; // @{
    ensures -1 <= \result <= 1; // @{
    ensures (\result == 0) <==> a == b; // @{
    ensures (\result == -1) <==> (a >= 0 && (b == -1 || a < b)); // @{
    ensures (\result == 1) <==> (b >= 0 && (a == -1 || b < a)); // @{
*/
static inline int
gql_list_bound_order(int64_t a, int64_t b)
{
	if (a == b)
		return 0;
	if (a < 0 || b < 0)
		return a < 0 ? 1 : -1;
	return a < b ? -1 : 1;
}

/* §22.10. The runtime must still check that every removed item is null. */
// codeql[cpp/commented-out-code]
/*@ requires size >= 0 && maximum >= -1; // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= size; // @{
    ensures maximum < 0 || maximum >= size ==> \result == size; // @{
    ensures 0 <= maximum < size ==> \result == maximum; // @{
*/
static inline int
gql_list_keep(int size, int64_t maximum)
{
	return maximum >= 0 && maximum < size ? (int) maximum : size;
}

/* §4.17.4.1. A required site may widen nullability, never narrow it. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures !source_nullable ==> \result; // @{
    ensures source_nullable ==> (\result <==> target_nullable); // @{
*/
static inline bool
gql_nullability_aligned(bool source_nullable, bool target_nullable)
{
	return !source_nullable || target_nullable;
}

/* §4.12.8. An explicitly constrained reference cannot be compatible
 * with an unconstrained one, even when both carriers are the same. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> ((left_open && right_open) || // @{
             (!left_open && !right_open && same_constraint)); // @{
*/
static inline bool
gql_reference_compatible(bool left_open, bool right_open, bool same_constraint)
{
	return left_open == right_open && (left_open || same_constraint);
}

#endif
