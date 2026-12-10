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
#include "executor/spi.h"
#include "fmgr.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "nodes/bitmapset.h"
#include "nodes/nodeFuncs.h"
#include "nodes/params.h"
#include "parser/parse_oper.h"
#include "parser/parser.h"
#include "tcop/dest.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/hsearch.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/queryenvironment.h"
#include "utils/rel.h"
#include "utils/rls.h"
#include "utils/snapmgr.h"
#include "utils/sortsupport.h"
#include "utils/tuplesort.h"
#include "utils/typcache.h"

#include "../storage.h"
#include "query.h"

PG_FUNCTION_INFO_V1(pg_gql_query);
PG_FUNCTION_INFO_V1(pg_gql_query_typed);
PG_FUNCTION_INFO_V1(pg_gql_request);
PG_FUNCTION_INFO_V1(pg_gql_run_exists_probe);
PG_FUNCTION_INFO_V1(pg_gql_run_initial_page_batches);
PG_FUNCTION_INFO_V1(pg_gql_fixed_product);
PG_FUNCTION_INFO_V1(pg_gql_packed_path_ids);
PG_FUNCTION_INFO_V1(pg_gql_pack_node_reference);
PG_FUNCTION_INFO_V1(pg_gql_pack_edge_reference);
PG_FUNCTION_INFO_V1(pg_gql_matched_element_reference);
PG_FUNCTION_INFO_V1(pg_gql_reference_property);
PG_FUNCTION_INFO_V1(pg_gql_session_time_zone_displacement);
PG_FUNCTION_INFO_V1(pg_gql_execute);

static bool enable_chunk_expand;
static bool enable_shortest_bfs;
static bool enable_shortest_layer_expand;
static bool enable_fixed_cycle_count;
static bool enable_fixed_leaf_count;
static char *home_graph_setting;
bool		gql_legacy_return_grouping;
bool		gql_typed_open_graphs;
bool		gql_allow_long_identifiers;
bool		gql_allow_double_minus_comments;

static bool run_batched_exists(const GqlExistsFragment *fragment, Datum *values, char *nulls);

#define GQL_HOME_GRAPH_SETTING "pg_gql.home_graph"

static struct
{
	Oid			entrypoint;
	Oid			principal;
	Oid			graph;
	const char *time_zone_displacement;
	const GqlQueryPlan *dispatch_plan;
	Oid			dispatch_user;
	int			warning;
	bool		active;
	bool		catalog_bridge;
} request_session;

bool
gql_claim_catalog_request(void)
{
	bool		bridge = request_session.catalog_bridge;

	/* Only the SPI bridge itself claims the request, not DDL called by a trigger. */
	request_session.catalog_bridge = false;
	return bridge;
}

bool
gql_record_request_warning(int sqlstate)
{
	if (!request_session.active)
		return false;
	if (request_session.warning == 0)
		request_session.warning = sqlstate;
	return true;
}

static const char *
gql_status_description(int status)
{
	switch (status)
	{
		case ERRCODE_SUCCESSFUL_COMPLETION:
			return "note: successful completion";
		case GQL_STATUS_OMITTED_RESULT:
			return "note: successful completion - omitted result";
		case ERRCODE_NO_DATA:
			return "note: no data";
		case GQL_STATUS_MISSING_GRAPH:
			return "warn: graph does not exist";
		case GQL_STATUS_NULL_ELIMINATED:
			return "warn: null value eliminated in set function";
		case ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION:
			return "error: syntax error or access rule violation";
		case ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE:
			return "error: data exception - numeric value out of range";
		case ERRCODE_DIVISION_BY_ZERO:
			return "error: data exception - division by zero";
		case ERRCODE_INVALID_ARGUMENT_FOR_LOG:
			return "error: data exception - invalid argument for natural logarithm";
		case ERRCODE_INVALID_ARGUMENT_FOR_POWER_FUNCTION:
			return "error: data exception - invalid argument for power function";
		case ERRCODE_STRING_DATA_RIGHT_TRUNCATION:
			return "error: data exception - string data, right truncation";
		case ERRCODE_TRIM_ERROR:
			return "error: data exception - trim error";
		case ERRCODE_SUBSTRING_ERROR:
			return "error: data exception - substring error";
		case ERRCODE_NULL_VALUE_NOT_ALLOWED:
			return "error: data exception - null value not allowed";
		case GQL_STATUS_NEGATIVE_LIMIT:
			return "error: data exception - negative limit value";
		case GQL_STATUS_INVALID_VALUE_TYPE:
			return "error: data exception - invalid value type";
		case GQL_STATUS_VALUES_NOT_COMPARABLE:
			return "error: data exception - values not comparable";
		case GQL_STATUS_REFERENT_DELETED:
			return "error: data exception - reference value, referent deleted";
		case GQL_STATUS_READ_ONLY_TRANSACTION:
			return "error: invalid transaction state - read-only GQL-transaction";
		default:
			return NULL;
	}
}

int
gql_status_detail(int status)
{
	const char *description = gql_status_description(status);

	return description != NULL ? errdetail_internal("Status: %s", description) : 0;
}

static void
report_request_completion(int completion, const char *result_kind)
{
	int			status = completion != ERRCODE_NO_DATA && request_session.warning != 0 ?
		request_session.warning : completion;
	const char *description = gql_status_description(status);

	if (description == NULL)
		elog(ERROR, "unrecognized GQL completion status %s", unpack_sql_state(status));
	ereport(NOTICE,
			(errcode(status),
			 errmsg_internal("GQL request completion"),
			 errdetail_internal("Result: %s\nStatus: %s", result_kind, description)));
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
	DefineCustomBoolVariable("pg_gql.legacy_return_grouping",
							 "Implicitly groups read RETURN items containing vertical aggregates in direct SQL GQL queries.",
							 "This setting does not affect gql.request.",
							 &gql_legacy_return_grouping, false, PGC_USERSET, 0,
							 NULL, NULL, NULL);
	DefineCustomBoolVariable("pg_gql.typed_open_graphs",
							 "Makes direct gql.execute_ddl calls create lossless typed open graphs.",
							 NULL, &gql_typed_open_graphs, false, PGC_USERSET, 0,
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
}

static void
check_row_bound(int rows, int max_rows)
{
	if (rows > max_rows)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL query exceeded max_rows (%d)", max_rows),
				 errhint("Narrow the MATCH/WHERE clauses or explicitly raise the row bound.")));
}

static void
path_state_limit_exceeded(int max_states)
{
	ereport(ERROR,
			(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
			 errmsg("GQL query exceeded max_states (%d)", max_states),
			 errhint("Use a more selective start predicate, a smaller hop bound or a larger state bound.")));
}

static void
check_path_state_bound(int *states, int max_states)
{
	if ((*states)++ == max_states)
		path_state_limit_exceeded(max_states);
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

static Oid
projection_collation(const GqlExpr *expr)
{
	return expr->type == TEXTOID || expr->kind == GQL_EXPR_LABELS ?
		C_COLLATION_OID : get_typcollation(expr->type);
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

typedef struct GqlResultPage
{
	GqlResultWindow window;
	Tuplestorestate *store;
	int			max_rows;
	int			rows;
} GqlResultPage;

static bool
result_page_full(const GqlResultPage *page)
{
	return page->window.limit >= 0 && page->rows >= page->window.limit;
}

static bool
accept_result_row(GqlResultPage *page)
{
	if (result_page_full(page))
		return false;
	if (page->window.offset > 0)
	{
		page->window.offset--;
		return false;
	}
	check_row_bound(++page->rows, page->max_rows);
	return true;
}

typedef struct GqlQueryOutput
{
	TupleDesc	desc;
	Tuplesortstate *sort;
	TupleTableSlot *input;
	Tuplestorestate *result_input;
	GqlResultPage page;
	Oid			casts[GQL_QUERY_MAX_INPUT_COLUMNS];
	Bitmapset  *frame_casts;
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
			if (bms_is_member(i, output->frame_casts))
				values[i] = PointerGetDatum(gql_property_frame_to_jsonb(values[i]));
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

static Portal
open_query_cursor(GqlQueryPlan *plan, const char *sql, int first, int count)
{
	Portal		portal;
	int			guc_level = plan->wide_fixed_match ? NewGUCNestLevel() : 0;

	PG_TRY();
	{
		/* Large join estimates can trigger expensive JIT compilation without statistics. */
		if (guc_level != 0)
			set_config_option("jit", "off", PGC_USERSET, PGC_S_SESSION,
							  GUC_ACTION_SAVE, true, ERROR, false);
		portal = SPI_cursor_open_with_args(NULL, sql, count,
										   count == 0 ? NULL : plan->types + first,
										   count == 0 ? NULL : plan->values + first,
										   count == 0 ? NULL : plan->nulls + first, true, 0);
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
	return owner != NULL && owner->dispatch_token != NULL &&
		request_session.dispatch_user == GetUserId() &&
		memcmp(token, VARDATA(owner->dispatch_token), GQL_DISPATCH_TOKEN_SIZE) == 0;
}

const GqlQueryPlan *
gql_active_scalar_dispatch(const char *token)
{
	const GqlQueryPlan *owner = request_session.dispatch_plan;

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
	FuncCallContext *funcctx;
	GqlFixedProductState *state;
	MemoryContext caller = CurrentMemoryContext;
	bool		found = false;

	if (SRF_IS_FIRSTCALL())
	{
		const GqlQueryPlan *plan = request_session.dispatch_plan;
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
	Datum	   *values;
	char	   *nulls;
	bool		isnull;
	bool		hit;
	int			guc_level;

	if (fragment->occurrence_arg < 1 || fragment->occurrence_arg >= fragment->first_capture ||
		fragment->first_capture > fragment->nargs + 1)
		elog(ERROR, "unexpected GQL EXISTS argument layout");
	values = palloc_array(Datum, fragment->nargs);
	nulls = palloc_array(char, fragment->nargs);
	memcpy(values, fragment->values, fragment->nargs * sizeof(Datum));
	memcpy(nulls, fragment->nulls, fragment->nargs);
	for (int i = 0; i < fragment->nargs - fragment->first_capture + 2; i++)
	{
		int			arg = i == 0 ? fragment->occurrence_arg - 1 : fragment->first_capture + i - 2;

		values[arg] = fields[i];
		nulls[arg] = missing[i] ? 'n' : ' ';
	}
	guc_level = fragment->wide_fixed_match ? NewGUCNestLevel() : 0;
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
	}
	PG_FINALLY();
	{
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

	if (desc->natts != fragment->nargs - fragment->first_capture + 2 || TupleDescAttr(desc, 0)->attisdropped ||
		TupleDescAttr(desc, 0)->atttypid != INT4OID)
		elog(ERROR, "unexpected GQL EXISTS input shape");
	for (int i = 1; i < desc->natts; i++)
		if (TupleDescAttr(desc, i)->attisdropped ||
			TupleDescAttr(desc, i)->atttypid != fragment->types[fragment->first_capture + i - 2])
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
	const GqlQueryPlan *owner = request_session.dispatch_plan;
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
	const GqlQueryPlan *owner = request_session.dispatch_plan;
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

static void
execute_initial_page(GqlQueryPlan *page, bool session_request)
{
	while (page != NULL)
	{
		GqlQueryPlan *next = page->next_initial_page;

		if (session_request)
			request_session.dispatch_plan = page;
		execute_initial_page_batch(page);
		page = next;
	}
}

static void
fetch_result_rows(Portal portal, GqlResultPage *page, bool apply_window, GqlQueryOutput *projection)
{
	int			rows = 0;

	if (projection != NULL)
	{
		TupleDesc	desc = portal->tupDesc;

		if (desc->natts != projection->desc->natts || desc->natts > GQL_QUERY_MAX_COLUMNS)
			elog(ERROR, "unexpected GQL result projection width");
		for (int i = 0; i < desc->natts; i++)
		{
			Oid			type = TupleDescAttr(projection->desc, i)->atttypid;

			if (OidIsValid(projection->casts[i]))
				type = bms_is_member(i, projection->frame_casts) ? gql_type_oid("property_scalar") : JSONBOID;
			if (TupleDescAttr(desc, i)->atttypid != type)
				elog(ERROR, "unexpected SQL carrier for GQL result column %d", i + 1);
		}
	}
	for (;;)
	{
		uint64		fetched;

		CHECK_FOR_INTERRUPTS();
		SPI_cursor_fetch(portal, true, apply_window ? 128 : Min(128, page->max_rows - rows + 1));
		fetched = SPI_processed;
		if (!apply_window)
		{
			rows += (int) fetched;
			check_row_bound(rows, page->max_rows);
		}
		for (uint64 i = 0; i < fetched; i++)
			if (!apply_window || accept_result_row(page))
			{
				HeapTuple	tuple = SPI_tuptable->vals[i];

				if (projection != NULL)
				{
					Datum		values[GQL_QUERY_MAX_COLUMNS];
					bool		nulls[GQL_QUERY_MAX_COLUMNS];

					heap_deform_tuple(tuple, SPI_tuptable->tupdesc, values, nulls);
					tuple = form_projected_tuple(projection, values, nulls);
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
execute_buffered_results(GqlQueryPlan *plan, GqlQueryOutput *output, bool apply_window)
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
	Portal		portal;

	if (SPI_register_relation(&input) != SPI_OK_REL_REGISTER)
		elog(ERROR, "could not register GQL result input");
	portal = open_query_cursor(plan, plan->result_sql, plan->result_args,
							   plan->nargs - plan->result_args);
	/* An executor-side page drains the cursor even after the page is full. */
	fetch_result_rows(portal, &output->page, apply_window, NULL);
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
destroy_mutations(DestReceiver *self)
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

static int
insert_stage_natts(const GqlInsertStage *stage)
{
	return stage->ncolumns + stage->nkeys + stage->check_endpoints + stage->match_filter +
		stage->check_path_budget + stage->match_key + (stage->rank_matches ? 4 : 0);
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
	Datum	   *ids = palloc_array(Datum, nbindings * insert->nlock_columns);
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
		int			rows = nbindings - Min(page->window.offset, nbindings);

		if (page->window.limit >= 0)
			rows = Min(rows, page->window.limit);
		check_row_bound(rows, page->max_rows);
	}
	if (insert->lock_sql != NULL)
		lock_insert_endpoints(plan, matches, match_desc, nbindings, snapshot);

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
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 errmsg("the current role has no GQL home graph"),
				 errhint("Set %s for the role with ALTER ROLE ... SET.", GQL_HOME_GRAPH_SETTING)));
	return graph;
}

static void
validate_query_graph_storage(GqlGraphRef *graph, bool writable)
{
	Oid			types[] = {TEXTOID, BOOLOID, BOOLOID};
	Datum		values[] = {CStringGetTextDatum(graph->schema), BoolGetDatum(writable),
		BoolGetDatum(OidIsValid(graph->auth_role))};
	Datum		format;
	bool		isnull;
	char	   *version;

	if (SPI_execute_with_args("SELECT gql._graph_storage_version($1, $2, $3)", lengthof(types), types,
							  values, NULL, !writable, 1) != SPI_OK_SELECT || SPI_processed != 1)
		elog(ERROR, "could not validate the GQL graph");
	format = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	if (isnull)
		elog(ERROR, "GQL graph storage validation returned NULL");
	version = TextDatumGetCString(format);
	graph->typed_properties = strcmp(version, GQL_FORMAT_JSONB) != 0;
	graph->has_edge_direction = strcmp(version, GQL_FORMAT_TYPED_DIRECTION) == 0 ||
		strcmp(version, GQL_FORMAT_TYPED_INCARNATION) == 0;
	if (strcmp(version, GQL_FORMAT_TYPED_INCARNATION) == 0)
		graph->reference_graph = get_relname_relid("_graph", get_namespace_oid(graph->schema, false));
	pfree(version);
	SPI_freetuptable(SPI_tuptable);
}

GqlGraphRef
gql_validate_query_graph(const char *graph_name, bool writable, Oid auth_role)
{
	GqlGraphRef graph = {.name = graph_name, .schema = gql_resolve_graph_storage(graph_name),
		.auth_role = auth_role};

	validate_query_graph_storage(&graph, writable);
	return graph;
}

void
gql_resolve_session_graph(GqlGraphRef *ref)
{
	Oid			graph = ref->session_graph;

	ref->session_graph = InvalidOid;
	if (!gql_resolve_graph_identity(graph, ref))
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
						 bool *isnull, MemoryContext caller)
{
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
	sql = key == NULL ?
		psprintf("SELECT r._incarnation %s WHERE r.id OPERATOR(gql.=) $1", from) :
		psprintf("SELECT r._incarnation, CASE WHEN r._incarnation OPERATOR(pg_catalog.=) $2"
				 " THEN gql.get_property_scalar(r.properties, $3) END"
				 " %s WHERE r.id OPERATOR(gql.=) $1", from);
	if (SPI_execute_with_args(sql, key == NULL ? 1 : lengthof(types),
							  types, args, NULL, true, 1) != SPI_OK_SELECT)
		elog(ERROR, "could not read a GQL element reference");
	if (SPI_processed == 0)
	{
		Oid			schema = get_namespace_oid(graph->schema, false);

		/* Do not distinguish an absent row from one hidden by RLS, even at an endpoint. */
		if (key == NULL ||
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
	if (key == NULL)
		ref->incarnation = *incarnation;
	else
	{
		if (memcmp(incarnation->data, ref->incarnation.data, UUID_LEN) != 0)
			report_deleted_element_reference();
		result = SPI_getbinval(tuple, desc, 2, isnull);
		if (!*isnull)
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
	(void) lookup_element_reference(&graph, &ref, NULL, &isnull, caller);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not close SPI for a GQL element reference");
	PG_RETURN_BYTEA_P(gql_pack_element_reference(&ref));
}

Datum
pg_gql_pack_node_reference(PG_FUNCTION_ARGS)
{
	return pack_element_reference(fcinfo, true);
}

Datum
pg_gql_pack_edge_reference(PG_FUNCTION_ARGS)
{
	return pack_element_reference(fcinfo, false);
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

Datum
gql_read_reference_property(const bytea *value, text *key, bool *isnull)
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
	result = lookup_element_reference(&graph, &ref, key, isnull, caller);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not close SPI for GQL property access");
	MemoryContextSwitchTo(caller);
	return result;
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

static void
init_request_session(Oid entrypoint, GqlGraphRef *working)
{
	Oid			principal = GetSessionUserId();

	if (request_session.entrypoint != entrypoint || request_session.principal != principal)
	{
		const char *home = configured_home_graph(principal);

		/* Pin the graph object, not its name or the privileges of this request. */
		request_session.graph = home == NULL ? InvalidOid : gql_graph_catalog_id(home);
		request_session.time_zone_displacement = "+00:00";
		request_session.entrypoint = entrypoint;
		request_session.principal = principal;
	}
	working->auth_role = principal;
	working->session_graph = request_session.graph;
}

static HTAB *
read_bound_parameters(ArrayType *array, bool session_request)
{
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
			continue;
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
			entry->value.bound_isnull = true;
			entry->value.bound_exact_scale = null_scale;
			switch (null_kind)
			{
				case GQL_PROPERTY_BOOL:
					entry->value.bound_type = BOOLOID;
					break;
				case GQL_PROPERTY_INT:
					entry->value.bound_type = INT4OID;
					break;
				case GQL_PROPERTY_FLOAT:
					entry->value.bound_type = FLOAT8OID;
					break;
				case GQL_PROPERTY_STRING:
					entry->value.bound_type = TupleDescAttr(desc, 1)->atttypid;
					break;
				case GQL_PROPERTY_EXACT:
					entry->value.bound_type = NUMERICOID;
					break;
				case GQL_REQUEST_NODE:
				case GQL_REQUEST_EDGE:
					entry->value.bound_type = gql_type_oid(null_kind == GQL_REQUEST_NODE ?
														 "node_reference" : "edge_reference");
					entry->value.bound_reference = true;
					break;
			}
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

				if (!session_request)
					ereport(ERROR,
							(errcode(ERRCODE_DATATYPE_MISMATCH),
							 errmsg("a GQL exact query scalar is not a supported typed parameter"),
							 errhint("Bind an exact number through the JSONB parameter input instead.")));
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
	report_request_completion(GQL_STATUS_OMITTED_RESULT, "omitted");
	if (close_session)
	{
		request_session.entrypoint = InvalidOid;
		request_session.principal = InvalidOid;
		request_session.graph = InvalidOid;
		request_session.time_zone_displacement = NULL;
	}
}

static Datum
execute_catalog_request(FunctionCallInfo fcinfo, const char *source, Datum source_arg)
{
	ReturnSetInfo *result;
	Oid			type = TEXTOID;
	const char *session_close;

	/* Validate the program before requiring the SQL omitted-result shape. */
	session_close = gql_check_catalog_request_syntax(source);
	result = require_omitted_result(fcinfo, "a GQL catalog request");
	if (session_close != NULL)
		source_arg = PointerGetDatum(cstring_to_text_with_len(source, session_close - source));
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL catalog request");
	/* Invoke the SQL entry point to retain its EXECUTE privilege check. */
	request_session.catalog_bridge = true;
	if (SPI_execute_with_args("SELECT gql.execute_ddl($1)", 1, &type, &source_arg,
							  NULL, false, 0) != SPI_OK_SELECT)
		elog(ERROR, "could not execute GQL catalog request");
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not finish SPI for GQL catalog request");
	finish_omitted_request(result, session_close != NULL);
	PG_RETURN_NULL();
}

static Datum
execute_query(FunctionCallInfo fcinfo, bool writable, bool typed, bool session_request)
{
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
	bool		empty_initial_input = false;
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
	TupleTableSlot *match_input = NULL;
	TupleDesc	match_desc = NULL;
	GqlQueryOutput output = {.request_semantics = session_request};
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
	{
		Size		size = toast_raw_datum_size(PG_GETARG_DATUM(0));

		if (size <= VARHDRSZ || size >= VARHDRSZ + GQL_IDENTIFIER_BUFSIZE)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("GQL graph name must contain 1 to %d characters", GQL_MAX_IDENTIFIER_CHARS)));
		graph_name = text_to_cstring(PG_GETARG_TEXT_PP(0));
		if (gql_identifier_too_long(graph_name, strlen(graph_name)))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("GQL graph name must contain 1 to %d characters", GQL_MAX_IDENTIFIER_CHARS)));
	}
	if (toast_raw_datum_size(PG_GETARG_DATUM(query_arg)) - VARHDRSZ > GQL_QUERY_MAX_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL query exceeds %d bytes", GQL_QUERY_MAX_BYTES)));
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
		bound_parameters = read_bound_parameters(PG_GETARG_ARRAYTYPE_P(parameters_arg), session_request);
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
		init_request_session(fcinfo->flinfo->fn_oid, &working);
		if (gql_request_starts_graph_ddl(source))
			return execute_catalog_request(fcinfo, source, PG_GETARG_DATUM(query_arg));
	}
	query = gql_parse_query(source, parameters, bound_parameters, session_request);
	if (session_request)
	{
		if (query->session_set_tz != NULL)
			request_session.time_zone_displacement =
				MemoryContextStrdup(TopMemoryContext, query->session_set_tz);
		if (query->session_reset_graph)
		{
			const char *home = configured_home_graph(working.auth_role);

			request_session.graph = home == NULL ? InvalidOid : gql_graph_catalog_id(home);
			working.session_graph = request_session.graph;
		}
		if (query->session_set_graph != NULL)
		{
			Oid			cat_id = gql_graph_catalog_id(query->session_set_graph);

			if (!OidIsValid(cat_id))
				(void) gql_validate_query_graph(query->session_set_graph, false, working.auth_role);
			request_session.graph = cat_id;
			working.session_graph = cat_id;
		}
		if (query->session_command_only)
		{
			omitted_result = require_omitted_result(fcinfo, "a GQL session or transaction command");
			finish_omitted_request(omitted_result, query->session_close != GQL_SESSION_KEEP);
			PG_RETURN_NULL();
		}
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
		if (query->session_close == GQL_SESSION_CLOSE_ONLY)
		{
			finish_omitted_request(omitted_result, true);
			PG_RETURN_NULL();
		}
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

		/* Keep the planner's carrier through DISTINCT, ordering, and paging. */
		if (!attr->attisdropped && attr->atttypmod == -1 && attr->atttypid != type &&
			session_request && !writable && !query->is_select &&
			!query->quantified && !gql_has_path_selection(query) && plan->result_sql == NULL &&
			attr->atttypid == gql_compatible_request_projection_type(expr))
		{
			type = output.casts[column] = attr->atttypid;
			if (type == JSONBOID)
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
		if (writable && XactReadOnly)
			ereport(ERROR,
					(errcode(GQL_STATUS_READ_ONLY_TRANSACTION),
					 errmsg("cannot execute a data-modifying GQL statement in a read-only transaction"),
					 gql_status_detail(GQL_STATUS_READ_ONLY_TRANSACTION)));
		/* Do not evaluate the initial page until the result descriptor is accepted. */
		request_session.dispatch_user = GetUserId();
		execute_initial_page(initial_page, true);
		request_session.dispatch_plan = plan;
	}
	input_columns = list_length(plan->result_inputs);
	output.desc = result_desc;
	Assert((plan->result_sql == NULL && (writable || !query->quantified)) ||
		   input_columns <= GQL_QUERY_MAX_INPUT_COLUMNS);
	if (plan->result_sql != NULL)
	{
		output.desc = CreateTemplateTupleDesc(input_columns);
		output.result_input = tuplestore_begin_heap(false, false, work_mem);
	}
	if (plan->result_sql != NULL || (!writable && query->quantified))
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
				!input->elementwise && input->kind == GQL_EXPR_PROPERTY;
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
					type = JSONBARRAYOID;
				snprintf(name, sizeof(name), "c%d", column + 1);
				TupleDescInitEntry(output.desc, column + 1, name, type, -1, 0);
				if (!placeholder && input != NULL && type == input->type)
					TupleDescInitEntryCollation(output.desc, column + 1, projection_collation(input));
			}
			if (check_property && !raw)
			{
				output.casts[column] = input->type;
				if (output.cast_context == NULL)
					output.cast_context = AllocSetContextCreate(query_context, "GQL path projection",
															  ALLOCSET_SMALL_SIZES);
			}
		}

	output.page.window = plan->window;
	output.page.max_rows = max_rows;
	if (plan->result_sql == NULL &&
		((!writable && query->quantified && (query->distinct || query->result_page.order_by != NIL)) ||
		 (writable && (query->result_page.order_by != NIL ||
					   (query->distinct && (plan->insert == NULL || max_bindings > 1))))))
	{
		sort = begin_result_sort(query, result_desc, query->distinct ? support : NULL);
		if (!writable || plan->insert != NULL)
			sort_input = MakeSingleTupleTableSlot(result_desc, &TTSOpsHeapTuple);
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
			execute_buffered_results(plan, &output, true);
		if (SPI_finish() != SPI_OK_FINISH)
			elog(ERROR, "could not finish SPI for GQL execution");
		if (sort_input != NULL)
			ExecDropSingleTupleTableSlot(sort_input);
		if (sort != NULL)
			finish_result_sort(sort, result_desc, query->distinct ? support : NULL, &output.page);
		goto finish_request;
	}

	if (!query->quantified)
	{
		if (plan->read_batches != NIL)
			execute_read_batches(plan, &output);
		else
			fetch_result_rows(open_query_cursor(plan, plan->sql, 0, plan->nargs), &output.page,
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
		query = gql_parse_query(query->source, parameters, bound_parameters, session_request);
		plan = gql_plan_query(query, &working, parameters, empty_initial_input, chunk_expand, false,
							  enable_shortest_layer_expand, enable_fixed_cycle_count,
							  enable_fixed_leaf_count, request_result);
		gql_check_page_counts(plan);
	}
	if (plan->path_budget_arg != 0)
		plan->values[plan->path_budget_arg - 1] = Int64GetDatum((int64) max_work + 1);
	portal = open_query_cursor(plan, plan->sql, 0,
							   plan->result_sql != NULL ? plan->result_args : plan->nargs);
	if (empty_initial_input)
	{
		/* Opening checks permissions; fetching would start path expansion. */
		SPI_cursor_close(portal);
		goto finish_read;
	}
	if (plan->path_budget_arg == 0 && (segmented || query->patterns[0].selector != GQL_SELECT_ALL_PATHS))
	{
		MemoryContext old_context = MemoryContextSwitchTo(query_context);

		match_desc = CreateTupleDescCopy(portal->tupDesc);
		matches = begin_path_match_sort(match_desc, input_columns, segmented ? match_support : NULL);
		match_input = MakeSingleTupleTableSlot(match_desc, &TTSOpsHeapTuple);
		MemoryContextSwitchTo(old_context);
	}
	for (;;)
	{
		uint64		i;
		uint64		fetched;

		CHECK_FOR_INTERRUPTS();
		SPI_cursor_fetch(portal, true,
						 plan->path_budget_arg != 0 ? 128 : Min(128, max_work - states + 1));
		fetched = SPI_processed;
		for (i = 0; i < fetched; i++)
		{
			HeapTuple	tuple = SPI_tuptable->vals[i];
			bool		isnull;
			Datum		emit;

			if (plan->path_budget_arg != 0)
			{
				Datum		exhausted = SPI_getbinval(tuple, SPI_tuptable->tupdesc, input_columns + 2, &isnull);

				Assert(!isnull);
				if (DatumGetBool(exhausted))
					path_state_limit_exceeded(max_work);
			}
			else
				check_path_state_bound(&states, max_work);
			emit = SPI_getbinval(tuple, SPI_tuptable->tupdesc, input_columns + 1, &isnull);
			if (isnull || !DatumGetBool(emit))
				continue;
			if (matches != NULL)
				put_sort_tuple(matches, match_input, tuple);
			else
				emit_path_tuple(tuple, SPI_tuptable->tupdesc, &output);
		}
		SPI_freetuptable(SPI_tuptable);
		if (fetched == 0)
			break;
	}
	SPI_cursor_close(portal);

finish_read:
	if (matches != NULL)
	{
		ExecDropSingleTupleTableSlot(match_input);
		finish_path_matches(matches, match_desc, input_columns,
							query->patterns[0].selector, query->patterns[0].selector_count,
							segmented ? &match_support[3] : NULL, emit_path_match, &output);
		FreeTupleDesc(match_desc);
	}
	if (plan->result_sql != NULL)
		execute_buffered_results(plan, &output, plan->apply_result_window);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not finish SPI for GQL execution");
	if (sort != NULL)
	{
		ExecDropSingleTupleTableSlot(sort_input);
		finish_result_sort(sort, result_desc, query->distinct ? support : NULL, &output.page);
	}
	if (output.cast_context != NULL)
		MemoryContextDelete(output.cast_context);
finish_request:
	if (omitted_result != NULL)
	{
		tuplestore_end(output.page.store);
		FreeTupleDesc(result_desc);
		finish_omitted_request(omitted_result, query->session_close != GQL_SESSION_KEEP);
	}
	else if (session_request)
	{
		bool		empty = tuplestore_tuple_count(output.page.store) == 0;

		report_request_completion(empty ? ERRCODE_NO_DATA : ERRCODE_SUCCESSFUL_COMPLETION,
								  empty ? "empty binding table" : "binding table");
	}
	PG_RETURN_NULL();
}

Datum
pg_gql_query(PG_FUNCTION_ARGS)
{
	return execute_query(fcinfo, false, false, false);
}

Datum
pg_gql_query_typed(PG_FUNCTION_ARGS)
{
	return execute_query(fcinfo, false, true, false);
}

Datum
pg_gql_request(PG_FUNCTION_ARGS)
{
	Datum		result;

	if (request_session.active)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("a GQL request is already active in this session")));
	request_session.active = true;
	PG_TRY();
	{
		result = execute_query(fcinfo, false, true, true);
	}
	PG_FINALLY();
	{
		request_session.active = false;
		request_session.catalog_bridge = false;
		request_session.dispatch_plan = NULL;
		request_session.warning = 0;
	}
	PG_END_TRY();
	return result;
}

Datum
pg_gql_session_time_zone_displacement(PG_FUNCTION_ARGS)
{
	if (request_session.time_zone_displacement == NULL ||
		request_session.principal != GetSessionUserId() ||
		!OidIsValid(get_func_namespace(request_session.entrypoint)))
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text(request_session.time_zone_displacement));
}

Datum
pg_gql_execute(PG_FUNCTION_ARGS)
{
	return execute_query(fcinfo, true, false, false);
}
