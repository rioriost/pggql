/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RESULT_CHECKS_H
#define PG_GQL_RESULT_CHECKS_H

/* Static result decisions for expressions and NEXT inputs. */

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->left != \null && expr->right == \null &&
            expr->arithmetic_steps == \null &&
            (expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT); // @{
*/
static bool
monadic_sign(const GqlScalarExpr *expr)
{
	return expr->left && !expr->right && !expr->arithmetic_steps &&
		(expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT);
}

/* §§20.23–20.24. A property_scalar carries strings containing U+0000
 * and open graph inputs. It is not the type of a character result. */
// codeql[cpp/commented-out-code]
/*@ requires expr != \null ==> \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr != \null && !expr->byte_string_trim &&
            (expr->kind == GQL_SCALAR_CONCAT || expr->kind == GQL_SCALAR_NORMALIZE ||
             expr->kind == GQL_SCALAR_UPPER || expr->kind == GQL_SCALAR_LOWER ||
             expr->kind == GQL_SCALAR_LEFT || expr->kind == GQL_SCALAR_RIGHT ||
             expr->kind == GQL_SCALAR_TRIM); // @{
*/
static bool
character_result(const GqlScalarExpr *expr)
{
	if (!expr || expr->byte_string_trim)
		return false;
	switch (expr->kind)
	{
		case GQL_SCALAR_CONCAT:
		case GQL_SCALAR_NORMALIZE:
		case GQL_SCALAR_UPPER:
		case GQL_SCALAR_LOWER:
		case GQL_SCALAR_LEFT:
		case GQL_SCALAR_RIGHT:
		case GQL_SCALAR_TRIM:
			return true;
		default:
			return false;
	}
}

// codeql[cpp/commented-out-code]
/*@ predicate field_result{L}(GqlValueType *r, char *key, GqlValueType *t) =
      (!closed_row(r) ==> t == \null) &&
      (closed_row(r) ==> (t == \null <==> field_miss(r->fields,key)) &&
        (\forall integer i; field_hit(r->fields,key,i) ==> t == record_field(r->fields,i)->type)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ predicate eligible_column{L}(GqlExpr *e) =
      e->kind == GQL_EXPR_SOURCE_COLUMN ||
      (e->kind == GQL_EXPR_PROPERTY && e->property != \null && (e->type == JSONBOID || e->cast_source_column)); // @{
    predicate published_input{L}(GqlExpr *e) =
      eligible_column(e) && e->variable != \null && e->select_input_owner != \null &&
      e->select_input_owner->select_input != \null && e->select_input_owner->select_input->sites != \null &&
      e->select_input_owner->select_input->sites->composite.output.table != \null; // @{
    logic GqlValueType *published_row{L}(GqlExpr *e) =
      e->select_input_owner->select_input->sites->composite.output.table->element; // @{
    predicate searchable_row{L}(GqlValueType *r, char *name) =
      (r == \null || \valid_read(r)) &&
      (closed_row(r) ==> valid_read_string(name) && named_fields(r->fields) && comparison_order(r->fields,name)); // @{
    predicate lookup_context{L}(GqlValueType *r, char *key, char *property) =
      searchable_row(r,key) &&
      (property != \null && closed_row(r) ==> (\forall integer i; // @{
        field_hit(r->fields,key,i) ==> searchable_row(record_field(r->fields,i)->type,property))); // @{
    predicate accessible_input{L}(GqlExpr *e) =
      \valid_read(e) &&
      (e->select_input_owner != \null ==> \valid_read(e->select_input_owner)) &&
      (e->select_input_owner != \null && e->select_input_owner->select_input != \null ==>
        \valid_read(e->select_input_owner->select_input) &&
        (e->select_input_owner->select_input->sites != \null ==> \valid_read(e->select_input_owner->select_input->sites))) &&
      (published_input(e) ==> \valid_read(e->select_input_owner->select_input->sites->composite.output.table)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires lookup_context(row,variable,property); // @{
    assigns \result \from row, *row, variable, property,
            { *record_field(row->fields,i)->type | integer i; closed_row(row) && field_hit(row->fields,variable,i) }; // @{
    ensures property == \null ==> field_result(row,variable,\result); // @{
    ensures !closed_row(row) || field_miss(row->fields,variable) ==> \result == \null; // @{
    ensures property != \null && closed_row(row) ==> (\forall integer i; field_hit(row->fields,variable,i) ==>
            field_result(record_field(row->fields,i)->type,property,\result)); // @{
*/
static GqlValueType *
source_row_lookup(const GqlValueType *row, const char *variable, const char *property)
{
	GqlValueType *column = gql_closed_field_type(row, variable);

	//@ assert field_result(row,variable,column);
	if (property && column)
	{
		GqlValueType *field;

		//@ assert closed_row(row);
		//@ assert \exists integer i; field_hit(row->fields,variable,i) && record_field(row->fields,i)->type == column;
		//@ assert searchable_row(column,property);
		field = gql_closed_field_type(column, property);
		//@ assert field_result(column,property,field);
		//@ assert \forall integer i; field_hit(row->fields,variable,i) ==> record_field(row->fields,i)->type == column;
		/*@ assert property != \null && closed_row(row) ==> (\forall integer i;
		          field_hit(row->fields,variable,i) ==> field_result(record_field(row->fields,i)->type,property,field)); */
		return field;
	}
	//@ assert property != \null ==> column == \null;
	//@ assert column == \null && closed_row(row) ==> field_miss(row->fields,variable);
	/*@ assert property != \null && closed_row(row) ==> (\forall integer i;
	          field_hit(row->fields,variable,i) ==> field_result(record_field(row->fields,i)->type,property,column)); */
	return column;
}

/* NEXT transports numeric and constructed values as JSONB. Read the
 * logical column type, including the result of a conjunction, without
 * sampling the selected row or inspecting an unreached CASE arm. */
// codeql[cpp/commented-out-code]
/*@ requires accessible_input(ref); // @{
    assigns \result \from ref,*ref,*ref->select_input_owner,*ref->select_input_owner->select_input,
            *ref->select_input_owner->select_input->sites,
            *ref->select_input_owner->select_input->sites->composite.output.table; // @{
    ensures !published_input(ref) ==> \result == \null; // @{
    ensures published_input(ref) ==> \result == published_row(ref); // @{
*/
static GqlValueType *
source_column_row(const GqlExpr *ref)
{
	const GqlQuery *input;

	if ((ref->kind != GQL_EXPR_SOURCE_COLUMN &&
		 !(ref->kind == GQL_EXPR_PROPERTY && ref->property &&
		   (ref->type == JSONBOID || ref->cast_source_column))) ||
		!ref->variable || !ref->select_input_owner || !ref->select_input_owner->select_input)
		return NULL;
	input = ref->select_input_owner->select_input;
	if (!input->sites || !input->sites->composite.output.table)
		return NULL;
	return input->sites->composite.output.table->element;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(ref) && \valid_read(binding) && \separated(ref,binding); // @{
    assigns ref->kind, ref->type, ref->element_node; // @{
    assigns ref->element_graph \from binding, binding->graph; // @{
    ensures ref->kind == GQL_EXPR_ELEMENT_REFERENCE && ref->type == type; // @{
    ensures ref->element_graph == binding->graph && ref->element_node == binding->node; // @{
*/
static void
set_matched_reference(GqlExpr *ref, const GqlBinding *binding, Oid type)
{
	ref->kind = GQL_EXPR_ELEMENT_REFERENCE;
	ref->type = type;
	ref->element_graph = binding->graph;
	ref->element_node = binding->node;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(expr); // @{
    requires \forall integer i; 0 <= i < type_count(query->result_page.order_by) ==>
             \valid_read(sort_key_at(query->result_page.order_by,i)); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->element_graph != \null &&
            (expr->kind == GQL_EXPR_COMPOUND || (expr->kind == GQL_EXPR_AGGREGATE &&
             (expr->horizontal || query->grouping == GQL_GROUP_NONE))) &&
            (query->distinct || (\exists integer i; 0 <= i < type_count(query->result_page.order_by) &&
             orders_item(sort_key_at(query->result_page.order_by,i),query->projections,expr))); // @{
*/
static bool
keyed_deferred_element_result(const GqlQuery *query, const GqlExpr *expr)
{
	/* Group extrema must be reduced before the referenced image can
	 * be hydrated. Their sort and DISTINCT keys use the reduced ID. */
	return deferred_element_result(expr) &&
		!(query->grouping != GQL_GROUP_NONE && gql_is_vertical_aggregate(expr)) &&
		(query->distinct || ordered_result_item(query, expr));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(left) && \valid_read(right); // @{
    requires left->expr == \null && right->expr == \null && type_count(left->names) == 1 && type_count(right->names) == 1 ==>
             valid_read_string(label_at(left->names,0)) && valid_read_string(label_at(right->names,0)); // @{
    assigns \nothing; // @{
    ensures \result <==> left->expr == \null && right->expr == \null &&
            type_count(left->names) == 1 && type_count(right->names) == 1 &&
            key_cmp(label_at(left->names,0),label_at(right->names,0)) == 0; // @{
*/
static bool
same_single_label(const GqlLabelFilter *left, const GqlLabelFilter *right)
{
	return left->expr == NULL && right->expr == NULL &&
		list_length(left->names) == 1 && list_length(right->names) == 1 &&
		strcmp(linitial(left->names), linitial(right->names)) == 0;
}

// codeql[cpp/commented-out-code]
/*@ logic char *column_property{L}(GqlExpr *e) = e->kind == GQL_EXPR_PROPERTY ? e->property : (char *) \null; // @{
    predicate input_available{L}(GqlExpr *e) = published_input(e) && published_row(e) != \null; // @{
    predicate first_selection{L}(GqlExpr *e, GqlValueType *t) =
      input_available(e) && column_property(e) == \null ==> field_result(published_row(e),e->variable,t); // @{
    predicate null_selection{L}(GqlExpr *e, GqlValueType *t) =
      !input_available(e) || !closed_row(published_row(e)) || field_miss(published_row(e)->fields,e->variable) ==> t == \null; // @{
    predicate nested_selection{L}(GqlExpr *e, GqlValueType *t) =
      input_available(e) && column_property(e) != \null && closed_row(published_row(e)) ==>
      (\forall integer i; field_hit(published_row(e)->fields,e->variable,i) ==>
       field_result(record_field(published_row(e)->fields,i)->type,column_property(e),t)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires accessible_input(ref); // @{
    requires input_available(ref) ==> lookup_context(published_row(ref),ref->variable,column_property(ref)); // @{
    assigns \result \from ref,*ref,*ref->select_input_owner,*ref->select_input_owner->select_input,
            *ref->select_input_owner->select_input->sites,
            *ref->select_input_owner->select_input->sites->composite.output.table,
            *published_row(ref),
            { *record_field(published_row(ref)->fields,i)->type | integer i; // @{
              input_available(ref) && closed_row(published_row(ref)) && field_hit(published_row(ref)->fields,ref->variable,i) }; // @{
    ensures first_selection(ref,\result); // @{
    ensures null_selection(ref,\result); // @{
    ensures nested_selection(ref,\result); // @{
*/
static GqlValueType *
source_column_descriptor(const GqlExpr *ref)
{
	GqlValueType *row = source_column_row(ref);
	const char *property;
	GqlValueType *type;

	if (!row)
	{
		//@ assert !input_available(ref);
		return NULL;
	}
	//@ assert input_available(ref);
	//@ assert row == published_row(ref);
	property = ref->kind == GQL_EXPR_PROPERTY ? ref->property : NULL;
	//@ assert property == column_property(ref);
	//@ assert lookup_context(row,ref->variable,property);
	type = source_row_lookup(row, ref->variable, property);
	//@ assert !closed_row(row) || field_miss(row->fields,ref->variable) ==> type == \null;
	/*@ assert property != \null && closed_row(row) ==> (\forall integer i;
	          field_hit(row->fields,ref->variable,i) ==> field_result(record_field(row->fields,i)->type,property,type)); */
	//@ assert first_selection(ref,type);
	//@ assert !closed_row(published_row(ref)) || field_miss(published_row(ref)->fields,ref->variable) ==> type == \null;
	/*@ assert column_property(ref) != \null && closed_row(published_row(ref)) ==> (\forall integer i;
	          field_hit(published_row(ref)->fields,ref->variable,i) ==>
	          field_result(record_field(published_row(ref)->fields,i)->type,column_property(ref),type)); */
	//@ assert null_selection(ref,type);
	//@ assert nested_selection(ref,type);
	return type;
}

// codeql[cpp/commented-out-code]
/*@ predicate follows_source{L}(GqlExpr *e) =
      e->kind == GQL_EXPR_SOURCE_COLUMN && e->source_column > 0 && !e->cast_source_column &&
      e->select_input_owner != \null && e->select_input_owner->select_input != \null &&
      e->select_input_owner->select_input->composite_steps == \null &&
      e->source_column <= type_count(e->select_input_owner->select_input->projections); // @{
*/

/* Trace an unconverted column only across an unambiguous producer. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->select_input_owner != \null ==> \valid_read(expr->select_input_owner); // @{
    requires expr->select_input_owner != \null && expr->select_input_owner->select_input != \null ==>
             \valid_read(expr->select_input_owner->select_input); // @{
    assigns \result \from expr,*expr,*expr->select_input_owner,*expr->select_input_owner->select_input; // @{
    ensures !follows_source(expr) ==> \result == \null; // @{
    ensures follows_source(expr) ==> \result ==
            projection_at(expr->select_input_owner->select_input->projections,expr->source_column-1); // @{
*/
static const GqlExpr *
source_projection(const GqlExpr *expr)
{
	const GqlQuery *input;

	if (expr->kind != GQL_EXPR_SOURCE_COLUMN || expr->source_column <= 0 ||
		expr->cast_source_column || !expr->select_input_owner)
		return NULL;
	input = expr->select_input_owner->select_input;
	if (!input || input->composite_steps || expr->source_column > list_length(input->projections))
		return NULL;
	return list_nth(input->projections, expr->source_column - 1);
}

// codeql[cpp/commented-out-code]
/*@ predicate scalar_allowed{L}(GqlExpr *e, GqlValueType *t) =
      t != \null && (numeric_family(t->family) ||
                     (e->kind == GQL_EXPR_SOURCE_COLUMN && (t->family == GQL_TYPED_BOOL || t->family == GQL_TYPED_STRING))); // @{
*/

/* An alias can have a static scalar type even in a JSONB column.
 * Preserve its partition in a heterogeneous CASE or COALESCE. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(ref); // @{
    requires source != \null ==> \valid_read(&source->family); // @{
    assigns \result \from ref,ref->kind,source,source->family; // @{
    ensures scalar_allowed(ref,source) ==> \result == source; // @{
    ensures !scalar_allowed(ref,source) ==> \result == \null; // @{
*/
static const GqlValueType *
static_scalar_source(const GqlExpr *ref, const GqlValueType *source)
{
	/* A closed record field has the same numeric descriptor as an
	 * alias of that field. Open properties retain their tagged carrier. */
	if (source && (gql_is_numeric_family(source->family) ||
				  (ref->kind == GQL_EXPR_SOURCE_COLUMN &&
				   (source->family == GQL_TYPED_BOOL || source->family == GQL_TYPED_STRING))))
		return source;
	return NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(ref); // @{
    requires source != \null ==> \valid_read(&source->family); // @{
    assigns \result \from ref,ref->kind,source,source->family; // @{
    ensures source != \null && numeric_family(source->family) ==> \result == source; // @{
    ensures source == \null || !numeric_family(source->family) ==> \result == \null; // @{
*/
static const GqlValueType *
numeric_source_column(const GqlExpr *ref, const GqlValueType *source)
{
	const GqlValueType *field = static_scalar_source(ref, source);

	return field && gql_is_numeric_family(field->family) ? field : NULL;
}

typedef enum GqlExpressionUse
{
	GQL_USE_OPERAND,
	GQL_USE_PROJECTION,
	GQL_USE_OPEN_SCALAR			/* A consumer that handles dynamic scalar kinds. */
} GqlExpressionUse;

/* §20.8 GR 4 b. Keep the selected number tagged until the outer
 * explicit CAST receives the CASE result. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr) && \valid_read(expr->left); // @{
    assigns \nothing; // @{
    ensures \result <==> (expr->explicit_cast && (expr->type == NUMERICOID || expr->type == FLOAT8OID) &&
            (expr->left->kind == GQL_SCALAR_CASE || expr->left->kind == GQL_SCALAR_SIMPLE_CASE)); // @{
*/
static bool
numeric_case_cast(const GqlScalarExpr *expr)
{
	return expr->explicit_cast && (expr->type == NUMERICOID || expr->type == FLOAT8OID) &&
		(expr->left->kind == GQL_SCALAR_CASE || expr->left->kind == GQL_SCALAR_SIMPLE_CASE);
}

// codeql[cpp/commented-out-code]
/*@ predicate open_pair(integer k) =
      k == GQL_SCALAR_ADD || k == GQL_SCALAR_SUBTRACT || k == GQL_SCALAR_MULTIPLY ||
      k == GQL_SCALAR_DIVIDE || k == GQL_SCALAR_NUMERIC_FUNC || k == GQL_SCALAR_COMPARE ||
      k == GQL_SCALAR_CONCAT || k == GQL_SCALAR_TRIM || k == GQL_SCALAR_LEFT || k == GQL_SCALAR_RIGHT ||
      k == GQL_SCALAR_AND || k == GQL_SCALAR_OR || k == GQL_SCALAR_XOR || k == GQL_SCALAR_CASE ||
      k == GQL_SCALAR_SIMPLE_CASE || k == GQL_SCALAR_COALESCE || k == GQL_SCALAR_NULLIF; // @{
    predicate open_left(integer k) =
      k == GQL_SCALAR_NORMALIZE || k == GQL_SCALAR_NORMALIZED || k == GQL_SCALAR_CHAR_LENGTH ||
      k == GQL_SCALAR_BYTE_LENGTH || k == GQL_SCALAR_UPPER || k == GQL_SCALAR_LOWER ||
      k == GQL_SCALAR_IS_TEST || k == GQL_SCALAR_TYPED_TEST || k == GQL_SCALAR_NOT; // @{
    predicate temporal_target(integer t) =
      t == DATEOID || t == TIMEOID || t == TIMETZOID || t == TIMESTAMPOID || t == TIMESTAMPTZOID; // @{
    predicate open_cast{L}(GqlScalarExpr *p) =
      p->request_semantics && p->kind == GQL_SCALAR_CAST &&
      ((p->bounds.kind != GQL_BOUND_NONE && (exact_oid(p->type) || p->type == FLOAT8OID)) ||
       (p->explicit_cast && (p->type == NUMERICOID || p->type == FLOAT8OID) &&
        (p->left->kind == GQL_SCALAR_CASE || p->left->kind == GQL_SCALAR_SIMPLE_CASE)) ||
       p->type == BOOLOID || p->type == TEXTOID ||
       (p->left->assignment_test != \null && temporal_target(p->type))); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parent); // @{
    requires left && parent->request_semantics && parent->kind == GQL_SCALAR_CAST &&
             parent->assignment_candidates == \null ==> \valid_read(parent->left); // @{
    assigns \nothing; // @{
    ensures \result == GQL_USE_OPEN_SCALAR || \result == GQL_USE_OPERAND; // @{
    ensures parent->assignment_candidates != \null ==> \result == GQL_USE_OPEN_SCALAR; // @{
    ensures parent->assignment_candidates == \null && left && parent->kind == GQL_SCALAR_CAST ==>
            (\result == GQL_USE_OPEN_SCALAR <==> open_cast(parent)); // @{
    ensures parent->assignment_candidates == \null && (!left || parent->kind != GQL_SCALAR_CAST) ==>
            (\result == GQL_USE_OPEN_SCALAR <==> open_pair(parent->kind) || (left && open_left(parent->kind))); // @{
*/
static GqlExpressionUse
scalar_child_use(const GqlScalarExpr *parent, bool left)
{
	/* Keep tagged CASE operands until a numeric CAST, an explicit
	 * string or Boolean CAST, or a temporal assignment checks its
	 * source type. Folding into the reference loses that information. */
	if (parent->assignment_candidates ||
		(left && parent->request_semantics && parent->kind == GQL_SCALAR_CAST &&
		 ((parent->bounds.kind != GQL_BOUND_NONE && supported_numeric_type(parent->type)) ||
		  numeric_case_cast(parent) ||
		  parent->type == BOOLOID || parent->type == TEXTOID ||
		  (parent->left->assignment_test && (gql_carrier_family(parent->type) & GQL_TYPED_TEMPORAL)))))
		return GQL_USE_OPEN_SCALAR;
	switch (parent->kind)
	{
		case GQL_SCALAR_ADD:
		case GQL_SCALAR_SUBTRACT:
		case GQL_SCALAR_MULTIPLY:
		case GQL_SCALAR_DIVIDE:
		case GQL_SCALAR_NUMERIC_FUNC:
		case GQL_SCALAR_COMPARE:
		case GQL_SCALAR_CONCAT:
		case GQL_SCALAR_TRIM:
		case GQL_SCALAR_LEFT:
		case GQL_SCALAR_RIGHT:
		case GQL_SCALAR_AND:
		case GQL_SCALAR_OR:
		case GQL_SCALAR_XOR:
		case GQL_SCALAR_CASE:
		case GQL_SCALAR_SIMPLE_CASE:
		case GQL_SCALAR_COALESCE:
		case GQL_SCALAR_NULLIF:
			return GQL_USE_OPEN_SCALAR;
		case GQL_SCALAR_NORMALIZE:
		case GQL_SCALAR_NORMALIZED:
		case GQL_SCALAR_CHAR_LENGTH:
		case GQL_SCALAR_BYTE_LENGTH:
		case GQL_SCALAR_UPPER:
		case GQL_SCALAR_LOWER:
		case GQL_SCALAR_IS_TEST:
		case GQL_SCALAR_TYPED_TEST:
		case GQL_SCALAR_NOT:
			if (left)
				return GQL_USE_OPEN_SCALAR;
			break;
		default:
			break;
	}
	return GQL_USE_OPERAND;
}

enum
{
	GQL_CHOICE_JSON = 1,
	GQL_CHOICE_FRAMED_STRING = 2,
	GQL_CHOICE_FLOAT = 4
};

// codeql[cpp/commented-out-code]
/*@ logic GqlScalarExpr *scalar_base{L}(GqlScalarExpr *e, integer k, integer n) =
      n <= 0 || e->kind != k ? e : scalar_base(e->left,k,n-1); // @{
    predicate scalar_chain{L}(GqlScalarExpr *e, integer k, integer n) =
      \valid_read(e) && (e->kind != k || (n > 0 && scalar_chain(e->left,k,n-1))); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires scalar_chain(expr,GQL_SCALAR_NULLIF,2147483647); // @{
    assigns \nothing; // @{
    ensures \result <==> scalar_base(expr,GQL_SCALAR_NULLIF,2147483647)->choice_carriers ==
            (GQL_CHOICE_JSON | GQL_CHOICE_FLOAT); // @{
*/
static bool
scalar_json_float_choice(const GqlScalarExpr *expr)
{
	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant scalar_chain(expr,GQL_SCALAR_NULLIF,remaining);
	    loop invariant scalar_base(expr,GQL_SCALAR_NULLIF,remaining) == scalar_base(\at(expr,Pre),GQL_SCALAR_NULLIF,2147483647);
	    loop assigns expr,remaining;
	    loop variant remaining;
	*/
	while (expr->kind == GQL_SCALAR_NULLIF)
	{
		//@ assert remaining > 0;
		//@ assert scalar_chain(expr->left,GQL_SCALAR_NULLIF,remaining-1);
		//@ assert scalar_base(expr,GQL_SCALAR_NULLIF,remaining) == scalar_base(expr->left,GQL_SCALAR_NULLIF,remaining-1);
		//@ ghost remaining--;
		expr = expr->left;
	}
	//@ assert expr == scalar_base(\at(expr,Pre),GQL_SCALAR_NULLIF,2147483647);
	return expr->choice_carriers == (GQL_CHOICE_JSON | GQL_CHOICE_FLOAT);
}

// codeql[cpp/commented-out-code]
/*@ predicate definite_test{L}(GqlScalarExpr *e) =
      e->element_arity > 0 || e->kind == GQL_SCALAR_IS_TEST ||
      (e->kind == GQL_SCALAR_REFERENCE && e->reference->kind == GQL_EXPR_EXISTS); // @{
*/

/* §4.17.4.3 IW022. EXISTS, null tests and truth tests have only two
 * outcomes (§§19.4, 19.5 and 20.20). NOT preserves this guarantee.
 * IS NORMALIZED and ordinary comparisons may still yield UNKNOWN. */
// codeql[cpp/commented-out-code]
/*@ requires scalar_chain(expr,GQL_SCALAR_NOT,2147483647); // @{
    requires scalar_base(expr,GQL_SCALAR_NOT,2147483647)->kind == GQL_SCALAR_REFERENCE ==>
             \valid_read(scalar_base(expr,GQL_SCALAR_NOT,2147483647)->reference); // @{
    assigns \nothing; // @{
    ensures \result <==> definite_test(scalar_base(expr,GQL_SCALAR_NOT,2147483647)); // @{
*/
static bool
two_valued_predicate(const GqlScalarExpr *expr)
{
	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant scalar_chain(expr,GQL_SCALAR_NOT,remaining);
	    loop invariant scalar_base(expr,GQL_SCALAR_NOT,remaining) == scalar_base(\at(expr,Pre),GQL_SCALAR_NOT,2147483647);
	    loop assigns expr,remaining;
	    loop variant remaining;
	*/
	while (expr->kind == GQL_SCALAR_NOT)
	{
		//@ assert remaining > 0;
		//@ assert scalar_chain(expr->left,GQL_SCALAR_NOT,remaining-1);
		//@ assert scalar_base(expr,GQL_SCALAR_NOT,remaining) == scalar_base(expr->left,GQL_SCALAR_NOT,remaining-1);
		//@ ghost remaining--;
		expr = expr->left;
	}
	//@ assert expr == scalar_base(\at(expr,Pre),GQL_SCALAR_NOT,2147483647);
	return expr->element_arity > 0 || expr->kind == GQL_SCALAR_IS_TEST || bare_exists_test(expr);
}

// codeql[cpp/commented-out-code]
/*@ predicate group_chain{L}(GqlRepeatedPath *p, integer n) =
      p == \null || (\valid_read(p) &&
      (p->parent == \null || (n > 0 && group_chain(p->parent,n-1)))); // @{
    logic integer group_depth{L}(GqlRepeatedPath *p, integer n) =
      n <= 0 || p == \null || p->parent == \null ? 0 : 1 + group_depth(p->parent,n-1); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires group_chain(owner,2147483647); // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= 2147483647; // @{
    ensures \result == group_depth(owner,2147483647); // @{
*/
static int
group_parent_levels(const GqlRepeatedPath *owner)
{
	int			levels = 0;

	/*@ loop invariant 0 <= levels <= 2147483647;
	    loop invariant group_chain(owner,2147483647-levels);
	    loop invariant levels + group_depth(owner,2147483647-levels) ==
	                   group_depth(\at(owner,Pre),2147483647);
	    loop assigns owner, levels;
	    loop variant 2147483647-levels;
	*/
	for (; owner != NULL && owner->parent != NULL; owner = owner->parent)
	{
		//@ assert levels < 2147483647;
		//@ assert group_chain(owner->parent,2147483647-levels-1);
		//@ assert group_depth(owner,2147483647-levels) == 1 + group_depth(owner->parent,2147483647-levels-1);
		levels++;
	}
	return levels;
}

// codeql[cpp/commented-out-code]
/*@ predicate page_chain{L}(GqlPageClause *p, integer n) =
      n <= 0 || p == \null || (\valid_read(p) && page_chain(p->next,n-1)); // @{
    predicate wide_pages{L}(GqlPageClause *p, integer n) =
      p != \null && (n <= 0 || wide_pages(p->next,n-1)); // @{
    predicate wide_after{L}(GqlQuery *q, integer i) =
      wide_pages(&q->match_clauses[i].page_after,GQL_QUERY_MAX_INPUT_STAGES); // @{
    predicate narrow_stages{L}(GqlQuery *q, integer n) =
      n <= 0 || (!wide_after(q,n-1) && narrow_stages(q,n-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires page_chain(page,GQL_QUERY_MAX_INPUT_STAGES); // @{
    assigns \nothing; // @{
    ensures \result <==> wide_pages(page,GQL_QUERY_MAX_INPUT_STAGES); // @{
*/
static bool
wide_page_sequence(const GqlPageClause *page)
{
	/*@ loop invariant 0 <= i <= GQL_QUERY_MAX_INPUT_STAGES;
	    loop invariant page_chain(page,GQL_QUERY_MAX_INPUT_STAGES-i);
	    loop invariant wide_pages(page,GQL_QUERY_MAX_INPUT_STAGES-i) <==>
	                   wide_pages(\at(page,Pre),GQL_QUERY_MAX_INPUT_STAGES);
	    loop assigns page,i;
	    loop variant GQL_QUERY_MAX_INPUT_STAGES-i;
	*/
	for (int i = 0; i < GQL_QUERY_MAX_INPUT_STAGES && page != NULL; i++)
	{
		//@ assert page_chain(page->next,GQL_QUERY_MAX_INPUT_STAGES-i-1);
		//@ assert wide_pages(page,GQL_QUERY_MAX_INPUT_STAGES-i) <==> wide_pages(page->next,GQL_QUERY_MAX_INPUT_STAGES-i-1);
		page = page->next;
	}
	return page != NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && 0 <= query->nmatch_clauses; // @{
    requires page_chain(&query->input_page,GQL_QUERY_MAX_INPUT_STAGES); // @{
    requires \valid_read(query->match_clauses+(0..query->nmatch_clauses-1)); // @{
    requires \forall integer i; 0 <= i < query->nmatch_clauses ==>
             page_chain(&query->match_clauses[i].page_after,GQL_QUERY_MAX_INPUT_STAGES); // @{
    assigns \nothing; // @{
    ensures !\result ==> !wide_pages(&query->input_page,GQL_QUERY_MAX_INPUT_STAGES) &&
            narrow_stages(query,query->nmatch_clauses); // @{
    ensures \result ==> wide_pages(&query->input_page,GQL_QUERY_MAX_INPUT_STAGES) ||
            (\exists integer i; 0 <= i < query->nmatch_clauses &&
             wide_after(query,i)); // @{
*/
static bool
wide_fixed_query_pages(const GqlQuery *query)
{
	if (wide_page_sequence(&query->input_page))
		return true;
	/*@ loop invariant 0 <= c <= query->nmatch_clauses;
	    loop invariant narrow_stages(query,c);
	    loop assigns c;
	    loop variant query->nmatch_clauses-c;
	*/
	for (int c = 0; c < query->nmatch_clauses; c++)
	{
		if (wide_page_sequence(&query->match_clauses[c].page_after))
			return true;
		//@ assert !wide_after(query,c);
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ predicate group_contains{L}(GqlRepeatedPath *p, GqlRepeatedPath *owner, integer n) =
      p != \null && (p == owner || (n > 0 && group_contains(p->parent,owner,n-1))); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires binding >= 0 ==> \valid_read(term); // @{
    requires binding >= 0 && term->iteration != \null ==>
             \valid_read(term->iteration) && group_chain(term->iteration->parent,2147483647) &&
             \valid_read(bindings) && \valid_read(bindings->entities+binding); // @{
    assigns \nothing; // @{
    ensures \result <==> binding >= 0 && term->iteration != \null &&
            group_contains(term->iteration->parent,bindings->entities[binding].owner,2147483647); // @{
*/
static bool
term_ancestor_binding(const GqlBindings *bindings, int binding, const GqlTermFilter *term)
{
	if (binding >= 0 && term->iteration != NULL)
	{
		//@ ghost int remaining = 2147483647;
		/*@ loop invariant -1 <= remaining && (at != \null ==> remaining >= 0);
		    loop invariant group_chain(at,remaining);
		    loop invariant group_contains(at,bindings->entities[binding].owner,remaining) <==>
		                   group_contains(term->iteration->parent,bindings->entities[binding].owner,2147483647);
		    loop assigns at,remaining;
		    loop variant remaining+1;
		*/
		for (const GqlRepeatedPath *at = term->iteration->parent; at != NULL; at = at->parent)
		{
			if (bindings->entities[binding].owner == at)
				return true;
			//@ assert at->parent == \null || remaining > 0;
			//@ assert group_chain(at->parent,remaining-1);
			/*@ assert group_contains(at,bindings->entities[binding].owner,remaining) <==>
			           group_contains(at->parent,bindings->entities[binding].owner,remaining-1); */
			//@ ghost remaining--;
		}
	}
	return false;
}

typedef struct GqlPackedProgramSource
{
	const GqlBindings *scope;
	const GqlBinding *bindings;
	const char *row;
	int			first;
	int			end;
} GqlPackedProgramSource;

// codeql[cpp/commented-out-code]
/*@ predicate ambient_input{L}(GqlBindings *b, integer slot) =
      b != \null && 0 <= slot < b->first_local; // @{
    predicate ambient_chain{L}(GqlBindings *b, integer slot, integer n) =
      \valid_read(b) && (!b->packed_ambient ||
        (\valid_read(b->ambient) &&
         (slot < b->ambient->first_local ?
           n > 0 && ambient_chain(b->ambient,slot,n-1) :
           \valid_read(b->ambient->query)))); // @{
    logic integer ambient_origin{L}(GqlBindings *b, integer slot, integer n) =
      b == \null || slot < 0 || slot >= b->first_local || !b->packed_ambient ? -1 :
        (slot < b->ambient->first_local ?
         (n > 0 ? ambient_origin(b->ambient,slot,n-1) : -1) :
         (b->ambient->query->batched_fixed_match ? b->ambient->first_local : -1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires bindings != \null ==> \valid_read(bindings); // @{
    requires ambient_input(bindings,binding) ==> ambient_chain(bindings,binding,2147483647); // @{
    assigns \nothing; // @{
    ensures !ambient_input(bindings,binding) ==> \result == -1; // @{
    ensures bindings != \null && !bindings->packed_ambient ==> \result == -1; // @{
    ensures ambient_input(bindings,binding) ==> \result == ambient_origin(bindings,binding,2147483647); // @{
*/
static int
packed_ambient_origin(const GqlBindings *bindings, int binding)
{
	if (bindings == NULL || binding < 0 || binding >= bindings->first_local)
		return -1;
	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant ambient_input(child,binding);
	    loop invariant ambient_chain(child,binding,remaining);
	    loop invariant ambient_origin(child,binding,remaining) ==
	                   ambient_origin(bindings,binding,2147483647);
	    loop assigns child,remaining;
	    loop variant remaining;
	*/
	for (const GqlBindings *child = bindings; child->packed_ambient; child = child->ambient)
	{
		const GqlBindings *scope = child->ambient;

		//@ assert \valid_read(scope);
		if (binding < scope->first_local)
		{
			//@ assert remaining > 0 && ambient_chain(scope,binding,remaining-1);
			//@ assert ambient_origin(child,binding,remaining) == ambient_origin(scope,binding,remaining-1);
			//@ ghost remaining--;
			continue;
		}
		//@ assert \valid_read(scope->query);
		if (binding >= child->first_local)
			return -1;
		return scope->query->batched_fixed_match ? scope->first_local : -1;
	}
	return -1;
}

// codeql[cpp/commented-out-code]
/*@ predicate packed_local{L}(GqlPackedProgramSource *p, integer slot) =
      p->row != \null && p->first <= slot < p->end; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires packed != \null ==> \valid_read(packed); // @{
    requires packed != \null && !packed_local(packed,binding) && packed->scope != \null ==>
             \valid_read(packed->scope); // @{
    requires packed != \null && !packed_local(packed,binding) && ambient_input(packed->scope,binding) ==>
             ambient_chain(packed->scope,binding,2147483647); // @{
    assigns \nothing; // @{
    ensures \result <==> packed != \null &&
            (packed_local(packed,binding) ||
             (ambient_input(packed->scope,binding) && ambient_origin(packed->scope,binding,2147483647) >= 0)); // @{
*/
static bool
packed_program_binding(const GqlPackedProgramSource *packed, int binding)
{
	if (packed == NULL)
		return false;
	if (packed->row != NULL && binding >= packed->first && binding < packed->end)
		return true;
	return packed_ambient_origin(packed->scope, binding) >= 0;
}

// codeql[cpp/commented-out-code]
/*@ predicate crossed_stage{L}(GqlQuery *q) =
      q->select_input != \null && (q->select_input->call_input ||
       (q->select_input->inline_call != \null && q->select_input->inline_call->row_sql == \null)); // @{
    predicate inline_chain{L}(GqlQuery *q, integer n) =
      \valid_read(q) &&
      (q->select_input == \null ||
       (\valid_read(q->select_input) &&
        (q->select_input->call_input || q->select_input->inline_call == \null ||
         \valid_read(q->select_input->inline_call)) &&
        (!crossed_stage(q) || (n > 0 && inline_chain(q->select_input,n-1))))); // @{
    logic GqlQuery *inline_owner{L}(GqlQuery *q, integer n) =
      (q->select_input != \null && (q->select_input->call_input ||
       (q->select_input->inline_call != \null && q->select_input->inline_call->row_sql == \null))) && n > 0 ? inline_owner(q->select_input,n-1) :
      (q->select_input != \null && q->select_input->inline_call != \null ? q : (GqlQuery *) \null); // @{
    logic GqlQuery *inline_stage{L}(GqlQuery *q, integer i) =
      i <= 0 || !(q->select_input != \null && (q->select_input->call_input ||
       (q->select_input->inline_call != \null && q->select_input->inline_call->row_sql == \null))) ? q : inline_stage(q->select_input,i-1); // @{
*/

/* Locate the fixed import record beneath the procedure's local stages.
 * An internal star used to stage MATCH is allowed to carry these fields. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires !query->call_input ==> inline_chain(query,2147483647); // @{
    assigns \result \from query,*query,
            { *inline_stage(query,i) | integer i; !query->call_input && 0 <= i <= 2147483647 },
            { *inline_stage(query,i)->select_input | integer i; !query->call_input && 0 <= i <= 2147483647 &&
              inline_stage(query,i)->select_input != \null },
            { *inline_stage(query,i)->select_input->inline_call | integer i; !query->call_input && 0 <= i <= 2147483647 &&
              inline_stage(query,i)->select_input != \null && !inline_stage(query,i)->select_input->call_input &&
              inline_stage(query,i)->select_input->inline_call != \null }; // @{
    ensures query->call_input ==> \result == \null; // @{
    ensures !query->call_input ==> \result == inline_owner(query,2147483647); // @{
*/
static const GqlQuery *
inline_scope_owner(const GqlQuery *query)
{
	if (query->call_input)
		return NULL;
	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant inline_chain(query,remaining);
	    loop invariant inline_owner(query,remaining) == inline_owner(\at(query,Pre),2147483647);
	    loop assigns query,remaining;
	    loop variant remaining;
	*/
	while (query->select_input && (query->select_input->call_input ||
		   (query->select_input->inline_call && !query->select_input->inline_call->row_sql)))
	{
		//@ assert crossed_stage(query);
		//@ assert remaining > 0 && inline_chain(query->select_input,remaining-1);
		//@ assert inline_owner(query,remaining) == inline_owner(query->select_input,remaining-1);
		//@ ghost remaining--;
		query = query->select_input;
	}
	//@ assert !crossed_stage(query);
	return query->select_input && query->select_input->inline_call ? query : NULL;
}

// codeql[cpp/commented-out-code]
/*@ logic GqlExpr *alias_input{L}(GqlExpr *e) =
      e->kind == GQL_EXPR_SOURCE_COLUMN && e->source_column > 0 && !e->cast_source_column &&
      e->select_input_owner != \null && e->select_input_owner->select_input != \null &&
      e->select_input_owner->select_input->composite_steps == \null &&
      e->source_column <= type_count(e->select_input_owner->select_input->projections) ? projection_at(e->select_input_owner->select_input->projections,e->source_column-1) :
      (GqlExpr *) \null; // @{
    predicate alias_chain{L}(GqlExpr *e, integer n) =
      \valid_read(e) &&
      (e->select_input_owner == \null ||
       (\valid_read(e->select_input_owner) &&
        (e->select_input_owner->select_input == \null || \valid_read(e->select_input_owner->select_input)))) &&
      (alias_input(e) == \null || (n > 0 && alias_chain(alias_input(e),n-1))); // @{
    logic GqlExpr *alias_stage{L}(GqlExpr *e, integer n) =
      n <= 0 || alias_input(e) == \null ? e : alias_stage(alias_input(e),n-1); // @{
*/

/* A renamed column keeps the source descriptor. A compound query may
 * combine different arm types so the first arm alone is not evidence. */
// codeql[cpp/commented-out-code]
/*@ requires alias_chain(expr,2147483647); // @{
    assigns \result \from expr,
            { *alias_stage(expr,i) | integer i; 0 <= i <= 2147483647 },
            { *alias_stage(expr,i)->select_input_owner | integer i; 0 <= i <= 2147483647 &&
              alias_stage(expr,i)->select_input_owner != \null },
            { *alias_stage(expr,i)->select_input_owner->select_input | integer i; 0 <= i <= 2147483647 &&
              alias_stage(expr,i)->select_input_owner != \null &&
              alias_stage(expr,i)->select_input_owner->select_input != \null }; // @{
    ensures \result == alias_stage(expr,2147483647); // @{
    ensures \valid_read(\result) && alias_input(\result) == \null; // @{
*/
static const GqlExpr *
projection_origin(const GqlExpr *expr)
{
	const GqlExpr *source;

	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant alias_chain(expr,remaining);
	    loop invariant alias_stage(expr,remaining) == alias_stage(\at(expr,Pre),2147483647);
	    loop assigns expr,source,remaining;
	    loop variant remaining;
	*/
	while ((source = source_projection(expr)) != NULL)
	{
		//@ assert source == alias_input(expr);
		//@ assert remaining > 0 && alias_chain(source,remaining-1);
		//@ assert alias_stage(expr,remaining) == alias_stage(source,remaining-1);
		//@ ghost remaining--;
		expr = source;
	}
	//@ assert alias_input(expr) == \null;
	return expr;
}

// codeql[cpp/commented-out-code]
/*@ predicate unit_policy{L}(GqlQuery *q) =
      q->mutation == GQL_MUTATION_NONE && !q->is_select &&
      (!legacy_grouping_enabled || q->working_graph.auth_role != 0); // @{
    predicate staged_query{L}(GqlQuery *q) =
      q->mutation == GQL_MUTATION_NONE && !q->quantified && !q->has_path_selection; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> unit_policy(query); // @{
*/
static inline bool
use_unit_return_aggregates(const GqlQuery *query)
{
	return gql_unit_return_policy(query, gql_legacy_return_grouping);
}

/* An implicit RETURN group becomes a unit table only when the current
 * RETURN policy calls for it. Preserve a unit choice made earlier. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(query) && \valid(plan) && \separated(query,plan); // @{
    assigns query->grouping,plan->unit_return_aggregates,plan->grouped_result; // @{
    ensures \old(query->grouping == GQL_GROUP_IMPLICIT && unit_policy(query)) ==> // @{
            query->grouping == GQL_GROUP_NONE && plan->unit_return_aggregates; // @{
    ensures !\old(query->grouping == GQL_GROUP_IMPLICIT && unit_policy(query)) ==> // @{
            query->grouping == \old(query->grouping) && // @{
            plan->unit_return_aggregates == \old(plan->unit_return_aggregates); // @{
    ensures plan->grouped_result <==> query->grouping != GQL_GROUP_NONE; // @{
*/
static inline void
apply_unit_return_grouping(GqlQuery *query, GqlQueryPlan *plan)
{
	if (query->grouping == GQL_GROUP_IMPLICIT && use_unit_return_aggregates(query))
	{
		plan->unit_return_aggregates = true;
		query->grouping = GQL_GROUP_NONE;
	}
	plan->grouped_result = query->grouping != GQL_GROUP_NONE;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> unit_policy(query) && query->nmatch_clauses > 1 &&
            (query->has_match_pages || query->has_scalar_where); // @{
*/
static bool
complete_fixed_match_stages(const GqlQuery *query)
{
	return query->nmatch_clauses > 1 && (query->has_match_pages || query->has_scalar_where) &&
		use_unit_return_aggregates(query);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> unit_policy(query) && staged_query(query); // @{
*/
static bool
fixed_scalar_order(const GqlQuery *query)
{
	return use_unit_return_aggregates(query) && !query->quantified &&
		!gql_has_path_selection(query);
}

/* Vertical extrema and collections can defer the type of an open property
 * until the input rows are known. Horizontal hydration has its own rules. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(expr); // @{
    requires query->is_select && !expr->horizontal && !expr->unit_sort_aggregate &&
             (expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX) ==>
             \valid_read(expr->operand); // @{
    assigns \nothing; // @{
    ensures \result <==> !expr->horizontal && staged_query(query) &&
            ((expr->aggregate == GQL_AGG_COLLECT_LIST && !query->is_select && query->working_graph.auth_role != 0) ||
             ((expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX) &&
              (use == GQL_USE_PROJECTION || use == GQL_USE_OPEN_SCALAR || expr->order_key) &&
              (expr->unit_sort_aggregate || unit_policy(query) ||
               (query->is_select && expr->operand->kind == GQL_EXPR_PROPERTY)))); // @{
*/
static bool
allows_open_set_input(const GqlQuery *query, const GqlExpr *expr, GqlExpressionUse use)
{
	if (expr->horizontal || !can_stage_fixed_predicates(query))
		return false;
	if (expr->aggregate == GQL_AGG_COLLECT_LIST)
		return request_reference_diagnostics(query);
	if (expr->aggregate != GQL_AGG_MIN && expr->aggregate != GQL_AGG_MAX)
		return false;
	if (use != GQL_USE_PROJECTION && use != GQL_USE_OPEN_SCALAR && !expr->order_key)
		return false;
	return expr->unit_sort_aggregate || use_unit_return_aggregates(query) ||
		(query->is_select && expr->operand->kind == GQL_EXPR_PROPERTY);
}

// codeql[cpp/commented-out-code]
/*@ predicate enclosing_queries{L}(GqlQuery *q, integer n) =
      q == \null || (n > 0 && \valid_read(q) &&
                    (q->is_select || enclosing_queries(q->ambient_query,n-1))); // @{
    predicate any_select_scope{L}(GqlQuery *q, integer n) =
      q != \null && n > 0 && (q->is_select || any_select_scope(q->ambient_query,n-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(plan) && enclosing_queries(query,2147483647); // @{
    assigns \nothing; // @{
    ensures \result <==> !any_select_scope(query,2147483647) && plan->request_semantics &&
            staged_query(query); // @{
*/
static bool
can_outline_exists(const GqlQuery *query, const GqlQueryPlan *plan)
{
	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant enclosing_queries(scope,remaining);
	    loop invariant any_select_scope(scope,remaining) <==> any_select_scope(query,2147483647);
	    loop assigns scope,remaining;
	    loop variant remaining;
	*/
	for (const GqlQuery *scope = query; scope != NULL; scope = scope->ambient_query)
	{
		if (scope->is_select)
			return false;
		//@ assert remaining > 0 && enclosing_queries(scope->ambient_query,remaining-1);
		//@ assert any_select_scope(scope,remaining) <==> any_select_scope(scope->ambient_query,remaining-1);
		//@ ghost remaining--;
	}
	return plan->request_semantics && can_stage_fixed_predicates(query);
}

// codeql[cpp/commented-out-code]
/*@ predicate next_concat{L}(GqlScalarExpr *e) =
      e->left->kind == GQL_SCALAR_CONCAT && !e->left->nested_value_expression; // @{
    predicate concat_path{L}(GqlScalarExpr *e, integer n) =
      \valid_read(e) && (e->concat_steps != \null ||
        (\valid_read(e->left) && (!next_concat(e) || (n > 0 && concat_path(e->left,n-1))))); // @{
    predicate captured_concat{L}(GqlScalarExpr *e, integer n) =
      e->concat_steps != \null || (n > 0 && next_concat(e) && captured_concat(e->left,n-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires concat_path(expr,2147483647); // @{
    assigns \nothing; // @{
    ensures \result <==> captured_concat(expr,2147483647); // @{
*/
static bool
concat_chain_captured(const GqlScalarExpr *expr)
{
	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant concat_path(expr,remaining);
	    loop invariant captured_concat(expr,remaining) <==> captured_concat(\at(expr,Pre),2147483647);
	    loop assigns expr,remaining;
	    loop variant remaining;
	*/
	for (;; expr = expr->left)
	{
		if (expr->concat_steps != NULL)
			return true;
		if (!unparenthesized_concat(expr->left))
			return false;
		//@ assert next_concat(expr);
		//@ assert remaining > 0 && concat_path(expr->left,remaining-1);
		//@ assert captured_concat(expr,remaining) <==> captured_concat(expr->left,remaining-1);
		//@ ghost remaining--;
	}
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(left) && \valid_read(right); // @{
    requires 0 < left->procedure_bytes == right->procedure_bytes ==>
             \valid_read(left->procedure_start+(0..left->procedure_bytes-1)) &&
             \valid_read(right->procedure_start+(0..right->procedure_bytes-1)); // @{
    assigns \nothing; // @{
    ensures left->procedure_bytes <= 0 || left->procedure_bytes != right->procedure_bytes ==> !\result; // @{
    ensures 0 < left->procedure_bytes == right->procedure_bytes ==>
            (\result <==> equal_bytes(left->procedure_start,right->procedure_start,(size_t) left->procedure_bytes)); // @{
*/
static bool
same_exists_operand(const GqlQuery *left, const GqlQuery *right)
{
	return left->procedure_bytes > 0 && left->procedure_bytes == right->procedure_bytes &&
		memcmp(left->procedure_start, right->procedure_start, left->procedure_bytes) == 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \base_addr(left) == \base_addr(left_end) && 0 <= left_end-left <= 2147483647; // @{
    requires \base_addr(right) == \base_addr(right_end) && 0 <= right_end-right <= 2147483647; // @{
    requires \valid_read(left+(0..left_end-left)) && \valid_read(right+(0..right_end-right)); // @{
    assigns \nothing; // @{
    ensures \result <==> left_end-left == right_end-right &&
            equal_bytes(left,right,(size_t) (left_end-left)); // @{
*/
static bool
same_exists_source_span(const char *left, const char *left_end,
						const char *right, const char *right_end)
{
	Assert(left <= left_end && right <= right_end);
	return left_end - left == right_end - right &&
		memcmp(left, right, left_end - left) == 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(query) && query->nmatch_clauses >= 0; // @{
    requires \valid(query->match_clauses+(0..query->nmatch_clauses-1)); // @{
    requires \separated(query,query->match_clauses+(0..query->nmatch_clauses-1)); // @{
    requires query->nmatch_clauses > 0 ==> query->active_pattern < query->match_clauses[query->nmatch_clauses-1].end; // @{
    assigns \result \from query,*query,query->match_clauses[0..query->nmatch_clauses-1]; // @{
    assigns query->has_scalar_where,query->match_clauses[0..query->nmatch_clauses-1].has_scalar_where; // @{
    ensures query->has_scalar_where; // @{
    ensures \result == \null <==> query->nmatch_clauses == 0 || query->active_pattern < 0; // @{
    ensures \result != \null ==> \valid(\result) && \result->has_scalar_where; // @{
    ensures \result != \null ==> (\exists integer i; 0 <= i < query->nmatch_clauses &&
            \result == query->match_clauses+i && query->active_pattern < query->match_clauses[i].end &&
            (i == 0 || query->match_clauses[i-1].end <= query->active_pattern)); // @{
    ensures \forall integer i; 0 <= i < query->nmatch_clauses && \result != query->match_clauses+i ==>
            query->match_clauses[i].has_scalar_where == \old(query->match_clauses[i].has_scalar_where); // @{
*/
static GqlMatchClause *
mark_fixed_scalar_where(GqlQuery *query)
{
	query->has_scalar_where = true;
	if (query->nmatch_clauses != 0 && query->active_pattern >= 0)
	{
		GqlMatchClause *clause = &query->match_clauses[match_clause_index(query, query->active_pattern)];

		clause->has_scalar_where = true;
		return clause;
	}
	return NULL;
}

#endif
