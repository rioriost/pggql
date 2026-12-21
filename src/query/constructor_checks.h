/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_CONSTRUCTOR_CHECKS_H
#define PG_GQL_CONSTRUCTOR_CHECKS_H

/* Field lookup and the outer assignment shape. Value checks follow separately. */

// codeql[cpp/commented-out-code]
/*@ predicate named_item{L}(List *m, integer i) =
      \valid_read(item_at(m,i)) && valid_read_string(item_at(m,i)->name); // @{
    predicate item_match{L}(List *m, char *key, integer i) =
      item_at(m,i)->name != \null && key_cmp(item_at(m,i)->name,key) == 0; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(record) && valid_read_string(name); // @{
    requires !record->alternate_frame ==> (\forall integer i; 0 <= i < type_count(record->constructor_items) ==>
             \valid_read(item_at(record->constructor_items,i)) &&
             (item_at(record->constructor_items,i)->name != \null ==> named_item(record->constructor_items,i))); // @{
    assigns \result \from record, *record, name,
            { *item_at(m,i) | List *m, integer i; m == record->constructor_items &&
              !record->alternate_frame && 0 <= i < type_count(m) }; // @{
    ensures record->alternate_frame != \null ==> \result == \null; // @{
    ensures record->alternate_frame == \null ==> (\result == \null <==>
            (\forall integer i; 0 <= i < type_count(record->constructor_items) ==>
             !item_match(record->constructor_items,name,i))); // @{
    ensures record->alternate_frame == \null ==> (\forall integer i; 0 <= i < type_count(record->constructor_items) &&
            item_match(record->constructor_items,name,i) &&
            (\forall integer j; 0 <= j < i ==> !item_match(record->constructor_items,name,j))
            ==> \result == item_at(record->constructor_items,i)); // @{
*/
static const GqlConstructorItem *
framed_column_item(const GqlScalarExpr *record, const char *name)
{
	int			n;

	if (record->alternate_frame)
		return NULL;
	n = list_length(record->constructor_items);

	/*@ loop invariant 0 <= i <= n == type_count(record->constructor_items);
	    loop invariant \forall integer j; 0 <= j < i ==> !item_match(record->constructor_items,name,j);
	    loop assigns i;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlConstructorItem *item = list_nth(record->constructor_items, i);

		if (item->name && !strcmp(item->name, name))
			return item;
	}
	return NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(shape) && 0 < type_count(items) && \valid_read(item_at(items,0)); // @{
    requires item_at(items,0)->name != \null && shape->type == RECORDOID &&
             type_count(items) == type_count(shape->fields) ==>
             (\forall integer i; 0 <= i < type_count(items) ==> named_item(items,i) &&
              \valid_read(shape_field(shape->fields,i)) && valid_read_string(shape_field(shape->fields,i)->name)); // @{
    assigns \nothing; // @{
    ensures item_at(items,0)->name == \null ==>
            (\result <==> shape->type == ANYARRAYOID &&
             (trim || shape->max_items == 0 || type_count(items) <= shape->max_items)); // @{
    ensures item_at(items,0)->name != \null ==>
            (\result <==> shape->type == RECORDOID && type_count(items) == type_count(shape->fields) &&
             (\forall integer i; 0 <= i < type_count(items) ==>
              key_cmp(item_at(items,i)->name,shape_field(shape->fields,i)->name) == 0)); // @{
*/
static bool
constructor_matches_shape(const List *items, const GqlTypedLimit *shape, bool trim)
{
	const GqlConstructorItem *first = list_nth(items, 0);

	if (first->name == NULL)
		return shape->type == ANYARRAYOID &&
			(trim || !shape->max_items || list_length(items) <= shape->max_items);
	if (shape->type != RECORDOID || list_length(items) != list_length(shape->fields))
		return false;
	/*@ loop invariant 0 <= i <= type_count(items);
	    loop invariant \forall integer j; 0 <= j < i ==>
	                   key_cmp(item_at(items,j)->name,shape_field(shape->fields,j)->name) == 0;
	    loop assigns i;
	    loop variant type_count(items) - i;
	*/
	for (int i = 0; i < list_length(items); i++)
	{
		const GqlConstructorItem *item = list_nth(items, i);
		const GqlTypeTest *field = lfirst(list_nth_cell(shape->fields, i));

		if (strcmp(item->name, field->name) != 0)
			return false;
	}
	return true;
}

// codeql[cpp/commented-out-code]
/*@ predicate nonempty_items(List *m) =
      m != \null && 0 < type_count(m) <= 2147483647; // @{
    logic GqlConstructorItem *frame_child{L}(GqlConstructorItem *p) =
      item_at(p->value->constructor_items,0); // @{
    predicate leading_branch{L}(GqlConstructorItem *p, integer n) =
      \valid_read(p) && (p->column >= 0 ||
        (n > 0 && \valid_read(p->value) && nonempty_items(p->value->constructor_items) &&
         leading_branch(frame_child(p),n-1))); // @{
    logic integer leading_column{L}(GqlConstructorItem *p, integer n) =
      n <= 0 || p->column >= 0 ? p->column : leading_column(frame_child(p),n-1); // @{
*/

/* Constructor leaves are contiguous in depth-first order. Rebase a
 * projected subtree without changing the shared parent layout. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr) && nonempty_items(expr->constructor_items); // @{
    requires leading_branch(item_at(expr->constructor_items,0),2147483647); // @{
    assigns \nothing; // @{
    ensures \result >= 0; // @{
    ensures \result == leading_column(item_at(expr->constructor_items,0),2147483647); // @{
*/
static int
first_frame_column(const GqlScalarExpr *expr)
{
	const GqlConstructorItem *field = linitial(expr->constructor_items);

	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant leading_branch(field,remaining);
	    loop invariant leading_column(field,remaining) ==
	                   leading_column(item_at(expr->constructor_items,0),2147483647);
	    loop assigns field,remaining;
	    loop variant remaining;
	*/
	while (field->column < 0)
	{
		//@ assert remaining > 0 && \valid_read(field->value);
		//@ assert nonempty_items(field->value->constructor_items);
		//@ assert leading_branch(frame_child(field),remaining-1);
		//@ assert leading_column(field,remaining) == leading_column(frame_child(field),remaining-1);
		//@ ghost remaining--;
		field = linitial(field->value->constructor_items);
	}
	return field->column;
}

// codeql[cpp/commented-out-code]
/*@ requires nonempty_items(items); // @{
    requires leading_branch(item_at(items,0),2147483648); // @{
    assigns \nothing; // @{
    ensures \result >= 0; // @{
    ensures \result == leading_column(item_at(items,0),2147483648); // @{
*/
static int
list_frame_start(const List *items)
{
	const GqlConstructorItem *first = linitial(items);

	return first->column < 0 ? first_frame_column(first->value) : first->column;
}

// codeql[cpp/commented-out-code]
/*@ logic GqlConstructorItem *trailing_item{L}(GqlScalarExpr *p) =
      item_at(p->constructor_items,type_count(p->constructor_items)-1); // @{
    predicate trailing_branch{L}(GqlScalarExpr *p, integer n) =
      \valid_read(p) && (p->nullable_frame_member ||
        (nonempty_items(p->constructor_items) && \valid_read(trailing_item(p)) &&
         (trailing_item(p)->column >= 0 || (n > 0 && trailing_branch(trailing_item(p)->value,n-1))))); // @{
    predicate trailing_optional{L}(GqlScalarExpr *p, integer n) =
      p->nullable_frame_member ||
      (n > 0 && trailing_item(p)->column < 0 && trailing_optional(trailing_item(p)->value,n-1)); // @{
*/

/* One optional constructor at the end may use an additional slot
 * beyond its maximum width for NULL. It cannot also be the parent
 * of another optional constructor: the two marks would coincide. */
// codeql[cpp/commented-out-code]
/*@ requires trailing_branch(part,2147483647); // @{
    assigns \nothing; // @{
    ensures \result <==> trailing_optional(part,2147483647); // @{
*/
static bool
has_optional_frame(const GqlScalarExpr *part)
{
	//@ ghost int remaining = 2147483647;
	/*@ loop invariant 0 <= remaining;
	    loop invariant trailing_branch(part,remaining);
	    loop invariant trailing_optional(part,remaining) <==>
	                   trailing_optional(\at(part,Pre),2147483647);
	    loop assigns part,remaining;
	    loop variant remaining;
	*/
	while (!part->nullable_frame_member)
	{
		const GqlConstructorItem *last = llast(part->constructor_items);

		//@ assert last == trailing_item(part);
		//@ assert \valid_read(last);
		if (last->column >= 0)
			return false;
		//@ assert remaining > 0 && trailing_branch(last->value,remaining-1);
		//@ assert trailing_optional(part,remaining) <==> trailing_optional(last->value,remaining-1);
		//@ ghost remaining--;
		part = last->value;
	}
	return true;
}

#endif
