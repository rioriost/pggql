/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_EXACT_SCALAR_H
#define PG_GQL_EXACT_SCALAR_H

#include <stdbool.h>
#include <stddef.h>

#include "record_layout.h"

/* The exact scalar payload is ASCII without a terminator. The contract
 * specifies wire bytes independently of the C character literals. */

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> 48 <= c <= 57; // @{
*/
static bool
exact_scalar_digit(char c)
{
	return c >= '0' && c <= '9';
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. size - 1)); // @{
    requires pos <= size; // @{
    assigns \nothing; // @{
    ensures \old(pos) <= \result <= size; // @{
    ensures \forall integer i; \old(pos) <= i < \result ==> 48 <= data[i] <= 57; // @{
    ensures \result < size ==> !(48 <= data[\result] <= 57); // @{
    ensures \forall integer k; \old(pos) <= k <= size &&
              (\forall integer i; \old(pos) <= i < k ==> 48 <= data[i] <= 57) &&
              (k == size || !(48 <= data[k] <= 57)) ==> \result == k; // @{
*/
static size_t
exact_digit_end(const char *data, size_t size, size_t pos)
{
	// codeql[cpp/commented-out-code]
	/*@ loop invariant \at(pos, Pre) <= pos <= size; // @{
	    loop invariant \forall integer i; \at(pos, Pre) <= i < pos ==> 48 <= data[i] <= 57; // @{
	    loop assigns pos; // @{
	    loop variant size - pos; // @{
	*/
	while (pos < size && exact_scalar_digit(data[pos]))
		pos++;
	return pos;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. size - 1)); // @{
    assigns \nothing; // @{
    ensures \result ==> 1 <= size <= 147457; // @{
    ensures \result ==> \let start = data[0] == 45 ? 1 : 0; // @{
            start < size && 48 <= data[start] <= 57; // @{
    ensures \result ==> \let start = data[0] == 45 ? 1 : 0; // @{
            (\forall integer i; start <= i < size ==>
                 48 <= data[i] <= 57 || data[i] == 46); // @{
    ensures \result ==> \let start = data[0] == 45 ? 1 : 0; // @{
            data[start] == 48 && start + 1 < size ==> data[start + 1] == 46; // @{
    ensures \result ==> \let start = data[0] == 45 ? 1 : 0; // @{
            (\forall integer k; start <= k < size && data[k] == 46 ==>
              1 <= k - start <= 131072 && 1 <= size - k - 1 <= 16383); // @{
    ensures \result ==> (\forall integer k, j; 0 <= k < j < size && data[k] == 46 ==> data[j] != 46); // @{
    ensures \result ==> \let start = data[0] == 45 ? 1 : 0; // @{
            (\forall integer i; start <= i < size ==> data[i] != 46) ==> size - start <= 131072; // @{
    ensures size > 0 ==> \let start = data[0] == 45 ? 1 : 0; // @{
            (\forall integer k; 1 <= k - start <= 131072 && k <= size &&
             (data[start] != 48 || k == start + 1) &&
             (\forall integer i; start <= i < k ==> 48 <= data[i] <= 57) &&
             (k == size ||
               (data[k] == 46 && 1 <= size - k - 1 <= 16383 &&
                (\forall integer j; k + 1 <= j < size ==> 48 <= data[j] <= 57))) ==> \result); // @{
*/
static bool
valid_exact_scalar(const char *data, size_t size)
{
	/* The unconstrained PostgreSQL numeric bounds, in decimal digits. */
	const size_t max_integer = GQL_MAX_EXACT_INTEGER_DIGITS;
	const size_t max_scale = GQL_MAX_EXACT_SCALE;
	size_t		start;
	size_t		end;

	if (size == 0 || size > max_integer + max_scale + 2)
		return false;
	start = data[0] == '-' ? 1 : 0;
	end = exact_digit_end(data, size, start);
	if (end == start || end - start > max_integer ||
		(data[start] == '0' && end - start != 1))
		return false;
	if (end == size)
		return true;
	if (data[end] != '.' || end + 1 == size || size - end - 1 > max_scale)
		return false;
	return exact_digit_end(data, size, end + 1) == size;
}

#endif
