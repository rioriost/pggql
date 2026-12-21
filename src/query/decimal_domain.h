/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DECIMAL_DOMAIN_H
#define PG_GQL_DECIMAL_DOMAIN_H

#include <stdbool.h>
#include <stdint.h>

#include "../record_layout.h"

/* Parse requests and validate the arguments of SQL-callable helpers
 * against the same decimal domain, even before narrowing to int32. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> (0 < precision && 0 <= scale <= 16383 && // @{
        scale <= precision <= 131072 + scale); // @{
    ensures \result ==> precision <= 147455; // @{
*/
static bool
valid_decimal_dimensions(int64_t precision, int64_t scale)
{
	return precision > 0 && scale >= 0 && scale <= GQL_MAX_EXACT_SCALE &&
		precision >= scale && precision - scale <= GQL_MAX_EXACT_INTEGER_DIGITS;
}

#endif
