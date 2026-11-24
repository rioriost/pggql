/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "catalog/pg_type_d.h"
#include "fmgr.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/numeric.h"

#include "query.h"

PG_FUNCTION_INFO_V1(pg_gql_cast_property);
PG_FUNCTION_INFO_V1(pg_gql_property_satisfies);

typedef enum GqlPropertyStatus
{
	GQL_PROPERTY_OK,
	GQL_PROPERTY_NULL,
	GQL_PROPERTY_TYPE_MISMATCH,
	GQL_PROPERTY_FRACTIONAL,
	GQL_PROPERTY_OUT_OF_RANGE
} GqlPropertyStatus;

static const struct
{
	Oid			type;
	const char *gql;
	const char *sql;
} property_types[] = {
	{BOOLOID, "BOOLEAN", "bool"},
	{INT4OID, "INTEGER", "int4"},
	{INT8OID, "BIGINT", "int8"},
	{NUMERICOID, "DECIMAL", "numeric"},
	{TEXTOID, "STRING", "text"}
};

Oid
gql_property_type(const char *name)
{
	for (int i = 0; i < lengthof(property_types); i++)
		if (pg_strcasecmp(name, property_types[i].gql) == 0)
			return property_types[i].type;
	return InvalidOid;
}

const char *
gql_property_sql_type(Oid type)
{
	for (int i = 0; i < lengthof(property_types); i++)
		if (type == property_types[i].type)
			return property_types[i].sql;
	return NULL;
}

static GqlPropertyStatus
convert_property(Jsonb *value, Oid type, Datum *result)
{
	JsonbValue	scalar;

	if (value == NULL)
		return GQL_PROPERTY_NULL;
	if (!JsonbExtractScalar(&value->root, &scalar))
		return GQL_PROPERTY_TYPE_MISMATCH;
	if (scalar.type == jbvNull)
		return GQL_PROPERTY_NULL;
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
	if (scalar.type == jbvNumeric)
	{
		Numeric		number = scalar.val.numeric;

		if (type == NUMERICOID)
		{
			if (result != NULL)
				*result = NumericGetDatum(number);
			return GQL_PROPERTY_OK;
		}
		if (type == INT4OID || type == INT8OID)
		{
			Datum		integral = DirectFunctionCall2(numeric_trunc, NumericGetDatum(number), Int32GetDatum(0));
			bool		exact = DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(number), integral));
			bool		overflow = false;

			pfree(DatumGetPointer(integral));
			if (!exact)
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

Datum
gql_cast_property(Jsonb *value, Oid type, bool *isnull)
{
	Datum		result;

	*isnull = false;
	switch (convert_property(value, type, &result))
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
					 errmsg("%s out of range", format_type_be(type))));
			break;
		case GQL_PROPERTY_TYPE_MISMATCH:
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL property value does not have the JSON type required for %s",
							format_type_be(type))));
			break;
	}
	pg_unreachable();
}

Datum
pg_gql_cast_property(PG_FUNCTION_ARGS)
{
	Oid			type = get_fn_expr_rettype(fcinfo->flinfo);
	bool		isnull;
	Datum		result;

	if (gql_property_sql_type(type) == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("unsupported GQL property cast type")));
	result = gql_cast_property(PG_ARGISNULL(0) ? NULL : PG_GETARG_JSONB_P(0), type, &isnull);
	if (isnull)
		PG_RETURN_NULL();
	return result;
}

Datum
pg_gql_property_satisfies(PG_FUNCTION_ARGS)
{
	Oid			type;
	Jsonb	   *value;
	GqlPropertyStatus status;

	if (PG_ARGISNULL(1) || PG_ARGISNULL(2))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("property constraint type and required flag must not be null")));
	type = PG_GETARG_OID(1);
	if (gql_property_sql_type(type) == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("property constraints support boolean, integer, bigint, numeric and text")));

	value = PG_ARGISNULL(0) ? NULL : PG_GETARG_JSONB_P(0);
	status = convert_property(value, type, NULL);
	if (value != NULL)
		PG_FREE_IF_COPY(value, 0);
	PG_RETURN_BOOL(status == GQL_PROPERTY_OK ||
				   (status == GQL_PROPERTY_NULL && !PG_GETARG_BOOL(2)));
}
