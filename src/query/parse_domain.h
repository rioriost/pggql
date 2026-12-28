/* SPDX-License-Identifier: MIT */

/* Private parser state and pure grammar decisions. Include after query.h. */
#ifndef PG_GQL_PARSE_DOMAIN_H
#define PG_GQL_PARSE_DOMAIN_H

/* §3.9.7. Zero supplies no evidence (bare NULL or unresolved input).
 * A mixture is sticky. Exact and approximate numbers share one order. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures a == 0 ==> \result == b; // @{
    ensures b == 0 || a == b ==> \result == a; // @{
    ensures ((a == GQL_TYPED_DEC && b == GQL_TYPED_FLOAT) ||
             (a == GQL_TYPED_FLOAT && b == GQL_TYPED_DEC)) ==> \result == GQL_TYPED_DEC; // @{
    ensures a != 0 && b != 0 && a != b &&
            !(a == GQL_TYPED_DEC && b == GQL_TYPED_FLOAT) &&
            !(a == GQL_TYPED_FLOAT && b == GQL_TYPED_DEC) ==> \result == GQL_TYPED_ANY; // @{
*/
static inline uint32
gql_merge_sort_family(uint32 a, uint32 b)
{
	if (!a)
		return b;
	if (!b || a == b)
		return a;
	if ((a == GQL_TYPED_DEC && b == GQL_TYPED_FLOAT) ||
		(a == GQL_TYPED_FLOAT && b == GQL_TYPED_DEC))
		return GQL_TYPED_DEC;
	return GQL_TYPED_ANY;
}

enum
{
	TOKEN_END = 256,
	TOKEN_IDENTIFIER,
	TOKEN_DELIMITED_IDENTIFIER,
	TOKEN_STRING,
	TOKEN_BYTE_STRING,
	TOKEN_DOUBLE_QUOTED,
	TOKEN_NUMBER,
	TOKEN_EXTENDED_INTEGER,
	TOKEN_APPROX_NUMBER,
	TOKEN_PARAMETER,
	TOKEN_RIGHT_ARROW,
	TOKEN_LEFT_ARROW,
	TOKEN_BOTH_ARROWS,
	TOKEN_MINUS_BRACKET,
	TOKEN_LEFT_ARROW_BRACKET,
	TOKEN_BRACKET_MINUS,
	TOKEN_BRACKET_RIGHT_ARROW,
	TOKEN_TILDE_LEFT_BRACKET,
	TOKEN_LEFT_ARROW_TILDE_BRACKET,
	TOKEN_BRACKET_TILDE,
	TOKEN_BRACKET_TILDE_RIGHT_ARROW,
	TOKEN_LEFT_ARROW_TILDE,
	TOKEN_TILDE_RIGHT_ARROW,
	TOKEN_MINUS_SLASH,
	TOKEN_LEFT_MINUS_SLASH,
	TOKEN_TILDE_SLASH,
	TOKEN_LEFT_TILDE_SLASH,
	TOKEN_PIPE_PLUS_PIPE,
	TOKEN_TILDE_MATCH_EDGE,
	TOKEN_NOT_EQUAL,
	TOKEN_LESS_EQUAL,
	TOKEN_GREATER_EQUAL,
	TOKEN_IMPLIES,
	TOKEN_TYPED,
	TOKEN_CONCAT,
	TOKEN_DOUBLE_PERIOD
};

typedef struct GqlFlagBindingScope
{
	const struct GqlFlagBindingScope *outer;
	const GqlQuery *query;
	int			first_path;		/* First whole-path declaration, plus one. */
	const GqlPredicate *condition; /* Completed graph WHERE, excluding inline predicates. */
	int			working_end;
	int			end;
} GqlFlagBindingScope;

typedef struct GqlFlagQueryScope
{
	GqlQuery   *query;
	const GqlFlagBindingScope *outer;
	GqlFlagBindingScope *clause;
	int			first_path;
	const char *first_match_start;
	List	   *group_aggregates;
	List	   *predicate_groups;
	bool		ordinary_value;
} GqlFlagQueryScope;

typedef struct GqlQuotedMatchScope
{
	const GqlQuery *query;
	char	   *element_name;
	uint32		element_family;
	const struct GqlQuotedMatchScope *outer;
} GqlQuotedMatchScope;

typedef struct GqlYieldInputScope
{
	const GqlQuery *query;
	const List *imports;
	const char *element;
	const struct GqlYieldInputScope *outer;
} GqlYieldInputScope;

typedef struct GqlParser
{
	const char **table_marker;	/* Shared by subqueries and parser snapshots. */
	const char *source;
	const char *cursor;
	const char *start;
	int		   *source_positions;
	int			token;
	char	   *text;
	int			quoted_length;
	int			nfilters;
	int			nlabel_terms;
	int			nshared_nodes;
	const GqlValueType *page_result;	/* Shared immutable §14.9 result. */
	int			nwrite_terms;
	int			nscalar_terms;
	int			nresult_terms;
	int			nexists;
	int			norder_ref_restrictions;	/* Written DISTINCT and aggregate occurrences. */
	int			ngroup_clauses;	/* Written GROUP BY occurrences. */
	bool		write_uses_match;
	bool		where_truth_test;
	bool		match_property_map;
	bool		in_path_expression;
	bool		inside_aggregate;
	bool		folded_predicate_terms;
	bool		request_syntax;
	bool		request_limits;	/* Only the request parser owns query resource limits. */
	bool		numeric_cast;	/* Parse a character value using the literal grammar. */
	bool		wide_result_arms;
	bool		last_match_has_yield;
	int			exists_depth;
	int			nexists_predicates;
	int			nyield_hidden;
	MemoryContext numeric_scratch;
	Jsonb	   *json_parameters;
	HTAB	   *bound_parameters;
	HTAB	  **null_parameters;	/* Shared by all nested scopes of one request. */
	List	  **flags;
	const GqlQuery *graph_flag_query;	/* Ambient root or EXISTS for conditional GA04. */
	const GqlQuery *match_flag_query;
	List	   *flag_match_headings;
	List	   *flag_exists_headings;
	List	   *ordinary_aggregates;
	List	   *flag_path_conditions;
	GqlFlagQueryScope flag_scope;
	List	   *flag_path_comparisons;
	List	   *flag_path_joins;
	List	   *flag_inherited_star_sort_keys;
	List	   *flag_group_alias_queries;
	const GqlQuotedMatchScope *quoted_match_scope;
	const GqlYieldInputScope *yield_input_scope;
	struct GqlYieldSelectScope *yield_select_scope;
	List	   *let_bindings;
	List	  **let_inputs;		/* ordinary expressions before LET expansion */
	List	   *pattern_let_names;
	List	  **pattern_let_references;
	List	   *defined_procedures;
	List	   *table_vars;
	const char *for_table_var;
	const char *first_graph_name;
} GqlParser;

typedef enum GqlScalarContext
{
	GQL_SCALAR_RESULT,
	GQL_SCALAR_RETURN_ORDER,
	GQL_SCALAR_INPUT_ORDER,
	GQL_SCALAR_PROJECTION,
	GQL_SCALAR_RETURN,
	GQL_SCALAR_HAVING,
	GQL_SCALAR_WRITE,
	GQL_SCALAR_GROUP_OPERAND,
	GQL_SCALAR_WHERE_OPERAND,
	GQL_SCALAR_INLINE_OPERAND
} GqlScalarContext;

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_NUMBER || parser->token == TOKEN_APPROX_NUMBER || // @{
            parser->token == TOKEN_EXTENDED_INTEGER; // @{
*/
static bool
numeric_token(const GqlParser *parser)
{
	return parser->token == TOKEN_NUMBER || parser->token == TOKEN_EXTENDED_INTEGER ||
		parser->token == TOKEN_APPROX_NUMBER;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_DELIMITED_IDENTIFIER || parser->token == TOKEN_DOUBLE_QUOTED || // @{
            parser->token == TOKEN_IDENTIFIER; // @{
*/
static bool
name_token(const GqlParser *parser)
{
	return parser->token == TOKEN_IDENTIFIER || parser->token == TOKEN_DELIMITED_IDENTIFIER ||
		parser->token == TOKEN_DOUBLE_QUOTED;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_STRING || parser->token == TOKEN_DOUBLE_QUOTED; // @{
*/
static bool
string_token(const GqlParser *parser)
{
	return parser->token == TOKEN_STRING || parser->token == TOKEN_DOUBLE_QUOTED;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> token == TOKEN_IDENTIFIER || token == TOKEN_PARAMETER || // @{
            token == TOKEN_BYTE_STRING || token == TOKEN_NUMBER || // @{
            token == TOKEN_APPROX_NUMBER || token == TOKEN_EXTENDED_INTEGER; // @{
*/
static bool
non_delimiter_token(int token)
{
	return token == TOKEN_IDENTIFIER || token == TOKEN_PARAMETER ||
		token == TOKEN_NUMBER || token == TOKEN_EXTENDED_INTEGER ||
		token == TOKEN_APPROX_NUMBER || token == TOKEN_BYTE_STRING;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> c == 34 || c == 39 || c == 96; // @{
*/
static bool
quoted_sequence_delimiter(char c)
{
	return c == '`' || c == '\'' || c == '"';
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> token == '<' || token == '>' || // @{
            token == '=' || token == TOKEN_LESS_EQUAL || // @{
            token == TOKEN_GREATER_EQUAL || token == TOKEN_NOT_EQUAL || // @{
            token == TOKEN_LEFT_ARROW; // @{
*/
static bool
comparison_token(int token)
{
	return token == '=' || token == TOKEN_NOT_EQUAL || token == '<' || token == TOKEN_LEFT_ARROW ||
		token == TOKEN_LESS_EQUAL || token == '>' || token == TOKEN_GREATER_EQUAL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(labels); // @{
    assigns \nothing; // @{
    ensures \result <==> labels->expr != \null || labels->names != \null; // @{
*/
static bool
has_parsed_label_filter(const GqlLabelFilter *labels)
{
	return labels->expr != NULL || labels->names != NIL;
}

/* §19.8–10. These predicate suffixes require a bare element variable. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(input); // @{
    requires input->kind == GQL_SCALAR_REFERENCE ==> \valid_read(input->reference); // @{
    assigns \nothing; // @{
    ensures \result <==> input->kind == GQL_SCALAR_REFERENCE && // @{
            input->reference->kind == GQL_EXPR_VARIABLE && !input->nested_value_expression; // @{
*/
static bool
element_predicate_operand(const GqlScalarExpr *input)
{
	return input->kind == GQL_SCALAR_REFERENCE &&
		input->reference->kind == GQL_EXPR_VARIABLE && !input->nested_value_expression;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(operand); // @{
    requires operand->kind == GQL_SCALAR_REFERENCE ==> \valid_read(operand->reference); // @{
    assigns \nothing; // @{
    ensures \result <==> operand->nested_value_expression || // @{
            (operand->kind == GQL_SCALAR_LITERAL && first_token != '-') || // @{
            (operand->kind == GQL_SCALAR_REFERENCE && // @{
             operand->reference->kind != GQL_EXPR_EXISTS && // @{
             operand->reference->kind != GQL_EXPR_LABELED && // @{
             operand->reference->kind != GQL_EXPR_PATH_LENGTH && // @{
             operand->reference->kind != GQL_EXPR_PATH_ELEMENTS) || // @{
            operand->kind == GQL_SCALAR_PROPERTY || operand->kind == GQL_SCALAR_CAST || // @{
            operand->kind == GQL_SCALAR_CASE || operand->kind == GQL_SCALAR_SIMPLE_CASE || // @{
            operand->kind == GQL_SCALAR_COALESCE || operand->kind == GQL_SCALAR_NULLIF; // @{
*/
static bool
is_value_expression_primary(const GqlScalarExpr *operand, int first_token)
{
	if (operand->nested_value_expression)
		return true;

	switch (operand->kind)
	{
		case GQL_SCALAR_LITERAL:
			/* WHERE can fold a leading minus into the literal. */
			return first_token != '-';
		case GQL_SCALAR_REFERENCE:
			return operand->reference->kind != GQL_EXPR_PATH_LENGTH &&
				operand->reference->kind != GQL_EXPR_PATH_ELEMENTS &&
				operand->reference->kind != GQL_EXPR_EXISTS &&
				operand->reference->kind != GQL_EXPR_LABELED;
		case GQL_SCALAR_PROPERTY:
		case GQL_SCALAR_CAST:
		case GQL_SCALAR_CASE:
		case GQL_SCALAR_SIMPLE_CASE:
		case GQL_SCALAR_COALESCE:
		case GQL_SCALAR_NULLIF:
			return true;
		default:
			return false;
	}
}

/* A sort applied to the incoming bindings and a terminal sort on
 * projected items have different expression and aggregate scopes. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> context == GQL_SCALAR_INLINE_OPERAND || context == GQL_SCALAR_WHERE_OPERAND; // @{
*/
static bool
scalar_predicate_context(GqlScalarContext context)
{
	return context == GQL_SCALAR_WHERE_OPERAND || context == GQL_SCALAR_INLINE_OPERAND;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> context == GQL_SCALAR_PROJECTION || context == GQL_SCALAR_RETURN; // @{
*/
static bool
scalar_projection_context(GqlScalarContext context)
{
	return context == GQL_SCALAR_PROJECTION || context == GQL_SCALAR_RETURN;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> context == GQL_SCALAR_RESULT || context == GQL_SCALAR_INPUT_ORDER || // @{
            context == GQL_SCALAR_RETURN_ORDER || context == GQL_SCALAR_RETURN || // @{
            context == GQL_SCALAR_PROJECTION; // @{
*/
static bool
scalar_result_context(GqlScalarContext context)
{
	return context == GQL_SCALAR_RESULT || context == GQL_SCALAR_RETURN_ORDER ||
		context == GQL_SCALAR_INPUT_ORDER || scalar_projection_context(context);
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> context == GQL_SCALAR_RETURN || context == GQL_SCALAR_PROJECTION || // @{
            context == GQL_SCALAR_INPUT_ORDER; // @{
*/
static bool
scalar_result_allows_exists(GqlScalarContext context)
{
	return context == GQL_SCALAR_INPUT_ORDER || scalar_projection_context(context);
}

/* §14.10 SR 4 c). Aggregate operands belong to the incoming table.
 * Other keys can see a projected name in place of an earlier LET. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> context == GQL_SCALAR_RETURN_ORDER && // @{
            !in_aggregate && (projected || flagging); // @{
*/
static inline bool
gql_keep_sort_binding(GqlScalarContext context, bool in_aggregate,
                      bool projected, bool flagging)
{
	return context == GQL_SCALAR_RETURN_ORDER && !in_aggregate &&
		(projected || flagging);
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> context == GQL_SCALAR_RETURN_ORDER; // @{
*/
static bool
terminal_sort_aggregate_syntax(GqlScalarContext context)
{
	return context == GQL_SCALAR_RETURN_ORDER;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> context == GQL_SCALAR_INPUT_ORDER; // @{
*/
static bool
input_sort_aggregate_syntax(GqlScalarContext context)
{
	return context == GQL_SCALAR_INPUT_ORDER;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->request_syntax || parser->flags != \null; // @{
*/
static bool
wide_filter_syntax(const GqlParser *parser)
{
	return parser->request_syntax || parser->flags != NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->request_syntax && // @{
            ((context == GQL_SCALAR_INLINE_OPERAND || context == GQL_SCALAR_WHERE_OPERAND) || // @{
            (parser->exists_depth > 0 && parser->wide_result_arms && // @{
             (context == GQL_SCALAR_RESULT || context == GQL_SCALAR_RETURN_ORDER || // @{
            context == GQL_SCALAR_RETURN))); // @{
*/
static bool
exists_scalar_arithmetic_source(const GqlParser *parser, GqlScalarContext context)
{
	return parser->request_syntax &&
		(scalar_predicate_context(context) ||
		 ((context == GQL_SCALAR_RETURN || context == GQL_SCALAR_RETURN_ORDER ||
		   context == GQL_SCALAR_RESULT) &&
		  parser->exists_depth > 0 && parser->wide_result_arms));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> ((context == GQL_SCALAR_INLINE_OPERAND || context == GQL_SCALAR_WHERE_OPERAND) && // @{
            (parser->request_syntax || parser->flags != \null)) || // @{
            (parser->wide_result_arms && (context == GQL_SCALAR_RESULT || context == GQL_SCALAR_INPUT_ORDER || // @{
            context == GQL_SCALAR_RETURN_ORDER || context == GQL_SCALAR_RETURN || // @{
            (parser->inside_aggregate && context == GQL_SCALAR_PROJECTION))); // @{
*/
static bool
wide_scalar_arm_syntax(const GqlParser *parser, GqlScalarContext context)
{
	return scalar_predicate_context(context) ? wide_filter_syntax(parser) :
		parser->wide_result_arms &&
		(context == GQL_SCALAR_RETURN || context == GQL_SCALAR_INPUT_ORDER ||
		 context == GQL_SCALAR_RETURN_ORDER || context == GQL_SCALAR_RESULT ||
		 (context == GQL_SCALAR_PROJECTION && parser->inside_aggregate));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_TILDE_LEFT_BRACKET || parser->token == TOKEN_LEFT_ARROW_TILDE_BRACKET; // @{
*/
static inline bool
starts_full_tilde_edge(const GqlParser *parser)
{
	return parser->token == TOKEN_TILDE_LEFT_BRACKET ||
		parser->token == TOKEN_LEFT_ARROW_TILDE_BRACKET;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_MINUS_SLASH || parser->token == TOKEN_LEFT_MINUS_SLASH || // @{
            parser->token == TOKEN_TILDE_SLASH || parser->token == TOKEN_LEFT_TILDE_SLASH; // @{
*/
static inline bool
starts_simplified_path(const GqlParser *parser)
{
	return parser->token == TOKEN_MINUS_SLASH || parser->token == TOKEN_LEFT_MINUS_SLASH ||
		parser->token == TOKEN_TILDE_SLASH || parser->token == TOKEN_LEFT_TILDE_SLASH;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_LEFT_ARROW || parser->token == TOKEN_MINUS_BRACKET || // @{
            parser->token == '-' || parser->token == TOKEN_LEFT_ARROW_BRACKET; // @{
*/
static inline bool
starts_edge(GqlParser *parser)
{
	return parser->token == TOKEN_MINUS_BRACKET || parser->token == TOKEN_LEFT_ARROW_BRACKET ||
		parser->token == '-' || parser->token == TOKEN_LEFT_ARROW;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == '+' || parser->token == '*' || // @{
            parser->token == '{'; // @{
*/
static inline bool
starts_quantifier(const GqlParser *parser)
{
	return parser->token == '{' || parser->token == '*' || parser->token == '+';
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> !parser->request_syntax && parser->flags == \null; // @{
*/
static inline bool
wrappers_count_toward_nesting(const GqlParser *parser)
{
	/* Only the legacy SQL bridge charges iterative braces to the recursion limit. */
	return !parser->request_syntax && parser->flags == NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_SCALAR_REFERENCE ==> \valid_read(expr->reference); // @{
    assigns \nothing; // @{
    ensures \result <==> (expr->kind == GQL_SCALAR_LITERAL && !expr->value.session_user && // @{
            !expr->value.bound_reference) || // @{
            (expr->kind == GQL_SCALAR_REFERENCE && expr->reference->kind == GQL_EXPR_PROPERTY && // @{
            expr->reference->operand == \null); // @{
*/
static inline bool
capturable_additive_leaf(const GqlScalarExpr *expr)
{
	return (expr->kind == GQL_SCALAR_LITERAL && !expr->value.session_user &&
			!expr->value.bound_reference) ||
		(expr->kind == GQL_SCALAR_REFERENCE && expr->reference->kind == GQL_EXPR_PROPERTY &&
		 expr->reference->operand == NULL);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires \valid_read(start); // @{
    requires expr->kind == GQL_EXPR_COMPOUND ==> \valid_read(expr->compound); // @{
    assigns \nothing; // @{
    ensures \result <==> start->token == TOKEN_DOUBLE_QUOTED && // @{
            expr->kind == GQL_EXPR_COMPOUND && expr->compound->kind == GQL_SCALAR_LITERAL; // @{
*/
static inline bool
bare_quoted_literal(const GqlExpr *expr, const GqlParser *start)
{
	return start->token == TOKEN_DOUBLE_QUOTED && expr->kind == GQL_EXPR_COMPOUND &&
		expr->compound->kind == GQL_SCALAR_LITERAL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    assigns \nothing; // @{
    ensures \result <==> expr->kind == GQL_EXPR_AGGREGATE && !nested; // @{
*/
static inline bool
is_outer_aggregate(GqlParser *parser pg_attribute_unused(), const GqlExpr *expr,
				   bool nested, const void *context pg_attribute_unused())
{
	return !nested && expr->kind == GQL_EXPR_AGGREGATE;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_TILDE_LEFT_BRACKET || parser->token == TOKEN_LEFT_ARROW_TILDE_BRACKET || // @{
            parser->token == '~' || parser->token == TOKEN_LEFT_ARROW_TILDE || // @{
            parser->token == TOKEN_TILDE_RIGHT_ARROW; // @{
*/
static inline bool
starts_tilde_match_edge(const GqlParser *parser)
{
	return parser->token == '~' || parser->token == TOKEN_LEFT_ARROW_TILDE ||
		parser->token == TOKEN_TILDE_RIGHT_ARROW || starts_full_tilde_edge(parser);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_TILDE_LEFT_BRACKET || parser->token == TOKEN_LEFT_ARROW_TILDE_BRACKET || // @{
            parser->token == TOKEN_MINUS_BRACKET || parser->token == TOKEN_LEFT_ARROW_BRACKET; // @{
*/
static inline bool
starts_full_edge(GqlParser *parser)
{
	return parser->token == TOKEN_MINUS_BRACKET || parser->token == TOKEN_LEFT_ARROW_BRACKET ||
		starts_full_tilde_edge(parser);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures \result <==> parser->token == TOKEN_TILDE_LEFT_BRACKET || parser->token == TOKEN_LEFT_ARROW_TILDE_BRACKET || // @{
            parser->token == '~' || parser->token == TOKEN_LEFT_ARROW_TILDE || // @{
            parser->token == TOKEN_TILDE_RIGHT_ARROW || parser->token == TOKEN_MINUS_BRACKET || // @{
            parser->token == TOKEN_LEFT_ARROW_BRACKET || parser->token == TOKEN_MINUS_SLASH || // @{
            parser->token == TOKEN_LEFT_MINUS_SLASH || parser->token == TOKEN_TILDE_SLASH || // @{
            parser->token == TOKEN_LEFT_TILDE_SLASH || parser->token == '-' || // @{
            parser->token == TOKEN_LEFT_ARROW || parser->token == TOKEN_RIGHT_ARROW || // @{
            parser->token == TOKEN_BOTH_ARROWS; // @{
*/
static inline bool
starts_match_edge(GqlParser *parser)
{
	return starts_edge(parser) || parser->token == TOKEN_RIGHT_ARROW ||
		parser->token == TOKEN_BOTH_ARROWS || starts_tilde_match_edge(parser) ||
		starts_simplified_path(parser);
}

/* §5.3.2.4. Larger numbers bind more tightly. NOT admits a Boolean
 * test as its operand. The parser handles prefix signs in the atom. */
enum
{
	GQL_PREC_DISJUNCTION = 1,
	GQL_PREC_CONJUNCTION,
	GQL_PREC_TEST,
	GQL_PREC_CONCAT,
	GQL_PREC_SUM,
	GQL_PREC_PRODUCT
};

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures 0 <= \result <= 6; // @{
    ensures \result == 1 <==> op == GQL_SCALAR_OR || op == GQL_SCALAR_XOR; // @{
    ensures \result == 2 <==> op == GQL_SCALAR_AND; // @{
    ensures \result == 3 <==> op == GQL_SCALAR_COMPARE || op == GQL_SCALAR_IS_TEST; // @{
    ensures \result == 4 <==> op == GQL_SCALAR_CONCAT; // @{
    ensures \result == 5 <==> op == GQL_SCALAR_ADD || op == GQL_SCALAR_SUBTRACT; // @{
    ensures \result == 6 <==> op == GQL_SCALAR_MULTIPLY || op == GQL_SCALAR_DIVIDE; // @{
*/
static inline int
scalar_precedence(GqlScalarKind op)
{
	switch (op)
	{
		case GQL_SCALAR_OR:
		case GQL_SCALAR_XOR:
			return GQL_PREC_DISJUNCTION;
		case GQL_SCALAR_AND:
			return GQL_PREC_CONJUNCTION;
		case GQL_SCALAR_COMPARE:
		case GQL_SCALAR_IS_TEST:
			return GQL_PREC_TEST;
		case GQL_SCALAR_CONCAT:
			return GQL_PREC_CONCAT;
		case GQL_SCALAR_ADD:
		case GQL_SCALAR_SUBTRACT:
			return GQL_PREC_SUM;
		case GQL_SCALAR_MULTIPLY:
		case GQL_SCALAR_DIVIDE:
			return GQL_PREC_PRODUCT;
		default:
			return 0;
	}
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser);
    assigns \nothing;
    ensures \result <==> parser->token == '(' || parser->token == '!' ||
            parser->token == '%' || parser->token == '<' || parser->token == TOKEN_LEFT_ARROW_TILDE ||
            parser->token == '~' || parser->token == '-' || parser->token == TOKEN_IDENTIFIER ||
            parser->token == TOKEN_DELIMITED_IDENTIFIER || parser->token == TOKEN_DOUBLE_QUOTED;
*/
static inline bool
starts_simplified_factor(const GqlParser *parser)
{
	return parser->token == '(' || parser->token == '!' ||
		parser->token == '%' || parser->token == '<' ||
		parser->token == TOKEN_LEFT_ARROW_TILDE || parser->token == '~' ||
		parser->token == '-' || name_token(parser);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(pattern) && pattern->nedges >= 0;
    requires \valid_read(pattern->edges+(0..pattern->nedges-1));
    requires \valid_read(pattern->repeats+(0..pattern->nedges-1));
    assigns \nothing;
    ensures !\result <==> (\forall integer j; 0 <= j < pattern->nedges ==>
        pattern->repeats[j] == \null && !pattern->edges[j].quantified);
*/
static inline bool
pattern_has_quantifier(const GqlPattern *pattern)
{
	/*@ loop invariant 0 <= i <= pattern->nedges;
	    loop invariant \forall integer j; 0 <= j < i ==>
	        pattern->repeats[j] == \null && !pattern->edges[j].quantified;
	    loop assigns i;
	    loop variant pattern->nedges - i;
	*/
	for (int i = 0; i < pattern->nedges; i++)
		if (pattern->repeats[i] != NULL || pattern->edges[i].quantified)
			return true;
	return false;
}

#endif
