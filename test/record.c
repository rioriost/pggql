/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/detoast.h"
#include "access/htup_details.h"
#include "access/table.h"
#include "fmgr.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "storage/bufmgr.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/rel.h"

#include "../src/record.h"
#include "../src/native/native.h"

PG_FUNCTION_INFO_V1(pg_gql_test_record_roundtrip);
PG_FUNCTION_INFO_V1(pg_gql_test_native_info);

Datum
pg_gql_test_native_info(PG_FUNCTION_ARGS)
{
	Relation	rel;
	ItemPointer tid = (ItemPointer) PG_GETARG_POINTER(1);
	Buffer		buffer;
	Page		page;
	ItemId		item;
	HeapTupleData tuple;
	GqlRecordView view;
	bool		external;
	char	   *json;

	if (!superuser())
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("native page inspection requires superuser")));
	rel = table_open(PG_GETARG_OID(0), AccessShareLock);
	gql_native_check_relation(rel);
	if (rel->rd_tableam == GetHeapamTableAmRoutine() ||
		rel->rd_tableam != gql_GetHeapamTableAmRoutine())
		elog(ERROR, "graph relation does not use a dedicated native routine");
	if (!ItemPointerIsValid(tid) ||
		ItemPointerGetBlockNumber(tid) >= RelationGetNumberOfBlocks(rel))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid native tuple location")));
	buffer = ReadBuffer(rel, ItemPointerGetBlockNumber(tid));
	LockBuffer(buffer, BUFFER_LOCK_SHARE);
	page = BufferGetPage(buffer);
	if (ItemPointerGetOffsetNumber(tid) > PageGetMaxOffsetNumber(page))
		elog(ERROR, "native tuple offset is outside page");
	item = PageGetItemId(page, ItemPointerGetOffsetNumber(tid));
	if (!ItemIdIsNormal(item))
		elog(ERROR, "native tuple location is not a normal item");
	tuple.t_data = (HeapTupleHeader) PageGetItem(page, item);
	tuple.t_len = ItemIdGetLength(item);
	if (tuple.t_len < SizeofHeapTupleHeader ||
		!(tuple.t_data->t_infomask2 & GQL_NATIVE_TUPLE) ||
		tuple.t_data->t_hoff > tuple.t_len ||
		!gql_storage_record_view((char *) tuple.t_data + tuple.t_data->t_hoff,
								 tuple.t_len - tuple.t_data->t_hoff, &view))
		elog(ERROR, "page does not contain a native record body");
	external = VARATT_IS_EXTERNAL_ONDISK(view.properties.datum);
	if (external)
	{
		varatt_external pointer;

		VARATT_EXTERNAL_GET_POINTER(pointer, view.properties.datum);
		if (pointer.va_toastrelid != rel->rd_rel->reltoastrelid)
			elog(ERROR, "native property references another relation's TOAST table");
	}
	json = psprintf("{\"tag\":%u,\"length\":%u,\"external\":%s,"
					"\"compressed\":%s,\"heap_only\":%s,\"frozen\":%s}",
					(unsigned) view.kind, tuple.t_len, external ? "true" : "false",
					VARATT_IS_COMPRESSED(view.properties.datum) ? "true" : "false",
					HeapTupleIsHeapOnly(&tuple) ? "true" : "false",
					HeapTupleHeaderXminFrozen(tuple.t_data) ? "true" : "false");
	UnlockReleaseBuffer(buffer);
	table_close(rel, AccessShareLock);
	PG_RETURN_DATUM(DirectFunctionCall1(jsonb_in, CStringGetDatum(json)));
}

/* Only typed inputs reach the codec; this is not an arbitrary-bytea decoder. */
Datum
pg_gql_test_record_roundtrip(PG_FUNCTION_ARGS)
{
	/*
	 * Pack and unpack a node or edge storage frame across aligned, unaligned,
	 * and truncated buffer layouts to verify codec roundtrip invariants and
	 * return the decoded fields as a composite tuple.
	 */
	bool		edge;
	bytea	   *packed;
	char	   *body;
	Size		size;
	char	   *unaligned;
	char		saved_id[8];
	char		saved_tag;
	char	   *property_header;
	uint32		saved_header;
	varattrib_4b compressed_header;
	Size		cut;
	GqlRecordView view;
	TupleDesc	desc;
	Datum		values[6];
	bool		nulls[6] = {false, false, false, false, false, false};
	Jsonb	   *properties;
	HeapTuple	tuple;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1) || PG_ARGISNULL(5))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("record kind, ID and properties must not be null")));
	edge = PG_GETARG_BOOL(0);
	if (edge)
	{
		if (PG_ARGISNULL(2) || PG_ARGISNULL(3) || PG_ARGISNULL(4))
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("edge endpoints and label must not be null")));
		packed = gql_pack_edge_record(PG_GETARG_INT64(1), PG_GETARG_INT64(2),
									  PG_GETARG_INT64(3), PG_GETARG_TEXT_PP(4),
									  PG_GETARG_JSONB_P(5));
	}
	else
	{
		if (!PG_ARGISNULL(2) || !PG_ARGISNULL(3) || !PG_ARGISNULL(4))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("node records do not have endpoints or an edge label")));
		packed = gql_pack_node_record(PG_GETARG_INT64(1), PG_GETARG_JSONB_P(5));
	}

	body = VARDATA(packed);
	size = VARSIZE(packed) - VARHDRSZ;
	for (cut = 0; cut < size; cut++)
	{
		CHECK_FOR_INTERRUPTS();
		if (gql_record_view(body, cut, &view))
			elog(ERROR, "record codec accepted a truncated record at byte %zu", cut);
	}
	saved_tag = body[0];
	body[0] ^= 0xf0;
	if (gql_record_view(body, size, &view))
		elog(ERROR, "record codec accepted an unsupported version");
	body[0] = saved_tag;
	memcpy(saved_id, body + 1, sizeof(saved_id));
	memset(body + 1, 0, sizeof(saved_id));
	if (gql_record_view(body, size, &view))
		elog(ERROR, "record codec accepted a zero ID");
	body[1] = (char) 0x80;
	if (gql_record_view(body, size, &view))
		elog(ERROR, "record codec accepted an out-of-range ID");
	memcpy(body + 1, saved_id, sizeof(saved_id));

	if (!gql_record_view(body, size, &view))
		elog(ERROR, "record codec rejected its encoder output");
	property_header = edge ? (char *) view.label.data + view.label.size : body + 9;
	memcpy(&saved_header, property_header, sizeof(saved_header));
	SET_VARTAG_EXTERNAL(property_header, VARTAG_ONDISK);
	if (gql_record_view(body, size, &view))
		elog(ERROR, "record codec accepted an external datum");
	memcpy(property_header, &saved_header, sizeof(saved_header));
	SET_VARSIZE_COMPRESSED(&compressed_header, sizeof(compressed_header));
	memcpy(property_header, &compressed_header, VARHDRSZ);
	if (gql_record_view(body, size, &view))
		elog(ERROR, "record codec accepted a compressed datum");
	memset(property_header, 0, sizeof(saved_header));
	if (gql_record_view(body, size, &view))
		elog(ERROR, "record codec accepted an invalid datum length");
	memcpy(property_header, &saved_header, sizeof(saved_header));

	unaligned = palloc(size + 2);
	memcpy(unaligned + 1, body, size);
	unaligned[size + 1] = '\0';
	if (gql_record_view(unaligned + 1, size + 1, &view))
		elog(ERROR, "record codec accepted trailing bytes");
	if (!gql_record_view(unaligned + 1, size, &view))
		elog(ERROR, "record codec rejected a valid unaligned record");

	if (get_call_result_type(fcinfo, NULL, &desc) != TYPEFUNC_COMPOSITE)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("record test requires a composite result type")));
	if (desc->natts != lengthof(values))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("record test requires six result attributes")));
	desc = BlessTupleDesc(desc);
	values[0] = Int64GetDatum(view.id);
	if (edge)
	{
		if (view.kind != GQL_EDGE_RECORD_V1)
			elog(ERROR, "record codec changed edge kind");
		values[1] = Int64GetDatum(view.source);
		values[2] = Int64GetDatum(view.target);
		values[3] = PointerGetDatum(cstring_to_text_with_len(view.label.data, view.label.size));
	}
	else
	{
		if (view.kind != GQL_NODE_RECORD_V1)
			elog(ERROR, "record codec changed node kind");
		values[1] = values[2] = values[3] = (Datum) 0;
		nulls[1] = nulls[2] = nulls[3] = true;
	}
	properties = palloc(VARHDRSZ + view.properties.size);
	SET_VARSIZE(properties, VARHDRSZ + view.properties.size);
	memcpy(VARDATA(properties), view.properties.data, view.properties.size);
	values[4] = JsonbPGetDatum(properties);
	values[5] = PointerGetDatum(packed);
	tuple = heap_form_tuple(desc, values, nulls);
	PG_RETURN_DATUM(HeapTupleGetDatum(tuple));
}
