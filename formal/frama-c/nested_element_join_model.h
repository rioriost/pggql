/* SPDX-License-Identifier: MIT */

/* Observe the four appends of one successful ordinary NODE correlation.
 * The format strings and both index arguments come from the real emitter.
 * Actual buffer allocation and PostgreSQL's interpretation are external. */
typedef struct WpNestedJoinSql
{
    int count;
    int argument[4];
} *WpNestedJoinSql;

static const char nested_join_witness[];
static const char nested_join_ambient[];
static const char nested_join_and[];
static const char nested_join_where[];
static const char nested_join_equality[];

/*@ requires \valid(sql);
    requires (sql->count == 0 && (fragment == &nested_join_and[0] ||
                                  fragment == &nested_join_where[0])) ||
             (sql->count == 2 && fragment == &nested_join_equality[0]);
    assigns sql->count,sql->argument[sql->count];
    ensures sql->count == \old(sql->count) + 1;
    ensures \old(sql->count) == 0 ==> (sql->argument[0] == 1 <==> fragment == &nested_join_and[0]);
*/
extern void wp_nested_join_append_text(WpNestedJoinSql sql, const char *fragment);

/*@ requires \valid(sql);
    requires (sql->count == 1 && format == &nested_join_witness[0]) ||
             (sql->count == 3 && format == &nested_join_ambient[0]);
    assigns sql->count,sql->argument[sql->count];
    ensures sql->count == \old(sql->count) + 1;
    ensures sql->argument[\old(sql->count)] == index;
*/
extern void wp_nested_join_append_index(WpNestedJoinSql sql, const char *format, int index);

/*@ requires \false;
    assigns \nothing;
*/
extern void wp_unused_packed_witness(WpNestedJoinSql sql, bool node, int index,
                                     int origin, const char *row);
/*@ requires \false;
    assigns \nothing;
*/
extern void wp_unused_packed_column(WpNestedJoinSql sql, const GqlPackedProgramSource *source,
                                    int index, GqlFixedField field, const char *name);
/*@ requires \false;
    assigns \nothing;
*/
extern void wp_unused_source_match(WpNestedJoinSql sql, const GqlBinding *binding,
                                   const GqlExpr *column, int index, bool witnesses,
                                   int origin, const GqlPackedProgramSource *source);

#define StringInfo WpNestedJoinSql
#define appendStringInfoString wp_nested_join_append_text
#define appendStringInfo wp_nested_join_append_index
#define same_graph wp_native_reference_same_graph
#define emit_packed_identity wp_unused_packed_witness
#define emit_packed_program_column wp_unused_packed_column
#define emit_source_element_match wp_unused_source_match
#include "../../src/query/nested_element_join.h"
#undef emit_source_element_match
#undef emit_packed_program_column
#undef emit_packed_identity
#undef same_graph
#undef appendStringInfo
#undef appendStringInfoString
#undef StringInfo
