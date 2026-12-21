/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_ORDINARY_DIVISION_H
#define PG_GQL_AVERAGE_ORDINARY_DIVISION_H

/* A zero Datum requests the exact retry. A numeric zero is retained
 * when the sum itself is zero. */
// codeql[cpp/commented-out-code]
/*@ requires average_observed_numeric(low) && // @{
       average_observed_scale(low) <= ordinary_scale <= NUMERIC_MAX_DISPLAY_SCALE; // @{
    requires average_units_valid(low,ordinary_scale); // @{
    requires average_units_valid(divisor,0) && average_units(divisor,0) > 0; // @{
    requires average_units_valid(zero,0) && average_units(zero,0) == 0; // @{
    assigns \nothing; // @{
    ensures (\result == 0) <==> average_retry_ordinary(low,average_units(divisor,0),ordinary_scale); // @{
    ensures \result != 0 ==> average_observed_numeric(\result) && // @{
       average_observed_scale(\result) == ordinary_scale && average_units(\result,ordinary_scale) == // @{
          average_ordinary_coefficient(low,average_units(divisor,0),ordinary_scale); // @{
    ensures \result != 0 && average_units(low,average_observed_scale(low)) == 0 ==> // @{
       average_units(\result,ordinary_scale) == 0; // @{
*/
static inline Datum
average_try_ordinary_division(Datum low, Datum divisor, Datum zero)
{
	Datum		result = DirectFunctionCall2(numeric_div, low, divisor);

	if (!DatumGetBool(DirectFunctionCall2(numeric_eq, result, zero)) ||
		DatumGetBool(DirectFunctionCall2(numeric_eq, low, zero)))
		return result;
	return 0;
}

#endif
