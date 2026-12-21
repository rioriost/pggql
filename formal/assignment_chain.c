/* SPDX-License-Identifier: MIT */
/* Decoded conversion outcomes stand in for scalar conversion. Both coordinators
 * are taken from property.c. No PostgreSQL allocation or SQL error unwinding. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int32_t int32;
typedef intptr_t Datum;
typedef int bytea;
enum
{
	ERRCODE_NULL_VALUE_NOT_ALLOWED = 1,
	GQL_STATUS_INVALID_CONSTRAINT,
	GQL_STATUS_INVALID_VALUE_TYPE,
	NUMERIC_OVERFLOW,
	STRING_TRUNCATION,
	GQL_STATUS_ARRAY_TRUNCATION
};

#define Int32GetDatum(v) ((Datum) (v))
#define PointerGetDatum(p) ((Datum) (p))
#define DatumGetByteaPP(v) ((bytea *) (v))
#define ereport(level, args) abort()
#define check_stack_depth() ((void) 0)

/* Distinct successful values let the ordered probes inspect the chosen
 * candidate even though every branch reads the same input. */
static bytea ordered_frames[16];

static bytea *
try_assignment(bytea *frame, const int32 *items, int count, int *error, bool check_only)
{
	int			code = items[0];

	if (count != 4 || code < 0 || code > STRING_TRUNCATION || items[1] < 0 || items[1] >= 16)
		abort();
	if (!code || (check_only && code != GQL_STATUS_INVALID_VALUE_TYPE))
		return !check_only && items[1] > 0 ? &ordered_frames[items[1]] : frame;
	*error = code;
	return NULL;
}

#include "assignment_nodes.h"

static int
flat(const int32 *items, int count, Datum *input, bool *nulls)
{
	int			width = 3;
	int			first_error = 0;
	int			selected = -1;
	Datum		output[3] = {0};

#include "assignment_loop.h"

	if (selected < 0)
		return first_error;
	for (int i = 0; i < selected; i++)
		if (!nulls[i] && output[i] != input[i])
			abort();
	return 0;
invalid:
	abort();
}

static void
components(int mask, int truncate, int a, int b, int c, int d)
{
	int			modes[] = {0, GQL_STATUS_INVALID_VALUE_TYPE, NUMERIC_OVERFLOW, STRING_TRUNCATION};
	int			args[] = {a, b, c, d, 0};
	int32		words[32];
	int			n = 0;
	bool		nulls[] = {mask & 1, mask & 2, !truncate};
	bytea		v[3] = {0};
	Datum		input[] = {(Datum) &v[0], (Datum) &v[1], (Datum) &v[2]};

	for (int i = 0; i < 5; i++)
	{
		if (i == 0 || i == 2)
			words[n++] = i == 0 ? 2 : 3;
		words[n++] = !(args[i] & 1);
		words[n++] = 1;
		words[n++] = modes[args[i]];
		for (int j = 0; j < 3; j++)
			words[n++] = 0;
	}
	putchar('0' + flat(words, n, input, nulls));
}

/* The first target has a choice at the second field. The second target
 * overwrites the same slots. Mode 3 excludes directly, 5 through the callback. */
static void
nested(int check, int truncate, int a, int b, int c, int d)
{
	int32		words[64] = {2, 2, truncate};
	int			n = 3;
	int			args[] = {a, b, c, d, c};
	bool		nulls[2] = {false};
	bool		empty[2] = {false};
	bytea		v[2] = {0};
	Datum		input[] = {(Datum) &v[0], (Datum) &v[1]};
	Datum		output[2] = {0};
	Datum		tags[2] = {9, 9};

	for (int i = 0; i < 5; i++)
	{
		int			mode = args[i];
		bool		frame = mode == 0 || mode >= 4;

		if (i == 3)
		{
			words[n++] = 2;
			words[n++] = 0;
		}
		if (i != 2)
			words[n++] = i == 1 ? 2 : 1;
		words[n++] = frame ? -1 : 0;
		words[n++] = i != 0 && i != 3;
		words[n++] = i + 1;
		words[n++] = frame ? 0 : mode;
		if (frame)
		{
			words[n++] = mode == 5 ? GQL_STATUS_INVALID_VALUE_TYPE : mode;
			for (int j = 0; j < 3; j++)
				words[n++] = 0;
		}
	}
	AssignmentTree tree = {words, words + n, 2, input, nulls, output, empty, tags};
	int			status = assign_site(&tree, true, check);

	if (tree.next != tree.end || (check && (empty[0] || empty[1] || output[0] || output[1])))
		abort();
	putchar('0' + status);
	putchar('0' + (int) tags[0]);
	putchar('0' + (int) tags[1]);
}

static void
ordered(int plan, bool check)
{
	const int modes[][3] = {
		{0, 0, 0},
		{NUMERIC_OVERFLOW, 0, 0},
		{0, STRING_TRUNCATION, 0},
		{NUMERIC_OVERFLOW, GQL_STATUS_INVALID_VALUE_TYPE, 0},
		{GQL_STATUS_INVALID_VALUE_TYPE, 0, 0},
		{0, 0, GQL_STATUS_INVALID_CONSTRAINT},
		{ERRCODE_NULL_VALUE_NOT_ALLOWED, 0, NUMERIC_OVERFLOW},
		{0, 0, 0}
	};
	const char digits[] = "0123456789abcdefghijklmnopqrstuv";
	int32		words[160] = {5};
	int			n = 1;
	bool		nulls[3] = {false};
	bool		empty[3] = {true, false, true};
	bytea		actual[3] = {0};
	Datum		input[] = {(Datum) &actual[0], (Datum) &actual[1], (Datum) &actual[2]};
	Datum		output[] = {11, 12, 13};
	Datum		tags[] = {29, 30, 31};

	for (int i = 0; i < 5; i++)
	{
		int			shape = plan % 8;

		plan /= 8;
		words[n++] = 3;
		words[n++] = shape == 7;
		for (int j = 0; j < 3; j++)
		{
			int			tag = i * 3 + j + 1;

			words[n++] = 1;
			words[n++] = -1;
			words[n++] = j;
			words[n++] = tag;
			words[n++] = 0;
			words[n++] = modes[shape][j];
			words[n++] = tag;
			words[n++] = 0;
			words[n++] = 0;
		}
	}
	AssignmentTree tree = {words, words + n, 3, input, nulls, output, empty, tags};
	int			status = assign_site(&tree, true, check);

	if (tree.next != tree.end || status < 0 || status > GQL_STATUS_ARRAY_TRUNCATION)
		abort();
	if (check)
	{
		if (tags[0] != 29 || tags[1] != 30 || tags[2] != 31 ||
			output[0] != 11 || output[1] != 12 || output[2] != 13 ||
			!empty[0] || empty[1] || !empty[2])
			abort();
	}
	else if (!status)
	{
		if (tags[0] < 1 || tags[0] > 13 || tags[0] % 3 != 1)
			abort();
		for (int j = 0; j < 3; j++)
			if (tags[j] != tags[0] + j || empty[j] ||
				output[j] != PointerGetDatum(&ordered_frames[tags[j]]))
				abort();
	}
	putchar('0' + status);
	for (int j = 0; j < 3; j++)
	{
		if (tags[j] < 0 || tags[j] >= (int) sizeof(digits) - 1)
			abort();
		putchar(digits[tags[j]]);
	}
}

int
main(int argc, char **argv)
{
	if (argc == 2 && strcmp(argv[1], "--ordered") == 0)
	{
		for (int check = 0; check < 2; check++)
			for (int trial = 0; trial < 32768; trial++)
				ordered(trial, check != 0);
		return 0;
	}
	if (argc != 1)
		return 1;
	for (int mask = 0; mask < 4; mask++)
		for (int t = 0; t < 2; t++)
			for (int i = 0; i < 256; i++)
				components(mask, t, i / 64, i / 16 % 4, i / 4 % 4, i % 4);
	for (int check = 0; check < 2; check++)
		for (int t = 0; t < 2; t++)
			for (int i = 0; i < 1296; i++)
				nested(check, t, i / 216, i / 36 % 6, i / 6 % 6, i % 6);
	return 0;
}
