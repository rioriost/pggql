/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ZONED_DATETIME_COMPARISON_VIEW_MODEL_H
#define PG_GQL_ZONED_DATETIME_COMPARISON_VIEW_MODEL_H

/* One successful append to an existing buffer. The expected directive
 * has just one string operand. PostgreSQL interprets the SQL, including
 * its casts and NULL propagation, after the append. */
typedef struct WpZonedKeyEmission
{
    int calls;
    const char *expression;
} *WpZonedKeyEmission;

static const char wp_zoned_key_format[] =
    "pg_catalog.to_jsonb(pg_catalog.timezone('UTC', ("
    "%s #>> '{}')::pg_catalog.timestamptz))";

/*@ requires \valid(sql) && sql->calls == 0;
    requires valid_read_string(value);
    requires \valid_read(format + (0 .. sizeof(wp_zoned_key_format)-1));
    requires \forall integer i; 0 <= i < sizeof(wp_zoned_key_format) ==>
             format[i] == wp_zoned_key_format[i];
    assigns sql->calls;
    assigns sql->expression \from value;
    ensures sql->calls == 1 && sql->expression == value;
*/
extern void wp_append_zoned_key(WpZonedKeyEmission sql, const char *format, const char *value);

#define StringInfo WpZonedKeyEmission
/* Turn the production format literal into an initialized character array
 * for WP. Both forms have the same C character sequence. */
#define appendStringInfo(sql, format, value) wp_append_zoned_key((sql), (const char []) { format }, (value))
#include "../../src/query/zoned_datetime_comparison_view.h"
#undef appendStringInfo
#undef StringInfo

#endif /* PG_GQL_ZONED_DATETIME_COMPARISON_VIEW_MODEL_H */
