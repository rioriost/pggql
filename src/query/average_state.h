/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_AVERAGE_STATE_H
#define PG_GQL_AVERAGE_STATE_H

typedef struct GqlExactAvgState
{
	int64		count;
	Datum		low;
	Datum		high;
	int			scale;
} GqlExactAvgState;

/* A valid published state contains at least one non-null operand.
 * Return zero to keep the prior state when the new operand is SQL NULL. */
// codeql[cpp/commented-out-code]
/*@ requires state == \null || (\valid_read(state) && state->count > 0); // @{
    assigns \nothing; // @{
    ensures state == \null || state->scale == scale; // @{
    ensures \result == 0 <==> input_null; // @{
    ensures !input_null && state == \null ==> \result == 1; // @{
    ensures !input_null && state != \null ==> // @{
       state->count < INT64_MAX && \result == state->count + 1; // @{
*/
static inline int64
average_step_count(const GqlExactAvgState *state, bool input_null, int scale)
{
	if (state != NULL && state->scale != scale)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL exact average result scale must be constant within a group")));
	if (input_null)
		return 0;
	if (state != NULL && state->count == PG_INT64_MAX)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL exact average operand count is out of range")));
	return state == NULL ? 1 : state->count + 1;
}

#endif
