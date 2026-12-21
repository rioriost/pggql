/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ADJACENCY_VARINT_H
#define PG_GQL_ADJACENCY_VARINT_H

#include <stdint.h>

/* Unlike edge IDs, the chunk count may have less than nine bytes of capacity. */
// codeql[cpp/commented-out-code]
/*@ logic integer adjacency_varint_size(integer value) =
      value < 0x80               ? 1 :
      value < 0x4000             ? 2 :
      value < 0x200000           ? 3 :
      value < 0x10000000         ? 4 :
      value < 0x800000000        ? 5 :
      value < 0x40000000000      ? 6 :
      value < 0x2000000000000    ? 7 :
      value < 0x100000000000000  ? 8 : 9; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires value <= 0x7fffffffffffffff; // @{
    requires \valid(out + (0 .. adjacency_varint_size(value) - 1)); // @{
    assigns out[0 .. adjacency_varint_size(value) - 1]; // @{
    assigns \result \from out, value; // @{
    ensures \result == \old(out) + adjacency_varint_size(\old(value)); // @{
*/
static unsigned char *
put_varint(unsigned char *out, uint64_t value)
{
	// codeql[cpp/commented-out-code]
	/*@ ghost int written = 0; // @{
	*/

	// codeql[cpp/commented-out-code]
	/*@ loop invariant cursor: out == \at(out, Pre) + written; // @{
	    loop invariant domain: value <= 0x7fffffffffffffff; // @{
	    loop invariant length: written + adjacency_varint_size(value) ==
	        adjacency_varint_size(\at(value, Pre)); // @{
	    loop invariant bounds: 0 <= written < adjacency_varint_size(\at(value, Pre)); // @{
	    loop assigns out, value, written,
	        \at(out, Pre)[0 .. adjacency_varint_size(\at(value, Pre)) - 1]; // @{
	    loop variant value; // @{
	*/
	while (value >= 128)
	{
		*out++ = (value & 127) | 128;
		/* Unsigned division by 128 is a shift and keeps the size proof arithmetic. */
		value /= 128;
		// codeql[cpp/commented-out-code]
		/*@ ghost written++; // @{
		*/
	}
	*out++ = value;
	return out;
}

/* A zero length reports a malformed or incomplete varint without advancing. */
typedef struct
{
	uint64_t	value;
	unsigned int length;
} GqlVarint;

/* Model 128^i on the finite loop domain 0..9. */
// codeql[cpp/commented-out-code]
/*@ logic integer adjacency_varint_unit(integer i) =
       i == 0 ? 1 : i == 1 ? 128 : i == 2 ? 16384 :
       i == 3 ? 0x200000 : i == 4 ? 0x10000000 : i == 5 ? 0x800000000 :
       i == 6 ? 0x40000000000 : i == 7 ? 0x2000000000000 :
       i == 8 ? 0x100000000000000 : 0x8000000000000000; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. available - 1)); // @{
    assigns \nothing; // @{
    ensures limit: 0 <= \result.length <= 9 && \result.length <= available; // @{
    ensures terminal: \result.length > 0 ==> data[\result.length - 1] < 128; // @{
    ensures minimal: \result.length > 1 ==> data[\result.length - 1] > 0; // @{
    ensures prefix: \forall integer j; 0 <= j < \result.length - 1 ==> data[j] >= 128; // @{
    ensures rejected: \result.length == 0 ==>
        (\forall integer j; 0 <= j < 9 && j < available ==> data[j] >= 128) ||
        (\exists integer k; 0 < k < 9 && k < available && data[k] == 0 &&
         (\forall integer j; 0 <= j < k ==> data[j] >= 128)); // @{
    ensures range: \result.value <= 0x7fffffffffffffff; // @{
*/
static GqlVarint
get_varint(const unsigned char *data, unsigned int available)
{
	uint64_t	value = 0;
	uint64_t	unit = 1;
	unsigned int i;

	// codeql[cpp/commented-out-code]
	/*@ loop invariant bounds: 0 <= i <= 9 && i <= available; // @{
	    loop invariant scale: unit == adjacency_varint_unit(i); // @{
	    loop invariant hi: value < unit; // @{
	    loop invariant prefix: \forall integer j; 0 <= j < i ==> data[j] >= 128; // @{
	    loop assigns i, value, unit; // @{
	    loop variant 9 - i; // @{
	*/
	for (i = 0; i < 9 && i < available; i++)
	{
		unsigned char byte = data[i];

		value += (byte % 128) * unit;
		if (byte < 128)
		{
			if (i > 0 && byte == 0)
				break;
			return (GqlVarint) {value, i + 1};
		}
		unit *= 128;
	}
	return (GqlVarint) {0, 0};
}

#endif
