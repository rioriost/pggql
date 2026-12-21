/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_DIVREM_H
#define PG_GQL_AVERAGE_DIVREM_H

/* The divisor is a positive integer. Keep the remainder in the input's
 * units, including a fractional input scale. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(remainder) && 0 <= scale <= GQL_MAX_EXACT_SCALE; // @{
    requires average_units_valid(divisor,0) && average_units(divisor,0) > 0; // @{
    requires average_units_valid(value,0) || average_units_valid(value,scale); // @{
    assigns *remainder; // @{
    ensures average_units_valid(\result,0); // @{
    ensures average_observed_scale(\result) == 0; // @{
    ensures average_observed_scale(divisor) == 0 && 0 <= average_observed_scale(value) ==> // @{
       average_observed_scale(*remainder) == average_observed_scale(value); // @{
    ensures average_units_valid(value,0) ==> average_units_valid(*remainder,0) && // @{
       average_units(\result,0) == average_trunc_quotient(average_units(value,0),average_units(divisor,0)) && // @{
       average_units(*remainder,0) == average_trunc_remainder(average_units(value,0),average_units(divisor,0)); // @{
    ensures average_units_valid(value,0) ==> // @{
       -average_units(divisor,0) < average_units(*remainder,0) < average_units(divisor,0) && // @{
       (average_units(value,0) <= 0 ==> average_units(*remainder,0) <= 0) && // @{
       (average_units(value,0) >= 0 ==> average_units(*remainder,0) >= 0); // @{
    ensures average_units_valid(value,scale) ==> average_units_valid(*remainder,scale) && // @{
       average_units(\result,0) == // @{
          average_trunc_quotient(average_units(value,scale),average_units(divisor,0)*average_decimal_power(scale)) && // @{
       average_units(*remainder,scale) == // @{
          average_trunc_remainder(average_units(value,scale),average_units(divisor,0)*average_decimal_power(scale)); // @{
    ensures average_units_valid(value,scale) ==> // @{
       -average_units(divisor,0)*average_decimal_power(scale) < average_units(*remainder,scale) // @{
                   < average_units(divisor,0)*average_decimal_power(scale) && // @{
       (average_units(value,scale) <= 0 ==> average_units(*remainder,scale) <= 0) && // @{
       (average_units(value,scale) >= 0 ==> average_units(*remainder,scale) >= 0); // @{
*/
static Datum
numeric_quotient_remainder(Datum value, Datum divisor, Datum *remainder)
{
	Datum		quotient = DirectFunctionCall2(numeric_div_trunc, value, divisor);
	Datum		product = DirectFunctionCall2(numeric_mul, quotient, divisor);

	*remainder = DirectFunctionCall2(numeric_sub, value, product);
	pfree(DatumGetPointer(product));
	return quotient;
}

#endif
