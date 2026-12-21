/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_PROPERTY_LOOKUP_H
#define PG_GQL_PROPERTY_LOOKUP_H

/*@ logic integer property_lookup_count{L}(char *data) = map_word(data + 1);
    logic integer property_lookup_start{L}(char *data, integer index) =
      map_word(data + (5 + 4 * index));
    logic integer property_lookup_end{L}(char *data, integer size, integer count, integer index) =
      index + 1 < count ? property_lookup_start(data,index+1) : size;
    logic integer property_lookup_name_size{L}(char *data, integer index) =
      map_word(data + property_lookup_start(data,index));
    logic char *property_lookup_name{L}(char *data, integer index) =
      data + property_lookup_start(data,index) + 4;
    logic integer property_lookup_value_size{L}(char *data, integer size, integer count, integer index) =
      property_lookup_end(data,size,count,index) -
      property_lookup_start(data,index) - 4 - property_lookup_name_size(data,index);
    logic integer property_lookup_compare{L}(char *data, integer size, integer index, char *key, integer len) =
      property_name_compare(key,len,property_lookup_observed_name(data,size,index),
                            property_lookup_observed_name_size(data,size,index));
    predicate property_lookup_slot{L}(char *data, integer size, integer count, integer index) =
      \let start = property_lookup_start(data,index);
      \let end = property_lookup_end(data,size,count,index);
      5 + 4 * count <= start && (index != 0 || start == 5 + 4 * count) &&
      start + 4 < end <= size && 0 < property_lookup_name_size(data,index) < end - start - 4;
    predicate property_lookup_ready{L}(char *data, integer size, char *key, integer len) =
      5 <= size <= GQL_PROPERTY_MAP_MAX_BYTES && \valid_read(data + (0 .. size - 1)) &&
      \valid_read(key + (0 .. len - 1)) && property_name_valid(key,len) &&
      (data[0] == GQL_PROPERTY_MAP_V1 || data[0] == GQL_PROPERTY_MAP_V2) &&
      (\let count = property_lookup_count(data);
       0 <= count && 5 + 10 * count <= size && (count != 0 || size == 5) &&
       (\forall integer k; 0 <= k < count ==>
         property_lookup_slot(data,size,count,k) &&
         property_lookup_observed_name(data,size,k) == property_lookup_name(data,k) &&
         property_lookup_observed_name_size(data,size,k) == property_lookup_name_size(data,k) &&
         property_lookup_observed_value(data,size,k) == map_entry_value_at(data,k) &&
         property_lookup_observed_value_size(data,size,k) == property_lookup_value_size(data,size,count,k)));
*/

/* The position witnesses the lower bound in the validated, ordered map. */
/*@ predicate property_lookup_ordered{L}(char *data, integer size, char *key, integer len) =
      \let count = property_lookup_count(data);
      \let place = property_lookup_location(data,size,key,len);
      0 <= place <= count &&
      (\forall integer k; 0 <= k < count ==>
         property_lookup_order_at(data,size,key,len,k) == property_lookup_compare(data,size,k,key,len)) &&
      (\forall integer k; 0 <= k < place ==> property_lookup_order_at(data,size,key,len,k) > 0) &&
      (\forall integer k; place <= k < count ==> property_lookup_order_at(data,size,key,len,k) <= 0) &&
      (\forall integer k; place < k < count ==> property_lookup_order_at(data,size,key,len,k) < 0);
    predicate property_lookup_has_key{L}(char *data, integer size, char *key, integer len) =
      \let at = property_lookup_location(data,size,key,len);
      at < property_lookup_count(data) && property_lookup_order_at(data,size,key,len,at) == 0;
    predicate property_lookup_has_value{L}(char *data, integer size, char *key, integer len) =
      \let at = property_lookup_location(data,size,key,len);
      property_lookup_has_key(data,size,key,len) &&
      (property_lookup_observed_value_size(data,size,at) != 1 ||
       property_lookup_observed_value(data,size,at)[0] != 0);
*/
/*@
    requires \valid_read(frame) && \valid(value_size);
    requires property_lookup_ready(VARDATA_ANY(frame),VARSIZE_ANY_EXHDR(frame),name,length);
    requires property_lookup_ordered(VARDATA_ANY(frame),VARSIZE_ANY_EXHDR(frame),name,length);
    requires \separated(value_size, frame);
    requires \separated(value_size, name + (0 .. length - 1));
    requires \separated(value_size, VARDATA_ANY(frame) + (0 .. VARSIZE_ANY_EXHDR(frame) - 1));
    requires present == \null || \valid(present);
    requires present == \null || \separated(present, value_size, frame);
    requires present == \null || \separated(present, name + (0 .. length - 1));
    requires present == \null ||
       \separated(present, VARDATA_ANY(frame) + (0 .. VARSIZE_ANY_EXHDR(frame) - 1));
    assigns \result \from VARDATA_ANY(frame), VARSIZE_ANY_EXHDR(frame), name, length,
       name[0 .. length - 1], VARDATA_ANY(frame)[0 .. VARSIZE_ANY_EXHDR(frame) - 1];
    assigns *value_size;
    ensures \result != \null ==>
       property_lookup_has_value{Pre}(\old(VARDATA_ANY(frame)),\old(VARSIZE_ANY_EXHDR(frame)),name,length);
    ensures \result == \null ==>
       !property_lookup_has_value{Pre}(\old(VARDATA_ANY(frame)),\old(VARSIZE_ANY_EXHDR(frame)),name,length);
    ensures \result != \null ==>
       (\let data = \old(VARDATA_ANY(frame));
        \let size = \old(VARSIZE_ANY_EXHDR(frame));
        \let at = property_lookup_location(data,size,name,length);
        \result == property_lookup_observed_value(data,size,at) &&
        *value_size == property_lookup_observed_value_size(data,size,at));
    ensures \result != \null ==> 0 < *value_size && \valid_read(\result + (0 .. *value_size - 1));
    assigns present[0 .. (present == \null ? -1 : 0)];
    ensures present != \null && property_lookup_has_key{Pre}(\old(VARDATA_ANY(frame)),\old(VARSIZE_ANY_EXHDR(frame)),name,length) ==>
       *present;
    behavior missing:
      assumes !property_lookup_has_key(VARDATA_ANY(frame),VARSIZE_ANY_EXHDR(frame),name,length);
      assigns \result \from \nothing;
    behavior no_value:
      assumes !property_lookup_has_value(VARDATA_ANY(frame),VARSIZE_ANY_EXHDR(frame),name,length);
      assigns \result \from \nothing;
      assigns present[0 .. (present == \null ? -1 : 0)];
*/
static const char *
map_value_by_name(const bytea *frame, const char *name, Size length, Size *value_size, bool *present)
{
	const char *data = VARDATA_ANY(frame);
	Size		size = VARSIZE_ANY_EXHDR(frame);
	GqlMapEntry key = {.name = name, .name_size = length};
	uint32		count;
	uint32		lo = 0;
	uint32		hi;

	if (GetDatabaseEncoding() != PG_UTF8)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL property map names require a UTF-8 database")));
	if (!valid_map_name(&key))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_NAME),
				 errmsg("invalid GQL property name")));
	if (!map_count(data, size, &count))
		invalid_property_map();
	hi = count;
	/*@ loop invariant count == property_lookup_count(data);
	    loop invariant 0 <= lo <= property_lookup_location(data,size,name,length) <= hi <= count;
	    loop invariant property_lookup_has_key(data,size,name,length) ==>
	        property_lookup_location(data,size,name,length) < hi;
	    loop assigns lo, hi;
	    loop variant hi - lo;
	*/
	while (lo < hi)
	{
		uint32		middle = lo + (hi - lo) / 2;
		GqlMapEntry entry;
		int			order;

		/*@ assert lo <= middle < hi <= count; */
		/*@ assert property_lookup_slot(data,size,count,middle); */
		if (!map_entry(data, size, count, middle, &entry))
			invalid_property_map();
		/*@ assert entry.name == property_lookup_observed_name(data,size,middle); */
		/*@ assert entry.name_size == property_lookup_observed_name_size(data,size,middle); */
		/*@ assert entry.value == property_lookup_observed_value(data,size,middle); */
		/*@ assert entry.value_size == property_lookup_observed_value_size(data,size,middle); */
		order = compare_map_names(&key, &entry);
		/*@ assert order == property_lookup_compare(data,size,middle,name,length); */
		/*@ assert order == property_lookup_order_at(data,size,name,length,middle); */
		/*@ assert middle < property_lookup_location(data,size,name,length) ==> order > 0; */
		/*@ assert middle >= property_lookup_location(data,size,name,length) ==> order <= 0; */
		/*@ assert middle > property_lookup_location(data,size,name,length) ==> order < 0; */
		if (order == 0)
		{
			/*@ assert middle == property_lookup_location(data,size,name,length); */
			/*@ assert property_lookup_has_key{Pre}(data,size,name,length); */
			if (present)
				*present = true;
			if (map_entry_is_null(&entry))
			{
				/*@ assert !property_lookup_has_value{Pre}(data,size,name,length); */
				return NULL;
			}
			/*@ assert property_lookup_has_value{Pre}(data,size,name,length); */
			*value_size = entry.value_size;
			return entry.value;
		}
		if (order < 0)
		{
			/*@ assert property_lookup_has_key(data,size,name,length) ==>
			      property_lookup_location(data,size,name,length) < middle; */
			hi = middle;
		}
		else
			lo = middle + 1;
	}
	/*@ assert !property_lookup_has_key{Pre}(data,size,name,length); */
	/*@ assert !property_lookup_has_value{Pre}(data,size,name,length); */
	return NULL;
}

/*@
    requires \valid_read(frame) && \valid(value_size);
    requires property_lookup_ready(VARDATA_ANY(frame),VARSIZE_ANY_EXHDR(frame),name,length);
    requires property_lookup_ordered(VARDATA_ANY(frame),VARSIZE_ANY_EXHDR(frame),name,length);
    requires \separated(value_size, frame);
    requires \separated(value_size, name + (0 .. length - 1));
    requires \separated(value_size, VARDATA_ANY(frame) + (0 .. VARSIZE_ANY_EXHDR(frame) - 1));
    assigns \result \from VARDATA_ANY(frame), VARSIZE_ANY_EXHDR(frame), name, length,
       name[0 .. length - 1], VARDATA_ANY(frame)[0 .. VARSIZE_ANY_EXHDR(frame) - 1];
    assigns *value_size;
    ensures (\result != \null) <==>
       property_lookup_has_value{Pre}(\old(VARDATA_ANY(frame)),\old(VARSIZE_ANY_EXHDR(frame)),name,length);
    ensures \result != \null ==>
       (\let data = \old(VARDATA_ANY(frame));
        \let size = \old(VARSIZE_ANY_EXHDR(frame));
        \let at = property_lookup_location(data,size,name,length);
        \result == property_lookup_observed_value(data,size,at) &&
        *value_size == property_lookup_observed_value_size(data,size,at));
    ensures \result != \null ==> 0 < *value_size && \valid_read(\result + (0 .. *value_size - 1));
*/
const char *
gql_property_scalar_by_name_view(const bytea *frame, const char *name,
								 Size length, Size *value_size)
{
	return map_value_by_name(frame, name, length, value_size, NULL);
}

#endif /* PG_GQL_PROPERTY_LOOKUP_H */
