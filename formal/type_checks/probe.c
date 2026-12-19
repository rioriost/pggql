/* SPDX-License-Identifier: MIT */

/* Test-only module. Compile the actual type algebra in this translation
 * unit so we can identify the output by structural key, independently of
 * the precedence comparisons under test. No installed SQL entry points. */
#include "../../src/query/types.c"

#include "fmgr.h"
#include "utils/builtins.h"

PG_MODULE_MAGIC;
PG_FUNCTION_INFO_V1(pggql_type_probe);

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
