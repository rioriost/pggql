/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_QUERY_H
#define PG_GQL_QUERY_H

#include "access/htup.h"
#include "access/tupdesc.h"
#include "nodes/pg_list.h"
#include "utils/jsonb.h"

#include "../labels.h"

#define GQL_QUERY_MAX_BYTES 65536
#define GQL_DDL_MAX_TYPES 64
#define GQL_DDL_MAX_PROPERTIES 64
#define GQL_QUERY_MAX_PARAMETER_BYTES 1048576
#define GQL_QUERY_MAX_COLUMNS 64
#define GQL_QUERY_MAX_INPUT_COLUMNS (4 * GQL_QUERY_MAX_COLUMNS)
#define GQL_RESULT_INPUT "pg_gql_result_input"
#define GQL_WRITE_INPUT "pg_gql_write_input"
#define GQL_QUERY_MAX_FILTERS 32
#define GQL_QUERY_MAX_FILTER_NESTING 32
#define GQL_QUERY_MAX_PATH_NESTING 32
#define GQL_QUERY_MAX_SHARED_NODES 32
#define GQL_QUERY_MAX_UPDATES 32
#define GQL_QUERY_MAX_WRITE_TERMS 256
#define GQL_QUERY_MAX_RESULT_TERMS 512
#define GQL_QUERY_MAX_SCALAR_NESTING 32
#define GQL_QUERY_MAX_EDGE_TERMS 8
#define GQL_QUERY_MAX_PATTERNS 4
#define GQL_INSERT_MAX_BINDINGS 256
#define GQL_WRITE_DEFAULT_MAX_STATES 100000
#define GQL_QUERY_MAX_WORK 1000000
#define GQL_INSERT_IMAGE_COLUMNS 5
#define GQL_FIXED_MAX_ENTITIES (2 * GQL_QUERY_MAX_EDGE_TERMS + GQL_QUERY_MAX_PATTERNS)
#define GQL_QUERY_MAX_REPEATS (GQL_QUERY_MAX_EDGE_TERMS * GQL_QUERY_MAX_PATH_NESTING)
/* A repeated body adds its own start and end positions to the outer path. */
#define GQL_QUERY_MAX_ENTITIES (GQL_FIXED_MAX_ENTITIES + 2 * GQL_QUERY_MAX_REPEATS)
/* Staged INSERT binds both the MATCH and the new pattern. */
#define GQL_MAX_BINDINGS (GQL_QUERY_MAX_ENTITIES + GQL_FIXED_MAX_ENTITIES)
#define GQL_QUERY_MAX_HOPS 64
#define GQL_UNBOUNDED (-1)

typedef enum GqlShortestArg
{
	GQL_SHORTEST_START_ID,
	GQL_SHORTEST_END_ID,
	GQL_SHORTEST_COUNT,
	GQL_SHORTEST_DEPTH,
	GQL_SHORTEST_START_PROPERTIES,
	GQL_SHORTEST_END_PROPERTIES,
	GQL_SHORTEST_START_LABELS,
	GQL_SHORTEST_END_LABELS,
	GQL_SHORTEST_NODE_IDS,
	GQL_SHORTEST_EDGE_IDS,
	GQL_SHORTEST_NARGS
} GqlShortestArg;

#define GQL_QUERY_MAX_ARGS (GQL_QUERY_MAX_INPUT_COLUMNS + GQL_QUERY_MAX_RESULT_TERMS + 2 * GQL_QUERY_MAX_FILTERS + \
							Max(GQL_QUERY_MAX_WRITE_TERMS + GQL_QUERY_MAX_UPDATES + 3, GQL_QUERY_MAX_ENTITIES) + \
							GQL_SHORTEST_NARGS + GQL_INSERT_IMAGE_COLUMNS * GQL_MAX_BINDINGS + \
							GQL_QUERY_MAX_EDGE_TERMS + 4 * GQL_QUERY_MAX_PATTERNS + 3)

typedef enum GqlMatchMode
{
	GQL_MATCH_UNSPECIFIED,
	GQL_MATCH_DIFFERENT_EDGES,
	GQL_MATCH_REPEATABLE_ELEMENTS
} GqlMatchMode;

typedef enum GqlPathMode
{
	GQL_PATH_UNSPECIFIED,
	GQL_PATH_WALK,
	GQL_PATH_TRAIL,
	GQL_PATH_SIMPLE,
	GQL_PATH_ACYCLIC
} GqlPathMode;

typedef enum GqlPathSelector
{
	GQL_SELECT_ALL_PATHS,
	GQL_SELECT_ANY_PATHS,
	GQL_SELECT_ALL_SHORTEST,
	GQL_SELECT_ANY_SHORTEST,
	GQL_SELECT_COUNTED_SHORTEST,
	GQL_SELECT_COUNTED_GROUPS
} GqlPathSelector;

static inline int64
gql_selector_path_limit(GqlPathSelector selector, int64 count)
{
	if (selector == GQL_SELECT_ANY_SHORTEST)
		return 1;
	if (selector == GQL_SELECT_ANY_PATHS || selector == GQL_SELECT_COUNTED_SHORTEST)
		return count;
	return -1;
}

typedef enum GqlShortestBfsSelection
{
	GQL_BFS_NONE,
	GQL_BFS_ONE,
	GQL_BFS_COUNTED,
	GQL_BFS_ALL,
	GQL_BFS_GROUPS
} GqlShortestBfsSelection;

typedef enum GqlExprKind
{
	GQL_EXPR_PROPERTY,
	GQL_EXPR_GRAPH_ID,
	GQL_EXPR_ELEMENT_ID,
	GQL_EXPR_LABEL,
	GQL_EXPR_LABELS,
	GQL_EXPR_LABELED,
	GQL_EXPR_PATH_LENGTH,
	GQL_EXPR_NODE_IDS,
	GQL_EXPR_EDGE_IDS,
	GQL_EXPR_VARIABLE,
	GQL_EXPR_ELEMENT,
	GQL_EXPR_PATH_VALUE,
	GQL_EXPR_PATH_ELEMENTS,
	GQL_EXPR_PATH_NODES,
	GQL_EXPR_PATH_EDGES,
	GQL_EXPR_PATH_IDENTITY,
	GQL_EXPR_GROUP_ELEMENTS,
	GQL_EXPR_GROUP_IDENTITY,
	GQL_EXPR_GROUP_PATHS,
	GQL_EXPR_PATH_GROUP_IDENTITY,
	GQL_EXPR_AGGREGATE,
	GQL_EXPR_COMPOUND
} GqlExprKind;

typedef enum GqlAggregate
{
	GQL_AGG_COUNT,
	GQL_AGG_SUM,
	GQL_AGG_AVG,
	GQL_AGG_MIN,
	GQL_AGG_MAX
} GqlAggregate;

struct GqlPattern;
struct GqlLabelFilter;

typedef struct GqlSubpath
{
	char	   *name;
	int			first_node;
	int			last_node;
} GqlSubpath;

typedef struct GqlExpr
{
	GqlExprKind kind;
	char	   *variable;
	char	   *property;
	char	   *alias;
	struct GqlExpr *operand;
	struct GqlScalarExpr *compound;
	struct GqlInlineOffset *inline_offset;
	const struct GqlPattern *path;
	const GqlSubpath *subpath;
	const struct GqlRepeatedPath *repeat;
	List	   *group_members;	/* Distinct group bindings in a compound mapping. */
	List	   *group_broadcasts;	/* Distinct singleton bindings in a compound mapping. */
	struct GqlLabelFilter *label_filter;
	int			position;
	int			binding;
	int			witness_arg;
	int			group_edge_term;	/* Body position of a quantified edge group. */
	int			group_levels;	/* Parent repetition levels outside the leaf group. */
	int			group_column;	/* Position in the member tuple or broadcast header. */
	int			argument;
	Oid			type;
	Oid			member_type;
	GqlAggregate aggregate;
	bool		distinct;
	bool		horizontal;
	bool		elementwise;
	bool		group_node;
	bool		group_broadcast;	/* A scalar operand, not a member of the group. */
	bool		for_member;		/* Explicitly unrolled by a Fabric-compatible CALL. */
	bool		nested_edge_group;
	bool		element_node;
	bool		path_from_rows;
	bool		label_node;
	bool		label_negated;
	bool		iteration_path;	/* Metadata on a slice of an enclosing iteration. */
	bool		outer_binding;	/* Read a term predicate's outer value from the path row. */
} GqlExpr;

static inline bool
gql_is_path_metadata(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_PATH_LENGTH ||
		expr->kind == GQL_EXPR_NODE_IDS || expr->kind == GQL_EXPR_EDGE_IDS;
}

static inline bool
gql_is_path_members(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_PATH_NODES || expr->kind == GQL_EXPR_PATH_EDGES;
}

static inline bool
gql_is_path_projection(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_PATH_VALUE || expr->kind == GQL_EXPR_PATH_ELEMENTS ||
		gql_is_path_members(expr);
}

static inline bool
gql_is_hydrated_projection(const GqlExpr *expr)
{
	return gql_is_path_projection(expr) || expr->kind == GQL_EXPR_GROUP_ELEMENTS ||
		expr->kind == GQL_EXPR_GROUP_PATHS || expr->elementwise ||
		(!expr->horizontal && (expr->nested_edge_group || expr->group_levels != 0));
}

static inline bool
gql_is_path_group(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_GROUP_PATHS || expr->kind == GQL_EXPR_PATH_GROUP_IDENTITY;
}

static inline bool
gql_is_vertical_aggregate(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_AGGREGATE && !expr->horizontal;
}

static inline bool
gql_is_deferred_horizontal(const GqlExpr *expr)
{
	return expr->horizontal &&
		((expr->operand->kind != GQL_EXPR_PROPERTY && expr->operand->kind != GQL_EXPR_VARIABLE) ||
		 OidIsValid(expr->operand->type) ||
		 expr->nested_edge_group || expr->group_levels != 0);
}

static inline const GqlExpr *
gql_projection_input(const GqlExpr *expr)
{
	return gql_is_vertical_aggregate(expr) ? expr->operand : expr;
}

typedef struct GqlValue
{
	char	   *parameter;
	Jsonb	   *literal;
} GqlValue;

typedef struct GqlInlineOffset
{
	GqlValue	value;
	int			argument;
	bool		subtract;
} GqlInlineOffset;

typedef struct GqlOrderKey
{
	GqlExpr    *expr;
	int			column;
	bool		descending;
	bool		nulls_first;
} GqlOrderKey;

typedef struct GqlPageClause
{
	List	   *order_by;
	GqlValue   *offset;
	GqlValue   *limit;
} GqlPageClause;

static inline bool
gql_has_page(const GqlPageClause *page)
{
	return page->order_by != NIL || page->offset != NULL || page->limit != NULL;
}

typedef struct GqlResultWindow
{
	int64		offset;
	int64		limit;			/* -1 means unbounded. */
} GqlResultWindow;

typedef enum GqlLabelKind
{
	GQL_LABEL_NAME,
	GQL_LABEL_WILDCARD,
	GQL_LABEL_NOT,
	GQL_LABEL_AND,
	GQL_LABEL_OR
} GqlLabelKind;

typedef struct GqlLabelExpr
{
	GqlLabelKind kind;
	int			index;
	struct GqlLabelExpr *left;
	struct GqlLabelExpr *right;
} GqlLabelExpr;

typedef struct GqlLabelFilter
{
	List	   *names;
	/* Null for a plain node conjunction, a single edge label, or no constraint. */
	GqlLabelExpr *expr;
} GqlLabelFilter;

typedef enum GqlComparison
{
	GQL_COMPARE_EQ,
	GQL_COMPARE_NE,
	GQL_COMPARE_LT,
	GQL_COMPARE_LE,
	GQL_COMPARE_GT,
	GQL_COMPARE_GE,
	GQL_COMPARE_IS_NULL,
	GQL_COMPARE_IS_NOT_NULL,
	GQL_COMPARE_BOOLEAN
} GqlComparison;

typedef struct GqlTest
{
	GqlExpr    *left;
	GqlExpr    *right_expr;
	GqlValue	right;
	GqlComparison comparison;
	int			argument;
	bool		inline_numeric;
} GqlTest;

typedef enum GqlPredicateKind
{
	GQL_PREDICATE_TEST,
	GQL_PREDICATE_NOT,
	GQL_PREDICATE_AND,
	GQL_PREDICATE_OR
} GqlPredicateKind;

typedef enum GqlPredicateScope
{
	GQL_SCOPE_START,
	GQL_SCOPE_ENDPOINTS,
	GQL_SCOPE_PATH
} GqlPredicateScope;

typedef struct GqlPredicate
{
	GqlPredicateKind kind;
	GqlPredicateScope scope;
	union
	{
		GqlTest		test;
		struct
		{
			struct GqlPredicate *left;
			struct GqlPredicate *right;
		}			operands;
	}			data;
} GqlPredicate;

static inline GqlPredicate *
gql_combine_predicates(GqlPredicateKind kind, GqlPredicate *left, GqlPredicate *right)
{
	GqlPredicate *predicate = palloc0(sizeof(GqlPredicate));

	predicate->kind = kind;
	predicate->data.operands.left = left;
	predicate->data.operands.right = right;
	return predicate;
}

typedef enum GqlMutation
{
	GQL_MUTATION_NONE,
	GQL_MUTATION_INSERT,
	GQL_MUTATION_SET,
	GQL_MUTATION_REMOVE,
	GQL_MUTATION_DELETE
} GqlMutation;

typedef enum GqlMutationReceipt
{
	GQL_MUTATION_RESULT,
	GQL_MUTATION_APPLIED,
	GQL_MUTATION_CONCURRENT,
	GQL_MUTATION_LIMIT,
	GQL_MUTATION_AMBIGUOUS,
	GQL_MUTATION_PATH_LIMIT
} GqlMutationReceipt;

typedef enum GqlScalarKind
{
	GQL_SCALAR_LITERAL,
	GQL_SCALAR_REFERENCE,
	GQL_SCALAR_CAST,
	GQL_SCALAR_ADD,
	GQL_SCALAR_SUBTRACT,
	GQL_SCALAR_MULTIPLY,
	GQL_SCALAR_DIVIDE,
	GQL_SCALAR_CONCAT,
	GQL_SCALAR_COMPARE,
	GQL_SCALAR_NULL_TEST,
	GQL_SCALAR_CASE,
	GQL_SCALAR_NOT,
	GQL_SCALAR_AND,
	GQL_SCALAR_OR
} GqlScalarKind;

typedef struct GqlScalarExpr
{
	GqlScalarKind kind;
	struct GqlScalarExpr *left;
	struct GqlScalarExpr *right;
	struct GqlScalarExpr *otherwise;	/* Next WHEN, or ELSE. */
	GqlExpr    *reference;
	GqlValue	value;
	Oid			type;
	int			argument;
	GqlComparison comparison;
} GqlScalarExpr;

typedef struct GqlUpdate
{
	GqlExpr    *target;
	GqlScalarExpr *value;
	GqlExpr    *group_value;
	List	   *labels;
	List	   *replacement;
	GqlValue	replacement_parameter;
} GqlUpdate;

typedef struct GqlNodePattern
{
	char	   *name;
	List	   *aliases;		/* Other names at the same path position. */
	GqlLabelFilter labels;
	GqlPredicate *predicate;
	List	   *insert_properties;
	int			binding;
} GqlNodePattern;

typedef enum GqlEdgeDirection
{
	GQL_EDGE_OUTGOING,
	GQL_EDGE_INCOMING,
	GQL_EDGE_EITHER
} GqlEdgeDirection;

typedef struct GqlEdgePattern
{
	char	   *name;
	GqlLabelFilter labels;
	GqlPredicate *predicate;
	GqlPredicate *deferred_predicate;	/* Evaluated per edge of a complete candidate. */
	List	   *insert_properties;
	GqlEdgeDirection direction;
	bool		quantified;
	int			min_hops;
	int			max_hops;
	int			binding;
	int			match_binding;
} GqlEdgePattern;

typedef struct GqlPathModeRange
{
	GqlPathMode mode;
	int			first_node;
	int			last_node;
} GqlPathModeRange;

typedef struct GqlPattern
{
	char	   *name;
	GqlPathMode path_mode;
	List	   *local_modes;	/* GqlPathModeRange entries in flattened positions. */
	List	   *subpaths;		/* GqlSubpath entries in the same positions. */
	List	   *repeat_scopes;	/* Outer path's repetitions in control order. */
	GqlPathSelector selector;
	int64		selector_count;
	GqlNodePattern nodes[GQL_QUERY_MAX_EDGE_TERMS + 1];
	/* A non-null repeat occupies one outer term in place of its edge. */
	GqlEdgePattern edges[GQL_QUERY_MAX_EDGE_TERMS];
	struct GqlRepeatedPath *repeats[GQL_QUERY_MAX_EDGE_TERMS];
	bool		has_outer_node;
	bool		regular_unbounded_walk;
	int			nedges;
} GqlPattern;

typedef struct GqlRepeatedPath
{
	GqlPattern	body;
	struct GqlRepeatedPath *parent;
	const GqlPattern *pattern;
	List	   *filters;		/* Predicates that need a completed iteration. */
	List	   *filter_bindings;
	List	   *deferred_filters;	/* Predicates that also need the completed path. */
	List	   *deferred_filter_bindings;
	int			min_repeats;
	int			max_repeats;
	int			min_body_hops;
	int			bounded_body_hops;
	int			slot;
	int			entry;
	int			after;
	bool		unbounded_body;
} GqlRepeatedPath;

typedef struct GqlIterationFilter
{
	GqlPredicate *predicate;
	int			edge_term;		/* -1 for an unconditional iteration predicate. */
} GqlIterationFilter;

static inline GqlIterationFilter *
gql_iteration_filter(GqlPredicate *predicate, int edge_term)
{
	GqlIterationFilter *filter = palloc(sizeof(GqlIterationFilter));

	*filter = (GqlIterationFilter) {predicate, edge_term};
	return filter;
}

typedef struct GqlInsert
{
	GqlPattern	patterns[GQL_QUERY_MAX_PATTERNS];
	int			npatterns;
} GqlInsert;

/* Analysis resolves variables/types in place; SQL generation consumes only this IR. */
typedef enum GqlGrouping
{
	GQL_GROUP_NONE,
	GQL_GROUP_IMPLICIT,
	GQL_GROUP_EXPLICIT
} GqlGrouping;

typedef struct GqlQuery
{
	const char *source;
	GqlPattern	patterns[GQL_QUERY_MAX_PATTERNS];
	int			npatterns;
	bool		fabric_compatibility;
	bool		distinct;
	bool		quantified;
	bool		repeated;
	bool		unbounded;
	bool		requires_shortest_bfs;
	bool		need_node_ids;
	bool		need_edge_ids;
	bool		need_start_properties;
	bool		need_end_properties;
	bool		need_start_labels;
	bool		need_end_labels;
	bool		has_strict_group_result;
	bool		has_hydrated_projection;
	bool		has_group_where;
	bool		detach_delete;
	bool		batch_quantified_mutation;
	GqlMatchMode match_mode;
	GqlMutation mutation;
	GqlInsert  *insert;
	List	   *delete_targets;
	List	   *projections;
	GqlGrouping grouping;
	List	   *group_by;
	GqlPageClause input_page;
	GqlPageClause result_page;
	unsigned int path_dependencies[GQL_QUERY_MAX_PATTERNS];
	int			active_pattern;
	bool		joined_paths;
	List	   *deferred_pattern_filters;
	List	   *path_filters[GQL_QUERY_MAX_PATTERNS];
	GqlPredicate *where;
	GqlPredicate *post_hop_filter;
	List	   *updates;
	const char *for_group;
	const char *for_alias;
} GqlQuery;

static inline bool
gql_has_path_selection(const GqlQuery *query)
{
	for (int i = 0; i < query->npatterns; i++)
		if (query->patterns[i].selector != GQL_SELECT_ALL_PATHS)
			return true;
	return false;
}

static inline bool
gql_path_requires_distinct_edges(const GqlQuery *query, const GqlPattern *pattern)
{
	return query->match_mode == GQL_MATCH_DIFFERENT_EDGES || pattern->path_mode == GQL_PATH_TRAIL;
}

static inline bool
gql_bounded_unrestricted_walk(const GqlQuery *query, const GqlPattern *pattern)
{
	return pattern->path_mode == GQL_PATH_WALK && !gql_path_requires_distinct_edges(query, pattern) &&
		pattern->edges[0].max_hops > 0;
}

static inline GqlShortestBfsSelection
gql_shortest_bfs_selection(const GqlQuery *query, const GqlPattern *pattern)
{
	GqlPathSelector selector = pattern->selector;
	int64		count = pattern->selector_count;

	if (selector == GQL_SELECT_ANY_SHORTEST ||
		((selector == GQL_SELECT_COUNTED_SHORTEST ||
		  (query->requires_shortest_bfs && selector == GQL_SELECT_ANY_PATHS)) && count == 1))
		return GQL_BFS_ONE;
	if ((selector == GQL_SELECT_COUNTED_SHORTEST ||
		 (query->requires_shortest_bfs && selector == GQL_SELECT_ANY_PATHS)) && count > 1)
		return GQL_BFS_COUNTED;
	if (selector == GQL_SELECT_ALL_SHORTEST ||
		(selector == GQL_SELECT_COUNTED_GROUPS && count == 1))
		return GQL_BFS_ALL;
	if (selector == GQL_SELECT_COUNTED_GROUPS && count > 1 &&
		(gql_bounded_unrestricted_walk(query, pattern) ||
		 (pattern->edges[0].max_hops == GQL_UNBOUNDED && pattern->path_mode == GQL_PATH_WALK &&
		  !gql_path_requires_distinct_edges(query, pattern))))
		return GQL_BFS_GROUPS;
	return GQL_BFS_NONE;
}

static inline bool
gql_segmented_path(const GqlQuery *query)
{
	return query->quantified &&
		(query->batch_quantified_mutation || (query->insert != NULL && query->unbounded) ||
		 query->has_group_where || query->npatterns > 1 || query->repeated || query->patterns[0].nedges > 1 ||
		 query->patterns[0].local_modes != NIL || query->patterns[0].subpaths != NIL);
}

typedef struct GqlShortestPlan
{
	char	   *endpoints_sql;
	char	   *expand_sql;
	char	   *reverse_sql;
	char	   *reach_sql;
	char	   *length_sql;
	List	   *length_starts;
	List	   *history_depths;
	char	   *history_sql;
	double		start_work;
	double		end_work;
	Oid			graphid;
	Oid			array_type;
	int			endpoint_nargs;
	int			expand_nargs;
	int			result_base;
	int			length_arg;
	int			history_nargs;
	bool		branch_by_edge;
	bool		layered_walk;
} GqlShortestPlan;

typedef struct GqlInsertStage
{
	char	   *sql;
	int		   *columns;
	int			ncolumns;
	int			nkeys;
	bool		check_endpoints;
	bool		match_filter;
	bool		check_path_budget;
	bool		match_key;
	bool		rank_matches;
	GqlPathSelector selector;
	int64		selector_count;
} GqlInsertStage;

typedef struct GqlInsertPlan
{
	GqlInsertStage match;
	GqlInsertStage property_inputs;
	int			match_limit_arg;
	char	   *lock_sql;
	int			lock_arg;
	int			lock_columns[2 * GQL_QUERY_MAX_EDGE_TERMS];
	int			nlock_columns;
	GqlInsertStage writes[GQL_FIXED_MAX_ENTITIES];
	int			nwrites;
} GqlInsertPlan;

typedef struct GqlQueryPlan
{
	char	   *sql;
	char	   *result_sql;
	const char *graph;
	Jsonb	   *parameters;
	Oid			graphid_array;
	int			result_args;	/* Offset of the final cursor's arguments. */
	List	   *result_inputs;	/* RETURN projections, hidden result keys, input sort keys. */
	List	   *write_witness_inputs;	/* Path and group inputs for write property expressions. */
	int			nresult_inputs;	/* Excludes input sort keys. */
	char	   *mutation_match_sql;
	char	   *detach_sql;
	char	   *write_page_sql;
	int			mutation_ids_arg;
	int			mutation_limit_arg;
	int			path_budget_arg;
	int			counted_leaf;	/* One-based edge position, or zero. */
	bool		counted_pair;
	bool		reverse_cycle;
	GqlShortestPlan *shortest;
	GqlInsertPlan *insert;
	GqlResultWindow input_window;
	GqlResultWindow window;
	int			nargs;
	Oid			types[GQL_QUERY_MAX_ARGS];
	Datum		values[GQL_QUERY_MAX_ARGS];
	char		nulls[GQL_QUERY_MAX_ARGS];
} GqlQueryPlan;

typedef struct GqlPropertyType
{
	const char *name;
	Oid			type;
	bool		required;
} GqlPropertyType;

typedef struct GqlEndpointType
{
	const char *name;
	List	   *labels;		/* Canonical final set after endpoint resolution. */
	List	   *key_labels;
	bool		has_implication;
} GqlEndpointType;

static inline bool
gql_typed_endpoint(const GqlEndpointType *endpoint)
{
	/* A name or implication can resolve to the empty set; () is unrestricted. */
	return endpoint->name != NULL || endpoint->labels != NIL || endpoint->has_implication;
}

typedef struct GqlElementType
{
	const char *name;		/* Optional name of a node or edge type. */
	const char *alias;		/* Local endpoint reference when explicitly declared. */
	List	   *labels;		/* Canonical final set; edges have one label. */
	List	   *key_labels;	/* Explicit key set of a label implication, or NIL. */
	List	   *properties;
	GqlEndpointType source;
	GqlEndpointType target;
	int			variant;		/* Nonzero for labels with multiple endpoint pairs. */
	bool		alternative;	/* Shares the first declaration's property shape. */
} GqlElementType;

typedef enum GqlGraphDdlKind
{
	GQL_CREATE_OPEN_GRAPH,
	GQL_CREATE_CLOSED_GRAPH,
	GQL_CREATE_GRAPH_OF_TYPE,
	GQL_CREATE_GRAPH_LIKE,
	GQL_DROP_GRAPH,
	GQL_CREATE_GRAPH_TYPE,
	GQL_DROP_GRAPH_TYPE
} GqlGraphDdlKind;

typedef struct GqlGraphTypeName
{
	const char *schema;
	const char *name;
} GqlGraphTypeName;

typedef struct GqlGraphDdl
{
	GqlGraphDdlKind kind;
	bool		conditional;
	bool		replace;
	const char *name;
	GqlGraphTypeName type;
	GqlGraphTypeName copy_from;
	const char *like_graph;
	List	   *node_types;
	List	   *edge_types;
} GqlGraphDdl;

extern GqlQuery *gql_parse_query(const char *source, bool fabric_compatibility);
extern GqlGraphDdl *gql_parse_graph_ddl(const char *source);
extern bool gql_is_bare_identifier(const char *name, int len);
extern void gql_init_query(void);
extern GqlQueryPlan *gql_plan_query(GqlQuery *query, const char *graph, Jsonb *parameters,
								  bool chunk_expand, bool shortest_bfs, bool layer_expand,
								  bool fixed_cycle_count, bool fixed_leaf_count);
extern bool gql_execute_shortest(GqlQuery *query, GqlQueryPlan *plan, int max_states, int *states,
								 void (*emit) (HeapTuple, TupleDesc, void *), void *emit_data);
extern const char *gql_aggregate_name(GqlAggregate aggregate);
extern Oid gql_property_type(const char *name);
extern const char *gql_property_sql_type(Oid type);
extern Datum gql_cast_property(Jsonb *value, Oid type, bool *isnull);

#endif
