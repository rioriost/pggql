/* SPDX-License-Identifier: MIT */
/* Exercise sign selection on finite exact properties. PostgreSQL numeric
 * primitives use a bounded integer coefficient for these fixtures. */
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "site_domain.h"
#include "families.h"

typedef uint32_t uint32;
typedef int32_t int32;
typedef int64_t int64;
typedef int Oid;
typedef void *ListCell;
typedef struct { int n; ListCell values[1]; } List;
typedef struct { int kind; int64 lower, upper; } GqlTypeBounds;
typedef struct GqlValueType
{
	uint32 family;
	bool nullable, open, group, directed;
	int64 max_items;
	GqlTypeBounds bounds;
	int64 scale;
	List *fields, *members, *labels;
	const char *type_name;
	struct GqlValueType *element, *source, *target;
} GqlValueType;
typedef struct { const char *name; GqlValueType *type; } GqlTypeField;
typedef int GqlSimpleDescriptor;
enum { GQL_BOUND_NONE, GQL_BOUND_SIGNED, GQL_BOUND_UNSIGNED, GQL_BOUND_DECIMAL };
#define lengthof(a) ((int) (sizeof(a) / sizeof((a)[0])))
#define list_length(l) ((l) ? (l)->n : 0)
#define lfirst(c) (*(c))
#define forboth(l,a,r,b) for ((l) = (a) ? (a)->values : NULL, (r) = (b) ? (b)->values : NULL; \
	(a) && (l) < (a)->values + (a)->n; (l)++, (r)++)
#define Assert(x) do { if (!(x)) abort(); } while (0)
#define check_stack_depth() ((void) 0)
#define elog(...) abort()
#define pg_unreachable() abort()
#define PG_INT64_MAX INT64_MAX
#define PG_INT64_MIN INT64_MIN
#define PG_INT32_MAX INT32_MAX
#define PG_INT32_MIN INT32_MIN
#define union_direction(...) (abort(), 0)
#define material_order(...) (abort(), 0)
#define numeric_precision(...) (abort(), 0)
#define gql_simple_descriptor(a,x) ((void) (x), abort(), false)
#define character_order(...) (abort(), 0)
#define compare_labels(...) (abort(), 0)
#include "sign_order.h"

typedef __int128 Coefficient;
typedef struct { Coefficient c; int scale; } Number;
typedef Number *Numeric;
enum { NUMERICOID, INT4OID, INT8OID, GQL_PROPERTY_EXACT, GQL_PROPERTY_INT,
	ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE = 22003 };
typedef struct
{
	int kind;
	union { int32 integer; double floating; Number exact; } value;
} GqlPropertyScalar;
typedef GqlPropertyScalar bytea;

static Number tmp;
static GqlPropertyScalar packed;
static jmp_buf trap;
static int error_oid, status;

static Coefficient
factor(int scale)
{
	Coefficient f = 1;

	if (scale < 0 || scale > 18)
		abort();
	while (scale--)
		f *= 10;
	return f;
}

static int
numeric_min_scale(Numeric n)
{
	int s = n->scale;
	Coefficient c = n->c;

	while (s && c % 10 == 0)
	{
		c /= 10;
		s--;
	}
	return s;
}

static int64
numeric_int8_opt_error(Numeric n, bool *overflow)
{
	Coefficient v = n->c / factor(n->scale);

	*overflow = v < INT64_MIN || v > INT64_MAX;
	return *overflow ? 0 : (int64) v;
}

static Numeric
int64_to_numeric(int64 i)
{
	tmp = (Number) {i, 0};
	return &tmp;
}

static Numeric
numeric_uminus(Numeric n)
{
	tmp = (Number) {-n->c, n->scale};
	return &tmp;
}

static bytea *
gql_pack_property_scalar(GqlPropertyScalar *s)
{
	packed = *s;
	return &packed;
}

static bytea *
gql_pack_exact_scalar(Numeric n)
{
	packed = (GqlPropertyScalar) {.kind = GQL_PROPERTY_EXACT, .value.exact = *n};
	return &packed;
}

static int32
int4um(int32 i)
{
	if (i == INT32_MIN)
		abort();
	return -i;
}

#define DatumGetInt32(i) (i)
#define Int32GetDatum(i) (i)
#define NumericGetDatum(n) (n)
#define DatumGetNumeric(n) (n)
#define DirectFunctionCall1(f,x) f(x)
#define gql_exact_scalar_numeric(s) (&(s)->value.exact)
#define pfree(p) ((void)(p))
#define errcode(c) (status = (c))
#define format_type_be(t) (t)
#define errmsg(m,t) (error_oid = (t))
#define gql_status_detail(c) ((void)(c))
#define ereport(level,details) do { details; longjmp(trap, 1); } while (0)
#include "sign_calls.h"

static void
digits(Coefficient x)
{
	if (x >= 10)
		digits(x / 10);
	putchar('0' + (int) (x % 10));
}

static void
emit(Number input, bool negative, bool cure)
{
	GqlPropertyScalar source = {.kind = GQL_PROPERTY_EXACT, .value.exact = input};
	int64 integer;
	bytea *answer;
	Number output;

	printf("%d", exact_numeric_candidate(&input, &integer));
	status = error_oid = 0;
	if (setjmp(trap))
	{
		printf("!%d:%d;", error_oid, status);
		return;
	}
	answer = apply_property_sign(source, negative, cure, true);
	if (!answer)
	{
		putchar('r');
		output = input;
	}
	else if (answer->kind == GQL_PROPERTY_INT)
	{
		putchar('i');
		output = (Number) {answer->value.integer, 0};
	}
	else
	{
		Assert(answer->kind == GQL_PROPERTY_EXACT);
		putchar('d');
		output = answer->value.exact;
	}
	if (output.c < 0)
		putchar('-');
	digits(output.c < 0 ? -output.c : output.c);
	printf(":%d;", output.scale);
}

int
main(void)
{
	const Coefficient p = (Coefficient) INT32_MAX + 1;
	const Coefficient q = (Coefficient) INT64_MAX + 1;
	const Coefficient centers[] = {-q, -p, 0, p, q};
	const int scales[] = {0, 1, 4, 18};

	for (int i = 0; i < lengthof(centers); i++)
		for (int offset = -1; offset <= 1; offset++)
			for (int j = 0; j < lengthof(scales); j++)
				for (int delta = -1; delta <= 1; delta++)
					for (int neg = 0; neg < 2; neg++)
						for (int cure = 0; cure < 2; cure++)
						{
							Coefficient c = (centers[i] + offset) * factor(scales[j]) + delta;

							emit((Number) {c, scales[j]}, neg, cure);
						}
	return 0;
}
