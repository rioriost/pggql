/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include <float.h>
#include <math.h>

#include "fmgr.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "nodes/bitmapset.h"
#include "nodes/miscnodes.h"
#include "utils/builtins.h"
#include "utils/float.h"
#include "utils/fmgrprotos.h"
#include "utils/memutils.h"
#include "utils/numeric.h"

#include "query.h"

PG_FUNCTION_INFO_V1(pg_gql_wide_exact_from_numeric);
PG_FUNCTION_INFO_V1(pg_gql_wide_exact_multiply);
PG_FUNCTION_INFO_V1(pg_gql_wide_exact_add);
PG_FUNCTION_INFO_V1(pg_gql_wide_exact_divide);
PG_FUNCTION_INFO_V1(pg_gql_wide_exact_to_numeric);
PG_FUNCTION_INFO_V1(pg_gql_wide_exact_to_float8);
PG_FUNCTION_INFO_V1(pg_gql_wide_exact_compare);
PG_FUNCTION_INFO_V1(pg_gql_wide_float_arithmetic);

/* Private transient values keep the v1 encoding up to its original limit.
 * Only larger scales use v2. The coefficient has no implied padding. */
#define WIDE_V1_MAX_SCALE (INT32_MAX - GQL_MAX_EXACT_INTEGER_DIGITS)
#define WIDE_HEADER_SIZE(scale) ((scale) <= WIDE_V1_MAX_SCALE ? 8 : 12)

typedef struct WideExact
{
	const char *digits;
	Size		length;
	int64		scale;
	bool		negative;
} WideExact;

static void
invalid_wide_exact(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("invalid private GQL exact value")));
}

static void
wide_exact_range(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
			 errmsg("GQL exact arithmetic exceeds the supported result precision"),
			 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
}

static WideExact
read_wide_exact(bytea *value)
{
	const unsigned char *data = (const unsigned char *) VARDATA_ANY(value);
	Size		size = VARSIZE_ANY_EXHDR(value);
	WideExact	result;
	Size		header;
	uint64		scale = 0;

	if (size < 9 || data[0] != 'G' || data[1] != 'W' ||
		(data[2] != 1 && data[2] != 2) || data[3] > 1)
		invalid_wide_exact();
	header = data[2] == 1 ? 8 : 12;
	if (size <= header)
		invalid_wide_exact();
	for (Size i = 4; i < header; i++)
		scale = (scale << 8) | data[i];
	if (scale > GQL_MAX_WIDE_EXACT_SCALE || WIDE_HEADER_SIZE(scale) != header)
		invalid_wide_exact();
	result.scale = (int64) scale;
	result.negative = data[3] != 0;
	result.digits = (const char *) data + header;
	result.length = size - header;
	if (result.length > (uint64) GQL_MAX_EXACT_INTEGER_DIGITS + result.scale ||
		(result.digits[0] == '0' && (result.length != 1 || result.negative)))
		invalid_wide_exact();
	for (Size i = 0; i < result.length; i++)
	{
		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		if (result.digits[i] < '0' || result.digits[i] > '9')
			invalid_wide_exact();
	}
	return result;
}

static bytea *
write_wide_exact(const char *digits, Size length, int64 scale, bool negative)
{
	bytea	   *result;
	unsigned char *data;
	Size		header = WIDE_HEADER_SIZE(scale);

	while (length > 1 && *digits == '0')
	{
		if ((length & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		digits++;
		length--;
	}
	if (length == 1 && *digits == '0')
		negative = false;
	if (length > (uint64) GQL_MAX_EXACT_INTEGER_DIGITS + scale)
		wide_exact_range();
	if (length > MaxAllocSize - VARHDRSZ - header)
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL exact value exceeds the allocation limit")));
	result = palloc(length + VARHDRSZ + header);
	SET_VARSIZE(result, length + VARHDRSZ + header);
	data = (unsigned char *) VARDATA(result);
	data[0] = 'G';
	data[1] = 'W';
	data[2] = header == 8 ? 1 : 2;
	data[3] = negative;
	for (Size i = header; i-- > 4;)
	{
		data[i] = (unsigned char) scale;
		scale >>= 8;
	}
	memcpy(data + header, digits, length);
	return result;
}

static int
wide_exact_magnitude_compare(WideExact left, WideExact right)
{
	bool		left_zero = left.length == 1 && left.digits[0] == '0';
	bool		right_zero = right.length == 1 && right.digits[0] == '0';
	int64		left_exponent = (int64) left.length - left.scale;
	int64		right_exponent = (int64) right.length - right.scale;
	Size		length = Max(left.length, right.length);

	if (left_zero || right_zero)
		return left_zero ? (right_zero ? 0 : -1) : 1;
	if (left_exponent != right_exponent)
		return left_exponent < right_exponent ? -1 : 1;
	for (Size i = 0; i < length; i++)
	{
		char		a = i < left.length ? left.digits[i] : '0';
		char		b = i < right.length ? right.digits[i] : '0';

		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		if (a != b)
			return a < b ? -1 : 1;
	}
	return 0;
}

Datum
pg_gql_wide_exact_from_numeric(PG_FUNCTION_ARGS)
{
	Numeric		value = PG_GETARG_NUMERIC(0);
	char	   *text;
	char	   *digits;
	char	   *at;
	Size		length = 0;
	uint32		scale = 0;
	bool		negative;
	bytea	   *result;

	if (numeric_is_nan(value) || numeric_is_inf(value))
		wide_exact_range();
	text = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(value)));
	digits = palloc(strlen(text) + 1);
	at = text;
	negative = *at == '-';
	if (negative)
		at++;
	while (*at && *at != '.')
		digits[length++] = *at++;
	if (*at == '.')
	{
		at++;
		while (*at)
		{
			digits[length++] = *at++;
			scale++;
		}
	}
	result = write_wide_exact(digits, length, scale, negative);
	pfree(digits);
	pfree(text);
	PG_FREE_IF_COPY(value, 0);
	PG_RETURN_BYTEA_P(result);
}

static uint32 *
wide_exact_chunks(WideExact value, Size count)
{
	uint32	   *chunks = palloc0(count * sizeof(uint32));
	Size		end = value.length;

	for (Size i = 0; end > 0; i++)
	{
		Size		start = end > 4 ? end - 4 : 0;
		uint32		chunk = 0;

		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		for (Size j = start; j < end; j++)
			chunk = chunk * 10 + value.digits[j] - '0';
		chunks[i] = chunk;
		end = start;
	}
	return chunks;
}

Datum
pg_gql_wide_exact_multiply(PG_FUNCTION_ARGS)
{
	bytea	   *left_arg = PG_GETARG_BYTEA_PP(0);
	bytea	   *right_arg = PG_GETARG_BYTEA_PP(1);
	WideExact	left = read_wide_exact(left_arg);
	WideExact	right = read_wide_exact(right_arg);
	uint64		scale = (uint64) left.scale + right.scale;
	Size		nleft = (left.length + 3) / 4;
	Size		nright = (right.length + 3) / 4;
	Size		count = nleft + nright;
	uint32	   *a;
	uint32	   *b;
	uint32	   *product;
	char	   *digits;
	bytea	   *result;

	if (scale > GQL_MAX_WIDE_EXACT_SCALE)
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL exact result scale exceeds the descriptor limit"),
						gql_request_limit_detail()));
	if (count > MaxAllocSize / sizeof(uint32) ||
		left.length + right.length > MaxAllocSize - VARHDRSZ - WIDE_HEADER_SIZE(scale))
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL exact multiplication exceeds the allocation limit")));
	a = wide_exact_chunks(left, nleft);
	b = wide_exact_chunks(right, nright);
	product = palloc0(count * sizeof(uint32));
	for (Size i = 0; i < nleft; i++)
	{
		uint64		carry = 0;

		CHECK_FOR_INTERRUPTS();
		if (a[i] == 0)
			continue;
		for (Size j = 0; j < nright; j++)
		{
			uint64		value = product[i + j] + (uint64) a[i] * b[j] + carry;

			if ((j & 4095) == 0)
				CHECK_FOR_INTERRUPTS();
			product[i + j] = value % 10000;
			carry = value / 10000;
		}
		product[i + nright] = carry;
	}
	while (count > 1 && product[count - 1] == 0)
		count--;
	/* A captured chain can revisit thousands of limbs per step.
	 * Emit the fixed-width limbs directly, including leading zeros;
	 * write_wide_exact normalizes the coefficient without losing scale. */
	digits = palloc(4 * count);
	for (Size i = 0; i < count; i++)
	{
		uint32		chunk = product[i];

		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		for (int j = 1; j <= 4; j++)
		{
			digits[4 * (count - i) - j] = '0' + chunk % 10;
			chunk /= 10;
		}
	}
	result = write_wide_exact(digits, 4 * count, scale, left.negative != right.negative);
	pfree(digits);
	pfree(product);
	pfree(b);
	pfree(a);
	PG_FREE_IF_COPY(right_arg, 1);
	PG_FREE_IF_COPY(left_arg, 0);
	PG_RETURN_BYTEA_P(result);
}

Datum
pg_gql_wide_exact_add(PG_FUNCTION_ARGS)
{
	bytea	   *left_arg = PG_GETARG_BYTEA_PP(0);
	bytea	   *right_arg = PG_GETARG_BYTEA_PP(1);
	WideExact	left = read_wide_exact(left_arg);
	WideExact	right = read_wide_exact(right_arg);
	int64		scale = Max(left.scale, right.scale);
	bool		add;
	uint64		left_padding;
	uint64		right_padding;
	uint64		aligned;
	Size		length;
	char	   *digits;
	int			carry = 0;
	bytea	   *result;

	if (PG_GETARG_BOOL(2))
		right.negative = !right.negative;
	add = left.negative == right.negative;
	if (!add)
	{
		int			comparison = wide_exact_magnitude_compare(left, right);

		if (comparison == 0)
		{
			result = write_wide_exact("0", 1, scale, false);
			PG_FREE_IF_COPY(right_arg, 1);
			PG_FREE_IF_COPY(left_arg, 0);
			PG_RETURN_BYTEA_P(result);
		}
		if (comparison < 0)
		{
			WideExact	swap = left;

			left = right;
			right = swap;
		}
	}
	/* Zero contributes no digits. When its scale alone is wide,
	 * pad the other coefficient only up to the SQL display scale.
	 * The expression's declared scale is independent of this value. */
	if (right.digits[0] != '0' && left.scale > right.scale && left.digits[0] == '0')
		left.scale = Min(left.scale, GQL_MAX_EXACT_SCALE);
	else if (left.digits[0] != '0' && right.scale > left.scale && right.digits[0] == '0')
		right.scale = Min(right.scale, GQL_MAX_EXACT_SCALE);
	scale = Max(left.scale, right.scale);
	left_padding = scale - left.scale;
	right_padding = scale - right.scale;
	aligned = Max(left.length == 1 && left.digits[0] == '0' ? 0 : left.length + left_padding,
				 right.length == 1 && right.digits[0] == '0' ? 0 : right.length + right_padding);
	if (aligned > MaxAllocSize - VARHDRSZ - WIDE_HEADER_SIZE(scale) - 1)
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL exact addition exceeds the allocation limit")));
	length = (Size) aligned;
	digits = palloc(length + 1);
	/* Align with virtual trailing zeros; each output position is visited once. */
	for (Size i = 0; i < length; i++)
	{
		int			a = i >= left_padding && i - left_padding < left.length ?
			left.digits[left.length - 1 - (i - left_padding)] - '0' : 0;
		int			b = i >= right_padding && i - right_padding < right.length ?
			right.digits[right.length - 1 - (i - right_padding)] - '0' : 0;
		int			value = add ? a + b + carry : a - b - carry;

		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		if (add)
		{
			digits[length - i] = '0' + value % 10;
			carry = value / 10;
		}
		else
		{
			carry = value < 0;
			digits[length - i] = '0' + (value < 0 ? value + 10 : value);
		}
	}
	digits[0] = '0' + carry;
	result = write_wide_exact(digits, length + 1, scale, left.negative);
	pfree(digits);
	PG_FREE_IF_COPY(right_arg, 1);
	PG_FREE_IF_COPY(left_arg, 0);
	PG_RETURN_BYTEA_P(result);
}

/* Every finite binary64 endpoint and every rounding midpoint is an
 * integer multiple of 2^-1075. Preserve 1075 decimal places and whether
 * any lower digit is nonzero. This also distinguishes strict overflow
 * and underflow from results that round back to an endpoint. */
#define FLOAT_MIDPOINT_SCALE (DBL_MANT_DIG - DBL_MIN_EXP + 1)

static bytea *
wide_exact_quotient(WideExact left, WideExact right, bool mixed)
{
	int64		guard = mixed ? FLOAT_MIDPOINT_SCALE : GQL_EXACT_QUOTIENT_SCALE + 1;
	int64		exponent;
	int64		length;
	bool		sticky = false;
	Size		na;
	Size		nb = (right.length + 3) / 4;
	Size		nq;
	uint32	   *a;
	uint32	   *b;
	uint32	   *q;
	uint32		normalizer;
	uint64		carry = 0;
	StringInfoData digits;
	bytea	   *result;

	if (right.length == 1 && right.digits[0] == '0')
		ereport(ERROR,
				(errcode(ERRCODE_DIVISION_BY_ZERO),
				 errmsg("division by zero"),
				 gql_status_detail(ERRCODE_DIVISION_BY_ZERO)));
	if (left.length == 1 && left.digits[0] == '0')
		return write_wide_exact("0", 1, GQL_EXACT_QUOTIENT_SCALE, false);
	/* A coefficient has at least one digit and at most 131072 integer
	 * digits. The exponent difference therefore fits in int64 even at
	 * maximum scale. Add guard digits only after bounding the difference. */
	exponent = ((int64) left.length - left.scale) - ((int64) right.length - right.scale);
	if (mixed && (exponent < -guard || exponent > DBL_MAX_10_EXP + 1))
		gql_request_float_range_error(exponent > 0);
	if (exponent < -guard || exponent > GQL_MAX_EXACT_INTEGER_DIGITS)
		wide_exact_range();
	/* A negative shift truncates the coefficient before division:
	 * floor(floor(A / 10^k) / B) = floor(A / (B * 10^k)). */
	length = (int64) right.length + exponent + guard;
	na = (length + 3) / 4;
	nq = na - nb + 1;
	if (na >= MaxAllocSize / sizeof(uint32) || nb > MaxAllocSize / sizeof(uint32) ||
		nq >= MaxAllocSize / sizeof(uint32))
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL exact division exceeds the allocation limit")));
	a = palloc0((na + 1) * sizeof(uint32));
	b = wide_exact_chunks(right, nb);
	q = palloc0((nq + 1) * sizeof(uint32));
	for (Size i = 0, end = length; end > 0; i++)
	{
		Size		start = end > 4 ? end - 4 : 0;

		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		for (Size j = start; j < end; j++)
			a[i] = a[i] * 10 + (j < left.length ? left.digits[j] - '0' : 0);
		end = start;
	}
	/* Normalized base-10000 long division. The leading divisor limb
	 * bounds the quotient estimate to at most two downward corrections. */
	normalizer = 10000 / (b[nb - 1] + 1);
	for (Size i = 0; i < nb; i++)
	{
		uint64		value = (uint64) b[i] * normalizer + carry;

		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		b[i] = value % 10000;
		carry = value / 10000;
	}
	Assert(carry == 0);
	for (Size i = 0; i < na; i++)
	{
		uint64		value = (uint64) a[i] * normalizer + carry;

		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		a[i] = value % 10000;
		carry = value / 10000;
	}
	a[na] = carry;
	for (Size j = nq; j-- > 0;)
	{
		uint64		leading = (uint64) a[j + nb] * 10000 + a[j + nb - 1];
		uint64		estimate = leading / b[nb - 1];
		uint64		remainder = leading % b[nb - 1];
		uint64		borrow = 0;
		int32		last;

		CHECK_FOR_INTERRUPTS();
		while (estimate >= 10000 ||
			   (nb > 1 && estimate * b[nb - 2] > remainder * 10000 + a[j + nb - 2]))
		{
			estimate--;
			remainder += b[nb - 1];
			if (remainder >= 10000)
				break;
		}
		for (Size i = 0; i < nb; i++)
		{
			uint64		value = estimate * b[i] + borrow;
			uint32		low = value % 10000;
			uint32		prior = a[j + i];

			if ((i & 4095) == 0)
				CHECK_FOR_INTERRUPTS();
			a[j + i] = prior < low ? prior + 10000 - low : prior - low;
			borrow = value / 10000 + (prior < low);
		}
		last = (int32) a[j + nb] - (int32) borrow;
		a[j + nb] = last < 0 ? last + 10000 : last;
		if (last < 0)
		{
			carry = 0;
			estimate--;
			for (Size i = 0; i < nb; i++)
			{
				uint32		value = a[j + i] + b[i] + carry;

				if ((i & 4095) == 0)
					CHECK_FOR_INTERRUPTS();
				a[j + i] = value % 10000;
				carry = value / 10000;
			}
			a[j + nb] = (a[j + nb] + carry) % 10000;
		}
		q[j] = estimate;
	}
	if (mixed)
	{
		/* Include both the normalized remainder and any discarded
		 * numerator digits when the decimal shift was negative. */
		for (Size i = 0; i < nb && !sticky; i++)
		{
			if ((i & 4095) == 0)
				CHECK_FOR_INTERRUPTS();
			sticky = a[i] != 0;
		}
		for (Size i = length; i < left.length && !sticky; i++)
		{
			if ((i & 4095) == 0)
				CHECK_FOR_INTERRUPTS();
			sticky = left.digits[i] != '0';
		}
	}
	else
	{
		/* Numeric's tie rule is half away from zero. The guard digit is
		 * sufficient even when further coefficient digits were discarded. */
		carry = 0;
		for (Size i = nq; i-- > 0;)
		{
			uint64		value = carry * 10000 + q[i];

			if ((i & 4095) == 0)
				CHECK_FOR_INTERRUPTS();
			q[i] = value / 10;
			carry = value % 10;
		}
		if (carry >= 5)
		{
			Size		i = 0;

			while (i < nq && q[i] == 9999)
			{
				if ((i & 4095) == 0)
					CHECK_FOR_INTERRUPTS();
				q[i++] = 0;
			}
			q[i]++;
			if (i == nq)
				nq++;
		}
	}
	while (nq > 1 && q[nq - 1] == 0)
		nq--;
	if (mixed && nq == 1 && q[0] == 0)
		gql_request_float_range_error(false);
	if (nq == 1 && q[0] == 0)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("nonzero GQL exact quotient rounded to zero"),
				 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
	initStringInfo(&digits);
	appendStringInfo(&digits, "%u", q[nq - 1]);
	while (--nq > 0)
	{
		if ((nq & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		appendStringInfo(&digits, "%04u", q[nq - 1]);
	}
	if (sticky)
		appendStringInfoChar(&digits, '1');
	result = write_wide_exact(digits.data, digits.len,
							  mixed ? FLOAT_MIDPOINT_SCALE + sticky : GQL_EXACT_QUOTIENT_SCALE,
							  left.negative != right.negative);
	pfree(digits.data);
	pfree(q);
	pfree(b);
	pfree(a);
	return result;
}

Datum
pg_gql_wide_exact_divide(PG_FUNCTION_ARGS)
{
	bytea	   *left_arg = PG_GETARG_BYTEA_PP(0);
	bytea	   *right_arg = PG_GETARG_BYTEA_PP(1);
	bytea	   *result = wide_exact_quotient(read_wide_exact(left_arg), read_wide_exact(right_arg), false);

	PG_FREE_IF_COPY(right_arg, 1);
	PG_FREE_IF_COPY(left_arg, 0);
	PG_RETURN_BYTEA_P(result);
}

Datum
pg_gql_wide_exact_to_numeric(PG_FUNCTION_ARGS)
{
	bytea	   *arg = PG_GETARG_BYTEA_PP(0);
	WideExact	value = read_wide_exact(arg);
	Size		length = value.length;
	uint32		scale = Min(value.scale, GQL_MAX_EXACT_SCALE);
	uint64		discard = value.scale - scale;
	StringInfoData text;
	Datum		result;

	if (!(length == 1 && value.digits[0] == '0'))
	{
		if (discard >= length)
			wide_exact_range();
		for (Size i = length - discard; i < length; i++)
			if (value.digits[i] != '0')
				wide_exact_range();
		length -= discard;
	}
	initStringInfo(&text);
	if (value.negative)
		appendStringInfoChar(&text, '-');
	if (length <= scale)
	{
		appendStringInfoString(&text, "0.");
		for (Size i = length; i < scale; i++)
			appendStringInfoChar(&text, '0');
		appendBinaryStringInfo(&text, value.digits, length);
	}
	else
	{
		appendBinaryStringInfo(&text, value.digits, length - scale);
		if (scale)
		{
			appendStringInfoChar(&text, '.');
			appendBinaryStringInfo(&text, value.digits + length - scale, scale);
		}
	}
	result = DirectFunctionCall3(numeric_in, CStringGetDatum(text.data),
								 ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1));
	pfree(text.data);
	PG_FREE_IF_COPY(arg, 0);
	PG_RETURN_DATUM(result);
}

/* §20.7 GR 2. Convert the full coefficient once, without first
 * fitting the fractional part into a PostgreSQL numeric. As for
 * implicit_binary64, accept finite rounded endpoints but reject a
 * nonzero value rounded to zero. Keep the operand out of diagnostics. */
Datum
pg_gql_wide_exact_to_float8(PG_FUNCTION_ARGS)
{
	bytea	   *arg = PG_GETARG_BYTEA_PP(0);
	WideExact	value = read_wide_exact(arg);
	ErrorSaveContext error = {.type = T_ErrorSaveContext};
	StringInfoData number;
	float8		result;

	initStringInfo(&number);
	if (value.negative)
		appendStringInfoChar(&number, '-');
	appendBinaryStringInfo(&number, value.digits, value.length);
	appendStringInfo(&number, "e-" INT64_FORMAT, value.scale);
	result = float8in_internal(number.data, NULL, "double precision", number.data, (Node *) &error);
	pfree(number.data);
	if (error.error_occurred || !isfinite(result) || (result == 0 && value.digits[0] != '0'))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("double precision out of range"),
				 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
	PG_FREE_IF_COPY(arg, 0);
	PG_RETURN_FLOAT8(result);
}

Datum
pg_gql_wide_exact_compare(PG_FUNCTION_ARGS)
{
	bytea	   *left_arg = PG_ARGISNULL(0) ? NULL : PG_GETARG_BYTEA_PP(0);
	bytea	   *right_arg = PG_ARGISNULL(1) ? NULL : PG_GETARG_BYTEA_PP(1);
	WideExact	left = {0};
	WideExact	right = {0};
	int			result = 0;

	if (left_arg)
		left = read_wide_exact(left_arg);
	if (right_arg)
		right = read_wide_exact(right_arg);
	if (!left_arg || !right_arg)
	{
		if (left_arg)
			PG_FREE_IF_COPY(left_arg, 0);
		if (right_arg)
			PG_FREE_IF_COPY(right_arg, 1);
		PG_RETURN_NULL();
	}
	if (left.negative != right.negative)
		result = left.negative ? -1 : 1;
	else
	{
		result = wide_exact_magnitude_compare(left, right);
		if (left.negative)
			result = -result;
	}
	PG_FREE_IF_COPY(right_arg, 1);
	PG_FREE_IF_COPY(left_arg, 0);
	PG_RETURN_INT32(result);
}

/* Reduce only the result, after cancellation and carry propagation.
 * A trailing sticky digit preserves the side of every binary64 midpoint
 * without requiring a SQL numeric capable of holding the full product. */
static float8
wide_float_result(WideExact value)
{
	int64		exponent = (int64) value.length - value.scale;
	Size		count;
	StringInfoData text;
	Datum		exact;
	float8		result;

	if (value.digits[0] == '0')
		return 0.0;
	if (exponent > DBL_MAX_10_EXP + 1)
		gql_request_float_range_error(true);
	if (exponent < -323)
		gql_request_float_range_error(false);
	count = Min(value.length, (Size) (exponent + FLOAT_MIDPOINT_SCALE));
	initStringInfo(&text);
	if (value.negative)
		appendStringInfoChar(&text, '-');
	appendBinaryStringInfo(&text, value.digits, count);
	for (Size i = count; i < value.length; i++)
	{
		if ((i & 4095) == 0)
			CHECK_FOR_INTERRUPTS();
		if (value.digits[i] != '0')
		{
			appendStringInfoChar(&text, '1');
			count++;
			break;
		}
	}
	appendStringInfo(&text, "e%d", (int) exponent - (int) count);
	exact = DirectFunctionCall3(numeric_in, CStringGetDatum(text.data),
								ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1));
	pfree(text.data);
	result = gql_float_from_exact_result(exact, true);
	pfree(DatumGetPointer(exact));
	return result;
}

/* §20.21. Keep the exact operand private until the operation with the
 * full binary64 expansion. The final conversion checks the unrounded
 * magnitude, unlike the implicit result conversion of a CASE. */
Datum
pg_gql_wide_float_arithmetic(PG_FUNCTION_ARGS)
{
	bytea	   *arg = PG_GETARG_BYTEA_PP(0);
	WideExact	exact = read_wide_exact(arg);
	float8		f = PG_GETARG_FLOAT8(1);
	int32		op = PG_GETARG_INT32(2);
	bool		first = PG_GETARG_BOOL(3);
	bool		zero = exact.digits[0] == '0';
	bool		divide = op == GQL_SCALAR_DIVIDE;
	bool		product = divide || op == GQL_SCALAR_MULTIPLY;
	int64		exponent = (int64) exact.length - exact.scale;
	Numeric		converted;
	Datum		floating;
	Datum		left;
	Datum		right;
	bytea	   *total;
	float8		result;

	if (!isfinite(f))
		ereport(ERROR, (errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						errmsg("GQL mixed arithmetic requires finite operands")));
	if (!product && op != GQL_SCALAR_ADD && op != GQL_SCALAR_SUBTRACT)
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("invalid GQL mixed arithmetic operator")));
	if (divide && (first ? zero : f == 0))
		ereport(ERROR, (errcode(ERRCODE_DIVISION_BY_ZERO),
						errmsg("division by zero"),
						gql_status_detail(ERRCODE_DIVISION_BY_ZERO)));
	if (product && (zero || f == 0))
	{
		bool		negative = (signbit(f) != 0) != exact.negative;

		PG_FREE_IF_COPY(arg, 0);
		PG_RETURN_FLOAT8(negative ? -0.0 : 0.0);
	}
	/* A tiny addend below 10^-324 is less than half the smallest
	 * binary64 spacing. Only its direction matters for the strict
	 * endpoint checks. Do not pad the peer to an arbitrary scale. */
	if (!product && (zero || exponent < -323))
	{
		bool		subtract = op == GQL_SCALAR_SUBTRACT;
		bool		negative = exact.negative != (first && subtract);

		result = !first && subtract ? -f : f;
		if (zero && f == 0)
			result = first && subtract ? f : 0.0;
		else if (!zero)
		{
			bool		increases = (signbit(result) != 0) == negative;

			if (f == 0 || (!increases && fabs(f) == DBL_TRUE_MIN))
				gql_request_float_range_error(false);
			if (increases && fabs(f) == DBL_MAX)
				gql_request_float_range_error(true);
		}
		PG_FREE_IF_COPY(arg, 0);
		PG_RETURN_FLOAT8(result);
	}
	/* Beyond twice the binary64 decimal span no finite nonzero peer
	 * can bring a product or quotient back into range. Avoid building
	 * an out-of-range exact intermediate, including for a huge scale. */
	if (exponent > 650 || (product && exponent < -650))
		gql_request_float_range_error((exponent > 0) != (divide && first));
	converted = gql_exact_float_numeric(f);
	floating = DirectFunctionCall1(pg_gql_wide_exact_from_numeric, NumericGetDatum(converted));
	pfree(converted);
	left = first ? floating : PointerGetDatum(arg);
	right = first ? PointerGetDatum(arg) : floating;
	if (divide)
		total = wide_exact_quotient(read_wide_exact(DatumGetByteaPP(left)),
									read_wide_exact(DatumGetByteaPP(right)), true);
	else if (product)
		total = DatumGetByteaP(DirectFunctionCall2(pg_gql_wide_exact_multiply, left, right));
	else
		total = DatumGetByteaP(DirectFunctionCall3(pg_gql_wide_exact_add, left, right,
												   BoolGetDatum(op == GQL_SCALAR_SUBTRACT)));
	result = wide_float_result(read_wide_exact(total));
	pfree(total);
	pfree(DatumGetPointer(floating));
	PG_FREE_IF_COPY(arg, 0);
	PG_RETURN_FLOAT8(result);
}
