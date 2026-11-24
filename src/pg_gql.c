/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "fmgr.h"
#include "utils/builtins.h"
#include "utils/guc.h"

#include "query/query.h"

PG_MODULE_MAGIC;

PGDLLEXPORT void _PG_init(void);

PG_FUNCTION_INFO_V1(pg_gql_version);

void
_PG_init(void)
{
	if (pg_strtoint32(GetConfigOption("server_version_num", false, false)) != PG_VERSION_NUM)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("pggql native storage requires PostgreSQL 18.7"),
				 errdetail("The runtime must match the audited build headers.")));
	gql_init_query();
}

Datum
pg_gql_version(PG_FUNCTION_ARGS)
{
	PG_RETURN_TEXT_P(cstring_to_text("0.1.0"));
}
