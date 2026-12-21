/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_TABLE_ROW_TYPE_TEST_MODEL_H
#define PG_GQL_TABLE_ROW_TYPE_TEST_MODEL_H

/* Record the sequence for one successful table-row emission in place of
 * the StringInfo buffer. SQL literal spelling and row-test rendering are
 * observed separately in the production emitter's regression. */
enum
{
    WP_TABLE_ROW_START = 0,
    WP_TABLE_ROW_PREFIX,
    WP_TABLE_ROW_PREDICATE,
    WP_TABLE_ROW_FINISH
};
typedef struct WpTableRowEmission
{
    int stage;
    const char *input;
    uint32 mask;
    const List *limits;
    bool nullable;
    bool approximate;
    GqlValueType *declared;
    const GqlExpr *collection;
} *WpTableRowEmission;

/*@ requires \valid(sql) && sql->stage == WP_TABLE_ROW_START;
    requires \valid_read(format+(0..245)) && valid_read_string(value);
    assigns sql->stage;
    assigns sql->input \from value;
    ensures sql->stage == WP_TABLE_ROW_PREFIX && sql->input == value;
*/
extern void wp_table_row_prefix(WpTableRowEmission sql, const char *format, const char *value);
/*@ requires \valid(sql) && sql->stage == WP_TABLE_ROW_PREFIX;
    assigns sql->stage, sql->mask, sql->nullable, sql->approximate;
    assigns sql->limits \from limits;
    assigns sql->declared \from declared;
    assigns sql->collection \from collection;
    ensures sql->stage == WP_TABLE_ROW_PREDICATE;
    ensures sql->mask == mask && sql->limits == limits;
    ensures sql->nullable == nullable && sql->approximate == approximate;
    ensures sql->declared == declared && sql->collection == collection;
*/
extern void wp_table_row_predicate(WpTableRowEmission sql, uint32 mask, const List *limits,
                                   bool nullable, bool approximate, GqlValueType *declared,
                                   const GqlExpr *collection);
/*@ requires \valid(sql) && sql->stage == WP_TABLE_ROW_PREDICATE;
    requires \valid_read(suffix+(0..29));
    assigns sql->stage;
    ensures sql->stage == WP_TABLE_ROW_FINISH;
*/
extern void wp_table_row_suffix(WpTableRowEmission sql, const char *suffix);

#define StringInfo WpTableRowEmission
#define appendStringInfo wp_table_row_prefix
#define emit_json_type_test wp_table_row_predicate
#define appendStringInfoString wp_table_row_suffix
#include "../../src/query/table_row_type_test.h"
#undef appendStringInfoString
#undef emit_json_type_test
#undef appendStringInfo
#undef StringInfo

#endif /* PG_GQL_TABLE_ROW_TYPE_TEST_MODEL_H */
