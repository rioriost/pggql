/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_LABELS_H
#define PG_GQL_LABELS_H

#include "common/unicode_category.h"
#include "mb/pg_wchar.h"

#define GQL_MAX_NODE_LABELS 16
#define GQL_MAX_IDENTIFIER_CHARS 127
#define GQL_IDENTIFIER_BUFSIZE (GQL_MAX_IDENTIFIER_CHARS * MAX_MULTIBYTE_CHAR_LEN + 1)

static inline bool
gql_identifier_too_long(const char *name, int bytes)
{
	return bytes >= GQL_IDENTIFIER_BUFSIZE ||
		(bytes > GQL_MAX_IDENTIFIER_CHARS &&
		 pg_mbstrlen_with_len(name, bytes) > GQL_MAX_IDENTIFIER_CHARS);
}

static inline bool
gql_identifier_has_forbidden_chars(const char *name, int bytes, int encoding)
{
	const char *end = name + bytes;

	while (name < end)
	{
		unsigned char first = (unsigned char) *name;

		if (first < 0x20 || first == 0x7f)
			return true;
		if (encoding == PG_UTF8 && first >= 0x80)
		{
			switch (unicode_category(utf8_to_unicode((const unsigned char *) name)))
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
					break;
			}
		}
		name += pg_encoding_mblen(encoding, name);
	}
	return false;
}

#endif
