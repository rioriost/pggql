/* SPDX-License-Identifier: MIT */
/* Exercise the public libpq adapter against a private TAP cluster. */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include "../src/pggql_client.h"

static void
check(bool ok, const char *what)
{
	if (!ok)
	{
		fprintf(stderr, "client check failed: %s\n", what);
		exit(1);
	}
}

static PGresult *
execute(PGconn *conn, const char *sql)
{
	PGresult   *res = PQexec(conn, sql);

	check(PQresultStatus(res) == PGRES_COMMAND_OK ||
		  PQresultStatus(res) == PGRES_TUPLES_OK, PQerrorMessage(conn));
	return res;
}

static void
expect(PGconn *conn, PGresult *res, bool commit, const char *code, const char *description)
{
	PggqlClientStatus status = pggql_client_status(conn, res, commit);

	if (code)
	{
		check(status.code && strcmp(status.code, code) == 0, code);
		check(strlen(status.code) == 5 && strspn(status.code, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ") == 5,
			  "invalid GQLSTATUS spelling");
		check(strchr("01234ABCDEFGH", status.code[0]) != NULL &&
			  (strchr("01234ABCDEFGH", status.code[2]) != NULL) == (strcmp(status.code, "40PGA") != 0),
			  "invalid GQLSTATUS code range");
		check(status.description && strcmp(status.description, description) == 0, description);
	}
	else
		check(!status.code && !status.description, "unexpected override");
	PQclear(res);
}

typedef struct Notices
{
	PggqlClientSession *session;
	int			warnings;
	int			truncations;
	int			eliminations;
	int			completions;
	bool		trace_events;
	bool		host_operand;
	int			event_count;
	char		events[16];
	char		code[6];
	char		detail[128];
} Notices;

static void
record_event(Notices *seen, char event)
{
	if (seen->trace_events)
	{
		check(seen->event_count < (int) sizeof(seen->events) - 1, "too many diagnostic events");
		seen->events[seen->event_count++] = event;
		seen->events[seen->event_count] = '\0';
	}
}

static void
receive_notice(void *arg, const PGresult *notice)
{
	Notices    *seen = arg;
	const char *severity = PQresultErrorField(notice, PG_DIAG_SEVERITY_NONLOCALIZED);
	const char *message = PQresultErrorField(notice, PG_DIAG_MESSAGE_PRIMARY);
	const char *code = PQresultErrorField(notice, PG_DIAG_SQLSTATE);
	const char *detail = PQresultErrorField(notice, PG_DIAG_MESSAGE_DETAIL);

	if (seen->session)
	{
		bool		pending = seen->session->pending;

		pggql_client_session_notice(seen->session, notice);
		if (pending)
		{
			PggqlClientStatus status = pggql_client_session_status(seen->session);

			check(seen->session->pending && !status.code && !status.description,
				  "pending status exposed during notice delivery");
		}
	}
	if (severity && strcmp(severity, "WARNING") == 0)
	{
		if (code && strcmp(code, "01004") == 0)
		{
			check(detail && strcmp(detail, "Status: warn: string data, right truncation") == 0,
				  "missing CAST warning detail");
			seen->truncations++;
			record_event(seen, 'T');
			return;
		}
		if (code && strcmp(code, "01G11") == 0)
		{
			if (seen->host_operand && !detail)
			{
				const char *context = PQresultErrorField(notice, PG_DIAG_CONTEXT);

				check(message && !strcmp(message, "null value eliminated in GQL set function") &&
					  (!context || !strstr(context, PGGQL_REQUEST_EXCEPTION_PREFIX)),
					  "unexpected SQL set-function warning");
				record_event(seen, 'H');
				return;
			}
			check(detail && strcmp(detail, "Status: warn: null value eliminated in set function") == 0,
				  "missing set-function warning detail");
			seen->eliminations++;
			record_event(seen, 'W');
			return;
		}
		check(code && strcmp(code, "01G03") == 0, "missing graph warning code");
		check(message && strstr(message, "warning_missing"), "wrong warning source");
		check(detail && strcmp(detail, "Status: warn: graph does not exist") == 0,
			  "missing warning detail");
		seen->warnings++;
		record_event(seen, 'G');
	}
	else if (message && strcmp(message, "GQL request completion") == 0)
	{
		size_t		length = detail ? strlen(detail) : sizeof(seen->detail);

		check(severity && strcmp(severity, "NOTICE") == 0, "wrong completion severity");
		check(code && strlen(code) == 5, "missing completion code");
		check(length < sizeof(seen->detail), "missing completion detail");
		memcpy(seen->code, code, sizeof(seen->code));
		memcpy(seen->detail, detail, length + 1);
		seen->completions++;
		record_event(seen, 'C');
	}
}

static void
expect_session_status(const PggqlClientSession *session, const char *code, const char *description)
{
	PggqlClientStatus status = pggql_client_session_status(session);

	if (code)
		check(status.code && status.description && strcmp(status.code, code) == 0 &&
			  strcmp(status.description, description) == 0, code);
	else
		check(!status.code && !status.description, "expected an empty current status");
}

static PGresult *
session_request(PGconn *conn, PggqlClientSession *session, const char *sql)
{
	PGresult   *result;

	pggql_client_session_begin(session);
	expect_session_status(session, NULL, NULL);
	result = PQexec(conn, sql);
	pggql_client_session_finish(session, conn, result, false);
	return result;
}

/* §§4.2.3.2 and 4.9.2. An application can keep each connection's
 * current GQL status after releasing the libpq results. */
static void
client_session_status(const char *conninfo)
{
	PGconn	   *first = PQconnectdb(conninfo);
	PGconn	   *second = PQconnectdb(conninfo);
	PggqlClientSession session = {0};
	PggqlClientSession peer = {0};
	Notices		seen = {.session = &session};
	Notices		other = {.session = &peer};
	PGresult   *result;
	const char *raw;

	check(PQstatus(first) == CONNECTION_OK, PQerrorMessage(first));
	check(PQstatus(second) == CONNECTION_OK, PQerrorMessage(second));
	PQclear(execute(first, "SET client_min_messages = notice"));
	PQclear(execute(second, "SET client_min_messages = notice"));
	PQsetNoticeReceiver(first, receive_notice, &seen);
	PQsetNoticeReceiver(second, receive_notice, &other);
	expect_session_status(&session, NULL, NULL);

	result = session_request(first, &session, "SELECT gql.request('CREATE GRAPH client_status_lifetime ANY')");
	check(PQresultStatus(result) == PGRES_TUPLES_OK && PQntuples(result) == 0, PQerrorMessage(first));
	PQclear(result);
	expect_session_status(&session, "00001", "note: successful completion - omitted result");
	expect_session_status(&peer, NULL, NULL);

	result = session_request(second, &peer, "SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean)");
	check(PQresultStatus(result) == PGRES_TUPLES_OK && PQntuples(result) == 1, PQerrorMessage(second));
	PQclear(result);
	expect_session_status(&peer, "00000", "note: successful completion");
	expect_session_status(&session, "00001", "note: successful completion - omitted result");

	result = session_request(first, &session,
							 "SELECT v FROM gql.request('USE client_status_lifetime MATCH (:Missing) "
							 "RETURN TRUE AS v') t(v boolean)");
	check(PQresultStatus(result) == PGRES_TUPLES_OK && PQntuples(result) == 0 && PQnfields(result) == 1,
		  PQerrorMessage(first));
	PQclear(result);
	expect_session_status(&session, "02000", "note: no data");

	result = session_request(first, &session,
							 "SELECT v FROM gql.request('RETURN COUNT(NULL) AS v') t(v bigint)");
	check(PQresultStatus(result) == PGRES_TUPLES_OK && PQntuples(result) == 1 && seen.eliminations == 1,
		  "expected the caller's set-function warning");
	PQclear(result);
	expect_session_status(&session, "01G11", "warn: null value eliminated in set function");

	result = session_request(first, &session,
							 "SELECT v FROM gql.request('RETURN CASE WHEN FALSE THEN 1e309 "
							 "ELSE 1/0 END AS v') t(v double precision)");
	raw = PQresultErrorField(result, PG_DIAG_SQLSTATE);
	check(PQresultStatus(result) == PGRES_FATAL_ERROR && PQntuples(result) == 0 &&
		  raw && strcmp(raw, "42000") == 0 && pggql_client_request_exception(result, raw) &&
		  PQresultErrorField(result, PG_DIAG_MESSAGE_PRIMARY) &&
		  strcmp(PQresultErrorField(result, PG_DIAG_MESSAGE_PRIMARY), "GQL FLOAT literal is out of range") == 0 &&
		  PQresultErrorField(result, PG_DIAG_MESSAGE_DETAIL) &&
		  strcmp(PQresultErrorField(result, PG_DIAG_MESSAGE_DETAIL),
				 "Status: error: syntax error or access rule violation") == 0 &&
		  seen.eliminations == 1 && seen.completions == 3 &&
		  PQtransactionStatus(first) == PQTRANS_IDLE, "literal validation did not precede evaluation");
	PQclear(result);
	expect_session_status(&session, "42000", "error: syntax error or access rule violation");

	result = session_request(first, &session,
							 "SELECT v FROM gql.request('RETURN CASE "
							 "WHEN EXISTS { RETURN COUNT(NULL) AS w } THEN EXISTS { RETURN 1/0 AS x } "
							 "ELSE FALSE END AS v') t(v boolean)");
	raw = PQresultErrorField(result, PG_DIAG_SQLSTATE);
	check(PQresultStatus(result) == PGRES_FATAL_ERROR && raw && strcmp(raw, "22012") == 0 &&
		  seen.eliminations == 2 && seen.completions == 3, "expected a warning followed by a GQL error");
	PQclear(result);
	expect_session_status(&session, "22012", "error: data exception - division by zero");

	result = session_request(first, &session,
							 "SELECT v/0 FROM gql.request('RETURN 1 AS v') t(v numeric)");
	raw = PQresultErrorField(result, PG_DIAG_SQLSTATE);
	check(PQresultStatus(result) == PGRES_FATAL_ERROR && raw && strcmp(raw, "22012") == 0 &&
		  seen.completions == 4, "expected a host error after the completion notice");
	PQclear(result);
	expect_session_status(&session, NULL, NULL);

	result = session_request(first, &session, "DO $$ BEGIN RAISE NOTICE 'ordinary SQL notice'; END $$");
	check(PQresultStatus(result) == PGRES_COMMAND_OK && seen.completions == 4, PQerrorMessage(first));
	PQclear(result);
	expect_session_status(&session, NULL, NULL);

	result = session_request(first, &session, "SELECT gql.request('DROP GRAPH client_status_lifetime SESSION CLOSE')");
	check(PQresultStatus(result) == PGRES_TUPLES_OK, PQerrorMessage(first));
	PQclear(result);
	expect_session_status(&session, "00001", "note: successful completion - omitted result");
	pggql_client_session_reset(&session);
	expect_session_status(&session, NULL, NULL);
	expect_session_status(&peer, "00000", "note: successful completion");

	result = session_request(first, &session, "SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean)");
	check(PQresultStatus(result) == PGRES_TUPLES_OK && PQntuples(result) == 1, PQerrorMessage(first));
	PQclear(result);
	expect_session_status(&session, "00000", "note: successful completion");
	PQclear(execute(first, "SET client_min_messages = warning"));
	result = session_request(first, &session, "SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean)");
	check(PQresultStatus(result) == PGRES_TUPLES_OK && PQntuples(result) == 1 && seen.completions == 6,
		  "expected suppression of the completion notice");
	PQclear(result);
	expect_session_status(&session, NULL, NULL);
	PQfinish(second);
	PQfinish(first);
}

/* §4.9.2 D5. A valid bound can fail during output, after earlier
 * warnings. Only the request's own row limit supplies a primary status. */
static void
request_row_limit(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	static const char marker[] = "GQL request exception 54000";
	static const char *const queries[] = {
		"MATCH (:Two) RETURN TRUE AS v",
		"MATCH (:Two) RETURN COUNT(NULL) AS v"
	};

	PQclear(execute(conn, "SELECT gql.request('SESSION SET GRAPH client_rows')"));
	for (int i = 0; i < 2; i++)
	{
		const char *params[] = {queries[i]};
		const char *state;
		const char *message;
		const char *detail;
		const char *context;
		PGresult   *res;

		res = PQexecParams(conn, "SELECT * FROM gql.flag($1) UNION ALL "
						   "SELECT * FROM gql.flag($1,'client_rows')", 1, NULL, params, NULL, NULL, 0);
		check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 0, queries[i]);
		PQclear(res);
		seen->event_count = 0;
		seen->events[0] = '\0';
		pggql_client_session_begin(session);
		expect_session_status(session, NULL, NULL);
		res = PQexecParams(conn, i == 0 ?
						   "SELECT v FROM gql.request($1,p_max_rows=>1) t(v boolean)" :
						   "SELECT v FROM gql.request($1,p_max_rows=>1) t(v bigint)",
						   1, NULL, params, NULL, NULL, 0);
		pggql_client_session_finish(session, conn, res, false);
		state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		message = PQresultErrorField(res, PG_DIAG_MESSAGE_PRIMARY);
		detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);
		context = PQresultErrorField(res, PG_DIAG_CONTEXT);
		check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
			  state && strcmp(state, "54000") == 0 && message && strcmp(message, "GQL query exceeded max_rows (1)") == 0 &&
			  detail && strcmp(detail, "Status: error: program limit exceeded") == 0 &&
			  context && strcspn(context, "\n") == sizeof(marker) - 1 && !strncmp(context, marker, sizeof(marker) - 1) &&
			  !strcmp(seen->events, i == 0 ? "" : "WW") && PQtransactionStatus(conn) == PQTRANS_IDLE, queries[i]);
		PQclear(res);
		expect_session_status(session, "54000", "error: program limit exceeded");

		seen->event_count = 0;
		seen->events[0] = '\0';
		res = session_request(conn, session,
							  "SELECT v FROM gql.request('MATCH (:Two) RETURN TRUE AS v',p_max_rows=>2) t(v boolean)");
		check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 2 &&
			  !strcmp(PQgetvalue(res, 0, 0), "t") && !strcmp(PQgetvalue(res, 1, 0), "t") &&
			  !strcmp(seen->events, "C"), "failed to recover at the exact row bound");
		PQclear(res);
		expect_session_status(session, "00000", "note: successful completion");
	}
}

static void
check_policy_recovery(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	PGresult   *res;

	seen->event_count = 0;
	seen->events[0] = '\0';
	res = session_request(conn, session, "SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  !strcmp(PQgetvalue(res, 0, 0), "t") && !strcmp(seen->events, "C") &&
		  PQtransactionStatus(conn) == PQTRANS_IDLE, "request retained a policy diagnostic");
	PQclear(res);
	expect_session_status(session, "00000", "note: successful completion");
}

/* §4.9.2 D5. The same SQL function runs directly and inside a SELECT
 * policy, with and without an earlier warning from the request. */
static void
request_policy_evaluators(PGconn *conn, PggqlClientSession *session, Notices *seen,
						  const char *warning_query)
{
	static const struct
	{
		const char *mode;
		const char *code;
		const char *message;
	} cases[] = {
		{"avg0", "22003", "nonzero GQL exact average rounded to zero"},
		{"avg19", "22003", "nonzero GQL exact average rounded to zero"},
		{"avg16383", "22003", "nonzero GQL exact average rounded to zero"},
		{"sum", "22003", "GQL INTEGER sum is out of range for bigint"},
		{"divide", "22012", "division by zero"},
		{"exact", "22012", "division by zero"},
		{"float", "22012", "division by zero"},
		{"wrong_id", "22012", "division by zero"},
		{"operand", NULL, NULL}
	};
	const int	ncases = sizeof(cases) / sizeof(cases[0]);
	const char *plain = "RETURN EXISTS { MATCH (:Probe) RETURN TRUE AS hit } AS v";
	PGresult   *res = execute(conn, "SELECT last_value FROM client_host_policy.visits");
	long long	visits = strtoll(PQgetvalue(res, 0, 0), NULL, 10);

	PQclear(res);
	for (int i = 0; i < ncases; i++)
	{
		const char *mode = cases[i].mode;
		const char *code = cases[i].code;

		res = PQexecParams(conn, "SELECT set_config('pggql_test.host_policy_error',$1,false)",
						   1, NULL, &mode, NULL, NULL, 0);
		check(PQresultStatus(res) == PGRES_TUPLES_OK, PQerrorMessage(conn));
		PQclear(res);
		for (int phase = 0; phase < 3; phase++)
		{
			const char *query = phase == 2 ? warning_query : plain;

			seen->event_count = 0;
			seen->events[0] = '\0';
			seen->host_operand = code == NULL;
			if (phase == 0)
				res = PQexec(conn, "SELECT client_host_policy.visible_probe()");
			else
			{
				pggql_client_session_begin(session);
				expect_session_status(session, NULL, NULL);
				res = PQexecParams(conn, "SELECT v FROM gql.request($1) t(v boolean)",
								   1, NULL, &query, NULL, NULL, 0);
				pggql_client_session_finish(session, conn, res, false);
			}
			seen->host_operand = false;
			check(PQtransactionStatus(conn) == PQTRANS_IDLE, mode);
			if (code)
			{
				const char *state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
				const char *message = PQresultErrorField(res, PG_DIAG_MESSAGE_PRIMARY);
				const char *detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);
				const char *context = PQresultErrorField(res, PG_DIAG_CONTEXT);

				check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
					  state && !strcmp(state, code) && message && !strcmp(message, cases[i].message) &&
					  detail && !strcmp(detail, !strcmp(code, "22012") ?
									   "Status: error: data exception - division by zero" :
									   "Status: error: data exception - numeric value out of range") &&
					  context && strstr(context, "client_host_policy.visible_probe()") &&
					  !strstr(context, PGGQL_REQUEST_EXCEPTION_PREFIX) &&
					  !strcmp(seen->events, phase == 2 ? "W" : ""), mode);
				expect(conn, res, false, NULL, NULL);
				if (phase)
					expect_session_status(session, NULL, NULL);
			}
			else
			{
				/* H is the SQL warning. Only W can determine completion. */
				check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
					  !strcmp(PQgetvalue(res, 0, 0), "t") &&
					  !strcmp(seen->events, phase == 0 ? "H" : phase == 1 ? "HC" : "WHC"), mode);
				PQclear(res);
				if (phase == 1)
					expect_session_status(session, "00000", "note: successful completion");
				else if (phase == 2)
					expect_session_status(session, "01G11", "warn: null value eliminated in set function");
			}
			if (phase)
				check_policy_recovery(conn, session, seen);
		}
	}

	/* After a caught SQL error the outer request still owns its 22012. */
	PQclear(execute(conn, "SET pggql_test.host_policy_error = 'caught_avg'"));
	seen->event_count = 0;
	seen->events[0] = '\0';
	res = session_request(conn, session,
						  "SELECT v FROM gql.request('RETURN CASE WHEN EXISTS { MATCH (:Probe) "
						  "RETURN TRUE AS hit } THEN 1/0 ELSE 1 END AS v') t(v numeric)");
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && !seen->event_count &&
		  pggql_client_request_exception(res, "22012"), "request exception lost after caught SQL AVG");
	PQclear(res);
	expect_session_status(session, "22012", "error: data exception - division by zero");
	res = execute(conn, "SELECT last_value FROM client_host_policy.visits");
	check(strtoll(PQgetvalue(res, 0, 0), NULL, 10) == visits + 3 * ncases + 1,
		  "unexpected evaluator policy visit count");
	PQclear(res);
	check_policy_recovery(conn, session, seen);
}

/* A required CASE reaches the SQL SELECT policy only after the COUNT
 * child warns. An unclassified host error has no GQL terminal status. */
static void
request_warning_host_policy(const char *conninfo)
{
	static const struct
	{
		const char *mode;
		const char *reference_call;
	} cases[] = {
		{"off", NULL}, {"on", NULL}, {"detail", NULL},
		{"rows", NULL}, {"typed_rows", NULL},
		{"bounds", NULL}, {"typed_bounds", NULL},
		{"node_graph", "gql.pack_node_reference('missing_host_graph'"},
		{"node_id", "gql.pack_node_reference('client_rows'"},
		{"edge_graph", "gql.pack_edge_reference('missing_host_graph'"},
		{"edge_id", "gql.pack_edge_reference('client_rows'"},
		{"no_usage", "gql.pack_node_reference('client_no_usage'"},
		{"no_select", "gql.pack_edge_reference('client_no_select'"},
		{"off", NULL}
	};
	const int	ncases = sizeof(cases) / sizeof(cases[0]);
	const char *query =
		"RETURN CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } "
		"THEN EXISTS { MATCH (:Probe) RETURN TRUE AS hit } ELSE FALSE END AS v";
	const char *params[] = {query};
	PGconn	   *conn = PQconnectdb(conninfo);
	PggqlClientSession session = {0};
	Notices		seen = {.session = &session, .trace_events = true};
	PGresult   *res;
	long long	visits = 0;

	check(PQstatus(conn) == CONNECTION_OK, PQerrorMessage(conn));
	PQclear(execute(conn, "SET client_min_messages = notice;"
					"SET SESSION AUTHORIZATION host_policy_reader"));
	PQsetNoticeReceiver(conn, receive_notice, &seen);
	res = execute(conn, "SELECT current_user = 'host_policy_reader' AND session_user = current_user "
				  "AND current_setting('row_security') = 'on' "
				  "AND row_security_active('client_host_policy.nodes'::regclass)");
	check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0,
		  "host policy reader must use ordinary RLS access");
	PQclear(res);
	res = PQexecParams(conn, "SELECT count(*) FROM (SELECT * FROM gql.flag($1) UNION ALL "
					   "SELECT * FROM gql.flag($1, 'client_host_policy')) AS f",
					   1, NULL, params, NULL, NULL, 0);
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "0") == 0, "host policy CASE path has an optional flag");
	PQclear(res);
	res = execute(conn, "SELECT NOT is_called FROM client_host_policy.visits");
	check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0,
		  "flag inspection executed the SELECT policy");
	PQclear(res);

	for (int phase = 0; phase < ncases; phase++)
	{
		const char *mode = cases[phase].mode;
		const char *severity;
		const char *state;
		const char *message;
		const char *detail;
		long long	reached;

		res = PQexecParams(conn, "SELECT set_config('pggql_test.host_policy_error',$1,false)",
						   1, NULL, &mode, NULL, NULL, 0);
		check(PQresultStatus(res) == PGRES_TUPLES_OK, PQerrorMessage(conn));
		PQclear(res);
		seen.event_count = 0;
		seen.events[0] = '\0';
		pggql_client_session_begin(&session);
		expect_session_status(&session, NULL, NULL);
		res = PQexecParams(conn, "SELECT v FROM gql.request($1) AS t(v boolean)",
						   1, NULL, params, NULL, NULL, 0);
		pggql_client_session_finish(&session, conn, res, false);
		severity = PQresultErrorField(res, PG_DIAG_SEVERITY_NONLOCALIZED);
		state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		message = PQresultErrorField(res, PG_DIAG_MESSAGE_PRIMARY);
		detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);
		check(seen.eliminations == phase + 1 && seen.warnings == 0 && seen.truncations == 0 &&
			  seen.completions == (phase == ncases - 1 ? 2 : 1) &&
			  PQstatus(conn) == CONNECTION_OK && PQtransactionStatus(conn) == PQTRANS_IDLE,
			  "wrong warning/completion count or autocommit outcome for SELECT policy");
		if (!strcmp(mode, "on") || !strcmp(mode, "detail"))
		{
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
				  severity && strcmp(severity, "ERROR") == 0 &&
				  state && strcmp(state, "22012") == 0 && message &&
				  strcmp(message, "host SELECT policy after COUNT warning") == 0 &&
				  (!strcmp(mode, "on") ? !detail : detail &&
				   strcmp(detail, "Status: error: data exception - division by zero") == 0) &&
				  strcmp(seen.events, "W") == 0, "host policy error was lost, classified or completed");
			expect(conn, res, false, NULL, NULL);
			check(!pggql_client_session_status(&session).code,
				  "host policy DETAIL misclassified as GQL division by zero");
			expect_session_status(&session, NULL, NULL);
		}
		else if (!strcmp(mode, "rows") || !strcmp(mode, "typed_rows"))
		{
			const char *context = PQresultErrorField(res, PG_DIAG_CONTEXT);

			check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
				  severity && !strcmp(severity, "ERROR") && state && !strcmp(state, "54000") &&
				  message && !strcmp(message, "GQL query exceeded max_rows (1)") && !detail &&
				  context && strstr(context, "client_rows.nodes") && !strstr(context, "GQL request exception") &&
				  !strcmp(seen.events, "W"), "nested SQL row limit attributed to the request");
			expect(conn, res, false, NULL, NULL);
			expect_session_status(&session, NULL, NULL);
		}
		else if (!strcmp(mode, "bounds") || !strcmp(mode, "typed_bounds"))
		{
			const char *context = PQresultErrorField(res, PG_DIAG_CONTEXT);

			check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
				  severity && !strcmp(severity, "ERROR") && state && !strcmp(state, "22001") &&
				  message && !strcmp(message, "value does not fit the declared GQL type") &&
				  detail && !strcmp(detail, "Status: error: data exception - string data, right truncation") &&
				  context && strstr(context, !strcmp(mode, "bounds") ? "gql.query(" : "gql.query_typed(") &&
				  !strstr(context, PGGQL_REQUEST_EXCEPTION_PREFIX) && !strcmp(seen.events, "W"),
				  "nested SQL assignment failure attributed to the request");
			expect(conn, res, false, NULL, NULL);
			expect_session_status(&session, NULL, NULL);
		}
		else if (cases[phase].reference_call)
		{
			const char *context = PQresultErrorField(res, PG_DIAG_CONTEXT);
			const char *hint = PQresultErrorField(res, PG_DIAG_MESSAGE_HINT);
			const char *privilege = !strcmp(mode, "no_usage") ? "USAGE privilege" :
				!strcmp(mode, "no_select") ? "SELECT privilege" : NULL;

			/* SQL reference creation has the same DETAIL as a failed GQL
			 * property read, but must never mark the surrounding request. */
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
				  severity && !strcmp(severity, "ERROR") && state && !strcmp(state, "42000") &&
				  message && !strcmp(message, privilege ? "permission denied to read a GQL graph" :
									"no GQL element is visible for this reference") &&
				  (privilege ? hint && strstr(hint, privilege) : !hint) &&
				  detail && !strcmp(detail, "Status: error: syntax error or access rule violation") &&
				  context && strstr(context, cases[phase].reference_call) &&
				  !strstr(context, PGGQL_REQUEST_EXCEPTION_PREFIX) && !strcmp(seen.events, "W"),
				  cases[phase].reference_call);
			expect(conn, res, false, NULL, NULL);
			expect_session_status(&session, NULL, NULL);
		}
		else
		{
			check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
				  !PQgetisnull(res, 0, 0) && strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
				  !state && !message && !detail && strcmp(seen.events, "WC") == 0 &&
				  strcmp(seen.code, "01G11") == 0 &&
				  strcmp(seen.detail, "Result: binding table\nStatus: warn: null value eliminated in set function") == 0,
				  "same-source policy success did not complete with its COUNT warning");
			PQclear(res);
			expect_session_status(&session, "01G11", "warn: null value eliminated in set function");
		}
		/* nextval survives the failed statement, independently proving
		 * that each GQL request reached the policy rather than preflight. */
		res = execute(conn, "SELECT last_value FROM client_host_policy.visits WHERE is_called");
		check(PQntuples(res) == 1, "missing SELECT policy visit count");
		reached = strtoll(PQgetvalue(res, 0, 0), NULL, 10);
		check(reached > visits, "nested MATCH did not reach the SELECT policy");
		visits = reached;
		PQclear(res);
	}

	/* After the policy catches 22001, a real request error with the
	 * same code must regain the request context and description. */
	PQclear(execute(conn, "SET pggql_test.host_policy_error = 'caught_bounds'"));
	seen.event_count = 0;
	seen.events[0] = '\0';
	res = session_request(conn, &session,
						  "SELECT v FROM gql.request('RETURN CASE WHEN EXISTS { MATCH (:Probe) "
						  "RETURN TRUE AS hit } THEN CAST(TRUE AS STRING(1)) ELSE ''x'' END AS v') t(v text)");
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && !seen.event_count &&
		  pggql_client_request_exception(res, "22001"), "request exception lost after caught SQL error");
	PQclear(res);
	expect_session_status(&session, "22001", "error: data exception - string data, right truncation");
	res = execute(conn, "SELECT last_value FROM client_host_policy.visits");
	check(PQntuples(res) == 1 && strtoll(PQgetvalue(res, 0, 0), NULL, 10) > visits,
		  "policy did not catch the assignment failure");
	PQclear(res);
	res = session_request(conn, &session, "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "t") == 0 && seen.eliminations == ncases &&
		  seen.warnings == 0 && seen.truncations == 0 &&
		  seen.completions == 3 && strcmp(seen.events, "C") == 0 &&
		  strcmp(seen.code, "00000") == 0 &&
		  strcmp(seen.detail, "Result: binding table\nStatus: note: successful completion") == 0 &&
		  PQtransactionStatus(conn) == PQTRANS_IDLE, "request after host policy retained an earlier status");
	PQclear(res);
	expect_session_status(&session, "00000", "note: successful completion");
	request_policy_evaluators(conn, &session, &seen, query);
	request_row_limit(conn, &session, &seen);
	PQfinish(conn);
}

/* §§4.7.3 and 4.9.3. This profile retains the first exception raised.
 * Multiple invalid operands need not all be evaluated (UA002). Failed
 * requests publish no terminal success notice and no partial rows. */
static void
request_outcomes(PGconn *conn, Notices *seen)
{
	static const struct
	{
		const char *sql;
		const char *state;
		const char *detail;
	} failures[] = {
		{"SELECT * FROM gql.request('RETURN $miss_a + $miss_b AS v') AS t(v numeric)",
			"42000", "Status: error: syntax error or access rule violation"},
		{"SELECT * FROM gql.request('RETURN 1/0 AS v, 2/0 AS w') AS t(v numeric, w numeric)",
			"22012", "Status: error: data exception - division by zero"},
		{"SELECT * FROM gql.request('RETURN CAST(''t'' AS BOOLEAN) AS v') AS t(v boolean)",
			"22018", "Status: error: data exception - invalid character value for cast"},
		{"SELECT * FROM gql.request('RETURN CAST(TRUE AS STRING(2)) AS v') AS t(v text)",
			"22001", "Status: error: data exception - string data, right truncation"}
	};
	PGresult   *res;
	int			start = seen->completions;
	Oid			carrier;

	for (size_t i = 0; i < sizeof(failures) / sizeof(failures[0]); i++)
	{
		const char *state;
		const char *detail;

		res = PQexec(conn, failures[i].sql);
		state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);
		check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && detail &&
			  strcmp(state, failures[i].state) == 0 && strcmp(detail, failures[i].detail) == 0,
			  PQerrorMessage(conn));
		check(PQtransactionStatus(conn) == PQTRANS_IDLE && PQntuples(res) == 0 &&
			  seen->completions == start, "failed outcome exposed a result or completion");
		expect(conn, res, false, NULL, NULL);
	}
	res = execute(conn, "SELECT v FROM gql.request('USE warning_saved MATCH (:Missing) "
				  "RETURN TRUE AS v') AS t(v boolean)");
	check(PQntuples(res) == 0 && PQnfields(res) == 1 && PQftype(res, 0) != 0 &&
		  seen->completions == start + 1 && strcmp(seen->code, "02000") == 0 &&
		  strcmp(seen->detail, "Result: empty binding table\nStatus: note: no data") == 0,
		  "missing typed empty result");
	carrier = PQftype(res, 0);
	PQclear(res);
	res = execute(conn, "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
	check(PQntuples(res) == 1 && PQnfields(res) == 1 && PQftype(res, 0) == carrier &&
		  strcmp(PQgetvalue(res, 0, 0), "t") == 0 && seen->completions == start + 2 &&
		  strcmp(seen->code, "00000") == 0 &&
		  strcmp(seen->detail, "Result: binding table\nStatus: note: successful completion") == 0,
		  "wrong typed populated result");
	PQclear(res);
}

/* §4.9.1. A child warning reaches the submitting client in either
 * outcome. Its own request has exactly one terminal response. */
static void
request_child_outcomes(PGconn *conn, Notices *seen)
{
	const char *queries[] = {
		"SELECT v FROM gql.request('RETURN CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } "
			"THEN EXISTS { RETURN 1/0 AS x } ELSE FALSE END AS v') AS t(v boolean)",
		"SELECT v FROM gql.request('RETURN COALESCE(' || "
			"repeat('NULLIF(EXISTS { RETURN TRUE AS t },TRUE),', 600) || "
			"'CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } "
			"THEN EXISTS { RETURN 1/0 AS x } ELSE FALSE END) AS v') AS t(v boolean)"
	};

	for (size_t i = 0; i < sizeof(queries) / sizeof(queries[0]); i++)
	{
		int			completions = seen->completions;
		int			eliminations = seen->eliminations;
		PGresult   *res = PQexec(conn, queries[i]);
		const char *code = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		const char *detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);

		check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
			  code && strcmp(code, "22012") == 0 && detail &&
			  strcmp(detail, "Status: error: data exception - division by zero") == 0, PQerrorMessage(conn));
		check(seen->eliminations == eliminations + 1 && seen->completions == completions &&
			  PQtransactionStatus(conn) == PQTRANS_IDLE, "wrong diagnostic outcome for failed child");
		PQclear(res);

		res = execute(conn, "SELECT v FROM gql.request('RETURN EXISTS { RETURN COUNT(NULL) AS w } AS v')"
					  " AS t(v boolean)");
		check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
			  seen->eliminations == eliminations + 2 && seen->completions == completions + 1 &&
			  strcmp(seen->code, "01G11") == 0 &&
			  strcmp(seen->detail, "Result: binding table\nStatus: warn: null value eliminated in set function") == 0,
			  "wrong diagnostic outcome for successful child");
		PQclear(res);
		res = execute(conn, "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
		check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
			  seen->eliminations == eliminations + 2 && seen->completions == completions + 2 &&
			  strcmp(seen->code, "00000") == 0, "child warning carried into a later request");
		PQclear(res);
	}
}

/* Check the first warning across sequential frames and the empty-result
 * priority without relying on the order of independent expressions. */
static void
request_warning_priority(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	PGresult   *res;
	int			eliminations = seen->eliminations;
	int			truncations = seen->truncations;
	int			completions = seen->completions;

	seen->trace_events = true;
	seen->event_count = 0;
	res = session_request(conn, session,
						  "SELECT n, s FROM gql.request('RETURN COUNT(NULL) AS n "
						  "NEXT RETURN n, CAST(''test'' AS STRING(2)) AS s') AS t(n bigint, s text)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "0") == 0 && strcmp(PQgetvalue(res, 0, 1), "te") == 0 &&
		  seen->eliminations == eliminations + 1 && seen->truncations == truncations + 1 &&
		  seen->completions == completions + 1, "warning sequence lost a result or condition");
	PQclear(res);
	expect_session_status(session, "01G11", "warn: null value eliminated in set function");

	res = session_request(conn, session,
						  "SELECT n FROM gql.request('RETURN CAST(''test'' AS STRING(2)) AS s "
						  "NEXT RETURN COUNT(NULL) AS n') AS t(n bigint)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "0") == 0 &&
		  seen->eliminations == eliminations + 2 && seen->truncations == truncations + 2 &&
		  seen->completions == completions + 2, "reverse warning sequence lost a condition");
	PQclear(res);
	expect_session_status(session, "01004", "warn: string data, right truncation");

	res = session_request(conn, session,
						  "SELECT s FROM gql.request('ORDER BY EXISTS { RETURN COUNT(NULL) AS n } "
						  "RETURN CAST(''test'' AS STRING(2)) AS s') AS t(s text)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "te") == 0 &&
		  seen->eliminations == eliminations + 3 && seen->truncations == truncations + 3 &&
		  seen->completions == completions + 3, "child warning did not survive its frame");
	PQclear(res);
	expect_session_status(session, "01G11", "warn: null value eliminated in set function");

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('ORDER BY CAST(''test'' AS STRING(2)) "
						  "RETURN EXISTS { RETURN COUNT(NULL) AS n } AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
		  seen->eliminations == eliminations + 4 && seen->truncations == truncations + 4 &&
		  seen->completions == completions + 4, "child warning replaced an inherited warning");
	check(strcmp(seen->events, "WTCTWCWTCTWC") == 0, "wrong set-function/truncation notice order");
	seen->trace_events = false;
	PQclear(res);
	expect_session_status(session, "01004", "warn: string data, right truncation");

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('ORDER BY COUNT(NULL) "
						  "RETURN TRUE AS v LIMIT 0') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 0 &&
		  seen->eliminations == eliminations + 5 && seen->truncations == truncations + 4 &&
		  seen->completions == completions + 5, "empty result lost its prior warning");
	PQclear(res);
	expect_session_status(session, "02000", "note: no data");

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('ORDER BY COUNT(NULL) "
						  "RETURN EXISTS { RETURN 1/0 AS n } AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
		  PQresultErrorField(res, PG_DIAG_SQLSTATE) &&
		  strcmp(PQresultErrorField(res, PG_DIAG_SQLSTATE), "22012") == 0 &&
		  seen->eliminations == eliminations + 6 && seen->completions == completions + 5,
		  "child exception did not override the prior warning");
	PQclear(res);
	expect_session_status(session, "22012", "error: data exception - division by zero");

	res = session_request(conn, session, "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  seen->completions == completions + 6, "request after warning sequence failed");
	PQclear(res);
	expect_session_status(session, "00000", "note: successful completion");
}

/* Distinct mandatory occurrences in the CASE condition and selected
 * result are sequenced by the CASE rule, not by SQL column ordering. */
static void
request_case_warning_occurrences(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	const char *query =
		"RETURN CASE WHEN EXISTS { RETURN COUNT(NULL) AS a } "
		"THEN EXISTS { RETURN COUNT(NULL) AS b } ELSE FALSE END AS v";
	const char *sql =
		"SELECT v FROM gql.request('RETURN CASE WHEN EXISTS { RETURN COUNT(NULL) AS a } "
		"THEN EXISTS { RETURN COUNT(NULL) AS b } ELSE FALSE END AS v') AS t(v boolean)";
	PGresult   *res;
	const char *params[] = {query};
	const char *state;
	const char *detail;
	int			eliminations;
	int			completions;
	int			truncations;

	PQclear(execute(conn, "SELECT gql.request('CREATE GRAPH warning_case ANY')"));
	res = PQexecParams(conn, "SELECT count(*) FROM (SELECT * FROM gql.flag($1) UNION ALL "
					   "SELECT * FROM gql.flag($1, 'warning_case')) AS f",
					   1, NULL, params, NULL, NULL, 0);
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "0") == 0, "CASE warning path has an optional flag");
	PQclear(res);
	eliminations = seen->eliminations;
	completions = seen->completions;
	truncations = seen->truncations;
	seen->trace_events = true;
	seen->event_count = 0;
	seen->events[0] = '\0';
	res = session_request(conn, session, sql);
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
		  PQresultErrorField(res, PG_DIAG_SQLSTATE) == NULL &&
		  PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL) == NULL &&
		  seen->eliminations == eliminations + 2 && seen->truncations == truncations &&
		  seen->completions == completions + 1 && strcmp(seen->events, "WWC") == 0 &&
		  strcmp(seen->code, "01G11") == 0 &&
		  strcmp(seen->detail, "Result: binding table\nStatus: warn: null value eliminated in set function") == 0,
		  "CASE condition and selected result did not deliver two warnings before completion");
	PQclear(res);
	expect_session_status(session, "01G11", "warn: null value eliminated in set function");

	seen->event_count = 0;
	seen->events[0] = '\0';
	res = session_request(conn, session,
						  "SELECT v FROM gql.request('RETURN CASE WHEN EXISTS { RETURN COUNT(NULL) AS a } "
						  "THEN TRUE ELSE EXISTS { RETURN COUNT(NULL) AS b } END AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
		  seen->eliminations == eliminations + 3 && seen->completions == completions + 2 &&
		  strcmp(seen->events, "WC") == 0, "unselected CASE result emitted a warning");
	PQclear(res);
	expect_session_status(session, "01G11", "warn: null value eliminated in set function");

	seen->event_count = 0;
	seen->events[0] = '\0';
	res = session_request(conn, session,
						  "SELECT v FROM gql.request('RETURN CASE WHEN EXISTS { RETURN COUNT(NULL) AS a } "
						  "THEN CASE WHEN EXISTS { RETURN COUNT(NULL) AS b } THEN EXISTS { RETURN 1/0 AS c } "
						  "ELSE FALSE END ELSE FALSE END AS v') AS t(v boolean)");
	state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
		  state && strcmp(state, "22012") == 0 && detail &&
		  strcmp(detail, "Status: error: data exception - division by zero") == 0 &&
		  seen->eliminations == eliminations + 5 && seen->completions == completions + 2 &&
		  strcmp(seen->events, "WW") == 0 && PQtransactionStatus(conn) == PQTRANS_IDLE,
		  "CASE exception did not override both delivered warnings");
	PQclear(res);
	expect_session_status(session, "22012", "error: data exception - division by zero");

	seen->event_count = 0;
	seen->events[0] = '\0';
	res = session_request(conn, session, "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
		  seen->eliminations == eliminations + 5 && seen->completions == completions + 3 &&
		  strcmp(seen->events, "C") == 0 && strcmp(seen->code, "00000") == 0 &&
		  strcmp(seen->detail, "Result: binding table\nStatus: note: successful completion") == 0,
		  "following request inherited a prior CASE status");
	PQclear(res);
	expect_session_status(session, "00000", "note: successful completion");
	seen->trace_events = false;
	PQclear(execute(conn, "SELECT gql.request('DROP GRAPH warning_case')"));
}

/* §14.11 GR 3 b), GR 4 and §20.9 GR 5 b). pggql reports a
 * warning for each eliminated NULL, before RETURN DISTINCT.
 * Reading an alias again must not evaluate its aggregate again. */
static void
request_unit_pairs(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	char		sql[768];
	PGresult   *res;

	for (int distinct = 0; distinct < 2; distinct++)
		for (int twice = 0; twice < 2; twice++)
		{
			int			start = seen->eliminations;
			int			done = seen->completions;

			snprintf(sql, sizeof(sql),
					 "SELECT z,a FROM gql.request('USE client_unit_averages MATCH (:L) "
					 "RETURN %sMIN(DISTINCT NULLIF(1,1)) AS z,%s AS a "
					 "ORDER BY a,z DESC,z ASC') t(z numeric,a numeric)",
					 distinct ? "DISTINCT " : "", twice ? "MIN(DISTINCT NULLIF(1,1))" : "NULLIF(1,1)");
			res = session_request(conn, session, sql);
			check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == (distinct ? 1 : 4) &&
				  seen->eliminations == start + (twice ? 8 : 4) && seen->completions == done + 1,
				  "unit projection warnings did not follow written aggregate occurrences");
			for (int i = 0; i < PQntuples(res); i++)
				check(PQgetisnull(res, i, 0) && PQgetisnull(res, i, 1), "expected two NULL columns");
			PQclear(res);
			expect_session_status(session, "01G11", "warn: null value eliminated in set function");
		}

	/* Compare independent and shared probes. The second child fails
	 * only if reached. Check recovery on the same connection. */
	for (int shared = 0; shared < 2; shared++)
		for (int reach = 1; reach >= 0; reach--)
		{
			int			start = seen->eliminations;
			int			done = seen->completions;

			snprintf(sql, sizeof(sql),
					 "SELECT v FROM gql.request('USE client_unit_averages RETURN CASE '||repeat("
					 "'WHEN EXISTS { RETURN DISTINCT COUNT(NULL) AS z,MIN(NULLIF(1/1,1)) AS a "
					 "ORDER BY a,z DESC,z ASC }%s THEN FALSE "
					 "WHEN EXISTS { RETURN DISTINCT COUNT(NULL) AS y,MIN(NULLIF(1/0,1)) AS b "
					 "ORDER BY b,y DESC,y ASC } THEN TRUE ',%d)||'ELSE FALSE END AS v') t(v boolean)",
					 reach ? " AND FALSE" : "", shared ? 90 : 1);
			res = session_request(conn, session, sql);
			if (reach)
			{
				const char *state = PQresultErrorField(res, PG_DIAG_SQLSTATE);

				check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && !strcmp(state, "22012") &&
					  seen->eliminations == start + 3 && seen->completions == done &&
					  PQtransactionStatus(conn) == PQTRANS_IDLE, "unit pair exception after NULL warnings");
				expect_session_status(session, "22012", "error: data exception - division by zero");
			}
			else
			{
				check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
					  !strcmp(PQgetvalue(res, 0, 0), "f") && seen->eliminations == start + 2 &&
					  seen->completions == done + 1, "unselected unit pair ran or inherited a failure");
				expect_session_status(session, "01G11", "warn: null value eliminated in set function");
			}
			PQclear(res);
		}
}

/* §§20.9 GR 5 b) and 20.21 GR 1. Trace the notices separately
 * from the current session status. A NULL right term can skip an
 * additive prefix. The primaries of a product are still reached.
 * US008 and UA002 leave the evaluation and reporting order to us. */
static void
request_reduction_order(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	static const struct
	{
		const char *expression;
		const char *events;
	} cases[] = {
		{"COUNT(NULL)+SUM(NULLIF(1,1))", "WC"},
		{"SUM(ALL NULLIF(1,1))+COUNT(NULL)", "WWC"},
		{"COUNT(1/0)-AVG(DISTINCT NULLIF(1,1))", "WC"},
		{"AVG(NULLIF(1,1))+COUNT(1/0)", ""},
		{"COUNT(1/0)*MIN(NULLIF(1,1))", ""},
		{"MIN(NULLIF(1,1))*COUNT(1/0)", "W"},
		{"MAX(NULLIF(1,1))*COUNT(NULL)", "WWC"},
		{"COUNT(NULL)*MAX(NULLIF(1,1))", "WWC"}
	};

	seen->trace_events = true;
	for (int length = 0; length <= 520; length += 520)
	{
		for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
		{
			const char *events = cases[i].events;
			bool		completed = strchr(events, 'C') != NULL;
			int			completions = seen->completions;
			int			eliminations = seen->eliminations;
			PGresult   *res;
			char		sql[384];

			seen->event_count = 0;
			seen->events[0] = '\0';
			snprintf(sql, sizeof(sql),
					 "SELECT v FROM gql.request('RETURN %s'||repeat('+1',%d)||' AS v') t(v numeric)",
					 cases[i].expression, length);
			res = session_request(conn, session, sql);
			check(strcmp(seen->events, events) == 0 &&
				  seen->eliminations == eliminations + (int) strspn(events, "W") &&
				  seen->completions == completions + completed, sql);
			if (completed)
			{
				check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
					  PQgetisnull(res, 0, 0) && strcmp(seen->code, "01G11") == 0 &&
					  strcmp(seen->detail, "Result: binding table\nStatus: warn: null value eliminated in set function") == 0,
					  sql);
			}
			else
			{
				const char *state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
				const char *detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);

				check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && strcmp(state, "22012") == 0 &&
					  detail && strcmp(detail, "Status: error: data exception - division by zero") == 0,
					  sql);
			}
			PQclear(res);
			check(PQtransactionStatus(conn) == PQTRANS_IDLE, sql);
			if (completed)
				expect_session_status(session, "01G11", "warn: null value eliminated in set function");
			else
				expect_session_status(session, "22012", "error: data exception - division by zero");
		}
	}
	seen->trace_events = false;
}

/* A compiled COUNT must still report every reached NULL. Exercise
 * a homogeneous numeric CASE and an optional closed numeric/Boolean
 * union, on either side of the result expression budget. */
static void
request_count_cases(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	static const struct
	{
		const char *prefix;
		const char *suffix;
		const char *events;
		int			rows;
		const char *value;
	} sites[] = {
		{"RETURN ", " AS v", "WC", 1, "0"},
		{"MATCH (:L) RETURN DISTINCT ", " AS v ORDER BY v", "WWWWC", 1, "0"},
		{"MATCH (:L) RETURN ", " AS v GROUP BY ()", "WWWWC", 1, "0"},
		{"MATCH (:Missing) RETURN ", " AS v", "C", 0, NULL},
		{"MATCH (:Missing) RETURN ", " AS v GROUP BY ()", "C", 1, "0"},
		{"ORDER BY ", " MATCH (:L) RETURN COUNT(*) AS v", "WC", 4, "1"}
	};
	static const char *const quantifiers[] = {"", "ALL ", "DISTINCT "};

	seen->trace_events = true;
	for (size_t i = 0; i < sizeof(sites) / sizeof(sites[0]); i++)
	{
		bool		warned = sites[i].events[0] == 'W';
		const char *code = !sites[i].rows ? "02000" : warned ? "01G11" : "00000";
		const char *description = !sites[i].rows ? "note: no data" :
			warned ? "warn: null value eliminated in set function" : "note: successful completion";

		for (size_t j = 0; j < sizeof(quantifiers) / sizeof(quantifiers[0]); j++)
		{
			for (int variant = 0; variant < 4; variant++)
			{
				char		sql[512];
				PGresult   *res;

				snprintf(sql, sizeof(sql),
						 "SELECT v FROM gql.request('USE client_unit_averages %sCOUNT(%sCASE '||"
						 "repeat('WHEN FALSE THEN 1 WHEN FALSE THEN %s ',85)||"
						 "'%sELSE NULL END)%s') t(v bigint)",
						 sites[i].prefix, quantifiers[j], variant & 1 ? "TRUE" : "1e0",
						 variant & 2 ? "WHEN FALSE THEN 1 " : "", sites[i].suffix);
				seen->event_count = 0;
				seen->events[0] = '\0';
				res = session_request(conn, session, sql);
				check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == sites[i].rows &&
					  !strcmp(seen->events, sites[i].events) && !strcmp(seen->code, code), sql);
				for (int row = 0; row < PQntuples(res); row++)
					check(!strcmp(PQgetvalue(res, row, 0), sites[i].value), sql);
				PQclear(res);
				expect_session_status(session, code, description);
			}
		}
	}
	seen->trace_events = false;
}

/* A negative row count denotes division by zero. Verify that a
 * following request starts with a fresh outcome after each error. */
static void
check_boolean_request(PGconn *conn, PggqlClientSession *session, Notices *seen,
					  const char *sql, int rows, const char *events)
{
	PGresult   *res;

	seen->event_count = 0;
	seen->events[0] = '\0';
	res = session_request(conn, session, sql);
	check(!strcmp(seen->events, events) && PQtransactionStatus(conn) == PQTRANS_IDLE, sql);
	if (rows < 0)
	{
		const char *state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		const char *detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);

		check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && !strcmp(state, "22012") &&
			  detail && !strcmp(detail, "Status: error: data exception - division by zero"), sql);
		PQclear(res);
		expect_session_status(session, "22012", "error: data exception - division by zero");
		seen->event_count = 0;
		seen->events[0] = '\0';
		res = session_request(conn, session,
							  "SELECT v FROM gql.request('RETURN COUNT(*) AS v') t(v bigint)");
		check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
			  !strcmp(PQgetvalue(res, 0, 0), "1") && !strcmp(seen->events, "C"), sql);
		expect_session_status(session, "00000", "note: successful completion");
	}
	else
	{
		check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == rows, sql);
		for (int row = 0; row < PQntuples(res); row++)
			check(!strcmp(PQgetvalue(res, row, 0), "t"), sql);
		if (rows && events[0] == 'W')
			expect_session_status(session, "01G11", "warn: null value eliminated in set function");
		else if (rows)
			expect_session_status(session, "00000", "note: successful completion");
		else
			expect_session_status(session, "02000", "note: no data");
	}
	PQclear(res);
}

/* §16.4 GR 7 and GR 9. Distinguish the written order of the two
 * element conditions from the enclosing graph condition. Use a
 * single path so the order of the candidate rows is immaterial. */
static void
request_element_conditions(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	static const struct
	{
		const char *node;
		const char *edge;
		const char *graph;
		int			rows;
		const char *events;
	} cases[] = {
		{"COUNT(NULL)", "COUNT(1/0)", "COUNT(NULL)", -1, "W"},
		{"COUNT(1/0)", "COUNT(NULL)", "COUNT(NULL)", -1, ""},
		{"COUNT(NULL)", "COUNT(NULL)", "COUNT(1/0)", -1, "WW"},
		{"COUNT(NULL)", "COUNT(NULL)", "COUNT(NULL)", 1, "WWWC"},
		{"COUNT(1)", "COUNT(1)", "COUNT(1)", 1, "C"}
	};

	PQclear(execute(conn, "SELECT gql.request('SESSION SET GRAPH client_unit_averages')"));
	PQclear(execute(conn, "SELECT gql.request('INSERT (:Src {b:TRUE})-[:Link {b:TRUE}]->(:Dst),(:Pair),(:Pair)')"));
	seen->trace_events = true;
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
	{
		char		sql[384];

		snprintf(sql, sizeof(sql),
				 "SELECT v FROM gql.request('MATCH (:Src {b:EXISTS { RETURN %s AS w }})"
				 "-[:Link {b:EXISTS { RETURN %s AS w }}]->(:Dst) "
				 "WHERE EXISTS { RETURN %s AS w } RETURN TRUE AS v') t(v boolean)",
				 cases[i].node, cases[i].edge, cases[i].graph);
		check_boolean_request(conn, session, seen, sql, cases[i].rows, cases[i].events);
	}
	/* Within one MATCH only the two identical pairs reach the conditions.
	 * In two MATCH clauses the second filters four candidates before join. */
	check_boolean_request(conn, session, seen,
						  "SELECT v FROM gql.request('MATCH (n:Pair),(n:Pair WHERE "
						  "EXISTS { RETURN COUNT(NULL) AS w }) WHERE EXISTS { RETURN COUNT(NULL) AS w } "
						  "RETURN TRUE AS v') t(v boolean)", 2, "WWWWC");
	check_boolean_request(conn, session, seen,
						  "SELECT v FROM gql.request('MATCH (n:Pair) MATCH (n:Pair WHERE "
						  "EXISTS { RETURN COUNT(NULL) AS w }) WHERE EXISTS { RETURN COUNT(NULL) AS w } "
						  "RETURN TRUE AS v') t(v boolean)", 2, "WWWWWWWWC");
	seen->trace_events = false;
	PQclear(execute(conn, "SELECT gql.request('SESSION RESET GRAPH')"));
}

/* §§4.8.2 and 16.17 GR 1. Put the last key on either side of a
 * 32-stage initial page batch. Nested pages use separate plans past 64.
 * On four rows the first sort visits all four before the last sort
 * fails. An EXISTS instead fails during the first caller's own pages. */
static void
request_page_frames(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	static const int stages[] = {32, 33, 64, 65};
	static const struct
	{
		const char *input;
		bool		child;
		const char *last_key;
		int			rows;			/* -1 for division by zero */
		const char *events;
	} cases[] = {
		{"", false, "COUNT(NULL)", 1, "WWC"},
		{"", false, "1/0", -1, "W"},
		{"", true, "COUNT(NULL)", 1, "WWC"},
		{"", true, "1/0", -1, "W"},
		{"MATCH (:L) ", false, "COUNT(NULL)", 4, "WWWWWWWWC"},
		{"MATCH (:L) ", false, "1/0", -1, "WWWW"},
		{"MATCH (:L) ", true, "COUNT(NULL)", 4, "WWWWWWWWC"},
		{"MATCH (:L) ", true, "1/0", -1, "W"},
		{"MATCH (:Missing) ", true, "1/0", 0, "C"}
	};

	PQclear(execute(conn, "SELECT gql.request('SESSION SET GRAPH client_unit_averages')"));
	seen->trace_events = true;
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
		for (size_t j = 0; j < sizeof(stages) / sizeof(stages[0]); j++)
		{
			char		sql[384];

			snprintf(sql, sizeof(sql),
					 "SELECT v FROM gql.request('%s%sORDER BY COUNT(NULL) '||"
					 "repeat('ORDER BY 1+1 ',%d)||'ORDER BY %s RETURN TRUE AS v%s') t(v boolean)",
					 cases[i].input, cases[i].child ? "RETURN EXISTS { " : "", stages[j] - 2,
					 cases[i].last_key, cases[i].child ? " } AS v" : "");
			check_boolean_request(conn, session, seen, sql, cases[i].rows, cases[i].events);
		}
	seen->trace_events = false;
	PQclear(execute(conn, "SELECT gql.request('SESSION RESET GRAPH')"));
}

/* §20.9 GR 5 b). A compiled CASE and its short form evaluate the
 * aggregate separately for each binding before RETURN DISTINCT. */
static void
request_unit_elimination(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	static const char *const functions[] = {"SUM", "MIN", "MAX", "AVG", "COUNT"};
	static const struct
	{
		const char *input;
		const char *prefix;
		const char *operand;
		const char *events;
		int			rows;
		bool		eliminated;
	} cases[] = {
		{"MATCH (:L)", "", "DISTINCT NULLIF(1,1)", "WWWWC", 1, true},
		{"MATCH (:L)", "", "ALL NULLIF(1e0,1e0)", "WWWWC", 1, true},
		{"MATCH (:L)", "", "NULLIF(1,2)", "C", 1, false},
		{"MATCH (:L)", "WHEN TRUE THEN FALSE ", "NULLIF(1,1)", "C", 1, false},
		{"MATCH (:Absent)", "", "NULLIF(1,1)", "C", 0, false},
		{"OPTIONAL MATCH (:Absent)", "", "NULLIF(1,1)", "WC", 1, true},
		{"MATCH (:L) ORDER BY COUNT(NULL)", "", "NULLIF(1,1)", "WWWWWWWWC", 1, true},
		{"MATCH (:L) ORDER BY COUNT(NULL)", "", "DISTINCT NULLIF(1,2)", "WWWWC", 1, false}
	};

	PQclear(execute(conn, "SELECT gql.request('SESSION SET GRAPH client_unit_averages')"));
	seen->trace_events = true;
	for (size_t f = 0; f < sizeof(functions) / sizeof(functions[0]); f++)
		for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
			for (int arms = 0; arms <= 260; arms += 260)
			{
				PGresult   *res;
				char		expr[384];
				char		sql[640];
				int			warnings = (int) strspn(cases[i].events, "W");
				int			start = seen->eliminations;
				int			done = seen->completions;
				bool		empty = cases[i].rows == 0;
				bool		isnull = cases[i].eliminated && strcmp(functions[f], "COUNT") != 0;
				int			len;

				len = snprintf(expr, sizeof(expr),
							   "'%s RETURN DISTINCT CASE %s'"
							   "||repeat('WHEN FALSE THEN FALSE WHEN FALSE THEN TRUE ',%d)"
							   "||'WHEN %s(%s) IS NULL THEN TRUE ELSE FALSE END AS v ORDER BY v'",
							   cases[i].input, cases[i].prefix, arms, functions[f], cases[i].operand);
				check(len > 0 && (size_t) len < sizeof(expr), "unit elimination query too long");
				seen->event_count = 0;
				seen->events[0] = '\0';
				snprintf(sql, sizeof(sql),
						 "WITH q(s) AS (SELECT %s) SELECT feature_id FROM q,gql.flag(s) "
						 "UNION ALL SELECT feature_id FROM q,gql.flag(s,'client_unit_averages')", expr);
				res = execute(conn, sql);
				check(PQntuples(res) == 0 && seen->event_count == 0, sql);
				PQclear(res);
				snprintf(sql, sizeof(sql), "SELECT v FROM gql.request(%s) t(v boolean)", expr);
				res = session_request(conn, session, sql);
				check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == cases[i].rows &&
					  (empty || !strcmp(PQgetvalue(res, 0, 0), isnull ? "t" : "f")) &&
					  !strcmp(seen->events, cases[i].events) && seen->eliminations == start + warnings &&
					  seen->completions == done + 1, sql);
				PQclear(res);
				if (empty)
					expect_session_status(session, "02000", "note: no data");
				else if (warnings)
					expect_session_status(session, "01G11", "warn: null value eliminated in set function");
				else
					expect_session_status(session, "00000", "note: successful completion");
			}
	seen->trace_events = false;
	PQclear(execute(conn, "SELECT gql.request('SESSION RESET GRAPH')"));
}

/* §§14.11 GR3b and 20.9 GR5b. Constant AVG operands still belong to
 * each binding occurrence, before RETURN DISTINCT removes duplicates. */
static void
request_unit_averages(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	const char *expressions[] = {
		"AVG(NULLIF(1,1))",
		"AVG(NULLIF(1,1))+1",
		"1+AVG(NULLIF(1,1))",
		"AVG(ALL NULLIF(1,1))*1",
		"AVG(DISTINCT NULLIF(1,1))+1"
	};
	PGresult   *res;
	char		sql[512];
	int			eliminations;
	int			completions;

	PQclear(execute(conn, "SELECT gql.request('CREATE GRAPH client_unit_averages ANY')"));
	PQclear(execute(conn, "SELECT gql.request('USE client_unit_averages INSERT (:L),(:L),(:L),(:L)')"));
	for (size_t i = 0; i < sizeof(expressions) / sizeof(expressions[0]); i++)
	{
		eliminations = seen->eliminations;
		completions = seen->completions;
		snprintf(sql, sizeof(sql),
				 "SELECT v FROM gql.request('USE client_unit_averages MATCH (:L) "
				 "RETURN %s AS v') AS t(v numeric)", expressions[i]);
		res = session_request(conn, session, sql);
		check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 4 &&
			  seen->eliminations == eliminations + 4 && seen->completions == completions + 1,
			  "unit AVG was not evaluated once per binding occurrence");
		for (int row = 0; row < PQntuples(res); row++)
			check(PQgetisnull(res, row, 0), "unit AVG of NULL returned a material value");
		PQclear(res);
		expect_session_status(session, "01G11", "warn: null value eliminated in set function");
	}

	eliminations = seen->eliminations;
	res = session_request(conn, session,
						  "SELECT v FROM gql.request('USE client_unit_averages MATCH (:Missing) "
						  "RETURN AVG(NULLIF(1,1))+1 AS v') AS t(v numeric)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 0 &&
		  seen->eliminations == eliminations, "unit AVG ran on an empty input");
	PQclear(res);
	expect_session_status(session, "02000", "note: no data");

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('USE client_unit_averages MATCH (:L) "
						  "RETURN CASE WHEN TRUE THEN TRUE WHEN AVG(NULLIF(1,1))+1=1 "
						  "THEN FALSE ELSE FALSE END AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 4 &&
		  seen->eliminations == eliminations, "unit AVG ran in an unselected CASE condition");
	for (int row = 0; row < PQntuples(res); row++)
		check(strcmp(PQgetvalue(res, row, 0), "t") == 0, "wrong selected CASE result");
	PQclear(res);
	expect_session_status(session, "00000", "note: successful completion");

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('USE client_unit_averages MATCH (:L) "
						  "RETURN DISTINCT AVG(NULLIF(1,1))+1 AS v ORDER BY v') AS t(v numeric)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 && PQgetisnull(res, 0, 0) &&
		  seen->eliminations == eliminations + 4, "DISTINCT discarded unit AVG evaluations");
	PQclear(res);
	expect_session_status(session, "01G11", "warn: null value eliminated in set function");

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('USE client_unit_averages RETURN EXISTS { "
						  "MATCH (:L) RETURN AVG(NULLIF(1,1))+1 AS x } AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(PQgetvalue(res, 0, 0), "t") == 0 && seen->eliminations == eliminations + 8,
		  "child RETURN shared unit AVG evaluations");
	PQclear(res);
	expect_session_status(session, "01G11", "warn: null value eliminated in set function");
	request_unit_elimination(conn, session, seen);
	request_unit_pairs(conn, session, seen);
	request_count_cases(conn, session, seen);
	request_page_frames(conn, session, seen);
	request_element_conditions(conn, session, seen);
	PQclear(execute(conn, "SELECT gql.request('DROP GRAPH client_unit_averages')"));
}

static void
check_request_exception(const PGresult *res, const char *code, const char *description, const char *query)
{
	const char *severity = PQresultErrorField(res, PG_DIAG_SEVERITY_NONLOCALIZED);
	const char *state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	const char *detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);
	const char *context = PQresultErrorField(res, PG_DIAG_CONTEXT);
	char		marker[64];

	snprintf(marker, sizeof(marker), "GQL request exception %s", code);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
		  severity && strcmp(severity, "ERROR") == 0 && state && strcmp(state, code) == 0 &&
		  detail && strncmp(detail, "Status: ", 8) == 0 && strcmp(detail + 8, description) == 0 &&
		  context && strcspn(context, "\n") == strlen(marker) && strncmp(context, marker, strlen(marker)) == 0,
		  query);
}

/* §4.9.2 D5. Keep each selected condition across both PQclear and host
 * savepoint recovery. The next request must start without that condition. */
typedef struct
{
	const char *sql;
	const char *code;
	const char *description;
	const char *events;			/* W elimination, T truncation, C completion */
	const char *value;			/* NULL for no rows, including failures */
} CurrentCondition;

static void
check_current_condition(PGconn *conn, Notices *seen, const CurrentCondition *sample)
{
	PggqlClientSession *session = seen->session;
	bool		failure = strchr(sample->events, 'C') == NULL;
	PGresult   *res;

	PQclear(execute(conn, "SAVEPOINT diagnostic_sample"));
	seen->event_count = 0;
	seen->events[0] = '\0';
	res = session_request(conn, session, sample->sql);
	check(strcmp(seen->events, sample->events) == 0, sample->sql);
	check(PQntuples(res) == (sample->value ? 1 : 0), sample->sql);
	if (failure)
	{
		check_request_exception(res, sample->code, sample->description, sample->sql);
		check(PQtransactionStatus(conn) == PQTRANS_INERROR, sample->sql);
	}
	else
	{
		const char *kind = strcmp(sample->code, "00001") == 0 ? "omitted" :
			strcmp(sample->code, "02000") == 0 ? "empty binding table" : "binding table";
		char		detail[160];

		snprintf(detail, sizeof(detail), "Result: %s\nStatus: %s", kind, sample->description);
		check(PQresultStatus(res) == PGRES_TUPLES_OK && strcmp(seen->code, sample->code) == 0 &&
			  strcmp(seen->detail, detail) == 0, sample->sql);
		if (sample->value)
			check(PQnfields(res) == 1 && !PQgetisnull(res, 0, 0) &&
				  strcmp(PQgetvalue(res, 0, 0), sample->value) == 0, sample->sql);
	}
	PQclear(res);
	expect_session_status(session, sample->code, sample->description);
	if (failure)
		PQclear(execute(conn, "ROLLBACK TO diagnostic_sample"));
	PQclear(execute(conn, "RELEASE diagnostic_sample"));
	check(PQtransactionStatus(conn) == PQTRANS_INTRANS, sample->sql);
	expect_session_status(session, sample->code, sample->description);
	if (failure)
	{
		/* §4.6.2 D5. Savepoint recovery lets the host inspect the
		 * condition. Start the next request in a fresh transaction. */
		PQclear(execute(conn, "ROLLBACK AND CHAIN"));
		check(PQtransactionStatus(conn) == PQTRANS_INTRANS, sample->sql);
		expect_session_status(session, sample->code, sample->description);
	}
}

/* Exercise all thirteen required server conditions on one connection.
 * Truncation is an additional control for ordering distinct warnings. */
static void
request_condition_history(PGconn *conn, Notices *seen)
{
	static const CurrentCondition clean = {
		"SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean)",
		"00000", "note: successful completion", "C", "t"};
	static const CurrentCondition readonly = {
		"SELECT gql.request('CREATE GRAPH history_readonly ANY')",
		"25G03", "error: invalid transaction state - read-only GQL-transaction", "", NULL};
	static const CurrentCondition create = {
		"SELECT gql.request('CREATE GRAPH client_history ANY')",
		"00001", "note: successful completion - omitted result", "C", NULL};
	static const CurrentCondition deleted = {
		"SELECT v FROM gql.request('MATCH (:Probe) RETURN TRUE AS v') t(v boolean)",
		"22G11", "error: data exception - reference value, referent deleted", "", NULL};
	static const CurrentCondition cases[] = {
		{"SELECT v FROM gql.request('ORDER BY COUNT(NULL) RETURN TRUE AS v LIMIT 0') t(v boolean)",
			"02000", "note: no data", "WC", NULL},
		{"SELECT n FROM gql.request('RETURN COUNT(NULL) AS n NEXT "
			"RETURN n, CAST(''test'' AS STRING(2)) AS s') t(n bigint, s text)",
			"01G11", "warn: null value eliminated in set function", "WTC", "0"},
		{"SELECT n FROM gql.request('RETURN CAST(''test'' AS STRING(2)) AS s NEXT "
			"RETURN COUNT(NULL) AS n') t(n bigint)",
			"01004", "warn: string data, right truncation", "TWC", "0"},
		{"SELECT v FROM gql.request('RETURN CHAR_LENGTH($s || ''x'') = 131072 AS v',"
			"ARRAY[ROW('s',gql.pack_property_scalar(convert_to(repeat('x',131072),'UTF8')))::gql.parameter]) t(v boolean)",
			"22001", "error: data exception - string data, right truncation", "", NULL},
		{"SELECT v FROM gql.request('RETURN LEFT(''abc'',-1) AS v') t(v text)",
			"22011", "error: data exception - substring error", "", NULL},
		/* A nested input sort can cross the batch boundary. Only a
		 * reached runtime error follows the first key's warning. */
#define NESTED_SORT(key) "SELECT v FROM gql.request('RETURN EXISTS { RETURN EXISTS { ORDER BY COUNT(NULL) '" \
			"||repeat('ORDER BY 1+1 ',63)||'ORDER BY " key " RETURN TRUE AS x } AS hit } AS v') t(v boolean)"
		{NESTED_SORT("1/0"), "22012", "error: data exception - division by zero", "W", NULL},
		{NESTED_SORT("missing"), "42000", "error: syntax error or access rule violation", "", NULL},
#undef NESTED_SORT
		/* GQ01 controls. SELECT cannot detach either kind of nested
		 * page sequence. Keep the planner's condition after PQclear. */
		{"SELECT v FROM gql.request('SELECT EXISTS { '||repeat('ORDER BY 1+1 ',65)||"
			"'MATCH () RETURN TRUE AS x } AS v FROM client_history MATCH ()') t(v boolean)",
			"54000", "error: program limit exceeded", "", NULL},
		{"SELECT v FROM gql.request('SELECT EXISTS { MATCH () '||repeat('ORDER BY 1+1 ',65)||"
			"'RETURN TRUE AS x } AS v FROM client_history MATCH ()') t(v boolean)",
			"54000", "error: program limit exceeded", "", NULL},
		/* Annotation precedes evaluation. A reached error supersedes the
		 * first warning, but the caller must still receive the warning. */
#define AFTER_WARNING(child) "SELECT v FROM gql.request('RETURN CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } " \
			"THEN EXISTS { " child " } ELSE FALSE END AS v') t(v boolean)"
		{AFTER_WARNING("RETURN (NULL+NULL) AS c"),
			"42000", "error: syntax error or access rule violation", "", NULL},
		{AFTER_WARNING("RETURN 1e-300/1e300 AS c"),
			"22003", "error: data exception - numeric value out of range", "W", NULL},
		{AFTER_WARNING("RETURN 1/0 AS c"),
			"22012", "error: data exception - division by zero", "W", NULL},
		{AFTER_WARNING("RETURN EXISTS { (n:Probe) WHERE CHAR_LENGTH(n.i)>0 } AS c"),
			"22G03", "error: data exception - invalid value type", "W", NULL},
		{AFTER_WARNING("MATCH (:Probe {i:TRUE}) RETURN TRUE AS c"),
			"22G04", "error: data exception - values not comparable", "W", NULL}
#undef AFTER_WARNING
	};

	seen->trace_events = true;
	PQclear(execute(conn, "BEGIN READ ONLY"));
	check_current_condition(conn, seen, &readonly);
	check_current_condition(conn, seen, &clean);
	PQclear(execute(conn, "ROLLBACK; BEGIN"));
	check_current_condition(conn, seen, &create);
	/* Keep the probe available across individual sample rollbacks. */
	PQclear(execute(conn, "SELECT gql.request('USE client_history INSERT (:Probe {i:1})');"
					"SELECT gql.request('SESSION SET GRAPH client_history'); COMMIT AND CHAIN"));
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
	{
		check_current_condition(conn, seen, &cases[i]);
		check_current_condition(conn, seen, &clean);
	}
	PQclear(execute(conn, "SELECT gql.request('DROP GRAPH client_history'); COMMIT AND CHAIN"));
	check_current_condition(conn, seen, &deleted);
	PQclear(execute(conn, "SELECT gql.request('SESSION RESET GRAPH')"));
	check_current_condition(conn, seen, &clean);
	PQclear(execute(conn, "ROLLBACK"));
	seen->trace_events = false;
}

/* §4.9.2. Test publication and lifetime separately from the rules that
 * choose the exception. The last two cases require session or SQL setup. */
static void
request_exception_boundaries(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	static const struct
	{
		const char *setup;
		const char *query;
		const char *cleanup;
		const char *state;
		const char *description;
	} cases[] = {
		{NULL, "SELECT v FROM gql.request('RETURN '||repeat('CHAR_LENGTH(''x'')+',171)||"
			"'CHAR_LENGTH(''x'') AS v') AS t(v numeric)", NULL,
			"54000", "error: program limit exceeded"},
		{NULL, "SELECT v FROM gql.request('RETURN LEFT(''abc'',-1) AS v') AS t(v text)", NULL,
			"22011", "error: data exception - substring error"},
		{NULL, "SELECT v FROM gql.request('RETURN RIGHT(''abc'',-1) AS v') AS t(v text)", NULL,
			"22011", "error: data exception - substring error"},
		{NULL, "SELECT v FROM gql.request('RETURN CHAR_LENGTH($s || ''x'') = 131072 AS v',"
			"ARRAY[ROW('s',gql.pack_property_scalar(convert_to(repeat('x',131072),'UTF8')))::gql.parameter]) AS t(v boolean)",
			NULL, "22001", "error: data exception - string data, right truncation"},
		{"SELECT gql.request('CREATE GRAPH client_deleted ANY');"
			"SELECT gql.request('SESSION SET GRAPH client_deleted');"
			"SELECT gql.request('DROP GRAPH client_deleted')",
			"SELECT v FROM gql.request('MATCH (:N) RETURN TRUE AS v') AS t(v boolean)",
			"SELECT gql.request('SESSION RESET GRAPH')",
			"22G11", "error: data exception - reference value, referent deleted"},
		{"BEGIN READ ONLY", "SELECT gql.request('CREATE GRAPH client_read_only ANY')", "ROLLBACK",
			"25G03", "error: invalid transaction state - read-only GQL-transaction"}
	};

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
	{
		PGresult   *res;
		int			completions;

		if (cases[i].setup)
			PQclear(execute(conn, cases[i].setup));
		completions = seen->completions;
		res = session_request(conn, session, cases[i].query);
		check_request_exception(res, cases[i].state, cases[i].description, cases[i].query);
		check(seen->completions == completions, cases[i].query);
		printf("boundary %s | %s\n", cases[i].state, PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL));
		PQclear(res);
		expect_session_status(session, cases[i].state, cases[i].description);
		if (cases[i].cleanup)
			PQclear(execute(conn, cases[i].cleanup));
		check(PQtransactionStatus(conn) == PQTRANS_IDLE, "expected idle after exception recovery");
		completions = seen->completions;
		res = session_request(conn, session, "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
		check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
			  strcmp(PQgetvalue(res, 0, 0), "t") == 0 && seen->completions == completions + 1,
			  "failed to recover the next request");
		PQclear(res);
		expect_session_status(session, "00000", "note: successful completion");
	}
}

static void
request_source_limit(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	PGresult   *res;
	const char *state;
	const char *detail;
	int			completions = seen->completions;

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('RETURN TRUE AS v' || repeat(' ',2097153)) AS t(v boolean)");
	state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && strcmp(state, "54000") == 0 &&
		  detail && strcmp(detail, "Status: error: program limit exceeded") == 0 &&
		  seen->completions == completions, "missing request source-limit status");
	PQclear(res);
	expect_session_status(session, "54000", "error: program limit exceeded");

	res = session_request(conn, session,
						  "SELECT v FROM gql.query(NULL,'RETURN TRUE AS v' || repeat(' ',2097153)) AS t(v boolean)");
	state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && strcmp(state, "54000") == 0 &&
		  !PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL) &&
		  seen->completions == completions, "direct SQL acquired a GQL source-limit status");
	PQclear(res);
	expect_session_status(session, NULL, NULL);

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('RETURN TRUE AS v',ARRAY[NULL::gql.parameter]) AS t(v boolean)");
	state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && strcmp(state, "22004") == 0 &&
		  !PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL) &&
		  seen->completions == completions, "malformed SQL parameter array acquired a GQL status");
	PQclear(res);
	expect_session_status(session, NULL, NULL);

	res = session_request(conn, session,
						  "SELECT v FROM gql.request('RETURN TRUE AS v',"
						  "(SELECT array_agg(ROW('p'||i,"
						  "gql.pack_property_scalar(convert_to(repeat('x',131072),'UTF8')))::gql.parameter)"
						  " FROM generate_series(1,9) n(i))) AS t(v boolean)");
	state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && strcmp(state, "54000") == 0,
		  PQresultErrorMessage(res));
	check(!PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL) &&
		  seen->completions == completions, "SQL parameter transport limit acquired a GQL status");
	PQclear(res);
	expect_session_status(session, NULL, NULL);

	PQclear(execute(conn,
					"CREATE FUNCTION pg_temp.host_limit(boolean) RETURNS boolean LANGUAGE plpgsql AS $$"
					"BEGIN RAISE SQLSTATE '54000' USING MESSAGE = 'host limit after request'; END $$"));
	res = session_request(conn, session,
						  "SELECT pg_temp.host_limit(v) FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
	state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && strcmp(state, "54000") == 0 &&
		  !PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL) &&
		  seen->completions == completions + 1, "expected a host limit after GQL completion");
	PQclear(res);
	expect_session_status(session, NULL, NULL);

	res = session_request(conn, session, "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  seen->completions == completions + 2, "request after source-limit failure did not recover");
	PQclear(res);
	expect_session_status(session, "00000", "note: successful completion");
}

/* §§4.7.3, 4.9.2–3 and 23.1. An annotation failure precedes the
 * condition. A selected child that fails after COUNT overrides 01G11.
 * Compare the final PGresult with the status retained after PQclear. */
static void
request_child_exceptions(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	static const char request_sql[] =
		"SELECT v FROM gql.request($1, ARRAY["
		"ROW('i',gql.pack_property_scalar('-2147483648'::integer))::gql.parameter,"
		"ROW('n',gql.pack_exact_scalar(repeat('9',131072)::numeric))::gql.parameter,"
		"ROW('t',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter,"
		"ROW('f',gql.pack_property_scalar(1e308::float8))::gql.parameter,"
		"ROW('m',gql.pack_exact_scalar(2::numeric))::gql.parameter]) AS t(v boolean)";
	static const struct
	{
		const char *child;
		const char *state;
		const char *description;
	} cases[] = {
		{"RETURN missing AS c", "42000", "error: syntax error or access rule violation"},
		{"MATCH (:Probe {i:TRUE}) RETURN TRUE AS c", "22G04", "error: data exception - values not comparable"},
		{"MATCH (n:Probe) RETURN UPPER(n.i) AS c", "22G03", "error: data exception - invalid value type"},
		{"RETURN $n+1 AS c", "22003", "error: data exception - numeric value out of range"},
		{"RETURN $f*$m AS c", "22003", "error: data exception - numeric value out of range"},
		{"RETURN $m*$f AS c", "22003", "error: data exception - numeric value out of range"},
		{"RETURN CASE WHEN TRUE THEN TRUE ELSE $missing END AS c", "42000", "error: syntax error or access rule violation"},
		{"RETURN (NULL+NULL) AS c", "42000", "error: syntax error or access rule violation"},
		{"RETURN 1/$n AS c", "22003", "error: data exception - numeric value out of range"},
		/* The child must reach the divisor after consuming the wide product. */
		{"RETURN SUM(($t*(1/2)))/0>0 AS c", "22012", "error: data exception - division by zero"},
		{"RETURN MIN(($t*(1/2)))/2>0 AS c", "22003", "error: data exception - numeric value out of range"},
		{"RETURN -$i AS c", "22003", "error: data exception - numeric value out of range"},
		{"RETURN 1e-300/1e300 AS c", "22003", "error: data exception - numeric value out of range"},
		{"RETURN 1/$n+1/0 AS c", "22003", "error: data exception - numeric value out of range"},
		{"RETURN 1/0+1/$n AS c", "22012", "error: data exception - division by zero"},
		{"RETURN EXISTS { (n:Probe) WHERE (UPPER(n.i)) IS NOT NULL } AS c", "22G03", "error: data exception - invalid value type"},
		{"RETURN EXISTS { (n:Probe) WHERE CHAR_LENGTH(n.i)>0 } AS c", "22G03", "error: data exception - invalid value type"},
		{"RETURN EXISTS { (n:Probe) WHERE (n.b+1) IS NOT NULL } AS c", "22G03", "error: data exception - invalid value type"},
		{"RETURN EXISTS { (n:Probe) WHERE (n.s AND TRUE) IS NOT NULL } AS c", "22G03", "error: data exception - invalid value type"},
		{"RETURN EXISTS { (n:Probe) WHERE n.i IS NORMALIZED } AS c", "22G03", "error: data exception - invalid value type"},
		{"RETURN EXISTS { (:Probe {i:TRUE}) } AS c", "22G04", "error: data exception - values not comparable"},
		{"RETURN EXISTS { (:Probe {s:1}) } AS c", "22G04", "error: data exception - values not comparable"},
		{"RETURN 1/0 AS c", "22012", "error: data exception - division by zero"}
	};

	PQclear(execute(conn, "SELECT gql.request('CREATE GRAPH warning_child ANY');"
					"SELECT gql.request('USE warning_child INSERT (:Probe {i:1,b:TRUE,s:''x''})');"
					"SELECT gql.request('SESSION SET GRAPH warning_child')"));
	seen->trace_events = true;
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
	{
		char		query[256];
		const char *params[] = {query};
		PGresult   *res;
		int			len;

		len = snprintf(query, sizeof(query),
					   "RETURN CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } "
					   "THEN EXISTS { %s } ELSE FALSE END AS v", cases[i].child);
		check(len > 0 && (size_t) len < sizeof(query), "child query too long");
		seen->event_count = 0;
		seen->events[0] = '\0';
		/* The named child alone introduces a different MATCH heading.
		 * Both flag entry points must report its position without
		 * executing COUNT or the failing projection. */
		res = PQexecParams(conn,
						   "SELECT 1, feature_id, character_position = strpos($1,'MATCH') FROM gql.flag($1) "
						   "UNION ALL SELECT 2, feature_id, character_position = strpos($1,'MATCH') "
						   "FROM gql.flag($1, 'warning_child') ORDER BY 1", 1, NULL, params, NULL, NULL, 0);
		check(PQresultStatus(res) == PGRES_TUPLES_OK && seen->event_count == 0, query);
		if (strstr(cases[i].child, "MATCH (n:Probe)"))
		{
			check(PQntuples(res) == 2 && strcmp(PQgetvalue(res, 0, 0), "1") == 0 &&
				  strcmp(PQgetvalue(res, 1, 0), "2") == 0, query);
			for (int j = 0; j < 2; j++)
				check(strcmp(PQgetvalue(res, j, 1), "GA04") == 0 &&
					  strcmp(PQgetvalue(res, j, 2), "t") == 0, query);
		}
		else
			check(PQntuples(res) == 0, query);
		PQclear(res);
		pggql_client_session_begin(session);
		expect_session_status(session, NULL, NULL);
		res = PQexecParams(conn, request_sql, 1, NULL, params, NULL, NULL, 0);
		pggql_client_session_finish(session, conn, res, false);
		check_request_exception(res, cases[i].state, cases[i].description, query);
		check(strcmp(seen->events, strcmp(cases[i].state, "42000") == 0 ? "" : "W") == 0 &&
			  PQtransactionStatus(conn) == PQTRANS_IDLE, query);
		printf("child %s | %s | %s | %s\n", cases[i].child, seen->events, cases[i].state,
			   PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL));
		PQclear(res);
		expect_session_status(session, cases[i].state, cases[i].description);
		/* The same value error in an unselected branch does not
		 * replace the next completion. Static errors precede evaluation. */
		if (strcmp(cases[i].state, "42000") != 0)
		{
			len = snprintf(query, sizeof(query),
						   "RETURN CASE WHEN FALSE THEN EXISTS { %s } ELSE FALSE END AS v", cases[i].child);
			check(len > 0 && (size_t) len < sizeof(query), "skipped child query too long");
			seen->event_count = 0;
			seen->events[0] = '\0';
			pggql_client_session_begin(session);
			res = PQexecParams(conn, request_sql, 1, NULL, params, NULL, NULL, 0);
			pggql_client_session_finish(session, conn, res, false);
			check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
				  strcmp(PQgetvalue(res, 0, 0), "f") == 0 && strcmp(seen->events, "C") == 0, query);
			PQclear(res);
			expect_session_status(session, "00000", "note: successful completion");
		}
	}
	seen->trace_events = false;
	PQclear(execute(conn, "SELECT gql.request('SESSION RESET GRAPH');"
					"SELECT gql.request('DROP GRAPH warning_child')"));
}

/* §§4.9.2–3. A host expression can fail after the request has already
 * completed. Even identical error fields do not make this a GQL error. */
static void
request_outer_error(PGconn *conn, PggqlClientSession *session, Notices *seen)
{
	PGresult   *res;
	const char *code;
	const char *detail;

	PQclear(execute(conn,
					"CREATE FUNCTION pg_temp.after_request(boolean) RETURNS boolean LANGUAGE plpgsql AS $$"
					"BEGIN RAISE SQLSTATE '54000' USING MESSAGE = 'outer SQL limit', "
					"DETAIL = 'Status: error: program limit exceeded'; END $$"));
	seen->trace_events = true;
	seen->event_count = 0;
	res = session_request(conn, session,
						  "SELECT pg_temp.after_request(v) FROM gql.request("
						  "'RETURN EXISTS { RETURN COUNT(NULL) AS w } AS v') AS t(v boolean)");
	code = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	detail = PQresultErrorField(res, PG_DIAG_MESSAGE_DETAIL);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQntuples(res) == 0 &&
		  code && strcmp(code, "54000") == 0 && detail &&
		  strcmp(detail, "Status: error: program limit exceeded") == 0 &&
		  strcmp(seen->events, "WC") == 0 && strcmp(seen->code, "01G11") == 0,
		  "missing completion before outer SQL error");
	PQclear(res);
	check(!pggql_client_session_status(session).code, "outer SQL DETAIL misclassified as GQL limit");
	expect_session_status(session, NULL, NULL);

	/* A separately mapped rollback still outranks the earlier completion. */
	PQclear(execute(conn,
					"CREATE FUNCTION pg_temp.after_rollback(boolean) RETURNS boolean LANGUAGE plpgsql AS $$"
					"BEGIN RAISE SQLSTATE '40001' USING MESSAGE = 'outer rollback'; END $$"));
	res = session_request(conn, session,
						  "SELECT pg_temp.after_rollback(v) FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
	code = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && code && strcmp(code, "40001") == 0 &&
		  strcmp(seen->events, "WCC") == 0, "missing completion before outer rollback");
	PQclear(res);
	expect_session_status(session, "40000", "error: transaction rollback");

	res = session_request(conn, session, "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
	check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
		  strcmp(seen->events, "WCCC") == 0, "did not recover after outer SQL error");
	PQclear(res);
	expect_session_status(session, "00000", "note: successful completion");
	seen->trace_events = false;
}

/* §4.9.3. Test the wire order after catalog preflight has succeeded.
 * Keep the notice receiver alive for this connection's entire lifetime. */
static void
warning_then_error(PGconn *conn)
{
	PggqlClientSession session = {0};
	Notices		seen = {.session = &session, .trace_events = true};
	PGresult   *res;
	const char *state;
	const char *message;

	PQclear(execute(conn, "SET client_min_messages = notice;"
					"SELECT gql.request('CREATE GRAPH warning_saved ANY');"
					"SELECT gql.request('USE warning_saved INSERT (:Keep {n:42})');"
					"CREATE TEMP TABLE saved AS SELECT 'warning_saved._graph'::regclass::oid AS id"));
	PQsetNoticeReceiver(conn, receive_notice, &seen);
	res = session_request(conn, &session, "SELECT gql.request('DROP GRAPH IF EXISTS warning_missing "
						  "DROP GRAPH warning_saved CREATE GRAPH warning_first ANY "
						  "CREATE GRAPH warning_victim ANY CREATE GRAPH warning_after ANY')");
	check(seen.warnings == 1 && seen.completions == 0 && strcmp(seen.events, "G") == 0,
		  "expected just the earlier 01G03");
	seen.trace_events = false;
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && PQtransactionStatus(conn) == PQTRANS_IDLE,
		  "expected failed request and automatic rollback");
	state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
	message = PQresultErrorField(res, PG_DIAG_MESSAGE_PRIMARY);
	check(state && strcmp(state, "42501") == 0 && message &&
		  strcmp(message, "denied after graph warning") == 0, PQerrorMessage(conn));
	expect(conn, res, false, "42000", "error: syntax error or access rule violation");
	expect_session_status(&session, "42000", "error: syntax error or access rule violation");
	res = execute(conn, "SELECT is_called AND last_value = 2 AND "
				  "id = 'warning_saved._graph'::regclass::oid AND NOT EXISTS "
				  "(SELECT FROM gql.graphs WHERE graph_name IN "
				  "('warning_first','warning_victim','warning_after')) FROM warning_steps, saved");
	check(strcmp(PQgetvalue(res, 0, 0), "t") == 0, "exception did not stop and restore DDL");
	PQclear(res);
	res = execute(conn, "SELECT ok FROM gql.request('USE warning_saved MATCH (p:Keep) "
				  "RETURN p.n=42 AS ok') AS t(ok boolean)");
	check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0, "lost graph data");
	PQclear(res);
	check(seen.warnings == 1 && seen.completions == 1 && strcmp(seen.code, "00000") == 0,
		  "warning leaked into the next request");
	request_outcomes(conn, &seen);
	PQclear(execute(conn, "SELECT gql.request('DROP GRAPH warning_saved')"));
	check(seen.warnings == 1 && seen.completions == 4 && strcmp(seen.code, "00001") == 0 &&
		  strcmp(seen.detail, "Result: omitted\nStatus: note: successful completion - omitted result") == 0,
		  "wrong omitted-result status");
	PQclear(execute(conn, "SELECT gql.request('DROP GRAPH IF EXISTS warning_missing')"));
	check(seen.warnings == 2 && seen.completions == 5 && strcmp(seen.code, "01G03") == 0 &&
		  strcmp(seen.detail, "Result: omitted\nStatus: warn: graph does not exist") == 0,
		  "missing warning completion on successful request");
	check(seen.truncations == 0, "unexpected truncation before CAST");
	res = execute(conn, "SELECT v FROM gql.request('RETURN CAST(''test'' AS STRING(2)) AS v') AS t(v text)");
	check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "te") == 0 &&
		  seen.truncations == 1 && seen.completions == 6 && strcmp(seen.code, "01004") == 0 &&
		  strcmp(seen.detail, "Result: binding table\nStatus: warn: string data, right truncation") == 0,
		  "wrong truncated value or warning completion");
	PQclear(res);
	request_child_outcomes(conn, &seen);
	request_warning_priority(conn, &session, &seen);
	request_case_warning_occurrences(conn, &session, &seen);
	request_source_limit(conn, &session, &seen);
	request_exception_boundaries(conn, &session, &seen);
	request_child_exceptions(conn, &session, &seen);
	request_outer_error(conn, &session, &seen);
	request_reduction_order(conn, &session, &seen);
	request_unit_averages(conn, &session, &seen);
	request_condition_history(conn, &seen);
	PQfinish(conn);
}

/* §4.6.3. Establish an old snapshot without taking a relation lock that
 * would prevent the other session from replacing the graph. */
static void
stale_graph(const char *dsn, PGconn *conn)
{
	const char *begin[] = {
		"BEGIN ISOLATION LEVEL REPEATABLE READ",
		"BEGIN ISOLATION LEVEL SERIALIZABLE"
	};
	const char *replace = "SELECT gql.request('CREATE OR REPLACE GRAPH rr_open ANY')";
	const char *request[] = {
		"SELECT count(*) FROM gql.request('USE rr_open MATCH (n) RETURN n') AS r(n gql.typed_node_value)",
		"SELECT gql.request('DROP GRAPH rr_open')",
		replace
	};
	const char *corrupt[] = {
		"DELETE FROM rr_open._graph",
		"UPDATE rr_open._graph SET format = 'native-v2'",
		"INSERT INTO rr_open._graph (format) VALUES ('native-v2')"
	};
	PGconn	   *peer = PQconnectdb(dsn);
	PGresult   *res;
	const char *state;

	check(PQstatus(peer) == CONNECTION_OK, PQerrorMessage(peer));
	PQclear(execute(peer, "SET lock_timeout = '5s'; SET client_min_messages = warning"));
	PQclear(execute(conn, "SELECT gql.request('CREATE GRAPH rr_open ANY')"));
	for (size_t i = 0; i < sizeof(begin) / sizeof(begin[0]); i++)
		for (size_t j = 0; j < sizeof(request) / sizeof(request[0]); j++)
		{
			PQclear(execute(conn, begin[i]));
			PQclear(execute(conn, "SELECT pg_current_snapshot()"));
			PQclear(execute(peer, replace));
			res = PQexec(conn, request[j]);
			state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
				  strcmp(state, "40001") == 0 && PQtransactionStatus(conn) == PQTRANS_INERROR,
				  PQerrorMessage(conn));
			expect(conn, res, false, "40000", "error: transaction rollback");
			PQclear(execute(conn, "ROLLBACK"));
			expect(conn, execute(conn, request[0]), false, NULL, NULL);
		}

	/* A failed DROP maps to 40000. The host's rejection of the next
	 * statement is not another GQL rollback. Check the session slot
	 * before and after explicit recovery on the same connection. */
	{
		PGconn	   *reader = PQconnectdb(dsn);
		PggqlClientSession session = {0};
		Notices		seen = {.session = &session};
		const char *read_true = "SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean)";

		check(PQstatus(reader) == CONNECTION_OK, PQerrorMessage(reader));
		PQclear(execute(reader, "SET client_min_messages = notice"));
		PQsetNoticeReceiver(reader, receive_notice, &seen);
		for (size_t i = 0; i < sizeof(begin) / sizeof(begin[0]); i++)
		{
			PQclear(execute(reader, begin[i]));
			PQclear(execute(reader, "SELECT pg_current_snapshot(); SAVEPOINT prior"));
			PQclear(execute(peer, replace));
			res = session_request(reader, &session, request[1]);
			state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
				  strcmp(state, "40001") == 0 && PQtransactionStatus(reader) == PQTRANS_INERROR,
				  "stale DROP did not abort the savepoint");
			PQclear(res);
			expect_session_status(&session, "40000", "error: transaction rollback");

			res = session_request(reader, &session, read_true);
			state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
				  strcmp(state, "25P02") == 0 && PQtransactionStatus(reader) == PQTRANS_INERROR,
				  "request entered an aborted savepoint");
			PQclear(res);
			expect_session_status(&session, NULL, NULL);

			PQclear(execute(reader, "ROLLBACK TO prior"));
			res = session_request(reader, &session, read_true);
			state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
				  strcmp(state, "25P02") == 0 && PQtransactionStatus(reader) == PQTRANS_INERROR &&
				  strcmp(PQresultErrorField(res, PG_DIAG_MESSAGE_PRIMARY),
						 "cannot start a GQL procedure after a failed GQL procedure") == 0,
				  "a procedure started after a failed DROP");
			PQclear(res);
			expect_session_status(&session, NULL, NULL);
			PQclear(execute(reader, "ROLLBACK AND CHAIN"));
			res = session_request(reader, &session, read_true);
			check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
				  strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
				  PQtransactionStatus(reader) == PQTRANS_INTRANS, "outer rollback recovery failed");
			PQclear(res);
			expect_session_status(&session, "00000", "note: successful completion");
			PQclear(execute(reader, "ROLLBACK"));
			check(PQtransactionStatus(reader) == PQTRANS_IDLE, "outer rollback failed");
		}
		PQfinish(reader);
	}

	/* An aborted replacement leaves the old graph usable. */
	PQclear(execute(conn, begin[0]));
	PQclear(execute(conn, "SELECT pg_current_snapshot()"));
	PQclear(execute(peer, "BEGIN"));
	PQclear(execute(peer, replace));
	PQclear(execute(peer, "ROLLBACK"));
	expect(conn, execute(conn, request[0]), false, NULL, NULL);
	PQclear(execute(conn, "COMMIT"));

	/* A broken format must remain a storage error, even when the broken
	 * relation itself is newer than the snapshot. */
	for (size_t i = 0; i < sizeof(corrupt) / sizeof(corrupt[0]); i++)
		for (size_t j = 0; j < sizeof(request) / sizeof(request[0]); j++)
		{
			PQclear(execute(conn, begin[0]));
			PQclear(execute(conn, "SELECT pg_current_snapshot()"));
			PQclear(execute(peer, "BEGIN"));
			PQclear(execute(peer, replace));
			PQclear(execute(peer, corrupt[i]));
			PQclear(execute(peer, "COMMIT"));
			res = PQexec(conn, request[j]);
			state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
				  strcmp(state, "55000") == 0, PQerrorMessage(conn));
			expect(conn, res, false, NULL, NULL);
			PQclear(execute(conn, "ROLLBACK"));
			res = PQexec(conn, request[j]);
			state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
				  strcmp(state, "55000") == 0, PQerrorMessage(conn));
			expect(conn, res, false, NULL, NULL);
			PQclear(execute(peer, "DELETE FROM rr_open._graph; INSERT INTO rr_open._graph DEFAULT VALUES"));
		}
	PQfinish(peer);
	expect(conn, execute(conn, request[1]), false, NULL, NULL);
	puts("catalog snapshot");
}

/* A host coordinator can resolve a prepared graph replacement after the
 * producing backend has gone away. Keep both session graph handles alive. */
static void
prepared_graph_pin(const char *dsn, PGconn *control)
{
	PGconn	   *reader = PQconnectdb(dsn);
	PGresult   *res;
	const char *read = "SELECT count(*) FROM gql.request('MATCH (n) RETURN n') AS r(n gql.typed_node_value)";
	const char *saved = "SELECT count(*) FROM gql.request('USE $saved MATCH (n) RETURN n') AS r(n gql.typed_node_value)";
	const char *named = "SELECT count(*) FROM gql.request('USE prepared_pin MATCH (n) RETURN n') AS r(n gql.typed_node_value)";

	check(PQstatus(reader) == CONNECTION_OK, PQerrorMessage(reader));
	PQclear(execute(control, "CREATE TABLE prepared_pin_log(id integer)"));
	PQclear(execute(reader, "SET client_min_messages = warning; SET lock_timeout = '10s'"));
	for (int commit = 0; commit < 2; commit++)
	{
		PGconn	   *writer = PQconnectdb(dsn);
		char		sql[512];
		int			i;

		check(PQstatus(writer) == CONNECTION_OK, PQerrorMessage(writer));
		PQclear(execute(control, "SELECT gql.request('CREATE GRAPH prepared_pin ANY');"
						"SELECT gql.request('USE prepared_pin INSERT (:Original)');"
						"CREATE TEMP TABLE prepared_pin_saved AS "
						"SELECT 'prepared_pin._graph'::regclass::oid AS id, "
						"col_description('prepared_pin._graph'::regclass,2) AS marker"));
		PQclear(execute(reader, "SELECT gql.request('SESSION SET GRAPH prepared_pin "
						"SESSION SET GRAPH $saved = CURRENT_GRAPH')"));
		res = execute(reader, read);
		check(strcmp(PQgetvalue(res, 0, 0), "1") == 0, "original active pin");
		PQclear(res);
		res = execute(reader, saved);
		check(strcmp(PQgetvalue(res, 0, 0), "1") == 0, "original saved pin");
		PQclear(res);
		PQclear(execute(writer, "BEGIN; INSERT INTO prepared_pin_log VALUES (1);"
						"SELECT gql.request('CREATE OR REPLACE GRAPH prepared_pin ANY');"
						"PREPARE TRANSACTION 'prepared_pin_tx'"));
		PQfinish(writer);

		res = execute(control, "SELECT EXISTS (SELECT FROM pg_prepared_xacts WHERE gid='prepared_pin_tx') "
					  "AND (SELECT id='prepared_pin._graph'::regclass::oid "
					  "AND marker=col_description(id,2) FROM prepared_pin_saved) "
					  "AND NOT EXISTS (SELECT FROM prepared_pin_log)");
		check(strcmp(PQgetvalue(res, 0, 0), "t") == 0, "prepared writes leaked");
		PQclear(res);
		check(PQsendQuery(reader, read) == 1, PQerrorMessage(reader));
		snprintf(sql, sizeof(sql), "SELECT 0 = ANY(pg_blocking_pids(%d))", PQbackendPID(reader));
		for (i = 0; i < 500; i++)
		{
			bool		blocked;

			res = execute(control, sql);
			blocked = strcmp(PQgetvalue(res, 0, 0), "t") == 0;
			PQclear(res);
			if (blocked)
				break;
			usleep(10000);
		}
		check(i < 500, "reader did not wait for the prepared transaction");
		PQclear(execute(control, commit ? "COMMIT PREPARED 'prepared_pin_tx'" :
						"ROLLBACK PREPARED 'prepared_pin_tx'"));
		res = PQgetResult(reader);
		check(res != NULL, "missing prepared graph result");
		if (commit)
		{
			const char *state = PQresultErrorField(res, PG_DIAG_SQLSTATE);

			check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
				  strcmp(state, "22G11") == 0, "committed replacement retained the active pin");
			PQclear(res);
			check(PQgetResult(reader) == NULL, "unexpected second prepared graph result");
			res = PQexec(reader, saved);
			state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
			check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
				  strcmp(state, "22G11") == 0, "committed replacement retained the saved pin");
			PQclear(res);
			res = execute(reader, named);
			check(strcmp(PQgetvalue(res, 0, 0), "0") == 0, "replacement graph is not empty");
		}
		else
		{
			check(PQresultStatus(res) == PGRES_TUPLES_OK &&
				  strcmp(PQgetvalue(res, 0, 0), "1") == 0, "rollback lost the active pin");
			PQclear(res);
			check(PQgetResult(reader) == NULL, "unexpected second prepared graph result");
			res = execute(reader, saved);
			check(strcmp(PQgetvalue(res, 0, 0), "1") == 0, "rollback lost the saved pin");
		}
		PQclear(res);
		res = execute(control, commit ?
					  "SELECT NOT EXISTS (SELECT FROM pg_prepared_xacts WHERE gid='prepared_pin_tx') "
					  "AND (SELECT count(*)=1 FROM prepared_pin_log) "
					  "AND (SELECT id<>'prepared_pin._graph'::regclass::oid "
					  "AND marker<>col_description('prepared_pin._graph'::regclass,2) FROM prepared_pin_saved)" :
					  "SELECT NOT EXISTS (SELECT FROM pg_prepared_xacts WHERE gid='prepared_pin_tx') "
					  "AND NOT EXISTS (SELECT FROM prepared_pin_log) "
					  "AND (SELECT id='prepared_pin._graph'::regclass::oid "
					  "AND marker=col_description(id,2) FROM prepared_pin_saved)");
		check(strcmp(PQgetvalue(res, 0, 0), "t") == 0, "prepared decision was not atomic");
		PQclear(res);
		PQclear(execute(reader, "SELECT gql.request('SESSION CLOSE')"));
		PQclear(execute(control, "SELECT gql.request('DROP GRAPH prepared_pin');"
						"DROP TABLE prepared_pin_saved; TRUNCATE prepared_pin_log"));
	}
	PQclear(execute(control, "DROP TABLE prepared_pin_log"));
	PQfinish(reader);
	puts("prepared graph pin");
}

/* A fixed host snapshot need not retain relation locks merely because the
 * session previously selected a graph. Distinguish an aborted replacement
 * from a committed replacement of that selected object. */
static void
snapshot_graph_pin(const char *dsn, PGconn *control)
{
	const char *begin[] = {"BEGIN ISOLATION LEVEL REPEATABLE READ",
						   "BEGIN ISOLATION LEVEL SERIALIZABLE"};
	const char *read = "SELECT count(*) FROM gql.request('MATCH (n) RETURN n') AS r(n gql.typed_node_value)";
	const char *saved = "SELECT count(*) FROM gql.request('USE $saved MATCH (n) RETURN n') AS r(n gql.typed_node_value)";
	PGconn	   *reader = PQconnectdb(dsn);
	PGresult   *res;

	check(PQstatus(reader) == CONNECTION_OK, PQerrorMessage(reader));
	PQclear(execute(reader, "SET client_min_messages = warning"));
	for (size_t i = 0; i < sizeof(begin) / sizeof(begin[0]); i++)
	{
		const char *state;

		PQclear(execute(control, "SELECT gql.request('CREATE GRAPH snapshot_pin ANY');"
						"SELECT gql.request('USE snapshot_pin INSERT (:Original)')"));
		PQclear(execute(reader, "SELECT gql.request('SESSION SET GRAPH snapshot_pin "
						"SESSION SET GRAPH $saved = CURRENT_GRAPH')"));
		PQclear(execute(reader, begin[i]));
		PQclear(execute(reader, "SELECT pg_current_snapshot()"));
		PQclear(execute(control, "BEGIN; SELECT gql.request('CREATE OR REPLACE GRAPH snapshot_pin ANY'); ROLLBACK"));
		res = execute(reader, read);
		check(strcmp(PQgetvalue(res, 0, 0), "1") == 0, "aborted replacement lost snapshot pin");
		PQclear(res);
		res = execute(reader, saved);
		check(strcmp(PQgetvalue(res, 0, 0), "1") == 0, "aborted replacement lost saved snapshot pin");
		PQclear(res);
		PQclear(execute(reader, "COMMIT"));

		PQclear(execute(reader, begin[i]));
		PQclear(execute(reader, "SELECT pg_current_snapshot()"));
		PQclear(execute(control, "SELECT gql.request('CREATE OR REPLACE GRAPH snapshot_pin ANY')"));
		res = PQexec(reader, read);
		state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
			  strcmp(state, "22G11") == 0 && PQtransactionStatus(reader) == PQTRANS_INERROR,
			  "committed replacement retained the fixed-snapshot pin");
		PQclear(res);
		PQclear(execute(reader, "ROLLBACK"));
		res = PQexec(reader, saved);
		state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		check(PQresultStatus(res) == PGRES_FATAL_ERROR && state &&
			  strcmp(state, "22G11") == 0, "committed replacement retained saved snapshot pin");
		PQclear(res);
		res = execute(reader, "SELECT count(*) FROM gql.request('USE snapshot_pin MATCH (n) RETURN n') "
					  "AS r(n gql.typed_node_value)");
		check(strcmp(PQgetvalue(res, 0, 0), "0") == 0, "snapshot replacement graph is not empty");
		PQclear(res);
		PQclear(execute(reader, "SELECT gql.request('SESSION CLOSE')"));
		PQclear(execute(control, "SELECT gql.request('DROP GRAPH snapshot_pin')"));
	}
	PQfinish(reader);
	puts("snapshot graph pin");
}

/* §§4.9.3 and 23.1. Retain the host SQLSTATE and supply the generic
 * rollback condition for a known generic or integrity rollback. */
static void
transaction_integrity_rollback(PGconn *conn)
{
	PggqlClientSession session = {0};
	static const struct
	{
		const char *state;
		const char *recovered;
		const char *code;
		const char *description;
	} cases[] = {
		{"40000", "42501", "40000", "error: transaction rollback"},
		{"40002", "22012", "40000", "error: transaction rollback"},
		{"40003", "42501", NULL, NULL},
		{"42501", "40002", "42000", "error: syntax error or access rule violation"}
	};

	check(pggql_client_condition(false, true, true, false, true, true) == PGGQL_TRANSACTION_ROLLBACK,
		  "rollback must win when both conditions reach the classifier");
	PQclear(execute(conn, "CREATE TEMP SEQUENCE rollback_probe_recovered;"
					"CREATE FUNCTION pg_temp.reject_rollback() RETURNS trigger LANGUAGE plpgsql AS $$"
					" BEGIN"
					"   BEGIN RAISE EXCEPTION USING ERRCODE = TG_ARGV[1], MESSAGE = 'recovered error';"
					"   EXCEPTION WHEN insufficient_privilege OR division_by_zero OR SQLSTATE '40002' THEN"
					"     PERFORM nextval('pg_temp.rollback_probe_recovered');"
					"   END;"
					"   RAISE EXCEPTION USING ERRCODE = TG_ARGV[0], MESSAGE = 'terminal error';"
					" END $$"));
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
	{
		PGresult   *res;
		const char *state;
		const char *message;
		char		sql[256];

		PQclear(execute(conn, "BEGIN; SELECT gql.request('CREATE GRAPH rollback_probe ANY');"
						"SELECT gql.request('SESSION SET GRAPH rollback_probe')"));
		snprintf(sql, sizeof(sql), "CREATE TRIGGER reject_rollback BEFORE INSERT ON rollback_probe.nodes "
				 "FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_rollback('%s','%s')",
				 cases[i].state, cases[i].recovered);
		PQclear(execute(conn, sql));
		pggql_client_session_begin(&session);
		expect_session_status(&session, NULL, NULL);
		check(PQsendQuery(conn, "SELECT gql.request('INSERT (:Probe)')") == 1, PQerrorMessage(conn));
		res = PQgetResult(conn);
		check(res != NULL, "expected a terminal request result");
		state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		message = PQresultErrorField(res, PG_DIAG_MESSAGE_PRIMARY);
		check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && strcmp(state, cases[i].state) == 0 &&
			  message && strcmp(message, "terminal error") == 0, PQerrorMessage(conn));
		check(PQgetResult(conn) == NULL, "expected one terminal request result");
		pggql_client_session_finish(&session, conn, res, false);
		expect(conn, res, false, cases[i].code, cases[i].description);
		expect_session_status(&session, cases[i].code, cases[i].description);
		check(PQtransactionStatus(conn) == PQTRANS_INERROR, "expected the host transaction to abort");
		PQclear(execute(conn, "ROLLBACK"));
		snprintf(sql, sizeof(sql), "SELECT to_regnamespace('rollback_probe') IS NULL AND v AND "
				 "is_called AND last_value = %zu FROM pg_temp.rollback_probe_recovered, "
				 "gql.request('RETURN TRUE AS v') AS t(v boolean)", i + 1);
		res = execute(conn, sql);
		check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0,
			  "recovery handler did not run or rollback affected the next request");
		PQclear(res);
		PQclear(execute(conn, "SELECT gql.request('SESSION CLOSE')"));
	}
	puts("transaction integrity rollback");
}

/* §§4.6.4 and 8.4. An error while committing is not a failed request,
 * even for SQLSTATEs which have specific mappings on the request path. */
static void
commit_priority(PGconn *conn)
{
	const char *codes[] = {"42501", "40000", "40001", "40002"};
	PGresult   *res;

	PQclear(execute(conn, "CREATE TEMP TABLE commit_probe (code text);"
					"CREATE FUNCTION pg_temp.reject_probe() RETURNS trigger LANGUAGE plpgsql AS $$"
					" BEGIN RAISE EXCEPTION USING ERRCODE = NEW.code, MESSAGE = 'deferred host error'; END $$;"
					"CREATE CONSTRAINT TRIGGER reject_probe AFTER INSERT ON commit_probe "
					"DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_probe()"));
	for (size_t i = 0; i < sizeof(codes) / sizeof(codes[0]); i++)
	{
		const char *state;

		PQclear(execute(conn, "BEGIN; SELECT gql.request('CREATE GRAPH priority_probe ANY')"));
		res = PQexecParams(conn, "INSERT INTO commit_probe VALUES ($1)", 1, NULL, &codes[i],
						   NULL, NULL, 0);
		check(PQresultStatus(res) == PGRES_COMMAND_OK, PQerrorMessage(conn));
		PQclear(res);
		res = PQexec(conn, "COMMIT");
		state = PQresultErrorField(res, PG_DIAG_SQLSTATE);
		check(PQresultStatus(res) == PGRES_FATAL_ERROR && state && strcmp(state, codes[i]) == 0 &&
			  PQtransactionStatus(conn) == PQTRANS_IDLE, PQerrorMessage(conn));
		expect(conn, res, true, "40PGA", "error: transaction rollback - commit failed");
		res = execute(conn, "SELECT to_regnamespace('priority_probe') IS NULL AND "
					  "NOT EXISTS (SELECT FROM commit_probe) AND v "
					  "FROM gql.request('RETURN TRUE AS v') AS t(v boolean)");
		check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0,
			  "failed commit retained changes or blocked the next request");
		PQclear(res);
	}
	puts("commit priority");
}

static void
interrupted(const char *dsn, PGconn *control, bool commit)
{
	PggqlClientSession session = {0};
	const char *code = commit ? "08007" : "40003";
	const char *description = commit ?
		"error: connection exception - transaction resolution unknown" :
		"error: transaction rollback - statement completion unknown";
	PGconn	   *conn = PQconnectdb(dsn);
	char		sql[256];
	PGresult   *res;
	int			pid;
	int			i;

	check(PQstatus(conn) == CONNECTION_OK, PQerrorMessage(conn));
	pid = PQbackendPID(conn);
	PQclear(execute(control, "SELECT pg_advisory_lock(80193)"));
	PQclear(execute(conn, "BEGIN"));
	if (commit)
	{
		PQclear(execute(conn, "SELECT gql.request('CREATE GRAPH commit_lost ANY');"
						"INSERT INTO gated VALUES (1)"));
	}
	pggql_client_session_begin(&session);
	expect_session_status(&session, NULL, NULL);
	check(PQsendQueryParams(conn, commit ? "COMMIT" :
			"SELECT gql.request('CREATE GRAPH request_lost ANY')",
			0, NULL, NULL, NULL, NULL, 0) == 1, PQerrorMessage(conn));

	/* Wait for the event trigger (request) or the deferred trigger (commit).
	 * A sleep alone cannot establish which operation lost the connection. */
	snprintf(sql, sizeof(sql), "SELECT pg_backend_pid() = ANY(pg_blocking_pids(%d))", pid);
	for (i = 0; i < 500; i++)
	{
		bool		ready;

		res = execute(control, sql);
		ready = strcmp(PQgetvalue(res, 0, 0), "t") == 0;
		PQclear(res);
		if (ready)
			break;
		usleep(10000);
	}
	check(i < 500, "client did not reach the intended lock");
	snprintf(sql, sizeof(sql), "SELECT pg_terminate_backend(%d,5000)", pid);
	res = execute(control, sql);
	check(strcmp(PQgetvalue(res, 0, 0), "t") == 0, "interrupt backend");
	PQclear(res);
	res = PQgetResult(conn);
	for (;;)
	{
		PGresult   *more = PQgetResult(conn);

		if (!more)
			break;
		PQclear(res);
		res = more;
	}
	check(PQstatus(conn) == CONNECTION_BAD, "connection still open");
	pggql_client_session_finish(&session, conn, res, commit);
	expect(conn, res, commit, code, description);
	expect_session_status(&session, code, description);
	PQfinish(conn);
	PQclear(execute(control, "SELECT pg_advisory_unlock(80193)"));
	/* This particular interruption was before publication. The disconnected
	 * client must not infer that fact from the transport error. */
	res = execute(control, "SELECT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name IN "
				  "('commit_lost','request_lost')) AND NOT EXISTS (SELECT FROM gated)");
	check(strcmp(PQgetvalue(res, 0, 0), "t") == 0, "lost changes leaked");
	PQclear(res);
	puts(commit ? "commit interrupted" : "request interrupted");
}

/* §4.8.2. A sequence counts actual evaluations even when the SQL
 * transaction rolls back. Observe each terminal status on the wire. */
static void
single_dispatch(const char *conninfo)
{
	PGconn	   *conn = PQconnectdb(conninfo);
	Notices		seen = {0};
	PGresult   *res;

	check(PQstatus(conn) == CONNECTION_OK, PQerrorMessage(conn));
	PQsetNoticeReceiver(conn, receive_notice, &seen);
	PQclear(execute(conn, "SELECT gql.request('CREATE GRAPH once_only ANY')"));
	check(seen.completions == 1 && strcmp(seen.code, "00001") == 0, "catalog completion");
	PQclear(execute(conn, "CREATE TEMP SEQUENCE attempts;"
					"CREATE FUNCTION pg_temp.count_writes() RETURNS trigger AS $$ "
					"BEGIN IF nextval('pg_temp.attempts') = 3 THEN "
					"RAISE SQLSTATE 'P0099' USING MESSAGE='third attempt'; END IF; "
					"RETURN NEW; END $$ LANGUAGE plpgsql;"
					"CREATE TRIGGER count_writes BEFORE INSERT ON once_only.nodes "
					"FOR EACH ROW EXECUTE FUNCTION pg_temp.count_writes()"));
	PQclear(execute(conn, "SELECT gql.request('SESSION SET GRAPH once_only')"));
	check(seen.completions == 2 && strcmp(seen.code, "00001") == 0, "session completion");
	PQclear(execute(conn, "SELECT gql.request('INSERT (:N)')"));
	check(seen.completions == 3 && strcmp(seen.code, "00001") == 0, "write completion");
	res = PQexec(conn, "SELECT gql.request('INSERT (:N),(:N)')");
	check(PQresultStatus(res) == PGRES_FATAL_ERROR && seen.completions == 3 &&
		  PQresultErrorField(res, PG_DIAG_SQLSTATE) &&
		  strcmp(PQresultErrorField(res, PG_DIAG_SQLSTATE), "P0099") == 0,
		  "a failed write must preserve the exception and skip completion");
	PQclear(res);
	res = execute(conn, "SELECT last_value=3 AND (SELECT count(*)=1 FROM once_only.nodes) "
				  "FROM pg_temp.attempts");
	check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0,
		  "unexpected statement execution count or partial write");
	PQclear(res);
	res = execute(conn, "SELECT v FROM gql.request('MATCH (n:N) RETURN TRUE AS x NEXT RETURN x AS v') "
				  "AS t(v boolean)");
	check(PQntuples(res) == 1 && strcmp(PQgetvalue(res, 0, 0), "t") == 0 &&
		  seen.completions == 4 && strcmp(seen.code, "00000") == 0, "nested execution completion");
	PQclear(res);
	PQclear(execute(conn, "DROP TRIGGER count_writes ON once_only.nodes;"
					"SELECT gql.request('DROP GRAPH once_only SESSION CLOSE')"));
	check(seen.completions == 5 && strcmp(seen.code, "00001") == 0, "catalog close completion");
	PQfinish(conn);
}

/* §4.9.3. A real PostgreSQL deadlock aborts a transaction and must
 * reach the client as a transaction rollback condition. */
static void
deadlock_rollback(const char *dsn, PGconn *conn)
{
	PGconn	   *peer = PQconnectdb(dsn);
	PGconn	   *sessions[] = {conn, peer};
	int			aborted = 0;

	check(PQstatus(peer) == CONNECTION_OK, PQerrorMessage(peer));
	for (int i = 0; i < 2; i++)
		PQclear(execute(sessions[i], "BEGIN; SET LOCAL deadlock_timeout = '100ms'; "
						"SET LOCAL lock_timeout = '5s'"));
	PQclear(execute(conn, "SELECT pg_advisory_xact_lock(39485, 1)"));
	PQclear(execute(peer, "SELECT pg_advisory_xact_lock(39485, 2)"));

	check(PQsendQuery(conn, "SELECT pg_advisory_xact_lock(39485, 2)") == 1, PQerrorMessage(conn));
	check(PQsendQuery(peer, "SELECT pg_advisory_xact_lock(39485, 1)") == 1, PQerrorMessage(peer));
	for (int i = 0; i < 2; i++)
	{
		PGresult   *res = PQgetResult(sessions[i]);

		check(res != NULL, "deadlock request must return a result");
		if (PQresultStatus(res) == PGRES_FATAL_ERROR)
		{
			const char *state = PQresultErrorField(res, PG_DIAG_SQLSTATE);

			check(state && strcmp(state, "40P01") == 0, PQerrorMessage(sessions[i]));
			expect(sessions[i], res, false, "40000", "error: transaction rollback");
			aborted++;
		}
		else
		{
			check(PQresultStatus(res) == PGRES_TUPLES_OK, PQerrorMessage(sessions[i]));
			expect(sessions[i], res, false, NULL, NULL);
		}
		check(PQgetResult(sessions[i]) == NULL, "unexpected second deadlock result");
	}
	check(aborted == 1, "expected exactly one deadlock victim");
	for (int i = 0; i < 2; i++)
		PQclear(execute(sessions[i], "ROLLBACK"));
	PQfinish(peer);
}

/* The internal cursor is a character offset in the GQL source. Point to
 * the repeated name as written, including its opening delimiter. */
static void
duplicate_return_positions(PGconn *conn)
{
	static const struct
	{
		const char *query;
		const char *position;
	} cases[] = {
		{"RETURN 1 AS \"tag\", 2 AS tag", "25"},
		{"RETURN 1 AS tag, 2 AS \"ta\\u0067\", 3 AS x", "23"},
		{"RETURN EXISTS { RETURN 1 AS tag, 2 AS `tag` } AS hit", "39"},
		{"RETURN 1 AS \"都市\", 2 AS `都市`", "24"},
		{"MATCH (tag) RETURN 1 AS tag, tag ORDER BY tag", "30"}
	};
	static const char *const calls[] = {
		"SELECT FROM gql.flag($1)",
		"SELECT FROM gql.flag($1,'original')",
		"SELECT FROM gql.request($1) AS t(a int,b int)"
	};

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
		for (size_t j = 0; j < sizeof(calls) / sizeof(calls[0]); j++)
		{
			PGresult   *res = PQexecParams(conn, calls[j], 1, NULL, &cases[i].query, NULL, NULL, 0);
			const char *code = PQresultErrorField(res, PG_DIAG_SQLSTATE);
			const char *source = PQresultErrorField(res, PG_DIAG_INTERNAL_QUERY);
			const char *position = PQresultErrorField(res, PG_DIAG_INTERNAL_POSITION);

			check(PQresultStatus(res) == PGRES_FATAL_ERROR && code && !strcmp(code, "42000") &&
				  source && !strcmp(source, cases[i].query) &&
				  position && !strcmp(position, cases[i].position), cases[i].query);
			PQclear(res);
		}
}

/* §4.6.2 D6. Sync ends an implicit transaction, but not an explicit one.
 * A domain parameter runs its check during Bind, before Execute starts. */
static void
trigger_phases(PGconn *conn)
{
	PGresult   *res = execute(conn, "SELECT 'd6.incoming'::regtype::oid, 'd6.enqueue(int)'::regprocedure::oid");
	Oid			domain = strtoul(PQgetvalue(res, 0, 0), NULL, 10);
	Oid			fn = strtoul(PQgetvalue(res, 0, 1), NULL, 10);

	PQclear(res);
	for (int mode = 0; mode < 3; mode++)
		for (int block = 0; block <= 1; block++)
			for (int k = 1; k <= 3; k++)
			{
				const char *param = k == 1 ? "1" : k == 2 ? "2" : "3";

				PQclear(execute(conn, "DELETE FROM d6.firings"));
				if (block)
					PQclear(execute(conn, "BEGIN"));
				if (mode == 2)
				{
					PQArgBlock	arg = {.len = 4, .isint = 1, .u.integer = k};
					int			result = 0;
					int			len = 0;

					res = PQfn(conn, fn, &result, &len, 1, &arg, 1);
					check(PQresultStatus(res) == PGRES_COMMAND_OK && len == 4 && result == k,
						  PQerrorMessage(conn));
				}
				else
				{
					res = PQexecParams(conn, mode ? "SELECT d6.enqueue($1)" : "SELECT $1::int",
									   1, mode ? NULL : &domain, &param, NULL, NULL, 0);
					check(PQresultStatus(res) == PGRES_TUPLES_OK && PQntuples(res) == 1 &&
						  !strcmp(PQgetvalue(res, 0, 0), param), PQerrorMessage(conn));
				}
				PQclear(res);
				check(PQtransactionStatus(conn) == (block ? PQTRANS_INTRANS : PQTRANS_IDLE),
					  "transaction status after trigger probe");
				if (block)
				{
					res = execute(conn, "SELECT count(*) = 2 AND bool_and(stage <> 'final' AND NOT rejected)"
								  " AND d6.answer() FROM d6.firings");
					check(!strcmp(PQgetvalue(res, 0, 0), "t"), "premature transaction end");
					PQclear(res);
					PQclear(execute(conn, "SET CONSTRAINTS ALL IMMEDIATE; COMMIT"));
				}
				res = execute(conn, "SELECT string_agg(rejected::int::text, '' ORDER BY stage COLLATE \"C\"),"
							  " d6.answer() FROM d6.firings");
				if (strcmp(PQgetvalue(res, 0, 0), block ? "000" : "001") ||
					strcmp(PQgetvalue(res, 0, 1), "t"))
				{
					fprintf(stderr, "mode %d, explicit %d, case %d: rejection flags %s, next request %s\n",
							mode, block, k, PQgetvalue(res, 0, 0), PQgetvalue(res, 0, 1));
					exit(1);
				}
				PQclear(res);
			}
	puts("implicit termination");
}

int
main(int argc, char **argv)
{
	PGconn	   *conn;
	PGresult   *res;
	PggqlClientSession session = {0};
	const char *failed = "error: transaction rollback - commit failed";

	check(argc == 2 || (argc == 3 && strcmp(argv[2], "--warning") == 0), "expected a connection string");
	conn = PQconnectdb(argv[1]);
	check(PQstatus(conn) == CONNECTION_OK, PQerrorMessage(conn));
	if (argc == 3)
	{
		client_session_status(argv[1]);
		request_warning_host_policy(argv[1]);
		warning_then_error(conn);
		return 0;
	}
	PQclear(execute(conn, "BEGIN; SELECT gql.request('CREATE GRAPH original ANY')"));
	pggql_client_session_begin(&session);
	res = execute(conn, "COMMIT");
	pggql_client_session_finish(&session, conn, res, true);
	expect(conn, res, true, NULL, NULL);
	expect_session_status(&session, NULL, NULL);
	duplicate_return_positions(conn);
	trigger_phases(conn);
	PQclear(execute(conn, "CREATE TEMP TABLE saved AS SELECT 'original._graph'::regclass::oid AS id;"
					"CREATE TEMP TABLE parent(id integer PRIMARY KEY);"
					"CREATE TEMP TABLE child(id integer REFERENCES parent DEFERRABLE INITIALLY DEFERRED)"));
	PQclear(execute(conn, "BEGIN; INSERT INTO child VALUES (1);"
					"SELECT gql.request('CREATE OR REPLACE GRAPH original ANY')"));
	pggql_client_session_begin(&session);
	res = PQexec(conn, "COMMIT");
	check(PQtransactionStatus(conn) == PQTRANS_IDLE && PQresultStatus(res) == PGRES_FATAL_ERROR,
		  "expected deferred failure");
	check(PQresultErrorField(res, PG_DIAG_SQLSTATE) &&
		  strcmp(PQresultErrorField(res, PG_DIAG_SQLSTATE), "23503") == 0, "raw SQLSTATE");
	pggql_client_session_finish(&session, conn, res, true);
	expect(conn, res, true, "40PGA", failed);
	expect_session_status(&session, "40PGA", failed);
	res = execute(conn, "SELECT id = 'original._graph'::regclass::oid AND NOT EXISTS (SELECT FROM child) FROM saved");
	check(strcmp(PQgetvalue(res, 0, 0), "t") == 0, "identity not restored");
	PQclear(res);
	puts("deferred failure");
	PQclear(execute(conn, "BEGIN"));
	res = PQexec(conn, "SELECT gql.request('DROP GRAPH absent')");
	check(PQresultStatus(res) == PGRES_FATAL_ERROR, "request did not fail");
	expect(conn, res, false, NULL, NULL);
	expect(conn, execute(conn, "COMMIT"), true, "40PGA", failed);
	expect(conn, execute(conn, "SELECT gql.request('DROP GRAPH original')"), false, NULL, NULL);
	puts("aborted and recovered");

	PQclear(execute(conn, "SET SESSION AUTHORIZATION limited_client"));
	res = PQexec(conn, "SELECT gql.request('CREATE GRAPH denied ANY')");
	check(PQresultStatus(res) == PGRES_FATAL_ERROR &&
		  PQresultErrorField(res, PG_DIAG_SQLSTATE) &&
		  strcmp(PQresultErrorField(res, PG_DIAG_SQLSTATE), "42501") == 0, PQerrorMessage(conn));
	expect(conn, res, false, "42000", "error: syntax error or access rule violation");
	PQclear(execute(conn, "RESET SESSION AUTHORIZATION"));
	puts("access denied");
	single_dispatch(argv[1]);
	transaction_integrity_rollback(conn);
	commit_priority(conn);
	stale_graph(argv[1], conn);
	snapshot_graph_pin(argv[1], conn);
	prepared_graph_pin(argv[1], conn);
	deadlock_rollback(argv[1], conn);
	interrupted(argv[1], conn, false);
	interrupted(argv[1], conn, true);
	PQfinish(conn);
	return 0;
}
