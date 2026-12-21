/* SPDX-License-Identifier: MIT */

#ifndef __FRAMAC__
#include "postgres.h"

#include "fmgr.h"
#include "libpq/pqformat.h"
#include "nodes/miscnodes.h"
#include "utils/builtins.h"
#endif /* !__FRAMAC__ */

PG_FUNCTION_INFO_V1(pg_gql_graphid_in);
PG_FUNCTION_INFO_V1(pg_gql_graphid_recv);
PG_FUNCTION_INFO_V1(pg_gql_graphid_from_bigint);

// codeql[cpp/commented-out-code]
/*@ requires graphid_context(escontext);
    assigns escontext[0 .. graphid_context_limit(escontext)]; // @{
    ensures \result <==> value > 0; // @{
    ensures !graphid_soft{Pre}(escontext) ==> value > 0; // @{
    ensures escontext == \null || escontext->soft == \old(escontext->soft);
    ensures graphid_soft{Pre}(escontext) && value > 0 ==>
       escontext->error_code == \old(escontext->error_code);
    ensures graphid_soft{Pre}(escontext) && value <= 0 ==>
       escontext->error_code == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE;
    behavior admitted:
      assumes value > 0;
      assigns \nothing;
    behavior soft_rejection:
      assumes value <= 0 && graphid_soft(escontext);
      assigns escontext->error_code \from value; // @{
      ensures escontext->error_code == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE;
    behavior hard_rejection:
      assumes value <= 0 && !graphid_soft(escontext);
      assigns \nothing;
      ensures \false; // @{
    complete behaviors;
    disjoint behaviors;
*/
static bool
graphid_check(int64 value, Node *escontext)
{
	if (value <= 0)
		ereturn(escontext, false,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("graphid value must be between 1 and 9223372036854775807")));

	return true;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(fcinfo) && \valid_read(fcinfo->text);
    requires graphid_context(fcinfo->context);
    requires fcinfo->context == \null || \separated(fcinfo->context, fcinfo, fcinfo->text);
    requires graphid_input_status(fcinfo->text->status);
    requires graphid_soft(fcinfo->context) ==> fcinfo->context->error_code == 0;
    assigns fcinfo->context[0 .. graphid_context_limit(fcinfo->context)];
    ensures !graphid_soft{Pre}(\old(fcinfo->context)) ==>
        \old(fcinfo->text->status) == 0 && \old(fcinfo->text->decoded) > 0;
    ensures \old(fcinfo->text->status) == 0 && \old(fcinfo->text->decoded) > 0 ==>
        \result == \old(fcinfo->text->decoded);
    ensures graphid_soft{Pre}(\old(fcinfo->context)) && \old(fcinfo->text->status) != 0 ==>
        \result == 0 && fcinfo->context->error_code == \old(fcinfo->text->status);
    ensures graphid_soft{Pre}(\old(fcinfo->context)) &&
        \old(fcinfo->text->status) == 0 && \old(fcinfo->text->decoded) <= 0 ==>
        \result == 0 && fcinfo->context->error_code == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE;
    ensures graphid_soft{Pre}(\old(fcinfo->context)) &&
        \old(fcinfo->text->status) == 0 && \old(fcinfo->text->decoded) > 0 ==>
        fcinfo->context->error_code == 0;
*/
Datum
pg_gql_graphid_in(PG_FUNCTION_ARGS)
{
	int64		value = pg_strtoint64_safe(PG_GETARG_CSTRING(0),
										 fcinfo->context);

	if (SOFT_ERROR_OCCURRED(fcinfo->context) ||
		!graphid_check(value, fcinfo->context))
		PG_RETURN_INT64(0);

	PG_RETURN_INT64(value);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(fcinfo) && \valid(fcinfo->message);
    requires \separated(fcinfo, fcinfo->message);
    requires 0 <= fcinfo->message->cursor <= fcinfo->message->length;
    assigns fcinfo->message->cursor \from fcinfo->message->cursor, fcinfo->message->length;
    ensures \result > 0 && \result == \old(fcinfo->message->decoded);
    ensures \old(fcinfo->message->length) - \old(fcinfo->message->cursor) >= 8;
    ensures fcinfo->message->cursor == \old(fcinfo->message->cursor) + 8;
*/
Datum
pg_gql_graphid_recv(PG_FUNCTION_ARGS)
{
	int64		value = pq_getmsgint64((StringInfo) PG_GETARG_POINTER(0));

	graphid_check(value, NULL);
	PG_RETURN_INT64(value);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(fcinfo);
    assigns \nothing;
    ensures \result > 0 && \result == \old(fcinfo->integer);
*/
Datum
pg_gql_graphid_from_bigint(PG_FUNCTION_ARGS)
{
	int64		value = PG_GETARG_INT64(0);

	graphid_check(value, NULL);
	PG_RETURN_INT64(value);
}
