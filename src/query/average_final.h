/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_FINAL_H
#define PG_GQL_AVERAGE_FINAL_H

/* The strict final callback folds a split sum into the dividend before
 * a normal quotient or an exact retry when the whole prefix is zero. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(state) && state->count > 0; // @{
    requires -1 <= state->scale <= GQL_MAX_EXACT_SCALE; // @{
    requires state->scale >= 0 ==> average_units_valid(state->low,state->scale); // @{
    requires state->scale < 0 ==> average_observed_numeric(state->low); // @{
    requires state->high != 0 ==> average_units_valid(state->high,0) && average_observed_scale(state->high) == 0 && // @{
       0 <= split_scale <= GQL_MAX_EXACT_SCALE && split_scale == average_align_scale && split_scale == // @{
          average_certified_final_scale(state->scale,average_observed_scale(state->low),state->count); // @{
    requires state->scale < 0 && average_observed_scale(state->low) <= NUMERIC_MAX_DISPLAY_SCALE ==> // @{
       average_observed_scale(state->low) <= ordinary_scale <= NUMERIC_MAX_DISPLAY_SCALE; // @{
    assigns \nothing; // @{
    ensures state->high != 0 ==> average_observed_numeric(\result); // @{
    ensures state->high != 0 && (state->scale >= 0 || average_observed_scale(state->low) > NUMERIC_MAX_DISPLAY_SCALE) ==> // @{
       average_units_valid(\result,split_scale) && average_observed_scale(\result) == split_scale; // @{
    ensures state->high == 0 ==> average_observed_scale(\result) == // @{
       average_low_final_scale(state->low,state->scale,state->count,ordinary_scale); // @{
    ensures state->high == 0 ==> average_observed_numeric(\result) && // @{
       average_units(\result,average_observed_scale(\result)) == // @{
          average_divide_coefficient(average_units(state->low,average_observed_scale(\result)),state->count, // @{
                                     average_decimal_power(average_observed_scale(\result))); // @{
    ensures state->scale >= 0 && state->high == 0 && average_units(state->low,state->scale) != 0 ==> // @{
       average_units(\result,state->scale) != 0; // @{
    ensures state->scale < 0 && state->high == 0 && average_observed_scale(state->low) <= NUMERIC_MAX_DISPLAY_SCALE && // @{
       average_retry_ordinary(state->low,state->count,ordinary_scale) ==> // @{
       average_units(\result,average_observed_scale(\result)) != 0; // @{
    ensures state->scale < 0 && state->high == 0 && average_observed_scale(state->low) <= NUMERIC_MAX_DISPLAY_SCALE && // @{
       average_units(state->low,average_observed_scale(state->low)) == 0 ==> // @{
       average_observed_scale(\result) == ordinary_scale && average_units(\result,ordinary_scale) == 0; // @{
*/
static Datum
average_final_result(const GqlExactAvgState *state)
{
	Datum		divisor = NumericGetDatum(int64_to_numeric(state->count));
	Datum		zero = NumericGetDatum(int64_to_numeric(0));
	Datum		low = state->low;
	Datum		whole = 0;
	Datum		result;
	int			scale = DatumGetInt32(DirectFunctionCall1(numeric_scale, low));

	if (state->high != 0)
		low = average_split_dividend(state->high, low, divisor, zero, &whole);

	/*@ assert state->high != 0 && whole == 0 ==> // @{
       average_units(low,split_scale) == average_units(state->high,0)*average_split_base_coeff(split_scale) + // @{
          average_units(state->low,split_scale); // @{
	*/
	/*@ assert state->high != 0 && split_scale == average_observed_scale(state->low) ==> // @{
       \forall integer target; split_scale <= target <= GQL_MAX_EXACT_SCALE ==> // @{
       average_split_base_coeff(target) == average_split_base_coeff(split_scale)*average_decimal_power(target-split_scale); // @{
	*/
	/*@ assert state->high != 0 && split_scale == average_observed_scale(state->low) ==> // @{
       \forall integer target; split_scale <= target <= GQL_MAX_EXACT_SCALE ==> // @{
       average_units(state->high,0)*average_split_base_coeff(target) == // @{
          (average_units(state->high,0)*average_split_base_coeff(split_scale))*average_decimal_power(target-split_scale); // @{
	*/
	/*@ assert state->high != 0 && split_scale == average_observed_scale(state->low) ==> // @{
       \forall integer target; split_scale <= target <= GQL_MAX_EXACT_SCALE ==> // @{
       average_units(state->low,target) == average_units(state->low,split_scale)*average_decimal_power(target-split_scale); // @{
	*/
	/*@ assert state->high != 0 && whole == 0 && split_scale == average_observed_scale(state->low) ==> // @{
       \forall integer target; split_scale <= target <= GQL_MAX_EXACT_SCALE ==> // @{
       average_units(low,target) == average_units(low,split_scale)*average_decimal_power(target-split_scale); // @{
	*/
	/*@ assert state->high != 0 && whole == 0 && split_scale == average_observed_scale(state->low) ==> // @{
       \forall integer target; split_scale <= target <= GQL_MAX_EXACT_SCALE ==> // @{
       average_units(low,target) == // @{
          (average_units(state->high,0)*average_split_base_coeff(split_scale) + average_units(state->low,split_scale))* // @{
             average_decimal_power(target-split_scale); // @{
	*/
	/*@ assert state->high != 0 && split_scale == average_observed_scale(state->low) ==> // @{
       \forall integer target; split_scale <= target <= GQL_MAX_EXACT_SCALE ==> // @{
       (average_units(state->high,0)*average_split_base_coeff(split_scale) + average_units(state->low,split_scale))* // @{
          average_decimal_power(target-split_scale) == // @{
       (average_units(state->high,0)*average_split_base_coeff(split_scale))*average_decimal_power(target-split_scale) + // @{
          average_units(state->low,split_scale)*average_decimal_power(target-split_scale); // @{
	*/
	/*@ assert state->high != 0 && whole == 0 && split_scale == average_observed_scale(state->low) ==> // @{
       \forall integer target; split_scale <= target <= GQL_MAX_EXACT_SCALE ==> // @{
       average_units(low,target) == average_units(state->high,0)*average_split_base_coeff(target) + // @{
          average_units(state->low,target); // @{
	*/
	/*@ assert state->scale < 0 ==> // @{
       average_observed_numeric(low) && average_observed_scale(low) == average_observed_scale(state->low); // @{
	*/
	if (state->scale < 0 && whole == 0 && scale <= NUMERIC_MAX_DISPLAY_SCALE)
	{
		/*@ assert average_units(low,ordinary_scale) == average_state_total_units(state->high,state->low,ordinary_scale); */
		result = average_try_ordinary_division(low, divisor, zero);
		if (result != 0)
		{
			/*@ assert state->high == 0 ==>
               ordinary_scale == average_low_final_scale(state->low,state->scale,state->count,ordinary_scale); */
			/*@ assert average_units(result,ordinary_scale) == average_ordinary_coefficient(low,state->count,ordinary_scale); */
			/*@ assert average_ordinary_coefficient(low,state->count,ordinary_scale) ==
               average_divide_coefficient(average_units(low,ordinary_scale),state->count,average_decimal_power(ordinary_scale)); */
			/*@ assert average_observed_scale(result) == ordinary_scale; */
			/*@ assert state->high == 0 ==> average_units(result,ordinary_scale) ==
               average_divide_coefficient(average_units(state->low,ordinary_scale),state->count,average_decimal_power(ordinary_scale)); */
			/*@ assert average_observed_numeric(result); */
			/*@ assert state->high == 0 ==>
               average_units(result,average_observed_scale(result)) ==
                  average_divide_coefficient(average_units(state->low,average_observed_scale(result)),state->count,
                                             average_decimal_power(average_observed_scale(result))); */
			/*@ assert average_units(low,average_observed_scale(result)) ==
               average_state_total_units(state->high,state->low,average_observed_scale(result)); */
			/*@ assert average_units(result,average_observed_scale(result)) ==
               average_divide_coefficient(average_units(low,average_observed_scale(result)),state->count,
                                          average_decimal_power(average_observed_scale(result))); */
			return result;
		}
		/*@ assert average_retry_ordinary(low,state->count,ordinary_scale); */
	}
	/*@ assert state->scale < 0 && whole == 0 && scale <= NUMERIC_MAX_DISPLAY_SCALE ==>
       average_retry_ordinary(low,state->count,ordinary_scale); */
	scale = average_result_scale(state->scale, scale, whole != 0, state->count);
	/*@ assert state->high != 0 && (whole != 0 || state->scale >= 0 ||
       average_observed_scale(state->low) > NUMERIC_MAX_DISPLAY_SCALE) ==> scale == split_scale; */
	/*@ assert state->high != 0 && whole == 0 && state->scale < 0 &&
       average_observed_scale(state->low) <= NUMERIC_MAX_DISPLAY_SCALE ==>
       scale == average_fallback_scale(average_observed_scale(state->low),state->count); */
	/*@ assert state->high == 0 ==> scale == average_low_final_scale(state->low,state->scale,state->count,ordinary_scale); */
	result = average_finish_parts(low, whole, divisor, zero, state, scale);
	/*@ assert average_observed_scale(result) == scale; */
	/*@ assert average_observed_numeric(result); */
	/*@ assert state->high == 0 ==>
       average_units(result,scale) ==
          average_divide_coefficient(average_units(state->low,scale),state->count,average_decimal_power(scale)); */
	/*@ assert state->high == 0 ==> average_observed_numeric(result) &&
       average_units(result,average_observed_scale(result)) ==
          average_divide_coefficient(average_units(state->low,average_observed_scale(result)),state->count,
                                     average_decimal_power(average_observed_scale(result))); */
	/*@ assert state->high != 0 && whole == 0 ==>
       average_units(low,scale) == average_split_parts(state->high,state->low,scale); */
	/*@ assert state->high != 0 && whole != 0 ==>
       average_whole_units(whole)*state->count*average_decimal_power(scale) + average_units(low,scale) ==
          average_split_parts(state->high,state->low,scale); */
	/*@ assert state->high != 0 ==> average_whole_units(whole)*average_decimal_power(scale)*state->count + average_units(low,scale) ==
       average_split_parts(state->high,state->low,scale); */
	/*@ assert state->high != 0 && average_whole_units(whole)*average_decimal_power(scale) > 0 ==> average_units(low,scale) >= 0; */
	/*@ assert state->high != 0 && average_whole_units(whole)*average_decimal_power(scale) < 0 ==> average_units(low,scale) <= 0; */
	/*@ assert state->high != 0 ==>
       average_final_parts(average_split_parts(state->high,state->low,scale),state->count,scale,
                           average_units(result,scale),average_whole_units(whole)*average_decimal_power(scale),
                           average_units(low,scale)); */
	return result;
}

#endif
