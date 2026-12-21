/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_INSTANT_KEY_MODEL_H
#define PG_GQL_INSTANT_KEY_MODEL_H

/* Observe one successful emission of a known time or timestamp key. The
 * outer JSON prefix, EPOCH prefix and native operand are plain appends.
 * The JSON operand template is checked through the terminating NUL.
 * PostgreSQL resolves qualified type names and executes the emitted SQL. */
enum
{
	WP_INSTANT_TEXT = 1,
	WP_INSTANT_JSON,
	WP_INSTANT_CLOSE
};
typedef struct WpInstantKeyTrace
{
	int count;
	int operation[5];
	const char *fragment[5];
	const char *cast_name;
} *WpInstantKeyTrace;

static const char wp_instant_json_format[] =
	"(%s OPERATOR(pg_catalog.#>>) '{}')::%s";

/*@ axiomatic InstantKeyTypeName {
      logic char *wp_instant_type_name(integer type);
    }
    logic integer wp_instant_key_length(integer type) = type == TIMETZOID ? 3 : 1;
    logic integer wp_instant_value_slot(integer type) = type == TIMETZOID ? 1 : 0;
    predicate wp_has_instant_key{L}(WpInstantKeyTrace sql, integer start, integer type,
                                    char *input, boolean json) =
      (\let value_slot = start + wp_instant_value_slot(type);
          sql->fragment[value_slot] == input &&
          (json ? sql->operation[value_slot] == WP_INSTANT_JSON &&
                  sql->cast_name == wp_instant_type_name(type)
                : sql->operation[value_slot] == WP_INSTANT_TEXT)) &&
      (type == TIMETZOID ==> sql->operation[start] == WP_INSTANT_TEXT &&
                           sql->operation[start+2] == WP_INSTANT_CLOSE);
*/

/*@ requires type == TIMETZOID || type == TIMESTAMPTZOID;
    assigns \result \from type;
    ensures \result == wp_instant_type_name(type);
*/
extern char *wp_resolve_instant_type(Oid type);

/*@ requires \valid(sql) && 0 <= sql->count < 5 && fragment != \null;
    assigns sql->count, sql->operation[sql->count];
    assigns sql->fragment[sql->count] \from fragment;
    ensures sql->count == \old(sql->count) + 1;
    ensures sql->operation[\old(sql->count)] == WP_INSTANT_TEXT;
    ensures sql->fragment[\old(sql->count)] == fragment;
*/
extern void wp_append_instant_text(WpInstantKeyTrace sql,const char *fragment);

/*@ requires \valid(sql) && 0 <= sql->count < 5;
    requires valid_read_string(input);
    requires \valid_read(format + (0 .. sizeof(wp_instant_json_format)-1));
    requires \forall integer i; 0 <= i < 13 ==> format[i] == wp_instant_json_format[i];
    requires \forall integer i; 13 <= i < 26 ==> format[i] == wp_instant_json_format[i];
    requires \forall integer i; 26 <= i < sizeof(wp_instant_json_format) ==>
             format[i] == wp_instant_json_format[i];
    assigns sql->count, sql->operation[sql->count];
    assigns sql->fragment[sql->count] \from input;
    assigns sql->cast_name \from cast_name;
    ensures sql->count == \old(sql->count) + 1;
    ensures sql->operation[\old(sql->count)] == WP_INSTANT_JSON;
    ensures sql->fragment[\old(sql->count)] == input && sql->cast_name == cast_name;
*/
extern void wp_append_instant_json(WpInstantKeyTrace sql,const char *format,
                                   const char *input,const char *cast_name);

/*@ requires \valid(sql) && 0 <= sql->count < 5 && close == ')';
    assigns sql->count, sql->operation[sql->count];
    ensures sql->count == \old(sql->count) + 1;
    ensures sql->operation[\old(sql->count)] == WP_INSTANT_CLOSE;
*/
extern void wp_append_instant_close(WpInstantKeyTrace sql,char close);

#define StringInfo WpInstantKeyTrace
#define appendStringInfoString wp_append_instant_text
/* Keep the production format's C character sequence in an initialized WP array. */
#define appendStringInfo(sql, format, input, name) \
	wp_append_instant_json((sql), (const char []) { format }, (input), (name))
#define appendStringInfoChar wp_append_instant_close
#define format_type_be_qualified wp_resolve_instant_type
#include "../../src/query/instant_key.h"
#undef format_type_be_qualified
#undef appendStringInfoChar
#undef appendStringInfo
#undef appendStringInfoString
#undef StringInfo

#endif /* PG_GQL_INSTANT_KEY_MODEL_H */
