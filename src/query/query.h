/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_QUERY_H
#define PG_GQL_QUERY_H

/* The WP harness supplies declarations for opaque PostgreSQL types.
 * These helpers never access their representation. */
#ifndef __FRAMAC__
#include "access/htup.h"
#include "access/tupdesc.h"
#include "catalog/pg_type_d.h"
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
#endif /* !__FRAMAC__ */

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

struct RowSecurityPolicy;
extern bool gql_rls_policy_applies_to_role(const struct RowSecurityPolicy *policy, Oid roleid);
extern bool gql_relation_rls_native_supported(Oid relid);
extern bool gql_graph_rls_native_supported(const char *graph);
extern void gql_open_rls_filter(struct RelationData *rel, GqlRlsFilter *filter);
extern bool gql_eval_rls_slot(GqlRlsFilter *filter, struct TupleTableSlot *slot);
extern void gql_close_rls_filter(GqlRlsFilter *filter);

/* §§21.1, 21.3. Internal slots have local scope. Their storage
 * keys are not GQL spellings. U+0001 is forbidden even in a delimited
 * identifier or a typed parameter name. */
#define GQL_PRIVATE_PREFIX "\001"

// codeql[cpp/commented-out-code]
/*@ requires name == \null || \valid_read(name); // @{
    assigns \nothing; // @{
    ensures \result <==> name != \null && name[0] != 1; // @{
*/
static inline bool
gql_visible_binding_name(const char *name)
{
	return name != NULL && name[0] != '\001';
}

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

/* SQL execution uses one marker for scales it cannot apply. Keep the
 * actual scale, when known, in the GQL declaration. */
#define GQL_EXACT_SCALE_OUT_OF_RANGE (GQL_MAX_EXACT_SCALE + 1)
/* Private exact values support the full scale of the declaration. */
#define GQL_MAX_DECLARED_EXACT_SCALE (INT64_MAX - GQL_MAX_EXACT_INTEGER_DIGITS)
#define GQL_MAX_WIDE_EXACT_SCALE GQL_MAX_DECLARED_EXACT_SCALE
#define GQL_UNKNOWN_EXACT_SCALE INT64_MAX

typedef struct GqlExactScale
{
	int64		value;
	char	   *sql;		/* If set, a per-occurrence scale instead of value. */
} GqlExactScale;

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

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures selector == GQL_SELECT_ANY_SHORTEST ==> \result == 1; // @{
    ensures selector == GQL_SELECT_ANY_PATHS || selector == GQL_SELECT_COUNTED_SHORTEST ==> \result == count; // @{
    ensures selector != GQL_SELECT_ANY_SHORTEST && selector != GQL_SELECT_ANY_PATHS &&
            selector != GQL_SELECT_COUNTED_SHORTEST ==> \result == -1; // @{
*/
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

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> GQL_EXPR_PROPERTY <= kind <= GQL_EXPR_LABELED; // @{
*/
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

/* A metadata OID alone can outlive its referent in a long-lived session. */
#define GQL_GRAPH_INSTANCE_BYTES 16
typedef struct GqlGraphIdentity
{
	Oid			metadata;
	char		instance[2 * GQL_GRAPH_INSTANCE_BYTES + 2];	/* Optional mapped-site prefix and NUL. */
} GqlGraphIdentity;

typedef struct GqlGraphRef
{
	const char *name;			/* NULL for an absent or unresolved graph. */
	const char *schema;
	GqlGraphIdentity session_graph;	/* Unresolved initial graph. */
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
	struct GqlValueType *property_type; /* §20.11. Common closed element property. */
	struct GqlValueType *sort_reference_type;	/* Bound element type retained during ID lowering. */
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
	Oid			temporal_distinct_type;	/* Type of a projected temporal comparison key. */
	GqlTypeBounds property_bounds;	/* Numeric domain of a closed graph property behind JSONB. */
	GqlAggregate aggregate;
	bool		distinct;
	int			sort_repeats;	/* Additional terminal aggregate occurrences sharing this input. */
	bool		checked_distinct;	/* Compare scalar operands using GQL value rules. */
	const struct GqlQuery *aggregate_owner; /* Parser scope before VALUE or LET folding. */
	bool		nested_value_expression;	/* Value boundary on a flattened reference or CAST. */
	bool		direct_property_source; /* Flagger provenance for a written variable property lookup. */
	bool		property_exists;	/* §19.13 tests membership, including an explicit NULL. */
	bool		property_map_input; /* PROPERTY_EXISTS on a framed property map. */
	bool		map_property;	/* Dynamic property_scalar, not a known framed string. */
	bool		resolved_numeric;	/* Source column retains an arithmetic result domain. */
	bool		composite_bare_null; /* All accumulated set arms supply a bare NULL. */
	bool		property_float;	/* A closed FLOAT32 or FLOAT64 property stored as JSONB. */
	bool		order_key;		/* Direct sort expression, not a projected alias. */
	bool		having_input;	/* A private value of a grouped element. */
	bool		after_group_filter; /* A source expression evaluated after HAVING. */
	bool		group_key;		/* Projected value used to form an explicit group. */
	bool		horizontal;
	bool		elementwise;
	bool		row_scalar;
	bool		zoned_frame;	/* NEXT carries local spelling and displacement as JSONB. */
	bool		constructor_row_sensitive; /* Keep warning evaluation correlated to the input row. */
	bool		publishes_match_reference; /* Private carrier beside the public input image. */
	bool		select_input_reference; /* Read that carrier instead of the public image. */
	bool		private_reference_result; /* Internal result paired with an element image. */
	bool		temporal_distinct_frame;	/* Fixed constructor frame with instant keys. */
	bool		frame_projection;	/* Internal NEXT column retaining dynamic field tags. */
	bool		projected_temporal_scalar; /* SELECT input uses a tagged scalar. */
	const struct GqlScalarExpr *frame_layout;	/* Shared leaf positions for framed constructor choices. */
	bool		has_framed_inputs;
	bool		unit_scalar;	/* A scalar result containing a unit-table set function. */
	bool		has_horizontal_aggregate;	/* A compound scalar containing horizontal aggregates. */
	bool		compiled_unit_set;	/* A set function used by a wide unit scalar program. */
	bool		unit_sort_aggregate;	/* An input set function over a unit table. */
	bool		aggregate_binding_id; /* Aggregate reads a reference as its local ID. */
	bool		unit_extremum;	/* MIN or MAX over a unit table. */
	bool		unit_numeric_reduction;	/* SUM or AVG over a unit table. */
	bool		deferred_sort_key;	/* Evaluate this key after input qualification. */
	bool		staged_scalar_input;	/* Private input resolved by its scalar result. */
	bool		group_node;
	bool		cast_source_column; /* Recover a known aggregate operand type from JSONB. */
	bool		cast_map_property;	/* Explicit cast of a singleton property frame. */
	bool		hop_integer_cast;	/* Signed integer CAST on an open quantified hop. */
	bool		group_frame;	/* A typed property read from a hydrated group row. */
	bool		group_broadcast;	/* A scalar operand, not a member of the group. */
	bool		nested_edge_group;
	bool		element_node;
	const GqlGraphRef *identity_graph;	/* Owner of a GRAPH_ID operand. */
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
	bool		deferred_exact_scale;	/* Arithmetic union has an unresolved exact scale. */
	int64		deferred_scale_limit;	/* Upper bound across all exact alternatives, or zero if unknown. */
	int64		scale;			/* -1 when unknown. */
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

/* §4.12. The primary base of a reference is distinct from that of the
 * object it denotes. Objects themselves never inherit nullable references'
 * nullability. One primary base can span several storage families. */
typedef enum GqlTypeClass
{
	GQL_PREDEFINED_TYPE,
	GQL_CONSTRUCTED_TYPE,
	GQL_DYNAMIC_TYPE,
	GQL_IMMATERIAL_TYPE
} GqlTypeClass;

typedef struct GqlTypeBase
{
	uint32		families;
	GqlTypeClass kind;
	const char *name;
	const char *preferred;		/* NULL if further parameters determine it. */
	const char *object_base;	/* References only. */
} GqlTypeBase;

/* §4.12.6 ID085, §21.2 IA014. The minimum profile does not select GV71. */
#define GQL_DEFAULT_NULL_OID BOOLOID
extern GqlValueType *gql_null_static_type(void);
extern const GqlTypeBase *gql_type_base(uint32 family);
extern GqlValueType *gql_scalar_property_type(void);

/* §§4.16.2–3. The preferred name is a keyword. A Boolean has no
 * length parameters, represented here by -1 for both fields. */
typedef struct GqlSimpleDescriptor
{
	const char *base;
	const char *preferred;
	int			minimum;
	int			maximum;
	bool		nullable;
} GqlSimpleDescriptor;

/* §4.16.5.1. Derive these attributes from the normalized GQL type,
 * independently of the SQL carrier. Decimal names are parameterized
 * by precision and scale. No change to persisted GqlTypeBounds tags. */
typedef struct GqlNumericDescriptor
{
	const char *base;
	const char *preferred;
	int			radix;
	int64		precision;
	int64		scale;
	bool		nullable;
} GqlNumericDescriptor;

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
extern GqlValueType *gql_numeric_type(Oid carrier, GqlTypeBounds bounds, int64 scale, bool nullable);
extern bool gql_simple_descriptor(const GqlValueType *type, GqlSimpleDescriptor *result);
extern const char *gql_numeric_name(const GqlValueType *type);
extern bool gql_numeric_descriptor(const GqlValueType *type, GqlNumericDescriptor *result);
extern GqlValueType *gql_list_type(GqlValueType *element, int64 maximum, bool group, bool nullable);
extern GqlTypeField *gql_type_field(const char *name, GqlValueType *type);
extern GqlValueType *gql_record_type(List *fields, bool nullable);
extern GqlValueType *gql_closed_field_type(const GqlValueType *row, const char *name);
extern bool gql_disjoint_record_types(const GqlValueType *left, const GqlValueType *right);
extern GqlValueType *gql_filter_record_type(const GqlValueType *row, const GqlValueType *names, bool keep);
extern GqlValueType *gql_amend_record_type(const GqlValueType *original, const GqlValueType *incoming);
extern GqlValueType *gql_binding_table_type(GqlValueType *row, bool nullable);
extern GqlValueType *gql_reference_type(uint32 family, List *labels, GqlValueType *record,
									   GqlValueType *source, GqlValueType *target, bool directed);
extern GqlValueType *gql_graph_type(List *elements);
extern bool gql_store_candidate(const GqlValueType *source, const GqlValueType *target);
extern bool gql_types_compatible(const GqlValueType *a, const GqlValueType *b);
extern int	gql_type_precedence(const GqlValueType *a, const GqlValueType *b);
extern List *gql_order_types(List *types);
extern GqlValueType *gql_union_type(List *types);
extern GqlValueType *gql_combine_types(List *types, GqlCombinationMode mode);
extern GqlValueType *gql_combined_fields(const GqlValueType *left, const GqlValueType *right);
extern GqlValueType *gql_type_component(GqlValueType *type, uint32 family);
extern GqlValueType *gql_coalesce_type(List *types, int *prefix, GqlValueType **target);
#include "type_domain.h"

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> GQL_EXPR_PATH_LENGTH <= expr->kind <= GQL_EXPR_EDGE_IDS; // @{
*/
static inline bool
gql_is_path_metadata(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_PATH_LENGTH ||
		expr->kind == GQL_EXPR_NODE_IDS || expr->kind == GQL_EXPR_EDGE_IDS;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> GQL_EXPR_PATH_NODES <= expr->kind <= GQL_EXPR_PATH_EDGES; // @{
*/
static inline bool
gql_is_path_members(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_PATH_NODES || expr->kind == GQL_EXPR_PATH_EDGES;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> GQL_EXPR_PATH_VALUE <= expr->kind <= GQL_EXPR_PATH_EDGES; // @{
*/
static inline bool
gql_is_path_projection(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_PATH_VALUE || expr->kind == GQL_EXPR_PATH_ELEMENTS ||
		gql_is_path_members(expr);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> GQL_EXPR_PATH_VALUE <= expr->kind <= GQL_EXPR_PATH_EDGES ||
            expr->kind == GQL_EXPR_GROUP_ELEMENTS || expr->kind == GQL_EXPR_GROUP_PATHS ||
            expr->elementwise || (!expr->horizontal && (expr->nested_edge_group || expr->group_levels != 0)); // @{
*/
static inline bool
gql_is_hydrated_projection(const GqlExpr *expr)
{
	return gql_is_path_projection(expr) || expr->kind == GQL_EXPR_GROUP_ELEMENTS ||
		expr->kind == GQL_EXPR_GROUP_PATHS || expr->elementwise ||
		(!expr->horizontal && (expr->nested_edge_group || expr->group_levels != 0));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> GQL_EXPR_GROUP_PATHS <= expr->kind <= GQL_EXPR_PATH_GROUP_IDENTITY; // @{
*/
static inline bool
gql_is_path_group(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_GROUP_PATHS || expr->kind == GQL_EXPR_PATH_GROUP_IDENTITY;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_EXPR_AGGREGATE && !expr->horizontal; // @{
*/
static inline bool
gql_is_vertical_aggregate(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_AGGREGATE && !expr->horizontal;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->horizontal ==> \valid_read(expr->operand); // @{
    assigns \nothing; // @{
    ensures \result ==> expr->horizontal; // @{
    ensures expr->horizontal ==> (!\result <==>
            (expr->operand->kind == GQL_EXPR_PROPERTY || expr->operand->kind == GQL_EXPR_VARIABLE) &&
            expr->operand->type == 0 && !expr->nested_edge_group && expr->group_levels == 0); // @{
*/
static inline bool
gql_is_deferred_horizontal(const GqlExpr *expr)
{
	return expr->horizontal &&
		((expr->operand->kind != GQL_EXPR_PROPERTY && expr->operand->kind != GQL_EXPR_VARIABLE) ||
		 OidIsValid(expr->operand->type) ||
		 expr->nested_edge_group || expr->group_levels != 0);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \result \from expr, expr->kind, expr->horizontal, expr->operand; // @{
    ensures expr->kind == GQL_EXPR_AGGREGATE && !expr->horizontal ==> \result == expr->operand; // @{
    ensures expr->kind != GQL_EXPR_AGGREGATE || expr->horizontal ==> \result == expr; // @{
*/
static inline const GqlExpr *
gql_projection_input(const GqlExpr *expr)
{
	return gql_is_vertical_aggregate(expr) ? expr->operand : expr;
}

typedef struct GqlValue
{
	const char *session_user;	/* §4.17.2. Static authorization identifier. */
	GqlGraphRef *graph_value;
	char	   *parameter;
	Jsonb	   *literal;
	bytea	   *string_scalar;	/* A lossless UTF-8 literal or bound parameter. */
	bytea	   *byte_string;	/* Raw byte string literal for X'...'. */
	const char *occurrence_sql;	/* Value supplied by a shared EXISTS run or TABLE query. */
	GqlValueType *comparison_null_type;	/* Declared type of a literal NULL at this comparison site. */
	uint32	   *request_null_families;	/* Shared by copies of one unframed request NULL. */
	const char *literal_start;	/* Source span eligible for EXISTS plan sharing. */
	int			literal_bytes;
	Oid			bound_type;		/* Native typed parameter, including a declared NULL. */
	int			bound_exact_scale;
	bool		session_parameter;	/* Scalar resolved from the session dictionary. */
	Datum		bound_value;
	bool		bound_isnull;
	bool		bound_reference;
	bool		bound_parameter;
	bool		comparison_literal_has_context;	/* A flattened operand already has its own typing context. */
	bool		decimal_integer_literal;	/* Parsed as a decimal integer, without a point or exponent. */
	bool		approximate;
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
	const struct GqlPageSites *sites;	/* Declared by the containing page statement. */
} GqlOrderKey;

typedef struct GqlPageCount
{
	GqlValue   *parameter;
	int64		literal;		/* -1 denotes an unsigned literal outside the bigint range. */
	const struct GqlPageSites *sites;	/* Declared by the containing page statement. */
} GqlPageCount;

typedef struct GqlPageClause
{
	List	   *order_by;
	GqlPageCount *offset;
	GqlPageCount *limit;
	int			statements;		/* Original §14.9 statements, including fused peers. */
	const GqlValueType *result;	/* Empty type. SELECT's own clauses have no site. */
	struct GqlPageClause *next;	/* Further working-table stages. */
} GqlPageClause;

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(page); // @{
    assigns \nothing; // @{
    ensures !\result <==> page->order_by == \null && page->offset == \null && page->limit == \null; // @{
*/
static inline bool
gql_has_page(const GqlPageClause *page)
{
	return page->order_by != NIL || page->offset != NULL || page->limit != NULL;
}

/* §14.9 SR 6. Literal peer runs can stand for multiple statements. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(page); // @{
    assigns \result \from page, index, page->statements, page->result; // @{
    ensures 0 <= index < page->statements ==> \result == page->result; // @{
    ensures index < 0 || page->statements <= index ==> \result == \null; // @{
*/
static inline const GqlValueType *
gql_page_result_at(const GqlPageClause *page, int index)
{
	return index >= 0 && index < page->statements ? page->result : NULL;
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

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> comparison == GQL_COMPARE_IS_TRUE || comparison == GQL_COMPARE_IS_NOT_TRUE ||
            comparison == GQL_COMPARE_IS_FALSE || comparison == GQL_COMPARE_IS_NOT_FALSE ||
            comparison == GQL_COMPARE_IS_UNKNOWN || comparison == GQL_COMPARE_IS_NOT_UNKNOWN; // @{
*/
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
	GQL_BOOL_PROGRAM_CHUNKS,	/* Outer record fields are chunks, not captures. */
	GQL_BOOL_PROGRAM_BYTES,		/* Standalone byte operation in the volatile unit evaluator. */
	GQL_BOOL_PROGRAM_ELEMENTS,	/* SAME or ALL_DIFFERENT over element identities. */
	GQL_BOOL_PROGRAM_CHARACTER_CAST	/* Bounded character cast with a possible truncation warning. */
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
/* An exact sign carries an extra int16 bit width (zero for decimal). */
#define GQL_BOOL_SIGN_EXACT 0x04
#define GQL_BOOL_SIGN_UNSIGNED 0x08
#define GQL_BOOL_SIGN_WIDTH_SHIFT 8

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
	uint32		owner_family;	/* §16.3 SR 21(c). Anonymous property map root only. */
	int			owner_position;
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

// codeql[cpp/commented-out-code]
/*@ requires (left == \null || \separated(&wp_predicate, left)) && // @{
             (right == \null || \separated(&wp_predicate, right)); // @{
    requires wp_predicate.scope == GQL_SCOPE_START && wp_predicate.scalar_terms == 0 && // @{
             wp_predicate.boolean_properties == 0 && wp_predicate.last_boolean_binding == 0 && // @{
             !wp_predicate.folded_terms && !wp_predicate.request_program; // @{
    assigns \result \from \nothing; // @{
    assigns wp_predicate.kind \from kind; // @{
    assigns wp_predicate.data.operands.left \from left; // @{
    assigns wp_predicate.data.operands.right \from right; // @{
    ensures \valid(\result) && \result == &wp_predicate; // @{
    ensures \result->kind == kind && \result->data.operands.left == left && // @{
            \result->data.operands.right == right; // @{
    ensures \result->scope == GQL_SCOPE_START && \result->scalar_terms == 0 && // @{
            \result->boolean_properties == 0 && \result->last_boolean_binding == 0 && // @{
            !\result->folded_terms && !\result->request_program; // @{
*/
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
	int			element_arity;	/* §19.11-12. A single predicate, even with three or more inputs. */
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
	struct GqlQuery *table_body;
	const char *table_source_marker;
	bool		table_binding;	/* A table constructed by LET for each input row. */
	Oid			type;
	int			position;
	int			argument;
	GqlComparison comparison;
	GqlNormalForm normal_form;
	GqlTrimMode trim_mode;
	GqlNumericFunc numeric_func;
	bool		single_char_trim;
	bool		byte_string_trim;
	bool		flag_property_result;	/* Dynamic choice if the initial graph is open. */
	GqlValueType *flag_property_type;	/* Normalized result when IV011 and all arms are known. */
	GqlValueType *declared_type;	/* Common result of recursive type combination. */
	uint32		flag_result_family; /* Proven static CASE family during syntax flagging. */
	uint32		comparison_reference_family; /* Declared reference family before ID lowering. */
	int			collection_tag;	/* 1-based index in the consuming COLLECT_LIST. */
	GqlTypeTest *assignment_test;	/* Consuming site of an inlined LET. */
	List	   *assignment_candidates;	/* §22.10 destinations for a runtime scalar. */
	List	   *assignment_bounds;	/* Ordered alternatives for a bounded LET assignment. */
	List	   *assignment_stages;	/* Earlier structured LET candidate lists, in store order. */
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
	bool		inlined_let;	/* Syntax flagging expands LET without its conversion. */
	bool		request_semantics;	/* Use GQL request typing and diagnostics. */
	bool		explicit_cast;	/* Written CAST specializations only. */
	bool		default_null_type;	/* Use nullable BOOLEAN for an untyped RETURN result. */
	bool		open_value;		/* Computed result returning a dynamic property scalar. */
	bool		union_result;	/* Alternatives with no single static result type. */
	GqlValueType *union_targets;	/* §22.18 SR 6, before adding dynamic arms. */
	int			coalesce_prefix;	/* Arguments outside the final static combination. */
	bool		coalesce_removed_null;	/* A compacted argument still contributes to typing. */
	bool		coalesce_removed_unresolved_null; /* A removed NULL lacked a source declaration. */
	bool		property_node;
	uint8		choice_carriers;	/* JSONB and result arms requiring a scalar frame. */
	bool		captured_lazy_rhs;
	bool		captured_sql_seed;
	bool		continues_conditional;	/* Next WHEN or COALESCE argument in this expression. */
	bool		assignment_leaf;	/* A constructor leaf with a typed destination. */
	bool		constructed_collection;
	List	   *constructor_items;	/* Original expressions before conversion to JSONB. */
	const struct GqlScalarExpr *alternate_frame;	/* Other layout of a heterogeneous choice. */
	bool		nullable_frame_member;	/* Missing final constructor, distinct from a list of NULLs. */
	bool		varying_list_frame;	/* Last list can have a shorter physical prefix. */
	bool		frame_slot_tags;	/* Projection carries one presence tag per frame slot. */
	bool		frame_predicate_tags;	/* Fixed projection also preserves selected scalar families. */
	bool		value_subquery;
} GqlScalarExpr;

/* §20.7 SR 1–2. Only result positions can contribute a constructed
 * value to a containing comparison. A missing ELSE contributes NULL. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \result \from alternative, expr->kind, expr->left, expr->right, expr->otherwise; // @{
    ensures expr->kind == GQL_SCALAR_CASE ==> // @{
            \result == (alternative ? expr->otherwise : expr->right); // @{
    ensures expr->kind == GQL_SCALAR_SIMPLE_CASE ==> // @{
            (alternative ==> \result == \null) && (!alternative ==> \result == expr->right); // @{
    ensures expr->kind == GQL_SCALAR_COALESCE ==> // @{
            \result == (alternative ? expr->right : expr->left); // @{
    ensures expr->kind == GQL_SCALAR_NULLIF ==> // @{
            (alternative ==> \result == \null) && (!alternative ==> \result == expr->left); // @{
    ensures expr->kind != GQL_SCALAR_CASE && expr->kind != GQL_SCALAR_SIMPLE_CASE && // @{
            expr->kind != GQL_SCALAR_COALESCE && expr->kind != GQL_SCALAR_NULLIF ==> \result == \null; // @{
*/
static inline const GqlScalarExpr *
conditional_result_child(const GqlScalarExpr *expr, bool alternative)
{
	switch (expr->kind)
	{
		case GQL_SCALAR_CASE:
			return alternative ? expr->otherwise : expr->right;
		case GQL_SCALAR_SIMPLE_CASE:
			return alternative ? NULL : expr->right;
		case GQL_SCALAR_COALESCE:
			return alternative ? expr->right : expr->left;
		case GQL_SCALAR_NULLIF:
			return alternative ? NULL : expr->left;
		default:
			return NULL;
	}
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_SCALAR_LITERAL && expr->value.bound_type == 0 && // @{
            expr->value.literal == \null && expr->value.string_scalar == \null && // @{
            expr->value.parameter == \null && !expr->value.boolean_null && // @{
            !expr->value.session_user && !expr->value.approximate; // @{
*/
static inline bool
untyped_null_literal(const GqlScalarExpr *expr)
{
	const GqlValue *value = &expr->value;

	return expr->kind == GQL_SCALAR_LITERAL && !OidIsValid(value->bound_type) &&
		!value->boolean_null && !value->approximate && !value->session_user &&
		value->literal == NULL && value->string_scalar == NULL && value->parameter == NULL;
}

/* Last child in source order, including a flat conditional's continuation. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(scalar); // @{
    assigns \result \from scalar->otherwise, scalar->right; // @{
    ensures scalar->otherwise == \null ==> \result == scalar->right; // @{
    ensures scalar->otherwise != \null ==> \result == scalar->otherwise; // @{
*/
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
	List	   *yield_names;	/* Explicit GPBT order on the first pattern of the clause. */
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

// codeql[cpp/commented-out-code]
/*@ requires \separated(&wp_filter, predicate); // @{
    assigns \result \from \nothing; // @{
    assigns wp_filter \from predicate, edge_term; // @{
    ensures \valid(\result) && \result == &wp_filter; // @{
    ensures \result->predicate == predicate && \result->edge_term == edge_term; // @{
*/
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

typedef struct GqlForTable
{
	const char *reference;		/* NULL for a directly evaluated TABLE. */
	char	   *item;
	char	   *ordinal;
	bool		is_offset;
	int			position;
} GqlForTable;

typedef enum GqlSessionEditKind
{
	GQL_SESSION_PARAMETER,
	GQL_SESSION_NULL,
	GQL_SESSION_GRAPH,
	GQL_SESSION_HOME,
	GQL_SESSION_CURRENT,
	GQL_SESSION_GRAPH_REF,
	GQL_SESSION_TABLE_REF,
	GQL_SESSION_VALUE_REF,
	GQL_SESSION_RESET_GRAPH
} GqlSessionEditKind;

typedef struct GqlSessionEdit
{
	GqlSessionEditKind kind;
	char	   *target;			/* Parameter to bind instead of changing the working graph. */
	char	   *name;			/* NULL resets all parameters. */
	Jsonb	   *literal;		/* NULL removes this name. */
	bool		if_absent;
	const GqlBoundParameter *argument;	/* Resolved before IF NOT EXISTS. */
} GqlSessionEdit;

/* §4.3.6. Index a materialized source by canonical name independently
 * of the physical order in its SQL projection. Each input has a separate
 * layout, even if its column names and value types equal another's. */
typedef struct GqlBindingColumn
{
	const GqlExpr *field;
	int			ordinal;		/* One-based in the producer's projection. */
} GqlBindingColumn;

typedef struct GqlBindingLayout
{
	const struct GqlQuery *producer;
	int			count;
	GqlBindingColumn columns[FLEXIBLE_ARRAY_MEMBER];	/* Sorted by field name. */
} GqlBindingLayout;

typedef struct GqlWorkingTypes
{
	const GqlValueType *record;
	const GqlValueType *table;
	/* §4.3.6. These properties belong to the table, never to its type.
	 * An explicit preference may be empty. Descriptors are immutable. */
	bool		ordered;
	bool		has_preference;
	List	   *preferred;		/* GqlTypeField pointers in output order */
} GqlWorkingTypes;

/* §§16.3 and 22.13. These descriptors belong to one fixed MATCH
 * prefix. The complete equality operands precede overlap removal. */
typedef struct GqlPatternSites
{
	const GqlValueType *combined;
	const GqlValueType *inner;
	const GqlValueType *sanitized;
	bool		comparable;
	GqlWorkingTypes expression;
} GqlPatternSites;

/* §4.8.2. A list of field values represents a record. A single empty
 * record in rows is different from a table containing no records. */
typedef struct GqlRootInput
{
	GqlWorkingTypes types;
	List	   *record;
	List	   *rows;
} GqlRootInput;

extern GqlRootInput gql_root_input(void);

/* §4.8.1. A missing descriptor denotes an unspecified site. A statement
 * with an omitted execution result has a non-NULL empty descriptor. */
typedef struct GqlStatementTypes
{
	GqlWorkingTypes input;
	GqlWorkingTypes output;
	const GqlValueType *result;
} GqlStatementTypes;

typedef struct GqlQuerySites
{
	GqlStatementTypes linear;
	int			match_count;	/* Fused clauses share an immutable result type. */
	GqlStatementTypes match;
	GqlStatementTypes projection;
	GqlStatementTypes composite;
	GqlStatementTypes expression; /* §14.2. No conjunction in a single fixed query. */
	GqlStatementTypes primary;	/* Unary wrapper of the linear statement. */
	GqlWorkingTypes aggregate_row;	/* §20.9 GR 5 b). Unit operand context. */
	GqlWorkingTypes return_row;	/* §14.11 GR 3 b). Amended record and unit table. */
	GqlWorkingTypes return_table;	/* §14.11 GR 2–4. Before column preference. */
	GqlStatementTypes terminal; /* §14.10. Before hidden column removal. */
	GqlStatementTypes primitive;	/* §14.10. After any hidden column removal. */
} GqlQuerySites;

extern GqlWorkingTypes gql_working_table(const GqlValueType *record, List *fields, bool prefer);
extern GqlWorkingTypes gql_without_columns(const GqlWorkingTypes *table, const GqlValueType *names);
extern GqlWorkingTypes gql_unit_working_types(void);

#include "working_types.h"

/* §§15.1–2. Either an inline CALL with a variable scope and procedure
 * or its planned one-row input referencing the caller's current row. */
typedef struct GqlInlineCall
{
	struct GqlQuery *body;
	struct GqlQuery *result;
	List	   *locals;			/* One fixed-record projection per VALUE declaration. */
	List	   *names;
	bool		explicit_scope;
	bool		implicit_scope;	/* A written CALL with no variable scope clause. */
	bool		optional;
	bool		list_for;		/* Internal list expansion, not a procedure scope. */
	int			position;
	const char *row_sql;
	const char *shared_sql;		/* Composite NEXT input. Empty until planned, NULL if unshared. */
} GqlInlineCall;

typedef struct GqlQuery
{
	GqlQuerySites *sites;
	GqlWorkingTypes program_input; /* §6. First request statement only. */
	const char *source;
	List	   *composite_steps;
	List	   *for_ordinalities;
	GqlForTable *for_table;
	const char *procedure_start;	/* Source span of an EXISTS operand. */
	int			procedure_bytes;
	int			exists_bodies;	/* Includes this body and all nested EXISTS. */
	bool		exists_graph_pattern; /* A bare graph pattern is the source EXISTS operand. */
	bool		implicit_exists_result;
	bool		omitted_result;
	bool		session_command_only;
	bool		session_reset_seen;
	bool		has_for_statement;
	List	   *graph_values;
	List	   *table_expressions;	/* Independently planned scalar TABLE queries. */
	const char *table_marker;	/* Private to one execution of table expressions. */
	const char *use_graph;
	bool		use_home_graph;
	int			use_current_position; /* Explicit USE CURRENT_GRAPH, or zero. */
	List	   *session_edits;
	char	   *session_set_tz;
	GqlSessionClose session_close;
	GqlGraphRef incoming_graph;	/* Before this branch's USE. */
	GqlGraphRef working_graph;
	bool		next_input;
	bool		nested_next_result;	/* Table produced inside a nested NEXT chain. */
	bool		yield_projection;	/* Restrict lookup to the immediately preceding result. */
	List	   *star_values;		/* Local LET fields pending star expansion. */
	List	   *let_names;			/* Check against the completed input descriptor. */
	struct GqlQuery *select_input;
	GqlInlineCall *inline_call;
	bool		call_input;		/* Internal MATCH projection may have zero columns. */
	bool		call_unit_page;		/* Page on the unit table before the first CALL. */
	bool		defer_call_values;	/* A preceding page can skip procedure execution. */
	bool		capture_match_references; /* A CALL consumes this internal MATCH. */
	int			captured_match_references; /* Private columns after the logical heading. */
	const GqlBindingLayout *input_layout;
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
	int			uncompacted_matches;	/* Original clause count when a wide chain is shortened. */
	int			match_clause_capacity;
	bool		optional_chain;
	bool		has_match_pages;
	bool		optional_match; /* Standalone OPTIONAL MATCH. */
	bool		is_select;
	bool		select_without_from;	/* NEXT can still supply a working table. */
	bool		distinct;
	bool		return_order_aliases_only; /* Written containment under §14.10 SR 4. */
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
	bool		has_byte_cast;		/* A bounded byte string cast can issue 01004. */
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
	List	   *terminal_inputs;	/* Private RETURN sort operands after projection planning. */
	List	   *terminal_keys;	/* §16.17 occurrences before physical sort compaction. */
	bool		clause_predicate; /* MATCH WHERE is evaluated after path selection. */
	bool		scoped_paths;	/* SQL handles the path stream within this query. */
	unsigned int path_dependencies[GQL_QUERY_MAX_PATTERNS];
	unsigned int path_input_dependencies;	/* Inline predicates using NEXT columns. */
	unsigned int path_inline_exists;	/* Paths with a fixed EXISTS candidate predicate. */
	bool		has_hop_integer_cast;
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
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> query->quantified && !query->scoped_paths; // @{
*/
static inline bool
gql_streams_paths(const GqlQuery *query)
{
	return query->quantified && !query->scoped_paths;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result == query->has_path_selection; // @{
*/
static inline bool
gql_has_path_selection(const GqlQuery *query)
{
	return query->has_path_selection;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \valid_read(pattern); // @{
    assigns \nothing; // @{
    ensures !\result <==> query->match_mode != GQL_MATCH_DIFFERENT_EDGES &&
            pattern->path_mode != GQL_PATH_TRAIL; // @{
*/
static inline bool
gql_path_requires_distinct_edges(const GqlQuery *query, const GqlPattern *pattern)
{
	return query->match_mode == GQL_MATCH_DIFFERENT_EDGES || pattern->path_mode == GQL_PATH_TRAIL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \valid_read(pattern); // @{
    requires \valid_read(pattern->edges); // @{
    assigns \nothing; // @{
    ensures \result <==> pattern->path_mode == GQL_PATH_WALK &&
            query->match_mode != GQL_MATCH_DIFFERENT_EDGES && pattern->edges[0].max_hops > 0; // @{
*/
static inline bool
gql_bounded_unrestricted_walk(const GqlQuery *query, const GqlPattern *pattern)
{
	return pattern->path_mode == GQL_PATH_WALK && !gql_path_requires_distinct_edges(query, pattern) &&
		pattern->edges[0].max_hops > 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \valid_read(pattern); // @{
    requires \valid_read(pattern->edges); // @{
    assigns \nothing; // @{
    ensures GQL_BFS_NONE <= \result <= GQL_BFS_GROUPS; // @{
    ensures \result == GQL_BFS_ONE <==> pattern->selector == GQL_SELECT_ANY_SHORTEST ||
            (pattern->selector_count == 1 && (pattern->selector == GQL_SELECT_COUNTED_SHORTEST ||
            (pattern->selector == GQL_SELECT_ANY_PATHS && query->requires_shortest_bfs))); // @{
    ensures \result == GQL_BFS_COUNTED <==> pattern->selector_count > 1 &&
            (pattern->selector == GQL_SELECT_COUNTED_SHORTEST ||
            (pattern->selector == GQL_SELECT_ANY_PATHS && query->requires_shortest_bfs)); // @{
    ensures \result == GQL_BFS_ALL <==> pattern->selector == GQL_SELECT_ALL_SHORTEST ||
            (pattern->selector == GQL_SELECT_COUNTED_GROUPS && pattern->selector_count == 1); // @{
    ensures \result == GQL_BFS_GROUPS <==> pattern->selector == GQL_SELECT_COUNTED_GROUPS &&
            pattern->selector_count > 1 && pattern->path_mode == GQL_PATH_WALK &&
            query->match_mode != GQL_MATCH_DIFFERENT_EDGES &&
            (pattern->edges[0].max_hops > 0 || pattern->edges[0].max_hops == -1); // @{
*/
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

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires query->quantified ==> \valid_read(query->patterns); // @{
    assigns \nothing; // @{
    ensures \result ==> query->quantified; // @{
    ensures query->quantified ==> (!\result <==> !query->scoped_paths &&
            !query->working_graph.typed_properties && !query->batch_quantified_mutation &&
            (query->insert == \null || !query->unbounded) && !query->has_group_where &&
            query->npatterns <= 1 && !query->repeated && query->patterns[0].nedges <= 1 &&
            query->patterns[0].local_modes == \null && query->patterns[0].subpaths == \null); // @{
*/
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

/* §4.8.2. The occurrence number and captured values occupy disjoint
 * argument slots. Use zero as an invalid width, even when the capture
 * list is empty (the occurrence number is always present). */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(fragment); // @{
    assigns \nothing; // @{
    ensures \result >= 0; // @{
    ensures \result > 0 <==> 1 <= fragment->occurrence_arg < fragment->first_capture <= fragment->nargs + 1; // @{
    ensures \result > 0 ==> \result == fragment->nargs - fragment->first_capture + 2 && // @{
        \result <= fragment->nargs; // @{
*/
static inline int
gql_capture_width(const GqlExistsFragment *fragment)
{
	if (fragment->occurrence_arg < 1 || fragment->first_capture <= fragment->occurrence_arg ||
		fragment->first_capture - 1 > fragment->nargs)
		return 0;
	return fragment->nargs - (fragment->first_capture - 2);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(fragment); // @{
    requires 1 <= fragment->occurrence_arg < fragment->first_capture <= fragment->nargs + 1; // @{
    requires 0 <= index < fragment->nargs - fragment->first_capture + 2; // @{
    assigns \nothing; // @{
    ensures 0 <= \result < fragment->nargs; // @{
    ensures index == 0 ==> \result == fragment->occurrence_arg - 1; // @{
    ensures index > 0 ==> \result == fragment->first_capture + index - 2 && // @{
        \result >= fragment->occurrence_arg; // @{
*/
static inline int
gql_capture_arg(const GqlExistsFragment *fragment, int index)
{
	return index ? (fragment->first_capture - 2) + index : fragment->occurrence_arg - 1;
}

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
	bool		exists_cardinality;	/* Only the final child row count is consumed. */
	bool		public_comparison_frame;	/* Restore structured result images after comparison. */
	bool		framed_exists_distinct;	/* Check domains after projecting a framed DISTINCT key. */
	bool		temporal_exists_distinct;	/* Compare temporal values after projection. */
	bool		buffer_exists_pages;	/* An outlined probe can run detached page batches. */
	const char *initial_match_limit;	/* Nested seed guard before a detached MATCH stage. */
	bool		can_warn_on_evaluation;	/* This plan or a subquery can issue evaluation warnings. */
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
	List	   *visible_group_results;	/* RETURN columns before adding DISTINCT sort inputs. */
	List	   *order_inputs;	/* Private sort inputs, available only without DISTINCT. */
	int			unit_having_column;	/* §14.12 SR 16, hidden result of the first RETURN. */
	bool		grouped_result;
	bool		has_staged_scalar;
	bool		table_binding_rows; /* Result input includes each occurrence of a LET row. */
	bool		wide_fixed_match;	/* Internal SQL includes a fixed request over 64 edge terms. */
	bool		apply_result_window;	/* Drain the cursor and page in the executor. */
	bool		reverse_cycle;
	char	   *unrolled_sql;
	bool		defer_page_errors;
	bool		runtime_page_errors;	/* Evaluate counts only when the nested read runs. */
	bool		request_semantics;
	struct GqlGraphDdl *write_declaration; /* Closed JSONB request target, if any. */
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
	GqlValueType *property_record;	/* Inline or resolved endpoint shape. */
	const char *name;
	List	   *labels;		/* Canonical final set after endpoint resolution. */
	List	   *key_labels;
	bool		has_implication;
} GqlEndpointType;

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(endpoint); // @{
    assigns \nothing; // @{
    ensures !\result <==> endpoint->name == \null && endpoint->labels == \null &&
            !endpoint->has_implication && endpoint->property_record == \null; // @{
*/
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
	List	   *key_labels;	/* Canonical key set. May be empty. */
	List	   *properties;
	GqlValueType *property_record;	/* §22.20 SR 3, closed and non-null. */
	GqlEndpointType source;
	GqlEndpointType target;
	int			variant;		/* Nonzero for labels with multiple endpoint pairs. */
	bool		alternative;	/* Shares the first declaration's property shape. */
	bool		has_key;		/* Distinguish an empty declared key from omission. */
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

/* The working sites of a linear catalog statement are independent of its
 * result. In particular a unit binding table is not the empty type. */
typedef struct GqlCatalogRequest
{
	GqlStatementTypes statement;
	const char *session_close;
} GqlCatalogRequest;

extern GqlTypeBounds gql_exact_source_type(Numeric number);
struct GqlPropertyScalar;
extern GqlValueType *gql_material_scalar_type(const struct GqlPropertyScalar *value, Numeric *exact);
extern bool gql_type_bounds_match(Datum value, Oid type, GqlTypeBounds bounds);
extern GqlTypeTest *gql_compile_type_test(GqlValueType *type);
extern GqlScalarExpr *gql_assign_let_value(GqlScalarExpr *expr, GqlValueType *target, const char *name);
extern GqlValueType *gql_parse_element_constraint(const char *source);
extern void gql_emit_element_constraint(StringInfo sql, const GqlGraphRef *graph, const GqlValueType *type);
extern GqlGraphDdl *gql_stored_declaration(const char *name);

extern const char *gql_session_user_name(bool request);
extern bool gql_session_has_parameter(const char *name);
extern bool gql_resolve_session_binding(const char *name, GqlValue *value);
extern bool gql_session_value(const char *name, GqlValue *value);
extern GqlGraphIdentity gql_session_graph_parameter(const char *name);
typedef bool (*GqlBindingTest) (const char *name, const void *context);
extern bool gql_expr_uses_binding(const GqlExpr *expr, GqlBindingTest test, const void *context,
								  bool descend);
extern bool gql_predicate_uses_pattern_binding(const GqlPredicate *predicate, GqlBindingTest test,
											   const void *context);
extern void gql_supply_exists_result(GqlQuery *match, int position);
extern GqlQuery *gql_parse_query(const char *source, Jsonb *json_parameters, HTAB *bound_parameters,
								const GqlRootInput *root);
extern GqlGraphDdl *gql_parse_graph_ddl(const char *source);
extern List *gql_parse_graph_ddl_sequence(const char *source);
extern bool gql_is_open_graph_ddl_sequence(const List *statements);
extern bool gql_request_starts_graph_ddl(const char *source);
extern GqlCatalogRequest gql_parse_catalog_request(const char *source, const GqlRootInput *root);
extern bool gql_claim_catalog_request(void);
extern void gql_check_procedure_start(void);
extern void gql_begin_procedure_execution(void);
extern bool gql_record_request_warning(int sqlstate);
extern int gql_status_count(void);
extern const char *gql_status_description(int status);
extern int gql_status_detail(int status);
extern int64 gql_diagnostic_id(void);
extern bool gql_request_origin(int64 id);
#ifndef __FRAMAC__
extern Datum gql_host_evaluation(FunctionCallInfo fcinfo, PGFunction evaluate);
#endif
extern int gql_request_limit_detail(void);
extern Numeric gql_request_exact_quotient(Numeric left, Numeric right);
extern const char *gql_resolve_graph_storage(const char *name);
extern Oid gql_graph_catalog_id(const char *name);
extern GqlGraphIdentity gql_graph_identity(Oid metadata);
extern bool gql_resolve_graph_identity(Oid graph, GqlGraphRef *ref);
extern const char *gql_query_graph_name(Datum value);
extern GqlGraphRef gql_validate_query_graph(const char *name, bool writable, Oid auth_role);
extern bool gql_graph_has_open_property_type(const GqlGraphRef *graph);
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
extern bool gql_flag_vendor_ids;
extern bool gql_allow_double_minus_comments;
extern void gql_init_query(void);
struct ArrayType;
extern HTAB *gql_read_bound_parameters(struct ArrayType *array, bool session_request);
extern GqlQueryPlan *gql_plan_initial_page(const GqlQuery *query, const GqlGraphRef *working,
										  Jsonb *parameters, bool *empty);
extern void gql_check_page_counts(const GqlQueryPlan *plan);
extern Oid gql_compatible_request_projection_type(const GqlExpr *expr);
extern GqlValueType *gql_scalar_site_type(const GqlScalarExpr *expr);
extern bool gql_exists_arithmetic_operator(const GqlExistsRun *run, int occurrence,
										   const GqlScalarExpr *expr, GqlScalarKind *kind);
extern GqlValueType *gql_projection_site_type(const GqlExpr *expr, const GqlValueType *row, bool unit);
extern const GqlValueType *gql_composite_output_record(const GqlQuery *query);
extern GqlValueType *gql_open_arithmetic_type(const GqlScalarExpr *expr);
extern bool gql_untyped_arithmetic_input(const GqlScalarExpr *expr);
extern GqlValueType *gql_flag_numeric_type(const GqlScalarExpr *expr);
extern GqlExactScale gql_scalar_declared_scale(const GqlScalarExpr *expr);
extern List *gql_match_preference(const GqlQuery *query, const GqlWorkingTypes *input, int end_pattern);
extern GqlStatementTypes gql_page_site(const GqlWorkingTypes *input, const GqlPageClause *page, int index);
extern GqlWorkingTypes gql_linear_prefix(const GqlQuery *query, const GqlWorkingTypes *input, int end_pattern);
extern GqlPatternSites gql_pattern_sites(const GqlQuery *query, const GqlWorkingTypes *input,
										 int end_pattern, const GqlPredicate *predicate);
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
extern Numeric gql_exact_float_numeric(float8 value);
extern float8 gql_float_from_exact_result(Datum value, bool request);
extern void gql_request_float_range_error(bool overflow);
extern bool gql_float_literal_exceeds_max(const char *decimal, float8 rounded);
extern GqlValue gql_cast_numeric_literal(const char *bytes, int length, bool signed_literal);
extern Jsonb *gql_float_to_jsonb(float8 value);

#endif
