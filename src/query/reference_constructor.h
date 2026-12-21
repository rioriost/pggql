/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_REFERENCE_CONSTRUCTOR_H
#define PG_GQL_REFERENCE_CONSTRUCTOR_H

/* A table cannot have graph constraints. The order of an undirected
 * pair is canonical only if both endpoints have declarations. */
// codeql[cpp/commented-out-code]
/*@ requires family == GQL_TYPED_TABLE || family == GQL_TYPED_NODE || family == GQL_TYPED_EDGE; // @{
    requires family == GQL_TYPED_TABLE ==> \valid_read(record) && \separated(record, &wp_value) &&
             record->family == GQL_TYPED_RECORD && !record->open && !record->nullable; // @{
    requires labels == \null || label_names(labels); // @{
    requires source == \null || (\valid_read(source) && \separated(source, &wp_value)); // @{
    requires target == \null || (\valid_read(target) && \separated(target, &wp_value)); // @{
    assigns \result \from \nothing; // @{
    assigns wp_value.family, wp_value.open, wp_value.scale, wp_value.max_items, wp_value.nullable; // @{
    assigns wp_value.element \from record; // @{
    assigns wp_value.labels \from labels, family; // @{
    assigns wp_value.directed \from directed, family; // @{
    assigns wp_value.source, wp_value.target \from source, target, *source, *target, directed, family; // @{
    ensures \result == &wp_value && \result->family == family && !\result->open && !\result->nullable; // @{
    ensures \result->element == record; // @{
    ensures family == GQL_TYPED_TABLE ==> labels == \null && source == \null && target == \null && !directed; // @{
    ensures family != GQL_TYPED_TABLE ==> \result->directed == directed &&
            \result->labels == sorted_labels(copied_list(labels)) &&
            type_count(\result->labels) == type_count(labels); // @{
    ensures family != GQL_TYPED_TABLE ==> (\forall integer j; 1 <= j < type_count(labels) ==>
            key_cmp(label_at(\result->labels,j-1),label_at(\result->labels,j)) < 0); // @{
    ensures family != GQL_TYPED_TABLE && (directed || source == \null || target == \null ||
            endpoint_rank(source,target) <= 0) ==> \result->source == source && \result->target == target; // @{
    ensures family != GQL_TYPED_TABLE && !directed && source != \null && target != \null &&
            endpoint_rank(source,target) > 0 ==> \result->source == target && \result->target == source; // @{
*/
GqlValueType *
gql_reference_type(uint32 family, List *labels, GqlValueType *record,
				   GqlValueType *source, GqlValueType *target, bool directed)
{
	GqlValueType *type;
	List	   *sorted;

	if (family == GQL_TYPED_TABLE)
	{
		if (labels || source || target || directed)
			elog(ERROR, "GQL binding table cannot have graph constraints");
		return gql_binding_table_type(record, false);
	}
	type = gql_value_type(family, false);
	type->open = false;
	sorted = list_copy(labels);
	list_sort(sorted, label_order);
	/*@ loop invariant 1 <= i <= type_count(labels) + 1;
	    loop invariant \forall integer j; 1 <= j < i ==> key_cmp(label_at(sorted,j-1),label_at(sorted,j)) < 0;
	    loop assigns i;
	    loop variant type_count(labels) - i;
	*/
	for (int i = 1; i < list_length(sorted); i++)
	{
		if (!label_order(list_nth_cell(sorted, i - 1), list_nth_cell(sorted, i)))
			ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
							errmsg("duplicate GQL reference type label")));
		//@ assert key_cmp(label_at(sorted,i-1),label_at(sorted,i)) < 0;
		//@ assert \forall integer j; 1 <= j < i + 1 ==> key_cmp(label_at(sorted,j-1),label_at(sorted,j)) < 0;
	}
	type->labels = sorted;
	type->element = record;
	type->directed = directed;
	if (!directed && source && target && gql_type_precedence(source, target) > 0)
	{
		type->source = target;
		type->target = source;
	}
	else
	{
		type->source = source;
		type->target = target;
	}
	return type;
}

/* The structural order of a graph comes solely from its canonical
 * element sequence. No site preference enters this constructor. */
// codeql[cpp/commented-out-code]
/*@ assigns \result \from \nothing; // @{
    assigns wp_value.family, wp_value.open, wp_value.scale, wp_value.max_items, wp_value.nullable; // @{
    assigns wp_value.members \from elements; // @{
    ensures \result == &wp_value && \result->family == GQL_TYPED_GRAPH; // @{
    ensures !\result->open && !\result->nullable && \result->members == ordered_elements(elements); // @{
*/
GqlValueType *
gql_graph_type(List *elements)
{
	GqlValueType *type = gql_value_type(GQL_TYPED_GRAPH, false);

	type->open = false;
	type->members = gql_order_types(elements);
	return type;
}

#endif
