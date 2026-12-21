/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_FOR_TABLE_POSITION_MODEL_H
#define PG_GQL_FOR_TABLE_POSITION_MODEL_H

/* Observe one successful append. Match the literal's byte width through
 * sizeof; its spelling and PostgreSQL ordinality semantics are checked
 * separately in the production emitter's regression. */
enum
{
    WP_FOR_ORDINAL_BYTES = 15,
    WP_FOR_OFFSET_BYTES = 19
};
typedef struct WpForPositionEmission
{
    int appends;
    size_t suffix_bytes;
} *WpForPositionEmission;

/*@ requires \valid(sql) && sql->appends == 0;
    requires \valid_read(fragment + (0..bytes));
    assigns sql->appends, sql->suffix_bytes;
    ensures sql->appends == 1 && sql->suffix_bytes == bytes;
*/
extern void wp_append_for_position(WpForPositionEmission sql, const char *fragment, size_t bytes);

#define StringInfo WpForPositionEmission
#define appendStringInfoString(sql, fragment) wp_append_for_position(sql, fragment, sizeof(fragment) - 1)
#include "../../src/query/for_table_position.h"
#undef appendStringInfoString
#undef StringInfo

#endif /* PG_GQL_FOR_TABLE_POSITION_MODEL_H */
