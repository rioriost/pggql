/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/detoast.h"
#include "access/xact.h"
#include "catalog/pg_collation_d.h"
#include "catalog/pg_type_d.h"
#include "executor/executor.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "nodes/params.h"
#include "parser/parse_oper.h"
#include "tcop/dest.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/guc.h"
#include "utils/hsearch.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/queryenvironment.h"
#include "utils/snapmgr.h"
#include "utils/sortsupport.h"
#include "utils/tuplesort.h"

#include "../storage.h"
#include "query.h"

PG_FUNCTION_INFO_V1(pg_gql_query);
PG_FUNCTION_INFO_V1(pg_gql_execute);

static bool enable_chunk_expand;
static bool enable_shortest_bfs;
static bool enable_shortest_layer_expand;
static bool enable_fixed_cycle_count;
static bool enable_fixed_leaf_count;
static bool fabric_compatibility;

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
	DefineCustomBoolVariable("pg_gql.fabric_compatibility",
							 "Use the read-only Microsoft Fabric Graph compatibility profile for GQL.",
							 NULL, &fabric_compatibility, false, PGC_USERSET, 0,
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
	return expr->kind == GQL_EXPR_ELEMENT_ID || expr->kind == GQL_EXPR_LABELS ?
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

			/* Identity equality does not depend on the caller's column collation. */
			if (!used[index])
				keys[nkeys++] = (GqlSortKey) {index + 1, false, false,
					query->result_page.order_by != NIL || expr->kind == GQL_EXPR_ELEMENT_ID ?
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
	MemoryContext cast_context;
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

static void
emit_path_values(GqlQueryOutput *output, Datum *values, bool *nulls)
{
	HeapTuple	tuple;

	if (output->cast_context != NULL)
	{
		MemoryContext old = MemoryContextSwitchTo(output->cast_context);

		for (int i = 0; i < output->desc->natts; i++)
			if (OidIsValid(output->casts[i]) && !nulls[i])
				values[i] = gql_cast_property(DatumGetJsonbP(values[i]), output->casts[i], &nulls[i]);
		MemoryContextSwitchTo(old);
	}
	tuple = heap_form_tuple(output->desc, values, nulls);
	emit_result_tuple(output, tuple);
	heap_freetuple(tuple);
	if (output->cast_context != NULL)
		MemoryContextReset(output->cast_context);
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
	Portal		portal = SPI_cursor_open_with_args(NULL, sql, count, plan->types + first,
												   plan->values + first, plan->nulls + first, true, 0);

	if (portal == NULL)
		elog(ERROR, "could not open GQL query cursor");
	return portal;
}

static void
fetch_result_rows(Portal portal, GqlResultPage *page, bool apply_window)
{
	int			rows = 0;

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
				tuplestore_puttuple(page->store, SPI_tuptable->vals[i]);
		SPI_freetuptable(SPI_tuptable);
		if (fetched == 0)
			break;
	}
	SPI_cursor_close(portal);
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
	fetch_result_rows(portal, &output->page, apply_window);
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

static Datum
execute_query(FunctionCallInfo fcinfo, bool writable)
{
	GqlQuery   *query;
	GqlQueryPlan *plan;
	Jsonb	   *parameters;
	char	   *graph;
	int			max_rows;
	int			max_work;
	int			max_bindings = 1;
	int			write_max_states = GQL_WRITE_DEFAULT_MAX_STATES;
	int			input_columns;
	int			states = 0;
	bool		chunk_expand;
	bool		segmented;
	bool		explicit_states = writable && PG_NARGS() == 7;
	bool		explicit_bindings = (writable && PG_NARGS() == 6) || explicit_states;
	ListCell   *cell;
	ReturnSetInfo *result;
	Portal		portal;
	Oid			graph_type = TEXTOID;
	Datum		graph_value;
	Tuplesortstate *sort = NULL;
	TupleTableSlot *sort_input = NULL;
	Tuplesortstate *matches = NULL;
	TupleTableSlot *match_input = NULL;
	TupleDesc	match_desc = NULL;
	GqlQueryOutput output = {0};
	MemoryContext query_context = CurrentMemoryContext;
	SortSupportData support[GQL_QUERY_MAX_COLUMNS] = {0};
	SortSupportData match_support[4] = {0};

	if (PG_NARGS() != 5 && !explicit_bindings)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL %s function has an outdated SQL definition", writable ? "execute" : "query"),
				 errhint("Recreate the development database after updating pg_gql.")));
	if (PG_ARGISNULL(0) || PG_ARGISNULL(1) || PG_ARGISNULL(2) ||
		PG_ARGISNULL(3) || PG_ARGISNULL(4) || (explicit_bindings && PG_ARGISNULL(5)) ||
		(explicit_states && PG_ARGISNULL(6)))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("GQL graph, query, parameters and bounds must not be null")));
	if (toast_raw_datum_size(PG_GETARG_DATUM(0)) <= VARHDRSZ ||
		toast_raw_datum_size(PG_GETARG_DATUM(0)) >= VARHDRSZ + NAMEDATALEN)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("graph name must contain 1 to %d bytes", NAMEDATALEN - 1)));
	if (toast_raw_datum_size(PG_GETARG_DATUM(1)) - VARHDRSZ > GQL_QUERY_MAX_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL query exceeds 65536 bytes")));
	if (toast_raw_datum_size(PG_GETARG_DATUM(2)) - VARHDRSZ > GQL_QUERY_MAX_PARAMETER_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL parameters exceed 1048576 bytes")));
	max_rows = PG_GETARG_INT32(3);
	if (max_rows < 1 || max_rows > 1000000)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL max_rows must be between 1 and 1000000")));
	max_work = PG_GETARG_INT32(4);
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
	parameters = PG_GETARG_JSONB_P(2);
	if (!JB_ROOT_IS_OBJECT(parameters))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL parameters must be a JSON object")));
	graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	query = gql_parse_query(text_to_cstring(PG_GETARG_TEXT_PP(1)), fabric_compatibility);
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
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL execution");
	graph_value = PG_GETARG_DATUM(0);
	if (SPI_execute_with_args("SELECT gql._check_graph($1)", 1, &graph_type,
							 &graph_value, NULL, !writable, 0) != SPI_OK_SELECT)
		elog(ERROR, "could not validate the GQL graph");
	SPI_freetuptable(SPI_tuptable);
	segmented = gql_segmented_path(query);
	chunk_expand = !writable && enable_chunk_expand && query->quantified && !segmented &&
		query->patterns[0].edges[0].max_hops > 0 && gql_adjacency_allowed(graph);

	MemoryContextSwitchTo(query_context);
	plan = gql_plan_query(query, graph, parameters, chunk_expand, enable_shortest_bfs,
						  enable_shortest_layer_expand, enable_fixed_cycle_count, enable_fixed_leaf_count);

	InitMaterializedSRF(fcinfo, MAT_SRF_USE_EXPECTED_DESC | MAT_SRF_BLESS);
	result = (ReturnSetInfo *) fcinfo->resultinfo;
	if (result->setDesc->natts != list_length(query->projections))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL result column count does not match RETURN")));
	foreach(cell, query->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		int			column = foreach_current_index(cell);
		Form_pg_attribute attr = TupleDescAttr(result->setDesc, column);

		if (attr->attisdropped || attr->atttypid != expr->type || attr->atttypmod != -1)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL result column %d has the wrong SQL type", column + 1),
					 errhint("GRAPH_ID returns gql.graphid, ELEMENT_ID and LABEL text, LABELS text[], "
							 "labeled predicates boolean, properties jsonb, bare singleton nodes and edges "
							 "gql.node_value and gql.edge_value, bare paths gql.path_value, "
							 "ELEMENTS gql.path_element[], GROUP_ELEMENTS gql.node_value[] or gql.edge_value[], "
							 "and GROUP_PATHS gql.path_value[] for a flat group. Nested lists return jsonb[]. "
							 "PATH_LENGTH integer, COUNT bigint, and NODE_IDS/EDGE_IDS and group variables gql.graphid[]. "
							 "Property casts and aggregates require their exact SQL result type.")));
	}
	input_columns = list_length(plan->result_inputs);
	output.desc = result->setDesc;
	if (plan->result_sql != NULL)
	{
		output.desc = CreateTemplateTupleDesc(input_columns);
		output.result_input = tuplestore_begin_heap(false, false, work_mem);
	}
	if (plan->result_sql != NULL || (!writable && query->quantified))
		foreach(cell, plan->result_inputs)
		{
			const GqlExpr *input = gql_projection_input(lfirst(cell));
			int			column = foreach_current_index(cell);
			bool		strict_cast = !writable && input != NULL && !input->elementwise && input->kind == GQL_EXPR_PROPERTY &&
				input->type != JSONBOID;
			bool		raw = strict_cast && gql_has_page(&query->input_page);

			if (plan->result_sql != NULL)
			{
				char		name[NAMEDATALEN];
				Oid			type = input == NULL ? INT4OID : (raw ? JSONBOID : input->type);

				if (!writable && input != NULL &&
					(gql_is_deferred_horizontal(input) || gql_is_hydrated_projection(input)))
					type = plan->graphid_array;
				snprintf(name, sizeof(name), "c%d", column + 1);
				TupleDescInitEntry(output.desc, column + 1, name, type, -1, 0);
				if (input != NULL && type == input->type)
					TupleDescInitEntryCollation(output.desc, column + 1, projection_collation(input));
			}
			if (strict_cast && !raw)
			{
				output.casts[column] = input->type;
				if (output.cast_context == NULL)
					output.cast_context = AllocSetContextCreate(query_context, "GQL path projection",
															  ALLOCSET_SMALL_SIZES);
			}
		}

	output.page.window = plan->window;
	output.page.store = result->setResult;
	output.page.max_rows = max_rows;
	if (plan->result_sql == NULL &&
		((!writable && query->quantified && (query->distinct || query->result_page.order_by != NIL)) ||
		 (writable && (query->result_page.order_by != NIL ||
					   (query->distinct && (plan->insert == NULL || max_bindings > 1))))))
	{
		sort = begin_result_sort(query, result->setDesc, query->distinct ? support : NULL);
		if (!writable || plan->insert != NULL)
			sort_input = MakeSingleTupleTableSlot(result->setDesc, &TTSOpsHeapTuple);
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
			finish_result_sort(sort, result->setDesc, query->distinct ? support : NULL, &output.page);
		PG_RETURN_NULL();
	}

	if (!query->quantified)
	{
		fetch_result_rows(open_query_cursor(plan, plan->sql, 0, plan->nargs), &output.page, false);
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
		query = gql_parse_query(query->source, query->fabric_compatibility);
		plan = gql_plan_query(query, graph, parameters, chunk_expand, false,
							  enable_shortest_layer_expand, enable_fixed_cycle_count, enable_fixed_leaf_count);
	}
	if (plan->path_budget_arg != 0)
		plan->values[plan->path_budget_arg - 1] = Int64GetDatum((int64) max_work + 1);
	portal = open_query_cursor(plan, plan->sql, 0,
							   plan->result_sql != NULL ? plan->result_args : plan->nargs);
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
		execute_buffered_results(plan, &output, gql_has_page(&query->input_page) || query->has_strict_group_result);
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not finish SPI for GQL execution");
	if (sort != NULL)
	{
		ExecDropSingleTupleTableSlot(sort_input);
		finish_result_sort(sort, result->setDesc, query->distinct ? support : NULL, &output.page);
	}
	if (output.cast_context != NULL)
		MemoryContextDelete(output.cast_context);
	PG_RETURN_NULL();
}

Datum
pg_gql_query(PG_FUNCTION_ARGS)
{
	return execute_query(fcinfo, false);
}

Datum
pg_gql_execute(PG_FUNCTION_ARGS)
{
	return execute_query(fcinfo, true);
}
