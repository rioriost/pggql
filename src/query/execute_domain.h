/* SPDX-License-Identifier: MIT */

/* Pure executor and support hook decisions. Include after query.h. */
#ifndef PG_GQL_EXECUTE_DOMAIN_H
#define PG_GQL_EXECUTE_DOMAIN_H

#include "page_order.h"

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> 48 <= c <= 57 || 65 <= c <= 90 || c == 95 || 97 <= c <= 122; // @{
*/
static inline bool
support_is_ident_char(unsigned char c)
{
	return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
		(c >= '0' && c <= '9') || c == '_';
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(stage); // @{
    requires 0 <= stage->ncolumns <= MaxTupleAttributeNumber; // @{
    requires 0 <= stage->nkeys <= MaxTupleAttributeNumber; // @{
    assigns \nothing; // @{
    ensures \result == stage->ncolumns + stage->nkeys + (stage->rank_matches ? 4 : 0) + // @{
        (stage->match_key ? 1 : 0) + (stage->match_filter ? 1 : 0) + // @{
        (stage->check_endpoints ? 1 : 0) + (stage->check_path_budget ? 1 : 0); // @{
    ensures stage->ncolumns + stage->nkeys <= \result <= stage->ncolumns + stage->nkeys + 8; // @{
*/
static inline int
insert_stage_natts(const GqlInsertStage *stage)
{
	return stage->ncolumns + stage->nkeys + stage->check_endpoints + stage->match_filter +
		stage->check_path_budget + stage->match_key + (stage->rank_matches ? 4 : 0);
}

typedef struct GqlResultPage
{
	GqlResultWindow window;
	Tuplestorestate *store;
	int			max_rows;
	int			rows;
	bool		request_semantics;
} GqlResultPage;

/* Raising a server exception is outside the local page contract. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(page); // @{
    assigns \nothing; // @{
    ensures rows <= page->max_rows; // @{
*/
static inline void
check_row_bound(int rows, const GqlResultPage *page)
{
	if (rows > page->max_rows)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL query exceeded max_rows (%d)", page->max_rows),
				 page->request_semantics ? gql_request_limit_detail() : 0,
				 errhint("Narrow the MATCH/WHERE clauses or explicitly raise the row bound.")));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(page) && page->rows >= 0 && page->window.limit >= -1; // @{
    assigns \nothing; // @{
    ensures \result <==> 0 <= page->window.limit <= page->rows; // @{
*/
static inline bool
result_page_full(const GqlResultPage *page)
{
	return gql_page_full(page->rows, page->window.limit);
}

/* §14.9. A full page consumes nothing. A skipped row consumes
 * one offset unit. Only an emitted row counts against max_rows. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(page); // @{
    requires 0 <= page->rows <= page->max_rows < 2147483647; // @{
    requires page->window.offset >= 0 && page->window.limit >= -1; // @{
    requires page->window.offset == 0 &&
             (page->window.limit == -1 || page->window.limit > page->rows) ==>
             page->rows < page->max_rows; // @{
    assigns page->window.offset, page->rows; // @{
    ensures \result <==> \old(page->window.offset) == 0 &&
             (page->window.limit == -1 || \old(page->rows) < page->window.limit); // @{
    ensures page->rows == \old(page->rows) + (\result ? 1 : 0); // @{
    ensures 0 <= page->rows <= page->max_rows; // @{
    ensures page->window.offset == \old(page->window.offset) -
             (\old(page->window.offset) > 0 &&
             (page->window.limit == -1 || \old(page->rows) < page->window.limit) ? 1 : 0); // @{
*/
static inline bool
accept_result_row(GqlResultPage *page)
{
	if (result_page_full(page))
		return false;
	if (page->window.offset > 0)
	{
		page->window.offset--;
		return false;
	}
	//@ assert page->rows < page->max_rows;
	check_row_bound(++page->rows, page);
	return true;
}

/* Reports an ERROR with the executor's program-limit SQLSTATE. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \false; // @{
*/
static inline void
path_state_limit_exceeded(int max_states)
{
	ereport(ERROR,
			(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
			 errmsg("GQL query exceeded max_states (%d)", max_states),
			 errhint("Use a more selective start predicate, a smaller hop bound or a larger state bound.")));
}

/* PostgreSQL's ERROR exits the query when a state would exceed the bound. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(states) && 0 <= *states <= max_states < 2147483647; // @{
    assigns *states; // @{
    ensures \old(*states) < max_states; // @{
    ensures *states == \old(*states) + 1 && *states <= max_states; // @{
*/
static inline void
check_path_state_bound(int *states, int max_states)
{
	if ((*states)++ == max_states)
		path_state_limit_exceeded(max_states);
}

/* Text and label sequences have explicit binary collation. Other
 * projections inherit the carrier's server collation. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures expr->type == TEXTOID || expr->kind == GQL_EXPR_LABELS ==>
            \result == C_COLLATION_OID; // @{
    ensures expr->type != TEXTOID && expr->kind != GQL_EXPR_LABELS ==>
            \result == wp_type_collation(expr->type); // @{
*/
static inline Oid
projection_collation(const GqlExpr *expr)
{
	return expr->type == TEXTOID || expr->kind == GQL_EXPR_LABELS ?
		C_COLLATION_OID : get_typcollation(expr->type);
}

#endif
