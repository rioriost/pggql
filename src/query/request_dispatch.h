/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_REQUEST_DISPATCH_H
#define PG_GQL_REQUEST_DISPATCH_H

/* §4.7. A request lives only for the dynamic extent of pg_gql_request.
 * Neither a saved session nor an SPI subcall owns the dispatch plan. */
typedef struct GqlRequestContext
{
	GqlRequestState state;
	GqlRootInput root;
	GqlExecutionFrame program;
	int			completion_status;
	bool		host_sql;		/* Nested SQL entry, outside request diagnostics. */
	int64		diagnostic_id;	/* Identifies generated expressions, independent of dispatch. */
	Oid			dispatch_user;
	HTAB	   *parameters;
	NameData	principal;
} GqlRequestContext;

static GqlRequestContext *current_request;

// codeql[cpp/commented-out-code]
/*@ requires current_request == \null || \valid_read(current_request); // @{
    requires current_request != \null && current_request->state.top != \null ==>
             \valid_read(current_request->state.top); // @{
    assigns \result \from current_request, current_request->state.top, *(current_request->state.top); // @{
    ensures current_request == \null || current_request->state.top == \null ==> \result == \null; // @{
    ensures current_request != \null && current_request->state.top != \null ==>
            \result == current_request->state.top->plan; // @{
*/
static const GqlQueryPlan *
request_dispatch_plan(void)
{
	return current_request ? gql_current_plan(&current_request->state) : NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires current_request == \null || \valid(current_request); // @{
    ensures \result <==> current_request != \null && \old(current_request->state.catalog_bridge); // @{
    ensures current_request != \null ==> !current_request->state.catalog_bridge; // @{
    behavior absent:
        assumes current_request == \null;
        assigns \nothing;
    behavior active:
        assumes current_request != \null;
        assigns current_request->state.catalog_bridge;
    complete behaviors;
    disjoint behaviors;
*/
bool
gql_claim_catalog_request(void)
{
	return current_request && gql_take_catalog_bridge(&current_request->state);
}

/* §4.8.2. Outside execution no warning is consumed. A child writes
 * its first warning into its own outcome until the frame is popped. */
// codeql[cpp/commented-out-code]
/*@ requires current_request == \null || \valid(current_request); // @{
    requires current_request != \null && current_request->state.executing && !current_request->host_sql &&
             current_request->state.top != \null ==>
             \valid(current_request->state.top) &&
             \separated(&current_request->state, current_request->state.top); // @{
    ensures \result <==> current_request != \null && current_request->state.executing && !current_request->host_sql; // @{
    behavior inactive:
        assumes current_request == \null || !current_request->state.executing || current_request->host_sql;
        assigns \nothing;
    behavior request:
        assumes current_request != \null && current_request->state.executing && !current_request->host_sql &&
                current_request->state.top == \null;
        assigns current_request->state.outcome.warning;
        ensures current_request->state.outcome.warning ==
                (\old(current_request->state.outcome.warning) == 0 ?
                 sqlstate : \old(current_request->state.outcome.warning));
    behavior frame:
        assumes current_request != \null && current_request->state.executing && !current_request->host_sql &&
                current_request->state.top != \null;
        assigns current_request->state.top->outcome.warning;
        ensures current_request->state.outcome == \old(current_request->state.outcome);
        ensures current_request->state.top->outcome.warning ==
                (\old(current_request->state.top->outcome.warning) == 0 ?
                 sqlstate : \old(current_request->state.top->outcome.warning));
    complete behaviors;
    disjoint behaviors;
*/
bool
gql_record_request_warning(int sqlstate)
{
	if (!current_request || !current_request->state.executing || current_request->host_sql)
		return false;
	gql_keep_first_warning(gql_current_outcome(&current_request->state), sqlstate);
	return true;
}

/* Successful program completion. Prove that the last pop transfers
 * the warning and the public status is chosen from the final table. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(current_request); // @{
    requires current_request->state.executing && !current_request->state.catalog_bridge; // @{
    requires current_request->state.top == &current_request->program &&
             current_request->program.parent == \null &&
             current_request->program.outcome.result == GQL_RESULT_OMITTED; // @{
    requires (kind == GQL_RESULT_OMITTED && current_request->state.declared == GQL_RESULT_VOID) ||
             ((kind == GQL_RESULT_EMPTY_TABLE || kind == GQL_RESULT_TABLE) &&
              current_request->state.declared == GQL_RESULT_BINDINGS); // @{
    assigns current_request->state.top \from current_request->program.parent; // @{
    assigns current_request->state.catalog_bridge,
            current_request->state.outcome, current_request->state.executing,
            current_request->completion_status; // @{
    ensures current_request->state.top == \null && !current_request->state.executing &&
            !current_request->state.catalog_bridge; // @{
    ensures current_request->state.outcome.result == kind; // @{
    ensures current_request->state.outcome.warning == \old(current_request->program.outcome.warning); // @{
    ensures current_request->completion_status == (kind == GQL_RESULT_EMPTY_TABLE ? ERRCODE_NO_DATA :
            (\old(current_request->program.outcome.warning) != 0 ?
             \old(current_request->program.outcome.warning) :
             (kind == GQL_RESULT_OMITTED ? GQL_STATUS_OMITTED_RESULT : 0))); // @{
*/
static void
record_request_completion(GqlResultKind kind)
{
	/* §§14.4 GR 3, 14.9 GR 6 and 14.11 GR 7. Fused MATCH, page and
	 * RETURN stages only change working tables.
	 * Before publishing the final result, their outcome remains omitted,
	 * even when a working table had zero rows. Warnings are independent. */
	if (!gql_program_can_publish(&current_request->state, &current_request->program) ||
		!gql_pop_frame(&current_request->state, &current_request->program, true) ||
		!gql_complete_request(&current_request->state, kind, ERRCODE_NO_DATA,
							  GQL_STATUS_OMITTED_RESULT, &current_request->completion_status))
		elog(ERROR, "unexpected GQL request completion");
}

#endif
