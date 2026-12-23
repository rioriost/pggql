/* SPDX-License-Identifier: MIT */
/* Host probe for check_sites.py. The extracted functions parse the arm
 * list, write and read the branch spans, select the result and restore
 * the selector. The leaf parser and operand codecs below supply resolved
 * comparison results and distinct byte-sized sentinels. */
#include <arpa/inet.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "case_enums.h"

typedef uint32_t uint32;
typedef uintptr_t Datum;
typedef int GqlScalarContext;
typedef struct GqlScalarExpr
{
	GqlScalarKind kind;
	struct GqlScalarExpr *left, *right, *otherwise;
	bool continues_conditional;
	int coalesce_prefix;
	uint32 object_family;
	unsigned char token;
} GqlScalarExpr;

typedef struct GqlParser
{
	const char *start;
	const void *flags;
	unsigned char tokens[16];
	GqlScalarExpr arena[16];
	int next, used, nresult_terms, nwrite_terms;
	bool rejected;
} GqlParser;

static bool
keyword(GqlParser *p, const char *name)
{
	unsigned char token = p->tokens[p->next];

	if (!strcmp(name, "ELSE"))
		return token == 'L';
	if (!strcmp(name, "END"))
		return token == 'D';
	return token == name[0];
}

static void
expect_keyword(GqlParser *p, const char *name)
{
	if (!keyword(p, name))
		exit(1);
	p->next++;
}

static GqlScalarExpr *
make_scalar_expr(GqlParser *p, GqlScalarKind kind, GqlScalarContext ctx)
{
	GqlScalarExpr *e;

	(void) ctx;
	if (p->used >= 16)
		exit(2);
	e = &p->arena[p->used++];
	e->kind = kind;
	return e;
}

static GqlScalarExpr *
leaf(GqlParser *p, int depth, GqlScalarContext ctx)
{
	GqlScalarExpr *e = make_scalar_expr(p, GQL_SCALAR_LITERAL, ctx);

	(void) depth;
	e->token = p->tokens[p->next++];
	return e;
}

static GqlScalarExpr copies[16];
static int ncopies;

static GqlScalarExpr *
copy_scalar_expr(const GqlScalarExpr *e)
{
	if (ncopies >= 16)
		exit(10);
	copies[ncopies] = *e;
	return &copies[ncopies++];
}

/* Preserve the parser contract: ordinary WHENs use the selector placeholder;
 * a label test requests expansion and already contains its bound selector. */
static GqlScalarExpr *
simple_when(GqlParser *p, int depth, GqlScalarContext ctx,
			const GqlScalarExpr *selector, bool *expand_case)
{
	GqlScalarExpr *test;

	if (!selector || !expand_case)
		exit(11);
	if (p->tokens[p->next] == '!')
	{
		p->next++;
		*expand_case = true;
		return make_scalar_expr(p, GQL_SCALAR_REFERENCE, ctx);
	}
	test = make_scalar_expr(p, GQL_SCALAR_COMPARE, ctx);
	test->left = make_scalar_expr(p, GQL_SCALAR_CASE_OPERAND, ctx);
	test->right = leaf(p, depth, ctx);
	test->token = test->right->token;
	return test;
}

/* This probe runs the request parser. The feature scanner is exercised
 * by the engine flagging regressions with its own parser state. */
static bool
collect_case_result_family(const GqlScalarExpr *expr, uint32 *family)
{
	(void) expr;
	(void) family;
	abort();
}

static void
flag_case_result_union(GqlParser *p, const char *start, uint32 family)
{
	(void) p;
	(void) start;
	(void) family;
	abort();
}

#define next_token(p) ((p)->next++)
#define parse_case_primary(p,d,c) leaf(p,d,c)
#define parse_simple_when(p,d,c,x,e) simple_when(p,d,c,x,e)
#define parse_scalar_expr(p,d,n,c) leaf(p,d,c)
#define parse_error(p,...) ((p)->rejected = true)
#define wide_scalar_arm_syntax(p,c) true
#define scalar_result_context(c) true
#define merge_object_family(p,f,s,x) ((void) (s))
#define Max(a,b) ((a) > (b) ? (a) : (b))
#define check_stack_depth() ((void) 0)

typedef struct Code
{
	unsigned char data[128];
	int len, cursor;
} Code, *StringInfo;
typedef struct GqlBooleanProgram
{
	Code code;
	void *arithmetic_inputs;
} GqlBooleanProgram;
typedef struct GqlBooleanValue
{
	int kind;
	Datum value;
	bool borrowed;
} GqlBooleanValue;
typedef struct GqlBooleanInputs
{
	const GqlBooleanValue *case_operand;
	bool simple;
	int reads;
} GqlBooleanInputs;
typedef int GqlValueType;

static void
pq_sendbyte(StringInfo s, unsigned char b)
{
	if (s->len >= (int) sizeof(s->data))
		exit(3);
	s->data[s->len++] = b;
}

static int
pq_getmsgbyte(StringInfo s)
{
	if (s->cursor >= s->len)
		exit(4);
	return s->data[s->cursor++];
}

static void
pq_sendint32(StringInfo s, uint32 n)
{
	for (int i = 3; i >= 0; i--)
		pq_sendbyte(s, n >> (8 * i));
}

static uint32
pq_getmsgint(StringInfo s, int width)
{
	uint32 n = 0;

	while (width-- > 0)
		n = (n << 8) | (unsigned) pq_getmsgbyte(s);
	return n;
}

static GqlBooleanValue
read_boolean_operand(StringInfo code, GqlBooleanInputs *inputs)
{
	int c = pq_getmsgbyte(code);

	inputs->reads++;
	return (GqlBooleanValue) {.value = c == GQL_BOOL_INPUT_NULL ? 0 : (Datum) c};
}

static GqlBooleanTruth
eval_boolean_program(StringInfo code, GqlBooleanInputs *inputs)
{
	if (inputs->simple && inputs->case_operand->value != 'S')
		exit(5);
	return (GqlBooleanTruth) pq_getmsgbyte(code);
}

#define pg_hton32(n) htonl(n)
#define scalar_is_framed_string(e) false
#define scalar_is_open_value(e) false
#define gql_type_component(t,f) NULL
#define check_conditional_result_types(e) ((void) 0)
#define compile_choice_conversion(c,e,t) ((void) (t))
#define compile_boolean_scalar_predicate(p,e,s) ((void) (s), pq_sendbyte(&(p)->code, (e)->token))
#define compile_boolean_choice_input(p,e) pq_sendbyte(&(p)->code, (e)->token)
#define compile_boolean_conditional_arm(p,e,f,o) ((void) (f), (void) (o), \
	pq_sendbyte(&(p)->code, (e)->token == 'N' || (e)->token == 'Z' ? GQL_BOOL_INPUT_NULL : (e)->token))
#define CHECK_FOR_INTERRUPTS() ((void) 0)
#define free_boolean_value(v) ((void) (v))
#define invalid_boolean_program() exit(6)
#include "case_functions.h"

static void
check_expansion(void)
{
	GqlParser p = {.tokens = {'C','S','W','!','T','A','W',1,'T','B','D'}};
	GqlScalarExpr *expr, *second;
	GqlScalarExpr selector = {.kind = GQL_SCALAR_LITERAL, .token = 'S'};
	GqlScalarExpr left = {.kind = GQL_SCALAR_CASE_OPERAND};
	GqlScalarExpr right = {.kind = GQL_SCALAR_CASE_OPERAND};
	GqlScalarExpr compare = {.kind = GQL_SCALAR_COMPARE, .left = &left, .right = &right};
	GqlScalarExpr either = {.kind = GQL_SCALAR_OR, .left = &compare, .right = &left};
	GqlScalarExpr *root = &either;

	ncopies = 0;
	expr = parse_case(&p, 0, 0);
	second = expr->otherwise;
	if (p.rejected || p.next != 11 || expr->left->kind != GQL_SCALAR_REFERENCE ||
		!expr->continues_conditional || !second ||
		second->left->kind != GQL_SCALAR_COMPARE ||
		second->left->left->kind != GQL_SCALAR_LITERAL ||
		second->left->left->token != 'S' || ncopies != 1)
		exit(12);
	expand_simple_case_condition(&root, &selector);
	if (compare.left == &left || compare.left->token != 'S' ||
		compare.right != &right || either.right == &left ||
		either.right->token != 'S' || ncopies != 3)
		exit(13);
}

static char
observe(GqlScalarExpr *expr, bool simple, bool prefix)
{
	GqlBooleanProgram program = {0};
	GqlBooleanValue outer = {.value = 'O'};
	GqlBooleanInputs inputs = {.case_operand = &outer, .simple = simple};
	GqlBooleanValue result;
	bool selected = false;

	if (simple)
		compile_boolean_simple_case(&program, expr, prefix);
	else
		compile_boolean_conditional(&program, expr, NULL, prefix, NULL);
	if (pq_getmsgbyte(&program.code) != (simple ? GQL_BOOL_INPUT_SIMPLE_CASE : GQL_BOOL_INPUT_CASE))
		exit(7);
	result = simple ? eval_boolean_simple_case(&program.code, &inputs, prefix ? &selected : NULL) :
		eval_boolean_conditional(&program.code, &inputs, true, prefix ? &selected : NULL);
	if (inputs.case_operand != &outer || program.code.cursor != program.code.len ||
		inputs.reads != (int) simple + (int) (!prefix || selected))
		exit(8);
	if (prefix && !selected)
		return '-';
	return result.value ? (char) result.value : 'N';
}

static void
run(bool simple, int x, int y, int first, int second, int fallback)
{
	GqlParser p = {0};
	int n = 0;
	GqlScalarExpr *expr;

	p.tokens[n++] = 'C';
	if (simple)
		p.tokens[n++] = 'S';
	p.tokens[n++] = 'W';
	p.tokens[n++] = x;
	p.tokens[n++] = 'T';
	p.tokens[n++] = "NZAE"[first];
	p.tokens[n++] = 'W';
	p.tokens[n++] = y;
	p.tokens[n++] = 'T';
	p.tokens[n++] = "NZBE"[second];
	if (fallback)
	{
		p.tokens[n++] = 'L';
		p.tokens[n++] = "-NZFE"[fallback];
	}
	p.tokens[n++] = 'D';
	expr = parse_case(&p, 0, 0);
	if (p.next != n)
		exit(9);
	if (p.rejected)
		fputs("XX", stdout);
	else
	{
		putchar(observe(expr, simple, true));
		putchar(observe(expr, simple, false));
	}
}

int
main(void)
{
	const GqlBooleanTruth tests[] = {GQL_BOOL_FALSE, GQL_BOOL_UNKNOWN, GQL_BOOL_TRUE};

	check_expansion();
	for (int simple = 0; simple < 2; simple++)
		for (int i = 0; i < 3; i++)
			for (int j = 0; j < 3; j++)
				for (int a = 0; a < 4; a++)
					for (int b = 0; b < 4; b++)
						for (int f = 0; f < 5; f++)
							run(simple, tests[i], tests[j], a, b, f);
	return 0;
}
