/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_DEFAULTS_H
#define PG_GQL_DESCRIPTOR_DEFAULTS_H

#include "site_domain.h"

/* §18.9 SR 73. Only a bounded list with omitted element type installs
 * a new nullable ANY. A supplied element must survive by identity. */
// codeql[cpp/commented-out-code]
/*@ requires maximum >= -1; // @{
    requires element != &wp_value && element != &wp_any_element; // @{
    assigns \result \from \nothing; // @{
    assigns wp_value.family, wp_value.open, wp_value.scale, wp_value.nullable,
            wp_value.group, wp_value.max_items, wp_any_element; // @{
    assigns wp_value.element \from element, maximum; // @{
    ensures \result == &wp_value && \result->family == GQL_TYPED_LIST; // @{
    ensures \result->nullable == nullable && \result->group == group && \result->max_items == maximum; // @{
    ensures \result->open <==> element == \null && maximum == -1; // @{
    ensures element != \null || maximum == -1 ==> \result->element == element; // @{
    ensures element == \null && maximum >= 0 ==> \result->element == &wp_any_element &&
            \result->element->family == GQL_TYPED_ANY && \result->element->nullable && \result->element->open; // @{
*/
GqlValueType *
gql_list_type(GqlValueType *element, int64 maximum, bool group, bool nullable)
{
	GqlValueType *type = gql_value_type(GQL_TYPED_LIST, nullable);

	type->open = gql_list_is_open(element != NULL, maximum);
	/* §18.9 SR 73. LIST[n] defaults to LIST<ANY>[n]. A null element
	 * pointer is reserved for lists without either constraint. */
	type->element = !element && !type->open ? gql_value_type(GQL_TYPED_ANY, true) : element;
	type->group = group;
	type->max_items = maximum;
	return type;
}

/* §4.8.2. The working record is shared with the singleton table's
 * immutable row descriptor. The table has no order or preference. */
// codeql[cpp/commented-out-code]
/*@ predicate unit_sites{L}(GqlWorkingTypes w) =
      w.record == &wp_unit && w.table == &wp_value && w.table->element == w.record &&
      w.record->family == GQL_TYPED_RECORD && !w.record->nullable && !w.record->open &&
      w.record->fields == \null && w.table->family == GQL_TYPED_TABLE &&
      !w.table->open && !w.table->nullable &&
      !w.ordered && !w.has_preference && w.preferred == \null; // @{
*/
// codeql[cpp/commented-out-code]
/*@ assigns wp_unit, wp_value; // @{
    ensures unit_sites(\result); // @{
*/
GqlWorkingTypes
gql_unit_working_types(void)
{
	GqlValueType *unit = gql_record_type(NIL, false);

	return (GqlWorkingTypes) {.record = unit, .table = gql_binding_table_type(unit, false)};
}

/* The record is immutable and can share the representation of the
 * unit row. Every request owns its own row list and type descriptors. */
// codeql[cpp/commented-out-code]
/*@ assigns wp_unit, wp_value; // @{
    ensures unit_sites(\result.types); // @{
    ensures \result.record == \null && \result.rows != \null; // @{
    ensures type_count(\result.rows) == 1 && root_row(\result.rows) == \result.record; // @{
*/
GqlRootInput
gql_root_input(void)
{
	GqlRootInput root = {.types = gql_unit_working_types(), .record = NIL};

	root.rows = list_make1(root.record);
	return root;
}

#endif
