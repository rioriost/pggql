/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ADJACENCY_VARINT_H
#define PG_GQL_ADJACENCY_VARINT_H

#include <stdint.h>

/* Unlike edge IDs, the chunk count may have less than nine bytes of capacity. */
/*@ logic integer adjacency_varint_size(integer value) =
      value < 0x80               ? 1 :
      value < 0x4000             ? 2 :
      value < 0x200000           ? 3 :
      value < 0x10000000         ? 4 :
      value < 0x800000000        ? 5 :
      value < 0x40000000000      ? 6 :
      value < 0x2000000000000    ? 7 :
      value < 0x100000000000000  ? 8 : 9;
*/

/*@ requires value <= 0x7fffffffffffffff;
    requires \valid(out + (0 .. adjacency_varint_size(value) - 1));
    assigns out[0 .. adjacency_varint_size(value) - 1];
    assigns \result \from out, value;
    ensures \result == \old(out) + adjacency_varint_size(\old(value));
*/
static unsigned char *
put_varint(unsigned char *out, uint64_t value)
{
	/*@ ghost int written = 0; */

	/*@ loop invariant cursor: out == \at(out, Pre) + written;
	    loop invariant domain: value <= 0x7fffffffffffffff;
	    loop invariant length: written + adjacency_varint_size(value) ==
	        adjacency_varint_size(\at(value, Pre));
	    loop invariant bounds: 0 <= written < adjacency_varint_size(\at(value, Pre));
	    loop assigns out, value, written,
	        \at(out, Pre)[0 .. adjacency_varint_size(\at(value, Pre)) - 1];
	    loop variant value;
	*/
	while (value >= 128)
	{
		*out++ = (value & 127) | 128;
		/* Unsigned division by 128 is a shift and keeps the size proof arithmetic. */
		value /= 128;
		/*@ ghost written++; */
	}
	*out++ = value;
	return out;
}

#endif
