/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_BINDING_CHECKS_H
#define PG_GQL_BINDING_CHECKS_H

/* Input visibility, predicate evaluation and the working page. */

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(node); // @{
    assigns \nothing; // @{
    ensures \result <==> node->predicate != \null || node->labels.expr != \null || node->labels.names != \null; // @{
*/
static bool
has_node_filter(const GqlNodePattern *node)
{
	return has_label_filter(&node->labels) || node->predicate != NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(edge); // @{
    assigns \nothing; // @{
    ensures \result <==> edge->predicate != \null || edge->labels.expr != \null || edge->labels.names != \null; // @{
*/
static bool
has_edge_filter(const GqlEdgePattern *edge)
{
	return has_label_filter(&edge->labels) || edge->predicate != NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && (expr->kind == GQL_SCALAR_CASE ||
            expr->kind == GQL_SCALAR_SIMPLE_CASE || expr->kind == GQL_SCALAR_COALESCE ||
            expr->kind == GQL_SCALAR_NULLIF); // @{
*/
static bool
conditional_operand(const GqlScalarExpr *expr)
{
	return expr && (is_choice(expr) || expr->kind == GQL_SCALAR_NULLIF);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->horizontal ==> \valid_read(expr->operand); // @{
    requires expr->repeat != \null ==> \valid_read(expr->repeat); // @{
    assigns \nothing; // @{
    ensures \result <==> (expr->repeat != \null && expr->repeat->parent != \null) ||
            (expr->horizontal ? (expr->operand->group_broadcasts != \null ||
             type_count(expr->operand->group_members) > 1) :
            (expr->group_broadcasts != \null || type_count(expr->group_members) > 1)); // @{
*/
static bool
needs_dedicated_group_witness(const GqlExpr *expr)
{
	return compound_group_broadcasts(expr) != NIL || list_length(compound_group_members(expr)) > 1 ||
		(expr->repeat != NULL && expr->repeat->parent != NULL);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(test) && \valid_read(test->left); // @{
    requires test->right_expr != \null ==> \valid_read(test->right_expr); // @{
    assigns \nothing; // @{
    ensures \result <==> (test->comparison == GQL_COMPARE_BOOLEAN && test->left->kind != GQL_EXPR_LABELED) ||
            test->left->kind == GQL_EXPR_COMPOUND || test->left->kind == GQL_EXPR_EXISTS ||
            (test->right_expr != \null && (test->right_expr->kind == GQL_EXPR_COMPOUND ||
             test->right_expr->kind == GQL_EXPR_EXISTS)); // @{
*/
static bool
extended_predicate_test(const GqlTest *test)
{
	return scalar_boolean_test(test) || test->left->kind == GQL_EXPR_COMPOUND ||
		test->left->kind == GQL_EXPR_EXISTS ||
		(test->right_expr != NULL &&
		 (test->right_expr->kind == GQL_EXPR_COMPOUND || test->right_expr->kind == GQL_EXPR_EXISTS));
}

// codeql[cpp/commented-out-code]
/*@ predicate cast_property{L}(GqlExpr *e) =
      e != \null && e->kind == GQL_EXPR_PROPERTY && e->type != 0 && e->type != JSONBOID; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(test); // @{
    requires test->left != \null ==> \valid_read(test->left); // @{
    requires test->right_expr != \null ==> \valid_read(test->right_expr); // @{
    requires query->npatterns == 1 ==> \valid_read(query->patterns); // @{
    assigns \nothing; // @{
    ensures \result <==> (cast_property(test->left) || cast_property(test->right_expr)) &&
            (query->npatterns != 1 || query->patterns[0].nedges != 0); // @{
*/
static bool
test_needs_deferred_cast(const GqlQuery *query, const GqlTest *test)
{
	return needs_deferred_property_cast(query, test->left) ||
		needs_deferred_property_cast(query, test->right_expr);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(plan); // @{
    assigns \nothing; // @{
    ensures \result <==> query->has_hybrid_result || query->has_result_exists ||
            plan->deferred_result_inputs != \null || query->has_deferred_sort_keys || query->batched_input_order; // @{
*/
static bool
needs_fixed_result_fields(const GqlQuery *query, const GqlQueryPlan *plan)
{
	return result_uses_binding_aliases(query, plan) ||
		query->has_deferred_sort_keys || query->batched_input_order;
}

/* Literal and parameter counts can be read before resolution, so a
 * deferred count error keeps its evaluation order. A source count
 * must consume the material table bound to this clause when emitted. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(count) && \valid_read(window); // @{
    requires count->sites != \null ==> \valid_read(count->sites); // @{
    assigns \nothing; // @{
    ensures count->sites != \null ==> (offset ? count->sites->offset_result : count->sites->limit_result)
            == count->sites->input.table; // @{
    ensures \result == (offset ? window->offset : window->limit); // @{
*/
static int64
page_bound(const GqlPageCount *count, const GqlResultWindow *window, bool offset)
{
	const GqlPageSites *sites = count->sites;

	if (sites && (offset ? sites->offset_result : sites->limit_result) != sites->input.table)
		elog(ERROR, "inconsistent GQL page input type");
	return offset ? window->offset : window->limit;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(key); // @{
    requires plan != \null ==> \valid_read(plan) && 1 <= key->column <= type_count(plan->result_inputs); // @{
    assigns \result \from key, key->expr, key->column, plan, plan->result_inputs; // @{
    ensures plan == \null ==> \result == key->expr; // @{
    ensures plan != \null ==> \result == projection_at(plan->result_inputs,key->column-1); // @{
*/
static const GqlExpr *
resolved_order_key(const GqlOrderKey *key, const GqlQueryPlan *plan)
{
	return plan == NULL ? key->expr : list_nth(plan->result_inputs, key->column - 1);
}

// codeql[cpp/commented-out-code]
/*@ predicate property_input{L}(GqlExpr *e) =
      e != \null && e->kind == GQL_EXPR_PROPERTY && !e->elementwise && !e->map_property; // @{
    predicate check_input{L}(GqlExpr *e) =
      !e->deferred_sort_key && (e->kind == GQL_EXPR_AGGREGATE && !e->horizontal ?
      property_input(e->operand) : property_input(e)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \forall integer i; 0 <= i < type_count(inputs) ==> \valid_read(projection_at(inputs,i)); // @{
    requires \forall integer i; 0 <= i < type_count(inputs) && projection_at(inputs,i)->kind == GQL_EXPR_AGGREGATE &&
             !projection_at(inputs,i)->horizontal && projection_at(inputs,i)->operand != \null ==>
             \valid_read(projection_at(inputs,i)->operand); // @{
    assigns \nothing; // @{
    ensures \result <==> (\exists integer i; 0 <= i < type_count(inputs) && check_input(projection_at(inputs,i))); // @{
*/
static bool
result_inputs_require_property_checks(const List *inputs)
{
	int			n = list_length(inputs);

	/*@ loop invariant 0 <= i <= n == type_count(inputs);
	    loop invariant \forall integer j; 0 <= j < i ==> !check_input(projection_at(inputs,j));
	    loop assigns i;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlExpr *expr = list_nth(inputs, i);
		const GqlExpr *input = gql_projection_input(expr);

		if (!expr->deferred_sort_key && input != NULL &&
			input->kind == GQL_EXPR_PROPERTY && !input->elementwise &&
			!input->map_property)
			return true;
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(bindings); // @{
    requires query->nmatch_clauses >= 0; // @{
    requires query->nmatch_clauses > 0 && query->active_pattern >= 0 && bindings->visible_pattern_end == 0 ==>
             \valid_read(query->match_clauses+(0..query->nmatch_clauses-1)) &&
             query->active_pattern < query->match_clauses[query->nmatch_clauses-1].end; // @{
    assigns \nothing; // @{
    ensures bindings->visible_pattern_end != 0 ==> \result == bindings->visible_pattern_end; // @{
    ensures bindings->visible_pattern_end == 0 && (query->nmatch_clauses == 0 || query->active_pattern < 0) ==>
            \result == query->npatterns; // @{
    ensures bindings->visible_pattern_end == 0 && query->nmatch_clauses != 0 && query->active_pattern >= 0 ==>
            (\exists integer i; 0 <= i < query->nmatch_clauses && \result == query->match_clauses[i].end &&
             query->active_pattern < \result && (i == 0 || query->match_clauses[i-1].end <= query->active_pattern)); // @{
*/
static int
exists_ambient_pattern_end(const GqlQuery *query, const GqlBindings *bindings)
{
	if (bindings->visible_pattern_end != 0)
		return bindings->visible_pattern_end;
	return query->nmatch_clauses != 0 && query->active_pattern >= 0 ?
		query->match_clauses[match_clause_index(query, query->active_pattern)].end : query->npatterns;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(left) && \valid_read(right); // @{
    requires valid_read_string(left->label) && valid_read_string(right->label); // @{
    assigns \nothing; // @{
    ensures \result == key_cmp(left->label,right->label); // @{
*/
static int
compare_binding_names(const ListCell *left, const ListCell *right)
{
	return strcmp(lfirst(left), lfirst(right));
}

// codeql[cpp/commented-out-code]
/*@ predicate readable_pattern_bitmap{L}(GqlBinding *b) =
        \valid_read(b) && 0 <= b->first_pattern &&
        (\forall integer i; 0 <= i <= 2147483647 && b->patterns != \null && pattern_bit(b->patterns,i) ==>
         i <= 2147483647-b->first_pattern); // @{
    predicate bound_in_pattern{L}(GqlBinding *b, integer index) =
        b->first_pattern <= index <= 2147483647 && b->patterns != \null &&
        pattern_bit(b->patterns,index-b->first_pattern); // @{
    predicate bound_between{L}(GqlBinding *b, integer first, integer end) =
        \exists integer i; first <= i < end && bound_in_pattern(b,i); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires readable_pattern_bitmap(binding) && previous >= -1; // @{
    assigns \nothing; // @{
    ensures \result == -1 || (\result > previous && bound_in_pattern(binding,\result)); // @{
    ensures \forall integer i; previous < i && bound_in_pattern(binding,i) ==> 0 <= \result <= i; // @{
*/
static int
next_binding_pattern(const GqlBinding *binding, int previous)
{
	int			pattern = bms_next_member(binding->patterns, Max(-1, previous - binding->first_pattern));

	return pattern < 0 ? -1 : binding->first_pattern + pattern;
}

// codeql[cpp/commented-out-code]
/*@ requires readable_pattern_bitmap(binding) && first >= 0; // @{
    assigns \nothing; // @{
    ensures \result <==> bound_between(binding,first,end); // @{
*/
static bool
binding_in_pattern_range(const GqlBinding *binding, int first, int end)
{
	int			pattern = next_binding_pattern(binding, first - 1);

	return pattern >= 0 && pattern < end;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(binding) && binding->first_pattern >= 0; // @{
    assigns \nothing; // @{
    ensures \result <==> bound_in_pattern(binding,pattern); // @{
*/
static bool
binding_in_pattern(const GqlBinding *binding, int pattern)
{
	return pattern >= binding->first_pattern && bms_is_member(pattern - binding->first_pattern, binding->patterns);
}

// codeql[cpp/commented-out-code]
/*@ requires readable_pattern_bitmap(binding); // @{
    requires \valid_read(query) && 0 <= clause < query->nmatch_clauses; // @{
    requires \valid_read(query->match_clauses+(0..clause)); // @{
    requires clause > 0 ==> query->match_clauses[clause-1].end >= 0; // @{
    assigns \nothing; // @{
    ensures \result <==> bound_between(binding,clause == 0 ? 0 : query->match_clauses[clause-1].end,
                                        query->match_clauses[clause].end); // @{
*/
static bool
binding_in_clause(const GqlQuery *query, const GqlBinding *binding, int clause)
{
	int			first = clause == 0 ? 0 : query->match_clauses[clause - 1].end;

	return binding_in_pattern_range(binding, first, query->match_clauses[clause].end);
}

#endif
