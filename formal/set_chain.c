/* SPDX-License-Identifier: MIT */
/* SQL emitter fixture. PostgreSQL supplies the CTEs and aggregates at
 * runtime. Here list traversal, layout flags and the string buffer are
 * local. The emitter, domain classification and transition come from C. */
#include <stdbool.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { bool frame; bool map_property; int type; } GqlExpr;
typedef struct { int count; GqlExpr items[3]; } List;
typedef struct { List *projections; } GqlQuery;
typedef GqlExpr ListCell;
typedef struct { char data[4096]; int used; } Buffer;
typedef Buffer *StringInfo;

#define list_length(lst) ((lst)->count)
#define foreach(cell,lst) for (int i = 0; i < list_length(lst) && ((cell) = &(lst)->items[i]); i++)
#define lfirst(cell) (cell)
#define foreach_current_index(cell) i
#define framed_constructor(c) ((c)->frame ? (c) : NULL)
#define gql_type_oid(t) (!strcmp(t, "property_scalar") ? 1 : -1)
#define appendStringInfoChar(s,c) appendStringInfo(s, "%c", (c))
#define appendStringInfoString(s,v) appendStringInfo(s, "%s", (v))

static void
appendStringInfo(StringInfo s, const char *fmt, ...)
{
	va_list		args;
	size_t		free_space = sizeof(s->data) - s->used;
	int			n;

	va_start(args, fmt);
	n = vsnprintf(s->data + s->used, free_space, fmt, args);
	va_end(args);
	if (n < 0 || (size_t) n >= free_space)
		abort();
	s->used += n;
}

#include "set_emit.h"

enum
{
	GQL_PROPERTY_INT = 1, GQL_PROPERTY_EXACT, GQL_PROPERTY_FLOAT,
	GQL_PROPERTY_STRING, GQL_PROPERTY_BOOL
};

#include "set_domain.h"

static int
advance(GqlDistinctScalarDomain previous, int kind)
{
	GqlDistinctScalarDomain current;
	struct { int kind; } scalar = {kind};

#define elog(...) abort()
#define ereport(...) return -1
#define PG_RETURN_INT32(x) return (x)
#include "set_update.h"
}

/* Two values per side. Zero stands for SQL NULL. Model the emitter's
 * FILTER independently of its spelling, verified separately by the driver. */
static int
trial(int a, int b, int c, int d)
{
	int			values[4] = {a, b, c, d};
	int			state = GQL_DISTINCT_NO_VALUE;

	if ((a || b) && (c || d))
		for (int i = 0; i < 4; i++)
			if (values[i])
			{
				state = advance(state, values[i]);
				if (state < 0)
					return 0;
			}
	return 1;
}

int
main(void)
{
	for (int i = 0; i < 1296; i++)
		putchar('0' + trial(i / 216, i / 36 % 6, i / 6 % 6, i % 6));
	putchar('\n');
	for (int i = 0; i < 4; i++)
	{
		List		items = {3, {{false, true, 0}, {false, i & 1, 1}, {i & 2, false, 0}}};
		GqlQuery	query = {&items};
		Buffer		sql = {0};
		bool		used = emit_set_domains(&sql, &query, "SELECT * FROM lhs", "INTERSECT ALL",
											"SELECT * FROM rhs");

		if (used != (i != 0))
			return 1;
		puts(sql.data);
	}
	return 0;
}
