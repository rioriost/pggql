/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/detoast.h"
#include "access/genam.h"
#include "access/heapam.h"
#include "access/htup_details.h"
#include "access/table.h"
#include "access/xact.h"
#include "access/xlog.h"
#include "catalog/namespace.h"
#include "catalog/pg_collation_d.h"
#include "catalog/pg_db_role_setting.h"
#include "catalog/pg_type_d.h"
#include "executor/executor.h"
#include "executor/nodeCustom.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "nodes/bitmapset.h"
#include "nodes/extensible.h"
#include "nodes/makefuncs.h"
#include "nodes/nodeFuncs.h"
#include "nodes/params.h"
#include "nodes/pathnodes.h"
#include "nodes/plannodes.h"
#include "nodes/supportnodes.h"
#include "optimizer/clauses.h"
#include "optimizer/cost.h"
#include "optimizer/optimizer.h"
#include "optimizer/pathnode.h"
#include "optimizer/paths.h"
#include "optimizer/restrictinfo.h"
#include "parser/parse_oper.h"
#include "parser/parser.h"
#include "parser/parsetree.h"
#include "port/pg_bswap.h"
#include "rewrite/rowsecurity.h"
#include "tcop/dest.h"
#include "tcop/pquery.h"
#include "tcop/utility.h"
#include "utils/acl.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/fmgroids.h"
#include "utils/fmgrprotos.h"
#include "utils/guc.h"
#include "utils/hsearch.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/queryenvironment.h"
#include "utils/rel.h"
#include "utils/rls.h"
#include "utils/snapmgr.h"
#include "utils/sortsupport.h"
#include "utils/tuplesort.h"
#include "utils/tuplestore.h"
#include "utils/typcache.h"

#include "../native/native.h"
#include "../client_status.h"
#include "../storage.h"
#include "query.h"
#include "page_order.h"
#include "count_domain.h"
#include "request_context.h"
#include "execute_domain.h"
#include "request_dispatch.h"

PG_FUNCTION_INFO_V1(pg_gql_query);
PG_FUNCTION_INFO_V1(pg_gql_query_typed);
PG_FUNCTION_INFO_V1(pg_gql_query_support);
PG_FUNCTION_INFO_V1(pg_gql_request);
PG_FUNCTION_INFO_V1(pg_gql_run_exists_probe);
PG_FUNCTION_INFO_V1(pg_gql_run_initial_page_batches);
PG_FUNCTION_INFO_V1(pg_gql_fixed_product);
PG_FUNCTION_INFO_V1(pg_gql_packed_path_ids);
PG_FUNCTION_INFO_V1(pg_gql_pack_node_reference);
PG_FUNCTION_INFO_V1(pg_gql_pack_edge_reference);
PG_FUNCTION_INFO_V1(pg_gql_matched_element_reference);
PG_FUNCTION_INFO_V1(pg_gql_reference_property);
PG_FUNCTION_INFO_V1(pg_gql_reference_is_typed);
PG_FUNCTION_INFO_V1(pg_gql_session_time_zone_displacement);
PG_FUNCTION_INFO_V1(pg_gql_execute);

static bool enable_chunk_expand;
static bool enable_shortest_bfs;
static bool enable_shortest_layer_expand;
static bool enable_fixed_cycle_count;
static bool enable_fixed_leaf_count;
static bool enable_custom_scan;
static set_rel_pathlist_hook_type prev_set_rel_pathlist_hook = NULL;
static char *home_graph_setting;
bool		gql_legacy_return_grouping;
bool		gql_legacy_select_grouping;
bool		gql_legacy_vertical_subexpressions;
bool		gql_typed_open_graphs;
bool		gql_allow_long_identifiers;
bool		gql_flag_vendor_ids;
bool		gql_allow_double_minus_comments;

static bool run_batched_exists(const GqlExistsFragment *fragment, Datum *values, char *nulls);

#define GQL_HOME_GRAPH_SETTING "pg_gql.home_graph"

static struct
{
	Oid			entrypoint;
	Oid			principal;
	Jsonb	   *values;
	GqlGraphIdentity graph;
	char		time_zone_displacement[7];
} request_session;

/* §4.17.2 and §20.3. Bind SESSION_USER on its first occurrence.
 * Keep it across nested parsing and a possible shortest-path replan,
 * independently of SET ROLE and of the privileges used by SQL. */
const char *
gql_session_user_name(bool request)
{
	if (!request || !current_request)
		return GetUserNameFromId(GetSessionUserId(), false);
	if (NameStr(current_request->principal)[0] == '\0')
	{
		char	   *name = GetUserNameFromId(GetSessionUserId(), false);

		namestrcpy(&current_request->principal, name);
		pfree(name);
	}
	return NameStr(current_request->principal);
}

/* §4.9.2 D5. Policy SQL can invoke the same numerical functions as
 * the generated query. Use a separate, request-local identifier only
 * for reporting. It conveys no permission to dispatch a query. */
int64
gql_diagnostic_id(void)
{
	if (!current_request || current_request->host_sql)
		return 0;
	while (!current_request->diagnostic_id)
	{
		if (!pg_strong_random(&current_request->diagnostic_id, sizeof(int64)))
			elog(ERROR, "could not identify GQL request diagnostics");
	}
	return current_request->diagnostic_id;
}

bool
gql_request_origin(int64 id)
{
	return id && current_request && current_request->state.executing &&
		!current_request->host_sql && current_request->diagnostic_id == id;
}

/* Retain SQLSTATE and DETAIL while excluding nested host diagnostics
 * from the request, even if the host catches the error and resumes. */
Datum
gql_host_evaluation(FunctionCallInfo fcinfo, PGFunction evaluate)
{
	GqlRequestContext *request = current_request;
	Datum		result;

	if (!request || request->host_sql)
		return evaluate(fcinfo);
	PG_TRY();
	{
		request->host_sql = true;
		result = evaluate(fcinfo);
	}
	PG_FINALLY();
	{
		request->host_sql = false;
	}
	PG_END_TRY();
	return result;
}

/* Host expressions can supply the same SQLSTATE and DETAIL. Mark only
 * exceptions reported by the request, before enclosing SQL contexts. */
static int
request_status_detail(int status, const char *description)
{
	if (current_request && current_request->state.executing && !current_request->host_sql &&
		strncmp(description, "error: ", sizeof("error: ") - 1) == 0)
		errcontext_msg("%s%s", PGGQL_REQUEST_EXCEPTION_PREFIX, unpack_sql_state(status));
	return errdetail_internal("Status: %s", description);
}

/* §23.1. Class 54 is implementation-defined. Only an explicit request
 * limit can select this description, never an arbitrary host 54000. */
int
gql_request_limit_detail(void)
{
	if (!current_request || !current_request->state.executing)
		return 0;
	return request_status_detail(ERRCODE_PROGRAM_LIMIT_EXCEEDED, "error: program limit exceeded");
}

int
gql_status_detail(int status)
{
	const char *description = gql_status_description(status);

	return description != NULL ? request_status_detail(status, description) : 0;
}

static void
report_request_completion(const GqlRequestContext *request)
{
	GqlResultKind kind = request->state.outcome.result;
	int			status = request->completion_status;
	const char *result_kind = kind == GQL_RESULT_OMITTED ? "omitted" :
		kind == GQL_RESULT_EMPTY_TABLE ? "empty binding table" : "binding table";
	const char *description = gql_status_description(status);

	if (request->state.executing)
		elog(ERROR, "missing GQL request completion");
	if (description == NULL)
		elog(ERROR, "unrecognized GQL completion status %s", unpack_sql_state(status));
	ereport(NOTICE,
			(errcode(status),
			 errmsg_internal("GQL request completion"),
			 errdetail_internal("Result: %s\nStatus: %s", result_kind, description)));
}

bool
gql_rls_policy_applies_to_role(const RowSecurityPolicy *policy, Oid roleid)
{
	Datum	   *roles = (Datum *) ARR_DATA_PTR(policy->roles);
	int			nroles = ARR_DIMS(policy->roles)[0];

	for (int i = 0; i < nroles; i++)
	{
		Oid			polrole = DatumGetObjectId(roles[i]);

		if (polrole == ACL_ID_PUBLIC || has_privs_of_role(roleid, polrole))
			return true;
	}
	return false;
}

static bool
rls_build_select_quals(Relation rel, Oid roleid, List **quals_out, bool *deny_all_out)
{
	List	   *permissive_quals = NIL;
	List	   *restrictive_quals = NIL;
	ListCell   *lc;

	*quals_out = NIL;
	*deny_all_out = false;
	if (rel->rd_rsdesc == NULL)
	{
		*deny_all_out = true;
		return true;
	}

	foreach(lc, rel->rd_rsdesc->policies)
	{
		RowSecurityPolicy *policy = (RowSecurityPolicy *) lfirst(lc);

		if (policy->polcmd != '*' && policy->polcmd != ACL_SELECT_CHR)
			continue;
		if (!gql_rls_policy_applies_to_role(policy, roleid))
			continue;
		if (policy->hassublinks)
			return false;
		if (policy->qual == NULL)
			continue;
		if (contain_subplans((Node *) policy->qual))
			return false;
		if (policy->permissive)
			permissive_quals = lappend(permissive_quals, copyObject(policy->qual));
		else
			restrictive_quals = lappend(restrictive_quals, copyObject(policy->qual));
	}

	if (permissive_quals == NIL)
	{
		*deny_all_out = true;
		return true;
	}

	if (list_length(permissive_quals) == 1)
		*quals_out = lappend(restrictive_quals, linitial(permissive_quals));
	else
		*quals_out = lappend(restrictive_quals, make_orclause(permissive_quals));
	return true;
}

bool
gql_relation_rls_native_supported(Oid relid)
{
	int			rls_status;
	Relation	rel;
	List	   *quals = NIL;
	bool		deny_all = false;
	bool		supported;

	if (!OidIsValid(relid))
		return false;
	rls_status = check_enable_rls(relid, InvalidOid, true);
	if (rls_status == RLS_NONE)
		return true;
	if (rls_status == RLS_NONE_ENV)
		return false;

	rel = table_open(relid, AccessShareLock);
	supported = rls_build_select_quals(rel, GetUserId(), &quals, &deny_all);
	table_close(rel, AccessShareLock);
	return supported;
}

bool
gql_graph_rls_native_supported(const char *graph)
{
	Oid			nspid;
	Oid			nodes_oid;
	Oid			edges_oid;

	if (graph == NULL)
		return false;
	nspid = get_namespace_oid(graph, true);
	if (!OidIsValid(nspid))
		return false;
	nodes_oid = get_relname_relid("nodes", nspid);
	edges_oid = get_relname_relid("edges", nspid);
	if (!OidIsValid(nodes_oid) || !OidIsValid(edges_oid))
		return false;
	return gql_relation_rls_native_supported(nodes_oid) &&
		gql_relation_rls_native_supported(edges_oid);
}

void
gql_open_rls_filter(Relation rel, GqlRlsFilter *filter)
{
	int			rls_status;
	List	   *quals = NIL;
	bool		deny_all = false;

	memset(filter, 0, sizeof(*filter));
	if (rel == NULL)
		return;
	rls_status = check_enable_rls(RelationGetRelid(rel), InvalidOid, false);
	if (rls_status != RLS_ENABLED)
		return;

	filter->active = true;
	if (!rls_build_select_quals(rel, GetUserId(), &quals, &deny_all))
		elog(ERROR, "unsupported sublink in native GQL RLS policy");
	if (deny_all)
	{
		filter->deny_all = true;
		return;
	}

	quals = (List *) expression_planner((Expr *) quals);
	filter->estate = CreateExecutorState();
	filter->econtext = GetPerTupleExprContext(filter->estate);
	filter->qual = ExecPrepareQual(quals, filter->estate);
}

bool
gql_eval_rls_slot(GqlRlsFilter *filter, TupleTableSlot *slot)
{
	bool		visible;

	if (filter == NULL || !filter->active)
		return true;
	if (filter->deny_all)
		return false;
	if (filter->qual == NULL)
		return true;

	ResetExprContext(filter->econtext);
	filter->econtext->ecxt_scantuple = slot;
	visible = ExecQual(filter->qual, filter->econtext);
	return visible;
}

void
gql_close_rls_filter(GqlRlsFilter *filter)
{
	if (filter == NULL)
		return;
	if (filter->estate != NULL)
	{
		FreeExecutorState(filter->estate);
		filter->estate = NULL;
	}
	memset(filter, 0, sizeof(*filter));
}

typedef struct GqlGraphScanState
{
	CustomScanState css;
	TableScanDesc scan;
} GqlGraphScanState;

static Plan *gql_PlanCustomPath(PlannerInfo *root, RelOptInfo *rel,
								CustomPath *best_path, List *tlist,
								List *clauses, List *custom_plans);
static Node *gql_CreateCustomScanState(CustomScan *cscan);
static void gql_BeginCustomScan(CustomScanState *node, EState *estate, int eflags);
static TupleTableSlot *gql_ExecCustomScan(CustomScanState *node);
static void gql_EndCustomScan(CustomScanState *node);
static void gql_ReScanCustomScan(CustomScanState *node);
static Size gql_EstimateDSMCustomScan(CustomScanState *node, ParallelContext *pcxt);
static void gql_InitializeDSMCustomScan(CustomScanState *node, ParallelContext *pcxt,
										void *coordinate);
static void gql_ReInitializeDSMCustomScan(CustomScanState *node, ParallelContext *pcxt,
										  void *coordinate);
static void gql_InitializeWorkerCustomScan(CustomScanState *node, shm_toc *toc,
										   void *coordinate);
static void gql_ExplainCustomScan(CustomScanState *node, List *ancestors,
								  ExplainState *es);

static const CustomPathMethods gql_graph_path_methods = {
	.CustomName = "GqlGraphScan",
	.PlanCustomPath = gql_PlanCustomPath,
};

static const CustomScanMethods gql_graph_scan_methods = {
	.CustomName = "GqlGraphScan",
	.CreateCustomScanState = gql_CreateCustomScanState,
};

static const CustomExecMethods gql_graph_exec_methods = {
	.CustomName = "GqlGraphScan",
	.BeginCustomScan = gql_BeginCustomScan,
	.ExecCustomScan = gql_ExecCustomScan,
	.EndCustomScan = gql_EndCustomScan,
	.ReScanCustomScan = gql_ReScanCustomScan,
	.EstimateDSMCustomScan = gql_EstimateDSMCustomScan,
	.InitializeDSMCustomScan = gql_InitializeDSMCustomScan,
	.ReInitializeDSMCustomScan = gql_ReInitializeDSMCustomScan,
	.InitializeWorkerCustomScan = gql_InitializeWorkerCustomScan,
	.ExplainCustomScan = gql_ExplainCustomScan,
};

static Plan *
gql_PlanCustomPath(PlannerInfo *root pg_attribute_unused(), RelOptInfo *rel,
				   CustomPath *best_path, List *tlist,
				   List *clauses, List *custom_plans)
{
	CustomScan *cscan = makeNode(CustomScan);

	cscan->scan.scanrelid = rel->relid;
	cscan->scan.plan.targetlist = tlist;
	cscan->scan.plan.qual = extract_actual_clauses(clauses, false);
	cscan->flags = best_path->flags;
	cscan->custom_plans = custom_plans;
	cscan->custom_exprs = NIL;
	cscan->custom_private = best_path->custom_private;
	cscan->custom_scan_tlist = NIL;
	cscan->custom_relids = rel->relids;
	cscan->methods = &gql_graph_scan_methods;
	return &cscan->scan.plan;
}

static Node *
gql_CreateCustomScanState(CustomScan *cscan pg_attribute_unused())
{
	GqlGraphScanState *state = (GqlGraphScanState *) newNode(sizeof(GqlGraphScanState),
															 T_CustomScanState);

	state->css.methods = &gql_graph_exec_methods;
	state->css.slotOps = &GqlTTSOps;
	state->scan = NULL;
	return (Node *) state;
}

static void
gql_BeginCustomScan(CustomScanState *node, EState *estate pg_attribute_unused(),
					int eflags pg_attribute_unused())
{
	GqlGraphScanState *state = (GqlGraphScanState *) node;

	state->scan = NULL;
}

static __attribute__((unused)) TupleTableSlot *
gql_GraphScanNext(ScanState *node) // lgtm[cpp/unused-static-function]
{
	GqlGraphScanState *state = (GqlGraphScanState *) node;
	TableScanDesc scan = state->scan;
	EState	   *estate = node->ps.state;
	TupleTableSlot *slot = node->ss_ScanTupleSlot;

	if (scan == NULL)
	{
		scan = gql_table_beginscan(node->ss_currentRelation,
								   estate->es_snapshot, 0, NULL);
		state->scan = scan;
	}
	if (table_scan_getnextslot(scan, estate->es_direction, slot))
		return slot;
	return ExecClearTuple(slot);
}

static __attribute__((unused)) bool
gql_GraphScanRecheck(ScanState *node pg_attribute_unused(), // lgtm[cpp/unused-static-function]
					 TupleTableSlot *slot pg_attribute_unused())
{
	return true;
}

static TupleTableSlot *
gql_ExecCustomScan(CustomScanState *node)
{
	return ExecScan(&node->ss,
					gql_GraphScanNext,
					gql_GraphScanRecheck);
}

static void
gql_EndCustomScan(CustomScanState *node)
{
	GqlGraphScanState *state = (GqlGraphScanState *) node;

	if (state->scan != NULL)
	{
		table_endscan(state->scan);
		state->scan = NULL;
	}
}

static void
gql_ReScanCustomScan(CustomScanState *node)
{
	GqlGraphScanState *state = (GqlGraphScanState *) node;
	EState	   *estate = node->ss.ps.state;

	if (state->scan != NULL)
	{
		if (!node->ss.ps.plan->parallel_aware)
			table_rescan(state->scan, NULL);
	}
	else if (!node->ss.ps.plan->parallel_aware)
	{
		state->scan = gql_table_beginscan(node->ss.ss_currentRelation,
										  estate->es_snapshot, 0, NULL);
	}
	ExecScanReScan(&node->ss);
}

static Size
gql_EstimateDSMCustomScan(CustomScanState *node, ParallelContext *pcxt pg_attribute_unused())
{
	EState	   *estate = node->ss.ps.state;

	return table_parallelscan_estimate(node->ss.ss_currentRelation,
									   estate->es_snapshot);
}

static void
gql_InitializeDSMCustomScan(CustomScanState *node, ParallelContext *pcxt pg_attribute_unused(),
							void *coordinate)
{
	GqlGraphScanState *state = (GqlGraphScanState *) node;
	EState	   *estate = node->ss.ps.state;
	ParallelTableScanDesc pscan = (ParallelTableScanDesc) coordinate;

	table_parallelscan_initialize(node->ss.ss_currentRelation,
								  pscan, estate->es_snapshot);
	state->scan = gql_table_beginscan_parallel(node->ss.ss_currentRelation, pscan);
}

static void
gql_ReInitializeDSMCustomScan(CustomScanState *node, ParallelContext *pcxt pg_attribute_unused(),
							  void *coordinate)
{
	ParallelTableScanDesc pscan = (ParallelTableScanDesc) coordinate;

	table_parallelscan_reinitialize(node->ss.ss_currentRelation, pscan);
}

static void
gql_InitializeWorkerCustomScan(CustomScanState *node, shm_toc *toc pg_attribute_unused(),
							   void *coordinate)
{
	GqlGraphScanState *state = (GqlGraphScanState *) node;
	ParallelTableScanDesc pscan = (ParallelTableScanDesc) coordinate;

	state->scan = gql_table_beginscan_parallel(node->ss.ss_currentRelation, pscan);
}

static void
gql_ExplainCustomScan(CustomScanState *node pg_attribute_unused(),
					  List *ancestors pg_attribute_unused(),
					  ExplainState *es pg_attribute_unused())
{
}

static void
gql_set_rel_pathlist(PlannerInfo *root, RelOptInfo *rel,
					 Index rti, RangeTblEntry *rte)
{
	/*
	 * Planner hook that attaches sequential and parallel CustomScan paths
	 * for pggql node and edge backing tables when native graph scan pushdown
	 * is eligible for the relation.
	 */
	Path	   *seq_path = NULL;
	Path	   *partial_seq_path = NULL;
	Oid			relnamespace;
	ListCell   *lc;

	if (prev_set_rel_pathlist_hook != NULL)
		prev_set_rel_pathlist_hook(root, rel, rti, rte);

	if (!enable_custom_scan || !enable_seqscan)
		return;
	if (root->parse == NULL || root->parse->commandType != CMD_SELECT ||
		root->rowMarks != NIL)
		return;
	if (rel->reloptkind != RELOPT_BASEREL || rte->rtekind != RTE_RELATION ||
		rte->relkind != RELKIND_RELATION || rte->rellockmode != AccessShareLock ||
		rte->inh || rte->tablesample != NULL)
		return;
	{
		Relation	table_rel = table_open(rte->relid, NoLock);
		bool		is_native_am = (table_rel->rd_tableam == gql_GetHeapamTableAmRoutine());

		table_close(table_rel, NoLock);
		if (!is_native_am)
			return;
	}
	relnamespace = get_rel_namespace(rte->relid);
	if (!OidIsValid(relnamespace) ||
		!OidIsValid(get_relname_relid("_graph", relnamespace)))
		return;

	foreach(lc, rel->pathlist)
	{
		Path	   *subpath = (Path *) lfirst(lc);

		if (subpath->pathtype == T_SeqScan && subpath->param_info == NULL)
		{
			seq_path = subpath;
			break;
		}
	}
	if (seq_path != NULL)
	{
		CustomPath *cpath = makeNode(CustomPath);

		cpath->path.pathtype = T_CustomScan;
		cpath->path.parent = rel;
		cpath->path.pathtarget = rel->reltarget;
		cpath->path.param_info = NULL;
		cpath->path.parallel_aware = false;
		cpath->path.parallel_safe = rel->consider_parallel;
		cpath->path.parallel_workers = 0;
		cpath->path.rows = seq_path->rows;
		cpath->path.startup_cost = seq_path->startup_cost;
		cpath->path.total_cost = seq_path->total_cost * 0.98;
		cpath->path.pathkeys = NIL;
		cpath->flags = CUSTOMPATH_SUPPORT_PROJECTION;
		cpath->custom_paths = NIL;
		cpath->custom_restrictinfo = NIL;
		cpath->custom_private = NIL;
		cpath->methods = &gql_graph_path_methods;
		add_path(rel, (Path *) cpath);
	}

	if (rel->consider_parallel && rel->lateral_relids == NULL)
	{
		foreach(lc, rel->partial_pathlist)
		{
			Path	   *psub = (Path *) lfirst(lc);

			if (psub->pathtype == T_SeqScan && psub->param_info == NULL &&
				psub->parallel_aware)
			{
				partial_seq_path = psub;
				break;
			}
		}
		if (partial_seq_path != NULL)
		{
			CustomPath *pcpath = makeNode(CustomPath);

			pcpath->path.pathtype = T_CustomScan;
			pcpath->path.parent = rel;
			pcpath->path.pathtarget = rel->reltarget;
			pcpath->path.param_info = NULL;
			pcpath->path.parallel_aware = true;
			pcpath->path.parallel_safe = rel->consider_parallel;
			pcpath->path.parallel_workers = partial_seq_path->parallel_workers;
			pcpath->path.rows = partial_seq_path->rows;
			pcpath->path.startup_cost = partial_seq_path->startup_cost;
			pcpath->path.total_cost = partial_seq_path->total_cost * 0.98;
			pcpath->path.pathkeys = NIL;
			pcpath->flags = CUSTOMPATH_SUPPORT_PROJECTION;
			pcpath->custom_paths = NIL;
			pcpath->custom_restrictinfo = NIL;
			pcpath->custom_private = NIL;
			pcpath->methods = &gql_graph_path_methods;
			add_partial_path(rel, (Path *) pcpath);
		}
	}
}

/* §4.6.2 D6. Deferred constraint triggers run before the pre-commit
 * callback. Explicit transaction end commands return from ProcessUtility
 * before those triggers fire. Remember the command until the top-level
 * transaction ends, including while a trigger handles a nested error. */
static ProcessUtility_hook_type previous_utility_hook;
static bool ending_transaction;
static bool ran_procedure;
static Portal simple_portal;
static bool simple_message_done;

/* The last portal drops before EndImplicitTransactionBlock, so the
 * block state alone cannot distinguish a batch from an explicit BEGIN.
 * In the latter case the next frontend message can still issue requests. */
static void
reset_simple_message(void *arg)
{
	(void) arg;
	simple_message_done = false;
}

static void
release_simple_portal(void *arg)
{
	Portal		portal = (Portal) arg;

	simple_portal = NULL;
	if (ran_procedure && IsTransactionState() &&
		(portal->status == PORTAL_DONE ||
		 (portal->status == PORTAL_READY && portal->atEnd)))
		simple_message_done = true;
}

static void
observe_simple_portal(void)
{
	Portal		portal;
	MemoryContextCallback *cleanup;

	if (simple_portal)
		return;
	portal = GetPortalByName("");
	/* In PG18 and PG19 exec_simple_query builds the final plan list
	 * directly in MessageContext. Earlier statements use child contexts.
	 * Do not arm during planning of a later statement or for Bind portals.
	 * A SELECT is still DEFINED at ExecutorStart in PortalStart. */
	if (!portal || portal->visible || portal->portalPinned || portal->cplan ||
		(portal->status != PORTAL_ACTIVE && portal->status != PORTAL_DEFINED) ||
		!portal->stmts || GetMemoryChunkContext(portal->stmts) != MessageContext)
		return;
	cleanup = MemoryContextAlloc(MessageContext, sizeof(*cleanup));
	cleanup->func = reset_simple_message;
	cleanup->arg = NULL;
	MemoryContextRegisterResetCallback(MessageContext, cleanup);
	cleanup = MemoryContextAlloc(portal->portalContext, sizeof(*cleanup));
	cleanup->func = release_simple_portal;
	cleanup->arg = portal;
	MemoryContextRegisterResetCallback(portal->portalContext, cleanup);
	simple_portal = portal;
}

/* SPI ends a transaction inside DO or CALL without a TransactionStmt.
 * ForgetPortalSnapshots clears the utility's snapshot before deferred
 * triggers run. Track the outer portal even when a cursor in the
 * trigger temporarily replaces ActivePortal. */
static Portal procedure_portal;
static bool saw_procedure_snapshot;
static bool continued_procedure;
static int	foreground_writes;
static ExecutorStart_hook_type previous_executor_start;

/* A procedure can load the extension with its first request. In
 * that case there is no enclosing utility hook to release our reference.
 * PortalDrop deletes the portal context before freeing the portal. */
static void
release_procedure_portal(void *arg)
{
	if (procedure_portal == (Portal) arg)
	{
		procedure_portal = NULL;
		saw_procedure_snapshot = false;
		continued_procedure = false;
	}
}

/* During result delivery CALL still has an active portal, but its
 * single output row has already been placed in the tuplestore. */
static bool
in_procedure_utility(Portal portal)
{
	if (!portal || portal->status != PORTAL_ACTIVE)
		return false;
	if (portal->strategy == PORTAL_MULTI_QUERY)
		return portal->commandTag == CMDTAG_DO || portal->commandTag == CMDTAG_CALL;
	return portal->strategy == PORTAL_UTIL_SELECT &&
		portal->commandTag == CMDTAG_CALL && portal->holdStore &&
		tuplestore_tuple_count(portal->holdStore) == 0;
}

static bool inside_trigger(void);
static bool deferred_spi_events(Portal portal);

/* PG18/19 materialize WITH HOLD cursors during commit and pinned
 * procedure cursors during SPI commit or rollback. An ordinary fetch
 * has no hold store yet, or belongs to a cursor already preserved
 * across transactions (invalid createSubid). */
static bool
preserving_cursor(Portal portal)
{
	return portal && portal->status == PORTAL_ACTIVE &&
		portal->strategy == PORTAL_ONE_SELECT && portal->holdStore &&
		portal->createSubid != InvalidSubTransactionId &&
		(portal->portalPinned || (portal->cursorOptions & CURSOR_OPT_HOLD));
}

/* A named Bind portal has no fixed name to look up. pg_cursor() lists
 * visible portals in this backend. Use only the names, then check the
 * live portals rather than inferring execution from their SQL text. */
static Portal
named_procedure_portal(bool *preserving)
{
	LOCAL_FCINFO(fcinfo, 0);
	FmgrInfo	func;
	ReturnSetInfo cursors = {0};
	TupleTableSlot *slot;
	Portal		owner = NULL;
	bool		ambiguous = false;

	fmgr_info(F_PG_CURSOR, &func);
	cursors.type = T_ReturnSetInfo;
	cursors.allowedModes = SFRM_Materialize;
	cursors.econtext = CreateStandaloneExprContext();
	InitFunctionCallInfoData(*fcinfo, &func, 0, InvalidOid, NULL, (Node *) &cursors);
	(void) FunctionCallInvoke(fcinfo);
	slot = MakeSingleTupleTableSlot(cursors.setDesc, &TTSOpsMinimalTuple);
	while (tuplestore_gettupleslot(cursors.setResult, true, false, slot))
	{
		bool		isnull;
		Datum		value = slot_getattr(slot, 1, &isnull);
		char	   *name;
		Portal		portal;

		if (isnull)
			continue;
		name = TextDatumGetCString(value);
		portal = GetPortalByName(name);
		pfree(name);
		if (preserving_cursor(portal))
		{
			*preserving = true;
			break;
		}
		if (!in_procedure_utility(portal) ||
			(!portal->portalSnapshot && !deferred_spi_events(portal)))
			continue;
		if (owner)
			ambiguous = true;
		else
			owner = portal;
	}
	ExecDropSingleTupleTableSlot(slot);
	tuplestore_end(cursors.setResult);
	FreeTupleDesc(cursors.setDesc);
	FreeExprContext(cursors.econtext, true);
	return ambiguous ? NULL : owner;
}

/* Return true if this request would run during cursor preservation. */
static bool
observe_procedure_portal(bool request_entry)
{
	Portal		portal = ActivePortal;

	/* A named portal can outlive the command that used it. */
	if (procedure_portal && !in_procedure_utility(procedure_portal))
		release_procedure_portal(procedure_portal);

	/* A nested FOR or FETCH can hide both a cursor being preserved
	 * and the outer utility. Never enumerate cursors from ExecutorStart. */
	if (request_entry && portal && portal->status == PORTAL_ACTIVE &&
		(portal->portalPinned || (portal->visible && portal->strategy == PORTAL_ONE_SELECT)))
	{
		bool		preserving = false;
		Portal		named;

		if (preserving_cursor(portal))
			return true;
		named = named_procedure_portal(&preserving);
		if (preserving)
			return true;
		portal = GetPortalByName("");
		if (!in_procedure_utility(portal))
			portal = named;
	}

	/* We missed entry to ProcessUtility if this command loaded us. */
	if (!procedure_portal && in_procedure_utility(portal))
	{
		MemoryContextCallback *cleanup;

		cleanup = MemoryContextAlloc(portal->portalContext, sizeof(*cleanup));
		cleanup->func = release_procedure_portal;
		cleanup->arg = portal;
		MemoryContextRegisterResetCallback(portal->portalContext, cleanup);
		procedure_portal = portal;
	}
	if (procedure_portal && procedure_portal->portalSnapshot)
		saw_procedure_snapshot = true;
	return false;
}

/* A cursor opened after an internal commit can run without restoring
 * the enclosing snapshot. A trigger during the write is still legal,
 * including while it runs a nested request through a second cursor. */
static bool
inside_trigger(void)
{
	return DatumGetInt32(DirectFunctionCall1(pg_trigger_depth, Int32GetDatum(0))) > 0;
}

/* §4.6.2 D6. Sync and FunctionCall can finish without an end command,
 * and a final DO INSTEAD NOTHING rewrite has no plan to observe. In
 * PG18/19 afterTriggerInvokeEvents creates a local executor state for
 * deferred events, then its per-tuple context. New children are linked
 * at the head. Both live throughout firing, even inside a helper, a
 * cursor or a subtransaction. Immediate triggers borrow an executor.
 * SET CONSTRAINTS also creates the pair, but under the executing
 * command, not directly under either transaction completion context. */
static bool
deferred_events_at_root(MemoryContext root)
{
	MemoryContext child;

	if (!root)
		return false;
	for (child = root->firstchild; child && child->nextchild; child = child->nextchild)
	{
		MemoryContext sibling = child->nextchild;

		if (IsA(child, AllocSetContext) && IsA(sibling, AllocSetContext) &&
			child->name && !strcmp(child->name, "AfterTriggerTupleContext") &&
			sibling->name && !strcmp(sibling->name, "ExecutorState"))
			return true;
	}
	return false;
}

/* An internal COMMIT or ROLLBACK can precede the first load of
 * pg_gql. A later cursor write need not restore the outer snapshot.
 * In PG18/19 non-atomic SPI places its procedure context directly
 * below the utility portal. COMMIT fires events there, whereas
 * SET CONSTRAINTS runs in a separate executor context. */
static bool
deferred_spi_events(Portal portal)
{
	MemoryContext child;

	for (child = portal->portalContext->firstchild; child; child = child->nextchild)
		if (IsA(child, AllocSetContext) && child->name && !strcmp(child->name, "SPI Proc") &&
			deferred_events_at_root(child))
			return true;
	return false;
}

static bool
transaction_ending(void)
{
	bool		no_snapshot = procedure_portal && !procedure_portal->portalSnapshot;

	if (ending_transaction || simple_message_done || (no_snapshot && saw_procedure_snapshot))
		return true;
	/* IW004: the host may already be committing when a trigger first
	 * loads us. Do not require an earlier request for live evidence
	 * of deferred firing. A continued utility alone is insufficient. */
	if (!inside_trigger())
		return false;
	if (no_snapshot && !foreground_writes &&
		((ran_procedure && continued_procedure) || deferred_spi_events(procedure_portal)))
		return true;
	return deferred_events_at_root(MessageContext) || deferred_events_at_root(TopTransactionContext);
}

static void
release_foreground_write(void *arg)
{
	(void) arg;
	foreground_writes--;
}

static void
gql_executor_start(QueryDesc *query_desc, int eflags)
{
	if (ran_procedure)
		observe_simple_portal();
	/* After an internal commit, the first SQL command can re-establish
	 * the outer snapshot. Until then a NULL snapshot is inconclusive. */
	observe_procedure_portal(false);
	if (previous_executor_start)
		previous_executor_start(query_desc, eflags);
	else
		standard_ExecutorStart(query_desc, eflags);
	if (continued_procedure && !saw_procedure_snapshot &&
		(query_desc->operation != CMD_SELECT || query_desc->plannedstmt->hasModifyingCTE) &&
		!inside_trigger())
	{
		MemoryContext context = query_desc->estate->es_query_cxt;
		MemoryContextCallback *cleanup = MemoryContextAlloc(context, sizeof(*cleanup));

		cleanup->func = release_foreground_write;
		cleanup->arg = NULL;
		MemoryContextRegisterResetCallback(context, cleanup);
		foreground_writes++;
	}
}

/* §§4.6.2, 4.7.3. Only the outer request owns this execution interval.
 * Program determination, SESSION commands and SQL result checks do not
 * execute a procedure. Savepoint recovery must not reset a failed vote. */
static bool in_procedure;
static bool commit_veto;
static bool failed_execution;

/* A conflict during program determination can veto commit without
 * failing a procedure. Only execution failure closes the transaction
 * to further procedures. Check even conditional DDL before it reports
 * that no change is needed, without marking a skipped operation active. */
void
gql_check_procedure_start(void)
{
	if (failed_execution)
		ereport(ERROR,
				(errcode(ERRCODE_IN_FAILED_SQL_TRANSACTION),
				 errmsg("cannot start a GQL procedure after a failed GQL procedure"),
				 errhint("Roll back the enclosing transaction.")));
}

void
gql_begin_procedure_execution(void)
{
	if (current_request && !current_request->host_sql)
	{
		observe_simple_portal();
		gql_check_procedure_start();
		ran_procedure = true;
		in_procedure = true;
	}
}

static void
gql_transaction_end(XactEvent event, void *arg)
{
	(void) arg;
	/* The host transaction may still have effects even when a handler
	 * undid all GQL writes. Every termination path must honor the same
	 * failed vote, including implicit and SPI commits (§4.6.4). */
	if (commit_veto &&
		(event == XACT_EVENT_PRE_PREPARE || event == XACT_EVENT_PRE_COMMIT))
		ereport(ERROR,
				(errcode(ERRCODE_TRANSACTION_ROLLBACK),
				 errmsg("cannot commit after a failed GQL procedure")));
	if (event == XACT_EVENT_COMMIT || event == XACT_EVENT_ABORT || event == XACT_EVENT_PREPARE)
	{
		ending_transaction = false;
		simple_message_done = false;
		ran_procedure = false;
		continued_procedure = in_procedure_utility(procedure_portal);
		saw_procedure_snapshot = false;
		failed_execution = false;
		commit_veto = false;
	}
}

static void
gql_process_utility(PlannedStmt *pstmt, const char *query, bool read_only_tree,
					ProcessUtilityContext context, ParamListInfo params,
					QueryEnvironment *env, DestReceiver *dest, QueryCompletion *completion)
{
	Node	   *stmt = pstmt->utilityStmt;
	ProcessUtility_hook_type invoke = previous_utility_hook ? previous_utility_hook : standard_ProcessUtility;
	bool		ending = false;

	if (ran_procedure && context == PROCESS_UTILITY_TOPLEVEL)
		observe_simple_portal();

	if (continued_procedure && !saw_procedure_snapshot &&
		(IsA(stmt, ConstraintsSetStmt) || IsA(stmt, CopyStmt) || IsA(stmt, TruncateStmt)) &&
		!inside_trigger())
	{
		foreground_writes++;
		PG_TRY();
		{
			invoke(pstmt, query, read_only_tree, context, params, env, dest, completion);
		}
		PG_FINALLY();
		{
			foreground_writes--;
		}
		PG_END_TRY();
		return;
	}

	if (context == PROCESS_UTILITY_TOPLEVEL && IsA(stmt, TransactionStmt) &&
		IsTransactionBlock() && !IsAbortedTransactionBlockState())
	{
		TransactionStmtKind kind = ((TransactionStmt *) stmt)->kind;

		ending = kind == TRANS_STMT_COMMIT || kind == TRANS_STMT_PREPARE;
	}
	/* Observe the initial snapshot before a procedure opens any cursor.
	 * Here we can release the reference immediately on utility exit. */
	if (context == PROCESS_UTILITY_TOPLEVEL && ActivePortal &&
		(IsA(stmt, DoStmt) || IsA(stmt, CallStmt)) &&
		!in_procedure_utility(procedure_portal))
	{
		Portal		owner = ActivePortal;

		procedure_portal = owner;
		saw_procedure_snapshot = procedure_portal->portalSnapshot != NULL;
		PG_TRY();
		{
			invoke(pstmt, query, read_only_tree, context, params, env, dest, completion);
		}
		PG_FINALLY();
		{
			release_procedure_portal(owner);
		}
		PG_END_TRY();
		return;
	}
	invoke(pstmt, query, read_only_tree, context, params, env, dest, completion);
	if (ending)
		ending_transaction = true;
}

void
gql_init_query(void)
{
	DefineCustomBoolVariable("pg_gql.enable_chunk_expand",
							 "Deprecated: enables compressed adjacency expansion for eligible GQL reads.",
							 NULL, &enable_chunk_expand, false, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.enable_shortest_bfs",
							 "Deprecated: permits optional breadth-first search for eligible GQL shortest reads.",
							 NULL, &enable_shortest_bfs, true, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.enable_shortest_layer_expand",
							 "Deprecated: permits automatic neighbor sharing during GQL shortest-path enumeration.",
							 NULL, &enable_shortest_layer_expand, true, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.enable_fixed_cycle_count",
							 "Allows automatic endpoint aggregation for eligible fixed-cycle GQL counts.",
							 NULL, &enable_fixed_cycle_count, true, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.enable_fixed_leaf_count",
							 "Allows automatic leaf optimizations for eligible fixed-pattern GQL counts.",
							 NULL, &enable_fixed_leaf_count, true, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.enable_custom_scan",
							 "Enables GqlGraphScan custom scan paths (including parallel custom scans) on native graph tables.",
							 NULL, &enable_custom_scan, true, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	RegisterCustomScanMethods(&gql_graph_scan_methods);
	prev_set_rel_pathlist_hook = set_rel_pathlist_hook;
	set_rel_pathlist_hook = gql_set_rel_pathlist;
	DefineCustomBoolVariable("pg_gql.legacy_return_grouping",
							 "Implicitly groups read RETURN items containing vertical aggregates in direct SQL GQL queries.",
							 "This setting does not affect gql.request.",
							 &gql_legacy_return_grouping, false, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.legacy_select_grouping",
							 "Enables implicit grouping and global GROUP BY () in GQL SELECT.",
							 "Preserves 1.0.0 grouping for gql.request and gql.query. Turn off for ISO GQL per-row aggregation.",
							 &gql_legacy_select_grouping, true, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.legacy_vertical_subexpressions",
							 "Allows legacy vertical aggregates in ordinary result subexpressions in gql.request.",
							 "COUNT(*) and aggregates inside another aggregate remain prohibited.",
							 &gql_legacy_vertical_subexpressions, false, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.typed_open_graphs",
							 "Makes direct gql.execute_ddl calls create lossless typed open graphs.",
							 NULL, &gql_typed_open_graphs, false, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.flag_vendor_ids",
							 "Report V-series feature IDs for pggql extensions in gql.flag.",
							 NULL, &gql_flag_vendor_ids, false, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.allow_long_identifiers",
							 "Allows GQL identifiers longer than 127 characters up to 16383 characters (G111).",
							 NULL, &gql_allow_long_identifiers, false, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.allow_double_minus_comments",
							 "Allows SQL-style -- line comments in GQL source text (G112).",
							 NULL, &gql_allow_double_minus_comments, false, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomStringVariable(GQL_HOME_GRAPH_SETTING,
							   "Sets the role's GQL home graph when saved by ALTER ROLE.",
							   NULL, &home_graph_setting, "", PGC_SUSET,
							   GUC_NOT_IN_SAMPLE | GUC_DISALLOW_IN_FILE,
							   NULL, NULL, NULL);

	RegisterXactCallback(gql_transaction_end, NULL);
	previous_utility_hook = ProcessUtility_hook;
	ProcessUtility_hook = gql_process_utility;
	previous_executor_start = ExecutorStart_hook;
	ExecutorStart_hook = gql_executor_start;
}

PG_FUNCTION_INFO_V1(pg_gql_check_path_states);

Datum
pg_gql_check_path_states(PG_FUNCTION_ARGS)
{
	int64		used = PG_GETARG_INT64(0);
	int64		budget = PG_GETARG_INT64(1);

	if (budget < 2 || budget > (int64) GQL_QUERY_MAX_WORK + 1 || used < 0)
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("invalid GQL path state budget")));
	if (used >= budget)
		path_state_limit_exceeded((int) (budget - 1));
	PG_RETURN_BOOL(true);
}

typedef struct GqlSortKey
{
	AttrNumber	column;
	bool		descending;
	bool		nulls_first;
	Oid			collation;
} GqlSortKey;

static Tuplesortstate *
begin_sort(TupleDesc desc, int nkeys, const GqlSortKey *keys, SortSupportData *support)
{
	AttrNumber	columns[GQL_QUERY_MAX_COLUMNS];
	Oid			operators[GQL_QUERY_MAX_COLUMNS];
	Oid			collations[GQL_QUERY_MAX_COLUMNS];
	bool		nulls_first[GQL_QUERY_MAX_COLUMNS];
	int			i;

	for (i = 0; i < nkeys; i++)
	{
		const GqlSortKey *key = &keys[i];
		Form_pg_attribute attr = TupleDescAttr(desc, key->column - 1);

		columns[i] = key->column;
		collations[i] = OidIsValid(key->collation) ? key->collation : attr->attcollation;
		nulls_first[i] = key->nulls_first;
		get_sort_group_operators(attr->atttypid, !key->descending, false, key->descending,
								 key->descending ? NULL : &operators[i], NULL,
								 key->descending ? &operators[i] : NULL, NULL);
		if (support != NULL)
		{
			support[i].ssup_cxt = CurrentMemoryContext;
			support[i].ssup_collation = collations[i];
			support[i].ssup_attno = key->column;
			support[i].ssup_nulls_first = key->nulls_first;
			PrepareSortSupportFromOrderingOp(operators[i], &support[i]);
		}
	}
	return tuplesort_begin_heap(desc, nkeys, columns, operators, collations,
								nulls_first, work_mem, NULL, TUPLESORT_NONE);
}

static Tuplesortstate *
begin_result_sort(const GqlQuery *query, TupleDesc desc, SortSupportData *support)
{
	GqlSortKey	keys[GQL_QUERY_MAX_COLUMNS];
	bool		used[GQL_QUERY_MAX_COLUMNS] = {false};
	int			nkeys = 0;
	ListCell   *cell;

	foreach(cell, query->result_page.order_by)
	{
		const GqlOrderKey *key = lfirst(cell);
		int			index = key->column - 1;

		Assert(index >= 0 && index < desc->natts);
		if (used[index])
			continue;
		keys[nkeys++] = (GqlSortKey) {key->column, key->descending, key->nulls_first,
			projection_collation(list_nth(query->projections, index))};
		used[index] = true;
	}
	/* Break ORDER BY ties with remaining columns so identical rows are adjacent. */
	if (query->distinct)
	{
		foreach(cell, query->projections)
		{
			const GqlExpr *expr = lfirst(cell);
			int			index = foreach_current_index(cell);

			/* GQL text equality does not depend on the caller's column collation. */
			if (!used[index])
				keys[nkeys++] = (GqlSortKey) {index + 1, false, false,
					query->result_page.order_by != NIL || expr->type == TEXTOID ?
						projection_collation(expr) : InvalidOid};
		}
	}
	return begin_sort(desc, nkeys, keys, support);
}

static Tuplesortstate *
begin_path_match_sort(TupleDesc desc, int columns, SortSupportData *support)
{
	/* Payload columns precede pattern and WHERE flags, pair, depth and optional key. */
	GqlSortKey	keys[4] = {
		{.column = columns + 3}, {.column = columns + 4},
		{.column = columns + 5}, {.column = columns + 6}
	};

	return begin_sort(desc, support != NULL ? 4 : 3, keys, support);
}

static void
put_sort_tuple(Tuplesortstate *sort, TupleTableSlot *input, HeapTuple tuple)
{
	ExecStoreHeapTuple(tuple, input, false);
	tuplesort_puttupleslot(sort, input);
	ExecClearTuple(input);
}

typedef struct GqlQueryOutput
{
	TupleDesc	desc;
	Tuplesortstate *sort;
	TupleTableSlot *input;
	Tuplestorestate *result_input;
	GqlResultPage page;
	Oid		   *casts;
	Datum	   *values;
	bool	   *nulls;
	Bitmapset  *frame_casts;
	Bitmapset  *float_casts;
	MemoryContext cast_context;
	bool		request_semantics;
} GqlQueryOutput;

static void
emit_result_tuple(GqlQueryOutput *output, HeapTuple tuple)
{
	if (output->result_input != NULL)
		tuplestore_puttuple(output->result_input, tuple);
	else if (output->sort != NULL)
		put_sort_tuple(output->sort, output->input, tuple);
	else if (accept_result_row(&output->page))
		tuplestore_puttuple(output->page.store, tuple);
}

static HeapTuple
form_projected_tuple(GqlQueryOutput *output, Datum *values, bool *nulls)
{
	HeapTuple	tuple;

	if (output->cast_context != NULL)
	{
		MemoryContext old = MemoryContextSwitchTo(output->cast_context);

		for (int i = 0; i < output->desc->natts; i++)
		{
			if (!OidIsValid(output->casts[i]) || nulls[i])
				continue;
			if (bms_is_member(i, output->float_casts))
			{
				Jsonb	   *json = gql_float_to_jsonb(DatumGetFloat8(values[i]));

				values[i] = output->casts[i] == JSONBOID ? PointerGetDatum(json) :
					gql_cast_property(json, output->casts[i], &nulls[i], output->request_semantics);
			}
			else if (bms_is_member(i, output->frame_casts))
			{
				Jsonb	   *json = gql_property_frame_to_jsonb(values[i]);

				values[i] = output->casts[i] == JSONBOID ? PointerGetDatum(json) :
					gql_cast_property(json, output->casts[i], &nulls[i], output->request_semantics);
			}
			else
				values[i] = gql_cast_property(DatumGetJsonbP(values[i]), output->casts[i],
											  &nulls[i], output->request_semantics);
		}
		MemoryContextSwitchTo(old);
	}
	tuple = heap_form_tuple(output->desc, values, nulls);
	if (output->cast_context != NULL)
		MemoryContextReset(output->cast_context);
	return tuple;
}

static void
emit_path_values(GqlQueryOutput *output, Datum *values, bool *nulls)
{
	HeapTuple	tuple = form_projected_tuple(output, values, nulls);

	emit_result_tuple(output, tuple);
	heap_freetuple(tuple);
}

static void
emit_path_tuple(HeapTuple tuple, TupleDesc desc, void *arg)
{
	GqlQueryOutput *output = arg;
	Datum		values[GQL_QUERY_MAX_INPUT_COLUMNS + 1];
	bool		nulls[GQL_QUERY_MAX_INPUT_COLUMNS + 1];

	if (desc->natts == output->desc->natts && output->cast_context == NULL)
	{
		emit_result_tuple(output, tuple);
		return;
	}
	Assert(desc->natts <= lengthof(values));
	heap_deform_tuple(tuple, desc, values, nulls);
	emit_path_values(output, values, nulls);
}

static void
emit_path_match(TupleTableSlot *slot, void *arg)
{
	GqlQueryOutput *output = arg;
	Datum		values[GQL_QUERY_MAX_INPUT_COLUMNS];
	bool		nulls[GQL_QUERY_MAX_INPUT_COLUMNS];

	for (int i = 0; i < output->desc->natts; i++)
		values[i] = slot_getattr(slot, i + 1, &nulls[i]);
	emit_path_values(output, values, nulls);
}

static void
finish_path_matches(Tuplesortstate *matches, TupleDesc desc, int columns, GqlPathSelector selector,
					int64 count, SortSupport key_support, void (*emit) (TupleTableSlot *, void *), void *arg)
{
	TupleTableSlot *slot = MakeSingleTupleTableSlot(desc, &TTSOpsMinimalTuple);
	int64		path_limit = gql_selector_path_limit(selector, count);
	int64		group_limit = selector == GQL_SELECT_ALL_SHORTEST ? 1 :
		selector == GQL_SELECT_COUNTED_GROUPS ? count : PG_INT64_MAX;
	int64		last_start = 0;
	int64		last_end = 0;
	int			last_depth = -1;
	int			picked = 0;
	int			groups = 0;
	Datum		last_key = (Datum) 0;
	bool		have_pair = false;

	tuplesort_performsort(matches);
	while (tuplesort_gettupleslot(matches, true, false, slot, NULL))
	{
		bool		isnull;
		int64		start = DatumGetInt64(slot_getattr(slot, columns + 3, &isnull));
		int64		end = DatumGetInt64(slot_getattr(slot, columns + 4, &isnull));
		int			depth = DatumGetInt32(slot_getattr(slot, columns + 5, &isnull));
		Datum		where;
		bool		new_group;

		CHECK_FOR_INTERRUPTS();
		if (!have_pair || start != last_start || end != last_end)
		{
			last_start = start;
			last_end = end;
			have_pair = true;
			picked = 0;
			groups = 0;
			last_depth = -1;
		}
		new_group = depth != last_depth;
		if (new_group)
		{
			last_depth = depth;
			groups++;
		}
		if (groups > group_limit || (path_limit >= 0 && picked >= path_limit))
			continue;
		if (key_support != NULL)
		{
			Datum		key = slot_getattr(slot, columns + 6, &isnull);

			Assert(!isnull);
			/* The same path and exposed bindings may have several segment splits. */
			if (!new_group && ApplySortComparator(last_key, false, key, false, key_support) == 0)
				continue;
			if (last_key != (Datum) 0)
				pfree(DatumGetPointer(last_key));
			last_key = datumCopy(key, false, -1);
		}
		/* A path rejected by clause WHERE still counts against its selection. */
		picked++;
		where = slot_getattr(slot, columns + 2, &isnull);
		if (isnull || !DatumGetBool(where))
			continue;
		emit(slot, arg);
	}
	if (last_key != (Datum) 0)
		pfree(DatumGetPointer(last_key));
	ExecDropSingleTupleTableSlot(slot);
	tuplesort_end(matches);
}

static void
finish_result_sort(Tuplesortstate *sort, TupleDesc desc, SortSupportData *support,
				   GqlResultPage *page)
{
	TupleTableSlot *current = MakeSingleTupleTableSlot(desc, &TTSOpsMinimalTuple);
	TupleTableSlot *previous = support != NULL ? MakeSingleTupleTableSlot(desc, &TTSOpsMinimalTuple) : NULL;
	bool		have_previous = false;

	tuplesort_performsort(sort);
	while (!result_page_full(page) && tuplesort_gettupleslot(sort, true, false, current, NULL))
	{
		bool		same = have_previous;
		int			i;

		CHECK_FOR_INTERRUPTS();
		for (i = 0; same && i < desc->natts; i++)
		{
			AttrNumber	column = support[i].ssup_attno;
			bool		left_null;
			bool		right_null;
			Datum		left = slot_getattr(current, column, &left_null);
			Datum		right = slot_getattr(previous, column, &right_null);

			same = ApplySortComparator(left, left_null, right, right_null, &support[i]) == 0;
		}
		if (same)
			continue;
		if (accept_result_row(page))
			tuplestore_puttupleslot(page->store, current);
		if (previous != NULL)
		{
			ExecCopySlot(previous, current);
			have_previous = true;
		}
	}
	if (previous != NULL)
		ExecDropSingleTupleTableSlot(previous);
	ExecDropSingleTupleTableSlot(current);
	tuplesort_end(sort);
}

#define GQL_SPI_PLAN_CACHE_SIZE 32

typedef struct GqlCachedSpiPlan
{
	char	   *sql;
	int			nargs;
	Oid		   *types;
	uint32		planner_flags;
	SPIPlanPtr	plan;
	uint64		last_used;
} GqlCachedSpiPlan;

static GqlCachedSpiPlan spi_plan_cache[GQL_SPI_PLAN_CACHE_SIZE];
static uint64 spi_plan_clock = 0;

static SPIPlanPtr
get_cached_spi_plan(const GqlQueryPlan *plan, const char *sql, int first, int count)
{
	int			target = -1;
	uint64		oldest = PG_UINT64_MAX;
	uint32		planner_flags = (enable_seqscan ? 1U : 0U) |
		(enable_indexscan ? 2U : 0U) |
		(enable_indexonlyscan ? 4U : 0U) |
		(enable_bitmapscan ? 8U : 0U);
	SPIPlanPtr	prepared;
	MemoryContext old_context;

	if (first != 0 || (sql != plan->sql && sql != plan->unrolled_sql) ||
		(current_request && !current_request->host_sql && current_request->diagnostic_id) ||
		plan->dispatch_token != NULL || plan->program_literals ||
		plan->read_batches != NIL || plan->exists_batches != NIL ||
		plan->wide_fixed_match || strlen(sql) > 16384 ||
		strstr(sql, GQL_READ_INPUT) != NULL)
		return NULL;
	for (int i = 0; i < GQL_SPI_PLAN_CACHE_SIZE; i++)
	{
		GqlCachedSpiPlan *entry = &spi_plan_cache[i];

		if (entry->plan != NULL && entry->nargs == count &&
			entry->planner_flags == planner_flags &&
			(count == 0 || memcmp(entry->types, plan->types, count * sizeof(Oid)) == 0) &&
			strcmp(entry->sql, sql) == 0)
		{
			entry->last_used = ++spi_plan_clock;
			return entry->plan;
		}
		if (entry->plan == NULL && target < 0)
			target = i;
	}
	if (target < 0)
	{
		for (int i = 0; i < GQL_SPI_PLAN_CACHE_SIZE; i++)
		{
			if (spi_plan_cache[i].last_used < oldest)
			{
				oldest = spi_plan_cache[i].last_used;
				target = i;
			}
		}
	}
	prepared = SPI_prepare_cursor(sql, count, count == 0 ? NULL : plan->types, CURSOR_OPT_PARALLEL_OK);
	if (prepared == NULL)
		elog(ERROR, "could not prepare GQL read query");
	if (SPI_keepplan(prepared) != 0)
		elog(ERROR, "could not keep GQL read query plan");
	if (spi_plan_cache[target].plan != NULL)
	{
		SPI_freeplan(spi_plan_cache[target].plan);
		pfree(spi_plan_cache[target].sql);
		if (spi_plan_cache[target].types != NULL)
			pfree(spi_plan_cache[target].types);
	}
	old_context = MemoryContextSwitchTo(TopMemoryContext);
	spi_plan_cache[target].sql = pstrdup(sql);
	spi_plan_cache[target].nargs = count;
	spi_plan_cache[target].planner_flags = planner_flags;
	if (count > 0)
	{
		spi_plan_cache[target].types = palloc_array(Oid, count);
		memcpy(spi_plan_cache[target].types, plan->types, count * sizeof(Oid));
	}
	else
		spi_plan_cache[target].types = NULL;
	MemoryContextSwitchTo(old_context);
	spi_plan_cache[target].plan = prepared;
	spi_plan_cache[target].last_used = ++spi_plan_clock;
	return prepared;
}

static inline sigjmp_buf *
gql_exec_exception_stack_frame(sigjmp_buf *frame)
{
	return frame;
}

#undef PG_TRY
#define PG_TRY(...)  \
	do { \
		sigjmp_buf *_save_exception_stack##__VA_ARGS__ = PG_exception_stack; \
		ErrorContextCallback *_save_context_stack##__VA_ARGS__ = error_context_stack; \
		sigjmp_buf _local_sigjmp_buf##__VA_ARGS__; \
		bool _do_rethrow##__VA_ARGS__ = false; \
		if (sigsetjmp(_local_sigjmp_buf##__VA_ARGS__, 0) == 0) \
		{ \
			PG_exception_stack = gql_exec_exception_stack_frame(&_local_sigjmp_buf##__VA_ARGS__)

static Portal
open_query_cursor(GqlQueryPlan *plan, const char *sql, int first, int count)
{
	Portal volatile portal = NULL;
	SPIPlanPtr	cached = get_cached_spi_plan(plan, sql, first, count);
	int			guc_level = plan->wide_fixed_match ? NewGUCNestLevel() : 0;

	PG_TRY();
	{
		/* Large join estimates can trigger expensive JIT compilation without statistics. */
		if (guc_level != 0)
			set_config_option("jit", "off", PGC_USERSET, PGC_S_SESSION,
							  GUC_ACTION_SAVE, true, ERROR, false);
		if (cached != NULL)
			portal = SPI_cursor_open(NULL, cached,
									 count == 0 ? NULL : plan->values + first,
									 count == 0 ? NULL : plan->nulls + first, true);
		else
			portal = SPI_cursor_open_with_args(NULL, sql, count,
											   count == 0 ? NULL : plan->types + first,
											   count == 0 ? NULL : plan->values + first,
											   count == 0 ? NULL : plan->nulls + first, true,
											   CURSOR_OPT_PARALLEL_OK);
	}
	PG_FINALLY();
	{
		if (guc_level != 0)
			AtEOXact_GUC(true, guc_level);
	}
	PG_END_TRY();

	if (portal == NULL)
		elog(ERROR, "could not open GQL query cursor");
	return portal;
}

static bool
matches_request_dispatch(const GqlQueryPlan *owner, const char *token)
{
	return current_request != NULL && owner != NULL && owner->dispatch_token != NULL &&
		current_request->dispatch_user == GetUserId() &&
		memcmp(token, VARDATA(owner->dispatch_token), GQL_DISPATCH_TOKEN_SIZE) == 0;
}

const GqlQueryPlan *
gql_active_scalar_dispatch(const char *token)
{
	const GqlQueryPlan *owner = request_dispatch_plan();

	if (!matches_request_dispatch(owner, token))
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("no matching GQL scalar dispatch is active")));
	return owner;
}

typedef enum GqlFixedSeek
{
	GQL_SEEK_ROOT,
	GQL_SEEK_BOUND_ROOT,
	GQL_SEEK_OUTGOING,
	GQL_SEEK_INCOMING,
	GQL_SEEK_BOUND_OUTGOING,
	GQL_SEEK_BOUND_INCOMING,
	GQL_SEEK_COUNT
} GqlFixedSeek;

typedef struct GqlFixedFrame
{
	int64		key;
	Datum		end_id;
	bool		reversed;
} GqlFixedFrame;

typedef struct GqlFixedProductState
{
	const GqlFixedProduct *product;
	MemoryContext context;
	MemoryContextCallback cleanup;
	TupleDesc	desc;
	Oid			graphid;
	SPIPlanPtr	scans[GQL_SEEK_COUNT];
	GqlFixedFrame *frames;
	Datum	   *input_ids;
	const GqlFixedProductStep *root_seed;
	struct varlena *root_row;
	Datum		root_id;
	pg_uuid_t	root_incarnation;
	const GqlFixedProductStep *exhausted_root;
	int64		exhausted_key;
	pg_uuid_t  *incarnations;
	Datum	   *values[GQL_PACKED_LANES];
	bool	   *missing[GQL_PACKED_LANES];
	int			depth;
	int			witnessed;		/* Boundary after the deepest complete component. */
} GqlFixedProductState;

static void
release_fixed_product(void *arg)
{
	GqlFixedProductState *state = arg;

	for (int i = 0; i < GQL_SEEK_COUNT; i++)
		if (state->scans[i] != NULL)
			SPI_freeplan(state->scans[i]);
}

static SPIPlanPtr
fixed_product_scan(GqlFixedProductState *state, GqlFixedSeek seek)
{
	const GqlGraphRef *graph = state->product->graph;
	const char *nodes = quote_qualified_identifier(graph->schema, "nodes");
	const char *node = graph->typed_properties ? "gql.typed_node_value" : "gql.node_value";
	Oid			types[] = {state->graphid, BYTEAOID, BOOLOID, BOOLOID, state->graphid,
		BYTEAOID, BOOLOID, BOOLOID, BOOLOID, BOOLOID, state->graphid};
	const char *node_filter = "($2 IS NULL OR gql._match_node_labels(n.labels, $2))";
	bool		root = seek == GQL_SEEK_ROOT || seek == GQL_SEEK_BOUND_ROOT;
	StringInfoData sql;
	SPIPlanPtr	stmt;

	initStringInfo(&sql);
	appendStringInfo(&sql, "SELECT n.id, ROW(n.id, NULL, CASE WHEN $3 THEN n.labels END,"
					 " CASE WHEN $4 THEN n.properties END)::%s", node);
	if (root)
		appendStringInfo(&sql, "%s FROM %s AS n WHERE n.id OPERATOR(gql.%s) $1 AND %s ORDER BY n.id LIMIT 1",
						 state->product->incarnations ? ", n._incarnation" : "", nodes,
						 seek == GQL_SEEK_BOUND_ROOT ? "=" : ">=", node_filter);
	else
	{
		const char *edges = quote_qualified_identifier(graph->schema, "edges");
		const char *edge = graph->typed_properties ? "gql.typed_edge_value" : "gql.edge_value";
		bool		outgoing = seek == GQL_SEEK_OUTGOING || seek == GQL_SEEK_BOUND_OUTGOING;
		bool		bound = seek == GQL_SEEK_BOUND_OUTGOING || seek == GQL_SEEK_BOUND_INCOMING;
		const char *near = outgoing ? "source" : "target";
		const char *far = outgoing ? "target" : "source";
		const char *direction = graph->has_edge_direction ? ", e.directed" :
			graph->typed_properties ? ", NULL" : "";

		appendStringInfo(&sql, ", e.id, ROW(e.id, NULL, e.source, e.target, CASE WHEN $7 THEN e.label END,"
						 " CASE WHEN $8 THEN e.properties END%s)::%s%s"
						 " FROM %s AS e JOIN %s AS n ON n.id OPERATOR(gql.=) e.%s"
						 " WHERE e.%s OPERATOR(gql.=) $5 AND e.id OPERATOR(gql.%s) $1 AND %s"
						 " AND ($6 IS NULL OR gql._match_edge_label(e.label, $6))"
						 " AND (NOT $10 OR e.source OPERATOR(gql.<>) e.target)%s%s ORDER BY e.id LIMIT 1",
						 direction, edge, state->product->incarnations ? ", n._incarnation, e._incarnation" : "",
						 edges, nodes, far, near, bound ? "=" : ">=", node_filter,
						 graph->has_edge_direction ? " AND (NOT $9 OR e.directed)" : "",
						 state->product->reuses_nodes || state->product->input_nodes != NULL ?
						 " AND ($11 IS NULL OR n.id OPERATOR(gql.=) $11)" : "");
	}
	stmt = SPI_prepare_cursor(sql.data, root ? 4 : lengthof(types),
							  types, CURSOR_OPT_GENERIC_PLAN);
	if (stmt == NULL || SPI_keepplan(stmt) != 0)
		elog(ERROR, "could not prepare GQL fixed product scan");
	pfree(sql.data);
	return stmt;
}

static bool
same_fixed_root(const GqlFixedProductStep *a, const GqlFixedProductStep *b)
{
	const bytea *left = a->node_filter;
	const bytea *right = b->node_filter;

	return a->node_labels == b->node_labels && a->node_properties == b->node_properties &&
		a->node_incarnation == b->node_incarnation &&
		(left == right || (left != NULL && right != NULL && VARSIZE(left) == VARSIZE(right) &&
						   memcmp(VARDATA(left), VARDATA(right), VARSIZE(left) - VARHDRSZ) == 0));
}

static void
remember_fixed_root(GqlFixedProductState *state, const GqlFixedProductStep *step,
					Datum id, struct varlena *row)
{
	if (state->root_row != NULL)
		pfree(state->root_row);
	state->root_seed = NULL;
	state->root_row = NULL;
	if (VARSIZE(row) > BLCKSZ)
		return;
	state->root_seed = step;
	state->root_id = id;
	state->root_row = PG_DETOAST_DATUM_COPY(PointerGetDatum(row));
	if (step->node_incarnation)
		state->root_incarnation = state->incarnations[step->node_slot];
}

static pg_uuid_t
fixed_scan_incarnation(HeapTuple tuple, TupleDesc desc, int col)
{
	bool		isnull;
	Datum		value = SPI_getbinval(tuple, desc, col, &isnull);

	Assert(!isnull);
	return *DatumGetUUIDP(value);
}

static bool
fixed_product_input_ids(FunctionCallInfo fcinfo, int arg, int width, const Bitmapset *needed, Datum *ids)
{
	ArrayType  *input;
	ArrayIterator iterator;
	int			required;
	bool		bound = true;

	if (needed == NULL)
		return true;
	if (PG_ARGISNULL(arg))
		elog(ERROR, "missing GQL fixed product input");
	input = PG_GETARG_ARRAYTYPE_P(arg);
	if (ARR_NDIM(input) != 1 || ARR_LBOUND(input)[0] != 1 || ARR_DIMS(input)[0] != width)
		elog(ERROR, "unexpected GQL fixed product input shape");
	iterator = array_create_iterator(input, 0, NULL);
	required = bms_next_member(needed, -1);
	for (int i = 0; required >= 0; i++)
	{
		Datum		row;
		bool		isnull;

		CHECK_FOR_INTERRUPTS();
		if (!array_iterate(iterator, &row, &isnull))
			elog(ERROR, "missing GQL fixed product input slot");
		if (i != required)
			continue;
		if (isnull)
		{
			bound = false;
			break;
		}
		ids[i] = GetAttributeByNum(DatumGetHeapTupleHeader(row), 1, &isnull);
		if (isnull)
			elog(ERROR, "GQL fixed product input has no ID");
		required = bms_next_member(needed, required);
	}
	array_free_iterator(iterator);
	PG_FREE_IF_COPY(input, arg);
	return bound;
}

Datum
pg_gql_packed_path_ids(PG_FUNCTION_ARGS)
{
	ArrayType  *input = PG_GETARG_ARRAYTYPE_P(0);
	ArrayType  *slots = PG_GETARG_ARRAYTYPE_P(1);
	Oid			graphid = gql_type_oid("graphid");
	int			nslots = ArrayGetNItems(ARR_NDIM(slots), ARR_DIMS(slots));
	int32	   *indices;
	int			width;
	int32		max_slot = -1;
	Datum	   *ids;
	bool	   *missing;
	Datum	   *values;
	bool	   *nulls;
	int			dims[1];
	int			lbs[1];
	ArrayIterator iterator;
	ArrayType  *result;

	if (nslots == 0)
	{
		PG_FREE_IF_COPY(input, 0);
		PG_FREE_IF_COPY(slots, 1);
		PG_RETURN_ARRAYTYPE_P(construct_empty_array(graphid));
	}
	if (ARR_NDIM(input) != 1 || ARR_LBOUND(input)[0] != 1 ||
		ARR_NDIM(slots) != 1 || ARR_HASNULL(slots))
		elog(ERROR, "unexpected GQL packed path input shape");
	width = ARR_DIMS(input)[0];
	indices = (int32 *) ARR_DATA_PTR(slots);
	for (int i = 0; i < nslots; i++)
	{
		if (indices[i] < 0 || indices[i] >= width)
			elog(ERROR, "GQL packed path slot out of range");
		if (indices[i] > max_slot)
			max_slot = indices[i];
	}
	ids = palloc0_array(Datum, max_slot + 1);
	missing = palloc0_array(bool, max_slot + 1);
	iterator = array_create_iterator(input, 0, NULL);
	for (int i = 0; i <= max_slot; i++)
	{
		Datum		row;
		bool		isnull;

		CHECK_FOR_INTERRUPTS();
		if (!array_iterate(iterator, &row, &isnull))
			elog(ERROR, "missing GQL packed path slot");
		if (isnull)
		{
			missing[i] = true;
			continue;
		}
		ids[i] = GetAttributeByNum(DatumGetHeapTupleHeader(row), 1, &isnull);
		missing[i] = isnull;
	}
	array_free_iterator(iterator);
	values = palloc_array(Datum, nslots);
	nulls = palloc_array(bool, nslots);
	for (int i = 0; i < nslots; i++)
	{
		values[i] = ids[indices[i]];
		nulls[i] = missing[indices[i]];
	}
	dims[0] = nslots;
	lbs[0] = 1;
	result = construct_md_array(values, nulls, 1, dims, lbs, graphid, sizeof(int64), true, TYPALIGN_DOUBLE);
	pfree(nulls);
	pfree(values);
	pfree(missing);
	pfree(ids);
	PG_FREE_IF_COPY(input, 0);
	PG_FREE_IF_COPY(slots, 1);
	PG_RETURN_ARRAYTYPE_P(result);
}

static bool
advance_fixed_product(GqlFixedProductState *state)
{
	const GqlFixedProductStep *step = &state->product->steps[state->depth];
	GqlFixedFrame *frame = &state->frames[state->depth];
	int			slot = step->edge_slot;
	int			node = step->node_slot;
	bool		fresh_node = step->prior_node < 0;
	bool		fresh_edge = step->prior_match < 0;
	bool		bound_node = !fresh_node || step->input_node != 0;
	bool		bound_edge = step->prior_edge >= 0 || step->input_edge != 0;
	bool		either = step->direction == GQL_EDGE_EITHER;
	bool		bound_root = step->root && bound_node;
	bool		seed = step->root && !bound_root && frame->key == 0;

	/* Adjacent independent roots often repeat the same stable filter. */
	if (seed && state->root_seed != NULL && same_fixed_root(step, state->root_seed))
	{
		MemoryContext caller;

		caller = MemoryContextSwitchTo(state->context);
		state->values[GQL_PACKED_NODES][node] = PointerGetDatum(PG_DETOAST_DATUM_COPY(PointerGetDatum(state->root_row)));
		MemoryContextSwitchTo(caller);
		frame->end_id = state->root_id;
		frame->key = DatumGetInt64(state->root_id);
		if (step->node_incarnation)
			state->incarnations[node] = state->root_incarnation;
		return true;
	}
	if (frame->key != 0)
	{
		if (fresh_node)
			pfree(DatumGetPointer(state->values[GQL_PACKED_NODES][node]));
		if (!step->root && fresh_edge)
			pfree(DatumGetPointer(state->values[GQL_PACKED_EDGES][slot]));
		if (bound_edge || bound_root)
			frame->key = PG_INT64_MAX;
	}
	if (either && !fresh_edge)
		frame->reversed = state->frames[step->prior_match].reversed;
	for (;;)
	{
		GqlFixedSeek seek;

		if (step->root)
			seek = bound_root ? GQL_SEEK_BOUND_ROOT : GQL_SEEK_ROOT;
		else if (step->direction == GQL_EDGE_INCOMING || frame->reversed)
			seek = bound_edge ? GQL_SEEK_BOUND_INCOMING : GQL_SEEK_INCOMING;
		else
			seek = bound_edge ? GQL_SEEK_BOUND_OUTGOING : GQL_SEEK_OUTGOING;

		/* The preceding step supplies the endpoint of every non-root step. */
		if (frame->key != PG_INT64_MAX &&
			(seek != GQL_SEEK_ROOT || state->exhausted_root == NULL ||
			 frame->key < state->exhausted_key || !same_fixed_root(step, state->exhausted_root)))
		{
			Datum		bound = !fresh_node ? state->frames[step->prior_node].end_id :
				step->input_node != 0 ? state->input_ids[step->input_node - 1] : (Datum) 0;
			int64		key = bound_root ? DatumGetInt64(bound) :
				step->prior_edge >= 0 ? state->frames[step->prior_edge].key :
				step->input_edge != 0 ? DatumGetInt64(state->input_ids[step->input_edge - 1]) : frame->key + 1;
			Datum		anchor = step->root ? (Datum) 0 : (frame - 1)->end_id;
			Datum		args[] = {Int64GetDatum(key), PointerGetDatum(step->node_filter),
				BoolGetDatum(step->node_labels), BoolGetDatum(step->node_properties),
				anchor, PointerGetDatum(step->edge_filter),
				BoolGetDatum(step->edge_label), BoolGetDatum(step->edge_properties),
				BoolGetDatum(step->directed_only), BoolGetDatum(frame->reversed), bound};
			char		nulls[] = {' ', step->node_filter == NULL ? 'n' : ' ', ' ', ' ',
				' ', step->edge_filter == NULL ? 'n' : ' ', ' ', ' ', ' ', ' ', bound_node ? ' ' : 'n'};

			if (state->scans[seek] == NULL)
				state->scans[seek] = fixed_product_scan(state, seek);
			/* A read-only SPI call inherits the request snapshot, ACLs and effective user. */
			if (SPI_execute_plan(state->scans[seek], args, nulls, true, 1) != SPI_OK_SELECT)
				elog(ERROR, "could not seek GQL fixed product");
			if (SPI_processed != 0)
			{
				HeapTuple	tuple = SPI_tuptable->vals[0];
				TupleDesc	desc = SPI_tuptable->tupdesc;
				MemoryContext caller = MemoryContextSwitchTo(state->context);
				bool		isnull;

				frame->end_id = SPI_getbinval(tuple, desc, 1, &isnull);
				Assert(!isnull);
				if (fresh_node)
				{
					/* Array construction can detoast these inputs in place. */
					state->values[GQL_PACKED_NODES][node] = PointerGetDatum(PG_DETOAST_DATUM_COPY(SPI_getbinval(tuple, desc, 2, &isnull)));
					Assert(!isnull);
				}
				if (step->node_incarnation)
					state->incarnations[node] = fixed_scan_incarnation(tuple, desc, step->root ? 3 : 5);
				if (step->root)
				{
					frame->key = DatumGetInt64(frame->end_id);
					if (seed)
						remember_fixed_root(state, step, frame->end_id,
											(struct varlena *) DatumGetPointer(state->values[GQL_PACKED_NODES][node]));
				}
				else
				{
					frame->key = DatumGetInt64(SPI_getbinval(tuple, desc, 3, &isnull));
					Assert(!isnull);
					if (fresh_edge)
					{
						state->values[GQL_PACKED_EDGES][slot] = PointerGetDatum(PG_DETOAST_DATUM_COPY(SPI_getbinval(tuple, desc, 4, &isnull)));
						Assert(!isnull);
						if (step->edge_incarnation)
							state->incarnations[slot] = fixed_scan_incarnation(tuple, desc, 6);
						if (either)
						{
							state->values[GQL_PACKED_LEFT][slot] = anchor;
							state->values[GQL_PACKED_RIGHT][slot] = frame->end_id;
						}
					}
				}
				MemoryContextSwitchTo(caller);
				SPI_freetuptable(SPI_tuptable);
				return true;
			}
			SPI_freetuptable(SPI_tuptable);
			/* Backtracking through equal roots need not rescan an exhausted ID range. */
			if (seek == GQL_SEEK_ROOT)
			{
				state->exhausted_root = step;
				state->exhausted_key = frame->key;
			}
		}
		frame->key = 0;
		if (step->root || !either || !fresh_edge || frame->reversed)
		{
			frame->reversed = false;
			return false;
		}
		frame->reversed = true;
	}
}

Datum
pg_gql_fixed_product(PG_FUNCTION_ARGS)
{
	/*
	 * Set-returning function that expands a fixed-length multi-hop pattern
	 * product by probing cached adjacency lists in memory and streaming the
	 * resulting binding combinations one tuple at a time.
	 */
	FuncCallContext *funcctx;
	GqlFixedProductState *state;
	MemoryContext caller = CurrentMemoryContext;
	bool		found = false;

	if (SRF_IS_FIRSTCALL())
	{
		const GqlQueryPlan *plan = request_dispatch_plan();
		const GqlFixedProduct *product;
		bytea	   *token = PG_ARGISNULL(0) ? NULL : PG_GETARG_BYTEA_PP(0);
		int			index = PG_ARGISNULL(1) ? -1 : PG_GETARG_INT32(1);

		if (token == NULL || VARSIZE_ANY_EXHDR(token) != GQL_DISPATCH_TOKEN_SIZE ||
			!matches_request_dispatch(plan, VARDATA_ANY(token)) ||
			index < 0 || index >= list_length(plan->fixed_products))
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("no matching GQL fixed product is active")));
		product = list_nth(plan->fixed_products, index);
		funcctx = SRF_FIRSTCALL_INIT();
		MemoryContextSwitchTo(funcctx->multi_call_memory_ctx);
		state = palloc0_object(GqlFixedProductState);
		state->product = product;
		state->context = CurrentMemoryContext;
		state->cleanup = (MemoryContextCallback) {release_fixed_product, state, NULL};
		MemoryContextRegisterResetCallback(state->context, &state->cleanup);
		state->graphid = gql_type_oid("graphid");
		if (product->input_nodes != NULL || product->input_edges != NULL)
		{
			state->input_ids = palloc_array(Datum, product->input_width);
			if (!fixed_product_input_ids(fcinfo, 2, product->input_width, product->input_nodes, state->input_ids) ||
				!fixed_product_input_ids(fcinfo, 3, product->input_width, product->input_edges, state->input_ids))
			{
				MemoryContextSwitchTo(caller);
				SRF_RETURN_DONE(funcctx);
			}
		}
		if (get_call_result_type(fcinfo, NULL, &state->desc) != TYPEFUNC_COMPOSITE ||
			state->desc->natts != GQL_PACKED_LANES)
			elog(ERROR, "unexpected GQL fixed product result shape");
		BlessTupleDesc(state->desc);
		state->frames = palloc0_array(GqlFixedFrame, product->nsteps);
		for (int i = 0; i < lengthof(state->values); i++)
		{
			if ((i == GQL_PACKED_INCARNATIONS && !product->incarnations) ||
				(i >= GQL_PACKED_LEFT && !product->oriented))
				continue;
			state->values[i] = palloc0_array(Datum, product->width);
			state->missing[i] = palloc_array(bool, product->width);
			memset(state->missing[i], true, product->width * sizeof(bool));
		}
		if (product->incarnations)
		{
			state->incarnations = palloc_array(pg_uuid_t, product->width);
			for (int i = 0; i < product->width; i++)
				state->values[GQL_PACKED_INCARNATIONS][i] = UUIDPGetDatum(&state->incarnations[i]);
		}
		for (int i = 0; i < product->nsteps; i++)
		{
			const GqlFixedProductStep *step = &product->steps[i];
			int			node = step->node_slot;
			int			slot = step->edge_slot;

			state->missing[GQL_PACKED_NODES][node] = false;
			if (step->node_incarnation)
				state->missing[GQL_PACKED_INCARNATIONS][node] = false;
			if (step->root)
				continue;
			state->missing[GQL_PACKED_EDGES][slot] = false;
			if (step->edge_incarnation)
				state->missing[GQL_PACKED_INCARNATIONS][slot] = false;
			if (step->direction == GQL_EDGE_EITHER)
				state->missing[GQL_PACKED_LEFT][slot] = state->missing[GQL_PACKED_RIGHT][slot] = false;
		}
		funcctx->user_fctx = state;
		MemoryContextSwitchTo(caller);
	}
	funcctx = SRF_PERCALL_SETUP();
	state = funcctx->user_fctx;
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL fixed product");
	/* Keep only the current prefix. Backtrack before producing another row. */
	while (state->depth >= 0)
	{
		const GqlFixedProductStep *step = &state->product->steps[state->depth];
		int			next = state->depth + 1;

		CHECK_FOR_INTERRUPTS();
		if (!advance_fixed_product(state))
		{
			/* A disconnected component without a witness makes every prefix empty. */
			if (step->root && !step->dependent && state->depth >= state->witnessed)
				break;
			state->depth--;
			continue;
		}
		if (next == state->product->nsteps)
		{
			state->witnessed = next;
			found = true;
			break;
		}
		if (state->product->steps[next].root)
			state->witnessed = Max(next, state->witnessed);
		state->depth = next;
	}
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not finish SPI for GQL fixed product");
	MemoryContextSwitchTo(caller);
	if (found)
	{
		Datum		result[GQL_PACKED_LANES] = {0};
		bool		nulls[GQL_PACKED_LANES] = {false};
		int			dims[] = {state->product->width};
		int			bounds[] = {1};

		for (int i = 0; i < lengthof(result); i++)
		{
			Oid			element;
			int16		length;
			bool		byval;
			char		align;

			nulls[i] = state->values[i] == NULL;
			if (nulls[i])
				continue;
			element = get_element_type(TupleDescAttr(state->desc, i)->atttypid);
			get_typlenbyvalalign(element, &length, &byval, &align);
			result[i] = PointerGetDatum(construct_md_array(state->values[i], state->missing[i],
														  1, dims, bounds, element, length, byval, align));
		}
		SRF_RETURN_NEXT(funcctx, HeapTupleGetDatum(heap_form_tuple(state->desc, result, nulls)));
	}
	SRF_RETURN_DONE(funcctx);
}

bool
gql_run_exists_values(const GqlExistsFragment *fragment, const Datum *fields,
					  const bool *missing, SPIPlanPtr *stmt)
{
	MemoryContext caller = CurrentMemoryContext;
	GqlRequestState *volatile state = request_dispatch_plan() ? &current_request->state : NULL;
	GqlExecutionFrame *volatile parent = state ? state->top : NULL;
	GqlExecutionFrame evaluation;
	Datum	   *values;
	char	   *nulls;
	bool		isnull;
	volatile bool hit = false;
	int			guc_level;
	int			width = gql_capture_width(fragment);

	if (!width)
		elog(ERROR, "unexpected GQL EXISTS argument layout");
	values = palloc_array(Datum, fragment->nargs);
	nulls = palloc_array(char, fragment->nargs);
	memcpy(values, fragment->values, fragment->nargs * sizeof(Datum));
	memcpy(nulls, fragment->nulls, fragment->nargs);
	for (int i = 0; i < width; i++)
	{
		int			arg = gql_capture_arg(fragment, i);

		values[arg] = fields[i];
		nulls[arg] = missing[i] ? 'n' : ' ';
	}
	guc_level = fragment->wide_fixed_match ? NewGUCNestLevel() : 0;
	if (state)
		gql_push_evaluation(state, &evaluation);
	PG_TRY();
	{
		if (guc_level != 0)
			set_config_option("jit", "off", PGC_USERSET, PGC_S_SESSION,
							  GUC_ACTION_SAVE, true, ERROR, false);
		if (fragment->read_batches != NIL)
			hit = run_batched_exists(fragment, values, nulls);
		else
		{
			/* Keep captured values out of constant folding and use the caller's snapshot. */
			if (*stmt == NULL)
				*stmt = SPI_prepare_cursor(fragment->sql, fragment->nargs, fragment->types, CURSOR_OPT_GENERIC_PLAN);
			if (*stmt == NULL || SPI_execute_plan(*stmt, values, nulls, true, 0) != SPI_OK_SELECT ||
				SPI_processed != 1)
				elog(ERROR, "could not evaluate GQL EXISTS probe");
			hit = DatumGetBool(SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull));
			if (isnull)
				elog(ERROR, "unexpected null GQL EXISTS result");
			SPI_freetuptable(SPI_tuptable);
		}
		if (state && !gql_pop_frame(state, &evaluation, true))
			elog(ERROR, "unexpected GQL result evaluation context");
	}
	PG_FINALLY();
	{
		/* A nonlocal error can skip the pop. Restore the known parent
		 * without reading a frame modified after setjmp. */
		if (state)
			gql_restore_evaluation(state, parent);
		if (guc_level != 0)
			AtEOXact_GUC(true, guc_level);
	}
	PG_END_TRY();
	/* SPI leaves the current context in its procedure, not the scalar evaluator. */
	MemoryContextSwitchTo(caller);
	pfree(values);
	pfree(nulls);
	return hit;
}

static void
deform_exists_capture(const GqlExistsFragment *fragment, HeapTupleHeader header,
					  Datum **fields, bool **missing)
{
	TupleDesc	desc = lookup_rowtype_tupdesc(HeapTupleHeaderGetTypeId(header), HeapTupleHeaderGetTypMod(header));
	HeapTupleData tuple = {.t_len = HeapTupleHeaderGetDatumLength(header), .t_data = header};
	int			width = gql_capture_width(fragment);

	if (!width || desc->natts != width || TupleDescAttr(desc, 0)->attisdropped ||
		TupleDescAttr(desc, 0)->atttypid != INT4OID)
		elog(ERROR, "unexpected GQL EXISTS input shape");
	for (int i = 1; i < desc->natts; i++)
		if (TupleDescAttr(desc, i)->attisdropped ||
			TupleDescAttr(desc, i)->atttypid != fragment->types[gql_capture_arg(fragment, i)])
			elog(ERROR, "unexpected GQL EXISTS input type");
	*fields = palloc_array(Datum, desc->natts);
	*missing = palloc_array(bool, desc->natts);
	heap_deform_tuple(&tuple, desc, *fields, *missing);
	ReleaseTupleDesc(desc);
}

static bool
run_bound_exists(const GqlExistsFragment *fragment, HeapTupleHeader header, SPIPlanPtr *stmt)
{
	Datum	   *fields;
	bool	   *missing;
	bool		hit;

	deform_exists_capture(fragment, header, &fields, &missing);
	hit = gql_run_exists_values(fragment, fields, missing, stmt);
	pfree(fields);
	pfree(missing);
	return hit;
}

Datum
pg_gql_run_exists_probe(PG_FUNCTION_ARGS)
{
	const GqlQueryPlan *owner = request_dispatch_plan();
	bytea	   *token = PG_GETARG_BYTEA_PP(0);
	int			batch = PG_GETARG_INT32(1);
	int			probe = PG_GETARG_INT32(2);
	const List *fragments;
	SPIPlanPtr	stmt = NULL;
	bool		hit;

	/* Only the executing invoker can use the registered, extension-generated SQL. */
	if (VARSIZE_ANY_EXHDR(token) != GQL_DISPATCH_TOKEN_SIZE ||
		!matches_request_dispatch(owner, VARDATA_ANY(token)) ||
		batch <= 0 || batch > list_length(owner->exists_batches))
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("no matching GQL EXISTS probe is active")));
	fragments = list_nth(owner->exists_batches, batch - 1);
	if (probe <= 0 || probe > list_length(fragments))
		elog(ERROR, "invalid GQL EXISTS probe index");
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL EXISTS");
	hit = run_bound_exists(list_nth(fragments, probe - 1), PG_GETARG_HEAPTUPLEHEADER(3), &stmt);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not finish SPI for GQL EXISTS");
	PG_RETURN_BOOL(hit);
}

Datum
pg_gql_run_initial_page_batches(PG_FUNCTION_ARGS)
{
	const GqlQueryPlan *owner = request_dispatch_plan();
	bytea	   *token = PG_GETARG_BYTEA_PP(0);
	int			batch = PG_GETARG_INT32(1);
	const List *fragments;
	ListCell   *cell;
	Datum	   *fields;
	bool	   *missing;
	bool		survived;

	if (VARSIZE_ANY_EXHDR(token) != GQL_DISPATCH_TOKEN_SIZE ||
		!matches_request_dispatch(owner, VARDATA_ANY(token)) ||
		batch <= 0 || batch > list_length(owner->initial_page_batches))
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("no matching GQL initial page batch is active")));
	fragments = list_nth(owner->initial_page_batches, batch - 1);
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL initial page batches");
	deform_exists_capture(linitial(fragments), PG_GETARG_HEAPTUPLEHEADER(2), &fields, &missing);
	if (missing[0])
		elog(ERROR, "unexpected GQL initial page seed");
	foreach(cell, fragments)
	{
		SPIPlanPtr	stmt = NULL;

		survived = gql_run_exists_values(lfirst(cell), fields, missing, &stmt);
		/* Even an empty seed can reach a paging clause with an invalid count. */
		fields[0] = Int32GetDatum(survived ? 1 : 0);
		if (SPI_freeplan(stmt) != 0)
			elog(ERROR, "could not free GQL initial page batch");
	}
	survived = DatumGetInt32(fields[0]) != 0;
	pfree(fields);
	pfree(missing);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not finish SPI for GQL initial page batches");
	PG_RETURN_BOOL(survived);
}

static void
execute_initial_page_batch(GqlQueryPlan *page)
{
	Portal		portal = NULL;

	if (page->wide_fixed_match)
	{
		portal = open_query_cursor(page, page->sql, 0, page->nargs);
		SPI_cursor_fetch(portal, true, 2);
	}
	else if (SPI_execute_with_args(page->sql, page->nargs, page->types, page->values,
								   page->nulls, true, 0) != SPI_OK_SELECT)
		elog(ERROR, "could not evaluate the initial GQL page");
	if (SPI_processed != (page->empty_initial_input ? 0 : 1))
		elog(ERROR, "unexpected GQL initial page row count");
	SPI_freetuptable(SPI_tuptable);
	if (portal != NULL)
		SPI_cursor_close(portal);
	if (page->nargs != 0)
	{
		pfree(page->types);
		pfree(page->values);
		pfree(page->nulls);
	}
	pfree(page->sql);
	pfree(page);
}

/* Each initial page batch owns a temporary dispatch plan. Keep a
 * completed batch's warning, but never publish a failed batch's
 * outcome or leave a pointer to its frame on the request stack. */
static void
execute_request_page_batch(GqlQueryPlan *page)
{
	GqlRequestState *state = &current_request->state;
	GqlExecutionFrame *parent = state->top;
	GqlExecutionFrame child;

	gql_push_frame(state, &child);
	gql_set_current_plan(state, page);
	PG_TRY();
	{
		execute_initial_page_batch(page);
		gql_finish_page(&child.outcome);
		if (!gql_pop_frame(state, &child, true))
			elog(ERROR, "unexpected GQL page context");
	}
	PG_CATCH();
	{
		/* The child may have been modified since setjmp. */
		gql_restore_evaluation(state, parent);
		PG_RE_THROW();
	}
	PG_END_TRY();
}

static void
execute_initial_page(GqlQueryPlan *page, bool session_request)
{
	while (page != NULL)
	{
		GqlQueryPlan *next = page->next_initial_page;

		if (session_request)
			execute_request_page_batch(page);
		else
			execute_initial_page_batch(page);
		page = next;
	}
}

static void
check_projected_desc(TupleDesc desc, const GqlQueryOutput *projection)
{
	if (projection == NULL)
		return;
	if (desc->natts != projection->desc->natts)
		elog(ERROR, "unexpected GQL result projection width");
	for (int i = 0; i < desc->natts; i++)
	{
		Oid			type = TupleDescAttr(projection->desc, i)->atttypid;

		if (OidIsValid(projection->casts[i]))
			type = bms_is_member(i, projection->float_casts) ? FLOAT8OID :
				bms_is_member(i, projection->frame_casts) ? gql_type_oid("property_scalar") : JSONBOID;
		if (TupleDescAttr(desc, i)->atttypid != type)
			elog(ERROR, "unexpected SQL carrier for GQL result column %d", i + 1);
	}
}

typedef struct GqlResultReceiver
{
	DestReceiver pub;
	GqlResultPage *page;
	bool		apply_window;
	GqlQueryOutput *projection;
	int			rows;
	bool		checked_desc;
} GqlResultReceiver;

static void
result_receiver_startup(DestReceiver *self, int operation pg_attribute_unused(), TupleDesc typeinfo)
{
	GqlResultReceiver *receiver = (GqlResultReceiver *) self;

	check_projected_desc(typeinfo, receiver->projection);
	receiver->checked_desc = true;
}

static bool
result_receiver_receive(TupleTableSlot *slot, DestReceiver *self)
{
	GqlResultReceiver *receiver = (GqlResultReceiver *) self;

	if (!receiver->checked_desc)
	{
		check_projected_desc(slot->tts_tupleDescriptor, receiver->projection);
		receiver->checked_desc = true;
	}
	if (!receiver->apply_window)
	{
		receiver->rows++;
		check_row_bound(receiver->rows, receiver->page);
	}
	if (!receiver->apply_window || accept_result_row(receiver->page))
	{
		if (receiver->projection != NULL)
		{
			GqlQueryOutput *projection = receiver->projection;
			int			columns = projection->desc->natts;
			HeapTuple	tuple;

			if (slot->tts_tupleDescriptor->natts != columns)
				elog(ERROR, "unexpected GQL result slot width");
			slot_getallattrs(slot);
			memcpy(projection->values, slot->tts_values, columns * sizeof(Datum));
			memcpy(projection->nulls, slot->tts_isnull, columns * sizeof(bool));
			tuple = form_projected_tuple(projection, projection->values, projection->nulls);
			tuplestore_puttuple(receiver->page->store, tuple);
			heap_freetuple(tuple);
		}
		else
			tuplestore_puttupleslot(receiver->page->store, slot);
	}
	return true;
}

static void
result_receiver_noop(DestReceiver *self pg_attribute_unused())
{
}

static ParamListInfo
make_spi_params(const GqlQueryPlan *plan, int first, int count)
{
	ParamListInfo parameters;

	if (count <= 0)
		return NULL;
	parameters = makeParamList(count);
	for (int i = 0; i < count; i++)
	{
		parameters->params[i].value = plan->values[first + i];
		parameters->params[i].isnull = plan->nulls[first + i] == 'n';
		parameters->params[i].pflags = PARAM_FLAG_CONST;
		parameters->params[i].ptype = plan->types[first + i];
	}
	return parameters;
}

static void
stream_result_rows(GqlQueryPlan *plan, const char *sql, int first, int count,
				   GqlResultPage *page, bool apply_window, GqlQueryOutput *projection)
{
	GqlResultReceiver receiver = {
		.pub = {
			.receiveSlot = result_receiver_receive,
			.rStartup = result_receiver_startup,
			.rShutdown = result_receiver_noop,
			.rDestroy = result_receiver_noop,
			.mydest = DestTuplestore
		},
		.page = page,
		.apply_window = apply_window,
		.projection = projection
	};
	SPIExecuteOptions options = {
		.params = make_spi_params(plan, first, count),
		.read_only = true,
		.allow_nonatomic = false,
		.must_return_tuples = true,
		.tcount = 0,
		.dest = &receiver.pub,
		.owner = CurrentResourceOwner
	};
	SPIPlanPtr	cached = get_cached_spi_plan(plan, sql, first, count);
	int			guc_level = plan->wide_fixed_match ? NewGUCNestLevel() : 0;
	volatile int rc = 0;

	PG_TRY();
	{
		if (guc_level != 0)
			set_config_option("jit", "off", PGC_USERSET, PGC_S_SESSION,
							  GUC_ACTION_SAVE, true, ERROR, false);
		if (cached != NULL)
			rc = SPI_execute_plan_extended(cached, &options);
		else
			rc = SPI_execute_extended(sql, &options);
	}
	PG_FINALLY();
	{
		if (guc_level != 0)
			AtEOXact_GUC(true, guc_level);
	}
	PG_END_TRY();
	if (rc != SPI_OK_SELECT)
		elog(ERROR, "could not execute GQL read query");
}

#define GQL_DIRECT_COUNT_MAX_ID (16 * 1024 * 1024)

#include "fixed_count_labels.h"

static uint16
match_fixed_count_labels(Datum labels_datum, const char *const *req_labels,
						 const Size *req_lens, int nreq)
{
	struct varlena *raw = (struct varlena *) DatumGetPointer(labels_datum);
	ArrayType  *array = VARATT_IS_EXTENDED(raw) ? DatumGetArrayTypeP(labels_datum) : (ArrayType *) raw;
	int			ndim = ARR_NDIM(array);
	uint16		mask = 0;

	if (ndim > 0)
	{
		int			nelems = ArrayGetNItems(ndim, ARR_DIMS(array));
		bool		use_fallback = ARR_HASNULL(array);

		if (!use_fallback)
		{
			const char *ptr = ARR_DATA_PTR(array);

			for (int i = 0; i < nelems; i++)
			{
				const struct varlena *el = (const struct varlena *) ptr;
				Size		el_len;
				const char *el_data;

				if (VARATT_IS_COMPRESSED(el))
				{
					use_fallback = true;
					break;
				}
				el_len = VARSIZE_ANY_EXHDR(el);
				el_data = VARDATA_ANY(el);
				for (int k = 0; k < nreq; k++)
					if (el_len == req_lens[k] &&
						(el_len == 0 || memcmp(el_data, req_labels[k], el_len) == 0))
						mask |= (uint16) (1u << (k + 1));
				ptr = att_addlength_pointer(ptr, -1, ptr);
				ptr = (const char *) att_align_nominal(ptr, TYPALIGN_INT);
			}
		}
		if (use_fallback)
		{
			Datum	   *elems;
			bool	   *nulls;

			mask = 0;
			deconstruct_array_builtin(array, TEXTOID, &elems, &nulls, &nelems);
			for (int i = 0; i < nelems; i++)
			{
				const text *item;
				Size		el_len;
				const char *el_data;

				if (nulls[i])
					continue;
				item = DatumGetTextPP(elems[i]);
				el_len = VARSIZE_ANY_EXHDR(item);
				el_data = VARDATA_ANY(item);
				for (int k = 0; k < nreq; k++)
					if (el_len == req_lens[k] &&
						(el_len == 0 || memcmp(el_data, req_labels[k], el_len) == 0))
						mask |= (uint16) (1u << (k + 1));
			}
			pfree(elems);
			pfree(nulls);
		}
	}
	if ((Pointer) array != (Pointer) raw)
		pfree(array);
	return mask;
}

static bool
match_record_labels_bytes(const GqlRecordBytes *labels, const char *const *req_labels,
						  const Size *req_lens, int nreq, uint16 *mask_out)
{
	int32		ndim;
	int32		dataoffset;
	int32		nelems;
	Size		off = 20;
	uint16		mask = 0;

	if (VARATT_IS_EXTERNAL(labels->datum) || VARATT_IS_COMPRESSED(labels->datum) ||
		labels->size < 12)
		return false;
	memcpy(&ndim, labels->data, sizeof(int32));
	memcpy(&dataoffset, labels->data + 4, sizeof(int32));
	if (ndim == 0)
	{
		*mask_out = 0;
		return true;
	}
	if (ndim != 1 || dataoffset != 0 || labels->size < 20)
		return false;
	memcpy(&nelems, labels->data + 12, sizeof(int32));
	if (nelems <= 0)
	{
		*mask_out = 0;
		return true;
	}
	for (int32 i = 0; i < nelems; i++)
	{
		const char *elem;
		const char *el_data;
		Size		el_len;
		Size		el_total;

		if (off >= labels->size)
			return false;
		elem = labels->data + off;
		if (VARATT_IS_1B_E(elem))
			return false;
		if (VARATT_IS_1B(elem))
		{
			el_total = VARSIZE_1B(elem);
			if (el_total < VARHDRSZ_SHORT || off + el_total > labels->size)
				return false;
			el_data = elem + VARHDRSZ_SHORT;
			el_len = el_total - VARHDRSZ_SHORT;
		}
		else
		{
			varattrib_4b word;

			if (labels->size - off < VARHDRSZ)
				return false;
			memcpy(&word, elem, VARHDRSZ);
			if (!VARATT_IS_4B_U(&word))
				return false;
			el_total = VARSIZE_4B(&word);
			if (el_total < VARHDRSZ || off + el_total > labels->size)
				return false;
			el_data = elem + VARHDRSZ;
			el_len = el_total - VARHDRSZ;
		}
		for (int k = 0; k < nreq; k++)
			if (el_len == req_lens[k] &&
				(el_len == 0 || memcmp(el_data, req_labels[k], el_len) == 0))
			{
				mask |= (uint16) (1u << (k + 1));
				break;
			}
		off = TYPEALIGN(sizeof(int32), off + el_total);
	}
	*mask_out = mask;
	return true;
}

#include "fast_native_edge.h"
#include "fast_native_node.h"

static inline bool
read_edge_scan_label(TupleTableSlot *slot, GqlRecordView *view, bool *has_view,
					 const char **label_ptr, Size *label_len,
					 struct varlena **raw_out, struct varlena **detoasted_out)
{
	Datum		label_datum;
	bool		isnull = false;
	struct varlena *raw_label;
	struct varlena *detoasted;

	if (gql_native_slot_record_view(slot, view) &&
		!VARATT_IS_EXTERNAL(view->label.datum) &&
		!VARATT_IS_COMPRESSED(view->label.datum))
	{
		*has_view = true;
		*label_ptr = view->label.data;
		*label_len = view->label.size;
		*raw_out = NULL;
		*detoasted_out = NULL;
		return true;
	}
	*has_view = false;
	label_datum = slot_getattr(slot, 4, &isnull);
	if (isnull)
		return false;
	raw_label = (struct varlena *) DatumGetPointer(label_datum);
	detoasted = VARATT_IS_EXTENDED(raw_label) ? pg_detoast_datum_packed(raw_label) : raw_label;
	*label_ptr = VARDATA_ANY(detoasted);
	*label_len = VARSIZE_ANY_EXHDR(detoasted);
	*raw_out = raw_label;
	*detoasted_out = detoasted;
	return true;
}

#include "fixed_count_groups.h"

typedef struct GqlClosePairBucket
{
	uint64		key;
	uint32		count;
} GqlClosePairBucket;

static inline void
add_close_pair_bucket(GqlClosePairBucket **buckets_ptr, uint32 *cap_ptr, uint32 *nkeys_ptr,
					  uint32 lo, uint32 hi)
{
	uint64		key = ((uint64) lo << 32) | (uint64) hi;
	uint32		cap = *cap_ptr;
	uint32		mask;
	GqlClosePairBucket *buckets = *buckets_ptr;
	uint64		h;
	uint32		idx;

	if ((*nkeys_ptr + 1) * 2 >= cap)
	{
		uint32		new_cap = cap * 2;
		uint32		new_mask = new_cap - 1;
		GqlClosePairBucket *new_buckets = palloc0_array(GqlClosePairBucket, new_cap);

		for (uint32 i = 0; i < cap; i++)
		{
			if (buckets[i].key != 0)
			{
				uint64		nh = buckets[i].key * UINT64CONST(0x9e3779b97f4a7c15);
				uint32		nidx = (uint32) ((nh ^ (nh >> 32)) & new_mask);

				while (new_buckets[nidx].key != 0)
					nidx = (nidx + 1) & new_mask;
				new_buckets[nidx] = buckets[i];
			}
		}
		pfree(buckets);
		buckets = new_buckets;
		cap = new_cap;
		*buckets_ptr = buckets;
		*cap_ptr = cap;
	}
	mask = cap - 1;
	h = key * UINT64CONST(0x9e3779b97f4a7c15);
	idx = (uint32) ((h ^ (h >> 32)) & mask);
	while (buckets[idx].key != 0 && buckets[idx].key != key)
		idx = (idx + 1) & mask;
	if (buckets[idx].key == 0)
	{
		buckets[idx].key = key;
		buckets[idx].count = 1;
		(*nkeys_ptr)++;
	}
	else
		buckets[idx].count++;
}

static inline uint32
lookup_close_pair_bucket(const GqlClosePairBucket *buckets, uint32 mask, uint32 lo, uint32 hi)
{
	uint64		key = ((uint64) lo << 32) | (uint64) hi;
	uint64		h = key * UINT64CONST(0x9e3779b97f4a7c15);
	uint32		idx = (uint32) ((h ^ (h >> 32)) & mask);

	while (buckets[idx].key != 0)
	{
		if (buckets[idx].key == key)
			return buckets[idx].count;
		idx = (idx + 1) & mask;
	}
	return 0;
}

static void
fixed_count_range_error(const GqlQueryPlan *plan)
{
	ereport(ERROR,
			(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
			 errmsg("bigint out of range"),
			 plan->request_semantics ? gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE) : 0));
}

static bool
execute_fixed_count(GqlQueryPlan *plan, GqlQueryOutput *output)
{
	/*
	 * Execute a specialized fixed-pattern COUNT(*) or grouped count plan
	 * directly over the graph's node and edge storage tables and in-memory
	 * adjacency structures without materializing intermediate SQL join rows.
	 *
	 * Execution proceeds in five stages:
	 * 1. Open the graph's node and edge backing relations under the active
	 *    MVCC snapshot and verify that runtime conditions (such as RLS
	 *    policies or unsupported dynamic predicates) allow direct scanning.
	 * 2. Populate compact dense node ID maps, label bitsets, and extracted
	 *    scalar property columns for all live vertices that satisfy the
	 *    per-node label and property filters.
	 * 3. Scan the edge relation (or compressed adjacency chunks when
	 *    available) to build forward and reverse CSR-style degree and
	 *    neighbor arrays filtered by edge label, direction, and endpoint
	 *    constraints.
	 * 4. Evaluate the pattern topology:
	 *    - Single-node and single-edge degree-sum aggregations
	 *    - Two-hop and multi-hop chain/star products via degree multiplication
	 *      or two-stage neighbor intersection
	 *    - Triangle and 4-cycle motifs using degree-ordered forward
	 *      orientation and bitset/stamp mark arrays
	 *    - Semi-join (EXISTS / NOT EXISTS) and anti-join degree filters
	 *    - Grouped counts (GROUP BY node/edge key or scalar property) with
	 *      optional HAVING, ORDER BY, OFFSET, and LIMIT clauses
	 * 5. Emit the final count or grouped count tuples directly to the
	 *    destination receiver and release the temporary counting context.
	 *
	 * All intermediate degree tables, CSR arrays, and hash buckets are
	 * allocated inside a dedicated temporary MemoryContext (`count_context`)
	 * that is reset and deleted before returning to the caller.
	 *
	 * Overflow checks are enforced on 128-bit accumulators before casting
	 * the final result to a signed 64-bit GQL integer datum.
	 *
	 * Supported direct-count topologies and optimizations:
	 * - Unfiltered or label/property-filtered single-node and single-edge counts
	 * - Star topologies with up to GQL_QUERY_MAX_EDGE_TERMS incident spokes
	 * - Directed and undirected chains using forward/backward degree propagation
	 * - Closed 3-cycles (triangles) and 4-cycles with degree-ordered adjacency
	 * - Semi-join (EXISTS) and anti-join (NOT EXISTS) degree-presence masks
	 * - Grouped counts by vertex id, edge id, or extracted scalar property key
	 * - Native compressed adjacency chunk fast paths when no edge row predicate
	 *   or per-edge property projection is required.
	 */
	const GqlFixedCountPlan *fc = plan->fixed_count;
	Snapshot	snapshot;
	MemoryContext caller_context;
	MemoryContext count_context;
	Relation	nodes_rel;
	Relation	edges_rel;
	TableScanDesc scan;
	TupleTableSlot *slot;
	const char *req_labels[GQL_QUERY_MAX_EDGE_TERMS + 1];
	Size		req_lens[GQL_QUERY_MAX_EDGE_TERMS + 1];
	int			nreq_labels = 0;
	uint16		spoke_leaf_bit[GQL_QUERY_MAX_EDGE_TERMS] = {0};
	Size		spoke_edge_len[GQL_QUERY_MAX_EDGE_TERMS] = {0};
	uint16		chain_node_bit[GQL_QUERY_MAX_EDGE_TERMS + 1] = {0};
	Size		chain_edge_len[GQL_QUERY_MAX_EDGE_TERMS] = {0};
	uint16		leaf_bit = 0;
	uint16		left_inner_bit = 0;
	uint16		right_inner_bit = 0;
	uint16		anchor_bit = 0;
	uint16		joint_bit = 0;
	uint16		key_bit = 0;
	Size		key_prop_len = 0;
	uint16	   *node_mask;
	uint32	   *key_slot = NULL;
	int64	   *key_values = NULL;
	uint32		nkey_vals = 0;
	uint32		key_val_cap = 1024;
	int64		mask_cap;
	int64		max_node_id = 0;
	bool		overflow_id = false;
	int128		sum = 0;
	int64		total;
	Datum		value;
	bool		isnull = false;
	HeapTuple	tuple;

	if (fc == NULL || output->cast_context != NULL ||
		(plan->apply_result_window && fc->kind != GQL_FIXED_COUNT_LEAF) ||
		plan->window.offset_error != GQL_PAGE_COUNT_OK ||
		plan->window.limit_error != GQL_PAGE_COUNT_OK)
		return false;
	if (fc->kind == GQL_FIXED_COUNT_LEAF)
	{
		if (output->desc->natts != 3 ||
			TupleDescAttr(output->desc, 0)->atttypid != INT8OID ||
			TupleDescAttr(output->desc, 1)->atttypid != INT8OID ||
			TupleDescAttr(output->desc, 2)->atttypid != INT8OID)
			return false;
	}
	else if (output->desc->natts != 1 ||
			 TupleDescAttr(output->desc, 0)->atttypid != INT8OID)
		return false;

	if (fc->kind == GQL_FIXED_COUNT_STAR)
	{
		for (int i = 0; i < fc->nspokes; i++)
		{
			spoke_edge_len[i] = strlen(fc->spokes[i].edge_label);
			spoke_leaf_bit[i] = register_fixed_count_label(fc->spokes[i].leaf_label,
														   req_labels, req_lens, &nreq_labels);
		}
	}
	else if (fc->kind == GQL_FIXED_COUNT_CHAIN)
	{
		for (int i = 0; i <= fc->chain_nedges; i++)
			chain_node_bit[i] = register_fixed_count_label(fc->chain_node_labels[i],
														   req_labels, req_lens, &nreq_labels);
		for (int i = 0; i < fc->chain_nedges; i++)
			chain_edge_len[i] = strlen(fc->chain_edge_labels[i]);
	}
	else if (fc->kind == GQL_FIXED_COUNT_LEAF)
	{
		leaf_bit = register_fixed_count_label(fc->leaf_node_label,
											  req_labels, req_lens, &nreq_labels);
		anchor_bit = register_fixed_count_label(fc->anchor_node_label,
												req_labels, req_lens, &nreq_labels);
		if (fc->leaf_nedges == 3)
			joint_bit = register_fixed_count_label(fc->joint_node_label,
												   req_labels, req_lens, &nreq_labels);
		key_bit = register_fixed_count_label(fc->key_node_label,
											 req_labels, req_lens, &nreq_labels);
		key_prop_len = strlen(fc->key_property);
	}
	else
	{
		leaf_bit = register_fixed_count_label(fc->leaf_node_label,
											  req_labels, req_lens, &nreq_labels);
		left_inner_bit = register_fixed_count_label(fc->left_inner_label,
													req_labels, req_lens, &nreq_labels);
		right_inner_bit = register_fixed_count_label(fc->right_inner_label,
													 req_labels, req_lens, &nreq_labels);
	}

	snapshot = ActiveSnapshotSet() ? GetActiveSnapshot() : GetTransactionSnapshot();
	nodes_rel = table_open(fc->nodes_oid, AccessShareLock);
	edges_rel = table_open(fc->edges_oid, AccessShareLock);
	if (RelationGetNumberOfAttributes(nodes_rel) < 3 ||
		RelationGetNumberOfAttributes(edges_rel) < 4)
	{
		table_close(edges_rel, AccessShareLock);
		table_close(nodes_rel, AccessShareLock);
		return false;
	}

	caller_context = CurrentMemoryContext;
	count_context = AllocSetContextCreate(caller_context, "GQL fixed count",
										  ALLOCSET_DEFAULT_SIZES);
	MemoryContextSwitchTo(count_context);
	{
		GqlRlsFilter nodes_rls = {0};
		GqlRlsFilter edges_rls = {0};

		gql_open_rls_filter(nodes_rel, &nodes_rls);
		gql_open_rls_filter(edges_rel, &edges_rls);
		if (nodes_rls.active || edges_rls.active)
			elog(DEBUG2, "GQL executed native RLS fixed count");

	mask_cap = Max((int64) nodes_rel->rd_rel->reltuples + 1024, (int64) 65536);
	if (mask_cap > GQL_DIRECT_COUNT_MAX_ID + 1)
		mask_cap = GQL_DIRECT_COUNT_MAX_ID + 1;
	node_mask = palloc0_array(uint16, mask_cap);
	if (fc->kind == GQL_FIXED_COUNT_LEAF)
	{
		key_slot = palloc0_array(uint32, mask_cap);
		key_values = palloc_array(int64, key_val_cap);
	}

	slot = table_slot_create(nodes_rel, NULL);
	scan = gql_table_beginscan(nodes_rel, snapshot, 0, NULL);
	if (nodes_rel->rd_tableam == gql_GetHeapamTableAmRoutine() && !nodes_rls.active)
	{
		HeapTuple	ntup;
		uint32		ntick = 0;

		while ((ntup = gql_heap_getnext(scan, ForwardScanDirection)) != NULL)
		{
			GqlRecordBytes lbytes;
			bool		fast_hdr;
			int64		id;
			uint16		mask = 0x01;

			if ((++ntick & 4095) == 0)
				CHECK_FOR_INTERRUPTS();
			fast_hdr = fast_native_node_header(ntup, &id, &lbytes);
			if (!fast_hdr)
			{
				gql_StoreHeapTuple(ntup, slot, false);
				id = DatumGetInt64(slot_getattr(slot, 1, &isnull));
				if (isnull)
					continue;
			}
			if (id <= 0 || id > GQL_DIRECT_COUNT_MAX_ID)
			{
				overflow_id = true;
				break;
			}
			if (id >= mask_cap)
			{
				int64		new_cap = Min(Max(id + 1, mask_cap * 2), (int64) GQL_DIRECT_COUNT_MAX_ID + 1);

				node_mask = repalloc0_array(node_mask, uint16, mask_cap, new_cap);
				if (key_slot != NULL)
					key_slot = repalloc0_array(key_slot, uint32, mask_cap, new_cap);
				mask_cap = new_cap;
			}
			if (nreq_labels > 0)
			{
				uint16		label_mask = 0;

				if (fast_hdr &&
					match_record_labels_bytes(&lbytes, req_labels, req_lens,
											  nreq_labels, &label_mask))
					mask |= label_mask;
				else
				{
					Datum		labels_datum;

					if (fast_hdr)
						gql_StoreHeapTuple(ntup, slot, false);
					labels_datum = slot_getattr(slot, 3, &isnull);
					if (!isnull)
						mask |= match_fixed_count_labels(labels_datum, req_labels, req_lens, nreq_labels);
				}
			}
			if (key_slot != NULL && (mask & key_bit) != 0)
			{
				Datum		prop_datum;

				gql_StoreHeapTuple(ntup, slot, false);
				prop_datum = slot_getattr(slot, 2, &isnull);
				if (!isnull)
				{
					if (TupleDescAttr(RelationGetDescr(nodes_rel), 1)->atttypid != JSONBOID)
					{
						bytea	   *prop_map = DatumGetByteaPP(prop_datum);
						Size		val_size = 0;
						const char *val_bytes;

						if (VARSIZE_ANY_EXHDR(prop_map) > GQL_MAX_STRING_CHARS)
						{
							if ((Pointer) prop_map != DatumGetPointer(prop_datum))
								pfree(prop_map);
							overflow_id = true;
							break;
						}
						val_bytes = gql_property_scalar_by_name_view(prop_map, fc->key_property,
																	 key_prop_len, &val_size);
						if (val_bytes != NULL)
						{
							GqlPropertyScalar scalar;
							int64		val = 0;

							if (!gql_property_scalar_view(val_bytes, val_size, &scalar))
							{
								if ((Pointer) prop_map != DatumGetPointer(prop_datum))
									pfree(prop_map);
								overflow_id = true;
								break;
							}
							if (scalar.kind == GQL_PROPERTY_INT)
								val = scalar.value.integer;
							else if (scalar.kind == GQL_PROPERTY_EXACT)
							{
								Numeric		num = gql_exact_scalar_numeric(&scalar);
								bool		num_overflow = false;

								if (numeric_is_nan(num) || numeric_is_inf(num) ||
									DatumGetInt32(DirectFunctionCall1(numeric_min_scale,
																	  NumericGetDatum(num))) != 0)
								{
									pfree(num);
									if ((Pointer) prop_map != DatumGetPointer(prop_datum))
										pfree(prop_map);
									overflow_id = true;
									break;
								}
								val = numeric_int8_opt_error(num, &num_overflow);
								pfree(num);
								if (num_overflow)
								{
									if ((Pointer) prop_map != DatumGetPointer(prop_datum))
										pfree(prop_map);
									overflow_id = true;
									break;
								}
							}
							else
							{
								if ((Pointer) prop_map != DatumGetPointer(prop_datum))
									pfree(prop_map);
								overflow_id = true;
								break;
							}
							if (nkey_vals == key_val_cap)
							{
								key_val_cap *= 2;
								key_values = (int64 *) repalloc_huge(key_values,
																	 (Size) key_val_cap * sizeof(int64));
							}
							key_values[nkey_vals++] = val;
							key_slot[id] = nkey_vals;
						}
						if ((Pointer) prop_map != DatumGetPointer(prop_datum))
							pfree(prop_map);
					}
					else
					{
						Jsonb	   *jb = DatumGetJsonbP(prop_datum);
						JsonbValue	jbv;

						if (VARSIZE_ANY_EXHDR(jb) > GQL_MAX_STRING_CHARS)
						{
							if ((Pointer) jb != DatumGetPointer(prop_datum))
								pfree(jb);
							overflow_id = true;
							break;
						}
						if (getKeyJsonValueFromContainer(&jb->root, fc->key_property,
														 (int) key_prop_len, &jbv))
						{
							if (jbv.type == jbvNumeric)
							{
								Numeric		num = jbv.val.numeric;
								bool		num_overflow = false;
								int64		val;

								if (numeric_is_nan(num) || numeric_is_inf(num) ||
									DatumGetInt32(DirectFunctionCall1(numeric_min_scale,
																	  NumericGetDatum(num))) != 0)
								{
									if ((Pointer) jb != DatumGetPointer(prop_datum))
										pfree(jb);
									overflow_id = true;
									break;
								}
								val = numeric_int8_opt_error(num, &num_overflow);
								if (num_overflow)
								{
									if ((Pointer) jb != DatumGetPointer(prop_datum))
										pfree(jb);
									overflow_id = true;
									break;
								}
								if (nkey_vals == key_val_cap)
								{
									key_val_cap *= 2;
									key_values = (int64 *) repalloc_huge(key_values,
																		 (Size) key_val_cap * sizeof(int64));
								}
								key_values[nkey_vals++] = val;
								key_slot[id] = nkey_vals;
							}
							else if (jbv.type != jbvNull)
							{
								if ((Pointer) jb != DatumGetPointer(prop_datum))
									pfree(jb);
								overflow_id = true;
								break;
							}
						}
						if ((Pointer) jb != DatumGetPointer(prop_datum))
							pfree(jb);
					}
				}
			}
			node_mask[id] = mask;
			if (id > max_node_id)
				max_node_id = id;
		}
	}
	else while (table_scan_getnextslot(scan, ForwardScanDirection, slot))
	{
		GqlRecordView view;
		bool		has_view;
		int64		id;
		uint16		mask = 0x01;

		CHECK_FOR_INTERRUPTS();
		if (nodes_rls.active && !gql_eval_rls_slot(&nodes_rls, slot))
			continue;
		has_view = gql_native_slot_record_view(slot, &view);
		if (has_view)
			id = view.id;
		else
		{
			id = DatumGetInt64(slot_getattr(slot, 1, &isnull));
			if (isnull)
				continue;
		}
		if (id <= 0 || id > GQL_DIRECT_COUNT_MAX_ID)
		{
			overflow_id = true;
			break;
		}
		if (id >= mask_cap)
		{
			int64		new_cap = Min(Max(id + 1, mask_cap * 2), (int64) GQL_DIRECT_COUNT_MAX_ID + 1);

			node_mask = repalloc0_array(node_mask, uint16, mask_cap, new_cap);
			if (key_slot != NULL)
				key_slot = repalloc0_array(key_slot, uint32, mask_cap, new_cap);
			mask_cap = new_cap;
		}
		if (nreq_labels > 0)
		{
			uint16		label_mask = 0;

			if (has_view &&
				match_record_labels_bytes(&view.labels, req_labels, req_lens,
										  nreq_labels, &label_mask))
				mask |= label_mask;
			else
			{
				Datum		labels_datum = slot_getattr(slot, 3, &isnull);

				if (!isnull)
					mask |= match_fixed_count_labels(labels_datum, req_labels, req_lens, nreq_labels);
			}
		}
		if (key_slot != NULL && (mask & key_bit) != 0)
		{
			Datum		prop_datum = slot_getattr(slot, 2, &isnull);

			if (!isnull)
			{
				if (TupleDescAttr(RelationGetDescr(nodes_rel), 1)->atttypid != JSONBOID)
				{
					bytea	   *prop_map = DatumGetByteaPP(prop_datum);
					Size		val_size = 0;
					const char *val_bytes;

					if (VARSIZE_ANY_EXHDR(prop_map) > GQL_MAX_STRING_CHARS)
					{
						if ((Pointer) prop_map != DatumGetPointer(prop_datum))
							pfree(prop_map);
						overflow_id = true;
						break;
					}
					val_bytes = gql_property_scalar_by_name_view(prop_map, fc->key_property,
																 key_prop_len, &val_size);
					if (val_bytes != NULL)
					{
						GqlPropertyScalar scalar;
						int64		val = 0;

						if (!gql_property_scalar_view(val_bytes, val_size, &scalar))
						{
							if ((Pointer) prop_map != DatumGetPointer(prop_datum))
								pfree(prop_map);
							overflow_id = true;
							break;
						}
						if (scalar.kind == GQL_PROPERTY_INT)
							val = scalar.value.integer;
						else if (scalar.kind == GQL_PROPERTY_EXACT)
						{
							Numeric		num = gql_exact_scalar_numeric(&scalar);
							bool		num_overflow = false;

							if (numeric_is_nan(num) || numeric_is_inf(num) ||
								DatumGetInt32(DirectFunctionCall1(numeric_min_scale,
																  NumericGetDatum(num))) != 0)
							{
								pfree(num);
								if ((Pointer) prop_map != DatumGetPointer(prop_datum))
									pfree(prop_map);
								overflow_id = true;
								break;
							}
							val = numeric_int8_opt_error(num, &num_overflow);
							pfree(num);
							if (num_overflow)
							{
								if ((Pointer) prop_map != DatumGetPointer(prop_datum))
									pfree(prop_map);
								overflow_id = true;
								break;
							}
						}
						else
						{
							if ((Pointer) prop_map != DatumGetPointer(prop_datum))
								pfree(prop_map);
							overflow_id = true;
							break;
						}
						if (nkey_vals == key_val_cap)
						{
							key_val_cap *= 2;
							key_values = (int64 *) repalloc_huge(key_values,
																 (Size) key_val_cap * sizeof(int64));
						}
						key_values[nkey_vals++] = val;
						key_slot[id] = nkey_vals;
					}
					if ((Pointer) prop_map != DatumGetPointer(prop_datum))
						pfree(prop_map);
				}
				else
				{
					Jsonb	   *jb = DatumGetJsonbP(prop_datum);
					JsonbValue	jbv;

					if (VARSIZE_ANY_EXHDR(jb) > GQL_MAX_STRING_CHARS)
					{
						if ((Pointer) jb != DatumGetPointer(prop_datum))
							pfree(jb);
						overflow_id = true;
						break;
					}
					if (getKeyJsonValueFromContainer(&jb->root, fc->key_property,
													 (int) key_prop_len, &jbv))
					{
						if (jbv.type == jbvNumeric)
						{
							Numeric		num = jbv.val.numeric;
							bool		num_overflow = false;
							int64		val;

							if (numeric_is_nan(num) || numeric_is_inf(num) ||
								DatumGetInt32(DirectFunctionCall1(numeric_min_scale,
																  NumericGetDatum(num))) != 0)
							{
								if ((Pointer) jb != DatumGetPointer(prop_datum))
									pfree(jb);
								overflow_id = true;
								break;
							}
							val = numeric_int8_opt_error(num, &num_overflow);
							if (num_overflow)
							{
								if ((Pointer) jb != DatumGetPointer(prop_datum))
									pfree(jb);
								overflow_id = true;
								break;
							}
							if (nkey_vals == key_val_cap)
							{
								key_val_cap *= 2;
								key_values = (int64 *) repalloc_huge(key_values,
																	 (Size) key_val_cap * sizeof(int64));
							}
							key_values[nkey_vals++] = val;
							key_slot[id] = nkey_vals;
						}
						else if (jbv.type != jbvNull)
						{
							if ((Pointer) jb != DatumGetPointer(prop_datum))
								pfree(jb);
							overflow_id = true;
							break;
						}
					}
					if ((Pointer) jb != DatumGetPointer(prop_datum))
						pfree(jb);
				}
			}
		}
		node_mask[id] = mask;
		if (id > max_node_id)
			max_node_id = id;
	}
	table_endscan(scan);
	ExecDropSingleTupleTableSlot(slot);

	if (overflow_id)
	{
		gql_close_rls_filter(&edges_rls);
		gql_close_rls_filter(&nodes_rls);
		table_close(edges_rel, AccessShareLock);
		table_close(nodes_rel, AccessShareLock);
		MemoryContextSwitchTo(caller_context);
		MemoryContextDelete(count_context);
		return false;
	}

	if (fc->kind == GQL_FIXED_COUNT_LEAF)
	{
		GqlLeafGroupResult *groups = NULL;
		uint32		ngroups = 0;

		if (max_node_id > 0)
		{
			Size		leaf_edge_len = strlen(fc->leaf_edge_label);
			Size		mid_edge_len = fc->leaf_nedges == 3 ? strlen(fc->middle_edge_label) : 0;
			Size		key_edge_len = strlen(fc->key_edge_label);
			uint32	   *leaf_deg = palloc0_array(uint32, max_node_id + 1);
			uint32		pair_cap = 4096;
			uint32		npairs = 0;
			int32	   *pair_anchor = palloc_array(int32, pair_cap);
			int32	   *pair_other = palloc_array(int32, pair_cap);
			uint32		key_edge_cap = fc->leaf_nedges == 3 ? 4096 : 0;
			uint32		nkey_edges = 0;
			int32	   *key_edge_joint = fc->leaf_nedges == 3 ? palloc_array(int32, key_edge_cap) : NULL;
			int32	   *key_edge_node = fc->leaf_nedges == 3 ? palloc_array(int32, key_edge_cap) : NULL;
			uint32		item_cap = 4096;
			uint32		nitems = 0;
			GqlLeafAnchorItem *items;

			slot = table_slot_create(edges_rel, NULL);
			scan = gql_table_beginscan(edges_rel, snapshot, 0, NULL);
			if (edges_rel->rd_tableam == gql_GetHeapamTableAmRoutine() && !edges_rls.active)
			{
				HeapTuple	etup;
				uint32		etick = 0;

				while ((etup = gql_heap_getnext(scan, ForwardScanDirection)) != NULL)
				{
					const char *edata = NULL;
					GqlRecordView view;
					bool		has_view = false;
					bool		fast_lbl;
					struct varlena *raw_label = NULL;
					struct varlena *detoasted = NULL;
					Size		label_len;
					const char *label_ptr;
					bool		match_leaf;
					bool		match_mid;
					bool		match_key;
					int64		source;
					int64		target;

					if ((++etick & 4095) == 0)
						CHECK_FOR_INTERRUPTS();
					fast_lbl = fast_native_edge_label(etup, &edata, &label_ptr, &label_len);
					if (!fast_lbl)
					{
						gql_StoreHeapTuple(etup, slot, false);
						if (!read_edge_scan_label(slot, &view, &has_view, &label_ptr, &label_len,
												  &raw_label, &detoasted))
							continue;
					}

					match_leaf = label_len == leaf_edge_len &&
						(label_len == 0 || memcmp(label_ptr, fc->leaf_edge_label, label_len) == 0);
					match_mid = fc->leaf_nedges == 3 && label_len == mid_edge_len &&
						(label_len == 0 || memcmp(label_ptr, fc->middle_edge_label, label_len) == 0);
					match_key = label_len == key_edge_len &&
						(label_len == 0 || memcmp(label_ptr, fc->key_edge_label, label_len) == 0);
					if (detoasted != raw_label)
						pfree(detoasted);
					if (!match_leaf && !match_mid && !match_key)
						continue;

					if (fast_lbl)
						fast_native_edge_endpoints(edata, &source, &target);
					else if (has_view)
					{
						source = view.source;
						target = view.target;
					}
					else
					{
						source = DatumGetInt64(slot_getattr(slot, 2, &isnull));
						target = DatumGetInt64(slot_getattr(slot, 3, &isnull));
					}
					if (source <= 0 || source > max_node_id ||
						target <= 0 || target > max_node_id)
						continue;

					if (match_leaf)
					{
						int64		leaf_node = fc->leaf_to_anchor ? source : target;
						int64		anchor_node = fc->leaf_to_anchor ? target : source;

						if ((node_mask[leaf_node] & leaf_bit) != 0 &&
							(node_mask[anchor_node] & anchor_bit) != 0)
							leaf_deg[anchor_node]++;
					}
					if (fc->leaf_nedges == 2 && match_key)
					{
						int64		anchor_node = fc->to_key ? source : target;
						int64		key_node = fc->to_key ? target : source;

						if ((node_mask[anchor_node] & anchor_bit) != 0 &&
							(node_mask[key_node] & key_bit) != 0)
						{
							if (npairs == pair_cap)
							{
								pair_cap *= 2;
								pair_anchor = (int32 *) repalloc_huge(pair_anchor, (Size) pair_cap * sizeof(int32));
								pair_other = (int32 *) repalloc_huge(pair_other, (Size) pair_cap * sizeof(int32));
							}
							pair_anchor[npairs] = (int32) anchor_node;
							pair_other[npairs] = (int32) key_node;
							npairs++;
						}
					}
					else if (fc->leaf_nedges == 3)
					{
						if (match_mid)
						{
							int64		anchor_node = fc->anchor_to_joint ? source : target;
							int64		joint_node = fc->anchor_to_joint ? target : source;

							if ((node_mask[anchor_node] & anchor_bit) != 0 &&
								(node_mask[joint_node] & joint_bit) != 0)
							{
								if (npairs == pair_cap)
								{
									pair_cap *= 2;
									pair_anchor = (int32 *) repalloc_huge(pair_anchor, (Size) pair_cap * sizeof(int32));
									pair_other = (int32 *) repalloc_huge(pair_other, (Size) pair_cap * sizeof(int32));
								}
								pair_anchor[npairs] = (int32) anchor_node;
								pair_other[npairs] = (int32) joint_node;
								npairs++;
							}
						}
						if (match_key)
						{
							int64		joint_node = fc->to_key ? source : target;
							int64		key_node = fc->to_key ? target : source;

							if ((node_mask[joint_node] & joint_bit) != 0 &&
								(node_mask[key_node] & key_bit) != 0)
							{
								if (nkey_edges == key_edge_cap)
								{
									key_edge_cap *= 2;
									key_edge_joint = (int32 *) repalloc_huge(key_edge_joint,
																			 (Size) key_edge_cap * sizeof(int32));
									key_edge_node = (int32 *) repalloc_huge(key_edge_node,
																			(Size) key_edge_cap * sizeof(int32));
								}
								key_edge_joint[nkey_edges] = (int32) joint_node;
								key_edge_node[nkey_edges] = (int32) key_node;
								nkey_edges++;
							}
						}
					}
				}
			}
			else while (table_scan_getnextslot(scan, ForwardScanDirection, slot))
			{
				GqlRecordView view;
				bool		has_view;
				struct varlena *raw_label;
				struct varlena *detoasted;
				Size		label_len;
				const char *label_ptr;
				bool		match_leaf;
				bool		match_mid;
				bool		match_key;
				int64		source;
				int64		target;

				CHECK_FOR_INTERRUPTS();
				if (edges_rls.active && !gql_eval_rls_slot(&edges_rls, slot))
					continue;
				if (!read_edge_scan_label(slot, &view, &has_view, &label_ptr, &label_len,
										  &raw_label, &detoasted))
					continue;

				match_leaf = label_len == leaf_edge_len &&
					(label_len == 0 || memcmp(label_ptr, fc->leaf_edge_label, label_len) == 0);
				match_mid = fc->leaf_nedges == 3 && label_len == mid_edge_len &&
					(label_len == 0 || memcmp(label_ptr, fc->middle_edge_label, label_len) == 0);
				match_key = label_len == key_edge_len &&
					(label_len == 0 || memcmp(label_ptr, fc->key_edge_label, label_len) == 0);
				if (detoasted != raw_label)
					pfree(detoasted);
				if (!match_leaf && !match_mid && !match_key)
					continue;

				if (has_view)
				{
					source = view.source;
					target = view.target;
				}
				else
				{
					source = DatumGetInt64(slot_getattr(slot, 2, &isnull));
					target = DatumGetInt64(slot_getattr(slot, 3, &isnull));
				}
				if (source <= 0 || source > max_node_id ||
					target <= 0 || target > max_node_id)
					continue;

				if (match_leaf)
				{
					int64		leaf_node = fc->leaf_to_anchor ? source : target;
					int64		anchor_node = fc->leaf_to_anchor ? target : source;

					if ((node_mask[leaf_node] & leaf_bit) != 0 &&
						(node_mask[anchor_node] & anchor_bit) != 0)
						leaf_deg[anchor_node]++;
				}
				if (fc->leaf_nedges == 2 && match_key)
				{
					int64		anchor_node = fc->to_key ? source : target;
					int64		key_node = fc->to_key ? target : source;

					if ((node_mask[anchor_node] & anchor_bit) != 0 &&
						(node_mask[key_node] & key_bit) != 0)
					{
						if (npairs == pair_cap)
						{
							pair_cap *= 2;
							pair_anchor = (int32 *) repalloc_huge(pair_anchor, (Size) pair_cap * sizeof(int32));
							pair_other = (int32 *) repalloc_huge(pair_other, (Size) pair_cap * sizeof(int32));
						}
						pair_anchor[npairs] = (int32) anchor_node;
						pair_other[npairs] = (int32) key_node;
						npairs++;
					}
				}
				else if (fc->leaf_nedges == 3)
				{
					if (match_mid)
					{
						int64		anchor_node = fc->anchor_to_joint ? source : target;
						int64		joint_node = fc->anchor_to_joint ? target : source;

						if ((node_mask[anchor_node] & anchor_bit) != 0 &&
							(node_mask[joint_node] & joint_bit) != 0)
						{
							if (npairs == pair_cap)
							{
								pair_cap *= 2;
								pair_anchor = (int32 *) repalloc_huge(pair_anchor, (Size) pair_cap * sizeof(int32));
								pair_other = (int32 *) repalloc_huge(pair_other, (Size) pair_cap * sizeof(int32));
							}
							pair_anchor[npairs] = (int32) anchor_node;
							pair_other[npairs] = (int32) joint_node;
							npairs++;
						}
					}
					if (match_key)
					{
						int64		joint_node = fc->to_key ? source : target;
						int64		key_node = fc->to_key ? target : source;

						if ((node_mask[joint_node] & joint_bit) != 0 &&
							(node_mask[key_node] & key_bit) != 0)
						{
							if (nkey_edges == key_edge_cap)
							{
								key_edge_cap *= 2;
								key_edge_joint = (int32 *) repalloc_huge(key_edge_joint,
																		 (Size) key_edge_cap * sizeof(int32));
								key_edge_node = (int32 *) repalloc_huge(key_edge_node,
																		(Size) key_edge_cap * sizeof(int32));
							}
							key_edge_joint[nkey_edges] = (int32) joint_node;
							key_edge_node[nkey_edges] = (int32) key_node;
							nkey_edges++;
						}
					}
				}
			}
			table_endscan(scan);
			ExecDropSingleTupleTableSlot(slot);

			items = palloc_array(GqlLeafAnchorItem, item_cap);
			if (fc->leaf_nedges == 2)
			{
				for (uint32 i = 0; i < npairs; i++)
				{
					int32		anchor_id = pair_anchor[i];
					uint32		deg = leaf_deg[anchor_id];
					int32		key_id;
					uint32		kslot;

					if (deg == 0)
						continue;
					key_id = pair_other[i];
					kslot = key_slot[key_id];
					if (nitems == item_cap)
					{
						item_cap *= 2;
						items = (GqlLeafAnchorItem *) repalloc_huge(items,
																	(Size) item_cap * sizeof(GqlLeafAnchorItem));
					}
					items[nitems].bucket = kslot > 0 ? key_values[kslot - 1] : 0;
					items[nitems].mult = deg;
					items[nitems].anchor_id = anchor_id;
					items[nitems].bucket_isnull = (kslot == 0);
					nitems++;
				}
			}
			else if (nkey_edges > 0 && npairs > 0)
			{
				int32	   *joint_head = palloc_array(int32, max_node_id + 1);
				int32	   *key_next = palloc_array(int32, nkey_edges);

				memset(joint_head, -1, (Size) (max_node_id + 1) * sizeof(int32));
				for (uint32 e = 0; e < nkey_edges; e++)
				{
					int32		j = key_edge_joint[e];

					key_next[e] = joint_head[j];
					joint_head[j] = (int32) e;
				}
				for (uint32 i = 0; i < npairs; i++)
				{
					int32		anchor_id = pair_anchor[i];
					uint32		deg = leaf_deg[anchor_id];
					int32		joint_id;

					if (deg == 0)
						continue;
					joint_id = pair_other[i];
					for (int32 e = joint_head[joint_id]; e >= 0; e = key_next[e])
					{
						int32		key_id = key_edge_node[e];
						uint32		kslot = key_slot[key_id];

						if (nitems == item_cap)
						{
							item_cap *= 2;
							items = (GqlLeafAnchorItem *) repalloc_huge(items,
																		(Size) item_cap * sizeof(GqlLeafAnchorItem));
						}
						items[nitems].bucket = kslot > 0 ? key_values[kslot - 1] : 0;
						items[nitems].mult = deg;
						items[nitems].anchor_id = anchor_id;
						items[nitems].bucket_isnull = (kslot == 0);
						nitems++;
					}
				}
			}

			if (nitems > 0)
			{
				uint32		group_cap = 256;
				uint32		idx = 0;

				qsort(items, nitems, sizeof(GqlLeafAnchorItem), compare_leaf_anchor_items);
				groups = palloc_array(GqlLeafGroupResult, group_cap);
				while (idx < nitems)
				{
					bool		b_isnull = items[idx].bucket_isnull;
					int64		b_val = items[idx].bucket;
					int128		path_sum = 0;
					int64		entity_count = 0;
					int32		prev_anchor = -1;

					while (idx < nitems &&
						   items[idx].bucket_isnull == b_isnull &&
						   (b_isnull || items[idx].bucket == b_val))
					{
						path_sum += items[idx].mult;
						if (path_sum > PG_INT64_MAX)
							fixed_count_range_error(plan);
						if (items[idx].anchor_id != prev_anchor)
						{
							entity_count++;
							prev_anchor = items[idx].anchor_id;
						}
						idx++;
					}
					if (ngroups == group_cap)
					{
						group_cap *= 2;
						groups = (GqlLeafGroupResult *) repalloc_huge(groups,
																	  (Size) group_cap * sizeof(GqlLeafGroupResult));
					}
					groups[ngroups].cols[fc->key_col] = b_val;
					groups[ngroups].isnull[fc->key_col] = b_isnull;
					groups[ngroups].cols[fc->count_col] = (int64) path_sum;
					groups[ngroups].isnull[fc->count_col] = false;
					groups[ngroups].cols[fc->entity_col] = entity_count;
					groups[ngroups].isnull[fc->entity_col] = false;
					ngroups++;
				}
				if (fc->norder_keys > 0 && ngroups > 1)
					qsort_arg(groups, ngroups, sizeof(GqlLeafGroupResult),
							  compare_leaf_group_results, (void *) fc);
			}
		}

		gql_close_rls_filter(&edges_rls);
		gql_close_rls_filter(&nodes_rls);
		table_close(edges_rel, AccessShareLock);
		table_close(nodes_rel, AccessShareLock);
		MemoryContextSwitchTo(caller_context);
		if (ngroups > 0)
		{
			int64		start_idx = gql_page_start(ngroups, plan->window.offset);
			int64		rows = gql_page_size(ngroups, plan->window.offset, plan->window.limit);

			for (int64 i = 0; i < rows; i++)
			{
				int64		g = start_idx + i;
				Datum		values[3];

				check_row_bound(i + 1, &output->page);
				values[0] = Int64GetDatum(groups[g].cols[0]);
				values[1] = Int64GetDatum(groups[g].cols[1]);
				values[2] = Int64GetDatum(groups[g].cols[2]);
				tuple = heap_form_tuple(output->desc, values, groups[g].isnull);
				tuplestore_puttuple(output->page.store, tuple);
				heap_freetuple(tuple);
			}
		}
		MemoryContextDelete(count_context);
		return true;
	}

	if (max_node_id > 0 && fc->kind == GQL_FIXED_COUNT_STAR)
	{
		int			nspokes = fc->nspokes;
		uint32	   *hub_slot = palloc0_array(uint32, max_node_id + 1);
		uint32		hub_cap = 4096;
		uint32		nhubs = 0;
		uint64	   *hub_counts = palloc_array(uint64, (Size) hub_cap * nspokes);

		slot = table_slot_create(edges_rel, NULL);
		scan = gql_table_beginscan(edges_rel, snapshot, 0, NULL);
		if (edges_rel->rd_tableam == gql_GetHeapamTableAmRoutine() && !edges_rls.active)
		{
			HeapTuple	etup;
			uint32		etick = 0;

			while ((etup = gql_heap_getnext(scan, ForwardScanDirection)) != NULL)
			{
				const char *edata = NULL;
				GqlRecordView view;
				bool		has_view = false;
				bool		fast_lbl;
				struct varlena *raw_label = NULL;
				struct varlena *detoasted = NULL;
				Size		label_len;
				const char *label_ptr;
				int64		source = 0;
				int64		target = 0;
				bool		endpoints_loaded = false;

				if ((++etick & 4095) == 0)
					CHECK_FOR_INTERRUPTS();
				fast_lbl = fast_native_edge_label(etup, &edata, &label_ptr, &label_len);
				if (!fast_lbl)
				{
					gql_StoreHeapTuple(etup, slot, false);
					if (!read_edge_scan_label(slot, &view, &has_view, &label_ptr, &label_len,
											  &raw_label, &detoasted))
						continue;
					if (has_view)
					{
						source = view.source;
						target = view.target;
						endpoints_loaded = true;
					}
				}
				for (int i = 0; i < nspokes; i++)
				{
					int64		hub_id;
					int64		leaf_id;
					uint32		h;

					if (label_len != spoke_edge_len[i] ||
						(label_len > 0 && memcmp(label_ptr, fc->spokes[i].edge_label, label_len) != 0))
						continue;
					if (!endpoints_loaded)
					{
						if (fast_lbl)
							fast_native_edge_endpoints(edata, &source, &target);
						else
						{
							source = DatumGetInt64(slot_getattr(slot, 2, &isnull));
							target = DatumGetInt64(slot_getattr(slot, 3, &isnull));
						}
						endpoints_loaded = true;
					}
					hub_id = fc->spokes[i].incoming ? target : source;
					leaf_id = fc->spokes[i].incoming ? source : target;
					if (hub_id <= 0 || hub_id > max_node_id ||
						leaf_id <= 0 || leaf_id > max_node_id)
						continue;
					if ((node_mask[leaf_id] & spoke_leaf_bit[i]) == 0 ||
						(node_mask[hub_id] & 0x01) == 0)
						continue;
					h = hub_slot[hub_id];
					if (h == 0)
					{
						if (nhubs == hub_cap)
						{
							hub_cap *= 2;
							hub_counts = (uint64 *) repalloc_huge(hub_counts,
																  (Size) hub_cap * nspokes * sizeof(uint64));
						}
						h = ++nhubs;
						hub_slot[hub_id] = h;
						memset(&hub_counts[(Size) (h - 1) * nspokes], 0, nspokes * sizeof(uint64));
					}
					hub_counts[(Size) (h - 1) * nspokes + i]++;
				}
				if (detoasted != raw_label)
					pfree(detoasted);
			}
		}
		else while (table_scan_getnextslot(scan, ForwardScanDirection, slot))
		{
			GqlRecordView view;
			bool		has_view;
			struct varlena *raw_label;
			struct varlena *detoasted;
			Size		label_len;
			const char *label_ptr;
			int64		source = 0;
			int64		target = 0;
			bool		endpoints_loaded = false;

			CHECK_FOR_INTERRUPTS();
			if (edges_rls.active && !gql_eval_rls_slot(&edges_rls, slot))
				continue;
			if (!read_edge_scan_label(slot, &view, &has_view, &label_ptr, &label_len,
									  &raw_label, &detoasted))
				continue;
			if (has_view)
			{
				source = view.source;
				target = view.target;
				endpoints_loaded = true;
			}

			for (int i = 0; i < nspokes; i++)
			{
				int64		hub_id;
				int64		leaf_id;
				uint32		h;

				if (label_len != spoke_edge_len[i] ||
					(label_len > 0 && memcmp(label_ptr, fc->spokes[i].edge_label, label_len) != 0))
					continue;
				if (!endpoints_loaded)
				{
					source = DatumGetInt64(slot_getattr(slot, 2, &isnull));
					target = DatumGetInt64(slot_getattr(slot, 3, &isnull));
					endpoints_loaded = true;
				}
				hub_id = fc->spokes[i].incoming ? target : source;
				leaf_id = fc->spokes[i].incoming ? source : target;
				if (hub_id <= 0 || hub_id > max_node_id ||
					leaf_id <= 0 || leaf_id > max_node_id)
					continue;
				if ((node_mask[leaf_id] & spoke_leaf_bit[i]) == 0 ||
					(node_mask[hub_id] & 0x01) == 0)
					continue;
				h = hub_slot[hub_id];
				if (h == 0)
				{
					if (nhubs == hub_cap)
					{
						hub_cap *= 2;
						hub_counts = (uint64 *) repalloc_huge(hub_counts,
															  (Size) hub_cap * nspokes * sizeof(uint64));
					}
					h = ++nhubs;
					hub_slot[hub_id] = h;
					memset(&hub_counts[(Size) (h - 1) * nspokes], 0, nspokes * sizeof(uint64));
				}
				hub_counts[(Size) (h - 1) * nspokes + i]++;
			}
			if (detoasted != raw_label)
				pfree(detoasted);
		}
		table_endscan(scan);
		ExecDropSingleTupleTableSlot(slot);

		for (uint32 h = 0; h < nhubs; h++)
		{
			const uint64 *c = &hub_counts[(Size) h * nspokes];
			uint64		prod = c[0];

			/* Keep checking factors after saturation. A missing spoke
			 * eliminates this hub even if the preceding product was huge. */
			for (int i = 1; i < nspokes && prod; i++)
				prod = gql_count_product(prod, c[i]);
			sum += prod;
			if (sum > PG_INT64_MAX)
				fixed_count_range_error(plan);
		}
	}
	else if (max_node_id > 0 && fc->kind == GQL_FIXED_COUNT_CHAIN)
	{
		int			nsteps = fc->chain_nedges;
		uint64	   *cur_w = palloc0_array(uint64, max_node_id + 1);
		uint64	   *next_w;
		uint64	   *last_deg = palloc0_array(uint64, max_node_id + 1);
		Size		step_cap[GQL_QUERY_MAX_EDGE_TERMS] = {0};
		Size		step_len[GQL_QUERY_MAX_EDGE_TERMS] = {0};
		int32	   *step_u[GQL_QUERY_MAX_EDGE_TERMS] = {0};
		int32	   *step_v[GQL_QUERY_MAX_EDGE_TERMS] = {0};

		for (int s = 1; s < nsteps - 1; s++)
		{
			step_cap[s] = 4096;
			step_u[s] = palloc_array(int32, step_cap[s]);
			step_v[s] = palloc_array(int32, step_cap[s]);
		}

		slot = table_slot_create(edges_rel, NULL);
		scan = gql_table_beginscan(edges_rel, snapshot, 0, NULL);
		if (edges_rel->rd_tableam == gql_GetHeapamTableAmRoutine() && !edges_rls.active)
		{
			HeapTuple	etup;
			uint32		etick = 0;

			while ((etup = gql_heap_getnext(scan, ForwardScanDirection)) != NULL)
			{
				const char *edata = NULL;
				GqlRecordView view;
				bool		has_view = false;
				bool		fast_lbl;
				struct varlena *raw_label = NULL;
				struct varlena *detoasted = NULL;
				Size		label_len;
				const char *label_ptr;
				int64		source = 0;
				int64		target = 0;
				bool		endpoints_loaded = false;

				if ((++etick & 4095) == 0)
					CHECK_FOR_INTERRUPTS();
				fast_lbl = fast_native_edge_label(etup, &edata, &label_ptr, &label_len);
				if (!fast_lbl)
				{
					gql_StoreHeapTuple(etup, slot, false);
					if (!read_edge_scan_label(slot, &view, &has_view, &label_ptr, &label_len,
											  &raw_label, &detoasted))
						continue;
					if (has_view)
					{
						source = view.source;
						target = view.target;
						endpoints_loaded = true;
					}
				}
				for (int s = 0; s < nsteps; s++)
				{
					int64		u;
					int64		v;

					if (label_len != chain_edge_len[s] ||
						(label_len > 0 && memcmp(label_ptr, fc->chain_edge_labels[s], label_len) != 0))
						continue;
					if (!endpoints_loaded)
					{
						if (fast_lbl)
							fast_native_edge_endpoints(edata, &source, &target);
						else
						{
							source = DatumGetInt64(slot_getattr(slot, 2, &isnull));
							target = DatumGetInt64(slot_getattr(slot, 3, &isnull));
						}
						endpoints_loaded = true;
					}
					u = fc->chain_outgoing[s] ? source : target;
					v = fc->chain_outgoing[s] ? target : source;
					if (u <= 0 || u > max_node_id || v <= 0 || v > max_node_id)
						continue;
					if ((node_mask[u] & chain_node_bit[s]) == 0 ||
						(node_mask[v] & chain_node_bit[s + 1]) == 0)
						continue;
					if (s == 0)
						cur_w[v]++;
					else if (s == nsteps - 1)
						last_deg[u]++;
					else
					{
						if (step_len[s] == step_cap[s])
						{
							step_cap[s] *= 2;
							step_u[s] = (int32 *) repalloc_huge(step_u[s],
																(Size) step_cap[s] * sizeof(int32));
							step_v[s] = (int32 *) repalloc_huge(step_v[s],
																(Size) step_cap[s] * sizeof(int32));
						}
						step_u[s][step_len[s]] = (int32) u;
						step_v[s][step_len[s]] = (int32) v;
						step_len[s]++;
					}
				}
				if (detoasted != raw_label)
					pfree(detoasted);
			}
		}
		else while (table_scan_getnextslot(scan, ForwardScanDirection, slot))
		{
			GqlRecordView view;
			bool		has_view;
			struct varlena *raw_label;
			struct varlena *detoasted;
			Size		label_len;
			const char *label_ptr;
			int64		source = 0;
			int64		target = 0;
			bool		endpoints_loaded = false;

			CHECK_FOR_INTERRUPTS();
			if (edges_rls.active && !gql_eval_rls_slot(&edges_rls, slot))
				continue;
			if (!read_edge_scan_label(slot, &view, &has_view, &label_ptr, &label_len,
									  &raw_label, &detoasted))
				continue;
			if (has_view)
			{
				source = view.source;
				target = view.target;
				endpoints_loaded = true;
			}
			for (int s = 0; s < nsteps; s++)
			{
				int64		u;
				int64		v;

				if (label_len != chain_edge_len[s] ||
					(label_len > 0 && memcmp(label_ptr, fc->chain_edge_labels[s], label_len) != 0))
					continue;
				if (!endpoints_loaded)
				{
					source = DatumGetInt64(slot_getattr(slot, 2, &isnull));
					target = DatumGetInt64(slot_getattr(slot, 3, &isnull));
					endpoints_loaded = true;
				}
				u = fc->chain_outgoing[s] ? source : target;
				v = fc->chain_outgoing[s] ? target : source;
				if (u <= 0 || u > max_node_id || v <= 0 || v > max_node_id)
					continue;
				if ((node_mask[u] & chain_node_bit[s]) == 0 ||
					(node_mask[v] & chain_node_bit[s + 1]) == 0)
					continue;
				if (s == 0)
					cur_w[v]++;
				else if (s == nsteps - 1)
					last_deg[u]++;
				else
				{
					if (step_len[s] == step_cap[s])
					{
						step_cap[s] *= 2;
						step_u[s] = (int32 *) repalloc_huge(step_u[s],
															(Size) step_cap[s] * sizeof(int32));
						step_v[s] = (int32 *) repalloc_huge(step_v[s],
															(Size) step_cap[s] * sizeof(int32));
					}
					step_u[s][step_len[s]] = (int32) u;
					step_v[s][step_len[s]] = (int32) v;
					step_len[s]++;
				}
			}
			if (detoasted != raw_label)
				pfree(detoasted);
		}
		table_endscan(scan);
		ExecDropSingleTupleTableSlot(slot);

		next_w = palloc_array(uint64, max_node_id + 1);
		for (int s = 1; s < nsteps - 1; s++)
		{
			Size		len = step_len[s];
			const int32 *su = step_u[s];
			const int32 *sv = step_v[s];
			uint64	   *tmp;

			memset(next_w, 0, (Size) (max_node_id + 1) * sizeof(uint64));
			for (Size k = 0; k < len; k++)
			{
				uint64		w = cur_w[su[k]];

				/* Only complete paths count. A prefix with more than
				 * INT64_MAX witnesses can still lead to a dead end. */
				if (w)
					next_w[sv[k]] = gql_count_prefix(next_w[sv[k]], w);
			}
			tmp = cur_w;
			cur_w = next_w;
			next_w = tmp;
		}
		for (int64 id = 1; id <= max_node_id; id++)
		{
			if (cur_w[id] > 0 && last_deg[id] > 0)
			{
				sum += gql_count_product(cur_w[id], last_deg[id]);
				if (sum > PG_INT64_MAX)
					fixed_count_range_error(plan);
			}
		}
	}
	else if (max_node_id > 0)
	{
		bool		has_close = fc->closing_edge_label != NULL;
		bool		need_leaf_adj = fc->exclude_equal_leaves || has_close;
		Size		leaf_edge_len = strlen(fc->leaf_edge_label);
		Size		middle_edge_len = strlen(fc->middle_edge_label);
		Size		closing_edge_len = has_close ? strlen(fc->closing_edge_label) : 0;
		uint16		inner_any_bit = left_inner_bit | right_inner_bit;
		uint32	   *leaf_deg = palloc0_array(uint32, max_node_id + 1);
		int32	   *leaf_head = NULL;
		uint32		leaf_cap = 4096;
		uint32		nleaf_edges = 0;
		int32	   *leaf_target = NULL;
		int32	   *leaf_next = NULL;
		uint32		mid_cap = 4096;
		uint32		nmid = 0;
		int32	   *mid_u = palloc_array(int32, mid_cap);
		int32	   *mid_v = palloc_array(int32, mid_cap);
		uint32	   *seen_count = NULL;
		bool	   *has_close_node = has_close ? palloc0_array(bool, max_node_id + 1) : NULL;
		uint32		close_cap = has_close ? 8192 : 0;
		uint32		nclose_keys = 0;
		GqlClosePairBucket *close_buckets = has_close ?
			palloc0_array(GqlClosePairBucket, close_cap) : NULL;

		if (need_leaf_adj)
		{
			leaf_head = palloc_array(int32, max_node_id + 1);
			memset(leaf_head, -1, (Size) (max_node_id + 1) * sizeof(int32));
			leaf_target = palloc_array(int32, leaf_cap);
			leaf_next = palloc_array(int32, leaf_cap);
		}

		slot = table_slot_create(edges_rel, NULL);
		scan = gql_table_beginscan(edges_rel, snapshot, 0, NULL);
		if (edges_rel->rd_tableam == gql_GetHeapamTableAmRoutine() && !edges_rls.active)
		{
			HeapTuple	etup;
			uint32		etick = 0;

			while ((etup = gql_heap_getnext(scan, ForwardScanDirection)) != NULL)
			{
				const char *edata = NULL;
				GqlRecordView view;
				bool		has_view = false;
				bool		fast_lbl;
				struct varlena *raw_label = NULL;
				struct varlena *detoasted = NULL;
				Size		label_len;
				const char *label_ptr;
				bool		match_leaf;
				bool		match_mid;
				bool		match_close;
				int64		source;
				int64		target;

				if ((++etick & 4095) == 0)
					CHECK_FOR_INTERRUPTS();
				fast_lbl = fast_native_edge_label(etup, &edata, &label_ptr, &label_len);
				if (!fast_lbl)
				{
					gql_StoreHeapTuple(etup, slot, false);
					if (!read_edge_scan_label(slot, &view, &has_view, &label_ptr, &label_len,
											  &raw_label, &detoasted))
						continue;
				}

				match_leaf = label_len == leaf_edge_len &&
					(label_len == 0 || memcmp(label_ptr, fc->leaf_edge_label, label_len) == 0);
				match_mid = label_len == middle_edge_len &&
					(label_len == 0 || memcmp(label_ptr, fc->middle_edge_label, label_len) == 0);
				match_close = has_close && label_len == closing_edge_len &&
					(label_len == 0 || memcmp(label_ptr, fc->closing_edge_label, label_len) == 0);
				if (detoasted != raw_label)
					pfree(detoasted);
				if (!match_leaf && !match_mid && !match_close)
					continue;

				if (fast_lbl)
					fast_native_edge_endpoints(edata, &source, &target);
				else if (has_view)
				{
					source = view.source;
					target = view.target;
				}
				else
				{
					source = DatumGetInt64(slot_getattr(slot, 2, &isnull));
					target = DatumGetInt64(slot_getattr(slot, 3, &isnull));
				}
				if (source <= 0 || source > max_node_id ||
					target <= 0 || target > max_node_id)
					continue;

				if (match_leaf)
				{
					int64		leaf_node = fc->leaf_is_source ? source : target;
					int64		anchor_node = fc->leaf_is_source ? target : source;

					if ((node_mask[leaf_node] & leaf_bit) != 0 &&
						(node_mask[anchor_node] & inner_any_bit) != 0)
					{
						leaf_deg[anchor_node]++;
						if (need_leaf_adj)
						{
							if (nleaf_edges == leaf_cap)
							{
								leaf_cap *= 2;
								leaf_target = (int32 *) repalloc_huge(leaf_target,
																	  (Size) leaf_cap * sizeof(int32));
								leaf_next = (int32 *) repalloc_huge(leaf_next,
																	(Size) leaf_cap * sizeof(int32));
							}
							leaf_target[nleaf_edges] = (int32) leaf_node;
							leaf_next[nleaf_edges] = leaf_head[anchor_node];
							leaf_head[anchor_node] = (int32) nleaf_edges++;
						}
					}
				}
				if (match_mid)
				{
					int64		u = fc->middle_outgoing ? source : target;
					int64		v = fc->middle_outgoing ? target : source;

					if ((node_mask[u] & left_inner_bit) != 0 &&
						(node_mask[v] & right_inner_bit) != 0)
					{
						if (nmid == mid_cap)
						{
							mid_cap *= 2;
							mid_u = (int32 *) repalloc_huge(mid_u, (Size) mid_cap * sizeof(int32));
							mid_v = (int32 *) repalloc_huge(mid_v, (Size) mid_cap * sizeof(int32));
						}
						mid_u[nmid] = (int32) u;
						mid_v[nmid] = (int32) v;
						nmid++;
					}
				}
				if (match_close &&
					(node_mask[source] & leaf_bit) != 0 &&
					(node_mask[target] & leaf_bit) != 0)
				{
					uint32		lo = source < target ? (uint32) source : (uint32) target;
					uint32		hi = source < target ? (uint32) target : (uint32) source;

					has_close_node[source] = true;
					has_close_node[target] = true;
					add_close_pair_bucket(&close_buckets, &close_cap, &nclose_keys, lo, hi);
				}
			}
		}
		else while (table_scan_getnextslot(scan, ForwardScanDirection, slot))
		{
			GqlRecordView view;
			bool		has_view;
			struct varlena *raw_label;
			struct varlena *detoasted;
			Size		label_len;
			const char *label_ptr;
			bool		match_leaf;
			bool		match_mid;
			bool		match_close;
			int64		source;
			int64		target;

			CHECK_FOR_INTERRUPTS();
			if (edges_rls.active && !gql_eval_rls_slot(&edges_rls, slot))
				continue;
			if (!read_edge_scan_label(slot, &view, &has_view, &label_ptr, &label_len,
									  &raw_label, &detoasted))
				continue;

			match_leaf = label_len == leaf_edge_len &&
				(label_len == 0 || memcmp(label_ptr, fc->leaf_edge_label, label_len) == 0);
			match_mid = label_len == middle_edge_len &&
				(label_len == 0 || memcmp(label_ptr, fc->middle_edge_label, label_len) == 0);
			match_close = has_close && label_len == closing_edge_len &&
				(label_len == 0 || memcmp(label_ptr, fc->closing_edge_label, label_len) == 0);
			if (detoasted != raw_label)
				pfree(detoasted);
			if (!match_leaf && !match_mid && !match_close)
				continue;

			if (has_view)
			{
				source = view.source;
				target = view.target;
			}
			else
			{
				source = DatumGetInt64(slot_getattr(slot, 2, &isnull));
				target = DatumGetInt64(slot_getattr(slot, 3, &isnull));
			}
			if (source <= 0 || source > max_node_id ||
				target <= 0 || target > max_node_id)
				continue;

			if (match_leaf)
			{
				int64		leaf_node = fc->leaf_is_source ? source : target;
				int64		inner_node = fc->leaf_is_source ? target : source;

				if ((node_mask[leaf_node] & leaf_bit) != 0 &&
					(node_mask[inner_node] & inner_any_bit) != 0)
				{
					leaf_deg[inner_node]++;
					if (need_leaf_adj)
					{
						if (nleaf_edges == leaf_cap)
						{
							leaf_cap *= 2;
							leaf_target = (int32 *) repalloc_huge(leaf_target,
																  (Size) leaf_cap * sizeof(int32));
							leaf_next = (int32 *) repalloc_huge(leaf_next,
																(Size) leaf_cap * sizeof(int32));
						}
						leaf_target[nleaf_edges] = (int32) leaf_node;
						leaf_next[nleaf_edges] = leaf_head[inner_node];
						leaf_head[inner_node] = (int32) nleaf_edges++;
					}
				}
			}
			if (match_mid)
			{
				int64		u = fc->middle_outgoing ? source : target;
				int64		v = fc->middle_outgoing ? target : source;

				if ((node_mask[u] & left_inner_bit) != 0 &&
					(node_mask[v] & right_inner_bit) != 0)
				{
					if (nmid == mid_cap)
					{
						mid_cap *= 2;
						mid_u = (int32 *) repalloc_huge(mid_u, (Size) mid_cap * sizeof(int32));
						mid_v = (int32 *) repalloc_huge(mid_v, (Size) mid_cap * sizeof(int32));
					}
					mid_u[nmid] = (int32) u;
					mid_v[nmid] = (int32) v;
					nmid++;
				}
			}
			if (match_close &&
				(node_mask[source] & leaf_bit) != 0 &&
				(node_mask[target] & leaf_bit) != 0)
			{
				uint32		lo = source < target ? (uint32) source : (uint32) target;
				uint32		hi = source < target ? (uint32) target : (uint32) source;

				has_close_node[source] = true;
				has_close_node[target] = true;
				add_close_pair_bucket(&close_buckets, &close_cap, &nclose_keys, lo, hi);
			}
		}
		table_endscan(scan);
		ExecDropSingleTupleTableSlot(slot);

		if (has_close)
		{
			if (nclose_keys > 0)
			{
				uint32		close_mask = close_cap - 1;

				for (uint32 i = 0; i < nmid; i++)
				{
					int32		u = mid_u[i];
					int32		v = mid_v[i];

					if (leaf_deg[u] == 0 || leaf_deg[v] == 0)
						continue;
					for (int32 ex = leaf_head[u]; ex >= 0; ex = leaf_next[ex])
					{
						int32		tx = leaf_target[ex];

						if (!has_close_node[tx])
							continue;
						for (int32 ey = leaf_head[v]; ey >= 0; ey = leaf_next[ey])
						{
							int32		ty = leaf_target[ey];
							uint32		lo;
							uint32		hi;
							uint32		c;

							if (!has_close_node[ty])
								continue;
							lo = tx < ty ? (uint32) tx : (uint32) ty;
							hi = tx < ty ? (uint32) ty : (uint32) tx;
							c = lookup_close_pair_bucket(close_buckets, close_mask, lo, hi);
							if (c > 0)
							{
								sum += c;
								if (sum > PG_INT64_MAX)
									fixed_count_range_error(plan);
							}
						}
					}
				}
			}
		}
		else for (uint32 i = 0; i < nmid; i++)
		{
			int32		u = mid_u[i];
			int32		v = mid_v[i];
			uint32		du = leaf_deg[u];
			uint32		dv = leaf_deg[v];
			int128		pairs;

			if (du == 0 || dv == 0)
				continue;
			pairs = (int128) du * (int128) dv;
			if (fc->exclude_equal_leaves)
			{
				int128		equal_pairs = 0;

				if ((uint64) du * (uint64) dv <= 256)
				{
					for (int32 ex = leaf_head[u]; ex >= 0; ex = leaf_next[ex])
					{
						int32		tx = leaf_target[ex];

						for (int32 ey = leaf_head[v]; ey >= 0; ey = leaf_next[ey])
							if (tx == leaf_target[ey])
								equal_pairs++;
					}
				}
				else
				{
					CHECK_FOR_INTERRUPTS();
					if (seen_count == NULL)
						seen_count = palloc0_array(uint32, max_node_id + 1);
					for (int32 ex = leaf_head[u]; ex >= 0; ex = leaf_next[ex])
						seen_count[leaf_target[ex]]++;
					for (int32 ey = leaf_head[v]; ey >= 0; ey = leaf_next[ey])
						equal_pairs += seen_count[leaf_target[ey]];
					for (int32 ex = leaf_head[u]; ex >= 0; ex = leaf_next[ex])
						seen_count[leaf_target[ex]] = 0;
				}
				pairs -= equal_pairs;
			}
			sum += pairs;
			if (sum > PG_INT64_MAX)
				fixed_count_range_error(plan);
		}
	}

	gql_close_rls_filter(&edges_rls);
	gql_close_rls_filter(&nodes_rls);
	table_close(edges_rel, AccessShareLock);
	table_close(nodes_rel, AccessShareLock);
	MemoryContextSwitchTo(caller_context);
	MemoryContextDelete(count_context);
	}

	total = (int64) sum;
	check_row_bound(1, &output->page);
	value = Int64GetDatum(total);
	tuple = heap_form_tuple(output->desc, &value, &isnull);
	tuplestore_puttuple(output->page.store, tuple);
	heap_freetuple(tuple);
	return true;
}

typedef struct GqlPathReceiver
{
	DestReceiver pub;
	GqlQueryPlan *plan;
	GqlQueryOutput *output;
	MemoryContext query_context;
	int			input_columns;
	int			max_work;
	int		   *states;
	bool		segmented;
	bool		rank_matches;
	SortSupport match_support;
	TupleDesc  *match_desc;
	Tuplesortstate **matches;
} GqlPathReceiver;

static void
path_receiver_startup(DestReceiver *self, int operation pg_attribute_unused(), TupleDesc typeinfo)
{
	GqlPathReceiver *receiver = (GqlPathReceiver *) self;

	if (receiver->rank_matches && *receiver->matches == NULL)
	{
		MemoryContext old_context = MemoryContextSwitchTo(receiver->query_context);

		*receiver->match_desc = CreateTupleDescCopy(typeinfo);
		*receiver->matches = begin_path_match_sort(*receiver->match_desc, receiver->input_columns,
												   receiver->segmented ? receiver->match_support : NULL);
		MemoryContextSwitchTo(old_context);
	}
}

static bool
path_receiver_receive(TupleTableSlot *slot, DestReceiver *self)
{
	GqlPathReceiver *receiver = (GqlPathReceiver *) self;
	bool		isnull;
	Datum		emit;

	if (receiver->plan->path_budget_arg != 0)
	{
		Datum		exhausted = slot_getattr(slot, receiver->input_columns + 2, &isnull);

		Assert(!isnull);
		if (DatumGetBool(exhausted))
			path_state_limit_exceeded(receiver->max_work);
	}
	else
		check_path_state_bound(receiver->states, receiver->max_work);
	emit = slot_getattr(slot, receiver->input_columns + 1, &isnull);
	if (isnull || !DatumGetBool(emit))
		return true;
	if (*receiver->matches != NULL)
		tuplesort_puttupleslot(*receiver->matches, slot);
	else
		emit_path_match(slot, receiver->output);
	return true;
}

static void
stream_path_rows(GqlQueryPlan *plan, int count, GqlQueryOutput *output, MemoryContext query_context,
				 int input_columns, int max_work, int *states, bool segmented, bool rank_matches,
				 SortSupport match_support, TupleDesc *match_desc, Tuplesortstate **matches)
{
	GqlPathReceiver receiver = {
		.pub = {
			.receiveSlot = path_receiver_receive,
			.rStartup = path_receiver_startup,
			.rShutdown = result_receiver_noop,
			.rDestroy = result_receiver_noop,
			.mydest = DestTuplestore
		},
		.plan = plan,
		.output = output,
		.query_context = query_context,
		.input_columns = input_columns,
		.max_work = max_work,
		.states = states,
		.segmented = segmented,
		.rank_matches = rank_matches,
		.match_support = match_support,
		.match_desc = match_desc,
		.matches = matches
	};
	SPIExecuteOptions options = {
		.params = make_spi_params(plan, 0, count),
		.read_only = true,
		.allow_nonatomic = false,
		.must_return_tuples = true,
		.tcount = 0,
		.dest = &receiver.pub,
		.owner = CurrentResourceOwner
	};
	const char *sql = (plan->unrolled_sql != NULL && max_work >= GQL_QUERY_MAX_WORK) ?
		plan->unrolled_sql : plan->sql;
	SPIPlanPtr	cached = get_cached_spi_plan(plan, sql, 0, count);
	int			guc_level = plan->wide_fixed_match ? NewGUCNestLevel() : 0;
	volatile int rc = 0;

	PG_TRY();
	{
		if (guc_level != 0)
			set_config_option("jit", "off", PGC_USERSET, PGC_S_SESSION,
							  GUC_ACTION_SAVE, true, ERROR, false);
		if (cached != NULL)
			rc = SPI_execute_plan_extended(cached, &options);
		else
			rc = SPI_execute_extended(sql, &options);
	}
	PG_FINALLY();
	{
		if (guc_level != 0)
			AtEOXact_GUC(true, guc_level);
	}
	PG_END_TRY();
	if (rc != SPI_OK_SELECT)
		elog(ERROR, "could not execute GQL path query");
}

static void
fetch_result_rows(Portal portal, GqlResultPage *page, bool apply_window, GqlQueryOutput *projection)
{
	int			rows = 0;

	check_projected_desc(portal->tupDesc, projection);
	for (;;)
	{
		uint64		fetched;

		CHECK_FOR_INTERRUPTS();
		SPI_cursor_fetch(portal, true, apply_window ? 128 : Min(128, page->max_rows - rows + 1));
		fetched = SPI_processed;
		if (fetched && projection != NULL && SPI_tuptable->tupdesc->natts != projection->desc->natts)
			elog(ERROR, "unexpected GQL result batch width");
		if (!apply_window)
		{
			rows += (int) fetched;
			check_row_bound(rows, page);
		}
		for (uint64 i = 0; i < fetched; i++)
			if (!apply_window || accept_result_row(page))
			{
				HeapTuple	tuple = SPI_tuptable->vals[i];

				if (projection != NULL)
				{
					heap_deform_tuple(tuple, SPI_tuptable->tupdesc, projection->values, projection->nulls);
					tuple = form_projected_tuple(projection, projection->values, projection->nulls);
				}
				tuplestore_puttuple(page->store, tuple);
				if (projection != NULL)
					heap_freetuple(tuple);
			}
		SPI_freetuptable(SPI_tuptable);
		if (fetched == 0)
			break;
	}
	SPI_cursor_close(portal);
}

static bool
collect_read_parameters(Node *node, void *context)
{
	List	  **refs = context;

	if (node == NULL)
		return false;
	if (IsA(node, ParamRef))
	{
		*refs = lappend(*refs, node);
		return false;
	}
	return raw_expression_tree_walker(node, collect_read_parameters, context);
}

static int
compare_read_parameters(const ListCell *left, const ListCell *right)
{
	return lfirst_node(ParamRef, left)->location - lfirst_node(ParamRef, right)->location;
}

typedef struct GqlReadParameter
{
	int			original;
	int			compact;
} GqlReadParameter;

static Portal
open_read_batch_cursor(GqlQueryPlan *plan, const char *sql)
{
	HASHCTL		ctl = {.keysize = sizeof(int), .entrysize = sizeof(GqlReadParameter)};
	GqlQueryPlan args = {.wide_fixed_match = plan->wide_fixed_match};
	MemoryContext caller = CurrentMemoryContext;
	MemoryContext scratch;
	Portal		portal;
	List	   *refs = NIL;
	ListCell   *cell;
	HTAB	   *indexes;
	StringInfoData compact;
	int			pos = 0;

	if (plan->nargs == 0 || strchr(sql, '$') == NULL)
		return open_query_cursor(plan, sql, 0, 0);

	/* A batch must not bind or copy all the other batches' parameters. */
	scratch = AllocSetContextCreate(caller, "GQL read batch parameters", ALLOCSET_DEFAULT_SIZES);
	MemoryContextSwitchTo(scratch);
	foreach(cell, raw_parser(sql, RAW_PARSE_DEFAULT))
		collect_read_parameters(lfirst_node(RawStmt, cell)->stmt, &refs);
	list_sort(refs, compare_read_parameters);
	ctl.hcxt = scratch;
	indexes = hash_create("GQL read batch argument indexes", list_length(refs), &ctl,
						  HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	args.types = palloc_array(Oid, list_length(refs));
	args.values = palloc_array(Datum, list_length(refs));
	args.nulls = palloc_array(char, list_length(refs));
	initStringInfo(&compact);
	foreach(cell, refs)
	{
		const ParamRef *ref = lfirst_node(ParamRef, cell);
		int			index = ref->number - 1;
		bool		found;
		GqlReadParameter *entry;

		if (index < 0 || index >= plan->nargs || ref->location < pos || sql[ref->location] != '$')
			elog(ERROR, "invalid GQL read batch parameter");
		entry = hash_search(indexes, &index, HASH_ENTER, &found);
		if (!found)
		{
			args.types[args.nargs] = plan->types[index];
			args.values[args.nargs] = plan->values[index];
			args.nulls[args.nargs] = plan->nulls[index];
			entry->compact = ++args.nargs;
		}
		appendBinaryStringInfo(&compact, sql + pos, ref->location - pos);
		appendStringInfo(&compact, "$%d", entry->compact);
		pos = ref->location + 1 + strspn(sql + ref->location + 1, "0123456789");
	}
	appendStringInfoString(&compact, sql + pos);
	MemoryContextSwitchTo(caller);
	portal = open_query_cursor(&args, compact.data, 0, args.nargs);
	MemoryContextDelete(scratch);
	return portal;
}

static void
release_read_batch(EphemeralNamedRelationData *input)
{
	if (input->reldata == NULL)
		return;
	if (SPI_unregister_relation(GQL_READ_INPUT) != SPI_OK_REL_UNREGISTER)
		elog(ERROR, "could not unregister GQL read batch");
	tuplestore_end(input->reldata);
	FreeTupleDesc(input->md.tupdesc);
}

static void
buffer_read_batches(GqlQueryPlan *plan, EphemeralNamedRelationData *input)
{
	ListCell   *cell;

	foreach(cell, plan->read_batches)
	{
		Tuplestorestate *store = tuplestore_begin_heap(false, false, work_mem);
		Portal		portal = open_read_batch_cursor(plan, lfirst(cell));
		TupleDesc	desc = CreateTupleDescCopy(portal->tupDesc);
		uint64		rows;

		/* The result bound applies to RETURN, not to the intermediate binding table. */
		do
		{
			CHECK_FOR_INTERRUPTS();
			SPI_cursor_fetch(portal, true, 128);
			rows = SPI_processed;
			for (uint64 i = 0; i < rows; i++)
				tuplestore_puttuple(store, SPI_tuptable->vals[i]);
			SPI_freetuptable(SPI_tuptable);
		} while (rows != 0);
		SPI_cursor_close(portal);
		release_read_batch(input);
		input->md.tupdesc = desc;
		input->md.enrtuples = tuplestore_tuple_count(store);
		input->reldata = store;
		if (SPI_register_relation(input) != SPI_OK_REL_REGISTER)
			elog(ERROR, "could not register GQL read batch");
	}
}

static void
execute_read_batches(GqlQueryPlan *plan, GqlQueryOutput *output)
{
	EphemeralNamedRelationData input = {
		.md = {.name = GQL_READ_INPUT, .enrtype = ENR_NAMED_TUPLESTORE}
	};

	buffer_read_batches(plan, &input);
	fetch_result_rows(open_read_batch_cursor(plan, plan->sql), &output->page,
					  plan->apply_result_window, output->cast_context != NULL ? output : NULL);
	release_read_batch(&input);
}

static bool
run_batched_exists(const GqlExistsFragment *fragment, Datum *values, char *nulls)
{
	EphemeralNamedRelationData input = {
		.md = {.name = GQL_READ_INPUT, .enrtype = ENR_NAMED_TUPLESTORE}
	};
	GqlQueryPlan plan = {.nargs = fragment->nargs, .types = fragment->types, .values = values,
		.nulls = nulls, .read_batches = fragment->read_batches, .wide_fixed_match = fragment->wide_fixed_match};
	Portal		portal;
	bool		isnull;
	bool		hit;

	buffer_read_batches(&plan, &input);
	portal = open_read_batch_cursor(&plan, fragment->sql);
	SPI_cursor_fetch(portal, true, 2);
	if (SPI_processed != 1)
		elog(ERROR, "could not evaluate batched GQL EXISTS probe");
	hit = DatumGetBool(SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull));
	if (isnull)
		elog(ERROR, "unexpected null batched GQL EXISTS result");
	SPI_freetuptable(SPI_tuptable);
	SPI_cursor_close(portal);
	release_read_batch(&input);
	return hit;
}

static void
execute_buffered_results(GqlQueryPlan *plan, GqlQueryOutput *output, bool apply_window,
						 GqlQueryOutput *projection)
{
	EphemeralNamedRelationData input = {
		.md = {
			.name = GQL_RESULT_INPUT,
			.tupdesc = output->desc,
			.enrtype = ENR_NAMED_TUPLESTORE,
			.enrtuples = tuplestore_tuple_count(output->result_input)
		},
		.reldata = output->result_input
	};
	if (SPI_register_relation(&input) != SPI_OK_REL_REGISTER)
		elog(ERROR, "could not register GQL result input");
	stream_result_rows(plan, plan->result_sql, plan->result_args,
					   plan->nargs - plan->result_args, &output->page, apply_window, projection);
	if (SPI_unregister_relation(GQL_RESULT_INPUT) != SPI_OK_REL_UNREGISTER)
		elog(ERROR, "could not unregister GQL result input");
	tuplestore_end(output->result_input);
	FreeTupleDesc(output->desc);
}

typedef struct GqlMutationReceiver
{
	DestReceiver pub;
	TupleDesc	desc;
	GqlResultPage *page;
	Tuplesortstate *sort;
	Tuplestorestate *result_input;
	int			max_mutations;
	int			max_states;
	int			mutations;
	const char *detach_sql;
	Oid			graphid_array;
	TupleTableSlot *node_result;
	Datum	   *deleted_nodes;
	int			ndeleted_nodes;
	int			deleted_capacity;
	bool		count_only;
	bool		has_receipts;
	bool		deleting;
} GqlMutationReceiver;

static void
check_mutation_desc(TupleDesc actual, TupleDesc expected, int extra)
{
	if (actual->natts != expected->natts + extra)
		elog(ERROR, "unexpected GQL mutation result descriptor");
	for (int i = 0; i < expected->natts; i++)
	{
		Form_pg_attribute a = TupleDescAttr(actual, i);
		Form_pg_attribute e = TupleDescAttr(expected, i);

		if (a->atttypid != e->atttypid || a->atttypmod != e->atttypmod)
			elog(ERROR, "unexpected GQL mutation result type");
	}
}

static void
start_mutations(DestReceiver *self, int operation, TupleDesc desc)
{
	GqlMutationReceiver *receiver = (GqlMutationReceiver *) self;
	bool		dml = operation == CMD_INSERT || operation == CMD_UPDATE || operation == CMD_DELETE;

	if (receiver->has_receipts ? operation != CMD_SELECT : !dml)
		elog(ERROR, "unexpected GQL mutation command");
	if (!receiver->count_only)
		check_mutation_desc(desc, receiver->desc, receiver->has_receipts ? 2 : receiver->detach_sql != NULL);
	if (receiver->has_receipts || receiver->detach_sql != NULL)
	{
		if (TupleDescAttr(desc, desc->natts - 1)->atttypid != get_element_type(receiver->graphid_array) ||
			(receiver->has_receipts && TupleDescAttr(desc, desc->natts - 2)->atttypid != INT4OID))
			elog(ERROR, "unexpected GQL mutation receipt descriptor");
		receiver->node_result = MakeSingleTupleTableSlot(receiver->desc, &TTSOpsVirtual);
	}
	if (receiver->detach_sql != NULL)
	{
		receiver->deleted_capacity = Min(128, receiver->max_mutations);
		receiver->deleted_nodes = palloc_array(Datum, receiver->deleted_capacity);
	}
}

static void
mutation_limit_exceeded(int max_mutations)
{
	ereport(ERROR,
			(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
			 errmsg("GQL query exceeded max_mutations (%d)", max_mutations),
			 errhint("Narrow MATCH/WHERE or explicitly raise the affected-entity bound.")));
}

static void
count_mutation(GqlMutationReceiver *receiver)
{
	if (receiver->mutations++ == receiver->max_mutations)
		mutation_limit_exceeded(receiver->max_mutations);
}

static void
save_detached_node(GqlMutationReceiver *receiver, Datum id)
{
	if (receiver->ndeleted_nodes == receiver->deleted_capacity)
	{
		receiver->deleted_capacity = Min(2 * receiver->deleted_capacity, receiver->max_mutations);
		receiver->deleted_nodes = repalloc_array(receiver->deleted_nodes, Datum, receiver->deleted_capacity);
	}
	receiver->deleted_nodes[receiver->ndeleted_nodes++] = id;
}

static bool
receive_mutation(TupleTableSlot *slot, DestReceiver *self)
{
	GqlMutationReceiver *receiver = (GqlMutationReceiver *) self;

	CHECK_FOR_INTERRUPTS();
	if (receiver->has_receipts)
	{
		int			columns = receiver->desc->natts;
		bool		isnull;
		Datum		status = slot_getattr(slot, columns + 1, &isnull);

		if (isnull)
			elog(ERROR, "missing GQL mutation receipt");
		switch (DatumGetInt32(status))
		{
			case GQL_MUTATION_RESULT:
				break;
			case GQL_MUTATION_APPLIED:
				count_mutation(receiver);
				if (receiver->detach_sql != NULL)
				{
					Datum		id = slot_getattr(slot, columns + 2, &isnull);

					if (!isnull)
						save_detached_node(receiver, id);
				}
				return true;
			case GQL_MUTATION_CONCURRENT:
				ereport(ERROR,
						(errcode(ERRCODE_T_R_SERIALIZATION_FAILURE),
						 receiver->deleting ?
						 errmsg("GQL DELETE could not delete every selected target") :
						 errmsg("GQL update could not modify every selected target"),
						 errdetail("A selected row changed concurrently or a policy or trigger suppressed the operation.")));
				break;
			case GQL_MUTATION_LIMIT:
				mutation_limit_exceeded(receiver->max_mutations);
				break;
			case GQL_MUTATION_AMBIGUOUS:
				ereport(ERROR,
						(errcode(ERRCODE_CARDINALITY_VIOLATION),
						 errmsg("GQL update has conflicting assignments to the same element")));
				break;
			case GQL_MUTATION_PATH_LIMIT:
				path_state_limit_exceeded(receiver->max_states);
				break;
			default:
				elog(ERROR, "unknown GQL mutation receipt");
		}
	}
	else
	{
		count_mutation(receiver);
		if (receiver->count_only)
			return true;
		if (receiver->detach_sql != NULL)
		{
			bool		isnull;
			Datum		id = slot_getattr(slot, receiver->desc->natts + 1, &isnull);

			if (isnull)
				elog(ERROR, "missing GQL DETACH DELETE target");
			save_detached_node(receiver, id);
		}
	}
	if (receiver->node_result != NULL)
	{
		TupleTableSlot *node = receiver->node_result;
		int			columns = receiver->desc->natts;

		ExecClearTuple(node);
		memcpy(node->tts_values, slot->tts_values, columns * sizeof(Datum));
		memcpy(node->tts_isnull, slot->tts_isnull, columns * sizeof(bool));
		slot = ExecStoreVirtualTuple(node);
	}
	if (receiver->result_input != NULL)
		tuplestore_puttupleslot(receiver->result_input, slot);
	else if (receiver->sort != NULL)
		tuplesort_puttupleslot(receiver->sort, slot);
	else if (accept_result_row(receiver->page))
		tuplestore_puttupleslot(receiver->page->store, slot);
	/* A full page must not stop RETURNING or leave pending writes. */
	return true;
}

static void
stop_mutations(DestReceiver *self)
{
	GqlMutationReceiver *receiver = (GqlMutationReceiver *) self;

	if (receiver->node_result != NULL)
		ExecDropSingleTupleTableSlot(receiver->node_result);
	if (receiver->detach_sql != NULL)
	{
		GqlMutationReceiver edges = {0};
		SPIExecuteOptions options = {0};
		ParamListInfo parameters = makeParamList(1);
		ArrayType  *ids = construct_array(receiver->deleted_nodes, receiver->ndeleted_nodes,
											get_element_type(receiver->graphid_array),
											sizeof(int64), true, TYPALIGN_DOUBLE);

		pfree(receiver->deleted_nodes);
		parameters->params[0] = (ParamExternData) {.value = PointerGetDatum(ids),
			.ptype = receiver->graphid_array, .pflags = PARAM_FLAG_CONST};
		edges.pub = receiver->pub;
		edges.count_only = true;
		edges.mutations = receiver->mutations;
		edges.max_mutations = receiver->max_mutations;
		options.params = parameters;
		options.must_return_tuples = true;
		options.dest = &edges.pub;
		/* Finish incident deletes (including endpoint mirrors) before the node RI checks run. */
		if (SPI_connect() != SPI_OK_CONNECT)
			elog(ERROR, "could not connect to SPI for GQL incident edge deletion");
		if (SPI_execute_extended(receiver->detach_sql, &options) != SPI_OK_DELETE_RETURNING)
			elog(ERROR, "could not execute GQL incident edge deletion");
		if (SPI_finish() != SPI_OK_FINISH)
			elog(ERROR, "could not finish SPI for GQL incident edge deletion");
		pfree(ids);
		pfree(parameters);
	}
}

static void
destroy_mutations(DestReceiver *self pg_attribute_unused())
{
}

static void
save_mutation_target(HTAB *targets, Datum target, bool isnull)
{
	int64		key;

	if (isnull)
		elog(ERROR, "unexpected null GQL mutation target");
	key = DatumGetInt64(target);
	hash_search(targets, &key, HASH_ENTER, NULL);
}

static void
save_selected_mutation_target(TupleTableSlot *slot, void *arg)
{
	bool		isnull;
	Datum		target = slot_getattr(slot, 1, &isnull);

	save_mutation_target(arg, target, isnull);
}

static void
save_write_input(TupleTableSlot *slot, void *arg)
{
	tuplestore_puttupleslot(arg, slot);
}

static void
consume_write_page(GqlQueryPlan *plan, TupleDesc desc, Tuplestorestate *store,
				   void (*emit) (TupleTableSlot *, void *), void *arg)
{
	EphemeralNamedRelationData input = {
		.md = {
			.name = GQL_WRITE_INPUT,
			.tupdesc = desc,
			.enrtype = ENR_NAMED_TUPLESTORE,
			.enrtuples = tuplestore_tuple_count(store)
		},
		.reldata = store
	};
	Portal		portal;
	TupleTableSlot *slot = MakeSingleTupleTableSlot(desc, &TTSOpsHeapTuple);

	if (SPI_register_relation(&input) != SPI_OK_REL_REGISTER)
		elog(ERROR, "could not register GQL write page input");
	portal = open_query_cursor(plan, plan->write_page_sql, 0, plan->nargs);
	for (;;)
	{
		uint64		fetched;

		CHECK_FOR_INTERRUPTS();
		SPI_cursor_fetch(portal, true, 128);
		fetched = SPI_processed;
		for (uint64 i = 0; i < fetched; i++)
		{
			ExecStoreHeapTuple(SPI_tuptable->vals[i], slot, false);
			emit(slot, arg);
			ExecClearTuple(slot);
		}
		SPI_freetuptable(SPI_tuptable);
		if (fetched == 0)
			break;
	}
	ExecDropSingleTupleTableSlot(slot);
	SPI_cursor_close(portal);
	if (SPI_unregister_relation(GQL_WRITE_INPUT) != SPI_OK_REL_UNREGISTER)
		elog(ERROR, "could not unregister GQL write page input");
	tuplestore_end(store);
}

static void
collect_mutation_targets(const GqlQuery *query, GqlQueryPlan *plan, int max_states)
{
	/*
	 * Execute the read-side pattern search for a data-modifying query
	 * (SET, REMOVE, or DELETE), rank and deduplicate matched element IDs
	 * according to the path selector and pagination window, and bind the
	 * resulting target ID array into the mutation plan parameters.
	 */
	const GqlPattern *pattern = &query->patterns[0];
	int			arg = plan->mutation_ids_arg - 1;
	Oid			graphid = get_element_type(plan->types[arg]);
	bool		has_page = plan->write_page_sql != NULL;
	bool		segmented = gql_segmented_path(query);
	bool		rank_matches = pattern->selector != GQL_SELECT_ALL_PATHS || (has_page && segmented);
	bool		match_key = rank_matches && segmented;
	int			columns = 1 + list_length(query->input_page.order_by);
	int			states = 0;
	HASHCTL		ctl = {.keysize = sizeof(int64), .entrysize = sizeof(int64),
					   .hcxt = CurrentMemoryContext};
	HTAB	   *targets = hash_create("GQL mutation targets", 128, &ctl, HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	SortSupportData match_support[4] = {0};
	TupleDesc	match_desc = NULL;
	Tuplesortstate *matches = NULL;
	Tuplestorestate *page_input = NULL;
	TupleTableSlot *match_input = NULL;
	HASH_SEQ_STATUS scan;
	int64	   *id;
	int			count = 0;
	Datum	   *ids;
	Portal		portal;

	CommandCounterIncrement();
	PushActiveSnapshot(GetTransactionSnapshot());
	if (plan->alternative_budget_arg != 0)
		plan->values[plan->alternative_budget_arg - 1] = Int64GetDatum((int64) max_states + 1);
	portal = SPI_cursor_open_with_args(NULL, plan->mutation_match_sql, plan->nargs, plan->types,
									  plan->values, plan->nulls, true, 0);
	if (portal == NULL)
		elog(ERROR, "could not open GQL mutation MATCH cursor");
	if (portal->tupDesc->natts != columns + 1 + (rank_matches ? 4 : 0) + match_key ||
		TupleDescAttr(portal->tupDesc, 0)->atttypid != graphid ||
		TupleDescAttr(portal->tupDesc, columns)->atttypid != BOOLOID)
		elog(ERROR, "unexpected GQL mutation MATCH result");
	if (rank_matches || has_page)
		match_desc = CreateTupleDescCopy(portal->tupDesc);
	if (has_page)
		page_input = tuplestore_begin_heap(false, false, work_mem);
	if (rank_matches)
	{
		matches = begin_path_match_sort(match_desc, columns, match_key ? match_support : NULL);
		match_input = MakeSingleTupleTableSlot(match_desc, &TTSOpsHeapTuple);
	}
	for (;;)
	{
		uint64		fetched;

		CHECK_FOR_INTERRUPTS();
		SPI_cursor_fetch(portal, true, Min(128, max_states - states + 1));
		fetched = SPI_processed;
		for (uint64 i = 0; i < fetched; i++)
		{
			HeapTuple	tuple = SPI_tuptable->vals[i];
			bool		isnull;
			Datum		matched;
			Datum		target;

			check_path_state_bound(&states, max_states);
			matched = SPI_getbinval(tuple, SPI_tuptable->tupdesc, columns + 1, &isnull);
			if (isnull || !DatumGetBool(matched))
				continue;
			if (matches != NULL)
			{
				put_sort_tuple(matches, match_input, tuple);
				continue;
			}
			if (page_input != NULL)
			{
				tuplestore_puttuple(page_input, tuple);
				continue;
			}
			target = SPI_getbinval(tuple, SPI_tuptable->tupdesc, 1, &isnull);
			save_mutation_target(targets, target, isnull);
		}
		SPI_freetuptable(SPI_tuptable);
		if (fetched == 0)
			break;
	}
	SPI_cursor_close(portal);
	if (matches != NULL)
	{
		ExecDropSingleTupleTableSlot(match_input);
		finish_path_matches(matches, match_desc, columns, pattern->selector, pattern->selector_count,
							match_key ? &match_support[3] : NULL,
							has_page ? save_write_input : save_selected_mutation_target,
							has_page ? (void *) page_input : targets);
	}
	if (has_page)
		consume_write_page(plan, match_desc, page_input, save_selected_mutation_target, targets);
	if (match_desc != NULL)
		FreeTupleDesc(match_desc);
	PopActiveSnapshot();

	ids = palloc_array(Datum, hash_get_num_entries(targets));
	hash_seq_init(&scan, targets);
	while ((id = hash_seq_search(&scan)) != NULL)
	{
		CHECK_FOR_INTERRUPTS();
		ids[count++] = Int64GetDatum(*id);
	}
	plan->values[arg] = PointerGetDatum(construct_array(ids, count, graphid,
													  sizeof(int64), true, TYPALIGN_DOUBLE));
	plan->nulls[arg] = ' ';
	pfree(ids);
	hash_destroy(targets);
}

static void
execute_mutation(const GqlQuery *query, GqlQueryPlan *plan, GqlQueryOutput *output,
				 int max_mutations, int max_states)
{
	GqlMutationReceiver receiver = {0};
	SPIExecuteOptions options = {0};
	ParamListInfo parameters = makeParamList(plan->nargs);
	int			status;
	int			i;

	if (plan->mutation_match_sql != NULL)
		collect_mutation_targets(query, plan, max_states);
	receiver.pub.receiveSlot = receive_mutation;
	receiver.pub.rStartup = start_mutations;
	receiver.pub.rShutdown = stop_mutations;
	receiver.pub.rDestroy = destroy_mutations;
	receiver.pub.mydest = DestTuplestore;
	receiver.desc = output->desc;
	receiver.page = &output->page;
	receiver.sort = output->sort;
	receiver.result_input = output->result_input;
	receiver.max_mutations = max_mutations;
	receiver.max_states = max_states;
	receiver.detach_sql = plan->detach_sql;
	receiver.graphid_array = plan->graphid_array;
	receiver.has_receipts = plan->mutation_limit_arg != 0;
	receiver.deleting = query->mutation == GQL_MUTATION_DELETE;
	if (receiver.has_receipts)
		plan->values[plan->mutation_limit_arg - 1] = Int32GetDatum(max_mutations);
	if (plan->path_budget_arg != 0)
		plan->values[plan->path_budget_arg - 1] = Int64GetDatum((int64) max_states + 1);
	for (i = 0; i < plan->nargs; i++)
	{
		parameters->params[i].value = plan->values[i];
		parameters->params[i].isnull = plan->nulls[i] == 'n';
		parameters->params[i].pflags = PARAM_FLAG_CONST;
		parameters->params[i].ptype = plan->types[i];
	}
	/* A receiver bounds RETURNING while it is produced, not after buffering SPI rows. */
	options.params = parameters;
	options.must_return_tuples = true;
	options.dest = &receiver.pub;
	status = SPI_execute_extended(plan->sql, &options);
	if (receiver.has_receipts ? status != SPI_OK_SELECT :
		(status != SPI_OK_INSERT_RETURNING && status != SPI_OK_UPDATE_RETURNING && status != SPI_OK_DELETE_RETURNING))
		elog(ERROR, "could not execute GQL mutation: %s", SPI_result_code_string(status));
}

static SPIPlanPtr
prepare_insert_sql(GqlQueryPlan *plan, const char *sql)
{
	SPIPlanPtr	stmt = SPI_prepare(sql, plan->nargs, plan->types);

	if (stmt == NULL)
		elog(ERROR, "could not prepare GQL INSERT: %s", SPI_result_code_string(SPI_result));
	return stmt;
}

static void
execute_insert_sql(GqlQueryPlan *plan, SPIPlanPtr stmt, Snapshot snapshot,
				   bool read_only, int expected)
{
	int			status = SPI_execute_snapshot(stmt, plan->values, plan->nulls, snapshot,
											  InvalidSnapshot, read_only, true, 0);

	if (status != expected)
		elog(ERROR, "could not execute GQL INSERT: %s", SPI_result_code_string(status));
}

static void
load_insert_bindings(GqlQueryPlan *plan, const GqlInsertStage *stage, HeapTuple tuple,
					 TupleDesc desc)
{
	if (desc->natts != insert_stage_natts(stage))
		elog(ERROR, "unexpected GQL INSERT stage result");
	if (stage->check_endpoints)
	{
		bool		isnull;
		Datum		unchanged = SPI_getbinval(tuple, desc, stage->ncolumns + 1, &isnull);

		if (isnull || !DatumGetBool(unchanged))
			ereport(ERROR,
					(errcode(ERRCODE_TRIGGERED_DATA_CHANGE_VIOLATION),
					 errmsg("a trigger changed an edge endpoint in a GQL pattern INSERT")));
	}
	for (int i = 0; i < stage->ncolumns; i++)
	{
		Form_pg_attribute attr = TupleDescAttr(desc, i);
		int			index = stage->columns[i] - 1;
		bool		isnull;
		Datum		value = SPI_getbinval(tuple, desc, i + 1, &isnull);

		if (attr->atttypid != plan->types[index] || isnull)
			elog(ERROR, "unexpected GQL INSERT binding value");
		plan->values[index] = value;
		plan->nulls[index] = ' ';
	}
}

static int
insert_match_position(HeapTuple tuple, HeapTuple *matches, int nbindings, TupleDesc desc, SortSupport support)
{
	int			low = 0;
	int			high = nbindings;
	bool		isnull;
	Datum		key = heap_getattr(tuple, desc->natts, desc, &isnull);

	if (isnull)
		elog(ERROR, "unexpected null GQL INSERT match key");
	/* Keep only distinct bindings, in key order for bounded lookups. */
	while (low < high)
	{
		int			mid = low + (high - low) / 2;
		Datum		prior = heap_getattr(matches[mid], desc->natts, desc, &isnull);
		int			cmp = ApplySortComparator(key, false, prior, isnull, support);

		if (cmp == 0)
			return -1;
		if (cmp < 0)
			high = mid;
		else
			low = mid + 1;
	}
	return low;
}

typedef struct GqlInsertMatches
{
	HeapTuple  *tuples;
	int			count;
	int			limit;
} GqlInsertMatches;

static void
check_insert_binding_bound(const GqlInsertMatches *saved)
{
	if (saved->count != saved->limit)
		return;
	if (saved->limit == 1)
		ereport(ERROR,
				(errcode(ERRCODE_CARDINALITY_VIOLATION),
				 errmsg("GQL INSERT MATCH returned more than one binding"),
				 errhint("Refine MATCH to select at most one row.")));
	ereport(ERROR,
			(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
			 errmsg("GQL INSERT MATCH exceeded max_bindings (%d)", saved->limit)));
}

static void
save_selected_insert_match(TupleTableSlot *slot, void *arg)
{
	GqlInsertMatches *saved = arg;

	check_insert_binding_bound(saved);
	saved->tuples[saved->count++] = ExecCopySlotHeapTuple(slot);
}

static int
collect_insert_matches(GqlQueryPlan *plan, Snapshot snapshot, HeapTuple *matches, TupleDesc *desc,
					   int max_bindings, int max_states)
{
	/*
	 * Evaluate the preceding MATCH stage of a MATCH ... INSERT pipeline
	 * under the given snapshot, applying path selection and pagination to
	 * materialize the ordered array of input binding tuples for insertion.
	 */
	const GqlInsertStage *stage = &plan->insert->match;
	GqlInsertMatches saved = {.tuples = matches, .limit = max_bindings};
	SortSupportData key_support = {0};
	SortSupportData match_support[4] = {0};
	Tuplesortstate *selection = NULL;
	Tuplestorestate *page_input = NULL;
	TupleTableSlot *match_input = NULL;
	int			columns = stage->ncolumns + stage->nkeys;
	int			limit_arg = plan->insert->match_limit_arg;
	int			states = 0;
	Portal		portal;

	if (limit_arg != 0)
		plan->values[limit_arg - 1] = Int32GetDatum(max_bindings + 1);
	if (stage->check_path_budget)
		plan->values[plan->path_budget_arg - 1] = Int64GetDatum((int64) max_states + 1);
	PushActiveSnapshot(snapshot);
	portal = SPI_cursor_open_with_args(NULL, stage->sql, plan->nargs, plan->types,
									  plan->values, plan->nulls, true, 0);
	if (portal == NULL)
		elog(ERROR, "could not open GQL INSERT MATCH cursor");
	if (portal->tupDesc->natts != insert_stage_natts(stage) ||
		(stage->match_filter && TupleDescAttr(portal->tupDesc, columns)->atttypid != BOOLOID))
		elog(ERROR, "unexpected GQL INSERT MATCH result");
	*desc = CreateTupleDescCopy(portal->tupDesc);
	if (plan->write_page_sql != NULL)
		page_input = tuplestore_begin_heap(false, false, work_mem);
	if (stage->rank_matches)
	{
		selection = begin_path_match_sort(*desc, columns, stage->match_key ? match_support : NULL);
		match_input = MakeSingleTupleTableSlot(*desc, &TTSOpsHeapTuple);
	}
	else if (stage->match_key)
	{
		Form_pg_attribute attr = TupleDescAttr(*desc, (*desc)->natts - 1);
		Oid			order;

		get_sort_group_operators(attr->atttypid, true, false, false, &order, NULL, NULL, NULL);
		key_support.ssup_cxt = CurrentMemoryContext;
		key_support.ssup_collation = attr->attcollation;
		PrepareSortSupportFromOrderingOp(order, &key_support);
	}
	for (;;)
	{
		uint64		fetched;

		CHECK_FOR_INTERRUPTS();
		SPI_cursor_fetch(portal, true, stage->check_path_budget ? 128 :
						 Min(128, stage->match_filter ? max_states - states + 1 : max_bindings - saved.count + 1));
		fetched = SPI_processed;
		for (uint64 i = 0; i < fetched; i++)
		{
			HeapTuple	tuple = SPI_tuptable->vals[i];
			int			position = saved.count;

			if (stage->match_filter)
			{
				bool		isnull;
				Datum		matched;

				if (stage->check_path_budget)
				{
					Datum		exhausted = SPI_getbinval(tuple, *desc, columns + 2, &isnull);

					if (isnull)
						elog(ERROR, "unexpected null GQL INSERT path budget result");
					if (DatumGetBool(exhausted))
						path_state_limit_exceeded(max_states);
				}
				else
					check_path_state_bound(&states, max_states);
				matched = SPI_getbinval(tuple, *desc, columns + 1, &isnull);
				if (isnull || !DatumGetBool(matched))
					continue;
			}
			if (selection != NULL)
			{
				put_sort_tuple(selection, match_input, tuple);
				continue;
			}
			if (page_input != NULL)
			{
				tuplestore_puttuple(page_input, tuple);
				continue;
			}
			if (stage->match_key)
			{
				position = insert_match_position(tuple, matches, saved.count, *desc, &key_support);
				if (position < 0)
					continue;
			}
			check_insert_binding_bound(&saved);
			if (position < saved.count)
				memmove(&matches[position + 1], &matches[position], (saved.count - position) * sizeof(*matches));
			matches[position] = heap_copytuple(tuple);
			saved.count++;
		}
		SPI_freetuptable(SPI_tuptable);
		if (fetched == 0)
			break;
	}
	SPI_cursor_close(portal);
	if (selection != NULL)
	{
		ExecDropSingleTupleTableSlot(match_input);
		finish_path_matches(selection, *desc, columns, stage->selector, stage->selector_count,
							stage->match_key ? &match_support[3] : NULL,
							page_input != NULL ? save_write_input : save_selected_insert_match,
							page_input != NULL ? (void *) page_input : &saved);
	}
	if (page_input != NULL)
		consume_write_page(plan, *desc, page_input, save_selected_insert_match, &saved);
	PopActiveSnapshot();
	return saved.count;
}

static void
lock_insert_endpoints(GqlQueryPlan *plan, HeapTuple *matches, TupleDesc desc, int nbindings, Snapshot snapshot)
{
	GqlInsertPlan *insert = plan->insert;
	int			index = insert->lock_arg - 1;
	Oid			graphid = get_element_type(plan->types[index]);
	Datum	   *ids = palloc_array(Datum, (Size) nbindings * (Size) insert->nlock_columns);
	int			count = 0;
	SPIPlanPtr	stmt;
	bool		isnull;
	Datum		all_locked;

	for (int i = 0; i < nbindings; i++)
		for (int j = 0; j < insert->nlock_columns; j++)
		{
			ids[count++] = SPI_getbinval(matches[i], desc, insert->lock_columns[j], &isnull);
			if (isnull)
				elog(ERROR, "unexpected null GQL INSERT endpoint");
		}
	plan->values[index] = PointerGetDatum(construct_array(ids, count, graphid,
														  sizeof(int64), true, TYPALIGN_DOUBLE));
	plan->nulls[index] = ' ';
	pfree(ids);
	stmt = prepare_insert_sql(plan, insert->lock_sql);
	execute_insert_sql(plan, stmt, snapshot, false, SPI_OK_SELECT);
	if (SPI_processed != 1)
		elog(ERROR, "unexpected GQL INSERT endpoint lock result");
	all_locked = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	if (isnull)
		elog(ERROR, "unexpected null GQL INSERT endpoint lock result");
	if (!DatumGetBool(all_locked))
		ereport(ERROR,
				(errcode(ERRCODE_FOREIGN_KEY_VIOLATION),
				 errmsg("edge endpoints must be visible nodes in the selected graph")));
	SPI_freetuptable(SPI_tuptable);
	SPI_freeplan(stmt);
}

static void
free_insert_bindings(GqlQueryPlan *plan, const GqlInsertStage *stage, SPITupleTable *values)
{
	for (int i = 0; i < stage->ncolumns; i++)
	{
		int			index = stage->columns[i] - 1;

		plan->values[index] = (Datum) 0;
		plan->nulls[index] = 'n';
	}
	SPI_freetuptable(values);
}

static void
execute_pattern_insert(GqlQueryPlan *plan, GqlQueryOutput *output, bool distinct,
					   int max_mutations, int max_bindings, int max_states)
{
	GqlInsertPlan *insert = plan->insert;
	GqlResultPage *page = &output->page;
	Snapshot	snapshot;
	HeapTuple	matches[GQL_INSERT_MAX_BINDINGS];
	TupleDesc	match_desc = NULL;
	SPIPlanPtr	writes[GQL_FIXED_MAX_ENTITIES];
	SPIPlanPtr	properties = NULL;
	SPIPlanPtr	project;
	int			nbindings = 1;

	/* A read-only MATCH cursor needs the current command ID in its pinned snapshot. */
	if (insert->match.sql != NULL)
		CommandCounterIncrement();
	/* Keep MATCH's command ID even when later write stages and triggers advance it. */
	PushCopiedSnapshot(GetTransactionSnapshot());
	snapshot = RegisterSnapshot(GetActiveSnapshot());
	PopActiveSnapshot();
	if (insert->match.sql != NULL)
	{
		nbindings = collect_insert_matches(plan, snapshot, matches, &match_desc, max_bindings, max_states);
		if (nbindings == 0)
			goto cleanup;
	}
	if (nbindings * insert->nwrites > max_mutations)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL query exceeded max_mutations (%d)", max_mutations),
				 errdetail("The INSERT patterns create %d nodes and edges.", nbindings * insert->nwrites)));
	if (!distinct && output->result_input == NULL)
	{
		int			rows = (int) gql_page_size(nbindings, page->window.offset, page->window.limit);

		check_row_bound(rows, page);
	}
	if (insert->lock_sql != NULL)
	{
		/* A standalone INSERT has one implicit binding but no MATCH tuples. */
		if (match_desc == NULL)
			elog(ERROR, "GQL INSERT endpoint locks require a MATCH input");
		lock_insert_endpoints(plan, matches, match_desc, nbindings, snapshot);
	}

	if (insert->property_inputs.sql != NULL)
		properties = prepare_insert_sql(plan, insert->property_inputs.sql);
	for (int i = 0; i < insert->nwrites; i++)
		writes[i] = prepare_insert_sql(plan, insert->writes[i].sql);
	project = prepare_insert_sql(plan, plan->sql);
	for (int i = 0; i < nbindings; i++)
	{
		SPITupleTable *images[GQL_FIXED_MAX_ENTITIES];
		SPITupleTable *property_inputs = NULL;

		CHECK_FOR_INTERRUPTS();
		if (match_desc != NULL)
			load_insert_bindings(plan, &insert->match, matches[i], match_desc);
		if (properties != NULL)
		{
			/* Resolve group properties against the pinned MATCH image, not the DML snapshot. */
			execute_insert_sql(plan, properties, snapshot, true, SPI_OK_SELECT);
			if (SPI_processed != 1)
				elog(ERROR, "unexpected GQL INSERT property input result");
			property_inputs = SPI_tuptable;
			load_insert_bindings(plan, &insert->property_inputs, property_inputs->vals[0],
								 property_inputs->tupdesc);
		}
		for (int j = 0; j < insert->nwrites; j++)
		{
			execute_insert_sql(plan, writes[j], snapshot, false, SPI_OK_INSERT_RETURNING);
			if (SPI_processed == 0)
				ereport(ERROR,
						(errcode(ERRCODE_TRIGGERED_DATA_CHANGE_VIOLATION),
						 errmsg("a trigger suppressed an element in a GQL pattern INSERT")));
			if (SPI_processed != 1)
				elog(ERROR, "unexpected GQL INSERT stage result");
			images[j] = SPI_tuptable;
			load_insert_bindings(plan, &insert->writes[j], images[j]->vals[0], images[j]->tupdesc);
		}
		execute_insert_sql(plan, project, snapshot, true, SPI_OK_SELECT);
		if (SPI_processed != 1)
			elog(ERROR, "unexpected GQL INSERT projection result");
		if (output->result_input != NULL)
			check_mutation_desc(SPI_tuptable->tupdesc, output->desc, 0);
		emit_result_tuple(output, SPI_tuptable->vals[0]);
		SPI_freetuptable(SPI_tuptable);

		/* Stage parameters borrow their values from these tuples. */
		for (int j = 0; j < insert->nwrites; j++)
			free_insert_bindings(plan, &insert->writes[j], images[j]);
		if (property_inputs != NULL)
			free_insert_bindings(plan, &insert->property_inputs, property_inputs);
	}
	SPI_freeplan(project);
	if (properties != NULL)
		SPI_freeplan(properties);
	for (int i = 0; i < insert->nwrites; i++)
		SPI_freeplan(writes[i]);
cleanup:
	if (match_desc != NULL)
	{
		for (int i = 0; i < nbindings; i++)
			heap_freetuple(matches[i]);
		FreeTupleDesc(match_desc);
	}
	UnregisterSnapshot(snapshot);
}

static char *
role_home_graph(Relation settings, Oid role, Oid database)
{
	static const char prefix[] = GQL_HOME_GRAPH_SETTING "=";
	ScanKeyData keys[2];
	SysScanDesc scan;
	HeapTuple	tuple;
	char	   *graph = NULL;

	ScanKeyInit(&keys[0], Anum_pg_db_role_setting_setdatabase, BTEqualStrategyNumber,
				F_OIDEQ, ObjectIdGetDatum(database));
	ScanKeyInit(&keys[1], Anum_pg_db_role_setting_setrole, BTEqualStrategyNumber,
				F_OIDEQ, ObjectIdGetDatum(role));
	scan = systable_beginscan(settings, DbRoleSettingDatidRolidIndexId, true, NULL, lengthof(keys), keys);
	tuple = systable_getnext(scan);
	if (HeapTupleIsValid(tuple))
	{
		bool		isnull;
		Datum		config = heap_getattr(tuple, Anum_pg_db_role_setting_setconfig,
										  RelationGetDescr(settings), &isnull);

		if (!isnull)
		{
			ArrayIterator entries = array_create_iterator(DatumGetArrayTypeP(config), 0, NULL);
			Datum		entry;

			while (array_iterate(entries, &entry, &isnull))
			{
				char	   *value;

				if (isnull)
					continue;
				value = TextDatumGetCString(entry);
				if (strncmp(value, prefix, sizeof(prefix) - 1) == 0)
					graph = pstrdup(value + sizeof(prefix) - 1);
				pfree(value);
				if (graph != NULL)
					break;
			}
			array_free_iterator(entries);
		}
	}
	systable_endscan(scan);
	return graph;
}

static const char *
configured_home_graph(Oid role)
{
	Relation	settings = table_open(DbRoleSettingRelationId, AccessShareLock);
	char	   *graph = role_home_graph(settings, role, MyDatabaseId);

	if (graph == NULL)
		graph = role_home_graph(settings, role, InvalidOid);
	table_close(settings, AccessShareLock);
	if (graph == NULL || graph[0] == '\0')
		return NULL;
	if (gql_identifier_too_long(graph, strlen(graph)))
		ereport(ERROR,
				(errcode(ERRCODE_NAME_TOO_LONG),
				 errmsg("the GQL home graph name exceeds %d characters", GQL_MAX_IDENTIFIER_CHARS)));
	return graph;
}

const char *
gql_home_graph_name(Oid role)
{
	const char *graph = configured_home_graph(OidIsValid(role) ? role : GetUserId());

	if (graph == NULL)
		ereport(ERROR,
				(errcode(OidIsValid(role) ? ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION :
						 ERRCODE_UNDEFINED_OBJECT),
				 errmsg("the current role has no GQL home graph"),
				 OidIsValid(role) ? gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION) : 0,
				 errhint("Set %s for the role with ALTER ROLE ... SET.", GQL_HOME_GRAPH_SETTING)));
	return graph;
}

#include "query_graph_storage.h"

/*
 * §4.7.3(4) and §17.2: a name supplied in the current program must resolve
 * during annotation. A missing name is a syntax/access error, unlike a
 * previously bound reference whose graph was deleted (22G11). Pin the same
 * descriptor for both validation and a subsequent session assignment.
 */
static Oid
resolve_named_request_graph(const char *name, GqlGraphRef *ref)
{
	Oid			id;

	if (name == NULL)
		elog(ERROR, "missing name in GQL graph lookup");
	id = gql_graph_catalog_id(name);
	if (!OidIsValid(id) || !gql_resolve_graph_identity(id, ref) ||
		strcmp(name, ref->name) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
				 errmsg("GQL graph \"%s\" does not exist", name),
				 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
	return id;
}

/* Decode an explicit graph name from a SQL API argument. */
const char *
gql_query_graph_name(Datum value)
{
	Size		size = toast_raw_datum_size(value);

	if (size > VARHDRSZ && size < VARHDRSZ + GQL_IDENTIFIER_BUFSIZE)
	{
		char	   *name = text_to_cstring(DatumGetTextPP(value));

		if (!gql_identifier_too_long(name, strlen(name)))
			return name;
	}
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("GQL graph name must contain 1 to %d characters", GQL_MAX_IDENTIFIER_CHARS)));
	pg_unreachable();
}

GqlGraphRef
gql_validate_query_graph(const char *graph_name, bool writable, Oid auth_role)
{
	GqlGraphRef graph = {.name = graph_name, .auth_role = auth_role};

	if (OidIsValid(auth_role))
		(void) resolve_named_request_graph(graph_name, &graph);
	else
		graph.schema = gql_resolve_graph_storage(graph_name);
	validate_query_graph_storage(&graph, writable);
	return graph;
}

void
gql_resolve_session_graph(GqlGraphRef *ref)
{
	GqlGraphIdentity graph = ref->session_graph;

	ref->session_graph = (GqlGraphIdentity) {0};
	/* Check the instance after acquiring the storage namespace lock.
	 * An OID recycled for a graph with even the same name is stale. */
	if (!gql_resolve_graph_identity(graph.metadata, ref) ||
		strcmp(graph.instance, gql_graph_identity(graph.metadata).instance) != 0)
		ereport(ERROR,
				(errcode(GQL_STATUS_REFERENT_DELETED),
				 errmsg("the GQL session graph no longer exists"),
				 gql_status_detail(GQL_STATUS_REFERENT_DELETED)));
	validate_query_graph_storage(ref, false);
}

static void
report_deleted_element_reference(void)
{
	ereport(ERROR,
			(errcode(GQL_STATUS_REFERENT_DELETED),
			 errmsg("the GQL element reference no longer has a referent"),
			 gql_status_detail(GQL_STATUS_REFERENT_DELETED)));
}

static void
report_invisible_element_reference(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
			 errmsg("no GQL element is visible for this reference"),
			 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
}

static Datum
lookup_element_reference(const GqlGraphRef *graph, GqlElementReference *ref, text *key,
						 const GqlValueType *constraint, bool *isnull, MemoryContext caller)
{
	bool		issue = !key && !constraint;
	const char *table = ref->node ? "nodes" : "edges";
	const char *name = quote_qualified_identifier(graph->schema, table);
	const char *from;
	Oid			types[] = {gql_type_oid("graphid"), UUIDOID, TEXTOID};
	Datum		args[] = {Int64GetDatum(ref->id), UUIDPGetDatum(&ref->incarnation), PointerGetDatum(key)};
	char	   *sql;
	HeapTuple	tuple;
	TupleDesc	desc;
	pg_uuid_t  *incarnation;
	Datum		result = (Datum) 0;

	if (ref->node)
		from = psprintf("FROM %s AS r", name);
	else
	{
		const char *nodes = quote_qualified_identifier(graph->schema, "nodes");

		from = psprintf("FROM %s AS r JOIN %s AS s ON s.id OPERATOR(gql.=) r.source"
						" JOIN %s AS t ON t.id OPERATOR(gql.=) r.target", name, nodes, nodes);
	}
	if (issue)
		sql = psprintf("SELECT r._incarnation %s WHERE r.id OPERATOR(gql.=) $1", from);
	else
	{
		StringInfoData query;

		initStringInfo(&query);
		appendStringInfoString(&query, "SELECT r._incarnation, CASE WHEN r._incarnation OPERATOR(pg_catalog.=) $2 THEN ");
		if (constraint)
			gql_emit_element_constraint(&query, graph, constraint);
		else
			appendStringInfoString(&query, "gql.get_property_scalar(r.properties, $3)");
		appendStringInfo(&query, " END %s WHERE r.id OPERATOR(gql.=) $1", from);
		sql = query.data;
	}
	if (SPI_execute_with_args(sql, issue ? 1 : constraint ? 2 : lengthof(types),
							  types, args, NULL, true, 1) != SPI_OK_SELECT)
		elog(ERROR, "could not read a GQL element reference");
	if (SPI_processed == 0)
	{
		Oid			schema = get_namespace_oid(graph->schema, false);

		/* Do not distinguish an absent row from one hidden by RLS, even at an endpoint. */
		if (issue ||
			check_enable_rls(get_relname_relid(table, schema), InvalidOid, false) == RLS_ENABLED ||
			(!ref->node &&
			 check_enable_rls(get_relname_relid("nodes", schema), InvalidOid, false) == RLS_ENABLED))
			report_invisible_element_reference();
		report_deleted_element_reference();
	}
	tuple = SPI_tuptable->vals[0];
	desc = SPI_tuptable->tupdesc;
	incarnation = DatumGetUUIDP(SPI_getbinval(tuple, desc, 1, isnull));
	if (*isnull)
		elog(ERROR, "GQL element incarnation is null");
	if (issue)
		ref->incarnation = *incarnation;
	else
	{
		if (memcmp(incarnation->data, ref->incarnation.data, UUID_LEN) != 0)
			report_deleted_element_reference();
		result = SPI_getbinval(tuple, desc, 2, isnull);
		if (!*isnull && !constraint)
		{
			MemoryContext old = MemoryContextSwitchTo(caller);

			result = PointerGetDatum(DatumGetByteaPCopy(result));
			MemoryContextSwitchTo(old);
		}
	}
	SPI_freetuptable(SPI_tuptable);
	return result;
}

static Datum
pack_element_reference(FunctionCallInfo fcinfo, bool node)
{
	MemoryContext caller = CurrentMemoryContext;
	const char *name = text_to_cstring(PG_GETARG_TEXT_PP(0));
	GqlElementReference ref = {.system = GetSystemIdentifier(), .database = MyDatabaseId,
		.id = PG_GETARG_INT64(1), .node = node};
	GqlGraphRef graph = {.auth_role = GetSessionUserId()};
	bool		isnull;

	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for a GQL element reference");
	ref.graph = gql_graph_catalog_id(name);
	if (!OidIsValid(ref.graph) || !gql_resolve_graph_identity(ref.graph, &graph) ||
		strcmp(name, graph.name) != 0)
		report_invisible_element_reference();
	validate_query_graph_storage(&graph, false);
	if (!OidIsValid(graph.reference_graph))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL element reference parameters require a native-typed-v3 graph")));
	(void) lookup_element_reference(&graph, &ref, NULL, NULL, &isnull, caller);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not close SPI for a GQL element reference");
	PG_RETURN_BYTEA_P(gql_pack_element_reference(&ref));
}

/* A SELECT policy can call a SQL packer while the request is active.
 * Keep SQLSTATE and DETAIL, but do not attribute failures in graph
 * resolution, privilege checks or reference creation to the request.
 * A policy may catch the error and let the request continue. */
static Datum
pack_sql_element_reference(FunctionCallInfo fcinfo, bool node)
{
	GqlRequestContext *request = current_request;
	Datum		result;

	if (request == NULL || request->host_sql)
		return pack_element_reference(fcinfo, node);

	PG_TRY();
	{
		request->host_sql = true;
		result = pack_element_reference(fcinfo, node);
	}
	PG_FINALLY();
	{
		request->host_sql = false;
	}
	PG_END_TRY();
	return result;
}

Datum
pg_gql_pack_node_reference(PG_FUNCTION_ARGS)
{
	return pack_sql_element_reference(fcinfo, true);
}

Datum
pg_gql_pack_edge_reference(PG_FUNCTION_ARGS)
{
	return pack_sql_element_reference(fcinfo, false);
}

Datum
pg_gql_matched_element_reference(PG_FUNCTION_ARGS)
{
	GqlElementReference ref = {.system = GetSystemIdentifier(), .database = MyDatabaseId,
		.graph = PG_GETARG_OID(0), .id = PG_GETARG_INT64(1),
		.incarnation = *PG_GETARG_UUID_P(2), .node = PG_GETARG_BOOL(3)};

	/* No lookup: every field comes from the already-qualified MATCH row. */
	PG_RETURN_BYTEA_P(gql_pack_element_reference(&ref));
}

static Datum
read_reference(const bytea *value, text *key, GqlValueType *constraint, bool *isnull)
{
	MemoryContext caller = CurrentMemoryContext;
	GqlElementReference ref;
	GqlGraphRef graph = {.auth_role = GetSessionUserId()};
	Datum		result;

	if (!gql_element_reference_view(value, &ref))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("a GQL property reference requires an element reference value")));
	if (ref.system != GetSystemIdentifier() || ref.database != MyDatabaseId)
		report_deleted_element_reference();
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL property access");
	if (!gql_resolve_graph_identity(ref.graph, &graph))
		report_deleted_element_reference();
	validate_query_graph_storage(&graph, false);
	if (!OidIsValid(graph.reference_graph))
		report_deleted_element_reference();
	if (constraint && constraint->family != (ref.node ? GQL_TYPED_NODE : GQL_TYPED_EDGE))
		ereport(ERROR, (errcode(ERRCODE_DATATYPE_MISMATCH), errmsg("wrong GQL reference base type")));
	result = lookup_element_reference(&graph, &ref, key, constraint, isnull, caller);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not close SPI for GQL property access");
	MemoryContextSwitchTo(caller);
	return result;
}

Datum
gql_read_reference_property(const bytea *value, text *key, bool *isnull)
{
	return read_reference(value, key, NULL, isnull);
}

Datum
pg_gql_reference_is_typed(PG_FUNCTION_ARGS)
{
	GqlValueType *constraint = gql_parse_element_constraint(text_to_cstring(PG_GETARG_TEXT_PP(1)));
	bool		isnull;
	Datum		result = read_reference(PG_GETARG_BYTEA_PP(0), NULL, constraint, &isnull);

	PG_RETURN_BOOL(!isnull && DatumGetBool(result));
}

Datum
pg_gql_reference_property(PG_FUNCTION_ARGS)
{
	bool		isnull;
	Datum		result = gql_read_reference_property(PG_GETARG_BYTEA_PP(0), PG_GETARG_TEXT_PP(1), &isnull);

	if (isnull)
		PG_RETURN_NULL();
	return result;
}

/* The session dictionary holds JSON scalars, arrays of table rows, and
 * private graph handles. Never expose a graph handle as a scalar value. */
static Jsonb *
session_item(Jsonb *values, const char *name)
{
	JsonbValue	found;

	if (name == NULL)
		elog(ERROR, "missing GQL session parameter name");
	if (!values || !getKeyJsonValueFromContainer(&values->root, name, strlen(name), &found))
		return NULL;
	return JsonbValueToJsonb(&found);
}

/* Private session encoding. A scalar JSON null denotes Boolean UNKNOWN.
 * A null text or exact number carries an empty string or its scale under
 * the key "null". Graph handles have separate keys and tables are arrays. */
static bool
session_null_marker(Jsonb *item, JsonbValue *marker)
{
	return JB_ROOT_IS_OBJECT(item) &&
		getKeyJsonValueFromContainer(&item->root, "null", 4, marker) != NULL;
}

/* A supplied int4 has a bounded domain even when its value is NULL.
 * A bare JSON number denotes a general decimal and cannot encode that. */
static bool
session_int_marker(Jsonb *item, JsonbValue *number)
{
	return JB_ROOT_IS_OBJECT(item) &&
		getKeyJsonValueFromContainer(&item->root, "int4", 4, number) != NULL;
}

static Jsonb *
session_integer(int32 value, bool isnull)
{
	GqlJsonbState state = {0};
	JsonbValue	key = {.type = jbvString};
	JsonbValue	number = {.type = jbvNull};

	if (!isnull)
	{
		number.type = jbvNumeric;
		number.val.numeric = int64_to_numeric(value);
	}
	key.val.string.val = "int4";
	key.val.string.len = 4;
	pushJsonbValue(&state, WJB_BEGIN_OBJECT, NULL);
	pushJsonbValue(&state, WJB_KEY, &key);
	pushJsonbValue(&state, WJB_VALUE, &number);
	return gql_finish_jsonb(&state, WJB_END_OBJECT);
}

bool
gql_session_has_parameter(const char *name)
{
	JsonbValue	value;

	return request_session.values &&
		getKeyJsonValueFromContainer(&request_session.values->root, name, strlen(name), &value) != NULL;
}

#define GQL_INPUT_TYPE(name) gql_type_oid(#name)
#include "parameter_binding.h"
#undef GQL_INPUT_TYPE

/* §§20.4 SR3 and 22.1 SR5 d) ii). Resolve the request entry on
 * first reference, before evaluating any expression. Under IW006 an
 * unframed SQL NULL overriding a saved scalar takes its declaration,
 * including the exact scale. Store only that type in the request,
 * never the saved value. With no declaration keep the host convention. */
bool
gql_resolve_session_binding(const char *name, GqlValue *value)
{
	JsonbValue	saved;
	JsonbValue	marker;
	JsonbValue	number;
	bool		is_marker = false;
	bool		plain;
	int			saved_scale;
	int			scale;

	if (!request_session.values ||
		!getKeyJsonValueFromContainer(&request_session.values->root, name, strlen(name), &saved))
		return true;
	plain = !OidIsValid(value->bound_type) && !value->literal &&
		!value->string_scalar && !value->approximate && !value->bound_reference;
	if (saved.type == jbvBinary)
	{
		if (!JsonContainerIsObject(saved.val.binary.data))
			return false;
		if (getKeyJsonValueFromContainer(saved.val.binary.data, "int4", 4, &marker))
		{
			if (plain)
				bind_typed_null_parameter(value, GQL_PROPERTY_INT, 0, InvalidOid);
			return value->bound_type == INT4OID;
		}
		if (!getKeyJsonValueFromContainer(saved.val.binary.data, "null", 4, &marker))
			return false;		/* Neither graph nor table is a scalar. */
		saved = marker;
		is_marker = true;
	}
	if (value->bound_reference || value->approximate || value->bound_type == FLOAT8OID)
		return false;
	if (saved.type == jbvBool || saved.type == jbvNull)
	{
		if (plain)
			bind_typed_null_parameter(value, GQL_PROPERTY_BOOL, 0, InvalidOid);
		return value->bound_type == BOOLOID;
	}
	if (saved.type == jbvString)
	{
		if (plain)
			bind_typed_null_parameter(value, GQL_PROPERTY_STRING, 0, gql_type_oid("property_scalar"));
		return value->string_scalar || (value->bound_isnull &&
										value->bound_type == gql_type_oid("property_scalar"));
	}
	if (saved.type != jbvNumeric)
		return false;

	saved_scale = is_marker ? numeric_int4_opt_error(saved.val.numeric, NULL) :
		DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(saved.val.numeric)));
	if (plain)
		bind_typed_null_parameter(value, GQL_PROPERTY_EXACT, saved_scale, InvalidOid);
	if (value->bound_type == INT4OID)
		scale = 0;
	else if (value->bound_type == NUMERICOID && value->bound_isnull)
		scale = value->bound_exact_scale;
	else if (value->literal && JsonbExtractScalar(&value->literal->root, &number) &&
			 number.type == jbvNumeric)
		scale = DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(number.val.numeric)));
	else
		return false;
	return gql_fits_session_decimal(saved_scale, scale);
}

bool
gql_session_value(const char *name, GqlValue *value)
{
	Jsonb	   *item = session_item(request_session.values, name);
	JsonbValue	scalar;

	if (!item)
		return false;
	if (JB_ROOT_IS_OBJECT(item))
	{
		if (session_int_marker(item, &scalar))
		{
			value->bound_type = INT4OID;
			value->bound_isnull = scalar.type == jbvNull;
			if (!value->bound_isnull)
				value->bound_value = Int32GetDatum(numeric_int4_opt_error(scalar.val.numeric, NULL));
			return true;
		}
		if (!session_null_marker(item, &scalar))
			return false;
		value->bound_isnull = true;
		value->bound_type = scalar.type == jbvNumeric ? NUMERICOID : TEXTOID;
		if (scalar.type == jbvNumeric)
			value->bound_exact_scale = numeric_int4_opt_error(scalar.val.numeric, NULL);
	}
	else if (JsonbExtractScalar(&item->root, &scalar) && scalar.type == jbvNull)
		value->boolean_null = true;
	else
		value->literal = item;
	return true;
}

/* §7.1 SR 6 and §21.2 SR 67. Resolve NULL against the immediately
 * preceding dictionary, including earlier edits in this request. Only
 * the declared family and scale are needed, never the old value. */
static Jsonb *
session_contextual_null(Jsonb *prior)
{
	GqlJsonbState state = {0};
	JsonbValue	key = {.type = jbvString};
	JsonbValue	scalar;

	if (prior && session_int_marker(prior, &scalar))
		return session_integer(0, true);
	if (prior && session_null_marker(prior, &scalar))
		return prior;
	if (!prior || !JsonbExtractScalar(&prior->root, &scalar) ||
		scalar.type == jbvBool || scalar.type == jbvNull)
	{
		/* ID085 defaults to Boolean. Assignment checks below still
		 * reject a scalar being assigned to a graph or table. */
		scalar.type = jbvNull;
		return JsonbValueToJsonb(&scalar);
	}
	if (scalar.type == jbvNumeric)
	{
		int			scale = DatumGetInt32(DirectFunctionCall1(numeric_scale,
															NumericGetDatum(scalar.val.numeric)));

		scalar.val.numeric = int64_to_numeric(scale);
	}
	else
	{
		Assert(scalar.type == jbvString);
		scalar.val.string.val = "";
		scalar.val.string.len = 0;
	}
	key.val.string.val = "null";
	key.val.string.len = 4;
	pushJsonbValue(&state, WJB_BEGIN_OBJECT, NULL);
	pushJsonbValue(&state, WJB_KEY, &key);
	pushJsonbValue(&state, WJB_VALUE, &scalar);
	return gql_finish_jsonb(&state, WJB_END_OBJECT);
}

static GqlGraphIdentity
session_graph_id(Jsonb *item)
{
	GqlGraphIdentity graph = {0};
	JsonbValue	id;
	JsonbValue	instance;

	if (!item || !JB_ROOT_IS_OBJECT(item) ||
		!getKeyJsonValueFromContainer(&item->root, "graph", 5, &id) || id.type != jbvNumeric ||
		!getKeyJsonValueFromContainer(&item->root, "instance", 8, &instance) || instance.type != jbvString ||
		instance.val.string.len <= 0 || instance.val.string.len >= sizeof(graph.instance))
		return graph;
	graph.metadata = (Oid) numeric_int8_opt_error(id.val.numeric, NULL);
	memcpy(graph.instance, instance.val.string.val, instance.val.string.len);
	return graph;
}

GqlGraphIdentity
gql_session_graph_parameter(const char *name)
{
	return session_graph_id(session_item(request_session.values, name));
}

static Jsonb *
session_graph_handle(GqlGraphIdentity graph)
{
	GqlJsonbState state = {0};
	JsonbValue	key = {.type = jbvString};
	JsonbValue	id = {.type = jbvNumeric};
	JsonbValue	instance = {.type = jbvString};

	key.val.string.val = "graph";
	key.val.string.len = 5;
	id.val.numeric = int64_to_numeric(graph.metadata);
	pushJsonbValue(&state, WJB_BEGIN_OBJECT, NULL);
	pushJsonbValue(&state, WJB_KEY, &key);
	pushJsonbValue(&state, WJB_VALUE, &id);
	key.val.string.val = "instance";
	key.val.string.len = 8;
	instance.val.string.val = graph.instance;
	instance.val.string.len = strlen(graph.instance);
	pushJsonbValue(&state, WJB_KEY, &key);
	pushJsonbValue(&state, WJB_VALUE, &instance);
	return gql_finish_jsonb(&state, WJB_END_OBJECT);
}

static bool
session_scalar_type(Jsonb *item, JsonbValue *scalar)
{
	if (session_int_marker(item, scalar))
	{
		/* The caller compares only the family tag, including for NULL. */
		scalar->type = jbvNumeric;
		return true;
	}
	return session_null_marker(item, scalar) || JsonbExtractScalar(&item->root, scalar);
}

static bool
session_assignable(Jsonb *old, Jsonb *value)
{
	JsonbValue	a;
	JsonbValue	b;

	if (session_scalar_type(old, &a))
	{
		if (!session_scalar_type(value, &b))
			return false;
		/* Only a scalar UNKNOWN is stored as a top-level JSON null.
		 * Table cells below retain their separate type checks. */
		return a.type == b.type || (a.type == jbvBool && b.type == jbvNull) ||
			(a.type == jbvNull && b.type == jbvBool);
	}
	if (JB_ROOT_IS_OBJECT(old))
		return JB_ROOT_IS_OBJECT(value) && !session_scalar_type(value, &b);
	/* Constant binding tables contain one record. Compare its column names
	 * and scalar families rather than treating all arrays as interchangeable. */
	if (!JB_ROOT_IS_ARRAY(value) || JB_ROOT_IS_SCALAR(value))
		return false;
	{
		JsonbIterator *left = JsonbIteratorInit(&old->root);
		JsonbIterator *right = JsonbIteratorInit(&value->root);
		JsonbIteratorToken tok;

		do
		{
			tok = JsonbIteratorNext(&left, &a, false);
			if (tok != JsonbIteratorNext(&right, &b, false))
				return false;
			if (tok == WJB_KEY && (a.val.string.len != b.val.string.len ||
								   memcmp(a.val.string.val, b.val.string.val, a.val.string.len)))
				return false;
			if (tok == WJB_VALUE && a.type != b.type)
				return false;
		} while (tok != WJB_DONE);
	}
	return true;
}

/* §7.1 GR 4 c). Keep the target's original scale through reassignments,
 * including NULL, and enforce the same lossless policy as exact stores. */
static Jsonb *
session_numeric_assignment(Jsonb *prior, Jsonb *incoming)
{
	JsonbValue	target;
	JsonbValue	value;
	int			scale;
	Numeric		adjusted;
	bool		integer = session_int_marker(prior, &target);

	if (integer)
		scale = 0;
	else if (session_null_marker(prior, &target) && target.type == jbvNumeric)
		scale = numeric_int4_opt_error(target.val.numeric, NULL);
	else if (JsonbExtractScalar(&prior->root, &target) && target.type == jbvNumeric)
		scale = DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(target.val.numeric)));
	else
		return incoming;
	if (session_int_marker(incoming, &value))
	{
		if (value.type == jbvNull)
			return session_contextual_null(prior);
	}
	else if (session_null_marker(incoming, &value))
		return session_contextual_null(prior);
	else if (!JsonbExtractScalar(&incoming->root, &value) || value.type != jbvNumeric)
		elog(ERROR, "invalid GQL session numeric assignment");
	adjusted = DatumGetNumeric(DirectFunctionCall2(numeric_trunc, NumericGetDatum(value.val.numeric),
												   Int32GetDatum(scale)));
	if (!DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(value.val.numeric),
										 NumericGetDatum(adjusted))))
		ereport(ERROR, (errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						errmsg("inexact assignment to GQL session parameter"),
						gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
	if (integer)
	{
		bool		overflow = false;
		int32		n = numeric_int4_opt_error(adjusted, &overflow);

		if (overflow)
			ereport(ERROR, (errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
							errmsg("GQL integer session parameter out of range"),
							gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
		return session_integer(n, false);
	}
	value.val.numeric = adjusted;
	return JsonbValueToJsonb(&value);
}

/* §22.1 SR 5 d). The parser records whether a prior command already
 * binds this name. Otherwise a supplied argument shadows the saved value.
 * The caller commits the edited dictionary only after the entire sequence. */
static Jsonb *
session_value_source(const GqlSessionEdit *edit, Jsonb *values, Jsonb *prior)
{
	const GqlValue *v = edit->argument ? &edit->argument->value : NULL;
	JsonbValue	scalar;

	if (!v)
	{
		Jsonb	   *item = session_item(values, edit->name);

		if (item && session_scalar_type(item, &scalar))
			return item;
		ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
						errmsg("expected a GQL scalar parameter \"%s\"", edit->name),
						gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
	}
	if (v->bound_reference || v->approximate || v->bound_type == FLOAT8OID)
		ereport(ERROR, (errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						errmsg("unsupported GQL session parameter type")));
	if (v->literal)
		return v->literal;
	if (v->bound_type == BOOLOID)
	{
		scalar.type = v->bound_isnull ? jbvNull : jbvBool;
		scalar.val.boolean = DatumGetBool(v->bound_value);
	}
	else if (v->bound_type == INT4OID)
		return session_integer(DatumGetInt32(v->bound_value), v->bound_isnull);
	else if (v->bound_type == NUMERICOID)
	{
		scalar.type = jbvNumeric;
		scalar.val.numeric = int64_to_numeric(DatumGetInt32(v->bound_value));
		if (v->bound_isnull)
			scalar.val.numeric = DatumGetNumeric(DirectFunctionCall2(numeric_trunc,
							NumericGetDatum(scalar.val.numeric), Int32GetDatum(v->bound_exact_scale)));
	}
	else if (v->string_scalar || v->bound_isnull)
	{
		scalar.type = jbvString;
		scalar.val.string.val = "";
		scalar.val.string.len = 0;
		if (v->string_scalar)
		{
			GqlPropertyScalar text_value;

			gql_decode_property_scalar(v->string_scalar, &text_value);
			scalar.val.string.val = (char *) text_value.value.string.bytes;
			scalar.val.string.len = text_value.value.string.length;
			if (memchr(scalar.val.string.val, 0, scalar.val.string.len))
				ereport(ERROR, (errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
								errmsg("GQL session text cannot contain U+0000")));
		}
	}
	else
		return session_contextual_null(prior);
	return v->bound_isnull ? session_contextual_null(JsonbValueToJsonb(&scalar)) :
		JsonbValueToJsonb(&scalar);
}

static void
apply_session_edits(const GqlQuery *query, Oid role)
{
	/*
	 * Resolve each edit against the graph and values produced by earlier
	 * edits in this request. A named target stores a copy of a graph handle
	 * or table, while an unnamed graph selection changes the active graph.
	 * Validate access as the requesting role and check assignment types and
	 * size limits before publishing any changes to the session. Only the
	 * final dictionary needs to survive the request memory context.
	 */
	GqlGraphIdentity graph = request_session.graph;
	Jsonb	   *values = request_session.values;
	Jsonb	   *saved = NULL;
	ListCell   *cell;

	foreach(cell, query->session_edits)
	{
		GqlSessionEdit *edit = lfirst(cell);
		GqlExecutionFrame command;
		const char *key_name = edit->target ? edit->target : edit->name;
		Jsonb	   *incoming = edit->literal;
		Jsonb	   *prior = key_name && (edit->target || incoming || edit->kind == GQL_SESSION_NULL) ?
			session_item(values, key_name) : NULL;

		gql_push_frame(&current_request->state, &command);
		if (prior && edit->if_absent)
			goto finish_edit;
		if (edit->kind == GQL_SESSION_RESET_GRAPH)
		{
			const char *home = configured_home_graph(role);

			graph = gql_graph_identity(home == NULL ? InvalidOid : gql_graph_catalog_id(home));
			goto finish_edit;
		}
		if (edit->kind == GQL_SESSION_NULL)
			incoming = session_contextual_null(prior);
		else if (edit->kind == GQL_SESSION_VALUE_REF)
			incoming = session_value_source(edit, values, prior);
		else if (edit->kind == GQL_SESSION_TABLE_REF)
		{
			incoming = session_item(values, edit->name);
			if (!incoming || !JB_ROOT_IS_ARRAY(incoming) || JB_ROOT_IS_SCALAR(incoming))
				ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
								errmsg("expected a GQL binding table parameter"),
								gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
		}
		else if (edit->kind != GQL_SESSION_PARAMETER)
		{
			GqlGraphIdentity id;

			if (edit->kind == GQL_SESSION_CURRENT || edit->kind == GQL_SESSION_GRAPH_REF)
			{
				id = edit->kind == GQL_SESSION_CURRENT ? graph : session_graph_id(session_item(values, edit->name));
				if (!OidIsValid(id.metadata))
					ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
									errmsg("no graph for GQL session reference"),
									gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
				/* §4.4.4: a parameter copy preserves even a stale handle.
				 * Selecting a working graph still checks access and liveness. */
				if (!edit->target)
				{
					GqlGraphRef ref = {.auth_role = role, .session_graph = id};

					gql_resolve_session_graph(&ref);
				}
			}
			else
			{
				const char *name = edit->kind == GQL_SESSION_HOME ? gql_home_graph_name(role) : edit->name;
				GqlGraphRef ref = {.auth_role = role};

				id = gql_graph_identity(resolve_named_request_graph(name, &ref));
				validate_query_graph_storage(&ref, false);
			}
			if (!edit->target)
			{
				graph = id;
				goto finish_edit;
			}
			incoming = session_graph_handle(id);
		}
		if (key_name == NULL)
			values = NULL;
		else if (incoming == NULL)
		{
			if (values != NULL)
				values = DatumGetJsonbP(DirectFunctionCall2(jsonb_delete, JsonbPGetDatum(values),
															CStringGetTextDatum(key_name)));
		}
		else
		{
			GqlJsonbState state = {0};
			JsonbValue	key = {.type = jbvString};
			JsonbValue	payload;
			Jsonb	   *item;

			if (prior && !session_assignable(prior, incoming))
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
						 errmsg("incompatible assignment to GQL session parameter \"%s\"", key_name),
						 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
			if (prior)
				incoming = session_numeric_assignment(prior, incoming);
			key.val.string.val = (char *) key_name;
			key.val.string.len = strlen(key_name);
			pushJsonbValue(&state, WJB_BEGIN_OBJECT, NULL);
			pushJsonbValue(&state, WJB_KEY, &key);
			if (!JsonbExtractScalar(&incoming->root, &payload))
				JsonbToJsonbValue(incoming, &payload);
			pushJsonbValue(&state, WJB_VALUE, &payload);
			item = gql_finish_jsonb(&state, WJB_END_OBJECT);
			values = values == NULL ? item :
				DatumGetJsonbP(DirectFunctionCall2(jsonb_concat, JsonbPGetDatum(values), JsonbPGetDatum(item)));
			if (VARSIZE(values) > GQL_QUERY_MAX_PARAMETER_BYTES)
				ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
								errmsg("GQL session values exceed the parameter byte limit")));
		}
finish_edit:
		if (!gql_pop_frame(&current_request->state, &command, true))
			elog(ERROR, "unexpected GQL session context");
	}
	if (values != request_session.values)
	{
		if (values != NULL)
		{
			saved = MemoryContextAlloc(TopMemoryContext, VARSIZE(values));
			memcpy(saved, values, VARSIZE(values));
		}
		if (request_session.values != NULL)
			pfree(request_session.values);
		request_session.values = saved;
	}
	request_session.graph = graph;
	if (query->session_set_tz != NULL)
		strlcpy(request_session.time_zone_displacement, query->session_set_tz,
				sizeof(request_session.time_zone_displacement));
}

static void
init_request_session(Oid entrypoint, GqlGraphRef *working)
{
	Oid			principal = GetSessionUserId();

	if (request_session.entrypoint != entrypoint || request_session.principal != principal)
	{
		const char *home = configured_home_graph(principal);

		/* Pin the graph object, not its name or the privileges of this request. */
		request_session.graph = gql_graph_identity(home == NULL ? InvalidOid : gql_graph_catalog_id(home));
		strcpy(request_session.time_zone_displacement, "+00:00");
		if (request_session.values != NULL)
			pfree(request_session.values);
		request_session.values = NULL;
		request_session.entrypoint = entrypoint;
		request_session.principal = principal;
	}
	working->auth_role = principal;
	working->session_graph = request_session.graph;
}

HTAB *
gql_read_bound_parameters(ArrayType *array, bool session_request)
{
	/*
	 * Decode the array of bound GQL request parameters supplied to an
	 * execution entry point, validating parameter identifiers and type tags
	 * and populating a lookup hash table keyed by parameter name.
	 */
	HASHCTL		ctl = {.keysize = GQL_IDENTIFIER_BUFSIZE, .entrysize = sizeof(GqlBoundParameter),
		.hcxt = CurrentMemoryContext};
	HTAB	   *parameters;
	TupleDesc	desc;
	ArrayIterator iterator;
	Datum		element;
	bool		isnull;
	Size		payload = 0;

	if (ARR_NDIM(array) > 1)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL typed parameters must be a one-dimensional array")));
	desc = lookup_rowtype_tupdesc(ARR_ELEMTYPE(array), -1);
	if (desc->natts != 2 || TupleDescAttr(desc, 0)->atttypid != TEXTOID ||
		TupleDescAttr(desc, 0)->attisdropped || TupleDescAttr(desc, 1)->attisdropped ||
		TupleDescAttr(desc, 1)->attlen != -1)
		elog(ERROR, "invalid gql.parameter type definition");
	parameters = hash_create("GQL typed parameters", 16, &ctl,
							 HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);
	iterator = array_create_iterator(array, 0, NULL);
	while (array_iterate(iterator, &element, &isnull))
	{
		HeapTupleHeader header;
		HeapTupleData tuple;
		Datum		fields[2];
		bool		nulls[2];
		text	   *name;
		char	   *key;
		int			length;
		bool		duplicate;
		GqlBoundParameter *entry;
		GqlPropertyScalar scalar;
		uint8		null_kind;
		GqlElementReference reference;
		int			null_scale;
		bytea	   *frame;

		if (isnull)
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("GQL typed parameter entries must not be null")));
		header = DatumGetHeapTupleHeader(element);
		tuple = (HeapTupleData) {.t_len = HeapTupleHeaderGetDatumLength(header), .t_data = header};
		heap_deform_tuple(&tuple, desc, fields, nulls);
		if (nulls[0])
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("GQL typed parameter names must not be null")));
		name = DatumGetTextPP(fields[0]);
		length = VARSIZE_ANY_EXHDR(name);
		if (length == 0 || gql_identifier_too_long(VARDATA_ANY(name), length))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("GQL typed parameter names must contain 1 to %d characters",
							GQL_MAX_IDENTIFIER_CHARS)));
		if (gql_identifier_has_forbidden_chars(VARDATA_ANY(name), length, GetDatabaseEncoding()))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("character not permitted in a GQL typed parameter name")));
		payload += length;
		if (!nulls[1])
			payload += toast_raw_datum_size(fields[1]) - VARHDRSZ;
		if (payload > GQL_QUERY_MAX_PARAMETER_BYTES)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("GQL parameters exceed %d bytes", GQL_QUERY_MAX_PARAMETER_BYTES)));
		key = text_to_cstring(name);
		entry = hash_search(parameters, key, HASH_ENTER, &duplicate);
		if (duplicate)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 errmsg("duplicate GQL typed parameter \"%s\"", key)));
		pfree(key);
		entry->value = (GqlValue) {0};
		if (nulls[1])
		{
			if (session_request)
				entry->value.request_null_families = palloc0(sizeof(uint32));
			continue;
		}
		frame = DatumGetByteaPP(fields[1]);
		if (gql_element_reference_view(frame, &reference))
		{
			if (!session_request)
				ereport(ERROR,
						(errcode(ERRCODE_DATATYPE_MISMATCH),
						 errmsg("a GQL element reference parameter requires gql.request")));
			entry->value.bound_type = gql_type_oid(reference.node ? "node_reference" : "edge_reference");
			entry->value.bound_reference = true;
			entry->value.bound_value = PointerGetDatum(frame);
			continue;
		}
		if (gql_request_null_view(frame, &null_kind, &null_scale))
		{
			if (!session_request)
				ereport(ERROR,
						(errcode(ERRCODE_DATATYPE_MISMATCH),
						 errmsg("a typed GQL NULL parameter requires gql.request")));
			bind_typed_null_parameter(&entry->value, null_kind, null_scale,
									  TupleDescAttr(desc, 1)->atttypid);
			continue;
		}
		gql_decode_property_scalar(frame, &scalar);
		switch (scalar.kind)
		{
			case GQL_PROPERTY_BOOL:
				entry->value.bound_type = BOOLOID;
				entry->value.bound_value = BoolGetDatum(scalar.value.boolean);
				break;
			case GQL_PROPERTY_INT:
				entry->value.bound_type = INT4OID;
				entry->value.bound_value = Int32GetDatum(scalar.value.integer);
				break;
			case GQL_PROPERTY_FLOAT:
				entry->value.approximate = true;
				entry->value.float_value = scalar.value.floating;
				break;
			case GQL_PROPERTY_STRING:
				entry->value.string_scalar = frame;
				break;
			case GQL_PROPERTY_EXACT:
			{
				JsonbValue	number;

				number.type = jbvNumeric;
				number.val.numeric = gql_exact_scalar_numeric(&scalar);
				entry->value.literal = JsonbValueToJsonb(&number);
				pfree(number.val.numeric);
				break;
			}
		}
	}
	array_free_iterator(iterator);
	ReleaseTupleDesc(desc);
	return parameters;
}

static ReturnSetInfo *
require_omitted_result(FunctionCallInfo fcinfo, const char *what)
{
	ReturnSetInfo *result = (ReturnSetInfo *) fcinfo->resultinfo;

	if (result == NULL || !IsA(result, ReturnSetInfo) ||
		!(result->allowedModes & SFRM_ValuePerCall) || result->expectedDesc != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("%s does not return columns", what),
				 errhint("Use SELECT gql.request(...) without a SQL column definition list.")));
	return result;
}

static void
finish_omitted_request(ReturnSetInfo *result, bool close_session)
{
	result->returnMode = SFRM_ValuePerCall;
	result->isDone = ExprEndResult;
	if (close_session)
	{
		GqlExecutionFrame command;

		gql_push_frame(&current_request->state, &command);
		if (request_session.values != NULL)
			pfree(request_session.values);
		request_session.values = NULL;
		request_session.entrypoint = InvalidOid;
		request_session.principal = InvalidOid;
		request_session.graph = (GqlGraphIdentity) {0};
		request_session.time_zone_displacement[0] = '\0';
		if (!gql_pop_frame(&current_request->state, &command, true))
			elog(ERROR, "unexpected GQL close context");
	}
	record_request_completion(GQL_RESULT_OMITTED);
}

static Datum
execute_catalog_request(FunctionCallInfo fcinfo, const char *source, Datum source_arg)
{
	ReturnSetInfo *result;
	Oid			type = TEXTOID;
	GqlCatalogRequest request;
	GqlRequestState *state = &current_request->state;
	GqlExecutionFrame *child = palloc(sizeof(*child));

	/* Validate the program before requiring the SQL omitted-result shape. */
	request = gql_parse_catalog_request(source, &current_request->root);
	if (!gql_omitted_type(request.statement.result) || !gql_declare_result(state, true))
		elog(ERROR, "expected an empty GQL catalog result type");
	result = require_omitted_result(fcinfo, "a GQL catalog request");
	if (request.session_close != NULL)
		source_arg = PointerGetDatum(cstring_to_text_with_len(source, request.session_close - source));
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL catalog request");
	/* Invoke the SQL entry point to retain its EXECUTE privilege check.
	 * The SPI subcall may record a warning before a later statement
	 * fails. Publish its outcome only after the complete call succeeds. */
	gql_push_frame(state, child);
	PG_TRY();
	{
		state->catalog_bridge = true;
		if (SPI_execute_with_args("SELECT gql.execute_ddl($1)", 1, &type, &source_arg,
								  NULL, false, 0) != SPI_OK_SELECT)
			elog(ERROR, "could not execute GQL catalog request");
		if (SPI_finish() != SPI_OK_FINISH)
			elog(ERROR, "could not finish SPI for GQL catalog request");
	}
	PG_CATCH();
	{
		/* Restore the caller without copying warnings from a failed
		 * child. Its storage predates SPI_connect and survives ERROR. */
		(void) gql_pop_frame(state, child, false);
		PG_RE_THROW();
	}
	PG_END_TRY();
	if (!gql_pop_frame(state, child, true))
		elog(ERROR, "unexpected GQL catalog context");
	pfree(child);
	finish_omitted_request(result, request.session_close != NULL);
	PG_RETURN_NULL();
}

#include "table_projection_metadata.h"

/* Strip private identities only at the SQL boundary, after comparisons,
 * grouping, set operations and NEXT. Traverse nested list/record values
 * too, independently of the static type of a projected union. */
static Datum
expose_table_values(Datum value, const char *marker)
{
	Jsonb	   *json = DatumGetJsonbP(value);
	GqlJsonbState state = {0};
	JsonbIterator *it;
	JsonbIteratorToken tok;
	JsonbValue	item;
	size_t		length = strlen(marker);

	if (JB_ROOT_IS_SCALAR(json))
		return value;
	it = JsonbIteratorInit(&json->root);
	while ((tok = JsonbIteratorNext(&it, &item, false)) != WJB_DONE)
	{
		if (table_projection_skip_metadata(&it, tok, &item, marker, length))
			continue;
		if (!it)
			return JsonbPGetDatum(gql_finish_jsonb(&state, tok));
		pushJsonbValue(&state, tok, &item);
	}
	elog(ERROR, "invalid GQL table projection");
}

static void
expose_table_rows(Tuplestorestate *input, ReturnSetInfo *result, const Bitmapset *tables,
				  const char *marker)
{
	MemoryContext temp = AllocSetContextCreate(CurrentMemoryContext, "GQL table projection", ALLOCSET_SMALL_SIZES);
	TupleTableSlot *slot = MakeSingleTupleTableSlot(result->setDesc, &TTSOpsMinimalTuple);

	while (tuplestore_gettupleslot(input, true, false, slot))
	{
		MemoryContext old = MemoryContextSwitchTo(temp);
		int			column = -1;

		slot_getallattrs(slot);
		while ((column = bms_next_member(tables, column)) >= 0)
			if (!slot->tts_isnull[column])
				slot->tts_values[column] = expose_table_values(slot->tts_values[column], marker);
		tuplestore_putvalues(result->setResult, result->setDesc, slot->tts_values, slot->tts_isnull);
		ExecClearTuple(slot);
		MemoryContextSwitchTo(old);
		MemoryContextReset(temp);
	}
	ExecDropSingleTupleTableSlot(slot);
	MemoryContextDelete(temp);
	tuplestore_end(input);
}

static Datum
execute_query(FunctionCallInfo fcinfo, bool writable, bool typed, GqlRequestContext *request)
{
	/*
	 * Main execution driver for read-only and data-modifying GQL statements.
	 *
	 * Parses the GQL source text and bound parameters, dispatches catalog
	 * DDL or session/transaction control commands, locks all referenced
	 * graphs, builds or reuses the execution plan, and coordinates SPI
	 * execution, shortest-path BFS, fixed-count fast paths, and result
	 * sorting/pagination into the caller's return tuplestore.
	 */
	bool		session_request = request != NULL;
	int			query_arg = session_request ? 0 : 1;
	int			parameters_arg = query_arg + 1;
	GqlQuery   *query;
	GqlQueryPlan *initial_page;
	GqlQueryPlan *plan;
	Jsonb	   *parameters = NULL;
	HTAB	   *bound_parameters = NULL;
	const char *graph_name = NULL;
	const char *graph = NULL;
	const char *source;
	GqlGraphRef working = {0};
	int			max_rows;
	int			max_work;
	int			max_bindings = 1;
	int			write_max_states = GQL_WRITE_DEFAULT_MAX_STATES;
	int			input_columns;
	int			states = 0;
	bool		chunk_expand;
	bool		segmented;
	const GqlRootInput *root = session_request ? &request->root : NULL;
	bool		empty_initial_input = root && root->rows == NIL;
	bool		explicit_states = writable && PG_NARGS() == 7;
	bool		explicit_bindings = (writable && PG_NARGS() == 6) || explicit_states;
	ListCell   *cell;
	ReturnSetInfo *omitted_result = NULL;
	TupleDesc	request_result = NULL;
	TupleDesc	result_desc;
	Portal		portal;
	Tuplesortstate *sort = NULL;
	TupleTableSlot *sort_input = NULL;
	Tuplesortstate *matches = NULL;
	TupleDesc	match_desc = NULL;
	GqlQueryOutput output = {.request_semantics = session_request};
	GqlQueryOutput *buffered_projection = NULL;
	Bitmapset  *tables = NULL;
	MemoryContext query_context = CurrentMemoryContext;
	SortSupportData support[GQL_QUERY_MAX_COLUMNS] = {0};
	SortSupportData match_support[4] = {0};

	Assert(!session_request || (!writable && typed));
	if (PG_NARGS() != query_arg + 4 && !explicit_bindings)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL %s function has an outdated SQL definition", writable ? "execute" : "query"),
				 errhint("Recreate the development database after updating pg_gql.")));
	if ((writable && PG_ARGISNULL(0)) || PG_ARGISNULL(query_arg) || PG_ARGISNULL(parameters_arg) ||
		PG_ARGISNULL(query_arg + 2) || PG_ARGISNULL(query_arg + 3) || (explicit_bindings && PG_ARGISNULL(5)) ||
		(explicit_states && PG_ARGISNULL(6)))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("required GQL arguments must not be null")));
	if (!session_request && !PG_ARGISNULL(0))
		graph_name = gql_query_graph_name(PG_GETARG_DATUM(0));
	if (toast_raw_datum_size(PG_GETARG_DATUM(query_arg)) - VARHDRSZ > GQL_QUERY_MAX_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL query exceeds %d bytes", GQL_QUERY_MAX_BYTES),
				 session_request ? gql_request_limit_detail() : 0));
	if (toast_raw_datum_size(PG_GETARG_DATUM(parameters_arg)) - VARHDRSZ > GQL_QUERY_MAX_PARAMETER_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL parameters exceed 1048576 bytes")));
	max_rows = PG_GETARG_INT32(query_arg + 2);
	if (max_rows < 1 || max_rows > 1000000)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL max_rows must be between 1 and 1000000")));
	max_work = PG_GETARG_INT32(query_arg + 3);
	if (max_work < 1 || max_work > GQL_QUERY_MAX_WORK)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL %s must be between 1 and %d", writable ? "max_mutations" : "max_states",
						GQL_QUERY_MAX_WORK)));
	if (explicit_bindings)
	{
		max_bindings = PG_GETARG_INT32(5);
		if (max_bindings < 1 || max_bindings > GQL_INSERT_MAX_BINDINGS)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("GQL max_bindings must be between 1 and %d", GQL_INSERT_MAX_BINDINGS)));
	}
	if (explicit_states)
	{
		write_max_states = PG_GETARG_INT32(6);
		if (write_max_states < 1 || write_max_states > GQL_QUERY_MAX_WORK)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("GQL max_states must be between 1 and %d", GQL_QUERY_MAX_WORK)));
	}
	if (typed)
		bound_parameters = gql_read_bound_parameters(PG_GETARG_ARRAYTYPE_P(parameters_arg), session_request);
	else
	{
		parameters = PG_GETARG_JSONB_P(parameters_arg);
		if (!JB_ROOT_IS_OBJECT(parameters))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("GQL parameters must be a JSON object")));
	}
	source = text_to_cstring(PG_GETARG_TEXT_PP(query_arg));
	if (session_request)
	{
		request->parameters = bound_parameters;
		init_request_session(fcinfo->flinfo->fn_oid, &working);
		if (gql_request_starts_graph_ddl(source))
			return execute_catalog_request(fcinfo, source, PG_GETARG_DATUM(query_arg));
	}
	query = gql_parse_query(source, parameters, bound_parameters, root);
	if (session_request &&
		!gql_declare_result(&request->state, query->session_close != GQL_SESSION_KEEP ||
							query->omitted_result))
		elog(ERROR, "unexpected GQL program result declaration");
	if (session_request && query->session_command_only)
	{
		omitted_result = require_omitted_result(fcinfo, query->session_close == GQL_SESSION_CLOSE_ONLY ?
												"a GQL request with SESSION CLOSE" : "a GQL session command");
		apply_session_edits(query, working.auth_role);
		finish_omitted_request(omitted_result, query->session_close != GQL_SESSION_KEEP);
		PG_RETURN_NULL();
	}
	if (session_request && query->mutation != GQL_MUTATION_NONE)
	{
		writable = true;
		max_bindings = GQL_INSERT_MAX_BINDINGS;
		write_max_states = max_work;
	}
	if (writable && query->mutation == GQL_MUTATION_NONE)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("gql.execute requires an INSERT, SET, REMOVE or DELETE clause"),
				 errhint("Use gql.query for read-only GQL.")));
	if (explicit_bindings && !explicit_states && query->mutation != GQL_MUTATION_INSERT)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL max_bindings is only supported with INSERT")));
	if (explicit_states)
	{
		if (!query->quantified)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("an explicit GQL write max_states requires a quantified MATCH")));
		if (query->mutation != GQL_MUTATION_INSERT && max_bindings != 1)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("GQL max_bindings must be 1 for SET, REMOVE or DELETE"),
					 errhint("Use max_mutations to bound the number of affected entities.")));
	}
	if (!writable && query->mutation != GQL_MUTATION_NONE)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL mutations require gql.execute"),
				 errhint("gql.query remains read-only.")));
	if (query->session_close != GQL_SESSION_KEEP || query->omitted_result)
	{
		omitted_result = require_omitted_result(fcinfo,
												query->session_close != GQL_SESSION_KEEP ?
												"a GQL request with SESSION CLOSE" :
												"a GQL request without RETURN");
	}
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL execution");
	if (graph_name != NULL)
	{
		working = gql_validate_query_graph(graph_name, writable, InvalidOid);
		graph = working.schema;
	}
	segmented = gql_segmented_path(query);
	chunk_expand = graph != NULL && !writable && enable_chunk_expand && query->quantified && !segmented &&
		query->patterns[0].edges[0].max_hops > 0 && gql_adjacency_allowed(graph);

	MemoryContextSwitchTo(query_context);
	initial_page = gql_has_page(&query->initial_page) ?
		gql_plan_initial_page(query, &working, parameters, &empty_initial_input) : NULL;
	if (session_request && fcinfo->resultinfo != NULL && IsA(fcinfo->resultinfo, ReturnSetInfo))
		request_result = ((ReturnSetInfo *) fcinfo->resultinfo)->expectedDesc;
	plan = gql_plan_query(query, &working, parameters, empty_initial_input, chunk_expand,
						  enable_shortest_bfs, enable_shortest_layer_expand,
						  enable_fixed_cycle_count, enable_fixed_leaf_count, request_result);
	if (query->sites)
	{
		const GqlStatementTypes *statement = &query->sites->composite;
		ListCell   *field;

		/* Validate the GQL table before adapting to the SQL caller. SESSION
		 * CLOSE may discard a material table, even one with zero rows. */
		if (!gql_returns_working_table(statement) ||
			list_length(statement->result->element->fields) != list_length(query->projections))
			elog(ERROR, "inconsistent GQL query result type");
		if (statement->output.has_preference)
		{
			List	   *columns = gql_effective_columns(&statement->output);

			if (list_length(columns) != list_length(query->projections))
				elog(ERROR, "inconsistent GQL result column count");
			forboth(field, columns, cell, query->projections)
				if (strcmp(((GqlTypeField *) lfirst(field))->name, ((GqlExpr *) lfirst(cell))->alias))
					elog(ERROR, "inconsistent GQL result column order");
		}
	}
	if (plan->scope_budget_arg)
		plan->values[plan->scope_budget_arg - 1] = Int64GetDatum((int64) max_work + 1);
	gql_check_page_counts(initial_page);
	gql_check_page_counts(plan);
	if (!session_request)
		execute_initial_page(initial_page, false);

	if (omitted_result != NULL)
	{
		MemoryContext old_context = MemoryContextSwitchTo(query_context);

		/* The discarded result must survive SPI_finish and any final sort. */
		result_desc = CreateTemplateTupleDesc(list_length(query->projections));
		foreach(cell, query->projections)
		{
			const GqlExpr *expr = lfirst(cell);
			int			column = foreach_current_index(cell) + 1;

			TupleDescInitEntry(result_desc, column, NULL, expr->type, -1, 0);
			TupleDescInitEntryCollation(result_desc, column, projection_collation(expr));
		}
#if PG_VERSION_NUM >= 190000
		TupleDescFinalize(result_desc);
#endif
		output.page.store = tuplestore_begin_heap(false, false, work_mem);
		MemoryContextSwitchTo(old_context);
	}
	else
	{
		ReturnSetInfo *result = (ReturnSetInfo *) fcinfo->resultinfo;

		InitMaterializedSRF(fcinfo, MAT_SRF_USE_EXPECTED_DESC | MAT_SRF_BLESS);
		result_desc = result->setDesc;
		output.page.store = result->setResult;
	}
	if (result_desc->natts != list_length(query->projections))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL result column count does not match RETURN")));
	foreach(cell, query->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		int			column = foreach_current_index(cell);
		Form_pg_attribute attr = TupleDescAttr(result_desc, column);
		Oid			type = expr->type;

		if (!omitted_result && attr->atttypid == JSONBOID && query->table_marker)
			tables = bms_add_member(tables, column);

		/* Keep the planner's carrier through DISTINCT, ordering, and paging. */
		if (!attr->attisdropped && attr->atttypmod == -1 && attr->atttypid != type &&
			(session_request || (expr->kind == GQL_EXPR_COMPOUND &&
								 expr->compound->kind == GQL_SCALAR_LITERAL &&
								 expr->compound->value.bound_parameter)) &&
			!writable && (!query->is_select || (type == FLOAT8OID && !gql_streams_paths(query)) ||
						  (session_request && expr->kind == GQL_EXPR_COMPOUND &&
						   expr->compound->kind == GQL_SCALAR_NULLIF && type == gql_type_oid("property_scalar"))) &&
			((!query->quantified && !gql_has_path_selection(query) && plan->result_sql == NULL) ||
			 (session_request && !query->is_select)) &&
			attr->atttypid == gql_compatible_request_projection_type(expr))
		{
			if (output.casts == NULL)
			{
				/* Reuse one row outside the resettable cast context. Streaming
				 * paths can also index casts by their input column number. */
				output.casts = palloc0_array(Oid, Max(result_desc->natts, GQL_QUERY_MAX_INPUT_COLUMNS));
				output.values = palloc_array(Datum, result_desc->natts);
				output.nulls = palloc_array(bool, result_desc->natts);
			}
			type = output.casts[column] = attr->atttypid;
			if (expr->type == FLOAT8OID)
				output.float_casts = bms_add_member(output.float_casts, column);
			else if (expr->type == gql_type_oid("property_scalar"))
				output.frame_casts = bms_add_member(output.frame_casts, column);
			if (output.cast_context == NULL)
				output.cast_context = AllocSetContextCreate(query_context, "GQL request projection",
															ALLOCSET_SMALL_SIZES);
		}
		if (attr->attisdropped || attr->atttypid != type || attr->atttypmod != -1)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL result column %d has the wrong SQL type", column + 1),
					 errhint("GRAPH_ID returns gql.graphid, ELEMENT_ID and LABEL text, LABELS text[], "
							 "labeled predicates boolean, properties jsonb, bare singleton nodes and edges "
							 "gql.node_value and gql.edge_value, bare paths gql.path_value, "
							 "ELEMENTS gql.path_element[], GROUP_ELEMENTS gql.node_value[] or gql.edge_value[], "
							 "and GROUP_PATHS gql.path_value[] for a flat group. Nested lists return jsonb[]. "
							 "Typed open graphs use gql.property_scalar and the corresponding gql.typed_* snapshot types. "
							 "PATH_LENGTH integer, COUNT bigint, and NODE_IDS/EDGE_IDS and group variables gql.graphid[]. "
							 "Property casts and aggregates require their exact SQL result type.")));
	}
	if (session_request)
	{
		gql_begin_procedure_execution();
		if (writable && XactReadOnly)
			ereport(ERROR,
					(errcode(GQL_STATUS_READ_ONLY_TRANSACTION),
					 errmsg("cannot execute a data-modifying GQL statement in a read-only transaction"),
					 gql_status_detail(GQL_STATUS_READ_ONLY_TRANSACTION)));
		/* Do not evaluate the initial page until the result descriptor is accepted. */
		request->dispatch_user = GetUserId();
		gql_set_current_plan(&request->state, plan);
		execute_initial_page(initial_page, true);
	}
	input_columns = list_length(plan->result_inputs);
	output.desc = result_desc;
	/* Only fixed reads can return a wide SQL tuple. Keep the streaming
	 * and mutation buffers bounded independently of star expansion. */
	if (((writable || gql_streams_paths(query)) && result_desc->natts > GQL_QUERY_MAX_COLUMNS) ||
		((plan->result_sql != NULL || (!writable && gql_streams_paths(query))) &&
		 input_columns > GQL_QUERY_MAX_INPUT_COLUMNS))
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("too many GQL result inputs"),
				 session_request ? gql_request_limit_detail() : 0));
	if (plan->result_sql != NULL)
	{
		/* The path stage buffers operands, not RETURN values. A scalar
		 * result can have a different carrier and even a different column
		 * number. Keep its SQL adaptation separate until after the final
		 * projection, DISTINCT and pagination. */
		if (output.cast_context != NULL)
		{
			buffered_projection = palloc(sizeof(GqlQueryOutput));
			*buffered_projection = output;
			output = (GqlQueryOutput) {.request_semantics = session_request, .page = output.page};
		}
		output.desc = CreateTemplateTupleDesc(input_columns);
		output.result_input = tuplestore_begin_heap(false, false, work_mem);
	}
	if (plan->result_sql != NULL || (!writable && gql_streams_paths(query)))
		foreach(cell, plan->result_inputs)
		{
			const GqlExpr *expr = lfirst(cell);
			const GqlExpr *input = gql_projection_input(expr);
			int			column = foreach_current_index(cell);
			bool		placeholder = expr->deferred_sort_key ||
				(expr->has_horizontal_aggregate && expr->scalar_terms <= GQL_QUERY_MAX_RESULT_TERMS) ||
				(input != NULL && input->has_horizontal_aggregate &&
				 input->scalar_terms <= GQL_QUERY_MAX_RESULT_TERMS);
			bool		check_property = !writable && !placeholder && input != NULL &&
				!input->elementwise && !input->map_property && input->kind == GQL_EXPR_PROPERTY;
			bool		raw = check_property && gql_has_page(&query->input_page);

			if (plan->result_sql != NULL)
			{
				char		name[NAMEDATALEN];
				Oid			type = placeholder ? BOOLOID :
					(input == NULL ? INT4OID : (raw ? JSONBOID : input->type));

				if (!writable && !placeholder && input != NULL &&
					(gql_is_deferred_horizontal(input) || gql_is_hydrated_projection(input)))
					type = plan->graphid_array;
				else if (!placeholder && input != NULL && input->row_scalar)
					type = input->has_framed_inputs ? gql_type_oid("_scalar_inputs") : JSONBARRAYOID;
				snprintf(name, sizeof(name), "c%d", column + 1);
				TupleDescInitEntry(output.desc, column + 1, name, type, -1, 0);
				if (!placeholder && input != NULL && type == input->type)
					TupleDescInitEntryCollation(output.desc, column + 1, projection_collation(input));
			}
			if (check_property && !raw)
			{
				if (output.casts == NULL)
					output.casts = palloc0_array(Oid, GQL_QUERY_MAX_INPUT_COLUMNS);
				output.casts[column] = input->type;
				if (output.cast_context == NULL)
					output.cast_context = AllocSetContextCreate(query_context, "GQL path projection",
															  ALLOCSET_SMALL_SIZES);
			}
		}
#if PG_VERSION_NUM >= 190000
	if (plan->result_sql != NULL)
		TupleDescFinalize(output.desc);
#endif

	if (tables)
		output.page.store = tuplestore_begin_heap(false, false, work_mem);
	output.page.window = plan->window;
	output.page.max_rows = max_rows;
	/* A policy may run a direct SQL query during an outer request.
	 * Only the request's own row bound supplies a GQL status. */
	output.page.request_semantics = session_request;
	{
		bool		has_order = query->result_page.order_by != NIL;
		bool		read_sort = !writable && gql_streams_paths(query) &&
			(query->distinct || has_order);
		bool		write_sort = writable &&
			(has_order || (query->distinct && (plan->insert == NULL || max_bindings > 1)));

		if (plan->result_sql == NULL && (read_sort || write_sort))
		{
			sort = begin_result_sort(query, result_desc, query->distinct ? support : NULL);
			if (!writable || plan->insert != NULL)
				sort_input = MakeSingleTupleTableSlot(result_desc, &TTSOpsHeapTuple);
		}
	}
	output.sort = sort;
	output.input = sort_input;
	if (writable)
	{
		if (plan->insert != NULL)
			execute_pattern_insert(plan, &output, query->distinct,
								   max_work, max_bindings, write_max_states);
		else
			execute_mutation(query, plan, &output, max_work, write_max_states);
		if (plan->result_sql != NULL)
			execute_buffered_results(plan, &output, true, NULL);
		if (SPI_finish() != SPI_OK_FINISH)
			elog(ERROR, "could not finish SPI for GQL execution");
		if (sort_input != NULL)
			ExecDropSingleTupleTableSlot(sort_input);
		if (sort != NULL)
			finish_result_sort(sort, result_desc, query->distinct ? support : NULL, &output.page);
		goto finish_request;
	}

	if (!gql_streams_paths(query))
	{
		if (plan->read_batches != NIL)
			execute_read_batches(plan, &output);
		else if (plan->fixed_count == NULL || !execute_fixed_count(plan, &output))
			stream_result_rows(plan, plan->sql, 0, plan->nargs, &output.page,
							   plan->apply_result_window, output.cast_context != NULL ? &output : NULL);
		goto finish_read;
	}
	if (plan->shortest != NULL &&
		gql_execute_shortest(query, plan, max_work, &states, emit_path_tuple, &output))
		goto finish_read;
	if (query->requires_shortest_bfs)
		elog(ERROR, "unbounded shortest GQL WALK could not complete using breadth-first search");

	if (plan->shortest != NULL)
	{
		/* The original IR caches argument indexes belonging to the BFS SQL. */
		query = gql_parse_query(query->source, parameters,
								session_request ? request->parameters : bound_parameters, root);
		plan = gql_plan_query(query, &working, parameters, empty_initial_input, chunk_expand, false,
							  enable_shortest_layer_expand, enable_fixed_cycle_count,
							  enable_fixed_leaf_count, request_result);
		gql_check_page_counts(plan);
		/* The fallback owns fresh dispatch tokens and argument slots. */
		if (session_request)
			gql_set_current_plan(&request->state, plan);
	}
	if (plan->path_budget_arg != 0)
		plan->values[plan->path_budget_arg - 1] = Int64GetDatum((int64) max_work + 1);
	if (plan->alternative_budget_arg != 0)
		plan->values[plan->alternative_budget_arg - 1] = Int64GetDatum((int64) max_work + 1);
	if (empty_initial_input)
	{
		portal = open_query_cursor(plan, plan->sql, 0,
								   plan->result_sql != NULL ? plan->result_args : plan->nargs);
		/* Opening checks permissions; fetching would start path expansion. */
		SPI_cursor_close(portal);
		goto finish_read;
	}
	stream_path_rows(plan, plan->result_sql != NULL ? plan->result_args : plan->nargs,
					 &output, query_context, input_columns, max_work, &states, segmented,
					 !(plan->unrolled_sql != NULL && max_work >= GQL_QUERY_MAX_WORK) &&
					 plan->path_budget_arg == 0 &&
					 (segmented || query->patterns[0].selector != GQL_SELECT_ALL_PATHS),
					 match_support, &match_desc, &matches);

finish_read:
	if (matches != NULL)
	{
		finish_path_matches(matches, match_desc, input_columns,
							query->patterns[0].selector, query->patterns[0].selector_count,
							segmented ? &match_support[3] : NULL, emit_path_match, &output);
		FreeTupleDesc(match_desc);
	}
	if (plan->result_sql != NULL)
		execute_buffered_results(plan, &output, plan->apply_result_window, buffered_projection);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not finish SPI for GQL execution");
	if (sort != NULL)
	{
		ExecDropSingleTupleTableSlot(sort_input);
		finish_result_sort(sort, result_desc, query->distinct ? support : NULL, &output.page);
	}
	if (output.cast_context != NULL)
		MemoryContextDelete(output.cast_context);
	if (buffered_projection != NULL)
	{
		MemoryContextDelete(buffered_projection->cast_context);
		pfree(buffered_projection);
	}
finish_request:
	if (omitted_result != NULL)
	{
		tuplestore_end(output.page.store);
		FreeTupleDesc(result_desc);
		finish_omitted_request(omitted_result, query->session_close != GQL_SESSION_KEEP);
	}
	else
	{
		bool		empty = tuplestore_tuple_count(output.page.store) == 0;

		if (tables)
			expose_table_rows(output.page.store, (ReturnSetInfo *) fcinfo->resultinfo, tables, query->table_marker);
		if (session_request)
			record_request_completion(empty ? GQL_RESULT_EMPTY_TABLE : GQL_RESULT_TABLE);
	}
	PG_RETURN_NULL();
}

/* Direct SQL can re-enter through a policy or a trigger. Shared
 * expression evaluators still report SQL errors, but their diagnostics
 * belong to that call. Keep current_request installed so another request
 * cannot start, and restore attribution even if the caller catches ERROR. */
static Datum
execute_sql_query(FunctionCallInfo fcinfo, bool writable, bool typed)
{
	GqlRequestContext *request = current_request;
	Datum		result;

	if (request == NULL || request->host_sql)
		return execute_query(fcinfo, writable, typed, NULL);

	PG_TRY();
	{
		request->host_sql = true;
		result = execute_query(fcinfo, writable, typed, NULL);
	}
	PG_FINALLY();
	{
		request->host_sql = false;
	}
	PG_END_TRY();
	return result;
}

Datum
pg_gql_query(PG_FUNCTION_ARGS)
{
	return execute_sql_query(fcinfo, false, false);
}

Datum
pg_gql_query_typed(PG_FUNCTION_ARGS)
{
	return execute_sql_query(fcinfo, false, true);
}

Datum
pg_gql_request(PG_FUNCTION_ARGS)
{
	GqlRequestContext request = {0};
	Datum		result;

	if (observe_procedure_portal(true) || transaction_ending())
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_TRANSACTION_STATE),
				 errmsg("cannot start a GQL request during transaction termination")));
	if (current_request != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("a GQL request is already active in this session")));
	gql_init_request(&request.state);
	request.root = gql_root_input();
	PG_TRY();
	{
		current_request = &request;
		request.state.executing = true;
		gql_push_frame(&request.state, &request.program);
		result = execute_query(fcinfo, false, true, &request);
		in_procedure = false;
		/* An ERROR, including one during final cleanup, skips publication. */
		report_request_completion(&request);
	}
	PG_CATCH();
	{
		/* A stale graph snapshot or deadlock on a catalog name can
		 * require transaction rollback before procedure execution.
		 * Savepoint recovery must not turn either into a commit. */
		if (in_procedure)
			failed_execution = true;
		if (in_procedure ||
			geterrcode() == ERRCODE_T_R_SERIALIZATION_FAILURE ||
			geterrcode() == ERRCODE_T_R_DEADLOCK_DETECTED)
			commit_veto = true;
		in_procedure = false;
		current_request = NULL;
		PG_RE_THROW();
	}
	PG_END_TRY();
	current_request = NULL;
	return result;
}

Datum
pg_gql_session_time_zone_displacement(PG_FUNCTION_ARGS)
{
	if (request_session.time_zone_displacement[0] == '\0' ||
		request_session.principal != GetSessionUserId() ||
		!OidIsValid(get_func_namespace(request_session.entrypoint)))
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text(request_session.time_zone_displacement));
}

Datum
pg_gql_execute(PG_FUNCTION_ARGS)
{
	return execute_sql_query(fcinfo, true, false);
}

static bool
support_match_keyword(const char *s, size_t len, size_t pos, const char *kw)
{
	size_t		kwlen = strlen(kw);

	if (pos + kwlen > len)
		return false;
	if (pos > 0 && support_is_ident_char((unsigned char) s[pos - 1]))
		return false;
	if (pos + kwlen < len && support_is_ident_char((unsigned char) s[pos + kwlen]))
		return false;
	return pg_strncasecmp(s + pos, kw, kwlen) == 0;
}

static double
estimate_constant_query_rows(const char *query, double fallback)
{
	/*
	 * Estimate the output row cardinality of a constant GQL query string for
	 * the PostgreSQL planner support hook by scanning top-level LIMIT,
	 * RETURN, and ungrouped aggregate clauses outside literals and comments.
	 */
	size_t		len = strlen(query);
	size_t		i = 0;
	int			depth = 0;
	ssize_t		last_limit = -1;
	ssize_t		last_return = -1;
	bool		has_next_or_composite = false;

	while (i < len)
	{
		char		c = query[i];

		if (c == '\'' || c == '"')
		{
			char		quote = c;

			i++;
			while (i < len)
			{
				if (query[i] == '\\' && i + 1 < len)
				{
					i += 2;
					continue;
				}
				if (query[i] == quote)
				{
					if (i + 1 < len && query[i + 1] == quote)
					{
						i += 2;
						continue;
					}
					break;
				}
				i++;
			}
		}
		else if (c == '-' && i + 1 < len && query[i + 1] == '-')
		{
			i += 2;
			while (i < len && query[i] != '\n' && query[i] != '\r')
				i++;
		}
		else if (c == '/' && i + 1 < len && query[i + 1] == '/')
		{
			i += 2;
			while (i < len && query[i] != '\n' && query[i] != '\r')
				i++;
		}
		else if (c == '/' && i + 1 < len && query[i + 1] == '*')
		{
			i += 2;
			while (i + 1 < len && !(query[i] == '*' && query[i + 1] == '/'))
				i++;
			if (i + 1 < len)
				i++;
		}
		else if (c == '(' || c == '[' || c == '{')
		{
			depth++;
		}
		else if (c == ')' || c == ']' || c == '}')
		{
			if (depth > 0)
				depth--;
		}
		else if (depth == 0)
		{
			if (support_match_keyword(query, len, i, "LIMIT"))
				last_limit = (ssize_t) (i + 5);
			else if (support_match_keyword(query, len, i, "RETURN"))
				last_return = (ssize_t) (i + 6);
			else if (support_match_keyword(query, len, i, "NEXT") ||
					 support_match_keyword(query, len, i, "UNION") ||
					 support_match_keyword(query, len, i, "EXCEPT") ||
					 support_match_keyword(query, len, i, "INTERSECT") ||
					 support_match_keyword(query, len, i, "OTHERWISE"))
				has_next_or_composite = true;
		}
		i++;
	}

	if (last_limit >= 0)
	{
		size_t		p = (size_t) last_limit;

		while (p < len && (query[p] == ' ' || query[p] == '\t' || query[p] == '\n' || query[p] == '\r'))
			p++;
		if (p < len && query[p] >= '0' && query[p] <= '9')
		{
			char	   *endptr = NULL;
			unsigned long long val = strtoull(query + p, &endptr, 10);

			if (endptr != query + p)
				return clamp_row_est((double) Max(val, 1ULL));
		}
	}

	if (!has_next_or_composite && last_return >= 0)
	{
		size_t		p = (size_t) last_return;
		bool		has_agg = false;
		bool		has_group_by = false;
		bool		has_comma_at_top = false;
		int			rdepth = 0;

		i = p;
		while (i < len)
		{
			char		c = query[i];

			if (c == '\'' || c == '"')
			{
				char		quote = c;

				i++;
				while (i < len && query[i] != quote)
				{
					if (query[i] == '\\' && i + 1 < len)
						i++;
					i++;
				}
			}
			else if (c == '(' || c == '[' || c == '{')
			{
				rdepth++;
			}
			else if (c == ')' || c == ']' || c == '}')
			{
				if (rdepth > 0)
					rdepth--;
			}
			else if (rdepth == 0)
			{
				if (c == ',')
					has_comma_at_top = true;
				else if (support_match_keyword(query, len, i, "GROUP"))
					has_group_by = true;
				else if (support_match_keyword(query, len, i, "COUNT") ||
						 support_match_keyword(query, len, i, "SUM") ||
						 support_match_keyword(query, len, i, "AVG") ||
						 support_match_keyword(query, len, i, "MIN") ||
						 support_match_keyword(query, len, i, "MAX") ||
						 support_match_keyword(query, len, i, "COLLECT_LIST") ||
						 support_match_keyword(query, len, i, "STDDEV_SAMP") ||
						 support_match_keyword(query, len, i, "STDDEV_POP") ||
						 support_match_keyword(query, len, i, "PERCENTILE_CONT") ||
						 support_match_keyword(query, len, i, "PERCENTILE_DISC"))
					has_agg = true;
			}
			i++;
		}
		if (has_agg && !has_group_by && !has_comma_at_top)
			return 1.0;
	}
	return fallback;
}

Datum
pg_gql_query_support(PG_FUNCTION_ARGS)
{
	Node	   *rawreq = (Node *) PG_GETARG_POINTER(0);

	if (IsA(rawreq, SupportRequestRows))
	{
		SupportRequestRows *req = (SupportRequestRows *) rawreq;
		List	   *args = NIL;
		double		rows = 1000.0;

		if (req->node != NULL && IsA(req->node, FuncExpr))
			args = ((FuncExpr *) req->node)->args;
		if (list_length(args) >= 4)
		{
			Node	   *max_rows_arg = list_nth(args, 3);

			if (IsA(max_rows_arg, Const) && !((Const *) max_rows_arg)->constisnull &&
				((Const *) max_rows_arg)->consttype == INT4OID)
			{
				int32		max_rows = DatumGetInt32(((Const *) max_rows_arg)->constvalue);

				if (max_rows > 0 && max_rows < 1000)
					rows = (double) max_rows;
			}
		}
		if (list_length(args) >= 2)
		{
			Node	   *query_arg = list_nth(args, 1);

			if (IsA(query_arg, Const) && !((Const *) query_arg)->constisnull &&
				((Const *) query_arg)->consttype == TEXTOID)
			{
				char	   *query_str = TextDatumGetCString(((Const *) query_arg)->constvalue);
				double		est = estimate_constant_query_rows(query_str, rows);

				if (est < rows)
					rows = est;
				pfree(query_str);
			}
		}
		req->rows = clamp_row_est(rows);
		PG_RETURN_POINTER(req);
	}
	PG_RETURN_POINTER(NULL);
}
