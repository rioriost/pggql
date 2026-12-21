/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_TABLE_PROJECTION_METADATA_H
#define PG_GQL_TABLE_PROJECTION_METADATA_H

/* In a material TABLE, its marker is followed by one identity element.
 * Do not advance the iterator when the current token is public. */
/*@ requires \valid(it) && \valid_read(item) && \separated(it,item);
    requires tok == WJB_ELEM && item->type == jbvString && (size_t)item->val.string.len == length ==>
             \valid_read(item->val.string.val + (0..length-1)) && \valid_read(marker + (0..length-1));
    requires tok == WJB_ELEM ==>
             \valid(*it) && \separated(it,*it,item) && 0 <= (*it)->position < INT_MAX;
    ensures *it == \old(*it);
    behavior keep_public:
      assumes tok != WJB_ELEM || item->type != jbvString || (size_t)item->val.string.len != length;
      assigns \nothing;
      ensures !\result;
    behavior other_string:
      assumes tok == WJB_ELEM && item->type == jbvString && (size_t)item->val.string.len == length &&
              !equal_bytes(item->val.string.val,marker,length);
      assigns \nothing;
      ensures !\result;
    behavior omit_metadata:
      assumes tok == WJB_ELEM && item->type == jbvString && (size_t)item->val.string.len == length &&
              equal_bytes(item->val.string.val,marker,length);
      assigns (*it)->position;
      ensures \result && (*it)->position == \old((*it)->position) + 1;
    complete behaviors;
    disjoint behaviors;
*/
static inline bool
table_projection_skip_metadata(JsonbIterator **it, JsonbIteratorToken tok,
							   const JsonbValue *item, const char *marker, size_t length)
{
	JsonbValue	identity;
	int			match;

	if (tok != WJB_ELEM || item->type != jbvString || item->val.string.len != length)
		return false;
	match = memcmp(item->val.string.val, marker, length);
	/*@ assert (match == 0) <==> equal_bytes{Pre}(\at(item->val.string.val,Pre),marker,length); */
	if (match != 0)
		return false;
	if (JsonbIteratorNext(it, &identity, false) != WJB_ELEM || identity.type != jbvString)
		elog(ERROR, "invalid GQL table reference");
	return true;
}

#endif /* PG_GQL_TABLE_PROJECTION_METADATA_H */
