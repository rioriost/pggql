/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include <errno.h>
#include <math.h>

#include "access/detoast.h"
#include "catalog/pg_type_d.h"
#include "common/int.h"
#include "common/unicode_case.h"
#include "common/unicode_category.h"
#include "executor/spi.h"
#include "funcapi.h"
#include "lib/stringinfo.h"
#include "libpq/pqformat.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/bitmapset.h"
#include "nodes/miscnodes.h"
#include "utils/builtins.h"
#include "utils/float.h"
#include "utils/fmgrprotos.h"
#include "utils/hsearch.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/tuplestore.h"

#include "query.h"
#define GQL_INPUT_TYPE(name) gql_type_oid(#name)
#include "parameter_binding.h"
#undef GQL_INPUT_TYPE
#include "type_labels.h"
#include "graph_ddl_sequence.h"
#include "record_width.h"
#include "parse_domain.h"
#include "order_checks.h"
#include "utf8_domain.h"
#include "site_domain.h"
#include "request_context.h"
#include "page_order.h"
#include "character_domain.h"
#include "decimal_domain.h"
#include "lexical_profile.h"
#include "numeric_lexeme.h"
#include "reserved_words.h"
#include "vendor_features.h"
#if PG_VERSION_NUM >= 190000
#include "unicode_xid_17.h"
#else
#include "unicode_xid.h"
#endif

PG_FUNCTION_INFO_V1(pg_gql_flag);

#define GQL_MAX_INTEGER_DIGITS 131072
#define GQL_POSITION_BLOCK_BYTES 64

typedef struct GqlOrdinaryAggregate
{
	const GqlQuery *owner;
	const GqlExpr *expr;
	bool		legacy;
} GqlOrdinaryAggregate;

typedef struct GqlPatternLetReference
{
	char	   *alias;
	GqlExpr    *reference;
} GqlPatternLetReference;

typedef struct GqlLetBinding
{
	char	   *name;
	GqlScalarExpr *value;
	const GqlQuery *owner;
} GqlLetBinding;

typedef struct GqlTableVarBinding
{
	char	   *name;
	GqlQuery   *query;
} GqlTableVarBinding;

typedef struct GqlFeatureFlag
{
	const char *id;
	int			position;
	bool		requires_open_graph;
	bool		requires_typed_properties;
} GqlFeatureFlag;

typedef struct GqlMatchHeadingFlag
{
	const char *start;
	int			end;
} GqlMatchHeadingFlag;

typedef struct GqlExistsHeadingFlag
{
	const char *start;
	int			parent_end;
	const GqlFlagBindingScope *condition_scope;
	List	   *candidate;
} GqlExistsHeadingFlag;

typedef struct GqlPathConditionFlag
{
	const GqlFlagBindingScope *scope;
	const char *start;
	GqlPredicate *predicate;
	List	   *local_elements;
} GqlPathConditionFlag;

typedef struct GqlPathComparisonFlag
{
	const GqlFlagBindingScope *scope;
	const char *start;
	const char *left;
	const char *right;
} GqlPathComparisonFlag;

typedef struct GqlPathJoinFlag
{
	const GqlFlagBindingScope *outer;
	const char *start;
} GqlPathJoinFlag;

typedef struct GqlInheritedStarSortFlag
{
	const GqlFlagBindingScope *outer;
	const char *name;
	int			position;
	bool		quoted_key;
	bool		pre_projection;
} GqlInheritedStarSortFlag;

typedef struct GqlBindingSearch
{
	GqlBindingTest test;
	const void *context;
	const struct GqlBindingSearch *outer;
	List	   *locals;
	const List *sort_projections;	/* Aliases visible inside a terminal RETURN key. */
	List	  **procedure_inputs;	/* Shared NEXT inputs seen by a MATCH predicate. */
	bool		descend;
	bool		select_scope;
	bool		simple_condition;	/* Only proven references in the enclosing search condition. */
	bool		unpublished;	/* A nested MATCH can declare this name afresh. */
} GqlBindingSearch;

static bool scalar_references_binding(const GqlScalarExpr *scalar,
									  const GqlBindingSearch *search);
static bool predicate_references_binding(const GqlPredicate *predicate,
										 const GqlBindingSearch *search);

static void
set_parser_source(GqlParser *parser, const char *source)
{
	Size		blocks = strlen(source) / GQL_POSITION_BLOCK_BYTES;

	parser->source = parser->cursor = source;
	if (blocks < GQL_POSITION_BLOCK_BYTES || GetDatabaseEncoding() != PG_UTF8)
		return;

	/* Count UTF-8 lead bytes so checkpoints need not align with code points. */
	parser->source_positions = palloc_array(int, blocks + 1);
	parser->source_positions[0] = 1;
	for (Size i = 0; i < blocks; i++)
		parser->source_positions[i + 1] = utf8_position_advance(source + i * GQL_POSITION_BLOCK_BYTES,
															  GQL_POSITION_BLOCK_BYTES,
															  parser->source_positions[i]);
}

static int
source_position(const GqlParser *parser, const char *start)
{
	Size		offset = start - parser->source;
	Size		block = offset / GQL_POSITION_BLOCK_BYTES;

	if (parser->source_positions == NULL)
		return pg_mbstrlen_with_len(parser->source, offset) + 1;
	return utf8_position_advance(parser->source + block * GQL_POSITION_BLOCK_BYTES,
								 offset % GQL_POSITION_BLOCK_BYTES, parser->source_positions[block]);
}

static GqlFeatureFlag *
flag_feature_at(GqlParser *parser, const char *id, int position)
{
	GqlFeatureFlag *flag = palloc(sizeof(GqlFeatureFlag));

	Assert(parser->flags != NULL);
	flag->id = id;
	flag->position = position;
	flag->requires_open_graph = false;
	flag->requires_typed_properties = false;
	*parser->flags = lappend(*parser->flags, flag);
	return flag;
}

static void
flag_feature(GqlParser *parser, const char *id, const char *start)
{
	if (parser->flags != NULL)
		flag_feature_at(parser, id, source_position(parser, start));
}

static void
flag_unique_feature(GqlParser *parser, const char *id, const char *start)
{
	int			position;
	ListCell   *cell;

	if (parser->flags == NULL)
		return;
	position = source_position(parser, start);
	foreach(cell, *parser->flags)
	{
		const GqlFeatureFlag *existing = lfirst(cell);

		if (!existing->requires_open_graph &&
			existing->position == position && strcmp(existing->id, id) == 0)
			return;
	}
	flag_feature_at(parser, id, position);
}

/* Character data is not a GQL program. Its cast diagnostics need
 * the ISO status without including the property or parameter value. */
static pg_noreturn void
numeric_cast_error(int code)
{
	if (code == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)
		ereport(ERROR,
				(errcode(code),
				 errmsg("GQL numeric value is out of range"),
				 gql_status_detail(code)));
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST),
			 errmsg("invalid character value for GQL numeric cast"),
			 gql_status_detail(ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST)));
}

static pg_noreturn void
parse_error(GqlParser *parser, int code, const char *message)
{
	if (parser->numeric_cast)
		numeric_cast_error(code);
	/* §4.7.3 step 4. These parser failures describe invalid source or
	 * declarations. Keep SQL API diagnostics and explicit GQL conditions
	 * separate. */
	if (parser->request_syntax &&
		(code == ERRCODE_SYNTAX_ERROR || code == ERRCODE_DUPLICATE_COLUMN ||
		 code == ERRCODE_DUPLICATE_OBJECT || code == ERRCODE_UNDEFINED_OBJECT ||
		 code == ERRCODE_DATATYPE_MISMATCH || code == ERRCODE_INVALID_PARAMETER_VALUE))
		code = ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION;
	ereport(ERROR,
			(errcode(code),
			 errmsg("%s", message),
			 parser->request_limits && code == ERRCODE_PROGRAM_LIMIT_EXCEEDED ?
			 gql_request_limit_detail() : (parser->request_syntax ? gql_status_detail(code) : 0),
			 internalerrquery(parser->source),
			 internalerrposition(source_position(parser, parser->start))));
}

#include "parse_capture.h"
#include "field_inputs.h"

static int
separator_space_width(const char *str, bool utf8)
{
	unsigned char first = (unsigned char) *str;

	if (ascii_separator_byte(first))
		return 1;
	if (utf8 && first >= 0x80 && pg_u_prop_white_space(utf8_to_unicode((const unsigned char *) str)))
		return pg_utf_mblen((const unsigned char *) str);
	return 0;
}

static bool
quoted_character_escape(const char *str, bool utf8)
{
	unsigned char first = (unsigned char) *str;
	pg_wchar	cp;
	pg_unicode_category category;

	if (!utf8 && first >= 0x80)
		return false;
	cp = utf8 ? utf8_to_unicode((const unsigned char *) str) : first;
	category = unicode_category(cp);
	return needs_quoted_escape(cp, category == PG_U_UNASSIGNED, category == PG_U_CONTROL,
							   category == PG_U_CONTROL && pg_u_prop_white_space(cp));
}

static const char *
skip_separators(const GqlParser *parser)
{
	const char *cursor = parser->cursor;
	bool		utf8 = GetDatabaseEncoding() == PG_UTF8;

	if (unlikely(cursor == NULL))
		elog(ERROR, "missing source position in GQL tokenizer");
	for (;;)
	{
		int			space = separator_space_width(cursor, utf8);
		const char *end;

		if (space != 0)
		{
			cursor += space;
			continue;
		}
		if ((cursor[0] == '/' && cursor[1] == '/') ||
			(gql_allow_double_minus_comments && cursor[0] == '-' && cursor[1] == '-'))
		{
			end = cursor + 2;
			while (*end != '\0' && !newline_byte((uint8_t) *end))
				end++;
			if (utf8)
				for (const char *p = cursor + 2; p < end; p += pg_utf_mblen((const unsigned char *) p))
				{
					pg_wchar	cp = utf8_to_unicode((const unsigned char *) p);

					if (bidi_control(cp))
					{
						GqlParser location = *parser;

						location.start = p;
						parse_error(&location, ERRCODE_SYNTAX_ERROR,
									"bidirectional control characters are not allowed in GQL comments");
					}
				}
			flag_unique_feature((GqlParser *) parser, cursor[0] == '-' ? "GB02" : "GB03", cursor);
			cursor = end;
			continue;
		}
		if (cursor[0] != '/' || cursor[1] != '*')
			return cursor;
		end = strstr(cursor + 2, "*/");
		if (end == NULL)
		{
			GqlParser location = *parser;

			location.start = cursor;
			parse_error(&location, ERRCODE_SYNTAX_ERROR, "unterminated GQL bracketed comment");
		}
		if (utf8)
			for (const char *p = cursor + 2; p < end; p += pg_utf_mblen((const unsigned char *) p))
			{
				pg_wchar	cp = utf8_to_unicode((const unsigned char *) p);

				if (bidi_control(cp))
				{
					GqlParser location = *parser;

					location.start = p;
					parse_error(&location, ERRCODE_SYNTAX_ERROR,
								"bidirectional control characters are not allowed in GQL comments");
				}
			}
		cursor = end + 2;
	}
}

static int
identifier_width(const char *str, bool utf8, bool start)
{
	unsigned char c = (unsigned char) *str;
	pg_wchar	cp;
	size_t		i;

	if (c < 0x80)
		return ascii_identifier_byte(c, start);
	if (!utf8)
		return 0;
	cp = utf8_to_unicode((const unsigned char *) str);
	i = xid_position(gql_xid_ranges, lengthof(gql_xid_ranges), cp);
	if (!xid_accept_position(gql_xid_ranges, lengthof(gql_xid_ranges), cp, start, i))
		return 0;
	return pg_utf_mblen((const unsigned char *) str);
}

static const char *
identifier_end(const char *str, bool utf8, bool regular)
{
	int			width = identifier_width(str, utf8, regular);

	while (width != 0)
	{
		str += width;
		width = identifier_width(str, utf8, false);
	}
	return str;
}

static bool
reserved_identifier(const char *name)
{
	char		upper[GQL_MAX_IDENTIFIER_CHARS + 1];
	size_t		len = 0;
	size_t		lo = 0;
	size_t		hi = lengthof(reserved_words);

	while (*name != '\0')
	{
		unsigned char c = (unsigned char) *name;

		if (len == sizeof(upper) - 1)
			return false;
		if (c < 0x80)
		{
			upper[len++] = keyword_upper_byte(c);
			name++;
		}
		else
		{
			pg_wchar	cp;
			int			width;
			size_t		mapped;

			if (GetDatabaseEncoding() != PG_UTF8)
				return false;
			cp = utf8_to_unicode((const unsigned char *) name);
			if (!pg_u_prop_lowercase(cp) && unicode_category(cp) != PG_U_TITLECASE_LETTER)
				return false;
			width = pg_utf_mblen((const unsigned char *) name);
			mapped = unicode_strupper(upper + len, sizeof(upper) - len, name, width, true);
			if (mapped >= sizeof(upper) - len)
				return false;
			/* Only mappings composed entirely of ASCII can form keywords. */
			for (size_t i = 0; i < mapped; i++)
				if ((unsigned char) upper[len + i] >= 0x80)
					return false;
			len += mapped;
			name += width;
		}
	}
	upper[len] = '\0';

	while (lo < hi)
	{
		size_t		mid = lo + (hi - lo) / 2;
		int			cmp = strcmp(upper, reserved_words[mid]);

		if (cmp == 0)
			return true;
		if (cmp < 0)
			hi = mid;
		else
			lo = mid + 1;
	}
	return false;
}

void
gql_emit_identifier(StringInfo out, const char *name)
{
	bool		utf8 = GetDatabaseEncoding() == PG_UTF8;

	if (*name != '\0' && !reserved_identifier(name) && *identifier_end(name, utf8, true) == '\0')
	{
		appendStringInfoString(out, name);
		return;
	}

	appendStringInfoChar(out, '`');
	while (*name != '\0')
	{
		int			width = pg_mblen(name);

		switch (*name)
		{
			case '`':
				appendStringInfoString(out, "``");
				break;
			case '\\':
				appendStringInfoString(out, "\\\\");
				break;
			default:
				appendBinaryStringInfo(out, name, width);
				break;
		}
		name += width;
	}
	appendStringInfoChar(out, '`');
}

#include "number_digit_width.h"

static int
scan_digits(GqlParser *parser, int base, bool utf8, bool *multibyte)
{
	int			digits = 0;

	for (;;)
	{
		int			width = number_digit_width(parser->cursor, base, utf8);

		if (width == 0)
		{
			if (*parser->cursor != '_')
				break;
			parser->cursor++;
			width = number_digit_width(parser->cursor, base, utf8);
			if (width == 0)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a digit after GQL integer separator");
		}
		*multibyte |= width > 1;
		parser->cursor += width;
		digits++;
	}
	return digits;
}

static int
normalize_decimal_digits(char *number)
{
	const unsigned char *p = (const unsigned char *) number;
	char	   *out = number;
	pg_wchar	zero = '0';

	while (*p != '\0')
	{
		if (*p < 0x80)
			*out++ = *p++;
		else
		{
			pg_wchar	cp = utf8_to_unicode(p);
			int			width = pg_utf_mblen(p);

			if (cp < zero || cp > zero + 9)
			{
				pg_wchar	first = cp;

				/* Unicode assigns Nd in contiguous blocks of ten, ordered 0 to 9. */
				while (unicode_category(first - 1) == PG_U_DECIMAL_NUMBER)
					first--;
				zero = cp - (cp - first) % 10;
			}
			*out++ = '0' + (cp - zero);
			p += width;
		}
	}
	*out = '\0';
	return out - number;
}

static void
lex_number(GqlParser *parser, const char *start)
{
	int			base = integer_base(start);
	int			digits;
	int			bytes;
	bool		utf8 = GetDatabaseEncoding() == PG_UTF8;
	bool		multibyte = false;
	bool		extended;
	bool		decimal_point = false;
	bool		approximate = false;
	bool		scientific = false;
	char		suffix = '\0';

	parser->cursor = start;
	if (base != 10)
	{
		parser->cursor += 2;
		if (*parser->cursor == '_')
			parser->cursor++;
		if (integer_digit(*parser->cursor) >= base)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected digits after GQL integer base prefix");
		digits = scan_digits(parser, base, utf8, &multibyte);
		if (identifier_width(parser->cursor, utf8, false) != 0)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid digit or suffix in GQL integer literal");
	}
	else
	{
		digits = scan_digits(parser, 10, utf8, &multibyte);
		if (*parser->cursor == '.')
		{
			decimal_point = true;
			parser->cursor++;
			if (number_digit_width(parser->cursor, 10, utf8) > 0)
				scan_digits(parser, 10, utf8, &multibyte);
		}
		if (*parser->cursor == 'e' || *parser->cursor == 'E')
		{
			scientific = true;
			parser->cursor++;
			if (*parser->cursor == '+' || *parser->cursor == '-')
				parser->cursor++;
			if (number_digit_width(parser->cursor, 10, utf8) == 0)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected digits in numeric exponent");
			scan_digits(parser, 10, utf8, &multibyte);
		}
		if ((*parser->cursor == 'm' || *parser->cursor == 'M' ||
			 *parser->cursor == 'f' || *parser->cursor == 'F' ||
			 *parser->cursor == 'd' || *parser->cursor == 'D') &&
			identifier_width(parser->cursor + 1, utf8, false) == 0)
		{
			suffix = *parser->cursor++;
			approximate = suffix != 'm' && suffix != 'M';
		}
		else if (scientific && identifier_width(parser->cursor, utf8, false) != 0)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid suffix in GQL approximate numeric literal");
		else if (scientific)
			approximate = true;
	}
	if (!decimal_point && !approximate && !scientific && suffix == '\0' &&
		digits > GQL_MAX_INTEGER_DIGITS)
		parse_error(parser, parser->request_syntax ? ERRCODE_SYNTAX_ERROR :
					ERRCODE_PROGRAM_LIMIT_EXCEEDED,
					psprintf("GQL unsigned integer literal exceeds %d digits", GQL_MAX_INTEGER_DIGITS));
	bytes = parser->cursor - start;
	parser->text = pnstrdup(start, bytes);
	if (multibyte)
		bytes = normalize_decimal_digits(parser->text);
	extended = !decimal_point && !scientific && suffix == '\0' &&
		(base != 10 || bytes != digits ||
		 (parser->text[0] == '0' && digit(parser->text[1])));
	parser->token = approximate ? TOKEN_APPROX_NUMBER :
		extended ? TOKEN_EXTENDED_INTEGER : TOKEN_NUMBER;
}

static char *
decimal_spelling(const char *str, bool negative)
{
	int			base = integer_base(str);
	char	   *number = palloc(strlen(str) + 2);
	char	   *out = number;

	if (negative)
		*out++ = '-';
	for (; *str != '\0'; str++)
	{
		if (base == 10 && str[1] == '\0' &&
			(*str == 'm' || *str == 'M' || *str == 'f' || *str == 'F' ||
			 *str == 'd' || *str == 'D'))
			continue;
		if (*str != '_')
			*out++ = *str;
	}
	*out = '\0';
	return number;
}

static void
append_quoted_escape(GqlParser *parser, StringInfo value)
{
	char		c = *parser->cursor++;
	int			n = unicode_escape_width(c);
	pg_wchar	cp = 0;
	unsigned char encoded[MAX_UNICODE_EQUIVALENT_STRING];

	if (!n)
	{
		c = quoted_short_escape(c);
		if (!c)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "unsupported escape in GQL quoted sequence");
		appendStringInfoChar(value, c);
		return;
	}
	for (int i = 0; i < n; i++)
	{
		int			hex = integer_digit(*parser->cursor);

		if (hex >= 16)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid GQL Unicode escape");
		cp = unicode_escape_step(cp, hex);
		parser->cursor++;
	}
	if (!unicode_escape_scalar(cp))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL Unicode escape does not identify a scalar value");
	if (cp == 0)
		appendStringInfoChar(value, '\0');
	else
	{
		pg_unicode_to_server(cp, encoded);
		appendStringInfoString(value, (const char *) encoded);
	}
}

static void
check_identifier_name(GqlParser *parser, const char *name, int len)
{
	if (gql_identifier_has_forbidden_chars(name, len, GetDatabaseEncoding()))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "character not permitted in a GQL identifier");
	if (gql_identifier_too_long(name, len))
	{
		if (gql_allow_long_identifiers &&
			len <= 1024 * MAX_MULTIBYTE_CHAR_LEN &&
			pg_mbstrlen_with_len(name, len) <= 1024)
		{
			flag_feature(parser, "GB01", parser->start);
			return;
		}
		parse_error(parser, parser->request_syntax ? ERRCODE_SYNTAX_ERROR : ERRCODE_NAME_TOO_LONG,
					psprintf("GQL identifier exceeds %d characters", GQL_MAX_IDENTIFIER_CHARS));
	}
}

static void
check_delimited_name(GqlParser *parser, const char *name, int len)
{
	if (len == 0)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "empty GQL delimited identifier");
	check_identifier_name(parser, name, len);
}

static void
lex_quoted_sequence(GqlParser *parser, char quote, bool no_escape)
{
	StringInfoData value;
	bool		utf8 = GetDatabaseEncoding() == PG_UTF8;

	initStringInfo(&value);
	for (;;)
	{
		const char *start = parser->cursor;
		char		c = *start;

		if (c == '\0')
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "unterminated GQL quoted sequence");
		if (c == quote)
		{
			parser->cursor++;
			if (*parser->cursor != quote)
				break;
			parser->cursor++;
			appendStringInfoChar(&value, c);
		}
		else if (!no_escape && c == '\\')
		{
			parser->cursor++;
			append_quoted_escape(parser, &value);
		}
		else
		{
			int			width = pg_mblen(start);

			if (quoted_character_escape(start, utf8))
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"character in GQL quoted sequence must be escaped");
			appendBinaryStringInfo(&value, start, width);
			parser->cursor += width;
		}
	}
	parser->text = value.data;
	parser->quoted_length = value.len;
	if (quote == '`')
	{
		check_delimited_name(parser, value.data, value.len);
		parser->token = TOKEN_DELIMITED_IDENTIFIER;
	}
	else
		parser->token = quote == '"' ? TOKEN_DOUBLE_QUOTED : TOKEN_STRING;
}

static void
lex_parameter(GqlParser *parser)
{
	const char *name = parser->cursor;
	char		quote = *name;
	bool		no_escape = false;

	if (quote == '$')
	{
		/* §17.7 substitutions have a distinct namespace. Never look up
		 * $$name as a bound or session parameter named $name. */
		if (!parser->flags)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL reference parameter substitution is not implemented");
		flag_unique_feature(parser, "GE08", parser->start);
		name = ++parser->cursor;
		quote = *name;
	}
	if (quote == '@' && (name[1] == '`' || name[1] == '"'))
	{
		flag_unique_feature(parser, "GL11", name);
		no_escape = true;
		parser->cursor++;
		quote = *parser->cursor;
	}
	if (quote == '`' || quote == '"')
	{
		parser->cursor++;
		lex_quoted_sequence(parser, quote, no_escape);
		if (quote == '"')
			check_delimited_name(parser, parser->text, parser->quoted_length);
	}
	else
	{
		const char *end = identifier_end(name, GetDatabaseEncoding() == PG_UTF8, false);

		if (end == name)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a named GQL parameter");
		check_identifier_name(parser, name, end - name);
		parser->text = pnstrdup(name, end - name);
		if (reserved_identifier(parser->text))
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						psprintf("reserved word \"%s\" must be delimited in a GQL parameter name", parser->text));
		parser->cursor = end;
	}
	parser->token = TOKEN_PARAMETER;
}

static void
lex_byte_string(GqlParser *parser)
{
	StringInfoData buf;

	Assert(*parser->cursor == '\'');
	parser->cursor++;
	initStringInfo(&buf);
	for (;;)
	{
		char		ch = *parser->cursor;

		if (ch == '\0')
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "unterminated GQL byte string literal");
		if (ch == '\'')
		{
			const char *next;

			/*
			 * §21.2 SR 54–57. Each part contains complete octets. Only
			 * a separator containing a newline can join two parts.
			 */
			if ((buf.len & 1) != 0)
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"GQL byte string literal must have an even number of hex digits");
			parser->cursor++;
			next = skip_separators(parser);
			if (*next != '\'')
				break;
			if (memchr(parser->cursor, '\n', next - parser->cursor) == NULL &&
				memchr(parser->cursor, '\r', next - parser->cursor) == NULL)
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"GQL byte string literal parts require a newline separator");
			parser->cursor = next + 1;
			continue;
		}
		if (ch == ' ')
		{
			parser->cursor++;
			continue;
		}
		if (!isxdigit((unsigned char) ch))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid hex digit in GQL byte string literal");
		appendStringInfoChar(&buf, pg_toupper((unsigned char) ch));
		parser->cursor++;
	}
	parser->text = buf.data;
	parser->quoted_length = buf.len;
	parser->token = TOKEN_BYTE_STRING;
}

static void
next_token(GqlParser *parser)
{
	/*
	 * Advance the GQL lexer to the next token, skipping whitespace and
	 * comments while recognizing keywords, identifiers, delimited names,
	 * numeric and string literals, parameter references, and multi-character
	 * punctuation operators.
	 */
	const char *start;
	const char *end;
	const char *previous_end = parser->cursor;
	int			previous_token = parser->token;
	char		c;
	bool		utf8 = GetDatabaseEncoding() == PG_UTF8;

	CHECK_FOR_INTERRUPTS();
	parser->cursor = skip_separators(parser);
	parser->start = start = parser->cursor;
	parser->text = NULL;
	c = *parser->cursor;
	/*
	 * §16.7 SR 2–4 also cover arithmetic inside path predicates. The
	 * RIGHTMINUS and LEFTMINUS sets are exactly the tokens ending and
	 * starting with '-' respectively. Check only at token boundaries,
	 * after optional GB02 comments and other separators have been skipped.
	 */
	if (parser->in_path_expression && start == previous_end && c == '-' &&
		start > parser->source && start[-1] == '-')
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"expected a separator between adjacent minus signs in a GQL path pattern");
	if (c == '\0')
	{
		parser->token = TOKEN_END;
		return;
	}
	parser->cursor++;
	if (c == '$')
		lex_parameter(parser);
	else if ((c == 'X' || c == 'x') && *parser->cursor == '\'')
		lex_byte_string(parser);
	else if ((end = identifier_end(start, utf8, true)) != start)
	{
		check_identifier_name(parser, start, end - start);
		parser->cursor = end;
		parser->text = pnstrdup(start, end - start);
		parser->token = TOKEN_IDENTIFIER;
	}
	else if (c == '@' && quoted_sequence_delimiter(*parser->cursor))
	{
		flag_unique_feature(parser, "GL11", start);
		lex_quoted_sequence(parser, *parser->cursor++, true);
	}
	else if (quoted_sequence_delimiter(c))
		lex_quoted_sequence(parser, c, false);
	else if (number_digit_width(c == '.' ? parser->cursor : start, 10, utf8) > 0)
		lex_number(parser, start);
	else if (c == '<' && parser->cursor[0] == '~' && parser->cursor[1] == '[')
	{
		parser->cursor += 2;
		parser->token = TOKEN_LEFT_ARROW_TILDE_BRACKET;
	}
	else if (c == ']' && parser->cursor[0] == '~' && parser->cursor[1] == '>')
	{
		parser->cursor += 2;
		parser->token = TOKEN_BRACKET_TILDE_RIGHT_ARROW;
	}
	else if (c == '<' && parser->cursor[0] == '-' && parser->cursor[1] == '/' &&
			 parser->cursor[2] != '*' && parser->cursor[2] != '/')
	{
		parser->cursor += 2;
		parser->token = TOKEN_LEFT_MINUS_SLASH;
	}
	else if (c == '<' && parser->cursor[0] == '~' && parser->cursor[1] == '/' &&
			 parser->cursor[2] != '*' && parser->cursor[2] != '/')
	{
		parser->cursor += 2;
		parser->token = TOKEN_LEFT_TILDE_SLASH;
	}
	else if (c == '|' && parser->cursor[0] == '+' && parser->cursor[1] == '|')
	{
		parser->cursor += 2;
		parser->token = TOKEN_PIPE_PLUS_PIPE;
	}
	else if (c == '<' && parser->cursor[0] == '-' && parser->cursor[1] == '[')
	{
		parser->cursor += 2;
		parser->token = TOKEN_LEFT_ARROW_BRACKET;
	}
	else if (c == ']' && parser->cursor[0] == '-' && parser->cursor[1] == '>')
	{
		parser->cursor += 2;
		parser->token = TOKEN_BRACKET_RIGHT_ARROW;
	}
	else if (c == '-' && *parser->cursor == '[')
	{
		parser->cursor++;
		parser->token = TOKEN_MINUS_BRACKET;
	}
	else if (c == ']' && *parser->cursor == '-')
	{
		parser->cursor++;
		parser->token = TOKEN_BRACKET_MINUS;
	}
	else if (c == '~' && *parser->cursor == '[')
	{
		parser->cursor++;
		parser->token = TOKEN_TILDE_LEFT_BRACKET;
	}
	else if (c == ']' && *parser->cursor == '~')
	{
		parser->cursor++;
		parser->token = TOKEN_BRACKET_TILDE;
	}
	else if (c == '<' && *parser->cursor == '~')
	{
		parser->cursor++;
		parser->token = TOKEN_LEFT_ARROW_TILDE;
	}
	else if (c == '~' && *parser->cursor == '>')
	{
		parser->cursor++;
		parser->token = TOKEN_TILDE_RIGHT_ARROW;
	}
	else if (c == '-' && parser->cursor[0] == '/' &&
			 parser->cursor[1] != '*' && parser->cursor[1] != '/')
	{
		parser->cursor++;
		parser->token = TOKEN_MINUS_SLASH;
	}
	else if (c == '~' && parser->cursor[0] == '/' &&
			 parser->cursor[1] != '*' && parser->cursor[1] != '/')
	{
		parser->cursor++;
		parser->token = TOKEN_TILDE_SLASH;
	}
	else if (c == '<' && parser->cursor[0] == '-' && parser->cursor[1] == '>')
	{
		parser->cursor += 2;
		parser->token = TOKEN_BOTH_ARROWS;
	}
	else if ((c == '-' && *parser->cursor == '>') ||
			 (c == '<' && *parser->cursor == '-'))
	{
		parser->cursor++;
		parser->token = c == '-' ? TOKEN_RIGHT_ARROW : TOKEN_LEFT_ARROW;
	}
	else if (c == '<' && *parser->cursor == '>')
	{
		parser->cursor++;
		parser->token = TOKEN_NOT_EQUAL;
	}
	else if ((c == '<' || c == '>') && *parser->cursor == '=')
	{
		parser->cursor++;
		parser->token = c == '<' ? TOKEN_LESS_EQUAL : TOKEN_GREATER_EQUAL;
	}
	else if (c == '=' && *parser->cursor == '>')
	{
		parser->cursor++;
		parser->token = TOKEN_IMPLIES;
	}
	else if (c == ':' && *parser->cursor == ':')
	{
		parser->cursor++;
		parser->token = TOKEN_TYPED;
	}
	else if (c == '.' && *parser->cursor == '.')
	{
		parser->cursor++;
		parser->token = TOKEN_DOUBLE_PERIOD;
	}
	else if (c == '|' && *parser->cursor == '|')
	{
		parser->cursor++;
		parser->token = TOKEN_CONCAT;
	}
	else if (strchr("()[]{}:.,=;-<>&|!%*+/?~", c) != NULL)
		parser->token = c;
	/* Keep recognized GQL punctuation for unimplemented constructs distinct. */
	else if (parser->request_syntax && ((unsigned char) c < 0x80 || utf8))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid character in GQL source");
	else
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"unsupported character or construct in the experimental GQL subset");
	if (start == previous_end && non_delimiter_token(previous_token) &&
		non_delimiter_token(parser->token))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a separator between GQL tokens");
}

/* Registered only by the regression suite. The two-argument form also
 * exposes actual lexer cursor gaps, individual kinds and decoded bytes. */
PG_FUNCTION_INFO_V1(pg_gql_test_literal_tokens);

Datum
pg_gql_test_literal_tokens(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	GqlParser	parser = {.source = source, .cursor = source, .request_syntax = true};
	StringInfoData trace;
	bool		detailed = PG_NARGS() > 1 && PG_GETARG_BOOL(1);

	initStringInfo(&trace);
	for (;;)
	{
		const char *before = parser.cursor;
		const char *kind;

		next_token(&parser);
		if (!detailed && parser.token == TOKEN_END)
			break;
		switch (parser.token)
		{
			case TOKEN_END:
				kind = "end";
				break;
			case TOKEN_IDENTIFIER:
				kind = "word";
				break;
			case TOKEN_NUMBER:
				kind = "integer";
				break;
			case TOKEN_EXTENDED_INTEGER:
				kind = "extended-integer";
				break;
			case TOKEN_APPROX_NUMBER:
				kind = "scientific";
				break;
			case TOKEN_STRING:
				kind = "single-quoted";
				break;
			case TOKEN_DOUBLE_QUOTED:
				kind = "double-quoted";
				break;
			case TOKEN_DELIMITED_IDENTIFIER:
				kind = "delimited-identifier";
				break;
			case TOKEN_PARAMETER:
				kind = "parameter";
				break;
			case '+':
				kind = "plus";
				break;
			case '-':
				kind = "minus";
				break;
			case '(':
			case ')':
			case ',':
			case '*':
			case '/':
			case '{':
			case '}':
			case '[':
			case ']':
			case ':':
			case '.':
			case '=':
			case '&':
			case '|':
			case '!':
			case '<':
			case '>':
			case TOKEN_NOT_EQUAL:
			case TOKEN_LESS_EQUAL:
			case TOKEN_GREATER_EQUAL:
			case TOKEN_CONCAT:
			case TOKEN_TYPED:
			case TOKEN_DOUBLE_PERIOD:
			case TOKEN_LEFT_ARROW_BRACKET:
			case TOKEN_BRACKET_RIGHT_ARROW:
			case TOKEN_MINUS_BRACKET:
			case TOKEN_BRACKET_MINUS:
				kind = "punctuation";
				break;
			default:
				elog(ERROR, "unexpected token in GQL literal test corpus");
		}
		if (!detailed)
			appendStringInfo(&trace, "%s%s:%d-%d", trace.len ? " " : "", kind,
							 (int) (parser.start - source), (int) (parser.cursor - source));
		else
		{
			int			length = parser.text ? strlen(parser.text) : 0;
			char		punctuation[16];

			if (strcmp(kind, "punctuation") == 0)
			{
				switch (parser.token)
				{
					case TOKEN_NOT_EQUAL: kind = "not-equal"; break;
					case TOKEN_LESS_EQUAL: kind = "less-equal"; break;
					case TOKEN_GREATER_EQUAL: kind = "greater-equal"; break;
					case TOKEN_CONCAT: kind = "concat"; break;
					case TOKEN_TYPED: kind = "typed"; break;
					case TOKEN_DOUBLE_PERIOD: kind = "double-period"; break;
					case TOKEN_LEFT_ARROW_BRACKET: kind = "left-arrow-bracket"; break;
					case TOKEN_BRACKET_RIGHT_ARROW: kind = "bracket-right-arrow"; break;
					case TOKEN_MINUS_BRACKET: kind = "minus-bracket"; break;
					case TOKEN_BRACKET_MINUS: kind = "bracket-minus"; break;
					default:
						snprintf(punctuation, sizeof(punctuation), "ascii-%02x", parser.token);
						kind = punctuation;
						break;
				}
			}
			if (parser.token == TOKEN_STRING || parser.token == TOKEN_DOUBLE_QUOTED ||
				parser.token == TOKEN_DELIMITED_IDENTIFIER ||
				(parser.token == TOKEN_PARAMETER &&
				 (parser.start[1] == '`' || parser.start[1] == '"')))
				length = parser.quoted_length;
			appendStringInfo(&trace, "%s%s:%d:%d:%d:", trace.len ? " " : "", kind,
							 (int) (before - source), (int) (parser.start - source),
							 (int) (parser.cursor - source));
			for (const char *p = parser.start; p < parser.cursor; p++)
				appendStringInfo(&trace, "%02x", (unsigned char) *p);
			appendStringInfoChar(&trace, ':');
			if (!parser.text)
				appendStringInfoChar(&trace, '-');
			else
				for (int i = 0; i < length; i++)
					appendStringInfo(&trace, "%02x", (unsigned char) parser.text[i]);
		}
		if (parser.token == TOKEN_END)
			break;
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(trace.data, trace.len));
}

PG_FUNCTION_INFO_V1(pg_gql_test_quoted_tokens);

Datum
pg_gql_test_quoted_tokens(PG_FUNCTION_ARGS)
{
	const char *source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	GqlParser	parser = {.source = source, .cursor = source, .request_syntax = true};
	StringInfoData decoded;
	bool		first = true;

	initStringInfo(&decoded);
	for (next_token(&parser); parser.token != TOKEN_END; next_token(&parser))
	{
		if (parser.token != TOKEN_STRING && parser.token != TOKEN_DOUBLE_QUOTED &&
			parser.token != TOKEN_DELIMITED_IDENTIFIER)
			continue;
		if (!first)
			appendStringInfoChar(&decoded, ':');
		first = false;
		for (int i = 0; i < parser.quoted_length; i++)
			appendStringInfo(&decoded, "%02x", (unsigned char) parser.text[i]);
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(decoded.data, decoded.len));
}

#define GQL_TOKEN_WORD(name) #name
#include "token_checks.h"
#undef GQL_TOKEN_WORD

static char *
identifier(GqlParser *parser)
{
	char	   *name = parser->text;

	if (!name_token(parser))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL identifier");
	if (parser->token == TOKEN_IDENTIFIER && reserved_identifier(name))
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					psprintf("reserved word \"%s\" is not a GQL identifier", name));
	if (parser->token == TOKEN_DOUBLE_QUOTED)
		check_delimited_name(parser, name, parser->quoted_length);
	next_token(parser);
	return name;
}

static void
flag_delimited_variable(GqlParser *parser)
{
	if (parser->token == TOKEN_DELIMITED_IDENTIFIER || parser->token == TOKEN_DOUBLE_QUOTED)
		flag_feature(parser, "PGGQL_DELIMITED_VARIABLE", parser->start);
}

static char *
variable_identifier(GqlParser *parser, GqlNameSpan *span)
{
	if (span != NULL)
		record_name_span(parser, span);
	flag_delimited_variable(parser);
	return identifier(parser);
}

static int64 parse_unsigned_integer(GqlParser *parser, const char *expected,
									int64 maximum, int overflow_code, const char *overflow_message);

static bool starts_catalog_name(const GqlParser *parser);
static const char *parse_graph_name(GqlParser *parser, bool type_may_follow);
static GqlGraphDdl *parse_graph_ddl(GqlParser *parser);

/* §18.9, Cor. 1 rule 40.1 applies to both spellings of a list type. */
static int64
parse_list_max_length(GqlParser *parser)
{
	int64		maximum;

	if (parser->token != '[')
		return 0;
	flag_feature(parser, "GV51", parser->start);
	next_token(parser);
	maximum = parse_unsigned_integer(parser, "expected a GQL list maximum length",
									 PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
									 "GQL list maximum length out of range");
	if (maximum == 0)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL list maximum length must be positive");
	expect_token(parser, ']');
	return maximum;
}

static GqlTypeTest *parse_nested_type_test(GqlParser *parser, bool nested_record, const char *unsupported);

static void
add_scalar_limit(GqlParser *parser, List **limits, Oid type, GqlTypeBounds *bounds, uint32 *mask)
{
	if (*mask == GQL_TYPED_INT && bounds->kind == GQL_BOUND_NONE &&
		(type == INT4OID || type == INT8OID))
		set_type_bounds(parser, bounds, GQL_BOUND_SIGNED, 0, type == INT4OID ? 32 : 64);
	if (bounds->kind != GQL_BOUND_NONE)
	{
		GqlTypedLimit *limit = palloc0(sizeof(GqlTypedLimit));

		limit->type = type;
		limit->bounds = *bounds;
		*limits = lappend(*limits, limit);
		*mask = 0;
	}
}

static int
compare_field_names(const ListCell *left, const ListCell *right)
{
	const GqlTypeTest *a = lfirst(left);
	const GqlTypeTest *b = lfirst(right);

	return strcmp(a->name, b->name);
}

static bool starts_closed_element_type(GqlParser *parser);
static GqlValueType *parse_object_constraint(GqlParser *parser, bool graph);

static Oid
parse_single_value_type(GqlParser *parser, GqlTypeBounds *bounds, List **limits,
						uint32 *typed_mask, bool *not_null,
						bool nested_record, const char *unsupported, GqlFlagDimensions *unmapped)
{
	/*
	 * Parse an ISO GQL value type specification and map it to its
	 * corresponding PostgreSQL type OID, type-predicate mask, and nullability
	 * constraint.
	 *
	 * Supported categories include:
	 * - Boolean truth types (BOOL, BOOLEAN)
	 * - Character string types (STRING, CHAR, VARCHAR) with length bounds
	 * - Byte string types (BYTES, BINARY, VARBINARY) with length bounds
	 * - Exact numeric types (INT, INTEGER, INT8..INT256, SMALLINT, BIGINT,
	 *   UINT*, USMALLINT, UBIGINT, DECIMAL, DEC) with signed/unsigned and
	 *   precision/scale modifiers
	 * - Approximate numeric types (FLOAT, FLOAT16..FLOAT256, REAL, DOUBLE
	 *   PRECISION)
	 * - Temporal instant and duration types (DATE, TIME, DATETIME, TIMESTAMP,
	 *   DURATION) with time zone and precision clauses
	 * - Reference value types (NODE, VERTEX, EDGE, RELATIONSHIP) and
	 *   constructed collection/record types (PATH, LIST, ARRAY, RECORD, ANY)
	 *
	 * Feature flags and syntax diagnostics are recorded for each matched
	 * type production according to the active parser context.
	 */
	GqlTypedLimit *shape = NULL;
	const char *start = parser->start;
	bool		has_signed = false;
	bool		has_unsigned = false;
	bool		is_int = false;
	bool		is_decimal = false;
	bool		is_float = false;
	bool		is_char = false;
	bool		is_varchar = false;
	bool		is_string = false;
	bool		is_bytes = false;
	bool		is_varbinary = false;
	uint32		mask = GQL_TYPED_ANY;
	Oid			type = InvalidOid;

	/* §18.9 CR 1 excludes the specification's GROUP list types. */
	if (keyword(parser, "GROUP"))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GROUP is not allowed in a GQL list type");
	if (keyword(parser, "TYPED"))
	{
		next_token(parser);
		expect_keyword(parser, "NULL");
		flag_feature(parser, "GV70", start);
		flag_feature(parser, "GV71", start);
		mask = GQL_TYPED_NULL;
		type = JSONBOID;
		goto check_not_null;
	}
	if (keyword(parser, "NULL") || keyword(parser, "NOTHING"))
	{
		bool		empty = keyword(parser, "NOTHING");

		next_token(parser);
		if (!empty && keyword(parser, "NOT"))
		{
			next_token(parser);
			expect_keyword(parser, "NULL");
			empty = true;
		}
		flag_feature(parser, "GV70", start);
		flag_feature(parser, empty ? "GV72" : "GV71", start);
		mask = empty ? 0 : GQL_TYPED_NULL;
		type = JSONBOID;
		if (not_null != NULL)
			*not_null = empty;
		goto check_list_suffix;
	}
	if (keyword(parser, "ANY"))
	{
		next_token(parser);
		if (keyword(parser, "PROPERTY"))
		{
			next_token(parser);
			if (keyword(parser, "GRAPH"))
			{
				flag_feature(parser, "GV60", start);
				next_token(parser);
				mask = GQL_TYPED_GRAPH;
				type = JSONBOID;
				goto check_not_null;
			}
			expect_keyword(parser, "VALUE");
			flag_feature(parser, "GV65", start);
			flag_feature(parser, "GV68", start);
			mask = GQL_TYPED_PROPERTY_MASK | GQL_TYPED_LIST | GQL_TYPED_RECORD | GQL_TYPED_NULL;
			type = JSONBOID;
			goto check_not_null;
		}
		if (keyword(parser, "GRAPH"))
		{
			flag_feature(parser, "GV60", start);
			next_token(parser);
			mask = GQL_TYPED_GRAPH;
			type = JSONBOID;
			goto check_not_null;
		}
		if (keyword(parser, "RECORD"))
		{
			flag_feature(parser, "GV45", start);
			flag_feature(parser, "GV47", start);
			if (nested_record)
				flag_feature(parser, "GV48", start);
			next_token(parser);
			mask = GQL_TYPED_RECORD;
			type = JSONBOID;
			goto check_not_null;
		}
		if (keyword(parser, "NODE") || keyword(parser, "VERTEX"))
		{
			next_token(parser);
			mask = GQL_TYPED_NODE;
			type = gql_type_oid("node_reference");
			goto check_not_null;
		}
		if (keyword(parser, "EDGE") || keyword(parser, "RELATIONSHIP"))
		{
			next_token(parser);
			mask = GQL_TYPED_EDGE;
			type = gql_type_oid("edge_reference");
			goto check_not_null;
		}
		if (keyword(parser, "VALUE"))
			next_token(parser);
		if (parser->token == '<')
		{
			uint32		union_mask = 0;
			bool		all_not_null = false;
			int			members = 0;
			List	   *components = NIL;

			flag_feature(parser, "GV65", start);
			flag_feature(parser, "GV67", start);
			next_token(parser);
			for (;;)
			{
				uint32		member_mask = 0;
				bool		member_not_null = false;
				GqlTypeBounds member_bounds = {0};

				check_stack_depth();
				(void) parse_single_value_type(parser, &member_bounds,
											   limits ? &components : NULL, &member_mask,
											   &member_not_null, nested_record, unsupported, NULL);
				union_mask |= member_mask;
				if (members != 0 && all_not_null != member_not_null)
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL union members must have the same nullability");
				members++;
				all_not_null = member_not_null;
				if (parser->token != '|')
					break;
				next_token(parser);
			}
			/* Count syntactic occurrences before collapsing equivalent members. */
			if (members < 2)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "a closed GQL union requires at least two members");
			expect_token(parser, '>');
			/* A closed union's nullability comes from its members. */
			if (not_null != NULL)
				*not_null = all_not_null;
			if (keyword(parser, "LIST") || keyword(parser, "ARRAY"))
			{
				GqlTypeTest *element = palloc0(sizeof(GqlTypeTest));

				element->mask = union_mask;
				element->not_null = all_not_null;
				element->limits = components;
				shape = palloc0(sizeof(GqlTypedLimit));
				shape->type = ANYARRAYOID;
				shape->element = element;
				flag_feature(parser, "GV50", parser->start);
				next_token(parser);
				shape->max_items = parse_list_max_length(parser);
				if (not_null != NULL)
					*not_null = false;
				mask = GQL_TYPED_LIST;
				type = JSONBOID;
				goto check_not_null;
			}
			if (limits != NULL)
				*limits = list_concat(*limits, components);
			if (typed_mask != NULL)
				*typed_mask = union_mask;
			return JSONBOID;
		}
		else
		{
			flag_feature(parser, "GV65", start);
			flag_feature(parser, "GV66", start);
			mask = GQL_TYPED_ANY;
		}
		type = JSONBOID;
		goto check_not_null;
	}
	if (keyword(parser, "PROPERTY"))
	{
		next_token(parser);
		if (!keyword(parser, "GRAPH"))
		{
			expect_keyword(parser, "VALUE");
			flag_feature(parser, "GV65", start);
			flag_feature(parser, "GV68", start);
			mask = GQL_TYPED_PROPERTY_MASK | GQL_TYPED_LIST | GQL_TYPED_RECORD | GQL_TYPED_NULL;
			type = JSONBOID;
			goto check_not_null;
		}
	}
	if (keyword(parser, "GRAPH"))
	{
		flag_feature(parser, "GV60", start);
		next_token(parser);
		mask = GQL_TYPED_GRAPH;
		if (parser->token == '{' && (limits || parser->flags))
		{
			shape = palloc0_object(GqlTypedLimit);
			shape->reference = parse_object_constraint(parser, true);
		}
		type = JSONBOID;
		goto check_not_null;
	}
	if ((limits || parser->flags) && starts_closed_element_type(parser))
	{
		shape = palloc0_object(GqlTypedLimit);
		shape->reference = parse_object_constraint(parser, false);
		mask = shape->reference->family;
		type = gql_type_oid(mask == GQL_TYPED_NODE ? "node_reference" : "edge_reference");
		goto check_not_null;
	}
	if (keyword(parser, "PATH"))
	{
		flag_feature(parser, "GV55", start);
		next_token(parser);
		mask = GQL_TYPED_PATH;
		type = JSONBOID;
		goto check_not_null;
	}
	if (keyword(parser, "NODE") || keyword(parser, "VERTEX"))
	{
		next_token(parser);
		mask = GQL_TYPED_NODE;
		type = gql_type_oid("node_reference");
		goto check_not_null;
	}
	if (keyword(parser, "EDGE") || keyword(parser, "RELATIONSHIP"))
	{
		next_token(parser);
		mask = GQL_TYPED_EDGE;
		type = gql_type_oid("edge_reference");
		goto check_not_null;
	}
	if (keyword(parser, "RECORD") || parser->token == '{' ||
		keyword(parser, "BINDING") || keyword(parser, "TABLE"))
	{
		bool		table = keyword(parser, "BINDING") || keyword(parser, "TABLE");

		if (table)
		{
			flag_feature(parser, "GV61", start);
			if (keyword(parser, "BINDING"))
				next_token(parser);
			expect_keyword(parser, "TABLE");
		}
		else
		{
			flag_feature(parser, "GV45", start);
			if (nested_record)
				flag_feature(parser, "GV48", start);
			if (keyword(parser, "RECORD"))
				next_token(parser);
		}
		if (parser->token == '{')
		{
			if (!table)
				flag_feature(parser, "GV46", start);
			shape = palloc0(sizeof(GqlTypedLimit));
			shape->table = table;
			shape->type = RECORDOID;
			next_token(parser);
			if (parser->token != '}')
			{
				for (;;)
				{
					char	   *name = identifier(parser);
					GqlTypeTest *field;

					if (parser->token == TOKEN_TYPED || keyword(parser, "TYPED"))
						next_token(parser);
					if (!gql_record_fields_fit(list_length(shape->fields), 1))
						parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
									"too many GQL record field types");
					field = parse_nested_type_test(parser, true, unsupported);
					field->name = name;
					shape->fields = lappend(shape->fields, field);
					if (parser->token != ',')
						break;
					next_token(parser);
				}
			}
			list_sort(shape->fields, compare_field_names);
			for (int i = 1; i < list_length(shape->fields); i++)
				if (!compare_field_names(list_nth_cell(shape->fields, i - 1), list_nth_cell(shape->fields, i)))
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "duplicate GQL record field type");
			expect_token(parser, '}');
		}
		else if (!table)
			flag_feature(parser, "GV47", start);
		mask = table ? GQL_TYPED_TABLE : GQL_TYPED_RECORD;
		type = JSONBOID;
		goto check_not_null;
	}
	if (keyword(parser, "LIST") || keyword(parser, "ARRAY"))
	{
		shape = palloc0(sizeof(GqlTypedLimit));
		shape->type = ANYARRAYOID;
		flag_feature(parser, "GV50", parser->start);
		next_token(parser);
		if (parser->token == '<')
		{
			next_token(parser);
			shape->element = parse_nested_type_test(parser, nested_record, unsupported);
			expect_token(parser, '>');
		}
		else
		{
			flag_feature(parser, "GV65", start);
			flag_feature(parser, "GV66", start);
		}
		shape->max_items = parse_list_max_length(parser);
		if (shape->element == NULL && shape->max_items == 0)
			shape = NULL;
		mask = GQL_TYPED_LIST;
		type = JSONBOID;
		goto check_not_null;
	}
	if (keyword(parser, "DATE"))
	{
		flag_feature(parser, "GV39", start);
		next_token(parser);
		mask = GQL_TYPED_DATE;
		type = DATEOID;
		goto check_not_null;
	}
	if (keyword(parser, "LOCAL"))
	{
		next_token(parser);
		if (keyword(parser, "DATETIME") || keyword(parser, "TIMESTAMP"))
		{
			flag_feature(parser, "GV39", start);
			next_token(parser);
			mask = GQL_TYPED_LOCAL_DATETIME;
			type = TIMESTAMPOID;
			goto check_not_null;
		}
		if (keyword(parser, "TIME"))
		{
			flag_feature(parser, "GV39", start);
			next_token(parser);
			mask = GQL_TYPED_LOCAL_TIME;
			type = TIMEOID;
			goto check_not_null;
		}
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected DATETIME or TIME after LOCAL in GQL type");
	}
	if (keyword(parser, "ZONED"))
	{
		next_token(parser);
		if (keyword(parser, "DATETIME") || keyword(parser, "TIMESTAMP"))
		{
			flag_feature(parser, "GV40", start);
			next_token(parser);
			mask = GQL_TYPED_ZONED_DATETIME;
			type = TIMESTAMPTZOID;
			goto check_not_null;
		}
		if (keyword(parser, "TIME"))
		{
			flag_feature(parser, "GV40", start);
			next_token(parser);
			mask = GQL_TYPED_ZONED_TIME;
			type = TIMETZOID;
			goto check_not_null;
		}
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected DATETIME or TIME after ZONED in GQL type");
	}
	if (keyword(parser, "TIMESTAMP") || keyword(parser, "DATETIME") || keyword(parser, "TIME"))
	{
		bool		is_time = keyword(parser, "TIME");
		bool		with_tz = !is_time && keyword(parser, "DATETIME");

		next_token(parser);
		if (keyword(parser, "WITH") || keyword(parser, "WITHOUT"))
		{
			with_tz = keyword(parser, "WITH");
			next_token(parser);
			expect_keyword(parser, "TIME");
			expect_keyword(parser, "ZONE");
		}
		flag_feature(parser, with_tz ? "GV40" : "GV39", start);
		mask = is_time ? (with_tz ? GQL_TYPED_ZONED_TIME : GQL_TYPED_LOCAL_TIME) :
			(with_tz ? GQL_TYPED_ZONED_DATETIME : GQL_TYPED_LOCAL_DATETIME);
		type = is_time ? (with_tz ? TIMETZOID : TIMEOID) : (with_tz ? TIMESTAMPTZOID : TIMESTAMPOID);
		goto check_not_null;
	}
	if (keyword(parser, "DURATION"))
	{
		flag_feature(parser, "GV41", start);
		next_token(parser);
		expect_token(parser, '(');
		if (keyword(parser, "YEAR"))
		{
			next_token(parser);
			expect_keyword(parser, "TO");
			expect_keyword(parser, "MONTH");
			mask = GQL_TYPED_YEAR_MONTH;
		}
		else if (keyword(parser, "DAY"))
		{
			next_token(parser);
			expect_keyword(parser, "TO");
			expect_keyword(parser, "SECOND");
			mask = GQL_TYPED_DAY_TIME;
		}
		else
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected YEAR TO MONTH or DAY TO SECOND in GQL DURATION type");
		expect_token(parser, ')');
		type = INTERVALOID;
		goto check_not_null;
	}
	if (keyword(parser, "SIGNED"))
	{
		has_signed = true;
		next_token(parser);
	}
	else if (keyword(parser, "UNSIGNED"))
	{
		has_unsigned = true;
		next_token(parser);
	}
	/* §18.9: an explicit sign requires a verbose INTEGER spelling.
	 * Keep accepting the shorter aliases and report them at the sign. */
	if ((has_signed || has_unsigned) &&
		(keyword(parser, "INT") || keyword(parser, "SMALLINT") || keyword(parser, "BIGINT") ||
		 keyword(parser, "INT8") || keyword(parser, "INT16") || keyword(parser, "INT32") ||
		 keyword(parser, "INT64") || keyword(parser, "INT128") || keyword(parser, "INT256")))
		flag_feature(parser, "PGGQL_INTEGER_TYPE_ABBREVIATION", start);
	/* A PostgreSQL carrier can be wider than the declared GQL domain. */
	if (bounds != NULL)
	{
		bool		uns = has_unsigned || keyword(parser, "UINT") || keyword(parser, "USMALLINT") ||
			keyword(parser, "UBIGINT") || keyword(parser, "UINT8") || keyword(parser, "UINT16") ||
			keyword(parser, "UINT32") || keyword(parser, "UINT64") || keyword(parser, "UINT128") ||
			keyword(parser, "UINT256");
		int			bits = 0;

		if (keyword(parser, "INT8") || keyword(parser, "INTEGER8") || keyword(parser, "UINT8"))
			bits = 8;
		else if (keyword(parser, "INT16") || keyword(parser, "INTEGER16") || keyword(parser, "UINT16") ||
				 keyword(parser, "SMALLINT") || keyword(parser, "SMALL") || keyword(parser, "USMALLINT"))
			bits = 16;
		else if (keyword(parser, "UINT32") || keyword(parser, "UINT") ||
				 (uns && (keyword(parser, "INT32") || keyword(parser, "INTEGER32") ||
						  keyword(parser, "INT") || keyword(parser, "INTEGER"))))
			bits = 32;
		else if (keyword(parser, "UINT64") || keyword(parser, "UBIGINT") ||
				 (uns && (keyword(parser, "INT64") || keyword(parser, "INTEGER64") ||
						  keyword(parser, "BIGINT") || keyword(parser, "BIG"))))
			bits = 64;
		else if (keyword(parser, "UINT128") || keyword(parser, "INT128") || keyword(parser, "INTEGER128"))
			bits = 128;
		else if (keyword(parser, "UINT256") || keyword(parser, "INT256") || keyword(parser, "INTEGER256"))
			bits = 256;
		if (bits != 0)
			set_type_bounds(parser, bounds, uns ? GQL_BOUND_UNSIGNED : GQL_BOUND_SIGNED, 0, bits);
	}
	if (keyword(parser, "SMALL"))
	{
		next_token(parser);
		if (!keyword(parser, "INTEGER") && !keyword(parser, "INT"))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected INTEGER after SMALL in GQL property type");
		if (keyword(parser, "INT"))
			flag_feature(parser, "PGGQL_INTEGER_TYPE_ABBREVIATION", start);
		flag_feature(parser, has_unsigned ? "GV05" : "GV18", start);
		next_token(parser);
		mask = GQL_TYPED_INT;
		type = INT4OID;
		goto check_not_null;
	}
	if (keyword(parser, "BIG"))
	{
		next_token(parser);
		if (!keyword(parser, "INTEGER") && !keyword(parser, "INT"))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected INTEGER after BIG in GQL property type");
		if (keyword(parser, "INT"))
			flag_feature(parser, "PGGQL_INTEGER_TYPE_ABBREVIATION", start);
		flag_feature(parser, has_unsigned ? "GV10" : "GV19", start);
		next_token(parser);
		mask = GQL_TYPED_INT;
		type = has_unsigned ? NUMERICOID : INT8OID;
		goto check_not_null;
	}
	if (parser->token != TOKEN_IDENTIFIER)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL property type");
	if (has_unsigned)
	{
		if (keyword(parser, "INTEGER8") || keyword(parser, "INT8"))
		{
			flag_feature(parser, "GV01", start);
			type = INT4OID;
		}
		else if (keyword(parser, "INTEGER16") || keyword(parser, "INT16"))
		{
			flag_feature(parser, "GV03", start);
			type = INT4OID;
		}
		else if (keyword(parser, "SMALLINT"))
		{
			flag_feature(parser, "GV05", start);
			type = INT4OID;
		}
		else if (keyword(parser, "INTEGER32") || keyword(parser, "INT32"))
		{
			flag_feature(parser, "GV06", start);
			type = INT8OID;
		}
		else if (keyword(parser, "INTEGER") || keyword(parser, "INT"))
		{
			flag_feature(parser, "GV08", start);
			is_int = true;
			type = INT8OID;
		}
		else if (keyword(parser, "BIGINT"))
		{
			flag_feature(parser, "GV10", start);
			type = NUMERICOID;
		}
		else if (keyword(parser, "INTEGER64") || keyword(parser, "INT64"))
		{
			flag_feature(parser, "GV11", start);
			type = NUMERICOID;
		}
		else if (keyword(parser, "INTEGER128") || keyword(parser, "INT128"))
		{
			flag_feature(parser, "GV13", start);
			type = NUMERICOID;
		}
		else if (keyword(parser, "INTEGER256") || keyword(parser, "INT256"))
		{
			flag_feature(parser, "GV15", start);
			type = NUMERICOID;
		}
		else
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, unsupported);
		mask = GQL_TYPED_INT;
		next_token(parser);
		goto check_type_params;
	}
	if (has_signed && !keyword(parser, "INTEGER") && !keyword(parser, "INT") &&
		!keyword(parser, "INTEGER8") && !keyword(parser, "INT8") &&
		!keyword(parser, "INTEGER16") && !keyword(parser, "INT16") &&
		!keyword(parser, "SMALLINT") &&
		!keyword(parser, "INTEGER32") && !keyword(parser, "INT32") &&
		!keyword(parser, "INTEGER64") && !keyword(parser, "INT64") &&
		!keyword(parser, "BIGINT") &&
		!keyword(parser, "INTEGER128") && !keyword(parser, "INT128") &&
		!keyword(parser, "INTEGER256") && !keyword(parser, "INT256"))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, unsupported);
	if (parser->flags == NULL &&
		(keyword(parser, "FLOAT16") || keyword(parser, "FLOAT128") || keyword(parser, "FLOAT256")))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "unsupported GQL floating point width");
	if (keyword(parser, "UINT8"))
	{
		flag_feature(parser, "GV01", start);
		mask = GQL_TYPED_INT;
		type = INT4OID;
	}
	else if (keyword(parser, "INT8") || keyword(parser, "INTEGER8"))
	{
		flag_feature(parser, "GV02", start);
		mask = GQL_TYPED_INT;
		type = INT4OID;
	}
	else if (keyword(parser, "UINT16"))
	{
		flag_feature(parser, "GV03", start);
		mask = GQL_TYPED_INT;
		type = INT4OID;
	}
	else if (keyword(parser, "USMALLINT"))
	{
		flag_feature(parser, "GV05", start);
		mask = GQL_TYPED_INT;
		type = INT4OID;
	}
	else if (keyword(parser, "UINT32"))
	{
		flag_feature(parser, "GV06", start);
		mask = GQL_TYPED_INT;
		type = INT8OID;
	}
	else if (keyword(parser, "UINT"))
	{
		flag_feature(parser, "GV08", start);
		is_int = true;
		mask = GQL_TYPED_INT;
		type = INT8OID;
	}
	else if (keyword(parser, "UBIGINT"))
	{
		flag_feature(parser, "GV10", start);
		mask = GQL_TYPED_INT;
		type = NUMERICOID;
	}
	else if (keyword(parser, "UINT64"))
	{
		flag_feature(parser, "GV11", start);
		mask = GQL_TYPED_INT;
		type = NUMERICOID;
	}
	else if (keyword(parser, "UINT128"))
	{
		flag_feature(parser, "GV13", start);
		mask = GQL_TYPED_INT;
		type = NUMERICOID;
	}
	else if (keyword(parser, "INT128") || keyword(parser, "INTEGER128"))
	{
		flag_feature(parser, "GV14", start);
		mask = GQL_TYPED_INT;
		type = NUMERICOID;
	}
	else if (keyword(parser, "UINT256"))
	{
		flag_feature(parser, "GV15", start);
		mask = GQL_TYPED_INT;
		type = NUMERICOID;
	}
	else if (keyword(parser, "INT256") || keyword(parser, "INTEGER256"))
	{
		flag_feature(parser, "GV16", start);
		mask = GQL_TYPED_INT;
		type = NUMERICOID;
	}
	else if (keyword(parser, "FLOAT16"))
	{
		flag_feature(parser, "GV20", start);
		if (unmapped)
			*unmapped = (GqlFlagDimensions) {FLAG_NUMERIC_FLOAT, 10, 4};
		mask = GQL_TYPED_FLOAT;
		type = FLOAT8OID;
	}
	else if (keyword(parser, "FLOAT128"))
	{
		flag_feature(parser, "GV25", start);
		if (unmapped)
			*unmapped = (GqlFlagDimensions) {FLAG_NUMERIC_FLOAT, 112, 14};
		mask = GQL_TYPED_FLOAT;
		type = FLOAT8OID;
	}
	else if (keyword(parser, "FLOAT256"))
	{
		flag_feature(parser, "GV26", start);
		if (unmapped)
			*unmapped = (GqlFlagDimensions) {FLAG_NUMERIC_FLOAT, 236, 18};
		mask = GQL_TYPED_FLOAT;
		type = FLOAT8OID;
	}
	else if (keyword(parser, "BYTES") || keyword(parser, "BYTE") ||
			 keyword(parser, "BINARY") || keyword(parser, "VARBINARY"))
	{
		flag_feature(parser, "GV35", start);
		if (keyword(parser, "BYTE"))
		{
			next_token(parser);
			if (keyword(parser, "VARYING"))
			{
				is_varbinary = true;
				next_token(parser);
			}
			else
				flag_feature(parser, "GV38", start);
		}
		else if (keyword(parser, "BYTES"))
		{
			is_bytes = true;
			next_token(parser);
		}
		else if (keyword(parser, "BINARY"))
		{
			next_token(parser);
			if (keyword(parser, "VARYING"))
			{
				is_varbinary = true;
				next_token(parser);
			}
			else
				flag_feature(parser, "GV38", start);
		}
		else
		{
			is_varbinary = true;
			next_token(parser);
		}
		mask = GQL_TYPED_BYTES;
		type = BYTEAOID;
		if (parser->token == '(')
		{
			int64		first_len;

			next_token(parser);
			first_len = parse_unsigned_integer(parser, "expected a GQL byte string length",
											   PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
											   "GQL byte string length out of range");
			if (is_bytes && parser->token == ',')
			{
				int64		max_len;

				flag_feature(parser, "GV36", start);
				flag_feature(parser, "GV37", start);
				next_token(parser);
				max_len = parse_unsigned_integer(parser, "expected a GQL byte string maximum length",
												 PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
												 "GQL byte string maximum length out of range");
				if (max_len < 1 || first_len > max_len)
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid GQL byte string length bounds");
				set_type_bounds(parser, bounds, GQL_BOUND_LENGTH, first_len, max_len);
			}
			else
			{
				if (first_len < 1)
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL byte string length must be at least 1");
				set_type_bounds(parser, bounds, GQL_BOUND_LENGTH, is_bytes || is_varbinary ? 0 : first_len, first_len);
				if (is_bytes || is_varbinary)
					flag_feature(parser, "GV37", start);
			}
			expect_token(parser, ')');
		}
		else if (!is_bytes && !is_varbinary)
			set_type_bounds(parser, bounds, GQL_BOUND_LENGTH, 1, 1);
		goto check_not_null;
	}
	else
	{
		type = gql_property_type(parser->text);
		if (!OidIsValid(type))
		{
			/* §18.9 has no bare user-defined value type name. Preserve
			 * 0A000 for recognized but unsupported type keywords. */
			if (parser->request_syntax && !reserved_identifier(parser->text))
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "unknown GQL value type");
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, unsupported);
		}
		if (type == BOOLOID)
			mask = GQL_TYPED_BOOL;
		else if (type == INT4OID || type == INT8OID)
			mask = GQL_TYPED_INT;
		else if (type == NUMERICOID)
			mask = GQL_TYPED_DEC;
		else if (type == FLOAT8OID)
			mask = GQL_TYPED_FLOAT;
		else if (type == TEXTOID)
			mask = GQL_TYPED_STRING;
		if (keyword(parser, "INT16") || keyword(parser, "INTEGER16"))
			flag_feature(parser, "GV04", start);
		else if (keyword(parser, "INT32") || keyword(parser, "INTEGER32"))
			flag_feature(parser, "GV07", start);
		else if (keyword(parser, "INT64") || keyword(parser, "INTEGER64"))
			flag_feature(parser, "GV12", start);
		else if (keyword(parser, "SMALLINT"))
			flag_feature(parser, "GV18", start);
		else if (keyword(parser, "BIGINT"))
			flag_feature(parser, "GV19", start);
		else if (keyword(parser, "INT") || keyword(parser, "INTEGER"))
			is_int = true;
		else if (type == NUMERICOID)
		{
			flag_feature(parser, "GV17", start);
			is_decimal = true;
		}
		else if (keyword(parser, "FLOAT32"))
		{
			flag_feature(parser, "GV21", start);
			set_type_bounds(parser, bounds, GQL_BOUND_FLOAT32, 0, 32);
		}
		else if (keyword(parser, "FLOAT"))
			is_float = true;
		else if (keyword(parser, "REAL"))
		{
			flag_feature(parser, "GV23", start);
			set_type_bounds(parser, bounds, GQL_BOUND_FLOAT32, 0, 32);
		}
		else if (keyword(parser, "DOUBLE"))
		{
			flag_feature(parser, "GV23", start);
			next_token(parser);
			if (keyword(parser, "PRECISION"))
				next_token(parser);
			goto check_not_null;
		}
		else if (keyword(parser, "FLOAT64"))
			flag_feature(parser, "GV24", start);
		else if (keyword(parser, "CHAR") || keyword(parser, "CHARACTER"))
		{
			next_token(parser);
			if (keyword(parser, "VARYING"))
			{
				is_varchar = true;
				next_token(parser);
			}
			else
			{
				is_char = true;
				if (parser->token == '(')
					flag_feature(parser, "GV32", start);
				else
					set_type_bounds(parser, bounds, GQL_BOUND_LENGTH, 1, 1);
			}
			goto check_type_params;
		}
		else if (keyword(parser, "VARCHAR"))
			is_varchar = true;
		else if (keyword(parser, "STRING"))
			is_string = true;
	}
	next_token(parser);
check_type_params:
	if (parser->token == '(')
	{
		if (is_int)
		{
			bool		uns = has_unsigned || type == INT8OID;
			int64		precision;
			int			bits;

			flag_feature(parser, "GV09", start);
			next_token(parser);
			precision = parse_unsigned_integer(parser, "expected a GQL integer precision",
											   PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
											   "GQL integer precision out of range");
			if (precision < 1)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL integer precision must be at least 1");
			if (precision > (uns ? 256 : 255))
			{
				if (parser->flags == NULL)
					parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL integer precision exceeds the supported limit");
				if (unmapped)
					*unmapped = (GqlFlagDimensions) {uns ? FLAG_NUMERIC_UNSIGNED : FLAG_NUMERIC_SIGNED, precision, 0};
			}
			/* §18.9 SR 35–36. Requested precision is a minimum number
			 * of magnitude bits. Choose a binary width large enough for
			 * values accepted by the former decimal bounds up to p=76. */
			/* UINT(10..18) retains its bigint carrier and therefore
			 * cannot use the sign bit for the magnitude. */
			if (precision <= 9)
				bits = 32;
			else if (precision <= 18)
				bits = uns ? 63 : 64;
			else
				bits = precision <= 38 ? 128 : 256;
			set_type_bounds(parser, bounds, uns ? GQL_BOUND_UNSIGNED : GQL_BOUND_SIGNED, 0, bits);
			type = !uns && bits == 32 ? INT4OID : bits <= 64 ? INT8OID : NUMERICOID;
			expect_token(parser, ')');
		}
		else if (is_decimal)
		{
			int64		precision;
			int64		scale = 0;

			/* Cor. 1 §18.9 CR 17 covers all exact numeric types. */
			flag_feature(parser, "GV09", start);
			next_token(parser);
			precision = parse_unsigned_integer(parser, "expected a GQL decimal precision",
											   PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
											   "GQL decimal precision out of range");
			if (precision < 1)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL decimal precision must be at least 1");
			if (parser->token == ',')
			{
				next_token(parser);
				scale = parse_unsigned_integer(parser, "expected a GQL decimal scale",
											   PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
											   "GQL decimal scale out of range");
				if (scale > precision)
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL decimal scale cannot exceed precision");
			}
			set_type_bounds(parser, bounds, GQL_BOUND_DECIMAL, scale, precision);
			if (unmapped && precision > PG_INT32_MAX)
				*unmapped = (GqlFlagDimensions) {FLAG_NUMERIC_DECIMAL, precision, scale};
			expect_token(parser, ')');
		}
		else if (is_float)
		{
			int64		precision;
			int64		scale = 0;
			bool		scaled;

			flag_feature(parser, "GV22", start);
			next_token(parser);
			precision = parse_unsigned_integer(parser, "expected a GQL float precision",
											   PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
											   "GQL float precision out of range");
			if (precision < 2)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL float precision must be at least 2");
			scaled = parser->token == ',';
			if (scaled)
			{
				next_token(parser);
				scale = parse_unsigned_integer(parser, "expected a GQL float scale",
											  PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
											  "GQL float scale out of range");
			}
			/* §18.9 SR 40,43 use 23/52 fraction bits and 7/10 exponent
			 * magnitude bits. The implicit leading bit is not a fraction
			 * bit. Retain only the old unscaled FLOAT(53) as an alias. */
			if (!scaled && precision == 53)
				flag_feature(parser, "PGGQL_FLOAT53", start);
			else if (precision > 52 || scale > 10)
			{
				if (parser->flags == NULL)
					parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
								"GQL FLOAT supports precision 2 through 52 and scale 0 through 10");
				if (unmapped)
					*unmapped = (GqlFlagDimensions) {FLAG_NUMERIC_FLOAT, precision, scale};
			}
			if (precision <= 23 && scale <= 7)
				set_type_bounds(parser, bounds, GQL_BOUND_FLOAT32, 0, 32);
			expect_token(parser, ')');
		}
		else if (is_char || is_varchar)
		{
			int64		len;

			if (is_varchar)
				flag_feature(parser, "GV31", start);
			next_token(parser);
			len = parse_unsigned_integer(parser, "expected a GQL character string length",
										 PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
										 "GQL character string length out of range");
			if (len < 1)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL character string length must be at least 1");
			set_character_bounds(parser, bounds, is_char ? len : 0, len, unmapped);
			expect_token(parser, ')');
		}
		else if (is_string)
		{
			int64		first_len;

			next_token(parser);
			first_len = parse_unsigned_integer(parser, "expected a GQL string length bound",
											   PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
											   "GQL string length bound out of range");
			if (parser->token == ',')
			{
				int64		max_len;

				flag_feature(parser, "GV30", start);
				flag_feature(parser, "GV31", start);
				next_token(parser);
				max_len = parse_unsigned_integer(parser, "expected a GQL string maximum length",
												 PG_INT64_MAX, ERRCODE_SYNTAX_ERROR,
												 "GQL string maximum length out of range");
				if (max_len < 1 || first_len > max_len)
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid GQL string length bounds");
				set_character_bounds(parser, bounds, first_len, max_len, unmapped);
			}
			else
			{
				if (first_len < 1)
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL string maximum length must be at least 1");
				set_character_bounds(parser, bounds, 0, first_len, unmapped);
				flag_feature(parser, "GV31", start);
			}
			expect_token(parser, ')');
		}
	}

check_not_null:
	if (not_null != NULL && keyword(parser, "NOT"))
	{
		GqlParser	look = *parser;

		next_token(&look);
		if (keyword(&look, "NULL"))
		{
			if (mask == GQL_TYPED_NULL)
			{
				flag_feature(parser, "GV70", start);
				flag_feature(parser, "GV72", start);
				mask = 0;
			}
			else
				flag_feature(parser, "GV90", parser->start);
			*parser = look;
			next_token(parser);
			*not_null = true;
		}
		else if (look.text != NULL)
			pfree(look.text);
	}
check_list_suffix:
	while (parser->token == TOKEN_IDENTIFIER &&
		   (keyword(parser, "LIST") || keyword(parser, "ARRAY")))
	{
		GqlTypeTest *element = palloc0(sizeof(GqlTypeTest));

		flag_feature(parser, "GV50", parser->start);
		next_token(parser);
		element->mask = mask;
		if (shape != NULL)
		{
			element->mask = 0;
			element->limits = list_make1(shape);
		}
		else if (limits != NULL && parser->flags == NULL)
			add_scalar_limit(parser, &element->limits, type, bounds, &element->mask);
		if (bounds != NULL)
			*bounds = (GqlTypeBounds) {0};
		if (not_null != NULL)
		{
			element->not_null = *not_null;
			*not_null = false;
		}
		shape = palloc0(sizeof(GqlTypedLimit));
		shape->type = ANYARRAYOID;
		shape->element = element;
		shape->max_items = parse_list_max_length(parser);
		mask = GQL_TYPED_LIST;
		type = JSONBOID;
		if (not_null != NULL && keyword(parser, "NOT"))
		{
			GqlParser	look = *parser;

			next_token(&look);
			if (keyword(&look, "NULL"))
			{
				flag_feature(parser, "GV90", parser->start);
				*parser = look;
				next_token(parser);
				*not_null = true;
			}
			else if (look.text != NULL)
				pfree(look.text);
		}
	}
	if (limits != NULL && parser->flags == NULL)
	{
		if (shape != NULL)
		{
			*limits = lappend(*limits, shape);
			mask = 0;
		}
		else
			add_scalar_limit(parser, limits, type, bounds, &mask);
	}
	if (typed_mask != NULL)
		*typed_mask = mask;
	return type;
}

/* Parse into a descriptor before specializing membership tests. Carrier
 * OIDs are not type identities (UINT8 and INT32 can both use int4). */
static GqlValueType *
predicate_type(uint32 mask, List *limits, bool not_null)
{
	List	   *members = NIL;
	ListCell   *lc;

	check_stack_depth();
	if (mask == GQL_TYPED_ANY)
		return gql_value_type(GQL_TYPED_ANY, !not_null);
	for (uint32 bit = 1; bit <= GQL_TYPED_YEAR_MONTH; bit <<= 1)
		if (mask & bit)
			members = lappend(members, gql_value_type(bit, !not_null));
	foreach(lc, limits)
	{
		const GqlTypedLimit *member = lfirst(lc);
		GqlValueType *type;

		if (member->reference)
			type = gql_type_variant(member->reference, !not_null);
		else if (member->type == ANYARRAYOID)
		{
			const GqlTypeTest *el = member->element;

			type = gql_list_type(el ? predicate_type(el->mask, el->limits, el->not_null) : NULL,
								 member->max_items ? member->max_items : -1, false, !not_null);
		}
		else if (member->type == RECORDOID)
		{
			List	   *fields = NIL;
			ListCell   *fc;

			foreach(fc, member->fields)
			{
				const GqlTypeTest *field = lfirst(fc);

				fields = lappend(fields, gql_type_field(field->name,
					predicate_type(field->mask, field->limits, field->not_null)));
			}
			type = gql_record_type(fields, !member->table && !not_null);
			if (member->table)
				type = gql_binding_table_type(type, !not_null);
		}
		else if (member->bounds.kind == GQL_BOUND_LENGTH)
		{
			type = gql_value_type(member->type == BYTEAOID ? GQL_TYPED_BYTES : GQL_TYPED_STRING, !not_null);
			type->bounds = member->bounds;
		}
		else
			type = gql_numeric_type(member->type, member->bounds, -1, !not_null);
		members = lappend(members, type);
	}
	return gql_union_type(members);
}

/* Unbounded families can be checked using one bit test. All other
 * candidates retain the precedence order and recursive descriptors. */
GqlTypeTest *
gql_compile_type_test(GqlValueType *type)
{
	GqlTypeTest *test = palloc0_object(GqlTypeTest);
	List	   *members = type->family == GQL_TYPED_ANY && !type->open ? type->members : list_make1(type);
	ListCell   *lc;

	check_stack_depth();
	test->not_null = !type->nullable;
	foreach(lc, members)
	{
		GqlValueType *t = lfirst(lc);
		bool		constrained = !t->open && gql_type_base(t->family)->object_base != NULL;
		GqlTypeBounds bounds = t->bounds;
		GqlTypedLimit *member;

		/* An inferred exact type can constrain the fractional digits
		 * even without written bounds. At the carrier limit the family
		 * check already admits exactly the representable values. */
		if (t->family == GQL_TYPED_DEC && bounds.kind == GQL_BOUND_NONE &&
			t->scale >= 0 && t->scale < GQL_MAX_EXACT_SCALE)
			bounds = (GqlTypeBounds) {GQL_BOUND_DECIMAL, t->scale,
				GQL_MAX_EXACT_INTEGER_DIGITS + t->scale};
		if (!constrained && bounds.kind == GQL_BOUND_NONE &&
			!(t->family == GQL_TYPED_LIST && (t->element || t->max_items >= 0)) &&
			!(t->family == GQL_TYPED_RECORD && !t->open))
		{
			if (t->family != GQL_TYPED_NULL || t->nullable)
				test->mask |= t->family;
			continue;
		}
		member = palloc0_object(GqlTypedLimit);
		member->bounds = bounds;
		if (constrained)
		{
			member->reference = t;
			if (t->family == GQL_TYPED_TABLE)
				member->element = gql_compile_type_test(t->element);
		}
		else if (t->family == GQL_TYPED_LIST)
		{
			member->type = ANYARRAYOID;
			member->max_items = Max(t->max_items, 0);
			if (t->element)
				member->element = gql_compile_type_test(t->element);
		}
		else if (t->family == GQL_TYPED_RECORD)
		{
			ListCell   *fc;

			member->type = RECORDOID;
			foreach(fc, t->fields)
			{
				GqlTypeField *field = lfirst(fc);
				GqlTypeTest *child = gql_compile_type_test(field->type);

				child->name = field->name;
				member->fields = lappend(member->fields, child);
			}
		}
		else
			member->type = t->family == GQL_TYPED_STRING ? TEXTOID :
				t->family == GQL_TYPED_BYTES ? BYTEAOID : t->family == GQL_TYPED_FLOAT ? FLOAT8OID : NUMERICOID;
		test->limits = lappend(test->limits, member);
	}
	return test;
}

static Oid
parse_bounded_type(GqlParser *parser, GqlTypeBounds *bounds, List **limits,
				   uint32 *typed_mask, bool *not_null,
				   bool nested_record, const char *unsupported, GqlFlagDimensions *unmapped)
{
	const char *start = parser->start;
	uint32		mask = 0;
	bool		nn = false;
	Oid			type = parse_single_value_type(parser, bounds, limits, &mask,
											   not_null != NULL ? &nn : NULL,
											   nested_record, unsupported, unmapped);

	while (parser->token == '|')
	{
		uint32		rhs_mask = 0;
		bool		rhs_nn = false;
		GqlTypeBounds rhs = {0};

		flag_feature(parser, "GV65", start);
		flag_feature(parser, "GV67", start);
		next_token(parser);
		(void) parse_single_value_type(parser, &rhs, limits, &rhs_mask,
									   not_null != NULL ? &rhs_nn : NULL,
									   nested_record, unsupported, NULL);
		if (parser->flags == NULL && limits == NULL && bounds != NULL &&
			(bounds->kind != GQL_BOUND_NONE || rhs.kind != GQL_BOUND_NONE))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "bounded types in GQL unions are not implemented");
		mask |= rhs_mask;
		if (nn != rhs_nn)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL union members must have the same nullability");
		type = JSONBOID;
	}
	if (typed_mask != NULL)
		*typed_mask = mask;
	if (not_null != NULL)
		*not_null = nn;
	return type;
}

static GqlTypeTest *
parse_nested_type_test(GqlParser *parser, bool nested_record, const char *unsupported)
{
	GqlTypeTest *test = palloc0(sizeof(GqlTypeTest));
	GqlTypeBounds bounds = {0};

	check_stack_depth();
	(void) parse_bounded_type(parser, &bounds, &test->limits, &test->mask, &test->not_null,
							  nested_record, unsupported, NULL);
	return test;
}

#define GQL_CAST_TYPES "GQL property CAST supports BOOLEAN, INTEGER, BIGINT, DECIMAL, FLOAT and STRING types"

static void
parse_declared_label(GqlParser *parser, List **names)
{
	if (list_length(*names) == GQL_MAX_NODE_LABELS)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL label terms");
	*names = lappend(*names, identifier(parser));
}

static GqlLabelExpr *
make_label_expr(GqlLabelKind kind, GqlLabelExpr *left, GqlLabelExpr *right)
{
	GqlLabelExpr *expr = palloc0(sizeof(GqlLabelExpr));

	expr->kind = kind;
	expr->left = left;
	expr->right = right;
	expr->height = 1 + Max(left ? left->height : 0, right ? right->height : 0);
	return expr;
}

void
gql_label_walk_begin(GqlLabelWalk *walk, GqlLabelExpr *expr)
{
	Assert(expr != NULL);
	walk->depth = 1;
	walk->frames = expr->height > lengthof(walk->local) ?
		palloc_array(GqlLabelWalkFrame, expr->height) : walk->local;
	walk->frames[0] = (GqlLabelWalkFrame) {.expr = expr};
}

/* Postorder keeps both the source order of label names and the evaluation order. */
GqlLabelExpr *
gql_label_walk_next(GqlLabelWalk *walk)
{
	CHECK_FOR_INTERRUPTS();
	while (walk->depth > 0)
	{
		GqlLabelWalkFrame *frame = &walk->frames[walk->depth - 1];
		GqlLabelExpr *expr = frame->expr;
		GqlLabelExpr *child;

		switch (frame->next_child++)
		{
			case 0:
				child = expr->left;
				break;
			case 1:
				child = expr->right;
				break;
			default:
				walk->depth--;
				return expr;
		}
		if (child != NULL)
			walk->frames[walk->depth++] = (GqlLabelWalkFrame) {.expr = child};
	}
	return NULL;
}

void
gql_label_walk_end(GqlLabelWalk *walk)
{
	if (walk->frames != walk->local)
		pfree(walk->frames);
}

static GqlLabelExpr *
parse_label_leaf(GqlParser *parser, List **names)
{
	GqlLabelExpr *expr;

	if (parser->token == '%')
	{
		flag_feature(parser, "G074", parser->start);
		next_token(parser);
		return make_label_expr(GQL_LABEL_WILDCARD, NULL, NULL);
	}
	expr = make_label_expr(GQL_LABEL_NAME, NULL, NULL);
	*names = lappend(*names, identifier(parser));
	expr->index = list_length(*names);
	return expr;
}

static GqlLabelExpr *parse_label_chain(GqlParser *parser, List **names, int depth, GqlLabelKind kind);

static GqlLabelExpr *
parse_label_atom(GqlParser *parser, List **names, int depth)
{
	GqlLabelExpr *expr;

	if (depth > GQL_QUERY_MAX_FILTER_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL label expression nesting exceeds 32 levels");
	if (parser->token == '!')
	{
		next_token(parser);
		if (parser->token == '!')
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"nested GQL label negation must be parenthesized");
		return make_label_expr(GQL_LABEL_NOT, parse_label_atom(parser, names, depth + 1), NULL);
	}
	if (parser->token == '(')
	{
		next_token(parser);
		expr = parse_label_chain(parser, names, depth + 1, GQL_LABEL_OR);
		expect_token(parser, ')');
		return expr;
	}
	if (parser->nlabel_terms++ == GQL_MAX_NODE_LABELS)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL label terms");
	return parse_label_leaf(parser, names);
}

static GqlLabelExpr *
parse_label_chain(GqlParser *parser, List **names, int depth, GqlLabelKind kind)
{
	bool		and_chain = kind == GQL_LABEL_AND;
	int			connective = and_chain ? '&' : '|';
	GqlLabelExpr *expr = and_chain ? parse_label_atom(parser, names, depth) :
		parse_label_chain(parser, names, depth, GQL_LABEL_AND);

	while (parser->token == connective)
	{
		GqlLabelExpr *term;

		next_token(parser);
		term = and_chain ? parse_label_atom(parser, names, depth) :
			parse_label_chain(parser, names, depth, GQL_LABEL_AND);
		expr = make_label_expr(kind, expr, term);
	}
	return expr;
}

static GqlLabelExpr *
balance_labels(GqlLabelKind kind, GqlLabelExpr *const *terms, int first, int end)
{
	int			mid = first + (end - first) / 2;

	Assert(first < end);
	if (end - first == 1)
		return terms[first];
	return make_label_expr(kind, balance_labels(kind, terms, first, mid),
						  balance_labels(kind, terms, mid, end));
}

typedef struct GqlLabelGroup
{
	int			start;
	int			and_start;
	bool		negate;
} GqlLabelGroup;

static GqlLabelExpr *
parse_wide_label_expr(GqlParser *parser, List **names)
{
	GqlLabelGroup local_groups[16] = {{0}};
	GqlLabelGroup *groups = local_groups;
	GqlLabelExpr *local_terms[16];
	GqlLabelExpr **terms = local_terms;
	int			group_capacity = lengthof(local_groups);
	int			term_capacity = lengthof(local_terms);
	int			depth = 0;
	int			count = 0;
	GqlLabelExpr *atom;

	for (;;)
	{
		bool		negate = parser->token == '!';

		if (negate)
		{
			next_token(parser);
			if (parser->token == '!')
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"nested GQL label negation must be parenthesized");
		}
		if (parser->token == '(')
		{
			if (++depth == group_capacity)
			{
				group_capacity *= 2;
				if (groups == local_groups)
				{
					groups = palloc_array(GqlLabelGroup, group_capacity);
					memcpy(groups, local_groups, sizeof(local_groups));
				}
				else
					groups = repalloc_array(groups, GqlLabelGroup, group_capacity);
			}
			groups[depth] = (GqlLabelGroup) {.start = count, .and_start = count, .negate = negate};
			next_token(parser);
			continue;
		}
		atom = parse_label_leaf(parser, names);
		for (;;)
		{
			GqlLabelGroup *group = &groups[depth];
			int			and_start = group->and_start;

			if (negate)
				atom = make_label_expr(GQL_LABEL_NOT, atom, NULL);
			if (count == term_capacity)
			{
				term_capacity *= 2;
				if (terms == local_terms)
				{
					terms = palloc_array(GqlLabelExpr *, term_capacity);
					memcpy(terms, local_terms, sizeof(local_terms));
				}
				else
					terms = repalloc_array(terms, GqlLabelExpr *, term_capacity);
			}
			terms[count++] = atom;
			if (parser->token == '&')
				break;

			/* Reduce AND before OR. Each group's pending terms share one stack. */
			terms[and_start] = balance_labels(GQL_LABEL_AND, terms, and_start, count);
			count = and_start + 1;
			if (parser->token == '|')
			{
				group->and_start = count;
				break;
			}
			atom = balance_labels(GQL_LABEL_OR, terms, group->start, count);
			if (depth == 0)
			{
				if (groups != local_groups)
					pfree(groups);
				if (terms != local_terms)
					pfree(terms);
				return atom;
			}
			expect_token(parser, ')');
			negate = group->negate;
			count = group->start;
			depth--;
		}
		next_token(parser);
	}
}

static bool
only_label_conjunction(GqlLabelExpr *expr, bool node)
{
	GqlLabelWalk walk;

	if (expr->kind == GQL_LABEL_NAME)
		return true;
	if (!node || expr->kind != GQL_LABEL_AND)
		return false;
	gql_label_walk_begin(&walk, expr);
	while ((expr = gql_label_walk_next(&walk)) != NULL)
		if (expr->kind != GQL_LABEL_NAME && expr->kind != GQL_LABEL_AND)
			break;
	gql_label_walk_end(&walk);
	return expr == NULL;
}

static GqlLabelFilter
parse_label_filter(GqlParser *parser)
{
	GqlLabelFilter labels = {0};

	parser->nlabel_terms = 0;
	labels.expr = parser->request_syntax || parser->flags != NULL ?
		parse_wide_label_expr(parser, &labels.names) :
		parse_label_chain(parser, &labels.names, 0, GQL_LABEL_OR);
	if (labels.expr->kind == GQL_LABEL_NAME)
		labels.expr = NULL;
	return labels;
}

static GqlLabelFilter
parse_labels(GqlParser *parser, bool node, bool match)
{
	GqlLabelFilter labels = {0};

	if (parser->token != ':' && !keyword(parser, "IS"))
		return labels;
	next_token(parser);
	if (match)
	{
		const char *start = parser->start;

		labels = parse_label_filter(parser);
		/* Preserve the single indexable containment test for a node conjunction. */
		if (labels.expr != NULL && only_label_conjunction(labels.expr, node))
			labels.expr = NULL;
		if (parser->request_syntax)
		{
			labels.source_start = start;
			labels.source_bytes = parser->start - start;
		}
		return labels;
	}
	parse_declared_label(parser, &labels.names);
	while (node && parser->token == '&')
	{
		next_token(parser);
		parse_declared_label(parser, &labels.names);
	}
	for (int i = 1; i < list_length(labels.names); i++)
		for (int j = 0; j < i; j++)
			if (strcmp(list_nth(labels.names, i), list_nth(labels.names, j)) == 0)
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT, "duplicate GQL node label");
	return labels;
}

static const GqlLetBinding *find_let_binding(const GqlParser *parser, const char *name);

static char *
parse_element_name(GqlParser *parser, bool match, GqlNameSpan *span)
{
	char	   *name;

	if (!name_token(parser) || (match && (keyword(parser, "WHERE") || keyword(parser, "IS"))))
		return NULL;
	name = variable_identifier(parser, span);
	if (match && parser->let_bindings != NIL)
	{
		const GqlLetBinding *binding = find_let_binding(parser, name);

		/* §16.3 GR6(c-d). The local candidate shadows the incoming
		 * field during predicate evaluation, before the natural join. */
		if (binding != NULL && binding->owner != NULL)
			parser->pattern_let_names = lappend(parser->pattern_let_names, name);
	}
	return name;
}

static GqlNodePattern
node_prefix(GqlParser *parser, bool match)
{
	GqlNodePattern node = {0};

	expect_token(parser, '(');
	node.name = parse_element_name(parser, match, &node.name_span);
	node.labels = parse_labels(parser, true, match);
	return node;
}

static GqlPredicate *parse_predicate(GqlParser *parser, int depth, bool clause_where);
static GqlPredicate *parse_element_condition(GqlParser *parser, char *name, uint32 family);

static GqlNodePattern
node_pattern(GqlParser *parser)
{
	GqlNodePattern node;

	node = node_prefix(parser, true);
	node.predicate = parse_element_condition(parser, node.name, GQL_TYPED_NODE);
	expect_token(parser, ')');
	return node;
}

static void
edge_filler(GqlParser *parser, GqlEdgePattern *edge, bool match)
{
	edge->name = parse_element_name(parser, match, &edge->name_span);
	edge->labels = parse_labels(parser, false, match);
}

static void
edge_suffix(GqlParser *parser, GqlEdgePattern *edge)
{
	bool		incoming = edge->direction == GQL_EDGE_INCOMING;
	int			directed = incoming ? TOKEN_BRACKET_MINUS : TOKEN_BRACKET_RIGHT_ARROW;
	int			either = incoming ? TOKEN_BRACKET_RIGHT_ARROW : TOKEN_BRACKET_MINUS;

	if (parser->token == either)
		edge->direction = GQL_EDGE_EITHER;
	else if (parser->token != directed)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a closing GQL edge delimiter");
	next_token(parser);
}

static int expression_position(const GqlParser *parser);

static bool
known_scalar_call(const char *name)
{
	/* Standard call forms not dispatched directly by expression(). */
	static const char *const calls[] = {
		"ABS", "ACOS", "ALL_DIFFERENT", "ASIN", "ATAN", "BTRIM", "BYTE_LENGTH",
		"CARDINALITY", "CEIL", "CEILING", "CHARACTER_LENGTH", "CHAR_LENGTH",
		"COALESCE", "COLLECT_LIST", "COS", "COSH", "COT", "DATE", "DEGREES",
		"DURATION", "DURATION_BETWEEN", "EXISTS", "EXP", "FLOOR", "LEFT", "LN",
		"LOCAL_DATETIME", "LOCAL_TIME", "LOG", "LOG10", "LOWER", "LTRIM", "MOD",
		"NORMALIZE", "NULLIF", "OCTET_LENGTH", "PERCENTILE_CONT", "PERCENTILE_DISC",
		"POWER", "PROPERTY_EXISTS", "RADIANS", "RIGHT", "RTRIM", "SAME", "SIN",
		"SINH", "SIZE", "SQRT", "STDDEV_POP", "STDDEV_SAMP", "TAN", "TANH",
		"TRIM", "UPPER", "ZONED_DATETIME", "ZONED_TIME",
	};

	for (GqlAggregate aggregate = GQL_AGG_COUNT; aggregate <= GQL_AGG_PERCENTILE_DISC; aggregate++)
		if (pg_strcasecmp(name, gql_aggregate_name(aggregate)) == 0)
			return true;
	for (int i = 0; i < lengthof(calls); i++)
		if (pg_strcasecmp(name, calls[i]) == 0)
			return true;
	return false;
}

static GqlExpr *
expression(GqlParser *parser)
{
	/*
	 * Parse a primary GQL graph element or path reference expression,
	 * including built-in element functions (ELEMENT_ID, GRAPH_ID, LABELS,
	 * PROPERTIES, LENGTH, ELEMENTS, EDGES), variable references, and
	 * property dereferences.
	 */
	GqlExpr    *expr = palloc0(sizeof(GqlExpr));
	bool		function = regular_function_token(parser);
	const char *start = parser->start;
	char	   *name;

	expr->position = expression_position(parser);
	if (function)
	{
		name = parser->text;
		next_token(parser);
	}
	else
		name = variable_identifier(parser, &expr->variable_span);
	if (function && pg_strcasecmp(name, "CAST") == 0)
	{
		flag_feature(parser, "GA05", start);
		next_token(parser);
		expr->kind = GQL_EXPR_PROPERTY;
		if (parser->flags != NULL)
			expr->variable_position = expression_position(parser);
		expr->variable = variable_identifier(parser, &expr->variable_span);
		expect_token(parser, '.');
		expr->property = identifier(parser);
		expect_keyword(parser, "AS");
		{
			GqlTypeBounds bounds = {0};

			expr->type = parse_bounded_type(parser, &bounds, NULL, NULL, NULL, false, GQL_CAST_TYPES, NULL);
			if (bounds.kind != GQL_BOUND_NONE)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "bounded CAST requires a scalar expression");
		}
		expect_token(parser, ')');
	}
	else if (function)
	{
		if (pg_strcasecmp(name, "GRAPH_ID") == 0)
			expr->kind = GQL_EXPR_GRAPH_ID;
		else if (pg_strcasecmp(name, "ELEMENT_ID") == 0)
			expr->kind = GQL_EXPR_ELEMENT_ID;
		else if (pg_strcasecmp(name, "LABEL") == 0)
			expr->kind = GQL_EXPR_LABEL;
		else if (pg_strcasecmp(name, "LABELS") == 0)
			expr->kind = GQL_EXPR_LABELS;
		else if (pg_strcasecmp(name, "PATH_LENGTH") == 0)
			expr->kind = GQL_EXPR_PATH_LENGTH;
		else if (pg_strcasecmp(name, "ELEMENTS") == 0)
			expr->kind = GQL_EXPR_PATH_ELEMENTS;
		else if (pg_strcasecmp(name, "NODES") == 0)
			expr->kind = GQL_EXPR_PATH_NODES;
		else if (pg_strcasecmp(name, "EDGES") == 0)
			expr->kind = GQL_EXPR_PATH_EDGES;
		else if (pg_strcasecmp(name, "GROUP_ELEMENTS") == 0)
			expr->kind = GQL_EXPR_GROUP_ELEMENTS;
		else if (pg_strcasecmp(name, "GROUP_PATHS") == 0)
			expr->kind = GQL_EXPR_GROUP_PATHS;
		else if (pg_strcasecmp(name, "NODE_IDS") == 0)
			expr->kind = GQL_EXPR_NODE_IDS;
		else if (pg_strcasecmp(name, "EDGE_IDS") == 0)
			expr->kind = GQL_EXPR_EDGE_IDS;
		else if (parser->request_syntax && !known_scalar_call(name))
		{
			GqlParser location = *parser;

			location.start = start;
			parse_error(&location, ERRCODE_SYNTAX_ERROR, "unknown GQL scalar function");
		}
		else
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "unsupported GQL function");
		switch (expr->kind)
		{
			case GQL_EXPR_GRAPH_ID:
				flag_feature(parser, "PGGQL_GRAPH_ID", start);
				break;
			case GQL_EXPR_ELEMENT_ID:
				flag_feature(parser, "G100", start);
				break;
			case GQL_EXPR_PATH_LENGTH:
			case GQL_EXPR_PATH_ELEMENTS:
				flag_feature(parser, "GF04", start);
				if (expr->kind == GQL_EXPR_PATH_ELEMENTS)
					flag_feature(parser, "GV50", start);
				break;
			case GQL_EXPR_LABEL:
			case GQL_EXPR_LABELS:
				flag_feature(parser, "PGGQL_ELEMENT_LABELS", start);
				break;
			case GQL_EXPR_PATH_NODES:
			case GQL_EXPR_PATH_EDGES:
			case GQL_EXPR_NODE_IDS:
			case GQL_EXPR_EDGE_IDS:
				flag_feature(parser, "PGGQL_PATH_ACCESSORS", start);
				break;
			case GQL_EXPR_GROUP_ELEMENTS:
			case GQL_EXPR_GROUP_PATHS:
				flag_feature(parser, "PGGQL_GROUP_ACCESSORS", start);
				break;
			default:
				break;
		}
		next_token(parser);
		if (parser->flags != NULL)
			expr->variable_position = expression_position(parser);
		expr->variable = variable_identifier(parser, &expr->variable_span);
		expect_token(parser, ')');
	}
	else if (parser->token == '.')
	{
		next_token(parser);
		if (parser->for_table_var != NULL && strcmp(name, parser->for_table_var) == 0)
		{
			expr->kind = GQL_EXPR_VARIABLE;
			record_name_span(parser, &expr->variable_span);
			expr->variable = identifier(parser);
		}
		else
		{
			expr->kind = GQL_EXPR_PROPERTY;
			expr->variable = name;
			/* A value-expression wrapper preserves a written property lookup. */
			expr->direct_property_source = parser->flags != NULL;
			record_name_span(parser, &expr->property_span);
			expr->property = identifier(parser);
		}
	}
	else
	{
		expr->kind = GQL_EXPR_VARIABLE;
		expr->variable = name;
	}
	return expr;
}

static GqlComparison
comparison(GqlParser *parser)
{
	GqlComparison op;

	switch (parser->token)
	{
		case '=':
			op = GQL_COMPARE_EQ;
			break;
		case TOKEN_NOT_EQUAL:
			op = GQL_COMPARE_NE;
			break;
		case TOKEN_LEFT_ARROW:
			/* In a comparison, leave the minus for the right operand. */
			parser->cursor = parser->start + 1;
			pg_fallthrough;
		case '<':
			op = GQL_COMPARE_LT;
			break;
		case TOKEN_LESS_EQUAL:
			op = GQL_COMPARE_LE;
			break;
		case '>':
			op = GQL_COMPARE_GT;
			break;
		case TOKEN_GREATER_EQUAL:
			op = GQL_COMPARE_GE;
			break;
		default:
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"expected a supported GQL comparison operator");
			pg_unreachable();
	}
	next_token(parser);
	return op;
}

/* §§4.7.3(4e), 21.2 SR 18 and 20. An unrepresentable literal
 * violates a syntax rule. A string converted at runtime is data. */
static pg_noreturn void
numeric_literal_range_error(GqlParser *parser, const char *message)
{
	if (parser->request_syntax && !parser->flags && !parser->numeric_cast)
		parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION, message);
	parse_error(parser, ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE, message);
}

static GqlValue
numeric_literal(GqlParser *parser, bool negative)
{
	GqlValue	result = {0};
	JsonbValue	scalar;

	if (parser->token == TOKEN_APPROX_NUMBER)
	{
		size_t		len = strlen(parser->text);
		char		suffix = len > 0 ? parser->text[len - 1] : '\0';
		bool		has_exp = strchr(parser->text, 'e') != NULL || strchr(parser->text, 'E') != NULL;
		char	   *number = decimal_spelling(parser->text, negative);

		if (parser->flags != NULL &&
			(suffix == 'f' || suffix == 'F' || suffix == 'd' || suffix == 'D'))
		{
			flag_feature(parser, has_exp ? "GL08" : "GL07", parser->start);
			flag_feature(parser, (suffix == 'f' || suffix == 'F') ? "GL09" : "GL10", parser->start);
		}
		result.approximate = true;
		if (parser->request_syntax || parser->flags != NULL)
		{
			char	   *end;

			/* GQL literal rounding can yield signed zero, which float8 input rejects. */
			errno = 0;
			result.float_value = strtod(number, &end);
			if (end == number || *end != '\0' || (errno != 0 && errno != ERANGE))
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid GQL FLOAT literal");
		}
		else
		{
			ErrorSaveContext escontext = {.type = T_ErrorSaveContext};

			result.float_value = float8in_internal(number, NULL, "double precision", number,
												  (Node *) &escontext);
			if (escontext.error_occurred)
				numeric_literal_range_error(parser, "GQL FLOAT literal is out of range");
		}
		if (!isfinite(result.float_value) ||
			gql_float_literal_exceeds_max(number, result.float_value))
			numeric_literal_range_error(parser, "GQL FLOAT literal is out of range");
		pfree(number);
	}
	else if (parser->token == TOKEN_NUMBER || parser->token == TOKEN_EXTENDED_INTEGER)
	{
		int			base = integer_base(parser->text);
		size_t		len = strlen(parser->text);
		char		suffix = (base == 10 && len > 0) ? parser->text[len - 1] : '\0';
		bool		has_m = suffix == 'm' || suffix == 'M';
		bool		has_exp = has_m && (strchr(parser->text, 'e') != NULL || strchr(parser->text, 'E') != NULL);
		ErrorSaveContext escontext = {.type = T_ErrorSaveContext, .details_wanted = true};
		MemoryContext previous;
		char	   *number;
		Datum		parsed;
		bool		ok;
		Jsonb	   *literal;

		result.decimal_integer_literal = base == 10 && !has_m && strchr(parser->text, '.') == NULL;
		if (parser->flags != NULL)
		{
			switch (base)
			{
				case 16:
					flag_feature(parser, "GL01", parser->start);
					break;
				case 8:
					flag_feature(parser, "GL02", parser->start);
					break;
				case 2:
					flag_feature(parser, "GL03", parser->start);
					break;
				default:
					if (has_exp)
						flag_feature(parser, "GL06", parser->start);
					else if (has_m)
						flag_feature(parser, "GL05", parser->start);
					else if (!result.decimal_integer_literal)
						flag_feature(parser, "GL04", parser->start);
					break;
			}
		}
		if (parser->numeric_scratch == NULL)
			parser->numeric_scratch = AllocSetContextCreate(CurrentMemoryContext, "GQL numeric literals",
														  ALLOCSET_SMALL_SIZES);
		previous = MemoryContextSwitchTo(parser->numeric_scratch);
		number = decimal_spelling(parser->text, negative);
		ok = DirectInputFunctionCallSafe(numeric_in, number, InvalidOid, -1,
										parser->request_syntax ? (Node *) &escontext : NULL, &parsed);
		if (!ok)
		{
			ErrorData  *error = escontext.error_data;

			MemoryContextSwitchTo(previous);
			if (error == NULL)
				elog(ERROR, "GQL numeric input failed without error details");
			if (error->sqlerrcode == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)
				numeric_literal_range_error(parser, "GQL exact numeric literal is out of range");
			if (parser->numeric_cast)
				numeric_cast_error(error->sqlerrcode);
			ReThrowError(error);
		}
		scalar.type = jbvNumeric;
		scalar.val.numeric = DatumGetNumeric(parsed);
		literal = JsonbValueToJsonb(&scalar);
		MemoryContextSwitchTo(previous);
		/* Keep only the finished datum, not the numeric and JSONB construction buffers. */
		result.literal = DatumGetJsonbPCopy(JsonbPGetDatum(literal));
		MemoryContextReset(parser->numeric_scratch);
	}
	return result;
}

GqlValue
gql_cast_numeric_literal(const char *bytes, int length, bool signed_literal)
{
	GqlParser	parser = {.request_syntax = true, .numeric_cast = true};
	GqlValue	result;
	bool		utf8 = GetDatabaseEncoding() == PG_UTF8;
	bool		negative;
	char	   *literal;
	const char *number;

	/* IV023 selects U+0020 as truncating whitespace. Only the numeric
	 * token is parsed by this conversion. */
	while (length > 0 && *bytes == ' ')
	{
		bytes++;
		length--;
	}
	while (length > 0 && bytes[length - 1] == ' ')
		length--;
	if (length == 0 || memchr(bytes, '\0', length) != NULL)
		numeric_cast_error(ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST);
	literal = pnstrdup(bytes, length);
	negative = *literal == '-';
	if (!signed_literal && (negative || *literal == '+'))
		numeric_cast_error(ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST);
	number = negative || *literal == '+' ? literal + 1 : literal;
	if (number_digit_width(number, 10, utf8) == 0 &&
		(*number != '.' || number_digit_width(number + 1, 10, utf8) == 0))
		numeric_cast_error(ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST);
	parser.source = literal;
	parser.start = number;
	lex_number(&parser, number);
	if (*parser.cursor != '\0')
		numeric_cast_error(ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST);
	result = numeric_literal(&parser, negative);
	if (parser.numeric_scratch != NULL)
		MemoryContextDelete(parser.numeric_scratch);
	pfree(parser.text);
	pfree(literal);
	return result;
}

static GqlValue
value(GqlParser *parser)
{
	/*
	 * Parse a GQL literal value or named parameter reference, converting
	 * signed numeric, boolean, string, temporal, byte-string, and null
	 * tokens into the internal GqlValue representation used by predicates
	 * and property map constructors.
	 */
	GqlValue	result = {0};
	JsonbValue	scalar;
	bool		negative = parser->token == '-';
	bool		positive = parser->token == '+';

	/* Literal-only callers (TABLE and SESSION SET VALUE) skip the unary
	 * expression parser. Both signs must still require a numeric operand. */
	if (negative || positive)
		next_token(parser);
	if (parser->token == TOKEN_APPROX_NUMBER ||
		parser->token == TOKEN_NUMBER || parser->token == TOKEN_EXTENDED_INTEGER)
		result = numeric_literal(parser, negative);
	else if (negative || positive)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, negative ?
					"expected a numeric GQL literal after minus" :
					"expected a numeric GQL literal after plus");
	else if (parser->token == TOKEN_PARAMETER)
	{
		bool		missing;

		if (parser->bound_parameters != NULL)
		{
			GqlBoundParameter *entry = hash_search(parser->bound_parameters, parser->text,
														 HASH_FIND, NULL);

			missing = entry == NULL;
			if (!missing)
			{
				if (parser->request_syntax && parser->flags == NULL &&
					!gql_resolve_session_binding(parser->text, &entry->value))
					parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
								psprintf("incompatible type for GQL request parameter \"%s\"", parser->text));
				result = entry->value;
				result.bound_parameter = true;
			}
		}
		else
		{
			JsonbValue	found;

			missing = parser->json_parameters != NULL &&
				getKeyJsonValueFromContainer(&parser->json_parameters->root, parser->text,
											 strlen(parser->text), &found) == NULL;
			result.parameter = parser->text;
		}
		if (missing && parser->request_syntax && parser->flags == NULL)
		{
			result.parameter = NULL;
			missing = !gql_session_value(parser->text, &result);
			result.session_parameter = !missing;
		}
		if (missing)
			parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						psprintf("missing GQL parameter \"%s\"", parser->text));
	}
	else if (keyword(parser, "SESSION_USER"))
		result.session_user = parser->flags ? "" : gql_session_user_name(parser->request_syntax);
	else if (string_token(parser))
	{
		int			length = parser->quoted_length;
		bool		framed = memchr(parser->text, '\0', length) != NULL;

		if (framed && GetDatabaseEncoding() != PG_UTF8)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL string literals containing U+0000 require a UTF-8 database");
		if (length > GQL_MAX_STRING_CHARS && (!framed || parser->request_syntax))
		{
			int			chars = framed ? gql_property_string_length(parser->text, length) :
				pg_mbstrlen_with_len(parser->text, length);

			if (chars > GQL_MAX_STRING_CHARS)
				parse_error(parser, ERRCODE_STRING_DATA_RIGHT_TRUNCATION,
							psprintf("GQL string literal exceeds %d characters", GQL_MAX_STRING_CHARS));
		}
		if (framed)
		{
			GqlPropertyScalar string = {.kind = GQL_PROPERTY_STRING,
				.value.string = {.bytes = parser->text, .length = length}};

			result.string_scalar = gql_pack_property_scalar(&string);
		}
		else
		{
			scalar.type = jbvString;
			scalar.val.string.val = parser->text;
			scalar.val.string.len = length;
			result.literal = JsonbValueToJsonb(&scalar);
		}
	}
	else if (parser->token == TOKEN_BYTE_STRING)
	{
		int			nbytes = parser->quoted_length / 2;
		bytea	   *bytes = (bytea *) palloc(VARHDRSZ + nbytes);

		flag_feature(parser, "GV35", parser->start);
		SET_VARSIZE(bytes, VARHDRSZ + nbytes);
		if (nbytes > 0)
			(void) hex_decode(parser->text, parser->quoted_length, VARDATA(bytes));
		result.byte_string = bytes;
		scalar.type = jbvString;
		scalar.val.string.val = parser->text;
		scalar.val.string.len = parser->quoted_length;
		result.literal = JsonbValueToJsonb(&scalar);
	}
	else if (keyword(parser, "TRUE") || keyword(parser, "FALSE"))
	{
		scalar.type = jbvBool;
		scalar.val.boolean = keyword(parser, "TRUE");
		result.literal = JsonbValueToJsonb(&scalar);
	}
	else if (keyword(parser, "UNKNOWN"))
		result.boolean_null = true;
	else if (!keyword(parser, "NULL"))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"expected a GQL scalar literal or named parameter");
	next_token(parser);
	return result;
}

static bool
quoted_label_operand(const GqlParser *parser)
{
	GqlParser	next;
	bool		negated;

	if (parser->token != TOKEN_DOUBLE_QUOTED || pg_strncasecmp(skip_separators(parser), "IS", 2) != 0)
		return false;
	next = *parser;
	next_token(&next);
	return scan_labeled_keyword(&next, &negated);
}

static void
parse_label_predicate(GqlParser *parser, GqlExpr *expr, const char *start, bool negated)
{
	if (expr->kind != GQL_EXPR_VARIABLE)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "a GQL labeled predicate requires an element variable");
	flag_feature(parser, "G111", start);
	expr->kind = GQL_EXPR_LABELED;
	expr->label_negated = negated;
	expr->label_filter = palloc(sizeof(GqlLabelFilter));
	*expr->label_filter = parse_label_filter(parser);
}

static bool
parse_labeled_suffix(GqlParser *parser, GqlExpr *expr)
{
	const char *start = parser->start;
	bool		negated = false;

	if (parser->token == ':')
		next_token(parser);
	else if (keyword(parser, "IS"))
	{
		GqlParser	next = *parser;

		if (!scan_labeled_keyword(&next, &negated))
			return false;
		*parser = next;
		next_token(parser);
	}
	else
		return false;
	parse_label_predicate(parser, expr, start, negated);
	return true;
}

static GqlExpr *
value_expression(GqlParser *parser)
{
	GqlExpr    *expr = expression(parser);

	parse_labeled_suffix(parser, expr);
	return expr;
}

static GqlScalarExpr *make_scalar_expr(GqlParser *parser, GqlScalarKind kind, GqlScalarContext context);
static void flag_comparison_domain(GqlParser *parser, const GqlScalarExpr *a,
								   const GqlScalarExpr *b, GqlScalarContext context, const char *start);
static void lower_object_comparison(GqlParser *parser, GqlScalarExpr *expr, const GqlScalarExpr *lhs,
									GqlScalarContext context, const char *op);
static GqlExpr *parse_where_value(GqlParser *parser, GqlValue *literal, bool clause_where, GqlScalarExpr **operand);
static bool is_mapped_group_expression(const GqlExpr *expr, const List *groups);

static GqlComparison
is_test_suffix(GqlParser *parser, bool allow_truth, bool consume)
{
	GqlParser	next = *parser;
	GqlComparison test = GQL_COMPARE_BOOLEAN;
	bool		negated;

	if (!keyword(&next, "IS"))
		return test;
	next_token(&next);
	negated = keyword(&next, "NOT");
	if (negated)
	{
		pfree(next.text);
		next_token(&next);
	}
	if (keyword(&next, "NULL"))
		test = negated ? GQL_COMPARE_IS_NOT_NULL : GQL_COMPARE_IS_NULL;
	else if (allow_truth && keyword(&next, "TRUE"))
		test = negated ? GQL_COMPARE_IS_NOT_TRUE : GQL_COMPARE_IS_TRUE;
	else if (allow_truth && keyword(&next, "FALSE"))
		test = negated ? GQL_COMPARE_IS_NOT_FALSE : GQL_COMPARE_IS_FALSE;
	else if (allow_truth && keyword(&next, "UNKNOWN"))
		test = negated ? GQL_COMPARE_IS_NOT_UNKNOWN : GQL_COMPARE_IS_UNKNOWN;
	if (consume && test != GQL_COMPARE_BOOLEAN)
	{
		*parser = next;
		next_token(parser);
	}
	if (next.text != NULL)
		pfree(next.text);
	return test;
}

static void
flag_null_test_operand(GqlParser *parser, const GqlScalarExpr *operand, int first_token)
{
	if (parser->flags != NULL && !is_value_expression_primary(operand, first_token) &&
		is_test_suffix(parser, false, false) != GQL_COMPARE_BOOLEAN)
		flag_feature(parser, "PGGQL_NULL_TEST_EXPRESSION", parser->start);
}

static void
flag_comparison_operand(GqlParser *parser, const GqlScalarExpr *operand, const char *start)
{
	if (parser->flags == NULL || operand == NULL)
		return;
	if (operand->nested_value_expression)
		return;
	if (operand->kind == GQL_SCALAR_COMPARE || operand->kind == GQL_SCALAR_IS_TEST ||
		operand->kind == GQL_SCALAR_NORMALIZED || operand->kind == GQL_SCALAR_TYPED_TEST ||
		operand->kind == GQL_SCALAR_NOT ||
		(operand->kind == GQL_SCALAR_REFERENCE &&
		 (operand->reference->kind == GQL_EXPR_EXISTS || operand->reference->kind == GQL_EXPR_LABELED)))
		flag_feature(parser, "PGGQL_COMPARISON_PREDICATE_OPERAND", start);
}

static int
scan_group_wrappers(GqlParser *next, bool wide)
{
	int			pending = 1;
	int			nested = 0;
	int			closed = 0;
	bool		opening = true;

	Assert(next->token == '(');
	for (;;)
	{
		next_token(next);
		if (next->text != NULL)
			pfree(next->text);
		opening &= next->token == '(';
		if (next->token != ')')
			closed = 0;
		if (next->token == '(')
		{
			if (opening)
				pending++;
			else
				nested++;
		}
		else if (next->token == ')')
		{
			if (nested > 0)
				nested--;
			else
			{
				/* Count only the original openers whose closes share this run. */
				closed++;
				if (--pending == 0)
					return closed;
			}
		}
		else if (next->token == TOKEN_END)
		{
			if (wide)
				parse_error(next, ERRCODE_SYNTAX_ERROR, "unterminated GQL parenthesized expression");
			return 0;
		}
		if (!wide && pending + nested > GQL_QUERY_MAX_SCALAR_NESTING)
			return 0;
	}
}

static bool
parenthesized_where_value(const GqlParser *parser, bool wide, int *wrappers)
{
	GqlParser	next = *parser;
	int			closed = scan_group_wrappers(&next, wide);
	bool		operand;

	if (closed == 0)
		return false;
	if (wide)
		*wrappers = closed;
	/* A truth test, unlike a comparison or null test, can wrap a predicate. */
	next_token(&next);
	operand = next.token == '.' || comparison_token(next.token) ||
		(keyword(&next, "IS") && !gql_is_truth_test(is_test_suffix(&next, true, false))) ||
		next.token == '+' || next.token == '-' || next.token == '*' ||
		next.token == '/' || next.token == TOKEN_CONCAT;
	if (next.text != NULL)
		pfree(next.text);
	return operand;
}

static GqlPredicate *
parse_truth_suffix(GqlParser *parser, GqlPredicate *primary)
{
	GqlComparison test = is_test_suffix(parser, true, false);

	if (gql_is_truth_test(test))
	{
		GqlPredicate *predicate = gql_combine_predicates(GQL_PREDICATE_TRUTH_TEST, primary, NULL);

		is_test_suffix(parser, true, true);
		if (gql_is_truth_test(is_test_suffix(parser, true, false)))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "only one truth test is allowed per GQL Boolean factor");
		predicate->data.operands.truth_test = test;
		parser->where_truth_test = true;
		return predicate;
	}
	return primary;
}

static void collect_predicate_parameters(GqlParser *parser, GqlTest *test,
										 GqlScalarExpr *left, GqlScalarExpr *right);
static GqlPredicate *balance_predicates(GqlPredicateKind kind, const List *terms, int first, int end);

static GqlPredicate *
parse_predicate_atom(GqlParser *parser, int depth, bool clause_where)
{
	/*
	 * Parse an atomic search condition term in a WHERE or element pattern
	 * filter, handling parenthesized sub-predicates, EXISTS predicates,
	 * label tests, nullability checks, value type tests, and scalar
	 * relational comparisons.
	 */
	bool		property_access;
	bool		wide = wide_filter_syntax(parser);
	bool		folded_terms = parser->folded_predicate_terms;
	int			write_terms = parser->nwrite_terms;
	int			scalar_terms = parser->nscalar_terms;
	int			wrappers = 1;
	GqlPredicate *predicate;
	GqlTest    *test;
	GqlScalarExpr *left_scalar;
	GqlScalarExpr *right_scalar = NULL;

	if (!wide && depth > GQL_QUERY_MAX_FILTER_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL WHERE nesting exceeds 32 levels");
	check_stack_depth();
	property_access = name_followed_by(parser, '.');
	if (keyword(parser, "NOT") && !property_access)
	{
		consume_logical_not(parser);
		return gql_combine_predicates(GQL_PREDICATE_NOT,
									 parse_predicate_atom(parser, depth + 1, clause_where), NULL);
	}
	if (parser->token == '(' && !parenthesized_where_value(parser, wide, &wrappers))
	{
		for (int i = 0; i < wrappers; i++)
			next_token(parser);
		predicate = parse_predicate(parser, depth + 1, clause_where);
		for (int i = 0; i < wrappers; i++)
			expect_token(parser, ')');
		return parse_truth_suffix(parser, predicate);
	}
	if ((!name_token(parser) &&
		 parser->token != '(' && parser->token != '+' && parser->token != '-' &&
		 !numeric_token(parser) && !string_token(parser) &&
		 parser->token != TOKEN_BYTE_STRING && parser->token != TOKEN_PARAMETER) ||
		(keyword(parser, "RETURN") && !property_access))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL predicate");
	count_filter(parser);
	if (wide)
	{
		parser->nwrite_terms = 0;
		parser->nscalar_terms = 0;
		parser->folded_predicate_terms = false;
	}

	predicate = palloc0(sizeof(GqlPredicate));
	predicate->kind = GQL_PREDICATE_TEST;
	test = &predicate->data.test;
	test->inline_condition = !clause_where;
	test->left = parse_where_value(parser, NULL, clause_where, &left_scalar);
	if (!comparison_token(parser->token) &&
		(!keyword(parser, "IS") || gql_is_truth_test(is_test_suffix(parser, true, false))))
	{
		test->comparison = GQL_COMPARE_BOOLEAN;
		if (test->left->kind == GQL_EXPR_COMPOUND && !test->left->compound->nested_value_expression)
		{
			GqlScalarExpr *compound = test->left->compound;

			if (compound->kind == GQL_SCALAR_COMPARE &&
				compound->left->kind == GQL_SCALAR_REFERENCE &&
				compound->right->kind == GQL_SCALAR_REFERENCE &&
				compound->left->reference->kind == GQL_EXPR_GRAPH_ID)
			{
				test->comparison = compound->comparison;
				test->right_expr = compound->right->reference;
				test->left = compound->left->reference;
				parser->nwrite_terms = write_terms;
				parser->nscalar_terms = scalar_terms;
			}
			else if (compound->kind == GQL_SCALAR_IS_TEST &&
					 compound->comparison == GQL_COMPARE_IS_NOT_NULL &&
					 compound->left->kind == GQL_SCALAR_REFERENCE)
			{
				test->comparison = GQL_COMPARE_IS_NOT_NULL;
				test->left = compound->left->reference;
				parser->nwrite_terms = write_terms;
				parser->nscalar_terms = scalar_terms;
			}
		}
	}
	else if (keyword(parser, "IS"))
	{
		test->comparison = is_test_suffix(parser, false, true);
		if (test->comparison == GQL_COMPARE_BOOLEAN)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a supported GQL IS predicate");
	}
	else
	{
		const char *op = parser->start;
		const char *right_start;

		test->comparison = comparison(parser);
		right_start = parser->start;
		test->right_expr = parse_where_value(parser, &test->right, clause_where, &right_scalar);
		if (left_scalar->object_family != right_scalar->object_family)
		{
			GqlScalarContext context = clause_where ? GQL_SCALAR_WHERE_OPERAND : GQL_SCALAR_INLINE_OPERAND;
			GqlScalarExpr *cmp = make_scalar_expr(parser, GQL_SCALAR_COMPARE, context);
			GqlExpr    *combined = palloc0(sizeof(GqlExpr));

			cmp->left = left_scalar;
			cmp->right = right_scalar;
			cmp->comparison = test->comparison;
			lower_object_comparison(parser, cmp, cmp->left, context, op);
			combined->kind = GQL_EXPR_COMPOUND;
			combined->position = test->left->position;
			combined->compound = cmp;
			test->left = combined;
			test->right_expr = NULL;
			test->right = (GqlValue) {0};
			test->comparison = GQL_COMPARE_BOOLEAN;
		}
		/* §19.3. WHERE keeps operands separate instead of building
		 * a scalar comparison. Use the same static check here. */
		else if (parser->flags)
			flag_comparison_domain(parser, left_scalar, right_scalar, GQL_SCALAR_WHERE_OPERAND, op);
		if (wide && test->right_expr == NULL &&
			test->left->kind == GQL_EXPR_PROPERTY && !OidIsValid(test->left->type))
		{
			test->right.literal_start = right_start;
			test->right.literal_bytes = parser->start - right_start;
		}
		check_comparison_end(parser);
		if (parser->flag_scope.clause != NULL &&
			(test->comparison == GQL_COMPARE_EQ || test->comparison == GQL_COMPARE_NE) &&
			test->left->kind == GQL_EXPR_VARIABLE &&
			test->right_expr != NULL && test->right_expr->kind == GQL_EXPR_VARIABLE)
		{
			GqlPathComparisonFlag *flag = palloc(sizeof(GqlPathComparisonFlag));

			*flag = (GqlPathComparisonFlag) {
				parser->flag_scope.clause, op, test->left->variable, test->right_expr->variable
			};
			parser->flag_path_comparisons = lappend(parser->flag_path_comparisons, flag);
		}
		/* Use the expression's resolved type to bind either side of equality. */
		if ((test->comparison == GQL_COMPARE_EQ || test->comparison == GQL_COMPARE_NE) &&
			test->right_expr != NULL && test->left->kind == GQL_EXPR_COMPOUND &&
			test->left->compound->kind == GQL_SCALAR_LITERAL &&
			test->left->compound->value.parameter != NULL)
		{
			test->right = test->left->compound->value;
			test->left = test->right_expr;
			test->right_expr = NULL;
		}
	}
	if (parser->null_parameters)
		collect_predicate_parameters(parser, test, left_scalar, right_scalar);
	if (wide)
	{
		predicate->scalar_terms = parser->nscalar_terms;
		predicate->folded_terms = parser->folded_predicate_terms;
		parser->nwrite_terms = write_terms;
		parser->nscalar_terms = scalar_terms;
		parser->folded_predicate_terms = folded_terms;
	}
	return parse_truth_suffix(parser, predicate);
}

static GqlPredicate *
balance_predicates(GqlPredicateKind kind, const List *terms, int first, int end)
{
	int			mid = first + (end - first) / 2;

	Assert(first < end);
	if (end - first == 1)
		return list_nth(terms, first);
	return gql_combine_predicates(kind,
								  balance_predicates(kind, terms, first, mid),
								  balance_predicates(kind, terms, mid, end));
}

static GqlPredicate *
finish_predicate_chain(GqlPredicateKind kind, GqlPredicate *predicate, List *rest)
{
	if (rest != NIL)
	{
		/* Preserve source order without a linear-depth tree for a flat chain. */
		List	   *terms = lcons(predicate, rest);

		predicate = balance_predicates(kind, terms, 0, list_length(terms));
		list_free(terms);
	}
	return predicate;
}

static GqlPredicate *
parse_predicate_and(GqlParser *parser, int depth, bool clause_where)
{
	GqlPredicate *predicate = parse_predicate_atom(parser, depth, clause_where);
	List	   *rest = NIL;

	while (keyword(parser, "AND"))
	{
		GqlPredicate *term;

		next_token(parser);
		term = parse_predicate_atom(parser, depth, clause_where);
		if (wide_filter_syntax(parser))
			rest = lappend(rest, term);
		else
			predicate = gql_combine_predicates(GQL_PREDICATE_AND, predicate, term);
	}
	return finish_predicate_chain(GQL_PREDICATE_AND, predicate, rest);
}

static GqlPredicate *
parse_predicate(GqlParser *parser, int depth, bool clause_where)
{
	GqlPredicate *predicate = parse_predicate_and(parser, depth, clause_where);
	List	   *rest = NIL;

	while (keyword(parser, "OR") || keyword(parser, "XOR"))
	{
		bool		is_xor = keyword(parser, "XOR");
		GqlPredicate *term;

		if (is_xor && parser->flags != NULL)
			flag_feature(parser, "GE07", parser->start);
		next_token(parser);
		term = parse_predicate_and(parser, depth, clause_where);
		if (is_xor)
		{
			predicate = finish_predicate_chain(GQL_PREDICATE_OR, predicate, rest);
			rest = NIL;
			predicate = gql_combine_predicates(GQL_PREDICATE_XOR, predicate, term);
		}
		else if (wide_filter_syntax(parser))
			rest = lappend(rest, term);
		else
			predicate = gql_combine_predicates(GQL_PREDICATE_OR, predicate, term);
	}
	return finish_predicate_chain(GQL_PREDICATE_OR, predicate, rest);
}

static bool
unsigned_integer_token(GqlParser *parser)
{
	return parser->token == TOKEN_EXTENDED_INTEGER ||
		(parser->token == TOKEN_NUMBER && parser->text[strspn(parser->text, "0123456789")] == '\0');
}

static int64
parse_unsigned_integer(GqlParser *parser, const char *expected, int64 maximum,
					   int overflow_code, const char *overflow_message)
{
	const char *p;
	int			base;
	int64		value = 0;

	if (!unsigned_integer_token(parser))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, expected);
	base = integer_base(parser->text);
	for (p = parser->text + (base == 10 ? 0 : 2); *p; p++)
	{
		int			d;

		if (*p == '_')
			continue;
		d = integer_digit(*p);
		if (value > (maximum - d) / base)
		{
			if (overflow_message != NULL)
				parse_error(parser, overflow_code, overflow_message);
			value = -1;
			break;
		}
		value = value * base + d;
	}
	switch (base)
	{
		case 16:
			flag_feature(parser, "GL01", parser->start);
			break;
		case 8:
			flag_feature(parser, "GL02", parser->start);
			break;
		case 2:
			flag_feature(parser, "GL03", parser->start);
			break;
	}
	next_token(parser);
	return value;
}

static int
path_bound(GqlParser *parser)
{
	return (int) parse_unsigned_integer(parser, "expected an unsigned integer GQL path bound",
										GQL_QUERY_MAX_HOPS, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
										"GQL path bound exceeds 64 hops");
}

static void
parse_bounds(GqlParser *parser, int *min, int *max)
{
	const char *start = parser->start;

	if (parser->token == '*' || parser->token == '+')
	{
		flag_feature(parser, "G061", start);
		*min = parser->token == '+' ? 1 : 0;
		*max = GQL_UNBOUNDED;
		next_token(parser);
		return;
	}
	expect_token(parser, '{');
	*min = *max = parser->token == ',' ? 0 : path_bound(parser);
	if (parser->token == ',')
	{
		next_token(parser);
		*max = parser->token == '}' ? GQL_UNBOUNDED : path_bound(parser);
	}
	expect_token(parser, '}');
	flag_feature(parser, *max == GQL_UNBOUNDED ? "G061" : "G060", start);
	/* §16.11 SR 3 a. Preserve the zero-hop edge shorthand as an
	 * extension. A zero lower bound alone is standard. */
	if (*max == 0 && *min == 0)
		flag_feature(parser, "PGGQL_ZERO_PATH_UPPER_BOUND", start);
	if (*max != GQL_UNBOUNDED && *min > *max)
		parse_error(parser, ERRCODE_INVALID_PARAMETER_VALUE,
					"GQL minimum path length exceeds the maximum");
}

static void
offset_label_indices(GqlLabelExpr *expr, int offset)
{
	GqlLabelWalk walk;

	if (expr == NULL)
		return;
	gql_label_walk_begin(&walk, expr);
	while ((expr = gql_label_walk_next(&walk)) != NULL)
		if (expr->kind == GQL_LABEL_NAME)
			expr->index += offset;
	gql_label_walk_end(&walk);
}

static GqlLabelExpr *
node_label_conjunction(int first, int end)
{
	int			mid = first + (end - first) / 2;
	GqlLabelExpr *label;

	if (first == end)
		return NULL;
	if (end - first == 1)
	{
		label = make_label_expr(GQL_LABEL_NAME, NULL, NULL);
		label->index = first;
		return label;
	}
	return make_label_expr(GQL_LABEL_AND, node_label_conjunction(first, mid),
						  node_label_conjunction(mid, end));
}

static GqlLabelExpr *
node_label_tree(const GqlLabelFilter *labels, int offset)
{
	if (labels->expr != NULL)
	{
		if (offset != 0)
			offset_label_indices(labels->expr, offset);
		return labels->expr;
	}
	return node_label_conjunction(offset + 1, offset + list_length(labels->names) + 1);
}

static GqlLabelFilter
conjoin_label_filters(GqlLabelFilter lhs, GqlLabelFilter rhs)
{
	GqlLabelFilter out = {0};
	GqlLabelExpr *left;
	GqlLabelExpr *right;

	if (!has_parsed_label_filter(&lhs))
		return rhs;
	if (!has_parsed_label_filter(&rhs))
		return lhs;
	left = node_label_tree(&lhs, 0);
	right = node_label_tree(&rhs, list_length(lhs.names));
	out.expr = make_label_expr(GQL_LABEL_AND, left, right);
	out.names = list_concat(lhs.names, rhs.names);
	return out;
}

static GqlLabelFilter
disjoin_label_filters(GqlLabelFilter lhs, GqlLabelFilter rhs)
{
	GqlLabelFilter out = {0};
	GqlLabelExpr *left;
	GqlLabelExpr *right;

	if (!has_parsed_label_filter(&lhs) || !has_parsed_label_filter(&rhs))
		return out;
	left = node_label_tree(&lhs, 0);
	right = node_label_tree(&rhs, list_length(lhs.names));
	out.expr = make_label_expr(GQL_LABEL_OR, left, right);
	out.names = list_concat(lhs.names, rhs.names);
	return out;
}

static __attribute__((unused)) GqlLabelFilter
negate_label_filter(GqlLabelFilter inner) // lgtm[cpp/unused-static-function]
{
	GqlLabelFilter out = {0};
	GqlLabelExpr *tree = node_label_tree(&inner, 0);

	if (tree == NULL)
		return out;
	out.expr = make_label_expr(GQL_LABEL_NOT, tree, NULL);
	out.names = inner.names;
	return out;
}

static void
make_edge_unmatchable(GqlEdgePattern *edge)
{
	GqlLabelFilter never = {0};

	never.expr = make_label_expr(GQL_LABEL_NOT,
								 make_label_expr(GQL_LABEL_WILDCARD, NULL, NULL),
								 NULL);
	edge->labels = conjoin_label_filters(edge->labels, never);
}

static void parse_simplified_contents(GqlParser *parser, GqlLabelFilter *filter,
									  GqlEdgeDirection *dir, int *min_hops,
									  int *max_hops, bool *quantified);

static __attribute__((unused)) void
parse_simplified_primary(GqlParser *parser, GqlLabelFilter *filter, // lgtm[cpp/unused-static-function]
						 GqlEdgeDirection *dir, int *min_hops,
						 int *max_hops, bool *quantified)
{
	if (parser->token == '(')
	{
		next_token(parser);
		parse_simplified_contents(parser, filter, dir, min_hops, max_hops, quantified);
		expect_token(parser, ')');
		return;
	}
	if (parser->token == '%')
	{
		flag_feature(parser, "G074", parser->start);
		filter->expr = make_label_expr(GQL_LABEL_WILDCARD, NULL, NULL);
		next_token(parser);
		return;
	}
	if (!name_token(parser))
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"expected label name in simplified path pattern");
	filter->names = list_make1(identifier(parser));
	filter->expr = NULL;
}

static void
parse_simplified_secondary(GqlParser *parser, GqlLabelFilter *filter,
						   GqlEdgeDirection *dir, int *min_hops,
						   int *max_hops, bool *quantified)
{
	if (parser->token == '!')
	{
		GqlLabelFilter inner = {0};

		next_token(parser);
		parse_simplified_secondary(parser, &inner, dir, min_hops, max_hops, quantified);
		*filter = negate_label_filter(inner);
		return;
	}
	parse_simplified_primary(parser, filter, dir, min_hops, max_hops, quantified);
}

static void
parse_simplified_tertiary(GqlParser *parser, GqlLabelFilter *filter,
						  GqlEdgeDirection *dir, int *min_hops,
						  int *max_hops, bool *quantified)
{
	const char *override_start = parser->start;

	if (parser->token == '<')
	{
		next_token(parser);
		parse_simplified_secondary(parser, filter, dir, min_hops, max_hops, quantified);
		flag_feature(parser, parser->token == '>' ? "G081" : "G082", override_start);
		if (parser->token == '>')
		{
			next_token(parser);
			*dir = GQL_EDGE_EITHER;
		}
		else
			*dir = GQL_EDGE_INCOMING;
		return;
	}
	if (parser->token == TOKEN_LEFT_ARROW_TILDE)
	{
		flag_feature(parser, "G081", override_start);
		next_token(parser);
		parse_simplified_secondary(parser, filter, dir, min_hops, max_hops, quantified);
		*dir = GQL_EDGE_INCOMING;
		return;
	}
	if (parser->token == '~')
	{
		flag_feature(parser, "G081", override_start);
		next_token(parser);
		parse_simplified_secondary(parser, filter, dir, min_hops, max_hops, quantified);
		if (parser->token == '>')
		{
			next_token(parser);
			*dir = GQL_EDGE_OUTGOING;
		}
		else
		{
			GqlLabelFilter never = {0};

			never.expr = make_label_expr(GQL_LABEL_NOT,
										 make_label_expr(GQL_LABEL_WILDCARD, NULL, NULL),
										 NULL);
			*filter = conjoin_label_filters(*filter, never);
			*dir = GQL_EDGE_EITHER;
		}
		return;
	}
	if (parser->token == '-')
	{
		flag_feature(parser, "G082", override_start);
		next_token(parser);
		parse_simplified_secondary(parser, filter, dir, min_hops, max_hops, quantified);
		*dir = GQL_EDGE_EITHER;
		return;
	}
	parse_simplified_secondary(parser, filter, dir, min_hops, max_hops, quantified);
	if (parser->token == '>')
	{
		flag_feature(parser, "G082", parser->start);
		next_token(parser);
		*dir = GQL_EDGE_OUTGOING;
	}
}

static void
parse_simplified_factor(GqlParser *parser, GqlLabelFilter *filter,
						GqlEdgeDirection *dir, int *min_hops,
						int *max_hops, bool *quantified)
{
	int			sub_min = 1;
	int			sub_max = 1;
	bool		sub_quant = false;

	parse_simplified_tertiary(parser, filter, dir, &sub_min, &sub_max, &sub_quant);
	if (parser->token == '?')
	{
		next_token(parser);
		*min_hops = 0;
		*max_hops = sub_max;
		*quantified = true;
	}
	else if (starts_quantifier(parser))
	{
		int			q_min = 1;
		int			q_max = 1;

		parse_bounds(parser, &q_min, &q_max);
		*min_hops = sub_min * q_min;
		*max_hops = (sub_max == GQL_UNBOUNDED || q_max == GQL_UNBOUNDED) ?
			GQL_UNBOUNDED : (sub_max * q_max);
		*quantified = true;
	}
	else
	{
		*min_hops = sub_min;
		*max_hops = sub_max;
		*quantified = sub_quant;
	}
}

static void
parse_simplified_concatenation(GqlParser *parser, GqlLabelFilter *filter,
							   GqlEdgeDirection *dir, int *min_hops,
							   int *max_hops, bool *quantified)
{
	parse_simplified_factor(parser, filter, dir, min_hops, max_hops, quantified);
	while (starts_simplified_factor(parser))
	{
		GqlLabelFilter rhs = {0};
		GqlEdgeDirection rhs_dir = *dir;
		int			rhs_min = 1;
		int			rhs_max = 1;
		bool		rhs_quant = false;

		/* Concatenation must not turn an ordered sequence into a label union. */
		if (parser->flags == NULL)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"use explicit GQL hops for a simplified path concatenation");
		parse_simplified_factor(parser, &rhs, &rhs_dir, &rhs_min, &rhs_max, &rhs_quant);
		*filter = disjoin_label_filters(*filter, rhs);
		*min_hops += rhs_min;
		*max_hops = (*max_hops == GQL_UNBOUNDED || rhs_max == GQL_UNBOUNDED) ?
			GQL_UNBOUNDED : (*max_hops + rhs_max);
		*quantified = true;
	}
}

static void
parse_simplified_conjunction(GqlParser *parser, GqlLabelFilter *filter,
							 GqlEdgeDirection *dir, int *min_hops,
							 int *max_hops, bool *quantified)
{
	parse_simplified_concatenation(parser, filter, dir, min_hops, max_hops, quantified);
	while (parser->token == '&')
	{
		GqlLabelFilter rhs = {0};
		GqlEdgeDirection rhs_dir = *dir;
		int			rhs_min = 1;
		int			rhs_max = 1;
		bool		rhs_quant = false;

		next_token(parser);
		parse_simplified_concatenation(parser, &rhs, &rhs_dir, &rhs_min, &rhs_max, &rhs_quant);
		if (rhs_dir != *dir)
		{
			GqlLabelFilter never = {0};

			never.expr = make_label_expr(GQL_LABEL_NOT,
										 make_label_expr(GQL_LABEL_WILDCARD, NULL, NULL),
										 NULL);
			*filter = conjoin_label_filters(*filter, never);
		}
		*filter = conjoin_label_filters(*filter, rhs);
		if (rhs_min > *min_hops)
			*min_hops = rhs_min;
		if (rhs_max != GQL_UNBOUNDED && (*max_hops == GQL_UNBOUNDED || rhs_max < *max_hops))
			*max_hops = rhs_max;
		*quantified = *quantified || rhs_quant;
	}
}

static void
parse_simplified_contents(GqlParser *parser, GqlLabelFilter *filter,
						  GqlEdgeDirection *dir, int *min_hops,
						  int *max_hops, bool *quantified)
{
	GqlEdgeDirection outer_dir = *dir;

	parse_simplified_conjunction(parser, filter, dir, min_hops, max_hops, quantified);
	while (parser->token == '|' || parser->token == TOKEN_PIPE_PLUS_PIPE)
	{
		GqlLabelFilter rhs = {0};
		GqlEdgeDirection rhs_dir = outer_dir;
		int			rhs_min = 1;
		int			rhs_max = 1;
		bool		rhs_quant = false;
		bool		multiset = parser->token == TOKEN_PIPE_PLUS_PIPE;

		next_token(parser);
		parse_simplified_conjunction(parser, &rhs, &rhs_dir, &rhs_min, &rhs_max, &rhs_quant);
		if (parser->flags == NULL && (multiset || rhs_dir != *dir || *quantified || rhs_quant))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"use explicit GQL path alternatives for this simplified path");
		*filter = disjoin_label_filters(*filter, rhs);
		if (rhs_dir != *dir)
			*dir = GQL_EDGE_EITHER;
		if (rhs_min < *min_hops)
			*min_hops = rhs_min;
		if (*max_hops == GQL_UNBOUNDED || rhs_max == GQL_UNBOUNDED)
			*max_hops = GQL_UNBOUNDED;
		else if (rhs_max > *max_hops)
			*max_hops = rhs_max;
		*quantified = *quantified || rhs_quant || *min_hops != *max_hops;
	}
}

static GqlEdgePattern
parse_simplified_edge(GqlParser *parser)
{
	/*
	 * Parse a simplified path pattern edge specification enclosed in
	 * directional delimiters, extracting label expressions, direction
	 * overrides, and hop quantifiers into a GqlEdgePattern descriptor.
	 */
	GqlEdgePattern edge = {.min_hops = 1, .max_hops = 1};
	const char *start = parser->start;
	int			open_tok = parser->token;
	GqlEdgeDirection no_override = (GqlEdgeDirection) -1;
	bool		tilde = open_tok == TOKEN_TILDE_SLASH || open_tok == TOKEN_LEFT_TILDE_SLASH;
	bool		left = open_tok == TOKEN_LEFT_MINUS_SLASH || open_tok == TOKEN_LEFT_TILDE_SLASH;
	bool		right;

	next_token(parser);
	edge.direction = no_override;
	parse_simplified_contents(parser, &edge.labels, &edge.direction,
							  &edge.min_hops, &edge.max_hops, &edge.quantified);

	/* §21.3: consume /- /-> /~ /~> atomically here. Outside a simplified
	 * path a solidus followed by a minus can be division by a negative. */
	if (parser->token != '/' || *parser->cursor != (tilde ? '~' : '-'))
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"expected a closing GQL simplified path delimiter");
	parser->cursor++;
	right = *parser->cursor == '>';
	if (right)
	{
		if (tilde && left)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected '/~' at end of simplified path pattern");
		parser->cursor++;
	}
	/* §16.12 CR 1-2 classify the entire pair independently of overrides. */
	flag_feature(parser, tilde || (left && right) ? "G039" : "G080", start);
	next_token(parser);
	edge.directed_only = left && right;
	if (edge.direction == no_override)
	{
		if (left == right)
			edge.direction = GQL_EDGE_EITHER;
		else
			edge.direction = left ? GQL_EDGE_INCOMING : GQL_EDGE_OUTGOING;
		if (tilde && !left && !right)
			make_edge_unmatchable(&edge);
	}
	return edge;
}

static GqlEdgePattern
match_edge(GqlParser *parser)
{
	const char *start = parser->start;
	int			prefix = parser->token;
	bool		full = starts_full_edge(parser);
	bool		tilde = starts_tilde_match_edge(parser);
	bool		incoming = prefix == TOKEN_LEFT_ARROW || prefix == TOKEN_LEFT_ARROW_BRACKET ||
		prefix == TOKEN_LEFT_ARROW_TILDE || prefix == TOKEN_LEFT_ARROW_TILDE_BRACKET;
	GqlEdgePattern edge = {.direction = incoming ?
		GQL_EDGE_INCOMING : GQL_EDGE_OUTGOING, .min_hops = 1, .max_hops = 1};

	if (starts_simplified_path(parser))
		return parse_simplified_edge(parser);
	/* §16.7 CR 11-13. GH02 applies to inserts and type declarations. */
	if (full && tilde)
		flag_feature(parser, "G043", start);
	next_token(parser);
	if (!full)
	{
		if (parser->token == '[')
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a single opening GQL edge delimiter");
		flag_feature(parser, tilde || prefix == TOKEN_BOTH_ARROWS ? "G045" : "G044", start);
		if (prefix == '-' || prefix == TOKEN_BOTH_ARROWS || prefix == '~')
			edge.direction = GQL_EDGE_EITHER;
		if (prefix == '~')
			make_edge_unmatchable(&edge);
		edge.directed_only = prefix == TOKEN_BOTH_ARROWS;
		return edge;
	}

	edge_filler(parser, &edge, true);
	edge.predicate = parse_element_condition(parser, edge.name, GQL_TYPED_EDGE);
	if (prefix == TOKEN_LEFT_ARROW_TILDE_BRACKET)
	{
		if (parser->token != TOKEN_BRACKET_TILDE)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a closing GQL edge delimiter");
		next_token(parser);
	}
	else if (prefix == TOKEN_TILDE_LEFT_BRACKET)
	{
		if (parser->token == TOKEN_BRACKET_TILDE)
		{
			edge.direction = GQL_EDGE_EITHER;
			make_edge_unmatchable(&edge);
			next_token(parser);
		}
		else if (parser->token == TOKEN_BRACKET_TILDE_RIGHT_ARROW)
		{
			edge.direction = GQL_EDGE_OUTGOING;
			next_token(parser);
		}
		else
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a closing GQL edge delimiter");
	}
	else
	{
		edge_suffix(parser, &edge);
		if (incoming && edge.direction == GQL_EDGE_EITHER)
		{
			edge.directed_only = true;
			flag_feature(parser, "G043", start);
		}
	}
	return edge;
}

static bool starts_subpath(GqlParser *parser);

static void
parse_edge_term(GqlParser *parser, GqlEdgePattern *edge, bool indirect_left)
{
	const char *start = parser->start;

	*edge = match_edge(parser);
	if (parser->token == '?')
	{
		flag_feature(parser, "G037", parser->start);
		next_token(parser);
		edge->min_hops = 0;
		edge->max_hops = 1;
		edge->quantified = true;
	}
	else if (starts_quantifier(parser))
	{
		flag_feature(parser, "G036", parser->start);
		parse_bounds(parser, &edge->min_hops, &edge->max_hops);
		edge->quantified = true;
	}
	if (parser->flags != NULL && (indirect_left || parser->token != '(' || starts_subpath(parser)))
		flag_feature(parser, "G047", start);
}

static void
flag_path_mode(GqlParser *parser, GqlPathMode mode)
{
	static const char *const features[] = {
		[GQL_PATH_WALK] = "G010",
		[GQL_PATH_TRAIL] = "G011",
		[GQL_PATH_SIMPLE] = "G012",
		[GQL_PATH_ACYCLIC] = "G013"
	};

	Assert(mode != GQL_PATH_UNSPECIFIED);
	flag_feature(parser, features[mode], parser->start);
}

static bool
starts_subpath(GqlParser *parser)
{
	const char *after_open;
	GqlParser	next = *parser;

	if (parser->token != '(')
		return false;
	after_open = skip_separators(parser);
	if (*after_open == '(')
		return true;
	if (*after_open == '~' || *after_open == '<' || *after_open == '-')
	{
		next_token(&next);
		return starts_match_edge(&next);
	}
	if (*after_open != '"' && *after_open != '`' &&
		identifier_width(after_open, GetDatabaseEncoding() == PG_UTF8, true) == 0)
		return false;
	next_token(&next);
	if (name_followed_by(&next, '='))
		return true;
	if (path_mode_token(&next) == GQL_PATH_UNSPECIFIED)
		return false;
	/* Mode words can still be node names, e.g. (trail:Person). */
	next_token(&next);
	accept_path_prefix_noun(&next, "PATH", "PATHS");
	return next.token == '(';
}

/* Adjacent path terms share a node. Keep both names, labels and predicates. */
static void
append_path_node(GqlParser *parser, GqlNodePattern *at, const GqlNodePattern *node, bool has_boundary)
{
	if (!has_boundary)
	{
		*at = *node;
		return;
	}
	if (++parser->nshared_nodes > GQL_QUERY_MAX_SHARED_NODES)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL node patterns sharing path boundaries");

	if (at->name == NULL)
	{
		at->name = node->name;
		at->name_span = node->name_span;
	}
	else if (node->name != NULL && strcmp(at->name, node->name) != 0)
		at->aliases = lappend(at->aliases, node->name);
	at->aliases = list_concat(at->aliases, node->aliases);
	if (at->labels.expr != NULL || node->labels.expr != NULL)
	{
		GqlLabelExpr *left = node_label_tree(&at->labels, 0);
		GqlLabelExpr *right = node_label_tree(&node->labels, list_length(at->labels.names));

		at->labels.expr = left == NULL ? right : right == NULL ? left :
			make_label_expr(GQL_LABEL_AND, left, right);
	}
	at->labels.names = list_concat(at->labels.names, node->labels.names);
	/* Merged constraints no longer have a single source span. */
	at->labels.source_bytes = 0;
	if (node->predicate != NULL)
		at->predicate = at->predicate == NULL ? node->predicate :
			gql_combine_predicates(GQL_PREDICATE_AND, at->predicate, node->predicate);
}

static void
reserve_path_terms(GqlPattern *pattern, int needed)
{
	int			old = pattern->term_capacity;
	int			capacity;

	if (needed <= old)
		return;
	capacity = Max(needed, 2 * old);
	if (old == 0)
	{
		pattern->nodes = palloc0_array(GqlNodePattern, capacity + 1);
		pattern->edges = palloc0_array(GqlEdgePattern, capacity);
		pattern->repeats = palloc0_array(GqlRepeatedPath *, capacity);
	}
	else
	{
		pattern->nodes = repalloc0_array(pattern->nodes, GqlNodePattern, old + 1, capacity + 1);
		pattern->edges = repalloc0_array(pattern->edges, GqlEdgePattern, old, capacity);
		pattern->repeats = repalloc0_array(pattern->repeats, GqlRepeatedPath *, old, capacity);
	}
	pattern->term_capacity = capacity;
}

static void
free_path_terms(GqlPattern *pattern)
{
	pfree(pattern->nodes);
	pfree(pattern->edges);
	pfree(pattern->repeats);
}

static void
append_path_body(GqlParser *parser, GqlPattern *path, const GqlPattern *body, bool has_boundary)
{
	int			term = path->nedges;
	ListCell   *cell;

	reserve_path_terms(path, term + body->nedges);
	append_path_node(parser, &path->nodes[term], &body->nodes[0], has_boundary);
	memcpy(&path->nodes[term + 1], &body->nodes[1], body->nedges * sizeof(GqlNodePattern));
	memcpy(&path->edges[term], body->edges, body->nedges * sizeof(GqlEdgePattern));
	memcpy(&path->repeats[term], body->repeats, body->nedges * sizeof(GqlRepeatedPath *));
	foreach(cell, body->local_modes)
	{
		GqlPathModeRange *range = lfirst(cell);

		range->first_node += term;
		range->last_node += term;
	}
	path->local_modes = list_concat(path->local_modes, body->local_modes);
	foreach(cell, body->subpaths)
	{
		GqlSubpath *subpath = lfirst(cell);

		subpath->first_node += term;
		subpath->last_node += term;
	}
	path->subpaths = list_concat(path->subpaths, body->subpaths);
	path->nedges += body->nedges;
	path->has_outer_node |= body->has_outer_node;
}

static void
append_repeated_path(GqlParser *parser, GqlPattern *pattern, const GqlPattern *body,
					 GqlPredicate *filter)
{
	GqlRepeatedPath *repeat = palloc0(sizeof(GqlRepeatedPath));

	for (int i = 0; i < body->nedges; i++)
	{
		const GqlEdgePattern *edge = &body->edges[i];
		GqlRepeatedPath *child = body->repeats[i];

		if (child != NULL)
		{
			child->parent = repeat;
			repeat->min_body_hops += child->min_repeats * child->min_body_hops;
			repeat->unbounded_body |= child->max_repeats == GQL_UNBOUNDED || child->unbounded_body;
			if (child->max_repeats != GQL_UNBOUNDED)
				repeat->bounded_body_hops += child->max_repeats * child->bounded_body_hops;
		}
		else
		{
			repeat->min_body_hops += edge->min_hops;
			if (edge->max_hops == GQL_UNBOUNDED)
				repeat->unbounded_body = true;
			else
				repeat->bounded_body_hops += edge->max_hops;
		}
	}
	if (repeat->min_body_hops == 0)
		parse_error(parser, ERRCODE_INVALID_PARAMETER_VALUE,
					"a repeated GQL subpath must consume at least one edge per iteration");
	repeat->min_body_hops = Min(repeat->min_body_hops, GQL_QUERY_MAX_HOPS + 1);
	if (repeat->bounded_body_hops > GQL_QUERY_MAX_HOPS)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL path bound exceeds 64 hops");
	repeat->body = *body;
	if (filter != NULL)
		repeat->filters = list_make1(gql_iteration_filter(filter, -1));
	if (parser->token == '?')
	{
		flag_feature(parser, "G037", parser->start);
		next_token(parser);
		repeat->min_repeats = 0;
		repeat->max_repeats = 1;
	}
	else
	{
		flag_feature(parser, "G035", parser->start);
		parse_bounds(parser, &repeat->min_repeats, &repeat->max_repeats);
	}
	if (repeat->max_repeats == 0)
		parse_error(parser, ERRCODE_INVALID_PARAMETER_VALUE, "a repeated GQL subpath requires a positive upper bound");
	reserve_path_terms(pattern, pattern->nedges + 1);
	pattern->repeats[pattern->nedges++] = repeat;
}

static char *
parse_path_name(GqlParser *parser, const char *feature)
{
	const char *start = parser->start;
	char	   *name = variable_identifier(parser, NULL);

	expect_token(parser, '=');
	flag_feature(parser, feature, start);
	return name;
}

static List *
collect_pattern_elements(const GqlPattern *pattern, List *elements, int min_group_depth)
{
	check_stack_depth();
	for (int i = 0; i <= pattern->nedges; i++)
	{
		const GqlNodePattern *node = &pattern->nodes[i];

		if (min_group_depth == 0)
		{
			if (node->name != NULL)
				elements = lappend(elements, node->name);
			elements = list_concat(elements, node->aliases);
		}
		if (i < pattern->nedges)
		{
			const GqlRepeatedPath *repeat = pattern->repeats[i];

			const GqlEdgePattern *edge = &pattern->edges[i];

			/* Each enclosing repetition contributes one group level. */
			if (repeat != NULL)
				elements = collect_pattern_elements(&repeat->body, elements, Max(0, min_group_depth - 1));
			else if (edge->name != NULL && min_group_depth <= (int) edge->quantified)
				elements = lappend(elements, edge->name);
		}
	}
	return elements;
}

static List *
collect_query_groups_at_depth(const GqlQuery *query, int min_group_depth)
{
	List	   *groups = NIL;

	if (query != NULL && query->quantified)
		for (int i = 0; i < query->npatterns; i++)
			groups = collect_pattern_elements(&query->patterns[i], groups, min_group_depth);
	return groups;
}

static List *
collect_query_groups(const GqlQuery *query)
{
	return collect_query_groups_at_depth(query, 1);
}

static bool
binding_name_in_list(const char *name, const void *context)
{
	const List *names = context;
	ListCell   *cell;

	foreach(cell, names)
		if (strcmp(name, lfirst(cell)) == 0)
			return true;
	return false;
}

static bool
flag_scope_has_element(const GqlFlagBindingScope *scope, const char *name)
{
	for (int i = 0; i < scope->end; i++)
	{
		List	   *elements = collect_pattern_elements(&scope->query->patterns[i], NIL, 0);
		bool		found = binding_name_in_list(name, elements);

		list_free(elements);
		if (found)
			return true;
	}
	return false;
}

static bool
nonlocal_path_element(const char *name, const void *context)
{
	const GqlPathConditionFlag *condition = context;
	const GqlFlagBindingScope *scope;

	if (binding_name_in_list(name, condition->local_elements))
		return false;
	for (scope = condition->scope; scope != NULL; scope = scope->outer)
		if (flag_scope_has_element(scope, name))
			return true;
	return false;
}

static void
flag_path_conditions(GqlParser *parser)
{
	ListCell   *cell;

	foreach(cell, parser->flag_path_conditions)
	{
		const GqlPathConditionFlag *condition = lfirst(cell);
		GqlBindingSearch search = {.test = nonlocal_path_element, .context = condition, .descend = true};

		if (predicate_references_binding(condition->predicate, &search))
			flag_feature(parser, "G051", condition->start);
	}
}

static void
consume_path_edge(GqlParser *parser, int *remaining, int edge_limit)
{
	if (*remaining == 0)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
					psprintf("GQL path exceeds %d written edge terms", edge_limit));
	(*remaining)--;
}

/*
 * Only a union of otherwise identical single hops can be represented by
 * OR-ing edge labels. In particular, a multiset may visit the same edge
 * twice, and neither endpoint's predicates apply to the other branch.
 */
static bool
label_only_branch(const GqlPattern *branch, const GqlPattern *first)
{
	if (branch->nedges != 1 || branch->repeats[0] != NULL ||
		branch->local_modes != NIL || branch->subpaths != NIL ||
		branch->edges[0].quantified || branch->edges[0].predicate != NULL ||
		branch->edges[0].direction != first->edges[0].direction ||
		branch->edges[0].directed_only != first->edges[0].directed_only ||
		!same_binding_name(branch->edges[0].name, first->edges[0].name))
		return false;
	for (int i = 0; i <= 1; i++)
	{
		const GqlNodePattern *node = &branch->nodes[i];

		if (node->predicate != NULL || node->aliases != NIL ||
			has_parsed_label_filter(&node->labels) ||
			!same_binding_name(node->name, first->nodes[i].name))
			return false;
	}
	return true;
}

static void
add_path_alternative(GqlParser *parser, GqlPattern *pattern, GqlPattern *rhs,
						 bool multiset)
{
	GqlPattern *branch;
	GqlPattern *first;
	bool		fixed = parser->exists_depth > 0;
	int			lower;
	int			upper;

	/* The enclosing pattern exposes just the shared endpoint bindings. */
	branch = palloc(sizeof(GqlPattern));
	*branch = *rhs;
	first = pattern->alternatives == NIL ? branch : linitial(pattern->alternatives);
	if (branch->nedges == 0 || branch->local_modes != NIL || branch->subpaths != NIL ||
		branch->repeat_scopes != NIL || (fixed && (branch->nedges != 1 ||
			branch->edges[0].direction != first->edges[0].direction ||
			branch->edges[0].directed_only != first->edges[0].directed_only)))
		goto unsupported;
	for (int i = 0; i < branch->nedges; i++)
	{
		const GqlEdgePattern *edge = &branch->edges[i];

		if (branch->repeats[i] != NULL || edge->name != NULL || edge->predicate != NULL ||
			(edge->quantified && (fixed || branch->nedges != 1 || edge->max_hops == GQL_UNBOUNDED)))
			goto unsupported;
		if (i > 0 && (branch->nodes[i].name != NULL || branch->nodes[i].aliases != NIL ||
					  branch->nodes[i].predicate != NULL))
			goto unsupported;
	}
	for (int i = 0; i <= 1; i++)
	{
		const GqlNodePattern *node = &branch->nodes[i * branch->nedges];

		if (node->aliases != NIL || !same_binding_name(node->name, first->nodes[i * first->nedges].name))
			goto unsupported;
		pattern->nodes[i].name = node->name;
		pattern->nodes[i].name_span = node->name_span;
	}
	if (fixed && multiset)
	{
		/* A fixed EXISTS plan can use OR only for disjoint edge labels. */
		const GqlLabelFilter *labels = &branch->edges[0].labels;
		ListCell   *cell;

		if (labels->expr != NULL || list_length(labels->names) != 1)
			goto unsupported;
		foreach(cell, pattern->alternatives)
		{
			const GqlPattern *other = lfirst(cell);

			if (strcmp(linitial(labels->names), linitial(other->edges[0].labels.names)) == 0)
				goto unsupported;
		}
	}
	lower = branch->nedges == 1 ? branch->edges[0].min_hops : branch->nedges;
	upper = branch->nedges == 1 ? branch->edges[0].max_hops : branch->nedges;
	pattern->edges[0].direction = first->edges[0].direction;
	pattern->edges[0].directed_only = first->edges[0].directed_only;
	pattern->edges[0].quantified = !fixed;
	pattern->edges[0].min_hops = pattern->alternatives == NIL ? lower : Min(pattern->edges[0].min_hops, lower);
	pattern->edges[0].max_hops = Max(pattern->edges[0].max_hops, upper);
	pattern->alternatives = lappend(pattern->alternatives, branch);
	return;

unsupported:
	parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
				"GQL path alternatives require supported bounded paths with common endpoint variables");
}

static void
combine_path_alternation(GqlParser *parser, GqlPattern *pattern, GqlPattern *rhs,
						 bool multiset, bool subpath)
{
	if (parser->flags != NULL)
		return;					/* Syntax recognition does not build an execution plan. */
	/* A complete two-arm label union can keep a shared edge binding and
	 * use the fixed-hop planner. Never fold the prefix of a longer union. */
	if (!multiset && pattern->alternatives == NIL &&
		(subpath || (parser->token != '|' && parser->token != TOKEN_PIPE_PLUS_PIPE)) &&
		label_only_branch(pattern, pattern) && label_only_branch(rhs, pattern))
	{
		pattern->edges[0].labels = disjoin_label_filters(pattern->edges[0].labels, rhs->edges[0].labels);
		return;
	}
	if (subpath)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"only single-hop label unions are supported inside a GQL subpath");
	if (pattern->alternatives == NIL)
	{
		GqlPattern	first = *pattern;

		pattern->nodes = NULL;
		pattern->edges = NULL;
		pattern->repeats = NULL;
		pattern->term_capacity = 0;
		reserve_path_terms(pattern, 1);
		pattern->nedges = 1;
		pattern->multiset = multiset;
		add_path_alternative(parser, pattern, &first, multiset);
	}
	else if (pattern->multiset != multiset)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "mixed GQL path union operators are not supported");

	add_path_alternative(parser, pattern, rhs, multiset);
}

static void parse_subpath(GqlParser *parser, GqlPattern *body, int *remaining, int edge_limit,
						  int depth, GqlPredicate **filter);

static void
parse_subpath_branch(GqlParser *parser, GqlPattern *body, int *remaining, int edge_limit, int depth)
{
	bool		has_boundary = false;
	bool		boundary_is_subpath = false;

	reserve_path_terms(body, 1);
	for (;;)
	{
		bool		subpath = starts_subpath(parser);
		bool		repeated = false;

		if (subpath)
		{
			GqlPattern *nested = palloc0(sizeof(GqlPattern));
			GqlPredicate *inner = NULL;

			parse_subpath(parser, nested, remaining, edge_limit, depth + 1, &inner);
			repeated = starts_quantifier(parser) || parser->token == '?';
			if (repeated)
				append_repeated_path(parser, body, nested, inner);
			else
			{
				append_subpath_filter(nested, inner);
				append_path_body(parser, body, nested, has_boundary);
				free_path_terms(nested);
			}
			pfree(nested);
		}
		else if (parser->token == '(')
		{
			GqlNodePattern node;

			if (has_boundary && !boundary_is_subpath)
				flag_feature(parser, "G046", parser->start);
			node = node_pattern(parser);
			append_path_node(parser, &body->nodes[body->nedges], &node, has_boundary);
			body->has_outer_node = true;
		}
		else if (!has_boundary && starts_match_edge(parser) &&
				 (body->nedges == 0 || parser->request_syntax || parser->flags != NULL))
		{
			/* The node slot is already zeroed. Flag the edge at its own token. */
			subpath = true;
		}
		else
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL node or edge pattern");
		if (!starts_match_edge(parser))
		{
			if (parser->token != '(')
				break;
			has_boundary = !repeated;
			boundary_is_subpath = subpath;
			continue;
		}
		consume_path_edge(parser, remaining, edge_limit);
		reserve_path_terms(body, body->nedges + 1);
		parse_edge_term(parser, &body->edges[body->nedges], subpath);
		body->nedges++;
		has_boundary = false;
		if (parser->token == ')' || parser->token == '|' ||
			parser->token == TOKEN_PIPE_PLUS_PIPE || keyword(parser, "WHERE"))
			break;
	}
}

static void
mark_path_condition(GqlPredicate *predicate)
{
	if (!predicate)
		return;
	check_stack_depth();
	if (predicate->kind == GQL_PREDICATE_TEST)
		predicate->data.test.path_condition = true;
	else
	{
		mark_path_condition(predicate->data.operands.left);
		mark_path_condition(predicate->data.operands.right);
	}
}

static void
parse_subpath(GqlParser *parser, GqlPattern *body, int *remaining, int edge_limit, int depth,
			  GqlPredicate **filter)
{
	char	   *name = NULL;
	GqlPathMode mode;

	if (depth > GQL_QUERY_MAX_PATH_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL parenthesized path nesting exceeds 32 levels");
	reserve_path_terms(body, 1);
	flag_feature(parser, "G038", parser->start);
	expect_token(parser, '(');
	if (name_followed_by(parser, '='))
		name = parse_path_name(parser, "G048");
	mode = path_mode_token(parser);
	if (mode != GQL_PATH_UNSPECIFIED)
	{
		const char *noun;

		flag_feature(parser, "G049", parser->start);
		flag_path_mode(parser, mode);
		next_token(parser);
		noun = parser->start;
		if (accept_path_prefix_noun(parser, "PATH", "PATHS"))
			flag_feature(parser, "G014", noun);
	}
	parse_subpath_branch(parser, body, remaining, edge_limit, depth);
	while (parser->token == '|' || parser->token == TOKEN_PIPE_PLUS_PIPE)
	{
		bool		is_multiset = parser->token == TOKEN_PIPE_PLUS_PIPE;
		const char *op_start = parser->start;
		GqlPattern	rhs = {0};
		bool		var_len;

		flag_feature(parser, is_multiset ? "G030" : "G032", op_start);
		next_token(parser);
		parse_subpath_branch(parser, &rhs, remaining, edge_limit, depth);
		var_len = pattern_has_quantifier(body) || pattern_has_quantifier(&rhs) ||
			body->nedges != rhs.nedges;
		if (var_len)
			flag_feature(parser, is_multiset ? "G031" : "G033", op_start);
		combine_path_alternation(parser, body, &rhs, is_multiset, true);
		free_path_terms(&rhs);
	}
	if (keyword(parser, "WHERE"))
	{
		const char *start = parser->start;

		flag_feature(parser, "G050", start);
		next_token(parser);
		*filter = parse_predicate(parser, 0, false);
		mark_path_condition(*filter);
		if (parser->flags != NULL)
		{
			GqlPathConditionFlag *condition = palloc(sizeof(GqlPathConditionFlag));

			/* Capture declarations before flattening merges outer path endpoints. */
			*condition = (GqlPathConditionFlag) {.scope = parser->flag_scope.clause,
				.start = start, .predicate = *filter,
				.local_elements = collect_pattern_elements(body, NIL, 0)};
			parser->flag_path_conditions = lappend(parser->flag_path_conditions, condition);
		}
	}
	expect_token(parser, ')');
	if (parser->token == '?')
	{
		bool		positive = false;

		for (int i = 0; i < body->nedges; i++)
		{
			const GqlRepeatedPath *repeat = body->repeats[i];

			if (repeat == NULL ? body->edges[i].min_hops > 0 : repeat->min_repeats > 0)
			{
				positive = true;
				break;
			}
		}
		if (!positive)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "a questioned GQL path must have positive minimum length");
	}
	if (name != NULL)
	{
		GqlSubpath *subpath = palloc(sizeof(GqlSubpath));

		*subpath = (GqlSubpath) {.name = name, .first_node = 0, .last_node = body->nedges};
		body->subpaths = lappend(body->subpaths, subpath);
	}
	if (mode != GQL_PATH_UNSPECIFIED && mode != GQL_PATH_WALK && body->nedges != 0)
	{
		GqlPathModeRange *range = palloc(sizeof(GqlPathModeRange));

		*range = (GqlPathModeRange) {.mode = mode, .first_node = 0, .last_node = body->nedges};
		body->local_modes = lappend(body->local_modes, range);
	}
}

static int64
parse_selector_count(GqlParser *parser)
{
	const char *start = parser->start;
	int64		count = parse_unsigned_integer(parser, "expected an unsigned integer GQL path count",
											   PG_INT64_MAX, ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE,
											   "GQL path count exceeds the bigint range");

	if (count == 0)
		flag_feature(parser, "PGGQL_ZERO_PATH_COUNT", start);
	return count;
}

static bool
parse_path_prefix(GqlParser *parser, GqlPattern *pattern, const char *keep)
{
	GqlPathSelector selector = GQL_SELECT_ALL_PATHS;
	GqlPathMode mode;
	const char *start = parser->start;
	const char *early_suffix = NULL;
	const char *feature = NULL;
	int64		count = 0;
	bool		has_prefix = false;
	bool		suffix_seen = false;
	bool		require_groups = false;

	if (keyword(parser, "ALL") || keyword(parser, "ANY"))
	{
		bool		all = keyword(parser, "ALL");

		has_prefix = true;
		feature = all ? "G015" : "G016";
		next_token(parser);
		if (keyword(parser, "SHORTEST") && !name_followed_by(parser, '='))
		{
			selector = all ? GQL_SELECT_ALL_SHORTEST : GQL_SELECT_ANY_SHORTEST;
			feature = all ? "G017" : "G018";
			next_token(parser);
		}
		else if (!all)
		{
			selector = GQL_SELECT_ANY_PATHS;
			count = numeric_token(parser) ? parse_selector_count(parser) : 1;
		}
	}
	else if (keyword(parser, "SHORTEST"))
	{
		has_prefix = true;
		selector = GQL_SELECT_COUNTED_SHORTEST;
		next_token(parser);
		require_groups = !numeric_token(parser);
		count = require_groups ? 1 : parse_selector_count(parser);
		if (!require_groups)
		{
			const char *noun = parser->start;

			/* Keep counted suffixes before the mode for existing queries. */
			suffix_seen = accept_path_prefix_noun(parser, "PATH", "PATHS");
			if (suffix_seen)
			{
				early_suffix = noun;
				flag_feature(parser, "G014", noun);
			}
			noun = parser->start;
			if (accept_path_prefix_noun(parser, "GROUP", "GROUPS"))
			{
				selector = GQL_SELECT_COUNTED_GROUPS;
				suffix_seen = true;
				if (early_suffix == NULL)
					early_suffix = noun;
			}
		}
	}
	mode = path_mode_token(parser);
	if (mode != GQL_PATH_UNSPECIFIED && !name_followed_by(parser, '='))
	{
		if (early_suffix != NULL)
			flag_feature(parser, "PGGQL_PATH_SUFFIX_BEFORE_MODE", early_suffix);
		flag_path_mode(parser, mode);
		has_prefix = true;
		pattern->path_mode = mode;
		next_token(parser);
	}
	if (has_prefix && !suffix_seen)
	{
		const char *noun = parser->start;

		if (accept_path_prefix_noun(parser, "PATH", "PATHS"))
			flag_feature(parser, "G014", noun);
		if (selector == GQL_SELECT_COUNTED_SHORTEST &&
			accept_path_prefix_noun(parser, "GROUP", "GROUPS"))
			selector = GQL_SELECT_COUNTED_GROUPS;
	}
	if (require_groups && selector != GQL_SELECT_COUNTED_GROUPS)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL shortest path count or GROUP(S)");
	if (selector == GQL_SELECT_COUNTED_SHORTEST || selector == GQL_SELECT_COUNTED_GROUPS)
		feature = selector == GQL_SELECT_COUNTED_SHORTEST ? "G019" : "G020";
	if (feature != NULL)
	{
		flag_feature(parser, feature, start);
		flag_feature(parser, keep == NULL ? "G005" : "G007", keep == NULL ? start : keep);
	}
	else if (has_prefix && keep != NULL)
		flag_feature(parser, "G006", keep);
	pattern->selector = selector;
	pattern->selector_count = count;
	return has_prefix;
}

static void
parse_pattern_branch(GqlParser *parser, GqlPattern *pattern, int *remaining, int edge_limit)
{
	bool		has_boundary = false;
	bool		boundary_is_subpath = false;

	reserve_path_terms(pattern, 1);
	/* §16.7 SR 14 b–d. Leading, trailing and adjacent edges
	 * share the anonymous node slots allocated by reserve_path_terms.
	 * G047 is attached to each written edge, never to an inserted node. */
	if ((parser->request_syntax || parser->flags != NULL) && starts_match_edge(parser))
		pattern->has_outer_node = true;
	else if (!starts_subpath(parser))
	{
		pattern->nodes[0] = node_pattern(parser);
		has_boundary = pattern->has_outer_node = true;
	}
	while (starts_match_edge(parser) || parser->token == '(')
	{
		if (starts_subpath(parser))
		{
			GqlPredicate *filter = NULL;
			GqlPattern *body = palloc0(sizeof(GqlPattern));

			parse_subpath(parser, body, remaining, edge_limit, 1, &filter);
			if (starts_quantifier(parser) || parser->token == '?')
			{
				append_repeated_path(parser, pattern, body, filter);
				has_boundary = false;
			}
			else
			{
				/* Keep singleton bindings and apply the body WHERE before path selection. */
				append_subpath_filter(body, filter);
				append_path_body(parser, pattern, body, has_boundary);
				free_path_terms(body);
				has_boundary = true;
			}
			boundary_is_subpath = true;
			pfree(body);
		}
		else if (parser->token == '(')
		{
			GqlNodePattern node;

			if (has_boundary && !boundary_is_subpath)
				flag_feature(parser, "G046", parser->start);
			node = node_pattern(parser);
			append_path_node(parser, &pattern->nodes[pattern->nedges], &node, has_boundary);
			has_boundary = pattern->has_outer_node = true;
			boundary_is_subpath = false;
		}
		else
		{
			consume_path_edge(parser, remaining, edge_limit);
			reserve_path_terms(pattern, pattern->nedges + 1);
			parse_edge_term(parser, &pattern->edges[pattern->nedges++], !has_boundary || boundary_is_subpath);
			has_boundary = false;
			if ((parser->request_syntax || parser->flags != NULL) && parser->token != '(')
				pattern->has_outer_node = true;
			else if (!starts_subpath(parser))
			{
				pattern->nodes[pattern->nedges] = node_pattern(parser);
				has_boundary = pattern->has_outer_node = true;
				boundary_is_subpath = false;
			}
		}
	}
}

static bool
parse_pattern(GqlParser *parser, GqlQuery *query, GqlPattern *pattern, int *remaining, int edge_limit)
{
	const char *start = parser->start;
	int			max_hops = 0;
	bool		has_prefix;
	bool		outer_path = parser->in_path_expression;

	pattern->position = expression_position(parser);
	if (name_followed_by(parser, '='))
		pattern->name = parse_path_name(parser, "G004");
	has_prefix = parse_path_prefix(parser, pattern, NULL);
	query->has_path_selection |= pattern->selector != GQL_SELECT_ALL_PATHS;
	/* Keep the original prefix-before-variable syntax. */
	if (pattern->name == NULL && name_token(parser))
	{
		if (has_prefix)
			flag_feature(parser, "PGGQL_PATH_PREFIX_BEFORE_VARIABLE", start);
		pattern->name = parse_path_name(parser, "G004");
	}
	parser->in_path_expression = true;
	parse_pattern_branch(parser, pattern, remaining, edge_limit);
	while (parser->token == '|' || parser->token == TOKEN_PIPE_PLUS_PIPE)
	{
		bool		is_multiset = parser->token == TOKEN_PIPE_PLUS_PIPE;
		const char *op_start = parser->start;
		GqlPattern	rhs = {0};
		bool		var_len;

		flag_feature(parser, is_multiset ? "G030" : "G032", op_start);
		next_token(parser);
		parse_pattern_branch(parser, &rhs, remaining, edge_limit);
		var_len = pattern_has_quantifier(pattern) || pattern_has_quantifier(&rhs) ||
			pattern->nedges != rhs.nedges;
		if (var_len)
			flag_feature(parser, is_multiset ? "G031" : "G033", op_start);
		combine_path_alternation(parser, pattern, &rhs, is_multiset, false);
		if (pattern->alternatives == NIL)
			free_path_terms(&rhs);
	}
	parser->in_path_expression = outer_path;
	for (int i = 0; i < pattern->nedges; i++)
	{
		const GqlRepeatedPath *repeat = pattern->repeats[i];
		const GqlEdgePattern *edge = &pattern->edges[i];
		int			upper = repeat == NULL ? edge->max_hops : repeat->max_repeats;

		if (repeat != NULL || edge->quantified)
			query->quantified = true;
		query->repeated |= repeat != NULL;
		query->unbounded |= upper == GQL_UNBOUNDED || (repeat != NULL && repeat->unbounded_body);
		if (upper != GQL_UNBOUNDED)
			max_hops += repeat == NULL ? upper : upper * repeat->bounded_body_hops;
	}
	if (max_hops > GQL_QUERY_MAX_HOPS &&
		(query->quantified || edge_limit == GQL_QUERY_MAX_HOPS))
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL path bound exceeds 64 hops");
	return has_prefix;
}

static void
parse_match_mode(GqlParser *parser, GqlQuery *query)
{
	bool		different = keyword(parser, "DIFFERENT");
	bool		singular;

	if ((!different && !keyword(parser, "REPEATABLE")) ||
		name_followed_by(parser, '='))
		return;
	flag_feature(parser, different ? "G002" : "G003", parser->start);
	next_token(parser);
	singular = different ?
		keyword(parser, "EDGE") || keyword(parser, "RELATIONSHIP") :
		keyword(parser, "ELEMENT");
	if (!singular && !(different ?
					   keyword(parser, "EDGES") || keyword(parser, "RELATIONSHIPS") :
					   keyword(parser, "ELEMENTS")))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, different ?
					"expected EDGE(S) or RELATIONSHIP(S) after DIFFERENT" :
					"expected ELEMENT(S) after REPEATABLE");
	next_token(parser);
	if (singular && keyword(parser, "BINDINGS"))
		next_token(parser);
	query->match_mode = different ? GQL_MATCH_DIFFERENT_EDGES : GQL_MATCH_REPEATABLE_ELEMENTS;
}

static bool
unbounded_terms_are_locally_restricted(const GqlPattern *pattern)
{
	for (int i = 0; i < pattern->nedges; i++)
	{
		const GqlRepeatedPath *repeat = pattern->repeats[i];
		int			upper = repeat == NULL ? pattern->edges[i].max_hops : repeat->max_repeats;

		if (term_is_locally_restricted(pattern, i))
			continue;
		/* Only a range outside the body preserves history across iterations. */
		if (upper == GQL_UNBOUNDED)
			return false;
		if (repeat != NULL && repeat->unbounded_body && !unbounded_terms_are_locally_restricted(&repeat->body))
			return false;
	}
	return true;
}


static bool
select_match_separator(GqlParser *parser)
{
	GqlParser	lookahead = *parser;

	Assert(parser->token == ',');
	next_token(&lookahead);
	if (lookahead.token == '/' || lookahead.token == '.' ||
		keyword(&lookahead, "CURRENT_GRAPH") || keyword(&lookahead, "CURRENT_PROPERTY_GRAPH") ||
		keyword(&lookahead, "CURRENT_SCHEMA") || keyword(&lookahead, "HOME_SCHEMA"))
		return true;
	if (!name_token(&lookahead))
		return false;
	/* A named path starts with an identifier followed by '=', not MATCH. */
	next_token(&lookahead);
	return keyword(&lookahead, "MATCH") || keyword(&lookahead, "OPTIONAL");
}

static void
enter_query_scope(GqlParser *parser, GqlQuery *query)
{
	GqlFlagBindingScope *outer = parser->flag_scope.clause;

	if (query != parser->match_flag_query)
		parser->match_flag_query = NULL;

	/* NEXT starts a new working table. A correlated subquery, in contrast,
	 * may refer to group variables declared in an enclosing MATCH. */
	if (parser->flag_scope.query != NULL &&
		query->exists_depth > parser->flag_scope.query->exists_depth)
		query->aggregate_parent = parser->flag_scope.query;

	/* The same push/pop boundaries own graph scalars during execution. */
	if (parser->flags == NULL)
	{
		parser->flag_scope = (GqlFlagQueryScope) {.query = query};
		return;
	}
	if (outer == NULL && parser->flag_scope.query != NULL)
	{
		const GqlQuery *parent = parser->flag_scope.query;

		outer = palloc(sizeof(GqlFlagBindingScope));
		*outer = (GqlFlagBindingScope) {
			.outer = parser->flag_scope.outer,
			.query = parent,
			.first_path = parser->flag_scope.first_path,
			.working_end = parent->npatterns,
			.end = parent->npatterns
		};
	}
	parser->flag_scope = (GqlFlagQueryScope) {.query = query, .outer = outer};
}

static bool
flag_scope_has_subpath(const GqlFlagBindingScope *scope, const char *name)
{
	for (int i = 0; i < scope->end; i++)
	{
		ListCell   *cell;

		foreach(cell, scope->query->patterns[i].subpaths)
		{
			const GqlSubpath *subpath = lfirst(cell);

			if (strcmp(name, subpath->name) == 0)
				return true;
		}
	}
	return false;
}

static bool
flag_scope_has_whole_path(const GqlFlagBindingScope *scope, const char *name)
{
	for (int i = scope->first_path - 1; i >= 0 && i < scope->end; i++)
	{
		const char *path = scope->query->patterns[i].name;

		if (path != NULL && strcmp(name, path) == 0)
			return true;
	}
	return false;
}

static bool
flag_scope_has_path(const GqlFlagBindingScope *scope, const char *name)
{
	if (flag_scope_has_subpath(scope, name))
		return true;
	for (; scope != NULL; scope = scope->outer)
		if (flag_scope_has_whole_path(scope, name))
			return true;
	return false;
}

static void
flag_path_comparisons(GqlParser *parser)
{
	ListCell   *cell;

	foreach(cell, parser->flag_path_comparisons)
	{
		const GqlPathComparisonFlag *flag = lfirst(cell);

		if (flag_scope_has_path(flag->scope, flag->left) &&
			flag_scope_has_path(flag->scope, flag->right))
			flag_feature(parser, "GA09", flag->start);
	}
}

static bool
flag_scope_has_working_path(const GqlFlagBindingScope *scope)
{
	List	   *shadowed = NIL;
	bool		found = false;

	for (; scope != NULL && !found; scope = scope->outer)
	{
		for (int i = scope->first_path - 1; i >= 0 && i < scope->end; i++)
		{
			const char *path = scope->query->patterns[i].name;

			if (path == NULL)
				continue;
			if (i >= scope->working_end)
				/* A local declaration is not yet a field of the working table. */
				shadowed = lappend(shadowed, (void *) path);
			else if (!binding_name_in_list(path, shadowed))
			{
				found = true;
				break;
			}
		}
	}
	list_free(shadowed);
	return found;
}

static void
flag_inherited_path_joins(GqlParser *parser)
{
	ListCell   *cell;

	foreach(cell, parser->flag_path_joins)
	{
		const GqlPathJoinFlag *flag = lfirst(cell);

		if (flag_scope_has_working_path(flag->outer))
			flag_feature(parser, "GA09", flag->start);
	}
}

static void
defer_inherited_star_sort_flag(GqlParser *parser, const char *name, int position,
							   bool quoted_key, bool pre_projection)
{
	GqlInheritedStarSortFlag *flag;

	if (parser->flag_scope.outer == NULL && !quoted_key)
		return;
	flag = palloc(sizeof(GqlInheritedStarSortFlag));
	/* An enclosing inline predicate may see later declarations in its clause. */
	*flag = (GqlInheritedStarSortFlag) {
		.outer = parser->flag_scope.outer,
		.name = name,
		.position = position,
		.quoted_key = quoted_key,
		.pre_projection = pre_projection
	};
	parser->flag_inherited_star_sort_keys = lappend(parser->flag_inherited_star_sort_keys, flag);
}

static void
flag_inherited_star_sort_keys(GqlParser *parser)
{
	ListCell   *cell;

	foreach(cell, parser->flag_inherited_star_sort_keys)
	{
		const GqlInheritedStarSortFlag *flag = lfirst(cell);
		bool		inherited = false;

		for (const GqlFlagBindingScope *scope = flag->outer; scope != NULL; scope = scope->outer)
			if (flag_scope_has_element(scope, flag->name) ||
				flag_scope_has_whole_path(scope, flag->name) ||
				flag_scope_has_subpath(scope, flag->name))
			{
				inherited = true;
				break;
			}
		/* Inherited names are not columns of the nested RETURN *. */
		if (flag->quoted_key)
			flag_feature_at(parser, inherited ? "GQ14" : "PGGQL_DELIMITED_VARIABLE", flag->position);
		else if (inherited)
		{
			if (flag->pre_projection)
				flag_feature_at(parser, "GQ16", flag->position);
			flag_feature_at(parser, "GA07", flag->position);
		}
	}
}

static GqlQuery *
new_query(void)
{
	GqlQuery   *query = palloc0(sizeof(GqlQuery));

	/* Some planning paths inspect the zeroed first slot for a unit query. */
	query->patterns = palloc0(sizeof(GqlPattern));
	reserve_path_terms(query->patterns, 1);
	query->pattern_capacity = 1;
	return query;
}

static void
parse_graph_pattern(GqlParser *parser, GqlQuery *query, int *written_edges, const char *join_start)
{
	int			first_index = query->npatterns;
	int			outer_names = list_length(parser->pattern_let_names);
	List	  **outer_references = parser->pattern_let_references;
	List	   *references = NIL;
	ListCell   *ref_cell;
	bool		static_read = parser->flags != NULL && !query->is_select;
	bool		request_read = parser->request_syntax && !query->is_select;
	int			limit = query->is_select ? GQL_QUERY_MAX_PATTERNS : GQL_FIXED_READ_MAX_PATTERNS;
	bool		wide_syntax = static_read || request_read;
	int			edge_limit = wide_syntax ? GQL_QUERY_MAX_BYTES : GQL_QUERY_MAX_HOPS;
	bool		has_prefix = false;

	if (parser->flags != NULL)
	{
		Assert(parser->flag_scope.query == query && parser->flag_scope.clause == NULL);
		parser->flag_scope.clause = palloc0(sizeof(GqlFlagBindingScope));
		parser->flag_scope.clause->outer = parser->flag_scope.outer;
		parser->flag_scope.clause->query = query;
		parser->flag_scope.clause->working_end = first_index;
	}
	parser->pattern_let_references = &references;
	parse_match_mode(parser, query);
	for (;;)
	{
		GqlPattern *pattern;
		int			remaining = edge_limit;

		if (!wide_syntax && query->npatterns == limit)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, query->is_select ?
						"GQL MATCH exceeds four patterns" : "GQL fixed read exceeds 128 patterns");
		if (query->npatterns == query->pattern_capacity)
		{
			query->pattern_capacity *= 2;
			if (!wide_syntax)
				query->pattern_capacity = Min(query->pattern_capacity, limit);
			query->patterns = repalloc_array(query->patterns, GqlPattern, query->pattern_capacity);
		}
		pattern = &query->patterns[query->npatterns++];
		if (query->npatterns > 1)
		{
			*pattern = (GqlPattern) {0};
			reserve_path_terms(pattern, 1);
		}
		has_prefix |= parse_pattern(parser, query, pattern, &remaining, edge_limit);
		if (pattern->name != NULL && parser->flag_scope.first_path == 0)
			parser->flag_scope.first_path = query->npatterns;
		*written_edges += edge_limit - remaining;
		if (!wide_syntax && *written_edges > GQL_FIXED_READ_MAX_EDGE_TERMS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL fixed read exceeds 128 edge terms");
		if (parser->token != ',' || (query->is_select && select_match_separator(parser)))
			break;
		next_token(parser);
	}
	if (keyword(parser, "KEEP"))
	{
		GqlPattern *first = &query->patterns[first_index];
		const char *keep = parser->start;

		if (has_prefix)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL KEEP cannot be combined with a path prefix");
		next_token(parser);
		if (!parse_path_prefix(parser, first, keep))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL path prefix after KEEP");
		query->has_path_selection |= first->selector != GQL_SELECT_ALL_PATHS;
		for (int i = first_index + 1; i < query->npatterns; i++)
		{
			GqlPattern *pattern = &query->patterns[i];

			pattern->path_mode = first->path_mode;
			pattern->selector = first->selector;
			pattern->selector_count = first->selector_count;
		}
	}
	if (query->is_select || query->quantified || gql_has_path_selection(query))
	{
		if (*written_edges > GQL_QUERY_MAX_EDGE_TERMS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL MATCH exceeds eight edge terms");
		if (query->npatterns > GQL_QUERY_MAX_PATTERNS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
						"GQL quantified or selective MATCH exceeds four patterns");
	}
	query->written_edges = *written_edges;
	/* Each fixed path adds a root and one edge and node per term. */
	query->batched_fixed_match = request_read && !static_read &&
		query->npatterns + 2 * *written_edges > GQL_FIXED_PACKED_WIDTH_THRESHOLD;
	/* Apply the graph-pattern restriction to explicit and KEEP-derived selectors. */
	if (query->match_mode == GQL_MATCH_DIFFERENT_EDGES && query->npatterns - first_index > 1)
		for (int i = first_index; i < query->npatterns; i++)
			if (query->patterns[i].selector != GQL_SELECT_ALL_PATHS)
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"GQL DIFFERENT EDGES with a selective path requires a single path pattern");
	if (query->quantified || query->match_mode != GQL_MATCH_UNSPECIFIED)
		for (int i = first_index; i < query->npatterns; i++)
			if (query->patterns[i].path_mode == GQL_PATH_UNSPECIFIED)
				query->patterns[i].path_mode = GQL_PATH_WALK;
	if (keyword(parser, "WHERE"))
	{
		GqlQuotedMatchScope scope = {.query = query, .outer = parser->quoted_match_scope};

		next_token(parser);
		parser->quoted_match_scope = &scope;
		if (parser->flags != NULL)
		{
			/* WHERE can correlate to the completed candidate as well
			 * as the input. Keep working_end at the pre-MATCH boundary. */
			parser->flag_scope.clause->end = query->npatterns;
			parser->flag_scope.predicate_groups = collect_query_groups(query);
		}
		query->where = parse_predicate(parser, 0, true);
		if (parser->flags)
			parser->flag_scope.clause->condition = query->where;
		parser->quoted_match_scope = scope.outer;
		list_free(parser->flag_scope.predicate_groups);
		parser->flag_scope.predicate_groups = NIL;
	}
	if (parser->flag_scope.clause != NULL)
	{
		GqlFlagBindingScope *scope = parser->flag_scope.clause;

		/* Snapshot the range only: a long chain must not copy every earlier binding. */
		scope->end = query->npatterns;
		scope->first_path = parser->flag_scope.first_path;
		/* The equality operands are the whole records, not just shared keys. */
		if (scope->first_path != 0)
			flag_feature(parser, "GA09", join_start);
		else if (scope->outer != NULL)
		{
			GqlPathJoinFlag *flag = palloc(sizeof(GqlPathJoinFlag));

			*flag = (GqlPathJoinFlag) {scope->outer, join_start};
			parser->flag_path_joins = lappend(parser->flag_path_joins, flag);
		}
		parser->flag_scope.clause = NULL;
	}
	if (query->unbounded)
	{
		for (int i = first_index; i < query->npatterns; i++)
		{
			GqlPattern *pattern = &query->patterns[i];

			if (pattern->path_mode != GQL_PATH_WALK ||
				gql_path_requires_distinct_edges(query, pattern) ||
				unbounded_terms_are_locally_restricted(pattern))
				continue;
			if (pattern->selector == GQL_SELECT_ALL_PATHS)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"unbounded GQL terms require a surrounding TRAIL, SIMPLE, ACYCLIC or DIFFERENT EDGES, "
							"unless selecting a finite quota for the WALK pattern");
			pattern->regular_unbounded_walk = gql_segmented_path(query);
			query->requires_shortest_bfs |= !pattern->regular_unbounded_walk;
		}
	}
	/* A non-local predicate can precede the declaration of a LET alias.
	 * Only a declaration at this depth or outside it can capture the use. */
	foreach(ref_cell, references)
	{
		GqlPatternLetReference *ref = lfirst(ref_cell);

		if (binding_name_in_list(ref->alias, parser->pattern_let_names))
			ref->reference->variable = ref->alias;
		else if (outer_references != NULL)
			*outer_references = lappend(*outer_references, ref);
	}
	list_free(references);
	parser->pattern_let_references = outer_references;
	parser->pattern_let_names = list_truncate(parser->pattern_let_names, outer_names);
}

static List *
collect_yield_pattern_names(const GqlPattern *pattern, List *names, bool projected)
{
	ListCell   *cell;
	List	   *elements;

	if (pattern->name != NULL && !binding_name_in_list(pattern->name, names))
		names = lappend(names, pattern->name);
	foreach(cell, pattern->subpaths)
	{
		const GqlSubpath *subpath = lfirst(cell);

		if ((!projected || subpath->yielded) && subpath->name != NULL &&
			!binding_name_in_list(subpath->name, names))
			names = lappend(names, subpath->name);
	}
	elements = collect_pattern_elements(pattern, NIL, 0);
	foreach(cell, elements)
	{
		char	   *elem = lfirst(cell);

		if (elem != NULL && !binding_name_in_list(elem, names))
			names = lappend(names, elem);
	}
	list_free(elements);
	return names;
}

/* A prior statement exposes its result aliases. An unresolved star
 * still exposes its input and newly introduced binding variables. */
static List *
collect_yield_heading_names(const GqlQuery *input, List *names)
{
	for (; input; input = input->select_input)
	{
		ListCell   *cell;

		foreach(cell, input->projections)
		{
			const GqlExpr *projection = lfirst(cell);
			char	   *name = projection->alias ? projection->alias : projection->variable;

			if (name)
				names = lappend(names, name);
		}
		if (!input->return_star_position)
			break;
		for (int i = 0; i < input->npatterns; i++)
			names = collect_yield_pattern_names(&input->patterns[i], names, true);
		names = list_concat(names, input->let_names);
	}
	return names;
}

static bool
fixed_match_headings(const GqlQuery *query)
{
	List	   *nodes = NIL;
	List	   *edges = NIL;
	ListCell   *cell;
	bool		conflict = false;

	if (query->select_input != NULL || query->composite_steps != NIL ||
		query->is_select || query->mutation != GQL_MUTATION_NONE ||
		query->quantified ||
		gql_has_path_selection(query) || query->match_mode != GQL_MATCH_UNSPECIFIED ||
		query->let_names != NIL ||
		query->has_for_statement || query->inline_call != NULL ||
		query->use_graph || query->use_home_graph || query->use_current_position ||
		query->session_edits != NIL ||
		query->table_expressions != NIL)
		return false;
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];

		if (pattern->name || pattern->yield_names != NIL || pattern->graph ||
			pattern->subpaths != NIL || pattern->alternatives != NIL ||
			pattern->path_mode != GQL_PATH_UNSPECIFIED)
			return false;
		for (int j = 0; j <= pattern->nedges; j++)
			if (pattern->nodes[j].aliases != NIL)
				return false;
	}
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];

		for (int j = 0; j <= pattern->nedges; j++)
		{
			if (pattern->nodes[j].name)
				nodes = lappend(nodes, pattern->nodes[j].name);
			if (j < pattern->nedges && pattern->edges[j].name)
				edges = lappend(edges, pattern->edges[j].name);
		}
	}
	foreach(cell, nodes)
		if (binding_name_in_list(lfirst(cell), edges))
		{
			conflict = true;
			break;
		}
	list_free(nodes);
	list_free(edges);
	return !conflict;
}

/* Use the same width limit when another EXISTS in the condition
 * makes us inspect a sibling that was not itself recorded. */
static bool
fixed_child_headings(const GqlQuery *match)
{
	return match->nmatch_clauses == 0 &&
		match->npatterns + 2 * match->written_edges <= GQL_FIXED_PACKED_WIDTH_THRESHOLD &&
		fixed_match_headings(match);
}

static bool
heading_has_extra(const List *names, const List *other)
{
	ListCell   *name;

	foreach(name, names)
		if (!binding_name_in_list(lfirst(name), other))
			return true;
	return false;
}

static bool
different_headings(const List *incoming, const List *candidate)
{
	return list_length(incoming) != list_length(candidate) || heading_has_extra(candidate, incoming);
}

typedef struct GqlConditionFields
{
	const List *declared;
	List	  **required;
} GqlConditionFields;

static bool
remember_condition_field(const char *name, const void *context)
{
	const GqlConditionFields *fields = context;

	if (binding_name_in_list(name, fields->declared) && !binding_name_in_list(name, *fields->required))
		*fields->required = lappend(*fields->required, unconstify(char *, name));
	return false;
}

/* §16.3 SR25. The incoming names not redeclared here survive. Add
 * exposed references from the entire graph WHERE, including those
 * written after a child. A repeated declaration alone is not proof
 * of such a reference. Compute this lower bound once per clause. */
static List *
condition_fields(const GqlFlagBindingScope *scope, const List *visible)
{
	List	   *declared = NIL;
	List	   *required = NIL;
	ListCell   *cell;
	GqlConditionFields fields = {.required = &required};
	GqlBindingSearch search = {.test = remember_condition_field, .context = &fields,
		.simple_condition = true, .descend = true};

	for (int i = scope->working_end; i < scope->end; i++)
		declared = collect_yield_pattern_names(&scope->query->patterns[i], declared, true);
	foreach(cell, visible)
		if (!binding_name_in_list(lfirst(cell), declared))
			required = lappend(required, lfirst(cell));
	fields.declared = declared;
	(void) predicate_references_binding(scope->condition, &search);
	list_free(declared);
	return required;
}

/* §19.4 GR1 starts a unit table with the caller's record. RETURN
 * and input sort keys see the row at their own clause boundary.
 * Walk the prefix once, even for thousands of sibling predicates. */
static void
flag_exists_headings(GqlParser *parser, const GqlQuery *parent)
{
	List	   *visible = NIL;
	List	   *required = NIL;
	const GqlFlagBindingScope *scope = NULL;
	ListCell   *cell;
	int			end = 0;

	foreach(cell, parser->flag_exists_headings)
	{
		const GqlExistsHeadingFlag *child = lfirst(cell);

		Assert(end <= child->parent_end && child->parent_end <= parent->npatterns);
		while (end < child->parent_end)
			visible = collect_yield_pattern_names(&parent->patterns[end++], visible, true);
		if (child->condition_scope)
		{
			if (scope != child->condition_scope)
			{
				scope = child->condition_scope;
				Assert(scope->end == end && scope->condition);
				list_free(required);
				required = condition_fields(scope, visible);
			}
			/* Even if implicit correlation adds more names, no
			 * projection can invent a name outside the prefix. */
			if (heading_has_extra(child->candidate, visible) ||
				heading_has_extra(required, child->candidate))
				flag_feature(parser, "GA04", child->start);
		}
		else if (parent->grouping == GQL_GROUP_NONE && different_headings(visible, child->candidate))
			flag_feature(parser, "GA04", child->start);
	}
	list_free(required);
	list_free(visible);
}

/* §§16.3 SR20 and 22.13 CR1 compare whole record headings, not
 * just shared identities. Defer until later syntax cannot change
 * the root scope; labels and graph contents supply no evidence here.
 * §14.4 SR4(f)(i) also lowers an ordinary OPTIONAL through a simple MATCH. */
static void
flag_match_headings(GqlParser *parser, const GqlQuery *query)
{
	List	   *incoming = NIL;
	ListCell   *cell;
	int			first = 0;

	if (parser->flags == NULL || query != parser->match_flag_query ||
		parser->let_bindings != NIL)
		return;
	if (query->optional_chain)
	{
		/* Static flag parsing never sets batched_fixed_match. Use the
		 * same width boundary before allocating whole-chain name lists.
		 * Pages preserve the heading (§§14.9, 16.16, 16.18–19).
		 * A terminal page consumes RETURN output (§14.10 SR 4).
		 * Graph and element predicates filter candidates without changing
		 * the declared heading (§16.4 GR 9). */
		if (query->npatterns + 2 * query->written_edges > GQL_FIXED_PACKED_WIDTH_THRESHOLD ||
			query->nmatch_clauses < 2 || query->select_where ||
			list_length(parser->flag_match_headings) != query->nmatch_clauses)
			return;
		for (int i = 0; i < query->nmatch_clauses; i++)
		{
			const GqlMatchClause *match = &query->match_clauses[i];

			if (match->optional != (i == query->nmatch_clauses - 1) ||
				match->mode != GQL_MATCH_UNSPECIFIED)
				return;
		}
	}
	if (!fixed_match_headings(query))
		return;
	if (query->optional_chain)
	{
		int			index = 0;
		const GqlMatchHeadingFlag *last = NULL;

		/* A single terminal OPTIONAL after anonymous required clauses has
		 * an empty incoming record and an empty incoming table heading. */
		foreach(cell, parser->flag_match_headings)
		{
			const GqlMatchHeadingFlag *clause = lfirst(cell);
			const GqlMatchClause *match = &query->match_clauses[index];
			List	   *names = NIL;
			bool		terminal = index == query->nmatch_clauses - 1;

			if (clause->end <= first || clause->end > query->npatterns ||
				clause->end != match->end)
				return;
			for (int i = first; i < clause->end; i++)
				names = collect_yield_pattern_names(&query->patterns[i], names, true);
			if (!terminal && names != NIL)
			{
				list_free(names);
				return;
			}
			if (terminal && names != NIL)
				last = clause;
			list_free(names);
			first = clause->end;
			index++;
		}
		if (first == query->npatterns && last != NULL)
			flag_unique_feature(parser, "GA04", last->start);
		if (first == query->npatterns)
			flag_exists_headings(parser, query);
		return;
	}
	foreach(cell, parser->flag_match_headings)
	{
		const GqlMatchHeadingFlag *clause = lfirst(cell);
		List	   *candidate = NIL;

		for (int i = first; i < clause->end; i++)
			candidate = collect_yield_pattern_names(&query->patterns[i], candidate, true);
		if (different_headings(incoming, candidate))
			flag_unique_feature(parser, "GA04", clause->start);
		for (int i = first; i < clause->end; i++)
			incoming = collect_yield_pattern_names(&query->patterns[i], incoming, true);
		list_free(candidate);
		first = clause->end;
	}
	list_free(incoming);
	flag_exists_headings(parser, query);
}

static void rename_yield_predicate(GqlPredicate *predicate, const char *old_name, const char *new_name);
static void rename_yield_scalar(GqlScalarExpr *scalar, const char *old_name, const char *new_name);
static void rename_yield_pattern(GqlPattern *pattern, const char *old_name, const char *new_name);

static void
rename_yield_expr(GqlExpr *expr, const char *old_name, const char *new_name)
{
	if (expr == NULL)
		return;
	check_stack_depth();
	if (expr->variable != NULL && strcmp(expr->variable, old_name) == 0)
		expr->variable = pstrdup(new_name);
	rename_yield_expr(expr->operand, old_name, new_name);
	rename_yield_scalar(expr->compound, old_name, new_name);
	if (expr->kind == GQL_EXPR_EXISTS && expr->exists_match != NULL)
	{
		GqlQuery   *sub = expr->exists_match;

		for (int i = 0; i < sub->npatterns; i++)
			rename_yield_pattern(&sub->patterns[i], old_name, new_name);
		for (int i = 0; i < sub->nmatch_clauses; i++)
			rename_yield_predicate(sub->match_clauses[i].where, old_name, new_name);
		rename_yield_predicate(sub->where, old_name, new_name);
		rename_yield_predicate(sub->select_where, old_name, new_name);
	}
}

static void
rename_yield_scalar(GqlScalarExpr *scalar, const char *old_name, const char *new_name)
{
	check_stack_depth();
	for (; scalar != NULL; scalar = gql_scalar_tail(scalar))
	{
		rename_yield_scalar(scalar->left, old_name, new_name);
		if (scalar->otherwise != NULL)
			rename_yield_scalar(scalar->right, old_name, new_name);
		rename_yield_expr(scalar->reference, old_name, new_name);
	}
}

static void
rename_yield_predicate(GqlPredicate *predicate, const char *old_name, const char *new_name)
{
	if (predicate == NULL)
		return;
	check_stack_depth();
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		rename_yield_expr(predicate->data.test.left, old_name, new_name);
		rename_yield_expr(predicate->data.test.right_expr, old_name, new_name);
	}
	else
	{
		rename_yield_predicate(predicate->data.operands.left, old_name, new_name);
		rename_yield_predicate(predicate->data.operands.right, old_name, new_name);
	}
}

static void
rename_yield_pattern(GqlPattern *pattern, const char *old_name, const char *new_name)
{
	ListCell   *cell;

	check_stack_depth();
	if (pattern->name != NULL && strcmp(pattern->name, old_name) == 0)
		pattern->name = pstrdup(new_name);
	foreach(cell, pattern->subpaths)
	{
		GqlSubpath *subpath = lfirst(cell);

		if (subpath->name != NULL && strcmp(subpath->name, old_name) == 0)
			subpath->name = pstrdup(new_name);
	}
	foreach(cell, pattern->scalar_filters)
		rename_yield_predicate(lfirst(cell), old_name, new_name);
	for (int i = 0; i <= pattern->nedges; i++)
	{
		GqlNodePattern *node = &pattern->nodes[i];

		if (node->name != NULL && strcmp(node->name, old_name) == 0)
			node->name = pstrdup(new_name);
		foreach(cell, node->aliases)
			if (strcmp(lfirst(cell), old_name) == 0)
				lfirst(cell) = pstrdup(new_name);
		rename_yield_predicate(node->predicate, old_name, new_name);
		if (i < pattern->nedges)
		{
			GqlRepeatedPath *repeat = pattern->repeats[i];
			GqlEdgePattern *edge = &pattern->edges[i];

			if (repeat != NULL)
			{
				rename_yield_pattern(&repeat->body, old_name, new_name);
				foreach(cell, repeat->filters)
					rename_yield_predicate(lfirst(cell), old_name, new_name);
				foreach(cell, repeat->deferred_filters)
					rename_yield_predicate(lfirst(cell), old_name, new_name);
			}
			else
			{
				if (edge->name != NULL && strcmp(edge->name, old_name) == 0)
					edge->name = pstrdup(new_name);
				rename_yield_predicate(edge->predicate, old_name, new_name);
				rename_yield_predicate(edge->deferred_predicate, old_name, new_name);
			}
		}
	}
}

typedef struct GqlDelayedYield
{
	GqlQuery   *match;
	GqlPredicate *predicate;
	int			first;
	int			end;
	const char *name;
	const char *hidden;
	bool		restored;
} GqlDelayedYield;

typedef struct GqlYieldSelectScope
{
	const GqlQuery *query;
	const List *inherited_lets;
	List	   *renames;
	List	   *let_refs;
	struct GqlYieldSelectScope *outer;
} GqlYieldSelectScope;

typedef struct GqlSelectLetRef
{
	const char *name;
	GqlExpr    *reference;
	GqlScalarExpr *value;
} GqlSelectLetRef;

static void
rename_match_yield(GqlParser *parser, const GqlDelayedYield *rename, const char *old_name, const char *new_name)
{
	ListCell   *cell;

	for (int i = rename->first; i < rename->end; i++)
		rename_yield_pattern(&rename->match->patterns[i], old_name, new_name);
	rename_yield_predicate(rename->predicate, old_name, new_name);
	foreach(cell, parser->flag_path_comparisons)
	{
		GqlPathComparisonFlag *flag = lfirst(cell);

		if (strcmp(flag->left, old_name) == 0)
			flag->left = pstrdup(new_name);
		if (strcmp(flag->right, old_name) == 0)
			flag->right = pstrdup(new_name);
	}
}

/* A SELECT projection can contain a correlated MATCH before the
 * SELECT's own source is parsed. Record only unresolved SELECT scopes
 * reachable through the child's imports, including multiple ancestors. */
static void
defer_match_yield(GqlParser *parser, const GqlDelayedYield *rename)
{
	GqlDelayedYield *pending = NULL;

	for (GqlYieldSelectScope *select = parser->yield_select_scope; select; select = select->outer)
	{
		for (const GqlYieldInputScope *scope = parser->yield_input_scope; scope; scope = scope->outer)
		{
			if (scope->query != select->query)
				continue;
			if (!pending)
			{
				pending = palloc_object(GqlDelayedYield);
				*pending = *rename;
			}
			select->renames = lappend(select->renames, pending);
			break;
		}
	}
}

/* A FOR or CALL following MATCH can move the patterns onto a new
 * input statement before the outer SELECT finishes its projection. */
static void
move_pending_yields(GqlParser *parser, const GqlQuery *from, GqlQuery *to)
{
	for (GqlYieldSelectScope *select = parser->yield_select_scope; select; select = select->outer)
	{
		ListCell   *cell;

		foreach(cell, select->renames)
		{
			GqlDelayedYield *rename = lfirst(cell);

			if (rename->match == from)
				rename->match = to;
		}
	}
}

static void
finish_select_yield(GqlParser *parser, const GqlYieldSelectScope *select)
{
	List	   *names;
	ListCell   *cell;

	if (!select->renames)
		return;
	names = collect_yield_heading_names(select->query->select_input, NIL);
	for (int i = 0; i < select->query->npatterns; i++)
		names = collect_yield_pattern_names(&select->query->patterns[i], names, true);
	foreach(cell, select->renames)
	{
		GqlDelayedYield *rename = lfirst(cell);

		if (!rename->restored && binding_name_in_list(rename->name, names))
		{
			rename_match_yield(parser, rename, rename->hidden, rename->name);
			rename->restored = true;
		}
	}
	list_free(names);
	list_free(select->renames);
}

/* A nested source can expose a column with an inherited name. The
 * projection is parsed first, so resolve its saved references once the
 * source headings are available. Later clauses parse with the same scope. */
static void
resolve_select_source_lets(GqlParser *parser, GqlYieldSelectScope *select)
{
	List	   *names;
	List	   *visible = NIL;
	ListCell   *cell;

	if (parser->let_bindings == NIL && select->let_refs == NIL)
		return;
	names = collect_yield_heading_names(select->query->select_input, NIL);
	foreach(cell, select->let_refs)
	{
		const GqlSelectLetRef *use = lfirst(cell);

		if (binding_name_in_list(use->name, names))
		{
			*use->value = (GqlScalarExpr) {.kind = GQL_SCALAR_REFERENCE, .reference = use->reference,
				.position = use->reference->position, .request_semantics = use->value->request_semantics};
		}
	}
	foreach(cell, parser->let_bindings)
	{
		GqlLetBinding *binding = lfirst(cell);

		if (!binding_name_in_list(binding->name, names))
			visible = lappend(visible, binding);
	}
	parser->let_bindings = visible;
	list_free(select->let_refs);
	select->let_refs = NIL;
	list_free(names);
}

static GqlExpr *
select_written_let_ref(GqlParser *written, const char *end)
{
	GqlParser	member = *written;
	GqlExpr    *ref;

	next_token(&member);
	if (member.token == '.')
	{
		next_token(&member);
		if (!name_token(&member) ||
			(member.token == TOKEN_IDENTIFIER && reserved_identifier(member.text)))
			return NULL;
	}
	written->flags = NULL;
	written->for_table_var = NULL;
	ref = expression(written);
	return written->start == end ? ref : NULL;
}

static void join_let_bindings(GqlParser *parser, GqlQuery *query, int first_index);

static void
parse_match(GqlParser *parser, GqlQuery *query, int *written_edges)
{
	const char *start = parser->start;
	int			first_index = query->npatterns;

	if (parser->flags && first_index == 0)
		parser->flag_scope.first_match_start = start;
	parser->last_match_has_yield = false;
	expect_keyword(parser, "MATCH");
	parse_graph_pattern(parser, query, written_edges, start);
	if (keyword(parser, "YIELD"))
	{
		List	   *prior_names = NIL;
		List	   *bound_names = NIL;
		List	   *yielded_names = NIL;
		ListCell   *cell;

		flag_feature(parser, "GQ19", parser->start);
		parser->last_match_has_yield = true;
		next_token(parser);
		/* §16.3 SR 10–12. An explicit list may hide new bindings. A
		 * name shared with the incoming record or table still participates
		 * in the match, even if it does not appear in the written list. */
		prior_names = collect_yield_heading_names(query->select_input, prior_names);
		for (int i = 0; i < first_index; i++)
			prior_names = collect_yield_pattern_names(&query->patterns[i], prior_names, false);
		for (const GqlYieldInputScope *scope = parser->yield_input_scope; scope; scope = scope->outer)
		{
			if (scope->element)
				prior_names = lappend(prior_names, unconstify(char *, scope->element));
			prior_names = list_concat(prior_names, scope->imports);
			if (scope->query)
			{
				prior_names = collect_yield_heading_names(scope->query->select_input, prior_names);
				for (int i = 0; i < scope->query->npatterns; i++)
					prior_names = collect_yield_pattern_names(&scope->query->patterns[i], prior_names, true);
			}
		}
		foreach(cell, parser->let_bindings)
		{
			const GqlLetBinding *binding = lfirst(cell);

			if (binding->owner != NULL)
				prior_names = lappend(prior_names, binding->name);
		}
		for (int i = first_index; i < query->npatterns; i++)
			bound_names = collect_yield_pattern_names(&query->patterns[i], bound_names, false);

		/*
		 * §16.3 CR 1 forbids the specification-only NO BINDINGS form.
		 * NO and BINDINGS are both ordinary, non-reserved variable names.
		 */
		for (;;)
		{
			GqlParser	item_loc = *parser;
			char	   *item = variable_identifier(parser, NULL);

			if (keyword(&item_loc, "NO") && keyword(parser, "BINDINGS"))
				parse_error(&item_loc, ERRCODE_SYNTAX_ERROR, "GQL YIELD NO BINDINGS is not allowed");
			if (!binding_name_in_list(item, bound_names))
				parse_error(&item_loc, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
							psprintf("GQL YIELD variable \"%s\" is not bound in the graph pattern", item));
			if (binding_name_in_list(item, yielded_names))
				parse_error(&item_loc, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
							psprintf("duplicate GQL YIELD variable \"%s\"", item));
			yielded_names = lappend(yielded_names, item);
			for (int i = first_index; i < query->npatterns; i++)
			{
				foreach(cell, query->patterns[i].subpaths)
				{
					GqlSubpath *subpath = lfirst(cell);

					if (subpath->name != NULL && strcmp(subpath->name, item) == 0)
						subpath->yielded = true;
				}
			}
			if (parser->token != ',')
				break;
			next_token(parser);
		}
		foreach(cell, bound_names)
		{
			const char *bound = lfirst(cell);

			if (!binding_name_in_list(bound, yielded_names) &&
				!binding_name_in_list(bound, prior_names))
			{
				char	   *hidden = psprintf(GQL_PRIVATE_PREFIX "yield_%d_%s", ++parser->nyield_hidden, bound);
				GqlDelayedYield rename = {.match = query, .predicate = query->where,
					.first = first_index, .end = query->npatterns, .name = bound, .hidden = hidden};

				rename_match_yield(parser, &rename, bound, hidden);
				defer_match_yield(parser, &rename);
			}
		}
		list_free(prior_names);
		list_free(bound_names);
		query->patterns[first_index].yield_names = yielded_names;
	}
	join_let_bindings(parser, query, first_index);
	if (parser->flags != NULL && query == parser->match_flag_query)
	{
		GqlMatchHeadingFlag *clause = palloc(sizeof(GqlMatchHeadingFlag));

		clause->start = start;
		clause->end = query->npatterns;
		parser->flag_match_headings = lappend(parser->flag_match_headings, clause);
	}
}

static void parse_page_clause(GqlParser *parser, GqlPageClause *page, bool input, const GqlQuery *query);
static void parse_page_sequence(GqlParser *parser, GqlPageClause *page, const GqlQuery *query,
								bool batch);
static void inspect_input_aggregates(GqlParser *parser, const GqlPageClause *page);
static int parse_match_sequence(GqlParser *parser, GqlQuery *query, bool pages, bool batch_result);
static bool starts_list_for(GqlParser *parser);
static bool starts_call_statement(GqlParser *parser);
static void parse_return(GqlParser *parser, GqlQuery *query);
static GqlQuery *parse_ambient_query(GqlParser *parser, GqlQuery *query, bool exists);
static GqlQuery *apply_yield_clause(GqlParser *parser, GqlQuery *sub);
static void parse_select(GqlParser *parser, GqlQuery *query);
static void parse_procedure_preamble(GqlParser *parser);
static void parse_procedure_definitions(GqlParser *parser, GqlInlineCall *call);
static void flag_group_aggregates(GqlParser *parser);

static int
open_query_wrappers(GqlParser *parser)
{
	int			wrappers = 0;
	bool		count_depth = wrappers_count_toward_nesting(parser);

	while (parser->token == '{')
	{
		if (count_depth)
		{
			if (parser->exists_depth == GQL_QUERY_MAX_SCALAR_NESTING)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL subquery nesting exceeds 32 levels");
			parser->exists_depth++;
		}
		wrappers++;
		next_token(parser);
		parse_procedure_preamble(parser);
	}
	return wrappers;
}

static void
close_query_wrappers(GqlParser *parser, int wrappers)
{
	for (int i = 0; i < wrappers; i++)
		expect_token(parser, '}');
	if (wrappers_count_toward_nesting(parser))
		parser->exists_depth -= wrappers;
}

static void
check_nested_query_context(GqlParser *parser, bool terminal_order)
{
	if (terminal_order)
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"a GQL terminal sort key cannot contain a nested query");
	if (parser->inside_aggregate)
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"GQL aggregate operands cannot contain a procedure body");
}

/* §§9.1–9.2. Each NEXT consumes the preceding result table and
 * retains the original ambient record, without importing the
 * preceding statement's private MATCH or LET names. */
static GqlQuery *
parse_exists_next(GqlParser *parser, GqlQuery *query, List *fixed, const GqlFlagBindingScope *outer)
{
	while (keyword(parser, "NEXT") && (parser->request_syntax || parser->flags != NULL))
	{
		GqlQuery   *rhs = new_query();
		const GqlQuery *input;
		bool		select = query->is_select;
		bool		focused = query->use_graph || query->use_home_graph || query->use_current_position;
		bool		rhs_focused;

		flag_feature(parser, "GQ20", parser->start);
		next_token(parser);
		parser->nexists += Max(1, query->npatterns + 2 * query->written_edges);
		rhs->aggregate_parent = query->aggregate_parent;
		query->nested_next_result = true;
		if (keyword(parser, "YIELD"))
		{
			query = apply_yield_clause(parser, query);
			query->nested_next_result = true;
		}
		rhs->source = parser->source;
		rhs->exists_depth = query->exists_depth;
		rhs->select_input = query;
		rhs->next_input = true;
		parser->let_bindings = list_copy(fixed);
		parser->for_table_var = NULL;
		parser->match_property_map = false;
		parser->flag_scope = (GqlFlagQueryScope) {.query = rhs, .outer = outer};
		parse_ambient_query(parser, rhs, false);
		rhs_focused = rhs->use_graph || rhs->use_home_graph || rhs->use_current_position;
		if (rhs->is_select != select || rhs_focused != focused)
			parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						"incompatible GQL statement forms within EXISTS");
		if (rhs_focused && parser->flags == NULL)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL EXISTS NEXT does not support a focused statement");
		input = rhs->select_input;
		while (input != NULL && input != query)
			input = input->select_input;
		if (input == NULL && parser->flags == NULL)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"this GQL source would discard the input of an EXISTS NEXT");
		query = rhs;
	}
	return query;
}

/* §19.4 SR 2 and SR 3. The implicit result is a private TRUE column. */
void
gql_supply_exists_result(GqlQuery *match, int position)
{
	GqlExpr    *projection = palloc0(sizeof(GqlExpr));
	GqlScalarExpr *scalar = palloc0(sizeof(GqlScalarExpr));
	JsonbValue	truth = {.type = jbvBool, .val.boolean = true};

	Assert(match->projections == NIL && match->return_star_position == 0);
	scalar->kind = GQL_SCALAR_LITERAL;
	scalar->value.literal = JsonbValueToJsonb(&truth);
	projection->kind = GQL_EXPR_COMPOUND;
	projection->position = position;
	projection->compound = scalar;
	match->projections = list_make1(projection);
	match->implicit_exists_result = true;
}

static GqlExpr *
parse_exists_match(GqlParser *parser, bool terminal_order)
{
	/*
	 * Parse an EXISTS predicate containing a nested graph pattern or linear
	 * query block, validating outer variable references and returning an
	 * existential subquery expression node.
	 */
	GqlParser	start = *parser;
	GqlExpr    *expr = palloc0(sizeof(GqlExpr));
	GqlQuery   *match = new_query();
	int			written_edges = 0;
	int			first_filter = parser->nfilters;
	int			close;
	bool		match_statement;
	bool		leading_filter;
	bool		leading_for;
	bool		leading_call;
	bool		outer_property_map = parser->match_property_map;
	GqlFlagQueryScope outer_scope = parser->flag_scope;
	const GqlQuery *outer_graph_flag_query = parser->graph_flag_query;
	List	   *outer_let = parser->let_bindings;
	const char *outer_for = parser->for_table_var;
	const GqlFlagBindingScope *ambient_scope;
	const char *operand_start;
	GqlYieldInputScope yield_scope = {.query = parser->flag_scope.query,
		.element = parser->quoted_match_scope ? parser->quoted_match_scope->element_name : NULL,
		.outer = parser->yield_input_scope};

	/* Explicit bodies and both shorthands are subject to SR 3. Check
	 * before any aggregate in the subquery can be attributed to us. */
	if (parser->request_syntax && parser->inside_aggregate)
		check_nested_query_context(parser, terminal_order);
	expr->kind = GQL_EXPR_EXISTS;
	expr->position = expression_position(parser);
	expr->exists_match = match;
	match->source = parser->source;
	if (!parser->request_syntax && parser->flags == NULL &&
		parser->exists_depth == GQL_QUERY_MAX_SCALAR_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL EXISTS nesting exceeds 32 levels");
	check_stack_depth();
	match->exists_depth = ++parser->exists_depth;
	enter_query_scope(parser, match);
	/* A fixed ambient EXISTS inherits the working graph of its
	 * enclosing query. A SELECT source may override it, and LET or
	 * FOR can hide an element binding. Defer explicit graph switches
	 * to the final flag pass. */
	if (outer_graph_flag_query && outer_graph_flag_query == outer_scope.query &&
		outer_let == NIL && !outer_for &&
		!outer_graph_flag_query->is_select && !outer_graph_flag_query->select_input &&
		!outer_graph_flag_query->quantified && !gql_has_path_selection(outer_graph_flag_query) &&
		outer_graph_flag_query->mutation == GQL_MUTATION_NONE)
		parser->graph_flag_query = match;
	else
		parser->graph_flag_query = NULL;
	parser->yield_input_scope = &yield_scope;
	ambient_scope = parser->flag_scope.outer;
	expect_keyword(parser, "EXISTS");
	if (parser->token != '(' && parser->token != '{')
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected '(' or '{' after GQL EXISTS");
	close = parser->token == '(' ? ')' : '}';
	next_token(parser);
	operand_start = parser->start;
	if (close == '}' && (parser->token == '{' || keyword(parser, "SELECT") ||
						 keyword(parser, "USE")))
	{
		check_nested_query_context(parser, terminal_order);
		if (keyword(parser, "SELECT"))
			parse_select(parser, match);
		else
			match = parse_ambient_query(parser, match, true);
		goto next_statements;
	}
	if (close == '}')
		parse_page_sequence(parser, &match->initial_page, NULL, true);
	leading_filter = close == '}' && keyword(parser, "FILTER");
	leading_for = close == '}' && (parser->request_syntax || parser->flags) && starts_list_for(parser);
	leading_call = (parser->request_syntax || parser->flags) && starts_call_statement(parser);
	/* §§14.3, 14.5, 19.4. CALL starts a simple query statement,
	 * including OPTIONAL CALL. It requires the nested query form. */
	if (leading_call && close != '}')
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL EXISTS with CALL requires braces");
	if (leading_call && gql_has_page(&match->initial_page))
	{
		GqlQuery   *input = new_query();

		/* §15.1 GR 3. CALL executes once per input row, so the initial
		 * page must consume the unit table before CALL sees it. */
		input->source = match->source;
		input->exists_depth = match->exists_depth;
		input->call_unit_page = true;
		input->initial_page = match->initial_page;
		match->initial_page = (GqlPageClause) {0};
		match->select_input = input;
	}
	if (gql_has_page(&match->initial_page) &&
		!keyword(parser, "MATCH") && !keyword(parser, "OPTIONAL") &&
		!keyword(parser, "RETURN") && !leading_filter && !leading_for && !leading_call)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL EXISTS with initial paging requires an explicit query");
	match_statement = !leading_call && (keyword(parser, "OPTIONAL") || keyword(parser, "MATCH"));
	if (match_statement || leading_filter || leading_for || leading_call)
		parse_match_sequence(parser, match, close == '}', true);
	else if (!keyword(parser, "RETURN"))
	{
		if (keyword(parser, "USE"))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL EXISTS with USE requires braces");
		parse_graph_pattern(parser, match, &written_edges, operand_start);
		match->exists_graph_pattern = true;
		join_let_bindings(parser, match, 0);
	}
	if (keyword(parser, "RETURN"))
	{
		if (close != '}' ||
			(!match_statement && !leading_filter && !leading_for && !leading_call && match->npatterns != 0))
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"GQL EXISTS with RETURN requires braces and an explicit MATCH, if any");
		check_nested_query_context(parser, terminal_order);
		parse_return(parser, match);
		goto next_statements;
	}
	else if (leading_call)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL EXISTS with CALL requires RETURN");
	else if (leading_filter || leading_for)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, leading_filter ?
					"GQL EXISTS with FILTER requires RETURN" : "GQL EXISTS with FOR requires RETURN");
	else if (gql_has_page(&match->initial_page) || match->has_match_pages ||
			 gql_has_page(&match->input_page))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL EXISTS with input paging requires RETURN");
	if (match->projections == NIL && match->return_star_position == 0)
	{
		/* The shorthand rewrites to a nested query in GQL. */
		if (terminal_order || parser->request_syntax)
			check_nested_query_context(&start, terminal_order);
		if (parser->inside_aggregate)
			flag_feature(parser, "PGGQL_AGGREGATE_EXISTS_SHORTHAND", start.start);
		if (match_statement)
			flag_feature(parser, "GQ22", operand_start);
		/* Both forms own a logical TRUE column, even when execution
		 * needs no physical projection for this occurrence. */
		match->implicit_exists_result = true;
		if (exists_shorthand_needs_result(match))
			gql_supply_exists_result(match, expr->position);
	}
	goto done;

next_statements:
	match = parse_exists_next(parser, match, outer_let, ambient_scope);
	expr->exists_match = match;
done:
	/* §24.3 checks the written GPBT before §19.4 SR2 introduces
	 * an implicit MATCH. A graph WHERE sees the complete clause
	 * range; an inline predicate still has an unfinished scope. */
	if (parser->flags && start.match_flag_query && outer_scope.query == start.match_flag_query &&
		(!outer_scope.clause || outer_scope.clause->end > outer_scope.clause->working_end) &&
		!terminal_order && !start.inside_aggregate &&
		outer_let == NIL && !outer_for && parser->flag_scope.query == match &&
		parser->flag_scope.first_match_start && !match->exists_graph_pattern &&
		fixed_child_headings(match))
	{
		GqlExistsHeadingFlag *child = palloc0(sizeof(GqlExistsHeadingFlag));

		child->start = parser->flag_scope.first_match_start;
		child->parent_end = outer_scope.query->npatterns;
		child->condition_scope = outer_scope.clause;
		for (int i = 0; i < match->npatterns; i++)
			child->candidate = collect_yield_pattern_names(&match->patterns[i], child->candidate, true);
		parser->flag_exists_headings = lappend(parser->flag_exists_headings, child);
	}
	if (match->quantified || gql_has_path_selection(match))
		check_legacy_filter_limit(parser, first_filter);
	flag_group_aggregates(parser);
	parser->exists_depth--;
	parser->let_bindings = outer_let;
	parser->for_table_var = outer_for;
	parser->match_property_map = outer_property_map;
	parser->flag_scope = outer_scope;
	parser->graph_flag_query = outer_graph_flag_query;
	/* Nested patterns contribute no headings to the enclosing MATCH. */
	parser->match_flag_query = start.match_flag_query;
	parser->yield_input_scope = yield_scope.outer;
	match->procedure_start = operand_start;
	match->procedure_bytes = parser->start - operand_start;
	parser->nexists += Max(1, match->npatterns + 2 * match->written_edges);
	match->exists_bodies = parser->nexists - start.nexists;
	expect_token(parser, close);
	return expr;
}

static void
save_chained_match(GqlParser *parser, GqlQuery *query, bool optional)
{
	int			first = query->nmatch_clauses == 0 ? 0 :
		query->match_clauses[query->nmatch_clauses - 1].end;

	if (!parser->request_syntax && parser->flags == NULL && (query->quantified || gql_has_path_selection(query)))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL MATCH chains require fixed, non-selective patterns");
	for (int i = first; i < query->npatterns; i++)
		for (int j = 0; j <= query->patterns[i].nedges; j++)
			if (query->patterns[i].nodes[j].aliases != NIL)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"GQL MATCH chains do not support co-located node aliases");
	Assert(first < query->npatterns && query->nmatch_clauses < query->npatterns);
	if (query->nmatch_clauses == query->match_clause_capacity)
	{
		if (query->match_clauses == NULL)
		{
			query->match_clause_capacity = 1;
			query->match_clauses = palloc(sizeof(GqlMatchClause));
		}
		else
		{
			query->match_clause_capacity *= 2;
			query->match_clauses = repalloc_array(query->match_clauses, GqlMatchClause, query->match_clause_capacity);
		}
	}
	query->match_clauses[query->nmatch_clauses++] = (GqlMatchClause) {
		.end = query->npatterns,
		.mode = query->match_mode,
		.where = query->where,
		.optional = optional
	};
	query->optional_chain |= optional;
	query->match_mode = GQL_MATCH_UNSPECIFIED;
	query->where = NULL;
}

static void
check_request_input_page_continuation(GqlParser *parser)
{
	if (keyword(parser, "WHERE"))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "a GQL WHERE clause cannot follow input paging");

	/* Continue this ambient statement; an EXISTS or SELECT subquery cannot become a write. */
	if (keyword(parser, "OPTIONAL"))
	{
		GqlParser	next = *parser;

		next_token(&next);
		if (keyword(&next, "CALL"))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "GQL OPTIONAL CALL is not supported");
		if (keyword(&next, "MATCH") || next.token == '{' || next.token == '(')
			return;
	}
	else if (keyword(parser, "RETURN") || keyword(parser, "MATCH") ||
			 keyword(parser, "FINISH") || keyword(parser, "FILTER") ||
			 keyword(parser, "LET") || keyword(parser, "FOR") || keyword(parser, "CALL") ||
			 (parser->exists_depth == 0 && starts_primitive_data_modifying_statement(parser)))
		return;

	parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected GQL RETURN after input paging");
}

static bool
literal_order_only(const GqlPageClause *page)
{
	ListCell   *cell;

	if (page->offset != NULL || page->limit != NULL || page->order_by == NIL)
		return false;
	foreach(cell, page->order_by)
	{
		const GqlOrderKey *key = lfirst(cell);
		const GqlScalarExpr *scalar = key->expr->compound;
		const GqlValue *value;

		if (key->expr->kind != GQL_EXPR_COMPOUND || scalar->kind != GQL_SCALAR_LITERAL)
			return false;
		value = &scalar->value;
		if (value->parameter != NULL || value->bound_parameter || value->session_user ||
			(value->literal == NULL && value->string_scalar == NULL &&
			 !value->approximate && !value->boolean_null))
			return false;
	}
	return true;
}

static void
parse_page_sequence(GqlParser *parser, GqlPageClause *page, const GqlQuery *query, bool batch)
{
	GqlPageClause *first = page;
	GqlQuotedMatchScope scope = {.query = query, .outer = parser->quoted_match_scope};
	bool		request = parser->request_syntax || parser->flags != NULL;
	bool		fixed_match = request && query != NULL && !query->is_select &&
		!query->quantified && !gql_has_path_selection(query);
	bool		previous_literal_order = false;
	const GqlOrderKey *previous_property_order = NULL;
	const char *overflow = NULL;
	int			nstages = 1;

	if (query != NULL && request)
		parser->quoted_match_scope = &scope;
	parse_page_clause(parser, page, true, query);
	while (starts_page_clause(parser))
	{
		GqlPageClause next = {0};
		const char *start = parser->start;
		bool		literal_order;
		const GqlOrderKey *property_order;

		if (!request && nstages == GQL_QUERY_MAX_INPUT_STAGES)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL input paging stages");
		parse_page_clause(parser, &next, true, query);
		literal_order = request && literal_order_only(&next);
		property_order = fixed_match ? plain_property_order(&next) : NULL;
		/* Keep the first two stages for checks that distinguish a sequence.
		 * Literal keys leave all rows as peers. Identical direct property keys
		 * read the same working-row fields, with no second dereference or scan. */
		if ((literal_order && previous_literal_order) ||
			same_property_order(previous_property_order, property_order))
		{
			/* Each statement consumes at least one token of the bounded input. */
			page->statements++;
			list_free_deep(next.order_by);
			continue;
		}
		if (nstages == GQL_QUERY_MAX_INPUT_STAGES)
		{
			if (!batch || (query != NULL && !fixed_match))
			{
				GqlParser location = *parser;

				location.start = start;
				parse_error(&location, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL input paging stages");
			}
			overflow = start;
		}
		nstages++;
		page->next = palloc(sizeof(GqlPageClause));
		page = page->next;
		*page = next;
		previous_literal_order = literal_order;
		previous_property_order = property_order;
	}
	if (parser->request_syntax && fixed_match && first->next != NULL)
		check_request_input_page_continuation(parser);
	if (overflow != NULL && query != NULL &&
		!keyword(parser, "RETURN") && !keyword(parser, "MATCH") && !keyword(parser, "OPTIONAL"))
	{
		GqlParser location = *parser;

		location.start = overflow;
		parse_error(&location, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL input paging stages");
	}
	parser->quoted_match_scope = scope.outer;
	inspect_input_aggregates(parser, first);
}

static GqlScalarExpr *parse_scalar_expr(GqlParser *parser, int depth, int min_precedence, GqlScalarContext context);

/* Defer until FROM and enclosing SELECT scopes are complete. */
static void
remember_ordinary_aggregate(GqlParser *parser, const GqlExpr *expr, bool legacy)
{
	GqlOrdinaryAggregate *pending = palloc_object(GqlOrdinaryAggregate);

	pending->owner = parser->flag_scope.query;
	pending->expr = expr;
	pending->legacy = legacy;
	parser->ordinary_aggregates = lappend(parser->ordinary_aggregates, pending);
}

/* LET definitions can be unused, and constructors can be folded before
 * the projection walk. Remember the lexical scope even in those cases.
 * A nested query gets a fresh scope in enter_query_scope(). */
static GqlScalarExpr *
parse_ordinary_value(GqlParser *parser, int depth, GqlScalarContext context)
{
	bool		saved = parser->flag_scope.ordinary_value;
	GqlScalarExpr *expr;

	parser->flag_scope.ordinary_value = true;
	expr = parse_scalar_expr(parser, depth, 1, context);
	parser->flag_scope.ordinary_value = saved;
	/* Record inner definitions and constructor items too. An unused
	 * initializer can disappear during scalar expansion or folding. */
	if (parser->let_inputs != NULL)
		*parser->let_inputs = lappend(*parser->let_inputs, expr);
	return expr;
}

static bool compatible_let_input(const GqlParser *parser, const GqlQuery *query,
								 const GqlScalarExpr *value, GqlValueType **target);

static GqlScalarExpr *
apply_let_type(const GqlParser *parser, const GqlQuery *query, GqlScalarExpr *value,
			   GqlTypeTest *test, const char *name)
{
	GqlValueType *target = predicate_type(test->mask, test->limits, test->not_null);
	GqlScalarExpr *result;
	ListCell   *cell;

	if (parser->request_syntax && query && query->select_input &&
		!compatible_let_input(parser, query, value, &target))
		ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
						errmsg("incompatible GQL assignment to LET variable \"%s\"", name),
						gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
	result = gql_assign_let_value(value, target, name);

	/* Scalar bounds are applied by the conversion itself. Object checks
	 * need the live referent after graph resolution. */
	foreach(cell, test->limits)
		if (((GqlTypedLimit *) lfirst(cell))->reference || ((GqlTypedLimit *) lfirst(cell))->table)
			break;
	if (test->not_null || cell)
		result->assignment_test = gql_compile_type_test(target);
	return result;
}

static char *table_token(void);

/* A LET expands into copies of its scalar expression. Give each table
 * literal an identity before copying so each use sees that binding. */
static void
bind_let_tables(GqlScalarExpr *expr)
{
	if (!expr)
		return;
	check_stack_depth();
	if (expr->table_body)
		ereport(ERROR, (errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						errmsg("a LET binding cannot materialize a queried TABLE")));
	if (expr->kind == GQL_SCALAR_LITERAL && expr->object_family == GQL_TYPED_TABLE &&
		expr->value.literal && JB_ROOT_COUNT(expr->value.literal) == 2)
	{
		JsonbValue	id = {.type = jbvString};

		expr->table_binding = true;
		id.val.string.val = table_token();
		id.val.string.len = strlen(id.val.string.val);
		expr->value.literal = DatumGetJsonbP(DirectFunctionCall2(jsonb_concat,
											 JsonbPGetDatum(expr->value.literal),
											 JsonbPGetDatum(JsonbValueToJsonb(&id))));
	}
	bind_let_tables(expr->left);
	bind_let_tables(expr->right);
	bind_let_tables(expr->otherwise);
}

static void
parse_let_statement(GqlParser *parser, GqlQuery *query)
{
	List	   *incoming = NIL;
	List	   *pending = NIL;
	List	   *names = NIL;
	List	   *inputs = NIL;
	List	  **saved_inputs = parser->let_inputs;
	const char *start = parser->start;
	bool		simultaneous = parser->request_syntax || parser->flags != NULL;

	for (int i = 0; i < query->npatterns; i++)
		incoming = collect_yield_pattern_names(&query->patterns[i], incoming, false);
	if (simultaneous)
	{
		ListCell   *cell;

		if (query->select_input)
			foreach(cell, query->select_input->projections)
			{
				const GqlExpr *proj = lfirst(cell);
				char	   *field = proj->alias ? proj->alias : proj->variable;

				if (field != NULL)
					incoming = lappend(incoming, field);
			}
		parser->let_inputs = &inputs;
	}
	flag_feature(parser, "GQ09", parser->start);
	next_token(parser);
	for (;;)
	{
		char	   *name;
		GqlScalarExpr *val;
		GqlLetBinding *b;
		GqlTypeTest *target = NULL;

		name = variable_identifier(parser, NULL);
		if (find_let_binding(parser, name) != NULL || binding_name_in_list(name, incoming) ||
			binding_name_in_list(name, names))
			parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						"duplicate GQL LET variable");
		if (keyword(parser, "TYPED") || parser->token == TOKEN_TYPED)
		{
			next_token(parser);
			target = parse_nested_type_test(parser, false, "unsupported GQL value type in LET");
		}
		expect_token(parser, '=');
		val = parse_ordinary_value(parser, 0, GQL_SCALAR_RESULT);
		b = palloc0(sizeof(GqlLetBinding));
		b->name = name;
		b->owner = query;
		query->let_names = lappend(query->let_names, name);
		b->value = !target || parser->flags ? val : apply_let_type(parser, query, val, target, name);
		/* §21.2 SR 67. An inferred declaration fixes the type at the
		 * binding site, before a reference is replaced by a copy. */
		if (!target && parser->request_syntax && !parser->flags)
			b->value->default_null_type = true;
		if (parser->table_marker && *parser->table_marker)
			bind_let_tables(b->value);
		/* §14.7 SR12 (Cor.1). Each initializer sees only the incoming
		 * bindings. The legacy SQL bridges expand successive aliases. */
		if (simultaneous)
		{
			pending = lappend(pending, b);
			names = lappend(names, name);
		}
		else
			parser->let_bindings = lappend(parser->let_bindings, b);
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	if (pending != NIL)
	{
		GqlBindingSearch search = {.test = binding_name_in_list, .context = names,
			.descend = true, .select_scope = true, .unpublished = true};
		ListCell   *cell;

		/* Validate even unused initializers before exposing the new fields. */
		parser->let_inputs = saved_inputs;
		foreach(cell, inputs)
		{
			if (scalar_references_binding(lfirst(cell), &search))
			{
				GqlParser	location = *parser;

				location.start = start;
				parse_error(&location, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
							"GQL LET initializer references a variable defined by the same statement");
			}
		}
		/* A scalar VALUE procedure can discard an entire local LET.
		 * Its non-local dependencies still belong to the outer scope. */
		if (saved_inputs && query->npatterns == 0 && !query->select_input)
			*saved_inputs = list_concat(*saved_inputs, inputs);
		list_free(inputs);
		/* A nested procedure saves its parent's list by reference. */
		if (parser->let_bindings != NIL &&
			((GqlLetBinding *) llast(parser->let_bindings))->owner != query)
			parser->let_bindings = list_copy(parser->let_bindings);
		parser->let_bindings = list_concat(parser->let_bindings, pending);
		list_free(pending);
		list_free(names);
	}
	list_free(incoming);
}

static GqlQuery *
find_table_var_query(const GqlParser *parser, const char *name)
{
	ListCell   *cell;

	foreach(cell, parser->table_vars)
	{
		const GqlTableVarBinding *b = lfirst(cell);

		if (strcmp(b->name, name) == 0)
			return b->query;
	}
	return NULL;
}

static void
append_ordinality_projection(GqlQuery *row_q, const char *ord_var, bool is_offset, int idx)
{
	GqlExpr    *ord_proj = palloc0(sizeof(GqlExpr));
	GqlScalarExpr *ord_scalar = palloc0(sizeof(GqlScalarExpr));
	GqlScalarExpr *ord_cast = palloc0(sizeof(GqlScalarExpr));
	JsonbValue	jbv;

	jbv.type = jbvNumeric;
	jbv.val.numeric = int64_to_numeric(is_offset ? idx : (idx + 1));
	ord_scalar->kind = GQL_SCALAR_LITERAL;
	ord_scalar->value.literal = JsonbValueToJsonb(&jbv);
	ord_cast->kind = GQL_SCALAR_CAST;
	ord_cast->type = INT8OID;
	ord_cast->left = ord_scalar;
	ord_proj->kind = GQL_EXPR_COMPOUND;
	ord_proj->compound = ord_cast;
	ord_proj->alias = pstrdup(ord_var);
	row_q->projections = lappend(row_q->projections, ord_proj);
}

/* §14.2. The top-level and nested forms have the same conformance rules. */
static GqlCompositeOp
parse_query_conjunction(GqlParser *parser, List *steps)
{
	const char *start = parser->start;
	GqlCompositeOp op;

	if (keyword(parser, "OTHERWISE"))
	{
		flag_feature(parser, "GQ02", start);
		next_token(parser);
		op = GQL_COMPOSITE_OTHERWISE;
	}
	else
	{
		bool		is_union = keyword(parser, "UNION");
		bool		is_except = keyword(parser, "EXCEPT");
		bool		all;

		Assert(is_union || is_except || keyword(parser, "INTERSECT"));
		next_token(parser);
		all = keyword(parser, "ALL");
		if (is_union && keyword(parser, "MAX"))
		{
			flag_feature(parser, "PGGQL_UNION_MAX", start);
			next_token(parser);
			op = GQL_COMPOSITE_UNION_MAX;
		}
		else
		{
			if (keyword(parser, "DISTINCT"))
				parser->norder_ref_restrictions++;
			if (all || keyword(parser, "DISTINCT"))
				next_token(parser);
			if (is_union)
			{
				flag_feature(parser, "GQ03", start);
				op = all ? GQL_COMPOSITE_UNION_ALL : GQL_COMPOSITE_UNION_DISTINCT;
			}
			else if (is_except)
			{
				flag_feature(parser, "GQ04", start);
				if (all)
					flag_feature(parser, "GQ05", start);
				op = all ? GQL_COMPOSITE_EXCEPT_ALL : GQL_COMPOSITE_EXCEPT_DISTINCT;
			}
			else
			{
				flag_feature(parser, "GQ06", start);
				if (all)
					flag_feature(parser, "GQ07", start);
				op = all ? GQL_COMPOSITE_INTERSECT_ALL : GQL_COMPOSITE_INTERSECT_DISTINCT;
			}
		}
	}
	/* The default quantifier is DISTINCT. Mixing conjunctions is an extension. */
	if (steps != NIL && ((GqlCompositeStep *) linitial(steps))->op != op)
		flag_feature(parser, "PGGQL_MIXED_QUERY_CONJUNCTIONS", start);
	return op;
}

static void stage_call_match(GqlParser *parser, GqlQuery *body);
static bool starts_local_variable_definition(GqlParser *parser);

/* §§9.2, 15.2. NEXT changes the working table, not the procedure's
 * imported record. Evaluate the preceding statement with the same
 * imports, then combine its projected result with that single record.
 * The same disjoint-name checks and correlated plan as CALL apply. */
static GqlQuery *
inline_next_input(GqlParser *parser, GqlQuery *body)
{
	GqlQuery   *input = new_query();
	GqlInlineCall *call = palloc0_object(GqlInlineCall);

	call->position = expression_position(parser);
	call->body = body;
	call->result = keyword(parser, "YIELD") ? apply_yield_clause(parser, body) : body;
	input->source = body->source;
	input->exists_depth = body->exists_depth;
	input->call_input = true;
	input->inline_call = call;
	input->projections = list_copy(call->result->projections);
	return input;
}

/* §9.2 SR5–7 and 12. A statement block chooses a single query form.
 * An earlier statement's locals never become declarations in the next. */
static void
parse_inline_branch(GqlParser *parser, GqlQuery *query, const GqlQuery *first,
					const GqlQuery *boundary, List *fixed_names)
{
	ListCell   *cell;

	if (first && !parser->flags && query != first && starts_local_variable_definition(parser))
		parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
					"GQL procedure-local declarations must precede the statement block");
	parse_ambient_query(parser, query, false);
	if (!first || parser->flags)
		return;
	if (query != first)
	{
		bool		focused = query->use_graph || query->use_home_graph || query->use_current_position;
		bool		initial = first->use_graph || first->use_home_graph || first->use_current_position;

		if (query->is_select != first->is_select || focused != initial)
			parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						"incompatible GQL statement forms within an inline procedure");
	}
	if (boundary)
	{
		const GqlQuery *input = query->select_input;

		while (input && input != boundary)
			input = input->select_input;
		if (!input)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"this GQL source would discard the input of an inline NEXT");
	}
	if (fixed_names == NIL)
		return;
	/* Check procedure-local VALUE declarations against the actual imported
	 * columns once the planner has expanded any implicit headings. */
	query->let_names = list_concat_copy(query->let_names, fixed_names);
	foreach(cell, query->projections)
	{
		const GqlExpr *field = lfirst(cell);
		const char *name = field->alias;

		if (!name && field->kind == GQL_EXPR_VARIABLE)
			name = field->variable;
		if (!query->is_select && name && binding_name_in_list(name, fixed_names))
			parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						"GQL RETURN name conflicts with a procedure-local variable");
	}
}

static GqlQuery *
parse_inline_block(GqlParser *parser, bool procedure, GqlInlineCall *call, bool staged)
{
	/*
	 * Parse a brace-delimited or parenthesized inline GQL subquery block,
	 * preserving and restoring outer lexical scopes for LET bindings,
	 * working table aliases, and feature flag tracking.
	 */
	GqlQuery   *sub = new_query();
	GqlQuery   *first = sub;
	GqlQuery   *boundary = NULL;
	List	   *fixed;
	List	   *fixed_names = NIL;
	List	   *saved_let = parser->let_bindings;
	List	   *saved_tables = parser->table_vars;
	const char *saved_for_var = parser->for_table_var;
	bool		saved_prop_map = parser->match_property_map;
	GqlFlagQueryScope saved_scope = parser->flag_scope;

	check_stack_depth();
	if (parser->exists_depth >= GQL_QUERY_MAX_SCALAR_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL subquery nesting exceeds 32 levels");
	sub->exists_depth = ++parser->exists_depth;
	sub->source = parser->source;
	parser->match_property_map = false;
	enter_query_scope(parser, sub);
	expect_token(parser, '{');
	if (procedure)
		parser->let_bindings = list_copy(saved_let);
	parse_procedure_definitions(parser, call);
	fixed = procedure ? list_copy(parser->let_bindings) : NIL;
	if (procedure && !parser->flags)
	{
		ListCell   *cell;

		foreach(cell, fixed)
		{
			const GqlLetBinding *binding = lfirst(cell);

			if (binding_name_in_list(binding->name, fixed_names))
				parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
							"duplicate GQL procedure-local variable");
			fixed_names = lappend(fixed_names, binding->name);
		}
	}
	for (;;)
	{
		parse_inline_branch(parser, sub, procedure ? first : NULL, boundary, fixed_names);
		while (keyword(parser, "OTHERWISE") || keyword(parser, "UNION") ||
			   keyword(parser, "EXCEPT") || keyword(parser, "INTERSECT"))
		{
			GqlQuery   *rhs = new_query();
			GqlCompositeStep *step = palloc0(sizeof(GqlCompositeStep));

			step->op = parse_query_conjunction(parser, sub->composite_steps);
			rhs->source = parser->source;
			rhs->exists_depth = parser->exists_depth;
			if (procedure)
				parser->let_bindings = list_copy(fixed);
			if (boundary)
			{
				boundary->inline_call->shared_sql = "";
				rhs->next_input = true;
				rhs->select_input = boundary;
			}
			enter_query_scope(parser, rhs);
			parse_inline_branch(parser, rhs, procedure ? first : NULL, boundary, fixed_names);
			step->right = rhs;
			sub->composite_steps = lappend(sub->composite_steps, step);
		}
		if (sub == first && call && (staged || call->locals))
			stage_call_match(parser, sub);
		if (!procedure || !keyword(parser, "NEXT"))
			break;
		flag_feature(parser, "GQ20", parser->start);
		next_token(parser);
		{
			GqlQuery   *rhs = new_query();

			rhs->source = parser->source;
			rhs->exists_depth = parser->exists_depth;
			boundary = inline_next_input(parser, sub);
			rhs->select_input = boundary;
			rhs->next_input = true;
			parser->let_bindings = list_copy(fixed);
			parser->for_table_var = NULL;
			parser->match_property_map = false;
			enter_query_scope(parser, rhs);
			sub = rhs;
		}
	}
	expect_token(parser, '}');
	parser->exists_depth--;
	parser->let_bindings = saved_let;
	parser->table_vars = saved_tables;
	parser->for_table_var = saved_for_var;
	parser->match_property_map = saved_prop_map;
	parser->flag_scope = saved_scope;
	return sub;
}

static GqlQuery *
parse_inline_subquery_block(GqlParser *parser)
{
	return parse_inline_block(parser, false, NULL, false);
}

static bool
use_session_object(const GqlParser *parser)
{
	return parser->request_syntax && parser->flags == NULL &&
		parser->token == TOKEN_PARAMETER && parser->start[1] != '$' &&
		(!parser->bound_parameters || !hash_search(parser->bound_parameters, parser->text, HASH_FIND, NULL));
}

static const char *
session_graph_name(GqlParser *parser)
{
	GqlGraphRef ref = {.auth_role = GetSessionUserId()};

	if (use_session_object(parser))
		ref.session_graph = gql_session_graph_parameter(parser->text);
	if (!OidIsValid(ref.session_graph.metadata))
		parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION, "expected a GQL session graph parameter");
	gql_resolve_session_graph(&ref);
	return ref.name;
}

static Jsonb *
session_table(GqlParser *parser)
{
	GqlValue	value = {0};

	if (!use_session_object(parser) || !gql_session_value(parser->text, &value) ||
		!value.literal || !JB_ROOT_IS_ARRAY(value.literal) || JB_ROOT_IS_SCALAR(value.literal))
		parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION, "expected a GQL session table parameter");
	return value.literal;
}

/* Reconstruct a constant projection from the stored row. Never reparse
 * parameter data or interpolate it into SQL. */
static GqlQuery *
session_table_input(GqlParser *parser)
{
	GqlQuery   *row = new_query();
	Jsonb	   *table = session_table(parser);
	JsonbIterator *it = JsonbIteratorInit(&table->root);
	JsonbValue	value;
	JsonbIteratorToken tok;

	row->source = parser->source;
	while ((tok = JsonbIteratorNext(&it, &value, false)) != WJB_DONE)
	{
		if (tok == WJB_KEY)
		{
			GqlExpr    *proj = palloc0(sizeof(GqlExpr));
			GqlScalarExpr *literal = palloc0(sizeof(GqlScalarExpr));

			proj->alias = pnstrdup(value.val.string.val, value.val.string.len);
			if (JsonbIteratorNext(&it, &value, false) != WJB_VALUE)
				elog(ERROR, "invalid GQL session table row");
			literal->kind = GQL_SCALAR_LITERAL;
			literal->request_semantics = true;
			literal->value.literal = JsonbValueToJsonb(&value);
			proj->kind = GQL_EXPR_COMPOUND;
			proj->compound = literal;
			row->projections = lappend(row->projections, proj);
		}
	}
	return row;
}

static void stage_call_let(GqlParser *parser, GqlQuery *query);
static void record_queried_table(GqlParser *parser, GqlScalarExpr *expr,
								 GqlQuery *owner, GqlQuery *body);

static bool
starts_list_for(GqlParser *parser)
{
	GqlParser	next = *parser;

	if (!keyword(parser, "FOR"))
		return false;
	next_token(&next);
	if (!name_token(&next))
		return false;
	next_token(&next);
	if (!keyword(&next, "IN"))
		return false;
	next_token(&next);
	return next.token == '[' || keyword(&next, "LIST");
}

/* Preserve individual column projection for a single literal row. */
static bool
for_constant_table(const GqlQuery *query)
{
	ListCell   *cell;

	if (query->npatterns || query->select_input || query->select_where ||
		query->return_star_position || gql_has_page(&query->result_page) ||
		gql_has_page(&query->input_page))
		return false;
	foreach(cell, query->projections)
	{
		const GqlExpr *field = lfirst(cell);
		const GqlScalarExpr *value = field->kind == GQL_EXPR_COMPOUND ? field->compound : NULL;

		while (value && value->kind == GQL_SCALAR_CAST)
			value = value->left;
		if (!value || value->kind != GQL_SCALAR_LITERAL || value->object_family ||
			value->value.bound_parameter || value->value.parameter || value->value.session_user)
			return false;
	}
	return query->projections != NIL;
}

static void
parse_for_statement(GqlParser *parser, GqlQuery *query, bool after_filter)
{
	/*
	 * Parse a GQL FOR statement over a list value expression or binding
	 * table source, including optional WITH ORDINALITY or WITH OFFSET
	 * companion variables, and attach the unnest stage to the query.
	 */
	const char *for_start = parser->start;
	char	   *item_var;
	char	   *ord_var = NULL;
	bool		is_offset = false;
	List	   *elements = NIL;
	GqlQuery   *first_row = NULL;
	int			idx = 0;
	ListCell   *cell;

	bool		empty = false;
	bool		list = (parser->request_syntax || parser->flags) && starts_list_for(parser);
	bool		correlate = list && !parser->flags;

	if (query->npatterns != 0 || (query->has_for_statement && !list))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL FOR statements after MATCH or another FOR are not supported");
	if (correlate)
		stage_call_let(parser, query);
	query->has_for_statement = true;
	next_token(parser);
	item_var = variable_identifier(parser, NULL);
	expect_keyword(parser, "IN");
	if (keyword(parser, "BINDING") || keyword(parser, "TABLE") || parser->token == '{' ||
		parser->token == TOKEN_PARAMETER ||
		(parser->token == TOKEN_IDENTIFIER && !keyword(parser, "LIST")))
	{
		GqlQuery   *sub = NULL;
		GqlQuery   *queried = NULL;
		const char *reference = NULL;
		const char *table_kw_start = parser->start;
		bool		had_table_kw = keyword(parser, "BINDING") || keyword(parser, "TABLE");

		flag_feature(parser, "GQ23", for_start);
		if (keyword(parser, "BINDING"))
		{
			next_token(parser);
			expect_keyword(parser, "TABLE");
		}
		else if (keyword(parser, "TABLE"))
			next_token(parser);
		if (parser->token == '{')
		{
			/* Here TABLE is a FOR item source under GQ23. */
			sub = parse_inline_subquery_block(parser);
			if (had_table_kw && parser->request_syntax && !parser->flags &&
				!parser->exists_depth && parser->table_marker &&
				!parser->let_bindings && !parser->table_vars &&
				!after_filter && !query->select_input && !gql_has_page(&query->initial_page) &&
				sub->mutation == GQL_MUTATION_NONE && !sub->composite_steps &&
				!sub->quantified && !gql_has_path_selection(sub) &&
				!gql_has_page(&sub->initial_page) && !for_constant_table(sub))
			{
				queried = sub;
				sub = NULL;
			}
		}
		else if (parser->token == TOKEN_PARAMETER)
		{
			flag_feature(parser, "GQ10", for_start);
			flag_feature(parser, "GE02", had_table_kw ? table_kw_start : parser->start);
			flag_feature(parser, "GE05", parser->start);
			if (parser->start[1] == '$')
				flag_feature(parser, "GE08", parser->start);
			sub = parser->flags ? new_query() : session_table_input(parser);
			sub->source = parser->source;
			next_token(parser);
		}
		else
		{
			bool		explicit_variable = had_table_kw && keyword(parser, "VARIABLE");
			char	   *tvar;

			if (explicit_variable)
				next_token(parser);
			tvar = variable_identifier(parser, NULL);
			if (!explicit_variable)
				sub = find_table_var_query(parser, tvar);
			if (!sub && query->next_input && query->select_input &&
				!parser->exists_depth && (parser->request_syntax || parser->flags))
			{
				if (had_table_kw)
					flag_feature(parser, "GE02", table_kw_start);
				reference = tvar;
			}
			if (!sub && !reference)
			{
				if (!parser->flags)
					parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
								"unresolved GQL binding table");
				sub = new_query();
				sub->source = parser->source;
			}
		}
		if (keyword(parser, "WITH"))
		{
			next_token(parser);
			if (keyword(parser, "ORDINALITY"))
			{
				flag_feature(parser, "GQ11", parser->start);
				is_offset = false;
				next_token(parser);
			}
			else if (keyword(parser, "OFFSET"))
			{
				flag_feature(parser, "GQ24", parser->start);
				is_offset = true;
				next_token(parser);
			}
			else
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"expected ORDINALITY or OFFSET after WITH in GQL FOR");
			if (strcmp(parser->text, item_var) == 0)
				parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
							"duplicate GQL FOR variable");
			ord_var = variable_identifier(parser, NULL);
			if (sub && sub->projections != NIL)
			{
				int			ord_idx = 0;

				append_ordinality_projection(sub, ord_var, is_offset, ord_idx++);
				foreach(cell, sub->composite_steps)
				{
					GqlCompositeStep *step = lfirst(cell);

					append_ordinality_projection(step->right, ord_var, is_offset, ord_idx++);
				}
			}
		}
		if (reference || queried)
		{
			GqlQuery   *input = new_query();

			input->source = parser->source;
			input->select_input = query->select_input;
			input->next_input = reference != NULL;
			if (queried)
			{
				GqlQuery   *producer = new_query();
				GqlExpr    *field = palloc_object(GqlExpr);
				GqlScalarExpr *table = make_scalar_expr(parser, GQL_SCALAR_LITERAL, GQL_SCALAR_RESULT);

				producer->source = parser->source;
				record_queried_table(parser, table, producer, queried);
				*field = (GqlExpr) {.kind = GQL_EXPR_COMPOUND, .alias = GQL_PRIVATE_PREFIX "for_table",
					.compound = table, .position = source_position(parser, for_start)};
				producer->projections = list_make1(field);
				input->select_input = producer;
			}
			input->for_table = palloc_object(GqlForTable);
			*input->for_table = (GqlForTable) {
				.reference = reference, .item = item_var, .ordinal = ord_var,
				.is_offset = is_offset, .position = source_position(parser, for_start)
			};
			query->select_input = input;
			parser->for_table_var = NULL;
			return;
		}
		parser->for_table_var = item_var;
		if (sub->projections != NIL)
			query->select_input = sub;
		return;
	}
	flag_feature(parser, "GQ10", for_start);
	if (keyword(parser, "LIST"))
		next_token(parser);
	if (parser->token != '[')
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL FOR requires a list constructor");
	flag_feature(parser, "GV50", parser->start);
	next_token(parser);
	if (parser->token == ']')
	{
		GqlScalarExpr *placeholder;

		if (!correlate && !parser->flags)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL FOR empty list constructor is not supported");
		/* §20.17 SR3b. A zero-row projection still supplies the
		 * element and position headings for the following statements. */
		placeholder = make_scalar_expr(parser, GQL_SCALAR_LITERAL, GQL_SCALAR_RESULT);
		placeholder->declared_type = gql_value_type(GQL_TYPED_NULL, false);
		elements = list_make1(placeholder);
		empty = true;
	}
	while (!empty)
	{
		GqlScalarExpr *elem = parse_ordinary_value(parser, 0, GQL_SCALAR_RESULT);

		elements = lappend(elements, elem);
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	expect_token(parser, ']');
	if (keyword(parser, "WITH"))
	{
		next_token(parser);
		if (keyword(parser, "ORDINALITY"))
		{
			flag_feature(parser, "GQ11", parser->start);
			is_offset = false;
			next_token(parser);
		}
		else if (keyword(parser, "OFFSET"))
		{
			flag_feature(parser, "GQ24", parser->start);
			is_offset = true;
			next_token(parser);
		}
		else
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"expected ORDINALITY or OFFSET after WITH in GQL FOR");
		if (strcmp(parser->text, item_var) == 0)
			parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						"duplicate GQL FOR variable");
		ord_var = variable_identifier(parser, NULL);
	}
	foreach(cell, elements)
	{
		GqlScalarExpr *elem = lfirst(cell);
		GqlQuery   *row_q = new_query();
		GqlExpr    *item_proj = palloc0(sizeof(GqlExpr));

		row_q->source = parser->source;
		if (correlate)
			row_q->exists_depth = query->exists_depth;
		if (empty)
			row_q->result_page.limit = palloc0_object(GqlPageCount);
		if (elem->kind == GQL_SCALAR_REFERENCE && !elem->nested_value_expression)
		{
			*item_proj = *elem->reference;
			item_proj->alias = pstrdup(item_var);
		}
		else
		{
			item_proj->kind = GQL_EXPR_COMPOUND;
			item_proj->compound = elem;
			item_proj->position = elem->position;
			item_proj->alias = pstrdup(item_var);
		}
		row_q->projections = list_make1(item_proj);
		if (ord_var != NULL)
			append_ordinality_projection(row_q, ord_var, is_offset, idx);
		if (first_row == NULL)
			first_row = row_q;
		else
		{
			GqlCompositeStep *step = palloc0(sizeof(GqlCompositeStep));

			/* A FOR list is not a query conjunction (§14.2). */
			step->op = GQL_COMPOSITE_NONE;
			step->right = row_q;
			first_row->composite_steps = lappend(first_row->composite_steps, step);
		}
		idx++;
	}
	/* §14.8 GR2. Evaluate the list for each incoming occurrence
	 * and append every element to that row. Reuse the correlated
	 * single-record input and disjoint output checks of inline CALL. */
	if (correlate && (query->select_input || query->exists_depth))
	{
		GqlQuery   *output = new_query();

		output->source = parser->source;
		output->exists_depth = query->exists_depth;
		output->select_input = query->select_input;
		output->inline_call = palloc0_object(GqlInlineCall);
		output->inline_call->body = output->inline_call->result = first_row;
		output->inline_call->list_for = true;
		output->inline_call->position = source_position(parser, for_start);
		if (output->select_input)
		{
			if (list_length(output->select_input->projections) + list_length(first_row->projections) >
				GQL_QUERY_MAX_COLUMNS)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL FOR columns");
			output->projections = list_concat_copy(output->select_input->projections, first_row->projections);
		}
		else
			output->projections = list_copy(first_row->projections);
		query->select_input = output;
	}
	else
		query->select_input = first_row;
}

static bool
starts_call_statement(GqlParser *parser)
{
	if (keyword(parser, "CALL"))
		return true;
	if (keyword(parser, "OPTIONAL"))
	{
		GqlParser	next = *parser;

		next_token(&next);
		return keyword(&next, "CALL");
	}
	return false;
}

/* The actual import columns are known only after planning the caller.
 * Prepare the same identity join as for an input already known to MATCH. */
static void
stage_call_match(GqlParser *parser, GqlQuery *body)
{
	ListCell   *cell;

	check_stack_depth();
	foreach(cell, body->composite_steps)
		stage_call_match(parser, ((GqlCompositeStep *) lfirst(cell))->right);
	while (body->select_input && (body->select_input->call_input || body->select_input->inline_call))
		body = body->select_input;
	if (!body->select_input && body->npatterns && !body->nmatch_clauses && !body->is_select &&
		!body->quantified && !gql_has_path_selection(body) && !body->batched_fixed_match &&
		!parser->nshared_nodes)
	{
		save_chained_match(parser, body, body->optional_match);
		body->optional_match = false;
	}
}

static void project_let_fields(GqlParser *parser, GqlQuery *query, bool fixed_return);

/* §15.2. Import a LET value, not a copy of its initializer: names
 * used to compute it can be absent from the explicit scope clause. */
static void
stage_call_let(GqlParser *parser, GqlQuery *query)
{
	GqlQuery   *input = query->select_input;
	List	   *outer = NIL;
	ListCell   *cell;

	if (!query->let_names)
		return;
	project_let_fields(parser, query, false);
	if (!query->star_values)
		return;
	/* A NEXT heading, unlike a staged MATCH, has already completed
	 * its own projection. A later LET needs a fresh input of its own. */
	if (!input || !input->call_input || input->inline_call)
	{
		input = new_query();
		input->call_input = true;
		input->return_star_position = expression_position(parser);
		input->source = query->source;
		input->exists_depth = query->exists_depth;
		input->select_input = query->select_input;
		input->next_input = query->next_input;
		query->next_input = false;
		query->select_input = input;
	}
	input->let_names = query->let_names;
	input->star_values = query->star_values;
	query->let_names = NIL;
	query->star_values = NIL;
	foreach(cell, parser->let_bindings)
		if (((const GqlLetBinding *) lfirst(cell))->owner != query)
			outer = lappend(outer, lfirst(cell));
	parser->let_bindings = outer;
}

static void
parse_call_statement(GqlParser *parser, GqlQuery *query)
{
	/*
	 * Parse an inline or named CALL procedure statement (with optional
	 * OPTIONAL modifier, variable scope clause, and YIELD item list) and
	 * integrate its exported bindings into the enclosing query pipeline.
	 */
	bool		optional = false;
	const char *call_start;

	if (keyword(parser, "OPTIONAL"))
	{
		optional = true;
		next_token(parser);
	}
	call_start = parser->start;
	expect_keyword(parser, "CALL");
	if (parser->token == '(' || parser->token == '{')
	{
		GqlQuery   *sub;
		GqlInlineCall *call = NULL;
		List	   *outer_let = NIL;
		List	   *imports = NIL;
		List	   *locals = NIL;
		bool		explicit_scope = parser->token == '(';
		const GqlYieldInputScope *outer_yield = parser->yield_input_scope;
		GqlYieldInputScope yield_scope = {.query = explicit_scope ? NULL : query,
			.outer = explicit_scope ? NULL : outer_yield};

		flag_feature(parser, "GP01", call_start);
		/* Do not impose execution-time name checks on the feature
		 * scanner or change the legacy SQL interface. */
		if (parser->request_syntax && !parser->flags)
		{
			stage_call_let(parser, query);
			outer_let = parser->let_bindings;
			call = palloc0_object(GqlInlineCall);
			call->position = expression_position(parser);
			call->optional = optional;
			call->explicit_scope = explicit_scope;
			call->implicit_scope = !explicit_scope;
		}
		if (parser->token == '(')
		{
			flag_feature(parser, "GP03", parser->start);
			next_token(parser);
			if (parser->token != ')')
			{
				for (;;)
				{
					char	   *name = variable_identifier(parser, NULL);

					if (call)
					{
						const GqlLetBinding *binding = find_let_binding(parser, name);

						if (list_length(imports) >= GQL_QUERY_MAX_COLUMNS)
							parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL CALL imports");
						if (binding_name_in_list(name, imports))
							parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
										"duplicate GQL CALL import");
						imports = lappend(imports, name);
						if (binding)
							locals = lappend(locals, unconstify(GqlLetBinding *, binding));
						else
							call->names = lappend(call->names, name);
					}
					else
						imports = lappend(imports, name);
					if (parser->token != ',')
						break;
					next_token(parser);
				}
			}
			expect_token(parser, ')');
			if (call)
				parser->let_bindings = locals;
		}
		else
			flag_feature(parser, "GP02", parser->start);
		yield_scope.imports = imports;
		parser->yield_input_scope = &yield_scope;
		sub = parse_inline_block(parser, call || parser->flags, call,
								 call && (!call->explicit_scope || call->names) &&
								 (query->select_input || parser->exists_depth));
		parser->yield_input_scope = outer_yield;
		list_free(imports);
		if (call)
		{
			GqlQuery   *output = new_query();

			parser->let_bindings = outer_let;
			call->body = sub;
			call->result = keyword(parser, "YIELD") ? apply_yield_clause(parser, sub) : sub;
			output->source = parser->source;
			output->exists_depth = sub->exists_depth;
			output->select_input = query->select_input;
			output->inline_call = call;
			if (output->select_input &&
				list_length(output->select_input->projections) + list_length(call->result->projections) >
				GQL_QUERY_MAX_COLUMNS)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL CALL columns");
			output->projections = list_concat_copy(output->select_input ?
												   output->select_input->projections : NIL,
												   call->result->projections);
			query->select_input = output;
			return;
		}
		if (query->select_input != NULL && sub->select_input == NULL)
		{
			sub->select_input = query->select_input;
			/* A materialized input exposes only its output columns. */
			sub->ambient_query = query->ambient_query;
		}
		if (keyword(parser, "YIELD"))
			sub = apply_yield_clause(parser, sub);
		if (sub->projections != NIL || sub->return_star_position != 0)
			query->select_input = sub;
		return;
	}

	/* Named procedure call: [OPTIONAL] CALL <procedure reference>( [args] ) [YIELD ...] */
	flag_feature(parser, "GP04", call_start);
	while (parser->token == '/' || parser->token == '.' ||
		   keyword(parser, "HOME_SCHEMA") || keyword(parser, "CURRENT_SCHEMA"))
		next_token(parser);
	(void) identifier(parser);
	while (parser->token == '.' || parser->token == '/')
	{
		next_token(parser);
		(void) identifier(parser);
	}
	expect_token(parser, '(');
	if (parser->token != ')')
	{
		for (;;)
		{
			const char *arg_start = parser->start;

			if (keyword(parser, "BINDING") || keyword(parser, "TABLE"))
			{
				flag_feature(parser, "GP14", arg_start);
				if (keyword(parser, "BINDING"))
				{
					next_token(parser);
					expect_keyword(parser, "TABLE");
				}
				else
					next_token(parser);
				if (parser->token == '{')
					(void) parse_inline_subquery_block(parser);
				else if (parser->token == TOKEN_PARAMETER)
					next_token(parser);
				else
					(void) variable_identifier(parser, NULL);
			}
			else if (keyword(parser, "PROPERTY") || keyword(parser, "GRAPH") ||
					 keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH") ||
					 keyword(parser, "HOME_GRAPH") || keyword(parser, "HOME_PROPERTY_GRAPH"))
			{
				flag_feature(parser, "GP15", arg_start);
				if (keyword(parser, "PROPERTY"))
				{
					next_token(parser);
					expect_keyword(parser, "GRAPH");
				}
				else if (keyword(parser, "GRAPH"))
					next_token(parser);
				if (parser->token == '{')
					(void) parse_inline_subquery_block(parser);
				else if (keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH") ||
						 keyword(parser, "HOME_GRAPH") || keyword(parser, "HOME_PROPERTY_GRAPH") ||
						 parser->token == TOKEN_PARAMETER)
					next_token(parser);
				else
					(void) parse_graph_name(parser, false);
			}
			else
				(void) parse_ordinary_value(parser, 0, GQL_SCALAR_RESULT);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
	}
	expect_token(parser, ')');
	if (keyword(parser, "YIELD"))
	{
		next_token(parser);
		for (;;)
		{
			(void) identifier(parser);
			if (keyword(parser, "AS"))
			{
				next_token(parser);
				(void) variable_identifier(parser, NULL);
			}
			if (parser->token != ',')
				break;
			next_token(parser);
		}
	}
	if (parser->flags == NULL)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					optional ? "GQL OPTIONAL CALL is not supported" :
					"GQL named procedure CALL is not supported");
}

static void
parse_let_for_filter_sequence(GqlParser *parser, GqlQuery *query, bool disallow_filter)
{
	GqlPredicate *post_filter = NULL;

	while (keyword(parser, "LET") || keyword(parser, "FOR") || keyword(parser, "FILTER") ||
		   starts_call_statement(parser))
	{
		if (keyword(parser, "LET"))
			parse_let_statement(parser, query);
		else if (keyword(parser, "FOR"))
		{
			if (query->npatterns && (parser->request_syntax || parser->flags) && starts_list_for(parser))
				break;
			parse_for_statement(parser, query, post_filter != NULL);
		}
		else if (starts_call_statement(parser))
		{
			if (parser->request_syntax && !parser->flags && query->npatterns)
				break;
			parse_call_statement(parser, query);
		}
		else
		{
			GqlQuotedMatchScope scope = {.query = query, .outer = parser->quoted_match_scope};
			GqlPredicate *filter;

			flag_feature(parser, "GQ08", parser->start);
			next_token(parser);
			if (keyword(parser, "WHERE"))
				next_token(parser);
			parser->quoted_match_scope = &scope;
			if (parser->flags != NULL)
				parser->flag_scope.predicate_groups = collect_query_groups(query);
			filter = parse_predicate(parser, 0, true);
			parser->quoted_match_scope = scope.outer;
			list_free(parser->flag_scope.predicate_groups);
			parser->flag_scope.predicate_groups = NIL;
			post_filter = post_filter == NULL ? filter :
				gql_combine_predicates(GQL_PREDICATE_AND, post_filter, filter);
		}
	}
	if (post_filter == NULL)
		return;
	/* A terminal FILTER applies to the completed binding table (§16.13).
	 * Folding it into the graph predicate would test candidates discarded by
	 * the identity join and would move it before OPTIONAL null extension. */
	if (query->npatterns == 0 ||
		(keyword(parser, "RETURN") && query->select_input == NULL && query->select_where == NULL &&
		 !query->quantified && !gql_has_path_selection(query) && parser->nshared_nodes == 0))
		query->select_where = query->select_where == NULL ? post_filter :
			gql_combine_predicates(GQL_PREDICATE_AND, query->select_where, post_filter);
	else if (disallow_filter)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL FILTER after OPTIONAL or selective MATCH is not supported");
	else
		query->where = query->where == NULL ? post_filter :
			gql_combine_predicates(GQL_PREDICATE_AND, query->where, post_filter);
}

/* A LET introduced after a page can be used by subsequent sort keys.
 * Parse each run with the bindings visible there. Never replace the
 * preceding page or make a later alias visible to its keys. */
static void
parse_read_pages(GqlParser *parser, GqlQuery *query, bool batch_result)
{
	GqlPageClause *page = &query->input_page;

	parse_page_sequence(parser, page, query, batch_result);
	if ((!parser->request_syntax && !parser->flags) ||
		query->quantified || gql_has_path_selection(query))
		return;
	while (keyword(parser, "LET"))
	{
		do
			parse_let_statement(parser, query);
		while (keyword(parser, "LET"));
		if (!starts_page_clause(parser))
			break;
		while (page->next != NULL)
			page = page->next;
		page->next = palloc0(sizeof(GqlPageClause));
		page = page->next;
		parse_page_sequence(parser, page, query, batch_result);
	}
}

static int
parse_match_sequence(GqlParser *parser, GqlQuery *query, bool pages, bool batch_result)
{
	int			written_edges = 0;

start_sequence:
	parse_let_for_filter_sequence(parser, query, false);
	/* A leading FILTER sees the unit table, not the elements of the next
	 * MATCH. Keep this zero-column source separate from its consumer. */
	if (query->select_input == NULL && query->select_where != NULL &&
		(keyword(parser, "MATCH") || keyword(parser, "OPTIONAL")))
	{
		GqlQuery   *input = new_query();

		input->source = query->source;
		input->exists_depth = query->exists_depth;
		input->select_where = query->select_where;
		query->select_where = NULL;
		query->select_input = input;
	}
	if ((parser->let_bindings != NIL || query->select_input != NULL || query->select_where != NULL ||
		 parser->flags != NULL) &&
		!keyword(parser, "MATCH") && !keyword(parser, "OPTIONAL"))
	{
		if (pages)
			parse_read_pages(parser, query, batch_result);
		return 0;
	}

	for (;;)
	{
		bool		optional = keyword(parser, "OPTIONAL");
		char		close_opt = '\0';
		GqlMatchClause *clause;
		GqlPredicate *initial_filter = query->select_where;

		if (optional)
			close_opt = parse_optional_match_prefix(parser);
		if (close_opt != '\0' && query == parser->match_flag_query)
			parser->match_flag_query = NULL;
		parse_match(parser, query, &written_edges);
		if (close_opt != '\0')
		{
			parser->flag_scope.first_match_start = NULL;
			expect_token(parser, close_opt);
		}
		if (pages && query->input_page.next != NULL && starts_call_statement(parser))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"successive GQL paging stages after MATCH require fixed, non-selective reads");
		parse_let_for_filter_sequence(parser, query, optional || gql_has_path_selection(query));
		if (pages)
		{
			parse_read_pages(parser, query, batch_result);
			if (query->input_page.next != NULL && !allows_successive_match_pages(parser, query))
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"successive GQL paging stages after MATCH require fixed, non-selective reads");
		}
		if ((!keyword(parser, "MATCH") && !keyword(parser, "OPTIONAL")) ||
			(parser->request_syntax && !parser->flags && starts_call_statement(parser)))
		{
			if (query->nmatch_clauses != 0 || query->select_where != initial_filter ||
				(query->select_input != NULL && !query->quantified && !gql_has_path_selection(query) &&
				 !query->batched_fixed_match && parser->nshared_nodes == 0))
				save_chained_match(parser, query, optional);
			else
				query->optional_match = optional;
			if ((parser->request_syntax && !parser->flags && starts_call_statement(parser)) ||
				((parser->request_syntax || parser->flags) && starts_list_for(parser)))
			{
				GqlQuery   *input = new_query();
				GqlPattern *patterns = input->patterns;

				/* §§14.8, 15.1. FOR and CALL consume the completed MATCH and its
				 * filters and pages. Keep the procedure and graph scope
				 * on the enclosing query and its MATCH terms on the input. */
				*input = *query;
				move_pending_yields(parser, query, input);
				input->call_input = true;
				input->return_star_position = expression_position(parser);
				input->written_edges = written_edges;
				*query = (GqlQuery) {
					.source = input->source, .exists_depth = input->exists_depth,
					.let_names = input->let_names, .use_graph = input->use_graph,
					.use_home_graph = input->use_home_graph, .use_current_position = input->use_current_position,
					.program_input = input->program_input, .ambient_query = input->ambient_query,
					.aggregate_parent = input->aggregate_parent, .select_input = input,
					.patterns = patterns, .pattern_capacity = 1
				};
				input->let_names = NIL;
				input->use_graph = NULL;
				input->use_home_graph = false;
				input->use_current_position = 0;
				written_edges = 0;
				goto start_sequence;
			}
			return written_edges;
		}
		save_chained_match(parser, query, optional);
		clause = &query->match_clauses[query->nmatch_clauses - 1];
		clause->page_after = query->input_page;
		query->has_match_pages |= gql_has_page(&clause->page_after);
		query->input_page = (GqlPageClause) {0};
	}
}

static int
expression_position(const GqlParser *parser)
{
	return source_position(parser, parser->start);
}

static void
ordinary_count_star_error(const GqlParser *parser, int position)
{
	ereport(ERROR,
			(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
			 errmsg("GQL COUNT(*) requires an aggregating value expression"),
			 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
			 internalerrquery(parser->source),
			 internalerrposition(position)));
}

static void
check_ordinary_count_star(GqlParser *parser, GqlScalarContext context)
{
	GqlParser	next;

	if (!parser->request_syntax ||
		(context != GQL_SCALAR_WHERE_OPERAND && context != GQL_SCALAR_INLINE_OPERAND) ||
		!keyword(parser, "COUNT"))
		return;
	next = *parser;
	next_token(&next);
	if (next.token != '(')
		return;
	next_token(&next);
	if (next.token == '*')
		ordinary_count_star_error(parser, expression_position(parser));
}

static GqlScalarExpr *
make_scalar_expr(GqlParser *parser, GqlScalarKind kind, GqlScalarContext context)
{
	GqlScalarExpr *expr;

	count_scalar_expr(parser, context);
	expr = palloc0(sizeof(GqlScalarExpr));
	expr->kind = kind;
	expr->request_semantics = parser->request_syntax;
	return expr;
}

static GqlExpr *aggregate_expression(GqlParser *parser, GqlAggregate aggregate,
									 GqlScalarContext context, bool nested, int depth);

const char *
gql_normal_form_name(GqlNormalForm form)
{
	static const char *const names[] = {
		[GQL_NORMAL_NFC] = "NFC", [GQL_NORMAL_NFD] = "NFD",
		[GQL_NORMAL_NFKC] = "NFKC", [GQL_NORMAL_NFKD] = "NFKD"
	};

	Assert(form >= GQL_NORMAL_NFC && form < GQL_NORMAL_UNSPECIFIED);
	return names[form];
}

static GqlNormalForm
normal_form(GqlParser *parser)
{
	GqlNormalForm form;

	for (form = GQL_NORMAL_NFC; form < GQL_NORMAL_UNSPECIFIED; form++)
		if (keyword(parser, gql_normal_form_name(form)))
			break;
	return form;
}

static void
remember_constructor_item(GqlScalarExpr *expr, const char *name, GqlScalarExpr *value)
{
	GqlConstructorItem *item = palloc0_object(GqlConstructorItem);

	item->name = name;
	item->value = value;
	item->column = -1;
	expr->constructor_items = lappend(expr->constructor_items, item);
}

/* A balanced tree keeps the existing reference, parameter and scope walks.
 * Both children of an internal test must run, even on a shape mismatch. */
static GqlScalarExpr *
join_item_tests(GqlParser *parser, GqlScalarContext context, List *tests, int start, int end)
{
	int			mid = start + (end - start) / 2;
	GqlScalarExpr *expr;

	if (end - start == 1)
		return list_nth(tests, start);
	expr = make_scalar_expr(parser, GQL_SCALAR_TYPED_TEST, context);
	expr->left = join_item_tests(parser, context, tests, start, mid);
	expr->right = join_item_tests(parser, context, tests, mid, end);
	return expr;
}

/* Consecutive constructors share a single input row. Keep the balanced
 * subtree of each nested constructor instead of building all of its
 * wrappers again for each ancestor. */
static int
number_constructor_items(List *items, int column)
{
	ListCell   *lc;

	check_stack_depth();
	foreach(lc, items)
	{
		GqlConstructorItem *item = lfirst(lc);

		if (item->value->constructor_items)
			column = number_constructor_items(item->value->constructor_items, column);
		else
			item->column = column++;
	}
	return column;
}

static void
prepare_constructor(GqlParser *parser, GqlScalarExpr *expr, GqlScalarContext context)
{
	List	   *tests = NIL;
	ListCell   *lc;

	if (!parser->request_syntax || parser->flags || !expr->constructor_items)
		return;
	expr->kind = GQL_SCALAR_CONSTRUCTOR;
	number_constructor_items(expr->constructor_items, 0);
	foreach(lc, expr->constructor_items)
	{
		GqlConstructorItem *item = lfirst(lc);
		GqlScalarExpr *test;

		if (item->value->constructor_items)
			test = item->value->left;
		else
		{
			test = make_scalar_expr(parser, GQL_SCALAR_TYPED_TEST, context);
			test->left = item->value;
		}
		tests = lappend(tests, test);
	}
	expr->left = join_item_tests(parser, context, tests, 0, list_length(tests));
	list_free(tests);
}

static bool flag_sort_pattern(const GqlPattern *p, const char *name, uint32 *family);

/* §20.7 SR 2g (Cor.1) applies the element predicate requirements
 * after expansion. A completed local MATCH can prove singleton degree. */
static bool
check_simple_element_binding(GqlParser *parser, const char *name, uint32 allowed)
{
	const GqlQuotedMatchScope *scope = parser->quoted_match_scope;
	const GqlQuery *query = parser->flag_scope.query;

	if (!query || !scope || scope->query != query)
		return false;
	for (int i = 0; i < query->npatterns; i++)
	{
		uint32		family;

		if (flag_sort_pattern(&query->patterns[i], name, &family))
		{
			if (!(family & allowed))
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							allowed == GQL_TYPED_EDGE ? "expected a singleton GQL edge variable" :
							allowed == GQL_TYPED_NODE ? "expected a singleton GQL node variable" :
							"expected a singleton GQL element variable");
			return true;
		}
	}
	return false;
}

static bool
check_simple_element_selector(GqlParser *parser, const GqlScalarExpr *selector, uint32 allowed)
{
	if (!element_predicate_operand(selector))
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"a GQL element predicate requires an element variable reference");
	return check_simple_element_binding(parser, selector->reference->variable, allowed);
}

static GqlScalarExpr *
parse_normalized_suffix(GqlParser *parser, GqlScalarExpr *input, GqlScalarContext context,
						const GqlScalarExpr *case_selector)
{
	/*
	 * Parse an optional IS [NOT] [form] NORMALIZED suffix or relational
	 * continuation following a character string primary expression,
	 * returning the wrapped predicate or comparison scalar node.
	 */
	const char *is_start = parser->start;
	GqlParser	next = *parser;
	GqlNormalForm form;
	GqlScalarExpr *expr = NULL;
	bool		negated;

	if (!keyword(&next, "IS"))
		return NULL;
	next_token(&next);
	negated = keyword(&next, "NOT");
	if (negated)
	{
		pfree(next.text);
		next_token(&next);
	}
	form = normal_form(&next);
	if (form != GQL_NORMAL_UNSPECIFIED)
	{
		pfree(next.text);
		next_token(&next);
	}
	if (keyword(&next, "NORMALIZED"))
	{
		*parser = next;
		next_token(parser);
		expr = make_scalar_expr(parser, GQL_SCALAR_NORMALIZED, context);
		expr->left = input;
		expr->normal_form = form == GQL_NORMAL_UNSPECIFIED ? GQL_NORMAL_NFC : form;
		if (negated)
		{
			GqlScalarExpr *not = make_scalar_expr(parser, GQL_SCALAR_NOT, context);

			not->left = expr;
			expr = not;
		}
	}
	else if (form == GQL_NORMAL_UNSPECIFIED && case_selector && keyword(&next, "DIRECTED"))
		(void) check_simple_element_selector(parser, case_selector, GQL_TYPED_EDGE);
	else if (form == GQL_NORMAL_UNSPECIFIED && input->kind != GQL_SCALAR_CASE_OPERAND &&
			 keyword(&next, "DIRECTED"))
	{
		GqlScalarExpr *right;

		if (!element_predicate_operand(input))
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"GQL IS DIRECTED requires an element variable reference");
		flag_feature(parser, "G110", is_start);
		*parser = next;
		next_token(parser);
		input->reference->kind = GQL_EXPR_GRAPH_ID;
		input->reference->require_edge = true;
		right = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
		right->reference = palloc(sizeof(GqlExpr));
		*right->reference = *input->reference;
		right->reference->edge_endpoint = 3;
		expr = make_scalar_expr(parser, GQL_SCALAR_COMPARE, context);
		expr->comparison = negated ? GQL_COMPARE_NE : GQL_COMPARE_EQ;
		expr->left = input;
		expr->right = right;
		if (context == GQL_SCALAR_WRITE)
			parser->write_uses_match = true;
	}
	else if (form == GQL_NORMAL_UNSPECIFIED &&
			 (next.token == TOKEN_TYPED || keyword(&next, "TYPED")))
	{
		uint32		typed_mask = 0;
		bool		typed_not_null = false;

		flag_feature(parser, "GA06", is_start);
		*parser = next;
		next_token(parser);
		expr = make_scalar_expr(parser, GQL_SCALAR_TYPED_TEST, context);
		expr->type = parse_bounded_type(parser, &expr->bounds, &expr->typed_limits,
										&typed_mask, &typed_not_null, false,
										"unsupported GQL value type in IS TYPED predicate", NULL);
		expr->left = input;
		if (!parser->flags)
		{
			GqlValueType *type = predicate_type(typed_mask, expr->typed_limits, typed_not_null);
			GqlTypeTest *test = gql_compile_type_test(type);

			expr->typed_mask = test->mask;
			expr->typed_limits = test->limits;
			expr->typed_not_null = test->not_null;
			if (input->kind == GQL_SCALAR_REFERENCE && input->reference &&
				input->reference->kind == GQL_EXPR_AGGREGATE &&
				input->reference->aggregate == GQL_AGG_COLLECT_LIST)
				input->reference->typed_collection = true;
		}
		if (negated)
		{
			GqlScalarExpr * wrapper = make_scalar_expr(parser, GQL_SCALAR_NOT, context);

			wrapper->left = expr;
			expr = wrapper;
		}
	}
	else if (form == GQL_NORMAL_UNSPECIFIED && (keyword(&next, "SOURCE") || keyword(&next, "DESTINATION")))
	{
		bool		is_source = keyword(&next, "SOURCE");
		GqlParser	suffix = *parser;
		GqlParser	edge_site;
		const char *edge_start;
		GqlNameSpan edge_span = {0};
		char	   *edge_var;
		GqlScalarExpr *right;

		if (case_selector)
			(void) check_simple_element_selector(parser, case_selector, GQL_TYPED_NODE);
		else if (!element_predicate_operand(input))
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"GQL SOURCE/DESTINATION predicate requires a node variable reference");
		flag_feature(parser, "G112", is_start);
		*parser = next;
		next_token(parser);
		expect_keyword(parser, "OF");
		edge_site = *parser;
		edge_start = parser->start;
		edge_var = variable_identifier(parser, &edge_span);
		if (case_selector)
		{
			/* §19.10 SR 3 also applies to the operand after OF. */
			(void) check_simple_element_binding(&edge_site, edge_var, GQL_TYPED_EDGE);
			if (parser->token != ',' && !keyword(parser, "THEN"))
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"expected ',' or THEN after the GQL edge variable");
			if (!parser->flags)
				parse_error(&suffix, ERRCODE_FEATURE_NOT_SUPPORTED, "unsupported GQL simple CASE predicate");
			input = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
			input->reference = palloc_object(GqlExpr);
			*input->reference = *case_selector->reference;
		}
		input->reference->kind = GQL_EXPR_GRAPH_ID;
		input->reference->require_node = true;
		right = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
		right->reference = palloc0(sizeof(GqlExpr));
		right->reference->kind = GQL_EXPR_GRAPH_ID;
		right->reference->position = source_position(parser, edge_start);
		right->reference->variable = edge_var;
		right->reference->variable_span = edge_span;
		right->reference->require_edge = true;
		right->reference->edge_endpoint = is_source ? 1 : 2;
		expr = make_scalar_expr(parser, GQL_SCALAR_COMPARE, context);
		expr->comparison = negated ? GQL_COMPARE_NE : GQL_COMPARE_EQ;
		expr->left = input;
		expr->right = right;
		if (context == GQL_SCALAR_WRITE)
			parser->write_uses_match = true;
	}
	if (next.text != NULL)
		pfree(next.text);
	return expr;
}

static GqlAggregate
aggregate_kind(GqlParser *parser)
{
	GqlAggregate aggregate;

	for (aggregate = GQL_AGG_COUNT; aggregate <= GQL_AGG_PERCENTILE_DISC; aggregate++)
		if (keyword(parser, gql_aggregate_name(aggregate)))
			break;
	return aggregate;
}

static GqlScalarExpr *parse_scalar_atom(GqlParser *parser, int depth, GqlScalarContext context,
									  bool property_required);

static uint32 input_object_family(const GqlQuery *query, const GqlExpr *ref);

static GqlScalarExpr *
parse_case_primary(GqlParser *parser, int depth, GqlScalarContext context)
{
	const char *start = parser->start;
	int			first_token = parser->token;
	GqlScalarExpr *operand;

	if ((first_token == '(' && (context == GQL_SCALAR_WRITE ||
								(!parser->request_syntax && parser->flags == NULL))) ||
		first_token == '+' || first_token == '-' || keyword(parser, "NOT"))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a non-parenthesized GQL CASE operand");
	/* A property reference is a primary even if its source is parenthesized. */
	operand = parse_scalar_atom(parser, depth, context, first_token == '(');
	if (operand->kind == GQL_SCALAR_REFERENCE && (parser->request_syntax || parser->flags))
		operand->object_family = input_object_family(parser->flag_scope.query, operand->reference);
	if (parser->flags != NULL && !is_value_expression_primary(operand, first_token))
		flag_feature(parser, "PGGQL_SIMPLE_CASE_EXPRESSION", start);
	return operand;
}

static void
reject_simple_case_is_suffix(GqlParser *parser)
{
	if (parser->request_syntax || parser->flags != NULL)
	{
		GqlParser	next = *parser;

		next_token(&next);
		if (keyword(&next, "NOT"))
		{
			pfree(next.text);
			next_token(&next);
		}
		if (next.token != TOKEN_TYPED && !keyword(&next, "TYPED") &&
			!keyword(&next, "DIRECTED") && !keyword(&next, "LABELED") &&
			!keyword(&next, "SOURCE") && !keyword(&next, "DESTINATION"))
			parse_error(&next, ERRCODE_SYNTAX_ERROR, "invalid GQL simple CASE predicate after IS");
		if (next.text != NULL)
			pfree(next.text);
	}
	parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "unsupported GQL simple CASE predicate");
}

static GqlScalarExpr *
balance_simple_when(GqlParser *parser, GqlScalarContext context, const List *tests,
					int first, int end, int *budget, int terms)
{
	int			mid = first + (end - first) / 2;
	GqlScalarExpr *either;

	Assert(first < end);
	if (end - first == 1)
		return list_nth(tests, first);
	*budget = terms;
	either = make_scalar_expr(parser, GQL_SCALAR_OR, context);
	either->left = balance_simple_when(parser, context, tests, first, mid, budget, terms);
	either->right = balance_simple_when(parser, context, tests, mid, end, budget, terms);
	return either;
}

static GqlScalarExpr *
parse_simple_labeled_when(GqlParser *parser, GqlScalarContext context,
						  const GqlScalarExpr *selector, bool *expand_case)
{
	const char *start = parser->start;
	GqlParser	next = *parser;
	GqlScalarExpr *test;
	bool		negated = false;

	if (parser->token != ':')
	{
		if (!keyword(parser, "IS"))
			return NULL;
		if (!scan_labeled_keyword(&next, &negated))
		{
			if (next.text != NULL)
				pfree(next.text);
			return NULL;
		}
	}
	if (!check_simple_element_selector(parser, selector, GQL_TYPED_NODE | GQL_TYPED_EDGE) && !parser->flags)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL simple CASE label predicates require a local singleton MATCH binding");
	*parser = next;
	test = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
	test->reference = palloc_object(GqlExpr);
	*test->reference = *selector->reference;
	next_token(parser);
	parse_label_predicate(parser, test->reference, start, negated);
	*expand_case = parser->flags == NULL;
	return test;
}

/* §20.7 SR 2g (Cor.1). The flagger recognizes the remaining
 * optional element predicates using a separate copy for each WHEN. */
static GqlScalarExpr *
flag_simple_element_predicate(GqlParser *parser, GqlScalarContext context,
							  const GqlScalarExpr *selector)
{
	GqlScalarExpr *input;

	if (!element_predicate_operand(selector))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "a GQL element predicate requires an element variable");
	input = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
	input->reference = palloc_object(GqlExpr);
	*input->reference = *selector->reference;
	return parse_normalized_suffix(parser, input, context, NULL);
}

static GqlScalarExpr *
parse_simple_when(GqlParser *parser, int depth, GqlScalarContext context,
				  const GqlScalarExpr *selector, bool *expand_case)
{
	GqlScalarExpr *condition = NULL;
	GqlScalarExpr *operand = NULL;
	List	   *tests = NIL;
	bool		wide = wide_scalar_arm_syntax(parser, context);
	int		   *budget = scalar_result_context(context) ? &parser->nresult_terms : &parser->nwrite_terms;
	int			terms = *budget;
	int			max_terms = terms;

	for (;;)
	{
		GqlScalarExpr *test;

		if (wide)
			*budget = terms;
		if (wide && operand != NULL)
			count_scalar_expr(parser, context);
		else
			operand = make_scalar_expr(parser, GQL_SCALAR_CASE_OPERAND, context);
		operand->object_family = selector->object_family;
		test = parse_simple_labeled_when(parser, context, selector, expand_case);
		if (test == NULL)
			test = parse_normalized_suffix(parser, operand, context, selector);
		if (test == NULL && parser->flags && keyword(parser, "IS") &&
			is_test_suffix(parser, false, false) == GQL_COMPARE_BOOLEAN)
			test = flag_simple_element_predicate(parser, context, selector);

		if (test == NULL && keyword(parser, "IS"))
		{
			test = make_scalar_expr(parser, GQL_SCALAR_IS_TEST, context);
			test->left = operand;
			test->comparison = is_test_suffix(parser, false, true);
			if (test->comparison == GQL_COMPARE_BOOLEAN)
				reject_simple_case_is_suffix(parser);
		}
		else if (test == NULL)
		{
			const char *op = parser->start;

			test = make_scalar_expr(parser, GQL_SCALAR_COMPARE, context);
			test->left = operand;
			if (comparison_token(parser->token))
			{
				const char *start;

				test->comparison = comparison(parser);
				start = parser->start;
				test->right = parse_scalar_expr(parser, depth, GQL_PREC_CONCAT, context);
				flag_comparison_operand(parser, test->right, start);
			}
			else
			{
				test->comparison = GQL_COMPARE_EQ;
				test->right = parse_case_primary(parser, depth, context);
			}
			/* The placeholder alone does not describe a constructor's fields. */
			lower_object_comparison(parser, test, selector, context, op);
		}
		if (wide)
		{
			max_terms = Max(max_terms, *budget);
			if (parser->token != ',' && tests == NIL)
				return test;
			tests = lappend(tests, test);
		}
		else if (condition != NULL)
		{
			GqlScalarExpr *either = make_scalar_expr(parser, GQL_SCALAR_OR, context);

			either->left = condition;
			either->right = test;
			condition = either;
		}
		else
			condition = test;
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	if (wide)
	{
		/* Preserve short-circuit order without making width consume stack depth. */
		condition = balance_simple_when(parser, context, tests, 0, list_length(tests), budget, max_terms);
		list_free(tests);
	}
	return condition;
}

static uint32
scalar_literal_family(const GqlScalarExpr *expr)
{
	const GqlValue *value = &expr->value;
	JsonbValue	literal;

	if (value->boolean_null)
		return GQL_TYPED_BOOL;
	if (value->approximate)
		return GQL_TYPED_FLOAT;
	if (value->session_user || value->string_scalar)
		return GQL_TYPED_STRING;
	if (value->byte_string)
		return GQL_TYPED_BYTES;
	if (!expr->object_family && value->literal &&
		JsonbExtractScalar(&value->literal->root, &literal))
	{
		if (literal.type == jbvBool)
			return GQL_TYPED_BOOL;
		if (literal.type == jbvNumeric)
			return GQL_TYPED_DEC;
		if (literal.type == jbvString)
			return GQL_TYPED_STRING;
	}
	return 0;
}

/* Primitive operator result families shared with the ORDER BY flagger.
 * Exact and approximate results use the same numeric group here. */
static uint32
scalar_operator_flag_family(GqlScalarKind kind)
{
	switch (kind)
	{
		case GQL_SCALAR_COMPARE:
		case GQL_SCALAR_NOT:
		case GQL_SCALAR_AND:
		case GQL_SCALAR_OR:
		case GQL_SCALAR_XOR:
		case GQL_SCALAR_IS_TEST:
		case GQL_SCALAR_NORMALIZED:
		case GQL_SCALAR_TYPED_TEST:
			return GQL_TYPED_BOOL;
		case GQL_SCALAR_CHAR_LENGTH:
		case GQL_SCALAR_BYTE_LENGTH:
		case GQL_SCALAR_ADD:
		case GQL_SCALAR_SUBTRACT:
		case GQL_SCALAR_MULTIPLY:
		case GQL_SCALAR_DIVIDE:
		case GQL_SCALAR_NUMERIC_FUNC:
			return GQL_TYPED_DEC;
		case GQL_SCALAR_NORMALIZE:
		case GQL_SCALAR_UPPER:
		case GQL_SCALAR_LOWER:
			return GQL_TYPED_STRING;
		default:
			return 0;
	}
}

static uint32
case_literal_family(const GqlScalarExpr *expr)
{
	bool		signed_number;
	uint32		family;

	if (!expr || expr->inlined_let || expr->declared_type || expr->assignment_test)
		return 0;
	signed_number = (expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT) &&
		expr->left != NULL && expr->right == NULL;
	if (signed_number)
		expr = expr->left;
	if (expr->kind != GQL_SCALAR_LITERAL || expr->object_family || expr->inlined_let ||
		expr->declared_type || expr->assignment_test ||
		expr->value.parameter || expr->value.bound_parameter || OidIsValid(expr->value.bound_type))
		return 0;
	family = scalar_literal_family(expr);
	if (signed_number && !gql_is_numeric_family(family))
		return 0;
	return family ? family : untyped_null_literal(expr) ? GQL_TYPED_NULL : 0;
}

typedef struct GqlParameterHint
{
	uint32		families;
	int			scale;
} GqlParameterHint;

typedef enum GqlParameterContext
{
	PARAM_ARITHMETIC,
	PARAM_COMPARISON,
	PARAM_NULLIF
} GqlParameterContext;

/* IW006, §§20.4 and 22.1. The SQL caller may supply an unframed NULL.
 * Collect its direct occurrences by dictionary identity. Decide the PVT
 * before planning any output, independently of projection order, the SQL
 * recipient and whether a particular row or branch will be reached.
 * Parser snapshots share this table, but independent parses of the same
 * dictionary must not inherit one another's inferred declarations. */
typedef struct GqlParameterUses
{
	uint32	   *identity;
	List	   *values;
	uint32		families;
	int			scale;
	GqlParameterHint arithmetic;
	GqlParameterHint comparison;
	GqlParameterHint implicit;
	List	   *neighbors;
	bool		visited;
	bool		projected;
	bool		arithmetic_peer;
	bool		string_operand;
	bool		slice_length;
} GqlParameterUses;

static bool
direct_parameter_operand(const GqlScalarExpr *expr)
{
	return expr && !expr->default_null_type && !expr->inlined_let && !expr->value_subquery &&
		!expr->declared_type && !expr->object_family && !expr->assignment_test &&
		!expr->assignment_bounds && !expr->value.comparison_literal_has_context;
}

static GqlParameterUses *
parameter_uses(GqlParser *parser, const GqlScalarExpr *expr)
{
	GqlParameterUses *uses;
	bool		found;

	if (!direct_parameter_operand(expr) || !untyped_null_literal(expr) ||
		!expr->value.request_null_families || !expr->value.bound_parameter)
		return NULL;
	if (!*parser->null_parameters)
	{
		HASHCTL		ctl = {.keysize = sizeof(uint32 *), .entrysize = sizeof(GqlParameterUses),
			.hcxt = CurrentMemoryContext};

		*parser->null_parameters = hash_create("GQL parameter declarations", 8, &ctl,
											   HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	}
	uses = hash_search(*parser->null_parameters, &expr->value.request_null_families, HASH_ENTER, &found);
	if (!found)
		*uses = (GqlParameterUses) {.identity = expr->value.request_null_families};
	return uses;
}

/* §§20.9 SR 8, 20.21 SR 2 and 20.22 SR 4. A sign, ABS or an
 * extremum preserves the numeric type of its operand. Stop at
 * conversions, bindings and functions with their own result type. */
static const GqlScalarExpr *
parameter_primary(const GqlScalarExpr *expr, bool through_functions)
{
	while (direct_parameter_operand(expr))
	{
		if (expr->kind == GQL_SCALAR_LITERAL)
			return expr;
		if ((expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT) &&
			expr->left && !expr->right && !expr->arithmetic_steps)
			expr = expr->left;
		else if (!through_functions)
			return NULL;
		else if (expr->kind == GQL_SCALAR_NUMERIC_FUNC && expr->numeric_func == GQL_NUM_FUNC_ABS)
			expr = expr->left;
		else if (expr->kind == GQL_SCALAR_REFERENCE)
		{
			const GqlExpr *set = expr->reference;

			if (!set || !gql_is_vertical_aggregate(set) ||
				(set->aggregate != GQL_AGG_MIN && set->aggregate != GQL_AGG_MAX) ||
				!set->operand || set->operand->kind != GQL_EXPR_COMPOUND)
				return NULL;
			expr = set->operand->compound;
		}
		else
			return NULL;
	}
	return NULL;
}

/* Saved exact values carry their scale in the number, NULLs in the
 * descriptor. Neither requires evaluating the arithmetic expression. */
static void
parameter_bound_peer(GqlParameterHint *hint, const GqlValue *value)
{
	JsonbValue	number;

	if (value->approximate || value->bound_type == FLOAT8OID)
		hint->families |= GQL_TYPED_FLOAT;
	else if (value->bound_type == INT4OID)
		hint->families |= GQL_TYPED_INT;
	else if (value->bound_type == NUMERICOID && value->bound_isnull)
	{
		hint->families |= GQL_TYPED_DEC;
		hint->scale = Max(hint->scale, value->bound_exact_scale);
	}
	else if (value->literal && JsonbExtractScalar(&value->literal->root, &number) &&
			 number.type == jbvNumeric)
	{
		int			scale = DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(number.val.numeric)));

		hint->families |= GQL_TYPED_DEC;
		hint->scale = Max(hint->scale, scale);
	}
}

/* A saved STRING NULL has the text carrier. An explicit request
 * frame or an override uses property_scalar instead. */
static bool
parameter_string_value(const GqlValue *v, uint32 family)
{
	return family == GQL_TYPED_STRING || v->bound_type == TEXTOID ||
		(v->bound_isnull && v->bound_type == gql_type_oid("property_scalar"));
}

/* Collect local requirements first. A comparison to a declared
 * parameter can supply a missing type, but must not widen a type
 * already determined by a literal or a numeric operation. */
static void
parameter_peer(GqlParser *parser, const GqlScalarExpr *operand,
			   const GqlScalarExpr *peer, GqlParameterContext context)
{
	bool		arithmetic = context == PARAM_ARITHMETIC;
	const GqlScalarExpr *literal = parameter_primary(peer, true);
	const GqlScalarExpr *primary;
	GqlParameterUses *uses;
	GqlParameterHint *hint;
	bool		bound;
	uint32		family;
	int			scale = 0;

	if (!literal)
		return;
	bound = literal->value.bound_parameter || literal->value.session_parameter;
	primary = parameter_primary(operand, arithmetic || bound);
	uses = parameter_uses(parser, primary);
	if (!uses)
		return;
	hint = context == PARAM_NULLIF ? &uses->implicit : &uses->comparison;
	if (bound)
	{
		const GqlValue *v = &literal->value;
		GqlParameterUses *other;

		if (v->bound_reference)
			return;
		if (arithmetic)
		{
			parameter_bound_peer(&uses->arithmetic, v);
			return;
		}
		other = parameter_uses(parser, literal);
		if (other)
		{
			/* Both directions are collected at the source comparison. */
			if (context == PARAM_COMPARISON && other != uses)
				uses->neighbors = lappend(uses->neighbors, other);
			return;
		}
		family = scalar_literal_family(literal);
		if (v->bound_type == BOOLOID || family == GQL_TYPED_BOOL)
			hint->families |= GQL_TYPED_BOOL;
		else if (parameter_string_value(v, family))
			hint->families |= GQL_TYPED_STRING;
		else
			parameter_bound_peer(hint, v);
		return;
	}
	family = case_literal_family(literal);
	if (!gql_is_numeric_family(family) && (primary != operand || literal != peer))
		return;
	if (family == GQL_TYPED_DEC)
	{
		JsonbValue	number;

		if (!literal->value.literal ||
			!JsonbExtractScalar(&literal->value.literal->root, &number) || number.type != jbvNumeric)
			return;
		scale = DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(number.val.numeric)));
	}
	else if (family != GQL_TYPED_FLOAT &&
			 (arithmetic || (family != GQL_TYPED_BOOL && family != GQL_TYPED_STRING)))
		return;
	if (context == PARAM_NULLIF)
	{
		hint->families |= family;
		hint->scale = Max(hint->scale, scale);
		return;
	}
	uses->scale = Max(uses->scale, scale);
	uses->families |= family;
	uses->arithmetic_peer |= arithmetic;
}

/* IW006 applies to the source operations, before compaction joins
 * distinct terms into a roster or folds a suffix into a single number. */
static void
parameter_arithmetic_pair(GqlParser *parser, const GqlScalarExpr *left, const GqlScalarExpr *right)
{
	if (parser->null_parameters)
	{
		parameter_peer(parser, left, right, PARAM_ARITHMETIC);
		parameter_peer(parser, right, left, PARAM_ARITHMETIC);
	}
}

/* A signed integer absorbed by the scanner has scale zero. */
static void
parameter_integer_peer(GqlParser *parser, const GqlScalarExpr *operand)
{
	if (parser->null_parameters)
	{
		GqlParameterUses *uses = parameter_uses(parser, operand);

		if (uses)
		{
			uses->families |= GQL_TYPED_DEC;
			uses->arithmetic_peer = true;
		}
	}
}

static void
parameter_requirement(GqlParser *parser, const GqlScalarExpr *operand, uint32 family)
{
	GqlParameterUses *uses = parameter_uses(parser, operand);

	if (uses)
		uses->families |= family;
}

/* A TRIM peer can be a byte string even without a byte literal here
 * (for example a NEXT column). Two unframed parameters use the
 * character overload. Leave unresolved expressions to the planner. */
static bool
parameter_trim_string_peer(const GqlScalarExpr *peer)
{
	const GqlValue *value = &peer->value;

	if (peer->kind == GQL_SCALAR_CAST)
		return peer->explicit_cast && gql_carrier_family(peer->type) == GQL_TYPED_STRING;
	if (peer->kind != GQL_SCALAR_LITERAL || !direct_parameter_operand(peer))
		return false;
	return parameter_string_value(value, scalar_literal_family(peer)) ||
		(value->request_null_families && untyped_null_literal(peer));
}

static void
parameter_string_operand(GqlParser *parser, const GqlScalarExpr *operand)
{
	GqlParameterUses *uses = parameter_uses(parser, operand);

	if (uses)
	{
		uses->families |= GQL_TYPED_STRING;
		uses->string_operand = true;
	}
}

static void
collect_parameter_when(GqlParser *parser, const GqlScalarExpr *selector, const GqlScalarExpr *test)
{
	check_stack_depth();
	if (test->kind == GQL_SCALAR_OR)
	{
		collect_parameter_when(parser, selector, test->left);
		collect_parameter_when(parser, selector, test->right);
	}
	else if (test->kind == GQL_SCALAR_COMPARE && test->left->kind == GQL_SCALAR_CASE_OPERAND)
	{
		parameter_peer(parser, selector, test->right, PARAM_COMPARISON);
		parameter_peer(parser, test->right, selector, PARAM_COMPARISON);
	}
	else if (test->kind == GQL_SCALAR_IS_TEST && gql_is_truth_test(test->comparison))
		parameter_requirement(parser, selector, GQL_TYPED_BOOL);
	else if (test->kind == GQL_SCALAR_NORMALIZED ||
			 (test->kind == GQL_SCALAR_NOT && test->left->kind == GQL_SCALAR_NORMALIZED))
		parameter_requirement(parser, selector, GQL_TYPED_STRING);
}

static void
collect_parameter_uses(GqlParser *parser, GqlScalarExpr *expr, bool projected)
{
	check_stack_depth();
	for (; expr; expr = gql_scalar_tail(expr))
	{
		if (expr->kind == GQL_SCALAR_LITERAL)
		{
			GqlParameterUses *uses = parameter_uses(parser, expr);

			if (uses)
			{
				uses->values = lappend(uses->values, &expr->value);
				uses->projected |= projected;
			}
			return;
		}
		if (expr->kind == GQL_SCALAR_SIMPLE_CASE)
		{
			for (const GqlScalarExpr *arm = expr->right; arm && arm->kind == GQL_SCALAR_CASE;
				 arm = arm->continues_conditional ? arm->otherwise : NULL)
				collect_parameter_when(parser, expr->left, arm->left);
		}
		/* Captured arithmetic uses synthetic addition nodes to store
		 * distinct operands. They are not source operators. */
		if (expr->kind == GQL_SCALAR_COMPARE || expr->kind == GQL_SCALAR_NULLIF)
		{
			GqlParameterContext context = expr->kind == GQL_SCALAR_NULLIF ? PARAM_NULLIF : PARAM_COMPARISON;

			parameter_peer(parser, expr->left, expr->right, context);
			parameter_peer(parser, expr->right, expr->left, context);
		}
		else if (expr->arithmetic_start && !expr->arithmetic_steps && expr->right)
			parameter_arithmetic_pair(parser, expr->left, expr->right);
		else if (expr->kind == GQL_SCALAR_CHAR_LENGTH || expr->kind == GQL_SCALAR_NORMALIZED ||
				 expr->kind == GQL_SCALAR_NORMALIZE || expr->kind == GQL_SCALAR_UPPER ||
				 expr->kind == GQL_SCALAR_LOWER)
			parameter_requirement(parser, expr->left, GQL_TYPED_STRING);
		/* §§20.24–25 share the numeric length, even for byte slices.
		 * Do not infer a particular numeric type from it just yet. */
		else if (expr->kind == GQL_SCALAR_LEFT || expr->kind == GQL_SCALAR_RIGHT)
		{
			GqlParameterUses *length = parameter_uses(parser, expr->right);

			if (length)
				length->slice_length = true;
			if (!expr->byte_string_trim)
				parameter_string_operand(parser, expr->left);
		}
		else if (expr->kind == GQL_SCALAR_TRIM && !expr->byte_string_trim)
		{
			/* The source is on the left, including in TRIM(x FROM y). */
			if (!expr->right || parameter_trim_string_peer(expr->right))
				parameter_string_operand(parser, expr->left);
			if (expr->right && parameter_trim_string_peer(expr->left))
				parameter_string_operand(parser, expr->right);
		}
		else if (expr->kind == GQL_SCALAR_NOT || expr->kind == GQL_SCALAR_CASE ||
				 (expr->kind == GQL_SCALAR_IS_TEST && gql_is_truth_test(expr->comparison)))
			parameter_requirement(parser, expr->left, GQL_TYPED_BOOL);
		else if (expr->kind == GQL_SCALAR_AND || expr->kind == GQL_SCALAR_OR ||
				 expr->kind == GQL_SCALAR_XOR)
		{
			parameter_requirement(parser, expr->left, GQL_TYPED_BOOL);
			parameter_requirement(parser, expr->right, GQL_TYPED_BOOL);
		}
		if (expr->left)
			collect_parameter_uses(parser, expr->left, false);
		if (expr->otherwise && expr->right)
			collect_parameter_uses(parser, expr->right, false);
		projected = false;
	}
}

static void
collect_predicate_parameters(GqlParser *parser, GqlTest *test,
							 GqlScalarExpr *left, GqlScalarExpr *right)
{
	if (test->comparison == GQL_COMPARE_BOOLEAN)
		parameter_requirement(parser, left, GQL_TYPED_BOOL);
	else if (right)
	{
		parameter_peer(parser, left, right, PARAM_COMPARISON);
		parameter_peer(parser, right, left, PARAM_COMPARISON);
	}
	collect_parameter_uses(parser, left, false);
	if (test->right_expr)
		collect_parameter_uses(parser, right, false);
	else if (test->right.request_null_families)
	{
		/* parse_where_value stores a simple right operand by value. */
		GqlParameterUses *uses = parameter_uses(parser, right);

		if (uses)
			uses->values = lappend(uses->values, &test->right);
	}
}

/* IW006. Walk only the still-undecided names connected by explicit
 * comparisons (including simple CASE). Use their already declared
 * neighbors as evidence, without unifying those declarations. The
 * list is also the work queue. Visit each name once, even in cycles. */
static void
parameter_comparison_group(GqlParameterUses *first)
{
	List	   *group = list_make1(first);
	GqlParameterHint adjacent = {0};
	GqlParameterHint fallback = {0};
	bool		length = false;
	ListCell   *cell;

	first->visited = true;
	foreach(cell, group)
	{
		GqlParameterUses *uses = lfirst(cell);
		ListCell   *link;

		length |= uses->slice_length;
		fallback.families |= uses->implicit.families;
		fallback.scale = Max(fallback.scale, uses->implicit.scale);
		foreach(link, uses->neighbors)
		{
			GqlParameterUses *peer = lfirst(link);

			if (peer->families)
			{
				adjacent.families |= peer->families;
				adjacent.scale = Max(adjacent.scale, peer->scale);
			}
			else if (!peer->visited)
			{
				peer->visited = true;
				group = lappend(group, peer);
			}
		}
	}
	/* §20.7 SR 1(b), §24.3. An implicit comparison is only a hint.
	 * Conflicting NULLIF hints do not impose a static type error. */
	if (!adjacent.families)
	{
		/* IW006 chooses INT32 for an unframed slice length only when
		 * no concrete numeric type is available. A weak nonnumeric
		 * NULLIF hint cannot override the length requirement. */
		if (length && (!fallback.families || (fallback.families & (GQL_TYPED_BOOL | GQL_TYPED_STRING))))
			adjacent.families = GQL_TYPED_INT;
		else if (fallback.families == GQL_TYPED_BOOL || fallback.families == GQL_TYPED_STRING ||
			!(fallback.families & ~(GQL_TYPED_INT | GQL_TYPED_DEC | GQL_TYPED_FLOAT)))
			adjacent = fallback;
		else
			/* Incompatible hints leave the host default, nullable BOOL. */
			adjacent.families = GQL_TYPED_BOOL;
	}
	foreach(cell, group)
	{
		GqlParameterUses *uses = lfirst(cell);

		uses->families = adjacent.families;
		uses->scale = adjacent.scale;
	}
	list_free(group);
}

static void
resolve_parameter_declarations(HTAB *parameters)
{
	HASH_SEQ_STATUS scan;
	GqlParameterUses *uses;

	hash_seq_init(&scan, parameters);
	while ((uses = hash_seq_search(&scan)) != NULL)
	{
		if (uses->arithmetic.families && !(uses->families & (GQL_TYPED_DEC | GQL_TYPED_FLOAT)))
		{
			uses->families |= uses->arithmetic.families;
			uses->scale = uses->arithmetic.scale;
		}
		if (!uses->families)
		{
			uses->families = uses->comparison.families;
			uses->scale = uses->comparison.scale;
		}
	}

	hash_seq_init(&scan, parameters);
	while ((uses = hash_seq_search(&scan)) != NULL)
	{
		uint8		kind;
		Oid			carrier = InvalidOid;
		ListCell   *cell;

		if (!uses->projected && !uses->string_operand && !uses->slice_length &&
			!uses->arithmetic_peer && !uses->arithmetic.families &&
			!uses->comparison.families && !uses->neighbors && !uses->implicit.families)
			continue;
		if (!uses->families && !uses->visited)
			parameter_comparison_group(uses);
		if (!uses->families)
			continue;
		if (uses->families == GQL_TYPED_BOOL && !uses->slice_length)
			kind = GQL_PROPERTY_BOOL;
		else if (uses->families == GQL_TYPED_STRING && !uses->slice_length)
		{
			kind = GQL_PROPERTY_STRING;
			carrier = gql_type_oid("property_scalar");
		}
		else if (uses->families == GQL_TYPED_INT)
			kind = GQL_PROPERTY_INT;
		else if (!(uses->families & ~(GQL_TYPED_INT | GQL_TYPED_DEC | GQL_TYPED_FLOAT)))
			kind = uses->families & GQL_TYPED_FLOAT ? GQL_PROPERTY_FLOAT : GQL_PROPERTY_EXACT;
		else
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errmsg("incompatible type requirements for a GQL request parameter"),
					 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
		foreach(cell, uses->values)
			bind_typed_null_parameter(lfirst(cell), kind, kind == GQL_PROPERTY_EXACT ? uses->scale : 0, carrier);
	}
	hash_destroy(parameters);
}

static uint32 case_result_family(const GqlScalarExpr *expr);

/* §20.21 SR 1–3. A sign or a dyadic operator alone does not prove
 * a numeric result (see also §20.26 and §20.28). Keep NULL-only
 * subtrees neutral until the whole arithmetic expression is known.
 * For a captured run the right subtree lists every distinct operand.
 * Neither its multiplicities nor the order of replay affect this test. */
static uint32
case_arithmetic_family(const GqlScalarExpr *expr)
{
	uint32		left;
	uint32		right;

	if (!expr || expr->inlined_let || expr->declared_type || expr->assignment_test ||
		expr->arithmetic_leaf_inputs)
		return 0;
	check_stack_depth();
	switch (expr->kind)
	{
		case GQL_SCALAR_ADD:
		case GQL_SCALAR_SUBTRACT:
			if (!expr->right)
				return case_arithmetic_family(expr->left);
			pg_fallthrough;
		case GQL_SCALAR_MULTIPLY:
		case GQL_SCALAR_DIVIDE:
			left = case_arithmetic_family(expr->left);
			right = case_arithmetic_family(expr->right);
			if (!left || !right)
				return 0;
			return left == GQL_TYPED_NULL ? right : left;
		default:
			left = case_result_family(expr);
			return gql_is_numeric_family(left) || left == GQL_TYPED_NULL ? left : 0;
	}
}

/* §20.7 SR 5 and §22.18 SR 2, 9. Infer a fixed result from a
 * primitive literal or an operator with proven operands. */
static uint32
case_result_family(const GqlScalarExpr *expr)
{
	uint32		family = case_literal_family(expr);
	uint32		left;

	if (family || !expr || expr->inlined_let || expr->declared_type || expr->assignment_test)
		return family;
	check_stack_depth();
	switch (expr->kind)
	{
		case GQL_SCALAR_CASE:
		case GQL_SCALAR_SIMPLE_CASE:
		case GQL_SCALAR_COALESCE:
			/* Zero means unresolved. When every result is an untyped
			 * NULL, retain the neutral marker for the enclosing choice.
			 * A dynamic child already has its own flag position. */
			return expr->flag_result_family;
		case GQL_SCALAR_CAST:
			/* §20.8 SR 5–6. Even a NULL operand has the target
			 * declaration. Do not infer from an implicit coercion. */
			if (!expr->explicit_cast)
				return 0;
			family = gql_carrier_family(expr->type);
			return gql_is_numeric_family(family) || family == GQL_TYPED_BOOL ||
				family == GQL_TYPED_STRING ? family : 0;
		case GQL_SCALAR_NULLIF:
			/* §20.7 SR 1 b. The second argument only supplies a
			 * comparison operand. NULL adds no material alternative. */
			return case_result_family(expr->left);
		case GQL_SCALAR_NUMERIC_FUNC:
			if (!gql_is_numeric_family(case_result_family(expr->left)) ||
				(expr->right && !gql_is_numeric_family(case_result_family(expr->right))))
				return 0;
			break;
		case GQL_SCALAR_COMPARE:
		case GQL_SCALAR_IS_TEST:
		case GQL_SCALAR_NORMALIZED:
		case GQL_SCALAR_TYPED_TEST:
		case GQL_SCALAR_NOT:
		case GQL_SCALAR_AND:
		case GQL_SCALAR_OR:
		case GQL_SCALAR_XOR:
			return GQL_TYPED_BOOL;
		case GQL_SCALAR_ADD:
		case GQL_SCALAR_SUBTRACT:
		case GQL_SCALAR_MULTIPLY:
		case GQL_SCALAR_DIVIDE:
			if (!gql_is_numeric_family(case_arithmetic_family(expr)))
				return 0;
			break;
		case GQL_SCALAR_NORMALIZE:
		case GQL_SCALAR_UPPER:
		case GQL_SCALAR_LOWER:
			left = case_result_family(expr->left);
			if (left != GQL_TYPED_STRING && left != GQL_TYPED_NULL)
				return 0;
			break;
		case GQL_SCALAR_CHAR_LENGTH:
			left = case_result_family(expr->left);
			if (left != GQL_TYPED_STRING && left != GQL_TYPED_NULL)
				return 0;
			break;
		case GQL_SCALAR_LEFT:
		case GQL_SCALAR_RIGHT:
			if (expr->byte_string_trim || !gql_is_numeric_family(case_result_family(expr->right)) ||
				case_result_family(expr->left) != GQL_TYPED_STRING)
				return 0;
			return GQL_TYPED_STRING;
		case GQL_SCALAR_TRIM:
			if (expr->byte_string_trim || case_result_family(expr->left) != GQL_TYPED_STRING ||
				(expr->right && case_result_family(expr->right) != GQL_TYPED_STRING))
				return 0;
			return GQL_TYPED_STRING;
		case GQL_SCALAR_CONCAT:
			if (expr->byte_string_trim ||
				case_result_family(expr->left) != GQL_TYPED_STRING ||
				case_result_family(expr->right) != GQL_TYPED_STRING)
				return 0;
			return GQL_TYPED_STRING;
		default:
			return 0;
	}
	return scalar_operator_flag_family(expr->kind);
}

static bool
collect_case_result_family(const GqlScalarExpr *expr, uint32 *family)
{
	uint32		arm = case_result_family(expr);

	if (!arm)
		return false;
	/* §22.19 SR 4. NULL is neutral and the numeric types combine. */
	if (arm != GQL_TYPED_NULL)
		*family = gql_merge_sort_family(*family, arm);
	return true;
}

static void flag_property_choice(GqlParser *parser, GqlScalarExpr *expr,
								 GqlScalarContext context, const char *start);

static void
flag_case_result_union(GqlParser *parser, const char *start, uint32 family)
{
	if (family == GQL_TYPED_ANY)
	{
		flag_feature(parser, "GV65", start);
		flag_feature(parser, "GV67", start);
	}
}

static GqlScalarExpr *
parse_case_result(GqlParser *parser, int depth, GqlScalarContext context,
				  bool *has_result_expression)
{
	bool		null_literal = keyword(parser, "NULL");
	GqlScalarExpr *result = parse_scalar_expr(parser, depth, 1, context);

	if (!null_literal || result->kind != GQL_SCALAR_LITERAL)
		*has_result_expression = true;
	return result;
}

static GqlScalarExpr *copy_scalar_expr(const GqlScalarExpr *src);

/* §20.7 SR 2e. A validated label predicate already reads the
 * binding directly. Expand the selector in the other alternatives.
 * The right-hand operand of a comparison has its own scope. */
static void
expand_simple_case_condition(GqlScalarExpr **link, const GqlScalarExpr *selector)
{
	GqlScalarExpr *test = *link;

	check_stack_depth();
	if (test->kind == GQL_SCALAR_CASE_OPERAND)
	{
		*link = copy_scalar_expr(selector);
		return;
	}
	if (test->left)
		expand_simple_case_condition(&test->left, selector);
	if (test->kind == GQL_SCALAR_OR)
		expand_simple_case_condition(&test->right, selector);
}

static GqlScalarExpr *
parse_case(GqlParser *parser, int depth, GqlScalarContext context)
{
	const char *start = parser->start;
	GqlScalarExpr *first = NULL;
	GqlScalarExpr **link = &first;
	GqlScalarExpr *previous = NULL;
	bool		wide = wide_scalar_arm_syntax(parser, context);
	int		   *budget = scalar_result_context(context) ? &parser->nresult_terms : &parser->nwrite_terms;
	bool		simple;
	bool		expand_case = false;
	bool		has_result_expression = false;
	bool		known_arms = parser->flags != NULL;
	bool		seen = false;
	uint32		family = 0;
	uint32		result_family = 0;
	int			arm_terms;
	int			max_terms;

	next_token(parser);
	simple = !keyword(parser, "WHEN");
	if (simple)
	{
		first = make_scalar_expr(parser, GQL_SCALAR_SIMPLE_CASE, context);
		first->left = parse_case_primary(parser, depth + 1, context);
		link = &first->right;
	}
	max_terms = arm_terms = *budget;
	do
	{
		GqlScalarExpr *branch;

		/* Continuation nodes and completed arms do not consume the next arm's budget. */
		if (wide)
			*budget = arm_terms;
		branch = make_scalar_expr(parser, GQL_SCALAR_CASE, context);
		expect_keyword(parser, "WHEN");
		branch->left = simple ? parse_simple_when(parser, depth + 1, context, first->left, &expand_case) :
			parse_scalar_expr(parser, depth + 1, 1, context);
		expect_keyword(parser, "THEN");
		branch->right = parse_case_result(parser, depth + 1, context, &has_result_expression);
		merge_object_family(parser, &family, &seen, branch->right);
		known_arms = known_arms && collect_case_result_family(branch->right, &result_family);
		max_terms = Max(max_terms, *budget);
		if (previous != NULL)
			previous->continues_conditional = true;
		*link = branch;
		link = &branch->otherwise;
		previous = branch;
	} while (keyword(parser, "WHEN"));
	if (keyword(parser, "ELSE"))
	{
		if (wide)
			*budget = arm_terms + 1;
		next_token(parser);
		*link = parse_case_result(parser, depth + 1, context, &has_result_expression);
		merge_object_family(parser, &family, &seen, *link);
		known_arms = known_arms && collect_case_result_family(*link, &result_family);
		max_terms = Max(max_terms, *budget);
	}
	if (wide)
		*budget = max_terms;
	if (!has_result_expression)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL CASE requires a result expression other than a bare NULL");
	expect_keyword(parser, "END");
	if (known_arms)
		flag_case_result_union(parser, start, result_family);
	if (expand_case)
	{
		for (GqlScalarExpr *arm = first->right; arm; arm = arm->continues_conditional ? arm->otherwise : NULL)
			expand_simple_case_condition(&arm->left, first->left);
		first = first->right;
	}
	first->object_family = family;
	if (parser->flags && !known_arms)
		flag_property_choice(parser, first, context, start);
	if (known_arms && result_family != GQL_TYPED_ANY)
		first->flag_result_family = result_family ? result_family : GQL_TYPED_NULL;
	return first;
}

static GqlScalarExpr *
parse_case_abbreviation(GqlParser *parser, int depth, GqlScalarContext context)
{
	const char *start = parser->start;
	GqlScalarKind kind = keyword(parser, "COALESCE") ? GQL_SCALAR_COALESCE : GQL_SCALAR_NULLIF;
	GqlScalarExpr *expr = make_scalar_expr(parser, kind, context);
	GqlScalarExpr *tail = expr;
	bool		check_result = parser->flags != NULL && kind == GQL_SCALAR_COALESCE;
	bool		known_arms;
	bool		seen = false;
	uint32		result_family = 0;
	bool		wide = kind == GQL_SCALAR_COALESCE && wide_scalar_arm_syntax(parser, context);
	int		   *budget = scalar_result_context(context) ? &parser->nresult_terms : &parser->nwrite_terms;
	int			arm_terms = *budget;
	int			max_terms;

	next_token(parser);
	expect_token(parser, '(');
	tail->left = parse_scalar_expr(parser, depth + 1, 1, context);
	merge_object_family(parser, &expr->object_family, &seen, tail->left);
	known_arms = check_result && collect_case_result_family(tail->left, &result_family);
	max_terms = *budget;
	expect_token(parser, ',');
	for (;;)
	{
		GqlScalarExpr *arg;

		if (wide)
			*budget = arm_terms;
		arg = parse_scalar_expr(parser, depth + 1, 1, context);
		max_terms = Max(max_terms, *budget);
		merge_object_family(parser, &expr->object_family, &seen, arg);
		/* §20.7 SR 1 d. An unresolved argument prevents inference
		 * across it, but a later suffix combines independently. */
		if (check_result && !collect_case_result_family(arg, &result_family))
		{
			known_arms = false;
			result_family = 0;
		}
		if (kind == GQL_SCALAR_NULLIF || parser->token != ',')
		{
			tail->right = arg;
			break;
		}
		tail->continues_conditional = true;
		if (wide)
			*budget = arm_terms - 1;
		tail->right = make_scalar_expr(parser, kind, context);
		tail = tail->right;
		tail->left = arg;
		next_token(parser);
	}
	if (wide)
		*budget = max_terms;
	expect_token(parser, ')');
	if (check_result)
		flag_case_result_union(parser, start, result_family);
	if (parser->flags && !known_arms && result_family != GQL_TYPED_ANY)
		flag_property_choice(parser, expr, context, start);
	if (known_arms && result_family != GQL_TYPED_ANY)
		expr->flag_result_family = result_family ? result_family : GQL_TYPED_NULL;
	/* §24.3. NULLIF's equality is introduced by §20.7 SR 1b
	 * after conformance checking. Only SR 2g expressly reapplies
	 * the predicate conformance rules to a simple CASE. */
	return expr;
}

static bool
scalar_is_byte_string(const GqlScalarExpr *expr)
{
	if (expr == NULL)
		return false;
	if (expr->kind == GQL_SCALAR_LITERAL)
		return expr->value.byte_string != NULL;
	if (expr->kind == GQL_SCALAR_TRIM || expr->kind == GQL_SCALAR_LEFT || expr->kind == GQL_SCALAR_RIGHT)
		return expr->byte_string_trim;
	if (expr->kind == GQL_SCALAR_CONCAT)
		return scalar_is_byte_string(expr->left) || scalar_is_byte_string(expr->right);
	if (expr->kind == GQL_SCALAR_CAST)
		return expr->type == BYTEAOID;
	return false;
}

static GqlScalarExpr *
parse_character_function(GqlParser *parser, int depth, GqlScalarContext context)
{
	/*
	 * Parse ISO GQL character string functions (NORMALIZE, TRIM, LTRIM,
	 * RTRIM, BTRIM, UPPER, LOWER, LEFT, RIGHT) and their normalization
	 * form or trim specification arguments.
	 */
	const char *fn_start = parser->start;
	GqlScalarKind kind;
	GqlTrimMode trim_mode = GQL_TRIM_BOTH;
	bool		multi_trim = false;
	GqlScalarExpr *expr;

	if (keyword(parser, "NORMALIZE"))
		kind = GQL_SCALAR_NORMALIZE;
	else if (keyword(parser, "CHAR_LENGTH") || keyword(parser, "CHARACTER_LENGTH"))
		kind = GQL_SCALAR_CHAR_LENGTH;
	else if (keyword(parser, "BYTE_LENGTH") || keyword(parser, "OCTET_LENGTH"))
		kind = GQL_SCALAR_BYTE_LENGTH;
	else if (keyword(parser, "TRIM"))
		kind = GQL_SCALAR_TRIM;
	else if (keyword(parser, "BTRIM"))
	{
		kind = GQL_SCALAR_TRIM;
		trim_mode = GQL_TRIM_BOTH;
		multi_trim = true;
	}
	else if (keyword(parser, "LTRIM"))
	{
		kind = GQL_SCALAR_TRIM;
		trim_mode = GQL_TRIM_LEADING;
		multi_trim = true;
	}
	else if (keyword(parser, "RTRIM"))
	{
		kind = GQL_SCALAR_TRIM;
		trim_mode = GQL_TRIM_TRAILING;
		multi_trim = true;
	}
	else if (keyword(parser, "UPPER"))
		kind = GQL_SCALAR_UPPER;
	else if (keyword(parser, "LOWER"))
		kind = GQL_SCALAR_LOWER;
	else if (keyword(parser, "LEFT"))
		kind = GQL_SCALAR_LEFT;
	else if (keyword(parser, "RIGHT"))
		kind = GQL_SCALAR_RIGHT;
	else
		return NULL;
	if (!regular_function_token(parser))
		return NULL;

	if (kind == GQL_SCALAR_BYTE_LENGTH)
		flag_feature(parser, "GV35", fn_start);
	expr = make_scalar_expr(parser, kind, context);
	expr->trim_mode = trim_mode;
	next_token(parser);
	expect_token(parser, '(');
	if (kind == GQL_SCALAR_TRIM && !multi_trim)
	{
		const char *spec_start = parser->start;
		bool		has_spec = false;
		bool		has_from = false;

		if (keyword(parser, "LEADING") || keyword(parser, "TRAILING") || keyword(parser, "BOTH"))
		{
			has_spec = true;
			if (keyword(parser, "LEADING"))
				expr->trim_mode = GQL_TRIM_LEADING;
			else if (keyword(parser, "TRAILING"))
				expr->trim_mode = GQL_TRIM_TRAILING;
			else
				expr->trim_mode = GQL_TRIM_BOTH;
			next_token(parser);
		}
		if (keyword(parser, "FROM"))
		{
			has_from = true;
			next_token(parser);
			expr->left = parse_scalar_expr(parser, depth + 1, 1, context);
		}
		else
		{
			GqlScalarExpr *first = parse_scalar_expr(parser, depth + 1, 1, context);

			if (has_spec || keyword(parser, "FROM"))
			{
				if (!keyword(parser, "FROM"))
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected FROM in GQL TRIM function");
				has_from = true;
				next_token(parser);
				expr->left = parse_scalar_expr(parser, depth + 1, 1, context);
				expr->right = first;
				expr->single_char_trim = true;
			}
			else
				expr->left = first;
		}
		expect_token(parser, ')');
		if (scalar_is_byte_string(expr->left) || scalar_is_byte_string(expr->right))
		{
			expr->byte_string_trim = true;
			flag_feature(parser, "GF07", fn_start);
		}
		else if (has_from && !has_spec && expr->right == NULL &&
				 (parser->request_syntax || parser->flags != NULL))
			/* §20.24 SR 3 b) i) 1) applies to character TRIM only. */
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"expected a trim specification or character before FROM in GQL TRIM");
		else if (has_spec || has_from)
			flag_feature(parser, "GF06", has_spec ? spec_start : fn_start);
		return expr;
	}
	expr->left = parse_scalar_expr(parser, depth + 1, 1, context);
	if (multi_trim && parser->token == ',')
	{
		next_token(parser);
		expr->right = parse_scalar_expr(parser, depth + 1, 1, context);
	}
	else if (kind == GQL_SCALAR_NORMALIZE && parser->token == ',')
	{
		next_token(parser);
		expr->normal_form = normal_form(parser);
		if (expr->normal_form == GQL_NORMAL_UNSPECIFIED)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL Unicode normal form");
		next_token(parser);
	}
	else if (kind == GQL_SCALAR_LEFT || kind == GQL_SCALAR_RIGHT)
	{
		expect_token(parser, ',');
		expr->right = parse_scalar_expr(parser, depth + 1, 1, context);
	}
	expect_token(parser, ')');
	if ((kind == GQL_SCALAR_BYTE_LENGTH || kind == GQL_SCALAR_LEFT || kind == GQL_SCALAR_RIGHT) &&
		scalar_is_byte_string(expr->left))
		expr->byte_string_trim = true;
	if (multi_trim)
	{
		if (scalar_is_byte_string(expr->left) || scalar_is_byte_string(expr->right))
		{
			expr->byte_string_trim = true;
			flag_feature(parser, "GF07", fn_start);
		}
		else
			flag_feature(parser, "GF05", fn_start);
	}
	return expr;
}

static GqlScalarExpr *
parse_numeric_function(GqlParser *parser, int depth, GqlScalarContext context)
{
	static const struct
	{
		const char *name;
		GqlNumericFunc fn;
		const char *feature;
		bool		binary;
	}			functions[] = {
		{"ABS", GQL_NUM_FUNC_ABS, "GF01", false},
		{"MOD", GQL_NUM_FUNC_MOD, "GF01", true},
		{"FLOOR", GQL_NUM_FUNC_FLOOR, "GF01", false},
		{"CEIL", GQL_NUM_FUNC_CEIL, "GF01", false},
		{"CEILING", GQL_NUM_FUNC_CEIL, "GF01", false},
		{"SQRT", GQL_NUM_FUNC_SQRT, "GF01", false},
		{"SIN", GQL_NUM_FUNC_SIN, "GF02", false},
		{"COS", GQL_NUM_FUNC_COS, "GF02", false},
		{"TAN", GQL_NUM_FUNC_TAN, "GF02", false},
		{"COT", GQL_NUM_FUNC_COT, "GF02", false},
		{"SINH", GQL_NUM_FUNC_SINH, "GF02", false},
		{"COSH", GQL_NUM_FUNC_COSH, "GF02", false},
		{"TANH", GQL_NUM_FUNC_TANH, "GF02", false},
		{"ASIN", GQL_NUM_FUNC_ASIN, "GF02", false},
		{"ACOS", GQL_NUM_FUNC_ACOS, "GF02", false},
		{"ATAN", GQL_NUM_FUNC_ATAN, "GF02", false},
		{"DEGREES", GQL_NUM_FUNC_DEGREES, "GF02", false},
		{"RADIANS", GQL_NUM_FUNC_RADIANS, "GF02", false},
		{"LN", GQL_NUM_FUNC_LN, "GF03", false},
		{"LOG", GQL_NUM_FUNC_LOG, "GF03", true},
		{"LOG10", GQL_NUM_FUNC_LOG10, "GF03", false},
		{"EXP", GQL_NUM_FUNC_EXP, "GF03", false},
		{"POWER", GQL_NUM_FUNC_POWER, "GF03", true}
	};
	int			fn_index = -1;
	int			position = expression_position(parser);
	const char *start = parser->start;
	GqlScalarExpr *expr;

	if (!regular_function_token(parser))
		return NULL;
	for (int i = 0; i < (int) lengthof(functions); i++)
	{
		if (keyword(parser, functions[i].name))
		{
			fn_index = i;
			break;
		}
	}
	if (fn_index < 0)
		return NULL;
	flag_feature(parser, functions[fn_index].feature, start);
	expr = make_scalar_expr(parser, GQL_SCALAR_NUMERIC_FUNC, context);
	expr->numeric_func = functions[fn_index].fn;
	expr->position = position;
	next_token(parser);
	expect_token(parser, '(');
	expr->left = parse_scalar_expr(parser, depth + 1, 1, context);
	if (functions[fn_index].binary)
	{
		expect_token(parser, ',');
		expr->right = parse_scalar_expr(parser, depth + 1, 1, context);
	}
	expect_token(parser, ')');
	return expr;
}

static const GqlLetBinding *
find_let_binding(const GqlParser *parser, const char *name)
{
	ListCell   *cell;

	if (name == NULL)
		return NULL;
	foreach(cell, parser->let_bindings)
	{
		const GqlLetBinding *b = lfirst(cell);

		if (strcmp(b->name, name) == 0)
			return b;
	}
	return NULL;
}

static GqlScalarExpr *
copy_scalar_expr(const GqlScalarExpr *src)
{
	GqlScalarExpr *dst;

	if (src == NULL)
		return NULL;
	check_stack_depth();
	dst = palloc(sizeof(GqlScalarExpr));
	*dst = *src;
	if (src->reference != NULL)
	{
		dst->reference = palloc(sizeof(GqlExpr));
		*dst->reference = *src->reference;
	}
	dst->left = copy_scalar_expr(src->left);
	dst->right = copy_scalar_expr(src->right);
	dst->otherwise = copy_scalar_expr(src->otherwise);
	return dst;
}

/* Flagger mode can inline a typed LET or flatten a VALUE subquery.
 * Neither has the written source's fixed MATCH provenance. */
static bool
scalar_direct_property_source(const GqlScalarExpr *expr)
{
	return !expr->value_subquery && !expr->inlined_let && !expr->declared_type &&
		!expr->assignment_test && !expr->assignment_bounds;
}

static GqlScalarExpr *
parse_scalar_property(GqlParser *parser, GqlScalarExpr *source, GqlScalarContext context)
{
	GqlScalarExpr *expr;

	if (parser->token != '.')
		return source;
	if (context == GQL_SCALAR_WRITE)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL property access on a value expression is not supported in writes");
	if (source->kind == GQL_SCALAR_FIELD ||
		(source->declared_type && source->declared_type->family == GQL_TYPED_RECORD) ||
		(source->kind == GQL_SCALAR_REFERENCE && source->assignment_bounds) ||
		(source->kind == GQL_SCALAR_CONSTRUCTOR && JB_ROOT_IS_OBJECT(source->value.literal)))
	{
		while (parser->token == '.')
		{
			expr = make_scalar_expr(parser, GQL_SCALAR_FIELD, context);
			expr->left = source;
			next_token(parser);
			expr->property_name = identifier(parser);
			source = expr;
		}
		return source;
	}
	if (source->kind == GQL_SCALAR_LITERAL && source->value.literal != NULL &&
		JsonContainerIsObject(&source->value.literal->root))
	{
		while (parser->token == '.')
		{
			char	   *field;
			JsonbValue *jbv;

			next_token(parser);
			if (keyword(parser, "GQLSTATUS"))
			{
				field = pstrdup("GQLSTATUS");
				next_token(parser);
			}
			else
				field = identifier(parser);
			/* In flag mode a constructor is still a literal. Keep
			 * the requested member's own shape and result arms rather
			 * than using the parent's field names with the child's JSON. */
			if (parser->flags && source->constructed_collection)
			{
				ListCell   *cell;

				foreach(cell, source->constructor_items)
				{
					const GqlConstructorItem *item = lfirst(cell);

					if (item->name && !strcmp(item->name, field))
					{
						source = item->value;
						break;
					}
				}
				if (!cell)
					source = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				continue;
			}
			if (source->value.literal == NULL ||
				!JsonContainerIsObject(&source->value.literal->root))
			{
				source->value = (GqlValue) {0};
				continue;
			}
			jbv = getKeyJsonValueFromContainer(&source->value.literal->root,
											   field, strlen(field), NULL);
			if (jbv == NULL || jbv->type == jbvNull)
				source->value = (GqlValue) {0};
			else
				source->value = (GqlValue) {
					.literal = JsonbValueToJsonb(jbv)
				};
		}
		return source;
	}
	if (source->kind == GQL_SCALAR_REFERENCE && source->reference->kind == GQL_EXPR_VARIABLE)
	{
		next_token(parser);
		source->reference->kind = GQL_EXPR_PROPERTY;
		source->reference->direct_property_source = parser->flags && scalar_direct_property_source(source);
		record_name_span(parser, &source->reference->property_span);
		source->reference->property = identifier(parser);
		return source;
	}
	expr = make_scalar_expr(parser, GQL_SCALAR_PROPERTY, context);
	expr->position = expression_position(parser);
	expr->left = source;
	next_token(parser);
	expr->property_name = identifier(parser);
	return expr;
}

static GqlScalarExpr *
parse_parenthesized_quoted_property(GqlParser *parser, GqlScalarContext context)
{
	GqlParser	name = *parser;
	GqlParser	tail;
	int			wrappers = 1;
	const char *suffix;
	GqlScalarExpr *expr;

	/* Only a bare quoted sequence surrounded by parentheses can be a name here. */
	for (;;)
	{
		CHECK_FOR_INTERRUPTS();
		name.cursor = skip_separators(&name);
		if (*name.cursor != '(')
			break;
		name.cursor++;
		wrappers++;
	}
	if (*name.cursor != '"' && !(name.cursor[0] == '@' && name.cursor[1] == '"'))
		return NULL;
	next_token(&name);
	tail = name;
	for (int i = 0; i < wrappers; i++)
	{
		CHECK_FOR_INTERRUPTS();
		tail.cursor = skip_separators(&tail);
		if (*tail.cursor != ')')
			goto not_property;
		tail.cursor++;
	}
	suffix = skip_separators(&tail);
	if (*suffix != '.' || number_digit_width(suffix + 1, 10, GetDatabaseEncoding() == PG_UTF8) > 0)
		goto not_property;

	*parser = name;
	expr = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
	expr->reference = expression(parser);
	for (int i = 0; i < wrappers; i++)
		expect_token(parser, ')');
	expr->nested_value_expression = true;
	return parse_scalar_property(parser, expr, context);

not_property:
	pfree(name.text);
	return NULL;
}

static bool
unexpected_scalar_punctuation(int token)
{
	switch (token)
	{
		case '*':
		case '/':
		case '.':
		case ':':
		case '&':
		case '|':
		case '!':
		case '%':
		case '?':
		case '~':
		case TOKEN_TILDE_LEFT_BRACKET:
		case TOKEN_LEFT_ARROW_TILDE_BRACKET:
		case TOKEN_BRACKET_TILDE:
		case TOKEN_BRACKET_TILDE_RIGHT_ARROW:
		case TOKEN_LEFT_ARROW_TILDE:
		case TOKEN_TILDE_RIGHT_ARROW:
		case TOKEN_MINUS_SLASH:
		case TOKEN_LEFT_MINUS_SLASH:
		case TOKEN_TILDE_SLASH:
		case TOKEN_LEFT_TILDE_SLASH:
		case TOKEN_PIPE_PLUS_PIPE:
		case TOKEN_TILDE_MATCH_EDGE:
		case TOKEN_RIGHT_ARROW:
		case TOKEN_BOTH_ARROWS:
		case TOKEN_MINUS_BRACKET:
		case TOKEN_LEFT_ARROW_BRACKET:
		case TOKEN_BRACKET_MINUS:
		case TOKEN_BRACKET_RIGHT_ARROW:
		case TOKEN_IMPLIES:
		case TOKEN_TYPED:
		case TOKEN_CONCAT:
			return true;
		default:
			return comparison_token(token);
	}
}

static void
record_graph_value(GqlParser *parser, GqlScalarExpr *expr)
{
	GqlQuery   *owner = parser->flag_scope.query;

	expr->object_family = GQL_TYPED_GRAPH;
	if (parser->flags == NULL && owner != NULL)
		owner->graph_values = lappend(owner->graph_values, expr);
}

/* §§4.3.1, 4.4.4. Keep the identity of each constant table when a
 * session assignment copies its reference, even when the rows coincide. */
static char *
table_token(void)
{
	char		bytes[16];
	char	   *token = palloc(sizeof(bytes) * 2 + 1);

	if (!pg_strong_random(bytes, sizeof(bytes)))
		ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
						errmsg("could not generate GQL binding table identity")));
	token[hex_encode(bytes, sizeof(bytes), token)] = '\0';
	return token;
}

/* A fresh per-program marker distinguishes references even inside lists
 * and records without reserving any user key, column name or string.
 * Session tables contain [row, identity]. Query literals get an identity
 * at evaluation time. Within a query TABLE values carry a marker and
 * identity after their rows. This path writes the constant row. */
static Jsonb *
table_expression(GqlParser *parser, Jsonb *literal)
{
	GqlJsonbState state = {0};
	JsonbValue	marker = {.type = jbvString};

	if (!parser->table_marker)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "expected a query for a table reference");
	if (!*parser->table_marker)
		*parser->table_marker = table_token();
	marker.val.string.val = (char *) *parser->table_marker;
	marker.val.string.len = strlen(*parser->table_marker);
	pushJsonbValue(&state, WJB_BEGIN_ARRAY, NULL);
	pushJsonbValue(&state, WJB_ELEM, getIthJsonbValueFromContainer(&literal->root, 0));
	pushJsonbValue(&state, WJB_ELEM, &marker);
	if (JB_ROOT_COUNT(literal) == 2)
		pushJsonbValue(&state, WJB_ELEM, getIthJsonbValueFromContainer(&literal->root, 1));
	return gql_finish_jsonb(&state, WJB_END_ARRAY);
}

#include "table_literal_field.h"

static bool
starts_literal_table_field(GqlParser *parser)
{
	GqlParser	next = *parser;
	bool		signed_value = next.token == '+' || next.token == '-';

	if (signed_value)
		next_token(&next);
	if (next.token == TOKEN_NUMBER || next.token == TOKEN_EXTENDED_INTEGER ||
		next.token == TOKEN_APPROX_NUMBER)
		return true;
	return !signed_value && (next.token == TOKEN_PARAMETER || string_token(&next) || keyword(&next, "TRUE") ||
							 keyword(&next, "FALSE") || keyword(&next, "UNKNOWN") ||
							 keyword(&next, "NULL"));
}

/* SESSION SET requires the constant form. A caller with a descriptor
 * may try this on a parser copy and plan a query for other forms. */
static Jsonb *
parse_literal_table(GqlParser *parser, GqlValueType **descriptor)
{
	GqlJsonbState state = {0};
	List	   *names = NIL;
	List	   *fields = NIL;

	expect_token(parser, '{');
	if (!keyword(parser, "RETURN"))
	{
		if (descriptor)
			return NULL;
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "a scalar table requires a constant RETURN");
	}
	next_token(parser);
	pushJsonbValue(&state, WJB_BEGIN_ARRAY, NULL);
	pushJsonbValue(&state, WJB_BEGIN_OBJECT, NULL);
	for (;;)
	{
		bool		is_null = keyword(parser, "NULL");
		GqlValue	item;
		JsonbValue	key = {.type = jbvString};
		JsonbValue	scalar;
		ListCell   *cell;

		if (descriptor && !starts_literal_table_field(parser))
			return NULL;
		item = value(parser);
		if (list_length(names) >= GQL_QUERY_MAX_COLUMNS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many columns in TABLE");
		if (is_null || item.boolean_null)
		{
			scalar.type = jbvNull;
			item.literal = JsonbValueToJsonb(&scalar);
		}
		if (item.approximate && descriptor && isfinite(item.float_value))
			item.literal = gql_float_to_jsonb(item.float_value);
		if (item.literal == NULL || item.byte_string != NULL ||
			!JsonbExtractScalar(&item.literal->root, &scalar) || !keyword(parser, "AS"))
		{
			if (descriptor)
				return NULL;
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "expected a scalar literal with an AS alias in TABLE");
		}
		next_token(parser);
		key.val.string.val = variable_identifier(parser, NULL);
		key.val.string.len = strlen(key.val.string.val);
		foreach(cell, names)
			if (strcmp(lfirst(cell), key.val.string.val) == 0)
				parse_error(parser, ERRCODE_DUPLICATE_COLUMN, "duplicate column in TABLE");
		names = lappend(names, key.val.string.val);
		if (descriptor)
			fields = lappend(fields, gql_type_field(key.val.string.val,
													table_literal_field(&scalar, item.approximate)));
		pushJsonbValue(&state, WJB_KEY, &key);
		pushJsonbValue(&state, WJB_VALUE, &scalar);
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	if (parser->token != '}')
	{
		if (descriptor)
			return NULL;
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "unsupported clause in scalar TABLE");
	}
	next_token(parser);
	if (descriptor)
		*descriptor = gql_record_type(fields, false);
	pushJsonbValue(&state, WJB_END_OBJECT, NULL);
	if (!descriptor)
	{
		JsonbValue	id = {.type = jbvString};

		id.val.string.val = table_token();
		id.val.string.len = strlen(id.val.string.val);
		pushJsonbValue(&state, WJB_ELEM, &id);
	}
	return gql_finish_jsonb(&state, WJB_END_ARRAY);
}

static bool nan_is_binding(const GqlParser *parser, GqlScalarContext context);

static void
record_queried_table(GqlParser *parser, GqlScalarExpr *expr, GqlQuery *owner, GqlQuery *body)
{
	JsonbValue	placeholder = {.type = jbvArray};

	Assert(parser->table_marker);
	if (!*parser->table_marker)
		*parser->table_marker = table_token();
	expr->object_family = GQL_TYPED_TABLE;
	expr->value.bound_type = JSONBOID;
	expr->value.bound_value = JsonbPGetDatum(JsonbValueToJsonb(&placeholder));
	expr->table_body = body;
	expr->table_source_marker = *parser->table_marker;
	owner->table_expressions = lappend(owner->table_expressions, expr);
}

static void
parse_queried_table(GqlParser *parser, GqlScalarExpr *expr)
{
	GqlQuery   *body = new_query();
	List	   *saved_let = parser->let_bindings;
	List	   *saved_tables = parser->table_vars;
	const char *saved_for_var = parser->for_table_var;
	bool		saved_prop = parser->match_property_map;
	GqlFlagQueryScope saved_scope = parser->flag_scope;

	if (!parser->table_marker || !saved_scope.query)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "expected a query for a table reference");
	if (!parser->request_syntax)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "a queried TABLE requires a GQL request");
	check_stack_depth();
	if (parser->exists_depth >= GQL_QUERY_MAX_SCALAR_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL subquery nesting exceeds 32 levels");
	check_nested_query_context(parser, false);
	expect_token(parser, '{');
	body->exists_depth = ++parser->exists_depth;
	body->source = parser->source;
	parser->let_bindings = NIL;
	parser->table_vars = NIL;
	parser->for_table_var = NULL;
	parser->match_property_map = false;
	enter_query_scope(parser, body);
	parse_ambient_query(parser, body, false);
	expect_token(parser, '}');
	parser->exists_depth--;
	parser->let_bindings = saved_let;
	parser->table_vars = saved_tables;
	parser->for_table_var = saved_for_var;
	parser->match_property_map = saved_prop;
	parser->flag_scope = saved_scope;
	record_queried_table(parser, expr, saved_scope.query, body);
}

/*
 * GRAPH and TABLE are non-reserved (§21.3). A following AS, IS, WHEN,
 * RETURN, etc. terminates a variable reference, not a catalog name.
 * Keep the schema prefixes and predefined graph references available.
 */
static bool
starts_object_value_name(const GqlParser *next, bool graph)
{
	if (next->token != TOKEN_IDENTIFIER)
		return starts_catalog_name(next);
	return !reserved_identifier(next->text) ||
		keyword(next, "CURRENT_SCHEMA") || keyword(next, "HOME_SCHEMA") ||
		(graph && (keyword(next, "CURRENT_GRAPH") || keyword(next, "CURRENT_PROPERTY_GRAPH") ||
				   keyword(next, "HOME_GRAPH") || keyword(next, "HOME_PROPERTY_GRAPH")));
}

static GqlScalarExpr *
parse_scalar_atom(GqlParser *parser, int depth, GqlScalarContext context, bool property_required)
{
	/*
	 * Parse a primary GQL scalar value expression atom and any trailing
	 * property, subscript, or predicate suffixes.
	 *
	 * Dispatches across all primary scalar expression forms defined by
	 * ISO/IEC 39075:
	 * - Unary sign (+, -) and logical negation (NOT) operators
	 * - Parenthesized scalar expressions and VALUE subqueries
	 * - Conditional expressions (CASE WHEN, simple CASE, COALESCE, NULLIF)
	 * - Type conversion and inspection forms (CAST, ELEMENT_ID, GRAPH_ID,
	 *   LABELS, PROPERTIES)
	 * - Aggregate functions (COUNT, SUM, AVG, MIN, MAX, COLLECT_LIST,
	 *   STDDEV_SAMP, STDDEV_POP, PERCENTILE_CONT, PERCENTILE_DISC)
	 * - Numeric, trigonometric, logarithmic, and cardinality functions
	 *   (ABS, MOD, FLOOR, CEIL, SQRT, POWER, EXP, LN, LOG,LOG10, SIN, COS,
	 *   TAN, COT, ASIN, ACOS, ATAN, ATAN2, SINH, COSH, TANH, DEGREES,
	 *   RADIANS, SIZE, CARDINALITY, CHAR_LENGTH, BYTE_LENGTH, OCTET_LENGTH,
	 *   PATH_LENGTH)
	 * - String, temporal, duration, list, and record constructors
	 * - Literal constants, parameter references, LET variables, and graph
	 *   element or property references
	 */
	GqlScalarExpr *expr;
	bool		wide = wide_filter_syntax(parser);
	bool		group_syntax = context != GQL_SCALAR_WRITE;
	/* §21.2 SR 21. UNKNOWN remains a typed Boolean in property writes. */
	bool		unknown = keyword(parser, "UNKNOWN");

	if (!wide && depth > GQL_QUERY_MAX_SCALAR_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
					"GQL scalar expression nesting exceeds 32 levels");
	check_stack_depth();
	if (parser->token == TOKEN_END || parser->token == ';' ||
		parser->token == ',' || parser->token == ')' ||
		parser->token == ']' || parser->token == '}' ||
		(parser->request_syntax && unexpected_scalar_punctuation(parser->token)))
		parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
					"expected a GQL scalar expression");
	if (keyword(parser, "EXISTS"))
	{
		bool		terminal_order = context == GQL_SCALAR_RETURN_ORDER &&
			(parser->request_syntax || parser->flags != NULL);

		if (context != GQL_SCALAR_WHERE_OPERAND && context != GQL_SCALAR_INLINE_OPERAND &&
			context != GQL_SCALAR_HAVING && !scalar_result_allows_exists(context) && !terminal_order)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL EXISTS is supported only in read predicates, projections and input sorts");
		expr = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
		expr->reference = parse_exists_match(parser, terminal_order);
		return expr;
	}
	if (keyword(parser, "CASE"))
		return parse_scalar_property(parser, parse_case(parser, depth, context), context);
	if (keyword(parser, "COALESCE") || keyword(parser, "NULLIF"))
		return parse_scalar_property(parser, parse_case_abbreviation(parser, depth, context), context);
	if (parser->token == '(')
	{
		GqlParser	start = *parser;
		int			wrappers = 1;
		const char *end;

		if (group_syntax && wide)
		{
			expr = parse_parenthesized_quoted_property(parser, context);
			if (expr != NULL)
				return expr;
		}
		if (wide && *skip_separators(parser) == '(')
		{
			GqlParser	next = *parser;

			wrappers = scan_group_wrappers(&next, true);
		}
		for (int i = 0; i < wrappers; i++)
			next_token(parser);
		expr = parse_scalar_expr(parser, depth + 1, 1, context);
		for (int i = 1; i < wrappers; i++)
			expect_token(parser, ')');
		end = parser->cursor;
		expect_token(parser, ')');
		if (property_required && parser->token != '.')
			parse_error(&start, ERRCODE_SYNTAX_ERROR, "expected a non-parenthesized GQL CASE operand");
		expr->nested_value_expression = true;
		if (parser->token != '.' && exists_scalar_arithmetic_source(parser, context))
			expr->arithmetic_group = (GqlNameSpan) {.start = start.start, .bytes = end - start.start};
		return parse_scalar_property(parser, expr, context);
	}
	if ((context == GQL_SCALAR_WHERE_OPERAND || context == GQL_SCALAR_INLINE_OPERAND) &&
		parser->token == '-')
	{
		GqlParser	next = *parser;

		next_token(&next);
		if (numeric_token(&next))
		{
			const char *start = parser->start;

			expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
			expr->value = value(parser);
			record_exists_scalar_literal(parser, context, &expr->value, start, next.cursor);
			return expr;
		}
	}
	if (keyword(parser, "NOT"))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL NOT used as an operand must be parenthesized");
	if (parser->token == '+' || parser->token == '-')
	{
		expr = make_scalar_expr(parser, parser->token == '+' ? GQL_SCALAR_ADD :
								GQL_SCALAR_SUBTRACT, context);
		if (exists_scalar_arithmetic_source(parser, context))
			expr->arithmetic_start = parser->start;
		next_token(parser);
		if (parser->token == '+' || parser->token == '-')
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "only one unary sign is allowed per GQL numeric factor");
		expr->left = parse_scalar_atom(parser, depth + 1, context, false);
		return expr;
	}
	/* §§20.17-18 allow the constructor keyword to be omitted. */
	if ((keyword(parser, "RECORD") && *skip_separators(parser) == '{') || parser->token == '{')
	{
		const char *rec_start = parser->start;
		bool		has_kw = keyword(parser, "RECORD");
		GqlJsonbState state = {0};

		flag_feature(parser, "GV45", rec_start);
		expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
		expr->constructed_collection = true;
		if (has_kw)
			next_token(parser);
		expect_token(parser, '{');
		pushJsonbValue(&state, WJB_BEGIN_OBJECT, NULL);
		if (parser->token != '}')
		{
			for (;;)
			{
				char	   *field_name = identifier(parser);
				GqlScalarExpr *field_val;
				JsonbValue	jbk;
				JsonbValue	jbv;

				expect_token(parser, ':');
				if (!gql_record_fields_fit(list_length(expr->constructor_items), 1))
					parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
								"too many GQL record fields");
				field_val = parse_ordinary_value(parser, depth + 1, context);
				remember_constructor_item(expr, field_name, field_val);
				jbk.type = jbvString;
				jbk.val.string.val = field_name;
				jbk.val.string.len = strlen(field_name);
				pushJsonbValue(&state, WJB_KEY, &jbk);
				if (field_val->kind == GQL_SCALAR_LITERAL && field_val->value.literal != NULL)
				{
					jbv.type = jbvBinary;
					jbv.val.binary.data = &field_val->value.literal->root;
					jbv.val.binary.len = VARSIZE_ANY_EXHDR(field_val->value.literal);
				}
				else
					jbv.type = jbvNull;
				pushJsonbValue(&state, WJB_VALUE, &jbv);
				if (parser->token != ',')
					break;
				next_token(parser);
			}
		}
		expect_token(parser, '}');
		list_sort(expr->constructor_items, constructor_item_order);
		for (int i = 1; i < list_length(expr->constructor_items); i++)
			if (constructor_item_order(list_nth_cell(expr->constructor_items, i - 1),
									   list_nth_cell(expr->constructor_items, i)) == 0)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "duplicate GQL record field name");
		expr->value.literal = gql_finish_jsonb(&state, WJB_END_OBJECT);
		prepare_constructor(parser, expr, context);
		return parse_scalar_property(parser, expr, context);
	}
	if (((keyword(parser, "LIST") || keyword(parser, "ARRAY") || keyword(parser, "PATH")) &&
		 *skip_separators(parser) == '[') || parser->token == '[')
	{
		const char *list_start = parser->start;
		bool		is_path = keyword(parser, "PATH");
		bool		has_kw = is_path || keyword(parser, "LIST") || keyword(parser, "ARRAY");
		GqlJsonbState state = {0};

		flag_feature(parser, is_path ? "GE06" : "GV50", list_start);
		expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
		expr->constructed_collection = !is_path;
		if (is_path)
			expr->object_family = GQL_TYPED_PATH;
		if (has_kw)
			next_token(parser);
		expect_token(parser, '[');
		pushJsonbValue(&state, WJB_BEGIN_ARRAY, NULL);
		if (parser->token != ']')
		{
			for (;;)
			{
				GqlScalarExpr *elem_val = parse_ordinary_value(parser, depth + 1, context);
				JsonbValue	jbv;

				if (!is_path)
					remember_constructor_item(expr, NULL, elem_val);
				if (elem_val->kind == GQL_SCALAR_LITERAL && elem_val->value.literal != NULL)
				{
					jbv.type = jbvBinary;
					jbv.val.binary.data = &elem_val->value.literal->root;
					jbv.val.binary.len = VARSIZE_ANY_EXHDR(elem_val->value.literal);
				}
				else
					jbv.type = jbvNull;
				pushJsonbValue(&state, WJB_ELEM, &jbv);
				if (parser->token != ',')
					break;
				next_token(parser);
			}
		}
		expect_token(parser, ']');
		expr->value.literal = gql_finish_jsonb(&state, WJB_END_ARRAY);
		prepare_constructor(parser, expr, context);
		return parse_scalar_property(parser, expr, context);
	}
	if (keyword(parser, "INTERVAL"))
	{
		const char *iv_start = parser->start;
		bool		neg = false;
		bool		ym = false;
		const char *raw_val;
		const char *unit1 = NULL;
		const char *unit2 = NULL;
		char	   *full_iv;
		JsonbValue	iv_jbv;
		GqlScalarExpr *str_lit;

		next_token(parser);
		if (parser->token == '+' || parser->token == '-')
		{
			neg = parser->token == '-';
			next_token(parser);
		}
		if (!string_token(parser))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected string literal after GQL INTERVAL");
		raw_val = pstrdup(parser->text);
		str_lit = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
		next_token(parser);
		if (keyword(parser, "YEAR") || keyword(parser, "MONTH") ||
			keyword(parser, "DAY") || keyword(parser, "HOUR") ||
			keyword(parser, "MINUTE") || keyword(parser, "SECOND"))
		{
			ym = keyword(parser, "YEAR") || keyword(parser, "MONTH");
			unit1 = pstrdup(parser->text);
			next_token(parser);
			if (keyword(parser, "TO"))
			{
				next_token(parser);
				if (keyword(parser, "YEAR") || keyword(parser, "MONTH") ||
					keyword(parser, "DAY") || keyword(parser, "HOUR") ||
					keyword(parser, "MINUTE") || keyword(parser, "SECOND"))
				{
					ym |= keyword(parser, "YEAR") || keyword(parser, "MONTH");
					unit2 = pstrdup(parser->text);
					next_token(parser);
				}
				else
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected datetime field after TO in GQL INTERVAL");
			}
		}
		if (unit1 != NULL && unit2 != NULL)
			full_iv = psprintf("%s%s %s TO %s", neg ? "-" : "", raw_val, unit1, unit2);
		else if (unit1 != NULL)
			full_iv = psprintf("%s%s %s", neg ? "-" : "", raw_val, unit1);
		else
			full_iv = psprintf("%s%s", neg ? "-" : "", raw_val);
		iv_jbv.type = jbvString;
		iv_jbv.val.string.val = full_iv;
		iv_jbv.val.string.len = strlen(full_iv);
		str_lit->value.literal = JsonbValueToJsonb(&iv_jbv);
		flag_feature(parser, "GL12", iv_start);
		flag_feature(parser, "GV41", iv_start);
		expr = make_scalar_expr(parser, GQL_SCALAR_CAST, context);
		expr->position = source_position(parser, iv_start);
		expr->left = str_lit;
		expr->type = INTERVALOID;
		expr->duration_family = ym ? GQL_TYPED_YEAR_MONTH : GQL_TYPED_DAY_TIME;
		return expr;
	}
	if (keyword(parser, "DATE") || keyword(parser, "TIME") ||
		keyword(parser, "TIMESTAMP") || keyword(parser, "DATETIME") ||
		keyword(parser, "DURATION") || keyword(parser, "LOCAL") ||
		keyword(parser, "ZONED"))
	{
		GqlParser	next = *parser;
		const char *lit_start = parser->start;
		bool		has_local = keyword(&next, "LOCAL");
		bool		has_zoned = keyword(&next, "ZONED");

		if (has_local || has_zoned)
		{
			next_token(&next);
			if (!keyword(&next, "TIME") && !keyword(&next, "TIMESTAMP") &&
				!keyword(&next, "DATETIME"))
				has_local = has_zoned = false;
		}
		if (has_local || has_zoned || keyword(&next, "DATE") ||
			keyword(&next, "TIME") || keyword(&next, "TIMESTAMP") ||
			keyword(&next, "DATETIME") || keyword(&next, "DURATION"))
		{
			bool		is_date = !has_local && !has_zoned && keyword(&next, "DATE");
			bool		is_dur = !has_local && !has_zoned && keyword(&next, "DURATION");
			bool		is_time = keyword(&next, "TIME");

			next_token(&next);
			if (string_token(&next))
			{
				GqlScalarExpr *str_lit;
				const char *raw_str;
				bool		has_tz = has_zoned;

				if (has_local || has_zoned)
					next_token(parser);
				next_token(parser);
				raw_str = parser->text;
				if (!has_local && !has_zoned && !is_date && !is_dur)
				{
					const char *p = raw_str;

					if (!is_time)
					{
						const char *t_pos = strchr(raw_str, 'T');

						if (t_pos == NULL)
							t_pos = strchr(raw_str, 't');
						if (t_pos == NULL)
							t_pos = strchr(raw_str, ' ');
						p = t_pos != NULL ? (t_pos + 1) : (raw_str + strlen(raw_str));
					}
					if (strchr(p, 'Z') != NULL || strchr(p, 'z') != NULL ||
						strchr(p, '+') != NULL || strchr(p, '-') != NULL)
						has_tz = true;
				}
				if (!is_date && !is_dur && !is_time &&
					strchr(raw_str, ' ') != NULL &&
					strchr(raw_str, 'T') == NULL && strchr(raw_str, 't') == NULL)
					flag_feature(parser, "GL12", lit_start);
				if (is_date)
					flag_feature(parser, "GV39", lit_start);
				else if (is_dur)
					flag_feature(parser, "GV41", lit_start);
				else
					flag_feature(parser, has_tz ? "GV40" : "GV39", lit_start);
				str_lit = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				str_lit->value = value(parser);
				expr = make_scalar_expr(parser, GQL_SCALAR_CAST, context);
				expr->position = source_position(parser, lit_start);
				expr->left = str_lit;
				if (is_date)
					expr->type = DATEOID;
				else if (is_dur)
				{
					/* §21.2 SR 71. M before T denotes months, after T minutes. */
					bool		ym = false;
					bool		dt = false;

					for (const char *p = raw_str; *p; p++)
					{
						if (*p == 'T' || *p == 't' || *p == 'D' || *p == 'd')
						{
							dt = true;
							break;
						}
						if (*p == 'Y' || *p == 'y' || *p == 'M' || *p == 'm')
							ym = true;
					}
					if (parser->request_syntax && !parser->flags && ym == dt)
						parse_error(parser, GQL_STATUS_INVALID_DURATION,
									"expected a year-month or day-time GQL duration");
					expr->type = INTERVALOID;
					expr->duration_family = ym ? GQL_TYPED_YEAR_MONTH : GQL_TYPED_DAY_TIME;
				}
				else if (is_time)
					expr->type = has_tz ? TIMETZOID : TIMEOID;
				else
					expr->type = has_tz ? TIMESTAMPTZOID : TIMESTAMPOID;
				return expr;
			}
		}
	}
	if (keyword(parser, "CAST") && regular_function_token(parser))
	{
		const char *cast_start = parser->start;

		flag_feature(parser, "GA05", cast_start);
		expr = make_scalar_expr(parser, GQL_SCALAR_CAST, context);
		expr->explicit_cast = true;
		next_token(parser);
		expect_token(parser, '(');
		expr->left = parse_scalar_expr(parser, depth + 1, 1, context);
		expect_keyword(parser, "AS");
		{
			uint32		cast_mask;

			expr->type = parse_bounded_type(parser, &expr->bounds, NULL, &cast_mask, NULL, false, GQL_CAST_TYPES, NULL);
			if (parser->request_syntax && parser->flag_scope.query &&
				expr->type == BYTEAOID && expr->bounds.kind == GQL_BOUND_LENGTH)
				parser->flag_scope.query->has_byte_cast = true;
			if (expr->type == INTERVALOID)
				expr->duration_family = cast_mask & GQL_TYPED_DURATION;
			/* Keep the original numeric operand through the same single
			 * rounding step as LET. An early conversion to the float8
			 * carrier could produce a spurious binary32 midpoint. */
			if (expr->bounds.kind == GQL_BOUND_FLOAT32 && parser->flags == NULL)
				expr->assignment_candidates = list_make1(gql_numeric_type(expr->type, expr->bounds, -1, true));
		}
		if (expr->type == FLOAT8OID && expr->left->kind == GQL_SCALAR_LITERAL &&
			expr->left->value.literal != NULL)
		{
			JsonbValue	scalar;

			if (JsonbExtractScalar(&expr->left->value.literal->root, &scalar) &&
				scalar.type == jbvString)
			{
				char	   *str = pnstrdup(scalar.val.string.val, scalar.val.string.len);
				bool		is_pos_inf = pg_strcasecmp(str, "INF") == 0 ||
					pg_strcasecmp(str, "+INF") == 0 ||
					pg_strcasecmp(str, "INFINITY") == 0 ||
					pg_strcasecmp(str, "+INFINITY") == 0;
				bool		is_neg_inf = pg_strcasecmp(str, "-INF") == 0 ||
					pg_strcasecmp(str, "-INFINITY") == 0;
				bool		is_nan = pg_strcasecmp(str, "NAN") == 0 ||
					pg_strcasecmp(str, "+NAN") == 0 ||
					pg_strcasecmp(str, "-NAN") == 0;

				pfree(str);
				if (is_pos_inf || is_neg_inf || is_nan)
				{
					flag_feature(parser, "GA01", cast_start);
					expr->left->value.literal = NULL;
					expr->left->value.approximate = true;
					expr->left->value.float_value = is_nan ? get_float8_nan() :
						(is_neg_inf ? -get_float8_infinity() : get_float8_infinity());
				}
			}
		}
		if (parser->flags == NULL && expr->type != BOOLOID && expr->type != INT4OID &&
			expr->type != INT8OID && expr->type != NUMERICOID && expr->type != FLOAT8OID &&
			expr->type != TEXTOID && expr->type != BYTEAOID &&
			!(parser->request_syntax && (gql_carrier_family(expr->type) & GQL_TYPED_TEMPORAL)))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, GQL_CAST_TYPES);
		expect_token(parser, ')');
		/* An explicit string cast needs the operand's original numeric
		 * descriptor or frame, including inside another expression.
		 * Mutation results still require a direct property projection. */
		if (group_syntax && (!parser->request_syntax || expr->type != TEXTOID ||
							 (context == GQL_SCALAR_RESULT && parser->flag_scope.query &&
							  parser->flag_scope.query->mutation != GQL_MUTATION_NONE)) &&
			expr->bounds.kind == GQL_BOUND_NONE && expr->left->kind == GQL_SCALAR_REFERENCE &&
			expr->left->reference->kind == GQL_EXPR_PROPERTY && !OidIsValid(expr->left->reference->type))
		{
			expr->left->reference->type = expr->type;
			if (parser->flags != NULL)
				expr->left->reference->nested_value_expression = true;
			return expr->left;
		}
		return expr;
	}
	expr = parse_character_function(parser, depth, context);
	if (expr != NULL)
		return expr;
	expr = parse_numeric_function(parser, depth, context);
	if (expr != NULL)
		return expr;
	if ((keyword(parser, "ALL_DIFFERENT") || keyword(parser, "SAME")) &&
		regular_function_token(parser))
	{
		bool		is_same = keyword(parser, "SAME");
		const char *fn_start = parser->start;
		List	   *vars = NIL;
		List	   *spans = NIL;
		List	   *positions = NIL;
		GqlScalarExpr *result = NULL;
		int			nvars;

		flag_feature(parser, is_same ? "G114" : "G113", fn_start);
		next_token(parser);
		expect_token(parser, '(');
		for (;;)
		{
			GqlNameSpan *span = palloc0(sizeof(GqlNameSpan));
			int			pos = source_position(parser, parser->start);
			char	   *var = variable_identifier(parser, span);

			vars = lappend(vars, var);
			spans = lappend(spans, span);
			positions = lappend_int(positions, pos);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
		nvars = list_length(vars);
		if (nvars < 2)
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						is_same ? "GQL SAME predicate requires at least two element variables" :
						"GQL ALL_DIFFERENT predicate requires at least two element variables");
		expect_token(parser, ')');
		/* Keep references in the ordinary scalar tree for name resolution.
		 * The root consumes all operands as one predicate. A short-circuit
		 * AND would hide a later null or incompatible element. */
		for (int j = 1; j < nvars; j++)
		{
			GqlScalarExpr *left_ref = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
			GqlScalarExpr *right_ref = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
			GqlScalarExpr *cmp = make_scalar_expr(parser, GQL_SCALAR_COMPARE, context);
			GqlNameSpan *left_span = list_nth(spans, 0);
			GqlNameSpan *right_span = list_nth(spans, j);

			left_ref->reference = palloc0(sizeof(GqlExpr));
			left_ref->reference->kind = GQL_EXPR_GRAPH_ID;
			left_ref->reference->position = list_nth_int(positions, 0);
			left_ref->reference->variable = pstrdup(list_nth(vars, 0));
			left_ref->reference->variable_span = *left_span;
			right_ref->reference = palloc0(sizeof(GqlExpr));
			right_ref->reference->kind = GQL_EXPR_GRAPH_ID;
			right_ref->reference->position = list_nth_int(positions, j);
			right_ref->reference->variable = pstrdup(list_nth(vars, j));
			right_ref->reference->variable_span = *right_span;
			cmp->comparison = is_same ? GQL_COMPARE_EQ : GQL_COMPARE_NE;
			cmp->left = left_ref;
			cmp->right = right_ref;
			if (parser->flag_scope.clause != NULL)
			{
				GqlPathComparisonFlag *flag = palloc(sizeof(GqlPathComparisonFlag));

				*flag = (GqlPathComparisonFlag) {
					parser->flag_scope.clause, fn_start,
					left_ref->reference->variable, right_ref->reference->variable
				};
				parser->flag_path_comparisons = lappend(parser->flag_path_comparisons, flag);
			}
			if (result == NULL)
				result = cmp;
			else
			{
				GqlScalarExpr *conj = make_scalar_expr(parser, GQL_SCALAR_AND, context);

				conj->left = result;
				conj->right = cmp;
				result = conj;
			}
		}
		result->element_arity = nvars;
		result->nested_value_expression = true;
		if (context == GQL_SCALAR_WRITE)
			parser->write_uses_match = true;
		return result;
	}
	if (keyword(parser, "PROPERTY_EXISTS") && regular_function_token(parser))
	{
		const char *fn_start = parser->start;
		int			var_pos;
		GqlNameSpan var_span = {0};
		GqlNameSpan prop_span = {0};
		char	   *var_name;
		char	   *prop_name;
		GqlScalarExpr *prop_ref;

		flag_feature(parser, "G115", fn_start);
		next_token(parser);
		expect_token(parser, '(');
		var_pos = source_position(parser, parser->start);
		var_name = variable_identifier(parser, &var_span);
		expect_token(parser, ',');
		record_name_span(parser, &prop_span);
		prop_name = identifier(parser);
		expect_token(parser, ')');
		prop_ref = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
		prop_ref->reference = palloc0(sizeof(GqlExpr));
		prop_ref->reference->kind = GQL_EXPR_PROPERTY;
		prop_ref->reference->position = var_pos;
		prop_ref->reference->variable = var_name;
		prop_ref->reference->variable_span = var_span;
		prop_ref->reference->property = prop_name;
		prop_ref->reference->property_span = prop_span;
		/* §19.13 GR 2. The map lookup for the value cannot distinguish
		 * an absent key from a present key whose value is null. */
		prop_ref->reference->property_exists = true;
		prop_ref->reference->type = BOOLOID;
		if (context == GQL_SCALAR_WRITE)
			parser->write_uses_match = true;
		return prop_ref;
	}
	if ((keyword(parser, "CARDINALITY") || keyword(parser, "SIZE")) &&
		regular_function_token(parser))
	{
		bool		is_cardinality = keyword(parser, "CARDINALITY");
		const char *fn_start = parser->start;
		GqlParser	next = *parser;

		next_token(&next);
		expect_token(&next, '(');
		if ((keyword(&next, "ELEMENTS") || keyword(&next, "NODES") ||
			 keyword(&next, "NODE_IDS") || keyword(&next, "EDGES") ||
			 keyword(&next, "EDGE_IDS")) &&
			regular_function_token(&next))
		{
			bool		is_elements = keyword(&next, "ELEMENTS");
			bool		is_nodes = keyword(&next, "NODES") || keyword(&next, "NODE_IDS");
			const char *acc_start = next.start;
			int			path_pos;
			GqlNameSpan path_span = {0};
			char	   *path_var;
			GqlScalarExpr *plen;

			*parser = next;
			flag_feature(parser, is_cardinality ? "GF12" : "GF13", fn_start);
			if (is_elements)
			{
				flag_feature(parser, "GF04", acc_start);
				flag_feature(parser, "GV50", acc_start);
			}
			else
				flag_feature(parser, "PGGQL_PATH_ACCESSORS", acc_start);
			next_token(parser);
			expect_token(parser, '(');
			path_pos = source_position(parser, parser->start);
			path_var = variable_identifier(parser, &path_span);
			expect_token(parser, ')');
			expect_token(parser, ')');
			plen = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
			plen->reference = palloc0(sizeof(GqlExpr));
			plen->reference->kind = GQL_EXPR_PATH_LENGTH;
			plen->reference->position = path_pos;
			plen->reference->variable = path_var;
			plen->reference->variable_span = path_span;
			if (context == GQL_SCALAR_WRITE)
				parser->write_uses_match = true;
			if (!is_elements && !is_nodes)
				return plen;
			{
				GqlScalarExpr *lhs = plen;
				GqlScalarExpr *one = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				GqlScalarExpr *sum = make_scalar_expr(parser, GQL_SCALAR_ADD, context);
				GqlScalarExpr *cast = make_scalar_expr(parser, GQL_SCALAR_CAST, context);
				JsonbValue	jbv;

				if (is_elements)
				{
					GqlScalarExpr *two = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
					GqlScalarExpr *prod = make_scalar_expr(parser, GQL_SCALAR_MULTIPLY, context);

					jbv.type = jbvNumeric;
					jbv.val.numeric = int64_to_numeric(2);
					two->value.literal = JsonbValueToJsonb(&jbv);
					two->value.decimal_integer_literal = true;
					prod->left = two;
					prod->right = plen;
					lhs = prod;
				}
				jbv.type = jbvNumeric;
				jbv.val.numeric = int64_to_numeric(1);
				one->value.literal = JsonbValueToJsonb(&jbv);
				one->value.decimal_integer_literal = true;
				sum->left = lhs;
				sum->right = one;
				cast->type = INT4OID;
				cast->left = sum;
				cast->nested_value_expression = true;
				return cast;
			}
		}
		else if (next.token == '[' || keyword(&next, "LIST"))
		{
			const char *list_start = next.start;
			int64		count = 0;
			GqlScalarExpr *cast;
			JsonbValue	jbv;

			*parser = next;
			flag_feature(parser, is_cardinality ? "GF12" : "GF13", fn_start);
			flag_feature(parser, "GV50", list_start);
			if (keyword(parser, "LIST"))
				next_token(parser);
			expect_token(parser, '[');
			if (parser->token != ']')
			{
				for (;;)
				{
					(void) parse_ordinary_value(parser, depth + 1, context);
					count++;
					if (parser->token != ',')
						break;
					next_token(parser);
				}
			}
			expect_token(parser, ']');
			expect_token(parser, ')');
			expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
			jbv.type = jbvNumeric;
			jbv.val.numeric = int64_to_numeric(count);
			expr->value.literal = JsonbValueToJsonb(&jbv);
			expr->value.decimal_integer_literal = true;
			cast = make_scalar_expr(parser, GQL_SCALAR_CAST, context);
			cast->type = INT4OID;
			cast->left = expr;
			cast->nested_value_expression = true;
			return cast;
		}
		else if (is_cardinality && name_token(&next) && !keyword(&next, "NULL") &&
				 !keyword(&next, "TRUE") && !keyword(&next, "FALSE") &&
				 !keyword(&next, "UNKNOWN") && !keyword(&next, "SESSION_USER"))
		{
			GqlParser	after_var = next;
			int			path_pos = source_position(&after_var, after_var.start);
			GqlNameSpan path_span = {0};
			char	   *path_var = variable_identifier(&after_var, &path_span);

			if (after_var.token == ')')
			{
				GqlScalarExpr *plen;
				GqlScalarExpr *two;
				GqlScalarExpr *prod;
				GqlScalarExpr *one;
				GqlScalarExpr *sum;
				GqlScalarExpr *cast;
				JsonbValue	jbv;

				*parser = after_var;
				flag_feature(parser, "GF12", fn_start);
				expect_token(parser, ')');
				plen = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
				plen->reference = palloc0(sizeof(GqlExpr));
				plen->reference->kind = GQL_EXPR_PATH_LENGTH;
				plen->reference->position = path_pos;
				plen->reference->variable = path_var;
				plen->reference->variable_span = path_span;
				two = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				jbv.type = jbvNumeric;
				jbv.val.numeric = int64_to_numeric(2);
				two->value.literal = JsonbValueToJsonb(&jbv);
				two->value.decimal_integer_literal = true;
				prod = make_scalar_expr(parser, GQL_SCALAR_MULTIPLY, context);
				prod->left = two;
				prod->right = plen;
				one = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				jbv.type = jbvNumeric;
				jbv.val.numeric = int64_to_numeric(1);
				one->value.literal = JsonbValueToJsonb(&jbv);
				one->value.decimal_integer_literal = true;
				sum = make_scalar_expr(parser, GQL_SCALAR_ADD, context);
				sum->left = prod;
				sum->right = one;
				cast = make_scalar_expr(parser, GQL_SCALAR_CAST, context);
				cast->type = INT4OID;
				cast->left = sum;
				cast->nested_value_expression = true;
				if (context == GQL_SCALAR_WRITE)
					parser->write_uses_match = true;
				return cast;
			}
			if (after_var.text != NULL)
				pfree(after_var.text);
		}
		else if (next.text != NULL)
			pfree(next.text);
	}
	check_ordinary_count_star(parser, context);
	if ((!scalar_result_context(context) || scalar_projection_context(context) ||
		 context == GQL_SCALAR_RESULT ||
		 terminal_sort_aggregate_syntax(context) ||
		 input_sort_aggregate_syntax(context)) &&
		(context != GQL_SCALAR_INLINE_OPERAND || parser->request_syntax) &&
		regular_function_token(parser))
	{
		GqlAggregate aggregate = aggregate_kind(parser);

		if (aggregate <= GQL_AGG_PERCENTILE_DISC)
		{
			GqlScalarContext operand_context = GQL_SCALAR_GROUP_OPERAND;

			if (context == GQL_SCALAR_GROUP_OPERAND && !parser->request_syntax && parser->flags == NULL)
				parse_error(parser, ERRCODE_GROUPING_ERROR,
							"a GQL group aggregate operand cannot contain another aggregate");
			if (context == GQL_SCALAR_RETURN || context == GQL_SCALAR_RESULT)
				operand_context = GQL_SCALAR_RETURN;
			else if (context == GQL_SCALAR_RETURN_ORDER || context == GQL_SCALAR_INPUT_ORDER)
				operand_context = context;
			expr = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
			expr->reference = aggregate_expression(parser, aggregate, operand_context,
												   (context == GQL_SCALAR_RETURN ||
													context == GQL_SCALAR_RESULT ||
													context == GQL_SCALAR_RETURN_ORDER) &&
												   parser->inside_aggregate, depth + 1);
			if (context == GQL_SCALAR_WRITE)
				parser->write_uses_match = true;
			if (!parser->inside_aggregate && (parser->request_syntax || parser->flags != NULL) &&
				(parser->flag_scope.ordinary_value || scalar_predicate_context(context) ||
				 context == GQL_SCALAR_WRITE))
			{
				remember_ordinary_aggregate(parser, expr->reference, false);
				expr->reference->aggregate_owner = NULL;
			}
			return parse_scalar_property(parser, expr, context);
		}
	}
	if (keyword(parser, "VALUE") && *skip_separators(parser) == '{')
	{
		const char *val_start = parser->start;
		GqlQuery   *sub = new_query();
		List	   *saved_let = parser->let_bindings;
		bool		saved_prop = parser->match_property_map;
		GqlFlagQueryScope saved_scope = parser->flag_scope;

		/* Do not fold a procedure body into an aggregate operand (§20.9 SR 3). */
		if (parser->request_syntax)
			check_nested_query_context(parser, false);
		else if (parser->inside_aggregate)
			flag_feature(parser, "PGGQL_AGGREGATE_PROCEDURE_BODY", val_start);
		flag_feature(parser, "GQ18", val_start);
		next_token(parser);
		expect_token(parser, '{');
		sub->exists_depth = ++parser->exists_depth;
		sub->source = parser->source;
		enter_query_scope(parser, sub);
		parse_ambient_query(parser, sub, false);
		expect_token(parser, '}');
		parser->exists_depth--;
		parser->let_bindings = saved_let;
		parser->match_property_map = saved_prop;
		parser->flag_scope = saved_scope;
		/* A scalar identity projection is folded into the enclosing plan.
		 * Preserve any local USE when transferring its graph references. */
		if (parser->flags == NULL)
		{
			ListCell   *cell;

			if (sub->npatterns || sub->select_input || sub->where ||
				sub->composite_steps != NIL || gql_has_page(&sub->result_page) ||
				gql_has_page(&sub->input_page))
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"VALUE requires a single scalar projection");
			foreach(cell, sub->graph_values)
			{
				GqlScalarExpr *scalar = lfirst(cell);
				GqlGraphRef *ref = scalar->value.graph_value;

				if (ref->current_position && (sub->use_graph || sub->use_home_graph))
				{
					ref->current_position = 0;
					ref->name = sub->use_graph;
				}
				record_graph_value(parser, scalar);
			}
		}
		if (list_length(sub->projections) != 1)
			parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						"GQL VALUE subquery must return exactly one column");
		{
			GqlExpr    *proj = linitial(sub->projections);

			if (proj->kind == GQL_EXPR_COMPOUND && proj->compound != NULL)
				expr = proj->compound;
			else
			{
				expr = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
				expr->reference = proj;
			}
			expr->value_subquery = true;
		}
		return parse_scalar_property(parser, expr, context);
	}
	if (keyword(parser, "LET"))
	{
		const char *let_start = parser->start;
		List	   *saved_let = parser->let_bindings;

		parser->let_bindings = list_copy(saved_let);
		flag_feature(parser, "GE03", let_start);
		next_token(parser);
		for (;;)
		{
			GqlLetBinding *binding = palloc0(sizeof(GqlLetBinding));
			GqlTypeTest *target = NULL;

			binding->name = variable_identifier(parser, NULL);
			if ((parser->request_syntax || parser->flags) &&
				find_let_binding(parser, binding->name) != NULL)
				parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
							"duplicate GQL LET variable");
			if (parser->token != '=')
			{
				if (keyword(parser, "TYPED") || parser->token == TOKEN_TYPED)
					next_token(parser);
				target = parse_nested_type_test(parser, false, "unsupported GQL LET type");
				expect_token(parser, '=');
			}
			else
				next_token(parser);
			binding->value = parse_ordinary_value(parser, depth + 1, GQL_SCALAR_RESULT);
			if (target && !parser->flags)
				binding->value = apply_let_type(parser, parser->flag_scope.query, binding->value, target, binding->name);
			else if (!target && parser->request_syntax && !parser->flags)
				binding->value->default_null_type = true;
			if (parser->table_marker && *parser->table_marker)
				bind_let_tables(binding->value);
			parser->let_bindings = lappend(parser->let_bindings, binding);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
		expect_keyword(parser, "IN");
		expr = parse_ordinary_value(parser, depth + 1, context);
		expect_keyword(parser, "END");
		parser->let_bindings = saved_let;
		expr->nested_value_expression = true;
		return parse_scalar_property(parser, expr, context);
	}
	if (keyword(parser, "GQLSTATUS") && !regular_function_token(parser))
	{
		const char *status_start = parser->start;
		GqlJsonbState state = {0};
		JsonbValue	jbk;
		JsonbValue	jbv;

		flag_feature(parser, "GA08", status_start);
		expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
		next_token(parser);
		pushJsonbValue(&state, WJB_BEGIN_OBJECT, NULL);
		jbk.type = jbvString;
		jbk.val.string.val = "GQLSTATUS";
		jbk.val.string.len = strlen("GQLSTATUS");
		pushJsonbValue(&state, WJB_KEY, &jbk);
		jbv.type = jbvString;
		jbv.val.string.val = "00000";
		jbv.val.string.len = 5;
		pushJsonbValue(&state, WJB_VALUE, &jbv);
		jbk.type = jbvString;
		jbk.val.string.val = "MESSAGE_TEXT";
		jbk.val.string.len = strlen("MESSAGE_TEXT");
		pushJsonbValue(&state, WJB_KEY, &jbk);
		jbv.type = jbvString;
		jbv.val.string.val = "successful completion";
		jbv.val.string.len = strlen("successful completion");
		pushJsonbValue(&state, WJB_VALUE, &jbv);
		expr->value.literal = gql_finish_jsonb(&state, WJB_END_OBJECT);
		return parse_scalar_property(parser, expr, context);
	}
	if ((keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH") ||
		 keyword(parser, "HOME_GRAPH") || keyword(parser, "HOME_PROPERTY_GRAPH")) &&
		!regular_function_token(parser))
	{
		const char *g_start = parser->start;
		bool		is_current = keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH");
		flag_feature(parser, "GE01", g_start);
		expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
		expr->value.graph_value = palloc0(sizeof(GqlGraphRef));
		record_graph_value(parser, expr);
		if (is_current)
			expr->value.graph_value->current_position = expression_position(parser);
		next_token(parser);
		return expr;
	}
	if ((keyword(parser, "PROPERTY") || keyword(parser, "GRAPH") ||
		 keyword(parser, "BINDING") || keyword(parser, "TABLE")) &&
		!regular_function_token(parser))
	{
		GqlParser	look = *parser;
		const char *ref_start = parser->start;
		bool		is_graph = false;
		bool		is_table = false;

		if (keyword(&look, "PROPERTY"))
		{
			next_token(&look);
			if (keyword(&look, "GRAPH"))
			{
				next_token(&look);
				is_graph = true;
			}
		}
		else if (keyword(&look, "GRAPH"))
		{
			next_token(&look);
			is_graph = true;
		}
		else if (keyword(&look, "BINDING"))
		{
			next_token(&look);
			if (keyword(&look, "TABLE"))
			{
				next_token(&look);
				is_table = true;
			}
		}
		else if (keyword(&look, "TABLE"))
		{
			next_token(&look);
			is_table = true;
		}
		if (is_graph && (starts_object_value_name(&look, true) || look.token == TOKEN_PARAMETER))
		{
			*parser = look;
			flag_feature(parser, "GE01", ref_start);
			if (parser->token == TOKEN_PARAMETER)
			{
				flag_feature(parser, "GE04", parser->start);
				expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				if (parser->flags != NULL)
				{
					expr->value = value(parser);
					expr->object_family = GQL_TYPED_GRAPH;
				}
				else
				{
					expr->value.graph_value = palloc0(sizeof(GqlGraphRef));
					expr->value.graph_value->name = session_graph_name(parser);
					record_graph_value(parser, expr);
					next_token(parser);
				}
				return expr;
			}
			if (keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH") ||
				keyword(parser, "HOME_GRAPH") || keyword(parser, "HOME_PROPERTY_GRAPH"))
			{
				expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				expr->value.graph_value = palloc0(sizeof(GqlGraphRef));
				if (keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH"))
					expr->value.graph_value->current_position = expression_position(parser);
				record_graph_value(parser, expr);
				next_token(parser);
				return expr;
			}
			{
				const char *gname = parse_graph_name(parser, false);

				expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				expr->value.graph_value = palloc0(sizeof(GqlGraphRef));
				record_graph_value(parser, expr);
				expr->value.graph_value->name = gname;
				return expr;
			}
		}
		if (is_table && (starts_object_value_name(&look, false) || look.token == TOKEN_PARAMETER || look.token == '{'))
		{
			*parser = look;
			if (parser->token == '{' && parser->inside_aggregate)
			{
				if (parser->request_syntax)
					check_nested_query_context(parser, false);
				flag_feature(parser, "PGGQL_AGGREGATE_PROCEDURE_BODY", ref_start);
			}
			flag_feature(parser, "GE02", ref_start);
			if (parser->token == TOKEN_PARAMETER)
				flag_feature(parser, "GE05", parser->start);
			if (parser->flags == NULL)
			{
				expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				if (parser->token == TOKEN_PARAMETER)
				{
					expr->value.literal = session_table(parser);
					next_token(parser);
				}
				else if (parser->token == '{')
				{
					GqlParser	literal = *parser;

					/* Exact literals reset their scratch context. A failed
					 * constant parse must leave the main parser's context intact. */
					literal.numeric_scratch = NULL;
					expr->value.literal = parse_literal_table(&literal, &expr->declared_type);
					if (literal.numeric_scratch)
						MemoryContextDelete(literal.numeric_scratch);
					if (expr->value.literal == NULL)
					{
						parse_queried_table(parser, expr);
						return expr;
					}
					literal.numeric_scratch = parser->numeric_scratch;
					*parser = literal;
				}
				else
					parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "named table values are not implemented");
				expr->value.literal = table_expression(parser, expr->value.literal);
				expr->object_family = GQL_TYPED_TABLE;
				return expr;
			}
			if (parser->token == TOKEN_PARAMETER)
			{
				expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				expr->object_family = GQL_TYPED_TABLE;
				expr->value = value(parser);
				return expr;
			}
			if (parser->token == '{')
			{
				GqlQuery   *sub = new_query();
				List	   *saved_let = parser->let_bindings;
				bool		saved_prop = parser->match_property_map;
				GqlFlagQueryScope saved_scope = parser->flag_scope;

				expect_token(parser, '{');
				sub->exists_depth = ++parser->exists_depth;
				sub->source = parser->source;
				enter_query_scope(parser, sub);
				parse_ambient_query(parser, sub, false);
				expect_token(parser, '}');
				parser->exists_depth--;
				parser->let_bindings = saved_let;
				parser->match_property_map = saved_prop;
				parser->flag_scope = saved_scope;
				expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				expr->object_family = GQL_TYPED_TABLE;
				expr->value.boolean_null = true;
				return expr;
			}
			{
				const char *tname = parse_graph_name(parser, false);
				JsonbValue	jbv;

				expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
				expr->object_family = GQL_TYPED_TABLE;
				jbv.type = jbvString;
				jbv.val.string.val = (char *) tname;
				jbv.val.string.len = strlen(tname);
				expr->value.literal = JsonbValueToJsonb(&jbv);
				return expr;
			}
		}
	}
	if ((keyword(parser, "INFINITY") || (keyword(parser, "NAN") && !nan_is_binding(parser, context))) &&
		!regular_function_token(parser))
	{
		const char *inf_start = parser->start;
		bool		is_nan = keyword(parser, "NAN");

		flag_feature(parser, "GA01", inf_start);
		flag_feature(parser, "GV24", inf_start);
		next_token(parser);
		expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
		expr->position = source_position(parser, inf_start);
		expr->value.approximate = true;
		expr->value.float_value = is_nan ? get_float8_nan() : get_float8_infinity();
		return expr;
	}
	/* In a scalar position a double-quoted token alone is a string. */
	if (name_followed_by(parser, '.') || regular_function_token(parser) ||
		(group_syntax && (name_followed_by(parser, ':') || quoted_label_operand(parser))) ||
		parser->token == TOKEN_DELIMITED_IDENTIFIER ||
		(parser->token == TOKEN_IDENTIFIER && !keyword(parser, "NULL") &&
		 !keyword(parser, "TRUE") && !keyword(parser, "FALSE") &&
		 !keyword(parser, "SESSION_USER") && !unknown))
	{
		if (parser->let_bindings != NIL && !regular_function_token(parser) &&
			(!name_followed_by(parser, ':') || (group_syntax && skip_separators(parser)[1] != ':')))
		{
			const GqlLetBinding *let_b = find_let_binding(parser, parser->text);

			/* Keep written names for GQ14/GQ16/GA07. At execution a
			 * hidden input still needs its initializer, but expanding an
			 * output alias here could sort on an unrelated input value. */
			if (let_b && let_b->owner && context == GQL_SCALAR_RETURN_ORDER)
			{
				const GqlQuery *result = parser->flag_scope.query;
				bool		projected = result && is_result_alias_name(let_b->name, result->projections);

				if (!projected && result && result->distinct)
					projected = is_result_alias_name(let_b->name, result->group_by);
				if (gql_keep_sort_binding(context, parser->inside_aggregate,
										  projected, parser->flags != NULL))
					let_b = NULL;
			}
			if (let_b != NULL && !binding_name_in_list(let_b->name, parser->pattern_let_names))
			{
				GqlYieldSelectScope *select = parser->yield_select_scope;
				GqlParser	written = *parser;

				next_token(parser);
				expr = copy_scalar_expr(let_b->value);
				expr->inlined_let = parser->flags != NULL;
				if (parser->pattern_let_references != NULL && let_b->owner != NULL &&
					expr->kind == GQL_SCALAR_REFERENCE && expr->reference->kind == GQL_EXPR_VARIABLE)
				{
					GqlPatternLetReference *ref = palloc_object(GqlPatternLetReference);

					ref->alias = let_b->name;
					ref->reference = expr->reference;
					*parser->pattern_let_references = lappend(*parser->pattern_let_references, ref);
				}
				/* A copied element alias can be the left side of either
				 * spelling of a label predicate. Keep its producer intact. */
				if (group_syntax && expr->kind == GQL_SCALAR_REFERENCE &&
					expr->reference->kind == GQL_EXPR_VARIABLE &&
					parse_labeled_suffix(parser, expr->reference))
					return expr;
				expr->nested_value_expression = true;
				expr = parse_scalar_property(parser, expr, context);
				if (select != NULL && select->query == parser->flag_scope.query &&
					list_member_ptr(select->inherited_lets, let_b))
				{
					GqlExpr    *ref = select_written_let_ref(&written, parser->start);

					if (ref != NULL)
					{
						GqlSelectLetRef *use = palloc_object(GqlSelectLetRef);
						GqlScalarExpr *deferred = palloc_object(GqlScalarExpr);

						*deferred = *expr;
						expr = deferred;
						*use = (GqlSelectLetRef) {.name = let_b->name, .reference = ref, .value = deferred};
						select->let_refs = lappend(select->let_refs, use);
					}
				}
				return expr;
			}
		}
		expr = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
		expr->reference = value_expression(parser);
		if (group_syntax)
			return expr;
		if (expr->reference->kind == GQL_EXPR_VARIABLE)
		{
			GqlScalarExpr *suffix = parse_normalized_suffix(parser, expr, context, NULL);

			if (suffix != NULL)
				return suffix;
		}
		switch (expr->reference->kind)
		{
			case GQL_EXPR_PROPERTY:
			case GQL_EXPR_GRAPH_ID:
			case GQL_EXPR_ELEMENT_ID:
			case GQL_EXPR_LABEL:
			case GQL_EXPR_LABELS:
			case GQL_EXPR_LABELED:
			case GQL_EXPR_PATH_LENGTH:
			case GQL_EXPR_NODE_IDS:
			case GQL_EXPR_EDGE_IDS:
				break;
			default:
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"GQL property values support scalar element expressions and path metadata");
		}
		parser->write_uses_match = true;
	}
	else
	{
		expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
		if (unknown)
			expr->value = value(parser);
		else if ((parser->request_syntax || parser->flags != NULL) &&
				 parser->token == TOKEN_PARAMETER)
		{
			if (use_session_object(parser) && OidIsValid(gql_session_graph_parameter(parser->text).metadata))
			{
				expr->value.graph_value = palloc0(sizeof(GqlGraphRef));
				expr->value.graph_value->name = session_graph_name(parser);
				record_graph_value(parser, expr);
				next_token(parser);
			}
			else
			{
				expr->value = value(parser);
				if (expr->value.literal && JB_ROOT_IS_ARRAY(expr->value.literal) &&
					!JB_ROOT_IS_SCALAR(expr->value.literal))
				{
					expr->value.literal = table_expression(parser, expr->value.literal);
					expr->object_family = GQL_TYPED_TABLE;
				}
			}
			return parse_scalar_property(parser, expr, context);
		}
		else
		{
			const char *start = parser->start;
			const char *end = parser->cursor;

			expr->value = value(parser);
			record_exists_scalar_literal(parser, context, &expr->value, start, end);
		}
	}
	return expr;
}

static GqlScalarExpr *
balance_scalar_logic(const List *terms, int first, int end)
{
	int			mid = first + (end - first) / 2;
	GqlScalarExpr *link;

	Assert(first < end);
	if (end - first == 1)
	{
		GqlScalarExpr *item = list_nth(terms, first);

		/* After the first operand, each list entry holds its preceding operator. */
		return first == 0 ? item : item->right;
	}
	link = list_nth(terms, mid);
	link->left = balance_scalar_logic(terms, first, mid);
	link->right = balance_scalar_logic(terms, mid, end);
	return link;
}

static bool
foldable_decimal_start(const GqlParser *parser, const GqlScalarExpr *left,
					   int first_token, const char *first_text, const char *first_end)
{
	if (left->kind == GQL_SCALAR_LITERAL)
		return foldable_decimal_digits(first_token, first_text) != 0;
	if ((first_token == '+' || first_token == '-') && left->left != NULL &&
		left->left->kind == GQL_SCALAR_LITERAL && !left->left->nested_value_expression)
	{
		GqlParser	first = *parser;
		bool		foldable;

		first.cursor = first_end;
		first.token = first_token;
		next_token(&first);
		foldable = foldable_decimal_digits(first.token, first.text) != 0;
		if (first.text != NULL)
			pfree(first.text);
		return foldable;
	}
	return false;
}

static Numeric
add_folded_term(Numeric wide_delta, int64 *delta, int64 term, Numeric right, bool negative)
{
	Numeric		left;
	Numeric		sum;

	/* Every prefix needs at most 26 integral digits and the quotient scale. */
	StaticAssertDecl(GQL_QUERY_MAX_BYTES < 10000000, "exact fold assumes fewer than 10^7 terms");

	if (right == NULL)
	{
		int64		next_delta;

		if (wide_delta == NULL && !pg_add_s64_overflow(*delta, negative ? -term : term, &next_delta))
		{
			*delta = next_delta;
			return NULL;
		}
		right = int64_to_numeric(term);
	}
	left = wide_delta == NULL ? int64_to_numeric(*delta) : wide_delta;
	sum = negative ? numeric_sub_opt_error(left, right, NULL) : numeric_add_opt_error(left, right, NULL);
	pfree(left);
	pfree(right);
	return sum;
}

static bool
scan_small_integer_factor(GqlParser *parser, int64 *factor, bool *negative, int *terms)
{
	int			digits;

	next_token(parser);
	if (parser->token == '+' || parser->token == '-')
	{
		*negative ^= parser->token == '-';
		(*terms)++;
		next_token(parser);
	}
	digits = foldable_decimal_digits(parser->token, parser->text);
	if (digits == 0 || digits > 9)
	{
		if (parser->text != NULL)
			pfree(parser->text);
		return false;
	}
	*factor = pg_strtoint32(parser->text);
	pfree(parser->text);
	*terms += 2;
	return true;
}

static bool
scan_foldable_integer_term(GqlParser *parser, int64 *magnitude, bool *negative,
						   const char **end, int *terms, bool *quotient, Numeric *fraction)
{
	do
	{
		bool		divide = parser->token == '/';
		bool		nonintegral = false;
		int64		factor;

		if (!scan_small_integer_factor(parser, &factor, negative, terms))
			return false;
		if (divide)
		{
			Assert(quotient != NULL);
			if (factor == 0)
				return false;
			*quotient = true;
			nonintegral = *magnitude % factor != 0;
			if (!nonintegral)
				*magnitude /= factor;
			else if (fraction == NULL)
				return false;
		}
		else if (pg_mul_s64_overflow(*magnitude, factor, magnitude))
			return false;

		*end = parser->cursor;
		next_token(parser);
		if (nonintegral)
		{
			Numeric		left;
			Numeric		right;

			if (parser->token == '*' || parser->token == '/' || parser->token == '.')
				return false;
			left = int64_to_numeric(*magnitude);
			right = int64_to_numeric(factor);
			/* The only rounded quotient is final and its magnitude is at least 1e-9. */
			*fraction = gql_request_exact_quotient(left, right);
			pfree(right);
			pfree(left);
			return true;
		}
	} while (parser->token == '*' || (quotient != NULL && parser->token == '/'));
	return parser->token != '.';
}

static void
scan_unit_factor_prefix(GqlParser *parser, bool *negative, const char **end, int *terms)
{
	int			operation = parser->token;

	do
	{
		GqlParser	next = *parser;
		int64		factor;
		bool		sign = *negative;
		int			steps = 0;
		const char *factor_end;

		if (!scan_small_integer_factor(&next, &factor, &sign, &steps) || factor != 1)
			break;
		factor_end = next.cursor;
		next_token(&next);
		if (next.token == '.')
			break;
		if (end != NULL)
			*end = factor_end;
		*terms += steps;
		*negative = sign;
		*parser = next;
	} while (parser->token == operation);
}

static GqlScalarExpr *
folded_exact_literal(GqlParser *parser, GqlScalarContext context, Numeric number)
{
	GqlScalarExpr *literal = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
	JsonbValue	value = {.type = jbvNumeric, .val.numeric = number};

	literal->value.literal = JsonbValueToJsonb(&value);
	pfree(number);
	return literal;
}

static GqlScalarExpr *compact_captured_arithmetic(GqlParser *parser, GqlScalarExpr *left, int depth,
												 GqlScalarContext context, bool product, const char **scanned);

static GqlScalarExpr *
compact_leading_integer_term(GqlParser *parser, GqlScalarExpr *left, GqlScalarContext context,
							 bool unit_only, int depth)
{
	GqlParser	end = *parser;
	const char *start = parser->cursor;
	const char *last = NULL;
	int64		product = 1;
	bool		negative = false;
	bool		divide = parser->token == '/';
	int			terms = 0;
	int			remaining = scalar_result_context(context) ?
		GQL_QUERY_MAX_RESULT_TERMS - parser->nresult_terms :
		GQL_QUERY_MAX_WRITE_TERMS - parser->nwrite_terms;
	GqlScalarExpr *expr;

	if (divide || unit_only)
		scan_unit_factor_prefix(&end, &negative, &last, &terms);
	else
	{
		const GqlScalarExpr *literal = left->kind == GQL_SCALAR_LITERAL ? left : left->left;
		JsonbValue	value;
		bool		overflow;

		/* Multiplication of an exact zero by these integer factors cannot overflow. */
		if (JsonbExtractScalar(&literal->value.literal->root, &value) &&
			value.type == jbvNumeric &&
			numeric_int8_opt_error(value.val.numeric, &overflow) == 0 && !overflow)
			product = 0;
		if (!scan_foldable_integer_term(&end, &product, &negative, &last, &terms, NULL, NULL))
			return left;
	}
	if (terms == 0 || terms + 2 <= remaining)
	{
		if (end.text != parser->text && end.text != NULL)
			pfree(end.text);
		return left;
	}

	/* A folded prefix can leave another long product suffix beyond
	 * the term budget. Capture the complete term when possible so all
	 * factors still share a NULL guard. Otherwise keep the prefix fold. */
	if (end.token == '*' || end.token == '/')
	{
		GqlScalarExpr *captured = compact_captured_arithmetic(parser, left, depth, context, true, NULL);

		if (captured != left)
			return captured;
	}
	*parser = end;
	if (unit_only)
		parameter_integer_peer(parser, left);
	/* Keep one division for its scale and for the enclosing product's NULL guard. */
	expr = make_scalar_expr(parser, divide ? GQL_SCALAR_DIVIDE : GQL_SCALAR_MULTIPLY, context);
	expr->left = left;
	expr->right = folded_exact_literal(parser, context, int64_to_numeric(negative ? -product : product));
	if (scalar_predicate_context(context))
		parser->folded_predicate_terms = true;
	record_exists_scalar_literal(parser, context, &expr->right->value, start, last);
	return expr;
}

static GqlScalarExpr *
compact_literal_additions(GqlParser *parser, GqlScalarExpr *left, GqlScalarContext context,
						  bool replay)
{
	GqlParser	end = *parser;
	const char *start = parser->start;
	const char *last = NULL;
	int64		delta = 0;
	Numeric		wide_delta = NULL;
	int			terms = 0;
	int			remaining = scalar_result_context(context) ?
		GQL_QUERY_MAX_RESULT_TERMS - parser->nresult_terms :
		GQL_QUERY_MAX_WRITE_TERMS - parser->nwrite_terms;
	bool		has_quotient = false;
	bool		first_integer = false;
	GqlScalarExpr *sum;
	Numeric		total;
	StringInfoData steps;

	if (replay)
		pq_begintypsend(&steps);

	while (end.token == '+' || end.token == '-')
	{
		GqlParser	next = end;
		const char *operand_end;
		char	   *digits;
		int			width;
		int			term_count;
		int64		term = 0;
		Numeric		wide_term = NULL;
		bool		subtract = end.token == '-';
		bool		negative = false;
		bool		has_sign;
		bool		quotient = false;

		next_token(&next);
		has_sign = next.token == '+' || next.token == '-';
		if (has_sign)
		{
			/* Let the ordinary parser enforce the separator rule. */
			if (subtract && next.token == '-' && next.start == end.cursor)
				break;
			negative = next.token == '-';
			next_token(&next);
		}
		width = foldable_decimal_digits(next.token, next.text);
		if (width == 0 || (replay && width > 9))
		{
			if (next.text != NULL)
				pfree(next.text);
			break;
		}
		digits = next.text;
		operand_end = next.cursor;
		term_count = has_sign ? 3 : 2;
		next_token(&next);
		if ((next.token == '*' || next.token == '/') && width <= 9)
		{
			bool		folded;

			term = pg_strtoint32(digits);
			folded = scan_foldable_integer_term(&next, &term, &negative, &operand_end, &term_count,
												&quotient, replay ? NULL : &wide_term);
			if (!folded || (replay && term > PG_INT32_MAX))
			{
				if (folded && next.text != NULL)
					pfree(next.text);
				pfree(digits);
				break;
			}
		}
		else if (next.token == '*' || next.token == '/' || next.token == '.')
		{
			pfree(digits);
			break;
		}
		else if (width <= 18)
			term = pg_strtoint64(digits);
		else
			wide_term = DatumGetNumeric(DirectFunctionCall3(numeric_in, CStringGetDatum(digits),
															ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1)));
		if (replay)
		{
			int			op = subtract ? GQL_SCALAR_SUBTRACT : GQL_SCALAR_ADD;

			pq_sendbyte(&steps, op | (quotient ? GQL_INTEGER_ADDITION_SCALED : 0));
			pq_sendint32(&steps, negative ? -term : term);
		}
		else
			wide_delta = add_folded_term(wide_delta, &delta, term, wide_term, subtract != negative);
		pfree(digits);
		if (terms == 0)
			first_integer = term_count == (has_sign ? 3 : 2);
		has_quotient |= quotient;
		terms += term_count;
		end = next;
		last = operand_end;
	}
	if (terms <= remaining)
	{
		if (end.text != parser->text && end.text != NULL)
			pfree(end.text);
		if (wide_delta != NULL)
			pfree(wide_delta);
		if (replay)
			pfree(steps.data);
		return left;
	}

	*parser = end;
	/* Keep the exact binary arithmetic result type instead of returning a bare literal. */
	sum = make_scalar_expr(parser, GQL_SCALAR_ADD, context);
	sum->left = left;
	total = wide_delta == NULL ? int64_to_numeric(delta) : wide_delta;
	if (has_quotient)
	{
		/* Even a quotient without a fractional part contributes its declared scale. */
		Numeric		scaled = DatumGetNumeric(DirectFunctionCall2(numeric_round, NumericGetDatum(total),
															 Int32GetDatum(GQL_EXACT_QUOTIENT_SCALE)));

		pfree(total);
		total = scaled;
	}
	sum->right = folded_exact_literal(parser, context, total);
	if (replay)
	{
		if (scalar_predicate_context(context))
			parser->nscalar_terms += terms - 2;
		if (first_integer)
			parameter_integer_peer(parser, left);
		sum->arithmetic_steps = pq_endtypsend(&steps);
	}
	else
	{
		if (scalar_predicate_context(context))
			parser->folded_predicate_terms = true;
		/* A shared EXISTS plan binds the folded suffix of each occurrence. */
		record_exists_scalar_literal(parser, context, &sum->right->value, start, last);
	}
	return sum;
}

static bool
repeated_additive_operand_start(const GqlParser *parser)
{
	const char *start = skip_separators(parser);
	bool		utf8 = GetDatabaseEncoding() == PG_UTF8;

	if (*start == '+' || *start == '-')
	{
		GqlParser sign = *parser;

		sign.cursor = start + 1;
		start = skip_separators(&sign);
	}
	return *start == '(' || *start == '$' || *start == '`' || *start == '"' ||
		(*start == '@' && (start[1] == '`' || start[1] == '"')) ||
		number_digit_width(start, 10, utf8) != 0 ||
		identifier_width(start, utf8, true) != 0;
}

typedef struct GqlCapturedPrimaryKey
{
	GqlNameSpan name;
	GqlNameSpan property;
	int			operator;
	int			sign;
	int			grouped_sign;
	int			extra_terms;
	bool		grouped;
	bool		requires_lazy;
	bool		distinct_occurrence;
} GqlCapturedPrimaryKey;

typedef struct GqlCapturedTerm
{
	GqlParser	first;
	GqlCapturedPrimaryKey *primaries;
	int			count;
	bool		unit_product;
} GqlCapturedTerm;

static void
next_capture_token(GqlParser *parser)
{
	if (parser->text != NULL)
		pfree(parser->text);
	next_token(parser);
}

static bool
scan_captured_property(GqlParser *parser)
{
	flag_delimited_variable(parser);
	next_capture_token(parser);
	if (parser->token != '.')
		return false;
	next_capture_token(parser);
	return name_token(parser);
}

static void
append_capture_flags(List **flags, List *captured)
{
	ListCell   *cell;

	foreach(cell, captured)
		*flags = lappend(*flags, lfirst(cell));
	list_free(captured);
}

static bool
scan_captured_leaf(GqlParser *parser, GqlCapturedPrimaryKey *key, bool *decimal)
{
	*decimal = foldable_decimal_digits(parser->token, parser->text) != 0;
	if (!*decimal && (parser->token != TOKEN_APPROX_NUMBER ||
					  memchr(parser->start, '.', parser->cursor - parser->start) != NULL ||
					  (parser->text != NULL && parser->text[0] != '\0' &&
					   !digit(parser->text[strlen(parser->text) - 1]))) &&
		parser->token != TOKEN_PARAMETER && !name_followed_by(parser, '.'))
		return false;
	key->name = (GqlNameSpan) {parser->start, parser->cursor - parser->start};
	if (name_token(parser))
	{
		if (!scan_captured_property(parser))
			return false;
		key->property = (GqlNameSpan) {parser->start, parser->cursor - parser->start};
	}
	next_capture_token(parser);
	return true;
}

/* Recognize the span only. The ordinary parser validates the target
 * and emits its feature diagnostics separately for every written CAST. */
static bool
scan_captured_null_cast(GqlParser *parser, GqlCapturedPrimaryKey *key, int *terms)
{
	key->name.start = parser->start;
	next_capture_token(parser);
	if (parser->token != '(')
		return false;
	next_capture_token(parser);
	if (!keyword(parser, "NULL"))
		return false;
	next_capture_token(parser);
	if (!keyword(parser, "AS"))
		return false;
	next_capture_token(parser);
	if (!name_token(parser))
		return false;
	next_capture_token(parser);
	if (parser->token == '(')
	{
		next_capture_token(parser);
		if (!foldable_decimal_digits(parser->token, parser->text))
			return false;
		next_capture_token(parser);
		if (parser->token == ',')
		{
			next_capture_token(parser);
			if (!foldable_decimal_digits(parser->token, parser->text))
				return false;
			next_capture_token(parser);
		}
		if (parser->token != ')')
			return false;
		next_capture_token(parser);
	}
	if (parser->token != ')')
		return false;
	key->name.bytes = parser->cursor - key->name.start;
	key->distinct_occurrence = true;
	key->extra_terms = 1;
	*terms += 2;
	next_capture_token(parser);
	return parser->token != '.';
}

static bool
scan_captured_choice(GqlParser *parser, GqlCapturedPrimaryKey *key, bool product, int *terms)
{
	int			arguments = 0;
	bool		nullif = keyword(parser, "NULLIF");

	/* Only stable row inputs: a captured choice must not hide another evaluation. */
	key->name.start = parser->start;
	next_capture_token(parser);
	if (parser->token != '(')
		return false;
	do
	{
		GqlCapturedPrimaryKey leaf = {0};
		bool		decimal;

		next_capture_token(parser);
		if ((nullif || product) && keyword(parser, "NULL"))
			next_capture_token(parser);
		else if (!scan_captured_leaf(parser, &leaf, &decimal))
			return false;
		else if (product && decimal && parser->token == '/')
		{
			next_capture_token(parser);
			if (!foldable_decimal_digits(parser->token, parser->text))
				return false;
			next_capture_token(parser);
			key->extra_terms += 2;
			*terms += 2;
		}
		arguments++;
	} while (parser->token == ',' && (!nullif || arguments < 2));
	if (arguments < 2 || parser->token != ')')
		return false;
	key->name.bytes = parser->cursor - key->name.start;
	key->extra_terms += 2 * (arguments - 1);
	key->requires_lazy = true;
	*terms += 2 * arguments - 1;
	next_capture_token(parser);
	return parser->token != '.';
}

static bool
scan_captured_case_leaf(GqlParser *parser)
{
	GqlCapturedPrimaryKey leaf = {0};
	bool		decimal;

	if (parser->token == TOKEN_PARAMETER && parser->bound_parameters != NULL)
	{
		const GqlBoundParameter *entry = hash_search(parser->bound_parameters, parser->text,
													  HASH_FIND, NULL);

		if (entry != NULL && entry->value.bound_reference)
			return false;
	}
	if (keyword(parser, "NULL") || keyword(parser, "TRUE") || keyword(parser, "FALSE") ||
		keyword(parser, "UNKNOWN") || (string_token(parser) && !name_followed_by(parser, '.')))
	{
		next_capture_token(parser);
		return true;
	}
	return scan_captured_leaf(parser, &leaf, &decimal);
}

static bool
scan_captured_case_test(GqlParser *parser, bool simple, bool grouped, int *width)
{
	if (!grouped)
	{
		if (!simple && !scan_captured_case_leaf(parser))
			return false;
		(*width)++;
	}
	if (keyword(parser, "IS"))
	{
		next_capture_token(parser);
		if (keyword(parser, "NOT"))
			next_capture_token(parser);
		if (keyword(parser, "NULL") ? grouped :
			(simple || !(keyword(parser, "TRUE") || keyword(parser, "FALSE") || keyword(parser, "UNKNOWN"))))
			return false;
		next_capture_token(parser);
		(*width)++;
		return true;
	}
	if (grouped)
		return true;
	/* The ordinary parser interprets '<-' as a comparison and a unary minus. */
	if (comparison_token(parser->token) && parser->token != TOKEN_LEFT_ARROW)
		next_capture_token(parser);
	else if (!simple)
		return true;
	*width += 2;
	return scan_captured_case_leaf(parser);
}

static bool
scan_captured_case_condition(GqlParser *parser, int *width)
{
	check_stack_depth();
	for (;;)
	{
		bool		grouped;

		if (keyword(parser, "NOT"))
		{
			(*width)++;
			next_capture_token(parser);
		}
		grouped = parser->token == '(';
		if (grouped)
		{
			/* Also bound grouping depth in the speculative scan. */
			if (++*width > GQL_QUERY_MAX_RESULT_TERMS)
				return false;
			next_capture_token(parser);
			if (!scan_captured_case_condition(parser, width) || parser->token != ')')
				return false;
			next_capture_token(parser);
		}
		if (!scan_captured_case_test(parser, false, grouped, width) ||
			*width > GQL_QUERY_MAX_RESULT_TERMS)
			return false;
		if (!keyword(parser, "AND") && !keyword(parser, "OR") && !keyword(parser, "XOR"))
			return true;
		(*width)++;
		next_capture_token(parser);
	}
}

static bool
scan_captured_case_when(GqlParser *parser, bool simple, int *width)
{
	if (!simple)
		return scan_captured_case_condition(parser, width);
	for (;;)
	{
		if (!scan_captured_case_test(parser, true, false, width) ||
			*width > GQL_QUERY_MAX_RESULT_TERMS)
			return false;
		if (parser->token != ',')
			return true;
		(*width)++;
		next_capture_token(parser);
	}
}

static bool
scan_captured_case(GqlParser *parser, GqlCapturedPrimaryKey *key, int *terms)
{
	bool		simple;
	int			width = 0;

	key->name.start = parser->start;
	next_capture_token(parser);
	simple = !keyword(parser, "WHEN");
	if (simple)
	{
		if (!scan_captured_case_leaf(parser) || !keyword(parser, "WHEN"))
			return false;
		width = 2;
	}
	do
	{
		next_capture_token(parser);
		if (!scan_captured_case_when(parser, simple, &width) || !keyword(parser, "THEN"))
			return false;
		next_capture_token(parser);
		width += 2;
		if (width > GQL_QUERY_MAX_RESULT_TERMS || !scan_captured_case_leaf(parser))
			return false;
	} while (keyword(parser, "WHEN"));
	if (keyword(parser, "ELSE"))
	{
		next_capture_token(parser);
		if (++width > GQL_QUERY_MAX_RESULT_TERMS || !scan_captured_case_leaf(parser))
			return false;
	}
	if (!keyword(parser, "END"))
		return false;
	key->name.bytes = parser->cursor - key->name.start;
	key->extra_terms = width - 1;
	key->requires_lazy = true;
	*terms += width;
	next_capture_token(parser);
	return parser->token != '.';
}

static bool
scan_captured_primary(GqlParser *parser, GqlCapturedPrimaryKey *key,
					  bool product, bool computed, int *terms)
{
	bool		decimal;
	bool		quotient = false;

	if (parser->token == '+' || parser->token == '-')
	{
		key->sign = parser->token;
		(*terms)++;
		next_capture_token(parser);
	}
	if (product && keyword(parser, "CAST"))
		return scan_captured_null_cast(parser, key, terms);
	if (computed && (keyword(parser, "COALESCE") || keyword(parser, "NULLIF")))
		return scan_captured_choice(parser, key, product, terms);
	key->grouped = parser->token == '(';
	if (key->grouped)
	{
		next_capture_token(parser);
		if (parser->token == '+' || parser->token == '-')
		{
			key->grouped_sign = parser->token;
			(*terms)++;
			next_capture_token(parser);
		}
	}
	if (computed && keyword(parser, "CASE"))
	{
		if (!scan_captured_case(parser, key, terms))
			return false;
		if (key->grouped)
		{
			if (parser->token != ')')
				return false;
			next_capture_token(parser);
		}
		return parser->token != '.';
	}
	if (computed && keyword(parser, "NULL"))
	{
		key->name = (GqlNameSpan) {parser->start, parser->cursor - parser->start};
		key->requires_lazy = true;
		decimal = false;
		next_capture_token(parser);
	}
	else if (!scan_captured_leaf(parser, key, &decimal))
		return false;
	if (key->grouped)
	{
		/* Do not capture effects that would have to be repeated per occurrence. */
		while ((computed || decimal) &&
			   (parser->token == '+' || parser->token == '-' || parser->token == '*' ||
				(product && decimal && parser->token == '/')))
		{
			GqlCapturedPrimaryKey leaf = {0};
			GqlNameSpan last;
			bool		literal;

			quotient |= parser->token == '/';
			next_capture_token(parser);
			if (!scan_captured_leaf(parser, &leaf, &literal) ||
				((!computed || quotient) && !literal))
				return false;
			decimal &= literal;
			last = leaf.property.bytes != 0 ? leaf.property : leaf.name;
			key->name.bytes = last.start + last.bytes - key->name.start;
			key->extra_terms += 2;
			*terms += 2;
		}
		if (parser->token != ')')
			return false;
		next_capture_token(parser);
		/* A sign inside parentheses belongs to a separate primary.
		 * It can raise a type or range error even without a dyadic
		 * operator. A later NULL term may skip this entire prefix. */
		key->requires_lazy |= !decimal && (key->grouped_sign != 0 || key->extra_terms != 0);
	}
	(*terms)++;
	return parser->token != '.';
}

static bool
same_captured_term(const GqlCapturedTerm *a, const GqlCapturedTerm *b)
{
	if (a->count != b->count)
		return false;
	for (int i = 0; i < a->count; i++)
	{
		const GqlCapturedPrimaryKey *x = &a->primaries[i];
		const GqlCapturedPrimaryKey *y = &b->primaries[i];

		if (x->distinct_occurrence || y->distinct_occurrence ||
			x->operator != y->operator || x->sign != y->sign ||
			x->grouped_sign != y->grouped_sign || x->grouped != y->grouped ||
			!same_capture_span(x->name, y->name) || !same_capture_span(x->property, y->property))
			return false;
	}
	return true;
}

static bool
capturable_additive_case_test(const GqlScalarExpr *test, int *remaining, bool simple)
{
	check_stack_depth();
	if (test->arithmetic_steps != NULL || --*remaining < 0)
		return false;
	switch (test->kind)
	{
		case GQL_SCALAR_AND:
		case GQL_SCALAR_XOR:
			if (simple)
				return false;
			pg_fallthrough;
		case GQL_SCALAR_OR:
			return capturable_additive_case_test(test->left, remaining, simple) &&
				capturable_additive_case_test(test->right, remaining, simple);
		case GQL_SCALAR_NOT:
			return !simple && capturable_additive_case_test(test->left, remaining, false);
		case GQL_SCALAR_COMPARE:
			if (--*remaining < 0 || !capturable_additive_case_leaf(test->right))
				return false;
			break;
		case GQL_SCALAR_IS_TEST:
			if (gql_is_truth_test(test->comparison))
				return !simple && capturable_additive_case_test(test->left, remaining, false);
			if (test->comparison != GQL_COMPARE_IS_NULL && test->comparison != GQL_COMPARE_IS_NOT_NULL)
				return false;
			break;
		default:
			return !simple && capturable_additive_case_leaf(test);
	}
	return --*remaining >= 0 &&
		(simple ? test->left->kind == GQL_SCALAR_CASE_OPERAND : capturable_additive_case_leaf(test->left));
}

static bool
capturable_additive_case(const GqlScalarExpr *arm, int *remaining, bool simple)
{
	for (;;)
	{
		/* Count the branch and its result in addition to the predicate. */
		*remaining -= 2;
		if (*remaining < 0 ||
			!capturable_additive_case_test(arm->left, remaining, simple) ||
			!capturable_additive_case_leaf(arm->right))
			return false;
		if (!arm->continues_conditional)
			return arm->otherwise == NULL ||
				(--*remaining >= 0 && capturable_additive_case_leaf(arm->otherwise));
		arm = arm->otherwise;
	}
}

static bool
capturable_additive_seed(const GqlScalarExpr *expr, int *remaining)
{
	check_stack_depth();
	if ((expr->arithmetic_steps != NULL && expr->captured_rhs_count != 0) || *remaining <= 0)
		return false;
	if (expr->kind == GQL_SCALAR_CASE)
		return capturable_additive_case(expr, remaining, false);
	--*remaining;
	switch (expr->kind)
	{
		case GQL_SCALAR_SIMPLE_CASE:
			return --*remaining >= 0 && capturable_additive_case_leaf(expr->left) &&
				capturable_additive_case(expr->right, remaining, true);
		case GQL_SCALAR_COALESCE:
			/* Flat COALESCE has a per-arm parse budget, not a bound on total inputs. */
			while (expr->continues_conditional)
			{
				*remaining -= 2;
				if (*remaining < 0 || !capturable_additive_leaf(expr->left))
					return false;
				expr = expr->right;
				Assert(expr->kind == GQL_SCALAR_COALESCE);
			}
			pg_fallthrough;
		case GQL_SCALAR_NULLIF:
			*remaining -= 2;
			return *remaining >= 0 &&
				capturable_additive_leaf(expr->left) && capturable_additive_leaf(expr->right);
		case GQL_SCALAR_ADD:
		case GQL_SCALAR_SUBTRACT:
		case GQL_SCALAR_MULTIPLY:
		case GQL_SCALAR_DIVIDE:
			return capturable_additive_seed(expr->left, remaining) &&
				(expr->right == NULL || capturable_additive_seed(expr->right, remaining));
		default:
			return capturable_additive_leaf(expr);
	}
}

static GqlScalarExpr *
compact_captured_arithmetic(GqlParser *parser, GqlScalarExpr *left, int depth,
							GqlScalarContext context, bool product, const char **scanned)
{
	GqlParser	end = *parser;
	int			capacity = 32;
	GqlCapturedTerm *captured = palloc_array(GqlCapturedTerm, capacity);
	StringInfoData steps;
	GqlScalarExpr *expr;
	GqlScalarExpr *roster = NULL;
	List	   *repeated_flags = NIL;
	int			count = 0;
	int			terms = 0;
	int			roster_terms = 0;
	bool		predicate = scalar_predicate_context(context);
	int			first_scalar_terms = parser->nscalar_terms;
	int			remaining = predicate ? GQL_QUERY_MAX_WRITE_TERMS - parser->nwrite_terms :
		GQL_QUERY_MAX_RESULT_TERMS - parser->nresult_terms;
	bool		has_property = false;
	int			seed_terms = GQL_QUERY_MAX_RESULT_TERMS;
	bool		computed = product || capturable_additive_seed(left, &seed_terms);
	bool		lazy_rhs = false;
	bool		first_unit_product = false;
	bool		fits;

	pq_begintypsend(&steps);
	do
	{
		GqlParser	next = end;
		GqlCapturedPrimaryKey primaries[GQL_MAX_CAPTURED_FACTORS];
		GqlCapturedTerm key = {.primaries = primaries, .count = 1};
		List	   *term_flags = NIL;
		int			index = 0;
		int			width = 1;
		bool		negative_product = false;
		bool		adjacent_minus;
		bool		complete;

		key.primaries[0] = (GqlCapturedPrimaryKey) {0};
		if (parser->flags != NULL)
			next.flags = &term_flags;
		next_token(&next);
		adjacent_minus = !product && end.token == '-' && next.token == '-' && next.start == end.cursor;
		complete = scan_captured_primary(&next, &key.primaries[0], product, computed, &width);
		if (complete && !product && !key.primaries[0].grouped &&
			key.primaries[0].sign == 0 &&
			*key.primaries[0].name.start == '$' && next.token == '*')
		{
			GqlParser	units = next;
			int			unit_terms = 0;
			bool		sign = false;

			scan_unit_factor_prefix(&units, &sign, NULL, &unit_terms);
			if (unit_terms != 0 && units.token != '*' && units.token != '/' && units.token != '.')
			{
				next = units;
				width += unit_terms;
				negative_product = sign;
				key.unit_product = true;
			}
		}
		while (complete && !product && (next.token == '*' || next.token == '/'))
		{
			if (key.count == GQL_MAX_CAPTURED_FACTORS)
			{
				complete = false;
				break;
			}
			key.primaries[key.count] = (GqlCapturedPrimaryKey) {.operator = next.token};
			width++;
			next_capture_token(&next);
			complete = scan_captured_primary(&next, &key.primaries[key.count++], false, computed, &width);
		}
		while (complete && index < count && !same_captured_term(&captured[index], &key))
			index++;
		if (!complete || (adjacent_minus && key.count == 1) || index == GQL_MAX_CAPTURED_TERMS)
		{
			list_free_deep(term_flags);
			if (next.text != NULL)
				pfree(next.text);
			break;
		}
		if (index == count)
		{
			GqlCapturedTerm *entry;

			/* The normal parse of the roster emits flags for the first occurrence. */
			list_free_deep(term_flags);
			if (count == capacity)
			{
				capacity = Min(2 * capacity, GQL_MAX_CAPTURED_TERMS);
				captured = repalloc_array(captured, GqlCapturedTerm, capacity);
			}
			entry = &captured[count++];
			entry->first = end;
			entry->unit_product = key.unit_product;
			if (index == 0)
				first_unit_product = key.unit_product;
			entry->count = key.count;
			entry->primaries = palloc_array(GqlCapturedPrimaryKey, key.count);
			memcpy(entry->primaries, key.primaries, key.count * sizeof(key.primaries[0]));
			roster_terms += 2 * key.count;
			for (int i = 0; i < key.count; i++)
			{
				has_property |= key.primaries[i].property.bytes != 0;
				lazy_rhs |= !product && key.primaries[i].requires_lazy;
				roster_terms += (key.primaries[i].sign != 0) + (key.primaries[i].grouped_sign != 0) +
					key.primaries[i].extra_terms;
			}
		}
		else
		{
			captured[index].unit_product |= key.unit_product;
			append_capture_flags(&repeated_flags, term_flags);
		}
		/* Apply a negative unit product through the additive operator. */
		pq_sendbyte(&steps, product ? (end.token == '*' ? GQL_SCALAR_MULTIPLY : GQL_SCALAR_DIVIDE) :
					 ((end.token == '-') != negative_product ? GQL_SCALAR_SUBTRACT : GQL_SCALAR_ADD));
		pq_sendbyte(&steps, index);
		terms += width;
		next.flags = parser->flags;
		end = next;
	} while (product ? end.token == '*' || end.token == '/' :
			 ((end.token == '+' || end.token == '-') && repeated_additive_operand_start(&end)));

	if (scanned != NULL)
		*scanned = end.start;
	fits = terms + (predicate ? 0 : 2) <= remaining;
	/* Keep short predicates, nested sums and input keys on their existing paths. */
	if (count == 0 || roster_terms > remaining ||
		(product ? (end.token == '*' || end.token == '/' || fits) :
		 ((lazy_rhs || !has_property || parser->exists_depth > 0 ||
		   context == GQL_SCALAR_INPUT_ORDER || predicate) && fits)))
	{
		if (end.text != parser->text && end.text != NULL)
			pfree(end.text);
		pfree(steps.data);
		list_free_deep(repeated_flags);
		for (int i = 0; i < count; i++)
			pfree(captured[i].primaries);
		pfree(captured);
		return left;
	}

	*parser = end;
	expr = make_scalar_expr(parser, product ? GQL_SCALAR_MULTIPLY : GQL_SCALAR_ADD, context);
	expr->left = left;
	for (int i = 0; i < count; i++)
	{
		GqlCapturedTerm *entry = &captured[i];
		GqlParser  *first = &entry->first;
		GqlScalarExpr *operand;

		first->nresult_terms = parser->nresult_terms;
		first->nwrite_terms = parser->nwrite_terms;
		first->nscalar_terms = parser->nscalar_terms;
		first->numeric_scratch = parser->numeric_scratch;
		next_token(first);
		operand = parse_scalar_atom(first, depth, context, false);
		/* Only the first right operand is paired with the seed.
		 * Later operations see the running result. A removed *1
		 * still supplies an integer peer even on a repeated term. */
		if (entry->unit_product)
			parameter_integer_peer(parser, operand);
		if (i == 0 && entry->count == 1 && !first_unit_product)
			parameter_arithmetic_pair(parser, left, operand);
		for (int j = 1; j < entry->count; j++)
		{
			GqlScalarExpr *term = make_scalar_expr(first,
												 entry->primaries[j].operator == '*' ? GQL_SCALAR_MULTIPLY : GQL_SCALAR_DIVIDE,
												 context);

			term->left = operand;
			next_token(first);
			term->right = parse_scalar_atom(first, depth, context, false);
			if (j == 1)
				parameter_arithmetic_pair(parser, operand, term->right);
			operand = term;
		}
		pfree(entry->primaries);
		parser->nresult_terms = first->nresult_terms;
		parser->nwrite_terms = first->nwrite_terms;
		parser->nscalar_terms = first->nscalar_terms;
		parser->numeric_scratch = first->numeric_scratch;
		if (first->text != NULL)
			pfree(first->text);
		if (roster == NULL)
			roster = operand;
		else
		{
			/* Keep ordinary name resolution and operand type inference. */
			GqlScalarExpr *link = make_scalar_expr(parser, GQL_SCALAR_ADD, context);

			link->left = roster;
			link->right = operand;
			roster = link;
		}
	}
	pfree(captured);
	append_capture_flags(parser->flags, repeated_flags);
	/* The planner still needs the original width to restrict wide predicates. */
	if (predicate)
		parser->nscalar_terms = Max(parser->nscalar_terms, first_scalar_terms + terms);
	expr->right = roster;
	expr->arithmetic_steps = pq_endtypsend(&steps);
	expr->captured_rhs_count = count;
	expr->captured_lazy_rhs = lazy_rhs;
	/* A seed outside the replay language stays under its SQL NULL guard.
	 * In this case the scanner accepts only simple right inputs and signs. */
	expr->captured_sql_seed = lazy_rhs && !computed;
	return expr;
}

static GqlScalarExpr *
compact_literal_concat(GqlParser *parser, GqlScalarExpr *left, GqlScalarContext context,
					   const char **scanned)
{
	GqlParser	end = *parser;
	const char *start = parser->cursor;
	const char *last = NULL;
	StringInfoData joined;
	int			remaining = scalar_result_context(context) ?
		GQL_QUERY_MAX_RESULT_TERMS - parser->nresult_terms :
		GQL_QUERY_MAX_WRITE_TERMS - parser->nwrite_terms;
	int			count = 0;
	GqlScalarExpr *expr;
	GqlScalarExpr *literal;
	JsonbValue	value;

	initStringInfo(&joined);
	do
	{
		GqlParser	part = end;
		GqlParser	after;

		next_token(&part);
		if (!ascii_concat_literal(&part, GQL_MAX_STRING_CHARS - joined.len))
		{
			if (part.text != NULL)
				pfree(part.text);
			break;
		}
		after = part;
		next_token(&after);
		if (after.token == '.' || after.token == '+' || after.token == '-' ||
			after.token == '*' || after.token == '/')
		{
			if (after.text != NULL)
				pfree(after.text);
			pfree(part.text);
			break;
		}
		appendBinaryStringInfo(&joined, part.text, part.quoted_length);
		pfree(part.text);
		last = part.cursor;
		end = after;
		count++;
	} while (end.token == TOKEN_CONCAT);
	*scanned = end.start;
	if (count < 2 || count <= remaining / 2)
	{
		if (end.text != parser->text && end.text != NULL)
			pfree(end.text);
		pfree(joined.data);
		return left;
	}

	/*
	 * ASCII starts a new NFC segment. A single bounded suffix preserves
	 * the left fold, including truncation of excess spaces.
	 */
	*parser = end;
	expr = make_scalar_expr(parser, GQL_SCALAR_CONCAT, context);
	literal = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
	value.type = jbvString;
	value.val.string.val = joined.data;
	value.val.string.len = joined.len;
	literal->value.literal = JsonbValueToJsonb(&value);
	pfree(joined.data);
	record_exists_scalar_literal(parser, context, &literal->value, start, last);
	expr->left = left;
	expr->right = literal;
	if (scalar_predicate_context(context))
		parser->folded_predicate_terms = true;
	return expr;
}

static bool scan_concat_primary(GqlParser *parser, int depth, int *terms);

static bool
scan_concat_argument(GqlParser *parser, int depth, int *terms)
{
	if (!scan_concat_primary(parser, depth, terms))
		return false;
	while (parser->token == TOKEN_CONCAT)
	{
		++*terms;
		next_capture_token(parser);
		if (!scan_concat_primary(parser, depth, terms))
			return false;
	}
	return true;
}

static bool
scan_concat_primary(GqlParser *parser, int depth, int *terms)
{
	bool		slice;
	bool		normalize;
	bool		choice;
	bool		coalesce;
	bool		grouped = parser->token == '(';

	if (depth > GQL_QUERY_MAX_SCALAR_NESTING || ++*terms > GQL_QUERY_MAX_RESULT_TERMS)
		return false;
	if (name_followed_by(parser, '.'))
	{
		if (!scan_captured_property(parser))
			return false;
	}
	else if (parser->token == '+' || parser->token == '-')
	{
		++*terms;
		next_capture_token(parser);
		if (foldable_decimal_digits(parser->token, parser->text) == 0)
			return false;
	}
	else if (!string_token(parser) && parser->token != TOKEN_PARAMETER && !keyword(parser, "NULL") &&
			 !keyword(parser, "TRUE") && !keyword(parser, "FALSE") &&
			 foldable_decimal_digits(parser->token, parser->text) == 0)
	{
		slice = keyword(parser, "LEFT") || keyword(parser, "RIGHT");
		normalize = keyword(parser, "NORMALIZE");
		coalesce = keyword(parser, "COALESCE");
		choice = coalesce || keyword(parser, "NULLIF");
		/* These operations add no warnings or feature flags of their own. */
		if (!grouped)
		{
			if (!(slice || normalize || choice || keyword(parser, "TRIM") ||
				  keyword(parser, "UPPER") || keyword(parser, "LOWER")) ||
				!regular_function_token(parser))
				return false;
			next_capture_token(parser);
		}
		next_capture_token(parser);
		if (!scan_concat_argument(parser, depth + 1, terms))
			return false;
		if (slice || choice || (normalize && parser->token == ','))
		{
			if (parser->token != ',')
				return false;
			next_capture_token(parser);
			if (normalize)
			{
				if (normal_form(parser) == GQL_NORMAL_UNSPECIFIED)
					return false;
				next_capture_token(parser);
			}
			else
			{
				for (;;)
				{
					if (!scan_concat_argument(parser, depth + 1, terms))
						return false;
					if (!coalesce || parser->token != ',')
						break;
					++*terms;
					next_capture_token(parser);
				}
			}
		}
		if (parser->token != ')')
			return false;
	}
	next_capture_token(parser);
	return true;
}

static GqlScalarExpr *
compact_captured_concat(GqlParser *parser, GqlScalarExpr *left, int depth,
						GqlScalarContext context, const char **scanned)
{
	/*
	 * Recognize and fold a chain of concatenated string or list primary
	 * operands into a compact captured-concatenation descriptor when the
	 * operand sequence fits within the fixed capture budget.
	 */
	GqlParser	end = *parser;
	GqlNameSpan	primaries[GQL_MAX_CAPTURED_PRIMARIES];
	StringInfoData steps;
	GqlScalarExpr *expr;
	GqlScalarExpr *roster = NULL;
	List	   *repeated_flags = NIL;
	int			count = 0;
	int			width = 0;
	bool		case_suffix = false;
	int			roster_width = 0;
	int			first_scalar_terms = parser->nscalar_terms;
	int			remaining = scalar_result_context(context) ?
		GQL_QUERY_MAX_RESULT_TERMS - parser->nresult_terms :
		GQL_QUERY_MAX_WRITE_TERMS - parser->nwrite_terms;

	pq_begintypsend(&steps);
	do
	{
		GqlParser	next = end;
		GqlNameSpan span;
		List	   *primary_flags = NIL;
		int			terms = 1;
		int			index = 0;

		if (parser->flags != NULL)
			next.flags = &primary_flags;
		next_token(&next);
		span.start = next.start;
		if (!scan_concat_primary(&next, 0, &terms) ||
			next.token == '.' || next.token == ':' || keyword(&next, "IS") ||
			next.token == '+' || next.token == '-' || next.token == '*' || next.token == '/')
		{
			/* A CASE, including one inside a primary, stops this scan.
			 * Its arms have independent budgets. Compact a repeated
			 * prefix before it even if the prefix alone fits. Leave
			 * the whole next operand to the ordinary parser. */
			case_suffix = keyword(&next, "CASE");
			list_free_deep(primary_flags);
			if (next.text != NULL)
				pfree(next.text);
			break;
		}
		span.bytes = next.start - span.start;
		while (index < count &&
			   (span.bytes != primaries[index].bytes ||
				memcmp(span.start, primaries[index].start, span.bytes) != 0))
			index++;
		if (index == count)
		{
			list_free_deep(primary_flags);
			if (count == lengthof(primaries) || roster_width + terms > remaining)
			{
				if (next.text != NULL)
					pfree(next.text);
				break;
			}
			primaries[count++] = span;
			roster_width += terms;
		}
		else
			append_capture_flags(&repeated_flags, primary_flags);
		pq_sendbyte(&steps, index);
		width += terms;
		next.flags = parser->flags;
		end = next;
	} while (end.token == TOKEN_CONCAT);
	*scanned = end.start;
	if ((!case_suffix && width <= remaining) || width == roster_width)
	{
		if (end.text != parser->text && end.text != NULL)
			pfree(end.text);
		pfree(steps.data);
		list_free_deep(repeated_flags);
		return left;
	}

	*parser = end;
	expr = make_scalar_expr(parser, GQL_SCALAR_CONCAT, context);
	for (int i = 0; i < count; i++)
	{
		GqlParser	first = *parser;
		GqlScalarExpr *operand;

		first.cursor = primaries[i].start;
		first.token = TOKEN_CONCAT;
		next_token(&first);
		operand = parse_scalar_atom(&first, depth, context, false);
		Assert(first.start == primaries[i].start + primaries[i].bytes);
		parser->nresult_terms = first.nresult_terms;
		parser->nwrite_terms = first.nwrite_terms;
		parser->nscalar_terms = first.nscalar_terms;
		parser->numeric_scratch = first.numeric_scratch;
		if (first.text != NULL)
			pfree(first.text);
		if (roster == NULL)
			roster = operand;
		else
		{
			GqlScalarExpr *link = make_scalar_expr(parser, GQL_SCALAR_CONCAT, context);

			link->left = roster;
			link->right = operand;
			roster = link;
		}
	}
	append_capture_flags(parser->flags, repeated_flags);
	if (scalar_predicate_context(context))
		parser->nscalar_terms = Max(parser->nscalar_terms, first_scalar_terms + width);
	expr->left = left;
	expr->right = roster;
	expr->concat_steps = pq_endtypsend(&steps);
	expr->concat_rhs_count = count;
	return expr;
}

/* Preserve reference types across a projected column in CALL and NEXT.
 * Ordinary SQL output uses JSONB and therefore cannot convey this distinction. */
static uint32
input_object_family(const GqlQuery *query, const GqlExpr *ref)
{
	const char *field = NULL;

	while (ref)
	{
		ListCell   *cell;
		const GqlExpr *column = NULL;

		/* §20.9 SR 8. MIN and MAX retain the operand type. Do this
		 * before lower_object_comparison can fold unlike families. */
		if (ref->kind == GQL_EXPR_AGGREGATE &&
			(ref->aggregate == GQL_AGG_MIN || ref->aggregate == GQL_AGG_MAX))
		{
			ref = ref->operand;
			continue;
		}
		if (ref->kind == GQL_EXPR_COMPOUND && ref->compound)
			return field ? table_field_family(ref->compound, field) : ref->compound->object_family;
		if (ref->kind == GQL_EXPR_PROPERTY && !field && !ref->operand)
			field = ref->property;
		else if (ref->kind != GQL_EXPR_VARIABLE)
			break;
		if (!query || !query->select_input)
			break;

		query = query->select_input;
		foreach(cell, query->projections)
		{
			const GqlExpr *item = lfirst(cell);
			const char *name = item->alias ? item->alias : item->variable;

			if (name && ref->variable && strcmp(name, ref->variable) == 0)
			{
				column = item;
				break;
			}
		}
		ref = column;
	}
	return 0;
}

/* §19.3. Unlike families cannot compare equal. Test each operand for
 * NULL, including nullable references returned by conditional expressions. */
static void
lower_object_comparison(GqlParser *parser, GqlScalarExpr *expr, const GqlScalarExpr *lhs, GqlScalarContext context, const char *op)
{
	uint32		left = lhs->object_family;
	uint32		right = expr->right->object_family;
	GqlScalarExpr *test;
	GqlScalarExpr *answer;
	JsonbValue	result = {.type = jbvBool};

	if (parser->flags)
	{
		if (left != right)
			flag_feature(parser, "GA04", op);
		else
			flag_comparison_domain(parser, lhs, expr->right, context, op);
		return;
	}
	if (left == right)
		return;
	test = make_scalar_expr(parser, GQL_SCALAR_AND, context);
	test->left = make_scalar_expr(parser, GQL_SCALAR_IS_TEST, context);
	test->left->left = expr->left;
	test->left->comparison = GQL_COMPARE_IS_NOT_NULL;
	test->right = make_scalar_expr(parser, GQL_SCALAR_IS_TEST, context);
	test->right->left = expr->right;
	test->right->comparison = GQL_COMPARE_IS_NOT_NULL;
	answer = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
	/* IV010: scalar values precede graphs, which precede binding tables. */
	result.val.boolean = expr->comparison == GQL_COMPARE_NE ||
		(left < right && (expr->comparison == GQL_COMPARE_LT || expr->comparison == GQL_COMPARE_LE)) ||
		(left > right && (expr->comparison == GQL_COMPARE_GT || expr->comparison == GQL_COMPARE_GE));
	answer->value.literal = JsonbValueToJsonb(&result);
	expr->kind = GQL_SCALAR_CASE;
	expr->left = test;
	expr->right = answer;
}

static GqlScalarExpr *
parse_scalar_expr(GqlParser *parser, int depth, int min_precedence, GqlScalarContext context)
{
	/*
	 * Parse a GQL scalar value expression using precedence climbing over
	 * binary arithmetic, concatenation, comparison, boolean (AND, OR, XOR),
	 * and postfix predicate operators while enforcing expression complexity
	 * budgets for the active clause context.
	 */
	GqlScalarExpr *left;
	const char *start = parser->start;
	const char *first_end = parser->cursor;
	const char *first_text = parser->text;
	int			first_token = parser->token;
	int		   *budget = scalar_result_context(context) ? &parser->nresult_terms : &parser->nwrite_terms;
	int			first_terms = *budget;
	bool		predicate = scalar_predicate_context(context);
	bool		capture_arithmetic = wide_scalar_arm_syntax(parser, context) &&
		(scalar_result_context(context) || (predicate && !parser->inside_aggregate));
	bool		factor_complete = false;
	const char *addition_scan_end = start;
	const char *concat_scan_end = start;
	const char *capture_concat_end = start;

	check_stack_depth();
	if (min_precedence <= GQL_PREC_TEST && keyword(parser, "NOT"))
	{
		left = make_scalar_expr(parser, GQL_SCALAR_NOT, context);
		consume_logical_not(parser);
		left->left = parse_scalar_expr(parser, depth + 1, GQL_PREC_TEST, context);
		factor_complete = true;
	}
	else
		left = parse_scalar_atom(parser, depth, context, false);
	if (left->kind == GQL_SCALAR_REFERENCE && (parser->request_syntax || parser->flags))
		left->object_family = input_object_family(parser->flag_scope.query, left->reference);
	if (left->kind == GQL_SCALAR_FIELD)
		left->object_family = table_field_family(left->left, left->property_name);
	if (!factor_complete && min_precedence <= GQL_PREC_PRODUCT && capture_arithmetic &&
		(parser->token == '*' || parser->token == '/' || parser->token == '+' || parser->token == '-'))
	{
		bool		literal = foldable_decimal_start(parser, left, first_token, first_text, first_end);
		bool		dynamic = (first_token == TOKEN_PARAMETER && left->kind == GQL_SCALAR_LITERAL) ||
			(left->kind == GQL_SCALAR_REFERENCE && left->reference->kind == GQL_EXPR_PROPERTY &&
			 left->reference->operand == NULL && !OidIsValid(left->reference->type));

		if (parser->token == '*' || parser->token == '/')
		{
			GqlScalarExpr *prior = left;

			if (literal || dynamic)
				left = compact_leading_integer_term(parser, left, context, dynamic, depth);
			if (left == prior)
				left = compact_captured_arithmetic(parser, left, depth, context, true, NULL);
			dynamic = dynamic && left == prior;
		}
		if (min_precedence <= GQL_PREC_SUM && (parser->token == '+' || parser->token == '-'))
		{
			/* A captured product can have a nonliteral factor even when
			 * its seed was an integer literal. Replay the suffix in order
			 * so cancellation cannot mask overflow or intermediate rounding. */
			if (literal || dynamic)
				left = compact_literal_additions(parser, left, context,
												 dynamic || left->captured_rhs_count != 0);
		}
	}

	for (;;)
	{
		GqlScalarKind kind;
		int			precedence;
		GqlScalarExpr *expr;

		switch (parser->token)
		{
			case '*':
			case '/':
				kind = parser->token == '*' ? GQL_SCALAR_MULTIPLY : GQL_SCALAR_DIVIDE;
				break;
			case '+':
			case '-':
				kind = parser->token == '+' ? GQL_SCALAR_ADD : GQL_SCALAR_SUBTRACT;
				break;
			case TOKEN_CONCAT:
				kind = GQL_SCALAR_CONCAT;
				break;
			case '=':
			case TOKEN_NOT_EQUAL:
			case '<':
			case TOKEN_LEFT_ARROW:
			case TOKEN_LESS_EQUAL:
			case '>':
			case TOKEN_GREATER_EQUAL:
				kind = GQL_SCALAR_COMPARE;
				break;
			default:
				if (keyword(parser, "IS"))
					kind = GQL_SCALAR_IS_TEST;
				else if (keyword(parser, "AND"))
					kind = GQL_SCALAR_AND;
				else if (keyword(parser, "OR"))
					kind = GQL_SCALAR_OR;
				else if (keyword(parser, "XOR"))
					kind = GQL_SCALAR_XOR;
				else
					return left;
				break;
		}
		precedence = scalar_precedence(kind);
		Assert(precedence > 0);
		if (precedence < min_precedence)
			return left;
		if (kind == GQL_SCALAR_XOR && parser->flags != NULL)
			flag_feature(parser, "GE07", parser->start);
		if ((kind == GQL_SCALAR_AND || kind == GQL_SCALAR_OR) &&
			wide_scalar_arm_syntax(parser, context))
		{
			List	   *terms = list_make1(left);
			const char *op = kind == GQL_SCALAR_AND ? "AND" : "OR";
			int			max_terms = *budget;

			/* Bound each operand, not the length of a flat Boolean run. */
			do
			{
				*budget = first_terms;
				expr = make_scalar_expr(parser, kind, context);
				next_token(parser);
				expr->right = parse_scalar_expr(parser, depth, precedence + 1, context);
				terms = lappend(terms, expr);
				max_terms = Max(max_terms, *budget);
			} while (keyword(parser, op));
			*budget = max_terms;
			left = balance_scalar_logic(terms, 0, list_length(terms));
			list_free(terms);
			continue;
		}
		if (factor_complete && precedence >= GQL_PREC_TEST)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "parenthesize the preceding GQL Boolean factor before this operator");
		if (kind == GQL_SCALAR_CONCAT && wide_scalar_arm_syntax(parser, context) &&
			GetDatabaseEncoding() == PG_UTF8)
		{
			GqlScalarExpr *compacted = left;

			if (parser->start >= concat_scan_end)
				compacted = compact_literal_concat(parser, left, context, &concat_scan_end);
			if (compacted == left && parser->start >= capture_concat_end)
				compacted = compact_captured_concat(parser, left, depth, context, &capture_concat_end);
			if (compacted != left)
			{
				left = compacted;
				continue;
			}
		}
		if (precedence == GQL_PREC_SUM && capture_arithmetic &&
			parser->start >= addition_scan_end && repeated_additive_operand_start(parser))
		{
			const char *op_start = parser->start;

			left = compact_captured_arithmetic(parser, left, depth, context, false, &addition_scan_end);
			if (parser->start != op_start)
				continue;
		}
		if (kind == GQL_SCALAR_IS_TEST &&
			(expr = parse_normalized_suffix(parser, left, context, NULL)) != NULL)
		{
			left = expr;
			continue;
		}
		expr = make_scalar_expr(parser, kind, context);
		expr->left = left;
		if (parser->request_syntax &&
			(kind == GQL_SCALAR_ADD || kind == GQL_SCALAR_SUBTRACT ||
			 kind == GQL_SCALAR_MULTIPLY || kind == GQL_SCALAR_DIVIDE))
			expr->arithmetic_start = parser->start;
		if (kind == GQL_SCALAR_IS_TEST)
		{
			flag_null_test_operand(parser, left, first_token);
			expr->comparison = is_test_suffix(parser, context != GQL_SCALAR_WRITE, true);
			if (expr->comparison == GQL_COMPARE_BOOLEAN)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a supported GQL IS predicate");
			if (gql_is_truth_test(expr->comparison))
			{
				factor_complete = true;
				if (context == GQL_SCALAR_WHERE_OPERAND || context == GQL_SCALAR_INLINE_OPERAND)
					parser->where_truth_test = true;
			}
		}
		else
		{
			const char *operand_start = parser->cursor;
			const char *op = parser->start;
			const char *right_start;
			bool		adjacent_minus;

			if (kind == GQL_SCALAR_COMPARE)
				expr->comparison = comparison(parser);
			else
				next_token(parser);
			right_start = parser->start;
			adjacent_minus = kind == GQL_SCALAR_SUBTRACT &&
				parser->token == '-' && parser->start == operand_start;
			expr->right = parse_scalar_expr(parser, depth, precedence + 1, context);
			if (kind == GQL_SCALAR_CONCAT &&
				(scalar_is_byte_string(left) || scalar_is_byte_string(expr->right)))
				expr->byte_string_trim = true;
			if (kind == GQL_SCALAR_COMPARE)
			{
				check_comparison_end(parser);
				flag_comparison_operand(parser, left, start);
				flag_comparison_operand(parser, expr->right, right_start);
				lower_object_comparison(parser, expr, expr->left, context, op);
			}
			/* A multiplicative term is not itself a factor. */
			if (adjacent_minus && expr->right->kind != GQL_SCALAR_MULTIPLY &&
				expr->right->kind != GQL_SCALAR_DIVIDE)
			{
				parser->start = operand_start;
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a separator before unary minus after GQL subtraction");
			}
		}
		left = expr;
	}
}

static GqlScalarExpr *parse_write_value(GqlParser *parser, const List *groups);

static List *
parse_write_properties(GqlParser *parser, int *nproperties, bool insert, const List *groups)
{
	const char *start = parser->start;
	List	   *properties = NIL;

	if (parser->token != '{')
		return NIL;
	next_token(parser);
	if (insert && parser->token == '}')
		flag_feature(parser, "PGGQL_EMPTY_INSERT_PROPERTIES", start);
	if (parser->token != '}')
	{
		for (;;)
		{
			GqlUpdate  *update = palloc0(sizeof(GqlUpdate));

			if (++*nproperties > GQL_QUERY_MAX_UPDATES)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL insert properties");
			update->target = palloc0(sizeof(GqlExpr));
			update->target->kind = GQL_EXPR_PROPERTY;
			update->target->property = identifier(parser);
			expect_token(parser, ':');
			update->value = parse_write_value(parser, groups);
			properties = lappend(properties, update);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
	}
	expect_token(parser, '}');
	return properties;
}

static const GqlNodePattern *
insert_match_node(GqlQuery *query, const GqlNodePattern *node)
{
	for (int i = 0; node->name != NULL && i < query->npatterns; i++)
		if (query->patterns[i].nedges == 0 && query->patterns[i].nodes[0].name != NULL &&
			strcmp(node->name, query->patterns[i].nodes[0].name) == 0)
			return &query->patterns[i].nodes[0];
	return NULL;
}

static bool
has_insert_id_anchor(const GqlPredicate *predicate, const char *name)
{
	const GqlTest *test;

	if (predicate == NULL)
		return false;
	check_stack_depth();
	if (predicate->kind == GQL_PREDICATE_AND)
		return has_insert_id_anchor(predicate->data.operands.left, name) ||
			has_insert_id_anchor(predicate->data.operands.right, name);
	if (predicate->kind != GQL_PREDICATE_TEST)
		return false;
	test = &predicate->data.test;
	return test->right_expr == NULL && test->left->kind == GQL_EXPR_GRAPH_ID && test->comparison == GQL_COMPARE_EQ &&
		strcmp(test->left->variable, name) == 0;
}

static bool
insert_match_is_id_anchored(const GqlQuery *query)
{
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];
		const GqlNodePattern *node = &pattern->nodes[0];

		if (pattern->name != NULL || pattern->subpaths != NIL ||
			node->predicate != NULL || !has_insert_id_anchor(query->where, node->name))
			return false;
	}
	return true;
}

static GqlPageCount *
parse_page_count(GqlParser *parser, const char *message)
{
	GqlPageCount *count = palloc0(sizeof(GqlPageCount));

	if (parser->token == TOKEN_PARAMETER)
	{
		count->parameter = palloc(sizeof(GqlValue));
		*count->parameter = value(parser);
	}
	else
		count->literal = parse_unsigned_integer(parser, message, PG_INT64_MAX, 0, NULL);
	return count;
}

#include "aggregate_names.h"

static bool
scalar_contains_aggregate(const GqlScalarExpr *scalar)
{
	check_stack_depth();
	for (; scalar != NULL; scalar = gql_scalar_tail(scalar))
		if ((scalar->kind == GQL_SCALAR_REFERENCE && scalar->reference->kind == GQL_EXPR_AGGREGATE) ||
			scalar_contains_aggregate(scalar->left) ||
			(scalar->otherwise != NULL && scalar_contains_aggregate(scalar->right)))
			return true;
	return false;
}

static GqlExpr *
wrap_scalar_value(GqlScalarExpr *scalar, const GqlParser *start, GqlScalarContext context)
{
	GqlExpr    *expr;

	if (scalar->kind == GQL_SCALAR_REFERENCE && !scalar->assignment_bounds && !scalar->assignment_test &&
		!(scalar_result_allows_exists(context) && scalar->reference->kind == GQL_EXPR_EXISTS))
	{
		scalar->reference->nested_value_expression |= scalar->nested_value_expression;
		if (scalar->reference->direct_property_source && !scalar_direct_property_source(scalar))
			scalar->reference->direct_property_source = false;
		return scalar->reference;
	}
	expr = palloc0(sizeof(GqlExpr));
	expr->kind = GQL_EXPR_COMPOUND;
	expr->position = expression_position(start);
	expr->compound = scalar;
	expr->unit_scalar = (scalar_projection_context(context) || context == GQL_SCALAR_RESULT) &&
		!start->inside_aggregate &&
		scalar_contains_aggregate(scalar);
	return expr;
}

/*
 * §16.3 GR6. LET fields are normally substituted at each reference, so a
 * second declaration in MATCH would otherwise become an unrelated binding.
 * Bind the pattern under a private name and join on equality. Keeping the
 * LET projection also preserves its value when OPTIONAL MATCH finds no row.
 */
static void
join_let_bindings(GqlParser *parser, GqlQuery *query, int first_index)
{
	List	   *declared = NIL;
	List	   *conditions = NIL;
	ListCell   *cell;

	if (parser->flags != NULL || parser->let_bindings == NIL)
		return;
	for (int i = first_index; i < query->npatterns; i++)
		declared = collect_yield_pattern_names(&query->patterns[i], declared, false);
	foreach(cell, parser->let_bindings)
	{
		const GqlLetBinding *binding = lfirst(cell);
		GqlScalarExpr *value;
		GqlPredicate *predicate;
		GqlTest    *test;
		char	   *hidden;

		if (binding->owner == NULL || !binding_name_in_list(binding->name, declared) ||
			binding_name_in_list(binding->name, parser->pattern_let_names))
			continue;
		hidden = psprintf(GQL_PRIVATE_PREFIX "let_%d_%s", ++parser->nyield_hidden, binding->name);
		for (int i = first_index; i < query->npatterns; i++)
			rename_yield_pattern(&query->patterns[i], binding->name, hidden);
		rename_yield_predicate(query->where, binding->name, hidden);
		value = copy_scalar_expr(binding->value);
		predicate = palloc0(sizeof(GqlPredicate));
		predicate->kind = GQL_PREDICATE_TEST;
		test = &predicate->data.test;
		test->comparison = GQL_COMPARE_EQ;
		test->left = palloc0(sizeof(GqlExpr));
		test->left->kind = GQL_EXPR_VARIABLE;
		test->left->variable = hidden;
		test->left->position = value->position;
		if (value->kind == GQL_SCALAR_LITERAL && value->value.graph_value == NULL)
		{
			test->right = value->value;
			test->right.literal_start = NULL;
			test->right.literal_bytes = 0;
			test->right.scalar_literal_slot = false;
		}
		else
			test->right_expr = wrap_scalar_value(value, parser, GQL_SCALAR_WHERE_OPERAND);
		conditions = lappend(conditions, predicate);
	}
	if (conditions != NIL)
	{
		if (query->where != NULL)
			conditions = lcons(query->where, conditions);
		query->where = balance_predicates(GQL_PREDICATE_AND, conditions, 0, list_length(conditions));
		list_free(conditions);
	}
	list_free(declared);
}

static GqlExpr *
parse_where_value(GqlParser *parser, GqlValue *literal, bool clause_where, GqlScalarExpr **operand)
{
	GqlParser	start = *parser;
	GqlScalarContext context = clause_where ? GQL_SCALAR_WHERE_OPERAND : GQL_SCALAR_INLINE_OPERAND;
	GqlScalarExpr *scalar = parse_scalar_expr(parser, 0, GQL_PREC_CONCAT, context);
	GqlExpr    *expr;

	/* Simple predicate operands already count toward the filter limit. */
	if (scalar->kind == GQL_SCALAR_LITERAL ||
		(scalar->kind == GQL_SCALAR_REFERENCE && scalar->reference->kind != GQL_EXPR_AGGREGATE &&
		 scalar->reference->kind != GQL_EXPR_EXISTS))
	{
		parser->nwrite_terms = start.nwrite_terms;
		parser->nscalar_terms = start.nscalar_terms;
	}
	if (literal == NULL)
	{
	GqlScalarExpr *test = parse_normalized_suffix(parser, scalar, context, NULL);

		if (test != NULL)
			scalar = test;
		flag_null_test_operand(parser, scalar, start.token);
	}
	*operand = scalar;
	if (literal != NULL || comparison_token(parser->token))
		flag_comparison_operand(parser, scalar, start.start);
	if (scalar->kind == GQL_SCALAR_LITERAL && scalar->value.graph_value == NULL && literal != NULL)
	{
		*literal = scalar->value;
		literal->comparison_literal_has_context = scalar->default_null_type || scalar->inlined_let ||
			scalar->value_subquery || scalar->declared_type || scalar->assignment_test || scalar->assignment_bounds;
		/* The caller records simple comparison slots only for open properties. */
		literal->literal_start = NULL;
		literal->literal_bytes = 0;
		literal->scalar_literal_slot = false;
		return NULL;
	}
	expr = wrap_scalar_value(scalar, &start, context);
	if (clause_where && parser->flag_scope.predicate_groups != NIL &&
		is_mapped_group_expression(expr, parser->flag_scope.predicate_groups))
		flag_feature(parser, "PGGQL_GROUP_MEMBER_PREDICATE", start.start);
	return expr;
}

static GqlExpr *
scalar_value_expression(GqlParser *parser, int depth, GqlScalarContext context)
{
	GqlParser	start = *parser;
	GqlScalarExpr *compound = parse_scalar_expr(parser, depth, 1, context);

	return wrap_scalar_value(compound, &start, context);
}

static bool exists_references_binding(const GqlQuery *match, const GqlBindingSearch *outer);
static bool page_references_binding(const GqlPageClause *page, const GqlQuery *result,
								   const GqlBindingSearch *search);

static bool
binding_matches(const char *name, const GqlBindingSearch *search)
{
	if (name == NULL)
		return false;
	for (; search->outer != NULL; search = search->outer)
		if (binding_name_in_list(name, search->locals))
			return false;
	return search->test(name, search->context);
}

static bool
expr_references_binding(const GqlExpr *expr, const GqlBindingSearch *search)
{
	if (expr == NULL)
		return false;
	check_stack_depth();
	if (expr->kind == GQL_EXPR_EXISTS)
	{
		/* §§20.12 SR10, 16.3 SR25. RETURN and ORDER BY can use an
		 * outer field without an intervening search condition. Only
		 * the initial keys precede the child's declarations. Do not
		 * cross a second WHERE or a deeper child. */
		if (search->simple_condition && search->descend)
		{
			const GqlQuery *match = expr->exists_match;
			GqlBindingSearch local = {.outer = search, .simple_condition = true};
			ListCell   *cell;
			bool		found = false;

			if (!fixed_child_headings(match))
				return false;
			if (page_references_binding(&match->initial_page, NULL, &local))
				return true;
			for (int i = 0; i < match->npatterns; i++)
				local.locals = collect_yield_pattern_names(&match->patterns[i], local.locals, true);
			found = page_references_binding(&match->input_page, NULL, &local) ||
				(match->grouping == GQL_GROUP_NONE && !match->distinct &&
				 page_references_binding(&match->result_page, match, &local));
			foreach(cell, match->projections)
				if (expr_references_binding(lfirst(cell), &local))
				{
					found = true;
					break;
				}
			list_free(local.locals);
			return found;
		}
		return search->descend && exists_references_binding(expr->exists_match, search);
	}
	/* A projected scalar does not establish a property owner. For a
	 * property keep the planner's existing owner resolution unless the
	 * projection names a variable. Do not infer a required parent from
	 * an ambiguous owner in a feature diagnostic. */
	if (search->sort_projections && expr->variable)
	{
		ListCell   *cell;

		foreach(cell, search->sort_projections)
		{
			const GqlExpr *item = lfirst(cell);

			if (same_binding_name(item->alias, expr->variable) &&
				(search->simple_condition || expr->kind == GQL_EXPR_VARIABLE ||
				 (expr->kind == GQL_EXPR_PROPERTY && item->kind == GQL_EXPR_VARIABLE)))
				return false;
		}
	}
	return binding_matches(expr->variable, search) ||
		scalar_references_binding(expr->compound, search) ||
		expr_references_binding(expr->operand, search);
}

bool
gql_expr_uses_binding(const GqlExpr *expr, GqlBindingTest test, const void *context, bool descend)
{
	GqlBindingSearch search = {.test = test, .context = context, .descend = descend, .select_scope = true};

	return expr_references_binding(expr, &search);
}

static bool
scalar_references_binding(const GqlScalarExpr *scalar, const GqlBindingSearch *search)
{
	check_stack_depth();
	for (; scalar != NULL; scalar = gql_scalar_tail(scalar))
	{
		/* §§16.3 SR25, 20.7. A CASE result is in the enclosing
		 * condition even when unreachable. Skip only the selector or
		 * WHEN condition. gql_scalar_tail visits the next branch, or
		 * the final THEN when there is no ELSE. */
		bool		results_only = search->simple_condition &&
			(scalar->kind == GQL_SCALAR_CASE || scalar->kind == GQL_SCALAR_SIMPLE_CASE);

		if (expr_references_binding(scalar->reference, search) ||
			(!results_only && scalar_references_binding(scalar->left, search)) ||
			(scalar->otherwise != NULL && scalar_references_binding(scalar->right, search)))
			return true;
	}
	return false;
}

static bool
predicate_references_binding(const GqlPredicate *predicate, const GqlBindingSearch *search)
{
	if (predicate == NULL)
		return false;
	check_stack_depth();
	if (predicate->kind == GQL_PREDICATE_TEST)
		return expr_references_binding(predicate->data.test.left, search) ||
			expr_references_binding(predicate->data.test.right_expr, search);
	return predicate_references_binding(predicate->data.operands.left, search) ||
		predicate_references_binding(predicate->data.operands.right, search);
}

bool
gql_predicate_uses_pattern_binding(const GqlPredicate *predicate, GqlBindingTest test, const void *context)
{
	List	   *inputs = NIL;
	GqlBindingSearch search = {.test = test, .context = context, .descend = true,
		.select_scope = true, .procedure_inputs = &inputs};
	bool		used = predicate_references_binding(predicate, &search);

	list_free(inputs);
	return used;
}

/* §15.2. An explicit scope reads only its listed imports from the
 * caller. An implicit scope can read the caller from inside its body. */
static bool
call_references_binding(const GqlInlineCall *call, const GqlBindingSearch *caller)
{
	GqlBindingSearch locals = {.outer = caller, .descend = true,
		.select_scope = true, .procedure_inputs = caller->procedure_inputs};
	ListCell   *cell;
	bool		found;

	if (call->explicit_scope)
	{
		foreach(cell, call->names)
			if (binding_matches(lfirst(cell), caller))
				return true;
		return false;
	}
	foreach(cell, call->locals)
	{
		const GqlQuery *local = lfirst(cell);

		if (expr_references_binding(linitial(local->star_values), &locals))
		{
			list_free(locals.locals);
			return true;
		}
		locals.locals = lappend(locals.locals, linitial(local->let_names));
	}
	found = exists_references_binding(call->body, &locals);
	list_free(locals.locals);
	return found;
}

static bool
page_references_binding(const GqlPageClause *page, const GqlQuery *result,
						const GqlBindingSearch *search)
{
	GqlBindingSearch keys;
	GqlPageClause replay;

	/* §14.10 SR4. When projecting a pattern condition, resolve each
	 * reference inside an ordinary or DISTINCT result key against
	 * the public aliases, not just a key that is itself a variable.
	 * Do not let these aliases hide inputs of the RETURN expressions. */
	if (result && !result->is_select && result->grouping == GQL_GROUP_NONE &&
		(search->simple_condition || search->procedure_inputs))
	{
		/* Planning moves hidden inputs out of the result page. Keep
		 * them visible when rebuilding the parent's condition site. */
		if (result->terminal_inputs)
		{
			replay = *page;
			replay.order_by = result->terminal_inputs;
			page = &replay;
		}
		keys = *search;
		keys.sort_projections = result->projections;
		search = &keys;
		result = NULL;
	}

	for (; page != NULL; page = page->next)
	{
		ListCell   *cell;

		foreach(cell, page->order_by)
		{
			const GqlOrderKey *key = lfirst(cell);

			/* Mirror the SELECT planner. A parenthesized variable in
			 * an expression can still refer to a same-named outer input. */
			if ((result == NULL || !is_result_alias(key->expr, result->projections) ||
				 (search->select_scope && result->is_select && !gql_legacy_select_grouping &&
				  (!result->distinct || result->group_by != NIL) && key->expr->nested_value_expression)) &&
				expr_references_binding(key->expr, search))
				return true;
		}
	}
	return false;
}

static bool
exists_references_binding(const GqlQuery *match, const GqlBindingSearch *outer)
{
	GqlBindingSearch search = {.outer = outer, .descend = true, .select_scope = outer->select_scope,
		.procedure_inputs = outer->procedure_inputs, .unpublished = outer->unpublished};
	ListCell   *cell;
	int			first = 0;

	check_stack_depth();
	if (!search.select_scope && (match->is_select || match->quantified || gql_has_path_selection(match)))
		return false;
	/* The arms of a compound query share their predecessor and fixed
	 * scope. Visit that NEXT producer once rather than once per arm. */
	if (search.procedure_inputs && match->inline_call && match->inline_call->shared_sql)
	{
		if (list_member_ptr(*search.procedure_inputs, match))
			return false;
		*search.procedure_inputs = lappend(*search.procedure_inputs, unconstify(GqlQuery *, match));
	}
	/* A nested FROM can read its caller, but cannot read its own
	 * pending aliases. Its output names shadow outer names afterwards. */
	if (search.select_scope && match->select_input != NULL)
	{
		if (exists_references_binding(match->select_input, outer))
			return true;
		foreach(cell, match->select_input->projections)
		{
			const GqlExpr *column = lfirst(cell);

			if (column->alias != NULL)
				search.locals = lappend(search.locals, column->alias);
		}
	}
	if (search.procedure_inputs && match->inline_call &&
		(match->inline_call->implicit_scope || match->inline_call->explicit_scope || match->call_input))
	{
		bool		used = call_references_binding(match->inline_call, &search);

		list_free(search.locals);
		return used;
	}
	if (page_references_binding(&match->initial_page, NULL, &search))
		goto found;
	for (int c = 0; c < Max(1, match->nmatch_clauses); c++)
	{
		const GqlMatchClause *clause = match->nmatch_clauses == 0 ? NULL : &match->match_clauses[c];
		int			end = clause == NULL ? match->npatterns : clause->end;

		/* A clause's own declarations are visible before its qualification. */
		for (int i = first; i < end; i++)
		{
			const GqlPattern *pattern = &match->patterns[i];

			search.locals = collect_pattern_elements(pattern, search.locals, 0);
			if (pattern->name != NULL)
				search.locals = lappend(search.locals, pattern->name);
			foreach(cell, pattern->subpaths)
			{
				const GqlSubpath *part = lfirst(cell);

				search.locals = lappend(search.locals, part->name);
			}
		}
		/* Repeated declarations also correlate on identity. */
		if (search.select_scope && !search.unpublished && match->select_input == NULL)
			foreach(cell, search.locals)
				if (binding_matches(lfirst(cell), outer))
					goto found;
		for (int i = first; i < end; i++)
		{
			const GqlPattern *pattern = &match->patterns[i];

			for (int j = 0; j <= pattern->nedges; j++)
				if (predicate_references_binding(pattern->nodes[j].predicate, &search) ||
					(j < pattern->nedges && predicate_references_binding(pattern->edges[j].predicate, &search)))
					goto found;
		}
		if (predicate_references_binding(clause == NULL ? match->where : clause->where, &search) ||
			(clause != NULL && page_references_binding(&clause->page_after, NULL, &search)))
			goto found;
		first = end;
	}
	if (predicate_references_binding(match->select_where, &search) ||
		expr_references_binding(match->select_having, &search) ||
		page_references_binding(&match->input_page, NULL, &search) ||
		page_references_binding(&match->result_page, match, &search))
		goto found;
	foreach(cell, match->projections)
		if (expr_references_binding(lfirst(cell), &search))
			goto found;
	foreach(cell, match->group_by)
	{
		const GqlExpr *key = lfirst(cell);

		if (((search.select_scope && match->is_select && !gql_legacy_select_grouping) ||
			 !is_result_alias(key, match->projections)) && expr_references_binding(key, &search))
			goto found;
	}
	if (search.procedure_inputs)
		foreach(cell, match->composite_steps)
		{
			const GqlCompositeStep *step = lfirst(cell);

			if (exists_references_binding(step->right, outer))
				goto found;
		}
	list_free(search.locals);
	return false;

found:
	list_free(search.locals);
	return true;
}

static bool
other_element_binding(const char *reference, const void *context)
{
	const char *local = context;

	return local == NULL || strcmp(reference, local) != 0;
}

static GqlPredicate *
parse_element_condition(GqlParser *parser, char *name, uint32 family)
{
	GqlPredicate *predicate = NULL;
	GqlQuotedMatchScope scope = {.element_name = name, .element_family = family,
		.outer = parser->quoted_match_scope};
	bool		wide = wide_filter_syntax(parser);
	List	   *rest = NIL;

	if (keyword(parser, "WHERE"))
	{
		const char *start = parser->start;

		if (name == NULL && parser->request_syntax)
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"a GQL inline WHERE requires an element variable declaration");
		next_token(parser);
		parser->quoted_match_scope = &scope;
		predicate = parse_predicate(parser, 0, false);
		parser->quoted_match_scope = scope.outer;
		if (parser->flags != NULL)
		{
			GqlBindingSearch search = {.test = other_element_binding, .context = name, .descend = true};

			if (name == NULL)
				flag_feature(parser, "PGGQL_ANONYMOUS_INLINE_WHERE", start);
			if (predicate_references_binding(predicate, &search))
				flag_feature(parser, "G041", start);
		}
		return predicate;
	}
	if (parser->token != '{')
		return NULL;

	parser->match_property_map = true;
	next_token(parser);
	parser->quoted_match_scope = &scope;
	for (;;)
	{
		GqlExpr    *property = palloc0(sizeof(GqlExpr));
		GqlPredicate *pair = palloc0(sizeof(GqlPredicate));
		GqlTest    *test = &pair->data.test;
		bool		folded_terms = parser->folded_predicate_terms;
		int			write_terms = parser->nwrite_terms;
		int			scalar_terms = parser->nscalar_terms;
		const char *right_start;

		count_filter(parser);
		property->kind = GQL_EXPR_PROPERTY;
		property->pattern_property = true;
		/* §16.3 SR 21, 25. The implicit left operand is EVAR.PROP.
		 * Carry the declared name into the predicate's child scope.
		 * An anonymous element has no user-visible reference. */
		property->variable = name;
		property->position = expression_position(parser);
		record_name_span(parser, &property->property_span);
		property->property = identifier(parser);
		expect_token(parser, ':');
		pair->kind = GQL_PREDICATE_TEST;
		test->left = property;
		test->comparison = GQL_COMPARE_EQ;
		test->inline_condition = true;
		if (wide)
		{
			parser->nwrite_terms = 0;
			parser->nscalar_terms = 0;
			parser->folded_predicate_terms = false;
		}
		right_start = parser->start;
		test->right_expr = scalar_value_expression(parser, 0, GQL_SCALAR_INLINE_OPERAND);
		/* §16.3 SR 21. The implicit equality retains every parameter
		 * occurrence inside the property value specification. */
		if (parser->null_parameters && test->right_expr->kind == GQL_EXPR_COMPOUND)
			collect_parameter_uses(parser, test->right_expr->compound, false);
		if (wide)
		{
			if (test->right_expr->kind == GQL_EXPR_COMPOUND &&
				test->right_expr->compound->kind == GQL_SCALAR_LITERAL)
			{
				test->right_expr->compound->value.literal_start = right_start;
				test->right_expr->compound->value.literal_bytes = parser->start - right_start;
				test->right_expr->compound->value.scalar_literal_slot = false;
			}
			pair->scalar_terms = parser->nscalar_terms;
			pair->folded_terms = parser->folded_predicate_terms;
			parser->nwrite_terms = write_terms;
			parser->nscalar_terms = scalar_terms;
			parser->folded_predicate_terms = folded_terms;
		}
		if (predicate == NULL)
			predicate = pair;
		else if (wide)
			rest = lappend(rest, pair);
		else
			predicate = gql_combine_predicates(GQL_PREDICATE_AND, predicate, pair);
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	parser->quoted_match_scope = scope.outer;
	predicate = finish_predicate_chain(GQL_PREDICATE_AND, predicate, rest);
	if (!name)
	{
		/* One owner for the whole conjunction, even after its comparisons
		 * are lowered to scalars. The closing brace identifies this map. */
		predicate->owner_family = family;
		predicate->owner_position = expression_position(parser);
	}
	expect_token(parser, '}');
	return predicate;
}

static GqlExpr *result_expression(GqlParser *parser, GqlScalarContext context, bool nested);
static void flag_ordering_domain(GqlParser *parser, const GqlExpr *operand, const GqlQuery *result,
								 bool aggregate_input, HTAB **cache, HTAB **open_cache, const char *start);

static GqlExpr *
aggregate_expression(GqlParser *parser, GqlAggregate aggregate, GqlScalarContext context, bool nested, int depth)
{
	GqlExpr    *expr = palloc0(sizeof(GqlExpr));

	parser->norder_ref_restrictions++;
	/* §5.3, §20.9 SR 4. The nearest enclosing aggregate suffices.
	 * Ordinary value-expression boundaries (parentheses, CASE, casts)
	 * do not reset containment. A horizontal aggregate inside a vertical
	 * one remains available through the direct SQL interface. */
	if (parser->inside_aggregate)
	{
		if (parser->request_syntax)
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"a GQL aggregate cannot contain another aggregate");
		flag_feature(parser, "PGGQL_NESTED_AGGREGATE", parser->start);
	}
	expr->kind = GQL_EXPR_AGGREGATE;
	expr->aggregate = aggregate;
	expr->position = expression_position(parser);
	if (aggregate == GQL_AGG_COLLECT_LIST)
	{
		flag_feature(parser, "GF10", parser->start);
		flag_feature(parser, "GV50", parser->start);
	}
	else if (aggregate >= GQL_AGG_STDDEV_SAMP)
		flag_feature(parser, "GF11", parser->start);
	if (parser->inside_aggregate && parser->flags != NULL)
		remember_ordinary_aggregate(parser, expr, false);
	else
		expr->aggregate_owner = parser->flag_scope.query;
	next_token(parser);
	expect_token(parser, '(');
	if (parser->token == '*')
	{
		if (aggregate != GQL_AGG_COUNT)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "only GQL COUNT accepts *");
		next_token(parser);
	}
	else
	{
		bool		inside_aggregate = parser->inside_aggregate;
		int			terms = parser->nscalar_terms;
		const char *operand_start;

		expr->distinct = keyword(parser, "DISTINCT");
		if (expr->distinct || keyword(parser, "ALL"))
			next_token(parser);
		operand_start = parser->start;
		parser->inside_aggregate = true;
		if (context == GQL_SCALAR_RETURN || context == GQL_SCALAR_RESULT ||
			context == GQL_SCALAR_GROUP_OPERAND ||
			terminal_sort_aggregate_syntax(context) ||
			input_sort_aggregate_syntax(context) || nested)
			expr->operand = scalar_value_expression(parser, depth, context);
		else
			expr->operand = result_expression(parser, context, true);
		/* §§20.9 SR 8 b and 22.14 CR 1. The operand sees the input
		 * scope even when the aggregate is a terminal sort key. */
		if (parser->flags != NULL && (aggregate == GQL_AGG_MIN || aggregate == GQL_AGG_MAX))
		{
			HTAB	   *domains = NULL;
			HTAB	   *open_domains = NULL;

			flag_ordering_domain(parser, expr->operand, NULL, true, &domains, &open_domains, operand_start);
			if (domains)
				hash_destroy(domains);
			if (open_domains)
				hash_destroy(open_domains);
		}
		if (!inside_aggregate && parser->wide_result_arms &&
			(scalar_projection_context(context) || context == GQL_SCALAR_INPUT_ORDER ||
			 context == GQL_SCALAR_RETURN_ORDER))
			expr->operand->scalar_terms = parser->nscalar_terms - terms;
		if (aggregate == GQL_AGG_PERCENTILE_CONT || aggregate == GQL_AGG_PERCENTILE_DISC)
		{
			expect_token(parser, ',');
			expr->percentile = parse_scalar_expr(parser, depth + 1, 1, GQL_SCALAR_RETURN);
			if (scalar_contains_aggregate(expr->percentile))
				parse_error(parser, parser->request_syntax ? ERRCODE_SYNTAX_ERROR : ERRCODE_GROUPING_ERROR,
							"GQL percentile argument cannot contain an aggregate");
		}
		parser->inside_aggregate = inside_aggregate;
	}
	expect_token(parser, ')');
	/* §20.4 SR 3. Aggregate arguments share the request dictionary.
	 * Collect them here once, including aggregates reached through
	 * scalar references. Neither argument is a direct projection. */
	if (parser->null_parameters && expr->operand)
	{
		if (expr->operand->kind == GQL_EXPR_COMPOUND)
			collect_parameter_uses(parser, expr->operand->compound, false);
		if (expr->percentile)
			collect_parameter_uses(parser, expr->percentile, false);
	}
	if (parser->flags != NULL && expr->operand != NULL)
		parser->flag_scope.group_aggregates = lappend(parser->flag_scope.group_aggregates, expr);
	return expr;
}

static GqlExpr *
result_expression(GqlParser *parser, GqlScalarContext context, bool nested)
{
	if (!scalar_projection_context(context) && context != GQL_SCALAR_RESULT &&
		!terminal_sort_aggregate_syntax(context) &&
		!input_sort_aggregate_syntax(context) &&
		regular_function_token(parser))
	{
		GqlAggregate aggregate = aggregate_kind(parser);

		if (aggregate <= GQL_AGG_PERCENTILE_DISC)
		{
			check_ordinary_count_star(parser, context);
			return aggregate_expression(parser, aggregate, context, nested, 0);
		}
	}
	return scalar_value_expression(parser, 0, context);
}

static void
parse_group_by(GqlParser *parser, GqlQuery *query)
{
	bool		wide_group;
	bool		named = true;

	if (!keyword(parser, "GROUP"))
		return;
	parser->ngroup_clauses++;
	flag_feature(parser, "GQ15", parser->start);
	next_token(parser);
	expect_keyword(parser, "BY");
	query->grouping = GQL_GROUP_EXPLICIT;
	if (parser->token == '(')
	{
		GqlParser	next = *parser;

		next_token(&next);
		if (next.token == ')')
		{
			*parser = next;
			next_token(parser);
			return;
		}
	}
	wide_group = !query->is_select && query->mutation == GQL_MUTATION_NONE &&
		!query->quantified && !gql_has_path_selection(query) &&
		(parser->request_syntax || parser->flags != NULL);
	for (;;)
	{
		GqlParser	key_start = *parser;
		const char *start = parser->start;
		GqlExpr    *key;

		if (list_length(query->group_by) == GQL_QUERY_MAX_COLUMNS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL grouping keys");
		if (wide_group)
		{
			parser->wide_result_arms = true;
			parser->nresult_terms = 0;
			parser->nscalar_terms = 0;
		}
		key = result_expression(parser, GQL_SCALAR_RESULT, false);
		if (wide_group)
		{
			if (key->kind != GQL_EXPR_AGGREGATE)
			{
				if (parser->nscalar_terms > GQL_QUERY_MAX_RESULT_TERMS &&
					key->kind != GQL_EXPR_COMPOUND)
					parse_error(&key_start, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL scalar expression terms");
				key->scalar_terms = parser->nscalar_terms;
			}
			parser->wide_result_arms = key_start.wide_result_arms;
			parser->nresult_terms = key_start.nresult_terms;
			parser->nscalar_terms = key_start.nscalar_terms;
		}
		/* §14.10 SR 4 c). Preserve the written grouping name when
		 * a bare LET reference was expanded to its initializer. */
		if (wide_group && parser->request_syntax && query->distinct &&
			name_token(&key_start) && find_let_binding(parser, key_start.text))
		{
			GqlParser	after_name = key_start;

			next_token(&after_name);
			if (after_name.start == parser->start)
				key->alias = pstrdup(key_start.text);
		}
		if (!key->alias && (key->kind != GQL_EXPR_VARIABLE || *start == '('))
		{
			named = false;
			flag_feature(parser, "PGGQL_GROUP_BY_EXPRESSION", start);
		}
		query->group_by = lappend(query->group_by, key);
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	/* Mixed grouping expressions retain the extension's LET inlining. */
	if (!named)
	{
		ListCell   *cell;

		foreach(cell, query->group_by)
			((GqlExpr *) lfirst(cell))->alias = NULL;
	}
}

static void
bind_quoted_name(GqlParser *parser, GqlExpr *expr, char *name, const GqlParser *token)
{
	flag_feature(parser, "PGGQL_DELIMITED_VARIABLE", token->start);
	expr->kind = GQL_EXPR_VARIABLE;
	expr->variable = name;
	expr->compound = NULL;
	record_name_span(token, &expr->variable_span);
}

static char *
find_match_name(const GqlQuery *query, const GqlParser *start)
{
	if (query->is_select || query->quantified || gql_has_path_selection(query) ||
		query->mutation != GQL_MUTATION_NONE)
		return NULL;
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];
		List	   *elements;
		ListCell   *cell;
		char	   *name = NULL;

		if (binding_token_matches(start, pattern->name))
			return pattern->name;
		elements = collect_pattern_elements(pattern, NIL, 0);
		foreach(cell, elements)
			if (binding_token_matches(start, lfirst(cell)))
			{
				name = lfirst(cell);
				break;
			}
		list_free(elements);
		if (name != NULL)
			return name;
	}
	if (query->select_input != NULL)
	{
		ListCell   *cell;

		foreach(cell, query->select_input->projections)
		{
			const GqlExpr *proj = lfirst(cell);
			char	   *pname = proj->alias != NULL ? proj->alias : proj->variable;

			if (binding_token_matches(start, pname))
				return pname;
		}
	}
	return NULL;
}

static char *
find_visible_match_name(const GqlQuotedMatchScope *scope, const GqlParser *start)
{
	for (; scope != NULL; scope = scope->outer)
	{
		char	   *name = scope->query == NULL ?
			(binding_token_matches(start, scope->element_name) ? scope->element_name : NULL) :
			find_match_name(scope->query, start);

		if (name != NULL)
			return name;
	}
	return NULL;
}

/* NaN is a literal extension. A visible, case-sensitive name takes priority. */
static bool
nan_is_binding(const GqlParser *parser, GqlScalarContext context)
{
	const GqlQuery *query = parser->flag_scope.query;

	if (name_followed_by(parser, '.') ||
		find_let_binding(parser, parser->text) != NULL ||
		find_visible_match_name(parser->quoted_match_scope, parser) != NULL)
		return true;
	if (query != NULL && context == GQL_SCALAR_RETURN_ORDER)
	{
		ListCell   *cell;

		foreach(cell, query->projections)
		{
			const GqlExpr *item = lfirst(cell);

			if (binding_token_matches(parser, item->alias))
				return true;
		}
		return find_match_name(query, parser) != NULL;
	}
	return false;
}

static void
parse_sort_key(GqlParser *parser, GqlOrderKey *order, bool input, const GqlQuery *return_query)
{
	GqlParser	start = *parser;
	GqlScalarContext context = input ? GQL_SCALAR_INPUT_ORDER :
		return_query != NULL && !return_query->is_select && return_query->mutation == GQL_MUTATION_NONE ?
		GQL_SCALAR_RETURN_ORDER : GQL_SCALAR_RESULT;
	GqlExpr    *expr = result_expression(parser, context, false);

	order->expr = expr;
	if (!bare_quoted_literal(expr, &start))
		return;
	if (input && (parser->request_syntax || parser->flags != NULL))
	{
		char	   *name = find_visible_match_name(parser->quoted_match_scope, &start);

		if (name != NULL)
			bind_quoted_name(parser, expr, name, &start);
	}
	else if (return_query != NULL)
	{
		if (return_query->return_star_position != 0)
		{
			char	   *name = find_match_name(return_query, &start);

			/* Nested stars only expose names that survive expansion. */
			if (return_query->exists_depth != 0)
			{
				order->quoted_name = name;
				if (name != NULL)
					record_name_span(&start, &expr->variable_span);
			}
			else if (name != NULL)
				bind_quoted_name(parser, expr, name, &start);
		}
		else
		{
			ListCell   *cell;

			foreach(cell, return_query->projections)
			{
				const GqlExpr *item = lfirst(cell);

				if (binding_token_matches(&start, item->alias))
				{
					bind_quoted_name(parser, expr, item->alias, &start);
					break;
				}
			}
		}
	}
}

static bool has_outer_value_aggregate(const GqlExpr *expr);

/* §16.17 SR 1 / §22.14 CR 1. Check each key separately, before
 * execution can discard an unreachable CASE arm or even the whole
 * input. Only result arms participate. Do not guess the domain of an
 * open property or parameter in the static flagger (§24.6). */
typedef struct GqlSortScope
{
	const GqlParser *parser;
	const GqlQuery *query;
	bool		projected;
	HTAB	  **cache;
	HTAB	  **shapes;
	bool	   *store_input;
	bool		ambient_open;
} GqlSortScope;

typedef struct GqlSortColumn
{
	const GqlQuery *query;
	const GqlExpr *item;
	uintptr_t	ambient_open;
} GqlSortColumn;

typedef struct GqlSortEntry
{
	GqlSortColumn column;
	uint32		family;
} GqlSortEntry;

static uint32 flag_sort_binding(GqlSortScope scope, const char *name, const GqlPattern **source);
static uint32 flag_sort_family(const GqlExpr *expr, GqlSortScope scope);
static uint32 flag_field_family(GqlSortScope scope, const GqlExpr *ref);

static bool
flag_has_initial_graph(const GqlParser *parser, const GqlQuery *query, bool input_scope)
{
	return query && query == parser->graph_flag_query &&
		!query->select_input && !query->is_select && !query->quantified &&
		!query->let_names && !query->composite_steps &&
		query->mutation == GQL_MUTATION_NONE && (input_scope || query->grouping == GQL_GROUP_NONE);
}

/* IV011 includes BOOL and STRING for an ambient open element.
 * OPTIONAL MATCH can supply a null reference without changing
 * that declared property domain (§20.11 SR 3 b, GR 3 a).
 * A terminal key can reach the same element through a RETURN alias. */
static uint32
flag_ambient_element_family(GqlSortScope scope, const char *name)
{
	const GqlPattern *source = NULL;
	const GqlFlagBindingScope *clause = scope.parser->flag_scope.clause;
	uint32		family;

	if (!scope.ambient_open || scope.query != scope.parser->graph_flag_query)
		return 0;
	if (clause && clause->query == scope.query && clause->end == 0)
	{
		const GqlQuotedMatchScope *local = scope.parser->quoted_match_scope;

		/* A local candidate is known before it is added to the parsed
		 * path. Other bindings in the unfinished path may be shadowed. */
		return local && local->element_name && strcmp(local->element_name, name) == 0 ?
			local->element_family : 0;
	}
	family = flag_sort_binding(scope, name, &source);
	return source && !source->graph && (family == GQL_TYPED_NODE || family == GQL_TYPED_EDGE) ?
		family : 0;
}

/* §20.7 / §22.19. A choice has a fixed ambient reference type
 * only when every material result has the same element kind. */
static bool
flag_ambient_element_arms(const GqlScalarExpr *expr, GqlSortScope scope, uint32 *family)
{
	check_stack_depth();
	for (; expr; expr = conditional_result_child(expr, true))
	{
		const GqlScalarExpr *arm;
		const GqlExpr *ref;
		uint32		kind;

		if (!scalar_direct_property_source(expr))
			return false;
		arm = conditional_result_child(expr, false);
		if (arm)
		{
			if (!flag_ambient_element_arms(arm, scope, family))
				return false;
			continue;
		}
		if (case_literal_family(expr) == GQL_TYPED_NULL)
			return true;
		if (expr->kind != GQL_SCALAR_REFERENCE)
			return false;
		ref = expr->reference;
		if (ref->kind != GQL_EXPR_VARIABLE || !ref->variable || OidIsValid(ref->type) ||
			ref->operand || ref->nested_value_expression)
			return false;
		kind = flag_ambient_element_family(scope, ref->variable);
		if (!kind || (*family && *family != kind))
			return false;
		*family = kind;
		return true;
	}
	return true;
}

static bool
flag_ambient_property_reference(const GqlExpr *expr, GqlSortScope scope)
{
	return expr->kind == GQL_EXPR_PROPERTY && expr->variable && expr->property &&
		!expr->operand && !OidIsValid(expr->type) &&
		(!expr->nested_value_expression || expr->direct_property_source) &&
		flag_ambient_element_family(scope, expr->variable);
}

static bool
flag_ambient_property_operand(const GqlScalarExpr *expr, GqlSortScope scope)
{
	uint32		element = 0;

	if (!scope.ambient_open || !scalar_direct_property_source(expr))
		return false;
	if (expr->kind == GQL_SCALAR_REFERENCE)
		return flag_ambient_property_reference(expr->reference, scope);
	return expr->kind == GQL_SCALAR_PROPERTY &&
		flag_ambient_element_arms(expr->left, scope, &element) && element != 0;
}

/* §20.21 SR 1–3. Check the operands before attributing a
 * dynamic numeric result to an open property. A fixed replay keeps
 * every distinct term in the tree, including a property on the
 * right of a single addition. Do not infer a type from a slot. */
static bool
flag_arithmetic_inputs(const GqlScalarExpr *expr, GqlSortScope scope,
					   bool *property, bool *approximate)
{
	GqlValueType *type;

	check_stack_depth();
	if (!scalar_direct_property_source(expr) || expr->arithmetic_op_sql ||
		expr->arithmetic_program_sql || expr->arithmetic_leaf_inputs)
		return false;
	if (flag_ambient_property_operand(expr, scope) ||
		(expr->flag_property_result && expr->flag_property_type))
	{
		*property = true;
		return true;
	}
	if (expr->kind == GQL_SCALAR_ADD || expr->kind == GQL_SCALAR_SUBTRACT ||
		expr->kind == GQL_SCALAR_MULTIPLY || expr->kind == GQL_SCALAR_DIVIDE)
	{
		if (flag_arithmetic_inputs(expr->left, scope, property, approximate) &&
			(!expr->right || flag_arithmetic_inputs(expr->right, scope, property, approximate)))
			return true;
		/* A static subexpression can have a known result even
		 * when one primary is an untyped NULL. */
	}
	/* An untyped NULL supplies neither a property nor an approximate
	 * operand. The caller still requires an independent open input. */
	if (gql_untyped_arithmetic_input(expr))
		return true;
	/* A sign on an untyped result can leave the parser's family
	 * unresolved. A CASE can still prove its numeric declaration
	 * from another result arm, including the combined scale. */
	if (expr->kind != GQL_SCALAR_CASE && expr->kind != GQL_SCALAR_SIMPLE_CASE &&
		!gql_is_numeric_family(case_result_family(expr)))
		return false;
	type = gql_flag_numeric_type(expr);
	if (!type)
		return false;
	*approximate |= type->family == GQL_TYPED_FLOAT;
	return true;
}

static GqlValueType *
flag_property_arithmetic(const GqlScalarExpr *expr, GqlSortScope scope)
{
	bool		property = false;
	bool		approximate = false;

	if (expr->kind != GQL_SCALAR_ADD && expr->kind != GQL_SCALAR_SUBTRACT &&
		expr->kind != GQL_SCALAR_MULTIPLY && expr->kind != GQL_SCALAR_DIVIDE)
		return NULL;
	if (!flag_arithmetic_inputs(expr, scope, &property, &approximate) || !property)
		return NULL;
	return approximate ? gql_value_type(GQL_TYPED_FLOAT, true) : gql_open_arithmetic_type(expr);
}

/* A numeric sort family proves neither the scale nor whether a
 * mixed expression has an approximate result. Use the declaration
 * of the written expression, even in a branch that is never taken. */
static GqlValueType *
flag_choice_static_type(const GqlScalarExpr *arm, uint32 family)
{
	if (gql_is_numeric_family(family))
		return gql_flag_numeric_type(arm);
	/* IV011 already contributes nullable BOOL and general STRING.
	 * A known result in either family cannot enlarge that union. */
	if (family == GQL_TYPED_BOOL || family == GQL_TYPED_STRING || family == GQL_TYPED_NULL)
		return gql_value_type(family, true);
	return case_literal_family(arm) ? gql_value_type(family, false) : NULL;
}

/* §20.7 SR 1,5 and §22.18 SR 2,7–9. IV011 alone already rules out
 * static combination. A static result alongside it requires a closed
 * union even if normalization reduces that union back to IV011.
 * Check the written results, never a selector or NULLIF's comparator. */
static void
flag_property_choice(GqlParser *parser, GqlScalarExpr *expr,
					 GqlScalarContext context, const char *start)
{
	const GqlQuery *query = parser->flag_scope.query;
	bool		projected = context == GQL_SCALAR_RETURN_ORDER && !parser->inside_aggregate;
	HTAB	   *cache = NULL;
	HTAB	   *shapes = NULL;
	GqlSortScope scope = {parser, query, projected, &cache, &shapes, NULL, true};
	const GqlScalarExpr *part = expr;
	GqlValueType *iv011 = NULL;
	GqlValueType *first_dynamic = NULL;
	List	   *types = NIL;
	bool		distinct_dynamic = false;
	bool		complete = true;
	bool		dynamic = false;
	bool		property = false;
	bool		has_static = false;
	bool		known = true;
	bool		last = false;
	int			position;

	if (!flag_has_initial_graph(parser, query, !projected))
		return;
	if (part->kind == GQL_SCALAR_SIMPLE_CASE)
		part = part->right;
	while (part)
	{
		const GqlScalarExpr *arm = last ? part : conditional_result_child(part, false);
		uint32		family = case_result_family(arm);
		GqlValueType *type = family ? NULL : flag_property_arithmetic(arm, scope);

		if (family || (type && type->family == GQL_TYPED_FLOAT))
		{
			has_static |= family != GQL_TYPED_NULL;
			if (complete && family)
				type = flag_choice_static_type(arm, family);
		}
		else if (type || (arm->flag_property_result && scalar_direct_property_source(arm)) ||
				 flag_ambient_property_operand(arm, scope))
		{
			property = dynamic = true;
			if (arm->flag_property_result)
				type = arm->flag_property_type;
			else if (!type)
			{
				if (!iv011)
					iv011 = gql_scalar_property_type();
				type = iv011;
			}
			/* Compare normalized children before the parent's union
			 * flattens their components. Repeated types count once. */
			if (type && !first_dynamic)
				first_dynamic = type;
			else if (type && type != first_dynamic && gql_type_precedence(type, first_dynamic))
				distinct_dynamic = true;
		}
		else
		{
			known = false;
			/* A known IV011 still needs GV65. For GV67, combine
			 * only a COALESCE suffix independent of this argument. */
			if (expr->kind == GQL_SCALAR_COALESCE)
			{
				dynamic = has_static = false;
				first_dynamic = NULL;
				distinct_dynamic = false;
			}
		}
		complete &= type != NULL;
		if (complete)
			types = lappend(types, type);
		if (last)
			break;
		/* An explicit ELSE or the final argument can itself be a
		 * choice. Only follow branches of the current specification. */
		last = !part->continues_conditional;
		part = conditional_result_child(part, true);
	}
	if (cache)
		hash_destroy(cache);
	if (shapes)
		hash_destroy(shapes);
	if (!property)
		return;
	expr->flag_property_result = known;
	if (complete)
	{
		/* §20.7 SR 1 d. Only the statically combinable suffix of a
		 * multi-argument COALESCE is merged before its dynamic arms. */
		if (expr->kind == GQL_SCALAR_COALESCE && expr->continues_conditional)
		{
			int			prefix;
			GqlValueType *target;

			expr->flag_property_type = gql_coalesce_type(types, &prefix, &target);
		}
		else
			expr->flag_property_type = gql_combine_types(types, GQL_COMBINE_CLOSED);
	}
	position = source_position(parser, start);
	flag_feature_at(parser, "GV65", position)->requires_open_graph = true;
	if ((dynamic && has_static) || distinct_dynamic)
	{
		GqlFeatureFlag *flag = flag_feature_at(parser, "GV67", position);

		flag->requires_open_graph = true;
		flag->requires_typed_properties = !has_static;
	}
}

static uint32
flag_sort_scalar(const GqlScalarExpr *expr, GqlSortScope scope)
{
	uint32		family = 0;

	check_stack_depth();
	while (expr != NULL)
	{
		uint32		arm = scalar_operator_flag_family(expr->kind);

		/* Folded input keeps the ordinary scalar analysis, but cannot
		 * borrow the enclosing MATCH's graph facts. */
		if (scope.ambient_open && !scalar_direct_property_source(expr))
			scope.ambient_open = false;
		if (arm)
			return gql_merge_sort_family(family, arm);
		switch (expr->kind)
		{
			case GQL_SCALAR_SIMPLE_CASE:
				expr = expr->right;
				continue;
			case GQL_SCALAR_CASE:
				family = gql_merge_sort_family(family, flag_sort_scalar(expr->right, scope));
				expr = expr->otherwise;
				continue;
			case GQL_SCALAR_COALESCE:
				family = gql_merge_sort_family(family, flag_sort_scalar(expr->left, scope));
				expr = expr->right;
				continue;
			case GQL_SCALAR_NULLIF:
				expr = expr->left;
				continue;
			case GQL_SCALAR_REFERENCE:
				arm = flag_sort_family(expr->reference, scope);
				break;
			case GQL_SCALAR_LITERAL:
				arm = scalar_literal_family(expr);
				break;
			case GQL_SCALAR_PROPERTY:
				if (flag_ambient_property_operand(expr, scope))
					arm = GQL_TYPED_ANY;
				break;
			case GQL_SCALAR_CONCAT:
			case GQL_SCALAR_LEFT:
			case GQL_SCALAR_RIGHT:
			case GQL_SCALAR_TRIM:
				/* A NEXT column can carry bytes without a literal
				 * byte token in this clause. Follow the same operands
				 * as resolve_string_family, skipping length arguments. */
				arm = GQL_TYPED_STRING;
				while (expr)
				{
					if (expr->byte_string_trim ||
						((expr->kind == GQL_SCALAR_CONCAT || expr->kind == GQL_SCALAR_TRIM) &&
						 flag_sort_scalar(expr->right, scope) == GQL_TYPED_BYTES))
					{
						arm = GQL_TYPED_BYTES;
						break;
					}
					expr = expr->left;
					if (!expr || expr->kind != GQL_SCALAR_CONCAT)
					{
						if (flag_sort_scalar(expr, scope) == GQL_TYPED_BYTES)
							arm = GQL_TYPED_BYTES;
						break;
					}
				}
				break;
			case GQL_SCALAR_CAST:
				arm = gql_carrier_family(expr->type);
				/* §22.18. Local and zoned arms acquire one common
				 * type before the resulting key is compared. */
				if (arm == GQL_TYPED_LOCAL_TIME)
					arm = GQL_TYPED_ZONED_TIME;
				else if (arm == GQL_TYPED_LOCAL_DATETIME)
					arm = GQL_TYPED_ZONED_DATETIME;
				else if (expr->type == INTERVALOID)
					arm = expr->duration_family;
				break;
			default:
				break;
		}
		return gql_merge_sort_family(family, arm);
	}
	return family;
}

static uint32
flag_sort_family(const GqlExpr *expr, GqlSortScope scope)
{
	check_stack_depth();
	while (expr && expr->kind == GQL_EXPR_AGGREGATE)
	{
		/* Aggregate arguments see the input, never the projected names. */
		scope.projected = false;
		if (expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX)
			expr = expr->operand;
		else if (expr->aggregate == GQL_AGG_COUNT || expr->aggregate == GQL_AGG_SUM ||
				 expr->aggregate == GQL_AGG_AVG)
			return GQL_TYPED_DEC;
		else
			return 0;
	}
	if (!expr)
		return 0;
	if (expr->kind == GQL_EXPR_VARIABLE && expr->variable)
		return flag_sort_binding(scope, expr->variable, NULL);
	if (flag_ambient_property_reference(expr, scope))
		return GQL_TYPED_ANY;
	if (expr->kind == GQL_EXPR_EXISTS || expr->kind == GQL_EXPR_LABELED)
		return GQL_TYPED_BOOL;
	return expr->kind == GQL_EXPR_COMPOUND ? flag_sort_scalar(expr->compound, scope) : 0;
}

static bool flag_null_results(const GqlScalarExpr *expr);

/* §14.11 SR 11 and §21.2 SR 67 b). A RETURN column already has
 * its declaration when used by a terminal key or a later statement.
 * Only proven untyped results take ID085. Keep unresolved properties
 * and parameters unknown, and leave direct comparisons contextual. */
static bool
flag_default_null_column(GqlSortScope scope, const GqlExpr *item)
{
	/* LET assignment uses this traversal for a separate store check. */
	if (scope.store_input || scope.query->is_select)
		return false;
	if (gql_is_vertical_aggregate(item) &&
		(item->aggregate == GQL_AGG_MIN || item->aggregate == GQL_AGG_MAX))
		item = item->operand;
	return item && item->kind == GQL_EXPR_COMPOUND && flag_null_results(item->compound);
}

/* The initializer sees only the producer's inputs. Memoize by
 * producer and expression so a chain of repeated CASE arms does not
 * visit its predecessors exponentially. The cache lives for one page. */
static uint32
flag_sort_column(GqlSortScope scope, const GqlExpr *item)
{
	GqlSortColumn column = {scope.query, item, scope.ambient_open};
	GqlSortEntry *entry;
	bool		found;

	if (!*scope.cache)
	{
		HASHCTL		ctl = {.keysize = sizeof(column), .entrysize = sizeof(GqlSortEntry),
							.hcxt = CurrentMemoryContext};

		*scope.cache = hash_create("GQL sort column domains", 16, &ctl,
								   HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	}
	entry = hash_search(*scope.cache, &column, HASH_ENTER, &found);
	if (!found)
	{
		scope.projected = false;
		entry->family = 0;
		if (flag_default_null_column(scope, item))
			entry->family = gql_carrier_family(GQL_DEFAULT_NULL_OID);
		else
			entry->family = item->kind == GQL_EXPR_PROPERTY ?
				flag_field_family(scope, item) : flag_sort_family(item, scope);
	}
	return entry->family;
}

/* Fixed variables denote references even when execution sorts
 * their IDs. Do not look through a group to a same-named outer
 * singleton. Outer endpoints of a repeated term are still nodes. */
static bool
flag_sort_pattern(const GqlPattern *p, const char *name, uint32 *family)
{
	ListCell   *cell;

	check_stack_depth();
	if (p->name && strcmp(p->name, name) == 0)
	{
		*family = GQL_TYPED_PATH;
		return true;
	}
	foreach(cell, p->subpaths)
	{
		const GqlSubpath *slice = lfirst(cell);

		if (slice->yielded && strcmp(slice->name, name) == 0)
		{
			*family = GQL_TYPED_PATH;
			return true;
		}
	}
	for (int j = 0; j <= p->nedges; j++)
	{
		const GqlNodePattern *n = &p->nodes[j];

		if ((n->name && strcmp(n->name, name) == 0) || binding_name_in_list(name, n->aliases))
		{
			*family = GQL_TYPED_NODE;
			return true;
		}
		if (j == p->nedges)
			break;
		if (p->repeats && p->repeats[j])
		{
			if (flag_sort_pattern(&p->repeats[j]->body, name, family))
			{
				*family = 0;
				return true;
			}
		}
		else if (p->edges[j].name && strcmp(p->edges[j].name, name) == 0)
		{
			*family = p->edges[j].quantified ? 0 : GQL_TYPED_EDGE;
			return true;
		}
	}
	return false;
}

static bool
flag_ungrouped_distinct_return(const GqlQuery *query)
{
	return !query->is_select && query->distinct && query->grouping == GQL_GROUP_NONE;
}

/* §14.10 SR 4 c). A projected name takes precedence in a terminal
 * key. An aggregate argument starts one step earlier. Across NEXT,
 * each producer exposes only its own aliases or its star expansion. */
static uint32
flag_sort_binding(GqlSortScope scope, const char *name, const GqlPattern **source)
{
	for (; scope.query; scope.query = scope.query->select_input)
	{
		const GqlQuery *q = scope.query;
		bool		local = q == scope.parser->flag_scope.query;
		uint32		family;

		if (scope.projected)
		{
			ListCell   *cell;

			foreach(cell, q->projections)
			{
				const GqlExpr *item = lfirst(cell);

				if (item->alias && strcmp(item->alias, name) == 0)
				{
					/* Plain renaming can span an arbitrary number of
					 * NEXT clauses without adding a stack frame. */
					if (item->kind != GQL_EXPR_VARIABLE || !item->variable)
						return flag_sort_column(scope, item);
					name = item->variable;
					scope.projected = false;
					break;
				}
			}
			/* Ungrouped terminal DISTINCT keys see published columns.
			 * Explicit grouping can also supply its grouping names. */
			if (scope.projected && !q->return_star_position &&
				(!local || flag_ungrouped_distinct_return(q)))
				return 0;
			if (scope.projected && local)
			{
				const GqlLetBinding *binding = find_let_binding(scope.parser, name);

				if (binding && binding->owner)
				{
					scope.projected = false;
					return flag_sort_scalar(binding->value, scope);
				}
			}
		}
		for (int i = 0; i < q->npatterns; i++)
			if (flag_sort_pattern(&q->patterns[i], name, &family))
			{
				if (source)
					*source = &q->patterns[i];
				return family;
			}
		if (local && !q->select_input)
		{
			const GqlFlagBindingScope *outer = scope.parser->flag_scope.outer;
			const GqlQuery *child = q;
			const GqlQuery *parent = q->aggregate_parent;

			/* §4.8.2. An EXISTS key sees the caller's completed row.
			 * The caller can itself consume a NEXT result. Follow only
			 * the producer's published names, never the SELECT input
			 * currently being parsed or the caller's RETURN aliases. */
			while (outer && parent && outer->query == parent)
			{
				for (int i = 0; i < outer->end; i++)
					if (flag_sort_pattern(&parent->patterns[i], name, &family))
					{
						if (source)
							*source = &parent->patterns[i];
						return family;
					}
				if (parent->select_input)
				{
					if (parent->select_input == child || parent->select_input->composite_steps)
						return 0;
					scope.query = parent->select_input;
					scope.projected = true;
					return flag_sort_binding(scope, name, source);
				}
				outer = outer->outer;
				child = parent;
				parent = parent->aggregate_parent;
			}
		}
		if (!q->select_input || q->select_input->composite_steps)
			break;
		scope.projected = true;
	}
	return 0;
}

/* §3.9.7 and §19.3 SR 2–3. A zero family supplies no evidence
 * (NULL, the element of an empty list, or an unresolved input).
 * Parts are immutable once published. A NEXT producer can expose
 * the same structure in several fields without duplicating it. */
typedef struct GqlComparisonShape
{
	uint32		family;
	const List *fields;
	const struct GqlComparisonShape *parts;
} GqlComparisonShape;

/* A key identifies either an input reference in its query or two
 * arrays of parts being combined, or a field being selected from
 * alternative shapes. An assignment uses the query plus a family-
 * specific parts pointer and the original field list. The mode
 * distinguishes folded subexpressions in contextual analysis. */
typedef struct GqlShapeKey
{
	const GqlQuery *query;
	const GqlExpr *ref;
	const GqlComparisonShape *left;
	const GqlComparisonShape *right;
	const char *field;
	const List *store_fields;
	uintptr_t	ambient_open;
	uintptr_t	projected;
} GqlShapeKey;

typedef struct GqlShapeEntry
{
	GqlShapeKey key;
	GqlComparisonShape shape;
	GqlValueType *source_type;
	bool		incompatible;
} GqlShapeEntry;

static GqlShapeEntry *
flag_shape_entry(GqlSortScope scope, GqlShapeKey key, bool *found)
{
	key.ambient_open = scope.ambient_open;
	key.projected = scope.projected;
	if (!*scope.shapes)
	{
		HASHCTL		ctl = {.keysize = sizeof(key), .entrysize = sizeof(GqlShapeEntry),
							.hcxt = CurrentMemoryContext};

		*scope.shapes = hash_create("GQL comparison shapes", 16, &ctl,
									HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	}
	return hash_search(*scope.shapes, &key, HASH_ENTER, found);
}

/* Whole records with different names are incompatible, but a later
 * producer may read just one field. Preserve the alternatives as two
 * shared children instead of materializing the union of all names. */
static GqlComparisonShape
flag_mixed_shape(const GqlComparisonShape *a, const GqlComparisonShape *b)
{
	GqlComparisonShape mixed = {.family = GQL_TYPED_ANY};

	if (a->family == GQL_TYPED_RECORD || b->family == GQL_TYPED_RECORD ||
		(a->family == GQL_TYPED_ANY && a->parts) || (b->family == GQL_TYPED_ANY && b->parts))
	{
		GqlComparisonShape *arms = palloc_array(GqlComparisonShape, 2);

		arms[0] = *a;
		arms[1] = *b;
		mixed.parts = arms;
	}
	return mixed;
}

/* Fold the source into the destination and report any conflict
 * between these two operands. In particular, no conflict arises
 * between an empty list and a list of mixed values. Combining two
 * shared subtrees more than once must not expand all their paths. */
static bool
flag_merge_shapes(GqlSortScope scope, GqlComparisonShape *dest, const GqlComparisonShape *src)
{
	GqlShapeKey key = {.left = dest->parts, .right = src->parts};
	GqlShapeEntry *entry;
	uint32		family;
	bool		found;

	check_stack_depth();
	if (!dest->family || !src->family)
	{
		if (!dest->family)
			*dest = *src;
		return false;
	}
	family = gql_merge_sort_family(dest->family, src->family);
	if (family == GQL_TYPED_ANY)
	{
		if (dest->family != src->family || dest->parts != src->parts)
			*dest = flag_mixed_shape(dest, src);
		return true;
	}
	dest->family = family;
	if (dest->family != GQL_TYPED_RECORD && dest->family != GQL_TYPED_LIST)
		return false;
	/* Only a constructor supplies component types. A carrier family
	 * alone says nothing about the fields or element type. Preserve
	 * the side for which we do have an immutable component array. */
	if (!dest->parts || !src->parts)
	{
		if (!dest->parts)
			*dest = *src;
		return false;
	}
	if (dest->family == GQL_TYPED_RECORD)
	{
		if (list_length(dest->fields) != list_length(src->fields))
		{
			*dest = flag_mixed_shape(dest, src);
			return true;
		}
		if (!dest->fields || !src->fields)
			return false;
	}
	entry = flag_shape_entry(scope, key, &found);
	if (!found)
	{
		int			count = dest->family == GQL_TYPED_RECORD ? list_length(dest->fields) : 1;
		GqlComparisonShape *parts = NULL;

		entry->shape = *dest;
		entry->incompatible = false;
		for (int i = 0; i < count; i++)
		{
			GqlComparisonShape part = dest->parts[i];

			/* Record fields are sorted by canonical name. A list
			 * has one element type independent of its cardinality. */
			if (dest->family == GQL_TYPED_RECORD)
			{
				const GqlConstructorItem *x = list_nth(dest->fields, i);
				const GqlConstructorItem *y = list_nth(src->fields, i);

				if (strcmp(x->name, y->name))
				{
					entry->shape = flag_mixed_shape(dest, src);
					entry->incompatible = true;
					break;
				}
			}
			if (flag_merge_shapes(scope, &part, &src->parts[i]))
				entry->incompatible = true;
			/* Reusing unchanged parts also preserves their cache
			 * keys across successive choices in a long NEXT chain. */
			if (part.family != dest->parts[i].family || part.parts != dest->parts[i].parts)
			{
				if (!parts)
				{
					parts = palloc_array(GqlComparisonShape, count);
					memcpy(parts, dest->parts, sizeof(*parts) * count);
					entry->shape.parts = parts;
				}
				parts[i] = part;
			}
		}
	}
	*dest = entry->shape;
	return entry->incompatible;
}

static GqlComparisonShape
flag_shape_field(GqlSortScope scope, GqlComparisonShape shape, const char *field)
{
	ListCell   *cell;

	check_stack_depth();
	if (shape.family == GQL_TYPED_ANY && shape.parts)
	{
		GqlShapeKey key = {.left = shape.parts, .field = field};
		GqlShapeEntry *entry;
		bool		found;

		entry = flag_shape_entry(scope, key, &found);
		if (!found)
		{
			GqlComparisonShape other = flag_shape_field(scope, shape.parts[1], field);

			entry->shape = flag_shape_field(scope, shape.parts[0], field);
			flag_merge_shapes(scope, &entry->shape, &other);
		}
		return entry->shape;
	}
	if (shape.family == GQL_TYPED_RECORD && shape.parts)
		foreach(cell, shape.fields)
		{
			const GqlConstructorItem *item = lfirst(cell);

			if (!strcmp(field, item->name))
				return shape.parts[foreach_current_index(cell)];
		}
	return (GqlComparisonShape) {0};
}

/* A terminal key resolves the current RETURN alias before walking
 * NEXT inputs. Evaluate each alias initializer in its own input scope.
 * Follow plain renames iteratively to avoid expanding a shared chain. */
static const GqlExpr *
flag_shape_source(const GqlExpr *ref, GqlSortScope *scope, const char **field)
{
	const GqlQuery *q = scope->query;
	bool		projected = scope->projected;

	while (q && ref && ref->variable)
	{
		ListCell   *cell;

		if (ref->kind == GQL_EXPR_PROPERTY && !*field && !ref->operand)
			*field = ref->property;
		else if (ref->kind != GQL_EXPR_VARIABLE)
			break;
		if (!projected)
		{
			uint32		family;

			if (!q->select_input || q->select_input->composite_steps)
				break;
			for (int i = 0; i < q->npatterns; i++)
				if (flag_sort_pattern(&q->patterns[i], ref->variable, &family))
					return NULL;
			q = q->select_input;
		}
		foreach(cell, q->projections)
		{
			const GqlExpr *item = lfirst(cell);
			const char *name = item->alias ? item->alias : item->variable;

			if (name && !strcmp(name, ref->variable))
			{
				if (item->kind == GQL_EXPR_COMPOUND || (*field && item->kind == GQL_EXPR_PROPERTY))
				{
					scope->query = q;
					scope->projected = false;
					return item;
				}
				ref = item;
				break;
			}
		}
		if (!cell && !q->return_star_position &&
			(!projected || flag_ungrouped_distinct_return(q)))
			break;
		projected = false;
	}
	return NULL;
}

static GqlComparisonShape flag_shape_reference(GqlSortScope scope, const GqlExpr *ref);

static void
flag_shape_add(GqlComparisonShape *shape, const GqlScalarExpr *expr,
			   GqlSortScope scope, const char *field)
{
	GqlComparisonShape arm = {0};
	ListCell   *cell;

	check_stack_depth();
	while (expr)
	{
		const GqlScalarExpr *first = conditional_result_child(expr, false);
		const GqlScalarExpr *next = conditional_result_child(expr, true);

		if (scope.ambient_open && !scalar_direct_property_source(expr))
			scope.ambient_open = false;
		if (!first)
			break;
		if (next)
			flag_shape_add(shape, first, scope, field);
		expr = next ? next : first;
	}
	if (!expr)
		return;
	if (expr->kind == GQL_SCALAR_REFERENCE)
	{
		arm = flag_shape_reference(scope, expr->reference);
		if (field)
			arm = flag_shape_field(scope, arm, field);
	}
	else if (field)
	{
		foreach(cell, expr->constructor_items)
		{
			const GqlConstructorItem *item = lfirst(cell);

			if (item->name && !strcmp(field, item->name))
			{
				flag_shape_add(shape, item->value, scope, NULL);
				break;
			}
		}
		return;
	}
	else if (expr->constructed_collection && expr->value.literal)
	{
		bool		record = JB_ROOT_IS_OBJECT(expr->value.literal);
		int			count = record ? list_length(expr->constructor_items) : 1;
		GqlComparisonShape *parts = palloc0_array(GqlComparisonShape, count);

		arm.fields = expr->constructor_items;
		arm.parts = parts;
		arm.family = record ? GQL_TYPED_RECORD : GQL_TYPED_LIST;
		foreach(cell, expr->constructor_items)
		{
			const GqlConstructorItem *item = lfirst(cell);
			int			i = record ? foreach_current_index(cell) : 0;

			flag_shape_add(&parts[i], item->value, scope, NULL);
		}
	}
	else
		arm.family = flag_sort_scalar(expr, scope);
	/* A property or parameter in a choice can supply a different
	 * material family. A known sibling cannot settle that assignment. */
	if (scope.store_input && !arm.family && !untyped_null_literal(expr))
		arm.family = GQL_TYPED_ANY;
	flag_merge_shapes(scope, shape, &arm);
}

/* Copying a field or renaming a column is iterative. Stop at the
 * first computation and retain its full shape, including nested
 * list elements and record fields, for later references. */
static GqlComparisonShape
flag_shape_reference(GqlSortScope scope, const GqlExpr *ref)
{
	GqlShapeKey key = {.query = scope.query, .ref = ref};
	GqlShapeEntry *entry;
	bool		found;

	check_stack_depth();
	if (!scope.query || (!scope.projected && !scope.query->select_input) || !ref || !ref->variable)
		return (GqlComparisonShape) {.family = flag_sort_family(ref, scope)};
	entry = flag_shape_entry(scope, key, &found);
	if (found)
		return entry->shape;
	entry->shape = (GqlComparisonShape) {0};
	for (;;)
	{
		const char *field = NULL;
		const GqlExpr *item = flag_shape_source(ref, &scope, &field);
		ListCell   *cell;

		if (!item)
		{
			entry->shape.family = flag_sort_family(ref, scope);
			break;
		}
		if (scope.store_input)
			*scope.store_input = true;
		if (item->kind == GQL_EXPR_PROPERTY)
		{
			entry->shape = flag_shape_field(scope, flag_shape_reference(scope, item), field);
			break;
		}
		if (!field && flag_default_null_column(scope, item))
		{
			entry->shape.family = gql_carrier_family(GQL_DEFAULT_NULL_OID);
			break;
		}
		foreach(cell, item->compound->constructor_items)
		{
			const GqlConstructorItem *part = lfirst(cell);

			if (field && part->name && !strcmp(field, part->name) &&
				part->value->kind == GQL_SCALAR_REFERENCE)
			{
				ref = part->value->reference;
				break;
			}
		}
		if (cell)
			continue;
		flag_shape_add(&entry->shape, item->compound, scope, field);
		break;
	}
	return entry->shape;
}

/* §14.7 and §22.10 SR 4–8. LET is expanded before the planner
 * publishes the NEXT input row. Recover only the known families of
 * its producer, without converting any values or evaluating a branch.
 * Keep the shape DAG shared even when successive records duplicate a
 * projected field. Unknown and heterogeneous inputs stay dynamic. */
static GqlValueType *
let_shape_type(GqlSortScope scope, const GqlComparisonShape *shape)
{
	GqlShapeKey key = {.query = scope.query, .store_fields = shape->fields};
	GqlShapeEntry *entry;
	bool		found;

	check_stack_depth();
	if (!shape->family || shape->family == GQL_TYPED_ANY)
		return gql_value_type(GQL_TYPED_ANY, true);
	if (!shape->parts)
		return gql_value_type(shape->family, true);
	/* A comparison key never has both a query and parts. List
	 * cardinality may vary between arms sharing one element type. */
	Assert(shape->family == GQL_TYPED_LIST || shape->family == GQL_TYPED_RECORD);
	if (shape->family == GQL_TYPED_LIST)
		key.left = shape->parts;
	else
		key.right = shape->parts;
	entry = flag_shape_entry(scope, key, &found);
	if (!found)
	{
		if (shape->family == GQL_TYPED_LIST)
			entry->source_type = gql_list_type(let_shape_type(scope, shape->parts), -1, false, true);
		else
		{
			List	   *fields = NIL;
			ListCell   *cell;

			foreach(cell, shape->fields)
			{
				const GqlConstructorItem *item = lfirst(cell);
				GqlValueType *field = let_shape_type(scope, &shape->parts[foreach_current_index(cell)]);

				fields = lappend(fields, gql_type_field(item->name, field));
			}
			entry->source_type = gql_record_type(fields, true);
		}
	}
	return entry->source_type;
}

static bool
compatible_let_input(const GqlParser *parser, const GqlQuery *query,
					 const GqlScalarExpr *value, GqlValueType **target)
{
	HTAB	   *cache = NULL;
	HTAB	   *shapes = NULL;
	bool		input = false;
	GqlSortScope scope = {parser, query, false, &cache, &shapes, &input, false};
	GqlComparisonShape shape = {0};
	bool		compatible;

	flag_shape_add(&shape, value, scope, NULL);
	compatible = !input || gql_store_candidate(let_shape_type(scope, &shape), *target);
	/* A known constructor cannot choose a scalar alternative. Keep
	 * the candidate order within its own family for runtime checks. */
	if (compatible && input && value->kind == GQL_SCALAR_REFERENCE &&
		(shape.family == GQL_TYPED_LIST || shape.family == GQL_TYPED_RECORD) &&
		(*target)->family == GQL_TYPED_ANY && !(*target)->open)
	{
		List	   *sites = NIL;
		ListCell   *cell;

		foreach(cell, (*target)->members)
		{
			GqlValueType *site = lfirst(cell);

			if (site->family == shape.family)
				sites = lappend(sites, site);
		}
		if (sites)
			*target = gql_union_type(sites);
	}

	if (shapes)
		hash_destroy(shapes);
	if (cache)
		hash_destroy(cache);
	return compatible;
}

static uint32
flag_field_family(GqlSortScope scope, const GqlExpr *ref)
{
	GqlComparisonShape shape = flag_shape_reference(scope, ref);

	if (shape.family == GQL_TYPED_LIST || shape.family == GQL_TYPED_RECORD)
		return 0;
	return shape.family;
}

/* §20.7 SR 1–2. Inspect result positions only. A CASE condition
 * and the right side of NULLIF contribute no result type. A missing
 * type in a comparison shape alone does not establish an untyped NULL. */
static bool
flag_null_results(const GqlScalarExpr *expr)
{
	check_stack_depth();
	while (expr)
	{
		const GqlScalarExpr *first = conditional_result_child(expr, false);
		const GqlScalarExpr *next = conditional_result_child(expr, true);

		if (expr->object_family || !scalar_direct_property_source(expr))
			return false;
		if (!first)
			return case_literal_family(expr) == GQL_TYPED_NULL;
		if (next && !flag_null_results(first))
			return false;
		expr = next ? next : first;
	}
	return false;
}

static bool
flag_contextual_null(const GqlScalarExpr *literal)
{
	/* §20.9 SR 8 c). A vertical extremum keeps its operand's
	 * declaration. For a heterogeneous peer, neither a contextual
	 * NULL nor the Boolean default eliminates all incomparable pairs. */
	if (literal && literal->kind == GQL_SCALAR_REFERENCE && scalar_direct_property_source(literal))
	{
		const GqlExpr *set = literal->reference;

		if (set && gql_is_vertical_aggregate(set) &&
			(set->aggregate == GQL_AGG_MIN || set->aggregate == GQL_AGG_MAX) &&
			set->operand && set->operand->kind == GQL_EXPR_COMPOUND)
			literal = set->operand->compound;
	}
	return flag_null_results(literal);
}

static bool
incompatible_comparison_types(const GqlParser *parser, const GqlScalarExpr *a,
							  const GqlScalarExpr *b, bool projected, bool ambient_open)
{
	HTAB	   *cache = NULL;
	HTAB	   *shapes = NULL;
	GqlSortScope scope = {parser, parser->flag_scope.query, projected, &cache, &shapes, NULL, ambient_open};
	bool		incompatible;
	GqlComparisonShape left = {0};
	GqlComparisonShape right = {0};

	if ((flag_contextual_null(b) && flag_ambient_property_operand(a, scope)) ||
		(flag_contextual_null(a) && flag_ambient_property_operand(b, scope)))
		return true;
	/* Compare declared alternatives even when all selected values
	 * happen to agree. An unresolved operand supplies no type evidence. */
	flag_shape_add(&left, a, scope, NULL);
	flag_shape_add(&right, b, scope, NULL);
	/* §21.2 SR 67. A bare NULL against known heterogeneous results
	 * also has incomparable declared pairs. This holds for the
	 * contextual domain and for the nullable Boolean default. */
	incompatible = (left.family == GQL_TYPED_ANY && flag_contextual_null(b)) ||
		(right.family == GQL_TYPED_ANY && flag_contextual_null(a)) ||
		flag_merge_shapes(scope, &left, &right);
	if (shapes)
		hash_destroy(shapes);
	if (cache)
		hash_destroy(cache);
	return incompatible;
}

/* §§22.13 and 22.14 CR 1. Called for written comparisons and for
 * simple CASE, whose rewrite expressly imports conformance rules
 * (§20.7 SR 2 g). Resolve the initial graph after parsing switches. */
static void
flag_comparison_domain(GqlParser *parser, const GqlScalarExpr *a,
					   const GqlScalarExpr *b, GqlScalarContext context, const char *start)
{
	const GqlQuery *query = parser->flag_scope.query;
	/* §14.10 SR 4 c). Terminal keys use the RETURN aliases. An
	 * aggregate operand still sees the input heading. */
	bool		projected = context == GQL_SCALAR_RETURN_ORDER && !parser->inside_aggregate &&
		query;

	if (incompatible_comparison_types(parser, a, b, projected, false))
		flag_feature(parser, "GA04", start);
	/* A preceding aggregate can mark the statement as implicitly
	 * grouped while a written RETURN operand still reads its input. */
	else if (flag_has_initial_graph(parser, query, !projected) &&
			 incompatible_comparison_types(parser, a, b, projected, true))
		flag_feature_at(parser, "GA04", source_position(parser, start))->requires_open_graph = true;
}

static void
flag_ordering_domain(GqlParser *parser, const GqlExpr *operand, const GqlQuery *result,
					 bool aggregate_input, HTAB **cache, HTAB **open_cache, const char *start)
{
	HTAB	   *shapes = NULL;
	GqlSortScope scope = {parser, result ? result : parser->flag_scope.query,
		result != NULL, cache, &shapes, NULL, false};
	const GqlQuery *query = scope.query;

	/* §§14.11 SR 11, 16.17 SR 1 and 20.9 SR 8 c). Each written
	 * key sees the published type, even after implicit grouping.
	 * MIN and MAX keep the operand type. A neighbouring COUNT
	 * also leaves the type of a projected property unchanged. */
	bool		implicit_alias = result && result->grouping == GQL_GROUP_IMPLICIT &&
		is_result_alias(operand, result->projections);

	if (flag_sort_family(operand, scope) == GQL_TYPED_ANY)
		flag_feature(parser, "GA04", start);
	else if (flag_has_initial_graph(parser, query, aggregate_input || implicit_alias))
	{
		/* Record the conditional diagnostic in syntax order. Resolve
		 * the graph only after parsing the entire statement for overrides. */
		HTAB	   *open_shapes = NULL;

		scope.cache = open_cache;
		scope.shapes = &open_shapes;
		scope.ambient_open = true;
		if (flag_sort_family(operand, scope) == GQL_TYPED_ANY)
			flag_feature_at(parser, "GA04", source_position(parser, start))->requires_open_graph = true;
		if (open_shapes)
			hash_destroy(open_shapes);
	}
	if (shapes)
		hash_destroy(shapes);
}

static void
parse_page_clause(GqlParser *parser, GqlPageClause *page, bool input, const GqlQuery *query)
{
	/*
	 * Parse an ORDER BY, OFFSET / SKIP, and LIMIT paging clause sequence
	 * and attach the parsed sort keys and row bounds to *page.
	 */
	const GqlQuery *return_query = input ? NULL : query;
	/* SELECT contains its paging clauses directly, not a page statement. */
	bool		page_statement = input || return_query != NULL;
	bool		request_page = page_statement && (parser->request_syntax || parser->flags != NULL);

	if (keyword(parser, "ORDER"))
	{
		HTAB	   *domains = NULL;
		HTAB	   *open_domains = NULL;
		List	   *groups = parser->flags != NULL ? collect_query_groups(query) : NIL;
		bool		wide_page = request_page &&
			(query == NULL || (!query->quantified && !gql_has_path_selection(query) &&
							   !query->is_select && query->mutation == GQL_MUTATION_NONE));

		next_token(parser);
		expect_keyword(parser, "BY");
		for (;;)
		{
			GqlOrderKey *key = palloc0(sizeof(GqlOrderKey));
			GqlParser	key_start = *parser;
			const char *start = parser->start;

			if (!request_page && list_length(page->order_by) == GQL_QUERY_MAX_COLUMNS)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL sort keys");
			/* Bound each key expression, not their combined size with RETURN. */
			if (request_page)
				parser->nresult_terms = 0;
			if (wide_page)
			{
				parser->wide_result_arms = true;
				parser->nscalar_terms = 0;
			}
			parse_sort_key(parser, key, input, return_query);
			if (parser->flags)
			{
				/* SELECT owns a clause rather than a page statement.
				 * It still has a projected alias scope. */
				const GqlQuery *result = page_statement ? return_query : parser->flag_scope.query;

				flag_ordering_domain(parser, key->expr, result, false, &domains, &open_domains, start);
			}
			key->contains_aggregate = key->expr->kind == GQL_EXPR_AGGREGATE ||
				scalar_contains_aggregate(key->expr->compound);
			if (wide_page)
			{
				if (key->expr->kind != GQL_EXPR_AGGREGATE)
				{
					if (parser->nscalar_terms > GQL_QUERY_MAX_RESULT_TERMS &&
						key->expr->kind != GQL_EXPR_COMPOUND)
						parse_error(&key_start, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL scalar expression terms");
					key->expr->scalar_terms = parser->nscalar_terms;
				}
				parser->wide_result_arms = key_start.wide_result_arms;
				parser->nscalar_terms = key_start.nscalar_terms;
			}
			if (request_page)
				parser->nresult_terms = key_start.nresult_terms;
			if (parser->flags != NULL && !input &&
				(key->expr->kind != GQL_EXPR_VARIABLE || *start == '('))
			{
				if (key->quoted_name == NULL)
					flag_feature(parser, "GQ14", start);
				else
					defer_inherited_star_sort_flag(parser, key->quoted_name, key->expr->position,
												   true, false);
			}
			if (parser->flags != NULL && !input && return_query != NULL &&
				key->contains_aggregate && has_outer_value_aggregate(key->expr))
				flag_feature(parser, "GF20", start);
			if (groups != NIL && is_mapped_group_expression(key->expr, groups))
				flag_feature(parser, "PGGQL_GROUP_MEMBER_SORT_KEY", start);
			if (keyword(parser, "DESC") || keyword(parser, "DESCENDING"))
			{
				key->descending = true;
				next_token(parser);
			}
			else if (keyword(parser, "ASC") || keyword(parser, "ASCENDING"))
				next_token(parser);
			if (parser->null_parameters && key->expr->kind == GQL_EXPR_COMPOUND)
				collect_parameter_uses(parser, key->expr->compound, false);
			if (keyword(parser, "NULLS"))
			{
				flag_feature(parser, "GA03", parser->start);
				next_token(parser);
				key->nulls_first = gql_nulls_first(key->descending, true, keyword(parser, "FIRST"));
				expect_keyword(parser, key->nulls_first ? "FIRST" : "LAST");
			}
			else
				key->nulls_first = gql_nulls_first(key->descending, false, false);
			page->order_by = lappend(page->order_by, key);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
		if (domains)
			hash_destroy(domains);
		if (open_domains)
			hash_destroy(open_domains);
		list_free(groups);
	}
	if (keyword(parser, "OFFSET") || keyword(parser, "SKIP"))
	{
		if (page_statement)
			flag_feature(parser, "GQ12", parser->start);
		next_token(parser);
		page->offset = parse_page_count(parser, "expected an unsigned integer or parameter for GQL OFFSET");
	}
	if (keyword(parser, "LIMIT"))
	{
		if (page_statement)
			flag_feature(parser, "GQ13", parser->start);
		next_token(parser);
		page->limit = parse_page_count(parser, "expected an unsigned integer or parameter for GQL LIMIT");
	}
	if (page_statement && gql_has_page(page))
	{
		if (!parser->page_result)
			parser->page_result = gql_value_type(GQL_TYPED_NULL, false);
		page->result = parser->page_result;
		page->statements = 1;
	}
}

static void
parse_insert(GqlParser *parser, GqlQuery *query)
{
	GqlInsert  *insert = palloc0(sizeof(GqlInsert));
	GqlPattern *first = &insert->patterns[0];
	List	   *groups = parser->flags != NULL ? collect_query_groups(query) : NIL;
	int			nedges = 0;
	int			nproperties = 0;
	const GqlNodePattern *left;
	const GqlNodePattern *right;

	query->mutation = GQL_MUTATION_INSERT;
	expect_keyword(parser, "INSERT");
	for (;;)
	{
		GqlPattern *pattern = &insert->patterns[insert->npatterns++];

		reserve_path_terms(pattern, 1);
		if (name_token(parser))
			pattern->name = parse_path_name(parser, "PGGQL_INSERT_PATH_NAME");
		for (;;)
		{
			GqlNodePattern *node = &pattern->nodes[pattern->nedges];
			GqlEdgePattern *edge;
			bool		undirected;

			*node = node_prefix(parser, false);
			node->insert_properties = parse_write_properties(parser, &nproperties, true, groups);
			expect_token(parser, ')');
			undirected = parser->token == TOKEN_TILDE_LEFT_BRACKET;
			if (starts_full_tilde_edge(parser) && !parser->flags)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"undirected GQL edge INSERT is not supported");
			if (undirected)
				flag_feature(parser, "GH02", parser->start);
			if (!undirected && !starts_edge(parser))
				break;
			if (++nedges > GQL_QUERY_MAX_EDGE_TERMS)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL INSERT exceeds eight edge terms");
			reserve_path_terms(pattern, pattern->nedges + 1);
			edge = &pattern->edges[pattern->nedges++];
			edge->direction = parser->token == TOKEN_LEFT_ARROW_BRACKET ?
				GQL_EDGE_INCOMING : GQL_EDGE_OUTGOING;
			expect_token(parser, undirected ? TOKEN_TILDE_LEFT_BRACKET :
						 edge->direction == GQL_EDGE_INCOMING ?
						 TOKEN_LEFT_ARROW_BRACKET : TOKEN_MINUS_BRACKET);
			edge_filler(parser, edge, false);
			if (edge->labels.names == NIL)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "GQL edge INSERT requires a label");
			edge->insert_properties = parse_write_properties(parser, &nproperties, true, groups);
			if (undirected)
				expect_token(parser, TOKEN_BRACKET_TILDE);
			else
				edge_suffix(parser, edge);
			if (edge->direction == GQL_EDGE_EITHER)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "GQL edge INSERT requires a direction");
		}
		if (parser->token != ',')
			break;
		if (insert->npatterns == GQL_QUERY_MAX_PATTERNS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
						"GQL INSERT exceeds four patterns");
		next_token(parser);
	}
	list_free(groups);

	/* Static scope snapshots retain the original MATCH patterns. */
	if (parser->flags != NULL || parser->write_uses_match || query->quantified ||
		parser->nshared_nodes > 0 || gql_has_path_selection(query) || gql_has_page(&query->input_page))
	{
		query->insert = insert;
		return;
	}

	/* Keep the one-entity forms on their existing single DML statement path. */
	if (insert->npatterns == 1 && first->nedges == 0 && query->npatterns == 0)
	{
		free_path_terms(&query->patterns[0]);
		query->patterns[0] = *first;
		query->updates = first->nodes[0].insert_properties;
		query->npatterns = 1;
		return;
	}
	if (insert->npatterns == 1 && first->nedges == 1 && query->npatterns <= 2 &&
		first->nodes[0].labels.names == NIL && first->nodes[1].labels.names == NIL &&
		first->nodes[0].insert_properties == NIL && first->nodes[1].insert_properties == NIL &&
		(left = insert_match_node(query, &first->nodes[0])) != NULL &&
		(right = insert_match_node(query, &first->nodes[1])) != NULL &&
		(query->npatterns == 1 || left != right) && insert_match_is_id_anchored(query))
	{
		first->nodes[0] = *left;
		first->nodes[1] = *right;
		for (int i = 0; i < query->npatterns; i++)
			free_path_terms(&query->patterns[i]);
		query->patterns[0] = *first;
		query->updates = first->edges[0].insert_properties;
		query->npatterns = 1;
		return;
	}
	query->insert = insert;
}


static GqlExpr *
project_binding(const GqlLetBinding *b)
{
	GqlScalarExpr *copied;
	GqlExpr    *proj;

	copied = copy_scalar_expr(b->value);
	proj = palloc0(sizeof(GqlExpr));

	if (copied->kind == GQL_SCALAR_REFERENCE && !copied->assignment_bounds && !copied->assignment_test &&
		!copied->nested_value_expression)
		*proj = *copied->reference;
	else
	{
		proj->kind = GQL_EXPR_COMPOUND;
		proj->compound = copied;
		proj->position = copied->position;
	}
	proj->alias = pstrdup(b->name);
	return proj;
}

/* Fixed read requests project through PostgreSQL tuples. The smaller
 * direct API and streaming buffers are unrelated to IL015. */
static void
check_projection_width(GqlParser *parser, int count, bool fixed_return)
{
	if (count >= (fixed_return ? MaxTupleAttributeNumber : GQL_QUERY_MAX_COLUMNS))
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL result columns");
}

static void
project_let_fields(GqlParser *parser, GqlQuery *query, bool fixed_return)
{
	ListCell   *cell;

	foreach(cell, parser->let_bindings)
	{
		const GqlLetBinding *b = lfirst(cell);

		if (b->owner != query)
			continue;
		check_projection_width(parser, list_length(query->star_values), fixed_return);
		query->star_values = lappend(query->star_values, project_binding(b));
	}
}

static void
parse_result_items(GqlParser *parser, GqlQuery *query, bool select)
{
	/*
	 * Parse the projection list of a RETURN or SELECT clause, handling
	 * set quantifiers (DISTINCT, ALL), asterisk wildcards, aliased scalar
	 * expressions, and optional GROUP BY / ORDER BY / OFFSET / LIMIT
	 * modifiers.
	 */
	GqlScalarContext context = query->mutation != GQL_MUTATION_NONE ? GQL_SCALAR_RESULT :
		select ? GQL_SCALAR_PROJECTION : GQL_SCALAR_RETURN;
	bool		fixed_return = context == GQL_SCALAR_RETURN && !query->quantified &&
		!gql_has_path_selection(query) && (parser->request_syntax || parser->flags != NULL);
	const char *clause = select ? "SELECT" : "RETURN";
	const char *star_error = select ? "GQL SELECT * must be the entire select list" :
		"GQL RETURN * must be the entire return list";

	expect_keyword(parser, clause);
	query->distinct = keyword(parser, "DISTINCT");
	if (query->distinct)
		parser->norder_ref_restrictions++;
	if (query->distinct || keyword(parser, "ALL"))
		next_token(parser);
	if (parser->token == '*')
	{
		if (query->mutation != GQL_MUTATION_NONE)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL RETURN * is supported only in read-only queries");
		query->return_star_position = expression_position(parser);
		next_token(parser);
		if (parser->token == ',' || keyword(parser, "AS"))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, star_error);
		if (!select)
			project_let_fields(parser, query, fixed_return);
	}
	else
	{
		List	   *groups = !select && parser->flags != NULL ? collect_query_groups(query) : NIL;

		for (;;)
		{
			GqlParser	start = *parser;
			GqlExpr    *expr;

			check_projection_width(parser, list_length(query->projections), fixed_return);
			parser->wide_result_arms = fixed_return;
			if (fixed_return)
			{
				parser->nresult_terms = 0;
				parser->nscalar_terms = 0;
			}
			expr = result_expression(parser, context, false);
			/* §14.11 CR 1 applies during static flagging as well. */
			if (!select && keyword(&start, "NO") && keyword(parser, "BINDINGS"))
				parse_error(&start, ERRCODE_SYNTAX_ERROR, "GQL RETURN NO BINDINGS is not allowed");
			if (fixed_return)
			{
				GqlExpr    *input = expr->kind == GQL_EXPR_AGGREGATE ? expr->operand : expr;

				if (input != NULL)
					input->scalar_terms = parser->nscalar_terms;
				parser->nresult_terms = start.nresult_terms;
				parser->nscalar_terms = start.nscalar_terms;
			}
			parser->wide_result_arms = start.wide_result_arms;
			if (!select && !keyword(parser, "AS") && bare_quoted_literal(expr, &start))
			{
				char	   *name = find_visible_match_name(parser->quoted_match_scope, &start);

				if (name != NULL)
					bind_quoted_name(parser, expr, name, &start);
			}
			if (groups != NIL && is_mapped_group_expression(expr, groups))
				flag_feature(parser, "PGGQL_GROUP_MEMBER_PROJECTION", start.start);
			if (expr->kind == GQL_EXPR_AGGREGATE || expr->unit_scalar)
				query->grouping = GQL_GROUP_IMPLICIT;
			if (keyword(parser, "AS"))
			{
				next_token(parser);
				/* identifier() advances past the name. Keep its opening
				 * delimiter or first letter for duplicate diagnostics. */
				start.start = parser->start;
				record_name_span(parser, &expr->alias_span);
				expr->alias = identifier(parser);
			}
			/* A bare LET name keeps its own alias even when substitution
			 * leaves a reference to another binding variable (§14.11 SR 8). */
			else if (name_token(&start) && find_let_binding(parser, start.text) != NULL)
			{
				GqlParser	after_ident = start;

				next_token(&after_ident);
				if (after_ident.start == parser->start)
					expr->alias = pstrdup(start.text);
				else if (select)
					parse_error(&start, ERRCODE_SYNTAX_ERROR, "a GQL SELECT expression requires an AS alias");
				else if (parser->request_syntax)
					parse_error(&start, ERRCODE_SYNTAX_ERROR, "a GQL RETURN expression requires an AS alias");
				else
					flag_feature(parser, "PGGQL_UNNAMED_RETURN_ITEM", start.start);
			}
			else if (expr->kind == GQL_EXPR_VARIABLE && start.token != '(')
				expr->alias = expr->variable;
			else if (select)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "a GQL SELECT expression requires an AS alias");
			else if (parser->request_syntax)
				parse_error(&start, ERRCODE_SYNTAX_ERROR, "a GQL RETURN expression requires an AS alias");
			else
				flag_feature(parser, "PGGQL_UNNAMED_RETURN_ITEM", start.start);
			if (expr->alias != NULL)
			{
				ListCell   *cell;

				foreach(cell, query->projections)
				{
					const GqlExpr *previous = lfirst(cell);

					if (previous->alias != NULL && strcmp(previous->alias, expr->alias) == 0)
						parse_error(&start, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
									psprintf("duplicate GQL %s alias \"%s\"", clause, expr->alias));
				}
			}
			if (parser->null_parameters && expr->kind == GQL_EXPR_COMPOUND)
				collect_parameter_uses(parser, expr->compound, true);
			query->projections = lappend(query->projections, expr);
			if (parser->token != ',')
				break;
			next_token(parser);
			if (parser->token == '*')
				parse_error(parser, ERRCODE_SYNTAX_ERROR, star_error);
		}
		list_free(groups);
	}
}

typedef enum GqlValueParens
{
	GQL_PARENS_EITHER,
	GQL_PARENS_BOOLEAN,
	GQL_PARENS_VALUE
} GqlValueParens;

typedef bool (*GqlValueReferenceVisitor)(GqlParser *parser, const GqlExpr *expr,
									  bool nested, const void *context);

/* §20.20. An unambiguously Boolean primary can also be grouped
 * at the root of an aggregating expression. Do not evaluate a parameter,
 * read a property or consult the catalog just to classify parentheses. */
static bool boolean_result_syntax(const GqlScalarExpr *expr);

#include "boolean_extremum.h"

static bool
boolean_result_syntax(const GqlScalarExpr *expr)
{
	JsonbValue	value;

	check_stack_depth();
	for (; expr != NULL; expr = gql_scalar_tail(expr))
	{
		switch (expr->kind)
		{
			case GQL_SCALAR_REFERENCE:
				return expr->reference->kind == GQL_EXPR_EXISTS || expr->reference->type == BOOLOID ||
					boolean_extremum(expr->reference);
			case GQL_SCALAR_LITERAL:
				return expr->value.boolean_null ||
					(expr->value.literal != NULL && JsonbExtractScalar(&expr->value.literal->root, &value) &&
					 value.type == jbvBool);
			case GQL_SCALAR_CAST:
				return expr->type == BOOLOID;
			case GQL_SCALAR_COMPARE:
			case GQL_SCALAR_IS_TEST:
			case GQL_SCALAR_NORMALIZED:
			case GQL_SCALAR_TYPED_TEST:
			case GQL_SCALAR_AND:
			case GQL_SCALAR_OR:
			case GQL_SCALAR_XOR:
			case GQL_SCALAR_NOT:
				return true;
			case GQL_SCALAR_SIMPLE_CASE:
				break;
			case GQL_SCALAR_NULLIF:
				return boolean_result_syntax(expr->left);
			case GQL_SCALAR_COALESCE:
				if (!boolean_result_syntax(expr->left))
					return false;
				break;
			case GQL_SCALAR_CASE:
				if (!boolean_result_syntax(expr->right))
					return false;
				if (expr->otherwise == NULL)
					return true;
				break;
			default:
				return false;
		}
	}
	return false;
}

static bool
visit_scalar_value_references(GqlParser *parser, const GqlScalarExpr *scalar,
							  bool nested, GqlValueParens parens,
							  GqlValueReferenceVisitor visit, const void *context)
{
	check_stack_depth();
	for (; scalar != NULL; scalar = gql_scalar_tail(scalar))
	{
		bool		logical = scalar->kind == GQL_SCALAR_AND || scalar->kind == GQL_SCALAR_OR ||
			scalar->kind == GQL_SCALAR_XOR || scalar->kind == GQL_SCALAR_NOT;
		bool		case_branch = scalar->kind == GQL_SCALAR_CASE;
		bool		value_operands;
		GqlValueParens left_parens = GQL_PARENS_VALUE;
		GqlValueParens right_parens = GQL_PARENS_VALUE;

		/* Boolean grouping is not a parenthesized <value expression>. */
		nested |= scalar->nested_value_expression &&
			(parens == GQL_PARENS_VALUE || (parens == GQL_PARENS_EITHER && !boolean_result_syntax(scalar)));
		if (scalar->kind == GQL_SCALAR_REFERENCE)
			return visit(parser, scalar->reference, nested || scalar->reference->nested_value_expression, context);
		value_operands = nested || scalar->kind == GQL_SCALAR_CAST ||
			scalar->kind == GQL_SCALAR_COALESCE || scalar->kind == GQL_SCALAR_NULLIF;
		if (scalar->kind == GQL_SCALAR_COMPARE)
			left_parens = right_parens = GQL_PARENS_EITHER;
		if (logical)
			left_parens = right_parens = GQL_PARENS_BOOLEAN;
		if (case_branch || (scalar->kind == GQL_SCALAR_IS_TEST && gql_is_truth_test(scalar->comparison)))
			left_parens = GQL_PARENS_BOOLEAN;
		if (visit_scalar_value_references(parser, scalar->left, value_operands, left_parens, visit, context))
			return true;
		if (scalar->otherwise != NULL)
		{
			if (visit_scalar_value_references(parser, scalar->right, value_operands || case_branch,
											  right_parens, visit, context))
				return true;
			nested |= case_branch && !scalar->continues_conditional;
			parens = GQL_PARENS_EITHER;
		}
		else
		{
			nested = value_operands || case_branch;
			parens = right_parens;
		}
	}
	return false;
}

static bool
is_group_member_reference(GqlParser *parser pg_attribute_unused(), const GqlExpr *expr,
						  bool nested pg_attribute_unused(), const void *context)
{
	return gql_is_group_member_kind(expr->kind) &&
		expr->variable != NULL && binding_name_in_list(expr->variable, context);
}

static bool
scalar_maps_group_members(const GqlScalarExpr *scalar, const List *groups)
{
	return visit_scalar_value_references(NULL, scalar, false, GQL_PARENS_EITHER,
										 is_group_member_reference, groups);
}

static bool
is_mapped_group_expression(const GqlExpr *expr, const List *groups)
{
	if (expr->kind == GQL_EXPR_COMPOUND)
		return scalar_maps_group_members(expr->compound, groups);
	return is_group_member_reference(NULL, expr, false, groups);
}

static bool
contains_table_literal(const GqlScalarExpr *expr)
{
	if (!expr)
		return false;
	check_stack_depth();
	return expr->object_family == GQL_TYPED_TABLE ||
		contains_table_literal(expr->left) || contains_table_literal(expr->right) ||
		contains_table_literal(expr->otherwise);
}

/* Legacy JSONB properties store ordinary rows. Only adapt values that
 * can reach the property. Predicates and CASE selectors must still see
 * the complete references when choosing a value to store. */
static void
prepare_table_property(GqlScalarExpr *expr)
{
	if (!expr)
		return;
	check_stack_depth();
	if (expr->kind == GQL_SCALAR_LITERAL && expr->object_family == GQL_TYPED_TABLE &&
		expr->value.literal)
	{
		GqlJsonbState state = {0};

		pushJsonbValue(&state, WJB_BEGIN_ARRAY, NULL);
		pushJsonbValue(&state, WJB_ELEM, getIthJsonbValueFromContainer(&expr->value.literal->root, 0));
		expr->value.literal = gql_finish_jsonb(&state, WJB_END_ARRAY);
		return;
	}
	if (expr->kind == GQL_SCALAR_COMPARE || expr->kind == GQL_SCALAR_IS_TEST)
		return;
	if (expr->kind == GQL_SCALAR_NULLIF && contains_table_literal(expr))
	{
		/* NULLIF needs a reference comparison and a row-valued result. */
		GqlScalarExpr *cmp = palloc0(sizeof(GqlScalarExpr));
		GqlScalarExpr *absent = palloc0(sizeof(GqlScalarExpr));

		cmp->kind = GQL_SCALAR_COMPARE;
		cmp->comparison = GQL_COMPARE_EQ;
		cmp->request_semantics = expr->request_semantics;
		cmp->left = expr->left;
		cmp->right = expr->right;
		absent->kind = GQL_SCALAR_LITERAL;
		absent->request_semantics = expr->request_semantics;
		expr->kind = GQL_SCALAR_CASE;
		expr->left = cmp;
		expr->right = absent;
		expr->otherwise = copy_scalar_expr(cmp->left);
	}
	if (expr->kind != GQL_SCALAR_CASE && expr->kind != GQL_SCALAR_SIMPLE_CASE)
		prepare_table_property(expr->left);
	prepare_table_property(expr->right);
	prepare_table_property(expr->otherwise);
}

static GqlScalarExpr *
parse_write_value(GqlParser *parser, const List *groups)
{
	const char *start = parser->start;
	GqlScalarExpr *value = parse_scalar_expr(parser, 0, 1, GQL_SCALAR_WRITE);

	if (parser->table_marker && *parser->table_marker)
		prepare_table_property(value);
	if (groups != NIL && scalar_maps_group_members(value, groups))
		flag_feature(parser, "PGGQL_GROUP_MEMBER_WRITE_VALUE", start);
	return value;
}

static bool
is_group_operand_reference(GqlParser *parser pg_attribute_unused(), const GqlExpr *expr,
						   bool nested pg_attribute_unused(), const void *context)
{
	return (expr->kind == GQL_EXPR_VARIABLE || gql_is_group_member_kind(expr->kind)) &&
		expr->variable != NULL && binding_name_in_list(expr->variable, context);
}

static bool
aggregate_maps_group(const GqlExpr *operand, const List *groups)
{
	if (groups == NIL)
		return false;
	/* An aggregate nested in the operand produces a value, not a group reference. */
	if (operand->kind == GQL_EXPR_COMPOUND)
		return visit_scalar_value_references(NULL, operand->compound, false, GQL_PARENS_EITHER,
											 is_group_operand_reference, groups);
	return is_group_operand_reference(NULL, operand, false, groups);
}

static void
flag_group_aggregates(GqlParser *parser)
{
	List	   *groups;
	List	   *nested_groups;
	ListCell   *cell;

	if (parser->flag_scope.group_aggregates == NIL)
		return;
	groups = collect_query_groups(parser->flag_scope.query);
	if (groups == NIL)
		return;
	nested_groups = collect_query_groups_at_depth(parser->flag_scope.query, 2);
	foreach(cell, parser->flag_scope.group_aggregates)
	{
		const GqlExpr *aggregate = lfirst(cell);
		const GqlExpr *operand = aggregate->operand;
		bool		per_leaf = aggregate_maps_group(operand, nested_groups);

		if (per_leaf)
			flag_feature_at(parser, "PGGQL_GROUP_LEAF_AGGREGATE", aggregate->position);
		if ((operand->kind != GQL_EXPR_VARIABLE || operand->nested_value_expression) &&
			(per_leaf || aggregate_maps_group(operand, groups)))
			flag_feature_at(parser, "GQ17", aggregate->position);
	}
	list_free(nested_groups);
	list_free(groups);
}

static bool
has_outer_value_aggregate(const GqlExpr *expr)
{
	if (expr->kind == GQL_EXPR_COMPOUND)
		return visit_scalar_value_references(NULL, expr->compound, false, GQL_PARENS_EITHER,
											 is_outer_aggregate, NULL);
	return is_outer_aggregate(NULL, expr, expr->nested_value_expression && !boolean_extremum(expr), NULL);
}

static bool
flag_discarded_binding(GqlParser *parser, const GqlExpr *expr, bool nested, const void *context)
{
	const GqlQuery *query = context;
	ListCell   *item;

	if (expr == NULL)
		return false;
	check_stack_depth();
	if (expr->kind == GQL_EXPR_COMPOUND)
		visit_scalar_value_references(parser, expr->compound, nested, GQL_PARENS_EITHER,
									  flag_discarded_binding, query);
	else if (expr->kind == GQL_EXPR_AGGREGATE)
		flag_discarded_binding(parser, expr->operand, true, query);
	else if (expr->variable != NULL)
	{
		int			position = expr->variable_position != 0 ? expr->variable_position : expr->position;
		bool		pre_projection = !nested && !expr->nested_value_expression;

		if (query->return_star_position != 0)
		{
			defer_inherited_star_sort_flag(parser, expr->variable, position, false, pre_projection);
			return false;
		}
		foreach(item, query->projections)
		{
			const GqlExpr *projection = lfirst(item);

			if (projection->alias != NULL && strcmp(expr->variable, projection->alias) == 0)
				return false;
		}
		if (pre_projection)
			flag_feature_at(parser, "GQ16", position);
		flag_feature_at(parser, "GA07", position);
	}
	return false;
}

static void
flag_result_order_keys(GqlParser *parser, const GqlQuery *query)
{
	ListCell   *cell;

	if (parser->flags == NULL ||
		(query->return_star_position != 0 && (query->is_select || parser->flag_scope.outer == NULL)))
		return;
	foreach(cell, query->result_page.order_by)
	{
		const GqlOrderKey *key = lfirst(cell);

		flag_discarded_binding(parser, key->expr, false, query);
	}
}

static bool
known_vertical_return_aggregate(const GqlExpr *expr, const List *groups)
{
	const GqlExpr *operand = expr->operand;

	if (expr->kind != GQL_EXPR_AGGREGATE)
		return false;
	if (groups == NIL || operand == NULL)
		return true;
	if (operand->kind == GQL_EXPR_COMPOUND)
	{
		GqlBindingSearch search = {.test = binding_name_in_list, .context = groups};

		return !scalar_references_binding(operand->compound, &search);
	}
	if (operand->kind == GQL_EXPR_VARIABLE || gql_is_group_member_kind(operand->kind))
		return operand->variable == NULL || !binding_name_in_list(operand->variable, groups);
	/* A nested horizontal aggregate or an explicit group list is a single value. */
	return true;
}

static bool
select_vertical_reference(GqlParser *parser pg_attribute_unused(), const GqlExpr *expr,
						  bool nested pg_attribute_unused(), const void *groups)
{
	return known_vertical_return_aggregate(expr, groups);
}

typedef struct GqlAggregateGroup
{
	const List *groups;
	const char **first;
} GqlAggregateGroup;

static bool
different_aggregate_group(GqlParser *parser, const GqlExpr *expr, bool nested, const void *context)
{
	const GqlAggregateGroup *search = context;

	if (!is_group_operand_reference(parser, expr, nested, search->groups))
		return false;
	if (*search->first == NULL)
		*search->first = expr->variable;
	return strcmp(*search->first, expr->variable) != 0;
}

/* §20.1 SR 7. Count distinct group names per aggregate, not across
 * sibling aggregates. Singleton references do not establish a group. */
static void
check_ordinary_aggregate(GqlParser *parser, const GqlExpr *expr, const List *groups, bool legacy)
{
	const GqlExpr *operand = expr->operand;
	bool		vertical;
	bool		multiple = false;

	if (parser->request_syntax && operand == NULL)
		ordinary_count_star_error(parser, expr->position);
	if (operand != NULL && operand->kind == GQL_EXPR_COMPOUND)
	{
		const char *first = NULL;
		GqlAggregateGroup search = {.groups = groups, .first = &first};

		multiple = visit_scalar_value_references(parser, operand->compound, false, GQL_PARENS_EITHER,
												 different_aggregate_group, &search);
		vertical = first == NULL;
	}
	else
		vertical = known_vertical_return_aggregate(expr, groups);
	if (parser->request_syntax && ((vertical && !legacy) || multiple))
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
				 errmsg("%s", multiple ?
						"a GQL horizontal aggregate must reference exactly one group variable" :
						"a GQL aggregate in an ordinary value expression requires a group binding"),
				 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
				 internalerrquery(parser->source),
				 internalerrposition(expr->position)));
	if (parser->flags != NULL)
		flag_feature_at(parser, vertical ? "PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION" : "GE09",
						expr->position);
}

/* Only the nearest declaration of a name contributes. Keep this
 * separate from local grouping and from the NEXT projection list. */
static List *
ordinary_group_names(const GqlQuery *query)
{
	List	   *names = collect_query_groups(query);
	List	   *locals = NIL;

	while (query != NULL && query->aggregate_parent != NULL)
	{
		List	   *outer;
		ListCell   *cell;

		for (int i = 0; i < query->npatterns; i++)
			locals = collect_pattern_elements(&query->patterns[i], locals, 0);
		query = query->aggregate_parent;
		outer = collect_query_groups(query);
		foreach(cell, outer)
			if (!binding_name_in_list(lfirst(cell), locals))
				names = lappend(names, lfirst(cell));
		list_free(outer);
	}
	list_free(locals);
	return names;
}

static void
inspect_pending_aggregates(GqlParser *parser)
{
	const GqlQuery *owner = NULL;
	List	   *groups = NIL;
	ListCell   *cell;

	foreach(cell, parser->ordinary_aggregates)
	{
		const GqlOrdinaryAggregate *pending = lfirst(cell);

		if (pending->owner != owner)
		{
			list_free(groups);
			owner = pending->owner;
			groups = ordinary_group_names(owner);
		}
		check_ordinary_aggregate(parser, pending->expr, groups, pending->legacy);
	}
	list_free(groups);
}

static bool
inspect_ordinary_aggregate(GqlParser *parser, const GqlExpr *expr, bool nested, const void *context)
{
	const bool *legacy = context;

	/* VALUE can inline its entire projection. Do not reclassify that
	 * projection in the scope of the consuming expression. */
	if (nested && expr->kind == GQL_EXPR_AGGREGATE && expr->aggregate_owner != NULL &&
		expr->aggregate_owner == parser->flag_scope.query)
		remember_ordinary_aggregate(parser, expr, *legacy);
	return false;
}

static void
inspect_aggregating_value(GqlParser *parser, const GqlExpr *expr, bool legacy)
{
	if (expr->kind == GQL_EXPR_COMPOUND)
		visit_scalar_value_references(parser, expr->compound, false, GQL_PARENS_EITHER,
									  inspect_ordinary_aggregate, &legacy);
	else
		inspect_ordinary_aggregate(parser, expr, expr->nested_value_expression && !boolean_extremum(expr), &legacy);
}

static void
inspect_input_aggregates(GqlParser *parser, const GqlPageClause *page)
{
	if (parser->flags == NULL && !parser->request_syntax)
		return;
	for (; page != NULL; page = page->next)
	{
		ListCell   *cell;

		foreach(cell, page->order_by)
		{
			GqlOrderKey *key = lfirst(cell);

			if (key->contains_aggregate)
				inspect_aggregating_value(parser, key->expr, false);
		}
	}
}

static bool
select_vertical_item(const GqlExpr *expr, const List *groups)
{
	return known_vertical_return_aggregate(expr, groups) ||
		(expr->unit_scalar &&
		 visit_scalar_value_references(NULL, expr->compound, false, GQL_PARENS_EITHER,
									   select_vertical_reference, groups));
}

static bool
uses_legacy_return_grouping(const GqlQuery *query, const List *groups)
{
	ListCell   *cell;

	if (query->grouping == GQL_GROUP_EXPLICIT)
		return false;
	foreach(cell, query->projections)
		if (known_vertical_return_aggregate(lfirst(cell), groups))
			return true;

	/* These result forms do not allow an unprojected aggregate to establish grouping. */
	if (query->npatterns == 0 || query->return_star_position != 0 || query->distinct)
		return false;
	foreach(cell, query->result_page.order_by)
	{
		const GqlOrderKey *key = lfirst(cell);

		if (has_outer_value_aggregate(key->expr) && known_vertical_return_aggregate(key->expr, groups))
			return true;
	}
	return false;
}

static void
inspect_return_aggregates(GqlParser *parser, const GqlQuery *query, const char *start)
{
	bool		legacy = gql_legacy_vertical_subexpressions && query->mutation == GQL_MUTATION_NONE;
	ListCell   *cell;

	if (parser->flags == NULL && !parser->request_syntax)
		return;
	foreach(cell, query->projections)
	{
		const GqlExpr *expr = lfirst(cell);

		if (expr->unit_scalar || expr->kind == GQL_EXPR_AGGREGATE)
			inspect_aggregating_value(parser, expr, legacy);
	}

	foreach(cell, query->result_page.order_by)
	{
		const GqlOrderKey *key = lfirst(cell);

		/* The sort key with an aggregate becomes a synthesized RETURN item. */
		if (key->contains_aggregate)
			inspect_aggregating_value(parser, key->expr, legacy);
	}
	if (query->select_having != NULL)
		inspect_aggregating_value(parser, query->select_having, false);
	foreach(cell, query->group_by)
		inspect_aggregating_value(parser, lfirst(cell), false);
	if (parser->flags != NULL && gql_legacy_return_grouping && !query->is_select &&
		query->mutation == GQL_MUTATION_NONE)
	{
		List	   *groups = collect_query_groups(query);

		if (uses_legacy_return_grouping(query, groups))
			flag_feature(parser, "PGGQL_LEGACY_RETURN_GROUPING", start);
		list_free(groups);
	}
}

static void
parse_return(GqlParser *parser, GqlQuery *query)
{
	const char *start = parser->start;
	GqlQuotedMatchScope scope = {.query = query, .outer = parser->quoted_match_scope};
	int			restrictions = parser->norder_ref_restrictions;
	int			groups = parser->ngroup_clauses;

	parser->quoted_match_scope = &scope;
	parse_result_items(parser, query, false);
	parser->quoted_match_scope = scope.outer;
	parse_group_by(parser, query);
	/* §14.10 SR 4 c i 2 A III uses containment through nested
	 * procedure bodies. Grouping and duplicate removal remain local. */
	query->return_order_aliases_only = parser->ngroup_clauses == groups &&
		parser->norder_ref_restrictions != restrictions;
	if (query->return_star_position != 0 && query->grouping == GQL_GROUP_EXPLICIT)
		parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
					"GQL RETURN * cannot use GROUP BY");
	parse_page_clause(parser, &query->result_page, false, query);
	inspect_return_aggregates(parser, query, start);
	flag_result_order_keys(parser, query);
}

static void
record_used_graph_name(GqlParser *parser, const char *graph_name, const char *flag_pos)
{
	if (graph_name == NULL)
		return;
	if (parser->first_graph_name == NULL)
		parser->first_graph_name = pstrdup(graph_name);
	else if (strcmp(parser->first_graph_name, graph_name) != 0)
		flag_feature(parser, "GT03", flag_pos);
}

static void
parse_optional_use_clause(GqlParser *parser, GqlQuery *query)
{
	const char *use_start;
	const char *graph_kw_start = NULL;
	bool		current_graph;

	if (!keyword(parser, "USE"))
		return;
	if (!parser->request_syntax && parser->flags == NULL)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"USE requires gql.request when the graph is not supplied as a SQL argument");
	use_start = parser->start;
	flag_feature(parser, "GQ01", use_start);
	next_token(parser);
	if (keyword(parser, "PROPERTY"))
	{
		graph_kw_start = parser->start;
		next_token(parser);
		expect_keyword(parser, "GRAPH");
	}
	else if (keyword(parser, "GRAPH"))
	{
		graph_kw_start = parser->start;
		next_token(parser);
	}
	current_graph = keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH");
	/* A graph switch changes this scope. CURRENT_GRAPH retains its
	 * enclosing graph, including when that graph is unknown here. */
	if (!current_graph)
		parser->graph_flag_query = NULL;
	if (current_graph)
	{
		if (graph_kw_start != NULL)
			flag_feature(parser, "GE01", graph_kw_start);
		record_used_graph_name(parser, "CURRENT_GRAPH", use_start);
		if (query != NULL)
			query->use_current_position = expression_position(parser);
		next_token(parser);
	}
	else if (keyword(parser, "HOME_GRAPH") || keyword(parser, "HOME_PROPERTY_GRAPH"))
	{
		if (graph_kw_start != NULL)
			flag_feature(parser, "GE01", graph_kw_start);
		record_used_graph_name(parser, "HOME_GRAPH", use_start);
		if (query != NULL)
			query->use_home_graph = true;
		next_token(parser);
	}
	else if (parser->token == TOKEN_PARAMETER)
	{
		flag_feature(parser, "GE01", graph_kw_start != NULL ? graph_kw_start : parser->start);
		flag_feature(parser, "GE04", parser->start);
		if (parser->start[1] == '$')
			flag_feature(parser, "GE08", parser->start);
		if (parser->flags == NULL)
			query->use_graph = session_graph_name(parser);
		record_used_graph_name(parser, parser->text, use_start);
		next_token(parser);
	}
	else
	{
		const char *gname = parse_graph_name(parser, false);

		if (graph_kw_start != NULL)
			flag_feature(parser, "GE01", graph_kw_start);
		record_used_graph_name(parser, gname, use_start);
		if (query != NULL)
			query->use_graph = gname;
	}
}

static void
parse_at_schema_clause(GqlParser *parser)
{
	if (!keyword(parser, "AT"))
		return;
	flag_feature(parser, "GP16", parser->start);
	next_token(parser);
	if (keyword(parser, "HOME_SCHEMA") || keyword(parser, "CURRENT_SCHEMA"))
		next_token(parser);
	else
		(void) parse_graph_name(parser, false);
}

static bool
starts_local_variable_definition(GqlParser *parser)
{
	if (keyword(parser, "VALUE") || keyword(parser, "BINDING") ||
		keyword(parser, "TABLE") || keyword(parser, "PROPERTY") ||
		keyword(parser, "GRAPH"))
	{
		GqlParser	look = *parser;

		if (keyword(&look, "BINDING") || keyword(&look, "PROPERTY"))
			next_token(&look);
		next_token(&look);
		return look.token == TOKEN_IDENTIFIER || look.token == TOKEN_DOUBLE_QUOTED;
	}
	return false;
}

/*
 * Validate annotations even when the initializer is only being flagged.
 * In particular, skipping braces hid invalid nested field types, and
 * consuming ANY here broke closed unions. Keep the historical ANY TABLE
 * spelling local to declarations rather than extending all type tests.
 */
static GqlTypeTest *
parse_optional_type_annotation(GqlParser *parser, const char *unsupported)
{
	GqlTypeTest *test;

	/* §10.1–3: an initializer can omit the type, or only its marker. */
	if (parser->token == '=')
		return NULL;
	if (keyword(parser, "TYPED") || parser->token == TOKEN_TYPED)
		next_token(parser);
	if (keyword(parser, "ANY"))
	{
		GqlParser	look = *parser;

		next_token(&look);
		if (keyword(&look, "BINDING") || keyword(&look, "TABLE"))
			*parser = look;
	}
	test = parse_nested_type_test(parser, false, "unsupported GQL value type in variable definition");
	if (parser->token != '=')
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected = after a GQL type annotation");
	if (unsupported != NULL && parser->flags == NULL)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, unsupported);
	return test;
}

static void
parse_procedure_preamble(GqlParser *parser)
{
	parse_procedure_definitions(parser, NULL);
}

static void
parse_procedure_definitions(GqlParser *parser, GqlInlineCall *call)
{
	/*
	 * Parse optional procedure preamble declarations at the start of a
	 * statement block, including AT schema clauses and local GRAPH,
	 * BINDING TABLE, or VALUE variable definitions.
	 */
	bool		flagged_block = false;

	parse_at_schema_clause(parser);
	while (starts_local_variable_definition(parser))
	{
		const char *def_start = parser->start;

		if (!flagged_block)
		{
			flag_feature(parser, "GP17", def_start);
			flagged_block = true;
		}
		if (keyword(parser, "PROPERTY") || keyword(parser, "GRAPH"))
		{
			flag_feature(parser, "GP11", def_start);
			if (keyword(parser, "PROPERTY"))
			{
				next_token(parser);
				expect_keyword(parser, "GRAPH");
			}
			else
				next_token(parser);
			(void) variable_identifier(parser, NULL);
			parse_optional_type_annotation(parser, NULL);
			if (parser->token == '=')
			{
				const char *init_start;

				next_token(parser);
				init_start = parser->start;
				if (keyword(parser, "PROPERTY") || keyword(parser, "GRAPH") || parser->token == '{')
				{
					flag_feature(parser, "GP13", init_start);
					if (keyword(parser, "PROPERTY"))
					{
						next_token(parser);
						expect_keyword(parser, "GRAPH");
					}
					else if (keyword(parser, "GRAPH"))
						next_token(parser);
					(void) parse_inline_subquery_block(parser);
				}
				else
				{
					flag_feature(parser, "GP12", init_start);
					if (keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH") ||
						keyword(parser, "HOME_GRAPH") || keyword(parser, "HOME_PROPERTY_GRAPH") ||
						parser->token == TOKEN_PARAMETER)
						next_token(parser);
					else
						(void) parse_graph_name(parser, false);
				}
			}
		}
		else if (keyword(parser, "BINDING") || keyword(parser, "TABLE"))
		{
			char	   *tname;

			flag_feature(parser, "GP08", def_start);
			if (keyword(parser, "BINDING"))
			{
				next_token(parser);
				expect_keyword(parser, "TABLE");
			}
			else
				next_token(parser);
			tname = variable_identifier(parser, NULL);
			parse_optional_type_annotation(parser, NULL);
			if (parser->token == '=')
			{
				const char *init_start;

				next_token(parser);
				init_start = parser->start;
				if (keyword(parser, "BINDING") || keyword(parser, "TABLE") || parser->token == '{')
				{
					GqlTableVarBinding *tb = palloc0(sizeof(GqlTableVarBinding));

					flag_feature(parser, "GP10", init_start);
					if (keyword(parser, "BINDING"))
					{
						next_token(parser);
						expect_keyword(parser, "TABLE");
					}
					else if (keyword(parser, "TABLE"))
						next_token(parser);
					tb->name = tname;
					tb->query = parse_inline_subquery_block(parser);
					parser->table_vars = lappend(parser->table_vars, tb);
				}
				else
				{
					flag_feature(parser, "GP09", init_start);
					if (parser->token == TOKEN_PARAMETER)
						next_token(parser);
					else
					{
						char	   *src = variable_identifier(parser, NULL);
						GqlQuery   *existing = find_table_var_query(parser, src);

						if (existing != NULL)
						{
							GqlTableVarBinding *tb = palloc0(sizeof(GqlTableVarBinding));

							tb->name = tname;
							tb->query = existing;
							parser->table_vars = lappend(parser->table_vars, tb);
						}
					}
				}
			}
		}
		else if (keyword(parser, "VALUE"))
		{
			char	   *vname;
			GqlTypeTest *target;

			flag_feature(parser, "GP05", def_start);
			next_token(parser);
			vname = variable_identifier(parser, NULL);
			target = parse_optional_type_annotation(parser, NULL);
			if (parser->token == '=')
			{
				const char *init_start;
				bool		is_subquery;
				GqlScalarExpr *val;
				GqlLetBinding *b;

				next_token(parser);
				init_start = parser->start;
				is_subquery = keyword(parser, "VALUE");
				flag_feature(parser, is_subquery ? "GP07" : "GP06", init_start);
				val = parse_ordinary_value(parser, 0, GQL_SCALAR_RESULT);
				b = palloc0(sizeof(GqlLetBinding));
				b->name = vname;
				b->value = val;
				if (call)
				{
					GqlQuery   *local = new_query();

					/* §§9.2, 10.3. Each initializer reads the previous
					 * fixed record. A later CALL may import its value
					 * without importing any name used to compute it. */
					if (list_length(call->locals) >= GQL_QUERY_MAX_COLUMNS)
						parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
									"too many GQL VALUE declarations");
					if (target)
						b->value = apply_let_type(parser, NULL, val, target, vname);
					else
						val->default_null_type = true;
					/* A materialized initializer is evaluated just once.
					 * Keep fresh TABLE references distinct per invocation. */
					local->source = parser->source;
					local->exists_depth = parser->exists_depth;
					local->call_input = true;
					local->return_star_position = source_position(parser, def_start);
					local->let_names = list_make1(vname);
					local->star_values = list_make1(project_binding(b));
					call->locals = lappend(call->locals, local);
				}
				else
					parser->let_bindings = lappend(parser->let_bindings, b);
			}
		}
	}
}


static GqlQuery *
parse_ambient_query(GqlParser *parser, GqlQuery *query, bool exists)
{
	int			wrappers = open_query_wrappers(parser);
	List	   *fixed = parser->let_bindings;

	parse_procedure_preamble(parser);
	if (keyword(parser, "USE"))
	{
		parse_optional_use_clause(parser, query);
		wrappers += open_query_wrappers(parser);
	}
	if (parser->flags != NULL && (keyword(parser, "CREATE") || keyword(parser, "DROP")))
	{
		while (keyword(parser, "CREATE") || keyword(parser, "DROP"))
			(void) parse_graph_ddl(parser);
		if (keyword(parser, "NEXT") || starts_linear_query(parser) ||
			starts_primitive_data_modifying_statement(parser))
		{
			flag_feature(parser, "GP18", parser->start);
			if (keyword(parser, "NEXT"))
			{
				flag_feature(parser, "GQ20", parser->start);
				next_token(parser);
				if (keyword(parser, "YIELD"))
					apply_yield_clause(parser, query);
			}
			parse_ambient_query(parser, query, exists);
		}
		close_query_wrappers(parser, wrappers);
		return query;
	}
	if ((wrappers != 0 || !exists) && keyword(parser, "SELECT"))
		parse_select(parser, query);
	else
	{
		if (query->next_input && starts_page_clause(parser))
		{
			int			pos = expression_position(parser);

			/* §14.9. The incoming working table is the preceding NEXT
			 * result. The initial-page executor would page a single unit
			 * row and resolve keys without any of the producer's fields.
			 * Preserve this boundary before any subsequent MATCH or LET. */
			parse_page_sequence(parser, &query->input_page, query, true);
			if (!keyword(parser, "RETURN"))
			{
				GqlQuery   *paged = new_query();

				paged->source = query->source;
				paged->select_input = query->select_input;
				paged->input_page = query->input_page;
				paged->return_star_position = pos;
				paged->next_input = true;
				paged->exists_depth = query->exists_depth;
				query->input_page = (GqlPageClause) {0};
				query->select_input = paged;
			}
		}
		else
			parse_page_sequence(parser, &query->initial_page, NULL, exists);
		if (keyword(parser, "MATCH") || keyword(parser, "OPTIONAL") ||
			keyword(parser, "LET") || keyword(parser, "FOR") || keyword(parser, "FILTER") ||
			starts_call_statement(parser))
			parse_match_sequence(parser, query, true, exists);
		parse_return(parser, query);
	}
	if (exists && wrappers != 0)
		query = parse_exists_next(parser, query, fixed, parser->flag_scope.outer);
	close_query_wrappers(parser, wrappers);
	return query;
}

static void
parse_select_input(GqlParser *parser, GqlQuery *query, GqlGraphRef *graph, bool explicit_graph)
{
	GqlQuery   *input = new_query();
	List	   *outer_let = parser->let_bindings;
	bool		outer_property_map = parser->match_property_map;
	GqlFlagQueryScope outer_scope = parser->flag_scope;

	check_stack_depth();
	if (parser->exists_depth >= GQL_QUERY_MAX_SCALAR_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL subquery nesting exceeds 32 levels");
	input->exists_depth = ++parser->exists_depth;
	input->source = parser->source;
	query->select_input = input;
	query->select_input_graph = graph;
	enter_query_scope(parser, input);
	parser->let_bindings = list_copy(outer_let);
	expect_token(parser, '{');
	/* §14.12 SR 26 b) ii). The child can supply its graph through USE. */
	if (explicit_graph || keyword(parser, "USE"))
		parse_ambient_query(parser, input, false);
	else if (keyword(parser, "SELECT"))
		parse_select(parser, input);
	else
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL SELECT FROM without a graph name requires SELECT or USE");
	if (!parser->request_syntax && parser->flags == NULL && (input->quantified || gql_has_path_selection(input)))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL SELECT FROM subqueries require fixed, non-selective patterns");
	expect_token(parser, '}');
	parser->exists_depth--;
	/* The enclosing clauses see the child's projected columns. */
	parser->let_bindings = outer_let;
	parser->match_property_map = outer_property_map;
	parser->flag_scope = outer_scope;
}

/* An EXISTS in the projection is parsed before its enclosing FROM.
 * Wait for input names before classifying a GROUP BY alias as an extension.
 * While ascending, never import the output of the SELECT being parsed. */
static void
flag_select_group_aliases(GqlParser *parser, const GqlQuery *query)
{
	const GqlQuery *child = NULL;
	List	   *inputs = NIL;
	ListCell   *cell;

	if (query == NULL)
		elog(ERROR, "missing GQL SELECT scope for grouping aliases");
	for (const GqlQuery *scope = query; scope != NULL; scope = scope->aggregate_parent)
	{
		for (int i = 0; i < scope->npatterns; i++)
			inputs = collect_yield_pattern_names(&scope->patterns[i], inputs, false);
		if (scope->select_input != NULL && scope->select_input != child)
			foreach(cell, scope->select_input->projections)
			{
				const GqlExpr *item = lfirst(cell);

				if (item->alias)
					inputs = lappend(inputs, item->alias);
			}
		if (gql_legacy_select_grouping)
			break;
		child = scope;
	}
	foreach(cell, query->group_by)
	{
		const GqlExpr *key = lfirst(cell);

		if (is_result_alias(key, query->projections) && !binding_name_in_list(key->variable, inputs))
			flag_feature_at(parser, "PGGQL_SELECT_GROUP_ALIAS", key->position);
	}
	list_free(inputs);
}

/* §14.12 SR 12, 21. The grammar names input variables as keys.
 * Mark the two additional grouping forms accepted by the engine. */
static void
flag_select_grouping(GqlParser *parser, GqlQuery *query, const char *start)
{
	ListCell   *cell;

	if (parser->flags == NULL || query->group_by == NIL)
		return;
	if (query->aggregate_parent == NULL)
		flag_select_group_aliases(parser, query);
	else
		parser->flag_group_alias_queries = lappend(parser->flag_group_alias_queries, query);
	foreach(cell, query->projections)
	{
		const GqlExpr *item = lfirst(cell);

		if (item->kind == GQL_EXPR_AGGREGATE || scalar_contains_aggregate(item->compound))
			return;
	}
	flag_feature(parser, "PGGQL_SELECT_GROUP_WITHOUT_AGGREGATE", start);
}

static void
parse_select(GqlParser *parser, GqlQuery *query)
{
	/*
	 * Parse a GQL SELECT query statement, including its projection items,
	 * optional FROM graph match or binding table source, WHERE filter,
	 * GROUP BY, HAVING, ORDER BY, OFFSET, and LIMIT clauses.
	 */
	const char *start = parser->start;
	int			written_edges = 0;
	int			first_filter = parser->nfilters;
	List	   *outer_let = parser->let_bindings;
	GqlYieldSelectScope yield_scope = {.query = query, .inherited_lets = outer_let,
		.outer = parser->yield_select_scope};

	flag_feature(parser, "GQ01", start);
	query->is_select = true;
	parser->yield_select_scope = &yield_scope;
	parse_result_items(parser, query, true);
	parser->yield_select_scope = yield_scope.outer;
	if (!keyword(parser, "FROM"))
	{
		query->select_without_from = true;
		finish_select_yield(parser, &yield_scope);
		list_free(yield_scope.let_refs);
		if (query->return_star_position != 0)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL SELECT * requires FROM");
		inspect_return_aggregates(parser, query, start);
		/* NEXT supplies projected columns, never a local group variable.
		 * An aggregate here can group multiple rows unlike a lone SELECT. */
		if (parser->flags != NULL && query->next_input && gql_legacy_select_grouping &&
			query->grouping == GQL_GROUP_IMPLICIT)
			flag_feature(parser, "PGGQL_SELECT_IMPLICIT_GROUPING", start);
		check_legacy_filter_limit(parser, first_filter);
		return;
	}
	next_token(parser);
	for (;;)
	{
		GqlGraphRef *graph = NULL;
		int			first = query->npatterns;
		bool		explicit_graph = parser->token != '{';
		bool		optional;

		if (explicit_graph)
		{
			if (parser->token == TOKEN_PARAMETER || keyword(parser, "VARIABLE"))
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"GQL SELECT FROM does not support graph value expressions");
			graph = palloc0(sizeof(GqlGraphRef));
			if (keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH"))
			{
				record_used_graph_name(parser, "CURRENT_GRAPH", parser->start);
				graph->current_position = expression_position(parser);
				next_token(parser);
			}
			else if (keyword(parser, "HOME_GRAPH") || keyword(parser, "HOME_PROPERTY_GRAPH"))
			{
				record_used_graph_name(parser, "HOME_GRAPH", parser->start);
				next_token(parser);
			}
			else
			{
				const char *gstart = parser->start;

				if (parser->token == TOKEN_IDENTIFIER &&
					!keyword(parser, "CURRENT_SCHEMA") && !keyword(parser, "HOME_SCHEMA"))
					graph->bare_position = expression_position(parser);
				graph->name = parse_graph_name(parser, false);
				record_used_graph_name(parser, graph->name, gstart);
			}
		}
		if (parser->token == '{')
		{
			if (first != 0)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "a GQL SELECT subquery cannot be combined with match sources");
			parse_select_input(parser, query, graph, explicit_graph);
			resolve_select_source_lets(parser, &yield_scope);
			if (keyword(parser, "WHERE"))
			{
				next_token(parser);
				query->select_where = parse_predicate(parser, 0, true);
			}
			break;
		}
		optional = keyword(parser, "OPTIONAL");
		{
			char		close_opt = '\0';

			if (optional)
				close_opt = parse_optional_match_prefix(parser);
			parse_match(parser, query, &written_edges);
			if (close_opt != '\0')
				expect_token(parser, close_opt);
		}
		for (int i = first; i < query->npatterns; i++)
			query->patterns[i].graph = graph;
		if (!parser->request_syntax && parser->flags == NULL && (query->quantified || gql_has_path_selection(query)))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL SELECT FROM requires fixed, non-selective MATCH");
		if (parser->token == ',')
		{
			save_chained_match(parser, query, optional);
			next_token(parser);
			continue;
		}
		if (keyword(parser, "WHERE"))
		{
			next_token(parser);
			query->select_where = parse_predicate(parser, 0, true);
		}
		else if (!parser->last_match_has_yield)
		{
			/* Without a separate WHERE or YIELD, the final WHERE belongs to SELECT. */
			query->select_where = query->where;
			query->where = NULL;
		}
		if (query->nmatch_clauses != 0 || (query->select_where != NULL && !query->quantified))
			save_chained_match(parser, query, optional);
		else
			query->optional_match = optional;
		break;
	}
	finish_select_yield(parser, &yield_scope);
	list_free(yield_scope.let_refs);
	if (query->return_star_position == 0)
		parse_group_by(parser, query);
	else if (keyword(parser, "GROUP"))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL SELECT * cannot use GROUP BY");
	if (keyword(parser, "HAVING"))
	{
		GqlExpr    *having = palloc0(sizeof(GqlExpr));

		next_token(parser);
		having->kind = GQL_EXPR_COMPOUND;
		having->position = expression_position(parser);
		having->compound = parse_scalar_expr(parser, 0, 1, GQL_SCALAR_HAVING);
		query->select_having = having;
	}
	parse_page_clause(parser, &query->result_page, false, NULL);
	inspect_return_aggregates(parser, query, start);
	flag_result_order_keys(parser, query);
	flag_select_grouping(parser, query, start);
	parser->let_bindings = outer_let;
	if (parser->flags != NULL && gql_legacy_select_grouping && query->group_by == NIL)
	{
		List	   *groups = ordinary_group_names(query);
		ListCell   *cell;

		/* Even one vertical item enables legacy grouping by all remaining
		 * row expressions. A horizontal aggregate alone does not. */
		foreach(cell, query->projections)
			if (select_vertical_item(lfirst(cell), groups))
				break;
		if (cell == NULL && !query->distinct && !query->return_star_position)
			foreach(cell, query->result_page.order_by)
			{
				const GqlOrderKey *key = lfirst(cell);

				if (key->contains_aggregate && select_vertical_item(key->expr, groups))
					break;
			}
		list_free(groups);
		if (cell != NULL || query->grouping == GQL_GROUP_EXPLICIT)
			flag_feature(parser, query->grouping == GQL_GROUP_EXPLICIT ?
						 "PGGQL_SELECT_EMPTY_GROUPING" : "PGGQL_SELECT_IMPLICIT_GROUPING", start);
	}
	check_legacy_filter_limit(parser, first_filter);
}

static void
parse_set_replacement(GqlParser *parser, GqlUpdate *update, int *nitems, const List *groups)
{
	update->target->kind = GQL_EXPR_GRAPH_ID;
	next_token(parser);
	if (parser->token == TOKEN_PARAMETER)
	{
		char	   *name = parser->text;

		flag_feature(parser, "PGGQL_SET_PROPERTY_MAP_PARAMETER", parser->start);
		update->replacement_parameter = value(parser);
		update->replacement_parameter.parameter = name;
		return;
	}
	if (parser->token != '{')
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL property list or named parameter after '='");
	--*nitems;
	update->replacement = parse_write_properties(parser, nitems, false, groups);
	if (update->replacement == NIL)
		++*nitems;
}

static const char *
parse_session_close(GqlParser *parser)
{
	const char *start = parser->start;
	GqlParser	look;

	if (!starts_session_command(parser))
		return NULL;
	look = *parser;
	next_token(&look);
	if (!keyword(&look, "CLOSE"))
		return NULL;
	*parser = look;
	next_token(parser);
	flag_feature(parser, "GS18", start);
	return start;
}

/* §22.1 precedes both the syntax and execution shortcuts for IF NOT
 * EXISTS. Earlier assignments take precedence over the initial dictionary.
 * The edit is evaluated against the latest such value in application order. */
static const GqlBoundParameter *
session_source_argument(GqlParser *parser, const GqlQuery *query, const char *name)
{
	ListCell   *cell;
	GqlBoundParameter *arg;

	foreach(cell, query->session_edits)
	{
		const GqlSessionEdit *edit = lfirst(cell);
		const char *key = edit->target ? edit->target : edit->name;

		if (key && strcmp(key, name) == 0 &&
			(edit->target || edit->kind == GQL_SESSION_PARAMETER || edit->kind == GQL_SESSION_NULL))
			return NULL;
	}
	arg = hash_search(parser->bound_parameters, name, HASH_FIND, NULL);
	if (!arg && !gql_session_has_parameter(name))
		parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
					psprintf("missing GQL parameter \"%s\"", name));
	if (arg && !gql_resolve_session_binding(name, &arg->value))
		parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
					psprintf("incompatible type for GQL request parameter \"%s\"", name));
	return arg;
}

static GqlSessionEdit *
record_session_edit(GqlParser *parser, GqlQuery *query, GqlSessionEditKind kind,
					char *name, Jsonb *literal, bool if_absent)
{
	GqlSessionEdit *edit = palloc0(sizeof(GqlSessionEdit));

	if (list_length(query->session_edits) >= 256)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many session parameter changes");
	if (parser->request_syntax && !parser->flags && parser->bound_parameters &&
		(kind == GQL_SESSION_GRAPH_REF || kind == GQL_SESSION_TABLE_REF || kind == GQL_SESSION_VALUE_REF))
		edit->argument = session_source_argument(parser, query, name);
	edit->kind = kind;
	edit->name = name;
	edit->literal = literal;
	edit->if_absent = if_absent;
	query->session_edits = lappend(query->session_edits, edit);
	return edit;
}

/* ISO 39075 §7.2. A bare RESET includes the parameter dictionary. */
static void
reset_session_characteristics(GqlParser *parser, GqlQuery *query, const char *start)
{
	flag_feature(parser, "GS04", start);
	query->session_set_tz = "+00:00";
	record_session_edit(parser, query, GQL_SESSION_RESET_GRAPH, NULL, NULL, false);
	record_session_edit(parser, query, GQL_SESSION_PARAMETER, NULL, NULL, false);
}

/* Store the supported ISO 8601 offsets in a fixed-size canonical form. */
static char *
session_offset(GqlParser *parser)
{
	const char *s = parser->text;
	int			len = strlen(s);
	int			hour;
	int			minute = 0;

	if (len != parser->quoted_length)
		goto invalid;
	if (strcmp(s, "Z") == 0)
		return "+00:00";
	if ((len != 3 && len != 5 && len != 6) || (*s != '+' && *s != '-') ||
		(len == 6 && s[3] != ':'))
		goto invalid;
	hour = gql_offset_pair(s[1], s[2]);
	if (len > 3)
		minute = gql_offset_pair(s[len - 2], s[len - 1]);
	if (gql_session_offset_valid(*s == '-', hour, minute))
		return psprintf("%c%02d:%02d", *s, hour, minute);
invalid:
	parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid GQL time zone displacement");
	return NULL;
}

static bool
parse_one_session_command(GqlParser *parser, GqlQuery *query)
{
	/*
	 * Parse a single GQL SESSION command (SESSION CLOSE, SESSION RESET, or
	 * SESSION SET for SCHEMA, GRAPH, TIME ZONE, BINDING TABLE, or VALUE
	 * parameters) and record the resulting session state transition on the
	 * query descriptor.
	 *
	 * Validates that session parameter names, graph/table references, and
	 * initializer expressions conform to ISO GQL session syntax rules.
	 */
	const char *session_start = parser->start;

	if (!starts_session_command(parser))
		return false;
	if (parse_session_close(parser) != NULL)
	{
		query->session_close = GQL_SESSION_CLOSE_ONLY;
		return true;
	}
	next_token(parser);
	if (keyword(parser, "SET"))
	{
		if (query->session_reset_seen && parser->flags == NULL)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "SESSION SET cannot follow SESSION RESET");
		next_token(parser);
		if (keyword(parser, "SCHEMA"))
		{
			flag_feature(parser, "GS09", session_start);
			next_token(parser);
			/* §17.1: the root and the current schema are legal references. */
			if (parser->token == '/' || parser->token == '.')
			{
				GqlParser	look = *parser;

				next_token(&look);
				if (look.token == TOKEN_END || look.token == ';' || starts_session_command(&look))
				{
					*parser = look;
					return true;
				}
			}
			if (keyword(parser, "HOME_SCHEMA") || keyword(parser, "CURRENT_SCHEMA"))
				next_token(parser);
			else if (parser->flags != NULL)
				(void) parse_graph_name(parser, false);
			else
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "only the root GQL schema is supported");
			return true;
		}
		if (keyword(parser, "TIME"))
		{
			flag_feature(parser, "GS15", session_start);
			next_token(parser);
			expect_keyword(parser, "ZONE");
			if (parser->token != TOKEN_STRING)
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"expected a time zone string literal after SESSION SET TIME ZONE");
			if (parser->flags == NULL)
				query->session_set_tz = session_offset(parser);
			next_token(parser);
			return true;
		}
		if (keyword(parser, "PROPERTY") || keyword(parser, "GRAPH"))
		{
			if (keyword(parser, "PROPERTY"))
			{
				next_token(parser);
				expect_keyword(parser, "GRAPH");
			}
			else
				next_token(parser);
			{
				char	   *target = NULL;
				char	   *name = NULL;
				GqlSessionEditKind kind;
				bool		if_absent = keyword(parser, "IF");

				if (if_absent)
				{
					next_token(parser);
					expect_keyword(parser, "NOT");
					expect_keyword(parser, "EXISTS");
					if (parser->token != TOKEN_PARAMETER)
						parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a session graph parameter");
				}
				if (parser->token == TOKEN_PARAMETER)
				{
					GqlParser	look = *parser;

					next_token(&look);
					if (if_absent || look.token == '=' || look.token == TOKEN_TYPED || keyword(&look, "TYPED") ||
						keyword(&look, "ANY") || keyword(&look, "PROPERTY") || keyword(&look, "GRAPH"))
					{
						flag_feature(parser, "GS01", session_start);
						target = parser->text;
						next_token(parser);
						parse_optional_type_annotation(parser, "typed session graphs are not implemented");
						expect_token(parser, '=');
					}
				}
				if (!target)
					flag_feature(parser, "GS17", session_start);
				if (keyword(parser, "PROPERTY") || keyword(parser, "GRAPH"))
				{
					if (keyword(parser, "PROPERTY"))
						next_token(parser);
					expect_keyword(parser, "GRAPH");
				}
				if (parser->token == '{')
				{
					if (!parser->flags)
						parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "graph constructors are not implemented");
					(void) parse_inline_subquery_block(parser);
					return true;
				}
				if (target)
					flag_feature(parser, "GS12", parser->start);
				if (keyword(parser, "CURRENT_GRAPH") || keyword(parser, "CURRENT_PROPERTY_GRAPH"))
					kind = GQL_SESSION_CURRENT;
				else if (keyword(parser, "HOME_GRAPH") || keyword(parser, "HOME_PROPERTY_GRAPH"))
					kind = GQL_SESSION_HOME;
				else if (parser->token == TOKEN_PARAMETER)
				{
					kind = GQL_SESSION_GRAPH_REF;
					name = parser->text;
				}
				else
				{
					kind = GQL_SESSION_GRAPH;
					name = pstrdup(parse_graph_name(parser, false));
				}
				if (kind != GQL_SESSION_GRAPH)
					next_token(parser);
				record_session_edit(parser, query, kind, name, NULL, if_absent)->target = target;
			}
			return true;
		}
		if (keyword(parser, "BINDING") || keyword(parser, "TABLE"))
		{
			const char *init_start;
			char	   *pname;
			bool		if_absent;

			flag_feature(parser, "GS02", session_start);
			if (keyword(parser, "BINDING"))
			{
				next_token(parser);
				expect_keyword(parser, "TABLE");
			}
			else
				next_token(parser);
			if_absent = keyword(parser, "IF");
			if (if_absent)
			{
				next_token(parser);
				expect_keyword(parser, "NOT");
				expect_keyword(parser, "EXISTS");
			}
			if (parser->token != TOKEN_PARAMETER)
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"expected a session parameter name starting with '$'");
			pname = pstrdup(parser->text);
			next_token(parser);
			parse_optional_type_annotation(parser, "typed session tables are not implemented");
			expect_token(parser, '=');
			init_start = parser->start;
			if (keyword(parser, "BINDING") || keyword(parser, "TABLE") || parser->token == '{')
			{
				GqlTableVarBinding *tb = palloc0(sizeof(GqlTableVarBinding));

				flag_feature(parser, "GS10", init_start);
				if (keyword(parser, "BINDING"))
				{
					next_token(parser);
					expect_keyword(parser, "TABLE");
				}
				else if (keyword(parser, "TABLE"))
					next_token(parser);
				if (parser->flags == NULL)
				{
					record_session_edit(parser, query, GQL_SESSION_PARAMETER,
										pname, parse_literal_table(parser, NULL), if_absent);
					return true;
				}
				tb->name = pname;
				tb->query = parse_inline_subquery_block(parser);
				parser->table_vars = lappend(parser->table_vars, tb);
			}
			else
			{
				flag_feature(parser, "GS13", init_start);
				if (parser->token == TOKEN_PARAMETER)
				{
					record_session_edit(parser, query, GQL_SESSION_TABLE_REF,
										parser->text, NULL, if_absent)->target = pname;
					next_token(parser);
				}
				else if (!parser->flags)
					parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "named binding tables are not implemented");
				else
					(void) variable_identifier(parser, NULL);
			}
			return true;
		}
		if (keyword(parser, "VALUE"))
		{
			const char *init_start;
			bool		is_subquery;
			bool		if_absent = false;
			char	   *name;

			flag_feature(parser, "GS03", session_start);
			next_token(parser);
			if (keyword(parser, "IF"))
			{
				next_token(parser);
				expect_keyword(parser, "NOT");
				expect_keyword(parser, "EXISTS");
				if_absent = true;
			}
			if (parser->token != TOKEN_PARAMETER)
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"expected a session parameter name starting with '$'");
			name = parser->text;
			next_token(parser);
			parse_optional_type_annotation(parser, "typed GQL session parameters are not implemented");
			expect_token(parser, '=');
			init_start = parser->start;
			is_subquery = keyword(parser, "VALUE");
			flag_feature(parser, is_subquery ? "GS11" : "GS14", init_start);
			if (parser->flags != NULL)
				(void) parse_ordinary_value(parser, 0, GQL_SCALAR_RESULT);
			else
			{
				GqlValue	init;
				bool		contextual_null = keyword(parser, "NULL");

				if (parser->token == TOKEN_PARAMETER)
				{
					record_session_edit(parser, query, GQL_SESSION_VALUE_REF,
										parser->text, NULL, if_absent)->target = name;
					next_token(parser);
					if (parser->token != TOKEN_END && parser->token != ';' && !starts_session_command(parser))
						parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "expected a scalar session parameter");
					return true;
				}
				init = value(parser);
				if (init.boolean_null)
				{
					JsonbValue	null_bool = {.type = jbvNull};

					init.literal = JsonbValueToJsonb(&null_bool);
				}
				if ((!contextual_null && init.literal == NULL) || init.byte_string != NULL ||
					(parser->token != TOKEN_END && parser->token != ';' && !starts_session_command(parser)))
					parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
								"SESSION SET VALUE requires an exact number, boolean, text or NULL literal");
				record_session_edit(parser, query, contextual_null ? GQL_SESSION_NULL : GQL_SESSION_PARAMETER,
									name, init.literal, if_absent);
			}
			return true;
		}
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "unexpected GQL SESSION SET target");
	}
	if (keyword(parser, "RESET"))
	{
		bool		all;

		query->session_reset_seen = true;
		next_token(parser);
		all = keyword(parser, "ALL");
		if (all)
			next_token(parser);
		if (keyword(parser, "CHARACTERISTICS"))
		{
			next_token(parser);
			reset_session_characteristics(parser, query, session_start);
			return true;
		}
		if (all && !keyword(parser, "PARAMETERS"))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected CHARACTERISTICS or PARAMETERS after ALL");
		if (keyword(parser, "SCHEMA"))
		{
			flag_feature(parser, "GS05", session_start);
			next_token(parser);
			return true;
		}
		if (keyword(parser, "PROPERTY") || keyword(parser, "GRAPH"))
		{
			flag_feature(parser, "GS06", session_start);
			if (keyword(parser, "PROPERTY"))
			{
				next_token(parser);
				expect_keyword(parser, "GRAPH");
			}
			else
				next_token(parser);
			record_session_edit(parser, query, GQL_SESSION_RESET_GRAPH, NULL, NULL, false);
			return true;
		}
		if (keyword(parser, "TIME"))
		{
			flag_feature(parser, "GS07", session_start);
			next_token(parser);
			expect_keyword(parser, "ZONE");
			query->session_set_tz = "+00:00";
			return true;
		}
		if (keyword(parser, "PARAMETERS"))
		{
			/* §7.2 SR 2 and CR 2, 6. Both spellings of ALL PARAMETERS
			 * require GS04 as well as GS08. Reset only the parameters. */
			flag_feature(parser, "GS04", session_start);
			flag_feature(parser, "GS08", session_start);
			record_session_edit(parser, query, GQL_SESSION_PARAMETER, NULL, NULL, false);
			next_token(parser);
			return true;
		}
		if (keyword(parser, "PARAMETER") || parser->token == TOKEN_PARAMETER)
		{
			flag_feature(parser, "GS16", session_start);
			if (keyword(parser, "PARAMETER"))
				next_token(parser);
			if (parser->token != TOKEN_PARAMETER)
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"expected a session parameter name starting with '$'");
			record_session_edit(parser, query, GQL_SESSION_PARAMETER, parser->text, NULL, false);
			next_token(parser);
			return true;
		}
		reset_session_characteristics(parser, query, session_start);
		return true;
	}
	parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected SET, RESET or CLOSE after SESSION");
	return false;
}

static bool
parse_start_transaction(GqlParser *parser)
{
	const char *start = parser->start;

	if (!keyword(parser, "START"))
		return false;
	next_token(parser);
	expect_keyword(parser, "TRANSACTION");
	flag_feature(parser, "GT01", start);
	if (keyword(parser, "READ"))
	{
		for (;;)
		{
			const char *mode_start = parser->start;

			expect_keyword(parser, "READ");
			if (!keyword(parser, "ONLY") && !keyword(parser, "WRITE"))
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"expected ONLY or WRITE after READ in START TRANSACTION");
			flag_feature(parser, "GT02", mode_start);
			next_token(parser);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
	}
	return true;
}

/* §16.14. YIELD selects fields of completed records. Give the result its
 * own working table so that removing or renaming a field cannot change
 * DISTINCT, grouping, sorting, paging or errors in the producing query. */
static GqlQuery *
apply_yield_clause(GqlParser *parser, GqlQuery *sub)
{
	GqlQuery   *result = new_query();

	result->source = sub->source;
	result->exists_depth = sub->exists_depth;
	result->select_input = sub;
	result->yield_projection = true;
	expect_keyword(parser, "YIELD");
	for (;;)
	{
		GqlExpr    *field = palloc0(sizeof(GqlExpr));
		ListCell   *cell;
		const char *start = parser->start;
		bool		delimited = parser->token != TOKEN_IDENTIFIER;

		if (list_length(result->projections) == GQL_QUERY_MAX_COLUMNS)
			parse_error(parser, parser->request_syntax ? ERRCODE_SYNTAX_ERROR :
						ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL result columns");
		field->kind = GQL_EXPR_VARIABLE;
		field->position = expression_position(parser);
		field->variable = identifier(parser);
		if (keyword(parser, "AS"))
		{
			next_token(parser);
			field->alias = variable_identifier(parser, NULL);
		}
		else
		{
			if (delimited)
				flag_feature(parser, "PGGQL_DELIMITED_VARIABLE", start);
			field->alias = field->variable;
		}
		foreach(cell, result->projections)
		{
			const GqlExpr *previous = lfirst(cell);

			if (strcmp(previous->alias, field->alias) == 0)
				parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
							"duplicate GQL YIELD alias");
		}
		result->projections = lappend(result->projections, field);
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	return result;
}

static bool
starts_unsupported_program_suffix(GqlParser *parser, bool catalog)
{
	GqlParser	next = *parser;

	/* Recognize the boundary, not the grammar of the unsupported next statement. */
	if (keyword(parser, "NEXT"))
	{
		bool		catalog_next;
		bool		statement;

		next_token(&next);
		if (keyword(&next, "YIELD"))
		{
			do
			{
				next_token(&next);
				identifier(&next);
				if (keyword(&next, "AS"))
				{
					next_token(&next);
					variable_identifier(&next, NULL);
				}
			} while (next.token == ',');
		}
		catalog_next = starts_graph_ddl(&next);
		statement = catalog_next || starts_linear_query(&next) ||
			starts_primitive_data_modifying_statement(&next);
		if (statement && (catalog || catalog_next) && parser->flags == NULL &&
			parser->request_syntax)
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"a GQL catalog-modifying statement must be the only statement in its block");
		return statement;
	}
	if (keyword(parser, "COMMIT") || keyword(parser, "ROLLBACK"))
	{
		next_token(&next);
		parse_session_close(&next);
		if (next.token == ';')
			next_token(&next);
		return next.token == TOKEN_END;
	}
	return false;
}

static bool
starts_unsupported_read_suffix(GqlParser *parser)
{
	bool		set_operator = keyword(parser, "UNION") || keyword(parser, "EXCEPT") ||
		keyword(parser, "INTERSECT");

	if (set_operator || keyword(parser, "OTHERWISE"))
	{
		GqlParser	next = *parser;

		next_token(&next);
		if (set_operator && (keyword(&next, "ALL") || keyword(&next, "DISTINCT")))
			next_token(&next);
		return starts_linear_query(&next);
	}
	return starts_unsupported_program_suffix(parser, false);
}

/*
 * A scalar VALUE expression can be folded to the projection of its inner
 * query. A DELETE must never discard a property, predicate, or inner scope
 * and then use the name that happened to occur in that projection.
 * Only an identity projection of a single element binding is safe here.
 */
static char *
parse_delete_expression(GqlParser *parser)
{
	GqlParser	start = *parser;
	GqlScalarExpr *expr = parse_scalar_expr(parser, 0, 1, GQL_SCALAR_RESULT);
	bool		subquery = keyword(&start, "VALUE");
	int			parens = 0;

	flag_feature(parser, expr->value_subquery ? "GD03" : "GD04", start.start);
	if (expr->kind != GQL_SCALAR_REFERENCE || expr->reference == NULL ||
		expr->reference->kind != GQL_EXPR_VARIABLE || expr->reference->variable == NULL)
		goto unsupported;
	if (subquery)
	{
		next_token(&start);
		expect_token(&start, '{');
		if (!keyword(&start, "RETURN"))
			goto unsupported;
		next_token(&start);
	}
	while (start.token == '(')
	{
		parens++;
		next_token(&start);
	}
	if (!name_token(&start) || strcmp(start.text, expr->reference->variable) != 0)
		goto unsupported;
	next_token(&start);
	while (parens-- > 0)
	{
		if (start.token != ')')
			goto unsupported;
		next_token(&start);
	}
	if (subquery)
	{
		if (keyword(&start, "AS"))
		{
			next_token(&start);
			if (!name_token(&start))
				goto unsupported;
			next_token(&start);
		}
		if (start.token != '}')
			goto unsupported;
		next_token(&start);
	}
	if (start.start == parser->start)
		return expr->reference->variable;

unsupported:
	parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
				"GQL DELETE requires an element variable or its direct VALUE projection");
	return NULL;
}

static GqlQuery *
parse_query(const char *source, List **flags, Jsonb *json_parameters, HTAB *bound_parameters,
			const GqlRootInput *root, bool flag_graph_context)
{
	/*
	 * Top-level entry point for parsing a GQL query, data-modifying
	 * statement, or session/transaction command string into a GqlQuery AST.
	 *
	 * Initializes the lexer state, processes procedure preambles, session
	 * commands, transaction commands, linear statement pipelines (MATCH,
	 * FILTER, LET, FOR, CALL, INSERT, SET, REMOVE, DELETE, RETURN, SELECT),
	 * and set operations (UNION, EXCEPT, INTERSECT, OTHERWISE), and
	 * validates final token termination.
	 */
	bool		request_syntax = root != NULL;
	const char *table_marker = NULL;
	HTAB	   *null_parameters = NULL;
	GqlParser	parser = {.table_marker = &table_marker,
		.null_parameters = request_syntax && !flags && bound_parameters &&
		hash_get_num_entries(bound_parameters) ? &null_parameters : NULL,
		.json_parameters = json_parameters, .bound_parameters = bound_parameters,
		.flags = flags, .request_syntax = request_syntax, .request_limits = root != NULL && flags == NULL};
	GqlQuery   *query = new_query();
	int			wrappers;
	int			written_edges = 0;
	bool		terminated;
	bool		had_session_or_tx = false;
	ListCell   *grouped;

	set_parser_source(&parser, source);
	if (flag_graph_context)
		parser.graph_flag_query = query;
	enter_query_scope(&parser, query);
	query->source = source;
	/* §§6 and 9.2. Seed the first statement before parsing any nested
	 * query wrappers. Its input is independent of result inference, row
	 * count and any later NEXT statement. */
	if (root)
		query->program_input = root->types;
	next_token(&parser);
	if (flags != NULL && (keyword(&parser, "MATCH") || keyword(&parser, "OPTIONAL") ||
						  keyword(&parser, "RETURN") || starts_page_clause(&parser)))
		parser.match_flag_query = query;
	while (starts_session_command(&parser))
	{
		had_session_or_tx = true;
		parse_one_session_command(&parser, query);
		if (query->session_close == GQL_SESSION_CLOSE_ONLY)
		{
			query->session_command_only = true;
			query->omitted_result = true;
			goto end_program;
		}
	}
	/* An SQL function cannot own, commit or roll back its caller's transaction. */
	if (request_syntax && flags == NULL &&
		(keyword(&parser, "START") || keyword(&parser, "COMMIT") || keyword(&parser, "ROLLBACK")))
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"use PostgreSQL transaction control outside gql.request");
	if (flags != NULL && parse_start_transaction(&parser))
	{
		had_session_or_tx = true;
		while (starts_session_command(&parser))
		{
			parse_one_session_command(&parser, query);
			if (query->session_close == GQL_SESSION_CLOSE_ONLY)
				goto end_program;
		}
	}
	if (flags != NULL &&
		(keyword(&parser, "COMMIT") || keyword(&parser, "ROLLBACK")))
	{
		flag_feature(&parser, "GT01", parser.start);
		next_token(&parser);
		if (parse_session_close(&parser) != NULL)
			query->session_close = GQL_SESSION_CLOSE_AFTER_QUERY;
		query->session_command_only = true;
		query->omitted_result = true;
		goto end_program;
	}
	if (had_session_or_tx && (parser.token == TOKEN_END || parser.token == ';'))
	{
		query->session_command_only = true;
		query->omitted_result = true;
		goto end_program;
	}
	if (had_session_or_tx && flags == NULL)
		parse_error(&parser, ERRCODE_SYNTAX_ERROR, "send session commands separately from a GQL statement");
	parse_at_schema_clause(&parser);
	wrappers = open_query_wrappers(&parser);
	parse_optional_use_clause(&parser, query);
	if (starts_graph_ddl(&parser) && flags != NULL)
	{
		(void) parse_graph_ddl(&parser);
		while (keyword(&parser, "CREATE") || keyword(&parser, "DROP"))
			(void) parse_graph_ddl(&parser);
		if (keyword(&parser, "NEXT") || starts_linear_query(&parser) ||
			starts_primitive_data_modifying_statement(&parser))
		{
			flag_feature(&parser, "GP18", parser.start);
			if (keyword(&parser, "NEXT"))
			{
				flag_feature(&parser, "GQ20", parser.start);
				next_token(&parser);
				if (keyword(&parser, "YIELD"))
					apply_yield_clause(&parser, query);
			}
			parse_ambient_query(&parser, query, false);
		}
		close_query_wrappers(&parser, wrappers);
		goto after_composites;
	}
	if (keyword(&parser, "SELECT"))
	{
		parse_select(&parser, query);
		goto done;
	}
	parse_page_sequence(&parser, &query->initial_page, NULL, true);
	if (!keyword(&parser, "INSERT") && !keyword(&parser, "RETURN"))
		written_edges = parse_match_sequence(&parser, query, true, true);
	if (wrappers != 0 && !keyword(&parser, "RETURN") && parser.flags == NULL)
		parse_error(&parser, ERRCODE_SYNTAX_ERROR, "expected GQL RETURN inside a nested query");
	if (starts_primitive_data_modifying_statement(&parser))
	{
		if (written_edges > GQL_QUERY_MAX_EDGE_TERMS)
			parse_error(&parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL write MATCH exceeds eight edge terms");
		if (query->npatterns > GQL_QUERY_MAX_PATTERNS)
			parse_error(&parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL write MATCH exceeds four patterns");
	}
	if (keyword(&parser, "INSERT"))
	{
		flag_feature(&parser, "GD01", parser.start);
		parse_insert(&parser, query);
	}
	else if (keyword(&parser, "SET") || keyword(&parser, "REMOVE"))
	{
		List	   *groups = parser.flags != NULL && keyword(&parser, "SET") ?
			collect_query_groups(query) : NIL;
		int			nitems = 0;

		flag_feature(&parser, "GD01", parser.start);
		query->mutation = keyword(&parser, "SET") ? GQL_MUTATION_SET : GQL_MUTATION_REMOVE;
		next_token(&parser);
		for (;;)
		{
			GqlUpdate  *update = palloc0(sizeof(GqlUpdate));

			if (++nitems > GQL_QUERY_MAX_UPDATES)
				parse_error(&parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL SET/REMOVE items");
			update->target = expression(&parser);
			if (update->target->kind == GQL_EXPR_VARIABLE &&
				(parser.token == ':' || keyword(&parser, "IS")))
			{
				const char *start = parser.start;

				flag_feature(&parser, "GD02", start);
				update->target->kind = GQL_EXPR_GRAPH_ID;
				update->labels = parse_labels(&parser, true, false).names;
				if (list_length(update->labels) > 1)
					flag_feature(&parser, "PGGQL_MULTI_LABEL_UPDATE", start);
			}
			else if (update->target->kind == GQL_EXPR_VARIABLE &&
					 query->mutation == GQL_MUTATION_SET && parser.token == '=')
				parse_set_replacement(&parser, update, &nitems, groups);
			else if (update->target->kind != GQL_EXPR_PROPERTY || OidIsValid(update->target->type))
				parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"GQL SET/REMOVE targets must be properties or element labels");
			else if (query->mutation == GQL_MUTATION_SET)
			{
				expect_token(&parser, '=');
				update->value = parse_write_value(&parser, groups);
			}
			query->updates = lappend(query->updates, update);
			if (parser.token != ',')
				break;
			next_token(&parser);
		}
		list_free(groups);
	}
	else if (keyword(&parser, "DELETE") || keyword(&parser, "NODETACH") || keyword(&parser, "DETACH"))
	{
		flag_feature(&parser, "GD01", parser.start);
		query->mutation = GQL_MUTATION_DELETE;
		query->detach_delete = keyword(&parser, "DETACH");
		if (query->detach_delete || keyword(&parser, "NODETACH"))
			next_token(&parser);
		expect_keyword(&parser, "DELETE");
		for (;;)
		{
			GqlExpr    *target = palloc0(sizeof(GqlExpr));

			if (list_length(query->delete_targets) == GQL_QUERY_MAX_UPDATES)
				parse_error(&parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL DELETE targets");
			target->kind = GQL_EXPR_GRAPH_ID;
			target->position = expression_position(&parser);
			if (keyword(&parser, "VALUE") || parser.token == '(')
				target->variable = parse_delete_expression(&parser);
			else
				target->variable = variable_identifier(&parser, NULL);
			query->delete_targets = lappend(query->delete_targets, target);
			if (parser.token != ',')
				break;
			next_token(&parser);
		}
	}
	if (gql_has_page(&query->initial_page) && query->mutation != GQL_MUTATION_NONE)
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL paging before the first clause is supported only in read-only queries");
	if (query->nmatch_clauses != 0 && query->mutation != GQL_MUTATION_NONE)
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL MATCH chains are supported only in read-only queries");
	if (query->optional_match && query->mutation != GQL_MUTATION_NONE)
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL OPTIONAL MATCH is supported only in read-only queries");
	if (parser.match_property_map &&
		(query->mutation != GQL_MUTATION_NONE || query->quantified || gql_has_path_selection(query)))
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL MATCH property maps require fixed, non-selective reads");
	if (parser.where_truth_test &&
		(query->mutation != GQL_MUTATION_NONE || query->quantified || gql_has_path_selection(query)))
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL truth tests require fixed, non-selective read MATCH WHERE");
	if (query->mutation != GQL_MUTATION_NONE &&
		(parser.token == TOKEN_END || parser.token == ';' || keyword(&parser, "FINISH") ||
		 starts_session_command(&parser) || starts_unsupported_program_suffix(&parser, false)))
	{
		GqlExpr    *count = palloc0(sizeof(GqlExpr));

		if (keyword(&parser, "FINISH"))
		{
			flag_feature(&parser, "GQ27", parser.start);
			next_token(&parser);
			if (parser.token != TOKEN_END && parser.token != ';' &&
				!starts_session_command(&parser) &&
				!starts_unsupported_program_suffix(&parser, false))
				parse_error(&parser, ERRCODE_SYNTAX_ERROR, "expected end of GQL statement after FINISH");
		}
		query->omitted_result = parser.request_syntax;

		/* The SQL record API exposes a count even when the GQL write produces no result rows. */
		count->kind = GQL_EXPR_AGGREGATE;
		count->aggregate = GQL_AGG_COUNT;
		count->position = expression_position(&parser);
		query->projections = list_make1(count);
		query->grouping = GQL_GROUP_IMPLICIT;
	}
	else
		parse_return(&parser, query);
done:
	if (query->mutation != GQL_MUTATION_NONE || query->quantified || gql_has_path_selection(query))
		check_legacy_filter_limit(&parser, 0);
	close_query_wrappers(&parser, wrappers);
	while (keyword(&parser, "OTHERWISE") || keyword(&parser, "UNION") ||
		   keyword(&parser, "EXCEPT") || keyword(&parser, "INTERSECT"))
	{
		GqlCompositeOp op;
		GqlQuery   *rhs;
		GqlCompositeStep *step;
		List	   *saved_let = parser.let_bindings;
		bool		saved_prop_map = parser.match_property_map;
		GqlFlagQueryScope saved_scope = parser.flag_scope;

		if (query->mutation != GQL_MUTATION_NONE)
			parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL composite query operators are supported only in read-only queries");
		op = parse_query_conjunction(&parser, query->composite_steps);
		rhs = new_query();
		rhs->source = source;
		parser.let_bindings = NIL;
		parser.match_property_map = false;
		enter_query_scope(&parser, rhs);
		parse_ambient_query(&parser, rhs, false);
		parser.let_bindings = saved_let;
		parser.match_property_map = saved_prop_map;
		parser.flag_scope = saved_scope;
		if (query->return_star_position == 0 && rhs->return_star_position == 0 &&
			list_length(rhs->projections) != list_length(query->projections))
			parse_error(&parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						"each GQL composite query branch must have the same number of columns");
		if (!parser.flags)
		{
			ListCell   *a;
			ListCell   *b;

			forboth(a, query->projections, b, rhs->projections)
			{
				GqlExpr    *x = lfirst(a);
				GqlExpr    *y = lfirst(b);
				uint32		left = x->kind == GQL_EXPR_COMPOUND && x->compound ? x->compound->object_family :
					input_object_family(query, x);
				uint32		right;

				if (x->alias && y->alias && strcmp(x->alias, y->alias))
				{
					ListCell   *candidate;

					foreach(candidate, rhs->projections)
					{
						GqlExpr    *named = lfirst(candidate);

						if (named->alias && !strcmp(x->alias, named->alias))
						{
							y = named;
							break;
						}
					}
				}
				right = y->kind == GQL_EXPR_COMPOUND && y->compound ? y->compound->object_family :
					input_object_family(rhs, y);

				if (left != right)
					parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
								"mixed graph, table and scalar composite columns are not supported");
			}
		}
		step = palloc0(sizeof(GqlCompositeStep));
		step->op = op;
		step->right = rhs;
		query->composite_steps = lappend(query->composite_steps, step);
	}
after_composites:
	while (keyword(&parser, "NEXT"))
	{
		const char *next_start = parser.start;
		GqlParser	 saved_parser = parser;
		GqlQuery   *rhs;
		List	   *saved_let = parser.let_bindings;
		bool		saved_prop_map = parser.match_property_map;
		GqlFlagQueryScope saved_scope = parser.flag_scope;

		/* Validate NEXT [YIELD ...] boundary syntax first. */
		(void) starts_unsupported_program_suffix(&parser, false);
		if ((query->mutation != GQL_MUTATION_NONE ||
			 (query->input_page.next != NULL && !parser.request_syntax)) &&
			parser.flags == NULL)
		{
			parser = saved_parser;
			break;
		}
		flag_feature(&parser, "GQ20", next_start);
		next_token(&parser);
		if (keyword(&parser, "YIELD"))
			query = apply_yield_clause(&parser, query);
		if (starts_graph_ddl(&parser))
		{
			if (parser.flags != NULL)
			{
				flag_feature(&parser, "GP18", parser.start);
				while (starts_graph_ddl(&parser))
					(void) parse_graph_ddl(&parser);
				continue;
			}
			parser = saved_parser;
			break;
		}
		rhs = new_query();
		rhs->source = source;
		rhs->select_input = query;
		/* NEXT consumes the previous table. It does not nest the new
		 * statement inside the producer's private name scope. */
		rhs->ambient_query = query->ambient_query;
		rhs->next_input = true;
		parser.let_bindings = NIL;
		parser.for_table_var = NULL;
		parser.match_property_map = false;
		enter_query_scope(&parser, rhs);
		parse_ambient_query(&parser, rhs, false);
		parser.let_bindings = saved_let;
		parser.match_property_map = saved_prop_map;
		parser.flag_scope = saved_scope;
		query = rhs;
	}
	if (parser.flags != NULL && (keyword(&parser, "COMMIT") || keyword(&parser, "ROLLBACK")))
	{
		GqlParser	look = parser;

		next_token(&look);
		parse_session_close(&look);
		if (look.token == ';')
			next_token(&look);
		if (look.token == TOKEN_END)
		{
			flag_feature(&parser, "GT01", parser.start);
			next_token(&parser);
		}
	}
	while (starts_session_command(&parser))
	{
		if (parse_session_close(&parser) != NULL)
		{
			query->session_close = GQL_SESSION_CLOSE_AFTER_QUERY;
			break;
		}
		if (flags == NULL)
			parse_error(&parser, ERRCODE_SYNTAX_ERROR, "only SESSION CLOSE may follow a GQL statement");
		parse_one_session_command(&parser, query);
	}
end_program:
	terminated = parser.token == ';';
	if (terminated)
	{
		flag_feature(&parser, "PGGQL_TRAILING_SEMICOLON", parser.start);
		next_token(&parser);
	}
	if (parser.token != TOKEN_END)
	{
		bool		unsupported = parser.token == TOKEN_IDENTIFIER;

		if (request_syntax && query->session_close == GQL_SESSION_KEEP)
			unsupported = query->mutation == GQL_MUTATION_NONE ?
				(!terminated && starts_unsupported_read_suffix(&parser)) :
				starts_unsupported_program_suffix(&parser, false);
		if (query->session_close != GQL_SESSION_KEEP || (request_syntax && !unsupported))
			parse_error(&parser, ERRCODE_SYNTAX_ERROR, "unexpected token after GQL statement");
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"trailing clauses or multiple GQL statements are not implemented");
	}
	if (query->quantified && request_syntax)
		query->exists_bodies = parser.nexists;
	inspect_pending_aggregates(&parser);
	flag_path_conditions(&parser);
	flag_path_comparisons(&parser);
	flag_inherited_path_joins(&parser);
	flag_inherited_star_sort_keys(&parser);
	foreach(grouped, parser.flag_group_alias_queries)
		flag_select_group_aliases(&parser, lfirst(grouped));
	flag_group_aggregates(&parser);
	flag_match_headings(&parser, query);
	if (parser.source_positions != NULL)
		pfree(parser.source_positions);
	if (null_parameters)
		resolve_parameter_declarations(null_parameters);
	query->table_marker = table_marker;
	return query;
}

GqlQuery *
gql_parse_query(const char *source, Jsonb *json_parameters, HTAB *bound_parameters,
				const GqlRootInput *root)
{
	return parse_query(source, NULL, json_parameters, bound_parameters, root, false);
}

typedef struct GqlPropertyDeclaration
{
	char		name[GQL_IDENTIFIER_BUFSIZE];
	GqlValueType *type;
	GqlFlagDimensions unmapped;
	bool		required;
	const GqlElementType *last_element;
} GqlPropertyDeclaration;

static HTAB *
new_property_declarations(void)
{
	HASHCTL		ctl = {0};

	ctl.keysize = GQL_IDENTIFIER_BUFSIZE;
	ctl.entrysize = sizeof(GqlPropertyDeclaration);
	ctl.hcxt = CurrentMemoryContext;
	return hash_create("GQL property declarations", 32, &ctl,
					   HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);
}

static void
parse_property_types(GqlParser *parser, GqlElementType *element, HTAB *declarations)
{
	List	   *fields = NIL;
	bool		local = declarations == NULL;

	/* §22.17 combines declarations across a graph type. In a
	 * standalone constraint each element has its own namespace. */
	if (local)
		declarations = new_property_declarations();
	expect_token(parser, '{');
	if (parser->token != '}')
	{
		for (;;)
		{
			GqlPropertyType *property;
			GqlPropertyDeclaration *entry;
			GqlFlagDimensions unmapped = {0};
			GqlValueType *type;
			uint32		mask;
			const char *prop_start = parser->start;
			bool		found;

			if (list_length(element->properties) == GQL_DDL_MAX_PROPERTIES)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
							"too many properties in a GQL element type");
			property = palloc0(sizeof(GqlPropertyType));
			property->name = identifier(parser);
			if (parser->token == TOKEN_TYPED || keyword(parser, "TYPED"))
				next_token(parser);
			property->type = parse_bounded_type(parser, &property->bounds, NULL, &mask, NULL, false,
												"unsupported GQL property type in graph definition",
												parser->flags ? &unmapped : NULL);
			if (parser->flags == NULL && gql_property_sql_type(property->type) == NULL)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"unsupported GQL property type in graph definition");
			entry = hash_search(declarations, property->name, HASH_ENTER, &found);
			if (found && entry->last_element == element)
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							"duplicate property declaration in a GQL element type");
			if (keyword(parser, "NOT"))
			{
				flag_feature(parser, "GV90", parser->start);
				next_token(parser);
				expect_keyword(parser, "NULL");
				property->required = true;
			}
			if (property->type == INT4OID || property->type == INT8OID ||
				property->type == NUMERICOID || property->type == FLOAT8OID)
				type = gql_numeric_type(property->type, property->bounds, -1, false);
			else
			{
				uint32		family = property->type == INTERVALOID ? mask : gql_carrier_family(property->type);

				/* Flagging also accepts declarations outside the SQL profile. */
				if (unmapped.kind != FLAG_TYPE_STRING)
					unmapped = (GqlFlagDimensions) {0};
				type = gql_value_type(family ? family : GQL_TYPED_ANY, false);
				type->bounds = property->bounds;
			}
			fields = lappend(fields, gql_type_field(property->name,
													gql_type_variant(type, !property->required)));
			if (found)
			{
				bool		same;

				/* §22.17 compares normalized descriptors, not key occurrences. */
				if (unmapped.kind != FLAG_TYPE_MAPPED || entry->unmapped.kind != FLAG_TYPE_MAPPED)
					same = entry->unmapped.kind == unmapped.kind &&
						entry->unmapped.precision == unmapped.precision &&
						entry->unmapped.scale == unmapped.scale;
				else
					same = gql_type_precedence(entry->type, type) == 0;
				if (!same || entry->required != property->required)
					flag_feature(parser, "GG26", prop_start);
				if (!same && parser->flags == NULL)
					parse_error(parser, ERRCODE_DATATYPE_MISMATCH,
								"a GQL property must have the same scalar type throughout the graph type");
			}
			entry->type = type;
			entry->unmapped = unmapped;
			entry->required = property->required;
			entry->last_element = element;
			element->properties = lappend(element->properties, property);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
	}
	expect_token(parser, '}');
	if (local)
		hash_destroy(declarations);
	element->property_record = gql_record_type(fields, false);
}

static bool
starts_type_implication_with_labels(GqlParser *parser)
{
	GqlParser	lookahead = *parser;

	if (!type_implication(parser))
		return false;
	next_token(&lookahead);
	return starts_type_labels(&lookahead);
}

/* Distinguish a label keyword used as a name or alias before an explicit key. */
static bool
starts_type_key_labels(GqlParser *parser, bool pattern)
{
	GqlParser	lookahead = *parser;
	bool		single = keyword(parser, "LABEL");

	if (!starts_type_labels(parser))
		return false;
	do
	{
		next_token(&lookahead);
		if (!name_token(&lookahead))
			return false;
		next_token(&lookahead);
	} while (!single && lookahead.token == '&');
	if (!type_implication(&lookahead))
		return false;
	next_token(&lookahead);
	return starts_type_labels(&lookahead) ||
		(pattern && (lookahead.token == '{' || lookahead.token == ')'));
}

static const char *
node_type_alias(GqlParser *parser)
{
	if (parser->token == TOKEN_DELIMITED_IDENTIFIER || parser->token == TOKEN_DOUBLE_QUOTED)
		flag_feature(parser, "PGGQL_DELIMITED_NODE_TYPE_ALIAS", parser->start);
	return identifier(parser);
}

static const char *
parse_optional_node_type_reference(GqlParser *parser, bool allow_declaration)
{
	if (!name_token(parser))
		return NULL;
	if (type_label_keyword(parser))
	{
		GqlParser	lookahead = *parser;

		next_token(&lookahead);
		if (lookahead.token != ')' && lookahead.token != ':' && lookahead.token != '{' &&
			lookahead.token != TOKEN_IMPLIES &&
			!starts_type_implication_with_labels(&lookahead) &&
			!(allow_declaration && type_label_keyword(&lookahead) &&
			  starts_type_key_labels(&lookahead, true)))
			return NULL;
	}
	return node_type_alias(parser);
}

static List *
parse_optional_type_labels(GqlParser *parser, bool node)
{
	List	   *labels = NIL;
	bool		single = keyword(parser, "LABEL");

	if (!starts_type_labels(parser))
		return NIL;
	next_token(parser);
	parse_declared_label(parser, &labels);
	while (node && !single && parser->token == '&')
	{
		next_token(parser);
		parse_declared_label(parser, &labels);
	}
	list_sort(labels, compare_type_labels);
	for (int i = 1; i < list_length(labels); i++)
	{
		if (strcmp(list_nth(labels, i - 1), list_nth(labels, i)) == 0)
			parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
						"duplicate label in a GQL node type label set");
	}
	return labels;
}

#include "property_shape.h"
#include "type_implication.h"
#include "edge_implication.h"

static void
append_endpoint_labels(StringInfo out, const List *labels)
{
	ListCell   *cell;

	foreach(cell, labels)
		appendStringInfo(out, "%s%s", cell == list_head(labels) ? "" : " & ",
						 (const char *) lfirst(cell));
}

static List *
resolve_endpoint_type(GqlParser *parser, List *nodes, GqlEndpointType *endpoint)
{
	StringInfoData label_set;
	ListCell   *cell;

	if (endpoint->labels == NIL && endpoint->name == NULL && !endpoint->has_implication)
		return NIL;
	foreach(cell, nodes)
	{
		const GqlElementType *node = lfirst(cell);

		if (endpoint->name != NULL)
		{
			const char *reference = node->alias == NULL ? node->name : node->alias;

			if (reference == NULL || strcmp(reference, endpoint->name) != 0)
				continue;
		}
		else if (endpoint->has_implication
				 ? (parser->request_syntax && !node->has_key) ||
				 !same_type_labels(node->key_labels, endpoint->key_labels) ||
				 !same_type_labels(node->labels, endpoint->labels)
				 : !node_type_matches_labels(node, endpoint->labels))
			continue;
		endpoint->property_record = node->property_record;
		return node->labels;
	}
	if (endpoint->name != NULL)
		parse_error(parser, ERRCODE_UNDEFINED_OBJECT,
					psprintf("unknown GQL endpoint node type name \"%s\"", endpoint->name));
	initStringInfo(&label_set);
	append_endpoint_labels(&label_set, endpoint->labels);
	if (endpoint->has_implication)
	{
		StringInfoData key_set;

		initStringInfo(&key_set);
		append_endpoint_labels(&key_set, endpoint->key_labels);
		parse_error(parser, ERRCODE_UNDEFINED_OBJECT,
					psprintf("no GQL endpoint node type with key set \"%s\" and final label set \"%s\"",
							 key_set.data, label_set.data));
	}
	parse_error(parser, ERRCODE_UNDEFINED_OBJECT,
				psprintf("unknown GQL endpoint node type \"%s\"", label_set.data));
	return NIL;
}

static bool
starts_anonymous_node_phrase(GqlParser *parser)
{
	GqlParser	lookahead = *parser;

	if (!type_label_keyword(parser))
		return parser->token == ':' || parser->token == '{' || parser->token == TOKEN_IMPLIES;
	next_token(&lookahead);
	if (starts_type_implication_with_labels(&lookahead))
		return false;
	if (!name_token(&lookahead))
		return false;
	if (type_label_keyword(&lookahead))
	{
		/* Without implied labels, retain the existing phrase disambiguation. */
		if (starts_type_key_labels(parser, false))
			return true;
		if (starts_type_key_labels(&lookahead, false))
			return false;
	}
	if (keyword(&lookahead, "AS"))
	{
		/* Preserve a label named AS, including an explicit alias after it. */
		next_token(&lookahead);
		if (!keyword(&lookahead, "AS"))
			return !name_token(&lookahead) || keyword(&lookahead, "IMPLIES");
		next_token(&lookahead);
		return name_token(&lookahead);
	}
	if (!type_label_keyword(&lookahead))
		return true;

	/* Two label keywords can be an introducer and label, or a name and introducer. */
	next_token(&lookahead);
	if (!keyword(&lookahead, "AS"))
		return !name_token(&lookahead);
	/* AS can itself be the label unless it introduces a trailing alias. */
	next_token(&lookahead);
	if (!name_token(&lookahead))
		return false;
	next_token(&lookahead);
	return lookahead.token == ',' || lookahead.token == '}';
}

static bool
parse_node_type_labels(GqlParser *parser, List **labels, List **key_labels)
{
	List	   *implied;
	const char *imp_start;

	*labels = parse_optional_type_labels(parser, true);
	if (!type_implication(parser))
		return false;

	imp_start = parser->start;
	flag_feature(parser, "GG21", imp_start);
	*key_labels = *labels;
	if (*key_labels == NIL)
		flag_feature(parser, "GG23", imp_start);
	next_token(parser);
	implied = parse_optional_type_labels(parser, true);
	if (*key_labels == NIL)
		*labels = implied;
	else if (implied != NIL)
	{
		if (list_length(*key_labels) + list_length(implied) > GQL_MAX_NODE_LABELS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL node type labels");
		*labels = list_concat_copy(*key_labels, implied);
		list_sort(*labels, compare_type_labels);
		for (int i = 1; i < list_length(*labels); i++)
			if (strcmp(list_nth(*labels, i - 1), list_nth(*labels, i)) == 0)
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							"a GQL node type label cannot be both key and implied");
	}
	return true;
}

static void
parse_node_type_phrase(GqlParser *parser, GqlElementType *element, HTAB *declarations, bool standalone)
{
	element->has_key = parse_node_type_labels(parser, &element->labels, &element->key_labels);
	if (element->name == NULL && element->labels == NIL && parser->token != '{')
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"an anonymous GQL node type phrase requires labels or a property declaration");
	if (parser->token == '{')
		parse_property_types(parser, element, declarations);
	if (!standalone && keyword(parser, "AS"))
	{
		next_token(parser);
		element->alias = node_type_alias(parser);
	}
}

static bool
starts_anonymous_edge_phrase(GqlParser *parser)
{
	GqlParser	lookahead = *parser;

	if (!type_label_keyword(parser))
		return parser->token == ':' || parser->token == TOKEN_IMPLIES;
	next_token(&lookahead);
	if (starts_type_implication_with_labels(&lookahead))
		return false;
	if (!name_token(&lookahead))
		return false;
	if (!type_label_keyword(&lookahead))
		return true;

	/* With two label keywords, the first can be a name and the second an introducer. */
	next_token(&lookahead);
	if (!keyword(&lookahead, "CONNECTING"))
		return !name_token(&lookahead);
	next_token(&lookahead);
	return lookahead.token == '(';
}

static void
parse_edge_type_filler(GqlParser *parser, GqlElementType *element, HTAB *declarations)
{
	const char *elem_start = parser->start;

	element->labels = parse_optional_type_labels(parser, false);
	if (type_implication(parser))
	{
		const char *imp_start = parser->start;
		List	   *implied;

		element->has_key = true;
		element->key_labels = element->labels;
		flag_feature(parser, "GG21", imp_start);
		if (element->labels == NIL)
			flag_feature(parser, "GG23", imp_start);
		next_token(parser);
		implied = parse_optional_type_labels(parser, false);
		if (element->labels == NIL)
			element->labels = implied;
		else if (implied != NIL)
			parse_error(parser, ERRCODE_SYNTAX_ERROR,
						"a GQL edge type label implication cannot specify both a key and an implied label");
	}
	if (element->labels == NIL)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL edge type label");
	if (declarations && !element->has_key)
		flag_feature(parser, "GG22", elem_start);
	if (parser->token == '{')
		parse_property_types(parser, element, declarations);
}

static void
parse_edge_type_phrase(GqlParser *parser, GqlElementType *element, HTAB *declarations)
{
	const char *left;
	const char *right;
	bool		incoming;

	parse_edge_type_filler(parser, element, declarations);
	expect_keyword(parser, "CONNECTING");
	expect_token(parser, '(');
	left = node_type_alias(parser);
	incoming = parser->token == TOKEN_LEFT_ARROW;
	if (element->undirected ? parser->token == '~' : (incoming || parser->token == TOKEN_RIGHT_ARROW))
		next_token(parser);
	else
		expect_keyword(parser, "TO");
	right = node_type_alias(parser);
	expect_token(parser, ')');
	element->source.name = incoming ? right : left;
	element->target.name = incoming ? left : right;
}

static bool
parse_element_type_pattern(GqlParser *parser, GqlElementType *element,
						   bool edge_prefix, HTAB *declarations, bool constraint, bool standalone)
{
	GqlParser	filler;
	GqlEndpointType left = {0};
	bool		has_properties;
	bool		edge;

	expect_token(parser, '(');
	filler = *parser;
	left.name = parse_optional_node_type_reference(parser, true);
	left.has_implication = parse_node_type_labels(parser, &left.labels, &left.key_labels);
	has_properties = parser->token == '{';
	if (has_properties)
	{
		GqlElementType *owner = standalone ? palloc0_object(GqlElementType) : element;

		parse_property_types(parser, owner, declarations);
		element->properties = owner->properties;
		element->property_record = owner->property_record;
	}
	expect_token(parser, ')');
	if (starts_full_tilde_edge(parser) && !constraint && parser->flags == NULL)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "undirected GQL edge types are not supported");
	edge = edge_prefix || starts_edge(parser) || starts_full_tilde_edge(parser);
	if (edge)
	{
		bool		incoming = parser->token == TOKEN_LEFT_ARROW_BRACKET;
		GqlEndpointType right = {0};
		const char *right_start;

		if ((!edge_prefix && element->name != NULL) ||
			(left.name != NULL && (left.labels != NIL || left.has_implication)))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"an edge endpoint cannot declare a GQL node type");
		if (has_properties)
		{
			if (!standalone || left.name)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"a GQL edge endpoint cannot declare properties");
			left.property_record = element->property_record;
			element->properties = NIL;
			element->property_record = NULL;
		}
		if (!standalone && left.name == NULL && left.labels != NIL)
			flag_feature(parser, "GG24", filler.start);
		if (parser->token == TOKEN_TILDE_LEFT_BRACKET && !element->undirected)
			flag_feature(parser, "GH02", parser->start);
		element->undirected = parser->token == TOKEN_TILDE_LEFT_BRACKET;
		expect_token(parser, element->undirected ? TOKEN_TILDE_LEFT_BRACKET :
					 incoming ? TOKEN_LEFT_ARROW_BRACKET : TOKEN_MINUS_BRACKET);
		parse_edge_type_filler(parser, element, declarations);
		expect_token(parser, element->undirected ? TOKEN_BRACKET_TILDE :
					 incoming ? TOKEN_BRACKET_MINUS : TOKEN_BRACKET_RIGHT_ARROW);
		expect_token(parser, '(');
		right_start = parser->start;
		right.name = parse_optional_node_type_reference(parser, false);
		if (right.name == NULL)
			right.has_implication = parse_node_type_labels(parser, &right.labels, &right.key_labels);
		else if (type_implication(parser))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"an edge endpoint cannot declare a GQL node type");
		if (standalone && !right.name && parser->token == '{')
		{
			GqlElementType *endpoint = palloc0_object(GqlElementType);

			parse_property_types(parser, endpoint, declarations);
			right.property_record = endpoint->property_record;
		}
		else if (right.has_implication && parser->token == '{')
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"a GQL edge endpoint cannot declare properties");
		if (!standalone && right.name == NULL && right.labels != NIL)
			flag_feature(parser, "GG24", right_start);
		expect_token(parser, ')');
		/* §18.3 SR17c/18c. An inline endpoint of a closed edge
		 * reference denotes a closed node, even for (). Named endpoints
		 * get their shape from the graph declaration instead. */
		if (standalone)
		{
			if (!left.name && !left.property_record)
				left.property_record = gql_record_type(NIL, false);
			if (!right.name && !right.property_record)
				right.property_record = gql_record_type(NIL, false);
		}
		element->source = incoming ? right : left;
		element->target = incoming ? left : right;
	}
	else
	{
		if (!left.has_implication && left.labels == NIL && keyword(&filler, "IMPLIES"))
			parse_error(&filler, ERRCODE_SYNTAX_ERROR,
						"use => for an anonymous GQL label implication");
		if (!standalone && !left.has_implication && left.labels != NIL)
			flag_feature(parser, "GG22", filler.start);
		element->alias = left.name;
		element->labels = left.labels;
		element->key_labels = left.key_labels;
		element->has_key = left.has_implication;
	}
	return edge;
}

static void
parse_type_body(GqlParser *parser, GqlGraphDdl *ddl, bool standalone, bool constraint)
{
	/*
	 * Parse an inline brace-delimited graph type specification containing
	 * node type and directed/undirected edge type element declarations,
	 * resolving endpoint references and label sets into the DDL descriptor.
	 */
	HTAB	   *declarations;
	int			ntypes = 0;
	ListCell   *cell;
	const char *start = parser->start;

	if (!standalone)
		expect_token(parser, '{');
	if (!standalone && parser->token == '}')
	{
		flag_feature(parser, "PGGQL_EMPTY_GRAPH_TYPE", start);
		next_token(parser);
		return;
	}

	declarations = standalone ? NULL : new_property_declarations();

	for (;;)
	{
		GqlElementType *element;
		List	  **types;
		bool		edge;
		bool		directed;
		bool		undirected;
		bool		edge_prefix;
		bool		node_prefix;

		if (++ntypes > GQL_DDL_MAX_TYPES)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
						"too many element types in a GQL graph type");
		element = palloc0(sizeof(GqlElementType));
		undirected = keyword(parser, "UNDIRECTED");
		if (undirected)
			flag_feature(parser, "GH02", parser->start);
		if (undirected && !constraint && parser->flags == NULL)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"undirected GQL edge types are not supported");
		directed = keyword(parser, "DIRECTED");
		element->undirected = undirected;
		if (directed || undirected)
			next_token(parser);
		edge_prefix = keyword(parser, "EDGE") || keyword(parser, "RELATIONSHIP");
		node_prefix = keyword(parser, "NODE") || keyword(parser, "VERTEX");
		if ((directed || undirected) && !edge_prefix)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected EDGE or RELATIONSHIP after DIRECTED");
		if (edge_prefix || node_prefix)
		{
			next_token(parser);
			if (keyword(parser, "TYPE"))
			{
				next_token(parser);
				if (parser->token == '(')
					parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL element type name after TYPE");
			}
			if (node_prefix && keyword(parser, "IMPLIES"))
			{
				GqlParser	lookahead = *parser;

				/* Prefer the existing type name when IMPLIES is the first word. */
				next_token(&lookahead);
				if (lookahead.token != '(' && !starts_type_labels(&lookahead) &&
					!type_implication(&lookahead))
					parse_error(parser, ERRCODE_SYNTAX_ERROR,
								"use => for an anonymous GQL label implication");
			}
			if (!(node_prefix && starts_anonymous_node_phrase(parser)) &&
				!((directed || undirected) && starts_anonymous_edge_phrase(parser)))
			{
				flag_feature(parser, "GG20", parser->start);
				element->name = identifier(parser);
			}
		}
		if (node_prefix && parser->token != '(')
		{
			const char *phrase_start = parser->start;

			parse_node_type_phrase(parser, element, declarations, standalone);
			if (!standalone && element->key_labels == NIL && element->labels != NIL)
				flag_feature(parser, "GG22", phrase_start);
			edge = false;
		}
		else if ((directed || undirected) && parser->token != '(')
		{
			parse_edge_type_phrase(parser, element, declarations);
			edge = true;
		}
		else
		{
			edge = parse_element_type_pattern(parser, element, edge_prefix, declarations, constraint, standalone);
			if ((directed || undirected) && element->undirected != undirected)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "edge type direction does not match its pattern");
		}
		if (!element->property_record)
			element->property_record = gql_record_type(NIL, false);
		/* Legacy names unrelated to the declared labels are aliases.
		 * A type name present in the label set supplies its singleton key. */
		if (parser->request_syntax && !element->has_key && element->name)
		{
			List	   *key = list_make1((void *) element->name);

			if (contains_type_labels(element->labels, key))
			{
				element->has_key = true;
				element->key_labels = key;
			}
		}
		types = edge ? &ddl->edge_types : &ddl->node_types;
		foreach(cell, *types)
		{
			const GqlElementType *prior = lfirst(cell);
			const char *reference = element->alias == NULL ? element->name : element->alias;
			const char *prior_reference = prior->alias == NULL ? prior->name : prior->alias;

			if (element->name != NULL && prior->name != NULL &&
				strcmp(prior->name, element->name) == 0 &&
				(!edge || !same_type_labels(prior->labels, element->labels)))
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							psprintf("duplicate GQL %s type name \"%s\"",
									 edge ? "edge" : "node", element->name));
			if (!edge && reference != NULL && prior_reference != NULL &&
				strcmp(reference, prior_reference) == 0)
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							psprintf("duplicate GQL endpoint node type alias \"%s\"", reference));
			if (!edge && same_type_labels(prior->labels, element->labels))
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							list_length(element->labels) == 1
							? "duplicate label in a GQL node or edge type declaration"
							: "duplicate label set in a GQL node type declaration");
			if (!edge &&
				((element->key_labels != NIL && node_type_matches_labels(prior, element->key_labels)) ||
				 (prior->key_labels != NIL &&
				  same_type_labels(prior->key_labels, element->labels))))
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							"a GQL node type key label set conflicts with another node type");
			if (!edge && parser->request_syntax)
			{
				/* NIL may also represent the explicit empty key. */
				if (element->has_key && element->key_labels == NIL &&
					prior->has_key && prior->key_labels == NIL)
					parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
								"duplicate empty GQL node type key");
				if ((element->has_key && element->key_labels == NIL &&
					 (!contains_type_labels(prior->labels, element->labels) ||
					  !property_shape_matches(element->property_record, prior->property_record))) ||
					(prior->has_key && prior->key_labels == NIL &&
					 (!contains_type_labels(element->labels, prior->labels) ||
					  !property_shape_matches(prior->property_record, element->property_record))))
					parse_error(parser, ERRCODE_SYNTAX_ERROR,
								"GQL node type does not satisfy the labels and property types implied by a key");
				check_node_implication(parser, element, prior);
				check_node_implication(parser, prior, element);
			}
		}
		*types = lappend(*types, element);
		if (standalone)
			return;
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	expect_token(parser, '}');
	foreach(cell, ddl->edge_types)
	{
		GqlElementType *edge = lfirst(cell);
		ListCell   *previous;

		edge->source.labels = resolve_endpoint_type(parser, ddl->node_types, &edge->source);
		edge->target.labels = resolve_endpoint_type(parser, ddl->node_types, &edge->target);
		foreach(previous, ddl->edge_types)
		{
			GqlElementType *prior = lfirst(previous);

			if (previous == cell)
				break;
			if (parser->request_syntax &&
				(!edge_admits(edge, prior) || !edge_admits(prior, edge)))
				parse_error(parser, ERRCODE_SYNTAX_ERROR,
							"GQL edge type does not satisfy the shape or endpoints implied by a key");
			if (prior->undirected != edge->undirected || !same_type_labels(prior->labels, edge->labels))
				continue;
			if (endpoint_types_overlap(&prior->source, &edge->source) &&
				endpoint_types_overlap(&prior->target, &edge->target))
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							"overlapping endpoint pairs for a GQL edge label");
			if (gql_type_precedence(prior->property_record, edge->property_record) != 0)
				parse_error(parser, ERRCODE_DATATYPE_MISMATCH,
							"declarations of a GQL edge label must share one property shape");
			prior->variant = foreach_current_index(previous) + 1;
			edge->variant = foreach_current_index(cell) + 1;
			edge->alternative = true;
			flag_feature(parser, "GG25", start);
		}
	}
	hash_destroy(declarations);
}

static void
parse_inline_graph_type(GqlParser *parser, GqlGraphDdl *ddl)
{
	parse_type_body(parser, ddl, false, false);
}

static bool
starts_closed_element_type(GqlParser *parser)
{
	GqlParser	look = *parser;

	if (parser->token == '(' || keyword(parser, "DIRECTED") || keyword(parser, "UNDIRECTED"))
		return true;
	if (!keyword(parser, "NODE") && !keyword(parser, "VERTEX") &&
		!keyword(parser, "EDGE") && !keyword(parser, "RELATIONSHIP"))
		return false;
	next_token(&look);
	return starts_type_labels(&look) || look.token == '{' || type_implication(&look) ||
		keyword(&look, "TYPE") || (name_token(&look) && !reserved_identifier(look.text) &&
									!keyword(&look, "LIST") && !keyword(&look, "ARRAY"));
}

static GqlValueType *
endpoint_descriptor(const GqlEndpointType *endpoint, List *nodes)
{
	ListCell   *cell;
	GqlValueType *type;

	if (!gql_typed_endpoint(endpoint))
		return NULL;
	foreach(cell, nodes)
	{
		GqlValueType *node = lfirst(cell);

		if (same_type_labels(node->labels, endpoint->labels))
			return node;
	}
	type = gql_reference_type(GQL_TYPED_NODE, endpoint->labels, endpoint->property_record, NULL, NULL, false);
	type->type_name = endpoint->name;
	return type;
}

/* Share the DDL grammar, including endpoint resolution, without creating a
 * catalog object. Standalone endpoint names are bound to the operand graph. */
static GqlValueType *
parse_object_constraint(GqlParser *parser, bool graph)
{
	GqlGraphDdl ddl = {0};
	List	   *nodes = NIL;
	List	   *edges = NIL;
	ListCell   *cell;
	const char *start = parser->start;
	GqlValueType *result;

	check_stack_depth();
	parse_type_body(parser, &ddl, !graph, true);
	foreach(cell, ddl.node_types)
	{
		const GqlElementType *node = lfirst(cell);
		GqlValueType *type = gql_reference_type(GQL_TYPED_NODE, node->labels,
												 node->property_record, NULL, NULL, false);

		if (!graph && !node->labels && !node->properties)
			type->type_name = node->name;
		nodes = lappend(nodes, type);
	}
	foreach(cell, ddl.edge_types)
	{
		const GqlElementType *edge = lfirst(cell);

		edges = lappend(edges, gql_reference_type(GQL_TYPED_EDGE, edge->labels, edge->property_record,
						endpoint_descriptor(&edge->source, nodes),
						endpoint_descriptor(&edge->target, nodes), !edge->undirected));
	}
	if (graph)
		return gql_graph_type(list_concat(nodes, edges));
	if (nodes != NIL)
		result = linitial(nodes);
	else if (edges != NIL)
		result = linitial(edges);
	else
		elog(ERROR, "missing element type in standalone GQL constraint");
	result->constraint_sql = pnstrdup(start, parser->start - start);
	return result;
}

GqlValueType *
gql_parse_element_constraint(const char *source)
{
	GqlParser	parser = {.request_syntax = true};
	GqlValueType *type;

	set_parser_source(&parser, source);
	next_token(&parser);
	type = parse_object_constraint(&parser, false);
	if (parser.token != TOKEN_END)
		parse_error(&parser, ERRCODE_SYNTAX_ERROR, "unexpected text after element type");
	return type;
}

static bool
starts_catalog_name(const GqlParser *parser)
{
	if (parser->token == TOKEN_DOUBLE_PERIOD)
		return true;
	if (parser->token == '.')
	{
		GqlParser	lookahead = *parser;

		next_token(&lookahead);
		return lookahead.token == '/';
	}
	return name_token(parser) || parser->token == '/';
}

static bool
parse_root_catalog_parent(GqlParser *parser)
{
	/* §17.1: every parent step already leaves the single root schema. */
	if (parser->token == TOKEN_DOUBLE_PERIOD)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL directory path climbs above the catalog root");
	if (parser->token != '/')
	{
		GqlParser	lookahead = *parser;

		if (parser->token != '.' && !keyword(parser, "CURRENT_SCHEMA") &&
			!keyword(parser, "HOME_SCHEMA"))
			return false;
		next_token(&lookahead);
		if (lookahead.token != '/')
			return false;
		*parser = lookahead;
	}
	next_token(parser);
	return true;
}

static const char *
parse_catalog_component(GqlParser *parser)
{
	if (name_token(parser) && strlen(parser->text) >= NAMEDATALEN)
		parse_error(parser, ERRCODE_NAME_TOO_LONG,
					psprintf("PostgreSQL-backed GQL catalog name exceeds %d bytes", NAMEDATALEN - 1));
	return identifier(parser);
}

static const char *
parse_graph_name(GqlParser *parser, bool type_may_follow)
{
	const char *name;

	parse_root_catalog_parent(parser);
	name = identifier(parser);
	if (parser->token == '/' || parser->token == '.')
	{
		if (parser->request_syntax)
		{
			GqlParser	next = *parser;
			bool		type_suffix = false;

			/* A standalone /Type or ./Type may be an unmarked graph type. */
			if (type_may_follow && parse_root_catalog_parent(&next) && name_token(&next) &&
				(next.token != TOKEN_IDENTIFIER || !reserved_identifier(next.text)))
			{
				next_token(&next);
				type_suffix = next.token == TOKEN_END || next.token == ';' ||
					keyword(&next, "AS") || keyword(&next, "CREATE") || keyword(&next, "DROP");
				if (!type_suffix && parse_session_close(&next) != NULL)
				{
					if (next.token == ';')
						next_token(&next);
					type_suffix = next.token == TOKEN_END;
				}
			}
			if (!type_suffix)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL graph parent must identify the catalog root schema");
		}
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL graph names support only the catalog root; use TYPED before a slash- or dot-prefixed type");
	}
	return name;
}

static void
parse_graph_type_name(GqlParser *parser, GqlGraphTypeName *type)
{
	bool		root = parse_root_catalog_parent(parser);
	const char *name = parse_catalog_component(parser);

	if (!root && parser->token == '.')
	{
		flag_feature(parser, "PGGQL_SQL_TYPE_SCHEMA", parser->start);
		next_token(parser);
		type->schema = name;
		type->name = parse_catalog_component(parser);
	}
	else
	{
		type->schema = GQL_ROOT_TYPE_SCHEMA;
		type->name = name;
	}
}

static bool
parse_ddl_condition(GqlParser *parser, bool create)
{
	GqlParser	lookahead = *parser;

	if (!keyword(&lookahead, "IF"))
		return false;
	next_token(&lookahead);
	if (create)
	{
		if (!keyword(&lookahead, "NOT"))
			return false;
		next_token(&lookahead);
	}
	if (!keyword(&lookahead, "EXISTS"))
		return false;
	next_token(&lookahead);
	*parser = lookahead;
	return true;
}

/* Only the flagger can consume an unbound graph parameter here. DDL
 * has no parameter channel. Never turn it into a catalog identifier. */
static const char *
parse_ddl_graph_operand(GqlParser *parser, bool type_may_follow, bool source)
{
	if (keyword(parser, "GRAPH"))
	{
		GqlParser	lookahead = *parser;

		/* §12.4–5: a catalog target is a name, not a graph expression.
		 * GRAPH may introduce a source. Preserve parameter diagnostics
		 * even for the unsupported GRAPH $parameter target syntax. */
		next_token(&lookahead);
		if (lookahead.token == TOKEN_PARAMETER ||
			(source && starts_object_value_name(&lookahead, true)))
		{
			flag_feature(parser, "GE01", parser->start);
			*parser = lookahead;
		}
	}
	if (parser->token == TOKEN_PARAMETER)
	{
		const char *name = parser->text;

		if (parser->flags == NULL)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"graph parameters are not supported in catalog statements");
		flag_feature(parser, "GE04", parser->start);
		if (parser->start[1] == '$')
			flag_feature(parser, "GE08", parser->start);
		next_token(parser);
		return name;
	}
	return parse_graph_name(parser, type_may_follow);
}

static const char *
parse_like_graph(GqlParser *parser)
{
	GqlParser	lookahead = *parser;

	if (!keyword(&lookahead, "LIKE"))
		return NULL;
	next_token(&lookahead);
	if (!starts_catalog_name(&lookahead) && lookahead.token != TOKEN_PARAMETER &&
		!keyword(&lookahead, "GRAPH"))
		return NULL;
	*parser = lookahead;
	return parse_ddl_graph_operand(parser, false, true);
}

static void
parse_create_graph_type(GqlParser *parser, GqlGraphDdl *ddl)
{
	ddl->like_graph = parse_like_graph(parser);
	if (ddl->like_graph != NULL)
		return;
	if (keyword(parser, "AS"))
		next_token(parser);
	if (keyword(parser, "COPY"))
	{
		next_token(parser);
		expect_keyword(parser, "OF");
		parse_graph_type_name(parser, &ddl->copy_from);
	}
	else
		parse_inline_graph_type(parser, ddl);
}

static bool
starts_inline_graph_type(GqlParser *parser)
{
	GqlParser	lookahead = *parser;

	/* GRAPH and PROPERTY can also begin a named type reference. */
	if (keyword(&lookahead, "PROPERTY"))
	{
		next_token(&lookahead);
		if (!keyword(&lookahead, "GRAPH"))
			return false;
	}
	if (keyword(&lookahead, "GRAPH"))
		next_token(&lookahead);
	if (lookahead.token != '{')
		return false;
	*parser = lookahead;
	return true;
}

static void
parse_create_graph(GqlParser *parser, GqlGraphDdl *ddl)
{
	/*
	 * Parse a CREATE [OR REPLACE] PROPERTY GRAPH or CREATE GRAPH statement,
	 * including IF NOT EXISTS, open or closed graph type specifications,
	 * LIKE graph clauses, and optional AS COPY OF source graph clauses.
	 */
	const char *type_start;

	ddl->name = parse_ddl_graph_operand(parser, true, false);
	type_start = parser->start;
	ddl->like_graph = parse_like_graph(parser);
	if (ddl->like_graph != NULL)
	{
		flag_feature(parser, "GG04", type_start);
		flag_feature(parser, "GG02", type_start);
		ddl->kind = GQL_CREATE_GRAPH_LIKE;
	}
	else
	{
		if (parser->token == TOKEN_TYPED || keyword(parser, "TYPED"))
			next_token(parser);
		type_start = parser->start;
		if (parser->token == TOKEN_END || parser->token == ';' ||
			keyword(parser, "CREATE") || keyword(parser, "DROP"))
			parse_error(parser, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION,
						"CREATE GRAPH requires ANY or a GQL graph type");
		if (keyword(parser, "ANY"))
		{
			flag_feature(parser, "GG01", type_start);
			ddl->kind = GQL_CREATE_OPEN_GRAPH;
			next_token(parser);
			if (keyword(parser, "PROPERTY"))
			{
				next_token(parser);
				expect_keyword(parser, "GRAPH");
			}
			else if (keyword(parser, "GRAPH"))
				next_token(parser);
		}
		else if (starts_inline_graph_type(parser))
		{
			flag_feature(parser, "GG02", type_start);
			flag_feature(parser, "GG03", type_start);
			ddl->kind = GQL_CREATE_CLOSED_GRAPH;
			parse_inline_graph_type(parser, ddl);
		}
		else if (starts_catalog_name(parser))
		{
			flag_feature(parser, "GG02", type_start);
			ddl->kind = GQL_CREATE_GRAPH_OF_TYPE;
			parse_graph_type_name(parser, &ddl->type);
		}
		else
			parse_error(parser, parser->request_syntax && parser->token != TOKEN_IDENTIFIER ?
						ERRCODE_SYNTAX_ERROR : ERRCODE_FEATURE_NOT_SUPPORTED,
						"CREATE GRAPH requires ANY or a GQL graph type");
	}
	if (!parser->request_syntax && keyword(parser, "AS"))
	{
		const char *copy_start = parser->start;

		next_token(parser);
		expect_keyword(parser, "COPY");
		expect_keyword(parser, "OF");
		flag_feature(parser, "GG05", copy_start);
		if (keyword(parser, "EXTERNAL"))
		{
			flag_feature(parser, "GH01", parser->start);
			if (parser->flags == NULL)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "external graph sources are not implemented");
			next_token(parser);
			if (parser->token == TOKEN_STRING)
			{
				ddl->copy_of_graph = pstrdup(parser->text);
				next_token(parser);
			}
			else
				ddl->copy_of_graph = parse_graph_name(parser, false);
		}
		else
			ddl->copy_of_graph = parse_ddl_graph_operand(parser, false, true);
	}
}

static GqlGraphDdl *
parse_graph_ddl(GqlParser *parser)
{
	GqlGraphDdl *ddl = palloc0(sizeof(GqlGraphDdl));
	bool		create;
	bool		graph_type;
	const char *start = parser->start;
	const char *condition;

	create = keyword(parser, "CREATE");
	if (!create && !keyword(parser, "DROP"))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"gql.execute_ddl supports creating and dropping graphs and graph types");
	next_token(parser);
	if (create && keyword(parser, "OR"))
	{
		next_token(parser);
		expect_keyword(parser, "REPLACE");
		ddl->replace = true;
	}
	if (!parser->request_syntax && keyword(parser, "SCHEMA"))
	{
		next_token(parser);
		flag_feature(parser, "GC01", start);
		condition = parser->start;
		ddl->conditional = parse_ddl_condition(parser, create);
		if (ddl->conditional)
			flag_feature(parser, "GC02", condition);
		if (ddl->replace && ddl->conditional)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL OR REPLACE cannot be combined with IF NOT EXISTS");
		if (parser->token == '/')
		{
			while (parser->token == '/')
			{
				next_token(parser);
				ddl->name = parse_catalog_component(parser);
			}
		}
		else
			ddl->name = parse_graph_name(parser, false);
		ddl->kind = create ? GQL_CREATE_SCHEMA : GQL_DROP_SCHEMA;
		return ddl;
	}
	if (keyword(parser, "PROPERTY"))
		next_token(parser);
	expect_keyword(parser, "GRAPH");
	graph_type = keyword(parser, "TYPE");
	if (graph_type)
		next_token(parser);
	flag_feature(parser, graph_type ? "GG02" : "GC04", start);
	condition = parser->start;
	ddl->conditional = parse_ddl_condition(parser, create);
	if (ddl->conditional)
		flag_feature(parser, graph_type ? "GC03" : "GC05", condition);
	if (ddl->replace && ddl->conditional)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "GQL OR REPLACE cannot be combined with IF NOT EXISTS");
	if (graph_type)
	{
		parse_graph_type_name(parser, &ddl->type);
		ddl->kind = create ? GQL_CREATE_GRAPH_TYPE : GQL_DROP_GRAPH_TYPE;
		if (create)
			parse_create_graph_type(parser, ddl);
	}
	else if (!create)
	{
		ddl->name = parse_ddl_graph_operand(parser, false, false);
		ddl->kind = GQL_DROP_GRAPH;
	}
	else
		parse_create_graph(parser, ddl);
	return ddl;
}

static bool
starts_unsupported_catalog_suffix(GqlParser *parser, GqlGraphDdlKind kind)
{
	if (keyword(parser, "AS") &&
		(kind == GQL_CREATE_OPEN_GRAPH || kind == GQL_CREATE_CLOSED_GRAPH ||
		 kind == GQL_CREATE_GRAPH_OF_TYPE || kind == GQL_CREATE_GRAPH_LIKE))
	{
		GqlParser	source = *parser;

		next_token(&source);
		expect_keyword(&source, "COPY");
		expect_keyword(&source, "OF");
		if (source.token == TOKEN_END || source.token == ';' ||
			source.token == ')' || source.token == ']' || source.token == '}' ||
			keyword(&source, "CREATE") || keyword(&source, "DROP") ||
			starts_session_command(&source))
			parse_error(&source, ERRCODE_SYNTAX_ERROR, "expected a GQL graph expression after AS COPY OF");
		return true;
	}
	if (keyword(parser, "OPTIONAL"))
	{
		GqlParser	call = *parser;

		next_token(&call);
		return keyword(&call, "CALL");
	}
	return keyword(parser, "CALL") || starts_unsupported_program_suffix(parser, true);
}

static List *
parse_graph_ddls(const char *source, bool sequence, List **flags, bool request_syntax,
				 const char **session_close)
{
	GqlParser	parser = {.flags = flags, .request_syntax = request_syntax};
	List	   *statements = NIL;
	const char *start = source;

	set_parser_source(&parser, source);
	next_token(&parser);
	for (;;)
	{
		GqlGraphDdl *ddl = parse_graph_ddl(&parser);
		const char *close;
		bool		terminated;

		statements = lappend(statements, ddl);
		if (sequence && (keyword(&parser, "CREATE") || keyword(&parser, "DROP")))
		{
			ddl->source = pnstrdup(start, parser.start - start);
			start = parser.start;
			continue;
		}
		if (flags != NULL && sequence && keyword(&parser, "NEXT"))
		{
			flag_feature(&parser, "GQ20", parser.start);
			next_token(&parser);
			if (keyword(&parser, "YIELD"))
			{
				GqlQuery   *dummy = new_query();

				apply_yield_clause(&parser, dummy);
			}
			if (starts_graph_ddl(&parser))
				continue;
			if (starts_linear_query(&parser) || starts_primitive_data_modifying_statement(&parser))
			{
				GqlQuery   *rhs = new_query();

				flag_feature(&parser, "GP18", parser.start);
				rhs->source = source;
				enter_query_scope(&parser, rhs);
				parse_ambient_query(&parser, rhs, false);
			}
		}
		if (flags != NULL && sequence &&
			(keyword(&parser, "COMMIT") || keyword(&parser, "ROLLBACK")))
		{
			flag_feature(&parser, "GT01", parser.start);
			next_token(&parser);
		}
		close = sequence ? parse_session_close(&parser) : NULL;
		if (session_close != NULL)
			*session_close = close;
		terminated = close != NULL || parser.token == ';';
		if (parser.token == ';')
		{
			flag_feature(&parser, "PGGQL_TRAILING_SEMICOLON", parser.start);
			next_token(&parser);
		}
		if (parser.token != TOKEN_END)
		{
			if (close != NULL ||
				(request_syntax && (terminated || !starts_unsupported_catalog_suffix(&parser, ddl->kind))))
				parse_error(&parser, ERRCODE_SYNTAX_ERROR, "unexpected token after GQL catalog modification");
			parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						sequence ? "expected the end of GQL catalog modification or another CREATE or DROP" :
						"expected a single stored GQL type declaration");
		}
		inspect_pending_aggregates(&parser);
		ddl->source = close != NULL ? pnstrdup(start, close - start) : start;
		if (parser.source_positions != NULL)
			pfree(parser.source_positions);
		return statements;
	}
}

GqlGraphDdl *
gql_parse_graph_ddl(const char *source)
{
	return linitial(parse_graph_ddls(source, false, NULL, false, NULL));
}

List *
gql_parse_graph_ddl_sequence(const char *source)
{
	return parse_graph_ddls(source, true, NULL, false, NULL);
}

PG_FUNCTION_INFO_V1(pg_gql_test_catalog_syntax);

Datum
pg_gql_test_catalog_syntax(PG_FUNCTION_ARGS)
{
	List	   *statements = parse_graph_ddls(text_to_cstring(PG_GETARG_TEXT_PP(0)),
											 true, NULL, true, NULL);
	ListCell   *cell;
	StringInfoData shape;

	initStringInfo(&shape);
	foreach(cell, statements)
	{
		const GqlGraphDdl *ddl = lfirst(cell);

		if (ddl->kind != GQL_CREATE_OPEN_GRAPH && ddl->kind != GQL_DROP_GRAPH)
			elog(ERROR, "unexpected statement in bounded GQL catalog syntax test");
		appendStringInfo(&shape, "%s%s[%s,%d,%d]", shape.len ? " " : "",
						 ddl->kind == GQL_CREATE_OPEN_GRAPH ? "CREATE" : "DROP",
						 ddl->name, ddl->conditional, ddl->replace);
	}
	PG_RETURN_TEXT_P(cstring_to_text_with_len(shape.data, shape.len));
}

static void
check_optional_catalog_size(const List *statements, Size size)
{
	/* Keep the existing budget for definitions that may be persisted and replayed. */
	if (size > GQL_DDL_MAX_BYTES && !gql_is_open_graph_ddl_sequence(statements))
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL catalog modification exceeds %d bytes", GQL_DDL_MAX_BYTES)));
}

bool
gql_request_starts_graph_ddl(const char *source)
{
	GqlParser	parser = {.source = source, .cursor = source, .request_syntax = true};

	next_token(&parser);
	return starts_graph_ddl(&parser);
}

GqlCatalogRequest
gql_parse_catalog_request(const char *source, const GqlRootInput *root)
{
	GqlCatalogRequest request = {0};
	List	   *statements = parse_graph_ddls(source, true, NULL, true, &request.session_close);

	check_optional_catalog_size(statements, strlen(source));

	/* §6 SR 9–10. The catalog program starts with a material unit record
	 * and a material binding table of that same row type. */
	request.statement.input = root->types;
	gql_catalog_statement(&request.statement, gql_value_type(GQL_TYPED_NULL, false));
	return request;
}

/* The explicit context describes the initial ambient graph. USE
 * switches clear it for their own body while parsing. Session and
 * procedure transitions can change the context for the whole request.
 * §9.2. NEXT passes the preceding result to a new query. It does
 * not invalidate sites already identified by flag_has_initial_graph.
 * OFFSET and LIMIT neither switch graphs nor change operand types. */
static bool
resolve_open_graph_flags(List **flags, Datum graph_name, bool *typed_properties)
{
	ListCell   *cell;
	Bitmapset  *ga04 = NULL;
	bool		required = false;
	bool		open_properties;
	GqlGraphRef graph;

	foreach(cell, *flags)
	{
		const GqlFeatureFlag *flag = lfirst(cell);

		if (strcmp(flag->id, "GP16") == 0 ||
			strcmp(flag->id, "GP18") == 0 || strcmp(flag->id, "GP05") == 0 ||
			strcmp(flag->id, "GQ08") == 0 || strcmp(flag->id, "GQ09") == 0 ||
			strcmp(flag->id, "GQ21") == 0 ||
			strncmp(flag->id, "GS", 2) == 0 ||
			strcmp(flag->id, "GT01") == 0 || strcmp(flag->id, "GT02") == 0)
			return false;
		required |= flag->requires_open_graph;
	}
	if (!required)
		return false;
	/* Preserve every syntactic diagnostic in place. A conditional
	 * GA04 is redundant if any syntactic GA04 has the same position,
	 * even if the parser encountered it later. */
	foreach(cell, *flags)
	{
		const GqlFeatureFlag *flag = lfirst(cell);

		if (!flag->requires_open_graph && strcmp(flag->id, "GA04") == 0)
			ga04 = bms_add_member(ga04, flag->position);
	}
	required = false;
	foreach(cell, *flags)
	{
		const GqlFeatureFlag *flag = lfirst(cell);

		if (!flag->requires_open_graph)
			continue;
		/* Choice flags are emitted once per written site. A simple
		 * WHEN comparison can have GA04 at the very same position. */
		if (strcmp(flag->id, "GA04") != 0)
			required = true;
		else if (bms_is_member(flag->position, ga04))
			*flags = foreach_delete_current(*flags, cell);
		else
		{
			ga04 = bms_add_member(ga04, flag->position);
			required = true;
		}
	}
	bms_free(ga04);
	if (!required)
		return false;
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL flag metadata");
	graph = gql_validate_query_graph(gql_query_graph_name(graph_name), false, InvalidOid);
	open_properties = gql_graph_has_open_property_type(&graph);
	*typed_properties = graph.typed_properties;
	if (SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not finish SPI for GQL flag metadata");
	return open_properties;
}

Datum
pg_gql_flag(PG_FUNCTION_ARGS)
{
	Size		size;
	GqlParser	parser = {0};
	List	   *flags = NIL;
	ListCell   *cell;
	bool		context = PG_NARGS() == 2 && !PG_ARGISNULL(1);
	bool		open_properties = false;
	bool		typed_properties = false;
	ReturnSetInfo *rsinfo = (ReturnSetInfo *) fcinfo->resultinfo;

	if (PG_ARGISNULL(0))
	{
		InitMaterializedSRF(fcinfo, MAT_SRF_USE_EXPECTED_DESC);
		PG_RETURN_NULL();
	}
	size = toast_raw_datum_size(PG_GETARG_DATUM(0)) - VARHDRSZ;
	if (size > GQL_QUERY_MAX_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL query exceeds %d bytes", GQL_QUERY_MAX_BYTES)));
	parser.source = parser.cursor = text_to_cstring(PG_GETARG_TEXT_PP(0));
	next_token(&parser);
	if (starts_graph_ddl(&parser))
		check_optional_catalog_size(parse_graph_ddls(parser.source, true, &flags, false, NULL), size);
	else
	{
		parse_query(parser.source, &flags, NULL, NULL, NULL, context);
		if (context)
			open_properties = resolve_open_graph_flags(&flags, PG_GETARG_DATUM(1), &typed_properties);
	}

	InitMaterializedSRF(fcinfo, MAT_SRF_USE_EXPECTED_DESC);
	foreach(cell, flags)
	{
		const GqlFeatureFlag *flag = lfirst(cell);
		const char *id = flag->id;
		Datum		values[2];
		bool		nulls[] = {false, false};

		if ((flag->requires_open_graph && !open_properties) ||
			(flag->requires_typed_properties && !typed_properties))
			continue;
		/* Keep aliases for parser comparisons and duplicate elimination.
		 * Only the final presentation depends on the session setting. */
		if (gql_flag_vendor_ids && strncmp(id, "PGGQL_", 6) == 0)
		{
			Size		i;

			for (i = 0; i < lengthof(gql_vendor_features); i++)
				if (strcmp(id, gql_vendor_features[i].alias) == 0)
					break;
			if (i == lengthof(gql_vendor_features))
				elog(ERROR, "missing vendor feature ID for %s", id);
			id = gql_vendor_features[i].id;
		}
		values[0] = CStringGetTextDatum(id);
		values[1] = Int32GetDatum(flag->position);
		tuplestore_putvalues(rsinfo->setResult, rsinfo->setDesc, values, nulls);
	}
	PG_RETURN_NULL();
}
