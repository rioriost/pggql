/* SPDX-License-Identifier: MIT */
/* Inspect the real nullability change on finite descriptor trees. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint32_t uint32;
typedef int64_t int64;
typedef unsigned Oid;
enum { NUMERICOID = 1700, FLOAT8OID = 701, INT4OID = 23, INT8OID = 20 };

typedef void *ListCell;
typedef struct
{
	unsigned	n;
	ListCell	items[4];
} List;

#define NIL NULL
#define lfirst(cell) (*(cell))
#define foreach(c,l) for ((c) = (l) ? (l)->items : NULL; (l) && (c) < (l)->items + (l)->n; (c)++)
#define elog(...) abort()
#define palloc_object(type) allocate(sizeof(type))
#define palloc0_object(type) allocate(sizeof(type))

static void *pool[320];
static size_t sizes[320];
static unsigned used;

static void *
allocate(size_t size)
{
	if (used == sizeof(pool) / sizeof(*pool) || !(pool[used] = calloc(1, size)))
		abort();
	sizes[used] = size;
	return pool[used++];
}

static int
list_length(const List *list)
{
	return list ? list->n : 0;
}

static void *
list_nth(const List *list, int index)
{
	if (index < 0 || index >= list_length(list))
		abort();
	return list->items[index];
}

static List *
lappend(List *list, void *p)
{
	if (!list)
		list = palloc_object(List);
	if (list->n == sizeof(list->items) / sizeof(*list->items))
		abort();
	list->items[list->n++] = p;
	return list;
}

#include "variant_functions.h"

static GqlValueType *
record(GqlValueType *v, GqlValueType *other, bool nullable)
{
	GqlValueType *r = gql_value_type(GQL_TYPED_RECORD, nullable);

	r->open = false;
	if (other)
		r->fields = lappend(r->fields, gql_type_field("aux", other));
	r->fields = lappend(r->fields, gql_type_field("v", v));
	return r;
}

static GqlValueType *
node(GqlValueType *property, bool nullable, bool second)
{
	GqlValueType *r = gql_value_type(GQL_TYPED_NODE, nullable);

	r->open = false;
	r->element = record(property, NULL, false);
	r->labels = lappend(r->labels, (void *) (second ? "Person" : "Address"));
	r->constraint_sql = second ? "(:Person)" : "(:Address)";
	r->type_name = second ? "Person" : "Address";
	return r;
}

static GqlValueType *
terminal(unsigned seed, bool nullable)
{
	GqlValueType *t;

	switch (seed % 6)
	{
		case 0:
			return gql_value_type(GQL_TYPED_BOOL, nullable);
		case 1:
			return gql_numeric_type(NUMERICOID,
									(GqlTypeBounds) {GQL_BOUND_DECIMAL, 3, 18}, 3, nullable);
		case 2:
			return gql_numeric_type(FLOAT8OID,
									(GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 32}, 0, nullable);
		case 3:
			return gql_value_type(GQL_TYPED_ANY, nullable);
		case 4:
			return gql_value_type(GQL_TYPED_NULL, nullable);
		default:
			t = gql_value_type(GQL_TYPED_STRING, nullable);
			t->bounds = (GqlTypeBounds) {GQL_BOUND_LENGTH, 1, 100};
			return t;
	}
}

static GqlValueType *
tree(unsigned seed, unsigned depth, bool nullable)
{
	GqlValueType *v;
	GqlValueType *t;
	unsigned	slot = seed % 8;

	if (!depth)
		return terminal(seed, nullable);
	v = tree(seed / 2 + 3 * depth, depth - 1, slot == 2 ? nullable : !nullable);
	switch (slot)
	{
		case 0:
			t = gql_value_type(GQL_TYPED_LIST, nullable);
			t->open = false;
			t->max_items = 3000000000LL + depth;
			t->group = (seed / 8) % 2 != 0;
			t->element = v;
			return t;
		case 1:
			return record(v, terminal(0, false), nullable);
		case 2:
			t = gql_value_type(GQL_TYPED_ANY, nullable);
			t->open = false;
			t->members = lappend(t->members, v);
			t->members = lappend(t->members, terminal(1, nullable));
			return t;
		case 3:
			return node(v, nullable, true);
		case 4:
			t = gql_value_type(GQL_TYPED_EDGE, nullable);
			t->open = false;
			t->directed = (seed / 8) % 2 != 0;
			t->constraint_sql = "(:Address)-[:To]->(:Person)";
			t->type_name = "To";
			t->labels = lappend(NULL, (void *) t->type_name);
			t->element = record(terminal(5, true), NULL, false);
			t->source = node(terminal(1, false), false, false);
			t->target = node(v, false, true);
			return t;
		case 5:
			t = gql_value_type(GQL_TYPED_GRAPH, nullable);
			t->open = false;
			t->members = lappend(t->members, node(v, false, true));
			t->members = lappend(t->members, node(terminal(2, false), false, false));
			return t;
		case 6:
			return gql_binding_table_type(record(v, NULL, false), nullable);
		default:
			return record(v, terminal(3, true), nullable);
	}
}

static int
tag(const GqlValueType *t)
{
	switch (t->family)
	{
		case GQL_TYPED_BOOL: return 'b';
		case GQL_TYPED_DEC: return 'd';
		case GQL_TYPED_FLOAT: return 'f';
		case GQL_TYPED_ANY: return t->open ? 'a' : 'u';
		case GQL_TYPED_NULL: return 'z';
		case GQL_TYPED_STRING: return 's';
		case GQL_TYPED_LIST: return 'l';
		case GQL_TYPED_RECORD: return 'r';
		case GQL_TYPED_NODE: return 'n';
		case GQL_TYPED_EDGE: return 'e';
		case GQL_TYPED_GRAPH: return 'g';
		case GQL_TYPED_TABLE: return 't';
		default: abort();
	}
}

static void
emit(const GqlValueType *t)
{
	ListCell   *cell;

	putchar(tag(t));
	putchar('0' + t->nullable);
	putchar('(');
	foreach(cell, t->members)
		emit(lfirst(cell));
	putchar(':');
	if (t->element)
		emit(t->element);
	foreach(cell, t->fields)
		emit(((const GqlTypeField *) lfirst(cell))->type);
	if (t->source)
		emit(t->source);
	if (t->target)
		emit(t->target);
	putchar(')');
}

/* The copy contract addresses a C object without recursive updates.
 * In a closed union only the member list can change additionally. */
static bool
retained(const GqlValueType *a, const GqlValueType *b)
{
	return a->family == b->family && a->open == b->open && a->group == b->group &&
		a->directed == b->directed && a->bounds.kind == b->bounds.kind &&
		a->bounds.lower == b->bounds.lower && a->bounds.upper == b->bounds.upper &&
		a->scale == b->scale && a->max_items == b->max_items && a->element == b->element &&
		a->fields == b->fields && a->constraint_sql == b->constraint_sql &&
		a->type_name == b->type_name && a->labels == b->labels &&
		a->source == b->source && a->target == b->target;
}

static void
check_change(const GqlValueType *a, const GqlValueType *b, bool start, bool end)
{
	bool		active = a->family == GQL_TYPED_ANY && !a->open;

	if (a->nullable != start || b->nullable != end || !retained(a, b) ||
		(a == b) != (start == end))
		abort();
	if (!active || start == end)
	{
		if (a->members != b->members)
			abort();
		return;
	}
	if (!a->members || !b->members || a->members == b->members ||
		a->members->n != b->members->n)
		abort();
	for (unsigned i = 0; i < a->members->n; i++)
		check_change(a->members->items[i], b->members->items[i], start, end);
}

static unsigned char snapshot[320][sizeof(GqlValueType)];

static void
capture(unsigned count)
{
	for (unsigned i = 0; i < count; i++)
	{
		if (sizes[i] > sizeof(*snapshot))
			abort();
		memcpy(snapshot[i], pool[i], sizes[i]);
	}
}

static void
check_immutable(unsigned count)
{
	for (unsigned i = 0; i < count; i++)
		if (memcmp(snapshot[i], pool[i], sizes[i]))
			abort();
}

static void
trial(unsigned seed, unsigned depth, bool start, bool end)
{
	GqlValueType *original = tree(seed, depth, start);
	unsigned	prior = used;
	GqlValueType *changed;
	GqlValueType *restored;

	capture(prior);
	changed = gql_type_variant(original, end);
	check_immutable(prior);
	prior = used;
	capture(prior);
	restored = gql_type_variant(changed, start);
	check_immutable(prior);
	check_change(original, changed, start, end);
	check_change(changed, restored, end, start);
	emit(original);
	putchar('|');
	emit(changed);
	putchar('|');
	emit(restored);
	putchar(';');
	while (used)
		free(pool[--used]);
}

static void
projected_path(unsigned mask)
{
	GqlValueType *base = terminal(1, (mask & 1) != 0);
	GqlValueType *value = base;

	for (unsigned depth = 1; depth <= 8; depth++)
		value = record(value, terminal(0, false), (mask & (1U << depth)) != 0);
	for (unsigned depth = 0; depth < 8; depth++)
	{
		if (gql_projected_field_type(value, "missing"))
			abort();
		value = gql_projected_field_type(value, "v");
		if (!value)
			abort();
	}
	if (value->family != base->family || value->scale != base->scale ||
		value->bounds.kind != base->bounds.kind ||
		value->bounds.lower != base->bounds.lower || value->bounds.upper != base->bounds.upper)
		abort();
	putchar(value->nullable ? '1' : '0');
	while (used)
		free(pool[--used]);
}

int
main(void)
{
	for (unsigned depth = 0; depth <= 8; depth++)
	{
		for (unsigned seed = 0; seed < 64; seed++)
			for (int start = 0; start <= 1; start++)
				for (int end = 0; end <= 1; end++)
					trial(seed, depth, start, end);
		putchar('\n');
	}
	for (unsigned mask = 0; mask < 512; mask++)
		projected_path(mask);
	putchar('\n');
	return 0;
}
