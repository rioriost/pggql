/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RECORD_WIDTH_H
#define PG_GQL_RECORD_WIDTH_H

#include <stdbool.h>

/* §4.15.4, IL015. Internal records can be much wider than a SQL
 * projection. Count each shared field once, after name resolution. */
#define GQL_MAX_RECORD_FIELDS 524288

/* Check the resulting arity before appending a field or a whole
 * disjoint block, without relying on signed addition wrapping. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> current >= 0 && added >= 0 && // @{
            current + added <= GQL_MAX_RECORD_FIELDS; // @{
*/
static inline bool
gql_record_fields_fit(int current, int added)
{
	return current >= 0 && current <= GQL_MAX_RECORD_FIELDS &&
		added >= 0 && added <= GQL_MAX_RECORD_FIELDS - current;
}

#endif
