/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_RETURN_INPUT_HEADING_H
#define PG_GQL_RETURN_INPUT_HEADING_H

/* §14.11 SR 11 a). For a star over the actual input heading, keep
 * the original declared column types, including optional bindings.
 * The expanded names and the canonical fields both use strcmp order.
 * Extra sort columns and extensions with local fields may instead
 * require an explicit heading. */
/*@ predicate same_heading_name{L}(List *fields, List *items, integer i) =
      projection_at(items,i)->alias != \null &&
      key_cmp(record_field(fields,i)->name,projection_at(items,i)->alias) == 0;
    predicate heading_shape{L}(GqlQuery *query, GqlValueType *row) =
      query->return_star_position != 0 && query->star_values == \null &&
      !query->yield_projection && closed_row(row) &&
      type_count(query->projections) == type_count(row->fields);
*/
/*@ requires \valid_read(query) && \valid_read(input) && \valid_read(input->table);
    requires input->table->element != \null ==> \valid_read(input->table->element);
    requires heading_shape(query,input->table->element) ==>
      (\forall integer i; 0 <= i < type_count(query->projections) ==>
         \valid_read(projection_at(query->projections,i)) &&
         \valid_read(record_field(input->table->element->fields,i)) &&
         (projection_at(query->projections,i)->alias != \null ==>
            valid_read_string(projection_at(query->projections,i)->alias) &&
            valid_read_string(record_field(input->table->element->fields,i)->name)));
    assigns \nothing;
    ensures \result <==>
      heading_shape(query,input->table->element) &&
      (\forall integer i; 0 <= i < type_count(query->projections) ==>
         same_heading_name(input->table->element->fields,query->projections,i));
*/
static bool
returns_input_heading(const GqlQuery *query, const GqlWorkingTypes *input)
{
	const GqlValueType *row = input->table->element;
	int			n;

	if (!query->return_star_position || query->star_values || query->yield_projection ||
		!gql_closed_record(row))
		return false;
	n = list_length(row->fields);
	if (list_length(query->projections) != n)
		return false;
	/*@ loop invariant 0 <= i <= n == type_count(row->fields);
	    loop invariant n == type_count(query->projections);
	    loop invariant \forall integer j; 0 <= j < i ==>
	      same_heading_name(row->fields,query->projections,j);
	    loop assigns i;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlTypeField *field = lfirst(list_nth_cell(row->fields, i));
		const GqlExpr *expr = list_nth(query->projections, i);

		if (!expr->alias || strcmp(field->name, expr->alias))
			return false;
	}
	return true;
}

#endif /* PG_GQL_RETURN_INPUT_HEADING_H */
