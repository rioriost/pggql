/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_WORKING_RECORDS_H
#define PG_GQL_WORKING_RECORDS_H

/* Compare every name by content. The absence test is independent of
 * the abstract key positions used by binary search. */
// codeql[cpp/commented-out-code]
/*@ predicate absent_from{L}(GqlTypeField *f, List *other) =
      \forall integer k; 0 <= k < type_count(other) ==>
          key_cmp(f->name,record_field(other,k)->name) != 0; // @{
*/

/* §4.15.4. This operation replaces a shared field, even if its old and
 * new types have no common static type. Neither source may be changed.
 * Both descriptors have already been canonicalized by gql_record_type. */
// codeql[cpp/commented-out-code]
/*@ requires type_count(\null) == 0; // @{
    requires \valid_read(original) && \valid_read(incoming); // @{
    requires \separated(original,&wp_merge) && \separated(incoming,&wp_merge); // @{
    requires closed_row(original) && closed_row(incoming); // @{
    requires named_fields(original->fields) && named_fields(incoming->fields); // @{
    requires 0 <= type_count(original->fields) <= GQL_MAX_RECORD_FIELDS; // @{
    requires 0 <= type_count(incoming->fields) <= GQL_MAX_RECORD_FIELDS; // @{
    assigns \result \from \nothing; // @{
    assigns wp_merge; // @{
    ensures \result == &wp_merge && closed_row(\result); // @{
    ensures \result->nullable <==> \old(original->nullable) || \old(incoming->nullable); // @{
    ensures type_count(\old(original->fields)) <= type_count(\result->fields) <= GQL_MAX_RECORD_FIELDS; // @{
    ensures type_count(\old(incoming->fields)) <= type_count(\result->fields) <=
            type_count(\old(original->fields)) + type_count(\old(incoming->fields)); // @{
    ensures 0 <= wp_slot < type_count(\old(original->fields)) &&
            absent_from{Pre}(record_field(\old(original->fields),wp_slot),\old(incoming->fields)) ==>
            contains_field(\result->fields,record_field(\old(original->fields),wp_slot)); // @{
    ensures \forall integer j; 0 <= j < type_count(\old(incoming->fields)) ==>
            contains_field(\result->fields, record_field(\old(incoming->fields),j)); // @{
    ensures \forall GqlTypeField *f; contains_field(\result->fields,f) ==>
            contains_field(\old(original->fields),f) || contains_field(\old(incoming->fields),f); // @{
*/
GqlValueType *
gql_amend_record_type(const GqlValueType *original, const GqlValueType *incoming)
{
	GqlValueType *row;
	List	   *fields = NIL;
	int			i = 0;
	int			j = 0;

	if (!gql_closed_record(original) || !gql_closed_record(incoming))
		elog(ERROR, "GQL record amendment requires two closed record types");
	/*@ loop invariant 0 <= i <= type_count(original->fields);
	    loop invariant 0 <= j <= type_count(incoming->fields);
	    loop invariant 0 <= wp_slot < i &&
	            absent_from(record_field(original->fields,wp_slot),incoming->fields) ==>
	            contains_field(fields,record_field(original->fields,wp_slot));
	    loop invariant i <= type_count(fields) <= i+j;
	    loop invariant j <= type_count(fields) <= GQL_MAX_RECORD_FIELDS;
	    loop invariant \forall integer k; 0 <= k < j ==>
	            contains_field(fields,record_field(incoming->fields,k));
	    loop invariant \forall GqlTypeField *f; contains_field(fields,f) ==>
	            contains_field(original->fields,f) || contains_field(incoming->fields,f);
	    loop assigns fields,i,j;
	    loop variant type_count(original->fields) + type_count(incoming->fields) - i - j;
	*/
	while (i < list_length(original->fields) || j < list_length(incoming->fields))
	{
		GqlTypeField *left = i < list_length(original->fields) ? list_nth(original->fields, i) : NULL;
		GqlTypeField *right = j < list_length(incoming->fields) ? list_nth(incoming->fields, j) : NULL;
		int			order = left && right ? strcmp(left->name, right->name) : 0;
		int			step = gql_record_merge_step(left != NULL, right != NULL, order);
		GqlTypeField *chosen = step == 1 ? left : right;

		/* Shared names contribute one field, even at the limit. */
		check_record_width(list_length(fields), 1);
		//@ assert step == 1 || right == record_field(incoming->fields,j);
		//@ assert step != 1 || left == record_field(original->fields,i);
		//@ assert step != 1 || contains_field(original->fields,left);
		//@ assert step == 1 || contains_field(incoming->fields,right);
		//@ assert contains_field(original->fields,chosen) || contains_field(incoming->fields,chosen);
		//@ assert step != 3 || key_cmp(left->name,record_field(incoming->fields,j)->name) == 0;
		//@ assert step != 3 || !absent_from(record_field(original->fields,i),incoming->fields);
		fields = lappend(fields, chosen);
		//@ assert step != 1 || contains_field(fields,record_field(original->fields,i));
		/*@ assert 0 <= wp_slot < i &&
		          absent_from(record_field(original->fields,wp_slot),incoming->fields) ==>
		          contains_field(fields,record_field(original->fields,wp_slot)); */
		//@ assert step == 1 || contains_field(fields,record_field(incoming->fields,j));
		/*@ assert \forall integer k; 0 <= k < j ==>
		        contains_field(fields,record_field(incoming->fields,k)); */
		/*@ assert \forall GqlTypeField *f; contains_field(fields,f) && f != chosen ==>
		        contains_field(original->fields,f) || contains_field(incoming->fields,f); */
		/*@ assert \forall GqlTypeField *f; contains_field(fields,f) ==>
		        contains_field(original->fields,f) || contains_field(incoming->fields,f); */
		if (step != 2)
		{
			/*@ assert 0 <= wp_slot < i + 1 &&
			          absent_from(record_field(original->fields,wp_slot),incoming->fields) ==>
			          contains_field(fields,record_field(original->fields,wp_slot)); */
			i++;
		}
		if (step != 1)
		{
			/*@ assert \forall integer k; 0 <= k < j + 1 ==>
			        contains_field(fields,record_field(incoming->fields,k)); */
			j++;
		}
	}
	row = gql_value_type(GQL_TYPED_RECORD,
						 gql_amended_nullable(original->nullable, incoming->nullable));
	row->open = false;
	row->fields = fields;
	return row;
}

/* A preferred sequence need not be sorted. Only the lookup in names
 * relies on binary search. Keep the descriptor pointer of each match. */
// codeql[cpp/commented-out-code]
/*@ predicate indexed_once(List *src) =
      \forall integer k; 0 <= k < type_count(src) ==> field_slot(src,record_field(src,k)) == k; // @{
    logic integer source_index(List *src, List *dst, integer i) =
      field_slot(src,record_field(dst,i)); // @{
    predicate in_sequence(List *src, integer n, List *dst) =
      (\forall integer k; 0 <= k < type_count(dst) ==> 0 <= source_index(src,dst,k) < n) &&
      (\forall integer k; 1 <= k < type_count(dst) ==>
           source_index(src,dst,k-1) < source_index(src,dst,k)); // @{
*/
// codeql[cpp/commented-out-code]
/*@ predicate searchable{L}(List *fields, GqlValueType *names) =
      \valid_read(names) && closed_row(names) && named_fields(names->fields) &&
      named_fields(fields) && 0 <= type_count(fields) <= GQL_MAX_RECORD_FIELDS &&
      (\forall integer i; 0 <= i < type_count(fields) ==>
         comparison_order(names->fields,record_field(fields,i)->name)); // @{
    predicate selected{L}(List *fields, GqlValueType *names, boolean keep, integer i) =
      (!field_miss(names->fields,record_field(fields,i)->name) <==> keep); // @{
    predicate selection{L}(List *fields, GqlValueType *names, boolean keep, integer n, List *result) =
      0 <= type_count(result) <= n &&
      (\forall integer i; 0 <= i < n && selected(fields,names,keep,i) ==>
          contains_field(result,record_field(fields,i))) &&
      (\forall GqlTypeField *f; contains_field(result,f) ==>
          (contains_field(fields,f) && (!field_miss(names->fields,f->name) <==> keep))); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires type_count(\null) == 0; // @{
    requires searchable(fields,names); // @{
    assigns \result \from fields,names,keep,*names,
            { *record_field(fields,i) | integer i; 0 <= i < type_count(fields) },
            { *record_field(names->fields,i) | integer i; 0 <= i < type_count(names->fields) }; // @{
    ensures indexed_once(fields) ==> in_sequence(fields,type_count(fields),\result); // @{
    ensures selection(fields,names,keep != 0,type_count(fields),\result); // @{
*/
static List *
select_record_fields(List *fields, const GqlValueType *names, bool keep)
{
	List	   *result = NIL;
	int			n = list_length(fields);

	/*@ loop invariant 0 <= i <= type_count(fields);
	    loop invariant indexed_once(fields) ==> in_sequence(fields,i,result);
	    loop invariant selection(fields,names,keep != 0,i,result);
	    loop assigns i,result;
	    loop variant type_count(fields) - i;
	*/
	for (int i = 0; i < n; i++)
	{
		GqlTypeField *field = list_nth(fields, i);

		bool		include = (gql_closed_field_type(names, field->name) != NULL) == keep;

		//@ assert include <==> selected(fields,names,keep != 0,i);
		if (include)
		{
			result = lappend(result, field);
			//@ assert contains_field(result,field);
			//@ assert indexed_once(fields) ==> source_index(fields,result,type_count(result)-1) == i;
			/*@ assert indexed_once(fields) ==> (\forall integer k; 0 <= k < type_count(result)-1 ==>
			          0 <= source_index(fields,result,k) < i); */
			/*@ assert indexed_once(fields) ==> (\forall integer k; 1 <= k < type_count(result)-1 ==>
			          source_index(fields,result,k-1) < source_index(fields,result,k)); */
			/*@ assert indexed_once(fields) && type_count(result) >= 2 ==>
			          source_index(fields,result,type_count(result)-2) < i; */
			/*@ assert indexed_once(fields) ==> (\forall integer k; 1 <= k < type_count(result) ==>
			          source_index(fields,result,k-1) < source_index(fields,result,k)); */
			/*@ assert indexed_once(fields) ==> (\forall integer k; 0 <= k < type_count(result) ==>
			          0 <= source_index(fields,result,k) < i+1); */
			//@ assert indexed_once(fields) ==> in_sequence(fields,i+1,result);
			/*@ assert \forall GqlTypeField *f; contains_field(result,f) && f != field ==>
			          (contains_field(fields,f) && (!field_miss(names->fields,f->name) <==> keep != 0)); */
		}
		/*@ assert \forall integer k; 0 <= k < i && selected(fields,names,keep != 0,k) ==>
		          contains_field(result,record_field(fields,k)); */
		/*@ assert \forall integer k; 0 <= k < i+1 && selected(fields,names,keep != 0,k) ==>
		          contains_field(result,record_field(fields,k)); */
		/*@ assert \forall GqlTypeField *f; contains_field(result,f) ==>
		          (contains_field(fields,f) && (!field_miss(names->fields,f->name) <==> keep != 0)); */
		/*@ assert selection(fields,names,keep != 0,i+1,result); */
	}
	return result;
}

// codeql[cpp/commented-out-code]
/*@ requires type_count(\null) == 0; // @{
    requires \valid_read(row) && closed_row(row) && searchable(row->fields,names); // @{
    requires \separated(row,&wp_merge) && \separated(names,&wp_merge); // @{
    assigns \result \from \nothing; // @{
    assigns wp_merge; // @{
    ensures \result == &wp_merge && closed_row(\result) && \result->nullable == \old(row->nullable); // @{
    ensures indexed_once(\old(row->fields)) ==> in_sequence(\old(row->fields),
            type_count(\old(row->fields)),\result->fields); // @{
    ensures selection{Pre}(\old(row->fields),names,keep != 0,type_count(\old(row->fields)),\result->fields); // @{
*/
GqlValueType *
gql_filter_record_type(const GqlValueType *row, const GqlValueType *names, bool keep)
{
	GqlValueType *result;
	List	   *fields;

	if (!gql_closed_record(row) || !gql_closed_record(names))
		elog(ERROR, "GQL field selection requires closed record types");
	fields = select_record_fields(row->fields, names, keep);
	result = gql_value_type(GQL_TYPED_RECORD, row->nullable);
	result->open = false;
	result->fields = fields;
	return result;
}

/* Construct the canonical type and its optional permutation from the
 * same field list. gql_record_type sorts a copy and rejects duplicates. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(record) && closed_row(record) && named_fields(record->fields); // @{
    requires \separated(record,&wp_unit) && \separated(record,&wp_value); // @{
    requires named_fields(fields); // @{
    requires \forall integer i; 0 <= i < type_count(record->fields) ==>
             \separated(record_field(record->fields,i), &wp_unit); // @{
    requires \forall integer i; 0 <= i < type_count(sorted_fields(copied_list(fields))) ==>
             \separated(record_field(sorted_fields(copied_list(fields)),i), &wp_unit); // @{
    requires \forall integer i; 0 <= i < type_count(record->fields) ==>
             comparison_order(sorted_fields(copied_list(fields)),record_field(record->fields,i)->name); // @{
    assigns wp_unit,wp_value; // @{
    ensures \result.record == record && \result.table == &wp_value; // @{
    ensures \result.table->family == GQL_TYPED_TABLE && !\result.table->open && !\result.table->nullable; // @{
    ensures \result.table->element == &wp_unit && wp_unit.family == GQL_TYPED_RECORD && !wp_unit.open && !wp_unit.nullable; // @{
    ensures wp_unit.fields == sorted_fields(copied_list(fields)); // @{
    ensures \forall integer i; 0 <= i < type_count(\old(record->fields)) ==>
            field_miss{Pre}(wp_unit.fields,\old(record_field(record->fields,i)->name)); // @{
    ensures !\result.ordered && \result.has_preference == prefer; // @{
    ensures \result.preferred == (prefer ? preferred_copy(fields) : (List *) \null); // @{
    ensures prefer ==> type_count(\result.preferred) == type_count(fields); // @{
    ensures prefer ==> (\forall integer i; 0 <= i < type_count(fields) ==>
             record_field(\result.preferred,i) == record_field(fields,i)); // @{
*/
GqlWorkingTypes
gql_working_table(const GqlValueType *record, List *fields, bool prefer)
{
	GqlValueType *row = gql_record_type(fields, false);
	GqlWorkingTypes result = {.record = record, .has_preference = prefer};

	//@ assert record->fields == \at(record->fields,Pre);
	/*@ assert \forall integer i; 0 <= i < type_count(record->fields) ==>
	      record_field(record->fields,i)->name == \at(record_field(record->fields,i)->name,Pre) &&
	      record_field(record->fields,i)->type == \at(record_field(record->fields,i)->type,Pre); */
	/*@ assert \forall integer i; 0 <= i < type_count(row->fields) ==>
	      record_field(row->fields,i)->name == \at(record_field(sorted_fields(copied_list(fields)),i)->name,Pre) &&
	      record_field(row->fields,i)->type == \at(record_field(sorted_fields(copied_list(fields)),i)->type,Pre); */
	//@ assert named_fields(record->fields) && named_fields(row->fields);
	/*@ assert \forall integer i; 0 <= i < type_count(record->fields) ==>
	      comparison_order(row->fields,record_field(record->fields,i)->name); */
	/* §4.8.1. A field belongs to exactly one site in a working
	 * context. A nested field with the same name is a different site. */
	if (!gql_disjoint_record_types(record, row))
		ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
						errmsg("GQL working record and table share a field name")));
	/*@ assert \forall integer i; 0 <= i < type_count(record->fields) ==>
	      field_miss(row->fields,record_field(record->fields,i)->name); */
	/*@ assert \forall integer i; 0 <= i < type_count(\at(record->fields,Pre)) ==>
	      field_miss{Pre}(row->fields,\at(record_field(record->fields,i)->name,Pre)); */
	result.table = gql_binding_table_type(row, false);
	if (prefer)
		result.preferred = list_copy(fields);
	return result;
}

// codeql[cpp/commented-out-code]
/*@ requires type_count(\null) == 0; // @{
    requires \valid_read(table) && \valid_read(table->table) && \valid_read(table->table->element); // @{
    requires closed_row(table->table->element) && !table->table->element->nullable; // @{
    requires \separated(table->table,&wp_merge,&wp_value) && \separated(table->table->element,&wp_merge,&wp_value); // @{
    requires \separated(table,&wp_merge,&wp_value) && \separated(names,&wp_merge,&wp_value); // @{
    requires searchable(table->table->element->fields,names) && searchable(table->preferred,names); // @{
    assigns wp_merge,wp_value; // @{
    ensures \result.record == \old(table->record) && \result.table == &wp_value; // @{
    ensures \result.ordered == \old(table->ordered); // @{
    ensures \result.has_preference == \old(table->has_preference); // @{
    ensures \result.table->family == GQL_TYPED_TABLE && !\result.table->open && !\result.table->nullable; // @{
    ensures \result.table->element == &wp_merge && wp_merge.family == GQL_TYPED_RECORD && !wp_merge.open && !wp_merge.nullable; // @{
    ensures selection{Pre}(\old(table->table->element->fields),names,\false,
            type_count(\old(table->table->element->fields)),wp_merge.fields); // @{
    ensures indexed_once(\old(table->preferred)) ==> in_sequence(\old(table->preferred),
            type_count(\old(table->preferred)),\result.preferred); // @{
    ensures selection{Pre}(\old(table->preferred),names,\false,type_count(\old(table->preferred)),\result.preferred); // @{
*/
GqlWorkingTypes
gql_without_columns(const GqlWorkingTypes *table, const GqlValueType *names)
{
	GqlWorkingTypes result = *table;
	List	   *preferred = select_record_fields(table->preferred, names, false);
	GqlValueType *row = gql_filter_record_type(table->table->element, names, false);

	result.table = gql_binding_table_type(row, false);
	result.preferred = preferred;
	return result;
}

#endif
