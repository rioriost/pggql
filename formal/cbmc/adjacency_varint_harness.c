/* SPDX-License-Identifier: MIT */

#include <stddef.h>

#include "../../src/adjacency_varint.h"

#define VARINT_CAPACITY 9

uint64_t nondet_uint64(void);
unsigned char nondet_uchar(void);
void __CPROVER_assume(_Bool condition);
void __CPROVER_assert(_Bool condition, const char *description);

int
main(void)
{
	uint64_t	value = nondet_uint64();
	uint64_t	decoded = 0;
	unsigned char initial[VARINT_CAPACITY];
	unsigned char encoded[VARINT_CAPACITY];
	ptrdiff_t	length;

	/* Counts and positive graph ID deltas/neighbors all fit in 63 bits. */
	__CPROVER_assume(value <= INT64_MAX);
	for (int i = 0; i < VARINT_CAPACITY; i++)
		initial[i] = encoded[i] = nondet_uchar();

	length = put_varint(encoded, value) - encoded;
	__CPROVER_assert(length >= 1 && length <= VARINT_CAPACITY,
					 "encoder returns a valid output length");
	if (length < 1 || length > VARINT_CAPACITY)
		return 0;

	__CPROVER_assert(length == 1 || encoded[length - 1] % 128 != 0,
					 "encoding has no redundant high zero digit");
	/* Evaluate the digits high to low, independently of the production decoder. */
	for (ptrdiff_t i = length; i > 0; i--)
	{
		unsigned char byte = encoded[i - 1];

		__CPROVER_assert((byte >= 128) == (i != length),
						 "only the final byte clears the continuation bit");
		decoded = decoded * 128 + byte % 128;
	}
	__CPROVER_assert(decoded == value, "digits reconstruct the input");

	for (ptrdiff_t i = length; i < VARINT_CAPACITY; i++)
		__CPROVER_assert(encoded[i] == initial[i], "unused destination bytes are unchanged");
	return 0;
}
