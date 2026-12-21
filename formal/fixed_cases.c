/* SPDX-License-Identifier: MIT */
/* CASE inputs are fixed records with one to three scalar leaves.
 * The target is a separate record. One projected class can duplicate
 * another after assignment. All width tests and SQL dispatch come from
 * the extracted planner. Replace only the branch body with an observer. */
#include <stdbool.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct GqlScalarExpr GqlScalarExpr;
typedef struct
{
	int			column;
	const char *name;
	GqlScalarExpr *value;
} GqlConstructorItem;
typedef void *ListCell;
typedef struct
{
	int			count;
	ListCell	items[5];
} List;

struct GqlScalarExpr
{
	int			kind;
	int			id;
	bool		not_null;
	bool		typed_not_null;
	unsigned	typed_mask;
	const List *typed_limits;
	bool		nullable_frame_member;
	bool		frame_slot_tags;
	bool		varying_list_frame;
	List	   *constructor_items;
	const GqlScalarExpr *alternate_frame;
	const GqlScalarExpr *reference;
	const GqlScalarExpr *assignment_test;
	const GqlScalarExpr *target;
	const List *assignment_stages;
	void	   *assignment_bounds;
};
typedef struct { const char *column; } GqlScalarSource;
typedef struct { char data[4096]; int len; } Buffer;
typedef Buffer *StringInfo;

#define GQL_SCALAR_FIELD 1
#define GQL_SCALAR_CONSTRUCTOR 2
#define Max(a,b) ((a) > (b) ? (a) : (b))
#define check_stack_depth() ((void) 0)
#define unconstify(type,x) ((type)(x))
#define linitial(lst) ((lst)->items[0])
#define llast(lst) ((lst)->items[(lst)->count - 1])
#define list_length(lst) ((lst) ? (lst)->count : 0)
#define list_nth(lst,n) ((lst)->items[n])
#define list_nth_cell(lst,n) (&(lst)->items[n])
#define lfirst(cell) (*(cell))
#define foreach(cell,lst) for (int p = 0; p < (lst)->count && ((cell) = &(lst)->items[p]); p++)
#define forboth(a,l,b,r) for (int p = 0; p < (l)->count && p < (r)->count && ((a) = &(l)->items[p]) && ((b) = &(r)->items[p]); p++)
#define has_optional_frame(x) false
#define empty_frame_tail(x) false
#define empty_list_arm(x) false
#define tagged_field(x) false
#define scalar_is_open_value(x) false
#define palloc_object(type) allocate(sizeof(type))
#define list_free(x) ((void) (x))

static void *pool[64];
static size_t used;

static void *
allocate(size_t size)
{
	if (used >= sizeof(pool) / sizeof(*pool) || !(pool[used] = calloc(1, size)))
		exit(EXIT_FAILURE);
	return pool[used++];
}

static List *
list_copy(const List *list)
{
	List	   *result = palloc_object(List);

	if (list)
		*result = *list;
	return result;
}

static List *
lappend(List *list, void *value)
{
	if (!list || list->count >= 5)
		exit(EXIT_FAILURE);
	list->items[list->count++] = value;
	return list;
}

static void
appendStringInfo(StringInfo sql, const char *fmt, ...)
{
	va_list		args;
	size_t		space = sizeof(sql->data) - sql->len;
	int			n;

	va_start(args, fmt);
	n = vsnprintf(sql->data + sql->len, space, fmt, args);
	va_end(args);
	if (n < 0 || (size_t) n >= space)
		exit(EXIT_FAILURE);
	sql->len += n;
}

#define appendStringInfoString(s,v) appendStringInfo(s,"%s",(v))
#define projected_store_layout(expr,json,start) ((expr)->reference)
#define record_store_layout(expr,producer) ((expr)->reference)
#define comparison_frames(ref,field) (ref)
#define scalar_frame_column(expr,source) ((source)->column)
#define assigned_frame_layout(expr) ((expr)->target)
#define fixed_store_variant(branch,stages) ((branch)->target)
#define framed_column_item(parent,name) ((const GqlConstructorItem *) linitial((parent)->constructor_items))
#define first_frame_column(x) ((x)->id)
#define emit_variant_member(...) exit(EXIT_FAILURE)

static bool
emit_layout_store(StringInfo sql, const GqlScalarExpr *expr, const GqlScalarSource *source,
				  const GqlScalarExpr *test, bool frame, bool conditional,
				  const GqlConstructorItem *selected, const GqlScalarExpr *branch,
				  const GqlScalarExpr *producer, bool json, int start)
{
	if (!expr || !source || test || !frame || conditional || selected || producer ||
		json || start || !branch || branch->alternate_frame || !branch->target)
		exit(EXIT_FAILURE);
	appendStringInfo(sql, "pg_temp.route_arm(expected,%d,%d)",
					 branch->id, branch->target->constructor_items->count);
	return true;
}

#include "fixed_planner.h"

static void
shape(GqlScalarExpr *expr, int id, int width)
{
	static const char *names[] = {"a","b","c","d","e"};

	expr->id = id;
	expr->kind = GQL_SCALAR_CONSTRUCTOR;
	expr->constructor_items = palloc_object(List);
	for (int j = 0; j < width; j++)
	{
		GqlConstructorItem *item = palloc_object(GqlConstructorItem);

		item->column = j;
		item->name = j == 0 ? names[id] : j == 1 ? "x" : "y";
		item->value = expr;
		lappend(expr->constructor_items, item);
	}
}

static void
trial(int n, int code)
{
	GqlScalarExpr input[5] = {0};
	GqlScalarExpr output[5] = {0};
	GqlScalarExpr expr = {.assignment_test = &expr};
	GqlScalarSource source = {"f"};
	List		arms = {0};
	List		targets = {0};
	Buffer		sql = {0};
	int			digits = code;

	for (int i = 0; i < n; i++)
	{
		int			target = n > 2 && i == n - 1 ? 0 : i;

		shape(&input[i], i, 1 + digits % 3);
		shape(&output[i], target, 4 - input[target].constructor_items->count);
		input[i].target = &output[i];
		lappend(&arms, &input[i]);
		lappend(&targets, &output[i]);
		digits /= 3;
	}
	expr.reference = fixed_frame_chain(&arms);
	expr.target = fixed_frame_chain(&targets);
	if (!emit_framed_store(&sql, &expr, &source, NULL, true, false, NULL))
		exit(EXIT_FAILURE);
	printf("%d|%d|", n, code);
	for (int i = 0; i < n; i++)
		printf("%d", input[i].constructor_items->count + fixed_frame_padding(expr.reference, &input[i]));
	printf("|%s\n", sql.data);
	while (used)
		free(pool[--used]);
}

int
main(void)
{
	for (int n = 2, limit = 9; n <= 5; n++, limit *= 3)
		for (int code = 0; code < limit; code++)
			trial(n, code);
	return 0;
}
