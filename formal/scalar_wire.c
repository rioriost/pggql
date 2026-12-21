/* SPDX-License-Identifier: MIT */
/* Exercise the extracted production scalar frame codec. The string
 * and exact-decimal callbacks abort if reached in these fixtures. */
#include "scalar_wire_env.h"

static int
gql_property_string_length(const char *data, Size size)
{
	(void) data;
	(void) size;
	abort();
}

#include "scalar_codec.h"

static void
repack(const GqlPropertyScalar *value, const char *frame, Size length)
{
	bytea	   *packed = gql_pack_property_scalar(value);

	if (packed->size != VARHDRSZ + length ||
		memcmp(VARDATA(packed), frame, length) != 0)
		abort();
	free(packed);
}

static void
boolean_cases(void)
{
	char		frame[] = {GQL_PROPERTY_BOOL, 0, 0, 0};

	for (Size length = 1; length <= sizeof(frame); length++)
	{
		for (unsigned i = 0; i < 256; i++)
		{
			GqlPropertyScalar scalar = {.kind = GQL_PROPERTY_FLOAT};

			frame[1] = (char) i;
			if (gql_property_scalar_view(frame, length, &scalar))
			{
				if (scalar.kind != GQL_PROPERTY_BOOL)
					abort();
				repack(&scalar, frame, length);
				putchar(scalar.value.boolean ? 'T' : 'F');
			}
			else
			{
				if (scalar.kind != GQL_PROPERTY_FLOAT)
					abort();
				putchar('-');
			}
		}
	}
	putchar('\n');
}

static void
integer_cases(void)
{
	const uint32 suffixes[] = {0, 1, UINT32_C(0x003c5a69), UINT32_C(0x00ffffff)};
	char		frame[] = {GQL_PROPERTY_INT, 0, 0, 0, 0, 0, 0};

	for (unsigned lead = 0; lead < 256; lead++)
	{
		for (Size j = 0; j < sizeof(suffixes) / sizeof(suffixes[0]); j++)
		{
			uint32		word = ((uint32) lead << 24) | suffixes[j];

			for (unsigned k = 0; k < 4; k++)
				frame[k + 1] = (char) (word >> (24 - k * 8));
			for (Size length = 1; length <= sizeof(frame); length++)
			{
				GqlPropertyScalar scalar = {.kind = GQL_PROPERTY_BOOL};

				if (gql_property_scalar_view(frame, length, &scalar))
				{
					if (scalar.kind != GQL_PROPERTY_INT)
						abort();
					repack(&scalar, frame, length);
					printf("%" PRId32 ";", scalar.value.integer);
				}
				else
				{
					if (scalar.kind != GQL_PROPERTY_BOOL)
						abort();
					putchar('-');
				}
			}
		}
		putchar('\n');
	}
}

static void
reject_float(uint64 bits)
{
	GqlPropertyScalar scalar = {.kind = GQL_PROPERTY_FLOAT};

	memcpy(&scalar.value.floating, &bits, sizeof(bits));
	expect_error = true;
	if (setjmp(rejected_scalar) == 0)
	{
		bytea	   *packed = gql_pack_property_scalar(&scalar);

		free(packed);
		abort();
	}
	expect_error = false;
}

static void
float_cases(void)
{
	const uint64 fractions[] = {0, 1, UINT64_C(0x000a55aa55aa55aa),
		UINT64_C(0x000fffffffffffff)};
	char		frame[10] = {GQL_PROPERTY_FLOAT};

	for (uint64 sign = 0; sign < 2; sign++)
	{
		for (uint64 e = 0; e < 2048; e++)
		{
			for (Size j = 0; j < sizeof(fractions) / sizeof(fractions[0]); j++)
			{
				uint64		bits = (sign << 63) | (e << 52) | fractions[j];
				GqlPropertyScalar scalar = {.kind = GQL_PROPERTY_BOOL};

				for (unsigned k = 0; k < 8; k++)
					frame[k + 1] = (char) (bits >> (56 - k * 8));
				if (gql_property_scalar_view(frame, 9, &scalar))
				{
					uint64		decoded;

					if (scalar.kind != GQL_PROPERTY_FLOAT)
						abort();
					memcpy(&decoded, &scalar.value.floating, sizeof(decoded));
					if (decoded != bits)
						abort();
					repack(&scalar, frame, 9);
					putchar('1');
				}
				else
				{
					if (scalar.kind != GQL_PROPERTY_BOOL)
						abort();
					reject_float(bits);
					putchar('0');
				}
				for (Size length = 1; length <= sizeof(frame); length++)
					if (length != 9 &&
						gql_property_scalar_view(frame, length, &scalar))
						abort();
			}
			if (e % 64 == 63)
				putchar('\n');
		}
	}
}

int
main(void)
{
	GqlPropertyScalar ignored;
	char		marker[] = {GQL_REQUEST_NULL, GQL_PROPERTY_BOOL, 0, 0};

	if (gql_property_scalar_view(NULL, 4, &ignored) ||
		gql_property_scalar_view(marker, 0, &ignored) ||
		gql_property_scalar_view(marker, sizeof(marker), &ignored))
		abort();
	boolean_cases();
	integer_cases();
	float_cases();
	return 0;
}
