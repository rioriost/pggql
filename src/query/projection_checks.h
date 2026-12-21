/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PROJECTION_CHECKS_H
#define PG_GQL_PROJECTION_CHECKS_H

/* Working types and projection policies shared by physical query plans. */

/* §14.3 SR 3–5, §14.9 SR 4–5. Even a fused sequence of ORDER BY
 * statements preserves both incoming types and the preferred columns.
 * Ordering belongs to the table value. No statement mutates its input. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(page); // @{
    requires 0 <= index < page->statements && page->result != \null ==> \valid_read(input); // @{
    assigns \nothing; // @{
    ensures \result.result == (0 <= index < page->statements ? page->result : (GqlValueType *) \null); // @{
    ensures \result.result == \null ==>
            \result.input.record == \null && \result.input.table == \null &&
            !\result.input.ordered && !\result.input.has_preference && \result.input.preferred == \null &&
            \result.output == \result.input; // @{
    ensures \result.result != \null ==>
            \result.input == { *input \with .ordered = (bool) (index > 0 || input->ordered) }; // @{
    ensures \result.result != \null ==> \result.output == { *input \with .ordered = (bool) 1 }; // @{
*/
GqlStatementTypes
gql_page_site(const GqlWorkingTypes *input, const GqlPageClause *page, int index)
{
	GqlStatementTypes site = {0};

	site.result = gql_page_result_at(page, index);
	if (!site.result)
		return site;
	site.input = *input;
	if (index > 0)
		site.input.ordered = true;
	site.output = site.input;
	site.output.ordered = true;
	return site;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(page); // @{
    requires page->order_by != \null ==> type_count(page->order_by) > 0 &&
             \valid_read(first_order_key(page->order_by)); // @{
    requires page->offset != \null ==> \valid_read(page->offset); // @{
    requires page->limit != \null ==> \valid_read(page->limit); // @{
    assigns \result \from page, *page, *page->offset, *page->limit,
            { first_order_key(m)->sites | List *m; m == page->order_by && m != \null }; // @{
    ensures page->order_by != \null ==> \result == first_order_key(page->order_by)->sites; // @{
    ensures page->order_by == \null && page->offset != \null ==> \result == page->offset->sites; // @{
    ensures page->order_by == \null && page->offset == \null && page->limit != \null ==>
            \result == page->limit->sites; // @{
    ensures page->order_by == \null && page->offset == \null && page->limit == \null ==> \result == \null; // @{
*/
static const GqlPageSites *
page_sites(const GqlPageClause *page)
{
	if (page->order_by)
		return ((const GqlOrderKey *) linitial(page->order_by))->sites;
	if (page->offset)
		return page->offset->sites;
	return page->limit ? page->limit->sites : NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires 0 <= expr->group_levels && expr->group_levels + expr->nested_edge_group <= 2147483647; // @{
    assigns \nothing; // @{
    ensures expr->group_levels + expr->nested_edge_group == 0 ==> \result == type; // @{
    ensures expr->group_levels + expr->nested_edge_group == 1 ==> \result == array_oid(type); // @{
    ensures expr->group_levels + expr->nested_edge_group > 1 ==> \result == array_oid(JSONBOID); // @{
*/
static Oid
aggregate_result_type(const GqlExpr *expr, Oid type)
{
	int			levels = expr->group_levels + expr->nested_edge_group;

	return levels == 0 ? type : get_array_type(levels == 1 ? type : JSONBOID);
}

#define GQL_UNKNOWN_EXACT_SCALE (GQL_MAX_EXACT_SCALE + 1)

typedef struct GqlExactScale
{
	int			value;
	char	   *sql;		/* If set, a per-occurrence scale instead of value. */
} GqlExactScale;

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures scale.sql == \null; // @{
    ensures \result == (scale.value == GQL_UNKNOWN_EXACT_SCALE ? -1 : scale.value); // @{
*/
static int
static_exact_scale(GqlExactScale scale)
{
	if (scale.sql != NULL)
		elog(ERROR, "GQL occurrence-dependent exact scale requires SQL evaluation");
	return scale.value == GQL_UNKNOWN_EXACT_SCALE ? -1 : scale.value;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> type == 0 || type == BOOLOID || type == TEXTOID ||
            type == INT4OID || type == INT8OID || type == FLOAT8OID || type == NUMERICOID; // @{
*/
static bool
program_conditional_result_type(Oid type)
{
	return !OidIsValid(type) || type == BOOLOID || type == TEXTOID || supported_numeric_type(type);
}

/* A terminal NULLIF can return the same closed scalar choice as
 * an intermediate column. Preserve its left tag through comparison
 * and use the ordinary request adapter for a JSONB declaration.
 * Both branches of a set operation need their own declared type
 * before §14.2 checks the column pair. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(expr); // @{
    requires expr->kind == GQL_EXPR_COMPOUND && expr->compound != \null ==> \valid_read(expr->compound); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->type == JSONBOID && expr->kind == GQL_EXPR_COMPOUND &&
            expr->compound != \null && (expr->frame_projection ||
            (expr->compound->kind == GQL_SCALAR_NULLIF && expr->compound->request_semantics &&
             query->exists_depth == 0 && query->ambient_query == \null &&
             query->table_marker == \null && query->mutation == GQL_MUTATION_NONE)); // @{
*/
static bool
needs_choice_frame(const GqlQuery *query, const GqlExpr *expr)
{
	if (expr->type != JSONBOID || expr->kind != GQL_EXPR_COMPOUND || !expr->compound)
		return false;
	return expr->frame_projection ||
		(expr->compound->kind == GQL_SCALAR_NULLIF && expr->compound->request_semantics &&
		 !query->exists_depth && !query->ambient_query &&
		 !query->table_marker && query->mutation == GQL_MUTATION_NONE);
}

/* Internal datetime columns retain the spelling produced by
 * _temporal_value. A native timestamptz retains only the instant. */
// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    requires expr != \null && expr->zoned_frame && expr->type == TIMESTAMPTZOID &&
             expr->kind == GQL_EXPR_COMPOUND ==> \valid_read(expr->compound); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && expr->zoned_frame && expr->type == TIMESTAMPTZOID &&
            (expr->kind == GQL_EXPR_SOURCE_COLUMN ||
             (expr->kind == GQL_EXPR_COMPOUND && expr->compound->request_semantics &&
              expr->compound->assignment_test == \null && expr->scalar_program == \null &&
              expr->wide_result_sql == \null)); // @{
*/
static bool
zoned_input_column(const GqlExpr *expr)
{
	return expr && expr->zoned_frame && expr->type == TIMESTAMPTZOID &&
		(expr->kind == GQL_EXPR_SOURCE_COLUMN ||
		 (expr->kind == GQL_EXPR_COMPOUND && expr->compound->request_semantics &&
		  !expr->compound->assignment_test && !expr->scalar_program && !expr->wide_result_sql));
}

/* Already materialized exact columns have no deferred evaluation
 * and no runtime type conversion that can fail on a non-null value. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_SCALAR_REFERENCE && expr->reference != \null ==> \valid_read(expr->reference); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_SCALAR_REFERENCE && expr->reference != \null &&
            expr->reference->kind == GQL_EXPR_SOURCE_COLUMN && (expr->reference->type == INT4OID ||
            expr->reference->type == INT8OID || expr->reference->type == NUMERICOID); // @{
*/
static bool
projected_exact_column(const GqlScalarExpr *expr)
{
	const GqlExpr *ref = expr->reference;

	return expr->kind == GQL_SCALAR_REFERENCE && ref && ref->kind == GQL_EXPR_SOURCE_COLUMN &&
		(ref->type == INT4OID || ref->type == INT8OID || ref->type == NUMERICOID);
}

// codeql[cpp/commented-out-code]
/*@ predicate uses_element_graph{L}(GqlExpr *e) =
      e != \null && e->element_graph != \null && e->kind != GQL_EXPR_ELEMENT_REFERENCE; // @{
    predicate uses_path_graph{L}(GqlExpr *e) =
      e != \null && !uses_element_graph(e) &&
      GQL_EXPR_PATH_VALUE <= e->kind <= GQL_EXPR_PATH_EDGES && e->path != \null; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    requires uses_path_graph(expr) ==> \valid_read(expr->path); // @{
    assigns \result \from expr, *expr,
            { e->path->graph | GqlExpr *e; e == expr && uses_path_graph(e) }; // @{
    ensures uses_element_graph(expr) ==> \result == expr->element_graph; // @{
    ensures uses_path_graph(expr) ==> \result == expr->path->graph; // @{
    ensures !uses_element_graph(expr) && !uses_path_graph(expr) ==> \result == \null; // @{
*/
static const GqlGraphRef *
image_graph(const GqlExpr *expr)
{
	if (expr != NULL && expr->element_graph != NULL && expr->kind != GQL_EXPR_ELEMENT_REFERENCE)
		return expr->element_graph;
	if (expr != NULL && gql_is_path_projection(expr) && expr->path != NULL)
		return expr->path->graph;
	return NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    requires uses_element_graph(expr) ==> \valid_read(expr->element_graph); // @{
    requires uses_path_graph(expr) ==> \valid_read(expr->path) &&
             (expr->path->graph != \null ==> \valid_read(expr->path->graph)); // @{
    assigns \nothing; // @{
    ensures \result <==> (uses_element_graph(expr) && expr->element_graph->typed_properties) ||
            (uses_path_graph(expr) && expr->path->graph != \null && expr->path->graph->typed_properties); // @{
*/
static bool
typed_image(const GqlExpr *expr)
{
	const GqlGraphRef *graph = image_graph(expr);

	return graph != NULL && graph->typed_properties;
}

// codeql[cpp/commented-out-code]
/*@ predicate aggregate_item{L}(GqlExpr *e) =
      e->kind == GQL_EXPR_AGGREGATE || e->unit_scalar || e->has_horizontal_aggregate; // @{
*/

/* Check the RETURN items, not the physical grouping strategy. A unit
 * aggregate can be lowered to a scalar before working types are built. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \forall integer i; 0 <= i < type_count(query->projections) ==>
             \valid_read(projection_at(query->projections,i)); // @{
    assigns \nothing; // @{
    ensures \result <==> (\exists integer i; 0 <= i < type_count(query->projections) &&
            aggregate_item(projection_at(query->projections,i))); // @{
*/
static bool
has_return_aggregate(const GqlQuery *query)
{
	int			n = list_length(query->projections);

	/*@ loop invariant 0 <= i <= type_count(query->projections);
	    loop invariant \forall integer j; 0 <= j < i ==> !aggregate_item(projection_at(query->projections,j));
	    loop assigns i;
	    loop variant type_count(query->projections) - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlExpr *expr = list_nth(query->projections, i);

		if (expr->kind == GQL_EXPR_AGGREGATE || expr->unit_scalar || expr->has_horizontal_aggregate)
			return true;
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ predicate scalar_count_input{L}(GqlQuery *query) =
            !query->distinct && query->match_mode != GQL_MATCH_DIFFERENT_EDGES &&
            (query->grouping == GQL_GROUP_IMPLICIT ||
             (query->grouping == GQL_GROUP_EXPLICIT && query->group_by == \null)) &&
            type_count(query->projections) == 1 &&
            query->input_page.order_by == \null && query->input_page.offset == \null && query->input_page.limit == \null &&
            query->result_page.order_by == \null && query->result_page.offset == \null && query->result_page.limit == \null; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires !query->quantified && query->mutation == GQL_MUTATION_NONE; // @{
    requires type_count(query->projections) == 1 ==> \valid_read(projection_at(query->projections,0)); // @{
    assigns \nothing; // @{
    ensures !scalar_count_input(query) ==> !\result; // @{
    ensures scalar_count_input(query) ==> (\result <==>
            projection_at(query->projections,0)->kind == GQL_EXPR_AGGREGATE &&
            !projection_at(query->projections,0)->horizontal &&
            projection_at(query->projections,0)->aggregate == GQL_AGG_COUNT &&
            projection_at(query->projections,0)->operand == \null && !projection_at(query->projections,0)->distinct); // @{
*/
static bool
fixed_scalar_count(const GqlQuery *query)
{
	const GqlExpr *expr;

	Assert(!query->quantified && query->mutation == GQL_MUTATION_NONE);
	if (query->distinct ||
		query->match_mode == GQL_MATCH_DIFFERENT_EDGES ||
		(query->grouping != GQL_GROUP_IMPLICIT &&
		 !(query->grouping == GQL_GROUP_EXPLICIT && query->group_by == NIL)) ||
		list_length(query->projections) != 1 ||
		gql_has_page(&query->input_page) || gql_has_page(&query->result_page))
		return false;
	//@ assert scalar_count_input(query);
	expr = list_nth(query->projections, 0);
	return gql_is_vertical_aggregate(expr) && expr->aggregate == GQL_AGG_COUNT &&
		expr->operand == NULL && !expr->distinct;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(labels); // @{
    assigns \nothing; // @{
    ensures \result == (labels->expr != \null ? 1 : type_count(labels->names)); // @{
    ensures \result >= 0; // @{
*/
static int
exists_label_value_count(const GqlLabelFilter *labels)
{
	return labels->expr != NULL ? 1 : list_length(labels->names);
}

// codeql[cpp/commented-out-code]
/*@ requires model != \null ==> \valid_read(labels) && \valid_read(model); // @{
    assigns \nothing; // @{
    ensures \result <==> model == \null || (labels->expr != \null && model->expr != \null) ||
            (labels->expr == \null && model->expr == \null && type_count(labels->names) == type_count(model->names)); // @{
*/
static bool
label_probe_slot(const GqlLabelFilter *labels, const GqlLabelFilter *model)
{
	return model == NULL ||
		((labels->expr == NULL) == (model->expr == NULL) &&
		 exists_label_value_count(labels) == exists_label_value_count(model));
}

// codeql[cpp/commented-out-code]
/*@ logic integer fixed_path_limit{L}(GqlPattern *p) =
      (p->selector == GQL_SELECT_COUNTED_GROUPS || p->selector == GQL_SELECT_COUNTED_SHORTEST ||
       p->selector == GQL_SELECT_ANY_PATHS) && p->selector_count == 0 ? 0 :
      p->nedges == 0 ? -1 : p->selector == GQL_SELECT_ANY_SHORTEST ? 1 :
      (p->selector == GQL_SELECT_COUNTED_SHORTEST || p->selector == GQL_SELECT_ANY_PATHS) ?
        p->selector_count : -1; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(pattern); // @{
    assigns \nothing; // @{
    ensures \result == fixed_path_limit(pattern); // @{
*/
static int64
fixed_selector_limit(const GqlPattern *pattern)
{
	int64		limit = gql_selector_path_limit(pattern->selector, pattern->selector_count);

	if (limit == 0 || (pattern->selector == GQL_SELECT_COUNTED_GROUPS && pattern->selector_count == 0))
		return 0;
	/* All fixed candidates have one length, and a node-only pair has one match. */
	return pattern->nedges == 0 ? -1 : limit;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires !query->quantified ==> \valid_read(query->patterns+(0..query->npatterns-1)); // @{
    requires query->npatterns >= 0; // @{
    assigns \nothing; // @{
    ensures \result <==> !query->quantified &&
            (\exists integer i; 0 <= i < query->npatterns && fixed_path_limit(&query->patterns[i]) >= 0); // @{
*/
static bool
fixed_has_path_ranking(const GqlQuery *query)
{
	if (!query->quantified)
		/*@ loop invariant 0 <= i <= query->npatterns;
		    loop invariant \forall integer j; 0 <= j < i ==> fixed_path_limit(&query->patterns[j]) < 0;
		    loop assigns i;
		    loop variant query->npatterns - i;
		*/
		for (int i = 0; i < query->npatterns; i++)
			if (fixed_selector_limit(&query->patterns[i]) >= 0)
				return true;
	return false;
}

#endif
