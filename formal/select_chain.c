/* SPDX-License-Identifier: MIT */
/* §14.12. Retain the planner's decisions. Supply the results of resolving
 * leaf names and walking free references. No PostgreSQL node layout,
 * transaction, exception handling or aggregate analysis is simulated. */
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

typedef struct ListCell
{
	void	   *value;
	struct ListCell *next;
} ListCell;

#define foreach(c, list) for ((c) = (list); (c) != NULL; (c) = (c)->next)
#define lfirst(c) ((c)->value)
enum { GQL_EXPR_VARIABLE, GQL_EXPR_COMPOUND, GQL_EXPR_AGGREGATE };
typedef struct
{
	int			kind;
	bool		unit_scalar;
	bool		has_horizontal_aggregate;
	bool		nested_value_expression;
	const char *alias;
	const char *variable;
	const char *other;
} GqlExpr;

typedef struct { GqlExpr *expr; } GqlOrderKey;
typedef struct
{
	ListCell   *projections;
	ListCell   *group_by;
	struct { ListCell *order_by; } result_page;
	bool		is_select;
	bool		distinct;
	bool		select_without_from;
	void	   *patterns;
	int			npatterns;
} GqlQuery;
typedef struct { GqlQuery *query; } GqlBindings;

static bool gql_legacy_select_grouping;
static bool rejected;
#define ereport(level, args) do { rejected = true; return; } while (0)

static bool
select_inherited_name(const GqlBindings *b, const char *name)
{
	return b != NULL && !strcmp(name, "h");
}

static int
find_local_entity(const GqlBindings *b, const char *name)
{
	return b != NULL && !strcmp(name, "n") ? 0 : -1;
}

static const void *
select_input_column(const GqlQuery *q, const char *name, int *column)
{
	return !column && !strcmp(name, "i") ? q : NULL;
}

static const void *
find_pattern_path(void *patterns, int count, const char *name, int *index)
{
	(void) patterns;
	(void) count;
	(void) index;
	return !strcmp(name, "p") ? name : NULL;
}

static bool
gql_expr_uses_binding(const GqlExpr *expr, bool (*test) (const char *, const void *),
					  const void *context, bool include_arguments)
{
	(void) include_arguments;
	return test(expr->variable, context) || (expr->other && test(expr->other, context));
}

#include "select_functions.h"

static void
bit(bool choice)
{
	putchar(choice ? '1' : '0');
}

int
main(void)
{
	GqlExpr		items[] = {{.alias = "n"}, {.alias = "h"}, {.alias = "a"},
							{.alias = "i"}, {.alias = "p"}};
	ListCell	list[5];
	GqlQuery	query = {.projections = list};
	GqlBindings bindings = {&query};
	const char *names[] = {"n", "h", "a", "i", "p", "u"};
	GqlExpr		keys[] = {{.variable = "n"}, {.variable = "h"}};
	ListCell	groups[] = {{&keys[0], NULL}, {&keys[1], NULL}};
	GqlExpr		term = {0};
	GqlOrderKey order = {&term};
	ListCell	page = {&order, NULL};

	groups[0].next = &groups[1];
	query.result_page.order_by = &page;
	for (int i = 0; i < 5; i++)
		list[i] = (ListCell) {&items[i], i < 4 ? &list[i + 1] : NULL};
	for (int mask = 0; mask < 128; mask++)
	{
		query.is_select = (mask & 64) != 0;
		gql_legacy_select_grouping = (mask & 32) != 0;
		query.select_without_from = (mask & 16) == 0;
		query.distinct = (mask & 8) != 0;
		items[4].kind = mask & 4 ? GQL_EXPR_AGGREGATE : GQL_EXPR_VARIABLE;
		items[4].unit_scalar = (mask & 2) != 0;
		items[4].has_horizontal_aggregate = (mask & 1) != 0;
		bit(select_first_distinct(&query));
	}
	query.is_select = true;
	query.select_without_from = false;
	for (int legacy = 0; legacy < 2; legacy++)
	{
		gql_legacy_select_grouping = legacy != 0;
		for (int i = 0; i < 6; i++)
			bit(select_alias_binding(names[i], &bindings));
	}
	gql_legacy_select_grouping = false;
	for (int grouped = 0; grouped < 2; grouped++)
		for (int i = 0; i < 6; i++)
			for (int j = 0; j < 8; j++)
			{
				query.group_by = grouped ? groups : NULL;
				term.variable = names[i];
				term.kind = j < 2 ? GQL_EXPR_VARIABLE : GQL_EXPR_COMPOUND;
				term.nested_value_expression = j == 1;
				term.other = j < 2 ? NULL : names[j - 2];
				rejected = false;
				check_grouped_select_order(&query, &bindings);
				bit(!rejected);
			}
	return 0;
}
