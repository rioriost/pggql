/* SPDX-License-Identifier: MIT */
/* Differential driver for workingSite, workingImage and publishesWorking.
 * Substitute bounded allocations, PostgreSQL lists and nonlocal errors.
 * The production code chooses the field order and performs all lookups. */
#include <stdbool.h>
#include <setjmp.h>
#include <stdint.h>
#include <inttypes.h>
typedef int64_t int64;
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "record_width.h"

typedef unsigned uint32;
enum { GQL_TYPED_ANY, GQL_TYPED_LIST, GQL_TYPED_RECORD, GQL_TYPED_NODE,
	GQL_TYPED_EDGE, GQL_TYPED_GRAPH, GQL_TYPED_TABLE, GQL_TYPED_FLOAT,
	GQL_TYPED_BOOL, GQL_TYPED_STRING, GQL_TYPED_DEC };
typedef unsigned Oid;
enum { BOOLOID = 16, INT8OID = 20, INT4OID = 23, FLOAT8OID = 701, NUMERICOID = 1700 };
enum { GQL_BOUND_NONE, GQL_BOUND_SIGNED, GQL_BOUND_FLOAT32 };
typedef struct { int kind, lower, upper; } GqlTypeBounds;
typedef struct
{
	enum { jbvNull, jbvBool, jbvString, jbvNumeric } type;
	union { int numeric; } val;
} JsonbValue;
typedef struct List List;
typedef struct GqlValueType
{
	uint32		family;
	bool		open;
	bool		nullable;
	int			max_items;
	int64		scale;
	struct GqlValueType *element;
	List	   *fields;
	GqlTypeBounds bounds;
} GqlValueType;
typedef struct
{
	const char *name;
	GqlValueType *type;
} GqlTypeField;
typedef GqlTypeField *ListCell;
struct List
{
	int			n;
	ListCell	cells[4];
};
static List lists[32];
static GqlValueType values[16], leaves[4];
static GqlTypeField literal_fields[4];
static int nf;
static int32_t floating_scale(bool single);
static int nl, nv;
static jmp_buf error_exit;

#define NIL NULL
#define ereport(...) longjmp(error_exit, 1)
#define elog(...) longjmp(error_exit, 1)
#define pg_unreachable() abort()
#define palloc0_object(type) new_value()
#define palloc_object(type) new_field()
#define numeric_scale 0
#define DatumGetInt32(value) (value)
#define NumericGetDatum(value) (value)
#define DirectFunctionCall1(fn,arg) ((fn) == numeric_scale ? (arg) : (abort(),0))
#define gql_carrier_family(oid) ((oid) == BOOLOID ? GQL_TYPED_BOOL : GQL_TYPED_DEC)
#define lfirst(c) (*(c))
#define list_length(l) ((l) ? (l)->n : 0)
#define list_nth(l,i) ((l)->cells[i])
#define list_nth_cell(l,i) (&(l)->cells[i])
#define foreach(c,l) for ((c) = (l) ? (l)->cells : NULL; (l) && (c) < (l)->cells + (l)->n; (c)++)

static GqlValueType *
new_value(void)
{
	if (nv >= 16)
		abort();
	values[nv] = (GqlValueType) {0};
	return &values[nv++];
}

static GqlTypeField *
new_field(void)
{
	if (nf >= 4)
		abort();
	return &literal_fields[nf++];
}

static List *
new_list(void)
{
	if (nl >= 32)
		abort();
	lists[nl] = (List) {0};
	return &lists[nl++];
}

static List *
list_copy(List *source)
{
	List	   *copy;

	if (source == NULL)
		return NULL;
	copy = new_list();
	*copy = *source;
	return copy;
}

static List *
lappend(List *list, GqlTypeField *field)
{
	if (!list)
		list = new_list();
	if (list->n >= 4)
		abort();
	list->cells[list->n++] = field;
	return list;
}

static void
list_sort(List *list, int (*cmp) (const ListCell *, const ListCell *))
{
	for (int i = 1; i < list_length(list); i++)
		for (int j = i; j > 0 && cmp(&list->cells[j - 1], &list->cells[j]) > 0; j--)
		{
			ListCell	previous = list->cells[j - 1];

			list->cells[j - 1] = list->cells[j];
			list->cells[j] = previous;
		}
}

#include "binding_functions.h"
#include "literal_table_functions.h"

static List *
columns(const char *names)
{
	static GqlTypeField fields[] = {{"a", &leaves[0]}, {"b", &leaves[1]},
		{"c", &leaves[2]}, {"d", &leaves[3]}};
	List	   *list = NIL;

	for (; *names; names++)
		list = lappend(list, &fields[*names - 'a']);
	return list;
}

/* Probe the real record constructor before tracing the working tables.
 * The untouched source order and strict name order are independent. */
static void
check_constructor(void)
{
	List	   *source = columns("cab");
	GqlValueType *optional = gql_record_type(source, true);
	GqlValueType *required = gql_record_type(source, false);

	if (optional == required || !optional->nullable || required->nullable ||
		!gql_closed_record(optional) || !gql_material_row(required) ||
		optional->fields == source || required->fields == source ||
		optional->fields == required->fields || source->n != 3 ||
		list_length(optional->fields) != 3 || list_length(required->fields) != 3)
		abort();
	for (int i = 0; i < 3; i++)
		if (source->cells[i]->name[0] != "cab"[i] ||
			optional->fields->cells[i] != source->cells[(i + 1) % 3] ||
			required->fields->cells[i] != optional->fields->cells[i])
			abort();
}

static void
emit(List *list)
{
	ListCell   *cell;

	foreach(cell, list)
	{
		const GqlTypeField *field = lfirst(cell);

		if (field->type != &leaves[field->name[0] - 'a'])
			abort();
		putchar(field->name[0]);
	}
	putchar('.');
}

static void
observe(const GqlValueType *fixed, GqlWorkingTypes site)
{
	GqlStatementTypes statement = {.output = site, .result = site.table};

	if (!gql_returns_working_table(&statement) || site.record != fixed)
		abort();
	putchar(site.ordered ? '1' : '0');
	putchar(site.has_preference ? '1' : '0');
	emit(site.table->element->fields);
	emit(site.preferred);
	emit(gql_effective_columns(&site));
}

static void
layout(const char *record, const char *heading, const char *remove, bool prefer, bool ordered)
{
	GqlWorkingTypes table;
	GqlValueType *fixed;
	GqlValueType *drop;
	List	   *fields;

	nv = nl = 0;
	fixed = gql_record_type(columns(record), false);
	drop = gql_record_type(columns(remove), false);
	fields = columns(heading);
	if (setjmp(error_exit))
	{
		putchar('!');
		return;
	}
	table = gql_working_table(fixed, fields, prefer);
	observe(fixed, table);
	table.ordered = ordered;
	observe(fixed, gql_without_columns(&table, drop));
	observe(fixed, table);
	emit(fields);
}

/* Compare field and payload identities separately. Incoming fields use
 * equal but independently allocated names in the opposite source order. */
static GqlValueType payloads[8];

static int
encode_type(const GqlValueType *type)
{
	if (!type)
		return '-';
	for (int i = 0; i < 8; i++)
		if (type == &payloads[i])
			return '0' + i;
	abort();
}

static void
amend(int original, int incoming, int mode)
{
	const char *names[] = {"🙂", "ab", "a", "あ"};
	const char *keys[] = {"A", "a", "aa", "ab", "あ", "う", "🙂", "🙃"};
	char		copies[4][8] = {"🙂", "ab", "a", "あ"};
	GqlTypeField fields[8];
	List	   *left;
	List	   *right;
	GqlValueType *a;
	GqlValueType *b;
	GqlValueType *row;
	ListCell   *cell;

	if (setjmp(error_exit))
		abort();
	left = right = NIL;
	nv = nl = 0;
	for (int i = 0; i < 4; i++)
	{
		int			j = 3 - i;

		fields[i] = (GqlTypeField) {names[i], &payloads[i]};
		fields[j + 4] = (GqlTypeField) {copies[j], &payloads[j + 4]};
		if (original & (1 << i))
			left = lappend(left, &fields[i]);
		if (incoming & (1 << j))
			right = lappend(right, &fields[j + 4]);
	}
	a = gql_record_type(left, mode & 1);
	b = gql_record_type(right, mode & 2);
	row = gql_amend_record_type(a, b);
	if (!gql_closed_record(row) || row == a || row == b)
		abort();
	putchar(row->nullable ? '1' : '0');
	foreach(cell, row->fields)
	{
		int			code = encode_type(lfirst(cell)->type);

		if (code == '-' || lfirst(cell) != &fields[code - '0'])
			abort();
		putchar(code);
	}
	putchar('.');
	for (int i = 0; i < 8; i++)
		putchar(encode_type(gql_closed_field_type(row, keys[i])));
	putchar(';');
}

static const char *const literal_keys[] = {"a", "A", "aa", "é", "あ"};

static void
emit_literal_type(const GqlValueType *type)
{
	char		family;

	if (!type)
	{
		fputs("-|", stdout);
		return;
	}
	if (type->open || type->max_items != -1 || type->fields || type->element ||
		type->bounds.kind || type->bounds.lower || type->bounds.upper)
		abort();
	switch (type->family)
	{
		case GQL_TYPED_BOOL: family = 'B'; break;
		case GQL_TYPED_STRING: family = 'S'; break;
		case GQL_TYPED_DEC: family = 'D'; break;
		case GQL_TYPED_FLOAT: family = 'F'; break;
		default: abort();
	}
	printf("%c%d,%" PRId64 "|", family, type->nullable, type->scale);
}

static void
literal_heading(const char *order, unsigned sample, bool nullable)
{
	static const JsonbValue literals[] = {
		{.type = jbvNull}, {.type = jbvBool}, {.type = jbvString}, {.type = jbvNumeric},
		{.type = jbvNumeric, .val.numeric = 0}, {.type = jbvNumeric, .val.numeric = 1},
		{.type = jbvNumeric, .val.numeric = 3}, {.type = jbvNumeric, .val.numeric = 16383}
	};
	List	   *fields = NIL;
	GqlValueType *row;
	GqlValueType *table;

	nv = nl = nf = 0;
	for (const char *name = order; *name; name++)
	{
		unsigned	index = sample % (sizeof(literals) / sizeof(*literals));
		GqlValueType *field = table_literal_field(&literals[index], index == 3);

		fields = lappend(fields, gql_type_field(literal_keys[*name - '0'], field));
		sample /= sizeof(literals) / sizeof(*literals);
	}
	row = gql_record_type(fields, false);
	table = gql_binding_table_type(row, nullable);
	if (table->family != GQL_TYPED_TABLE || table->open || table->element != row ||
		!gql_material_row(row) || list_length(row->fields) != (int) strlen(order) ||
		list_length(fields) != list_length(row->fields))
		abort();
	putchar(table->nullable ? '1' : '0');
	for (int i = 0; i < list_length(row->fields); i++)
	{
		const GqlTypeField *field = list_nth(row->fields, i);
		unsigned	index = 0;

		if (strcmp(list_nth(fields, i)->name, literal_keys[order[i] - '0']))
			abort();
		while (index < sizeof(literal_keys) / sizeof(*literal_keys) &&
			   strcmp(literal_keys[index], field->name))
			index++;
		if (index == sizeof(literal_keys) / sizeof(*literal_keys))
			abort();
		putchar('0' + index);
	}
	putchar(':');
	for (unsigned i = 0; i < sizeof(literal_keys) / sizeof(*literal_keys); i++)
		emit_literal_type(gql_closed_field_type(row, literal_keys[i]));
	putchar(';');
}

static void
literal_observations(void)
{
	static const char *const layouts[] = {"", "3", "10", "20", "241", "310", "431", "123", "321"};

	for (unsigned i = 0; i < sizeof(layouts) / sizeof(*layouts); i++)
	{
		unsigned	samples = 1;

		for (size_t n = 0; n < strlen(layouts[i]); n++)
			samples *= 8;
		for (unsigned j = 0; j < samples; j++)
			for (int n = 0; n <= 1; n++)
				literal_heading(layouts[i], j, n);
	}
	putchar('\n');
	for (int scale = 0; scale <= 16383; scale++)
	{
		JsonbValue	value = {.type = jbvNumeric, .val.numeric = scale};
		const GqlValueType *type;

		nv = 0;
		type = table_literal_field(&value, false);
		if (type->family != GQL_TYPED_DEC || type->nullable || type->open)
			abort();
		printf("%" PRId64 "|", type->scale);
	}
}

int
main(int argc, char **argv)
{
	const char *records[] = {"", "a", "c", "ac", "d"};
	const char *headings[] = {"", "a", "c", "ab", "ba", "cab", "bca", "cba", "aa", "aba", "d"};
	const char *removals[] = {"", "a", "b", "c", "ab", "bc", "ac", "abc"};

	if (argc == 2 && !strcmp(argv[1], "--literals"))
	{
		if (setjmp(error_exit))
			return EXIT_FAILURE;
		literal_observations();
		return 0;
	}
	if (argc != 1)
		abort();
	check_constructor();
	for (int r = 0; r < 5; r++)
		for (int h = 0; h < 11; h++)
			for (int d = 0; d < 8; d++)
				for (int m = 0; m < 4; m++)
				{
					layout(records[r], headings[h], removals[d], m & 2, m & 1);
					putchar(';');
				}
	putchar('\n');
	for (int m = 0; m < 512; m++)
	{
		GqlValueType row = {.family = m & 4 ? GQL_TYPED_RECORD : GQL_TYPED_TABLE,
			.open = (m & 2) != 0, .nullable = (m & 1) != 0};
		GqlValueType table = {.family = m & 64 ? GQL_TYPED_TABLE : GQL_TYPED_RECORD,
			.open = (m & 32) != 0, .nullable = (m & 16) != 0, .element = m & 8 ? &row : NULL};
		GqlValueType copy = table;
		GqlStatementTypes statement = {.output.table = m & 256 ? &table : &copy,
			.result = m & 128 ? &table : NULL};

		putchar(gql_returns_working_table(&statement) ? '1' : '0');
	}
	putchar('\n');
	for (int n = 524287; n <= 524289; n++)
		for (int extra = 0; extra < 3; extra++)
			putchar(gql_record_fields_fit(n, extra) ? '1' : '0');
	putchar('\n');
	for (int l = 0; l < 16; l++)
		for (int r = 0; r < 16; r++)
			for (int m = 0; m < 4; m++)
				amend(l, r, m);
	return 0;
}
