/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_NUMERIC_PRECISION_H
#define PG_GQL_NUMERIC_PRECISION_H

#include <stdbool.h>
#include <stdint.h>

#include "../record_layout.h"

#define GQL_MAX_DECLARED_EXACT_SCALE (INT32_MAX - GQL_MAX_EXACT_INTEGER_DIGITS)

/* The general exact declaration retains the integral digit budget of
 * the carrier and adds its declared scale to form the precision. */
// codeql[cpp/commented-out-code]
/*@ requires 0 <= scale <= GQL_MAX_DECLARED_EXACT_SCALE; // @{
    assigns \nothing; // @{
    ensures \result == 131072 + scale; // @{
    ensures scale <= \result <= 2147483647; // @{
*/
static int32_t
general_decimal_precision(int32_t scale)
{
	return GQL_MAX_EXACT_INTEGER_DIGITS + scale;
}

/* GQL descriptor precision excludes the implicit leading bit of a
 * normal significand. Scale excludes the sign of the exponent. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures single ==> \result == 23; // @{
    ensures !single ==> \result == 52; // @{
*/
static int32_t
floating_precision(bool single)
{
	return single ? 23 : 52;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures single ==> \result == 7; // @{
    ensures !single ==> \result == 10; // @{
*/
static int32_t
floating_scale(bool single)
{
	return single ? 7 : 10;
}

/* Compare ranks without subtracting, including the unbounded sentinel. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result == -1 <==> a < b; // @{
    ensures \result == 0 <==> a == b; // @{
    ensures \result == 1 <==> a > b; // @{
*/
static int
compare_int(int64_t a, int64_t b)
{
	return a < b ? -1 : a > b ? 1 : 0;
}

/* These two conversions implement precisionUnits in PggqlFormal.lean.
 * The flagger can retain a precision as large as INT32_MAX. Widen
 * before multiplying so every bounded rank stays below INT64_MAX. */
// codeql[cpp/commented-out-code]
/*@ requires precision >= 0; // @{
    assigns \nothing; // @{
    ensures \result == 3322 * precision; // @{
    ensures 0 <= \result < 9223372036854775807; // @{
    ensures \result > 256000 <==> precision >= 78; // @{
*/
static int64_t
decimal_precision_units(int32_t precision)
{
	return INT64_C(3322) * precision;
}

/* Integer widths include the sign bit. Floating inputs already count
 * only the precision digits and therefore use signed_integer = false. */
// codeql[cpp/commented-out-code]
/*@ requires 0 <= width <= 256; // @{
    requires signed_integer ==> width > 0; // @{
    assigns \nothing; // @{
    ensures signed_integer ==> \result == 1000 * (width - 1); // @{
    ensures !signed_integer ==> \result == 1000 * width; // @{
    ensures 0 <= \result <= 256000; // @{
*/
static int64_t
binary_precision_units(int32_t width, bool signed_integer)
{
	return INT64_C(1000) * (width - (signed_integer ? 1 : 0));
}

#endif
