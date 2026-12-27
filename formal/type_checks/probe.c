/* SPDX-License-Identifier: MIT */

/* Test-only module. Compile the actual type algebra in this translation
 * unit so we can identify the output by structural key, independently of
 * the precedence comparisons under test. No installed SQL entry points. */
/* The isolated type probe has no request executor or message catalog.
 * Preserve the error and report its SQLSTATE if a record exceeds IL015. */
#define gql_status_detail pggql_probe_status_detail
#include "../../src/query/types.c"
#undef gql_status_detail

#include "fmgr.h"
#include "utils/builtins.h"

PG_MODULE_MAGIC;
PG_FUNCTION_INFO_V1(pggql_type_probe);

int
pggql_probe_status_detail(int status)
{
	return errdetail_internal("GQL type probe SQLSTATE %s", unpack_sql_state(status));
}

/* Read the production dictionary for each single tag and the ANY mask. */
PG_FUNCTION_INFO_V1(pggql_base_name_probe);

Datum
pggql_base_name_probe(PG_FUNCTION_ARGS)
{
	int			index = PG_GETARG_INT32(0);
	uint32		family;
	const GqlTypeBase *base;

	if (index < 0 || index > 21)
		elog(ERROR, "invalid base name probe index");
	family = index == 21 ? GQL_TYPED_ANY : (1u << index);
	base = gql_type_base(family);
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%u|%s|%s", family, base->name,
											 base->object_base ? base->object_base : "")));
}

static GqlValueType *
bounded_bool_list_case(int i)
{
	static const int64 bounds[] = {1, 2, PG_INT64_MAX};
	GqlTypeField *anchor;
	GqlTypeField *items;
	GqlValueType *leaf;

	if (i < 0 || i >= 4 * lengthof(bounds))
		elog(ERROR, "invalid closed record probe index");
	leaf = gql_value_type(GQL_TYPED_BOOL, (i & 1) != 0);
	anchor = gql_type_field("anchor", gql_value_type(GQL_TYPED_BOOL, false));
	items = gql_type_field("items", gql_list_type(leaf, bounds[i / 4], false, false));
	return gql_record_type((i & 2) ? list_make2(items, anchor) : list_make2(anchor, items), false);
}

/* Compare canonical keys for independently constructed material records. */
PG_FUNCTION_INFO_V1(pggql_bounded_bool_list_probe);

Datum
pggql_bounded_bool_list_probe(PG_FUNCTION_ARGS)
{
	GqlValueType *a = bounded_bool_list_case(PG_GETARG_INT32(0));
	GqlValueType *b = bounded_bool_list_case(PG_GETARG_INT32(1));
	const GqlValueType *x = gql_closed_field_type(a, "items");
	const GqlValueType *y = gql_closed_field_type(b, "items");

	PG_RETURN_TEXT_P(cstring_to_text(psprintf(INT64_FORMAT "|" INT64_FORMAT "|%d|%d|%d",
											 x->max_items, y->max_items, x->element->nullable,
											 y->element->nullable, type_key(a, b, false) == 0)));
}

#define NATOMS 18
#define NVARIANTS 15
#define NINPUTS (NATOMS + 3)

static void
fixture(GqlValueType **t)
{
	GqlTypeBounds none = {0};

	t[0] = gql_value_type(GQL_TYPED_BOOL, false);
	t[1] = gql_numeric_type(INT4OID, none, 0, false);
	t[2] = gql_numeric_type(INT8OID, none, 0, false);
	t[3] = gql_numeric_type(FLOAT8OID, none, 0, false);
	t[4] = gql_value_type(GQL_TYPED_STRING, false);
	t[4]->bounds = (GqlTypeBounds) {GQL_BOUND_LENGTH, 0, 3};
	t[5] = gql_value_type(GQL_TYPED_STRING, false);
	t[6] = gql_list_type(t[1], 2, true, false);
	t[7] = gql_list_type(t[1], 2, false, false);
	t[8] = gql_list_type(t[2], 3, false, false);
	t[9] = gql_value_type(GQL_TYPED_LIST, false);
	t[10] = gql_record_type(list_make1(gql_type_field("x", t[1])), false);
	t[11] = gql_record_type(list_make1(gql_type_field("x", t[2])), false);
	t[12] = gql_reference_type(GQL_TYPED_NODE, list_make2("M", "L"), t[10], NULL, NULL, false);
	t[13] = gql_reference_type(GQL_TYPED_NODE, list_make1("L"), t[11], NULL, NULL, false);
	t[14] = gql_value_type(GQL_TYPED_NODE, false);
	t[15] = gql_value_type(GQL_TYPED_DATE, false);
	t[16] = gql_value_type(GQL_TYPED_LOCAL_TIME, false);
	t[17] = gql_value_type(GQL_TYPED_ZONED_TIME, false);
	t[18] = gql_value_type(GQL_TYPED_NULL, false);
	t[19] = gql_value_type(GQL_TYPED_NULL, true);
	t[20] = gql_value_type(GQL_TYPED_ANY, false);
}

/* Same bottom-up table as variants in PggqlFormalTests. */
static void
variant_fixture(GqlValueType **t)
{
	GqlTypeBounds none = {0};

	t[0] = gql_value_type(GQL_TYPED_NULL, false);
	t[1] = gql_value_type(GQL_TYPED_NULL, true);
	t[2] = gql_numeric_type(INT4OID, none, 0, false);
	t[3] = gql_type_variant(t[2], true);
	t[4] = gql_numeric_type(INT8OID, none, 0, false);
	t[5] = gql_type_variant(t[4], true);
	t[6] = gql_union_type(list_make2(t[4], t[2]));
	t[7] = gql_type_variant(t[6], true);
	t[8] = gql_list_type(t[6], -1, false, false);
	t[9] = gql_list_type(t[7], -1, false, false);
	t[10] = gql_type_variant(t[8], true);
	t[11] = gql_record_type(list_make1(gql_type_field("x", t[8])), false);
	t[12] = gql_record_type(list_make1(gql_type_field("x", t[9])), false);
	t[13] = gql_union_type(list_make2(t[9], t[8]));
	t[14] = gql_type_variant(t[13], true);
}

static int
atom_id(GqlValueType **types, int natoms, GqlValueType *actual, bool nullable)
{
	if (nullable != actual->nullable)
		elog(ERROR, "inconsistent component nullability");
	for (int i = 0; i < natoms; i++)
		if (type_key(types[i], gql_type_variant(actual, false), false) == 0)
			return i;
	elog(ERROR, "unrecognized union component");
	pg_unreachable();
}

/* One signed-comparison row or one ordered triple, optionally building
 * a closed union from the first two inputs before adding the third. */
Datum
pggql_type_probe(PG_FUNCTION_ARGS)
{
	int			a = PG_GETARG_INT32(0);
	int			b = PG_GETARG_INT32(1);
	int			c = PG_GETARG_INT32(2);
	bool		nested = PG_GETARG_BOOL(3);
	bool		variants = PG_GETARG_BOOL(4);
	int			natoms = variants ? NVARIANTS : NATOMS;
	int			ninputs = variants ? NVARIANTS : NINPUTS;
	GqlValueType *types[NINPUTS];
	GqlValueType *result;
	StringInfoData buf;

	if (variants)
		variant_fixture(types);
	else
		fixture(types);
	if (a < 0 || a >= ninputs || b < -1 || b >= ninputs || c < 0 || c >= ninputs)
		elog(ERROR, "type probe index out of range");
	initStringInfo(&buf);
	if (b == -1)
	{
		for (int i = 0; i < natoms; i++)
		{
			int			sign = gql_type_precedence(types[a], types[i]);

			appendStringInfoChar(&buf, sign < 0 ? '<' : sign > 0 ? '>' : '=');
		}
		PG_RETURN_TEXT_P(cstring_to_text(buf.data));
	}
	if (nested)
	{
		GqlValueType *inner = gql_union_type(list_make2(types[a], types[b]));

		result = gql_union_type(list_make2(inner, types[c]));
	}
	else
		result = gql_union_type(list_make3(types[a], types[b], types[c]));
	appendStringInfoChar(&buf, result->nullable ? '?' : '!');
	if (result->family == GQL_TYPED_ANY && result->open)
		appendStringInfoChar(&buf, '*');
	else if (result->family == GQL_TYPED_ANY)
	{
		ListCell   *cell;

		if (list_length(result->members) < 2)
			elog(ERROR, "union should have collapsed");
		foreach(cell, result->members)
			appendStringInfo(&buf, "/%d", atom_id(types, natoms, lfirst(cell), result->nullable));
	}
	else if (result->family != GQL_TYPED_NULL)
		appendStringInfo(&buf, "/%d", atom_id(types, natoms, result, result->nullable));
	PG_RETURN_TEXT_P(cstring_to_text(buf.data));
}

/* Use SQL carriers deliberately shared by different GQL types. */
static GqlValueType *
simple_case(int i, bool nullable)
{
	static const int lengths[][2] = {
		{0, 1}, {1, 1}, {2, 7}, {7, 7}, {1, 131072}, {131072, 131072}
	};
	GqlValueType *t;

	if (i < 0 || i > 7)
		elog(ERROR, "invalid simple descriptor case");
	t = gql_value_type(i ? GQL_TYPED_STRING : GQL_TYPED_BOOL, nullable);
	if (i >= 2)
		t->bounds = (GqlTypeBounds) {GQL_BOUND_LENGTH, lengths[i - 2][0], lengths[i - 2][1]};
	return t;
}

PG_FUNCTION_INFO_V1(pggql_simple_probe);
Datum
pggql_simple_probe(PG_FUNCTION_ARGS)
{
	int			i = PG_GETARG_INT32(0);
	int			j = PG_GETARG_INT32(1);
	GqlSimpleDescriptor d;
	GqlValueType *t;

	if (j == -1)
	{
		bool		nullable = PG_GETARG_BOOL(2);

		t = gql_type_variant(simple_case(i, !nullable), nullable);
		if (!gql_simple_descriptor(t, &d))
			elog(ERROR, "missing simple descriptor");
		PG_RETURN_TEXT_P(cstring_to_text(psprintf("%d|%s|%s|%d|%d", d.nullable, d.base,
												 d.preferred, d.minimum, d.maximum)));
	}
	t = gql_combine_types(list_make2(simple_case(i, i % 2 != 0), simple_case(j, j % 3 == 2)),
						  GQL_COMBINE_STATIC);
	if (!t)
		PG_RETURN_TEXT_P(cstring_to_text("-1|-1|-1"));
	if (!gql_simple_descriptor(t, &d))
		elog(ERROR, "unknown simple result type");
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%d|%d|%d", d.nullable, d.minimum, d.maximum)));
}

PG_FUNCTION_INFO_V1(pggql_descriptor_probe);
Datum
pggql_descriptor_probe(PG_FUNCTION_ARGS)
{
	int			i = PG_GETARG_INT32(0);
	bool		nullable = PG_GETARG_BOOL(1);
	GqlTypeBounds bounds = {0};
	GqlValueType *t;
	GqlNumericDescriptor desc;
	Oid			carrier = NUMERICOID;

	if (i < 0 || i > 15)
		elog(ERROR, "invalid numeric descriptor case");
	if (i < 12)
	{
		bounds.kind = i < 6 ? GQL_BOUND_SIGNED : GQL_BOUND_UNSIGNED;
		bounds.upper = 8 << (i % 6);
		if (bounds.upper < 32)
			carrier = INT4OID;
	}
	else if (i < 14)
	{
		carrier = FLOAT8OID;
		if (i == 12)
			bounds = (GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 32};
	}
	else
		bounds = i == 14 ? (GqlTypeBounds) {GQL_BOUND_DECIMAL, 2, 8} :
			(GqlTypeBounds) {GQL_BOUND_DECIMAL, 1000, 1000};
	t = gql_numeric_type(carrier, bounds, -1, !nullable);
	if (!gql_numeric_descriptor(gql_type_variant(t, nullable), &desc))
		elog(ERROR, "missing numeric descriptor");
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%d|%s|%s|%d|" INT64_FORMAT "|" INT64_FORMAT, desc.nullable, desc.base,
											 desc.preferred, desc.radix, desc.precision, desc.scale)));
}

/* Exercise signed and unsigned precisions, equal-precision scales and
 * the boundary above the widest available binary type. */
PG_FUNCTION_INFO_V1(pggql_numeric_probe);
Datum
pggql_numeric_probe(PG_FUNCTION_ARGS)
{
	int			d = PG_GETARG_INT32(0);
	GqlTypeBounds b = {GQL_BOUND_DECIMAL, 0, d};
	GqlValueType *a;
	StringInfoData buf;

	if (d < 1 || d > 1000)
		elog(ERROR, "invalid decimal precision");
	a = gql_numeric_type(NUMERICOID, b, 0, false);
	initStringInfo(&buf);
	for (int i = 0; i < 515; i++)
	{
		GqlTypeBounds other = i < 256 ?
			(GqlTypeBounds) {GQL_BOUND_SIGNED, 0, i + 1} : i < 512 ?
			(GqlTypeBounds) {GQL_BOUND_UNSIGNED, 0, i - 255} :
			(GqlTypeBounds) {GQL_BOUND_DECIMAL, i - 513, d};
		GqlValueType *t = gql_numeric_type(NUMERICOID, other, 0, false);
		int			sign = gql_type_precedence(a, t);

		if ((sign < 0) != (gql_type_precedence(t, a) > 0) ||
			(sign > 0) != (gql_type_precedence(t, a) < 0))
			elog(ERROR, "asymmetric numeric precedence");
		appendStringInfoChar(&buf, sign < 0 ? '<' : sign > 0 ? '>' : '=');
	}
	PG_RETURN_TEXT_P(cstring_to_text(buf.data));
}

/* Two record types, six label sets and both directed and undirected
 * ends. Supply reversed labels to exercise constructor normalization. */
static GqlValueType *
reference_fixture(GqlValueType **atoms, bool edge, int i)
{
	List	   *labels;
	GqlValueType *record;

	switch (i % 6)
	{
		case 0: labels = NIL; break;
		case 1: labels = list_make1("A"); break;
		case 2: labels = list_make1("B"); break;
		case 3: labels = list_make2("B", "A"); break;
		case 4: labels = list_make2("C", "A"); break;
		default: labels = list_make2("Z", "Y"); break;
	}
	i /= 6;
	record = atoms[10 + (i & 1)];
	if (!edge)
		return gql_reference_type(GQL_TYPED_NODE, labels, record, NULL, NULL, false);
	return gql_reference_type(GQL_TYPED_EDGE, labels, record, atoms[12 + ((i >> 1) & 1)],
							  atoms[12 + ((i >> 2) & 1)], (i & 8) != 0);
}

PG_FUNCTION_INFO_V1(pggql_reference_probe);
Datum
pggql_reference_probe(PG_FUNCTION_ARGS)
{
	bool		edge = PG_GETARG_BOOL(0);
	int			row = PG_GETARG_INT32(1);
	int			n = edge ? 96 : 12;
	GqlValueType *atoms[NINPUTS];
	GqlValueType *a;
	StringInfoData buf;

	if (row < 0 || row >= n)
		elog(ERROR, "invalid reference index");
	fixture(atoms);
	a = reference_fixture(atoms, edge, row);
	initStringInfo(&buf);
	for (int i = 0; i < n; i++)
	{
		int			sign = gql_type_precedence(a, reference_fixture(atoms, edge, i));

		appendStringInfoChar(&buf, sign < 0 ? '<' : sign > 0 ? '>' : '=');
	}
	PG_RETURN_TEXT_P(cstring_to_text(buf.data));
}

/* Check the comparator over numeric descriptors near alias and rank boundaries. */
static int
canonical_numeric_order(const void *first, const void *second)
{
	const GqlValueType *const *a = first;
	const GqlValueType *const *b = second;

	return type_key(*a, *b, false);
}

PG_FUNCTION_INFO_V1(pggql_numeric_order_probe);
Datum
pggql_numeric_order_probe(PG_FUNCTION_ARGS)
{
	GqlValueType *types[4096];
	int groups[lengthof(types)];
	int used = 0;
	int64 checked = 0;
	static const int scales[] = {0, 1, 2, 3, 32, 255, 256, 1000, 16383};
	static const int precisions[] = {1, 2, 3, 7, 8, 15, 16, 31, 32, 77, 78, 255, 256, 1000};

	(void) fcinfo;

	for (int nullable = 0; nullable < 2; nullable++)
	{
		for (int width = 1; width <= 256; width++)
		{
			types[used++] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_SIGNED, 0, width}, 0, nullable);
			types[used++] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_UNSIGNED, 0, width}, 0, nullable);
		}
		types[used++] = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {0}, 0, nullable);
		types[used++] = gql_numeric_type(FLOAT8OID, (GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 32}, 0, nullable);
		for (size_t i = 0; i < lengthof(scales); i++)
		{
			int scale = scales[i];
			int max = 131072 + scale;

			types[used++] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scale, nullable);
			for (int p = max - 1; p <= max + 1; p++)
			{
				types[used++] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_DECIMAL, scale, p}, scale, nullable);
				types[used++] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_UNSIGNED_DECIMAL, scale, p}, scale, nullable);
			}
			for (size_t j = 0; j < lengthof(precisions); j++)
			{
				if (scale > precisions[j])
					continue;
				types[used++] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_DECIMAL, scale, precisions[j]}, scale, nullable);
				types[used++] = gql_numeric_type(NUMERICOID, (GqlTypeBounds) {GQL_BOUND_UNSIGNED_DECIMAL, scale, precisions[j]}, scale, nullable);
			}
		}
	}
	if (used >= (int) lengthof(types))
		elog(ERROR, "numeric coherence fixture too large");
	qsort(types, used, sizeof(types[0]), canonical_numeric_order);
	groups[0] = 0;
	for (int i = 1; i < used; i++)
		groups[i] = groups[i - 1] + (type_key(types[i - 1], types[i], false) != 0);
	for (int a = 0; a < used; a++)
		for (int b = a; b < used; b++)
		{
			int expected = groups[a] == groups[b] ? 0 : -1;
			int forward = type_key(types[a], types[b], false);
			int backward = type_key(types[b], types[a], false);
			int precedes = gql_type_precedence(types[a], types[b]);

			if (compare_int(forward, 0) != expected || compare_int(backward, 0) != -expected ||
				compare_int(precedes, 0) != expected)
				elog(ERROR, "incoherent numeric comparison %d/%d -> %d/%d/%d expected %d: (%u,%d,%d,%d," INT64_FORMAT ",%d) (%u,%d,%d,%d," INT64_FORMAT ",%d)",
					 a, b, forward, backward, precedes, expected,
					 types[a]->family, types[a]->bounds.kind, types[a]->bounds.lower, types[a]->bounds.upper, types[a]->scale, types[a]->nullable,
					 types[b]->family, types[b]->bounds.kind, types[b]->bounds.lower, types[b]->bounds.upper, types[b]->scale, types[b]->nullable);
			checked++;
		}
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%d descriptors, %d equivalence classes and " INT64_FORMAT " type pairs",
											 used, groups[used - 1] + 1, checked)));
}
