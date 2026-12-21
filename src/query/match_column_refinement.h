/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_MATCH_COLUMN_REFINEMENT_H
#define PG_GQL_MATCH_COLUMN_REFINEMENT_H

/* Update the descriptor of a previously found column in place. The
 * planner supplies a prefix-owned field when the descriptor is nullable.
 * The fixed NODE and EDGE proof models that field with wp_field and
 * a separate allocated variant with wp_variant_value. */
// codeql[cpp/commented-out-code]
/*@ requires field == &wp_field && \valid_read(field->type); // @{
    requires !grouped && (family == GQL_TYPED_NODE || family == GQL_TYPED_EDGE); // @{
    ensures \result == columns; // @{

    behavior keep:
      assumes nullable || !field->type->nullable || field->type->family != family; // @{
      assigns \result \from columns; // @{
      ensures field->type == \old(field->type); // @{

    behavior materialize:
      assumes !nullable && field->type->nullable && field->type->family == family; // @{
      requires \valid(&field->type) && \valid(&wp_variant_value); // @{
      requires \separated(field,field->type,&wp_variant_value); // @{
      assigns \result \from columns; // @{
      assigns wp_field.type \from \nothing; // @{
      assigns wp_variant_value \from *field->type; // @{
      ensures field->type == &wp_variant_value; // @{
    complete behaviors;
    disjoint behaviors;
*/
static inline List *
refine_match_column(List *columns, GqlTypeField *field, uint32 family, bool grouped, bool nullable)
{
	if (!nullable && field->type->nullable &&
		field->type->family == (grouped ? GQL_TYPED_LIST : family))
	{
		GqlValueType *variant = gql_type_variant(field->type, false);

		/*@ assert variant == &wp_variant_value; */
		/*@ assert *variant == { \at(*field->type,Pre) \with .nullable = (bool) 0 }; */
		field->type = variant;
	}
	return columns;
}

/* Only nullable fields can need refinement. Give the prefix its own
 * field wrapper while sharing the immutable name and type descriptor. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(slot) && \valid_read(slot->field); // @{
    requires \valid_read(slot->field->type); // @{

    behavior reuse:
      assumes !slot->field->type->nullable; // @{
      assigns \nothing; // @{
      ensures slot->field == \old(slot->field); // @{

    behavior copy:
      assumes slot->field->type->nullable; // @{
      requires \valid(slot) && \valid(&wp_field); // @{
      requires \separated(slot,slot->field,slot->field->type,&wp_field); // @{
      requires \separated(&wp_field,slot->field->name); // @{
      assigns slot->field \from \nothing; // @{
      assigns wp_field.name \from slot->field->name; // @{
      assigns wp_field.type \from slot->field->type; // @{
      ensures slot->field == &wp_field && \separated(slot->field,\old(slot->field)); // @{
      ensures wp_field.name == \old(slot->field->name); // @{
      ensures wp_field.type == \old(slot->field->type); // @{

    complete behaviors;
    disjoint behaviors;
*/
static inline void
copy_nullable_match_field(ListCell *slot)
{
	GqlTypeField *field = lfirst(slot);

	if (field->type->nullable)
		lfirst(slot) = gql_type_field(field->name, field->type);
}

#endif /* PG_GQL_MATCH_COLUMN_REFINEMENT_H */
