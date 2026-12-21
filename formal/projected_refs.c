/* SPDX-License-Identifier: MIT */
/* Extract the planner routing and JSON projection paths. SQL element
 * membership and scalar bound checks are explicit probe boundaries. */
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "projected_families.h"

typedef uint32_t uint32;
typedef struct { unsigned count; void *cells[4]; } List;
typedef void *const ListCell;

#define foreach(cell,list) for (unsigned ix = 0; (list) && ix < (list)->count && ((cell) = &(list)->cells[ix], true); ix++)
#define foreach_current_index(cell) ((int) ix)
#define lfirst(cell) (*(cell))
#define list_nth(list,n) ((list)->cells[n])
#define list_free(list) ((void) (list))
#define check_stack_depth() ((void) 0)
#define pfree(x) free(x)
#define GQL_SCALAR_CASE_OPERAND 1
#define GQL_SCALAR_TYPED_TEST 2
#define JSONBOID 3802
#define FLOAT8OID 701
#define InvalidOid 0

typedef struct
{
	char		bytes[8192];
	size_t		length;
} Sink;
typedef Sink *StringInfo;

static void
appendStringInfo(StringInfo sql, const char *format, ...)
{
	va_list		args;
	int			n;

	va_start(args, format);
	n = vsnprintf(sql->bytes + sql->length, sizeof(sql->bytes) - sql->length, format, args);
	va_end(args);
	if (n < 0 || (size_t) n >= sizeof(sql->bytes) - sql->length)
		abort();
	sql->length += (size_t) n;
}

static void
appendStringInfoString(StringInfo sql, const char *value)
{
	appendStringInfo(sql, "%s", value);
}

static char *
psprintf(const char *format, ...)
{
	char	   *text = malloc(1024);
	va_list		args;
	int			count;

	if (!text)
		abort();
	va_start(args, format);
	count = vsnprintf(text, 1024, format, args);
	va_end(args);
	if (count < 0 || count >= 1024)
		abort();
	return text;
}

static const char *
quote_literal_cstr(const char *name)
{
	static char quoted[80];

	if (strchr(name, '\'') || snprintf(quoted, sizeof(quoted), "'%s'", name) >= (int) sizeof(quoted))
		abort();
	return quoted;
}

typedef struct { uint32 family; } GqlValueType;
typedef struct { int id; } GqlGraphRef;
typedef struct GqlScalarExpr GqlScalarExpr;

typedef struct
{
	const char *name;
	int			column;
	const GqlScalarExpr *value;
} GqlConstructorItem;

struct GqlScalarExpr
{
	int			kind;
	const GqlScalarExpr *left;
	const List *constructor_items;
	const GqlGraphRef *typed_graph;
	uint32		typed_mask, typed_element, object_family;
	const List *typed_limits;
	bool		request_semantics, nullable_frame_member, typed_not_null, openValue;
	GqlValueType *declared_type;
	union { const GqlGraphRef *graph_value; } value;
};

typedef struct
{
	uint32		mask;
	const List *limits;
	bool		not_null;
} GqlTypeTest;

typedef struct
{
	uint32		case_operand_family, case_operand_type;
	bool		projected_json, tag_assignment, slot_tags, tree_assignment;
	bool		predicate_tag, frame_predicate_tag;
} GqlScalarSource;

static bool
scalar_is_open_value(const GqlScalarExpr *value)
{
	return value->openValue;
}

static GqlValueType *
expression_descriptor(const GqlScalarExpr *value)
{
	return value->declared_type;
}

static int
first_frame_column(const GqlScalarExpr *value)
{
	(void) value;
	abort();					/* This bridge enters the fixed, non-optional route. */
}

static bool
empty_list_arm(const GqlScalarExpr *value)
{
	(void) value;
	abort();
}

static uint32
scalar_natural_type(const GqlScalarExpr *value)
{
	(void) value;
	abort();
}

static uint32
gql_carrier_family(uint32 type)
{
	(void) type;
	abort();
}

static void
emit_constructor_matches(StringInfo sql, const List *items, const List *leaves,
						 const GqlScalarSource *inputs, uint32 mask, const List *limits, bool trim)
{
	(void) sql;
	(void) items;
	(void) leaves;
	(void) inputs;
	(void) mask;
	(void) limits;
	(void) trim;
	abort();					/* We test leaf routing, not nested constraint emission. */
}

static void
emit_object_membership(StringInfo sql, const GqlScalarExpr *expr, uint32 family, bool packed)
{
	if (packed || !expr->typed_graph)
		abort();
	appendStringInfo(sql,"REF(%d,%u,%u)", expr->typed_graph->id, family, expr->typed_mask);
}

static void
emit_scalar_typed_test_value(StringInfo sql, const GqlScalarExpr *test,
							 const GqlScalarSource *source, bool conditional)
{
	if (conditional || !source->projected_json || !test->typed_element)
		abort();
	appendStringInfo(sql, "NULLABLE(%d):", !test->typed_not_null);
	emit_object_membership(sql, test, test->typed_element, false);
}

#include "projected_scalar_body.h"

static void
emit_json_type_test(StringInfo sql, uint32 mask, const List *limits, bool nullable,
				   bool approximate, GqlValueType *declared, const void *collection)
{
	if (limits || approximate || collection || !declared)
		abort();
	appendStringInfo(sql, "JSON(%u,%u,%d):", declared->family, mask, nullable);
	emit_projected_scalar_body(sql, mask, nullable, approximate, declared);
}

static void
emit_frame_test_limits(StringInfo sql, uint32 mask, const List *limits)
{
	if (limits)
		abort();
	appendStringInfo(sql, ", %u)", mask);
}

#include "projected_paths.h"

static const uint32 families[] = {
	GQL_TYPED_INT, GQL_TYPED_FLOAT, GQL_TYPED_STRING, GQL_TYPED_DATE,
	GQL_TYPED_NODE, GQL_TYPED_EDGE, GQL_TYPED_BYTES, GQL_TYPED_FLOAT,
	GQL_TYPED_NODE, GQL_TYPED_ANY, GQL_TYPED_LOCAL_TIME, GQL_TYPED_NULL
};

static void
gate_cases(void)
{
	for (int a = 0; a < 12; a++)
	{
		for (int b = 0; b < 12; b++)
			for (int c = 0; c < 12; c++)
			{
				const int cases[] = {a,b,c};
				const GqlGraphRef graph = {42};
				GqlValueType types[3] = {0};
				GqlScalarExpr raw[3] = {0}, leaves[3] = {0};
				List selected = {3,{&leaves[0],&leaves[1],&leaves[2]}};

				for (int i = 0; i < 3; i++)
				{
					int k = cases[i];

					types[i].family = families[k];
					raw[i].declared_type = &types[i];
					raw[i].openValue = k == 7 || k == 9;
					leaves[i].left = &raw[i];
					leaves[i].typed_graph = k == 4 || k == 5 ? &graph : NULL;
					leaves[i].typed_element = k == 8 || k == 4 ? GQL_TYPED_NODE :
						k == 5 ? GQL_TYPED_EDGE : 0;
				}
				putchar(projected_leaf_gate(&selected) ? '1' : '0');
			}
		putchar('\n');
	}
}

static void
path_cases(void)
{
	GqlConstructorItem x = {.name = "x", .column = 2};
	List inner = {1, {&x}};
	GqlScalarExpr record = {.constructor_items = &inner};
	GqlConstructorItem first = {.column = 1}, second = {.column = -1, .value = &record};
	List items = {2, {&first, &second}};
	GqlScalarExpr list = {.constructor_items = &items};
	GqlConstructorItem a = {.name = "a", .column = 0}, b = {.name = "b", .column = -1, .value = &list};
	List whole = {2, {&a,&b}};
	Sink sql = {0};

	emit_projected_leaves(&sql, &whole, "raw.v", 0, false);
	puts(sql.bytes);
	sql.length = 0;
	emit_projected_leaves(&sql, &items, "raw.v", 1, false);
	puts(sql.bytes);
}

static void
typed_cases(void)
{
	const uint32 kinds[] = {GQL_TYPED_INT,GQL_TYPED_FLOAT,GQL_TYPED_DATE,GQL_TYPED_STRING};
	const uint32 targets[] = {GQL_TYPED_INT,GQL_TYPED_FLOAT,GQL_TYPED_DATE,GQL_TYPED_STRING,GQL_TYPED_NODE,GQL_TYPED_EDGE};
	for (int mode = 0; mode < 5; mode++)
		for (int producer = 0; producer < 3; producer++)
			for (int value = 0; value < 6; value++)
				for (int target = 0; target < 6; target++)
					for (int nullable = 0; nullable < 2; nullable++)
					{
						GqlGraphRef graph = {17 + producer};
						GqlValueType type = {value < 4 ? kinds[value] : targets[value]};
						GqlScalarExpr raw = {.declared_type = &type};
						GqlScalarExpr leaf = {.left = &raw,
							.typed_graph = value >= 4 || mode == 2 ? &graph : NULL,
							.typed_element = value >= 4 ? targets[value] : 0};
						GqlConstructorItem item = {.column = 0};
						GqlScalarSource source = {.projected_json = mode == 0,
							.tag_assignment = mode == 1 || mode == 2,
							.frame_predicate_tag = mode == 3, .predicate_tag = mode == 4};
						GqlTypeTest bounds = {.mask = targets[target], .not_null = !nullable};
						List leaves = {1,{&leaf}};
						Sink sql = {0};

						if (mode == 1)
							leaf.typed_graph = NULL;
						emit_typed_item(&sql, &item, &leaves, &source, &bounds);
						puts(sql.bytes);
					}
}

int
main(void)
{
	gate_cases();
	path_cases();
	typed_cases();
	return 0;
}
