/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_INPUT_TYPES_H
#define PG_GQL_INPUT_TYPES_H

/* Planner checks on the SQL carriers of typed GQL inputs. */

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(input); // @{
    assigns \nothing; // @{
    ensures \result <==> input->type == input_oid(WP_path_value) || input->type == input_oid(WP_typed_path_value); // @{
*/
static bool
path_column(const GqlExpr *input)
{
	return input->type == GQL_INPUT_TYPE(path_value) || input->type == GQL_INPUT_TYPE(typed_path_value);
}

// codeql[cpp/commented-out-code]
/*@ predicate node_image_type(integer t) = t == input_oid(WP_node_value) || t == input_oid(WP_typed_node_value); // @{
    predicate edge_image_type(integer t) = t == input_oid(WP_edge_value) || t == input_oid(WP_typed_edge_value); // @{
    predicate typed_image_type(integer t) =
          t == input_oid(WP_typed_node_value) || t == input_oid(WP_typed_edge_value); // @{
*/

/* A SELECT image keeps its element kind across both property formats. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures node_image_type(type) ==> \result == GQL_TYPED_NODE; // @{
    ensures !node_image_type(type) && edge_image_type(type) ==> \result == GQL_TYPED_EDGE; // @{
    ensures \result == 0 <==> !node_image_type(type) && !edge_image_type(type); // @{
*/
static uint32
element_image_family(Oid type)
{
	if (type == GQL_INPUT_TYPE(node_value) || type == GQL_INPUT_TYPE(typed_node_value))
		return GQL_TYPED_NODE;
	if (type == GQL_INPUT_TYPE(edge_value) || type == GQL_INPUT_TYPE(typed_edge_value))
		return GQL_TYPED_EDGE;
	return 0;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> typed_image_type(type); // @{
*/
static bool
typed_element_type(Oid type)
{
	return type == GQL_INPUT_TYPE(typed_node_value) || type == GQL_INPUT_TYPE(typed_edge_value);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(value); // @{
    assigns \nothing; // @{
    ensures \result <==> value->string_scalar != \null ||
            (value->bound_isnull && value->bound_type == input_oid(WP_property_scalar)); // @{
*/
static bool
value_is_framed_string(const GqlValue *value)
{
	return value->string_scalar != NULL ||
		(value->bound_isnull && value->bound_type == GQL_INPUT_TYPE(property_scalar));
}

// codeql[cpp/commented-out-code]
/*@ predicate reference_domain(integer t) =
          t >= FirstNormalObjectId && input_typtype(t) == TYPTYPE_DOMAIN &&
          (t == input_oid(WP_node_reference) || t == input_oid(WP_edge_reference)); // @{
    predicate numeric_carrier(integer t) = t == INT4OID || t == INT8OID || t == NUMERICOID || t == FLOAT8OID; // @{
    predicate scalar_carrier(integer t) =
          t == TEXTOID || t == BOOLOID || t == BYTEAOID || t == DATEOID || t == TIMEOID ||
          t == TIMETZOID || t == TIMESTAMPOID || t == TIMESTAMPTZOID || t == INTERVALOID; // @{
*/

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures reference_domain(type) ==> \result == type; // @{
    ensures !reference_domain(type) ==> \result == InvalidOid; // @{
    ensures \result != InvalidOid <==> reference_domain(type); // @{
*/
static Oid
element_reference_type(Oid type)
{
	return type >= FirstNormalObjectId && get_typtype(type) == TYPTYPE_DOMAIN &&
		(type == GQL_INPUT_TYPE(node_reference) || type == GQL_INPUT_TYPE(edge_reference)) ?
		type : InvalidOid;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures numeric_carrier(type) ==> \result == NUMERICOID; // @{
    ensures scalar_carrier(type) || reference_domain(type) ==> \result == type; // @{
    ensures !numeric_carrier(type) && !scalar_carrier(type) && !reference_domain(type) ==> \result == InvalidOid; // @{
*/
static Oid
scalar_type_family(Oid type)
{
	if (supported_numeric_type(type))
		return NUMERICOID;
	return type == TEXTOID || type == BOOLOID || type == BYTEAOID || type == DATEOID ||
		type == TIMEOID || type == TIMETZOID || type == TIMESTAMPOID ||
		type == TIMESTAMPTZOID || type == INTERVALOID ?
		type : element_reference_type(type);
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures left_family == InvalidOid || right_family == InvalidOid || left_family == right_family; // @{
*/
static void
check_scalar_comparison_types(Oid left_family, Oid right_family, int sqlstate)
{
	if (OidIsValid(left_family) && OidIsValid(right_family) && left_family != right_family)
		ereport(ERROR,
				(errcode(sqlstate),
				 errmsg("GQL comparison operands have incompatible types"),
				 sqlstate == ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION ? gql_status_detail(sqlstate) :
				 errdetail("Cannot compare %s and %s.", format_type_be(left_family), format_type_be(right_family))));
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures (left_open || right_open) && reference_domain(left) ==> left == input_oid(WP_property_scalar); // @{
    ensures (left_open || right_open) && !reference_domain(left) && reference_domain(right) ==>
            right == input_oid(WP_property_scalar); // @{
*/
static void
check_open_reference_comparison(Oid left, bool left_open, Oid right, bool right_open, int sqlstate)
{
	if (left_open || right_open)
	{
		Oid			ref = element_reference_type(left);

		if (!OidIsValid(ref))
			ref = element_reference_type(right);
		check_scalar_comparison_types(ref, GQL_INPUT_TYPE(property_scalar), sqlstate);
	}
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(operand); // @{
    assigns \nothing; // @{
    ensures family == InvalidOid || family == TEXTOID || family == BYTEAOID; // @{
*/
static void
check_string_operand(const GqlScalarExpr *operand, Oid family)
{
	if (OidIsValid(family) && family != TEXTOID && family != BYTEAOID)
		ereport(ERROR,
				(errcode(scalar_type_sqlstate(operand)),
				 errmsg("GQL string expressions require character string operands"),
				 gql_status_detail(scalar_type_sqlstate(operand))));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(plan); // @{
    assigns \nothing; // @{
    ensures \result <==> plan->compile_exists_probes && reference_domain(type); // @{
*/
static bool
boolean_program_reference_type(const GqlQueryPlan *plan, Oid type)
{
	return plan->compile_exists_probes && OidIsValid(element_reference_type(type));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(plan) && \valid_read(ref); // @{
    assigns \nothing; // @{
    ensures \result <==> ref->kind == GQL_EXPR_ELEMENT_REFERENCE && ref->source_column == 0 &&
            ref->witness_arg == 0 && plan->compile_exists_probes && reference_domain(ref->type); // @{
*/
static bool
boolean_program_reference(const GqlExpr *ref, const GqlQueryPlan *plan)
{
	return ref->kind == GQL_EXPR_ELEMENT_REFERENCE && ref->source_column == 0 &&
		ref->witness_arg == 0 && boolean_program_reference_type(plan, ref->type);
}

// codeql[cpp/commented-out-code]
/*@ predicate constant_carrier{L}(GqlQueryPlan *p, integer t) =
          t == JSONBOID || t == INT4OID || t == FLOAT8OID || t == BOOLOID ||
          t == input_oid(WP_property_scalar) || (p->compile_exists_probes && reference_domain(t)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(plan) && 1 <= argument <= plan->nargs; // @{
    requires \valid_read(plan->types+(0..plan->nargs-1)) && \valid_read(plan->nulls+(0..plan->nargs-1)); // @{
    assigns \nothing; // @{
    ensures \result <==> plan->nulls[argument-1] == 'n' || constant_carrier(plan,plan->types[argument-1]); // @{
*/
static bool
boolean_program_constant(const GqlQueryPlan *plan, int argument)
{
	int			index = argument - 1;
	Oid			type;

	Assert(argument > 0 && argument <= plan->nargs);
	type = plan->types[index];
	return plan->nulls[index] == 'n' || type == JSONBOID || type == INT4OID ||
		type == FLOAT8OID || type == BOOLOID || type == GQL_INPUT_TYPE(property_scalar) ||
		boolean_program_reference_type(plan, type);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(binding); // @{
    requires field == GQL_FIXED_PROPERTIES ==> \valid_read(binding->graph); // @{
    assigns \nothing; // @{
    ensures field == GQL_FIXED_LABEL ==> \result == (binding->node ? TEXTARRAYOID : TEXTOID); // @{
    ensures field == GQL_FIXED_PROPERTIES ==>
            \result == (binding->graph->typed_properties ? input_oid(WP_property_map) : JSONBOID); // @{
    ensures field == GQL_FIXED_INCARNATION ==> \result == UUIDOID; // @{
    ensures field == GQL_FIXED_DIRECTED ==> \result == BOOLOID; // @{
    ensures field != GQL_FIXED_LABEL && field != GQL_FIXED_PROPERTIES && field != GQL_FIXED_INCARNATION &&
            field != GQL_FIXED_DIRECTED ==> \result == graphid; // @{
*/
static Oid
exists_fixed_field_type(const GqlBinding *binding, GqlFixedField field, Oid graphid)
{
	switch (field)
	{
		case GQL_FIXED_LABEL:
			return binding->node ? TEXTARRAYOID : TEXTOID;
		case GQL_FIXED_PROPERTIES:
			return binding->graph->typed_properties ? GQL_INPUT_TYPE(property_map) : JSONBOID;
		case GQL_FIXED_INCARNATION:
			return UUIDOID;
		case GQL_FIXED_DIRECTED:
			return BOOLOID;
		default:
			return graphid;
	}
}

// codeql[cpp/commented-out-code]
/*@ logic boolean internal_frame{L}(GqlExpr *e) =
          e != \null && e->frame_projection && e->type == array_oid(input_oid(WP_property_scalar)); // @{
    predicate readable_frame{L}(GqlExpr *e) =
          (e == \null || \valid_read(e)) && (internal_frame(e) ==> alias_chain(e,2147483647)); // @{
    logic GqlScalarExpr *frame_at_origin{L}(GqlExpr *e) =
          internal_frame(e) ? alias_stage(e,2147483647)->frame_layout : (GqlScalarExpr *) \null; // @{
*/

/* Only the planner can mark an internal projection. Never infer a
 * constructor or a frame layout from a user supplied JSON object. */
// codeql[cpp/commented-out-code]
/*@ requires readable_frame(column); // @{
    assigns \result \from column, *column,
            { *alias_stage(column,i) | integer i; internal_frame(column) && 0 <= i <= 2147483647 },
            { *alias_stage(column,i)->select_input_owner | integer i; internal_frame(column) &&
              0 <= i <= 2147483647 && alias_stage(column,i)->select_input_owner != \null },
            { *alias_stage(column,i)->select_input_owner->select_input | integer i; // @{
              internal_frame(column) && 0 <= i <= 2147483647 &&
              alias_stage(column,i)->select_input_owner != \null &&
              alias_stage(column,i)->select_input_owner->select_input != \null }; // @{
    ensures !internal_frame(column) ==> \result == \null; // @{
    ensures internal_frame(column) ==> \result == alias_stage(column,2147483647)->frame_layout; // @{
    ensures \result == frame_at_origin(column); // @{
*/
static const GqlScalarExpr *
framed_constructor(const GqlExpr *column)
{
	const GqlExpr *origin;

	if (!column || !column->frame_projection ||
		column->type != get_array_type(GQL_INPUT_TYPE(property_scalar)))
		return NULL;
	origin = projection_origin(column);
	return origin->frame_layout;
}

// codeql[cpp/commented-out-code]
/*@ requires readable_frame(expr); // @{
    requires frame_at_origin(expr) != \null ==> \valid_read(frame_at_origin(expr)); // @{
    assigns \result \from expr,*expr,
            { *l | GqlScalarExpr *l; l == frame_at_origin(expr) && l != \null },
            { *alias_stage(e,i) | GqlExpr *e, integer i; // @{
              e == expr && internal_frame(e) && 0 <= i <= 2147483647 },
            { *alias_stage(e,i)->select_input_owner | GqlExpr *e, integer i; // @{
              e == expr && internal_frame(e) && 0 <= i <= 2147483647 && alias_stage(e,i)->select_input_owner != \null },
            { *alias_stage(e,i)->select_input_owner->select_input | GqlExpr *e, integer i; // @{
              e == expr && internal_frame(e) && 0 <= i <= 2147483647 &&
              alias_stage(e,i)->select_input_owner != \null && alias_stage(e,i)->select_input_owner->select_input != \null }; // @{
    ensures \result != \null <==> frame_at_origin(expr) != \null && frame_at_origin(expr)->alternate_frame != \null; // @{
    ensures \result != \null ==> \result == frame_at_origin(expr); // @{
*/
static const GqlScalarExpr *
variant_order_layout(const GqlExpr *expr)
{
	const GqlScalarExpr *layout = framed_constructor(expr);

	return layout && layout->alternate_frame ? layout : NULL;
}

/* Computed keys have no projection column. For a direct alias the
 * projected rows keep the original frame in cN alongside sortN. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(key) && \valid_read(plan); // @{
    requires 1 <= key->column <= type_count(plan->result_inputs) ==>
             readable_frame(projection_at(plan->result_inputs,key->column-1)); // @{
    assigns \result \from key,*key,plan,plan->result_inputs,
            { *e | GqlExpr *e; e == projection_at(plan->result_inputs,key->column-1) && e != \null },
            { *alias_stage(e,i) | GqlExpr *e, integer i; // @{
              e == projection_at(plan->result_inputs,key->column-1) && internal_frame(e) && 0 <= i <= 2147483647 },
            { *alias_stage(e,i)->select_input_owner | GqlExpr *e, integer i; // @{
              e == projection_at(plan->result_inputs,key->column-1) && internal_frame(e) && 0 <= i <= 2147483647 && alias_stage(e,i)->select_input_owner != \null },
            { *alias_stage(e,i)->select_input_owner->select_input | GqlExpr *e, integer i; // @{
              e == projection_at(plan->result_inputs,key->column-1) && internal_frame(e) && 0 <= i <= 2147483647 &&
              alias_stage(e,i)->select_input_owner != \null && alias_stage(e,i)->select_input_owner->select_input != \null }; // @{
    ensures key->column <= 0 || key->column > type_count(plan->result_inputs) ==> \result == \null; // @{
    ensures 1 <= key->column <= type_count(plan->result_inputs) ==>
            \result == frame_at_origin(projection_at(plan->result_inputs,key->column-1)); // @{
*/
static const GqlScalarExpr *
projected_order_frame(const GqlOrderKey *key, const GqlQueryPlan *plan)
{
	return key->column > 0 && key->column <= list_length(plan->result_inputs) ?
		framed_constructor(resolved_order_key(key, plan)) : NULL;
}

// codeql[cpp/commented-out-code]
/*@ predicate readable_image{L}(GqlExpr *e) =
          (e == \null || \valid_read(e)) &&
          (uses_element_graph(e) ==> \valid_read(e->element_graph)) &&
          (uses_path_graph(e) ==> \valid_read(e->path) &&
           (e->path->graph != \null ==> \valid_read(e->path->graph))); // @{
    predicate typed_graph_image{L}(GqlExpr *e) =
          (uses_element_graph(e) && e->element_graph->typed_properties) ||
          (uses_path_graph(e) && e->path->graph != \null && e->path->graph->typed_properties); // @{
    predicate vertical_item{L}(GqlExpr *e) = e->kind == GQL_EXPR_AGGREGATE && !e->horizontal; // @{
    predicate readable_result_image{L}(GqlExpr *e) =
          \valid_read(e) && readable_image(e) && (vertical_item(e) ==> readable_image(e->operand)); // @{
    predicate typed_item{L}(GqlExpr *e) =
          e != \null && ((e->kind == GQL_EXPR_ELEMENT && typed_graph_image(e)) ||
                         (e->kind == GQL_EXPR_SOURCE_COLUMN && typed_image_type(e->type))); // @{
    predicate typed_output{L}(GqlExpr *e) =
          (!vertical_item(e) && typed_item(e)) ||
          (vertical_item(e) && (e->aggregate == GQL_AGG_MIN || e->aggregate == GQL_AGG_MAX) && typed_item(e->operand)); // @{
    predicate image_key{L}(GqlExpr *e) =
          (e->element_graph != \null && (e->kind == GQL_EXPR_COMPOUND || e->kind == GQL_EXPR_AGGREGATE)) ||
          typed_output(e) || typed_graph_image(e); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires readable_result_image(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> typed_output(expr); // @{
    ensures vertical_item(expr) && expr->aggregate != GQL_AGG_MIN && expr->aggregate != GQL_AGG_MAX ==> !\result; // @{
*/
static bool
typed_element_result(const GqlExpr *expr)
{
	const GqlExpr *input = gql_projection_input(expr);

	/* An element operand does not imply an element result. In particular,
	 * COUNT must reach emit_result_expr even when the input is an image. */
	return input != NULL && (!gql_is_vertical_aggregate(expr) ||
							 (expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX)) &&
		((input->kind == GQL_EXPR_ELEMENT && typed_image(input)) ||
		 (input->kind == GQL_EXPR_SOURCE_COLUMN && typed_element_type(input->type)));
}

// codeql[cpp/commented-out-code]
/*@ requires readable_result_image(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> image_key(expr); // @{
*/
static bool
distinct_image_key(const GqlExpr *expr)
{
	return deferred_element_result(expr) || typed_element_result(expr) || typed_image(expr);
}

// codeql[cpp/commented-out-code]
/*@ predicate typed_order_column{L}(List *keys, List *items, integer i) =
          1 <= sort_key_at(keys,i)->column <= type_count(items) &&
          typed_output(projection_at(items,sort_key_at(keys,i)->column-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ predicate no_ordered_images{L}(List *keys, List *m, integer n) =
          n <= 0 || (!typed_order_column(keys,m,n-1) && no_ordered_images(keys,m,n-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires 0 <= type_count(query->result_page.order_by) <= 2147483647; // @{
    requires \forall integer j; 0 <= j < type_count(query->result_page.order_by) ==>
             \valid_read(sort_key_at(query->result_page.order_by,j)); // @{
    requires \forall integer j; 0 <= j < type_count(query->projections) ==>
             readable_result_image(projection_at(query->projections,j)); // @{
    assigns \nothing; // @{
    ensures !\result ==> no_ordered_images(query->result_page.order_by,query->projections,
                                         type_count(query->result_page.order_by)); // @{
    ensures \result ==> (\exists integer j; 0 <= j < type_count(query->result_page.order_by) &&
            typed_order_column(query->result_page.order_by,query->projections,j)); // @{
*/
static __attribute__((unused)) bool
has_typed_element_order(const GqlQuery *query) // lgtm[cpp/unused-static-function]
{
	ListCell   *cell;

	/*@ loop invariant 0 <= cell_index <= type_count(query->result_page.order_by);
	    loop invariant no_ordered_images(query->result_page.order_by,query->projections,cell_index);
	    loop assigns cell,cell_index;
	    loop variant type_count(query->result_page.order_by)-cell_index;
	*/
	foreach(cell, query->result_page.order_by)
	{
		const GqlOrderKey *key = lfirst(cell);

		if (key->column > 0 && key->column <= list_length(query->projections) &&
			typed_element_result(list_nth(query->projections, key->column - 1)))
			return true;
		//@ assert !typed_order_column(query->result_page.order_by,query->projections,cell_index);
		//@ assert no_ordered_images(query->result_page.order_by,query->projections,cell_index+1);
	}
	return false;
}

#endif
