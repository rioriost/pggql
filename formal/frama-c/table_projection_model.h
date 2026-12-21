/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_TABLE_PROJECTION_MODEL_H
#define PG_GQL_TABLE_PROJECTION_MODEL_H

#include <limits.h>

/* This view records the iterator's position within a normally generated
 * TABLE frame. The matching marker precedes one string element; both are
 * within the current array. The real iterator advances without changing
 * the current array in this case. JSONB's internal representation and the
 * final writer are outside this local model. */
typedef enum JsonbIteratorToken
{
    WJB_DONE = 0,
    WJB_ELEM,
    WJB_END_ARRAY
} JsonbIteratorToken;
enum { WP_PROJECTION_STRING = 1 };
typedef struct JsonbIterator
{
    int position;
} JsonbIterator;
typedef struct WpProjectionValue
{
    int type;
    struct
    {
        struct { int len; char *val; } string;
    } val;
} WpProjectionValue;

/*@ requires \valid(it) && \valid(*it) && \valid(next) && \separated(it,*it,next);
    requires !skip_nested && 0 <= (*it)->position < INT_MAX;
    assigns (*it)->position, next->type;
    ensures *it == \old(*it) && (*it)->position == \old((*it)->position) + 1;
    ensures \result == WJB_ELEM && next->type == WP_PROJECTION_STRING;
*/
extern JsonbIteratorToken wp_table_projection_next(JsonbIterator **it, WpProjectionValue *next,
                                                  bool skip_nested);
/* Reuse the equality predicate and byte-slice contract of wp_compare_bytes.
 * Scope the external call to this model's reachable branches. */
/*@ requires \valid_read(a+(0..n-1)) && \valid_read(b+(0..n-1));
    assigns \result \from n,a[0..n-1],b[0..n-1];
    ensures (\result == 0) <==> equal_bytes(a,b,n);
*/
extern int wp_table_projection_compare(const char *a, const char *b, size_t n);

#define jbvString WP_PROJECTION_STRING
#define JsonbValue WpProjectionValue
#define JsonbIteratorNext wp_table_projection_next
#define memcmp wp_table_projection_compare
#define elog(...) wp_record_error()
#include "../../src/query/table_projection_metadata.h"
#undef elog
#undef memcmp
#undef JsonbIteratorNext
#undef JsonbValue
#undef jbvString

#endif /* PG_GQL_TABLE_PROJECTION_MODEL_H */
