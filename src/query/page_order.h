/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PAGE_ORDER_H
#define PG_GQL_PAGE_ORDER_H

#include <stdbool.h>
#include <stdint.h>

/* §16.17 SR 6, IS001. The default depends only on the local direction.
 * Explicit placement is independent of the direction. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures specified ==> (\result <==> first); // @{
    ensures !specified ==> (\result <==> descending); // @{
*/
static inline bool
gql_nulls_first(bool descending, bool specified, bool first)
{
	return specified ? first : descending;
}

/* §16.17 GR 1. Compare one integer key without subtracting its values.
 * A zero result delegates to the next key, including for two nulls. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures -1 <= \result <= 1; // @{
    ensures (\result == 0) <==> ((an && bn) || (!an && !bn && a == b)); // @{
    ensures an && !bn ==> \result == (first ? -1 : 1); // @{
    ensures !an && bn ==> \result == (first ? 1 : -1); // @{
    ensures !an && !bn && a < b ==> \result == (descending ? 1 : -1); // @{
    ensures !an && !bn && a > b ==> \result == (descending ? -1 : 1); // @{
*/
static inline int
gql_order_int64(int64_t a, bool an, int64_t b, bool bn, bool descending, bool first)
{
	if (an != bn)
		return an == first ? -1 : 1;
	if (an || a == b)
		return 0;
	return (a < b) == descending ? 1 : -1;
}

/* §16.17 GR 1. Match each packed sort key to one value at the
 * corresponding one-based SQL ordinal. Positive slots name nodes,
 * negative slots edges. Zero would silently drop a key from both lanes. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures (\result == 0) <==> (offset < 0 || index < 0 || offset + index >= 2147483647); // @{
    ensures \result != 0 && node ==> \result == offset + index + 1; // @{
    ensures \result != 0 && !node ==> \result == -(offset + index + 1); // @{
    ensures \result != 0 ==> (\result > 0 <==> node); // @{
*/
static inline int32_t
gql_sort_slot(int32_t offset, int32_t index, bool node)
{
	int32_t		slot;

	if (offset < 0 || index < 0 || index >= INT32_MAX - offset)
		return 0;
	slot = offset + index + 1;
	return node ? slot : -slot;
}

/* §14.9 GR 3–4. Apply the offset before the limit. A missing limit is
 * represented by -1. In particular, offset + limit need not fit in int64. */
// codeql[cpp/commented-out-code]
/*@ requires size >= 0 && offset >= 0; // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= size; // @{
    ensures \result == (offset < size ? offset : size); // @{
*/
static inline int64_t
gql_page_start(int64_t size, int64_t offset)
{
	return offset < size ? offset : size;
}

// codeql[cpp/commented-out-code]
/*@ requires size >= 0 && offset >= 0 && limit >= -1; // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= size; // @{
    ensures limit >= 0 ==> \result <= limit; // @{
    ensures offset >= size ==> \result == 0; // @{
    ensures offset < size && (limit == -1 || limit >= size - offset) ==> // @{
        \result == size - offset; // @{
    ensures offset < size && 0 <= limit < size - offset ==> \result == limit; // @{
    ensures \result + (offset < size ? offset : size) <= size; // @{
*/
static inline int64_t
gql_page_size(int64_t size, int64_t offset, int64_t limit)
{
	int64_t		available = size - gql_page_start(size, offset);

	return limit >= 0 && limit < available ? limit : available;
}

/* §19.4 GR 1. The child completes before an EXISTS test of its
 * terminal page. Compare COUNT(*) with one bound even when offset
 * plus limit is not representable. Zero limit excludes every count. */
// codeql[cpp/commented-out-code]
/*@ requires offset >= 0 && limit >= -1; // @{
    assigns \nothing; // @{
    ensures \result == (limit == 0 ? 9223372036854775807 : offset); // @{
    ensures \forall integer n; 0 <= n <= 9223372036854775807 ==>
            (n > \result <==> n > offset && (limit == -1 || limit > 0)); // @{
*/
static inline int64_t
gql_exists_threshold(int64_t offset, int64_t limit)
{
	return limit == 0 ? INT64_MAX : offset;
}

/* Streaming form. Count accepted rows separately from skipped rows. */
// codeql[cpp/commented-out-code]
/*@ requires emitted >= 0 && limit >= -1; // @{
    assigns \nothing; // @{
    ensures \result <==> 0 <= limit <= emitted; // @{
*/
static inline bool
gql_page_full(int64_t emitted, int64_t limit)
{
	return limit >= 0 && emitted >= limit;
}

#endif
