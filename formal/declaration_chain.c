/* SPDX-License-Identifier: MIT */
/* Run the declaration loops on normalized tokens and parsed scalar
 * payloads. Replace PostgreSQL containers, storage and type internals. */
#include <setjmp.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include "record_width.h"

typedef unsigned Oid;
typedef unsigned uint32;
enum { InvalidOid, BOOLOID, INT4OID, INT8OID, NUMERICOID, FLOAT8OID, TEXTOID,
	BYTEAOID, DATEOID, TIMEOID, TIMETZOID, TIMESTAMPOID, TIMESTAMPTZOID, INTERVALOID,
	GQL_TYPED_ANY, GQL_TYPED_RECORD, GQL_TYPED_TABLE, OTHER };
#define StaticAssertDecl _Static_assert
#define lengthof(a) (sizeof(a)/sizeof((a)[0]))
#define pg_strcasecmp strcasecmp
#include "property_types.h"

typedef void *ListCell;
typedef struct { int n; ListCell items[4]; } List;
#define NIL NULL
#define list_length(l) ((l) ? (l)->n : 0)
#define list_nth_cell(l,i) (&(l)->items[i])
#define lfirst(c) (*(c))
#define foreach(c,l) for ((c) = (l) ? (l)->items : NULL; (l) && (c) < (l)->items + (l)->n; (c)++)

static void *pool[40];
static size_t used;
static jmp_buf rejected;

static void *
palloc0(size_t n)
{
	if (used >= lengthof(pool) || !(pool[used] = calloc(1, n)))
		abort();
	return pool[used++];
}
#define palloc_object(t) palloc0(sizeof(t))

static List *
lappend(List *l, void *v)
{
	if (!l)
		l = palloc_object(List);
	if (l->n >= (int) lengthof(l->items))
		abort();
	l->items[l->n++] = v;
	return l;
}

static List *
list_copy(List *l)
{
	List *copy = palloc_object(List);

	if (l)
		*copy = *l;
	return copy;
}

static void
list_sort(List *l, int (*cmp)(const ListCell *, const ListCell *))
{
	for (int i = 1; i < list_length(l); i++)
		for (int j = i; j > 0 && cmp(&l->items[j-1], &l->items[j]) > 0; j--)
		{
			ListCell t = l->items[j];

			l->items[j] = l->items[j-1];
			l->items[j-1] = t;
		}
}

typedef struct { Oid family; int bounds; bool nullable, open; List *fields, *members; } GqlValueType;
typedef struct { const char *name; GqlValueType *type; } GqlTypeField;
typedef GqlTypeField GqlTypeTest;
typedef struct { List *properties; GqlValueType *property_record; } GqlElementType;
typedef struct { char *name; int bounds; Oid type; bool required; } GqlPropertyType;
typedef struct { int kind, precision, scale; } GqlFlagDimensions;
enum { FLAG_TYPE_MAPPED, FLAG_TYPE_STRING, GQL_DDL_MAX_PROPERTIES = 4,
	GQL_IDENTIFIER_BUFSIZE = 16, TOKEN_TYPED = ':', HASH_ENTER };

static GqlValueType *
gql_value_type(Oid family, bool nullable)
{
	GqlValueType *t = palloc_object(GqlValueType);

	t->family = family;
	t->nullable = nullable;
	return t;
}

#define gql_binding_table_type(...) (abort(), (GqlValueType *) NULL)
#define gql_numeric_type(oid,b,s,n) gql_value_type(oid,n)
#define gql_carrier_family(t) (t)
#define gql_type_precedence(a,b) ((a)->family != (b)->family)
#define ereport(...) longjmp(rejected, 2)
static GqlValueType *gql_type_variant(GqlValueType *type, bool nullable);
#define list_nth(l,i) (l)->items[i]
#include "variant_members.h"
#undef list_nth
#include "declaration_types.h"
#include "record_constructor.h"

typedef struct { int n; GqlPropertyDeclaration entries[4]; } HTAB;

/* The standalone property scope lives for one parser call. */
#define new_property_declarations() (&(HTAB){0})
#define hash_destroy(table) ((void) (table))

static GqlPropertyDeclaration *
hash_search(HTAB *h, const char *name, int mode, bool *found)
{
	for (int i = 0; i < h->n; i++)
		if (!strcmp(h->entries[i].name, name))
		{
			*found = true;
			return &h->entries[i];
		}
	if (mode != HASH_ENTER || h->n >= 4 || strlen(name) >= GQL_IDENTIFIER_BUFSIZE)
		abort();
	*found = false;
	strcpy(h->entries[h->n].name, name);
	return &h->entries[h->n++];
}

typedef struct
{
	const char *start;
	void *flags;
	char token, tokens[24], names[3][16];
	Oid types[3];
	int cursor, index;
} GqlParser;

#define next_token(p) ((p)->token = (p)->tokens[++(p)->cursor])
#define keyword(p,k) ((p)->token == (k)[0])
#define expect_token(p,t) do { if ((p)->token != (t)) abort(); next_token(p); } while (0)
#define expect_keyword(p,k) expect_token(p, 'L')
#define flag_feature(p,k,start) ((void)(start))
#define parse_error(...) longjmp(rejected, 1)
#define parse_bounded_type(p,b,l,m,a,c,u,d) (*(m) = payload(p), *(m))

static char *
identifier(GqlParser *p)
{
	expect_token(p, 'I');
	return p->names[p->index];
}

static Oid
payload(GqlParser *p)
{
	expect_token(p, 'V');
	return p->types[p->index++];
}

#define parse_nested_type_test(p,n,u) gql_type_field(NULL, gql_value_type(payload(p), false))
#include "declaration_parser.h"

static List *
parse_fields(GqlParser *parser)
{
	GqlValueType record = {0};
	GqlValueType *shape = &record;

	expect_token(parser, '{');
#include "field_loop.h"
	return shape->fields;
}

static void
observe(int mode, int n, int code)
{
	static const char *keys[] = {"a", "aa", "é", "あ"};
	static const Oid types[] = {INT4OID, TEXTOID, BOOLOID};
	GqlParser parser = {.token = '{', .start = ""};
	GqlElementType current = {0}, prior = {0};
	HTAB owners = {0};
	int pos = 1;
	List *fields;

	for (int i = 0; i < n; i++)
	{
		strcpy(parser.names[i], keys[code % 4]);
		code /= 4;
		parser.types[i] = mode == 4 && i == n-1 ? OTHER : types[i];
		if (i)
			parser.tokens[pos++] = ',';
		parser.tokens[pos++] = 'I';
		if (i)
			parser.tokens[pos++] = i == 1 ? 'T' : ':';
		parser.tokens[pos++] = 'V';
		if (mode && (mode+i) % 2)
		{
			parser.tokens[pos++] = 'N';
			parser.tokens[pos++] = 'L';
		}
	}
	parser.tokens[pos] = '}';
	if (mode == 0)
		fields = parse_fields(&parser);
	else
	{
		if (mode == 2 || mode == 3)
		{
			bool found;
			GqlPropertyDeclaration *e = hash_search(&owners, "a", HASH_ENTER, &found);

			e->last_element = mode == 2 ? &prior : &current;
			e->type = gql_value_type(INT4OID, false);
			for (int i = 0; i < n; i++)
				if (!strcmp(parser.names[i], "a"))
				{
					e->type->family = parser.types[i];
					break;
				}
		}
		parse_property_types(&parser, &current, mode == 1 ? NULL : &owners);
		fields = current.property_record->fields;
	}
	for (int i = 0; i < list_length(fields); i++)
	{
		GqlTypeField *f = fields->items[i];
		const char *sql = gql_property_sql_type(f->type->family);

		printf("%s:%s%d,", f->name, sql ? sql : "other", f->type->nullable);
	}
}

static void
run(int mode, int n, int code)
{
	switch (setjmp(rejected))
	{
		case 0: observe(mode, n, code); break;
		case 1: putchar('!'); break;
		default: abort();
	}
	putchar(';');
	while (used)
		free(pool[--used]);
}

int
main(void)
{
	for (int i = 0; i < GQL_PROPERTY_NAMES; i++)
	{
		const char *name = property_types[i].gql;
		const char *sql = gql_property_sql_type(gql_property_type(name));

		printf("%s:%s,", name, sql ? sql : "other");
	}
	putchar('\n');
	for (int mode = 0; mode <= 4; mode++)
		for (int n = 0; n <= 3; n++)
			for (int code = 0; code < (1 << (2*n)); code++)
				run(mode, n, code);
	return 0;
}
