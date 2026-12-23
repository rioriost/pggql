/* SPDX-License-Identifier: MIT */
/* Exercise the extracted ORDER cursor and anonymous path-array allocator.
 * The host supplies only record membership and zero-extending allocation. */
#include <stdbool.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct GqlValueType
{
	unsigned mask;
} GqlValueType;

typedef struct { const char *name; int tag; } GqlNodePattern;
typedef struct { const char *name; int tag; } GqlEdgePattern;
typedef struct { int tag; } GqlRepeatedPath;
typedef struct GqlPattern
{
	int term_capacity;
	GqlNodePattern *nodes;
	GqlEdgePattern *edges;
	GqlRepeatedPath **repeats;
} GqlPattern;

static void *
grow(void *old, size_t width, int before, int after)
{
	void *result = realloc(old, width * after);

	if (!result || before > after)
		exit(1);
	memset((char *) result + width * before, 0, width * (after - before));
	return result;
}

static char *
psprintf(const char *format, ...)
{
	static char result[64];
	va_list args;
	int n;

	va_start(args, format);
	n = vsnprintf(result, sizeof(result), format, args);
	va_end(args);
	if (n < 0 || n >= (int) sizeof(result))
		exit(2);
	return result;
}

static const void *
gql_closed_field_type(const GqlValueType *type, const char *name)
{
	for (int i = 1; i <= 4; i++)
	{
		char expected[32];

		snprintf(expected, sizeof(expected), "\001sort%d", i);
		if (!strcmp(name, expected))
			return type->mask & (1u << (i-1)) ? type : NULL;
	}
	return NULL;
}

#define GQL_PRIVATE_PREFIX "\001"
#define Max(a,b) ((a) > (b) ? (a) : (b))
#define palloc0_array(type,n) grow(NULL,sizeof(type),0,n)
#define repalloc0_array(p,type,before,after) grow(p,sizeof(type),before,after)
#include "slot_functions.h"

int
main(void)
{
	for (unsigned left = 0; left < 16; left++)
		for (unsigned right = 0; right < 16; right++)
			for (int start = 0; start < 4; start++)
			{
				GqlValueType names = {left}, available = {right};
				int sequence = start;

				for (int call = 0; call < 3; call++)
				{
					char expected[32];
					char *name = next_order_column_name(&names, &available, &sequence);

					snprintf(expected, sizeof(expected), "\001sort%d", sequence);
					if (strcmp(name, expected))
						return 3;
					printf("%d,", sequence);
				}
			}
	putchar('\n');
	for (int step = 1; step <= 7; step += 3)
	{
		GqlPattern pattern = {0};
		GqlRepeatedPath repeat = {17};

		for (int i = 1; i <= 64; i++)
		{
			int old = pattern.term_capacity;

			reserve_path_terms(&pattern, i * step);
			for (int j = 0; j <= pattern.term_capacity; j++)
			{
				bool prior = old > 0 && j <= old;

				if (pattern.nodes[j].tag != (prior ? j+1 : 0) ||
					pattern.nodes[j].name != (prior ? (const char *) &pattern : NULL))
					return 4;
				pattern.nodes[j].tag = j+1;
				pattern.nodes[j].name = (const char *) &pattern;
			}
			for (int j = 0; j < pattern.term_capacity; j++)
			{
				if (pattern.edges[j].tag != (j < old ? j+1 : 0) ||
					pattern.edges[j].name != (j < old ? (const char *) &pattern : NULL) ||
					pattern.repeats[j] != (j < old ? &repeat : NULL))
					return 5;
				pattern.edges[j].tag = j+1;
				pattern.edges[j].name = (const char *) &pattern;
				pattern.repeats[j] = &repeat;
			}
			printf("%d,", pattern.term_capacity);
		}
		free(pattern.nodes);
		free(pattern.edges);
		free(pattern.repeats);
	}
	putchar('\n');
	return 0;
}
