/* SPDX-License-Identifier: MIT */

#include "postgres.h"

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

/* Private transient value: versioned header, sign, big-endian scale, decimal coefficient. */
typedef struct WideExact
{
	const char *digits;
	Size		length;
	uint32		scale;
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

	if (size < 9 || data[0] != 'G' || data[1] != 'W' || data[2] != 1 || data[3] > 1)
		invalid_wide_exact();
	result.scale = ((uint32) data[4] << 24) | ((uint32) data[5] << 16) |
		((uint32) data[6] << 8) | data[7];
	result.negative = data[3] != 0;
	result.digits = (const char *) data + 8;
	result.length = size - 8;
	if (result.scale > GQL_MAX_DECLARED_EXACT_SCALE ||
		result.length > (uint64) GQL_MAX_EXACT_INTEGER_DIGITS + result.scale ||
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
write_wide_exact(const char *digits, Size length, uint32 scale, bool negative)
{
	bytea	   *result;
	unsigned char *data;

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
	if (!AllocSizeIsValid(length + VARHDRSZ + 8))
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL exact value exceeds the allocation limit")));
	result = palloc(length + VARHDRSZ + 8);
	SET_VARSIZE(result, length + VARHDRSZ + 8);
	data = (unsigned char *) VARDATA(result);
	data[0] = 'G';
	data[1] = 'W';
	data[2] = 1;
	data[3] = negative;
	data[4] = scale >> 24;
	data[5] = scale >> 16;
	data[6] = scale >> 8;
	data[7] = scale;
	memcpy(data + 8, digits, length);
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
	StringInfoData digits;
	bytea	   *result;

	if (scale > GQL_MAX_DECLARED_EXACT_SCALE)
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL exact result scale exceeds the descriptor limit")));
	if (count > MaxAllocSize / sizeof(uint32) ||
		left.length > MaxAllocSize - right.length - VARHDRSZ - 8)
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
	initStringInfo(&digits);
	appendStringInfo(&digits, "%u", product[count - 1]);
	while (--count > 0)
		appendStringInfo(&digits, "%04u", product[count - 1]);
	result = write_wide_exact(digits.data, digits.len, scale, left.negative != right.negative);
	pfree(digits.data);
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
	uint32		scale = Max(left.scale, right.scale);
	bool		add;
	Size		left_padding;
	Size		right_padding;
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
	left_padding = scale - left.scale;
	right_padding = scale - right.scale;
	length = Max(left.length == 1 && left.digits[0] == '0' ? 0 : left.length + left_padding,
				 right.length == 1 && right.digits[0] == '0' ? 0 : right.length + right_padding);
	if (length > MaxAllocSize - VARHDRSZ - 9)
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL exact addition exceeds the allocation limit")));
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

Datum
pg_gql_wide_exact_divide(PG_FUNCTION_ARGS)
{
	bytea	   *left_arg = PG_GETARG_BYTEA_PP(0);
	bytea	   *right_arg = PG_GETARG_BYTEA_PP(1);
	WideExact	left = read_wide_exact(left_arg);
	WideExact	right = read_wide_exact(right_arg);
	int64		shift = (int64) right.scale - left.scale + GQL_EXACT_QUOTIENT_SCALE + 1;
	int64		length = (int64) left.length + shift;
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
	{
		result = write_wide_exact("0", 1, GQL_EXACT_QUOTIENT_SCALE, false);
		PG_FREE_IF_COPY(right_arg, 1);
		PG_FREE_IF_COPY(left_arg, 0);
		PG_RETURN_BYTEA_P(result);
	}
	/* Compute one guard digit. A negative shift truncates the coefficient:
	 * floor(floor(A / 10^k) / B) = floor(A / (B * 10^k)). Neither
	 * extreme scales nor discarded fractional zeros need an aligned string. */
	if (length < (int64) right.length)
		wide_exact_range();
	if (length - right.length > GQL_MAX_EXACT_INTEGER_DIGITS + GQL_EXACT_QUOTIENT_SCALE + 1)
		wide_exact_range();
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
	while (nq > 1 && q[nq - 1] == 0)
		nq--;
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
	result = write_wide_exact(digits.data, digits.len, GQL_EXACT_QUOTIENT_SCALE,
							  left.negative != right.negative);
	pfree(digits.data);
	pfree(q);
	pfree(b);
	pfree(a);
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
	uint32		discard = value.scale - scale;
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
	appendStringInfo(&number, "e-%u", value.scale);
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
