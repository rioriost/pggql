/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ASSIGNMENT_CHECK_H
#define PG_GQL_ASSIGNMENT_CHECK_H

/* §4.17.3 and §22.10 GR 4 a. Null input is governed by the target's
 * nullability. The compatibility result matters for present input. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(fcinfo) && fcinfo->nargs == 3; // @{
    requires \valid_read(fcinfo->args + (0..2)); // @{
    assigns \nothing; // @{
    ensures fcinfo->args[0].isnull ==>
        \result == ((!fcinfo->args[2].isnull && fcinfo->args[2].value != 0) ?
                     ERRCODE_NULL_VALUE_NOT_ALLOWED : 0); // @{
    ensures !fcinfo->args[0].isnull && fcinfo->args[1].isnull ==>
        \result == GQL_STATUS_INVALID_VALUE_TYPE; // @{
    ensures !fcinfo->args[0].isnull && !fcinfo->args[1].isnull ==>
        \result == (fcinfo->args[1].value != 0 ? 0 : GQL_STATUS_INVALID_CONSTRAINT); // @{
*/
static inline int
assignment_check_status(FunctionCallInfo fcinfo)
{
	if (PG_ARGISNULL(0))
		return !PG_ARGISNULL(2) && PG_GETARG_BOOL(2) ? ERRCODE_NULL_VALUE_NOT_ALLOWED : 0;
	if (PG_ARGISNULL(1))
		return GQL_STATUS_INVALID_VALUE_TYPE;
	return PG_GETARG_BOOL(1) ? 0 : GQL_STATUS_INVALID_CONSTRAINT;
}

#endif
