/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_SCALE_H
#define PG_GQL_AVERAGE_SCALE_H

/* Apply the correction in coefficient units before restoring scale. */
// codeql[cpp/commented-out-code]
/*@ requires 0 < count && 0 <= scale <= GQL_MAX_EXACT_SCALE; // @{
    requires average_units_valid(whole,0) && average_units_valid(fraction,0) &&
             average_units_valid(remainder,0); // @{
    requires -count < average_units(remainder,0) < count; // @{
    requires average_observed_scale(whole) == 0 && average_observed_scale(fraction) == 0; // @{
    assigns \nothing; // @{
    ensures average_units_valid(\result,scale) && average_observed_scale(\result) == scale; // @{
    ensures average_units(\result,scale) ==
        average_units(whole,0) * average_decimal_power(scale) + average_units(fraction,0) +
        average_correction_units(average_units(remainder,0),count); // @{
*/
static inline Datum
average_finish_scale(Datum whole, Datum fraction, Datum remainder, int64 count, int scale)
{
	int64		residue = numeric_int8_opt_error(DatumGetNumeric(remainder), NULL);
	int			correction = gql_average_correction(residue, count);
	char	   *digits;

	if (correction)
		fraction = DirectFunctionCall2(numeric_add, fraction,
									 NumericGetDatum(int64_to_numeric(correction)));
	digits = DatumGetCString(DirectFunctionCall1(numeric_out, fraction));
	return DirectFunctionCall2(numeric_add, whole,
							   NumericGetDatum(numeric_from_decimal(digits, -scale)));
}

/* Scale the first remainder alone, then divide its coefficient again. */
// codeql[cpp/commented-out-code]
/*@ requires 0 < count && 0 <= scale <= GQL_MAX_EXACT_SCALE; // @{
    requires average_units_valid(total,scale) && average_units_valid(divisor,0); // @{
    requires average_units(divisor,0) == count; // @{
    assigns \nothing; // @{
    ensures average_units_valid(\result,scale) && average_observed_scale(\result) == scale; // @{
    ensures average_units(\result,scale) ==
       average_divide_coefficient(average_units(total,scale),count,average_decimal_power(scale)); // @{
*/
static Datum
divide_at_scale(Datum total, Datum divisor, int64 count, int scale)
{
	Datum		remainder;
	Datum		whole = numeric_quotient_remainder(total, divisor, &remainder);
	char	   *digits = DatumGetCString(DirectFunctionCall1(numeric_out, remainder));
	Datum		coefficient = NumericGetDatum(numeric_from_decimal(digits, scale));
	Datum		fraction = numeric_quotient_remainder(coefficient, divisor, &remainder);

	return average_finish_scale(whole, fraction, remainder, count, scale);
}

#endif
