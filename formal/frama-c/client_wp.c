/* SPDX-License-Identifier: MIT */

/* Pure observations of one completed libpq call. The caller keeps
 * diagnostics alive for the entire classification. Fields are the
 * accessor results, not a model of libpq's private object layout. */
#include <stdbool.h>
#include <string.h>

enum { CONNECTION_OK, CONNECTION_BAD };
typedef enum { PGRES_COMMAND_OK, PGRES_TUPLES_OK, PGRES_FATAL_ERROR, OTHER } ExecStatusType;
typedef struct { int connection; } PGconn;
typedef struct
{
	ExecStatusType kind;
	const char *severity;
	const char *state;
	const char *tag;
} PGresult;

#define PG_DIAG_SQLSTATE 'C'
#define PG_DIAG_SEVERITY_NONLOCALIZED 'V'
#define PQresultStatus(r) ((r)->kind)
#define PQstatus(c) ((c)->connection)
#define PQresultErrorField(r, which) ((which) == PG_DIAG_SQLSTATE ? (r)->state : (r)->severity)
#define PQcmdStatus(r) ((r)->tag)

#include "../../src/pggql_client.h"
