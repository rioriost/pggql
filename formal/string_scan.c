/* SPDX-License-Identifier: MIT */
/* The driver records actual loop entries and the success exit in the
 * extracted scanner. The normal UTF-8 verifier makes the decision. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "record_layout.h"
#include "string_wire_utf8.h"

typedef size_t Size;
#define Min(a,b) ((a) < (b) ? (a) : (b))

static const char *origin;
static Size total, seen, consumed, remaining;
static int positions, width;
static bool trace;

static void
observe_cursor(const char *data, Size size, int length)
{
	Size		offset = (Size) (data - origin);

	if (offset > total || size != total - offset || length < 0 ||
		(Size) length > offset || offset > 4 * (Size) length)
		abort();
	if (seen == 0)
	{
		if (offset != 0 || length != 0)
			abort();
	}
	else if (width < 1 || width > 4 || offset != consumed + (Size) width ||
			 (Size) width > remaining || size != remaining - (Size) width ||
			 length != positions + 1)
		abort();
	seen++;
	consumed = offset;
	remaining = size;
	positions = length;
	width = size != 0 && (unsigned char) *data < 0x80 ? 1 : 0;
	if (trace)
		printf("%zu:%zu:%d;", offset, size, length);
}

static int
observe_verifier(const char *data, int size)
{
	if (seen == 0 || remaining == 0 || data != origin + consumed ||
		size != (int) Min(remaining, 4) || width != 0 || (unsigned char) *data < 0x80)
		abort();
	width = verify_utf8(data, size);
	if (width == 0 || width > size)
		abort();
	return width;
}

#define pg_encoding_verifymbchar(encoding,data,length) observe_verifier(data,length)
#include "observed_string_scan.h"

static void
run(const char *bytes, Size size, bool fullTrace)
{
	int			result;

	origin = bytes;
	total = size;
	trace = fullTrace;
	seen = consumed = remaining = 0;
	positions = width = 0;
	result = gql_property_string_length(bytes, size);
	if (size > (Size) GQL_MAX_STRING_CHARS * 4)
	{
		if (seen != 0 || result != GQL_MAX_STRING_CHARS + 1)
			abort();
	}
	else if (seen != (Size) positions + 1 ||
			 (result >= 0 && (remaining != 0 || result != positions)) ||
			 (result == -1 && (remaining == 0 || width >= 0)) ||
			 result < -1)
		abort();
	if (trace)
		printf("=%d\n", result);
	else
		printf("%zu:%zu:%zu:%d=%d\n", seen, consumed, remaining, positions, result);
}

typedef struct
{
	char		bytes[6];
	Size		size;
} Chunk;

static void
short_probes(void)
{
	const Chunk chunks[] = {
		{"a",1}, {"\0",1}, {"\xc2\x80",2}, {"\xe0\xa0\x80",3},
		{"\xf4\x8f\xbf\xbf",4}, {"e\xcc\x81",3}, {"\x7f",1}, {"\xf0\x90\x80\x80",4}
	};
	const Chunk tails[] = {
		{"",0}, {"\0",1}, {"\xc2",1}, {"\xc0\x80",2}, {"\xed\xa0\x80",3},
		{"\xf4\x90\x80\x80",4}, {"\xff",1}, {"\xe2\x82",2}, {"\xf0\x9f\x99",3},
		{"\xe0\xa0\x80",3}, {"\0\x80",2}, {"\xa0",1}, {"\xc2" "A",2}, {"\xe0\x80\xff",3},
		{"\xf4\x8f\xbf\xbf",4}, {"\xc2\x80\xcc\x81\0",5}
	};
	char		bytes[7 * 4 + 5];

	for (Size n = 0; n < 8; n++)
		for (Size start = 0; start < 8; start++)
		{
			Size		prefix = 0;

			for (Size i = 0; i < n; i++)
			{
				const Chunk *part = &chunks[(start + i) % 8];

				memcpy(bytes + prefix, part->bytes, part->size);
				prefix += part->size;
			}
			for (Size tail = 0; tail < sizeof(tails) / sizeof(tails[0]); tail++)
			{
				memcpy(bytes + prefix, tails[tail].bytes, tails[tail].size);
				run(bytes, prefix + tails[tail].size, true);
			}
		}
}

static void
boundary_probes(void)
{
	const Size cap = (Size) GQL_MAX_STRING_CHARS * 4;
	char	   *bytes = malloc(cap + 1);

	if (!bytes)
		abort();
	memset(bytes, 0, cap);
	run(bytes, GQL_MAX_STRING_CHARS - 1, false);
	run(bytes, GQL_MAX_STRING_CHARS, false);
	run(bytes, GQL_MAX_STRING_CHARS + 1, false);
	run(bytes, cap, false);
	for (Size i = 0; i < cap; i += 4)
		memcpy(bytes + i, "\xf4\x8f\xbf\xbf", 4);
	run(bytes, cap, false);
	bytes[cap] = (char) 0xff;
	run(bytes, cap + 1, false);
	memcpy(bytes + cap - 4, "abc\xff", 4);
	run(bytes, cap, false);
	free(bytes);
}

int
main(void)
{
	short_probes();
	boundary_probes();
	return 0;
}
