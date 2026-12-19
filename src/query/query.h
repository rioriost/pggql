/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_QUERY_H
#define PG_GQL_QUERY_H

#include "access/htup.h"
#include "access/tupdesc.h"
#include "lib/stringinfo.h"
#include "nodes/pg_list.h"
#include "utils/hsearch.h"
#include "utils/jsonb.h"

#include "../labels.h"
#include "../record.h"

#if PG_VERSION_NUM >= 190000
#include "nodes/miscnodes.h"
#include "utils/numeric.h"

typedef JsonbInState GqlJsonbState;
#define gql_finish_jsonb(state_ptr, end_tok) \
	(pushJsonbValue((state_ptr), (end_tok), NULL), JsonbValueToJsonb((state_ptr)->result))

#define gql_table_beginscan(rel, snapshot, nkeys, key) \
	table_beginscan((rel), (snapshot), (nkeys), (key), SO_NONE)
#define gql_table_beginscan_parallel(rel, pscan) \
	table_beginscan_parallel((rel), (pscan), SO_NONE)
#define gql_index_beginscan(heap_rel, index_rel, snapshot, nkeys, norderbys) \
	index_beginscan((heap_rel), (index_rel), (snapshot), NULL, (nkeys), (norderbys), 0)

static inline int32
numeric_int4_opt_error(Numeric num, bool *have_error)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	int32		res = numeric_int4_safe(num, have_error != NULL ? (Node *) &escontext : NULL);

	if (have_error != NULL)
		*have_error = escontext.error_occurred;
	return res;
}

static inline int64
numeric_int8_opt_error(Numeric num, bool *have_error)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	int64		res = numeric_int8_safe(num, have_error != NULL ? (Node *) &escontext : NULL);

	if (have_error != NULL)
		*have_error = escontext.error_occurred;
	return res;
}

static inline Numeric
numeric_add_opt_error(Numeric num1, Numeric num2, bool *have_error)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		res = numeric_add_safe(num1, num2, have_error != NULL ? (Node *) &escontext : NULL);

	if (have_error != NULL)
		*have_error = escontext.error_occurred;
	return res;
}

static inline Numeric
numeric_sub_opt_error(Numeric num1, Numeric num2, bool *have_error)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		res = numeric_sub_safe(num1, num2, have_error != NULL ? (Node *) &escontext : NULL);

	if (have_error != NULL)
		*have_error = escontext.error_occurred;
	return res;
}

static inline Numeric
numeric_mul_opt_error(Numeric num1, Numeric num2, bool *have_error)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		res = numeric_mul_safe(num1, num2, have_error != NULL ? (Node *) &escontext : NULL);

	if (have_error != NULL)
		*have_error = escontext.error_occurred;
	return res;
}

static inline Numeric
numeric_div_opt_error(Numeric num1, Numeric num2, bool *have_error)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		res = numeric_div_safe(num1, num2, have_error != NULL ? (Node *) &escontext : NULL);

	if (have_error != NULL)
		*have_error = escontext.error_occurred;
	return res;
}

static inline Numeric
numeric_mod_opt_error(Numeric num1, Numeric num2, bool *have_error)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		res = numeric_mod_safe(num1, num2, have_error != NULL ? (Node *) &escontext : NULL);

	if (have_error != NULL)
		*have_error = escontext.error_occurred;
	return res;
}
#else
typedef JsonbParseState *GqlJsonbState;
#define gql_finish_jsonb(state_ptr, end_tok) \
	JsonbValueToJsonb(pushJsonbValue((state_ptr), (end_tok), NULL))

#define gql_table_beginscan(rel, snapshot, nkeys, key) \
	table_beginscan((rel), (snapshot), (nkeys), (key))
#define gql_table_beginscan_parallel(rel, pscan) \
	table_beginscan_parallel((rel), (pscan))
#define gql_index_beginscan(heap_rel, index_rel, snapshot, nkeys, norderbys) \
	index_beginscan((heap_rel), (index_rel), (snapshot), NULL, (nkeys), (norderbys))
#endif

struct EState;
struct ExprContext;
struct ExprState;
struct RelationData;
struct TupleTableSlot;

typedef struct GqlRlsFilter
{
	bool		active;
	bool		deny_all;
	struct EState *estate;
	struct ExprContext *econtext;
	struct ExprState *qual;
} GqlRlsFilter;

extern bool gql_relation_rls_native_supported(Oid relid);
extern bool gql_graph_rls_native_supported(const char *graph);
extern void gql_open_rls_filter(struct RelationData *rel, GqlRlsFilter *filter);
extern bool gql_eval_rls_slot(GqlRlsFilter *filter, struct TupleTableSlot *slot);
extern void gql_close_rls_filter(GqlRlsFilter *filter);

#define GQL_QUERY_MAX_BYTES (2 * 1024 * 1024)
#define GQL_DDL_MAX_BYTES 65536
#define GQL_DDL_MAX_TYPES 64
#define GQL_DDL_MAX_PROPERTIES 64
#define GQL_ROOT_TYPE_SCHEMA "public"
#define GQL_QUERY_MAX_PARAMETER_BYTES 1048576
#define GQL_QUERY_MAX_COLUMNS 64
#define GQL_QUERY_MAX_INPUT_STAGES 64
#define GQL_QUERY_MAX_INPUT_COLUMNS (4 * GQL_QUERY_MAX_COLUMNS)
#define GQL_EXACT_QUOTIENT_SCALE 1000
#define GQL_RESULT_INPUT "pg_gql_result_input"
#define GQL_READ_INPUT "pg_gql_read_input"
#define GQL_WRITE_INPUT "pg_gql_write_input"
#define GQL_QUERY_MAX_FILTERS 32
#define GQL_FIXED_READ_MAX_FILTERS 256
#define GQL_QUERY_MAX_FILTER_NESTING 32
#define GQL_QUERY_MAX_PATH_NESTING 32
#define GQL_QUERY_MAX_SHARED_NODES 32
#define GQL_QUERY_MAX_UPDATES 32
#define GQL_QUERY_MAX_WRITE_TERMS 256
#define GQL_QUERY_MAX_RESULT_TERMS 512
#define GQL_QUERY_MAX_INLINE_EXISTS 512
#define GQL_QUERY_MAX_SCALAR_NESTING 32
#define GQL_QUERY_MAX_EDGE_TERMS 8
#define GQL_QUERY_MAX_PATTERNS 4
#define GQL_FIXED_READ_MAX_PATTERNS 128
#define GQL_FIXED_READ_MAX_EDGE_TERMS 128
#define GQL_FIXED_PACKED_WIDTH_THRESHOLD 128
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

#define GQL_STATUS_OMITTED_RESULT MAKE_SQLSTATE('0', '0', '0', '0', '1')
#define GQL_STATUS_MISSING_GRAPH MAKE_SQLSTATE('0', '1', 'G', '0', '3')
#define GQL_STATUS_NULL_ELIMINATED MAKE_SQLSTATE('0', '1', 'G', '1', '1')
#define GQL_STATUS_ARRAY_TRUNCATION MAKE_SQLSTATE('2', '2', '0', '2', 'F')
#define GQL_STATUS_NEGATIVE_LIMIT MAKE_SQLSTATE('2', '2', 'G', '0', '2')
#define GQL_STATUS_INVALID_VALUE_TYPE MAKE_SQLSTATE('2', '2', 'G', '0', '3')
#define GQL_STATUS_VALUES_NOT_COMPARABLE MAKE_SQLSTATE('2', '2', 'G', '0', '4')
#define GQL_STATUS_INVALID_DURATION MAKE_SQLSTATE('2', '2', 'G', '0', 'H')
#define GQL_STATUS_INVALID_CONSTRAINT MAKE_SQLSTATE('2', '2', 'G', '0', 'W')
#define GQL_STATUS_REFERENT_DELETED MAKE_SQLSTATE('2', '2', 'G', '1', '1')
#define GQL_STATUS_READ_ONLY_TRANSACTION MAKE_SQLSTATE('2', '5', 'G', '0', '3')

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

#define GQL_QUERY_MAX_ARGS (GQL_QUERY_MAX_INPUT_COLUMNS + GQL_QUERY_MAX_RESULT_TERMS + 2 * GQL_FIXED_READ_MAX_FILTERS + \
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
	GQL_EXPR_ELEMENT_REFERENCE,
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
	GQL_EXPR_EXISTS,
	GQL_EXPR_SOURCE_COLUMN,
	GQL_EXPR_COMPOUND
} GqlExprKind;

static inline bool
gql_is_group_member_kind(GqlExprKind kind)
{
	return kind == GQL_EXPR_PROPERTY || kind == GQL_EXPR_GRAPH_ID ||
		kind == GQL_EXPR_ELEMENT_ID || kind == GQL_EXPR_LABEL ||
		kind == GQL_EXPR_LABELS || kind == GQL_EXPR_LABELED;
}

typedef enum GqlAggregate
{
	GQL_AGG_COUNT,
	GQL_AGG_SUM,
	GQL_AGG_AVG,
	GQL_AGG_MIN,
	GQL_AGG_MAX,
	GQL_AGG_COLLECT_LIST,
	GQL_AGG_STDDEV_SAMP,
	GQL_AGG_STDDEV_POP,
	GQL_AGG_PERCENTILE_CONT,
	GQL_AGG_PERCENTILE_DISC
} GqlAggregate;

struct GqlPattern;
struct GqlLabelFilter;
struct GqlQuery;

typedef struct GqlExistsRun GqlExistsRun;

typedef struct GqlSubpath
{
	char	   *name;
	int			first_node;
	int			last_node;
	bool		yielded;
} GqlSubpath;

typedef struct GqlGraphRef
{
	const char *name;			/* NULL for an absent or unresolved graph. */
	const char *schema;
	Oid			session_graph;	/* Catalog identity of an unresolved initial graph. */
	Oid			reference_graph;	/* Catalog identity for issuing live element references. */
	Oid			auth_role;		/* Session principal, or InvalidOid for the explicit SQL API. */
	int			bare_position;	/* Unqualified regular name, possibly a binding. */
	int			current_position;	/* Explicit CURRENT_GRAPH, or zero. */
	bool		typed_properties;
	bool		has_edge_direction;
} GqlGraphRef;

typedef struct GqlNameSpan
{
	const char *start;
	int			bytes;
} GqlNameSpan;

/* Persisted in closed-graph CHECK expressions. Keep numeric tags stable. */
typedef enum GqlBoundKind
{
	GQL_BOUND_NONE = 0,
	GQL_BOUND_SIGNED = 1,
	GQL_BOUND_UNSIGNED = 2,
	GQL_BOUND_DECIMAL = 3,
	GQL_BOUND_LENGTH = 4,
	GQL_BOUND_UNSIGNED_DECIMAL = 5,
	GQL_BOUND_FLOAT32 = 6
} GqlBoundKind;

typedef struct GqlTypeBounds
{
	GqlBoundKind kind;
	int			lower;			/* Minimum length, decimal scale, or zero. */
	int			upper;			/* Maximum length, precision, or bit width. */
} GqlTypeBounds;

typedef struct GqlExpr
{
	GqlExprKind kind;
	char	   *variable;
	GqlNameSpan variable_span;
	char	   *property;
	GqlNameSpan property_span;
	const char *property_key_sql;	/* Occurrence-specific open property key. */
	char	   *alias;
	GqlNameSpan alias_span;
	struct GqlExpr *operand;
	struct GqlScalarExpr *percentile;
	struct GqlScalarExpr *compound;
	const struct GqlScalarExpr *case_selector;	/* Selector supplied to compiled simple CASE arms. */
	struct GqlScalarProgram *scalar_program;
	struct GqlQuery *exists_match;
	const char *exists_sql;
	List	   *exists_program_columns;	/* SQL columns captured by a compiled detached probe. */
	GqlExistsRun *exists_run;	/* Ordered probes using shared fixed plans. */
	const char *wide_result_sql;	/* Lazy SQL around compiled scalar spans. */
	const char *staged_input_sql;	/* Raw operand SQL evaluated on a qualified fixed row. */
	List	   *collection_types;	/* Private tags for heterogeneous non-scalar items. */
	bool		typed_extremum;	/* Carry the winning partition to IS TYPED. */
	bool		typed_collection;	/* Retain element tags for a consuming type test. */
	const GqlGraphRef *element_graph;
	const GqlGraphRef *group_graph;	/* Graph that supplied the member IDs. */
	const struct GqlQuery *select_input_owner;
	const struct GqlPattern *path;
	const struct GqlQuery *ambient_path_query;
	const GqlSubpath *subpath;
	const struct GqlRepeatedPath *repeat;
	List	   *group_members;	/* Distinct group bindings in a compound mapping. */
	List	   *group_broadcasts;	/* Distinct singleton bindings in a compound mapping. */
	int			scalar_hop;		/* One-based local edge slot of a deferred hop test. */
	List	   *scalar_inputs;	/* Raw operands of a deferred singleton expression. */
	struct GqlLabelFilter *label_filter;
	int			position;
	int			exists_program_batch;
	int			scalar_terms;	/* Scalar terms before discounting flat arms in RETURN. */
	int			variable_position;	/* Flagger position of a name inside a function call. */
	int			binding;
	int			source_column;	/* One-based column in select_input_owner, or zero. */
	int			witness_arg;
	int			group_edge_term;	/* Body position of a quantified edge group. */
	int			group_levels;	/* Parent repetition levels outside the leaf group. */
	int			group_column;	/* Position in the member tuple or broadcast header. */
	int			argument;
	Oid			type;
	Oid			member_type;
	GqlAggregate aggregate;
	bool		distinct;
	bool		checked_distinct;	/* Compare scalar operands using GQL value rules. */
	const struct GqlQuery *aggregate_owner; /* Parser scope before VALUE or LET folding. */
	bool		nested_value_expression;	/* Value boundary on a flattened reference or CAST. */
	bool		map_property;	/* Dynamic property_scalar, not a known framed string. */
	bool		order_key;		/* Direct sort expression, not a projected alias. */
	bool		having_input;	/* A private value of a grouped element. */
	bool		after_group_filter; /* A source expression evaluated after HAVING. */
	bool		group_key;		/* Projected value used to form an explicit group. */
	bool		horizontal;
	bool		elementwise;
	bool		row_scalar;
	bool		has_framed_inputs;
	bool		unit_scalar;	/* A scalar result containing a unit-table set function. */
	bool		has_horizontal_aggregate;	/* A compound scalar containing horizontal aggregates. */
	bool		compiled_unit_set;	/* A set function used by a wide unit scalar program. */
	bool		unit_sort_aggregate;	/* An input set function over a unit table. */
	bool		deferred_sort_key;	/* Evaluate this key after input qualification. */
	bool		staged_scalar_input;	/* Private input resolved by its scalar result. */
	bool		group_node;
	bool		cast_source_column; /* Recover a known aggregate operand type from JSONB. */
	bool		cast_map_property;	/* Explicit cast of a singleton property frame. */
	bool		group_frame;	/* A typed property read from a hydrated group row. */
	bool		group_broadcast;	/* A scalar operand, not a member of the group. */
	bool		nested_edge_group;
	bool		element_node;
	bool		element_id_result;	/* A conditional reference extremum used only by identity. */
	bool		path_from_rows;
	bool		label_node;
	bool		label_negated;
	bool		pattern_property;	/* Left operand of a property pair, bound to its pattern position. */
	bool		iteration_path;	/* Metadata on a slice of an enclosing iteration. */
	bool		outer_binding;	/* Read a term predicate's outer value from the path row. */
	bool		from_ambient;	/* Read an inherited EXISTS binding, which may be NULL. */
	bool		exists_run_member;	/* This test uses the preceding run's plan. */
	bool		exists_outlined;	/* Resolve now, plan the probe SQL at the point of use. */
	uint8		edge_endpoint;	/* 0 = id, 1 = source, 2 = target, 3 = directed-id for GQL_EXPR_GRAPH_ID. */
	bool		require_node;
	bool		require_edge;
	bool		has_edge_direction;
} GqlExpr;

#define GQL_TYPED_BOOL			(1u << 0)
#define GQL_TYPED_INT			(1u << 1)
#define GQL_TYPED_DEC			(1u << 2)
#define GQL_TYPED_FLOAT			(1u << 3)
#define GQL_TYPED_STRING		(1u << 4)
#define GQL_TYPED_BYTES			(1u << 5)
#define GQL_TYPED_DATE			(1u << 6)
#define GQL_TYPED_RECORD		(1u << 7)
#define GQL_TYPED_LIST			(1u << 8)
#define GQL_TYPED_PATH			(1u << 9)
#define GQL_TYPED_NODE			(1u << 10)
#define GQL_TYPED_EDGE			(1u << 11)
#define GQL_TYPED_GRAPH			(1u << 12)
#define GQL_TYPED_TABLE			(1u << 13)
#define GQL_TYPED_NULL			(1u << 14)
#define GQL_TYPED_LOCAL_TIME	(1u << 15)
#define GQL_TYPED_ZONED_TIME	(1u << 16)
#define GQL_TYPED_LOCAL_DATETIME (1u << 17)
#define GQL_TYPED_ZONED_DATETIME (1u << 18)
#define GQL_TYPED_DAY_TIME		(1u << 19)
#define GQL_TYPED_YEAR_MONTH	(1u << 20)
#define GQL_TYPED_DURATION		(GQL_TYPED_DAY_TIME | GQL_TYPED_YEAR_MONTH)
#define GQL_TYPED_TEMPORAL		(GQL_TYPED_DATE | GQL_TYPED_LOCAL_TIME | GQL_TYPED_ZONED_TIME | \
								 GQL_TYPED_LOCAL_DATETIME | GQL_TYPED_ZONED_DATETIME | GQL_TYPED_DURATION)
#define GQL_TYPED_PROPERTY_MASK	(GQL_TYPED_BOOL | GQL_TYPED_INT | GQL_TYPED_DEC | \
								 GQL_TYPED_FLOAT | GQL_TYPED_STRING | GQL_TYPED_BYTES | \
								 GQL_TYPED_TEMPORAL)
#define GQL_TYPED_ALL_NONNULL	(GQL_TYPED_PROPERTY_MASK | GQL_TYPED_RECORD | \
								 GQL_TYPED_LIST | GQL_TYPED_PATH | GQL_TYPED_NODE | \
								 GQL_TYPED_EDGE | GQL_TYPED_GRAPH | GQL_TYPED_TABLE)
#define GQL_TYPED_ANY			(GQL_TYPED_ALL_NONNULL | GQL_TYPED_NULL)

/*
 * Value types are independent of the SQL carrier. The family is one
 * GQL_TYPED_* constant. NULL also represents NOTHING when !nullable.
 * ANY is open, or has a normalized finite list of static alternatives.
 * Instances live in the caller's memory context. Never mutate a descriptor
 * after publishing it as an element, field or alternative of another type.
 */
typedef struct GqlValueType
{
	uint32		family;
	bool		nullable;
	bool		open;
	bool		group;
	bool		directed;
	GqlTypeBounds bounds;
	int			scale;			/* -1 when unknown. */
	int64		max_items;		/* -1 for an unbounded list, 0 for the empty list. */
	struct GqlValueType *element;
	List	   *fields;			/* GqlTypeField, ordered by field name. */
	List	   *members;		/* Union components or graph element types. */
	const char *constraint_sql;	/* Parsed source for a live reference parameter. */
	const char *type_name;		/* Unresolved standalone endpoint or element name. */
	List	   *labels;			/* Canonical label set of a constrained reference. */
	struct GqlValueType *source;
	struct GqlValueType *target;
} GqlValueType;

typedef struct GqlTypeField
{
	const char *name;
	GqlValueType *type;
} GqlTypeField;

typedef enum GqlCombinationMode
{
	GQL_COMBINE_STATIC,			/* §22.19 or §22.18 without GV65. */
	GQL_COMBINE_OPEN,			/* GV66 only. */
	GQL_COMBINE_CLOSED			/* GV67, retaining finite alternatives. */
} GqlCombinationMode;

extern GqlValueType *gql_value_type(uint32 family, bool nullable);
extern GqlValueType *gql_type_variant(GqlValueType *type, bool nullable);
extern GqlValueType *gql_numeric_type(Oid carrier, GqlTypeBounds bounds, int scale, bool nullable);
extern GqlValueType *gql_list_type(GqlValueType *element, int64 maximum, bool group, bool nullable);
extern GqlTypeField *gql_type_field(const char *name, GqlValueType *type);
extern GqlValueType *gql_record_type(List *fields, bool nullable);
extern GqlValueType *gql_reference_type(uint32 family, List *labels, GqlValueType *record,
									   GqlValueType *source, GqlValueType *target, bool directed);
extern GqlValueType *gql_graph_type(List *elements);
extern int	gql_type_precedence(const GqlValueType *a, const GqlValueType *b);
extern List *gql_order_types(List *types);
extern GqlValueType *gql_union_type(List *types);
extern GqlValueType *gql_combine_types(List *types, GqlCombinationMode mode);
extern GqlValueType *gql_type_component(GqlValueType *type, uint32 family);
extern uint32 gql_carrier_family(Oid oid);
extern Oid	gql_combined_carrier(Oid left, Oid right);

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
	GqlGraphRef *graph_value;
	char	   *parameter;
	Jsonb	   *literal;
	bytea	   *string_scalar;	/* A lossless UTF-8 literal or bound parameter. */
	bytea	   *byte_string;	/* Raw byte string literal for X'...'. */
	const char *occurrence_sql;	/* Literal supplied by a shared EXISTS run. */
	const char *literal_start;	/* Source span eligible for EXISTS plan sharing. */
	int			literal_bytes;
	Oid			bound_type;		/* Native typed parameter, including a declared NULL. */
	int			bound_exact_scale;
	Datum		bound_value;
	bool		bound_isnull;
	bool		bound_reference;
	bool		bound_parameter;
	bool		decimal_integer_literal;	/* Parsed as a decimal integer, without a point or exponent. */
	bool		approximate;
	bool		session_user;
	bool		boolean_null;
	bool		scalar_literal_slot;
	float8		float_value;
} GqlValue;

typedef struct GqlBoundParameter
{
	char		name[GQL_IDENTIFIER_BUFSIZE];
	GqlValue	value;
} GqlBoundParameter;

typedef struct GqlOrderKey
{
	GqlExpr    *expr;
	char	   *quoted_name;	/* A double-quoted candidate for a nested RETURN * alias. */
	int			column;
	bool		contains_aggregate;
	bool		descending;
	bool		nulls_first;
} GqlOrderKey;

typedef struct GqlPageCount
{
	GqlValue   *parameter;
	int64		literal;		/* -1 denotes an unsigned literal outside the bigint range. */
} GqlPageCount;

typedef struct GqlPageClause
{
	List	   *order_by;
	GqlPageCount *offset;
	GqlPageCount *limit;
	struct GqlPageClause *next;	/* Further working-table stages. */
} GqlPageClause;

static inline bool
gql_has_page(const GqlPageClause *page)
{
	return page->order_by != NIL || page->offset != NULL || page->limit != NULL;
}

typedef enum GqlPageCountError
{
	GQL_PAGE_COUNT_OK,
	GQL_PAGE_COUNT_NULL,
	GQL_PAGE_COUNT_TYPE,
	GQL_PAGE_COUNT_NEGATIVE,
	GQL_PAGE_COUNT_OVERFLOW
} GqlPageCountError;

typedef struct GqlResultWindow
{
	int64		offset;
	int64		limit;			/* -1 means unbounded. */
	GqlPageCountError offset_error;
	GqlPageCountError limit_error;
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
	int			height;
	struct GqlLabelExpr *left;
	struct GqlLabelExpr *right;
} GqlLabelExpr;

typedef struct GqlLabelWalkFrame
{
	GqlLabelExpr *expr;
	int			next_child;
} GqlLabelWalkFrame;

typedef struct GqlLabelWalk
{
	GqlLabelWalkFrame local[GQL_QUERY_MAX_FILTER_NESTING];
	GqlLabelWalkFrame *frames;
	int			depth;
} GqlLabelWalk;

extern void gql_label_walk_begin(GqlLabelWalk *walk, GqlLabelExpr *expr);
extern GqlLabelExpr *gql_label_walk_next(GqlLabelWalk *walk);
extern void gql_label_walk_end(GqlLabelWalk *walk);

typedef struct GqlLabelFilter
{
	List	   *names;
	/* Null for a plain node conjunction, a single edge label, or no constraint. */
	GqlLabelExpr *expr;
	const char *source_start;
	int			source_bytes;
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
	GQL_COMPARE_IS_TRUE,
	GQL_COMPARE_IS_NOT_TRUE,
	GQL_COMPARE_IS_FALSE,
	GQL_COMPARE_IS_NOT_FALSE,
	GQL_COMPARE_IS_UNKNOWN,
	GQL_COMPARE_IS_NOT_UNKNOWN,
	GQL_COMPARE_BOOLEAN
} GqlComparison;

static inline bool
gql_is_truth_test(GqlComparison comparison)
{
	return comparison >= GQL_COMPARE_IS_TRUE && comparison <= GQL_COMPARE_IS_NOT_UNKNOWN;
}

typedef struct GqlTest
{
	GqlExpr    *left;
	GqlExpr    *right_expr;
	GqlValue	right;
	GqlComparison comparison;
	int			argument;
	bool		inline_condition;
	bool		path_condition;	/* A parenthesized path filter sees completed groups. */
} GqlTest;

typedef enum GqlPredicateKind
{
	GQL_PREDICATE_TEST,
	GQL_PREDICATE_NOT,
	GQL_PREDICATE_AND,
	GQL_PREDICATE_OR,
	GQL_PREDICATE_XOR,
	GQL_PREDICATE_TRUTH_TEST
} GqlPredicateKind;

typedef enum GqlPredicateScope
{
	GQL_SCOPE_START,
	GQL_SCOPE_ENDPOINTS,
	GQL_SCOPE_PATH
} GqlPredicateScope;

typedef enum GqlBooleanOperand
{
	GQL_BOOL_INPUT_PROPERTY,
	GQL_BOOL_INPUT_NULL,
	GQL_BOOL_INPUT_JSON,
	GQL_BOOL_INPUT_FRAME,
	GQL_BOOL_INPUT_ARITHMETIC,
	GQL_BOOL_INPUT_PRODUCT,
	GQL_BOOL_INPUT_STRING_UNARY,
	GQL_BOOL_INPUT_STRING_SLICE,
	GQL_BOOL_INPUT_CONCAT,
	GQL_BOOL_INPUT_COALESCE,
	GQL_BOOL_INPUT_CASE,
	GQL_BOOL_INPUT_SIMPLE_CASE,
	GQL_BOOL_INPUT_CASE_OPERAND,
	GQL_BOOL_INPUT_NULLIF,
	GQL_BOOL_INPUT_PREDICATE,
	GQL_BOOL_INPUT_EXACT_RESULT,
	GQL_BOOL_INPUT_FLOAT_RESULT,
	GQL_BOOL_INPUT_SIGN,
	GQL_BOOL_INPUT_INDEXED_CASE,
	GQL_BOOL_INPUT_UNIT_SET,
	GQL_BOOL_INPUT_IDENTITY,
	GQL_BOOL_INPUT_EXACT_INTEGER,
	GQL_BOOL_INPUT_ADDITIVE_TERM,
	GQL_BOOL_INPUT_NUMERIC_PROPERTY,
	GQL_BOOL_INPUT_TERM_SIGN,	/* Sign applied to a factor after the term's NULL guard. */
	GQL_BOOL_INPUT_EXACT_LITERAL,
	GQL_BOOL_INPUT_MATCHED_PROPERTY,
	GQL_BOOL_PROGRAM_DISPATCH,	/* Header before an authorized scalar program. */
	GQL_BOOL_INPUT_EXISTS,
	GQL_BOOL_INPUT_RAW_JSON,
	GQL_BOOL_INPUT_JSON_PROPERTY,
	GQL_BOOL_INPUT_JSON_NUMERIC,
	GQL_BOOL_INPUT_JSON_STRING,
	GQL_BOOL_INPUT_JSON_RESULT,
	GQL_BOOL_INPUT_REFERENCE_CONSTANT,
	GQL_BOOL_INPUT_ELEMENT_REFERENCE,
	GQL_BOOL_INPUT_REFERENCE_PROPERTY,
	GQL_BOOL_INPUT_OPEN_NUMERIC,
	GQL_BOOL_INPUT_INTEGER_ADDITIONS,
	GQL_BOOL_INPUT_CAPTURED_ADDITIONS,
	GQL_BOOL_INPUT_OPEN_STRING,
	GQL_BOOL_INPUT_JSON_SCALAR,
	GQL_BOOL_INPUT_LAZY_ADDITIONS,
	GQL_BOOL_INPUT_CAPTURED_CONCAT,
	GQL_BOOL_PROGRAM_CHUNKS		/* Outer record fields are chunks, not captures. */
} GqlBooleanOperand;

#define GQL_DISPATCH_TOKEN_SIZE 16
#define GQL_INTEGER_ADDITION_BYTES (1 + sizeof(uint32))
#define GQL_INTEGER_ADDITION_SCALED 0x80
#define GQL_CAPTURED_ARITHMETIC_BYTES 2
#define GQL_MAX_CAPTURED_PRIMARIES (GQL_QUERY_MAX_RESULT_TERMS / 2)
/* The leading operand uses one slot, and roster and factor counts use one byte. */
#define GQL_MAX_CAPTURED_TERMS Min(GQL_MAX_CAPTURED_PRIMARIES - 1, UINT8_MAX)
#define GQL_MAX_CAPTURED_FACTORS GQL_MAX_CAPTURED_TERMS
/* A product's primary count can carry explicit positions in evaluation order. */
#define GQL_BOOL_TERM_ORDERED (UINT32_C(1) << 31)
#define GQL_BOOL_TERM_CAPTURED (UINT32_C(1) << 30)
#define GQL_BOOL_SIGN_NEGATE 0x01
#define GQL_BOOL_SIGN_CURE 0x02

typedef enum GqlUnitSetKind
{
	GQL_UNIT_SET_COUNT_ALL,
	GQL_UNIT_SET_COUNT,
	GQL_UNIT_SET_VALUE,
	GQL_UNIT_SET_AVG_EXACT,
	GQL_UNIT_SET_FLOAT_SUM_AVG
} GqlUnitSetKind;

typedef struct GqlPredicate
{
	GqlPredicateKind kind;
	GqlPredicateScope scope;
	int			scalar_terms;	/* Scalar terms before discounting flat arms. */
	int			boolean_properties; /* SQL expansion cost of a compilable property predicate. */
	int			last_boolean_binding;
	bool		folded_terms;
	bool		request_program;
	union
	{
		GqlTest		test;
		struct
		{
			struct GqlPredicate *left;
			struct GqlPredicate *right;
			GqlComparison truth_test;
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
	GQL_SCALAR_PROPERTY,
	GQL_SCALAR_CAST,
	GQL_SCALAR_NORMALIZE,
	GQL_SCALAR_NORMALIZED,
	GQL_SCALAR_CHAR_LENGTH,
	GQL_SCALAR_TRIM,
	GQL_SCALAR_UPPER,
	GQL_SCALAR_LOWER,
	GQL_SCALAR_LEFT,
	GQL_SCALAR_RIGHT,
	GQL_SCALAR_ADD,
	GQL_SCALAR_SUBTRACT,
	GQL_SCALAR_MULTIPLY,
	GQL_SCALAR_DIVIDE,
	GQL_SCALAR_CONCAT,
	GQL_SCALAR_COMPARE,
	GQL_SCALAR_IS_TEST,
	GQL_SCALAR_CASE,
	GQL_SCALAR_SIMPLE_CASE,
	GQL_SCALAR_CASE_OPERAND,
	GQL_SCALAR_COALESCE,
	GQL_SCALAR_NULLIF,
	GQL_SCALAR_NOT,
	GQL_SCALAR_AND,
	GQL_SCALAR_OR,
	GQL_SCALAR_XOR,
	GQL_SCALAR_NUMERIC_FUNC,
	GQL_SCALAR_BYTE_LENGTH,
	GQL_SCALAR_CONSTRUCTOR,
	GQL_SCALAR_FIELD,
	GQL_SCALAR_TYPED_TEST
} GqlScalarKind;

typedef enum GqlNumericFunc
{
	GQL_NUM_FUNC_ABS = 0,
	GQL_NUM_FUNC_MOD,
	GQL_NUM_FUNC_FLOOR,
	GQL_NUM_FUNC_CEIL,
	GQL_NUM_FUNC_SQRT,
	GQL_NUM_FUNC_SIN,
	GQL_NUM_FUNC_COS,
	GQL_NUM_FUNC_TAN,
	GQL_NUM_FUNC_COT,
	GQL_NUM_FUNC_SINH,
	GQL_NUM_FUNC_COSH,
	GQL_NUM_FUNC_TANH,
	GQL_NUM_FUNC_ASIN,
	GQL_NUM_FUNC_ACOS,
	GQL_NUM_FUNC_ATAN,
	GQL_NUM_FUNC_DEGREES,
	GQL_NUM_FUNC_RADIANS,
	GQL_NUM_FUNC_LN,
	GQL_NUM_FUNC_LOG,
	GQL_NUM_FUNC_LOG10,
	GQL_NUM_FUNC_EXP,
	GQL_NUM_FUNC_POWER
} GqlNumericFunc;

typedef enum GqlNormalForm
{
	GQL_NORMAL_NFC,
	GQL_NORMAL_NFD,
	GQL_NORMAL_NFKC,
	GQL_NORMAL_NFKD,
	GQL_NORMAL_UNSPECIFIED
} GqlNormalForm;

typedef enum GqlTrimMode
{
	GQL_TRIM_BOTH = 0,
	GQL_TRIM_LEADING,
	GQL_TRIM_TRAILING
} GqlTrimMode;

/* Element and field tests have their own nullability and union members. */
typedef struct GqlTypeTest
{
	const char *name;			/* NULL for a list element. */
	uint32		mask;
	bool		not_null;
	List	   *limits;
} GqlTypeTest;

/* A bounded or constructed member needs more than the family bit mask. */
typedef struct GqlTypedLimit
{
	GqlValueType *reference;	/* A constrained object, never a scalar bound. */
	bool		table;			/* Parse a table heading with the record grammar. */
	Oid			type;
	GqlTypeBounds bounds;
	List	   *fields;			/* RECORDOID, a list of GqlTypeTest. */
	GqlTypeTest *element;		/* ANYARRAYOID, NULL for any element. */
	int64		max_items;		/* Zero if no explicit cardinality limit. */
} GqlTypedLimit;

typedef struct GqlConstructorItem
{
	const char *name;
	struct GqlScalarExpr *value;
	int			column;			/* Input index, or -1 for a nested constructor. */
	GqlValueType *target;		/* Static partition before open-union normalization. */
} GqlConstructorItem;

typedef struct GqlScalarExpr
{
	GqlScalarKind kind;
	GqlTypeBounds bounds;
	struct GqlScalarExpr *left;
	struct GqlScalarExpr *right;
	struct GqlScalarExpr *otherwise;	/* Next WHEN, or ELSE. */
	GqlExpr    *reference;		/* Input reference, or compiled arms for a simple CASE. */
	const GqlGraphRef *property_graph;
	const char *property_name;
	const char *arithmetic_start;	/* Source token of an arithmetic operator. */
	const char *arithmetic_op_sql;	/* Operator supplied by a shared EXISTS run. */
	const char *arithmetic_program_sql;	/* Arithmetic bytecode supplied by a shared EXISTS run. */
	const bytea *arithmetic_steps;	/* Operators with immediate integers or captured operand indices. */
	const bytea *concat_steps;	/* Occurrences indexing the stable right operands. */
	struct GqlArithmeticProgramInputs *arithmetic_leaf_inputs;
	GqlNameSpan arithmetic_group;	/* Parenthesized operand, including delimiters. */
	GqlValue	value;
	Oid			type;
	int			position;
	int			argument;
	GqlComparison comparison;
	GqlNormalForm normal_form;
	GqlTrimMode trim_mode;
	GqlNumericFunc numeric_func;
	bool		single_char_trim;
	bool		byte_string_trim;
	GqlValueType *declared_type;	/* Common result of recursive type combination. */
	int			collection_tag;	/* 1-based index in the consuming COLLECT_LIST. */
	GqlTypeTest *assignment_test;	/* Consuming site of an inlined LET. */
	List	   *assignment_candidates;	/* §22.10 destinations for a runtime scalar. */
	List	   *assignment_bounds;	/* Ordered alternatives for a bounded LET assignment. */
	List	   *typed_limits;
	uint32		typed_mask;		/* Families admitted without a bound. */
	uint32		duration_family;	/* INTERVALOID alone loses the qualifier, even for zero. */
	uint32		object_family;	/* Graph/table identity before SQL JSONB conversion. */
	bool		typed_not_null;
	const GqlGraphRef *typed_graph;	/* Relation of a lowered element identity. */
	uint32		typed_element;	/* Element family retained when lowered to an ID. */
	int			captured_rhs_count;	/* Nonzero when right is a roster of captured operands. */
	uint16		concat_rhs_count;
	bool		nested_value_expression;	/* Parentheses. */
	bool		request_semantics;	/* Use GQL request typing and diagnostics. */
	bool		default_null_type;	/* Use nullable BOOLEAN for an untyped RETURN result. */
	bool		open_value;		/* Computed result returning a dynamic property scalar. */
	bool		union_result;	/* Alternatives with no single static result type. */
	GqlValueType *union_targets;	/* §22.18 SR 6, before adding dynamic arms. */
	bool		property_node;
	uint8		choice_carriers;	/* JSONB and result arms requiring a scalar frame. */
	bool		captured_lazy_rhs;
	bool		continues_conditional;	/* Next WHEN or COALESCE argument in this expression. */
	bool		assignment_leaf;	/* A constructor leaf with a typed destination. */
	bool		constructed_collection;
	List	   *constructor_items;	/* Original expressions before conversion to JSONB. */
	bool		value_subquery;
} GqlScalarExpr;

/* Last child in source order, including a flat conditional's continuation. */
static inline GqlScalarExpr *
gql_scalar_tail(const GqlScalarExpr *scalar)
{
	return scalar->otherwise != NULL ? scalar->otherwise : scalar->right;
}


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
	GqlNameSpan name_span;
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
	GqlNameSpan name_span;
	GqlLabelFilter labels;
	GqlPredicate *predicate;
	GqlPredicate *deferred_predicate;	/* Evaluated per edge of a complete candidate. */
	List	   *insert_properties;
	GqlEdgeDirection direction;
	bool		directed_only;	/* For either orientation, but not undirected. */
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
	GqlGraphRef *graph;
	int			position;
	const GqlSubpath *ambient_subpath; /* Slice of the inherited path, if any. */
	const struct GqlPattern *ambient_path;	/* Same-name inherited path checked at this clause. */
	const struct GqlQuery *ambient_path_query;
	const GqlExpr *ambient_column;
	GqlPathMode path_mode;
	List	   *alternatives;	/* Intact GqlPattern branches sharing endpoint bindings. */
	bool		multiset;		/* Keep duplicate paths for |+|. */
	List	   *local_modes;	/* GqlPathModeRange entries in flattened positions. */
	List	   *subpaths;		/* GqlSubpath entries in the same positions. */
	List	   *repeat_scopes;	/* Outer path's repetitions in control order. */
	List	   *scalar_filters; /* Inline conditions evaluated on visible fixed candidates. */
	GqlPathSelector selector;
	int64		selector_count;
	GqlNodePattern *nodes;
	/* A non-null repeat occupies one outer term in place of its edge. */
	GqlEdgePattern *edges;
	struct GqlRepeatedPath **repeats;
	bool		has_outer_node;
	bool		regular_unbounded_walk;
	int			nedges;
	int			term_capacity;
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

typedef struct GqlMatchClause
{
	int			end;			/* Exclusive pattern index. */
	GqlMatchMode mode;
	GqlPredicate *where;
	bool		optional;
	bool		has_scalar_where;
	bool		observe_candidate_warnings;
	GqlPageClause page_after;
} GqlMatchClause;

typedef enum GqlSessionClose
{
	GQL_SESSION_KEEP,
	GQL_SESSION_CLOSE_AFTER_QUERY,
	GQL_SESSION_CLOSE_ONLY
} GqlSessionClose;

typedef enum GqlCompositeOp
{
	GQL_COMPOSITE_NONE = 0,
	GQL_COMPOSITE_UNION_DISTINCT,
	GQL_COMPOSITE_UNION_ALL,
	GQL_COMPOSITE_UNION_MAX,
	GQL_COMPOSITE_EXCEPT_DISTINCT,
	GQL_COMPOSITE_EXCEPT_ALL,
	GQL_COMPOSITE_INTERSECT_DISTINCT,
	GQL_COMPOSITE_INTERSECT_ALL,
	GQL_COMPOSITE_OTHERWISE
} GqlCompositeOp;

typedef struct GqlCompositeStep
{
	GqlCompositeOp op;
	struct GqlQuery *right;
} GqlCompositeStep;

typedef struct GqlForItem
{
	char	   *variable;
	GqlNameSpan variable_span;
	GqlScalarExpr *element;
} GqlForItem;

typedef struct GqlForOrdinality
{
	char	   *variable;
	GqlNameSpan variable_span;
	bool		is_offset;
	int64		ordinal;
} GqlForOrdinality;

typedef enum GqlSessionEditKind
{
	GQL_SESSION_PARAMETER,
	GQL_SESSION_GRAPH,
	GQL_SESSION_HOME,
	GQL_SESSION_CURRENT,
	GQL_SESSION_GRAPH_REF,
	GQL_SESSION_TABLE_REF,
	GQL_SESSION_RESET_GRAPH
} GqlSessionEditKind;

typedef struct GqlSessionEdit
{
	GqlSessionEditKind kind;
	char	   *target;			/* Parameter to bind instead of changing the working graph. */
	char	   *name;			/* NULL resets all parameters. */
	Jsonb	   *literal;		/* NULL removes this name. */
	bool		if_absent;
} GqlSessionEdit;

typedef struct GqlQuery
{
	const char *source;
	List	   *composite_steps;
	List	   *for_ordinalities;
	const char *procedure_start;	/* Source span of an EXISTS operand. */
	int			procedure_bytes;
	int			exists_bodies;	/* Includes this body and all nested EXISTS. */
	bool		implicit_exists_result;
	bool		omitted_result;
	bool		session_command_only;
	bool		session_reset_seen;
	bool		has_for_statement;
	List	   *graph_values;
	const char *use_graph;
	bool		use_home_graph;
	List	   *session_edits;
	char	   *session_set_tz;
	GqlSessionClose session_close;
	GqlGraphRef incoming_graph;	/* Before this branch's USE. */
	GqlGraphRef working_graph;
	bool		next_input;
	struct GqlQuery *select_input;
	GqlGraphRef *select_input_graph;
	const struct GqlQuery *ambient_query;
	const struct GqlQuery *aggregate_parent; /* Correlated group declarations during parsing. */
	int			ambient_pattern_end;
	int			exists_depth;
	GqlPattern *patterns;
	int			npatterns;
	int			pattern_capacity;
	int			written_edges;
	bool		batched_fixed_match;
	GqlMatchClause *match_clauses;
	int			nmatch_clauses;	/* Zero for an unstaged standalone MATCH. */
	int			match_clause_capacity;
	bool		optional_chain;
	bool		has_match_pages;
	bool		optional_match; /* Standalone OPTIONAL MATCH. */
	bool		is_select;
	bool		select_without_from;	/* NEXT can still supply a working table. */
	bool		distinct;
	bool		has_path_selection;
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
	bool		has_row_scalar;
	bool		has_result_exists;
	bool		has_hybrid_result;
	bool		has_deferred_sort_keys;
	bool		batched_input_order;
	bool		has_hydrated_projection;
	bool		has_group_where;
	bool		has_scalar_where;	/* Fixed read with staged inline or clause conditions. */
	bool		detach_delete;
	bool		batch_quantified_mutation;
	GqlMatchMode match_mode;
	GqlMutation mutation;
	GqlInsert  *insert;
	List	   *delete_targets;
	List	   *projections;
	int			return_star_position;	/* Zero for explicit projections. */
	GqlGrouping grouping;
	List	   *group_by;
	GqlExpr    *select_having;
	GqlPageClause initial_page;
	GqlPageClause input_page;
	GqlPageClause result_page;
	bool		clause_predicate; /* MATCH WHERE is evaluated after path selection. */
	bool		scoped_paths;	/* SQL handles the path stream within this query. */
	unsigned int path_dependencies[GQL_QUERY_MAX_PATTERNS];
	int			active_pattern;
	bool		joined_paths;
	List	   *deferred_pattern_filters;
	List	   *path_filters[GQL_QUERY_MAX_PATTERNS];
	GqlPredicate *where;
	GqlPredicate *select_where;	/* Evaluated after the SELECT source, including NULL extension. */
	List	   *updates;
} GqlQuery;

/* Scoped paths have already been filtered, sorted and paged in SQL.
 * Only the separate path executor needs a projection sort or cast buffer. */
static inline bool
gql_streams_paths(const GqlQuery *query)
{
	return query->quantified && !query->scoped_paths;
}

static inline bool
gql_has_path_selection(const GqlQuery *query)
{
	return query->has_path_selection;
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
		(query->scoped_paths || query->working_graph.typed_properties || query->batch_quantified_mutation ||
		 (query->insert != NULL && query->unbounded) ||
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
	const char *start_label;
	const char *end_label;
	const char *edge_label;
	double		start_work;
	double		end_work;
	Oid			graphid;
	Oid			array_type;
	Oid			nodes_oid;
	Oid			nodes_index_oid;
	Oid			edges_oid;
	Oid			outgoing_index_oid;
	Oid			incoming_index_oid;
	GqlEdgeDirection direction;
	int			start_arg;
	int			end_arg;
	int			endpoint_nargs;
	int			expand_nargs;
	int			result_base;
	int			length_arg;
	int			history_nargs;
	bool		branch_by_edge;
	bool		layered_walk;
	bool		direct_scan;
	bool		direct_project;
} GqlShortestPlan;

typedef enum GqlFixedCountKind
{
	GQL_FIXED_COUNT_STAR,
	GQL_FIXED_COUNT_SHARED_LEAF,
	GQL_FIXED_COUNT_LEAF,
	GQL_FIXED_COUNT_CHAIN
} GqlFixedCountKind;

typedef struct GqlFixedCountSpoke
{
	const char *edge_label;
	const char *leaf_label;
	bool		incoming;
} GqlFixedCountSpoke;

typedef struct GqlFixedCountPlan
{
	GqlFixedCountKind kind;
	Oid			nodes_oid;
	Oid			edges_oid;
	int			nspokes;
	GqlFixedCountSpoke spokes[GQL_QUERY_MAX_EDGE_TERMS];
	const char *leaf_edge_label;
	const char *middle_edge_label;
	const char *closing_edge_label;
	const char *leaf_node_label;
	const char *left_inner_label;
	const char *right_inner_label;
	bool		leaf_is_source;
	bool		middle_outgoing;
	bool		exclude_equal_leaves;
	int			chain_nedges;
	const char *chain_node_labels[GQL_QUERY_MAX_EDGE_TERMS + 1];
	const char *chain_edge_labels[GQL_QUERY_MAX_EDGE_TERMS];
	bool		chain_outgoing[GQL_QUERY_MAX_EDGE_TERMS];
	int			leaf_nedges;
	const char *anchor_node_label;
	const char *joint_node_label;
	const char *key_node_label;
	const char *key_edge_label;
	const char *key_property;
	bool		leaf_to_anchor;
	bool		anchor_to_joint;
	bool		to_key;
	int			key_col;
	int			count_col;
	int			entity_col;
	int			norder_keys;
	int			order_col[3];
	bool		order_desc[3];
	bool		order_nulls_first[3];
} GqlFixedCountPlan;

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

typedef struct GqlExistsFragment
{
	const char *sql;
	List	   *read_batches;
	Oid		   *types;
	Datum	   *values;
	char	   *nulls;
	int			nargs;
	int			occurrence_arg;
	int			first_capture;
	bool		wide_fixed_match;
} GqlExistsFragment;

typedef enum GqlPackedLane
{
	GQL_PACKED_NODES,
	GQL_PACKED_EDGES,
	GQL_PACKED_INCARNATIONS,
	GQL_PACKED_LEFT,
	GQL_PACKED_RIGHT,
	GQL_PACKED_LANES
} GqlPackedLane;

typedef struct GqlFixedProductStep
{
	int			node_slot;
	int			edge_slot;
	int			prior_node;		/* First step for a reused node, or -1. */
	int			prior_edge;		/* First step for a reused physical edge, or -1. */
	int			prior_match;	/* First step for a reused edge slot, or -1. */
	int			input_node;		/* One-based offset in the packed inputs, or zero. */
	int			input_edge;
	bytea	   *node_filter;
	bytea	   *edge_filter;
	GqlEdgeDirection direction;
	bool		root;
	bool		dependent;		/* This path reads a binding from a preceding path. */
	bool		directed_only;
	bool		node_labels;
	bool		node_properties;
	bool		node_incarnation;
	bool		edge_label;
	bool		edge_properties;
	bool		edge_incarnation;
} GqlFixedProductStep;

typedef struct GqlFixedProduct
{
	const GqlGraphRef *graph;
	GqlFixedProductStep *steps;
	Bitmapset  *input_nodes;
	Bitmapset  *input_edges;
	int			nsteps;
	int			width;
	int			input_width;	/* Packed predecessor slots plus enclosing captures. */
	bool		reuses_nodes;
	bool		incarnations;
	bool		oriented;
} GqlFixedProduct;

typedef struct GqlQueryPlan
{
	char	   *sql;
	struct GqlQueryPlan *next_initial_page;
	List	   *read_batches;		/* Fixed read SQL before the final cursor. */
	char	   *result_sql;
	const char *graph;			/* PostgreSQL storage schema. */
	const char *graph_name;		/* Decoded GQL name for returned elements. */
	List	   *exists_label_inputs;	/* Per-filter SQL labels for the current probe. */
	const struct GqlQueryPlan *exists_label_parent;
	Jsonb	   *parameters;
	struct GqlQueryPlan *argument_plan;	/* Nested SQL uses the enclosing statement's parameters. */
	Oid			graphid_array;
	int			result_args;	/* Offset of the final cursor's arguments. */
	List	   *result_inputs;	/* RETURN projections, hidden result keys, input sort keys. */
	List	   *deferred_result_inputs;	/* Wide fixed RETURN operands kept out of the target list. */
	List	   *write_witness_inputs;	/* Path and group inputs for write property expressions. */
	bool		late_select_exists;	/* Restore aliases at the final SELECT projection. */
	bool		group_condition_exists; /* Restore aliases while evaluating HAVING. */
	int			nresult_inputs;	/* Excludes input sort keys. */
	char	   *mutation_match_sql;
	char	   *detach_sql;
	char	   *write_page_sql;
	int			mutation_ids_arg;
	int			mutation_limit_arg;
	int			path_budget_arg;
	int			scope_budget_arg;
	int			alternative_budget_arg;	/* Cap the input to path-union ranking. */
	int			counted_leaf;	/* One-based edge position, or zero. */
	bool		counted_pair;
	bool		index_edge_labels;	/* Matched edge columns use deterministic collations. */
	bool		nullable_match;
	bool		nested_fixed;
	bool		buffer_exists_pages;	/* An outlined probe can run detached page batches. */
	const char *initial_match_limit;	/* Nested seed guard before a detached MATCH stage. */
	bool		has_nullable_set_function;	/* This plan or a subquery can warn on NULL set operands. */
	const char *exists_row_guard;
	const char *exists_occurrence_guard;
	const char *exists_scan_guard;
	struct GqlQueryPlan *dispatch_owner;	/* Owning request when this is a fragment's argument plan. */
	List	   *exists_batches;	/* Lists of GqlExistsFragment, in dispatch order. */
	List	   *initial_page_batches;	/* Ordered fragment sequences for nested unit tables. */
	List	   *fixed_products;	/* Keyed scans for wide fixed scopes, in dispatch order. */
	List	   *matched_property_graphs;	/* Validated GqlGraphRef entries, in bytecode order. */
	bytea	   *dispatch_token;
	int			dispatch_token_arg;
	int			inline_exists_bodies;
	bool		exists_subtree_reserved;
	bool		empty_initial_input;
	bool		unit_return_aggregates;
	List	   *projected_order;	/* Keys evaluated after SELECT has produced its aliases. */
	List	   *order_inputs;	/* Private sort inputs, available only without DISTINCT. */
	int			unit_having_column;	/* §14.12 SR 16, hidden result of the first RETURN. */
	bool		grouped_result;
	bool		has_staged_scalar;
	bool		wide_fixed_match;	/* Internal SQL includes a fixed request over 64 edge terms. */
	bool		apply_result_window;	/* Drain the cursor and page in the executor. */
	bool		reverse_cycle;
	char	   *unrolled_sql;
	bool		defer_page_errors;
	bool		runtime_page_errors;	/* Evaluate counts only when the nested read runs. */
	bool		request_semantics;
	bool		typed_write;	/* Fixed request assignments to native-typed-v3. */
	bool		compile_matched_values;	/* Request result programs may use identities and read properties. */
	bool		compile_matched_json;	/* JSONB selections keep their own result carrier. */
	bool		compile_exists_probes;	/* Hybrid result programs with working-row capture. */
	bool		program_literals;	/* Temporary literal table for bytecode compilation. */
	GqlPageCountError page_count_error;
	const char *page_count_clause;
	GqlShortestPlan *shortest;
	GqlFixedCountPlan *fixed_count;
	GqlInsertPlan *insert;
	GqlResultWindow input_window;
	GqlResultWindow window;
	bool		grow_arguments;	/* Fixed ambient requests can have wide SQL-only sorts. */
	HTAB	   *bound_parameter_slots;
	int			nargs;
	int			arg_capacity;
	Oid		   *types;
	Datum	   *values;
	char	   *nulls;
} GqlQueryPlan;

typedef struct GqlPropertyType
{
	const char *name;
	Oid			type;
	GqlTypeBounds bounds;
	bool		required;
} GqlPropertyType;

typedef struct GqlEndpointType
{
	GqlValueType *property_record;	/* Inline endpoint in a reference type. */
	const char *name;
	List	   *labels;		/* Canonical final set after endpoint resolution. */
	List	   *key_labels;
	bool		has_implication;
} GqlEndpointType;

static inline bool
gql_typed_endpoint(const GqlEndpointType *endpoint)
{
	/* A name or implication can resolve to the empty set; () is unrestricted. */
	return endpoint->name != NULL || endpoint->labels != NIL || endpoint->has_implication ||
		endpoint->property_record != NULL;
}

typedef struct GqlElementType
{
	bool		undirected;		/* Read-only edge constraint. */
	const char *name;		/* Optional name of a node or edge type. */
	const char *alias;		/* Local endpoint reference when explicitly declared. */
	List	   *labels;		/* Canonical final set; edges have one label. */
	List	   *key_labels;	/* Explicit key set of a label implication, or NIL. */
	List	   *properties;
	GqlValueType *property_record;	/* §22.20 SR 3, closed and non-null. */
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
	GQL_DROP_GRAPH_TYPE,
	GQL_CREATE_SCHEMA,
	GQL_DROP_SCHEMA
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
	const char *source;
	const char *name;
	GqlGraphTypeName type;
	GqlGraphTypeName copy_from;
	const char *like_graph;
	const char *copy_of_graph;
	List	   *node_types;
	List	   *edge_types;
} GqlGraphDdl;

extern bool gql_type_bounds_match(Datum value, Oid type, GqlTypeBounds bounds);
extern GqlTypeTest *gql_compile_type_test(GqlValueType *type);
extern GqlScalarExpr *gql_assign_let_value(GqlScalarExpr *expr, GqlValueType *target, const char *name);
extern GqlValueType *gql_parse_element_constraint(const char *source);
extern void gql_emit_element_constraint(StringInfo sql, const GqlGraphRef *graph, const GqlValueType *type);
extern GqlGraphDdl *gql_stored_declaration(const char *name);

extern Jsonb *gql_session_literal(const char *name);
extern Oid gql_session_graph_parameter(const char *name);
typedef bool (*GqlBindingTest) (const char *name, const void *context);
extern bool gql_expr_uses_binding(const GqlExpr *expr, GqlBindingTest test, const void *context,
								  bool descend);
extern GqlQuery *gql_parse_query(const char *source, Jsonb *json_parameters, HTAB *bound_parameters,
								bool request_syntax);
extern GqlGraphDdl *gql_parse_graph_ddl(const char *source);
extern List *gql_parse_graph_ddl_sequence(const char *source);
extern bool gql_is_open_graph_ddl_sequence(const List *statements);
extern bool gql_request_starts_graph_ddl(const char *source);
extern const char *gql_check_catalog_request_syntax(const char *source);
extern bool gql_claim_catalog_request(void);
extern bool gql_record_request_warning(int sqlstate);
extern int gql_status_detail(int status);
extern Numeric gql_request_exact_quotient(Numeric left, Numeric right);
extern const char *gql_resolve_graph_storage(const char *name);
extern Oid gql_graph_catalog_id(const char *name);
extern bool gql_resolve_graph_identity(Oid graph, GqlGraphRef *ref);
extern GqlGraphRef gql_validate_query_graph(const char *name, bool writable, Oid auth_role);
extern void gql_resolve_session_graph(GqlGraphRef *ref);
struct _SPI_plan;

extern const GqlQueryPlan *gql_active_scalar_dispatch(const char *token);
extern Datum gql_read_reference_property(const bytea *value, text *key, bool *isnull);
extern bool gql_run_exists_values(const GqlExistsFragment *fragment, const Datum *fields,
								  const bool *missing, struct _SPI_plan **stmt);
extern const char *gql_home_graph_name(Oid role);
extern void gql_emit_identifier(StringInfo out, const char *name);
extern bool gql_legacy_return_grouping;
extern bool gql_legacy_select_grouping;
extern bool gql_legacy_vertical_subexpressions;
extern bool gql_typed_open_graphs;
extern bool gql_allow_long_identifiers;
extern bool gql_allow_double_minus_comments;
extern void gql_init_query(void);
extern GqlQueryPlan *gql_plan_initial_page(const GqlQuery *query, const GqlGraphRef *working,
										  Jsonb *parameters, bool *empty);
extern void gql_check_page_counts(const GqlQueryPlan *plan);
extern Oid gql_compatible_request_projection_type(const GqlExpr *expr);
extern GqlQueryPlan *gql_plan_query(GqlQuery *query, const GqlGraphRef *working, Jsonb *parameters,
								  bool empty_initial_input, bool chunk_expand, bool shortest_bfs,
								  bool layer_expand, bool fixed_cycle_count, bool fixed_leaf_count,
								  TupleDesc request_result);
extern bool gql_execute_shortest(GqlQuery *query, GqlQueryPlan *plan, int max_states, int *states,
								 void (*emit) (HeapTuple, TupleDesc, void *), void *emit_data);
extern const char *gql_aggregate_name(GqlAggregate aggregate);
extern const char *gql_normal_form_name(GqlNormalForm form);
extern Oid gql_property_type(const char *name);
extern const char *gql_property_sql_type(Oid type);
extern Datum gql_cast_property(Jsonb *value, Oid type, bool *isnull, bool request);
extern Jsonb *gql_property_frame_to_jsonb(Datum value);
extern bool gql_float_literal_exceeds_max(const char *decimal, float8 rounded);
extern Jsonb *gql_float_to_jsonb(float8 value);

#endif
