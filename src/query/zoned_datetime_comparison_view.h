/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ZONED_DATETIME_COMPARISON_VIEW_H
#define PG_GQL_ZONED_DATETIME_COMPARISON_VIEW_H

/* Keep the original displacement in public JSON. Use the UTC
 * spelling only in the comparison value. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(sql) && sql->calls == 0; // @{
    requires valid_read_string(value); // @{
    assigns sql->calls; // @{
    assigns sql->expression \from value; // @{
    ensures sql->calls == 1 && sql->expression == value; // @{
*/
static void
emit_zoned_datetime_comparison_view(StringInfo sql, const char *value)
{
	appendStringInfo(sql, "pg_catalog.to_jsonb(pg_catalog.timezone('UTC', "
						 "(%s #>> '{}')::pg_catalog.timestamptz))", value);
}

#endif /* PG_GQL_ZONED_DATETIME_COMPARISON_VIEW_H */
