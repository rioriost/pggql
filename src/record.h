/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RECORD_H
#define PG_GQL_RECORD_H

#include "utils/jsonb.h"

#define GQL_NODE_RECORD_V1 0x11
#define GQL_EDGE_RECORD_V1 0x12
#define GQL_EDGE_RECORD_V2 0x22
#define GQL_NODE_RECORD_V3 0x31

typedef struct GqlRecordBytes
{
	const char *data;
	Size		size;
	const char *datum;
	Size		datum_size;
} GqlRecordBytes;

typedef struct GqlRecordView
{
	uint8		kind;
	int64		id;
	int64		source;
	int64		target;
	GqlRecordBytes label;
	GqlRecordBytes labels;
	GqlRecordBytes properties;
} GqlRecordView;

/* Inputs must be detoasted; JSONB must have its normal four-byte header. */
extern bytea *gql_pack_node_record(int64 id, Jsonb *properties);
extern bytea *gql_pack_edge_record(int64 id, int64 source, int64 target,
								  text *label, Jsonb *properties);
/*
 * Validate framing, not JSONB internals. Views borrow potentially unaligned
 * bytes. Only inline one-byte varlenas can be used directly as packed datums
 * while the backing storage remains valid.
 */
extern bool gql_record_view(const char *data, Size size, GqlRecordView *result);
extern bytea *gql_pack_storage_record(uint8 kind, int64 id, int64 source,
									 int64 target, struct varlena *label_data,
									 Jsonb *properties);
extern bool gql_storage_record_view(const char *data, Size size,
									GqlRecordView *result);

#endif
