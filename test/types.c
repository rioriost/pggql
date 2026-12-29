/* SPDX-License-Identifier: MIT */

/* Inspect the actual descriptors, including distinctions that disappear
 * from a query's JSON image. Only the regression SQL registers this entry. */
#include "postgres.h"

#include "catalog/pg_type_d.h"
#include "catalog/pg_collation_d.h"
#include "utils/lsyscache.h"
#include "common/unicode_category.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "nodes/bitmapset.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/hsearch.h"
#include "utils/memutils.h"
#include "utils/tuplestore.h"

#include "../src/record.h"
#include "../src/query/query.h"
#include "../src/query/item_sites.h"
#include "../src/query/type_labels.h"
#include "../src/query/property_shape.h"
#include "../src/storage_domain.h"
#include "../src/query/execute_domain.h"
#include "../src/query/shortest_cut.h"
#include "../src/query/parse_domain.h"
#include "../src/query/record_width.h"
#include "../src/query/page_order.h"
#include "../src/query/plan_domain.h"
#include "../src/query/native_reference_pair.h"
#include "../src/query/assignment_domain.h"
#include "../src/query/truth_domain.h"
#include "../src/query/utf8_domain.h"
#include "../src/query/request_context.h"
#include "../src/query/site_domain.h"
#include "../src/query/count_domain.h"
#include "../src/query/reserved_words.h"
#include "../src/query/binding_column_order.h"
#include "../src/query/input_column_layout.h"
#include "../src/query/binding_layout_fill.h"

static bool
fixture_column_same_name(const char *left, const char *right)
{
	return left != NULL && right != NULL && strcmp(left, right) == 0;
}

#define same_name fixture_column_same_name
#include "../src/query/select_input_column.h"
#undef same_name
#if PG_VERSION_NUM >= 190000
#include "../src/query/unicode_xid_17.h"
#else
#include "../src/query/unicode_xid.h"
#endif

PG_FUNCTION_INFO_V1(pg_gql_test_type_resolution);
PG_FUNCTION_INFO_V1(pg_gql_test_catalog_types);

PG_FUNCTION_INFO_V1(pg_gql_test_reserved_word);

/* Enumerate the exact search table for parser round trips. Its contents
 * are independently checked against the ISO annex by conformance/index.py. */
Datum
pg_gql_test_reserved_word(PG_FUNCTION_ARGS)
{
	int32		i = PG_GETARG_INT32(0);

	if (i < 1 || i > (int32) lengthof(reserved_words))
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text(reserved_words[i - 1]));
}

#define VERIFY(cond) \
	do { if (!(cond)) elog(ERROR, "GQL type resolution failed at line %d: %s", __LINE__, #cond); } while (0)

/* Substitute one expression without treating the fixture as a format string. */
static char *
fixture_value(const char *pattern, const char *value)
{
	const char *slot = strstr(pattern, "%s");

	VERIFY(slot != NULL && strstr(slot + 2, "%s") == NULL);
	return psprintf("%.*s%s%s", (int) (slot - pattern), pattern, value, slot + 2);
}

/* WP checks arbitrary inventories. Exercise the real catalog names,
 * carrier IDs, encoding and visible table privileges on both servers. */
static void
check_lookup_domains(void)
{
	static const struct
	{
		Oid			oid;
		const char *sql;
		const char *names[7];
	} types[] = {
		{BOOLOID, "bool", {"Boolean", "bool"}},
		{INT4OID, "int4", {"INTEGER", "int", "InT32", "integer32", "Int16", "Integer16", "smallint"}},
		{INT8OID, "int8", {"bigint", "Int64", "INTEGER64"}},
		{NUMERICOID, "numeric", {"DECIMAL", "dec"}},
		{FLOAT8OID, "float8", {"Float", "real", "Double", "Float64", "float32"}},
		{TEXTOID, "text", {"String", "varchar", "Char"}},
		{BYTEAOID, "bytea", {"bytes", "ByteA"}},
		{DATEOID, "date", {"Date"}},
		{TIMEOID, "time", {"Time"}},
		{TIMETZOID, "timetz", {"TimeTZ"}},
		{TIMESTAMPOID, "timestamp", {"timeStamp"}},
		{TIMESTAMPTZOID, "timestamptz", {"TimestampTZ"}},
		{INTERVALOID, "interval", {"duration"}}
	};
	static const bool visible[] = {true, false, true, true, false, false};
	const char *warning = gql_status_description(GQL_STATUS_NULL_ELIMINATED);
	char		name[128];
	int			names = 0;

	for (int i = 0; i < lengthof(types); i++)
	{
		const char *sql = gql_property_sql_type(types[i].oid);

		VERIFY(sql && strcmp(sql, types[i].sql) == 0);
		for (int j = 0; j < lengthof(types[i].names) && types[i].names[j]; j++)
		{
			VERIFY(gql_property_type(types[i].names[j]) == types[i].oid);
			names++;
		}
	}
	VERIFY(names == 30 && gql_property_type("INT32_") == InvalidOid);
	VERIFY(gql_property_type("") == InvalidOid && gql_property_sql_type(InvalidOid) == NULL);
	VERIFY(gql_status_description(MAKE_SQLSTATE('Z','Z','Z','Z','Z')) == NULL);
	VERIFY(warning && strcmp(warning, "warn: null value eliminated in set function") == 0);
	for (int i = 0; i < lengthof(visible); i++)
		VERIFY(graph_table_requires_select(i) == visible[i]);
	VERIFY(!graph_table_requires_select(-1) && !graph_table_requires_select(6));
	memset(name, ' ', sizeof(name));
	VERIFY(!valid_label_name(name, 0, false) && !valid_label_name(name, 0, true));
	VERIFY(valid_label_name(name, 127, true) && !valid_label_name(name, 128, false));
	name[126] = 1;
	VERIFY(valid_label_name(name, 127, false) && !valid_label_name(name, 127, true));
}

/* The WP adapter abstracts get_typcollation and uses the PostgreSQL
 * five-character status representation. Check both against this server. */
static void
check_executor_domains(void)
{
	GqlExpr		expr = {.type = TEXTOID};
	int			states = 0;

	VERIFY(ERRCODE_NO_DATA == 128 && GQL_STATUS_OMITTED_RESULT == 16777216);
	VERIFY(ERROR == 21 && ERRCODE_PROGRAM_LIMIT_EXCEEDED == 261);
	VERIFY(C_COLLATION_OID == 950);
	VERIFY(projection_collation(&expr) == C_COLLATION_OID);
	expr.type = VARCHAROID;
	VERIFY(projection_collation(&expr) == get_typcollation(VARCHAROID));
	expr.type = INT8OID;
	VERIFY(projection_collation(&expr) == InvalidOid);
	expr.kind = GQL_EXPR_LABELS;
	VERIFY(projection_collation(&expr) == C_COLLATION_OID);
	check_path_state_bound(&states, 1);
	VERIFY(states == 1);
	states = GQL_QUERY_MAX_WORK - 1;
	check_path_state_bound(&states, GQL_QUERY_MAX_WORK);
	VERIFY(states == GQL_QUERY_MAX_WORK);
}

PG_FUNCTION_INFO_V1(pg_gql_test_shortest_cut);

Datum
pg_gql_test_shortest_cut(PG_FUNCTION_ARGS pg_attribute_unused())
{
	HASHCTL		ctl = {.keysize = sizeof(GqlBfsKey), .entrysize = sizeof(GqlBfsVertex),
					.hcxt = CurrentMemoryContext};
	GqlBfsSide	other = {.visited = hash_create("GQL test shortest cut", 4, &ctl,
											HASH_ELEM | HASH_BLOBS | HASH_CONTEXT),
					 .depth = 1};
	GqlBfsKey	previous_key = {.id = 1};
	GqlBfsVertex probe = {.key = {.id = 2}};
	GqlBfsVertex *previous = hash_search(other.visited, &previous_key, HASH_ENTER, NULL);
	GqlBfsVertex *frontier = hash_search(other.visited, &probe.key, HASH_ENTER, NULL);

	VERIFY(HASH_FIND == 0 && offsetof(GqlBfsVertex, key) == 0 &&
		   offsetof(GqlBfsKey, partition) == sizeof(int64) && sizeof(GqlBfsKey) == 2 * sizeof(int64));
	previous->depth = 0;
	frontier->depth = 1;
	VERIFY(match_cut(&other, &probe) == frontier);
	probe.key = previous_key;
	VERIFY(match_cut(&other, &probe) == NULL);
	probe.key.id = 3;
	VERIFY(match_cut(&other, &probe) == NULL);
	probe.key.id = 2;
	probe.key.partition = 1;
	VERIFY(match_cut(&other, &probe) == NULL);
	hash_destroy(other.visited);
	PG_RETURN_BOOL(true);
}

/* Resolve actual catalog identities before exercising the fixed pair gate. */
PG_FUNCTION_INFO_V1(pg_gql_test_native_reference_pair);

Datum
pg_gql_test_native_reference_pair(PG_FUNCTION_ARGS)
{
	const GqlGraphRef left_graph = gql_validate_query_graph(
		text_to_cstring(PG_GETARG_TEXT_PP(0)), false, InvalidOid);
	const GqlGraphRef right_graph = gql_validate_query_graph(
		text_to_cstring(PG_GETARG_TEXT_PP(1)), false, InvalidOid);
	const GqlBinding left_node = {.graph = &left_graph, .node = true};
	const GqlBinding right_node = {.graph = &right_graph, .node = true};
	const GqlBinding left_edge = {.graph = &left_graph};
	const GqlBinding right_edge = {.graph = &right_graph};

	VERIFY(left_graph.reference_graph != right_graph.reference_graph);
	VERIFY(native_reference_pair(&left_node, &right_node));
	VERIFY(native_reference_pair(&left_edge, &right_edge));
	VERIFY(!native_reference_pair(&left_node, &right_edge));
	VERIFY(!native_reference_pair(&left_edge, &right_node));
	PG_RETURN_BOOL(true);
}

/* Exhaust small windows, including an already full page with a pending
 * offset, and test offset decrement at the largest legal value. */
static void
check_page_acceptance(void)
{
	for (int limit = -1; limit <= 4; limit++)
		for (int skip = 0; skip <= 4; skip++)
			for (int rows = 0; rows <= 4; rows++)
			{
				GqlResultPage page = {.window = {.offset = skip, .limit = limit},
					.max_rows = 5, .rows = rows};
				bool		full = limit != -1 && rows >= limit;
				bool		emit = !full && skip == 0;

				VERIFY(result_page_full(&page) == full);
				VERIFY(accept_result_row(&page) == emit);
				VERIFY(page.rows == rows + emit && page.window.limit == limit);
				VERIFY(page.window.offset == skip - (!full && skip != 0));
			}
	{
		GqlResultPage page = {.window = {.offset = INT64_MAX, .limit = -1}, .max_rows = 1};

		VERIFY(!accept_result_row(&page) && page.window.offset == INT64_MAX - 1);
	}
}

/* The oracle fits in signed 128 bits even with the excess sentinel in
 * both positions. Exercise products and sums on either side of bigint. */
static void
check_count_bounds(void)
{
	static const uint64 cases[] = {
		0, 1, 2, 3, 17, 4096, INT32_MAX, (uint64) INT32_MAX + 1,
		UINT32_MAX, (uint64) UINT32_MAX + 1, INT64_MAX / 3,
		INT64_MAX / 3 + 1, INT64_MAX / 2, INT64_MAX / 2 + 1,
		INT64_MAX - 1, INT64_MAX, GQL_COUNT_EXCESS
	};

	for (int i = 0; i < lengthof(cases); i++)
		for (int j = 0; j < lengthof(cases); j++)
		{
			uint64		x = cases[i];
			uint64		y = cases[j];
			int128		product = (int128) x * y;
			int128		sum = (int128) x + y;

			VERIFY(gql_count_product(x, y) ==
				   (product > INT64_MAX ? GQL_COUNT_EXCESS : (uint64) product));
			VERIFY(gql_count_prefix(x, y) ==
				   (sum > INT64_MAX ? GQL_COUNT_EXCESS : (uint64) sum));
		}
	VERIFY(gql_count_product(gql_count_product(GQL_COUNT_EXCESS, 8), 0) == 0);
}

/* §4.15.4. Field names and declared types survive canonical ordering.
 * Combining shapes must not zip unrelated fields by position. */
static void
check_record_columns(void)
{
	GqlValueType *boolean = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *integer = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, -1, false);
	GqlTypeField *z = gql_type_field("z", integer);
	GqlTypeField *a = gql_type_field("a", boolean);
	List	   *original = list_make2(z, a);
	GqlValueType *r = gql_record_type(original, false);
	GqlValueType *s = gql_record_type(list_make2(a, z), true);
	GqlValueType *t = gql_reference_type(GQL_TYPED_TABLE, NIL, r, NULL, NULL, false);
	GqlValueType *other = gql_record_type(list_make2(a, gql_type_field("x", integer)), false);
	GqlValueType *conflict = gql_record_type(list_make2(a, gql_type_field("z", boolean)), false);
	GqlValueType *wider = gql_record_type(list_make2(gql_type_field("a", gql_type_variant(boolean, true)),
													 gql_type_field("z", gql_value_type(GQL_TYPED_FLOAT, false))), false);
	GqlValueType *merged = gql_combine_types(list_make2(r, wider), GQL_COMBINE_STATIC);

	VERIFY(!r->nullable && !r->open && s->nullable && !s->open);
	VERIFY(!t->open && !t->nullable && t->element == r);
	VERIFY(linitial(original) == z && lsecond(original) == a);
	VERIFY(linitial(r->fields) == a && lsecond(r->fields) == z);
	VERIFY(!gql_type_precedence(r, gql_type_variant(s, false)));
	VERIFY(merged && !gql_type_precedence(merged, wider));
	VERIFY(!gql_type_precedence(gql_combine_types(list_make2(wider, r), GQL_COMBINE_STATIC), wider));
	VERIFY(!gql_combine_types(list_make2(r, other), GQL_COMBINE_STATIC));
	VERIFY(!gql_combine_types(list_make2(r, conflict), GQL_COMBINE_STATIC));
	VERIFY(!gql_combine_types(list_make2(r, gql_record_type(list_make1(a), false)), GQL_COMBINE_STATIC));

	{
		GqlValueType *short_list = gql_list_type(integer, 1, false, false);
		GqlValueType *long_list = gql_list_type(integer, 2, false, false);
		GqlValueType *same_list = gql_list_type(integer, 1, false, false);
		GqlValueType *short_record = gql_record_type(list_make2(gql_type_field("z", short_list), a), false);
		GqlValueType *long_record = gql_record_type(list_make2(a, gql_type_field("z", long_list)), false);
		GqlValueType *renamed = gql_record_type(list_make2(a, gql_type_field("y", long_list)), false);
		GqlValueType *same = gql_record_type(list_make2(a, gql_type_field("z", same_list)), false);

		VERIFY(gql_type_precedence(short_record, long_record) < 0);
		VERIFY(gql_type_precedence(long_record, short_record) > 0);
		/* The earlier name sorts first even with the wider child list. */
		VERIFY(gql_type_precedence(renamed, short_record) < 0);
		VERIFY(gql_type_precedence(short_record, renamed) > 0);
		VERIFY(gql_type_precedence(short_record, same) == 0);
		VERIFY(gql_union_type(list_make2(short_record, same))->family == GQL_TYPED_RECORD);
	}
}

/* Run the WP predicates with the actual server enums, lists and Oids.
 * Path counts and group counts use different budgets. */
static void
check_plan_choices(void)
{
	const int	hops[] = {GQL_UNBOUNDED, 0, 1, 64};
	GqlEdgePattern edge = {0};
	GqlPattern pattern = {.edges = &edge, .nedges = 1};
	GqlQuery   *q = palloc0_object(GqlQuery);
	GqlExpr		operand = {.kind = GQL_EXPR_PROPERTY};
	GqlExpr		agg = {.kind = GQL_EXPR_AGGREGATE, .operand = &operand};
	GqlPageClause clause = {0};
	GqlPageCount zero = {0};
	GqlScalarExpr scalar = {0};
	GqlScalarExpr tail = {0};
	GqlEndpointType endpoint = {0};

	q->npatterns = 1;
	q->patterns = &pattern;
	VERIFY(!gql_segmented_path(q) && !gql_streams_paths(q));
	q->quantified = true;
	VERIFY(!gql_segmented_path(q) && gql_streams_paths(q));
	q->scoped_paths = true;
	VERIFY(gql_segmented_path(q) && !gql_streams_paths(q));
	q->scoped_paths = false;
	pattern.local_modes = list_make1(&edge);
	VERIFY(gql_segmented_path(q));
	pattern.local_modes = NIL;
	q->working_graph.typed_properties = true;
	VERIFY(gql_segmented_path(q));
	q->working_graph.typed_properties = false;
	q->has_path_selection = true;
	VERIFY(gql_has_path_selection(q));
	for (int mode = GQL_PATH_UNSPECIFIED; mode <= GQL_PATH_ACYCLIC; mode++)
	{
		pattern.path_mode = mode;
		for (int match = GQL_MATCH_UNSPECIFIED; match <= GQL_MATCH_REPEATABLE_ELEMENTS; match++)
		{
			q->match_mode = match;
			VERIFY(gql_path_requires_distinct_edges(q, &pattern) ==
				   (mode == GQL_PATH_TRAIL || match == GQL_MATCH_DIFFERENT_EDGES));
			for (int i = 0; i < lengthof(hops); i++)
			{
				bool		walk = mode == GQL_PATH_WALK && match != GQL_MATCH_DIFFERENT_EDGES;

				edge.max_hops = hops[i];
				VERIFY(gql_bounded_unrestricted_walk(q, &pattern) == (walk && i >= 2));
				for (int flags = 0; flags < 6; flags++)
				{
					int			count = flags / 2;
					GqlShortestBfsSelection quota = count == 2 ? GQL_BFS_COUNTED :
						count == 1 ? GQL_BFS_ONE : GQL_BFS_NONE;
					GqlShortestBfsSelection groups = count == 1 ? GQL_BFS_ALL :
						count == 2 && walk && i != 1 ? GQL_BFS_GROUPS : GQL_BFS_NONE;
					const GqlShortestBfsSelection choices[] = {
						GQL_BFS_NONE, (flags & 1) ? quota : GQL_BFS_NONE,
						GQL_BFS_ALL, GQL_BFS_ONE, quota, groups
					};
					const int	limits[] = {-1, count, -1, 1, count, -1};

					q->requires_shortest_bfs = (flags & 1) != 0;
					pattern.selector_count = count;
					for (int j = 0; j < lengthof(choices); j++)
					{
						pattern.selector = j;
						VERIFY(gql_selector_path_limit(j, count) == limits[j]);
						VERIFY(gql_shortest_bfs_selection(q, &pattern) == choices[j]);
					}
				}
			}
		}
	}
	VERIFY(gql_is_vertical_aggregate(&agg) && gql_projection_input(&agg) == &operand);
	agg.horizontal = true;
	VERIFY(gql_projection_input(&agg) == &agg && !gql_is_deferred_horizontal(&agg));
	operand.type = INT4OID;
	VERIFY(gql_is_deferred_horizontal(&agg));
	operand.type = InvalidOid;
	agg.group_levels = 1;
	VERIFY(gql_is_deferred_horizontal(&agg) && !gql_is_hydrated_projection(&agg));
	for (int k = GQL_EXPR_PROPERTY; k <= GQL_EXPR_COMPOUND; k++)
	{
		GqlExpr		item = {.kind = k};

		VERIFY(gql_is_group_member_kind(k) == (k <= GQL_EXPR_LABELED));
		VERIFY(gql_is_path_metadata(&item) == (k >= GQL_EXPR_PATH_LENGTH && k <= GQL_EXPR_EDGE_IDS));
		VERIFY(gql_is_path_members(&item) == (k == GQL_EXPR_PATH_NODES || k == GQL_EXPR_PATH_EDGES));
		VERIFY(gql_is_path_projection(&item) == (k >= GQL_EXPR_PATH_VALUE && k <= GQL_EXPR_PATH_EDGES));
		VERIFY(gql_is_path_group(&item) == (k == GQL_EXPR_GROUP_PATHS || k == GQL_EXPR_PATH_GROUP_IDENTITY));
		VERIFY(gql_is_hydrated_projection(&item) ==
			   (gql_is_path_projection(&item) || k == GQL_EXPR_GROUP_PATHS || k == GQL_EXPR_GROUP_ELEMENTS));
	}
	for (int k = GQL_COMPARE_EQ; k <= GQL_COMPARE_BOOLEAN; k++)
		VERIFY(gql_is_truth_test(k) == (k > GQL_COMPARE_IS_NOT_NULL && k < GQL_COMPARE_BOOLEAN));
	/* Check the server's real allocators, including disjoint successive
	 * objects and zeroed metadata unmodified by the constructors. */
	for (int k = GQL_PREDICATE_NOT; k <= GQL_PREDICATE_TRUTH_TEST; k++)
	{
		GqlPredicate a = {.kind = GQL_PREDICATE_TEST, .scalar_terms = 3};
		GqlPredicate b = {.kind = GQL_PREDICATE_TEST, .scalar_terms = 7};
		GqlPredicate *right = k == GQL_PREDICATE_NOT || k == GQL_PREDICATE_TRUTH_TEST ? NULL : &b;
		GqlPredicate *pair = gql_combine_predicates(k, &a, right);
		GqlPredicate *again = gql_combine_predicates(k, &a, &a);
		GqlIterationFilter *all = gql_iteration_filter(pair, -1);
		GqlIterationFilter *one = gql_iteration_filter(again, k);

		VERIFY(pair != again && pair->kind == (GqlPredicateKind) k && pair->scope == GQL_SCOPE_START);
		VERIFY(!pair->scalar_terms && !pair->boolean_properties && !pair->last_boolean_binding);
		VERIFY(!pair->folded_terms && !pair->request_program);
		VERIFY(pair->data.operands.left == &a && pair->data.operands.right == right);
		VERIFY(again->data.operands.left == &a && again->data.operands.right == &a);
		VERIFY(all != one && all->predicate == pair && all->edge_term == -1);
		VERIFY(one->predicate == again && one->edge_term == k);
		VERIFY(a.scalar_terms == 3 && b.scalar_terms == 7);
	}
	VERIFY(!gql_has_page(&clause));
	clause.limit = &zero;
	VERIFY(gql_has_page(&clause));
	scalar.right = &tail;
	VERIFY(gql_scalar_tail(&scalar) == &tail);
	scalar.otherwise = palloc0_object(GqlScalarExpr);
	VERIFY(gql_scalar_tail(&scalar) == scalar.otherwise);
	VERIFY(!gql_typed_endpoint(&endpoint));
	endpoint.has_implication = true;
	VERIFY(gql_typed_endpoint(&endpoint));
}

static void
check_stage_decisions(void)
{
	GqlQuery   *query = palloc0(sizeof(*query));
	GqlExpr		item = {.kind = GQL_EXPR_AGGREGATE};
	GqlScalarExpr scalar = {0};
	GqlInsertStage stage = {.ncolumns = 9, .nkeys = 3};

	VERIFY(MaxTupleAttributeNumber == 1664);
	VERIFY(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION == 132 && ERRCODE_DATATYPE_MISMATCH == 67141764);
	VERIFY(scalar_type_sqlstate(&scalar) == ERRCODE_DATATYPE_MISMATCH);
	scalar.request_semantics = true;
	VERIFY(scalar_type_sqlstate(&scalar) == ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION);
	VERIFY(is_outer_aggregate(NULL, &item, false, NULL));
	VERIFY(!is_outer_aggregate(NULL, &item, true, NULL));
	item.kind = GQL_EXPR_VARIABLE;
	VERIFY(!is_outer_aggregate(NULL, &item, false, NULL));
	VERIFY(any_select_binding("n", NULL) && !any_select_binding(NULL, &item));
	VERIFY(!gql_unit_return_policy(query, true) && gql_unit_return_policy(query, false));
	query->working_graph.auth_role = GetUserId();
	VERIFY(gql_unit_return_policy(query, true));
	query->is_select = true;
	VERIFY(!gql_unit_return_policy(query, false));
	query->is_select = false;
	query->mutation = GQL_MUTATION_INSERT;
	VERIFY(!gql_unit_return_policy(query, false));
	pfree(query);
	for (int mask = 0; mask < 32; mask++)
	{
		int			expected = 12;

		for (int bit = 0; bit < 4; bit++)
			expected += (mask >> bit) & 1;
		stage.check_endpoints = (mask & 1) != 0;
		stage.match_filter = (mask & 2) != 0;
		stage.check_path_budget = (mask & 4) != 0;
		stage.match_key = (mask & 8) != 0;
		stage.rank_matches = (mask & 16) != 0;
		VERIFY(insert_stage_natts(&stage) == expected + (mask >= 16 ? 4 : 0));
	}
	for (int c = 0; c <= 255; c++)
	{
		bool		member = c > 0 && strchr("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_", c);

		VERIFY(support_is_ident_char((unsigned char) c) == member);
	}
}

/* §4.7.6. Every live frame owns its plan and its local outcome. */
static void
check_execution_stack(void)
{
	GqlRequestState state;
	GqlExecutionFrame frames[4];
	GqlQueryPlan *plans = palloc0(2 * sizeof(*plans));
	int			status = -1;

	/* The interpreter and the row-based dispatcher use the same layout.
	 * The occurrence occupies an earlier argument, never a captured slot. */
	for (int n = -1; n <= 16; n++)
		for (int occ = -1; occ <= 18; occ++)
			for (int first = -1; first <= 18; first++)
			{
				GqlExistsFragment f = {.nargs = n, .occurrence_arg = occ, .first_capture = first};
				int			width = gql_capture_width(&f);
				bool		valid = occ >= 1 && occ < first && first <= n + 1;

				VERIFY(width == (valid ? n - first + 2 : 0));
				for (int i = 0; i < width; i++)
				{
					int			arg = gql_capture_arg(&f, i);

					VERIFY(arg >= 0 && arg < n);
					VERIFY(arg + 1 == (i ? first + i - 1 : occ));
				}
			}
	{
		GqlExistsFragment f = {.nargs = PG_INT32_MAX, .occurrence_arg = 1, .first_capture = 2};

		VERIFY(gql_capture_width(&f) == PG_INT32_MAX);
		VERIFY(gql_capture_arg(&f, PG_INT32_MAX - 1) == PG_INT32_MAX - 1);
		f.first_capture = PG_INT32_MAX;
		VERIFY(gql_capture_width(&f) == 2);
		VERIFY(gql_capture_arg(&f, 1) == PG_INT32_MAX - 1);
		f.first_capture = PG_INT32_MIN;
		VERIFY(gql_capture_width(&f) == 0);
		f.first_capture = 2;
		f.nargs = PG_INT32_MIN;
		VERIFY(gql_capture_width(&f) == 0);
	}

	gql_init_request(&state);
	VERIFY(state.top == NULL && gql_current_plan(&state) == NULL);
	VERIFY(gql_current_outcome(&state) == &state.outcome);
	state.executing = true;
	VERIFY(gql_declare_result(&state, false));
	gql_push_frame(&state, &frames[0]);
	gql_set_current_plan(&state, &plans[0]);
	gql_current_outcome(&state)->result = GQL_RESULT_TABLE;
	gql_push_frame(&state, &frames[1]);
	VERIFY(gql_current_plan(&state) == NULL && gql_current_outcome(&state)->result == GQL_RESULT_TABLE);
	gql_current_outcome(&state)->result = GQL_RESULT_EMPTY_TABLE;
	gql_keep_first_warning(gql_current_outcome(&state), ERRCODE_WARNING);
	gql_set_current_plan(&state, &plans[1]);
	gql_push_evaluation(&state, &frames[2]);
	VERIFY(gql_current_plan(&state) == &plans[1]);
	VERIFY(gql_current_outcome(&state)->result == GQL_RESULT_EMPTY_TABLE);
	gql_set_current_plan(&state, &plans[0]);
	VERIFY(gql_current_outcome(&state)->warning == ERRCODE_WARNING);
	gql_push_frame(&state, &frames[3]);
	state.catalog_bridge = true;
	VERIFY(!gql_pop_frame(&state, &frames[1], true));
	VERIFY(gql_is_top_frame(&state, &frames[3]) && state.catalog_bridge);
	VERIFY(gql_take_catalog_bridge(&state) && !gql_take_catalog_bridge(&state));
	VERIFY(!gql_complete_request(&state, GQL_RESULT_TABLE, 1, 2, &status));
	VERIFY(state.executing && status == -1);
	/* A correlated RETURN cannot publish even an empty table to
	 * its parent. Rejection must leave both outcomes intact. */
	for (int k = GQL_RESULT_EMPTY_TABLE; k <= GQL_RESULT_TABLE; k++)
	{
		frames[3].outcome.result = k;
		VERIFY(!gql_pop_frame(&state, &frames[3], true));
		VERIFY(gql_is_top_frame(&state, &frames[3]));
		VERIFY(frames[2].outcome.result == GQL_RESULT_EMPTY_TABLE && frames[3].outcome.result == k);
		VERIFY(frames[2].outcome.warning == ERRCODE_WARNING && frames[3].outcome.warning == ERRCODE_WARNING);
	}
	gql_current_outcome(&state)->result = GQL_RESULT_OMITTED;
	/* A successful child can add the first warning but cannot
	 * drop or replace an earlier one. A rejected pop is atomic. */
	frames[3].outcome.warning = 0;
	VERIFY(!gql_pop_frame(&state, &frames[3], true));
	frames[3].outcome.warning = ERRCODE_WARNING_STRING_DATA_RIGHT_TRUNCATION;
	VERIFY(!gql_pop_frame(&state, &frames[3], true));
	VERIFY(gql_is_top_frame(&state, &frames[3]) && frames[2].outcome.warning == ERRCODE_WARNING);
	frames[3].outcome.warning = ERRCODE_WARNING;
	VERIFY(gql_pop_frame(&state, &frames[3], true));
	VERIFY(gql_current_outcome(&state)->result == GQL_RESULT_EMPTY_TABLE);
	VERIFY(gql_pop_frame(&state, &frames[2], false));
	VERIFY(gql_current_plan(&state) == &plans[1] && gql_current_outcome(&state)->result == GQL_RESULT_EMPTY_TABLE);
	state.catalog_bridge = true;
	VERIFY(gql_pop_frame(&state, &frames[1], false));
	VERIFY(!state.catalog_bridge && gql_current_outcome(&state)->warning == 0);
	VERIFY(gql_current_plan(&state) == &plans[0] && gql_current_outcome(&state)->result == GQL_RESULT_TABLE);
	/* A fallback replaces the current plan without changing the working outcome. */
	gql_set_current_plan(&state, &plans[1]);
	VERIFY(gql_current_plan(&state) == &plans[1]);
	VERIFY(gql_pop_frame(&state, &frames[0], true));
	VERIFY(!gql_pop_frame(&state, &frames[0], true));
	VERIFY(gql_current_plan(&state) == NULL && state.outcome.result == GQL_RESULT_TABLE);
	VERIFY(gql_complete_request(&state, GQL_RESULT_TABLE, 1, 2, &status) && status == 0);
	pfree(plans);
}

/* §§4.7.6 and 4.8.2. A nested successful page has no result
 * of its own. It must not clear a prior result of its caller. */
static void
check_child_restoration(void)
{
	GqlQueryPlan *plans = palloc0_array(GqlQueryPlan, 2);

	for (int result = GQL_RESULT_OMITTED; result <= GQL_RESULT_TABLE; result++)
		for (int mask = 0; mask < 16; mask++)
		{
			GqlRequestState state;
			GqlExecutionFrame caller;
			GqlExecutionFrame child;
			bool		publish = (mask & 1) != 0;
			int			inherited = mask & 2 ? ERRCODE_WARNING : 0;
			int			added = mask & 4 ? ERRCODE_WARNING_STRING_DATA_RIGHT_TRUNCATION : 0;

			gql_init_request(&state);
			state.executing = true;
			gql_push_frame(&state, &caller);
			gql_set_current_plan(&state, &plans[0]);
			caller.outcome.result = result;
			caller.outcome.warning = inherited;
			if (mask & 8)
				gql_push_evaluation(&state, &child);
			else
				gql_push_frame(&state, &child);
			VERIFY(child.outcome.result == result && child.outcome.warning == inherited);
			gql_set_current_plan(&state, &plans[1]);
			gql_finish_page(&child.outcome);
			gql_keep_first_warning(&child.outcome, added);
			VERIFY(gql_pop_frame(&state, &child, publish));
			VERIFY(state.top == &caller && gql_current_plan(&state) == &plans[0]);
			VERIFY(caller.outcome.result == result);
			VERIFY(caller.outcome.warning == (publish && !inherited ? added : inherited));
			VERIFY(!state.outcome.warning && state.outcome.result == GQL_RESULT_OMITTED);
			VERIFY(gql_pop_frame(&state, &caller, true));
			VERIFY(state.outcome.result == result && state.outcome.warning == caller.outcome.warning);
		}
	pfree(plans);
}

/* §4.7.6. Exercise publication independently of the expected SQL
 * result. A saved caller survives both a normal and a failed child. */
static void
check_current_execution(void)
{
	GqlQueryPlan *plans = palloc0_array(GqlQueryPlan, 2);

	for (int result = GQL_RESULT_OMITTED; result <= GQL_RESULT_TABLE; result++)
		for (int mask = 0; mask < 32; mask++)
		{
			GqlRequestState state;
			GqlExecutionFrame root = {0};
			GqlExecutionFrame active = {0};

			gql_init_request(&state);
			state.top = (mask & 1) ? &active : &root;
			state.executing = (mask & 2) != 0;
			state.catalog_bridge = (mask & 4) != 0;
			active.parent = (mask & 8) ? &root : NULL;
			active.outcome.result = result;
			active.outcome.warning = (mask & 16) ? ERRCODE_WARNING : 0;
			VERIFY(gql_program_can_publish(&state, &active) ==
				   ((mask & 15) == 3 && result == GQL_RESULT_OMITTED));

			state.executing = true;
			root.outcome.result = result;
			root.outcome.warning = (mask & 16) ? 0 : ERRCODE_WARNING;
			root.plan = &plans[0];
			active.plan = &plans[1];
			gql_restore_evaluation(&state, &root);
			VERIFY(gql_is_top_frame(&state, &root) && !state.catalog_bridge);
			VERIFY(gql_current_plan(&state) == &plans[0]);
			VERIFY(gql_current_outcome(&state)->result == result);
			VERIFY(gql_current_outcome(&state)->warning == ((mask & 16) ? 0 : ERRCODE_WARNING));
		}
	pfree(plans);
}

PG_FUNCTION_INFO_V1(pg_gql_test_request_context);

Datum
pg_gql_test_request_context(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlRequestState state;
	GqlExecutionOutcome child;
	GqlRootInput first = gql_root_input();
	GqlRootInput second = gql_root_input();

	check_stage_decisions();
	check_execution_stack();
	check_current_execution();
	check_child_restoration();
	/* §4.8.2. A separate evaluation starts with the same outcome
	 * as a fused expression. Failed evaluations publish nothing. */
	for (int inherited = 0; inherited <= 2; inherited++)
		for (int added = 0; added <= 2; added++)
			for (int publish = 0; publish <= 1; publish++)
			{
				GqlExecutionFrame outer;
				GqlExecutionFrame nested;
				GqlExecutionOutcome direct = {.result = GQL_RESULT_OMITTED, .warning = inherited};

				gql_init_request(&state);
				state.executing = true;
				gql_push_frame(&state, &outer);
				gql_keep_first_warning(&outer.outcome, inherited);
				gql_push_evaluation(&state, &nested);
				VERIFY(nested.outcome.result == direct.result && nested.outcome.warning == inherited);
				gql_keep_first_warning(&nested.outcome, added);
				if (publish)
					gql_keep_first_warning(&direct, added);
				VERIFY(outer.outcome.warning == inherited);
				VERIFY(gql_pop_frame(&state, &nested, publish));
				VERIFY(outer.outcome.result == direct.result && outer.outcome.warning == direct.warning);
				VERIFY(gql_pop_frame(&state, &outer, true));
			}
	VERIFY(!gql_claim_catalog_request());
	VERIFY(!gql_record_request_warning(ERRCODE_WARNING));
	check_plan_choices();
	VERIFY(first.record == NIL && first.rows != second.rows);
	VERIFY(list_length(first.rows) == 1 && linitial(first.rows) == NIL);
	VERIFY(!first.types.has_preference && !first.types.ordered);
	VERIFY(first.types.record == first.types.table->element);
	VERIFY(first.types.record->fields == NIL && !first.types.record->nullable);
	VERIFY(first.types.record != second.types.record && first.types.table != second.types.table);
	first.rows = list_delete_first(first.rows);
	VERIFY(!first.rows && list_length(second.rows) == 1 && linitial(second.rows) == NIL);
	for (int kind = GQL_RESULT_OMITTED; kind <= GQL_RESULT_TABLE; kind++)
	{
		for (int warn = 0; warn < 2; warn++)
		{
			int			status = -1;
			int			expected = kind == GQL_RESULT_EMPTY_TABLE ? ERRCODE_NO_DATA :
				warn ? ERRCODE_WARNING : kind == GQL_RESULT_OMITTED ? GQL_STATUS_OMITTED_RESULT : 0;

			GqlExecutionOutcome page = {.result = kind, .warning = warn ? ERRCODE_WARNING : 0};

			gql_finish_page(&page);
			VERIFY(page.result == GQL_RESULT_OMITTED);
			VERIFY(page.warning == (warn ? ERRCODE_WARNING : 0));
			memset(&state, 0xff, sizeof(state));
			gql_init_request(&state);
			VERIFY(state.timestamp == NULL);
			VERIFY(!state.executing && !state.outcome.warning && state.outcome.result == GQL_RESULT_OMITTED);
			VERIFY(!gql_take_catalog_bridge(&state));
			VERIFY(!gql_complete_request(&state, kind, ERRCODE_NO_DATA, GQL_STATUS_OMITTED_RESULT, &status));
			VERIFY(!gql_declare_result(&state, true));
			state.executing = state.catalog_bridge = true;
			VERIFY(!gql_declare_result(&state, false));
			VERIFY(!gql_complete_request(&state, kind, ERRCODE_NO_DATA, GQL_STATUS_OMITTED_RESULT, &status));
			VERIFY(status == -1 && state.executing && state.outcome.result == GQL_RESULT_OMITTED);
			VERIFY(gql_take_catalog_bridge(&state) && !gql_take_catalog_bridge(&state));
			VERIFY(!gql_complete_request(&state, kind, 1, 2, &status));
			VERIFY(gql_declare_result(&state, kind == GQL_RESULT_OMITTED));
			VERIFY(!gql_declare_result(&state, kind != GQL_RESULT_OMITTED));
			for (int k = GQL_RESULT_OMITTED; k <= GQL_RESULT_TABLE; k++)
			{
				bool		match = (kind == GQL_RESULT_OMITTED) == (k == GQL_RESULT_OMITTED);

				VERIFY(gql_result_matches(state.declared, k) == match);
				if (!match)
					VERIFY(!gql_complete_request(&state, k, 1, 2, &status));
			}
			VERIFY(status == -1 && state.executing && state.outcome.result == GQL_RESULT_OMITTED);
			if (warn)
			{
				gql_keep_first_warning(&state.outcome, ERRCODE_WARNING);
				gql_keep_first_warning(&state.outcome, ERRCODE_WARNING_NULL_VALUE_ELIMINATED_IN_SET_FUNCTION);
			}
			VERIFY(gql_complete_request(&state, kind, ERRCODE_NO_DATA, GQL_STATUS_OMITTED_RESULT, &status));
			VERIFY(status == expected);
			VERIFY(!gql_complete_request(&state, GQL_RESULT_EMPTY_TABLE, 1, 2, &status));
			VERIFY(status == expected);
			VERIFY(!state.executing && state.outcome.result == (GqlResultKind) kind);
			/* A child copies even a non-default result and first warning.
			 * Its own changes leave the parent and the dispatch gate alone. */
			gql_copy_outcome(&child, &state.outcome);
			VERIFY(child.result == (GqlResultKind) kind && child.warning == state.outcome.warning);
			child.result = kind == GQL_RESULT_TABLE ? GQL_RESULT_OMITTED : GQL_RESULT_TABLE;
			gql_keep_first_warning(&child, ERRCODE_WARNING_NULL_VALUE_ELIMINATED_IN_SET_FUNCTION);
			VERIFY(child.warning == (warn ? ERRCODE_WARNING : ERRCODE_WARNING_NULL_VALUE_ELIMINATED_IN_SET_FUNCTION));
			VERIFY(state.outcome.result == (GqlResultKind) kind && state.outcome.warning == (warn ? ERRCODE_WARNING : 0));
			VERIFY(!state.executing && !state.catalog_bridge && state.timestamp == NULL);
		}
	}
	PG_RETURN_BOOL(true);
}

static GqlQuery *
parse_test_request_with_parameters(const char *source, HTAB *parameters)
{
	GqlRootInput root = gql_root_input();
	GqlQuery   *query = gql_parse_query(source, NULL, parameters, &root);
	const GqlQuery *first = query;

	while (first->select_input && !first->program_input.record)
		first = first->select_input;
	VERIFY(!root.record && list_length(root.rows) == 1 && linitial(root.rows) == root.record);
	VERIFY(first->program_input.record == root.types.record);
	VERIFY(first->program_input.table == root.types.table);
	return query;
}

static GqlQuery *
parse_test_request(const char *source)
{
	return parse_test_request_with_parameters(source, NULL);
}

static void
append_pattern_label(StringInfo shape, const GqlLabelExpr *expr, const List *names)
{
	check_stack_depth();
	VERIFY(expr);
	if (expr->kind == GQL_LABEL_NAME)
	{
		VERIFY(expr->index > 0 && expr->index <= list_length(names));
		appendStringInfoString(shape, list_nth(names, expr->index - 1));
		return;
	}
	VERIFY(expr->kind == GQL_LABEL_NOT || expr->kind == GQL_LABEL_AND ||
		   expr->kind == GQL_LABEL_OR);
	appendStringInfo(shape, "%c[", expr->kind == GQL_LABEL_NOT ? '!' :
					 expr->kind == GQL_LABEL_AND ? '&' : '|');
	append_pattern_label(shape, expr->left, names);
	if (expr->kind != GQL_LABEL_NOT)
	{
		appendStringInfoChar(shape, ',');
		append_pattern_label(shape, expr->right, names);
	}
	appendStringInfoChar(shape, ']');
}

static void
append_pattern_labels(StringInfo shape, const GqlLabelFilter *labels)
{
	if (labels->expr)
		append_pattern_label(shape, labels->expr, labels->names);
	else if (labels->names == NIL)
		appendStringInfoChar(shape, '_');
	else
	{
		int			count = list_length(labels->names);

		for (int i = 1; i < count; i++)
			appendStringInfoString(shape, "&[");
		appendStringInfoString(shape, linitial(labels->names));
		for (int i = 1; i < count; i++)
			appendStringInfo(shape, ",%s]", (char *) list_nth(labels->names, i));
	}
}

static void
append_pattern_condition_terms(StringInfo shape, const GqlPredicate *predicate)
{
	const GqlTest *test;
	const GqlValue *value;
	JsonbValue	numeric;

	check_stack_depth();
	VERIFY(predicate);
	if (predicate->kind == GQL_PREDICATE_AND)
	{
		append_pattern_condition_terms(shape, predicate->data.operands.left);
		appendStringInfoChar(shape, ',');
		append_pattern_condition_terms(shape, predicate->data.operands.right);
		return;
	}
	VERIFY(predicate->kind == GQL_PREDICATE_TEST);
	test = &predicate->data.test;
	VERIFY(test->comparison == GQL_COMPARE_EQ && test->left &&
		   test->left->kind == GQL_EXPR_PROPERTY);
	if (!test->left->pattern_property)
		appendStringInfo(shape, "%s.", test->left->variable);
	appendStringInfo(shape, "%s=", test->left->property);
	if (test->right_expr)
	{
		VERIFY(test->right_expr->kind == GQL_EXPR_COMPOUND &&
			   test->right_expr->compound->kind == GQL_SCALAR_LITERAL);
		value = &test->right_expr->compound->value;
	}
	else
		value = &test->right;
	VERIFY(value->literal && JsonbExtractScalar(&value->literal->root, &numeric) &&
		   numeric.type == jbvNumeric);
	appendStringInfoString(shape, DatumGetCString(
							   DirectFunctionCall1(numeric_out, NumericGetDatum(numeric.val.numeric))));
}

static void
append_pattern_condition(StringInfo shape, const GqlPredicate *predicate)
{
	const GqlPredicate *first = predicate;

	if (!predicate)
	{
		appendStringInfoChar(shape, '_');
		return;
	}
	while (first->kind == GQL_PREDICATE_AND)
		first = first->data.operands.left;
	VERIFY(first->kind == GQL_PREDICATE_TEST && first->data.test.left);
	appendStringInfoString(shape, first->data.test.left->pattern_property ? "map[" : "where[");
	append_pattern_condition_terms(shape, predicate);
	appendStringInfoChar(shape, ']');
}

PG_FUNCTION_INFO_V1(pg_gql_test_pattern_syntax);

Datum
pg_gql_test_pattern_syntax(PG_FUNCTION_ARGS)
{
	const GqlQuery *query = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	const GqlPattern *pattern;
	StringInfoData shape;

	VERIFY(query->npatterns == 1);
	pattern = &query->patterns[0];
	VERIFY(pattern->has_outer_node && pattern->alternatives == NIL);
	initStringInfo(&shape);
	for (int i = 0; i <= pattern->nedges; i++)
	{
		const GqlNodePattern *node = &pattern->nodes[i];

		if (i > 0)
			appendStringInfoChar(&shape, ' ');
		appendStringInfo(&shape, "N(%s,", node->name ? node->name : "_");
		append_pattern_labels(&shape, &node->labels);
		appendStringInfoChar(&shape, ',');
		append_pattern_condition(&shape, node->predicate);
		appendStringInfoChar(&shape, ')');
		if (i < pattern->nedges)
		{
			const GqlEdgePattern *edge = &pattern->edges[i];
			const char *direction = edge->direction == GQL_EDGE_OUTGOING ? ">" :
				edge->direction == GQL_EDGE_INCOMING ? "<" : "-";

			VERIFY(!edge->quantified && !edge->directed_only);
			appendStringInfo(&shape, " E(%s,%s,", direction, edge->name ? edge->name : "_");
			append_pattern_labels(&shape, &edge->labels);
			appendStringInfoChar(&shape, ',');
			append_pattern_condition(&shape, edge->predicate);
			appendStringInfoChar(&shape, ')');
		}
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(shape.data, shape.len));
}

static const char *
case_syntax_literal(const GqlScalarExpr *expr)
{
	JsonbValue	value;

	VERIFY(expr && expr->kind == GQL_SCALAR_LITERAL);
	if (expr->value.boolean_null)
		return "UNKNOWN";
	if (untyped_null_literal(expr))
		return "NULL";
	VERIFY(expr->value.literal && JsonbExtractScalar(&expr->value.literal->root, &value));
	VERIFY(value.type == jbvBool);
	return value.val.boolean ? "TRUE" : "FALSE";
}

static void
append_simple_case_operands(StringInfo shape, const GqlScalarExpr *condition,
						   bool *first)
{
	if (condition->kind == GQL_SCALAR_OR)
	{
		append_simple_case_operands(shape, condition->left, first);
		append_simple_case_operands(shape, condition->right, first);
		return;
	}
	VERIFY(condition->kind == GQL_SCALAR_COMPARE &&
		   condition->comparison == GQL_COMPARE_EQ &&
		   condition->left && condition->left->kind == GQL_SCALAR_CASE_OPERAND &&
		   condition->right);
	appendStringInfo(shape, "%s%s", *first ? "" : ", ",
					 case_syntax_literal(condition->right));
	*first = false;
}

/* Inspect the parsed branches before type resolution or constant folding. */
PG_FUNCTION_INFO_V1(pg_gql_test_case_syntax);

Datum
pg_gql_test_case_syntax(PG_FUNCTION_ARGS)
{
	const GqlQuery *query = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	const GqlExpr *projection;
	const GqlScalarExpr *node;
	StringInfoData shape;

	VERIFY(list_length(query->projections) == 1);
	projection = linitial(query->projections);
	VERIFY(projection->kind == GQL_EXPR_COMPOUND && projection->compound);
	node = projection->compound;
	initStringInfo(&shape);
	if (node->kind == GQL_SCALAR_SIMPLE_CASE)
	{
		const GqlScalarExpr *branch = node->right;

		appendStringInfo(&shape, "CASE %s", case_syntax_literal(node->left));
		for (;;)
		{
			bool first = true;

			VERIFY(branch && branch->kind == GQL_SCALAR_CASE && branch->left && branch->right);
			appendStringInfoString(&shape, " WHEN ");
			append_simple_case_operands(&shape, branch->left, &first);
			appendStringInfo(&shape, " THEN %s", case_syntax_literal(branch->right));
			if (!branch->continues_conditional)
				break;
			branch = branch->otherwise;
		}
		if (branch->otherwise)
			appendStringInfo(&shape, " ELSE %s", case_syntax_literal(branch->otherwise));
		appendStringInfoString(&shape, " END");
	}
	else if (node->kind == GQL_SCALAR_CASE)
	{
		appendStringInfoString(&shape, "CASE");
		for (;;)
		{
			VERIFY(node && node->kind == GQL_SCALAR_CASE);
			appendStringInfo(&shape, " WHEN %s THEN %s",
							 case_syntax_literal(node->left), case_syntax_literal(node->right));
			if (!node->continues_conditional)
				break;
			node = node->otherwise;
		}
		if (node->otherwise)
			appendStringInfo(&shape, " ELSE %s", case_syntax_literal(node->otherwise));
		appendStringInfoString(&shape, " END");
	}
	else
	{
		appendStringInfoString(&shape, "COALESCE ( ");
		for (;;)
		{
			VERIFY(node && node->kind == GQL_SCALAR_COALESCE);
			appendStringInfo(&shape, "%s , ", case_syntax_literal(node->left));
			if (!node->continues_conditional)
				break;
			node = node->right;
		}
		appendStringInfo(&shape, "%s )", case_syntax_literal(node->right));
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(shape.data, shape.len));
}

static void
append_arithmetic_syntax(StringInfo shape, const GqlScalarExpr *expr)
{
	const char *op;

	check_stack_depth();
	VERIFY(expr);
	VERIFY(!expr->arithmetic_steps && expr->captured_rhs_count == 0);
	if (expr->nested_value_expression)
		appendStringInfoChar(shape, '(');
	switch (expr->kind)
	{
		case GQL_SCALAR_LITERAL:
			{
				JsonbValue	value;

				VERIFY(expr->value.literal && JsonbExtractScalar(&expr->value.literal->root, &value));
				VERIFY(value.type == jbvNumeric);
				appendStringInfoString(shape, DatumGetCString(
										   DirectFunctionCall1(numeric_out, NumericGetDatum(value.val.numeric))));
				op = NULL;
				break;
			}
		case GQL_SCALAR_ADD:
			op = "+";
			break;
		case GQL_SCALAR_SUBTRACT:
			op = "-";
			break;
		case GQL_SCALAR_MULTIPLY:
			op = "*";
			break;
		case GQL_SCALAR_DIVIDE:
			op = "/";
			break;
		default:
			elog(ERROR, "unexpected expression in GQL arithmetic syntax test");
			pg_unreachable();
	}
	if (op)
	{
		if (!expr->right)
		{
			VERIFY(expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT);
			appendStringInfoChar(shape, 'u');
		}
		appendStringInfo(shape, "%s[", op);
		append_arithmetic_syntax(shape, expr->left);
		if (expr->right)
		{
			appendStringInfoChar(shape, ',');
			append_arithmetic_syntax(shape, expr->right);
		}
		appendStringInfoChar(shape, ']');
	}
	if (expr->nested_value_expression)
		appendStringInfoChar(shape, ')');
}

PG_FUNCTION_INFO_V1(pg_gql_test_aggregate_syntax);

Datum
pg_gql_test_aggregate_syntax(PG_FUNCTION_ARGS)
{
	const GqlQuery *query = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	const GqlExpr *aggregate;
	const char *name;
	StringInfoData shape;

	VERIFY(list_length(query->projections) == 1);
	aggregate = linitial(query->projections);
	if (aggregate->kind == GQL_EXPR_COMPOUND)
	{
		VERIFY(aggregate->compound && aggregate->compound->kind == GQL_SCALAR_REFERENCE);
		aggregate = aggregate->compound->reference;
	}
	VERIFY(aggregate && aggregate->kind == GQL_EXPR_AGGREGATE);
	switch (aggregate->aggregate)
	{
		case GQL_AGG_COUNT: name = "COUNT"; break;
		case GQL_AGG_SUM: name = "SUM"; break;
		case GQL_AGG_AVG: name = "AVG"; break;
		case GQL_AGG_MIN: name = "MIN"; break;
		case GQL_AGG_MAX: name = "MAX"; break;
		default: elog(ERROR, "unexpected GQL aggregate syntax test"); pg_unreachable();
	}
	initStringInfo(&shape);
	if (!aggregate->operand)
	{
		VERIFY(aggregate->aggregate == GQL_AGG_COUNT && !aggregate->distinct);
		appendStringInfo(&shape, "%s[STAR]", name);
	}
	else
	{
		VERIFY(aggregate->operand->kind == GQL_EXPR_COMPOUND && aggregate->operand->compound);
		appendStringInfo(&shape, "%s[%s,", name, aggregate->distinct ? "DISTINCT" : "ALL");
		append_arithmetic_syntax(&shape, aggregate->operand->compound);
		appendStringInfoChar(&shape, ']');
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(shape.data, shape.len));
}

/* Inspect the operator tree of the regression corpus before planning. */
PG_FUNCTION_INFO_V1(pg_gql_test_arithmetic_syntax);

Datum
pg_gql_test_arithmetic_syntax(PG_FUNCTION_ARGS)
{
	const GqlQuery *query = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	const GqlExpr *projection;
	StringInfoData shape;

	VERIFY(list_length(query->projections) == 1);
	projection = linitial(query->projections);
	VERIFY(projection->kind == GQL_EXPR_COMPOUND && projection->compound);
	initStringInfo(&shape);
	append_arithmetic_syntax(&shape, projection->compound);
	PG_RETURN_TEXT_P(cstring_to_text_with_len(shape.data, shape.len));
}

static void
append_character_syntax(StringInfo shape, const GqlScalarExpr *expr)
{
	const char *name;

	check_stack_depth();
	VERIFY(expr && !expr->byte_string_trim);
	switch (expr->kind)
	{
		case GQL_SCALAR_LITERAL:
			{
				JsonbValue	value;

				VERIFY(expr->value.literal && JsonbExtractScalar(&expr->value.literal->root, &value));
				if (value.type == jbvString)
					appendStringInfo(shape, "'%.*s'", value.val.string.len, value.val.string.val);
				else
					append_arithmetic_syntax(shape, expr);
				return;
			}
		case GQL_SCALAR_LEFT:
			name = "LEFT";
			break;
		case GQL_SCALAR_RIGHT:
			name = "RIGHT";
			break;
		case GQL_SCALAR_UPPER:
			name = "UPPER";
			break;
		case GQL_SCALAR_LOWER:
			name = "LOWER";
			break;
		case GQL_SCALAR_TRIM:
			VERIFY(expr->trim_mode == GQL_TRIM_BOTH && !expr->single_char_trim);
			name = "TRIM";
			break;
		case GQL_SCALAR_NORMALIZE:
			name = "NORMALIZE";
			break;
		default:
			elog(ERROR, "unexpected expression in GQL character function syntax test");
			pg_unreachable();
	}
	VERIFY((expr->right != NULL) == (expr->kind == GQL_SCALAR_LEFT || expr->kind == GQL_SCALAR_RIGHT));
	appendStringInfo(shape, "%s(", name);
	append_character_syntax(shape, expr->left);
	if (expr->right)
	{
		appendStringInfoChar(shape, ',');
		append_character_syntax(shape, expr->right);
	}
	if (expr->kind == GQL_SCALAR_NORMALIZE)
		appendStringInfo(shape, ",%s", gql_normal_form_name(expr->normal_form));
	appendStringInfoChar(shape, ')');
}

PG_FUNCTION_INFO_V1(pg_gql_test_character_syntax);

Datum
pg_gql_test_character_syntax(PG_FUNCTION_ARGS)
{
	const GqlQuery *query = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	const GqlExpr *projection;
	StringInfoData shape;

	VERIFY(list_length(query->projections) == 1);
	projection = linitial(query->projections);
	VERIFY(projection->kind == GQL_EXPR_COMPOUND && projection->compound);
	initStringInfo(&shape);
	append_character_syntax(&shape, projection->compound);
	PG_RETURN_TEXT_P(cstring_to_text_with_len(shape.data, shape.len));
}

static void append_expression_syntax(StringInfo shape, const GqlScalarExpr *expr);

static void
append_expression_reference(StringInfo shape, const GqlExpr *expr)
{
	VERIFY(expr);
	if (expr->kind == GQL_EXPR_COMPOUND)
		append_expression_syntax(shape, expr->compound);
	else if (expr->kind == GQL_EXPR_VARIABLE)
		appendStringInfo(shape, "VAR[%s]", expr->variable);
	else
	{
		VERIFY(expr->kind == GQL_EXPR_PROPERTY);
		appendStringInfo(shape, "PROPERTY[%s,%s]", expr->variable, expr->property);
	}
}

static void
append_expression_syntax(StringInfo shape, const GqlScalarExpr *expr)
{
	const char *op = NULL;
	static const char *comparisons[] = {
		"=", "<>", "<", "<=", ">", ">=", "IS_NULL", "IS_NOT_NULL",
		"IS_TRUE", "IS_NOT_TRUE", "IS_FALSE", "IS_NOT_FALSE",
		"IS_UNKNOWN", "IS_NOT_UNKNOWN", "BOOLEAN"
	};

	check_stack_depth();
	VERIFY(expr);
	if (expr->nested_value_expression)
		appendStringInfoChar(shape, '(');
	switch (expr->kind)
	{
		case GQL_SCALAR_LITERAL:
			if (expr->value.parameter)
				appendStringInfo(shape, "P[%s]", expr->value.parameter);
			else if (expr->value.session_user)
				appendStringInfoString(shape, "USER");
			else if (expr->value.boolean_null)
				appendStringInfoString(shape, "UNKNOWN");
			else
			{
				JsonbValue	value;

				VERIFY(expr->value.literal && JsonbExtractScalar(&expr->value.literal->root, &value));
				if (value.type == jbvString)
				{
					appendStringInfoString(shape, "S[");
					for (int i = 0; i < value.val.string.len; i++)
						appendStringInfo(shape, "%02x", (unsigned char) value.val.string.val[i]);
					appendStringInfoChar(shape, ']');
				}
				else if (value.type == jbvBool)
					appendStringInfoString(shape, value.val.boolean ? "TRUE" : "FALSE");
				else
				{
					VERIFY(value.type == jbvNumeric);
					appendStringInfoString(shape, DatumGetCString(
										   DirectFunctionCall1(numeric_out, NumericGetDatum(value.val.numeric))));
				}
			}
			break;
		case GQL_SCALAR_REFERENCE:
			append_expression_reference(shape, expr->reference);
			break;
		case GQL_SCALAR_NORMALIZED:
			appendStringInfo(shape, "NORMALIZED[%s,", gql_normal_form_name(expr->normal_form));
			append_expression_syntax(shape, expr->left);
			appendStringInfoChar(shape, ']');
			break;
		case GQL_SCALAR_CASE_OPERAND:
			appendStringInfoString(shape, "OPERAND");
			break;
		case GQL_SCALAR_SIMPLE_CASE:
			op = "SIMPLE";
			break;
		case GQL_SCALAR_CASE:
			VERIFY(!expr->continues_conditional && expr->otherwise);
			appendStringInfoString(shape, "CASE[");
			append_expression_syntax(shape, expr->left);
			appendStringInfoChar(shape, ',');
			append_expression_syntax(shape, expr->right);
			appendStringInfoChar(shape, ',');
			append_expression_syntax(shape, expr->otherwise);
			appendStringInfoChar(shape, ']');
			break;
		case GQL_SCALAR_CHAR_LENGTH: op = "LEN"; break;
		case GQL_SCALAR_LEFT: op = "LEFT"; break;
		case GQL_SCALAR_RIGHT: op = "RIGHT"; break;
		case GQL_SCALAR_CONCAT: op = "||"; break;
		case GQL_SCALAR_NOT: op = "NOT"; break;
		case GQL_SCALAR_AND: op = "AND"; break;
		case GQL_SCALAR_OR: op = "OR"; break;
		case GQL_SCALAR_ADD: op = expr->left ? "+" : "u+"; break;
		case GQL_SCALAR_SUBTRACT: op = expr->left ? "-" : "u-"; break;
		case GQL_SCALAR_COMPARE:
		case GQL_SCALAR_IS_TEST:
			VERIFY(expr->comparison >= GQL_COMPARE_EQ && expr->comparison <= GQL_COMPARE_BOOLEAN);
			op = comparisons[expr->comparison];
			break;
		default:
			elog(ERROR, "unexpected expression in bounded GQL syntax test");
	}
	if (op)
	{
		const GqlScalarExpr *first = expr->left ? expr->left : expr->right;

		appendStringInfo(shape, "%s[", op);
		append_expression_syntax(shape, first);
		if (expr->left && expr->right)
		{
			appendStringInfoChar(shape, ',');
			append_expression_syntax(shape, expr->right);
		}
		appendStringInfoChar(shape, ']');
	}
	if (expr->nested_value_expression)
		appendStringInfoChar(shape, ')');
}

PG_FUNCTION_INFO_V1(pg_gql_test_expression_syntax);

Datum
pg_gql_test_expression_syntax(PG_FUNCTION_ARGS)
{
	const GqlQuery *query = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	StringInfoData shape;

	VERIFY(list_length(query->projections) == 1);
	initStringInfo(&shape);
	append_expression_reference(&shape, linitial(query->projections));
	if (PG_NARGS() > 1 && PG_GETARG_BOOL(1))
	{
		const GqlExpr *projection = linitial(query->projections);

		VERIFY(projection->alias);
		appendStringInfo(&shape, " AS %s", projection->alias);
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(shape.data, shape.len));
}

PG_FUNCTION_INFO_V1(pg_gql_test_sort_syntax);

Datum
pg_gql_test_sort_syntax(PG_FUNCTION_ARGS)
{
	const GqlQuery *query = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	const GqlPageClause *page = &query->result_page;
	ListCell   *cell;
	StringInfoData shape;

	VERIFY(page->order_by && !page->next && !page->offset && !page->limit);
	initStringInfo(&shape);
	if (PG_NARGS() > 1 && PG_GETARG_BOOL(1))
	{
		const GqlExpr *projection;

		VERIFY(list_length(query->projections) == 1);
		projection = linitial(query->projections);
		VERIFY(projection->alias);
		append_expression_reference(&shape, projection);
		appendStringInfo(&shape, " AS %s ORDER ", projection->alias);
	}
	foreach(cell, page->order_by)
	{
		const GqlOrderKey *key = lfirst(cell);

		VERIFY(key->expr && key->expr->kind == GQL_EXPR_VARIABLE && key->expr->variable);
		if (cell != list_head(page->order_by))
			appendStringInfoChar(&shape, ',');
		appendStringInfo(&shape, "%s:%s", key->expr->variable,
						 key->descending ? "DESC" : "ASC");
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(shape.data, shape.len));
}

/* §14.9. A single physical sort can represent many empty statements.
 * Count their declared result sites, never their output rows. */
static void
check_page_results(const GqlPageClause *page, int stages, int count)
{
	int			total = 0;
	GqlWorkingTypes input = gql_unit_working_types();

	for (; page; page = page->next)
	{
		VERIFY(!gql_page_site(&input, page, PG_INT32_MIN).input.table);
		VERIFY(!gql_page_site(&input, page, -1).output.table);
		VERIFY(!gql_page_site(&input, page, page->statements).input.table);
		VERIFY(!gql_page_site(&input, page, PG_INT32_MAX).output.table);
		VERIFY(!gql_page_result_at(page, PG_INT32_MIN));
		VERIFY(!gql_page_result_at(page, -1));
		VERIFY(!gql_page_result_at(page, page->statements));
		VERIFY(!gql_page_result_at(page, PG_INT32_MAX));
		for (int i = 0; i < page->statements; i++)
		{
			GqlStatementTypes site = gql_page_site(&input, page, i);

			VERIFY(gql_omitted_type(gql_page_result_at(page, i)));
			VERIFY(site.result == page->result);
			{
				GqlPageInputs clauses = gql_page_inputs(&site, page);

				VERIFY(clauses.order_by == (page->order_by ? &site.input : NULL));
				VERIFY(clauses.offset == (page->offset ? &site.input : NULL));
				VERIFY(clauses.limit == (page->limit ? &site.input : NULL));
			}
			VERIFY(site.input.table == input.table && site.output.table == input.table);
			VERIFY(site.input.record == input.record && site.output.record == input.record);
			VERIFY(site.input.ordered == (total > 0 || i > 0));
			VERIFY(site.output.ordered);
		}
		VERIFY(input.ordered == (total > 0));
		if (page->statements)
			input = gql_page_site(&input, page, page->statements - 1).output;
		total += page->statements;
		stages--;
	}
	VERIFY(stages == 0 && total == count);
}

/* Inspect key types before SQL renaming or final projection can hide them. */
PG_FUNCTION_INFO_V1(pg_gql_test_order_keys);

Datum
pg_gql_test_order_keys(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlQuery   *query;
	GqlQueryPlan *plan;
	const GqlPageClause *page;
	const GqlOrderKey *a;
	const GqlOrderKey *b;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	{
		GqlQuery	request = {.working_graph.auth_role = 1};
		GqlExpr		value = {.kind = GQL_EXPR_PROPERTY};
		GqlExpr		key = {.kind = GQL_EXPR_COMPOUND};

		GqlExpr		group = {.kind = GQL_EXPR_PROPERTY, .variable = "input"};
		List	   *keys = list_make1(&key);

		VERIFY(gql_grouping_name(&group) == NULL);
		group.kind = GQL_EXPR_VARIABLE;
		VERIFY(gql_grouping_name(&group) == group.variable);
		group.alias = "output";
		VERIFY(gql_grouping_name(&group) == group.alias);
		group.kind = GQL_EXPR_COMPOUND;
		VERIFY(gql_grouping_name(&group) == group.alias);
		for (unsigned mask = 0; mask < 256; mask++)
		{
			GqlQuery	q = {0};

			q.distinct = mask & 1;
			q.grouping = mask & 2 ? GQL_GROUP_EXPLICIT : GQL_GROUP_NONE;
			q.result_page.order_by = mask & 4 ? keys : NIL;
			q.working_graph.auth_role = mask & 8;
			q.is_select = mask & 16;
			q.quantified = mask & 32;
			q.has_path_selection = mask & 64;
			q.mutation = mask & 128 ? GQL_MUTATION_INSERT : GQL_MUTATION_NONE;
			VERIFY(gql_amend_distinct_groups(&q) == (mask == 15));
		}
		list_free(keys);
		VERIFY(!gql_observable_sort_key(&key, false) && gql_observable_sort_key(&key, true));
		key.kind = GQL_EXPR_AGGREGATE;
		key.deferred_sort_key = true;
		VERIFY(gql_observable_sort_key(&key, false) && !gql_independent_sort_aggregate(&request, &key));
		key.operand = &value;
		VERIFY(gql_independent_sort_aggregate(&request, &key));
		request.distinct = true;
		VERIFY(!gql_independent_sort_aggregate(&request, &key));
		VERIFY(gql_terminal_sort_aggregate(&request, &key));
		request.distinct = false;
		key.kind = GQL_EXPR_VARIABLE;
		VERIFY(!gql_independent_sort_aggregate(&request, &key));
	}
	VERIFY(gql_merge_sort_family(0, GQL_TYPED_STRING) == GQL_TYPED_STRING);
	VERIFY(gql_merge_sort_family(GQL_TYPED_BOOL, 0) == GQL_TYPED_BOOL);
	VERIFY(gql_merge_sort_family(GQL_TYPED_FLOAT, GQL_TYPED_DEC) == GQL_TYPED_DEC);
	VERIFY(gql_merge_sort_family(GQL_TYPED_DEC, GQL_TYPED_FLOAT) == GQL_TYPED_DEC);
	VERIFY(gql_merge_sort_family(GQL_TYPED_STRING, GQL_TYPED_BOOL) == GQL_TYPED_ANY);
	VERIFY(gql_merge_sort_family(GQL_TYPED_ANY, GQL_TYPED_FLOAT) == GQL_TYPED_ANY);
	VERIFY(gql_sort_slot(0, 0, true) == 1 && gql_sort_slot(0, 0, false) == -1);
	VERIFY(gql_sort_slot(5, 7, true) == 13 && gql_sort_slot(5, 7, false) == -13);
	VERIFY(gql_sort_slot(INT32_MAX - 1, 0, false) == -INT32_MAX);
	VERIFY(!gql_sort_slot(-1, 0, true) && !gql_sort_slot(0, -1, false));
	VERIFY(!gql_sort_slot(INT32_MAX, 0, false) && !gql_sort_slot(1, INT32_MAX - 1, true));
	query = parse_test_request("RETURN 1 AS i, TRUE AS b NEXT ORDER BY b DESCENDING,i "
							"OFFSET 1 LIMIT 2 ORDER BY i ASC NULLS FIRST RETURN i,b");
	plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan && query->input_layout && query->input_layout->count == 2);
	VERIFY(!gql_has_page(&query->initial_page) && !gql_has_page(&query->result_page));
	page = &query->input_page;
	check_page_results(page, 2, 2);
	check_page_results(&query->initial_page, 1, 0);
	check_page_results(&query->result_page, 1, 0);
	VERIFY(page->offset && page->offset->literal == 1 && page->limit && page->limit->literal == 2);
	VERIFY(list_length(page->order_by) == 2 && page->next && !page->next->next);
	a = linitial(page->order_by);
	b = lsecond(page->order_by);
	VERIFY(a->descending && a->nulls_first && !b->descending && !b->nulls_first);
	VERIFY(a->expr->source_column == 2 && b->expr->source_column == 1);
	VERIFY(a->expr->select_input_owner == query && b->expr->select_input_owner == query);
	VERIFY(a->expr->type == query->input_layout->columns[0].field->type);
	VERIFY(b->expr->type == query->input_layout->columns[1].field->type);
	page = page->next;
	VERIFY(list_length(page->order_by) == 1 && !page->offset && !page->limit);
	a = linitial(page->order_by);
	VERIFY(!a->descending && a->nulls_first && a->expr->source_column == 1);
	VERIFY(a->expr->select_input_owner == query && a->expr->type == b->expr->type);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* Check the planner's actual field lookup order and producer identity.
 * Projecting the same fields again must not mutate or alias the input. */
PG_FUNCTION_INFO_V1(pg_gql_test_binding_layout);

Datum
pg_gql_test_binding_layout(PG_FUNCTION_ARGS)
{
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	bool		rename = PG_GETARG_BOOL(0);
	GqlQuery   *query;
	GqlQuery   *yield;
	const GqlBindingLayout *src;
	const GqlBindingLayout *dst;

	check_record_columns();
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = parse_test_request(rename ?
							"RETURN 3 AS z, TRUE AS a ORDER BY z NEXT YIELD a AS y, z AS b RETURN *" :
							"RETURN 3 AS z, TRUE AS a ORDER BY z NEXT YIELD z, a RETURN *");
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	yield = query->select_input;
	VERIFY(yield && yield->yield_projection);
	src = yield->input_layout;
	dst = query->input_layout;
	VERIFY(src && dst && src != dst && src->count == 2 && dst->count == 2);
	VERIFY(src->producer == yield->select_input && dst->producer == yield);
	VERIFY(src->producer != dst->producer && src->producer->result_page.order_by != NIL);
	for (int i = 0; i < 2; i++)
	{
		const GqlBindingColumn *before = &src->columns[i];
		const GqlBindingColumn *after = &dst->columns[i];

		VERIFY(before->ordinal == 2 - i && after->ordinal == 2 - i);
		VERIFY(before->field == list_nth(src->producer->projections, 1 - i));
		VERIFY(after->field == list_nth(dst->producer->projections, 1 - i));
		VERIFY(before->field != after->field);
		VERIFY(strcmp(before->field->alias, i ? "z" : "a") == 0);
		VERIFY(strcmp(after->field->alias, rename ? (i ? "y" : "b") : (i ? "z" : "a")) == 0);
	}
	{
		GqlQuery provisional = *yield;
		int ordinal = 71;

		VERIFY(binding_column_order(&src->columns[0], &src->columns[1]) < 0);
		VERIFY(select_input_column(yield, "a", &ordinal) == src->columns[0].field);
		VERIFY(ordinal == 2);
		ordinal = 71;
		VERIFY(select_input_column(yield, "unselected", &ordinal) == NULL);
		VERIFY(ordinal == 71);
		provisional.input_layout = NULL;
		VERIFY(select_input_column(&provisional, "a", &ordinal) == src->columns[0].field);
		VERIFY(ordinal == 2);
		provisional.input_layout = dst;
		VERIFY(select_input_column(&provisional, "z", &ordinal) == src->columns[1].field);
		VERIFY(ordinal == 1);
		VERIFY(select_input_column(&provisional, "unselected", &ordinal) == NULL);
		VERIFY(ordinal == 1);
	}

	{
		GqlQuery empty = {0};
		GqlBindingLayout *unindexed = palloc(offsetof(GqlBindingLayout, columns) +
											src->count * sizeof(GqlBindingColumn));
		GqlBindingLayout *empty_index = palloc(offsetof(GqlBindingLayout, columns));

		fill_binding_layout(empty_index, &empty, 0);
		VERIFY(empty_index->producer == &empty && empty_index->count == 0);
		fill_binding_layout(unindexed, src->producer, src->count);
		VERIFY(unindexed->producer == src->producer && unindexed->count == src->count);
		for (int i = 0; i < unindexed->count; i++)
		{
			VERIFY(unindexed->columns[i].field == list_nth(src->producer->projections, i));
			VERIFY(unindexed->columns[i].ordinal == i + 1);
		}
	}

	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* The absence of SQL result rows cannot distinguish the empty type from
 * an empty table of a particular row type. Inspect the request annotation. */
static void
check_catalog_input(const char *source)
{
	GqlRootInput root = gql_root_input();
	GqlCatalogRequest request = gql_parse_catalog_request(source, &root);
	const GqlValueType *record = request.statement.input.record;
	const GqlValueType *table = request.statement.input.table;

	VERIFY(!root.record && list_length(root.rows) == 1 && linitial(root.rows) == root.record);
	VERIFY(root.types.record == record && root.types.table == table);
	VERIFY(record->family == GQL_TYPED_RECORD && !record->nullable && !record->open && !record->fields);
	VERIFY(table->family == GQL_TYPED_TABLE && !table->nullable && !table->open && table->element == record);
	VERIFY(request.statement.output.record == record && request.statement.output.table == table);
	VERIFY(request.statement.result && gql_omitted_type(request.statement.result));
	VERIFY(request.statement.result->family == GQL_TYPED_NULL && !request.statement.result->nullable);
}

Datum
pg_gql_test_catalog_types(PG_FUNCTION_ARGS)
{
	check_catalog_input(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	PG_RETURN_BOOL(true);
}

static void
check_order(GqlValueType **expected, int n)
{
	List	   *reverse = NIL;
	List	   *sorted;
	List	   *twice;

	for (int i = n - 1; i >= 0; i--)
		reverse = lappend(reverse, expected[i]);
	reverse = lappend(reverse, expected[0]);
	sorted = gql_order_types(reverse);
	twice = gql_order_types(sorted);
	VERIFY(list_length(sorted) == n && list_length(twice) == n);
	for (int i = 0; i < n; i++)
	{
		VERIFY(!gql_type_precedence(expected[i], list_nth(sorted, i)));
		VERIFY(!gql_type_precedence(expected[i], list_nth(twice, i)));
		for (int j = 0; j < i; j++)
		{
			VERIFY(gql_type_precedence(expected[i], expected[j]) > 0);
			VERIFY(gql_type_precedence(expected[j], expected[i]) < 0);
		}
	}
}

static GqlValueType *
length_type(uint32 family, int lower, int upper)
{
	GqlValueType *type = gql_value_type(family, false);

	type->bounds = (GqlTypeBounds) {GQL_BOUND_LENGTH, lower, upper};
	return type;
}

static GqlValueType *
field_record(const char *key, GqlValueType *type)
{
	return gql_record_type(list_make1(gql_type_field(key, type)), false);
}

static void
check_references(GqlValueType *narrow, GqlValueType *wide)
{
	GqlValueType *r = field_record("x", narrow);
	GqlValueType *s = field_record("x", wide);
	GqlValueType *a = gql_reference_type(GQL_TYPED_NODE, list_make1("A"), r, NULL, NULL, false);
	GqlValueType *ab = gql_reference_type(GQL_TYPED_NODE, list_make2("B", "A"), s, NULL, NULL, false);
	GqlValueType *b = gql_reference_type(GQL_TYPED_NODE, list_make1("B"), s, NULL, NULL, false);
	GqlValueType *direct = gql_reference_type(GQL_TYPED_EDGE, list_make1("E"), s, a, ab, true);
	GqlValueType *changed_source = gql_reference_type(GQL_TYPED_EDGE, list_make1("E"), s, ab, ab, true);
	GqlValueType *changed_target = gql_reference_type(GQL_TYPED_EDGE, list_make1("E"), s, a, a, true);
	GqlValueType *reversed = gql_reference_type(GQL_TYPED_EDGE, list_make1("E"), s, ab, a, true);
	GqlValueType *edge = gql_reference_type(GQL_TYPED_EDGE, list_make1("F"), r, a, ab, false);
	GqlValueType *other = gql_reference_type(GQL_TYPED_EDGE, list_make1("F"), r, ab, a, false);
	GqlValueType *later = gql_reference_type(GQL_TYPED_EDGE, list_make1("G"), r, a, b, false);
	GqlValueType *table = gql_reference_type(GQL_TYPED_TABLE, NIL, r, NULL, NULL, false);
	GqlValueType *table2 = gql_reference_type(GQL_TYPED_TABLE, NIL, s, NULL, NULL, false);
	GqlValueType *graph = gql_graph_type(list_make2(a, ab));
	GqlValueType *graph2 = gql_graph_type(list_make3(a, ab, edge));
	GqlValueType *nodes[] = {ab, a, b, gql_value_type(GQL_TYPED_NODE, false)};
	GqlValueType *edges[] = {direct, edge, later, gql_value_type(GQL_TYPED_EDGE, false)};
	GqlValueType *common;

	check_order(nodes, lengthof(nodes));
	check_order(edges, lengthof(edges));
	VERIFY(gql_type_precedence(direct, changed_source) > 0);
	VERIFY(gql_type_precedence(direct, changed_target) < 0);
	/* Here the two endpoints give opposing orders. The source decides. */
	VERIFY(gql_type_precedence(direct, reversed) > 0);
	VERIFY(!gql_types_compatible(direct, changed_source));
	VERIFY(!gql_types_compatible(direct, changed_target));
	VERIFY(gql_type_precedence(edge, other) == 0);
	VERIFY(gql_type_precedence(table, table2) < 0);
	VERIFY(gql_type_precedence(graph, graph2) < 0);
	VERIFY(gql_type_precedence(graph, gql_graph_type(list_make3(ab, a, ab))) == 0);
	common = gql_combine_types(list_make2(edge, gql_type_variant(other, true)), GQL_COMBINE_STATIC);
	VERIFY(!common->open && common->nullable && common->source == ab);
	VERIFY(gql_combine_types(list_make2(ab, a), GQL_COMBINE_STATIC)->open);
	VERIFY(gql_combine_types(list_make2(graph, graph2), GQL_COMBINE_STATIC)->open);
	VERIFY(gql_combine_types(list_make2(table, table2), GQL_COMBINE_STATIC)->open);
	VERIFY(!gql_combine_types(list_make2(a, edge), GQL_COMBINE_STATIC));
	VERIFY(list_length(gql_combine_types(list_make2(a, edge), GQL_COMBINE_CLOSED)->members) == 2);

	{
		GqlValueType *items = gql_list_type(narrow, 3, false, false);
		GqlValueType *properties = field_record("items", items);
		GqlValueType *declared = gql_reference_type(GQL_TYPED_NODE, list_make1("Sample"),
												   properties, NULL, NULL, false);
		GqlValueType *nullable = gql_type_variant(declared, true);
		GqlValueType *changed_items = gql_list_type(gql_type_variant(narrow, true), 3, false, false);
		GqlValueType *changed = gql_reference_type(GQL_TYPED_NODE, list_make1("Sample"),
												  field_record("items", changed_items), NULL, NULL, false);

		/* Outer nullability can differ without losing the constraints.
		 * A change in the nested list element still changes the constraint. */
		common = gql_combine_types(list_make2(declared, nullable), GQL_COMBINE_STATIC);
		VERIFY(!common->open && common->nullable && common->element == properties);
		common = gql_combine_types(list_make2(nullable, declared), GQL_COMBINE_STATIC);
		VERIFY(!common->open && common->nullable && common->element == properties);
		common = gql_combine_types(list_make2(changed, nullable), GQL_COMBINE_STATIC);
		VERIFY(common->family == GQL_TYPED_NODE && common->open && common->nullable);
		VERIFY(!declared->nullable && nullable->nullable && items->element == narrow);
	}
}

static GqlValueType *
parsed_scalar_field(const char *name, bool nullable)
{
	GqlValueType *node = gql_parse_element_constraint(
		psprintf("NODE LABEL L {v %s%s}", name, nullable ? "" : " NOT NULL"));
	GqlTypeField *field;

	VERIFY(node->family == GQL_TYPED_NODE && node->element && list_length(node->element->fields) == 1);
	field = linitial(node->element->fields);
	return field->type;
}

/* §22.20 SR 5 k/l/m. The label implication takes priority over
 * an opposing property order. For incomparable labels the property
 * type decides even when the canonical label names sort oppositely. */
PG_FUNCTION_INFO_V1(pg_gql_test_nested_ref_precedence);

Datum
pg_gql_test_nested_ref_precedence(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlValueType *tight = gql_type_variant(gql_parse_element_constraint("(:Y&Z {p STRING(4) NOT NULL})"), false);
	GqlValueType *loose = gql_type_variant(gql_parse_element_constraint("(:Z {p STRING(2) NOT NULL})"), false);
	GqlValueType *other = gql_type_variant(gql_parse_element_constraint("(:A {p STRING(8) NOT NULL})"), false);
	GqlValueType *permuted = gql_type_variant(gql_parse_element_constraint("(:Z&Y {p STRING(4) NOT NULL})"), false);
	GqlValueType *bounds_first = field_record("refs", gql_list_type(other, 1, false, false));
	GqlValueType *tight_target = field_record("refs", gql_list_type(tight, 2, false, false));
	GqlValueType *loose_target = field_record("refs", gql_list_type(loose, 2, false, false));
	GqlValueType *other_target = field_record("refs", gql_list_type(other, 2, false, false));
	GqlValueType *same_target = field_record("refs", gql_list_type(permuted, 2, false, false));
	GqlValueType *expected[] = {bounds_first, tight_target, loose_target, other_target};
	List	   *ordered;

	VERIFY(gql_type_precedence(tight->element, loose->element) > 0);
	VERIFY(gql_type_precedence(tight, loose) < 0 && gql_type_precedence(loose, other) < 0);
	VERIFY(!gql_type_precedence(tight_target, same_target));
	check_order(expected, lengthof(expected));
	ordered = gql_order_types(list_make4(other_target, same_target, loose_target, tight_target));
	VERIFY(list_length(ordered) == 3);
	VERIFY(!gql_type_precedence(linitial(ordered), tight_target));
	VERIFY(lsecond(ordered) == loose_target && llast(ordered) == other_target);
	PG_RETURN_BOOL(true);
}

/* §18.9 SR 5–19. Parse both the source and a canonical declaration
 * so that erased SQL carrier differences cannot mask an invalid alias. */
PG_FUNCTION_INFO_V1(pg_gql_test_simple_types);
Datum
pg_gql_test_simple_types(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const struct
	{
		const char *source;
		int			minimum;
		int			maximum;
	} cases[] = {
		{"BOOL", -1, -1}, {"BOOLEAN", -1, -1},
		{"CHAR", 1, 1}, {"CHAR(1)", 1, 1}, {"STRING(1,1)", 1, 1},
		{"VARCHAR", 0, 131072}, {"STRING", 0, 131072},
		{"STRING(131072)", 0, 131072}, {"VARCHAR(131072)", 0, 131072},
		{"STRING(0,131072)", 0, 131072},
		{"CHAR(131072)", 131072, 131072}, {"STRING(1,131072)", 1, 131072},
		{"STRING(0,7)", 0, 7}, {"VARCHAR(7)", 0, 7},
		{"STRING(2,7)", 2, 7}, {"CHAR(7)", 7, 7}, {"STRING(7,7)", 7, 7}
	};
	GqlValueType *types[lengthof(cases)][2];
	GqlSimpleDescriptor d;

	VERIFY(!gql_simple_descriptor(NULL, &d));
	VERIFY(!gql_simple_descriptor(gql_value_type(GQL_TYPED_BYTES, false), &d));
	VERIFY(!gql_simple_descriptor(length_type(GQL_TYPED_STRING, 0, 0), &d));
	VERIFY(!gql_simple_descriptor(length_type(GQL_TYPED_STRING, -1, 1), &d));
	VERIFY(!gql_simple_descriptor(length_type(GQL_TYPED_STRING, 2, 1), &d));
	VERIFY(!gql_simple_descriptor(length_type(GQL_TYPED_STRING, 1, 131073), &d));
	for (size_t i = 0; i < lengthof(cases); i++)
		for (int n = 0; n < 2; n++)
		{
			bool		boolean = cases[i].minimum < 0;
			GqlValueType *t = parsed_scalar_field(cases[i].source, n);
			GqlValueType *again;
			const char *name;

			types[i][n] = t;
			VERIFY(gql_simple_descriptor(t, &d));
			VERIFY(d.nullable == n && d.minimum == cases[i].minimum && d.maximum == cases[i].maximum);
			VERIFY(!strcmp(d.base, boolean ? "BOOLEAN DATA" : "STRING DATA"));
			VERIFY(!strcmp(d.preferred, boolean ? "BOOLEAN" : "STRING"));
			name = boolean || (!d.minimum && d.maximum == 131072) ? d.preferred :
				psprintf("%s(%d,%d)", d.preferred, d.minimum, d.maximum);
			again = parsed_scalar_field(name, n);
			VERIFY(!gql_type_precedence(t, again) && !gql_type_precedence(again, t));
			VERIFY(gql_type_precedence(t, gql_type_variant(again, !n)) != 0);
		}
	for (size_t i = 0; i < lengthof(cases); i++)
		for (size_t j = 0; j < lengthof(cases); j++)
			for (int flags = 0; flags < 4; flags++)
			{
				GqlValueType *a = types[i][flags & 1];
				GqlValueType *b = types[j][flags >> 1];
				GqlValueType *t = gql_combine_types(list_make2(a, b), GQL_COMBINE_STATIC);
				bool		equal = cases[i].minimum == cases[j].minimum &&
					cases[i].maximum == cases[j].maximum && a->nullable == b->nullable;

				VERIFY((gql_type_precedence(a, b) == 0) == equal);
				if (a->family != b->family)
				{
					VERIFY(!t);
					continue;
				}
				VERIFY(gql_simple_descriptor(t, &d));
				VERIFY(t->family == a->family && d.nullable == (flags != 0));
				VERIFY(d.minimum == Min(cases[i].minimum, cases[j].minimum));
				VERIFY(d.maximum == Max(cases[i].maximum, cases[j].maximum));
				if (cases[i].maximum < cases[j].maximum)
					VERIFY(gql_type_precedence(a, b) < 0);
			}
	PG_RETURN_BOOL(true);
}

/* Parse again using the actual preferred name. SQL result OIDs alone
 * cannot distinguish two widths or prove normal-form idempotence. */
static void
check_numeric_names(void)
{
	static const struct
	{
		const char *source;
		const char *preferred;
		int			radix;
		int			precision;
		int			scale;
	} cases[] = {
		{"INT", "INT32", 2, 31, 0},
		{"INTEGER", "INT32", 2, 31, 0},
		{"SIGNED INTEGER", "INT32", 2, 31, 0},
		{"SMALLINT", "INT16", 2, 15, 0},
		{"SIGNED BIG INTEGER", "INT64", 2, 63, 0},
		{"INT(9)", "INT32", 2, 31, 0},
		{"INT(10)", "INT64", 2, 63, 0},
		{"INTEGER(38)", "INT128", 2, 127, 0},
		{"SIGNED INTEGER(255)", "INT256", 2, 255, 0},
		{"UINT(9)", "UINT32", 2, 32, 0},
		{"UNSIGNED INTEGER(10)", "UINT(18)", 2, 63, 0},
		{"UINT(256)", "UINT256", 2, 256, 0},
		{"DEC(9)", "DECIMAL(9,0)", 10, 9, 0},
		{"DEC(9,3)", "DECIMAL(9,3)", 10, 9, 3},
		{"FLOAT", "FLOAT64", 2, 52, 10},
		{"REAL", "FLOAT32", 2, 23, 7},
		{"FLOAT(23,7)", "FLOAT32", 2, 23, 7},
		{"FLOAT(23,8)", "FLOAT64", 2, 52, 10},
		{"FLOAT(24)", "FLOAT64", 2, 52, 10},
		{"DOUBLE PRECISION", "FLOAT64", 2, 52, 10}
	};

	for (size_t i = 0; i < lengthof(cases); i++)
		for (int n = 0; n <= 1; n++)
		{
			GqlValueType *t = parsed_scalar_field(cases[i].source, n);
			GqlValueType *again;
			GqlNumericDescriptor d;

			VERIFY(gql_numeric_descriptor(t, &d));
			VERIFY(d.nullable == n && d.radix == cases[i].radix);
			VERIFY(d.precision == cases[i].precision && d.scale == cases[i].scale);
			VERIFY(!strcmp(d.preferred, cases[i].preferred));
			again = parsed_scalar_field(d.preferred, n);
			VERIFY(!gql_type_precedence(t, again) && !gql_type_precedence(again, t));
			VERIFY(gql_type_precedence(t, gql_type_variant(again, !n)) != 0);
			VERIFY(gql_numeric_descriptor(again, &d) && !strcmp(d.preferred, cases[i].preferred));
		}
}

/* §4.16.5 and §22.19. An exact result gains precision as its scale
 * grows, retaining all integral digits even at the maximum scale. */
static void
check_numeric_descriptors(void)
{
	GqlValueType *integer = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, -1, false);
	GqlValueType *regular = gql_value_type(GQL_TYPED_FLOAT, false);
	GqlValueType *wide = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *single = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 32}, -1, true);
	GqlValueType *unresolved = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, -1, false);
	GqlValueType *result;
	GqlNumericDescriptor d;
	MemoryContext scratch;
	MemoryContext old;

	VERIFY(!gql_numeric_descriptor(unresolved, &d));
	VERIFY(!gql_numeric_descriptor(gql_value_type(GQL_TYPED_BOOL, true), &d));
	VERIFY(gql_numeric_descriptor(integer, &d));
	VERIFY(strcmp(d.base, "EXACT NUMERIC DATA") == 0 && strcmp(d.preferred, "INT32") == 0);
	VERIFY(!d.nullable && d.precision == 31 && d.radix == 2 && d.scale == 0);
	VERIFY(gql_numeric_descriptor(gql_type_variant(integer, true), &d) && d.nullable);
	VERIFY(d.precision == 31 && d.scale == 0 && d.radix == 2 && !integer->nullable);
	VERIFY(gql_numeric_descriptor(single, &d) && d.nullable);
	VERIFY(d.precision == 23 && d.scale == 7 && d.radix == 2 && !strcmp(d.preferred, "FLOAT32"));
	VERIFY(gql_numeric_descriptor(regular, &d) && !d.nullable);
	VERIFY(!strcmp(d.base, "FLOAT NUMERIC DATA") && !strcmp(d.preferred, "FLOAT64"));
	VERIFY(d.precision == 52 && d.scale == 10 && d.radix == 2);
	VERIFY(!gql_type_precedence(regular, wide));
	VERIFY(gql_type_precedence(single, wide) < 0 && gql_type_precedence(integer, single) < 0);
	result = gql_union_type(list_make3(wide, single, regular));
	VERIFY(result->family == GQL_TYPED_FLOAT && gql_numeric_descriptor(result, &d));
	VERIFY(d.nullable && d.precision == 52 && d.scale == 10);
	result = gql_combine_types(list_make2(integer, single), GQL_COMBINE_STATIC);
	VERIFY(gql_numeric_descriptor(result, &d) && d.precision == 52 && d.scale == 10 && d.nullable);
	scratch = AllocSetContextCreate(CurrentMemoryContext, "decimal descriptor check", ALLOCSET_SMALL_SIZES);
	old = MemoryContextSwitchTo(scratch);
	for (int scale = 0; scale <= 16383; scale++)
	{
		GqlValueType *t = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scale, false);

		VERIFY(gql_numeric_descriptor(t, &d));
		VERIFY(d.radix == 10 && d.precision == 131072 + scale && d.scale == scale);
		VERIFY(!d.nullable && !strcmp(d.base, "EXACT NUMERIC DATA"));
		VERIFY(gql_type_precedence(integer, t) < 0 && gql_type_precedence(t, unresolved) < 0);
		for (int n = 0; n <= 1; n++)
		{
			GqlValueType *parsed = parsed_scalar_field(d.preferred, n);
			GqlValueType *original = gql_type_variant(t, n);
			GqlNumericDescriptor roundtrip;

			VERIFY(gql_numeric_descriptor(parsed, &roundtrip));
			VERIFY(!strcmp(d.preferred, roundtrip.preferred) && roundtrip.nullable == n);
			VERIFY(roundtrip.radix == 10 && roundtrip.scale == scale && roundtrip.precision == 131072 + scale);
			VERIFY(!gql_type_precedence(original, parsed) && !gql_type_precedence(parsed, original));
			VERIFY(gql_type_precedence(original, gql_type_variant(parsed, !n)) != 0);
		}
		if (scale == 0 || scale == 2 || scale == 1000 || scale == 16383)
		{
			result = gql_combine_types(list_make2(integer, t), GQL_COMBINE_STATIC);
			VERIFY(gql_numeric_descriptor(result, &d));
			VERIFY(d.precision == 131072 + scale && d.scale == scale);
			VERIFY(!gql_type_precedence(t, result));
		}
		MemoryContextReset(scratch);
	}
	MemoryContextSwitchTo(old);
	MemoryContextDelete(scratch);
}

/* Check the server list copies and the comparator used by constructors.
 * Their behavior is supplied by adapters to the WP translation unit. */
static void
check_descriptor_constructors(void)
{
	char	   *keys[] = {"A", "AA", "a"};
	GqlTypeField *items[lengthof(keys)];
	GqlValueType *unit = gql_record_type(NIL, false);
	GqlValueType *nodes[] = {NULL,
		gql_reference_type(GQL_TYPED_NODE, list_make1("A"), unit, NULL, NULL, false),
		gql_reference_type(GQL_TYPED_NODE, list_make1("B"), unit, NULL, NULL, false)};
	List	   *elements = list_make3(nodes[2], nodes[1], nodes[2]);
	GqlValueType *graph = gql_graph_type(elements);

	VERIFY(!graph->open && !graph->nullable && graph->family == GQL_TYPED_GRAPH);
	VERIFY(list_length(graph->members) == 2 && linitial(graph->members) == nodes[1]);
	VERIFY(list_length(elements) == 3 && linitial(elements) == nodes[2]);
	for (int i = 0; i < lengthof(keys); i++)
		items[i] = gql_type_field(keys[i], gql_value_type(GQL_TYPED_BOOL, i != 1));
	for (int i = 0; i < lengthof(keys); i++)
		for (int j = 0; j < lengthof(keys); j++)
		{
			int			k;
			List	   *fields;
			List	   *labels;
			GqlValueType *row;
			GqlValueType *node;

			if (i == j)
				continue;
			k = 3 - i - j;
			fields = list_make3(items[i], items[j], items[k]);
			labels = list_make3(keys[i], keys[j], keys[k]);
			row = gql_record_type(fields, i > j);
			node = gql_reference_type(GQL_TYPED_NODE, labels, unit, NULL, NULL, false);
			VERIFY(row->nullable == (i > j) && !row->open && row->fields != fields);
			VERIFY(node->labels != labels && node->element == unit);
			VERIFY(linitial(fields) == items[i] && lsecond(fields) == items[j] && lthird(fields) == items[k]);
			VERIFY(linitial(labels) == keys[i] && lsecond(labels) == keys[j] && lthird(labels) == keys[k]);
			for (int n = 0; n < lengthof(keys); n++)
			{
				VERIFY(list_nth(row->fields, n) == items[n]);
				VERIFY(list_nth(node->labels, n) == keys[n]);
			}
		}
	for (int i = 0; i < lengthof(nodes); i++)
		for (int j = 0; j < lengthof(nodes); j++)
			for (int d = 0; d < 2; d++)
			{
				bool		swap = !d && i == 2 && j == 1;
				GqlValueType *edge = gql_reference_type(GQL_TYPED_EDGE, list_make1("E"),
													    unit, nodes[i], nodes[j], d);

				VERIFY(edge->directed == d && edge->element == unit && !edge->open);
				VERIFY(edge->source == nodes[swap ? j : i] && edge->target == nodes[swap ? i : j]);
			}
}

/* Enumerate closed records independently of the sorted scan. Missing
 * properties never satisfy an optional declaration. Extra properties
 * do not prevent the required subset from matching. */
static void
check_property_shapes(void)
{
	const char *keys[] = {"A", "AA", "Aa", "B", "a"};
	enum { subsets = 1 << lengthof(keys) };
	GqlValueType *t = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *nullable = gql_type_variant(t, true);
	GqlValueType *shapes[subsets][2];
	GqlValueType *nested = field_record("v", t);
	GqlValueType *inner = field_record("v", nullable);
	GqlValueType *outer = gql_type_variant(nested, true);

	for (int mask = 0; mask < subsets; mask++)
		for (int n = 0; n < 2; n++)
		{
			List	   *fields = NIL;

			for (int i = 0; i < lengthof(keys); i++)
				if (mask & (1 << i))
					fields = lcons(gql_type_field(keys[i], n ? nullable : t), fields);
			shapes[mask][n] = gql_record_type(fields, false);
		}
	for (int a = 0; a < subsets; a++)
		for (int b = 0; b < subsets; b++)
			for (int i = 0; i < 2; i++)
				for (int j = 0; j < 2; j++)
				{
					bool		want = (a & b) == a && (!a || i || !j);

					VERIFY(property_shape_matches(shapes[a][i], shapes[b][j]) == want);
				}
	VERIFY(property_shape_matches(field_record("k", outer), field_record("k", nested)));
	VERIFY(!property_shape_matches(field_record("k", nested), field_record("k", outer)));
	VERIFY(!property_shape_matches(field_record("k", outer), field_record("k", inner)));
	VERIFY(!property_shape_matches(field_record("k", inner), field_record("k", nested)));
	VERIFY(!nested->nullable && !t->nullable && outer->nullable && nullable->nullable);
}

/* Cross-check the canonical list scans against finite set membership.
 * An explicit endpoint can resolve to zero labels, whereas an omitted
 * endpoint must remain unrestricted. */
static void
check_type_labels(void)
{
	char	   *names[] = {"A", "AA", "Aa", "B", "a"};
	enum { subsets = 1 << lengthof(names) };
	List	   *labels[subsets];
	GqlEndpointType unrestricted = {0};
	GqlGraphDdl statements[GQL_DROP_SCHEMA + 1] = {0};
	bool		eligible[] = {true, false, false, false, true, false, false, true, true};

	VERIFY(lengthof(eligible) == lengthof(statements));
	for (int mask = 0; mask < subsets; mask++)
	{
		List	   *set = NIL;

		for (int i = 0; i < lengthof(names); i++)
			if (mask & (1 << i))
				set = lcons(names[i], set);
		list_sort(set, compare_type_labels);
		labels[mask] = set;
	}
	for (int i = 0; i < subsets; i++)
	{
		int			key = i & 5;
		GqlElementType node = {.labels = labels[i], .key_labels = labels[key]};
		GqlEndpointType left = {.name = "N", .labels = labels[i]};

		VERIFY(endpoint_types_overlap(&unrestricted, &left));
		VERIFY(endpoint_types_overlap(&left, &unrestricted));
		for (int j = 0; j < subsets; j++)
		{
			GqlEndpointType right = {.has_implication = true, .labels = labels[j]};

			VERIFY(same_type_labels(labels[i], labels[j]) == (i == j));
			VERIFY(contains_type_labels(labels[i], labels[j]) == ((i & j) == j));
			VERIFY(endpoint_types_overlap(&left, &right) == (i == j));
			VERIFY(node_type_matches_labels(&node, labels[j]) == (i == j || (key && key == j)));
		}
	}
	VERIFY(gql_is_open_graph_ddl_sequence(NIL));
	for (int i = 0; i < lengthof(statements); i++)
		statements[i].kind = (GqlGraphDdlKind) i;
	for (int i = 0; i < lengthof(statements); i++)
		for (int j = 0; j < lengthof(statements); j++)
			for (int k = 0; k < lengthof(statements); k++)
			{
				List	   *sequence = list_make3(&statements[i], &statements[j], &statements[k]);

				VERIFY(gql_is_open_graph_ddl_sequence(sequence) == (eligible[i] && eligible[j] && eligible[k]));
				list_free(sequence);
			}
}

/* Exercise the real list cells and bytewise comparator. More labels
 * take precedence only on strict containment. For incomparable sets
 * the record with fewer fields wins, regardless of label count. */
static void
check_descriptor_names(void)
{
	char       *names[] = {"A", "AA", "Aa", "a"};
	enum { subsets = 1 << lengthof(names) };
	GqlValueType *empty = gql_record_type(NIL, false);
	GqlValueType *one = field_record("v", gql_value_type(GQL_TYPED_BOOL, true));
	GqlValueType *rows[subsets];
	GqlValueType *left[subsets];
	GqlValueType *right[subsets];

	VERIFY(!gql_closed_field_type(NULL, "A"));
	VERIFY(!gql_closed_field_type(gql_value_type(GQL_TYPED_RECORD, false), "A"));
	for (int mask = 0; mask < subsets; mask++)
	{
		List	   *fields = NIL;
		List	   *labels = NIL;

		for (int i = 0; i < lengthof(names); i++)
			if (mask & (1 << i))
			{
				labels = lcons(names[i], labels);
				fields = lcons(gql_type_field(names[i], i & 1 ? one : empty), fields);
			}
		rows[mask] = gql_record_type(fields, false);
		left[mask] = gql_reference_type(GQL_TYPED_NODE, labels, empty, NULL, NULL, false);
		right[mask] = gql_reference_type(GQL_TYPED_NODE, labels, one, NULL, NULL, false);
		for (int i = 0; i < lengthof(names); i++)
		{
			GqlValueType *expected = mask & (1 << i) ? (i & 1 ? one : empty) : NULL;

			VERIFY(gql_closed_field_type(rows[mask], names[i]) == expected);
		}
		VERIFY(!gql_closed_field_type(rows[mask], "0"));
		VERIFY(!gql_closed_field_type(rows[mask], "Ab"));
		VERIFY(!gql_closed_field_type(rows[mask], "z"));
	}
	for (int i = 0; i < subsets; i++)
		for (int j = 0; j < subsets; j++)
		{
			bool		subset = i != j && (i & j) == i;

			VERIFY(gql_disjoint_record_types(rows[i], rows[j]) == !(i & j));
			VERIFY(subset ? gql_type_precedence(left[i], right[j]) > 0 : gql_type_precedence(left[i], right[j]) < 0);
			VERIFY(subset ? gql_type_precedence(right[j], left[i]) < 0 : gql_type_precedence(right[j], left[i]) > 0);
		}
}

/* Compare both recursive consumers of the descriptor decisions. Store
 * admission may ignore group and nullability before value checks. */
static void
check_member_decisions(void)
{
	GqlValueType *n = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, -1, false);
	GqlValueType *wide = gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, -1, false);
	GqlValueType *str = gql_value_type(GQL_TYPED_STRING, false);
	GqlValueType *u = gql_union_type(list_make3(wide, str, n));
	GqlValueType *scalars[] = {n, gql_value_type(GQL_TYPED_FLOAT, false), str};
	GqlValueType *lists[4 * lengthof(scalars)];
	uint32		families[] = {GQL_TYPED_STRING, GQL_TYPED_BYTES};

	VERIFY(gql_type_component(u, GQL_TYPED_DEC) == n);
	VERIFY(gql_type_component(u, GQL_TYPED_ANY) == u);
	VERIFY(!gql_type_component(u, GQL_TYPED_BOOL));
	VERIFY(!gql_type_component(NULL, GQL_TYPED_DEC));
	VERIFY(!gql_type_component(gql_value_type(GQL_TYPED_ANY, true), GQL_TYPED_DEC));
	for (int i = 0; i < lengthof(lists); i++)
		lists[i] = gql_list_type(gql_type_variant(scalars[i / 4], i & 2), -1, i & 1, false);
	for (int i = 0; i < lengthof(lists); i++)
		for (int j = 0; j < lengthof(lists); j++)
		{
			bool		store = (i / 4 == 2) == (j / 4 == 2);

			VERIFY(gql_types_compatible(lists[i], lists[j]) == (i == j));
			VERIFY(gql_store_candidate(lists[i], lists[j]) == store);
		}
	for (int i = 0; i < lengthof(families); i++)
	{
		uint32		family = families[i];
		GqlValueType *a = gql_value_type(family, true);
		GqlValueType *b = gql_value_type(family, false);
		GqlValueType *c = gql_value_type(family, false);
		GqlValueType *unbounded = gql_value_type(family, false);
		GqlValueType *result;

		a->bounds = (GqlTypeBounds) {GQL_BOUND_LENGTH, 3, 4};
		b->bounds = (GqlTypeBounds) {GQL_BOUND_LENGTH, 0, 2};
		c->bounds = (GqlTypeBounds) {GQL_BOUND_LENGTH, 10, 19};
		result = gql_combine_types(list_make3(c, a, b), GQL_COMBINE_STATIC);
		VERIFY(result->family == family && result->nullable);
		VERIFY(result->bounds.kind == GQL_BOUND_LENGTH);
		VERIFY(result->bounds.lower == 0 && result->bounds.upper == 19);
		result = gql_combine_types(list_make3(a, unbounded, c), GQL_COMBINE_STATIC);
		VERIFY(result->family == family && result->nullable && result->bounds.kind == GQL_BOUND_NONE);
	}
}

/* §22.19. Exercise all nullability combinations and both input orders.
 * A NULL contributes nullability alone. NOTHING contributes neither. */
static void
check_static_combinations(void)
{
	GqlValueType *empty = gql_value_type(GQL_TYPED_NULL, false);
	GqlValueType *null = gql_value_type(GQL_TYPED_NULL, true);
	GqlValueType *integer = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, -1, false);
	GqlValueType *decimal = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, 2, false);
	GqlValueType *wide = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, 16383, false);
	GqlValueType *unspecified = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, -1, true);
	GqlValueType *approx = gql_value_type(GQL_TYPED_FLOAT, false);
	GqlValueType *inputs[] = {integer, decimal, wide, approx};
	int			scales[] = {0, 2, 16383, 10};
	GqlValueType *dynamic = gql_union_type(list_make2(integer, gql_value_type(GQL_TYPED_BOOL, false)));
	GqlValueType *result;
	GqlNumericDescriptor d;

	VERIFY(!gql_type_precedence(gql_combine_types(NIL, GQL_COMBINE_STATIC), empty));
	VERIFY(!gql_type_precedence(gql_combine_types(list_make1(empty), GQL_COMBINE_STATIC), empty));
	VERIFY(!gql_type_precedence(gql_combine_types(list_make1(null), GQL_COMBINE_STATIC), null));
	VERIFY(!gql_combine_types(list_make2(integer, dynamic), GQL_COMBINE_STATIC));
	VERIFY(!gql_combine_types(list_make2(gql_value_type(GQL_TYPED_ANY, false), null), GQL_COMBINE_STATIC));
	/* A later known scale cannot replace the unspecified one.
	 * Only the unspecified descriptor contributes nullability. */
	result = gql_combine_types(list_make3(decimal, unspecified, wide), GQL_COMBINE_STATIC);
	VERIFY(result->family == GQL_TYPED_DEC && result->scale == -1 && result->nullable);
	VERIFY(!gql_type_precedence(result, gql_combine_types(list_make3(wide, unspecified, decimal),
														 GQL_COMBINE_STATIC)));
	for (size_t i = 0; i < lengthof(inputs); i++)
		for (size_t j = 0; j < lengthof(inputs); j++)
			for (int mask = 0; mask < 8; mask++)
			{
				GqlValueType *x = gql_type_variant(inputs[i], (mask & 1) != 0);
				GqlValueType *y = gql_type_variant(inputs[j], (mask & 2) != 0);
				GqlValueType *z = mask & 4 ? null : empty;
				bool		floating = i == 3 || j == 3;
				int			scale = floating ? 10 : Max(scales[i], scales[j]);

				result = gql_combine_types(list_make3(x, y, z), GQL_COMBINE_STATIC);
				VERIFY(gql_numeric_descriptor(result, &d) && d.nullable == (mask != 0));
				VERIFY(d.precision == (floating ? 52 : 131072 + scale));
				VERIFY(d.scale == scale && d.radix == (floating ? 2 : 10));
				VERIFY(!gql_type_precedence(result, gql_combine_types(list_make3(z, y, x), GQL_COMBINE_STATIC)));
			}
}

/* §22.18 SR 2 stops at static combination. A successful static
 * result agrees with the closed mode. Admission is at the current
 * family: static record/list recursion visits a dynamic child, while
 * a singleton table reference retains its declared row. */
static void
check_combination_routes(void)
{
	GqlValueType *empty = gql_value_type(GQL_TYPED_NULL, false);
	GqlValueType *null = gql_value_type(GQL_TYPED_NULL, true);
	GqlValueType *boolean = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *node = gql_value_type(GQL_TYPED_NODE, false);
	GqlValueType *edge = gql_value_type(GQL_TYPED_EDGE, false);
	GqlValueType *any = gql_value_type(GQL_TYPED_ANY, true);
	GqlValueType *property = gql_scalar_property_type();
	GqlValueType *row = field_record("v", property);
	GqlValueType *list = gql_list_type(property, 1, false, false);
	GqlValueType *table = gql_binding_table_type(row, false);
	GqlValueType *closed_node = gql_reference_type(GQL_TYPED_NODE, NIL, row, NULL, NULL, false);
	GqlValueType *blocked[] = {any, property, row, list};
	GqlValueType *admitted[] = {empty, null, boolean, node, edge, table, closed_node};
	GqlValueType *result;

	for (int i = 0; i < lengthof(blocked); i++)
	{
		List	   *input = list_make2(blocked[i], null);
		GqlValueType *closed = gql_combine_types(input, GQL_COMBINE_CLOSED);

		VERIFY(!gql_combine_types(input, GQL_COMBINE_STATIC));
		VERIFY(closed && closed->family == blocked[i]->family && closed->nullable);
	}
	for (int i = 0; i < lengthof(admitted); i++)
	{
		List	   *input = list_make3(empty, admitted[i], null);
		GqlValueType *static_type = gql_combine_types(input, GQL_COMBINE_STATIC);
		GqlValueType *closed = gql_combine_types(input, GQL_COMBINE_CLOSED);

		VERIFY(static_type && static_type->family == admitted[i]->family && static_type->nullable);
		VERIFY(closed && !gql_type_precedence(static_type, closed));
		VERIFY(static_type->open == admitted[i]->open);
	}
	VERIFY(!gql_combine_types(list_make2(node, edge), GQL_COMBINE_STATIC));
	result = gql_combine_types(list_make2(table, null), GQL_COMBINE_STATIC);
	VERIFY(result && result->element == row && gql_closed_field_type(result->element, "v") == property);
	result = gql_combine_types(list_make2(closed_node, null), GQL_COMBINE_STATIC);
	VERIFY(result && result->element == row && gql_closed_field_type(result->element, "v") == property);
}

/* §§22.18 SR 1 and 22.19 SR 1. Bind the whole input collection and
 * return the combined descriptor without modifying the caller's list.
 * FLOAT must participate even when it is neither the first nor last type. */
static void
check_combination_input(void)
{
	GqlValueType *exact = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *duplicate = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *approx = gql_value_type(GQL_TYPED_FLOAT, false);
	GqlValueType *string = gql_value_type(GQL_TYPED_STRING, false);
	GqlValueType *null = gql_value_type(GQL_TYPED_NULL, true);
	GqlValueType *nothing = gql_value_type(GQL_TYPED_NULL, false);
	GqlValueType *types[] = {exact, approx, string, null};
	GqlValueType originals[] = {*exact, *approx, *string, *null};
	const GqlCombinationMode modes[] = {GQL_COMBINE_STATIC, GQL_COMBINE_CLOSED, GQL_COMBINE_OPEN};

	VERIFY(exact != duplicate && !gql_type_precedence(exact, duplicate));
	for (size_t i = 0; i < lengthof(modes); i++)
	{
		VERIFY(!gql_type_precedence(gql_combine_types(NIL, modes[i]), nothing));
		VERIFY(!gql_type_precedence(gql_combine_types(list_make2(nothing, string), modes[i]), string));
	}
	for (int first = 0; first < 4; first++)
		for (int second = 0; second < 4; second++)
			for (int third = 0; third < 4; third++)
			{
				List	   *input;
				List	   *numbers = NIL;
				ListCell   *cell;
				GqlValueType *closed;
				GqlValueType *open;
				GqlValueType *combined;
				int			last;

				if (first == second || first == third || second == third)
					continue;
				last = 0 + 1 + 2 + 3 - first - second - third;
				input = list_make4(types[first], types[second], types[third], types[last]);
				input = lappend(input, exact);
				input = lappend(input, duplicate);
				closed = gql_combine_types(input, GQL_COMBINE_CLOSED);
				VERIFY(closed && closed->family == GQL_TYPED_ANY && !closed->open && closed->nullable);
				VERIFY(list_length(closed->members) == 2);
				VERIFY(gql_type_component(closed, GQL_TYPED_FLOAT));
				VERIFY(gql_type_component(closed, GQL_TYPED_STRING));
				open = gql_combine_types(input, GQL_COMBINE_OPEN);
				VERIFY(open && open->family == GQL_TYPED_ANY && open->open && open->nullable);
				VERIFY(!gql_combine_types(input, GQL_COMBINE_STATIC));
				foreach(cell, input)
					if (lfirst(cell) != string)
						numbers = lappend(numbers, lfirst(cell));
				combined = gql_combine_types(numbers, GQL_COMBINE_STATIC);
				VERIFY(combined && combined->family == GQL_TYPED_FLOAT && combined->nullable);
				VERIFY(list_length(input) == 6);
				VERIFY(list_nth(input, 0) == types[first] && list_nth(input, 1) == types[second]);
				VERIFY(list_nth(input, 2) == types[third] && list_nth(input, 3) == types[last]);
				VERIFY(list_nth(input, 4) == exact && list_nth(input, 5) == duplicate);
				list_free(input);
				list_free(numbers);
			}
	for (size_t i = 0; i < lengthof(types); i++)
	{
		VERIFY(!gql_type_precedence(types[i], &originals[i]));
		VERIFY(types[i]->nullable == originals[i].nullable);
	}
	VERIFY(!gql_type_precedence(duplicate, &originals[0]));
	VERIFY(!duplicate->nullable);
}

/* §18.9 SR 89 j and §22.20 SR 6. Check the actual leaves rather
 * than comparing with another instance of the same constructor.
 * Union precedence compares material variants of the children. */
static void
check_property_leaves(const GqlValueType *type, bool nullable)
{
	static const uint32 families[] = {
		GQL_TYPED_BOOL, GQL_TYPED_DEC, GQL_TYPED_FLOAT, GQL_TYPED_STRING
	};

	VERIFY(type && type->family == GQL_TYPED_ANY && !type->open && type->nullable == nullable);
	VERIFY(list_length(type->members) == lengthof(families));
	for (int i = 0; i < lengthof(families); i++)
	{
		const GqlValueType *leaf = list_nth(type->members, i);

		VERIFY(leaf->family == families[i] && leaf->nullable == nullable);
		VERIFY(!leaf->open && !leaf->members);
		if (i == 1 || i == 2)
		{
			GqlNumericDescriptor d;

			VERIFY(gql_numeric_descriptor(leaf, &d));
			VERIFY(d.radix == (i == 1 ? 10 : 2) && d.precision == (i == 1 ? 147455 : 52));
			VERIFY(d.scale == (i == 1 ? 16383 : 10));
		}
		else
		{
			GqlSimpleDescriptor d;

			VERIFY(gql_simple_descriptor(leaf, &d));
			VERIFY(d.minimum == (i == 0 ? -1 : 0) && d.maximum == (i == 0 ? -1 : 131072));
		}
	}
}

/* §22.20 SR 6. Identify each expected entry by the addresses of two
 * independent constructors, without asking the comparator for equality.
 * Include both nullabilities. Test both the static sort and the ranking
 * path for the IV011 union. The mixed sequence exercises IW021 as well. */
static void
check_returned_order(GqlValueType **types, GqlValueType **aliases, int count,
					 unsigned mask)
{
	List	   *input = NIL;
	List	   *snapshot;
	List	   *ordered;
	List	   *again;
	int			pos = 0;

	for (int i = count - 1; i >= 0; i--)
		if (mask & (1u << i))
		{
			VERIFY(types[i] != aliases[i]);
			input = lappend(input, types[i]);
			input = lappend(input, aliases[i]);
		}
	snapshot = list_copy(input);
	ordered = gql_order_types(input);
	again = gql_order_types(ordered);
	VERIFY(list_length(snapshot) == list_length(input));
	for (int i = 0; i < list_length(input); i++)
		VERIFY(list_nth(input, i) == list_nth(snapshot, i));
	for (int i = 0; i < count; i++)
		if (mask & (1u << i))
		{
			GqlValueType *item;

			VERIFY(pos < list_length(ordered) && pos < list_length(again));
			item = list_nth(ordered, pos);
			VERIFY(item == types[i] || item == aliases[i]);
			VERIFY(item->nullable == (i % 2));
			VERIFY(list_nth(again, pos) == item);
			pos++;
		}
	VERIFY(pos == list_length(ordered) && pos == list_length(again));
	list_free(snapshot);
	list_free(input);
	list_free(ordered);
	list_free(again);
}

static void
check_property_subsets(void)
{
	enum {count = 12};
	GqlValueType *types[count];
	GqlValueType *aliases[count];

	for (int n = 0; n <= 1; n++)
	{
		types[n] = gql_value_type(GQL_TYPED_BOOL, n);
		types[2 + n] = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, n);
		types[4 + n] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, GQL_MAX_EXACT_SCALE, n);
		types[6 + n] = gql_type_variant(gql_scalar_property_type(), n);
		types[8 + n] = gql_value_type(GQL_TYPED_FLOAT, n);
		types[10 + n] = gql_value_type(GQL_TYPED_STRING, n);
		aliases[n] = parsed_scalar_field("BOOLEAN", n);
		aliases[2 + n] = parsed_scalar_field("INT", n);
		aliases[4 + n] = parsed_scalar_field("DECIMAL(147455,16383)", n);
		aliases[8 + n] = parsed_scalar_field("FLOAT", n);
		aliases[10 + n] = parsed_scalar_field("STRING(0,131072)", n);
		aliases[6 + n] = gql_union_type(list_make4(aliases[10 + n], aliases[8 + n],
												  aliases[4 + n], aliases[n]));
	}
	for (unsigned mask = 0; mask < (1u << count); mask++)
		check_returned_order(types, aliases, count, mask);
}

/* Generated general decimals can have wider scales than stored values.
 * Straddle the end of the 32-bit precision range and the last finite
 * precision. No value with such a scale is materialized here. */
static void
check_generated_numeric_order(void)
{
	static const int64 scales[] = {
		0, 2, 16383, 16384, PG_INT32_MAX - 131072, PG_INT32_MAX - 131071,
		PG_INT32_MAX - 131070, PG_INT64_MAX - 131073, PG_INT64_MAX - 131072
	};
	enum {count = 2 * (lengthof(scales) + 3)};
	GqlValueType *types[count];
	GqlValueType *aliases[count];

	for (int n = 0; n <= 1; n++)
	{
		types[n] = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, n);
		types[2 + n] = gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, 0, n);
		types[count - 2 + n] = gql_value_type(GQL_TYPED_FLOAT, n);
		aliases[n] = parsed_scalar_field("INT", n);
		aliases[2 + n] = parsed_scalar_field("INT64", n);
		aliases[count - 2 + n] = parsed_scalar_field("FLOAT", n);
		for (size_t i = 0; i < lengthof(scales); i++)
		{
			int			pos = 4 + 2 * i + n;
			GqlNumericDescriptor d;

			types[pos] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scales[i], n);
			aliases[pos] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scales[i], n);
			VERIFY(gql_numeric_descriptor(types[pos], &d));
			VERIFY(d.precision == scales[i] + 131072 && d.scale == scales[i]);
		}
	}
	for (int i = 0; i < count; i++)
		check_returned_order(types, aliases, count, ~0u << i);
}

/* §24.2 item 3 with one material default descriptor for each base.
 * Test only this subset, including the canonical-only production path. */
static void
check_minimum_material_order(GqlValueType *const *types)
{
	enum {count = 4, sequences = count * count * count * count};
	GqlValueType *minimum[count] = {types[0], types[1], types[4], types[5]};
	GqlValueType duplicates[count];

	for (int i = 0; i < count; i++)
	{
		duplicates[i] = *minimum[i];
		VERIFY(!minimum[i]->nullable && !minimum[i]->open);
		for (int j = i + 1; j < count; j++)
		{
			VERIFY(gql_type_precedence(minimum[i], minimum[j]) < 0);
			VERIFY(gql_type_precedence(minimum[j], minimum[i]) > 0);
		}
	}
	VERIFY(gql_order_types(NIL) == NIL);
	for (int sample = 0; sample < sequences; sample++)
	{
		List	   *input = NIL;
		List	   *ordered;
		List	   *repeated;
		int			code = sample;
		unsigned	mask = 0;
		int			kept = 0;

		for (int i = 0; i < count; i++)
		{
			int			pick = code % count;

			input = lappend(input, minimum[pick]);
			mask |= 1u << pick;
			code /= count;
		}
		input = lappend(input, &duplicates[sample % count]);
		ordered = gql_order_types(input);
		repeated = gql_order_types(ordered);
		for (int i = 0; i < count; i++)
			if (mask & (1u << i))
			{
				VERIFY(kept < list_length(ordered) && kept < list_length(repeated));
				VERIFY(!gql_type_precedence(list_nth(ordered, kept), minimum[i]));
				VERIFY(list_nth(ordered, kept) == list_nth(repeated, kept));
				kept++;
			}
		VERIFY(kept == list_length(ordered) && kept == list_length(repeated));
		VERIFY(list_length(input) == count + 1);
		list_free(input);
		list_free(ordered);
		list_free(repeated);
	}
}

/* §4.12.6 and §22.20 SR 5(h),(u). The two signed carriers and
 * every general exact scale supported by storage. For a fixed material
 * value the general containing types form a suffix in scale order.
 * This tests ordering and restriction, not the scale of a generated CASE. */
PG_FUNCTION_INFO_V1(pg_gql_test_exact_order);

Datum
pg_gql_test_exact_order(PG_FUNCTION_ARGS)
{
	Datum		value = PG_GETARG_DATUM(0);
	int			first = PG_GETARG_INT32(1);
	List	   *input = NIL;
	List	   *ordered;
	List	   *subset = NIL;
	List	   *restricted;

	/* Interleave independent aliases and reverse the scale order. */
	for (int scale = GQL_MAX_EXACT_SCALE; scale >= 0; scale--)
	{
		for (int n = 1; n >= 0; n--)
		{
			GqlTypeBounds b = {GQL_BOUND_DECIMAL, scale, 131072 + scale};

			input = lappend(input, gql_numeric_type(NUMERICOID, b, scale, n));
			input = lappend(input, gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scale, n));
		}
	}
	for (int n = 1; n >= 0; n--)
	{
		input = lappend(input, gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, 0, n));
		input = lappend(input, gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, n));
	}
	ordered = gql_order_types(input);
	VERIFY(list_length(ordered) == 4 + 2 * 16384);
	VERIFY(first >= 0 && first < list_length(ordered) && first % 2 == 0);
	for (int pos = list_length(ordered) - 1; pos >= 0; pos--)
	{
		GqlValueType *t = list_nth(ordered, pos);
		GqlNumericDescriptor d;
		int			scale = pos < 4 ? 0 : pos / 2 - 2;
		int			precision = pos < 2 ? 31 : pos < 4 ? 63 : 131072 + scale;
		GqlTypeBounds b = t->bounds;
		bool		contains;

		VERIFY(gql_numeric_descriptor(t, &d));
		VERIFY(d.nullable == (pos % 2) && d.radix == (pos < 4 ? 2 : 10));
		VERIFY(d.precision == precision && d.scale == scale);
		/* Materialize the implicit precision for the membership test. */
		if (b.kind == GQL_BOUND_NONE)
			b = (GqlTypeBounds) {GQL_BOUND_DECIMAL, d.scale, d.precision};
		contains = gql_type_bounds_match(value, NUMERICOID, b);
		VERIFY(contains == (pos >= first));
		if (contains)
			subset = lappend(subset, t);
	}
	restricted = gql_order_types(subset);
	VERIFY(list_length(restricted) == list_length(ordered) - first);
	for (int pos = first; pos < list_length(ordered); pos++)
		VERIFY(list_nth(restricted, pos - first) == list_nth(ordered, pos));
	PG_RETURN_BOOL(true);
}

/* §22.20 SR 5. Compare every pair of nonempty subsets of a profile
 * vocabulary, in both nullability variants. Positions 1..4 are the
 * ordered numeric alternatives. All other material classes in each
 * set have a single representative. Compute directions from positions
 * independently of the comparator. SR 5 s iv requires union-first when
 * only BEFORE holds. The reverse under AFTER alone is our IW021 choice.
 * For two unions SR 5 t constrains both orientations. */
PG_FUNCTION_INFO_V1(pg_gql_test_precedence);

Datum
pg_gql_test_precedence(PG_FUNCTION_ARGS)
{
	GqlValueType *atoms[] = {
		gql_value_type(GQL_TYPED_BOOL, false),
		gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, false),
		gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, 0, false),
		gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, GQL_MAX_EXACT_SCALE, false),
		gql_value_type(GQL_TYPED_FLOAT, false),
		gql_value_type(GQL_TYPED_STRING, false),
		gql_value_type(GQL_TYPED_NODE, false),
		gql_value_type(GQL_TYPED_EDGE, false)
	};
	enum {sets = 1 << lengthof(atoms)};
	GqlValueType *types[sets][2];
	GqlValueType *null = gql_value_type(GQL_TYPED_NULL, true);
	GqlValueType *empty = gql_value_type(GQL_TYPED_NULL, false);
	GqlValueType *any = gql_value_type(GQL_TYPED_ANY, false);
	GqlValueType *top = gql_value_type(GQL_TYPED_ANY, true);
	List	   *input = list_make4(top, any, empty, null);
	List	   *out;
	List	   *twice;
	List	   *snapshot;

	if (PG_GETARG_BOOL(0))
	{
		/* The four directed edges are forced, independent of how ties
		 * are settled. Numerics give A < B < C and equal-name records
		 * give C < D < A. This probes descriptors, not GG01 syntax. */
		GqlValueType *a = gql_union_type(list_make2(atoms[1], field_record("x", atoms[4])));
		GqlValueType *b = gql_union_type(list_make2(atoms[2], atoms[0]));
		GqlValueType *c = gql_union_type(list_make2(atoms[4], field_record("x", atoms[1])));
		GqlValueType *d = gql_union_type(list_make2(atoms[0], field_record("x", atoms[2])));

		VERIFY(gql_type_precedence(a, b) < 0 && gql_type_precedence(b, c) < 0);
		VERIFY(gql_type_precedence(c, d) < 0 && gql_type_precedence(d, a) < 0);
		(void) gql_order_types(list_make4(a, b, c, d));
		PG_RETURN_BOOL(false);
	}
	check_minimum_material_order(atoms);
	check_property_subsets();
	check_generated_numeric_order();
	VERIFY(linitial(gql_order_types(list_make1(any))) == any);
	VERIFY(gql_order_types(NIL) == NIL);
	for (int mask = sets - 1; mask; mask--)
	{
		List	   *members = NIL;

		for (int bit = lengthof(atoms) - 1; bit >= 0; bit--)
			if (mask & (1 << bit))
				members = lappend(members, atoms[bit]);
		types[mask][0] = gql_union_type(members);
		types[mask][1] = gql_type_variant(types[mask][0], true);
		input = lappend(input, types[mask][1]);
		input = lappend(input, types[mask][0]);
	}
	/* A separately constructed property descriptor is a duplicate. */
	input = lappend(input, gql_scalar_property_type());
	snapshot = list_copy(input);
	out = gql_order_types(input);
	twice = gql_order_types(out);
	VERIFY(list_length(input) == 2 * (sets - 1) + 5 && linitial(input) == top);
	for (int i = 0; i < list_length(input); i++)
		VERIFY(list_nth(input, i) == list_nth(snapshot, i));
	VERIFY(list_length(out) == list_length(input) - 1 && list_length(twice) == list_length(out));
	VERIFY(linitial(out) == null && lsecond(out) == empty);
	VERIFY(list_nth(out, list_length(out) - 2) == any && llast(out) == top);
	for (int i = 0; i < list_length(out); i++)
	{
		GqlValueType *left = list_nth(out, i);

		VERIFY(left == list_nth(twice, i));
		for (int j = i + 1; j < list_length(out); j++)
		{
			GqlValueType *right = list_nth(out, j);

			VERIFY(gql_type_precedence(left, right) < 0);
			VERIFY(gql_type_precedence(right, left) > 0);
		}
	}
	for (int x = 1; x < sets; x++)
	{
		for (int n = 0; n < 2; n++)
		{
			int			hits = 0;
			ListCell   *lc;

			foreach(lc, out)
				if (!gql_type_precedence(types[x][n], lfirst(lc)))
					hits++;
			VERIFY(hits == 1);
		}
		VERIFY(gql_type_precedence(types[x][0], types[x][1]) < 0);
		for (int y = 1; y < sets; y++)
		{
			bool		before = false;
			bool		after = false;
			bool		first = gql_type_precedence(types[x][0], types[y][0]) < 0;

			for (int i = 1; i <= 4; i++)
				for (int j = 1; j <= 4; j++)
					if ((x & (1 << i)) && (y & (1 << j)))
					{
						before |= i < j;
						after |= i > j;
					}
			if (before != after)
				VERIFY(first == before);
			if (first)
			{
				VERIFY(gql_type_precedence(types[x][0], types[y][1]) < 0);
				VERIFY(gql_type_precedence(types[x][1], types[y][1]) < 0);
			}
		}
	}
	/* Repeat the tie with other varying classes. No numeric member
	 * participates in these comparisons. Tables inherit row order. */
	{
		GqlValueType *b = atoms[0];
		GqlValueType *r = field_record("a", b);
		GqlValueType *s = field_record("b", b);
		GqlValueType *t = gql_reference_type(GQL_TYPED_TABLE, NIL, r, NULL, NULL, false);
		GqlValueType *u = gql_reference_type(GQL_TYPED_TABLE, NIL, s, NULL, NULL, false);
		GqlValueType *bs = gql_union_type(list_make2(b, atoms[5]));
		GqlValueType *by_record[] = {bs, r, gql_union_type(list_make2(b, s)), t};
		GqlValueType *by_table[] = {bs, atoms[6], t, gql_union_type(list_make2(b, u))};
		GqlValueType *shorter = length_type(GQL_TYPED_STRING, 0, 4);
		GqlValueType *longer = length_type(GQL_TYPED_STRING, 0, 8);
		GqlValueType *by_length[] = {shorter, gql_union_type(list_make2(b, longer)), r};

		check_order(by_record, lengthof(by_record));
		check_order(by_table, lengthof(by_table));
		check_order(by_length, lengthof(by_length));
	}
	PG_RETURN_BOOL(true);
}

/* §22.20 SR5l and SR5t. The four closed record descriptors accept
 * a common Boolean, node or edge. The four comparisons forced by their
 * closed field types still cannot form a consistent order. */
PG_FUNCTION_INFO_V1(pg_gql_test_common_record_cycle);

Datum
pg_gql_test_common_record_cycle(PG_FUNCTION_ARGS)
{
	uint32		family = !PG_NARGS() ? GQL_TYPED_BOOL : (PG_GETARG_BOOL(0) ? GQL_TYPED_NODE : GQL_TYPED_EDGE);
	GqlValueType *shared = gql_value_type(family, false);
	GqlValueType *small = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *medium = gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *large = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_SIGNED, 0, 128},
										 0, false);
	GqlValueType *shorter = length_type(GQL_TYPED_STRING, 0, 1);
	GqlValueType *middle = length_type(GQL_TYPED_STRING, 0, 2);
	GqlValueType *longer = length_type(GQL_TYPED_STRING, 0, 3);
	GqlValueType *a = field_record("v", gql_union_type(list_make3(shared, small, longer)));
	GqlValueType *b = field_record("v", gql_union_type(list_make2(shared, medium)));
	GqlValueType *c = field_record("v", gql_union_type(list_make3(shared, large, shorter)));
	GqlValueType *d = field_record("v", gql_union_type(list_make2(shared, middle)));
	GqlValueType *common = field_record("v", shared);
	List	   *types = list_make4(a, b, c, d);
	ListCell   *cell;
	foreach(cell, types)
	{
		const GqlValueType *candidate = lfirst(cell);

		VERIFY(!candidate->open && !candidate->nullable &&
			   gql_type_base(candidate->family) == gql_type_base(common->family));
		VERIFY(gql_store_candidate(common, candidate));
	}
	VERIFY(gql_type_precedence(a, b) < 0 && gql_type_precedence(b, c) < 0 &&
		   gql_type_precedence(c, d) < 0 && gql_type_precedence(d, a) < 0);
	(void) gql_order_types(types);
	PG_RETURN_BOOL(false);
}

Datum
pg_gql_test_type_resolution(PG_FUNCTION_ARGS)
{
	GqlValueType *nothing = gql_value_type(GQL_TYPED_NULL, false);
	GqlValueType *null = gql_value_type(GQL_TYPED_NULL, true);
	GqlValueType *integer = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *big = gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *d9 = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_DECIMAL, 1, 9}, 1, false);
	GqlValueType *d10 = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_DECIMAL, 1, 10}, 1, false);
	GqlValueType *d2 = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_DECIMAL, 2, 10}, 2, false);
	GqlValueType *approx = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *small = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 0}, 0, false);
	GqlValueType *str = length_type(GQL_TYPED_STRING, 2, 4);
	GqlValueType *text8 = length_type(GQL_TYPED_STRING, 1, 8);
	GqlValueType *bytes = length_type(GQL_TYPED_BYTES, 4, 5);
	GqlValueType *bytes3 = length_type(GQL_TYPED_BYTES, 1, 3);
	GqlValueType *any = gql_value_type(GQL_TYPED_ANY, false);
	GqlValueType *boolean = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *u = gql_union_type(list_make2(integer, str));
	GqlValueType *u2 = gql_union_type(list_make2(big, text8));
	GqlValueType *g = gql_list_type(integer, 10, true, false);
	GqlValueType *l = gql_list_type(integer, 1, false, false);
	GqlValueType *lf = gql_list_type(approx, 1, false, false);
	GqlValueType *empty = gql_list_type(nothing, 0, false, false);
	GqlValueType *ls = gql_list_type(str, -1, false, false);
	GqlValueType *r = field_record("z", integer);
	GqlValueType *rf = field_record("z", gql_type_variant(approx, true));
	GqlValueType *rs = field_record("a", str);
	GqlValueType *scalars[] = {null, nothing, boolean, d9, integer, gql_type_variant(integer, true),
		d10, d2, big, small, approx, str, text8, bytes, bytes3, any};
	GqlValueType *dates[] = {gql_value_type(GQL_TYPED_DATE, false), gql_value_type(GQL_TYPED_LOCAL_TIME, false),
		gql_value_type(GQL_TYPED_ZONED_TIME, false), gql_value_type(GQL_TYPED_LOCAL_DATETIME, false),
		gql_value_type(GQL_TYPED_ZONED_DATETIME, false), gql_value_type(GQL_TYPED_DAY_TIME, false),
		gql_value_type(GQL_TYPED_YEAR_MONTH, false)};
	GqlValueType *mixed[] = {boolean, u, big, u2, bytes, any};
	GqlValueType *lists[] = {g, empty, l, lf, ls, gql_value_type(GQL_TYPED_LIST, false)};
	GqlValueType *result;
	GqlTypeField *field;

	if (PG_GETARG_BOOL(0))
	{
		/* A proper label superset wins the first pair. Disjoint labels
		 * order the other two pairs by their property records. */
		GqlValueType *a = gql_reference_type(GQL_TYPED_NODE, list_make2("A", "B"),
											 field_record("x", approx), NULL, NULL, false);
		GqlValueType *b = gql_reference_type(GQL_TYPED_NODE, list_make1("A"),
											 field_record("x", integer), NULL, NULL, false);
		GqlValueType *c = gql_reference_type(GQL_TYPED_NODE, list_make1("C"),
											 field_record("x", big), NULL, NULL, false);

		VERIFY(gql_type_precedence(a, b) < 0 && gql_type_precedence(b, c) < 0 &&
			   gql_type_precedence(c, a) < 0);
		(void) gql_order_types(list_make3(a, b, c));
		PG_RETURN_BOOL(false);
	}
	check_count_bounds();
	check_lookup_domains();
	check_executor_domains();
	check_page_acceptance();
	check_numeric_names();
	check_numeric_descriptors();
	check_member_decisions();
	check_descriptor_names();
	check_type_labels();
	check_property_shapes();
	check_descriptor_constructors();
	check_static_combinations();
	check_combination_routes();
	check_combination_input();
	check_order(scalars, lengthof(scalars));
	check_order(dates, lengthof(dates));
	check_order(lists, lengthof(lists));
	check_order(mixed, lengthof(mixed));
	check_references(integer, big);

	VERIFY(!gql_type_precedence(gql_combine_types(NIL, GQL_COMBINE_CLOSED), nothing));
	VERIFY(!gql_type_precedence(gql_combine_types(list_make2(nothing, null), GQL_COMBINE_STATIC), null));
	VERIFY(!gql_combine_types(list_make2(integer, str), GQL_COMBINE_STATIC));
	VERIFY(!gql_combine_types(list_make1(u), GQL_COMBINE_STATIC));
	VERIFY(gql_combine_types(list_make2(str, big), GQL_COMBINE_OPEN)->open);
	VERIFY(gql_combine_types(list_make2(integer, big), GQL_COMBINE_OPEN)->family == GQL_TYPED_DEC);
	VERIFY(gql_type_precedence(u, big) < 0 && gql_type_precedence(u, u2) < 0);
	VERIFY(!gql_type_precedence(u, gql_union_type(list_make3(str, u, integer))));
	VERIFY(gql_union_type(list_make2(u, any))->open);
	VERIFY(gql_union_type(list_make2(small, approx))->family == GQL_TYPED_FLOAT);
	VERIFY(gql_union_type(list_make2(str, gql_value_type(GQL_TYPED_STRING, false)))->family == GQL_TYPED_STRING);
	VERIFY(!gql_type_precedence(gql_union_type(list_make2(l, lists[5])), lists[5]));
	result = gql_combine_types(list_make4(null, integer, approx, str), GQL_COMBINE_CLOSED);
	VERIFY(result->nullable && list_length(result->members) == 2);
	VERIFY(gql_type_component(result, GQL_TYPED_FLOAT) && !gql_type_component(result, GQL_TYPED_DEC));
	VERIFY(!gql_type_precedence(result, gql_combine_types(list_make4(str, approx, integer, null), GQL_COMBINE_CLOSED)));
	VERIFY(gql_combine_types(list_make2(d2, integer), GQL_COMBINE_STATIC)->scale == 2);
	result = gql_combine_types(list_make2(bytes, bytes3), GQL_COMBINE_STATIC);
	VERIFY(result->bounds.lower == 1 && result->bounds.upper == 5);
	VERIFY(gql_combine_types(list_make2(str, text8), GQL_COMBINE_STATIC)->bounds.upper == 8);
	VERIFY(gql_combine_types(list_make2(dates[1], dates[2]), GQL_COMBINE_STATIC)->family == GQL_TYPED_ZONED_TIME);
	VERIFY(gql_combine_types(list_make2(dates[4], dates[3]), GQL_COMBINE_STATIC)->family == GQL_TYPED_ZONED_DATETIME);
	VERIFY(!gql_combine_types(list_make2(dates[5], dates[6]), GQL_COMBINE_STATIC));
	VERIFY(gql_combine_types(list_make2(g, g), GQL_COMBINE_STATIC)->group);
	result = gql_combine_types(list_make3(g, empty, lf), GQL_COMBINE_STATIC);
	VERIFY(!result->group && result->max_items == 10 && result->element->family == GQL_TYPED_FLOAT);
	result = gql_combine_types(list_make3(empty, l, ls), GQL_COMBINE_CLOSED);
	VERIFY(list_length(result->members) == 2);
	VERIFY(!gql_type_precedence(result, gql_combine_types(list_make3(ls, l, empty), GQL_COMBINE_CLOSED)));
	VERIFY(!gql_combine_types(list_make2(r, rs), GQL_COMBINE_STATIC));
	VERIFY(gql_type_precedence(r, rf) < 0);
	result = gql_combine_types(list_make3(r, rf, rs), GQL_COMBINE_CLOSED);
	VERIFY(list_length(result->members) == 2);
	result = gql_combine_types(list_make2(r, rf), GQL_COMBINE_STATIC);
	field = linitial(result->fields);
	VERIFY(!result->nullable && field->type->nullable && field->type->family == GQL_TYPED_FLOAT);

	/* Records containing bounded and nullable unbounded lists. The union
	 * of the length ranges and each level's nullability are independent. */
	{
		GqlValueType *x = field_record("v", gql_list_type(str, 3, true, false));
		GqlValueType *y = field_record("v", gql_list_type(text8, -1, false, true));
		GqlValueType *unbounded = gql_value_type(GQL_TYPED_STRING, false);
		GqlValueType *wide = gql_record_type(list_make2(gql_type_field("v", integer),
														 gql_type_field("w", str)), false);

		result = gql_combine_types(list_make2(x, y), GQL_COMBINE_STATIC);
		VERIFY(result && !result->nullable && list_length(result->fields) == 1);
		field = linitial(result->fields);
		VERIFY(field->type->nullable && !field->type->group && field->type->max_items == -1);
		VERIFY(!field->type->element->nullable && field->type->element->bounds.lower == 1 &&
			   field->type->element->bounds.upper == 8);
		VERIFY(!gql_type_precedence(result, gql_combine_types(list_make2(y, x), GQL_COMBINE_STATIC)));
		VERIFY(!gql_combine_types(list_make2(wide, x), GQL_COMBINE_STATIC));
		VERIFY(!gql_combine_types(list_make2(x, wide), GQL_COMBINE_STATIC));
		result = gql_combine_types(list_make3(str, unbounded, text8), GQL_COMBINE_STATIC);
		VERIFY(result && result->bounds.kind == GQL_BOUND_NONE);
	}
	PG_RETURN_BOOL(true);
}

/* §21.4. Enumerate the host Unicode version's decimal digits independently
 * of the GQL scanner. The SQL test feeds every ten-character run back into
 * the public request path and verifies its numeric value. */
PG_FUNCTION_INFO_V1(pg_gql_test_decimal_digits);

Datum
pg_gql_test_decimal_digits(PG_FUNCTION_ARGS pg_attribute_unused())
{
	StringInfoData result;

	if (GetDatabaseEncoding() != PG_UTF8)
		elog(ERROR, "GQL digit corpus requires UTF8");
	initStringInfo(&result);
	for (pg_wchar cp = 0; cp <= 0x10ffff; cp++)
	{
		if (unicode_category(cp) == PG_U_DECIMAL_NUMBER)
		{
			unsigned char utf8[4];

			unicode_to_utf8(cp, utf8);
			appendBinaryStringInfo(&result, (char *) utf8, pg_utf_mblen(utf8));
		}
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(result.data, result.len));
}

/* §22.19. Exercise the server's actual OIDs, including missing inputs,
 * ambiguous carriers and a valid but unrelated PostgreSQL type. */
static void
check_scalar_carriers(void)
{
	static const struct
	{
		Oid			oid;
		uint32		family;
	} cases[] = {
		{InvalidOid, 0}, {BOOLOID, GQL_TYPED_BOOL}, {TEXTOID, GQL_TYPED_STRING},
		{BYTEAOID, GQL_TYPED_BYTES}, {DATEOID, GQL_TYPED_DATE},
		{INT4OID, GQL_TYPED_DEC}, {INT8OID, GQL_TYPED_DEC}, {NUMERICOID, GQL_TYPED_DEC},
		{FLOAT8OID, GQL_TYPED_FLOAT}, {TIMEOID, GQL_TYPED_LOCAL_TIME},
		{TIMETZOID, GQL_TYPED_ZONED_TIME}, {TIMESTAMPOID, GQL_TYPED_LOCAL_DATETIME},
		{TIMESTAMPTZOID, GQL_TYPED_ZONED_DATETIME}, {INTERVALOID, 0}, {JSONBOID, 0}, {OIDOID, 0}
	};
	static const struct
	{
		Oid			a;
		Oid			b;
		Oid			combined;
	} pairs[] = {
		{INT4OID, INT8OID, NUMERICOID}, {INT4OID, NUMERICOID, NUMERICOID},
		{INT8OID, NUMERICOID, NUMERICOID}, {INT4OID, FLOAT8OID, FLOAT8OID},
		{INT8OID, FLOAT8OID, FLOAT8OID}, {NUMERICOID, FLOAT8OID, FLOAT8OID},
		{TIMEOID, TIMETZOID, TIMETZOID}, {TIMESTAMPOID, TIMESTAMPTZOID, TIMESTAMPTZOID}
	};

	for (int i = 0; i < lengthof(cases); i++)
	{
		Oid			a = cases[i].oid;

		VERIFY(gql_carrier_family(a) == cases[i].family);
		for (int j = 0; j < lengthof(cases); j++)
		{
			Oid			b = cases[j].oid;
			Oid			expected = !a ? b : (!b || a == b) ? a : JSONBOID;

			for (int k = 0; k < lengthof(pairs); k++)
				if ((a == pairs[k].a && b == pairs[k].b) || (a == pairs[k].b && b == pairs[k].a))
					expected = pairs[k].combined;
			VERIFY(gql_combined_carrier(a, b) == expected);
		}
	}
	VERIFY(gql_common_family(GQL_TYPED_INT, GQL_TYPED_INT) == GQL_TYPED_DEC);
	VERIFY(gql_common_family(GQL_TYPED_INT, GQL_TYPED_FLOAT) == GQL_TYPED_FLOAT);
	VERIFY(!gql_common_family(GQL_TYPED_LOCAL_TIME | GQL_TYPED_ZONED_TIME, 0));
	VERIFY(!gql_common_family(GQL_TYPED_LOCAL_DATETIME, GQL_TYPED_LOCAL_DATETIME | GQL_TYPED_ZONED_DATETIME));
}

/* §§4.12 and 18.9. Test the partition of actual family bits and the
 * predicate compiler's view of both variants of each reference. */
/* §22.20 IW021. Inter-family order is independent of nullability
 * and grouping under the same primary base. INT and DEC share rank 2
 * and are compared by dimensions, so exercise that position twice. */
static void
check_family_ranks(void)
{
	static const uint32 families[] = {
		GQL_TYPED_NULL, GQL_TYPED_BOOL, GQL_TYPED_DEC, GQL_TYPED_FLOAT,
		GQL_TYPED_STRING, GQL_TYPED_BYTES, GQL_TYPED_DATE, GQL_TYPED_LOCAL_TIME,
		GQL_TYPED_ZONED_TIME, GQL_TYPED_LOCAL_DATETIME, GQL_TYPED_ZONED_DATETIME,
		GQL_TYPED_DAY_TIME, GQL_TYPED_YEAR_MONTH, GQL_TYPED_PATH, GQL_TYPED_LIST,
		GQL_TYPED_RECORD, GQL_TYPED_NODE, GQL_TYPED_EDGE, GQL_TYPED_TABLE,
		GQL_TYPED_GRAPH, GQL_TYPED_ANY
	};

	for (int variant = 0; variant < 2; variant++)
	{
		GqlValueType *types[lengthof(families)][2];

		for (int i = 0; i < lengthof(families); i++)
		{
			uint32		family = i == 2 && variant ? GQL_TYPED_INT : families[i];

			for (int n = 0; n < 2; n++)
				types[i][n] = gql_value_type(family, n);
		}
		for (int i = 0; i < lengthof(families); i++)
			for (int j = i + 1; j < lengthof(families); j++)
				for (int a = 0; a < 2; a++)
					for (int b = 0; b < 2; b++)
					{
						VERIFY(gql_type_precedence(types[i][a], types[j][b]) < 0);
						VERIFY(gql_type_precedence(types[j][b], types[i][a]) > 0);
					}
	}
}

/* The root and direct alternatives share a NULL flag. A record field or
 * list element may itself be an immutable closed union with another flag. */
static void
check_nested_union_variants(void)
{
	for (int mask = 0; mask < 8; mask++)
	{
		GqlValueType *inner = gql_union_type(list_make2(
			gql_value_type(GQL_TYPED_BOOL, (mask & 1) != 0),
			gql_value_type(GQL_TYPED_STRING, (mask & 2) != 0)));
		GqlValueType *list = gql_list_type(inner, 3, false, (mask & 4) != 0);
		GqlValueType *row = gql_record_type(list_make2(gql_type_field("a", inner),
													 gql_type_field("b", list)), false);
		GqlValueType *table = gql_binding_table_type(row, false);
		GqlValueType *source = gql_union_type(list_make3(list, row, table));
		bool		inner_null = inner->nullable;
		bool		source_null = source->nullable;
		List	   *original = source->members;

		VERIFY(inner_null == ((mask & 3) != 0));
		VERIFY(!source->open && list_length(original) == 3);
		for (int n = 0; n < 2; n++)
		{
			GqlValueType *result = gql_type_variant(source, n);

			VERIFY((source == result) == (source_null == n));
			VERIFY(result->nullable == n && list_length(result->members) == 3);
			for (int j = 0; j < 3; j++)
			{
				GqlValueType *before = list_nth(original, j);
				GqlValueType *after = list_nth(result->members, j);

				VERIFY(before->family == after->family);
				VERIFY(before->nullable == source_null && after->nullable == n);
				VERIFY(after->element == before->element && after->fields == before->fields);
				VERIFY(after->max_items == before->max_items);
				VERIFY(gql_type_precedence(before, gql_type_variant(after, source_null)) == 0);
			}
			VERIFY(list->element == inner && table->element == row);
			VERIFY(gql_closed_field_type(row, "a") == inner);
			VERIFY(gql_closed_field_type(row, "b") == list);
			VERIFY(inner->nullable == inner_null && source->members == original);
			for (int j = 0; j < list_length(inner->members); j++)
				VERIFY(((const GqlValueType *) list_nth(inner->members, j))->nullable == inner_null);
		}
	}
}

/* Verify the published byte layout across both reference kinds and
 * the numerical order when an ID crosses a byte boundary. */
static void
check_element_reference_wire(void)
{
	const uint8 bytes[GQL_REFERENCE_BYTES] = {
		GQL_REQUEST_EDGE, 0x01, 0x02, 0x03, 0x04, 0x80, 0x81, 0x82, 0x83,
		0x04, 0x05, 0x06, 0x07, 0x80, 0x09, 0x0a, 0x0b,
		0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x00, 0xff,
		0xff, 0xee, 0xdd, 0xcc, 0xbb, 0xaa, 0x99, 0x88,
		0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11, 0x00
	};
	GqlElementReference ref = {.system = UINT64CONST(0x0102030480818283),
		.database = 0x04050607u, .graph = 0x80090a0bu,
		.id = INT64CONST(0x00010203040500ff)};
	GqlElementReference decoded;

	memcpy(ref.incarnation.data, bytes + 25, UUID_LEN);
	for (int node = 0; node < 2; node++)
	{
		bytea *lo;
		bytea *hi;

		ref.node = node != 0;
		lo = gql_pack_element_reference(&ref);
		VERIFY(VARSIZE_ANY_EXHDR(lo) == GQL_REFERENCE_BYTES);
		VERIFY((uint8) *VARDATA_ANY(lo) == (node ? GQL_REQUEST_NODE : GQL_REQUEST_EDGE));
		VERIFY(memcmp(VARDATA_ANY(lo) + 1, bytes + 1, GQL_REFERENCE_BYTES - 1) == 0);
		VERIFY(gql_element_reference_view(lo, &decoded));
		VERIFY(decoded.system == ref.system && decoded.database == ref.database && decoded.graph == ref.graph);
		VERIFY(decoded.id == ref.id && decoded.node == ref.node);
		VERIFY(memcmp(decoded.incarnation.data, ref.incarnation.data, UUID_LEN) == 0);
		ref.id++;
		hi = gql_pack_element_reference(&ref);
		VERIFY(gql_compare_element_references(lo, hi) < 0);
		VERIFY(gql_compare_element_references(hi, lo) > 0);
		VERIFY(gql_compare_element_references(lo, lo) == 0);
		ref.id--;
		pfree(lo);
		pfree(hi);
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_type_bases);

Datum
pg_gql_test_type_bases(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const struct
	{
		uint32		family;
		const char *name;
		const char *object;
		const char *preferred;
	} refs[] = {
		{GQL_TYPED_NODE, "NODE REFERENCE", "NODE DATA", "NODE"},
		{GQL_TYPED_EDGE, "EDGE REFERENCE", "EDGE DATA", "EDGE"},
		{GQL_TYPED_GRAPH, "GRAPH REFERENCE", "GRAPH DATA", "GRAPH"},
		{GQL_TYPED_TABLE, "BINDING TABLE REFERENCE", "BINDING TABLE DATA", "BINDING TABLE"}
	};
	const GqlTypeBase *dynamic = gql_type_base(GQL_TYPED_ANY);
	GqlValueType *property = gql_scalar_property_type();
	GqlValueType *material = gql_type_variant(property, false);
	GqlNumericDescriptor exact;
	GqlValueType *components[4];
	GqlValueType *n = gql_value_type(GQL_TYPED_NODE, true);
	GqlValueType *e = gql_value_type(GQL_TYPED_EDGE, false);
	GqlValueType *closed = gql_reference_type(GQL_TYPED_NODE, list_make1("Label"),
											  gql_record_type(NIL, false), NULL, NULL, false);
	uint32		property_mask = GQL_TYPED_BOOL | GQL_TYPED_DEC | GQL_TYPED_FLOAT | GQL_TYPED_STRING;
	uint32		all = 0;

	check_element_reference_wire();
	check_scalar_carriers();
	check_family_ranks();
	check_nested_union_variants();
	VERIFY(dynamic->kind == GQL_DYNAMIC_TYPE && !strcmp(dynamic->name, "ANY DATA"));
	VERIFY(!strcmp(dynamic->preferred, "ANY") && dynamic->families == GQL_TYPED_ANY);
	for (uint32 f = 1; f <= GQL_TYPED_YEAR_MONTH; f <<= 1)
	{
		const GqlTypeBase *base = gql_type_base(f);
		GqlValueType *a = gql_value_type(f, false);
		GqlValueType *b = gql_type_variant(a, true);
		bool		reference = (f & (GQL_TYPED_GRAPH | GQL_TYPED_TABLE | GQL_TYPED_NODE | GQL_TYPED_EDGE)) != 0;
		bool		compound = (f & (GQL_TYPED_RECORD | GQL_TYPED_PATH | GQL_TYPED_LIST)) != 0;

		VERIFY(!a->nullable && b->nullable && a->open == b->open);
		VERIFY(gql_type_base(b->family) == base && (base->families & f));
		VERIFY(!gql_type_precedence(a, gql_type_variant(b, false)));
		VERIFY(base->kind == (f == GQL_TYPED_NULL ? GQL_IMMATERIAL_TYPE :
							  compound ? GQL_CONSTRUCTED_TYPE : GQL_PREDEFINED_TYPE));
		VERIFY((base->object_base != NULL) == reference);
		VERIFY(strstr(base->name, reference ? " REFERENCE" : " DATA"));
		VERIFY((base->families & ~dynamic->families) == 0);
		for (uint32 other = 1; other <= GQL_TYPED_YEAR_MONTH; other <<= 1)
		{
			const GqlTypeBase *rhs = gql_type_base(other);

			VERIFY(((base->families & other) != 0) == (base == rhs));
			VERIFY((base == rhs) == (strcmp(base->name, rhs->name) == 0));
		}
		all |= f;
	}
	VERIFY(all == GQL_TYPED_ANY);
	for (int i = 0; i < lengthof(refs); i++)
	{
		const GqlTypeBase *base = gql_type_base(refs[i].family);

		VERIFY(!strcmp(base->name, refs[i].name) && !strcmp(base->object_base, refs[i].object));
		VERIFY(!strcmp(base->preferred, refs[i].preferred));
		for (int nullable = 0; nullable <= 1; nullable++)
		{
			GqlValueType *type = gql_value_type(refs[i].family, nullable);
			GqlTypeTest *test = gql_compile_type_test(type);

			VERIFY(type->open && !type->element && !type->labels && !type->members);
			VERIFY(test->not_null == !nullable && !test->limits && test->mask == refs[i].family);
			for (int j = 0; j < lengthof(refs); j++)
				for (int src_null = 0; src_null <= 1; src_null++)
				{
					GqlValueType *source = gql_value_type(refs[j].family, src_null);

					VERIFY(gql_store_candidate(source, type) == (i == j));
					VERIFY(gql_types_compatible(source, type) == (i == j && src_null == nullable));
				}
		}
	}

	/* Cor.1 SR89d applies only with the corresponding open member. */
	VERIFY(!gql_type_precedence(gql_union_type(list_make2(closed, n)), n));
	VERIFY(list_length(gql_union_type(list_make2(closed, e))->members) == 2);
	VERIFY(gql_compile_type_test(closed)->limits != NIL);
	VERIFY(property->family == GQL_TYPED_ANY && !property->open && property->nullable);
	VERIFY(gql_numeric_descriptor(gql_type_component(property, GQL_TYPED_DEC), &exact));
	VERIFY(exact.precision == 147455 && exact.scale == 16383 && exact.nullable);
	VERIFY(!strcmp(exact.preferred, "DECIMAL(147455,16383)"));
	VERIFY(list_length(property->members) == 4 && list_length(material->members) == 4);
	for (int i = 0; i < 4; i++)
	{
		GqlValueType *m = list_nth(material->members, i);

		components[i] = list_nth(property->members, i);
		VERIFY(m->family == components[i]->family && !m->nullable && components[i]->nullable);
		VERIFY(gql_type_base(m->family)->kind == GQL_PREDEFINED_TYPE);
		if (i)
			VERIFY(gql_type_precedence(components[i - 1], components[i]) < 0);
	}
	VERIFY(gql_compile_type_test(property)->mask == property_mask);
	VERIFY(gql_compile_type_test(material)->mask == property_mask);
	VERIFY(!gql_compile_type_test(property)->not_null && gql_compile_type_test(material)->not_null);
	VERIFY(!gql_type_precedence(property, gql_type_variant(material, true)));
	VERIFY(!gql_type_precedence(property, gql_union_type(list_make2(property, material))));
	VERIFY(!gql_type_precedence(property, gql_union_type(list_make1(property))));
	for (int i = 0; i < 4; i++)
		for (int j = 0; j < 4; j++)
			for (int k = 0; k < 4; k++)
			{
				int			last;
				GqlValueType *u;

				if (i == j || j == k || i == k)
					continue;
				last = 6 - i - j - k;
				u = gql_union_type(list_make4(components[i], components[j], components[k], components[last]));
				check_property_leaves(u, true);
				check_property_leaves(gql_type_variant(u, false), false);
				VERIFY(!gql_type_precedence(property, u));
			}
	VERIFY(!gql_type_precedence(property, gql_scalar_property_type()));
	/* RNF: permute names and normalize the child types independently.
	 * A parent's nullability must not change its fields. */
	for (int nullable = 0; nullable <= 1; nullable++)
	{
		GqlTypeField *first = gql_type_field("a", n);
		GqlTypeField *last = gql_type_field("z", parsed_scalar_field("BOOL", false));
		GqlValueType *r = gql_record_type(list_make2(last, first), nullable);
		GqlValueType *s = gql_record_type(list_make2(gql_type_field("a", gql_value_type(GQL_TYPED_NODE, true)),
													 gql_type_field("z", parsed_scalar_field("BOOLEAN", false))), nullable);
		GqlValueType *other = gql_type_variant(r, !nullable);

		VERIFY(linitial(r->fields) == first && lsecond(r->fields) == last);
		VERIFY(!gql_type_precedence(r, s) && !gql_type_precedence(r, gql_record_type(r->fields, nullable)));
		VERIFY(gql_type_precedence(r, other) && other->fields == r->fields);
		VERIFY(gql_type_precedence(r, gql_value_type(GQL_TYPED_RECORD, nullable)));
		VERIFY(first->type->nullable && !last->type->nullable);
	}
	check_record_columns();
	PG_RETURN_BOOL(true);
}

/* §20.7 SR 1 d. Compare the flat scalar plan to literal right nesting.
 * Nullable and material variants are independent of any actual SQL value. */
PG_FUNCTION_INFO_V1(pg_gql_test_coalesce_types);

Datum
pg_gql_test_coalesce_types(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlValueType *types[] = {
		gql_value_type(GQL_TYPED_NULL, true),
		gql_value_type(GQL_TYPED_BOOL, false),
		gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, 0, false),
		gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, 2, true),
		gql_value_type(GQL_TYPED_FLOAT, false),
		gql_value_type(GQL_TYPED_STRING, true),
		gql_value_type(GQL_TYPED_BOOL, true),
		gql_value_type(GQL_TYPED_STRING, false),
		gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, false),
		gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, 0, true),
		gql_scalar_property_type()
	};

	for (int i = 0; i < lengthof(types); i++)
		for (int j = 0; j < lengthof(types); j++)
			for (int k = 0; k < lengthof(types); k++)
			{
				GqlValueType *suffix;
				List	   *tail = list_make2(types[j], types[k]);
				List	   *arms = list_make3(types[i], types[j], types[k]);
				GqlValueType *pair = gql_combine_types(tail, GQL_COMBINE_CLOSED);
				GqlValueType *nested = gql_combine_types(list_make2(types[i], pair), GQL_COMBINE_CLOSED);
				GqlValueType *static_pair = gql_combine_types(tail, GQL_COMBINE_STATIC);
				GqlValueType *static_nested = static_pair ?
					gql_combine_types(list_make2(types[i], static_pair), GQL_COMBINE_STATIC) : NULL;
				GqlValueType *static_case = gql_combine_types(arms, GQL_COMBINE_STATIC);
				uint32		members = (types[i]->family | types[j]->family | types[k]->family) & ~GQL_TYPED_NULL;
				int			prefix;
				GqlValueType *flat = gql_coalesce_type(arms, &prefix, &suffix);

				/* §22.18 SR 2. On these scalar inputs, static combination
				 * succeeds exactly for a single family after numeric promotion.
				 * Check CASE and right-nested COALESCE independently. */
				VERIFY((static_case != NULL) ==
					   (members == GQL_TYPED_BOOL || members == GQL_TYPED_STRING ||
						!(members & ~(GQL_TYPED_DEC | GQL_TYPED_FLOAT))));
				VERIFY((static_case != NULL) == (flat->family != GQL_TYPED_ANY));
				VERIFY((static_nested != NULL) == (static_case != NULL));
				if (static_case)
				{
					VERIFY(!gql_type_precedence(static_case, gql_combine_types(arms, GQL_COMBINE_CLOSED)));
					VERIFY(!gql_type_precedence(static_nested, flat));
				}
				VERIFY(flat->nullable == (types[i]->nullable || types[j]->nullable || types[k]->nullable));
				VERIFY(!gql_type_precedence(flat, nested));
				VERIFY(prefix >= 0 && prefix <= 3);
				if (pair->family == GQL_TYPED_ANY)
					VERIFY(prefix >= 2);
				else if (flat->family == GQL_TYPED_ANY)
					VERIFY(prefix == 1 && suffix && !gql_type_precedence(suffix, pair));
			}
	/* The SQL result alone cannot establish the nullability of an
	 * unselected branch. Inspect the actual projected descriptors. */
	{
		GqlGraphRef working = {.auth_role = GetSessionUserId()};
		GqlQuery   *query;
		ListCell   *lc;

		VERIFY(SPI_connect() == SPI_OK_CONNECT);
		query = parse_test_request("RETURN CASE WHEN TRUE THEN 1 WHEN FALSE THEN TRUE END AS a, "
									"CASE 1 WHEN 1 THEN 1 WHEN 2 THEN TRUE ELSE NULL END AS b, "
									"CASE WHEN FALSE THEN 1 ELSE TRUE END AS c, "
									"COALESCE(UNKNOWN,1) AS d, COALESCE(UNKNOWN,1,2e0) AS e, "
									"COALESCE(UNKNOWN,'a') AS f, "
									"CASE WHEN NOT UNKNOWN IS NULL THEN UNKNOWN ELSE 'a' END AS g, "
									"COALESCE('a',UNKNOWN) AS h, "
									"COALESCE(UNKNOWN,'a','b') AS i, "
									"COALESCE('a',FALSE) AS j");
		VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
		VERIFY(list_length(query->projections) == 10);
		foreach(lc, query->projections)
		{
			const GqlExpr *expr = lfirst(lc);
			const GqlValueType *declared;
			const GqlValueType *published;
			int			index = foreach_current_index(lc);

			VERIFY(expr->compound != NULL);
			declared = expr->compound->declared_type;
			VERIFY(declared && declared->family == GQL_TYPED_ANY && !declared->open);
			VERIFY(declared->nullable == (index != 2 && index != 9));
			published = gql_closed_field_type(query->sites->composite.result->element, expr->alias);
			VERIFY(published && !gql_type_precedence(published, declared));
			if (index >= 5)
			{
				GqlValueType *expected = gql_union_type(list_make2(gql_value_type(GQL_TYPED_BOOL, declared->nullable),
																 gql_value_type(GQL_TYPED_STRING, declared->nullable)));

				VERIFY(!gql_type_precedence(declared, expected));
			}
		}
		VERIFY(SPI_finish() == SPI_OK_FINISH);
	}
	PG_RETURN_BOOL(true);
}

/* §4.12.8 case 3, §18.2 SR17 and §18.3 SR20. Class numbers are
 * independent of the ordering used by the descriptor constructors. */
static void
check_reference_compatibility(void)
{
	static const struct
	{
		int			group;
		const char *text;
	} cases[] = {
		{0, "(:A&B {i INT,s STRING})"},
		{0, "(:B&A {s STRING,i INTEGER})"},
		{1, "(:A&B {i INT NOT NULL,s STRING})"},
		{2, "(:A&B)"},
		{3, "(:A)-[:E]->(:Z)"},
		{3, "(:Z)<-[:E]-(:A)"},
		{4, "(:Z)-[:E]->(:A)"},
		{5, "(:A)~[:E]~(:Z)"},
		{5, "(:Z)~[:E]~(:A)"},
		{6, "()~[:E]~(:A)"},
		{6, "(:A)~[:E]~()"},
		{7, "(:A)~[:E]~(:A)"},
		{8, "(:A {i INT,s STRING})~[:E {v BOOL}]~(:Z)"},
		{8, "(:Z)~[:E {v BOOLEAN}]~(:A {s STRING,i INTEGER})"},
		{9, "(:A {i INT,s STRING})~[:E {v BOOL}]~(:Z {i INT})"},
		{10, "(:A {i INT,s STRING})~[:E {v BOOL NOT NULL}]~(:Z)"},
		{11, "(:A)-[:E]->()"},
		{12, "()-[:E]->(:A)"},
		{13, "(:A {x STRING})-[:E {x INT}]->(:B {x BOOL})"},
		{13, "(:B {x BOOLEAN})<-[:E {x INTEGER}]-(:A {x STRING})"},
		{14, "(:A {x BOOL})-[:E {x INT}]->(:B {x STRING})"},
		{15, "(:A {x STRING})~[:E {x INT}]~(:B {x BOOL})"},
		{15, "(:B {x BOOL})~[:E {x INT}]~(:A {x STRING})"}
	};
	GqlValueType *refs[lengthof(cases)][2];

	for (int i = 0; i < lengthof(cases); i++)
	{
		GqlValueType *ref = gql_parse_element_constraint(cases[i].text);

		if (ref->family == GQL_TYPED_EDGE)
			VERIFY(ref->source && ref->source->element && ref->target && ref->target->element);
		for (int n = 0; n < 2; n++)
			refs[i][n] = gql_type_variant(ref, n);
	}
	for (int i = 0; i < lengthof(cases); i++)
		for (int j = 0; j < lengthof(cases); j++)
			for (int n = 0; n < 2; n++)
				for (int m = 0; m < 2; m++)
				{
					bool		same = cases[i].group == cases[j].group && n == m;

					VERIFY(gql_types_compatible(refs[i][n], refs[j][m]) == same);
					VERIFY((gql_type_precedence(refs[i][n], refs[j][m]) == 0) == same);
				}
}

/* Compare declared site types before PostgreSQL's common JSONB carrier
 * hides constraints. Store candidacy is deliberately tested separately. */
PG_FUNCTION_INFO_V1(pg_gql_test_site_types);

Datum
pg_gql_test_site_types(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlValueType *b = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *s = gql_value_type(GQL_TYPED_STRING, false);
	GqlValueType *n = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, false);
	GqlValueType *f = gql_value_type(GQL_TYPED_FLOAT, false);
	GqlValueType *any = gql_value_type(GQL_TYPED_ANY, true);
	GqlValueType *r = field_record("x", n);
	GqlValueType *a = gql_reference_type(GQL_TYPED_NODE, list_make1("A"), r, NULL, NULL, false);
	GqlValueType *z = gql_reference_type(GQL_TYPED_NODE, list_make1("Z"), r, NULL, NULL, false);
	GqlValueType *e = gql_reference_type(GQL_TYPED_EDGE, NIL, r, a, z, true);
	GqlValueType *reverse = gql_reference_type(GQL_TYPED_EDGE, NIL, r, z, a, true);
	GqlValueType *u = gql_union_type(list_make3(s, n, f));
	GqlValueType *v = gql_union_type(list_make2(f, s));
	GqlValueType *w = gql_union_type(list_make3(f, s, b));
	GqlValueType *bounded = gql_list_type(NULL, 2, false, false);
	GqlValueType *explicit_any = gql_list_type(any, 2, false, false);
	GqlValueType *closed[] = {a, e, r, bounded, u, gql_graph_type(list_make2(a, z)),
		gql_binding_table_type(r, false)};
	int64		bounds[] = {-1, 0, 1, PG_INT32_MAX, PG_INT64_MAX};

	check_reference_compatibility();
	VERIFY(gql_types_compatible(gql_graph_type(list_make3(a, z, e)), gql_graph_type(list_make3(e, z, a))));
	/* Cross all four reference bases, two different constraints and
	 * the open variant with both nullabilities. Exercise static combination
	 * separately, since that operation may widen a reference. */
	{
		GqlValueType *types[] = {
			gql_value_type(GQL_TYPED_NODE, false), a, z,
			gql_value_type(GQL_TYPED_EDGE, false), e, reverse,
			gql_value_type(GQL_TYPED_GRAPH, false), gql_graph_type(list_make3(a, z, e)),
			gql_graph_type(list_make3(a, z, reverse)),
			gql_value_type(GQL_TYPED_TABLE, false), gql_binding_table_type(r, false),
			gql_binding_table_type(field_record("X", n), false)
		};

		for (int i = 0; i < lengthof(types); i++)
			for (int j = 0; j < lengthof(types); j++)
				for (int x = 0; x < 2; x++)
					for (int y = 0; y < 2; y++)
					{
						GqlValueType *left = gql_type_variant(types[i], x);
						GqlValueType *right = gql_type_variant(types[j], y);
						GqlValueType *common = gql_combine_types(list_make2(left, right), GQL_COMBINE_STATIC);

						VERIFY(gql_types_compatible(left, right) == (i == j && x == y));
						if (i / 3 != j / 3)
							VERIFY(!common);
						else
						{
							VERIFY(common && common->family == left->family && common->nullable == (x || y));
							VERIFY(common->open == (i != j || i % 3 == 0));
							if (!common->open)
								VERIFY(gql_types_compatible(common, gql_type_variant(left, x || y)));
						}
					}
	}
	for (int i = 0; i < lengthof(closed); i++)
	{
		GqlValueType *t = closed[i];
		GqlValueType *open = gql_value_type(t->family, false);
		GqlValueType *wide = gql_type_variant(open, true);
		GqlValueType *maybe = gql_type_variant(t, true);

		VERIFY(!t->open && !maybe->open && open->open && wide->open);
		VERIFY(!gql_types_compatible(t, open) && !gql_types_compatible(open, t));
		VERIFY(gql_types_compatible(t, t) && gql_types_compatible(wide, wide));
		VERIFY(!gql_types_compatible(t, maybe));
		VERIFY(gql_types_compatible(gql_type_variant(maybe, false), t));
		VERIFY(gql_union_type(list_make2(wide, t))->open);
		VERIFY(gql_union_type(list_make2(maybe, open))->nullable);
	}
	VERIFY(!gql_types_compatible(a, z) && !gql_types_compatible(e, reverse));
	VERIFY(!gql_types_compatible(e, gql_reference_type(GQL_TYPED_EDGE, NIL, r, a, z, false)));
	VERIFY(!gql_types_compatible(field_record("x", b), field_record("X", b)));
	VERIFY(!gql_types_compatible(field_record("x", b), field_record("x", gql_type_variant(b, true))));
	VERIFY(!gql_types_compatible(n, f) && gql_store_candidate(n, f) && gql_store_candidate(f, n));
	VERIFY(gql_types_compatible(u, v) && gql_types_compatible(v, u));
	VERIFY(!gql_types_compatible(u, w) && !gql_types_compatible(w, u));
	/* Check the implicit unions of open properties and dynamic
	 * arithmetic alongside an open union with the same nullability. */
	{
		GqlValueType *property = gql_scalar_property_type();
		GqlValueType *arithmetic = gql_union_type(list_make2(
			gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, GQL_MAX_EXACT_SCALE, true), f));
		GqlValueType *without_exact = gql_union_type(list_make3(b, f, s));
		const GqlValueType *unit_row = gql_root_input().types.record;

		for (int nullable = 0; nullable < 2; nullable++)
		{
			GqlValueType *property_type = gql_type_variant(property, nullable);
			GqlValueType *arithmetic_type = gql_type_variant(arithmetic, nullable);
			GqlValueType *open = gql_type_variant(any, nullable);
			GqlValueType *float_property_type = gql_type_variant(without_exact, nullable);

			VERIFY(gql_types_compatible(property_type, float_property_type));
			VERIFY(gql_types_compatible(float_property_type, property_type));
			VERIFY(!gql_types_compatible(property_type, arithmetic_type));
			VERIFY(!gql_types_compatible(arithmetic_type, property_type));
			VERIFY(gql_types_compatible(open, open));
			VERIFY(!gql_types_compatible(open, property_type) && !gql_types_compatible(property_type, open));
			VERIFY(!gql_types_compatible(open, arithmetic_type) && !gql_types_compatible(arithmetic_type, open));
			VERIFY(gql_store_candidate(unit_row, open));
			VERIFY(!gql_store_candidate(unit_row, property_type));
			VERIFY(!gql_store_candidate(unit_row, arithmetic_type));
		}
	}
	/* §4.12.8 item 4. For every nonempty subset of these seven
	 * alternatives, add STRING to keep a dynamic union. Only INT and
	 * FLOAT are mutually assignable across distinct entries. The two
	 * constrained edges have opposite endpoints. A mapping need not be
	 * injective, so collapse just the two numeric bits for the oracle. */
	{
		GqlValueType *choices[] = {n, f, b, a, z, e, reverse};
		enum { subsets = 1 << lengthof(choices) };
		GqlValueType *unions[subsets][2];
		GqlValueType *wrapped[subsets][2];

		for (int mask = 1; mask < subsets; mask++)
			for (int nullable = 0; nullable < 2; nullable++)
			{
				List	   *items = list_make1(gql_type_variant(s, nullable));

				for (int j = 0; j < lengthof(choices); j++)
					if (mask & (1 << j))
						items = lappend(items, choices[j]);
				unions[mask][nullable] = gql_union_type(items);
				VERIFY(unions[mask][nullable]->family == GQL_TYPED_ANY);
				wrapped[mask][nullable] = field_record("items",
					gql_list_type(unions[mask][nullable], -1, false, false));
			}
		for (int x = 1; x < subsets; x++)
			for (int y = 1; y < subsets; y++)
			{
				bool		same = (x & ~3) == (y & ~3) && ((x & 3) != 0) == ((y & 3) != 0);

				for (int i = 0; i < 2; i++)
					for (int j = 0; j < 2; j++)
					{
						bool		want = same && i == j;

						VERIFY(gql_types_compatible(unions[x][i], unions[y][j]) == want);
						VERIFY(gql_types_compatible(wrapped[x][i], wrapped[y][j]) == want);
					}
			}
	}
	VERIFY(gql_types_compatible(field_record("x", u), field_record("x", v)));
	VERIFY(!gql_types_compatible(field_record("x", u), field_record("x", w)));
	VERIFY(gql_store_candidate(field_record("x", u), field_record("x", v)));
	VERIFY(!gql_store_candidate(field_record("x", w), field_record("x", u)));
	VERIFY(gql_types_compatible(bounded, explicit_any) && bounded->element->nullable);
	VERIFY(gql_type_precedence(bounded, explicit_any) == 0);
	VERIFY(gql_union_type(list_make2(bounded, explicit_any))->family == GQL_TYPED_LIST);
	VERIFY(!gql_types_compatible(bounded, gql_list_type(n, 2, false, false)));
	for (int i = 0; i < lengthof(bounds); i++)
	{
		int64		x = bounds[i];

		VERIFY(gql_list_keep(2, x) == (x == 0 ? 0 : x == 1 ? 1 : 2));
		for (int j = 0; j < lengthof(bounds); j++)
		{
			int64		y = bounds[j];
			int64		m = i == 0 || j == 0 ? -1 : Max(x, y);
			GqlValueType *p = gql_list_type(n, x, false, false);
			GqlValueType *q = gql_list_type(n, y, false, true);

			VERIFY(gql_list_join_max(x, y) == m);
			VERIFY(gql_combine_types(list_make2(p, q), GQL_COMBINE_STATIC)->max_items == m);
			VERIFY(gql_list_bound_order(x, y) == (x == y ? 0 : m == x ? 1 : -1));
		}
	}
	for (int i = 0; i < 4; i++)
		VERIFY(gql_nullability_aligned(i & 1, i & 2) == (i != 1));
	PG_RETURN_BOOL(true);
}

/* §4.13.3 D1. A table object has a closed material record type,
 * including when its fields are nullable or its population is empty. */
static const GqlValueType *
checked_binding_table_row(const GqlValueType *table)
{
	const GqlTypeBase *base;

	VERIFY(table && table->family == GQL_TYPED_TABLE && !table->open && !table->nullable);
	base = gql_type_base(table->family);
	VERIFY(base->object_base && strcmp(base->object_base, "BINDING TABLE DATA") == 0);
	VERIFY(gql_material_row(table->element));
	return table->element;
}

/* Check root, materialized and correlated inputs independently of
 * output cardinality, including one MATCH containing many patterns. */
static void
check_linear_sites(const GqlQuery *query)
{
	const GqlQuerySites *sites = query->sites;
	GqlQuerySites copy;
	int			count = query->npatterns ? Max(1, query->nmatch_clauses) : 0;

	if (query->uncompacted_matches)
	{
		VERIFY(query->uncompacted_matches > count);
		count = query->uncompacted_matches;
	}

	VERIFY(sites && gql_linear_sites_match(sites));
	checked_binding_table_row(sites->composite.input.table);
	checked_binding_table_row(sites->projection.input.table);
	checked_binding_table_row(sites->projection.output.table);
	checked_binding_table_row(sites->composite.result);
	if (count)
	{
		checked_binding_table_row(sites->match.input.table);
		checked_binding_table_row(sites->match.output.table);
	}
	/* §4.8.1. The two implicit inputs lead to an explicitly
	 * declared linear input. Only the primary is unary here. */
	VERIFY(gql_same_working_sites(&sites->expression.input, &sites->composite.input));
	VERIFY(gql_same_working_sites(&sites->primary.input, &sites->expression.input));
	VERIFY(gql_same_working_sites(&sites->linear.input, &sites->expression.input));
	VERIFY(gql_same_working_sites(&sites->primary.output, &sites->linear.output));
	VERIFY(gql_returns_working_table(&sites->primary));
	VERIFY(sites->primary.result == sites->linear.result);
	VERIFY(!sites->expression.output.record && !sites->expression.output.table);
	VERIFY((sites->expression.result == sites->primary.output.table) == !query->composite_steps);
	VERIFY(sites->expression.result == sites->composite.result);
	VERIFY(!gql_omitted_type(sites->expression.result));
	VERIFY(sites->linear.input.record == sites->composite.input.record);
	VERIFY(sites->linear.input.table == sites->composite.input.table);
	VERIFY(sites->composite.output.record == sites->composite.input.record);
	VERIFY(sites->primitive.input.record == sites->projection.input.record);
	VERIFY(sites->primitive.input.table == sites->projection.input.table);
	VERIFY(sites->primitive.input.ordered == sites->projection.input.ordered);
	VERIFY(sites->primitive.output.record == sites->projection.output.record);
	VERIFY(gql_returns_working_table(&sites->primitive));
	VERIFY(sites->linear.result == sites->primitive.result);
	VERIFY(sites->linear.output.table == sites->primitive.output.table);
	VERIFY(sites->linear.output.preferred == sites->primitive.output.preferred);
	VERIFY(sites->linear.output.ordered == sites->primitive.output.ordered);
	/* §14.2 SR 10 a) builds a fresh table for set operations. */
	if (query->composite_steps)
	{
		VERIFY(sites->linear.output.table != sites->composite.result);
		VERIFY(sites->linear.output.record == sites->primitive.output.record);
	}
	else
		VERIFY(sites->linear.output.table == sites->composite.result);
	VERIFY(gql_omitted_type(sites->projection.result));
	VERIFY(!sites->return_table.ordered && !sites->return_table.has_preference);
	VERIFY(!sites->return_table.preferred);
	if (query->yield_projection)
		VERIFY(!sites->return_table.table);
	else
	{
		VERIFY(sites->return_table.table == sites->projection.output.table);
		VERIFY(sites->return_table.record == sites->projection.input.record);
		VERIFY(!sites->projection.output.ordered && sites->projection.output.has_preference);
	}
	if (query->result_page.statements)
	{
		checked_binding_table_row(sites->terminal.output.table);
		VERIFY(gql_omitted_type(sites->terminal.result));
		VERIFY(!sites->terminal.input.ordered && sites->terminal.output.ordered);
		VERIFY(sites->terminal.input.table == sites->projection.output.table);
		VERIFY(sites->terminal.output.table == sites->terminal.input.table);
		VERIFY(sites->terminal.input.preferred == sites->projection.output.preferred);
		VERIFY(sites->terminal.output.preferred == sites->terminal.input.preferred);
		VERIFY(sites->terminal.output.has_preference == sites->projection.output.has_preference);
		VERIFY(sites->terminal.output.record == sites->projection.output.record);
	}
	else
	{
		VERIFY(!sites->terminal.result && !sites->terminal.output.table);
		VERIFY(sites->primitive.result == sites->projection.output.table);
		VERIFY(!sites->primitive.output.ordered);
	}
	VERIFY(gql_returns_working_table(&sites->linear));
	VERIFY(sites->match_count == count);
	VERIFY(!gql_match_result_at(sites, PG_INT32_MIN));
	VERIFY(!gql_match_result_at(sites, -1));
	for (int i = 0; i < count; i++)
		VERIFY(gql_omitted_type(gql_match_result_at(sites, i)));
	VERIFY(!gql_match_result_at(sites, count));
	VERIFY(!gql_match_result_at(sites, PG_INT32_MAX));
	copy = *sites;
	copy.projection.result = NULL;
	VERIFY(!gql_linear_sites_match(&copy));
	copy.projection.result = copy.projection.output.table;
	VERIFY(!gql_linear_sites_match(&copy));
	copy.projection.result = gql_value_type(GQL_TYPED_NULL, true);
	VERIFY(!gql_linear_sites_match(&copy));
	copy.projection.result = sites->projection.result;
	copy.linear.input.table = NULL;
	VERIFY(!gql_linear_sites_match(&copy));
	gql_start_linear(&copy);
	VERIFY(gql_linear_sites_match(&copy));
	copy.linear.input.ordered = !copy.linear.input.ordered;
	VERIFY(!gql_linear_sites_match(&copy));
	gql_start_linear(&copy);
	copy.match.result = copy.composite.result;
	VERIFY(gql_linear_sites_match(&copy) == (count == 0));
}

/* Exercise the same fused plans as gql.request, including child plans
 * whose SQL plan shells are released before the outer RETURN is bound. */
static GqlQuery *
working_query_with_parameters(const char *source, HTAB *parameters)
{
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlQuery   *query = parse_test_request_with_parameters(source, parameters);

	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	VERIFY(query->sites);
	check_linear_sites(query);
	return query;
}

static GqlQuery *
working_query(const char *source)
{
	return working_query_with_parameters(source, NULL);
}

/* §§4.13.3 and 14.11. Check the declared heading before producing rows. */
PG_FUNCTION_INFO_V1(pg_gql_test_fixed_return_heading);

Datum
pg_gql_test_fixed_return_heading(PG_FUNCTION_ARGS)
{
	static const char *const names[] = {"z_node", "a_edge", "m_flag"};
	static const char *const binding_names[] = {"n", "e", NULL};
	static const uint32 families[] = {GQL_TYPED_NODE, GQL_TYPED_EDGE, GQL_TYPED_BOOL};
	static const char *const base_names[] = {"NODE REFERENCE", "EDGE REFERENCE", "BOOLEAN DATA"};
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlGraphRef working;
	GqlQuery   *query;
	const GqlWorkingTypes *output;
	const GqlValueType *input;
	const GqlValueType *row;
	const GqlTypeBase *table_base;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	query = parse_test_request(source);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(query);
	VERIFY(gql_returns_working_table(&query->sites->composite));
	output = &query->sites->composite.output;
	VERIFY(output->table == query->sites->composite.result);
	input = query->sites->return_row.record;
	VERIFY(gql_material_row(input));
	row = checked_binding_table_row(output->table);
	if (query->result_page.statements)
	{
		const GqlValueType *sorted = checked_binding_table_row(query->sites->terminal.output.table);

		VERIFY(gql_closed_field_type(sorted, "m") == gql_closed_field_type(input, "m"));
		VERIFY(gql_closed_field_type(sorted, "m") && !gql_closed_field_type(row, "m"));
	}
	table_base = gql_type_base(output->table->family);
	VERIFY(strcmp(table_base->name, "BINDING TABLE REFERENCE") == 0);
	VERIFY(strcmp(gql_type_base(row->family)->name, "RECORD DATA") == 0);
	VERIFY(list_length(row->fields) == lengthof(names));
	VERIFY(output->has_preference && list_length(output->preferred) == lengthof(names));
	foreach(cell, output->preferred)
	{
		int i = foreach_current_index(cell);
		const GqlTypeField *field = lfirst(cell);

		VERIFY(strcmp(field->name, names[i]) == 0);
		VERIFY(field->type == gql_closed_field_type(row, names[i]));
		VERIFY(field->type->family == families[i] && !field->type->nullable);
		VERIFY(strcmp(gql_type_base(field->type->family)->name, base_names[i]) == 0);
		if (binding_names[i] != NULL)
			VERIFY(field->type == gql_closed_field_type(input, binding_names[i]));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

static ArrayType *
scalar_type_test_limits(const GqlTypeTest *test)
{
	Datum	   *limits = palloc_array(Datum, Max(1, 3 * list_length(test->limits)));
	ListCell   *cell;
	int			n = 0;

	foreach(cell, test->limits)
	{
		const GqlTypedLimit *member = lfirst(cell);

		VERIFY(member->bounds.kind && !member->reference && !member->element && !member->fields);
		limits[n++] = Int32GetDatum(member->bounds.kind);
		limits[n++] = Int32GetDatum(member->bounds.lower);
		limits[n++] = Int32GetDatum(member->bounds.upper);
	}
	return construct_array_builtin(limits, n, INT4OID);
}

/* §§4.3.6 and 4.13.3. Compare scalar rows produced by the request
 * executor with the field type independently resolved by the planner. */
PG_FUNCTION_INFO_V1(pg_gql_test_scalar_table_membership);

Datum
pg_gql_test_scalar_table_membership(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	Oid			types[] = {TEXTOID, INT8OID, BOOLOID, INT4OID, INT4ARRAYOID};
	Datum		args[lengthof(types)];
	GqlQuery   *query;
	HTAB	   *parameters;
	const GqlValueType *row;
	GqlExpr    *expr;
	GqlTypeTest *test;
	Oid			frame;
	const char *operand;
	char	   *sql;
	bool		isnull;
	bool		matches;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	/* An empty bound dictionary enables the same session fallback as gql.request. */
	parameters = gql_read_bound_parameters(construct_empty_array(gql_type_oid("parameter")), true);
	query = working_query_with_parameters(source, parameters);
	VERIFY(list_length(query->projections) == 1);
	expr = linitial(query->projections);
	row = query->sites->composite.result->element;
	VERIFY(gql_closed_record(row) && !row->nullable && list_length(row->fields) == 1);
	if (PG_NARGS() == 3)
	{
		const GqlValueType *field = ((GqlTypeField *) linitial(row->fields))->type;
		GqlNumericDescriptor descriptor;
		int			scale = PG_GETARG_INT32(2);
		int			precision = GQL_MAX_EXACT_INTEGER_DIGITS + scale;

		VERIFY(field->family == GQL_TYPED_DEC && field->nullable);
		VERIFY(gql_numeric_descriptor(field, &descriptor) && descriptor.nullable);
		VERIFY(descriptor.radix == 10 && descriptor.precision == precision && descriptor.scale == scale);
		VERIFY(!strcmp(descriptor.base, "EXACT NUMERIC DATA") &&
			   !strcmp(descriptor.preferred, psprintf("DECIMAL(%d,%d)", precision, scale)));
	}
	test = gql_compile_type_test(((GqlTypeField *) linitial(row->fields))->type);
	frame = gql_type_oid("property_scalar");
	if (expr->type == frame)
		operand = "v";
	else if (expr->type == TEXTOID)
		operand = "gql.pack_property_scalar(pg_catalog.convert_to(v,'UTF8'))";
	else if (expr->type == JSONBOID)
		operand = "CASE WHEN pg_catalog.jsonb_typeof(v)='string' THEN "
			"gql.pack_property_scalar(pg_catalog.convert_to(v OPERATOR(pg_catalog.#>>) '{}','UTF8')) END";
	else
		operand = "gql.pack_property_scalar(v)";
	sql = psprintf("SELECT count(*) = $2 AND COALESCE(bool_and(CASE WHEN v IS NULL THEN $3"
				   " ELSE COALESCE(gql._scalar_is_typed(%s,$4,$5),false) END),true) FROM gql.request($1) t(v %s)",
				   operand, format_type_be_qualified(expr->type));
	args[0] = PG_GETARG_DATUM(0);
	args[1] = PG_GETARG_DATUM(1);
	args[2] = BoolGetDatum(!test->not_null);
	args[3] = Int32GetDatum(test->mask);
	args[4] = PointerGetDatum(scalar_type_test_limits(test));
	VERIFY(SPI_execute_with_args(sql, lengthof(types), types, args, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	matches = DatumGetBool(SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull));
	VERIFY(!isnull);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(matches);
}

/* Check the JSONB adapter of a dynamic scalar against its independently
 * planned GQL result field and the unadapted property frame. The fixture's
 * only JSON number is known to originate as FLOAT; JSONB does not retain
 * enough information to infer that tag in general. */
PG_FUNCTION_INFO_V1(pg_gql_test_json_scalar_projection);

Datum
pg_gql_test_json_scalar_projection(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlGraphRef working;
	GqlQuery   *query;
	GqlExpr    *expr;
	const GqlValueType *row;
	GqlTypeTest *test;
	Oid			types[] = {TEXTOID, INT8OID, BOOLOID, INT4OID, INT4ARRAYOID};
	Datum		args[lengthof(types)];
	bool		isnull;
	bool		matches;
	static const char sql[] =
		"WITH native AS MATERIALIZED (SELECT v FROM gql.request($1) t(v gql.property_scalar)),"
		" adapted AS MATERIALIZED (SELECT v FROM gql.request($1) t(v pg_catalog.jsonb))"
		" SELECT (SELECT count(*) = $2 AND COALESCE(bool_and(CASE WHEN v IS NULL THEN $3 ELSE"
		" gql._scalar_is_typed(v,$4,$5) END),true) FROM native)"
		" AND (SELECT count(*) = $2 AND COALESCE(bool_and(CASE WHEN v IS NULL THEN $3 ELSE"
		" CASE pg_catalog.jsonb_typeof(v)"
		" WHEN 'number' THEN gql._scalar_is_typed(gql.pack_property_scalar("
		" (v OPERATOR(pg_catalog.#>>) '{}')::pg_catalog.float8),$4,$5)"
		" WHEN 'string' THEN gql._scalar_is_typed(gql.pack_property_scalar("
		" pg_catalog.convert_to(v OPERATOR(pg_catalog.#>>) '{}','UTF8')),$4,$5)"
		" ELSE false END END),true) FROM adapted)"
		" AND NOT EXISTS ((SELECT gql._property_frame_to_jsonb(v) FROM native"
		" EXCEPT ALL SELECT v FROM adapted) UNION ALL"
		" (SELECT v FROM adapted EXCEPT ALL SELECT gql._property_frame_to_jsonb(v) FROM native))";

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	query = parse_test_request(source);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(query);
	VERIFY(list_length(query->projections) == 1);
	expr = linitial(query->projections);
	VERIFY(expr->type == gql_type_oid("property_scalar"));
	VERIFY(gql_compatible_request_projection_type(expr) == JSONBOID);
	row = query->sites->composite.result->element;
	VERIFY(gql_closed_record(row) && !row->nullable && list_length(row->fields) == 1);
	test = gql_compile_type_test(((GqlTypeField *) linitial(row->fields))->type);
	VERIFY(!test->not_null &&
		   test->mask == (GQL_TYPED_BOOL | GQL_TYPED_DEC | GQL_TYPED_FLOAT | GQL_TYPED_STRING) &&
		   !test->limits);
	args[0] = PG_GETARG_DATUM(1);
	args[1] = PG_GETARG_DATUM(2);
	args[2] = BoolGetDatum(!test->not_null);
	args[3] = Int32GetDatum(test->mask);
	args[4] = PointerGetDatum(scalar_type_test_limits(test));
	VERIFY(SPI_execute_with_args(sql, lengthof(types), types, args, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	matches = DatumGetBool(SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull));
	VERIFY(!isnull);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(matches);
}

/* §4.13.3 D2. Check each row against the closed heading of the same request. */
PG_FUNCTION_INFO_V1(pg_gql_test_fixed_row_membership);

Datum
pg_gql_test_fixed_row_membership(PG_FUNCTION_ARGS)
{
	static const char sql[] =
		"SELECT count(*) = $2 AND COALESCE(bool_and(("
		"  CASE WHEN data_value IS NULL THEN $3 ELSE gql._scalar_is_typed(data_value,$4,$5) END"
		"  AND (src_node).id IS NOT NULL AND (dst_node).id IS NOT NULL AND (link_edge).id IS NOT NULL"
		"  AND (link_edge).source OPERATOR(gql.=) (src_node).id"
		"  AND (link_edge).target OPERATOR(gql.=) (dst_node).id"
		"  AND CASE WHEN loop_node IS NULL THEN $6 ELSE"
		"   (loop_node).graph = (src_node).graph AND (loop_node).id OPERATOR(gql.=) (src_node).id END"
		") IS TRUE), true) FROM gql.request($1) r(data_value gql.property_scalar,"
		" dst_node gql.typed_node_value,link_edge gql.typed_edge_value,"
		" loop_node gql.typed_node_value,src_node gql.typed_node_value)";
	static const struct
	{
		const char *name;
		uint32		family;
		bool		nullable;
	} references[] = {
		{"dst_node", GQL_TYPED_NODE, false},
		{"link_edge", GQL_TYPED_EDGE, false},
		{"loop_node", GQL_TYPED_NODE, true},
		{"src_node", GQL_TYPED_NODE, false}
	};
	Oid			types[] = {TEXTOID, INT8OID, BOOLOID, INT4OID, INT4ARRAYOID, BOOLOID};
	Datum		args[lengthof(types)];
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlGraphRef working;
	GqlQuery   *query;
	const GqlValueType *row;
	GqlValueType *data;
	GqlValueType *loop;
	GqlTypeTest *test;
	bool		isnull;
	bool		matches;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	query = parse_test_request(source);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(query);
	VERIFY(gql_returns_working_table(&query->sites->composite));
	row = query->sites->composite.result->element;
	VERIFY(list_length(row->fields) == lengthof(references) + 1);
	for (int i = 0; i < lengthof(references); i++)
	{
		const GqlValueType *field = gql_closed_field_type(row, references[i].name);

		VERIFY(field && field->family == references[i].family && field->open);
		VERIFY(field->nullable == references[i].nullable);
	}
	data = gql_closed_field_type(row, "data_value");
	loop = gql_closed_field_type(row, "loop_node");
	VERIFY(data && !gql_type_precedence(data, gql_scalar_property_type()));
	test = gql_compile_type_test(data);
	args[0] = PG_GETARG_DATUM(1);
	args[1] = PG_GETARG_DATUM(2);
	args[2] = BoolGetDatum(!test->not_null);
	args[3] = Int32GetDatum(test->mask);
	args[4] = PointerGetDatum(scalar_type_test_limits(test));
	args[5] = BoolGetDatum(loop->nullable);
	VERIFY(SPI_execute_with_args(sql, lengthof(types), types, args, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	matches = DatumGetBool(SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull));
	VERIFY(!isnull);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(matches);
}

/* §4.13.3. Check the row of a TABLE expression independently of
 * both its JSON payload and the SQL carrier used for the projection. */
PG_FUNCTION_INFO_V1(pg_gql_test_literal_table_row);

Datum
pg_gql_test_literal_table_row(PG_FUNCTION_ARGS pg_attribute_unused())
{
	const char *const fields = "TRUE AS b,'x' AS s,1 AS i,1.250 AS d,1.25e0 AS f,NULL AS n";
	const char *const suffixes[] = {" } AS t", " } AS t NEXT RETURN t",
		" } AS t NEXT RETURN t AS renamed NEXT RETURN renamed AS t"};
	GqlQuery   *ordinary;
	const GqlValueType *row;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	ordinary = working_query(psprintf("RETURN %s", fields));
	row = ordinary->sites->composite.result->element;
	for (int i = 0; i < lengthof(suffixes); i++)
	{
		GqlQuery   *query = working_query(psprintf("RETURN TABLE { RETURN %s%s", fields, suffixes[i]));
		const GqlValueType *result = query->sites->composite.result;
		const GqlValueType *column = gql_closed_field_type(result->element, "t");

		VERIFY(column && column->family == GQL_TYPED_TABLE && !column->open && !column->nullable);
		VERIFY(gql_material_row(column->element));
		VERIFY(gql_type_precedence(column->element, row) == 0);
		VERIFY(gql_closed_field_type(column->element, "d")->scale == 3);
		VERIFY(gql_closed_field_type(column->element, "f")->family == GQL_TYPED_FLOAT);
		VERIFY(gql_closed_field_type(column->element, "n")->nullable);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* Check the logical RETURN column before a caller's SQL tuple
 * descriptor can coerce it. Distinguish NULL, UNKNOWN and omission. */
static const GqlValueType *
checked_result_field(const GqlQuery *query, const char *name, uint32 family, bool nullable, int64 scale)
{
	const GqlValueType *row = query->sites->composite.result->element;
	const GqlValueType *type = gql_closed_field_type(row, name);
	const GqlValueType *output = query->sites->projection.output.table->element;
	const GqlValueType *field = gql_closed_field_type(output, name);

	VERIFY(type && type->family == family && type->nullable == nullable && type->scale == scale);
	VERIFY(field && !gql_type_precedence(type, field));
	return type;
}

static GqlQuery *fixed_result_query(const char *graph, const char *source);

/* Check the same nullable STRING field at the planned sites and after
 * the JSONB-to-text public projection, including the selected dispatch. */
PG_FUNCTION_INFO_V1(pg_gql_test_string_projection_membership);

Datum
pg_gql_test_string_projection_membership(PG_FUNCTION_ARGS)
{
	static const char sql[] =
		"SELECT count(*) = $2 AND COALESCE(bool_and(CASE WHEN v IS NULL THEN $3 ELSE "
		" gql._scalar_is_typed(gql.pack_property_scalar(pg_catalog.convert_to(v,'UTF8')),$4,$5)"
		" END),true) AND NOT gql._scalar_is_typed(gql.pack_property_scalar(true),$4,$5)"
		" FROM gql.request($1) t(v text)";
	GqlGraphRef working;
	GqlQuery   *query;
	GqlExpr    *expr;
	GqlValueType *field;
	GqlValueType *output;
	const GqlTypeTest *test;
	HTAB	   *parameters;
	Oid			types[] = {TEXTOID, INT8OID, BOOLOID, INT4OID, INT4ARRAYOID};
	Datum		args[lengthof(types)];
	Datum		result;
	bool		isnull;
	bool		matches;
	int			mode = PG_GETARG_INT32(2);

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(text_to_cstring(PG_GETARG_TEXT_PP(0)), false, GetSessionUserId());
	parameters = gql_read_bound_parameters(construct_empty_array(gql_type_oid("parameter")), true);
	query = parse_test_request_with_parameters(text_to_cstring(PG_GETARG_TEXT_PP(1)), parameters);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(query);
	VERIFY(list_length(query->projections) == 1);
	expr = linitial(query->projections);
	VERIFY(expr->type == JSONBOID);
	VERIFY((mode == 0 && !expr->scalar_program && !expr->wide_result_sql) ||
		   (mode == 1 && expr->scalar_program && !expr->wide_result_sql) ||
		   (mode == 2 && !expr->scalar_program && expr->wide_result_sql));
	field = gql_closed_field_type(query->sites->composite.result->element, "v");
	VERIFY(field && field->family == GQL_TYPED_STRING && field->nullable);
	output = gql_closed_field_type(query->sites->projection.output.table->element, "v");
	VERIFY(output && output->family == GQL_TYPED_STRING && output->nullable);
	VERIFY(!gql_type_precedence(field, output));
	test = gql_compile_type_test(field);
	VERIFY(!test->not_null && test->mask == GQL_TYPED_STRING && !test->limits);
	{
		const GqlTypeTest *output_test = gql_compile_type_test(output);

		VERIFY(!output_test->not_null && output_test->mask == GQL_TYPED_STRING && !output_test->limits);
	}
	args[0] = PG_GETARG_DATUM(1);
	args[1] = PG_GETARG_DATUM(3);
	args[2] = BoolGetDatum(!test->not_null);
	args[3] = Int32GetDatum(test->mask);
	args[4] = PointerGetDatum(scalar_type_test_limits(test));
	VERIFY(SPI_execute_with_args(sql, lengthof(types), types, args, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull);
	matches = DatumGetBool(result);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(matches);
}

static void
check_source_expression_descriptors(void)
{
	static const char *const values[] = {
		"TRUE", "'x'", "1.230", "1e0", "UNKNOWN",
		"DATE '2024-01-02'", "LOCAL TIME '12:34:56'",
		"ZONED TIME '12:34:56+01:00'", "LOCAL DATETIME '2024-01-02T12:34:56'",
		"ZONED DATETIME '2024-01-02T12:34:56+01:00'",
		"DURATION 'P1M'", "DURATION 'PT1S'", "X'4142'",
		"RECORD {a:1.230}", "[1.230]", "TABLE { RETURN 1.230 AS a }",
		"CASE WHEN TRUE THEN TRUE ELSE 'x' END"
	};
	static const char *const operations[] = {
		"CASE WHEN TRUE THEN %s ELSE %s END",
		"CASE 1 WHEN 1 THEN %s ELSE %s END",
		"COALESCE(%s,%s)", "MIN(%s)", "MAX(%s)"
	};

	for (int i = 0; i < lengthof(values); i++)
		for (int j = 0; j < lengthof(operations); j++)
		{
			GqlQuery   *direct;
			GqlQuery   *inherited;
			const GqlValueType *expected;
			const GqlValueType *actual;
			const char *expression;

			/* The reduction implementation accepts Boolean, text and numeric inputs. */
			if (j >= 3 && i >= 5)
				continue;
			expression = psprintf(operations[j], values[i], values[i]);
			direct = working_query(psprintf("RETURN %s AS v", expression));
			expression = psprintf(operations[j], "source", "source");
			inherited = working_query(psprintf("RETURN %s AS source "
											  "NEXT RETURN source AS source "
											  "NEXT RETURN %s AS v", values[i], expression));
			expected = gql_closed_field_type(direct->sites->composite.result->element, "v");
			actual = gql_closed_field_type(inherited->sites->composite.result->element, "v");
			if (!expected || !actual || gql_type_precedence(expected, actual))
				elog(ERROR, "inherited descriptor differs for %s in %s", values[i], operations[j]);
			if (expected->family == GQL_TYPED_TABLE)
			{
				const GqlValueType *field;

				VERIFY(actual->family == GQL_TYPED_TABLE && !actual->nullable && !actual->open);
				VERIFY(gql_material_row(actual->element));
				field = gql_closed_field_type(actual->element, "a");
				VERIFY(field && field->family == GQL_TYPED_DEC && field->scale == 3 && !field->nullable);
			}
		}
	{
		static const char *const properties[] = {
			"n.v", "(CASE WHEN TRUE THEN n ELSE n END).v", "(COALESCE(n,n)).v"
		};

		for (int i = 0; i < lengthof(properties); i++)
		{
			GqlQuery   *direct = fixed_result_query("ctx25",
												  "MATCH (n:N) RETURN CASE WHEN TRUE THEN n.v ELSE 1 END AS v");
			GqlQuery   *query = fixed_result_query("ctx25",
												 psprintf("MATCH (n:N) RETURN CASE WHEN TRUE THEN %s ELSE 1 END AS v", properties[i]));
			const GqlValueType *expected = gql_closed_field_type(direct->sites->composite.result->element, "v");
			const GqlValueType *actual = gql_closed_field_type(query->sites->composite.result->element, "v");
			const GqlValueType *record;
			const GqlValueType *property;

			if (!expected || !actual || gql_type_precedence(expected, actual))
				elog(ERROR, "conditional property descriptor differs for %s", properties[i]);
			query = fixed_result_query("ctx25",
									   psprintf("MATCH (n:N) RETURN {a:%s} AS v", properties[i]));
			record = gql_closed_field_type(query->sites->composite.result->element, "v");
			property = gql_closed_field_type(record, "a");

			if (!property || gql_type_precedence(property, gql_scalar_property_type()))
				elog(ERROR, "computed property descriptor differs for %s", properties[i]);
		}
	}
	{
		static const char *const choices[] = {
			"CASE WHEN FALSE THEN source ELSE NULL END", "NULLIF(source,source)"
		};

		for (int i = 0; i < lengthof(choices); i++)
		{
			GqlQuery   *query = working_query(psprintf("RETURN TABLE { RETURN 1.230 AS a } AS source "
													  "NEXT RETURN %s AS v", choices[i]));
			const GqlValueType *table = checked_result_field(query, "v", GQL_TYPED_TABLE, true, -1);
			const GqlValueType *field = gql_closed_field_type(table->element, "a");

			VERIFY(!table->open && gql_material_row(table->element));
			VERIFY(field && field->family == GQL_TYPED_DEC && field->scale == 3 && !field->nullable);
		}
	}
}

static void
check_inherited_expression_descriptors(void)
{
	GqlQuery   *query;
	const GqlValueType *decimal;
	const GqlValueType *floating;
	const GqlValueType *nullable;
	GqlNumericDescriptor descriptor;

	query = working_query("RETURN {d:1.230,f:1e0,n:NULL} AS source "
						  "NEXT RETURN source AS copied "
						  "NEXT RETURN copied.d AS d,copied.f AS f,copied.n AS n");
	decimal = checked_result_field(query, "d", GQL_TYPED_DEC, false, 3);
	floating = checked_result_field(query, "f", GQL_TYPED_FLOAT, false, 10);
	nullable = checked_result_field(query, "n", GQL_TYPED_NULL, true, -1);
	VERIFY(gql_numeric_descriptor(decimal, &descriptor));
	VERIFY(descriptor.radix == 10 && descriptor.scale == 3 && descriptor.precision == 131075);
	VERIFY(gql_numeric_descriptor(floating, &descriptor));
	VERIFY(descriptor.radix == 2 && descriptor.scale == 10 && descriptor.precision == 52);
	VERIFY(nullable->nullable && !gql_omitted_type(nullable));

	query = working_query("RETURN CASE WHEN TRUE THEN 1.230 ELSE 1.20 END AS simple_case");
	decimal = checked_result_field(query, "simple_case", GQL_TYPED_DEC, false, 3);

	query = working_query("RETURN 1.230 AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN source ELSE 1.20 END AS choice "
						  "NEXT RETURN choice AS inherited");
	decimal = checked_result_field(query, "inherited", GQL_TYPED_DEC, false, 3);
	VERIFY(gql_numeric_descriptor(decimal, &descriptor));
	VERIFY(descriptor.radix == 10 && descriptor.scale == 3 && descriptor.precision == 131075);

	query = working_query("RETURN CASE WHEN FALSE THEN 1.230 ELSE NULL END AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN source ELSE 1.20 END AS choice");
	decimal = checked_result_field(query, "choice", GQL_TYPED_DEC, true, 3);

	query = working_query("RETURN 1.230 AS source "
						  "NEXT RETURN CASE 1 WHEN 1 THEN source ELSE 1.20 END AS choice");
	decimal = checked_result_field(query, "choice", GQL_TYPED_DEC, false, 3);

	query = working_query("RETURN 1e0 AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN source ELSE 2e0 END AS choice");
	floating = checked_result_field(query, "choice", GQL_TYPED_FLOAT, false, 10);
	VERIFY(gql_numeric_descriptor(floating, &descriptor));
	VERIFY(descriptor.radix == 2 && descriptor.precision == 52);

	query = working_query("RETURN TABLE { RETURN 1.230 AS d } AS t "
						  "NEXT RETURN t AS inherited");
	{
		const GqlValueType *table = checked_result_field(query, "inherited", GQL_TYPED_TABLE, false, -1);
		const GqlValueType *field = gql_closed_field_type(table->element, "d");

		VERIFY(field && field->family == GQL_TYPED_DEC && !field->nullable && field->scale == 3);
		VERIFY(gql_numeric_descriptor(field, &descriptor));
		VERIFY(descriptor.radix == 10 && descriptor.scale == 3 && descriptor.precision == 131075);
	}

	query = working_query("RETURN {d:1.230} AS source NEXT RETURN source.d AS d");
	decimal = checked_result_field(query, "d", GQL_TYPED_DEC, false, 3);

	query = working_query("RETURN {d:1.230} AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN source.d ELSE 1.20 END AS choice");
	decimal = checked_result_field(query, "choice", GQL_TYPED_DEC, false, 3);
	VERIFY(gql_numeric_descriptor(decimal, &descriptor));
	VERIFY(descriptor.radix == 10 && descriptor.scale == 3 && descriptor.precision == 131075);

	query = working_query("RETURN CASE WHEN TRUE THEN {d:1.230} ELSE NULL END AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN source.d ELSE 1.20 END AS choice");
	decimal = checked_result_field(query, "choice", GQL_TYPED_DEC, true, 3);

	query = working_query("RETURN CASE WHEN TRUE THEN {d:1.230} ELSE NULL END AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN -source.d ELSE 1.20 END AS choice");
	decimal = checked_result_field(query, "choice", GQL_TYPED_DEC, true, 3);

	query = working_query("RETURN CASE WHEN TRUE THEN {d:1.230} ELSE NULL END AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN ABS(source.d) ELSE 1.20 END AS choice");
	decimal = checked_result_field(query, "choice", GQL_TYPED_DEC, true, 3);

	query = working_query("RETURN {d:1.230} AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN -ABS(source.d) ELSE 1.20 END AS choice "
						  "NEXT RETURN choice AS inherited");
	decimal = checked_result_field(query, "inherited", GQL_TYPED_DEC, false, 3);

	query = working_query("RETURN CASE WHEN FALSE THEN {d:1.230} ELSE NULL END AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN -ABS(source.d) ELSE 1.20 END AS choice "
						  "NEXT RETURN choice AS inherited");
	decimal = checked_result_field(query, "inherited", GQL_TYPED_DEC, true, 3);

	query = working_query("RETURN {d:1.230} AS source "
						  "NEXT RETURN CASE WHEN TRUE THEN source.d ELSE 1.20 END AS choice "
						  "NEXT RETURN choice AS inherited");
	decimal = checked_result_field(query, "inherited", GQL_TYPED_DEC, false, 3);
	VERIFY(gql_numeric_descriptor(decimal, &descriptor));
	VERIFY(descriptor.radix == 10 && descriptor.scale == 3 && descriptor.precision == 131075);

	query = fixed_result_query("ctx25", "MATCH (n:N) RETURN n AS source "
							   "NEXT RETURN source.v+1 AS derived "
							   "NEXT RETURN derived AS inherited");
	{
		const GqlValueType *result = checked_result_field(query, "inherited", GQL_TYPED_ANY, true, -1);
		const GqlValueType *exact;
		const GqlValueType *approximate;

		VERIFY(list_length(result->members) == 2);
		exact = linitial(result->members);
		approximate = lsecond(result->members);
		VERIFY(exact->family == GQL_TYPED_DEC && exact->nullable && exact->scale == GQL_MAX_EXACT_SCALE);
		VERIFY(approximate->family == GQL_TYPED_FLOAT && approximate->nullable);
		VERIFY(gql_numeric_descriptor(exact, &descriptor));
		VERIFY(descriptor.radix == 10 && descriptor.scale == GQL_MAX_EXACT_SCALE &&
			   descriptor.precision == GQL_MAX_EXACT_INTEGER_DIGITS + GQL_MAX_EXACT_SCALE);
		VERIFY(gql_numeric_descriptor(approximate, &descriptor));
		VERIFY(descriptor.radix == 2 && descriptor.scale == 10 && descriptor.precision == 52);
	}
}

/* Inspect the planned heading before the declaration of SQL result columns. */
static GqlQuery *
fixed_result_query(const char *graph, const char *source)
{
	GqlGraphRef working = gql_validate_query_graph(graph, false, GetSessionUserId());
	GqlQuery   *query = parse_test_request(source);

	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(query);
	VERIFY(gql_returns_working_table(&query->sites->composite));
	return query;
}

/* Inspect the simple MATCH inside §14.4's ordinary OPTIONAL lowering,
 * before its nullable output can obscure the two comparison operands. */
PG_FUNCTION_INFO_V1(pg_gql_test_optional_match_heading);

Datum
pg_gql_test_optional_match_heading(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;
	GqlPatternSites sites;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								text_to_cstring(PG_GETARG_TEXT_PP(1)));
	VERIFY(!query->select_input);
	if (query->optional_chain)
	{
		GqlWorkingTypes prior;

		/* Anonymous required clauses supply the empty heading to the
		 * final OPTIONAL. Inspect its GPBT, before RETURN and paging. */
		VERIFY(query->nmatch_clauses >= 2);
		for (int i = 0; i < query->nmatch_clauses; i++)
			VERIFY(query->match_clauses[i].optional == (i == query->nmatch_clauses - 1));
		prior = gql_linear_prefix(query, &query->sites->linear.input,
								  query->match_clauses[query->nmatch_clauses - 2].end);
		VERIFY(!prior.record->fields && !prior.table->element->fields);
	}
	else
		VERIFY(query->optional_match && !query->nmatch_clauses);
	VERIFY(!query->sites->match.input.record->fields);
	VERIFY(!query->sites->match.input.table->element->fields);
	sites = gql_pattern_sites(query, &query->sites->linear.input, query->npatterns, query->where);
	VERIFY(!sites.combined->fields && !sites.combined->open);
	VERIFY(!sites.inner->open && list_length(sites.inner->fields) == PG_GETARG_INT32(2));
	VERIFY(sites.comparable == (PG_GETARG_INT32(2) == 0));
	foreach(cell, sites.inner->fields)
	{
		const GqlTypeField *field = lfirst(cell);
		const GqlValueType *output =
			gql_closed_field_type(query->sites->match.output.table->element, field->name);

		VERIFY(!field->type->nullable);
		VERIFY(field->type->family == GQL_TYPED_NODE || field->type->family == GQL_TYPED_EDGE);
		VERIFY(output && output->nullable && output->family == field->type->family);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_fixed_match_packing);

Datum
pg_gql_test_fixed_match_packing(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;
	bool		packed;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
							   text_to_cstring(PG_GETARG_TEXT_PP(1)));
	packed = query->batched_fixed_match;
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(packed);
}

/* §5.3.4 D2. Check a path product's predecessor and result positions
 * independently of the SQL tuple descriptor used by its consumer. */
PG_FUNCTION_INFO_V1(pg_gql_test_packed_product_positions);

Datum
pg_gql_test_packed_product_positions(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		inherited_edge = PG_GETARG_BOOL(2);
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQueryPlan *plan;
	const GqlFixedProduct *product;
	const GqlPattern *path;
	int			first;
	int			prior;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	query = parse_test_request(source);
	plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan && query->batched_fixed_match && query->nmatch_clauses == 3);
	VERIFY(list_length(plan->fixed_products) == 1);
	product = linitial(plan->fixed_products);
	path = &query->patterns[query->match_clauses[inherited_edge ? 1 : 0].end];
	VERIFY(path->nedges > 0 && product->nsteps == path->nedges + 1);
	first = path->nodes[0].binding;
	prior = query->patterns[0].nodes[1].binding;
	VERIFY(prior < first && product->input_width == first);
	if (inherited_edge)
	{
		const GqlPattern *optional = &query->patterns[query->match_clauses[0].end];
		int			host = query->patterns[0].nodes[0].binding;
		int			anchor = query->patterns[0].edges[0].binding;
		int			saved = optional->edges[0].binding;
		bool		nullable = query->match_clauses[2].optional;

		VERIFY(saved < first && saved != anchor && bms_num_members(product->input_edges) == 1);
		VERIFY(product->steps[1].input_edge == saved + 1 && bms_is_member(saved, product->input_edges));
		VERIFY(product->steps[0].input_node == host + 1 && product->steps[1].input_node == prior + 1);
		VERIFY(bms_num_members(product->input_nodes) == 2 && bms_is_member(host, product->input_nodes));
		checked_result_field(query, "host", GQL_TYPED_NODE, false, -1);
		checked_result_field(query, "anchor", GQL_TYPED_EDGE, false, -1);
		checked_result_field(query, "prior", GQL_TYPED_NODE, false, -1);
		checked_result_field(query, "saved", GQL_TYPED_EDGE, nullable, -1);
		checked_result_field(query, "step", GQL_TYPED_EDGE, nullable, -1);
		checked_result_field(query, "tail", GQL_TYPED_NODE, nullable, -1);
	}
	else
	{
		VERIFY(product->steps[0].input_node == prior + 1);
		VERIFY(!product->input_edges);
	}
	VERIFY(bms_is_member(prior, product->input_nodes));
	VERIFY(product->steps[0].node_slot == 0);
	for (int i = 1; i <= path->nedges; i++)
	{
		VERIFY(product->steps[i].node_slot == path->nodes[i].binding - first);
		VERIFY(product->steps[i].edge_slot == path->edges[i - 1].match_binding - first);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §5.3.4 D2. Captured slots follow the child's one-column input.
 * The enclosing packed lane includes the unnamed gap in the path. */
PG_FUNCTION_INFO_V1(pg_gql_test_packed_enclosing_capture);

Datum
pg_gql_test_packed_enclosing_capture(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		full = PG_GETARG_BOOL(2);
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQueryPlan *plan;
	const GqlPattern *outer;
	const GqlFixedProduct *captured = NULL;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	query = parse_test_request(source);
	plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan && query->batched_fixed_match && query->nmatch_clauses == 2);
	outer = &query->patterns[query->match_clauses[0].end];
	VERIFY(outer->nedges == 64 && list_length(plan->fixed_products) == (full ? 2 : 1));
	foreach(cell, plan->fixed_products)
	{
		const GqlFixedProduct *product = lfirst(cell);

		VERIFY(product->nsteps == outer->nedges + 1);
		if (product->input_edges)
		{
			VERIFY(!captured);
			captured = product;
		}
		else
			VERIFY(product->input_width == 1 && !product->input_nodes);
	}
	VERIFY(full == (captured != NULL));
	if (captured)
	{
		/* One Pad slot plus the enclosing prefix through the final node. */
		const int	predecessor = 1;
		const int	host = query->patterns[0].nodes[0].binding;
		const int	last = outer->nedges;

		VERIFY(captured->input_width == predecessor + outer->nodes[last].binding + 1);
		VERIFY(captured->steps[0].input_node == predecessor + host + 1);
		VERIFY(bms_is_member(predecessor + host, captured->input_nodes));
		VERIFY(bms_num_members(captured->input_nodes) == 34 && bms_num_members(captured->input_edges) == 33);
		VERIFY(!bms_overlap(captured->input_nodes, captured->input_edges));
		for (int i = 1; i <= last; i++)
		{
			const GqlFixedProductStep *step = &captured->steps[i];

			if (i <= 32 || i == last)
			{
				int			node = predecessor + outer->nodes[i].binding;
				int			edge = predecessor + outer->edges[i - 1].binding;

				VERIFY(step->input_node == node + 1 && bms_is_member(node, captured->input_nodes));
				VERIFY(step->input_edge == edge + 1 && bms_is_member(edge, captured->input_edges));
			}
			else
				VERIFY(step->input_node == 0 && step->input_edge == 0);
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.8.4. Check that a selected NULL and a missed prefix exercise
 * the compiled CASE and its separate EXISTS fallback. */
PG_FUNCTION_INFO_V1(pg_gql_test_scalar_outcome_fallback);

Datum
pg_gql_test_scalar_outcome_fallback(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlQuery   *query;
	const GqlExpr *expr;
	const GqlScalarProgram *program;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(graph, source);
	expr = linitial(query->projections);
	program = expr->scalar_program;
	VERIFY(expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_CASE);
	VERIFY(expr->scalar_terms > GQL_QUERY_MAX_RESULT_TERMS);
	VERIFY(program && program->code > 0);
	VERIFY(program->fallback && program->fallback->kind == GQL_EXPR_EXISTS);
	VERIFY(program->fallback->exists_sql);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §24.2. Inspect the declared heading of a fixed mixed-graph read. */
PG_FUNCTION_INFO_V1(pg_gql_test_mixed_graph_heading);

Datum
pg_gql_test_mixed_graph_heading(PG_FUNCTION_ARGS)
{
	bool		shared_endpoints = PG_GETARG_BOOL(2);
	GqlQuery   *query;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								text_to_cstring(PG_GETARG_TEXT_PP(1)));
	VERIFY(list_length(query->sites->composite.result->element->fields) == (shared_endpoints ? 3 : 5));
	checked_result_field(query, "u", GQL_TYPED_NODE, false, -1);
	checked_result_field(query, "e", GQL_TYPED_EDGE, false, -1);
	checked_result_field(query, "v", GQL_TYPED_NODE, false, -1);
	if (shared_endpoints)
	{
		GqlPatternSites sites;

		VERIFY(query->nmatch_clauses == 2);
		sites = gql_pattern_sites(query, &query->sites->linear.input, query->match_clauses[1].end, NULL);
		VERIFY(sites.comparable && !sites.sanitized->fields);
		VERIFY(list_length(sites.combined->fields) == 3 && !gql_type_precedence(sites.combined, sites.inner));
		VERIFY(gql_closed_field_type(sites.inner, "u") && gql_closed_field_type(sites.inner, "e") &&
			   gql_closed_field_type(sites.inner, "v"));
	}
	else
	{
		checked_result_field(query, "x", GQL_TYPED_NODE, false, -1);
		checked_result_field(query, "y", GQL_TYPED_NODE, false, -1);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.3.6 and 16.3. Compare a nullable incoming heading with its
 * material local candidates before checking the published join heading. */
PG_FUNCTION_INFO_V1(pg_gql_test_nullable_match_heading);

Datum
pg_gql_test_nullable_match_heading(PG_FUNCTION_ARGS)
{
	static const struct
	{
		const char *name;
		uint32		family;
		bool		nullable;
	} columns[] = {
		{"u", GQL_TYPED_NODE, false},
		{"e", GQL_TYPED_EDGE, true},
		{"v", GQL_TYPED_NODE, true}
	};
	bool		optional = PG_GETARG_BOOL(2);
	GqlQuery   *query;
	GqlPatternSites sites;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								text_to_cstring(PG_GETARG_TEXT_PP(1)));
	VERIFY(query->nmatch_clauses == 3);
	VERIFY(query->match_clauses[2].optional == optional);
	sites = gql_pattern_sites(query, &query->sites->linear.input, query->match_clauses[2].end, NULL);
	VERIFY(sites.comparable && !sites.sanitized->fields);
	VERIFY(gql_material_row(sites.combined) && list_length(sites.combined->fields) == lengthof(columns));
	VERIFY(gql_material_row(sites.inner) && list_length(sites.inner->fields) == lengthof(columns));
	VERIFY(list_length(query->sites->composite.result->element->fields) == lengthof(columns));
	for (int i = 0; i < lengthof(columns); i++)
	{
		const GqlValueType *incoming = gql_closed_field_type(sites.combined, columns[i].name);
		const GqlValueType *candidate = gql_closed_field_type(sites.inner, columns[i].name);

		VERIFY(incoming && incoming->family == columns[i].family && incoming->nullable == columns[i].nullable);
		VERIFY(candidate && candidate->family == columns[i].family && !candidate->nullable);
		checked_result_field(query, columns[i].name, columns[i].family, optional && columns[i].nullable, -1);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§20.7 SR 5 and 20.11 SR 3. Inspect IV011 before SQL carrier coercion. */
PG_FUNCTION_INFO_V1(pg_gql_test_property_result_heading);

Datum
pg_gql_test_property_result_heading(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;
	const GqlValueType *field;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
							   text_to_cstring(PG_GETARG_TEXT_PP(1)));
	field = gql_closed_field_type(query->sites->composite.result->element, "v");
	check_property_leaves(field, true);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.15.4 D23. The dynamic projection must be checked before SQL
 * chooses representatives, whether or not the Boolean column is checked. */
PG_FUNCTION_INFO_V1(pg_gql_test_distinct_field_domains);

Datum
pg_gql_test_distinct_field_domains(PG_FUNCTION_ARGS)
{
	GqlGraphRef working;
	GqlQueryPlan *plan;
	TupleDesc	result;
	bool		check_mark = PG_GETARG_BOOL(2);
	GqlQuery   *query;
	const GqlExpr *mark;
	const GqlExpr *value;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(text_to_cstring(PG_GETARG_TEXT_PP(0)), false, GetSessionUserId());
	query = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(1)));
	result = CreateTemplateTupleDesc(2);
	TupleDescInitEntry(result, 1, "mark", BOOLOID, -1, 0);
	TupleDescInitEntry(result, 2, "val", gql_type_oid("property_scalar"), -1, 0);
	plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, result);
	VERIFY(plan && plan->request_semantics && plan->sql);
	check_linear_sites(query);
	VERIFY(query->distinct && !query->is_select && list_length(query->projections) == 2);
	mark = linitial(query->projections);
	value = llast(query->projections);
	VERIFY(mark->alias && !strcmp(mark->alias, "mark"));
	VERIFY(value->alias && !strcmp(value->alias, "val"));
	checked_result_field(query, "mark", GQL_TYPED_BOOL, false, -1);
	VERIFY(checked_scalar_order(mark, true) == check_mark);
	VERIFY(checked_scalar_order(value, true));
	VERIFY((strstr(plan->sql, "gql._distinct_scalar_domain_trans(0, c1)") != NULL) == check_mark);
	VERIFY(strstr(plan->sql, "gql._distinct_scalar_domain_trans(0, c2)") != NULL);
	FreeTupleDesc(result);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.17.4.3. Inspect the same closed heading on populated and empty matches. */
PG_FUNCTION_INFO_V1(pg_gql_test_fixed_result_nullability);

Datum
pg_gql_test_fixed_result_nullability(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								text_to_cstring(PG_GETARG_TEXT_PP(1)));
	VERIFY(list_length(query->sites->composite.result->element->fields) == 3);
	checked_result_field(query, "implicit_else", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "explicit_else", GQL_TYPED_BOOL, false, -1);
	checked_result_field(query, "nullified", GQL_TYPED_BOOL, true, -1);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§20.7 SR 5 and 22.19 SR 5. Character functions retain the
 * declared nullability of the CASE result, including abbreviations. */
PG_FUNCTION_INFO_V1(pg_gql_test_optional_string_nullability);

Datum
pg_gql_test_optional_string_nullability(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								text_to_cstring(PG_GETARG_TEXT_PP(1)));
	VERIFY(list_length(query->sites->composite.result->element->fields) == 6);
	checked_result_field(query, "required_text", GQL_TYPED_STRING, false, -1);
	checked_result_field(query, "optional_text", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "fallback_text", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "expanded_text", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "nullable_fallback", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "contextual_fallback", GQL_TYPED_STRING, true, -1);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§20.7 and 22.19. Reference results retain the nullability of all
 * declarations in the equivalent CASE. */
PG_FUNCTION_INFO_V1(pg_gql_test_reference_choice_nullability);

Datum
pg_gql_test_reference_choice_nullability(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
							   text_to_cstring(PG_GETARG_TEXT_PP(1)));
	checked_result_field(query, "node_choice", GQL_TYPED_NODE, true, -1);
	checked_result_field(query, "node_expanded", GQL_TYPED_NODE, true, -1);
	checked_result_field(query, "node_reversed", GQL_TYPED_NODE, true, -1);
	checked_result_field(query, "node_material", GQL_TYPED_NODE, false, -1);
	checked_result_field(query, "edge_choice", GQL_TYPED_EDGE, true, -1);
	checked_result_field(query, "edge_expanded", GQL_TYPED_EDGE, true, -1);
	checked_result_field(query, "edge_reversed", GQL_TYPED_EDGE, true, -1);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* Inspect nullable NODE and EDGE columns before SQL adaptation, with
 * an inferred, image or reference tuple descriptor. */
PG_FUNCTION_INFO_V1(pg_gql_test_nullable_element_heading);

Datum
pg_gql_test_nullable_element_heading(PG_FUNCTION_ARGS)
{
	const char *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	const char *layout = text_to_cstring(PG_GETARG_TEXT_PP(2));
	const char *families = text_to_cstring(PG_GETARG_TEXT_PP(3));
	bool		inferred = !strcmp(layout, "inferred");
	bool		references = !strcmp(layout, "references");
	TupleDesc	result = NULL;
	GqlGraphRef working;
	GqlQuery   *query;
	ListCell   *cell;
	Oid			node;
	Oid			edge;

	VERIFY(inferred || references || !strcmp(layout, "images"));
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	VERIFY(working.typed_properties && OidIsValid(working.reference_graph));
	query = parse_test_request(source);
	VERIFY(strlen(families) == (size_t) list_length(query->projections));
	node = gql_type_oid(references ? "node_reference" : "typed_node_value");
	edge = gql_type_oid(references ? "edge_reference" : "typed_edge_value");
	if (!inferred)
	{
		result = CreateTemplateTupleDesc(list_length(query->projections));
		foreach(cell, query->projections)
		{
			const GqlExpr *expr = lfirst(cell);
			int			index = foreach_current_index(cell);

			TupleDescInitEntry(result, index + 1, expr->alias,
							   families[index] == 'N' ? node : edge, -1, 0);
		}
	}
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, result));
	check_linear_sites(query);
	VERIFY(gql_returns_working_table(&query->sites->composite));
	foreach(cell, query->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		char		family = families[foreach_current_index(cell)];

		VERIFY(family == 'N' || family == 'E');
		VERIFY(expr->type == (family == 'N' ? node : edge));
		checked_result_field(query, expr->alias, family == 'N' ? GQL_TYPED_NODE : GQL_TYPED_EDGE, true, -1);
	}
	if (result)
		FreeTupleDesc(result);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.13.3 D2. Check the closed RETURN row before and after a
 * mandatory rebind of the optional edge and destination. */
PG_FUNCTION_INFO_V1(pg_gql_test_optional_element_row);

Datum
pg_gql_test_optional_element_row(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;
	bool		optional = PG_GETARG_BOOL(2);
	const GqlWorkingTypes *working;
	const List *columns;
	List	   *prefix;
	ListCell   *input_cell;
	ListCell   *prefix_cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								text_to_cstring(PG_GETARG_TEXT_PP(1)));
	VERIFY(list_length(query->sites->composite.result->element->fields) == 3);
	VERIFY(checked_result_field(query, "src_node", GQL_TYPED_NODE, false, -1)->open);
	VERIFY(checked_result_field(query, "link_edge", GQL_TYPED_EDGE, optional, -1)->open);
	VERIFY(checked_result_field(query, "dst_node", GQL_TYPED_NODE, optional, -1)->open);

	/* Preparing another prefix must give nullable fields their own
	 * wrappers before a later MATCH can strengthen their types. */
	working = &query->sites->match.output;
	columns = gql_effective_columns(working);
	prefix = gql_match_preference(query, working, 0);
	VERIFY(list_length(columns) == 3 && list_length(prefix) == 3);
	forboth(input_cell, columns, prefix_cell, prefix)
	{
		const GqlTypeField *input = lfirst(input_cell);
		const GqlTypeField *copy = lfirst(prefix_cell);

		VERIFY(copy->name == input->name && copy->type == input->type);
		VERIFY((copy != input) == input->type->nullable);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* Follow the same descriptors through OPTIONAL output, a mandatory
 * NEXT prefix and direct RETURN publication, before SQL conversion. */
PG_FUNCTION_INFO_V1(pg_gql_test_optional_next_heading);

Datum
pg_gql_test_optional_next_heading(PG_FUNCTION_ARGS)
{
	static const struct
	{
		const char *binding;
		const char *alias;
		uint32		family;
		bool		nullable;
	} columns[] = {
		{"n", "src_node", GQL_TYPED_NODE, false},
		{"e", "link_edge", GQL_TYPED_EDGE, true},
		{"m", "dst_node", GQL_TYPED_NODE, true}
	};
	GqlQuery   *query;
	const GqlQuerySites *sites;
	const GqlWorkingTypes *previous;
	List	   *before;
	List	   *after;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								text_to_cstring(PG_GETARG_TEXT_PP(1)));
	sites = query->sites;
	VERIFY(query->next_input && query->select_input && query->select_input->sites);
	previous = &query->select_input->sites->composite.output;
	VERIFY(sites->match.input.table == previous->table);
	VERIFY(sites->match.input.preferred == previous->preferred);
	VERIFY(sites->return_row.record == sites->match.output.table->element);
	before = gql_effective_columns(&sites->match.input);
	after = gql_effective_columns(&sites->match.output);
	VERIFY(list_length(before) == lengthof(columns) && list_length(after) == lengthof(columns));
	VERIFY(list_length(query->projections) == lengthof(columns));
	VERIFY(list_length(sites->composite.result->element->fields) == lengthof(columns));
	for (int i = 0; i < lengthof(columns); i++)
	{
		const GqlTypeField *old = list_nth(before, i);
		const GqlTypeField *field = list_nth(after, i);
		const GqlExpr *expr = list_nth(query->projections, i);
		const GqlValueType *published;

		VERIFY(!strcmp(old->name, columns[i].binding) && field->name == old->name);
		VERIFY(old->type->family == columns[i].family && old->type->nullable == columns[i].nullable);
		VERIFY(gql_closed_field_type(previous->table->element, old->name) == old->type);
		VERIFY((field != old) == columns[i].nullable);
		VERIFY((field->type != old->type) == columns[i].nullable);
		VERIFY(field->type->family == columns[i].family && !field->type->nullable);
		VERIFY(gql_closed_field_type(sites->return_row.record, field->name) == field->type);

		VERIFY(expr->kind == GQL_EXPR_ELEMENT || expr->kind == GQL_EXPR_ELEMENT_REFERENCE ||
			   expr->kind == GQL_EXPR_SOURCE_COLUMN);
		VERIFY(expr->variable && !strcmp(expr->variable, field->name));
		VERIFY(expr->alias && !strcmp(expr->alias, columns[i].alias));
		published = checked_result_field(query, columns[i].alias, columns[i].family, false, -1);
		VERIFY(published == field->type);
		VERIFY(gql_closed_field_type(sites->projection.output.table->element, expr->alias) == field->type);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

static GqlQuery *checked_exists_child(const GqlQuery *parent);

/* Numeric curing still leaves a fixed result beside a declared FLOAT64.
 * Inspect the literal before SQL lowers all null comparisons to UNKNOWN. */
static void
check_open_float_context(void)
{
	static const char *const scopes[] = {
		"MATCH (n:N)", "MATCH (n:Missing)", "OPTIONAL MATCH (n:Missing)"
	};
	static const char *const fixed[] = {
		"n.v+1e0", "1e0-n.v", "n.v*CAST(NULL AS FLOAT64)", "1e0/n.v",
		"1e0*(n.v+1)", "n.v*(CASE TRUE WHEN TRUE THEN 2e0 ELSE 1 END)"
	};
	static const char *const unresolved[] = {"n.v+1", "n.v+n.v"};
	const GqlValueType *expected = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {0}, 0, true);

	for (int scope = 0; scope < lengthof(scopes); scope++)
		for (int i = 0; i < lengthof(fixed); i++)
		{
			const GqlQuery *q = fixed_result_query("ctx25", psprintf(
				"%s RETURN %s AS f, (NULL)=(%s) AS l, (%s)=NULL AS r, "
				"CASE NULL WHEN = (%s) THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END AS c",
				scopes[scope], fixed[i], fixed[i], fixed[i], fixed[i]));
			const GqlValueType *result = checked_result_field(q, "f", expected->family, true, expected->scale);
			const GqlScalarExpr *l = ((const GqlExpr *) list_nth(q->projections, 1))->compound;
			const GqlScalarExpr *r = ((const GqlExpr *) list_nth(q->projections, 2))->compound;
			const GqlScalarExpr *c = ((const GqlExpr *) list_nth(q->projections, 3))->compound;
			const GqlValueType *sites[] = {
				l->left->value.comparison_null_type,
				r->right->value.comparison_null_type,
				c->left->value.comparison_null_type,
				c->right->otherwise->left->right->value.comparison_null_type
			};

			VERIFY(!gql_type_precedence(result, expected));
			for (int site = 0; site < lengthof(sites); site++)
				VERIFY(sites[site] && !gql_type_precedence(sites[site], expected));
		}
	for (int i = 0; i < lengthof(unresolved); i++)
	{
		const GqlQuery *q = fixed_result_query("ctx25", psprintf(
			"MATCH (n:N) RETURN (%s)=(NULL) AS v", unresolved[i]));
		const GqlExpr *v = linitial(q->projections);

		VERIFY(!v->compound->right->value.comparison_null_type);
	}
}

/* §20.21 SR 1(b) and ID067. Operand repair can select either numeric
 * family. The exact result still has the request's fixed quotient scale. */
static void
check_open_quotient_descriptor(void)
{
	static const char source[] =
		"MATCH (n:N) RETURN n.v/2 AS q, +(n.v/2) AS pos, -(+(n.v/2)) AS neg,"
		" (n.v/2)*(1/2) AS p, n.v/2+1 AS a, (n.v/2)*(1/2)-(1/2) AS d,"
		" CASE WHEN TRUE THEN n.v/2 ELSE NULL END AS qc, COALESCE(n.v/2,NULL) AS qk,"
		" CASE WHEN FALSE THEN n.v/2 ELSE NULL END AS qs";
	static const char sql[] =
		"SELECT array_agg(value.exact ORDER BY value.exact) = ARRAY[0.5,1]::numeric[]"
		" AND bool_and(scale(value.exact) = 1000 AND value.approximate IS NULL)"
		" AND bool_and(pos.exact = value.exact AND neg.exact = -value.exact AND"
		" scale(pos.exact) = 1000 AND scale(neg.exact) = 1000)"
		" AND bool_and(product.exact = value.exact/2 AND scale(product.exact) = 2000)"
		" AND bool_and(added.exact = value.exact+1 AND scale(added.exact) = 1000)"
		" AND bool_and(delta.exact = product.exact-0.5 AND scale(delta.exact) = 2000)"
		" AND bool_and(searched.exact = value.exact AND scale(searched.exact) = 1000)"
		" AND bool_and(abbreviated.exact = value.exact AND scale(abbreviated.exact) = 1000)"
		" AND bool_and(r.qs IS NULL)"
		" FROM gql.request($1) AS r(q gql.property_scalar, pos gql.property_scalar,"
		" neg gql.property_scalar, p gql.property_scalar, a gql.property_scalar, d gql.property_scalar,"
		" qc gql.property_scalar, qk gql.property_scalar, qs gql.property_scalar),"
		" LATERAL gql.unpack_numeric_scalar(r.q) AS value,"
		" LATERAL gql.unpack_numeric_scalar(r.pos) AS pos,"
		" LATERAL gql.unpack_numeric_scalar(r.neg) AS neg,"
		" LATERAL gql.unpack_numeric_scalar(r.p) AS product,"
		" LATERAL gql.unpack_numeric_scalar(r.a) AS added,"
		" LATERAL gql.unpack_numeric_scalar(r.d) AS delta,"
		" LATERAL gql.unpack_numeric_scalar(r.qc) AS searched,"
		" LATERAL gql.unpack_numeric_scalar(r.qk) AS abbreviated";
	static const char *const scopes[] = {"MATCH (n:N)", "MATCH (n:Missing)"};
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	bool		isnull;
	Datum		result;

	for (int i = 0; i < lengthof(scopes); i++)
	{
		const GqlQuery *query = fixed_result_query("ctx25", psprintf(
			"%s RETURN n.v/2 AS q,n.v+1 AS s,1/2 AS c,"
			" +(n.v/2) AS pos,-(+(n.v/2)) AS neg,(n.v/2)*(1/2) AS p,(1/2)*(1/2) AS cp,"
			" n.v/2+1 AS a,(n.v/2)*(1/2)-(1/2) AS d,"
			" CASE WHEN TRUE THEN n.v/2 ELSE NULL END AS qc,COALESCE(n.v/2,NULL) AS qk,"
			" CASE WHEN FALSE THEN n.v/2 ELSE NULL END AS qs",
			scopes[i]));
		const GqlValueType *row = query->sites->composite.result->element;
		const GqlValueType *quotient = checked_result_field(query, "q", GQL_TYPED_ANY, true, -1);
		const GqlValueType *sum = checked_result_field(query, "s", GQL_TYPED_ANY, true, -1);
		const GqlValueType *control = checked_result_field(query, "c", GQL_TYPED_DEC, true, 1000);
		const GqlValueType *product = checked_result_field(query, "p", GQL_TYPED_ANY, true, -1);
		const GqlValueType *product_control = checked_result_field(query, "cp", GQL_TYPED_DEC, true, 2000);
		const GqlValueType *exact = gql_type_component(gql_closed_field_type(row, "q"), GQL_TYPED_DEC);
		const GqlValueType *sum_exact = gql_type_component(gql_closed_field_type(row, "s"), GQL_TYPED_DEC);
		const GqlValueType *product_exact = gql_type_component(gql_closed_field_type(row, "p"), GQL_TYPED_DEC);

		VERIFY(!quotient->open && list_length(quotient->members) == 2);
		VERIFY(!sum->open && list_length(sum->members) == 2);
		VERIFY(gql_type_component(gql_closed_field_type(row, "q"), GQL_TYPED_FLOAT));
		VERIFY(exact && !gql_type_precedence(control, exact));
		VERIFY(sum_exact && sum_exact->scale == GQL_MAX_EXACT_SCALE);
		VERIFY(!gql_type_precedence(quotient, checked_result_field(query, "pos", GQL_TYPED_ANY, true, -1)));
		VERIFY(!gql_type_precedence(quotient, checked_result_field(query, "neg", GQL_TYPED_ANY, true, -1)));
		VERIFY(!product->open && list_length(product->members) == 2);
		VERIFY(gql_type_component(gql_closed_field_type(row, "p"), GQL_TYPED_FLOAT));
		VERIFY(product_exact && !gql_type_precedence(product_control, product_exact));
		VERIFY(!gql_type_precedence(quotient, checked_result_field(query, "a", GQL_TYPED_ANY, true, -1)));
		VERIFY(!gql_type_precedence(product, checked_result_field(query, "d", GQL_TYPED_ANY, true, -1)));
		VERIFY(!gql_type_precedence(quotient, checked_result_field(query, "qc", GQL_TYPED_ANY, true, -1)));
		VERIFY(!gql_type_precedence(quotient, checked_result_field(query, "qk", GQL_TYPED_ANY, true, -1)));
		VERIFY(!gql_type_precedence(quotient, checked_result_field(query, "qs", GQL_TYPED_ANY, true, -1)));
	}
	/* The named root MATCH is an extended-heading fixture, not a minimum program. */
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1) HAVING count(*)=1"
							 " AND bool_and(feature_id='GA04' AND character_position=1)",
							 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 1);
	/* §22.18 SR 2, 7–9. A dynamic quotient combined with NULL or
	 * an identical quotient needs GV65 at each choice, but no GV67. */
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1,'ctx25') HAVING"
							 " string_agg(feature_id || '@' || character_position, ',' ORDER BY character_position)"
							 " = 'GA04@1,GV65@129,GV65@176,GV65@204'",
							 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 1);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* §4.14.4.2–3, §20.21. The exact alternative of a quotient
 * does not acquire an open property's scale across a table boundary.
 * Compare the actual planned headings, including on an empty input. */
static void
check_choice_arithmetic_sites(void)
{
	static const struct
	{
		const char *value;
		int			scale;
		bool		integer_arm;
	} choices[] = {
		{"CASE WHEN n.b THEN n.i/2 ELSE n.j/4 END", GQL_EXACT_QUOTIENT_SCALE, false},
		{"CASE n.b WHEN TRUE THEN n.i/2 ELSE n.j/4 END", GQL_EXACT_QUOTIENT_SCALE, false},
		{"COALESCE(n.i/2,n.j/4)", GQL_EXACT_QUOTIENT_SCALE, false},
		{"CASE WHEN n.b THEN n.i+1 ELSE n.j+2 END", GQL_MAX_EXACT_SCALE, false},
		{"COALESCE(n.i*2,n.j*4)", GQL_MAX_EXACT_SCALE, false},
		{"CASE WHEN n.b THEN n.i+0 ELSE CHAR_LENGTH('a') END", GQL_MAX_EXACT_SCALE, true},
		{"CASE WHEN n.b THEN CAST(n.i AS INT) ELSE n.j+0 END", GQL_MAX_EXACT_SCALE, true},
		{"COALESCE(n.i+0,CAST(NULL AS INT64))", GQL_MAX_EXACT_SCALE, true}
	};
	static const struct
	{
		const char *pattern;
		int			extra;
	} ops[] = {{"+(%s)", 0}, {"(%s)-1", 0}, {"(%s)*1.25", 2}, {"(%s)+1e0", -1}};
	static const char *const scopes[] = {"MATCH (n:N) RETURN ", "MATCH (n:Missing) RETURN "};

	for (int i = 0; i < lengthof(scopes); i++)
		for (int j = 0; j < lengthof(choices); j++)
			for (int k = 0; k < lengthof(ops); k++)
			{
				const char *direct = psprintf("%s%s AS v", scopes[i], fixture_value(ops[k].pattern, choices[j].value));
				const char *next = psprintf("%s%s AS x NEXT RETURN %s AS v", scopes[i], choices[j].value,
											fixture_value(ops[k].pattern, "x"));
				bool		floating = ops[k].extra < 0;
				uint32		family = floating ? GQL_TYPED_FLOAT : GQL_TYPED_ANY;
				const GqlValueType *left = checked_result_field(fixed_result_query("ctx25", direct),
															   "v", family, true, floating ? 10 : -1);
				const GqlValueType *right = checked_result_field(fixed_result_query("ctx25", next),
																"v", family, true, floating ? 10 : -1);

				VERIFY(!gql_type_precedence(left, right));
				/* SR 2 preserves the primary's entire union, including
				 * the static scale-zero partition. A binary operation
				 * combines the exact alternatives under SR 1 instead. */
				for (int side = 0; !floating && side < 2; side++)
				{
					const GqlValueType *type = side ? right : left;
					bool		zero = choices[j].integer_arm && k == 0;
					const GqlValueType *exact;
					const GqlValueType *approx;

					VERIFY(!type->open && list_length(type->members) == (zero ? 3 : 2));
					if (zero)
					{
						const GqlValueType *first = linitial(type->members);

						VERIFY(first->family == GQL_TYPED_DEC && first->nullable);
						VERIFY(first->bounds.kind == GQL_BOUND_NONE && first->scale == 0);
					}
					exact = zero ? lsecond(type->members) : linitial(type->members);
					approx = llast(type->members);
					VERIFY(exact->family == GQL_TYPED_DEC && exact->nullable && exact->bounds.kind == GQL_BOUND_NONE);
					VERIFY(exact->scale == (choices[j].scale == GQL_MAX_EXACT_SCALE ?
											GQL_MAX_EXACT_SCALE : choices[j].scale + ops[k].extra));
					VERIFY(approx->family == GQL_TYPED_FLOAT && approx->nullable && approx->scale == 10);
				}
			}
}

/* §4.14.4.3 L1.3–4, §20.21 SR 1. Only exact/exact pairs
 * contribute an exact scale. Check both operand orders independently
 * of the selected values, including on an empty input. */
static void
check_dyadic_choice_sites(void)
{
	static const char *const choices[] = {
		"CASE WHEN n.b THEN n.i/2 ELSE 1e0 END",
		"COALESCE(n.j/2,1e0)",
		"CASE n.b WHEN TRUE THEN n.i/2 ELSE n.j/4*1.25 END",
		"COALESCE(n.j/2*1.234,n.i/2)",
		"(n.i/2)*(n.j/2)",
		"n.i+1"
	};
	static const struct
	{
		int			x;
		int			y;
		char		op;
		int			scale;
	} pairs[] = {
		{0, 1, '*', 2000}, {0, 1, '+', 1000}, {0, 1, '-', 1000},
		{2, 4, '+', 2000}, {2, 4, '-', 2000}, {3, 4, '+', 2000}, {3, 4, '-', 2000},
		{2, 3, '/', 1000}, {0, 5, '*', GQL_MAX_EXACT_SCALE}
	};
	static const char *const scopes[] = {"MATCH (n:N) RETURN ", "MATCH (n:Missing) RETURN "};

	for (int i = 0; i < lengthof(scopes); i++)
		for (int j = 0; j < lengthof(pairs); j++)
			for (int swap = 0; swap < 2; swap++)
			{
				const char *x = choices[swap ? pairs[j].y : pairs[j].x];
				const char *y = choices[swap ? pairs[j].x : pairs[j].y];
				const char *direct = psprintf("%s(%s)%c(%s) AS v", scopes[i], x, pairs[j].op, y);
				const char *next = psprintf("%s%s AS a,%s AS b NEXT RETURN a%cb AS v",
											 scopes[i], x, y, pairs[j].op);
				const GqlValueType *a = checked_result_field(fixed_result_query("ctx25", direct),
															  "v", GQL_TYPED_ANY, true, -1);
				const GqlValueType *b = checked_result_field(fixed_result_query("ctx25", next),
															  "v", GQL_TYPED_ANY, true, -1);
				const GqlValueType *exact;

				VERIFY(!gql_type_precedence(a, b));
				VERIFY(!a->open && list_length(a->members) == 2);
				exact = linitial(a->members);
				VERIFY(exact->family == GQL_TYPED_DEC && exact->scale == pairs[j].scale);
				VERIFY(((GqlValueType *) lsecond(a->members))->family == GQL_TYPED_FLOAT);
			}
}

/* Type precedence and the public descriptor do not expose a pending
 * exact scale. For an integer CAST both the scale and its status matter. */
static void
check_integer_site(const GqlValueType *type, const char *name, int precision, bool nullable)
{
	GqlNumericDescriptor d;

	VERIFY(type && !type->deferred_exact_scale && type->scale == 0);
	VERIFY(gql_numeric_descriptor(type, &d) && d.nullable == nullable);
	VERIFY(!strcmp(d.base, "EXACT NUMERIC DATA") && !strcmp(d.preferred, name));
	VERIFY(d.radix == 2 && d.precision == precision && d.scale == 0);
}

/* §§4.16.5.1, 20.8 SR 6 and 20.21 SR 2. The SQL carrier alone
 * cannot distinguish an unresolved exact scale from a signed integer.
 * Check the projected type before and after a statement boundary. */
static void
check_integer_property_sites(void)
{
	static const char *const inputs[] = {"MATCH (n:N) RETURN ", "MATCH (n:Missing) RETURN "};
	static const char *const operations[] = {"", "+", "-", "ABS", "MIN", "MAX"};
	static const struct
	{
		const char *target;
		const char *preferred;
		int			precision;
	} casts[] = {{"INT", "INT32", 31}, {"INT64", "INT64", 63}, {"INT16", "INT16", 15}};

	for (int i = 0; i < lengthof(inputs); i++)
		for (int j = 0; j < lengthof(casts); j++)
			for (int k = 0; k < lengthof(operations); k++)
			{
				const char *op = operations[k];
				char	   *cast = psprintf("CAST(n.v AS %s)", casts[j].target);
				char	   *direct = psprintf("%s%s(%s) AS v", inputs[i], op, cast);
				char	   *next = psprintf("%s%s AS x NEXT RETURN %s(x) AS v", inputs[i], cast, op);
				GqlQuery   *q = fixed_result_query("ctx25", next);
				const GqlValueType *input = checked_result_field(q->select_input, "x", GQL_TYPED_DEC, true, 0);
				const GqlValueType *a = checked_result_field(fixed_result_query("ctx25", direct),
															  "v", GQL_TYPED_DEC, true, 0);
				const GqlValueType *b = checked_result_field(q, "v", GQL_TYPED_DEC, true, 0);

				VERIFY(!gql_type_precedence(a, input) && !gql_type_precedence(a, b));
				check_integer_site(a, casts[j].preferred, casts[j].precision, true);
				check_integer_site(b, casts[j].preferred, casts[j].precision, true);
				check_integer_site(input, casts[j].preferred, casts[j].precision, true);
			}
}

/* §20.7 GR 2. Check the target of the implicit cast independently
 * of the selected value and of the public SQL result carrier. */
static void
check_case_rounding_sites(void)
{
	static const char *const scopes[] = {"MATCH (n:N) RETURN ", "MATCH (n:Missing) RETURN "};
	static const char *const tails[] = {"", " WHEN FALSE THEN n.s", " WHEN FALSE THEN n.i/2"};

	for (int i = 0; i < lengthof(scopes); i++)
		for (int j = 0; j < lengthof(tails); j++)
		{
			char	   *src = psprintf("%sCASE WHEN n.b THEN 9007199254740993%s ELSE 1e0 END",
									   scopes[i], tails[j]);
			char	   *direct = psprintf("%s AS v", src);
			char	   *next = psprintf("%s AS x NEXT RETURN x AS v", src);
			const GqlValueType *a = checked_result_field(fixed_result_query("ctx25", direct), "v",
														  j ? GQL_TYPED_ANY : GQL_TYPED_FLOAT, j != 0, j ? -1 : 10);
			const GqlValueType *b = checked_result_field(fixed_result_query("ctx25", next), "v",
														  a->family, a->nullable, a->scale);

			VERIFY(!gql_type_precedence(a, b));
			if (j)
			{
				const GqlValueType *exact;
				const GqlValueType *approx;

				VERIFY(!a->open && list_length(a->members) == (j == 1 ? 4 : 2));
				exact = list_nth(a->members, j == 1 ? 1 : 0);
				approx = list_nth(a->members, j == 1 ? 2 : 1);
				VERIFY(exact->family == GQL_TYPED_DEC && exact->bounds.kind == GQL_BOUND_NONE);
				VERIFY(exact->scale == (j == 1 ? GQL_MAX_EXACT_SCALE : 1000));
				VERIFY(approx->family == GQL_TYPED_FLOAT && approx->scale == 10);
			}
		}
}

/* §§20.21 SR 1, 22.18 SR 6–9 and 22.19 SR 4 d). Inspect the
 * arithmetic arms before combining them. Static numeric results form
 * one partition. Already dynamic results supply their own members. */
static void
check_combined_arithmetic_sites(void)
{
	static const char *const scopes[] = {"MATCH (n:N) RETURN ", "MATCH (n:Missing) RETURN "};
	static const char *const choices[] = {
		"CASE WHEN n.b THEN 1.2 ELSE 1.234 END",
		"CASE n.i WHEN 7 THEN 1.2 ELSE 1.234 END",
		"COALESCE(1.2,1.234)", "CAST(1.2 AS DECIMAL(6,3))", "1.234"
	};
	static const struct
	{
		char		op;
		int			scales[4];
	} ops[] = {{'+', {1000, 1003, 1002, 1003}},
			   {'-', {1000, 1003, 1002, 1003}},
			   {'*', {2000, 2003, 2002, 2005}}};

	for (int i = 0; i < lengthof(scopes); i++)
		for (int j = 0; j < lengthof(ops); j++)
		{
			const char *prefix = scopes[i];
			char		op = ops[j].op;
			StringInfoData arms;
			StringInfoData dynamic;

			initStringInfo(&arms);
			initStringInfo(&dynamic);
			for (int k = 0; k < 4; k++)
			{
				char	   *pair = psprintf("(CAST(n.i AS INT)/2%s)%c(CAST(n.j AS INT)/2%s)",
											 k < 2 ? "" : "*1.25", op, k % 2 ? "*1.125" : "");
				char	   *q = psprintf("%s%s AS v", prefix, pair);

				checked_result_field(fixed_result_query("ctx25", q), "v", GQL_TYPED_DEC, true, ops[j].scales[k]);
				appendStringInfo(&arms, " WHEN n.i=%d THEN %s", k, pair);
				appendStringInfo(&dynamic, " WHEN n.i=%d THEN (n.i/2%s)%c(n.j/2%s)",
								 k, k < 2 ? "" : "*1.25", op, k % 2 ? "*1.125" : "");
			}
			for (int approx = 0; approx < 2; approx++)
			{
				char	   *q = psprintf("%sCASE%s ELSE %s END AS v", prefix, arms.data, approx ? "1e0" : "NULL");

				checked_result_field(fixed_result_query("ctx25", q), "v", approx ? GQL_TYPED_FLOAT : GQL_TYPED_DEC,
									 true, approx ? 10 : ops[j].scales[3]);
			}
			{
				char	   *q = psprintf("%sCASE%s ELSE NULL END AS v", prefix, dynamic.data);
				const GqlValueType *type = checked_result_field(fixed_result_query("ctx25", q),
																 "v", GQL_TYPED_ANY, true, -1);
				/* Addition and subtraction have two pairs at scale
				 * 1003. The union contains that declaration once. */
				int			count = op == '*' ? 4 : 3;
				static const int order[] = {0, 2, 1, 3};

				VERIFY(!type->open && list_length(type->members) == count + 1);
				for (int k = 0; k < count; k++)
				{
					const GqlValueType *member = list_nth(type->members, k);

					VERIFY(member->family == GQL_TYPED_DEC && member->scale == ops[j].scales[order[k]]);
				}
				VERIFY(((GqlValueType *) llast(type->members))->family == GQL_TYPED_FLOAT);
			}
			pfree(dynamic.data);
			pfree(arms.data);
			/* The inner static scale is 3, even if the first value
			 * was selected. The other operand remains dynamic. */
			for (int k = 0; k < lengthof(choices); k++)
			{
				char	   *q = psprintf("%s(%s)%c(n.i/2) AS v", prefix, choices[k], op);
				char	   *next = psprintf("%s%s AS x,n.i/2 AS y NEXT RETURN x%cy AS v", prefix, choices[k], op);
				const GqlValueType *a = checked_result_field(fixed_result_query("ctx25", q), "v", GQL_TYPED_ANY, true, -1);
				const GqlValueType *b = checked_result_field(fixed_result_query("ctx25", next), "v", GQL_TYPED_ANY, true, -1);
				const GqlValueType *exact;

				VERIFY(!gql_type_precedence(a, b));
				VERIFY(!a->open && list_length(a->members) == 2);
				exact = linitial(a->members);
				VERIFY(exact->family == GQL_TYPED_DEC && exact->scale == (op == '*' ? 1003 : 1000));
				VERIFY(((GqlValueType *) lsecond(a->members))->family == GQL_TYPED_FLOAT);
			}
		}
}

/* §22.18 SR 7–9. Identical dynamic result types contribute once,
 * irrespective of which numeric arm supplies the result. */
static void
check_open_quotient_choices(void)
{
	static const char projection[] =
		"RETURN n.v/2 AS q,CASE WHEN TRUE THEN n.v/2 ELSE n.v/4 END AS c_first,"
		" CASE WHEN FALSE THEN n.v/2 ELSE n.v/4 END AS c_last,"
		" COALESCE(n.v/2,n.v/4) AS chosen";
	static const char sql[] =
		"SELECT array_agg(q.exact ORDER BY q.exact) = ARRAY[0.5,1]::numeric[]"
		" AND bool_and(f.exact = q.exact AND l.exact = q.exact/2 AND c.exact = q.exact)"
		" AND bool_and(scale(f.exact) = 1000 AND scale(l.exact) = 1000 AND scale(c.exact) = 1000)"
		" FROM gql.request($1) AS r(q gql.property_scalar, c_first gql.property_scalar,"
		" c_last gql.property_scalar, chosen gql.property_scalar),"
		" LATERAL gql.unpack_numeric_scalar(r.q) q,"
		" LATERAL gql.unpack_numeric_scalar(r.c_first) f,"
		" LATERAL gql.unpack_numeric_scalar(r.c_last) l,"
		" LATERAL gql.unpack_numeric_scalar(r.chosen) c";
	static const char *const scopes[] = {"MATCH (n:N)", "MATCH (n:Missing)"};
	static const char *const names[] = {"c_first", "c_last", "chosen"};
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(psprintf("%s %s", scopes[0], projection));
	Datum		result;
	bool		isnull;

	for (int i = 0; i < lengthof(scopes); i++)
	{
		const GqlQuery *query = fixed_result_query("ctx25", psprintf("%s %s", scopes[i], projection));
		const GqlValueType *quotient = checked_result_field(query, "q", GQL_TYPED_ANY, true, -1);

		for (int j = 0; j < lengthof(names); j++)
			VERIFY(!gql_type_precedence(quotient, checked_result_field(query, names[j], GQL_TYPED_ANY, true, -1)));
	}
	/* Check each flagging entry point independently for this named fixture. */
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1) HAVING count(*)=1"
							 " AND bool_and(feature_id='GA04' AND character_position=1)",
							 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 1);
	/* §22.18 SR 2, 7–9. A dynamic quotient combined with NULL or
	 * an identical quotient needs GV65 at each choice, but no GV67. */
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1,'ctx25') HAVING"
							 " string_agg(feature_id || '@' || character_position, ',' ORDER BY character_position)"
							 " = 'GA04@1,GV65@31,GV65@84,GV65@137'",
							 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 1);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* An occurrence input can vary in value while its declaration remains
 * fixed across every arm using the shared probe. */
static void
check_shared_literal_null_sites(void)
{
	static const struct
	{
		const char *first;
		const char *second;
		uint32		family;
		int			scale;
	} cases[] = {
		{"1", "2", GQL_TYPED_DEC, 0},
		{"1.0", "2.0", GQL_TYPED_DEC, 1},
		{"1e0", "2e0", GQL_TYPED_FLOAT, -1},
		{"'a'", "'bb'", GQL_TYPED_STRING, -1}
	};
	static const char *const forms[] = {
		"(NULL) = %s", "%s = NULL", "CASE NULL WHEN = %s THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END"
	};

	for (int i = 0; i < lengthof(cases); i++)
		for (int form = 0; form < lengthof(forms); form++)
		{
			StringInfoData source;
			const char *first = fixture_value(forms[form], cases[i].first);
			const char *second = fixture_value(forms[form], cases[i].second);
			const GqlQuery *query;
			const GqlExpr *projection;
			const GqlExpr *probe;
			const GqlExpr *result;
			const GqlScalarExpr *peer;
			const GqlScalarExpr *null_operand;
			const GqlValueType *context;

			initStringInfo(&source);
			appendStringInfoString(&source, "RETURN CASE ");
			for (int j = 0; j < 260; j++)
				appendStringInfo(&source,
								 "WHEN EXISTS { MATCH (n:Missing) RETURN %s AS k } THEN FALSE "
								 "WHEN EXISTS { MATCH (n:Missing) RETURN %s AS k } THEN FALSE ", first, second);
			appendStringInfoString(&source, "ELSE TRUE END AS v");
			query = fixed_result_query("ctx25", source.data);
			projection = linitial(query->projections);
			VERIFY(projection->kind == GQL_EXPR_COMPOUND && projection->compound->kind == GQL_SCALAR_CASE);
			probe = projection->compound->left->reference;
			VERIFY(probe && probe->kind == GQL_EXPR_EXISTS && probe->exists_run);
			result = linitial(probe->exists_match->projections);
			VERIFY(result->kind == GQL_EXPR_COMPOUND);
			peer = form == 0 ? result->compound->right : result->compound->left;
			null_operand = form == 0 ? result->compound->left : result->compound->right;
			if (form == 2)
			{
				VERIFY(result->compound->kind == GQL_SCALAR_SIMPLE_CASE);
				peer = result->compound->right->left->right;
				null_operand = result->compound->left;
			}
			VERIFY(peer->kind == GQL_SCALAR_LITERAL &&
				   peer->value.occurrence_sql && peer->value.scalar_literal_slot);
			VERIFY(null_operand->kind == GQL_SCALAR_LITERAL);
			context = null_operand->value.comparison_null_type;
			VERIFY(context && context->family == cases[i].family && context->nullable);
			if (cases[i].scale >= 0)
				VERIFY(context->scale == cases[i].scale);
			if (form == 2)
				VERIFY(result->compound->right->otherwise->left->right->value.comparison_null_type == context);
			pfree(source.data);
		}
}

/* Compare the literal's contextual type with the separate RETURN
 * declaration made from the same parameter result arms. */
static void
check_reference_parameter_choices(void)
{
	static const struct
	{
		const char *peer;
		bool		nullable;
	} choices[] = {
		{"COALESCE($p,$p)", false},
		{"COALESCE($p,$q)", true},
		{"COALESCE($q,$p)", true},
		{"COALESCE($q,$q)", true},
		{"COALESCE(NULL,$p)", true},
		{"COALESCE($p,(NULL),$p)", true},
		{"COALESCE($p,NULL)", true},
		{"CASE WHEN TRUE THEN $p ELSE $p END", false},
		{"CASE FALSE WHEN TRUE THEN $q ELSE $p END", true},
		{"CASE FALSE WHEN TRUE THEN NULL ELSE $p END", true},
		{"CASE WHEN TRUE THEN $p ELSE (NULL) END", true},
		{"CASE WHEN FALSE THEN $p END", true},
		{"NULLIF($p,$q)", true},
		{"NULLIF($p,$p)", true},
		{"NULLIF($p,(NULL))", true},
		{"COALESCE(NULLIF($q,$p),CASE WHEN TRUE THEN $p END)", true}
	};
	static const struct
	{
		const char *match;
		const char *child_match;
		bool		nullable;
	} scopes[] = {
		{"MATCH (n:N)-[e:Arc]->()", NULL, false},
		{"MATCH (n:Missing)-[e:Arc]->()", NULL, false},
		{"OPTIONAL MATCH (n:N)-[e:Arc]->()", NULL, true},
		{"MATCH (n:N)-[e:Arc]->()", "MATCH (:N) ", false},
		{"OPTIONAL MATCH (n:N)-[e:Arc]->()", "MATCH (:Missing) ", true}
	};
	HASHCTL		ctl = {.keysize = GQL_IDENTIFIER_BUFSIZE, .entrysize = sizeof(GqlBoundParameter),
		.hcxt = CurrentMemoryContext};
	HTAB	   *parameters = hash_create("reference choice parameters", 3, &ctl,
										 HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);
	GqlBoundParameter *material = hash_search(parameters, "p", HASH_ENTER, NULL);
	GqlBoundParameter *typed = hash_search(parameters, "q", HASH_ENTER, NULL);
	GqlBoundParameter *untagged = hash_search(parameters, "untagged", HASH_ENTER, NULL);
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlGraphRef graph = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	GqlRootInput root = gql_root_input();

	untagged->value = (GqlValue) {0};
	for (int node = 0; node < 2; node++)
	{
		GqlElementReference element = {.system = 1, .database = 1, .graph = 1, .id = 1, .node = node != 0};
		Oid			carrier = gql_type_oid(node ? "node_reference" : "edge_reference");
		uint32		family = node ? GQL_TYPED_NODE : GQL_TYPED_EDGE;
		GqlQuery   *control;
		const GqlExpr *comparison;

		material->value = (GqlValue) {.bound_type = carrier, .bound_reference = true,
			.bound_value = PointerGetDatum(gql_pack_element_reference(&element))};
		typed->value = (GqlValue) {.bound_type = carrier, .bound_reference = true, .bound_isnull = true};
		for (int i = 0; i < lengthof(choices); i++)
		{
			const char *peer = choices[i].peer;
			const char *source = psprintf("RETURN %s AS v, (NULL) = (%s) AS l, (%s) = NULL AS r, "
										  "CASE NULL WHEN = %s THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS c",
										  peer, peer, peer, peer);
			GqlQuery   *query = gql_parse_query(source, NULL, parameters, &root);
			const GqlValueType *result;
			const GqlScalarExpr *test;
			const GqlValueType *left;
			const GqlValueType *right;

			VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
			check_linear_sites(query);
			result = checked_result_field(query, "v", family, choices[i].nullable, -1);
			comparison = list_nth(query->projections, 1);
			left = comparison->compound->left->value.comparison_null_type;
			comparison = list_nth(query->projections, 2);
			right = comparison->compound->right->value.comparison_null_type;
			VERIFY(left && right && left->nullable && right->nullable);
			VERIFY(gql_type_precedence(left, gql_type_variant(unconstify(GqlValueType *, result), true)) == 0);
			VERIFY(gql_type_precedence(left, right) == 0);
			comparison = list_nth(query->projections, 3);
			test = comparison->compound;
			VERIFY(test->kind == GQL_SCALAR_SIMPLE_CASE);
			left = test->left->value.comparison_null_type;
			VERIFY(left && left->family == family && left->nullable);
			VERIFY(test->right->otherwise->left->right->value.comparison_null_type == left);
		}
		control = gql_parse_query("RETURN (NULL) = COALESCE($p,$untagged) AS v, "
								  "(NULL) = NULLIF((NULL),$p) AS w", NULL, parameters, &root);
		VERIFY(gql_plan_query(control, &working, NULL, false, false, false, false, false, false, NULL));
		comparison = linitial(control->projections);
		VERIFY(!comparison->compound->left->value.comparison_null_type);
		comparison = lsecond(control->projections);
		VERIFY(comparison->compound->right->kind == GQL_SCALAR_NULLIF);
		{
			/* Only NULLIF's equality sees the reference parameter.
			 * Its ELSE leaves the outer comparison without a peer type. */
			const GqlValueType *outer = comparison->compound->left->value.comparison_null_type;
			const GqlValueType *inner = comparison->compound->right->left->value.comparison_null_type;

			VERIFY(outer && outer->family == GQL_TYPED_BOOL && outer->nullable);
			VERIFY(inner && inner->family == family && inner->nullable);
		}
		/* Both expressions compact away a NULL. Only the first has a
		 * written literal at every removed position. */
		for (int tagless = 0; tagless < 2; tagless++)
		{
			StringInfoData peer;
			GqlQuery   *query;
			const GqlExpr *output;
			const GqlValueType *context;

			initStringInfo(&peer);
			appendStringInfo(&peer, "COALESCE(%s,", tagless ? "$untagged" : "(NULL)");
			for (int i = 0; i < 520; i++)
				appendStringInfoString(&peer, "NULL,");
			appendStringInfoString(&peer, "$p,$p)");
			query = gql_parse_query(psprintf("RETURN %1$s AS v, (NULL) = (%1$s) AS c", peer.data),
									NULL, parameters, &root);
			VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
			output = linitial(query->projections);
			VERIFY(output->compound->coalesce_removed_null);
			VERIFY(output->compound->coalesce_removed_unresolved_null == (tagless != 0));
			comparison = lsecond(query->projections);
			context = comparison->compound->left->value.comparison_null_type;
			if (tagless)
				VERIFY(!context);
			else
			{
				checked_result_field(query, "v", family, true, -1);
				VERIFY(context && context->family == family && context->nullable);
			}
		}
		/* A unit extremum carries only its input's proven reference
		 * declaration into explicit and abbreviated comparisons. */
		{
			const char *name = node ? "n" : "e";
			const char *peers[] = {
				"MIN($p)", "MAX($q)",
				psprintf("MIN(COALESCE(%s,$p))", name),
				psprintf("MAX(CASE WHEN TRUE THEN $q ELSE %s END)", name),
				psprintf("MAX(COALESCE(%s,$untagged,$p))", name)
			};

			for (int i = 0; i < lengthof(peers); i++)
			{
				const char *peer = peers[i];
				const char *source = psprintf(
					"MATCH (n:N)-[e:Arc]->() RETURN (NULL) = %1$s AS l, %1$s = NULL AS r, "
					"CASE NULL WHEN = %1$s THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS c", peer);
				GqlQuery   *query = gql_parse_query(source, NULL, parameters, &root);
				const GqlScalarExpr *left;
				const GqlScalarExpr *right;
				const GqlScalarExpr *simple;
				const GqlValueType *context;

				VERIFY(gql_plan_query(query, &graph, NULL, false, false, false, false, false, false, NULL));
				left = ((GqlExpr *) linitial(query->projections))->compound;
				right = ((GqlExpr *) lsecond(query->projections))->compound;
				simple = ((GqlExpr *) lthird(query->projections))->compound;
				context = simple->left->value.comparison_null_type;
				VERIFY(simple->right->otherwise->left->right->value.comparison_null_type == context);
				if (i == lengthof(peers) - 1)
				{
					VERIFY(!context && !left->left->value.comparison_null_type &&
						   !right->right->value.comparison_null_type);
				}
				else
				{
					VERIFY(context && context->family == family && context->nullable);
					VERIFY(gql_type_precedence(context, left->left->value.comparison_null_type) == 0);
					VERIFY(gql_type_precedence(context, right->right->value.comparison_null_type) == 0);
				}
			}
		}
		for (int i = 0; i < lengthof(scopes); i++)
		{
			const char *name = node ? "n" : "e";
			const char *body = psprintf(
				"RETURN COALESCE(%s,$p) AS v, CASE WHEN TRUE THEN $p ELSE %s END AS w,"
				" (NULL) = COALESCE(%s,$p) AS c", name, name, name);
			const char *source = scopes[i].child_match ?
				psprintf("%s RETURN EXISTS { %s%s } AS hit", scopes[i].match, scopes[i].child_match, body) :
				psprintf("%s %s", scopes[i].match, body);
			GqlQuery   *query = gql_parse_query(source, NULL, parameters, &root);
			const GqlValueType *context;

			VERIFY(gql_plan_query(query, &graph, NULL, false, false, false, false, false, false, NULL));
			if (scopes[i].child_match)
				query = checked_exists_child(query);
			checked_result_field(query, "v", family, scopes[i].nullable, -1);
			checked_result_field(query, "w", family, scopes[i].nullable, -1);
			comparison = llast(query->projections);
			context = comparison->compound->left->value.comparison_null_type;
			VERIFY(context && context->family == family && context->nullable);

			if (scopes[i].child_match == NULL)
			{
				source = psprintf("%s RETURN MIN(COALESCE(%s,$p)) AS v, "
								  "MAX(CASE WHEN TRUE THEN $p ELSE %s END) AS w, "
								  "MAX(NULLIF(%s,$p)) AS x",
								  scopes[i].match, name, name, name);
				query = gql_parse_query(source, NULL, parameters, &root);
				VERIFY(gql_plan_query(query, &graph, NULL, false, false, false, false, false, false, NULL));
				checked_result_field(query, "v", family, scopes[i].nullable, -1);
				checked_result_field(query, "w", family, scopes[i].nullable, -1);
				checked_result_field(query, "x", family, true, -1);
			}
		}
	}
}

/* §20.4 SR 3. Use the request dictionary and check the descriptor before
 * SQL delivery widens the value or erases a typed NULL's family. */
static void
check_parameter_sites(void)
{
	const GqlPropertyScalar embedded_zero = {.kind = GQL_PROPERTY_STRING,
		.value.string = {.bytes = "a\0b", .length = 3, .characters = 3}};
	const GqlPropertyScalar plain = {.kind = GQL_PROPERTY_STRING,
		.value.string = {.bytes = "ab", .length = 2, .characters = 2}};
	Jsonb	   *exact = DatumGetJsonbP(DirectFunctionCall1(jsonb_in, CStringGetDatum("450.2300")));
	bytea	   *string = gql_pack_property_scalar(&embedded_zero);
	const struct
	{
		GqlValue	value;
		uint32		family;
		int			scale;
		int			signed_width;
	} inputs[] = {
		{{.bound_type = BOOLOID, .bound_value = BoolGetDatum(false)}, GQL_TYPED_BOOL, -1, 0},
		{{.bound_type = BOOLOID, .bound_isnull = true}, GQL_TYPED_BOOL, -1, 0},
		{{.literal = exact}, GQL_TYPED_DEC, 4, 0},
		{{.bound_type = NUMERICOID, .bound_exact_scale = 4, .bound_isnull = true}, GQL_TYPED_DEC, 4, 0},
		{{.bound_type = INT4OID, .bound_value = Int32GetDatum(-7)}, GQL_TYPED_DEC, 0, 32},
		{{.bound_type = INT4OID, .bound_isnull = true}, GQL_TYPED_DEC, 0, 32},
		{{.approximate = true, .float_value = -0.0}, GQL_TYPED_FLOAT, 10, 0},
		{{.bound_type = FLOAT8OID, .bound_isnull = true}, GQL_TYPED_FLOAT, 10, 0},
		{{.string_scalar = string}, GQL_TYPED_STRING, -1, 0},
		{{.bound_type = gql_type_oid("property_scalar"), .bound_isnull = true}, GQL_TYPED_STRING, -1, 0},
		{{.bound_type = gql_type_oid("node_reference"), .bound_isnull = true, .bound_reference = true},
			GQL_TYPED_NODE, -1, 0},
		{{.bound_type = gql_type_oid("edge_reference"), .bound_isnull = true, .bound_reference = true},
			GQL_TYPED_EDGE, -1, 0}
	};
	static const char *const projections[] = {
		"RETURN $p AS v",
		"RETURN $p AS x NEXT RETURN x AS v",
		"RETURN $p AS x NEXT RETURN x AS y NEXT RETURN y AS v",
		"LET x = $p RETURN x AS v",
		"USE ctx25 MATCH (n:N) RETURN $p AS v",
		"USE ctx25 MATCH (n:N) WHERE n.v IS NOT NULL RETURN $p AS x NEXT RETURN x AS v"
	};
	static const struct
	{
		const char *query;
		bool		empty_group;
		bool		numeric_only;
	} extrema[] = {
		{"RETURN MIN($p) AS v", false, false},
		{"RETURN $p AS x NEXT RETURN MAX(x) AS v", false, false},
		{"USE ctx25 MATCH (n:N) RETURN MIN($p) AS v", false, false},
		{"USE ctx25 MATCH (n:Missing) RETURN MIN($p) AS v GROUP BY ()", true, false},
		{"RETURN +$p AS v", false, true},
		{"RETURN -($p) AS v", false, true},
		{"RETURN -(+($p)) AS v", false, true},
		{"RETURN +MIN($p) AS v", false, true},
		{"USE ctx25 MATCH (n:N) RETURN -MAX($p) AS v", false, true},
		{"USE ctx25 OPTIONAL MATCH (n:Missing) RETURN +MIN($p) AS v", false, true},
		{"USE ctx25 MATCH (n:Missing) RETURN +MIN($p) AS v", false, true}
	};
	static const char *const choices[] = {
		"CASE WHEN n.v=1 THEN $p WHEN n.v=2 THEN $plain ELSE $missing END",
		"CASE n.v WHEN 1 THEN $p WHEN 2 THEN $plain ELSE $missing END"
	};
	const GqlValue exact_inputs[] = {
		{.literal = exact},
		{.bound_type = NUMERICOID, .bound_exact_scale = 4, .bound_isnull = true},
		{0}
	};
	static const struct
	{
		const char *query;
		bool		input_sort;
		bool		signed_parameter;
	} comparisons[] = {
		{"RETURN (NULL)=$p AS v,$p AS pvt", false, false},
		{"RETURN CASE NULL WHEN $p THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v,$p AS pvt", false, false},
		{"USE ctx25 MATCH (n:N) ORDER BY (NULL)=$p RETURN TRUE AS v,$p AS pvt", true, false},
		{"USE ctx25 MATCH (n:N) ORDER BY NULLIF((NULL),$p) RETURN TRUE AS v,$p AS pvt", true, false},
		{"USE ctx25 MATCH (n:N) ORDER BY NULLIF((NULL),-($p)) RETURN TRUE AS v,$p AS pvt", true, true}
	};
	HASHCTL		ctl = {.keysize = GQL_IDENTIFIER_BUFSIZE, .entrysize = sizeof(GqlBoundParameter),
		.hcxt = CurrentMemoryContext};
	HTAB	   *parameters = hash_create("result site parameters", 3, &ctl,
										 HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);
	GqlBoundParameter *entry = hash_search(parameters, "p", HASH_ENTER, NULL);
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlRootInput root = gql_root_input();

	for (int i = 0; i < lengthof(inputs); i++)
	{
		int			count = lengthof(projections);

		entry->value = inputs[i].value;
		if (gql_is_numeric_family(inputs[i].family) || inputs[i].family == GQL_TYPED_STRING)
			count += lengthof(extrema);
		for (int j = 0; j < count; j++)
		{
			int			extremum = j - (int) lengthof(projections);
			const char *gql = extremum < 0 ? projections[j] : extrema[extremum].query;
			bool		nullable = inputs[i].value.bound_isnull ||
				(extremum >= 0 && extrema[extremum].empty_group);
			GqlQuery   *query;
			const GqlValueType *field;

			if (extremum >= 0 && extrema[extremum].numeric_only && !gql_is_numeric_family(inputs[i].family))
				continue;
			query = gql_parse_query(gql, NULL, parameters, &root);
			VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
			VERIFY(query->sites);
			check_linear_sites(query);
			field = checked_result_field(query, "v", inputs[i].family, nullable, inputs[i].scale);
			if (inputs[i].signed_width)
				VERIFY(field->bounds.kind == GQL_BOUND_SIGNED && field->bounds.upper == inputs[i].signed_width);
		}
	}
	/* §21.2 SR 67. A typed peer supplies its PVT even when its payload
	 * is NULL. A host NULL without a type tag supplies no declaration. */
	for (int i = 0; i <= lengthof(inputs); i++)
	{
		bool		untagged = i == lengthof(inputs);

		entry->value = untagged ? (GqlValue) {0} : inputs[i].value;
		for (int j = 0; j < lengthof(comparisons); j++)
		{
			GqlQuery   *query;
			const GqlExpr *expr;
			const GqlScalarExpr *scalar;
			const GqlValueType *context;

			if (comparisons[j].signed_parameter && (untagged || !gql_is_numeric_family(inputs[i].family)))
				continue;
			query = gql_parse_query(comparisons[j].query, NULL, parameters, &root);
			VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
			expr = linitial(query->projections);
			if (comparisons[j].input_sort)
			{
				const List *order = query->input_page.order_by;
				const GqlOrderKey *key;

				if (order == NIL && query->nmatch_clauses)
					order = query->match_clauses[0].page_after.order_by;
				VERIFY(list_length(order) == 1);
				key = linitial(order);
				expr = key->expr;
				VERIFY(expr && expr->kind == GQL_EXPR_COMPOUND);
				if (expr->compound->kind == GQL_SCALAR_NULLIF)
				{
					const GqlValueType *result;

					VERIFY(key->sites);
					result = gql_projection_site_type(expr, key->sites->key.record, true);
					VERIFY(result && result->family == GQL_TYPED_BOOL && result->nullable);
				}
			}
			VERIFY(expr->kind == GQL_EXPR_COMPOUND);
			scalar = expr->compound;
			VERIFY(scalar->left && scalar->left->kind == GQL_SCALAR_LITERAL && scalar->right);
			context = scalar->left->value.comparison_null_type;
			if (untagged)
				VERIFY(!context);
			else
			{
				const GqlValueType *peer = checked_result_field(query, "pvt", inputs[i].family,
																 inputs[i].value.bound_isnull, inputs[i].scale);

				VERIFY(context && context->nullable &&
					   gql_type_precedence(context, gql_type_variant(unconstify(GqlValueType *, peer), true)) == 0);
			}
			if (scalar->kind == GQL_SCALAR_SIMPLE_CASE)
			{
				const GqlScalarExpr *arm = scalar->right;
				const GqlScalarExpr *test;

				VERIFY(arm && arm->left && arm->left->right && arm->continues_conditional);
				test = arm->otherwise->left;
				VERIFY(arm->left->right->value.bound_parameter &&
					   !arm->left->right->value.comparison_null_type);
				VERIFY(test->kind == GQL_SCALAR_COMPARE && test->right->kind == GQL_SCALAR_LITERAL);
				VERIFY(test->right->value.comparison_null_type == context);
			}
			else
			{
				const GqlScalarExpr *parameter = scalar->right;

				if (comparisons[j].signed_parameter)
				{
					VERIFY(parameter->kind == GQL_SCALAR_SUBTRACT && parameter->left && !parameter->right);
					parameter = parameter->left;
				}
				VERIFY(parameter->value.bound_parameter && !parameter->value.comparison_null_type);
			}
		}
	}
	/* §§20.7 and 20.21. A computed peer carries the exact parameter's scale,
	 * while a host NULL without a declared type supplies no context. */
	{
		static const char *const computed[] = {
			"RETURN (NULL) = 2 * $p AS v",
			"RETURN (NULL) = CASE WHEN TRUE THEN $p ELSE 3 END AS v",
			"RETURN (NULL) = -(CASE WHEN TRUE THEN $p ELSE 3 END) AS v",
			"RETURN (NULL) = MIN($p) AS v"
		};

		for (int i = 0; i < lengthof(exact_inputs); i++)
		{
			entry->value = exact_inputs[i];
			for (int j = 0; j < lengthof(computed); j++)
			{
				GqlQuery   *query = gql_parse_query(computed[j], NULL, parameters, &root);
				const GqlExpr *expr;
				const GqlValueType *context;

				VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
				expr = linitial(query->projections);
				VERIFY(expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_COMPARE);
				VERIFY(expr->compound->left->kind == GQL_SCALAR_LITERAL);
				context = expr->compound->left->value.comparison_null_type;
				if (!OidIsValid(entry->value.bound_type) && !entry->value.literal)
					VERIFY(!context);
				else
					VERIFY(context && context->family == GQL_TYPED_DEC && context->scale == 4 && context->nullable);
			}
		}
	}
	/* §20.24 SR 1 and GR 1 c. The current heading becomes
	 * nullable when the length is a typed NULL and the source is material. */
	entry->value = (GqlValue) {.string_scalar = string};
	{
		GqlBoundParameter *length = hash_search(parameters, "len", HASH_ENTER, NULL);
		const char *gql = "RETURN $p AS src,LEFT($p,$len) AS cut,RIGHT($p,$len) AS tail";

		for (int i = 0; i < 2; i++)
		{
			bool		null_length = i != 0;
			GqlQuery   *query;

			length->value = (GqlValue) {.bound_type = INT4OID, .bound_value = Int32GetDatum(1),
									   .bound_isnull = null_length};
			query = gql_parse_query(gql, NULL, parameters, &root);
			VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
			check_linear_sites(query);
			checked_result_field(query, "src", GQL_TYPED_STRING, false, -1);
			checked_result_field(query, "cut", GQL_TYPED_STRING, null_length, -1);
			checked_result_field(query, "tail", GQL_TYPED_STRING, null_length, -1);
		}
	}
	entry = hash_search(parameters, "plain", HASH_ENTER, NULL);
	entry->value = (GqlValue) {.string_scalar = gql_pack_property_scalar(&plain)};
	entry = hash_search(parameters, "missing", HASH_ENTER, NULL);
	entry->value = (GqlValue) {.bound_type = gql_type_oid("property_scalar"), .bound_isnull = true};
	for (int i = 0; i < lengthof(choices); i++)
	{
		const char *gql = psprintf("USE ctx25 MATCH (n:N) RETURN %s AS v ORDER BY v", choices[i]);
		GqlQuery   *query = gql_parse_query(gql, NULL, parameters, &root);
		GqlQueryPlan *plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
		const List *order;
		const GqlOrderKey *key;
		const GqlValueType *field;
		const GqlValueType *key_field;

		VERIFY(plan && query->sites);
		field = checked_result_field(query, "v", GQL_TYPED_STRING, true, -1);
		order = plan->projected_order ? plan->projected_order : query->result_page.order_by;
		VERIFY(list_length(order) == 1);
		key = linitial(order);
		VERIFY(key->sites);
		key_field = gql_closed_field_type(key->sites->key.record, "v");
		VERIFY(key_field && !gql_type_precedence(key_field, field));
	}
	entry = hash_search(parameters, "p", HASH_FIND, NULL);
	VERIFY(entry);
	entry->value = (GqlValue) {.bound_type = gql_type_oid("property_scalar"), .bound_isnull = true};
	entry = hash_search(parameters, "b", HASH_ENTER, NULL);
	entry->value = (GqlValue) {.bound_type = BOOLOID, .bound_value = BoolGetDatum(false)};
	entry = hash_search(parameters, "guard", HASH_ENTER, NULL);
	entry->value = (GqlValue) {.bound_type = BOOLOID, .bound_value = BoolGetDatum(true)};
	for (int i = 0; i < 2; i++)
	{
		const char *gql = psprintf("USE ctx25 MATCH (p:N) RETURN EXISTS { MATCH (p),(m:%s) "
								   "WHERE $guard RETURN $b AS cb,$p AS cs } AS present,$p AS s,$b AS b",
								   i ? "Missing" : "N");
		GqlQuery   *query = gql_parse_query(gql, NULL, parameters, &root);
		GqlQuery   *child;
		const GqlValueType *row;
		const GqlValueType *outer;
		const GqlValueType *string_type;
		const GqlValueType *bool_type;

		VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
		check_linear_sites(query);
		child = checked_exists_child(query);
		row = child->sites->composite.result->element;
		outer = gql_closed_field_type(child->sites->composite.input.record, "p");
		VERIFY(outer && outer->family == GQL_TYPED_NODE && !outer->nullable);
		VERIFY(list_length(row->fields) == 2);
		VERIFY(strcmp(((GqlTypeField *) linitial(row->fields))->name, "cb") == 0);
		VERIFY(strcmp(((GqlTypeField *) lsecond(row->fields))->name, "cs") == 0);
		string_type = checked_result_field(query, "s", GQL_TYPED_STRING, true, -1);
		bool_type = checked_result_field(query, "b", GQL_TYPED_BOOL, false, -1);
		VERIFY(!gql_type_precedence(string_type, checked_result_field(child, "cs", GQL_TYPED_STRING, true, -1)));
		VERIFY(!gql_type_precedence(bool_type, checked_result_field(child, "cb", GQL_TYPED_BOOL, false, -1)));
		checked_result_field(query, "present", GQL_TYPED_BOOL, false, -1);
	}
	/* Follow the ordinary MATCH projection's argument number to the
	 * three parameter arrays before SPI coerces the result. */
	entry = hash_search(parameters, "bn", HASH_ENTER, NULL);
	entry->value = (GqlValue) {.bound_type = BOOLOID, .bound_isnull = true};
	{
		static const char gql[] = "USE ctx25 MATCH (n:N) RETURN "
			"$b IS NULL AS b,$plain IS NULL AS s,$bn IS NULL AS bn,$p IS NULL AS sn";
		const Oid	string_type = gql_type_oid("property_scalar");
		const Oid	types[] = {BOOLOID, string_type, BOOLOID, string_type};
		const char nulls[] = {' ', ' ', 'n', 'n'};
		const GqlBoundParameter *plain_entry = hash_search(parameters, "plain", HASH_FIND, NULL);
		GqlQuery   *query = gql_parse_query(gql, NULL, parameters, &root);
		GqlQueryPlan *plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
		const Datum values[] = {BoolGetDatum(false), PointerGetDatum(plain_entry->value.string_scalar), 0, 0};
		ListCell   *cell;
		int			previous = -1;

		VERIFY(plan && list_length(query->projections) == lengthof(types));
		foreach(cell, query->projections)
		{
			const GqlExpr *projection = lfirst(cell);
			const GqlScalarExpr *test = projection->compound;
			const GqlScalarExpr *leaf;
			int			i = foreach_current_index(cell);
			int			slot;

			VERIFY(test && test->kind == GQL_SCALAR_IS_TEST);
			leaf = test->left;
			VERIFY(leaf && leaf->kind == GQL_SCALAR_LITERAL && leaf->value.bound_parameter);
			VERIFY(leaf->argument > 0);
			slot = plan->result_args + leaf->argument - 1;
			VERIFY(slot > previous && slot < plan->nargs);
			VERIFY(plan->types[slot] == types[i] && plan->nulls[slot] == nulls[i]);
			VERIFY(plan->values[slot] == values[i]);
			previous = slot;
		}
	}
	hash_destroy(parameters);
}

/* Compare the declarations at actual comparison inputs after arithmetic
 * is captured or compressed into a literal addition replay. */
static void
check_replayed_arithmetic_context(void)
{
	Jsonb	   *exact = DatumGetJsonbP(DirectFunctionCall1(jsonb_in, CStringGetDatum(psprintf("1.%0481d", 0))));
	const struct
	{
		const char *prefix;
		const char *seed;
		const char *term;
		GqlValue	value;
		int			scale;
		int			captured_terms;
		int			repetitions;
	} cases[] = {
		{"", "$q", "*$p", {.literal = exact}, 1001, 1, 520},
		{"", "$q", "*$p", {.bound_type = NUMERICOID, .bound_exact_scale = 481, .bound_isnull = true}, 1001, 1, 520},
		{"", "$q", "+$p", {.literal = exact}, 481, 1, 520},
		{"", "$q", "+$p", {.bound_type = NUMERICOID, .bound_exact_scale = 481, .bound_isnull = true}, 481, 1, 520},
		{"", "$p", "+$q", {0}, -1, 1, 520},
		{"", "$q", "+$p", {0}, -1, 1, 520},
		{"", "$q", "*$p", {.bound_type = NUMERICOID, .bound_exact_scale = GQL_MAX_EXACT_SCALE - 519,
			.bound_isnull = true}, GQL_MAX_EXACT_SCALE + 1, 1, 520},
		{"", "$q", "*$p", {.bound_type = NUMERICOID, .bound_exact_scale = GQL_MAX_EXACT_SCALE - 518,
			.bound_isnull = true}, GQL_MAX_EXACT_SCALE + 2, 1, 520},
		{"USE ctx25 MATCH (n:N) ", "n.v", "+$p", {0}, -1, 1, 520},
		{"", "$q", "+ -2", {.literal = exact}, 481, 0, 520},
		{"", "$q", "+ -2", {.bound_type = NUMERICOID, .bound_exact_scale = 481, .bound_isnull = true}, 481, 0, 520},
		{"", "$q", "+8/-2", {.literal = exact}, 1000, 0, 520},
		{"", "$q", "+8/-2", {.bound_type = NUMERICOID, .bound_exact_scale = 481, .bound_isnull = true}, 1000, 0, 520},
		{"", "$q", "+8/-2", {0}, -1, 0, 520},
		{"", "$q", "+ -2", {.approximate = true, .float_value = 1.0}, 10, 0, 520},
		{"", "$q", "+8/-2", {.bound_type = FLOAT8OID, .bound_isnull = true}, 10, 0, 520},
		{"", "$p", "*$p*$q", {.approximate = true, .float_value = 1.0}, 10, 2, 520},
		{"", "$p", "*$p*$q", {.bound_type = FLOAT8OID, .bound_isnull = true}, 10, 2, 520},
		{"", "$q", "+$p", {.approximate = true, .float_value = 1.0}, 10, 1, 520},
		{"", "$q", "/$p", {.bound_type = FLOAT8OID, .bound_isnull = true}, 10, 1, 520},
		{"", "$f", "+$q", {0}, -1, 1, 520},
		{"USE ctx25 MATCH (n:N) ", "$f", "+n.v", {0}, 10, 1, 2},
		{"USE ctx25 MATCH (n:N) ", "$f", "+n.v", {0}, 10, 1, 520},
		{"USE ctx25 MATCH (n:N) ", "$q", "+n.v", {.bound_type = FLOAT8OID, .bound_isnull = true}, 10, 1, 2},
		{"USE ctx25 MATCH (n:N) ", "n.v", "*$q", {.approximate = true, .float_value = 1.0}, 10, 1, 520},
		{"USE ctx25 MATCH (n:N) ", "n.v", "*$q", {.bound_type = FLOAT8OID, .bound_isnull = true}, 10, 1, 520},
		{"USE ctx25 MATCH (n:N) ", "$q", "+n.v", {.literal = exact}, -1, 1, 2},
		{"USE ctx25 MATCH (n:N) ", "$q", "+n.v", {0}, -1, 1, 2},
		{"USE ctx25 MATCH (n:N) ", "$f", "+n.v+n.missing", {0}, 10, 2, 260},
		{"USE ctx25 MATCH (n:N) ", "$f", "+n.v*n.v+n.v", {0}, 10, 2, 260},
		{"USE ctx25 MATCH (n:N) ", "$f", "*n.v/n.v", {0}, 10, 1, 260},
		{"USE ctx25 MATCH (n:N) ", "n.v", "*$q*n.v", {.approximate = true, .float_value = 1.0}, 10, 2, 260},
		{"USE ctx25 MATCH (n:N) ", "n.v", "*$q*n.v", {.bound_type = FLOAT8OID, .bound_isnull = true}, 10, 2, 260},
		{"USE ctx25 MATCH (n:N) ", "$q", "+n.v+n.missing", {.literal = exact}, -1, 2, 260},
		{"USE ctx25 MATCH (n:N) ", "$f", "+n.v+$q", {0}, -1, 2, 260},
		{"USE ctx25 MATCH (n:N) ", "n.v", "+8/-2", {0}, -1, 0, 520}
	};
	static const char *const forms[] = {
		"%sRETURN (NULL) = (%s) AS v",
		"%sRETURN (%s) = NULL AS v",
		"%sRETURN CASE NULL WHEN = (%s) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v"
	};
	HASHCTL		ctl = {.keysize = GQL_IDENTIFIER_BUFSIZE, .entrysize = sizeof(GqlBoundParameter),
		.hcxt = CurrentMemoryContext};
	HTAB	   *parameters = hash_create("captured arithmetic parameters", 3, &ctl,
										 HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);
	GqlBoundParameter *p = hash_search(parameters, "p", HASH_ENTER, NULL);
	GqlBoundParameter *q = hash_search(parameters, "q", HASH_ENTER, NULL);
	GqlBoundParameter *f = hash_search(parameters, "f", HASH_ENTER, NULL);
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlRootInput root = gql_root_input();
	StringInfoData peer;

	p->value = (GqlValue) {.literal = DatumGetJsonbP(DirectFunctionCall1(jsonb_in, CStringGetDatum("1.0")))};
	f->value = (GqlValue) {.approximate = true, .float_value = 1.0};
	initStringInfo(&peer);
	for (int i = 0; i < lengthof(cases); i++)
	{
		bool		approximate = strcmp(cases[i].seed, "$f") == 0 ||
			cases[i].value.approximate || cases[i].value.bound_type == FLOAT8OID;
		Oid			carrier = approximate ? FLOAT8OID : NUMERICOID;
		const GqlValueType *expected = cases[i].scale < 0 ? NULL :
			gql_numeric_type(carrier, (GqlTypeBounds) {0}, cases[i].scale, true);

		q->value = cases[i].value;
		resetStringInfo(&peer);
		appendStringInfoString(&peer, cases[i].seed);
		for (int step = 0; step < cases[i].repetitions; step++)
			appendStringInfoString(&peer, cases[i].term);
		for (int sign = 0; expected && sign < 3; sign++)
		{
			const char *factor = sign ? psprintf("%c(%s)", sign == 1 ? '+' : '-', peer.data) : peer.data;
			const char *source = psprintf("%sRETURN %s AS v", cases[i].prefix, factor);
			GqlQuery   *query = gql_parse_query(source, NULL, parameters, &root);
			const GqlValueType *heading;

			VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
			heading = checked_result_field(query, "v", expected->family, true, cases[i].scale);
			VERIFY(!gql_type_precedence(heading, expected));
		}
		for (int form = 0; form < lengthof(forms); form++)
		{
			const char *source = psprintf(forms[form], cases[i].prefix, peer.data);
			GqlQuery   *query = gql_parse_query(source, NULL, parameters, &root);
			const GqlExpr *result;
			const GqlScalarExpr *scalar;
			const GqlScalarExpr *arithmetic;
			const GqlScalarExpr *literal;
			const GqlValueType *context;

			VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
			result = linitial(query->projections);
			VERIFY(result->kind == GQL_EXPR_COMPOUND);
			scalar = result->compound;
			literal = form == 1 ? scalar->right : scalar->left;
			arithmetic = form == 1 ? scalar->left : scalar->right;
			VERIFY(literal->kind == GQL_SCALAR_LITERAL);
			context = literal->value.comparison_null_type;
			if (form == 2)
			{
				const GqlScalarExpr *arm = scalar->right;
				const GqlScalarExpr *next;

				VERIFY(scalar->kind == GQL_SCALAR_SIMPLE_CASE && arm->continues_conditional);
				arithmetic = arm->left->right;
				next = arm->otherwise->left->right;
				VERIFY(next->kind == GQL_SCALAR_LITERAL && next->value.comparison_null_type == context);
			}
			VERIFY(arithmetic->arithmetic_steps && arithmetic->captured_rhs_count == cases[i].captured_terms);
			if (cases[i].repetitions == 2)
				VERIFY(VARSIZE_ANY_EXHDR(arithmetic->arithmetic_steps) == 2 * GQL_CAPTURED_ARITHMETIC_BYTES);
			if (expected)
				VERIFY(context && context->nullable && !gql_type_precedence(context, expected));
			else
				VERIFY(!context);
		}
	}
	pfree(peer.data);
	hash_destroy(parameters);
}

/* A product can have a known scale outside the exact numeric domain
 * before any input is evaluated. An exact quotient has its own scale. */
static void
check_exact_scale_boundary(void)
{
	static const int widths[] = {1, 520};
	static const struct
	{
		const char *result;
		bool		quotient;
	} cases[] = {
		{"%s", false},
		{"CASE WHEN TRUE THEN 1 ELSE (%s) END", false},
		{"COALESCE((%s),1)", false},
		{"%s/$p", true}
	};
	HASHCTL		ctl = {.keysize = GQL_IDENTIFIER_BUFSIZE, .entrysize = sizeof(GqlBoundParameter),
		.hcxt = CurrentMemoryContext};
	HTAB	   *parameters = hash_create("exact scale boundary parameters", 2, &ctl,
									 HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);
	GqlBoundParameter *p = hash_search(parameters, "p", HASH_ENTER, NULL);
	GqlBoundParameter *q = hash_search(parameters, "q", HASH_ENTER, NULL);
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlRootInput root = gql_root_input();
	const GqlQuery *open;
	const GqlExpr *projection;
	GqlExactScale scale;

	p->value = (GqlValue) {.literal = DatumGetJsonbP(DirectFunctionCall1(jsonb_in, CStringGetDatum("1.0")))};
	for (int i = 0; i < lengthof(widths); i++)
	{
		StringInfoData product;

		initStringInfo(&product);
		appendStringInfoString(&product, "$q");
		for (int step = 0; step < widths[i]; step++)
			appendStringInfoString(&product, "*$p");
		for (int excess = 0; excess <= Min(widths[i], 2); excess++)
		{
			q->value = (GqlValue) {.bound_type = NUMERICOID, .bound_isnull = true,
				.bound_exact_scale = GQL_MAX_EXACT_SCALE - widths[i] + excess};
			for (int j = 0; j < lengthof(cases); j++)
			{
				char	   *source = psprintf("RETURN %s AS v", fixture_value(cases[j].result, product.data));
				GqlQuery   *query = gql_parse_query(source, NULL, parameters, &root);
				int			expected = cases[j].quotient ? GQL_EXACT_QUOTIENT_SCALE : GQL_MAX_EXACT_SCALE + excess;
				const GqlValueType *field;
				GqlNumericDescriptor descriptor;

				VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
				projection = linitial(query->projections);
				VERIFY(projection->kind == GQL_EXPR_COMPOUND);
				scale = gql_scalar_declared_scale(projection->compound);
				VERIFY(!scale.sql && scale.value == expected);
				field = checked_result_field(query, "v", GQL_TYPED_DEC, true, expected);
				VERIFY(gql_numeric_descriptor(field, &descriptor) && descriptor.radix == 10 && descriptor.nullable);
				VERIFY(descriptor.scale == expected && descriptor.precision == GQL_MAX_EXACT_INTEGER_DIGITS + expected);
			}
		}
		pfree(product.data);
	}
	open = fixed_result_query("ctx25", "MATCH (n:N) RETURN n.v*n.v AS v");
	projection = linitial(open->projections);
	VERIFY(projection->kind == GQL_EXPR_COMPOUND);
	scale = gql_scalar_declared_scale(projection->compound);
	VERIFY(!scale.sql && scale.value == GQL_UNKNOWN_EXACT_SCALE);
	hash_destroy(parameters);
}

/* IV011 and §22.20. The implicit GG01 property descriptor has one
 * uniformly nullable leaf for each primitive family. The numeric
 * result site keeps exactly the two corresponding leaves, in order. */
static void
check_implicit_property_order(void)
{
	static const uint32 families[] = {
		GQL_TYPED_BOOL, GQL_TYPED_DEC, GQL_TYPED_FLOAT, GQL_TYPED_STRING
	};
	GqlQuery   *q = working_query("USE ctx25 MATCH (n:N) RETURN n.v AS p,n.v+1 AS x");
	const GqlValueType *scalar = checked_result_field(q, "p", GQL_TYPED_ANY, true, -1);
	const GqlValueType *numeric = checked_result_field(q, "x", GQL_TYPED_ANY, true, -1);

	check_property_leaves(scalar, true);
	VERIFY(!numeric->open && list_length(numeric->members) == 2);
	for (int i = 0; i < list_length(numeric->members); i++)
	{
		const GqlValueType *leaf = list_nth(numeric->members, i);
		const GqlValueType *property_leaf = list_nth(scalar->members, i + 1);

		VERIFY(leaf->family == families[i + 1] && leaf->nullable);
		VERIFY(!gql_type_precedence(leaf, property_leaf));
	}
	VERIFY(((GqlValueType *) list_nth(scalar->members, 1))->scale == GQL_MAX_EXACT_SCALE);
}

/* §4.12.3 D1. A membership test compiled from an inferred exact
 * descriptor must retain the scale even without written DECIMAL bounds. */
static void
check_inferred_exact_membership(GqlValueType *type)
{
	static const char sql[] =
		"SELECT gql._scalar_is_typed(gql.pack_property_scalar(1), $1, $2)"
		" AND gql._scalar_is_typed(gql.pack_exact_scalar(1.000::numeric), $1, $2)"
		" AND gql._scalar_is_typed(gql.pack_exact_scalar(-edge), $1, $2)"
		" AND NOT gql._scalar_is_typed(gql.pack_exact_scalar(beyond), $1, $2)"
		" AND NOT gql._scalar_is_typed(gql.pack_exact_scalar(-beyond), $1, $2)"
		" AND NOT gql._scalar_is_typed(gql.pack_property_scalar(1::float8), $1, $2)"
		" FROM (SELECT CASE WHEN $3 = 0 THEN 1::numeric"
		" ELSE ('0.' || pg_catalog.repeat('0', $3 - 1) || '1')::numeric END AS edge,"
		" ('0.' || pg_catalog.repeat('0', $3) || '1')::numeric AS beyond) r";
	const GqlTypeTest *test = gql_compile_type_test(type);
	Oid			types[] = {INT4OID, INT4ARRAYOID, INT4OID};
	Datum		args[] = {
		Int32GetDatum(test->mask),
		PointerGetDatum(scalar_type_test_limits(test)),
		Int32GetDatum(type->scale)
	};
	Datum		result;
	bool		isnull;

	VERIFY(SPI_execute_with_args(sql, lengthof(types), types, args, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* §4.13.3 D2. Check one unit RETURN's logical heading and its
 * delivered row without using a narrowing SQL type modifier. */
static void
check_unit_scalar_row(void)
{
	static const char *const names[] = {"z_flag", "a_text", "m_num", "n_text"};
	static const char source[] =
		"RETURN CASE WHEN FALSE THEN TRUE END AS z_flag, TRIM('   ') AS a_text,"
		" CASE WHEN TRUE THEN 99 ELSE 1/8 END AS m_num,"
		" CASE WHEN FALSE THEN 'x' END AS n_text";
	static const char sql[] =
		"SELECT z_flag IS NULL AND a_text = '' AND m_num = 99"
		" AND pg_catalog.scale(m_num) = 1000 AND n_text IS NULL"
		" FROM gql.request($1) r(z_flag boolean, a_text text, m_num numeric, n_text text)";
	GqlQuery   *query = working_query(source);
	const GqlStatementTypes *statement = &query->sites->composite;
	const GqlValueType *number;
	GqlNumericDescriptor descriptor;
	List	   *columns;
	ListCell   *cell;
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	Datum		result;
	bool		isnull;

	VERIFY(gql_returns_working_table(statement));
	VERIFY(list_length(statement->result->element->fields) == lengthof(names));
	VERIFY(statement->output.has_preference);
	columns = gql_effective_columns(&statement->output);
	VERIFY(list_length(columns) == lengthof(names));
	foreach(cell, columns)
	{
		const GqlTypeField *field = lfirst(cell);

		VERIFY(!strcmp(field->name, names[foreach_current_index(cell)]));
	}
	checked_result_field(query, "z_flag", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "a_text", GQL_TYPED_STRING, false, -1);
	number = checked_result_field(query, "m_num", GQL_TYPED_DEC, true, 1000);
	VERIFY(gql_numeric_descriptor(number, &descriptor));
	VERIFY(descriptor.radix == 10 && !strcmp(descriptor.preferred, "DECIMAL(132072,1000)"));
	checked_result_field(query, "n_text", GQL_TYPED_STRING, true, -1);

	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1)", 1, &argtype, &argument,
								 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
	check_inferred_exact_membership(gql_closed_field_type(statement->result->element, "m_num"));

	query = working_query("RETURN CASE WHEN TRUE THEN 99 ELSE 98 END AS v");
	checked_result_field(query, "v", GQL_TYPED_DEC, false, 0);
	check_inferred_exact_membership(gql_closed_field_type(query->sites->composite.result->element, "v"));
}

/* §4.12.8 D3. The exact base is common to these result columns.
 * Compatibility also compares the names of the specific types. */
static void
check_numeric_result_type_names(void)
{
	GqlQuery   *query = working_query("RETURN CHAR_LENGTH('x') AS i, COUNT(*) AS c,"
								   " CASE WHEN TRUE THEN 99 ELSE 1/8 END AS d");
	const GqlValueType *integer = checked_result_field(query, "i", GQL_TYPED_DEC, true, 0);
	const GqlValueType *count = checked_result_field(query, "c", GQL_TYPED_DEC, false, 0);
	const GqlValueType *decimal = checked_result_field(query, "d", GQL_TYPED_DEC, true, 1000);
	const GqlValueType *whole = parsed_scalar_field("DECIMAL(9,0)", true);
	const GqlValueType *deferred = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, -1, true);
	GqlValueType nullable_count = *count;
	GqlNumericDescriptor i;
	GqlNumericDescriptor c;
	GqlNumericDescriptor d;
	GqlNumericDescriptor w;

	VERIFY(gql_numeric_descriptor(integer, &i) && !strcmp(i.preferred, "INT32"));
	VERIFY(gql_numeric_descriptor(count, &c) && !strcmp(c.preferred, "INT64"));
	VERIFY(gql_numeric_descriptor(decimal, &d) && !strcmp(d.preferred, "DECIMAL(132072,1000)"));
	VERIFY(gql_numeric_descriptor(whole, &w) && !strcmp(w.preferred, "DECIMAL(9,0)"));
	VERIFY(!strcmp(i.base, c.base) && !strcmp(i.base, d.base));
	nullable_count.nullable = true;
	VERIFY(gql_types_compatible(integer, parsed_scalar_field("INTEGER", true)));
	VERIFY(gql_types_compatible(&nullable_count, parsed_scalar_field("BIGINT", true)));
	VERIFY(gql_types_compatible(decimal, gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, 1000, true)));
	/* §4.12.4 names are keyword sequences. Precision and scale are
	 * metadata of the type, even in its preferred source spelling. */
	VERIFY(gql_types_compatible(decimal, whole) && gql_types_compatible(whole, decimal));
	VERIFY(!gql_types_compatible(decimal, parsed_scalar_field("DECIMAL(9,0)", false)));
	VERIFY(gql_store_candidate(integer, decimal) && gql_store_candidate(decimal, integer));
	VERIFY(gql_store_candidate(integer, &nullable_count) && gql_store_candidate(&nullable_count, integer));
	VERIFY(!gql_types_compatible(integer, decimal) && !gql_types_compatible(decimal, integer));
	VERIFY(!gql_types_compatible(integer, &nullable_count) && !gql_types_compatible(&nullable_count, integer));
	/* A deferred scale prevents a complete DECIMAL descriptor, but
	 * does not change its declared name to the binary integer name. */
	VERIFY(!gql_numeric_descriptor(deferred, &w));
	VERIFY(gql_types_compatible(deferred, decimal) && gql_types_compatible(decimal, deferred));
	VERIFY(!gql_types_compatible(deferred, integer) && !gql_types_compatible(integer, deferred));
	VERIFY(!gql_types_compatible(deferred, &nullable_count) && !gql_types_compatible(&nullable_count, deferred));
	VERIFY(gql_store_candidate(deferred, integer) && gql_store_candidate(integer, deferred));
}

static void
check_unit_result_type_names(void)
{
	static const char source[] =
		"RETURN CHAR_LENGTH('x') AS i, COUNT(*) AS c, 1e0 AS f,"
		" CASE WHEN TRUE THEN 1/8 END AS q,"
		" CASE WHEN TRUE THEN (1/8)*(1/1) END AS p,"
		" CASE WHEN FALSE THEN TRUE END AS b, CASE WHEN FALSE THEN 'x' END AS s";
	static const char sql[] =
		"SELECT q = 0.125 AND p = q AND pg_catalog.scale(q) = 1000"
		" AND pg_catalog.scale(p) = 2000 AND b IS NULL AND s IS NULL AND i = 1 AND c = 1 AND f = 1"
		" FROM gql.request($1) r(i integer, c bigint, f float8, q numeric, p numeric, b boolean, s text)";
	static const char *const names[] = {"INT32", "INT64", "FLOAT64", "DECIMAL", "DECIMAL", "BOOLEAN", "STRING"};
	GqlQuery   *query = working_query(source);
	const GqlValueType *integer = checked_result_field(query, "i", GQL_TYPED_DEC, true, 0);
	const GqlValueType *count = checked_result_field(query, "c", GQL_TYPED_DEC, false, 0);
	const GqlValueType *approximate = checked_result_field(query, "f", GQL_TYPED_FLOAT, false, 10);
	const GqlValueType *quotient = checked_result_field(query, "q", GQL_TYPED_DEC, true, 1000);
	const GqlValueType *product = checked_result_field(query, "p", GQL_TYPED_DEC, true, 2000);
	const GqlValueType *boolean = checked_result_field(query, "b", GQL_TYPED_BOOL, true, -1);
	const GqlValueType *string = checked_result_field(query, "s", GQL_TYPED_STRING, true, -1);
	GqlValueType types[] = {*integer, *count, *approximate, *quotient, *product, *boolean, *string};
	const GqlValueType *variants[lengthof(types)][2];
	GqlNumericDescriptor numeric;
	GqlSimpleDescriptor simple;
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	Datum		result;
	bool		isnull;

	VERIFY(gql_numeric_descriptor(integer, &numeric) && !strcmp(numeric.preferred, "INT32"));
	VERIFY(gql_numeric_descriptor(count, &numeric) && !strcmp(numeric.preferred, "INT64"));
	VERIFY(gql_numeric_descriptor(approximate, &numeric) && !strcmp(numeric.preferred, "FLOAT64"));
	VERIFY(gql_numeric_descriptor(quotient, &numeric) && !strcmp(numeric.preferred, "DECIMAL(132072,1000)"));
	VERIFY(gql_numeric_descriptor(product, &numeric) && !strcmp(numeric.preferred, "DECIMAL(133072,2000)"));
	VERIFY(gql_simple_descriptor(boolean, &simple) && !strcmp(simple.preferred, "BOOLEAN"));
	VERIFY(gql_simple_descriptor(string, &simple) && !strcmp(simple.preferred, "STRING"));
	/* §4.12.8. Compare names independently of additional metadata
	 * such as the precision and scale in a DECIMAL specification. */
	for (int i = 0; i < lengthof(types); i++)
		for (int nullable = 0; nullable < 2; nullable++)
			variants[i][nullable] = gql_type_variant(&types[i], nullable);
	for (int i = 0; i < lengthof(types); i++)
		for (int j = 0; j < lengthof(types); j++)
			for (int left = 0; left < 2; left++)
				for (int right = 0; right < 2; right++)
				{
					bool		compatible = left == right && !strcmp(names[i], names[j]);

					VERIFY(gql_types_compatible(variants[i][left], variants[j][right]) == compatible);
				}
	VERIFY(gql_types_compatible(boolean, parsed_scalar_field("BOOL", true)));
	VERIFY(gql_types_compatible(boolean, parsed_scalar_field("BOOLEAN", true)));
	VERIFY(gql_types_compatible(string, parsed_scalar_field("STRING", true)));
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1) UNION ALL SELECT FROM gql.flag($1,'ctx25')",
							 1, &argtype, &argument,
							 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* §§4.12.1 and 4.12.3. The product can carry nonzero fractional
 * digits beyond the quotient's declared scale. */
static void
check_unit_numeric_membership(void)
{
	static const char sql[] =
		"WITH r AS MATERIALIZED ("
		" SELECT * FROM gql.request($1) AS x(q numeric, p numeric, w numeric, f float8)"
		"), frames AS ("
		" SELECT frame, expected FROM r CROSS JOIN LATERAL (VALUES"
		" (gql.pack_exact_scalar(q), ARRAY[false,false,true,true,false]),"
		" (gql.pack_exact_scalar(pg_catalog.round(q, 2000)), ARRAY[false,false,true,true,false]),"
		" (gql.pack_exact_scalar(p), ARRAY[false,false,false,true,false]),"
		" (gql.pack_exact_scalar(-p), ARRAY[false,false,false,true,false]),"
		" (gql.pack_exact_scalar(w), ARRAY[false,false,false,true,false]),"
		" (gql.pack_exact_scalar(('0.' || pg_catalog.repeat('0',2000) || '1')::numeric),"
		"  ARRAY[false,false,false,false,false]),"
		" (gql.pack_exact_scalar(-2147483648::numeric), ARRAY[true,true,true,true,false]),"
		" (gql.pack_exact_scalar(2147483647::numeric), ARRAY[true,true,true,true,false]),"
		" (gql.pack_exact_scalar(-2147483649::numeric), ARRAY[false,true,true,true,false]),"
		" (gql.pack_exact_scalar(2147483648::numeric), ARRAY[false,true,true,true,false]),"
		" (gql.pack_exact_scalar(-9223372036854775809::numeric), ARRAY[false,false,true,true,false]),"
		" (gql.pack_exact_scalar(9223372036854775808::numeric), ARRAY[false,false,true,true,false]),"
		" (gql.pack_exact_scalar(1::numeric), ARRAY[true,true,true,true,false]),"
		" (gql.pack_property_scalar(f), ARRAY[false,false,false,false,true])"
		" ) AS samples(frame, expected)"
		") SELECT q = ('0.' || pg_catalog.repeat('0',999) || '1')::numeric"
		" AND p = ('0.' || pg_catalog.repeat('0',1000) || '5')::numeric"
		" AND w = ('0.' || pg_catalog.repeat('0',1999) || '1')::numeric AND f = 1::float8"
		" AND (SELECT bool_and(ARRAY[gql._scalar_is_typed(frame,$2,$3),"
		" gql._scalar_is_typed(frame,$4,$5), gql._scalar_is_typed(frame,$6,$7),"
		" gql._scalar_is_typed(frame,$8,$9), gql._scalar_is_typed(frame,$10,$11)] = expected)"
		" FROM frames) FROM r";
	const char *denominator = psprintf("1%0*d", GQL_EXACT_QUOTIENT_SCALE, 0);
	const char *source = psprintf(
		"RETURN CASE WHEN TRUE THEN 1/%s END AS q,"
		" CASE WHEN TRUE THEN (1/%s)*(1/2) END AS p,"
		" CASE WHEN TRUE THEN (1/%s)*(1/%s) END AS w, 1e0 AS f",
		denominator, denominator, denominator, denominator);
	GqlQuery   *query = working_query(source);
	GqlQuery   *integers = working_query("RETURN CHAR_LENGTH('x') AS i, COUNT(*) AS c");
	const GqlValueType *integer = checked_result_field(integers, "i", GQL_TYPED_DEC, true, 0);
	const GqlValueType *count = checked_result_field(integers, "c", GQL_TYPED_DEC, false, 0);
	const GqlValueType *narrow = checked_result_field(query, "q", GQL_TYPED_DEC, true, 1000);
	const GqlValueType *wide = checked_result_field(query, "p", GQL_TYPED_DEC, true, 2000);
	const GqlValueType *boundary = checked_result_field(query, "w", GQL_TYPED_DEC, true, 2000);
	const GqlValueType *approx = checked_result_field(query, "f", GQL_TYPED_FLOAT, false, 10);
	GqlValueType membership_types[] = {*integer, *count, *narrow, *wide, *approx};
	GqlNumericDescriptor q;
	GqlNumericDescriptor p;
	Oid			types[] = {TEXTOID, INT4OID, INT4ARRAYOID, INT4OID, INT4ARRAYOID, INT4OID,
		INT4ARRAYOID, INT4OID, INT4ARRAYOID, INT4OID, INT4ARRAYOID};
	Datum		args[lengthof(types)] = {CStringGetTextDatum(source)};
	Datum		result;
	bool		isnull;

	VERIFY(gql_numeric_descriptor(narrow, &q) && q.radix == 10 && q.precision == 132072);
	VERIFY(gql_numeric_descriptor(wide, &p) && p.radix == 10 && p.precision == 133072);
	VERIFY(!gql_type_precedence(wide, boundary));
	VERIFY(gql_store_candidate(narrow, wide) && gql_store_candidate(wide, narrow));
	VERIFY(gql_store_candidate(narrow, approx) && gql_store_candidate(approx, narrow));
	VERIFY(gql_types_compatible(narrow, wide) && !gql_types_compatible(narrow, approx));
	for (int i = 0; i < lengthof(membership_types); i++)
	{
		const GqlTypeTest *test = gql_compile_type_test(&membership_types[i]);

		VERIFY(test->not_null == !membership_types[i].nullable);
		args[1 + 2 * i] = Int32GetDatum(test->mask);
		args[2 + 2 * i] = PointerGetDatum(scalar_type_test_limits(test));
	}
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1)", 1, types, args,
							 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, lengthof(types), types, args, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* §§4.16.5.1 and 22.19. The declared scale of a product belongs to
 * each choice even when the selected value comes from an integer arm. */
static void
check_exact_choice_product_scales(void)
{
	static const char *const names[] = {"z", "c", "s", "p"};
	static const struct
	{
		int			factors;
		const char *product;
	} inputs[] = {
		{2, "0.0625"},
		{17, "0.0000019073486328125"}
	};
	static const char sql[] =
		"SELECT z = 0 AND c = 7 AND s = 7 AND p = $2::numeric"
		" AND pg_catalog.scale(z) = $3 AND pg_catalog.scale(p) = $3"
		" AND ($4 > $3 OR (pg_catalog.scale(c) = $3 AND pg_catalog.scale(s) = $3))"
		" FROM gql.request($1) r(z numeric, c numeric, s numeric, p numeric)";
	Oid			types[] = {TEXTOID, TEXTOID, INT4OID, INT4OID};

	for (int i = 0; i < lengthof(inputs); i++)
	{
		StringInfoData suffix;
		const char *source;
		const GqlQuery *query;
		const GqlValueType *row;
		int			scale = inputs[i].factors * GQL_EXACT_QUOTIENT_SCALE;
		int			precision = GQL_MAX_EXACT_INTEGER_DIGITS + scale;
		const char *preferred = psprintf("DECIMAL(%d,%d)", precision, scale);
		Datum		args[lengthof(types)];
		Datum		result;
		bool		isnull;

		initStringInfo(&suffix);
		for (int factor = 1; factor < inputs[i].factors; factor++)
			appendStringInfoString(&suffix, "*(1/2)");
		source = psprintf("RETURN (1/8-1/8)%s AS z,"
						  " COALESCE(7,NULLIF(1/8,1/8)%s) AS c,"
						  " CASE 1 WHEN 1 THEN 7 ELSE (1/8)%s END AS s, (1/8)%s AS p",
						  suffix.data, suffix.data, suffix.data, suffix.data);
		query = working_query(source);
		row = query->sites->composite.result->element;
		VERIFY(list_length(row->fields) == lengthof(names));
		for (int j = 0; j < lengthof(names); j++)
		{
			const GqlValueType *field = gql_closed_field_type(row, names[j]);
			GqlNumericDescriptor descriptor;

			VERIFY(field && field->family == GQL_TYPED_DEC && gql_numeric_descriptor(field, &descriptor));
			VERIFY(descriptor.radix == 10 && descriptor.precision == precision && descriptor.scale == scale);
			VERIFY(!strcmp(descriptor.base, "EXACT NUMERIC DATA") && !strcmp(descriptor.preferred, preferred));
		}
		args[0] = CStringGetTextDatum(source);
		args[1] = CStringGetTextDatum(inputs[i].product);
		args[2] = Int32GetDatum(Min(scale, GQL_MAX_EXACT_SCALE));
		args[3] = Int32GetDatum(scale);
		VERIFY(SPI_execute_with_args("SELECT 1 FROM gql.flag($1) UNION ALL SELECT 1 FROM gql.flag($1,'ctx25')",
									 1, types, args, NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
		VERIFY(SPI_execute_with_args(sql, lengthof(types), types, args, NULL, false, 0) == SPI_OK_SELECT);
		VERIFY(SPI_processed == 1);
		result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
		VERIFY(!isnull && DatumGetBool(result));
	}
}

/* §4.12.8 D3. Both FLOAT widths have the same base and admit
 * numeric assignment. Their specific type names still differ. */
static void
check_approximate_type_names(void)
{
	GqlQuery   *query = working_query("RETURN CAST(NULL AS FLOAT32) AS narrow,"
								   " CAST(NULL AS FLOAT) AS regular");
	const GqlValueType *narrow = checked_result_field(query, "narrow", GQL_TYPED_FLOAT, true, 7);
	const GqlValueType *regular = checked_result_field(query, "regular", GQL_TYPED_FLOAT, true, 10);
	GqlNumericDescriptor n;
	GqlNumericDescriptor r;

	VERIFY(gql_numeric_descriptor(narrow, &n) && !strcmp(n.preferred, "FLOAT32"));
	VERIFY(gql_numeric_descriptor(regular, &r) && !strcmp(r.preferred, "FLOAT64"));
	VERIFY(!strcmp(n.base, r.base));
	for (int nullable = 0; nullable <= 1; nullable++)
	{
		GqlValueType single = *narrow;
		GqlValueType wide = *regular;

		single.nullable = wide.nullable = nullable;
		VERIFY(gql_types_compatible(&single, parsed_scalar_field("REAL", nullable)));
		VERIFY(gql_types_compatible(&wide, parsed_scalar_field("FLOAT64", nullable)));
		VERIFY(!gql_types_compatible(&single, &wide) && !gql_types_compatible(&wide, &single));
		VERIFY(gql_store_candidate(&single, &wide) && gql_store_candidate(&wide, &single));
	}
}

/* §20.24 SR 1 and GR 1. An expressly nullable length declaration
 * can still provide a material length from a material operand. */
static void
check_substring_length_nullability(void)
{
	static const char source[] =
		"RETURN LEFT('ab',1) AS p, LEFT('ab',CHAR_LENGTH('x')) AS l,"
		" RIGHT('ab',CHARACTER_LENGTH(UPPER('x'))) AS r,"
		" UPPER(LEFT('ab',CHAR_LENGTH('x'))) AS f,"
		" NORMALIZE(RIGHT('ab',CHAR_LENGTH('x'))) AS n,"
		" LEFT('ab',CHAR_LENGTH('')) AS z, CHAR_LENGTH('x') AS k,"
		" RIGHT('ab',CHAR_LENGTH(NULLIF('x','x'))) AS m,"
		" LEFT(CASE WHEN FALSE THEN 'ab' END,CHAR_LENGTH('x')) AS s,"
		" LEFT('ab',1+0) AS a1, RIGHT('ab',3-2) AS a2,"
		" LEFT('ab',1*1) AS a3, RIGHT('ab',2/2) AS a4,"
		" LEFT('ab',+CHAR_LENGTH('x')) AS a5, RIGHT('ab',2e0/2e0) AS a6,"
		" RIGHT('ab',-(-1)) AS a7, LEFT('ab',0*NULLIF(1,1)) AS t,"
		" LEFT('abc',MIN(CHAR_LENGTH('xy'))) AS emin,"
		" RIGHT('abc',MAX(CHARACTER_LENGTH('xy'))) AS emax,"
		" MIN(CHAR_LENGTH('xy')) AS ek,"
		" RIGHT('abc',MAX(CHAR_LENGTH(NULLIF('x','x')))) AS en";
	static const char sql[] =
		"SELECT p = 'a' AND l = p AND r = 'b' AND f = 'A' AND n = r"
		" AND z = '' AND k = 1 AND m IS NULL AND s IS NULL"
		" AND a1 = p AND a2 = r AND a3 = p AND a4 = r"
		" AND a5 = p AND a6 = r AND a7 = r AND t IS NULL"
		" AND emin = 'ab' AND emax = 'bc' AND ek = 2 AND en IS NULL"
		" FROM gql.request($1) r(p text,l text,r text,f text,n text,z text,k integer,m text,s text,"
		" a1 text,a2 text,a3 text,a4 text,a5 text,a6 text,a7 text,t text,"
		" emin text,emax text,ek integer,en text)";
	static const char *const material[] = {"p", "l", "r", "f", "n", "z",
		"a1", "a2", "a3", "a4", "a5", "a6", "a7", "emin", "emax"};
	GqlQuery   *query = working_query(source);
	const GqlValueType *row = query->sites->composite.result->element;
	const GqlValueType *computed = gql_closed_field_type(row, "l");
	const GqlValueType *arithmetic = gql_closed_field_type(row, "a1");
	const GqlValueType *plain = checked_result_field(query, "p", GQL_TYPED_STRING, false, -1);
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	bool		isnull;
	Datum		result;

	VERIFY(computed && !computed->nullable);
	VERIFY(arithmetic && !arithmetic->nullable);
	for (int i = 0; i < lengthof(material); i++)
		VERIFY(!gql_type_precedence(plain, checked_result_field(query, material[i], GQL_TYPED_STRING, false, -1)));
	checked_result_field(query, "k", GQL_TYPED_DEC, true, 0);
	checked_result_field(query, "m", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "s", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "t", GQL_TYPED_STRING, true, -1);
	VERIFY(!gql_type_precedence(gql_closed_field_type(row, "k"),
							   checked_result_field(query, "ek", GQL_TYPED_DEC, true, 0)));
	checked_result_field(query, "en", GQL_TYPED_STRING, true, -1);
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1)", 1, &argtype, &argument,
							 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* The numeric CASE declaration combines all branches. A substring can
 * still prove that every evaluation of its length produces a number. */
static void
check_case_substring_length_nullability(void)
{
	static const char source[] =
		"RETURN LEFT('abc',CASE WHEN TRUE THEN CHAR_LENGTH('xy') ELSE 1 END) AS s,"
		" RIGHT('abc',CASE 0 WHEN 1 THEN 1 ELSE CHAR_LENGTH('xy') END) AS c,"
		" LEFT('abc',CASE WHEN TRUE THEN CHAR_LENGTH('x')+1 ELSE 1 END) AS a,"
		" CASE WHEN TRUE THEN CHAR_LENGTH('xy') ELSE 1 END AS k,"
		" LEFT('abc',CASE WHEN FALSE THEN CHAR_LENGTH('xy') END) AS m,"
		" RIGHT('abc',CASE 0 WHEN 1 THEN CHAR_LENGTH('xy') ELSE NULL END) AS e,"
		" LEFT('abc',CASE WHEN TRUE THEN CHAR_LENGTH(NULLIF('x','x')) ELSE 1 END) AS n";
	static const char sql[] =
		"SELECT s = 'ab' AND c = 'bc' AND a = 'ab' AND k = 2"
		" AND m IS NULL AND e IS NULL AND n IS NULL"
		" FROM gql.request($1) r(s text,c text,a text,k numeric,m text,e text,n text)";
	GqlQuery   *query = working_query(source);
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	bool		isnull;
	Datum		result;

	checked_result_field(query, "s", GQL_TYPED_STRING, false, -1);
	checked_result_field(query, "c", GQL_TYPED_STRING, false, -1);
	checked_result_field(query, "a", GQL_TYPED_STRING, false, -1);
	checked_result_field(query, "k", GQL_TYPED_DEC, true, 0);
	checked_result_field(query, "m", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "e", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "n", GQL_TYPED_STRING, true, -1);
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1)", 1, &argtype, &argument,
							 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* COALESCE can supply a material length even when its declared type
 * admits NULL, just like its searched CASE expansion. */
static void
check_coalesce_substring_length_nullability(void)
{
	static const char source[] =
		"RETURN LEFT('abc',COALESCE(CHAR_LENGTH('xy'),1)) AS a,"
		" RIGHT('abc',COALESCE(NULLIF(1,1),CHAR_LENGTH('xy'))) AS b,"
		" LEFT('abc',COALESCE(NULLIF(1,1),CHAR_LENGTH('xy'),NULLIF(2,2))) AS d,"
		" LEFT('abc',COALESCE(NULLIF(1,1),NULLIF(2,2))) AS n,"
		" COALESCE(CHAR_LENGTH('xy'),1) AS k,"
		" LEFT('abc',CASE WHEN TRUE THEN CHAR_LENGTH('xy') ELSE 1 END) AS c";
	static const char sql[] =
		"SELECT a = 'ab' AND b = 'bc' AND d = a AND n IS NULL AND k = 2 AND c = a"
		" FROM gql.request($1) r(a text,b text,d text,n text,k numeric,c text)";
	GqlQuery   *query = working_query(source);
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	bool		isnull;
	Datum		result;

	checked_result_field(query, "a", GQL_TYPED_STRING, false, -1);
	checked_result_field(query, "b", GQL_TYPED_STRING, false, -1);
	checked_result_field(query, "d", GQL_TYPED_STRING, false, -1);
	checked_result_field(query, "n", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "k", GQL_TYPED_DEC, true, 0);
	checked_result_field(query, "c", GQL_TYPED_STRING, false, -1);
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1)", 1, &argtype, &argument,
							 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* The declarations of SUM and AVG admit NULL. On a unit input only
 * elimination of the sole value can leave the reduction empty. */
static void
check_unit_reduction_substring_lengths(void)
{
	static const char source[] =
		"RETURN LEFT('abc',SUM(CHAR_LENGTH('xy'))) AS s,"
		" RIGHT('abc',AVG(2e0)) AS a,"
		" LEFT('abc',SUM(NULLIF(1,1))) AS sn,"
		" RIGHT('abc',AVG(NULLIF(1,1))) AS an,"
		" SUM(2) AS ns,AVG(2) AS na";
	static const char sql[] =
		"SELECT s = 'ab' AND a = 'bc' AND sn IS NULL AND an IS NULL"
		" AND ns = 2 AND na = ns"
		" FROM gql.request($1) r(s text,a text,sn text,an text,ns numeric,na numeric)";
	GqlQuery   *query = working_query(source);
	const GqlValueType *source_type = checked_result_field(query, "s", GQL_TYPED_STRING, false, -1);
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	bool		isnull;
	Datum		result;

	VERIFY(!gql_type_precedence(source_type, checked_result_field(query, "a", GQL_TYPED_STRING, false, -1)));
	checked_result_field(query, "sn", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "an", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "ns", GQL_TYPED_DEC, true, 0);
	checked_result_field(query, "na", GQL_TYPED_DEC, true, 19);
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1)", 1, &argtype, &argument,
							 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* A scalar function on a unit MIN or MAX sees the same declaration
 * as a direct projection of that extremum (§§20.9 SR8, 20.24 SR2–3). */
static void
check_string_unit_extrema(void)
{
	static const char source[] =
		"RETURN MIN('ab') AS d, UPPER(MIN('ab')) AS f, UPPER('ab') AS p,"
		" TRIM(MAX(' ab ')) AS t, MAX(NULLIF('x','x')) AS n,"
		" NORMALIZE(MAX(NULLIF('x','x'))) AS z";
	static const char sql[] =
		"SELECT d = 'ab' AND f = 'AB' AND f = p AND t = d AND n IS NULL AND z IS NULL"
		" FROM gql.request($1) r(d text,f text,p text,t text,n text,z text)";
	GqlQuery   *query = working_query(source);
	const GqlValueType *plain = checked_result_field(query, "p", GQL_TYPED_STRING, false, -1);
	const GqlValueType *nullable = checked_result_field(query, "n", GQL_TYPED_STRING, true, -1);
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	bool		isnull;
	Datum		result;

	VERIFY(!gql_type_precedence(plain, checked_result_field(query, "d", GQL_TYPED_STRING, false, -1)));
	VERIFY(!gql_type_precedence(plain, checked_result_field(query, "f", GQL_TYPED_STRING, false, -1)));
	VERIFY(!gql_type_precedence(plain, checked_result_field(query, "t", GQL_TYPED_STRING, false, -1)));
	VERIFY(!gql_type_precedence(nullable, checked_result_field(query, "z", GQL_TYPED_STRING, true, -1)));
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1)", 1, &argtype, &argument,
							 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* The carrier for strings with U+0000 keeps the same GQL declaration
 * and all the character bytes when a unit extremum becomes an operand. */
static void
check_framed_string_unit_extrema(void)
{
	static const char source[] =
		"RETURN MIN('a\\u0000b') AS d, UPPER(MIN('a\\u0000b')) AS f,"
		" TRIM(MAX(' a\\u0000b ')) AS t";
	static const char sql[] =
		"SELECT d.utf8 = decode('610062','hex') AND f.utf8 = decode('410042','hex')"
		" AND t.utf8 = d.utf8"
		" FROM gql.request($1) r(d gql.property_scalar,f gql.property_scalar,t gql.property_scalar),"
		" LATERAL gql.unpack_property_scalar(r.d) d,"
		" LATERAL gql.unpack_property_scalar(r.f) f,"
		" LATERAL gql.unpack_property_scalar(r.t) t";
	GqlQuery   *query = working_query(source);
	const GqlValueType *direct = checked_result_field(query, "d", GQL_TYPED_STRING, false, -1);
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	bool		isnull;
	Datum		result;

	VERIFY(!gql_type_precedence(direct, checked_result_field(query, "f", GQL_TYPED_STRING, false, -1)));
	VERIFY(!gql_type_precedence(direct, checked_result_field(query, "t", GQL_TYPED_STRING, false, -1)));
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1)", 1, &argtype, &argument,
							 NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

/* §4.17.4.2. Unqualified input requirements admit either nullability.
 * Check the declared types of the same inputs beside their use. */
static void
check_required_operand_nullability(void)
{
	static const char source[] =
		"RETURN TRUE AS b, UNKNOWN AS bn, 'x' AS s, CASE WHEN FALSE THEN 'x' END AS sn,"
		" 1 AS n, CASE WHEN FALSE THEN 1 END AS nn,"
		" TRUE AND TRUE AS mb, UNKNOWN AND TRUE AS xb,"
		" UPPER('x') AS ms, UPPER(CASE WHEN FALSE THEN 'x' END) AS xs,"
		" 1+1 AS mn, 1+(CASE WHEN FALSE THEN 1 END) AS xn";
	static const char sql[] =
		"SELECT b AND bn IS NULL AND s = 'x' AND sn IS NULL AND n = 1 AND nn IS NULL"
		" AND mb AND xb IS NULL AND ms = 'X' AND xs IS NULL AND mn = 2 AND xn IS NULL"
		" FROM gql.request($1) r(b boolean,bn boolean,s text,sn text,n numeric,nn numeric,"
		" mb boolean,xb boolean,ms text,xs text,mn numeric,xn numeric)";
	const GqlQuery *query = working_query(source);
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);
	Datum		result;
	bool		isnull;

	checked_result_field(query, "b", GQL_TYPED_BOOL, false, -1);
	checked_result_field(query, "bn", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "s", GQL_TYPED_STRING, false, -1);
	checked_result_field(query, "sn", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "n", GQL_TYPED_DEC, false, 0);
	checked_result_field(query, "nn", GQL_TYPED_DEC, true, 0);
	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1) UNION ALL SELECT FROM gql.flag($1,'ctx25')",
							 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull && DatumGetBool(result));
}

PG_FUNCTION_INFO_V1(pg_gql_test_result_sites);

Datum
pg_gql_test_result_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *q;
	const GqlValueType *t;
	const GqlValueType *row;
	static const char *const transforms[] = {
		"UPPER(%s)", "LOWER(%s)", "NORMALIZE(%s,NFC)", "TRIM(%s)",
		"TRIM('a' FROM %s)", "LEFT(%s,2)", "RIGHT(%s,1)", "%s||'c'"
	};
	static const char *const strings[] = {"'ab'", "'a\\u0000b'", "NULLIF('x','x')"};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	check_unit_scalar_row();
	check_numeric_result_type_names();
	check_unit_result_type_names();
	check_unit_numeric_membership();
	check_approximate_type_names();
	check_substring_length_nullability();
	check_case_substring_length_nullability();
	check_coalesce_substring_length_nullability();
	check_unit_reduction_substring_lengths();
	check_string_unit_extrema();
	check_framed_string_unit_extrema();
	check_required_operand_nullability();
	check_exact_choice_product_scales();
	check_parameter_sites();
	check_replayed_arithmetic_context();
	check_exact_scale_boundary();
	check_reference_parameter_choices();
	check_shared_literal_null_sites();
	check_open_float_context();
	check_open_quotient_descriptor();
	check_choice_arithmetic_sites();
	check_dyadic_choice_sites();
	check_integer_property_sites();
	check_case_rounding_sites();
	check_combined_arithmetic_sites();
	check_open_quotient_choices();
	check_implicit_property_order();
	q = working_query("RETURN SESSION_USER AS u,TRUE AS b,(UNKNOWN) AS z,NULL AS d,"
					  "(TRUE AND FALSE) AS x,NOT (FALSE IS TRUE) AS y,'a''b' AS s");
	checked_result_field(q, "u", GQL_TYPED_STRING, false, -1);
	checked_result_field(q, "b", GQL_TYPED_BOOL, false, -1);
	checked_result_field(q, "z", GQL_TYPED_BOOL, true, -1);
	checked_result_field(q, "d", GQL_TYPED_BOOL, true, -1);
	checked_result_field(q, "x", GQL_TYPED_BOOL, true, -1);
	checked_result_field(q, "y", GQL_TYPED_BOOL, false, -1);
	checked_result_field(q, "s", GQL_TYPED_STRING, false, -1);

	/* §§20.21 and 21.2. Addition and subtraction take the larger
	 * scale. Multiplication adds scales. Division uses ID067. */
	q = working_query("RETURN 123.4500 AS a,1e0 AS f,1.2+0.001 AS p,0.1-0.02 AS m,"
					  "1.20*3.4 AS t,1.0/2 AS d,1+2e0 AS y,2e0*3 AS z");
	checked_result_field(q, "a", GQL_TYPED_DEC, false, 4);
	checked_result_field(q, "f", GQL_TYPED_FLOAT, false, 10);
	checked_result_field(q, "p", GQL_TYPED_DEC, true, 3);
	checked_result_field(q, "m", GQL_TYPED_DEC, true, 2);
	checked_result_field(q, "t", GQL_TYPED_DEC, true, 3);
	checked_result_field(q, "d", GQL_TYPED_DEC, true, 1000);
	checked_result_field(q, "y", GQL_TYPED_FLOAT, true, 10);
	checked_result_field(q, "z", GQL_TYPED_FLOAT, true, 10);
	q = working_query("RETURN 1.200 AS a,1e0 AS f NEXT RETURN a AS r,-a AS m,+f AS p,"
					  "-(-2.0) AS n,-NULLIF(1,1) AS z,CASE WHEN TRUE THEN 1 ELSE 2.30 END AS c");
	t = checked_result_field(q, "r", GQL_TYPED_DEC, false, 3);
	VERIFY(!gql_type_precedence(t, checked_result_field(q, "m", GQL_TYPED_DEC, false, 3)));
	checked_result_field(q, "p", GQL_TYPED_FLOAT, false, 10);
	checked_result_field(q, "n", GQL_TYPED_DEC, false, 1);
	checked_result_field(q, "z", GQL_TYPED_DEC, true, 0);
	checked_result_field(q, "c", GQL_TYPED_DEC, false, 2);

	/* §20.22 SR 4 and §20.7 SR 5. ABS preserves the operand,
	 * while NULLIF combines even a single material result arm. */
	q = working_query("RETURN CAST(-127 AS INT8) AS x NEXT RETURN ABS(x) AS a,"
					  "NULLIF(x,0) AS b,ABS(1.230) AS c,ABS(-1e0) AS d");
	t = checked_result_field(q, "a", GQL_TYPED_DEC, true, 0);
	VERIFY(t->bounds.kind == GQL_BOUND_SIGNED && t->bounds.upper == 8);
	t = checked_result_field(q, "b", GQL_TYPED_DEC, true, 0);
	VERIFY(t->bounds.kind == GQL_BOUND_NONE);
	checked_result_field(q, "c", GQL_TYPED_DEC, false, 3);
	checked_result_field(q, "d", GQL_TYPED_FLOAT, false, 10);

	/* §20.9. Keep aggregate metadata independent of delivery as
	 * NUMERIC, FLOAT8, JSONB or a graph-local identifier. */
	q = working_query("RETURN COUNT(*) AS a,COUNT(1) AS b,MIN(1.30) AS m,MAX(1e0) AS x,"
					  "SUM(1.2) AS s,AVG(2.30) AS d,AVG(1e0) AS f");
	t = checked_result_field(q, "a", GQL_TYPED_DEC, false, 0);
	VERIFY(t->bounds.kind == GQL_BOUND_SIGNED && t->bounds.upper == 64);
	VERIFY(!gql_type_precedence(t, checked_result_field(q, "b", GQL_TYPED_DEC, false, 0)));
	checked_result_field(q, "m", GQL_TYPED_DEC, false, 2);
	checked_result_field(q, "x", GQL_TYPED_FLOAT, false, 10);
	checked_result_field(q, "s", GQL_TYPED_DEC, true, 1);
	checked_result_field(q, "d", GQL_TYPED_DEC, true, 21);
	checked_result_field(q, "f", GQL_TYPED_FLOAT, true, 10);
	{
		static const char *const counts[] = {
			"RETURN COUNT(1) AS c,+COUNT(1) AS p,-COUNT(1) AS m",
			"RETURN COUNT(NULL) AS c,+COUNT(NULL) AS p,-COUNT(NULL) AS m",
			"MATCH (n:N) RETURN COUNT(n) AS c,+COUNT(n) AS p,-COUNT(n) AS m",
			"OPTIONAL MATCH (n:Missing) RETURN COUNT(n) AS c,+COUNT(n) AS p,-COUNT(n) AS m",
			"MATCH (n:Missing) RETURN COUNT(1) AS c,+COUNT(1) AS p,-COUNT(1) AS m"
		};

		for (int i = 0; i < lengthof(counts); i++)
		{
			q = fixed_result_query("ctx25", counts[i]);
			t = checked_result_field(q, "c", GQL_TYPED_DEC, false, 0);
			VERIFY(t->bounds.kind == GQL_BOUND_SIGNED && t->bounds.upper == 64);
			VERIFY(!gql_type_precedence(t, checked_result_field(q, "p", GQL_TYPED_DEC, false, 0)));
			VERIFY(!gql_type_precedence(t, checked_result_field(q, "m", GQL_TYPED_DEC, false, 0)));
		}
	}

	/* §§20.22–20.24. Project the same expression through both string
	 * carriers and a nullable source, then read an open property. */
	for (int i = 0; i < lengthof(transforms); i++)
	{
		for (int j = 0; j < lengthof(strings); j++)
		{
			char	   *operation = fixture_value(transforms[i], strings[j]);

			q = working_query(psprintf("RETURN %s AS v,CHAR_LENGTH(%s) AS n", operation, operation));
			checked_result_field(q, "v", GQL_TYPED_STRING, j == 2, -1);
			t = checked_result_field(q, "n", GQL_TYPED_DEC, true, 0);
			VERIFY(t->bounds.kind == GQL_BOUND_SIGNED && t->bounds.upper == 32);
		}
		q = working_query(psprintf("USE ctx25 MATCH (n:N) RETURN %s AS v", fixture_value(transforms[i], "n.s")));
		checked_result_field(q, "v", GQL_TYPED_STRING, true, -1);
	}
	q = working_query("RETURN LEFT('ab',NULLIF(1,1)) AS a,TRIM(NULL FROM 'a') AS b,'a'||NULL AS c");
	checked_result_field(q, "a", GQL_TYPED_STRING, true, -1);
	checked_result_field(q, "b", GQL_TYPED_STRING, true, -1);
	checked_result_field(q, "c", GQL_TYPED_STRING, true, -1);

	/* §§16.3 SR 26–27, 20.11 and 20.12. The binding table includes
	 * the preceding row and the newly matched node and edge. */
	q = working_query("USE ctx25 MATCH (a:N) MATCH (a)-[e:E]->(b:N) RETURN b AS v,e AS r,b.s AS p");
	row = q->sites->match.output.table->element;
	VERIFY(gql_material_row(row) && list_length(row->fields) == 3);
	VERIFY(gql_closed_field_type(row, "a") && gql_closed_field_type(row, "a")->family == GQL_TYPED_NODE);
	t = checked_result_field(q, "v", GQL_TYPED_NODE, false, -1);
	VERIFY(!gql_type_precedence(t, gql_closed_field_type(row, "b")));
	t = checked_result_field(q, "r", GQL_TYPED_EDGE, false, -1);
	VERIFY(!gql_type_precedence(t, gql_closed_field_type(row, "e")));
	t = checked_result_field(q, "p", GQL_TYPED_ANY, true, -1);
	VERIFY(!t->open && list_length(t->members) == 4 && !gql_type_precedence(t, gql_scalar_property_type()));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}


/* §4.15.4. Each of two names can be absent, a node or an edge.
 * Vary field nullability independently on each side, and supply
 * the right record's fields in the opposite order. */
static void
check_element_field_pairs(void)
{
	static const char *const names[] = {"e", "n"};
	GqlValueType *options[] = {NULL, gql_value_type(GQL_TYPED_NODE, false),
		gql_value_type(GQL_TYPED_NODE, true), gql_value_type(GQL_TYPED_EDGE, false),
		gql_value_type(GQL_TYPED_EDGE, true)};
	int			n = lengthof(options);

	for (int a = 0; a < n * n; a++)
		for (int b = 0; b < n * n; b++)
		{
			List	   *left = NIL;
			List	   *right = NIL;
			bool		compatible = true;
			GqlValueType *merged;

			for (int i = 0; i < lengthof(names); i++)
			{
				GqlValueType *x = options[i ? a / n : a % n];
				GqlValueType *y = options[i ? b / n : b % n];

				if (x)
					left = lappend(left, gql_type_field(names[i], x));
				if (y)
					right = lcons(gql_type_field(names[i], y), right);
				if ((x == NULL) != (y == NULL) || (x && y && x->family != y->family))
					compatible = false;
			}
			merged = gql_combined_fields(gql_record_type(left, false), gql_record_type(right, false));
			VERIFY((merged != NULL) == compatible);
			if (!compatible)
				continue;
			VERIFY(gql_material_row(merged) && list_length(merged->fields) == list_length(left));
			for (int i = 0; i < lengthof(names); i++)
			{
				const GqlValueType *x = options[i ? a / n : a % n];
				const GqlValueType *y = options[i ? b / n : b % n];
				const GqlValueType *field = gql_closed_field_type(merged, names[i]);

				if (x)
					VERIFY(field && field->family == x->family && field->nullable == (x->nullable || y->nullable));
				else
					VERIFY(!field);
			}
		}
}

/* §4.15.4. Exercise all name-set pairs independently of the physical
 * projection order, outer nullability and nullable component fields. */
static void
check_combined_fields(void)
{
	static const char *const names[] = {"A", "a", "ab", "z"};
	GqlValueType *boolean = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *node = gql_value_type(GQL_TYPED_NODE, false);
	GqlValueType *edge = gql_value_type(GQL_TYPED_EDGE, false);
	GqlValueType *exact = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, -1, false);
	GqlValueType *approx = gql_value_type(GQL_TYPED_FLOAT, true);
	GqlValueType *mixed = gql_union_type(list_make2(exact, boolean));
	GqlValueType *numbers = gql_union_type(list_make2(exact, approx));
	GqlValueType *open = gql_value_type(GQL_TYPED_RECORD, false);
	GqlValueType *unit = gql_record_type(NIL, false);
	GqlValueType *a;
	GqlValueType *b;
	GqlValueType *merged;

	VERIFY(!gql_combined_fields(open, unit) && !gql_combined_fields(unit, open));
	VERIFY(!gql_combined_fields(node, node));
	for (int mask = 0; mask < 1024; mask++)
	{
		List	   *x = NIL;
		List	   *y = NIL;

		for (int i = 0; i < lengthof(names); i++)
		{
			if (mask & (1 << i))
				x = lcons(gql_type_field(names[i], i & 1 ? node : exact), x);
			if (mask & (16 << i))
				y = lappend(y, gql_type_field(names[i], i & 1 ? node : approx));
		}
		a = gql_record_type(x, (mask & 256) != 0);
		b = gql_record_type(y, (mask & 512) != 0);
		merged = gql_combined_fields(a, b);
		VERIFY((merged != NULL) == ((mask & 15) == ((mask >> 4) & 15)));
		if (!merged)
			continue;
		VERIFY(gql_material_row(merged) && list_length(merged->fields) == list_length(x));
		VERIFY(!gql_type_precedence(merged, gql_combined_fields(b, a)));
		for (int i = 0; i < lengthof(names); i++)
		{
			GqlValueType *type = gql_closed_field_type(merged, names[i]);

			if (mask & (1 << i))
			{
				VERIFY(type && type->family == (i & 1 ? GQL_TYPED_NODE : GQL_TYPED_FLOAT));
				VERIFY(type->nullable == !(i & 1));
			}
			else
				VERIFY(!type);
		}
	}
	a = field_record("v", field_record("e", node));
	b = field_record("v", field_record("e", edge));
	VERIFY(!gql_combined_fields(a, b) && !gql_combined_fields(b, a));
	a = field_record("v", exact);
	b = field_record("v", mixed);
	VERIFY(!gql_combined_fields(a, b) && !gql_combined_fields(b, a));
	VERIFY(!gql_combined_fields(b, b));
	b = field_record("v", numbers);
	VERIFY(gql_combined_fields(a, b) && gql_combined_fields(b, a));
	b = field_record("v", gql_value_type(GQL_TYPED_NULL, true));
	merged = gql_combined_fields(a, b);
	VERIFY(merged && gql_closed_field_type(merged, "v")->nullable && !exact->nullable);
}

/* All pairs of subsets, both nullable flags and a nested replacement.
 * The oracle enumerates the universe rather than merging two lists. */
static void
check_record_amendment(void)
{
	static const char *const names[] = {"A", "a", "ab", "z"};
	GqlValueType *prior = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *nested = gql_record_type(list_make1(gql_type_field("a", prior)), true);
	GqlTypeField *left[4];
	GqlTypeField *right[4];

	for (int i = 0; i < 4; i++)
	{
		left[i] = gql_type_field(names[i], prior);
		right[i] = gql_type_field(names[i], nested);
	}
	for (int mask = 0; mask < 1024; mask++)
	{
		List	   *a = NIL;
		List	   *b = NIL;
		List	   *expected = NIL;
		GqlValueType *original;
		GqlValueType *incoming;
		GqlValueType *result;

		for (int i = 0; i < 4; i++)
		{
			bool		old = (mask & (1 << i)) != 0;
			bool		add = (mask & (16 << i)) != 0;

			if (old)
				a = lcons(left[i], a);
			if (add)
				b = lcons(right[i], b);
			if (old || add)
				expected = lappend(expected, add ? right[i] : left[i]);
		}
		original = gql_record_type(a, (mask & 256) != 0);
		incoming = gql_record_type(b, (mask & 512) != 0);
		result = gql_amend_record_type(original, incoming);
		VERIFY(!result->open && result->family == GQL_TYPED_RECORD);
		VERIFY(result->nullable == (mask >= 256));
		VERIFY(list_length(result->fields) == list_length(expected));
		for (int i = 0; i < list_length(expected); i++)
			VERIFY(list_nth(result->fields, i) == list_nth(expected, i));
		VERIFY(!gql_type_precedence(original, gql_record_type(a, (mask & 256) != 0)));
		VERIFY(!gql_type_precedence(incoming, gql_record_type(b, (mask & 512) != 0)));
		VERIFY(!gql_type_precedence(result, gql_amend_record_type(result, incoming)));
	}
}

/* Every permutation of four fields, every deletion set, both row
 * orders, and both preference states (including an explicit empty one).
 * The mask addresses original field identities, not positions. */
static void
check_table_columns(void)
{
	static const char *const names[] = {"A", "a", "ab", "z"};
	GqlValueType *plain = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *row = gql_record_type(list_make1(gql_type_field("a", plain)), true);
	GqlValueType *outer = gql_record_type(list_make1(gql_type_field("nested", row)), false);
	GqlTypeField *items[4];

	for (int i = 0; i < 4; i++)
		items[i] = gql_type_field(names[i], i % 2 ? row : plain);
	for (int order = 0; order < 256; order++)
	{
		List	   *fields = NIL;
		int			seen = 0;

		for (int i = 0; i < 4; i++)
		{
			int			index = (order >> (2 * i)) & 3;

			seen |= 1 << index;
			fields = lappend(fields, items[index]);
		}
		if (seen != 15)
			continue;
		for (int mask = 0; mask < 16; mask++)
		{
			List	   *drop = list_make1(gql_type_field("absent", plain));
			GqlValueType *remove;

			for (int i = 0; i < 4; i++)
				if (mask & (1 << i))
					drop = lcons(gql_type_field(names[i], plain), drop);
			remove = gql_record_type(drop, false);
			for (int flags = 0; flags < 4; flags++)
			{
				bool		prefer = (flags & 1) != 0;
				GqlWorkingTypes src = gql_working_table(outer, fields, prefer);
				GqlWorkingTypes dst;
				GqlValueType *kept;
				GqlValueType *original = gql_type_variant(src.table->element, true);
				int			count = 0;

				src.ordered = (flags & 2) != 0;
				dst = gql_without_columns(&src, remove);
				kept = gql_filter_record_type(original, remove, true);
				VERIFY(kept->nullable && !kept->open && !dst.table->element->nullable);
				VERIFY(gql_disjoint_record_types(original, remove) == !mask);
				VERIFY(gql_disjoint_record_types(kept, dst.table->element));
				VERIFY(gql_disjoint_record_types(dst.table->element, remove));
				VERIFY(dst.record == outer && dst.ordered == src.ordered && dst.has_preference == prefer);
				VERIFY(list_length(src.table->element->fields) == 4 && list_length(gql_effective_columns(&src)) == 4);
				for (int i = 0; i < 4; i++)
				{
					int			index = prefer ? (order >> (2 * i)) & 3 : i;

					VERIFY(list_nth(gql_effective_columns(&src), i) == items[index]);
					VERIFY(gql_closed_field_type(kept, names[i]) == ((mask & (1 << i)) ? items[i]->type : NULL));
					if (!(mask & (1 << index)))
					{
						VERIFY(count < list_length(gql_effective_columns(&dst)));
						VERIFY(list_nth(gql_effective_columns(&dst), count) == items[index]);
						count++;
					}
				}
				VERIFY(list_length(kept->fields) + count == 4);
				VERIFY(list_length(dst.table->element->fields) == count);
				VERIFY(list_length(gql_effective_columns(&dst)) == count);
				/* §18.8 SR 2. Rebuild the expected row independently in
				 * canonical name order, with fresh descriptors for the nested
				 * fields. Test the two outer nullabilities separately. */
				for (int nullable = 0; nullable < 2; nullable++)
				{
					List	   *expected = NIL;
					GqlValueType *normal;
					GqlValueType *again;
					GqlValueType *actual = gql_binding_table_type(dst.table->element, nullable);

					for (int i = 0; i < 4; i++)
					{
						GqlValueType *field = gql_value_type(GQL_TYPED_BOOL, false);

						if (mask & (1 << i))
							continue;
						if (i % 2)
							field = gql_record_type(list_make1(gql_type_field("a", field)), true);
						expected = lappend(expected, gql_type_field(names[i], field));
					}
					normal = gql_binding_table_type(gql_record_type(expected, false), nullable);
					again = gql_binding_table_type(actual->element, actual->nullable);
					VERIFY(actual->family == GQL_TYPED_TABLE && !actual->open && actual->nullable == nullable);
					VERIFY(gql_material_row(actual->element) && actual->element == dst.table->element);
					VERIFY(!actual->labels && !actual->source && !actual->target && !actual->directed);
					VERIFY(gql_types_compatible(actual, normal) && gql_types_compatible(again, normal));
					VERIFY(!gql_type_precedence(again, actual) && !gql_type_precedence(normal, actual));
					VERIFY(!gql_types_compatible(normal, gql_type_variant(actual, !nullable)));
					VERIFY(gql_types_compatible(dst.table, gql_type_variant(actual, false)));
				}
				dst = gql_without_columns(&dst, remove);
				VERIFY(list_length(gql_effective_columns(&dst)) == count && dst.has_preference == prefer);
			}
		}
	}
}

/* The WP adapters abstract encoding and category lookup. Exercise the
 * corresponding server functions, including the 127-character boundary. */
static void
check_identifier_limits(void)
{
	char		name[GQL_IDENTIFIER_BUFSIZE + 4];
	const char *excluded[] = {"\302\200", "\302\240", "\342\200\213",
		"\342\200\250", "\342\200\251", "\315\270"};

	for (int i = 0; i <= 127; i++)
	{
		bool		forbidden = i < 32 || i == 127;

		memset(name, 'a', sizeof(name));
		name[0] = i;
		VERIFY(gql_visible_binding_name(name) == (i != 1));
		VERIFY(gql_identifier_has_forbidden_chars(name, 1, PG_UTF8) == forbidden);
		name[0] = 'a';
		name[126] = i;
		VERIFY(!gql_identifier_has_forbidden_chars(name, 126, PG_UTF8));
		VERIFY(gql_identifier_has_forbidden_chars(name, 127, PG_UTF8) == forbidden);
		VERIFY(gql_identifier_has_forbidden_chars(name, 128, PG_SQL_ASCII) == forbidden);
	}
	VERIFY(!gql_visible_binding_name(NULL));
	VERIFY(!gql_visible_binding_name(GQL_PRIVATE_PREFIX "sort1"));
	VERIFY(gql_identifier_has_forbidden_chars(GQL_PRIVATE_PREFIX "\343\201\202", 4, PG_UTF8));
	for (size_t i = 0; i < lengthof(excluded); i++)
	{
		int			len = strlen(excluded[i]);

		VERIFY(gql_identifier_has_forbidden_chars(excluded[i], len, PG_UTF8));
		for (int bytes = 1; bytes < len; bytes++)
			VERIFY(gql_identifier_has_forbidden_chars(excluded[i], bytes, PG_UTF8));
	}
	if (GetDatabaseEncoding() == PG_UTF8)
	{
		static const char *const unit[] = {"x", "\303\251", "\343\201\202", "\360\237\214\215"};

		for (size_t i = 0; i < lengthof(unit); i++)
		{
			int			len = strlen(unit[i]);

			for (int j = 0; j < 128; j++)
				memcpy(name + j * len, unit[i], len);
			VERIFY(!gql_identifier_too_long(name, 127 * len));
			VERIFY(gql_identifier_too_long(name, 128 * len));
			VERIFY(!gql_identifier_has_forbidden_chars(name, 127 * len, PG_UTF8));
			if (len > 1)
				VERIFY(gql_identifier_has_forbidden_chars(name, 127 * len - 1, PG_UTF8));
		}
	}
}

/* Token categories overlap. In particular, the parser can interpret a
 * double quoted value as a name or a string, depending on context. */
/* Compare each insertion point with one independent forward scan.
 * Unlike the SQL lexer corpus this includes surrogate positions and
 * the out-of-range endpoints. The UCD check separately validates rows. */
static void
check_identifier_positions(void)
{
	const size_t n = lengthof(gql_xid_ranges);
	size_t		linear = 0;

	VERIFY(xid_position(NULL, 0, 0) == 0);
	VERIFY(!xid_accept_position(NULL, 0, 0, true, 0));
	for (size_t j = 0; j < n; j++)
	{
		VERIFY(gql_xid_ranges[j].first <= gql_xid_ranges[j].last);
		VERIFY(j == 0 || gql_xid_ranges[j - 1].last < gql_xid_ranges[j].first);
	}
	for (uint32 cp = 0; cp <= 0x110000; cp++)
	{
		size_t		i = xid_position(gql_xid_ranges, n, cp);
		bool		contained;

		while (linear < n && cp > gql_xid_ranges[linear].last)
			linear++;
		contained = linear < n && gql_xid_ranges[linear].first <= cp;
		VERIFY(i == linear);
		VERIFY(xid_accept_position(gql_xid_ranges, n, cp, false, i) == contained);
		VERIFY(xid_accept_position(gql_xid_ranges, n, cp, true, i) ==
			   (contained && gql_xid_ranges[linear].start));
	}
	VERIFY(xid_position(gql_xid_ranges, n, UINT32_MAX) == n);
}

static void
check_binding_domain(void)
{
	GqlQuery   *query = palloc0(sizeof(GqlQuery));
	GqlQuery   *source = palloc0(sizeof(GqlQuery));
	GqlRepeatedPath *repeat = palloc0(sizeof(GqlRepeatedPath));
	GqlBinding	entity = {.graph = &query->working_graph, .owner = repeat};
	GqlBindings bindings = {.entities = &entity, .count = 1};
	GqlEdgePattern edge = {.binding = 1};
	GqlTermFilter term = {.hop = &edge};
	GqlExistsProbe probe = {.source_slots = list_make1(&entity)};
	GqlExpr		expr = {.unit_scalar = true, .scalar_terms = GQL_QUERY_MAX_RESULT_TERMS};
	GqlScalarProgram program = {.element_results = probe.source_slots};
	int			slots[] = {7};

	VERIFY(!binding_uses_property_map(&bindings, 0));
	query->working_graph.typed_properties = true;
	VERIFY(binding_uses_property_map(&bindings, 0));
	VERIFY(!binding_uses_property_map(&bindings, -1) && !binding_uses_property_map(&bindings, 1));
	VERIFY(!term_local_binding(&bindings, 0, &term) && term_local_binding(&bindings, 1, &term));
	term.iteration = repeat;
	VERIFY(!term_local_binding(&bindings, -1, &term) && term_local_binding(&bindings, 0, &term));
	VERIFY(stage_match_predicate(query, &bindings));
	query->select_input = source;
	VERIFY(!stage_match_predicate(query, &bindings));
	bindings.witness_clause = 1;
	VERIFY(stage_match_predicate(query, &bindings));
	query->batched_fixed_match = true;
	VERIFY(!stage_match_predicate(query, &bindings));
	VERIFY(!exists_probe_uses_literal_slots(&probe));
	probe.nliterals = 1;
	VERIFY(!exists_probe_uses_literal_slots(&probe));
	probe.varying_source = true;
	VERIFY(exists_probe_uses_literal_slots(&probe));
	VERIFY(staged_result_scalar(&expr));
	expr.scalar_terms++;
	VERIFY(!staged_result_scalar(&expr));
	expr.kind = GQL_EXPR_COMPOUND;
	expr.scalar_program = &program;
	VERIFY(staged_result_scalar(&expr));
	VERIFY(program_inputs_fit(MaxTupleAttributeNumber * MaxTupleAttributeNumber));
	VERIFY(!program_inputs_fit(MaxTupleAttributeNumber * MaxTupleAttributeNumber + 1));
	VERIFY(fixed_outer_binding(&entity, 0, NULL) == -1);
	entity.ambient_index = 3;
	VERIFY(fixed_outer_binding(&entity, 0, NULL) == 2 && fixed_outer_binding(&entity, 0, slots) == 7);
	for (unsigned mask = 0; mask < 8; mask += 2)
	{
		entity.labels = (mask & 2) != 0;
		entity.properties = (mask & 4) != 0;
		VERIFY(fixed_node_product_fields(&entity) == mask);
	}
	list_free(probe.source_slots);
	pfree(repeat);
	pfree(source);
	pfree(query);
}

static void
check_plan_inputs(void)
{
	GqlPattern	pattern = {.nedges = 3};
	GqlSubpath	sub = {.first_node = 2, .last_node = 2};
	GqlExpr		arg = {.kind = GQL_EXPR_GRAPH_ID, .path = &pattern};
	GqlExpr		expr = {.kind = GQL_EXPR_AGGREGATE, .aggregate = GQL_AGG_MIN, .operand = &arg};
	GqlTest		test = {.left = &arg, .comparison = GQL_COMPARE_EQ, .argument = 7};
	GqlScalarExpr scalar = {.kind = GQL_SCALAR_LITERAL};
	GqlQuery   *query = palloc0(sizeof(GqlQuery));
	GqlQueryPlan *plan = palloc0(sizeof(GqlQueryPlan));
	GqlQueryPlan *inner = palloc0(sizeof(GqlQueryPlan));
	GqlNodePattern node = {.insert_properties = list_make1(&arg)};
	GqlEdgePattern edge = {.direction = GQL_EDGE_OUTGOING, .binding = 3};
	GqlInsertElement insert = {.node = &node, .edge = &edge};

	VERIFY(path_terms(&arg) == 3);
	arg.subpath = &sub;
	VERIFY(path_terms(&arg) == 0);
	sub.last_node++;
	VERIFY(path_terms(&arg) == 1 && regular_local_path(&arg, &pattern, NULL));
	VERIFY(graph_id_equality_arg(&test) == 7 && !regular_path_pair(&test));
	VERIFY(unit_extremum_operand(&expr, true) == &arg && !unit_extremum_operand(&expr, false));
	VERIFY(!set_function_can_eliminate_null(plan, &expr));
	plan->nullable_match = true;
	VERIFY(set_function_can_eliminate_null(plan, &expr));
	expr.horizontal = true;
	VERIFY(!unit_extremum_operand(&expr, true) && !set_function_can_eliminate_null(plan, &expr));
	arg.group_members = list_make1(&node);
	arg.group_broadcasts = list_make1(&edge);
	VERIFY(compound_group_members(&expr) == arg.group_members);
	VERIFY(compound_group_broadcasts(&expr) == arg.group_broadcasts);
	expr.horizontal = false;
	VERIFY(compound_group_members(&expr) == NIL && compound_group_broadcasts(&expr) == NIL);
	test.right_expr = &expr;
	arg.kind = GQL_EXPR_PATH_LENGTH;
	expr.kind = GQL_EXPR_EDGE_IDS;
	VERIFY(regular_path_pair(&test));
	arg.kind = GQL_EXPR_PROPERTY;
	expr.kind = GQL_EXPR_COMPOUND;
	expr.compound = &scalar;
	VERIFY(exists_simple_filter_key(&test) && !regular_path_pair(&test));
	VERIFY(bare_scalar_literal(&scalar, JSONBOID) && !bare_scalar_literal(NULL, JSONBOID));
	scalar.value.approximate = true;
	VERIFY(bare_scalar_literal(&scalar, FLOAT8OID));
	scalar.value.bound_type = INT8OID;
	VERIFY(!bare_scalar_literal(&scalar, FLOAT8OID) && bare_scalar_literal(&scalar, INT8OID));
	scalar.kind = GQL_SCALAR_REFERENCE;
	VERIFY(!exists_simple_filter_key(&test));
	for (int i = 0; i <= GQL_EXISTS_SOURCE_ARITHMETIC_PROGRAM; i++)
	{
		GqlExistsSourceKind k = (GqlExistsSourceKind) i;

		VERIFY(exists_source_label_slot(k) == (i == GQL_EXISTS_SOURCE_NODE_LABEL || i == GQL_EXISTS_SOURCE_EDGE_LABEL));
		VERIFY(exists_source_arithmetic_slot(k) == (i == GQL_EXISTS_SOURCE_ADDITIVE_OP || i == GQL_EXISTS_SOURCE_MULTIPLICATIVE_OP));
	}
	VERIFY(insert_element_properties(&insert) == node.insert_properties);
	insert.node = NULL;
	VERIFY(insert_element_properties(&insert) == NIL);
	VERIFY(request_dispatch_owner(inner) == inner);
	inner->argument_plan = plan;
	VERIFY(request_dispatch_owner(inner) == plan);
	query->npatterns = 1;
	query->patterns = &pattern;
	query->batched_fixed_match = true;
	query->nmatch_clauses = GQL_FIXED_CHAIN_BATCH_SIZE;
	VERIFY(!wide_fixed_chain(query));
	query->nmatch_clauses++;
	VERIFY(wide_fixed_chain(query));
	arg.type = INT8OID;
	VERIFY(needs_deferred_property_cast(query, &arg));
	pattern.nedges = 0;
	VERIFY(!needs_deferred_property_cast(query, &arg) && mutation_has_unique_match(query, 3));
	pattern.nedges = 1;
	pattern.edges = &edge;
	VERIFY(mutation_has_unique_match(query, 3) && !mutation_has_unique_match(query, 4));
	edge.direction = GQL_EDGE_EITHER;
	VERIFY(!mutation_has_unique_match(query, 3));
}

/* Exercise the server width function and memcmp used by utf8_domain.h.
 * Include an embedded NUL and all partitions of the same input. */
static void
check_utf8_boundaries(void)
{
	static const char data[] = "\0\xc2\xa2\xe3\x81\x82\xf0\x9f\x98\x80";
	static const int offsets[] = {0, 1, 3, 6, 10};
	int			bytes = sizeof(data) - 1;

	for (int i = 0; i < lengthof(offsets) - 1; i++)
	{
		int			start = offsets[i];
		int			end = offsets[i + 1];

		VERIFY(utf8_prefix_bytes(data, bytes, i) == start);
		VERIFY(utf8_previous_offset(data, end) == start);
		VERIFY(utf8_trim_offset(data + start, end - start, data, bytes) == start);
		VERIFY(!utf8_char_in_trim_set(data + start, end - start, data, start));
		VERIFY(utf8_char_in_trim_set(data + start, end - start, data, end));
	}
	for (int i = 0; i <= bytes; i++)
	{
		int			pos = utf8_position_advance(data, i, 1);

		VERIFY(utf8_position_advance(data + i, bytes - i, pos) == 5);
		VERIFY(utf8_prefix_bytes(data, i, 20) == i);
	}
	VERIFY(utf8_character_span(4, 3) == 1 && utf8_character_span(0, 3) == 1);
	VERIFY(utf8_previous_offset("\x80\x80", 2) == 0);
	VERIFY(utf8_char_in_trim_set(" ", 1, NULL, 0));
	VERIFY(!utf8_char_in_trim_set(data, 1, NULL, 0));
}

/* Cross-check the WP model against the server's OIDs and enum values. */
static void
check_truth_tables(void)
{
	static const GqlBooleanTruth expected[3][3] = {
		{GQL_BOOL_FALSE, GQL_BOOL_UNKNOWN, GQL_BOOL_TRUE},
		{GQL_BOOL_UNKNOWN, GQL_BOOL_UNKNOWN, GQL_BOOL_UNKNOWN},
		{GQL_BOOL_TRUE, GQL_BOOL_UNKNOWN, GQL_BOOL_FALSE}
	};
	static const int orders[] = {PG_INT32_MIN, -1, 0, 1, PG_INT32_MAX};

	for (int i = 0; i < lengthof(orders); i++)
	{
		int			n = orders[i];
		bool		match[] = {n == 0, n != 0, n < 0, n <= 0, n > 0, n >= 0};

		for (int j = 0; j < lengthof(match); j++)
			VERIFY(gql_order_truth((GqlComparison) j, n) == (match[j] ? GQL_BOOL_TRUE : GQL_BOOL_FALSE));
	}
	for (int i = 0; i < 3; i++)
	{
		GqlBooleanTruth a = (GqlBooleanTruth) i;

		VERIFY(gql_negate_truth(gql_negate_truth(a)) == a);
		for (int j = 0; j < 3; j++)
		{
			GqlBooleanTruth b = (GqlBooleanTruth) j;
			GqlComparison test = j == 0 ? GQL_COMPARE_IS_FALSE :
				j == 1 ? GQL_COMPARE_IS_UNKNOWN : GQL_COMPARE_IS_TRUE;

			VERIFY(gql_truth_result(test, a) == (i == j ? GQL_BOOL_TRUE : GQL_BOOL_FALSE));
			VERIFY(gql_truth_result((GqlComparison) (test + 1), a) == (i != j ? GQL_BOOL_TRUE : GQL_BOOL_FALSE));
			VERIFY(gql_xor_truth(a, b) == expected[i][j]);
			VERIFY(gql_binary_truth(true, a, b) == (i == 0 || j == 0 ? GQL_BOOL_FALSE :
					i == 2 && j == 2 ? GQL_BOOL_TRUE : GQL_BOOL_UNKNOWN));
			VERIFY(gql_binary_truth(false, a, b) == (i == 2 || j == 2 ? GQL_BOOL_TRUE :
					i == 0 && j == 0 ? GQL_BOOL_FALSE : GQL_BOOL_UNKNOWN));
		}
	}
}

static void
check_boolean_program_shapes(void)
{
	GqlExpr		left = {.kind = GQL_EXPR_GRAPH_ID};
	GqlExpr		right = left;
	GqlTest		test = {.left = &left};
	GqlScalarExpr child = {.kind = GQL_SCALAR_NORMALIZED};
	GqlScalarExpr expr = {.left = &child};

	for (int op = GQL_COMPARE_EQ; op <= GQL_COMPARE_BOOLEAN; op++)
	{
		test.comparison = (GqlComparison) op;
		left = (GqlExpr) {.kind = GQL_EXPR_GRAPH_ID};
		test.right_expr = NULL;
		VERIFY(boolean_program_identity_test(&test) ==
			   (op == GQL_COMPARE_IS_NULL || op == GQL_COMPARE_IS_NOT_NULL));
		test.right_expr = &right;
		for (int mask = 0; mask < 16; mask++)
		{
			right.edge_endpoint = (mask & 1) != 0;
			right.witness_arg = (mask & 2) != 0;
			left.source_column = (mask & 4) != 0;
			left.binding = mask & 8 ? -1 : 0;
			VERIFY(boolean_program_identity_test(&test) == (!mask && op <= GQL_COMPARE_GE));
		}
	}
	for (int k = 0; k <= GQL_SCALAR_TYPED_TEST; k++)
	{
		bool		product = k == GQL_SCALAR_MULTIPLY || k == GQL_SCALAR_DIVIDE;
		bool		arithmetic = product || k == GQL_SCALAR_ADD || k == GQL_SCALAR_SUBTRACT;
		bool		predicate = k == GQL_SCALAR_COMPARE || k == GQL_SCALAR_IS_TEST ||
			k == GQL_SCALAR_AND || k == GQL_SCALAR_OR || k == GQL_SCALAR_XOR;
		const GqlScalarExpr *normalized = k == GQL_SCALAR_NOT ? &child :
			k == GQL_SCALAR_NORMALIZED ? &expr : NULL;

		expr.kind = (GqlScalarKind) k;
		VERIFY(boolean_program_normalized(&expr) == normalized);
		VERIFY(boolean_program_predicate(&expr) == predicate);
		VERIFY(boolean_program_string_unary(&expr) ==
			   (k == GQL_SCALAR_NORMALIZE || k == GQL_SCALAR_CHAR_LENGTH || k == GQL_SCALAR_TRIM ||
				k == GQL_SCALAR_UPPER || k == GQL_SCALAR_LOWER ? &expr : normalized));
		VERIFY(unparenthesized_arithmetic(&expr) == arithmetic);
		VERIFY(boolean_product_link(&expr) == product);
		VERIFY(captured_primary_input(&expr) == (arithmetic ? &child : &expr));
		expr.nested_value_expression = true;
		VERIFY(captured_primary_input(&expr) == &expr && !boolean_product_link(&expr));
		expr.nested_value_expression = false;
		expr.right = &child;
		VERIFY(!captured_primary_has_sign(&expr) && captured_primary_input(&expr) == &expr);
		if (k == GQL_SCALAR_TRIM)
			VERIFY(!boolean_program_string_unary(&expr));
		expr.right = NULL;
	}
	expr.kind = GQL_SCALAR_NOT;
	child.kind = GQL_SCALAR_NORMALIZE;
	VERIFY(boolean_program_predicate(&expr) && !boolean_program_normalized(&expr));
	expr.kind = GQL_SCALAR_REFERENCE;
	expr.reference = &left;
	VERIFY(!boolean_program_json_property(&expr));
	left = (GqlExpr) {.kind = GQL_EXPR_PROPERTY, .type = JSONBOID};
	for (int mask = 0; mask < 32; mask++)
	{
		left.map_property = (mask & 1) != 0;
		left.witness_arg = (mask & 2) != 0;
		left.binding = mask & 4 ? -1 : 0;
		left.source_column = (mask & 8) != 0;
		left.property_key_sql = mask & 16 ? "k" : NULL;
		VERIFY(boolean_program_property(&left) == (mask == 1));
		VERIFY(boolean_program_json_property(&expr) == (mask == 0));
	}
	VERIFY(!boolean_program_property(NULL) && !boolean_program_json_property_ref(NULL));
}

static void
check_assignment_domains(void)
{
	static const struct
	{
		GqlTypeBounds bounds;
		uint32		allowed;
	} cases[] = {
		{{GQL_BOUND_NONE, -1, -1}, GQL_TYPED_STRING | GQL_TYPED_BOOL | GQL_TYPED_FLOAT | GQL_TYPED_DEC},
		{{GQL_BOUND_SIGNED, 0, 0}, 0},
		{{GQL_BOUND_SIGNED, 0, 256}, GQL_TYPED_INT | GQL_TYPED_DEC},
		{{GQL_BOUND_UNSIGNED, 0, 257}, 0},
		{{GQL_BOUND_UNSIGNED, 0, 1}, GQL_TYPED_INT | GQL_TYPED_DEC},
		{{GQL_BOUND_DECIMAL, 16383, 147455}, GQL_TYPED_INT | GQL_TYPED_DEC},
		{{GQL_BOUND_DECIMAL, 16383, 147456}, 0},
		{{GQL_BOUND_UNSIGNED_DECIMAL, 1, 1}, GQL_TYPED_INT | GQL_TYPED_DEC},
		{{GQL_BOUND_UNSIGNED_DECIMAL, 16384, 16384}, 0},
		{{GQL_BOUND_LENGTH, 0, 131072}, GQL_TYPED_STRING},
		{{GQL_BOUND_LENGTH, 0, 131073}, 0},
		{{GQL_BOUND_LENGTH, 2, 1}, 0},
		{{GQL_BOUND_FLOAT32, -1, 32}, 0},
		{{GQL_BOUND_FLOAT32, 0, 32}, GQL_TYPED_FLOAT},
		{{GQL_BOUND_FLOAT32, 0, 64}, 0}
	};
	static const uint32 families[] = {GQL_TYPED_STRING, GQL_TYPED_BOOL, GQL_TYPED_FLOAT,
		GQL_TYPED_DEC, GQL_TYPED_INT, GQL_TYPED_DATE, GQL_TYPED_LIST};

	for (int i = 0; i < lengthof(cases); i++)
		for (int j = 0; j < lengthof(families); j++)
			VERIFY(valid_assignment_component(families[j], cases[i].bounds) ==
				   ((families[j] & cases[i].allowed) != 0));
}

/* A pattern with n edges ends on the node at slot 2n. */
static void
check_plan_sources(void)
{
	GqlNodePattern nodes[3] = {{0}};
	GqlEdgePattern edges[2] = {{0}};
	GqlPattern	pattern = {0};
	GqlGraphRef graph = {0};
	GqlGraphRef outer = {0};
	GqlExpr	   *expr = palloc0_object(GqlExpr);
	GqlQueryPlan *plan = palloc0_object(GqlQueryPlan);
	GqlScalarExpr *scalar = palloc0_object(GqlScalarExpr);
	GqlTest		test = {0};
	char		names[] = "abcde";

	pattern.nodes = nodes;
	pattern.edges = edges;
	pattern.graph = &graph;
	nodes[0].name = names;
	nodes[1].name = names + 2;
	nodes[2].name = names + 4;
	edges[0].name = names + 1;
	edges[1].name = names + 3;
	for (int n = 0; n <= 2; n++)
	{
		pattern.nedges = n;
		for (int t = 0; t <= 2 * n; t++)
			VERIFY(exists_pattern_name(&pattern, t) == names + t);
	}
	VERIFY(!mutation_witness_projection(NULL));
	test.comparison = GQL_COMPARE_EQ;
	VERIFY(boolean_program_scalar_test(&test) == NULL);
	test.left = expr;
	expr->compound = scalar;
	for (int mask = 0; mask < 32; mask++)
	{
		expr->kind = mask & 1 ? GQL_EXPR_VARIABLE : GQL_EXPR_PROPERTY;
		expr->path = mask & 2 ? &pattern : NULL;
		expr->elementwise = (mask & 4) != 0;
		expr->horizontal = (mask & 8) != 0;
		VERIFY(mutation_witness_projection(expr) == ((mask & 15) != 0));
		expr->source_column = mask & 2 ? 0 : 1;
		expr->element_graph = &outer;
		VERIFY(path_operand_graph(expr) == (mask & 2 ? &graph : &outer));
		test.comparison = mask & 16 ? GQL_COMPARE_BOOLEAN : GQL_COMPARE_EQ;
		expr->row_scalar = (mask & 1) != 0;
		VERIFY(boolean_program_scalar_test(&test) == ((mask & 17) == 17 ? scalar : NULL));
		plan->exists_row_guard = mask & 4 ? names : NULL;
		plan->can_warn_on_evaluation = (mask & 8) != 0;
		VERIFY(exists_row_guard(plan) == ((mask & 12) == 12 ? names : NULL));
	}
	pfree(scalar);
	pfree(plan);
	pfree(expr);
}

/* Check the clause lookup against linear search on all partitions
 * of a short pattern list. Empty clauses cannot be emitted by the parser. */
static void
check_clause_lookup(void)
{
	GqlQuery   *query = palloc0_object(GqlQuery);
	GqlMatchClause *clauses = palloc0_array(GqlMatchClause, 10);
	GqlOrderKey key = {0};

	query->match_clauses = clauses;
	for (int cuts = 0; cuts < 512; cuts++)
	{
		int			count = 0;
		int			expect = 0;

		for (int i = 1; i < 10; i++)
			if (cuts & (1 << (i - 1)))
				clauses[count++].end = i;
		clauses[count++].end = 10;
		query->nmatch_clauses = count;
		for (int i = 0; i < 10; i++)
		{
			while (clauses[expect].end <= i)
				expect++;
			VERIFY(match_clause_index(query, i) == expect);
		}
	}
	for (int flags = 0; flags < 256; flags++)
	{
		bool		fixed = !(flags & 7);

		query->mutation = (flags & 1) ? GQL_MUTATION_INSERT : GQL_MUTATION_NONE;
		query->quantified = (flags & 2) != 0;
		query->has_path_selection = (flags & 4) != 0;
		query->is_select = (flags & 8) != 0;
		query->select_input = (flags & 16) ? query : NULL;
		query->grouping = (flags & 32) ? GQL_GROUP_EXPLICIT : GQL_GROUP_NONE;
		query->working_graph.auth_role = (flags & 64) ? 1 : InvalidOid;
		key.contains_aggregate = (flags & 128) != 0;
		VERIFY(can_stage_fixed_predicates(query) == fixed);
		VERIFY(binding_sqlstate(query, ERRCODE_UNDEFINED_COLUMN) ==
			   ((flags & 15) == 0 ? ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION : ERRCODE_UNDEFINED_COLUMN));
		VERIFY(match_overlap_sqlstate(query, ERRCODE_DUPLICATE_ALIAS) ==
			   ((flags & 79) == 64 ? ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION : ERRCODE_DUPLICATE_ALIAS));
		VERIFY(can_compile_scalar_probe(query) == ((flags & 63) == 0));
		VERIFY(defer_input_aggregate(query, &key) == ((flags & 207) == 192));
	}
	pfree(clauses);
	pfree(query);
}

static void
check_plan_domains(void)
{
	static const Oid types[] = {INT4OID, INT8OID, FLOAT8OID, NUMERICOID,
	TIMESTAMPOID, TIMESTAMPTZOID, INTERVALOID, DATEOID, TEXTOID, InvalidOid};
	static const bool shared[GQL_SCALAR_TYPED_TEST + 1] = {
		[GQL_SCALAR_ADD] = true, [GQL_SCALAR_SUBTRACT] = true, [GQL_SCALAR_MULTIPLY] = true,
		[GQL_SCALAR_DIVIDE] = true, [GQL_SCALAR_NUMERIC_FUNC] = true, [GQL_SCALAR_CONCAT] = true,
		[GQL_SCALAR_CHAR_LENGTH] = true, [GQL_SCALAR_BYTE_LENGTH] = true, [GQL_SCALAR_NORMALIZE] = true,
		[GQL_SCALAR_TRIM] = true, [GQL_SCALAR_UPPER] = true, [GQL_SCALAR_LOWER] = true,
		[GQL_SCALAR_LEFT] = true, [GQL_SCALAR_RIGHT] = true
	};
	GqlQuery   *query = palloc0(sizeof(GqlQuery));
	GqlQueryPlan *plan = palloc0(sizeof(GqlQueryPlan));
	GqlPattern	pattern = {0};
	GqlValueType type = {0};
	GqlExpr		arg = {.kind = GQL_EXPR_PROPERTY};
	GqlExpr		expr = {.kind = GQL_EXPR_AGGREGATE, .operand = &arg, .aggregate = GQL_AGG_AVG};
	GqlScalarExpr scalar = {.kind = GQL_SCALAR_LITERAL, .reference = &arg};
	GqlTest		test = {.left = &arg, .comparison = GQL_COMPARE_BOOLEAN};
	GqlLabelFilter labels = {0};

	VERIFY(!scalar_is_arithmetic(NULL) && !untyped_property(NULL));
	VERIFY(untyped_null_literal(&scalar) && capturable_additive_leaf(&scalar));
	VERIFY(closed_numeric_carrier(NULL) == InvalidOid);
	type.family = GQL_TYPED_FLOAT;
	VERIFY(closed_numeric_carrier(&type) == FLOAT8OID);
	type.family = GQL_TYPED_DEC;
	VERIFY(closed_numeric_carrier(&type) == NUMERICOID);
	type.family |= GQL_TYPED_FLOAT;
	VERIFY(closed_numeric_carrier(&type) == InvalidOid);
	for (int i = 0; i < lengthof(types); i++)
	{
		VERIFY(supported_numeric_type(types[i]) == (i < 4));
		arg.type = types[i];
		VERIFY(request_exact_avg(&expr, true) == (i != 2));
		VERIFY(!request_exact_avg(&expr, false));
		for (int j = 0; j < lengthof(types); j++)
			for (int op = 0; op < 4; op++)
			{
				Oid			expected = InvalidOid;

				scalar.request_semantics = op != 0;
				scalar.kind = op < 2 ? GQL_SCALAR_ADD : op == 2 ? GQL_SCALAR_SUBTRACT : GQL_SCALAR_MULTIPLY;
				if (op == 1 && i == 6 && (j == 4 || j == 5))
					expected = types[j];
				if ((op == 1 || op == 2) && (i == 4 || i == 5) && j == 6)
					expected = types[i];
				VERIFY(datetime_arithmetic_type(&scalar, types[i], types[j]) == expected);
			}
	}
	scalar.right = &scalar;
	for (int k = 0; k < lengthof(shared); k++)
	{
		scalar.kind = (GqlScalarKind) k;
		VERIFY(shareable_exists_scalar_operator(scalar.kind) == shared[k]);
		{
			GqlScalarExpr left = {0};
			GqlScalarExpr fallback = {0};

			scalar.left = &left;
			scalar.otherwise = &fallback;
			VERIFY(conditional_result_child(&scalar, false) ==
				   (k == GQL_SCALAR_NULLIF || k == GQL_SCALAR_COALESCE ? &left :
					k == GQL_SCALAR_CASE || k == GQL_SCALAR_SIMPLE_CASE ? &scalar : NULL));
			VERIFY(conditional_result_child(&scalar, true) ==
				   (k == GQL_SCALAR_CASE ? &fallback : k == GQL_SCALAR_COALESCE ? &scalar : NULL));
			scalar.otherwise = scalar.left = NULL;
		}
		for (int j = 0; j <= GQL_COMPARE_BOOLEAN; j++)
		{
			bool		accepts = k == GQL_SCALAR_IS_TEST &&
				(j == GQL_COMPARE_IS_NULL || j == GQL_COMPARE_IS_NOT_NULL);

			scalar.comparison = (GqlComparison) j;
			scalar.right = NULL;
			VERIFY(predicate_accepts_union(&scalar) == (accepts || k == GQL_SCALAR_TYPED_TEST));
			scalar.right = &scalar;
			VERIFY(predicate_accepts_union(&scalar) == accepts);
		}
		VERIFY(is_choice(&scalar) == (k == GQL_SCALAR_CASE || k == GQL_SCALAR_SIMPLE_CASE || k == GQL_SCALAR_COALESCE));
		VERIFY(scalar_is_arithmetic(&scalar) == (k >= GQL_SCALAR_ADD && k <= GQL_SCALAR_DIVIDE));
		VERIFY(arithmetic_has_recursive_left(&scalar) == (k == GQL_SCALAR_ADD || k == GQL_SCALAR_SUBTRACT));
		VERIFY(!captured_product(&scalar));
		VERIFY(unparenthesized_concat(&scalar) == (k == GQL_SCALAR_CONCAT));
		VERIFY(unary_exists_guard(&scalar) == (k == GQL_SCALAR_NOT || k == GQL_SCALAR_IS_TEST));
		VERIFY(boolean_program_string_slice(&scalar) == (k == GQL_SCALAR_LEFT || k == GQL_SCALAR_RIGHT));
	}
	VERIFY(is_standalone_return(query) && !request_reference_diagnostics(query));
	query->working_graph.auth_role = 1;
	query->working_graph.reference_graph = 2;
	query->quantified = true;
	VERIFY(request_reference_diagnostics(query) && supports_typed_group_read(query, &pattern));
	VERIFY(supports_typed_group_results(query) && !supports_typed_write(query, &query->working_graph));
	query->mutation = GQL_MUTATION_SET;
	VERIFY(supports_typed_write(query, &query->working_graph) && !supports_typed_group_results(query));
	query->optional_match = true;
	VERIFY(!supports_typed_write(query, &query->working_graph));
	query->is_select = query->distinct = true;
	VERIFY(empty_distinct_select(query) && !result_uses_binding_aliases(query, plan));
	VERIFY(!window_has_page_error(&plan->window));
	plan->window.offset_error = GQL_PAGE_COUNT_OVERFLOW;
	VERIFY(window_has_page_error(&plan->window));
	plan->request_semantics = true;
	VERIFY(can_buffer_read_pages(plan));
	VERIFY(!has_label_filter(&labels) && !is_group_list(&expr) && !row_scalar_has_inputs(&expr));
	VERIFY(!deferred_element_result(&expr) && !exists_computed_filter_operand(&expr));
	VERIFY(reverse_edge_direction(GQL_EDGE_INCOMING) == GQL_EDGE_OUTGOING);
	VERIFY(reverse_edge_direction(GQL_EDGE_OUTGOING) == GQL_EDGE_INCOMING);
	VERIFY(reverse_edge_direction(GQL_EDGE_EITHER) == GQL_EDGE_EITHER);
	VERIFY(untyped_property(&arg) && scalar_boolean_test(&test) && select_last_property(&arg, true));
	VERIFY(expression_scope(&arg) == GQL_SCOPE_START);
	arg.binding = 2;
	VERIFY(expression_scope(&arg) == GQL_SCOPE_ENDPOINTS);
	arg.kind = GQL_EXPR_GRAPH_ID;
	VERIFY(boolean_program_identity(&arg) && expr_is_element_identity(&arg));
	arg.kind = GQL_EXPR_EXISTS;
	scalar.kind = GQL_SCALAR_REFERENCE;
	VERIFY(bare_exists_test(&scalar) && expression_scope(&arg) == GQL_SCOPE_PATH);
	expr.type = JSONBOID;
	VERIFY(checked_scalar_order(&expr, true) && !checked_scalar_order(&expr, false));
	VERIFY(first_distinct_key(&expr, 3, 3) && !first_distinct_key(&expr, 4, 3));
	expr.order_key = true;
	VERIFY(first_distinct_key(&expr, 4, 3));
}

static void
check_parse_domains(void)
{
	enum {NUMBER = 1, NAME = 2, STRING_VALUE = 4, WORD = 8, COMPARE = 16};
	static const unsigned char ranks[GQL_SCALAR_TYPED_TEST + 1] = {
		[GQL_SCALAR_XOR] = 1, [GQL_SCALAR_OR] = 1, [GQL_SCALAR_AND] = 2,
		[GQL_SCALAR_IS_TEST] = 3, [GQL_SCALAR_COMPARE] = 3, [GQL_SCALAR_CONCAT] = 4,
		[GQL_SCALAR_ADD] = 5, [GQL_SCALAR_SUBTRACT] = 5,
		[GQL_SCALAR_MULTIPLY] = 6, [GQL_SCALAR_DIVIDE] = 6
	};
	static const unsigned char tokens[TOKEN_DOUBLE_PERIOD + 1] = {
		[TOKEN_NUMBER] = NUMBER | WORD, [TOKEN_EXTENDED_INTEGER] = NUMBER | WORD,
		[TOKEN_APPROX_NUMBER] = NUMBER | WORD, [TOKEN_PARAMETER] = WORD,
		[TOKEN_IDENTIFIER] = NAME | WORD, [TOKEN_DELIMITED_IDENTIFIER] = NAME,
		[TOKEN_DOUBLE_QUOTED] = NAME | STRING_VALUE, [TOKEN_STRING] = STRING_VALUE,
		[TOKEN_BYTE_STRING] = WORD, ['<'] = COMPARE, ['>'] = COMPARE, ['='] = COMPARE,
		[TOKEN_LESS_EQUAL] = COMPARE, [TOKEN_GREATER_EQUAL] = COMPARE,
		[TOKEN_NOT_EQUAL] = COMPARE, [TOKEN_LEFT_ARROW] = COMPARE
	};
	GqlParser	parser = {0};
	List	   *flags = NIL;
	GqlLabelFilter labels = {0};
	GqlExpr		ref = {.kind = GQL_EXPR_PATH_LENGTH};
	GqlScalarExpr operand = {.kind = GQL_SCALAR_REFERENCE, .reference = &ref};

	GqlEdgePattern edges[4] = {0};
	GqlRepeatedPath *markers[4] = {0};
	GqlRepeatedPath repeated = {0};
	GqlPattern	path = {.edges = edges, .repeats = markers};

	for (int bits = 0; bits < 256; bits++)
	{
		for (int j = 0; j < 4; j++)
		{
			edges[j].quantified = (bits & (1 << j)) != 0;
			markers[j] = (bits & (16 << j)) ? &repeated : NULL;
		}
		for (path.nedges = 0; path.nedges <= 4; path.nedges++)
		{
			int			mask = (1 << path.nedges) - 1;

			VERIFY(pattern_has_quantifier(&path) == (((bits | (bits >> 4)) & mask) != 0));
		}
	}

	for (int i = 0; i < lengthof(ranks); i++)
		VERIFY(scalar_precedence((GqlScalarKind) i) == ranks[i]);
	for (int t = 0; t < lengthof(tokens); t++)
	{
		int			mask;

		parser.token = t;
		mask = (numeric_token(&parser) ? NUMBER : 0) |
			(name_token(&parser) ? NAME : 0) | (string_token(&parser) ? STRING_VALUE : 0) |
			(non_delimiter_token(t) ? WORD : 0) | (comparison_token(t) ? COMPARE : 0);
		VERIFY(mask == tokens[t]);
		VERIFY(starts_quantifier(&parser) == (t == '*' || t == '{' || t == '+'));
		VERIFY(starts_edge(&parser) == (t == '-' || t == TOKEN_LEFT_ARROW ||
									   t == TOKEN_MINUS_BRACKET || t == TOKEN_LEFT_ARROW_BRACKET));
		VERIFY(starts_full_tilde_edge(&parser) == (t == TOKEN_TILDE_LEFT_BRACKET || t == TOKEN_LEFT_ARROW_TILDE_BRACKET));
		VERIFY(starts_simplified_factor(&parser) ==
			   ((tokens[t] & NAME) != 0 || t == '(' || t == '!' || t == '%' ||
				t == '<' || t == '~' || t == '-' || t == TOKEN_LEFT_ARROW_TILDE));
		VERIFY(starts_simplified_path(&parser) == (t == TOKEN_MINUS_SLASH || t == TOKEN_LEFT_MINUS_SLASH ||
												  t == TOKEN_TILDE_SLASH || t == TOKEN_LEFT_TILDE_SLASH));
		VERIFY(starts_tilde_match_edge(&parser) == (starts_full_tilde_edge(&parser) || t == '~' ||
											 t == TOKEN_LEFT_ARROW_TILDE || t == TOKEN_TILDE_RIGHT_ARROW));
		VERIFY(starts_full_edge(&parser) == (starts_full_tilde_edge(&parser) ||
										 t == TOKEN_MINUS_BRACKET || t == TOKEN_LEFT_ARROW_BRACKET));
		VERIFY(starts_match_edge(&parser) == (starts_edge(&parser) || starts_tilde_match_edge(&parser) ||
										  starts_simplified_path(&parser) || t == TOKEN_RIGHT_ARROW ||
										  t == TOKEN_BOTH_ARROWS));
		if (t < 256)
			VERIFY(quoted_sequence_delimiter((char) t) == (t == 34 || t == 39 || t == 96));
	}
	VERIFY(!has_parsed_label_filter(&labels));
	labels.names = list_make1("x");
	VERIFY(has_parsed_label_filter(&labels));
	VERIFY(!is_value_expression_primary(&operand, TOKEN_IDENTIFIER));
	VERIFY(!element_predicate_operand(&operand));
	ref.kind = GQL_EXPR_VARIABLE;
	VERIFY(element_predicate_operand(&operand));
	operand.nested_value_expression = true;
	VERIFY(!element_predicate_operand(&operand));
	operand.kind = GQL_SCALAR_LITERAL;
	operand.nested_value_expression = false;
	VERIFY(!element_predicate_operand(&operand));
	ref.kind = GQL_EXPR_PATH_LENGTH;
	operand.kind = GQL_SCALAR_REFERENCE;
	operand.nested_value_expression = true;
	VERIFY(is_value_expression_primary(&operand, '('));
	operand.nested_value_expression = false;
	operand.kind = GQL_SCALAR_LITERAL;
	ref.kind = GQL_EXPR_COMPOUND;
	ref.compound = &operand;
	parser.token = TOKEN_DOUBLE_QUOTED;
	VERIFY(bare_quoted_literal(&ref, &parser));
	VERIFY(!is_value_expression_primary(&operand, '-') && is_value_expression_primary(&operand, TOKEN_NUMBER));

	for (int i = 0; i < 32; i++)
	{
		parser.request_syntax = (i & 1) != 0;
		parser.flags = (i & 2) ? &flags : NULL;
		parser.inside_aggregate = (i & 4) != 0;
		parser.wide_result_arms = (i & 8) != 0;
		parser.exists_depth = (i & 16) ? 1 : 0;
		VERIFY(wide_filter_syntax(&parser) == ((i & 3) != 0));
		VERIFY(wrappers_count_toward_nesting(&parser) == ((i & 3) == 0));
		for (int j = 0; j <= GQL_SCALAR_INLINE_OPERAND; j++)
		{
			GqlScalarContext ctx = (GqlScalarContext) j;
			bool		filter = ctx == GQL_SCALAR_WHERE_OPERAND || ctx == GQL_SCALAR_INLINE_OPERAND;
			bool		projection = ctx == GQL_SCALAR_PROJECTION || ctx == GQL_SCALAR_RETURN;
			bool		terminal = ctx == GQL_SCALAR_RETURN_ORDER;
			bool		input = ctx == GQL_SCALAR_INPUT_ORDER;
			bool		result = projection || input || terminal || ctx == GQL_SCALAR_RESULT;

			VERIFY(scalar_predicate_context(ctx) == filter);
			VERIFY(scalar_projection_context(ctx) == projection);
			VERIFY(scalar_result_context(ctx) == result);
			VERIFY(scalar_result_allows_exists(ctx) == (projection || input));
			VERIFY(terminal_sort_aggregate_syntax(ctx) == terminal);
			for (unsigned bits = 0; bits < 8; bits++)
				VERIFY(gql_keep_sort_binding(ctx, bits & 1, bits & 2, bits & 4) ==
					   (terminal && (bits == 2 || bits == 4 || bits == 6)));
			VERIFY(input_sort_aggregate_syntax(ctx) == input);
			VERIFY(wide_scalar_arm_syntax(&parser, ctx) ==
				   (filter ? (i & 3) != 0 : result && (i & 8) && (ctx != GQL_SCALAR_PROJECTION || (i & 4))));
			VERIFY(exists_scalar_arithmetic_source(&parser, ctx) ==
				   ((i & 1) && (filter || ((i & 24) == 24 && result && !input && ctx != GQL_SCALAR_PROJECTION))));
		}
	}
}

/* §4.3.6. Reconstruct the successive, immutable table descriptors that
 * a fixed pattern chain folds into the final MATCH input of RETURN. */
static void
check_match_boundaries(void)
{
	GqlQuery   *q = working_query("USE bag MATCH (z:N),(b:N) ORDER BY b.k "
								 "OPTIONAL MATCH (b)-[e:E]->(a) MATCH (z) RETURN z,b,e,a");
	GqlWorkingTypes initial = q->sites->match.input;
	GqlWorkingTypes prior = initial;
	GqlWorkingTypes first;
	GqlWorkingTypes extended;
	const GqlValueType *field;
	List	   *fields;
	ListCell   *cell;

	VERIFY(q->nmatch_clauses == 3 && q->match_clauses[0].end == 2);
	VERIFY(!initial.ordered && !initial.has_preference);
	VERIFY(!gql_match_preference(q, &initial, 0));
	fields = gql_match_preference(q, &initial, q->match_clauses[0].end);
	first = gql_working_table(initial.record, fields, true);
	VERIFY(!first.ordered && first.has_preference && list_length(first.preferred) == 2);
	VERIFY(!strcmp(((GqlTypeField *) linitial(first.preferred))->name, "z"));
	VERIFY(!strcmp(((GqlTypeField *) lsecond(first.preferred))->name, "b"));
	VERIFY(gql_has_page(&q->match_clauses[0].page_after));
	check_page_results(&q->match_clauses[0].page_after, 1, 1);
	prior = first;
	prior.ordered = true;
	fields = gql_match_preference(q, &initial, q->match_clauses[1].end);
	extended = gql_working_table(prior.record, fields, true);
	VERIFY(!extended.ordered && extended.has_preference && list_length(extended.preferred) == 4);
	foreach(cell, prior.table->element->fields)
	{
		const GqlTypeField *old = lfirst(cell);

		field = gql_closed_field_type(extended.table->element, old->name);
		VERIFY(field && field->family == GQL_TYPED_NODE && !field->nullable);
		VERIFY(!gql_type_precedence(field, old->type));
	}
	field = gql_closed_field_type(extended.table->element, "a");
	VERIFY(field && field->family == GQL_TYPED_NODE && field->nullable);
	field = gql_closed_field_type(extended.table->element, "e");
	VERIFY(field && field->family == GQL_TYPED_EDGE && field->nullable);
	VERIFY(!gql_closed_field_type(prior.table->element, "a") && !gql_closed_field_type(prior.table->element, "e"));
	VERIFY(first.table == prior.table && !first.ordered && prior.ordered);
	VERIFY(!q->sites->match.output.ordered && !q->sites->projection.input.ordered);
	VERIFY(!gql_type_precedence(extended.table, q->sites->match.output.table));
	VERIFY(!gql_type_precedence(extended.table, q->sites->composite.result));

	q = working_query("USE bag MATCH () MATCH () RETURN TRUE AS ok");
	VERIFY(q->sites->match.output.has_preference && !q->sites->match.output.preferred);
	VERIFY(!q->sites->match.output.ordered && !q->sites->match.output.table->element->fields);
	/* §20.9 SR 8 c). The unit extrema preserve these required node
	 * and edge types even if MATCH itself produces zero rows. */
	q = working_query("USE bag MATCH (n:N)-[e:E]->() RETURN MIN(n) AS x, MAX(e) AS y");
	field = gql_closed_field_type(q->sites->composite.result->element, "x");
	VERIFY(field && field->family == GQL_TYPED_NODE && !field->nullable);
	field = gql_closed_field_type(q->sites->composite.result->element, "y");
	VERIFY(field && field->family == GQL_TYPED_EDGE && !field->nullable);
	q = working_query("USE bag MATCH (n:N) RETURN n AS a NEXT RETURN MIN(a) AS x");
	field = gql_closed_field_type(q->sites->composite.result->element, "x");
	VERIFY(field && field->family == GQL_TYPED_NODE && !field->nullable);
	q = working_query("RETURN TABLE { RETURN 1 AS a } AS t");
	field = gql_closed_field_type(q->sites->composite.result->element, "t");
	VERIFY(field && field->family == GQL_TYPED_TABLE && !field->open && !field->nullable);
	VERIFY(field->element && field->element->family == GQL_TYPED_RECORD);
	VERIFY(!field->element->open && !field->element->nullable && list_length(field->element->fields) == 1);
	VERIFY(gql_closed_field_type(field->element, "a"));
}

static void
check_table_ordering(void)
{
	GqlQuery   *q = working_query("USE bag MATCH (n:N) RETURN TRUE AS z,FALSE AS a ORDER BY n.k DESC,n.k");
	const GqlWorkingTypes *projected = &q->sites->projection.output;
	const GqlWorkingTypes *result = &q->sites->composite.output;

	VERIFY(!q->sites->match.input.ordered && !q->sites->match.input.has_preference);
	VERIFY(!projected->ordered && projected->has_preference);
	VERIFY(list_length(projected->preferred) == 3);
	VERIFY(list_length(q->sites->terminal.output.table->element->fields) == 3);
	VERIFY(q->sites->terminal.output.table != result->table);
	VERIFY(result->ordered && result->has_preference && list_length(result->preferred) == 2);
	VERIFY(!strcmp(((GqlTypeField *) linitial(result->preferred))->name, "z"));
	VERIFY(!strcmp(((GqlTypeField *) lsecond(result->preferred))->name, "a"));
	VERIFY(!strcmp(((GqlTypeField *) linitial(result->table->element->fields))->name, "a"));
	VERIFY(((GqlTypeField *) lthird(projected->preferred))->type->family == GQL_TYPED_NODE);
	q = working_query("USE bag MATCH (z:N),(a:N) RETURN TRUE AS hit ORDER BY hit");
	VERIFY(q->sites->match.output.has_preference && !q->sites->match.output.ordered);
	VERIFY(!strcmp(((GqlTypeField *) linitial(q->sites->match.output.preferred))->name, "z"));
	VERIFY(list_length(q->sites->projection.output.preferred) == 3);
	VERIFY(list_length(q->sites->composite.output.preferred) == 1);
	q = working_query("USE bag MATCH (n:N),(m:N) RETURN TRUE AS z,FALSE AS a ORDER BY n.k DESC,m.k");
	projected = &q->sites->projection.output;
	result = &q->sites->composite.output;
	VERIFY(list_length(projected->preferred) == 4 && list_length(result->preferred) == 2);
	VERIFY(gql_closed_field_type(projected->table->element, "n") == gql_closed_field_type(q->sites->match.output.table->element, "n"));
	VERIFY(gql_closed_field_type(projected->table->element, "m") == gql_closed_field_type(q->sites->match.output.table->element, "m"));
	VERIFY(!gql_closed_field_type(result->table->element, "n") && !gql_closed_field_type(result->table->element, "m"));
	q = working_query("USE bag MATCH (z:N) OPTIONAL MATCH (a:Absent) ORDER BY z.k RETURN DISTINCT *");
	VERIFY(q->sites->projection.input.ordered);
	VERIFY(q->sites->projection.input.table == q->sites->return_table.table);
	VERIFY(!q->sites->projection.output.ordered);
	VERIFY(gql_closed_field_type(q->sites->return_table.table->element, "a")->nullable);
	VERIFY(!strcmp(((GqlTypeField *) linitial(q->sites->projection.input.preferred))->name, "z"));
	VERIFY(!strcmp(((GqlTypeField *) linitial(q->sites->projection.output.preferred))->name, "a"));
	q = working_query("USE bag MATCH (z:N),(:N) RETURN DISTINCT * ORDER BY z.k");
	VERIFY(q->sites->terminal.output.ordered && !q->sites->terminal.input.ordered);
	VERIFY(q->sites->projection.input.table == q->sites->terminal.input.table);
	VERIFY(q->sites->terminal.output.table == q->sites->composite.result);
	VERIFY(list_length(q->sites->terminal.output.preferred) == 1);
	q = working_query("USE bag MATCH (a:N),(z:N) YIELD z,a RETURN *");
	VERIFY(q->sites->return_table.table == q->sites->projection.input.table);
	VERIFY(list_length(q->sites->match.output.preferred) == 2);
	VERIFY(!strcmp(((GqlTypeField *) linitial(q->sites->match.output.preferred))->name, "z"));
	VERIFY(!strcmp(((GqlTypeField *) linitial(q->sites->composite.output.preferred))->name, "a"));
	q = working_query("USE bag MATCH (a:N),(z:N) YIELD z,a MATCH (z:N),(t:N) YIELD t,z RETURN TRUE AS hit");
	VERIFY(list_length(q->sites->match.output.preferred) == 3);
	VERIFY(!strcmp(((GqlTypeField *) linitial(q->sites->match.output.preferred))->name, "a"));
	VERIFY(!strcmp(((GqlTypeField *) lsecond(q->sites->match.output.preferred))->name, "t"));
	VERIFY(!strcmp(((GqlTypeField *) lthird(q->sites->match.output.preferred))->name, "z"));
	q = working_query("USE bag MATCH (a:N),(z:N) YIELD a RETURN DISTINCT TRUE AS hit ORDER BY hit");
	VERIFY(list_length(q->sites->match.output.preferred) == 1);
	VERIFY(list_length(q->sites->projection.output.preferred) == 1);
	q = working_query("USE bag MATCH (n:N) RETURN COUNT(*) AS c GROUP BY n ORDER BY n.k");
	VERIFY(list_length(q->sites->projection.output.preferred) == 2);
	VERIFY(gql_closed_field_type(q->sites->projection.output.table->element, "n") ==
		   gql_closed_field_type(q->sites->match.output.table->element, "n"));
	q = working_query("USE bag MATCH (n:N) RETURN DISTINCT COUNT(*) AS c ORDER BY COUNT(n)+c");
	VERIFY(list_length(q->sites->projection.output.preferred) == 2);
	VERIFY(q->sites->terminal.input.table == q->sites->projection.output.table);
	VERIFY(list_length(q->sites->terminal.output.preferred) == 2);
	VERIFY(list_length(q->sites->composite.output.preferred) == 1);
	q = working_query("USE bag MATCH (n:N) RETURN DISTINCT COUNT(*) AS c GROUP BY n "
					  "ORDER BY COUNT(n)+c, COUNT(n)>c");
	VERIFY(list_length(q->sites->terminal.input.preferred) == 4);
	VERIFY(list_length(q->sites->composite.output.preferred) == 1);
	q = working_query("USE bag MATCH (n:N) RETURN COUNT(*) AS c ORDER BY COUNT(*)");
	VERIFY(list_length(q->sites->projection.output.preferred) == 2);
	VERIFY(list_length(q->sites->composite.output.preferred) == 1);
	q = working_query("RETURN TRUE AS z LIMIT 0");
	VERIFY(q->sites->composite.output.ordered && !q->sites->projection.output.ordered);
	q = working_query("RETURN TRUE AS z OFFSET 0");
	VERIFY(q->sites->composite.output.ordered);
	q = working_query("USE bag MATCH (n:N) ORDER BY n.k RETURN TRUE AS z");
	VERIFY(q->sites->projection.input.ordered && !q->sites->composite.output.ordered);
	q = working_query("RETURN TRUE AS z,FALSE AS a ORDER BY a NEXT YIELD z,a RETURN *");
	VERIFY(q->select_input && q->select_input->yield_projection);
	VERIFY(q->select_input->sites->composite.input.ordered);
	VERIFY(!q->sites->composite.input.has_preference && !q->sites->composite.input.ordered);
	VERIFY(!strcmp(((GqlTypeField *) linitial(gql_effective_columns(&q->sites->composite.input)))->name, "a"));
	VERIFY(q->sites->composite.output.has_preference && !q->sites->composite.output.ordered);
}

PG_FUNCTION_INFO_V1(pg_gql_test_disjoint_sites);

Datum
pg_gql_test_disjoint_sites(PG_FUNCTION_ARGS)
{
	char	   *name = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *column = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlValueType *field = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *record = gql_record_type(list_make1(gql_type_field(name, field)), false);
	List	   *fields = list_make1(gql_type_field(column, gql_value_type(GQL_TYPED_STRING, true)));
	GqlWorkingTypes sites = gql_working_table(record, fields, PG_GETARG_BOOL(2));

	PG_RETURN_BOOL(sites.record == record && gql_closed_field_type(sites.table->element, column));
}

PG_FUNCTION_INFO_V1(pg_gql_test_record_width);

Datum
pg_gql_test_record_width(PG_FUNCTION_ARGS)
{
	int			mode = PG_GETARG_INT32(0);
	GqlValueType *base = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *other = gql_value_type(GQL_TYPED_NODE, true);
	GqlTypeField *storage = palloc_array(GqlTypeField, GQL_MAX_RECORD_FIELDS);
	char	   *names = palloc_array(char, GQL_MAX_RECORD_FIELDS * 8);
	List	   *fields = NIL;
	GqlValueType *row;
	GqlValueType *amended;
	GqlValueType *incoming;

	VERIFY(gql_record_fields_fit(0, 0) && gql_record_fields_fit(0, 524288));
	VERIFY(gql_record_fields_fit(524288, 0) && gql_record_fields_fit(524287, 1));
	VERIFY(!gql_record_fields_fit(524288, 1) && !gql_record_fields_fit(524289, 0));
	VERIFY(!gql_record_fields_fit(0, -1) && !gql_record_fields_fit(-1, 0));
	VERIFY(!gql_record_fields_fit(PG_INT32_MAX, PG_INT32_MAX));
	for (int i = 0; i < GQL_MAX_RECORD_FIELDS; i++)
	{
		char	   *name = names + i * 8;

		snprintf(name, 8, "f%06d", i);
		storage[i].name = name;
		storage[i].type = base;
		fields = lappend(fields, &storage[i]);
	}
	if (mode == 1)
		fields = lappend(fields, gql_type_field("additional", base));
	row = gql_record_type(fields, false);
	VERIFY(list_length(row->fields) == GQL_MAX_RECORD_FIELDS);
	incoming = gql_record_type(list_make1(gql_type_field(mode == 2 ? "additional" : "f524287", other)), false);
	amended = gql_amend_record_type(row, incoming);
	VERIFY(list_length(amended->fields) == GQL_MAX_RECORD_FIELDS);
	VERIFY(gql_closed_field_type(amended, "f524287") == other);
	VERIFY(gql_closed_field_type(row, "f524287") == base);
	VERIFY(gql_closed_field_type(amended, "f000000") == base);
	PG_RETURN_BOOL(true);
}

/* §4.13.3. Inspect both sides of NEXT before producing any rows. */
static void
check_empty_headings(void)
{
	static const char *const sources[] = {
		"RETURN {a:1e0} AS r LIMIT 0",
		"USE bag MATCH (n:Absent) WHERE FALSE RETURN {a:1e0} AS r",
		"SELECT {a:1e0} AS r FROM bag MATCH (n:Absent)",
		"USE bag MATCH (n)-[e]->{1,2}(m) RETURN {a:1e0} AS r LIMIT 0",
		"SELECT {a:1e0} AS r FROM bag MATCH (n)-[e]->{1,2}(m) LIMIT 0",
		"USE bag MATCH (n) ((x)-[e]->(y)){1,2}(m) RETURN {a:1e0} AS r LIMIT 0"
	};
	GqlQuery   *q;
	const GqlValueType *row;
	const GqlValueType *field;

	for (int i = 0; i < lengthof(sources); i++)
	{
		q = working_query(psprintf("%s NEXT RETURN r AS s", sources[i]));
		VERIFY(q->select_input && q->select_input->sites);
		check_linear_sites(q->select_input);
		VERIFY(q->select_input->sites->composite.result == q->sites->linear.input.table);
		row = q->sites->linear.input.table->element;
		VERIFY(gql_material_row(row) && list_length(row->fields) == 1);
		field = gql_closed_field_type(row, "r");
		VERIFY(gql_material_row(field));
		VERIFY(field == gql_closed_field_type(q->sites->linear.result->element, "s"));
		field = gql_closed_field_type(field, "a");
		VERIFY(field && field->family == GQL_TYPED_FLOAT);
		if (q->select_input->quantified)
		{
			row = q->select_input->sites->match.output.table->element;
			field = gql_closed_field_type(row, "e");
			VERIFY(field && field->family == GQL_TYPED_LIST && field->group && !field->nullable);
			VERIFY(field->element && field->element->family == GQL_TYPED_EDGE && !field->element->nullable);
			field = gql_closed_field_type(row, "n");
			VERIFY(field && field->family == GQL_TYPED_NODE && !field->nullable);
			if (q->select_input->patterns[0].repeats[0])
			{
				field = gql_closed_field_type(row, "x");
				VERIFY(field && field->family == GQL_TYPED_LIST && field->group);
				VERIFY(field->element && field->element->family == GQL_TYPED_NODE);
			}
		}
	}
	q = working_query("USE bag OPTIONAL MATCH (n)-[e]->{1,2}(m) RETURN n AS v");
	field = gql_closed_field_type(q->sites->match.output.table->element, "e");
	VERIFY(field && field->group && field->nullable && !field->element->nullable);
	q = working_query("USE bag MATCH (:Absent) RETURN COUNT(*) AS v GROUP BY ()");
	row = q->sites->match.output.table->element;
	VERIFY(gql_material_row(row) && !row->fields);
	field = gql_closed_field_type(q->sites->linear.result->element, "v");
	VERIFY(field && !field->nullable);
	q = working_query("RETURN 1 AS v LIMIT 0 NEXT YIELD v AS z RETURN z");
	row = q->sites->linear.input.table->element;
	VERIFY(gql_material_row(row) && !gql_closed_field_type(row, "v") && gql_closed_field_type(row, "z"));
}

PG_FUNCTION_INFO_V1(pg_gql_test_working_types);

Datum
pg_gql_test_working_types(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlWorkingTypes unit = gql_unit_working_types();
	GqlStatementTypes parent = {.input = unit};
	GqlValueType *empty = gql_value_type(GQL_TYPED_NULL, false);
	GqlQuery   *query;
	GqlQuerySites *sites;
	const GqlValueType *table;
	GqlTypeField *edge;
	GqlTypeField *node;

	/* §5.3.4. Vary the full input set and combination mode independently.
	 * The result must reflect the middle type, not just the endpoints. */
	{
		GqlValueType *n = gql_value_type(GQL_TYPED_BOOL, false);
		GqlValueType *t = gql_value_type(GQL_TYPED_STRING, false);
		List	   *types = list_make3(n, t, n);
		GqlValueType *closed = gql_combine_types(types, GQL_COMBINE_CLOSED);
		GqlValueType *dynamic = gql_combine_types(types, GQL_COMBINE_OPEN);
		List	   *order = gql_order_types(types);

		VERIFY(!gql_combine_types(types, GQL_COMBINE_STATIC));
		VERIFY(closed && !closed->open && list_length(closed->members) == 2);
		VERIFY(dynamic && dynamic->open && dynamic->family == GQL_TYPED_ANY);
		VERIFY(list_length(order) == 2 && linitial(order) == n && lsecond(order) == t);
		VERIFY(list_length(types) == 3 && lsecond(types) == t);
		VERIFY(!gql_type_precedence(n, gql_combine_types(list_make1(n), GQL_COMBINE_STATIC)));
	}
	check_combined_fields();
	check_element_field_pairs();
	check_record_amendment();
	check_table_columns();
	/* §4.8.1. A real table needs a closed non-nullable row.
	 * A null field value does not make the whole row nullable. */
	{
		GqlWorkingTypes populated = gql_working_table(unit.record,
			list_make1(gql_type_field("x", gql_value_type(GQL_TYPED_NULL, true))), true);
		GqlStatementTypes concrete = {.input = unit, .output = populated, .result = populated.table};
		GqlStatementTypes catalog = {.input = populated};
		GqlValueType table_copy = *populated.table;
		GqlValueType row_copy = *table_copy.element;

		VERIFY(gql_returns_working_table(&concrete));
		concrete.result = unit.table;
		VERIFY(!gql_returns_working_table(&concrete));
		concrete.result = concrete.output.table = NULL;
		VERIFY(!gql_returns_working_table(&concrete));
		concrete.result = concrete.output.table = empty;
		VERIFY(!gql_returns_working_table(&concrete));
		concrete.result = concrete.output.table = &table_copy;
		table_copy.element = NULL;
		VERIFY(!gql_returns_working_table(&concrete));
		table_copy.element = &row_copy;
		for (int mask = 0; mask < 16; mask++)
		{
			table_copy.nullable = (mask & 1) != 0;
			table_copy.open = (mask & 2) != 0;
			row_copy.nullable = (mask & 4) != 0;
			row_copy.open = (mask & 8) != 0;
			VERIFY(gql_returns_working_table(&concrete) == (mask == 0));
		}
		catalog.input.ordered = true;
		gql_catalog_statement(&catalog, empty);
		VERIFY(gql_omitted_type(catalog.result) && !gql_returns_working_table(&catalog));
		VERIFY(catalog.output.record == populated.record && catalog.output.table == populated.table);
		VERIFY(catalog.output.ordered && catalog.output.has_preference &&
			   catalog.output.preferred == populated.preferred);
	}
	VERIFY(gql_omitted_type(empty) && !gql_omitted_type(NULL));
	VERIFY(!gql_omitted_type(gql_type_variant(empty, true)) && !gql_omitted_type(unit.table));
	VERIFY(unit.table->element == unit.record && !unit.record->open && !unit.record->fields);
	VERIFY(!strcmp(gql_type_base(unit.table->family)->object_base, "BINDING TABLE DATA"));
	VERIFY(!strcmp(gql_type_base(unit.record->family)->name, "RECORD DATA"));
	for (int mask = 0; mask < 4; mask++)
	{
		GqlStatementTypes child = {0};

		child.input.record = (mask & 1) ? unit.record : NULL;
		child.input.table = (mask & 2) ? unit.table : NULL;
		gql_default_input(&parent, &child);
		VERIFY((child.input.record != NULL) == (mask != 2));
		VERIFY((child.input.table != NULL) == (mask != 1));
	}
	for (int mask = 0; mask < 8; mask++)
	{
		GqlStatementTypes child = {0};
		GqlStatementTypes outer = {0};
		GqlStatementTypes explicit = {.output = unit, .result = unit.table};

		child.output.record = (mask & 1) ? unit.record : NULL;
		child.output.table = (mask & 2) ? unit.table : NULL;
		child.result = (mask & 4) ? empty : NULL;
		gql_default_output(&outer, &child, false);
		VERIFY(!outer.output.record && !outer.output.table && !outer.result);
		gql_default_output(&outer, &child, true);
		VERIFY(outer.output.record == child.output.record && outer.output.table == child.output.table);
		VERIFY(outer.result == child.result);
		gql_default_output(&outer, &explicit, true);
		VERIFY(outer.output.record == (mask ? child.output.record : unit.record));
		VERIFY(outer.output.table == (mask ? child.output.table : unit.table));
		VERIFY(outer.result == (mask ? child.result : unit.table));
	}

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	{
		StringInfoData sql;
		GqlQuery   *paged;

		initStringInfo(&sql);
		for (int i = 0; i < 129; i++)
			appendStringInfo(&sql, "ORDER BY %d ", i);
		appendStringInfoString(&sql, "MATCH (n:N) ");
		for (int i = 0; i < 129; i++)
			appendStringInfoString(&sql, "ORDER BY n.k ");
		appendStringInfoString(&sql, "RETURN TRUE AS v ORDER BY v");
		paged = parse_test_request(sql.data);
		check_page_results(&paged->initial_page, 2, 129);
		check_page_results(&paged->input_page, 2, 129);
		check_page_results(&paged->result_page, 1, 1);
		paged = parse_test_request("RETURN TRUE AS v ORDER BY v OFFSET 1 LIMIT 2");
		check_page_results(&paged->result_page, 1, 1);
		paged = parse_test_request("RETURN TRUE AS v OFFSET 1 LIMIT 2");
		check_page_results(&paged->result_page, 1, 1);
		paged = parse_test_request("RETURN TRUE AS v LIMIT 0");
		check_page_results(&paged->result_page, 1, 1);
		paged = parse_test_request("SELECT TRUE AS v FROM bag MATCH (n) ORDER BY v");
		VERIFY(gql_has_page(&paged->result_page));
		check_page_results(&paged->result_page, 1, 0);
	}
	check_identifier_limits();
	check_identifier_positions();
	check_binding_domain();
	check_plan_inputs();
	check_empty_headings();
	check_plan_sources();
	check_clause_lookup();
	check_plan_domains();
	check_utf8_boundaries();
	check_truth_tables();
	check_boolean_program_shapes();
	check_assignment_domains();
	check_parse_domains();
	check_match_boundaries();
	check_table_ordering();
	/* §§6, 9.2 and 12.1. Test a catalog body through the request
	 * parser without executing it. Both the singleton and a sequence
	 * must retain the initial unit table despite the omitted result. */
	check_catalog_input("CREATE GRAPH probe ANY");
	check_catalog_input("DROP GRAPH probe");
	check_catalog_input("CREATE GRAPH probe ANY DROP GRAPH probe");
	check_catalog_input("DROP GRAPH probe CREATE GRAPH probe ANY");
	/* §§6 and 9. Inspect the actual query descriptors independently of
	 * SQL column aliases or the number of rows returned by the plan. */
	{
		static const char *const forms[] = {
			"RETURN TRUE AS flag",
			"{ RETURN TRUE AS flag }",
			"{ { RETURN TRUE AS flag } }",
			"{ FILTER FALSE RETURN TRUE AS flag }"
		};
		const GqlValueType *expected = NULL;

		for (int i = 0; i < lengthof(forms); i++)
		{
			GqlQuery   *q = working_query(forms[i]);
			const GqlStatementTypes *statement = &q->sites->composite;
			const GqlWorkingTypes *input = &q->program_input;
			const GqlValueType *result = statement->result;

			VERIFY(input->record && input->table && input->table->element == input->record);
			VERIFY(!gql_type_precedence(unit.record, input->record));
			VERIFY(!gql_type_precedence(unit.table, input->table));
			VERIFY(input->record == statement->input.record && input->table == statement->input.table);
			VERIFY(statement->output.record == input->record && result == statement->output.table);
			VERIFY(result == q->sites->projection.output.table && !gql_omitted_type(result));
			VERIFY(list_length(result->element->fields) == 1);
			VERIFY(!strcmp(((GqlTypeField *) linitial(result->element->fields))->name, "flag"));
			if (expected)
				VERIFY(!gql_type_precedence(expected, result));
			else
				expected = result;
		}
	}
	/* ID085 applies at the logical output boundary, even if a legacy
	 * SQL client requests a JSONB column for this null result. */
	{
		static const char *const forms[] = {
			"RETURN NULL AS v",
			"RETURN UNKNOWN AS v",
			"RETURN COALESCE(NULL,NULL) AS v",
			"RETURN NULLIF(NULL,1) AS v",
			"RETURN CASE WHEN TRUE THEN (NULL) ELSE NULL END AS v",
			"RETURN MIN(NULL) AS v",
			"RETURN MAX(NULL) AS v",
			"LET v=NULL RETURN v",
			"LET v=NULL RETURN *",
			"RETURN NULL AS v NEXT RETURN v",
			"RETURN NULL AS v NEXT RETURN *",
			"FILTER FALSE RETURN NULL AS v"
		};

		GqlValueType *fallback = gql_null_static_type();

		/* Exercise the descriptor constructors with the server's real
		 * storage and OIDs. Distinct calls must not overwrite prior types. */
		for (int n = 0; n <= 1; n++)
		{
			GqlValueType *i = gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, -1, n);
			GqlValueType *l = gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, -1, n);
			GqlValueType *r = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 0}, -1, n);
			GqlValueType *f = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {0}, -1, n);
			GqlValueType *x = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, 6, n);
			GqlValueType *y = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_DECIMAL, 3, 8}, 6, n);
			GqlValueType *types[] = {i, l, r, f, x, y};

			for (int a = 0; a < lengthof(types); a++)
			{
				GqlValueType *t = types[a];
				GqlTypeField *field = gql_type_field("v", t);

				VERIFY(t->family == ((a == 2 || a == 3) ? GQL_TYPED_FLOAT : GQL_TYPED_DEC));
				VERIFY(t->nullable == n && !t->open && t->max_items == -1);
				VERIFY(!t->element && !t->fields && !t->members && !t->labels);
				VERIFY(field->type == t && !strcmp(field->name, "v"));
				for (int b = 0; b < a; b++)
					VERIFY(types[b] != t);
			}
			VERIFY(i->scale == 0 && i->bounds.kind == GQL_BOUND_SIGNED && i->bounds.upper == 32);
			VERIFY(l->scale == 0 && l->bounds.kind == GQL_BOUND_SIGNED && l->bounds.upper == 64);
			VERIFY(r->scale == 7 && r->bounds.kind == GQL_BOUND_FLOAT32 && r->bounds.upper == 32);
			VERIFY(f->scale == 10 && f->bounds.kind == GQL_BOUND_NONE);
			VERIFY(x->scale == 6 && y->scale == 3 && y->bounds.upper == 8);
		}
		VERIFY(fallback->nullable && !fallback->open && fallback->family == GQL_TYPED_BOOL);
		VERIFY(!strcmp(gql_type_base(fallback->family)->name, "BOOLEAN DATA"));
		for (int i = 0; i < lengthof(forms); i++)
		{
			GqlQuery   *q = working_query(forms[i]);
			GqlValueType *row = q->sites->composite.result->element;
			GqlValueType *field = gql_closed_field_type(row, "v");

			VERIFY(field && field->family == GQL_TYPED_BOOL && field->nullable && !field->open);
			VERIFY(gql_types_compatible(field, fallback));
		}
		query = working_query("RETURN CASE WHEN TRUE THEN NULL ELSE 'x' END AS s,"
							  " CASE WHEN FALSE THEN 1 END AS n,"
							  " COALESCE(NULL,1e0) AS f, CASE 1 WHEN 1 THEN (NULL) END AS b");
		table = query->sites->composite.result;
		VERIFY(gql_closed_field_type(table->element, "s")->family == GQL_TYPED_STRING);
		VERIFY(gql_closed_field_type(table->element, "s")->nullable);
		VERIFY(gql_closed_field_type(table->element, "n")->family == GQL_TYPED_DEC);
		VERIFY(gql_closed_field_type(table->element, "n")->nullable);
		VERIFY(gql_closed_field_type(table->element, "f")->family == GQL_TYPED_FLOAT);
		VERIFY(gql_closed_field_type(table->element, "f")->nullable);
		VERIFY(gql_closed_field_type(table->element, "b")->family == GQL_TYPED_BOOL);
		VERIFY(gql_closed_field_type(table->element, "b")->nullable);
		query = working_query("RETURN FALSE AS v, CAST(NULL AS STRING) AS s");
		table = query->sites->composite.result;
		VERIFY(!gql_closed_field_type(table->element, "v")->nullable);
		VERIFY(gql_closed_field_type(table->element, "s")->family == GQL_TYPED_STRING);
		VERIFY(gql_closed_field_type(table->element, "s")->nullable);
	}
	/* §20.9 SR 6–8. Inspect sites even though the aggregate operands
	 * travel as JSONB in the input table. A null group can still retain
	 * a known declared scale and precision at the projection. */
	query = working_query("RETURN 1.200 AS a NEXT RETURN COUNT(*) AS n, SUM(a) AS s, "
						  "AVG(a) AS m, MIN(a) AS lo, MAX(a) AS hi");
	table = query->sites->composite.result;
	VERIFY(gql_closed_field_type(table->element, "n")->scale == 0);
	VERIFY(!gql_closed_field_type(table->element, "n")->nullable);
	VERIFY(gql_closed_field_type(table->element, "s")->scale == 3);
	VERIFY(gql_closed_field_type(table->element, "m")->scale == 22);
	VERIFY(gql_closed_field_type(table->element, "lo")->scale == 3);
	VERIFY(gql_closed_field_type(table->element, "hi")->scale == 3);
	query = working_query("RETURN 1e0 AS a NEXT RETURN SUM(a) AS s, AVG(a) AS m");
	table = query->sites->composite.result;
	VERIFY(gql_closed_field_type(table->element, "s")->family == GQL_TYPED_FLOAT);
	VERIFY(gql_closed_field_type(table->element, "m")->family == GQL_TYPED_FLOAT);
	query = working_query("RETURN CAST(NULL AS DECIMAL(6,3)) AS a NEXT RETURN MAX(a) AS v");
	table = query->sites->composite.result;
	VERIFY(gql_closed_field_type(table->element, "v")->bounds.kind == GQL_BOUND_DECIMAL);
	VERIFY(gql_closed_field_type(table->element, "v")->bounds.upper == 6);
	VERIFY(gql_closed_field_type(table->element, "v")->scale == 3);
	/* A sign and an extremum preserve the declared primary, while an
	 * addition with an exact number combines the two numeric types. */
	query = working_query("RETURN CAST(0.1 AS FLOAT32) AS a NEXT RETURN -a AS v");
	table = query->sites->composite.result;
	VERIFY(gql_closed_field_type(table->element, "v")->family == GQL_TYPED_FLOAT);
	VERIFY(gql_closed_field_type(table->element, "v")->bounds.kind == GQL_BOUND_FLOAT32);
	VERIFY(gql_closed_field_type(table->element, "v")->scale == 7);
	query = working_query("RETURN CAST(NULL AS FLOAT32) AS a NEXT RETURN -MIN(a) AS v");
	table = query->sites->composite.result;
	VERIFY(gql_closed_field_type(table->element, "v")->bounds.kind == GQL_BOUND_FLOAT32);
	VERIFY(gql_closed_field_type(table->element, "v")->nullable);
	query = working_query("RETURN CAST(0.1 AS FLOAT32) AS a NEXT RETURN a AS b NEXT RETURN +MAX(b) AS v");
	table = query->sites->composite.result;
	VERIFY(gql_closed_field_type(table->element, "v")->bounds.kind == GQL_BOUND_FLOAT32);
	query = working_query("RETURN CAST(0.1 AS FLOAT32) AS a NEXT RETURN -a+0 AS v");
	table = query->sites->composite.result;
	VERIFY(gql_closed_field_type(table->element, "v")->family == GQL_TYPED_FLOAT);
	VERIFY(gql_closed_field_type(table->element, "v")->bounds.kind == GQL_BOUND_NONE);
	VERIFY(gql_closed_field_type(table->element, "v")->scale == 10);
	query = working_query("USE bag MATCH (n:N)-[e]->() RETURN MIN(n) AS lo,MAX(e) AS hi GROUP BY ()");
	table = query->sites->composite.result;
	VERIFY(gql_closed_field_type(table->element, "lo")->family == GQL_TYPED_NODE);
	VERIFY(gql_closed_field_type(table->element, "lo")->nullable);
	VERIFY(gql_closed_field_type(table->element, "hi")->family == GQL_TYPED_EDGE);
	VERIFY(gql_closed_field_type(table->element, "hi")->nullable);
	/* §4.15.4. Combine matching fields independently in the composite.
	 * The original projection and the RHS retain their original types. */
	query = working_query("RETURN 1 AS z, FALSE AS a UNION ALL "
						  "RETURN CAST(NULL AS BOOL) AS a, 2e0 AS z");
	sites = query->sites;
	table = sites->composite.result;
	VERIFY(table == sites->composite.output.table && table != sites->projection.output.table);
	VERIFY(gql_closed_field_type(table->element, "z")->family == GQL_TYPED_FLOAT);
	VERIFY(!gql_closed_field_type(table->element, "z")->nullable);
	VERIFY(gql_closed_field_type(table->element, "a")->family == GQL_TYPED_BOOL);
	VERIFY(gql_closed_field_type(table->element, "a")->nullable);
	VERIFY(!gql_closed_field_type(sites->projection.output.table->element, "a")->nullable);
	VERIFY(gql_closed_field_type(sites->projection.output.table->element, "z")->family == GQL_TYPED_DEC);
	VERIFY(!strcmp(((GqlTypeField *) linitial(gql_effective_columns(&sites->composite.output)))->name, "z"));
	/* The planner may pack very wide inputs or collapse adjacent nodes.
	 * Neither optimization can discard the logical columns at NEXT. */
	{
		StringInfoData source;
		const GqlValueType *row;
		const GqlValueType *field;
		List	   *columns;

		query = working_query("USE bag MATCH (z:N)((a))((z)) RETURN a,z");
		columns = gql_effective_columns(&query->sites->match.output);
		VERIFY(list_length(columns) == 2);
		VERIFY(!strcmp(((GqlTypeField *) linitial(columns))->name, "z"));
		VERIFY(!strcmp(((GqlTypeField *) lsecond(columns))->name, "a"));
		row = query->sites->composite.result->element;
		field = gql_closed_field_type(row, "a");
		VERIFY(field && field->family == GQL_TYPED_NODE && !field->nullable);
		initStringInfo(&source);
		appendStringInfoString(&source, "USE bag MATCH (z:N)");
		for (int i = 0; i < GQL_FIXED_PACKED_WIDTH_THRESHOLD; i++)
			appendStringInfo(&source, ",(n%d:N)", i);
		appendStringInfoString(&source, ",(n0) RETURN 1.20 AS a NEXT RETURN AVG(a) AS m");
		query = working_query(source.data);
		VERIFY(query->select_input && query->select_input->batched_fixed_match);
		check_linear_sites(query->select_input);
		VERIFY(query->select_input->sites->match_count == 1);
		VERIFY(query->select_input->sites);
		columns = gql_effective_columns(&query->select_input->sites->match.output);
		VERIFY(list_length(columns) == GQL_FIXED_PACKED_WIDTH_THRESHOLD + 1);
		VERIFY(!strcmp(((GqlTypeField *) linitial(columns))->name, "z"));
		VERIFY(!strcmp(((GqlTypeField *) lsecond(columns))->name, "n0"));
		VERIFY(query->sites->composite.input.table == query->select_input->sites->composite.result);
		field = gql_closed_field_type(query->sites->composite.result->element, "m");
		VERIFY(field && field->scale == 21);
		resetStringInfo(&source);
		appendStringInfoString(&source, "USE bag MATCH (n:N)");
		for (int i = 0; i < GQL_FIXED_PACKED_WIDTH_THRESHOLD; i++)
			appendStringInfoString(&source, " MATCH (n)");
		appendStringInfoString(&source, " RETURN n");
		query = working_query(source.data);
		VERIFY(query->nmatch_clauses == 2);
		VERIFY(query->sites->match_count == GQL_FIXED_PACKED_WIDTH_THRESHOLD + 1);
	}
	/* Path and explicitly yielded subpath sites share a family. The
	 * implicit list never publishes local slices. */
	{
		const GqlValueType *row;
		const GqlValueType *field;
		List	   *columns;

		query = working_query("USE bag MATCH p = (part = (n:N)) RETURN p AS v");
		row = query->sites->match.output.table->element;
		field = gql_closed_field_type(row, "p");
		VERIFY(field && field->family == GQL_TYPED_PATH && !field->nullable);
		VERIFY(!gql_closed_field_type(row, "part"));
		VERIFY(gql_closed_field_type(query->sites->composite.result->element, "v") == field);
		query = working_query("USE bag MATCH p = (part = (n:N)) YIELD part,n,p RETURN *");
		columns = gql_effective_columns(&query->sites->match.output);
		VERIFY(list_length(columns) == 3);
		VERIFY(!strcmp(((GqlTypeField *) linitial(columns))->name, "part"));
		VERIFY(!strcmp(((GqlTypeField *) lsecond(columns))->name, "n"));
		VERIFY(!strcmp(((GqlTypeField *) lthird(columns))->name, "p"));
		row = query->sites->composite.result->element;
		field = gql_closed_field_type(row, "part");
		VERIFY(field && field->family == GQL_TYPED_PATH && !field->nullable);
		query = working_query("USE bag MATCH p = (n:N) OPTIONAL MATCH q = (n)-[e]->() RETURN p,q");
		row = query->sites->composite.result->element;
		field = gql_closed_field_type(row, "p");
		VERIFY(field && field->family == GQL_TYPED_PATH && !field->nullable);
		field = gql_closed_field_type(row, "q");
		VERIFY(field && field->family == GQL_TYPED_PATH && field->nullable);
	}
	query = working_query("USE bag MATCH (n:N) OPTIONAL MATCH (n)-[e]->() RETURN n,e");
	VERIFY(query->sites->match_count == 2);
	sites = query->sites;
	VERIFY(sites->match.input.record == sites->composite.input.record);
	VERIFY(sites->match.input.table == sites->composite.input.table);
	VERIFY(sites->projection.input.table == sites->match.output.table);
	VERIFY(sites->match.output.record == sites->match.input.record);
	VERIFY(sites->projection.output.record == sites->composite.input.record);
	VERIFY(gql_omitted_type(sites->match.result) && gql_omitted_type(sites->projection.result));
	table = sites->composite.result;
	VERIFY(table == sites->composite.output.table && table == sites->projection.output.table);
	VERIFY(!table->nullable && !table->open && list_length(table->element->fields) == 2);
	VERIFY(!gql_type_precedence(table, sites->match.output.table));
	edge = linitial(table->element->fields);
	node = lsecond(table->element->fields);
	VERIFY(!strcmp(edge->name, "e") && edge->type->family == GQL_TYPED_EDGE && edge->type->nullable);
	VERIFY(!strcmp(node->name, "n") && node->type->family == GQL_TYPED_NODE && !node->type->nullable);
	VERIFY(gql_store_candidate(node->type, node->type) && gql_store_candidate(edge->type, edge->type));
	VERIFY(!gql_store_candidate(node->type, edge->type) && !gql_store_candidate(edge->type, node->type));

	query = working_query("USE bag MATCH (n:N) OPTIONAL MATCH (n)-[e]->() RETURN e,n NEXT RETURN *");
	VERIFY(query->select_input && query->select_input->sites);
	VERIFY(!query->program_input.record && !query->program_input.table);
	VERIFY(query->select_input->program_input.record == query->select_input->sites->composite.input.record);
	VERIFY(query->select_input->program_input.table == query->select_input->sites->composite.input.table);
	VERIFY(query->sites->composite.input.table == query->select_input->sites->composite.result);
	VERIFY(!gql_type_precedence(table, query->sites->composite.input.table));
	VERIFY(!gql_type_precedence(table, query->sites->composite.result));
	VERIFY(gql_type_precedence(table, gql_type_variant(unconstify(GqlValueType *, table), true)));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_status_count);

Datum
pg_gql_test_status_count(PG_FUNCTION_ARGS pg_attribute_unused())
{
	PG_RETURN_INT32(gql_status_count());
}

PG_FUNCTION_INFO_V1(pg_gql_test_status_description);

Datum
pg_gql_test_status_description(PG_FUNCTION_ARGS)
{
	text	   *value = PG_GETARG_TEXT_PP(0);
	const char *s = VARDATA_ANY(value);
	const char *description;

	if (VARSIZE_ANY_EXHDR(value) != 5)
		PG_RETURN_NULL();
	description = gql_status_description(MAKE_SQLSTATE(s[0], s[1], s[2], s[3], s[4]));
	if (!description)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text(description));
}

/* §§4.8.1–2. Inspect descendants of a real plan before PostgreSQL can
 * project away the EXISTS body. The parent row belongs to the child's
 * fixed record, independently of witness cardinality. */
static GqlQuery *
projected_exists_child(const GqlExpr *expr)
{
	if (expr->kind == GQL_EXPR_COMPOUND && expr->compound)
		expr = expr->compound->reference;
	VERIFY(expr && expr->kind == GQL_EXPR_EXISTS && expr->exists_match);
	return expr->exists_match;
}

static GqlQuery *
first_exists_child(const GqlQuery *parent)
{
	return projected_exists_child(linitial(parent->projections));
}

static GqlQuery *
checked_exists_child(const GqlQuery *parent)
{
	GqlQuery   *child = first_exists_child(parent);
	GqlQuerySites *sites = child->sites;

	check_linear_sites(child);
	VERIFY(sites && gql_unit_child_input(&sites->composite.input));
	VERIFY(!sites->composite.input.table->element->fields && !sites->composite.input.ordered);
	VERIFY(!sites->composite.input.has_preference);
	VERIFY(sites->composite.input.table != parent->sites->composite.input.table);
	if (child->npatterns)
	{
		VERIFY(sites->match.input.record == sites->composite.input.record);
		VERIFY(sites->match.input.table == sites->composite.input.table);
		VERIFY(sites->match.output.table == sites->projection.input.table);
		VERIFY(sites->match.output.record == sites->projection.input.record);
		VERIFY(gql_omitted_type(sites->match.result));
	}
	else
	{
		VERIFY(sites->projection.input.record == sites->composite.input.record);
		VERIFY(sites->projection.input.table == sites->composite.input.table);
	}
	VERIFY(gql_disjoint_record_types(sites->projection.input.record, sites->projection.input.table->element));
	VERIFY(gql_disjoint_record_types(sites->projection.output.record, sites->projection.output.table->element));
	VERIFY(sites->projection.output.record == sites->projection.input.record);
	VERIFY(gql_omitted_type(sites->projection.result));
	VERIFY(sites->composite.result == sites->composite.output.table);
	VERIFY(sites->composite.result->family == GQL_TYPED_TABLE && !gql_omitted_type(sites->composite.result));
	return child;
}

/* §14.11 SR 11. Compare a child's star with a different projection order. */
PG_FUNCTION_INFO_V1(pg_gql_test_child_return_heading);

Datum
pg_gql_test_child_return_heading(PG_FUNCTION_ARGS)
{
	static const struct
	{
		const char *name;
		uint32		family;
		bool		nullable;
	} columns[] = {
		{"base_node", GQL_TYPED_NODE, false},
		{"leaf_node", GQL_TYPED_NODE, true},
		{"seed_edge", GQL_TYPED_EDGE, false},
		{"tail_edge", GQL_TYPED_EDGE, true}
	};
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		star = PG_GETARG_BOOL(2);
	GqlGraphRef working;
	GqlQuery   *parent;
	GqlQuery   *child;
	const GqlWorkingTypes *input;
	const GqlWorkingTypes *output;
	const GqlValueType *fixed;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	parent = parse_test_request(source);
	VERIFY(gql_plan_query(parent, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(parent);
	child = checked_exists_child(parent);
	input = &child->sites->projection.input;
	output = &child->sites->projection.output;
	VERIFY(gql_returns_working_table(&child->sites->composite));
	VERIFY(output->table == child->sites->composite.result);
	VERIFY(!star || output->table == input->table);
	VERIFY(gql_material_row(input->table->element));
	VERIFY(list_length(input->table->element->fields) == lengthof(columns));
	VERIFY(list_length(output->table->element->fields) == lengthof(columns));
	fixed = gql_closed_field_type(input->record, "root_node");
	VERIFY(fixed && fixed->family == GQL_TYPED_NODE && !fixed->nullable);
	VERIFY(output->has_preference && list_length(output->preferred) == lengthof(columns));
	foreach(cell, output->preferred)
	{
		int i = foreach_current_index(cell);
		int index = star ? i : lengthof(columns) - 1 - i;
		const GqlTypeField *field = lfirst(cell);
		const char *name = columns[index].name;
		const GqlValueType *prior = gql_closed_field_type(input->table->element, name);

		VERIFY(strcmp(field->name, name) == 0);
		VERIFY(field->type == gql_closed_field_type(output->table->element, name));
		VERIFY(field->type->family == columns[index].family);
		VERIFY(field->type->nullable == columns[index].nullable);
		VERIFY(prior && gql_type_precedence(prior, field->type) == 0);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.13.3 D1 and 19.4 SR 5. A sibling COUNT does not change the
 * declared input or result table of a row-correlated EXISTS. */
PG_FUNCTION_INFO_V1(pg_gql_test_count_sibling_heading);

Datum
pg_gql_test_count_sibling_heading(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlGraphRef working;
	GqlQuery   *parent;
	GqlQuery   *child;
	GqlQueryPlan *plan;
	const GqlValueType *fixed;
	const GqlValueType *result;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	parent = parse_test_request(source);
	plan = gql_plan_query(parent, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan && plan->unit_return_aggregates && !plan->grouped_result);
	VERIFY(parent->grouping == GQL_GROUP_NONE);
	check_linear_sites(parent);
	child = checked_exists_child(parent);
	fixed = gql_closed_field_type(child->sites->composite.input.record, "n");
	VERIFY(fixed && fixed->family == GQL_TYPED_NODE && !fixed->nullable);
	VERIFY(gql_returns_working_table(&child->sites->composite));
	result = child->sites->composite.result->element;
	VERIFY(list_length(result->fields) == 1 && gql_closed_field_type(result, "x") == fixed);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.8.2. Empty heading, empty table and an unspecified input are
 * distinct. Reject stale metadata even on a zero-column table. */
static void
check_child_heading(const GqlWorkingTypes *child, const GqlWorkingTypes *parent)
{
	GqlWorkingTypes copy;
	GqlValueType table;
	GqlValueType row;

	VERIFY(gql_unit_child_input(child));
	VERIFY(child->table != parent->table);
	copy = *child;
	copy.table = NULL;
	VERIFY(!gql_unit_child_input(&copy));
	copy = *child;
	copy.record = NULL;
	VERIFY(!gql_unit_child_input(&copy));
	copy = *child;
	copy.ordered = true;
	VERIFY(!gql_unit_child_input(&copy));
	copy = *child;
	copy.has_preference = true;
	VERIFY(!gql_unit_child_input(&copy));
	copy = *child;
	copy.preferred = list_make1(gql_type_field("old", gql_value_type(GQL_TYPED_BOOL, false)));
	VERIFY(!gql_unit_child_input(&copy));
	copy = *child;
	table = *copy.table;
	row = *table.element;
	copy.table = &table;
	table.element = &row;
	for (int mask = 0; mask < 16; mask++)
	{
		row.open = (mask & 1) != 0;
		row.nullable = (mask & 2) != 0;
		table.open = (mask & 4) != 0;
		table.nullable = (mask & 8) != 0;
		VERIFY(gql_unit_child_input(&copy) == (mask == 0));
	}
	table = *child->table;
	row = *table.element;
	row.fields = list_make1(gql_type_field("old", gql_value_type(GQL_TYPED_BOOL, false)));
	table.element = &row;
	VERIFY(!gql_unit_child_input(&copy));
}

/* §14.11 SR 10 b) and GR 3 b). An item inherits the declared sites
 * of RETURN. The expression runs on the amended row and a unit table. */
static const GqlValueType *
checked_return_row(const GqlQuery *q)
{
	const GqlQuerySites *sites = q->sites;
	const GqlStatementTypes *projection = &sites->projection;
	const GqlWorkingTypes *child = &sites->return_row;
	const GqlValueType *fixed = projection->input.record;
	const GqlValueType *local = projection->input.table->element;
	ListCell   *cell;

	foreach(cell, q->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		GqlReturnItemSites item = gql_ungrouped_item(sites, expr);

		VERIFY(item.declared && item.declared->record == sites->primitive.input.record);
		VERIFY(item.declared->table == sites->primitive.input.table);
		VERIFY(item.row == child && item.row->table != item.declared->table);
		VERIFY(item.operand);
		if (expr->unit_scalar || (expr->operand && gql_is_vertical_aggregate(expr)))
		{
			/* return_record takes the table element when the outer
			 * record is empty, even with two empty headings. */
			VERIFY(item.operand->record == (item.row->record->fields ?
											item.row->record : item.row->table->element));
			VERIFY(gql_unit_child_input(item.operand) && item.operand->table != item.row->table);
		}
		else
			VERIFY(item.operand == item.row);
	}
	check_child_heading(child, &projection->input);
	VERIFY(!child->ordered && !child->has_preference && !child->preferred);
	VERIFY(child->table->family == GQL_TYPED_TABLE && !child->table->element->fields);
	VERIFY(gql_disjoint_record_types(fixed, local));
	VERIFY(list_length(child->record->fields) == list_length(fixed->fields) + list_length(local->fields));
	foreach(cell, child->record->fields)
	{
		GqlTypeField *field = lfirst(cell);
		GqlValueType *a = gql_closed_field_type(fixed, field->name);
		GqlValueType *b = gql_closed_field_type(local, field->name);

		VERIFY(a || b);
		VERIFY(field->type == (a ? a : b));
	}
	VERIFY(projection->output.record == fixed);
	VERIFY(projection->output.table != projection->input.table);
	VERIFY(projection->output.table->element && !projection->output.table->element->nullable);
	VERIFY(gql_omitted_type(projection->result));
	VERIFY(sites->composite.result == sites->composite.output.table);
	return sites->composite.result->element;
}

/* §14.1 SR 2 and §§14.3,14.9–11. A MATCH in the subquery
 * narrows n, which is nullable in the enclosing OPTIONAL MATCH. */
PG_FUNCTION_INFO_V1(pg_gql_test_output_sites);

Datum
pg_gql_test_output_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	const char *forms[] = {
		"USE bag OPTIONAL MATCH (n:Missing) RETURN EXISTS { MATCH (n) RETURN TRUE AS v } AS hit",
		"USE bag OPTIONAL MATCH (n:N) RETURN EXISTS { MATCH (n),(m:N) RETURN TRUE AS v ORDER BY m.k } AS hit"
	};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(forms); i++)
	{
		GqlQuery   *parent = working_query(forms[i]);
		GqlQuery   *child = checked_exists_child(parent);
		const GqlQuerySites *sites = child->sites;
		const GqlValueType *fixed = sites->composite.input.record;
		const GqlValueType *narrow = sites->match.output.record;
		const GqlValueType *before = gql_closed_field_type(fixed, "n");
		const GqlValueType *after = gql_closed_field_type(narrow, "n");
		GqlQuerySites copy = *sites;

		VERIFY(before && before->nullable && after && !after->nullable);
		VERIFY(sites->linear.output.record == narrow);
		VERIFY(sites->composite.output.record == fixed);
		VERIFY(sites->primitive.output.ordered == (i == 1));
		VERIFY(list_length(sites->primitive.result->element->fields) == 1);
		VERIFY(gql_closed_field_type(sites->primitive.result->element, "v"));
		if (i == 1)
		{
			VERIFY(gql_closed_field_type(sites->terminal.output.table->element, "m"));
			VERIFY(sites->primitive.result != sites->terminal.output.table);
		}
		/* Defaults operate on a fresh declaration. A replan may start
		 * with stale values in any of the three intermediate sites. */
		copy.expression.input.record = narrow;
		VERIFY(!gql_linear_sites_match(&copy));
		gql_start_linear(&copy);
		VERIFY(gql_linear_sites_match(&copy));
		copy.primary.input.has_preference = !copy.primary.input.has_preference;
		VERIFY(!gql_linear_sites_match(&copy));
		gql_start_linear(&copy);
		VERIFY(gql_linear_sites_match(&copy));
		copy.primary.output.ordered = !copy.primary.output.ordered;
		VERIFY(!gql_linear_sites_match(&copy));
		gql_finish_linear(&copy);
		VERIFY(gql_linear_sites_match(&copy));
		copy.expression.output = sites->primary.output;
		VERIFY(!gql_linear_sites_match(&copy));
		gql_finish_linear(&copy);
		VERIFY(gql_linear_sites_match(&copy));
		copy.expression.result = sites->projection.result;
		VERIFY(!gql_linear_sites_match(&copy));
		/* A common pointer is insufficient. An omitted, null or open
		 * type cannot be both the material result and output table. */
		for (int mask = 0; mask < 3; mask++)
		{
			const GqlValueType *invalid = mask == 0 ? sites->projection.result :
				gql_value_type(mask == 1 ? GQL_TYPED_NULL : GQL_TYPED_TABLE, true);

			copy = *sites;
			copy.primitive.result = copy.primitive.output.table = invalid;
			gql_finish_linear(&copy);
			VERIFY(!gql_linear_sites_match(&copy));
		}
		/* Independently remove each of the three child declarations.
		 * The primary must propagate absence, not fill a missing type
		 * from a stale parent or a neighbouring slot. */
		for (int mask = 0; mask < 8; mask++)
		{
			copy = *sites;
			if (mask & 1)
				copy.primitive.output.record = NULL;
			if (mask & 2)
				copy.primitive.output.table = NULL;
			if (mask & 4)
				copy.primitive.result = NULL;
			gql_finish_linear(&copy);
			VERIFY(copy.primary.output.record == (mask & 1 ? NULL : narrow));
			VERIFY(copy.primary.output.table == (mask & 2 ? NULL : sites->primitive.output.table));
			VERIFY(copy.primary.result == (mask & 4 ? NULL : sites->primitive.result));
			VERIFY(copy.expression.result == copy.primary.output.table);
			VERIFY(!copy.expression.output.table && !copy.expression.output.record);
			VERIFY(gql_linear_sites_match(&copy) == !(mask & 6));
		}
		copy = *sites;
		/* A stale composite is not an input to the linear statement.
		 * The two sources remain independent even on a malformed plan. */
		copy.composite.output = sites->projection.output;
		VERIFY(!gql_linear_sites_match(&copy));
		gql_finish_linear(&copy);
		VERIFY(gql_linear_sites_match(&copy) && copy.composite.result == sites->primitive.result);
		copy.primitive.result = sites->projection.result;
		gql_finish_linear(&copy);
		VERIFY(copy.linear.result == sites->projection.result);
		VERIFY(copy.linear.output.table == sites->primitive.result);
		VERIFY(copy.composite.result == sites->primitive.result);
		VERIFY(!gql_linear_sites_match(&copy));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_return_rows);

Datum
pg_gql_test_return_rows(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *q;
	GqlQuery   *child;
	GqlQuery   *inner;
	const GqlValueType *row;
	GqlValueType *n;
	GqlValueType *m;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	q = working_query("USE bag MATCH (n:N) RETURN MIN(n) AS lo,MAX(TRUE) AS b,"
					  "MIN(4) AS i,COUNT(*) AS c,MAX(NULL) AS absent");
	row = checked_return_row(q);
	n = gql_closed_field_type(q->sites->return_row.record, "n");
	VERIFY(n && !n->nullable && n->family == GQL_TYPED_NODE);
	VERIFY(gql_closed_field_type(row, "lo") == n);
	VERIFY(!gql_closed_field_type(row, "b")->nullable && !gql_closed_field_type(row, "i")->nullable);
	VERIFY(!gql_closed_field_type(row, "c")->nullable && gql_closed_field_type(row, "c")->scale == 0);
	VERIFY(gql_closed_field_type(row, "absent")->nullable);
	q = working_query("USE bag MATCH (n:N) RETURN EXISTS { OPTIONAL MATCH (n:Miss),(m:Miss) "
					  "RETURN EXISTS { RETURN MIN(n) AS lo,MAX(m) AS hi } AS inner_hit } AS v");
	checked_return_row(q);
	child = checked_exists_child(q);
	checked_return_row(child);
	n = gql_closed_field_type(child->sites->return_row.record, "n");
	m = gql_closed_field_type(child->sites->return_row.record, "m");
	VERIFY(n && m && !n->nullable && m->nullable);
	inner = checked_exists_child(child);
	row = checked_return_row(inner);
	n = gql_closed_field_type(inner->sites->return_row.record, "n");
	m = gql_closed_field_type(inner->sites->return_row.record, "m");
	VERIFY(n && m && !n->nullable && m->nullable);
	VERIFY(gql_closed_field_type(row, "lo") == n && gql_closed_field_type(row, "hi") == m);
	/* §§4.8.2 and 20.9 GR 5 b). After sorting the MATCH table,
	 * the aggregate sees both records in a unit child. The two
	 * reference extrema keep the exact inherited and local types. */
	q = working_query("USE bag MATCH (n:N) RETURN EXISTS { MATCH (m:N) ORDER BY m "
					  "RETURN COUNT(n.k) AS k,MIN(m) AS lo,MAX(n) AS hi,COUNT(*) AS c } AS hit");
	child = checked_exists_child(q);
	row = checked_return_row(child);
	VERIFY(child->sites->projection.input.ordered);
	check_child_heading(&child->sites->aggregate_row, &child->sites->return_row);
	VERIFY(child->sites->aggregate_row.record == child->sites->return_row.record);
	VERIFY(!q->sites->aggregate_row.table);
	n = gql_closed_field_type(child->sites->projection.input.record, "n");
	m = gql_closed_field_type(child->sites->projection.input.table->element, "m");
	VERIFY(n && m && !n->nullable && !m->nullable);
	VERIFY(gql_closed_field_type(row, "lo") == m && gql_closed_field_type(row, "hi") == n);
	VERIFY(!gql_closed_field_type(row, "c")->nullable && !gql_closed_field_type(row, "k")->nullable);
	VERIFY(!gql_closed_field_type(q->sites->return_row.record, "m"));
	VERIFY(!gql_closed_field_type(q->sites->return_row.record, "k"));
	q = working_query("USE bag MATCH (n:N) ORDER BY n.k DESC RETURN EXISTS { "
					  "MATCH (m:N) WHERE m.k <= n.k ORDER BY m.k DESC "
					  "RETURN DISTINCT CAST(m.k AS INT) AS z ORDER BY z OFFSET 1 } AS hit");
	child = checked_exists_child(q);
	{
		GqlPageInputs clauses = gql_page_inputs(&child->sites->terminal, &child->result_page);

		VERIFY(clauses.order_by && clauses.offset == clauses.order_by && !clauses.limit);
		VERIFY(clauses.order_by->record == child->sites->projection.output.record);
		VERIFY(clauses.order_by->table == child->sites->projection.output.table);
		VERIFY(gql_closed_field_type(clauses.order_by->record, "n"));
		VERIFY(gql_closed_field_type(clauses.order_by->table->element, "z"));
	}
	VERIFY(q->sites->projection.input.ordered && !q->sites->projection.output.ordered);
	VERIFY(!child->sites->match.output.ordered && child->sites->projection.input.ordered);
	VERIFY(!child->sites->projection.output.ordered && child->sites->composite.output.ordered);
	VERIFY(q->sites->return_table.table != child->sites->return_table.table);
	q = working_query("USE bag MATCH (n:N) RETURN n ORDER BY n.k NEXT RETURN MAX(n) AS hi");
	row = checked_return_row(q);
	VERIFY(q->sites->projection.input.ordered);
	VERIFY(!gql_closed_field_type(row, "hi")->nullable);
	q = working_query("USE bag MATCH (n:Miss) RETURN MIN(n) AS lo GROUP BY ()");
	VERIFY(!gql_ungrouped_item(q->sites, linitial(q->projections)).declared);
	VERIFY(!q->sites->return_row.record && !q->sites->return_row.table);
	VERIFY(!q->sites->aggregate_row.table);
	VERIFY(gql_closed_field_type(q->sites->composite.result->element, "lo")->nullable);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* Inspect the nested query at the key itself, not its Boolean carrier.
 * A nested MATCH can narrow the field only within the inner query. */
static const GqlWorkingTypes *
checked_sort_key(const GqlOrderKey *key)
{
	const GqlExpr *expr;
	const GqlQuery *child;
	const GqlWorkingTypes *input;

	VERIFY(key && key->expr);
	expr = key->expr;
	if (expr->kind == GQL_EXPR_COMPOUND && expr->compound)
		expr = expr->compound->reference;
	VERIFY(expr && expr->kind == GQL_EXPR_EXISTS && expr->type == BOOLOID);
	child = expr->exists_match;
	VERIFY(child && child->sites);
	check_linear_sites(child);
	input = &child->sites->linear.input;
	VERIFY(!input->ordered && !input->has_preference && !input->preferred);
	VERIFY(input->table->family == GQL_TYPED_TABLE && !input->table->nullable);
	VERIFY(!input->table->element->fields && !input->table->element->open);
	VERIFY(input->record == child->sites->composite.output.record);
	VERIFY(gql_closed_field_type(child->sites->composite.result->element, "v"));
	VERIFY(!gql_closed_field_type(child->sites->composite.result->element, "v")->nullable);
	return input;
}

static const GqlWorkingTypes *
checked_sort_child(const GqlPageClause *page)
{
	VERIFY(page && page->order_by);
	return checked_sort_key(linitial(page->order_by));
}

/* Observe the actual inputs installed by planning, without rebuilding
 * a site from the query under test. A pure count has no sort child. */
static const GqlPageSites *
check_bound_page(const GqlPageClause *page, const List *order, int columns, int fixed, bool ordered)
{
	const GqlPageSites *site = order ? ((const GqlOrderKey *) linitial(order))->sites :
		(page->offset ? page->offset : page->limit)->sites;
	ListCell   *cell;

	VERIFY(site && site->input.record && site->input.table);
	VERIFY(site->input.ordered == ordered);
	VERIFY(list_length(site->input.record->fields) == fixed);
	VERIFY(list_length(site->input.table->element->fields) == columns);
	VERIFY(site->order_result == (order ? site->input.table : NULL));
	VERIFY(site->offset_result == (page->offset ? site->input.table : NULL));
	VERIFY(site->limit_result == (page->limit ? site->input.table : NULL));
	if (page->offset)
		VERIFY(page->offset->sites == site);
	if (page->limit)
		VERIFY(page->limit->sites == site);
	if (!order)
		VERIFY(!site->key.table && !site->key.record);
	else
	{
		VERIFY(gql_unit_child_input(&site->key));
		VERIFY(list_length(site->key.record->fields) == columns + fixed);
		foreach(cell, order)
			VERIFY(((const GqlOrderKey *) lfirst(cell))->sites == site);
		foreach(cell, site->input.table->element->fields)
		{
			const GqlTypeField *field = lfirst(cell);

			VERIFY(gql_closed_field_type(site->key.record, field->name) == field->type);
		}
	}
	return site;
}

PG_FUNCTION_INFO_V1(pg_gql_test_unit_sort_numeric_record);

Datum
pg_gql_test_unit_sort_numeric_record(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlQuery   *query;
	GqlQueryPlan *plan;
	const List *order;
	const GqlPageSites *site;
	const GqlOrderKey *key;
	const GqlValueType *exact;
	const GqlValueType *approx;
	const GqlValueType *key_exact;
	const GqlValueType *key_approx;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = parse_test_request("RETURN 7 AS z,7e0 AS a ORDER BY z");
	plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan && query->sites);
	check_linear_sites(query);
	VERIFY(gql_unit_child_input(&query->sites->composite.input));
	VERIFY(!query->sites->composite.input.record->fields);
	exact = checked_result_field(query, "z", GQL_TYPED_DEC, false, 0);
	approx = checked_result_field(query, "a", GQL_TYPED_FLOAT, false, 10);
	VERIFY(list_length(query->sites->composite.output.preferred) == 2);
	VERIFY(!strcmp(((GqlTypeField *) linitial(query->sites->composite.output.preferred))->name, "z"));
	VERIFY(!strcmp(((GqlTypeField *) lsecond(query->sites->composite.output.preferred))->name, "a"));
	order = plan->projected_order ? plan->projected_order : query->result_page.order_by;
	VERIFY(list_length(order) == 1);
	site = check_bound_page(&query->result_page, order, 2, 0, false);
	key = linitial(order);
	VERIFY(key->column == 1);
	VERIFY(site->input.table == query->sites->projection.output.table);
	key_exact = gql_closed_field_type(site->key.record, "z");
	key_approx = gql_closed_field_type(site->key.record, "a");
	VERIFY(key_exact && key_exact->family == GQL_TYPED_DEC && !key_exact->nullable && key_exact->scale == 0);
	VERIFY(key_approx && key_approx->family == GQL_TYPED_FLOAT && !key_approx->nullable && key_approx->scale == 10);
	VERIFY(!gql_type_precedence(key_exact, exact) && !gql_type_precedence(key_approx, approx));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §16.17 SR 5. Two equal values have distinct declared scales and
 * nullability. Check each key in both orders, following projected
 * aliases through their bound column numbers. */
PG_FUNCTION_INFO_V1(pg_gql_test_sort_key_pair);

Datum
pg_gql_test_sort_key_pair(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		reversed = PG_GETARG_BOOL(1);
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQueryPlan *plan;
	const GqlPageClause *page;
	const List *keys;
	const GqlPageSites *site;
	bool		empty = false;
	bool		terminal;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("sort_null_sites", false, GetSessionUserId());
	query = parse_test_request(source);
	if (gql_has_page(&query->initial_page))
		VERIFY(gql_plan_initial_page(query, &working, NULL, &empty));
	plan = gql_plan_query(query, &working, NULL, empty, false, false, false, false, false, NULL);
	VERIFY(plan && query->sites);
	check_linear_sites(query);
	if (query->initial_page.order_by)
		page = &query->initial_page;
	else if (query->input_page.order_by)
		page = &query->input_page;
	else if (query->nmatch_clauses && query->match_clauses[0].page_after.order_by)
		page = &query->match_clauses[0].page_after;
	else
		page = &query->result_page;
	terminal = page == &query->result_page;
	keys = terminal && plan->projected_order ? plan->projected_order : page->order_by;
	VERIFY(list_length(keys) == 2);
	site = check_bound_page(page, keys, terminal ? 2 : 0, 0, false);
	for (int i = 0; i < 2; i++)
	{
		const GqlOrderKey *key = list_nth(keys, i);
		bool		is_case = reversed ? i == 0 : i == 1;
		int			scale = is_case ? 1000 : 0;
		const GqlValueType *type;
		GqlNumericDescriptor descriptor;

		VERIFY(!key->descending);
		if (terminal)
		{
			const char *name = is_case ? "a" : "z";
			const GqlValueType *field = checked_result_field(query, name, GQL_TYPED_DEC, is_case, scale);

			VERIFY(key->column == (is_case ? 2 : 1));
			type = gql_closed_field_type(site->key.record, name);
			VERIFY(type && !gql_type_precedence(type, field));
		}
		else
		{
			VERIFY(key->expr);
			type = gql_projection_site_type(key->expr, site->key.record, true);
		}
		VERIFY(type && type->family == GQL_TYPED_DEC && type->nullable == is_case);
		VERIFY(gql_numeric_descriptor(type, &descriptor));
		VERIFY(descriptor.radix == 10 && descriptor.scale == scale && descriptor.precision == 131072 + scale);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§14.10 SR 4 and 16.17 SR 5. Compare each key expression with
 * the public declaration independently of the SQL sort result. */
PG_FUNCTION_INFO_V1(pg_gql_test_terminal_aliases);

Datum
pg_gql_test_terminal_aliases(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *layout = text_to_cstring(PG_GETARG_TEXT_PP(1));
	char	   *order = text_to_cstring(PG_GETARG_TEXT_PP(2));
	bool		scalars = !strcmp(layout, "scalars");
	bool		swapped = !strcmp(layout, "swapped");
	bool		star = !strcmp(layout, "star");
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQueryPlan *plan;
	const List *keys;
	const List *written;
	const List *fields;
	const GqlPageSites *site;
	const GqlValueType *z;
	const GqlValueType *a;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("sort_null_sites", false, GetSessionUserId());
	query = parse_test_request(source);
	/* Retain the occurrences themselves so resolution can fill in their
	 * columns before redundant physical keys are removed. */
	written = list_copy(query->result_page.order_by);
	plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan && query->sites);
	check_linear_sites(query);
	keys = plan->projected_order ? plan->projected_order : query->result_page.order_by;
	/* Uppercase means DESC. Compaction starts after the leading key.
	 * Either alias can repeat in the last two positions. Inspect the
	 * resolved column here and each written direction below. */
	VERIFY(strlen(order) == 3 && list_length(written) == 3);
	if (list_length(keys) != 3)
	{
		VERIFY(list_length(keys) == 2);
		VERIFY(linitial(keys) == linitial(written) && lsecond(keys) == lsecond(written));
		VERIFY(((GqlOrderKey *) lthird(written))->column == ((GqlOrderKey *) lsecond(keys))->column);
	}
	if (order[2] == '+')
		VERIFY(plan->projected_order && !strcmp(layout, "decimal"));
	fields = query->sites->composite.output.preferred;
	VERIFY(list_length(fields) == 2);
	VERIFY(!strcmp(((GqlTypeField *) linitial(fields))->name, star || swapped ? "a" : "z"));
	VERIFY(!strcmp(((GqlTypeField *) lsecond(fields))->name, star || swapped ? "z" : "a"));
	/* Ordinary RETURN retains n for sorting but never publishes it. */
	site = check_bound_page(&query->result_page, written, scalars && !query->distinct ? 3 : 2, 0, false);
	if (scalars)
	{
		z = checked_result_field(query, "z", GQL_TYPED_BOOL, true, -1);
		a = checked_result_field(query, "a", GQL_TYPED_STRING, false, -1);
	}
	else if (!strcmp(layout, "decimal"))
	{
		z = checked_result_field(query, "z", GQL_TYPED_DEC, false, 0);
		a = checked_result_field(query, "a", GQL_TYPED_DEC, true, 1000);
	}
	else
	{
		VERIFY(star || swapped || !strcmp(layout, "references"));
		z = checked_result_field(query, "z", swapped ? GQL_TYPED_EDGE : GQL_TYPED_NODE, false, -1);
		a = checked_result_field(query, "a", swapped ? GQL_TYPED_NODE : GQL_TYPED_EDGE, false, -1);
	}
	/* Even a key omitted from the physical sort has its own link
	 * to the amended record and material unit table (§16.17 SR 5). */
	for (int i = 0; i < list_length(written); i++)
	{
		const GqlOrderKey *key = list_nth(written, i);
		bool		is_z = order[i] == 'z' || order[i] == 'Z';
		const char *name = is_z ? "z" : "a";
		const GqlValueType *field = is_z ? z : a;
		const GqlValueType *type;

		VERIFY(key->expr);
		if (order[i] == '+')
		{
			/* The computed a+1 is not a third public column. */
			VERIFY(!key->column && !key->descending && !key->nulls_first);
			type = gql_projection_site_type(key->expr, site->key.record, true);
			VERIFY(type && type->family == GQL_TYPED_DEC && type->nullable && type->scale == 1000);
			continue;
		}
		VERIFY(key->column == 1 || key->column == 2);
		VERIFY(!strcmp(((GqlTypeField *) list_nth(fields, key->column - 1))->name, name));
		VERIFY(key->descending == (order[i] == 'Z' || order[i] == 'A'));
		VERIFY(key->nulls_first == key->descending);
		VERIFY(key->expr->variable && !strcmp(key->expr->variable, name));
		type = gql_closed_field_type(site->key.record, name);
		VERIFY(type && !gql_type_precedence(type, field));
		type = gql_projection_site_type(key->expr, site->key.record, true);
		VERIFY(type && !gql_type_precedence(type, field));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_page_bindings);

Datum
pg_gql_test_page_bindings(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlQuery   *q;
	GqlQueryPlan *plan;
	const GqlPageClause *page;
	const GqlPageSites *site;
	const GqlPageSites *next;
	bool		empty;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	q = parse_test_request("ORDER BY TRUE OFFSET 0 LIMIT 1 ORDER BY TRUE LIMIT 0 RETURN 1 AS v");
	VERIFY(gql_plan_initial_page(q, &working, NULL, &empty) && empty);
	page = &q->initial_page;
	site = check_bound_page(page, page->order_by, 0, 0, false);
	VERIFY(site->input.table == q->program_input.table && site->input.record == q->program_input.record);
	page = page->next;
	next = check_bound_page(page, page->order_by, 0, 0, true);
	VERIFY(next != site && next->input.table == site->input.table && next->key.record == site->key.record);

	q = working_query("RETURN 1 AS i,TRUE AS b NEXT ORDER BY b,i OFFSET 0 LIMIT 1 "
					  "ORDER BY i OFFSET 0 LIMIT 1 RETURN i AS v ORDER BY v");
	page = &q->input_page;
	site = check_bound_page(page, page->order_by, 2, 0, false);
	VERIFY(site->input.table == q->select_input->sites->composite.result);
	VERIFY(gql_closed_field_type(site->key.record, "b")->family == GQL_TYPED_BOOL);
	{
		const GqlOrderKey *b = linitial(page->order_by);
		const GqlOrderKey *i = lsecond(page->order_by);
		const List *items = q->select_input->projections;
		const GqlExpr *boolean;
		const GqlExpr *integer;

		/* Source positions refer to projection order, whereas a
		 * normalized record stores fields in canonical name order. */
		VERIFY(b->expr->source_column == 2 && i->expr->source_column == 1);
		boolean = list_nth(items, b->expr->source_column - 1);
		integer = list_nth(items, i->expr->source_column - 1);
		VERIFY(boolean->alias && !strcmp(boolean->alias, "b"));
		VERIFY(integer->alias && !strcmp(integer->alias, "i"));
		VERIFY(gql_closed_field_type(site->key.record, integer->alias)->family == GQL_TYPED_DEC);
	}
	page = page->next;
	next = check_bound_page(page, page->order_by, 2, 0, true);
	VERIFY(next->key.table == site->key.table && next->input.table == site->input.table);
	site = check_bound_page(&q->result_page, q->result_page.order_by, 3, 0, false);
	VERIFY(site->input.table == q->sites->projection.output.table);
	VERIFY(gql_closed_field_type(site->key.record, "i") && gql_closed_field_type(site->key.record, "b"));
	VERIFY(!gql_closed_field_type(q->sites->primitive.result->element, "i"));

	q = working_query("USE bag MATCH (n:N) OFFSET 1 MATCH (m:N) LIMIT 2 RETURN n LIMIT 1");
	check_bound_page(&q->match_clauses[0].page_after, NIL, 1, 0, false);
	site = check_bound_page(&q->input_page, NIL, 2, 0, false);
	VERIFY(q->sites->match.output.table == site->input.table);
	check_bound_page(&q->result_page, NIL, 1, 0, false);

	/* Late DISTINCT sorting consumes the projected name, not the
	 * previous MATCH variable. The physical key list has moved. */
	q = parse_test_request("USE bag MATCH (n:N) RETURN DISTINCT n AS a ORDER BY a.k OFFSET 0 LIMIT 2");
	plan = gql_plan_query(q, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(q->sites && plan && plan->projected_order && !q->result_page.order_by);
	site = check_bound_page(&q->result_page, plan->projected_order, 1, 0, false);
	VERIFY(site->input.table == q->sites->terminal.input.table);
	VERIFY(gql_closed_field_type(site->key.record, "a") && !gql_closed_field_type(site->key.record, "n"));
	/* A projected property key moves to the late sort. Every input
	 * variable still belongs to the extended, non-DISTINCT heading. */
	q = parse_test_request("USE bag MATCH (n:N),(m:N) RETURN n AS a ORDER BY a.k,m.k");
	plan = gql_plan_query(q, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(q->sites && plan && plan->projected_order && !q->result_page.order_by);
	site = check_bound_page(&q->result_page, plan->projected_order, 3, 0, false);
	VERIFY(gql_closed_field_type(site->key.record, "a"));
	VERIFY(gql_closed_field_type(site->key.record, "m") && gql_closed_field_type(site->key.record, "n"));
	VERIFY(list_length(q->sites->primitive.result->element->fields) == 1);
	VERIFY(gql_closed_field_type(q->sites->primitive.result->element, "a"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_contained_return_order);

Datum
pg_gql_test_contained_return_order(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		auxiliary = PG_GETARG_BOOL(1);
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQueryPlan *plan;
	const GqlPageSites *site;
	const GqlValueType *input;
	const GqlValueType *result;
	const GqlValueType *hit;
	const GqlValueType *node;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("bag", false, GetSessionUserId());
	query = parse_test_request(source);
	plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan && query->sites && gql_linear_sites_match(query->sites));
	site = check_bound_page(&query->result_page,
							plan->projected_order ? plan->projected_order : query->result_page.order_by,
							auxiliary ? 2 : 1, 0, false);
	VERIFY(site->input.table == query->sites->projection.output.table);
	input = site->input.table->element;
	result = query->sites->primitive.result->element;
	hit = gql_closed_field_type(input, "hit");
	node = gql_closed_field_type(input, "n");
	VERIFY(hit && hit->family == GQL_TYPED_BOOL);
	VERIFY(auxiliary ? node && node->family == GQL_TYPED_NODE && !node->nullable : node == NULL);
	VERIFY(list_length(result->fields) == 1 && gql_closed_field_type(result, "hit") == hit);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_sort_children);

Datum
pg_gql_test_sort_children(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *parent;
	GqlQuery   *child;
	const GqlWorkingTypes *initial;
	const GqlWorkingTypes *middle;
	const GqlWorkingTypes *last;
	const GqlValueType *n;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parent = working_query("USE bag OPTIONAL MATCH (n:N) RETURN EXISTS { "
						   "ORDER BY EXISTS { MATCH (n) RETURN COUNT(n) AS v } "
						   "MATCH (m:N) ORDER BY EXISTS { RETURN COUNT(m) AS v } "
						   "MATCH (r:N) ORDER BY EXISTS { RETURN COUNT(r) AS v } "
						   "RETURN TRUE AS ok } AS hit");
	child = checked_exists_child(parent);
	VERIFY(child->nmatch_clauses == 2);
	initial = checked_sort_child(&child->initial_page);
	middle = checked_sort_child(&child->match_clauses[0].page_after);
	last = checked_sort_child(&child->input_page);
	VERIFY(check_bound_page(&child->initial_page, child->initial_page.order_by, 0, 1, false)->key.record ==
		   initial->record);
	VERIFY(check_bound_page(&child->match_clauses[0].page_after, child->match_clauses[0].page_after.order_by,
							1, 1, false)->key.record == middle->record);
	VERIFY(check_bound_page(&child->input_page, child->input_page.order_by, 2, 1, false)->key.record ==
		   last->record);
	n = gql_closed_field_type(child->program_input.record, "n");
	VERIFY(n && n->nullable && n->family == GQL_TYPED_NODE);
	VERIFY(gql_closed_field_type(initial->record, "n") == n && list_length(initial->record->fields) == 1);
	VERIFY(gql_closed_field_type(middle->record, "n") == n && list_length(middle->record->fields) == 2);
	VERIFY(gql_closed_field_type(middle->record, "m") && !gql_closed_field_type(middle->record, "r"));
	VERIFY(gql_closed_field_type(last->record, "n") == n && list_length(last->record->fields) == 3);
	VERIFY(gql_closed_field_type(last->record, "m") && gql_closed_field_type(last->record, "r"));
	VERIFY(initial->table != middle->table && middle->table != last->table);
	VERIFY(initial->table != child->program_input.table);
	/* A sort before the next MATCH also precedes the grouping phase. */
	parent = working_query("USE bag MATCH (n:N) ORDER BY EXISTS { RETURN COUNT(n) AS v } "
						   "MATCH (m:N) RETURN COUNT(*) AS c");
	VERIFY(parent->nmatch_clauses == 2);
	middle = checked_sort_child(&parent->match_clauses[0].page_after);
	VERIFY(list_length(middle->record->fields) == 1 && gql_closed_field_type(middle->record, "n"));
	/* §14.10. A synthesized key on a correlated element must carry
	 * that element's type, even though it is not in the iterated row. */
	parent = working_query("USE bag MATCH (n:N) RETURN EXISTS { MATCH (m:N) "
						   "RETURN MIN(n) AS lo ORDER BY MIN(n) } AS hit");
	child = checked_exists_child(parent);
	n = gql_closed_field_type(child->sites->linear.input.record, "n");
	VERIFY(n && !n->nullable && !gql_closed_field_type(child->sites->projection.input.table->element, "n"));
	VERIFY(gql_closed_field_type(child->sites->projection.output.table->element, "\001sort1") == n);
	VERIFY(!gql_closed_field_type(child->sites->composite.result->element, "\001sort1"));
	/* A different aggregate in the projection must not force a hidden
	 * element key to be hydrated, or change its declared identity. */
	parent = working_query("USE bag MATCH (n:N) RETURN EXISTS { MATCH (m:N) "
						   "RETURN COUNT(*) AS c ORDER BY MIN(n), MAX(m) } AS hit");
	child = checked_exists_child(parent);
	n = gql_closed_field_type(child->sites->linear.input.record, "n");
	VERIFY(n && gql_closed_field_type(child->sites->terminal.input.table->element, "\001sort1") == n);
	VERIFY(gql_closed_field_type(child->sites->terminal.input.table->element, "\001sort2") ==
		   gql_closed_field_type(child->sites->projection.input.table->element, "m"));
	VERIFY(list_length(child->sites->composite.result->element->fields) == 1);
	VERIFY(gql_closed_field_type(child->sites->composite.result->element, "c"));
	parent = working_query("USE bag MATCH (n:N) RETURN COUNT(*) AS c "
						   "ORDER BY MAX(CASE WHEN n.k=1 THEN NULL ELSE n END)");
	n = gql_closed_field_type(parent->sites->terminal.input.table->element, "\001sort1");
	VERIFY(n && n->family == GQL_TYPED_NODE && n->nullable);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §16.17 SR 5 e). Both input paths can order by the SQL ID while
 * preserving the exact NODE or EDGE declaration from the key row. */
PG_FUNCTION_INFO_V1(pg_gql_test_reference_sort_keys);

Datum
pg_gql_test_reference_sort_keys(PG_FUNCTION_ARGS pg_attribute_unused())
{
	const struct
	{
		const char *source;
		const char *binding;
		uint32		family;
		bool		nullable;
		bool		middle;
	} cases[] = {
		{"MATCH (n:SortRefStart) ORDER BY n RETURN n IS NULL AS v", "n", GQL_TYPED_NODE, false, false},
		{"OPTIONAL MATCH (n:SortRefMissing) ORDER BY n RETURN n IS NULL AS v", "n", GQL_TYPED_NODE, true, false},
		{"MATCH (n:SortRefMissing) ORDER BY n RETURN n IS NULL AS v", "n", GQL_TYPED_NODE, false, false},
		{"MATCH (n:SortRefStart) ORDER BY n ORDER BY n DESC RETURN n IS NULL AS v", "n", GQL_TYPED_NODE, false, false},
		{"OPTIONAL MATCH (n:SortRefStart) ORDER BY n MATCH (n:SortRefStart) RETURN n IS NULL AS v",
		 "n", GQL_TYPED_NODE, true, true},
		{"MATCH ()-[e:SortRefLink]->() ORDER BY e DESC RETURN e IS NULL AS v", "e", GQL_TYPED_EDGE, false, false},
		{"OPTIONAL MATCH ()-[e:SortRefMissing]->() ORDER BY e RETURN e IS NULL AS v",
		 "e", GQL_TYPED_EDGE, true, false},
		{"MATCH ()-[e:SortRefMissing]->() ORDER BY e RETURN e IS NULL AS v", "e", GQL_TYPED_EDGE, false, false},
		{"MATCH ()-[e:SortRefLink]->() ORDER BY e MATCH (:SortRefPass) RETURN e IS NULL AS v",
		 "e", GQL_TYPED_EDGE, false, true}
	};
	GqlQuery   *query;
	const GqlOrderKey *key;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(cases); i++)
	{
		const GqlPageClause *page;
		const GqlValueType *result;

		query = working_query(psprintf("USE ctx25 %s", cases[i].source));
		page = cases[i].middle ? &query->match_clauses[0].page_after : &query->input_page;
		VERIFY(page->order_by);
		for (; page; page = page->next)
		{
			const GqlValueType *bound;

			VERIFY(list_length(page->order_by) == 1);
			key = linitial(page->order_by);
			VERIFY(key->sites && gql_unit_child_input(&key->sites->key));
			bound = gql_closed_field_type(key->sites->key.record, cases[i].binding);
			VERIFY(bound && bound->family == cases[i].family && bound->nullable == cases[i].nullable);
			VERIFY(key->expr->kind == GQL_EXPR_GRAPH_ID && key->expr->type == gql_type_oid("graphid"));
			VERIFY(gql_projection_site_type(key->expr, NULL, false) == bound);
		}
		result = query->sites->composite.result;
		VERIFY(list_length(result->element->fields) == 1);
		VERIFY(gql_closed_field_type(result->element, "v")->family == GQL_TYPED_BOOL);
	}
	query = working_query("USE ctx25 MATCH (n:SortRefStart) ORDER BY GRAPH_ID(n) RETURN n IS NULL AS v");
	key = linitial(query->input_page.order_by);
	VERIFY(key->expr->kind == GQL_EXPR_GRAPH_ID && !key->expr->sort_reference_type);
	VERIFY(gql_projection_site_type(key->expr, key->sites->key.record, false)->family != GQL_TYPED_NODE);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §16.17 SR 5. Compare the reconstructed input with a retained
 * site when available and check every key against its own page. */
static GqlPageSites
checked_match_order(const GqlQuery *query, const GqlMatchClause *clause,
					const GqlPageClause *page, int columns, int fixed, bool ordered)
{
	GqlPageSites sites = gql_match_page_sites(query, clause, page);
	ListCell   *cell;

	VERIFY(sites.input.record && sites.input.table && sites.input.ordered == ordered);
	VERIFY(list_length(sites.input.record->fields) == fixed);
	VERIFY(list_length(sites.input.table->element->fields) == columns);
	VERIFY(sites.order_result == sites.input.table);
	VERIFY(sites.offset_result == (page->offset ? sites.input.table : NULL));
	VERIFY(sites.limit_result == (page->limit ? sites.input.table : NULL));
	VERIFY(gql_unit_child_input(&sites.key));
	VERIFY(list_length(sites.key.record->fields) == columns + fixed);
	if (!query->batched_fixed_match)
	{
		const GqlPageSites *saved = check_bound_page(page, page->order_by, columns, fixed, ordered);

		VERIFY(!gql_type_precedence(sites.input.record, saved->input.record));
		VERIFY(!gql_type_precedence(sites.input.table, saved->input.table));
		VERIFY(!gql_type_precedence(sites.key.record, saved->key.record));
	}
	foreach(cell, page->order_by)
	{
		const GqlOrderKey *key = lfirst(cell);
		const GqlValueType *type = gql_projection_site_type(key->expr, sites.key.record, true);
		const GqlValueType *stored = gql_projection_site_type(key->expr, NULL, false);

		VERIFY((key->sites == NULL) == query->batched_fixed_match);
		VERIFY(type && stored && !gql_type_precedence(type, stored));
	}
	return sites;
}

/* The packed input sort stores only the reference declaration. Use
 * the independently reconstructed clause prefix as the expected site. */
PG_FUNCTION_INFO_V1(pg_gql_test_packed_reference_sort_keys);

Datum
pg_gql_test_packed_reference_sort_keys(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		packed = PG_GETARG_BOOL(1);
	bool		nullable = PG_GETARG_BOOL(2);
	bool		explicit_id = PG_GETARG_BOOL(3);
	int			expected_keys = PG_GETARG_INT32(4);
	GqlQuery   *query;
	int			keys = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query("ctx25", source);
	VERIFY(query->batched_fixed_match == packed);
	for (int i = 0; i < query->nmatch_clauses; i++)
	{
		const GqlMatchClause *clause = &query->match_clauses[i];
		bool		ordered = false;

		for (const GqlPageClause *page = &clause->page_after; page; page = page->next)
		{
			GqlPageSites sites;
			ListCell   *cell;

			if (!page->order_by)
				continue;
			sites = checked_match_order(query, clause, page, 16, 0, ordered);
			ordered = true;
			VERIFY(!gql_closed_field_type(sites.key.record, "m14"));
			foreach(cell, page->order_by)
			{
				const GqlOrderKey *key = lfirst(cell);
				const GqlValueType *type;
				const GqlValueType *bound;
				uint32		family;

				VERIFY(clause->end < query->npatterns);
				VERIFY((key->sites == NULL) == packed);
				VERIFY(key->expr->kind == GQL_EXPR_GRAPH_ID && key->expr->type == gql_type_oid("graphid"));
				type = gql_projection_site_type(key->expr, NULL, false);
				if (keys++ == 0 && explicit_id)
				{
					VERIFY(!key->expr->sort_reference_type && type->family == GQL_TYPED_ANY);
					continue;
				}
				VERIFY(!strcmp(key->expr->variable, "n") || !strcmp(key->expr->variable, "e"));
				family = !strcmp(key->expr->variable, "n") ? GQL_TYPED_NODE : GQL_TYPED_EDGE;
				bound = gql_closed_field_type(sites.key.record, key->expr->variable);
				VERIFY(bound && bound->family == family && bound->nullable == nullable);
				VERIFY(type == key->expr->sort_reference_type && !gql_type_precedence(type, bound));
			}
		}
	}
	VERIFY(keys == expected_keys);
	VERIFY(list_length(query->sites->composite.result->element->fields) == 1);
	VERIFY(gql_closed_field_type(query->sites->composite.result->element, "v")->family == GQL_TYPED_BOOL);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §16.17 SR 5. Compare each written key with its own declaration.
 * The two nested queries expose the actual amended row even if the
 * packed planner discards intermediate page descriptors. */
PG_FUNCTION_INFO_V1(pg_gql_test_conditional_sort_keys);

Datum
pg_gql_test_conditional_sort_keys(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		packed = PG_GETARG_BOOL(1);
	bool		nullable = PG_GETARG_BOOL(2);
	bool		raw = PG_GETARG_BOOL(3);
	const uint32 families[] = {GQL_TYPED_NODE, GQL_TYPED_BOOL, GQL_TYPED_EDGE,
		GQL_TYPED_EDGE, GQL_TYPED_NODE, GQL_TYPED_BOOL, GQL_TYPED_NODE,
		raw ? GQL_TYPED_ANY : GQL_TYPED_BOOL, GQL_TYPED_BOOL,
		GQL_TYPED_NODE, GQL_TYPED_EDGE, GQL_TYPED_NODE, GQL_TYPED_EDGE, GQL_TYPED_NODE};
	const bool	nulls[] = {nullable, false, true, nullable, true, false, true, raw, true,
		nullable, nullable, nullable, nullable, true};
	GqlQuery   *query;
	int			keys = 0;
	int			pages = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query("ctx25", source);
	VERIFY(query->batched_fixed_match == packed);
	for (int i = 0; i < query->nmatch_clauses; i++)
	{
		const GqlMatchClause *clause = &query->match_clauses[i];

		for (const GqlPageClause *page = &clause->page_after; page; page = page->next)
		{
			GqlPageSites sites;
			ListCell   *cell;

			if (!page->order_by)
				continue;
			VERIFY(clause->end < query->npatterns && pages < 2);
			VERIFY(list_length(page->order_by) == (pages == 0 ? 3 : 11));
			sites = checked_match_order(query, clause, page, 16, 0, pages != 0);
			pages++;
			foreach(cell, page->order_by)
			{
				const GqlOrderKey *key = lfirst(cell);
				const GqlValueType *type = gql_projection_site_type(key->expr, NULL, false);

				VERIFY((key->sites == NULL) == query->batched_fixed_match);
				VERIFY(key->descending == (keys == 0 || keys == 4));
				VERIFY(type->family == families[keys] && type->nullable == nulls[keys]);
				if (keys >= 9)
				{
					const GqlExpr *expr = key->expr;
					const GqlValueType *operand;

					VERIFY(key->contains_aggregate && expr->deferred_sort_key && expr->unit_extremum);
					operand = gql_projection_site_type(expr->operand, NULL, false);
					VERIFY(operand && !gql_type_precedence(type, operand));
				}
				if (keys == 7 && raw)
					VERIFY(!gql_type_precedence(type, gql_scalar_property_type()));
				if (keys == 1 || keys == 5)
				{
					const GqlWorkingTypes *child = checked_sort_key(key);
					const GqlValueType *row = child->record;
					const GqlValueType *node = gql_closed_field_type(row, "n");
					const GqlValueType *edge = gql_closed_field_type(row, "e");

					VERIFY(gql_unit_child_input(child) && list_length(row->fields) == 16);
					VERIFY(node && node->family == GQL_TYPED_NODE && node->nullable == nullable);
					VERIFY(edge && edge->family == GQL_TYPED_EDGE && edge->nullable == nullable);
					VERIFY(!gql_closed_field_type(row, "m14"));
					for (int j = 0; j <= 13; j++)
					{
						const GqlValueType *field = gql_closed_field_type(row, j ? psprintf("m%d", j) : "p");

						VERIFY(field && field->family == GQL_TYPED_NODE && !field->nullable);
					}
					VERIFY(!gql_type_precedence(row, sites.key.record));
				}
				keys++;
			}
		}
	}
	VERIFY(pages == 2 && keys == lengthof(families));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* A new MATCH starts an unordered table. Even the same EXISTS text
 * must see the amended record at its own clause boundary. */
static void
check_prefix_sort(const GqlQuery *query, const GqlPageClause *page, bool second, bool correlated,
				  bool first_optional, bool second_optional)
{
	const GqlWorkingTypes *child;
	const GqlValueType *row;
	static const char *const names[] = {"p", "n", "e", "b", "f"};
	bool		node_nullable = first_optional && (!second || second_optional);
	bool		nullable[] = {false, node_nullable, first_optional, second_optional, second_optional};
	int			columns = second ? 5 : 3;
	ListCell   *cell;

	VERIFY(list_length(page->order_by) == (second ? 9 : 7));
	child = checked_sort_child(page);
	VERIFY(gql_unit_child_input(child));
	row = child->record;
	VERIFY(list_length(row->fields) == columns);
	for (int i = 0; i < columns; i++)
	{
		const GqlValueType *type = gql_closed_field_type(row, names[i]);

		VERIFY(type && type->family == (i == 2 || i == 4 ? GQL_TYPED_EDGE : GQL_TYPED_NODE));
		VERIFY(type->nullable == nullable[i]);
	}
	if (!second)
		VERIFY(!gql_closed_field_type(row, "b") && !gql_closed_field_type(row, "f"));
	{
		int			fixed = correlated ? 1 : 0;
		GqlPageSites sites = page == &query->input_page ?
			*check_bound_page(page, page->order_by, columns - fixed, fixed, false) :
			checked_match_order(query, &query->match_clauses[second ? 2 : 1], page,
								columns - fixed, fixed, false);

		VERIFY((gql_closed_field_type(sites.input.record, "p") != NULL) == correlated);
		VERIFY(!gql_type_precedence(row, sites.key.record));
	}
	foreach(cell, page->order_by)
	{
		const GqlOrderKey *key = lfirst(cell);
		int			i = foreach_current_index(cell);
		const GqlValueType *type;

		VERIFY((key->sites == NULL) == query->batched_fixed_match);
		VERIFY(key->descending == (i == 1 || i == 8));
		/* Packed intermediate sorts retain the key declarations
		 * independently of the scratch record used to resolve them. */
		type = gql_projection_site_type(key->expr, NULL, false);
		if (i == 0)
			VERIFY(type && type->family == GQL_TYPED_BOOL && !type->nullable);
		else
		{
			/* Direct, extremum and conditional pairs all refer to n,e. */
			static const char *const bindings[] = {"n", "e", "n", "e", "n", "e", "b", "f"};
			const char *binding = bindings[i - 1];
			const GqlValueType *field = gql_closed_field_type(row, binding);

			VERIFY(type && field && !gql_type_precedence(type, field));
		}
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_prefix_sort_keys);

Datum
pg_gql_test_prefix_sort_keys(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		packed = PG_GETARG_BOOL(1);
	bool		first_optional = PG_GETARG_BOOL(2);
	bool		second_optional = PG_GETARG_BOOL(3);
	bool		correlated = PG_GETARG_BOOL(4);
	GqlQuery   *query;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query("ctx25", source);
	if (correlated)
		query = checked_exists_child(query);
	VERIFY(query->batched_fixed_match == packed && query->nmatch_clauses >= 3);
	check_prefix_sort(query, &query->match_clauses[1].page_after, false, correlated,
					  first_optional, second_optional);
	check_prefix_sort(query, query->input_page.order_by ? &query->input_page : &query->match_clauses[2].page_after,
					  true, correlated, first_optional, second_optional);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_anonymous_sort_keys);

Datum
pg_gql_test_anonymous_sort_keys(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;
	const GqlPageClause *page;
	bool		separate;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query("ctx25", text_to_cstring(PG_GETARG_TEXT_PP(0)));
	VERIFY(query->nmatch_clauses >= 2 && query->batched_fixed_match == PG_GETARG_BOOL(1));
	separate = PG_GETARG_BOOL(2);
	VERIFY(!separate || query->nmatch_clauses >= 3);
	page = &query->match_clauses[0].page_after;
	for (int i = 0; i < 2; i++, page = page->next)
	{
		ListCell   *cell;

		if (i && separate)
		{
			VERIFY(!page);
			page = &query->match_clauses[1].page_after;
		}
		VERIFY(page && list_length(page->order_by) == 2);
		checked_match_order(query, &query->match_clauses[separate ? i : 0], page, 0, 0, i != 0 && !separate);
		foreach(cell, page->order_by)
		{
			const GqlOrderKey *key = lfirst(cell);
			const GqlValueType *type = gql_projection_site_type(key->expr, NULL, false);
			int			pos = foreach_current_index(cell);

			VERIFY(key->descending == (pos == 0));
			VERIFY(type->family == GQL_TYPED_BOOL && type->nullable == (pos == i));
			if (pos != i)
				VERIFY(gql_unit_child_input(checked_sort_key(key)));
		}
	}
	VERIFY(!page);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* A numeric NULL result has the same value on both sides of the
 * replay boundary. Check the plan shape and declaration separately. */
PG_FUNCTION_INFO_V1(pg_gql_test_dyadic_replay);

Datum
pg_gql_test_dyadic_replay(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		replayed = PG_GETARG_BOOL(1);
	const char *expected = PG_NARGS() == 3 ? text_to_cstring(PG_GETARG_TEXT_PP(2)) : "DECIMAL(131072,0)";
	GqlQuery   *q;
	const GqlOrderKey *key;
	const GqlValueType *field;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	q = fixed_result_query("ctx25", source);
	VERIFY(list_length(q->input_page.order_by) == 1 && list_length(q->projections) == 1);
	key = linitial(q->input_page.order_by);
	VERIFY(key->sites && gql_unit_child_input(&key->sites->key));
	field = gql_closed_field_type(checked_return_row(q), "v");
	for (int i = 0; i < 2; i++)
	{
		const GqlExpr *expr = i ? linitial(q->projections) : key->expr;
		const GqlValueType *row = i ? q->sites->return_row.record : key->sites->key.record;
		const GqlValueType *type = gql_projection_site_type(expr, row, true);
		GqlNumericDescriptor numeric;

		VERIFY(expr->compound && (expr->compound->kind == GQL_SCALAR_ADD ||
								  expr->compound->kind == GQL_SCALAR_MULTIPLY));
		VERIFY((expr->compound->arithmetic_steps != NULL) == replayed);
		VERIFY(type && gql_numeric_descriptor(type, &numeric));
		VERIFY(numeric.nullable && !strcmp(numeric.preferred, expected));
		VERIFY(field && !gql_type_precedence(type, field));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* Compare each declaration to an independently parsed field. Merely
 * comparing the key and the public column misses a shared ANY fallback. */
PG_FUNCTION_INFO_V1(pg_gql_test_key_declaration);

Datum
pg_gql_test_key_declaration(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	char	   *name = text_to_cstring(PG_GETARG_TEXT_PP(2));
	GqlQuery   *q;
	const GqlOrderKey *key;
	const GqlValueType *expected;
	const GqlValueType *sort;
	const GqlValueType *result;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	q = fixed_result_query(graph, source);
	VERIFY(list_length(q->input_page.order_by) == 1);
	key = linitial(q->input_page.order_by);
	VERIFY(key->sites && gql_unit_child_input(&key->sites->key));
	/* The slice boundary controls must actually cross into replay
	 * independently in the key and the projected expression. */
	if (PG_NARGS() == 4)
	{
		bool		replayed = PG_GETARG_BOOL(3);

		VERIFY(list_length(q->projections) == 1);
		for (int i = 0; i < 2; i++)
		{
			const GqlExpr *expr = i ? linitial(q->projections) : key->expr;
			const GqlScalarExpr *slice = expr->compound;

			VERIFY(slice && (slice->kind == GQL_SCALAR_LEFT || slice->kind == GQL_SCALAR_RIGHT));
			VERIFY(slice->right && (slice->right->arithmetic_steps != NULL) == replayed);
		}
	}
	if (!strcmp(name, "IV011"))
		expected = gql_scalar_property_type();
	else if (!strcmp(name, "ANY"))
		expected = gql_value_type(GQL_TYPED_ANY, true);
	else
		expected = parsed_scalar_field(name, true);
	sort = gql_projection_site_type(key->expr, key->sites->key.record, true);
	result = gql_closed_field_type(q->sites->composite.result->element, "v");
	VERIFY(sort && !gql_type_precedence(sort, expected));
	VERIFY(result && !gql_type_precedence(result, expected));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.11 SR 3 a). Closed property types survive the JSONB carrier
 * both on an input page and when ordering by a projected alias. */
PG_FUNCTION_INFO_V1(pg_gql_test_property_sort_keys);

Datum
pg_gql_test_property_sort_keys(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	GqlQuery   *query;
	const GqlPageClause *page;
	int			keys = 0;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query("comparison_null_closed", source);
	page = &query->input_page;
	VERIFY(list_length(page->order_by) == 2);
	foreach(cell, page->order_by)
	{
		const GqlOrderKey *key = lfirst(cell);
		const GqlValueType *type = gql_projection_site_type(key->expr, NULL, false);
		const GqlValueType *out = checked_result_field(query, keys ? "s" : "b",
													  keys ? GQL_TYPED_STRING : GQL_TYPED_BOOL, true, -1);

		VERIFY(key->sites && gql_unit_child_input(&key->sites->key));
		VERIFY(key->expr->type == JSONBOID && !gql_type_precedence(type, out));
		if (keys)
			VERIFY(type->bounds.kind == GQL_BOUND_LENGTH && type->bounds.lower == 0 && type->bounds.upper == 12);
		keys++;
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §14.3 SR 3–6. Test the nested statement itself, before PostgreSQL
 * can erase projection names or discard an empty row set. */
/* §§4.8.1 and 14.3. In a fixed read the planner fuses the simple
 * and primitive wrappers. Replay their defaults from independent
 * predecessor and successor sites, including the empty result type. */
static void
check_simple_boundary(const GqlWorkingTypes *before, const GqlStatementTypes *action,
					  const GqlWorkingTypes *after)
{
	GqlStatementTypes simple = {.input = *before};
	GqlStatementTypes primitive = {0};
	GqlStatementTypes leaf = {0};

	gql_default_input(&simple, &primitive);
	gql_default_input(&primitive, &leaf);
	VERIFY(gql_same_working_sites(&leaf.input, &action->input));
	gql_default_output(&primitive, action, true);
	gql_default_output(&simple, &primitive, true);
	VERIFY(gql_same_working_sites(&simple.output, after));
	VERIFY(simple.result == action->result && gql_omitted_type(simple.result));
}

/* §4.8.1. A statement has one immediate child. Reconstruct the
 * enclosing statement from its program input and the child's outputs.
 * The caller checks publication independently of the physical row count. */
static GqlStatementTypes
check_statement_child(GqlWorkingTypes input, const GqlStatementTypes *child)
{
	GqlStatementTypes statement = {.input = input};
	GqlStatementTypes inherited = {0};

	gql_default_input(&statement, &inherited);
	VERIFY(gql_same_working_sites(&inherited.input, &child->input));
	gql_default_output(&statement, child, true);
	VERIFY(gql_same_working_sites(&statement.output, &child->output));
	VERIFY(statement.result == child->result);
	return statement;
}

/* §§9.1–2. The procedure body takes only the result of its last
 * statement. The two enclosing specifications must not expose that
 * statement's outgoing record or table. */
static void
check_procedure_output(const GqlStatementTypes *last)
{
	GqlStatementTypes body = {.result = last->result};
	GqlStatementTypes spec = {0};
	GqlStatementTypes procedure = {0};

	VERIFY(last->output.record && last->output.table && last->result);
	gql_default_output(&spec, &body, true);
	gql_default_output(&procedure, &spec, true);
	VERIFY(!spec.output.record && !spec.output.table && spec.result == last->result);
	VERIFY(!procedure.output.record && !procedure.output.table && procedure.result == last->result);
}

PG_FUNCTION_INFO_V1(pg_gql_test_statement_sites);

Datum
pg_gql_test_statement_sites(PG_FUNCTION_ARGS)
{
	GqlRootInput root = gql_root_input();
	GqlCatalogRequest catalog;
	GqlStatementTypes outer;
	GqlStatementTypes body = {0};
	GqlStatementTypes sequence = {0};
	GqlQuery   *query;
	const GqlQuerySites *sites;

	(void) fcinfo;
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	catalog = gql_parse_catalog_request("CREATE GRAPH site72 ANY DROP GRAPH site72", &root);
	/* The catalog parser already folded the linear child into
	 * the statement. Inspect its result without adding another layer. */
	outer = catalog.statement;
	VERIFY(gql_same_working_sites(&root.types, &outer.input));
	VERIFY(gql_same_working_sites(&root.types, &outer.output));
	VERIFY(outer.result && gql_omitted_type(outer.result));
	check_procedure_output(&outer);

	query = working_query("USE ctx25 MATCH (n:N) WHERE FALSE RETURN n.v AS x ORDER BY x");
	sites = query->sites;
	outer = check_statement_child(query->program_input, &sites->composite);
	VERIFY(gql_returns_working_table(&outer) && outer.output.ordered);
	check_procedure_output(&outer);
	VERIFY(outer.output.record == query->program_input.record);
	VERIFY(gql_closed_field_type(outer.result->element, "x"));
	VERIFY(!gql_closed_field_type(outer.result->element, "n"));

	/* The first simple statement uses the linear input. Its output
	 * is a new heading, not the input to the enclosing sequence. */
	gql_default_input(&sites->linear, &body);
	gql_default_input(&body, &sequence);
	VERIFY(gql_same_working_sites(&sequence.input, &sites->match.input));
	VERIFY(!gql_closed_field_type(sequence.input.table->element, "n"));
	VERIFY(gql_closed_field_type(sites->match.output.table->element, "n"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.8.1. A shared EXISTS plan still has a lexical result for each
 * occurrence. Keep the original children before CASE compaction. */
static List *
case_exists_occurrences(const GqlExpr *result)
{
	List	   *occurrences = NIL;

	for (const GqlScalarExpr *arm = result->compound; arm->kind == GQL_SCALAR_CASE; arm = arm->otherwise)
	{
		const GqlScalarExpr *test = arm->left;

		if (test->kind == GQL_SCALAR_AND)
			test = test->left;
		VERIFY(test->kind == GQL_SCALAR_REFERENCE && test->reference->kind == GQL_EXPR_EXISTS);
		occurrences = lappend(occurrences, test->reference);
		if (!arm->continues_conditional)
			break;
	}
	return occurrences;
}

PG_FUNCTION_INFO_V1(pg_gql_test_shared_exists_occurrence_sites);

Datum
pg_gql_test_shared_exists_occurrence_sites(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *mode = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		nulls = strcmp(mode, "nulls") == 0;
	bool		computed = strcmp(mode, "computed") == 0 || strcmp(mode, "choices") == 0;
	bool		computed_text = strcmp(mode, "computed_text") == 0;
	bool		stable = strcmp(mode, "stable") == 0 || nulls || computed || computed_text;
	bool		rollback = strcmp(mode, "rollback") == 0;
	bool		scale = strcmp(mode, "scale") == 0;
	GqlGraphRef working;
	GqlQuery   *query;
	GqlExpr    *result;
	List	   *occurrences;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	query = parse_test_request(source);
	result = linitial(query->projections);
	occurrences = case_exists_occurrences(result);
	VERIFY(list_length(occurrences) == 180);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(query);
	VERIFY(((GqlExpr *) linitial(occurrences))->exists_run);
	VERIFY(result->compound->continues_conditional != stable);
	foreach(cell, occurrences)
	{
		const GqlExpr *probe = lfirst(cell);
		const GqlQuerySites *sites = probe->exists_match->sites;
		int			index = foreach_current_index(cell);
		bool		odd = index % 2 != 0;
		List	   *columns;
		const GqlTypeField *first;
		const GqlTypeField *second;
		GqlNumericDescriptor numeric;

		VERIFY(sites && gql_unit_child_input(&sites->composite.input));
		VERIFY(!gql_type_precedence(sites->composite.input.record, query->sites->return_row.record));
		VERIFY(gql_linear_sites_match(sites));
		VERIFY(gql_omitted_type(sites->projection.result));
		VERIFY(gql_returns_working_table(&sites->composite));
		columns = gql_effective_columns(&sites->composite.output);
		VERIFY(list_length(columns) == 2);
		first = linitial(columns);
		second = lsecond(columns);
		VERIFY(!strcmp(first->name, odd && !nulls ? "a" : "z"));
		VERIFY(!strcmp(second->name, odd && !nulls ? "z" : "a"));
		VERIFY(second->type->family == (computed_text ? GQL_TYPED_STRING : GQL_TYPED_BOOL) &&
			   second->type->nullable == (nulls || computed));
		if (computed_text)
			VERIFY(first->type->family == GQL_TYPED_STRING && !first->type->nullable);
		else if (nulls)
			VERIFY(first->type->family == GQL_TYPED_BOOL && first->type->nullable);
		else
		{
			VERIFY(gql_numeric_descriptor(first->type, &numeric) && numeric.nullable == computed);
			VERIFY(numeric.scale == (scale && odd ? 1 : 0));
		}
		if (rollback && index == 90)
			VERIFY(!probe->exists_run_member && !probe->exists_run && probe->exists_sql);
		else if (!stable && index == 1)
			VERIFY(probe->exists_run_member && !probe->exists_sql);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* Independently plan both lexical bodies with the host dictionary,
 * then check every source occurrence, including shared members. */
PG_FUNCTION_INFO_V1(pg_gql_test_shared_bound_parameter_sites);

Datum
pg_gql_test_shared_bound_parameter_sites(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *bodies[] = {text_to_cstring(PG_GETARG_TEXT_PP(1)), text_to_cstring(PG_GETARG_TEXT_PP(2))};
	ArrayType  *parameters = PG_GETARG_ARRAYTYPE_P(3);
	bool		typed = PG_GETARG_BOOL(4);
	GqlRootInput root = gql_root_input();
	GqlGraphRef working;
	HTAB	   *dictionary;
	GqlQuery   *query;
	const List *expected[lengthof(bodies)];
	List	   *occurrences;
	ListCell   *cell;
	int			headings = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	dictionary = gql_read_bound_parameters(parameters, true);
	for (int i = 0; i < lengthof(bodies); i++)
	{
		GqlQuery   *body = gql_parse_query(bodies[i], NULL, dictionary, &root);

		VERIFY(gql_plan_query(body, &working, NULL, false, false, false, false, false, false, NULL));
		VERIFY(gql_returns_working_table(&body->sites->composite));
		expected[i] = gql_effective_columns(&body->sites->composite.output);
		VERIFY(list_length(expected[i]) == 2);
	}
	query = gql_parse_query(source, NULL, dictionary, &root);
	occurrences = case_exists_occurrences(linitial(query->projections));
	VERIFY(list_length(occurrences) == 180);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	VERIFY(((const GqlExpr *) linitial(occurrences))->exists_run);

	foreach(cell, occurrences)
	{
		const GqlExpr *probe = lfirst(cell);
		const GqlQuerySites *sites = probe->exists_match->sites;
		const List *columns;
		ListCell   *observed;
		ListCell   *control;

		if (!sites)
		{
			VERIFY(!typed);
			continue;
		}
		headings++;
		VERIFY(gql_unit_child_input(&sites->composite.input));
		VERIFY(gql_linear_sites_match(sites) && gql_returns_working_table(&sites->composite));
		columns = gql_effective_columns(&sites->composite.output);
		VERIFY(list_length(columns) == 2);
		forboth(observed, columns, control, expected[foreach_current_index(cell) % 2])
		{
			const GqlTypeField *actual = lfirst(observed);
			const GqlTypeField *reference = lfirst(control);
			const GqlValueType *type = actual->type;
			const GqlValueType *declared = reference->type;

			VERIFY(!strcmp(actual->name, reference->name));
			VERIFY(type->family == declared->family && type->nullable == declared->nullable &&
				   type->scale == declared->scale && !gql_type_precedence(type, declared));
			VERIFY(type->bounds.kind == declared->bounds.kind && type->bounds.lower == declared->bounds.lower &&
				   type->bounds.upper == declared->bounds.upper);
		}
	}
	VERIFY(headings == (typed ? list_length(occurrences) : 1));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.1, 14.4 and 14.11. Compare the lexical input and result
 * of each shared occurrence with its independently planned body. */
PG_FUNCTION_INFO_V1(pg_gql_test_shared_exists_projection_sites);

Datum
pg_gql_test_shared_exists_projection_sites(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *independent = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		nullable = PG_GETARG_BOOL(2);
	int			matches = PG_GETARG_INT32(3);
	int			expected_sites = PG_GETARG_INT32(4);
	bool		shared_record = PG_GETARG_BOOL(5);
	GqlGraphRef working;
	GqlQuery   *query;
	GqlExpr    *result;
	List	   *occurrences;
	List	   *controls;
	ListCell   *cell;
	int			present = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	query = parse_test_request(source);
	result = linitial(query->projections);
	occurrences = case_exists_occurrences(result);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	controls = case_exists_occurrences(linitial(fixed_result_query("ctx25", independent)->projections));
	VERIFY(list_length(occurrences) == 180 && list_length(controls) == 2);
	VERIFY(((const GqlExpr *) linitial(occurrences))->exists_run);
	VERIFY(((const GqlExpr *) lsecond(occurrences))->exists_run_member);
	foreach(cell, occurrences)
	{
		const GqlExpr *probe = lfirst(cell);
		const GqlExpr *control = list_nth(controls, foreach_current_index(cell) % 2);
		const GqlQuery *child = probe->exists_match;
		const GqlQuerySites *sites = child->sites;
		const GqlQuerySites *expected = control->exists_match->sites;
		const GqlExpr *projection = linitial(child->projections);
		const GqlValueType *record = gql_composite_output_record(child);
		const GqlValueType *expected_record = gql_composite_output_record(control->exists_match);
		const GqlValueType *expected_type;
		const GqlValueType *binding;

		VERIFY(expected && expected_record && !control->exists_run);
		if (!sites)
		{
			VERIFY(projection->kind == GQL_EXPR_PROPERTY);
			if (shared_record)
			{
				VERIFY(record && record == child->program_input.record);
				VERIFY(gql_unit_child_input(&child->program_input));
				VERIFY(!gql_type_precedence(record, expected_record));
			}
			else
				VERIFY(!record && !child->program_input.record);
			continue;
		}
		present++;
		VERIFY(gql_linear_sites_match(sites) && gql_linear_sites_match(expected));
		VERIFY(gql_returns_working_table(&sites->composite) && gql_returns_working_table(&expected->composite));
		VERIFY(sites->match_count == matches && expected->match_count == matches);
		VERIFY(gql_unit_child_input(&sites->composite.input));
		VERIFY(!gql_type_precedence(sites->composite.input.record, expected->composite.input.record));
		if (matches)
		{
			VERIFY(gql_omitted_type(sites->match.result) && gql_unit_child_input(&sites->match.input));
			VERIFY(!gql_type_precedence(sites->match.input.record, expected->match.input.record));
			VERIFY(!gql_type_precedence(sites->match.output.record, expected->match.output.record));
			VERIFY(!gql_type_precedence(sites->match.output.table, expected->match.output.table));
		}
		VERIFY(!gql_type_precedence(sites->projection.input.record, expected->projection.input.record));
		VERIFY(!gql_type_precedence(sites->projection.input.table, expected->projection.input.table));
		expected_type = gql_closed_field_type(expected->composite.result->element, projection->alias);
		binding = gql_closed_field_type(sites->return_row.record, projection->variable);
		VERIFY(binding && binding->nullable == nullable && expected_type);
		VERIFY(binding->family == GQL_TYPED_NODE || binding->family == GQL_TYPED_EDGE);
		if (projection->kind == GQL_EXPR_PROPERTY)
			VERIFY(matches == 0 && !gql_type_precedence(expected_type, gql_scalar_property_type()));
		else
			VERIFY(!gql_type_precedence(binding, expected_type));
		VERIFY(sites->composite.output.record == sites->composite.input.record);
		VERIFY(record == sites->composite.output.record && !gql_type_precedence(record, expected_record));
		VERIFY(!gql_type_precedence(sites->composite.result, expected->composite.result));
	}
	VERIFY(present == expected_sites);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§14.11 GR 3 b), 16.17 SR 5. Check the unit inputs and the
 * original keys, including a tail removed by physical compaction. */
static void
check_shared_unit_order(const GqlQuery *child, const GqlQuery *control, const List *written)
{
	const GqlQuerySites *sites = child->sites;
	const GqlValueType *row = checked_return_row(child);
	const GqlPageClause *page = &child->result_page;
	const GqlPageSites *order;
	ListCell   *cell;
	ListCell   *other;

	VERIFY(child->distinct == control->distinct && list_length(child->projections) == 2);
	VERIFY(gql_unit_child_input(&sites->return_row));
	VERIFY(gql_same_working_sites(&sites->projection.input, &child->program_input));
	forboth(cell, child->projections, other, control->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		const GqlExpr *independent = lfirst(other);
		const GqlExpr *value = expr;
		const GqlExpr *wanted = independent;
		GqlReturnItemSites item = gql_ungrouped_item(sites, expr);
		const GqlValueType *field = gql_closed_field_type(row, expr->alias);
		const GqlValueType *type = gql_projection_site_type(expr, item.operand->record, true);

		VERIFY(field && type && !gql_type_precedence(field, type));
		VERIFY(expr->kind == independent->kind);
		if (expr->kind == GQL_EXPR_AGGREGATE)
		{
			VERIFY(expr->aggregate == independent->aggregate);
			value = expr->operand;
			wanted = independent->operand;
			VERIFY((value == NULL) == (wanted == NULL));
			if (expr->aggregate == GQL_AGG_COUNT)
				VERIFY(field->family == GQL_TYPED_DEC && !field->nullable && !field->scale &&
					   field->bounds.kind == GQL_BOUND_SIGNED && field->bounds.upper == 64);
		}
		if (expr->kind == GQL_EXPR_AGGREGATE && expr->operand)
		{
			GqlReturnItemSites ref = gql_ungrouped_item(control->sites, independent);
			const GqlValueType *expected;

			VERIFY(independent->operand && ref.operand);
			VERIFY(item.operand == &sites->aggregate_row && gql_unit_child_input(item.operand));
			expected = gql_projection_site_type(independent->operand, ref.operand->record, false);
			type = gql_projection_site_type(expr->operand, item.operand->record, false);
			VERIFY(type && expected && !gql_type_precedence(type, expected));
		}
		if (value && value->variable)
		{
			const GqlValueType *declared = gql_closed_field_type(item.operand->record, value->variable);

			VERIFY(value->from_ambient && wanted->from_ambient && declared);
			VERIFY(wanted->variable && !strcmp(value->variable, wanted->variable));
			VERIFY(value->kind == wanted->kind && value->aggregate_binding_id == wanted->aggregate_binding_id);
			if (value->kind == GQL_EXPR_PROPERTY)
			{
				VERIFY(value->property && wanted->property && !strcmp(value->property, wanted->property));
				declared = gql_scalar_property_type();
			}
			else
				VERIFY(value->kind == GQL_EXPR_ELEMENT || value->kind == GQL_EXPR_ELEMENT_REFERENCE ||
					   value->aggregate_binding_id);
			VERIFY(!gql_type_precedence(type, declared));
			if (expr->kind == GQL_EXPR_AGGREGATE && expr->aggregate != GQL_AGG_COUNT)
				VERIFY(!gql_type_precedence(field, declared));
		}
	}
	if (!written)
		return;
	VERIFY(list_length(written) == 3 && page->order_by);
	order = check_bound_page(page, written, 2, list_length(child->program_input.record->fields), false);
	foreach(cell, written)
	{
		const GqlOrderKey *key = lfirst(cell);
		const GqlExpr *first = linitial(child->projections);
		int			index = foreach_current_index(cell);
		bool		leading = !strcmp(first->alias, ((GqlOrderKey *) linitial(written))->expr->variable);
		int			column = (leading ? index < 2 : index > 0) ? 1 : 2;
		const GqlTypeField *field = list_nth(sites->projection.output.preferred, column - 1);
		const GqlValueType *type;

		VERIFY(key->column == column && !strcmp(key->expr->variable, field->name));
		VERIFY(key->descending == (index == (leading ? 0 : 1)));
		type = gql_projection_site_type(key->expr, order->key.record, true);
		VERIFY(type && !gql_type_precedence(type, field->type));
	}
}

static GqlValueType *numeric_site_type(GqlScalarExpr *scalar, const char *expected, bool nullable);

/* Do not let two identical STRING headings hide a change in the
 * arithmetic declaration or in the scale of the unit reduction. */
static void
check_shared_null_length(const GqlQuery *child, const char *arithmetic, const char *length)
{
	const GqlExpr *item = linitial(child->projections);
	GqlScalarExpr *input;
	GqlScalarExpr *value;
	GqlScalarExpr *factor = NULL;
	bool		count = false;

	VERIFY(item->kind == GQL_EXPR_COMPOUND && item->compound);
	VERIFY(item->compound->kind == GQL_SCALAR_LEFT || item->compound->kind == GQL_SCALAR_RIGHT);
	input = value = item->compound->right;
	VERIFY(input);
	if (input->kind == GQL_SCALAR_REFERENCE)
	{
		const GqlExpr *ref = input->reference;

		VERIFY(ref && gql_is_vertical_aggregate(ref) && ref->operand);
		VERIFY(ref->operand->kind == GQL_EXPR_COMPOUND && ref->operand->compound);
		value = ref->operand->compound;
		count = ref->aggregate == GQL_AGG_COUNT;
	}
	numeric_site_type(input, length, !count);
	VERIFY(value->left && value->right);
	numeric_site_type(value, arithmetic, true);
	for (int i = 0; i < 2; i++)
	{
		GqlScalarExpr *arg = i ? value->right : value->left;
		GqlScalarExpr *primary = arg;

		while ((primary->kind == GQL_SCALAR_ADD || primary->kind == GQL_SCALAR_SUBTRACT) &&
			   !primary->right)
			primary = primary->left;
		if (primary->kind == GQL_SCALAR_NULLIF)
		{
			/* §20.7 SR 1 b). The approximate peer types the NULL
			 * in the comparison only, never the implicit ELSE. */
			VERIFY(!factor && primary->left && untyped_null_literal(primary->left));
			numeric_site_type(primary->left, "FLOAT64", true);
			factor = arg;
		}
		else if (untyped_null_literal(primary))
		{
			/* §20.21 SR 2. Neither a sign nor the outer STRING
			 * gives the NULL leaf a scale. Compare each sign with
			 * the primary without counting an unresolved type as
			 * proof of a specific numeric declaration. */
			GqlExpr		leaf = {.kind = GQL_EXPR_COMPOUND, .compound = primary};
			const GqlValueType *type = gql_projection_site_type(&leaf, NULL, true);

			VERIFY(!factor && type && type->nullable && !primary->value.comparison_null_type);
			VERIFY(type->family == GQL_TYPED_NULL || gql_is_numeric_family(type->family));
			factor = arg;
			while (arg != primary)
			{
				GqlExpr		sign = {.kind = GQL_EXPR_COMPOUND, .compound = arg};
				const GqlValueType *actual = gql_projection_site_type(&sign, NULL, true);

				VERIFY(actual && !gql_type_precedence(actual, type));
				arg = arg->left;
			}
		}
	}
	VERIFY(factor);
}

/* §§14.11 SR 11 and 20.7 SR 5. Shared items keep their declared
 * types at the lexical RETURN ordinals. */
PG_FUNCTION_INFO_V1(pg_gql_test_shared_exists_return_sites);

Datum
pg_gql_test_shared_exists_return_sites(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *independent = text_to_cstring(PG_GETARG_TEXT_PP(1));
	int			expected_sites = PG_GETARG_INT32(2);
	bool		records = PG_GETARG_BOOL(3);
	bool		mixed = PG_GETARG_BOOL(4);
	ArrayType  *arguments = PG_GETARG_ARRAYTYPE_P(5);
	int			expected_second_sites = PG_GETARG_INT32(6);
	bool		unit_inputs = PG_NARGS() > 7 && PG_GETARG_BOOL(7);
	const char *arithmetic = PG_NARGS() == 10 ? text_to_cstring(PG_GETARG_TEXT_PP(8)) : NULL;
	const char *length = PG_NARGS() == 10 ? text_to_cstring(PG_GETARG_TEXT_PP(9)) : NULL;
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQuery   *reference;
	HTAB	   *parameters;
	List	   *occurrences;
	List	   *controls;
	List	   *written = NIL;
	ListCell   *cell;
	int			present = 0;
	int			second_sites = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	parameters = gql_read_bound_parameters(arguments, true);
	query = parse_test_request_with_parameters(source, parameters);
	occurrences = case_exists_occurrences(linitial(query->projections));
	foreach(cell, occurrences)
	{
		const GqlExpr *probe = lfirst(cell);

		written = lappend(written, list_copy(probe->exists_match->result_page.order_by));
	}
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	reference = parse_test_request_with_parameters(independent, parameters);
	VERIFY(gql_plan_query(reference, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(reference);
	VERIFY(gql_returns_working_table(&reference->sites->composite));
	if (unit_inputs)
	{
		check_linear_sites(query);
		checked_return_row(query);
		checked_return_row(reference);
		VERIFY(!gql_type_precedence(query->sites->return_row.record, reference->sites->return_row.record));
	}
	controls = case_exists_occurrences(linitial(reference->projections));
	VERIFY(list_length(occurrences) == 180 && list_length(controls) == 2);
	VERIFY(((const GqlExpr *) linitial(occurrences))->exists_run);
	VERIFY(((const GqlExpr *) lsecond(occurrences))->exists_run_member);
	foreach(cell, occurrences)
	{
		int			index = foreach_current_index(cell);
		const GqlExpr *probe = lfirst(cell);
		const GqlExpr *control = list_nth(controls, index % 2);
		const GqlQuery *child = probe->exists_match;
		const GqlQuerySites *sites = child->sites;
		const GqlQuerySites *expected = control->exists_match->sites;
		const GqlValueType *record = gql_composite_output_record(child);
		const GqlValueType *wanted_record = gql_composite_output_record(control->exists_match);
		ListCell   *column;
		ListCell   *independent_column;

		VERIFY(expected && wanted_record && !control->exists_run);
		VERIFY(list_length(child->projections) == list_length(control->exists_match->projections));
		if (unit_inputs)
		{
			/* §§4.8.2, 19.4. Each standalone RETURN receives the
			 * caller's visible row and a fresh unit table. Check the
			 * independent children once, including literal controls. */
			VERIFY(sites && probe->exists_run_member == (index != 0));
			for (int i = 0; i < (index < 2 ? 2 : 1); i++)
			{
				const GqlQuery *parent = i ? reference : query;
				const GqlQuery *nested = i ? control->exists_match : child;
				const GqlQuerySites *local = nested->sites;
				const GqlWorkingTypes *input = &nested->program_input;
				const GqlValueType *output;
				ListCell   *item;

				VERIFY(gql_unit_child_input(input));
				VERIFY(input->table != parent->sites->projection.input.table);
				VERIFY(!gql_type_precedence(input->record, parent->sites->return_row.record));
				VERIFY(gql_same_working_sites(input, &local->composite.input));
				VERIFY(gql_same_working_sites(input, &local->projection.input));
				VERIFY(!local->match_count && gql_linear_sites_match(local));
				VERIFY(gql_returns_working_table(&local->composite));
				VERIFY(local->composite.output.record == input->record);
				VERIFY(gql_same_working_sites(&local->projection.output, &local->composite.output));
				output = checked_return_row(nested);
				if (arithmetic)
					check_shared_null_length(nested, arithmetic, length);
				VERIFY(list_length(nested->projections) == list_length(local->composite.output.preferred));
				forboth(item, nested->projections, column, local->composite.output.preferred)
				{
					const GqlExpr *expr = lfirst(item);
					const GqlTypeField *field = lfirst(column);

					VERIFY(expr->alias && !strcmp(expr->alias, field->name));
					VERIFY(gql_closed_field_type(output, expr->alias) == field->type);
				}
			}
			VERIFY(!gql_type_precedence(child->program_input.record, control->exists_match->program_input.record));
			VERIFY(!gql_type_precedence(child->program_input.table, control->exists_match->program_input.table));
		}
		if (index && mixed)
			VERIFY(((const GqlExpr *) linitial(child->projections))->kind == GQL_EXPR_VARIABLE ||
				   ((const GqlExpr *) lsecond(child->projections))->kind == GQL_EXPR_VARIABLE);
		if (!sites)
		{
			if (records)
			{
				VERIFY(record == child->program_input.record);
				VERIFY(gql_unit_child_input(&child->program_input));
				VERIFY(!gql_type_precedence(record, wanted_record));
			}
			else
				VERIFY(!record && !child->program_input.record);
			continue;
		}
		VERIFY(child->distinct == control->exists_match->distinct);
		if (list_nth(written, index) ||
			(list_length(child->projections) == 2 && (child->distinct || sites->aggregate_row.table)))
			check_shared_unit_order(child, control->exists_match, list_nth(written, index));
		present++;
		second_sites += index % 2;
		VERIFY(!sites->match_count && gql_linear_sites_match(sites));
		VERIFY(gql_returns_working_table(&sites->composite));
		VERIFY(!gql_type_precedence(record, wanted_record));
		VERIFY(!gql_type_precedence(sites->composite.result, expected->composite.result));
		VERIFY(list_length(sites->projection.output.preferred) == list_length(expected->projection.output.preferred));
		forboth(column, sites->projection.output.preferred, independent_column, expected->projection.output.preferred)
		{
			const GqlTypeField *actual = lfirst(column);
			const GqlTypeField *wanted = lfirst(independent_column);

			VERIFY(!strcmp(actual->name, wanted->name) && !gql_type_precedence(actual->type, wanted->type));
		}
	}
	VERIFY(present == expected_sites);
	VERIFY(expected_second_sites < 0 || second_sites == expected_second_sites);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §19.4 SR 2. Each occurrence declares the private Boolean result
 * independently, even when its predicate is shared for execution. */
PG_FUNCTION_INFO_V1(pg_gql_test_shared_filtered_exists_sites);

Datum
pg_gql_test_shared_filtered_exists_sites(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *independent = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlGraphRef working;
	GqlQuery   *query;
	List	   *occurrences;
	List	   *controls;
	List	   *children = NIL;
	List	   *predicates = NIL;
	List	   *site_list = NIL;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	query = parse_test_request(source);
	occurrences = case_exists_occurrences(linitial(query->projections));
	VERIFY(list_length(occurrences) == 180);
	foreach(cell, occurrences)
	{
		const GqlExpr *expr = lfirst(cell);
		const GqlQuery *child = expr->exists_match;
		const GqlExpr *item = linitial(child->projections);
		JsonbValue	truth;

		VERIFY(child->exists_graph_pattern && child->implicit_exists_result);
		VERIFY(child->npatterns == 1 && child->patterns[0].nedges == 0 &&
			   !child->patterns[0].nodes[0].name && child->patterns[0].nodes[0].predicate);
		VERIFY(list_length(child->projections) == 1 && item && !item->alias &&
			   item->kind == GQL_EXPR_COMPOUND && item->compound->kind == GQL_SCALAR_LITERAL &&
			   JsonbExtractScalar(&item->compound->value.literal->root, &truth) &&
			   truth.type == jbvBool && truth.val.boolean);
		VERIFY(!list_member_ptr(children, child) &&
			   !list_member_ptr(predicates, child->patterns[0].nodes[0].predicate));
		children = lappend(children, (void *) child);
		predicates = lappend(predicates, child->patterns[0].nodes[0].predicate);
	}
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	controls = case_exists_occurrences(linitial(fixed_result_query("ctx25", independent)->projections));
	VERIFY(list_length(controls) == 2 && ((const GqlExpr *) linitial(occurrences))->exists_run);
	foreach(cell, occurrences)
	{
		int			index = foreach_current_index(cell);
		const GqlExpr *expr = lfirst(cell);
		const GqlExpr *control = list_nth(controls, index % 2);
		const GqlQuery *child = expr->exists_match;
		const GqlQuerySites *sites = child->sites;
		const GqlQuerySites *expected = control->exists_match->sites;
		const GqlTypeField *field;

		VERIFY(expected && !control->exists_run && expr->exists_run_member == (index != 0));
		if (index != 0)
			VERIFY(child->patterns[0].nodes[0].predicate == list_nth(predicates, index));
		VERIFY(sites && !list_member_ptr(site_list, sites));
		site_list = lappend(site_list, (void *) sites);
		VERIFY(gql_unit_child_input(&sites->composite.input) &&
			   !sites->composite.input.record->fields && !sites->composite.input.table->element->fields);
		VERIFY(sites->match_count == 1 && gql_omitted_type(sites->match.result));
		VERIFY(gql_linear_sites_match(sites) && gql_returns_working_table(&sites->composite));
		VERIFY(!gql_type_precedence(sites->match.input.record, expected->match.input.record) &&
			   !gql_type_precedence(sites->match.input.table, expected->match.input.table) &&
			   !gql_type_precedence(sites->match.output.record, expected->match.output.record) &&
			   !gql_type_precedence(sites->match.output.table, expected->match.output.table));
		VERIFY(!gql_type_precedence(sites->primitive.input.record, expected->primitive.input.record) &&
			   !gql_type_precedence(sites->primitive.input.table, expected->primitive.input.table) &&
			   !gql_type_precedence(sites->primitive.output.table, expected->primitive.output.table));
		VERIFY(gql_omitted_type(sites->projection.result) &&
			   !gql_type_precedence(sites->composite.result, expected->composite.result));
		VERIFY(list_length(sites->composite.output.preferred) == 1);
		field = linitial(sites->composite.output.preferred);
		VERIFY(!gql_visible_binding_name(field->name) &&
			   field->type->family == GQL_TYPED_BOOL && !field->type->nullable);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§19.4 SR 2–3 and 21.3 SR 23. Compare each lexical occurrence
 * with an independent child, including aliases of written BOOL projections. */
PG_FUNCTION_INFO_V1(pg_gql_test_shared_exists_shorthand_sites);

Datum
pg_gql_test_shared_exists_shorthand_sites(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *independent = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		graph_pattern = PG_GETARG_BOOL(2);
	bool		stable = PG_GETARG_BOOL(3);
	bool		first_nullable = PG_NARGS() > 4 && PG_GETARG_BOOL(4);
	bool		second_nullable = PG_NARGS() > 5 && PG_GETARG_BOOL(5);
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQuery   *reference;
	HTAB	   *parameters;
	GqlExpr    *result;
	List	   *occurrences;
	List	   *controls;
	List	   *results = NIL;
	const char *previous = NULL;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	/* Use the same empty request dictionary for both plans. Otherwise a
	 * session value is parsed as a parameter without a JSON input. */
	parameters = gql_read_bound_parameters(construct_empty_array(gql_type_oid("parameter")), true);
	query = parse_test_request_with_parameters(source, parameters);
	result = linitial(query->projections);
	occurrences = case_exists_occurrences(result);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	reference = parse_test_request_with_parameters(independent, parameters);
	VERIFY(gql_plan_query(reference, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(reference);
	VERIFY(gql_returns_working_table(&reference->sites->composite));
	controls = case_exists_occurrences(linitial(reference->projections));
	VERIFY(list_length(occurrences) == 180 && list_length(controls) == 2);
	VERIFY(((const GqlExpr *) linitial(occurrences))->exists_run);
	VERIFY(result->compound->continues_conditional != stable);
	foreach(cell, occurrences)
	{
		int			index = foreach_current_index(cell);
		const GqlExpr *probe = lfirst(cell);
		const GqlExpr *control = list_nth(controls, index % 2);
		const GqlQuery *child = probe->exists_match;
		const GqlQuerySites *sites = child->sites;
		const GqlQuerySites *expected = control->exists_match->sites;
		const GqlTypeField *field;
		const List *columns;
		bool		nullable = index % 2 ? second_nullable : first_nullable;

		VERIFY(child->exists_graph_pattern == graph_pattern && expected && !control->exists_run);
		VERIFY(sites && gql_unit_child_input(&sites->match.input));
		VERIFY(child->implicit_exists_result == control->exists_match->implicit_exists_result);
		VERIFY(child->procedure_start && (!previous || child->procedure_start > previous));
		previous = child->procedure_start;
		VERIFY(sites->match_count == 1 && gql_omitted_type(sites->match.result));
		VERIFY(gql_linear_sites_match(sites) && gql_returns_working_table(&sites->composite));
		VERIFY(!gql_type_precedence(sites->match.output.record, expected->match.output.record));
		VERIFY(!gql_type_precedence(sites->match.output.table, expected->match.output.table));
		VERIFY(!gql_type_precedence(sites->projection.input.record, expected->projection.input.record));
		VERIFY(!gql_type_precedence(sites->projection.input.table, expected->projection.input.table));
		VERIFY(sites->composite.output.record == sites->composite.input.record);
		VERIFY(!gql_type_precedence(sites->composite.output.record, expected->composite.output.record));
		VERIFY(!gql_type_precedence(sites->composite.result, expected->composite.result));
		/* The record is canonical. Check written order in the preferred list. */
		columns = sites->projection.output.preferred;
		VERIFY(list_length(columns) == list_length(sites->composite.result->element->fields));
		VERIFY(list_length(columns) == (child->implicit_exists_result ? 1 : list_length(child->projections)));
		VERIFY(columns && list_length(columns) == list_length(expected->projection.output.preferred));
		field = linitial(columns);
		VERIFY(field->type->family == GQL_TYPED_BOOL && field->type->nullable == nullable);
		VERIFY(!list_member_ptr(results, sites->composite.result));
		results = lappend(results, (void *) sites->composite.result);
		if (child->implicit_exists_result)
		{
			VERIFY(!gql_visible_binding_name(field->name));
			VERIFY(!gql_closed_field_type(sites->composite.input.record, field->name));
			VERIFY(!gql_closed_field_type(query->sites->composite.output.table->element, field->name));
		}
		else
		{
			ListCell   *column;
			ListCell   *projection;
			ListCell   *independent_column;

			forthree(column, columns, projection, child->projections,
					 independent_column, expected->projection.output.preferred)
			{
				const GqlExpr *item = lfirst(projection);
				const GqlTypeField *ref = lfirst(independent_column);

				field = lfirst(column);
				VERIFY(!strcmp(field->name, ref->name) && !gql_type_precedence(field->type, ref->type));
				VERIFY(field->type->family == GQL_TYPED_BOOL);
				VERIFY(item->alias && gql_visible_binding_name(field->name) && !strcmp(field->name, item->alias));
			}
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}


/* §14.11 SR 11. Every lexical star has the heading of its own
 * matched table, even when two bindings exchange their names. */
PG_FUNCTION_INFO_V1(pg_gql_test_shared_exists_star_sites);

Datum
pg_gql_test_shared_exists_star_sites(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *independent = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		correlated = PG_GETARG_BOOL(2);
	GqlGraphRef working;
	GqlQuery   *query;
	List	   *occurrences;
	List	   *controls;
	ListCell   *cell;
	int			present = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	query = parse_test_request(source);
	occurrences = case_exists_occurrences(linitial(query->projections));
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	controls = case_exists_occurrences(linitial(fixed_result_query("ctx25", independent)->projections));
	VERIFY(list_length(occurrences) == 180 && list_length(controls) == 2);
	VERIFY(((const GqlExpr *) linitial(occurrences))->exists_run);
	VERIFY(((const GqlExpr *) lsecond(occurrences))->exists_run_member);
	foreach(cell, occurrences)
	{
		int			index = foreach_current_index(cell);
		const GqlExpr *probe = lfirst(cell);
		const GqlExpr *control = list_nth(controls, index % 2);
		const GqlQuery *child = probe->exists_match;
		const GqlQuerySites *sites = child->sites;
		const GqlQuerySites *expected = control->exists_match->sites;
		const GqlValueType *row;
		ListCell   *actual;
		ListCell   *declared;

		VERIFY(expected && !control->exists_run && child->return_star_position);
		if (index)
			VERIFY(!child->projections);
		if (!sites)
			continue;
		present++;
		VERIFY(sites->match_count == 1 && gql_linear_sites_match(sites));
		VERIFY(gql_returns_working_table(&sites->composite));
		VERIFY(sites->composite.result == sites->projection.input.table);
		VERIFY(!gql_type_precedence(sites->projection.input.record, expected->projection.input.record));
		VERIFY(!gql_type_precedence(gql_composite_output_record(child), gql_composite_output_record(control->exists_match)));
		VERIFY(!gql_type_precedence(sites->composite.result, expected->composite.result));
		row = sites->composite.result->element;
		VERIFY(!gql_closed_field_type(row, "host"));
		VERIFY(list_length(row->fields) == (correlated ? 2 : 3));
		VERIFY(list_length(sites->projection.output.preferred) == list_length(expected->projection.output.preferred));
		forboth(actual, sites->projection.output.preferred, declared, expected->projection.output.preferred)
		{
			const GqlTypeField *field = lfirst(actual);
			const GqlTypeField *wanted = lfirst(declared);

			VERIFY(!strcmp(field->name, wanted->name) && !gql_type_precedence(field->type, wanted->type));
		}
	}
	VERIFY(present == (correlated ? 180 : 1));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.1 SR 1. Null values and zero-element constructors have
 * declared value types alongside the omitted statement result. */
PG_FUNCTION_INFO_V1(pg_gql_test_value_expression_types);

Datum
pg_gql_test_value_expression_types(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *query;
	GqlQuery   *child;
	const GqlExpr *minimum;
	const GqlValueType *list;
	const GqlValueType *record;
	const GqlValueType *table;
	const GqlValueType *item;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = working_query("RETURN NULL AS plain, CAST(NULL AS STRING) AS typed_v, "
						  "CASE WHEN TRUE THEN NULL ELSE FALSE END AS branch, "
						  "(NULL = TRUE) AS compared");
	checked_result_field(query, "plain", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "typed_v", GQL_TYPED_STRING, true, -1);
	checked_result_field(query, "branch", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "compared", GQL_TYPED_BOOL, true, -1);
	VERIFY(gql_omitted_type(query->sites->projection.result));
	VERIFY(gql_material_row(query->sites->projection.input.table->element));
	VERIFY(query->sites->projection.input.table->element->fields == NIL);
	VERIFY(!gql_omitted_type(query->sites->composite.result));
	VERIFY(!gql_omitted_type(query->sites->projection.input.table));

	query = working_query("RETURN RECORD {} AS rec, [] AS xs, "
						  "TABLE { RETURN NULL AS item } AS obj");
	record = checked_result_field(query, "rec", GQL_TYPED_RECORD, false, -1);
	list = checked_result_field(query, "xs", GQL_TYPED_LIST, false, -1);
	table = checked_result_field(query, "obj", GQL_TYPED_TABLE, false, -1);
	VERIFY(gql_material_row(record) && record->fields == NIL);
	VERIFY(list->max_items == 0 && gql_omitted_type(list->element) && !gql_omitted_type(list));
	VERIFY(!table->open && gql_material_row(table->element) && !gql_omitted_type(table));
	item = gql_closed_field_type(table->element, "item");
	VERIFY(item && item->family == GQL_TYPED_BOOL && item->nullable);

	query = working_query("USE ctx25 MATCH (n:N) WHERE FALSE RETURN NULL AS absent, "
						  "CASE WHEN FALSE THEN NULL WHEN TRUE THEN FALSE END AS branch");
	checked_result_field(query, "absent", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "branch", GQL_TYPED_BOOL, true, -1);
	VERIFY(gql_omitted_type(query->sites->projection.result));
	VERIFY(!gql_omitted_type(query->sites->composite.result));

	query = fixed_result_query("ctx25", "MATCH (:Missing) RETURN "
							   "COALESCE(NULL, UNKNOWN, FALSE, TRUE) AS chosen,"
							   "COALESCE(NULL, UNKNOWN, NULL) AS absent,"
							   "COALESCE(TRUE,UNKNOWN) AS abbreviated,"
							   "CASE WHEN TRUE IS NOT NULL THEN TRUE ELSE UNKNOWN END AS expanded,"
							   "COALESCE(TRUE,FALSE) AS both_material,"
							   "COALESCE(NULL,TRUE) AS contextual_null");
	checked_result_field(query, "chosen", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "absent", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "abbreviated", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "expanded", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "both_material", GQL_TYPED_BOOL, false, -1);
	checked_result_field(query, "contextual_null", GQL_TYPED_BOOL, true, -1);

	{
		const char *projection = "RETURN TRUE AS b, 'hi' AS s, 1e0 AS f";
		GqlQuery   *unit = working_query(projection);
		GqlQuery   *empty = fixed_result_query("ctx25", psprintf("MATCH (:Missing) %s", projection));
		GqlQuery   *populated = fixed_result_query("ctx25", psprintf("MATCH (n:N) %s", projection));
		const char *names[] = {"b", "s", "f"};
		uint32		families[] = {GQL_TYPED_BOOL, GQL_TYPED_STRING, GQL_TYPED_FLOAT};
		int			scales[] = {-1, -1, 10};

		for (int i = 0; i < lengthof(names); i++)
		{
			const GqlValueType *base = checked_result_field(unit, names[i], families[i], false, scales[i]);
			const GqlValueType *zero = checked_result_field(empty, names[i], families[i], false, scales[i]);
			const GqlValueType *many = checked_result_field(populated, names[i], families[i], false, scales[i]);

			VERIFY(!gql_type_precedence(base, zero) && !gql_type_precedence(base, many));
		}
	}

	/* The result of MATCH is omitted, even when its table contains
	 * material empty records. Inspect both the empty and populated plan. */
	for (int i = 0; i < 2; i++)
	{
		const GqlValueType *direct;
		const GqlValueType *reduced;

		query = fixed_result_query("ctx25", psprintf("MATCH (:%s) RETURN "
									   "CASE WHEN TRUE THEN TRUE END AS direct_value, "
									   "MIN(CASE WHEN TRUE THEN TRUE END) AS aggregate_value, "
									   "CASE WHEN FALSE THEN TRUE END AS absent", i ? "N" : "Missing"));
		VERIFY(query->sites && query->sites->match_count == 1);
		VERIFY(gql_omitted_type(gql_match_result_at(query->sites, 0)));
		VERIFY(gql_omitted_type(query->sites->projection.result));
		VERIFY(query->sites->projection.input.table);
		record = query->sites->projection.input.table->element;
		VERIFY(gql_material_row(record) && record->fields == NIL);
		VERIFY(list_length(query->projections) == 3);
		minimum = lsecond(query->projections);
		VERIFY(gql_is_vertical_aggregate(minimum) && minimum->aggregate == GQL_AGG_MIN);
		VERIFY(minimum->operand && minimum->operand->kind == GQL_EXPR_COMPOUND);
		VERIFY(minimum->operand->compound && minimum->operand->compound->kind == GQL_SCALAR_CASE);
		VERIFY(minimum->operand->type == BOOLOID ||
			   gql_compatible_request_projection_type(minimum->operand) == BOOLOID);
		direct = checked_result_field(query, "direct_value", GQL_TYPED_BOOL, true, -1);
		reduced = checked_result_field(query, "aggregate_value", GQL_TYPED_BOOL, true, -1);
		VERIFY(!gql_type_precedence(direct, reduced));
		checked_result_field(query, "absent", GQL_TYPED_BOOL, true, -1);
	}

	/* §§4.8.1 and 20.9. The defaulted aggregate operand and the
	 * nullable child column survive a null-complemented MATCH. */
	query = fixed_result_query("ctx25", "MATCH (n:N) RETURN EXISTS { "
							   "OPTIONAL MATCH (n)-[:Missing]->(m:N) RETURN MIN(NULL) AS c } AS hit");
	child = checked_exists_child(query);
	minimum = linitial(child->projections);
	VERIFY(gql_is_vertical_aggregate(minimum) && minimum->aggregate == GQL_AGG_MIN);
	VERIFY(minimum->operand && minimum->operand->kind == GQL_EXPR_COMPOUND);
	VERIFY(minimum->operand->compound->kind == GQL_SCALAR_LITERAL);
	VERIFY(minimum->operand->compound->default_null_type);
	checked_result_field(child, "c", GQL_TYPED_BOOL, true, -1);
	checked_result_field(query, "hit", GQL_TYPED_BOOL, false, -1);
	check_inherited_expression_descriptors();
	check_source_expression_descriptors();
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.1 SR 1. Compare a value used inside MIN with the same expression
 * projected directly, and distinguish both from omitted statement results. */
PG_FUNCTION_INFO_V1(pg_gql_test_fixed_operand_value_type);

Datum
pg_gql_test_fixed_operand_value_type(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		optional = PG_GETARG_BOOL(2);
	GqlGraphRef working;
	GqlQuery   *query;
	const GqlQuerySites *sites;
	const GqlExpr *minimum;
	const GqlExpr *operand;
	const GqlScalarExpr *test;
	const GqlValueType *node;
	const GqlValueType *bound;
	const GqlValueType *direct;
	const GqlValueType *reduced;
	GqlReturnItemSites item;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	query = parse_test_request(source);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	sites = query->sites;
	VERIFY(sites && gql_returns_working_table(&sites->composite));
	VERIFY(gql_omitted_type(sites->projection.result));
	VERIFY(sites->match_count == (optional ? 2 : 1));
	for (int i = 0; i < sites->match_count; i++)
		VERIFY(gql_omitted_type(gql_match_result_at(sites, i)));

	VERIFY(list_length(query->projections) == 3);
	minimum = lthird(query->projections);
	VERIFY(gql_is_vertical_aggregate(minimum) && minimum->aggregate == GQL_AGG_MIN);
	operand = minimum->operand;
	VERIFY(operand && operand->kind == GQL_EXPR_COMPOUND);
	VERIFY(operand->compound && operand->compound->kind == GQL_SCALAR_CASE);
	VERIFY(operand->type == BOOLOID || gql_compatible_request_projection_type(operand) == BOOLOID);
	test = operand->compound->left;
	if (test && test->kind == GQL_SCALAR_NOT)
		test = test->left;
	VERIFY(test && test->kind == GQL_SCALAR_IS_TEST);
	VERIFY(test->left && test->left->kind == GQL_SCALAR_REFERENCE && test->left->reference);

	item = gql_ungrouped_item(sites, minimum);
	VERIFY(item.operand == &sites->aggregate_row);
	node = gql_closed_field_type(item.operand->record, test->left->reference->variable);
	VERIFY(node && !gql_omitted_type(node));
	bound = checked_result_field(query, "bound_node", GQL_TYPED_NODE, optional, -1);
	direct = checked_result_field(query, "direct_value", GQL_TYPED_BOOL, true, -1);
	reduced = checked_result_field(query, "aggregate_value", GQL_TYPED_BOOL, true, -1);
	VERIFY(!gql_type_precedence(node, bound));
	VERIFY(!gql_type_precedence(direct, reduced));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.1 and 20.1. Replay the unary defaults fused by the planner.
 * The leaf descriptor comes from the actual key or RETURN expression.
 * Only a key starts with the amended record containing n and e. */
static void
check_value_defaults(const GqlWorkingTypes *input, GqlValueType *type,
					 uint32 family, bool nullable, int scale, const char *binding)
{
	GqlStatementTypes value = {.input = *input};
	GqlStatementTypes common = {0};
	GqlStatementTypes branch = {0};

	VERIFY(type && type->family == family && type->nullable == nullable);
	gql_default_input(&value, &common);
	gql_default_input(&common, &branch);
	VERIFY(gql_same_working_sites(&branch.input, input));
	if (family == GQL_TYPED_DEC)
	{
		GqlNumericDescriptor d;

		VERIFY(gql_numeric_descriptor(type, &d));
		VERIFY(d.radix == 10 && d.scale == scale && d.precision == 131072 + scale);
		branch.result = type;
	}
	else if (family == GQL_TYPED_STRING)
	{
		GqlSimpleDescriptor d;

		VERIFY(gql_simple_descriptor(type, &d) && d.minimum == 0 && d.maximum == 131072);
		branch.result = type;
	}
	else
	{
		GqlStatementTypes element = {0};
		GqlStatementTypes primary = {0};

		VERIFY(family == GQL_TYPED_NODE || family == GQL_TYPED_EDGE);
		gql_default_input(&branch, &element);
		gql_default_input(&element, &primary);
		VERIFY(gql_same_working_sites(&primary.input, input));
		if (binding)
		{
			GqlStatementTypes bare = {0};
			GqlStatementTypes ref = {0};

			/* §20.12 SR 7–9. The binding supplies an explicit result. */
			gql_default_input(&primary, &bare);
			gql_default_input(&bare, &ref);
			VERIFY(gql_same_working_sites(&ref.input, input));
			ref.result = gql_closed_field_type(ref.input.record, binding);
			VERIFY(ref.result && !gql_type_precedence(type, ref.result));
			gql_default_output(&bare, &ref, true);
			gql_default_output(&primary, &bare, true);
		}
		else
			primary.result = type;
		gql_default_output(&element, &primary, true);
		gql_default_output(&branch, &element, true);
	}
	gql_default_output(&common, &branch, true);
	gql_default_output(&value, &common, true);
	VERIFY(!value.output.record && !value.output.table);
	VERIFY(value.result && !gql_omitted_type(value.result) && !gql_type_precedence(type, value.result));
}

PG_FUNCTION_INFO_V1(pg_gql_test_common_value_sites);

Datum
pg_gql_test_common_value_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const names[] = {"i", "d", "s", "t", "n", "e"};
	static const uint32 families[] = {GQL_TYPED_DEC, GQL_TYPED_DEC, GQL_TYPED_STRING,
		GQL_TYPED_STRING, GQL_TYPED_NODE, GQL_TYPED_EDGE};
	static const char *const roots[] = {
		"MATCH (:SiteNode)", "MATCH (:SiteAbsent)",
		"MATCH (n:SiteNode)-[e:SiteEdge]->()", "MATCH (n:SiteAbsent)-[e:SiteEdge]->()",
		"OPTIONAL MATCH (n:SiteNode)-[e:SiteEdge]->()", "OPTIONAL MATCH (n:SiteAbsent)-[e:SiteEdge]->()"
	};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(roots); i++)
	{
		bool		named = i >= 2;
		const char *refs = named ? ",n,e" : "";
		char	   *source = psprintf("%s ORDER BY 1,CASE WHEN TRUE THEN 1 ELSE 1/1 END,'x',COALESCE('x',NULL)%s "
									  "RETURN 1 AS i,CASE WHEN TRUE THEN 1 ELSE 1/1 END AS d,'x' AS s,COALESCE('x',NULL) AS t%s",
									  roots[i], refs, refs);
		GqlQuery   *q = fixed_result_query("ctx25", source);
		const GqlPageClause *page = &q->input_page;
		const GqlPageSites *site;
		ListCell   *key;

		checked_return_row(q);
		VERIFY(list_length(page->order_by) == (named ? 6 : 4));
		VERIFY(list_length(q->projections) == list_length(page->order_by));
		site = check_bound_page(page, page->order_by, named ? 2 : 0, 0, false);
		foreach(key, page->order_by)
		{
			const GqlOrderKey *order = lfirst(key);
			const GqlExpr *expr = list_nth(q->projections, foreach_current_index(key));
			GqlReturnItemSites item = gql_ungrouped_item(q->sites, expr);
			int			j = foreach_current_index(key);
			bool		nullable = j >= 4 ? i >= 4 : (j == 1 || j == 3);
			int			scale = j == 0 ? 0 : j == 1 ? 1000 : -1;
			const GqlValueType *out = checked_result_field(q, names[j], families[j], nullable, scale);
			GqlValueType *sort = gql_projection_site_type(order->expr, site->key.record, true);
			GqlValueType *projected = gql_projection_site_type(expr, item.row->record, true);

			VERIFY(item.declared->ordered && !item.declared->record->fields);
			VERIFY(item.declared->table == site->input.table);
			VERIFY(!gql_type_precedence(item.row->record, site->key.record));
			check_value_defaults(&site->key, sort, families[j], nullable, scale, j >= 4 ? names[j] : NULL);
			check_value_defaults(item.declared, projected, families[j], nullable, scale, NULL);
			VERIFY(!gql_type_precedence(out, projected) && !gql_type_precedence(out, sort));
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.23. Re-query each operand of a short, uncompressed expression.
 * The plan retains the scalar tree but fuses the unary grammar wrappers. */
static GqlValueType *
checked_string_operand(GqlScalarExpr *scalar, bool nullable)
{
	GqlExpr		expr = {.kind = GQL_EXPR_COMPOUND, .compound = scalar};
	GqlValueType *type = gql_projection_site_type(&expr, NULL, false);
	GqlSimpleDescriptor bounds;

	VERIFY(type && type->family == GQL_TYPED_STRING && type->nullable == nullable);
	VERIFY(gql_simple_descriptor(type, &bounds) && bounds.minimum == 0 && bounds.maximum == 131072);
	return type;
}

/* §§4.8.1 and 20.24. Check the two children independently. A NULL
 * string result alone cannot distinguish INT32 from an untyped length. */
static void
check_slice_sites(const char *source, const char *expected, bool named)
{
	GqlQuery   *q;
	const GqlPageSites *site;
	GqlReturnItemSites projection;
	const GqlExpr *item;
	const GqlValueType *field;

	q = fixed_result_query("ctx25", source);
	VERIFY(list_length(q->input_page.order_by) == 1 && list_length(q->projections) == 1);
	site = check_bound_page(&q->input_page, q->input_page.order_by, named, 0, false);
	item = linitial(q->projections);
	projection = gql_ungrouped_item(q->sites, item);
	field = gql_closed_field_type(checked_return_row(q), "v");
	VERIFY(field && projection.declared->ordered && projection.declared->table == site->input.table);
	VERIFY(gql_unit_child_input(&site->key));
	for (int i = 0; i < 2; i++)
	{
		const GqlExpr *expr = i ? item : ((GqlOrderKey *) linitial(q->input_page.order_by))->expr;
		const GqlScalarExpr *slice = expr->compound;
		const GqlWorkingTypes *row = i ? projection.row : &site->key;
		const GqlValueType *actual = gql_projection_site_type(expr, row->record, true);
		GqlStatementTypes function = {.input = i ? *projection.declared : site->key};
		GqlStatementTypes substring = {0};
		GqlStatementTypes string = {0};
		GqlStatementTypes length = {0};
		GqlStatementTypes number = {0};
		GqlExpr		child = {.kind = GQL_EXPR_COMPOUND};
		GqlNumericDescriptor numeric;

		VERIFY(slice && (slice->kind == GQL_SCALAR_LEFT || slice->kind == GQL_SCALAR_RIGHT));
		VERIFY(slice->left && slice->right);
		gql_default_input(&function, &substring);
		gql_default_input(&substring, &string);
		gql_default_input(&substring, &length);
		gql_default_input(&length, &number);
		VERIFY(gql_same_working_sites(&function.input, &substring.input));
		VERIFY(gql_same_working_sites(&function.input, &string.input));
		VERIFY(gql_same_working_sites(&function.input, &length.input));
		VERIFY(gql_same_working_sites(&function.input, &number.input));
		child.compound = slice->right;
		number.result = gql_projection_site_type(&child, NULL, false);
		VERIFY(number.result && gql_numeric_descriptor(number.result, &numeric));
		VERIFY(numeric.nullable && !strcmp(numeric.preferred, expected));
		gql_default_output(&length, &number, true);
		VERIFY(length.result == number.result && !length.output.record && !length.output.table);
		/* SR 1 explicitly determines the substring result. Use a
		 * nullable source so GR 1 c cannot obscure the comparison. */
		string.result = checked_string_operand(slice->left, true);
		substring.result = checked_string_operand(expr->compound, true);
		VERIFY(!gql_type_precedence(string.result, substring.result));
		gql_default_output(&function, &substring, true);
		VERIFY(function.result == substring.result && !function.output.record && !function.output.table);
		VERIFY(actual && !gql_type_precedence(actual, function.result));
		VERIFY(!gql_type_precedence(actual, field));
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_slice_context);

Datum
pg_gql_test_slice_context(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const roots[] = {":SliceRow", ":SliceEmpty", "n:SliceRow", "n:SliceEmpty"};
	static const struct
	{
		const char *length;
		const char *expected;
	} cases[] = {
		{"NULLIF(1,1)", "DECIMAL(131072,0)"},
		{"CHAR_LENGTH(NULL)", "INT32"},
		{"+NULL+1", "DECIMAL(131072,0)"},
		{"1 + -NULL", "DECIMAL(131072,0)"},
		{"CASE WHEN TRUE THEN NULL ELSE 1 END", "DECIMAL(131072,0)"},
		{"+CAST(NULL AS INT32)", "INT32"}
	};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(roots); i++)
		for (int j = 0; j < lengthof(cases); j++)
			for (int k = 0; k < 2; k++)
			{
				char	   *expr = psprintf("%s(NULLIF('ab','cd'),%s)", k ? "RIGHT" : "LEFT", cases[j].length);
				char	   *source = psprintf("MATCH (%s) ORDER BY %s RETURN %s AS v", roots[i], expr, expr);

				check_slice_sites(source, cases[j].expected, roots[i][0] == 'n');
			}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.1, 20.21 and 20.22. The scalar planner retains operators
 * but fuses grammar wrappers. Reconstruct the defaults between them
 * and check each retained operand against an independent declaration. */
static void
numeric_child(GqlStatementTypes *parent, GqlStatementTypes *child)
{
	gql_default_input(parent, child);
	VERIFY(gql_same_working_sites(&parent->input, &child->input));
}

static GqlValueType *test_scalar_property_domain(const char *name);

/* §20.21 SR 2. Inspect the scalar where it occurs. Constructing a
 * projection can add type information unavailable to its parent. */
static void
check_factor_type(const GqlScalarExpr *factor, const GqlValueType *peer)
{
	const GqlValueType *actual = gql_scalar_site_type(factor);

	VERIFY(actual && peer && !gql_type_precedence(actual, peer));
	VERIFY(actual->nullable == peer->nullable);
	VERIFY(actual->deferred_exact_scale == peer->deferred_exact_scale);
	VERIFY(actual->deferred_scale_limit == peer->deferred_scale_limit);
}

static GqlValueType *
numeric_site_type(GqlScalarExpr *scalar, const char *expected, bool nullable)
{
	GqlExpr		child = {.kind = GQL_EXPR_COMPOUND, .compound = scalar};
	GqlValueType *type = gql_projection_site_type(&child, NULL, false);
	GqlNumericDescriptor d;

	if (type && type->family == GQL_TYPED_ANY)
	{
		GqlValueType *domain = test_scalar_property_domain(expected);

		VERIFY(domain && type->nullable == nullable && !type->deferred_exact_scale &&
			   !gql_type_precedence(type, domain));
		return type;
	}
	VERIFY(type && gql_numeric_descriptor(type, &d));
	VERIFY(d.nullable == nullable && !strcmp(d.preferred, expected));
	return type;
}

static void
check_numeric_factor(GqlStatementTypes *term, GqlScalarExpr *scalar, const char *expected,
					 bool nullable, bool length)
{
	GqlStatementTypes factor = {0};
	GqlStatementTypes primary = {0};
	GqlStatementTypes child = {0};

	numeric_child(term, &factor);
	numeric_child(&factor, &primary);
	numeric_child(&primary, &child);
	factor.result = numeric_site_type(scalar, expected, nullable);
	if (length)
	{
		GqlStatementTypes size = {0};
		GqlStatementTypes character = {0};
		GqlStatementTypes string = {0};

		VERIFY(!scalar->right && scalar->left && scalar->left->kind == GQL_SCALAR_CHAR_LENGTH);
		numeric_child(&child, &size);
		numeric_child(&size, &character);
		numeric_child(&character, &string);
		string.result = checked_string_operand(scalar->left->left, false);
		/* ID068 determines the length, independently of the string. */
		size.result = numeric_site_type(scalar->left, "INT32", true);
		gql_default_output(&child, &size, true);
		VERIFY(child.result == size.result && !child.output.record && !child.output.table);
	}
	else
		child.result = numeric_site_type(scalar, expected, nullable);
	gql_default_output(&primary, &child, true);
	VERIFY(primary.result == child.result && !primary.output.record && !primary.output.table);
	VERIFY(!gql_type_precedence(factor.result, primary.result));
}

/* §20.21 SR 2. Inspect the actual primary under every sign, without
 * inheriting a cached type or a SQL carrier from its parent. Compare
 * the key and RETURN independently to the unsigned second column.
 * For NEXT also check the source declaration before applying signs. */
PG_FUNCTION_INFO_V1(pg_gql_test_signed_factor);

Datum
pg_gql_test_signed_factor(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		nullable = PG_GETARG_BOOL(2);
	bool		open = PG_GETARG_BOOL(3);
	int			signs = PG_GETARG_INT32(4);
	int			integer_precision = !strcmp(expected, "INT32") ? 31 : !strcmp(expected, "INT64") ? 63 : 0;
	GqlQuery   *q;
	const GqlOrderKey *key = NULL;
	GqlValueType *field;
	GqlValueType *primary;
	GqlNumericDescriptor numeric;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	q = fixed_result_query("ctx25", source);
	VERIFY(list_length(q->projections) == 2);
	field = gql_closed_field_type(checked_return_row(q), "v");
	primary = gql_closed_field_type(checked_return_row(q), "u");
	VERIFY(field && primary && !gql_type_precedence(field, primary));
	VERIFY(field->nullable == nullable);
	if (integer_precision)
	{
		check_integer_site(field, expected, integer_precision, nullable);
		check_integer_site(primary, expected, integer_precision, nullable);
	}
	if (q->next_input)
	{
		const GqlValueType *input;

		VERIFY(q->select_input && q->select_input->sites && !q->input_page.order_by);
		if (integer_precision)
		{
			input = checked_result_field(q->select_input, "x", GQL_TYPED_DEC, nullable, 0);
			check_integer_site(input, expected, integer_precision, nullable);
		}
		else
			input = checked_result_field(q->select_input, "x", GQL_TYPED_ANY, nullable, -1);
		VERIFY(!gql_type_precedence(input, primary));
	}
	else
	{
		VERIFY(list_length(q->input_page.order_by) == 1);
		key = linitial(q->input_page.order_by);
		VERIFY(key->sites && gql_unit_child_input(&key->sites->key));
	}
	if (open)
	{
		GqlValueType *approx = gql_type_component(field, GQL_TYPED_FLOAT);
		const char *separator = strchr(expected, '|');

		VERIFY(field->family == GQL_TYPED_ANY && !field->open);
		VERIFY(list_length(field->members) == (separator ? 3 : 2));
		VERIFY(approx && gql_numeric_descriptor(approx, &numeric));
		VERIFY(numeric.radix == 2 && numeric.precision == 52);
		if (separator)
		{
			ListCell   *cell;
			bool		first = false;
			bool		second = false;

			foreach(cell, field->members)
			{
				const GqlValueType *member = lfirst(cell);

				if (member == approx)
					continue;
				VERIFY(gql_numeric_descriptor(member, &numeric));
				first |= strlen(numeric.preferred) == (Size) (separator - expected) &&
					!strncmp(numeric.preferred, expected, separator - expected);
				second |= !strcmp(numeric.preferred, separator + 1);
			}
			VERIFY(first && second);
		}
		else
			field = gql_type_component(field, GQL_TYPED_DEC);
	}
	if (!open || !strchr(expected, '|'))
	{
		VERIFY(field && gql_numeric_descriptor(field, &numeric));
		VERIFY(!strcmp(numeric.preferred, expected));
	}
	for (int i = key ? 0 : 1; i < 2; i++)
	{
		const GqlExpr *expr = i ? linitial(q->projections) : key->expr;
		const GqlValueType *row = i ? q->sites->return_row.record : key->sites->key.record;
		const GqlValueType *parent = gql_projection_site_type(expr, row, true);
		GqlScalarExpr *scalar = expr->compound;

		VERIFY(parent && !gql_type_precedence(parent, primary));
		if (integer_precision)
			check_integer_site(parent, expected, integer_precision, nullable);
		for (int j = 0; j < signs; j++)
		{
			GqlExpr		child = {.kind = GQL_EXPR_COMPOUND};
			const GqlValueType *actual;

			VERIFY(scalar && scalar->left && !scalar->right && !scalar->arithmetic_steps);
			VERIFY(scalar->kind == GQL_SCALAR_ADD || scalar->kind == GQL_SCALAR_SUBTRACT);
			scalar = scalar->left;
			child.compound = scalar;
			child.map_property = scalar->open_value;
			actual = gql_projection_site_type(&child, row, true);
			VERIFY(actual && !gql_type_precedence(parent, actual));
			if (integer_precision)
				check_integer_site(actual, expected, integer_precision, nullable);
			parent = actual;
		}
		if (PG_NARGS() == 6)
			VERIFY(scalar && (scalar->arithmetic_steps != NULL) == PG_GETARG_BOOL(5));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

static GqlQuery *
comparison_site_query(const char *graph, const char *source, ArrayType *arguments)
{
	GqlGraphRef working;
	GqlRootInput root = gql_root_input();
	HTAB	   *parameters;
	GqlQuery   *query;
	bool		empty = false;

	if (!arguments)
		return fixed_result_query(graph, source);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	parameters = gql_read_bound_parameters(arguments, true);
	query = gql_parse_query(source, NULL, parameters, &root);
	if (gql_has_page(&query->initial_page))
		VERIFY(gql_plan_initial_page(query, &working, NULL, &empty));
	VERIFY(gql_plan_query(query, &working, NULL, empty, false, false, false, false, false, NULL));
	check_linear_sites(query);
	return query;
}

/* §20.21 SR 1–3. Neither the SQL carrier nor the product's declaration
 * proves the type of a factor. Observe every sign and its actual primary
 * independently in the input key and the projected expression. */
PG_FUNCTION_INFO_V1(pg_gql_test_product_factor);

Datum
pg_gql_test_product_factor(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		first = PG_GETARG_BOOL(2);
	int			signs = PG_GETARG_INT32(3);
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(4));
	char	   *product = text_to_cstring(PG_GETARG_TEXT_PP(5));
	int			repeat = PG_GETARG_INT32(6);
	GqlQuery   *q;
	const GqlValueType *heading;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	q = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(1));
	VERIFY(list_length(q->projections) == 1 && list_length(q->input_page.order_by) <= 1);
	heading = gql_closed_field_type(checked_return_row(q), "v");
	VERIFY(heading && heading->nullable);
	for (int i = 0; i <= list_length(q->input_page.order_by); i++)
	{
		const GqlOrderKey *key = i ? linitial(q->input_page.order_by) : NULL;
		const GqlExpr *expr = key ? key->expr : linitial(q->projections);
		const GqlValueType *row;
		const GqlValueType *parent = NULL;
		GqlScalarExpr *term;
		GqlScalarExpr *factor;

		VERIFY(!key || (key->sites && gql_unit_child_input(&key->sites->key)));
		row = key ? key->sites->key.record : q->sites->return_row.record;
		VERIFY(expr && expr->kind == GQL_EXPR_COMPOUND && expr->compound);
		VERIFY(!gql_type_precedence(heading, gql_projection_site_type(expr, row, true)));
		term = expr->compound;
		VERIFY(term->kind == GQL_SCALAR_MULTIPLY && term->left && term->right);
		if (*product)
			numeric_site_type(term, product, true);
		if (repeat)
		{
			/* In these fixtures the two distinct RHS entries are the
			 * repeated unit and one other factor, in source order. */
			const unsigned char *steps;

			VERIFY(term->arithmetic_steps && term->captured_rhs_count == 2);
			VERIFY(VARSIZE_ANY_EXHDR(term->arithmetic_steps) == (repeat + 1) * GQL_CAPTURED_ARITHMETIC_BYTES);
			steps = (const unsigned char *) VARDATA_ANY(term->arithmetic_steps);
			for (int j = 0; j <= repeat; j++, steps += GQL_CAPTURED_ARITHMETIC_BYTES)
				VERIFY(steps[0] == GQL_SCALAR_MULTIPLY && steps[1] == (first ? j > 0 : j == repeat));
			VERIFY(term->right->kind == GQL_SCALAR_ADD && term->right->left && term->right->right);
			factor = first ? term->left : term->right->right;
		}
		else
		{
			VERIFY(!term->arithmetic_steps);
			factor = first ? term->left : term->right;
		}
		for (int j = 0; j <= signs; j++)
		{
			GqlExpr		view = {.kind = GQL_EXPR_COMPOUND, .compound = factor};
			const GqlValueType *actual;

			VERIFY(factor);
			actual = gql_projection_site_type(&view, row, true);
			VERIFY(actual && actual->nullable && (!parent || !gql_type_precedence(parent, actual)));
			if (*expected)
				numeric_site_type(factor, expected, true);
			if (j == signs)
				break;
			VERIFY((factor->kind == GQL_SCALAR_ADD || factor->kind == GQL_SCALAR_SUBTRACT) &&
				   !factor->right && !factor->arithmetic_steps);
			parent = actual;
			factor = factor->left;
		}
		/* An empty expectation asks only for agreement with the
		 * unresolved primary, never a numeric scale inferred from 0. */
		if (!*expected)
			VERIFY(untyped_null_literal(factor) && !factor->value.comparison_null_type);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.7 GR 2. Check the planner's declared result before a SQL caller
 * supplies a destination type, including when MATCH yields no row. */
PG_FUNCTION_INFO_V1(pg_gql_test_bound_choice);

Datum
pg_gql_test_bound_choice(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(2));
	GqlQuery   *query;
	const GqlValueType *field;
	const GqlValueType *type;
	GqlNumericDescriptor descriptor;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(1));
	VERIFY(list_length(query->projections) == 1);
	field = gql_closed_field_type(checked_return_row(query), "v");
	type = gql_projection_site_type(linitial(query->projections), query->sites->return_row.record, true);
	VERIFY(field && type && !gql_type_precedence(field, type));
	if (!strcmp(expected, "NODE") || !strcmp(expected, "EDGE"))
	{
		VERIFY(field->family == (!strcmp(expected, "NODE") ? GQL_TYPED_NODE : GQL_TYPED_EDGE));
		VERIFY(field->nullable == PG_GETARG_BOOL(3));
	}
	else
	{
		VERIFY(gql_numeric_descriptor(field, &descriptor));
		if (strcmp(descriptor.preferred, expected) || descriptor.nullable != PG_GETARG_BOOL(3))
			elog(ERROR, "unexpected choice descriptor %s (nullable %d) in %s",
				 descriptor.preferred, descriptor.nullable, source);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* An empty expectation means that the comparison peers disagree.
 * No concrete type should have been attached to a bare NULL. */
static void
check_null_primary(GqlScalarExpr *operand, const char *expected)
{
	VERIFY(operand);
	if (*expected)
		numeric_site_type(operand, expected, true);
	if (operand->kind == GQL_SCALAR_CAST)
	{
		VERIFY(operand->explicit_cast && untyped_null_literal(operand->left));
		VERIFY(!operand->left->value.comparison_null_type);
	}
	else if (operand->value.bound_parameter)
		VERIFY(operand->value.bound_isnull && !operand->value.comparison_null_type);
	else
	{
		VERIFY(untyped_null_literal(operand));
		VERIFY((operand->value.comparison_null_type != NULL) == (*expected != '\0'));
	}
}

static int
check_signed_null_operand(GqlScalarExpr *operand, const char *expected)
{
	int			signs = 0;

	while (operand && (operand->kind == GQL_SCALAR_ADD || operand->kind == GQL_SCALAR_SUBTRACT))
	{
		VERIFY(operand->left && !operand->right && !operand->arithmetic_steps);
		/* With conflicting peers this checks inheritance only.
		 * An unresolved marker cannot establish SR 3. */
		check_factor_type(operand, gql_scalar_site_type(operand->left));
		if (*expected)
			numeric_site_type(operand, expected, true);
		operand = operand->left;
		signs++;
	}
	VERIFY(signs > 0);
	check_null_primary(operand, expected);
	return signs;
}

/* Observe the signed operand and its actual primary. A comparison
 * result alone cannot distinguish a NULL of the wrong numeric type. */
PG_FUNCTION_INFO_V1(pg_gql_test_signed_comparison);

Datum
pg_gql_test_signed_comparison(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		left = PG_GETARG_BOOL(2);
	int			signs = PG_GETARG_INT32(3);
	GqlQuery   *query;
	GqlScalarExpr *test;
	GqlScalarExpr *operand;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_NARGS() == 5 ? PG_GETARG_ARRAYTYPE_P(4) : NULL);
	VERIFY(list_length(query->projections) == 1);
	test = ((GqlExpr *) linitial(query->projections))->compound;
	VERIFY(test);
	if (test->kind == GQL_SCALAR_SIMPLE_CASE)
	{
		VERIFY(test->right && test->right->kind == GQL_SCALAR_CASE);
		test = test->right->left;
		VERIFY(test && test->left && test->left->kind == GQL_SCALAR_CASE_OPERAND);
	}
	VERIFY(test->kind == GQL_SCALAR_COMPARE || test->kind == GQL_SCALAR_NULLIF);
	operand = left ? test->left : test->right;
	VERIFY(check_signed_null_operand(operand, expected) == signs);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.7 SR 2. Each WHEN may contain several comparisons, including
 * ones after a true condition. Inspect the actual signed primaries,
 * not just the selector, and leave dyadic inputs independent. */
static void
check_shared_when(GqlScalarExpr *test, const char *expected, int *operands, int *signs)
{
	GqlScalarExpr *rhs;

	check_stack_depth();
	if (test->kind == GQL_SCALAR_OR)
	{
		check_shared_when(test->left, expected, operands, signs);
		check_shared_when(test->right, expected, operands, signs);
		return;
	}
	VERIFY(test->left && test->left->kind == GQL_SCALAR_CASE_OPERAND);
	if (test->kind == GQL_SCALAR_IS_TEST || test->kind == GQL_SCALAR_TYPED_TEST)
		return;
	VERIFY(test->kind == GQL_SCALAR_COMPARE && test->right);
	rhs = test->right;
	if ((rhs->kind == GQL_SCALAR_ADD || rhs->kind == GQL_SCALAR_SUBTRACT) && !rhs->right)
	{
		(*operands)++;
		*signs += check_signed_null_operand(rhs, expected);
	}
	else if (untyped_null_literal(rhs) && !rhs->value.bound_parameter)
		check_null_primary(rhs, expected);
	else if (rhs->kind == GQL_SCALAR_ADD && rhs->left && rhs->right &&
			 untyped_null_literal(rhs->left) && untyped_null_literal(rhs->right))
	{
		VERIFY(!rhs->left->value.comparison_null_type);
		VERIFY(!rhs->right->value.comparison_null_type);
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_shared_when_signs);

Datum
pg_gql_test_shared_when_signs(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlQuery   *query;
	GqlScalarExpr *choice;
	int			operands = 0;
	int			signs = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_NARGS() == 5 ? PG_GETARG_ARRAYTYPE_P(4) : NULL);
	VERIFY(list_length(query->projections) == 1);
	choice = ((GqlExpr *) linitial(query->projections))->compound;
	VERIFY(choice && choice->kind == GQL_SCALAR_SIMPLE_CASE && choice->left);
	check_null_primary(choice->left, expected);
	for (GqlScalarExpr *arm = choice->right; ; arm = arm->otherwise)
	{
		VERIFY(arm && arm->kind == GQL_SCALAR_CASE && arm->left);
		check_shared_when(arm->left, expected, &operands, &signs);
		if (!arm->continues_conditional)
			break;
	}
	VERIFY(operands == PG_GETARG_INT32(2) && signs == PG_GETARG_INT32(3));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_numeric_sites);

Datum
pg_gql_test_numeric_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const roots[] = {":SliceRow", ":SliceEmpty", "n:SliceRow", "n:SliceEmpty"};
	static const char *const forms[] = {"3 + -CHAR_LENGTH('x') * (1/1)", "3 - +CHAR_LENGTH('x') / (1/1)"};
	const char *decimal = "DECIMAL(132072,1000)";

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(roots); i++)
		for (int j = 0; j < lengthof(forms); j++)
		{
			char	   *source = psprintf("MATCH (%s) ORDER BY %s RETURN %s AS v", roots[i], forms[j], forms[j]);
			GqlQuery   *q = fixed_result_query("ctx25", source);
			const GqlPageSites *page;
			const GqlExpr *item;
			GqlReturnItemSites projection;
			const GqlValueType *field;

			VERIFY(list_length(q->input_page.order_by) == 1 && list_length(q->projections) == 1);
			page = check_bound_page(&q->input_page, q->input_page.order_by, i >= 2, 0, false);
			item = linitial(q->projections);
			projection = gql_ungrouped_item(q->sites, item);
			field = gql_closed_field_type(checked_return_row(q), "v");
			VERIFY(projection.declared->ordered && projection.declared->table == page->input.table);
			VERIFY(gql_unit_child_input(&page->key));
			for (int k = 0; k < 2; k++)
			{
				const GqlExpr *expr = k ? item : ((GqlOrderKey *) linitial(q->input_page.order_by))->expr;
				const GqlWorkingTypes *row = k ? projection.row : &page->key;
				const GqlValueType *actual = gql_projection_site_type(expr, row->record, true);
				GqlScalarExpr *sum = expr->compound;
				GqlScalarExpr *product;
				GqlStatementTypes number = {.input = k ? *projection.declared : page->key};
				GqlStatementTypes left_number = {0};
				GqlStatementTypes seed = {0};
				GqlStatementTypes term = {0};
				GqlStatementTypes left_term = {0};

				VERIFY(sum && sum->kind == (j ? GQL_SCALAR_SUBTRACT : GQL_SCALAR_ADD));
				VERIFY(sum->left && sum->left->kind == GQL_SCALAR_LITERAL);
				product = sum->right;
				VERIFY(product && product->kind == (j ? GQL_SCALAR_DIVIDE : GQL_SCALAR_MULTIPLY));
				VERIFY(product->left && product->left->kind == (j ? GQL_SCALAR_ADD : GQL_SCALAR_SUBTRACT));
				VERIFY(product->right && product->right->kind == GQL_SCALAR_DIVIDE);
				numeric_child(&number, &left_number);
				numeric_child(&left_number, &seed);
				numeric_child(&number, &term);
				numeric_child(&term, &left_term);
				check_numeric_factor(&seed, sum->left, "DECIMAL(131072,0)", false, false);
				check_numeric_factor(&left_term, product->left, "INT32", true, true);
				check_numeric_factor(&term, product->right, decimal, true, false);
				term.result = numeric_site_type(product, decimal, true);
				number.result = numeric_site_type(sum, decimal, true);
				VERIFY(field && actual && !gql_type_precedence(actual, number.result));
				VERIFY(!gql_type_precedence(field, number.result));
			}
		}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

static void
check_character_primary(GqlStatementTypes *primary, GqlScalarExpr *scalar,
						const GqlWorkingTypes *row, bool nullable, const char **previous)
{
	GqlStatementTypes child = {0};

	VERIFY(scalar && scalar->kind != GQL_SCALAR_CONCAT);
	gql_default_input(primary, &child);
	VERIFY(gql_same_working_sites(&child.input, &primary->input));
	if (scalar->kind == GQL_SCALAR_CASE)
	{
		const GqlExpr *test = scalar->left->reference;
		const GqlQuery *probe;
		const GqlWorkingTypes *observed;

		VERIFY(test && test->kind == GQL_EXPR_EXISTS && test->exists_match);
		probe = test->exists_match;
		VERIFY(probe->sites && probe->procedure_start);
		VERIFY(!*previous || probe->procedure_start > *previous);
		*previous = probe->procedure_start;
		observed = &probe->sites->linear.input;
		VERIFY(gql_unit_child_input(observed));
		VERIFY(!gql_type_precedence(observed->record, row->record));
		checked_result_field(probe, "v", GQL_TYPED_BOOL, false, -1);
	}
	if (scalar->kind == GQL_SCALAR_UPPER || scalar->kind == GQL_SCALAR_LOWER)
	{
		GqlStatementTypes fold = {0};
		GqlStatementTypes argument = {0};

		/* §20.24 SR 2 sets the fold result to its argument type. */
		gql_default_input(&child, &fold);
		gql_default_input(&fold, &argument);
		VERIFY(gql_same_working_sites(&argument.input, &child.input));
		VERIFY(scalar->left);
		argument.result = checked_string_operand(scalar->left, nullable);
		fold.result = checked_string_operand(scalar, nullable);
		VERIFY(!gql_type_precedence(fold.result, argument.result));
		gql_default_output(&child, &fold, true);
		VERIFY(child.result == fold.result && !child.output.record && !child.output.table);
	}
	else
	{
		VERIFY(scalar->kind == GQL_SCALAR_CASE || scalar->kind == GQL_SCALAR_COALESCE ||
			   scalar->kind == GQL_SCALAR_NULLIF);
		child.result = checked_string_operand(scalar, nullable);
	}
	/* §20.23 SR 2 constrains the primary without replacing its type. */
	gql_default_output(primary, &child, true);
	VERIFY(!primary->output.table && !primary->output.record && primary->result == child.result);
}

/* In a left fold the left child is another character expression,
 * the right child is a primary. Only the outer unary wrapper inherits
 * the result of a concatenation. SR 1 sets the concatenation itself. */
static void
check_character_chain(GqlStatementTypes *character, GqlScalarExpr *scalar,
					  const GqlWorkingTypes *row, const bool *nullable, int n, const char **previous)
{
	GqlStatementTypes branch = {0};

	VERIFY(scalar && !scalar->concat_steps && n > 0);
	gql_default_input(character, &branch);
	VERIFY(gql_same_working_sites(&character->input, &branch.input));
	if (n == 1)
		check_character_primary(&branch, scalar, row, nullable[0], previous);
	else
	{
		GqlStatementTypes left = {0};
		GqlStatementTypes right = {0};

		VERIFY(scalar->kind == GQL_SCALAR_CONCAT);
		gql_default_input(&branch, &left);
		gql_default_input(&branch, &right);
		VERIFY(gql_same_working_sites(&left.input, &branch.input));
		VERIFY(gql_same_working_sites(&right.input, &branch.input));
		check_character_chain(&left, scalar->left, row, nullable, n - 1, previous);
		check_character_primary(&right, scalar->right, row, nullable[n - 1], previous);
		branch.result = checked_string_operand(scalar, left.result->nullable || right.result->nullable);
	}
	gql_default_output(character, &branch, true);
	VERIFY(!character->output.table && !character->output.record && character->result == branch.result);
}

PG_FUNCTION_INFO_V1(pg_gql_test_string_sites);

Datum
pg_gql_test_string_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const struct
	{
		const char *expr;
		int			count;
		bool		nullable[3];
	} cases[] = {
		{"UPPER('a')", 1, {false}},
		{"LOWER(COALESCE('B',NULL))", 1, {true}},
		{"UPPER('a')||LOWER('B')", 2, {false, false}},
		{"COALESCE('A',NULL)||LOWER('B')", 2, {true, false}},
		{"UPPER('a')||COALESCE('b',NULL)", 2, {false, true}},
		{"NULLIF('A','A')||LOWER('B')", 2, {true, false}},
		{"UPPER('a')||NULLIF('b','b')", 2, {false, true}},
		{"UPPER('a')||COALESCE('',NULL)||LOWER('B')", 3, {false, true, false}},
		{"UPPER('a')||LOWER('B')||COALESCE('',NULL)", 3, {false, false, true}},
		{"CASE WHEN EXISTS { MATCH (:StrRow) RETURN TRUE AS v } THEN 'A' ELSE 'a' END || "
		 "CASE WHEN EXISTS { MATCH (:StrAbsent) RETURN TRUE AS v } THEN 'B' ELSE 'b' END", 2, {false, false}}
	};
	static const char *const roots[] = {"MATCH (:StrRow)", "MATCH (:StrAbsent)", "MATCH (n:StrRow)"};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(roots); i++)
		for (int j = 0; j < lengthof(cases); j++)
		{
			char	   *source = psprintf("%s ORDER BY %s RETURN %s AS v", roots[i], cases[j].expr, cases[j].expr);
			GqlQuery   *q = fixed_result_query("ctx25", source);
			const GqlPageClause *page = &q->input_page;
			const GqlPageSites *site;
			const GqlExpr *key;
			const GqlExpr *item;
			GqlReturnItemSites projection;
			const GqlValueType *field;
			const char *previous = NULL;

			VERIFY(list_length(page->order_by) == 1 && list_length(q->projections) == 1);
			site = check_bound_page(page, page->order_by, i == 2, 0, false);
			key = ((const GqlOrderKey *) linitial(page->order_by))->expr;
			item = linitial(q->projections);
			projection = gql_ungrouped_item(q->sites, item);
			field = gql_closed_field_type(checked_return_row(q), "v");
			VERIFY(projection.declared->ordered && !projection.declared->record->fields);
			VERIFY(projection.declared->table == site->input.table && gql_unit_child_input(&site->key));
			for (int k = 0; k < 2; k++)
			{
				const GqlExpr *expr = k ? item : key;
				const GqlWorkingTypes *row = k ? projection.row : &site->key;
				GqlStatementTypes string = {.input = k ? *projection.declared : site->key};
				GqlStatementTypes character = {0};
				const GqlValueType *actual = gql_projection_site_type(expr, row->record, true);

				gql_default_input(&string, &character);
				VERIFY(gql_same_working_sites(&string.input, &character.input));
				check_character_chain(&character, expr->compound, row, cases[j].nullable, cases[j].count, &previous);
				gql_default_output(&string, &character, true);
				VERIFY(!string.output.record && !string.output.table && string.result == character.result);
				VERIFY(field && actual && !gql_type_precedence(actual, string.result));
				VERIFY(!gql_type_precedence(field, string.result));
			}
		}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.8.1 and §14.11. Follow both RETURN items across the fused
 * grammar wrappers. A nullable Boolean is a real result type even
 * when the two outgoing working types of the expression are absent. */
PG_FUNCTION_INFO_V1(pg_gql_test_boolean_sites);

Datum
pg_gql_test_boolean_sites(PG_FUNCTION_ARGS)
{
	GqlQuery   *query;
	GqlStatementTypes body = {0};
	GqlStatementTypes items = {0};
	ListCell   *cell;

	(void) fcinfo;
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = working_query("USE ctx25 MATCH (n:N) RETURN n IS NULL OR UNKNOWN AS x, "
						  "UNKNOWN AND n IS NOT NULL AS y");
	checked_return_row(query);
	gql_default_input(&query->sites->projection, &body);
	gql_default_input(&body, &items);
	VERIFY(gql_same_working_sites(&items.input, &query->sites->match.output));
	VERIFY(list_length(query->projections) == 2);
	foreach(cell, query->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		GqlReturnItemSites item = gql_ungrouped_item(query->sites, expr);
		GqlStatementTypes declared = {.input = *item.declared};
		GqlStatementTypes aggregate = {0};
		GqlStatementTypes value = {0};
		GqlStatementTypes truth = {0};
		const GqlValueType *column;

		gql_default_input(&declared, &aggregate);
		gql_default_input(&aggregate, &value);
		gql_default_input(&value, &truth);
		VERIFY(gql_same_working_sites(&items.input, &truth.input));
		VERIFY(gql_closed_field_type(truth.input.table->element, "n"));
		VERIFY(!gql_closed_field_type(truth.input.record, "n"));
		VERIFY(gql_closed_field_type(item.operand->record, "n"));
		VERIFY(expr->type == BOOLOID);
		truth.result = gql_value_type(GQL_TYPED_BOOL, true);
		gql_default_output(&value, &truth, true);
		gql_default_output(&aggregate, &value, true);
		column = checked_result_field(query, expr->alias, GQL_TYPED_BOOL, true, -1);
		VERIFY(!aggregate.output.record && !aggregate.output.table);
		VERIFY(aggregate.result == truth.result && !gql_omitted_type(aggregate.result));
		VERIFY(!gql_type_precedence(aggregate.result, column));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.1 and 19.2. A null predicate has a regular Boolean value
 * without its own declared output sites. The unary predicate wrappers
 * preserve that absence. The Boolean expression declares a result. */
PG_FUNCTION_INFO_V1(pg_gql_test_predicate_inheritance);

Datum
pg_gql_test_predicate_inheritance(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *query;
	GqlQuery   *child;
	const GqlQuerySites *sites;
	const GqlPredicate *where;
	GqlPatternSites pattern;
	GqlStatementTypes condition = {0};
	GqlStatementTypes boolean = {0};
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = working_query("USE ctx25 OPTIONAL MATCH (n:Missing) RETURN EXISTS { MATCH (m:N) "
						  "RETURN n IS NULL AS outer_null, NOT (m IS NULL) AS inner_value } AS hit");
	child = checked_exists_child(query);
	sites = child->sites;
	foreach(cell, child->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		const GqlScalarExpr *scalar = expr->compound;
		GqlReturnItemSites item = gql_ungrouped_item(sites, expr);
		GqlStatementTypes primary = {.input = *item.declared};
		GqlStatementTypes predicate = {0};
		GqlStatementTypes null_test = {0};

		VERIFY(expr->kind == GQL_EXPR_COMPOUND && scalar);
		if (scalar->kind == GQL_SCALAR_NOT)
			scalar = scalar->left;
		VERIFY(scalar && scalar->kind == GQL_SCALAR_IS_TEST && scalar->comparison == GQL_COMPARE_IS_NULL);
		VERIFY(!scalar->declared_type);

		gql_default_input(&primary, &predicate);
		gql_default_input(&predicate, &null_test);
		VERIFY(gql_same_working_sites(&null_test.input, &sites->projection.input));
		VERIFY(gql_closed_field_type(null_test.input.record, "n"));
		VERIFY(gql_closed_field_type(null_test.input.table->element, "m"));
		VERIFY(gql_disjoint_record_types(null_test.input.record, null_test.input.table->element));
		VERIFY(gql_unit_child_input(item.row));
		VERIFY(gql_closed_field_type(item.row->record, "n") && gql_closed_field_type(item.row->record, "m"));
		gql_default_output(&predicate, &null_test, true);
		gql_default_output(&primary, &predicate, true);
		VERIFY(!primary.output.record && !primary.output.table && !primary.result);
		VERIFY(checked_result_field(child, expr->alias, GQL_TYPED_BOOL, false, -1));
	}
	/* §19.1. Unlike a bare null predicate, the explicitly typed
	 * Boolean expression supplies a declared result to its unary wrapper. */
	query = working_query("USE ctx25 MATCH (n:N) WHERE UNKNOWN RETURN n AS r");
	where = query->nmatch_clauses ? query->match_clauses[0].where : query->where;
	VERIFY(where && where->kind == GQL_PREDICATE_TEST);
	VERIFY(where->data.test.left->type == BOOLOID);
	pattern = gql_pattern_sites(query, &query->sites->match.input, query->npatterns, where);
	condition.input = pattern.expression;
	VERIFY(gql_unit_child_input(&condition.input));
	gql_default_input(&condition, &boolean);
	VERIFY(gql_same_working_sites(&condition.input, &boolean.input));
	boolean.result = gql_value_type(GQL_TYPED_BOOL, true);
	gql_default_output(&condition, &boolean, true);
	VERIFY(!condition.output.record && !condition.output.table);
	VERIFY(condition.result == boolean.result && !gql_omitted_type(condition.result));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.1 and 16.17. Directions are stored on the specifications,
 * separators as adjacency in the original list. Neither is a key.
 * Check both sides of each boundary, even for a repeated column
 * omitted from the physical sort. */
static void
check_sort_list_inputs(const GqlWorkingTypes *incoming, const List *written)
{
	GqlStatementTypes clause = {.input = *incoming};
	GqlStatementTypes list = {0};
	const GqlOrderKey *previous = NULL;
	ListCell   *cell;

	gql_default_input(&clause, &list);
	foreach(cell, written)
	{
		const GqlOrderKey *order = lfirst(cell);
		GqlStatementTypes spec = {0};
		GqlStatementTypes direction = {0};

		gql_default_input(&list, &spec);
		gql_default_input(&spec, &direction);
		VERIFY(order->expr && order->expr->position > (previous ? previous->expr->position : 0));
		VERIFY(order->sites && gql_same_working_sites(&direction.input, &order->sites->input));
		VERIFY(direction.input.record != order->sites->key.record);
		VERIFY(direction.input.table != order->sites->key.table);
		if (previous)
		{
			GqlStatementTypes comma = {0};

			gql_default_input(&list, &comma);
			VERIFY(gql_same_working_sites(&comma.input, &previous->sites->input));
			VERIFY(gql_same_working_sites(&comma.input, &order->sites->input));
		}
		previous = order;
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_sort_inheritance);

Datum
pg_gql_test_sort_inheritance(PG_FUNCTION_ARGS)
{
	GqlQuery   *parent;
	GqlQuery   *child;
	const GqlPageClause *page;
	const GqlPageSites *sites;
	GqlRootInput root = gql_root_input();
	HASHCTL		ctl = {.keysize = GQL_IDENTIFIER_BUFSIZE, .entrysize = sizeof(GqlBoundParameter),
		.hcxt = CurrentMemoryContext};
	HTAB	   *parameters = hash_create("sort site parameters", 1, &ctl,
										 HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);
	GqlBoundParameter *arg = hash_search(parameters, "amount", HASH_ENTER, NULL);
	ListCell   *cell;

	(void) fcinfo;
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parent = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { MATCH (m:N) "
						   "ORDER BY EXISTS { RETURN COUNT(m) AS v } DESCENDING /*, ASC*/, "
						   "EXISTS { RETURN COUNT(n) AS v, COUNT(m) AS w }, "
						   "EXISTS { RETURN COUNT(n) AS v } ASCENDING RETURN UNKNOWN AS z } AS hit");
	child = checked_exists_child(parent);
	page = &child->input_page;
	VERIFY(list_length(page->order_by) == 3);
	sites = check_bound_page(page, page->order_by, 1, 1, false);
	check_sort_list_inputs(&child->sites->match.output, page->order_by);
	VERIFY(gql_closed_field_type(sites->input.record, "n"));
	VERIFY(!gql_closed_field_type(sites->input.record, "m"));
	VERIFY(gql_closed_field_type(sites->input.table->element, "m"));
	foreach(cell, page->order_by)
	{
		const GqlOrderKey *order = lfirst(cell);
		GqlStatementTypes key = {.input = order->sites->key};
		GqlStatementTypes operand = {0};
		const GqlWorkingTypes *input = checked_sort_key(order);

		VERIFY(order->descending == (cell == list_head(page->order_by)));
		gql_default_input(&key, &operand);
		VERIFY(gql_unit_child_input(&operand.input));
		VERIFY(operand.input.record == input->record);
		VERIFY(gql_closed_field_type(input->record, "n") && gql_closed_field_type(input->record, "m"));
		VERIFY(order->expr->type == BOOLOID);
	}
	arg->value = (GqlValue) {.literal = DatumGetJsonbP(DirectFunctionCall1(jsonb_in, CStringGetDatum("2.5000")))};
	for (int distinct = 0; distinct < 2; distinct++)
	{
		GqlGraphRef working = {.auth_role = GetSessionUserId()};
		const char *source = psprintf("USE ctx25 MATCH (n:N) RETURN EXISTS { MATCH (m:N) "
									  "WHERE (n.v=2 AND m.v=1) OR (n.v=3 AND (m.v=1 OR m.v=2)) "
									  "RETURN %sCASE WHEN m.v=1 THEN $amount END AS score, "
									  "m AS chosen ORDER BY score, chosen DESC } AS hit", distinct ? "DISTINCT " : "");
		const List *keys;
		const GqlValueType *score;
		const GqlValueType *chosen;
		const GqlValueType *key_score;
		const GqlValueType *key_chosen;
		const GqlValueType *outer;

		parent = gql_parse_query(source, NULL, parameters, &root);
		child = first_exists_child(parent);
		keys = child->result_page.order_by;
		VERIFY(list_length(keys) == 2);
		VERIFY(gql_plan_query(parent, &working, NULL, false, false, false, false, false, false, NULL));
		child = checked_exists_child(parent);
		page = &child->result_page;
		/* Keep the written keys across a plan that moves them to its
		 * projected sort. The actual ORDER BY sites attach to these keys. */
		if (page->order_by)
			keys = page->order_by;
		sites = check_bound_page(page, keys,
							 list_length(child->sites->terminal.input.table->element->fields), 1, false);
		VERIFY(sites->input.table == child->sites->terminal.input.table);
		VERIFY(!((const GqlOrderKey *) linitial(keys))->descending);
		VERIFY(((const GqlOrderKey *) lsecond(keys))->descending);
		outer = gql_closed_field_type(child->sites->linear.input.record, "n");
		VERIFY(outer && gql_closed_field_type(sites->key.record, "n") == outer);
		score = checked_result_field(child, "score", GQL_TYPED_DEC, true, 4);
		chosen = checked_result_field(child, "chosen", GQL_TYPED_NODE, false, -1);
		key_score = gql_closed_field_type(sites->key.record, "score");
		key_chosen = gql_closed_field_type(sites->key.record, "chosen");
		VERIFY(key_score && !gql_type_precedence(key_score, score));
		VERIFY(key_chosen && !gql_type_precedence(key_chosen, chosen));
	}
	/* The ordinary sort key has the same nullable type as its RETURN alias. */
	for (int distinct = 0; distinct < 2; distinct++)
	{
		const char *source = psprintf("MATCH (n:BoolStringSort184) RETURN %s"
									 "CASE WHEN n.mark IS NULL THEN NULL "
									 "WHEN n.mark IS TRUE THEN TRUE ELSE FALSE END AS flag, "
									 "CASE WHEN n.word IS NULL THEN NULL "
									 "WHEN n.word='owl' THEN 'OWL' ELSE 'FOX' END AS label_word "
									 "ORDER BY flag,label_word DESC", distinct ? "DISTINCT " : "");
		GqlGraphRef working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
		GqlQuery   *query = parse_test_request(source);
		GqlQueryPlan *plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
		const GqlOrderKey *first;
		const GqlOrderKey *second;
		const GqlValueType *flag;
		const GqlValueType *label_word;
		const GqlValueType *node;
		const List *keys;

		VERIFY(plan);
		check_linear_sites(query);
		page = &query->result_page;
		keys = plan->projected_order ? plan->projected_order : page->order_by;
		VERIFY(list_length(keys) == 2);
		first = linitial(keys);
		second = lsecond(keys);
		VERIFY(!first->descending && second->descending);
		sites = check_bound_page(page, keys, distinct ? 2 : 3, 0, false);
		flag = checked_result_field(query, "flag", GQL_TYPED_BOOL, true, -1);
		label_word = checked_result_field(query, "label_word", GQL_TYPED_STRING, true, -1);
		VERIFY(gql_closed_field_type(sites->key.record, "flag") == flag);
		VERIFY(gql_closed_field_type(sites->key.record, "label_word") == label_word);
		node = gql_closed_field_type(sites->key.record, "n");
		VERIFY(distinct ? !node : (node && node->family == GQL_TYPED_NODE && !node->nullable));
	}
	/* Both sides of the compact MATCH threshold supply the same
	 * visible record to a middle ORDER BY's correlated child. */
	for (int count = 25; count <= 26; count++)
	{
		StringInfoData source;
		const GqlPageClause *intermediate;
		const GqlWorkingTypes *input;
		const GqlValueType *n;
		const GqlValueType *m;

		initStringInfo(&source);
		appendStringInfoString(&source, "USE ctx25 MATCH (n:N) ");
		for (int i = 1; i <= count; i++)
		{
			appendStringInfo(&source, "MATCH (n)-[:F]->(m%d:N)-[:B]->(n) WHERE m%d.v=1 ", i, i);
			if (i == 13)
				appendStringInfoString(&source,
									   "ORDER BY EXISTS { RETURN COUNT(m13) AS v } DESC,n ");
		}
		appendStringInfoString(&source, "RETURN n");
		parent = working_query(source.data);
		VERIFY(parent->batched_fixed_match == (count == 26));
		VERIFY(parent->nmatch_clauses == count + 1);
		intermediate = &parent->match_clauses[13].page_after;
		VERIFY(list_length(intermediate->order_by) == 2);
		input = checked_sort_key(linitial(intermediate->order_by));
		n = gql_closed_field_type(input->record, "n");
		m = gql_closed_field_type(input->record, "m13");
		VERIFY(n && n->family == GQL_TYPED_NODE && !n->nullable);
		VERIFY(m && m->family == GQL_TYPED_NODE && !m->nullable);
		VERIFY(!gql_closed_field_type(input->record, "m14"));
		VERIFY(!gql_closed_field_type(input->record, "m26"));
		pfree(source.data);
	}
	hash_destroy(parameters);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §14.4 SR 5–6 and §16.3 SR 26–27. A single simple MATCH
 * splits the pattern's result between the two outgoing working sites.
 * A following ungrouped RETURN recombines them. */
PG_FUNCTION_INFO_V1(pg_gql_test_simple_match_sites);

Datum
pg_gql_test_simple_match_sites(PG_FUNCTION_ARGS)
{
	(void) fcinfo;
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < 2; i++)
	{
		GqlQuery   *parent = working_query(psprintf("USE ctx25 MATCH (n:N) RETURN EXISTS { "
													"MATCH (m:N) WHERE n=m%s RETURN UNKNOWN AS v } AS hit",
													i ? " AND FALSE" : ""));
		GqlQuery   *child = checked_exists_child(parent);
		const GqlStatementTypes *match = &child->sites->match;
		GqlStatementTypes simple = {0};
		GqlStatementTypes binding = {0};
		GqlStatementTypes graph = {0};
		GqlPatternSites pattern;
		GqlValueType *row;

		VERIFY(child->sites->match_count == 1 && gql_omitted_type(match->result));
		gql_default_input(match, &simple);
		gql_default_input(&simple, &binding);
		gql_default_input(&binding, &graph);
		VERIFY(gql_same_working_sites(&child->program_input, &graph.input));
		VERIFY(gql_unit_child_input(&graph.input));
		VERIFY(gql_closed_field_type(graph.input.record, "n"));
		VERIFY(!gql_closed_field_type(graph.input.record, "m"));
		pattern = gql_pattern_sites(child, &graph.input, child->npatterns, NULL);
		VERIFY(list_length(pattern.sanitized->fields) == 1 && list_length(pattern.inner->fields) == 1);
		VERIFY(gql_closed_field_type(pattern.sanitized, "n") && gql_closed_field_type(pattern.inner, "m"));
		row = gql_record_type(list_concat_copy(pattern.sanitized->fields, pattern.inner->fields), false);
		binding.result = gql_binding_table_type(row, false);
		gql_default_output(&simple, &binding, true);
		VERIFY(!simple.output.record && !simple.output.table && simple.result == binding.result);
		VERIFY(!gql_omitted_type(simple.result));
		checked_return_row(child);
		VERIFY(!gql_type_precedence(simple.result->element, child->sites->return_row.record));
		VERIFY(gql_closed_field_type(match->output.record, "n"));
		VERIFY(!gql_closed_field_type(match->output.table->element, "n"));
		VERIFY(gql_closed_field_type(match->output.table->element, "m"));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_inherited_sites);

Datum
pg_gql_test_inherited_sites(PG_FUNCTION_ARGS)
{
	GqlQuery   *parent;
	GqlQuery   *child;
	const GqlQuerySites *sites;
	GqlStatementTypes page;
	const GqlPageClause *clause;

	(void) fcinfo;
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parent = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { "
						   "ORDER BY n.v MATCH (m:N) ORDER BY m.v "
						   "RETURN m AS v ORDER BY v } AS hit");
	child = checked_exists_child(parent);
	sites = child->sites;
	VERIFY(gql_closed_field_type(sites->primary.input.record, "n"));
	VERIFY(gql_same_working_sites(&sites->expression.input, &sites->composite.input));
	VERIFY(gql_same_working_sites(&sites->primary.input, &sites->expression.input));
	VERIFY(gql_same_working_sites(&sites->primary.output, &sites->linear.output));
	VERIFY(sites->primary.result == sites->linear.result && gql_returns_working_table(&sites->primary));
	VERIFY(!sites->expression.output.record && !sites->expression.output.table);
	VERIFY(sites->match_count == 1 && sites->match.input.ordered && !sites->match.output.ordered);
	page = gql_page_site(&sites->linear.input, &child->initial_page, 0);
	check_simple_boundary(&sites->linear.input, &page, &sites->match.input);
	clause = &child->input_page;
	VERIFY(clause->order_by && !clause->next);
	{
		const GqlPageSites *sort = check_bound_page(clause, clause->order_by, 1, 1, false);

		check_simple_boundary(&page.output, &sites->match, &sort->input);
		page = gql_page_site(&sort->input, clause, 0);
		check_simple_boundary(&sort->input, &page, &sites->primitive.input);
	}
	VERIFY(sites->primitive.input.ordered && sites->primitive.input.has_preference);
	VERIFY(gql_closed_field_type(sites->primitive.input.table->element, "m"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.8.1. Inspect the fused nested query's actual plan. OPTIONAL
 * MATCH adds a nullable local field while the caller's node remains
 * fixed. A later mandatory MATCH makes the local field material. */
PG_FUNCTION_INFO_V1(pg_gql_test_nested_optional_sites);

Datum
pg_gql_test_nested_optional_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int wrapped = 0; wrapped <= 1; wrapped++)
	{
		GqlQuery   *outer = working_query(psprintf("USE ctx25 MATCH (n:N) RETURN EXISTS { %s "
											   "MATCH (l:N) WHERE l=n ORDER BY l.v "
											   "OPTIONAL MATCH (m:N) WHERE l=m AND n.v=1 "
											   "ORDER BY m.v MATCH (m) RETURN UNKNOWN AS z ORDER BY z %s } AS hit",
											   wrapped ? "{" : "", wrapped ? "}" : ""));
		GqlQuery   *query = checked_exists_child(outer);
		const GqlQuerySites *sites = query->sites;
		const GqlPageClause *page;
		const GqlPageSites *sort;
		const GqlValueType *fixed = gql_closed_field_type(query->program_input.record, "n");
		GqlWorkingTypes input;
		const GqlValueType *optional;
		const GqlValueType *required;

		VERIFY(gql_unit_child_input(&query->program_input));
		VERIFY(fixed && fixed->family == GQL_TYPED_NODE && !fixed->nullable);
		VERIFY(gql_same_working_sites(&query->program_input, &sites->composite.input));
		VERIFY(gql_same_working_sites(&sites->composite.input, &sites->match.input));
		VERIFY(query->nmatch_clauses == 3 && query->match_clauses[1].optional);
		VERIFY(!query->match_clauses[0].optional && !query->match_clauses[2].optional);
		page = &query->match_clauses[0].page_after;
		sort = check_bound_page(page, page->order_by, 1, 1, false);
		input = gql_linear_prefix(query, &sites->match.input, query->match_clauses[0].end);
		VERIFY(input.ordered && input.record == sort->input.record);
		VERIFY(!gql_type_precedence(input.table->element, sort->input.table->element));
		VERIFY(gql_closed_field_type(input.table->element, "l"));
		VERIFY(!gql_closed_field_type(input.table->element, "m"));
		page = &query->match_clauses[1].page_after;
		sort = check_bound_page(page, page->order_by, 2, 1, false);
		VERIFY(sort->input.record == sites->match.input.record);
		optional = gql_closed_field_type(sort->input.table->element, "m");
		required = gql_closed_field_type(sites->match.output.table->element, "m");
		VERIFY(optional && optional->family == GQL_TYPED_NODE && optional->nullable);
		VERIFY(required && required->family == GQL_TYPED_NODE && !required->nullable);
		VERIFY(gql_same_working_sites(&sites->primary.output, &sites->linear.output));
		VERIFY(sites->primary.result == sites->linear.result && sites->primary.output.ordered);
		VERIFY(checked_result_field(query, "z", GQL_TYPED_BOOL, true, -1));
		VERIFY(!gql_closed_field_type(sites->primary.result->element, "m"));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.8.2 D9–10. An empty heading can describe a bag of duplicate
 * rows. Track the parent table separately from each explicit unit
 * input, even when none of the records has a field. */
static void
check_ordered_aggregate_input(const char *patterns, const char *arg, int columns)
{
	GqlQuery   *q = working_query(psprintf("USE ctx25 MATCH %s ORDER BY COUNT(%s) "
										  "RETURN COUNT(*) AS k,COUNT(%s) AS c",
										  patterns, arg, arg));
	const GqlPageClause *page = &q->input_page;
	const GqlPageSites *sort;
	GqlReturnItemSites star;
	GqlReturnItemSites count;

	VERIFY(list_length(page->order_by) == 1 && list_length(q->projections) == 2);
	sort = check_bound_page(page, page->order_by, columns, 0, false);
	checked_return_row(q);
	star = gql_ungrouped_item(q->sites, linitial(q->projections));
	count = gql_ungrouped_item(q->sites, lsecond(q->projections));

	/* §16.17 returns the parent table type. Only its key is amended. */
	VERIFY(sort->key.table != sort->input.table);
	VERIFY(count.declared->table == sort->order_result && count.declared->ordered);
	VERIFY(!gql_unit_child_input(count.declared));
	VERIFY(!gql_type_precedence(sort->key.record, count.row->record));
	VERIFY(sort->key.table != count.row->table);

	/* §14.11 evaluates both items on a unit input. §20.9 amends
	 * that input again only for the explicit argument. */
	VERIFY(star.declared == count.declared && star.row == count.row);
	VERIFY(star.operand == star.row && count.operand == &q->sites->aggregate_row);
	VERIFY(count.operand->table != sort->key.table);
	VERIFY(count.operand->table != sort->input.table);
	VERIFY(!gql_type_precedence(count.operand->record, sort->key.record));
	VERIFY((gql_closed_field_type(count.operand->record, "n") != NULL) == (columns >= 1));
	VERIFY((gql_closed_field_type(count.operand->record, "m") != NULL) == (columns == 2));
}

PG_FUNCTION_INFO_V1(pg_gql_test_aggregate_contexts);

Datum
pg_gql_test_aggregate_contexts(PG_FUNCTION_ARGS)
{
	static const char *const functions[] = {"COUNT", "MIN", "MAX", "SUM", "AVG"};

	(void) fcinfo;
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	check_ordered_aggregate_input("(:N),(:N)", "1", 0);
	check_ordered_aggregate_input("(n:N),(:N)", "n", 1);
	check_ordered_aggregate_input("(n:N),(m:N)", "m", 2);
	for (size_t i = 0; i < lengthof(functions); i++)
	{
		const char *arg = "NULLIF(CAST(n.v AS INT),CAST(m.v AS INT))";
		char	   *aggregate = psprintf("%s(%s)", functions[i], arg);
		GqlQuery   *q = working_query(psprintf("USE ctx25 MATCH (n:N) RETURN EXISTS { "
									"OPTIONAL MATCH (m:N) ORDER BY m.v "
									"RETURN %s AS x,%s*%s AS y,COUNT(*) AS k } AS hit",
									aggregate, aggregate, aggregate));
		GqlQuery   *child = checked_exists_child(q);
		const GqlQuerySites *sites = child->sites;
		const GqlWorkingTypes *operand = &sites->aggregate_row;
		const GqlValueType *row = checked_return_row(child);
		const GqlValueType *fixed = gql_closed_field_type(operand->record, "n");
		const GqlValueType *local = gql_closed_field_type(operand->record, "m");

		VERIFY(sites->projection.input.ordered && gql_unit_child_input(operand));
		VERIFY(operand->table != sites->return_row.table);
		VERIFY(operand->record == sites->return_row.record);
		VERIFY(fixed && !fixed->nullable && local && local->nullable);
		VERIFY(fixed == gql_closed_field_type(child->program_input.record, "n"));
		VERIFY(local == gql_closed_field_type(sites->projection.input.table->element, "m"));
		VERIFY(gql_closed_field_type(row, "x")->nullable == (i != 0));
		VERIFY(!gql_closed_field_type(row, "k")->nullable);
		VERIFY(!gql_closed_field_type(q->sites->return_row.record, "m"));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}


PG_FUNCTION_INFO_V1(pg_gql_test_linear_sites);

Datum
pg_gql_test_linear_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *parent;
	GqlQuery   *child;
	const GqlQuerySites *sites;
	GqlWorkingTypes prefix;
	const GqlValueType *fixed;
	const GqlValueType *local;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parent = working_query("USE ctx25 MATCH (n:N),(m:N) RETURN n");
	VERIFY(!parent->nmatch_clauses && parent->npatterns == 2);
	prefix = gql_linear_prefix(parent, &parent->sites->linear.input, parent->npatterns);
	VERIFY(!prefix.ordered && list_length(prefix.preferred) == 2);
	parent = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { { { RETURN n AS z } } } AS b");
	child = checked_exists_child(parent);
	sites = child->sites;
	VERIFY(!sites->match_count && !gql_has_page(&child->initial_page));
	VERIFY(sites->linear.input.record == child->program_input.record);
	VERIFY(sites->linear.input.table == child->program_input.table);
	VERIFY(gql_unit_child_input(&sites->linear.input));
	VERIFY(sites->projection.input.record == child->program_input.record);
	VERIFY(sites->projection.input.table == child->program_input.table);
	VERIFY(gql_closed_field_type(sites->linear.result->element, "z") ==
		   gql_closed_field_type(sites->linear.input.record, "n"));
	parent = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { { "
						   "ORDER BY TRUE ORDER BY FALSE MATCH (n),(m:N) ORDER BY m.v ORDER BY m.v "
						   "MATCH (r:N) ORDER BY r.v RETURN m ORDER BY r.v } } AS b");
	child = checked_exists_child(parent);
	sites = child->sites;
	VERIFY(child->nmatch_clauses == 2 && child->match_clauses[0].end == 2);
	VERIFY(sites->linear.input.record == child->program_input.record);
	VERIFY(sites->linear.input.table == child->program_input.table);
	VERIFY(!sites->linear.input.ordered && sites->match.input.ordered);
	VERIFY(!sites->match.input.has_preference && !sites->match.input.table->element->fields);
	VERIFY(gql_closed_field_type(sites->match.input.record, "n"));
	prefix = gql_linear_prefix(child, &sites->linear.input, child->match_clauses[0].end);
	VERIFY(prefix.ordered && prefix.has_preference && list_length(prefix.preferred) == 1);
	VERIFY(gql_closed_field_type(prefix.record, "n") && list_length(prefix.record->fields) == 1);
	VERIFY(gql_closed_field_type(prefix.table->element, "m"));
	VERIFY(!gql_closed_field_type(prefix.table->element, "r"));
	check_bound_page(&child->match_clauses[0].page_after,
					 child->match_clauses[0].page_after.order_by, 1, 1, false);
	VERIFY(!sites->match.output.ordered && sites->projection.input.ordered);
	VERIFY(sites->projection.input.preferred == sites->match.output.preferred);
	fixed = sites->projection.input.record;
	local = sites->projection.input.table->element;
	VERIFY(list_length(fixed->fields) == 1 && gql_closed_field_type(fixed, "n"));
	VERIFY(list_length(local->fields) == 2 && gql_closed_field_type(local, "m"));
	VERIFY(gql_closed_field_type(local, "r") && !gql_closed_field_type(local, "n"));
	VERIFY(gql_closed_field_type(sites->projection.output.table->element, "r"));
	VERIFY(sites->linear.output.ordered && sites->linear.result == sites->composite.result);
	VERIFY(list_length(sites->linear.result->element->fields) == 1);
	VERIFY(gql_closed_field_type(sites->linear.result->element, "m"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

static const GqlQuery *
predicate_exists_child(const GqlPredicate *predicate)
{
	const GqlExpr *probe;

	VERIFY(predicate && predicate->kind == GQL_PREDICATE_TEST);
	probe = predicate->data.test.left;
	VERIFY(probe);
	if (probe->kind == GQL_EXPR_COMPOUND && probe->compound)
	{
		const GqlScalarExpr *expr = probe->compound;

		if (expr->kind == GQL_SCALAR_COMPARE)
		{
			VERIFY(expr->comparison == GQL_COMPARE_EQ && expr->right);
			expr = expr->right;
		}
		probe = expr->reference;
	}
	VERIFY(probe && probe->kind == GQL_EXPR_EXISTS && probe->exists_match && probe->exists_match->sites);
	return probe->exists_match;
}

/* §§16.3 SR 25, 22.6 GR 7. Observe the actual plan of a child
 * predicate and compare it with the whole operands at that boundary. */
static GqlPatternSites
checked_predicate_sites(const GqlQuery *query, const GqlPredicate *predicate)
{
	const GqlWorkingTypes *observed = &predicate_exists_child(predicate)->sites->linear.input;
	GqlPatternSites sites;

	sites = gql_pattern_sites(query, &query->sites->linear.input, query->npatterns, predicate);
	VERIFY(gql_unit_child_input(&sites.expression) && gql_unit_child_input(observed));
	VERIFY(observed->record && !gql_type_precedence(observed->record, sites.expression.record));
	VERIFY(observed->table && observed->table->family == GQL_TYPED_TABLE);
	VERIFY(!observed->ordered && !observed->has_preference && !observed->preferred);
	VERIFY(gql_material_row(observed->table->element) && !observed->table->element->fields);
	VERIFY(observed->table != query->sites->linear.input.table);
	return sites;
}

/* These fixtures spell simple names separated by commas. A heading is
 * a set: accept a different order, but no missing or repeated names. */
static void
check_exists_heading_names(const GqlValueType *row, char *names)
{
	List	   *remaining;

	VERIFY(gql_material_row(row));
	remaining = list_copy(row->fields);
	while (*names)
	{
		char	   *comma = strchr(names, ',');
		GqlTypeField *found = NULL;
		ListCell   *cell;

		if (comma)
			*comma = '\0';
		foreach(cell, remaining)
		{
			GqlTypeField *field = lfirst(cell);

			if (!strcmp(field->name, names))
			{
				found = field;
				break;
			}
		}
		VERIFY(found && (found->type->family == GQL_TYPED_NODE || found->type->family == GQL_TYPED_EDGE));
		remaining = list_delete_ptr(remaining, found);
		if (!comma)
			break;
		names = comma + 1;
		VERIFY(*names);
	}
	VERIFY(!remaining);
}

/* The WHERE fixtures have exactly one direct EXISTS. Locate its plan
 * on either side of AND, but keep the whole condition for SR 25. */
static const GqlPredicate *
where_exists_term(const GqlPredicate *predicate)
{
	VERIFY(predicate);
	check_stack_depth();
	if (predicate->kind == GQL_PREDICATE_AND)
	{
		const GqlPredicate *left = where_exists_term(predicate->data.operands.left);
		const GqlPredicate *right = where_exists_term(predicate->data.operands.right);

		VERIFY(!left || !right);
		return left ? left : right;
	}
	VERIFY(predicate->kind == GQL_PREDICATE_TEST);
	if (predicate->data.test.comparison == GQL_COMPARE_IS_NOT_NULL)
		return NULL;
	return predicate;
}

/* §§19.4, 16.3 and 22.13. Observe the two complete GPBT operands
 * before removing overlapping names. This does not decide which
 * correlated forms require a feature diagnostic. */
PG_FUNCTION_INFO_V1(pg_gql_test_exists_match_heading);

Datum
pg_gql_test_exists_match_heading(PG_FUNCTION_ARGS)
{
	const char *site = text_to_cstring(PG_GETARG_TEXT_PP(2));
	GqlQuery   *parent;
	GqlGraphRef working;
	bool		empty = false;
	const GqlQuery *child;
	const GqlValueType *caller;
	const GqlWorkingTypes *input;
	GqlPatternSites pattern;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(text_to_cstring(PG_GETARG_TEXT_PP(0)), false, GetSessionUserId());
	parent = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(1)));
	if (gql_has_page(&parent->initial_page))
		VERIFY(gql_plan_initial_page(parent, &working, NULL, &empty));
	VERIFY(gql_plan_query(parent, &working, NULL, empty, false, false, false, false, false, NULL));
	check_linear_sites(parent);
	if (!strcmp(site, "RETURN"))
	{
		VERIFY(parent->projections);
		child = first_exists_child(parent);
		checked_return_row(parent);
		caller = parent->sites->return_row.record;
	}
	else if (!strcmp(site, "ORDER BY"))
	{
		const List *keys = parent->input_page.order_by;
		const GqlOrderKey *key;

		if (!keys)
			keys = parent->initial_page.order_by;
		for (int i = 0; !keys && i < parent->nmatch_clauses; i++)
			keys = parent->match_clauses[i].page_after.order_by;
		VERIFY(keys);
		key = linitial(keys);
		VERIFY(key->expr && key->sites && gql_unit_child_input(&key->sites->key));
		child = projected_exists_child(key->expr);
		caller = key->sites->key.record;
	}
	else
	{
		const GqlPredicate *predicate = parent->where;
		int			end = parent->npatterns;

		VERIFY(!strcmp(site, "WHERE"));
		for (int i = 0; i < parent->nmatch_clauses; i++)
			if (parent->match_clauses[i].where)
			{
				predicate = parent->match_clauses[i].where;
				end = parent->match_clauses[i].end;
				break;
			}
		child = predicate_exists_child(where_exists_term(predicate));
		caller = gql_pattern_sites(parent, &parent->sites->linear.input, end, predicate).expression.record;
	}
	VERIFY(child->sites && child->sites->match_count == 1 && !child->quantified);
	check_linear_sites(child);
	input = &child->sites->linear.input;
	VERIFY(gql_same_working_sites(input, &child->program_input));
	VERIFY(gql_unit_child_input(input) && input->table != parent->sites->projection.input.table);
	/* An initial ORDER BY preserves the caller's fixed fields, but
	 * MATCH consumes the ordered output of that statement. */
	if (gql_has_page(&child->initial_page))
	{
		GqlStatementTypes first;

		VERIFY(child->initial_page.order_by && !child->initial_page.next &&
			   child->initial_page.statements == 1);
		first = gql_page_site(input, &child->initial_page, 0);
		check_simple_boundary(input, &first, &child->sites->match.input);
		VERIFY(first.output.ordered && first.output.record == input->record);
	}
	else
		VERIFY(gql_same_working_sites(input, &child->sites->match.input));
	input = &child->sites->match.input;
	VERIFY(gql_material_row(caller) && !gql_type_precedence(input->record, caller));
	check_exists_heading_names(input->record, text_to_cstring(PG_GETARG_TEXT_PP(3)));
	pattern = gql_pattern_sites(child, input, child->npatterns, child->where);
	VERIFY(gql_material_row(pattern.combined) && !gql_type_precedence(pattern.combined, input->record));
	check_exists_heading_names(pattern.inner, text_to_cstring(PG_GETARG_TEXT_PP(4)));
	VERIFY(pattern.comparable == PG_GETARG_BOOL(5));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.3.6 D20, D24. The first MATCH supplies host. The next path
 * supplies all other shared names, with anonymous gaps. The child's
 * WHERE prevents a keyed seek from replacing the late identity test. */
PG_FUNCTION_INFO_V1(pg_gql_test_shared_join_widths);

Datum
pg_gql_test_shared_join_widths(PG_FUNCTION_ARGS)
{
	int			width = PG_GETARG_INT32(2);
	int			inner_width = PG_GETARG_INT32(3);
	int			shared = PG_GETARG_INT32(4);
	bool		vector = width == 129 && inner_width == 129 && shared == 65;
	GqlGraphRef working;
	GqlQuery   *parent;
	GqlQueryPlan *plan;
	const GqlExpr *probe;
	const GqlQuery *child;
	const GqlPattern *outer;
	const GqlPattern *local;
	GqlPatternSites sites;
	const GqlValueType *combined;
	const char *sql;
	const int32 *slots[2] = {NULL, NULL};
	int			lanes = 0;
	int			seen = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(text_to_cstring(PG_GETARG_TEXT_PP(0)), false, GetSessionUserId());
	parent = parse_test_request(text_to_cstring(PG_GETARG_TEXT_PP(1)));
	plan = gql_plan_query(parent, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan && parent->nmatch_clauses == 2 && parent->projections);
	probe = llast(parent->projections);
	child = projected_exists_child(probe);
	if (probe->kind == GQL_EXPR_COMPOUND)
		probe = probe->compound->reference;
	sql = probe->exists_sql;
	VERIFY(sql && child->where && child->sites && child->sites->match_count == 1);
	VERIFY((width == 128 || width == 129) && (inner_width == 128 || inner_width == 129));
	VERIFY(shared == 64 || shared == 65);
	VERIFY(parent->npatterns + 2 * parent->written_edges == width);
	VERIFY(child->npatterns + 2 * child->written_edges == inner_width);
	VERIFY(parent->batched_fixed_match == (width == 129));
	VERIFY(child->batched_fixed_match == (inner_width == 129));
	VERIFY(gql_unit_child_input(&child->sites->match.input));
	sites = gql_pattern_sites(child, &child->sites->match.input, child->npatterns, child->where);
	VERIFY(sites.comparable && !sites.sanitized->fields);
	VERIFY(list_length(sites.combined->fields) == shared && list_length(sites.inner->fields) == shared);
	combined = gql_combined_fields(sites.combined, sites.inner);
	VERIFY(combined && !gql_type_precedence(sites.combined, combined));

	/* Read the actual array parameters of the two anti-joins in SQL
	 * order (NODE, EDGE). Neither labels nor OFFSET are slot maps. */
	VERIFY((strstr(sql, "WITH ORDINALITY AS j(input_slot, local_slot)") != NULL) == vector);
	if (vector)
	{
		const char *next = sql;

		for (int i = 0; i < plan->nargs; i++)
		{
			ArrayType  *map;
			const char *hit;

			if (plan->types[i] != INT4ARRAYOID)
				continue;
			hit = strstr(next, psprintf("pg_catalog.unnest($%d) WITH ORDINALITY AS j(input_slot, local_slot)", i + 1));
			if (!hit)
				continue;
			VERIFY(lanes < 2 && plan->nulls[i] == ' ');
			map = DatumGetArrayTypeP(plan->values[i]);
			VERIFY(ARR_NDIM(map) == 1 && ARR_LBOUND(map)[0] == 1 && ARR_DIMS(map)[0] == inner_width);
			VERIFY(ARR_ELEMTYPE(map) == INT4OID && !ARR_HASNULL(map));
			slots[lanes++] = (const int32 *) ARR_DATA_PTR(map);
			next = hit + 1;
		}
		VERIFY(lanes == 2);
	}
	outer = &parent->patterns[parent->match_clauses[0].end];
	local = &child->patterns[0];
	VERIFY(outer->nedges == 63 && local->nedges == 63);
	for (int i = 0; i < inner_width; i++)
	{
		bool		node = i % 2 == 0;
		int			j = i / 2;
		const char *name = i > 2 * local->nedges ? NULL :
			node ? local->nodes[j].name : local->edges[j].name;
		int			slot = 0;

		if (name)
		{
			const GqlValueType *before = gql_closed_field_type(sites.combined, name);
			const GqlValueType *after = gql_closed_field_type(sites.inner, name);

			VERIFY(before && after && before->family == after->family && !after->nullable);
			VERIFY(after->family == (node ? GQL_TYPED_NODE : GQL_TYPED_EDGE));
			VERIFY(before->nullable == (i != 0 && parent->match_clauses[1].optional));
			slot = 1 + (i == 0 ? parent->patterns[0].nodes[0].binding :
						node ? outer->nodes[j].binding : outer->edges[j].binding);
			seen++;
			if (vector)
				/* Each lane concatenates the child's rows and the parent capture. */
				slot += inner_width;
			else
			{
				const char *lane = node ? "nodes" : "edges";
				const char *left = child->batched_fixed_match ?
					psprintf("(witnesses.%s[%d]).id", lane, i + 1) :
					psprintf("witnesses.g%d_id", local->nodes[0].binding + i);
				const char *right = parent->batched_fixed_match ?
					psprintf("(gql_capture_0.%s[%d]).id", lane, slot) : psprintf("g%d.id", slot - 1);

				VERIFY(strstr(sql, psprintf("%s OPERATOR(gql.=) %s", left, right)));
			}
		}
		if (vector)
		{
			VERIFY(slots[0][i] == (node ? slot : 0));
			VERIFY(slots[1][i] == (node ? 0 : slot));
		}
	}
	VERIFY(seen == shared);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.15.4 D16. Link the public nullable-caller fixture to the resolved
 * descriptors at the inner predicate. The physical value carriers are
 * tested separately by the ordinary public result of that query. */
PG_FUNCTION_INFO_V1(pg_gql_test_nullable_child_amendment);

Datum
pg_gql_test_nullable_child_amendment(PG_FUNCTION_ARGS)
{
	static const struct
	{
		const char *name;
		uint32		family;
		bool		nullable;
	} callers[] = {
		{"n", GQL_TYPED_NODE, false},
		{"o", GQL_TYPED_NODE, true},
		{"e", GQL_TYPED_EDGE, true}
	};
	GqlQuery   *parent;
	const GqlQuery *child;
	const GqlWorkingTypes *observed;
	GqlPatternSites pattern;
	const GqlValueType *candidate;
	const GqlValueType *observed_candidate;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parent = fixed_result_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								text_to_cstring(PG_GETARG_TEXT_PP(1)));
	VERIFY(parent->batched_fixed_match == PG_GETARG_BOOL(2));
	child = projected_exists_child(llast(parent->projections));
	VERIFY(child->npatterns == 1 && child->where && child->sites);
	VERIFY(gql_unit_child_input(&child->sites->linear.input));
	pattern = checked_predicate_sites(child, child->where);
	observed = &predicate_exists_child(child->where)->sites->linear.input;
	VERIFY(gql_material_row(observed->record));
	for (int i = 0; i < lengthof(callers); i++)
	{
		const char *name = callers[i].name;
		const GqlValueType *fixed = gql_closed_field_type(child->sites->linear.input.record, name);

		VERIFY(fixed && fixed->family == callers[i].family && fixed->nullable == callers[i].nullable);
		VERIFY(gql_closed_field_type(pattern.combined, name) == fixed);
		VERIFY(gql_closed_field_type(pattern.sanitized, name) == fixed);
		VERIFY(gql_closed_field_type(observed->record, name) == fixed);
	}
	candidate = gql_closed_field_type(pattern.inner, "c");
	VERIFY(candidate && candidate->family == GQL_TYPED_NODE && !candidate->nullable);
	VERIFY(!gql_closed_field_type(pattern.combined, "c"));
	VERIFY(!gql_closed_field_type(pattern.sanitized, "c"));
	VERIFY(gql_closed_field_type(pattern.expression.record, "c") == candidate);
	/* The rebuilt candidate type may have a different allocation. */
	observed_candidate = gql_closed_field_type(observed->record, "c");
	VERIFY(observed_candidate && !gql_type_precedence(observed_candidate, candidate));
	VERIFY(!gql_closed_field_type(observed->record, "w"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.2 and 19.4. Inspect both written children before and after
 * identical scalar probes in one fixed scope reuse a dispatch plan. */
PG_FUNCTION_INFO_V1(pg_gql_test_scalar_probe_sites);

Datum
pg_gql_test_scalar_probe_sites(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		outlined = PG_GETARG_BOOL(1);
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQueryPlan *plan;
	GqlScalarExpr *tail;
	GqlExpr    *refs[2];

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("cx", false, GetSessionUserId());
	query = parse_test_request(source);
	tail = ((GqlExpr *) linitial(query->projections))->compound;
	VERIFY(tail && tail->kind == GQL_SCALAR_COALESCE);
	while (tail->continues_conditional)
		tail = tail->right;
	VERIFY(tail->left->kind == GQL_SCALAR_NULLIF);
	refs[0] = tail->left->left->reference;
	refs[1] = tail->right->reference;
	VERIFY(refs[0] && refs[1] && refs[0]->exists_match && refs[1]->exists_match);
	VERIFY(refs[0]->exists_match->procedure_start != refs[1]->exists_match->procedure_start);
	plan = gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL);
	VERIFY(plan);
	check_linear_sites(query);
	VERIFY(gql_unit_child_input(&query->sites->return_row));
	for (int i = 0; i < lengthof(refs); i++)
	{
		const GqlExpr *ref = refs[i];
		const GqlQuery *child = ref->exists_match;
		const GqlQuerySites *sites = child->sites;
		const GqlValueType *record = child->program_input.record;
		const GqlValueType *field;
		List	   *columns;
		const GqlTypeField *result;

		VERIFY(!ref->exists_run && ref->type == BOOLOID);
		VERIFY(sites && gql_unit_child_input(&child->program_input));
		VERIFY(gql_same_working_sites(&child->program_input, &sites->composite.input));
		VERIFY(!gql_type_precedence(record, query->sites->return_row.record));
		field = gql_closed_field_type(record, "n");
		VERIFY(field && field->family == GQL_TYPED_NODE && !field->nullable);
		field = gql_closed_field_type(record, "o");
		VERIFY(field && field->family == GQL_TYPED_NODE && field->nullable);
		field = gql_closed_field_type(record, "e");
		VERIFY(field && field->family == GQL_TYPED_EDGE && field->nullable);
		VERIFY(!gql_closed_field_type(record, "w"));
		VERIFY(gql_linear_sites_match(sites) && gql_returns_working_table(&sites->composite));
		columns = gql_effective_columns(&sites->composite.output);
		VERIFY(list_length(columns) == 1);
		result = linitial(columns);
		VERIFY(!strcmp(result->name, "t") && result->type->family == GQL_TYPED_BOOL && !result->type->nullable);
		if (outlined)
		{
			List	   *batch;
			int			index = ref->exists_program_batch;

			VERIFY(index > 0 && index <= list_length(plan->exists_batches));
			VERIFY(index == refs[0]->exists_program_batch && ref->exists_program_columns);
			batch = list_nth(plan->exists_batches, index - 1);
			VERIFY(list_length(batch) == 1);
			VERIFY(gql_capture_width(linitial(batch)) == 1 + list_length(ref->exists_program_columns));
		}
		else
			VERIFY(!ref->exists_program_batch && ref->exists_sql);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §16.3 GR 4 and §14.4 GR 1. Compare the complete pattern table
 * before fixed columns are removed with the actual MATCH output. */
static void
check_pattern_preference(const List *columns, const char *names)
{
	ListCell   *cell;

	foreach(cell, columns)
	{
		const GqlTypeField *field = lfirst(cell);

		VERIFY(*names && field->name[0] == *names && !field->name[1]);
		names++;
	}
	VERIFY(!*names);
}

static void
check_pattern_boundaries(void)
{
	GqlQuery   *q;
	GqlQuery   *child;
	GqlPatternSites sites;
	GqlWorkingTypes before;
	GqlWorkingTypes *initial;
	StringInfoData source;

	q = working_query("USE ctx25 OPTIONAL MATCH (n:N) ORDER BY n MATCH (n:N) "
					  "WHERE EXISTS { RETURN n AS t } RETURN n");
	VERIFY(q->nmatch_clauses == 2);
	initial = &q->sites->linear.input;
	before = gql_linear_prefix(q, initial, q->match_clauses[0].end);
	VERIFY(before.ordered && gql_closed_field_type(before.table->element, "n")->nullable);
	sites = checked_predicate_sites(q, q->match_clauses[1].where);
	VERIFY(sites.comparable && !sites.sanitized->fields);
	VERIFY(gql_closed_field_type(sites.combined, "n")->nullable);
	VERIFY(!gql_closed_field_type(sites.inner, "n")->nullable);
	VERIFY(!gql_closed_field_type(q->sites->match.output.table->element, "n")->nullable);
	VERIFY(!gql_closed_field_type(q->sites->composite.result->element, "n")->nullable);

	q = working_query("USE ctx25 OPTIONAL MATCH (x:N),(f:N) RETURN EXISTS { "
					  "OPTIONAL MATCH (x:N),(z:N),(a:N) ORDER BY z MATCH (x:N),(a:N) "
					  "WHERE EXISTS { RETURN x AS t } RETURN z,a } AS hit");
	child = checked_exists_child(q);
	VERIFY(child->nmatch_clauses == 2);
	initial = &child->sites->linear.input;
	before = gql_linear_prefix(child, initial, child->match_clauses[0].end);
	VERIFY(before.ordered && before.has_preference);
	check_pattern_preference(before.preferred, "za");
	check_pattern_preference(gql_match_preference(child, initial, child->npatterns), "fxza");
	check_pattern_preference(child->sites->match.output.preferred, "za");
	sites = checked_predicate_sites(child, child->match_clauses[1].where);
	VERIFY(!sites.comparable && list_length(sites.sanitized->fields) == 2);
	VERIFY(gql_closed_field_type(sites.sanitized, "f") && gql_closed_field_type(sites.sanitized, "z"));
	VERIFY(gql_closed_field_type(initial->record, "x")->nullable);
	VERIFY(gql_closed_field_type(before.record, "x")->nullable);
	VERIFY(!gql_closed_field_type(child->sites->match.output.record, "x")->nullable);
	VERIFY(gql_closed_field_type(child->sites->match.output.record, "f")->nullable);
	VERIFY(gql_closed_field_type(child->sites->match.output.table->element, "z")->nullable);
	VERIFY(!gql_closed_field_type(child->sites->match.output.table->element, "a")->nullable);
	VERIFY(gql_closed_field_type(before.table->element, "a")->nullable);
	VERIFY(gql_closed_field_type(child->sites->composite.output.record, "x")->nullable);

	/* Reuse the same incoming descriptors as a new first clause.
	 * Without preference the fixed and local names sort together.
	 * Rebinding a nullable input must leave the source unchanged. */
	q = working_query("USE ctx25 MATCH (a:N) RETURN a");
	{
		GqlWorkingTypes next = gql_linear_prefix(q, &before, q->npatterns);

		VERIFY(!gql_closed_field_type(next.table->element, "a")->nullable);
		VERIFY(gql_closed_field_type(before.table->element, "a")->nullable);
		check_pattern_preference(next.preferred, "za");
	}
	before.has_preference = false;
	before.preferred = NIL;
	check_pattern_preference(gql_match_preference(q, &before, q->npatterns), "afxz");

	/* The packed name index must apply the same amendment. */
	initStringInfo(&source);
	appendStringInfoString(&source, "USE ctx25 OPTIONAL MATCH (n:N) ORDER BY n");
	for (int i = 0; i <= GQL_FIXED_PACKED_WIDTH_THRESHOLD; i++)
		appendStringInfoString(&source, " MATCH (n:N)");
	appendStringInfoString(&source, " RETURN n");
	q = working_query(source.data);
	VERIFY(q->batched_fixed_match);
	VERIFY(!gql_closed_field_type(q->sites->match.output.table->element, "n")->nullable);
}

/* §16.3 GR 6 c)–d). Both the parent record and the preceding
 * table contribute possible overlaps. A probe using none of the
 * pattern names must receive precisely the unshared fields. */
static void
check_pattern_overrides(void)
{
	const char *names[] = {"x", "f", "y", "p"};

	for (unsigned mask = 0; mask < 16; mask++)
	{
		StringInfoData source;
		GqlQuery   *parent;
		GqlQuery   *child;
		GqlPatternSites sites;
		int			retained = 0;

		initStringInfo(&source);
		appendStringInfoString(&source, "USE ctx25 MATCH (x:N),(f:N) RETURN EXISTS { "
							  "MATCH (y:N),(p:N) ORDER BY y MATCH (z:N)");
		for (int i = 0; i < lengthof(names); i++)
			if (mask & (1U << i))
				appendStringInfo(&source, ",(%s:N)", names[i]);
		appendStringInfoString(&source, " WHERE EXISTS { RETURN TRUE AS t } RETURN z } AS b");
		parent = working_query(source.data);
		child = checked_exists_child(parent);
		VERIFY(child->nmatch_clauses == 2);
		sites = checked_predicate_sites(child, child->match_clauses[1].where);
		VERIFY(list_length(sites.combined->fields) == 4);
		for (int i = 0; i < lengthof(names); i++)
		{
			const char *name = names[i];
			const GqlValueType *original = gql_closed_field_type(sites.combined, name);
			const GqlValueType *expected = mask & (1U << i) ? NULL : original;

			VERIFY(original && gql_closed_field_type(sites.sanitized, name) == expected);
			VERIFY(gql_closed_field_type(sites.expression.record, name) == expected);
			retained += expected != NULL;
		}
		VERIFY(list_length(sites.sanitized->fields) == retained);
		VERIFY(list_length(sites.expression.record->fields) == retained);
		VERIFY(list_length(child->sites->linear.input.record->fields) == 2);
		VERIFY(list_length(parent->sites->return_row.record->fields) == 2);
		VERIFY(!gql_closed_field_type(parent->sites->return_row.record, "z"));
	}
}

/* §16.3 SR 21 and 25. Both spellings of the equality expose the
 * named owner even when the subquery does not mention it. In contrast,
 * a standalone EXISTS does not restore an unreferenced overlap. */
static void
check_element_sites(void)
{
	static const char *const patterns[] = {
		"(x:N%s)",
		"(z:N)<-[x:E%s]-(w:N)",
		"(z:N)-[x:E%s]->(w:N)",
		"(z:N)-[x:E%s]-(w:N)"
	};
	static const char *const conditions[] = {
		" WHERE EXISTS { RETURN TRUE AS t }",
		" WHERE EXISTS { RETURN x AS t }",
		" WHERE x.b = (EXISTS { RETURN TRUE AS t })",
		" {b: EXISTS { RETURN TRUE AS t }}"
	};

	for (int i = 0; i < lengthof(patterns); i++)
	{
		for (int j = 0; j < lengthof(conditions); j++)
		{
			char	   *pattern = fixture_value(patterns[i], conditions[j]);
			GqlQuery   *q = working_query(psprintf("USE ctx25 OPTIONAL MATCH (f:N),%s MATCH %s RETURN TRUE AS b",
												   i ? "()-[x:E]->()" : "(x:N)", pattern));
			GqlPattern *p = &q->patterns[q->npatterns - 1];
			const GqlPredicate *predicate = i ? p->edges[0].predicate : p->nodes[0].predicate;
			GqlPatternSites sites;
			const GqlValueType *row;

			if (!predicate)
			{
				VERIFY(list_length(p->scalar_filters) == 1);
				predicate = linitial(p->scalar_filters);
			}
			sites = checked_predicate_sites(q, predicate);
			row = sites.expression.record;
			VERIFY(gql_closed_field_type(sites.combined, "x")->nullable);
			VERIFY(!gql_closed_field_type(sites.sanitized, "x"));
			VERIFY(gql_closed_field_type(row, "f")->nullable);
			VERIFY(list_length(row->fields) == (j ? 2 : 1));
			if (j)
				VERIFY(!gql_closed_field_type(row, "x")->nullable);
			else
				VERIFY(!gql_closed_field_type(row, "x"));
		}
	}
}

/* §16.3 SR 21(c), 25. Inspect both lowered comparisons of each
 * property map. The child sees its owner, never a sibling's TEMP. */
static void
check_anonymous_property_sites(void)
{
	GqlQuery   *q = working_query("USE ctx25 OPTIONAL MATCH (owner1:N) "
								  "MATCH (:N {b: EXISTS { RETURN TRUE AS owner2 }, j: EXISTS { RETURN TRUE AS t }})"
								  "-[:E {b: EXISTS { RETURN TRUE AS owner2 }, j: EXISTS { RETURN TRUE AS t }}]->"
								  "(:N {b: EXISTS { RETURN TRUE AS owner2 }, j: EXISTS { RETURN TRUE AS t }}) RETURN *");
	GqlPattern *p = &q->patterns[q->npatterns - 1];
	const GqlValueType *result = q->sites->composite.result->element;
	const char *keys[3];
	int			edges = 0;

	VERIFY(list_length(result->fields) == 1 && gql_closed_field_type(result, "owner1")->nullable);
	VERIFY(list_length(p->scalar_filters) == 3);
	for (int i = 0; i < 3; i++)
	{
		const GqlPredicate *map = list_nth(p->scalar_filters, i);
		GqlPatternSites sites = gql_pattern_sites(q, &q->sites->linear.input, q->npatterns, map);
		const GqlValueType *row = sites.expression.record;
		const GqlTypeField *owner;

		VERIFY(map->kind == GQL_PREDICATE_AND && !sites.inner->fields);
		VERIFY(list_length(sites.sanitized->fields) == 1 && gql_closed_field_type(row, "owner1")->nullable);
		VERIFY(list_length(row->fields) == 2);
		owner = linitial(row->fields);
		VERIFY(!gql_visible_binding_name(owner->name) && !owner->type->nullable);
		VERIFY(owner->type->family == GQL_TYPED_NODE || owner->type->family == GQL_TYPED_EDGE);
		edges += owner->type->family == GQL_TYPED_EDGE;
		keys[i] = owner->name;
		for (int j = 0; j < i; j++)
			VERIFY(strcmp(keys[j], keys[i]));
		for (int j = 0; j < 2; j++)
		{
			const GqlQuery *child = predicate_exists_child(j ? map->data.operands.right : map->data.operands.left);
			const GqlWorkingTypes *input = &child->sites->linear.input;

			VERIFY(gql_unit_child_input(input) && !gql_type_precedence(input->record, row));
		}
	}
	VERIFY(edges == 1);
}

static void
check_nested_property_sites(void)
{
	GqlQuery   *q = working_query("USE ctx25 MATCH (:N {b: EXISTS { "
								  "MATCH ()-[:E {b: EXISTS { RETURN TRUE AS t }}]->() RETURN TRUE AS ok }}) "
								  "RETURN TRUE AS v");
	const GqlPredicate *map = linitial(q->patterns[0].scalar_filters);
	const GqlQuery *child = predicate_exists_child(map);
	GqlPatternSites outer = checked_predicate_sites(q, map);
	GqlPatternSites inner = checked_predicate_sites(child, linitial(child->patterns[0].scalar_filters));
	const GqlTypeField *owner;
	const GqlValueType *row = inner.expression.record;
	int			edges = 0;
	ListCell   *cell;

	VERIFY(!outer.inner->fields && !inner.inner->fields && !outer.sanitized->fields);
	VERIFY(list_length(outer.expression.record->fields) == 1);
	owner = linitial(outer.expression.record->fields);
	VERIFY(owner->type->family == GQL_TYPED_NODE && !owner->type->nullable);
	VERIFY(!gql_type_precedence(outer.expression.record, inner.sanitized));
	VERIFY(list_length(row->fields) == 2 && gql_closed_field_type(row, owner->name)->family == GQL_TYPED_NODE);
	foreach(cell, row->fields)
	{
		const GqlTypeField *field = lfirst(cell);

		VERIFY(!gql_visible_binding_name(field->name) && !field->type->nullable);
		edges += field->type->family == GQL_TYPED_EDGE;
	}
	VERIFY(edges == 1);
}

PG_FUNCTION_INFO_V1(pg_gql_test_pattern_sites);

Datum
pg_gql_test_pattern_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *parent;
	GqlQuery   *child;
	GqlPatternSites sites;
	const GqlValueType *row;
	const GqlValueType *field;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	check_element_sites();
	check_anonymous_property_sites();
	check_nested_property_sites();
	check_pattern_boundaries();
	check_pattern_overrides();
	/* Equal complete headings can include no names or two names in a
	 * different order. A first named MATCH has different operands. */
	parent = working_query("USE ctx25 MATCH () WHERE EXISTS { RETURN TRUE AS t } RETURN TRUE AS b");
	sites = checked_predicate_sites(parent, parent->where);
	VERIFY(sites.comparable && !sites.combined->fields && !sites.inner->fields);
	parent = working_query("USE ctx25 MATCH (x:N),(y:N) MATCH (y),(x) "
						   "WHERE EXISTS { RETURN x AS t } RETURN TRUE AS b");
	VERIFY(parent->nmatch_clauses == 2);
	sites = gql_pattern_sites(parent, &parent->sites->linear.input, parent->match_clauses[0].end, NULL);
	VERIFY(!sites.comparable && !sites.combined->fields && list_length(sites.inner->fields) == 2);
	sites = checked_predicate_sites(parent, parent->match_clauses[1].where);
	VERIFY(sites.comparable && !sites.sanitized->fields);
	VERIFY(list_length(sites.expression.record->fields) == 1);
	VERIFY(gql_closed_field_type(sites.expression.record, "x"));

	/* x is a fixed name and y a prior column. Both are redeclared;
	 * only x and z occur in the predicate. The remaining fixed name f
	 * and prior column p survive. The child never inherits the sort. */
	parent = working_query("USE ctx25 MATCH (x:N),(f:N) RETURN EXISTS { "
						   "MATCH (y:N),(p:N) ORDER BY y.v MATCH (x),(y),(z) "
						   "WHERE EXISTS { RETURN x.v+z.v AS k } RETURN z } AS b");
	child = checked_exists_child(parent);
	VERIFY(child->nmatch_clauses == 2);
	sites = checked_predicate_sites(child, child->match_clauses[1].where);
	VERIFY(!sites.comparable && list_length(sites.combined->fields) == 4);
	VERIFY(list_length(sites.inner->fields) == 3 && gql_closed_field_type(sites.inner, "z"));
	VERIFY(!gql_closed_field_type(sites.combined, "z"));
	VERIFY(list_length(sites.sanitized->fields) == 2);
	VERIFY(gql_closed_field_type(sites.sanitized, "f") && gql_closed_field_type(sites.sanitized, "p"));
	row = sites.expression.record;
	VERIFY(list_length(row->fields) == 4 && !gql_closed_field_type(row, "y"));
	VERIFY(gql_closed_field_type(row, "x") && gql_closed_field_type(row, "z"));

	/* A failed optional lookup cannot null-extend an existing fixed
	 * reference when a later WHERE opens another child context. */
	parent = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { OPTIONAL MATCH (n:Missing) "
						   "MATCH (m:N) WHERE EXISTS { RETURN n AS z } RETURN m } AS b");
	child = checked_exists_child(parent);
	VERIFY(child->nmatch_clauses == 2);
	sites = checked_predicate_sites(child, child->match_clauses[1].where);
	field = gql_closed_field_type(sites.expression.record, "n");
	VERIFY(field && field->family == GQL_TYPED_NODE && !field->nullable);
	VERIFY(field == gql_closed_field_type(child->sites->linear.input.record, "n"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §19.4. Compare the bound used by the SQL generator with the
 * actual page size, including the boundary where offset + limit
 * would overflow. Inspect all five switches of the MATCH gate. */
static void
check_exists_page(void)
{
	static const int64 bounds[] = {-1, 0, 1, 2, 127, INT32_MAX, INT64_MAX - 1, INT64_MAX};
	GqlQuery   *query = palloc0_object(GqlQuery);
	GqlQueryPlan *plan = palloc0_object(GqlQueryPlan);

	for (int n = 1; n < lengthof(bounds); n++)
		for (int o = 1; o < lengthof(bounds); o++)
			for (int l = 0; l < lengthof(bounds); l++)
			{
				int64		rows = gql_page_size(bounds[n], bounds[o], bounds[l]);
				int64		threshold = gql_exists_threshold(bounds[o], bounds[l]);

				VERIFY((bounds[n] > threshold) == (rows > 0));
			}
	for (int mask = 0; mask < 32; mask++)
	{
		plan->request_semantics = (mask & 1) != 0;
		query->distinct = (mask & 2) != 0;
		query->has_scalar_where = (mask & 4) != 0;
		query->is_select = (mask & 8) != 0;
		query->quantified = (mask & 16) != 0;
		VERIFY(complete_distinct_match(query, plan) == (mask == 7));
	}
	pfree(plan);
	pfree(query);
}

/* §14.12 SR 27. Only grouping names and inherited fields
 * survive into the second RETURN. A grouping item itself still
 * evaluates on the complete input row (§14.11 GR 3 a) i)). */
PG_FUNCTION_INFO_V1(pg_gql_test_grouped_children);

Datum
pg_gql_test_grouped_children(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *q;
	GqlQuery   *child;
	const GqlValueType *fixed;
	const GqlValueType *n;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	VERIFY(!gql_legacy_select_grouping);
	q = working_query("SELECT EXISTS { RETURN n AS x } AS hit,COUNT(*) AS c "
					  "FROM ctx25 MATCH (n:N),(m:N) GROUP BY n");
	child = checked_exists_child(q);
	fixed = child->sites->projection.input.record;
	VERIFY(list_length(fixed->fields) == 1 && !gql_closed_field_type(fixed, "m"));
	n = gql_closed_field_type(fixed, "n");
	VERIFY(n && n->family == GQL_TYPED_NODE && !n->nullable);
	VERIFY(gql_closed_field_type(child->sites->composite.result->element, "x") == n);
	q = working_query("SELECT EXISTS { RETURN n AS x } AS hit,COUNT(*) AS c "
					  "FROM ctx25 OPTIONAL MATCH (n:Missing) GROUP BY n");
	child = checked_exists_child(q);
	n = gql_closed_field_type(child->sites->projection.input.record, "n");
	VERIFY(n && n->family == GQL_TYPED_NODE && n->nullable);
	q = working_query("SELECT EXISTS { RETURN TRUE AS n } AS hit,COUNT(*) AS c "
					  "FROM ctx25 MATCH (n:N) GROUP BY ()");
	child = checked_exists_child(q);
	VERIFY(child->sites->projection.input.record->fields == NIL);
	q = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { SELECT EXISTS { RETURN n AS z } "
					  "AS hit,COUNT(*) AS c FROM ctx25 MATCH (m:N) GROUP BY () } AS outer_hit");
	child = checked_exists_child(q);
	fixed = checked_exists_child(child)->sites->projection.input.record;
	VERIFY(list_length(fixed->fields) == 1 && gql_closed_field_type(fixed, "n"));
	q = working_query("USE ctx25 MATCH (n:N),(m:N) RETURN EXISTS { RETURN TRUE AS ok } AS v,"
					  "COUNT(*) AS c GROUP BY v");
	fixed = checked_exists_child(q)->sites->projection.input.record;
	VERIFY(gql_closed_field_type(fixed, "n") && gql_closed_field_type(fixed, "m"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

static void
check_empty_heading_values(const char *source, const GqlQuery *query,
						   int rows, bool null_only, bool parent, bool hit)
{
	Oid			argtype = TEXTOID;
	Datum		argument = CStringGetTextDatum(source);

	VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1) UNION ALL SELECT FROM gql.flag($1,'ctx25')",
							 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT && SPI_processed == 0);
	/* Compare the native image with the public scalar adapter. Neither
	 * execution supplies a narrowing SQL type modifier. */
	for (int adapted = 0; adapted < 2; adapted++)
	{
		StringInfoData sql;
		ListCell   *cell;

		initStringInfo(&sql);
		appendStringInfoString(&sql, "SELECT * FROM gql.request($1) t(");
		foreach(cell, query->projections)
		{
			const GqlExpr *expr = lfirst(cell);
			int			col = foreach_current_index(cell) - parent;
			Oid			type = expr->type;

			if (adapted)
			{
				if (col < 0 || null_only || col == 1)
					type = BOOLOID;
				else
					type = col == 0 ? NUMERICOID : TEXTOID;
			}
			appendStringInfo(&sql, "%s%s %s", cell == list_head(query->projections) ? "" : ",",
							 quote_identifier(expr->alias), format_type_be_qualified(type));
		}
		appendStringInfoChar(&sql, ')');
		VERIFY(SPI_execute_with_args(sql.data, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
		VERIFY(SPI_processed == rows && SPI_tuptable->tupdesc->natts == (null_only ? 1 : 4) + parent);
		for (uint64 row = 0; row < SPI_processed; row++)
		{
			HeapTuple	tuple = SPI_tuptable->vals[row];
			TupleDesc	desc = SPI_tuptable->tupdesc;

			for (int index = 0; index < desc->natts; index++)
			{
				int			col = index - parent;
				Oid			type = TupleDescAttr(desc, index)->atttypid;
				bool		isnull;
				Datum		value = SPI_getbinval(tuple, desc, index + 1, &isnull);
				JsonbValue	scalar;

				if (null_only || col == 1 || col == 3)
				{
					VERIFY(isnull);
					continue;
				}
				VERIFY(!isnull);
				if (type == JSONBOID)
					VERIFY(JsonbExtractScalar(&DatumGetJsonbP(value)->root, &scalar));
				else if (type == gql_type_oid("property_scalar"))
				{
					GqlPropertyScalar frame;

					gql_decode_property_scalar(DatumGetByteaP(value), &frame);
					VERIFY(col != 0 || frame.kind == GQL_PROPERTY_INT || frame.kind == GQL_PROPERTY_EXACT);
					VERIFY(JsonbExtractScalar(&gql_property_frame_to_jsonb(value)->root, &scalar));
				}
				else if (type == NUMERICOID)
				{
					scalar.type = jbvNumeric;
					scalar.val.numeric = DatumGetNumeric(value);
				}
				else if (type == TEXTOID)
				{
					text	   *string = DatumGetTextPP(value);

					scalar.type = jbvString;
					scalar.val.string.val = VARDATA_ANY(string);
					scalar.val.string.len = VARSIZE_ANY_EXHDR(string);
				}
				else
				{
					VERIFY(type == BOOLOID);
					scalar.type = jbvBool;
					scalar.val.boolean = DatumGetBool(value);
				}
				if (col < 0)
					VERIFY(scalar.type == jbvBool && scalar.val.boolean == hit);
				else if (col == 0)
					VERIFY(scalar.type == jbvNumeric &&
						   !strcmp(DatumGetCString(DirectFunctionCall1(numeric_out,
																	NumericGetDatum(scalar.val.numeric))), "7"));
				else
					VERIFY(scalar.type == jbvString && scalar.val.string.len == 2 &&
						   !memcmp(scalar.val.string.val, "xy", 2));
			}
		}
		pfree(sql.data);
	}
}

/* Keep the generated request and its expected reachability together.
 * The SQL caller can end the transaction after each execution error. */
static void
queue_child_division(const char *source, bool reached)
{
	Oid			types[] = {TEXTOID, BOOLOID};
	Datum		values[] = {CStringGetTextDatum(source), BoolGetDatum(reached)};

	VERIFY(SPI_execute_with_args("INSERT INTO pg_temp.child_divisions (source, reached) VALUES ($1, $2)",
								 2, types, values, NULL, false, 0) == SPI_OK_INSERT);
}

/* §§4.8.1, 16.3 SR 18–20 and 19.4. Every incoming and pattern
 * heading is empty; named MATCH cannot establish this minimum path. */
static void
check_empty_heading_exists(void)
{
	static const struct
	{
		const char *source;
		int			rows;
	} inputs[] = {{"", 1}, {"MATCH (:N) ", 2}, {"MATCH (:Missing) ", 0}};
	static const char *const names[] = {"z", "a", "m", "b"};
	static const uint32 families[] = {GQL_TYPED_DEC, GQL_TYPED_BOOL, GQL_TYPED_STRING, GQL_TYPED_STRING};
	static const char mixed[] =
		"7 AS z,UNKNOWN AS a,'xy' AS m,CASE WHEN FALSE THEN 'x' END AS b";

	for (int layout = 0; layout < 2; layout++)
		for (int c = 0; c < lengthof(inputs); c++)
		{
			const char *body = psprintf("%sRETURN %s", inputs[c].source, layout ? "NULL AS v" : mixed);
			GqlQuery   *reference = fixed_result_query("ctx25", body);

			check_empty_heading_values(body, reference, inputs[c].rows, layout != 0, false, false);
			for (int r = 0; r < lengthof(inputs); r++)
			{
				const char *source = psprintf("%sRETURN EXISTS { %s } AS hit,%s",
											 inputs[r].source, body, mixed);
				GqlQuery   *query = fixed_result_query("ctx25", source);
				GqlQuery   *child = checked_exists_child(query);
				const GqlExpr *probe = linitial(query->projections);
				const GqlQuery *reads[] = {query, child};

				if (probe->kind == GQL_EXPR_COMPOUND)
					probe = probe->compound->reference;
				VERIFY(probe && probe->kind == GQL_EXPR_EXISTS && probe->exists_sql);
				VERIFY(!probe->exists_run && !probe->exists_run_member);
				VERIFY(!gql_type_precedence(child->sites->composite.result, reference->sites->composite.result));
				for (int i = 0; i < lengthof(reads); i++)
				{
					const GqlQuerySites *sites = reads[i]->sites;
					int			columns = i ? (layout ? 1 : 4) : 5;

					VERIFY(gql_unit_child_input(&sites->composite.input));
					VERIFY(!sites->composite.input.record->fields);
					VERIFY(!sites->projection.input.record->fields &&
						   !sites->projection.input.table->element->fields && !sites->return_row.record->fields);
					VERIFY(gql_omitted_type(sites->projection.result));
					VERIFY(gql_returns_working_table(&sites->composite));
					VERIFY(sites->projection.output.table == sites->composite.result);
					VERIFY(sites->projection.output.has_preference && sites->composite.output.has_preference);
					VERIFY(list_length(sites->composite.output.preferred) == columns &&
						   list_length(sites->composite.result->element->fields) == columns);
					VERIFY(!sites->expression.output.record && !sites->expression.output.table);
				}
				for (int i = 0; i < lengthof(names); i++)
				{
					const GqlValueType *field = checked_result_field(query, names[i], families[i],
																	 i == 1 || i == 3, i ? -1 : 0);
					const GqlTypeField *column = list_nth(query->sites->composite.output.preferred, i + 1);

					VERIFY(!strcmp(column->name, names[i]));
					if (!layout)
					{
						VERIFY(!gql_type_precedence(field, checked_result_field(child, names[i], families[i],
																		   i == 1 || i == 3, i ? -1 : 0)));
						column = list_nth(child->sites->composite.output.preferred, i);
						VERIFY(!strcmp(column->name, names[i]));
					}
				}
				if (layout)
				{
					checked_result_field(child, "v", GQL_TYPED_BOOL, true, -1);
					VERIFY(!strcmp(((GqlTypeField *) linitial(child->sites->composite.output.preferred))->name, "v"));
				}
				checked_result_field(query, "hit", GQL_TYPED_BOOL, false, -1);
				VERIFY(!strcmp(((GqlTypeField *) linitial(query->sites->composite.output.preferred))->name, "hit"));
				check_empty_heading_values(source, query, inputs[r].rows, false, true, inputs[c].rows > 0);
			}
		}
	/* A nonempty EXISTS must complete RETURN, not merely count
	 * pattern rows. Neither an empty child nor an empty caller reaches it. */
	for (int c = 0; c < lengthof(inputs); c++)
		for (int r = 0; r < lengthof(inputs); r++)
		{
			const char *source = psprintf("%sRETURN EXISTS { %sRETURN 1/0 AS bad } AS hit",
										 inputs[r].source, inputs[c].source);

			queue_child_division(source, inputs[r].rows && inputs[c].rows);
		}
}

/* Compare lexical RETURN headings independently of the representative
 * witness plan, including occurrences without physical sites. */
static void
check_empty_heading_shared_exists(void)
{
	static const struct
	{
		const char *prefix;
		int			rows;
	} roots[] = {{"", 1}, {"MATCH (:N) ", 2}, {"MATCH (:Missing) ", 0}};
	static const struct
	{
		const char *first;
		const char *second;
		bool		unit;
	} forms[] = {
		{"RETURN FALSE AS z,7 AS a,CASE WHEN FALSE THEN 'x' END AS m",
		 "RETURN TRUE AS a,8 AS z,CASE WHEN TRUE THEN 'y' ELSE NULL END AS b", true},
		{"MATCH (:Missing) RETURN FALSE AS z,7 AS a,CASE WHEN FALSE THEN 'x' END AS m",
		 "MATCH (:N) RETURN TRUE AS a,8 AS z,CASE WHEN TRUE THEN 'y' ELSE NULL END AS b", false}
	};
	Oid			argtype = TEXTOID;

	for (int f = 0; f < lengthof(forms); f++)
		for (int side = 0; side < 2; side++)
		{
			Datum		argument = CStringGetTextDatum(side ? forms[f].second : forms[f].first);
			const char *sql = side ?
				"SELECT * FROM gql.request($1) t(a boolean,z numeric,b text)" :
				"SELECT * FROM gql.request($1) t(z boolean,a numeric,m text)";
			int			rows = forms[f].unit ? 1 : side ? 2 : 0;

			VERIFY(SPI_execute_with_args(sql, 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
			VERIFY(SPI_processed == rows);
			for (uint64 row = 0; row < SPI_processed; row++)
			{
				bool		isnull;
				Datum		value = SPI_getbinval(SPI_tuptable->vals[row], SPI_tuptable->tupdesc, 1, &isnull);

				VERIFY(!isnull && DatumGetBool(value) == (side != 0));
				value = SPI_getbinval(SPI_tuptable->vals[row], SPI_tuptable->tupdesc, 2, &isnull);
				VERIFY(!isnull && !strcmp(DatumGetCString(DirectFunctionCall1(numeric_out, value)), side ? "8" : "7"));
				value = SPI_getbinval(SPI_tuptable->vals[row], SPI_tuptable->tupdesc, 3, &isnull);
				VERIFY(isnull == (side == 0));
				if (!isnull)
					VERIFY(!strcmp(text_to_cstring(DatumGetTextPP(value)), "y"));
			}
		}

	for (int f = 0; f < lengthof(forms); f++)
		for (int r = 0; r < lengthof(roots); r++)
		{
			char	   *arms = psprintf("WHEN EXISTS { %s } AND FALSE THEN FALSE "
										"WHEN EXISTS { %s } THEN TRUE ", forms[f].first, forms[f].second);
			StringInfoData sql;
			char	   *control;
			GqlQuery   *query;
			List	   *occurrences;
			List	   *references;
			ListCell   *cell;

			initStringInfo(&sql);
			appendStringInfo(&sql, "%sRETURN CASE ", roots[r].prefix);
			for (int i = 0; i < 90; i++)
				appendStringInfoString(&sql, arms);
			appendStringInfoString(&sql, "ELSE FALSE END AS v");
			control = psprintf("%sRETURN CASE %s ELSE FALSE END AS v", roots[r].prefix, arms);
			/* Keep the occurrences from the actual planned tree, before compaction. */
			{
				GqlGraphRef working = gql_validate_query_graph("ctx25", false, GetSessionUserId());

				query = parse_test_request(sql.data);
				occurrences = case_exists_occurrences(linitial(query->projections));
				VERIFY(list_length(occurrences) == 180);
				VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
			}
			check_linear_sites(query);
			references = case_exists_occurrences(linitial(fixed_result_query("ctx25", control)->projections));
			VERIFY(list_length(references) == 2 && ((GqlExpr *) linitial(occurrences))->exists_run);
			{
				const GqlQuery *first = ((GqlExpr *) linitial(references))->exists_match;
				const GqlQuery *second = ((GqlExpr *) lsecond(references))->exists_match;

				checked_result_field(first, "z", GQL_TYPED_BOOL, false, -1);
				checked_result_field(first, "a", GQL_TYPED_DEC, false, 0);
				checked_result_field(first, "m", GQL_TYPED_STRING, true, -1);
				checked_result_field(second, "a", GQL_TYPED_BOOL, false, -1);
				checked_result_field(second, "z", GQL_TYPED_DEC, false, 0);
				checked_result_field(second, "b", GQL_TYPED_STRING, true, -1);
			}
			foreach(cell, occurrences)
			{
				int			index = foreach_current_index(cell);
				const GqlExpr *probe = lfirst(cell);
				const GqlQuery *child = probe->exists_match;
				const GqlQuerySites *sites = child->sites;
				const GqlQuerySites *expected =
					((const GqlExpr *) list_nth(references, index % 2))->exists_match->sites;

				VERIFY(expected && !child->exists_graph_pattern);
				VERIFY(!((const GqlExpr *) list_nth(references, index % 2))->exists_run);
				VERIFY(probe->exists_run_member == (index != 0));
				if (!sites)
				{
					/* A deferred lexical MATCH has not acquired physical sites. */
					VERIFY(!forms[f].unit && index >= 2 && !child->program_input.record);
					continue;
				}
				VERIFY(gql_unit_child_input(&sites->composite.input));
				VERIFY(!sites->composite.input.record->fields && gql_linear_sites_match(sites));
				VERIFY(gql_omitted_type(sites->projection.result));
				VERIFY(gql_returns_working_table(&sites->composite));
				VERIFY(!gql_type_precedence(sites->composite.result, expected->composite.result));
				{
					ListCell   *actual;
					ListCell   *wanted;

					VERIFY(list_length(sites->composite.output.preferred) == 3);
					forboth(actual, sites->composite.output.preferred,
							wanted, expected->composite.output.preferred)
					{
						const GqlTypeField *a = lfirst(actual);
						const GqlTypeField *b = lfirst(wanted);

						VERIFY(!strcmp(a->name, b->name) && !gql_type_precedence(a->type, b->type));
					}
				}
			}
			for (int i = 0; i < 2; i++)
			{
				const char *source = i ? control : sql.data;
				Datum		argument = CStringGetTextDatum(source);

				VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1) UNION ALL SELECT FROM gql.flag($1,'ctx25')",
										 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT &&
					   SPI_processed == 0);
				VERIFY(SPI_execute_with_args("SELECT * FROM gql.request($1) t(v boolean)",
										 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
				VERIFY(SPI_processed == roots[r].rows);
				for (uint64 row = 0; row < SPI_processed; row++)
				{
					bool		isnull;
					Datum		value = SPI_getbinval(SPI_tuptable->vals[row], SPI_tuptable->tupdesc, 1, &isnull);

					VERIFY(!isnull && DatumGetBool(value));
				}
			}
		}

	for (int f = 0; f < 2; f++)
		for (int r = 0; r < lengthof(roots); r++)
		{
			const char *body = f ? "MATCH (:N) " : "";
			char	   *arms = psprintf("WHEN EXISTS { %sRETURN 1/1 AS z } AND FALSE THEN FALSE "
										"WHEN EXISTS { %sRETURN 1/0 AS a } THEN TRUE ", body, body);
			StringInfoData source;

			initStringInfo(&source);
			appendStringInfo(&source, "%sRETURN CASE ", roots[r].prefix);
			for (int i = 0; i < 90; i++)
				appendStringInfoString(&source, arms);
			appendStringInfoString(&source, "ELSE FALSE END AS v");
			{
				Datum		argument = CStringGetTextDatum(source.data);
				GqlGraphRef working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
				GqlQuery   *query = parse_test_request(source.data);
				List	   *occurrences = case_exists_occurrences(linitial(query->projections));
				const GqlExpr *first = linitial(occurrences);
				const GqlExpr *second = lsecond(occurrences);

				VERIFY(list_length(occurrences) == 180);
				VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
				VERIFY(first->exists_run && second->exists_run_member);
				VERIFY(first->exists_match->sites);
				if (!second->exists_match->sites)
					VERIFY(f && !second->exists_match->program_input.record);
				VERIFY(SPI_execute_with_args("SELECT FROM gql.flag($1) UNION ALL SELECT FROM gql.flag($1,'ctx25')",
										 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT &&
					   SPI_processed == 0);
			}
			queue_child_division(source.data, roots[r].rows > 0);
			arms = psprintf("WHEN EXISTS { %sRETURN 1/1 AS z } THEN TRUE "
							"WHEN EXISTS { %sRETURN 1/0 AS a } THEN FALSE ", body, body);
			resetStringInfo(&source);
			appendStringInfo(&source, "%sRETURN CASE ", roots[r].prefix);
			for (int i = 0; i < 90; i++)
				appendStringInfoString(&source, arms);
			appendStringInfoString(&source, "ELSE FALSE END AS v");
			{
				Datum		argument = CStringGetTextDatum(source.data);

				VERIFY(SPI_execute_with_args("SELECT * FROM gql.request($1) t(v boolean)",
										 1, &argtype, &argument, NULL, false, 0) == SPI_OK_SELECT);
				VERIFY(SPI_processed == roots[r].rows);
				for (uint64 row = 0; row < SPI_processed; row++)
				{
					bool		isnull;
					Datum		value = SPI_getbinval(SPI_tuptable->vals[row], SPI_tuptable->tupdesc, 1, &isnull);

					VERIFY(!isnull && DatumGetBool(value));
				}
			}
		}
}

PG_FUNCTION_INFO_V1(pg_gql_test_child_sites);

Datum
pg_gql_test_child_sites(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *q;
	GqlQuery   *child;
	GqlQuery   *grandchild;
	const GqlValueType *fixed;
	const GqlValueType *local;

	check_exists_page();
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	check_empty_heading_exists();
	check_empty_heading_shared_exists();
	q = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { MATCH (n),(m) "
					  "RETURN EXISTS { MATCH (n),(r) RETURN r } AS z } AS hit");
	child = checked_exists_child(q);
	fixed = child->sites->projection.input.record;
	local = child->sites->projection.input.table->element;
	VERIFY(list_length(fixed->fields) == 1 && gql_closed_field_type(fixed, "n"));
	VERIFY(list_length(local->fields) == 1 && gql_closed_field_type(local, "m"));
	grandchild = checked_exists_child(child);
	fixed = grandchild->sites->projection.input.record;
	local = grandchild->sites->projection.input.table->element;
	VERIFY(list_length(fixed->fields) == 2 && gql_closed_field_type(fixed, "n") && gql_closed_field_type(fixed, "m"));
	VERIFY(list_length(local->fields) == 1 && gql_closed_field_type(local, "r"));
	VERIFY(!gql_closed_field_type(q->sites->projection.input.table->element, "r"));
	q = working_query("USE ctx25 OPTIONAL MATCH (n:Missing) RETURN EXISTS { RETURN n AS x } AS hit");
	child = checked_exists_child(q);
	fixed = child->sites->projection.input.record;
	VERIFY(gql_closed_field_type(fixed, "n") && gql_closed_field_type(fixed, "n")->nullable);
	VERIFY(gql_closed_field_type(child->sites->composite.result->element, "x") == gql_closed_field_type(fixed, "n"));
	q = working_query("USE ctx25 MATCH p=(n:N) RETURN EXISTS { (n) } AS hit");
	child = checked_exists_child(q);
	fixed = child->sites->projection.input.record;
	VERIFY(list_length(fixed->fields) == 2 && gql_closed_field_type(fixed, "p") && gql_closed_field_type(fixed, "n"));
	VERIFY(!child->sites->projection.input.table->element->fields);
	VERIFY(list_length(child->sites->composite.result->element->fields) == 1);
	VERIFY(((GqlTypeField *) linitial(child->sites->composite.result->element->fields))->type->family == GQL_TYPED_BOOL);

	/* §19.4 SR 2. Identical private slot spellings can be resolved
	 * through distinct child tables. Neither slot reaches RETURN. */
	q = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { (n) } AS hit, "
					  "EXISTS { (n:Missing) } AS absent");
	{
		const GqlValueType *first_result = NULL;
		const GqlValueType *published = q->sites->composite.result->element;
		ListCell   *cell;

		VERIFY(list_length(q->projections) == 2 && list_length(published->fields) == 2);
		VERIFY(gql_closed_field_type(published, "hit") && gql_closed_field_type(published, "absent"));
		foreach(cell, q->projections)
		{
			const GqlExpr *expr = lfirst(cell);
			const GqlValueType *result;
			const GqlTypeField *field;

			if (expr->kind == GQL_EXPR_COMPOUND && expr->compound)
				expr = expr->compound->reference;
			VERIFY(expr && expr->kind == GQL_EXPR_EXISTS && expr->exists_match && expr->exists_match->sites);
			result = expr->exists_match->sites->composite.result;
			VERIFY(result != first_result && list_length(result->element->fields) == 1);
			field = linitial(result->element->fields);
			VERIFY(field->name[0] == GQL_PRIVATE_PREFIX[0] &&
				   field->type->family == GQL_TYPED_BOOL && !field->type->nullable);
			VERIFY(!gql_closed_field_type(published, field->name));
			first_result = result;
		}
	}
	/* §14.12. A correlated SELECT reads its fixed row before
	 * assigning any result names. A FROM alias shadows it locally. */
	q = working_query("SELECT EXISTS { SELECT n FROM ctx25 MATCH (n:N) } AS hit FROM ctx25 MATCH (n:N)");
	child = checked_exists_child(q);
	fixed = child->sites->projection.input.record;
	local = child->sites->composite.result->element;
	VERIFY(gql_closed_field_type(fixed, "n") && gql_closed_field_type(fixed, "n")->family == GQL_TYPED_NODE);
	VERIFY(gql_disjoint_record_types(fixed, local) && list_length(local->fields) == 1);
	VERIFY(((GqlTypeField *) linitial(local->fields))->type == gql_closed_field_type(fixed, "n"));
	q = working_query("SELECT EXISTS { SELECT n AS y FROM { SELECT TRUE AS z,FALSE AS n,TRUE AS a } } "
					  "AS hit FROM ctx25 MATCH (n:N)");
	child = first_exists_child(q);
	VERIFY(child && child->select_input);
	VERIFY(child->program_input.record);
	VERIFY(child->select_input->program_input.record);
	VERIFY(child->select_input->sites);
	VERIFY(child->sites);
	check_linear_sites(child);
	check_linear_sites(child->select_input);
	fixed = child->select_input->sites->projection.input.record;
	VERIFY(gql_closed_field_type(fixed, "n") && gql_closed_field_type(fixed, "n")->family == GQL_TYPED_NODE);
	VERIFY(!gql_closed_field_type(child->sites->projection.input.record, "n"));
	local = child->sites->projection.input.table->element;
	VERIFY(gql_closed_field_type(local, "n") && gql_closed_field_type(local, "n")->family == GQL_TYPED_BOOL);
	VERIFY(gql_closed_field_type(child->sites->composite.result->element, "y") == gql_closed_field_type(local, "n"));
	VERIFY(list_length(child->sites->projection.input.preferred) == 3);
	VERIFY(!strcmp(((GqlTypeField *) lsecond(child->sites->projection.input.preferred))->name, "n"));

	q = working_query("USE ctx25 SELECT EXISTS { MATCH (x)-[f]->{1,2}(y) RETURN x } AS hit "
					  "FROM ctx25 OPTIONAL MATCH (n)-[e]->{1,2}(m)");
	child = checked_exists_child(q);
	fixed = gql_closed_field_type(child->sites->projection.input.record, "e");
	local = gql_closed_field_type(child->sites->projection.input.table->element, "f");
	VERIFY(fixed && fixed->family == GQL_TYPED_LIST && fixed->group && fixed->nullable);
	VERIFY(local && local->family == GQL_TYPED_LIST && local->group && !local->nullable);
	VERIFY(fixed->element->family == GQL_TYPED_EDGE && local->element->family == GQL_TYPED_EDGE);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.2 and 4.13.3. FILTER before MATCH operates on a unit
 * table, independently of the outer binding and later local MATCH. */
PG_FUNCTION_INFO_V1(pg_gql_test_child_filter_row);

Datum
pg_gql_test_child_filter_row(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *parent;
	GqlQuery   *child;
	const GqlQuerySites *leading;
	const GqlValueType *columns;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parent = working_query("USE ctx25 MATCH (n:N) RETURN EXISTS { "
						   "FILTER n.v=2 MATCH (m:N) RETURN m AS x } AS hit");
	child = checked_exists_child(parent);
	VERIFY(child->select_input && child->select_input->sites);
	leading = child->select_input->sites;
	VERIFY(gql_unit_child_input(&leading->linear.input));
	VERIFY(gql_returns_working_table(&leading->composite));
	VERIFY(!leading->composite.result->element->fields);
	VERIFY(gql_closed_field_type(leading->linear.input.record, "n"));
	VERIFY(!gql_closed_field_type(leading->linear.input.record, "m"));
	VERIFY(child->sites->linear.input.table == leading->composite.result);
	columns = child->sites->composite.result->element;
	VERIFY(list_length(columns->fields) == 1 &&
		   gql_closed_field_type(columns, "x")->family == GQL_TYPED_NODE);

	/* OPTIONAL CALL changes its output field to nullable without
	 * changing the closed row heading or the caller's input field. */
	for (int optional = 0; optional < 2; optional++)
	{
		const GqlStatementTypes *projection;
		const GqlValueType *node;
		const GqlValueType *item;

		parent = working_query(psprintf("USE ctx25 MATCH (n:N) %sCALL (n) { "
									   "FILTER n.v=2 RETURN TRUE AS item } RETURN n AS x,item AS chosen",
									   optional ? "OPTIONAL " : ""));
		projection = &parent->sites->projection;
		columns = projection->input.table->element;
		VERIFY(gql_material_row(columns));
		VERIFY(list_length(columns->fields) == 2);
		node = gql_closed_field_type(columns, "n");
		item = gql_closed_field_type(columns, "item");
		VERIFY(node && node->family == GQL_TYPED_NODE && !node->nullable);
		VERIFY(item && item->family == GQL_TYPED_BOOL && item->nullable == (optional != 0));
		VERIFY(checked_result_field(parent, "x", GQL_TYPED_NODE, false, -1) == node);
		VERIFY(checked_result_field(parent, "chosen", GQL_TYPED_BOOL, optional != 0, -1) == item);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §9.2 SR 10–12. A child NEXT keeps its incoming record and uses
 * the previous result descriptor as the next working table. */
PG_FUNCTION_INFO_V1(pg_gql_test_child_next_rows);

Datum
pg_gql_test_child_next_rows(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlQuery   *parent;
	GqlQuery   *child;
	const GqlQuery *source;
	const GqlWorkingTypes *input;
	const GqlValueType *field;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parent = working_query("USE ctx25 OPTIONAL MATCH (n:Missing) RETURN EXISTS { "
						   "RETURN n AS x NEXT MATCH (m:N) WHERE x IS NULL RETURN m AS r } AS hit");
	child = first_exists_child(parent);
	VERIFY(child && child->sites && gql_unit_child_input(&child->program_input));
	source = child->select_input;
	VERIFY(source && source->nested_next_result && source->sites);
	VERIFY(gql_unit_child_input(&source->sites->linear.input));
	input = &child->sites->linear.input;
	VERIFY(input->record == source->sites->linear.input.record);
	VERIFY(input->table == source->sites->composite.result);
	field = gql_closed_field_type(input->record, "n");
	VERIFY(field && field->family == GQL_TYPED_NODE && field->nullable);
	VERIFY(gql_closed_field_type(input->table->element, "x") == field);
	VERIFY(!gql_closed_field_type(input->record, "x"));
	VERIFY(!gql_closed_field_type(input->table->element, "m"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

static GqlValueType *
test_scalar_property_domain(const char *name)
{
	static const struct
	{
		const char *name;
		int			first;
		int			second;
	} domains[] = {
		{"DECIMAL(147455,16383) | FLOAT64", 16383, -1},
		{"DECIMAL(132072,1000) | FLOAT64", 1000, -1},
		{"DECIMAL(132073,1001) | FLOAT64", 1001, -1},
		{"DECIMAL(132076,1004) | FLOAT64", 1004, -1},
		{"DECIMAL(133072,2000) | FLOAT64", 2000, -1},
		{"DECIMAL(148455,17383) | FLOAT64", 17383, -1},
		{"DECIMAL(132072,1000) | DECIMAL(147455,16383) | FLOAT64", 1000, 16383},
		{"DECIMAL(131072,0) | DECIMAL(147455,16383) | FLOAT64", 0, 16383},
		{"DECIMAL(131072,0) | DECIMAL(132072,1000) | FLOAT64", 0, 1000},
		{"IV011 | DECIMAL(131072,0)", 0, -1},
		{"IV011 | DECIMAL(131072,0) | DECIMAL(131073,1)", 0, 1},
		{"IV011 | DECIMAL(131072,0) | DECIMAL(132072,1000)", 0, 1000},
		{"IV011 | DECIMAL(132072,1000)", 1000, -1},
		{"IV011 | DECIMAL(132072,1000) | DECIMAL(132073,1001)", 1000, 1001},
		{"IV011 | DECIMAL(147454,16382)", 16382, -1},
		{"IV011 | DECIMAL(147456,16384)", 16384, -1}
	};

	if (!strcmp(name, "IV011"))
		return gql_scalar_property_type();
	for (int i = 0; i < (int) lengthof(domains); i++)
	{
		List	   *members;

		if (strcmp(name, domains[i].name))
			continue;
		members = list_make2(!strncmp(name, "IV011", 5) ? gql_scalar_property_type() :
							 gql_value_type(GQL_TYPED_FLOAT, true),
							 gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, domains[i].first, true));
		if (domains[i].second >= 0)
			members = lappend(members, gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, domains[i].second, true));
		return gql_union_type(members);
	}
	return NULL;
}

/* §4.17.4.3. Inspect the logical result before a SQL carrier can
 * obscure the family or collapse nullable and material descriptors. */
PG_FUNCTION_INFO_V1(pg_gql_test_null_site);

Datum
pg_gql_test_null_site(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *base = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlQuery   *query;
	GqlValueType *field;
	GqlValueType *domain;
	bool		match;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = working_query(source);
	field = gql_closed_field_type(query->sites->composite.result->element, "v");
	VERIFY(field);
	domain = test_scalar_property_domain(base);
	match = field->nullable == PG_GETARG_BOOL(2) &&
		(domain ? !gql_type_precedence(field, domain) :
		 !strcmp(gql_type_base(field->family)->name, base));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(match);
}

/* §20.9 SR 6 and 8 c). The operand and the extremum must both
 * have the default declaration, even when carried as JSONB. */
static void
check_default_extremum(const GqlScalarExpr *scalar)
{
	const GqlExpr *aggregate;
	const GqlExpr *input;
	const GqlValueType *arg;
	const GqlValueType *result;

	VERIFY(scalar && scalar->kind == GQL_SCALAR_REFERENCE);
	aggregate = scalar->reference;
	VERIFY(gql_is_vertical_aggregate(aggregate) && aggregate->type == JSONBOID);
	VERIFY(aggregate->aggregate == GQL_AGG_MIN || aggregate->aggregate == GQL_AGG_MAX);
	input = aggregate->operand;
	VERIFY(input && input->kind == GQL_EXPR_COMPOUND && input->type == JSONBOID);
	arg = gql_projection_site_type(input, NULL, false);
	result = gql_projection_site_type(aggregate, NULL, aggregate->unit_extremum);
	VERIFY(arg && arg->family == GQL_TYPED_BOOL && arg->nullable);
	VERIFY(result && result->family == GQL_TYPED_BOOL && result->nullable);
	VERIFY(input->compound->default_null_type);
}

/* §20.20 SR 3. The fixtures have only literal peers and untyped
 * extrema. Visit every occurrence, including unreachable WHENs. */
static int
check_boolean_extrema(const GqlScalarExpr *expr)
{
	if (!expr)
		return 0;
	check_stack_depth();
	if (expr->kind == GQL_SCALAR_REFERENCE)
	{
		check_default_extremum(expr);
		return 1;
	}
	return check_boolean_extrema(expr->left) + check_boolean_extrema(expr->right) +
		check_boolean_extrema(expr->otherwise);
}

/* §21.2 SR 67. Distinguish NULL's declared type from its SQL carrier. */
static bool
check_comparison_null_operand(const GqlScalarExpr *scalar, const GqlValue *literal,
							  const char *expected)
{
	const GqlValueType *type;
	GqlValueType *domain;

	if (!strcmp(expected, "DEFAULT EXTREMUM"))
	{
		/* Count both extremum sites and directly compared literals. */
		if (scalar && scalar->kind == GQL_SCALAR_REFERENCE)
		{
			check_default_extremum(scalar);
			return true;
		}
		expected = "BOOLEAN";
	}
	if (scalar && scalar->kind == GQL_SCALAR_CAST && scalar->explicit_cast &&
		untyped_null_literal(scalar->left))
	{
		if (gql_is_numeric_family(gql_carrier_family(scalar->type)))
		{
			GqlNumericDescriptor numeric;
			GqlValueType *cast = gql_numeric_type(scalar->type, scalar->bounds, 0, true);

			VERIFY(gql_numeric_descriptor(cast, &numeric) && strcmp(numeric.preferred, expected) == 0);
		}
		else
		{
			VERIFY(strcmp(expected, "CAST STRING(12)") == 0 || strcmp(expected, "STRING(12)") == 0);
			VERIFY(scalar->type == TEXTOID && scalar->bounds.kind == GQL_BOUND_LENGTH);
			VERIFY(scalar->bounds.lower == 0 && scalar->bounds.upper == 12);
		}
		VERIFY(!scalar->left->value.comparison_null_type);
		return true;
	}
	if (scalar && scalar->kind == GQL_SCALAR_LITERAL)
		literal = &scalar->value;
	if (!literal)
		return false;
	type = literal->comparison_null_type;
	if (literal->boolean_null)
	{
		VERIFY((strcmp(expected, "UNKNOWN") == 0 || strcmp(expected, "BOOLEAN") == 0) && !type);
		return true;
	}
	if (!strcmp(expected, "UNRESOLVED PRODUCT") || !strcmp(expected, "UNRESOLVED SELECTOR"))
	{
		VERIFY(scalar && untyped_null_literal(scalar) && !type);
		return true;
	}
	if (!type)
		return false;
	VERIFY(type->nullable);
	domain = test_scalar_property_domain(expected);
	if (domain)
	{
		VERIFY(type->family == GQL_TYPED_ANY && !type->open &&
			   list_length(type->members) == list_length(domain->members));
		/* Membership alone cannot distinguish a fixed scale from its bound. */
		VERIFY(type->deferred_exact_scale == domain->deferred_exact_scale &&
			   type->deferred_scale_limit == domain->deferred_scale_limit);
		VERIFY(gql_type_precedence(type, domain) == 0);
	}
	else if (strcmp(expected, "STRING(12)") == 0)
	{
		VERIFY(type->family == GQL_TYPED_STRING && type->bounds.kind == GQL_BOUND_LENGTH);
		VERIFY(type->bounds.lower == 0 && type->bounds.upper == 12);
	}
	else if (strcmp(expected, "STRING") == 0)
	{
		VERIFY(type->family == GQL_TYPED_STRING && type->bounds.kind == GQL_BOUND_NONE);
	}
	else if (strcmp(expected, "BOOLEAN") == 0)
		VERIFY(type->family == GQL_TYPED_BOOL);
	else if (strcmp(expected, "NODE") == 0 || strcmp(expected, "EDGE") == 0)
	{
		uint32		family = strcmp(expected, "NODE") == 0 ? GQL_TYPED_NODE : GQL_TYPED_EDGE;

		VERIFY(gql_type_precedence(type, gql_value_type(family, true)) == 0);
	}
	else
	{
		GqlNumericDescriptor numeric;

		VERIFY(gql_numeric_descriptor(type, &numeric) && strcmp(numeric.preferred, expected) == 0);
	}
	return true;
}

static int
check_when_comparison_nulls(const GqlScalarExpr *test, const char *expected)
{
	check_stack_depth();
	if (test->kind == GQL_SCALAR_OR)
		return check_when_comparison_nulls(test->left, expected) +
			check_when_comparison_nulls(test->right, expected);
	if (test->kind == GQL_SCALAR_NOT)
	{
		VERIFY(test->left && (test->left->kind == GQL_SCALAR_TYPED_TEST ||
							  test->left->kind == GQL_SCALAR_NORMALIZED));
		test = test->left;
	}
	VERIFY(test->left && test->left->kind == GQL_SCALAR_CASE_OPERAND);
	if (test->kind == GQL_SCALAR_TYPED_TEST || test->kind == GQL_SCALAR_NORMALIZED)
	{
		VERIFY(!test->right);
		return 0;
	}
	if (test->kind == GQL_SCALAR_IS_TEST)
	{
		VERIFY(test->comparison == GQL_COMPARE_IS_NULL || test->comparison == GQL_COMPARE_IS_NOT_NULL);
		VERIFY(!test->right);
		return 0;
	}
	VERIFY(test->kind == GQL_SCALAR_COMPARE);
	return check_comparison_null_operand(test->right, NULL, expected);
}

/* Inspect NULLIF's comparison inputs without treating a CASE or COALESCE
 * result arm as a comparison operand. */
static int
check_nested_nullifs(const GqlScalarExpr *expr, const char *expected)
{
	if (expr == NULL)
		return 0;
	check_stack_depth();
	switch (expr->kind)
	{
		case GQL_SCALAR_NULLIF:
			return check_comparison_null_operand(expr->left, NULL, expected) +
				check_comparison_null_operand(expr->right, NULL, expected) +
				check_nested_nullifs(expr->left, expected) + check_nested_nullifs(expr->right, expected);
		case GQL_SCALAR_SIMPLE_CASE:
			return check_nested_nullifs(expr->right, expected);
		case GQL_SCALAR_CASE:
			return check_nested_nullifs(expr->right, expected) + check_nested_nullifs(expr->otherwise, expected);
		case GQL_SCALAR_COALESCE:
			return check_nested_nullifs(expr->left, expected) + check_nested_nullifs(expr->right, expected);
		default:
			return 0;
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_comparison_null_sites);

Datum
pg_gql_test_comparison_null_sites(PG_FUNCTION_ARGS)
{
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(2));
	const char *nested = PG_NARGS() == 6 ? text_to_cstring(PG_GETARG_TEXT_PP(5)) : expected;
	GqlQuery   *query;
	const GqlPredicate *predicate;
	const GqlScalarExpr *left = NULL;
	const GqlScalarExpr *right = NULL;
	const GqlValue *literal = NULL;
	const GqlScalarExpr *comparison = NULL;
	int			checked;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query(text_to_cstring(PG_GETARG_TEXT_PP(0)),
								  text_to_cstring(PG_GETARG_TEXT_PP(1)),
								  PG_NARGS() >= 5 ? PG_GETARG_ARRAYTYPE_P(4) : NULL);
	/* Explicit EXISTS projections expose the same comparison sites in their
	 * nested predicates and RETURN expressions as the outer query does. */
	while (query->projections != NIL)
	{
		const GqlExpr *result = linitial(query->projections);

		if (result->kind == GQL_EXPR_COMPOUND && result->compound->kind == GQL_SCALAR_REFERENCE)
			result = result->compound->reference;
		if (result->kind != GQL_EXPR_EXISTS)
			break;
		query = projected_exists_child(result);
	}
	predicate = query->where;
	if (!predicate && query->nmatch_clauses)
		predicate = query->match_clauses[0].where;
	if (predicate)
	{
		const GqlTest *test = &predicate->data.test;

		VERIFY(predicate->kind == GQL_PREDICATE_TEST);
		if (test->comparison == GQL_COMPARE_BOOLEAN)
			comparison = test->left->compound;
		else
		{
			left = test->left->kind == GQL_EXPR_COMPOUND ? test->left->compound : NULL;
			right = test->right_expr && test->right_expr->kind == GQL_EXPR_COMPOUND ?
				test->right_expr->compound : NULL;
			if (!test->right_expr)
				literal = &test->right;
		}
	}
	else
		comparison = ((const GqlExpr *) linitial(query->projections))->compound;
	if (comparison && !strcmp(expected, "BOOLEAN EXTREMA"))
	{
		bool		choice = comparison->kind == GQL_SCALAR_CASE ||
			comparison->kind == GQL_SCALAR_SIMPLE_CASE;

		checked = check_boolean_extrema(comparison);
		checked_result_field(query, "v", GQL_TYPED_BOOL, !choice, -1);
	}
	else if (comparison && !strcmp(expected, "DEFAULT EXTREMUM") &&
		(comparison->kind == GQL_SCALAR_CASE || comparison->kind == GQL_SCALAR_IS_TEST))
	{
		/* Inspect the operand and the reduction before the predicate
		 * replaces their nullable declaration with a Boolean result. */
		const GqlScalarExpr *test = comparison->kind == GQL_SCALAR_CASE ? comparison->left : comparison;

		VERIFY(test && test->kind == GQL_SCALAR_IS_TEST);
		check_default_extremum(test->left);
		checked_result_field(query, "v", GQL_TYPED_BOOL, false, -1);
		checked = 1;
	}
	else if (comparison && comparison->kind == GQL_SCALAR_IS_TEST)
		checked = check_nested_nullifs(comparison->left, expected);
	else if (comparison && comparison->kind == GQL_SCALAR_SIMPLE_CASE)
	{
		const GqlScalarExpr *arm = comparison->right;

		checked = check_comparison_null_operand(comparison->left, NULL, expected);
		if (!strcmp(expected, "DEFAULT EXTREMUM") && arm && arm->left &&
			arm->left->kind == GQL_SCALAR_IS_TEST)
			checked_result_field(query, "v", GQL_TYPED_BOOL, false, -1);
		for (;;)
		{
			VERIFY(arm && arm->kind == GQL_SCALAR_CASE);
			checked += check_when_comparison_nulls(arm->left, expected);
			if (!arm->continues_conditional)
				break;
			arm = arm->otherwise;
		}
	}
	else
	{
		if (comparison)
		{
			VERIFY(comparison->kind == GQL_SCALAR_COMPARE || comparison->kind == GQL_SCALAR_NULLIF);
			left = comparison->left;
			right = comparison->right;
		}
		checked = check_comparison_null_operand(left, NULL, expected);
		checked += check_comparison_null_operand(right, literal, expected);
		if (strcmp(expected, "NODE") == 0 || strcmp(expected, "EDGE") == 0)
			checked += check_nested_nullifs(left, nested) + check_nested_nullifs(right, nested);
		else if (PG_NARGS() == 6)
		{
			/* The NULLIF comparison within a dyadic operand has its own
			 * context, independent of the outer comparison's scale. */
			const GqlScalarExpr *arithmetic = scalar_is_arithmetic(left) ? left : right;

			VERIFY(scalar_is_arithmetic(arithmetic) && arithmetic->right);
			VERIFY(check_nested_nullifs(arithmetic->left, nested) +
				   check_nested_nullifs(arithmetic->right, nested) == 1);
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(checked == PG_GETARG_INT32(3));
}

/* §§16.17 SR 5 and 21.2 SR 67. Read the sort expression and its
 * working sites after the production planner, before the SQL adapter. */
PG_FUNCTION_INFO_V1(pg_gql_test_input_sort_key);

Datum
pg_gql_test_input_sort_key(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	char	   *base = text_to_cstring(PG_GETARG_TEXT_PP(2));
	char	   *operand_type = text_to_cstring(PG_GETARG_TEXT_PP(4));
	GqlGraphRef working;
	GqlQuery   *query;
	const GqlPageClause *page;
	const GqlOrderKey *key;
	const GqlValueType *type;
	const GqlExpr *expr;
	bool		empty = false;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph(graph, false, GetSessionUserId());
	query = parse_test_request(source);
	if (gql_has_page(&query->initial_page))
		VERIFY(gql_plan_initial_page(query, &working, NULL, &empty));
	VERIFY(gql_plan_query(query, &working, NULL, empty, false, false, false, false, false, NULL));
	check_linear_sites(query);
	expr = linitial(query->projections);
	if (expr->kind == GQL_EXPR_EXISTS ||
		(expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_REFERENCE &&
		 expr->compound->reference->kind == GQL_EXPR_EXISTS))
		query = projected_exists_child(expr);
	page = gql_has_page(&query->initial_page) ? &query->initial_page : &query->input_page;
	if (page->order_by == NIL && query->nmatch_clauses)
		page = &query->match_clauses[0].page_after;
	VERIFY(list_length(page->order_by) == 1 && gql_omitted_type(page->result));
	key = linitial(page->order_by);
	VERIFY(key->sites && gql_unit_child_input(&key->sites->key));
	VERIFY(key->sites->order_result == key->sites->input.table);
	VERIFY(!gql_omitted_type(key->sites->order_result));
	expr = key->expr;
	type = gql_projection_site_type(expr, key->sites->key.record, true);
	VERIFY(type && !gql_omitted_type(type));
	VERIFY(strcmp(gql_type_base(type->family)->name, base) == 0);
	VERIFY(type->nullable == PG_GETARG_BOOL(3));
	if (gql_is_vertical_aggregate(expr))
	{
		const GqlValueType *operand = gql_projection_site_type(expr->operand, key->sites->key.record, false);

		VERIFY(key->contains_aggregate && operand && !gql_omitted_type(operand));
		if (expr->aggregate == GQL_AGG_COUNT)
		{
			GqlNumericDescriptor descriptor;

			/* COUNT's result cannot supply the missing operand type. */
			VERIFY(gql_numeric_descriptor(type, &descriptor) && !strcmp(descriptor.preferred, "INT64"));
			VERIFY(!type->nullable && operand->nullable);
			if (!strcmp(operand_type, "BOOLEAN"))
				VERIFY(operand->family == GQL_TYPED_BOOL);
			else
				VERIFY(gql_numeric_descriptor(operand, &descriptor) && !strcmp(descriptor.preferred, operand_type));
		}
		else
			VERIFY(gql_type_precedence(operand, type) == 0);
	}
	if (expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_IS_TEST &&
		!strcmp(operand_type, "DEFAULT EXTREMUM"))
		check_default_extremum(expr->compound->left);
	if (expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_COMPARE)
	{
		VERIFY(check_comparison_null_operand(expr->compound->left, NULL, operand_type) ==
			   (*operand_type != '\0'));
		if (!strcmp(operand_type, "DEFAULT EXTREMUM"))
			check_default_extremum(expr->compound->right);
	}
	if (expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_NULLIF &&
		untyped_null_literal(expr->compound->left))
	{
		const GqlScalarExpr *right = expr->compound->right;
		const char *context = "STRING";

		if (right->kind == GQL_SCALAR_CAST)
			context = "STRING(12)";
		else if (right->kind == GQL_SCALAR_REFERENCE && right->reference->kind == GQL_EXPR_PROPERTY)
			context = "IV011";
		else if (untyped_null_literal(right))
			context = "BOOLEAN";
		else if (right->kind == GQL_SCALAR_DIVIDE)
			context = "DECIMAL(132072,1000)";
		else if (right->kind == GQL_SCALAR_SUBTRACT && right->left->kind == GQL_SCALAR_CASE)
			context = "FLOAT64";
		else if (right->kind == GQL_SCALAR_LITERAL)
		{
			JsonbValue value;

			if (right->value.approximate)
				context = "FLOAT64";
			else if (right->value.literal && JsonbExtractScalar(&right->value.literal->root, &value) &&
					 value.type == jbvNumeric)
				context = "DECIMAL(131072,0)";
		}
		VERIFY(type->family == GQL_TYPED_BOOL && expr->compound->default_null_type);
		VERIFY(!expr->compound->left->default_null_type);
		VERIFY(check_comparison_null_operand(expr->compound->left, NULL, context));
	}
	if (expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_CASE &&
		expr->compound->left->kind == GQL_SCALAR_COMPARE)
	{
		const GqlScalarExpr *test = expr->compound->left;
		const char *context = test->right->kind == GQL_SCALAR_CAST ? "STRING(12)" : "STRING";

		VERIFY(check_comparison_null_operand(test->left, NULL, context));
	}
	if (expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_CAST)
		VERIFY(type->bounds.kind == GQL_BOUND_LENGTH && type->bounds.upper == 12);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.16.5.1 D8. No precision or scale is required to recover a
 * numeric keyword. Include the sentinel and both ends of the declared
 * range as well as the two sides of the PostgreSQL storage limit. */
PG_FUNCTION_INFO_V1(pg_gql_test_numeric_keywords);

Datum
pg_gql_test_numeric_keywords(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const int64 scales[] = {
		-1, 0, 1, 1000, 16383, 16384, 17000, INT64CONST(2147483648), GQL_MAX_DECLARED_EXACT_SCALE
	};
	static const char *const spellings[] = {"INT", "BIGINT", "DEC(9,4)", "DOUBLE PRECISION"};
	static const char *const names[] = {"INT32", "INT64", "DECIMAL", "FLOAT64"};
	GqlValueType *samples[2 * (lengthof(scales) + 3)];
	GqlNumericDescriptor descriptor;
	int			count = 0;

	VERIFY(!gql_numeric_name(NULL));
	VERIFY(!gql_numeric_name(gql_value_type(GQL_TYPED_BOOL, false)));
	VERIFY(!gql_numeric_name(gql_value_type(GQL_TYPED_ANY, true)));
	VERIFY(!gql_numeric_name(gql_value_type(GQL_TYPED_INT, true)));
	for (int n = 0; n <= 1; n++)
	{
		GqlValueType *types[lengthof(names)];
		GqlValueType *opposites[lengthof(names)];

		for (int j = 0; j < lengthof(names); j++)
		{
			types[j] = parsed_scalar_field(spellings[j], n);
			opposites[j] = parsed_scalar_field(spellings[j], !n);
			VERIFY(!strcmp(gql_numeric_name(types[j]), names[j]));
			VERIFY(!strcmp(gql_type_base(types[j]->family)->name,
						   j == 3 ? "FLOAT NUMERIC DATA" : "EXACT NUMERIC DATA"));
			VERIFY(types[j]->nullable == n);
			if (j != 2)
				samples[count++] = types[j];
		}
		for (int i = 0; i < lengthof(scales); i++)
		{
			int64		scale = scales[i];
			GqlValueType *t = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scale, n);

			samples[count++] = t;
			VERIFY(!strcmp(gql_numeric_name(t), "DECIMAL"));
			VERIFY(!strcmp(gql_type_base(t->family)->name, "EXACT NUMERIC DATA") && t->nullable == n);
			VERIFY(gql_numeric_descriptor(t, &descriptor) == (scale >= 0));
			if (scale >= 0)
			{
				VERIFY(descriptor.scale == scale && descriptor.precision == 131072 + scale);
				VERIFY(descriptor.nullable == n && !strcmp(descriptor.base, "EXACT NUMERIC DATA"));
				VERIFY(!strcmp(descriptor.preferred,
							   psprintf("DECIMAL(" INT64_FORMAT "," INT64_FORMAT ")", 131072 + scale, scale)));
			}
			for (int j = 0; j < lengthof(names); j++)
			{
				VERIFY(gql_types_compatible(t, types[j]) == (j == 2));
				VERIFY(gql_types_compatible(types[j], t) == (j == 2));
				VERIFY(!gql_types_compatible(t, opposites[j]) && !gql_types_compatible(opposites[j], t));
			}
		}
	}
	VERIFY(count == lengthof(samples));
	for (int i = 0; i < count; i++)
		for (int j = 0; j < count; j++)
		{
			const GqlValueType *x = samples[i];
			const GqlValueType *y = samples[j];
			bool		same = x->nullable == y->nullable && !strcmp(gql_numeric_name(x), gql_numeric_name(y));

			VERIFY(gql_types_compatible(x, y) == same);
		}
	PG_RETURN_BOOL(true);
}

/* §4.16.5.1 D8–9. Check the name independently of dimensions.
 * A different spelling or decimal precision must not change the
 * compatibility test. A change in nullability must change it. */
static void
check_numeric_site(const GqlValueType *field, const char *name, bool nullable, int scale)
{
	static const char *const names[] = {"INT32", "INT64", "DECIMAL", "FLOAT64"};
	static const char *const examples[] = {"INTEGER", "BIGINT", "DECIMAL(9,2)", "FLOAT64"};
	GqlNumericDescriptor d;
	bool		decimal = !strcmp(name, "DECIMAL");
	bool		approximate = !strcmp(name, "FLOAT64");
	int64		precision = decimal ? (int64) GQL_MAX_EXACT_INTEGER_DIGITS + scale :
		approximate ? 52 : !strcmp(name, "INT32") ? 31 : 63;
	const char *preferred = decimal ? psprintf("DECIMAL(" INT64_FORMAT ",%d)", precision, scale) : name;
	int			matches = 0;

	VERIFY(field && field->nullable == nullable);
	VERIFY(gql_is_numeric_family(field->family));
	VERIFY(!strcmp(gql_numeric_name(field), name));
	VERIFY(!strcmp(gql_type_base(field->family)->name,
				   approximate ? "FLOAT NUMERIC DATA" : "EXACT NUMERIC DATA"));
	for (int i = 0; i < lengthof(names); i++)
	{
		const GqlValueType *other = parsed_scalar_field(examples[i], nullable);
		const GqlValueType *opposite = parsed_scalar_field(examples[i], !nullable);
		bool		match = !strcmp(names[i], name);

		VERIFY(gql_types_compatible(field, other) == match && gql_types_compatible(other, field) == match);
		VERIFY(!gql_types_compatible(field, opposite) && !gql_types_compatible(opposite, field));
		matches += match;
	}
	VERIFY(matches == 1);
	VERIFY(gql_numeric_descriptor(field, &d));
	VERIFY(!strcmp(d.base, gql_type_base(field->family)->name) && !strcmp(d.preferred, preferred));
	VERIFY(d.nullable == nullable && d.radix == (decimal ? 10 : 2));
	VERIFY(d.precision == precision && d.scale == scale);
}

/* §16.3 SR 21(h). Keep the parameter occurrence before planning can
 * move an inline equality into the fixed path's scalar filters. */
static GqlScalarExpr *
property_parameter_operand(const GqlQuery *query)
{
	const GqlPattern *pattern;
	const GqlPredicate *predicate;
	const GqlTest *test;
	GqlScalarExpr *term;

	VERIFY(query->npatterns == 1);
	pattern = &query->patterns[0];
	predicate = pattern->nedges ? pattern->edges[0].predicate : pattern->nodes[0].predicate;
	if (!predicate)
		predicate = query->nmatch_clauses ? query->match_clauses[0].where : query->where;
	VERIFY(predicate && predicate->kind == GQL_PREDICATE_TEST);
	test = &predicate->data.test;
	VERIFY(test->comparison == GQL_COMPARE_EQ);
	VERIFY(test->right_expr && test->right_expr->kind == GQL_EXPR_COMPOUND);
	term = test->right_expr->compound;
	VERIFY(term);
	if (term->kind == GQL_SCALAR_CASE)
	{
		VERIFY(term->right && term->otherwise);
		term = term->right->kind == GQL_SCALAR_CHAR_LENGTH ? term->right : term->otherwise;
	}
	VERIFY(term->kind == GQL_SCALAR_CHAR_LENGTH || term->kind == GQL_SCALAR_ADD);
	term = term->left;
	VERIFY(term && term->kind == GQL_SCALAR_LITERAL && term->value.bound_parameter);
	VERIFY(term->value.bound_isnull);
	return term;
}

/* §14.11 SR 11–12 and §20.4 SR 3. Inspect the public field before SQL
 * receives a NULL, including on inputs where no row reaches RETURN. */
static Datum
check_parameter_projection(FunctionCallInfo fcinfo, bool property)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *name = text_to_cstring(PG_GETARG_TEXT_PP(2));
	GqlRootInput root = gql_root_input();
	GqlGraphRef working;
	HTAB	   *parameters;
	GqlQuery   *query;
	const GqlValueType *field;
	GqlExpr		view = {.kind = GQL_EXPR_COMPOUND};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	parameters = gql_read_bound_parameters(PG_GETARG_ARRAYTYPE_P(1), true);
	query = gql_parse_query(source, NULL, parameters, &root);
	if (property)
		view.compound = property_parameter_operand(query);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	VERIFY(query->sites && gql_returns_working_table(&query->sites->composite));
	field = gql_closed_field_type(query->sites->composite.result->element, "v");
	VERIFY(field && field->nullable);
	if (!strcmp(name, "BOOL"))
		VERIFY(field->family == GQL_TYPED_BOOL);
	else if (!strcmp(name, "STRING"))
		VERIFY(field->family == GQL_TYPED_STRING && field->bounds.kind == GQL_BOUND_NONE);
	else
		check_numeric_site(field, name, true, PG_GETARG_INT32(3));
	if (property)
	{
		const GqlValueType *operand = gql_projection_site_type(&view, NULL, false);

		VERIFY(operand && operand->nullable && !gql_type_precedence(operand, field));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_parameter_projection);

Datum
pg_gql_test_parameter_projection(PG_FUNCTION_ARGS)
{
	return check_parameter_projection(fcinfo, false);
}

PG_FUNCTION_INFO_V1(pg_gql_test_property_parameter);

Datum
pg_gql_test_property_parameter(PG_FUNCTION_ARGS)
{
	return check_parameter_projection(fcinfo, true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_numeric_site);

Datum
pg_gql_test_numeric_site(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *name = text_to_cstring(PG_GETARG_TEXT_PP(1));
	int			scale = PG_GETARG_INT32(3);
	GqlQuery   *query;
	GqlValueType *field;

	VERIFY(scale >= 0);
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(4));
	field = gql_closed_field_type(checked_return_row(query), "v");
	check_numeric_site(field, name, PG_GETARG_BOOL(2), scale);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.9. Inspect the projected GQL type before any SQL result coercion. */
PG_FUNCTION_INFO_V1(pg_gql_test_aggregate_site);

Datum
pg_gql_test_aggregate_site(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(1));
	GqlQuery   *query;
	GqlValueType *field;
	GqlNumericDescriptor descriptor;
	bool		match;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = working_query(source);
	field = gql_closed_field_type(query->sites->composite.result->element, "v");
	VERIFY(field && gql_numeric_descriptor(field, &descriptor));
	match = !strcmp(descriptor.preferred, expected) &&
		descriptor.nullable == PG_GETARG_BOOL(2);
	if (!match)
		elog(ERROR, "unexpected GQL aggregate descriptor %s (nullable %d) in %s",
			 descriptor.preferred, descriptor.nullable, source);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(match);
}

/* §§20.9 SR 8 d) and 21.2 SR 67. Check the input, the declared AVG,
 * and the heading or contextual NULL before adapting the SQL result. */
PG_FUNCTION_INFO_V1(pg_gql_test_bound_average_site);

Datum
pg_gql_test_bound_average_site(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	int			input_scale = PG_GETARG_INT32(2);
	int			result_scale = PG_GETARG_INT32(3);
	GqlGraphRef working = {.auth_role = GetSessionUserId()};
	GqlRootInput root = gql_root_input();
	const GqlScalarExpr *literal = NULL;
	const GqlExpr *projection;
	const GqlExpr *average;
	const GqlValueType *type;
	const GqlValueType *field;
	GqlNumericDescriptor descriptor;
	GqlQuery   *query;
	HTAB	   *parameters;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parameters = gql_read_bound_parameters(PG_GETARG_ARRAYTYPE_P(1), true);
	query = gql_parse_query(source, NULL, parameters, &root);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(query);
	projection = linitial(query->projections);
	average = projection;
	if (projection->kind == GQL_EXPR_COMPOUND)
	{
		const GqlScalarExpr *comparison = projection->compound;
		const GqlScalarExpr *peer;

		VERIFY(comparison->kind == GQL_SCALAR_COMPARE && comparison->comparison == GQL_COMPARE_EQ);
		literal = comparison->left->kind == GQL_SCALAR_LITERAL ? comparison->left : comparison->right;
		peer = literal == comparison->left ? comparison->right : comparison->left;
		VERIFY(literal->kind == GQL_SCALAR_LITERAL && peer->kind == GQL_SCALAR_REFERENCE);
		average = peer->reference;
	}
	VERIFY(gql_is_vertical_aggregate(average) && average->aggregate == GQL_AGG_AVG);
	type = gql_projection_site_type(average->operand, query->sites->return_row.record, false);
	VERIFY(type && gql_numeric_descriptor(type, &descriptor) && descriptor.radix == 10);
	VERIFY(descriptor.scale == input_scale && descriptor.precision == GQL_MAX_EXACT_INTEGER_DIGITS + input_scale);
	type = gql_projection_site_type(average, query->sites->return_row.record, false);
	VERIFY(type && gql_numeric_descriptor(type, &descriptor) && descriptor.radix == 10 && descriptor.nullable);
	VERIFY(descriptor.scale == result_scale && descriptor.precision == GQL_MAX_EXACT_INTEGER_DIGITS + result_scale);
	field = gql_closed_field_type(query->sites->composite.result->element, "v");
	VERIFY(field && field->nullable);
	if (literal)
	{
		VERIFY(field->family == GQL_TYPED_BOOL);
		VERIFY(check_comparison_null_operand(literal, NULL, descriptor.preferred));
	}
	else
		VERIFY(!gql_type_precedence(type, field));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §21.2 SR 67 b. Observe the COUNT operand before SQL erases the
 * distinction between a typed NULL and a NULL without a declaration. */
PG_FUNCTION_INFO_V1(pg_gql_test_count_operand_site);

Datum
pg_gql_test_count_operand_site(PG_FUNCTION_ARGS)
{
	char	   *graph = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(1));
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(2));
	const GqlQuery *query;
	const GqlExpr *count;
	const GqlExpr *operand;
	const GqlValueType *type;
	GqlNumericDescriptor result;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query(graph, source);
	count = linitial(query->projections);
	VERIFY(gql_is_vertical_aggregate(count) && count->aggregate == GQL_AGG_COUNT);
	type = gql_closed_field_type(query->sites->composite.result->element, "v");
	VERIFY(type && gql_numeric_descriptor(type, &result));
	VERIFY(!strcmp(result.preferred, "INT64") && result.scale == 0 && !result.nullable);
	operand = count->operand;
	if (strcmp(expected, "star") == 0)
		VERIFY(!operand);
	else
	{
		VERIFY(operand);
		type = gql_projection_site_type(operand, query->sites->return_row.record, false);
		VERIFY(type && type->nullable);
		if (strcmp(expected, "property") == 0)
		{
			VERIFY(operand->map_property);
			VERIFY(gql_type_precedence(type, gql_scalar_property_type()) == 0);
		}
		else
		{
			const GqlScalarExpr *scalar;

			VERIFY(operand->kind == GQL_EXPR_COMPOUND && operand->compound);
			scalar = operand->compound;
			if (strcmp(expected, "cast") == 0)
			{
				VERIFY(type->family == GQL_TYPED_STRING && scalar->kind == GQL_SCALAR_CAST);
				VERIFY(!scalar->default_null_type && !scalar->left->default_null_type);
			}
			else if (strcmp(expected, "choice") == 0 || strcmp(expected, "nested_nullif") == 0)
			{
				VERIFY(type->family == GQL_TYPED_BOOL);
				VERIFY(scalar->default_null_type);
				if (strcmp(expected, "choice") == 0)
					VERIFY(is_choice(scalar));
				else
					VERIFY(scalar->kind == GQL_SCALAR_NULLIF &&
						   (is_choice(scalar->left) || scalar->left->kind == GQL_SCALAR_NULLIF));
				VERIFY(operand->type == JSONBOID);
			}
			else if (strcmp(expected, "numeric_choice") == 0)
			{
				VERIFY(is_choice(scalar) && !scalar->default_null_type && type->family == GQL_TYPED_DEC);
				VERIFY(type->scale == 0);
			}
			else if (strcmp(expected, "nullif") == 0)
			{
				const GqlValueType *context = scalar->left->value.comparison_null_type;

				VERIFY(scalar->kind == GQL_SCALAR_NULLIF && scalar->default_null_type);
				VERIFY(type->family == GQL_TYPED_BOOL && operand->type == JSONBOID);
				VERIFY(context && context->family == GQL_TYPED_STRING && context->nullable);
				VERIFY(!scalar->left->default_null_type);
			}
			else if (strcmp(expected, "typed_nullif") == 0)
			{
				VERIFY(scalar->kind == GQL_SCALAR_NULLIF && scalar->left->kind == GQL_SCALAR_CAST);
				VERIFY(type->family == GQL_TYPED_STRING && !scalar->default_null_type);
			}
			else
			{
				bool		defaulted = strcmp(expected, "default") == 0;

				VERIFY(type->family == GQL_TYPED_BOOL && scalar->kind == GQL_SCALAR_LITERAL);
				VERIFY(scalar->default_null_type == defaulted && !scalar->value.comparison_null_type);
				if (defaulted)
					VERIFY(untyped_null_literal(scalar) && operand->type == JSONBOID);
				else
					VERIFY(scalar->value.boolean_null);
			}
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.12.1 D5. The same compatible nested field names can contain
 * two lists whose bounds vary in opposite directions. */
PG_FUNCTION_INFO_V1(pg_gql_test_site_type_relationships);

Datum
pg_gql_test_site_type_relationships(PG_FUNCTION_ARGS pg_attribute_unused())
{
	GqlValueType *material = gql_value_type(GQL_TYPED_BOOL, false);
	GqlValueType *nullable = gql_value_type(GQL_TYPED_BOOL, true);
	GqlValueType *one = gql_list_type(material, 1, false, false);
	GqlValueType *two = gql_list_type(material, 2, false, false);
	GqlValueType *left_fields = gql_record_type(list_make2(gql_type_field("a", one),
														   gql_type_field("b", two)), false);
	GqlValueType *right_fields = gql_record_type(list_make2(gql_type_field("a", two),
															gql_type_field("b", one)), false);
	GqlValueType *required_fields = gql_record_type(list_make1(gql_type_field("mark", material)), false);
	GqlValueType *permitted_fields = gql_record_type(list_make1(gql_type_field("mark", nullable)), false);
	GqlValueType *left = gql_record_type(list_make1(gql_type_field("payload", left_fields)), false);
	GqlValueType *right = gql_record_type(list_make1(gql_type_field("payload", right_fields)), false);
	GqlValueType *required = gql_record_type(list_make1(gql_type_field("payload", required_fields)), false);
	GqlValueType *permitted = gql_record_type(list_make1(gql_type_field("payload", permitted_fields)), false);
	const GqlValueType *combined;
	const GqlValueType *payload;
	const GqlValueType *a;
	const GqlValueType *b;

	VERIFY(gql_type_precedence(left, right) < 0 && gql_type_precedence(right, left) > 0);
	VERIFY(gql_types_compatible(left, right));
	VERIFY(gql_store_candidate(left, right) && gql_store_candidate(right, left));
	combined = gql_combine_types(list_make2(left, right), GQL_COMBINE_STATIC);
	VERIFY(combined && !combined->nullable);
	payload = gql_closed_field_type(combined, "payload");
	VERIFY(payload && !payload->nullable);
	a = gql_closed_field_type(payload, "a");
	b = gql_closed_field_type(payload, "b");
	VERIFY(a && a->max_items == 2 && b && b->max_items == 2);
	VERIFY(!gql_types_compatible(required, permitted));
	VERIFY(gql_store_candidate(required, permitted) && gql_store_candidate(permitted, required));
	PG_RETURN_BOOL(true);
}

/* §14.11 SR 3–10. A written star receives the same input as the
 * quantifier, before expansion. Only an explicit pair has a written
 * separator. Its neighbours share a declaration, not a row operand. */
static void
check_return_list_inputs(const GqlQuery *child, bool star)
{
	const GqlQuerySites *sites = child->sites;
	GqlStatementTypes body = {0};
	GqlStatementTypes quantifier = {0};

	gql_default_input(&sites->projection, &body);
	gql_default_input(&body, &quantifier);
	VERIFY(gql_same_working_sites(&quantifier.input, &sites->match.output));
	VERIFY(list_length(child->projections) == 2);
	if (star)
	{
		GqlStatementTypes asterisk = {0};
		ListCell   *cell;

		gql_default_input(&body, &asterisk);
		VERIFY(gql_same_working_sites(&asterisk.input, &sites->match.output));
		foreach(cell, child->projections)
		{
			const GqlExpr *item = lfirst(cell);

			VERIFY(item->variable && !strcmp(item->variable, item->alias));
			VERIFY(gql_closed_field_type(asterisk.input.table->element, item->variable));
			VERIFY(!gql_closed_field_type(asterisk.input.record, item->variable));
		}
	}
	else
	{
		GqlStatementTypes items = {0};
		GqlStatementTypes comma = {0};
		ListCell   *cell;

		gql_default_input(&body, &items);
		gql_default_input(&items, &comma);
		VERIFY(((const GqlExpr *) linitial(child->projections))->position <
			   ((const GqlExpr *) lsecond(child->projections))->position);
		foreach(cell, child->projections)
		{
			GqlReturnItemSites item = gql_ungrouped_item(sites, lfirst(cell));

			VERIFY(item.declared && gql_same_working_sites(&comma.input, item.declared));
			VERIFY(item.row && gql_unit_child_input(item.row));
			VERIFY(!gql_same_working_sites(&comma.input, item.row));
		}
	}
}

/* §§14.11 SR 6, 8–10 and 4.8.1. The alias and its identifier
 * inherit from this item, even if its public name hides the source
 * of the following expression. An implicit AS has no written token. */
static void
check_return_alias(const GqlQuery *child, int index, const char *variable,
				   const char *name, const char *token, bool optional)
{
	const GqlExpr *expr = list_nth(child->projections, index);
	const GqlTypeField *field = list_nth(child->sites->composite.output.preferred, index);
	GqlReturnItemSites item = gql_ungrouped_item(child->sites, expr);
	GqlStatementTypes alias = {0};
	GqlStatementTypes identifier = {0};
	bool		fixed = !strcmp(variable, "p");
	const GqlValueType *source;
	const GqlValueType *result;

	VERIFY(expr->variable && !strcmp(expr->variable, variable));
	VERIFY(expr->alias && !strcmp(expr->alias, name) && !strcmp(field->name, name));
	if (token)
	{
		VERIFY(expr->alias_span.start && expr->alias_span.bytes == strlen(token));
		VERIFY(!strncmp(expr->alias_span.start, token, expr->alias_span.bytes));
	}
	else
		VERIFY(!expr->alias_span.start && !expr->alias_span.bytes && !strcmp(variable, name));
	if (child->return_star_position)
		VERIFY(!expr->variable_span.start && expr->position == child->return_star_position);
	else
		VERIFY(expr->variable_span.start && expr->variable_span.bytes == 1 &&
			   *expr->variable_span.start == *variable);

	VERIFY(item.declared && item.row && gql_unit_child_input(item.row));
	gql_default_input(&(GqlStatementTypes) {.input = *item.declared}, &alias);
	gql_default_input(&alias, &identifier);
	VERIFY(gql_same_working_sites(&alias.input, &child->sites->match.output));
	VERIFY(gql_same_working_sites(&identifier.input, &alias.input));
	/* §21.3. Trace only a written spelling. A delimited identifier
	 * contains a further quoted sequence (§21.2). */
	if (expr->alias_span.start)
	{
		const char *raw = expr->alias_span.start;
		GqlStatementTypes spelling = {0};

		gql_default_input(&identifier, &spelling);
		VERIFY(gql_same_working_sites(&spelling.input, item.declared));
		if (*raw == '"' || *raw == '`')
		{
			GqlStatementTypes quoted = {0};

			VERIFY(raw[expr->alias_span.bytes - 1] == *raw);
			gql_default_input(&spelling, &quoted);
			VERIFY(gql_same_working_sites(&quoted.input, item.declared));
		}
		else
			VERIFY(!strcmp(token, name));
	}
	VERIFY(!gql_same_working_sites(&identifier.input, item.row));
	source = gql_closed_field_type(fixed ? identifier.input.record : identifier.input.table->element, variable);
	VERIFY(source && !gql_closed_field_type(fixed ? identifier.input.table->element : identifier.input.record, variable));
	result = checked_result_field(child, name, !strcmp(variable, "a") ? GQL_TYPED_EDGE : GQL_TYPED_NODE,
								  optional && !fixed, -1);
	VERIFY(!gql_type_precedence(result, source));
}

PG_FUNCTION_INFO_V1(pg_gql_test_return_inheritance);

Datum
pg_gql_test_return_inheritance(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const quantifiers[] = {"", "ALL ", "DISTINCT "};
	static const struct
	{
		const char *items;
		const char *variables[2];
		const char *names[2];
		const char *tokens[2];
	} cases[] = {
		{"*", {"a", "z"}, {"a", "z"}, {NULL, NULL}},
		{"z /* , */ , a", {"z", "a"}, {"z", "a"}, {NULL, NULL}},
		{"z AS z, a AS a", {"z", "a"}, {"z", "a"}, {"z", "a"}},
		{"z AS a, a AS z", {"z", "a"}, {"a", "z"}, {"a", "z"}},
		{"p AS z, z AS a", {"p", "z"}, {"z", "a"}, {"z", "a"}},
		{"z AS \"v,1\", a AS `e``2`", {"z", "a"}, {"v,1", "e`2"}, {"\"v,1\"", "`e``2`"}},
		{"z AS Tag, a AS \"ta\\u0067\"", {"z", "a"}, {"Tag", "tag"}, {"Tag", "\"ta\\u0067\""}},
		{"z AS `\\U000054ag`, a AS tag", {"z", "a"}, {"Tag", "tag"}, {"`\\U000054ag`", "tag"}},
		{"z AS \"v\"\"1\", a AS `v\\u002C1`", {"z", "a"}, {"v\"1", "v,1"}, {"\"v\"\"1\"", "`v\\u002C1`"}},
		{"z AS \"TYPE\", a AS `TYPE `", {"z", "a"}, {"TYPE", "TYPE "}, {"\"TYPE\"", "`TYPE `"}},
		{"z AS café, a AS \"cafe\\u0301\"", {"z", "a"}, {"café", "cafe\xCC\x81"}, {"café", "\"cafe\\u0301\""}}
	};
	GqlGraphRef working;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("sort_null_sites", false, GetSessionUserId());
	for (int i = 0; i < lengthof(quantifiers); i++)
		for (int j = 0; j < lengthof(cases); j++)
			for (int optional = 0; optional <= 1; optional++)
			{
				const char *source = psprintf("USE sort_null_sites MATCH (p:OuterRow) RETURN EXISTS { "
											  "%sMATCH (p)-[a:TailEdge]->(z:InnerRow) RETURN %s%s } AS hit",
											  optional ? "OPTIONAL " : "", quantifiers[i], cases[j].items);
				GqlQuery   *parent = parse_test_request(source);
				GqlQuery   *child = first_exists_child(parent);
				bool		star = !strcmp(cases[j].items, "*");

				VERIFY((child->return_star_position != 0) == star);
				VERIFY(list_length(child->projections) == (star ? 0 : 2));
				VERIFY(gql_plan_query(parent, &working, NULL, false, false, false, false, false, false, NULL));
				check_linear_sites(parent);
				VERIFY(child == checked_exists_child(parent) && child->distinct == (i == 2));
				VERIFY(gql_closed_field_type(child->sites->projection.input.record, "p"));
				check_return_list_inputs(child, star);
				VERIFY(list_length(child->sites->composite.output.preferred) == 2);
				for (int k = 0; k < 2; k++)
					check_return_alias(child, k, cases[j].variables[k], cases[j].names[k], cases[j].tokens[k], optional);
			}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§14.4, 14.10, 14.11 and 16.17. The outer field p is fixed.
 * An inner endpoint can refine its type without adding it to RETURN *.
 * Observe the ORDER BY input separately from the public heading. */
PG_FUNCTION_INFO_V1(pg_gql_test_correlated_order);

Datum
pg_gql_test_correlated_order(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *layout = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		entry_nullable = PG_GETARG_BOOL(2);
	bool		fixed_nullable = PG_GETARG_BOOL(3);
	bool		local_nullable = PG_GETARG_BOOL(4);
	bool		distinct = PG_GETARG_BOOL(5);
	int			count = PG_GETARG_INT32(6);
	bool		reversed = PG_GETARG_BOOL(7);
	bool		fixed_first = !strcmp(layout, "fixed_first");
	bool		swapped = fixed_first || !strcmp(layout, "swapped");
	bool		both = !strcmp(layout, "both");
	bool		renamed = both || !strcmp(layout, "renamed");
	bool		outer = renamed || !strcmp(layout, "outer");
	bool		a_first = swapped || !strcmp(layout, "star");
	bool		hidden = renamed && !distinct;
	const char *first = both ? "e" : "a";
	const char *other = renamed ? "v" : "z";
	GqlGraphRef working;
	GqlQuery   *parent;
	GqlQuery   *child;
	const List *written;
	const List *fields;
	const GqlWorkingTypes *input;
	const GqlValueType *entry;
	const GqlValueType *fixed;
	const GqlValueType *edge;
	const GqlValueType *node;
	const GqlValueType *a;
	const GqlValueType *z;
	const GqlPageSites *site;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("sort_null_sites", false, GetSessionUserId());
	parent = parse_test_request(source);
	child = first_exists_child(parent);
	VERIFY((child->return_star_position != 0) == !strcmp(layout, "star"));
	VERIFY(list_length(child->projections) == (child->return_star_position ? 0 : 2));
	written = list_copy(child->result_page.order_by);
	VERIFY(count >= 3 && list_length(written) == count);
	VERIFY(gql_plan_query(parent, &working, NULL, false, false, false, false, false, false, NULL));
	check_linear_sites(parent);
	VERIFY(child == checked_exists_child(parent) && child->distinct == distinct);
	check_return_list_inputs(child, !strcmp(layout, "star"));
	input = &child->sites->projection.input;
	entry = gql_closed_field_type(child->sites->composite.input.record, "p");
	fixed = gql_closed_field_type(input->record, "p");
	VERIFY(entry && entry->family == GQL_TYPED_NODE && entry->nullable == entry_nullable);
	VERIFY(fixed && fixed->family == GQL_TYPED_NODE && fixed->nullable == fixed_nullable);
	VERIFY(list_length(input->record->fields) == 1 && list_length(input->table->element->fields) == 2);
	edge = gql_closed_field_type(input->table->element, "a");
	node = gql_closed_field_type(input->table->element, "z");
	VERIFY(edge && edge->family == GQL_TYPED_EDGE && edge->nullable == local_nullable);
	VERIFY(node && node->family == GQL_TYPED_NODE && node->nullable == local_nullable);

	fields = child->sites->composite.output.preferred;
	VERIFY(list_length(fields) == 2 && list_length(child->sites->composite.result->element->fields) == 2);
	VERIFY(!strcmp(((GqlTypeField *) linitial(fields))->name, a_first ? first : other));
	VERIFY(!strcmp(((GqlTypeField *) lsecond(fields))->name, a_first ? other : first));
	a = checked_result_field(child, first, swapped ? GQL_TYPED_NODE : GQL_TYPED_EDGE,
							 fixed_first ? fixed_nullable : local_nullable, -1);
	z = checked_result_field(child, other, swapped ? GQL_TYPED_EDGE : GQL_TYPED_NODE,
							 outer ? fixed_nullable : local_nullable, -1);
	VERIFY(!gql_type_precedence(a, fixed_first ? fixed : swapped ? node : edge));
	VERIFY(!gql_type_precedence(z, outer ? fixed : swapped ? edge : node));

	/* Only the ordinary extended RETURN retains discarded locals.
	 * Fixed p stays in the record and never enters the public row. */
	site = check_bound_page(&child->result_page, written,
							hidden ? (both ? 4 : 3) : 2, 1, false);
	VERIFY(site->input.table == child->sites->terminal.input.table);
	check_sort_list_inputs(&child->sites->terminal.input, written);
	VERIFY(gql_closed_field_type(site->key.record, "p") == fixed);
	VERIFY(!gql_closed_field_type(site->input.table->element, "p"));
	if (renamed)
	{
		const GqlValueType *extra = gql_closed_field_type(site->key.record, "z");

		VERIFY(hidden ? extra && !gql_type_precedence(extra, node) : !extra);
		if (both)
		{
			extra = gql_closed_field_type(site->key.record, "a");
			VERIFY(hidden ? extra && !gql_type_precedence(extra, edge) : !extra);
		}
	}
	VERIFY(list_length(child->result_page.order_by) == 2);
	VERIFY(linitial(child->result_page.order_by) == linitial(written));
	VERIFY(lsecond(child->result_page.order_by) == lsecond(written));
	foreach(cell, written)
	{
		const GqlOrderKey *key = lfirst(cell);
		int			i = foreach_current_index(cell);
		bool		is_other = reversed ? i == 0 : i != 0;
		int			column = a_first ? 1 : 2;
		const GqlValueType *expected = is_other ? z : a;
		const GqlValueType *actual;

		VERIFY(key->expr && key->expr->variable && !strcmp(key->expr->variable, is_other ? other : first));
		VERIFY(key->column == (is_other ? 3 - column : column));
		VERIFY(key->descending == (reversed ? i % 2 == 0 : i % 2 != 0) && key->nulls_first == key->descending);
		actual = gql_closed_field_type(site->key.record, key->expr->variable);
		VERIFY(actual && !gql_type_precedence(actual, expected));
		actual = gql_projection_site_type(key->expr, site->key.record, true);
		VERIFY(actual && !gql_type_precedence(actual, expected));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.9. COUNT of a binding uses its ID for execution but the
 * argument is still a node or edge in the amended operand record. */
PG_FUNCTION_INFO_V1(pg_gql_test_counted_reference);

Datum
pg_gql_test_counted_reference(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		nested = PG_GETARG_BOOL(1);
	bool		node = PG_GETARG_BOOL(2);
	bool		nullable = PG_GETARG_BOOL(3);
	bool		explicit_id = PG_GETARG_BOOL(4);
	GqlQuery   *query;
	const GqlExpr *item;
	GqlReturnItemSites sites;
	const GqlValueType *host;
	const GqlValueType *operand;
	const GqlValueType *result;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query("ctx25", source);
	if (nested)
		query = checked_exists_child(query);
	checked_return_row(query);
	item = linitial(query->projections);
	VERIFY(item->kind == GQL_EXPR_AGGREGATE && item->aggregate == GQL_AGG_COUNT && item->operand);
	sites = gql_ungrouped_item(query->sites, item);
	host = gql_closed_field_type(sites.operand->record, "host");
	VERIFY(host && host->family == (node ? GQL_TYPED_NODE : GQL_TYPED_EDGE) && host->nullable == nullable);
	result = checked_result_field(query, "z", GQL_TYPED_DEC, false, 0);
	VERIFY(result->bounds.kind == GQL_BOUND_SIGNED && result->bounds.upper == 64);
	operand = gql_projection_site_type(item->operand, sites.operand->record, false);
	VERIFY(operand && (explicit_id ? operand->family == GQL_TYPED_ANY :
					   !gql_type_precedence(host, operand)));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§14.10 SR 4 c VII–XII and 21.3 SR 22–23. Do not count physical
 * aggregate operands as logical columns. The printable sort1 is public,
 * and even an aggregate sharing its value needs its own private key. */
static void
check_generated_sort(const char *source, int count, bool mixed, bool grouped)
{
	GqlQuery   *q = working_query(source);
	const GqlWorkingTypes *heading = &q->sites->terminal.input;
	const GqlWorkingTypes *result = &q->sites->composite.output;
	int			width = 1 + count + grouped;
	const GqlPageSites *site = check_bound_page(&q->result_page, q->terminal_keys, width, 0, false);
	const GqlTypeField *first = linitial(heading->preferred);

	VERIFY(list_length(q->terminal_keys) == count + mixed);
	VERIFY(site->input.table == heading->table && heading->table == q->sites->projection.output.table);
	VERIFY(list_length(heading->preferred) == width && list_length(q->sites->terminal.output.preferred) == width);
	VERIFY(!strcmp(first->name, "sort1") && first->type->family == GQL_TYPED_DEC && !first->type->nullable);
	VERIFY(list_length(result->preferred) == 1 && list_length(result->table->element->fields) == 1);
	VERIFY(gql_closed_field_type(result->table->element, "sort1") == first->type);
	for (int i = 1; i <= count; i++)
	{
		const GqlTypeField *field = list_nth(heading->preferred, i);
		uint32		family = !mixed || i == 3 ? GQL_TYPED_DEC : i == 1 ? GQL_TYPED_BOOL : GQL_TYPED_NODE;
		char		expected[32];

		snprintf(expected, sizeof(expected), GQL_PRIVATE_PREFIX "sort%d", i);
		VERIFY(!strcmp(field->name, expected) && !gql_visible_binding_name(field->name));
		VERIFY(field->type->family == family);
		VERIFY(gql_closed_field_type(site->key.record, expected) == field->type);
		VERIFY(!gql_closed_field_type(result->table->element, expected));
	}
	if (grouped)
	{
		const GqlTypeField *group = llast(heading->preferred);

		VERIFY(!strcmp(group->name, "sort0") && group->type->family == GQL_TYPED_NODE);
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_generated_sort);

Datum
pg_gql_test_generated_sort(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const aliases[] = {"sort1", "\"sort1\"", "`\\u0073ort1`"};
	static const int widths[] = {63, 64, 65, 129};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int distinct = 0; distinct <= 1; distinct++)
	{
		const char *prefix = distinct ? "DISTINCT " : "";

		for (int i = 0; i < lengthof(aliases); i++)
			for (int grouped = 0; grouped <= 1; grouped++)
			{
				const char *base = psprintf("USE generated_sort MATCH (sort0:M) RETURN %sCOUNT(*) AS %s%s ORDER BY ",
											prefix, aliases[i], grouped ? " GROUP BY sort0" : "");

				check_generated_sort(psprintf("%sCOUNT(sort0),COUNT(sort0) DESC,COUNT(*)", base), 3, false, grouped);
				check_generated_sort(psprintf("%sCOUNT(sort0)>sort1,MIN(sort0),COUNT(*),MIN(sort0) DESC,sort1", base),
									 4, true, grouped);
			}
		for (int i = 0; i < lengthof(widths); i++)
		{
			StringInfoData source;

			initStringInfo(&source);
			appendStringInfo(&source, "USE generated_sort MATCH (sort0:Absent) RETURN %sCOUNT(*) AS sort1 ORDER BY ",
							 prefix);
			for (int j = 0; j < widths[i]; j++)
				appendStringInfoString(&source, j == 0 ? "COUNT(sort0)+1" : ",COUNT(*)");
			check_generated_sort(source.data, widths[i], false, false);
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §21.3 SR 23. A local sort slot ends before its consumer sees the
 * heading. The private element references have a longer SQL lifetime. */
static void
check_sort_producer(const GqlQuery *producer)
{
	const GqlWorkingTypes *input;
	const GqlWorkingTypes *output;
	const GqlExpr *first;
	const GqlExpr *last;

	VERIFY(producer && producer->sites && list_length(producer->projections) == 3);
	input = &producer->sites->terminal.input;
	output = &producer->sites->composite.output;
	VERIFY(list_length(input->preferred) == 5 && list_length(output->preferred) == 3);
	VERIFY(list_length(output->table->element->fields) == 3);
	first = linitial(producer->projections);
	last = llast(producer->projections);
	VERIFY(!strcmp(first->alias, "sort1") && !strcmp(last->alias, "call_reference1"));
	VERIFY(first->publishes_match_reference && last->publishes_match_reference);
	for (int i = 0; i < 3; i++)
	{
		const GqlTypeField *field = list_nth(output->preferred, i);
		const GqlExpr *item = list_nth(producer->projections, i);

		VERIFY(!strcmp(field->name, item->alias) && !item->private_reference_result);
		VERIFY(field->type->family == (i == 1 ? GQL_TYPED_DEC : GQL_TYPED_NODE));
		VERIFY(gql_closed_field_type(input->table->element, field->name) == field->type);
	}
	for (int i = 1; i <= 2; i++)
	{
		char	   *slot = psprintf(GQL_PRIVATE_PREFIX "sort%d", i);

		VERIFY(gql_closed_field_type(input->table->element, slot));
		VERIFY(!gql_closed_field_type(output->table->element, slot));
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_sort_scope);

Datum
pg_gql_test_sort_scope(PG_FUNCTION_ARGS pg_attribute_unused())
{
	const char *source = "MATCH (n:M)-[:R]->(m) RETURN MIN(n) AS sort1, COUNT(*) AS c, MAX(m) AS call_reference1 "
		"ORDER BY COUNT(n)+1, COUNT(n)";
	GqlQuery   *q;
	GqlQuery   *child;
	GqlQuery   *nested;
	const GqlValueType *outer;
	const GqlValueType *inner;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	q = working_query(psprintf("USE sort_scope %s NEXT RETURN *", source));
	check_sort_producer(q->select_input);
	q = working_query(psprintf("USE sort_scope CALL () { %s } RETURN *", source));
	VERIFY(q->select_input && q->select_input->inline_call);
	check_sort_producer(q->select_input->inline_call->result);
	q = working_query("USE sort_scope MATCH (sort1:M) RETURN EXISTS { MATCH (m:M) "
					  "RETURN EXISTS { MATCH (r:M) RETURN COUNT(*) AS x ORDER BY COUNT(r)+1 } AS hit "
					  "GROUP BY hit ORDER BY COUNT(m)+1 } AS ok");
	child = first_exists_child(q);
	nested = first_exists_child(child);
	VERIFY(child->sites && nested->sites);
	outer = child->sites->terminal.input.table;
	inner = nested->sites->terminal.input.table;
	VERIFY(outer && inner && outer != inner);
	VERIFY(gql_closed_field_type(outer->element, GQL_PRIVATE_PREFIX "sort1"));
	VERIFY(gql_closed_field_type(inner->element, GQL_PRIVATE_PREFIX "sort1"));
	VERIFY(gql_closed_field_type(nested->sites->projection.input.record, "sort1"));
	VERIFY(!gql_closed_field_type(nested->sites->projection.input.record, GQL_PRIVATE_PREFIX "sort1"));
	VERIFY(!gql_closed_field_type(child->sites->composite.output.table->element, GQL_PRIVATE_PREFIX "sort1"));
	VERIFY(!gql_closed_field_type(nested->sites->composite.output.table->element, GQL_PRIVATE_PREFIX "sort1"));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§5.3.2.6 and 16.3 SR 11–14. Inspect the child before and after
 * projection. A correct EXISTS value alone cannot show that MATCH
 * retained both names or that RETURN * left the fixed name alone. */
PG_FUNCTION_INFO_V1(pg_gql_test_nested_yield);

Datum
pg_gql_test_nested_yield(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const GqlQuery *root;
	const GqlQuery *outer;
	const GqlQuery *child;
	const GqlValueType *incoming;
	const GqlValueType *row;
	const GqlValueType *result;
	const GqlValueType *a;
	const GqlValueType *m;
	GqlPatternSites pattern;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	root = fixed_result_query("child_records", source);
	outer = first_exists_child(root);
	child = predicate_exists_child(where_exists_term(outer->where));
	check_linear_sites(child);
	incoming = child->sites->linear.input.record;
	VERIFY(list_length(incoming->fields) == 1 && gql_closed_field_type(incoming, "a"));
	pattern = gql_pattern_sites(child, &child->sites->linear.input, child->npatterns, NULL);
	VERIFY(list_length(pattern.inner->fields) == 2);
	a = gql_closed_field_type(pattern.inner, "a");
	m = gql_closed_field_type(pattern.inner, "m");
	VERIFY(a && a->family == GQL_TYPED_NODE && !a->nullable);
	VERIFY(m && m->family == GQL_TYPED_NODE && !m->nullable);
	row = child->sites->return_row.record;
	VERIFY(row && !gql_type_precedence(row, pattern.inner));
	VERIFY(gql_returns_working_table(&child->sites->composite));
	result = child->sites->composite.result->element;
	VERIFY(list_length(result->fields) == 1 && gql_closed_field_type(result, "m"));
	VERIFY(!gql_type_precedence(gql_closed_field_type(result, "m"), m));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.9 SR 6. Compare the operands in both sites with a separately
 * planned projection and an independent expected type. Type precedence
 * ignores the nullability of individual alternatives of a union. */
static void
check_set_operand_type(const GqlValueType *actual, const GqlValueType *expected)
{
	ListCell   *a;
	ListCell   *b;

	VERIFY(actual && expected && !gql_type_precedence(actual, expected));
	VERIFY(list_length(actual->members) == list_length(expected->members));
	forboth(a, actual->members, b, expected->members)
		VERIFY(!gql_type_precedence(lfirst(a), lfirst(b)));
}

PG_FUNCTION_INFO_V1(pg_gql_test_set_operands);

Datum
pg_gql_test_set_operands(PG_FUNCTION_ARGS)
{
	const char *prefix = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *arg = text_to_cstring(PG_GETARG_TEXT_PP(1));
	const char *call = text_to_cstring(PG_GETARG_TEXT_PP(2));
	const char *expected = text_to_cstring(PG_GETARG_TEXT_PP(3));
	const GqlQuery *control;
	const GqlQuery *q;
	const GqlOrderKey *key;
	const GqlExpr *item;
	const GqlValueType *direct;
	const GqlValueType *domain;
	GqlReturnItemSites sites;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	control = fixed_result_query("ctx25", psprintf("%s RETURN %s AS v", prefix, arg));
	direct = gql_closed_field_type(control->sites->composite.result->element, "v");
	domain = test_scalar_property_domain(expected);
	if (domain)
		check_set_operand_type(direct, domain);
	else
	{
		GqlNumericDescriptor descriptor;

		VERIFY(direct && gql_numeric_descriptor(direct, &descriptor));
		VERIFY(!strcmp(descriptor.preferred, expected) && descriptor.nullable);
	}
	q = fixed_result_query("ctx25", psprintf("%s ORDER BY %s RETURN %s AS v", prefix, call, call));
	VERIFY(list_length(q->input_page.order_by) == 1 && list_length(q->projections) == 1);
	key = linitial(q->input_page.order_by);
	item = linitial(q->projections);
	VERIFY(key->sites && gql_unit_child_input(&key->sites->key));
	VERIFY(key->expr && gql_is_vertical_aggregate(key->expr) && key->expr->operand);
	VERIFY(gql_is_vertical_aggregate(item) && item->operand);
	VERIFY(key->expr->aggregate == item->aggregate && key->expr->distinct == item->distinct);
	sites = gql_ungrouped_item(q->sites, item);
	VERIFY(sites.operand == &q->sites->aggregate_row && gql_unit_child_input(sites.operand));
	VERIFY(!gql_type_precedence(sites.operand->record, key->sites->key.record));
	check_set_operand_type(gql_projection_site_type(key->expr->operand, key->sites->key.record, false), direct);
	check_set_operand_type(gql_projection_site_type(item->operand, sites.operand->record, false), direct);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.17.3 and 14.11. The bits refer to source parameters, independent
 * of both public column order and the record's canonical field order. */
PG_FUNCTION_INFO_V1(pg_gql_test_parameter_row);

Datum
pg_gql_test_parameter_row(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	int			scale = PG_GETARG_INT32(2);
	int			mask = PG_GETARG_INT32(3);
	bool		reversed = PG_GETARG_BOOL(4);
	bool		combined = PG_GETARG_BOOL(5);
	const char *names[] = {"z", "a", "b", "s", "u"};
	GqlQuery   *query;
	GqlTypeTest *record;
	GqlTypedLimit *limit;
	ListCell   *lc;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(1));
	VERIFY(list_length(query->projections) == lengthof(names));
	VERIFY(list_length(checked_return_row(query)->fields) == lengthof(names));
	record = gql_compile_type_test(query->sites->composite.result->element);
	VERIFY(record->not_null && list_length(record->limits) == 1);
	limit = linitial(record->limits);
	VERIFY(limit->type == RECORDOID && list_length(limit->fields) == lengthof(names));
	foreach(lc, query->projections)
	{
		const GqlExpr *expr = lfirst(lc);
		int			pos = foreach_current_index(lc);
		int			arg = reversed ? lengthof(names) - 1 - pos : pos;
		bool		nullable = (mask & (1 << arg)) != 0;
		const GqlValueType *type;
		GqlValueType *field;
		const GqlValueType *published;
		ListCell   *fc;
		int			found = 0;

		VERIFY(expr->alias && !strcmp(expr->alias, names[arg]));
		type = gql_projection_site_type(expr, query->sites->return_row.record, true);
		field = gql_closed_field_type(query->sites->projection.output.table->element, expr->alias);
		published = gql_closed_field_type(query->sites->composite.result->element, expr->alias);
		VERIFY(field && type && !gql_type_precedence(field, type));
		VERIFY(published && !gql_type_precedence(field, published));
		VERIFY(field->nullable == nullable && gql_compile_type_test(field)->not_null == !nullable);
		foreach(fc, limit->fields)
		{
			const GqlTypeTest *child = lfirst(fc);

			if (!strcmp(child->name, expr->alias))
			{
				VERIFY(child->not_null == !nullable);
				found++;
			}
		}
		VERIFY(found == 1);
		if (arg == 2 || arg == 3)
			VERIFY(field->family == (arg == 2 ? GQL_TYPED_BOOL : GQL_TYPED_STRING));
		else
		{
			GqlNumericDescriptor descriptor;
			const char *expected = arg == 0 ? psprintf("DECIMAL(%d,%d)", 131072 + scale, scale) :
				arg == 1 ? "FLOAT64" : combined ? "DECIMAL(131072,0)" : "INT32";

			VERIFY(gql_numeric_descriptor(field, &descriptor));
			VERIFY(!strcmp(descriptor.preferred, expected));
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.14.3 D8. Check the frame returned by the request against each
 * component separately and against the compiled union. In this fixture
 * the material components are disjoint, while NULL belongs to all. */
static bool
frame_in_component(GqlValueType *type, Datum value, bool missing)
{
	GqlTypeTest *test = gql_compile_type_test(type);
	Oid			types[] = {gql_type_oid("property_scalar"), INT4OID, INT4ARRAYOID};
	Datum		args[] = {value, Int32GetDatum(test->mask), PointerGetDatum(scalar_type_test_limits(test))};
	bool		isnull;
	Datum		result;

	if (missing)
		return !test->not_null;
	VERIFY(SPI_execute_with_args("SELECT gql._scalar_is_typed($1,$2,$3)",
								 lengthof(types), types, args, NULL, true, 1) == SPI_OK_SELECT);
	VERIFY(SPI_processed == 1);
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	VERIFY(!isnull);
	return DatumGetBool(result);
}

/* §§4.16.5.1 D9 and 20.21 SR 2. Type precedence does not distinguish
 * a known scale from an equal bound on a deferred declaration. */
static void
check_signed_scale(const GqlQuery *query, const GqlValueType *field, int64 limit, int signs,
				   const char *extremum)
{
	const GqlValueType *table = query->sites->projection.output.table->element;
	const GqlValueType *row = query->sites->return_row.record;
	const GqlValueType *columns[] = {
		gql_closed_field_type(table, "v"), gql_closed_field_type(table, "u"),
		gql_closed_field_type(query->sites->composite.result->element, "u")
	};
	const GqlExpr *first;
	GqlScalarExpr *scalar;

	VERIFY(row && list_length(query->projections) == 2);
	first = linitial(query->projections);
	VERIFY(first->kind == GQL_EXPR_COMPOUND);
	scalar = first->compound;
	VERIFY(signs > 0 && field->deferred_scale_limit == limit);
	for (int i = 0; i < lengthof(columns); i++)
	{
		VERIFY(columns[i] && !gql_type_precedence(field, columns[i]));
		VERIFY(columns[i]->deferred_exact_scale == field->deferred_exact_scale);
		VERIFY(columns[i]->deferred_scale_limit == limit);
	}
	/* Walk from the outer sign through every inner sign to the
	 * arithmetic primary, independently projected as u. */
	for (int i = 0; i <= signs; i++)
	{
		GqlExpr		child = {.kind = GQL_EXPR_COMPOUND, .compound = scalar};
		const GqlValueType *actual;
		bool		sign;
		bool		unit_extremum;

		VERIFY(scalar);
		sign = scalar->left && !scalar->right && !scalar->arithmetic_steps &&
			(scalar->kind == GQL_SCALAR_ADD || scalar->kind == GQL_SCALAR_SUBTRACT);
		VERIFY(sign == (i < signs));
		unit_extremum = scalar->kind == GQL_SCALAR_REFERENCE &&
			scalar->reference && scalar->reference->unit_extremum;
		if (!sign && extremum)
			VERIFY(unit_extremum);
		if (unit_extremum)
		{
			const GqlExpr *ref = scalar->reference;
			GqlReturnItemSites sites = gql_ungrouped_item(query->sites, first);
			const GqlValueType *arg;

			/* A reference to a unit extremum is a projection in its
			 * own right. Its argument uses the aggregate input row. */
			VERIFY(gql_is_vertical_aggregate(ref) && ref->operand);
			VERIFY(ref->aggregate == GQL_AGG_MIN || ref->aggregate == GQL_AGG_MAX);
			if (extremum)
			{
				const GqlExpr *control = lsecond(query->projections);

				VERIFY(strcmp(extremum, ref->aggregate == GQL_AGG_MIN ? "MIN" : "MAX") == 0);
				VERIFY(control && gql_is_vertical_aggregate(control) && control->operand);
				VERIFY(control->aggregate == ref->aggregate);
			}
			VERIFY(sites.row && sites.row->record == row && sites.operand == &query->sites->aggregate_row);
			VERIFY(sites.operand->record);
			arg = gql_projection_site_type(ref->operand, sites.operand->record, false);
			VERIFY(arg && !gql_type_precedence(field, arg));
			VERIFY(arg->deferred_exact_scale == field->deferred_exact_scale);
			VERIFY(arg->deferred_scale_limit == limit);
			actual = gql_projection_site_type(ref, row, true);
		}
		else
		{
			child.map_property = scalar->open_value;
			actual = gql_projection_site_type(&child, row, true);
		}
		VERIFY(actual && !gql_type_precedence(field, actual));
		VERIFY(actual->deferred_exact_scale == field->deferred_exact_scale);
		VERIFY(actual->deferred_scale_limit == limit);
		check_factor_type(scalar, actual);
		if (sign)
			scalar = scalar->left;
	}
}

/* A STRING result alone cannot expose widening of the length's type.
 * Compare each lexical argument, its unit extremum and the actual
 * primary used by LEFT or RIGHT with a separately planned projection. */
static void
check_slice_extremum(const GqlQuery *query, const GqlValueType *control,
                     const char *alias, bool nullable)
{
	const GqlExpr *item = linitial(query->projections);
	const GqlScalarExpr *length;
	const GqlExpr *ref;
	GqlReturnItemSites sites;
	const GqlValueType *types[3];
	const GqlValueType *field;

	VERIFY(query->sites && item->kind == GQL_EXPR_COMPOUND && item->compound);
	VERIFY(item->compound->kind == GQL_SCALAR_LEFT || item->compound->kind == GQL_SCALAR_RIGHT);
	length = item->compound->right;
	VERIFY(length && length->kind == GQL_SCALAR_REFERENCE && length->reference);
	ref = length->reference;
	VERIFY(gql_is_vertical_aggregate(ref) && ref->operand && ref->unit_extremum);
	VERIFY(ref->aggregate == GQL_AGG_MIN || ref->aggregate == GQL_AGG_MAX);
	sites = gql_ungrouped_item(query->sites, item);
	VERIFY(sites.row == &query->sites->return_row && gql_unit_child_input(sites.row));
	VERIFY(sites.operand == &query->sites->aggregate_row && gql_unit_child_input(sites.operand));
	types[0] = gql_projection_site_type(ref->operand, sites.operand->record, false);
	types[1] = gql_projection_site_type(ref, sites.row->record, true);
	types[2] = gql_scalar_site_type(length);
	VERIFY(control);
	for (int i = 0; i < lengthof(types); i++)
	{
		VERIFY(types[i] && !gql_type_precedence(types[i], control));
		VERIFY(types[i]->nullable == control->nullable);
		VERIFY(types[i]->deferred_exact_scale == control->deferred_exact_scale);
		VERIFY(types[i]->deferred_scale_limit == control->deferred_scale_limit);
	}
	VERIFY(item->alias && !strcmp(item->alias, alias));
	field = gql_closed_field_type(checked_return_row(query), alias);
	VERIFY(field && field->family == GQL_TYPED_STRING && field->nullable == nullable);
}

PG_FUNCTION_INFO_V1(pg_gql_test_slice_extrema);

Datum
pg_gql_test_slice_extrema(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *other = text_to_cstring(PG_GETARG_TEXT_PP(1));
	ArrayType  *arguments = PG_GETARG_ARRAYTYPE_P(2);
	int			count = PG_GETARG_INT32(3);
	bool		nullable = PG_GETARG_BOOL(4);
	GqlGraphRef working;
	GqlQuery   *query;
	const GqlValueType *row;
	List	   *children = NIL;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	row = checked_return_row(comparison_site_query("ctx25", other, arguments));
	query = parse_test_request_with_parameters(source, gql_read_bound_parameters(arguments, true));
	if (count)
		children = case_exists_occurrences(linitial(query->projections));
	VERIFY(list_length(children) == count);
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	if (!count)
		check_slice_extremum(query, gql_closed_field_type(row, "a"), "a", nullable);
	foreach(cell, children)
	{
		const GqlExpr *probe = lfirst(cell);
		int			index = foreach_current_index(cell);
		const char *alias = index % 2 ? "z" : "a";

		VERIFY(probe->exists_run_member == (index != 0));
		check_slice_extremum(probe->exists_match, gql_closed_field_type(row, alias), alias, nullable);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§20.21 SR 2–3 and 4.8.1. The unsigned projection and each
 * actual sign and primary must agree, including in an input key.
 * Reject an agreement on a nonnumeric or unresolved marker. */
PG_FUNCTION_INFO_V1(pg_gql_test_factor_primary);

Datum
pg_gql_test_factor_primary(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	ArrayType  *args = PG_GETARG_ARRAYTYPE_P(1);
	int			depth = PG_GETARG_INT32(2);
	bool		initial = PG_GETARG_BOOL(3);
	const GqlQuery *query;
	const GqlValueType *row;
	const GqlValueType *peer;
	const GqlOrderKey *key;
	GqlNumericDescriptor number;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, args);
	VERIFY(list_length(query->projections) == 2);
	VERIFY(list_length(query->initial_page.order_by) == (initial ? 1 : 0));
	VERIFY(list_length(query->input_page.order_by) == (initial ? 0 : 1));
	key = linitial(initial ? query->initial_page.order_by : query->input_page.order_by);
	VERIFY(key && key->sites && gql_unit_child_input(&key->sites->key));
	row = checked_return_row(query);
	peer = gql_closed_field_type(row, "u");
	VERIFY(peer && !peer->open);
	if (peer->family == GQL_TYPED_ANY)
	{
		ListCell   *cell;

		VERIFY(peer->members);
		foreach(cell, peer->members)
			VERIFY(gql_numeric_descriptor(lfirst(cell), &number));
	}
	else
		VERIFY(gql_numeric_descriptor(peer, &number));
	for (int i = 0; i < 2; i++)
	{
		const GqlExpr *item = i ? key->expr : linitial(query->projections);
		const GqlValueType *type = i ? gql_projection_site_type(item, key->sites->key.record, true) :
			gql_closed_field_type(row, "v");
		const GqlScalarExpr *factor;

		VERIFY(item && item->kind == GQL_EXPR_COMPOUND && item->compound);
		factor = item->compound;
		check_factor_type(factor, type);
		for (int j = 0; j <= depth; j++)
		{
			bool		sign;

			VERIFY(factor);
			sign = factor->left && !factor->right && !factor->arithmetic_steps &&
				(factor->kind == GQL_SCALAR_ADD || factor->kind == GQL_SCALAR_SUBTRACT);
			VERIFY(sign == (j < depth));
			check_factor_type(factor, peer);
			factor = factor->left;
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

PG_FUNCTION_INFO_V1(pg_gql_test_union_component);

Datum
pg_gql_test_union_component(PG_FUNCTION_ARGS)
{
	static const uint32 families[] = {
		GQL_TYPED_BOOL, GQL_TYPED_DEC, GQL_TYPED_FLOAT, GQL_TYPED_STRING
	};
	char	   *source;
	int			scale;
	bool		property;
	GqlQuery   *query;
	GqlValueType *field;
	const GqlValueType *projected;
	ListCell   *cell;
	int			count = 0;
	bool		missing;
	Datum		value;

	VERIFY(PG_NARGS() >= 3 && PG_NARGS() <= 8);
	VERIFY(!PG_ARGISNULL(0) && !PG_ARGISNULL(1));
	VERIFY(PG_NARGS() < 4 || !PG_ARGISNULL(3));
	missing = PG_ARGISNULL(2);
	value = missing ? (Datum) 0 : PG_GETARG_DATUM(2);
	source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	scale = PG_GETARG_INT32(1);
	property = scale == -1;
	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = PG_NARGS() >= 4 ? comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(3)) :
		working_query(source);
	/* §14.11. Only ungrouped RETURN amends a row for each item.
	 * Check the published column against RETURN even for an empty
	 * grouping set or a grouping key with no input rows. */
	if (query->grouping == GQL_GROUP_NONE)
		checked_return_row(query);
	else
		VERIFY(!query->sites->return_row.record && !query->sites->return_row.table);
	field = gql_closed_field_type(query->sites->composite.result->element, "v");
	projected = gql_closed_field_type(query->sites->projection.output.table->element, "v");
	VERIFY(field && field->family == GQL_TYPED_ANY && !field->open && field->nullable);
	VERIFY(projected && !gql_type_precedence(field, projected));
	VERIFY(field->deferred_exact_scale == projected->deferred_exact_scale);
	/* A known product can have the same scale as the full exact
	 * domain. The fifth argument distinguishes their declarations. */
	if (PG_NARGS() >= 5)
	{
		VERIFY(!property && !PG_ARGISNULL(4));
		VERIFY(field->deferred_exact_scale == PG_GETARG_BOOL(4));
	}
	if (PG_NARGS() == 6)
	{
		VERIFY(!PG_ARGISNULL(5));
		VERIFY(field->deferred_scale_limit == PG_GETARG_INT32(5));
		VERIFY(projected->deferred_scale_limit == field->deferred_scale_limit);
	}
	if (PG_NARGS() >= 7)
	{
		VERIFY(!PG_ARGISNULL(5) && !PG_ARGISNULL(6));
		VERIFY(PG_NARGS() == 7 || !PG_ARGISNULL(7));
		check_signed_scale(query, field, PG_GETARG_INT32(5), PG_GETARG_INT32(6),
						   PG_NARGS() == 8 ? text_to_cstring(PG_GETARG_TEXT_PP(7)) : NULL);
	}
	VERIFY(list_length(field->members) == (property ? 4 : 2));
	foreach(cell, field->members)
	{
		GqlValueType *leaf = lfirst(cell);
		int			index = foreach_current_index(cell) + (property ? 0 : 1);

		VERIFY(leaf->family == families[index] && leaf->nullable && !leaf->open && !leaf->bounds.kind);
		if (leaf->family == GQL_TYPED_DEC)
			check_numeric_site(leaf, "DECIMAL", true, property ? 16383 : scale);
		else if (leaf->family == GQL_TYPED_FLOAT)
			check_numeric_site(leaf, "FLOAT64", true, 10);
		if (frame_in_component(leaf, value, missing))
		{
			if (!missing)
			{
				GqlPropertyScalar frame;

				gql_decode_property_scalar(DatumGetByteaPP(value), &frame);
				VERIFY((leaf->family == GQL_TYPED_BOOL && frame.kind == GQL_PROPERTY_BOOL) ||
					   (leaf->family == GQL_TYPED_STRING && frame.kind == GQL_PROPERTY_STRING) ||
					   (leaf->family == GQL_TYPED_FLOAT && frame.kind == GQL_PROPERTY_FLOAT) ||
					   (leaf->family == GQL_TYPED_DEC &&
						(frame.kind == GQL_PROPERTY_INT || frame.kind == GQL_PROPERTY_EXACT)));
			}
			count++;
		}
	}
	VERIFY(missing ? count == list_length(field->members) : count <= 1);
	VERIFY(frame_in_component(field, value, missing) == (count > 0));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(count > 0);
}

/* §22.20 SR 2. Test the complete comparator, including the scale key
 * shared by all general decimals above the bounded precision range. */
PG_FUNCTION_INFO_V1(pg_gql_test_declared_order);

Datum
pg_gql_test_declared_order(PG_FUNCTION_ARGS)
{
	const int64 precisions[] = {
		INT32_MAX, (int64) INT32_MAX + 1, (int64) INT32_MAX + 2,
		INT64_MAX / 3322, INT64_MAX / 3322 + 1, INT64_MAX - 1, INT64_MAX
	};
	GqlValueType *types[lengthof(precisions) + 1];
	GqlNumericDescriptor descriptor;

	for (int i = 0; i < lengthof(precisions); i++)
	{
		int64		scale = precisions[i] - GQL_MAX_EXACT_INTEGER_DIGITS;

		types[i] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scale, true);
		VERIFY(gql_numeric_descriptor(types[i], &descriptor));
		VERIFY(descriptor.precision == precisions[i] && descriptor.scale == scale);
		VERIFY(!strcmp(descriptor.preferred, psprintf("DECIMAL(" INT64_FORMAT "," INT64_FORMAT ")",
													 precisions[i], scale)));
	}
	types[lengthof(precisions)] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, -1, true);
	VERIFY(!gql_numeric_descriptor(types[lengthof(precisions)], &descriptor));
	for (int i = 0; i < lengthof(types); i++)
		for (int j = 0; j < lengthof(types); j++)
			VERIFY(gql_type_precedence(types[i], types[j]) == (i > j) - (i < j));
	PG_RETURN_BOOL(true);
}

/* §§20.9 SR 6 and 8 c), 21.2 SR 67. The comparison supplies a type
 * to one bare NULL under MIN or MAX. Its JSONB carrier and the outer
 * Boolean result alone cannot distinguish that type from ID085. */
static bool
check_extremum_operand(GqlScalarExpr *operand, const GqlValueType *row, const char *expected)
{
	GqlScalarExpr *factor = operand;
	const GqlExpr *aggregate;
	const GqlExpr *input;
	const GqlValueType *context;
	const GqlValueType *arg;
	const GqlValueType *result;

	while (operand->left && !operand->right && !operand->arithmetic_steps &&
		   (operand->kind == GQL_SCALAR_ADD || operand->kind == GQL_SCALAR_SUBTRACT))
		operand = operand->left;
	if (operand->kind != GQL_SCALAR_REFERENCE)
		return false;
	aggregate = operand->reference;
	if (!aggregate || !gql_is_vertical_aggregate(aggregate) ||
		(aggregate->aggregate != GQL_AGG_MIN && aggregate->aggregate != GQL_AGG_MAX))
		return false;
	input = aggregate->operand;
	if (!input || input->kind != GQL_EXPR_COMPOUND || !input->compound ||
		!untyped_null_literal(input->compound))
		return false;
	VERIFY(aggregate->unit_extremum && aggregate->type == JSONBOID && input->type == JSONBOID);
	VERIFY(!input->compound->default_null_type);
	/* A missing or conflicting peer supplies no declaration. */
	if (!*expected)
	{
		const GqlValueType *primary = gql_scalar_site_type(operand);

		VERIFY(!input->compound->value.comparison_null_type);
		VERIFY(primary && primary->family == GQL_TYPED_NULL && primary->nullable);
		for (; factor != operand; factor = factor->left)
			check_factor_type(factor, primary);
		return true;
	}
	VERIFY(check_comparison_null_operand(input->compound, NULL, expected));
	context = input->compound->value.comparison_null_type;
	VERIFY(context && (gql_is_numeric_family(context->family) || context->family == GQL_TYPED_STRING ||
					   (context->family == GQL_TYPED_ANY && !context->open && context->members &&
						!context->deferred_exact_scale)));
	arg = gql_projection_site_type(input, row, false);
	result = gql_projection_site_type(aggregate, row, true);
	VERIFY(arg && arg->nullable && !gql_type_precedence(arg, context));
	VERIFY(result && result->nullable && !gql_type_precedence(result, context));
	check_factor_type(operand, context);
	for (; factor != operand; factor = factor->left)
	{
		const GqlValueType *signed_type = numeric_site_type(factor, expected, true);

		VERIFY(!gql_type_precedence(signed_type, context));
		check_factor_type(factor, context);
	}
	return true;
}

PG_FUNCTION_INFO_V1(pg_gql_test_extremum_comparison);

Datum
pg_gql_test_extremum_comparison(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *expected = text_to_cstring(PG_GETARG_TEXT_PP(1));
	const GqlQuery *query;
	int			page = PG_NARGS() == 4 ? PG_GETARG_INT32(3) : 0;
	List	   *keys;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_NARGS() >= 3 ? PG_GETARG_ARRAYTYPE_P(2) : NULL);
	VERIFY(list_length(query->projections) == 1);
	VERIFY(list_length(query->initial_page.order_by) == (page == 1 ? 1 : 0));
	VERIFY(list_length(query->input_page.order_by) == (page == 2 ? 1 : 0));
	keys = page == 1 ? query->initial_page.order_by : query->input_page.order_by;
	for (int i = 0; i <= list_length(keys); i++)
	{
		const GqlOrderKey *key = i ? linitial(keys) : NULL;
		const GqlExpr *item = key ? key->expr : linitial(query->projections);
		const GqlScalarExpr *test;
		const GqlValueType *row;
		int			checked = 0;

		VERIFY(!key || (key->sites && gql_unit_child_input(&key->sites->key)));
		row = key ? key->sites->key.record : query->sites->return_row.record;
		VERIFY(item && item->kind == GQL_EXPR_COMPOUND && item->compound);
		test = item->compound;
		VERIFY(test->kind == GQL_SCALAR_COMPARE && test->left && test->right);
		checked += check_extremum_operand(test->left, row, expected);
		checked += check_extremum_operand(test->right, row, expected);
		VERIFY(checked == 1);
	}
	checked_result_field(query, "v", GQL_TYPED_BOOL, true, -1);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* Look at the original WHERE operand. Planning can replace an
 * arithmetic subtree with a program selected by occurrence. */
static bool
has_exists_arithmetic_program(const GqlScalarExpr *expr)
{
	check_stack_depth();
	for (; expr; expr = gql_scalar_tail(expr))
	{
		if (expr->arithmetic_program_sql)
			return true;
		if (expr->left && has_exists_arithmetic_program(expr->left))
			return true;
	}
	return false;
}

PG_FUNCTION_INFO_V1(pg_gql_test_exists_term_program);

Datum
pg_gql_test_exists_term_program(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		varying = PG_GETARG_BOOL(1);
	GqlGraphRef working;
	GqlQuery   *query;
	List	   *occurrences;
	const GqlExpr *first;
	const GqlQuery *child;
	const GqlPredicate *where;
	const GqlScalarExpr *operand;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	query = parse_test_request(source);
	occurrences = case_exists_occurrences(linitial(query->projections));
	VERIFY(list_length(occurrences) == 180);
	first = linitial(occurrences);
	child = first->exists_match;
	where = child->nmatch_clauses ? child->match_clauses[0].where : child->where;
	VERIFY(where && where->kind == GQL_PREDICATE_TEST);
	VERIFY(where->data.test.left && where->data.test.left->kind == GQL_EXPR_COMPOUND);
	operand = where->data.test.left->compound;
	VERIFY(operand && !has_exists_arithmetic_program(operand));
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	VERIFY(first->exists_run && ((const GqlExpr *) lsecond(occurrences))->exists_run_member);
	VERIFY(has_exists_arithmetic_program(operand) == varying);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* The planner can replace a WHERE comparison by a Boolean test.
 * Save the numeric operand before planning either version. */
static GqlScalarExpr *
exists_term_operand(const GqlExpr *arm)
{
	const GqlQuery *child = arm->exists_match;
	const GqlPredicate *where = child->nmatch_clauses ? child->match_clauses[0].where : child->where;

	VERIFY(where && where->kind == GQL_PREDICATE_TEST);
	VERIFY(where->data.test.left && where->data.test.left->kind == GQL_EXPR_COMPOUND);
	return where->data.test.left->compound;
}

/* Copy only the path to the single variable operator in this fixture.
 * Keep the representative's resolved property references intact. */
static GqlScalarExpr *
term_variant(GqlScalarExpr *expr, const GqlScalarExpr *control, const GqlScalarExpr **slot)
{
	GqlScalarExpr *left;
	GqlScalarExpr *right;
	GqlScalarExpr *copy;

	if (!expr)
		return NULL;
	check_stack_depth();
	VERIFY(control);
	left = term_variant(expr->left, control->left, slot);
	right = term_variant(expr->right, control->right, slot);
	if (!right && left && (expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT))
		check_factor_type(expr, gql_scalar_site_type(control));
	if (!expr->arithmetic_op_sql && left == expr->left && right == expr->right)
		return expr;
	copy = palloc_object(GqlScalarExpr);
	*copy = *expr;
	copy->left = left;
	copy->right = right;
	if (expr->arithmetic_op_sql)
	{
		VERIFY(!*slot && left && right);
		*slot = expr;
		copy->kind = control->kind;
		copy->arithmetic_op_sql = NULL;
		check_factor_type(left, gql_scalar_site_type(control->left));
		check_factor_type(right, gql_scalar_site_type(control->right));
		check_factor_type(copy, gql_scalar_site_type(control));
	}
	return copy;
}

static void
check_term_domain(const GqlValueType *type, int limit)
{
	VERIFY(type && type->family == GQL_TYPED_ANY && !type->open && type->nullable);
	VERIFY(type->deferred_exact_scale == (limit != 0) && type->deferred_scale_limit == limit);
	VERIFY(list_length(type->members) == 2);
	check_numeric_site(linitial(type->members), "DECIMAL", true, limit ? 16383 : 1000);
	check_numeric_site(lsecond(type->members), "FLOAT64", true, 10);
}

/* §§4.14.4.3 and 20.21. Check the common bound and each operator's
 * declaration against two independent, unshared WHERE operands. */
PG_FUNCTION_INFO_V1(pg_gql_test_shared_term_sites);

Datum
pg_gql_test_shared_term_sites(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	char	   *shorter = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		property = PG_GETARG_BOOL(2);
	bool		reversed = PG_GETARG_BOOL(3);
	bool		last = PG_GETARG_BOOL(4);
	GqlGraphRef working;
	GqlQuery   *query;
	GqlQuery   *independent;
	List	   *entries;
	List	   *controls;
	const GqlExpr *first;
	GqlScalarExpr *operand;
	GqlScalarExpr *reference[2];
	const GqlScalarExpr *varying = NULL;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	working = gql_validate_query_graph("ctx25", false, GetSessionUserId());
	query = parse_test_request(source);
	independent = parse_test_request(shorter);
	entries = case_exists_occurrences(linitial(query->projections));
	controls = case_exists_occurrences(linitial(independent->projections));
	VERIFY(list_length(entries) == 180 && list_length(controls) == 2);
	first = linitial(entries);
	operand = exists_term_operand(first);
	for (int i = 0; i < 2; i++)
		reference[i] = exists_term_operand(list_nth(controls, i));
	VERIFY(gql_plan_query(query, &working, NULL, false, false, false, false, false, false, NULL));
	VERIFY(gql_plan_query(independent, &working, NULL, false, false, false, false, false, false, NULL));
	VERIFY(first->exists_run && !has_exists_arithmetic_program(operand));
	check_term_domain(gql_scalar_site_type(operand), property ? 16387 : 0);
	for (int i = 0; i < 2; i++)
	{
		const GqlScalarExpr *slot = NULL;
		bool		multiply = (i == 0) != reversed;
		GqlScalarExpr *copy = term_variant(operand, reference[i], &slot);
		const GqlValueType *control = gql_scalar_site_type(reference[i]);

		VERIFY(!((const GqlExpr *) list_nth(controls, i))->exists_run);
		VERIFY(slot && (!varying || slot == varying));
		varying = slot;
		check_term_domain(control, property && multiply ? 16387 : 0);
		check_factor_type(copy, control);
	}
	for (int i = 0; i < 180; i++)
	{
		bool		alternate = (last ? i < 179 : i % 2 == 0) == reversed;
		GqlScalarKind op;

		VERIFY(gql_exists_arithmetic_operator(first->exists_run, i, varying, &op));
		if (varying->kind == GQL_SCALAR_ADD || varying->kind == GQL_SCALAR_SUBTRACT)
			VERIFY(op == (alternate ? GQL_SCALAR_SUBTRACT : GQL_SCALAR_ADD));
		else
			VERIFY(op == (alternate ? GQL_SCALAR_DIVIDE : GQL_SCALAR_MULTIPLY));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§20.7, 20.21 and 20.22. Check each factor independently of the
 * result and the comparison inside NULLIF. An empty expected name
 * denotes an unresolved marker, not a concrete numeric declaration. */
PG_FUNCTION_INFO_V1(pg_gql_test_choice_factor);

Datum
pg_gql_test_choice_factor(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		first = PG_GETARG_BOOL(2);
	char	   *wrappers = text_to_cstring(PG_GETARG_TEXT_PP(3));
	char	   *expected = text_to_cstring(PG_GETARG_TEXT_PP(4));
	char	   *heading = text_to_cstring(PG_GETARG_TEXT_PP(5));
	char	   *comparison = text_to_cstring(PG_GETARG_TEXT_PP(6));
	int			page = PG_GETARG_INT32(7);
	GqlQuery   *query;
	const GqlOrderKey *key;
	const GqlValueType *field;
	GqlNumericDescriptor number;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(1));
	VERIFY(page == 1 || page == 2);
	VERIFY(list_length(query->initial_page.order_by) == (page == 1 ? 1 : 0));
	VERIFY(list_length(query->input_page.order_by) == (page == 2 ? 1 : 0));
	key = linitial(page == 1 ? query->initial_page.order_by : query->input_page.order_by);
	VERIFY(key->expr && key->sites && gql_unit_child_input(&key->sites->key));
	field = gql_closed_field_type(checked_return_row(query), "v");
	VERIFY(field && gql_numeric_descriptor(field, &number));
	VERIFY(number.nullable && strcmp(number.preferred, heading) == 0);
	for (int i = 0; i < 2; i++)
	{
		const GqlExpr *expr = i ? key->expr : linitial(query->projections);
		const GqlValueType *row = i ? key->sites->key.record : query->sites->return_row.record;
		const GqlValueType *type = gql_projection_site_type(expr, row, true);
		GqlScalarExpr *factor;

		VERIFY(type && !gql_type_precedence(type, field));
		VERIFY(expr->kind == GQL_EXPR_COMPOUND && expr->compound && expr->compound->right);
		factor = first ? expr->compound->left : expr->compound->right;
		for (const char *op = wrappers;; op++)
		{
			GqlExpr		view = {.kind = GQL_EXPR_COMPOUND, .compound = factor};

			VERIFY(factor);
			type = gql_projection_site_type(&view, row, true);
			VERIFY(type && type->nullable);
			if (*expected)
				VERIFY(gql_numeric_descriptor(type, &number) && !strcmp(number.preferred, expected));
			else
				VERIFY(type->family == GQL_TYPED_NULL);
			if (!*op)
				break;
			VERIFY(factor->left && !factor->right);
			if (*op == 'A')
				VERIFY(factor->kind == GQL_SCALAR_NUMERIC_FUNC && factor->numeric_func == GQL_NUM_FUNC_ABS);
			else
				VERIFY(factor->kind == (*op == '-' ? GQL_SCALAR_SUBTRACT : GQL_SCALAR_ADD));
			factor = factor->left;
		}
		VERIFY(check_nested_nullifs(factor, comparison) == (*comparison ? 1 : 0));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.7 SR 1 b). NULLIF shares its signed first argument between
 * equality and ELSE. Check the comparison as in the expanded CASE,
 * then inspect the choice and the enclosing product independently. */
PG_FUNCTION_INFO_V1(pg_gql_test_signed_nullif);

Datum
pg_gql_test_signed_nullif(PG_FUNCTION_ARGS)
{
	char	   *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		expanded = PG_GETARG_BOOL(2);
	int			signs = PG_GETARG_INT32(3);
	char	   *comparison = text_to_cstring(PG_GETARG_TEXT_PP(4));
	char	   *result = text_to_cstring(PG_GETARG_TEXT_PP(5));
	char	   *product = text_to_cstring(PG_GETARG_TEXT_PP(6));
	GqlQuery   *query;
	List	   *keys;
	GqlOrderKey *key;
	const GqlValueType *field;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(1));
	keys = PG_GETARG_BOOL(7) ? query->initial_page.order_by : query->input_page.order_by;
	VERIFY(list_length(keys) == 1 && list_length(query->projections) == 1);
	key = linitial(keys);
	VERIFY(key->expr && key->sites && gql_unit_child_input(&key->sites->key));
	field = gql_closed_field_type(checked_return_row(query), "v");
	VERIFY(field && field->nullable);
	for (int i = 0; i < 2; i++)
	{
		const GqlExpr *expr = i ? key->expr : linitial(query->projections);
		const GqlValueType *row = i ? key->sites->key.record : query->sites->return_row.record;
		const GqlValueType *type = gql_projection_site_type(expr, row, true);
		GqlScalarExpr *op = expr->compound;
		GqlScalarExpr *choice;
		GqlScalarExpr *test;

		VERIFY(type && !gql_type_precedence(type, field));
		VERIFY(expr->kind == GQL_EXPR_COMPOUND && op);
		if (op->kind == GQL_SCALAR_COMPARE)
		{
			VERIFY(op->comparison == GQL_COMPARE_EQ && type->family == GQL_TYPED_BOOL);
			check_null_primary(op->left, product);
			op = op->right;
		}
		VERIFY(op && op->kind == GQL_SCALAR_MULTIPLY && op->right);
		numeric_site_type(op, product, true);
		choice = op->right;
		VERIFY(choice->kind == (expanded ? GQL_SCALAR_CASE : GQL_SCALAR_NULLIF));
		test = expanded ? choice->left : choice;
		VERIFY(test && (!expanded || (test->kind == GQL_SCALAR_COMPARE && test->comparison == GQL_COMPARE_EQ)));
		VERIFY(check_signed_null_operand(test->left, comparison) == signs);
		if (expanded)
			VERIFY(check_signed_null_operand(choice->otherwise, *result ? comparison : "") == signs);
		if (*result)
			numeric_site_type(choice, result, true);
		else
		{
			GqlExpr		view = {.kind = GQL_EXPR_COMPOUND, .compound = choice};

			type = gql_projection_site_type(&view, row, true);
			VERIFY(type && type->family == GQL_TYPED_NULL && type->nullable);
		}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§20.4 SR 3 and 20.9 SR 6. COUNT does not expose the declaration
 * of its input. Check both the primary and the whole argument. */
PG_FUNCTION_INFO_V1(pg_gql_test_parameter_aggregate);

Datum
pg_gql_test_parameter_aggregate(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		exact = PG_GETARG_BOOL(2);
	bool		approximate_arg = PG_GETARG_BOOL(3);
	bool		exact_result = PG_GETARG_BOOL(4);
	const GqlQuery *query;
	const GqlExpr *item;
	const GqlScalarExpr *primary;
	const GqlValueType *row;
	GqlReturnItemSites sites;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(1));
	VERIFY(list_length(query->projections) == 2);
	item = llast(query->projections);
	VERIFY(gql_is_vertical_aggregate(item) && item->operand && item->operand->kind == GQL_EXPR_COMPOUND);
	primary = item->operand->compound;
	if (primary->kind == GQL_SCALAR_ADD)
		primary = primary->left;
	VERIFY(primary && primary->kind == GQL_SCALAR_LITERAL && primary->value.bound_parameter);
	VERIFY(primary->value.bound_isnull && primary->value.bound_type == (exact ? NUMERICOID : FLOAT8OID));
	VERIFY(primary->value.bound_exact_scale == (exact ? 3 : 0));
	sites = gql_ungrouped_item(query->sites, item);
	VERIFY(sites.operand && sites.operand->record);
	check_numeric_site(gql_projection_site_type(item->operand, sites.operand->record, false),
					   approximate_arg ? "FLOAT64" : "DECIMAL", true, approximate_arg ? 10 : 3);
	row = query->sites->composite.result->element;
	check_numeric_site(gql_closed_field_type(row, "v"), exact_result ? "DECIMAL" : "FLOAT64",
					   true, exact_result ? 3 : 10);
	if (item->aggregate == GQL_AGG_COUNT)
		check_numeric_site(gql_closed_field_type(row, "m"), "INT64", false, 0);
	else
		check_numeric_site(gql_closed_field_type(row, "m"), approximate_arg ? "FLOAT64" : "DECIMAL",
						   true, approximate_arg ? 10 : 3);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§20.4 SR 3, 20.9 SR 6 and 8, 20.21 SR 2–3. Inspect the operand
 * in its own evaluation row. An approximate sum does not imply that
 * the extremum or its primary has an approximate declaration. */
PG_FUNCTION_INFO_V1(pg_gql_test_extremum_parameter);

Datum
pg_gql_test_extremum_parameter(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	int			scale = PG_GETARG_INT32(2);
	bool		approximate = PG_GETARG_BOOL(3);
	bool		first = PG_GETARG_BOOL(4);
	const char *name = scale < 0 ? "FLOAT64" : "DECIMAL";
	const GqlQuery *query;
	const GqlExpr *item;
	const GqlExpr *aggregate;
	const GqlScalarExpr *term;
	const GqlValueType *row;
	const GqlValueType *input;
	const GqlValueType *heading;
	const GqlValueType *result;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(1));
	heading = query->sites->composite.result->element;
	check_numeric_site(gql_closed_field_type(heading, "v"), name, true, scale < 0 ? 10 : scale);
	if (list_length(query->projections) == 1)
	{
		List	   *keys = query->initial_page.order_by ? query->initial_page.order_by : query->input_page.order_by;
		const GqlOrderKey *key;

		VERIFY(list_length(keys) == 1);
		key = linitial(keys);
		VERIFY(key->sites && gql_unit_child_input(&key->sites->key));
		item = key->expr;
		row = input = key->sites->key.record;
	}
	else
	{
		GqlReturnItemSites sites;

		VERIFY(list_length(query->projections) == 2);
		item = llast(query->projections);
		sites = gql_ungrouped_item(query->sites, item);
		VERIFY(sites.row && sites.operand == &query->sites->aggregate_row);
		row = sites.row->record;
		input = sites.operand->record;
	}
	VERIFY(item && item->kind == GQL_EXPR_COMPOUND && item->compound && item->compound->right);
	result = gql_projection_site_type(item, row, true);
	check_numeric_site(result, approximate ? "FLOAT64" : "DECIMAL", true, approximate ? 10 : scale);
	if (list_length(query->projections) == 2)
		VERIFY(!gql_type_precedence(result, gql_closed_field_type(heading, "m")));
	term = first ? item->compound->left : item->compound->right;
	VERIFY(term && term->kind == GQL_SCALAR_REFERENCE);
	aggregate = term->reference;
	VERIFY(aggregate && gql_is_vertical_aggregate(aggregate) && aggregate->operand);
	VERIFY(aggregate->aggregate == GQL_AGG_MIN || aggregate->aggregate == GQL_AGG_MAX);
	VERIFY(aggregate->operand->kind == GQL_EXPR_COMPOUND);
	check_numeric_site(gql_projection_site_type(aggregate, row, true), name, true, scale < 0 ? 10 : scale);
	check_numeric_site(gql_projection_site_type(aggregate->operand, input, false), name, true, scale < 0 ? 10 : scale);
	term = aggregate->operand->compound;
	while (term && term->left && !term->right &&
		   (term->kind == GQL_SCALAR_ADD || term->kind == GQL_SCALAR_SUBTRACT ||
			(term->kind == GQL_SCALAR_NUMERIC_FUNC && term->numeric_func == GQL_NUM_FUNC_ABS)))
		term = term->left;
	VERIFY(term && term->kind == GQL_SCALAR_LITERAL && term->value.bound_parameter);
	VERIFY(term->value.bound_isnull && term->value.bound_type == (scale < 0 ? FLOAT8OID : NUMERICOID));
	VERIFY(term->value.bound_exact_scale == (scale < 0 ? 0 : scale));
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* IW006 and §§20.4 SR 3, 22.1 SR 5. Check every occurrence of the
 * unframed parameter, including when the query never projects it by
 * itself. The sum can have a different type from either operand. */
PG_FUNCTION_INFO_V1(pg_gql_test_numeric_peer);

Datum
pg_gql_test_numeric_peer(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *name = text_to_cstring(PG_GETARG_TEXT_PP(2));
	int			scale = PG_GETARG_INT32(3);
	bool		first = PG_GETARG_BOOL(4);
	Oid			carrier = !strcmp(name, "INT32") ? INT4OID : !strcmp(name, "FLOAT64") ? FLOAT8OID : NUMERICOID;
	const GqlQuery *query;
	const GqlValueType *heading;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_GETARG_ARRAYTYPE_P(1));
	heading = checked_return_row(query);
	VERIFY(gql_closed_field_type(heading, "m"));
	foreach(cell, query->projections)
	{
		const GqlExpr *item = lfirst(cell);
		GqlReturnItemSites sites = gql_ungrouped_item(query->sites, item);
		GqlScalarExpr *term = item->compound;
		GqlExpr		view = {.kind = GQL_EXPR_COMPOUND};

		VERIFY(item->kind == GQL_EXPR_COMPOUND && term && sites.operand);
		if (!strcmp(item->alias, "v"))
			check_numeric_site(gql_closed_field_type(heading, "v"), name, true, scale);
		else
		{
			VERIFY(term->kind == GQL_SCALAR_ADD || term->kind == GQL_SCALAR_COMPARE);
			VERIFY(term->left && term->right);
			term = first ? term->left : term->right;
			if (term->kind == GQL_SCALAR_REFERENCE)
			{
				const GqlExpr *agg = term->reference;

				VERIFY(agg && gql_is_vertical_aggregate(agg) && agg->operand);
				VERIFY(agg->aggregate == GQL_AGG_MIN || agg->aggregate == GQL_AGG_MAX);
				VERIFY(agg->operand->kind == GQL_EXPR_COMPOUND);
				check_numeric_site(gql_projection_site_type(agg, sites.row->record, true), name, true, scale);
				term = agg->operand->compound;
			}
		}
		VERIFY(term && term->kind == GQL_SCALAR_LITERAL && term->value.bound_parameter);
		VERIFY(term->value.bound_isnull && term->value.bound_type == carrier);
		VERIFY(term->value.bound_exact_scale == (carrier == NUMERICOID ? scale : 0));
		view.compound = term;
		check_numeric_site(gql_projection_site_type(&view, sites.operand->record, false), name, true, scale);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§20.4 SR 3 and 22.1 SR 5. Check the declaration of every use of
 * the selected dictionary entry, even without a projected parameter. */
static int
comparison_parameter_sites(const GqlScalarExpr *expr, const uint32 *identity,
						   Oid carrier, int scale)
{
	int			count = 0;

	if (!expr)
		return 0;
	check_stack_depth();
	if (expr->kind == GQL_SCALAR_LITERAL && expr->value.request_null_families == identity)
	{
		VERIFY(expr->value.bound_parameter && expr->value.bound_isnull);
		VERIFY(expr->value.bound_type == carrier);
		VERIFY(expr->value.bound_exact_scale == scale);
		return 1;
	}
	if (expr->kind == GQL_SCALAR_REFERENCE && expr->reference &&
		gql_is_vertical_aggregate(expr->reference))
	{
		const GqlExpr *operand = expr->reference->operand;

		VERIFY(operand && operand->kind == GQL_EXPR_COMPOUND);
		count += comparison_parameter_sites(operand->compound, identity, carrier, scale);
	}
	count += comparison_parameter_sites(expr->left, identity, carrier, scale);
	count += comparison_parameter_sites(expr->right, identity, carrier, scale);
	count += comparison_parameter_sites(expr->otherwise, identity, carrier, scale);
	return count;
}

PG_FUNCTION_INFO_V1(pg_gql_test_comparison_parameter_sites);

Datum
pg_gql_test_comparison_parameter_sites(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *name = text_to_cstring(PG_GETARG_TEXT_PP(2));
	Oid			carrier = PG_GETARG_OID(3);
	int			scale = PG_GETARG_INT32(4);
	GqlRootInput root = gql_root_input();
	HTAB	   *parameters;
	const GqlBoundParameter *entry;
	GqlQuery   *query;
	ListCell   *cell;
	int			count = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	parameters = gql_read_bound_parameters(PG_GETARG_ARRAYTYPE_P(1), true);
	entry = hash_search(parameters, name, HASH_FIND, NULL);
	VERIFY(entry && entry->value.request_null_families);
	query = gql_parse_query(source, NULL, parameters, &root);
	foreach(cell, query->projections)
	{
		const GqlExpr *item = lfirst(cell);

		VERIFY(item->kind == GQL_EXPR_COMPOUND);
		count += comparison_parameter_sites(item->compound, entry->value.request_null_families,
											carrier, scale);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_INT32(count);
}

/* §§20.9 SR 6, 8 and 20.21 SR 2. Check each operand in its own
 * evaluation row. A sign preserves the aggregate's result declaration,
 * which need not be the argument declaration (COUNT, SUM and AVG). */
PG_FUNCTION_INFO_V1(pg_gql_test_signed_set_sites);

Datum
pg_gql_test_signed_set_sites(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *control = text_to_cstring(PG_GETARG_TEXT_PP(1));
	const char *fn = text_to_cstring(PG_GETARG_TEXT_PP(2));
	bool		distinct = PG_GETARG_BOOL(3);
	const GqlQuery *query;
	const GqlValueType *input;
	const GqlValueType *output;
	const GqlExpr *first;
	ListCell   *cell;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = fixed_result_query("ctx25", control);
	input = gql_closed_field_type(query->sites->composite.result->element, "v");
	check_numeric_site(input, text_to_cstring(PG_GETARG_TEXT_PP(4)), PG_GETARG_BOOL(5), PG_GETARG_INT32(6));
	query = fixed_result_query("ctx25", source);
	VERIFY(list_length(query->projections) == 3);
	first = linitial(query->projections);
	VERIFY(gql_is_vertical_aggregate(first) && first->operand && first->distinct == distinct);
	VERIFY((!strcmp(fn, "COUNT") && first->aggregate == GQL_AGG_COUNT) ||
		   (!strcmp(fn, "SUM") && first->aggregate == GQL_AGG_SUM) ||
		   (!strcmp(fn, "AVG") && first->aggregate == GQL_AGG_AVG) ||
		   (!strcmp(fn, "MIN") && first->aggregate == GQL_AGG_MIN) ||
		   (!strcmp(fn, "MAX") && first->aggregate == GQL_AGG_MAX));
	output = gql_closed_field_type(query->sites->composite.result->element, "v");
	check_numeric_site(output, text_to_cstring(PG_GETARG_TEXT_PP(7)), PG_GETARG_BOOL(8), PG_GETARG_INT32(9));
	foreach(cell, query->projections)
	{
		const GqlExpr *item = lfirst(cell);
		const GqlExpr *aggregate = item;
		GqlReturnItemSites sites = gql_ungrouped_item(query->sites, item);
		const GqlValueType *operand;
		const GqlValueType *primary;
		const GqlValueType *factor;
		const GqlValueType *field;
		int			i = foreach_current_index(cell);

		if (i)
		{
			const GqlScalarExpr *sign = item->compound;

			VERIFY(item->kind == GQL_EXPR_COMPOUND && sign && !sign->right && !sign->arithmetic_steps);
			VERIFY(sign->kind == (i == 1 ? GQL_SCALAR_ADD : GQL_SCALAR_SUBTRACT));
			VERIFY(sign->left && sign->left->kind == GQL_SCALAR_REFERENCE);
			aggregate = sign->left->reference;
			VERIFY(aggregate && gql_is_vertical_aggregate(aggregate) && aggregate->operand);
			VERIFY(aggregate->aggregate == first->aggregate && aggregate->distinct == distinct);
		}
		VERIFY(sites.row == &query->sites->return_row && sites.operand == &query->sites->aggregate_row);
		VERIFY(gql_unit_child_input(sites.operand));
		operand = gql_projection_site_type(aggregate->operand, sites.operand->record, false);
		primary = gql_projection_site_type(aggregate, sites.row->record, true);
		factor = gql_projection_site_type(item, sites.row->record, true);
		field = gql_closed_field_type(query->sites->composite.result->element, item->alias);
		check_set_operand_type(operand, input);
		check_set_operand_type(primary, output);
		check_set_operand_type(factor, output);
		check_set_operand_type(field, output);
		VERIFY(operand->nullable == input->nullable && primary->nullable == output->nullable &&
			   factor->nullable == output->nullable && field->nullable == output->nullable);
		VERIFY(!operand->deferred_exact_scale && !primary->deferred_exact_scale &&
			   !factor->deferred_exact_scale && !field->deferred_exact_scale);
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.7 SR 2. Count actual occurrences, not the CASE operand slot.
 * Only the comparison operands can share the declaration. */
static void
check_case_extrema(GqlScalarExpr *expr, const GqlValueType *row, const char *expected,
				   int *extrema, int *bare)
{
	GqlScalarExpr *primary = expr;

	check_stack_depth();
	VERIFY(expr);
	if (expr->kind == GQL_SCALAR_OR)
	{
		check_case_extrema(expr->left, row, expected, extrema, bare);
		check_case_extrema(expr->right, row, expected, extrema, bare);
		return;
	}
	if (expr->kind == GQL_SCALAR_COMPARE)
	{
		VERIFY(expr->left && expr->left->kind == GQL_SCALAR_CASE_OPERAND && expr->right);
		primary = expr = expr->right;
	}
	if (check_extremum_operand(expr, row, expected))
	{
		(*extrema)++;
		return;
	}
	while (primary->left && !primary->right && !primary->arithmetic_steps &&
		   (primary->kind == GQL_SCALAR_ADD || primary->kind == GQL_SCALAR_SUBTRACT))
		primary = primary->left;
	if (untyped_null_literal(primary))
	{
		VERIFY(!primary->default_null_type);
		if (primary != expr)
			check_signed_null_operand(expr, expected);
		if (*expected)
			VERIFY(check_comparison_null_operand(primary, NULL, expected));
		else
			VERIFY(!primary->value.comparison_null_type);
		(*bare)++;
	}
	else if (primary->kind == GQL_SCALAR_CAST && primary->explicit_cast &&
			 untyped_null_literal(primary->left))
	{
		VERIFY(!primary->left->value.comparison_null_type);
		if (!strcmp(expected, "STRING"))
			VERIFY(primary->type == TEXTOID && primary->bounds.kind == GQL_BOUND_NONE);
		else
			VERIFY(check_comparison_null_operand(primary, NULL, expected));
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_case_extrema);

Datum
pg_gql_test_case_extrema(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *expected = text_to_cstring(PG_GETARG_TEXT_PP(1));
	const GqlQuery *query;
	const GqlValueType *row;
	GqlScalarExpr *choice;
	int			extrema = 0;
	int			bare = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	query = comparison_site_query("ctx25", source, PG_NARGS() == 5 ? PG_GETARG_ARRAYTYPE_P(4) : NULL);
	VERIFY(list_length(query->projections) == 1);
	choice = ((GqlExpr *) linitial(query->projections))->compound;
	VERIFY(choice && choice->kind == GQL_SCALAR_SIMPLE_CASE);
	row = query->sites->return_row.record;
	check_case_extrema(choice->left, row, expected, &extrema, &bare);
	for (GqlScalarExpr *arm = choice->right; ; arm = arm->otherwise)
	{
		VERIFY(arm && arm->kind == GQL_SCALAR_CASE);
		check_case_extrema(arm->left, row, expected, &extrema, &bare);
		if (!arm->continues_conditional)
			break;
	}
	VERIFY(extrema == PG_GETARG_INT32(2) && bare == PG_GETARG_INT32(3));
	checked_result_field(query, "v", GQL_TYPED_BOOL, false, -1);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.1 and 20.9. Replay only the grammar wrappers fused into an
 * actual sort key or RETURN item. Input declaration and evaluation
 * use different sites. COUNT(n) also tests the amended row against n
 * in the original table, independently of its integer result. */
static void
check_aggregate_primary(const GqlExpr *expr, GqlAggregate fn, bool distinct,
                        const GqlWorkingTypes *declared, const GqlWorkingTypes *row,
                        const GqlWorkingTypes *operand, const GqlValueType *control,
                        const GqlValueType *field)
{
	GqlStatementTypes primary = {.input = *declared};
	GqlStatementTypes special = {0};
	GqlStatementTypes aggregate = {0};

	VERIFY(expr && gql_is_vertical_aggregate(expr) && expr->aggregate == fn);
	VERIFY(expr->distinct == distinct && gql_unit_child_input(row));
	/* 454 -> 455 -> 479. */
	numeric_child(&primary, &special);
	numeric_child(&special, &aggregate);
	if (control)
	{
		GqlStatementTypes general = {0};
		GqlStatementTypes value = {0};

		/* 479 -> 480 -> 443. SR 6 uses the argument's declaration,
		 * while GR 5 evaluates it on the per-row unit table. */
		VERIFY(expr->operand && gql_unit_child_input(operand));
		numeric_child(&aggregate, &general);
		numeric_child(&general, &value);
		VERIFY(gql_same_working_sites(&value.input, declared));
		value.result = gql_projection_site_type(expr->operand, operand->record, false);
		check_set_operand_type(value.result, control);
		VERIFY(value.result->nullable == control->nullable);
		if (control->family == GQL_TYPED_NODE)
		{
			const GqlValueType *binding = gql_closed_field_type(value.input.record, "n");

			VERIFY(fn == GQL_AGG_COUNT && expr->operand->variable);
			VERIFY(!strcmp(expr->operand->variable, "n"));
			if (!binding)
				binding = gql_closed_field_type(value.input.table->element, "n");
			VERIFY(binding && binding == gql_closed_field_type(operand->record, "n"));
			VERIFY(value.result == binding);
		}
	}
	else
		VERIFY(fn == GQL_AGG_COUNT && !expr->operand && operand == row);

	/* SR 7 and SR 8 set 479's result. Only the two unary parents
	 * inherit it. No outgoing working record or table is introduced. */
	aggregate.result = gql_projection_site_type(expr, row->record, true);
	VERIFY(aggregate.result && !gql_omitted_type(aggregate.result));
	gql_default_output(&special, &aggregate, true);
	VERIFY(special.result == aggregate.result && !special.output.record && !special.output.table);
	gql_default_output(&primary, &special, true);
	VERIFY(primary.result == special.result && !primary.output.record && !primary.output.table);
	check_set_operand_type(primary.result, field);
	VERIFY(primary.result->nullable == field->nullable);
}

PG_FUNCTION_INFO_V1(pg_gql_test_aggregate_inheritance);

Datum
pg_gql_test_aggregate_inheritance(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const roots[] = {
		"MATCH (:N)", "MATCH (:Missing)", "MATCH (n:N)", "OPTIONAL MATCH (n:Missing)"
	};
	static const struct
	{
		const char *term;
		const char *name;
		bool		nullable;
		int			scale;
	} args[] = {
		{"*", NULL, false, 0}, {"1", "DECIMAL", false, 0},
		{"1e0", "FLOAT64", false, 10}, {"1/2", "DECIMAL", true, 1000},
		{"CHAR_LENGTH('x')", "INT32", true, 0}, {"n", "NODE", false, 0}
	};
	static const char *const quantifiers[] = {"", "ALL ", "DISTINCT "};
	static const GqlAggregate functions[] = {
		GQL_AGG_COUNT, GQL_AGG_SUM, GQL_AGG_AVG, GQL_AGG_MIN, GQL_AGG_MAX
	};
	int			count = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(roots); i++)
		for (int j = 0; j < lengthof(args); j++)
		{
			const GqlValueType *control = NULL;
			bool		star = j == 0;
			bool		node = !strcmp(args[j].term, "n");

			if (node && i < 2)
				continue;
			if (!star)
			{
				const GqlQuery *q = fixed_result_query("ctx25",
					psprintf("%s RETURN %s AS v", roots[i], args[j].term));

				control = gql_closed_field_type(checked_return_row(q), "v");
				if (node)
					VERIFY(control && control->family == GQL_TYPED_NODE && control->nullable == (i == 3));
				else
					check_numeric_site(control, args[j].name, args[j].nullable, args[j].scale);
			}
			for (int k = 0; k < lengthof(functions); k++)
				for (int l = 0; l < lengthof(quantifiers); l++)
				{
					GqlAggregate fn = functions[k];
					const char *type = args[j].name;
					int			scale = args[j].scale;
					bool		nullable = args[j].nullable;
					char	   *call;
					const GqlQuery *q;
					const GqlPageSites *page;
					const GqlOrderKey *key;
					const GqlExpr *expr;
					const GqlValueType *field;
					GqlReturnItemSites item;

					if ((star && l) || ((star || node) && fn != GQL_AGG_COUNT))
						continue;
					call = psprintf("%s(%s%s)", gql_aggregate_name(fn), quantifiers[l], args[j].term);
					q = fixed_result_query("ctx25", psprintf("%s ORDER BY %s RETURN %s AS v", roots[i], call, call));
					VERIFY(list_length(q->input_page.order_by) == 1 && list_length(q->projections) == 1);
					page = check_bound_page(&q->input_page, q->input_page.order_by, i >= 2, 0, false);
					key = linitial(q->input_page.order_by);
					expr = linitial(q->projections);
					item = gql_ungrouped_item(q->sites, expr);
					field = gql_closed_field_type(checked_return_row(q), "v");
					VERIFY(item.declared->ordered && item.declared->table == page->order_result);
					VERIFY(!item.declared->record->fields && !page->key.ordered);
					VERIFY(!gql_type_precedence(page->key.record, item.row->record));
					VERIFY(item.operand == (star ? item.row : &q->sites->aggregate_row));
					if (fn == GQL_AGG_COUNT)
					{
						type = "INT64";
						scale = 0;
						nullable = false;
					}
					else if (fn == GQL_AGG_SUM || fn == GQL_AGG_AVG)
					{
						nullable = true;
						if (fn == GQL_AGG_AVG && strcmp(type, "FLOAT64"))
						{
							type = "DECIMAL";
							scale += 19;
						}
						else if (!strcmp(type, "INT32"))
							type = "INT64";
					}
					check_numeric_site(field, type, nullable, scale);
					check_aggregate_primary(key->expr, fn, l == 2, &page->key, &page->key,
											&page->key, control, field);
					check_aggregate_primary(expr, fn, l == 2, item.declared, item.row,
											item.operand, control, field);
					count++;
				}
		}
	VERIFY(count == 250);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §20.9 SR 6. A conditional used by an aggregate may have been lowered to
 * graph-local IDs. Its argument must still agree with the independently
 * projected expression, including when ORDER BY evaluates it first. */
PG_FUNCTION_INFO_V1(pg_gql_test_reference_aggregate_sites);

Datum
pg_gql_test_reference_aggregate_sites(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *control = text_to_cstring(PG_GETARG_TEXT_PP(1));
	const char *binding = text_to_cstring(PG_GETARG_TEXT_PP(2));
	bool		nullable = PG_GETARG_BOOL(3);
	bool		explicit_id = PG_GETARG_BOOL(4);
	bool		distinct = PG_GETARG_BOOL(5);
	bool		ordered = PG_GETARG_BOOL(6);
	const char *fn = text_to_cstring(PG_GETARG_TEXT_PP(7));
	bool		counting = !strcmp(fn, "count");
	uint32		family = !strcmp(binding, "n") ? GQL_TYPED_NODE : GQL_TYPED_EDGE;
	const GqlQuery *q;
	const GqlValueType *direct;
	const GqlValueType *projected;
	const GqlExpr *item;
	GqlReturnItemSites sites;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	q = fixed_result_query("ctx25", control);
	VERIFY(list_length(q->projections) == 1);
	direct = gql_closed_field_type(checked_return_row(q), "v");
	projected = gql_projection_site_type(linitial(q->projections), q->sites->return_row.record, true);
	VERIFY(direct && direct->family == (explicit_id ? GQL_TYPED_ANY : family));
	VERIFY(direct->nullable == nullable && direct->open && !direct->members);
	VERIFY(projected && projected->nullable == nullable && !gql_type_precedence(projected, direct));

	q = fixed_result_query("ctx25", source);
	VERIFY(list_length(q->projections) == 1 && list_length(q->input_page.order_by) == (ordered ? 1 : 0));
	item = linitial(q->projections);
	sites = gql_ungrouped_item(q->sites, item);
	VERIFY(sites.operand == &q->sites->aggregate_row && sites.declared->ordered == ordered);
	projected = gql_closed_field_type(checked_return_row(q), "v");
	if (counting)
		check_numeric_site(projected, "INT64", false, 0);
	else
		VERIFY(projected && projected->nullable == nullable && !gql_type_precedence(projected, direct));
	for (int i = 0; i <= (int) ordered; i++)
	{
		const GqlExpr *aggregate = item;
		const GqlWorkingTypes *row = sites.operand;
		const GqlValueType *declared;
		const GqlValueType *arg;

		if (i)
		{
			const GqlOrderKey *key = linitial(q->input_page.order_by);

			VERIFY(key->sites && key->expr);
			row = &key->sites->key;
			aggregate = key->expr;
		}
		VERIFY(gql_unit_child_input(row));
		declared = gql_closed_field_type(row->record, binding);
		VERIFY(declared && declared->family == family);
		VERIFY(gql_is_vertical_aggregate(aggregate) && !strcmp(gql_aggregate_name(aggregate->aggregate), fn));
		VERIFY(aggregate->operand && aggregate->distinct == distinct);
		if (counting || explicit_id)
			VERIFY(aggregate->operand->aggregate_binding_id == !explicit_id);
		projected = gql_projection_site_type(aggregate, row->record, true);
		if (counting)
			check_numeric_site(projected, "INT64", false, 0);
		else
			VERIFY(projected && projected->nullable == nullable && !gql_type_precedence(projected, direct));
		arg = gql_projection_site_type(aggregate->operand, row->record, false);
		VERIFY(arg && arg->family == direct->family && arg->nullable == nullable);
		VERIFY(arg->open == direct->open && !arg->members && !gql_type_precedence(arg, direct));
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.8.1. A key already has the amended record. An ungrouped
 * projection receives the original table before row evaluation. */
static void
check_expression_input(const GqlWorkingTypes *input, const GqlWorkingTypes *row,
					   bool key, bool ordered)
{
	VERIFY(gql_unit_child_input(row));
	if (key)
		VERIFY(input == row && !input->ordered);
	else
	{
		VERIFY(input != row && input->table != row->table && !input->record->fields);
		VERIFY(input->ordered == ordered && !gql_type_precedence(input->table->element, row->record));
	}
}

/* §20.7. Count only direct children of the written searched CASE.
 * For the other spellings compare the result with the effective
 * searched expression (§5.3.2.6), without assigning extra routes. */
static const struct
{
	int         outer;
	int         inner;
	int         occurrences;
	bool        output;
} case_routes[] = {
	{455, 463, 1, true}, {463, 465, 1, true}, {465, 467, 1, false},
	{467, 469, 2, false}, {467, 470, 1, false}, {469, 417, 2, false},
	{469, 474, 2, false}, {470, 474, 1, true}, {474, 475, 3, true},
	{475, 443, 3, true}
};

typedef struct CaseTrace
{
	const GqlValueType *control;
	const GqlValueType *row;
	const GqlWorkingTypes *declared;
	int         inputs[lengthof(case_routes)];
	int         outputs[lengthof(case_routes)];
} CaseTrace;

typedef struct CaseSite
{
	int         id;
	int         edge;
	GqlStatementTypes sites;
} CaseSite;

static CaseSite
case_child(CaseTrace *trace, CaseSite *parent, int id)
{
	CaseSite    child = {.id = id};
	int         i;

	for (i = 0; i < lengthof(case_routes); i++)
		if (case_routes[i].outer == parent->id && case_routes[i].inner == id)
			break;
	VERIFY(i < lengthof(case_routes));
	child.edge = i;
	numeric_child(&parent->sites, &child.sites);
	VERIFY(gql_same_working_sites(&child.sites.input, trace->declared));
	trace->inputs[i]++;
	return child;
}

static void
case_output(CaseTrace *trace, CaseSite *parent, const CaseSite *child)
{
	int         i = child->edge;

	VERIFY(case_routes[i].output && case_routes[i].outer == parent->id);
	VERIFY(case_routes[i].inner == child->id);
	VERIFY(child->sites.result && !gql_omitted_type(child->sites.result));
	VERIFY(!child->sites.output.record && !child->sites.output.table);
	VERIFY(!parent->sites.result && !parent->sites.output.record && !parent->sites.output.table);
	gql_default_output(&parent->sites, &child->sites, true);
	VERIFY(parent->sites.result == child->sites.result);
	VERIFY(!parent->sites.output.record && !parent->sites.output.table);
	trace->outputs[i]++;
}

/* The leaf comes from the retained tree, not from its containing
 * choice. The control is the same term projected outside any CASE. */
static void
case_leaf(CaseTrace *trace, CaseSite *leaf, GqlScalarExpr *scalar, const char *name)
{
	const GqlValueType *control = gql_closed_field_type(trace->control, name);
	GqlExpr     view = {.kind = GQL_EXPR_COMPOUND, .compound = scalar};
	const GqlValueType *actual;

	VERIFY(scalar && control);
	if (control->family == GQL_TYPED_BOOL)
		VERIFY(!strcmp(case_syntax_literal(scalar), !strcmp(name, "yesval") ? "TRUE" : "FALSE"));
	else
	{
		StringInfoData shape;

		initStringInfo(&shape);
		append_arithmetic_syntax(&shape, scalar);
		VERIFY(!strcmp(shape.data, !strcmp(name, "halfval") ? "/[1,2]" :
					   !strcmp(name, "firstval") ? "1" : "2"));
	}
	actual = gql_projection_site_type(&view, trace->row, false);
	check_set_operand_type(actual, control);
	VERIFY(actual->family == control->family && actual->nullable == control->nullable);
	VERIFY(actual->scale == control->scale && !actual->deferred_exact_scale);
	leaf->sites.result = actual;
}

static void
case_value_arm(CaseTrace *trace, CaseSite *parent, GqlScalarExpr *scalar, const char *name)
{
	CaseSite    result = case_child(trace, parent, 474);
	CaseSite    expression = case_child(trace, &result, 475);
	CaseSite    value = case_child(trace, &expression, 443);

	case_leaf(trace, &value, scalar, name);
	case_output(trace, &expression, &value);
	case_output(trace, &result, &expression);
	if (parent->id == 470)
		case_output(trace, parent, &result);
}

static void
case_specification_sites(CaseTrace *trace, CaseSite *spec, GqlScalarExpr *arm)
{
	CaseSite    body = case_child(trace, spec, 467);
	CaseSite    fallback;

	for (int i = 0; i < 2; i++)
	{
		CaseSite    clause = case_child(trace, &body, 469);
		CaseSite    search = case_child(trace, &clause, 417);

		VERIFY(arm && arm->kind == GQL_SCALAR_CASE && arm->left && arm->otherwise);
		VERIFY(arm->continues_conditional == (i == 0));
		case_leaf(trace, &search, arm->left, i ? "yesval" : "noval");
		case_value_arm(trace, &clause, arm->right, i ? "secondval" : "firstval");
		arm = arm->otherwise;
	}
	fallback = case_child(trace, &body, 470);
	case_value_arm(trace, &fallback, arm, "halfval");
	VERIFY(fallback.sites.result && fallback.sites.result->nullable);
}

static void
check_case_inheritance(CaseTrace *trace, const GqlWorkingTypes *input, const GqlWorkingTypes *row,
					   const GqlExpr *expr, int form, bool key, const GqlValueType *expected)
{
	static const GqlScalarKind kinds[] = {
		GQL_SCALAR_SIMPLE_CASE, GQL_SCALAR_CASE, GQL_SCALAR_NULLIF,
		GQL_SCALAR_NULLIF, GQL_SCALAR_COALESCE, GQL_SCALAR_COALESCE
	};
	const GqlValueType *actual;

	VERIFY(expr && expr->kind == GQL_EXPR_COMPOUND && expr->compound && expr->compound->kind == kinds[form]);
	check_expression_input(input, row, key, true);
	actual = gql_projection_site_type(expr, row->record, true);
	check_set_operand_type(actual, expected);
	VERIFY(actual->nullable == expected->nullable);
	VERIFY(actual->scale == expected->scale && !actual->deferred_exact_scale);
	if (form == 1)
	{
		CaseSite    primary = {.id = 455, .sites = {.input = *input}};
		CaseSite    choice;
		CaseSite    spec;

		trace->declared = input;
		trace->row = row->record;
		choice = case_child(trace, &primary, 463);
		spec = case_child(trace, &choice, 465);
		case_specification_sites(trace, &spec, expr->compound);
		/* SR 5 supplies the result independently of the selected arm. */
		spec.sites.result = actual;
		case_output(trace, &choice, &spec);
		case_output(trace, &primary, &choice);
		VERIFY(primary.sites.result == actual);
	}
}

PG_FUNCTION_INFO_V1(pg_gql_test_case_inheritance);

Datum
pg_gql_test_case_inheritance(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const roots[] = {
		"MATCH (:CaseRow)", "MATCH (:CaseAbsent)", "MATCH (n:CaseRow)", "MATCH (n:CaseAbsent)"
	};
	static const char *const forms[][2] = {
		{"CASE TRUE WHEN FALSE,TRUE THEN 1 WHEN TRUE THEN 2 ELSE 1/2 END",
		 "CASE WHEN TRUE=FALSE OR TRUE=TRUE THEN 1 WHEN TRUE=TRUE THEN 2 ELSE 1/2 END"},
		{"CASE WHEN FALSE THEN 1 WHEN TRUE THEN 2 ELSE 1/2 END",
		 "CASE WHEN 1=2 THEN 1 WHEN 1=1 THEN 2 ELSE 1/2 END"},
		{"NULLIF(1,2)", "CASE WHEN 1=2 THEN NULL ELSE 1 END"},
		{"NULLIF(1,1)", "CASE WHEN 1=1 THEN NULL ELSE 1 END"},
		{"COALESCE(1,2)", "CASE WHEN NOT 1 IS NULL THEN 1 ELSE 2 END"},
		{"COALESCE(1,2,1/2)", "CASE WHEN NOT 1 IS NULL THEN 1 ELSE CASE WHEN NOT 2 IS NULL THEN 2 ELSE 1/2 END END"}
	};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(roots); i++)
	{
		const GqlQuery *q = fixed_result_query("ctx25", psprintf(
			"%s RETURN TRUE AS yesval,FALSE AS noval,1 AS firstval,2 AS secondval,1/2 AS halfval", roots[i]));
		const GqlValueType *control = checked_return_row(q);
		const GqlValueType *expect[lengthof(forms)];
		CaseTrace   traces[2] = {{.control = control}, {.control = control}};

		checked_result_field(q, "yesval", GQL_TYPED_BOOL, false, -1);
		checked_result_field(q, "noval", GQL_TYPED_BOOL, false, -1);
		check_numeric_site(gql_closed_field_type(control, "firstval"), "DECIMAL", false, 0);
		check_numeric_site(gql_closed_field_type(control, "secondval"), "DECIMAL", false, 0);
		check_numeric_site(gql_closed_field_type(control, "halfval"), "DECIMAL", true, 1000);
		for (int j = 0; j < lengthof(forms); j++)
		{
			const GqlQuery *other = fixed_result_query("ctx25", psprintf("%s RETURN %s AS v", roots[i], forms[j][1]));
			const GqlValueType *expected = gql_closed_field_type(checked_return_row(other), "v");

			check_numeric_site(expected, "DECIMAL", j != 4, j < 2 || j == 5 ? 1000 : 0);
			expect[j] = expected;
		}
		for (int j = 0; j < lengthof(forms); j++)
		{
			int         k = lengthof(forms) - 1 - j;
			const GqlValueType *expected = expect[j];
			const GqlValueType *field;
			const GqlPageSites *page;
			const GqlOrderKey *order;
			const GqlExpr *item;
			GqlReturnItemSites sites;

			q = fixed_result_query("ctx25", psprintf("%s ORDER BY %s RETURN %s AS v", roots[i], forms[k][0], forms[j][0]));
			VERIFY(list_length(q->projections) == 1 && list_length(q->input_page.order_by) == 1);
			page = check_bound_page(&q->input_page, q->input_page.order_by, i >= 2, 0, false);
			order = linitial(q->input_page.order_by);
			item = linitial(q->projections);
			sites = gql_ungrouped_item(q->sites, item);
			field = gql_closed_field_type(checked_return_row(q), "v");
			check_set_operand_type(field, expected);
			VERIFY(field->nullable == expected->nullable && field->scale == expected->scale);
			VERIFY(sites.declared->ordered && sites.declared->table == page->order_result);
			VERIFY(!sites.declared->record->fields && !page->key.ordered);
			VERIFY(!gql_type_precedence(page->key.record, sites.row->record));
			if (i >= 2)
			{
				const GqlValueType *n = gql_closed_field_type(sites.declared->table->element, "n");

				VERIFY(n && n->family == GQL_TYPED_NODE && !n->nullable);
				VERIFY(n == gql_closed_field_type(page->key.record, "n"));
				VERIFY(n == gql_closed_field_type(sites.row->record, "n"));
			}
			check_case_inheritance(&traces[0], &page->key, &page->key, order->expr, k, true, expect[k]);
			check_case_inheritance(&traces[1], sites.declared, sites.row, item, j, false, expected);
		}
		for (int k = 0; k < lengthof(traces); k++)
			for (int j = 0; j < lengthof(case_routes); j++)
			{
				int         n = case_routes[j].occurrences;

				VERIFY(traces[k].inputs[j] == n);
				VERIFY(traces[k].outputs[j] == (case_routes[j].output ? n : 0));
			}
	}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.1, 20.2, 20.3 and 21.2. The planner fuses four unary
 * wrappers into the literal. Check the retained leaf at the actual
 * evaluation row before propagating its declaration to the special
 * primary. A RETURN item starts with the unamended ordered input. */
static void
check_literal_inheritance(const GqlExpr *expr, const GqlWorkingTypes *input,
						  const GqlWorkingTypes *row, const GqlValueType *field,
						  const char *token, bool key)
{
	GqlStatementTypes special = {.input = *input};
	GqlStatementTypes specification = {0};
	GqlStatementTypes literal = {0};
	GqlStatementTypes branch = {0};
	GqlStatementTypes leaf = {0};
	const GqlScalarExpr *scalar;
	JsonbValue  value;

	check_expression_input(input, row, key, true);
	VERIFY(expr && expr->kind == GQL_EXPR_COMPOUND);
	scalar = expr->compound;
	VERIFY(scalar && scalar->kind == GQL_SCALAR_LITERAL);
	VERIFY(!scalar->value.parameter && !scalar->value.bound_parameter && !scalar->value.session_user);
	/* 455 -> 457 -> 629 -> (664 or 630) -> (665, 677, 631 or 632). */
	numeric_child(&special, &specification);
	numeric_child(&specification, &literal);
	numeric_child(&literal, &branch);
	numeric_child(&branch, &leaf);
	VERIFY(gql_same_working_sites(&leaf.input, input));
	leaf.result = gql_projection_site_type(expr, row->record, true);
	VERIFY(leaf.result && !gql_omitted_type(leaf.result));
	VERIFY(leaf.result->family == field->family && leaf.result->nullable == field->nullable);
	VERIFY(leaf.result->scale == field->scale && !gql_type_precedence(leaf.result, field));
	if (field->family == GQL_TYPED_DEC)
	{
		VERIFY(!scalar->value.approximate && scalar->value.literal);
		VERIFY(JsonbExtractScalar(&scalar->value.literal->root, &value) && value.type == jbvNumeric);
		VERIFY(!strcmp(DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(value.val.numeric))), token));
		check_numeric_site(leaf.result, "DECIMAL", false, field->scale);
	}
	else if (field->family == GQL_TYPED_FLOAT)
	{
		VERIFY(scalar->value.approximate && scalar->value.float_value == 1.25);
		check_numeric_site(leaf.result, "FLOAT64", false, 10);
	}
	else if (field->family == GQL_TYPED_BOOL)
		VERIFY(!strcmp(case_syntax_literal(scalar), token));
	else
	{
		GqlSimpleDescriptor d;
		const char *decoded = !strcmp(token, "''") ? "" : "a'b";

		VERIFY(field->family == GQL_TYPED_STRING && scalar->value.literal);
		VERIFY(JsonbExtractScalar(&scalar->value.literal->root, &value) && value.type == jbvString);
		VERIFY(value.val.string.len == strlen(decoded));
		VERIFY(!memcmp(value.val.string.val, decoded, value.val.string.len));
		VERIFY(gql_simple_descriptor(leaf.result, &d) && d.minimum == 0 && d.maximum == 131072);
	}
	gql_default_output(&branch, &leaf, true);
	VERIFY(branch.result == leaf.result && !branch.output.record && !branch.output.table);
	gql_default_output(&literal, &branch, true);
	VERIFY(literal.result == leaf.result && !literal.output.record && !literal.output.table);
	gql_default_output(&specification, &literal, true);
	VERIFY(specification.result == leaf.result && !specification.output.record && !specification.output.table);
	gql_default_output(&special, &specification, true);
	VERIFY(special.result == leaf.result && !special.output.record && !special.output.table);
}

PG_FUNCTION_INFO_V1(pg_gql_test_literal_inheritance);

Datum
pg_gql_test_literal_inheritance(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const roots[] = {
		"MATCH (:N)", "MATCH (:Missing)", "MATCH (n:N)", "MATCH (n:Missing)"
	};
	static const struct
	{
		const char *token;
		uint32      family;
		bool        nullable;
		int         scale;
	} terms[] = {
		{"9007199254740993", GQL_TYPED_DEC, false, 0}, {"1.2500", GQL_TYPED_DEC, false, 4},
		{"125E-2", GQL_TYPED_FLOAT, false, 10}, {"TRUE", GQL_TYPED_BOOL, false, -1},
		{"FALSE", GQL_TYPED_BOOL, false, -1}, {"UNKNOWN", GQL_TYPED_BOOL, true, -1},
		{"''", GQL_TYPED_STRING, false, -1}, {"'a''b'", GQL_TYPED_STRING, false, -1}
	};

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(roots); i++)
		for (int j = 0; j < lengthof(terms); j++)
		{
			int         k = (j + 1) % lengthof(terms);
			const char *token = terms[j].token;
			char       *source = psprintf("%s ORDER BY %s RETURN %s AS v", roots[i], terms[k].token, token);
			const GqlQuery *q = fixed_result_query("ctx25", source);
			const GqlPageSites *page;
			const GqlOrderKey *key;
			const GqlExpr *expr;
			const GqlValueType *field;
			GqlReturnItemSites item;

			VERIFY(list_length(q->input_page.order_by) == 1 && list_length(q->projections) == 1);
			page = check_bound_page(&q->input_page, q->input_page.order_by, i >= 2, 0, false);
			key = linitial(q->input_page.order_by);
			expr = linitial(q->projections);
			item = gql_ungrouped_item(q->sites, expr);
			checked_return_row(q);
			field = checked_result_field(q, "v", terms[j].family, terms[j].nullable, terms[j].scale);
			VERIFY(!page->key.ordered && item.declared->ordered && !item.declared->record->fields);
			VERIFY(item.declared->table == page->order_result && item.row->table != item.declared->table);
			VERIFY(!gql_type_precedence(page->key.record, item.row->record));
			{
				const GqlQuery *control = fixed_result_query("ctx25", psprintf("%s RETURN %s AS v", roots[i], terms[k].token));
				const GqlValueType *sort = checked_result_field(control, "v", terms[k].family,
															   terms[k].nullable, terms[k].scale);

				check_literal_inheritance(key->expr, &page->key, &page->key, sort, terms[k].token, true);
			}
			check_literal_inheritance(expr, item.declared, item.row, field, token, false);
		}
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §§4.8.1 and 20.11. A direct property access fuses its owner into
 * GQL_EXPR_PROPERTY. Replay the grammar wrappers around that actual
 * binding, checking against a separately projected reference. */
static void
check_property_defaults(const GqlExpr *expr, const GqlWorkingTypes *input,
						const GqlWorkingTypes *row, const char *name, const char *key,
						const GqlValueType *owner, const GqlValueType *result,
						bool is_key, bool ordered)
{
	GqlStatementTypes special = {.input = *input};
	GqlStatementTypes property = {0};
	GqlStatementTypes source = {0};
	GqlStatementTypes element = {0};
	const GqlValueType *binding;

	VERIFY(expr && expr->kind == GQL_EXPR_PROPERTY);
	VERIFY(expr->variable && !strcmp(expr->variable, name));
	VERIFY(expr->property && !strcmp(expr->property, key));
	check_expression_input(input, row, is_key, ordered);
	/* 455 -> 488 -> 489 -> 448 or 449. A key reads the amended
	 * record. A RETURN item inherits the table before row evaluation. */
	gql_default_input(&special, &property);
	VERIFY(gql_same_working_sites(&property.input, input));
	gql_default_input(&property, &source);
	VERIFY(gql_same_working_sites(&source.input, input));
	gql_default_input(&source, &element);
	VERIFY(gql_same_working_sites(&element.input, input));
	binding = gql_closed_field_type(element.input.record, expr->variable);
	if (is_key)
		VERIFY(binding && !element.input.table->element->fields);
	else
	{
		VERIFY(!binding && element.input.table != row->table);
		binding = gql_closed_field_type(element.input.table->element, expr->variable);
	}
	VERIFY(binding && binding == gql_closed_field_type(row->record, expr->variable));
	VERIFY(binding->family == owner->family && binding->nullable == owner->nullable);
	VERIFY(binding->open && !gql_type_precedence(binding, owner));

	/* §§20.1 SR 4-5 and 20.11 SR 1. The source inherits the
	 * reference declaration, including OPTIONAL null extension. */
	element.result = binding;
	gql_default_output(&source, &element, true);
	VERIFY(source.result == binding && !source.output.record && !source.output.table);
	/* 488 has multiple children and SR 3 b) supplies its own result.
	 * The IV011 union remains nullable even for a material source. */
	gql_default_output(&property, &source, false);
	VERIFY(!property.result && !property.output.record && !property.output.table);
	property.result = gql_projection_site_type(expr, row->record, true);
	VERIFY(property.result && property.result->family == GQL_TYPED_ANY);
	VERIFY(property.result->nullable && !property.result->open && list_length(property.result->members) == 4);
	VERIFY(!gql_type_precedence(property.result, gql_scalar_property_type()));
	check_set_operand_type(property.result, result);
	VERIFY(result->nullable && !result->open && list_length(result->members) == 4);
	for (int i = 0; i < 4; i++)
	{
		static const uint32 families[] = {
			GQL_TYPED_BOOL, GQL_TYPED_DEC, GQL_TYPED_FLOAT, GQL_TYPED_STRING
		};
		const GqlValueType *part = list_nth(property.result->members, i);
		const GqlValueType *published = list_nth(result->members, i);

		VERIFY(part->family == families[i] && published->family == families[i]);
		VERIFY(part->nullable && published->nullable);
		if (part->family == GQL_TYPED_DEC)
		{
			VERIFY(!part->deferred_exact_scale && part->scale == GQL_MAX_EXACT_SCALE);
			VERIFY(!published->deferred_exact_scale && published->scale == GQL_MAX_EXACT_SCALE);
		}
	}
	gql_default_output(&special, &property, true);
	VERIFY(special.result == property.result && !special.output.record && !special.output.table);
}

PG_FUNCTION_INFO_V1(pg_gql_test_property_inheritance);

Datum
pg_gql_test_property_inheritance(PG_FUNCTION_ARGS pg_attribute_unused())
{
	static const char *const roots[] = {
		"MATCH (n:SiteOwner)-[e:SiteLink]->() OPTIONAL MATCH (z:SiteNobody)",
		"MATCH (n:SiteOwner)-[e:SiteNoLink]->() OPTIONAL MATCH (z:SiteNobody)",
		"MATCH (z:SiteAnchor) OPTIONAL MATCH (n:SiteOwner)-[e:SiteLink]->()",
		"MATCH (z:SiteAnchor) OPTIONAL MATCH (n:SiteOwner)-[e:SiteNoLink]->()"
	};
	int         projections = 0;
	int         keys = 0;

	VERIFY(SPI_connect() == SPI_OK_CONNECT);
	for (int i = 0; i < lengthof(roots); i++)
		for (int j = 0; j < 2; j++)
		{
			const char *name = j ? "e" : "n";
			uint32      family = j ? GQL_TYPED_EDGE : GQL_TYPED_NODE;
			const GqlQuery *control = fixed_result_query("ctx25", psprintf("%s RETURN %s AS owner_ref", roots[i], name));
			const GqlValueType *owner = gql_closed_field_type(checked_return_row(control), "owner_ref");

			VERIFY(owner && owner->family == family && owner->open && owner->nullable == (i >= 2));
			for (int k = 0; k < 3; k++)
				for (int ordered = 0; ordered < 2; ordered++)
				{
					const char *field = k == 2 ? "absent_key" : "word";
					char       *term = psprintf(k == 1 ? "(%s).%s" : "%s.%s", name, field);
					const char *sort = ordered ? psprintf(" ORDER BY %s", term) : "";
					const GqlQuery *q = fixed_result_query("ctx25", psprintf("%s%s RETURN %s AS v", roots[i], sort, term));
					const GqlValueType *result = gql_closed_field_type(checked_return_row(q), "v");
					const GqlExpr *expr;
					GqlReturnItemSites item;

					VERIFY(result && list_length(q->projections) == 1);
					VERIFY(list_length(q->input_page.order_by) == ordered);
					expr = linitial(q->projections);
					item = gql_ungrouped_item(q->sites, expr);
					VERIFY(item.row == item.operand && item.declared->ordered == (ordered != 0));
					check_property_defaults(expr, item.declared, item.row, name, field, owner, result, false, ordered);
					projections++;
					if (ordered)
					{
						const GqlPageClause *page = &q->input_page;
						const GqlPageSites *sites = check_bound_page(page, page->order_by, 3, 0, false);
						const GqlOrderKey *order = linitial(page->order_by);

						VERIFY(item.declared->table == sites->order_result);
						VERIFY(!gql_type_precedence(item.row->record, sites->key.record));
						check_property_defaults(order->expr, &sites->key, &sites->key, name, field, owner, result, true, true);
						keys++;
					}
				}
		}
	VERIFY(projections == 48 && keys == 24);
	VERIFY(SPI_finish() == SPI_OK_FINISH);
	PG_RETURN_BOOL(true);
}

/* §4.12.6. Inspect the actual material source before its use in a
 * dynamic cast. A formatted string cannot distinguish integer widths. */
PG_FUNCTION_INFO_V1(pg_gql_test_exact_source);

Datum
pg_gql_test_exact_source(PG_FUNCTION_ARGS)
{
	Numeric		number = PG_GETARG_NUMERIC(0);
	GqlTypeBounds b = gql_exact_source_type(number);
	GqlValueType *t = gql_numeric_type(NUMERICOID, b, b.lower, false);

	VERIFY(!t->nullable && t->family == GQL_TYPED_DEC && !t->open);
	VERIFY(gql_type_bounds_match(NumericGetDatum(number), NUMERICOID, b));
	VERIFY(b.kind == GQL_BOUND_DECIMAL || b.kind == GQL_BOUND_SIGNED || b.kind == GQL_BOUND_UNSIGNED);
	if (b.kind == GQL_BOUND_DECIMAL)
		PG_RETURN_TEXT_P(cstring_to_text(psprintf("DECIMAL(%d,%d)", b.upper, b.lower)));
	VERIFY(b.lower == 0);
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%s%d", b.kind == GQL_BOUND_UNSIGNED ? "UINT" : "INT", b.upper)));
}

/* Inspect the non-null source selected from the original IV011 frame.
 * Independently order containing alternatives in reverse, with duplicates.
 * Include the nearest later minimum and maximum for character types. */
PG_FUNCTION_INFO_V1(pg_gql_test_material_scalar_type);

Datum
pg_gql_test_material_scalar_type(PG_FUNCTION_ARGS)
{
	GqlPropertyScalar value;
	GqlValueType *type;
	GqlValueType *ordered[6];
	GqlNumericDescriptor number;
	GqlSimpleDescriptor simple;
	Numeric		exact;
	char	   *label;
	int			count = 0;

	gql_decode_property_scalar(PG_GETARG_BYTEA_PP(0), &value);
	type = gql_material_scalar_type(&value, &exact);
	VERIFY(!type->nullable && !type->open && type->family != GQL_TYPED_ANY);
	if (value.kind == GQL_PROPERTY_INT || value.kind == GQL_PROPERTY_EXACT)
	{
		VERIFY(exact && type->family == GQL_TYPED_DEC && gql_numeric_descriptor(type, &number));
		VERIFY(gql_type_bounds_match(NumericGetDatum(exact), NUMERICOID, type->bounds));
		pfree(exact);
		PG_RETURN_TEXT_P(cstring_to_text(number.preferred));
	}
	VERIFY(!exact);
	if (value.kind == GQL_PROPERTY_FLOAT)
	{
		bool		single = type->bounds.kind == GQL_BOUND_FLOAT32;
		GqlValueType *wide = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {0}, 0, false);

		VERIFY(type->family == GQL_TYPED_FLOAT && gql_numeric_descriptor(type, &number));
		VERIFY(number.radix == 2 && number.precision == (single ? 23 : 52));
		VERIFY(number.scale == (single ? 7 : 10));
		if (single)
		{
			GqlTypeBounds b = {GQL_BOUND_FLOAT32, 0, 32};

			ordered[count++] = gql_numeric_type(FLOAT8OID, b, 0, false);
			ordered[count++] = gql_numeric_type(FLOAT8OID, b, 0, true);
		}
		ordered[count++] = wide;
		ordered[count++] = gql_type_variant(wide, true);
		label = pstrdup(number.preferred);
	}
	else if (value.kind == GQL_PROPERTY_STRING)
	{
		int			n = value.value.string.characters;
		int			limit = Max(1, n);

		VERIFY(type->family == GQL_TYPED_STRING && gql_simple_descriptor(type, &simple));
		VERIFY(!simple.minimum && simple.maximum == limit);
		for (int i = 0; i < 3; i++)
		{
			int			lo = i == 1 ? n : 0;
			int			hi = i == 2 ? limit + 1 : limit;
			GqlValueType *candidate;

			if ((i == 1 && !n) || hi > GQL_MAX_STRING_CHARS)
				continue;
			candidate = length_type(GQL_TYPED_STRING, lo, hi);
			ordered[count++] = candidate;
			ordered[count++] = gql_type_variant(candidate, true);
		}
		label = psprintf("STRING(%d,%d)", simple.minimum, simple.maximum);
	}
	else
	{
		VERIFY(value.kind == GQL_PROPERTY_BOOL && type->family == GQL_TYPED_BOOL);
		VERIFY(gql_simple_descriptor(type, &simple) && !simple.nullable);
		ordered[count++] = gql_value_type(GQL_TYPED_BOOL, false);
		ordered[count++] = gql_value_type(GQL_TYPED_BOOL, true);
		label = pstrdup(simple.preferred);
	}
	check_order(ordered, count);
	VERIFY(!gql_type_precedence(type, ordered[0]));
	PG_RETURN_TEXT_P(cstring_to_text(label));
}

/* §4.16.5.2 D15. Site-name equality is stronger than assignment. A
 * closed union with a common, nonnumeric member makes gql_types_compatible
 * run can_assign(..., false) in both directions for the other member.
 * The common member cannot witness a numeric assignment. */
PG_FUNCTION_INFO_V1(pg_gql_test_numeric_admissibility);

Datum
pg_gql_test_numeric_admissibility(PG_FUNCTION_ARGS)
{
	GqlValueType *property = gql_scalar_property_type();
	GqlValueType *marker = gql_value_type(GQL_TYPED_NODE, false);
	GqlValueType *numbers[] = {
		gql_numeric_type(INT4OID, (GqlTypeBounds) {0}, 0, false),
		gql_numeric_type(INT8OID, (GqlTypeBounds) {0}, 0, false),
		gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, 0, false),
		gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, GQL_MAX_EXACT_SCALE, false),
		gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, 17000, false),
		gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {0}, 0, false),
		/* Additional bounded controls outside the minimum vocabulary. */
		gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_UNSIGNED, 0, 64}, 0, false),
		gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_DECIMAL, 2, 9}, 2, false),
		gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 32}, 0, false)
	};
	GqlValueType *sites[lengthof(numbers)];
	static const uint32 families[] = {GQL_TYPED_INT, GQL_TYPED_DEC, GQL_TYPED_FLOAT};
	static const uint32 components[] = {GQL_TYPED_DEC, GQL_TYPED_FLOAT, GQL_TYPED_STRING, GQL_TYPED_BOOL};

	/* INT is also a frame tag. The two signed declarations above
	 * normalize to DEC with different binary widths. */
	for (int i = 0; i < lengthof(families); i++)
		for (int j = 0; j < lengthof(families); j++)
			VERIFY(gql_common_family(families[i], families[j]) ==
				   (i == 2 || j == 2 ? GQL_TYPED_FLOAT : GQL_TYPED_DEC));
	for (int i = 0; i < lengthof(numbers); i++)
	{
		sites[i] = gql_union_type(list_make2(marker, numbers[i]));
		VERIFY(!sites[i]->open && list_length(sites[i]->members) == 2);
	}
	for (int i = 0; i < lengthof(numbers); i++)
	{
		GqlValueType *a = numbers[i];

		for (int j = 0; j < lengthof(numbers); j++)
		{
			GqlValueType *b = numbers[j];
			bool		approximate = a->family == GQL_TYPED_FLOAT || b->family == GQL_TYPED_FLOAT;
			List	   *arms = list_make2(a, b);
			GqlValueType *common = gql_combine_types(arms, GQL_COMBINE_STATIC);
			GqlValueType *suffix;
			int			prefix;
			GqlValueType *choice = gql_coalesce_type(arms, &prefix, &suffix);

			VERIFY(gql_types_compatible(sites[i], sites[j]));
			VERIFY(common && !common->nullable && common->bounds.kind == GQL_BOUND_NONE);
			VERIFY(common->family == (approximate ? GQL_TYPED_FLOAT : GQL_TYPED_DEC));
			VERIFY(common->scale == (approximate ? 10 : Max(a->scale, b->scale)));
			VERIFY(!prefix && suffix == choice && !gql_type_precedence(common, choice));
		}
		/* IV011 has two numeric alternatives. Neither a whole property
		 * nor its Boolean or string members are statically numeric. */
		VERIFY(!gql_combine_types(list_make2(property, a), GQL_COMBINE_STATIC));
		for (int j = 0; j < lengthof(components); j++)
		{
			GqlValueType *member = gql_type_component(property, components[j]);
			GqlValueType *site;
			GqlValueType *common;
			bool		numeric = j < 2;

			VERIFY(member && member->nullable);
			site = gql_union_type(list_make2(marker, gql_type_variant(member, false)));
			VERIFY(gql_types_compatible(sites[i], site) == numeric);
			common = gql_combine_types(list_make2(member, a), GQL_COMBINE_STATIC);
			VERIFY((common != NULL) == numeric);
			if (common)
				VERIFY(common->nullable);
			/* §22.10 store candidacy is a separate control. */
			VERIFY(gql_store_candidate(member, a) == numeric);
			VERIFY(gql_store_candidate(a, member) == numeric);
		}
	}
	PG_RETURN_BOOL(true);
}
