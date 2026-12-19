/* SPDX-License-Identifier: MIT */

/* Inspect the actual descriptors, including distinctions that disappear
 * from a query's JSON image. Only the regression SQL registers this entry. */
#include "postgres.h"

#include "catalog/pg_type_d.h"
#include "fmgr.h"
#include "nodes/bitmapset.h"

#include "../src/query/query.h"

PG_FUNCTION_INFO_V1(pg_gql_test_type_resolution);

#define VERIFY(cond) \
	do { if (!(cond)) elog(ERROR, "GQL type resolution failed at line %d: %s", __LINE__, #cond); } while (0)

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
