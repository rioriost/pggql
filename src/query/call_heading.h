/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_CALL_HEADING_H
#define PG_GQL_CALL_HEADING_H

/* §§15.1–2. The scope is a single correlated row, not the caller's
 * entire table. Keep actual column ordinals independent of scope order. */
/*@ requires type_count(\null) == 0 && 0 <= type_count(fields) && named_fields(fields);
    requires \forall integer i; 0 <= i < type_count(fields) ==>
             \separated(record_field(fields,i), &wp_call_unit_record) &&
             \separated(record_field(fields,i), &wp_call_unit_table);
    requires \forall integer i; 0 <= i < type_count(sorted_fields(copied_list(fields))) ==>
             \separated(record_field(sorted_fields(copied_list(fields)),i), &wp_unit);
    assigns wp_call_unit_record, wp_call_unit_table, wp_unit, wp_value;
    ensures \result.output.record == &wp_call_unit_record;
    ensures wp_call_unit_record.fields == \null;
    ensures material_record(&wp_call_unit_record);
    ensures \result.output.table == &wp_value &&
            \result.result == \result.output.table;
    ensures wp_value.family == GQL_TYPED_TABLE && !wp_value.open && !wp_value.nullable;
    ensures wp_value.element == &wp_unit && material_record(&wp_unit);
    ensures wp_unit.fields == sorted_fields(copied_list(fields));
    ensures !\result.output.ordered &&
            \result.output.has_preference;
    ensures \result.output.preferred == preferred_copy(fields);
    ensures \forall integer i; 0 <= i < type_count(fields) ==>
            record_field(\result.output.preferred,i) == record_field(fields,i);
    ensures \result.input.record == \null &&
            \result.input.table == \null;
*/
static GqlStatementTypes
call_heading(List *fields)
{
	GqlWorkingTypes unit = gql_unit_working_types();
	GqlWorkingTypes output = gql_working_table(unit.record, fields, true);

	return (GqlStatementTypes) {.output = output, .result = output.table};
}

#endif /* PG_GQL_CALL_HEADING_H */
