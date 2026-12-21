/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_COMPLETED_EXISTS_COUNT_H
#define PG_GQL_COMPLETED_EXISTS_COUNT_H

/* COUNT(*) uses the completed row population, including a row with NULL
 * fields. PostgreSQL evaluates the count and the threshold comparison. */
static const char completed_exists_count_sql[] =
	"((WITH nested_result AS MATERIALIZED (%s)"
	" SELECT pg_catalog.count(*) FROM nested_result) OPERATOR(pg_catalog.>) $%d)";

/* The ordinary ambient caller already reserved its threshold in the
 * enclosing plan's argument array. Observe only the resulting SQL
 * formatting, after the child plan has been completed. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(plan) && \valid_read(&plan->sql); // @{
    requires \valid_read(&plan->argument_plan) && plan->argument_plan != \null; // @{
    requires \valid_read(&plan->argument_plan->nargs); // @{
    requires 1 <= threshold <= plan->argument_plan->nargs; // @{
    requires valid_read_string(plan->sql); // @{
    assigns \result \from plan,plan->sql,threshold,{ *p | char *p; \valid_read(p) }; // @{
    ensures \result == wp_completed_count_text(plan->sql,threshold); // @{
*/
static const char *
format_completed_exists_count(const GqlQueryPlan *plan, int threshold)
{
	return psprintf(completed_exists_count_sql, plan->sql, threshold);
}

#endif /* PG_GQL_COMPLETED_EXISTS_COUNT_H */
