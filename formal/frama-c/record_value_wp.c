/* SPDX-License-Identifier: MIT */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef size_t Size;

/* PostgreSQL supplies the observed varlena byte view and its size. */
struct varlena
{
	const char *bytes;
	Size		size;
};

#define VARHDRSZ 4
#define VARHDRSZ_SHORT 1
#define VARATT_SHORT_MAX 127

#define GQL_PACK_VALUE_BYTES(value) ((value)->bytes)
#define VARSIZE_ANY(value) ((value)->size)
#define VARDATA(value) ((value)->bytes + VARHDRSZ)
#define VARATT_CONVERTED_SHORT_SIZE(value) ((value)->size - VARHDRSZ + VARHDRSZ_SHORT)
#define VARATT_CAN_MAKE_SHORT(value) \
	((((uint8_t) (value)->bytes[0]) & 3) == 0 && VARATT_CONVERTED_SHORT_SIZE(value) <= VARATT_SHORT_MAX)
#define SET_VARSIZE_SHORT(dst,size) (*(dst) = (char) (((size) << 1) | 1))

/* libc supplies the copy contract for disjoint readable and writable
 * spans. No assumptions are made about the payload's contents. */
/*@ requires \valid(dst + (0 .. size - 1)) && \valid_read(src + (0 .. size - 1));
    requires \separated(dst + (0 .. size - 1), src + (0 .. size - 1));
    assigns dst[0 .. size - 1] \from src[0 .. size - 1];
    ensures \forall integer i; 0 <= i < size ==> dst[i] == \at(src[i], Pre);
*/
extern void wp_pack_value_copy(char *dst, const char *src, Size size);

#define memcpy wp_pack_value_copy
#include "../../src/pack_record_value.h"
#undef memcpy

typedef struct GqlRecordBytes
{
	const char *data;
	Size		size;
	const char *datum;
	Size		datum_size;
} GqlRecordBytes;

typedef uint32_t varattrib_4b;
typedef struct varatt_external
{
	unsigned char payload[16];
} varatt_external;

#define VARHDRSZ_EXTERNAL 2
#define VARHDRSZ_COMPRESSED 8
#define VARTAG_ONDISK 18

#define VARATT_IS_1B(p) ((((uint8_t) *(p)) & 1) != 0)
#define VARATT_IS_1B_E(p) ((uint8_t) *(p) == 1)
#define VARATT_IS_EXTERNAL_ONDISK(p) (VARATT_IS_1B_E(p) && (uint8_t) (p)[1] == VARTAG_ONDISK)
#define VARSIZE_1B(p) (((uint8_t) *(p)) >> 1)
#define VARATT_IS_4B_U(p) (((*(p)) & 3u) == 0)
#define VARATT_IS_4B_C(p) (((*(p)) & 3u) == 2)
#define VARSIZE_4B(p) ((*(p)) >> 2)

/* The production memcpy copies only the first word of varattrib_4b.
 * The host word preserves the little-endian byte order and the tag bits
 * in the lowest byte. */
/*@ requires size == VARHDRSZ;
    requires \valid(dst) && \valid_read(src + (0 .. VARHDRSZ - 1));
    requires \separated(dst, src + (0 .. VARHDRSZ - 1));
    assigns *dst \from src[0 .. VARHDRSZ - 1];
    ensures *dst == (uint8_t) src[0] + (uint8_t) src[1] * 256 +
                    (uint8_t) src[2] * 65536 + (uint8_t) src[3] * 16777216;
    ensures (*dst & 3u) == ((uint8_t) src[0] & 3u);
*/
extern void wp_read_value_copy_word(varattrib_4b *dst, const char *src, Size size);

#define memcpy wp_read_value_copy_word
#include "../../src/read_record_value.h"
#undef memcpy
