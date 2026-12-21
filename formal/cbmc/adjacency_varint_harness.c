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
	GqlVarint	read_back;
	unsigned int available;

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

	/* The production decoder may see bytes from subsequent fields. */
	read_back = get_varint(encoded, VARINT_CAPACITY);
	__CPROVER_assert(read_back.length == length, "decoder stops at the first terminator");
	__CPROVER_assert(read_back.value == value, "production codec round-trip");
	read_back = get_varint(encoded, (unsigned int) (length - 1));
	__CPROVER_assert(read_back.length == 0, "truncated varints are rejected");

	for (ptrdiff_t i = length; i < VARINT_CAPACITY; i++)
		__CPROVER_assert(encoded[i] == initial[i], "unused destination bytes are unchanged");

	/* The converse direction starts from arbitrary bytes, including
	 * malformed encodings and incomplete buffers. */
	available = nondet_uchar();
	__CPROVER_assume(available <= VARINT_CAPACITY);
	read_back = get_varint(initial, available);
	__CPROVER_assert(read_back.length <= available, "decoder respects the input length");
	__CPROVER_assert(read_back.value <= INT64_MAX, "decoded value fits in 63 bits");
	if (read_back.length != 0)
	{
		length = put_varint(encoded, read_back.value) - encoded;
		__CPROVER_assert(length == read_back.length, "accepted prefix has minimal length");
		for (ptrdiff_t i = 0; i < length; i++)
			__CPROVER_assert(encoded[i] == initial[i], "accepted bytes round-trip");
	}
	return 0;
}
