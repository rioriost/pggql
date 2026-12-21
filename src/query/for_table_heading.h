/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_FOR_TABLE_HEADING_H
#define PG_GQL_FOR_TABLE_HEADING_H

/* §14.8. Keep the fixed input record separate from the expanded table.
 * The preferred columns follow the projection assembled by the caller. */
/*@ requires \valid_read(incoming.record) && closed_row(incoming.record);
    requires \separated(incoming.record,&wp_unit) && \separated(incoming.record,&wp_value);
    requires named_fields(incoming.record->fields) && named_fields(fields);
    requires \forall integer i; 0 <= i < type_count(incoming.record->fields) ==>
             \separated(record_field(incoming.record->fields,i),&wp_unit);
    requires \forall integer i; 0 <= i < type_count(sorted_fields(copied_list(fields))) ==>
             \separated(record_field(sorted_fields(copied_list(fields)),i),&wp_unit);
    requires \forall integer i; 0 <= i < type_count(incoming.record->fields) ==>
             comparison_order(sorted_fields(copied_list(fields)),record_field(incoming.record->fields,i)->name);
    assigns wp_unit,wp_value;
    ensures \result.input.record == incoming.record && \result.input.table == incoming.table;
    ensures \result.input.ordered == incoming.ordered &&
            \result.input.has_preference == incoming.has_preference && \result.input.preferred == incoming.preferred;
    ensures \result.output.record == incoming.record && incoming.record->fields == \old(incoming.record->fields);
    ensures \result.result == \result.output.table && \result.output.table == &wp_value;
    ensures wp_value.family == GQL_TYPED_TABLE && !wp_value.open && !wp_value.nullable;
    ensures wp_value.element == &wp_unit && material_record(&wp_unit);
    ensures wp_unit.fields == sorted_fields(copied_list(fields));
    ensures !\result.output.ordered && \result.output.has_preference;
    ensures \result.output.preferred == preferred_copy(fields) &&
            type_count(\result.output.preferred) == type_count(fields);
    ensures \forall integer i; 0 <= i < type_count(fields) ==>
            record_field(\result.output.preferred,i) == record_field(fields,i);
*/
static GqlStatementTypes
for_table_heading(GqlWorkingTypes incoming, List *fields)
{
	GqlWorkingTypes output = gql_working_table(incoming.record, fields, true);

	return (GqlStatementTypes) {.input = incoming, .output = output, .result = output.table};
}

#endif /* PG_GQL_FOR_TABLE_HEADING_H */
