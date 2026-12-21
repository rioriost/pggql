/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_EQUALITY_OPERAND_MODEL_H
#define PG_GQL_EQUALITY_OPERAND_MODEL_H

/* Observe the append operations for one successful operand. This view
 * substitutes a trace for StringInfo without exposing its storage. The
 * value renderer, buffer growth and the suffix bytes are external. */
enum
{
    WP_EQSQL_OPEN = 1,
    WP_EQSQL_EXPRESSION,
    WP_EQSQL_SUFFIX
};
typedef struct WpEqualityTrace
{
    int count;
    int steps[3];
    const GqlScalarExpr *expression;
    const GqlScalarSource *source;
    bool conditional;
} *WpEqualityTrace;

/*@ requires \valid(sql);
    requires 0 <= sql->count < 3 && byte == '(';
    assigns sql->count, sql->steps[sql->count];
    ensures sql->count == \old(sql->count) + 1;
    ensures sql->steps[\old(sql->count)] == WP_EQSQL_OPEN;
*/
extern void wp_eqsql_char(WpEqualityTrace sql, char byte);
/*@ requires \valid(sql);
    requires 0 <= sql->count < 3;
    assigns sql->count, sql->steps[sql->count], sql->conditional;
    assigns sql->expression \from expr;
    assigns sql->source \from source;
    ensures sql->count == \old(sql->count) + 1;
    ensures sql->steps[\old(sql->count)] == WP_EQSQL_EXPRESSION;
    ensures sql->expression == expr && sql->source == source &&
            sql->conditional == conditional;
*/
extern void wp_eqsql_value(WpEqualityTrace sql, const GqlScalarExpr *expr,
                           const GqlScalarSource *source, bool conditional);
/*@ requires \valid(sql);
    requires 0 <= sql->count < 3;
    requires \valid_read(suffix + (0..29));
    assigns sql->count, sql->steps[sql->count];
    ensures sql->count == \old(sql->count) + 1;
    ensures sql->steps[\old(sql->count)] == WP_EQSQL_SUFFIX;
*/
extern void wp_eqsql_string(WpEqualityTrace sql, const char *suffix);

#define StringInfo WpEqualityTrace
#define appendStringInfoChar wp_eqsql_char
#define appendStringInfoString wp_eqsql_string
#define emit_scalar_value wp_eqsql_value
#include "../../src/query/equality_operand.h"
#undef emit_scalar_value
#undef appendStringInfoString
#undef appendStringInfoChar
#undef StringInfo

#endif /* PG_GQL_EQUALITY_OPERAND_MODEL_H */
