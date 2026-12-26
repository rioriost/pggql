/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ITEM_SITES_H
#define PG_GQL_ITEM_SITES_H

#include "query.h"

/* §14.9 SR 4–5. Each present clause receives the original input,
 * including OFFSET and LIMIT following ORDER BY. Only the table
 * value, not the declared type, changes during the statement. */
typedef struct GqlPageInputs
{
	const GqlWorkingTypes *order_by;
	const GqlWorkingTypes *offset;
	const GqlWorkingTypes *limit;
} GqlPageInputs;

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(site) && \valid_read(page); // @{
    assigns \nothing; // @{
    ensures \result.order_by == (site->result != \null && page->order_by != \null ? &site->input : (GqlWorkingTypes *)\null); // @{
    ensures \result.offset == (site->result != \null && page->offset != \null ? &site->input : (GqlWorkingTypes *)\null); // @{
    ensures \result.limit == (site->result != \null && page->limit != \null ? &site->input : (GqlWorkingTypes *)\null); // @{
*/
static inline GqlPageInputs
gql_page_inputs(const GqlStatementTypes *site, const GqlPageClause *page)
{
	GqlPageInputs inputs = {0};

	if (site->result)
	{
		if (page->order_by)
			inputs.order_by = &site->input;
		if (page->offset)
			inputs.offset = &site->input;
		if (page->limit)
			inputs.limit = &site->input;
	}
	return inputs;
}

/* §§16.16–19. All operands share an immutable heading. Each present
 * clause returns that table type. The statement itself returns no value.
 * A sort key has a separate amended record and a material unit table. */
typedef struct GqlPageSites
{
	GqlWorkingTypes input;
	GqlWorkingTypes key;
	const GqlValueType *order_result;
	const GqlValueType *offset_result;
	const GqlValueType *limit_result;
} GqlPageSites;

extern GqlPageSites gql_match_page_sites(const GqlQuery *query, const GqlMatchClause *clause,
										  const GqlPageClause *target);

/* §14.11 SR 10 b), GR 3 b), §20.9 GR 5 b). An ungrouped item
 * has separate declaration, evaluation and operand contexts. Share
 * immutable descriptors without storing a copy per projected column.
 * Grouped items and YIELD do not have these unit contexts. */
typedef struct GqlReturnItemSites
{
	const GqlWorkingTypes *declared;
	const GqlWorkingTypes *row;
	const GqlWorkingTypes *operand;
} GqlReturnItemSites;

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sites); // @{
    requires sites->return_row.record != \null ==> \valid_read(item); // @{
    assigns \nothing; // @{
    ensures sites->return_row.record == \null ==> \result.declared == \null &&
            \result.row == \null && \result.operand == \null; // @{
    ensures sites->return_row.record != \null ==> \result.declared == &sites->projection.input &&
            \result.row == &sites->return_row &&
            \result.operand == ((item->kind == GQL_EXPR_AGGREGATE && !item->horizontal && item->operand != \null) ||
                                item->unit_scalar ? &sites->aggregate_row : &sites->return_row); // @{
*/
static inline GqlReturnItemSites
gql_ungrouped_item(const GqlQuerySites *sites, const GqlExpr *item)
{
	GqlReturnItemSites result = {0};

	if (sites->return_row.record)
	{
		result.declared = &sites->projection.input;
		result.row = &sites->return_row;
		result.operand = ((gql_is_vertical_aggregate(item) && item->operand) || item->unit_scalar) ?
			&sites->aggregate_row : result.row;
	}
	return result;
}

#endif
