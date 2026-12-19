/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/genam.h"
#include "access/htup_details.h"
#include "access/skey.h"
#include "access/table.h"
#include "access/tableam.h"
#include "catalog/pg_type_d.h"
#include "executor/spi.h"
#include "executor/tuptable.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "utils/hsearch.h"
#include "utils/memutils.h"
#include "utils/rel.h"
#include "utils/snapmgr.h"
#include "varatt.h"

#include "query.h"

#define GQL_BFS_BATCH 128

typedef struct GqlBfsVertex GqlBfsVertex;

typedef struct GqlBfsKey
{
	int64		id;
	int64		partition;		/* First edge for branched TRAIL, depth for layered WALK. */
} GqlBfsKey;

typedef struct GqlBfsParent
{
	GqlBfsVertex *vertex;
	int64		edge_id;
	struct GqlBfsParent *next;
} GqlBfsParent;

struct GqlBfsVertex
{
	GqlBfsKey	key;
	int			depth;
	int			path_count;
	GqlBfsVertex *next;
	GqlBfsParent *parents;
};

typedef struct GqlBfsSide
{
	HTAB	   *visited;
	GqlBfsVertex *frontier;
	int			count;
	int			depth;
} GqlBfsSide;

typedef enum GqlBfsOutput
{
	GQL_BFS_WITNESSES,
	GQL_BFS_SCALAR_ROWS,
	GQL_BFS_DISTINCT_SCALARS
} GqlBfsOutput;

typedef struct GqlBfsDirect
{
	GqlShortestPlan *shortest;
	Snapshot	snapshot;
	Relation	nodes_rel;
	Relation	pkey_rel;
	IndexScanDesc node_scan;
	TupleTableSlot *node_slot;
	GqlRlsFilter nodes_rls;
	Relation	edges_rel;
	Relation	outgoing_rel;
	Relation	incoming_rel;
	IndexScanDesc outgoing_scan;
	IndexScanDesc incoming_scan;
	TupleTableSlot *slot;
	GqlRlsFilter edges_rls;
	const char *edge_label;
	Size		edge_label_len;
} GqlBfsDirect;

typedef struct GqlBfs
{
	GqlQuery *query;
	GqlQueryPlan *plan;
	GqlBfsDirect *direct;
	SPIPlanPtr	project;
	TupleDesc	project_desc;
	Datum	   *project_values;
	bool	   *project_nulls;
	GqlBfsOutput output;
	Datum	   *nodes;
	Datum	   *edges;
	Datum	   *path_nodes;
	Datum	   *path_edges;
	GqlBfsParent **choices;
	HTAB	   *viable;
	int			max_states;
	int			states;
	int			min_hops;
	int			max_hops;
	int64		path_limit;
	int64		groups_left;
	int			selected;
	int			batch_rows;
	int			buffer_depth;
	int			rows;
	int			depth;
	int			depth_key_limit;	/* Zero unless depth contributes to the key. */
	void		(*emit) (HeapTuple, TupleDesc, void *);
	void	   *emit_data;
} GqlBfs;

static void
close_direct_scan(GqlBfsDirect *direct)
{
	if (direct == NULL)
		return;
	gql_close_rls_filter(&direct->edges_rls);
	gql_close_rls_filter(&direct->nodes_rls);
	if (direct->outgoing_scan != NULL)
	{
		index_endscan(direct->outgoing_scan);
		direct->outgoing_scan = NULL;
	}
	if (direct->incoming_scan != NULL)
	{
		index_endscan(direct->incoming_scan);
		direct->incoming_scan = NULL;
	}
	if (direct->slot != NULL)
	{
		ExecDropSingleTupleTableSlot(direct->slot);
		direct->slot = NULL;
	}
	if (direct->incoming_rel != NULL)
	{
		index_close(direct->incoming_rel, AccessShareLock);
		direct->incoming_rel = NULL;
	}
	if (direct->outgoing_rel != NULL)
	{
		index_close(direct->outgoing_rel, AccessShareLock);
		direct->outgoing_rel = NULL;
	}
	if (direct->edges_rel != NULL)
	{
		table_close(direct->edges_rel, AccessShareLock);
		direct->edges_rel = NULL;
	}
	if (direct->node_scan != NULL)
	{
		index_endscan(direct->node_scan);
		direct->node_scan = NULL;
	}
	if (direct->node_slot != NULL)
	{
		ExecDropSingleTupleTableSlot(direct->node_slot);
		direct->node_slot = NULL;
	}
	if (direct->pkey_rel != NULL)
	{
		index_close(direct->pkey_rel, AccessShareLock);
		direct->pkey_rel = NULL;
	}
	if (direct->nodes_rel != NULL)
	{
		table_close(direct->nodes_rel, AccessShareLock);
		direct->nodes_rel = NULL;
	}
}

static void
charge_states(GqlBfs *search, int count)
{
	CHECK_FOR_INTERRUPTS();
	if (count > search->max_states - search->states)
	{
		close_direct_scan(search->direct);
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL shortest search exceeded max_states (%d)", search->max_states),
				 errhint("Use a smaller hop bound or a larger state bound.")));
	}
	search->states += count;
}

static void
charge_paths(GqlBfs *search, int64 paths)
{
	int			count = Min(paths, search->max_states);

	if (search->path_limit > 0)
		count = Min(count, search->path_limit - search->selected);
	charge_states(search, count);
	search->selected += count;
}

static ArrayType *
id_array(Datum *ids, int count, Oid graphid)
{
	return construct_array(ids, count, graphid, sizeof(int64), true, TYPALIGN_DOUBLE);
}

static void
set_result_arg(GqlQueryPlan *plan, GqlShortestArg arg, Datum value)
{
	int			index = plan->shortest->result_base + arg;

	plan->values[index] = value;
	plan->nulls[index] = ' ';
}

static void
read_endpoints(const GqlQuery *query, GqlQueryPlan *plan, HeapTuple tuple, TupleDesc desc)
{
	GqlShortestPlan *shortest = plan->shortest;
	bool		need_labels[] = {query->need_start_labels, query->need_end_labels};
	bool		isnull;
	int			column = 5;

	for (int i = 0; i < 2; i++)
	{
		Datum		id = SPI_getbinval(tuple, desc, i + 1, &isnull);
		Datum		properties;

		Assert(!isnull);
		set_result_arg(plan, GQL_SHORTEST_START_ID + i, id);
		properties = SPI_getbinval(tuple, desc, i + 3, &isnull);
		if (!isnull)
			set_result_arg(plan, GQL_SHORTEST_START_PROPERTIES + i, properties);
		else
			plan->nulls[shortest->result_base + GQL_SHORTEST_START_PROPERTIES + i] = 'n';
		if (need_labels[i])
		{
			Datum		labels = SPI_getbinval(tuple, desc, column++, &isnull);

			if (!isnull)
				set_result_arg(plan, GQL_SHORTEST_START_LABELS + i, labels);
			else
				plan->nulls[shortest->result_base + GQL_SHORTEST_START_LABELS + i] = 'n';
		}
	}
}

static Portal
open_frontier(SPIPlanPtr expand, GqlQueryPlan *plan, ArrayType *ids, ArrayType *first_edges)
{
	Portal		portal;

	plan->values[0] = PointerGetDatum(ids);
	plan->nulls[0] = ' ';
	if (first_edges != NULL)
	{
		plan->values[1] = PointerGetDatum(first_edges);
		plan->nulls[1] = ' ';
	}
	portal = SPI_cursor_open(NULL, expand, plan->values, plan->nulls, true);
	plan->values[0] = (Datum) 0;
	plan->nulls[0] = 'n';
	if (first_edges != NULL)
	{
		plan->values[1] = (Datum) 0;
		plan->nulls[1] = 'n';
	}
	if (portal == NULL)
		elog(ERROR, "could not open GQL shortest search frontier");
	return portal;
}

static void
check_frontier_acl(SPIPlanPtr expand, GqlQueryPlan *plan)
{
	GqlShortestPlan *shortest = plan->shortest;
	ArrayType  *empty = construct_empty_array(shortest->graphid);
	ArrayType  *first_edges = shortest->branch_by_edge ? construct_empty_array(INT8OID) : NULL;

	SPI_cursor_close(open_frontier(expand, plan, empty, first_edges));
}

static void
start_side(GqlBfs *search, GqlBfsSide *side, int64 start)
{
	HASHCTL		ctl = {.keysize = sizeof(GqlBfsKey), .entrysize = sizeof(GqlBfsVertex),
					.hcxt = CurrentMemoryContext};
	GqlBfsKey	seed = {.id = start};
	GqlBfsVertex *vertex;

	charge_states(search, 1);
	side->visited = hash_create("GQL shortest vertices", 128, &ctl,
								HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	vertex = hash_search(side->visited, &seed, HASH_ENTER, NULL);
	vertex->depth = 0;
	vertex->path_count = 1;
	vertex->parents = NULL;
	vertex->next = NULL;
	side->frontier = vertex;
	side->count = 1;
	side->depth = 0;
}

static void
record_bfs_edge(GqlBfs *search, GqlBfsSide *side,
				GqlBfsVertex **target_out, GqlBfsVertex *previous,
				int64 from_id, int64 from_partition, int64 next_id, int64 edge_id,
				int64 start, int64 end, int depth, int depth_key_limit,
				bool branch_by_edge, bool by_depth, bool witnesses,
				bool need_counts, bool all, bool reach_only)
{
	bool		seen;
	GqlBfsKey	next = {.id = next_id};
	GqlBfsKey	from = {.id = from_id};
	GqlBfsVertex *vertex;
	GqlBfsParent *parent;

	charge_states(search, 1);
	if (search->viable != NULL && hash_search(search->viable, &next, HASH_FIND, NULL) == NULL)
		return;
	if (branch_by_edge)
	{
		from.partition = from_partition;
		next.partition = depth == 1 ? edge_id : from.partition;
	}
	else if (by_depth)
	{
		from.partition = Min(depth - 1, depth_key_limit);
		next.partition = Min(depth, depth_key_limit);
	}
	if (!reach_only && !by_depth && start == end && next.id == start)
	{
		/* A vertex-simple branch can only reuse its first edge on return. */
		if (branch_by_edge && edge_id == from.partition)
			return;
		/* A return to the seed is terminal, not a second frontier entry. */
		if (*target_out != NULL && !all)
			return;
		if (*target_out == NULL)
		{
			*target_out = palloc0(sizeof(GqlBfsVertex));
			(*target_out)->key.id = next.id;
			(*target_out)->depth = depth;
		}
		vertex = *target_out;
	}
	else
	{
		vertex = hash_search(side->visited, &next, HASH_ENTER, &seen);
		if (seen && (!all || vertex->depth != depth))
			return;
		if (!seen)
		{
			vertex->depth = depth;
			vertex->path_count = 0;
			vertex->parents = NULL;
			vertex->next = side->frontier;
			side->frontier = vertex;
			side->count++;
			if (next.id == end && (!by_depth || depth >= search->min_hops))
				*target_out = vertex;
		}
	}
	if (reach_only || (!witnesses && !need_counts))
		return;
	if (previous == NULL)
		previous = hash_search(side->visited, &from, HASH_FIND, NULL);
	Assert(previous != NULL && previous->depth == depth - 1);
	if (need_counts)
		/* Saturate above any count that can be charged after seeding. */
		vertex->path_count = Min(vertex->path_count + previous->path_count,
								 search->max_states);
	if (!witnesses)
		return;
	parent = palloc(sizeof(GqlBfsParent));
	parent->vertex = previous;
	parent->edge_id = edge_id;
	parent->next = vertex->parents;
	vertex->parents = parent;
}

static bool
slot_text_matches(Datum value, const char *expected, Size expected_len)
{
	struct varlena *v = (struct varlena *) DatumGetPointer(value);
	struct varlena *detoasted = pg_detoast_datum_packed(v);
	bool		match = VARSIZE_ANY_EXHDR(detoasted) == expected_len &&
		memcmp(VARDATA_ANY(detoasted), expected, expected_len) == 0;

	if (detoasted != v)
		pfree(detoasted);
	return match;
}

static bool
node_has_label(Datum labels_datum, const char *expected)
{
	ArrayType  *array = DatumGetArrayTypeP(labels_datum);
	Datum	   *elems;
	bool	   *nulls;
	int			nelems;
	Size		expected_len = strlen(expected);
	bool		found = false;

	deconstruct_array(array, TEXTOID, -1, false, TYPALIGN_INT, &elems, &nulls, &nelems);
	for (int i = 0; i < nelems; i++)
	{
		if (!nulls[i] && slot_text_matches(elems[i], expected, expected_len))
		{
			found = true;
			break;
		}
	}
	pfree(elems);
	pfree(nulls);
	if ((Pointer) array != DatumGetPointer(labels_datum))
		pfree(array);
	return found;
}

static bool
lookup_direct_endpoint(IndexScanDesc scan, TupleTableSlot *slot,
					   GqlRlsFilter *nodes_rls, int64 node_id,
					   const char *required_label)
{
	ScanKeyData skey;

	ScanKeyInit(&skey, 1, BTEqualStrategyNumber, F_INT8EQ, Int64GetDatum(node_id));
	index_rescan(scan, &skey, 1, NULL, 0);
	if (!index_getnext_slot(scan, ForwardScanDirection, slot))
		return false;
	if (nodes_rls != NULL && nodes_rls->active && !gql_eval_rls_slot(nodes_rls, slot))
		return false;
	if (required_label == NULL)
		return true;
	{
		bool		isnull = false;
		Datum		labels = slot_getattr(slot, 3, &isnull);

		return !isnull && node_has_label(labels, required_label);
	}
}

static bool
open_direct_endpoints_and_scan(GqlQueryPlan *plan, GqlBfsDirect *direct,
							   int64 *start_out, int64 *end_out)
{
	GqlShortestPlan *shortest = plan->shortest;
	int			start_idx = shortest->start_arg - 1;
	int			end_idx = shortest->end_arg - 1;
	Snapshot	snapshot;
	Relation	nodes_rel;
	Relation	pkey_rel;
	TupleTableSlot *node_slot;
	IndexScanDesc node_scan;
	int64		start_id;
	int64		end_id;
	bool		matched;

	if (plan->nulls[start_idx] == 'n' || plan->nulls[end_idx] == 'n')
		return false;
	start_id = DatumGetInt64(plan->values[start_idx]);
	end_id = DatumGetInt64(plan->values[end_idx]);
	snapshot = ActiveSnapshotSet() ? GetActiveSnapshot() : GetTransactionSnapshot();

	nodes_rel = table_open(shortest->nodes_oid, AccessShareLock);
	pkey_rel = index_open(shortest->nodes_index_oid, AccessShareLock);
	node_slot = table_slot_create(nodes_rel, NULL);
	node_scan = gql_index_beginscan(nodes_rel, pkey_rel, snapshot, 1, 0);
	gql_open_rls_filter(nodes_rel, &direct->nodes_rls);
	matched = lookup_direct_endpoint(node_scan, node_slot, &direct->nodes_rls,
									 start_id, shortest->start_label) &&
		(start_id == end_id && shortest->end_label == NULL ? true :
		 lookup_direct_endpoint(node_scan, node_slot, &direct->nodes_rls,
								end_id, shortest->end_label));
	if (!matched)
	{
		gql_close_rls_filter(&direct->nodes_rls);
		index_endscan(node_scan);
		ExecDropSingleTupleTableSlot(node_slot);
		index_close(pkey_rel, AccessShareLock);
		table_close(nodes_rel, AccessShareLock);
		return false;
	}
	if (direct->nodes_rls.active)
	{
		direct->nodes_rel = nodes_rel;
		direct->pkey_rel = pkey_rel;
		direct->node_slot = node_slot;
		direct->node_scan = node_scan;
	}
	else
	{
		index_endscan(node_scan);
		ExecDropSingleTupleTableSlot(node_slot);
		index_close(pkey_rel, AccessShareLock);
		table_close(nodes_rel, AccessShareLock);
	}

	plan->values[shortest->result_base + GQL_SHORTEST_START_ID] = Int64GetDatum(start_id);
	plan->nulls[shortest->result_base + GQL_SHORTEST_START_ID] = ' ';
	plan->values[shortest->result_base + GQL_SHORTEST_END_ID] = Int64GetDatum(end_id);
	plan->nulls[shortest->result_base + GQL_SHORTEST_END_ID] = ' ';
	*start_out = start_id;
	*end_out = end_id;

	direct->shortest = shortest;
	direct->snapshot = snapshot;
	direct->edges_rel = table_open(shortest->edges_oid, AccessShareLock);
	direct->slot = table_slot_create(direct->edges_rel, NULL);
	gql_open_rls_filter(direct->edges_rel, &direct->edges_rls);
	direct->edge_label = shortest->edge_label;
	direct->edge_label_len = shortest->edge_label != NULL ? strlen(shortest->edge_label) : 0;
	if (direct->nodes_rls.active || direct->edges_rls.active)
		elog(DEBUG2, "GQL executed native RLS direct BFS");
	return true;
}

static IndexScanDesc
get_direct_edge_scan(GqlBfsDirect *direct, bool outgoing)
{
	if (outgoing)
	{
		if (direct->outgoing_scan == NULL)
		{
			direct->outgoing_rel = index_open(direct->shortest->outgoing_index_oid, AccessShareLock);
			direct->outgoing_scan = gql_index_beginscan(direct->edges_rel, direct->outgoing_rel,
														direct->snapshot, 1, 0);
		}
		return direct->outgoing_scan;
	}
	if (direct->incoming_scan == NULL)
	{
		direct->incoming_rel = index_open(direct->shortest->incoming_index_oid, AccessShareLock);
		direct->incoming_scan = gql_index_beginscan(direct->edges_rel, direct->incoming_rel,
													direct->snapshot, 1, 0);
	}
	return direct->incoming_scan;
}

static void
scan_direct_branch(GqlQuery *query, GqlBfs *search, GqlBfsSide *side,
				   GqlBfsVertex **target_out, GqlBfsVertex *previous,
				   IndexScanDesc scan, int next_attnum, bool exclude_loops,
				   int64 start, int64 end, int depth, int depth_key_limit,
				   bool by_depth, bool witnesses, bool need_counts,
				   bool all, bool reach_only)
{
	GqlBfsDirect *direct = search->direct;
	TupleTableSlot *slot = direct->slot;
	int64		from_id = previous->key.id;
	bool		need_edge_id = witnesses && query->need_edge_ids;
	ScanKeyData skey;

	ScanKeyInit(&skey, 1, BTEqualStrategyNumber, F_INT8EQ, Int64GetDatum(from_id));
	index_rescan(scan, &skey, 1, NULL, 0);
	while (index_getnext_slot(scan, ForwardScanDirection, slot))
	{
		bool		isnull = false;
		int64		next_id;
		int64		edge_id = 0;

		if (direct->edges_rls.active && !gql_eval_rls_slot(&direct->edges_rls, slot))
			continue;
		if (direct->edge_label != NULL)
		{
			Datum		label = slot_getattr(slot, 4, &isnull);

			if (isnull || !slot_text_matches(label, direct->edge_label, direct->edge_label_len))
				continue;
		}
		next_id = DatumGetInt64(slot_getattr(slot, next_attnum, &isnull));
		if (exclude_loops && next_id == from_id)
			continue;
		if (direct->nodes_rls.active &&
			!lookup_direct_endpoint(direct->node_scan, direct->node_slot,
									&direct->nodes_rls, next_id, NULL))
			continue;
		if (need_edge_id)
			edge_id = DatumGetInt64(slot_getattr(slot, 1, &isnull));
		record_bfs_edge(search, side, target_out, previous,
						from_id, 0, next_id, edge_id,
						start, end, depth, depth_key_limit,
						false, by_depth, witnesses, need_counts, all, reach_only);
	}
}

static GqlBfsVertex *
expand_layer_direct(GqlQuery *query, GqlBfs *search, GqlBfsSide *side,
					bool reverse, int64 start, int64 end, bool all, bool reach_only)
{
	GqlShortestPlan *shortest = search->plan->shortest;
	GqlBfsDirect *direct = search->direct;
	int			depth_key_limit = search->depth_key_limit;
	bool		by_depth = depth_key_limit > 0;
	bool		witnesses = search->output == GQL_BFS_WITNESSES;
	bool		need_counts = (all && !witnesses) || search->path_limit > 1;
	int			depth = ++side->depth;
	GqlBfsVertex *target = NULL;
	GqlBfsVertex *frontier = side->frontier;
	int			frontier_count = side->count;
	GqlBfsVertex **ordered = palloc_array(GqlBfsVertex *, frontier_count);
	int			index = frontier_count;

	for (GqlBfsVertex *vertex = frontier; vertex != NULL; vertex = vertex->next)
		ordered[--index] = vertex;
	side->frontier = NULL;
	side->count = 0;

	for (int i = 0; i < frontier_count; i++)
	{
		GqlBfsVertex *previous = ordered[i];

		if (shortest->direction == GQL_EDGE_EITHER)
		{
			scan_direct_branch(query, search, side, &target, previous,
							   get_direct_edge_scan(direct, true), 3, false,
							   start, end, depth, depth_key_limit,
							   by_depth, witnesses, need_counts, all, reach_only);
			scan_direct_branch(query, search, side, &target, previous,
							   get_direct_edge_scan(direct, false), 2, true,
							   start, end, depth, depth_key_limit,
							   by_depth, witnesses, need_counts, all, reach_only);
		}
		else
		{
			bool		use_outgoing = (shortest->direction == GQL_EDGE_OUTGOING) != reverse;
			IndexScanDesc scan = get_direct_edge_scan(direct, use_outgoing);
			int			next_attnum = use_outgoing ? 3 : 2;

			scan_direct_branch(query, search, side, &target, previous,
							   scan, next_attnum, false,
							   start, end, depth, depth_key_limit,
							   by_depth, witnesses, need_counts, all, reach_only);
		}
	}
	pfree(ordered);
	return target;
}

static GqlBfsVertex *
expand_layer(GqlQuery *query, GqlBfs *search, GqlBfsSide *side, SPIPlanPtr expand,
			 int64 start, int64 end, bool all, bool reach_only)
{
	GqlShortestPlan *shortest = search->plan->shortest;
	bool		branch_by_edge = shortest->branch_by_edge;
	int			depth_key_limit = search->depth_key_limit;
	bool		by_depth = depth_key_limit > 0;
	bool		witnesses = search->output == GQL_BFS_WITNESSES;
	bool		need_counts = (all && !witnesses) || search->path_limit > 1;
	int			depth;
	GqlBfsVertex *target = NULL;
	Datum	   *ids;
	Datum	   *first_edges;
	ArrayType  *array;
	ArrayType  *edge_array = NULL;
	Portal		portal;
	int			index = 0;

	if (search->direct != NULL && search->direct->edges_rel != NULL && !branch_by_edge)
		return expand_layer_direct(query, search, side, expand != NULL, start, end, all, reach_only);

	depth = ++side->depth;
	ids = palloc_array(Datum, side->count);
	first_edges = branch_by_edge ? palloc_array(Datum, side->count) : NULL;

	for (GqlBfsVertex *vertex = side->frontier; vertex != NULL; vertex = vertex->next)
	{
		ids[index] = Int64GetDatum(vertex->key.id);
		if (branch_by_edge)
			first_edges[index] = Int64GetDatum(vertex->key.partition);
		index++;
	}
	array = id_array(ids, side->count, shortest->graphid);
	pfree(ids);
	if (branch_by_edge)
	{
		edge_array = id_array(first_edges, side->count, INT8OID);
		pfree(first_edges);
	}
	portal = open_frontier(expand, search->plan, array, edge_array);
	side->frontier = NULL;
	side->count = 0;
	for (;;)
	{
		uint64		fetched;

		SPI_cursor_fetch(portal, true,
						 Min(GQL_BFS_BATCH, search->max_states - search->states + 1));
		fetched = SPI_processed;
		for (uint64 i = 0; i < fetched; i++)
		{
			HeapTuple	tuple = SPI_tuptable->vals[i];
			TupleDesc	desc = SPI_tuptable->tupdesc;
			bool		isnull;
			int64		from_id = DatumGetInt64(SPI_getbinval(tuple, desc, 1, &isnull));
			int64		next_id = DatumGetInt64(SPI_getbinval(tuple, desc, 2, &isnull));
			int64		edge_id = 0;
			int64		from_partition = 0;

			if (branch_by_edge)
			{
				from_partition = DatumGetInt64(SPI_getbinval(tuple, desc, 4, &isnull));
				edge_id = DatumGetInt64(SPI_getbinval(tuple, desc, 3, &isnull));
			}
			else if (witnesses && query->need_edge_ids)
				edge_id = DatumGetInt64(SPI_getbinval(tuple, desc, 3, &isnull));
			record_bfs_edge(search, side, &target, NULL,
							from_id, from_partition, next_id, edge_id,
							start, end, depth, depth_key_limit,
							branch_by_edge, by_depth, witnesses, need_counts, all, reach_only);
		}
		SPI_freetuptable(SPI_tuptable);
		if (fetched == 0)
			break;
	}
	SPI_cursor_close(portal);
	pfree(array);
	if (edge_array != NULL)
		pfree(edge_array);
	return target;
}

static GqlBfsVertex *
search_layers(GqlQuery *query, GqlBfs *search, SPIPlanPtr expand, int64 start, int64 end,
			  bool all)
{
	GqlBfsSide	side;
	int			max_hops = search->max_hops;

	start_side(search, &side, start);
	while (side.count != 0 && (max_hops == GQL_UNBOUNDED || side.depth < max_hops))
	{
		GqlBfsVertex *target = expand_layer(query, search, &side, expand, start, end, all, false);

		if (target != NULL)
			return target;
	}
	return NULL;
}

static void
emit_batch_direct(GqlBfs *search)
{
	/*
	 * Materialize and emit a batch of shortest-path witness rows or scalar
	 * length projections directly into the output tuple descriptor without
	 * round-tripping through an intermediate SPI projection query.
	 */
	GqlQueryPlan *plan = search->plan;
	GqlShortestPlan *shortest = plan->shortest;
	Oid			graphid = shortest->graphid;
	int			ncols = list_length(plan->result_inputs);
	int			npaths = search->output == GQL_BFS_WITNESSES ? search->rows : 1;
	int			repeats = search->output == GQL_BFS_SCALAR_ROWS ? search->rows : 1;
	Datum		start_id = plan->values[shortest->result_base + GQL_SHORTEST_START_ID];
	Datum		end_id = plan->values[shortest->result_base + GQL_SHORTEST_END_ID];

	if (search->project_desc == NULL)
	{
		TupleDesc	desc = CreateTemplateTupleDesc(ncols);
		int			attno = 1;
		ListCell   *cell;

		foreach(cell, plan->result_inputs)
		{
			const GqlExpr *expr = lfirst(cell);
			const GqlExpr *input = gql_projection_input(expr);
			Oid			typid = INT4OID;

			if (input == NULL)
				elog(ERROR, "missing direct GQL shortest projection input");
			switch (input->kind)
			{
				case GQL_EXPR_PATH_LENGTH:
					typid = INT4OID;
					break;
				case GQL_EXPR_NODE_IDS:
				case GQL_EXPR_EDGE_IDS:
					typid = shortest->array_type;
					break;
				case GQL_EXPR_GRAPH_ID:
					typid = graphid;
					break;
				default:
					elog(ERROR, "unsupported direct GQL shortest projection");
			}
			TupleDescInitEntry(desc, attno, expr->alias != NULL ? expr->alias : "column",
							   typid, -1, 0);
			attno++;
		}
#if PG_VERSION_NUM >= 190000
		TupleDescFinalize(desc);
#endif
		search->project_desc = desc;
		search->project_values = palloc0_array(Datum, Max(ncols, 1));
		search->project_nulls = palloc0_array(bool, Max(ncols, 1));
	}

	for (int row = 0; row < npaths; row++)
	{
		ArrayType  *node_arr = NULL;
		ArrayType  *edge_arr = NULL;
		HeapTuple	tuple;
		int			col = 0;
		ListCell   *cell;

		foreach(cell, plan->result_inputs)
		{
			const GqlExpr *expr = lfirst(cell);
			const GqlExpr *input = gql_projection_input(expr);

			search->project_nulls[col] = false;
			if (input == NULL)
			{
				search->project_nulls[col] = true;
				search->project_values[col] = (Datum) 0;
			}
			else
			{
				switch (input->kind)
				{
					case GQL_EXPR_PATH_LENGTH:
						search->project_values[col] = Int32GetDatum(search->depth);
						break;
					case GQL_EXPR_NODE_IDS:
						if (node_arr == NULL)
							node_arr = id_array(search->nodes + row * (search->depth + 1),
												search->depth + 1, graphid);
						search->project_values[col] = PointerGetDatum(node_arr);
						break;
					case GQL_EXPR_EDGE_IDS:
						if (edge_arr == NULL)
							edge_arr = search->edges != NULL && search->depth != 0 ?
								id_array(search->edges + row * search->depth,
										 search->depth, graphid) :
								construct_empty_array(graphid);
						search->project_values[col] = PointerGetDatum(edge_arr);
						break;
					case GQL_EXPR_GRAPH_ID:
						search->project_values[col] = input->binding == 0 ? start_id : end_id;
						break;
					default:
						elog(ERROR, "unsupported direct GQL shortest projection");
				}
			}
			col++;
		}

		tuple = heap_form_tuple(search->project_desc, search->project_values, search->project_nulls);
		for (int j = 0; j < repeats; j++)
			search->emit(tuple, search->project_desc, search->emit_data);
		heap_freetuple(tuple);
		if (node_arr != NULL)
			pfree(node_arr);
		if (edge_arr != NULL)
			pfree(edge_arr);
	}
	search->rows = 0;
}

static void
emit_batch(GqlBfs *search)
{
	GqlQueryPlan *plan = search->plan;
	Oid			graphid = plan->shortest->graphid;
	int			repeats = search->output == GQL_BFS_SCALAR_ROWS ? search->rows : 1;
	ArrayType  *nodes = NULL;
	ArrayType  *edges = NULL;

	if (plan->shortest->direct_project)
	{
		emit_batch_direct(search);
		return;
	}

	set_result_arg(plan, GQL_SHORTEST_COUNT, Int32GetDatum(repeats > 1 ? 1 : search->rows));
	if (search->nodes != NULL)
	{
		nodes = id_array(search->nodes, search->rows * (search->depth + 1), graphid);
		set_result_arg(plan, GQL_SHORTEST_NODE_IDS, PointerGetDatum(nodes));
	}
	if (search->edges != NULL && search->depth != 0)
	{
		edges = id_array(search->edges, search->rows * search->depth, graphid);
		set_result_arg(plan, GQL_SHORTEST_EDGE_IDS, PointerGetDatum(edges));
	}
	if (SPI_execute_plan(search->project, plan->values, plan->nulls, true, 0) != SPI_OK_SELECT)
		elog(ERROR, "could not project GQL shortest paths");
	for (uint64 i = 0; i < SPI_processed; i++)
		for (int j = 0; j < repeats; j++)
			search->emit(SPI_tuptable->vals[i], SPI_tuptable->tupdesc, search->emit_data);
	SPI_freetuptable(SPI_tuptable);
	if (nodes != NULL)
	{
		pfree(nodes);
		plan->nulls[plan->shortest->result_base + GQL_SHORTEST_NODE_IDS] = 'n';
	}
	if (edges != NULL)
	{
		pfree(edges);
		plan->nulls[plan->shortest->result_base + GQL_SHORTEST_EDGE_IDS] = 'n';
	}
	search->rows = 0;
}

static void
queue_path(GqlBfs *search)
{
	int			nodes = search->depth + 1;
	int			edges = search->depth;

	charge_paths(search, 1);
	if (search->nodes != NULL)
		memcpy(search->nodes + search->rows * nodes, search->path_nodes, nodes * sizeof(Datum));
	if (search->edges != NULL && edges != 0)
		memcpy(search->edges + search->rows * edges, search->path_edges, edges * sizeof(Datum));
	if (++search->rows == search->batch_rows)
		emit_batch(search);
}

static void
visit_paths(GqlBfs *search, const GqlBfsVertex *prefix, const GqlBfsVertex *suffix)
{
	int			cut = prefix->depth;
	int			step = 0;
	GqlBfsParent *suffix_parents = suffix != NULL ? suffix->parents : NULL;

	/* A one-sided walk ends at the cut. Only a joined search continues
	 * through the reverse frontier, possibly beginning at the cut. */
	if (search->depth - cut != (suffix != NULL ? suffix->depth : 0))
		elog(ERROR, "inconsistent GQL shortest path depth at frontier join");
	if (search->nodes != NULL)
		search->path_nodes[cut] = Int64GetDatum(prefix->key.id);
	if (search->depth == 0)
	{
		queue_path(search);
		return;
	}

	/* Walk predecessor choices without putting a frame per hop on the C stack. */
	if (search->choices == NULL)
		search->choices = palloc_array(GqlBfsParent *, search->buffer_depth);
	search->choices[0] = cut > 0 ? prefix->parents : suffix_parents;
	for (;;)
	{
		const GqlBfsParent *parent;

		CHECK_FOR_INTERRUPTS();
		if (step == search->depth)
		{
			queue_path(search);
			if (search->selected == search->path_limit)
				return;
		}
		else if ((parent = search->choices[step]) != NULL)
		{
			bool		before_cut = step < cut;
			int			edge_index = before_cut ? cut - step - 1 : step;
			int			node_index = before_cut ? edge_index : edge_index + 1;

			search->choices[step] = parent->next;
			if (search->nodes != NULL)
				search->path_nodes[node_index] = Int64GetDatum(parent->vertex->key.id);
			if (search->edges != NULL)
				search->path_edges[edge_index] = Int64GetDatum(parent->edge_id);
			if (++step < search->depth)
				search->choices[step] = step == cut ? suffix_parents : parent->vertex->parents;
			continue;
		}
		if (step == 0)
			break;
		step--;
	}
}

static void
begin_paths(GqlQuery *query, GqlBfs *search, int depth, int buffer_depth)
{
	GqlQueryPlan *plan = search->plan;

	search->depth = depth;
	set_result_arg(plan, GQL_SHORTEST_DEPTH, Int32GetDatum(depth));
	if (!plan->shortest->direct_project && search->project == NULL)
	{
		search->project = SPI_prepare(plan->sql, plan->result_sql != NULL ? plan->result_args : plan->nargs,
									  plan->types);
		if (search->project == NULL)
			elog(ERROR, "could not plan GQL shortest path projection");
	}
	if (search->batch_rows != 0 && buffer_depth <= search->buffer_depth)
		return;
	if (search->batch_rows != 0)
	{
		/* Only unbounded layers can outgrow the buffers of a previous layer. */
		Assert(search->rows == 0);
		buffer_depth = Max(buffer_depth, Min(2 * search->buffer_depth, search->max_states));
		if (search->nodes != NULL)
		{
			pfree(search->nodes);
			pfree(search->path_nodes);
		}
		if (search->edges != NULL)
		{
			pfree(search->edges);
			pfree(search->path_edges);
		}
		if (search->choices != NULL)
		{
			pfree(search->choices);
			search->choices = NULL;
		}
	}
	search->buffer_depth = buffer_depth;
	search->batch_rows = GQL_BFS_BATCH;
	/* A batch holds at most the old bounded capacity, or one longer path. */
	if (query->need_node_ids || query->need_edge_ids)
		search->batch_rows = Min(GQL_BFS_BATCH,
								  Max(1, GQL_BFS_BATCH * (GQL_QUERY_MAX_HOPS + 1) / (buffer_depth + 1)));
	if (query->need_node_ids)
	{
		search->nodes = palloc_array(Datum, (Size) search->batch_rows * (Size) (buffer_depth + 1));
		search->path_nodes = palloc_array(Datum, buffer_depth + 1);
	}
	if (query->need_edge_ids && buffer_depth != 0)
	{
		search->edges = palloc_array(Datum, (Size) search->batch_rows * (Size) buffer_depth);
		search->path_edges = palloc_array(Datum, buffer_depth);
	}
}

static void
project_paths(GqlBfs *search, const GqlBfsVertex *prefix, const GqlBfsVertex *suffix)
{
	int64		count;

	if (search->output == GQL_BFS_WITNESSES)
	{
		visit_paths(search, prefix, suffix);
		return;
	}

	/* Without path IDs, endpoints and depth determine every row in the layer. */
	count = search->path_limit == 1 ? 1 :
		(int64) prefix->path_count * (suffix == NULL ? 1 : suffix->path_count);
	if (search->output == GQL_BFS_DISTINCT_SCALARS)
	{
		charge_paths(search, count);
		search->rows = 1;
		return;
	}
	if (search->path_limit > 0)
		count = Min(count, search->path_limit - search->selected);
	while (count > 0)
	{
		int			batch = Min(count, search->batch_rows - search->rows);

		charge_paths(search, batch);
		search->rows += batch;
		count -= batch;
		if (search->rows == search->batch_rows)
			emit_batch(search);
	}
}

static void
project_layer(GqlQuery *query, GqlBfs *search, const GqlBfsVertex *target, int buffer_depth)
{
	begin_paths(query, search, target->depth, buffer_depth);
	project_paths(search, target, NULL);
	if (search->rows != 0)
		emit_batch(search);
}

static void
search_walk_layers(GqlQuery *query, GqlBfs *search, SPIPlanPtr expand, SPIPlanPtr reach,
				   int64 start, int64 end)
{
	const GqlPattern *pattern = &query->patterns[0];
	GqlShortestPlan *shortest = search->plan->shortest;
	int			max_hops = search->max_hops;
	bool		by_group = pattern->selector == GQL_SELECT_COUNTED_GROUPS;
	int64		remaining = by_group ? search->groups_left : search->path_limit - search->selected;
	List	   *layers = NIL;
	ListCell   *cell;
	GqlBfsVertex *target = NULL;
	GqlBfsSide	side;

	if (reach != NULL || (search->direct != NULL && shortest->reach_sql != NULL))
	{
		GqlBfsSide	reverse;
		GqlBfsKey	key = {.id = start};

		/* Cycles that cannot reach the destination must not sustain a forward layer. */
		start_side(search, &reverse, end);
		while (reverse.count != 0)
			expand_layer(query, search, &reverse,
						 search->direct != NULL ? (SPIPlanPtr) (uintptr_t) 1 : reach,
						 end, end, false, true);
		search->viable = reverse.visited;
		if (hash_search(search->viable, &key, HASH_FIND, NULL) == NULL)
			return;
	}
	search->depth_key_limit = max_hops == GQL_UNBOUNDED ? search->max_states : Min(max_hops, search->max_states);
	start_side(search, &side, start);
	if (start == end && search->min_hops == 0)
		target = side.frontier;
	for (;;)
	{
		if (target != NULL)
		{
			layers = lappend(layers, target);
			remaining -= by_group ? 1 : target->path_count;
		}
		if (remaining <= 0 || side.count == 0 || side.depth == max_hops)
			break;
		target = expand_layer(query, search, &side, expand, start, end, true, false);
	}
	foreach(cell, layers)
	{
		target = lfirst(cell);
		project_layer(query, search, target,
					  (reach == NULL && shortest->reach_sql == NULL) ? max_hops : target->depth);
	}
	if (by_group)
		search->groups_left = remaining;
}

static GqlBfsVertex *
match_cut(const GqlBfsSide *other, const GqlBfsVertex *vertex)
{
	GqlBfsVertex *match = hash_search(other->visited, &vertex->key, HASH_FIND, NULL);

	return match != NULL && match->depth == other->depth ? match : NULL;
}

static bool
search_bidirectional(GqlQuery *query, GqlBfs *search, SPIPlanPtr expand,
					 int64 start, int64 end, bool all)
{
	GqlQueryPlan *plan = search->plan;
	GqlShortestPlan *shortest = plan->shortest;
	SPIPlanPtr	plans[2] = {expand, shortest->reverse_sql == shortest->expand_sql ? expand : NULL};
	GqlBfsSide	sides[2];
	int64		roots[] = {start, end};
	double		work_per_vertex[] = {shortest->start_work, shortest->end_work};
	int			max_hops = query->patterns[0].edges[0].max_hops;

	start_side(search, &sides[0], start);
	start_side(search, &sides[1], end);
	while (sides[0].count != 0 && sides[1].count != 0 &&
		   (max_hops == GQL_UNBOUNDED || sides[0].depth + sides[1].depth < max_hops))
	{
		int			dir = work_per_vertex[0] * sides[0].count <=
			work_per_vertex[1] * sides[1].count ? 0 : 1;
		GqlBfsSide *side = &sides[dir];
		GqlBfsSide *other = &sides[1 - dir];
		int			expanded = side->count;
		int			before = search->states;
		bool		meets = false;

		if (search->direct == NULL && plans[dir] == NULL)
		{
			plans[dir] = SPI_prepare(shortest->reverse_sql, shortest->expand_nargs, plan->types);
			if (plans[dir] == NULL)
				elog(ERROR, "could not plan GQL reverse shortest search frontier");
		}
		expand_layer(query, search, side,
					 search->direct != NULL ? (SPIPlanPtr) (uintptr_t) dir : plans[dir],
					 roots[dir], roots[1 - dir], all, false);
		work_per_vertex[dir] = Max(1, (double) (search->states - before) / expanded);

		/* The first intersecting depths form a single cut of every shortest path. */
		if (search->path_limit > 1)
		{
			int64		ties = 0;

			/* Validate the quota before emitting any rows if longer paths might be needed. */
			for (GqlBfsVertex *vertex = side->frontier; vertex != NULL; vertex = vertex->next)
			{
				GqlBfsVertex *match = match_cut(other, vertex);

				CHECK_FOR_INTERRUPTS();
				if (match != NULL)
					ties += (int64) vertex->path_count * match->path_count;
				if (ties >= search->path_limit)
					break;
			}
			if (ties == 0)
				continue;
			if (ties < search->path_limit && side->depth + other->depth != max_hops)
				return false;
		}
		for (GqlBfsVertex *vertex = side->frontier; vertex != NULL; vertex = vertex->next)
		{
			GqlBfsVertex *match = match_cut(other, vertex);
			GqlBfsVertex *prefix;
			GqlBfsVertex *suffix;

			CHECK_FOR_INTERRUPTS();
			if (match == NULL)
				continue;
			if (!meets)
			{
				begin_paths(query, search, side->depth + other->depth,
							side->depth + other->depth);
				meets = true;
			}
			prefix = dir == 0 ? vertex : match;
			suffix = dir == 0 ? match : vertex;
			project_paths(search, prefix, suffix);
			if (search->selected == search->path_limit)
				break;
		}
		if (meets)
		{
			if (search->rows != 0)
				emit_batch(search);
			return true;
		}
	}
	return true;
}

static bool
search_pair(GqlQuery *query, GqlBfs *search, SPIPlanPtr expand, SPIPlanPtr reach,
			GqlShortestBfsSelection selection, int64 start, int64 end)
{
	const GqlPattern *pattern = &query->patterns[0];
	GqlQueryPlan *plan = search->plan;
	GqlShortestPlan *shortest = plan->shortest;
	GqlBfsVertex seed = {.key = {.id = start}, .path_count = 1};
	GqlBfsVertex *target = NULL;
	bool		all = selection != GQL_BFS_ONE;
	bool		complete;

	if (pattern->path_mode == GQL_PATH_WALK && search->min_hops > 1 &&
		!gql_path_requires_distinct_edges(query, pattern))
		/* Once the minimum is met, later arrivals cannot improve a shortest unbounded WALK. */
		search->depth_key_limit = query->requires_shortest_bfs ? search->min_hops : search->max_hops;
	if (shortest->reverse_sql != NULL)
	{
		complete = search_bidirectional(query, search, expand, start, end, all);
		if (complete || !shortest->layered_walk)
			return complete;
	}
	if (shortest->layered_walk)
	{
		/* The reverse prepass must use a vertex-only key, even below a raised minimum. */
		search->depth_key_limit = 0;
		search_walk_layers(query, search, expand, reach, start, end);
		return true;
	}
	if (start != end || (search->min_hops > 0 && pattern->path_mode != GQL_PATH_ACYCLIC))
		target = search_layers(query, search, expand, start, end, all);
	else
	{
		/* Executor startup still checks edge privileges when skipping expansion. */
		if (search->direct == NULL)
			check_frontier_acl(expand, plan);
		charge_states(search, 1);
		if (search->min_hops == 0)
			target = &seed;
	}
	/* A match below the lower bound or too few ties can still need longer paths. */
	complete = target == NULL ||
		(target->depth >= search->min_hops &&
		 (selection != GQL_BFS_COUNTED || target->path_count >= search->path_limit ||
		  target->depth == search->max_hops));
	if (target != NULL && complete)
		project_layer(query, search, target, target->depth);
	return complete;
}

static bool
qualifies_length(SPIPlanPtr qualify, GqlQueryPlan *plan)
{
	bool		isnull;
	Datum		result;

	if (qualify == NULL)
		return true;
	if (SPI_execute_plan(qualify, plan->values, plan->nulls, true, 1) != SPI_OK_SELECT || SPI_processed != 1)
		elog(ERROR, "could not qualify GQL shortest search length range");
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	SPI_freetuptable(SPI_tuptable);
	return !isnull && DatumGetBool(result);
}

static void
copy_history(HeapTuple tuple, TupleDesc desc, int column, Datum *dest, int expected, Oid graphid)
{
	bool		isnull;
	Datum		value = SPI_getbinval(tuple, desc, column, &isnull);
	ArrayType  *array;
	Datum	   *ids;
	int			count;

	if (isnull)
		elog(ERROR, "missing GQL shortest path history");
	array = DatumGetArrayTypeP(value);
	deconstruct_array(array, graphid, sizeof(int64), true, TYPALIGN_DOUBLE, &ids, NULL, &count);
	if (count != expected)
		elog(ERROR, "unexpected GQL shortest path history length");
	memcpy(dest, ids, count * sizeof(Datum));
	pfree(ids);
	if ((Pointer) array != DatumGetPointer(value))
		pfree(array);
}

static void
search_history_layer(GqlQuery *query, GqlBfs *search, SPIPlanPtr history, GqlShortestBfsSelection selection)
{
	GqlQueryPlan *plan = search->plan;
	Oid			graphid = plan->shortest->graphid;
	Portal		portal = SPI_cursor_open(NULL, history, plan->values, plan->nulls, true);
	int			depth = search->min_hops;
	bool		matched = false;

	if (portal == NULL)
		elog(ERROR, "could not open GQL shortest path history search");
	while (search->selected != search->path_limit)
	{
		SPITupleTable *paths;
		uint64		fetched;

		SPI_cursor_fetch(portal, true,
						 Min(GQL_BFS_BATCH, search->max_states - search->states + 1));
		paths = SPI_tuptable;
		fetched = SPI_processed;
		for (uint64 i = 0; i < fetched && search->selected != search->path_limit; i++)
		{
			HeapTuple	tuple = paths->vals[i];
			TupleDesc	desc = paths->tupdesc;
			bool		isnull;
			Datum		qualifies = SPI_getbinval(tuple, desc, 3, &isnull);

			charge_states(search, 1);
			if (isnull || !DatumGetBool(qualifies))
				continue;
			if (!matched)
			{
				begin_paths(query, search, depth, depth);
				matched = true;
			}
			if (search->path_nodes != NULL)
				copy_history(tuple, desc, 1, search->path_nodes, depth + 1, graphid);
			if (search->path_edges != NULL)
				copy_history(tuple, desc, 2, search->path_edges, depth, graphid);
			queue_path(search);
		}
		SPI_freetuptable(paths);
		if (fetched == 0)
			break;
	}
	SPI_cursor_close(portal);
	if (search->rows != 0)
		emit_batch(search);
	if (matched && selection == GQL_BFS_GROUPS)
		search->groups_left--;
}

static void
search_length_ranges(GqlQuery *query, GqlBfs *search, SPIPlanPtr expand, SPIPlanPtr reach, SPIPlanPtr qualify,
					 SPIPlanPtr history,
					 GqlShortestBfsSelection selection, int64 start, int64 end)
{
	GqlQueryPlan *plan = search->plan;
	GqlShortestPlan *shortest = plan->shortest;
	int			argument = shortest->length_arg - 1;
	MemoryContext range_context = AllocSetContextCreate(CurrentMemoryContext,
													  "GQL shortest length range", ALLOCSET_DEFAULT_SIZES);
	MemoryContext previous = MemoryContextSwitchTo(range_context);
	ListCell   *cell;

	foreach(cell, shortest->length_starts)
	{
		ListCell   *next = lnext(shortest->length_starts, cell);
		GqlBfs		range = *search;

		range.min_hops = Max(search->min_hops, lfirst_int(cell));
		range.max_hops = next == NULL ? GQL_UNBOUNDED : lfirst_int(next) - 1;
		if (range.max_hops != GQL_UNBOUNDED && range.max_hops < range.min_hops)
			continue;

		/* Each range has one invariant hop predicate and one endpoint test. */
		charge_states(&range, 1);
		plan->values[argument] = Int32GetDatum(range.min_hops);
		plan->nulls[argument] = ' ';
		if (list_member_int(shortest->history_depths, range.min_hops))
		{
			Assert(range.min_hops == range.max_hops && history != NULL);
			if (range.min_hops != 0 || start == end)
				search_history_layer(query, &range, history, selection);
		}
		else if (qualifies_length(qualify, plan))
		{
			if (range.max_hops == 0)
			{
				if (start == end)
				{
					GqlBfsVertex seed = {.key = {.id = start}, .path_count = 1};

					charge_states(&range, 1);
					project_layer(query, &range, &seed, 0);
					if (selection == GQL_BFS_GROUPS)
						range.groups_left--;
				}
			}
			else if (!search_pair(query, &range, expand, reach, selection, start, end))
				elog(ERROR, "GQL shortest search did not complete an unbounded WALK length range");
		}
		search->states = range.states;
		search->selected = range.selected;
		search->groups_left = range.groups_left;
		search->project = range.project;
		MemoryContextReset(range_context);
		if (selection == GQL_BFS_GROUPS ? search->groups_left == 0 :
			selection == GQL_BFS_COUNTED ? search->selected == search->path_limit : search->selected != 0)
			break;
	}
	plan->nulls[argument] = 'n';
	MemoryContextSwitchTo(previous);
	MemoryContextDelete(range_context);
}

bool
gql_execute_shortest(GqlQuery *query, GqlQueryPlan *plan, int max_states, int *states,
					 void (*emit) (HeapTuple, TupleDesc, void *), void *emit_data)
{
	/*
	 * Execute a shortest-path or counted-shortest-groups search using
	 * bidirectional or unidirectional BFS over the prepared expansion plans,
	 * enforcing state budgets and streaming matched paths to the caller.
	 */
	const GqlPattern *pattern = &query->patterns[0];
	GqlShortestPlan *shortest = plan->shortest;
	GqlShortestBfsSelection selection = gql_shortest_bfs_selection(query, pattern);
	int64		path_limit = gql_selector_path_limit(pattern->selector, pattern->selector_count);
	bool		empty = plan->empty_initial_input || path_limit == 0 ||
		(pattern->selector == GQL_SELECT_COUNTED_GROUPS && pattern->selector_count == 0);
	GqlBfsOutput output = GQL_BFS_WITNESSES;
	MemoryContext context;
	MemoryContext previous;
	SPIPlanPtr	expand;
	SPIPlanPtr	reach = NULL;
	SPIPlanPtr	qualify = NULL;
	SPIPlanPtr	history = NULL;
	SPIPlanPtr	project = NULL;
	Portal		endpoints;
	bool		complete = true;
	bool		found = false;

	Assert(selection != GQL_BFS_NONE || empty);
	if (!query->need_node_ids && !query->need_edge_ids)
		output = selection != GQL_BFS_ONE && query->distinct &&
			query->grouping == GQL_GROUP_NONE && !gql_has_page(&query->input_page) ?
			GQL_BFS_DISTINCT_SCALARS : GQL_BFS_SCALAR_ROWS;
	*states = 0;
	if (!plan->empty_initial_input && !query->requires_shortest_bfs &&
		selection == GQL_BFS_COUNTED && path_limit >= max_states)
		/* Even a seed and the quota could not fit; enumerate without a probe. */
		return false;

	if (shortest->direct_scan)
	{
		GqlBfsDirect direct = {0};
		int64		start;
		int64		end;

		if (empty || !open_direct_endpoints_and_scan(plan, &direct, &start, &end))
			return true;
		context = AllocSetContextCreate(CurrentMemoryContext, "GQL shortest search pair", ALLOCSET_DEFAULT_SIZES);
		previous = MemoryContextSwitchTo(context);
		{
			GqlBfs		search = {
				.query = query,
				.plan = plan,
				.direct = &direct,
				.project = project,
				.output = output,
				.max_states = max_states,
				.states = *states,
				.min_hops = pattern->edges[0].min_hops,
				.max_hops = pattern->edges[0].max_hops,
				.path_limit = path_limit,
				.groups_left = pattern->selector_count,
				.emit = emit,
				.emit_data = emit_data
			};

			complete = search_pair(query, &search, NULL, NULL, selection, start, end);
			*states = search.states;
		}
		MemoryContextSwitchTo(previous);
		close_direct_scan(&direct);
		MemoryContextDelete(context);
		return complete;
	}

	expand = SPI_prepare(shortest->expand_sql, shortest->expand_nargs, plan->types);
	if (expand == NULL)
		elog(ERROR, "could not plan GQL shortest search frontier");
	if (shortest->reach_sql != NULL)
	{
		reach = SPI_prepare(shortest->reach_sql, shortest->expand_nargs, plan->types);
		if (reach == NULL)
			elog(ERROR, "could not plan GQL reverse reachability search");
	}
	if (shortest->length_sql != NULL)
	{
		qualify = SPI_prepare(shortest->length_sql, shortest->length_arg, plan->types);
		if (qualify == NULL)
			elog(ERROR, "could not plan GQL shortest search length qualification");
	}
	if (shortest->history_sql != NULL)
	{
		history = SPI_prepare(shortest->history_sql, shortest->history_nargs, plan->types);
		if (history == NULL)
			elog(ERROR, "could not plan GQL shortest search history qualification");
	}
	if (shortest->length_starts != NIL)
		check_frontier_acl(expand, plan);
	endpoints = SPI_cursor_open_with_args(NULL, shortest->endpoints_sql, shortest->endpoint_nargs,
										 plan->types, plan->values, plan->nulls, true, 0);
	if (endpoints == NULL)
		elog(ERROR, "could not open GQL shortest search endpoints");
	context = AllocSetContextCreate(CurrentMemoryContext, "GQL shortest search pair", ALLOCSET_DEFAULT_SIZES);
	previous = MemoryContextSwitchTo(context);
	while (!empty && complete)
	{
		SPITupleTable *pairs;
		uint64		count;

		SPI_cursor_fetch(endpoints, true, Min(GQL_BFS_BATCH, max_states - *states + 1));
		pairs = SPI_tuptable;
		count = SPI_processed;
		for (uint64 i = 0; i < count && complete; i++)
		{
			GqlBfs		search = {.query = query, .plan = plan, .project = project, .output = output,
				.max_states = max_states, .states = *states, .min_hops = pattern->edges[0].min_hops,
				.max_hops = pattern->edges[0].max_hops, .path_limit = path_limit,
				.groups_left = pattern->selector_count, .emit = emit, .emit_data = emit_data};
			int64		start;
			int64		end;

			found = true;
			read_endpoints(query, plan, pairs->vals[i], pairs->tupdesc);
			start = DatumGetInt64(plan->values[shortest->result_base + GQL_SHORTEST_START_ID]);
			end = DatumGetInt64(plan->values[shortest->result_base + GQL_SHORTEST_END_ID]);
			if (shortest->length_starts != NIL)
				search_length_ranges(query, &search, expand, reach, qualify, history, selection, start, end);
			else
				complete = search_pair(query, &search, expand, reach, selection, start, end);
			*states = search.states;
			project = search.project;
			MemoryContextReset(context);
		}
		SPI_freetuptable(pairs);
		if (count == 0 || !query->requires_shortest_bfs)
			break;
	}
	if (!found && shortest->length_starts == NIL)
		check_frontier_acl(expand, plan);
	SPI_cursor_close(endpoints);
	MemoryContextSwitchTo(previous);
	MemoryContextDelete(context);
	return complete;
}
