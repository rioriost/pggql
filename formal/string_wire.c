/* SPDX-License-Identifier: MIT */
/* STRING storage tests. A PG build can link the released UTF-8 verifier
 * from libpgcommon; the standalone formal checks use a reference adapter. */
#include "scalar_wire_env.h"

#define Min(a,b) ((a) < (b) ? (a) : (b))
#define ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE 22003
#define ERRCODE_CHARACTER_NOT_IN_REPERTOIRE 22021
#define ERRCODE_STRING_DATA_RIGHT_TRUNCATION 22001

static int raised_code;

#undef ereport
#define ereport(level,args) (args, scalar_error())
#define errcode(code) (raised_code = (code))
#define errmsg(...) ((void) 0)

#include "string_wire_utf8.h"
#define pg_encoding_verifymbchar(encoding,data,length) verify_utf8(data,length)

#include "scalar_codec.h"

static unsigned
encode_scalar(char *bytes, uint32 scalar)
{
	unsigned	width = scalar < 0x80 ? 1 : scalar < 0x800 ? 2 : scalar < 0x10000 ? 3 : 4;
	const unsigned prefix[] = {0, 0, 0xc0, 0xe0, 0xf0};

	for (unsigned i = width - 1; i != 0; i--)
	{
		bytes[i] = (char) (0x80 + scalar % 64);
		scalar /= 64;
	}
	bytes[0] = (char) (prefix[width] + scalar);
	return width;
}

static int
pack_case(const char *frame, Size size)
{
	GqlPropertyScalar scalar = {.kind = GQL_PROPERTY_STRING};

	scalar.value.string.bytes = frame + 1;
	scalar.value.string.length = size - 1;
	expect_error = true;
	if (setjmp(rejected_scalar) != 0)
	{
		expect_error = false;
		return raised_code;
	}
	bytea	   *packed = gql_pack_property_scalar(&scalar);

	expect_error = false;
	if (packed->size != VARHDRSZ + size || memcmp(VARDATA(packed), frame, size) != 0)
		abort();
	free(packed);
	return 0;
}

static int
check_case(const char *frame, Size size)
{
	GqlPropertyScalar scalar = {.kind = GQL_PROPERTY_BOOL};
	int			raw = gql_property_string_length(frame + 1, size - 1);
	bool		view = gql_property_scalar_view(frame, size, &scalar);
	int			error = pack_case(frame, size);

	if (view != (0 <= raw && raw <= GQL_MAX_STRING_CHARS))
		abort();
	if (view)
	{
		if (error || scalar.kind != GQL_PROPERTY_STRING ||
			scalar.value.string.bytes != frame + 1 ||
			scalar.value.string.length != size - 1 ||
			scalar.value.string.characters != raw)
			abort();
	}
	else if (scalar.kind != GQL_PROPERTY_BOOL ||
			 error != (raw < 0 ? 22021 : 22001))
		abort();
	return raw;
}

static void
every_scalar(void)
{
	Size		count[5] = {0};
	char		frame[5] = {GQL_PROPERTY_STRING};

	for (uint32 scalar = 0; scalar <= 0x10ffff; scalar++)
	{
		unsigned	width;

		if (scalar >= 0xd800 && scalar <= 0xdfff)
			continue;
		width = encode_scalar(frame + 1, scalar);
		if (check_case(frame, width + 1) != 1)
			abort();
		count[width]++;
	}
	printf("%zu,%zu,%zu,%zu\n", count[1], count[2], count[3], count[4]);
}

static void
short_payloads(void)
{
	static const unsigned second[] = {0, 0x41, 0x7f, 0x80, 0x8f, 0x90, 0x9f, 0xa0,
		0xbf, 0xc0, 0xc2, 0xed, 0xf4, 0xff};
	static const unsigned tail[] = {0, 0x7f, 0x80, 0xbf, 0xc0, 0xff};
	char		frame[5] = {GQL_PROPERTY_STRING};

	printf("%d\n", check_case(frame, 1));
	for (unsigned a = 0; a < 256; a++)
	{
		frame[1] = (char) a;
		putchar('1' + check_case(frame, 2));
		for (unsigned b = 0; b < 256; b++)
		{
			frame[2] = (char) b;
			putchar('1' + check_case(frame, 3));
		}
		putchar('\n');
	}
	for (unsigned a = 0; a < 256; a++)
	{
		frame[1] = (char) a;
		for (Size b = 0; b < sizeof(second) / sizeof(second[0]); b++)
		{
			frame[2] = (char) second[b];
			for (Size c = 0; c < sizeof(tail) / sizeof(tail[0]); c++)
			{
				frame[3] = (char) tail[c];
				putchar('1' + check_case(frame, 4));
				for (Size d = 0; d < sizeof(tail) / sizeof(tail[0]); d++)
				{
					frame[4] = (char) tail[d];
					putchar('1' + check_case(frame, 5));
				}
			}
		}
		putchar('\n');
	}
}

static void
length_boundaries(void)
{
	static const uint32 examples[] = {0, 0x79, 0x301, 0x20ac, 0x10ffff};
	const Size max_payload = (Size) GQL_MAX_STRING_CHARS * 4 + 4;
	char	   *frame = palloc(max_payload + 1);

	frame[0] = GQL_PROPERTY_STRING;
	for (Size mode = 0; mode < sizeof(examples) / sizeof(examples[0]); mode++)
	{
		const uint32 scalar = examples[mode];
		char		code[4];
		unsigned	width = encode_scalar(code, scalar);

		for (Size i = 0; i <= GQL_MAX_STRING_CHARS; i++)
			memcpy(frame + 1 + i * width, code, width);
		for (Size n = GQL_MAX_STRING_CHARS - 1; n <= GQL_MAX_STRING_CHARS + 1; n++)
			printf("%d,", check_case(frame, 1 + n * width));
		/* A trailing malformed character after many valid positions.
		 * At four bytes per preceding position this also reaches the
		 * early byte-budget rejection. */
		frame[1 + GQL_MAX_STRING_CHARS * width] = (char) 0xff;
		printf("%d\n", check_case(frame, 2 + GQL_MAX_STRING_CHARS * width));
	}
	for (Size n = 0; n < sizeof(examples) / sizeof(examples[0]); n++)
	{
		unsigned width = encode_scalar(frame + 1 + n, examples[n]);

		printf("%d,", check_case(frame, 1 + n + width));
		frame[n + 1] = 'x';
	}
	putchar('\n');
	free(frame);
}

int
main(void)
{
	every_scalar();
	short_payloads();
	length_boundaries();
	return 0;
}
