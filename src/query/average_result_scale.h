/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_RESULT_SCALE_H
#define PG_GQL_AVERAGE_RESULT_SCALE_H

/* Keep enough extra places to divide one input unit by the count. */
// codeql[cpp/commented-out-code]
/*@ requires -1 <= requested <= GQL_MAX_EXACT_SCALE; // @{
    requires 0 <= observed <= GQL_MAX_EXACT_SCALE && count > 0; // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= GQL_MAX_EXACT_SCALE; // @{
    ensures requested >= 0 ==> \result == requested; // @{
    ensures requested < 0 && has_whole && observed <= NUMERIC_MAX_DISPLAY_SCALE ==> \result == observed; // @{
    ensures requested < 0 && (!has_whole || observed > NUMERIC_MAX_DISPLAY_SCALE) ==> // @{
       \result == average_fallback_scale(observed,count); // @{
    ensures requested < 0 ==> \result >= observed; // @{
*/
static inline int
average_result_scale(int requested, int observed, bool has_whole, int64 count)
{
	int			scale = observed;

	if (requested >= 0)
		return requested;
	if (has_whole && observed <= NUMERIC_MAX_DISPLAY_SCALE)
		return observed;

	/*@ loop invariant 0 <= n <= count - 1; // @{
	    loop invariant observed <= scale <= GQL_MAX_EXACT_SCALE; // @{
	    loop invariant scale + average_decimal_length(n) == observed + average_decimal_length(count - 1); // @{
	    loop assigns n, scale; // @{
	    loop variant n; // @{
	*/
	for (int64 n = count - 1; n > 0 && scale < GQL_MAX_EXACT_SCALE; n /= 10)
		scale++;
	return scale;
}

#endif
