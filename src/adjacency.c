/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "fmgr.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/lsyscache.h"

#define ADJ_CHUNK_ENTRIES 256
#define ADJ_MAGIC "PGA1"
#define ADJ_MAGIC_LEN 4

PG_FUNCTION_INFO_V1(pg_gql_pack_adjacency);
PG_FUNCTION_INFO_V1(pg_gql_unpack_adjacency);

static unsigned char *
put_varint(unsigned char *out, uint64 value)
{
	while (value >= 128)
	{
		*out++ = (value & 127) | 128;
		value >>= 7;
	}
	*out++ = value;
	return out;
}

static void
invalid_chunk(void)
{
	ereport(ERROR,
			(errcode(ERRCODE_INVALID_BINARY_REPRESENTATION),
			 errmsg("invalid pggql adjacency chunk")));
}

static uint64
get_varint(const unsigned char **cursor, const unsigned char *end)
{
	uint64		value = 0;
	int			shift;

	for (shift = 0; shift <= 56; shift += 7)
	{
		unsigned char byte;

		if (*cursor == end)
			invalid_chunk();
		byte = *(*cursor)++;
		value |= ((uint64) (byte & 127)) << shift;
		if (!(byte & 128))
		{
			if (shift > 0 && byte == 0)
				invalid_chunk();
			return value;
		}
	}
	invalid_chunk();
	return 0;					/* not reached */
}

Datum
pg_gql_pack_adjacency(PG_FUNCTION_ARGS)
{
	ArrayType  *edges = PG_GETARG_ARRAYTYPE_P(0);
	ArrayType  *neighbors = PG_GETARG_ARRAYTYPE_P(1);
	Datum	   *edge_values;
	Datum	   *neighbor_values;
	bool	   *edge_nulls;
	bool	   *neighbor_nulls;
	int			count;
	int			neighbor_count;
	int16		typlen;
	bool		typbyval;
	char		typalign;
	bytea	   *result;
	unsigned char *cursor;
	uint64		previous = 0;
	int			i;

	if (ARR_NDIM(edges) > 1 || ARR_NDIM(neighbors) > 1 ||
		ArrayGetNItems(ARR_NDIM(edges), ARR_DIMS(edges)) > ADJ_CHUNK_ENTRIES ||
		ArrayGetNItems(ARR_NDIM(neighbors), ARR_DIMS(neighbors)) > ADJ_CHUNK_ENTRIES)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("adjacency arrays must have at most %d entries in one dimension",
						ADJ_CHUNK_ENTRIES)));
	get_typlenbyvalalign(ARR_ELEMTYPE(edges), &typlen, &typbyval, &typalign);
	deconstruct_array(edges, ARR_ELEMTYPE(edges), typlen, typbyval, typalign,
					  &edge_values, &edge_nulls, &count);
	deconstruct_array(neighbors, ARR_ELEMTYPE(neighbors), typlen, typbyval, typalign,
					  &neighbor_values, &neighbor_nulls, &neighbor_count);
	if (count != neighbor_count)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("adjacency arrays must have equal lengths")));

	result = palloc(VARHDRSZ + ADJ_MAGIC_LEN + 2 + count * 18);
	cursor = (unsigned char *) VARDATA(result);
	memcpy(cursor, ADJ_MAGIC, ADJ_MAGIC_LEN);
	cursor += ADJ_MAGIC_LEN;
	cursor = put_varint(cursor, count);
	for (i = 0; i < count; i++)
	{
		int64		edge;
		int64		neighbor;

		if (edge_nulls[i] || neighbor_nulls[i])
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("adjacency arrays must not contain nulls")));
		edge = DatumGetInt64(edge_values[i]);
		neighbor = DatumGetInt64(neighbor_values[i]);
		if (edge <= 0 || (uint64) edge <= previous || neighbor <= 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("adjacency IDs must be positive with strictly increasing edge IDs")));
		cursor = put_varint(cursor, (uint64) edge - previous);
		cursor = put_varint(cursor, (uint64) neighbor);
		previous = edge;
	}
	SET_VARSIZE(result, cursor - (unsigned char *) result);
	PG_RETURN_BYTEA_P(result);
}

Datum
pg_gql_unpack_adjacency(PG_FUNCTION_ARGS)
{
	bytea	   *chunk = PG_GETARG_BYTEA_PP(0);
	const unsigned char *cursor = (unsigned char *) VARDATA_ANY(chunk);
	const unsigned char *end = cursor + VARSIZE_ANY_EXHDR(chunk);
	ReturnSetInfo *rsinfo = (ReturnSetInfo *) fcinfo->resultinfo;
	uint64		count;
	uint64		previous = 0;
	uint64		i;

	if (end - cursor < ADJ_MAGIC_LEN + 1 ||
		memcmp(cursor, ADJ_MAGIC, ADJ_MAGIC_LEN) != 0)
		invalid_chunk();
	cursor += ADJ_MAGIC_LEN;
	count = get_varint(&cursor, end);
	if (count > ADJ_CHUNK_ENTRIES)
		invalid_chunk();

	InitMaterializedSRF(fcinfo, MAT_SRF_USE_EXPECTED_DESC);
	for (i = 0; i < count; i++)
	{
		uint64		delta = get_varint(&cursor, end);
		uint64		neighbor = get_varint(&cursor, end);
		Datum		values[2];
		bool		nulls[2] = {false, false};

		CHECK_FOR_INTERRUPTS();
		if (delta == 0 || delta > PG_INT64_MAX - previous ||
			neighbor == 0)
			invalid_chunk();
		previous += delta;
		values[0] = Int64GetDatum(previous);
		values[1] = Int64GetDatum(neighbor);
		tuplestore_putvalues(rsinfo->setResult, rsinfo->setDesc, values, nulls);
	}
	if (cursor != end)
		invalid_chunk();
	PG_RETURN_NULL();
}
