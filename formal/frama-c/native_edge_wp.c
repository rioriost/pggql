/* SPDX-License-Identifier: MIT */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef uint8_t uint8;
typedef uint16_t uint16;
typedef uint32_t uint32;
typedef int64_t int64;
typedef size_t Size;
typedef struct HeapTupleData *HeapTuple;
typedef struct HeapTupleHeaderData *HeapTupleHeader;

#define GQL_EDGE_RECORD_V4 0x42
#define GQL_EDGE_RECORD_V5 0x52
#define GQL_NODE_RECORD_V5 0x51
#define PG_INT64_MAX INT64_MAX

/*
 * Only these PostgreSQL heap fields are read. The contract supplies the
 * readable byte span and separate output slots. PostgreSQL's construction
 * and ownership of heap storage are outside this local model. The byte
 * pointer is the view of t_data that the server produces by casting it.
 */
struct HeapTupleHeaderData
{
	uint16		t_infomask2;
	uint8		t_hoff;
};

struct HeapTupleData
{
	uint32		t_len;
	HeapTupleHeader t_data;
	const char *bytes;
};

typedef uint64_t uint64;

#define GQL_NATIVE_TUPLE 0x0800
#define SizeofHeapTupleHeader 23
#define MAXALIGN(n) (((n) + 7) & ~7)
#define VARHDRSZ_SHORT 1
#define VARATT_IS_1B(p) ((((uint8) *(p)) & 1) != 0)
#define VARATT_IS_1B_E(p) ((uint8) *(p) == 1)
#define VARSIZE_1B(p) (((uint8) *(p)) >> 1)
#define unlikely(condition) (condition)
#define GQL_NATIVE_HEAP_BYTES(tuple) ((tuple)->bytes)

/*@ logic char *native_edge_heap_bytes{L}(HeapTuple tuple) = tuple->bytes; */

/*
 * Typed WP does not reason about an eight-byte memcpy into a uint64.
 * Its host-word adapter stores the scalar represented by the source frame
 * on this PostgreSQL host. pg_ntoh64 then recovers the corresponding
 * big-endian integer. PostgreSQL/libc supply these two local guarantees.
 */
/*@ axiomatic HostNativeWord {
      logic integer native_memory_word(uint64 word);
    }
*/
/*@ requires size == sizeof(uint64);
    requires \valid(dst) && \valid_read(src + (0 .. 7));
    requires \separated(dst, src + (0 .. 7));
    assigns *dst \from src[0 .. 7];
    ensures native_memory_word(*dst) ==
      (uint8) src[0] * 72057594037927936 + (uint8) src[1] * 281474976710656 +
      (uint8) src[2] * 1099511627776 + (uint8) src[3] * 4294967296 +
      (uint8) src[4] * 16777216 + (uint8) src[5] * 65536 +
      (uint8) src[6] * 256 + (uint8) src[7];
*/
extern void wp_native_memcpy64(uint64 *dst, const char *src, Size size);

/*@ requires 0 <= native_memory_word(value) <= UINT64_MAX;
    assigns \result \from value;
    ensures \result == native_memory_word(value);
*/
extern uint64 wp_native_ntoh64(uint64 value);

/* The record byte frame returned by the node reader. */
typedef struct GqlRecordBytes
{
	const char *data;
	Size		size;
	const char *datum;
	Size		datum_size;
} GqlRecordBytes;

#define memcpy wp_native_memcpy64
#define pg_ntoh64 wp_native_ntoh64
#include "../../src/query/fast_native_edge.h"
#include "../../src/query/fast_native_node.h"
#undef pg_ntoh64
#undef memcpy
#undef GQL_NATIVE_HEAP_BYTES

/* The storage codec shares the native scan's network-word observation.
 * Its typed adapters apply the same PostgreSQL and libc contracts to
 * the storage call sites. */
/*@ requires size == sizeof(uint64);
    requires \valid(dst) && \valid_read(src + (0 .. 7));
    requires \separated(dst, src + (0 .. 7));
    assigns *dst \from src[0 .. 7];
    ensures native_memory_word(*dst) == native_edge_be64{Pre}(src);
    ensures 0 <= native_memory_word(*dst) <= UINT64_MAX;
*/
extern void wp_record_id_load64(uint64 *dst, const char *src, Size size);

/*@ requires 0 <= native_memory_word(value) <= UINT64_MAX;
    assigns \result \from value;
    ensures \result == native_memory_word(value);
*/
extern uint64 wp_record_id_ntoh64(uint64 value);

/*@ assigns \result \from value;
    ensures native_memory_word(\result) == value;
*/
extern uint64 wp_record_id_hton64(uint64 value);

/*@ requires size == sizeof(uint64);
    requires \valid(dst + (0 .. 7)) && \valid_read(src);
    requires \separated(dst + (0 .. 7), src);
    assigns dst[0 .. 7] \from *src;
    ensures native_edge_be64(dst) == native_memory_word(\old(*src));
*/
extern void wp_record_id_store64(char *dst, const uint64 *src, Size size);

#define memcpy wp_record_id_load64
#define pg_ntoh64 wp_record_id_ntoh64
#include "../../src/read_record_id.h"
#undef pg_ntoh64
#undef memcpy

#define memcpy wp_record_id_store64
#define pg_hton64 wp_record_id_hton64
#include "../../src/pack_record_id.h"
#undef pg_hton64
#undef memcpy

/* The server exposes the payload and length of the detoasted bytea.
 * Model the UUID as the unsigned 16-byte PostgreSQL representation. */
#define UUID_LEN 16
#define GQL_REQUEST_NODE 0x17
#define GQL_REQUEST_EDGE 0x18
#define OidIsValid(oid) ((oid) != 0)
typedef uint32 Oid;
typedef struct { unsigned char data[UUID_LEN]; } pg_uuid_t;
typedef struct
{
    const char *data;
    Size size;
} bytea;

#include "../../src/element_reference_type.h"

/*@ logic integer reference_be32{L}(char *p) =
      (uint8) p[0] * 16777216 + (uint8) p[1] * 65536 + (uint8) p[2] * 256 + (uint8) p[3];
    axiomatic HostReferenceWord {
      logic integer reference_memory_word32(uint32 value);
    }
*/
/*@ requires \valid(dst) && \valid_read(src + (0 .. 3));
    requires \separated(dst,src + (0 .. 3));
    assigns *dst \from src[0 .. 3];
    ensures reference_memory_word32(*dst) == reference_be32{Pre}(src);
    ensures 0 <= reference_memory_word32(*dst) <= UINT32_MAX;
*/
extern void wp_reference_copy32(uint32 *dst, const char *src);

/*@ requires 0 <= reference_memory_word32(value) <= UINT32_MAX;
    assigns \result \from value;
    ensures \result == reference_memory_word32(value);
*/
extern uint32 wp_reference_ntoh32(uint32 value);

/*@ requires \valid(dst) && \valid_read(src + (0 .. UUID_LEN - 1));
    requires \separated(dst,src + (0 .. UUID_LEN - 1));
    assigns dst->data[0 .. UUID_LEN - 1] \from src[0 .. UUID_LEN - 1];
    ensures \forall integer i; 0 <= i < UUID_LEN ==> dst->data[i] == (uint8) \at(src[i],Pre);
*/
extern void wp_reference_copy_uuid(pg_uuid_t *dst, const char *src);

#define VARDATA_ANY(frame) ((frame)->data)
#define VARSIZE_ANY_EXHDR(frame) ((frame)->size)
#define GQL_COPY_REFERENCE_WORD64(dst,src) wp_record_id_load64(dst,src,sizeof(uint64))
#define GQL_COPY_REFERENCE_WORD32 wp_reference_copy32
#define GQL_COPY_REFERENCE_UUID wp_reference_copy_uuid
#define pg_ntoh64 wp_record_id_ntoh64
#define pg_ntoh32 wp_reference_ntoh32
#include "../../src/element_reference_view.h"
#undef pg_ntoh32
#undef pg_ntoh64
#undef VARSIZE_ANY_EXHDR
#undef VARDATA_ANY

/* Successful comparisons use the fixed-width payload in its existing
 * unsigned byte order. A pair can share the same backing bytes. */
// codeql[cpp/commented-out-code]
/*@ predicate same_reference_bytes{L}(char *a, char *b, integer size) =
      \forall integer i; 0 <= i < size ==> (uint8) a[i] == (uint8) b[i]; // @{
    predicate reference_bytes_before{L}(char *a, char *b, integer size) =
      \exists integer i; 0 <= i < size && (uint8) a[i] < (uint8) b[i] &&
        same_reference_bytes(a,b,i); // @{
*/

/* libc compares unsigned bytes. Its return magnitude is unspecified when
 * the operands differ. The fixed width is the entire reference payload. */
/*@ requires size == GQL_REFERENCE_BYTES;
    requires \valid_read(a + (0 .. size - 1)) && \valid_read(b + (0 .. size - 1));
    assigns \nothing;
    ensures \result == 0 <==> same_reference_bytes(a,b,size);
    ensures \result < 0 <==> reference_bytes_before(a,b,size);
    ensures \result > 0 <==> reference_bytes_before(b,a,size);
*/
extern int wp_reference_memcmp(const char *a, const char *b, Size size);

/* PostgreSQL ERROR leaves the operation without returning. */
/*@ assigns \nothing;
    ensures \false;
*/
extern void wp_reference_compare_error(void);

#define VARDATA_ANY(frame) ((frame)->data)
#define memcmp wp_reference_memcmp
#define ereport(...) wp_reference_compare_error()
#include "../../src/element_reference_compare.h"
#undef ereport
#undef memcmp
#undef VARDATA_ANY

/* An object's network-ordered representation is observed through the
 * same unsigned byte decoder as the client-side view. */
/*@ assigns \result \from value;
    ensures reference_memory_word32(\result) == value;
*/
extern uint32 wp_reference_hton32(uint32 value);

/*@ requires \valid(dst + (0 .. 3)) && \valid_read(src);
    requires \separated(dst + (0 .. 3), src);
    assigns dst[0 .. 3] \from *src;
    ensures reference_be32(dst) == reference_memory_word32(\old(*src));
*/
extern void wp_reference_store32(char *dst, const uint32 *src);

/*@ requires \valid(dst + (0 .. UUID_LEN - 1)) && \valid_read(src);
    requires \separated(dst + (0 .. UUID_LEN - 1), src);
    assigns dst[0 .. UUID_LEN - 1] \from src->data[0 .. UUID_LEN - 1];
    ensures \forall integer i; 0 <= i < UUID_LEN ==> (uint8) dst[i] == \at(src->data[i],Pre);
*/
extern void wp_reference_store_uuid(char *dst, const pg_uuid_t *src);

#define GQL_STORE_REFERENCE_WORD64(dst, src) wp_record_id_store64((dst), (src), sizeof(uint64))
#define GQL_STORE_REFERENCE_WORD32 wp_reference_store32
#define GQL_STORE_REFERENCE_UUID wp_reference_store_uuid
#define pg_hton64 wp_record_id_hton64
#define pg_hton32 wp_reference_hton32
#include "../../src/element_reference_write.h"
#undef pg_hton32
#undef pg_hton64
#undef GQL_STORE_REFERENCE_UUID
#undef GQL_STORE_REFERENCE_WORD32
#undef GQL_STORE_REFERENCE_WORD64
