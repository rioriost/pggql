/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_ALIGN_H
#define PG_GQL_AVERAGE_ALIGN_H

/* Move one base unit when the high part and the bounded low part have
 * opposing signs. A rounding tie then follows the sign of the total. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(high) && \valid(low) && \separated(high,low); // @{
    requires 0 <= average_align_scale <= GQL_MAX_EXACT_SCALE; // @{
    requires average_units_valid(*high,0) && average_units_valid(*low,average_align_scale); // @{
    requires average_units_valid(base,0) && average_units(base,0) > 0; // @{
    requires average_units_valid(zero,0) && average_units(zero,0) == 0; // @{
    requires -average_align_base(base) < average_units(*low,average_align_scale) < average_align_base(base); // @{
    assigns *high, *low; // @{
    ensures average_units_valid(*high,0) && average_units_valid(*low,average_align_scale); // @{
    ensures -average_align_base(base) < average_units(*low,average_align_scale) < average_align_base(base); // @{
    ensures average_units(*high,0) * average_align_base(base) + average_units(*low,average_align_scale) == // @{
       average_units(\old(*high),0) * average_align_base(base) + average_units(\old(*low),average_align_scale); // @{
    ensures average_units(\old(*high),0) > 0 && average_units(\old(*low),average_align_scale) < 0 ==> // @{
       average_units(*high,0) == average_units(\old(*high),0) - 1 && // @{
       average_units(*low,average_align_scale) == average_units(\old(*low),average_align_scale) + average_align_base(base); // @{
    ensures average_units(\old(*high),0) < 0 && average_units(\old(*low),average_align_scale) > 0 ==> // @{
       average_units(*high,0) == average_units(\old(*high),0) + 1 && // @{
       average_units(*low,average_align_scale) == average_units(\old(*low),average_align_scale) - average_align_base(base); // @{
    ensures average_units(\old(*high),0) - 1 <= average_units(*high,0) <= average_units(\old(*high),0) + 1; // @{
    ensures average_units(*high,0) > 0 ==> average_units(*low,average_align_scale) >= 0; // @{
    ensures average_units(*high,0) < 0 ==> average_units(*low,average_align_scale) <= 0; // @{
    ensures average_observed_scale(base) == 0 && average_observed_scale(\old(*high)) >= 0 && // @{
       average_observed_scale(\old(*low)) >= 0 ==> // @{
       average_observed_scale(*high) == average_observed_scale(\old(*high)) && // @{
       average_observed_scale(*low) == average_observed_scale(\old(*low)); // @{
*/
static inline void
average_align_split(Datum *high, Datum *low, Datum base, Datum zero)
{
	int			high_sign = DatumGetInt32(DirectFunctionCall2(numeric_cmp, *high, zero));
	int			low_sign = DatumGetInt32(DirectFunctionCall2(numeric_cmp, *low, zero));

	if ((high_sign > 0 && low_sign < 0) || (high_sign < 0 && low_sign > 0))
	{
		Datum		unit = NumericGetDatum(int64_to_numeric(high_sign > 0 ? 1 : -1));

		*high = DirectFunctionCall2(numeric_sub, *high, unit);
		*low = DirectFunctionCall2(high_sign > 0 ? numeric_add : numeric_sub, *low, base);
	}
}

#endif
