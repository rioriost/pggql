/* SPDX-License-Identifier: MIT */
/* Drive the collector and the publication loop with synthetic signals.
 * Replace PostgreSQL allocation, lists and tuple storage only. */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "vendor_features.h"
#include "flag_types.h"

typedef size_t Size;
typedef GqlFeatureFlag *ListCell;
typedef struct { int count; ListCell cells[64]; } List;
typedef struct
{
	const char *source, *cursor;
	int		   *source_positions;
	List	  **flags;
} GqlParser;

static List pending, result;
static GqlFeatureFlag storage[64], rows[64];
static int checkpoints[256];
static int used;

#define Assert(c) do { if (!(c)) abort(); } while (0)
#define lengthof(x) (sizeof(x) / sizeof((x)[0]))
#define PG_UTF8 6
#define GetDatabaseEncoding() PG_UTF8
#define palloc(n) new_flag()
#define palloc_array(t,n) ((n) <= lengthof(checkpoints) ? checkpoints : (abort(), checkpoints))
#define lfirst(c) (*(c))
#define foreach(c,l) for ((c) = (l) ? (l)->cells : NULL; (l) && (c) < (l)->cells + (l)->count; (c)++)

static GqlFeatureFlag *
new_flag(void)
{
	if (used >= 64)
		abort();
	return &storage[used++];
}

static List *
lappend(List *list, GqlFeatureFlag *flag)
{
	if (!list)
		list = &pending;
	if (list->count >= 64)
		abort();
	list->cells[list->count++] = flag;
	return list;
}

/* PostgreSQL's short-source fallback on complete valid prefixes. */
static int
pg_mbstrlen_with_len(const char *s, Size n)
{
	int			total = 0;

	for (Size i = 0; i < n; i++)
		if ((unsigned char) s[i] < 128 || (unsigned char) s[i] >= 192)
			total++;
	return total;
}

#include "flag_functions.h"

typedef struct { const char *id; int pos; } Datum;
#define CStringGetTextDatum(s) ((Datum) {.id = (s)})
#define Int32GetDatum(i) ((Datum) {.pos = (i)})
#define tuplestore_putvalues(store,desc,v,n) save_row(v,n)
#define elog(...) return false

static void
save_row(Datum *v, bool *nulls)
{
	int			n = result.count;

	if (nulls[0] || nulls[1] || !v[0].id || n >= 64)
		abort();
	rows[n] = (GqlFeatureFlag) {.id = v[0].id, .position = v[1].pos};
	lappend(&result, &rows[n]);
}

static bool
publish(List *flags, bool gql_flag_vendor_ids, bool open_properties)
{
	ListCell   *cell;

	result.count = 0;
#include "flag_output.h"
	return true;
}

static void
emit(List *flags, bool enabled)
{
	if (!publish(flags, enabled, false))
		putchar('!');
	else
		for (int i = 0; i < result.count; i++)
			printf("%s@%d,", result.cells[i]->id, result.cells[i]->position);
	putchar(';');
}

static void
check_open_graph_filter(void)
{
	List	   *flags = NULL;
	GqlParser	parser = {.flags = &flags};

	flag_feature_at(&parser, "GA04", 2)->requires_open_graph = true;
	if (!publish(flags, false, false) || result.count != 0)
		abort();
	if (!publish(flags, false, true) || result.count != 1 ||
		rows[0].position != 2 || strcmp(rows[0].id, "GA04") != 0)
		abort();
}

/* Stride eleven places block boundaries inside all multibyte widths.
 * 1,860 characters occupy 4,092 bytes. The next one reaches 4,096. */
static void
positions(int count)
{
	static const char *const text[] = {"🙂", "あ", "é", "x", "y"};
	char		source[9000];
	int			offsets[3800];
	GqlParser	parser = {0};
	Size		n = 0;

	for (int i = 0; i < count; i++)
	{
		const char *s = text[i % 5];
		Size		size = strlen(s);

		if (n + size >= sizeof(source))
			abort();
		offsets[i] = (int) n;
		memcpy(source + n, s, size);
		n += size;
	}
	source[n] = '\0';
	offsets[count] = (int) n;
	set_parser_source(&parser, source);
	if ((parser.source_positions != NULL) != (n >= 4096))
		abort();
	for (int i = 0; i <= count; i++)
		if (i == count || i % 127 == 0 || (i >= 24 && i <= 40))
			printf("%d,", source_position(&parser, source + offsets[i]));
	putchar(';');
}

int
main(void)
{
	const int	counts[] = {0, 1, 6, 1860, 1861, 1862, 3723};
	const char *source = "🙂あéxy";

	check_open_graph_filter();
	for (Size i = 0; i < lengthof(counts); i++)
		positions(counts[i]);
	putchar('\n');
	for (int mode = 0; mode < 2; mode++)
	{
		List	   *flags = NULL;
		GqlParser	parser = {.flags = &flags};

		set_parser_source(&parser, source);
		for (int i = 0; i < 512; i++)
		{
			char		aliases[3][24];

			flags = NULL;
			used = pending.count = 0;
			for (int j = 0; j < 3; j++)
			{
				int			x = i >> (3 * j);
				const char *start = source + (x & 1 ? 7 : 0);

				snprintf(aliases[j], sizeof(aliases[j]), "%s", x & 2 ? "PGGQL_FLOAT53" : "GA04");
				if (x & 4)
					flag_unique_feature(&parser, aliases[j], start);
				else
					flag_feature(&parser, aliases[j], start);
			}
			emit(flags, mode != 0);
		}
		flags = NULL;
		used = pending.count = 0;
		emit(flags, mode != 0);
		for (Size i = 0; i < lengthof(gql_vendor_features); i++)
			flag_feature_at(&parser, gql_vendor_features[i].alias, 1 + (int) i);
		emit(flags, mode != 0);
		flag_unique_feature(&parser, "PGGQL_UNKNOWN", source);
		emit(flags, mode != 0);
		parser.flags = NULL;
		flag_feature(&parser, "GA04", source);
		flag_unique_feature(&parser, "GA04", source);
		if (used != (int) lengthof(gql_vendor_features) + 1)
			abort();
	}
	return 0;
}
