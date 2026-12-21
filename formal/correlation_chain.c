/* SPDX-License-Identifier: MIT */
/* Correlation planner probes. Leaf descriptors encode disjoint fixed
 * fields f, r and candidate markers on one canonical field per bit. */
#include <stdbool.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct ListCell
{
	const char *name;
} ListCell, GqlSubpath;
typedef ListCell List;
#define NIL NULL
#define foreach(c,l) for ((c) = (l); (c) != NULL; (c) = NULL)
#define lfirst(c) (c)

enum { GQL_TYPED_RECORD, GQL_TYPED_TABLE };
typedef struct GqlValueType
{
	int			family;
	bool		open;
	bool		nullable;
	struct GqlValueType *element;
	List	   *fields;
} GqlValueType;

#include "correlation_sites.h"

typedef struct
{
	const char *name;
	List	   *subpaths;
} GqlPattern;
typedef struct { int id; } GqlPredicate;
typedef struct GqlQuery
{
	GqlWorkingTypes program_input;
	struct GqlQuery *ambient_query;
	int			ambient_pattern_end;
	GqlPattern *patterns;
	bool		column;
	const GqlPredicate *select_where;
} GqlQuery;
typedef struct
{
	const GqlPredicate *site_predicate;
	const GqlValueType *child_record;
	int			child_record_end;
} GqlBindings;
typedef struct { GqlWorkingTypes expression; } GqlPatternSites;

static GqlValueType records[12], tables[12];
static List marker;
static int builds;
static jmp_buf invalid;
#define elog(...) longjmp(invalid, 1)

static GqlValueType *
gql_record_type(List *fields, bool nullable)
{
	if (fields || nullable)
		abort();
	return records;
}

static GqlValueType *
gql_binding_table_type(GqlValueType *record, bool nullable)
{
	if (record != records || nullable)
		abort();
	return tables;
}

static const GqlValueType *
gql_amend_record_type(const GqlValueType *left, const GqlValueType *right)
{
	if (left != &records[1] || right != &records[2])
		abort();
	return &records[3];
}

#include "correlation_functions.h"

/* Standalone paths only. Scoped clause selection is a separate step. */
static const GqlPattern *
find_match_path(const GqlQuery *q, int end, const char *name, const GqlSubpath **subpath)
{
	return find_pattern_path(q->patterns, end, name, subpath);
}

static const void *
select_input_column(const GqlQuery *q, const char *name, int *column)
{
	return q->column && !column && same_name(name, "p") ? q : NULL;
}

#include "ambient_path.h"

static GqlWorkingTypes
gql_linear_prefix(const GqlQuery *parent, const GqlWorkingTypes *input, int end)
{
	(void) parent;
	(void) input;
	builds++;
	return (GqlWorkingTypes) {.record = &records[end & 1], .table = &tables[end & 2],
		.ordered = true, .has_preference = true, .preferred = &marker};
}

static GqlPatternSites
gql_pattern_sites(const GqlQuery *parent, const GqlWorkingTypes *input,
				  int end, const GqlPredicate *predicate)
{
	(void) parent;
	(void) input;
	builds++;
	return (GqlPatternSites) {
		.expression = bind_child_record(gql_unit_working_types(), &records[4 * predicate->id + end])
	};
}

/* Start after request eligibility and bounds checking. */
static void
load_record(GqlQuery *query, GqlBindings *bindings, int end)
{
	const GqlQuery *parent = query->ambient_query;
	GqlWorkingTypes input = parent->program_input;

#include "correlation_load.h"
}

static void
probe(GqlQuery *query, GqlBindings *bindings, int end)
{
	builds = 0;
	query->program_input = (GqlWorkingTypes) {0};
	load_record(query, bindings, end);
	if (builds > 1 || !gql_unit_child_input(&query->program_input))
		abort();
	putchar('A' + (int) (query->program_input.record - records));
	putchar('0' + builds);
}

static void
predicate_scope(GqlQuery *query, GqlBindings *bindings, const GqlPredicate *predicate,
				int first, int second)
{
#define resolve_predicate_internal(...) do { probe(query, bindings, first); probe(query, bindings, second); } while (0)
#include "correlation_scope.h"
#undef resolve_predicate_internal
}

static void
check_layout(int bits)
{
	GqlWorkingTypes site = gql_unit_working_types();
	GqlValueType record = {.nullable = (bits & 8) != 0};

	site.ordered = (bits & 4) != 0;
	site.has_preference = (bits & 2) != 0;
	site.preferred = (bits & 1) ? &marker : NULL;
	if (setjmp(invalid))
		putchar('0');
	else
	{
		GqlWorkingTypes child = bind_child_record(site, &record);

		putchar(child.record == &record ? '1' : 'X');
	}
}

static void
check_path(int mask)
{
	GqlQuery	queries[4] = {0};
	GqlPattern paths[3] = {0};
	GqlSubpath ranges[3] = {0};
	const GqlSubpath *sub = NULL;
	const GqlQuery *owner = NULL;
	const GqlPattern *found;

	for (int i = 0; i < 3; i++)
	{
		int			slot = (mask >> (6 - 3 * i)) & 7;

		queries[i].ambient_query = &queries[i + 1];
		queries[i].ambient_pattern_end = slot < 6;
		queries[i + 1].patterns = &paths[i];
		queries[i + 1].column = slot == 1 || slot >= 4;
		paths[i].name = slot == 2 || slot == 4 || slot >= 6 ? "p" : "unrelated";
		ranges[i].name = slot == 3 || slot == 5 ? "p" : "other";
		paths[i].subpaths = &ranges[i];
		queries[i + 1].column = queries[i + 1].column && slot != 6;
	}
	found = find_ambient_path(queries, "p", &sub, &owner);
	if (!found)
	{
		if (owner || sub)
			abort();
		putchar('-');
	}
	else
	{
		int			index = (int) (found - paths);

		if (owner != &queries[index + 1] || (sub && sub != &ranges[index]))
			abort();
		putchar('0' + 2 * index + (sub != NULL));
	}
}

int
main(void)
{
	GqlQuery	parent = {0};
	GqlQuery	query = {.ambient_query = &parent};
	GqlPredicate outer = {1}, inner = {2};

	for (int i = 0; i < 12; i++)
	{
		records[i].fields = i ? &marker : NULL;
		tables[i] = (GqlValueType) {.family = GQL_TYPED_TABLE, .element = &records[i]};
	}
	for (int i = 0; i < 16; i++)
		check_layout(i);
	putchar('\n');
	if (setjmp(invalid))
		return 2;
	for (int mode = 0; mode < 3; mode++)
		for (int i = 0; i < 4; i++)
			for (int j = 0; j < 4; j++)
				for (int k = 0; k < 4; k++)
				{
					GqlBindings b = {.site_predicate = mode ? &outer : NULL};

					parent.select_where = mode == 2 ? &outer : NULL;
					probe(&query, &b, i);
					probe(&query, &b, j);
					predicate_scope(&query, &b, &inner, j, k);
					probe(&query, &b, j);
					probe(&query, &b, k);
				}
	putchar('\n');
	for (int m = 0; m < 512; m++)
		check_path(m);
	return 0;
}
