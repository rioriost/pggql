/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_TOKEN_CHECKS_H
#define PG_GQL_TOKEN_CHECKS_H

/* Keyword recognition, clause boundaries and bounded token lookahead. */

// codeql[cpp/commented-out-code]
/*@ predicate keyword_is{L}(GqlParser *p, integer id) =
        p->token == TOKEN_IDENTIFIER && property_name_cmp(p->text,keyword_text(id)) == 0; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(word); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_IDENTIFIER && property_name_cmp(parser->text,word) == 0; // @{
*/
static bool
keyword(const GqlParser *parser, const char *word)
{
	return parser->token == TOKEN_IDENTIFIER && pg_strcasecmp(parser->text, word) == 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures keyword_is(parser,WP_KW_WALK) ==> \result == GQL_PATH_WALK; // @{
    ensures !keyword_is(parser,WP_KW_WALK) && keyword_is(parser,WP_KW_TRAIL) ==> \result == GQL_PATH_TRAIL; // @{
    ensures !keyword_is(parser,WP_KW_WALK) && !keyword_is(parser,WP_KW_TRAIL) &&
            keyword_is(parser,WP_KW_SIMPLE) ==> \result == GQL_PATH_SIMPLE; // @{
    ensures !keyword_is(parser,WP_KW_WALK) && !keyword_is(parser,WP_KW_TRAIL) &&
            !keyword_is(parser,WP_KW_SIMPLE) && keyword_is(parser,WP_KW_ACYCLIC) ==> \result == GQL_PATH_ACYCLIC; // @{
    ensures \result == GQL_PATH_UNSPECIFIED <==> !keyword_is(parser,WP_KW_WALK) &&
            !keyword_is(parser,WP_KW_TRAIL) && !keyword_is(parser,WP_KW_SIMPLE) && !keyword_is(parser,WP_KW_ACYCLIC); // @{
*/
static GqlPathMode
path_mode_token(GqlParser *parser)
{
	if (keyword(parser, GQL_TOKEN_WORD(WALK)))
		return GQL_PATH_WALK;
	if (keyword(parser, GQL_TOKEN_WORD(TRAIL)))
		return GQL_PATH_TRAIL;
	if (keyword(parser, GQL_TOKEN_WORD(SIMPLE)))
		return GQL_PATH_SIMPLE;
	if (keyword(parser, GQL_TOKEN_WORD(ACYCLIC)))
		return GQL_PATH_ACYCLIC;
	return GQL_PATH_UNSPECIFIED;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures \result <==> keyword_is(parser,WP_KW_ORDER) || keyword_is(parser,WP_KW_OFFSET) ||
            keyword_is(parser,WP_KW_SKIP) || keyword_is(parser,WP_KW_LIMIT); // @{
*/
static bool
starts_page_clause(GqlParser *parser)
{
	return keyword(parser, GQL_TOKEN_WORD(ORDER)) || keyword(parser, GQL_TOKEN_WORD(OFFSET)) ||
		keyword(parser, GQL_TOKEN_WORD(SKIP)) || keyword(parser, GQL_TOKEN_WORD(LIMIT));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures \result <==> keyword_is(parser,WP_KW_INSERT) || keyword_is(parser,WP_KW_SET) || keyword_is(parser,WP_KW_REMOVE) ||
            keyword_is(parser,WP_KW_DELETE) || keyword_is(parser,WP_KW_DETACH) || keyword_is(parser,WP_KW_NODETACH); // @{
*/
static bool
starts_primitive_data_modifying_statement(GqlParser *parser)
{
	return keyword(parser, GQL_TOKEN_WORD(INSERT)) || keyword(parser, GQL_TOKEN_WORD(SET)) ||
		keyword(parser, GQL_TOKEN_WORD(REMOVE)) || keyword(parser, GQL_TOKEN_WORD(DELETE)) ||
		keyword(parser, GQL_TOKEN_WORD(DETACH)) || keyword(parser, GQL_TOKEN_WORD(NODETACH));
}

/* A request may carry a paged, quantified input into the next MATCH.
 * A final page feeding RETURN requires a fixed, non-selective input. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    requires \valid_read(query); // @{
    assigns \nothing; // @{
    ensures \result <==> ((keyword_is(parser,WP_KW_MATCH) || keyword_is(parser,WP_KW_OPTIONAL)) &&
            parser->request_syntax) || (!query->quantified && !query->has_path_selection &&
            (keyword_is(parser,WP_KW_MATCH) || keyword_is(parser,WP_KW_OPTIONAL) || keyword_is(parser,WP_KW_RETURN))); // @{
*/
static bool
allows_successive_match_pages(GqlParser *parser, const GqlQuery *query)
{
	bool		next_match = keyword(parser, GQL_TOKEN_WORD(MATCH)) || keyword(parser, GQL_TOKEN_WORD(OPTIONAL));

	if (next_match && parser->request_syntax)
		return true;
	if (!next_match && !keyword(parser, GQL_TOKEN_WORD(RETURN)))
		return false;
	return !query->quantified && !gql_has_path_selection(query);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures \result <==> (parser->request_syntax || parser->flags != \null) && keyword_is(parser,WP_KW_SESSION); // @{
*/
static bool
starts_session_command(GqlParser *parser)
{
	return (parser->request_syntax || parser->flags != NULL) && keyword(parser, GQL_TOKEN_WORD(SESSION));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == '{' ||
            keyword_is(parser,WP_KW_ORDER) || keyword_is(parser,WP_KW_OFFSET) ||
            keyword_is(parser,WP_KW_SKIP) || keyword_is(parser,WP_KW_LIMIT) ||
            keyword_is(parser,WP_KW_RETURN) || keyword_is(parser,WP_KW_FINISH) ||
            keyword_is(parser,WP_KW_MATCH) || keyword_is(parser,WP_KW_OPTIONAL) ||
            keyword_is(parser,WP_KW_SELECT) || keyword_is(parser,WP_KW_USE) ||
            keyword_is(parser,WP_KW_FILTER) || keyword_is(parser,WP_KW_LET) ||
            keyword_is(parser,WP_KW_FOR) || keyword_is(parser,WP_KW_CALL) || keyword_is(parser,WP_KW_AT); // @{
*/
static bool
starts_linear_query(GqlParser *parser)
{
	return parser->token == '{' || starts_page_clause(parser) ||
		keyword(parser, GQL_TOKEN_WORD(RETURN)) || keyword(parser, GQL_TOKEN_WORD(FINISH)) ||
		keyword(parser, GQL_TOKEN_WORD(MATCH)) || keyword(parser, GQL_TOKEN_WORD(OPTIONAL)) ||
		keyword(parser, GQL_TOKEN_WORD(SELECT)) || keyword(parser, GQL_TOKEN_WORD(USE)) ||
		keyword(parser, GQL_TOKEN_WORD(FILTER)) || keyword(parser, GQL_TOKEN_WORD(LET)) ||
		keyword(parser, GQL_TOKEN_WORD(FOR)) || keyword(parser, GQL_TOKEN_WORD(CALL)) ||
		keyword(parser, GQL_TOKEN_WORD(AT));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures \result <==> keyword_is(parser,WP_KW_CREATE) || keyword_is(parser,WP_KW_DROP); // @{
*/
static bool
starts_graph_ddl(GqlParser *parser)
{
	return keyword(parser, GQL_TOKEN_WORD(CREATE)) || keyword(parser, GQL_TOKEN_WORD(DROP));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures \result <==> keyword_is(parser,WP_KW_LABEL) || keyword_is(parser,WP_KW_LABELS) || keyword_is(parser,WP_KW_IS); // @{
*/
static bool
type_label_keyword(GqlParser *parser)
{
	return keyword(parser, GQL_TOKEN_WORD(LABEL)) || keyword(parser, GQL_TOKEN_WORD(LABELS)) || keyword(parser, GQL_TOKEN_WORD(IS));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_IMPLIES || keyword_is(parser,WP_KW_IMPLIES); // @{
*/
static bool
type_implication(GqlParser *parser)
{
	return parser->token == TOKEN_IMPLIES || keyword(parser, GQL_TOKEN_WORD(IMPLIES));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == ':' || keyword_is(parser,WP_KW_LABEL) ||
            keyword_is(parser,WP_KW_LABELS) || keyword_is(parser,WP_KW_IS); // @{
*/
static bool
starts_type_labels(GqlParser *parser)
{
	return parser->token == ':' || type_label_keyword(parser);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser) && parser->flags == \null; // @{
    assigns \nothing; // @{
    ensures \result <==> (parser->token == TOKEN_IDENTIFIER || parser->token == TOKEN_DELIMITED_IDENTIFIER ||
            parser->token == TOKEN_DOUBLE_QUOTED) && next_nonseparator(parser->cursor) == next; // @{
*/
static bool
name_followed_by(const GqlParser *parser, char next)
{
	return name_token(parser) &&
		*skip_separators(parser) == next;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser) && parser->flags == \null; // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_IDENTIFIER && next_nonseparator(parser->cursor) == '('; // @{
*/
static bool
regular_function_token(const GqlParser *parser)
{
	return parser->token == TOKEN_IDENTIFIER && name_followed_by(parser, '(');
}

// codeql[cpp/commented-out-code]
/*@ predicate scanned_word{L}(char *at, integer path, integer id) =
        scanned_kind(at,path) == TOKEN_IDENTIFIER && property_name_cmp(scanned_text(at,path),keyword_text(id)) == 0; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid(parser) && parser->flags == \null; // @{
    assigns parser->start,parser->cursor,parser->text \from parser,*parser; // @{
    assigns parser->token,parser->quoted_length; // @{
    ensures \old(parser->token) == token; // @{
    ensures parser->cursor == scanned_end(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->token == scanned_kind(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->text == scanned_text(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
*/
static void
expect_token(GqlParser *parser, int token)
{
	if (parser->token != token)
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "unexpected GQL token");
	next_token(parser);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    requires parser->flags == \null; // @{
    requires valid_read_string(word); // @{
    assigns parser->start,parser->cursor,parser->text \from parser,*parser; // @{
    assigns parser->token,parser->quoted_length; // @{
    ensures \old(parser->token) == TOKEN_IDENTIFIER; // @{
    ensures \old(property_name_cmp(parser->text,word)) == 0; // @{
    ensures parser->cursor == scanned_end(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->token == scanned_kind(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->text == scanned_text(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
*/
static void
expect_keyword(GqlParser *parser, const char *word)
{
	if (!keyword(parser, word))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL clause keyword");
	next_token(parser);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(parser) && parser->flags == \null; // @{
    assigns parser->start,parser->cursor,parser->text \from parser,*parser; // @{
    assigns parser->token,parser->quoted_length; // @{
    ensures parser->cursor == scanned_end(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->token == scanned_kind(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->text == scanned_text(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    ensures !keyword_is(parser,WP_KW_NOT); // @{
*/
static void
consume_logical_not(GqlParser *parser)
{
	next_token(parser);
	if (keyword(parser, GQL_TOKEN_WORD(NOT)))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "only one NOT is allowed per GQL Boolean factor");
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    requires parser->flags == \null; // @{
    requires valid_read_string(singular) && valid_read_string(plural); // @{
    assigns parser->start,parser->cursor,parser->text \from parser,*parser; // @{
    assigns parser->token,parser->quoted_length; // @{
    ensures \result <==> \old(parser->token == TOKEN_IDENTIFIER && next_nonseparator(parser->cursor) != '=' &&
            (property_name_cmp(parser->text,singular) == 0 || property_name_cmp(parser->text,plural) == 0)); // @{
    ensures !\result ==> parser->token == \old(parser->token) && parser->cursor == \old(parser->cursor) &&
            parser->text == \old(parser->text); // @{
    ensures \result ==> parser->token == scanned_kind(\old(parser->cursor),\old(parser->in_path_expression)) &&
            parser->cursor == scanned_end(\old(parser->cursor),\old(parser->in_path_expression)) && parser->text == scanned_text(\old(parser->cursor),\old(parser->in_path_expression)); // @{
*/
static bool
accept_path_prefix_noun(GqlParser *parser, const char *singular, const char *plural)
{
	if ((!keyword(parser, singular) && !keyword(parser, plural)) ||
		name_followed_by(parser, '='))
		return false;
	next_token(parser);
	return true;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(parser); // @{
    requires parser->token == TOKEN_IDENTIFIER ==> valid_read_string(parser->text); // @{
    requires parser->flags == \null; // @{
    assigns parser->start,parser->cursor,parser->text \from parser,*parser; // @{
    assigns parser->token,parser->quoted_length; // @{
    ensures \old(keyword_is(parser,WP_KW_OPTIONAL)); // @{
    ensures \result == '}' <==> scanned_kind(\old(parser->cursor),\old(parser->in_path_expression)) == '{'; // @{
    ensures \result == ')' <==> scanned_kind(\old(parser->cursor),\old(parser->in_path_expression)) == '('; // @{
    ensures \result == 0 || \result == '}' || \result == ')'; // @{
    ensures \result != 0 ==> keyword_is(parser,WP_KW_MATCH) || keyword_is(parser,WP_KW_OPTIONAL); // @{
    ensures \result == 0 ==> parser->cursor == scanned_end(\old(parser->cursor),\old(parser->in_path_expression)) &&
            parser->token == scanned_kind(\old(parser->cursor),\old(parser->in_path_expression)); // @{
    ensures \result != 0 ==> parser->cursor == scanned_end(scanned_end(\old(parser->cursor),\old(parser->in_path_expression)),\old(parser->in_path_expression)); // @{
*/
static char
parse_optional_match_prefix(GqlParser *parser)
{
	const char *start = parser->start;

	expect_keyword(parser, GQL_TOKEN_WORD(OPTIONAL));
	if (parser->token == '{' || parser->token == '(')
	{
		char		close_tok = parser->token == '{' ? '}' : ')';

		flag_feature(parser, "GQ21", start);
		next_token(parser);
		if (!keyword(parser, GQL_TOKEN_WORD(MATCH)) && !keyword(parser, GQL_TOKEN_WORD(OPTIONAL)))
			parse_error(parser, ERRCODE_SYNTAX_ERROR, "expected a GQL match statement in OPTIONAL block");
		return close_tok;
	}
	return '\0';
}

/* IS [NOT] LABELED requires an element variable even when its spelling
 * would otherwise be ambiguous with a double-quoted string literal. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(next); // @{
    requires next->token == TOKEN_IDENTIFIER ==> valid_read_string(next->text); // @{
    requires next->flags == \null; // @{
    requires \valid(negated) && \separated(next,negated); // @{
    assigns next->start,next->cursor,next->text \from next,*next; // @{
    assigns next->token,next->quoted_length; // @{
    assigns *negated; // @{
    ensures !\old(keyword_is(next,WP_KW_IS)) ==> !\result && *negated == \old(*negated) &&
            next->token == \old(next->token) && next->cursor == \old(next->cursor); // @{
    ensures \old(keyword_is(next,WP_KW_IS)) ==> (*negated <==> scanned_word(\old(next->cursor),\old(next->in_path_expression),WP_KW_NOT)); // @{
    ensures \old(keyword_is(next,WP_KW_IS)) ==> (\result <==> keyword_is(next,WP_KW_LABELED)); // @{
    ensures \old(keyword_is(next,WP_KW_IS)) ==> next->cursor == (*negated ?
            scanned_end(scanned_end(\old(next->cursor),\old(next->in_path_expression)),\old(next->in_path_expression)) : scanned_end(\old(next->cursor),\old(next->in_path_expression))); // @{
*/
static bool
scan_labeled_keyword(GqlParser *next, bool *negated)
{
	if (!keyword(next, GQL_TOKEN_WORD(IS)))
		return false;
	next_token(next);
	*negated = keyword(next, GQL_TOKEN_WORD(NOT));
	if (*negated)
		next_token(next);
	return keyword(next, GQL_TOKEN_WORD(LABELED));
}

#endif
