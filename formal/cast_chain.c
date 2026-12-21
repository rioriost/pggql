/* SPDX-License-Identifier: MIT */
/* Request CAST fixture. JSON scalars, allocation and diagnostics are local.
 * The two decision blocks and character helpers are extracted from C. */
#include <ctype.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {jbvNull, jbvBool, jbvString};
enum {BOOLOID, TEXTOID};
enum {GQL_PROPERTY_OK, GQL_PROPERTY_NULL, GQL_PROPERTY_TYPE_MISMATCH};
enum {ERROR, WARNING};
enum
{
	ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST = 'I',
	ERRCODE_STRING_DATA_RIGHT_TRUNCATION = 'E',
	ERRCODE_WARNING_STRING_DATA_RIGHT_TRUNCATION = 'W'
};

typedef intptr_t Datum;
typedef struct
{
	int			type;
	union
	{
		bool		boolean;
		struct
		{
			const char *val;
			int			len;
		}			string;
	}			val;
} JsonbValue;

static int	condition;
static int	warning;
static char padded_space[80];

static bool
gql_record_request_warning(int code)
{
	if (warning)
		abort();
	warning = code;
	return true;
}

static void
diagnose(int code, int message, int detail)
{
	if (condition || message || detail != code)
		abort();
	condition = code;
}

#define errcode(c) (c)
#define errmsg(...) 0
#define gql_status_detail(c) (c)
#define ereport(level,args) do { diagnose args; if ((level) == ERROR) return -1; } while (0)
#define BoolGetDatum(v) ((Datum) (v))
#define PointerGetDatum(v) ((Datum) (v))
#define CStringGetTextDatum(v) ((Datum) (v))
#define cstring_to_text_with_len(p,n) (p)
#define palloc(n) ((size_t) (n) <= sizeof(padded_space) ? padded_space : (abort(), (char *) NULL))

static int
pg_strncasecmp(const char *s, const char *upper, size_t n)
{
	for (size_t i = 0; i < n; i++)
		if (toupper((unsigned char) s[i]) != upper[i])
			return 1;
	return 0;
}

static int
scalar_cast(JsonbValue scalar, int type, Datum *result, bool explicit_request)
{
#include "cast_scalar.h"
	return GQL_PROPERTY_TYPE_MISMATCH;
}

/* Complete, valid UTF-8 fixtures, without embedded NUL. */
static int
pg_mbcharcliplen(const char *s, int len, int limit)
{
	int			n = 0;

	for (int i = 0; i < len; i++)
		if (((unsigned char) s[i] & 0xc0) != 0x80 && n++ == limit)
			return i;
	return len;
}

static int
pg_mbstrlen_with_len(const char *s, int len)
{
	int			n = 0;

	for (int i = 0; i < len; i++)
		n += ((unsigned char) s[i] & 0xc0) != 0x80;
	return n;
}

#include "cast_domain.h"

static int
resize_cast(JsonbValue value, const char *data, int minlen, int maxlen)
{
	int			n;
	int			delta;
	int			bytes = (int) strlen(data);
	JsonbValue	result = {.type = jbvString};

#include "cast_resize.h"

	if (condition != warning || (condition && condition != ERRCODE_WARNING_STRING_DATA_RIGHT_TRUNCATION))
		abort();
	putchar(condition ? condition : 'S');
	for (int i = 0; i < result.val.string.len; i++)
		printf("%u.", (unsigned int) (unsigned char) result.val.string.val[i]);
	return 0;
}

static void
observe(JsonbValue value, int type, int request, int lo, int hi)
{
	Datum		out = 0;
	int			result;

	condition = warning = 0;
	result = scalar_cast(value, type, &out, request);
	if (result == GQL_PROPERTY_TYPE_MISMATCH)
		putchar('M');
	else if (result == GQL_PROPERTY_NULL)
		putchar('N');
	else if (result < 0)
		putchar(condition);
	else if (type == BOOLOID)
		putchar(out ? 'T' : 'F');
	else if (resize_cast(value, (const char *) out, lo, hi) < 0)
		putchar(condition);
	if (type == TEXTOID)
		putchar(';');
}

static JsonbValue
chars(const char *s)
{
	return (JsonbValue) {.type = jbvString, .val.string = {s, (int) strlen(s)}};
}

static JsonbValue
sample(int i)
{
	static const char *strings[] = {"", " ", "  ", "TRUE", "FALSE", "UNKNOWN",
		"true   ", "fAlSe ", "T", "1", "a\tb ", "あ😀  ", "a　", "éa X", "漢字🙂\t"};

	if (i == 0)
		return (JsonbValue) {.type = jbvNull};
	if (i < 3)
		return (JsonbValue) {.type = jbvBool, .val.boolean = i == 2};
	return chars(strings[i - 3]);
}

int
main(void)
{
	const char *words[] = {"TRUE", "FALSE", "UNKNOWN"};
	const char *formats[] = {"%s", "   %s  ", "\t%s", "%s　", "%sx", "x%s"};

	for (int request = 0; request < 2; request++)
	{
		for (int i = 0; i < 18; i++)
			observe(sample(i), BOOLOID, request, 0, 0);
		for (int word = 0; word < 3; word++)
		{
			int			n = (int) strlen(words[word]);

			for (int mask = 0; mask < (1 << n); mask++)
			{
				char		token[8] = {0};

				for (int i = 0; i < n; i++)
				{
					int			c = words[word][i];

					token[i] = (char) ((mask & (1 << i)) ? tolower(c) : c);
				}
				for (int i = 0; i < 6; i++)
				{
					char		input[24];

					snprintf(input, sizeof(input), formats[i], token);
					observe(chars(input), BOOLOID, request, 0, 0);
				}
			}
		}
	}
	for (int request = 0; request < 2; request++)
		for (int hi = 1; hi <= 7; hi++)
			for (int lo = 0; lo <= hi; lo++)
				for (int i = 0; i < 18; i++)
					observe(sample(i), TEXTOID, request, lo, hi);
	return 0;
}
