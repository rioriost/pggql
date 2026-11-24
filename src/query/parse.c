/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/hsearch.h"
#include "utils/numeric.h"

#include "query.h"

enum
{
	TOKEN_END = 256,
	TOKEN_IDENTIFIER,
	TOKEN_DELIMITED_IDENTIFIER,
	TOKEN_STRING,
	TOKEN_NUMBER,
	TOKEN_EXTENDED_INTEGER,
	TOKEN_PARAMETER,
	TOKEN_RIGHT_ARROW,
	TOKEN_LEFT_ARROW,
	TOKEN_NOT_EQUAL,
	TOKEN_LESS_EQUAL,
	TOKEN_GREATER_EQUAL,
	TOKEN_IMPLIES,
	TOKEN_TYPED,
	TOKEN_CONCAT
};

typedef struct GqlParser
{
	const char *source;
	const char *cursor;
	const char *start;
	const char *for_member;
	char	   *for_group;
	int			token;
	char	   *text;
	int			nfilters;
	int			nlabel_terms;
	int			nshared_nodes;
	int			nwrite_terms;
	int			nresult_terms;
	bool		fabric_compatibility;
	bool		used_for_member;
	bool		write_uses_match;
} GqlParser;

static void
parse_error(GqlParser *parser, int code, const char *message)
{
	ereport(ERROR,
			(errcode(code),
			 errmsg("%s", message),
			 internalerrquery(parser->source),
			 internalerrposition(pg_mbstrlen_with_len(parser->source,
													 parser->start - parser->source) + 1)));
}

static bool
identifier_start(char c)
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

static bool
digit(char c)
{
	return c >= '0' && c <= '9';
}

bool
gql_is_bare_identifier(const char *name, int len)
{
	if (len < 1 || len >= NAMEDATALEN || !identifier_start(name[0]))
		return false;
	for (int i = 1; i < len; i++)
		if (!identifier_start(name[i]) && !digit(name[i]))
			return false;
	return true;
}

static int
integer_digit(char c)
{
	if (digit(c))
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return 16;
}

static int
integer_base(const char *text)
{
	if (text[0] == '0')
	{
		switch (text[1])
		{
			case 'x':
				return 16;
			case 'o':
				return 8;
			case 'b':
				return 2;
		}
	}
	return 10;
}

static void
lex_number(GqlParser *parser, const char *start)
{
	int			base = integer_base(start);
	bool		extended = base != 10 || (*start == '0' && digit(*parser->cursor));

	if (base != 10)
	{
		parser->cursor = start + 2;
		if (*parser->cursor == '_')
			parser->cursor++;
		if (integer_digit(*parser->cursor) >= base)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected digits after GQL integer base prefix");
		parser->cursor++;
	}
	while (integer_digit(*parser->cursor) < base || *parser->cursor == '_')
	{
		if (*parser->cursor == '_')
		{
			extended = true;
			parser->cursor++;
			if (integer_digit(*parser->cursor) >= base)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a digit after GQL integer separator");
		}
		parser->cursor++;
	}
	if (base != 10 && (digit(*parser->cursor) || identifier_start(*parser->cursor)))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "invalid digit or suffix in GQL integer literal");
	if (!extended && *parser->cursor == '.')
	{
		parser->cursor++;
		if (!digit(*parser->cursor))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected digits after decimal point");
		while (digit(*parser->cursor))
			parser->cursor++;
	}
	if (!extended && (*parser->cursor == 'e' || *parser->cursor == 'E'))
	{
		parser->cursor++;
		if (*parser->cursor == '+' || *parser->cursor == '-')
			parser->cursor++;
		if (!digit(*parser->cursor))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected digits in numeric exponent");
		while (digit(*parser->cursor))
			parser->cursor++;
	}
	parser->text = pnstrdup(start, parser->cursor - start);
	parser->token = extended ? TOKEN_EXTENDED_INTEGER : TOKEN_NUMBER;
}

static void
lex_delimited_identifier(GqlParser *parser)
{
	char		name[NAMEDATALEN];
	int			len = 0;

	for (;;)
	{
		const char *start = parser->cursor;
		char		c = *start;
		int			width = 1;

		if (c == '\0' || c == '\n' || c == '\r')
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "unterminated GQL delimited identifier");
		parser->cursor++;
		if (c == '`')
		{
			if (*parser->cursor != '`')
				break;
			parser->cursor++;
		}
		else if (c == '\\')
		{
			switch (*parser->cursor++)
			{
				case '\\':
					break;
				case 'n':
					c = '\n';
					break;
				case 'r':
					c = '\r';
					break;
				default:
					parse_error(parser, ERRCODE_SYNTAX_ERROR,
								"unsupported escape in GQL delimited identifier");
			}
		}
		else
		{
			width = pg_mblen(start);
			parser->cursor = start + width;
		}
		if (len + width >= NAMEDATALEN)
			parse_error(parser, ERRCODE_NAME_TOO_LONG, "GQL identifier exceeds 63 bytes");
		if (width == 1)
			name[len] = c;
		else
			memcpy(name + len, start, width);
		len += width;
	}
	if (len == 0)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "empty GQL delimited identifier");
	parser->text = pnstrdup(name, len);
	parser->token = TOKEN_DELIMITED_IDENTIFIER;
}

static void
next_token(GqlParser *parser)
{
	const char *start;
	char		c;

	CHECK_FOR_INTERRUPTS();
	while (*parser->cursor == ' ' || *parser->cursor == '\t' ||
		   *parser->cursor == '\n' || *parser->cursor == '\r' ||
		   *parser->cursor == '\f')
		parser->cursor++;
	parser->start = start = parser->cursor;
	parser->text = NULL;
	c = *parser->cursor;
	if (c == '\0')
	{
		parser->token = TOKEN_END;
		return;
	}
	parser->cursor++;
	if (identifier_start(c) || c == '$')
	{
		if (c == '$')
		{
			start++;
			if (!identifier_start(*parser->cursor))
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a named GQL parameter");
		}
		while (identifier_start(*parser->cursor) || digit(*parser->cursor))
			parser->cursor++;
		if (parser->cursor - start >= NAMEDATALEN)
			parse_error(parser, ERRCODE_NAME_TOO_LONG, "GQL identifier exceeds 63 bytes");
		parser->text = pnstrdup(start, parser->cursor - start);
		parser->token = c == '$' ? TOKEN_PARAMETER : TOKEN_IDENTIFIER;
	}
	else if (c == '`')
		lex_delimited_identifier(parser);
	else if (digit(c))
		lex_number(parser, start);
	else if (c == '\'')
	{
		StringInfoData value;

		initStringInfo(&value);
		for (;;)
		{
			c = *parser->cursor++;
			if (c == '\0')
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "unterminated GQL string literal");
			if (c == '\'')
			{
				if (*parser->cursor != '\'')
					break;
				parser->cursor++;
			}
			appendStringInfoChar(&value, c);
		}
		parser->text = value.data;
		parser->token = TOKEN_STRING;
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
	else if (c == '|' && *parser->cursor == '|')
	{
		parser->cursor++;
		parser->token = TOKEN_CONCAT;
	}
	else if (strchr("()[]{}:.,=;-<>&|!%*+/", c) != NULL)
		parser->token = c;
	else
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"unsupported character or construct in the experimental GQL subset");
}

static bool
keyword(GqlParser *parser, const char *word)
{
	return parser->token == TOKEN_IDENTIFIER && pg_strcasecmp(parser->text, word) == 0;
}

static void
expect_token(GqlParser *parser, int token)
{
	if (parser->token != token)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "unexpected GQL token");
	next_token(parser);
}

static void
expect_keyword(GqlParser *parser, const char *word)
{
	if (!keyword(parser, word))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL clause keyword");
	next_token(parser);
}

static char *
identifier(GqlParser *parser)
{
	char	   *name = parser->text;

	expect_token(parser, TOKEN_IDENTIFIER);
	return name;
}

static bool
label_or_property_token(const GqlParser *parser)
{
	return parser->token == TOKEN_IDENTIFIER || parser->token == TOKEN_DELIMITED_IDENTIFIER;
}

static char *
label_or_property_name(GqlParser *parser)
{
	char	   *name = parser->text;

	if (parser->token != TOKEN_DELIMITED_IDENTIFIER)
		return identifier(parser);
	next_token(parser);
	return name;
}

static int
parse_label_name(GqlParser *parser, List **names)
{
	if (list_length(*names) == GQL_MAX_NODE_LABELS)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL label terms");
	*names = lappend(*names, label_or_property_name(parser));
	return list_length(*names);
}

static GqlLabelExpr *
make_label_expr(GqlLabelKind kind, GqlLabelExpr *left, GqlLabelExpr *right)
{
	GqlLabelExpr *expr = palloc0(sizeof(GqlLabelExpr));

	expr->kind = kind;
	expr->left = left;
	expr->right = right;
	return expr;
}

static GqlLabelExpr *parse_label_expr(GqlParser *parser, List **names, int depth);

static GqlLabelExpr *
parse_label_atom(GqlParser *parser, List **names, int depth)
{
	GqlLabelExpr *expr;

	if (depth > GQL_QUERY_MAX_FILTER_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL label expression nesting exceeds 32 levels");
	if (parser->token == '!')
	{
		next_token(parser);
		return make_label_expr(GQL_LABEL_NOT, parse_label_atom(parser, names, depth + 1), NULL);
	}
	if (parser->token == '(')
	{
		next_token(parser);
		expr = parse_label_expr(parser, names, depth + 1);
		expect_token(parser, ')');
		return expr;
	}
	if (parser->nlabel_terms++ == GQL_MAX_NODE_LABELS)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL label terms");
	if (parser->token == '%')
	{
		next_token(parser);
		return make_label_expr(GQL_LABEL_WILDCARD, NULL, NULL);
	}
	expr = make_label_expr(GQL_LABEL_NAME, NULL, NULL);
	expr->index = parse_label_name(parser, names);
	return expr;
}

static GqlLabelExpr *
parse_label_and(GqlParser *parser, List **names, int depth)
{
	GqlLabelExpr *expr = parse_label_atom(parser, names, depth);

	while (parser->token == '&')
	{
		next_token(parser);
		expr = make_label_expr(GQL_LABEL_AND, expr, parse_label_atom(parser, names, depth));
	}
	return expr;
}

static GqlLabelExpr *
parse_label_expr(GqlParser *parser, List **names, int depth)
{
	GqlLabelExpr *expr = parse_label_and(parser, names, depth);

	while (parser->token == '|')
	{
		next_token(parser);
		expr = make_label_expr(GQL_LABEL_OR, expr, parse_label_and(parser, names, depth));
	}
	return expr;
}

static bool
only_label_conjunction(const GqlLabelExpr *expr, bool node)
{
	return expr->kind == GQL_LABEL_NAME ||
		(node && expr->kind == GQL_LABEL_AND &&
		 only_label_conjunction(expr->left, node) && only_label_conjunction(expr->right, node));
}

static GqlLabelFilter
parse_label_filter(GqlParser *parser)
{
	GqlLabelFilter labels = {0};

	parser->nlabel_terms = 0;
	labels.expr = parse_label_expr(parser, &labels.names, 0);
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
		labels = parse_label_filter(parser);
		if (labels.expr != NULL && !only_label_conjunction(labels.expr, node))
			return labels;
		/* Preserve the single indexable containment test for a node conjunction. */
		labels.expr = NULL;
	}
	else
	{
		parse_label_name(parser, &labels.names);
		while (node && parser->token == '&')
		{
			next_token(parser);
			parse_label_name(parser, &labels.names);
		}
	}
	for (int i = 1; i < list_length(labels.names); i++)
		for (int j = 0; j < i; j++)
			if (strcmp(list_nth(labels.names, i), list_nth(labels.names, j)) == 0)
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT, "duplicate GQL node label");
	return labels;
}

static bool
starts_label_atom(const GqlParser *parser)
{
	return label_or_property_token(parser) || parser->token == '%' ||
		parser->token == '!' || parser->token == '(';
}

static bool
starts_element_where(GqlParser *parser)
{
	GqlParser	next = *parser;

	if (!keyword(parser, "WHERE"))
		return false;
	/* Preserve WHERE as a variable name before a label, a closing token or WHERE. */
	next_token(&next);
	if (keyword(&next, "IS"))
	{
		next_token(&next);
		if (!keyword(&next, "IS"))
			return !starts_label_atom(&next);
	}
	else
	{
		if (!keyword(&next, "WHERE"))
			return next.token == TOKEN_IDENTIFIER || next.token == '(';
		next_token(&next);
		if (next.token == '.' || next.token == ':')
			return true;
		if (!keyword(&next, "IS"))
			return false;
	}
	next_token(&next);
	return keyword(&next, "NOT") || keyword(&next, "NULL") || keyword(&next, "LABELED");
}

static char *
parse_element_name(GqlParser *parser, bool match)
{
	if (parser->token != TOKEN_IDENTIFIER || (match && starts_element_where(parser)))
		return NULL;
	if (match && keyword(parser, "IS"))
	{
		GqlParser	next = *parser;

		next_token(&next);
		/* IS can still name an element, including in (IS IS %). */
		if (keyword(&next, "IS"))
		{
			GqlParser	label = next;

			next_token(&label);
			if (starts_label_atom(&label) && !starts_element_where(&label))
				return identifier(parser);
		}
		if (starts_label_atom(&next) && !starts_element_where(&next))
			return NULL;
	}
	return identifier(parser);
}

static GqlNodePattern
node_prefix(GqlParser *parser, bool match)
{
	GqlNodePattern node = {0};

	expect_token(parser, '(');
	node.name = parse_element_name(parser, match);
	node.labels = parse_labels(parser, true, match);
	return node;
}

static GqlPredicate *parse_predicate(GqlParser *parser, int depth, bool clause_where);

static GqlNodePattern
node_pattern(GqlParser *parser)
{
	GqlNodePattern node = node_prefix(parser, true);

	if (keyword(parser, "WHERE"))
	{
		next_token(parser);
		node.predicate = parse_predicate(parser, 0, false);
	}
	expect_token(parser, ')');
	return node;
}

static bool
starts_edge(GqlParser *parser)
{
	return parser->token == '-' || parser->token == TOKEN_LEFT_ARROW;
}

static GqlEdgePattern
edge_prefix(GqlParser *parser, bool match)
{
	GqlEdgePattern edge = {.direction = parser->token == TOKEN_LEFT_ARROW ?
		GQL_EDGE_INCOMING : GQL_EDGE_OUTGOING};

	next_token(parser);
	expect_token(parser, '[');
	edge.name = parse_element_name(parser, match);
	edge.labels = parse_labels(parser, false, match);
	return edge;
}

static void
edge_suffix(GqlParser *parser, GqlEdgePattern *edge)
{
	expect_token(parser, ']');
	if (edge->direction == GQL_EDGE_OUTGOING && parser->token == '-')
		edge->direction = GQL_EDGE_EITHER;
	expect_token(parser, edge->direction == GQL_EDGE_OUTGOING ? TOKEN_RIGHT_ARROW : '-');
}

static GqlExpr *
expression(GqlParser *parser)
{
	GqlExpr    *expr = palloc0(sizeof(GqlExpr));
	char	   *name;

	expr->position = pg_mbstrlen_with_len(parser->source, parser->start - parser->source) + 1;
	name = identifier(parser);
	if (parser->token == '(' && pg_strcasecmp(name, "CAST") == 0)
	{
		next_token(parser);
		expr->kind = GQL_EXPR_PROPERTY;
		expr->variable = identifier(parser);
		expect_token(parser, '.');
		expr->property = label_or_property_name(parser);
		expect_keyword(parser, "AS");
		expr->type = gql_property_type(identifier(parser));
		if (!OidIsValid(expr->type))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL property CAST supports BOOLEAN, INTEGER, BIGINT, DECIMAL and STRING");
		expect_token(parser, ')');
	}
	else if (parser->token == '(')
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
		else
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "unsupported GQL function");
		next_token(parser);
		expr->variable = identifier(parser);
		expect_token(parser, ')');
	}
	else if (parser->token == '.')
	{
		next_token(parser);
		expr->kind = GQL_EXPR_PROPERTY;
		expr->variable = name;
		expr->property = label_or_property_name(parser);
	}
	else
	{
		expr->kind = GQL_EXPR_VARIABLE;
		expr->variable = name;
	}
	if (parser->for_member != NULL && strcmp(expr->variable, parser->for_member) == 0)
	{
		expr->variable = parser->for_group;
		expr->for_member = true;
		parser->used_for_member = true;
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

static GqlValue
value(GqlParser *parser)
{
	GqlValue	result = {0};
	JsonbValue	scalar;
	bool		negative = parser->token == '-';

	if (negative)
		next_token(parser);
	if (parser->token == TOKEN_NUMBER)
	{
		char	   *number = negative ? psprintf("-%s", parser->text) : parser->text;

		result.literal = DatumGetJsonbP(DirectFunctionCall1(jsonb_in, CStringGetDatum(number)));
	}
	else if (parser->token == TOKEN_EXTENDED_INTEGER)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "extended GQL integer literals are supported only in counts");
	else if (negative)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a numeric GQL literal after minus");
	else if (parser->token == TOKEN_PARAMETER)
		result.parameter = parser->text;
	else if (parser->token == TOKEN_STRING)
	{
		scalar.type = jbvString;
		scalar.val.string.val = parser->text;
		scalar.val.string.len = strlen(parser->text);
		result.literal = JsonbValueToJsonb(&scalar);
	}
	else if (keyword(parser, "TRUE") || keyword(parser, "FALSE"))
	{
		scalar.type = jbvBool;
		scalar.val.boolean = keyword(parser, "TRUE");
		result.literal = JsonbValueToJsonb(&scalar);
	}
	else if (!keyword(parser, "NULL"))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"expected a GQL scalar literal or named parameter");
	next_token(parser);
	return result;
}

static bool
identifier_followed_by(const GqlParser *parser, char next)
{
	return parser->token == TOKEN_IDENTIFIER &&
		parser->cursor[strspn(parser->cursor, " \t\n\r\f")] == next;
}

static bool
parse_labeled_suffix(GqlParser *parser, GqlExpr *expr)
{
	bool		negated = false;

	if (parser->token == ':')
		next_token(parser);
	else if (keyword(parser, "IS"))
	{
		GqlParser	next = *parser;

		next_token(&next);
		negated = keyword(&next, "NOT");
		if (negated)
			next_token(&next);
		if (!keyword(&next, "LABELED"))
			return false;
		*parser = next;
		next_token(parser);
	}
	else
		return false;
	if (expr->kind != GQL_EXPR_VARIABLE)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "a GQL labeled predicate requires an element variable");
	expr->kind = GQL_EXPR_LABELED;
	expr->label_negated = negated;
	expr->label_filter = palloc(sizeof(GqlLabelFilter));
	*expr->label_filter = parse_label_filter(parser);
	return true;
}

static GqlExpr *
value_expression(GqlParser *parser)
{
	GqlExpr    *expr = expression(parser);

	parse_labeled_suffix(parser, expr);
	return expr;
}

static GqlExpr *parse_where_value(GqlParser *parser, GqlValue *literal);

static bool
comparison_token(int token)
{
	return token == '=' || token == TOKEN_NOT_EQUAL || token == '<' ||
		token == TOKEN_LESS_EQUAL || token == '>' || token == TOKEN_GREATER_EQUAL;
}

static bool
parenthesized_where_value(const GqlParser *parser)
{
	GqlParser	next = *parser;
	int			depth = 1;

	/* A comparison outside the parentheses makes the contents a value operand. */
	do
	{
		next_token(&next);
		if (next.text != NULL)
			pfree(next.text);
		if (next.token == '(')
			depth++;
		else if (next.token == ')')
			depth--;
		if (next.token == TOKEN_END || depth > GQL_QUERY_MAX_SCALAR_NESTING)
			return false;
	} while (depth != 0);
	next_token(&next);
	return comparison_token(next.token) || keyword(&next, "IS") ||
		next.token == '+' || next.token == '-' || next.token == '*' ||
		next.token == '/' || next.token == TOKEN_CONCAT;
}

static GqlExpr *
parse_inline_value(GqlParser *parser)
{
	GqlExpr    *expr = expression(parser);

	if (parser->fabric_compatibility && expr->kind == GQL_EXPR_PROPERTY &&
		!OidIsValid(expr->type) && (parser->token == '+' || parser->token == '-'))
	{
		GqlInlineOffset *offset = palloc0(sizeof(GqlInlineOffset));

		if (++parser->nwrite_terms > GQL_QUERY_MAX_WRITE_TERMS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL scalar expression terms");
		offset->subtract = parser->token == '-';
		next_token(parser);
		if (parser->token != TOKEN_NUMBER && parser->token != TOKEN_EXTENDED_INTEGER &&
			parser->token != TOKEN_PARAMETER && parser->token != '-')
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"a Fabric-compatible inline property offset requires a number or parameter");
		offset->value = value(parser);
		expr->inline_offset = offset;
	}
	return expr;
}

static GqlPredicate *
parse_predicate_atom(GqlParser *parser, int depth, bool clause_where)
{
	bool		property_access = identifier_followed_by(parser, '.');
	GqlPredicate *predicate;
	GqlTest    *test;

	if (depth > GQL_QUERY_MAX_FILTER_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL WHERE nesting exceeds 32 levels");
	/* In a property expression, NOT can still be the variable name. */
	if (keyword(parser, "NOT") && !property_access)
	{
		next_token(parser);
		return gql_combine_predicates(GQL_PREDICATE_NOT,
									 parse_predicate_atom(parser, depth + 1, clause_where), NULL);
	}
	if (parser->token == '(' && !(clause_where && parenthesized_where_value(parser)))
	{
		next_token(parser);
		predicate = parse_predicate(parser, depth + 1, clause_where);
		expect_token(parser, ')');
		return predicate;
	}
	if ((parser->token != TOKEN_IDENTIFIER &&
		 !(clause_where && (parser->token == '(' || parser->token == '+' || parser->token == '-' ||
							parser->token == TOKEN_NUMBER || parser->token == TOKEN_STRING ||
							parser->token == TOKEN_PARAMETER))) ||
		(keyword(parser, "RETURN") && !property_access))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL predicate");
	if (parser->nfilters++ == GQL_QUERY_MAX_FILTERS)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL filters");

	predicate = palloc0(sizeof(GqlPredicate));
	predicate->kind = GQL_PREDICATE_TEST;
	test = &predicate->data.test;
	test->left = clause_where ? parse_where_value(parser, NULL) : parse_inline_value(parser);
	if ((!clause_where && parse_labeled_suffix(parser, test->left)) ||
		(test->left->kind == GQL_EXPR_LABELED && !comparison_token(parser->token) && !keyword(parser, "IS")))
		test->comparison = GQL_COMPARE_BOOLEAN;
	else if (keyword(parser, "IS"))
	{
		bool		negated;

		next_token(parser);
		negated = keyword(parser, "NOT");
		if (negated)
			next_token(parser);
		test->comparison = negated ? GQL_COMPARE_IS_NOT_NULL : GQL_COMPARE_IS_NULL;
		expect_keyword(parser, "NULL");
	}
	else
	{
		test->comparison = comparison(parser);
		if (clause_where)
		{
			test->right_expr = parse_where_value(parser, &test->right);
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
		else if (identifier_followed_by(parser, '.') || identifier_followed_by(parser, '(') ||
			(parser->token == TOKEN_IDENTIFIER &&
			 !keyword(parser, "TRUE") && !keyword(parser, "FALSE") && !keyword(parser, "NULL")))
			test->right_expr = parse_inline_value(parser);
		else
			test->right = value(parser);
	}
	if (!clause_where && parser->fabric_compatibility)
		test->inline_numeric = test->left->inline_offset != NULL ||
			(test->right_expr != NULL && test->right_expr->inline_offset != NULL) ||
			(test->comparison >= GQL_COMPARE_LT && test->comparison <= GQL_COMPARE_GE &&
			 test->left->kind == GQL_EXPR_PROPERTY && !OidIsValid(test->left->type));
	return predicate;
}

static GqlPredicate *
parse_predicate_and(GqlParser *parser, int depth, bool clause_where)
{
	GqlPredicate *predicate = parse_predicate_atom(parser, depth, clause_where);

	while (keyword(parser, "AND"))
	{
		next_token(parser);
		predicate = gql_combine_predicates(GQL_PREDICATE_AND, predicate,
										 parse_predicate_atom(parser, depth, clause_where));
	}
	return predicate;
}

static GqlPredicate *
parse_predicate(GqlParser *parser, int depth, bool clause_where)
{
	GqlPredicate *predicate = parse_predicate_and(parser, depth, clause_where);

	while (keyword(parser, "OR"))
	{
		next_token(parser);
		predicate = gql_combine_predicates(GQL_PREDICATE_OR, predicate,
										 parse_predicate_and(parser, depth, clause_where));
	}
	return predicate;
}

static bool
numeric_token(const GqlParser *parser)
{
	return parser->token == TOKEN_NUMBER || parser->token == TOKEN_EXTENDED_INTEGER;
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
			parse_error(parser, overflow_code, overflow_message);
		value = value * base + d;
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

static bool
starts_quantifier(const GqlParser *parser)
{
	return parser->token == '{' || parser->token == '*' || parser->token == '+';
}

static void
parse_bounds(GqlParser *parser, int *min, int *max)
{
	if (parser->token == '*' || parser->token == '+')
	{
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
	if (*max != GQL_UNBOUNDED && *min > *max)
		parse_error(parser, ERRCODE_INVALID_PARAMETER_VALUE,
					"GQL minimum path length exceeds the maximum");
}

static GqlEdgePattern
match_edge(GqlParser *parser)
{
	GqlEdgePattern edge = edge_prefix(parser, true);

	edge.min_hops = edge.max_hops = 1;
	if (keyword(parser, "WHERE"))
	{
		next_token(parser);
		edge.predicate = parse_predicate(parser, 0, false);
	}
	edge_suffix(parser, &edge);
	return edge;
}

static void
parse_edge_term(GqlParser *parser, GqlEdgePattern *edge)
{
	*edge = match_edge(parser);
	if (starts_quantifier(parser))
	{
		parse_bounds(parser, &edge->min_hops, &edge->max_hops);
		edge->quantified = true;
	}
}

static GqlPathMode
path_mode_token(GqlParser *parser)
{
	if (keyword(parser, "WALK"))
		return GQL_PATH_WALK;
	if (keyword(parser, "TRAIL"))
		return GQL_PATH_TRAIL;
	if (keyword(parser, "SIMPLE"))
		return GQL_PATH_SIMPLE;
	if (keyword(parser, "ACYCLIC"))
		return GQL_PATH_ACYCLIC;
	return GQL_PATH_UNSPECIFIED;
}

static bool
accept_path_prefix_noun(GqlParser *parser, const char *singular, const char *plural)
{
	if ((!keyword(parser, singular) && !keyword(parser, plural)) ||
		identifier_followed_by(parser, '='))
		return false;
	next_token(parser);
	return true;
}

static bool
starts_subpath(GqlParser *parser)
{
	const char *after_open;
	GqlParser	next = *parser;

	if (parser->token != '(')
		return false;
	after_open = parser->cursor + strspn(parser->cursor, " \t\n\r\f");
	if (*after_open == '(')
		return true;
	if (!identifier_start(*after_open))
		return false;
	next_token(&next);
	if (identifier_followed_by(&next, '='))
		return true;
	if (path_mode_token(&next) == GQL_PATH_UNSPECIFIED)
		return false;
	/* Mode words can still be node names, e.g. (trail:Person). */
	next_token(&next);
	accept_path_prefix_noun(&next, "PATH", "PATHS");
	return next.token == '(';
}

static void
append_subpath_filter(GqlPattern *body, GqlPredicate *filter)
{
	GqlNodePattern *end = &body->nodes[body->nedges];

	if (filter != NULL)
		end->predicate = end->predicate == NULL ? filter :
			gql_combine_predicates(GQL_PREDICATE_AND, end->predicate, filter);
}

static void
offset_label_indices(GqlLabelExpr *expr, int offset)
{
	if (expr == NULL)
		return;
	if (expr->kind == GQL_LABEL_NAME)
		expr->index += offset;
	offset_label_indices(expr->left, offset);
	offset_label_indices(expr->right, offset);
}

static GqlLabelExpr *
node_label_tree(const GqlLabelFilter *labels, int offset)
{
	GqlLabelExpr *tree = labels->expr;

	if (tree != NULL)
	{
		if (offset != 0)
			offset_label_indices(tree, offset);
		return tree;
	}
	for (int i = 1; i <= list_length(labels->names); i++)
	{
		GqlLabelExpr *label = make_label_expr(GQL_LABEL_NAME, NULL, NULL);

		label->index = offset + i;
		tree = tree == NULL ? label : make_label_expr(GQL_LABEL_AND, tree, label);
	}
	return tree;
}

static void
merge_path_node(GqlNodePattern *at, const GqlNodePattern *node)
{
	if (at->name == NULL)
		at->name = node->name;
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
	if (node->predicate != NULL)
		at->predicate = at->predicate == NULL ? node->predicate :
			gql_combine_predicates(GQL_PREDICATE_AND, at->predicate, node->predicate);
}

static void
append_path_node(GqlParser *parser, GqlNodePattern *at, const GqlNodePattern *node, bool has_boundary)
{
	if (!has_boundary)
		*at = *node;
	else
	{
		if (++parser->nshared_nodes > GQL_QUERY_MAX_SHARED_NODES)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL node patterns sharing path boundaries");
		merge_path_node(at, node);
	}
}

static void
append_path_body(GqlParser *parser, GqlPattern *path, const GqlPattern *body, bool has_boundary)
{
	int			term = path->nedges;
	ListCell   *cell;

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
	GqlRepeatedPath *repeat;

	if (parser->fabric_compatibility &&
		(body->nedges != 1 || body->repeats[0] != NULL || body->edges[0].quantified))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"Fabric-compatible parenthesized repetition requires exactly one unquantified edge");

	repeat = palloc0(sizeof(GqlRepeatedPath));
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
	parse_bounds(parser, &repeat->min_repeats, &repeat->max_repeats);
	if (repeat->max_repeats == 0)
		parse_error(parser, ERRCODE_INVALID_PARAMETER_VALUE, "a repeated GQL subpath requires a positive upper bound");
	pattern->repeats[pattern->nedges++] = repeat;
}

static char *
parse_path_name(GqlParser *parser)
{
	char	   *name = identifier(parser);

	expect_token(parser, '=');
	return name;
}

static void
parse_subpath(GqlParser *parser, GqlPattern *body, int *remaining, int depth,
			  GqlPredicate **filter)
{
	char	   *name = NULL;
	GqlPathMode mode;
	bool		has_boundary = false;
	bool		boundary_is_subpath = false;

	if (depth > GQL_QUERY_MAX_PATH_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL parenthesized path nesting exceeds 32 levels");
	expect_token(parser, '(');
	if (identifier_followed_by(parser, '='))
		name = parse_path_name(parser);
	mode = path_mode_token(parser);
	if (mode != GQL_PATH_UNSPECIFIED)
	{
		next_token(parser);
		accept_path_prefix_noun(parser, "PATH", "PATHS");
	}
	for (;;)
	{
		bool		subpath = starts_subpath(parser);
		bool		repeated = false;

		if (subpath)
		{
			GqlPattern *nested = palloc0(sizeof(GqlPattern));
			GqlPredicate *inner = NULL;

			parse_subpath(parser, nested, remaining, depth + 1, &inner);
			repeated = starts_quantifier(parser);
			if (repeated)
				append_repeated_path(parser, body, nested, inner);
			else
			{
				append_subpath_filter(nested, inner);
				append_path_body(parser, body, nested, has_boundary);
			}
			pfree(nested);
		}
		else
		{
			GqlNodePattern node;

			if (has_boundary && !boundary_is_subpath)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "adjacent GQL node patterns require a parenthesized path");
			node = node_pattern(parser);
			append_path_node(parser, &body->nodes[body->nedges], &node, has_boundary);
			body->has_outer_node = true;
		}
		if (!starts_edge(parser))
		{
			if (parser->token != '(')
				break;
			has_boundary = !repeated;
			boundary_is_subpath = subpath;
			continue;
		}
		if (*remaining == 0)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL MATCH exceeds eight edge terms");
		(*remaining)--;
		parse_edge_term(parser, &body->edges[body->nedges]);
		body->nedges++;
		has_boundary = false;
	}
	if (keyword(parser, "WHERE"))
	{
		next_token(parser);
		*filter = parse_predicate(parser, 0, false);
	}
	expect_token(parser, ')');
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
	return parse_unsigned_integer(parser, "expected an unsigned integer GQL path count",
								  PG_INT64_MAX, ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE,
								  "GQL path count exceeds the bigint range");
}

static bool
parse_path_prefix(GqlParser *parser, GqlPattern *pattern)
{
	GqlPathSelector selector = GQL_SELECT_ALL_PATHS;
	GqlPathMode mode;
	int64		count = 0;
	bool		has_prefix = false;
	bool		suffix_seen = false;
	bool		require_groups = false;

	if (keyword(parser, "ALL") || keyword(parser, "ANY"))
	{
		bool		all = keyword(parser, "ALL");

		has_prefix = true;
		next_token(parser);
		if (keyword(parser, "SHORTEST") && !identifier_followed_by(parser, '='))
		{
			selector = all ? GQL_SELECT_ALL_SHORTEST : GQL_SELECT_ANY_SHORTEST;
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
			/* Keep counted suffixes before the mode for existing queries. */
			suffix_seen = accept_path_prefix_noun(parser, "PATH", "PATHS");
			if (accept_path_prefix_noun(parser, "GROUP", "GROUPS"))
			{
				selector = GQL_SELECT_COUNTED_GROUPS;
				suffix_seen = true;
			}
		}
	}
	mode = path_mode_token(parser);
	if (mode != GQL_PATH_UNSPECIFIED && !identifier_followed_by(parser, '='))
	{
		has_prefix = true;
		pattern->path_mode = mode;
		next_token(parser);
	}
	if (has_prefix && !suffix_seen)
	{
		accept_path_prefix_noun(parser, "PATH", "PATHS");
		if (selector == GQL_SELECT_COUNTED_SHORTEST &&
			accept_path_prefix_noun(parser, "GROUP", "GROUPS"))
			selector = GQL_SELECT_COUNTED_GROUPS;
	}
	if (require_groups && selector != GQL_SELECT_COUNTED_GROUPS)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL shortest path count or GROUP(S)");
	pattern->selector = selector;
	pattern->selector_count = count;
	return has_prefix;
}

static bool
parse_pattern(GqlParser *parser, GqlQuery *query, GqlPattern *pattern, int *remaining)
{
	int			max_hops = 0;
	bool		has_prefix;
	bool		has_boundary = false;
	bool		boundary_is_subpath = false;

	if (identifier_followed_by(parser, '='))
		pattern->name = parse_path_name(parser);
	has_prefix = parse_path_prefix(parser, pattern);
	/* Keep the original prefix-before-variable syntax. */
	if (pattern->name == NULL && parser->token == TOKEN_IDENTIFIER)
		pattern->name = parse_path_name(parser);
	if (!starts_subpath(parser))
	{
		pattern->nodes[0] = node_pattern(parser);
		has_boundary = pattern->has_outer_node = true;
	}
	while (starts_edge(parser) || parser->token == '(')
	{
		if (starts_subpath(parser))
		{
			GqlPredicate *filter = NULL;
			GqlPattern *body = palloc0(sizeof(GqlPattern));

			parse_subpath(parser, body, remaining, 1, &filter);
			if (starts_quantifier(parser))
			{
				append_repeated_path(parser, pattern, body, filter);
				has_boundary = false;
			}
			else
			{
				/* Keep singleton bindings and apply the body WHERE before path selection. */
				append_subpath_filter(body, filter);
				append_path_body(parser, pattern, body, has_boundary);
				has_boundary = true;
				boundary_is_subpath = true;
			}
			pfree(body);
		}
		else if (parser->token == '(')
		{
			GqlNodePattern node;

			if (has_boundary && !boundary_is_subpath)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "adjacent GQL node patterns require a parenthesized path");
			node = node_pattern(parser);
			append_path_node(parser, &pattern->nodes[pattern->nedges], &node, has_boundary);
			has_boundary = pattern->has_outer_node = true;
			boundary_is_subpath = false;
		}
		else
		{
			if (*remaining == 0)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL MATCH exceeds eight edge terms");
			(*remaining)--;
			parse_edge_term(parser, &pattern->edges[pattern->nedges++]);
			has_boundary = false;
			if (!starts_subpath(parser))
			{
				pattern->nodes[pattern->nedges] = node_pattern(parser);
				has_boundary = pattern->has_outer_node = true;
				boundary_is_subpath = false;
			}
		}
	}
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
	if (max_hops > GQL_QUERY_MAX_HOPS)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL path bound exceeds 64 hops");
	return has_prefix;
}

static void
parse_match_mode(GqlParser *parser, GqlQuery *query)
{
	bool		different = keyword(parser, "DIFFERENT");
	bool		singular;

	if ((!different && !keyword(parser, "REPEATABLE")) ||
		identifier_followed_by(parser, '='))
		return;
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
term_is_locally_restricted(const GqlPattern *pattern, int term)
{
	ListCell   *cell;

	foreach(cell, pattern->local_modes)
	{
		const GqlPathModeRange *range = lfirst(cell);

		if (range->first_node <= term && term < range->last_node)
			return true;
	}
	return false;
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
predicate_uses_only_for_member(const GqlPredicate *predicate)
{
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;

		return test->left->for_member && (test->right_expr == NULL || test->right_expr->for_member);
	}
	return predicate_uses_only_for_member(predicate->data.operands.left) &&
		(predicate->data.operands.right == NULL || predicate_uses_only_for_member(predicate->data.operands.right));
}

static void
parse_match_hop_filter(GqlParser *parser, GqlQuery *query, bool postfilter)
{
	GqlPattern *pattern = &query->patterns[0];
	GqlEdgePattern *edge = &pattern->edges[0];
	GqlPredicate *predicate;

	if (query->npatterns != 1 || pattern->nedges != 1 || !edge->quantified || edge->name == NULL)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"Fabric-compatible ALL requires a single directly quantified edge");
	next_token(parser);
	expect_token(parser, '(');
	parser->for_member = identifier(parser);
	expect_keyword(parser, "IN");
	parser->for_group = identifier(parser);
	if (strcmp(parser->for_group, edge->name) != 0)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"Fabric-compatible ALL must iterate over the quantified edge binding");
	expect_keyword(parser, "WHERE");
	predicate = parse_predicate(parser, 0, false);
	if (!predicate_uses_only_for_member(predicate))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"a Fabric-compatible ALL predicate can reference only its iteration variable");
	parser->for_member = parser->for_group = NULL;
	parser->used_for_member = false;
	expect_token(parser, ')');

	/* Match the Fabric pushdown for this single-hop-selector shape only. */
	if (!postfilter && pattern->selector == GQL_SELECT_ANY_SHORTEST)
		edge->predicate = edge->predicate == NULL ? predicate :
			gql_combine_predicates(GQL_PREDICATE_AND, edge->predicate, predicate);
	else
		query->post_hop_filter = predicate;
}

static void
parse_match(GqlParser *parser, GqlQuery *query)
{
	int			remaining = GQL_QUERY_MAX_EDGE_TERMS;
	bool		has_prefix = false;

	expect_keyword(parser, "MATCH");
	parse_match_mode(parser, query);
	for (;;)
	{
		GqlPattern *pattern = &query->patterns[query->npatterns++];

		has_prefix |= parse_pattern(parser, query, pattern, &remaining);
		if (parser->token != ',')
			break;
		if (query->npatterns == GQL_QUERY_MAX_PATTERNS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL MATCH exceeds four patterns");
		next_token(parser);
	}
	if (keyword(parser, "KEEP"))
	{
		GqlPattern *first = &query->patterns[0];

		if (has_prefix)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL KEEP cannot be combined with a path prefix");
		next_token(parser);
		if (!parse_path_prefix(parser, first))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL path prefix after KEEP");
		for (int i = 1; i < query->npatterns; i++)
		{
			GqlPattern *pattern = &query->patterns[i];

			pattern->path_mode = first->path_mode;
			pattern->selector = first->selector;
			pattern->selector_count = first->selector_count;
		}
	}
	if (query->quantified || query->match_mode != GQL_MATCH_UNSPECIFIED)
		for (int i = 0; i < query->npatterns; i++)
			if (query->patterns[i].path_mode == GQL_PATH_UNSPECIFIED)
				query->patterns[i].path_mode = GQL_PATH_WALK;
	if (keyword(parser, "WHERE") || (query->fabric_compatibility && keyword(parser, "FILTER")))
	{
		bool		postfilter = keyword(parser, "FILTER");

		next_token(parser);
		if (query->fabric_compatibility && keyword(parser, "ALL") && identifier_followed_by(parser, '('))
			parse_match_hop_filter(parser, query, postfilter);
		else
			query->where = parse_predicate(parser, 0, true);
	}
	if (query->unbounded)
	{
		for (int i = 0; i < query->npatterns; i++)
		{
			GqlPattern *pattern = &query->patterns[i];

			if (pattern->path_mode != GQL_PATH_WALK ||
				gql_path_requires_distinct_edges(query, pattern) ||
				unbounded_terms_are_locally_restricted(pattern))
				continue;
			if (query->fabric_compatibility)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"unbounded unrestricted WALK is disabled in Fabric compatibility mode");
			if (pattern->selector == GQL_SELECT_ALL_PATHS)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"unbounded GQL terms require a surrounding TRAIL, SIMPLE, ACYCLIC or DIFFERENT EDGES, "
							"unless selecting a finite quota for the WALK pattern");
			pattern->regular_unbounded_walk = gql_segmented_path(query);
			query->requires_shortest_bfs |= !pattern->regular_unbounded_walk;
		}
	}
}

static int
expression_position(const GqlParser *parser)
{
	return pg_mbstrlen_with_len(parser->source, parser->start - parser->source) + 1;
}

typedef enum GqlScalarContext
{
	GQL_SCALAR_RESULT,
	GQL_SCALAR_WRITE,
	GQL_SCALAR_GROUP_OPERAND,
	GQL_SCALAR_WHERE_OPERAND
} GqlScalarContext;

static GqlScalarExpr *
make_scalar_expr(GqlParser *parser, GqlScalarKind kind, GqlScalarContext context)
{
	GqlScalarExpr *expr;
	bool		result = context == GQL_SCALAR_RESULT;

	if ((result ? ++parser->nresult_terms : ++parser->nwrite_terms) >
		(result ? GQL_QUERY_MAX_RESULT_TERMS : GQL_QUERY_MAX_WRITE_TERMS))
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL scalar expression terms");
	expr = palloc0(sizeof(GqlScalarExpr));
	expr->kind = kind;
	return expr;
}

static GqlScalarExpr *parse_scalar_expr(GqlParser *parser, int depth, int min_precedence, GqlScalarContext context);
static GqlExpr *aggregate_expression(GqlParser *parser, GqlAggregate aggregate, bool result, bool nested, int depth);

static GqlAggregate
aggregate_kind(GqlParser *parser)
{
	GqlAggregate aggregate;

	for (aggregate = GQL_AGG_COUNT; aggregate <= GQL_AGG_MAX; aggregate++)
		if (keyword(parser, gql_aggregate_name(aggregate)))
			break;
	return aggregate;
}

static bool
starts_searched_case(GqlParser *parser)
{
	GqlParser	next = *parser;

	if (!keyword(parser, "CASE"))
		return false;
	next_token(&next);
	return keyword(&next, "WHEN");
}

static GqlScalarExpr *
parse_searched_case(GqlParser *parser, int depth, GqlScalarContext context)
{
	GqlScalarExpr *first = NULL;
	GqlScalarExpr **link = &first;

	next_token(parser);
	do
	{
		GqlScalarExpr *branch = make_scalar_expr(parser, GQL_SCALAR_CASE, context);

		next_token(parser);
		branch->left = parse_scalar_expr(parser, depth + 1, 1, context);
		expect_keyword(parser, "THEN");
		branch->right = parse_scalar_expr(parser, depth + 1, 1, context);
		*link = branch;
		link = &branch->otherwise;
	} while (keyword(parser, "WHEN"));
	if (keyword(parser, "ELSE"))
	{
		next_token(parser);
		*link = parse_scalar_expr(parser, depth + 1, 1, context);
	}
	expect_keyword(parser, "END");
	return first;
}

static bool
starts_scalar_not(GqlParser *parser, bool result)
{
	GqlParser	next = *parser;

	if (!keyword(parser, "NOT") || identifier_followed_by(parser, '.'))
		return false;
	if (!result)
		return true;
	next_token(&next);
	/* In result expressions, NOT can also be the name of a binding or alias. */
	if (next.token == TOKEN_IDENTIFIER)
		return identifier_followed_by(&next, '.') ||
			(!keyword(&next, "AS") && !keyword(&next, "GROUP") && !keyword(&next, "ORDER") &&
			!keyword(&next, "LIMIT") && !keyword(&next, "OFFSET") && !keyword(&next, "SKIP") &&
			!keyword(&next, "ASC") && !keyword(&next, "ASCENDING") &&
			!keyword(&next, "DESC") && !keyword(&next, "DESCENDING") && !keyword(&next, "NULLS") &&
			!keyword(&next, "IS") && !keyword(&next, "AND") && !keyword(&next, "OR") &&
			!keyword(&next, "THEN") && !keyword(&next, "WHEN") &&
			!keyword(&next, "ELSE") && !keyword(&next, "END") &&
			!keyword(&next, "RETURN") && !keyword(&next, "INSERT") &&
			!keyword(&next, "SET") && !keyword(&next, "REMOVE") &&
			!keyword(&next, "DELETE") && !keyword(&next, "DETACH"));
	return next.token == '(' || next.token == TOKEN_PARAMETER || next.token == TOKEN_STRING ||
		next.token == TOKEN_NUMBER || next.token == '+' || next.token == '-';
}

static GqlScalarExpr *
parse_scalar_atom(GqlParser *parser, int depth, GqlScalarContext context)
{
	GqlScalarExpr *expr;
	bool		group_syntax = context != GQL_SCALAR_WRITE;

	if (depth > GQL_QUERY_MAX_SCALAR_NESTING)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
					"GQL scalar expression nesting exceeds 32 levels");
	if (starts_searched_case(parser))
		return parse_searched_case(parser, depth, context);
	if (parser->token == '(')
	{
		next_token(parser);
		expr = parse_scalar_expr(parser, depth + 1, 1, context);
		expect_token(parser, ')');
		return expr;
	}
	if (context == GQL_SCALAR_WHERE_OPERAND && parser->token == '-')
	{
		GqlParser	next = *parser;

		next_token(&next);
		if (next.token == TOKEN_NUMBER)
		{
			expr = make_scalar_expr(parser, GQL_SCALAR_LITERAL, context);
			expr->value = value(parser);
			return expr;
		}
	}
	if (parser->token == '+' || parser->token == '-' || starts_scalar_not(parser, group_syntax))
	{
		expr = make_scalar_expr(parser, parser->token == '+' ? GQL_SCALAR_ADD :
								parser->token == '-' ? GQL_SCALAR_SUBTRACT : GQL_SCALAR_NOT, context);
		next_token(parser);
		expr->left = expr->kind == GQL_SCALAR_NOT ?
			parse_scalar_expr(parser, depth + 1, 3, context) :
			parse_scalar_atom(parser, depth + 1, context);
		return expr;
	}
	if (keyword(parser, "CAST") && identifier_followed_by(parser, '('))
	{
		expr = make_scalar_expr(parser, GQL_SCALAR_CAST, context);
		next_token(parser);
		expect_token(parser, '(');
		expr->left = parse_scalar_expr(parser, depth + 1, 1, context);
		expect_keyword(parser, "AS");
		expr->type = gql_property_type(identifier(parser));
		if (!OidIsValid(expr->type))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"GQL property CAST supports BOOLEAN, INTEGER, BIGINT, DECIMAL and STRING");
		expect_token(parser, ')');
		if (group_syntax && expr->left->kind == GQL_SCALAR_REFERENCE &&
			expr->left->reference->kind == GQL_EXPR_PROPERTY && !OidIsValid(expr->left->reference->type))
		{
			expr->left->reference->type = expr->type;
			return expr->left;
		}
		return expr;
	}
	if (context != GQL_SCALAR_RESULT && identifier_followed_by(parser, '('))
	{
		GqlAggregate aggregate = aggregate_kind(parser);

		if (aggregate <= GQL_AGG_MAX)
		{
			if (context == GQL_SCALAR_GROUP_OPERAND)
				parse_error(parser, ERRCODE_GROUPING_ERROR, "a GQL group aggregate operand cannot contain another aggregate");
			expr = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
			expr->reference = aggregate_expression(parser, aggregate, false, false, depth + 1);
			if (context == GQL_SCALAR_WRITE)
				parser->write_uses_match = true;
			return expr;
		}
	}
	if (identifier_followed_by(parser, '.') || identifier_followed_by(parser, '(') ||
		(group_syntax && identifier_followed_by(parser, ':')) ||
		(parser->token == TOKEN_IDENTIFIER && !keyword(parser, "NULL") &&
		 !keyword(parser, "TRUE") && !keyword(parser, "FALSE")))
	{
		expr = make_scalar_expr(parser, GQL_SCALAR_REFERENCE, context);
		expr->reference = value_expression(parser);
		if (group_syntax)
			return expr;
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
		expr->value = value(parser);
	}
	return expr;
}

static GqlScalarExpr *
parse_scalar_expr(GqlParser *parser, int depth, int min_precedence, GqlScalarContext context)
{
	GqlScalarExpr *left = parse_scalar_atom(parser, depth, context);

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
				precedence = 6;
				break;
			case '+':
			case '-':
				kind = parser->token == '+' ? GQL_SCALAR_ADD : GQL_SCALAR_SUBTRACT;
				precedence = 5;
				break;
			case TOKEN_CONCAT:
				kind = GQL_SCALAR_CONCAT;
				precedence = 4;
				break;
			case '=':
			case TOKEN_NOT_EQUAL:
			case '<':
			case TOKEN_LESS_EQUAL:
			case '>':
			case TOKEN_GREATER_EQUAL:
				kind = GQL_SCALAR_COMPARE;
				precedence = 3;
				break;
			default:
				if (keyword(parser, "IS"))
				{
					kind = GQL_SCALAR_NULL_TEST;
					precedence = 3;
				}
				else if (keyword(parser, "AND"))
				{
					kind = GQL_SCALAR_AND;
					precedence = 2;
				}
				else if (keyword(parser, "OR"))
				{
					kind = GQL_SCALAR_OR;
					precedence = 1;
				}
				else
					return left;
				break;
		}
		if (precedence < min_precedence)
			return left;
		expr = make_scalar_expr(parser, kind, context);
		expr->left = left;
		if (kind == GQL_SCALAR_NULL_TEST)
		{
			next_token(parser);
			expr->comparison = keyword(parser, "NOT") ? GQL_COMPARE_IS_NOT_NULL : GQL_COMPARE_IS_NULL;
			if (expr->comparison == GQL_COMPARE_IS_NOT_NULL)
				next_token(parser);
			expect_keyword(parser, "NULL");
		}
		else
		{
			if (kind == GQL_SCALAR_COMPARE)
				expr->comparison = comparison(parser);
			else
				next_token(parser);
			expr->right = parse_scalar_expr(parser, depth, precedence + 1, context);
		}
		left = expr;
	}
}

static List *
parse_insert_properties(GqlParser *parser, int *nproperties)
{
	List	   *properties = NIL;

	if (parser->token != '{')
		return NIL;
	next_token(parser);
	if (parser->token != '}')
	{
		for (;;)
		{
			GqlUpdate  *update = palloc0(sizeof(GqlUpdate));

			if (++*nproperties > GQL_QUERY_MAX_UPDATES)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL insert properties");
			update->target = palloc0(sizeof(GqlExpr));
			update->target->kind = GQL_EXPR_PROPERTY;
			update->target->property = label_or_property_name(parser);
			expect_token(parser, ':');
			update->value = parse_scalar_expr(parser, 0, 1, GQL_SCALAR_WRITE);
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

static GqlValue *
parse_page_count(GqlParser *parser, const char *message)
{
	GqlValue   *count = palloc0(sizeof(GqlValue));

	if (parser->token == TOKEN_PARAMETER)
		*count = value(parser);
	else
	{
		JsonbValue	scalar = {.type = jbvNumeric};
		int64		number = parse_unsigned_integer(parser, message, PG_INT64_MAX,
													ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE,
													"GQL page count exceeds the bigint range");

		scalar.val.numeric = int64_to_numeric(number);
		count->literal = JsonbValueToJsonb(&scalar);
	}
	return count;
}

const char *
gql_aggregate_name(GqlAggregate aggregate)
{
	static const char *const names[] = {
		[GQL_AGG_COUNT] = "count", [GQL_AGG_SUM] = "sum", [GQL_AGG_AVG] = "avg",
		[GQL_AGG_MIN] = "min", [GQL_AGG_MAX] = "max"
	};

	Assert(aggregate >= GQL_AGG_COUNT && aggregate <= GQL_AGG_MAX);
	return names[aggregate];
}

static GqlExpr *
wrap_scalar_value(GqlScalarExpr *scalar, const GqlParser *start)
{
	GqlExpr    *expr;

	if (scalar->kind == GQL_SCALAR_REFERENCE)
		return scalar->reference;
	expr = palloc0(sizeof(GqlExpr));
	expr->kind = GQL_EXPR_COMPOUND;
	expr->position = expression_position(start);
	expr->compound = scalar;
	return expr;
}

static GqlExpr *
parse_where_value(GqlParser *parser, GqlValue *literal)
{
	GqlParser	start = *parser;
	GqlScalarExpr *scalar = parse_scalar_expr(parser, 0, 4, GQL_SCALAR_WHERE_OPERAND);

	/* Simple predicate operands already count toward the filter limit. */
	if (scalar->kind == GQL_SCALAR_LITERAL ||
		(scalar->kind == GQL_SCALAR_REFERENCE && scalar->reference->kind != GQL_EXPR_AGGREGATE))
		parser->nwrite_terms = start.nwrite_terms;
	if (scalar->kind == GQL_SCALAR_LITERAL)
	{
		if (literal != NULL)
		{
			*literal = scalar->value;
			return NULL;
		}
		if (start.token == TOKEN_IDENTIFIER)
			return expression(&start);
	}
	return wrap_scalar_value(scalar, &start);
}

static GqlExpr *
scalar_value_expression(GqlParser *parser, int depth, GqlScalarContext context)
{
	GqlParser	start = *parser;
	GqlScalarExpr *compound = parse_scalar_expr(parser, depth, 1, context);

	if (compound->kind == GQL_SCALAR_LITERAL && start.token == TOKEN_IDENTIFIER)
	{
		/* Preserve unqualified bindings named TRUE, FALSE or NULL. */
		if (context == GQL_SCALAR_RESULT)
			start.nresult_terms = parser->nresult_terms;
		else
			start.nwrite_terms = parser->nwrite_terms;
		*parser = start;
		return value_expression(parser);
	}
	return wrap_scalar_value(compound, &start);
}

static GqlExpr *result_expression(GqlParser *parser, bool nested);

static GqlExpr *
aggregate_expression(GqlParser *parser, GqlAggregate aggregate, bool result, bool nested, int depth)
{
	GqlExpr    *expr = palloc0(sizeof(GqlExpr));

	expr->kind = GQL_EXPR_AGGREGATE;
	expr->aggregate = aggregate;
	expr->position = expression_position(parser);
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
		expr->distinct = keyword(parser, "DISTINCT");
		if (expr->distinct || keyword(parser, "ALL"))
			next_token(parser);
		if (!result)
			expr->operand = scalar_value_expression(parser, depth, GQL_SCALAR_GROUP_OPERAND);
		else
			expr->operand = nested ? scalar_value_expression(parser, 0, GQL_SCALAR_RESULT) :
				result_expression(parser, true);
	}
	expect_token(parser, ')');
	return expr;
}

static GqlExpr *
result_expression(GqlParser *parser, bool nested)
{
	if (identifier_followed_by(parser, '('))
	{
		GqlAggregate aggregate = aggregate_kind(parser);

		if (aggregate <= GQL_AGG_MAX)
			return aggregate_expression(parser, aggregate, true, nested, 0);
	}
	return scalar_value_expression(parser, 0, GQL_SCALAR_RESULT);
}

static void
parse_group_by(GqlParser *parser, GqlQuery *query)
{
	if (!keyword(parser, "GROUP"))
		return;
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
	for (;;)
	{
		if (list_length(query->group_by) == GQL_QUERY_MAX_COLUMNS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL grouping keys");
		query->group_by = lappend(query->group_by, result_expression(parser, false));
		if (parser->token != ',')
			return;
		next_token(parser);
	}
}

static void
parse_page_clause(GqlParser *parser, GqlPageClause *page)
{
	if (keyword(parser, "ORDER"))
	{
		next_token(parser);
		expect_keyword(parser, "BY");
		for (;;)
		{
			GqlOrderKey *key = palloc0(sizeof(GqlOrderKey));

			if (list_length(page->order_by) == GQL_QUERY_MAX_COLUMNS)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL sort keys");
			key->expr = result_expression(parser, false);
			if (keyword(parser, "DESC") || keyword(parser, "DESCENDING"))
			{
				key->descending = true;
				next_token(parser);
			}
			else if (keyword(parser, "ASC") || keyword(parser, "ASCENDING"))
				next_token(parser);
			key->nulls_first = key->descending;
			if (keyword(parser, "NULLS"))
			{
				next_token(parser);
				key->nulls_first = keyword(parser, "FIRST");
				expect_keyword(parser, key->nulls_first ? "FIRST" : "LAST");
			}
			page->order_by = lappend(page->order_by, key);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
	}
	if (keyword(parser, "OFFSET") || keyword(parser, "SKIP"))
	{
		next_token(parser);
		page->offset = parse_page_count(parser, "expected an unsigned integer or parameter for GQL OFFSET");
	}
	if (keyword(parser, "LIMIT"))
	{
		next_token(parser);
		page->limit = parse_page_count(parser, "expected an unsigned integer or parameter for GQL LIMIT");
	}
}

static void
parse_insert(GqlParser *parser, GqlQuery *query)
{
	GqlInsert  *insert = palloc0(sizeof(GqlInsert));
	GqlPattern *first = &insert->patterns[0];
	int			nedges = 0;
	int			nproperties = 0;
	const GqlNodePattern *left;
	const GqlNodePattern *right;

	query->mutation = GQL_MUTATION_INSERT;
	expect_keyword(parser, "INSERT");
	for (;;)
	{
		GqlPattern *pattern = &insert->patterns[insert->npatterns++];

		if (parser->token == TOKEN_IDENTIFIER)
			pattern->name = parse_path_name(parser);
		for (;;)
		{
			GqlNodePattern *node = &pattern->nodes[pattern->nedges];
			GqlEdgePattern *edge;

			*node = node_prefix(parser, false);
			node->insert_properties = parse_insert_properties(parser, &nproperties);
			expect_token(parser, ')');
			if (!starts_edge(parser))
				break;
			if (++nedges > GQL_QUERY_MAX_EDGE_TERMS)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL INSERT exceeds eight edge terms");
			edge = &pattern->edges[pattern->nedges++];
			*edge = edge_prefix(parser, false);
			if (edge->labels.names == NIL)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED, "GQL edge INSERT requires a label");
			edge->insert_properties = parse_insert_properties(parser, &nproperties);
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

	if (parser->write_uses_match || query->quantified || parser->nshared_nodes > 0 || gql_has_path_selection(query) ||
		gql_has_page(&query->input_page))
	{
		query->insert = insert;
		return;
	}

	/* Keep the one-entity forms on their existing single DML statement path. */
	if (insert->npatterns == 1 && first->nedges == 0 && query->npatterns == 0)
	{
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
		query->patterns[0] = *first;
		query->updates = first->edges[0].insert_properties;
		query->npatterns = 1;
		return;
	}
	query->insert = insert;
}

static GqlExpr *
parse_for_call(GqlParser *parser, GqlQuery *query)
{
	GqlAggregate aggregate;
	GqlExpr    *expr;

	expect_keyword(parser, "CALL");
	expect_token(parser, '{');
	expect_keyword(parser, "FOR");
	parser->for_member = identifier(parser);
	expect_keyword(parser, "IN");
	parser->for_group = identifier(parser);
	query->for_group = parser->for_group;
	expect_keyword(parser, "RETURN");
	aggregate = aggregate_kind(parser);
	if (aggregate > GQL_AGG_MAX || !identifier_followed_by(parser, '('))
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"Fabric-compatible CALL requires a single aggregate over the FOR member");
	expr = aggregate_expression(parser, aggregate, false, false, 0);
	if (!parser->used_for_member)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"Fabric-compatible CALL requires an aggregate that references the FOR member");
	parser->for_member = parser->for_group = NULL;
	expect_keyword(parser, "AS");
	expr->alias = identifier(parser);
	query->for_alias = expr->alias;
	expect_token(parser, '}');
	return expr;
}

static void
parse_return(GqlParser *parser, GqlQuery *query, GqlExpr *call)
{
	bool		returned_call = false;

	expect_keyword(parser, "RETURN");
	if (keyword(parser, "DISTINCT"))
	{
		query->distinct = true;
		next_token(parser);
	}
	for (;;)
	{
		GqlExpr    *expr;

		if (list_length(query->projections) == GQL_QUERY_MAX_COLUMNS)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL result columns");
		expr = result_expression(parser, false);
		if (call != NULL && expr->kind == GQL_EXPR_VARIABLE && strcmp(expr->variable, query->for_alias) == 0)
		{
			if (returned_call)
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"Fabric-compatible CALL output can be projected only once");
			expr = call;
			returned_call = true;
		}
		if (expr->kind == GQL_EXPR_AGGREGATE)
			query->grouping = GQL_GROUP_IMPLICIT;
		if (keyword(parser, "AS"))
		{
			next_token(parser);
			expr->alias = identifier(parser);
		}
		query->projections = lappend(query->projections, expr);
		if (parser->token != ',')
			break;
		next_token(parser);
	}
	if (call != NULL && !returned_call)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"Fabric-compatible CALL output must be a direct RETURN projection");
	parse_group_by(parser, query);
	parse_page_clause(parser, &query->result_page);
}

static void
parse_set_replacement(GqlParser *parser, GqlUpdate *update, int *nitems)
{
	update->target->kind = GQL_EXPR_GRAPH_ID;
	next_token(parser);
	if (parser->token == TOKEN_PARAMETER)
	{
		update->replacement_parameter = value(parser);
		return;
	}
	if (parser->token != '{')
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL property list or named parameter after '='");
	--*nitems;
	update->replacement = parse_insert_properties(parser, nitems);
	if (update->replacement == NIL)
		++*nitems;
}

GqlQuery *
gql_parse_query(const char *source, bool fabric_compatibility)
{
	GqlParser	parser = {0};
	GqlQuery   *query = palloc0(sizeof(GqlQuery));

	parser.source = parser.cursor = source;
	query->source = source;
	parser.fabric_compatibility = query->fabric_compatibility = fabric_compatibility;
	next_token(&parser);
	if (!keyword(&parser, "INSERT"))
	{
		parse_match(&parser, query);
		parse_page_clause(&parser, &query->input_page);
	}
	if (fabric_compatibility &&
		(keyword(&parser, "INSERT") || keyword(&parser, "SET") || keyword(&parser, "REMOVE") ||
		 keyword(&parser, "DELETE") || keyword(&parser, "NODETACH") || keyword(&parser, "DETACH")))
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"GQL mutations are disabled in Fabric compatibility mode");
	if (keyword(&parser, "INSERT"))
		parse_insert(&parser, query);
	else if (keyword(&parser, "SET") || keyword(&parser, "REMOVE"))
	{
		int			nitems = 0;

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
				update->target->kind = GQL_EXPR_GRAPH_ID;
				update->labels = parse_labels(&parser, true, false).names;
			}
			else if (update->target->kind == GQL_EXPR_VARIABLE &&
					 query->mutation == GQL_MUTATION_SET && parser.token == '=')
				parse_set_replacement(&parser, update, &nitems);
			else if (update->target->kind != GQL_EXPR_PROPERTY || OidIsValid(update->target->type))
				parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"GQL SET/REMOVE targets must be properties or element labels");
			else if (query->mutation == GQL_MUTATION_SET)
			{
				expect_token(&parser, '=');
				update->value = parse_scalar_expr(&parser, 0, 1, GQL_SCALAR_WRITE);
			}
			query->updates = lappend(query->updates, update);
			if (parser.token != ',')
				break;
			next_token(&parser);
		}
	}
	else if (keyword(&parser, "DELETE") || keyword(&parser, "NODETACH") || keyword(&parser, "DETACH"))
	{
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
			target->position = pg_mbstrlen_with_len(source, parser.start - source) + 1;
			target->variable = identifier(&parser);
			query->delete_targets = lappend(query->delete_targets, target);
			if (parser.token != ',')
				break;
			next_token(&parser);
		}
	}
	if (query->mutation != GQL_MUTATION_NONE && (parser.token == TOKEN_END || parser.token == ';'))
	{
		GqlExpr    *count = palloc0(sizeof(GqlExpr));

		/* The SQL record API exposes a count even when the GQL write has no result clause. */
		count->kind = GQL_EXPR_AGGREGATE;
		count->aggregate = GQL_AGG_COUNT;
		count->position = expression_position(&parser);
		query->projections = list_make1(count);
		query->grouping = GQL_GROUP_IMPLICIT;
	}
	else
	{
		GqlExpr    *call = fabric_compatibility && keyword(&parser, "CALL") ?
			parse_for_call(&parser, query) : NULL;

		parse_return(&parser, query, call);
	}
	if (parser.token == ';')
		next_token(&parser);
	if (parser.token != TOKEN_END)
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"trailing clauses or multiple GQL statements are not implemented");
	return query;
}

typedef struct GqlPropertyDeclaration
{
	char		name[NAMEDATALEN];
	Oid			type;
	const GqlElementType *last_element;
} GqlPropertyDeclaration;

static void
parse_property_types(GqlParser *parser, GqlElementType *element, HTAB *declarations)
{
	expect_token(parser, '{');
	if (parser->token != '}')
	{
		for (;;)
		{
			GqlPropertyType *property;
			GqlPropertyDeclaration *entry;
			bool		found;

			if (list_length(element->properties) == GQL_DDL_MAX_PROPERTIES)
				parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
							"too many properties in a GQL element type");
			property = palloc0(sizeof(GqlPropertyType));
			property->name = label_or_property_name(parser);
			if (parser->token == TOKEN_TYPED || keyword(parser, "TYPED"))
				next_token(parser);
			if (parser->token != TOKEN_IDENTIFIER)
				parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL property type");
			property->type = gql_property_type(parser->text);
			if (!OidIsValid(property->type))
				parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
							"unsupported GQL property type in graph definition");
			entry = hash_search(declarations, property->name, HASH_ENTER, &found);
			if (found && entry->last_element == element)
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							"duplicate property declaration in a GQL element type");
			if (found && entry->type != property->type)
				parse_error(parser, ERRCODE_DATATYPE_MISMATCH,
							"a GQL property must have the same scalar type throughout the graph type");
			entry->type = property->type;
			entry->last_element = element;
			next_token(parser);
			if (keyword(parser, "NOT"))
			{
				next_token(parser);
				expect_keyword(parser, "NULL");
				property->required = true;
			}
			element->properties = lappend(element->properties, property);
			if (parser->token != ',')
				break;
			next_token(parser);
		}
	}
	expect_token(parser, '}');
}

static int
compare_type_labels(const ListCell *left, const ListCell *right)
{
	return strcmp(lfirst(left), lfirst(right));
}

static bool
type_label_keyword(GqlParser *parser)
{
	return keyword(parser, "LABEL") || keyword(parser, "LABELS") || keyword(parser, "IS");
}

static bool
type_implication(GqlParser *parser)
{
	return parser->token == TOKEN_IMPLIES || keyword(parser, "IMPLIES");
}

static bool
starts_type_labels(GqlParser *parser)
{
	return parser->token == ':' || type_label_keyword(parser);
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
		if (!label_or_property_token(&lookahead))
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
parse_optional_node_type_reference(GqlParser *parser, bool allow_declaration)
{
	if (parser->token != TOKEN_IDENTIFIER)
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
	return identifier(parser);
}

static List *
parse_optional_type_labels(GqlParser *parser, bool node)
{
	List	   *labels = NIL;
	bool		single = keyword(parser, "LABEL");

	if (!starts_type_labels(parser))
		return NIL;
	next_token(parser);
	parse_label_name(parser, &labels);
	while (node && !single && parser->token == '&')
	{
		next_token(parser);
		parse_label_name(parser, &labels);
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

static bool
same_type_labels(const List *left, const List *right)
{
	ListCell   *a;
	ListCell   *b;

	if (list_length(left) != list_length(right))
		return false;
	forboth(a, left, b, right)
		if (strcmp(lfirst(a), lfirst(b)) != 0)
			return false;
	return true;
}

static bool
endpoint_types_overlap(const GqlEndpointType *left, const GqlEndpointType *right)
{
	return !gql_typed_endpoint(left) || !gql_typed_endpoint(right) ||
		same_type_labels(left->labels, right->labels);
}

static bool
same_property_shape(List *left, List *right)
{
	ListCell   *a;

	if (list_length(left) != list_length(right))
		return false;
	foreach(a, left)
	{
		const GqlPropertyType *p = lfirst(a);
		ListCell   *b;

		foreach(b, right)
		{
			const GqlPropertyType *q = lfirst(b);

			if (strcmp(p->name, q->name) == 0 && p->type == q->type && p->required == q->required)
				break;
		}
		if (b == NULL)
			return false;
	}
	return true;
}

static bool
node_type_matches_labels(const GqlElementType *node, const List *labels)
{
	return same_type_labels(node->labels, labels) ||
		(node->key_labels != NIL && same_type_labels(node->key_labels, labels));
}

static void
append_endpoint_labels(StringInfo out, const List *labels)
{
	ListCell   *cell;

	foreach(cell, labels)
		appendStringInfo(out, "%s%s", cell == list_head(labels) ? "" : " & ",
						 (const char *) lfirst(cell));
}

static List *
resolve_endpoint_type(GqlParser *parser, List *nodes, const GqlEndpointType *endpoint)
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

			if (reference != NULL && strcmp(reference, endpoint->name) == 0)
				return node->labels;
		}
		else if (endpoint->has_implication
				 ? same_type_labels(node->key_labels, endpoint->key_labels) &&
				 same_type_labels(node->labels, endpoint->labels)
				 : node_type_matches_labels(node, endpoint->labels))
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
	if (!label_or_property_token(&lookahead))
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
			return lookahead.token != TOKEN_IDENTIFIER || keyword(&lookahead, "IMPLIES");
		next_token(&lookahead);
		return lookahead.token == TOKEN_IDENTIFIER;
	}
	if (!type_label_keyword(&lookahead))
		return true;

	/* Two label keywords can be an introducer and label, or a name and introducer. */
	next_token(&lookahead);
	if (!keyword(&lookahead, "AS"))
		return !label_or_property_token(&lookahead);
	/* AS can itself be the label unless it introduces a trailing alias. */
	next_token(&lookahead);
	if (lookahead.token != TOKEN_IDENTIFIER)
		return false;
	next_token(&lookahead);
	return lookahead.token == ',' || lookahead.token == '}';
}

static bool
parse_node_type_labels(GqlParser *parser, List **labels, List **key_labels)
{
	List	   *implied;

	*labels = parse_optional_type_labels(parser, true);
	if (!type_implication(parser))
		return false;

	*key_labels = *labels;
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
parse_node_type_phrase(GqlParser *parser, GqlElementType *element, HTAB *declarations)
{
	parse_node_type_labels(parser, &element->labels, &element->key_labels);
	if (element->name == NULL && element->labels == NIL && parser->token != '{')
		parse_error(parser, ERRCODE_SYNTAX_ERROR,
					"an anonymous GQL node type phrase requires labels or a property declaration");
	if (parser->token == '{')
		parse_property_types(parser, element, declarations);
	if (keyword(parser, "AS"))
	{
		next_token(parser);
		element->alias = identifier(parser);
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
	if (!label_or_property_token(&lookahead))
		return false;
	if (!type_label_keyword(&lookahead))
		return true;

	/* With two label keywords, the first can be a name and the second an introducer. */
	next_token(&lookahead);
	if (!keyword(&lookahead, "CONNECTING"))
		return !label_or_property_token(&lookahead);
	next_token(&lookahead);
	return lookahead.token == '(';
}

static void
parse_edge_type_filler(GqlParser *parser, GqlElementType *element, HTAB *declarations)
{
	element->labels = parse_optional_type_labels(parser, false);
	if (type_implication(parser))
	{
		List	   *implied;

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
	left = identifier(parser);
	incoming = parser->token == TOKEN_LEFT_ARROW;
	if (incoming || parser->token == TOKEN_RIGHT_ARROW)
		next_token(parser);
	else
		expect_keyword(parser, "TO");
	right = identifier(parser);
	expect_token(parser, ')');
	element->source.name = incoming ? right : left;
	element->target.name = incoming ? left : right;
}

static bool
parse_element_type_pattern(GqlParser *parser, GqlElementType *element,
						   bool edge_prefix, HTAB *declarations)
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
		parse_property_types(parser, element, declarations);
	expect_token(parser, ')');
	edge = edge_prefix || starts_edge(parser);
	if (edge)
	{
		bool		incoming = parser->token == TOKEN_LEFT_ARROW;
		GqlEndpointType right = {0};

		if ((!edge_prefix && element->name != NULL) ||
			(left.name != NULL && (left.labels != NIL || left.has_implication)))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"an edge endpoint cannot declare a GQL node type");
		if (has_properties)
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"a GQL edge endpoint cannot declare properties");
		expect_token(parser, incoming ? TOKEN_LEFT_ARROW : '-');
		expect_token(parser, '[');
		parse_edge_type_filler(parser, element, declarations);
		expect_token(parser, ']');
		expect_token(parser, incoming ? '-' : TOKEN_RIGHT_ARROW);
		expect_token(parser, '(');
		right.name = parse_optional_node_type_reference(parser, false);
		if (right.name == NULL)
			right.has_implication = parse_node_type_labels(parser, &right.labels, &right.key_labels);
		else if (type_implication(parser))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"an edge endpoint cannot declare a GQL node type");
		if (right.has_implication && parser->token == '{')
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"a GQL edge endpoint cannot declare properties");
		expect_token(parser, ')');
		element->source = incoming ? right : left;
		element->target = incoming ? left : right;
	}
	else
	{
		if (!left.has_implication && left.labels == NIL && keyword(&filler, "IMPLIES"))
			parse_error(&filler, ERRCODE_SYNTAX_ERROR,
						"use => for an anonymous GQL label implication");
		element->alias = left.name;
		element->labels = left.labels;
		element->key_labels = left.key_labels;
	}
	return edge;
}

static void
parse_inline_graph_type(GqlParser *parser, GqlGraphDdl *ddl)
{
	HASHCTL		ctl = {0};
	HTAB	   *declarations;
	int			ntypes = 0;
	ListCell   *cell;

	expect_token(parser, '{');
	if (parser->token == '}')
	{
		next_token(parser);
		return;
	}

	ctl.keysize = NAMEDATALEN;
	ctl.entrysize = sizeof(GqlPropertyDeclaration);
	ctl.hcxt = CurrentMemoryContext;
	declarations = hash_create("GQL property declarations", 32, &ctl,
							   HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);

	for (;;)
	{
		GqlElementType *element;
		List	  **types;
		bool		edge;
		bool		directed;
		bool		edge_prefix;
		bool		node_prefix;

		if (++ntypes > GQL_DDL_MAX_TYPES)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
						"too many element types in a GQL graph type");
		element = palloc0(sizeof(GqlElementType));
		if (keyword(parser, "UNDIRECTED"))
			parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
						"undirected GQL edge types are not supported");
		directed = keyword(parser, "DIRECTED");
		if (directed)
			next_token(parser);
		edge_prefix = keyword(parser, "EDGE") || keyword(parser, "RELATIONSHIP");
		node_prefix = keyword(parser, "NODE") || keyword(parser, "VERTEX");
		if (directed && !edge_prefix)
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected EDGE or RELATIONSHIP after DIRECTED");
		if (edge_prefix || node_prefix)
		{
			next_token(parser);
			if (keyword(parser, "TYPE"))
			{
				GqlParser	lookahead = *parser;

				/* TYPE is optional and can still be a pattern's name. */
				next_token(&lookahead);
				if (lookahead.token == TOKEN_IDENTIFIER ||
					((node_prefix || directed) &&
					 (lookahead.token == ':' || lookahead.token == TOKEN_IMPLIES)) ||
					(node_prefix && (lookahead.token == '{' || lookahead.token == ',' ||
									 lookahead.token == '}')))
					*parser = lookahead;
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
				!(directed && starts_anonymous_edge_phrase(parser)))
				element->name = identifier(parser);
		}
		if (node_prefix && parser->token != '(')
		{
			parse_node_type_phrase(parser, element, declarations);
			edge = false;
		}
		else if (directed && parser->token != '(')
		{
			parse_edge_type_phrase(parser, element, declarations);
			edge = true;
		}
		else
			edge = parse_element_type_pattern(parser, element, edge_prefix, declarations);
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
		}
		*types = lappend(*types, element);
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
			if (!same_type_labels(prior->labels, edge->labels))
				continue;
			if (endpoint_types_overlap(&prior->source, &edge->source) &&
				endpoint_types_overlap(&prior->target, &edge->target))
				parse_error(parser, ERRCODE_DUPLICATE_OBJECT,
							"overlapping endpoint pairs for a GQL edge label");
			if (!same_property_shape(prior->properties, edge->properties))
				parse_error(parser, ERRCODE_DATATYPE_MISMATCH,
							"declarations of a GQL edge label must share one property shape");
			prior->variant = foreach_current_index(previous) + 1;
			edge->variant = foreach_current_index(cell) + 1;
			edge->alternative = true;
		}
	}
	hash_destroy(declarations);
}

static void
parse_graph_type_name(GqlParser *parser, GqlGraphTypeName *type)
{
	const char *name = identifier(parser);

	if (parser->token == '.')
	{
		next_token(parser);
		type->schema = name;
		type->name = identifier(parser);
	}
	else
	{
		type->schema = "public";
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

static const char *
parse_like_graph(GqlParser *parser)
{
	GqlParser	lookahead = *parser;

	if (!keyword(&lookahead, "LIKE"))
		return NULL;
	next_token(&lookahead);
	if (lookahead.token != TOKEN_IDENTIFIER)
		return NULL;
	*parser = lookahead;
	return identifier(parser);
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
	ddl->name = identifier(parser);
	ddl->like_graph = parse_like_graph(parser);
	if (ddl->like_graph != NULL)
	{
		ddl->kind = GQL_CREATE_GRAPH_LIKE;
		return;
	}
	if (parser->token == TOKEN_TYPED || keyword(parser, "TYPED"))
		next_token(parser);
	if (keyword(parser, "ANY"))
	{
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
		ddl->kind = GQL_CREATE_CLOSED_GRAPH;
		parse_inline_graph_type(parser, ddl);
	}
	else if (parser->token == TOKEN_IDENTIFIER)
	{
		ddl->kind = GQL_CREATE_GRAPH_OF_TYPE;
		parse_graph_type_name(parser, &ddl->type);
	}
	else
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"CREATE GRAPH requires ANY or a GQL graph type");
}

GqlGraphDdl *
gql_parse_graph_ddl(const char *source)
{
	GqlParser	parser = {0};
	GqlGraphDdl *ddl = palloc0(sizeof(GqlGraphDdl));
	bool		create;
	bool		graph_type;

	parser.source = parser.cursor = source;
	next_token(&parser);
	create = keyword(&parser, "CREATE");
	if (!create && !keyword(&parser, "DROP"))
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"gql.execute_ddl supports creating and dropping graphs and graph types");
	next_token(&parser);
	if (create && keyword(&parser, "OR"))
	{
		next_token(&parser);
		expect_keyword(&parser, "REPLACE");
		ddl->replace = true;
	}
	if (keyword(&parser, "PROPERTY"))
		next_token(&parser);
	expect_keyword(&parser, "GRAPH");
	graph_type = keyword(&parser, "TYPE");
	if (graph_type)
		next_token(&parser);
	ddl->conditional = parse_ddl_condition(&parser, create);
	if (ddl->replace && ddl->conditional)
		parse_error(&parser, ERRCODE_SYNTAX_ERROR, "GQL OR REPLACE cannot be combined with IF NOT EXISTS");
	if (graph_type)
	{
		parse_graph_type_name(&parser, &ddl->type);
		ddl->kind = create ? GQL_CREATE_GRAPH_TYPE : GQL_DROP_GRAPH_TYPE;
		if (create)
			parse_create_graph_type(&parser, ddl);
	}
	else if (!create)
	{
		ddl->name = identifier(&parser);
		ddl->kind = GQL_DROP_GRAPH;
	}
	else
		parse_create_graph(&parser, ddl);
	if (parser.token == ';')
		next_token(&parser);
	if (parser.token != TOKEN_END)
		parse_error(&parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"trailing clauses or multiple GQL statements are not implemented");
	return ddl;
}
