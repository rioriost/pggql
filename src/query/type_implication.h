/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_TYPE_IMPLICATION_H
#define PG_GQL_TYPE_IMPLICATION_H

/* §4.13.2.7, §18.1 SR 6-9. A key inferred from labels unique to one
 * declaration cannot imply a constraint on a different declaration.
 * For explicit keys check both directions regardless of declaration order. */
// codeql[cpp/commented-out-code]
/*@ predicate complete_labels(List *a, List *b) =
       \forall integer i; 0 <= i < type_count(b) ==> label_position(a,b,i) >= 0; // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sub) && \valid_read(super); // @{
    requires label_names(sub->labels) && label_names(super->key_labels) && label_names(super->labels); // @{
    requires ordered_labels(sub->labels,super->key_labels) && ordered_labels(sub->labels,super->labels); // @{
    requires \valid_read(super->property_record) && \valid_read(sub->property_record); // @{
    requires property_lists(super->property_record->fields,sub->property_record->fields); // @{
    requires mismatch_index(super->property_record->fields,sub->property_record->fields); // @{
    assigns \nothing; // @{
    ensures super->key_labels != \null && complete_labels(sub->labels,super->key_labels) ==>
        complete_labels(sub->labels,super->labels) &&
        accepts_properties(super->property_record,sub->property_record); // @{
*/
static void
check_node_implication(GqlParser *parser, const GqlElementType *sub, const GqlElementType *super)
{
	if (super->key_labels == NIL || !contains_type_labels(sub->labels, super->key_labels))
		return;
	if (!contains_type_labels(sub->labels, super->labels) ||
		!property_shape_matches(super->property_record, sub->property_record))
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"GQL node type does not satisfy the labels and property types implied by a key");
}

#endif
