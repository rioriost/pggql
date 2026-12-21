/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_CHARACTER_DOMAIN_H
#define PG_GQL_CHARACTER_DOMAIN_H

#include "../record_layout.h"

/* §18.9 SR 7–19. Lengths count characters, including U+0000. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> (0 <= lo <= hi && 1 <= hi <= 131072); // @{
*/
static inline bool
valid_character_dimensions(int64_t lo, int64_t hi)
{
	return lo >= 0 && lo <= hi && hi >= 1 && hi <= GQL_MAX_STRING_CHARS;
}

/* A graph property check tests the material value without conversion. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> (lo <= count <= hi); // @{
*/
static inline bool
character_length_matches(int32_t count, int32_t lo, int32_t hi)
{
	return count >= lo && count <= hi;
}

/* Positive for padding, negative for removal of trailing spaces. */
// codeql[cpp/commented-out-code]
/*@ requires 0 <= count <= 131072; // @{
    requires 0 <= lo <= hi && 1 <= hi <= 131072; // @{
    assigns \nothing; // @{
    ensures lo <= count + \result <= hi; // @{
    ensures count < lo ==> \result == lo - count; // @{
    ensures count > hi ==> \result == hi - count; // @{
    ensures lo <= count <= hi ==> \result == 0; // @{
    ensures -131072 <= \result <= 131072; // @{
*/
static inline int32_t
character_adjustment(int32_t count, int32_t lo, int32_t hi)
{
	if (count > hi)
		return hi - count;
	if (count < lo)
		return lo - count;
	return 0;
}

/* GQL space is U+0020. UTF-8 encodes it as exactly one byte. */
// codeql[cpp/commented-out-code]
/*@ requires size == 0 || \valid_read(data + (0 .. size-1)); // @{
    assigns \nothing; // @{
    ensures \result <==> (\forall integer k; 0 <= k < size ==> data[k] == 32); // @{
*/
static inline bool
character_spaces(const char *data, size_t size)
{
	// codeql[cpp/commented-out-code]
	/*@ loop invariant 0 <= i <= size; // @{
	    loop invariant \forall integer k; 0 <= k < i ==> data[k] == 32; // @{
	    loop assigns i; // @{
	    loop variant size - i; // @{
	*/
	for (size_t i = 0; i < size; i++)
		if (data[i] != ' ')
			return false;
	return true;
}

/* The caller clips at a character boundary. Only an all-space suffix
 * may be dropped, and only when the operation permits it. */
// codeql[cpp/commented-out-code]
/*@ requires size == 0 || \valid_read(data + (0 .. size-1)); // @{
    assigns \nothing; // @{
    behavior strict: // @{
        assumes !allow_spaces; // @{
        ensures \result <==> size == 0; // @{
    behavior truncate: // @{
        assumes allow_spaces; // @{
        ensures \result <==> (\forall integer k; 0 <= k < size ==> data[k] == 32); // @{
    complete behaviors; // @{
    disjoint behaviors; // @{
*/
static inline bool
character_suffix_fits(const char *data, size_t size, bool allow_spaces)
{
	if (!allow_spaces)
		return !size;
	return character_spaces(data, size);
}

/* §§20.8 and 20.25. A cast may pad or truncate. Either slice
 * already has a validated count no larger than the input. */
// codeql[cpp/commented-out-code]
/*@ requires 0 <= size && 0 <= lo <= hi; // @{
    assigns \nothing; // @{
    ensures lo <= \result <= hi; // @{
    ensures (\result < size) <==> size > hi; // @{
    ensures (\result > size) <==> size < lo; // @{
    ensures size > hi ==> \result == hi; // @{
    ensures size < lo ==> \result == lo; // @{
*/
static inline int32_t
gql_byte_cast_count(int32_t size, int32_t lo, int32_t hi)
{
	return size < lo ? lo : size > hi ? hi : size;
}

typedef struct GqlByteWindow
{
	int32_t		start;
	int32_t		bytes;
	int32_t		hex_length;
} GqlByteWindow;

// codeql[cpp/commented-out-code]
/*@ requires 0 <= size && 0 <= count <= 1073741823; // @{
    requires from_end ==> count <= size; // @{
    assigns \nothing; // @{
    ensures 0 <= \result.start <= size; // @{
    ensures 0 <= \result.bytes <= count; // @{
    ensures \result.start + \result.bytes <= size; // @{
    ensures from_end ==> \result.start + \result.bytes == size; // @{
    ensures !from_end ==> \result.start == 0; // @{
    ensures \result.bytes == (count < size ? count : size); // @{
    ensures \result.hex_length == 2 * count; // @{
    ensures 0 <= 2 * \result.bytes <= \result.hex_length <= 2147483646; // @{
    ensures count > size ==> \result.hex_length - 2 * \result.bytes == 2 * (count - size); // @{
*/
static inline GqlByteWindow
gql_byte_window(int32_t size, int32_t count, bool from_end)
{
	GqlByteWindow result;

	result.start = from_end ? size - count : 0;
	result.bytes = count < size ? count : size;
	result.hex_length = count * 2;
	return result;
}

#endif
