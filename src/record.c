/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include <float.h>
#include <math.h>

#include "access/htup_details.h"
#include "catalog/namespace.h"
#include "catalog/pg_type.h"
#include "fmgr.h"
#include "funcapi.h"
#include "mb/pg_wchar.h"
#include "port/pg_bswap.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/syscache.h"

#include "labels.h"
#include "record.h"

StaticAssertDecl(sizeof(float8) == sizeof(uint64) && FLT_RADIX == 2 &&
				 DBL_MANT_DIG == 53 && DBL_MAX_EXP == 1024,
				 "pggql FLOAT property storage requires binary64");

#define GQL_REQUEST_NULL 0x16
#define GQL_REFERENCE_BYTES (1 + 8 + 4 + 4 + 8 + UUID_LEN)

PG_FUNCTION_INFO_V1(pg_gql_property_scalar_in);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_recv);
PG_FUNCTION_INFO_V1(pg_gql_pack_property_scalar);
PG_FUNCTION_INFO_V1(pg_gql_pack_null_parameter);
PG_FUNCTION_INFO_V1(pg_gql_element_reference_kind);
PG_FUNCTION_INFO_V1(pg_gql_unpack_property_scalar);
PG_FUNCTION_INFO_V1(pg_gql_unpack_numeric_scalar);
PG_FUNCTION_INFO_V1(pg_gql_property_scalar_cmp);
PG_FUNCTION_INFO_V1(pg_gql_compare_references);
PG_FUNCTION_INFO_V1(pg_gql_property_map_in);
PG_FUNCTION_INFO_V1(pg_gql_property_map_recv);
PG_FUNCTION_INFO_V1(pg_gql_pack_property_map);
PG_FUNCTION_INFO_V1(pg_gql_property_map_cardinality);
PG_FUNCTION_INFO_V1(pg_gql_property_map_has_key);
PG_FUNCTION_INFO_V1(pg_gql_merge_property_maps);
PG_FUNCTION_INFO_V1(pg_gql_apply_property_maps);
PG_FUNCTION_INFO_V1(pg_gql_get_property_scalar);

Oid
gql_type_oid(const char *name)
{
	Oid			type = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
									   CStringGetDatum(name),
									   ObjectIdGetDatum(get_namespace_oid("gql", false)));

	if (!OidIsValid(type))
		elog(ERROR, "gql.%s type is missing", name);
	return type;
}

int
gql_property_string_length(const char *data, Size size)
{
	int			length = 0;

	if (size > (Size) GQL_MAX_STRING_CHARS * 4)
		return GQL_MAX_STRING_CHARS + 1;
	while (size != 0)
	{
		unsigned char first = (unsigned char) *data;
		int			width = 1;

		/* ASCII includes U+0000, which PostgreSQL text and JSONB cannot store. */
		if (first >= 0x80)
		{
			width = pg_encoding_verifymbchar(PG_UTF8, data, Min(size, 4));
			if (width < 0)
				return -1;
		}
		data += width;
		size -= width;
		length++;
	}
	return length;
}

static bool
exact_scalar_digit(char c)
{
	return c >= '0' && c <= '9';
}

static bool
valid_exact_scalar(const char *data, Size size)
{
	/* The unconstrained PostgreSQL numeric bounds, in decimal digits. */
	const Size max_integer = 131072;
	const Size max_scale = GQL_MAX_EXACT_SCALE;
	const char *end = data + size;
	const char *start;

	if (size == 0 || size > max_integer + max_scale + 2)
		return false;
	if (*data == '-')
		data++;
	start = data;
	while (data < end && exact_scalar_digit(*data))
		data++;
	if (data == start || data - start > max_integer ||
		(*start == '0' && data - start != 1))
		return false;
	if (data == end)
		return true;
	if (*data++ != '.' || data == end || end - data > max_scale)
		return false;
	while (data < end && exact_scalar_digit(*data))
		data++;
	return data == end;
}

bytea *
gql_pack_property_scalar(const GqlPropertyScalar *scalar)
{
	Size		size;
	bytea	   *result;
	char	   *payload;

	switch (scalar->kind)
	{
		case GQL_PROPERTY_BOOL:
			size = 1;
			break;
		case GQL_PROPERTY_INT:
			size = sizeof(uint32);
			break;
		case GQL_PROPERTY_FLOAT:
			if (!isfinite(scalar->value.floating))
				ereport(ERROR,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("GQL FLOAT property must be finite")));
			size = sizeof(uint64);
			break;
		case GQL_PROPERTY_STRING:
			{
				int			length;

				size = scalar->value.string.length;
				length = gql_property_string_length(scalar->value.string.bytes, size);
				if (length < 0)
					ereport(ERROR,
							(errcode(ERRCODE_CHARACTER_NOT_IN_REPERTOIRE),
							 errmsg("GQL string property is not valid UTF-8")));
				if (length > GQL_MAX_STRING_CHARS)
					ereport(ERROR,
							(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
							 errmsg("GQL string property exceeds %d characters", GQL_MAX_STRING_CHARS)));
				break;
			}
		case GQL_PROPERTY_EXACT:
			size = scalar->value.exact.length;
			Assert(valid_exact_scalar(scalar->value.exact.bytes, size));
			break;
		default:
			elog(ERROR, "unsupported GQL property scalar kind: %d", scalar->kind);
	}
	result = palloc(VARHDRSZ + 1 + size);
	SET_VARSIZE(result, VARHDRSZ + 1 + size);
	*VARDATA(result) = scalar->kind;
	payload = VARDATA(result) + 1;
	switch (scalar->kind)
	{
		case GQL_PROPERTY_BOOL:
			*payload = scalar->value.boolean ? 1 : 0;
			break;
		case GQL_PROPERTY_INT:
		{
			uint32		bits = pg_hton32((uint32) scalar->value.integer);

			memcpy(payload, &bits, sizeof(bits));
			break;
		}
		case GQL_PROPERTY_FLOAT:
		{
			uint64		bits;

			memcpy(&bits, &scalar->value.floating, sizeof(bits));
			bits = pg_hton64(bits);
			memcpy(payload, &bits, sizeof(bits));
			break;
		}
		case GQL_PROPERTY_STRING:
			if (size != 0)
				memcpy(payload, scalar->value.string.bytes, size);
			break;
		case GQL_PROPERTY_EXACT:
			memcpy(payload, scalar->value.exact.bytes, size);
			break;
	}
	return result;
}

bool
gql_property_scalar_view(const char *data, Size size, GqlPropertyScalar *result)
{
	GqlPropertyScalar scalar;

	if (data == NULL || size == 0)
		return false;
	scalar.kind = (unsigned char) *data++;
	size--;
	switch (scalar.kind)
	{
		case GQL_PROPERTY_BOOL:
			if (size != 1 || (data[0] != 0 && data[0] != 1))
				return false;
			scalar.value.boolean = data[0] != 0;
			break;
		case GQL_PROPERTY_INT:
		{
			uint32		bits;

			if (size != sizeof(bits))
				return false;
			memcpy(&bits, data, sizeof(bits));
			bits = pg_ntoh32(bits);
			memcpy(&scalar.value.integer, &bits, sizeof(bits));
			break;
		}
		case GQL_PROPERTY_FLOAT:
		{
			uint64		bits;

			if (size != sizeof(bits))
				return false;
			memcpy(&bits, data, sizeof(bits));
			bits = pg_ntoh64(bits);
			memcpy(&scalar.value.floating, &bits, sizeof(bits));
			if (!isfinite(scalar.value.floating))
				return false;
			break;
		}
		case GQL_PROPERTY_STRING:
			{
				int			length = gql_property_string_length(data, size);

				if (length < 0 || length > GQL_MAX_STRING_CHARS)
					return false;
				scalar.value.string.bytes = data;
				scalar.value.string.length = size;
				scalar.value.string.characters = length;
				break;
			}
		case GQL_PROPERTY_EXACT:
			if (!valid_exact_scalar(data, size))
				return false;
			scalar.value.exact.bytes = data;
			scalar.value.exact.length = size;
			break;
		default:
			return false;
	}
	*result = scalar;
	return true;
}

bool
gql_request_null_view(const bytea *frame, uint8 *kind, int *scale)
{
	const unsigned char *data = (const unsigned char *) VARDATA_ANY(frame);
	int			digits;

	if (VARSIZE_ANY_EXHDR(frame) != 4 || data[0] != GQL_REQUEST_NULL)
		return false;
	digits = ((int) data[2] << 8) | data[3];
	switch (data[1])
	{
		case GQL_PROPERTY_BOOL:
		case GQL_PROPERTY_INT:
		case GQL_PROPERTY_FLOAT:
		case GQL_PROPERTY_STRING:
		case GQL_REQUEST_NODE:
		case GQL_REQUEST_EDGE:
			if (digits != 0)
				return false;
			break;
		case GQL_PROPERTY_EXACT:
			if (digits > GQL_MAX_EXACT_SCALE)
				return false;
			break;
		default:
			return false;
	}
	*kind = data[1];
	*scale = digits;
	return true;
}

bool
gql_element_reference_view(const bytea *frame, GqlElementReference *reference)
{
	const char *data = VARDATA_ANY(frame);
	uint64		system;
	uint32		database;
	uint32		graph;
	uint64		id;

	if (VARSIZE_ANY_EXHDR(frame) != GQL_REFERENCE_BYTES ||
		(*data != GQL_REQUEST_NODE && *data != GQL_REQUEST_EDGE))
		return false;
	memcpy(&system, data + 1, sizeof(system));
	memcpy(&database, data + 9, sizeof(database));
	memcpy(&graph, data + 13, sizeof(graph));
	memcpy(&id, data + 17, sizeof(id));
	reference->system = pg_ntoh64(system);
	reference->database = pg_ntoh32(database);
	reference->graph = pg_ntoh32(graph);
	id = pg_ntoh64(id);
	if (reference->system == 0 || !OidIsValid(reference->database) ||
		!OidIsValid(reference->graph) || id == 0 || id > PG_INT64_MAX)
		return false;
	reference->id = (int64) id;
	reference->node = *data == GQL_REQUEST_NODE;
	memcpy(reference->incarnation.data, data + 25, UUID_LEN);
	return true;
}

bytea *
gql_pack_element_reference(const GqlElementReference *reference)
{
	bytea	   *frame = palloc(VARHDRSZ + GQL_REFERENCE_BYTES);
	char	   *data = VARDATA(frame);
	uint64		system = pg_hton64(reference->system);
	uint32		database = pg_hton32(reference->database);
	uint32		graph = pg_hton32(reference->graph);
	uint64		id = pg_hton64(reference->id);

	SET_VARSIZE(frame, VARHDRSZ + GQL_REFERENCE_BYTES);
	*data = reference->node ? GQL_REQUEST_NODE : GQL_REQUEST_EDGE;
	memcpy(data + 1, &system, sizeof(system));
	memcpy(data + 9, &database, sizeof(database));
	memcpy(data + 13, &graph, sizeof(graph));
	memcpy(data + 17, &id, sizeof(id));
	memcpy(data + 25, reference->incarnation.data, UUID_LEN);
	return frame;
}

Datum
pg_gql_element_reference_kind(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlElementReference reference;
	char		kind = gql_element_reference_view(frame, &reference) ?
		(reference.node ? 'n' : 'e') : '\0';

	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_CHAR(kind);
}

void
gql_decode_property_scalar(const bytea *frame, GqlPropertyScalar *scalar)
{
	uint8		kind;
	int			scale;
	GqlElementReference reference;

	if (gql_request_null_view(frame, &kind, &scale))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("a typed GQL NULL parameter is not a property scalar value")));
	if (gql_element_reference_view(frame, &reference))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("a GQL element reference is not a property scalar value")));
	if (!gql_property_scalar_view(VARDATA_ANY(frame), VARSIZE_ANY_EXHDR(frame), scalar))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
				 errmsg("invalid GQL property scalar frame")));
}

Datum
pg_gql_pack_null_parameter(PG_FUNCTION_ARGS)
{
	uint8		kind;
	int			scale;
	bytea	   *frame;
	unsigned char *data;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("GQL NULL parameter type and scale must not be null")));
	switch (PG_GETARG_OID(0))
	{
		case BOOLOID:
			kind = GQL_PROPERTY_BOOL;
			break;
		case INT4OID:
			kind = GQL_PROPERTY_INT;
			break;
		case FLOAT8OID:
			kind = GQL_PROPERTY_FLOAT;
			break;
		case TEXTOID:
			kind = GQL_PROPERTY_STRING;
			break;
		case NUMERICOID:
			kind = GQL_PROPERTY_EXACT;
			break;
		default:
			if (PG_GETARG_OID(0) == gql_type_oid("node_reference"))
				kind = GQL_REQUEST_NODE;
			else if (PG_GETARG_OID(0) == gql_type_oid("edge_reference"))
				kind = GQL_REQUEST_EDGE;
			else
				ereport(ERROR,
						(errcode(ERRCODE_DATATYPE_MISMATCH),
						 errmsg("unsupported GQL NULL parameter type %s", format_type_be(PG_GETARG_OID(0))),
						 errhint("Use boolean, integer, double precision, text, numeric, gql.node_reference, or gql.edge_reference.")));
	}
	scale = PG_GETARG_INT32(1);
	if (scale < 0 || scale > GQL_MAX_EXACT_SCALE ||
		(scale != 0 && kind != GQL_PROPERTY_EXACT))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL NULL parameter scale must be 0 outside numeric, or 0 to %d for numeric",
						GQL_MAX_EXACT_SCALE)));
	frame = palloc(VARHDRSZ + 4);
	SET_VARSIZE(frame, VARHDRSZ + 4);
	data = (unsigned char *) VARDATA(frame);
	data[0] = GQL_REQUEST_NULL;
	data[1] = kind;
	data[2] = scale >> 8;
	data[3] = scale & 0xFF;
	PG_RETURN_BYTEA_P(frame);
}

bytea *
gql_pack_exact_scalar(Numeric number)
{
	GqlPropertyScalar scalar = {.kind = GQL_PROPERTY_EXACT};
	char	   *spelling;
	bytea	   *result;

	if (numeric_is_nan(number) || numeric_is_inf(number))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("GQL exact scalar must be finite")));
	spelling = DatumGetCString(DirectFunctionCall1(numeric_out, NumericGetDatum(number)));
	scalar.value.exact.bytes = spelling;
	scalar.value.exact.length = strlen(spelling);
	result = gql_pack_property_scalar(&scalar);
	pfree(spelling);
	return result;
}

Numeric
gql_exact_scalar_numeric(const GqlPropertyScalar *scalar)
{
	char	   *spelling;
	Numeric		result;

	Assert(scalar->kind == GQL_PROPERTY_EXACT);
	spelling = pnstrdup(scalar->value.exact.bytes, scalar->value.exact.length);
	result = DatumGetNumeric(DirectFunctionCall3(numeric_in, CStringGetDatum(spelling),
												ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1)));
	pfree(spelling);
	return result;
}

int
gql_compare_property_strings(const GqlPropertyScalar *left, const char *right, Size length)
{
	Size		left_length = left->value.string.length;
	int			order = memcmp(left->value.string.bytes, right, Min(left_length, length));

	if (order != 0)
		return order;
	return (left_length > length) - (left_length < length);
}

int
gql_compare_element_references(const bytea *a, const bytea *b)
{
	GqlElementReference ref;

	if (!gql_element_reference_view(a, &ref) || !gql_element_reference_view(b, &ref) ||
		*VARDATA_ANY(a) != *VARDATA_ANY(b))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL reference comparison requires two element references of the same kind")));
	return memcmp(VARDATA_ANY(a), VARDATA_ANY(b), GQL_REFERENCE_BYTES);
}

Datum
pg_gql_compare_references(PG_FUNCTION_ARGS)
{
	bytea	   *a;
	bytea	   *b;
	int			order;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		PG_RETURN_NULL();
	a = PG_GETARG_BYTEA_PP(0);
	b = PG_GETARG_BYTEA_PP(1);
	order = gql_compare_element_references(a, b);
	PG_FREE_IF_COPY(a, 0);
	PG_FREE_IF_COPY(b, 1);
	PG_RETURN_INT32(order);
}

Datum
pg_gql_property_scalar_cmp(PG_FUNCTION_ARGS)
{
	bytea	   *a = PG_GETARG_BYTEA_PP(0);
	bytea	   *b = PG_GETARG_BYTEA_PP(1);
	GqlPropertyScalar left;
	GqlPropertyScalar right;
	GqlElementReference ref;
	bool		left_ref = gql_element_reference_view(a, &ref);
	bool		right_ref = gql_element_reference_view(b, &ref);
	int			order;

	if (left_ref || right_ref)
	{
		if (!left_ref)
			gql_decode_property_scalar(a, &left);
		if (!right_ref)
			gql_decode_property_scalar(b, &right);
		order = left_ref && right_ref ?
			memcmp(VARDATA_ANY(a), VARDATA_ANY(b), GQL_REFERENCE_BYTES) :
			(left_ref ? 1 : -1);
		PG_FREE_IF_COPY(a, 0);
		PG_FREE_IF_COPY(b, 1);
		PG_RETURN_INT32(order);
	}
	gql_decode_property_scalar(a, &left);
	gql_decode_property_scalar(b, &right);
	/* SQL needs a total order; GQL comparisons check operand compatibility separately. */
	if (gql_property_is_numeric(&left) && gql_property_is_numeric(&right))
		order = gql_compare_property_numbers(&left, &right);
	else if (left.kind != right.kind)
	{
		int			left_rank = gql_property_is_numeric(&left) ? GQL_PROPERTY_INT : (int) left.kind;
		int			right_rank = gql_property_is_numeric(&right) ? GQL_PROPERTY_INT : (int) right.kind;

		order = left_rank - right_rank;
	}
	else
		switch (left.kind)
		{
			case GQL_PROPERTY_BOOL:
				order = (int) left.value.boolean - (int) right.value.boolean;
				break;
			case GQL_PROPERTY_STRING:
				order = gql_compare_property_strings(&left, right.value.string.bytes,
													 right.value.string.length);
				break;
			default:
				pg_unreachable();
		}
	PG_FREE_IF_COPY(a, 0);
	PG_FREE_IF_COPY(b, 1);
	PG_RETURN_INT32(order);
}

static void
validate_property_scalar_input(const bytea *frame)
{
	GqlPropertyScalar scalar;
	uint8		kind;
	int			scale;
	GqlElementReference reference;

	if (!gql_request_null_view(frame, &kind, &scale) &&
		!gql_element_reference_view(frame, &reference))
		gql_decode_property_scalar(frame, &scalar);
}

Datum
pg_gql_property_scalar_in(PG_FUNCTION_ARGS)
{
	bytea	   *frame = DatumGetByteaP(DirectFunctionCall1(byteain, PG_GETARG_DATUM(0)));

	validate_property_scalar_input(frame);
	PG_RETURN_BYTEA_P(frame);
}

Datum
pg_gql_property_scalar_recv(PG_FUNCTION_ARGS)
{
	bytea	   *frame = DatumGetByteaP(DirectFunctionCall1(bytearecv, PG_GETARG_DATUM(0)));

	validate_property_scalar_input(frame);
	PG_RETURN_BYTEA_P(frame);
}

Datum
pg_gql_pack_property_scalar(PG_FUNCTION_ARGS)
{
	GqlPropertyScalar scalar;
	bytea	   *string = NULL;
	bytea	   *frame;

	switch (get_fn_expr_argtype(fcinfo->flinfo, 0))
	{
		case BOOLOID:
			scalar.kind = GQL_PROPERTY_BOOL;
			scalar.value.boolean = PG_GETARG_BOOL(0);
			break;
		case INT4OID:
			scalar.kind = GQL_PROPERTY_INT;
			scalar.value.integer = PG_GETARG_INT32(0);
			break;
		case INT8OID:
		{
			int64		integer = PG_GETARG_INT64(0);

			if (integer > PG_INT32_MIN && integer <= PG_INT32_MAX)
			{
				scalar.kind = GQL_PROPERTY_INT;
				scalar.value.integer = (int32) integer;
				break;
			}
			else
			{
				Numeric		number = int64_to_numeric(integer);

				frame = gql_pack_exact_scalar(number);
				pfree(number);
				PG_RETURN_BYTEA_P(frame);
			}
		}
		case FLOAT8OID:
			scalar.kind = GQL_PROPERTY_FLOAT;
			scalar.value.floating = PG_GETARG_FLOAT8(0);
			break;
		case NUMERICOID:
		{
			Numeric		number = PG_GETARG_NUMERIC(0);

			frame = gql_pack_exact_scalar(number);
			PG_FREE_IF_COPY(number, 0);
			PG_RETURN_BYTEA_P(frame);
		}
		case BYTEAOID:
			string = PG_GETARG_BYTEA_PP(0);
			scalar.kind = GQL_PROPERTY_STRING;
			scalar.value.string.bytes = VARDATA_ANY(string);
			scalar.value.string.length = VARSIZE_ANY_EXHDR(string);
			break;
		default:
			elog(ERROR, "unsupported SQL input for a GQL property scalar");
	}
	frame = gql_pack_property_scalar(&scalar);
	if (string != NULL)
		PG_FREE_IF_COPY(string, 0);
	PG_RETURN_BYTEA_P(frame);
}

Datum
pg_gql_unpack_property_scalar(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar scalar;
	TupleDesc	desc;
	Datum		values[4] = {0};
	bool		nulls[4] = {true, true, true, true};
	bytea	   *string = NULL;
	HeapTuple	tuple;

	gql_decode_property_scalar(frame, &scalar);
	if (get_call_result_type(fcinfo, NULL, &desc) != TYPEFUNC_COMPOSITE ||
		desc->natts != lengthof(values) ||
		TupleDescAttr(desc, 0)->atttypid != BOOLOID ||
		TupleDescAttr(desc, 1)->atttypid != INT4OID ||
		TupleDescAttr(desc, 2)->atttypid != FLOAT8OID ||
		TupleDescAttr(desc, 3)->atttypid != BYTEAOID)
		elog(ERROR, "GQL property scalar requires (boolean, integer, float8, bytea) output");
	switch (scalar.kind)
	{
		case GQL_PROPERTY_BOOL:
			values[0] = BoolGetDatum(scalar.value.boolean);
			nulls[0] = false;
			break;
		case GQL_PROPERTY_INT:
			values[1] = Int32GetDatum(scalar.value.integer);
			nulls[1] = false;
			break;
		case GQL_PROPERTY_FLOAT:
			values[2] = Float8GetDatum(scalar.value.floating);
			nulls[2] = false;
			break;
		case GQL_PROPERTY_STRING:
			string = palloc(VARHDRSZ + scalar.value.string.length);
			SET_VARSIZE(string, VARHDRSZ + scalar.value.string.length);
			memcpy(VARDATA(string), scalar.value.string.bytes, scalar.value.string.length);
			values[3] = PointerGetDatum(string);
			nulls[3] = false;
			break;
		case GQL_PROPERTY_EXACT:
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("a GQL exact numeric scalar outside 32-bit integer cannot be unpacked by unpack_property_scalar"),
					 errhint("Use gql.unpack_numeric_scalar to extract its numeric value.")));
			break;
	}
	tuple = heap_form_tuple(BlessTupleDesc(desc), values, nulls);
	if (string != NULL)
		pfree(string);
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_DATUM(HeapTupleGetDatum(tuple));
}

Datum
pg_gql_unpack_numeric_scalar(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	GqlPropertyScalar scalar;
	TupleDesc	desc;
	Datum		values[2] = {0};
	bool		nulls[2] = {true, true};
	Numeric		exact = NULL;
	HeapTuple	tuple;

	gql_decode_property_scalar(frame, &scalar);
	if (get_call_result_type(fcinfo, NULL, &desc) != TYPEFUNC_COMPOSITE ||
		desc->natts != lengthof(values) ||
		TupleDescAttr(desc, 0)->atttypid != NUMERICOID ||
		TupleDescAttr(desc, 1)->atttypid != FLOAT8OID)
		elog(ERROR, "GQL numeric scalar requires (numeric, float8) output");
	if (scalar.kind == GQL_PROPERTY_FLOAT)
	{
		values[1] = Float8GetDatum(scalar.value.floating);
		nulls[1] = false;
	}
	else
	{
		if (scalar.kind == GQL_PROPERTY_EXACT)
			exact = gql_exact_scalar_numeric(&scalar);
		else if (scalar.kind == GQL_PROPERTY_INT)
			exact = int64_to_numeric(scalar.value.integer);
		else
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL scalar is not numeric")));
		values[0] = NumericGetDatum(exact);
		nulls[0] = false;
	}
	tuple = heap_form_tuple(BlessTupleDesc(desc), values, nulls);
	if (exact != NULL)
		pfree(exact);
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_DATUM(HeapTupleGetDatum(tuple));
}

static Size
property_map_header_size(uint32 count)
{
	return 1 + sizeof(uint32) + (Size) count * sizeof(uint32);
}

#define GQL_PROPERTY_MAP_V1 1
#define GQL_PROPERTY_MAP_V2 2
#define GQL_PROPERTY_MAP_MAX_BYTES (16 * 1024 * 1024)
#define GQL_PROPERTY_MAP_MIN_ENTRY_BYTES (2 * sizeof(uint32) + 2)

static const char property_map_null = '\0';

typedef struct GqlMapEntry
{
	const char *name;
	Size		name_size;
	const char *value;
	Size		value_size;
} GqlMapEntry;

static uint32
map_uint32(const char *data)
{
	uint32		word;

	memcpy(&word, data, sizeof(word));
	return pg_ntoh32(word);
}

static void
map_write_uint32(char *data, uint32 word)
{
	word = pg_hton32(word);
	memcpy(data, &word, sizeof(word));
}

static int
compare_map_names(const void *a, const void *b)
{
	const GqlMapEntry *left = a;
	const GqlMapEntry *right = b;
	int			order = memcmp(left->name, right->name, Min(left->name_size, right->name_size));

	if (order != 0)
		return order;
	return (left->name_size > right->name_size) - (left->name_size < right->name_size);
}

static bool
valid_map_name(const GqlMapEntry *entry)
{
	int			characters;

	if (entry->name_size == 0 || entry->name_size >= GQL_IDENTIFIER_BUFSIZE ||
		memchr(entry->name, '\0', entry->name_size) != NULL)
		return false;
	characters = gql_property_string_length(entry->name, entry->name_size);
	return characters > 0 && characters <= GQL_MAX_IDENTIFIER_CHARS &&
		!gql_identifier_has_forbidden_chars(entry->name, entry->name_size, PG_UTF8);
}

static bool
map_count(const char *data, Size size, uint32 *count)
{
	if (size < property_map_header_size(0) ||
		size > GQL_PROPERTY_MAP_MAX_BYTES ||
		(data[0] != GQL_PROPERTY_MAP_V1 && data[0] != GQL_PROPERTY_MAP_V2))
		return false;
	*count = map_uint32(data + 1);
	return *count == 0 ? size == property_map_header_size(0) :
		*count <= (size - property_map_header_size(0)) /
		GQL_PROPERTY_MAP_MIN_ENTRY_BYTES;
}

static bool
map_entry(const char *data, Size size, uint32 count, uint32 index, GqlMapEntry *entry)
{
	Size		header = property_map_header_size(count);
	Size		start = map_uint32(data + property_map_header_size(index));
	Size		end = index + 1 < count ?
		map_uint32(data + property_map_header_size(index + 1)) : size;

	if ((index == 0 ? start != header : start < header) ||
		end > size || end <= start || end - start <= sizeof(uint32))
		return false;
	entry->name_size = map_uint32(data + start);
	if (entry->name_size == 0 || entry->name_size >= end - start - sizeof(uint32))
		return false;
	entry->name = data + start + sizeof(uint32);
	entry->value = entry->name + entry->name_size;
	entry->value_size = end - start - sizeof(uint32) - entry->name_size;
	return true;
}

static bool
map_entry_is_null(const GqlMapEntry *entry)
{
	return entry->value_size == 1 && entry->value[0] == property_map_null;
}

static void
invalid_property_map(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
			 errmsg("invalid GQL property map frame")));
}

static __attribute__((unused)) void
validate_property_map(const bytea *frame) // lgtm[cpp/unused-static-function]
{
	const char *data = VARDATA_ANY(frame);
	Size		size = VARSIZE_ANY_EXHDR(frame);
	uint32		count;
	GqlMapEntry previous = {0};
	bool		has_null = false;

	if (!map_count(data, size, &count))
		invalid_property_map();
	for (uint32 i = 0; i < count; i++)
	{
		GqlMapEntry entry;
		GqlPropertyScalar scalar;

		if (!map_entry(data, size, count, i, &entry) || !valid_map_name(&entry) ||
			(i != 0 && compare_map_names(&previous, &entry) >= 0))
			invalid_property_map();
		if (map_entry_is_null(&entry))
			has_null = true;
		else if (!gql_property_scalar_view(entry.value, entry.value_size, &scalar))
			invalid_property_map();
		previous = entry;
	}
	if (has_null != (data[0] == GQL_PROPERTY_MAP_V2))
		invalid_property_map();
}

Datum
pg_gql_property_map_in(PG_FUNCTION_ARGS)
{
	bytea	   *frame = DatumGetByteaP(DirectFunctionCall1(byteain, PG_GETARG_DATUM(0)));

	validate_property_map(frame);
	PG_RETURN_BYTEA_P(frame);
}

Datum
pg_gql_property_map_recv(PG_FUNCTION_ARGS)
{
	bytea	   *frame = DatumGetByteaP(DirectFunctionCall1(bytearecv, PG_GETARG_DATUM(0)));

	validate_property_map(frame);
	PG_RETURN_BYTEA_P(frame);
}

static bytea *
pack_map_entries(const GqlMapEntry *entries, int count, Size size, bool has_null)
{
	bytea	   *frame;
	char	   *data;
	char	   *cursor;

	frame = palloc(VARHDRSZ + size);
	SET_VARSIZE(frame, VARHDRSZ + size);
	data = VARDATA(frame);
	/* Only v2 permits the map-specific NULL tag in place of a scalar. */
	data[0] = has_null ? GQL_PROPERTY_MAP_V2 : GQL_PROPERTY_MAP_V1;
	map_write_uint32(data + 1, count);
	cursor = data + property_map_header_size(count);
	for (int i = 0; i < count; i++)
	{
		const GqlMapEntry *entry = &entries[i];

		map_write_uint32(data + property_map_header_size(i), cursor - data);
		map_write_uint32(cursor, entry->name_size);
		cursor += sizeof(uint32);
		memcpy(cursor, entry->name, entry->name_size);
		cursor += entry->name_size;
		memcpy(cursor, entry->value, entry->value_size);
		cursor += entry->value_size;
	}
	Assert(cursor == data + size);
	return frame;
}

/* Merge two sorted maps. Updates replace equal names. Copy scalar frames
 * directly so that unrelated keys, NULL entries and numeric tags survive. */
static bytea *
merge_property_maps(bytea *base, bytea *changes, bool remove)
{
	const char *data[] = {VARDATA_ANY(base), VARDATA_ANY(changes)};
	Size		len[] = {VARSIZE_ANY_EXHDR(base), VARSIZE_ANY_EXHDR(changes)};
	uint32		n[2];
	uint32		pos[2] = {0, 0};
	GqlMapEntry *entries;
	int			count = 0;
	bool		has_null = false;
	Size		size = property_map_header_size(0);
	bytea	   *result;

	for (int i = 0; i < 2; i++)
		if (!map_count(data[i], len[i], &n[i]))
			invalid_property_map();
	entries = palloc_array(GqlMapEntry, n[0] + n[1]);
	while (pos[0] < n[0] || pos[1] < n[1])
	{
		GqlMapEntry entry[2];
		int			order;
		Size		needed;

		for (int i = 0; i < 2; i++)
			if (pos[i] < n[i] && !map_entry(data[i], len[i], n[i], pos[i], &entry[i]))
				invalid_property_map();
		order = pos[0] == n[0] ? 1 : pos[1] == n[1] ? -1 : compare_map_names(&entry[0], &entry[1]);
		/* REMOVE is idempotent, including for a key absent in the base. */
		if (remove && order >= 0)
		{
			pos[0] += order == 0;
			pos[1]++;
			continue;
		}
		entries[count] = entry[order >= 0];
		pos[0] += order <= 0;
		pos[1] += order >= 0;
		has_null |= map_entry_is_null(&entries[count]);
		needed = 2 * sizeof(uint32) + entries[count].name_size + entries[count].value_size;
		if (needed > GQL_PROPERTY_MAP_MAX_BYTES - size)
			ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
							errmsg("GQL property map exceeds %d bytes", GQL_PROPERTY_MAP_MAX_BYTES)));
		size += needed;
		count++;
	}
	result = pack_map_entries(entries, count, size, has_null);
	pfree(entries);
	return result;
}

Datum
pg_gql_merge_property_maps(PG_FUNCTION_ARGS)
{
	bytea	   *base = PG_GETARG_BYTEA_PP(0);
	bytea	   *changes = PG_GETARG_BYTEA_PP(1);
	bytea	   *result = merge_property_maps(base, changes, false);

	PG_FREE_IF_COPY(base, 0);
	PG_FREE_IF_COPY(changes, 1);
	PG_RETURN_BYTEA_P(result);
}

/* §13.3 GR 6-8. All right-hand sides are materialized before updating.
 * Check the complete set of (element, key) assignments, even those that
 * precede a replacement. Only the last replacement and later edits survive. */
typedef struct GqlMapChange
{
	GqlMapEntry entry;			/* first, for compare_map_names */
	int			step;
} GqlMapChange;

Datum
pg_gql_apply_property_maps(PG_FUNCTION_ARGS)
{
	bytea	   *base = PG_GETARG_BYTEA_PP(0);
	ArrayType  *maps = PG_GETARG_ARRAYTYPE_P(1);
	ArrayType  *flags = PG_GETARG_ARRAYTYPE_P(2);
	bool		remove = PG_NARGS() == 4 && PG_GETARG_BOOL(3);
	int			steps = ArrayGetNItems(ARR_NDIM(maps), ARR_DIMS(maps));
	ArrayIterator it;
	bool	   *replace;
	GqlMapChange *changes = NULL;
	GqlMapEntry *entries;
	int			capacity = 0;
	int			count = 0;
	int			reset = -1;
	int			kept = 0;
	bool		has_null = false;
	Size		size = property_map_header_size(0);
	bytea	   *patch;

	if (ARR_NDIM(maps) > 1 || ARR_NDIM(flags) > 1 || array_contains_nulls(maps) ||
		array_contains_nulls(flags) || steps != ArrayGetNItems(ARR_NDIM(flags), ARR_DIMS(flags)))
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("GQL property edits require matching arrays without nulls")));
	replace = (bool *) ARR_DATA_PTR(flags);
	it = array_create_iterator(maps, 0, NULL);
	for (int step = 0; step < steps; step++)
	{
		Datum		datum;
		bool		isnull;
		bytea	   *map;
		uint32		n;

		if (!array_iterate(it, &datum, &isnull) || isnull)
			invalid_property_map();
		map = DatumGetByteaPP(datum);
		if (!map_count(VARDATA_ANY(map), VARSIZE_ANY_EXHDR(map), &n))
			invalid_property_map();
		if (!remove && replace[step])
			reset = step;
		if (n > MaxAllocSize / sizeof(GqlMapChange) - count)
			ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
							errmsg("too many GQL property assignments")));
		if (count + n > capacity)
		{
			capacity = Min(MaxAllocSize / sizeof(GqlMapChange), Max(capacity * 2, count + (int) n));
			changes = changes ? repalloc_array(changes, GqlMapChange, capacity) :
				palloc_array(GqlMapChange, capacity);
		}
		for (uint32 i = 0; i < n; i++)
		{
			if (!map_entry(VARDATA_ANY(map), VARSIZE_ANY_EXHDR(map), n, i, &changes[count].entry))
				invalid_property_map();
			changes[count++].step = step;
		}
	}
	array_free_iterator(it);
	if (count > 1)
		qsort(changes, count, sizeof(*changes), compare_map_names);
	entries = palloc_array(GqlMapEntry, count);
	for (int i = 0; i < count; i++)
	{
		GqlMapEntry *entry = &changes[i].entry;
		Size		needed;

		if (remove && i && compare_map_names(&changes[i - 1].entry, entry) == 0)
			continue;
		if (i && compare_map_names(&changes[i - 1].entry, entry) == 0)
			ereport(ERROR, (errcode(GQL_STATUS_MULTIPLE_ASSIGNMENTS),
							errmsg("multiple assignments to a graph element property")));
		if (changes[i].step < reset)
			continue;
		needed = 2 * sizeof(uint32) + entry->name_size + entry->value_size;
		if (needed > GQL_PROPERTY_MAP_MAX_BYTES - size)
			ereport(ERROR, (errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
							errmsg("GQL property map exceeds %d bytes", GQL_PROPERTY_MAP_MAX_BYTES)));
		size += needed;
		has_null |= map_entry_is_null(entry);
		entries[kept++] = *entry;
	}
	patch = pack_map_entries(entries, kept, size, has_null);
	PG_RETURN_BYTEA_P(reset >= 0 ? patch : merge_property_maps(base, patch, remove));
}

Datum
pg_gql_pack_property_map(PG_FUNCTION_ARGS)
{
	/*
	 * Validate and sort property map entries by identifier name, reject
	 * duplicate keys or disallowed scalar tags, and serialize the header
	 * offset directory and entry payloads into a packed property_map bytea.
	 */
	ArrayType  *names = PG_GETARG_ARRAYTYPE_P(0);
	ArrayType  *values = PG_GETARG_ARRAYTYPE_P(1);
	ArrayIterator name_iterator;
	ArrayIterator scalar_iterator;
	int			count;
	GqlMapEntry *entries;
	Size		size;
	bool		has_null = false;

	if (GetDatabaseEncoding() != PG_UTF8)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL property map names require a UTF-8 database")));
	if (ARR_NDIM(names) > 1 || ARR_NDIM(values) > 1)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL property map input requires one-dimensional arrays")));
	count = ArrayGetNItems(ARR_NDIM(names), ARR_DIMS(names));
	if (count != ArrayGetNItems(ARR_NDIM(values), ARR_DIMS(values)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL property map name and value counts must match")));
	if ((Size) count > (GQL_PROPERTY_MAP_MAX_BYTES - property_map_header_size(0)) /
		GQL_PROPERTY_MAP_MIN_ENTRY_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL property map exceeds %d bytes", GQL_PROPERTY_MAP_MAX_BYTES)));
	size = property_map_header_size(count);
	entries = palloc_array(GqlMapEntry, count);
	name_iterator = array_create_iterator(names, 0, NULL);
	scalar_iterator = array_create_iterator(values, 0, NULL);
	for (int i = 0; i < count; i++)
	{
		Datum		name_datum;
		Datum		scalar_datum;
		bool		name_isnull;
		bool		scalar_isnull;
		text	   *name;
		Size		needed;

		if (!array_iterate(name_iterator, &name_datum, &name_isnull) ||
			!array_iterate(scalar_iterator, &scalar_datum, &scalar_isnull))
			elog(ERROR, "GQL property map array ended before its declared length");
		if (name_isnull)
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("GQL property map names must not be null")));
		name = DatumGetTextPP(name_datum);
		entries[i].name = VARDATA_ANY(name);
		entries[i].name_size = VARSIZE_ANY_EXHDR(name);
		if (scalar_isnull)
		{
			has_null = true;
			entries[i].value = &property_map_null;
			entries[i].value_size = 1;
		}
		else
		{
			bytea	   *value = DatumGetByteaPP(scalar_datum);

			entries[i].value = VARDATA_ANY(value);
			entries[i].value_size = VARSIZE_ANY_EXHDR(value);
			if (entries[i].value_size != 0)
			{
				uint8		tag = (uint8) entries[i].value[0];

				if (tag == GQL_REQUEST_NULL)
					ereport(ERROR,
							(errcode(ERRCODE_DATATYPE_MISMATCH),
							 errmsg("a typed GQL NULL parameter cannot be stored in a property map")));
				if (tag == GQL_REQUEST_NODE || tag == GQL_REQUEST_EDGE)
					ereport(ERROR,
							(errcode(ERRCODE_DATATYPE_MISMATCH),
							 errmsg("a GQL element reference cannot be stored in a property map")));
			}
		}
		if (!valid_map_name(&entries[i]))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_NAME),
					 errmsg("GQL property map names must be valid GQL identifiers of 1 to %d characters",
							GQL_MAX_IDENTIFIER_CHARS)));
		needed = sizeof(uint32) + entries[i].name_size + entries[i].value_size;
		if (needed > GQL_PROPERTY_MAP_MAX_BYTES - size)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("GQL property map exceeds %d bytes", GQL_PROPERTY_MAP_MAX_BYTES)));
		size += needed;
	}
	array_free_iterator(name_iterator);
	array_free_iterator(scalar_iterator);
	qsort(entries, count, sizeof(*entries), compare_map_names);
	for (int i = 1; i < count; i++)
		if (compare_map_names(&entries[i - 1], &entries[i]) == 0)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_OBJECT),
					 errmsg("duplicate GQL property name \"%.*s\"",
							(int) entries[i].name_size, entries[i].name)));

	PG_RETURN_BYTEA_P(pack_map_entries(entries, count, size, has_null));
}

Datum
pg_gql_property_map_cardinality(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	uint32		count;

	if (!map_count(VARDATA_ANY(frame), VARSIZE_ANY_EXHDR(frame), &count))
		invalid_property_map();
	PG_FREE_IF_COPY(frame, 0);
	PG_RETURN_INT32(count);
}

static const char *
map_value_by_name(const bytea *frame, const char *name, Size length, Size *value_size, bool *present)
{
	const char *data = VARDATA_ANY(frame);
	Size		size = VARSIZE_ANY_EXHDR(frame);
	GqlMapEntry key = {.name = name, .name_size = length};
	uint32		count;
	uint32		lo = 0;
	uint32		hi;

	if (GetDatabaseEncoding() != PG_UTF8)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL property map names require a UTF-8 database")));
	if (!valid_map_name(&key))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_NAME),
				 errmsg("invalid GQL property name")));
	if (!map_count(data, size, &count))
		invalid_property_map();
	hi = count;
	while (lo < hi)
	{
		uint32		middle = lo + (hi - lo) / 2;
		GqlMapEntry entry;
		int			order;

		if (!map_entry(data, size, count, middle, &entry))
			invalid_property_map();
		order = compare_map_names(&key, &entry);
		if (order == 0)
		{
			if (present)
				*present = true;
			if (map_entry_is_null(&entry))
				break;
			*value_size = entry.value_size;
			return entry.value;
		}
		if (order < 0)
			hi = middle;
		else
			lo = middle + 1;
	}
	return NULL;
}

const char *
gql_property_scalar_by_name_view(const bytea *frame, const char *name,
								 Size length, Size *value_size)
{
	return map_value_by_name(frame, name, length, value_size, NULL);
}

Datum
pg_gql_property_map_has_key(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	text	   *key = PG_GETARG_TEXT_PP(1);
	Size		size;
	bool		present = false;

	(void) map_value_by_name(frame, VARDATA_ANY(key), VARSIZE_ANY_EXHDR(key), &size, &present);
	PG_FREE_IF_COPY(frame, 0);
	PG_FREE_IF_COPY(key, 1);
	PG_RETURN_BOOL(present);
}

bytea *
gql_property_scalar_by_name(const bytea *frame, const char *name, Size length)
{
	Size		value_size;
	const char *bytes = gql_property_scalar_by_name_view(frame, name, length, &value_size);
	bytea	   *value;

	if (bytes == NULL)
		return NULL;
	value = palloc(VARHDRSZ + value_size);
	SET_VARSIZE(value, VARHDRSZ + value_size);
	memcpy(VARDATA(value), bytes, value_size);
	return value;
}

Datum
pg_gql_get_property_scalar(PG_FUNCTION_ARGS)
{
	bytea	   *frame = PG_GETARG_BYTEA_PP(0);
	text	   *name = PG_GETARG_TEXT_PP(1);
	bytea	   *value = gql_property_scalar_by_name(frame, VARDATA_ANY(name), VARSIZE_ANY_EXHDR(name));

	PG_FREE_IF_COPY(frame, 0);
	PG_FREE_IF_COPY(name, 1);
	if (value != NULL)
		PG_RETURN_BYTEA_P(value);
	PG_RETURN_NULL();
}

static Size
packed_size(const struct varlena *value)
{
	if (VARATT_CAN_MAKE_SHORT(value))
		return VARATT_CONVERTED_SHORT_SIZE(value);
	return VARSIZE_ANY(value);
}

static char *
pack_value(char *cursor, const struct varlena *value)
{
	Size		size = packed_size(value);

	if (VARATT_CAN_MAKE_SHORT(value))
	{
		SET_VARSIZE_SHORT(cursor, size);
		memcpy(cursor + VARHDRSZ_SHORT, VARDATA(value), size - VARHDRSZ_SHORT);
	}
	else
		memcpy(cursor, value, size);
	return cursor + size;
}

static char *
pack_id(char *cursor, int64 id)
{
	uint64		bits = pg_hton64((uint64) id);

	memcpy(cursor, &bits, sizeof(bits));
	return cursor + sizeof(bits);
}

static bytea *
pack_record(uint8 kind, int64 id, int64 source, int64 target, bool directed,
			const pg_uuid_t *incarnation, struct varlena *label_data,
			struct varlena *properties)
{
	bool		edge = gql_edge_record_kind(kind);
	bool		stored = gql_stored_record_kind(kind);
	Size		size = VARHDRSZ + 1 + (edge ? 24 : 8) + gql_directed_record_layout(kind) +
		(incarnation != NULL ? UUID_LEN : 0);
	Size		property_size = packed_size(properties);
	Size		label_size = label_data == NULL ? 0 : packed_size(label_data);
	bytea	   *result;
	char	   *cursor;

	Assert(gql_incarnation_record_layout(kind) == (incarnation != NULL));
	if (id <= 0 ||
		(edge && (source <= 0 || target <= 0)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("record IDs must be positive")));
	if (!stored && !JB_ROOT_IS_OBJECT((Jsonb *) properties))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("record properties must be a JSON object")));
	if (edge && (label_data == NULL ||
				 (!VARATT_IS_EXTERNAL(label_data) && !VARATT_IS_COMPRESSED(label_data) &&
				  VARSIZE_ANY_EXHDR(label_data) == 0)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("edge record label must not be empty")));
	if (property_size > MaxAllocSize - size ||
		label_size > MaxAllocSize - size - property_size)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("pggql record exceeds the maximum allocation size")));

	size += property_size + label_size;
	result = palloc(size);
	SET_VARSIZE(result, size);
	cursor = VARDATA(result);
	*cursor++ = kind;
	cursor = pack_id(cursor, id);
	if (edge)
	{
		cursor = pack_id(cursor, source);
		cursor = pack_id(cursor, target);
		if (gql_directed_record_layout(kind))
			*cursor++ = directed ? 1 : 0;
	}
	if (incarnation != NULL)
	{
		memcpy(cursor, incarnation->data, UUID_LEN);
		cursor += UUID_LEN;
	}
	if (label_data != NULL)
		cursor = pack_value(cursor, label_data);
	if (pack_value(cursor, properties) != (char *) result + size)
		elog(ERROR, "packed graph record length differs from its calculated size");
	return result;
}

bytea *
gql_pack_storage_record(uint8 kind, int64 id, int64 source, int64 target, bool directed,
						const pg_uuid_t *incarnation, struct varlena *label_data,
						struct varlena *properties)
{
	Assert(gql_stored_record_kind(kind));
	Assert(label_data != NULL);
	return pack_record(kind, id, source, target, directed, incarnation, label_data, properties);
}

bytea *
gql_pack_node_record(int64 id, Jsonb *properties)
{
	return pack_record(GQL_NODE_RECORD_V1, id, 0, 0, true, NULL, NULL, (struct varlena *) properties);
}

bytea *
gql_pack_edge_record(int64 id, int64 source, int64 target,
					 text *label, Jsonb *properties)
{
	return pack_record(GQL_EDGE_RECORD_V1, id, source, target, true, NULL, label,
					   (struct varlena *) properties);
}

static bool
read_id(const char **cursor, const char *end, int64 *result)
{
	uint64		bits;

	if (end - *cursor < sizeof(bits))
		return false;
	memcpy(&bits, *cursor, sizeof(bits));
	bits = pg_ntoh64(bits);
	if (bits == 0 || bits > PG_INT64_MAX)
		return false;
	*cursor += sizeof(bits);
	*result = (int64) bits;
	return true;
}

static bool
read_value(const char **cursor, const char *end, GqlRecordBytes *result,
		   bool stored)
{
	Size		size;
	Size		header;

	if (*cursor == end)
		return false;
	if (VARATT_IS_1B_E(*cursor))
	{
		if (!stored || end - *cursor < VARHDRSZ_EXTERNAL ||
			!VARATT_IS_EXTERNAL_ONDISK(*cursor))
			return false;
		size = VARHDRSZ_EXTERNAL + sizeof(varatt_external);
		header = VARHDRSZ_EXTERNAL;
	}
	else if (VARATT_IS_1B(*cursor))
	{
		size = VARSIZE_1B(*cursor);
		header = VARHDRSZ_SHORT;
	}
	else
	{
		varattrib_4b word;

		if (end - *cursor < VARHDRSZ)
			return false;
		memcpy(&word, *cursor, VARHDRSZ);
		if (!VARATT_IS_4B_U(&word) && !(stored && VARATT_IS_4B_C(&word)))
			return false;
		size = VARSIZE_4B(&word);
		header = VARATT_IS_4B_C(&word) ? VARHDRSZ_COMPRESSED : VARHDRSZ;
	}
	if (size < header || size > (Size) (end - *cursor))
		return false;
	result->data = *cursor + header;
	result->size = size - header;
	result->datum = *cursor;
	result->datum_size = size;
	*cursor += size;
	return true;
}

static bool
record_view(const char *data, Size size, GqlRecordView *result, bool stored)
{
	GqlRecordView view = {0};
	const char *cursor;
	const char *end;
	uint32		root;

	if (data == NULL || size < 1)
		return false;
	cursor = data;
	end = data + size;
	view.kind = (uint8) *cursor++;
	if (!(stored ? gql_stored_record_kind(view.kind) :
		  view.kind == GQL_NODE_RECORD_V1 || view.kind == GQL_EDGE_RECORD_V1))
		return false;
	if (!read_id(&cursor, end, &view.id))
		return false;
	if (gql_edge_record_kind(view.kind))
	{
		if (!read_id(&cursor, end, &view.source) ||
			!read_id(&cursor, end, &view.target))
			return false;
		view.directed = true;
		if (gql_directed_record_layout(view.kind))
		{
			if (cursor == end || (uint8) *cursor > 1)
				return false;
			view.directed = *cursor++ != 0;
		}
	}
	if (gql_incarnation_record_layout(view.kind))
	{
		if (end - cursor < UUID_LEN)
			return false;
		view.incarnation = cursor;
		cursor += UUID_LEN;
	}
	if (gql_edge_record_kind(view.kind))
	{
		if (!read_value(&cursor, end, &view.label, stored) || view.label.size == 0)
			return false;
	}
	else if (stored &&
			 (!read_value(&cursor, end, &view.labels, true) || view.labels.size == 0))
		return false;
	if (!read_value(&cursor, end, &view.properties, stored) || cursor != end)
		return false;
	if (!stored)
	{
		if (view.properties.size < sizeof(root))
			return false;
		memcpy(&root, view.properties.data, sizeof(root));
		if ((root & ~JB_CMASK) != JB_FOBJECT ||
			(root & JB_CMASK) > (view.properties.size - sizeof(root)) / (2 * sizeof(JEntry)))
			return false;
	}
	*result = view;
	return true;
}

bool
gql_record_view(const char *data, Size size, GqlRecordView *result)
{
	return record_view(data, size, result, false);
}

bool
gql_storage_record_view(const char *data, Size size, GqlRecordView *result)
{
	return record_view(data, size, result, true);
}
