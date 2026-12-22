/* SPDX-License-Identifier: MIT */

/* Stateless planning decisions. Include after query.h. */
#ifndef PG_GQL_PLAN_DOMAIN_H
#define PG_GQL_PLAN_DOMAIN_H

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(graph); // @{
    requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> graph->auth_role != 0 && graph->reference_graph != 0 && // @{
            query->mutation != GQL_MUTATION_NONE && !query->optional_match && !query->optional_chain; // @{
*/
static inline bool
supports_typed_write(const GqlQuery *query, const GqlGraphRef *graph)
{
	return OidIsValid(graph->auth_role) && OidIsValid(graph->reference_graph) &&
		query->mutation != GQL_MUTATION_NONE && !query->optional_match && !query->optional_chain;
}

/* Typed walks use the segmented matcher even for a single quantified
 * term. This keeps group boundaries, selectors and inline filters on the
 * same code path as composed walks and avoids JSONB-only fast paths. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \valid_read(pattern); // @{
    assigns \nothing; // @{
    ensures \result <==> query->quantified && query->mutation == GQL_MUTATION_NONE && // @{
            !pattern->alternatives; // @{
*/
static inline bool
supports_typed_group_read(const GqlQuery *query, const GqlPattern *pattern)
{
	return query->quantified && query->mutation == GQL_MUTATION_NONE &&
		!pattern->alternatives;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> query->batch_quantified_mutation || // @{
            query->mutation == GQL_MUTATION_NONE || query->mutation == GQL_MUTATION_INSERT; // @{
*/
static inline bool
supports_typed_group_results(const GqlQuery *query)
{
	return query->mutation == GQL_MUTATION_NONE || query->mutation == GQL_MUTATION_INSERT ||
		query->batch_quantified_mutation;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->elementwise || expr->kind == GQL_EXPR_VARIABLE || // @{
            expr->kind == GQL_EXPR_GROUP_ELEMENTS || expr->kind == GQL_EXPR_GROUP_IDENTITY; // @{
*/
static inline bool
is_group_list(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_VARIABLE ||
		expr->kind == GQL_EXPR_GROUP_ELEMENTS || expr->kind == GQL_EXPR_GROUP_IDENTITY ||
		expr->elementwise;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->element_graph != \null && // @{
            (expr->kind == GQL_EXPR_COMPOUND || expr->kind == GQL_EXPR_AGGREGATE); // @{
*/
static inline bool
deferred_element_result(const GqlExpr *expr)
{
	return (expr->kind == GQL_EXPR_COMPOUND || expr->kind == GQL_EXPR_AGGREGATE) &&
		expr->element_graph != NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> query->npatterns == 0 && query->select_input == \null && // @{
            query->mutation == GQL_MUTATION_NONE; // @{
*/
static inline bool
is_standalone_return(const GqlQuery *query)
{
	return query->npatterns == 0 && query->select_input == NULL && query->mutation == GQL_MUTATION_NONE;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> !query->is_select && query->working_graph.auth_role != 0; // @{
*/
static inline bool
request_reference_diagnostics(const GqlQuery *query)
{
	return !query->is_select && OidIsValid(query->working_graph.auth_role);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing;
    ensures \result <==> query->mutation == GQL_MUTATION_NONE &&
            !query->quantified && !query->has_path_selection;
*/
static inline bool
can_stage_fixed_predicates(const GqlQuery *query)
{
	return query->mutation == GQL_MUTATION_NONE && !query->quantified && !gql_has_path_selection(query);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing;
    ensures \result <==> !query->is_select && query->select_input == \null &&
            query->grouping != GQL_GROUP_EXPLICIT && query->mutation == GQL_MUTATION_NONE &&
            !query->quantified && !query->has_path_selection;
*/
static inline bool
can_compile_scalar_probe(const GqlQuery *query)
{
	return !query->is_select && query->select_input == NULL &&
		query->grouping != GQL_GROUP_EXPLICIT && can_stage_fixed_predicates(query);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \valid_read(key);
    assigns \nothing;
    ensures \result <==> key->contains_aggregate && !query->is_select &&
            query->working_graph.auth_role != 0 && query->mutation == GQL_MUTATION_NONE &&
            !query->quantified && !query->has_path_selection;
*/
static inline bool
defer_input_aggregate(const GqlQuery *query, const GqlOrderKey *key)
{
	return key->contains_aggregate && request_reference_diagnostics(query) &&
		can_stage_fixed_predicates(query);
}

/* §14.10 SR 4 c). Only ORDER BY amends the grouping columns.
 * OFFSET or LIMIT alone must not affect duplicate elimination. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> query->distinct && query->grouping == GQL_GROUP_EXPLICIT &&
            query->result_page.order_by != \null && !query->is_select &&
            query->working_graph.auth_role != 0 && query->mutation == GQL_MUTATION_NONE &&
            !query->quantified && !query->has_path_selection; // @{
*/
static inline bool
gql_amend_distinct_groups(const GqlQuery *query)
{
	return query->distinct && query->grouping == GQL_GROUP_EXPLICIT &&
		query->result_page.order_by != NULL && request_reference_diagnostics(query) &&
		can_stage_fixed_predicates(query);
}

/* A LET initializer keeps the user-written grouping name. An
 * arbitrary extension expression cannot introduce a column here. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(key); // @{
    assigns \result \from key->kind, key->alias, key->variable; // @{
    ensures key->alias != \null ==> \result == key->alias; // @{
    ensures key->alias == \null && key->kind == GQL_EXPR_VARIABLE ==> \result == key->variable; // @{
    ensures key->alias == \null && key->kind != GQL_EXPR_VARIABLE ==> \result == \null; // @{
*/
static inline char *
gql_grouping_name(const GqlExpr *key)
{
	if (key->alias)
		return key->alias;
	return key->kind == GQL_EXPR_VARIABLE ? key->variable : NULL;
}

/* §4.8.2 D9. Repeating an expression in SQL ORDER BY need not
 * create a second target entry. Keep deferred set functions and
 * possible truncating byte casts separate before ranking rows. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(key); // @{
    assigns \nothing; // @{
    ensures \result <==> key->deferred_sort_key ||
            (byte_cast && key->kind == GQL_EXPR_COMPOUND); // @{
*/
static inline bool
gql_observable_sort_key(const GqlExpr *key, bool byte_cast)
{
	return key->deferred_sort_key || (byte_cast && key->kind == GQL_EXPR_COMPOUND);
}

/* §14.10 SR 4 c VII. An aggregate expression in a terminal key has
 * its own generated column. A reference to a RETURN alias instead
 * reads that alias. COUNT(*) cannot eliminate a NULL. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(key); // @{
    assigns \nothing; // @{
    ensures \result <==> !query->is_select && query->working_graph.auth_role != 0 &&
            query->mutation == GQL_MUTATION_NONE &&
            !query->quantified && !query->has_path_selection &&
            key->kind == GQL_EXPR_AGGREGATE && key->operand != \null; // @{
*/
static inline bool
gql_terminal_sort_aggregate(const GqlQuery *query, const GqlExpr *key)
{
	return request_reference_diagnostics(query) &&
		can_stage_fixed_predicates(query) && key->kind == GQL_EXPR_AGGREGATE &&
		key->operand != NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(key); // @{
    assigns \nothing; // @{
    ensures \result <==> !query->is_select && query->working_graph.auth_role != 0 &&
            !query->distinct && query->mutation == GQL_MUTATION_NONE &&
            !query->quantified && !query->has_path_selection &&
            key->kind == GQL_EXPR_AGGREGATE && key->operand != \null; // @{
*/
static inline bool
gql_independent_sort_aggregate(const GqlQuery *query, const GqlExpr *key)
{
	return !query->distinct && gql_terminal_sort_aggregate(query, key);
}

/* The exclusive end of the preceding clause and that of the selected
 * clause bracket the pattern. For increasing ends this identifies the
 * first clause containing it. The bracket itself needs no sorting premise. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires query->nmatch_clauses > 0;
    requires \valid_read(query->match_clauses+(0..query->nmatch_clauses-1));
    requires 0 <= pattern < query->match_clauses[query->nmatch_clauses-1].end;
    assigns \nothing;
    ensures 0 <= \result < query->nmatch_clauses;
    ensures pattern < query->match_clauses[\result].end;
    ensures \result == 0 || query->match_clauses[\result-1].end <= pattern;
*/
static inline int
match_clause_index(const GqlQuery *query, int pattern)
{
	int			first = 0;
	int			end = query->nmatch_clauses;

	/*@ loop invariant 0 <= first <= end <= query->nmatch_clauses;
	    loop invariant first < query->nmatch_clauses;
	    loop invariant first == 0 || query->match_clauses[first-1].end <= pattern;
	    loop invariant end == query->nmatch_clauses || pattern < query->match_clauses[end].end;
	    loop assigns first,end;
	    loop variant end-first;
	*/
	while (first < end)
	{
		int			mid = first + (end - first) / 2;

		if (pattern < query->match_clauses[mid].end)
			end = mid;
		else
			first = mid + 1;
	}
	Assert(first < query->nmatch_clauses);
	return first;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> type == INT4OID || type == INT8OID || // @{
            type == FLOAT8OID || type == NUMERICOID; // @{
*/
static inline bool
supported_numeric_type(Oid type)
{
	return type == INT4OID || type == INT8OID || type == NUMERICOID || type == FLOAT8OID;
}

/* §20.26 allows a duration on either side of addition. Retain the
 * instant's local/zoned type for both scalar and constructed results. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result == (!expr->request_semantics ? 0 : // @{
            ((expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT) && // @{
            right == INTERVALOID && (left == TIMESTAMPTZOID || left == TIMESTAMPOID)) ? left : // @{
            (expr->kind == GQL_SCALAR_ADD && left == INTERVALOID && // @{
            (right == TIMESTAMPTZOID || right == TIMESTAMPOID)) ? right : 0); // @{
*/
static inline Oid
datetime_arithmetic_type(const GqlScalarExpr *expr, Oid left, Oid right)
{
	if (!expr->request_semantics ||
		(expr->kind != GQL_SCALAR_ADD && expr->kind != GQL_SCALAR_SUBTRACT))
		return InvalidOid;
	if (right == INTERVALOID && (left == TIMESTAMPOID || left == TIMESTAMPTZOID))
		return left;
	if (left == INTERVALOID && expr->kind == GQL_SCALAR_ADD &&
		(right == TIMESTAMPOID || right == TIMESTAMPTZOID))
		return right;
	return InvalidOid;
}

// codeql[cpp/commented-out-code]
/*@ requires type != \null ==> \valid_read(type); // @{
    assigns \nothing; // @{
    ensures \result == (type == \null ? 0 : // @{
            type->family == GQL_TYPED_DEC ? NUMERICOID : // @{
            type->family == GQL_TYPED_FLOAT ? FLOAT8OID : 0); // @{
*/
static inline Oid
closed_numeric_carrier(const GqlValueType *type)
{
	if (!type)
		return InvalidOid;
	return type->family == GQL_TYPED_FLOAT ? FLOAT8OID :
		type->family == GQL_TYPED_DEC ? NUMERICOID : InvalidOid;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_SCALAR_CASE || expr->kind == GQL_SCALAR_SIMPLE_CASE || // @{
            expr->kind == GQL_SCALAR_COALESCE; // @{
*/
static inline bool
is_choice(const GqlScalarExpr *expr)
{
	return expr->kind == GQL_SCALAR_CASE || expr->kind == GQL_SCALAR_COALESCE ||
		expr->kind == GQL_SCALAR_SIMPLE_CASE;
}

/* §19.5–6. NULL and value type tests inspect the selected member.
 * Boolean truth tests still require Boolean operands. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> (expr->kind == GQL_SCALAR_TYPED_TEST && expr->right == \null) || // @{
            (expr->kind == GQL_SCALAR_IS_TEST && (expr->comparison == GQL_COMPARE_IS_NULL || // @{
              expr->comparison == GQL_COMPARE_IS_NOT_NULL)); // @{
*/
static inline bool
predicate_accepts_union(const GqlScalarExpr *expr)
{
	if (expr->kind == GQL_SCALAR_TYPED_TEST)
		return expr->right == NULL;
	return expr->kind == GQL_SCALAR_IS_TEST &&
		(expr->comparison == GQL_COMPARE_IS_NULL || expr->comparison == GQL_COMPARE_IS_NOT_NULL);
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> kind == GQL_SCALAR_ADD || kind == GQL_SCALAR_SUBTRACT || // @{
            kind == GQL_SCALAR_MULTIPLY || kind == GQL_SCALAR_DIVIDE || // @{
            kind == GQL_SCALAR_NUMERIC_FUNC || kind == GQL_SCALAR_CONCAT || // @{
            kind == GQL_SCALAR_CHAR_LENGTH || kind == GQL_SCALAR_BYTE_LENGTH || // @{
            kind == GQL_SCALAR_NORMALIZE || kind == GQL_SCALAR_TRIM || // @{
            kind == GQL_SCALAR_UPPER || kind == GQL_SCALAR_LOWER || // @{
            kind == GQL_SCALAR_LEFT || kind == GQL_SCALAR_RIGHT; // @{
*/
static inline bool
shareable_exists_scalar_operator(GqlScalarKind kind)
{
	switch (kind)
	{
		case GQL_SCALAR_ADD:
		case GQL_SCALAR_SUBTRACT:
		case GQL_SCALAR_MULTIPLY:
		case GQL_SCALAR_DIVIDE:
		case GQL_SCALAR_NUMERIC_FUNC:
		case GQL_SCALAR_CONCAT:
		case GQL_SCALAR_CHAR_LENGTH:
		case GQL_SCALAR_BYTE_LENGTH:
		case GQL_SCALAR_NORMALIZE:
		case GQL_SCALAR_TRIM:
		case GQL_SCALAR_UPPER:
		case GQL_SCALAR_LOWER:
		case GQL_SCALAR_LEFT:
		case GQL_SCALAR_RIGHT:
			return true;
		default:
			return false;
	}
}

// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    requires expr != \null && expr->kind == GQL_EXPR_COMPOUND ==> \valid_read(expr->compound); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && expr->kind == GQL_EXPR_COMPOUND && // @{
            expr->compound->kind != GQL_SCALAR_LITERAL; // @{
*/
static inline bool
exists_computed_filter_operand(const GqlExpr *expr)
{
	return expr != NULL && expr->kind == GQL_EXPR_COMPOUND &&
		expr->compound->kind != GQL_SCALAR_LITERAL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test); // @{
    requires test->kind == GQL_SCALAR_REFERENCE ==> \valid_read(test->reference); // @{
    assigns \nothing; // @{
    ensures \result <==> test->kind == GQL_SCALAR_REFERENCE && // @{
            test->reference->kind == GQL_EXPR_EXISTS; // @{
*/
static inline bool
bare_exists_test(const GqlScalarExpr *test)
{
	return test->kind == GQL_SCALAR_REFERENCE && test->reference->kind == GQL_EXPR_EXISTS;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test); // @{
    assigns \nothing; // @{
    ensures \result <==> test->kind == GQL_SCALAR_NOT || test->kind == GQL_SCALAR_IS_TEST; // @{
*/
static inline bool
unary_exists_guard(const GqlScalarExpr *test)
{
	return test->kind == GQL_SCALAR_NOT || test->kind == GQL_SCALAR_IS_TEST;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(labels); // @{
    assigns \nothing; // @{
    ensures \result <==> labels->expr != \null || labels->names != \null; // @{
*/
static inline bool
has_label_filter(const GqlLabelFilter *labels)
{
	return labels->expr != NULL || labels->names != NIL;
}

// codeql[cpp/commented-out-code]
/*@ requires direction == GQL_EDGE_INCOMING || direction == GQL_EDGE_OUTGOING || direction == GQL_EDGE_EITHER; // @{
    assigns \nothing; // @{
    ensures \result == (direction == GQL_EDGE_INCOMING ? GQL_EDGE_OUTGOING : // @{
            direction == GQL_EDGE_OUTGOING ? GQL_EDGE_INCOMING : GQL_EDGE_EITHER); // @{
*/
static inline GqlEdgeDirection
reverse_edge_direction(GqlEdgeDirection direction)
{
	if (direction == GQL_EDGE_EITHER)
		return direction;
	return direction == GQL_EDGE_OUTGOING ? GQL_EDGE_INCOMING : GQL_EDGE_OUTGOING;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_EXPR_ELEMENT_ID || expr->kind == GQL_EXPR_GRAPH_ID; // @{
*/
static inline bool
expr_is_element_identity(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_GRAPH_ID || expr->kind == GQL_EXPR_ELEMENT_ID;
}

// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && (expr->kind == GQL_SCALAR_MULTIPLY || expr->kind == GQL_SCALAR_DIVIDE || // @{
            expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT); // @{
*/
static inline bool
scalar_is_arithmetic(const GqlScalarExpr *expr)
{
	return expr != NULL &&
		(expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT ||
		 expr->kind == GQL_SCALAR_MULTIPLY || expr->kind == GQL_SCALAR_DIVIDE);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->right != \null && (expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT); // @{
*/
static inline bool
arithmetic_has_recursive_left(const GqlScalarExpr *expr)
{
	return expr->right != NULL &&
		(expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_SCALAR_MULTIPLY && expr->arithmetic_steps != \null; // @{
*/
static inline bool
captured_product(const GqlScalarExpr *expr)
{
	return expr->arithmetic_steps != NULL && expr->kind == GQL_SCALAR_MULTIPLY;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> !expr->nested_value_expression && expr->kind == GQL_SCALAR_CONCAT; // @{
*/
static inline bool
unparenthesized_concat(const GqlScalarExpr *expr)
{
	return expr->kind == GQL_SCALAR_CONCAT && !expr->nested_value_expression;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(plan); // @{
    assigns \nothing; // @{
    ensures \result <==> plan->request_semantics && (plan->argument_plan == \null || // @{
            (plan->buffer_exists_pages && plan->nested_fixed)); // @{
*/
static inline bool
can_buffer_read_pages(const GqlQueryPlan *plan)
{
	return plan->request_semantics &&
		(plan->argument_plan == NULL || (plan->nested_fixed && plan->buffer_exists_pages));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test); // @{
    requires test->comparison == GQL_COMPARE_BOOLEAN ==> \valid_read(test->left); // @{
    assigns \nothing; // @{
    ensures \result <==> test->comparison == GQL_COMPARE_BOOLEAN && // @{
            test->left->kind != GQL_EXPR_LABELED; // @{
*/
static inline bool
scalar_boolean_test(const GqlTest *test)
{
	return test->comparison == GQL_COMPARE_BOOLEAN && test->left->kind != GQL_EXPR_LABELED;
}

// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && expr->kind == GQL_EXPR_PROPERTY && expr->type == 0; // @{
*/
static inline bool
untyped_property(const GqlExpr *expr)
{
	return expr != NULL && expr->kind == GQL_EXPR_PROPERTY && !OidIsValid(expr->type);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result == (expr->horizontal || expr->row_scalar || expr->elementwise || // @{
            expr->kind == GQL_EXPR_VARIABLE || expr->kind == GQL_EXPR_EXISTS ? GQL_SCOPE_PATH : // @{
            expr->binding == 2 ? GQL_SCOPE_ENDPOINTS : // @{
            expr->binding == 0 ? GQL_SCOPE_START : GQL_SCOPE_PATH); // @{
*/
static inline GqlPredicateScope
expression_scope(const GqlExpr *expr)
{
	if (expr->kind == GQL_EXPR_VARIABLE || expr->kind == GQL_EXPR_EXISTS ||
		expr->horizontal || expr->elementwise || expr->row_scalar)
		return GQL_SCOPE_PATH;
	if (expr->binding == 0)
		return GQL_SCOPE_START;
	return expr->binding == 2 ? GQL_SCOPE_ENDPOINTS : GQL_SCOPE_PATH;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(input); // @{
    assigns \nothing; // @{
    ensures \result <==> input->binding >= 0 && input->kind == GQL_EXPR_GRAPH_ID && // @{
            input->witness_arg == 0 && input->source_column == 0 && input->edge_endpoint == 0; // @{
*/
static inline bool
boolean_program_identity(const GqlExpr *input)
{
	return input->kind == GQL_EXPR_GRAPH_ID && input->edge_endpoint == 0 &&
		input->source_column == 0 && input->witness_arg == 0 && input->binding >= 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> !expr->byte_string_trim && (expr->kind == GQL_SCALAR_LEFT || expr->kind == GQL_SCALAR_RIGHT); // @{
*/
static inline bool
boolean_program_string_slice(const GqlScalarExpr *expr)
{
	return !expr->byte_string_trim && (expr->kind == GQL_SCALAR_LEFT || expr->kind == GQL_SCALAR_RIGHT);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->wide_result_sql == \null && // @{
            (expr->scalar_inputs != \null || expr->scalar_program != \null); // @{
*/
static inline bool
row_scalar_has_inputs(const GqlExpr *expr)
{
	return expr->wide_result_sql == NULL &&
		(expr->scalar_program != NULL || expr->scalar_inputs != NIL);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires request && expr->aggregate == GQL_AGG_AVG ==> \valid_read(expr->operand); // @{
    assigns \nothing; // @{
    ensures \result <==> request && expr->aggregate == GQL_AGG_AVG && // @{
            expr->operand->type != FLOAT8OID; // @{
*/
static inline bool
request_exact_avg(const GqlExpr *expr, bool request)
{
	return request && expr->aggregate == GQL_AGG_AVG && expr->operand->type != FLOAT8OID;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> query->projections == \null && query->is_select && query->distinct; // @{
*/
static inline bool
empty_distinct_select(const GqlQuery *query)
{
	return query->is_select && query->distinct && query->projections == NIL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->map_property || (expr->type == JSONBOID && scalar_sort); // @{
*/
static inline bool
checked_scalar_order(const GqlExpr *expr, bool scalar_sort)
{
	return expr->map_property || (scalar_sort && expr->type == JSONBOID);
}

/* §22.12 GR2. The key of a fixed constructor has one domain per
 * leaf even if no other column is projected. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_EXPR_COMPOUND ==> \valid_read(expr->compound); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->type == JSONBOID && expr->kind == GQL_EXPR_COMPOUND &&
            expr->compound->kind == GQL_SCALAR_CONSTRUCTOR &&
            expr->compound->request_semantics && expr->compound->constructor_items != \null; // @{
*/
static inline bool
gql_distinct_constructor(const GqlExpr *expr)
{
	return expr->type == JSONBOID && expr->kind == GQL_EXPR_COMPOUND &&
		expr->compound->kind == GQL_SCALAR_CONSTRUCTOR &&
		expr->compound->request_semantics && expr->compound->constructor_items;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(window); // @{
    assigns \nothing; // @{
    ensures \result <==> window->limit_error != GQL_PAGE_COUNT_OK || // @{
            window->offset_error != GQL_PAGE_COUNT_OK; // @{
*/
static inline bool
window_has_page_error(const GqlResultWindow *window)
{
	return window->offset_error != GQL_PAGE_COUNT_OK || window->limit_error != GQL_PAGE_COUNT_OK;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \valid_read(plan); // @{
    assigns \nothing; // @{
    ensures \result <==> query->has_hybrid_result || query->has_result_exists || // @{
            plan->deferred_result_inputs != \null; // @{
*/
static inline bool
result_uses_binding_aliases(const GqlQuery *query, const GqlQueryPlan *plan)
{
	return query->has_result_exists || query->has_hybrid_result ||
		plan->deferred_result_inputs != NIL;
}

/* A projected property cast can fail. Carry its JSON operand through
 * the first RETURN unless the key or condition requires the cast. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> raw && expr->kind == GQL_EXPR_PROPERTY && !expr->map_property && // @{
            !expr->elementwise && !expr->group_key && !expr->having_input; // @{
*/
static inline bool
select_last_property(const GqlExpr *expr, bool raw)
{
	return raw && expr->kind == GQL_EXPR_PROPERTY && !expr->elementwise &&
		!expr->map_property && !expr->group_key && !expr->having_input;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->group_key || ((expr->order_key || column <= projected) && // @{
            (expr->kind == GQL_EXPR_AGGREGATE || expr->unit_scalar || expr->has_horizontal_aggregate)); // @{
*/
static inline bool
first_distinct_key(const GqlExpr *expr, int column, int projected)
{
	return expr->group_key ||
		((column <= projected || expr->order_key) &&
		 (expr->kind == GQL_EXPR_AGGREGATE || expr->unit_scalar || expr->has_horizontal_aggregate));
}

#define GQL_FIXED_CHAIN_BATCH_SIZE 16

typedef enum GqlExistsSourceKind
{
	GQL_EXISTS_SOURCE_LITERAL,
	GQL_EXISTS_SOURCE_NODE_LABEL,
	GQL_EXISTS_SOURCE_EDGE_LABEL,
	GQL_EXISTS_SOURCE_LOCAL_NAME,
	GQL_EXISTS_SOURCE_RESULT_ALIAS,
	GQL_EXISTS_SOURCE_PROPERTY_KEY,
	GQL_EXISTS_SOURCE_ADDITIVE_OP,
	GQL_EXISTS_SOURCE_MULTIPLICATIVE_OP,
	GQL_EXISTS_SOURCE_ARITHMETIC_GAP,
	GQL_EXISTS_SOURCE_ARITHMETIC_PROGRAM
} GqlExistsSourceKind;

typedef struct GqlInsertElement
{
	const GqlNodePattern *node;
	const GqlEdgePattern *edge;
	int			source;
	int			target;
	int			id_arg;
	int			properties_arg;
	int			label_arg;
	int			source_arg;
	int			target_arg;
	int			group_arg;
	int			group_properties_arg;
} GqlInsertElement;

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->horizontal ==> \valid_read(expr->operand); // @{
    assigns \result \from expr->horizontal, expr->group_members, expr->operand, expr->operand->group_members; // @{
    ensures \result == (expr->horizontal ? expr->operand->group_members : expr->group_members); // @{
*/
static inline List *
compound_group_members(const GqlExpr *expr)
{
	return expr->horizontal ? expr->operand->group_members : expr->group_members;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->horizontal ==> \valid_read(expr->operand); // @{
    assigns \result \from expr->horizontal, expr->group_broadcasts, expr->operand, expr->operand->group_broadcasts; // @{
    ensures \result == (expr->horizontal ? expr->operand->group_broadcasts : expr->group_broadcasts); // @{
*/
static inline List *
compound_group_broadcasts(const GqlExpr *expr)
{
	return expr->horizontal ? expr->operand->group_broadcasts : expr->group_broadcasts;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \result \from unit, expr->kind, expr->horizontal, expr->aggregate, expr->operand; // @{
    ensures \result == (unit && expr->kind == GQL_EXPR_AGGREGATE && !expr->horizontal && // @{
            (expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX) ? // @{
            expr->operand : (GqlExpr *) \null); // @{
*/
static inline GqlExpr *
unit_extremum_operand(GqlExpr *expr, bool unit)
{
	return unit && gql_is_vertical_aggregate(expr) &&
		(expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX) ? expr->operand : NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test); // @{
    requires \valid_read(test->left); // @{
    requires test->right_expr != \null ==> \valid_read(test->right_expr); // @{
    requires test->right_expr != \null && test->right_expr->kind == GQL_EXPR_COMPOUND ==> \valid_read(test->right_expr->compound); // @{
    assigns \nothing; // @{
    ensures \result <==> !test->inline_condition && test->left->kind == GQL_EXPR_PROPERTY && // @{
            (GQL_COMPARE_EQ <= test->comparison <= GQL_COMPARE_GE || // @{
             test->comparison == GQL_COMPARE_IS_NULL || test->comparison == GQL_COMPARE_IS_NOT_NULL) && // @{
            (test->right_expr == \null || (test->right_expr->kind == GQL_EXPR_COMPOUND && // @{
             test->right_expr->compound->kind == GQL_SCALAR_LITERAL)); // @{
*/
static inline bool
exists_simple_filter_key(const GqlTest *test)
{
	bool		comparison = test->comparison >= GQL_COMPARE_EQ && test->comparison <= GQL_COMPARE_GE;
	bool		null_test = test->comparison == GQL_COMPARE_IS_NULL || test->comparison == GQL_COMPARE_IS_NOT_NULL;

	return !test->inline_condition && test->left->kind == GQL_EXPR_PROPERTY &&
		(comparison || null_test) &&
		(test->right_expr == NULL ||
		 (test->right_expr->kind == GQL_EXPR_COMPOUND &&
		  test->right_expr->compound->kind == GQL_SCALAR_LITERAL));
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> kind == GQL_EXISTS_SOURCE_NODE_LABEL || kind == GQL_EXISTS_SOURCE_EDGE_LABEL; // @{
*/
static inline bool
exists_source_label_slot(GqlExistsSourceKind kind)
{
	return kind == GQL_EXISTS_SOURCE_NODE_LABEL || kind == GQL_EXISTS_SOURCE_EDGE_LABEL;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> kind == GQL_EXISTS_SOURCE_ADDITIVE_OP || // @{
            kind == GQL_EXISTS_SOURCE_MULTIPLICATIVE_OP; // @{
*/
static inline bool
exists_source_arithmetic_slot(GqlExistsSourceKind kind)
{
	return kind == GQL_EXISTS_SOURCE_ADDITIVE_OP || kind == GQL_EXISTS_SOURCE_MULTIPLICATIVE_OP;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->subpath != \null ==> \valid_read(expr->subpath); // @{
    requires expr->subpath != \null ==> 0 <= expr->subpath->first_node <= expr->subpath->last_node; // @{
    requires expr->subpath == \null ==> \valid_read(expr->path); // @{
    assigns \nothing; // @{
    ensures \result == (expr->subpath == \null ? expr->path->nedges : // @{
            expr->subpath->last_node - expr->subpath->first_node); // @{
*/
static inline int
path_terms(const GqlExpr *expr)
{
	return expr->subpath != NULL ? expr->subpath->last_node - expr->subpath->first_node :
		expr->path->nedges;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> query->batched_fixed_match && query->nmatch_clauses > GQL_FIXED_CHAIN_BATCH_SIZE; // @{
*/
static inline bool
wide_fixed_chain(const GqlQuery *query)
{
	return query->batched_fixed_match && query->nmatch_clauses > GQL_FIXED_CHAIN_BATCH_SIZE;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires expr != \null ==> \valid_read(expr); // @{
    requires query->npatterns == 1 ==> \valid_read(query->patterns); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && expr->kind == GQL_EXPR_PROPERTY && // @{
            expr->type != 0 && expr->type != JSONBOID && // @{
            (query->npatterns != 1 || query->patterns[0].nedges != 0); // @{
*/
static inline bool
needs_deferred_property_cast(const GqlQuery *query, const GqlExpr *expr)
{
	return expr != NULL && expr->kind == GQL_EXPR_PROPERTY &&
		OidIsValid(expr->type) && expr->type != JSONBOID &&
		(query->npatterns != 1 || query->patterns[0].nedges != 0);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(plan); // @{
    requires plan->argument_plan != \null ==> \valid_read(plan->argument_plan); // @{
    assigns \result \from plan, plan->argument_plan, plan->dispatch_owner, plan->argument_plan->dispatch_owner; // @{
    ensures \result == (plan->argument_plan == \null ? // @{
            (plan->dispatch_owner == \null ? plan : plan->dispatch_owner) : // @{
            (plan->argument_plan->dispatch_owner == \null ? // @{
             plan->argument_plan : plan->argument_plan->dispatch_owner)); // @{
*/
static inline GqlQueryPlan *
request_dispatch_owner(GqlQueryPlan *plan)
{
	GqlQueryPlan *arguments = plan->argument_plan != NULL ? plan->argument_plan : plan;

	return arguments->dispatch_owner != NULL ? arguments->dispatch_owner : arguments;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test); // @{
    requires \valid_read(test->left); // @{
    assigns \nothing; // @{
    ensures \result == (test->comparison == GQL_COMPARE_EQ && test->right_expr == \null && // @{
             test->left->kind == GQL_EXPR_GRAPH_ID && test->left->edge_endpoint == 0 ? test->argument : 0); // @{
*/
static inline int
graph_id_equality_arg(const GqlTest *test)
{
	return test->right_expr == NULL && test->comparison == GQL_COMPARE_EQ &&
		test->left->kind == GQL_EXPR_GRAPH_ID && test->left->edge_endpoint == 0 ?
		test->argument : 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \valid_read(query->patterns); // @{
    requires query->patterns[0].nedges == 1 ==> \valid_read(query->patterns[0].edges); // @{
    assigns \nothing; // @{
    ensures \result <==> !query->quantified && query->npatterns == 1 && // @{
            (query->patterns[0].nedges == 0 || // @{
             (query->patterns[0].nedges == 1 && query->patterns[0].edges[0].binding == target && // @{
              query->patterns[0].edges[0].direction != GQL_EDGE_EITHER)); // @{
*/
static inline bool
mutation_has_unique_match(const GqlQuery *query, int target)
{
	const GqlPattern *pattern = &query->patterns[0];

	return !query->quantified && query->npatterns == 1 &&
		(pattern->nedges == 0 || (pattern->nedges == 1 &&
								 pattern->edges[0].binding == target &&
								 pattern->edges[0].direction != GQL_EDGE_EITHER));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires \valid_read(plan); // @{
    requires expr->operand != \null ==> \valid_read(expr->operand); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_EXPR_AGGREGATE && !expr->horizontal && // @{
            !expr->private_reference_result && // @{
            expr->operand != \null && (plan->nullable_match || expr->operand->from_ambient || // @{
            expr->operand->kind != GQL_EXPR_GRAPH_ID || expr->operand->edge_endpoint != 0 || // @{
            expr->operand->source_column != 0); // @{
*/
static inline bool
set_function_can_eliminate_null(const GqlQueryPlan *plan, const GqlExpr *expr)
{
	const GqlExpr *input = expr->operand;

	if (!gql_is_vertical_aggregate(expr) || input == NULL || expr->private_reference_result)
		return false;
	/* A local GRAPH_ID from a required match cannot be null. */
	return input->kind != GQL_EXPR_GRAPH_ID || input->edge_endpoint != 0 ||
		input->source_column != 0 || input->from_ambient || plan->nullable_match;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> (expr->iteration_path && expr->repeat == repeat) || // @{
            (!expr->iteration_path && expr->path == pattern); // @{
*/
static inline bool
regular_local_path(const GqlExpr *expr, const GqlPattern *pattern, const GqlRepeatedPath *repeat)
{
	return expr->iteration_path ? expr->repeat == repeat : expr->path == pattern;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test); // @{
    requires \valid_read(test->left); // @{
    requires test->right_expr != \null ==> \valid_read(test->right_expr); // @{
    assigns \nothing; // @{
    ensures \result <==> test->right_expr != \null && // @{
            ((GQL_EXPR_PATH_LENGTH <= test->left->kind <= GQL_EXPR_EDGE_IDS && // @{
              GQL_EXPR_PATH_LENGTH <= test->right_expr->kind <= GQL_EXPR_EDGE_IDS) || // @{
             (test->left->kind == GQL_EXPR_PATH_IDENTITY && test->right_expr->kind == GQL_EXPR_PATH_IDENTITY)); // @{
*/
static inline bool
regular_path_pair(const GqlTest *test)
{
	return test->right_expr != NULL &&
		((gql_is_path_metadata(test->left) && gql_is_path_metadata(test->right_expr)) ||
		 (test->left->kind == GQL_EXPR_PATH_IDENTITY && test->right_expr->kind == GQL_EXPR_PATH_IDENTITY));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(element); // @{
    requires element->node != \null ==> \valid_read(element->node); // @{
    requires element->node == \null ==> \valid_read(element->edge); // @{
    assigns \result \from element->node, element->node->insert_properties, element->edge, element->edge->insert_properties; // @{
    ensures \result == (element->node == \null ? // @{
            element->edge->insert_properties : element->node->insert_properties); // @{
*/
static inline List *
insert_element_properties(const GqlInsertElement *element)
{
	return element->node != NULL ? element->node->insert_properties : element->edge->insert_properties;
}

// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && expr->kind == GQL_SCALAR_LITERAL && // @{
            type == (expr->value.bound_type != 0 ? expr->value.bound_type : // @{
            expr->value.approximate ? FLOAT8OID : JSONBOID); // @{
*/
static inline bool
bare_scalar_literal(const GqlScalarExpr *expr, Oid type)
{
	if (expr == NULL || expr->kind != GQL_SCALAR_LITERAL)
		return false;
	if (OidIsValid(expr->value.bound_type))
		return expr->value.bound_type == type;
	if (expr->value.approximate)
		return type == FLOAT8OID;
	return type == JSONBOID;
}

typedef enum GqlBindingScope
{
	GQL_BIND_SINGLETON,
	GQL_BIND_QUANTIFIED_EDGE,
	GQL_BIND_REPEATED_BODY,
	GQL_BIND_REPEATED_QUANTIFIED_EDGE
} GqlBindingScope;


typedef struct GqlBinding
{
	const char *name;
	const GqlGraphRef *graph;
	const GqlRepeatedPath *owner;
	const GqlExpr *ambient_column;
	int			control_term;
	int			body_term;
	int			ambient_index;	/* One plus the enclosing slot, or zero. */
	GqlBindingScope scope;
	int			orientation_of;
	bool		node;
	bool		properties;
	bool		labels;
	bool		endpoints;
	bool		incarnation;
	bool		inherited_open_reference; /* Declaration proved by the enclosing fixed MATCH. */
	int			first_pattern;
	Bitmapset  *patterns;
	int			oriented_pattern;	/* One plus the path index, or zero. */
} GqlBinding;


typedef struct GqlBindings
{
	GqlBinding *entities;
	/* The most recently accessed closed declaration in this binding scope.
	 * No catalog or query-local pointer is retained in the output type. */
	const GqlGraphRef *property_graph;
	const GqlGraphDdl *property_declaration;
	HTAB	   *names;
	int			capacity;
	int			count;
	int			first_local;
	List	   *node_aliases;
	const GqlQuery *query;
	const struct GqlBindings *ambient;
	const GqlPredicate *site_predicate; /* §22.6. Only referenced pattern names are projected. */
	const GqlValueType *child_record; /* Immutable row shared within one visible MATCH prefix. */
	int			child_record_end;
	const GqlValueType *group_record; /* Grouped SELECT after the first RETURN. */
	bool		before_group;	/* Input pages and grouping items read whole rows. */
	int			ambient_pattern_end;
	int			witness_clause;	/* One plus the clause exposing shared match candidates. */
	int			visible_pattern_end;	/* Zero if local visibility is unrestricted. */
	bool		no_path_declarations;
	bool		packed_ambient;	/* The immediate enclosing scope exposes packed SQL lanes. */
	bool		resolving_path_input;	/* Track NEXT references inside inline path predicates. */
	bool		path_exists_candidate;	/* Resolve the child against the complete path candidate. */
} GqlBindings;


typedef struct GqlTermFilter
{
	const Bitmapset *prefix;
	GqlRepeatedPath *iteration;
	GqlEdgePattern *hop;
	int			first_node;
	bool		deferred;
} GqlTermFilter;


typedef struct GqlScalarProgram
{
	List	   *bindings;		/* Binding indexes for maps; complemented indexes for identities. */
	List	   *captures;		/* Detached EXISTS rows and matched reference inputs. */
	const GqlExpr *fallback;
	List	   *element_results;
	GqlScalarExpr *element_else;
	const char *element_selector_sql;
	const char *packed_element_sql;
	int			code;
	int			constants[2];
	bool		volatile_eval;
	bool		packed_element_selector;
} GqlScalarProgram;


typedef enum GqlFixedField
{
	GQL_FIXED_ID,
	GQL_FIXED_LABEL,
	GQL_FIXED_PROPERTIES,
	GQL_FIXED_INCARNATION,
	GQL_FIXED_SOURCE,
	GQL_FIXED_TARGET,
	GQL_FIXED_DIRECTED,
	GQL_FIXED_LEFT,
	GQL_FIXED_RIGHT,
	GQL_FIXED_FIELD_COUNT
} GqlFixedField;


typedef struct GqlExistsProbe
{
	GqlExpr    *expr;
	const GqlPattern *pattern;
	const List *unit_projections;
	List	   *source_slots;	/* Source order, or map keys in shorthand pattern order. */
	int			first_literal;
	int			nliterals;
	bool		varying_source;
	bool		uses_label_slots;
	bool		uses_property_slots;
	bool		uses_arithmetic_slots;
	bool		uses_arithmetic_programs;
} GqlExistsProbe;


// codeql[cpp/commented-out-code]
/*@ requires \valid_read(bindings); // @{
    requires 0 <= binding < bindings->count ==> \valid_read(bindings->entities + binding); // @{
    requires 0 <= binding < bindings->count && bindings->entities[binding].graph != \null ==> \valid_read(bindings->entities[binding].graph); // @{
    assigns \nothing; // @{
    ensures \result <==> 0 <= binding < bindings->count && // @{
            bindings->entities[binding].graph != \null && // @{
            bindings->entities[binding].graph->typed_properties; // @{
*/
static inline bool
binding_uses_property_map(const GqlBindings *bindings, int binding)
{
	return binding >= 0 && binding < bindings->count && bindings->entities[binding].graph != NULL &&
		bindings->entities[binding].graph->typed_properties;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->scalar_program != \null ==> \valid_read(expr->scalar_program); // @{
    assigns \nothing; // @{
    ensures \result <==> ((expr->unit_scalar || expr->has_horizontal_aggregate) && // @{
            expr->scalar_terms <= GQL_QUERY_MAX_RESULT_TERMS) || // @{
            (expr->kind == GQL_EXPR_COMPOUND && (expr->element_graph != \null || // @{
             (expr->scalar_program != \null && expr->scalar_program->element_results != \null))); // @{
*/
static inline bool
staged_result_scalar(const GqlExpr *expr)
{
	if ((expr->unit_scalar || expr->has_horizontal_aggregate) &&
		expr->scalar_terms <= GQL_QUERY_MAX_RESULT_TERMS)
		return true;
	if (expr->kind != GQL_EXPR_COMPOUND)
		return false;
	return expr->element_graph != NULL ||
		(expr->scalar_program != NULL && expr->scalar_program->element_results != NIL);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(bindings); // @{
    requires \valid_read(term); // @{
    requires term->hop != \null ==> \valid_read(term->hop); // @{
    requires binding >= 0 && term->iteration != \null ==> \valid_read(bindings->entities + binding); // @{
    assigns \nothing; // @{
    ensures binding < 0 ==> !\result; // @{
    ensures binding >= 0 && term->hop != \null && term->hop->binding == binding ==> \result; // @{
    ensures binding >= 0 && (term->hop == \null || term->hop->binding != binding) ==> // @{
        (\result <==> term->iteration != \null && bindings->entities[binding].owner == term->iteration); // @{
*/
static inline bool
term_local_binding(const GqlBindings *bindings, int binding, const GqlTermFilter *term)
{
	return binding >= 0 &&
		((term->hop != NULL && binding == term->hop->binding) ||
		 (term->iteration != NULL && bindings->entities[binding].owner == (const GqlRepeatedPath *) term->iteration));
}

/* Only MATCH predicates have a local candidate row. SELECT and input
 * table filters keep using the completed row from the preceding query. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires \valid_read(bindings); // @{
    assigns \nothing; // @{
    ensures \result <==> query->select_input == \null || // @{
            (!query->batched_fixed_match && bindings->witness_clause != 0); // @{
*/
static inline bool
stage_match_predicate(const GqlQuery *query, const GqlBindings *bindings)
{
	return query->select_input == NULL ||
		(bindings->witness_clause != 0 && !query->batched_fixed_match);
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> count <= MaxTupleAttributeNumber * MaxTupleAttributeNumber; // @{
*/
static inline bool
program_inputs_fit(int count)
{
	return count <= MaxTupleAttributeNumber * MaxTupleAttributeNumber;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(binding); // @{
    assigns \nothing; // @{
    ensures binding->labels == 0 && binding->properties == 0 ==> \result == 0; // @{
    ensures binding->labels == 0 && binding->properties == 1 ==> \result == 4; // @{
    ensures binding->labels == 1 && binding->properties == 0 ==> \result == 2; // @{
    ensures binding->labels == 1 && binding->properties == 1 ==> \result == 6; // @{
*/
static inline unsigned
fixed_node_product_fields(const GqlBinding *binding)
{
	return (binding->labels ? 1U << GQL_FIXED_LABEL : 0) |
		(binding->properties ? 1U << GQL_FIXED_PROPERTIES : 0);
}

// codeql[cpp/commented-out-code]
/*@ requires outer_slots != \null ==> \valid_read(outer_slots + index); // @{
    requires outer_slots == \null ==> \valid_read(bindings + index) && bindings[index].ambient_index >= 0; // @{
    assigns \nothing; // @{
    ensures \result == (outer_slots == \null ? bindings[index].ambient_index - 1 : outer_slots[index]); // @{
*/
static inline int
fixed_outer_binding(const GqlBinding *bindings, int index, const int *outer_slots)
{
	return outer_slots != NULL ? outer_slots[index] : bindings[index].ambient_index - 1;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(probe); // @{
    assigns \nothing; // @{
    ensures \result <==> probe->nliterals != 0 && // @{
            !(probe->pattern == \null && probe->unit_projections == \null && // @{
              probe->source_slots != \null && !probe->varying_source); // @{
*/
static inline bool
exists_probe_uses_literal_slots(const GqlExistsProbe *probe)
{
	return probe->nliterals != 0 && (probe->pattern != NULL || probe->unit_projections != NIL ||
		probe->source_slots == NIL || probe->varying_source);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> query->mutation == GQL_MUTATION_NONE && !query->is_select && // @{
        (!legacy || query->working_graph.auth_role != 0); // @{
*/
static inline bool
gql_unit_return_policy(const GqlQuery *query, bool legacy)
{
	return (OidIsValid(query->working_graph.auth_role) || !legacy) &&
		!query->is_select &&
		query->mutation == GQL_MUTATION_NONE;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> name != \null; // @{
*/
static inline bool
any_select_binding(const char *name, const void *context pg_attribute_unused())
{
	return name != NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures expr->request_semantics ==> \result == ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION; // @{
    ensures !expr->request_semantics ==> \result == ERRCODE_DATATYPE_MISMATCH; // @{
*/
static inline int
scalar_type_sqlstate(const GqlScalarExpr *expr)
{
	return expr->request_semantics ? ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION :
		ERRCODE_DATATYPE_MISMATCH;
}

/* Shape checks for the compiled Boolean evaluator. */
// codeql[cpp/commented-out-code]
/*@ requires expr == \null || \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && expr->binding >= 0 && expr->kind == GQL_EXPR_PROPERTY && // @{
            expr->source_column == 0 && expr->witness_arg == 0 && expr->property_key_sql == \null; // @{
*/
static inline bool
boolean_program_row_property(const GqlExpr *expr)
{
	return expr != NULL && expr->kind == GQL_EXPR_PROPERTY &&
		expr->property_key_sql == NULL &&
		expr->source_column == 0 && expr->witness_arg == 0 && expr->binding >= 0;
}

// codeql[cpp/commented-out-code]
/*@ requires expr == \null || \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && expr->binding >= 0 && expr->kind == GQL_EXPR_PROPERTY && // @{
            expr->source_column == 0 && expr->witness_arg == 0 && expr->property_key_sql == \null && expr->map_property; // @{
*/
static inline bool
boolean_program_property(const GqlExpr *expr)
{
	return boolean_program_row_property(expr) && expr->map_property;
}

// codeql[cpp/commented-out-code]
/*@ requires ref == \null || \valid_read(ref); // @{
    assigns \nothing; // @{
    ensures \result <==> ref != \null && ref->binding >= 0 && ref->kind == GQL_EXPR_PROPERTY && // @{
            ref->source_column == 0 && ref->witness_arg == 0 && ref->property_key_sql == \null && !ref->map_property && ref->type == JSONBOID; // @{
*/
static inline bool
boolean_program_json_property_ref(const GqlExpr *ref)
{
	return boolean_program_row_property(ref) && !ref->map_property && ref->type == JSONBOID;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_SCALAR_REFERENCE && expr->reference != \null ==> \valid_read(expr->reference); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_SCALAR_REFERENCE && // @{
            expr->reference != \null && expr->reference->binding >= 0 && expr->reference->kind == GQL_EXPR_PROPERTY && // @{
            expr->reference->source_column == 0 && expr->reference->witness_arg == 0 && expr->reference->property_key_sql == \null && // @{
            !expr->reference->map_property && expr->reference->type == JSONBOID; // @{
*/
static inline bool
boolean_program_json_property(const GqlScalarExpr *expr)
{
	return expr->kind == GQL_SCALAR_REFERENCE && boolean_program_json_property_ref(expr->reference);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test) && \valid_read(test->left); // @{
    requires test->right_expr == \null || \valid_read(test->right_expr); // @{
    assigns \nothing; // @{
    ensures \result <==> test->left->kind == GQL_EXPR_GRAPH_ID && test->left->binding >= 0 && test->left->edge_endpoint == 0 && // @{
            test->left->source_column == 0 && test->left->witness_arg == 0 && // @{
            (test->right_expr == \null ? // @{
             (test->comparison == GQL_COMPARE_IS_NULL || test->comparison == GQL_COMPARE_IS_NOT_NULL) : // @{
             (GQL_COMPARE_EQ <= test->comparison <= GQL_COMPARE_GE && // @{
              test->right_expr->kind == GQL_EXPR_GRAPH_ID && test->right_expr->binding >= 0 && test->right_expr->edge_endpoint == 0 && // @{
            test->right_expr->source_column == 0 && test->right_expr->witness_arg == 0)); // @{
*/
static inline bool
boolean_program_identity_test(const GqlTest *test)
{
	if (!boolean_program_identity(test->left))
		return false;
	if (test->right_expr == NULL)
		return test->comparison == GQL_COMPARE_IS_NULL || test->comparison == GQL_COMPARE_IS_NOT_NULL;
	return test->comparison >= GQL_COMPARE_EQ && test->comparison <= GQL_COMPARE_GE &&
		boolean_program_identity(test->right_expr);
}

// codeql[cpp/commented-out-code]
/*@ requires expr == \null || \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && !expr->nested_value_expression && // @{
            (expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT || // @{
             expr->kind == GQL_SCALAR_MULTIPLY || expr->kind == GQL_SCALAR_DIVIDE); // @{
*/
static inline bool
unparenthesized_arithmetic(const GqlScalarExpr *expr)
{
	return scalar_is_arithmetic(expr) && !expr->nested_value_expression;
}

// codeql[cpp/commented-out-code]
/*@ requires expr == \null || \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && !expr->nested_value_expression && // @{
            (expr->kind == GQL_SCALAR_MULTIPLY || expr->kind == GQL_SCALAR_DIVIDE); // @{
*/
static inline bool
boolean_product_link(const GqlScalarExpr *expr)
{
	return unparenthesized_arithmetic(expr) &&
		(expr->kind == GQL_SCALAR_MULTIPLY || expr->kind == GQL_SCALAR_DIVIDE);
}

// codeql[cpp/commented-out-code]
/*@ requires expr == \null || \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && !expr->nested_value_expression && // @{
            (expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT || // @{
             expr->kind == GQL_SCALAR_MULTIPLY || expr->kind == GQL_SCALAR_DIVIDE) && expr->right == \null; // @{
*/
static inline bool
captured_primary_has_sign(const GqlScalarExpr *expr)
{
	return unparenthesized_arithmetic(expr) && expr->right == NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires expr == \null || \valid_read(expr); // @{
    assigns \result \from expr, expr->kind, expr->nested_value_expression, expr->left, expr->right; // @{
    ensures \result == ((expr != \null && !expr->nested_value_expression && // @{
            (expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT || // @{
             expr->kind == GQL_SCALAR_MULTIPLY || expr->kind == GQL_SCALAR_DIVIDE) && expr->right == \null) ? expr->left : expr); // @{
*/
static inline const GqlScalarExpr *
captured_primary_input(const GqlScalarExpr *expr)
{
	return captured_primary_has_sign(expr) ? expr->left : expr;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_SCALAR_NOT ==> \valid_read(expr->left); // @{
    assigns \result \from expr, expr->kind, expr->left, expr->left->kind; // @{
    ensures \result == (expr->kind == GQL_SCALAR_NORMALIZED ? expr : // @{
            (expr->kind == GQL_SCALAR_NOT && expr->left->kind == GQL_SCALAR_NORMALIZED ? expr->left : (GqlScalarExpr *) \null)); // @{
*/
static inline const GqlScalarExpr *
boolean_program_normalized(const GqlScalarExpr *expr)
{
	if (expr->kind == GQL_SCALAR_NOT)
		expr = expr->left;
	return expr->kind == GQL_SCALAR_NORMALIZED ? expr : NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_SCALAR_NOT ==> \valid_read(expr->left); // @{
    assigns \result \from expr, expr->kind, expr->left, expr->left->kind, expr->trim_mode, expr->right; // @{
    ensures \result == ((expr->kind == GQL_SCALAR_NORMALIZE || expr->kind == GQL_SCALAR_NORMALIZED || // @{
            expr->kind == GQL_SCALAR_CHAR_LENGTH || expr->kind == GQL_SCALAR_UPPER || expr->kind == GQL_SCALAR_LOWER || // @{
            (expr->kind == GQL_SCALAR_TRIM && expr->trim_mode == GQL_TRIM_BOTH && expr->right == \null)) ? expr : // @{
            (expr->kind == GQL_SCALAR_NOT && expr->left->kind == GQL_SCALAR_NORMALIZED ? expr->left : (GqlScalarExpr *) \null)); // @{
*/
static inline const GqlScalarExpr *
boolean_program_string_unary(const GqlScalarExpr *expr)
{
	if (expr->kind == GQL_SCALAR_CHAR_LENGTH || expr->kind == GQL_SCALAR_NORMALIZE ||
		(expr->kind == GQL_SCALAR_TRIM && expr->trim_mode == GQL_TRIM_BOTH && expr->right == NULL) ||
		expr->kind == GQL_SCALAR_UPPER ||
		expr->kind == GQL_SCALAR_LOWER)
		return expr;
	return boolean_program_normalized(expr);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_SCALAR_NOT ==> \valid_read(expr->left); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_SCALAR_COMPARE || expr->kind == GQL_SCALAR_IS_TEST || // @{
            expr->kind == GQL_SCALAR_AND || expr->kind == GQL_SCALAR_OR || expr->kind == GQL_SCALAR_XOR || // @{
            (expr->kind == GQL_SCALAR_NOT && expr->left->kind != GQL_SCALAR_NORMALIZED); // @{
*/
static inline bool
boolean_program_predicate(const GqlScalarExpr *expr)
{
	return expr->kind == GQL_SCALAR_COMPARE || expr->kind == GQL_SCALAR_IS_TEST ||
		expr->kind == GQL_SCALAR_AND || expr->kind == GQL_SCALAR_OR ||
		expr->kind == GQL_SCALAR_XOR ||
		(expr->kind == GQL_SCALAR_NOT && boolean_program_normalized(expr) == NULL);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing;
    ensures \result == (!query->is_select && query->mutation == GQL_MUTATION_NONE &&
            !query->quantified && !query->has_path_selection ?
            ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION : legacy); // @{
*/
static inline int
binding_sqlstate(const GqlQuery *query, int legacy)
{
	return !query->is_select && can_stage_fixed_predicates(query) ?
		ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION : legacy;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing;
    ensures \result == (query->working_graph.auth_role != 0 && !query->is_select &&
            query->mutation == GQL_MUTATION_NONE && !query->quantified && !query->has_path_selection ?
            ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION : legacy); // @{
*/
static inline int
match_overlap_sqlstate(const GqlQuery *query, int legacy)
{
	return OidIsValid(query->working_graph.auth_role) ?
		binding_sqlstate(query, legacy) : legacy;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(pattern) && 0 <= term <= 2 * pattern->nedges;
    requires \valid_read(pattern->nodes + (0..pattern->nedges));
    requires \valid_read(pattern->edges + (0..pattern->nedges-1));
    assigns \result \from pattern, term, pattern->nodes, pattern->edges,
            pattern->nodes[0..pattern->nedges].name, pattern->edges[0..pattern->nedges-1].name; // @{
    ensures term % 2 == 0 ==> \result == pattern->nodes[term / 2].name;
    ensures term % 2 == 1 ==> \result == pattern->edges[term / 2].name;
*/
static inline const char *
exists_pattern_name(const GqlPattern *pattern, int term)
{
	return term % 2 == 0 ? pattern->nodes[term / 2].name : pattern->edges[term / 2].name;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test); // @{
    requires test->comparison == GQL_COMPARE_BOOLEAN ==> \valid_read(test->left);
    assigns \result \from test, test->comparison, test->left, test->left->row_scalar, test->left->compound; // @{
    ensures test->comparison == GQL_COMPARE_BOOLEAN && test->left->row_scalar ==>
            \result == test->left->compound;
    ensures test->comparison != GQL_COMPARE_BOOLEAN || !test->left->row_scalar ==> \result == \null;
*/
static inline const GqlScalarExpr *
boolean_program_scalar_test(const GqlTest *test)
{
	if (test->comparison == GQL_COMPARE_BOOLEAN && test->left->row_scalar)
		return test->left->compound;
	return NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->source_column == 0 ==> \valid_read(expr->path);
    assigns \result \from expr, expr->source_column, expr->element_graph, expr->path, expr->path->graph; // @{
    ensures expr->source_column == 0 ==> \result == expr->path->graph;
    ensures expr->source_column != 0 ==> \result == expr->element_graph;
*/
static inline const GqlGraphRef *
path_operand_graph(const GqlExpr *expr)
{
	return expr->source_column ? expr->element_graph : expr->path->graph;
}

// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr);
    assigns \nothing;
    ensures \result <==> expr != \null && (expr->path != \null || expr->elementwise ||
            expr->kind == GQL_EXPR_VARIABLE || expr->kind == GQL_EXPR_GROUP_ELEMENTS ||
            expr->kind == GQL_EXPR_GROUP_IDENTITY || expr->horizontal);
*/
static inline bool
mutation_witness_projection(const GqlExpr *expr)
{
	return expr != NULL && (expr->path != NULL || is_group_list(expr) || expr->horizontal);
}

/* §§14.11 and 19.4. Even a constant DISTINCT needs all earlier
 * MATCH predicates to finish, including those in a nested query. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(plan); // @{
    assigns \nothing; // @{
    ensures \result <==> plan->request_semantics && query->distinct && query->has_scalar_where &&
            !query->is_select && !query->quantified; // @{
*/
static inline bool
complete_distinct_match(const GqlQuery *query, const GqlQueryPlan *plan)
{
	return plan->request_semantics && query->distinct && query->has_scalar_where &&
		!query->is_select && !query->quantified;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(plan); // @{
    assigns \result \from plan, plan->can_warn_on_evaluation, plan->exists_row_guard; // @{
    ensures plan->can_warn_on_evaluation ==> \result == plan->exists_row_guard;
    ensures !plan->can_warn_on_evaluation ==> \result == \null;
*/
static inline const char *
exists_row_guard(const GqlQueryPlan *plan)
{
	return plan->can_warn_on_evaluation ? plan->exists_row_guard : NULL;
}

#endif
