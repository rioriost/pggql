/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_SELECT_INPUT_COLUMN_H
#define PG_GQL_SELECT_INPUT_COLUMN_H

/* PostgreSQL's lists and the producer's binding layout are unchanged
 * while resolving the name. An applicable index is authoritative even
 * on a miss. The provisional path uses the producer's projection order. */
// codeql[cpp/commented-out-code]
/*@ predicate active_select_input_column{L}(GqlQuery *query,char *name) =
      query->select_input != \null && name != \null; // @{
    predicate indexed_select_input_column{L}(GqlQuery *query) =
      query->input_layout != \null && query->input_layout->producer == query->select_input; // @{
    logic integer select_input_index{L}(GqlBindingLayout *layout,char *name) =
      binding_column_position(&layout->columns[0],layout->count,name); // @{
    predicate select_input_column_named{L}(List *projections,char *name,integer i) =
      projection_at(projections,i)->alias != \null &&
      key_cmp(projection_at(projections,i)->alias,name) == 0; // @{
    predicate no_earlier_select_input_column{L}(List *projections,char *name,integer end) =
      \forall integer i; 0 <= i < end ==> !select_input_column_named(projections,name,i); // @{
    predicate select_input_projection_readable{L}(GqlExpr *expr) =
      \valid_read(expr) && (expr->alias != \null ==> valid_read_string(expr->alias)); // @{
    predicate indexed_select_input_column_readable{L}(GqlBindingLayout *layout,char *name) =
      0 <= layout->count <= GQL_QUERY_MAX_INPUT_COLUMNS &&
      (layout->count == 0 || \valid_read(&layout->columns[0]+(0..layout->count-1))) &&
      (\let i = binding_column_position(&layout->columns[0],layout->count,name);
         i >= 0 ==> !layout->columns[i].field->private_reference_result &&
                   1 <= layout->columns[i].ordinal <= layout->count); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires column != \null ==> \valid(column) && \separated(column,query); // @{
    requires active_select_input_column(query,name) ==> valid_read_string(name) &&
             (query->input_layout != \null ==> \valid_read(&query->input_layout->producer) &&
                 \valid_read(&query->input_layout->count)); // @{
    requires active_select_input_column(query,name) && indexed_select_input_column(query) ==>
             indexed_select_input_column_readable(query->input_layout,name); // @{
    requires active_select_input_column(query,name) && indexed_select_input_column(query) ==>
             binding_column_ordered(&query->input_layout->columns[0],query->input_layout->count,name); // @{
    requires active_select_input_column(query,name) && indexed_select_input_column(query) ==>
             (\forall integer i; 0 <= i < query->input_layout->count ==>
               binding_slot_readable(&query->input_layout->columns[i])); // @{
    requires column != \null && active_select_input_column(query,name) ==>
             \separated(column,name+(0..strlen(name))); // @{
    requires column != \null && active_select_input_column(query,name) && indexed_select_input_column(query) ==>
             \separated(column,&query->input_layout->count,&query->input_layout->producer,
                        &query->input_layout->columns[0]+(0..query->input_layout->count-1)); // @{
    requires active_select_input_column(query,name) && !indexed_select_input_column(query) ==>
             \valid_read(query->select_input) &&
             0 <= type_count(query->select_input->projections) <= 2147483647 &&
             (\forall integer i; 0 <= i < type_count(query->select_input->projections) ==>
                select_input_projection_readable(projection_at(query->select_input->projections,i))); // @{
    assigns \result \from query,name,{ *p | char *p; \valid_read(p) }; // @{
    assigns *column; // @{
    ensures !\old(active_select_input_column(query,name)) ==> \result == \null; // @{
    ensures column != \null && \result == \null ==> *column == \old(*column); // @{
    ensures \old(active_select_input_column(query,name) && indexed_select_input_column(query) &&
             select_input_index(query->input_layout,name) < 0) ==> \result == \null; // @{
    ensures \old(active_select_input_column(query,name) && indexed_select_input_column(query) &&
             select_input_index(query->input_layout,name) >= 0) ==>
             \result == \old(query->input_layout->columns[select_input_index(query->input_layout,name)].field); // @{
    ensures column != \null && \result != \null &&
      \old(active_select_input_column(query,name) && indexed_select_input_column(query) &&
           select_input_index(query->input_layout,name) >= 0) ==>
             *column == \old(query->input_layout->columns[select_input_index(query->input_layout,name)].ordinal); // @{
    ensures \old(active_select_input_column(query,name) && !indexed_select_input_column(query)) ==>
      (\let projections = \old(query->select_input->projections);
       (\result == \null ==> \old(no_earlier_select_input_column(projections,name,type_count(projections)))) &&
       (\result != \null ==> (\exists integer i;
          0 <= i < type_count(projections) && \old(select_input_column_named(projections,name,i)) &&
          \old(no_earlier_select_input_column(projections,name,i)) &&
          \result == projection_at(projections,i) && (column != \null ==> *column == i + 1)))); // @{
*/
static const GqlExpr *
select_input_column(const GqlQuery *query, const char *name, int *column)
{
	const GqlQuery *producer = query->select_input;
	ListCell   *cell;

	if (producer == NULL || name == NULL)
		return NULL;
	if (query->input_layout && query->input_layout->producer == producer)
	{
		const GqlBindingLayout *layout = query->input_layout;
		/*@ assert binding_column_ordered(&layout->columns[0],layout->count,name); */
		/*@ assert \forall integer i; 0 <= i < layout->count ==>
		           binding_slot_readable(&layout->columns[i]); */
		GqlBindingColumn match = cached_input_column(layout->columns, layout->count, name);

		/*@ assert select_input_index(layout,name) < 0 ==> match.field == \null; */
		/*@ assert select_input_index(layout,name) >= 0 ==>
		          match.field == layout->columns[select_input_index(layout,name)].field; */
		/*@ assert select_input_index(layout,name) >= 0 ==>
		          match.ordinal == layout->columns[select_input_index(layout,name)].ordinal; */

		if (match.field && column != NULL)
		{
			/*@ assert match.ordinal ==
			    \at(query->input_layout->columns[select_input_index(query->input_layout,name)].ordinal,Pre); */
			*column = match.ordinal;
			/*@ assert *column ==
			    \at(query->input_layout->columns[select_input_index(query->input_layout,name)].ordinal,Pre); */
		}
		return match.field;
	}
	/* Before annotation and for private ORDER BY scopes no materialized
	 * source exists yet. */
	/*@ loop invariant 0 <= cell_index <= type_count(query->select_input->projections);
	    loop invariant no_earlier_select_input_column(query->select_input->projections,name,cell_index);
	    loop assigns cell,cell_index;
	    loop variant type_count(query->select_input->projections)-cell_index;
	*/
	foreach(cell, producer->projections)
	{
		const GqlExpr *input = lfirst(cell);

		if (same_name(input->alias, name))
		{
			if (column != NULL)
				*column = foreach_current_index(cell) + 1;
			return input;
		}
	}
	return NULL;
}

#endif /* PG_GQL_SELECT_INPUT_COLUMN_H */
