/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_COUNT_DOMAIN_H
#define PG_GQL_COUNT_DOMAIN_H

#include <stdint.h>

#define GQL_COUNT_EXCESS (UINT64_C(1) << 63)

/* Preserve an excessive partial count until all remaining factors
 * have been seen. A later zero makes the exact count zero. */
// codeql[cpp/commented-out-code]
/*@ requires x <= 9223372036854775808; // @{
    assigns \nothing; // @{
    ensures \result <= 9223372036854775808; // @{
    ensures x * degree <= 9223372036854775807 ==> \result == x * degree; // @{
    ensures x * degree > 9223372036854775807 ==> \result == 9223372036854775808; // @{
*/
static inline uint64_t
gql_count_product(uint64_t x, uint64_t degree)
{
	if (!degree)
		return 0;
	if ((x > INT32_MAX || degree > UINT32_MAX) && x > (uint64_t) INT64_MAX / degree)
		return GQL_COUNT_EXCESS;
	return x * degree;
}

/* Prefix counts contribute only if there is a complete suffix. Defer
 * the range error until the final reduction. */
// codeql[cpp/commented-out-code]
/*@ requires x <= 9223372036854775808 && y <= 9223372036854775808; // @{
    assigns \nothing; // @{
    ensures \result <= 9223372036854775808; // @{
    ensures x + y <= 9223372036854775807 ==> \result == x + y; // @{
    ensures x + y > 9223372036854775807 ==> \result == 9223372036854775808; // @{
*/
static inline uint64_t
gql_count_prefix(uint64_t x, uint64_t y)
{
	return x >= GQL_COUNT_EXCESS - y ? GQL_COUNT_EXCESS : x + y;
}

/* Round a truncated quotient to nearest, with ties away from zero.
 * Compare against ceil(count / 2) without doubling the signed residue. */
// codeql[cpp/commented-out-code]
/*@ requires count > 0; // @{
    assigns \nothing; // @{
    ensures \result == 1 <==> 2 * residue >= count; // @{
    ensures \result == -1 <==> 2 * residue <= -count; // @{
    ensures \result == 0 <==> -count < 2 * residue < count; // @{
*/
static inline int
gql_average_correction(int64_t residue, int64_t count)
{
	int64_t		midpoint = count / 2 + count % 2;

	if (residue >= midpoint)
		return 1;
	if (residue <= -midpoint)
		return -1;
	return 0;
}

#endif
