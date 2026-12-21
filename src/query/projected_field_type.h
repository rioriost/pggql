/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PROJECTED_FIELD_TYPE_H
#define PG_GQL_PROJECTED_FIELD_TYPE_H

/* Reading a field of a null record returns NULL even when the field
 * type of a material record rejects NULL. */
// codeql[cpp/commented-out-code]
/*@ requires record == \null || \valid_read(record); // @{
    requires closed_row(record) ==> valid_read_string(name) && named_fields(record->fields) &&
                                   comparison_order(record->fields,name); // @{
    requires closed_row(record) ==> (\forall integer i; field_hit(record->fields,name,i) ==>
             \valid_read(record_field(record->fields,i)->type)); // @{
    requires closed_row(record) && record->nullable ==>
             (\forall integer i; field_hit(record->fields,name,i) ==>
              projection_variant_input(record_field(record->fields,i)->type)); // @{
    assigns \result \from record,*record,name,
        { *record_field(record->fields,i) | integer i; closed_row(record) && 0 <= i < type_count(record->fields) },
        { *record_field(record->fields,i)->type | integer i; closed_row(record) && field_hit(record->fields,name,i) }; // @{
    ensures (\result == \null) <==> !closed_row(record) || field_miss(record->fields,name); // @{
    ensures closed_row(record) ==>
        (\forall integer i; field_hit(record->fields,name,i) &&
         (!record->nullable || record_field(record->fields,i)->type->nullable) ==>
         \result == record_field(record->fields,i)->type); // @{
    ensures \result != \null ==> \valid_read(\result); // @{
    ensures \result != \null && record->nullable ==> \result->nullable; // @{
    ensures closed_row(record) && field_hit(record->fields,name,wp_projected_field_slot) ==>
        \result->family == record_field(record->fields,wp_projected_field_slot)->type->family; // @{
    ensures closed_row(record) && field_hit(record->fields,name,wp_projected_field_slot) ==>
        \result->element == record_field(record->fields,wp_projected_field_slot)->type->element; // @{
    ensures closed_row(record) && record->nullable && field_hit(record->fields,name,wp_projected_field_slot) ==>
        projection_variant_shape(record_field(record->fields,wp_projected_field_slot)->type,\result); // @{
    ensures record != \null ==> record->nullable == \old(record->nullable) &&
                                record->fields == \old(record->fields); // @{
    ensures closed_row(record) ==>
        (\forall integer i; field_hit(record->fields,name,i) ==>
         record_field(record->fields,i)->type->nullable == \old(record_field(record->fields,i)->type->nullable)); // @{
*/
static GqlValueType *
gql_projected_field_type(const GqlValueType *record, const char *name)
{
	GqlValueType *field = gql_closed_field_type(record, name);

	/*@ assert field != \null ==> closed_row(record) &&
	        (\exists integer i; field_hit(record->fields,name,i) && field == record_field(record->fields,i)->type); */
	/*@ assert closed_row(record) && field_hit(record->fields,name,wp_projected_field_slot) ==>
	        field == record_field(record->fields,wp_projected_field_slot)->type; */
	return field && record->nullable ? gql_type_variant(field, true) : field;
}

#endif
