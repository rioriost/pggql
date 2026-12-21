/* SPDX-License-Identifier: MIT */

#define ereport(...) wp_record_error()

/* The server clips text using its database encoding. Its choice of
 * character boundary is external. Framed UTF-8 uses the verified reader. */
/*@ requires 0 <= bytes && \valid_read(data+(0..bytes-1));
    requires 0 < limit;
    assigns \result \from bytes,limit,data[0..bytes-1];
    ensures 0 <= \result <= bytes;
*/
extern int pg_mbcharcliplen(const char *data, int bytes, int limit);

/*@ predicate zero_run{L}(char *p, integer first, integer end) =
      \forall integer i; first <= i < end ==> p[i] == 0;
*/

/* Check the signed byte count before its exact conversion to size_t.
 * The capacity argument records the original payload allocation. */
/*@ requires 0 <= n <= capacity && src != \null && dst != \null;
    requires \valid(dst+(0..capacity-1)) && \valid_read(src+(0..n-1));
    requires \separated(dst+(0..capacity-1),src+(0..n-1));
    assigns dst[0..n-1] \from n,src[0..n-1];
    ensures \forall integer i; 0 <= i < n ==> dst[i] == \old(src[i]);
    ensures \forall integer i; n <= i < capacity ==> dst[i] == \old(dst[i]);
    ensures \old(zero_run(dst,0,capacity)) ==> zero_run(dst,n,capacity);
*/
extern void wp_copy_bytes(char *dst, const char *src, int n, int capacity);
#undef memcpy

/*@ predicate space_run{L}(char *p, integer start, integer n) =
      \forall integer i; 0 <= i < n ==> p[start+i] == 32;
*/

/* Observe the byte length submitted to a successful string pack.
 * The caller must establish both the active member and readability
 * of the complete payload. Serialization and validation are external. */
/*@ axiomatic PackedLength {
      logic integer packed_length(bytea *frame);
    }
*/
/*@ requires kind == GQL_PROPERTY_STRING && n <= 5*GQL_MAX_STRING_CHARS;
    requires \valid_read(data+(0..n-1));
    assigns \result \from kind,n,data[0..n-1];
    ensures \result != \null && packed_length(\result) == n;
*/
extern bytea *wp_pack_string(GqlPropertyScalarKind kind, const char *data, size_t n);
#define gql_pack_property_scalar(s) \
	wp_pack_string((s)->kind,(s)->value.string.bytes,(s)->value.string.length)

/* Model a successful allocation with disjoint scratch storage.
 * For this terminal fill the caller must establish the destination
 * from the byte count and the recorded allocation size. */
extern struct WpPadding {
	int capacity;
	char data[5 * GQL_MAX_STRING_CHARS];
} wp_pad;
#define wp_storage_size wp_pad.capacity
#define wp_padding wp_pad.data
/*@ requires 0 <= bytes <= 5 * GQL_MAX_STRING_CHARS;
    assigns \result \from bytes;
    assigns wp_storage_size \from bytes;
    ensures \result == wp_padding && wp_storage_size == bytes;
*/
extern char *wp_string_storage(int bytes);
/*@ requires dst == wp_padding && src != \null;
    requires n <= wp_storage_size <= 5 * GQL_MAX_STRING_CHARS;
    requires \valid_read(src+(0..n-1)) && \separated(dst+(0..n-1),src+(0..n-1));
    assigns wp_padding[0..n-1] \from n,src[0..n-1];
    ensures \forall integer i; 0 <= i < n ==> wp_padding[i] == \old(src[i]);
*/
extern void wp_string_copy(char *dst, const char *src, size_t n);
/*@ requires n <= wp_storage_size <= 5 * GQL_MAX_STRING_CHARS && c == 32;
    requires dst == wp_padding + (wp_storage_size-n);
    assigns wp_padding[wp_storage_size-n..wp_storage_size-1] \from c,n,wp_storage_size;
    ensures \forall integer i; 0 <= i < wp_storage_size-n ==> wp_padding[i] == \old(wp_padding[i]);
    ensures space_run(&wp_padding[0],wp_storage_size-n,n);
*/
extern void wp_string_fill(char *dst, int c, size_t n);
#undef palloc
#define palloc wp_string_storage
#undef memcpy
#define memcpy wp_string_copy
#undef memset
#define memset wp_string_fill
#include "../../src/query/character_assignment.h"
#undef gql_pack_property_scalar
#undef wp_padding
#undef wp_storage_size
#undef memset
#undef palloc
#undef memcpy

/* VARDATA_ANY and VARSIZE_ANY_EXHDR expose the decoded source view.
 * One successful palloc0 returns an independent zero-filled buffer.
 * The header macros expose the payload length without the header. */
typedef struct WpBytes
{
	char *data;
	int len;
	int capacity;
} WpBytes;
#define MaxAllocSize ((Size) 1073741823)
enum { VARHDRSZ = 4 };
extern WpBytes wp_byte_value;
#define wp_byte_capacity wp_byte_value.capacity
extern char wp_byte_data[MaxAllocSize - VARHDRSZ];
/*@ requires VARHDRSZ <= size <= MaxAllocSize;
    assigns wp_byte_value.data \from \nothing;
    assigns wp_byte_capacity,wp_byte_value.len,wp_byte_data[0..size - VARHDRSZ-1] \from size;
    assigns \result \from \nothing;
    ensures wp_byte_capacity == size - VARHDRSZ;
    ensures \result == &wp_byte_value && wp_byte_value.data == wp_byte_data;
    ensures zero_run(&wp_byte_data[0],0,size-VARHDRSZ);
*/
extern WpBytes *wp_zero_bytes(int size);
#undef palloc0
#define palloc0 wp_zero_bytes
#define bytea WpBytes
#define VARSIZE_ANY_EXHDR(v) ((v)->len)
#define VARDATA_ANY(v) ((v)->data)
#define VARDATA(v) ((v)->data)
#define SET_VARSIZE(v,n) ((v)->len = (n)-VARHDRSZ)
#define memcpy(d,s,n) wp_copy_bytes((d),(s),(n),wp_byte_capacity)
#include "../../src/query/byte_assignment.h"
#undef memcpy
#undef SET_VARSIZE
#undef VARDATA
#undef VARDATA_ANY
#undef VARSIZE_ANY_EXHDR
#undef bytea
#undef palloc0
#undef MaxAllocSize
#undef wp_byte_capacity
#undef ereport
