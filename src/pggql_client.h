/* SPDX-License-Identifier: MIT */
#ifndef PGGQL_CLIENT_H
#define PGGQL_CLIENT_H

#ifndef __FRAMAC__
#include <libpq-fe.h>
#endif
#include <string.h>
#include "client_status.h"

/* The driver owns its connection, result, notice receiver and diagnostics.
 * These two optional strings have static lifetime. NULL means that this
 * adapter has no GQL condition to add. It never implies success. */
typedef struct PggqlClientStatus
{
	const char *code;
	const char *description;
} PggqlClientStatus;

#ifndef __FRAMAC__
static const char pggql_sql_error[] = "ERROR";
static const char pggql_sql_denied[] = "42501";
static const char pggql_sql_transaction_rollback[] = "40000";
static const char pggql_sql_serialization[] = "40001";
static const char pggql_sql_transaction_integrity[] = "40002";
static const char pggql_sql_deadlock[] = "40P01";
static const char pggql_sql_rollback[] = "ROLLBACK";
#else
extern const char pggql_sql_error[6];
extern const char pggql_sql_denied[6];
extern const char pggql_sql_transaction_rollback[6];
extern const char pggql_sql_serialization[6];
extern const char pggql_sql_transaction_integrity[6];
extern const char pggql_sql_deadlock[6];
extern const char pggql_sql_rollback[9];
#endif
static const PggqlClientStatus pggql_response_40PGA = {
	"40PGA", "error: transaction rollback - commit failed"
};
static const PggqlClientStatus pggql_response_40003 = {
	"40003", "error: transaction rollback - statement completion unknown"
};
static const PggqlClientStatus pggql_response_08007 = {
	"08007", "error: connection exception - transaction resolution unknown"
};
static const PggqlClientStatus pggql_response_42000 = {
	"42000", "error: syntax error or access rule violation"
};
static const PggqlClientStatus pggql_response_40000 = {
	"40000", "error: transaction rollback"
};

// codeql[cpp/commented-out-code]
/*@ predicate host_rollback_status(char *state) =
      strcmp(state, &pggql_sql_transaction_rollback[0]) == 0 ||
      strcmp(state, &pggql_sql_serialization[0]) == 0 ||
      strcmp(state, &pggql_sql_transaction_integrity[0]) == 0 ||
      strcmp(state, &pggql_sql_deadlock[0]) == 0; // @{
    predicate server_error(PGresult *r) =
      r != \null && r->kind == PGRES_FATAL_ERROR && r->state != \null &&
      r->severity != \null && strcmp(r->severity, &pggql_sql_error[0]) == 0; // @{
    predicate uncertain(PGconn *c, PGresult *r) =
      c->connection == CONNECTION_BAD && !server_error(r) &&
      (r == \null || (r->kind != PGRES_COMMAND_OK && r->kind != PGRES_TUPLES_OK)); // @{
    predicate rolled_back(PGresult *r) =
      r != \null && r->kind == PGRES_COMMAND_OK && strcmp(r->tag, &pggql_sql_rollback[0]) == 0; // @{
*/
/* §§4.2.3.2, 4.2.4.2, 4.6.3, 4.6.4, 8.4. Call immediately after completing a single
 * dispatched request or COMMIT, outside pipeline mode, before resetting
 * the connection. Pass the final result, including errors. For COMMIT
 * the caller must own an active SQL transaction with no chained BEGIN.
 * A failed send, COPY, and local libpq errors are not server rejections. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(conn); // @{
    requires result == \null || \valid_read(result); // @{
    requires result != \null && result->state != \null ==> valid_read_string(result->state); // @{
    requires result != \null && result->severity != \null ==> valid_read_string(result->severity); // @{
    requires commit && result != \null && result->kind == PGRES_COMMAND_OK ==>
             valid_read_string(result->tag); // @{
    requires valid_read_string(&pggql_sql_error[0]); // @{
    requires valid_read_string(&pggql_sql_denied[0]); // @{
    requires valid_read_string(&pggql_sql_transaction_rollback[0]); // @{
    requires valid_read_string(&pggql_sql_serialization[0]); // @{
    requires valid_read_string(&pggql_sql_transaction_integrity[0]); // @{
    requires valid_read_string(&pggql_sql_deadlock[0]); // @{
    requires valid_read_string(&pggql_sql_rollback[0]); // @{
    assigns \nothing; // @{
    ensures (\result.code == \null) <==> (\result.description == \null); // @{
    ensures (\result.code != \null) <==> uncertain(conn, result) ||
            (commit && (server_error(result) || rolled_back(result))) ||
            (!commit && server_error(result) &&
             (strcmp(result->state, &pggql_sql_denied[0]) == 0 ||
              host_rollback_status(result->state))); // @{
    ensures uncertain(conn, result) && commit ==>
            \result.code == pggql_response_08007.code &&
            \result.description == pggql_response_08007.description; // @{
    ensures uncertain(conn, result) && !commit ==>
            \result.code == pggql_response_40003.code &&
            \result.description == pggql_response_40003.description; // @{
    ensures commit && (server_error(result) || rolled_back(result)) ==>
            \result.code == pggql_response_40PGA.code &&
            \result.description == pggql_response_40PGA.description; // @{
    ensures !commit && server_error(result) && strcmp(result->state, &pggql_sql_denied[0]) == 0 &&
            !host_rollback_status(result->state) ==>
            \result.code == pggql_response_42000.code &&
            \result.description == pggql_response_42000.description; // @{
    ensures !commit && server_error(result) && host_rollback_status(result->state) ==>
            \result.code == pggql_response_40000.code &&
            \result.description == pggql_response_40000.description; // @{
*/
static inline PggqlClientStatus
pggql_client_status(const PGconn *conn, PGresult *result, bool commit)
{
	PggqlClientStatus status = {NULL, NULL};
	ExecStatusType kind = result ? PQresultStatus(result) : PGRES_FATAL_ERROR;
	bool		lost = PQstatus(conn) == CONNECTION_BAD;
	bool		known = kind == PGRES_COMMAND_OK || kind == PGRES_TUPLES_OK;
	bool		failed = false;
	bool		denied = false;
	bool		rollback = false;

	if (kind == PGRES_FATAL_ERROR && result != NULL &&
		PQresultErrorField(result, PG_DIAG_SQLSTATE) != NULL)
	{
		const char *severity = PQresultErrorField(result, PG_DIAG_SEVERITY_NONLOCALIZED);
		const char *state = PQresultErrorField(result, PG_DIAG_SQLSTATE);

		/* A FATAL disconnect may interrupt commit processing itself. */
		known = severity != NULL && strcmp(severity, pggql_sql_error) == 0;
		failed = known;
		denied = strcmp(state, pggql_sql_denied) == 0;
		rollback = strcmp(state, pggql_sql_transaction_rollback) == 0 ||
			strcmp(state, pggql_sql_serialization) == 0 ||
			strcmp(state, pggql_sql_transaction_integrity) == 0 ||
			strcmp(state, pggql_sql_deadlock) == 0;
	}
	else if (commit && kind == PGRES_COMMAND_OK)
	{
		/* COMMIT in a failed transaction returns CommandComplete ROLLBACK. */
		failed = strcmp(PQcmdStatus(result), pggql_sql_rollback) == 0;
	}
	// codeql[cpp/commented-out-code]
	/*@ assert (kind == PGRES_FATAL_ERROR && known) <==> server_error(result); // @{
	*/
	/*@ assert known <==> kind == PGRES_COMMAND_OK || kind == PGRES_TUPLES_OK ||
	            server_error(result); // @{
	*/
	/*@ assert (commit && kind == PGRES_COMMAND_OK && failed) <==>
	            (commit && rolled_back(result)); // @{
	*/
	/*@ assert (lost && !known) <==> uncertain(conn, result); // @{
	*/
	/*@ assert (known && failed) <==> server_error(result) ||
	            (commit && rolled_back(result)); // @{
	*/
	/*@ assert server_error(result) ==>
	            (denied <==> strcmp(result->state, &pggql_sql_denied[0]) == 0); // @{
	*/
	/*@ assert server_error(result) ==>
	            (rollback <==> host_rollback_status(result->state)); // @{
	*/
	switch (pggql_client_condition(commit, known, failed, lost, denied, rollback))
	{
		case PGGQL_COMMIT_FAILED:
			status = pggql_response_40PGA;
			break;
		case PGGQL_STATEMENT_UNKNOWN:
			status = pggql_response_40003;
			break;
		case PGGQL_COMMIT_UNKNOWN:
			status = pggql_response_08007;
			break;
		case PGGQL_ACCESS_DENIED:
			status = pggql_response_42000;
			break;
		case PGGQL_TRANSACTION_ROLLBACK:
			/* §23.1 uses the generic rollback condition for these host states. */
			status = pggql_response_40000;
			break;
		case PGGQL_NO_OVERRIDE:
			break;
	}
	return status;
}

#endif
