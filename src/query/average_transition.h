/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_TRANSITION_H
#define PG_GQL_AVERAGE_TRANSITION_H

/* The low Numeric carries the largest display scale of the non-null
 * operands. Splitting an operand subtracts an integral multiple of the
 * base, so its low part keeps that scale, including an exact zero. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(high) && average_observed_numeric(low); // @{
    requires scale == average_observed_scale(low); // @{
    requires state == \null || (\valid_read(state) && \separated(high,state) && // @{
       average_observed_numeric(state->low) && (state->high == 0 || // @{
          (average_observed_numeric(state->high) && average_observed_scale(state->high) == 0))); // @{
    assigns *high; // @{
    ensures average_observed_numeric(\result); // @{
    ensures state == \null ==> average_observed_scale(\result) == average_observed_scale(low); // @{
    ensures state != \null ==> average_observed_scale(\result) == // @{
       average_max_observed_scale(average_observed_scale(state->low),average_observed_scale(low)); // @{
    ensures *high == 0 || (average_observed_numeric(*high) && average_observed_scale(*high) == 0); // @{
*/
static inline Datum
average_accumulate_parts(Datum low, const GqlExactAvgState *state, Datum *high)
{
	Datum		base = avg_split_base();
	Datum		magnitude = DirectFunctionCall1(numeric_abs, low);

	*high = 0;
	if (DatumGetInt32(DirectFunctionCall2(numeric_cmp, magnitude, base)) >= 0)
		*high = numeric_quotient_remainder(low, base, &low);
	if (state != NULL)
	{
		low = DirectFunctionCall2(numeric_add, state->low, low);
		if (*high != 0 && state->high != 0)
			*high = DirectFunctionCall2(numeric_add, state->high, *high);
	}
	return low;
}

/* The caller has switched to the aggregate's memory context. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(state) && count > 0; // @{
    requires average_observed_numeric(low) && (high == 0 || average_observed_numeric(high)); // @{
    assigns state->low, state->high, state->count; // @{
    ensures average_observed_numeric(state->low) && state->count == count; // @{
    ensures average_observed_scale(state->low) == average_observed_scale(low); // @{
    ensures high == 0 ==> state->high == \old(state->high); // @{
    ensures high != 0 ==> average_observed_numeric(state->high) && // @{
       average_observed_scale(state->high) == average_observed_scale(high); // @{
*/
static inline void
average_store_parts(GqlExactAvgState *state, Datum low, Datum high, int64 count)
{
	state->low = NumericGetDatum(DatumGetNumericCopy(low));
	if (high != 0)
	{
		if (state->high != 0)
			pfree(DatumGetPointer(state->high));
		state->high = NumericGetDatum(DatumGetNumericCopy(high));
	}
	state->count = count;
}

#endif
