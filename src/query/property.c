/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include <float.h>
#include <math.h>

#ifdef USE_ICU
#include <unicode/uchar.h>
#include <unicode/ucol.h>
#include <unicode/ulocdata.h>
#include <unicode/unorm2.h>
#include <unicode/ustring.h>
#endif

#include "access/htup_details.h"
#include "catalog/pg_collation_d.h"
#include "catalog/pg_type_d.h"
#include "common/hashfn.h"
#include "common/shortest_dec.h"
#include "common/unicode_case.h"
#include "common/unicode_category.h"
#include "common/unicode_norm_table.h"
#include "common/unicode_version.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "funcapi.h"
#include "lib/stringinfo.h"
#include "libpq/pqformat.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/miscnodes.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/float.h"
#include "utils/fmgrprotos.h"
#include "utils/hsearch.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/typcache.h"
#include "utils/varlena.h"

#include "query.h"
#include "character_domain.h"
#include "count_domain.h"
#include "decimal_domain.h"
#include "assignment_domain.h"
#include "assignment_check.h"
#include "assignment_retry.h"
#include "property_checks.h"
#include "jsonb_comparison.h"
#include "assignment_word.h"
#include "assignment_inputs.h"
#include "byte_assignment.h"
#include "truth_domain.h"
#include "utf8_domain.h"
#include "character_assignment.h"
#include "property_types.h"

PG_FUNCTION_INFO_V1(pg_gql_cast_property);
PG_FUNCTION_INFO_V1(pg_gql_cure_property);
PG_FUNCTION_INFO_V1(pg_gql_property_satisfies);
PG_FUNCTION_INFO_V1(pg_gql_check_type_bounds);
PG_FUNCTION_INFO_V1(pg_gql_assign_scalar);
PG_FUNCTION_INFO_V1(pg_gql_assign_components);
PG_FUNCTION_INFO_V1(pg_gql_assign_tree);
PG_FUNCTION_INFO_V1(pg_gql_check_assignment);
PG_FUNCTION_INFO_V1(pg_gql_scalar_is_typed);
PG_FUNCTION_INFO_V1(pg_gql_property_frame_to_jsonb);
PG_FUNCTION_INFO_V1(pg_gql_scalar_group_key);
PG_FUNCTION_INFO_V1(pg_gql_tagged_extremum);
PG_FUNCTION_INFO_V1(pg_gql_multiply_exact);
PG_FUNCTION_INFO_V1(pg_gql_divide_exact);
PG_FUNCTION_INFO_V1(pg_gql_request_exact_arithmetic);
PG_FUNCTION_INFO_V1(pg_gql_request_float_arithmetic);
PG_FUNCTION_INFO_V1(pg_gql_request_int4_negate);
PG_FUNCTION_INFO_V1(pg_gql_request_int8_negate);
PG_FUNCTION_INFO_V1(pg_gql_float_unary_fn);
PG_FUNCTION_INFO_V1(pg_gql_float_binary_fn);
PG_FUNCTION_INFO_V1(pg_gql_numeric_mod);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_exact_int);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_numeric_fn);
PG_FUNCTION_INFO_V1(pg_gql_request_sum_step);
PG_FUNCTION_INFO_V1(pg_gql_request_sum_final);
PG_FUNCTION_INFO_V1(pg_gql_unit_avg_exact);
PG_FUNCTION_INFO_V1(pg_gql_avg_exact_step);
PG_FUNCTION_INFO_V1(pg_gql_avg_exact_final);
PG_FUNCTION_INFO_V1(pg_gql_float_to_jsonb);
PG_FUNCTION_INFO_V1(pg_gql_float_to_exact_numeric);
PG_FUNCTION_INFO_V1(pg_gql_float_sum_result);
PG_FUNCTION_INFO_V1(pg_gql_float_avg_step);
PG_FUNCTION_INFO_V1(pg_gql_float_avg_final);
PG_FUNCTION_INFO_V1(pg_gql_request_float_avg_final);
PG_FUNCTION_INFO_V1(pg_gql_float_exact_arithmetic);
PG_FUNCTION_INFO_V1(pg_gql_compare_float_scalar);
PG_FUNCTION_INFO_V1(pg_gql_string_concat);
PG_FUNCTION_INFO_V1(pg_gql_string_normalize);
PG_FUNCTION_INFO_V1(pg_gql_string_case);
PG_FUNCTION_INFO_V1(pg_gql_string_trim);
PG_FUNCTION_INFO_V1(pg_gql_string_slice);
PG_FUNCTION_INFO_V1(pg_gql_equal_scalars);
PG_FUNCTION_INFO_V1(pg_gql_compare_property_string);
PG_FUNCTION_INFO_V1(pg_gql_compare_open_property);
PG_FUNCTION_INFO_V1(pg_gql_uca_compare);
PG_FUNCTION_INFO_V1(pg_gql_test_uca_versions);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_boolean);
PG_FUNCTION_INFO_V1(pg_gql_eval_boolean_properties);
PG_FUNCTION_INFO_V1(pg_gql_eval_scalar_properties);
PG_FUNCTION_INFO_V1(pg_gql_wide_exact_replay);
PG_FUNCTION_INFO_V1(pg_gql_deferred_exact);
PG_FUNCTION_INFO_V1(pg_gql_deferred_float);
PG_FUNCTION_INFO_V1(pg_gql_wide_float_replay);
PG_FUNCTION_INFO_V1(pg_gql_eval_unit_scalar_properties);
PG_FUNCTION_INFO_V1(pg_gql_eval_unit_identity);
PG_FUNCTION_INFO_V1(pg_gql_eval_unit_jsonb);
PG_FUNCTION_INFO_V1(pg_gql_eval_scalar_prefix);
PG_FUNCTION_INFO_V1(pg_gql_eval_unit_scalar_prefix);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_numeric);
PG_FUNCTION_INFO_V1(pg_gql_numeric_cast_value);
PG_FUNCTION_INFO_V1(pg_gql_unsigned_numeric_cast_value);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_float);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_sign);
PG_FUNCTION_INFO_V1(pg_gql_jsonb_exact_scalar);
PG_FUNCTION_INFO_V1(pg_gql_jsonb_scalar);
PG_FUNCTION_INFO_V1(pg_gql_wide_number_step);
PG_FUNCTION_INFO_V1(pg_gql_wide_number_compare);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_arithmetic);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_char_length);
PG_FUNCTION_INFO_V1(pg_gql_require_property_string);
PG_FUNCTION_INFO_V1(pg_gql_property_string_concat);
PG_FUNCTION_INFO_V1(pg_gql_property_string_normalized);
PG_FUNCTION_INFO_V1(pg_gql_property_string_normalize);
PG_FUNCTION_INFO_V1(pg_gql_property_string_case);
PG_FUNCTION_INFO_V1(pg_gql_property_string_trim);
PG_FUNCTION_INFO_V1(pg_gql_property_string_slice);
PG_FUNCTION_INFO_V1(pg_gql_compare_ordered_scalars);
PG_FUNCTION_INFO_V1(pg_gql_sort_scalars);
PG_FUNCTION_INFO_V1(pg_gql_request_sort_scalars);
PG_FUNCTION_INFO_V1(pg_gql_request_sort_property_scalars);
PG_FUNCTION_INFO_V1(pg_gql_distinct_scalar_domain_trans);
PG_FUNCTION_INFO_V1(pg_gql_min_scalar_trans);
PG_FUNCTION_INFO_V1(pg_gql_max_scalar_trans);
PG_FUNCTION_INFO_V1(pg_gql_request_min_scalar_trans);
PG_FUNCTION_INFO_V1(pg_gql_request_max_scalar_trans);
PG_FUNCTION_INFO_V1(pg_gql_set_function_operand);
PG_FUNCTION_INFO_V1(pg_gql_percentile);
PG_FUNCTION_INFO_V1(pg_gql_bytea_trim);

typedef enum GqlPropertyStatus
{
	GQL_PROPERTY_OK,
	GQL_PROPERTY_NULL,
	GQL_PROPERTY_TYPE_MISMATCH,
	GQL_PROPERTY_FRACTIONAL,
	GQL_PROPERTY_OUT_OF_RANGE
} GqlPropertyStatus;

static int numeric_compare_integer(Numeric number, int32 value);

/* §4.16.5.2, IA005/IA006. The direct expression path (JSONB numbers)
 * and the compiled path (property frames) must round the same decimal
 * once at binary64 precision. Do not expose the source in diagnostics.
 * Implicit casts accept a rounded finite endpoint. Strict assignment
 * and arithmetic additionally check the original magnitude below. */
static bool
implicit_binary64(Numeric exact, float8 *result)
{
	*result = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow, NumericGetDatum(exact)));
	return isfinite(*result) && (*result != 0 || numeric_compare_integer(exact, 0) == 0);
}

static GqlPropertyStatus
convert_property(Jsonb *value, Oid type, Datum *result, bool explicit_request)
{
	/*
	 * Convert a scalar Jsonb property value into the target PostgreSQL type
	 * Datum, reporting NULL, type mismatch, fractional, or range status codes
	 * for caller-specific diagnostics.
	 */
	JsonbValue	scalar;

	if (value == NULL)
		return GQL_PROPERTY_NULL;
	if (!JsonbExtractScalar(&value->root, &scalar))
		return GQL_PROPERTY_TYPE_MISMATCH;
	if (scalar.type == jbvNull)
		return GQL_PROPERTY_NULL;
	/* §20.8 GR 4 j v and q. An explicit request CAST may cross
	 * the Boolean/string boundary. Ordinary operand checks and
	 * IS TYPED must never parse a string as a Boolean. */
	if (explicit_request && scalar.type == jbvBool && type == TEXTOID)
	{
		*result = CStringGetTextDatum(scalar.val.boolean ? "TRUE" : "FALSE");
		return GQL_PROPERTY_OK;
	}
	if (explicit_request && scalar.type == jbvString && type == BOOLOID)
	{
		const char *s = scalar.val.string.val;
		int			len = scalar.val.string.len;

		/* IV023 is U+0020. Accept complete GQL literals only. */
		while (len && *s == ' ')
		{
			s++;
			len--;
		}
		while (len && s[len - 1] == ' ')
			len--;
		if (len == 4 && !pg_strncasecmp(s, "TRUE", 4))
			*result = BoolGetDatum(true);
		else if (len == 5 && !pg_strncasecmp(s, "FALSE", 5))
			*result = BoolGetDatum(false);
		else if (len == 7 && !pg_strncasecmp(s, "UNKNOWN", 7))
			return GQL_PROPERTY_NULL;
		else
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST),
					 errmsg("invalid character value for GQL Boolean cast"),
					 gql_status_detail(ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST)));
		return GQL_PROPERTY_OK;
	}
	if (scalar.type == jbvBool && type == BOOLOID)
	{
		if (result != NULL)
			*result = BoolGetDatum(scalar.val.boolean);
		return GQL_PROPERTY_OK;
	}
	if (scalar.type == jbvString && type == TEXTOID)
	{
		if (result != NULL)
			*result = PointerGetDatum(cstring_to_text_with_len(scalar.val.string.val, scalar.val.string.len));
		return GQL_PROPERTY_OK;
	}
	if (scalar.type == jbvString &&
		(type == BYTEAOID || type == DATEOID || type == TIMEOID || type == TIMETZOID ||
		 type == TIMESTAMPOID || type == TIMESTAMPTZOID || type == INTERVALOID))
	{
		char	   *str = pnstrdup(scalar.val.string.val, scalar.val.string.len);
		Oid			typinput;
		Oid			typioparam;
		FmgrInfo	flinfo;
		ErrorSaveContext escontext = {.type = T_ErrorSaveContext};
		Datum		converted = (Datum) 0;
		bool		ok;

		if (type == BYTEAOID && !(str[0] == '\\' && str[1] == 'x'))
		{
			size_t		slen = strlen(str);

			if ((slen % 2) == 0)
			{
				size_t		nbytes = slen / 2;
				bytea	   *bytes = (bytea *) palloc(VARHDRSZ + nbytes);

				SET_VARSIZE(bytes, VARHDRSZ + nbytes);
				if (nbytes > 0)
					(void) hex_decode(str, slen, VARDATA(bytes));
				pfree(str);
				if (result != NULL)
					*result = PointerGetDatum(bytes);
				return GQL_PROPERTY_OK;
			}
		}

		getTypeInputInfo(type, &typinput, &typioparam);
		fmgr_info(typinput, &flinfo);
		ok = InputFunctionCallSafe(&flinfo,
								   str, typioparam, -1, (Node *) &escontext, &converted);
		pfree(str);
		if (!ok || escontext.error_occurred)
			return GQL_PROPERTY_TYPE_MISMATCH;
		if (result != NULL)
			*result = converted;
		return GQL_PROPERTY_OK;
	}
	if (scalar.type == jbvNumeric)
	{
		Numeric		number = scalar.val.numeric;

		if (type == NUMERICOID)
		{
			if (result != NULL)
				*result = NumericGetDatum(number);
			return GQL_PROPERTY_OK;
		}
		if (type == FLOAT8OID)
		{
			float8		converted;

			if (!implicit_binary64(number, &converted))
				return GQL_PROPERTY_OUT_OF_RANGE;
			if (result != NULL)
				*result = Float8GetDatum(converted);
			return GQL_PROPERTY_OK;
		}
		if (type == INT4OID || type == INT8OID)
		{
			bool		overflow = false;

			if (numeric_is_nan(number) || numeric_is_inf(number) ||
				DatumGetInt32(DirectFunctionCall1(numeric_min_scale, NumericGetDatum(number))) != 0)
				return GQL_PROPERTY_FRACTIONAL;
			if (type == INT4OID)
			{
				int32		converted = numeric_int4_opt_error(number, &overflow);

				if (!overflow && result != NULL)
					*result = Int32GetDatum(converted);
			}
			else
			{
				int64		converted = numeric_int8_opt_error(number, &overflow);

				if (!overflow && result != NULL)
					*result = Int64GetDatum(converted);
			}
			return overflow ? GQL_PROPERTY_OUT_OF_RANGE : GQL_PROPERTY_OK;
		}
	}
	return GQL_PROPERTY_TYPE_MISMATCH;
}

static void
check_value_length(Jsonb *value, bool request)
{
	JsonbIterator *iter;
	JsonbIteratorToken token;
	JsonbValue	item;

	if (VARSIZE_ANY_EXHDR(value) <= GQL_MAX_STRING_CHARS)
		return;
	iter = JsonbIteratorInit(&value->root);
	while ((token = JsonbIteratorNext(&iter, &item, false)) != WJB_DONE)
	{
		if ((token == WJB_ELEM || token == WJB_VALUE) && item.type == jbvString &&
			item.val.string.len > GQL_MAX_STRING_CHARS &&
			pg_mbstrlen_with_len(item.val.string.val, item.val.string.len) > GQL_MAX_STRING_CHARS)
			ereport(ERROR,
					(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
					 errmsg("GQL property value contains a string longer than %d characters",
							GQL_MAX_STRING_CHARS),
					 request ? gql_status_detail(ERRCODE_STRING_DATA_RIGHT_TRUNCATION) : 0));
	}
}

static Datum
cast_property(Jsonb *value, Oid type, bool *isnull, int type_sqlstate, bool request)
{
	Datum		result;

	*isnull = false;
	if (value != NULL)
		check_value_length(value, request);
	if (type == JSONBOID)
	{
		JsonbValue	scalar;

		*isnull = value == NULL ||
			(JsonbExtractScalar(&value->root, &scalar) && scalar.type == jbvNull);
		return *isnull ? (Datum) 0 : JsonbPGetDatum(value);
	}
	switch (convert_property(value, type, &result, request && type_sqlstate == ERRCODE_DATATYPE_MISMATCH))
	{
		case GQL_PROPERTY_OK:
			return result;
		case GQL_PROPERTY_NULL:
			*isnull = true;
			return (Datum) 0;
		case GQL_PROPERTY_FRACTIONAL:
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("GQL property cast to %s requires an integral JSON number",
							format_type_be(type))));
			break;
		case GQL_PROPERTY_OUT_OF_RANGE:
			ereport(ERROR,
					(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
					 errmsg("%s out of range", format_type_be(type)),
					 request ? gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE) : 0));
			break;
		case GQL_PROPERTY_TYPE_MISMATCH:
			ereport(ERROR,
					(errcode(type_sqlstate),
					 errmsg("GQL property value does not have the JSON type required for %s",
							format_type_be(type)),
					 type_sqlstate == GQL_STATUS_INVALID_VALUE_TYPE ? gql_status_detail(type_sqlstate) : 0));
			break;
	}
	pg_unreachable();
}

Datum
gql_cast_property(Jsonb *value, Oid type, bool *isnull, bool request)
{
	return cast_property(value, type, isnull, ERRCODE_DATATYPE_MISMATCH, request);
}

static bool
request_diagnostics(FunctionCallInfo fcinfo, int argument)
{
	return PG_NARGS() > argument && !PG_ARGISNULL(argument) && PG_GETARG_BOOL(argument);
}

static Datum
call_property_cast(FunctionCallInfo fcinfo, int type_sqlstate, bool request)
{
	Oid		   *cached_type = (Oid *) fcinfo->flinfo->fn_extra;
	Oid			type;
	bool		isnull;
	Datum		result;

	if (cached_type != NULL)
		type = *cached_type;
	else
	{
		type = get_fn_expr_rettype(fcinfo->flinfo);
		if (type != JSONBOID && gql_property_sql_type(type) == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("unsupported GQL property cast type")));
		if (OidIsValid(type))
		{
			cached_type = MemoryContextAlloc(fcinfo->flinfo->fn_mcxt, sizeof(Oid));
			*cached_type = type;
			fcinfo->flinfo->fn_extra = cached_type;
		}
	}
	result = cast_property(PG_ARGISNULL(0) ? NULL : PG_GETARG_JSONB_P(0), type, &isnull,
						   type_sqlstate, request);
	if (isnull)
		PG_RETURN_NULL();
	return result;
}

Datum
pg_gql_cast_property(PG_FUNCTION_ARGS)
{
	return call_property_cast(fcinfo, ERRCODE_DATATYPE_MISMATCH, request_diagnostics(fcinfo, 2));
}

Datum
pg_gql_cure_property(PG_FUNCTION_ARGS)
{
	return call_property_cast(fcinfo, GQL_STATUS_INVALID_VALUE_TYPE, true);
}

static void
report_null_set_operand(bool request)
{
	request = request && gql_record_request_warning(GQL_STATUS_NULL_ELIMINATED);
	ereport(WARNING,
			(errcode(GQL_STATUS_NULL_ELIMINATED),
			 errmsg("null value eliminated in GQL set function"),
			 request ? gql_status_detail(GQL_STATUS_NULL_ELIMINATED) : 0));
}

Datum
pg_gql_set_function_operand(PG_FUNCTION_ARGS)
{
	if (PG_ARGISNULL(0))
	{
		report_null_set_operand(PG_NARGS() == 3 && !PG_ARGISNULL(1) && PG_GETARG_BOOL(1) &&
								!PG_ARGISNULL(2) && gql_request_origin(PG_GETARG_INT64(2)));
		PG_RETURN_NULL();
	}
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

static void
require_finite_exact_operands(Numeric left, Numeric right, bool request)
{
	if (numeric_is_nan(left) || numeric_is_inf(left) ||
		numeric_is_nan(right) || numeric_is_inf(right))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL exact arithmetic requires finite operands"),
				 request ? gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE) : 0));
}

static void
report_request_division_by_zero(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_DIVISION_BY_ZERO),
			 errmsg("division by zero"),
			 gql_status_detail(ERRCODE_DIVISION_BY_ZERO)));
}

static void
report_request_negation_overflow(Oid type)
{
	ereport(ERROR,
			(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
			 errmsg("%s out of range", format_type_be(type)),
			 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
}

static int32
negate_integer(int32 value, bool request)
{
	if (request && value == PG_INT32_MIN)
		report_request_negation_overflow(INT4OID);
	return DatumGetInt32(DirectFunctionCall1(int4um, Int32GetDatum(value)));
}

Datum
pg_gql_request_int4_negate(PG_FUNCTION_ARGS)
{
	int32		value = PG_GETARG_INT32(0);

	if (PG_NARGS() > 1 && PG_GETARG_BOOL(1) && value >= 0)
		PG_RETURN_INT32(value);
	PG_RETURN_INT32(negate_integer(value, true));
}

Datum
pg_gql_request_int8_negate(PG_FUNCTION_ARGS)
{
	int64		value = PG_GETARG_INT64(0);

	if (PG_NARGS() > 1 && PG_GETARG_BOOL(1) && value >= 0)
		PG_RETURN_INT64(value);
	if (value == PG_INT64_MIN)
		report_request_negation_overflow(INT8OID);
	PG_RETURN_DATUM(DirectFunctionCall1(int8um, Int64GetDatum(value)));
}

static void
report_float_range_error(bool overflow, bool request)
{
	if (!request)
	{
		if (overflow)
			float_overflow_error();
		float_underflow_error();
	}
	gql_request_float_range_error(overflow);
}

void
gql_request_float_range_error(bool overflow)
{
	ereport(ERROR,
			(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
			 overflow ? errmsg("value out of range: overflow") : errmsg("value out of range: underflow"),
			 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
}

static float8
float_product(float8 left, float8 right, bool divide, bool request)
{
	float8		result;

	if (!request)
		return divide ? float8_div(left, right) : float8_mul(left, right);
	/* Match PostgreSQL's native checks, but attach the request status at this call site. */
	if (divide && right == 0.0 && !isnan(left))
		report_request_division_by_zero();
	result = divide ? left / right : left * right;
	if (unlikely(isinf(result)) && !isinf(left) && (divide || !isinf(right)))
		report_float_range_error(true, request);
	if (unlikely(result == 0.0) && left != 0.0 && (divide ? !isinf(right) : right != 0.0))
		report_float_range_error(false, request);
	/* A product or quotient just above DBL_MAX can round back to it.
	 * A fused subtraction recovers the sign of the unrounded excess. */
	if (unlikely(fabs(result) == DBL_MAX))
	{
		float8		excess = divide ? fma(-DBL_MAX, fabs(right), fabs(left)) :
			fma(fabs(left), fabs(right), -DBL_MAX);

		if (excess > 0.0)
			report_float_range_error(true, request);
	}
	if (fabs(result) == DBL_TRUE_MIN)
	{
		const int	minimum = DBL_MIN_EXP - DBL_MANT_DIG;
		int			left_exp;
		int			right_exp;
		float8		x = frexp(fabs(left), &left_exp);
		float8		y = frexp(fabs(right), &right_exp);
		int			exponent = divide ? left_exp - right_exp : left_exp + right_exp;
		bool		below_minimum;

		/* The unrounded magnitude may be below the least subnormal. */
		if (divide)
			below_minimum = exponent < minimum || (exponent == minimum && x < y);
		else
			below_minimum = exponent <= minimum ||
				(exponent == minimum + 1 && fma(x, y, -0.5) < 0.0);
		if (below_minimum)
			report_float_range_error(false, request);
	}
	return result;
}

static float8
float_arithmetic(float8 left, float8 right, int32 operation, bool request)
{
	float8		result;

	switch (operation)
	{
		case GQL_SCALAR_MULTIPLY:
		case GQL_SCALAR_DIVIDE:
			return float_product(left, right, operation == GQL_SCALAR_DIVIDE, request);
		case GQL_SCALAR_ADD:
		case GQL_SCALAR_SUBTRACT:
			if (!request)
				return operation == GQL_SCALAR_ADD ? float8_pl(left, right) : float8_mi(left, right);
			result = operation == GQL_SCALAR_ADD ? left + right : left - right;
			if (unlikely(isinf(result)) && !isinf(left) && !isinf(right))
				report_float_range_error(true, request);
			if (unlikely(fabs(result) == DBL_MAX))
			{
				float8		a = fabs(left);
				float8		b = fabs(right);
				bool		same_sign = (left < 0.0) == (right < 0.0);

				/* For like-signed addends reaching the endpoint, the larger
				 * is at least DBL_MAX/2, so this subtraction is exact. */
				if ((operation == GQL_SCALAR_ADD ? same_sign : !same_sign) &&
					Min(a, b) > DBL_MAX - Max(a, b))
					report_float_range_error(true, request);
			}
			return result;
		default:
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("invalid GQL arithmetic operator")));
			pg_unreachable();
	}
}

static Numeric
numeric_fractional_suffix(Numeric value, int digits)
{
	char	   *decimal = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(value)));
	Numeric		suffix;

	/* The caller bounds digits by the finite operand's display scale. */
	suffix = DatumGetNumeric(DirectFunctionCall3(numeric_in,
											   CStringGetDatum(decimal + strlen(decimal) - digits),
											   ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1)));
	pfree(decimal);
	return suffix;
}

static bool
exact_product_fits_scale(Numeric left, Numeric right, int excess)
{
	Numeric		left_suffix = numeric_fractional_suffix(left, excess);
	Numeric		right_suffix = numeric_fractional_suffix(right, excess);
	Numeric		product = numeric_mul_opt_error(left_suffix, right_suffix, NULL);
	char	   *digits = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(product)));
	size_t		length = strlen(digits);
	bool		fits;

	/*
	 * Only the last excess digits of the product's integer coefficient
	 * can be lost. Terms from earlier operand digits are multiples of
	 * 10^excess. The integer suffix product fits in at most 32766 digits.
	 */
	fits = strcmp(digits, "0") == 0 ||
		(length > (size_t) excess && strspn(digits + length - excess, "0") == (size_t) excess);
	pfree(digits);
	pfree(product);
	pfree(right_suffix);
	pfree(left_suffix);
	return fits;
}

static Numeric
exact_arithmetic(Numeric left, Numeric right, int32 operation, bool request)
{
	Numeric		result;
	Numeric		zero = NULL;
	int32		scale = 0;
	bool		range_error = false;
	bool	   *have_error = request ? &range_error : NULL;

	if (request || operation == GQL_SCALAR_MULTIPLY || operation == GQL_SCALAR_DIVIDE)
		require_finite_exact_operands(left, right, request);
	switch (operation)
	{
		case GQL_SCALAR_ADD:
			result = numeric_add_opt_error(left, right, have_error);
			break;
		case GQL_SCALAR_SUBTRACT:
			result = numeric_sub_opt_error(left, right, have_error);
			break;
		case GQL_SCALAR_MULTIPLY:
			scale = DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(left))) +
				DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(right)));
			/* Each operand fits the carrier, so the excess fits either suffix. */
			if (scale > GQL_MAX_EXACT_SCALE &&
				(!request || !exact_product_fits_scale(left, right, scale - GQL_MAX_EXACT_SCALE)))
				ereport(ERROR,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("GQL exact multiplication exceeds the supported result scale"),
						 request ? gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE) : 0));
			result = numeric_mul_opt_error(left, right, have_error);
			break;
		case GQL_SCALAR_DIVIDE:
			{
				Numeric		dividend = left;

				zero = int64_to_numeric(0);
				if (request)
				{
					StaticAssertDecl(GQL_EXACT_QUOTIENT_SCALE == NUMERIC_MAX_DISPLAY_SCALE,
									 "request quotient scale must match the division scale cap");

					if (DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(right), NumericGetDatum(zero))))
						report_request_division_by_zero();
					/* Padding pins PostgreSQL's division scale without rounding the operand. */
					if (DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(left))) < GQL_EXACT_QUOTIENT_SCALE)
						dividend = DatumGetNumeric(DirectFunctionCall2(numeric_round, NumericGetDatum(left),
																	   Int32GetDatum(GQL_EXACT_QUOTIENT_SCALE)));
				}
				result = numeric_div_opt_error(dividend, right, have_error);
				if (dividend != left)
					pfree(dividend);
				break;
			}
		default:
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("invalid GQL arithmetic operator")));
			pg_unreachable();
	}
	if (range_error)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL exact arithmetic exceeds the supported result precision"),
				 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
	if (zero != NULL)
	{
		if (DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(result), NumericGetDatum(zero))) &&
			!DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(left), NumericGetDatum(zero))))
			ereport(ERROR,
					(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
					 errmsg("nonzero GQL exact quotient rounded to zero"),
					 request ? gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE) : 0));
		pfree(zero);
	}
	return result;
}

Datum
pg_gql_multiply_exact(PG_FUNCTION_ARGS)
{
	Numeric		left = PG_GETARG_NUMERIC(0);
	Numeric		right = PG_GETARG_NUMERIC(1);
	Numeric		result = exact_arithmetic(left, right, GQL_SCALAR_MULTIPLY, false);

	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_NUMERIC(result);
}

Numeric
gql_request_exact_quotient(Numeric left, Numeric right)
{
	return exact_arithmetic(left, right, GQL_SCALAR_DIVIDE, true);
}

static Datum
divide_exact_sql(PG_FUNCTION_ARGS)
{
	Numeric		left = PG_GETARG_NUMERIC(0);
	Numeric		right = PG_GETARG_NUMERIC(1);
	Numeric		result = exact_arithmetic(left, right, GQL_SCALAR_DIVIDE, request_diagnostics(fcinfo, 2));

	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_NUMERIC(result);
}

/* Request expressions use _request_exact_arithmetic. The optional
 * Boolean on _divide_exact requests a description in ordinary SQL. */
Datum
pg_gql_divide_exact(PG_FUNCTION_ARGS)
{
	return gql_host_evaluation(fcinfo, divide_exact_sql);
}

static Datum
request_exact_result(PG_FUNCTION_ARGS)
{
	Numeric		left = PG_GETARG_NUMERIC(0);
	Numeric		right = PG_GETARG_NUMERIC(1);
	Numeric		result = exact_arithmetic(left, right, PG_GETARG_INT32(2), true);

	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_NUMERIC(result);
}

Datum
pg_gql_request_exact_arithmetic(PG_FUNCTION_ARGS)
{
	return PG_NARGS() == 4 && gql_request_origin(PG_GETARG_INT64(3)) ?
		request_exact_result(fcinfo) : gql_host_evaluation(fcinfo, request_exact_result);
}

static Datum
request_float_result(PG_FUNCTION_ARGS)
{
	PG_RETURN_FLOAT8(float_arithmetic(PG_GETARG_FLOAT8(0), PG_GETARG_FLOAT8(1),
									  PG_GETARG_INT32(2), true));
}

Datum
pg_gql_request_float_arithmetic(PG_FUNCTION_ARGS)
{
	return PG_NARGS() == 4 && gql_request_origin(PG_GETARG_INT64(3)) ?
		request_float_result(fcinfo) : gql_host_evaluation(fcinfo, request_float_result);
}

static inline sigjmp_buf *
gql_property_exception_stack_frame(sigjmp_buf *frame)
{
	return frame;
}

#undef PG_TRY
#define PG_TRY(...)  \
	do { \
		sigjmp_buf *_save_exception_stack##__VA_ARGS__ = PG_exception_stack; \
		ErrorContextCallback *_save_context_stack##__VA_ARGS__ = error_context_stack; \
		sigjmp_buf _local_sigjmp_buf##__VA_ARGS__; \
		bool _do_rethrow##__VA_ARGS__ = false; \
		if (sigsetjmp(_local_sigjmp_buf##__VA_ARGS__, 0) == 0) \
		{ \
			PG_exception_stack = gql_property_exception_stack_frame(&_local_sigjmp_buf##__VA_ARGS__)

/* Aggregate finals receive transition state only. Read the generated
 * constant from the actual aggregate, not the final function's dummy
 * arguments. Window calls and direct SQL have no such origin. */
static bool
request_aggregate_origin(FunctionCallInfo fcinfo, int arity)
{
	const Aggref *agg = AggGetAggref(fcinfo);
	const TargetEntry *arg;
	const Const *id;

	if (!agg || list_length(agg->args) != arity)
		return false;
	arg = llast(agg->args);
	if (arg->resjunk || !IsA(arg->expr, Const))
		return false;
	id = (const Const *) arg->expr;
	return id->consttype == INT8OID && !id->constisnull && gql_request_origin(DatumGetInt64(id->constvalue));
}

/* Pass through the operand and state to the existing accumulator.
 * The diagnostic ID belongs to the call, not the numeric state. */
Datum
pg_gql_request_sum_step(PG_FUNCTION_ARGS)
{
	return numeric_avg_accum(fcinfo);
}

static Datum
request_sum_result(PG_FUNCTION_ARGS)
{
	MemoryContext caller = CurrentMemoryContext;
	Datum		sum;
	Oid			type = get_fn_expr_rettype(fcinfo->flinfo);

	Assert(type == NUMERICOID || type == INT8OID);
	/* Only the native accumulator's finalization, not operand evaluation. */
	PG_TRY();
	{
		sum = numeric_sum(fcinfo);
	}
	PG_CATCH();
	{
		ErrorData  *error;
		char	   *message;

		MemoryContextSwitchTo(caller);
		error = CopyErrorData();
		FlushErrorState();
		if (error->sqlerrcode != ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)
			ReThrowError(error);
		message = pstrdup(error->message);
		FreeErrorData(error);
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg_internal("%s", message),
				 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
	}
	PG_END_TRY();

	if (fcinfo->isnull)
		PG_RETURN_NULL();
	if (type == INT8OID)
	{
		bool		overflow;
		int64		result = numeric_int8_opt_error(DatumGetNumeric(sum), &overflow);

		if (overflow)
			ereport(ERROR,
					(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
					 errmsg("GQL INTEGER sum is out of range for bigint"),
					 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
		pfree(DatumGetPointer(sum));
		PG_RETURN_INT64(result);
	}
	PG_RETURN_DATUM(sum);
}

Datum
pg_gql_request_sum_final(PG_FUNCTION_ARGS)
{
	return request_aggregate_origin(fcinfo, 2) ? request_sum_result(fcinfo) :
		gql_host_evaluation(fcinfo, request_sum_result);
}

static int
request_average_scale(FunctionCallInfo fcinfo, int argno)
{
	if (PG_ARGISNULL(argno) || PG_GETARG_INT32(argno) < 0 || PG_GETARG_INT32(argno) > GQL_MAX_EXACT_SCALE)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid GQL exact average result scale")));
	return PG_GETARG_INT32(argno);
}

static void
require_average_operand(Numeric value, int scale)
{
	if (numeric_is_nan(value) || numeric_is_inf(value))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL exact average requires a finite operand")));
	if (scale >= 0 && DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(value))) > scale)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL exact average result scale is smaller than the operand scale")));
}

Datum
pg_gql_unit_avg_exact(PG_FUNCTION_ARGS)
{
	Numeric		value = PG_GETARG_NUMERIC(0);
	Numeric		one;
	Datum		result;
	int			scale = PG_NARGS() == 2 ? request_average_scale(fcinfo, 1) : -1;

	require_average_operand(value, scale);
	if (scale >= 0)
	{
		result = DirectFunctionCall2(numeric_round, NumericGetDatum(value), Int32GetDatum(scale));
		PG_FREE_IF_COPY(value, 0);
		PG_RETURN_DATUM(result);
	}
	/* Keep the usual quotient representation unless it would lose input scale. */
	if (DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(value))) > NUMERIC_MAX_DISPLAY_SCALE)
		PG_RETURN_NUMERIC(value);

	one = int64_to_numeric(1);
	result = DirectFunctionCall2(numeric_div, NumericGetDatum(value), NumericGetDatum(one));
	pfree(one);
	PG_FREE_IF_COPY(value, 0);
	PG_RETURN_DATUM(result);
}

Jsonb *
gql_float_to_jsonb(float8 value)
{
	char		decimal[DOUBLE_SHORTEST_DECIMAL_LEN];
	JsonbValue	scalar;
	Jsonb	   *result;

	if (!isfinite(value))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("non-finite GQL FLOAT cannot be stored as a JSON number")));

	/* A stored cast must round trip independently of extra_float_digits. */
	double_to_shortest_decimal_buf(value, decimal);
	scalar.type = jbvNumeric;
	scalar.val.numeric = DatumGetNumeric(DirectFunctionCall3(numeric_in, CStringGetDatum(decimal),
															ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1)));
	result = JsonbValueToJsonb(&scalar);
	pfree(scalar.val.numeric);
	return result;
}

Datum
pg_gql_float_to_jsonb(PG_FUNCTION_ARGS)
{
	PG_RETURN_JSONB_P(gql_float_to_jsonb(PG_GETARG_FLOAT8(0)));
}

static Datum
numeric_times_power(Datum value, int base, int power)
{
	Datum		result = value;
	Datum		factor;

	if (power == 0)
		return value;
	factor = NumericGetDatum(int64_to_numeric(base));
	for (; power != 0; power >>= 1)
	{
		if (power & 1)
		{
			Datum		product = DirectFunctionCall2(numeric_mul, result, factor);

			if (result != value)
				pfree(DatumGetPointer(result));
			result = product;
		}
		if (power > 1)
		{
			Datum		square = DirectFunctionCall2(numeric_mul, factor, factor);

			pfree(DatumGetPointer(factor));
			factor = square;
		}
	}
	pfree(DatumGetPointer(factor));
	return result;
}

static Numeric
numeric_from_decimal(const char *coefficient, int exponent)
{
	char	   *spelling = psprintf("%se%d", coefficient, exponent);
	Numeric		result = DatumGetNumeric(DirectFunctionCall3(numeric_in, CStringGetDatum(spelling),
															 ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1)));

	pfree(spelling);
	return result;
}

#include "average_state.h"

static Datum
avg_split_base(void)
{
	/* Leave room for 2 * INT64_MAX lower parts in a 131072-digit Numeric. */
	return NumericGetDatum(numeric_from_decimal("1", 131051));
}

#include "average_divrem.h"
#include "average_transition.h"

Datum
pg_gql_avg_exact_step(PG_FUNCTION_ARGS)
{
	GqlExactAvgState *state = PG_ARGISNULL(0) ? NULL : (GqlExactAvgState *) PG_GETARG_POINTER(0);
	MemoryContext aggregate;
	MemoryContext previous;
	Datum		low;
	Datum		high;
	int64		count;
	int			scale = PG_NARGS() >= 3 ? request_average_scale(fcinfo, 2) : -1;

	if (!AggCheckCallContext(fcinfo, &aggregate))
		elog(ERROR, "GQL exact average transition called outside an aggregate");
	count = average_step_count(state, PG_ARGISNULL(1), scale);
	if (count == 0)
	{
		if (state == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state);
	}

	low = NumericGetDatum(PG_GETARG_NUMERIC(1));
	require_average_operand(DatumGetNumeric(low), scale);
	low = average_accumulate_parts(low, state, &high);

	previous = MemoryContextSwitchTo(aggregate);
	if (state == NULL)
	{
		state = palloc0(sizeof(GqlExactAvgState));
		state->scale = scale;
	}
	else
		pfree(DatumGetPointer(state->low));
	average_store_parts(state, low, high, count);
	MemoryContextSwitchTo(previous);
	PG_RETURN_POINTER(state);
}

#include "average_scale.h"

#include "average_align.h"
#include "average_recompose.h"
#include "average_result_scale.h"
#include "average_ordinary_division.h"
#include "average_final.h"

static Datum
exact_average_result(PG_FUNCTION_ARGS)
{
	const GqlExactAvgState *state = (GqlExactAvgState *) PG_GETARG_POINTER(0);

	PG_RETURN_DATUM(average_final_result(state));
}

Datum
pg_gql_avg_exact_final(PG_FUNCTION_ARGS)
{
	return request_aggregate_origin(fcinfo, 3) ? exact_average_result(fcinfo) :
		gql_host_evaluation(fcinfo, exact_average_result);
}

Numeric
gql_exact_float_numeric(float8 value)
{
	int			exponent;
	float8		fraction = frexp(value, &exponent);
	int64		significand = (int64) ldexp(fraction, DBL_MANT_DIG);
	Datum		initial;
	Datum		coefficient;

	if (significand == 0)
		return int64_to_numeric(0);
	exponent -= DBL_MANT_DIG;
	while (exponent < 0 && significand % 2 == 0)
	{
		significand /= 2;
		exponent++;
	}

	/* For negative e, s * 2^e = (s * 5^-e) * 10^e, without rounding. */
	initial = NumericGetDatum(int64_to_numeric(significand));
	coefficient = numeric_times_power(initial, exponent < 0 ? 5 : 2, abs(exponent));
	if (coefficient != initial)
		pfree(DatumGetPointer(initial));
	if (exponent < 0)
	{
		char	   *digits = DatumGetCString(DirectFunctionCall1(numeric_out, coefficient));
		Numeric		result = numeric_from_decimal(digits, exponent);

		pfree(digits);
		pfree(DatumGetPointer(coefficient));
		return result;
	}
	return DatumGetNumeric(coefficient);
}

bool
gql_float_literal_exceeds_max(const char *decimal, float8 rounded)
{
	const char *end;
	const char *point;
	const char *first;
	long		exponent;
	int			integer_digits;
	int			required_exponent;
	Numeric		maximum;
	char	   *digits;
	bool		exceeds = false;

	/* Only magnitudes rounded to DBL_MAX can hide overflow after float8 input. */
	if (fabs(rounded) != DBL_MAX)
		return false;

	if (*decimal == '-' || *decimal == '+')
		decimal++;
	end = decimal + strcspn(decimal, "eE");
	exponent = *end == '\0' ? 0 : strtol(end + 1, NULL, 10);
	point = strchr(decimal, '.');
	first = decimal + strspn(decimal, "0.");
	integer_digits = (point != NULL ? point : end) - first;
	if (integer_digits < 0)
		integer_digits++;		/* Do not count the decimal point. */

	/* Compare the decimal exactly, without imposing numeric's scale limit. */
	maximum = gql_exact_float_numeric(DBL_MAX);
	digits = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(maximum)));
	required_exponent = (int) strlen(digits) - integer_digits;
	if (exponent != required_exponent)
		exceeds = exponent > required_exponent;
	else
	{
		const char *limit = digits;

		for (const char *p = first; p < end; p++)
		{
			char		max_digit;

			if (*p == '.')
				continue;
			max_digit = *limit != '\0' ? *limit++ : '0';
			if (*p != max_digit)
			{
				exceeds = *p > max_digit;
				break;
			}
		}
	}
	pfree(digits);
	pfree(maximum);
	return exceeds;
}

typedef struct GqlDecimalMagnitude
{
	char	   *digits;
	int			scale;
	float8		log2_estimate;
	bool		negative;
} GqlDecimalMagnitude;

static GqlDecimalMagnitude
decimal_magnitude(Numeric value)
{
	char	   *digits = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(value)));
	GqlDecimalMagnitude result = {.digits = digits, .negative = digits[0] == '-'};
	char	   *end = digits;
	bool		fractional = false;
	uint64		prefix = 0;
	int			count = 0;

	for (const char *p = digits + result.negative; *p != '\0'; p++)
	{
		if (*p == '.')
		{
			fractional = true;
			continue;
		}
		if (*p != '0' || end != digits)
			*end++ = *p;
		result.scale += fractional;
	}
	while (end != digits && end[-1] == '0')
	{
		end--;
		result.scale--;
	}
	*end = '\0';
	for (const char *p = digits; p != end && count < 16; p++, count++)
		prefix = 10 * prefix + (*p - '0');
	if (prefix != 0)
		result.log2_estimate = log2((float8) prefix) +
			((end - digits) - count - result.scale) * log2(10.0);
	return result;
}

static int
compare_binary_exponent(Datum numerator, Datum denominator, int exponent)
{
	Datum		input = exponent < 0 ? numerator : denominator;
	Datum		scaled = numeric_times_power(input, 2, abs(exponent));
	int			result = DatumGetInt32(DirectFunctionCall2(numeric_cmp,
														   exponent < 0 ? scaled : numerator,
														   exponent < 0 ? denominator : scaled));

	if (scaled != input)
		pfree(DatumGetPointer(scaled));
	return result;
}

typedef enum GqlFloatRatioMode
{
	GQL_FLOAT_RATIO_DIRECT,
	GQL_FLOAT_RATIO_REQUEST_ARITHMETIC,
	GQL_FLOAT_RATIO_REQUEST_AVERAGE
} GqlFloatRatioMode;

static bool assign_exact_float(Numeric exact, bool single, float8 *result);

static float8
round_float_ratio(Datum numerator, Datum denominator, float8 estimate, GqlFloatRatioMode mode)
{
	bool		request = mode != GQL_FLOAT_RATIO_DIRECT;
	int			exponent = Max((int) floor(estimate), DBL_MIN_EXP - 1);
	int			unit;
	Datum		scaled_numerator;
	Datum		scaled_denominator;
	Datum		quotient;
	Datum		remainder;
	Datum		doubled;
	int64		rounded;
	int			midpoint;
	float8		result;

	/*
	 * Verify the exponent with exact integer comparisons, then round the
	 * significand in units of one ULP (fixed for all subnormals).
	 */
	while (exponent > DBL_MIN_EXP - 1 && compare_binary_exponent(numerator, denominator, exponent) < 0)
		exponent--;
	while (exponent < DBL_MAX_EXP && compare_binary_exponent(numerator, denominator, exponent + 1) >= 0)
		exponent++;
	if (exponent >= DBL_MAX_EXP)
		report_float_range_error(true, request);
	unit = exponent - (DBL_MANT_DIG - 1);
	scaled_numerator = numeric_times_power(numerator, 2, Max(0, -unit));
	scaled_denominator = numeric_times_power(denominator, 2, Max(0, unit));
	quotient = numeric_quotient_remainder(scaled_numerator, scaled_denominator, &remainder);
	rounded = numeric_int8_opt_error(DatumGetNumeric(quotient), NULL);
	/* A quotient below one unit is outside the exponent range before rounding. */
	if (mode == GQL_FLOAT_RATIO_REQUEST_ARITHMETIC && rounded == 0)
		report_float_range_error(false, request);
	/* At the largest finite significand, any remainder is overflow even
	 * if it is smaller than half an ULP. */
	if (mode == GQL_FLOAT_RATIO_REQUEST_ARITHMETIC && exponent == DBL_MAX_EXP - 1 &&
		rounded == (INT64CONST(1) << DBL_MANT_DIG) - 1 &&
		numeric_compare_integer(DatumGetNumeric(remainder), 0) != 0)
		report_float_range_error(true, request);
	doubled = numeric_times_power(remainder, 2, 1);
	midpoint = DatumGetInt32(DirectFunctionCall2(numeric_cmp, doubled, scaled_denominator));
	if (scaled_numerator != numerator)
		pfree(DatumGetPointer(scaled_numerator));
	if (scaled_denominator != denominator)
		pfree(DatumGetPointer(scaled_denominator));
	pfree(DatumGetPointer(quotient));
	pfree(DatumGetPointer(remainder));
	pfree(DatumGetPointer(doubled));
	if (midpoint > 0 || (midpoint == 0 && (rounded & 1)))
		rounded++;
	if (rounded == 0)
		report_float_range_error(false, request);
	result = ldexp((float8) rounded, unit);
	if (!isfinite(result))
		report_float_range_error(true, request);
	return result;
}

static float8
mixed_float_product(float8 floating, Numeric exact, bool divide, bool float_first, bool request)
{
	Numeric		float_value = gql_exact_float_numeric(floating);
	GqlDecimalMagnitude f = decimal_magnitude(float_value);
	GqlDecimalMagnitude n = decimal_magnitude(exact);
	GqlDecimalMagnitude left = float_first ? f : n;
	GqlDecimalMagnitude right = float_first ? n : f;
	bool		negative = (signbit(floating) != 0) != n.negative;
	int			scale;
	float8		estimate;
	Datum		numerator;
	Datum		denominator;
	float8		result;

	pfree(float_value);
	if (divide && right.digits[0] == '\0')
	{
		if (request)
			report_request_division_by_zero();
		float_zero_divide_error();
	}
	if (left.digits[0] == '\0' || right.digits[0] == '\0')
	{
		pfree(f.digits);
		pfree(n.digits);
		return negative ? -0.0 : 0.0;
	}
	estimate = divide ? left.log2_estimate - right.log2_estimate :
		left.log2_estimate + right.log2_estimate;
	/* Allow a full bit of slack before allocating the integer coefficients. */
	if (estimate >= DBL_MAX_EXP + 1.0)
		report_float_range_error(true, request);
	if (estimate <= DBL_MIN_EXP - DBL_MANT_DIG - 2.0)
		report_float_range_error(false, request);
	scale = divide ? left.scale - right.scale : left.scale + right.scale;
	numerator = NumericGetDatum(numeric_from_decimal(left.digits, Max(0, -scale)));
	if (!divide)
	{
		Datum		factor = NumericGetDatum(numeric_from_decimal(right.digits, 0));
		Datum		product = DirectFunctionCall2(numeric_mul, numerator, factor);

		pfree(DatumGetPointer(numerator));
		pfree(DatumGetPointer(factor));
		numerator = product;
	}
	denominator = NumericGetDatum(numeric_from_decimal(divide ? right.digits : "1", Max(0, scale)));
	pfree(f.digits);
	pfree(n.digits);
	result = round_float_ratio(numerator, denominator, estimate,
							   request ? GQL_FLOAT_RATIO_REQUEST_ARITHMETIC : GQL_FLOAT_RATIO_DIRECT);
	pfree(DatumGetPointer(numerator));
	pfree(DatumGetPointer(denominator));
	return negative ? -result : result;
}

float8
gql_float_from_exact_result(Datum value, bool request)
{
	float8		result;

	if (!request)
		return DatumGetFloat8(DirectFunctionCall1(numeric_float8, value));
	/*
	 * Use the same endpoint checks as implicit conversion.  A throwing
	 * float8 input routine could echo a whole 147456-byte intermediate
	 * (including bound parameter values) in the request diagnostic.
	 */
	if (!assign_exact_float(DatumGetNumeric(value), false, &result))
		report_float_range_error(fabs(result) >= DBL_MAX, request);
	return result;
}

static float8
float_exact_arithmetic(float8 floating, Numeric exact, int32 operation, bool float_first, bool request)
{
	float8		result;

	if (!isfinite(floating) || numeric_is_nan(exact) || numeric_is_inf(exact))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL mixed arithmetic requires finite operands")));
	if (operation == GQL_SCALAR_MULTIPLY || operation == GQL_SCALAR_DIVIDE)
		result = mixed_float_product(floating, exact, operation == GQL_SCALAR_DIVIDE, float_first, request);
	else if (operation != GQL_SCALAR_ADD && operation != GQL_SCALAR_SUBTRACT)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid GQL mixed arithmetic operator")));
	else if (floating == 0.0)
	{
		/* Adding zero does not round twice; native arithmetic keeps its sign. */
		float8		other = gql_float_from_exact_result(NumericGetDatum(exact), request);
		float8		left = float_first ? floating : other;
		float8		right = float_first ? other : floating;

		result = operation == GQL_SCALAR_SUBTRACT ? left - right : left + right;
	}
	else
	{
		Numeric		converted = gql_exact_float_numeric(floating);
		Numeric		left = float_first ? converted : exact;
		Numeric		right = float_first ? exact : converted;
		bool		overflow = false;
		bool	   *have_error = request ? &overflow : NULL;
		Numeric		total = operation == GQL_SCALAR_SUBTRACT ?
			numeric_sub_opt_error(left, right, have_error) :
			numeric_add_opt_error(left, right, have_error);

		if (overflow)
			report_float_range_error(true, request);
		result = gql_float_from_exact_result(NumericGetDatum(total), request);
		pfree(total);
		pfree(converted);
	}
	return result;
}

Datum
pg_gql_float_exact_arithmetic(PG_FUNCTION_ARGS)
{
	Numeric		exact = PG_GETARG_NUMERIC(1);
	float8		result = float_exact_arithmetic(PG_GETARG_FLOAT8(0), exact,
												PG_GETARG_INT32(2), PG_GETARG_BOOL(3),
												request_diagnostics(fcinfo, 4));

	PG_FREE_IF_COPY(exact, 1);
	PG_RETURN_FLOAT8(result);
}

static Numeric
aggregate_float_numeric(float8 value)
{
	if (!isfinite(value))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL FLOAT aggregate requires finite operands")));
	return gql_exact_float_numeric(value);
}

Datum
pg_gql_float_to_exact_numeric(PG_FUNCTION_ARGS)
{
	PG_RETURN_NUMERIC(aggregate_float_numeric(PG_GETARG_FLOAT8(0)));
}

Datum
pg_gql_float_sum_result(PG_FUNCTION_ARGS)
{
	Numeric		sum = PG_GETARG_NUMERIC(0);
	Numeric		maximum = gql_exact_float_numeric(DBL_MAX);
	Datum		magnitude = DirectFunctionCall1(numeric_abs, NumericGetDatum(sum));
	Datum		result;

	/* A value just beyond DBL_MAX can round back to DBL_MAX. Check before rounding. */
	if (DatumGetInt32(DirectFunctionCall2(numeric_cmp, magnitude, NumericGetDatum(maximum))) > 0)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL FLOAT sum is out of range"),
				 request_diagnostics(fcinfo, 1) ? gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE) : 0));
	result = DirectFunctionCall1(numeric_float8, NumericGetDatum(sum));
	pfree(maximum);
	if (DatumGetPointer(magnitude) != (Pointer) sum)
		pfree(DatumGetPointer(magnitude));
	PG_FREE_IF_COPY(sum, 0);
	PG_RETURN_DATUM(result);
}

typedef struct GqlFloatAvgState
{
	Numeric		sum;
	int64		count;
} GqlFloatAvgState;

Datum
pg_gql_float_avg_step(PG_FUNCTION_ARGS)
{
	GqlFloatAvgState *state = PG_ARGISNULL(0) ? NULL : (GqlFloatAvgState *) PG_GETARG_POINTER(0);
	MemoryContext aggregate;
	MemoryContext previous;
	Numeric		total;

	if (!AggCheckCallContext(fcinfo, &aggregate))
		elog(ERROR, "GQL FLOAT average transition called outside an aggregate");
	if (PG_ARGISNULL(1))
	{
		if (state == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state);
	}
	if (state != NULL && state->count == PG_INT64_MAX)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL FLOAT average operand count is out of range")));

	total = aggregate_float_numeric(PG_GETARG_FLOAT8(1));
	if (state != NULL)
		total = DatumGetNumeric(DirectFunctionCall2(numeric_add, NumericGetDatum(state->sum),
												   NumericGetDatum(total)));

	previous = MemoryContextSwitchTo(aggregate);
	if (state == NULL)
	{
		state = palloc(sizeof(GqlFloatAvgState));
		state->count = 0;
	}
	else
		pfree(state->sum);
	state->sum = DatumGetNumericCopy(NumericGetDatum(total));
	state->count++;
	MemoryContextSwitchTo(previous);
	PG_RETURN_POINTER(state);
}

static float8
float_average(const GqlFloatAvgState *state, GqlFloatRatioMode mode)
{
	GqlDecimalMagnitude total = decimal_magnitude(state->sum);
	Datum		numerator;
	Datum		denominator;
	char		count[32];
	float8		result;

	if (total.digits[0] == '\0')
	{
		pfree(total.digits);
		return 0.0;
	}

	/* Keep the exact quotient until the binary64 rounding step. */
	snprintf(count, sizeof(count), INT64_FORMAT, state->count);
	numerator = NumericGetDatum(numeric_from_decimal(total.digits, Max(0, -total.scale)));
	denominator = NumericGetDatum(numeric_from_decimal(count, Max(0, total.scale)));
	result = round_float_ratio(numerator, denominator,
							   total.log2_estimate - log2((float8) state->count), mode);
	pfree(total.digits);
	pfree(DatumGetPointer(numerator));
	pfree(DatumGetPointer(denominator));
	return total.negative ? -result : result;
}

Datum
pg_gql_float_avg_final(PG_FUNCTION_ARGS)
{
	PG_RETURN_FLOAT8(float_average((const GqlFloatAvgState *) PG_GETARG_POINTER(0),
								  GQL_FLOAT_RATIO_DIRECT));
}

Datum
pg_gql_request_float_avg_final(PG_FUNCTION_ARGS)
{
	PG_RETURN_FLOAT8(float_average((const GqlFloatAvgState *) PG_GETARG_POINTER(0),
								  GQL_FLOAT_RATIO_REQUEST_AVERAGE));
}

Datum
pg_gql_compare_float_scalar(PG_FUNCTION_ARGS)
{
	float8		left;
	Jsonb	   *right;
	JsonbValue	scalar;
	int32		result;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		PG_RETURN_NULL();
	left = PG_GETARG_FLOAT8(0);
	if (get_fn_expr_argtype(fcinfo->flinfo, 1) == FLOAT8OID)
		PG_RETURN_INT32(float8_cmp_internal(left, PG_GETARG_FLOAT8(1)));

	right = PG_GETARG_JSONB_P(1);
	if (!isfinite(left))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL FLOAT comparison requires a finite value")));
	if (!JsonbExtractScalar(&right->root, &scalar) ||
		(scalar.type != jbvNumeric && scalar.type != jbvNull))
		ereport(ERROR,
				(errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
				 errmsg("GQL values are not comparable"),
				 request_diagnostics(fcinfo, 2) ? gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE) :
				 errdetail("A scalar comparison with FLOAT requires another number.")));
	if (scalar.type == jbvNull)
	{
		PG_FREE_IF_COPY(right, 1);
		PG_RETURN_NULL();
	}
	result = DatumGetInt32(DirectFunctionCall2(numeric_cmp, NumericGetDatum(gql_exact_float_numeric(left)),
											   NumericGetDatum(scalar.val.numeric)));
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_INT32(result);
}

/*
 * §19.3 GR 2: a comparison is not an identity or DISTINCT test. A pair
 * containing NULL contributes Unknown unless another pair disproves
 * equality. JSONB visits record keys in canonical order and keeps list
 * elements in input order. Skip nested containers here and recurse on
 * their views, so a single NULL may stand for a whole substructure.
 */
static bool
equal_jsonb_containers(JsonbContainer *left, JsonbContainer *right, bool *isnull)
{
	bool		record = JsonContainerIsObject(left);
	JsonbIterator *a;
	JsonbIterator *b;
	bool		equal = true;
	bool		unknown = false;
	JsonbValue	x;
	JsonbValue	y;

	check_stack_depth();
	*isnull = false;
	if (record != JsonContainerIsObject(right))
		goto incompatible;
	if (JsonContainerSize(left) != JsonContainerSize(right))
	{
		if (record)
			goto incompatible;
		return false;
	}
	a = JsonbIteratorInit(left);
	b = JsonbIteratorInit(right);
	(void) JsonbIteratorNext(&a, &x, true);
	(void) JsonbIteratorNext(&b, &y, true);
	for (uint32 i = 0; i < JsonContainerSize(left); i++)
	{
		if (record)
		{
			(void) JsonbIteratorNext(&a, &x, true);
			(void) JsonbIteratorNext(&b, &y, true);
			if (x.val.string.len != y.val.string.len ||
				memcmp(x.val.string.val, y.val.string.val, x.val.string.len) != 0)
				goto incompatible;
		}
		(void) JsonbIteratorNext(&a, &x, true);
		(void) JsonbIteratorNext(&b, &y, true);
		if (x.type == jbvNull || y.type == jbvNull)
			unknown = true;
		else if (x.type != y.type)
			goto incompatible;
		else if (x.type == jbvBinary)
		{
			bool		child_null;

			if (!equal_jsonb_containers(x.val.binary.data, y.val.binary.data, &child_null))
				equal = false;
			unknown |= child_null;
		}
		else if (x.type == jbvNumeric)
			equal &= DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(x.val.numeric),
													  NumericGetDatum(y.val.numeric)));
		else if (x.type == jbvBool)
			equal &= x.val.boolean == y.val.boolean;
		else if (x.val.string.len != y.val.string.len ||
				 memcmp(x.val.string.val, y.val.string.val, x.val.string.len) != 0)
			equal = false;
	}
	pfree(a);
	pfree(b);
	*isnull = equal && unknown;
	return equal;

incompatible:
	ereport(ERROR,
			(errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
			 errmsg("GQL constructed values are not comparable"),
			 gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE)));
	pg_unreachable();
}

static int
compare_jsonb_scalars(Jsonb *left, Jsonb *right, bool allow_containers, bool request, bool *isnull)
{
	JsonbValue	a;
	JsonbValue	b;
	bool		a_scalar = JsonbExtractScalar(&left->root, &a);
	bool		b_scalar = JsonbExtractScalar(&right->root, &b);
	GqlJsonbComparison rule = gql_jsonb_comparison(a_scalar ? &a : NULL,
												  b_scalar ? &b : NULL, allow_containers);

	*isnull = rule == GQL_JSONB_COMPARE_NULL;
	switch (rule)
	{
		case GQL_JSONB_COMPARE_NULL:
			return 0;
		case GQL_JSONB_COMPARE_NUMERIC:
			return DatumGetInt32(DirectFunctionCall2(numeric_cmp, NumericGetDatum(a.val.numeric),
													 NumericGetDatum(b.val.numeric)));
		case GQL_JSONB_COMPARE_STRING:
			/* Byte order is Unicode scalar order in UTF-8. Never pad either operand. */
			return varstr_cmp(a.val.string.val, a.val.string.len,
							  b.val.string.val, b.val.string.len, C_COLLATION_OID);
		case GQL_JSONB_COMPARE_BOOLEAN:
			return gql_boolean_order(a.val.boolean, b.val.boolean);
		case GQL_JSONB_COMPARE_CONTAINER:
			return request ? !equal_jsonb_containers(&left->root, &right->root, isnull) :
				compareJsonbContainers(&left->root, &right->root);
		case GQL_JSONB_COMPARE_INCOMPATIBLE:
			ereport(ERROR,
					(errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
					 errmsg("GQL values are not comparable"),
					 request ? gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE) :
					 errdetail("Scalar comparisons require two numbers, two strings, or two Booleans.")));
			break;
	}
	pg_unreachable();
}

Datum
pg_gql_compare_property_string(PG_FUNCTION_ARGS)
{
	bytea	   *left;
	GqlPropertyScalar a;
	bool		request = request_diagnostics(fcinfo, 2);
	int			comparison;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		PG_RETURN_NULL();
	left = PG_GETARG_BYTEA_PP(0);
	gql_decode_property_scalar(left, &a);
	require_string_operand(a.kind == GQL_PROPERTY_STRING, request);
	if (get_fn_expr_argtype(fcinfo->flinfo, 1) == JSONBOID)
	{
		Jsonb	   *right = PG_GETARG_JSONB_P(1);
		JsonbValue	b;

		require_string_operand(JsonbExtractScalar(&right->root, &b) &&
							   (b.type == jbvString || b.type == jbvNull), request);
		if (b.type == jbvNull)
		{
			PG_FREE_IF_COPY(left, 0);
			PG_FREE_IF_COPY(right, 1);
			PG_RETURN_NULL();
		}
		if (GetDatabaseEncoding() != PG_UTF8)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GQL property-scalar comparisons with JSONB require a UTF-8 database")));
		comparison = gql_compare_property_strings(&a, b.val.string.val, b.val.string.len);
		PG_FREE_IF_COPY(right, 1);
	}
	else
	{
		bytea	   *right = PG_GETARG_BYTEA_PP(1);
		GqlPropertyScalar b;

		gql_decode_property_scalar(right, &b);
		require_string_operand(b.kind == GQL_PROPERTY_STRING, request);
		comparison = gql_compare_property_strings(&a, b.value.string.bytes, b.value.string.length);
		PG_FREE_IF_COPY(right, 1);
	}
	PG_FREE_IF_COPY(left, 0);
	PG_RETURN_INT32(comparison);
}

static int
compare_exact_numbers(Numeric left, Numeric right)
{
	return DatumGetInt32(DirectFunctionCall2(numeric_cmp, NumericGetDatum(left),
											 NumericGetDatum(right)));
}

static Numeric
property_as_numeric(const GqlPropertyScalar *scalar)
{
	switch (scalar->kind)
	{
		case GQL_PROPERTY_INT:
			return int64_to_numeric(scalar->value.integer);
		case GQL_PROPERTY_FLOAT:
			return gql_exact_float_numeric(scalar->value.floating);
		case GQL_PROPERTY_EXACT:
			return gql_exact_scalar_numeric(scalar);
		default:
			pg_unreachable();
	}
}

int
gql_compare_property_numbers(const GqlPropertyScalar *left, const GqlPropertyScalar *right)
{
	if (left->kind == GQL_PROPERTY_EXACT || right->kind == GQL_PROPERTY_EXACT)
	{
		Numeric		a = property_as_numeric(left);
		Numeric		b = property_as_numeric(right);
		int			order = compare_exact_numbers(a, b);

		pfree(a);
		pfree(b);
		return order;
	}
	else
	{
		/* Every signed 32-bit integer is exactly representable in binary64. */
		float8		a = left->kind == GQL_PROPERTY_INT ? left->value.integer : left->value.floating;
		float8		b = right->kind == GQL_PROPERTY_INT ? right->value.integer : right->value.floating;

		return (a > b) - (a < b);
	}
}

static int
compare_open_properties(const GqlPropertyScalar *left, const GqlPropertyScalar *right, bool request)
{
	if (property_is_numeric(left) && property_is_numeric(right))
		return gql_compare_property_numbers(left, right);
	if (left->kind == GQL_PROPERTY_BOOL && right->kind == GQL_PROPERTY_BOOL)
		return gql_boolean_order(left->value.boolean, right->value.boolean);
	if (left->kind == GQL_PROPERTY_STRING && right->kind == GQL_PROPERTY_STRING)
		return gql_compare_property_strings(left, right->value.string.bytes, right->value.string.length);
	ereport(ERROR,
			(errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
			 errmsg("GQL values are not comparable"),
			 request ? gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE) :
			 errdetail("Scalar comparisons require two numbers, two strings, or two Booleans.")));
	pg_unreachable();
}

static int
compare_open_jsonb(const GqlPropertyScalar *a, Jsonb *right, bool request, bool *isnull)
{
	JsonbValue	b;
	bool		scalar = JsonbExtractScalar(&right->root, &b);

	*isnull = scalar && b.type == jbvNull;
	if (*isnull)
		return 0;
	if (scalar && b.type == jbvNumeric && property_is_numeric(a))
	{
		Numeric		number = property_as_numeric(a);
		int			order = compare_exact_numbers(number, b.val.numeric);

		pfree(number);
		return order;
	}
	if (scalar && b.type == jbvBool && a->kind == GQL_PROPERTY_BOOL)
		return gql_boolean_order(a->value.boolean, b.val.boolean);
	if (scalar && b.type == jbvString && a->kind == GQL_PROPERTY_STRING)
	{
		if (GetDatabaseEncoding() != PG_UTF8)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GQL property-scalar comparisons with JSONB require a UTF-8 database")));
		return gql_compare_property_strings(a, b.val.string.val, b.val.string.len);
	}
	ereport(ERROR,
			(errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
			 errmsg("GQL values are not comparable"),
			 request ? gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE) :
			 errdetail("Scalar comparisons require two numbers, two strings, or two Booleans.")));
	pg_unreachable();
}

static Datum
compare_open_property(FunctionCallInfo fcinfo, bool request, bool allow_references)
{
	bytea	   *left;
	int			comparison;
	bool		isnull = false;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		PG_RETURN_NULL();
	left = PG_GETARG_BYTEA_PP(0);
	if (get_fn_expr_argtype(fcinfo->flinfo, 1) == JSONBOID)
	{
		Jsonb	   *right = PG_GETARG_JSONB_P(1);
		GqlPropertyScalar a;

		gql_decode_property_scalar(left, &a);
		comparison = compare_open_jsonb(&a, right, request, &isnull);
		PG_FREE_IF_COPY(right, 1);
	}
	else
	{
		bytea	   *right = PG_GETARG_BYTEA_PP(1);
		GqlElementReference a_ref;
		GqlElementReference b_ref;

		if (allow_references &&
			gql_element_reference_view(left, &a_ref) && gql_element_reference_view(right, &b_ref) &&
			a_ref.node == b_ref.node)
			comparison = gql_compare_element_references(left, right);
		else
		{
			GqlPropertyScalar a;
			GqlPropertyScalar b;

			gql_decode_property_scalar(left, &a);
			gql_decode_property_scalar(right, &b);
			comparison = compare_open_properties(&a, &b, request);
		}
		PG_FREE_IF_COPY(right, 1);
	}
	PG_FREE_IF_COPY(left, 0);
	if (isnull)
		PG_RETURN_NULL();
	PG_RETURN_INT32(comparison);
}

Datum
pg_gql_compare_open_property(PG_FUNCTION_ARGS)
{
	return compare_open_property(fcinfo, request_diagnostics(fcinfo, 2), false);
}

Datum
pg_gql_request_sort_property_scalars(PG_FUNCTION_ARGS)
{
	return compare_open_property(fcinfo, true, true);
}

Datum
pg_gql_property_scalar_boolean(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar scalar;

	gql_decode_property_scalar(frame, &scalar);
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_BOOL(property_scalar_boolean(&scalar, request_diagnostics(fcinfo, 1)));
}

static bytea *jsonb_exact_scalar(Jsonb *input, bool request);
static bytea *property_scalar_arithmetic(const GqlPropertyScalar *a, const GqlPropertyScalar *b,
										int32 operation, bool request, bool left_open, bool right_open);
static bytea *apply_property_sign(GqlPropertyScalar scalar, bool negative, bool cure, bool request);
static __attribute__((unused)) bytea *property_string_concat(const GqlPropertyScalar *left, const GqlPropertyScalar *right,
									 bool request);
static __attribute__((unused)) bytea *property_string_normalize(const GqlPropertyScalar *value, Datum form, bool request);
static bool property_string_normalized(const GqlPropertyScalar *value, Datum form, bool request);
static bytea *property_string_case(const GqlPropertyScalar *value, bool upper, bool request);
static bytea *property_string_trim(const GqlPropertyScalar *value, const GqlPropertyScalar *chars,
								   int32 trim_mode, bool request);
static int string_slice_count(Numeric length, int chars, bool request);
static bytea *property_string_slice(const GqlPropertyScalar *value, int count, bool right, bool request);
static void require_utf8_string_operation(void);

static _Noreturn void
invalid_boolean_program(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
			 errmsg("invalid compiled GQL Boolean property expression")));
}

#include "property_program.h"

static uint32
boolean_property_hash(const void *key, Size keysize pg_attribute_unused())
{
	const GqlBooleanProperty *property = key;

	return hash_combine(property->slot, hash_bytes((const unsigned char *) property->name, property->length));
}

static int
boolean_property_compare(const void *a, const void *b, Size keysize pg_attribute_unused())
{
	const GqlBooleanProperty *left = a;
	const GqlBooleanProperty *right = b;

	if (left->slot != right->slot || left->length != right->length)
		return 1;
	return memcmp(left->name, right->name, left->length);
}

static __attribute__((unused)) GqlBooleanValue
read_boolean_property(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlBooleanProperty key = read_boolean_property_key(code, inputs, false);
	GqlBooleanValue value = {.kind = GQL_BOOL_INPUT_PROPERTY};
	GqlBooleanPropertyValue *entry;
	bool		found;

	if (inputs->nulls[key.slot])
		return value;
	if (inputs->properties == NULL)
	{
		HASHCTL		ctl = {.keysize = sizeof(GqlBooleanProperty),
			.entrysize = sizeof(GqlBooleanPropertyValue),
			.hash = boolean_property_hash, .match = boolean_property_compare, .hcxt = CurrentMemoryContext};

		inputs->properties = hash_create("GQL Boolean property values", 16, &ctl,
										 HASH_ELEM | HASH_FUNCTION | HASH_COMPARE | HASH_CONTEXT);
	}
	entry = hash_search(inputs->properties, &key, HASH_ENTER, &found);
	if (!found)
	{
		if (inputs->maps[key.slot] == NULL)
			inputs->maps[key.slot] = DatumGetByteaPP(inputs->values[key.slot]);
		entry->bytes = gql_property_scalar_by_name_view(inputs->maps[key.slot], key.name, key.length,
													  &entry->size);
		entry->decoded = false;
	}
	if (entry->bytes != NULL)
		value.value = PointerGetDatum(entry);
	return value;
}

static __attribute__((unused)) bool
read_boolean_frame(GqlBooleanInputs *inputs, GqlBooleanValue value, GqlPropertyScalar *scalar) // lgtm[cpp/unused-static-function]
{
	if (value.value == (Datum) 0)
		return false;
	if (value.wide_exact || value.kind == GQL_BOOL_INPUT_IDENTITY || value.kind == GQL_BOOL_INPUT_RAW_JSON ||
		value.kind == GQL_BOOL_INPUT_ELEMENT_REFERENCE)
		invalid_boolean_program();
	if (value.cached_string)
	{
		const GqlBooleanString *entry = (const GqlBooleanString *) DatumGetPointer(value.value);

		*scalar = entry->result.scalar;
		return true;
	}
	if (value.kind == GQL_BOOL_INPUT_PROPERTY)
	{
		if (value.temporary)
			gql_decode_property_scalar((const bytea *) DatumGetPointer(value.value), scalar);
		else
		{
			GqlBooleanPropertyValue *entry = (GqlBooleanPropertyValue *) DatumGetPointer(value.value);

			if (!entry->decoded)
			{
				if (!gql_property_scalar_view(entry->bytes, entry->size, &entry->scalar))
					ereport(ERROR,
							(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
							 errmsg("invalid GQL property scalar frame")));
				entry->decoded = true;
			}
			*scalar = entry->scalar;
		}
	}
	else
	{
		int			column = value.kind == GQL_BOOL_INPUT_JSON ? 0 : 1;
		GqlBooleanFrame *frame;

		if (inputs->frames[column] == NULL)
			inputs->frames[column] = palloc0_array(GqlBooleanFrame, inputs->nconstants[column]);
		frame = &inputs->frames[column][value.slot];
		if (frame->bytes == NULL)
		{
			if (column == 0)
			{
				Jsonb	   *json = DatumGetJsonbP(value.value);
				JsonbValue	literal;
				bool		is_scalar = JsonbExtractScalar(&json->root, &literal);

				if (is_scalar && literal.type == jbvString)
				{
					GqlPropertyScalar property = {.kind = GQL_PROPERTY_STRING,
						.value.string = {.bytes = literal.val.string.val, .length = literal.val.string.len}};

					frame->bytes = gql_pack_property_scalar(&property);
				}
				else if (is_scalar && literal.type == jbvBool)
				{
					GqlPropertyScalar property = {.kind = GQL_PROPERTY_BOOL,
						.value.boolean = literal.val.boolean};

					frame->bytes = gql_pack_property_scalar(&property);
				}
				else
					frame->bytes = jsonb_exact_scalar(json, true);
				if ((Pointer) json != DatumGetPointer(value.value))
					pfree(json);
				if (frame->bytes == NULL)
					return false;
			}
			else
				frame->bytes = DatumGetByteaPP(value.value);
			gql_decode_property_scalar(frame->bytes, &frame->scalar);
		}
		*scalar = frame->scalar;
	}
	return true;
}

static __attribute__((unused)) void
free_boolean_value(GqlBooleanValue value) // lgtm[cpp/unused-static-function]
{
	if (value.borrowed)
		return;
	if (value.cached_string)
	{
		GqlBooleanString *entry = (GqlBooleanString *) DatumGetPointer(value.value);

		Assert(entry->references > 0);
		entry->references--;
	}
	else if (value.temporary && value.value != (Datum) 0)
		pfree(DatumGetPointer(value.value));
}

static __attribute__((unused)) GqlBooleanValue
read_boolean_numeric_property(GqlBooleanInputs *inputs, uint32 slot) // lgtm[cpp/unused-static-function]
{
	GqlBooleanValue value;

	if (inputs->nconstants[0] == 0)
		value = read_boolean_constant(inputs, GQL_BOOL_INPUT_FRAME, slot);
	else
	{
		value = read_boolean_constant(inputs, GQL_BOOL_INPUT_RAW_JSON, slot);
		if (value.value != (Datum) 0)
		{
			Jsonb	   *json = DatumGetJsonbP(value.value);
			bool		copied = (Pointer) json != DatumGetPointer(value.value);
			bool		isnull;

			/* Recognize JSON null without curing the operand for an unreached operator. */
			value.value = gql_cast_property(json, JSONBOID, &isnull, true);
			value.temporary = !isnull && copied;
			if (isnull && copied)
				pfree(json);
		}
	}
	value.open_numeric = value.kind == GQL_BOOL_INPUT_FRAME;
	return value;
}

static __attribute__((unused)) GqlBooleanValue read_boolean_operand(StringInfo code, GqlBooleanInputs *inputs);
static __attribute__((unused)) GqlBooleanValue eval_json_operator_input(GqlBooleanValue input, Oid type);
static __attribute__((unused)) GqlBooleanTruth eval_boolean_program(StringInfo code, GqlBooleanInputs *inputs);
static __attribute__((unused)) GqlBooleanTruth eval_boolean_comparison(GqlBooleanInputs *inputs, GqlComparison op,
											  GqlBooleanValue left, GqlBooleanValue right);

static float8
property_as_float(const GqlPropertyScalar *scalar, bool request)
{
	if (scalar->kind == GQL_PROPERTY_EXACT)
	{
		Numeric		number = gql_exact_scalar_numeric(scalar);
		float8		result;

		if (request)
		{
			if (!implicit_binary64(number, &result))
				ereport(ERROR,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("double precision out of range"),
						 gql_status_detail(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)));
		}
		else
			result = DatumGetFloat8(DirectFunctionCall1(numeric_float8, NumericGetDatum(number)));
		pfree(number);
		return result;
	}
	return scalar->kind == GQL_PROPERTY_INT ? (float8) scalar->value.integer : scalar->value.floating;
}

static bool
jsonb_extremum_present(Jsonb *input)
{
	JsonbValue	scalar;

	if (!JsonbExtractScalar(&input->root, &scalar))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL dynamic MIN and MAX require scalar property values")));
	return scalar.type != jbvNull;
}

static __attribute__((unused)) GqlBooleanValue
eval_program_unit_set(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlBooleanValue empty = {.kind = GQL_BOOL_INPUT_NULL};
	GqlBooleanValue value = empty;
	GqlPropertyScalar operand;
	bool		present = true;
	bytea	   *result;
	int			kind;
	uint32		scale = 0;

	/* Only the volatile evaluator may record and emit set-function warnings. */
	if (!inputs->unit_sets)
		invalid_boolean_program();
	kind = pq_getmsgbyte(code);
	if (kind > GQL_UNIT_SET_FLOAT_SUM_AVG)
		invalid_boolean_program();
	if (kind == GQL_UNIT_SET_AVG_EXACT)
	{
		scale = pq_getmsgint(code, 4);
		if (scale > GQL_MAX_EXACT_SCALE)
			invalid_boolean_program();
	}
	if (kind != GQL_UNIT_SET_COUNT_ALL)
	{
		value = read_boolean_operand(code, inputs);
		if (value.kind == GQL_BOOL_INPUT_RAW_JSON)
		{
			present = value.value != (Datum) 0;
			if (kind == GQL_UNIT_SET_VALUE && present)
			{
				Jsonb	   *json = DatumGetJsonbP(value.value);
				bool		scalar = jsonb_extremum_present(json);

				if ((Pointer) json != DatumGetPointer(value.value))
					pfree(json);
				if (scalar)
					return value;
				free_boolean_value(value);
				return empty;
			}
			if (kind != GQL_UNIT_SET_COUNT && kind != GQL_UNIT_SET_VALUE)
				invalid_boolean_program();
		}
		else if (value.kind == GQL_BOOL_INPUT_ELEMENT_REFERENCE || value.kind == GQL_BOOL_INPUT_IDENTITY)
		{
			if (kind != GQL_UNIT_SET_COUNT && kind != GQL_UNIT_SET_VALUE)
				invalid_boolean_program();
			present = value.value != (Datum) 0;
		}
		else
			present = read_boolean_frame(inputs, value, &operand);
	}
	if (!present)
		report_null_set_operand(true);
	if (kind == GQL_UNIT_SET_COUNT_ALL || kind == GQL_UNIT_SET_COUNT)
	{
		GqlPropertyScalar count = {.kind = GQL_PROPERTY_INT, .value.integer = present ? 1 : 0};

		result = gql_pack_property_scalar(&count);
	}
	else if (!present)
	{
		free_boolean_value(value);
		return empty;
	}
	else if (kind == GQL_UNIT_SET_VALUE)
		return value;			/* SUM, MIN and MAX of one nonnull value. */
	else if (kind == GQL_UNIT_SET_AVG_EXACT)
	{
		Numeric		number;
		Numeric		rounded;

		require_numeric_operand(property_is_numeric(&operand), true);
		number = property_as_numeric(&operand);
		require_average_operand(number, scale);
		rounded = DatumGetNumeric(DirectFunctionCall2(numeric_round, NumericGetDatum(number), Int32GetDatum(scale)));
		result = gql_pack_exact_scalar(rounded);
		if (rounded != number)
			pfree(rounded);
		pfree(number);
	}
	else
	{
		float8		number;

		require_numeric_operand(property_is_numeric(&operand), true);
		number = property_as_float(&operand, true);
		/* The SQL SUM and AVG convert through exact numbers, so -0 becomes +0. */
		operand = (GqlPropertyScalar) {.kind = GQL_PROPERTY_FLOAT, .value.floating = number == 0 ? 0.0 : number};
		result = gql_pack_property_scalar(&operand);
	}
	free_boolean_value(value);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result)};
}

static __attribute__((unused)) GqlBooleanValue
eval_program_numeric_result(StringInfo code, GqlBooleanInputs *inputs, bool floating) // lgtm[cpp/unused-static-function]
{
	uint32		scale = floating ? 0 : pq_getmsgint(code, 4);
	GqlBooleanValue value;
	GqlPropertyScalar selected;
	bytea	   *result = NULL;

	if (scale > GQL_MAX_EXACT_SCALE)
		invalid_boolean_program();
	value = read_boolean_operand(code, inputs);
	if (read_boolean_frame(inputs, value, &selected))
	{
		require_numeric_operand(property_is_numeric(&selected), true);
		if (floating)
		{
			GqlPropertyScalar cast = {.kind = GQL_PROPERTY_FLOAT, .value.floating = property_as_float(&selected, true)};

			result = gql_pack_property_scalar(&cast);
		}
		else
		{
			Numeric		number = property_as_numeric(&selected);
			Datum		exact = NumericGetDatum(number);

			if (scale > 0)
				exact = DirectFunctionCall2(numeric_round, exact, Int32GetDatum(scale));
			result = gql_pack_exact_scalar(DatumGetNumeric(exact));
			if (DatumGetPointer(exact) != (Pointer) number)
				pfree(DatumGetPointer(exact));
			pfree(number);
		}
	}
	free_boolean_value(value);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result)};
}

static __attribute__((unused)) GqlBooleanValue
eval_boolean_conditional(StringInfo code, GqlBooleanInputs *inputs, bool searched, bool *selected) // lgtm[cpp/unused-static-function]
{
	int			end = read_boolean_end(code);

	while (code->cursor < end)
	{
		GqlBooleanValue value;
		int			arm = end;

		CHECK_FOR_INTERRUPTS();
		if (searched)
		{
			arm = read_boolean_end(code);
			/* A zero span denotes ELSE, which occupies the final arm. */
			if (arm == code->cursor)
			{
				if (selected != NULL)
					invalid_boolean_program();
				arm = end;
			}
			else
			{
				GqlBooleanTruth condition = eval_boolean_program(code, inputs);

				if (code->cursor >= arm || arm > end || (arm == end && selected == NULL))
					invalid_boolean_program();
				if (condition != GQL_BOOL_TRUE)
				{
					code->cursor = arm;
					continue;
				}
			}
		}
		value = read_boolean_operand(code, inputs);
		if (code->cursor > arm || (searched && code->cursor != arm))
			invalid_boolean_program();
		if (searched || value.value != (Datum) 0)
		{
			if (selected != NULL)
				*selected = true;
			code->cursor = end;
			return value;
		}
		free_boolean_value(value);
	}
	if (searched && selected == NULL)
		invalid_boolean_program();
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_NULL};
}

static __attribute__((unused)) GqlBooleanValue
eval_boolean_simple_case(StringInfo code, GqlBooleanInputs *inputs, bool *selected) // lgtm[cpp/unused-static-function]
{
	GqlBooleanValue operand = read_boolean_operand(code, inputs);
	const GqlBooleanValue *saved = inputs->case_operand;
	GqlBooleanValue result;

	inputs->case_operand = &operand;
	if (code->cursor == code->len || pq_getmsgbyte(code) != GQL_BOOL_INPUT_CASE)
		invalid_boolean_program();
	result = eval_boolean_conditional(code, inputs, true, selected);
	inputs->case_operand = saved;
	if (result.borrowed)
		invalid_boolean_program();
	free_boolean_value(operand);
	return result;
}

static __attribute__((unused)) GqlBooleanValue
eval_indexed_case(StringInfo code, GqlBooleanInputs *inputs, bool *selected) // lgtm[cpp/unused-static-function]
{
	uint32		count = pq_getmsgint(code, 4);
	int			table = code->cursor;
	int			base;
	uint32		start;
	uint32		end;
	int			index;
	StringInfoData arm;
	GqlBooleanValue value = {.kind = GQL_BOOL_INPUT_NULL};
	GqlPropertyScalar ordinal;

	if (count == 0 || count >= (uint32) (code->len - table) / sizeof(uint32) ||
		inputs->case_operand == NULL)
		invalid_boolean_program();
	base = table + (count + 1) * sizeof(uint32);
	if (!read_boolean_frame(inputs, *inputs->case_operand, &ordinal))
	{
		code->cursor = code->len;
		return value;
	}
	if (ordinal.kind != GQL_PROPERTY_INT)
		invalid_boolean_program();
	index = ordinal.value.integer;
	if (index <= 0 || (uint32) index > count)
	{
		code->cursor = code->len;
		return value;
	}
	code->cursor = table + (index - 1) * sizeof(uint32);
	start = pq_getmsgint(code, 4);
	end = pq_getmsgint(code, 4);
	if (start >= end || end > (uint32) (code->len - base))
		invalid_boolean_program();
	arm = (StringInfoData) {.data = code->data + base + start, .len = end - start};
	value = read_boolean_operand(&arm, inputs);
	pq_getmsgend(&arm);
	code->cursor = code->len;
	*selected = true;
	return value;
}

/* The private exact format is confined to closed arithmetic replay.
 * Keep the ordinary property slots for bounded signs and binary64. */
extern Datum pg_gql_wide_exact_from_numeric(PG_FUNCTION_ARGS);
extern Datum pg_gql_wide_exact_add(PG_FUNCTION_ARGS);
extern Datum pg_gql_wide_exact_multiply(PG_FUNCTION_ARGS);
extern Datum pg_gql_wide_exact_divide(PG_FUNCTION_ARGS);
extern Datum pg_gql_wide_float_arithmetic(PG_FUNCTION_ARGS);

static GqlBooleanValue
wide_replay_operand(GqlBooleanInputs *inputs, GqlBooleanValue operand, float8 *floating)
{
	GqlPropertyScalar scalar;
	Numeric		numeric;
	Datum		wide;

	if (operand.wide_exact)
		return operand;
	if (!read_boolean_frame(inputs, operand, &scalar) || !property_is_numeric(&scalar))
		invalid_boolean_program();
	if (scalar.kind == GQL_PROPERTY_FLOAT)
	{
		*floating = scalar.value.floating;
		return operand;
	}
	numeric = property_as_numeric(&scalar);
	wide = DirectFunctionCall1(pg_gql_wide_exact_from_numeric, NumericGetDatum(numeric));
	pfree(numeric);
	free_boolean_value(operand);
	return (GqlBooleanValue) {.wide_exact = true, .temporary = true, .value = wide};
}

static GqlBooleanValue
wide_number_step(GqlBooleanValue left, GqlBooleanValue right, float8 x, float8 y, GqlScalarKind op)
{
	GqlBooleanValue result = {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true};

	if (left.wide_exact && right.wide_exact)
	{
		result.wide_exact = true;
		if (op == GQL_SCALAR_MULTIPLY)
			result.value = DirectFunctionCall2(pg_gql_wide_exact_multiply, left.value, right.value);
		else if (op == GQL_SCALAR_DIVIDE)
			result.value = DirectFunctionCall2(pg_gql_wide_exact_divide, left.value, right.value);
		else
			result.value = DirectFunctionCall3(pg_gql_wide_exact_add, left.value, right.value,
											   BoolGetDatum(op == GQL_SCALAR_SUBTRACT));
	}
	else
	{
		GqlPropertyScalar number = {.kind = GQL_PROPERTY_FLOAT};

		if (!left.wide_exact && !right.wide_exact)
			number.value.floating = float_arithmetic(x, y, op, true);
		else
			number.value.floating = DatumGetFloat8(DirectFunctionCall4(pg_gql_wide_float_arithmetic,
													 left.wide_exact ? left.value : right.value,
													 Float8GetDatum(left.wide_exact ? y : x),
													 Int32GetDatum(op), BoolGetDatum(right.wide_exact)));
		result.value = PointerGetDatum(gql_pack_property_scalar(&number));
	}
	free_boolean_value(right);
	free_boolean_value(left);
	return result;
}

static GqlBooleanValue
wide_replay_step(GqlBooleanInputs *inputs, GqlBooleanValue left, GqlBooleanValue right,
				 GqlScalarKind op)
{
	float8		x = 0;
	float8		y = 0;

	left = wide_replay_operand(inputs, left, &x);
	right = wide_replay_operand(inputs, right, &y);
	return wide_number_step(left, right, x, y, op);
}

static __attribute__((unused)) GqlBooleanValue
eval_boolean_arithmetic(GqlBooleanInputs *inputs, GqlBooleanValue left, GqlBooleanValue right, // lgtm[cpp/unused-static-function]
						GqlScalarKind op)
{
	GqlPropertyScalar a;
	GqlPropertyScalar b;
	bytea	   *result = NULL;

	if (left.value != (Datum) 0 && right.value != (Datum) 0)
	{
		if (inputs->wide_replay || inputs->wide_deferred)
			return wide_replay_step(inputs, left, right, op);
		if (left.kind == GQL_BOOL_INPUT_RAW_JSON)
			left = eval_json_operator_input(left, NUMERICOID);
		if (right.kind == GQL_BOOL_INPUT_RAW_JSON)
			right = eval_json_operator_input(right, NUMERICOID);
		if (read_boolean_frame(inputs, left, &a) && read_boolean_frame(inputs, right, &b))
			result = property_scalar_arithmetic(&a, &b, op, true,
												left.open_numeric || left.json_numeric,
												right.open_numeric || right.json_numeric);
	}
	free_boolean_value(right);
	free_boolean_value(left);
	/* The result has its own exact scale or approximate tag. Only an
	 * enclosing open expression (for example CASE) can request a new
	 * round of candidate selection via GQL_BOOL_INPUT_OPEN_NUMERIC. */
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result)};
}

static __attribute__((unused)) GqlBooleanValue
boolean_string_value(GqlBooleanString *entry) // lgtm[cpp/unused-static-function]
{
	entry->references++;
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .cached_string = true,
		.value = PointerGetDatum(entry)};
}

static __attribute__((unused)) bool
same_boolean_string_input(const GqlPropertyScalar *a, const GqlPropertyScalar *b) // lgtm[cpp/unused-static-function]
{
	if (a->kind != b->kind)
		return false;
	switch (a->kind)
	{
		case GQL_PROPERTY_STRING:
			return same_boolean_string_bytes(a->value.string.bytes, a->value.string.length,
											 b->value.string.bytes, b->value.string.length);
		case GQL_PROPERTY_EXACT:
			return same_boolean_string_bytes(a->value.exact.bytes, a->value.exact.length,
											 b->value.exact.bytes, b->value.exact.length);
		case GQL_PROPERTY_INT:
			return a->value.integer == b->value.integer;
		case GQL_PROPERTY_FLOAT:
			return a->value.floating == b->value.floating;
		default:
			pg_unreachable();
	}
}

static __attribute__((unused)) void
remember_boolean_string_input(GqlPropertyScalar *key, char **copy, const GqlPropertyScalar *scalar, // lgtm[cpp/unused-static-function]
							  GqlBooleanValue value)
{
	if (*copy != NULL)
		pfree(*copy);
	*copy = NULL;
	*key = *scalar;
	if (value.temporary || value.cached_string)
	{
		if (scalar->kind == GQL_PROPERTY_STRING)
		{
			Size		size = scalar->value.string.length;

			*copy = palloc(size);
			memcpy(*copy, scalar->value.string.bytes, size);
			key->value.string.bytes = *copy;
		}
		else if (scalar->kind == GQL_PROPERTY_EXACT)
		{
			Size		size = scalar->value.exact.length;

			*copy = palloc(size);
			memcpy(*copy, scalar->value.exact.bytes, size);
			key->value.exact.bytes = *copy;
		}
	}
}

static __attribute__((unused)) bytea *
build_boolean_string(GqlBooleanInputs *inputs, GqlScalarKind op, GqlNormalForm form, // lgtm[cpp/unused-static-function]
					 const GqlPropertyScalar *a, const GqlPropertyScalar *b)
{
	MemoryContext previous;
	bytea	   *result;

	if (inputs->string_scratch == NULL)
		inputs->string_scratch = AllocSetContextCreate(CurrentMemoryContext,
													  "GQL string operation scratch", ALLOCSET_DEFAULT_SIZES);
	previous = MemoryContextSwitchTo(inputs->string_scratch);
	if (op == GQL_SCALAR_CONCAT)
		result = property_string_concat(a, b, true);
	else if (op == GQL_SCALAR_TRIM)
		result = property_string_trim(a, NULL, 0, true);
	else if (op == GQL_SCALAR_UPPER || op == GQL_SCALAR_LOWER)
	{
		require_utf8_string_operation();
		result = property_string_case(a, op == GQL_SCALAR_UPPER, true);
	}
	else if (op == GQL_SCALAR_LEFT || op == GQL_SCALAR_RIGHT)
	{
		Numeric		length;
		int			count;

		check_property_string(a, true);
		length = property_as_numeric(b);
		count = string_slice_count(length, a->value.string.characters, true);
		result = property_string_slice(a, count, op == GQL_SCALAR_RIGHT, true);
	}
	else
	{
		Datum		name = CStringGetTextDatum(gql_normal_form_name(form));

		require_utf8_string_operation();
		if (op == GQL_SCALAR_NORMALIZE)
			result = property_string_normalize(a, name, true);
		else
		{
			GqlPropertyScalar normalized = {.kind = GQL_PROPERTY_BOOL,
				.value.boolean = property_string_normalized(a, name, true) != (op == GQL_SCALAR_NOT)};

			result = gql_pack_property_scalar(&normalized);
		}
	}
	MemoryContextSwitchTo(previous);
	result = DatumGetByteaPCopy(PointerGetDatum(result));
	MemoryContextReset(inputs->string_scratch);
	return result;
}

static __attribute__((unused)) GqlBooleanValue
eval_boolean_string(GqlBooleanInputs *inputs, GqlScalarKind op, GqlNormalForm form, // lgtm[cpp/unused-static-function]
					GqlBooleanValue left, GqlBooleanValue right)
{
	GqlPropertyScalar a;
	GqlPropertyScalar b;
	bool		slice = op == GQL_SCALAR_LEFT || op == GQL_SCALAR_RIGHT;
	bool		binary = slice || op == GQL_SCALAR_CONCAT;
	bool		ready = read_boolean_frame(inputs, left, &a);
	GqlBooleanString *replacement = NULL;
	bytea	   *result = NULL;

	if (slice)
	{
		/* SQL cures a slice length before invoking the null-propagating slice. */
		bool		has_length = read_boolean_frame(inputs, right, &b);

		if (has_length)
			require_numeric_operand(property_is_numeric(&b), true);
		ready = ready && has_length;
	}
	else if (binary && ready)
		ready = read_boolean_frame(inputs, right, &b);
	if (ready)
	{
		if (a.kind == GQL_PROPERTY_STRING && (!binary || slice || b.kind == GQL_PROPERTY_STRING))
			for (int i = 0; i < lengthof(inputs->strings); i++)
			{
				GqlBooleanString *entry = &inputs->strings[i];

				if (entry->result.bytes != NULL && entry->op == op && entry->form == form &&
					same_boolean_string_input(&entry->left, &a) &&
					(!binary || same_boolean_string_input(&entry->right, &b)))
				{
					free_boolean_value(right);
					free_boolean_value(left);
					return boolean_string_value(entry);
				}
				if (entry->references == 0 &&
					(replacement == NULL || entry->result.bytes == NULL))
					replacement = entry;
			}
		result = build_boolean_string(inputs, op, form, &a, binary ? &b : NULL);
	}
	if (replacement != NULL)
	{
		if (replacement->result.bytes != NULL)
			pfree(replacement->result.bytes);
		replacement->op = op;
		replacement->form = form;
		remember_boolean_string_input(&replacement->left, &replacement->left_copy, &a, left);
		if (binary)
			remember_boolean_string_input(&replacement->right, &replacement->right_copy, &b, right);
		else if (replacement->right_copy != NULL)
		{
			pfree(replacement->right_copy);
			replacement->right_copy = NULL;
		}
		replacement->result.bytes = result;
		gql_decode_property_scalar(result, &replacement->result.scalar);
		free_boolean_value(right);
		free_boolean_value(left);
		return boolean_string_value(replacement);
	}
	free_boolean_value(right);
	free_boolean_value(left);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result)};
}

static __attribute__((unused)) GqlBooleanValue
eval_boolean_sign(GqlBooleanInputs *inputs, GqlBooleanValue operand, int sign) // lgtm[cpp/unused-static-function]
{
	GqlPropertyScalar selected;
	bytea	   *result;

	if (sign < 0)
		return operand;
	if (operand.wide_exact)
	{
		/* A wide decimal has no narrow integer or unsigned sign bound. */
		if (sign & ~(GQL_BOOL_SIGN_EXACT | GQL_BOOL_SIGN_NEGATE))
			invalid_boolean_program();
		if (sign & GQL_BOOL_SIGN_NEGATE)
		{
			Numeric		factor = int64_to_numeric(-1);
			Datum		minus = DirectFunctionCall1(pg_gql_wide_exact_from_numeric, NumericGetDatum(factor));
			Datum		negated = DirectFunctionCall2(pg_gql_wide_exact_multiply, operand.value, minus);

			pfree(factor);
			pfree(DatumGetPointer(minus));
			free_boolean_value(operand);
			return (GqlBooleanValue) {.wide_exact = true, .temporary = true, .value = negated};
		}
		return operand;
	}
	if (operand.kind == GQL_BOOL_INPUT_RAW_JSON)
		operand = eval_json_operator_input(operand, NUMERICOID);
	if (!read_boolean_frame(inputs, operand, &selected))
		return operand;
	require_numeric_operand(property_is_numeric(&selected), true);
	if (sign & GQL_BOOL_SIGN_EXACT)
	{
		int			width = sign >> GQL_BOOL_SIGN_WIDTH_SHIFT;
		bool		uns = (sign & GQL_BOOL_SIGN_UNSIGNED) != 0;
		Numeric		input;
		Numeric		output;

		/* Apply the sign only after the surrounding NULL guard. The
		 * JSON carrier does not determine the width of this factor. */
		if (selected.kind != GQL_PROPERTY_INT && selected.kind != GQL_PROPERTY_EXACT)
			invalid_boolean_program();
		input = property_as_numeric(&selected);
		output = (sign & GQL_BOOL_SIGN_NEGATE) ?
			DatumGetNumeric(DirectFunctionCall1(numeric_uminus, NumericGetDatum(input))) : input;
		/* Negation preserves decimal scale and magnitude. For unsigned
		 * decimals only the sign can invalidate an already checked input. */
		if (width)
		{
			GqlTypeBounds b = {uns ? GQL_BOUND_UNSIGNED : GQL_BOUND_SIGNED, 0, width};

			if (!gql_type_bounds_match(NumericGetDatum(output), NUMERICOID, b))
				report_request_negation_overflow(NUMERICOID);
		}
		else if (uns)
		{
			Numeric		zero = int64_to_numeric(0);

			if (DatumGetBool(DirectFunctionCall2(numeric_lt, NumericGetDatum(output), NumericGetDatum(zero))))
				report_request_negation_overflow(NUMERICOID);
			pfree(zero);
		}
		result = gql_pack_exact_scalar(output);
		if (output != input)
			pfree(output);
		pfree(input);
	}
	else
		result = apply_property_sign(selected, (sign & GQL_BOOL_SIGN_NEGATE) != 0,
									 operand.open_numeric || operand.json_numeric ||
									 (sign & GQL_BOOL_SIGN_CURE) != 0, true);
	if (result == NULL)
		return operand;
	free_boolean_value(operand);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result),
		.open_numeric = operand.open_numeric && !(sign & GQL_BOOL_SIGN_NEGATE)};
}

static __attribute__((unused)) GqlBooleanValue eval_captured_arithmetic(StringInfo code, GqlBooleanInputs *inputs, bool product, bool lazy_rhs,
											  StringInfo left_code, GqlScalarKind additive_op);

typedef struct GqlCapturedConcatPrimary
{
	GqlBooleanValue input;
	GqlPropertyScalar scalar;
	int			head_bytes;
	int			head_characters;
	bool		nfc;
	bool		plain_marks;
	uint8		mark_class;
} GqlCapturedConcatPrimary;

static __attribute__((unused)) bytea *replay_property_concat(StringInfo indices, GqlCapturedConcatPrimary *primaries, uint32 count);

static __attribute__((unused)) GqlBooleanValue
eval_captured_concat(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	uint32		count = pq_getmsgint(code, 4);
	uint32		steps = pq_getmsgint(code, 4);
	GqlCapturedConcatPrimary *primaries;
	StringInfoData indices = {0};
	bytea	   *result = NULL;
	bool		has_null = false;

	if (count < 2 || count > GQL_QUERY_MAX_RESULT_TERMS || steps < count ||
		steps > (uint32) (code->len - code->cursor) / sizeof(uint16))
		invalid_boolean_program();
	primaries = palloc0_array(GqlCapturedConcatPrimary, count);
	/* Repeated stable primaries need only their first evaluation, but NULL still guards every operator. */
	for (uint32 i = 0; i < count; i++)
	{
		CHECK_FOR_INTERRUPTS();
		primaries[i].input = read_boolean_operand(code, inputs);
		has_null |= !read_boolean_frame(inputs, primaries[i].input, &primaries[i].scalar);
	}
	indices.len = steps * sizeof(uint16);
	indices.data = unconstify(char *, pq_getmsgbytes(code, indices.len));
	if (!has_null)
		result = replay_property_concat(&indices, primaries, count);
	for (uint32 i = 0; i < count; i++)
		free_boolean_value(primaries[i].input);
	pfree(primaries);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result)};
}

static __attribute__((unused)) GqlBooleanValue
eval_boolean_chain(StringInfo code, GqlBooleanInputs *inputs, bool concat, // lgtm[cpp/unused-static-function]
				   StringInfo left_code, GqlScalarKind additive_op)
{
	typedef struct GqlChainPrimary
	{
		GqlBooleanValue value;
		GqlScalarKind op;
		int			sign;
	} GqlChainPrimary;
	GqlChainPrimary small[2];
	GqlChainPrimary *primaries;
	GqlBooleanValue result = {.kind = GQL_BOOL_INPUT_NULL};
	uint32		minimum = left_code != NULL ? 1 : 2;
	uint32		count;
	bool		has_null = false;
	bool		ordered;
	bool	   *seen = NULL;

	if (code->len - code->cursor < 4)
		invalid_boolean_program();
	count = pq_getmsgint(code, 4);
	if (!concat && count == GQL_BOOL_TERM_CAPTURED)
		return eval_captured_arithmetic(code, inputs, true, false, left_code, additive_op);
	ordered = (count & GQL_BOOL_TERM_ORDERED) != 0;
	count &= ~GQL_BOOL_TERM_ORDERED;
	if (count < minimum ||
		count > 1 + (uint32) (code->len - code->cursor) / (concat ? 1 : 2) ||
		(ordered && (concat || count < 2)))
		invalid_boolean_program();
	primaries = count <= lengthof(small) ? small : palloc_array(GqlChainPrimary, count);
	if (ordered)
		seen = palloc0_array(bool, count);
	/* Read every primary before applying the shared NULL guard. */
	for (uint32 i = 0; i < count; i++)
	{
		uint32		pos = i;

		CHECK_FOR_INTERRUPTS();
		if (ordered)
		{
			pos = pq_getmsgint(code, 4);
			if (pos >= count || seen[pos])
				invalid_boolean_program();
			seen[pos] = true;
		}
		if (!concat && pos != 0)
		{
			if (code->cursor == code->len)
				invalid_boolean_program();
			primaries[pos].op = pq_getmsgbyte(code);
			if (primaries[pos].op != GQL_SCALAR_MULTIPLY && primaries[pos].op != GQL_SCALAR_DIVIDE)
				invalid_boolean_program();
		}
		primaries[pos].sign = concat ? -1 : read_boolean_term_sign(code);
		primaries[pos].value = read_boolean_operand(code, inputs);
		has_null |= primaries[pos].value.value == (Datum) 0;
	}
	if (seen != NULL)
		pfree(seen);
	if (has_null)
	{
		for (uint32 i = 0; i < count; i++)
			free_boolean_value(primaries[i].value);
	}
	else
	{
		GqlBooleanValue left;

		/* The right primaries guard the left, but their operators run after it. */
		if (left_code != NULL)
		{
			left = read_boolean_operand(left_code, inputs);
			pq_getmsgend(left_code);
		}
		result = eval_boolean_sign(inputs, primaries[0].value, primaries[0].sign);
		for (uint32 i = 1; i < count; i++)
		{
			GqlBooleanValue right = eval_boolean_sign(inputs, primaries[i].value, primaries[i].sign);

			result = concat ? eval_boolean_string(inputs, GQL_SCALAR_CONCAT, GQL_NORMAL_UNSPECIFIED,
												  result, right) :
				eval_boolean_arithmetic(inputs, result, right, primaries[i].op);
		}
		if (left_code != NULL)
			result = eval_boolean_arithmetic(inputs, left, result, additive_op);
	}
	if (primaries != small)
		pfree(primaries);
	return result;
}

static __attribute__((unused)) void
connect_scalar_dispatch(GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	MemoryContext caller = CurrentMemoryContext;

	if (inputs->spi_connected)
		return;
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL scalar evaluation");
	inputs->spi_connected = true;
	MemoryContextSwitchTo(caller);
}

static __attribute__((unused)) GqlBooleanValue
read_matched_property(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlBooleanValue result = {.kind = GQL_BOOL_INPUT_PROPERTY};
	MemoryContext caller = CurrentMemoryContext;
	GqlBooleanValue source;
	uint32		graph;
	int			node;
	uint32		length;
	const char *name;
	const GqlGraphRef *ref;
	SPIPlanPtr *stmt;
	Datum		args[2];

	if (inputs->matched_graphs == NIL || code->len - code->cursor < 9)
		invalid_boolean_program();
	graph = pq_getmsgint(code, 4);
	node = pq_getmsgbyte(code);
	length = pq_getmsgint(code, 4);
	if (graph >= (uint32) list_length(inputs->matched_graphs) || node > 1 ||
		length == 0 || length >= GQL_IDENTIFIER_BUFSIZE || length > (uint32) (code->len - code->cursor))
		invalid_boolean_program();
	name = pq_getmsgbytes(code, length);
	if (memchr(name, '\0', length) != NULL)
		invalid_boolean_program();
	source = read_boolean_operand(code, inputs);
	if (source.value == (Datum) 0)
		return result;
	if (source.kind != GQL_BOOL_INPUT_IDENTITY || DatumGetInt64(source.value) <= 0)
		invalid_boolean_program();

	connect_scalar_dispatch(inputs);
	if (inputs->matched_plans == NULL)
		inputs->matched_plans = palloc0_array(SPIPlanPtr, (Size) list_length(inputs->matched_graphs) * 2);
	stmt = &inputs->matched_plans[graph * 2 + node];
	ref = list_nth(inputs->matched_graphs, graph);
	if (!ref->typed_properties)
		result.kind = GQL_BOOL_INPUT_RAW_JSON;
	if (*stmt == NULL)
	{
		const char *table = quote_qualified_identifier(ref->schema, node ? "nodes" : "edges");
		Oid			types[] = {gql_type_oid("graphid"), TEXTOID};
		const char *lookup = ref->typed_properties ? "gql.get_property_scalar(properties, $2)" :
			"gql._cast_property(properties OPERATOR(pg_catalog.->) $2, NULL::pg_catalog.jsonb, true)";
		char	   *sql = psprintf("SELECT %s FROM %s WHERE id OPERATOR(gql.=) $1", lookup, table);

		*stmt = SPI_prepare_cursor(sql, lengthof(types), types, CURSOR_OPT_GENERIC_PLAN);
		if (*stmt == NULL)
			elog(ERROR, "could not prepare GQL property lookup");
		pfree(sql);
		pfree(unconstify(char *, table));
	}
	args[0] = source.value;
	args[1] = PointerGetDatum(cstring_to_text_with_len(name, length));
	/* Reuse the plan, never the property value or the invoker's visibility decision. */
	if (SPI_execute_plan(*stmt, args, NULL, true, 2) != SPI_OK_SELECT)
		elog(ERROR, "could not evaluate GQL property lookup");
	if (SPI_processed > 1)
		ereport(ERROR,
				(errcode(ERRCODE_CARDINALITY_VIOLATION),
				 errmsg("more than one row returned by a GQL property lookup")));
	MemoryContextSwitchTo(caller);
	if (SPI_processed == 1)
	{
		bool		isnull;
		Datum		value = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);

		if (!isnull)
		{
			result.value = PointerGetDatum(DatumGetByteaPCopy(value));
			result.temporary = true;
		}
	}
	SPI_freetuptable(SPI_tuptable);
	pfree(DatumGetPointer(args[1]));
	return result;
}

static __attribute__((unused)) GqlBooleanValue
read_reference_property(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlBooleanValue result = {.kind = GQL_BOOL_INPUT_PROPERTY};
	GqlBooleanValue source;
	uint32		length = pq_getmsgint(code, 4);
	const char *name;

	if (inputs->dispatch == NULL || length == 0 || length >= GQL_IDENTIFIER_BUFSIZE ||
		length > (uint32) (code->len - code->cursor))
		invalid_boolean_program();
	name = pq_getmsgbytes(code, length);
	if (memchr(name, '\0', length) != NULL)
		invalid_boolean_program();
	source = read_boolean_operand(code, inputs);
	if (source.value != (Datum) 0)
	{
		bytea	   *ref;
		text	   *key;
		bool		isnull;

		if (source.kind != GQL_BOOL_INPUT_ELEMENT_REFERENCE)
			invalid_boolean_program();
		ref = DatumGetByteaPP(source.value);
		key = cstring_to_text_with_len(name, length);
		result.value = gql_read_reference_property(ref, key, &isnull);
		if (isnull)
			result.value = (Datum) 0;
		result.temporary = true;
		if ((Pointer) ref != DatumGetPointer(source.value))
			pfree(ref);
		pfree(key);
	}
	free_boolean_value(source);
	return result;
}

static __attribute__((unused)) GqlBooleanValue
read_boolean_json_property(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlBooleanProperty key = read_boolean_property_key(code, inputs, true);
	GqlBooleanValue result = {.kind = GQL_BOOL_INPUT_RAW_JSON};
	Jsonb	   *map;
	JsonbValue	value;
	bool		isnull;

	if (inputs->nulls[key.slot])
		return result;
	/* Read the already visible row, not the table used for computed sources. */
	if (inputs->json_maps == NULL)
		inputs->json_maps = palloc0_array(Jsonb *, inputs->count);
	map = inputs->json_maps[key.slot];
	if (map == NULL)
		map = inputs->json_maps[key.slot] = DatumGetJsonbP(inputs->values[key.slot]);
	if (JB_ROOT_IS_OBJECT(map) &&
		getKeyJsonValueFromContainer(&map->root, key.name, key.length, &value) != NULL)
	{
		Jsonb	   *json = JsonbValueToJsonb(&value);

		result.value = gql_cast_property(json, JSONBOID, &isnull, true);
		result.temporary = !isnull;
		if (isnull)
			pfree(json);
	}
	return result;
}

static __attribute__((unused)) const GqlScalarCapture *
read_probe_capture(GqlBooleanInputs *inputs, uint32 slot, Oid type) // lgtm[cpp/unused-static-function]
{
	GqlScalarCapture *capture;

	if (slot >= (uint32) inputs->capture_count ||
		(inputs->reference_captures != NULL && inputs->reference_captures[slot]) ||
		inputs->nulls[inputs->count + slot])
		invalid_boolean_program();
	if (inputs->probe_captures == NULL)
		inputs->probe_captures = palloc0_array(GqlScalarCapture, inputs->capture_count);
	capture = &inputs->probe_captures[slot];
	if (!OidIsValid(capture->type))
	{
		Datum		raw = inputs->values[inputs->count + slot];
		HeapTupleHeader header = DatumGetHeapTupleHeader(raw);
		TupleDesc	desc = lookup_rowtype_tupdesc(HeapTupleHeaderGetTypeId(header), HeapTupleHeaderGetTypMod(header));
		HeapTupleData tuple = {.t_len = HeapTupleHeaderGetDatumLength(header), .t_data = header};

		if (desc->natts != 1 || TupleDescAttr(desc, 0)->attisdropped)
			invalid_boolean_program();
		capture->type = TupleDescAttr(desc, 0)->atttypid;
		capture->value = heap_getattr(&tuple, 1, desc, &capture->isnull);
		if ((Pointer) header != DatumGetPointer(raw))
			capture->copy = header;
		ReleaseTupleDesc(desc);
	}
	if (capture->type != type)
		invalid_boolean_program();
	return capture;
}

static __attribute__((unused)) GqlBooleanValue
read_compiled_exists(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	const List *batch;
	const GqlExistsFragment *fragment;
	GqlScalarProbePlan *plan;
	uint32		probe;
	int			count;
	Datum	   *fields;
	bool	   *missing;
	GqlPropertyScalar value = {.kind = GQL_PROPERTY_BOOL};

	if (inputs->dispatch == NULL || code->len - code->cursor < 4)
		invalid_boolean_program();
	probe = (uint32) pq_getmsgint(code, 4) - 1;
	if (probe >= (uint32) list_length(inputs->dispatch->exists_batches))
		invalid_boolean_program();
	batch = list_nth(inputs->dispatch->exists_batches, probe);
	if (list_length(batch) != 1)
		invalid_boolean_program();
	fragment = linitial(batch);
	count = gql_capture_width(fragment) - 1;
	if (count < 0 || count > (code->len - code->cursor) / 4)
		invalid_boolean_program();
	fields = palloc_array(Datum, count + 1);
	missing = palloc_array(bool, count + 1);
	fields[0] = Int32GetDatum(0);
	missing[0] = false;
	for (int i = 0; i < count; i++)
	{
		uint32		slot = pq_getmsgint(code, 4);
		const GqlScalarCapture *capture =
			read_probe_capture(inputs, slot, fragment->types[gql_capture_arg(fragment, i + 1)]);

		fields[i + 1] = capture->value;
		missing[i + 1] = capture->isnull;
	}
	connect_scalar_dispatch(inputs);
	/* Keep only a bounded number of distinct probe plans per input row. */
	plan = &inputs->probe_plans[probe % lengthof(inputs->probe_plans)];
	if (plan->fragment != fragment)
	{
		if (plan->stmt != NULL && SPI_freeplan(plan->stmt) != 0)
			elog(ERROR, "could not release GQL scalar probe plan");
		*plan = (GqlScalarProbePlan) {.fragment = fragment};
	}
	value.value.boolean = gql_run_exists_values(fragment, fields, missing, &plan->stmt);
	pfree(fields);
	pfree(missing);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(gql_pack_property_scalar(&value))};
}

static bytea *
pack_jsonb_scalar(Jsonb *json)
{
	JsonbValue	value;
	GqlPropertyScalar scalar;

	check_value_length(json, true);
	if (JsonbExtractScalar(&json->root, &value))
	{
		switch (value.type)
		{
			case jbvNull:
				return NULL;
			case jbvNumeric:
				return gql_pack_exact_scalar(value.val.numeric);
			case jbvBool:
				scalar = (GqlPropertyScalar) {.kind = GQL_PROPERTY_BOOL,
					.value.boolean = value.val.boolean};
				return gql_pack_property_scalar(&scalar);
			case jbvString:
			{
				const char *bytes = value.val.string.val;
				int			length = value.val.string.len;
				char	   *utf8 = pg_server_to_any(bytes, length, PG_UTF8);
				bytea	   *result;

				scalar = (GqlPropertyScalar) {.kind = GQL_PROPERTY_STRING, .value.string = {
					.bytes = utf8, .length = utf8 == bytes ? length : strlen(utf8)}};
				result = gql_pack_property_scalar(&scalar);
				if (utf8 != bytes)
					pfree(utf8);
				return result;
			}
			default:
				break;
		}
	}
	ereport(ERROR,
			(errcode(GQL_STATUS_INVALID_VALUE_TYPE),
			 errmsg("JSONB choice result does not have a supported GQL scalar type"),
			 gql_status_detail(GQL_STATUS_INVALID_VALUE_TYPE)));
	pg_unreachable();
}

Datum
pg_gql_jsonb_scalar(PG_FUNCTION_ARGS)
{
	Jsonb	   *input = PG_GETARG_JSONB_P(0);
	bytea	   *result = pack_jsonb_scalar(input);

	PG_FREE_IF_COPY(input, 0);
	if (result == NULL)
		PG_RETURN_NULL();
	PG_RETURN_BYTEA_P(result);
}

static __attribute__((unused)) GqlBooleanValue
eval_json_operator_input(GqlBooleanValue input, Oid type) // lgtm[cpp/unused-static-function]
{
	bytea	   *result = NULL;

	if (input.value != (Datum) 0)
	{
		Jsonb	   *json;
		Datum		cured;
		bool		isnull;

		if (input.kind != GQL_BOOL_INPUT_RAW_JSON)
			invalid_boolean_program();
		json = DatumGetJsonbP(input.value);
		if (type == JSONBOID)
			result = pack_jsonb_scalar(json);
		else
		{
			cured = cast_property(json, type, &isnull, GQL_STATUS_INVALID_VALUE_TYPE, true);
			if (!isnull && type == NUMERICOID)
				result = gql_pack_exact_scalar(DatumGetNumeric(cured));
			else if (!isnull)
			{
				text	   *string = DatumGetTextPP(cured);
				GqlPropertyScalar scalar = {.kind = GQL_PROPERTY_STRING, .value.string = {
					.bytes = VARDATA_ANY(string), .length = VARSIZE_ANY_EXHDR(string)}};

				result = gql_pack_property_scalar(&scalar);
				pfree(string);
			}
		}
		if ((Pointer) json != DatumGetPointer(input.value))
			pfree(json);
	}
	free_boolean_value(input);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result), .json_numeric = type == NUMERICOID};
}

static __attribute__((unused)) Jsonb *
property_scalar_to_jsonb(const GqlPropertyScalar *selected) // lgtm[cpp/unused-static-function]
{
	JsonbValue	scalar;
	Jsonb	   *result;

	switch (selected->kind)
	{
		case GQL_PROPERTY_BOOL:
			scalar.type = jbvBool;
			scalar.val.boolean = selected->value.boolean;
			break;
		case GQL_PROPERTY_INT:
		case GQL_PROPERTY_EXACT:
			scalar.type = jbvNumeric;
			scalar.val.numeric = property_as_numeric(selected);
			break;
		case GQL_PROPERTY_FLOAT:
			return gql_float_to_jsonb(selected->value.floating);
		case GQL_PROPERTY_STRING:
			if (GetDatabaseEncoding() != PG_UTF8)
				invalid_boolean_program();
			if (memchr(selected->value.string.bytes, '\0', selected->value.string.length) != NULL)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("GQL strings containing U+0000 are not supported in this expression"),
						 errdetail("This expression requires a value representable as PostgreSQL text or JSONB.")));
			scalar.type = jbvString;
			scalar.val.string.val = unconstify(char *, selected->value.string.bytes);
			scalar.val.string.len = selected->value.string.length;
			break;
		default:
			invalid_boolean_program();
	}
	result = JsonbValueToJsonb(&scalar);
	if (scalar.type == jbvNumeric)
		pfree(scalar.val.numeric);
	return result;
}

Jsonb *
gql_property_frame_to_jsonb(Datum value)
{
	bytea	   *frame = DatumGetByteaPP(value);
	GqlPropertyScalar selected;
	Jsonb	   *result;

	gql_decode_property_scalar(frame, &selected);
	result = property_scalar_to_jsonb(&selected);
	if ((Pointer) frame != DatumGetPointer(value))
		pfree(frame);
	return result;
}

Datum
pg_gql_property_frame_to_jsonb(PG_FUNCTION_ARGS)
{
	PG_RETURN_JSONB_P(gql_property_frame_to_jsonb(PG_GETARG_DATUM(0)));
}

static __attribute__((unused)) GqlBooleanValue
eval_program_json_result(GqlBooleanInputs *inputs, GqlBooleanValue value) // lgtm[cpp/unused-static-function]
{
	GqlBooleanValue result = {.kind = GQL_BOOL_INPUT_RAW_JSON, .temporary = true};
	GqlPropertyScalar selected;

	if (value.kind == GQL_BOOL_INPUT_RAW_JSON || value.value == (Datum) 0)
		return value;
	if (read_boolean_frame(inputs, value, &selected))
		result.value = PointerGetDatum(property_scalar_to_jsonb(&selected));
	free_boolean_value(value);
	return result;
}

static __attribute__((unused)) GqlBooleanValue
boolean_exact_integer(int32 integer, bool scaled) // lgtm[cpp/unused-static-function]
{
	Numeric		number = int64_to_numeric(integer);
	bytea	   *result;

	if (scaled)
	{
		Numeric		rounded = DatumGetNumeric(DirectFunctionCall2(numeric_round, NumericGetDatum(number),
															  Int32GetDatum(GQL_EXACT_QUOTIENT_SCALE)));

		pfree(number);
		number = rounded;
	}
	result = gql_pack_exact_scalar(number);

	pfree(number);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result)};
}

static GqlBooleanValue
eval_integer_additions(StringInfo code, GqlBooleanInputs *inputs)
{
	StringInfoData steps = read_arithmetic_steps(code, GQL_INTEGER_ADDITION_BYTES);
	GqlBooleanValue result;

	/* The literal right primaries cannot fail or suppress the seed. */
	result = read_boolean_operand(code, inputs);
	while (result.value != (Datum) 0 && steps.cursor < steps.len)
	{
		int			encoded = pq_getmsgbyte(&steps);
		GqlScalarKind op = checked_additive_operator(encoded & ~GQL_INTEGER_ADDITION_SCALED);
		int32		integer = pq_getmsgint(&steps, 4);

		StaticAssertDecl(GQL_SCALAR_ADD < GQL_INTEGER_ADDITION_SCALED &&
						 GQL_SCALAR_SUBTRACT < GQL_INTEGER_ADDITION_SCALED, "arithmetic operator overlaps scale bit");
		CHECK_FOR_INTERRUPTS();
		result = eval_boolean_arithmetic(inputs, result,
										 boolean_exact_integer(integer, (encoded & GQL_INTEGER_ADDITION_SCALED) != 0), op);
	}
	return result;
}

typedef struct GqlCapturedFactor
{
	GqlBooleanValue value;
	int			sign;
	char	   *program;
	int			bytes;
} GqlCapturedFactor;

typedef struct GqlCapturedTerm
{
	GqlCapturedFactor *factors;
	const char *operators;
	int			count;
	bool		ready;
	bool		loaded;
} GqlCapturedTerm;

static __attribute__((unused)) void
read_captured_primaries(StringInfo code, GqlBooleanInputs *inputs, GqlCapturedTerm *term, // lgtm[cpp/unused-static-function]
						bool lazy_rhs, bool *has_operators)
{
	term->loaded = true;
	term->ready = true;
	for (int j = 0; j < term->count; j++)
	{
		GqlCapturedFactor *factor = &term->factors[j];
		StringInfoData program;
		StringInfo operand = code;

		if (lazy_rhs)
		{
			initReadOnlyStringInfo(&program, factor->program, factor->bytes);
			operand = &program;
		}
		factor->sign = read_boolean_term_sign(operand);
		factor->value = read_boolean_operand(operand, inputs);
		if (lazy_rhs)
			pq_getmsgend(operand);
		*has_operators |= factor->sign >= 0;
		term->ready &= factor->value.value != (Datum) 0;
	}
}

static __attribute__((unused)) bool
captured_additive_seed_reached(StringInfo steps, GqlBooleanInputs *inputs, // lgtm[cpp/unused-static-function]
							   GqlCapturedTerm *terms, int count, bool *has_operators)
{
	/* Descend the left prefixes until the last NULL right term guards one. */
	for (int pos = steps->len - GQL_CAPTURED_ARITHMETIC_BYTES; pos >= 0;
		 pos -= GQL_CAPTURED_ARITHMETIC_BYTES)
	{
		int			index;

		CHECK_FOR_INTERRUPTS();
		steps->cursor = pos;
		(void) checked_additive_operator(pq_getmsgbyte(steps));
		index = pq_getmsgbyte(steps);
		if (index >= count)
			invalid_boolean_program();
		if (!terms[index].loaded)
			read_captured_primaries(NULL, inputs, &terms[index], true, has_operators);
		if (!terms[index].ready)
			return false;
	}
	steps->cursor = 0;
	return true;
}

static __attribute__((unused)) GqlBooleanValue
eval_captured_arithmetic(StringInfo code, GqlBooleanInputs *inputs, bool product, bool lazy_rhs, // lgtm[cpp/unused-static-function]
						 StringInfo left_code, GqlScalarKind additive_op)
{
	/*
	 * Evaluate a captured additive or multiplicative arithmetic chain over
	 * compiled boolean-program terms, short-circuiting unreached operands
	 * when NULL right-hand terms suppress earlier prefix steps.
	 */
	int			count = pq_getmsgbyte(code);
	StringInfoData steps = read_arithmetic_steps(code, GQL_CAPTURED_ARITHMETIC_BYTES);
	GqlCapturedTerm right[GQL_MAX_CAPTURED_TERMS];
	GqlCapturedFactor small[32];
	GqlCapturedFactor *factors;
	GqlBooleanValue result = {.kind = GQL_BOOL_INPUT_NULL};
	GqlBooleanValue left;
	int			factor_count = 0;
	int			seed_sign = -1;
	bool		ready = true;
	bool		has_operators = false;

	if (count <= 0 || count > GQL_MAX_CAPTURED_TERMS)
		invalid_boolean_program();
	for (int i = 0; i < count; i++)
	{
		right[i].count = product ? 1 : pq_getmsgbyte(code);
		if (right[i].count <= 0 || right[i].count > GQL_MAX_CAPTURED_FACTORS)
			invalid_boolean_program();
		right[i].operators = pq_getmsgbytes(code, right[i].count - 1);
		for (int j = 0; j < right[i].count - 1; j++)
		{
			GqlScalarKind op = right[i].operators[j];

			if (op != GQL_SCALAR_MULTIPLY && op != GQL_SCALAR_DIVIDE)
				invalid_boolean_program();
		}
		has_operators |= right[i].count > 1;
		factor_count += right[i].count;
	}
	if (factor_count > GQL_MAX_CAPTURED_PRIMARIES - (product ? 1 : 0))
		invalid_boolean_program();
	factors = factor_count <= lengthof(small) ? small : palloc_array(GqlCapturedFactor, factor_count);
	if (product)
	{
		seed_sign = read_boolean_term_sign(code);
		result = read_boolean_operand(code, inputs);
		ready = result.value != (Datum) 0;
	}
	factor_count = 0;
	for (int i = 0; i < count; i++)
	{
		right[i].factors = &factors[factor_count];
		factor_count += right[i].count;
		right[i].loaded = false;
		if (lazy_rhs)
		{
			for (int j = 0; j < right[i].count; j++)
			{
				GqlCapturedFactor *factor = &right[i].factors[j];
				int			end = read_boolean_end(code);

				factor->program = code->data + code->cursor;
				factor->bytes = end - code->cursor;
				code->cursor = end;
			}
		}
		else
		{
			read_captured_primaries(code, inputs, &right[i], false, &has_operators);
			ready &= right[i].ready;
		}
	}
	if (!product)
	{
		int			end = read_boolean_end(code);

		if (lazy_rhs ? captured_additive_seed_reached(&steps, inputs, right, count, &has_operators) : ready)
		{
			result = read_boolean_operand(code, inputs);
			if (code->cursor != end)
				invalid_boolean_program();
		}
		else
			code->cursor = end;
	}
	else if (!ready)
	{
		free_boolean_value(result);
		result = (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_NULL};
	}
	else if (left_code != NULL)
	{
		left = read_boolean_operand(left_code, inputs);
		pq_getmsgend(left_code);
	}
	if (product && ready)
		result = eval_boolean_sign(inputs, result, seed_sign);
	if (!ready && !product && has_operators)
	{
		int			restart = 0;

		/* A NULL term skips its left prefix, not later terms' operators. */
		while (steps.cursor < steps.len)
		{
			int			index;

			(void) checked_additive_operator(pq_getmsgbyte(&steps));
			index = pq_getmsgbyte(&steps);
			if (index >= count)
				invalid_boolean_program();
			if (!right[index].ready)
				restart = steps.cursor;
		}
		steps.cursor = restart;
		ready = true;
	}
	while (ready && (result.value != (Datum) 0 || has_operators) && steps.cursor < steps.len)
	{
		GqlScalarKind op = pq_getmsgbyte(&steps);
		int			index = pq_getmsgbyte(&steps);
		GqlCapturedTerm *term;
		GqlCapturedFactor *first;
		GqlBooleanValue borrowed;

		CHECK_FOR_INTERRUPTS();
		if (index >= count ||
			(product ? op != GQL_SCALAR_MULTIPLY && op != GQL_SCALAR_DIVIDE :
			 op != GQL_SCALAR_ADD && op != GQL_SCALAR_SUBTRACT))
			invalid_boolean_program();
		term = &right[index];
		first = term->factors;
		first->value = eval_boolean_sign(inputs, first->value, first->sign);
		first->sign = -1;
		if (term->count > 1)
		{
			/* A right product runs only after its independent additive left side. */
			for (int i = 1; i < term->count; i++)
			{
				GqlCapturedFactor *factor = &term->factors[i];
				GqlBooleanValue value = eval_boolean_sign(inputs, factor->value, factor->sign);

				first->value = eval_boolean_arithmetic(inputs, first->value, value, term->operators[i - 1]);
			}
			term->count = 1;
		}
		if (result.value != (Datum) 0 && result.kind != GQL_BOOL_INPUT_RAW_JSON &&
			first->value.kind == GQL_BOOL_INPUT_RAW_JSON)
			first->value = eval_json_operator_input(first->value, NUMERICOID);
		borrowed = first->value;
		borrowed.borrowed = true;
		result = eval_boolean_arithmetic(inputs, result, borrowed, op);
	}
	for (int i = 0; i < count; i++)
		if (right[i].loaded)
			for (int j = 0; j < right[i].count; j++)
				free_boolean_value(right[i].factors[j].value);
	if (factors != small)
		pfree(factors);
	if (ready && left_code != NULL)
		result = eval_boolean_arithmetic(inputs, left, result, additive_op);
	return result;
}

static __attribute__((unused)) GqlBooleanValue
read_boolean_string_unary(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlScalarKind op;
	GqlBooleanValue input;
	GqlPropertyScalar string;
	bytea	   *result = NULL;

	if (code->cursor == code->len)
		invalid_boolean_program();
	op = pq_getmsgbyte(code);
	if (op != GQL_SCALAR_CHAR_LENGTH)
	{
		GqlNormalForm form = GQL_NORMAL_UNSPECIFIED;

		if (op == GQL_SCALAR_NORMALIZE || op == GQL_SCALAR_NORMALIZED ||
			op == GQL_SCALAR_NOT)
		{
			if (code->cursor == code->len)
				invalid_boolean_program();
			form = pq_getmsgbyte(code);
			if (form >= GQL_NORMAL_UNSPECIFIED)
				invalid_boolean_program();
		}
		else if (op != GQL_SCALAR_TRIM && op != GQL_SCALAR_UPPER &&
				 op != GQL_SCALAR_LOWER)
			invalid_boolean_program();
		input = read_boolean_operand(code, inputs);
		/* A simple CASE selector stays raw until a reached WHEN needs a string. */
		if (input.kind == GQL_BOOL_INPUT_RAW_JSON &&
			(op == GQL_SCALAR_NORMALIZED || op == GQL_SCALAR_NOT))
			input = eval_json_operator_input(input, TEXTOID);
		return eval_boolean_string(inputs, op, form, input, (GqlBooleanValue) {0});
	}
	input = read_boolean_operand(code, inputs);
	if (read_boolean_frame(inputs, input, &string))
	{
		GqlPropertyScalar length = {.kind = GQL_PROPERTY_INT,
			.value.integer = property_scalar_characters(&string, true)};

		result = gql_pack_property_scalar(&length);
	}
	free_boolean_value(input);
	return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
		.value = PointerGetDatum(result)};
}

static __attribute__((unused)) GqlBooleanValue
read_boolean_arithmetic(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlBooleanValue left;
	GqlBooleanValue right;
	GqlScalarKind op;

	if (code->cursor == code->len)
		invalid_boolean_program();
	op = pq_getmsgbyte(code);
	if (op != GQL_SCALAR_ADD && op != GQL_SCALAR_SUBTRACT &&
		op != GQL_SCALAR_MULTIPLY && op != GQL_SCALAR_DIVIDE)
		invalid_boolean_program();
	if (op == GQL_SCALAR_ADD || op == GQL_SCALAR_SUBTRACT)
	{
		int			end = read_boolean_end(code);

		right = read_boolean_operand(code, inputs);
		if (code->cursor >= end)
			invalid_boolean_program();
		if (right.value == (Datum) 0)
		{
			code->cursor = end;
			return right;
		}
		left = read_boolean_operand(code, inputs);
		if (code->cursor != end)
			invalid_boolean_program();
	}
	else
	{
		left = read_boolean_operand(code, inputs);
		right = read_boolean_operand(code, inputs);
	}
	return eval_boolean_arithmetic(inputs, left, right, op);
}

static __attribute__((unused)) GqlBooleanValue
read_boolean_operand(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	/*
	 * Decode and evaluate a single compiled boolean-program scalar operand
	 * instruction from the bytecode stream, dispatching property lookups,
	 * constants, conditionals, string operations, and arithmetic terms.
	 *
	 * Returns the resulting GqlBooleanValue tagged with its runtime scalar
	 * kind, null/error state, and payload.
	 */
	GqlBooleanOperand kind;

	check_stack_depth();
	if (code->cursor == code->len)
		invalid_boolean_program();
	kind = pq_getmsgbyte(code);
	if (inputs->wide_replay)
	{
		uint32		slot;
		GqlBooleanValue operand;
		int			sign = -1;

		/* A deferred parenthesized sign wraps one direct frame slot.
		 * Keep the sign inside its primary's span, not the term guard. */
		if (kind == GQL_BOOL_INPUT_SIGN)
		{
			sign = read_boolean_sign(code);
			kind = pq_getmsgbyte(code);
		}
		if (kind != GQL_BOOL_INPUT_FRAME)
			invalid_boolean_program();
		/* Column zero is the parallel array of private coefficients. */
		slot = (uint32) pq_getmsgint(code, 4) - 1;
		operand = read_boolean_constant(inputs, kind, slot);
		if (!inputs->constant_nulls[0][slot])
		{
			if (operand.value != (Datum) 0)
				invalid_boolean_program();
			operand.value = inputs->constants[0][slot];
			operand.wide_exact = true;
		}
		return sign < 0 ? operand : eval_boolean_sign(inputs, operand, sign);
	}
	switch (kind)
	{
		case GQL_BOOL_INPUT_PROPERTY:
			return read_boolean_property(code, inputs);
		case GQL_BOOL_INPUT_JSON_PROPERTY:
			return read_boolean_json_property(code, inputs);
		case GQL_BOOL_INPUT_MATCHED_PROPERTY:
			return read_matched_property(code, inputs);
		case GQL_BOOL_INPUT_REFERENCE_PROPERTY:
			return read_reference_property(code, inputs);
		case GQL_BOOL_INPUT_ELEMENT_REFERENCE:
			{
				uint32		slot = pq_getmsgint(code, 4);

				if (slot >= (uint32) inputs->capture_count || inputs->reference_captures == NULL ||
					!inputs->reference_captures[slot])
					invalid_boolean_program();
				slot += inputs->count;
				return (GqlBooleanValue) {.kind = kind,
					.value = inputs->nulls[slot] ? (Datum) 0 : inputs->values[slot]};
			}
		case GQL_BOOL_INPUT_JSON_NUMERIC:
		case GQL_BOOL_INPUT_JSON_STRING:
		case GQL_BOOL_INPUT_JSON_SCALAR:
			return eval_json_operator_input(read_boolean_operand(code, inputs),
											kind == GQL_BOOL_INPUT_JSON_NUMERIC ? NUMERICOID :
											kind == GQL_BOOL_INPUT_JSON_STRING ? TEXTOID : JSONBOID);
		case GQL_BOOL_INPUT_EXISTS:
			return read_compiled_exists(code, inputs);
		case GQL_BOOL_INPUT_NULL:
			return (GqlBooleanValue) {.kind = kind};
		case GQL_BOOL_INPUT_EXACT_INTEGER:
			return boolean_exact_integer(pq_getmsgint(code, 4), false);
		case GQL_BOOL_INPUT_INTEGER_ADDITIONS:
			return eval_integer_additions(code, inputs);
		case GQL_BOOL_INPUT_CAPTURED_ADDITIONS:
		case GQL_BOOL_INPUT_LAZY_ADDITIONS:
			return eval_captured_arithmetic(code, inputs, false, kind == GQL_BOOL_INPUT_LAZY_ADDITIONS, NULL, 0);
		case GQL_BOOL_INPUT_EXACT_LITERAL:
			{
				int			end = read_boolean_end(code);
				int			size = end - code->cursor;
				const char *bytes = pq_getmsgbytes(code, size);
				GqlPropertyScalar literal;

				if (size == 0 || (unsigned char) *bytes != GQL_PROPERTY_EXACT ||
					!gql_property_scalar_view(bytes, size, &literal))
					invalid_boolean_program();
				return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
					.value = PointerGetDatum(gql_pack_property_scalar(&literal))};
			}
		case GQL_BOOL_INPUT_UNIT_SET:
			return eval_program_unit_set(code, inputs);
		case GQL_BOOL_INPUT_IDENTITY:
			{
				uint32		slot = (uint32) pq_getmsgint(code, 4) - 1;

				if (!inputs->unit_sets || slot >= (uint32) inputs->count || !inputs->identities[slot])
					invalid_boolean_program();
				return (GqlBooleanValue) {.kind = kind,
					.value = inputs->nulls[slot] ? (Datum) 0 : inputs->values[slot]};
			}
		case GQL_BOOL_INPUT_EXACT_RESULT:
		case GQL_BOOL_INPUT_FLOAT_RESULT:
			return eval_program_numeric_result(code, inputs, kind == GQL_BOOL_INPUT_FLOAT_RESULT);
		case GQL_BOOL_INPUT_OPEN_NUMERIC:
			{
				GqlBooleanValue operand = read_boolean_operand(code, inputs);

				operand.open_numeric = true;
				return operand;
			}
		case GQL_BOOL_INPUT_OPEN_STRING:
			{
				GqlBooleanValue operand = read_boolean_operand(code, inputs);
				GqlPropertyScalar scalar;

				if (read_boolean_frame(inputs, operand, &scalar))
					check_property_string(&scalar, true);
				return operand;
			}
		case GQL_BOOL_INPUT_JSON_RESULT:
			return eval_program_json_result(inputs, read_boolean_operand(code, inputs));
		case GQL_BOOL_INPUT_SIGN:
			{
				int			sign = read_boolean_sign(code);

				return eval_boolean_sign(inputs, read_boolean_operand(code, inputs), sign);
			}
		case GQL_BOOL_INPUT_COALESCE:
		case GQL_BOOL_INPUT_CASE:
			return eval_boolean_conditional(code, inputs, kind == GQL_BOOL_INPUT_CASE, NULL);
		case GQL_BOOL_INPUT_SIMPLE_CASE:
			return eval_boolean_simple_case(code, inputs, NULL);
		case GQL_BOOL_INPUT_CASE_OPERAND:
			{
				GqlBooleanValue operand;

				if (inputs->case_operand == NULL)
					invalid_boolean_program();
				operand = *inputs->case_operand;
				operand.borrowed = true;
				return operand;
			}
		case GQL_BOOL_INPUT_NULLIF:
			{
				GqlBooleanValue left = read_boolean_operand(code, inputs);
				GqlBooleanValue right = read_boolean_operand(code, inputs);
				GqlBooleanTruth equal = eval_boolean_comparison(inputs, GQL_COMPARE_EQ, left, right);

				free_boolean_value(right);
				if (equal != GQL_BOOL_TRUE)
					return left;
				free_boolean_value(left);
				return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_NULL};
			}
		case GQL_BOOL_INPUT_PREDICATE:
			{
				GqlBooleanTruth truth = eval_boolean_program(code, inputs);
				GqlPropertyScalar value = {.kind = GQL_PROPERTY_BOOL, .value.boolean = truth == GQL_BOOL_TRUE};

				if (truth == GQL_BOOL_UNKNOWN)
					return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_NULL};
				return (GqlBooleanValue) {.kind = GQL_BOOL_INPUT_PROPERTY, .temporary = true,
					.value = PointerGetDatum(gql_pack_property_scalar(&value))};
			}
		case GQL_BOOL_INPUT_PRODUCT:
		case GQL_BOOL_INPUT_CONCAT:
			return eval_boolean_chain(code, inputs, kind == GQL_BOOL_INPUT_CONCAT, NULL, 0);
		case GQL_BOOL_INPUT_CAPTURED_CONCAT:
			return eval_captured_concat(code, inputs);
		case GQL_BOOL_INPUT_STRING_SLICE:
			{
				GqlScalarKind op;
				GqlBooleanValue string;
				GqlBooleanValue length;

				if (code->cursor == code->len)
					invalid_boolean_program();
				op = pq_getmsgbyte(code);
				if (op != GQL_SCALAR_LEFT && op != GQL_SCALAR_RIGHT)
					invalid_boolean_program();
				string = read_boolean_operand(code, inputs);
				length = read_boolean_operand(code, inputs);
				return eval_boolean_string(inputs, op, GQL_NORMAL_UNSPECIFIED, string, length);
			}
		case GQL_BOOL_INPUT_STRING_UNARY:
			return read_boolean_string_unary(code, inputs);
		case GQL_BOOL_INPUT_JSON:
		case GQL_BOOL_INPUT_RAW_JSON:
		case GQL_BOOL_INPUT_FRAME:
		case GQL_BOOL_INPUT_REFERENCE_CONSTANT:
		case GQL_BOOL_INPUT_NUMERIC_PROPERTY:
			{
				uint32		slot;

				if (code->len - code->cursor < 4)
					invalid_boolean_program();
				slot = (uint32) pq_getmsgint(code, 4) - 1;
				if (kind == GQL_BOOL_INPUT_REFERENCE_CONSTANT)
				{
					if (inputs->dispatch == NULL)
						invalid_boolean_program();
					kind = GQL_BOOL_INPUT_ELEMENT_REFERENCE;
				}
				return kind == GQL_BOOL_INPUT_NUMERIC_PROPERTY ?
					read_boolean_numeric_property(inputs, slot) : read_boolean_constant(inputs, kind, slot);
			}
		case GQL_BOOL_INPUT_ADDITIVE_TERM:
			{
				GqlScalarKind op;
				StringInfoData left;
				int			end;

				if (code->cursor == code->len)
					invalid_boolean_program();
				op = pq_getmsgbyte(code);
				if (op != GQL_SCALAR_ADD && op != GQL_SCALAR_SUBTRACT)
					invalid_boolean_program();
				end = read_boolean_end(code);
				left = (StringInfoData) {.data = code->data + code->cursor, .len = end - code->cursor};
				code->cursor = end;
				return eval_boolean_chain(code, inputs, false, &left, op);
			}
		case GQL_BOOL_INPUT_ARITHMETIC:
			return read_boolean_arithmetic(code, inputs);
		default:
			invalid_boolean_program();
			pg_unreachable();
	}
}

static __attribute__((unused)) GqlBooleanTruth
eval_boolean_comparison(GqlBooleanInputs *inputs, GqlComparison op, // lgtm[cpp/unused-static-function]
						GqlBooleanValue left, GqlBooleanValue right)
{
	GqlPropertyScalar a;
	int			order;

	if (left.value == (Datum) 0 || right.value == (Datum) 0)
		return GQL_BOOL_UNKNOWN;
	if (left.kind == GQL_BOOL_INPUT_ELEMENT_REFERENCE || right.kind == GQL_BOOL_INPUT_ELEMENT_REFERENCE)
	{
		bytea	   *left_ref;
		bytea	   *right_ref;

		if (left.kind != right.kind)
			invalid_boolean_program();
		left_ref = DatumGetByteaPP(left.value);
		right_ref = DatumGetByteaPP(right.value);
		order = gql_compare_element_references(left_ref, right_ref);
		if ((Pointer) left_ref != DatumGetPointer(left.value))
			pfree(left_ref);
		if ((Pointer) right_ref != DatumGetPointer(right.value))
			pfree(right_ref);
	}
	else if (left.kind == GQL_BOOL_INPUT_IDENTITY || right.kind == GQL_BOOL_INPUT_IDENTITY)
	{
		int64		left_id;
		int64		right_id;

		if (left.kind != right.kind)
			invalid_boolean_program();
		left_id = DatumGetInt64(left.value);
		right_id = DatumGetInt64(right.value);
		order = (left_id > right_id) - (left_id < right_id);
	}
	else if (left.kind == GQL_BOOL_INPUT_RAW_JSON || right.kind == GQL_BOOL_INPUT_RAW_JSON ||
			 ((left.kind == GQL_BOOL_INPUT_JSON) != (right.kind == GQL_BOOL_INPUT_JSON)))
	{
		bool		reversed = left.kind == GQL_BOOL_INPUT_RAW_JSON ||
			(right.kind != GQL_BOOL_INPUT_RAW_JSON && left.kind == GQL_BOOL_INPUT_JSON);
		GqlBooleanValue json_value = reversed ? left : right;
		GqlBooleanValue frame = reversed ? right : left;
		Jsonb	   *json;
		bool		isnull;

		json = DatumGetJsonbP(json_value.value);
		if (frame.kind == GQL_BOOL_INPUT_RAW_JSON || frame.kind == GQL_BOOL_INPUT_JSON)
		{
			Jsonb	   *other = DatumGetJsonbP(frame.value);

			/* Equality preserves JSONB containers; ordered comparisons still require scalars. */
			order = compare_jsonb_scalars(other, json, op == GQL_COMPARE_EQ || op == GQL_COMPARE_NE, true, &isnull);
			if ((Pointer) other != DatumGetPointer(frame.value))
				pfree(other);
		}
		else if (read_boolean_frame(inputs, frame, &a))
			order = compare_open_jsonb(&a, json, true, &isnull);
		else
			isnull = true;
		if ((Pointer) json != DatumGetPointer(json_value.value))
			pfree(json);
		if (isnull)
			return GQL_BOOL_UNKNOWN;
		if (reversed)
			order = -order;
	}
	else
	{
		GqlPropertyScalar b;

		if (!read_boolean_frame(inputs, left, &a) || !read_boolean_frame(inputs, right, &b))
			return GQL_BOOL_UNKNOWN;
		order = compare_open_properties(&a, &b, true);
	}
	return gql_order_truth(op, order);
}

static __attribute__((unused)) GqlBooleanTruth
eval_boolean_test(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlComparison test;
	GqlBooleanValue left;
	GqlBooleanTruth result;

	if (code->cursor == code->len)
		invalid_boolean_program();
	test = pq_getmsgbyte(code);
	left = read_boolean_operand(code, inputs);
	if (test == GQL_COMPARE_IS_NULL || test == GQL_COMPARE_IS_NOT_NULL)
		result = ((left.value == (Datum) 0) == (test == GQL_COMPARE_IS_NULL)) ? GQL_BOOL_TRUE : GQL_BOOL_FALSE;
	else if (test >= GQL_COMPARE_EQ && test <= GQL_COMPARE_GE)
	{
		GqlBooleanValue right = read_boolean_operand(code, inputs);

		result = eval_boolean_comparison(inputs, test, left, right);
		free_boolean_value(right);
	}
	else if (test == GQL_COMPARE_BOOLEAN)
	{
		if (left.kind == GQL_BOOL_INPUT_RAW_JSON)
		{
			Jsonb	   *json = left.value == (Datum) 0 ? NULL : DatumGetJsonbP(left.value);
			bool		isnull;
			Datum		boolean = cast_property(json, BOOLOID, &isnull, GQL_STATUS_INVALID_VALUE_TYPE, true);

			result = isnull ? GQL_BOOL_UNKNOWN : DatumGetBool(boolean) ? GQL_BOOL_TRUE : GQL_BOOL_FALSE;
		}
		else
		{
			GqlPropertyScalar scalar;

			result = !read_boolean_frame(inputs, left, &scalar) ? GQL_BOOL_UNKNOWN :
				property_scalar_boolean(&scalar, true) ? GQL_BOOL_TRUE : GQL_BOOL_FALSE;
		}
	}
	else
	{
		invalid_boolean_program();
		pg_unreachable();
	}
	free_boolean_value(left);
	return result;
}

typedef struct GqlElementIdentity
{
	uint32		owner;
	bytea	   *graph;
	int64		id;
	Jsonb	   *image;
} GqlElementIdentity;

static int
element_identity_order(const void *a, const void *b)
{
	const GqlElementIdentity *x = a;
	const GqlElementIdentity *y = b;

	if (x->graph)
	{
		Size		nx = VARSIZE_ANY_EXHDR(x->graph);
		Size		ny = VARSIZE_ANY_EXHDR(y->graph);
		int			cmp;

		if (nx != ny)
			return nx < ny ? -1 : 1;
		cmp = memcmp(VARDATA_ANY(x->graph), VARDATA_ANY(y->graph), nx);
		if (cmp != 0)
			return cmp;
	}
	else if (x->owner != y->owner)
		return x->owner < y->owner ? -1 : 1;
	if (x->image)
		return compareJsonbContainers(&x->image->root, &y->image->root);
	return (x->id > y->id) - (x->id < y->id);
}

/* §§19.11–12 GR 2. Null takes priority over incomparability, and both
 * take priority over a pair that already decides the result. The standalone
 * evaluator has JSON images, the packed evaluator has direct graph IDs. */
static bool
eval_element_relation(StringInfo code, const GqlBooleanInputs *inputs, bool packed)
{
	int			same = pq_getmsgbyte(code);
	int			n = packed ? pq_getmsgint(code, 4) : inputs->nconstants[0];
	bool		mixed = false;
	bool		first_node = false;
	bool		row_owners = !packed && inputs->nconstants[1] != 0;
	bool		has_null = false;
	bool		result = true;
	GqlElementIdentity *keys;

	if (same > 1 || n < 2 || !inputs->unit_sets ||
		n > (code->len - code->cursor) / (packed ? 9 : 5) ||
		(row_owners && inputs->nconstants[1] != n) ||
		(!packed && (inputs->count || inputs->capture_count)))
		invalid_boolean_program();
	keys = palloc0_array(GqlElementIdentity, n);
	for (int i = 0; i < n; i++)
	{
		int			node = pq_getmsgbyte(code);

		if (node > 1)
			invalid_boolean_program();
		keys[i].owner = (uint32) pq_getmsgint(code, 4);
		if (i == 0)
			first_node = node;
		else
			mixed |= node != first_node;
		if (packed)
		{
			uint32		slot = (uint32) pq_getmsgint(code, 4) - 1;

			if (slot >= (uint32) inputs->count || !inputs->identities[slot])
				invalid_boolean_program();
			if (inputs->nulls[slot])
				has_null = true;
			else
				keys[i].id = DatumGetInt64(inputs->values[slot]);
		}
		else if (inputs->constant_nulls[0][i])
			has_null = true;
		else
		{
			JsonbValue	scalar;

			keys[i].image = DatumGetJsonbP(inputs->constants[0][i]);
			if (!JsonbExtractScalar(&keys[i].image->root, &scalar))
				invalid_boolean_program();
			has_null |= scalar.type == jbvNull;
			if (row_owners && scalar.type != jbvNull)
			{
				/* Bytewise graph names follow same_graph even under ICU. */
				if (inputs->constant_nulls[1][i])
					invalid_boolean_program();
				keys[i].graph = DatumGetByteaPP(inputs->constants[1][i]);
			}
		}
	}
	if (has_null)
		ereport(ERROR, (errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
						errmsg("GQL element predicate does not allow NULL"),
						gql_status_detail(ERRCODE_NULL_VALUE_NOT_ALLOWED)));
	if (mixed)
		ereport(ERROR, (errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
						errmsg("GQL element predicate requires comparable elements"),
						gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE)));
	if (!same && n > 2)
		qsort(keys, n, sizeof(*keys), element_identity_order);
	for (int i = 1; i < n; i++)
	{
		if ((element_identity_order(&keys[i - 1], &keys[i]) == 0) != same)
		{
			result = false;
			break;
		}
	}
	pfree(keys);
	return result;
}

static __attribute__((unused)) GqlBooleanTruth
eval_boolean_program(StringInfo code, GqlBooleanInputs *inputs) // lgtm[cpp/unused-static-function]
{
	GqlPredicateKind op;

	check_stack_depth();
	CHECK_FOR_INTERRUPTS();
	if (code->cursor == code->len)
		goto invalid;
	op = pq_getmsgbyte(code);
	if ((int) op == GQL_BOOL_PROGRAM_ELEMENTS)
		return eval_element_relation(code, inputs, true) ? GQL_BOOL_TRUE : GQL_BOOL_FALSE;
	switch (op)
	{
		case GQL_PREDICATE_TEST:
			return eval_boolean_test(code, inputs);
		case GQL_PREDICATE_AND:
		case GQL_PREDICATE_OR:
			{
				bool		is_and = op == GQL_PREDICATE_AND;
				int			end = read_boolean_end(code);
				GqlBooleanTruth left;
				GqlBooleanTruth right;

				left = eval_boolean_program(code, inputs);
				if (code->cursor >= end)
					goto invalid;
				if (left == (is_and ? GQL_BOOL_FALSE : GQL_BOOL_TRUE))
				{
					code->cursor = end;
					return left;
				}
				right = eval_boolean_program(code, inputs);
				if (code->cursor != end)
					goto invalid;
				return gql_binary_truth(is_and, left, right);
			}
		case GQL_PREDICATE_XOR:
			{
				int			end = read_boolean_end(code);
				GqlBooleanTruth left;
				GqlBooleanTruth right;

				left = eval_boolean_program(code, inputs);
				if (code->cursor >= end)
					goto invalid;
				right = eval_boolean_program(code, inputs);
				if (code->cursor != end)
					goto invalid;
				return gql_xor_truth(left, right);
			}
		case GQL_PREDICATE_NOT:
			return gql_negate_truth(eval_boolean_program(code, inputs));
		case GQL_PREDICATE_TRUTH_TEST:
			{
				GqlComparison test;
				GqlBooleanTruth value;

				if (code->cursor == code->len)
					goto invalid;
				test = pq_getmsgbyte(code);
				value = eval_boolean_program(code, inputs);
				if (!gql_is_truth_test(test))
					goto invalid;
				return gql_truth_result(test, value);
			}
		default:
			goto invalid;
	}

invalid:
	invalid_boolean_program();
	pg_unreachable();
}

typedef enum GqlPropertyProgramResult
{
	GQL_PROGRAM_BOOLEAN,
	GQL_PROGRAM_DEFERRED_EXACT,
	GQL_PROGRAM_DEFERRED_FLOAT,
	GQL_PROGRAM_SCALAR,
	GQL_PROGRAM_UNIT_SCALAR,
	GQL_PROGRAM_UNIT_IDENTITY,
	GQL_PROGRAM_UNIT_JSON,
	GQL_PROGRAM_PREFIX,
	GQL_PROGRAM_UNIT_PREFIX
} GqlPropertyProgramResult;

static __attribute__((unused)) List *
read_property_program_inputs(HeapTupleHeader header, GqlBooleanInputs *inputs, uint32 chunked_count) // lgtm[cpp/unused-static-function]
{
	/*
	 * Unpack the outer composite or chunked composite input tuple into
	 * property_map, graphid, and element-reference slots for property
	 * bytecode evaluation.
	 */
	HeapTupleData outer = {.t_len = HeapTupleHeaderGetDatumLength(header), .t_data = header};
	TupleDesc	outer_desc = lookup_rowtype_tupdesc(HeapTupleHeaderGetTypeId(header),
												   HeapTupleHeaderGetTypMod(header));
	Oid			map_type = gql_type_oid("property_map");
	Oid			identity_type = inputs->unit_sets ? gql_type_oid("graphid") : InvalidOid;
	Oid			node_reference_type = InvalidOid;
	Oid			edge_reference_type = InvalidOid;
	bool		chunked = chunked_count != 0;
	int			chunks = chunked ? outer_desc->natts : 1;
	int			offset = 0;
	List	   *copies = NIL;

	if (chunked && (chunked_count - 1) / MaxTupleAttributeNumber + 1 != (uint32) chunks)
		invalid_boolean_program();
	inputs->count = chunked ? (int) chunked_count : outer_desc->natts;
	inputs->values = palloc_array(Datum, inputs->count);
	inputs->nulls = palloc_array(bool, inputs->count);
	if (inputs->unit_sets)
		inputs->identities = palloc0_array(bool, inputs->count);

	for (int c = 0; c < chunks; c++)
	{
		HeapTupleData tuple = outer;
		TupleDesc	desc = outer_desc;

		if (chunked)
		{
			HeapTupleHeader chunk;
			bool		isnull;
			Datum		raw;
			Form_pg_attribute attr = TupleDescAttr(outer_desc, c);

			if (attr->attisdropped || attr->atttypid != RECORDOID)
				invalid_boolean_program();
			raw = heap_getattr(&outer, c + 1, outer_desc, &isnull);
			if (isnull)
				invalid_boolean_program();
			chunk = DatumGetHeapTupleHeader(raw);
			if ((Pointer) chunk != DatumGetPointer(raw))
				copies = lappend(copies, chunk);
			tuple = (HeapTupleData) {.t_len = HeapTupleHeaderGetDatumLength(chunk), .t_data = chunk};
			desc = lookup_rowtype_tupdesc(HeapTupleHeaderGetTypeId(chunk), HeapTupleHeaderGetTypMod(chunk));
			if (desc->natts != Min(MaxTupleAttributeNumber, inputs->count - offset))
				invalid_boolean_program();
		}
		for (int i = 0; i < desc->natts; i++)
		{
			Form_pg_attribute attr = TupleDescAttr(desc, i);
			int			slot = offset + i;

			if (inputs->dispatch != NULL && !attr->attisdropped && attr->atttypid == RECORDOID)
			{
				inputs->capture_count++;
				continue;
			}
			if (inputs->capture_count == 0 && !attr->attisdropped && attr->atttypid == map_type)
				continue;
			if (inputs->capture_count == 0 && !attr->attisdropped && inputs->dispatch != NULL &&
				attr->atttypid == JSONBOID)
			{
				if (inputs->json_map_slots == NULL)
					inputs->json_map_slots = palloc0_array(bool, inputs->count);
				inputs->json_map_slots[slot] = true;
				continue;
			}
			if (inputs->capture_count == 0 && !attr->attisdropped && inputs->unit_sets &&
				attr->atttypid == identity_type)
			{
				inputs->identities[slot] = true;
				continue;
			}
			if (inputs->dispatch != NULL && !attr->attisdropped)
			{
				if (!OidIsValid(node_reference_type))
				{
					node_reference_type = gql_type_oid("node_reference");
					edge_reference_type = gql_type_oid("edge_reference");
				}
				if (attr->atttypid == node_reference_type || attr->atttypid == edge_reference_type)
				{
					if (inputs->reference_captures == NULL)
						inputs->reference_captures = palloc0_array(bool, inputs->count);
					inputs->reference_captures[inputs->capture_count++] = true;
					continue;
				}
			}
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 inputs->unit_sets ? errmsg("GQL unit scalar inputs must be property maps or graph identities") :
					 errmsg("GQL Boolean property inputs must be property maps")));
		}
		heap_deform_tuple(&tuple, desc, inputs->values + offset, inputs->nulls + offset);
		offset += desc->natts;
		if (chunked)
			ReleaseTupleDesc(desc);
	}
	ReleaseTupleDesc(outer_desc);
	inputs->count -= inputs->capture_count;
	inputs->maps = palloc0_array(bytea *, inputs->count);
	return copies;
}

/* §4.12.6 and §22.20 SR 5 h. For a material exact value with k
 * integral digits and minimum scale s, every containing DECIMAL(p,t)
 * has t >= s and p >= max(1,k+t). Only the least such decimal can win.
 * Keep just the first containing binary integer by effective precision.
 * INT64 precedes UINT(18) on the equal 63-bit precision tie (IW021). */
GqlTypeBounds
gql_exact_source_type(Numeric number)
{
	static const GqlTypeBounds integers[] = {
		{GQL_BOUND_SIGNED, 0, 8}, {GQL_BOUND_UNSIGNED, 0, 8},
		{GQL_BOUND_SIGNED, 0, 16}, {GQL_BOUND_UNSIGNED, 0, 16},
		{GQL_BOUND_SIGNED, 0, 32}, {GQL_BOUND_UNSIGNED, 0, 32},
		{GQL_BOUND_SIGNED, 0, 64}, {GQL_BOUND_UNSIGNED, 0, 64},
		{GQL_BOUND_SIGNED, 0, 128}, {GQL_BOUND_UNSIGNED, 0, 128},
		{GQL_BOUND_SIGNED, 0, 256}, {GQL_BOUND_UNSIGNED, 0, 256}
	};
	GqlValueType decimal = {.family = GQL_TYPED_DEC, .max_items = -1};
	GqlValueType binary = {.family = GQL_TYPED_DEC, .max_items = -1};
	char	   *text;
	const char *start;
	int			scale;
	int			digits;
	bool		overflow = false;
	int64		integer;

	if (numeric_is_nan(number) || numeric_is_inf(number))
		elog(ERROR, "expected a finite GQL exact number");
	scale = DatumGetInt32(DirectFunctionCall1(numeric_min_scale, NumericGetDatum(number)));
	text = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(number)));
	start = text + (*text == '-');
	digits = *start == '0' ? 0 : strcspn(start, ".");
	pfree(text);
	decimal.scale = scale;
	decimal.bounds = (GqlTypeBounds) {GQL_BOUND_DECIMAL, scale, Max(1, digits + scale)};
	if (scale || digits > 78)	/* UINT256 has 78 digits. */
		return decimal.bounds;
	integer = numeric_int8_opt_error(number, &overflow);
	for (int i = 0; i < lengthof(integers); i++)
	{
		int			bits = integers[i].upper;
		bool		uns = integers[i].kind == GQL_BOUND_UNSIGNED;

		if (overflow && (bits < 64 || (bits == 64 && !uns)))
			continue;
		binary.bounds = integers[i];
		if (gql_type_precedence(&binary, &decimal) >= 0)
			break;
		if (overflow)
		{
			if (gql_type_bounds_match(NumericGetDatum(number), NUMERICOID, binary.bounds))
				return binary.bounds;
		}
		else
		{
			int64		limit;

			if (bits == 64)
				return binary.bounds;
			limit = INT64CONST(1) << (bits - !uns);
			if (integer >= (uns ? 0 : -limit) && integer < limit)
				return binary.bounds;
		}
	}
	return decimal.bounds;
}

/* Membership is lossless. In contrast, assignment to FLOAT32 may
 * round a value within the target's range. */
static bool
float32_member(float8 value)
{
	return fabs(value) <= FLT_MAX && (float8) (float4) value == value;
}

/* §4.12.6 D1-2. Select a non-null static source from a decoded
 * IV011 frame. The caller owns the numeric copy for exact sources.
 * Do not use these bounds as the target of a generated strict cast. */
GqlValueType *
gql_material_scalar_type(const GqlPropertyScalar *value, Numeric *exact)
{
	GqlTypeBounds bounds = {0};

	*exact = NULL;
	switch (value->kind)
	{
		case GQL_PROPERTY_BOOL:
			return gql_value_type(GQL_TYPED_BOOL, false);
		case GQL_PROPERTY_STRING:
		{
			GqlValueType *type = gql_value_type(GQL_TYPED_STRING, false);
			int			length = value->value.string.characters;

			/* §22.20 SR 5 f and IW021: first minimize the maximum,
			 * then the minimum. Even the empty string needs MAXL >= 1. */
			type->bounds = (GqlTypeBounds) {GQL_BOUND_LENGTH, 0, Max(1, length)};
			return type;
		}
		case GQL_PROPERTY_FLOAT:
			if (float32_member(value->value.floating))
				bounds = (GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 32};
			return gql_numeric_type(FLOAT8OID, bounds, 0, false);
		case GQL_PROPERTY_INT:
		case GQL_PROPERTY_EXACT:
			*exact = property_as_numeric(value);
			bounds = gql_exact_source_type(*exact);
			return gql_numeric_type(NUMERICOID, bounds, bounds.lower, false);
	}
	pg_unreachable();
}

/* §20.8 GR 4 j i. No integer zero before a fractional point is
 * necessary in an exact literal. A static source retains its declared
 * scale; a dynamic one uses the selected material type (GR 4 b). */
static text *
exact_character_value(Numeric number, int scale)
{
	Numeric		scaled;
	char	   *literal;
	char	   *start;
	text	   *result;

	Assert(scale >= 0);
	scaled = DatumGetNumeric(DirectFunctionCall2(numeric_round, NumericGetDatum(number),
												Int32GetDatum(Min(scale, GQL_MAX_EXACT_SCALE))));
	literal = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(scaled)));
	start = literal + (*literal == '-');
	if (start[0] == '0' && start[1] == '.')
		memmove(start, start + 1, strlen(start));
	if (scale > GQL_MAX_EXACT_SCALE)
	{
		/* Only trailing zeros can be absent from a representable
		 * exact value. Restore them before the length check. */
		int			extra = scale - GQL_MAX_EXACT_SCALE;
		int			len = strlen(literal);

		result = palloc(VARHDRSZ + len + extra);
		SET_VARSIZE(result, VARHDRSZ + len + extra);
		memcpy(VARDATA(result), literal, len);
		memset(VARDATA(result) + len, '0', extra);
	}
	else
		result = cstring_to_text(literal);
	pfree(literal);
	pfree(scaled);
	return result;
}

/* §20.8 GR 4 j iii and v. Only a character source allows
 * truncation. Keep the original tag until that decision, and report
 * 01004 only when a selected arm discards non-space characters. */
static Jsonb *
eval_character_cast(StringInfo code, const GqlBooleanInputs *inputs)
{
	int			minlen;
	int			maxlen;
	int			n;
	int			delta;
	int			scale = -1;
	Jsonb	   *input = NULL;
	JsonbValue	result = {.type = jbvString};
	bool		character = false;
	text	   *str = NULL;
	int			bytes;
	char	   *data;
	bool		framed = inputs->nconstants[1] == 1;

	code->cursor++;
	minlen = pq_getmsgint(code, 4);
	maxlen = pq_getmsgint(code, 4);
	if (!framed && code->cursor < code->len)
	{
		scale = pq_getmsgint(code, 4);
		if (scale < 0 || scale > GQL_MAX_STRING_CHARS)
			invalid_boolean_program();
	}
	pq_getmsgend(code);
	if (inputs->nconstants[0] != (framed ? 0 : 1) || inputs->nconstants[1] > 1 ||
		inputs->count || inputs->capture_count || minlen < 0 || maxlen < 1 ||
		minlen > maxlen || maxlen > GQL_MAX_STRING_CHARS)
		invalid_boolean_program();
	if (inputs->constant_nulls[framed][0])
		return NULL;
	if (framed)
	{
		GqlPropertyScalar scalar;
		GqlValueType *source;
		Numeric		number;

		gql_decode_property_scalar(DatumGetByteaPP(inputs->constants[1][0]), &scalar);
		source = gql_material_scalar_type(&scalar, &number);
		character = source->family == GQL_TYPED_STRING;
		if (source->family == GQL_TYPED_DEC)
		{
			str = exact_character_value(number, (int) source->scale);
			pfree(number);
		}
		else
			input = property_scalar_to_jsonb(&scalar);
		pfree(source);
	}
	else
		input = DatumGetJsonbP(inputs->constants[0][0]);
	if (input)
	{
		JsonbValue	value;

		if (!JsonbExtractScalar(&input->root, &value))
			invalid_boolean_program();
		if (!framed)
			character = value.type == jbvString;
		if (value.type == jbvNumeric && scale >= 0)
			str = exact_character_value(value.val.numeric, scale);
		else
		{
			bool		isnull;
			Datum		converted = gql_cast_property(input, TEXTOID, &isnull, true);

			if (isnull)
				return NULL;
			str = DatumGetTextPP(converted);
		}
	}
	bytes = VARSIZE_ANY_EXHDR(str);
	data = VARDATA_ANY(str);
	n = pg_mbstrlen_with_len(data, bytes);
	delta = character_adjustment(n, minlen, maxlen);
	if (delta > 0)
	{
		char	   *padded = palloc(bytes + delta);

		memcpy(padded, data, bytes);
		memset(padded + bytes, ' ', delta);
		data = padded;
		bytes += delta;
	}
	else if (delta < 0)
	{
		int			clip = pg_mbcharcliplen(data, bytes, maxlen);

		if (!character)
			ereport(ERROR,
					(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
					 errmsg("GQL cast result exceeds the target length"),
					 gql_status_detail(ERRCODE_STRING_DATA_RIGHT_TRUNCATION)));
		if (!character_suffix_fits(data + clip, bytes - clip, true))
		{
			int			status = ERRCODE_WARNING_STRING_DATA_RIGHT_TRUNCATION;
			bool		recorded = gql_record_request_warning(status);

			ereport(WARNING,
					(errcode(status),
					 errmsg("GQL character string truncated by CAST"),
					 recorded ? gql_status_detail(status) : 0));
		}
		bytes = clip;
	}
	result.val.string.val = data;
	result.val.string.len = bytes;
	return JsonbValueToJsonb(&result);
}

/*
 * §§20.8 GR 4 r and 20.25. A standalone unit program accepts one raw
 * bytea and, for slicing, a numeric count. Return hex without a bytea
 * output prefix, as used by byte literals and TRIM. Only the volatile
 * evaluator may report a warning for the selected arm of a conditional.
 */
static Jsonb *
eval_byte_operation(StringInfo code, const GqlBooleanInputs *inputs)
{
	int			kind;
	bool		request;
	int			minlen = 0;
	int			maxlen = 0;
	JsonbValue	length;
	JsonbValue	result;
	bytea	   *input;
	int			size;
	GqlByteWindow window;
	int			count;
	char	   *hex;

	code->cursor++;
	kind = pq_getmsgbyte(code);
	request = pq_getmsgbyte(code) != 0;
	if (inputs->nconstants[1] != 1 || inputs->count || inputs->capture_count)
		invalid_boolean_program();
	if (kind == GQL_SCALAR_CAST)
	{
		minlen = pq_getmsgint(code, 4);
		maxlen = pq_getmsgint(code, 4);
		if (inputs->nconstants[0] != 0 || minlen < 0 || maxlen < 1 || minlen > maxlen)
			invalid_boolean_program();
	}
	else if ((kind != GQL_SCALAR_LEFT && kind != GQL_SCALAR_RIGHT) || inputs->nconstants[0] != 1)
		invalid_boolean_program();
	pq_getmsgend(code);
	if (inputs->constant_nulls[1][0] ||
		(kind != GQL_SCALAR_CAST && inputs->constant_nulls[0][0]))
		return NULL;
	input = DatumGetByteaPP(inputs->constants[1][0]);
	size = VARSIZE_ANY_EXHDR(input);
	if (kind == GQL_SCALAR_CAST)
	{
		count = gql_byte_cast_count(size, minlen, maxlen);
		if (count < size)
		{
			int			status = ERRCODE_WARNING_STRING_DATA_RIGHT_TRUNCATION;
			bool		recorded = request && gql_record_request_warning(status);

			ereport(WARNING,
					(errcode(status),
					 errmsg("GQL byte string truncated by CAST"),
					 recorded ? gql_status_detail(status) : 0));
		}
	}
	else
	{
		Jsonb	   *n = DatumGetJsonbP(inputs->constants[0][0]);

		if (!JsonbExtractScalar(&n->root, &length) || length.type != jbvNumeric)
			invalid_boolean_program();
		count = string_slice_count(length.val.numeric, size, request);
	}
	if (count > JENTRY_OFFLENMASK / 2)
		ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("GQL byte string exceeds the intermediate size limit")));
	window = gql_byte_window(size, count, kind == GQL_SCALAR_RIGHT);
	hex = palloc(window.hex_length + 1);
	if (window.bytes)
		(void) hex_encode(VARDATA_ANY(input) + window.start, window.bytes, hex);
	if (count > window.bytes)
		memset(hex + 2 * window.bytes, '0', window.hex_length - 2 * window.bytes);
	result.type = jbvString;
	result.val.string.len = window.hex_length;
	result.val.string.val = hex;
	return JsonbValueToJsonb(&result);
}

static __attribute__((unused)) Datum
eval_property_program(FunctionCallInfo fcinfo, GqlPropertyProgramResult output) // lgtm[cpp/unused-static-function]
{
	/*
	 * Execute a compiled GQL boolean or scalar property bytecode program
	 * against the input tuple, constant arrays, and optional CASE selector,
	 * releasing all temporary frames and SPI resources before returning.
	 */
	bytea	   *bytes;
	HeapTupleHeader header;
	ArrayType  *json;
	ArrayType  *framed;
	StringInfoData code;
	GqlBooleanInputs inputs = {0};
	uint32		chunked_count = 0;
	List	   *input_copies;
	GqlBooleanValue case_operand = {.kind = GQL_BOOL_INPUT_PROPERTY};
	GqlBooleanPropertyValue case_frame = {0};
	bytea	   *operand_bytes = NULL;
	GqlBooleanTruth result = GQL_BOOL_UNKNOWN;
	bytea	   *frame = NULL;
	Datum		identity = (Datum) 0;
	Jsonb	   *matched_json = NULL;
	bool		matched = false;
	bool		have_approximate = false;
	float8		approximate = 0;
	bool		prefix = output == GQL_PROGRAM_PREFIX || output == GQL_PROGRAM_UNIT_PREFIX;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1) || PG_ARGISNULL(2) || PG_ARGISNULL(3))
		PG_RETURN_NULL();
	bytes = PG_GETARG_BYTEA_PP(0);
	header = PG_GETARG_HEAPTUPLEHEADER(1);
	json = PG_GETARG_ARRAYTYPE_P(2);
	framed = PG_GETARG_ARRAYTYPE_P(3);
	code = (StringInfoData) {.data = VARDATA_ANY(bytes), .len = VARSIZE_ANY_EXHDR(bytes)};
	inputs.unit_sets = output == GQL_PROGRAM_UNIT_SCALAR || output == GQL_PROGRAM_UNIT_PREFIX ||
		output == GQL_PROGRAM_UNIT_IDENTITY || output == GQL_PROGRAM_UNIT_JSON;
	if (code.len != 0 && (unsigned char) code.data[0] == GQL_BOOL_PROGRAM_CHUNKS)
	{
		code.cursor++;
		chunked_count = pq_getmsgint(&code, 4);
		if (chunked_count <= MaxTupleAttributeNumber)
			invalid_boolean_program();
	}
	if (inputs.unit_sets && code.cursor < code.len &&
		(unsigned char) code.data[code.cursor] == GQL_BOOL_PROGRAM_DISPATCH)
	{
		code.cursor++;
		inputs.dispatch = gql_active_scalar_dispatch(pq_getmsgbytes(&code, GQL_DISPATCH_TOKEN_SIZE));
		inputs.matched_graphs = inputs.dispatch->matched_property_graphs;
	}
	input_copies = read_property_program_inputs(header, &inputs, chunked_count);
	if (PG_NARGS() == 5)
	{
		inputs.case_operand = &case_operand;
		if (!PG_ARGISNULL(4))
		{
			GqlElementReference reference;

			operand_bytes = PG_GETARG_BYTEA_PP(4);
			if (gql_element_reference_view(operand_bytes, &reference))
			{
				case_operand.kind = GQL_BOOL_INPUT_ELEMENT_REFERENCE;
				case_operand.value = PointerGetDatum(operand_bytes);
			}
			else
			{
				case_frame.bytes = VARDATA_ANY(operand_bytes);
				case_frame.size = VARSIZE_ANY_EXHDR(operand_bytes);
				case_operand.value = PointerGetDatum(&case_frame);
			}
		}
	}

	deconstruct_array(json, JSONBOID, -1, false, TYPALIGN_INT,
					  &inputs.constants[0], &inputs.constant_nulls[0], &inputs.nconstants[0]);
	deconstruct_array(framed, BYTEAOID, -1, false, TYPALIGN_INT,
					  &inputs.constants[1], &inputs.constant_nulls[1], &inputs.nconstants[1]);
	if (output == GQL_PROGRAM_UNIT_JSON && PG_NARGS() == 4 && code.cursor == 0 &&
		code.len > 0 && (unsigned char) code.data[0] == GQL_BOOL_PROGRAM_BYTES)
		matched_json = eval_byte_operation(&code, &inputs);
	else if (output == GQL_PROGRAM_UNIT_JSON && PG_NARGS() == 4 && code.cursor == 0 &&
			 code.len > 0 && (unsigned char) code.data[0] == GQL_BOOL_PROGRAM_CHARACTER_CAST)
		matched_json = eval_character_cast(&code, &inputs);
	else if (output == GQL_PROGRAM_UNIT_JSON && PG_NARGS() == 4 && code.cursor == 0 &&
			 code.len > 0 && (unsigned char) code.data[0] == GQL_BOOL_PROGRAM_ELEMENTS)
	{
		JsonbValue	value = {.type = jbvBool};

		code.cursor++;
		value.val.boolean = eval_element_relation(&code, &inputs, false);
		matched_json = JsonbValueToJsonb(&value);
	}
	else if (output != GQL_PROGRAM_BOOLEAN)
	{
		GqlBooleanValue value;
		GqlPropertyScalar selected;

		if (prefix)
		{
			GqlBooleanOperand kind = pq_getmsgbyte(&code);

			if (kind == GQL_BOOL_INPUT_SIMPLE_CASE)
				value = eval_boolean_simple_case(&code, &inputs, &matched);
			else if (kind == GQL_BOOL_INPUT_INDEXED_CASE)
				value = eval_indexed_case(&code, &inputs, &matched);
			else if (kind == GQL_BOOL_INPUT_CASE || kind == GQL_BOOL_INPUT_COALESCE)
				value = eval_boolean_conditional(&code, &inputs, kind == GQL_BOOL_INPUT_CASE, &matched);
			else
			{
				invalid_boolean_program();
				pg_unreachable();
			}
		}
		else if ((output == GQL_PROGRAM_UNIT_JSON || output == GQL_PROGRAM_UNIT_IDENTITY) &&
				 PG_NARGS() == 5)
		{
			if (pq_getmsgbyte(&code) != GQL_BOOL_INPUT_INDEXED_CASE)
				invalid_boolean_program();
			value = eval_indexed_case(&code, &inputs, &matched);
		}
		else if (output == GQL_PROGRAM_DEFERRED_EXACT || output == GQL_PROGRAM_DEFERRED_FLOAT)
		{
			if (pq_getmsgbyte(&code) != GQL_BOOL_INPUT_LAZY_ADDITIONS)
				invalid_boolean_program();
			/* A grouped right primary can itself contain arithmetic.
			 * Enable private results before the reverse NULL scan. */
			inputs.wide_deferred = true;
			value = eval_captured_arithmetic(&code, &inputs, false, true, NULL, 0);
		}
		else
			value = read_boolean_operand(&code, &inputs);
		if (output == GQL_PROGRAM_DEFERRED_EXACT)
		{
			if (value.value)
			{
				if (!value.wide_exact)
					invalid_boolean_program();
				frame = DatumGetByteaPCopy(value.value);
			}
		}
		else if (output == GQL_PROGRAM_DEFERRED_FLOAT)
		{
			if (read_boolean_frame(&inputs, value, &selected))
			{
				if (selected.kind != GQL_PROPERTY_FLOAT)
					invalid_boolean_program();
				approximate = selected.value.floating;
				have_approximate = true;
			}
		}
		else if (output == GQL_PROGRAM_UNIT_IDENTITY)
		{
			if (value.value != (Datum) 0 && value.kind != GQL_BOOL_INPUT_IDENTITY)
				invalid_boolean_program();
			identity = value.value;
		}
		else if (output == GQL_PROGRAM_UNIT_JSON)
		{
			value = eval_program_json_result(&inputs, value);
			if (value.value != (Datum) 0)
				matched_json = DatumGetJsonbPCopy(value.value);
		}
		else if (value.kind == GQL_BOOL_INPUT_ELEMENT_REFERENCE)
		{
			if (value.value != (Datum) 0)
				frame = DatumGetByteaPCopy(value.value);
		}
		else if (read_boolean_frame(&inputs, value, &selected))
			frame = gql_pack_property_scalar(&selected);
		free_boolean_value(value);
	}
	else
		result = eval_boolean_program(&code, &inputs);
	pq_getmsgend(&code);

	if (inputs.spi_connected && SPI_finish() != SPI_OK_FINISH)
		elog(ERROR, "could not close SPI for GQL scalar evaluation");
	if (inputs.matched_plans != NULL)
		pfree(inputs.matched_plans);
	for (int i = 0; i < lengthof(inputs.strings); i++)
	{
		Assert(inputs.strings[i].references == 0);
		if (inputs.strings[i].result.bytes != NULL)
			pfree(inputs.strings[i].result.bytes);
		if (inputs.strings[i].left_copy != NULL)
			pfree(inputs.strings[i].left_copy);
		if (inputs.strings[i].right_copy != NULL)
			pfree(inputs.strings[i].right_copy);
	}
	if (inputs.string_scratch != NULL)
		MemoryContextDelete(inputs.string_scratch);
	if (inputs.properties != NULL)
		hash_destroy(inputs.properties);
	for (int i = 0; i < inputs.count; i++)
	{
		if (inputs.maps[i] != NULL && (Pointer) inputs.maps[i] != DatumGetPointer(inputs.values[i]))
			pfree(inputs.maps[i]);
		if (inputs.json_maps != NULL && inputs.json_maps[i] != NULL &&
			(Pointer) inputs.json_maps[i] != DatumGetPointer(inputs.values[i]))
			pfree(inputs.json_maps[i]);
	}
	pfree(inputs.maps);
	if (inputs.json_maps != NULL)
		pfree(inputs.json_maps);
	if (inputs.json_map_slots != NULL)
		pfree(inputs.json_map_slots);
	pfree(inputs.nulls);
	pfree(inputs.values);
	if (inputs.identities != NULL)
		pfree(inputs.identities);
	if (inputs.reference_captures != NULL)
		pfree(inputs.reference_captures);
	if (inputs.probe_captures != NULL)
	{
		for (int i = 0; i < inputs.capture_count; i++)
			if (inputs.probe_captures[i].copy != NULL)
				pfree(inputs.probe_captures[i].copy);
		pfree(inputs.probe_captures);
	}
	for (int i = 0; i < lengthof(inputs.constants); i++)
	{
		if (inputs.frames[i] != NULL)
		{
			for (int k = 0; k < inputs.nconstants[i]; k++)
				if (inputs.frames[i][k].bytes != NULL &&
					(Pointer) inputs.frames[i][k].bytes != DatumGetPointer(inputs.constants[i][k]))
					pfree(inputs.frames[i][k].bytes);
			pfree(inputs.frames[i]);
		}
		pfree(inputs.constants[i]);
		pfree(inputs.constant_nulls[i]);
	}
	PG_FREE_IF_COPY(framed, 3);
	PG_FREE_IF_COPY(json, 2);
	list_free_deep(input_copies);
	PG_FREE_IF_COPY(header, 1);
	PG_FREE_IF_COPY(bytes, 0);
	if (operand_bytes != NULL)
		PG_FREE_IF_COPY(operand_bytes, 4);
	if (prefix)
	{
		Datum		element = PointerGetDatum(frame);
		bool		isnull = frame == NULL;
		int			one = 1;
		ArrayType  *array;

		if (!matched)
			PG_RETURN_NULL();
		/* No selection is SQL NULL; selecting a NULL arm gives ARRAY[NULL]. */
		array = construct_md_array(&element, &isnull, 1, &one, &one,
								   gql_type_oid("property_scalar"), -1, false, TYPALIGN_INT);
		if (frame != NULL)
			pfree(frame);
		PG_RETURN_ARRAYTYPE_P(array);
	}
	if (have_approximate)
		PG_RETURN_FLOAT8(approximate);
	if (frame != NULL)
		PG_RETURN_BYTEA_P(frame);
	if (identity != (Datum) 0)
		PG_RETURN_DATUM(identity);
	if (matched_json != NULL)
		PG_RETURN_JSONB_P(matched_json);
	if (result == GQL_BOOL_UNKNOWN)
		PG_RETURN_NULL();
	PG_RETURN_BOOL(result == GQL_BOOL_TRUE);
}

Datum
pg_gql_deferred_exact(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_DEFERRED_EXACT);
}

Datum
pg_gql_deferred_float(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_DEFERRED_FLOAT);
}

Datum
pg_gql_eval_boolean_properties(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_BOOLEAN);
}

/* Use the same instruction reader, term guards and borrowed roster
 * entries as ordinary replay. Never expose a private coefficient as
 * a property_scalar, even temporarily. */
static Datum
eval_wide_replay(FunctionCallInfo fcinfo, bool floating)
{
	bytea	   *bytes = PG_GETARG_BYTEA_PP(0);
	StringInfoData code = {.data = VARDATA_ANY(bytes), .len = VARSIZE_ANY_EXHDR(bytes)};
	GqlBooleanInputs inputs = {.wide_replay = true};
	GqlBooleanValue value;
	GqlBooleanOperand kind = pq_getmsgbyte(&code);
	bool		product = kind == GQL_BOOL_INPUT_PRODUCT;

	if (product)
	{
		if (pq_getmsgint(&code, 4) != GQL_BOOL_TERM_CAPTURED)
			invalid_boolean_program();
	}
	else if (kind != GQL_BOOL_INPUT_CAPTURED_ADDITIONS && kind != GQL_BOOL_INPUT_INTEGER_ADDITIONS &&
			 kind != GQL_BOOL_INPUT_LAZY_ADDITIONS)
		invalid_boolean_program();
	for (int i = 0; i < 2; i++)
	{
		ArrayType  *slots = PG_GETARG_ARRAYTYPE_P(i + 1);

		if (ARR_NDIM(slots) != 1 || ARR_DIMS(slots)[0] > GQL_MAX_CAPTURED_PRIMARIES + 1)
			invalid_boolean_program();
		deconstruct_array(slots, BYTEAOID, -1, false, TYPALIGN_INT,
						  &inputs.constants[i], &inputs.constant_nulls[i], &inputs.nconstants[i]);
	}
	if (inputs.nconstants[0] != inputs.nconstants[1])
		invalid_boolean_program();
	if (kind == GQL_BOOL_INPUT_INTEGER_ADDITIONS)
		value = eval_integer_additions(&code, &inputs);
	else
		value = eval_captured_arithmetic(&code, &inputs, product, kind == GQL_BOOL_INPUT_LAZY_ADDITIONS, NULL, 0);
	pq_getmsgend(&code);
	if (!value.value)
		PG_RETURN_NULL();
	if (floating)
	{
		GqlPropertyScalar scalar;
		float8		result;

		if (!read_boolean_frame(&inputs, value, &scalar) || scalar.kind != GQL_PROPERTY_FLOAT)
			invalid_boolean_program();
		result = scalar.value.floating;
		free_boolean_value(value);
		PG_RETURN_FLOAT8(result);
	}
	if (!value.wide_exact || !value.temporary)
		invalid_boolean_program();
	PG_RETURN_DATUM(value.value);
}

Datum
pg_gql_wide_exact_replay(PG_FUNCTION_ARGS)
{
	return eval_wide_replay(fcinfo, false);
}

Datum
pg_gql_wide_float_replay(PG_FUNCTION_ARGS)
{
	return eval_wide_replay(fcinfo, true);
}

Datum
pg_gql_eval_scalar_properties(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_SCALAR);
}

Datum
pg_gql_eval_unit_scalar_properties(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_UNIT_SCALAR);
}

Datum
pg_gql_eval_unit_identity(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_UNIT_IDENTITY);
}

Datum
pg_gql_eval_unit_jsonb(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_UNIT_JSON);
}

Datum
pg_gql_eval_scalar_prefix(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_PREFIX);
}

Datum
pg_gql_eval_unit_scalar_prefix(PG_FUNCTION_ARGS)
{
	return eval_property_program(fcinfo, GQL_PROGRAM_UNIT_PREFIX);
}

Datum
pg_gql_property_scalar_numeric(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar scalar;
	Numeric		result;

	gql_decode_property_scalar(frame, &scalar);
	require_numeric_operand(property_is_numeric(&scalar), request_diagnostics(fcinfo, 1));
	result = property_as_numeric(&scalar);
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_NUMERIC(result);
}

/* §20.8 GR 4 g) and h). Parse character data only on explicit integer
 * conversion paths. Implicit numeric operands still require a numeric tag. */
static Datum
numeric_cast_value(FunctionCallInfo fcinfo, bool signed_literal)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar scalar;
	Numeric		number;

	gql_decode_property_scalar(frame, &scalar);
	if (scalar.kind == GQL_PROPERTY_STRING)
	{
		GqlValue	literal = gql_cast_numeric_literal(scalar.value.string.bytes,
													scalar.value.string.length, signed_literal);
		Numeric		rounded;

		if (literal.approximate)
			number = gql_exact_float_numeric(literal.float_value);
		else
		{
			JsonbValue	numeric;

			if (!JsonbExtractScalar(&literal.literal->root, &numeric) || numeric.type != jbvNumeric)
				elog(ERROR, "invalid GQL numeric literal datum");
			number = DatumGetNumericCopy(NumericGetDatum(numeric.val.numeric));
			pfree(literal.literal);
		}
		/* String casts permit rounding. Preserve the numeric tag's
		 * value for consumers that require an integral operand. */
		rounded = DatumGetNumeric(DirectFunctionCall2(numeric_round, NumericGetDatum(number), Int32GetDatum(0)));
		pfree(number);
		number = rounded;
	}
	else
	{
		require_numeric_operand(property_is_numeric(&scalar), true);
		number = property_as_numeric(&scalar);
	}
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_NUMERIC(number);
}

Datum
pg_gql_numeric_cast_value(PG_FUNCTION_ARGS)
{
	return numeric_cast_value(fcinfo, true);
}

Datum
pg_gql_unsigned_numeric_cast_value(PG_FUNCTION_ARGS)
{
	return numeric_cast_value(fcinfo, false);
}

Datum
pg_gql_property_scalar_float(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar scalar;
	float8		result;

	gql_decode_property_scalar(frame, &scalar);
	require_numeric_operand(property_is_numeric(&scalar), request_diagnostics(fcinfo, 1));
	result = property_as_float(&scalar, request_diagnostics(fcinfo, 1));
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_FLOAT8(result);
}

/* Choose the first lossless supported candidate for this value. Keep
 * these descriptors immutable on the hot per-property execution path. */
static Oid
exact_numeric_candidate(Numeric number, int64 *integer)
{
	static const struct
	{
		Oid			carrier;
		int64		minimum;
		int64		maximum;
		GqlValueType type;
	} candidates[] = {
		{INT8OID, PG_INT64_MIN, PG_INT64_MAX,
			{.family = GQL_TYPED_DEC, .bounds = {GQL_BOUND_SIGNED, 0, 64}, .max_items = -1}},
		{INT4OID, PG_INT32_MIN, PG_INT32_MAX,
			{.family = GQL_TYPED_DEC, .bounds = {GQL_BOUND_SIGNED, 0, 32}, .max_items = -1}}
	};
	bool		overflow = false;
	int			best = -1;

	if (DatumGetInt32(DirectFunctionCall1(numeric_min_scale, NumericGetDatum(number))) != 0)
		return NUMERICOID;
	*integer = numeric_int8_opt_error(number, &overflow);
	if (overflow)
		return NUMERICOID;
	for (int i = 0; i < lengthof(candidates); i++)
	{
		if (*integer < candidates[i].minimum || *integer > candidates[i].maximum)
			continue;
		if (best < 0 || gql_type_precedence(&candidates[i].type, &candidates[best].type) < 0)
			best = i;
	}
	return best < 0 ? NUMERICOID : candidates[best].carrier;
}

static bytea *
apply_property_sign(GqlPropertyScalar scalar, bool negative, bool cure, bool request)
{
	if (scalar.kind == GQL_PROPERTY_EXACT)
	{
		Numeric		number;
		bytea	   *result = NULL;
		int64		integer;
		Oid			candidate;

		if (!negative && !cure)
			return NULL;
		number = gql_exact_scalar_numeric(&scalar);
		candidate = cure ? exact_numeric_candidate(number, &integer) : NUMERICOID;
		if (candidate != NUMERICOID)
		{
			if (candidate == INT4OID)
			{
				scalar.kind = GQL_PROPERTY_INT;
				scalar.value.integer = negative ? negate_integer((int32) integer, request) : (int32) integer;
				result = gql_pack_property_scalar(&scalar);
			}
			else
			{
				Numeric		wide;

				if (negative && integer == PG_INT64_MIN)
					report_request_negation_overflow(INT8OID);
				wide = int64_to_numeric(negative ? -integer : integer);
				result = gql_pack_exact_scalar(wide);
				pfree(wide);
			}
		}
		if (result == NULL && negative)
		{
			Numeric		negated = DatumGetNumeric(DirectFunctionCall1(numeric_uminus, NumericGetDatum(number)));

			result = gql_pack_exact_scalar(negated);
			pfree(negated);
		}
		pfree(number);
		return result;
	}
	if (!negative)
		return NULL;
	if (scalar.kind == GQL_PROPERTY_INT)
		scalar.value.integer = negate_integer(scalar.value.integer, request);
	else
		scalar.value.floating = -scalar.value.floating;
	return gql_pack_property_scalar(&scalar);
}

Datum
pg_gql_property_scalar_sign(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	bool		request = request_diagnostics(fcinfo, 2);
	GqlPropertyScalar scalar;
	bytea	   *result;

	gql_decode_property_scalar(frame, &scalar);
	require_numeric_operand(property_is_numeric(&scalar), request);
	result = apply_property_sign(scalar, PG_GETARG_BOOL(1), request, request);
	if (result == NULL)
		PG_RETURN_BYTEA_P(frame);
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_BYTEA_P(result);
}

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static void
report_math_domain_error(int sqlstate, const char *msg, bool request)
{
	ereport(ERROR,
			(errcode(sqlstate),
			 errmsg_internal("%s", msg),
			 request ? gql_status_detail(sqlstate) : 0));
}

Datum
pg_gql_float_unary_fn(PG_FUNCTION_ARGS)
{
	/*
	 * Evaluate a unary ISO GQL numeric or trigonometric function over a
	 * binary64 operand, enforcing finite domain bounds and SQLSTATE error
	 * reporting.
	 */
	float8		x = PG_GETARG_FLOAT8(0);
	int32		fn = PG_GETARG_INT32(1);
	bool		request = request_diagnostics(fcinfo, 2);
	float8		result = 0.0;

	if (!isfinite(x))
		report_math_domain_error(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE,
								 "GQL numeric function requires a finite operand", request);
	switch ((GqlNumericFunc) fn)
	{
		case GQL_NUM_FUNC_ABS:
			result = fabs(x);
			break;
		case GQL_NUM_FUNC_FLOOR:
			result = floor(x);
			break;
		case GQL_NUM_FUNC_CEIL:
			result = ceil(x);
			break;
		case GQL_NUM_FUNC_SQRT:
			if (x < 0.0)
				report_math_domain_error(ERRCODE_INVALID_ARGUMENT_FOR_POWER_FUNCTION,
										 "cannot take square root of a negative number", request);
			result = sqrt(x);
			break;
		case GQL_NUM_FUNC_SIN:
			result = sin(x);
			break;
		case GQL_NUM_FUNC_COS:
			result = cos(x);
			break;
		case GQL_NUM_FUNC_TAN:
			result = tan(x);
			break;
		case GQL_NUM_FUNC_COT:
		{
			float8		s = sin(x);

			if (s == 0.0)
				report_math_domain_error(ERRCODE_DIVISION_BY_ZERO,
										 "division by zero", request);
			result = cos(x) / s;
			break;
		}
		case GQL_NUM_FUNC_SINH:
			result = sinh(x);
			break;
		case GQL_NUM_FUNC_COSH:
			result = cosh(x);
			break;
		case GQL_NUM_FUNC_TANH:
			result = tanh(x);
			break;
		case GQL_NUM_FUNC_ASIN:
			if (x < -1.0 || x > 1.0)
				report_math_domain_error(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE,
										 "input is out of range", request);
			result = asin(x);
			break;
		case GQL_NUM_FUNC_ACOS:
			if (x < -1.0 || x > 1.0)
				report_math_domain_error(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE,
										 "input is out of range", request);
			result = acos(x);
			break;
		case GQL_NUM_FUNC_ATAN:
			result = atan(x);
			break;
		case GQL_NUM_FUNC_DEGREES:
			result = x * (180.0 / M_PI);
			break;
		case GQL_NUM_FUNC_RADIANS:
			result = x * (M_PI / 180.0);
			break;
		case GQL_NUM_FUNC_LN:
			if (x <= 0.0)
				report_math_domain_error(ERRCODE_INVALID_ARGUMENT_FOR_LOG,
										 "cannot take logarithm of zero or a negative number", request);
			result = log(x);
			break;
		case GQL_NUM_FUNC_LOG10:
			if (x <= 0.0)
				report_math_domain_error(ERRCODE_INVALID_ARGUMENT_FOR_LOG,
										 "cannot take logarithm of zero or a negative number", request);
			result = log10(x);
			break;
		case GQL_NUM_FUNC_EXP:
			result = exp(x);
			if (result == 0.0 && x < 0.0)
				report_float_range_error(false, request);
			break;
		default:
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("invalid GQL unary numeric function")));
	}
	if (!isfinite(result))
		report_float_range_error(true, request);
	if (result == 0.0)
		result = 0.0;
	PG_RETURN_FLOAT8(result);
}

Datum
pg_gql_float_binary_fn(PG_FUNCTION_ARGS)
{
	float8		x = PG_GETARG_FLOAT8(0);
	float8		y = PG_GETARG_FLOAT8(1);
	int32		fn = PG_GETARG_INT32(2);
	bool		request = request_diagnostics(fcinfo, 3);
	float8		result = 0.0;

	if (!isfinite(x) || !isfinite(y))
		report_math_domain_error(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE,
								 "GQL numeric function requires finite operands", request);
	switch ((GqlNumericFunc) fn)
	{
		case GQL_NUM_FUNC_LOG:
			if (x <= 0.0 || x == 1.0 || y <= 0.0)
				report_math_domain_error(ERRCODE_INVALID_ARGUMENT_FOR_LOG,
										 "invalid argument for logarithm", request);
			result = log(y) / log(x);
			break;
		case GQL_NUM_FUNC_POWER:
			if (x == 0.0 && y == 0.0)
				result = 1.0;
			else if (x == 0.0 && y < 0.0)
				report_math_domain_error(ERRCODE_INVALID_ARGUMENT_FOR_POWER_FUNCTION,
										 "zero raised to a negative power is undefined", request);
			else if (x < 0.0 && floor(y) < y)
				report_math_domain_error(ERRCODE_INVALID_ARGUMENT_FOR_POWER_FUNCTION,
										 "a negative number raised to a non-integer power yields a complex result",
										 request);
			else
			{
				result = pow(x, y);
				if (result == 0.0 && x != 0.0)
					report_float_range_error(false, request);
			}
			break;
		default:
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("invalid GQL binary numeric function")));
	}
	if (!isfinite(result))
		report_float_range_error(true, request);
	if (result == 0.0)
		result = 0.0;
	PG_RETURN_FLOAT8(result);
}

static void
report_mod_scale_error(bool request)
{
	int			sqlstate = request ? ERRCODE_SYNTAX_ERROR : ERRCODE_INVALID_PARAMETER_VALUE;

	ereport(ERROR,
			(errcode(sqlstate),
			 errmsg("GQL MOD function requires exact numeric operands with scale 0"),
			 request ? gql_status_detail(sqlstate) : 0));
}

Datum
pg_gql_property_scalar_exact_int(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	bool		request = request_diagnostics(fcinfo, 1);
	GqlPropertyScalar scalar;
	Numeric		result;

	gql_decode_property_scalar(frame, &scalar);
	require_numeric_operand(property_is_numeric(&scalar), request);
	if (scalar.kind == GQL_PROPERTY_FLOAT)
		report_mod_scale_error(request);
	if (scalar.kind == GQL_PROPERTY_INT)
	{
		result = int64_to_numeric(scalar.value.integer);
		PG_FREE_IF_COPY(frame, 0);
		PG_RETURN_NUMERIC(result);
	}
	result = gql_exact_scalar_numeric(&scalar);
	PG_FREE_IF_COPY(frame, 0);
	if (DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(result))) != 0)
		report_mod_scale_error(request);
	PG_RETURN_NUMERIC(result);
}

Datum
pg_gql_numeric_mod(PG_FUNCTION_ARGS)
{
	Numeric		left = PG_GETARG_NUMERIC(0);
	Numeric		right = PG_GETARG_NUMERIC(1);
	bool		request = request_diagnostics(fcinfo, 2);
	Numeric		zero;
	Datum		rem;
	Datum		result;

	require_finite_exact_operands(left, right, request);
	if (DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(left))) != 0 ||
		DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(right))) != 0)
		report_mod_scale_error(request);
	zero = int64_to_numeric(0);
	if (DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(right), NumericGetDatum(zero))))
	{
		if (request)
			report_request_division_by_zero();
		ereport(ERROR,
				(errcode(ERRCODE_DIVISION_BY_ZERO),
				 errmsg("division by zero")));
	}
	pfree(zero);
	rem = DirectFunctionCall2(numeric_mod, NumericGetDatum(left), NumericGetDatum(right));
	result = DirectFunctionCall2(numeric_trunc, rem, Int32GetDatum(0));
	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_DATUM(result);
}

Datum
pg_gql_property_scalar_numeric_fn(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	int32		fn = PG_GETARG_INT32(1);
	bool		request = request_diagnostics(fcinfo, 2);
	GqlPropertyScalar scalar;
	bytea	   *result = NULL;

	gql_decode_property_scalar(frame, &scalar);
	require_numeric_operand(property_is_numeric(&scalar), request);
	if (fn == GQL_NUM_FUNC_ABS)
	{
		bool		negative = false;

		if (scalar.kind == GQL_PROPERTY_INT)
			negative = scalar.value.integer < 0;
		else if (scalar.kind == GQL_PROPERTY_FLOAT)
			negative = scalar.value.floating < 0.0 || signbit(scalar.value.floating);
		else
		{
			Numeric		number = gql_exact_scalar_numeric(&scalar);
			Datum		zero = NumericGetDatum(int64_to_numeric(0));

			negative = DatumGetInt32(DirectFunctionCall2(numeric_cmp,
														 NumericGetDatum(number), zero)) < 0;
			pfree(DatumGetPointer(zero));
			pfree(number);
		}
		result = apply_property_sign(scalar, negative, request, request);
		if (result == NULL)
			PG_RETURN_BYTEA_P(frame);
		PG_FREE_IF_COPY(frame, 0);
		PG_RETURN_BYTEA_P(result);
	}
	if (scalar.kind == GQL_PROPERTY_INT)
		PG_RETURN_BYTEA_P(frame);
	if (scalar.kind == GQL_PROPERTY_FLOAT)
	{
		scalar.value.floating = fn == GQL_NUM_FUNC_FLOOR ?
			floor(scalar.value.floating) : ceil(scalar.value.floating);
		if (scalar.value.floating == 0.0)
			scalar.value.floating = 0.0;
		result = gql_pack_property_scalar(&scalar);
	}
	else
	{
		Numeric		number = gql_exact_scalar_numeric(&scalar);
		Datum		rounded = DirectFunctionCall1(fn == GQL_NUM_FUNC_FLOOR ? numeric_floor : numeric_ceil,
												  NumericGetDatum(number));
		Datum		truncated = DirectFunctionCall2(numeric_trunc, rounded, Int32GetDatum(0));

		result = gql_pack_exact_scalar(DatumGetNumeric(truncated));
		if (DatumGetPointer(truncated) != DatumGetPointer(rounded))
			pfree(DatumGetPointer(truncated));
		if (DatumGetPointer(rounded) != (Pointer) number)
			pfree(DatumGetPointer(rounded));
		pfree(number);
	}
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_BYTEA_P(result);
}

static bytea *
jsonb_exact_scalar(Jsonb *input, bool request)
{
	JsonbValue	value;

	require_numeric_operand(JsonbExtractScalar(&input->root, &value) &&
							(value.type == jbvNumeric || value.type == jbvNull), request);
	return value.type == jbvNull ? NULL : gql_pack_exact_scalar(value.val.numeric);
}

Datum
pg_gql_jsonb_exact_scalar(PG_FUNCTION_ARGS)
{
	Jsonb	   *input = PG_GETARG_JSONB_P(0);
	bytea	   *result = jsonb_exact_scalar(input, request_diagnostics(fcinfo, 1));

	PG_FREE_IF_COPY(input, 0);
	if (result == NULL)
		PG_RETURN_NULL();
	PG_RETURN_BYTEA_P(result);
}

static Numeric
property_arithmetic_numeric(const GqlPropertyScalar *scalar, bool cure)
{
	Numeric		number = property_as_numeric(scalar);
	int64		integer;

	/* INTEGER and BIGINT both contribute scale zero to an exact dyadic result. */
	if (cure && scalar->kind == GQL_PROPERTY_EXACT &&
		DatumGetInt32(DirectFunctionCall1(numeric_scale, NumericGetDatum(number))) != 0 &&
		exact_numeric_candidate(number, &integer) != NUMERICOID)
	{
		pfree(number);
		number = int64_to_numeric(integer);
	}
	return number;
}

/* A private number is either a wide exact value (validated by the wide
 * operation) or a property frame. Keep binary64 tagged until comparison. */
static GqlBooleanValue
wide_number_operand(bytea *frame, bool cure, float8 *floating)
{
	GqlBooleanValue value = {.borrowed = true, .value = PointerGetDatum(frame)};
	GqlPropertyScalar scalar;
	Numeric		number;

	if (VARSIZE_ANY_EXHDR(frame) >= 2 && memcmp(VARDATA_ANY(frame), "GW", 2) == 0)
	{
		value.wide_exact = true;
		return value;
	}
	gql_decode_property_scalar(frame, &scalar);
	if (floating)
	{
		require_numeric_operand(property_is_numeric(&scalar), true);
		if (scalar.kind == GQL_PROPERTY_FLOAT)
		{
			*floating = scalar.value.floating;
			return value;
		}
	}
	else if (!property_is_numeric(&scalar))
		ereport(ERROR,
				(errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
				 errmsg("GQL values are not comparable"),
				 gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE)));
	number = property_arithmetic_numeric(&scalar, cure);
	value = (GqlBooleanValue) {.temporary = true, .wide_exact = true,
		.value = DirectFunctionCall1(pg_gql_wide_exact_from_numeric, NumericGetDatum(number))};
	pfree(number);
	return value;
}

Datum
pg_gql_wide_number_step(PG_FUNCTION_ARGS)
{
	bytea	   *a = PG_GETARG_BYTEA_PP(0);
	bytea	   *b = PG_GETARG_BYTEA_PP(1);
	int32		op = PG_GETARG_INT32(2);
	float8		x = 0;
	float8		y = 0;
	GqlBooleanValue left;
	GqlBooleanValue right;
	GqlBooleanValue result;

	if (op != GQL_SCALAR_ADD && op != GQL_SCALAR_SUBTRACT &&
		op != GQL_SCALAR_MULTIPLY && op != GQL_SCALAR_DIVIDE)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid GQL arithmetic operator")));
	left = wide_number_operand(a, PG_GETARG_BOOL(3), &x);
	right = wide_number_operand(b, PG_GETARG_BOOL(4), &y);
	result = wide_number_step(left, right, x, y, op);
	PG_FREE_IF_COPY(b, 1);
	PG_FREE_IF_COPY(a, 0);
	PG_RETURN_DATUM(result.value);
}

extern Datum pg_gql_wide_exact_compare(PG_FUNCTION_ARGS);

Datum
pg_gql_wide_number_compare(PG_FUNCTION_ARGS)
{
	bytea	   *a;
	bytea	   *b;
	GqlBooleanValue left;
	GqlBooleanValue right;
	Datum		result;

	/* A known NULL peer must not let the planner discard the other
	 * expression, which can still raise an arithmetic exception. */
	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		PG_RETURN_NULL();
	a = PG_GETARG_BYTEA_PP(0);
	b = PG_GETARG_BYTEA_PP(1);
	left = wide_number_operand(a, false, NULL);
	right = wide_number_operand(b, false, NULL);
	result = DirectFunctionCall2(pg_gql_wide_exact_compare, left.value, right.value);
	free_boolean_value(right);
	free_boolean_value(left);
	PG_FREE_IF_COPY(b, 1);
	PG_FREE_IF_COPY(a, 0);
	PG_RETURN_DATUM(result);
}

static bytea *
property_scalar_arithmetic(const GqlPropertyScalar *a, const GqlPropertyScalar *b,
						   int32 operation, bool request, bool left_open, bool right_open)
{
	bytea	   *result;

	require_numeric_operand(property_is_numeric(a) && property_is_numeric(b), request);
	if (a->kind != GQL_PROPERTY_FLOAT && b->kind != GQL_PROPERTY_FLOAT)
	{
		Numeric		x = property_arithmetic_numeric(a, left_open);
		Numeric		y = property_arithmetic_numeric(b, right_open);
		Numeric		number = exact_arithmetic(x, y, operation, request);

		result = gql_pack_exact_scalar(number);
		pfree(number);
		pfree(x);
		pfree(y);
	}
	else
	{
		GqlPropertyScalar approximate = {.kind = GQL_PROPERTY_FLOAT};

		if (a->kind == GQL_PROPERTY_EXACT || b->kind == GQL_PROPERTY_EXACT)
		{
			bool		float_first = a->kind == GQL_PROPERTY_FLOAT;
			Numeric		exact = gql_exact_scalar_numeric(float_first ? b : a);

			approximate.value.floating = float_exact_arithmetic(
				float_first ? a->value.floating : b->value.floating, exact, operation, float_first, request);
			pfree(exact);
		}
		else
		{
			/* INTEGER operands widen to binary64 without rounding. */
			float8		x = a->kind == GQL_PROPERTY_FLOAT ? a->value.floating : a->value.integer;
			float8		y = b->kind == GQL_PROPERTY_FLOAT ? b->value.floating : b->value.integer;

			approximate.value.floating = float_arithmetic(x, y, operation, request);
		}
		result = gql_pack_property_scalar(&approximate);
	}
	return result;
}

Datum
pg_gql_property_scalar_arithmetic(PG_FUNCTION_ARGS)
{
	bytea	   *left = PG_GETARG_BYTEA_PP(0);
	bytea	   *right = PG_GETARG_BYTEA_PP(1);
	int32		operation = PG_GETARG_INT32(2);
	bool		request = request_diagnostics(fcinfo, 3);
	bool		left_open = request && PG_GETARG_BOOL(4);
	bool		right_open = request && PG_GETARG_BOOL(5);
	GqlPropertyScalar a;
	GqlPropertyScalar b;
	bytea	   *result;

	if (operation != GQL_SCALAR_ADD && operation != GQL_SCALAR_SUBTRACT &&
		operation != GQL_SCALAR_MULTIPLY && operation != GQL_SCALAR_DIVIDE)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid GQL arithmetic operator")));
	gql_decode_property_scalar(left, &a);
	gql_decode_property_scalar(right, &b);
	result = property_scalar_arithmetic(&a, &b, operation, request, left_open, right_open);
	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_BYTEA_P(result);
}

Datum
pg_gql_equal_scalars(PG_FUNCTION_ARGS)
{
	Jsonb	   *left;
	Jsonb	   *right;
	bool		isnull;
	int			comparison;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		PG_RETURN_NULL();
	left = PG_GETARG_JSONB_P(0);
	right = PG_GETARG_JSONB_P(1);
	comparison = compare_jsonb_scalars(left, right, true, request_diagnostics(fcinfo, 2), &isnull);
	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	if (isnull)
		PG_RETURN_NULL();
	PG_RETURN_BOOL(comparison == 0);
}

Datum
pg_gql_compare_ordered_scalars(PG_FUNCTION_ARGS)
{
	Jsonb	   *left;
	Jsonb	   *right;
	bool		isnull;
	int			comparison;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		PG_RETURN_NULL();
	left = PG_GETARG_JSONB_P(0);
	right = PG_GETARG_JSONB_P(1);
	comparison = compare_jsonb_scalars(left, right, false, request_diagnostics(fcinfo, 2), &isnull);
	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	if (isnull)
		PG_RETURN_NULL();
	PG_RETURN_INT32(comparison);
}

static Datum
sort_scalars(FunctionCallInfo fcinfo, bool request)
{
	Jsonb	   *left = PG_GETARG_JSONB_P(0);
	Jsonb	   *right = PG_GETARG_JSONB_P(1);
	bool		isnull;
	int			comparison = compare_jsonb_scalars(left, right, true, request, &isnull);

	/* A request checks comparability above, including nested members.
	 * For containers that check returns an equality flag, not a signed
	 * order. Use the JSONB btree comparator for unequal containers and
	 * for Unknown (including embedded nulls). */
	if (isnull || (request && comparison != 0 && !JB_ROOT_IS_SCALAR(left)))
		comparison = compareJsonbContainers(&left->root, &right->root);
	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_INT32(comparison);
}

Datum
pg_gql_sort_scalars(PG_FUNCTION_ARGS)
{
	return sort_scalars(fcinfo, false);
}

Datum
pg_gql_request_sort_scalars(PG_FUNCTION_ARGS)
{
	return sort_scalars(fcinfo, true);
}

Datum
pg_gql_distinct_scalar_domain_trans(PG_FUNCTION_ARGS)
{
	GqlDistinctScalarDomain previous = PG_GETARG_INT32(0);
	GqlDistinctScalarDomain current;

	if (get_fn_expr_argtype(fcinfo->flinfo, 1) == JSONBOID)
	{
		Jsonb	   *input = PG_GETARG_JSONB_P(1);
		JsonbValue	scalar;

		if (!JsonbExtractScalar(&input->root, &scalar))
			current = GQL_DISTINCT_CONTAINER;
		else
			switch (scalar.type)
			{
				case jbvNull:
					current = GQL_DISTINCT_NO_VALUE;
					break;
				case jbvNumeric:
					current = GQL_DISTINCT_NUMBER;
					break;
				case jbvString:
					current = GQL_DISTINCT_STRING;
					break;
				case jbvBool:
					current = GQL_DISTINCT_BOOLEAN;
					break;
				default:
					elog(ERROR, "unexpected GQL JSONB scalar kind: %d", scalar.type);
			}
		PG_FREE_IF_COPY(input, 1);
	}
	else
	{
		bytea	   *input = PG_GETARG_BYTEA_PP(1);
		GqlPropertyScalar scalar;

		gql_decode_property_scalar(input, &scalar);
		switch (scalar.kind)
		{
			case GQL_PROPERTY_INT:
			case GQL_PROPERTY_FLOAT:
			case GQL_PROPERTY_EXACT:
				current = GQL_DISTINCT_NUMBER;
				break;
			case GQL_PROPERTY_STRING:
				current = GQL_DISTINCT_STRING;
				break;
			case GQL_PROPERTY_BOOL:
				current = GQL_DISTINCT_BOOLEAN;
				break;
			default:
				elog(ERROR, "unexpected GQL property scalar kind: %d", scalar.kind);
		}
		PG_FREE_IF_COPY(input, 1);
	}
	if (!gql_distinct_domains_compatible(previous, current))
		ereport(ERROR,
				(errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
				 errmsg("GQL values are not comparable"),
				 request_diagnostics(fcinfo, 2) ? gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE) :
				 errdetail("A DISTINCT result column contains incompatible value kinds.")));
	PG_RETURN_INT32(current == GQL_DISTINCT_NO_VALUE ? previous : current);
}

/* Equality for DISTINCT is numeric across INT, DECIMAL and FLOAT. Use
 * the exact binary64 value, never its shortest JSON spelling. */
Datum
pg_gql_scalar_group_key(PG_FUNCTION_ARGS)
{
	bytea	   *input = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar v;
	Numeric		number;

	gql_decode_property_scalar(input, &v);
	if (!gql_property_is_numeric(&v))
		PG_RETURN_BYTEA_P(input);
	number = property_as_numeric(&v);
	PG_RETURN_BYTEA_P(gql_pack_exact_scalar(DatumGetNumeric(
		DirectFunctionCall1(numeric_trim_scale, NumericGetDatum(number)))));
}

/* An extended CASE carries [partition, value]. Comparing the partition
 * first prevents a DATE from being ordered against an unrelated STRING. */
Datum
pg_gql_tagged_extremum(PG_FUNCTION_ARGS)
{
	Jsonb	   *values[2];
	Jsonb	   *tags[2];
	bool		isnull;
	int			order;

	if (PG_ARGISNULL(1))
	{
		if (PG_ARGISNULL(0))
			PG_RETURN_NULL();
		PG_RETURN_DATUM(PG_GETARG_DATUM(0));
	}
	if (PG_ARGISNULL(0))
		PG_RETURN_DATUM(PG_GETARG_DATUM(1));
	for (int i = 0; i < 2; i++)
	{
		Jsonb	   *item = PG_GETARG_JSONB_P(i);

		if (!JB_ROOT_IS_ARRAY(item) || JB_ROOT_COUNT(item) != 2)
			ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
							errmsg("invalid GQL tagged aggregate input")));
		tags[i] = JsonbValueToJsonb(getIthJsonbValueFromContainer(&item->root, 0));
		values[i] = JsonbValueToJsonb(getIthJsonbValueFromContainer(&item->root, 1));
	}
	if (compareJsonbContainers(&tags[0]->root, &tags[1]->root) != 0)
		ereport(ERROR, (errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
						errmsg("GQL values are not comparable"),
						gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE)));
	order = compare_jsonb_scalars(values[1], values[0], false, true, &isnull);
	if (!isnull && !PG_ARGISNULL(2) && (PG_GETARG_BOOL(2) ? order < 0 : order > 0))
		PG_RETURN_DATUM(PG_GETARG_DATUM(1));
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

static Datum
scalar_extremum_trans(FunctionCallInfo fcinfo, bool minimum, bool request)
{
	Jsonb	   *input;
	int			selected = 0;

	if (PG_ARGISNULL(1))
	{
		if (PG_ARGISNULL(0))
			PG_RETURN_NULL();
		PG_RETURN_DATUM(PG_GETARG_DATUM(0));
	}
	input = PG_GETARG_JSONB_P(1);
	/* A non-strict transition also validates the first material operand. */
	if (jsonb_extremum_present(input))
	{
		if (PG_ARGISNULL(0))
			selected = 1;
		else
		{
			Jsonb	   *state = PG_GETARG_JSONB_P(0);
			bool		isnull;
			int			order = compare_jsonb_scalars(input, state, false, request, &isnull);

			Assert(!isnull);
			selected = minimum ? order < 0 : order > 0;
			PG_FREE_IF_COPY(state, 0);
		}
	}
	PG_FREE_IF_COPY(input, 1);
	if (PG_ARGISNULL(selected))
		PG_RETURN_NULL();
	PG_RETURN_DATUM(PG_GETARG_DATUM(selected));
}

Datum
pg_gql_min_scalar_trans(PG_FUNCTION_ARGS)
{
	return scalar_extremum_trans(fcinfo, true, false);
}

Datum
pg_gql_max_scalar_trans(PG_FUNCTION_ARGS)
{
	return scalar_extremum_trans(fcinfo, false, false);
}

Datum
pg_gql_request_min_scalar_trans(PG_FUNCTION_ARGS)
{
	return scalar_extremum_trans(fcinfo, true, true);
}

Datum
pg_gql_request_max_scalar_trans(PG_FUNCTION_ARGS)
{
	return scalar_extremum_trans(fcinfo, false, true);
}

static text *
normalize_from_nfc_inputs(text *result, text *first, text *second)
{
	Datum		nfc;

	if (GetDatabaseEncoding() != PG_UTF8)
		return result;
	nfc = CStringGetTextDatum("NFC");
	if (DatumGetBool(DirectFunctionCall2(unicode_is_normalized, PointerGetDatum(first), nfc)) &&
		(second == NULL ||
		 DatumGetBool(DirectFunctionCall2(unicode_is_normalized, PointerGetDatum(second), nfc))))
	{
		text	   *normalized = DatumGetTextP(DirectFunctionCall2(unicode_normalize_func,
																	 PointerGetDatum(result), nfc));

		if (normalized != result)
			pfree(result);
		result = normalized;
	}
	pfree(DatumGetPointer(nfc));
	return result;
}

static text *
truncate_string_result(text *result, bool request)
{
	int			clip = bounded_string_prefix(VARDATA_ANY(result), VARSIZE_ANY_EXHDR(result),
											 true, false, request);

	if (clip < VARSIZE_ANY_EXHDR(result))
	{
		text	   *prefix = cstring_to_text_with_len(VARDATA_ANY(result), clip);

		pfree(result);
		return prefix;
	}
	return result;
}

Datum
pg_gql_string_concat(PG_FUNCTION_ARGS)
{
	text	   *left = PG_GETARG_TEXT_PP(0);
	text	   *right = PG_GETARG_TEXT_PP(1);
	text	   *result = DatumGetTextP(DirectFunctionCall2(textcat, PointerGetDatum(left),
															   PointerGetDatum(right)));

	result = truncate_string_result(normalize_from_nfc_inputs(result, left, right),
									request_diagnostics(fcinfo, 2));
	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_TEXT_P(result);
}

Datum
pg_gql_property_scalar_char_length(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar scalar;
	int32		length;

	gql_decode_property_scalar(frame, &scalar);
	length = property_scalar_characters(&scalar, request_diagnostics(fcinfo, 1));
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_INT32(length);
}

Datum
pg_gql_require_property_string(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar value;

	decode_property_string(frame, &value, true);
	PG_RETURN_BYTEA_P(frame);
}

#ifdef USE_ICU
static UCollator *
uca_root_collator(void)
{
	static UCollator *root;
	const UVersionInfo unicode16 = {16, 0, 0, 0};
	const UVersionInfo cldr46 = {46, 0, 0, 0};
	const UVersionInfo unicode17 = {17, 0, 0, 0};
	const UVersionInfo cldr48 = {48, 0, 0, 0};
	UVersionInfo unicode_version;
	UVersionInfo cldr_version;
	UVersionInfo uca_version;
	UErrorCode status = U_ZERO_ERROR;
	UCollator  *collator;

	if (root != NULL)
		return root;

	u_getUnicodeVersion(unicode_version);
	ulocdata_getCLDRVersion(cldr_version, &status);
	if (U_FAILURE(status))
		ereport(ERROR,
				(errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),
				 errmsg("could not read the ICU CLDR version: %s", u_errorName(status))));
	/* Keep the tailoring and Unicode versions paired, including patch levels. */
	if (!((memcmp(unicode_version, unicode16, sizeof(UVersionInfo)) == 0 &&
		   memcmp(cldr_version, cldr46, sizeof(UVersionInfo)) == 0) ||
		  (memcmp(unicode_version, unicode17, sizeof(UVersionInfo)) == 0 &&
		   memcmp(cldr_version, cldr48, sizeof(UVersionInfo)) == 0)))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL UCA comparison requires Unicode 16.0 with CLDR 46 or Unicode 17.0 with CLDR 48 root data")));

	collator = ucol_open("root", &status);
	if (U_SUCCESS(status))
	{
		ucol_setAttribute(collator, UCOL_STRENGTH, UCOL_TERTIARY, &status);
		ucol_setAttribute(collator, UCOL_ALTERNATE_HANDLING, UCOL_NON_IGNORABLE, &status);
		ucol_setAttribute(collator, UCOL_NORMALIZATION_MODE, UCOL_OFF, &status);
	}
	if (U_FAILURE(status))
	{
		if (collator != NULL)
			ucol_close(collator);
		ereport(ERROR,
				(errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),
				 errmsg("could not initialize GQL UCA comparison: %s", u_errorName(status))));
	}
	ucol_getUCAVersion(collator, uca_version);
	if (memcmp(uca_version, unicode_version, sizeof(UVersionInfo)) != 0)
	{
		ucol_close(collator);
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL UCA comparison requires matching ICU Unicode and UCA versions")));
	}

	/* One read-only collator for the lifetime of this backend. */
	root = collator;
	return root;
}

/*
 * Use the collator's pinned Unicode data for canonical decomposition even
 * when PostgreSQL has moved to a newer UCD. ICU's collation normalization
 * mode alone misses some canonical equivalents. Explicit lengths retain
 * embedded U+0000 in both the conversion and the comparison.
 */
static UChar *
uca_decompose(const GqlPropertyScalar *value, int32_t *length)
{
	UErrorCode	status = U_ZERO_ERROR;
	const UNormalizer2 *nfd = unorm2_getNFDInstance(&status);
	const char *data = value->value.string.bytes;
	int32_t		bytes = value->value.string.length;
	UChar	   *utf16 = palloc_array(UChar, bytes + 1);
	UChar	   *result;
	int32_t		units;
	int32_t		needed;

	u_strFromUTF8(utf16, bytes + 1, &units, data, bytes, &status);
	if (U_FAILURE(status))
		ereport(ERROR,
				(errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),
				 errmsg("GQL UCA string conversion failed: %s", u_errorName(status))));
	needed = unorm2_normalize(nfd, utf16, units, NULL, 0, &status);
	if (status == U_BUFFER_OVERFLOW_ERROR)
		status = U_ZERO_ERROR;
	if (U_FAILURE(status) || needed < 0 || needed == INT32_MAX)
		ereport(ERROR,
				(errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),
				 errmsg("could not size GQL UCA normalization: %s", u_errorName(status))));
	result = palloc_array(UChar, needed + 1);
	*length = unorm2_normalize(nfd, utf16, units, result, needed + 1, &status);
	pfree(utf16);
	if (U_FAILURE(status))
		ereport(ERROR,
				(errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),
				 errmsg("GQL UCA normalization failed: %s", u_errorName(status))));
	return result;
}
#endif

static int
normalize_property_segments(const char *data, int bytes, Datum form, StringInfo result)
{
	int			offset = 0;

	/* U+0000 is unchanged by normalization and blocks composition across it. */
	for (;;)
	{
		const char *start = data + offset;
		const char *zero = memchr(start, 0, bytes - offset);
		int			size = zero == NULL ? bytes - offset : zero - start;

		if (size != 0 || offset == 0)
		{
			text	   *segment = cstring_to_text_with_len(start, size);
			bool		normalized = true;

			if (result == NULL)
				normalized = DatumGetBool(DirectFunctionCall2(unicode_is_normalized,
															 PointerGetDatum(segment), form));
			else
			{
				text	   *mapped = DatumGetTextP(DirectFunctionCall2(unicode_normalize_func,
																		  PointerGetDatum(segment), form));

				appendBinaryStringInfo(result, VARDATA_ANY(mapped), VARSIZE_ANY_EXHDR(mapped));
				if (mapped != segment)
					pfree(mapped);
			}
			pfree(segment);
			if (!normalized)
				return -1;
		}
		if (zero == NULL)
			return offset;
		if (result != NULL)
			appendStringInfoChar(result, '\0');
		offset += size + 1;
	}
}

static void
require_utf8_string_operation(void)
{
	if (GetDatabaseEncoding() != PG_UTF8)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL Unicode string operations require UTF8 database encoding")));
}

/*
 * Only registered in pg_temp by the Unicode test.  A server linked to a
 * different ICU cannot report the UCA data used by this module.
 */
Datum
pg_gql_test_uca_versions(PG_FUNCTION_ARGS pg_attribute_unused())
{
#ifdef USE_ICU
	UVersionInfo versions[4];
	Datum		values[lengthof(versions)];
	UErrorCode	status = U_ZERO_ERROR;
	UCollator  *collator;

	require_utf8_string_operation();
	collator = uca_root_collator();
	u_getVersion(versions[0]);
	u_getUnicodeVersion(versions[1]);
	ucol_getUCAVersion(collator, versions[2]);
	ulocdata_getCLDRVersion(versions[3], &status);
	if (U_FAILURE(status))
		ereport(ERROR,
				(errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),
				 errmsg("could not read the ICU CLDR version: %s", u_errorName(status))));
	for (int i = 0; i < lengthof(versions); i++)
	{
		char		formatted[U_MAX_VERSION_STRING_LENGTH];

		u_versionToString(versions[i], formatted);
		values[i] = CStringGetTextDatum(formatted);
	}
	PG_RETURN_ARRAYTYPE_P(construct_array(values, lengthof(values), TEXTOID, -1,
										 false, TYPALIGN_INT));
#else
	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("GQL UCA comparison requires a PostgreSQL build with ICU")));
	pg_unreachable();
#endif
}

Datum
pg_gql_uca_compare(PG_FUNCTION_ARGS)
{
#ifdef USE_ICU
	bytea	   *left = PG_GETARG_BYTEA_PP(0);
	bytea	   *right = PG_GETARG_BYTEA_PP(1);
	GqlPropertyScalar a;
	GqlPropertyScalar b;
	UCollator  *collator;
	UChar	   *left_nfd;
	UChar	   *right_nfd;
	int32_t		left_len;
	int32_t		right_len;
	UCollationResult result;

	require_utf8_string_operation();
	decode_property_string(left, &a, false);
	decode_property_string(right, &b, false);
	collator = uca_root_collator();
	left_nfd = uca_decompose(&a, &left_len);
	right_nfd = uca_decompose(&b, &right_len);
	result = ucol_strcoll(collator, left_nfd, left_len, right_nfd, right_len);
	pfree(right_nfd);
	pfree(left_nfd);
	PG_FREE_IF_COPY(left, 0);
	PG_FREE_IF_COPY(right, 1);
	PG_RETURN_INT32((int32) result);
#else
	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("GQL UCA comparison requires a PostgreSQL build with ICU")));
	pg_unreachable();
#endif
}

static __attribute__((unused)) bytea *
property_string_concat(const GqlPropertyScalar *left, const GqlPropertyScalar *right, bool request) // lgtm[cpp/unused-static-function]
{
	StringInfoData joined;
	const char *zero;
	int			head;
	int			tail;
	Datum		nfc;
	bytea	   *frame;

	require_utf8_string_operation();
	check_property_string(left, request);
	check_property_string(right, request);

	initStringInfo(&joined);
	appendBinaryStringInfo(&joined, left->value.string.bytes, left->value.string.length);
	appendBinaryStringInfo(&joined, right->value.string.bytes, right->value.string.length);
	zero = memchr(right->value.string.bytes, 0, right->value.string.length);
	head = zero == NULL ? right->value.string.length : zero - right->value.string.bytes;
	nfc = CStringGetTextDatum("NFC");
	tail = head == 0 ? -1 : normalize_property_segments(left->value.string.bytes,
													  left->value.string.length, nfc, NULL);
	if (tail >= 0 && tail < left->value.string.length &&
		normalize_property_segments(right->value.string.bytes, right->value.string.length, nfc, NULL) >= 0)
	{
		text	   *seam = cstring_to_text_with_len(joined.data + tail,
													  left->value.string.length - tail + head);
		text	   *normalized = DatumGetTextP(DirectFunctionCall2(unicode_normalize_func,
																	 PointerGetDatum(seam), nfc));

		joined.len = tail;
		appendBinaryStringInfo(&joined, VARDATA_ANY(normalized), VARSIZE_ANY_EXHDR(normalized));
		appendBinaryStringInfo(&joined, right->value.string.bytes + head, right->value.string.length - head);
		if (normalized != seam)
			pfree(normalized);
		pfree(seam);
	}
	pfree(DatumGetPointer(nfc));

	frame = pack_string_result(joined.data, joined.len, true, request);
	pfree(joined.data);
	return frame;
}

#ifdef USE_ICU
static __attribute__((unused)) const UNormalizer2 *
concat_nfc_boundaries(void) // lgtm[cpp/unused-static-function]
{
	static bool initialized = false;
	static const UNormalizer2 *normalizer = NULL;

	if (!initialized)
	{
		UVersionInfo actual;
		UVersionInfo expected;

		u_getUnicodeVersion(actual);
		u_versionFromString(expected, PG_UNICODE_VERSION);
		if (memcmp(actual, expected, sizeof(actual)) == 0)
		{
			UErrorCode status = U_ZERO_ERROR;

			normalizer = unorm2_getNFCInstance(&status);
			if (U_FAILURE(status))
				ereport(ERROR,
						(errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),
						 errmsg("could not initialize GQL NFC boundaries: %s", u_errorName(status))));
		}
		initialized = true;
	}
	return normalizer;
}
#endif

/* The server's normalization table includes all nonzero combining classes.
 * Use the same UCD for sorting marks as for the final NFC operation, even
 * on builds without ICU or where ICU uses a different Unicode version. */
static const pg_unicode_decomposition *
concat_decomposition(pg_wchar cp)
{
	size_t		lo = 0;
	size_t		hi = lengthof(UnicodeDecompMain);

	while (lo < hi)
	{
		size_t		mid = lo + (hi - lo) / 2;
		const pg_unicode_decomposition *entry = &UnicodeDecompMain[mid];

		if (cp < entry->codepoint)
			hi = mid;
		else if (cp > entry->codepoint)
			lo = mid + 1;
		else
			return entry;
	}
	return NULL;
}

static bool
concat_boundary_before(const unsigned char *data, bool normalized_left)
{
	pg_wchar	cp;

	if (*data < 0x80)
		return true;
	cp = utf8_to_unicode(data);
#ifdef USE_ICU
	{
		const UNormalizer2 *normalizer = concat_nfc_boundaries();

		if (normalizer && unorm2_hasBoundaryBefore(normalizer, cp))
			return true;
	}
#endif
	if (normalized_left)
	{
		const pg_unicode_decomposition *entry = concat_decomposition(cp);

		/* Keep the last starter in the seam. An already normalized plain
		 * starter cannot interact with its own prefix. Hangul syllables,
		 * decomposed algorithmically, start with a leading Jamo. */
		return !entry || (entry->comb_class == 0 &&
						  (DECOMPOSITION_SIZE(entry) == 0 || DECOMPOSITION_IS_COMPAT(entry)));
	}
	return false;
}

static uint8
concat_mark_class(const unsigned char *data, bool plain)
{
	const pg_unicode_decomposition *entry = concat_decomposition(utf8_to_unicode(data));

	if (!entry || (plain && DECOMPOSITION_SIZE(entry) && !DECOMPOSITION_IS_COMPAT(entry)))
		return 0;
	return entry->comb_class;
}

static const unsigned char *
previous_concat_character(const unsigned char *start, const unsigned char *end)
{
	return start + utf8_previous_offset((const char *) start, (int) (end - start));
}

static __attribute__((unused)) void
classify_concat_primary(GqlCapturedConcatPrimary *primary, Datum nfc) // lgtm[cpp/unused-static-function]
{
	const GqlPropertyScalar *value = &primary->scalar;
	const unsigned char *data = (const unsigned char *) value->value.string.bytes;
	int			length = value->value.string.length;

	primary->nfc = normalize_property_segments((const char *) data, length, nfc, NULL) >= 0;
	primary->plain_marks = length == 0;
	/* Use only boundaries that are valid for the server Unicode version. */
	if (primary->nfc)
	{
		while (primary->head_bytes < length && !concat_boundary_before(data + primary->head_bytes, false))
		{
			primary->head_bytes += pg_utf_mblen(data + primary->head_bytes);
			primary->head_characters++;
		}
		if (length != 0 && primary->head_bytes == length)
		{
			int			offset = 0;
			uint8		first = concat_mark_class(data, true);

			if (first != 0)
			{
				offset = pg_utf_mblen(data);
				while (offset < length && concat_mark_class(data + offset, true) != 0)
					offset += pg_utf_mblen(data + offset);
			}
			primary->plain_marks = offset == length;
			if (value->value.string.characters == 1)
				primary->mark_class = first;
		}
	}
}

static __attribute__((unused)) void
append_bounded_concat(StringInfo joined, int *length, const char *data, int bytes, int characters) // lgtm[cpp/unused-static-function]
{
	int			available = GQL_MAX_STRING_CHARS - *length;

	if (characters > available)
	{
		int			clip = utf8_prefix_bytes(data, bytes, available);

		check_string_suffix(data, bytes, clip, true, true);
		bytes = clip;
		characters = available;
	}
	appendBinaryStringInfo(joined, data, bytes);
	*length += characters;
}

static __attribute__((unused)) int
concat_tail_offset(StringInfo joined, int *characters) // lgtm[cpp/unused-static-function]
{
	const unsigned char *start = (const unsigned char *) joined->data;
	const unsigned char *tail = start + joined->len;

	while (tail > start)
	{
		const unsigned char *previous = previous_concat_character(start, tail);

		/* U+0000 supplies a boundary but cannot be sent to a PostgreSQL text function. */
		if (*previous == '\0')
			break;
		tail = previous;
		--*characters;
		if (concat_boundary_before(tail, true))
			break;
	}
	return tail - start;
}

static __attribute__((unused)) void
normalize_concat_seam(StringInfo joined, int *length, const GqlCapturedConcatPrimary *right, // lgtm[cpp/unused-static-function]
					  Datum nfc, MemoryContext scratch)
{
	int			tail = concat_tail_offset(joined, length);
	int			tail_bytes = joined->len - tail;
	int			size = tail_bytes + right->head_bytes;
	MemoryContext previous = MemoryContextSwitchTo(scratch);
	text	   *seam = palloc(VARHDRSZ + size);
	text	   *normalized;

	SET_VARSIZE(seam, VARHDRSZ + size);
	memcpy(VARDATA(seam), joined->data + tail, tail_bytes);
	memcpy(VARDATA(seam) + tail_bytes, right->scalar.value.string.bytes, right->head_bytes);
	normalized = DatumGetTextP(DirectFunctionCall2(unicode_normalize_func, PointerGetDatum(seam), nfc));
	MemoryContextSwitchTo(previous);
	size = VARSIZE_ANY_EXHDR(normalized);
	joined->len = tail;
	joined->data[tail] = '\0';
	append_bounded_concat(joined, length, VARDATA_ANY(normalized), size,
						  pg_mbstrlen_with_len(VARDATA_ANY(normalized), size));
	MemoryContextReset(scratch);
}

static const GqlCapturedConcatPrimary *
read_concat_primary(StringInfo indices, const GqlCapturedConcatPrimary *primaries, uint32 count)
{
	uint32		slot = pq_getmsgint(indices, 2);

	if (slot >= count)
		invalid_boolean_program();
	return &primaries[slot];
}

static __attribute__((unused)) void
collect_concat_marks(StringInfoData *classes, const unsigned char *data, int bytes) // lgtm[cpp/unused-static-function]
{
	for (int offset = 0; offset < bytes;)
	{
		uint8		combining = concat_mark_class(data + offset, false);
		int			size = pg_utf_mblen(data + offset);
		StringInfo	part = &classes[combining];

		Assert(combining != 0);
		if (part->data == NULL)
			initStringInfo(part);
		appendBinaryStringInfo(part, (const char *) data + offset, size);
		offset += size;
	}
}

static __attribute__((unused)) bool
replay_concat_marks(StringInfo joined, int *length, StringInfo indices, // lgtm[cpp/unused-static-function]
					const GqlCapturedConcatPrimary *primaries, uint32 count,
					const GqlCapturedConcatPrimary *first, Datum nfc, MemoryContext scratch)
{
	StringInfoData ahead = *indices;
	const GqlCapturedConcatPrimary *part;
	MemoryContext previous;
	text	   *decomposed;
	text	   *normalized;
	const unsigned char *data;
	const unsigned char *marks;
	int			bytes;
	int			prefix_chars = *length;
	int			tail;
	int			remaining;
	StringInfoData classes[256] = {0};
	StringInfoData seam;

	if (ahead.cursor == ahead.len || !(part = read_concat_primary(&ahead, primaries, count))->plain_marks)
		return false;
	tail = concat_tail_offset(joined, &prefix_chars);
	previous = MemoryContextSwitchTo(scratch);
	decomposed = DatumGetTextP(DirectFunctionCall2(unicode_normalize_func,
						 PointerGetDatum(cstring_to_text_with_len(joined->data + tail, joined->len - tail)),
						 CStringGetTextDatum("NFD")));
	data = (const unsigned char *) VARDATA_ANY(decomposed);
	bytes = VARSIZE_ANY_EXHDR(decomposed);
	/* If NFD fits, every intermediate NFC also fits without trimming. */
	remaining = GQL_MAX_STRING_CHARS - prefix_chars - pg_mbstrlen_with_len((const char *) data, bytes);
	if (first->scalar.value.string.characters + part->scalar.value.string.characters > remaining)
	{
		MemoryContextSwitchTo(previous);
		MemoryContextReset(scratch);
		return false;
	}
	/* Stably merge marks by class in the last canonical combining sequence. */
	marks = data + bytes;
	while (marks > data)
	{
		const unsigned char *last = previous_concat_character(data, marks);

		if (concat_mark_class(last, false) == 0)
			break;
		marks = last;
	}
	collect_concat_marks(classes, marks, data + bytes - marks);
	part = first;
	for (;;)
	{
		int			cursor = indices->cursor;

		CHECK_FOR_INTERRUPTS();
		collect_concat_marks(classes, (const unsigned char *) part->scalar.value.string.bytes,
							 part->scalar.value.string.length);
		remaining -= part->scalar.value.string.characters;
		if (cursor == indices->len)
			break;
		part = read_concat_primary(indices, primaries, count);
		if (!part->plain_marks || part->scalar.value.string.characters > remaining)
		{
			indices->cursor = cursor;
			break;
		}
	}
	initStringInfo(&seam);
	appendBinaryStringInfo(&seam, (const char *) data, marks - data);
	for (int i = 1; i < lengthof(classes); i++)
		if (classes[i].data != NULL)
			appendBinaryStringInfo(&seam, classes[i].data, classes[i].len);
	normalized = DatumGetTextP(DirectFunctionCall2(unicode_normalize_func,
							 PointerGetDatum(cstring_to_text_with_len(seam.data, seam.len)), nfc));
	MemoryContextSwitchTo(previous);
	joined->len = tail;
	joined->data[tail] = '\0';
	*length = prefix_chars;
	bytes = VARSIZE_ANY_EXHDR(normalized);
	append_bounded_concat(joined, length, VARDATA_ANY(normalized), bytes,
						  pg_mbstrlen_with_len(VARDATA_ANY(normalized), bytes));
	MemoryContextReset(scratch);
	return true;
}

static __attribute__((unused)) bytea *
replay_property_concat(StringInfo indices, GqlCapturedConcatPrimary *primaries, uint32 count) // lgtm[cpp/unused-static-function]
{
	StringInfoData joined;
	GqlPropertyScalar value = {.kind = GQL_PROPERTY_STRING};
	int			length = 0;
	bool		left_nfc = true;
	Datum		nfc = CStringGetTextDatum("NFC");
	MemoryContext scratch;
	bytea	   *result;

	require_utf8_string_operation();
	scratch = AllocSetContextCreate(CurrentMemoryContext, "GQL concatenation scratch", ALLOCSET_DEFAULT_SIZES);
	for (uint32 i = 0; i < count; i++)
	{
		MemoryContext previous;

		check_property_string(&primaries[i].scalar, true);
		previous = MemoryContextSwitchTo(scratch);
		classify_concat_primary(&primaries[i], nfc);
		MemoryContextSwitchTo(previous);
		MemoryContextReset(scratch);
	}
	initStringInfo(&joined);
	while (indices->cursor < indices->len)
	{
		const GqlCapturedConcatPrimary *part = read_concat_primary(indices, primaries, count);
		int			head_bytes = 0;
		int			head_characters = 0;

		CHECK_FOR_INTERRUPTS();
		if (left_nfc && part->head_bytes != 0 && part->plain_marks &&
			replay_concat_marks(&joined, &length, indices, primaries, count, part, nfc, scratch))
			continue;
		if (left_nfc && part->head_bytes != 0 && joined.len != 0 && joined.data[joined.len - 1] != '\0')
		{
			const unsigned char *end = (const unsigned char *) joined.data + joined.len;

			/* A retained mark of the same class blocks composition without reordering. */
			if (part->mark_class == 0 ||
				part->mark_class != concat_mark_class(previous_concat_character((const unsigned char *) joined.data, end), true))
			{
				normalize_concat_seam(&joined, &length, part, nfc, scratch);
				head_bytes = part->head_bytes;
				head_characters = part->head_characters;
			}
		}
		append_bounded_concat(&joined, &length, part->scalar.value.string.bytes + head_bytes,
							  part->scalar.value.string.length - head_bytes,
							  part->scalar.value.string.characters - head_characters);
		/* Neither appending nor stripping only trailing U+0020 can remove a non-NFC substring. */
		left_nfc &= part->nfc;
	}
	value.value.string.bytes = joined.data;
	value.value.string.length = joined.len;
	result = gql_pack_property_scalar(&value);
	pfree(joined.data);
	pfree(DatumGetPointer(nfc));
	MemoryContextDelete(scratch);
	return result;
}

Datum
pg_gql_property_string_concat(PG_FUNCTION_ARGS)
{
	bytea	   *a = PG_GETARG_BYTEA_PP(0);
	bytea	   *b = PG_GETARG_BYTEA_PP(1);
	GqlPropertyScalar left;
	GqlPropertyScalar right;
	bytea	   *frame;

	gql_decode_property_scalar(a, &left);
	gql_decode_property_scalar(b, &right);
	frame = property_string_concat(&left, &right, request_diagnostics(fcinfo, 2));
	PG_FREE_IF_COPY(a, 0);
	PG_FREE_IF_COPY(b, 1);
	PG_RETURN_BYTEA_P(frame);
}

Datum
pg_gql_string_normalize(PG_FUNCTION_ARGS)
{
	text	   *input = PG_GETARG_TEXT_PP(0);
	text	   *form = PG_GETARG_TEXT_PP(1);
	text	   *result = DatumGetTextP(DirectFunctionCall2(unicode_normalize_func,
															   PointerGetDatum(input), PointerGetDatum(form)));

	bounded_string_prefix(VARDATA_ANY(result), VARSIZE_ANY_EXHDR(result), false, false,
						  request_diagnostics(fcinfo, 2));
	if (result != input)
		PG_FREE_IF_COPY(input, 0);
	PG_FREE_IF_COPY(form, 1);
	PG_RETURN_TEXT_P(result);
}

static bool
property_string_normalized(const GqlPropertyScalar *value, Datum form, bool request)
{
	check_property_string(value, request);
	return normalize_property_segments(value->value.string.bytes, value->value.string.length,
									   form, NULL) >= 0;
}

Datum
pg_gql_property_string_normalized(PG_FUNCTION_ARGS)
{
	bytea	   *input = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar value;
	bool		result;

	require_utf8_string_operation();
	gql_decode_property_scalar(input, &value);
	result = property_string_normalized(&value, PG_GETARG_DATUM(1), request_diagnostics(fcinfo, 2));
	PG_FREE_IF_COPY(input, 0);
	PG_RETURN_BOOL(result);
}

static __attribute__((unused)) bytea *
property_string_normalize(const GqlPropertyScalar *value, Datum form, bool request) // lgtm[cpp/unused-static-function]
{
	StringInfoData mapped;
	bytea	   *result;

	check_property_string(value, request);
	initStringInfo(&mapped);
	normalize_property_segments(value->value.string.bytes, value->value.string.length, form, &mapped);
	result = pack_string_result(mapped.data, mapped.len, false, request);
	pfree(mapped.data);
	return result;
}

Datum
pg_gql_property_string_normalize(PG_FUNCTION_ARGS)
{
	bytea	   *input = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar value;
	bytea	   *result;

	require_utf8_string_operation();
	gql_decode_property_scalar(input, &value);
	result = property_string_normalize(&value, PG_GETARG_DATUM(1), request_diagnostics(fcinfo, 2));
	PG_FREE_IF_COPY(input, 0);
	PG_RETURN_BYTEA_P(result);
}

static void
map_utf8_case(StringInfo mapped, const char *cursor, int bytes, bool upper)
{
#if PG_VERSION_NUM >= 190000
	size_t		(*convert)(char *, size_t, const char *, size_t, bool) =
		upper ? unicode_strupper : unicode_strlower;
#else
	size_t		(*convert)(char *, size_t, const char *, ssize_t, bool) =
		upper ? unicode_strupper : unicode_strlower;
#endif
	const char *end = cursor + bytes;

	while (cursor < end)
	{
		pg_wchar	cp = utf8_to_unicode((const unsigned char *) cursor);
		int			width = pg_utf_mblen((const unsigned char *) cursor);

		if ((upper ? pg_u_prop_lowercase(cp) : pg_u_prop_uppercase(cp)) ||
			unicode_category(cp) == PG_U_TITLECASE_LETTER)
		{
			/* Use full mappings on one character at a time, without context. */
			size_t		size = convert(NULL, 0, cursor, width, true);

			enlargeStringInfo(mapped, size);
			convert(mapped->data + mapped->len, size + 1, cursor, width, true);
			mapped->len += size;
		}
		else
			appendBinaryStringInfo(mapped, cursor, width);
		cursor += width;
	}
}

Datum
pg_gql_string_case(PG_FUNCTION_ARGS)
{
	text	   *input = PG_GETARG_TEXT_PP(0);
	bool		upper = PG_GETARG_BOOL(1);
	StringInfoData mapped;
	text	   *result;

	require_utf8_string_operation();
	initStringInfo(&mapped);
	map_utf8_case(&mapped, VARDATA_ANY(input), VARSIZE_ANY_EXHDR(input), upper);
	result = cstring_to_text_with_len(mapped.data, mapped.len);
	pfree(mapped.data);
	result = truncate_string_result(normalize_from_nfc_inputs(result, input, NULL),
									request_diagnostics(fcinfo, 2));
	PG_FREE_IF_COPY(input, 0);
	PG_RETURN_TEXT_P(result);
}

static bytea *
property_string_case(const GqlPropertyScalar *value, bool upper, bool request)
{
	StringInfoData mapped;
	Datum		nfc;
	bytea	   *result;

	check_property_string(value, request);
	initStringInfo(&mapped);
	map_utf8_case(&mapped, value->value.string.bytes, value->value.string.length, upper);
	nfc = CStringGetTextDatum("NFC");
	if (normalize_property_segments(value->value.string.bytes, value->value.string.length, nfc, NULL) >= 0)
	{
		StringInfoData normalized;

		initStringInfo(&normalized);
		normalize_property_segments(mapped.data, mapped.len, nfc, &normalized);
		pfree(mapped.data);
		mapped = normalized;
	}
	result = pack_string_result(mapped.data, mapped.len, true, request);
	pfree(DatumGetPointer(nfc));
	pfree(mapped.data);
	return result;
}

Datum
pg_gql_property_string_case(PG_FUNCTION_ARGS)
{
	bytea	   *input = PG_GETARG_BYTEA_PP(0);
	bool		upper = PG_GETARG_BOOL(1);
	bool		request = request_diagnostics(fcinfo, 2);
	GqlPropertyScalar value;
	bytea	   *result;

	require_utf8_string_operation();
	gql_decode_property_scalar(input, &value);
	result = property_string_case(&value, upper, request);
	PG_FREE_IF_COPY(input, 0);
	PG_RETURN_BYTEA_P(result);
}

static bytea *
property_string_trim(const GqlPropertyScalar *value, const GqlPropertyScalar *chars,
					 int32 trim_mode, bool request)
{
	const char *begin;
	const char *end;
	const char *trim_chars = NULL;
	int			trim_len = 0;
	bool		single_char = (trim_mode & 4) != 0;

	trim_mode &= 3;
	check_property_string(value, request);
	if (chars != NULL)
	{
		check_property_string(chars, request);
		if (single_char && chars->value.string.characters != 1)
			ereport(ERROR,
					(errcode(ERRCODE_TRIM_ERROR),
					 errmsg("GQL TRIM character string must have length 1"),
					 request ? gql_status_detail(ERRCODE_TRIM_ERROR) : 0));
		trim_chars = chars->value.string.bytes;
		trim_len = chars->value.string.length;
	}
	begin = value->value.string.bytes;
	end = begin + value->value.string.length;
	if (trim_mode == 0 || trim_mode == 1)
	{
		while (begin < end)
		{
			int			w = utf8_character_span(pg_utf_mblen((const unsigned char *) begin),
											(int) (end - begin));

			if (!utf8_char_in_trim_set(begin, w, trim_chars, trim_len))
				break;
			begin += w;
		}
	}
	if (trim_mode == 0 || trim_mode == 2)
	{
		while (end > begin)
		{
			const char *prev = begin + utf8_previous_offset(begin, (int) (end - begin));

			if (!utf8_char_in_trim_set(prev, (int) (end - prev), trim_chars, trim_len))
				break;
			end = prev;
		}
	}
	return pack_string_result(begin, end - begin, false, request);
}

Datum
pg_gql_property_string_trim(PG_FUNCTION_ARGS)
{
	bytea	   *input = PG_GETARG_BYTEA_PP(0);
	bytea	   *chars_input = NULL;
	int32		trim_mode = 0;
	bool		request;
	GqlPropertyScalar value;
	GqlPropertyScalar chars;
	bytea	   *result;

	gql_decode_property_scalar(input, &value);
	if (PG_NARGS() <= 2)
		request = request_diagnostics(fcinfo, 1);
	else if (PG_NARGS() == 3)
	{
		trim_mode = PG_GETARG_INT32(1);
		request = request_diagnostics(fcinfo, 2);
	}
	else
	{
		chars_input = PG_GETARG_BYTEA_PP(1);
		gql_decode_property_scalar(chars_input, &chars);
		trim_mode = PG_GETARG_INT32(2);
		request = request_diagnostics(fcinfo, 3);
	}
	result = property_string_trim(&value, chars_input != NULL ? &chars : NULL,
								  trim_mode, request);
	PG_FREE_IF_COPY(input, 0);
	if (chars_input != NULL)
		PG_FREE_IF_COPY(chars_input, 1);
	PG_RETURN_BYTEA_P(result);
}

Datum
pg_gql_string_trim(PG_FUNCTION_ARGS)
{
	text	   *input = PG_GETARG_TEXT_PP(0);
	text	   *chars = PG_GETARG_TEXT_PP(1);
	int32		trim_mode = PG_GETARG_INT32(2);
	bool		request = request_diagnostics(fcinfo, 3);
	bool		single_char = (trim_mode & 4) != 0;
	bool		byte_trim = (trim_mode & 8) != 0;
	PGFunction	fn;

	if (byte_trim)
	{
		char	   *in_str = text_to_cstring(input);
		char	   *ch_str = text_to_cstring(chars);
		size_t		in_hex_len = strlen(in_str);
		size_t		ch_hex_len = strlen(ch_str);
		size_t		in_len = in_hex_len / 2;
		size_t		ch_len = ch_hex_len / 2;
		uint8	   *in_bytes = in_len > 0 ? palloc(in_len) : NULL;
		uint8	   *ch_bytes = ch_len > 0 ? palloc(ch_len) : NULL;
		size_t		start = 0;
		size_t		end = in_len;
		int			mode = trim_mode & 3;
		char	   *out_hex;

		if (single_char && ch_len != 1)
			ereport(ERROR,
					(errcode(ERRCODE_TRIM_ERROR),
					 errmsg("GQL TRIM byte string must have length 1"),
					 request ? gql_status_detail(ERRCODE_TRIM_ERROR) : 0));
		if (in_len > 0)
			(void) hex_decode(in_str, in_hex_len, (char *) in_bytes);
		if (ch_len > 0)
			(void) hex_decode(ch_str, ch_hex_len, (char *) ch_bytes);
		if (mode == 0 || mode == 1)
		{
			while (start < end)
			{
				bool		match = false;
				size_t		i;

				for (i = 0; i < ch_len; i++)
				{
					if (in_bytes[start] == ch_bytes[i])
					{
						match = true;
						break;
					}
				}
				if (!match)
					break;
				start++;
			}
		}
		if (mode == 0 || mode == 2)
		{
			while (end > start)
			{
				bool		match = false;
				size_t		i;

				for (i = 0; i < ch_len; i++)
				{
					if (in_bytes[end - 1] == ch_bytes[i])
					{
						match = true;
						break;
					}
				}
				if (!match)
					break;
				end--;
			}
		}
		out_hex = palloc((end - start) * 2 + 1);
		if (end > start)
			(void) hex_encode((const char *) (in_bytes + start), end - start, out_hex);
		out_hex[(end - start) * 2] = '\0';
		PG_FREE_IF_COPY(input, 0);
		PG_FREE_IF_COPY(chars, 1);
		PG_RETURN_TEXT_P(cstring_to_text(out_hex));
	}
	trim_mode &= 3;
	if (single_char &&
		pg_mbstrlen_with_len(VARDATA_ANY(chars), VARSIZE_ANY_EXHDR(chars)) != 1)
		ereport(ERROR,
				(errcode(ERRCODE_TRIM_ERROR),
				 errmsg("GQL TRIM character string must have length 1"),
				 request ? gql_status_detail(ERRCODE_TRIM_ERROR) : 0));
	fn = trim_mode == 1 ? ltrim : trim_mode == 2 ? rtrim : btrim;
	return DirectFunctionCall2(fn, PointerGetDatum(input), PointerGetDatum(chars));
}

static int
numeric_compare_integer(Numeric number, int32 value)
{
	Numeric		bound = int64_to_numeric(value);
	int			comparison = DatumGetInt32(DirectFunctionCall2(numeric_cmp, NumericGetDatum(number),
															   NumericGetDatum(bound)));

	pfree(bound);
	return comparison;
}

static int
string_slice_count(Numeric length, int chars, bool request)
{
	int			count;

	if (numeric_is_nan(length) || numeric_is_inf(length))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL substring length must be finite")));
	if (numeric_compare_integer(length, 0) < 0)
		ereport(ERROR,
				(errcode(ERRCODE_SUBSTRING_ERROR),
				 errmsg("GQL substring length cannot be negative"),
				 request ? gql_status_detail(ERRCODE_SUBSTRING_ERROR) : 0));

	/* Clamp before converting the count to a machine integer. */
	if (numeric_compare_integer(length, chars) >= 0)
		return chars;
	if (request)
	{
		/* Keep the whole character positions within the requested length. */
		Numeric		whole = DatumGetNumeric(DirectFunctionCall1(numeric_floor, NumericGetDatum(length)));

		count = numeric_int4_opt_error(whole, NULL);
		pfree(whole);
		return count;
	}
	count = numeric_int4_opt_error(length, NULL);
	if (numeric_compare_integer(length, count) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("fractional GQL substring lengths within the string are not supported")));
	return count;
}

Datum
pg_gql_string_slice(PG_FUNCTION_ARGS)
{
	text	   *input;
	Numeric		length;
	bool		right;
	const char *data;
	int			bytes;
	int			chars;
	int			count;
	int			boundary;
	text	   *result;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1) || PG_ARGISNULL(2) ||
		(PG_NARGS() > 3 && PG_ARGISNULL(3)))
		PG_RETURN_NULL();
	input = PG_GETARG_TEXT_PP(0);
	length = PG_GETARG_NUMERIC(1);
	right = PG_GETARG_BOOL(2);
	data = VARDATA_ANY(input);
	bytes = VARSIZE_ANY_EXHDR(input);
	chars = pg_mbstrlen_with_len(data, bytes);
	count = string_slice_count(length, chars, request_diagnostics(fcinfo, 3));
	if (count == chars)
	{
		PG_FREE_IF_COPY(length, 1);
		PG_RETURN_TEXT_P(input);
	}

	boundary = pg_mbcharcliplen(data, bytes, right ? chars - count : count);
	result = right ? cstring_to_text_with_len(data + boundary, bytes - boundary) :
		cstring_to_text_with_len(data, boundary);
	PG_FREE_IF_COPY(length, 1);
	PG_FREE_IF_COPY(input, 0);
	PG_RETURN_TEXT_P(result);
}

static bytea *
property_string_slice(const GqlPropertyScalar *value, int count, bool right, bool request)
{
	const char *data = value->value.string.bytes;
	int			bytes = value->value.string.length;
	int			chars = value->value.string.characters;
	int			boundary;

	if (count == chars)
		return gql_pack_property_scalar(value);
	boundary = utf8_prefix_bytes(data, bytes, right ? chars - count : count);
	return right ? pack_string_result(data + boundary, bytes - boundary, false, request) :
		pack_string_result(data, boundary, false, request);
}

Datum
pg_gql_property_string_slice(PG_FUNCTION_ARGS)
{
	bytea	   *input;
	Numeric		length;
	bool		right;
	bool		request;
	GqlPropertyScalar value;
	int			count;
	bytea	   *result;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1) || PG_ARGISNULL(2) ||
		(PG_NARGS() > 3 && PG_ARGISNULL(3)))
		PG_RETURN_NULL();
	input = PG_GETARG_BYTEA_PP(0);
	length = PG_GETARG_NUMERIC(1);
	right = PG_GETARG_BOOL(2);
	request = request_diagnostics(fcinfo, 3);
	decode_property_string(input, &value, request);
	count = string_slice_count(length, value.value.string.characters, request);
	PG_FREE_IF_COPY(length, 1);
	if (count == value.value.string.characters)
		PG_RETURN_BYTEA_P(input);
	result = property_string_slice(&value, count, right, request);
	PG_FREE_IF_COPY(input, 0);
	PG_RETURN_BYTEA_P(result);
}

/* A bound is checked before a value crosses the cast or storage boundary.
 * Decimal checks are exact. Rounding a value to make it fit loses data. */
bool
gql_type_bounds_match(Datum value, Oid type, GqlTypeBounds bounds)
{
	Numeric		number;
	Numeric		limit;
	bool		binary;
	bool		uns;
	int			exponent;
	int			scale;

	if (bounds.kind == GQL_BOUND_FLOAT32)
	{
		float8		f;

		if (type != FLOAT8OID)
			return false;
		f = DatumGetFloat8(value);
		/* §22.10 GR 4 b vii, IA021: round only within the target range.
		 * A cast to float4 can round a smaller magnitude up to 2^-149. */
		return isfinite(f) && fabs(f) <= FLT_MAX && (f == 0 || fabs(f) >= FLT_TRUE_MIN);
	}
	if (bounds.kind == GQL_BOUND_LENGTH)
	{
		int			len;

		if (type == TEXTOID)
			len = DatumGetInt32(DirectFunctionCall1(textlen, value));
		else if (type == BYTEAOID)
			len = DatumGetInt32(DirectFunctionCall1(byteaoctetlen, value));
		else if (type == gql_type_oid("property_scalar"))
		{
			GqlPropertyScalar scalar;

			gql_decode_property_scalar(DatumGetByteaPP(value), &scalar);
			len = property_scalar_characters(&scalar, false);
		}
		else
			return false;
		return character_length_matches(len, bounds.lower, bounds.upper);
	}
	binary = bounds.kind == GQL_BOUND_SIGNED || bounds.kind == GQL_BOUND_UNSIGNED;
	uns = bounds.kind == GQL_BOUND_UNSIGNED || bounds.kind == GQL_BOUND_UNSIGNED_DECIMAL;
	if ((!binary && bounds.kind != GQL_BOUND_DECIMAL && bounds.kind != GQL_BOUND_UNSIGNED_DECIMAL) ||
		(binary ? (bounds.lower != 0 || bounds.upper <= 0 || bounds.upper > 256) :
		 !valid_decimal_dimensions(bounds.upper, bounds.lower)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE), errmsg("invalid GQL numeric bounds")));
	if (type == INT4OID)
		number = int64_to_numeric(DatumGetInt32(value));
	else if (type == INT8OID)
		number = int64_to_numeric(DatumGetInt64(value));
	else if (type == NUMERICOID)
		number = DatumGetNumeric(value);
	else
		return false;
	if (numeric_is_nan(number) || numeric_is_inf(number))
		return false;
	scale = DatumGetInt32(DirectFunctionCall1(numeric_min_scale, NumericGetDatum(number)));
	if (scale > (binary ? 0 : bounds.lower))
		return false;
	exponent = binary ? bounds.upper - !uns : bounds.upper - bounds.lower;
	/* A 131072-digit integral part is valid but its exclusive upper
	 * bound 10^131072 cannot itself be represented by numeric. For
	 * wide decimals count digits in the operand instead of building a
	 * power of ten proportional to the declared precision. */
	if (!binary && exponent > NUMERIC_MAX_PRECISION)
	{
		char	   *text = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(number)));
		bool		negative = *text == '-';
		bool		fits = !(uns && negative) && strcspn(text + negative, ".") <= (size_t) exponent;

		pfree(text);
		return fits;
	}
	limit = DatumGetNumeric(DirectFunctionCall2(numeric_power,
											   NumericGetDatum(int64_to_numeric(binary ? 2 : 10)),
											   NumericGetDatum(int64_to_numeric(exponent))));
	if (DatumGetBool(DirectFunctionCall2(numeric_ge, NumericGetDatum(number), NumericGetDatum(limit))))
		return false;
	if (uns)
		return DatumGetBool(DirectFunctionCall2(numeric_ge, NumericGetDatum(number),
												NumericGetDatum(int64_to_numeric(0))));
	/* Signed integers include the negative endpoint, decimals exclude it. */
	return DatumGetBool(DirectFunctionCall2(binary ? numeric_ge : numeric_gt, NumericGetDatum(number),
											DirectFunctionCall1(numeric_uminus, NumericGetDatum(limit))));
}

/*
 * The planner sends a normalized set of bounded scalar members as triples
 * (kind, lower bound or scale, upper bound or precision). Check membership
 * on the original frame. In particular, a cast that rounds is not evidence
 * that the source value was a member of the target type.
 */
Datum
pg_gql_scalar_is_typed(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	uint32		mask = PG_GETARG_INT32(1);
	ArrayType  *limits = PG_GETARG_ARRAYTYPE_P(2);
	int			count = ArrayGetNItems(ARR_NDIM(limits), ARR_DIMS(limits));
	const int32 *items = (const int32 *) ARR_DATA_PTR(limits);
	GqlPropertyScalar value;
	Numeric		exact = NULL;
	bool		match = false;

	if (ARR_NDIM(limits) > 1 || ARR_HASNULL(limits) || count % 3 != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("expected GQL type bounds as a flat array of integer triples")));
	gql_decode_property_scalar(frame, &value);
	switch (value.kind)
	{
		case GQL_PROPERTY_BOOL:
			match = (mask & GQL_TYPED_BOOL) != 0;
			break;
		case GQL_PROPERTY_STRING:
			match = (mask & GQL_TYPED_STRING) != 0;
			break;
		case GQL_PROPERTY_FLOAT:
			match = (mask & GQL_TYPED_FLOAT) != 0;
			break;
		case GQL_PROPERTY_INT:
		case GQL_PROPERTY_EXACT:
			match = (mask & GQL_TYPED_DEC) != 0;
			if (!match && (count || (mask & GQL_TYPED_INT)))
			{
				exact = property_as_numeric(&value);
				match = (mask & GQL_TYPED_INT) &&
					DatumGetInt32(DirectFunctionCall1(numeric_min_scale, NumericGetDatum(exact))) == 0;
			}
			break;
	}
	for (int i = 0; i < count && !match; i += 3)
	{
		GqlTypeBounds bound = {items[i], items[i + 1], items[i + 2]};

		if (bound.kind == GQL_BOUND_LENGTH)
			match = value.kind == GQL_PROPERTY_STRING &&
				character_length_matches(value.value.string.characters, bound.lower, bound.upper);
		else if (bound.kind == GQL_BOUND_FLOAT32)
			match = value.kind == GQL_PROPERTY_FLOAT && float32_member(value.value.floating);
		else if (exact != NULL)
			match = gql_type_bounds_match(NumericGetDatum(exact), NUMERICOID, bound);
	}
	PG_FREE_IF_COPY(frame, 0);
	PG_FREE_IF_COPY(limits, 2);
	PG_RETURN_BOOL(match);
}

Datum
pg_gql_check_assignment(PG_FUNCTION_ARGS)
{
	switch (assignment_check_status(fcinfo))
	{
		case ERRCODE_NULL_VALUE_NOT_ALLOWED:
			ereport(ERROR, (errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
							errmsg("NULL is not permitted in this GQL assignment"),
							gql_status_detail(ERRCODE_NULL_VALUE_NOT_ALLOWED)));
			break;
		case GQL_STATUS_INVALID_VALUE_TYPE:
			ereport(ERROR, (errcode(GQL_STATUS_INVALID_VALUE_TYPE),
							errmsg("no compatible GQL assignment target"),
							gql_status_detail(GQL_STATUS_INVALID_VALUE_TYPE)));
			break;
		case GQL_STATUS_INVALID_CONSTRAINT:
			ereport(ERROR, (errcode(GQL_STATUS_INVALID_CONSTRAINT),
							errmsg("the GQL referent does not satisfy the assignment constraint"),
							gql_status_detail(GQL_STATUS_INVALID_CONSTRAINT)));
			break;
		case 0:
			break;
	}
	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

/* PG's non-throwing conversion can round across a range boundary.
 * Check an endpoint against the exact source before accepting it. */
static bool
assignment_float_in_range(Numeric exact, float8 f, bool single)
{
	float8		minimum = single ? FLT_TRUE_MIN : DBL_TRUE_MIN;
	float8		maximum = single ? FLT_MAX : DBL_MAX;
	Numeric		limit;
	int32		order;

	if (!isfinite(f))
		return false;
	if (f != 0 && fabs(f) != minimum && fabs(f) != maximum)
		return true;
	limit = gql_exact_float_numeric(f);
	order = DatumGetInt32(DirectFunctionCall2(numeric_cmp, NumericGetDatum(exact), NumericGetDatum(limit)));
	pfree(limit);
	if (f == 0)
		return order == 0;
	if (fabs(f) == maximum)
		return f > 0 ? order <= 0 : order >= 0;
	return f > 0 ? order >= 0 : order <= 0;
}

/* A decimal can round to a binary64 midpoint between two binary32
 * values. Round once at the destination precision, leaving the original
 * available if this alternative fails (§22.10 GR 4 b). */
static bool
assign_exact_float(Numeric exact, bool single, float8 *result)
{
	if (single)
	{
		ErrorSaveContext escontext = {.type = T_ErrorSaveContext};
		char	   *decimal = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(exact)));
		Datum		value;
		bool		ok = DirectInputFunctionCallSafe(float4in, decimal, InvalidOid, -1,
													(Node *) &escontext, &value);

		pfree(decimal);
		if (!ok)
			return false;
		*result = DatumGetFloat4(value);
	}
	else if (!implicit_binary64(exact, result))
		return false;
	return assignment_float_in_range(exact, *result, single);
}

#include "assignment_scan.h"

static bool
assignment_try_component(bytea *frame, const GqlPropertyScalar *value,
						 const int32_t *words, GqlAssignmentTrial *trial, bool check_only)
{
	GqlAssignmentComponent component = assignment_read_component(words);
	uint32		family = component.family;
	GqlTypeBounds b = component.bounds;

	if (family == GQL_TYPED_BOOL && value->kind == GQL_PROPERTY_BOOL)
	{
		trial->result = frame;
		return true;
	}
	if (family == GQL_TYPED_STRING && value->kind == GQL_PROPERTY_STRING)
	{
		bytea	   *result = b.kind && !check_only ? assign_string(value, b) : frame;

		if (result)
		{
			trial->result = result;
			return true;
		}
		trial->failure = ERRCODE_STRING_DATA_RIGHT_TRUNCATION;
	}
	if (!gql_property_is_numeric(value) ||
		!(family & (GQL_TYPED_INT | GQL_TYPED_DEC | GQL_TYPED_FLOAT)))
		return false;
	if (check_only)
	{
		trial->result = frame;
		return true;
	}
	trial->failure = ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE;
	if (family == GQL_TYPED_FLOAT)
	{
		GqlPropertyScalar result = {.kind = GQL_PROPERTY_FLOAT};
		float8		f;

		if (value->kind == GQL_PROPERTY_EXACT)
		{
			if (!trial->exact)
				trial->exact = property_as_numeric(value);
			if (!assign_exact_float(trial->exact, b.kind == GQL_BOUND_FLOAT32, &f))
				return false;
		}
		else
		{
			f = property_as_float(value, false);
			if (b.kind == GQL_BOUND_FLOAT32)
			{
				/* Check the unrounded value just as for exact inputs. */
				if (!gql_type_bounds_match(Float8GetDatum(f), FLOAT8OID, b))
					return false;
				f = (float4) f;
			}
		}
		result.value.floating = f;
		trial->result = gql_pack_property_scalar(&result);
		return true;
	}
	if (!trial->exact)
		trial->exact = property_as_numeric(value);
	if (!b.kind)
	{
		trial->result = gql_pack_exact_scalar(trial->exact);
		return true;
	}
	if (gql_type_bounds_match(NumericGetDatum(trial->exact), NUMERICOID, b))
	{
		trial->result = gql_pack_exact_scalar(DatumGetNumeric(
			DirectFunctionCall2(numeric_round, NumericGetDatum(trial->exact), Int32GetDatum(b.lower))));
		return true;
	}
	return false;
}

static bytea *
try_assignment(bytea *frame, const int32 *items, int count, int *error, bool check_only)
{
	GqlPropertyScalar value;

	if (!assignment_options_valid(items, count))
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("invalid GQL assignment component")));
	gql_decode_property_scalar(frame, &value);
	return assignment_scan_components(frame, &value, items, count, error, check_only);
}

static void
assignment_failure(int status)
{
	ereport(ERROR, (errcode(status),
					errmsg("%s", status == GQL_STATUS_INVALID_VALUE_TYPE ? "no compatible GQL assignment target" :
						   "value does not fit the declared GQL type"),
					gql_status_detail(status)));
}

Datum
pg_gql_assign_scalar(PG_FUNCTION_ARGS)
{
	ArrayType  *options = PG_GETARG_ARRAYTYPE_P(1);
	int			count = ArrayGetNItems(ARR_NDIM(options), ARR_DIMS(options));
	const int32 *items = (const int32 *) ARR_DATA_PTR(options);
	bytea	   *result;
	int			failure;

	if (ARR_NDIM(options) != 1 || ARR_HASNULL(options) || !count || count % 4)
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("expected GQL assignment candidates as integer quadruples")));
	result = try_assignment(PG_GETARG_BYTEA_PP(0), items, count, &failure, false);
	if (!result)
		assignment_failure(failure);
	PG_RETURN_BYTEA_P(result);
}

/* A union of lists/records must choose one destination for the entire
 * constructor. Each alternative describes the retained width followed by
 * (nullable, option count, scalar quadruples) for each retained leaf. */
Datum
pg_gql_assign_components(PG_FUNCTION_ARGS)
{
	ArrayType  *values = PG_GETARG_ARRAYTYPE_P(0);
	ArrayType  *options = PG_GETARG_ARRAYTYPE_P(1);
	int			count = ArrayGetNItems(ARR_NDIM(options), ARR_DIMS(options));
	const int32 *items = (const int32 *) ARR_DATA_PTR(options);
	Datum	   *input;
	bool	   *nulls;
	Datum	   *output;
	int			width;
	int			first_error = 0;
	int			selected = -1;

	if (ARR_NDIM(options) != 1 || ARR_HASNULL(options) || ARR_NDIM(values) != 1)
		goto invalid;
	deconstruct_array(values, ARR_ELEMTYPE(values), -1, false, TYPALIGN_INT,
					  &input, &nulls, &width);
	output = palloc0_array(Datum, width);
	for (int pos = 0; pos < count;)
	{
		int			keep = items[pos++];
		int			failure = 0;

		if (keep < 1 || keep > width)
			goto invalid;
		/* §22.10 GR 4 b ix checks the discarded suffix before converting. */
		for (int i = keep; i < width; i++)
			if (!nulls[i])
			{
				failure = GQL_STATUS_ARRAY_TRUNCATION;
				break;
			}
		for (int i = 0; i < keep; i++)
		{
			int			nullable;
			int			n;
			GqlAssignmentVisit visit;

			if (count - pos < 2)
				goto invalid;
			nullable = items[pos++];
			n = items[pos++];
			if ((nullable != 0 && nullable != 1) || n < 1 || n > (count - pos) / 4)
				goto invalid;
			visit = assignment_child_visit(selected < 0, false, failure);
			if (visit.active)
			{
				if (nulls[i])
				{
					if (!nullable && !failure)
						failure = ERRCODE_NULL_VALUE_NOT_ALLOWED;
				}
				else
					output[i] = PointerGetDatum(try_assignment(DatumGetByteaPP(input[i]),
															   items + pos, 4 * n, &failure, visit.check_only));
			}
			pos += 4 * n;
		}
		if (selected < 0 && !failure)
			selected = keep;
		first_error = assignment_first_diagnostic(first_error, failure);
	}
	if (selected >= 0)
	{
		int			lower = 1;

		PG_RETURN_ARRAYTYPE_P(construct_md_array(output, nulls, 1, &selected, &lower,
												 ARR_ELEMTYPE(values), -1, false, TYPALIGN_INT));
	}
	if (first_error)
		assignment_failure(first_error);
invalid:
	ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					errmsg("invalid GQL constructor assignment candidates")));
	PG_RETURN_NULL();
}

#include "assignment_leaf.h"

#include "assignment_site.h"

Datum
pg_gql_assign_tree(PG_FUNCTION_ARGS)
{
	ArrayType  *values = PG_GETARG_ARRAYTYPE_P(0);
	ArrayType  *program = PG_GETARG_ARRAYTYPE_P(1);
	AssignmentTree tree = {0};
	TupleDesc	desc;
	Datum		result[2];
	Datum	   *converted;
	Datum	   *tags;
	bool	   *empty;
	bool		nulls[2] = {false, false};
	int			lower = 1;
	int			status;

	if (!assignment_input_shape(values, program) ||
		get_call_result_type(fcinfo, NULL, &desc) != TYPEFUNC_COMPOSITE)
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("invalid GQL constructor assignment arrays")));
	assignment_read_inputs(&tree, values, program);
	converted = palloc0_array(Datum, tree.width);
	empty = palloc_array(bool, tree.width);
	memset(empty, true, tree.width * sizeof(bool));
	tags = palloc0_array(Datum, tree.width);
	assignment_set_output_slots(&tree, converted, empty, tags);
	status = assign_site(&tree, true, false);
	if (tree.next != tree.end)
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("unexpected trailing GQL constructor assignment data")));
	if (status)
		assignment_failure(status);
	result[0] = PointerGetDatum(construct_md_array(tree.converted, tree.empty, 1, &tree.width, &lower,
												 ARR_ELEMTYPE(values), -1, false, TYPALIGN_INT));
	result[1] = PointerGetDatum(construct_array(tree.tags, tree.width, INT4OID, 4, true, TYPALIGN_INT));
	PG_RETURN_DATUM(HeapTupleGetDatum(heap_form_tuple(desc, result, nulls)));
}

Datum
pg_gql_check_type_bounds(PG_FUNCTION_ARGS)
{
	GqlTypeBounds bounds;
	Oid			type = get_fn_expr_argtype(fcinfo->flinfo, 0);
	bool		match = false;

	if (PG_NARGS() == 2)
	{
		ArrayType  *options = PG_GETARG_ARRAYTYPE_P(1);
		int			count = ArrayGetNItems(ARR_NDIM(options), ARR_DIMS(options));
		const int32 *items = (const int32 *) ARR_DATA_PTR(options);

		if (ARR_NDIM(options) != 1 || ARR_HASNULL(options) || !count || count % 3)
			ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
							errmsg("expected nonempty GQL assignment bounds as integer triples")));
		bounds = (GqlTypeBounds) {items[0], items[1], items[2]};
		for (int i = 0; i < count; i += 3)
		{
			GqlTypeBounds option = {items[i], items[i + 1], items[i + 2]};

			if (type == BYTEAOID && option.kind)
			{
				bytea	   *result = assign_bytes(PG_GETARG_BYTEA_PP(0), option);

				if (result)
					PG_RETURN_BYTEA_P(result);
				continue;
			}
			if (!option.kind || gql_type_bounds_match(PG_GETARG_DATUM(0), type, option))
			{
				bounds = option;
				match = true;
				break;
			}
		}
		PG_FREE_IF_COPY(options, 1);
	}
	else
	{
		bounds = (GqlTypeBounds) {PG_GETARG_INT32(1), PG_GETARG_INT32(2), PG_GETARG_INT32(3)};
		match = gql_type_bounds_match(PG_GETARG_DATUM(0), type, bounds);
	}
	if (!match)
		assignment_failure(bounds.kind == GQL_BOUND_LENGTH ? ERRCODE_STRING_DATA_RIGHT_TRUNCATION :
						   ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE);
	/* Validation above has already ruled out discarding significant digits. */
	if (type == NUMERICOID && (bounds.kind == GQL_BOUND_DECIMAL ||
							   bounds.kind == GQL_BOUND_UNSIGNED_DECIMAL ||
							   bounds.kind == GQL_BOUND_SIGNED || bounds.kind == GQL_BOUND_UNSIGNED))
		PG_RETURN_DATUM(DirectFunctionCall2(numeric_round, PG_GETARG_DATUM(0),
										  Int32GetDatum(bounds.lower)));
	if (bounds.kind == GQL_BOUND_FLOAT32)
		PG_RETURN_FLOAT8((float4) PG_GETARG_FLOAT8(0));
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

Datum
pg_gql_property_satisfies(PG_FUNCTION_ARGS)
{
	Oid			type;
	Jsonb	   *value;
	GqlPropertyStatus status;
	Datum		converted = (Datum) 0;

	if (PG_ARGISNULL(1) || PG_ARGISNULL(2))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("property constraint type and required flag must not be null")));
	type = PG_GETARG_OID(1);
	if (gql_property_sql_type(type) == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("property constraints support boolean, integer, bigint, numeric, double precision and text")));

	value = PG_ARGISNULL(0) ? NULL : PG_GETARG_JSONB_P(0);
	status = convert_property(value, type, PG_NARGS() == 6 ? &converted : NULL, false);
	if (status == GQL_PROPERTY_OK && PG_NARGS() == 6)
	{
		GqlTypeBounds bounds;

		if (PG_ARGISNULL(3) || PG_ARGISNULL(4) || PG_ARGISNULL(5))
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED), errmsg("GQL bounds must not be null")));
		bounds = (GqlTypeBounds) {PG_GETARG_INT32(3), PG_GETARG_INT32(4), PG_GETARG_INT32(5)};
		if (!gql_type_bounds_match(converted, type, bounds))
			status = GQL_PROPERTY_OUT_OF_RANGE;
	}
	if (value != NULL)
		PG_FREE_IF_COPY(value, 0);
	PG_RETURN_BOOL(status == GQL_PROPERTY_OK ||
				   (status == GQL_PROPERTY_NULL && !PG_GETARG_BOOL(2)));
}

static int
compare_float8_asc(const void *a, const void *b)
{
	float8		x = *(const float8 *) a;
	float8		y = *(const float8 *) b;

	return (x > y) - (x < y);
}

Datum
pg_gql_percentile(PG_FUNCTION_ARGS)
{
	ArrayType  *arr;
	float8		p;
	bool		discrete;
	Datum	   *elems;
	bool	   *nulls;
	int			nelems;
	float8	   *vals;
	int			n = 0;
	float8		result;

	if (PG_ARGISNULL(1) || PG_ARGISNULL(2))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("percentile argument must be between 0 and 1")));
	p = PG_GETARG_FLOAT8(1);
	discrete = PG_GETARG_BOOL(2);
	if (isnan(p) || p < 0.0 || p > 1.0)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("percentile argument must be between 0 and 1")));
	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	arr = PG_GETARG_ARRAYTYPE_P(0);
	deconstruct_array(arr, FLOAT8OID, sizeof(float8), FLOAT8PASSBYVAL, TYPALIGN_DOUBLE,
					  &elems, &nulls, &nelems);
	if (nelems <= 0)
	{
		PG_FREE_IF_COPY(arr, 0);
		PG_RETURN_NULL();
	}
	vals = palloc(sizeof(float8) * nelems);
	for (int i = 0; i < nelems; i++)
	{
		if (!nulls[i])
			vals[n++] = DatumGetFloat8(elems[i]);
	}
	pfree(elems);
	pfree(nulls);
	PG_FREE_IF_COPY(arr, 0);
	if (n == 0)
	{
		pfree(vals);
		PG_RETURN_NULL();
	}
	qsort(vals, n, sizeof(float8), compare_float8_asc);
	if (discrete)
	{
		int			idx = p <= 0.0 ? 0 : (int) ceil(p * (double) n) - 1;

		if (idx < 0)
			idx = 0;
		if (idx >= n)
			idx = n - 1;
		result = vals[idx];
	}
	else
	{
		double		pos = p * (double) (n - 1);
		int			lo = (int) floor(pos);
		int			hi = (int) ceil(pos);
		double		frac = pos - (double) lo;

		result = vals[lo] + (float8) (frac * (vals[hi] - vals[lo]));
	}
	pfree(vals);
	PG_RETURN_FLOAT8(result);
}

Datum
pg_gql_bytea_trim(PG_FUNCTION_ARGS)
{
	bytea	   *src = PG_GETARG_BYTEA_PP(0);
	bytea	   *trim_bytes = PG_GETARG_BYTEA_PP(1);
	int32		mode = PG_GETARG_INT32(2);
	const uint8 *s = (const uint8 *) VARDATA_ANY(src);
	int			slen = VARSIZE_ANY_EXHDR(src);
	const uint8 *t = (const uint8 *) VARDATA_ANY(trim_bytes);
	int			tlen = VARSIZE_ANY_EXHDR(trim_bytes);
	int			lo = 0;
	int			hi = slen;
	bytea	   *out;

	if (mode == 0 || mode == 1)
	{
		while (lo < hi)
		{
			bool		found = false;

			for (int i = 0; i < tlen; i++)
			{
				if (s[lo] == t[i])
				{
					found = true;
					break;
				}
			}
			if (!found)
				break;
			lo++;
		}
	}
	if (mode == 0 || mode == 2)
	{
		while (hi > lo)
		{
			bool		found = false;

			for (int i = 0; i < tlen; i++)
			{
				if (s[hi - 1] == t[i])
				{
					found = true;
					break;
				}
			}
			if (!found)
				break;
			hi--;
		}
	}
	out = (bytea *) palloc(VARHDRSZ + (hi - lo));
	SET_VARSIZE(out, VARHDRSZ + (hi - lo));
	if (hi > lo)
		memcpy(VARDATA(out), s + lo, hi - lo);
	PG_RETURN_BYTEA_P(out);
}


