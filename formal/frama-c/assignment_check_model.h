/* SPDX-License-Identifier: MIT */

/* Model the three argument slots observed by this function. PostgreSQL
 * considers any nonzero Datum true. A SQL NULL slot has no Boolean value. */
typedef struct WpAssignmentCall
{
	short nargs;
	struct
	{
		Datum value;
		bool isnull;
	} args[3];
} *FunctionCallInfo;

/*@ requires \valid_read(fcinfo) && 0 <= n < fcinfo->nargs <= 3;
    requires !fcinfo->args[n].isnull;
    assigns \nothing;
    ensures \result <==> fcinfo->args[n].value != 0;
*/
extern bool wp_assignment_bool(FunctionCallInfo fcinfo, int n);

#define ERRCODE_NULL_VALUE_NOT_ALLOWED MAKE_SQLSTATE('2', '2', '0', '0', '4')
#define PG_ARGISNULL(n) (fcinfo->args[n].isnull)
#define PG_GETARG_BOOL(n) wp_assignment_bool(fcinfo,n)
#include "../../src/query/assignment_check.h"
#undef PG_GETARG_BOOL
#undef PG_ARGISNULL
#undef ERRCODE_NULL_VALUE_NOT_ALLOWED
