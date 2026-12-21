/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PARSE_CAPTURE_H
#define PG_GQL_PARSE_CAPTURE_H

// codeql[cpp/commented-out-code]
/*@ predicate capture_span{L}(char *first, char *last) =
      \base_addr(first) == \base_addr(last) && 0 <= last-first <= 2147483647 &&
      \valid_read(first+(0..last-first)); // @{
    predicate capture_literal{L}(GqlParser *p, integer context) =
      p->request_syntax && p->exists_depth > 0 &&
      (context == GQL_SCALAR_INLINE_OPERAND || context == GQL_SCALAR_WHERE_OPERAND ||
       (p->wide_result_arms && (context == GQL_SCALAR_RETURN || context == GQL_SCALAR_RETURN_ORDER ||
                                context == GQL_SCALAR_RESULT))); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser) && \valid(span) && \separated(parser,span); // @{
    requires parser->exists_depth != 0 ==> capture_span(parser->start,parser->cursor); // @{
    assigns span->start \from parser,parser->exists_depth,parser->start,span->start; // @{
    assigns span->bytes \from parser,parser->exists_depth,parser->cursor,parser->start,span->bytes; // @{
    ensures parser->exists_depth == 0 ==> span->start == \old(span->start) && span->bytes == \old(span->bytes); // @{
    ensures parser->exists_depth != 0 ==>
            span->start == parser->start && span->bytes == parser->cursor-parser->start; // @{
*/
static void
record_name_span(const GqlParser *parser, GqlNameSpan *span)
{
	if (parser->exists_depth != 0)
	{
		span->start = parser->start;
		span->bytes = parser->cursor - parser->start;
	}
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser) && \valid(literal) && \separated(parser,literal); // @{
    requires capture_literal(parser,context) ==> capture_span(start,end); // @{
    assigns literal->literal_start \from start,context,parser,*parser,literal->literal_start; // @{
    assigns literal->literal_bytes,literal->scalar_literal_slot; // @{
    ensures capture_literal(parser,context) ==> literal->literal_start == start &&
            literal->literal_bytes == end-start && literal->scalar_literal_slot; // @{
    ensures !capture_literal(parser,context) ==> literal->literal_start == \old(literal->literal_start) &&
            literal->literal_bytes == \old(literal->literal_bytes) &&
            literal->scalar_literal_slot == \old(literal->scalar_literal_slot); // @{
*/
static void
record_exists_scalar_literal(const GqlParser *parser, GqlScalarContext context,
							 GqlValue *literal, const char *start, const char *end)
{
	if (parser->request_syntax && parser->exists_depth > 0 &&
		(((context == GQL_SCALAR_RETURN || context == GQL_SCALAR_RETURN_ORDER ||
		   context == GQL_SCALAR_RESULT) && parser->wide_result_arms) ||
		 (scalar_predicate_context(context) && wide_filter_syntax(parser))))
	{
		literal->literal_start = start;
		literal->literal_bytes = end - start;
		literal->scalar_literal_slot = true;
	}
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr); // @{
    requires expr->kind == GQL_SCALAR_REFERENCE ==> \valid_read(expr->reference); // @{
    assigns \nothing; // @{
    ensures \result <==> (expr->kind == GQL_SCALAR_LITERAL && expr->value.session_user == \null &&
            !expr->value.bound_reference) || (expr->kind == GQL_SCALAR_REFERENCE &&
            expr->reference->kind == GQL_EXPR_PROPERTY && expr->reference->operand == \null); // @{
*/
static bool
capturable_additive_case_leaf(const GqlScalarExpr *expr)
{
	return capturable_additive_leaf(expr);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires parser->token == TOKEN_STRING || parser->token == TOKEN_DOUBLE_QUOTED ==>
             0 <= parser->quoted_length &&
             (parser->quoted_length <= available ==> \valid_read(parser->text+(0..parser->quoted_length-1))); // @{
    assigns \nothing; // @{
    ensures \result <==> (parser->token == TOKEN_STRING || parser->token == TOKEN_DOUBLE_QUOTED) &&
            parser->quoted_length <= available &&
            (\forall integer j; 0 <= j < parser->quoted_length ==> 1 <= parser->text[j] <= 127); // @{
*/
static bool
ascii_concat_literal(const GqlParser *parser, int available)
{
	if (!string_token(parser) || parser->quoted_length > available)
		return false;
	/*@ loop invariant 0 <= i <= parser->quoted_length;
	    loop invariant \forall integer j; 0 <= j < i ==> 1 <= parser->text[j] <= 127;
	    loop assigns i;
	    loop variant parser->quoted_length-i;
	*/
	for (int i = 0; i < parser->quoted_length; i++)
	{
		unsigned char c = (unsigned char) parser->text[i];

		if (c == 0 || c >= 0x80)
			return false;
	}
	return true;
}

// codeql[cpp/commented-out-code]
/*@ requires token == TOKEN_NUMBER ==> valid_read_string(str); // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= 19; // @{
    ensures token != TOKEN_NUMBER ==> \result == 0; // @{
    ensures \result > 0 ==> \result == strlen(str) &&
            (\forall integer i; 0 <= i < \result ==> 48 <= str[i] <= 57); // @{
    ensures token == TOKEN_NUMBER && 0 < strlen(str) <= 19 &&
            (\forall integer i; 0 <= i < strlen(str) ==> 48 <= str[i] <= 57) ==> \result == strlen(str); // @{
*/
static int
foldable_decimal_digits(int token, const char *str)
{
	int			digits = 0;

	if (token != TOKEN_NUMBER)
		return 0;
	/*@ loop invariant 0 <= digits <= 19 && digits <= strlen(str);
	    loop invariant \forall integer i; 0 <= i < digits ==> 48 <= str[i] <= 57;
	    loop assigns digits;
	    loop variant 19-digits;
	*/
	while (digits < 19 && digit(str[digits]))
	{
		//@ assert str[digits] != 0;
		//@ assert digits < strlen(str);
		digits++;
	}
	return str[digits] == '\0' ? digits : 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(pattern); // @{
    requires \forall integer j; 0 <= j < type_count(pattern->local_modes) ==>
             \valid_read(mode_at(pattern->local_modes,j)); // @{
    assigns \nothing; // @{
    ensures \result <==> (\exists integer j; 0 <= j < type_count(pattern->local_modes) &&
            (mode_at(pattern->local_modes,j)->first_node <= term < mode_at(pattern->local_modes,j)->last_node)); // @{
*/
static bool
term_is_locally_restricted(const GqlPattern *pattern, int term)
{
	int			n = list_length(pattern->local_modes);

	/*@ loop invariant 0 <= i <= n == type_count(pattern->local_modes);
	    loop invariant \forall integer j; 0 <= j < i ==> !(mode_at(pattern->local_modes,j)->first_node <= term < mode_at(pattern->local_modes,j)->last_node);
	    loop assigns i;
	    loop variant n-i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlPathModeRange *range = list_nth(pattern->local_modes, i);

		if (range->first_node <= term && term < range->last_node)
			return true;
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ predicate searchable_terms{L}(GqlPattern *p) =
      \valid_read(p) && 0 <= p->nedges < 2147483647 &&
      \valid_read(p->nodes+(0..p->nedges)) && \valid_read(p->edges+(0..p->nedges-1)); // @{
    predicate bare_prefix{L}(GqlPattern *p, integer j) =
      j <= 0 || (bare_prefix(p,j-1) && p->nodes[j-1].predicate == \null &&
                 (j-1 >= p->nedges || p->edges[j-1].predicate == \null)); // @{
    predicate filtered_term{L}(GqlPattern *p) =
      \exists integer j; 0 <= j <= p->nedges &&
       (p->nodes[j].predicate != \null || (j < p->nedges && p->edges[j].predicate != \null)); // @{
    predicate bare_patterns{L}(GqlPattern *p, integer i) =
      i <= 0 || (bare_patterns(p,i-1) && bare_prefix(p+i-1,p[i-1].nedges+1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(match) && match->npatterns >= 0; // @{
    requires \valid_read(match->patterns+(0..match->npatterns-1)); // @{
    requires \forall integer i; 0 <= i < match->npatterns ==> searchable_terms(match->patterns+i); // @{
    assigns \nothing; // @{
    ensures \result ==> match->nmatch_clauses != 0 || match->optional_match || match->where != \null ||
            (\exists integer i; 0 <= i < match->npatterns && filtered_term(match->patterns+i)); // @{
    ensures !\result ==> match->nmatch_clauses == 0 && !match->optional_match &&
            match->where == \null && bare_patterns(match->patterns,match->npatterns); // @{
*/
static bool
exists_shorthand_needs_result(const GqlQuery *match)
{
	if (match->nmatch_clauses != 0 || match->optional_match || match->where != NULL)
		return true;
	/*@ loop invariant 0 <= i <= match->npatterns;
	    loop invariant bare_patterns(match->patterns,i);
	    loop assigns i;
	    loop variant match->npatterns-i;
	*/
	for (int i = 0; i < match->npatterns; i++)
	{
		const GqlPattern *pattern = &match->patterns[i];

		//@ assert searchable_terms(pattern);
		//@ assert 0 <= pattern->nedges < 2147483647;
		//@ assert \valid_read(pattern->nodes+(0..pattern->nedges));
		//@ assert \valid_read(pattern->edges+(0..pattern->nedges-1));

		/*@ loop invariant 0 <= j <= pattern->nedges+1;
		    loop invariant bare_prefix(pattern,j);
		    loop assigns j;
		    loop variant pattern->nedges+1-j;
		*/
		for (int j = 0; j <= pattern->nedges; j++)
			if (pattern->nodes[j].predicate != NULL ||
				(j < pattern->nedges && pattern->edges[j].predicate != NULL))
				return true;
		//@ assert bare_prefix(pattern,pattern->nedges+1);
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ requires 0 <= a.bytes && 0 <= b.bytes; // @{
    requires 0 < a.bytes == b.bytes ==>
             \valid_read(a.start+(0..a.bytes-1)) && \valid_read(b.start+(0..b.bytes-1)); // @{
    assigns \nothing; // @{
    ensures a.bytes != b.bytes ==> !\result; // @{
    ensures a.bytes == b.bytes == 0 ==> \result; // @{
    ensures 0 < a.bytes == b.bytes ==> (\result <==> equal_bytes(a.start,b.start,(size_t) a.bytes)); // @{
*/
static bool
same_capture_span(GqlNameSpan a, GqlNameSpan b)
{
	return a.bytes == b.bytes && (a.bytes == 0 || memcmp(a.start, b.start, a.bytes) == 0);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(start); // @{
    requires name != \null ==> valid_read_string(name); // @{
    requires name != \null && start->token == TOKEN_IDENTIFIER ==> valid_read_string(start->text); // @{
    requires name != \null && start->token != TOKEN_IDENTIFIER ==> 0 <= start->quoted_length &&
             \valid_read(start->text+(0..start->quoted_length-1)) &&
             \valid_read(name+(0..strlen(name))); // @{
    assigns \nothing; // @{
    ensures name == \null ==> !\result; // @{
    ensures name != \null && start->token == TOKEN_IDENTIFIER ==>
            (\result <==> key_cmp(name,start->text) == 0); // @{
    ensures name != \null && start->token != TOKEN_IDENTIFIER &&
            strlen(name) != start->quoted_length ==> !\result; // @{
    ensures name != \null && start->token != TOKEN_IDENTIFIER &&
            strlen(name) == start->quoted_length ==>
            (\result <==> equal_bytes(name,start->text,(size_t)start->quoted_length)); // @{
*/
static bool
binding_token_matches(const GqlParser *start, const char *name)
{
	if (start->token == TOKEN_IDENTIFIER)
		return name != NULL && strcmp(name, start->text) == 0;
	return name != NULL && strlen(name) == start->quoted_length &&
		memcmp(name, start->text, start->quoted_length) == 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    assigns \nothing; // @{
    ensures parser->token != '<' && parser->token != '>' && parser->token != '='; // @{
    ensures parser->token != TOKEN_LESS_EQUAL && parser->token != TOKEN_GREATER_EQUAL; // @{
    ensures parser->token != TOKEN_NOT_EQUAL && parser->token != TOKEN_LEFT_ARROW; // @{
*/
static void
check_comparison_end(GqlParser *parser)
{
	if (comparison_token(parser->token))
		parse_error(parser, ERRCODE_SYNTAX_ERROR, "parenthesize a GQL comparison before comparing its result");
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(parser) && 0 <= parser->nfilters < 2147483647; // @{
    assigns parser->nfilters; // @{
    ensures parser->nfilters == \old(parser->nfilters)+1; // @{
    ensures !parser->request_syntax && parser->flags == \null ==> parser->nfilters <= GQL_FIXED_READ_MAX_FILTERS; // @{
*/
static void
count_filter(GqlParser *parser)
{
	if (++parser->nfilters > GQL_FIXED_READ_MAX_FILTERS && !wide_filter_syntax(parser))
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL filters");
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser) && 0 <= first_filter <= parser->nfilters; // @{
    assigns \nothing; // @{
    ensures parser->nfilters-first_filter <= GQL_QUERY_MAX_FILTERS; // @{
*/
static void
check_legacy_filter_limit(GqlParser *parser, int first_filter)
{
	if (parser->nfilters - first_filter > GQL_QUERY_MAX_FILTERS)
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL filters");
}

// codeql[cpp/commented-out-code]
/*@ logic boolean counts_result(integer c) =
          c == GQL_SCALAR_RESULT || c == GQL_SCALAR_INPUT_ORDER || c == GQL_SCALAR_RETURN_ORDER ||
          c == GQL_SCALAR_RETURN || c == GQL_SCALAR_PROJECTION || c == GQL_SCALAR_HAVING; // @{
    logic boolean counts_scalar{L}(GqlParser *p, integer c) =
          c == GQL_SCALAR_RETURN || c == GQL_SCALAR_INLINE_OPERAND || c == GQL_SCALAR_WHERE_OPERAND ||
          (p->wide_result_arms && (c == GQL_SCALAR_INPUT_ORDER || c == GQL_SCALAR_RESULT ||
           c == GQL_SCALAR_RETURN_ORDER || (c == GQL_SCALAR_PROJECTION && p->inside_aggregate))); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid(parser); // @{
    requires 0 <= parser->nresult_terms < 2147483647 && 0 <= parser->nwrite_terms < 2147483647; // @{
    requires 0 <= parser->nscalar_terms < 2147483647; // @{
    assigns parser->nresult_terms,parser->nwrite_terms,parser->nscalar_terms; // @{
    ensures counts_result(context) ==> parser->nresult_terms <= GQL_QUERY_MAX_RESULT_TERMS; // @{
    ensures !counts_result(context) ==> parser->nwrite_terms <= GQL_QUERY_MAX_WRITE_TERMS; // @{
    ensures parser->nresult_terms == \old(parser->nresult_terms) + (counts_result(context) ? 1 : 0); // @{
    ensures parser->nwrite_terms == \old(parser->nwrite_terms) + (counts_result(context) ? 0 : 1); // @{
    ensures parser->nscalar_terms == \old(parser->nscalar_terms) + (counts_scalar(parser,context) ? 1 : 0); // @{
*/
static void
count_scalar_expr(GqlParser *parser, GqlScalarContext context)
{
	bool		result = scalar_result_context(context) || context == GQL_SCALAR_HAVING;

	if ((result ? ++parser->nresult_terms : ++parser->nwrite_terms) >
		(result ? GQL_QUERY_MAX_RESULT_TERMS : GQL_QUERY_MAX_WRITE_TERMS))
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "too many GQL scalar expression terms");
	if (scalar_predicate_context(context) || context == GQL_SCALAR_RETURN ||
		wide_scalar_arm_syntax(parser, context))
		parser->nscalar_terms++;
}

// codeql[cpp/commented-out-code]
/*@ predicate skips_object_family{L}(GqlParser *p, GqlScalarExpr *a) =
          p->flags != \null || (a->kind == GQL_SCALAR_LITERAL && a->object_family == 0 &&
          a->value.literal == \null && !a->value.approximate && !a->value.boolean_null &&
          a->value.parameter == \null && a->value.session_user == \null &&
          a->value.string_scalar == \null && !a->value.bound_parameter); // @{
*/

/* JSONB carries graph names as strings and tables as arrays. Until mixed
 * result types have a tagged carrier, never erase that distinction. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser) && \valid_read(arm) && \valid(seen) && \valid(family); // @{
    requires \separated(parser,arm,seen,family); // @{
    assigns *family,*seen; // @{
    ensures skips_object_family(parser,arm) ==> *seen == \old(*seen) && *family == \old(*family); // @{
    ensures !skips_object_family(parser,arm) ==> *seen && *family == arm->object_family; // @{
    ensures !skips_object_family(parser,arm) && \old(*seen) ==> \old(*family) == arm->object_family; // @{
*/
static void
merge_object_family(GqlParser *parser, uint32 *family, bool *seen, const GqlScalarExpr *arm)
{
	const GqlValue *v = &arm->value;

	if (parser->flags || (arm->kind == GQL_SCALAR_LITERAL && !arm->object_family &&
						  !v->literal && !v->approximate && !v->boolean_null && !v->parameter &&
						  !v->session_user && !v->string_scalar && !v->bound_parameter))
		return;
	if (*seen && *family != arm->object_family)
		parse_error(parser, ERRCODE_FEATURE_NOT_SUPPORTED,
					"mixed graph, table and scalar result types are not supported");
	*family = arm->object_family;
	*seen = true;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires bounds != \null ==> \valid(bounds) && \separated(parser,bounds); // @{
    requires upper <= 2147483647 ==> -2147483648 <= upper && -2147483648 <= lower <= 2147483647; // @{
    assigns *bounds; // @{
    ensures bounds != \null && parser->flags == \null ==> upper <= 2147483647; // @{
    behavior absent:
      assumes bounds == \null; // @{
      assigns \nothing; // @{
    behavior present:
      assumes bounds != \null; // @{
      assigns *bounds; // @{
      ensures upper > 2147483647 ==> parser->flags != \null; // @{
      ensures upper > 2147483647 ==> bounds->kind == \old(bounds->kind) &&
              bounds->lower == \old(bounds->lower) && bounds->upper == \old(bounds->upper); // @{
      ensures upper <= 2147483647 ==> bounds->kind == kind && bounds->lower == lower && bounds->upper == upper; // @{
      ensures parser->flags == \null && (kind == GQL_BOUND_DECIMAL || kind == GQL_BOUND_UNSIGNED_DECIMAL)
              ==> 0 < upper && 0 <= lower <= 16383 && lower <= upper <= 131072+lower; // @{
    complete behaviors; // @{
    disjoint behaviors; // @{
*/
static void
set_type_bounds(GqlParser *parser, GqlTypeBounds *bounds, GqlBoundKind kind,
				int64 lower, int64 upper)
{
	if (bounds == NULL)
		return;
	/* Retain representable bounds for descriptor equality in the flagger. */
	if (parser->flags != NULL && upper > PG_INT32_MAX)
		return;
	/* GQL validates dimensions on an unconstrained numeric carrier.
	 * PostgreSQL's smaller typmod limit does not apply to that carrier. */
	if (parser->flags == NULL &&
		(upper > PG_INT32_MAX || ((kind == GQL_BOUND_DECIMAL || kind == GQL_BOUND_UNSIGNED_DECIMAL) &&
								 !valid_decimal_dimensions(upper, lower))))
		parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED, "GQL type bound exceeds the supported limit");
	*bounds = (GqlTypeBounds) {kind, (int) lower, (int) upper};
}

/* GG26 also compares scalar declarations outside the executable profile.
 * Keep their full §18.9 parameters separate from persisted SQL bounds. */
typedef struct GqlFlagDimensions
{
	enum
	{
		FLAG_TYPE_MAPPED = 0,
		FLAG_NUMERIC_SIGNED,
		FLAG_NUMERIC_UNSIGNED,
		FLAG_NUMERIC_DECIMAL,
		FLAG_NUMERIC_FLOAT,
		FLAG_TYPE_STRING
	}			kind;
	int64		precision;
	int64		scale;
} GqlFlagDimensions;

// codeql[cpp/commented-out-code]
/*@ predicate valid_string_range(integer lo, integer hi) =
          0 <= lo <= hi && 1 <= hi <= GQL_MAX_STRING_CHARS; // @{
*/

/* §18.9. Explicit dimensions must fit the same domain as the
 * property codec. The flagger still distinguishes larger declarations. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(parser); // @{
    requires bounds != \null ==> \valid(bounds) && \separated(parser,bounds); // @{
    requires unmapped != \null ==> \valid(unmapped) && \separated(parser,unmapped); // @{
    requires bounds != \null && unmapped != \null ==> \separated(bounds,unmapped); // @{
    ensures parser->flags == \null ==> valid_string_range(minimum,maximum); // @{
    behavior supported:
      assumes valid_string_range(minimum,maximum) && bounds != \null; // @{
      assigns *bounds; // @{
      ensures bounds->kind == GQL_BOUND_LENGTH && bounds->lower == minimum && bounds->upper == maximum; // @{
    behavior flagged:
      assumes !valid_string_range(minimum,maximum) && unmapped != \null; // @{
      assigns *unmapped; // @{
      ensures unmapped->kind == FLAG_TYPE_STRING && unmapped->precision == maximum && unmapped->scale == minimum; // @{
    behavior no_output:
      assumes (valid_string_range(minimum,maximum) && bounds == \null) ||
              (!valid_string_range(minimum,maximum) && unmapped == \null); // @{
      assigns \nothing; // @{
    complete behaviors; // @{
    disjoint behaviors; // @{
*/
static void
set_character_bounds(GqlParser *parser, GqlTypeBounds *bounds,
					 int64 minimum, int64 maximum, GqlFlagDimensions *unmapped)
{
	if (!valid_character_dimensions(minimum, maximum))
	{
		if (parser->flags == NULL)
			parse_error(parser, ERRCODE_PROGRAM_LIMIT_EXCEEDED,
						"GQL character string length exceeds the supported limit");
		if (unmapped)
			*unmapped = (GqlFlagDimensions) {FLAG_TYPE_STRING, maximum, minimum};
		return;
	}
	set_type_bounds(parser, bounds, GQL_BOUND_LENGTH, minimum, maximum);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(a) && \valid_read(b); // @{
    requires \valid_read(a->item) && \valid_read(b->item); // @{
    requires valid_read_string(a->item->name) && valid_read_string(b->item->name); // @{
    assigns \nothing; // @{
    ensures \result == key_cmp(a->item->name,b->item->name); // @{
*/
static int
constructor_item_order(const ListCell *a, const ListCell *b)
{
	const GqlConstructorItem *l = lfirst(a);
	const GqlConstructorItem *r = lfirst(b);

	return strcmp(l->name, r->name);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(body) && body->nedges >= 0; // @{
    requires \valid(body->nodes+body->nedges); // @{
    requires \separated(body,body->nodes+body->nedges,&wp_predicate); // @{
    requires filter != \null ==> \separated(filter,&wp_predicate); // @{
    requires body->nodes[body->nedges].predicate != \null ==>
             \separated(body->nodes[body->nedges].predicate,&wp_predicate); // @{
    requires wp_predicate.scope == GQL_SCOPE_START && wp_predicate.scalar_terms == 0 &&
             wp_predicate.boolean_properties == 0 && wp_predicate.last_boolean_binding == 0 &&
             !wp_predicate.folded_terms && !wp_predicate.request_program; // @{
    assigns body->nodes[body->nedges].predicate \from filter,*body,body->nodes[body->nedges].predicate; // @{
    assigns wp_predicate.kind,wp_predicate.data.operands.left,wp_predicate.data.operands.right
            \from filter,*body,body->nodes[body->nedges].predicate; // @{
    ensures filter == \null ==> (\old(body->nodes+body->nedges))->predicate == \old(body->nodes[body->nedges].predicate); // @{
    ensures filter != \null && \old(body->nodes[body->nedges].predicate) == \null ==>
            (\old(body->nodes+body->nedges))->predicate == filter; // @{
    ensures filter != \null && \old(body->nodes[body->nedges].predicate) != \null ==>
            (\old(body->nodes+body->nedges))->predicate == &wp_predicate && wp_predicate.kind == GQL_PREDICATE_AND &&
            wp_predicate.data.operands.left == \old(body->nodes[body->nedges].predicate) &&
            wp_predicate.data.operands.right == filter; // @{
*/
static void
append_subpath_filter(GqlPattern *body, GqlPredicate *filter)
{
	GqlNodePattern *end = &body->nodes[body->nedges];

	if (filter != NULL)
		end->predicate = end->predicate == NULL ? filter :
			gql_combine_predicates(GQL_PREDICATE_AND, end->predicate, filter);
}

#endif
