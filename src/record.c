/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "port/pg_bswap.h"
#include "utils/memutils.h"

#include "record.h"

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
pack_record(uint8 kind, int64 id, int64 source, int64 target,
			struct varlena *label_data, Jsonb *properties)
{
	bool		edge = kind == GQL_EDGE_RECORD_V1 || kind == GQL_EDGE_RECORD_V2;
	bool		stored = kind == GQL_NODE_RECORD_V3 || kind == GQL_EDGE_RECORD_V2;
	Size		size = VARHDRSZ + 1 + (edge ? 24 : 8);
	Size		property_size = packed_size((struct varlena *) properties);
	Size		label_size = label_data == NULL ? 0 : packed_size(label_data);
	bytea	   *result;
	char	   *cursor;

	if (id <= 0 ||
		(edge && (source <= 0 || target <= 0)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("record IDs must be positive")));
	if (!stored && !JB_ROOT_IS_OBJECT(properties))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("record properties must be a JSON object")));
	if (edge && !VARATT_IS_EXTERNAL(label_data) &&
		!VARATT_IS_COMPRESSED(label_data) && VARSIZE_ANY_EXHDR(label_data) == 0)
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
	}
	if (label_data != NULL)
		cursor = pack_value(cursor, label_data);
	cursor = pack_value(cursor, (struct varlena *) properties);
	Assert(cursor == (char *) result + size);
	return result;
}

bytea *
gql_pack_storage_record(uint8 kind, int64 id, int64 source, int64 target,
						struct varlena *label_data, Jsonb *properties)
{
	Assert(kind == GQL_NODE_RECORD_V3 || kind == GQL_EDGE_RECORD_V2);
	Assert(label_data != NULL);
	return pack_record(kind, id, source, target, label_data, properties);
}

bytea *
gql_pack_node_record(int64 id, Jsonb *properties)
{
	return pack_record(GQL_NODE_RECORD_V1, id, 0, 0, NULL, properties);
}

bytea *
gql_pack_edge_record(int64 id, int64 source, int64 target,
					 text *label, Jsonb *properties)
{
	return pack_record(GQL_EDGE_RECORD_V1, id, source, target, label, properties);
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
	if (view.kind != (stored ? GQL_NODE_RECORD_V3 : GQL_NODE_RECORD_V1) &&
		view.kind != (stored ? GQL_EDGE_RECORD_V2 : GQL_EDGE_RECORD_V1))
		return false;
	if (!read_id(&cursor, end, &view.id))
		return false;
	if (view.kind == GQL_EDGE_RECORD_V1 || view.kind == GQL_EDGE_RECORD_V2)
	{
		if (!read_id(&cursor, end, &view.source) ||
			!read_id(&cursor, end, &view.target) ||
			!read_value(&cursor, end, &view.label, stored) || view.label.size == 0)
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
