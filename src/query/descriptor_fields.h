/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_FIELDS_H
#define PG_GQL_DESCRIPTOR_FIELDS_H

#include "record_width.h"

/* Only a field's name can enter the canonical permutation. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(a) && \valid_read(b); // @{
    requires \valid_read(a->field) && \valid_read(b->field); // @{
    requires valid_read_string(a->field->name) && valid_read_string(b->field->name); // @{
    assigns \nothing; // @{
    ensures \result == key_cmp(a->field->name,b->field->name); // @{
*/
static int
field_order(const ListCell *a, const ListCell *b)
{
	const GqlTypeField *l = lfirst(a);
	const GqlTypeField *r = lfirst(b);

	return strcmp(l->name, r->name);
}

/* A successful return certifies both input arities and the sum.
 * A malformed count takes the server's non-returning error path. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures current >= 0 && added >= 0 && current + added <= GQL_MAX_RECORD_FIELDS; // @{
*/
static void
check_record_width(int current, int added)
{
	if (!gql_record_fields_fit(current, added))
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
				 errmsg("GQL record exceeds %d fields", GQL_MAX_RECORD_FIELDS),
				 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
}

/* A match in a canonical heading has smaller names to its left and
 * larger names to its right. No abstract position, sentinel or search
 * direction is needed for a missing key. Only the separate property
 * suffix scan still uses sorted_for and the indexed witness. */
// codeql[cpp/commented-out-code]
/*@ predicate closed_row{L}(GqlValueType *r) =
      r != \null && r->family == GQL_TYPED_RECORD && !r->open; // @{
    predicate named_fields{L}(List *m) =
      \forall integer i; 0 <= i < type_count(m) ==>
          \valid_read(record_field(m,i)) &&
          valid_read_string(record_field(m,i)->name) && record_field(m,i)->type != \null; // @{
    predicate field_hit{L}(List *m, char *key, integer i) =
      0 <= i < type_count(m) && key_cmp(key,record_field(m,i)->name) == 0; // @{
    predicate field_miss{L}(List *m, char *key) =
      \forall integer i; !field_hit(m,key,i); // @{
    predicate comparison_order{L}(List *m, char *key) =
      \forall integer i,j; field_hit(m,key,i) && 0 <= j < type_count(m) ==>
        ((j < i ==> key_cmp(key,record_field(m,j)->name) > 0) &&
         (i < j ==> key_cmp(key,record_field(m,j)->name) < 0)); // @{
    predicate prefix_disjoint{L}(List *left, List *right, integer count) =
      \forall integer i; 0 <= i < count ==> field_miss(right,record_field(left,i)->name); // @{
    predicate disjoint_step{L}(List *left, List *right, integer k) =
      prefix_disjoint(left,right,k) && field_miss(right,record_field(left,k)->name) ==>
      prefix_disjoint(left,right,k+1); // @{
    predicate sorted_for{L}(List *m, char *key) =
      -1 <= key_position(m,key) < type_count(m) &&
      (\forall integer i; 0 <= i < type_count(m) ==>
        ((key_cmp(key,record_field(m,i)->name) == 0 <==> key_position(m,key) == i) &&
         (0 <= key_position(m,key) < i ==> key_cmp(key,record_field(m,i)->name) < 0) &&
         (i < key_position(m,key) ==> key_cmp(key,record_field(m,i)->name) > 0))); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires row == \null || \valid_read(row); // @{
    requires closed_row(row) ==> valid_read_string(name) && named_fields(row->fields) &&
                                comparison_order(row->fields,name); // @{
    assigns \result \from row, *row, name,
      { *record_field(row->fields,i) | integer i; closed_row(row) && 0 <= i < type_count(row->fields) }; // @{
    ensures !closed_row(row) ==> \result == \null; // @{
    ensures closed_row(row) ==> (\result == \null <==> field_miss(row->fields,name)); // @{
    ensures closed_row(row) ==> (\forall integer i; field_hit(row->fields,name,i) ==>
            \result == record_field(row->fields,i)->type); // @{
*/
/* Fields in closed records are unique and sorted by field_order. */
GqlValueType *
gql_closed_field_type(const GqlValueType *row, const char *name)
{
	int			lo = 0;
	int			hi;

	if (!gql_closed_record(row))
		return NULL;
	hi = list_length(row->fields);
	/*@ loop invariant 0 <= lo <= hi <= type_count(row->fields);
	    loop invariant \forall integer i; field_hit(row->fields,name,i) ==> lo <= i < hi;
	    loop assigns lo, hi;
	    loop variant hi - lo;
	*/
	while (lo < hi)
	{
		int			mid = gql_field_midpoint(lo, hi);
		const GqlTypeField *item = list_nth(row->fields, mid);
		int			cmp = strcmp(name, item->name);

		//@ assert cmp == key_cmp(name,record_field(row->fields,mid)->name);
		/*@ assert \forall integer i; field_hit(row->fields,name,i) ==>
		          ((i < mid ==> cmp < 0) && (mid < i ==> cmp > 0)); */
		if (!cmp)
		{
			//@ assert field_hit(row->fields,name,mid);
			//@ assert !field_miss(row->fields,name);
			//@ assert \forall integer i; field_hit(row->fields,name,i) ==> i == mid;
			//@ assert item->type == record_field(row->fields,mid)->type;
			/*@ assert \exists integer i; field_hit(row->fields,name,i) &&
			          item->type == record_field(row->fields,i)->type &&
			          (\forall integer j; field_hit(row->fields,name,j) ==> j == i); */
			return item->type;
		}
		//@ assert !field_hit(row->fields,name,mid);
		/*@ assert \forall integer i; field_hit(row->fields,name,i) ==>
		          ((cmp < 0 ==> i < mid) && (cmp > 0 ==> mid < i)); */
		gql_field_narrow(&lo, &hi, mid, cmp);
	}
	//@ assert field_miss(row->fields,name);
	return NULL;
}

/* §4.15.4. Use only names from the second descriptor. Keep the original
 * field descriptors, including every nested constraint and nullability. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(left) && \valid_read(right); // @{
    requires closed_row(left) && closed_row(right); // @{
    requires named_fields(left->fields) && named_fields(right->fields); // @{
    requires \forall integer i; 0 <= i < type_count(left->fields) ==>
             comparison_order(right->fields,record_field(left->fields,i)->name); // @{
    assigns \nothing; // @{
    ensures \result <==> (\forall integer i; 0 <= i < type_count(left->fields) ==>
         field_miss(right->fields,record_field(left->fields,i)->name)); // @{
*/
bool
gql_disjoint_record_types(const GqlValueType *left, const GqlValueType *right)
{
	int			n;

	if (!gql_closed_record(left) || !gql_closed_record(right))
		elog(ERROR, "GQL field comparison requires closed record types");
	n = list_length(left->fields);
	/*@ loop invariant 0 <= i <= type_count(left->fields);
	    loop invariant prefix_disjoint(left->fields,right->fields,i);
	    loop assigns i;
	    loop variant type_count(left->fields) - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlTypeField *field = list_nth(left->fields, i);

		//@ assert disjoint_step(left->fields,right->fields,i);
		if (gql_closed_field_type(right, field->name))
			return false;
		//@ assert field_miss(right->fields,record_field(left->fields,i)->name);
		//@ assert disjoint_step(left->fields,right->fields,i);
		//@ assert prefix_disjoint(left->fields,right->fields,i+1);
	}
	return true;
}

#endif
