/* SPDX-License-Identifier: MIT */
/* Exercise the production comparator on Boolean, date and bounded
 * list descriptors. Abort if an unsupported comparison path executes. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "site_domain.h"
#include "property_families.h"

typedef uint32_t uint32;
typedef int64_t int64;
typedef void *ListCell;
typedef struct { int n; ListCell values[3]; } List;
typedef struct GqlValueType
{
	uint32		family;
	bool		nullable, open, group, directed;
	int64		max_items;
	struct { int kind; int64 lower, upper; } bounds;
	List	   *fields, *members, *labels;
	const char *type_name;
	struct GqlValueType *element, *source, *target;
} GqlValueType;
typedef struct { const char *name; GqlValueType *type; } GqlTypeField;
typedef struct { List *labels; GqlValueType *property_record; } GqlEndpointType;
typedef struct
{
	List	   *key_labels, *labels;
	GqlValueType *property_record;
	bool		undirected, has_key;
	GqlEndpointType source, target;
} GqlElementType;
typedef struct { bool rejected; } GqlParser;
typedef int GqlSimpleDescriptor;

static const List *tracking;
static int last, visits[3];

static void *
at(const List *list, int i)
{
	if (!list || i < 0 || i >= list->n)
		exit(30);
	/* Each actual index can be visited once in the search and once
	 * more when fetching the matched type. Never revisit earlier keys. */
	if (list == tracking)
	{
		if (i < last || ++visits[i] > 2)
			exit(31);
		last = i;
	}
	return list->values[i];
}

#define NIL NULL
#define list_length(l) ((l) ? (l)->n : 0)
#define list_nth(l,i) at(l,i)
#define lfirst(c) (*(c))
#define forboth(l,a,r,b) for ((l) = (a) ? (a)->values : NULL, (r) = (b) ? (b)->values : NULL; \
	(a) && (l) < (a)->values + (a)->n; (l)++, (r)++)
#define check_stack_depth() ((void) 0)
#define elog(...) abort()
#define pg_unreachable() abort()
#define PG_INT64_MAX INT64_MAX
#define parse_error(p,...) ((p)->rejected = true)
#define union_direction(...) (abort(), 0)
#define material_order(...) (abort(), 0)
#define numeric_precedence_step(a,b,p,q,f) (*(f) = true, abort(), 0)
#define gql_simple_descriptor(a,x) ((void) (x), abort(), false)
#define character_order(...) (abort(), 0)
#define Min(x,y) ((x) < (y) ? (x) : (y))
#include "descriptor_labels.h"

#include "property_comparison.h"
#include "property_shape.h"
#include "property_labels.h"
#include "type_implication.h"
#include "edge_implication.h"

/* Reference normalization only needs these stubs for the new EDGE
 * descriptor, whose own label list is empty. Its two NODE descriptors
 * carry canonical lists. No PostgreSQL allocator or sort is exercised. */
static GqlValueType edge;

static GqlValueType *
gql_value_type(uint32 family, bool nullable)
{
	if (family != GQL_TYPED_EDGE || nullable)
		abort();
	edge = (GqlValueType) {.family = family};
	return &edge;
}

#define ereport(...) abort()
#define gql_binding_table_type(...) (abort(), (GqlValueType *) NULL)
#define list_copy(l) ((l) ? (abort(), (List *) NULL) : (List *) NULL)
#define list_sort(l,cmp) ((void) 0)
#define list_nth_cell(l,i) (&(l)->values[i])
#include "property_reference.h"

static GqlValueType types[10];
static const char *const names[] = {"a", "b", "c"};

static void
record(List *list, GqlTypeField *fields, int code)
{
	list->n = 0;
	for (int i = 0; i < 3; i++)
	{
		int			k = code % 5;

		code /= 5;
		if (!k)
			continue;
		fields[i] = (GqlTypeField) {names[i], &types[k - 1]};
		list->values[list->n++] = &fields[i];
	}
}

static void
shape(int required, int actual)
{
	List		a, b;
	GqlTypeField x[3], y[3];
	GqlValueType r = {.fields = &a}, s = {.fields = &b};
	int			first = 0;

	record(&a, x, required);
	record(&b, y, actual);
	tracking = &b;
	/* Check every prefix, including the full comparison after a miss. */
	for (int n = a.n, i = 0; i <= n; i++)
	{
		a.n = i;
		last = -1;
		memset(visits, 0, sizeof(visits));
		if (property_shape_matches(&r, &s))
		{
			if (i > first + 1)
				exit(32);
			first = i;
		}
		else if (i == 0)
			exit(33);
	}
	tracking = NULL;
	putchar('0' + first);
}

static List
labels(int mask)
{
	List		result = {0};

	for (int i = 0; i < 3; i++)
		if (mask & (1 << i))
			result.values[result.n++] = (void *) names[i];
	return result;
}

static void
implication(int a, int b, int key, int value)
{
	List		left = labels(a), right = labels(b), keys = labels(key);
	List		require, actual;
	GqlTypeField x[3], y[3];
	GqlValueType r = {.fields = &require}, s = {.fields = &actual};
	GqlElementType sub = {.labels = &left, .property_record = &s};
	GqlElementType super = {.key_labels = key ? &keys : NIL, .labels = &right, .property_record = &r};
	GqlParser	parser = {0};

	record(&require, x, 2);
	record(&actual, y, value);
	check_node_implication(&parser, &sub, &super);
	putchar(parser.rejected ? '0' : '1');
}

static void
lookup(int mask, int key, int requested)
{
	List		a = labels(mask), b = labels(key), c = labels(requested);
	GqlElementType node = {.key_labels = key ? &b : NIL, .labels = &a};

	putchar(node_type_matches_labels(&node, &c) ? '1' : '0');
}

/* Test the two production predicates for SR7 independently of any
 * implication. This tests endpoint shapes, not the edge parser. */
static void
covers(int a, int b, int x, int y)
{
	List		left = labels(a), right = labels(b), sub, super;
	GqlTypeField f[3], g[3];
	GqlValueType r = {.fields = &sub}, s = {.fields = &super};

	record(&sub, f, x);
	record(&super, g, y);
	putchar(contains_type_labels(&left, &right) && property_shape_matches(&s, &r) ? '1' : '0');
}

static void
normalize(int a, int b, bool directed)
{
	List		left = labels(a), right = labels(b);
	GqlValueType record = {.family = GQL_TYPED_RECORD};
	GqlValueType sub = {.family = GQL_TYPED_NODE, .labels = &left, .element = &record};
	GqlValueType super = {.family = GQL_TYPED_NODE, .labels = &right, .element = &record};
	GqlValueType *e = gql_reference_type(GQL_TYPED_EDGE, NIL, &record, &sub, &super, directed);

	if (e->directed != directed || e->element != &record)
		exit(35);
	if (e->source == &sub && e->target == &super)
		putchar('0');
	else if (e->source == &super && e->target == &sub)
		putchar('1');
	else
		exit(36);
}

/* The base-5 fixture has three single-letter fields and four scalar
 * types. Give the second operand its own list, fields, names and types
 * so type_key cannot answer equality by pointer identity alone. */
typedef struct
{
	GqlValueType descriptor;
	List		row;
	GqlTypeField fields[3];
	GqlValueType leaves[3];
	char		keys[3][2];
} RecordCopy;

static void
independent_record(RecordCopy *copy, int code)
{
	record(&copy->row, copy->fields, code);
	for (int i = 0; i < copy->row.n; i++)
	{
		GqlTypeField *field = list_nth(&copy->row, i);

		if (strlen(field->name) != 1)
			abort();
		memcpy(copy->keys[i], field->name, sizeof(copy->keys[i]));
		copy->leaves[i] = *field->type;
		field->name = copy->keys[i];
		field->type = &copy->leaves[i];
	}
	copy->descriptor = (GqlValueType) {.family = GQL_TYPED_RECORD, .fields = &copy->row};
}

/* Force the equal-key branch even for empty and multi-field records.
 * Codes encode absence, family and nullability at every field, so
 * integer equality is an independent oracle for all 125² pairs. */
static void
same_key_records(void)
{
	List		key = labels(1);
	List		row;
	GqlTypeField fields[3];
	GqlValueType actual = {.family = GQL_TYPED_RECORD, .fields = &row};
	GqlElementType sub = {.labels = &key, .key_labels = &key, .has_key = true,
		.property_record = &actual};
	GqlElementType super = sub;
	RecordCopy	copy;

	for (int i = 0; i < 125; i++)
	{
		record(&row, fields, i);
		if (!edge_admits(&sub, &sub))
			exit(37);
		for (int j = 0; j < 125; j++)
		{
			independent_record(&copy, j);
			super.property_record = &copy.descriptor;
			if (edge_admits(&sub, &super) != (i == j))
				exit(38);
		}
	}
}

/* §18.1 SR14–16. Exercise omitted, empty and explicit keys, local
 * fields of different nullability, and all orientations of two nodes.
 * The third scenario differs only by the endpoint property. */
static void
pairs(void)
{
	static const int masks[] = {1, 1, 1, 1, 2, 2, 3, 3};
	static const int keys[] = {-1, 0, 1, 1, 2, 0, 1, -1};
	static const int fields[] = {1, 1, 1, 2, 2, 1, 1, 0};
	List		sets[4], rows[3];
	GqlTypeField f[3][3];
	GqlValueType records[3];
	RecordCopy	copies[3];
	GqlElementType edges[8] = {0};

	for (int i = 0; i < 4; i++)
		sets[i] = labels(i);
	for (int i = 0; i < 3; i++)
	{
		record(&rows[i], f[i], i);
		independent_record(&copies[i], i);
		records[i] = (GqlValueType) {.family = GQL_TYPED_RECORD, .fields = &rows[i]};
	}
	for (int i = 0; i < 8; i++)
	{
		edges[i].labels = &sets[masks[i]];
		edges[i].key_labels = keys[i] > 0 ? &sets[keys[i]] : NIL;
		edges[i].has_key = keys[i] >= 0;
		edges[i].property_record = &records[fields[i]];
	}
	for (int i = 0; i < 5; i++)
	{
		GqlEndpointType nodes[] = {
			{&sets[1], &records[1]},
			{&sets[i == 0 ? 2 : i == 1 ? 3 : 1], &records[i == 2 ? 2 : 1]}
		};

		/* The final two blocks pair the unrestricted SQL endpoint
		 * with a declared empty record and a populated record. */
		if (i >= 3)
		{
			if (i == 3)
				putchar('\n');
			nodes[0] = (GqlEndpointType) {NIL, NULL};
			nodes[1] = (GqlEndpointType) {i == 3 ? NIL : &sets[1], &records[i - 3]};
		}
		for (int a = 0; a < 64; a++)
			for (int b = 0; b < 64; b++)
			{
				GqlElementType s = edges[a / 8], t = edges[b / 8];
				bool		admitted;

				s.undirected = (a & 4) != 0;
				s.source = nodes[(a >> 1) & 1];
				s.target = nodes[a & 1];
				t.undirected = (b & 4) != 0;
				t.source = nodes[(b >> 1) & 1];
				t.target = nodes[b & 1];
				admitted = edge_admits(&s, &t);
				t.property_record = &copies[fields[b / 8]].descriptor;
				if (admitted != edge_admits(&s, &t))
					exit(39);
				putchar(admitted ? '1' : '0');
			}
	}
}

int
main(void)
{
	for (int i = 0; i < 10; i++)
	{
		types[i].family = i < 2 ? GQL_TYPED_BOOL : i < 4 ? GQL_TYPED_DATE : GQL_TYPED_LIST;
		types[i].nullable = i % 2;
		if (i >= 4)
		{
			types[i].element = &types[i / 2 == 3];
			types[i].max_items = i >= 8 ? 5 : 4;
		}
	}
	for (int i = 0; i < 10; i++)
		for (int j = 0; j < 10; j++)
		{
			bool		ok = property_type_matches(&types[i], &types[j]);

			if (types[i].nullable != (i % 2) || types[j].nullable != (j % 2))
				return 34;
			putchar(ok ? '1' : '0');
		}
	putchar('\n');
	for (int i = 0; i < 125; i++)
		for (int j = 0; j < 125; j++)
			shape(i, j);
	putchar('\n');
	for (int i = 0; i < 8; i++)
		for (int j = 0; j < 8; j++)
			for (int k = 0; k < 8; k++)
				for (int x = 0; x < 5; x++)
					implication(i, j, k, x);
	putchar('\n');
	for (int a = 0; a < 8; a++)
		for (int b = 0; b < 8; b++)
			for (int c = 0; c < 8; c++)
				lookup(a, b, c);
	putchar('\n');
	for (int a = 0; a < 8; a++)
		for (int b = 0; b < 8; b++)
			for (int x = 0; x < 5; x++)
				for (int y = 0; y < 5; y++)
					covers(a, b, x, y);
	putchar('\n');
	for (int i = 0; i < 2; i++)
		for (int a = 0; a < 8; a++)
			for (int b = 0; b < 8; b++)
				normalize(a, b, i != 0);
	putchar('\n');
	pairs();
	same_key_records();
	return 0;
}
