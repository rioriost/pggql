/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_PROPERTY_NAMES_H
#define PG_GQL_PROPERTY_NAMES_H

/* A PostgreSQL sort callback receives two GqlMapEntry objects. */
#ifndef GQL_MAP_NAME_ARG
#define GQL_MAP_NAME_ARG(type) void
#endif

/*@ logic integer property_name_compare{L}(char *a, integer alen, char *b, integer blen) =
      \let prefix = property_name_prefix(a,b,alen < blen ? alen : blen);
      prefix != 0 ? prefix : alen > blen ? 1 : alen < blen ? -1 : 0;
    predicate property_name_valid{L}(char *name, integer length) =
      0 < length < GQL_IDENTIFIER_BUFSIZE &&
      !property_name_has_nul(name,length) &&
      0 < property_name_characters(name,length) <= GQL_MAX_IDENTIFIER_CHARS &&
      !property_name_forbidden(name,length);
*/

/*@ requires \valid_read((GqlMapEntry *) a) && \valid_read((GqlMapEntry *) b);
    requires 0 < ((GqlMapEntry *) a)->name_size && 0 < ((GqlMapEntry *) b)->name_size;
    requires \valid_read(((GqlMapEntry *) a)->name + (0 .. ((GqlMapEntry *) a)->name_size - 1));
    requires \valid_read(((GqlMapEntry *) b)->name + (0 .. ((GqlMapEntry *) b)->name_size - 1));
    assigns \nothing;
    ensures \result == property_name_compare(((GqlMapEntry *) a)->name, ((GqlMapEntry *) a)->name_size,
                                            ((GqlMapEntry *) b)->name, ((GqlMapEntry *) b)->name_size);
*/
static int
compare_map_names(const GQL_MAP_NAME_ARG(GqlMapEntry) *a,
				  const GQL_MAP_NAME_ARG(GqlMapEntry) *b)
{
	const GqlMapEntry *left = a;
	const GqlMapEntry *right = b;
	int			order = memcmp(left->name, right->name, Min(left->name_size, right->name_size));

	return property_byte_order(order, left->name_size, right->name_size);
}

/*@ requires \valid_read(entry) && \valid_read(entry->name + (0 .. entry->name_size - 1));
    assigns \nothing;
    ensures \result ==> 0 < entry->name_size < GQL_IDENTIFIER_BUFSIZE;
    ensures \result ==> !property_name_has_nul(entry->name,entry->name_size);
    ensures \result ==> 0 < property_name_characters(entry->name,entry->name_size) <= GQL_MAX_IDENTIFIER_CHARS;
    ensures \result ==> !property_name_forbidden(entry->name,entry->name_size);
    ensures property_name_valid(entry->name,entry->name_size) ==> \result;
*/
static bool
valid_map_name(const GqlMapEntry *entry)
{
	int			characters;

	if (entry->name_size == 0 || entry->name_size >= GQL_IDENTIFIER_BUFSIZE ||
		memchr(entry->name, '\0', entry->name_size) != NULL)
		return false;

	/*@ assert 0 < entry->name_size < GQL_IDENTIFIER_BUFSIZE; */
	/*@ assert !property_name_has_nul(entry->name,entry->name_size); */
	characters = gql_property_string_length(entry->name, entry->name_size);
	return characters > 0 && characters <= GQL_MAX_IDENTIFIER_CHARS &&
		!gql_identifier_has_forbidden_chars(entry->name, entry->name_size, PG_UTF8);
}

#undef GQL_MAP_NAME_ARG

#endif /* PG_GQL_PROPERTY_NAMES_H */
