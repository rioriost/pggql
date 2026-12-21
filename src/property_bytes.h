/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PROPERTY_BYTES_H
#define PG_GQL_PROPERTY_BYTES_H

#include "record_layout.h"

// codeql[cpp/commented-out-code]
/*@ logic integer map_word{L}(char *p) =
      (integer)(uint8_t)p[0] * 16777216 + (integer)(uint8_t)p[1] * 65536 +
      (integer)(uint8_t)p[2] * 256 + (integer)(uint8_t)p[3]; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. 3)); // @{
    assigns \nothing; // @{
    ensures \result == map_word(data); // @{
*/
static uint32_t
map_uint32(const char *data)
{
	return (uint32_t) (uint8_t) data[0] * 16777216u +
		(uint32_t) (uint8_t) data[1] * 65536u +
		(uint32_t) (uint8_t) data[2] * 256u +
		(uint32_t) (uint8_t) data[3];
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(data + (0 .. 3)); // @{
    assigns data[0 .. 3]; // @{
    ensures (uint8_t)data[0] == word / 16777216; // @{
    ensures (uint8_t)data[1] == word / 65536 % 256; // @{
    ensures (uint8_t)data[2] == word / 256 % 256; // @{
    ensures (uint8_t)data[3] == word % 256; // @{
*/
static void
map_write_uint32(char *data, uint32_t word)
{
	data[0] = (char) (word / 16777216u);
	data[1] = (char) (word / 65536u % 256u);
	data[2] = (char) (word / 256u % 256u);
	data[3] = (char) (word % 256u);
}

/* memcmp compares the common span. A strict prefix sorts first. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result == 0 <==> prefix == 0 && left == right; // @{
    ensures \result < 0 <==> prefix < 0 || (prefix == 0 && left < right); // @{
    ensures \result > 0 <==> prefix > 0 || (prefix == 0 && left > right); // @{
    ensures prefix != 0 ==> \result == prefix; // @{
    ensures prefix == 0 ==> \result == (left > right ? 1 : left < right ? -1 : 0); // @{
*/
static inline int
property_byte_order(int prefix, size_t left, size_t right)
{
	if (prefix != 0)
		return prefix;
	return (left > right) - (left < right);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. size - 1)); // @{
    requires \valid(value) && \separated(value, data + (0 .. size - 1)); // @{
    assigns *value; // @{
    ensures \result <==> size == 1 && 0 <= data[0] <= 1; // @{
    ensures \result ==> *value == data[0]; // @{
*/
static inline bool
scalar_bool_payload(const char *data, size_t size, bool *value)
{
	if (size != 1 || (data[0] != 0 && data[0] != 1))
		return false;
	*value = data[0] != 0;
	return true;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. size - 1)); // @{
    requires \valid(value) && \separated(value, data + (0 .. size - 1)); // @{
    assigns *value; // @{
    ensures \result <==> size == 4; // @{
    ensures \result ==> *value == map_word(data) -
        ((uint8_t)data[0] >= 128 ? 4294967296 : 0); // @{
*/
static inline bool
scalar_int_payload(const char *data, size_t size, int32_t *value)
{
	uint32_t	bits;

	if (size != sizeof(bits))
		return false;
	bits = map_uint32(data);
	/* Convert two's complement without an out-of-range signed cast. */
	*value = bits <= INT32_MAX ? (int32_t) bits : -1 - (int32_t) (UINT32_MAX - bits);
	return true;
}

/* Exponent 2047 denotes infinity or NaN for either sign of binary64. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> (bits / 4503599627370496) % 2048 != 2047; // @{
*/
static inline bool
scalar_finite_bits(uint64_t bits)
{
	return bits % (UINT64_C(1) << 63) < UINT64_C(0x7ff0000000000000);
}

// codeql[cpp/commented-out-code]
/*@ predicate request_type(integer tag, integer digits) =
      (tag == 0x15 && 0 <= digits <= 16383) ||
      ((0x11 <= tag <= 0x14 || tag == 0x17 || tag == 0x18) && digits == 0); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid(data + (0 .. 3)); // @{
    requires request_type(kind, scale); // @{
    assigns data[0 .. 3]; // @{
    ensures data[0] == 0x16 && data[1] == kind; // @{
    ensures 256 * data[2] + data[3] == scale; // @{
*/
static inline void
write_request_null(unsigned char *data, uint8_t kind, int scale)
{
	data[0] = GQL_REQUEST_NULL;
	data[1] = kind;
	data[2] = scale / 256;
	data[3] = scale % 256;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. size - 1)); // @{
    requires \valid(kind) && \valid(scale); // @{
    requires \separated(kind, scale, data + (0 .. size - 1)); // @{
    assigns *kind, *scale; // @{
    ensures \result <==> size == 4 && data[0] == 0x16 &&
        request_type(data[1], 256 * data[2] + data[3]); // @{
    ensures \result ==> *kind == data[1] && *scale == 256 * data[2] + data[3]; // @{
    ensures !\result ==> *kind == \old(*kind) && *scale == \old(*scale); // @{
*/
static inline bool
request_null_payload(const unsigned char *data, size_t size, uint8_t *kind, int *scale)
{
	int			digits;

	if (size != 4 || data[0] != GQL_REQUEST_NULL)
		return false;
	digits = (int) data[2] * 256 + data[3];
	switch (data[1])
	{
		case GQL_PROPERTY_BOOL:
		case GQL_PROPERTY_INT:
		case GQL_PROPERTY_FLOAT:
		case GQL_PROPERTY_STRING:
		case GQL_REQUEST_NODE:
		case GQL_REQUEST_EDGE:
			if (digits != 0)
				return false;
			break;
		case GQL_PROPERTY_EXACT:
			if (digits > GQL_MAX_EXACT_SCALE)
				return false;
			break;
		default:
			return false;
	}
	*kind = data[1];
	*scale = digits;
	return true;
}

#endif
