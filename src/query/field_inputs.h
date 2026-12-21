/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_FIELD_INPUTS_H
#define PG_GQL_FIELD_INPUTS_H

/* Lookup of table-valued constructor fields. */

// codeql[cpp/commented-out-code]
/*@ predicate table_member{L}(List *m, char *key, integer i) =
          item_match(m,key,i) && item_at(m,i)->value->object_family == GQL_TYPED_TABLE; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires record != \null ==> \valid_read(record) && 0 <= type_count(record->constructor_items) <= 2147483647; // @{
    requires field != \null ==> valid_read_string(field); // @{
    requires record != \null && field != \null ==> (\forall integer j; // @{
             0 <= j < type_count(record->constructor_items) ==>
             \valid_read(item_at(record->constructor_items,j)) &&
             (item_at(record->constructor_items,j)->name != \null ==>
               named_item(record->constructor_items,j) && \valid_read(item_at(record->constructor_items,j)->value))); // @{
    assigns \nothing; // @{
    ensures \result == 0 || \result == GQL_TYPED_TABLE; // @{
    ensures record == \null || field == \null ==> \result == 0; // @{
    ensures record != \null && field != \null ==> (\result == GQL_TYPED_TABLE <==>
            (\exists integer j; 0 <= j < type_count(record->constructor_items) &&
             table_member(record->constructor_items,field,j))); // @{
*/
static uint32
table_field_family(const GqlScalarExpr *record, const char *field)
{
	ListCell   *cell;

	if (!record || !field)
		return 0;
	/*@ loop invariant 0 <= cell_index <= type_count(record->constructor_items);
	    loop invariant \forall integer j; 0 <= j < cell_index ==> !table_member(record->constructor_items,field,j);
	    loop assigns cell,cell_index;
	    loop variant type_count(record->constructor_items)-cell_index;
	*/
	foreach(cell, record->constructor_items)
	{
		const GqlConstructorItem *item = lfirst(cell);

		if (item->name && !strcmp(item->name, field) && item->value->object_family == GQL_TYPED_TABLE)
			return GQL_TYPED_TABLE;
	}
	return 0;
}

#endif
