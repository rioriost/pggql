/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_INPUT_COLUMN_LAYOUT_H
#define PG_GQL_INPUT_COLUMN_LAYOUT_H

/* The sorted lookup index selects a field. SQL uses the original
 * projection ordinal attached to that field by binding_layout. */
/*@ requires count >= 0 && valid_read_string(name);
    requires count == 0 || \valid_read(columns + (0..count-1));
    requires \forall integer i; 0 <= i < count ==> binding_slot_readable(columns+i);
    requires binding_column_ordered(columns,count,name);
    requires \let i = binding_column_position(columns,count,name);
             i >= 0 ==> !columns[i].field->private_reference_result && 1 <= columns[i].ordinal <= count;
    assigns \nothing;
    ensures binding_column_position(columns,count,name) < 0 ==>
            \result.field == \null && \result.ordinal == 0;
    ensures binding_column_position(columns,count,name) >= 0 ==>
            \result.field == columns[binding_column_position(columns,count,name)].field &&
            \result.ordinal == columns[binding_column_position(columns,count,name)].ordinal;
    ensures \result.field != \null ==> 1 <= \result.ordinal <= count;
    ensures \result.field != \null ==> !\result.field->private_reference_result;
*/
static inline GqlBindingColumn
cached_input_column(const GqlBindingColumn *columns, int count, const char *name)
{
	int			index = find_binding_column(columns, count, name);

	if (index < 0)
		return (GqlBindingColumn) {0};
	//@ assert 0 <= index < count;
	return columns[index];
}

/* A private MATCH reference occupies a suffix slot. The planner has
 * already counted both widths before truncating the physical list. */
/*@ requires 0 <= private_columns <= physical_columns;
    assigns \nothing;
    ensures 0 <= \result <= physical_columns;
    ensures \result == physical_columns - private_columns;
*/
static inline int
public_match_column_count(int physical_columns, int private_columns)
{
	return physical_columns - private_columns;
}

#endif /* PG_GQL_INPUT_COLUMN_LAYOUT_H */
