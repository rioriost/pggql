/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "fmgr.h"
#include "libpq/pqformat.h"
#include "nodes/miscnodes.h"
#include "utils/builtins.h"

PG_FUNCTION_INFO_V1(pg_gql_graphid_in);
PG_FUNCTION_INFO_V1(pg_gql_graphid_recv);
PG_FUNCTION_INFO_V1(pg_gql_graphid_from_bigint);

static bool
graphid_check(int64 value, Node *escontext)
{
	if (value <= 0)
		ereturn(escontext, false,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("graphid value must be between 1 and 9223372036854775807")));

	return true;
}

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

Datum
pg_gql_graphid_recv(PG_FUNCTION_ARGS)
{
	int64		value = pq_getmsgint64((StringInfo) PG_GETARG_POINTER(0));

	graphid_check(value, NULL);
	PG_RETURN_INT64(value);
}

Datum
pg_gql_graphid_from_bigint(PG_FUNCTION_ARGS)
{
	int64		value = PG_GETARG_INT64(0);

	graphid_check(value, NULL);
	PG_RETURN_INT64(value);
}
