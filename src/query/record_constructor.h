/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RECORD_CONSTRUCTOR_H
#define PG_GQL_RECORD_CONSTRUCTOR_H

/* Sorting a copy leaves the caller's physical column order intact.
 * The server supplies a nondecreasing permutation. The full scan
 * enforces a strict increase, rejecting equal names. */
// codeql[cpp/commented-out-code]
/*@ requires fields == \null || named_fields(fields); // @{
    assigns \result \from \nothing; // @{
    assigns wp_unit.family, wp_unit.open, wp_unit.scale, wp_unit.max_items, wp_unit.nullable; // @{
    assigns wp_unit.fields \from fields; // @{
    ensures \result == &wp_unit && \result->family == GQL_TYPED_RECORD; // @{
    ensures !\result->open && \result->nullable == nullable && \result->max_items == -1; // @{
    ensures fields == \null <==> \result->fields == \null; // @{
    ensures \result->fields == sorted_fields(copied_list(fields)); // @{
    ensures 0 <= type_count(\result->fields) == type_count(fields) <= GQL_MAX_RECORD_FIELDS; // @{
    ensures named_fields{Pre}(\result->fields); // @{
    ensures \forall integer j; 1 <= j < type_count(\result->fields) ==>
            \old(key_cmp(record_field(sorted_fields(copied_list(fields)),j-1)->name,
                         record_field(sorted_fields(copied_list(fields)),j)->name)) < 0; // @{
*/
GqlValueType *
gql_record_type(List *fields, bool nullable)
{
	GqlValueType *type = gql_value_type(GQL_TYPED_RECORD, nullable);
	List	   *sorted;

	check_record_width(0, list_length(fields));
	type->open = false;
	sorted = list_copy(fields);
	list_sort(sorted, field_order);
	/*@ loop invariant 1 <= i <= type_count(fields) + 1;
	    loop invariant \forall integer j; 1 <= j < i ==>
	        key_cmp(record_field(sorted,j-1)->name,record_field(sorted,j)->name) < 0;
	    loop assigns i;
	    loop variant type_count(fields) - i;
	*/
	for (int i = 1; i < list_length(sorted); i++)
	{
		if (!field_order(list_nth_cell(sorted, i - 1), list_nth_cell(sorted, i)))
			ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
							errmsg("duplicate GQL record field type")));
		//@ assert key_cmp(record_field(sorted,i-1)->name,record_field(sorted,i)->name) < 0;
		/*@ assert \forall integer j; 1 <= j < i + 1 ==>
		          key_cmp(record_field(sorted,j-1)->name,record_field(sorted,j)->name) < 0; */
	}
	type->fields = sorted;
	return type;
}

#endif
