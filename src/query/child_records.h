/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_CHILD_RECORDS_H
#define PG_GQL_CHILD_RECORDS_H

// codeql[cpp/commented-out-code]
/*@ predicate material_record{L}(GqlValueType *r) =
      \valid_read(r) && closed_row(r) && !r->nullable; // @{
    predicate child_source{L}(GqlWorkingTypes *w) =
      \valid_read(w) && \valid_read(w->table) &&
      material_record(w->record) && material_record(w->table->element) &&
      named_fields(w->record->fields) && named_fields(w->table->element->fields) &&
      0 <= type_count(w->record->fields) <= GQL_MAX_RECORD_FIELDS &&
      0 <= type_count(w->table->element->fields) <= GQL_MAX_RECORD_FIELDS; // @{
    predicate fresh_for{L}(GqlWorkingTypes *w, GqlValueType *r) =
      \separated(w,r) && \separated(w->table,r) && \separated(w->record,r) &&
      \separated(w->table->element,r); // @{
    predicate covers_row(List *dst, List *row) =
      \forall integer k; 0 <= k < type_count(row) ==> contains_field(dst,record_field(row,k)); // @{
    predicate child_site{L}(GqlWorkingTypes c) =
      material_record(c.record) && c.table == &wp_value && c.table->element == &wp_unit &&
      material_record(c.table->element) && !c.table->element->fields &&
      c.table->family == GQL_TYPED_TABLE && !c.table->open && !c.table->nullable &&
      !c.ordered && !c.has_preference && c.preferred == \null; // @{
*/

/* §14.11 GR 3 b). Only the record is amended. The child table starts
 * at the unit, without the parent's ordering or column preference. */
// codeql[cpp/commented-out-code]
/*@ requires type_count(\null) == 0; // @{
    requires child_source(input) && fresh_for(input,&wp_merge); // @{
    assigns \result \from input,*input,*input->record,*input->table,*input->table->element; // @{
    assigns wp_merge; // @{
    ensures material_record(\result); // @{
    ensures \old(input->record->fields) == \null ==>
            \result == \old(input->table->element) && \result->fields == \old(input->table->element->fields); // @{
    ensures \old(input->record->fields) != \null && \old(input->table->element->fields) == \null ==>
            \result == \old(input->record) && \result->fields == \old(input->record->fields); // @{
    ensures \old(input->record->fields) != \null && \old(input->table->element->fields) != \null ==>
            \result == &wp_merge; // @{
    ensures \old(input->record->fields) != \null && \old(input->table->element->fields) != \null ==>
            covers_row(\result->fields,\old(input->table->element->fields)); // @{
    ensures \old(input->record->fields) != \null && \old(input->table->element->fields) != \null &&
            0 <= wp_slot < type_count(\old(input->record->fields)) &&
            absent_from{Pre}(record_field(\old(input->record->fields),wp_slot),
                             \old(input->table->element->fields)) ==>
            contains_field(\result->fields,record_field(\old(input->record->fields),wp_slot)); // @{
    ensures \result == &wp_merge || \result == \old(input->record) ||
            \result == \old(input->table->element); // @{
*/
static const GqlValueType *
return_record(const GqlWorkingTypes *input)
{
	//@ assert material_record(input->record);
	//@ assert material_record(input->table->element);
	if (!input->record->fields)
		return input->table->element;
	if (!input->table->element->fields)
		return input->record;
	{
		const GqlValueType *result = gql_amend_record_type(input->record, input->table->element);

		//@ assert result == &wp_merge;
		//@ assert \valid_read(result) && closed_row(result);
		//@ assert !result->nullable;
		//@ assert material_record(result);
		return result;
	}
}

/* The row and its ordering belong to the caller. Only the fixed
 * record crosses a child boundary, including replacement of an
 * already populated record on the same unit table. */
// codeql[cpp/commented-out-code]
/*@ requires (unit_sites(child) || child_site(child)) && material_record(record); // @{
    assigns \nothing; // @{
    ensures \result.record == record && child_site(\result); // @{
    ensures \result.table == child.table && \result.ordered == child.ordered; // @{
    ensures \result.has_preference == child.has_preference && \result.preferred == child.preferred; // @{
*/
static GqlWorkingTypes
bind_child_record(GqlWorkingTypes child, const GqlValueType *record)
{
	child.record = record;
	if (!gql_unit_child_input(&child))
		elog(ERROR, "invalid GQL child working sites");
	return child;
}

/* §§4.8.2, 14.11 GR 3 b), 16.17 SR 5. Only the amended record
 * survives the boundary. Ordering and column preferences do not. */
// codeql[cpp/commented-out-code]
/*@ requires type_count(\null) == 0; // @{
    requires child_source(input) && fresh_for(input,&wp_merge); // @{
    requires fresh_for(input,&wp_unit) && fresh_for(input,&wp_value); // @{
    assigns wp_unit, wp_value, wp_merge; // @{
    ensures material_record(\result.record); // @{
    ensures \old(input->record->fields) == \null ==>
            \result.record == \old(input->table->element) && \result.record->fields == \old(input->table->element->fields); // @{
    ensures \old(input->record->fields) != \null && \old(input->table->element->fields) == \null ==>
            \result.record == \old(input->record) && \result.record->fields == \old(input->record->fields); // @{
    ensures \old(input->record->fields) != \null && \old(input->table->element->fields) != \null ==>
            \result.record == &wp_merge; // @{
    ensures \old(input->record->fields) != \null && \old(input->table->element->fields) != \null ==>
            covers_row(\result.record->fields,\old(input->table->element->fields)); // @{
    ensures \old(input->record->fields) != \null && \old(input->table->element->fields) != \null &&
            0 <= wp_slot < type_count(\old(input->record->fields)) &&
            absent_from{Pre}(record_field(\old(input->record->fields),wp_slot),
                             \old(input->table->element->fields)) ==>
            contains_field(\result.record->fields,record_field(\old(input->record->fields),wp_slot)); // @{
    ensures child_site(\result); // @{
*/
static GqlWorkingTypes
amended_row_types(const GqlWorkingTypes *input)
{
	const GqlValueType *record = return_record(input);
	GqlWorkingTypes child;

	//@ ghost List *fields = record->fields;
	//@ assert \valid_read(record) && !record->nullable;
	//@ assert record->family == GQL_TYPED_RECORD && !record->open;
	//@ assert \separated(record,&wp_unit,&wp_value);
	child = gql_unit_working_types();
	//@ assert record->fields == fields;
	//@ assert \valid_read(record) && !record->nullable;
	//@ assert record->family == GQL_TYPED_RECORD && !record->open;
	//@ assert closed_row(record);
	//@ assert material_record(record);
	return bind_child_record(child, record);
}

#endif
