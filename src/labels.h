/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_LABELS_H
#define PG_GQL_LABELS_H

#ifndef __FRAMAC__
#include "common/unicode_category.h"
#include "mb/pg_wchar.h"
#define GQL_IDENTIFIER_CODEPOINT(s) utf8_to_unicode((const unsigned char *) (s))
#endif /* !__FRAMAC__ */

#define GQL_MAX_NODE_LABELS 16
#define GQL_MAX_IDENTIFIER_CHARS 127
#define GQL_IDENTIFIER_BUFSIZE (GQL_MAX_IDENTIFIER_CHARS * MAX_MULTIBYTE_CHAR_LEN + 1)

// codeql[cpp/commented-out-code]
/*@ requires bytes >= 0 && \valid_read(name+(0..bytes-1)); // @{
    assigns \nothing; // @{
    ensures \result <==> bytes >= GQL_IDENTIFIER_BUFSIZE ||
        (bytes > GQL_MAX_IDENTIFIER_CHARS && name_length(name,bytes) > GQL_MAX_IDENTIFIER_CHARS); // @{
*/
static inline bool
gql_identifier_too_long(const char *name, int bytes)
{
	return bytes >= GQL_IDENTIFIER_BUFSIZE ||
		(bytes > GQL_MAX_IDENTIFIER_CHARS &&
		 pg_mbstrlen_with_len(name, bytes) > GQL_MAX_IDENTIFIER_CHARS);
}

// codeql[cpp/commented-out-code]
/*@ predicate gql_ascii_name{L}(char *name, integer bytes) =
        (\forall integer i; 0 <= i < bytes ==> (unsigned char)name[i] < 128); // @{
    predicate gql_printable_name{L}(char *name, integer bytes) =
        (\forall integer j; 0 <= j < bytes ==> 32 <= (unsigned char)name[j] < 127); // @{
*/

/* The ASCII space is allowed in delimited names. Apply the category
 * exclusion only to non-ASCII characters in UTF-8. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> category == PG_U_CONTROL || category == PG_U_FORMAT ||
        category == PG_U_UNASSIGNED || category == PG_U_SURROGATE ||
        category == PG_U_LINE_SEPARATOR || category == PG_U_PARAGRAPH_SEPARATOR ||
        category == PG_U_SPACE_SEPARATOR; // @{
*/
static inline bool
gql_forbidden_category(pg_unicode_category category)
{
	switch (category)
	{
		case PG_U_CONTROL:
		case PG_U_FORMAT:
		case PG_U_UNASSIGNED:
		case PG_U_SURROGATE:
		case PG_U_LINE_SEPARATOR:
		case PG_U_PARAGRAPH_SEPARATOR:
		case PG_U_SPACE_SEPARATOR:
			return true;
		default:
			return false;
	}
}

// codeql[cpp/commented-out-code]
/*@ requires bytes >= 0 && \valid_read(name+(0..bytes-1)); // @{
    assigns \nothing; // @{
    ensures bytes > 0 && name[0] == 1 ==> \result; // @{
    ensures !\result && gql_ascii_name(name,bytes) ==>
        (\forall integer j; 0 <= j < bytes ==> 32 <= (unsigned char)name[j] < 127); // @{
    ensures \result ==> !gql_printable_name(name,bytes); // @{
*/
static inline bool
gql_identifier_has_forbidden_chars(const char *name, int bytes, int encoding)
{
	int			pos = 0;
	/*@ ghost bool ascii_prefix = true; */

	// codeql[cpp/commented-out-code]
	/*@ loop invariant 0 <= pos <= bytes; // @{
	    loop invariant pos == 0 || name[0] != 1; // @{
	    loop invariant ascii_prefix ==> (\forall integer j; 0 <= j < pos ==>
	        32 <= (unsigned char)name[j] < 127); // @{
	    loop invariant !ascii_prefix ==> !gql_ascii_name(name,bytes); // @{
	    loop assigns pos, ascii_prefix; // @{
	    loop variant bytes - pos; // @{
	*/
	while (pos < bytes)
	{
		unsigned char first = (unsigned char) name[pos];
		int			width;

		if (first < 0x20 || first == 0x7f)
		{
			/*@ assert !gql_printable_name(name,bytes); */
			return true;
		}
		if (first < 0x80)
		{
			/*@ assert 32 <= (unsigned char)name[pos] < 127; */
			/*@ assert ascii_prefix ==> (\forall integer j; 0 <= j < pos+1 ==>
			    32 <= (unsigned char)name[j] < 127); */
			pos++;
			continue;
		}
		/*@ assert !gql_printable_name(name,bytes); */
		/*@ assert !gql_ascii_name(name,bytes); */
		/*@ ghost ascii_prefix = false; */
		width = pg_encoding_mblen(encoding, name + pos);
		if (width <= 0 || width > bytes - pos)
			return true;
		if (encoding == PG_UTF8 &&
			gql_forbidden_category(unicode_category(GQL_IDENTIFIER_CODEPOINT(name + pos))))
			return true;
		pos += width;
	}
	/*@ assert pos == bytes; */
	return false;
}

#endif
