/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_RECOMPOSE_H
#define PG_GQL_AVERAGE_RECOMPOSE_H

/* Fold the high remainder back into the low dividend after aligning
 * the signs. A nonzero whole part is carried to the final addition. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(whole) && *whole == 0; // @{
    requires 0 <= scale <= GQL_MAX_EXACT_SCALE && scale == average_align_scale; // @{
    requires average_units_valid(high,0) && average_units_valid(low,scale); // @{
    requires average_observed_scale(high) == 0 && average_observed_numeric(low); // @{
    requires average_observed_scale(divisor) == 0; // @{
    requires average_units_valid(divisor,0) && average_units(divisor,0) > 0; // @{
    requires average_units_valid(zero,0) && average_units(zero,0) == 0; // @{
    assigns *whole; // @{
    ensures average_units_valid(\result,scale) && average_observed_numeric(\result) && // @{
       average_observed_scale(\result) == average_observed_scale(low); // @{
    ensures *whole == 0 || (average_units_valid(*whole,0) && average_observed_scale(*whole) == 0); // @{
    ensures \forall integer target; scale <= target <= GQL_MAX_EXACT_SCALE ==> // @{
       average_units_valid(\result,target) && // @{
       average_units(\result,target) == average_units(\result,scale)*average_decimal_power(target-scale); // @{
    ensures average_whole_units(*whole) * average_units(divisor,0) * average_decimal_power(scale) + // @{
       average_units(\result,scale) == // @{
       average_units(high,0)*average_split_base_coeff(scale) + average_units(low,scale); // @{
    ensures average_whole_units(*whole) > 0 ==> average_units(\result,scale) >= 0; // @{
    ensures average_whole_units(*whole) < 0 ==> average_units(\result,scale) <= 0; // @{
    ensures (*whole == 0) <==> (average_whole_units(*whole) == 0); // @{
    ensures average_split_prefix_nonzero(high,low,average_units(divisor,0),scale) ==> *whole != 0; // @{
*/
static inline Datum
average_split_dividend(Datum high, Datum low, Datum divisor, Datum zero, Datum *whole)
{
	Datum		base = avg_split_base();
	Datum		carry = numeric_quotient_remainder(low, base, &low);
	Datum		remainder;
	Datum		prefix;

	/*@ assert average_units(carry,0)*average_split_base_coeff(scale) + average_units(low,scale) ==
       average_units(\at(low,Pre),scale); */
	/*@ assert average_split_prefix_nonzero(\at(high,Pre),\at(low,Pre),average_units(divisor,0),scale) ==>
       average_units(carry,0) == 0; */
	high = DirectFunctionCall2(numeric_add, high, carry);
	/*@ assert average_split_prefix_nonzero(\at(high,Pre),\at(low,Pre),average_units(divisor,0),scale) ==>
       average_units(high,0) == average_units(\at(high,Pre),0); */
	/*@ assert average_units(high,0) * average_split_base_coeff(scale) ==
       (average_units(\at(high,Pre),0) + average_units(carry,0)) * average_split_base_coeff(scale); */
	/*@ assert average_units(high,0) * average_split_base_coeff(scale) ==
       average_units(\at(high,Pre),0) * average_split_base_coeff(scale) +
       average_units(carry,0) * average_split_base_coeff(scale); */
	/*@ assert average_units(high,0)*average_split_base_coeff(scale) + average_units(low,scale) ==
       average_units(\at(high,Pre),0)*average_split_base_coeff(scale) +
          (average_units(carry,0)*average_split_base_coeff(scale) + average_units(low,scale)); */
	/*@ assert average_units(high,0)*average_split_base_coeff(scale) + average_units(low,scale) ==
       average_units(\at(high,Pre),0)*average_split_base_coeff(scale) + average_units(\at(low,Pre),scale); */
	average_align_split(&high, &low, base, zero);
	/*@ assert average_split_prefix_nonzero(\at(high,Pre),\at(low,Pre),average_units(divisor,0),scale) ==>
       average_units(high,0) >= average_units(divisor,0) || average_units(high,0) <= -average_units(divisor,0); */
	/*@ assert average_units(high,0)*average_split_base_coeff(scale) + average_units(low,scale) ==
       average_units(\at(high,Pre),0)*average_split_base_coeff(scale) + average_units(\at(low,Pre),scale); */
	/*@ ghost Datum bounded_low = low; */
	/*@ assert average_units(high,0)*average_split_base_coeff(scale) + average_units(bounded_low,scale) ==
       average_units(\at(high,Pre),0)*average_split_base_coeff(scale) + average_units(\at(low,Pre),scale); */
	prefix = numeric_quotient_remainder(high, divisor, &remainder);
	/*@ assert average_split_prefix_nonzero(\at(high,Pre),\at(low,Pre),average_units(divisor,0),scale) ==>
       average_units(prefix,0) != 0; */
	/*@ assert average_units(prefix,0) * average_units(divisor,0) + average_units(remainder,0) == average_units(high,0); */
	low = DirectFunctionCall2(numeric_add, low, DirectFunctionCall2(numeric_mul, remainder, base));
	/*@ assert average_units(low,scale) == average_units(remainder,0)*average_split_base_coeff(scale) + average_units(bounded_low,scale); */
	/*@ assert (average_units(prefix,0)*average_units(divisor,0) + average_units(remainder,0)) *
       average_split_base_coeff(scale) == average_units(high,0)*average_split_base_coeff(scale); */
	/*@ assert average_units(prefix,0)*average_units(divisor,0)*average_split_base_coeff(scale) +
       average_units(remainder,0)*average_split_base_coeff(scale) == average_units(high,0)*average_split_base_coeff(scale); */
	/*@ assert average_units(prefix,0)*average_units(divisor,0)*average_split_base_coeff(scale) + average_units(low,scale) ==
       average_units(high,0)*average_split_base_coeff(scale) + average_units(bounded_low,scale); */
	/*@ assert average_units(prefix,0)*average_units(divisor,0)*average_split_base_coeff(scale) + average_units(low,scale) ==
       average_units(\at(high,Pre),0)*average_split_base_coeff(scale) + average_units(\at(low,Pre),scale); */
	if (!DatumGetBool(DirectFunctionCall2(numeric_eq, prefix, zero)))
		*whole = DirectFunctionCall2(numeric_mul, prefix, base);
	/*@ assert average_whole_units(*whole) == average_units(prefix,0) * average_split_base_amount; */
	return low;
}

/* Round the adjusted low dividend, then restore the integral prefix. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(state) && state->count > 0; // @{
    requires 0 <= scale <= GQL_MAX_EXACT_SCALE && average_units_valid(low,scale); // @{
    requires average_units_valid(divisor,0) && average_units(divisor,0) == state->count; // @{
    requires average_units_valid(zero,0) && average_units(zero,0) == 0; // @{
    requires whole == 0 || (average_units_valid(whole,0) && average_observed_scale(whole) == 0); // @{
    assigns \nothing; // @{
    ensures average_units_valid(\result,scale); // @{
    ensures average_units(\result,scale) == average_whole_units(whole) * average_decimal_power(scale) + // @{
       average_divide_coefficient(average_units(low,scale),state->count,average_decimal_power(scale)); // @{
    ensures whole == 0 && average_units(low,scale) != 0 ==> average_units(\result,scale) != 0; // @{
    ensures average_observed_scale(\result) == scale; // @{
*/
static inline Datum
average_finish_parts(Datum low, Datum whole, Datum divisor, Datum zero,
                     const GqlExactAvgState *state, int scale)
{
	Datum		result;

	result = divide_at_scale(low, divisor, state->count, scale);
	if (whole != 0)
		result = DirectFunctionCall2(numeric_add, whole, result);
	else if (DatumGetBool(DirectFunctionCall2(numeric_eq, result, zero)) &&
			 !DatumGetBool(DirectFunctionCall2(numeric_eq, low, zero)))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("nonzero GQL exact average rounded to zero"),
				 state->scale >= 0 ? gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE) : 0));
	return result;
}

#endif
