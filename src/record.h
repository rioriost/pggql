/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RECORD_H
#define PG_GQL_RECORD_H

#include "utils/jsonb.h"
#include "utils/uuid.h"

#include "element_reference_type.h"
#include "record_layout.h"

#ifndef pg_fallthrough
#if !defined(__FRAMAC__) && (defined(__GNUC__) || defined(__clang__))
#define pg_fallthrough __attribute__((fallthrough))
#else
#define pg_fallthrough ((void) 0)
#endif
#endif

#define GQL_STATUS_MULTIPLE_ASSIGNMENTS MAKE_SQLSTATE('2', '2', 'G', '0', 'M')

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
	bool		directed;
	const char *incarnation;
	GqlRecordBytes label;
	GqlRecordBytes labels;
	GqlRecordBytes properties;
} GqlRecordView;

/* Length-bounded UTF-8 count including U+0000; -1 for invalid UTF-8. */
extern int gql_property_string_length(const char *data, Size size);

/* One framed scalar; a decoded string borrows bytes and need not be NUL-terminated. */
extern bytea *gql_pack_property_scalar(const GqlPropertyScalar *scalar);
extern bool gql_property_scalar_view(const char *data, Size size,
									 GqlPropertyScalar *result);
extern void gql_decode_property_scalar(const bytea *frame, GqlPropertyScalar *result);
/* The returned scalar payload borrows storage from the detoasted map. */
extern const char *gql_property_scalar_by_name_view(const bytea *frame, const char *name,
												   Size length, Size *value_size);
extern bytea *gql_property_scalar_by_name(const bytea *frame, const char *name, Size length);
extern bool gql_request_null_view(const bytea *frame, uint8 *kind, int *scale);
extern Oid gql_type_oid(const char *name);
extern bool gql_element_reference_view(const bytea *frame, GqlElementReference *reference);
extern bytea *gql_pack_element_reference(const GqlElementReference *reference);
extern int gql_compare_element_references(const bytea *a, const bytea *b);
extern bytea *gql_pack_exact_scalar(Numeric number);
extern Numeric gql_exact_scalar_numeric(const GqlPropertyScalar *scalar);
extern int gql_compare_property_numbers(const GqlPropertyScalar *left,
										const GqlPropertyScalar *right);
extern int gql_compare_property_strings(const GqlPropertyScalar *left, const char *right, Size length);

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
									 int64 target, bool directed, const pg_uuid_t *incarnation,
									 struct varlena *label_data,
									 struct varlena *properties);
extern bool gql_storage_record_view(const char *data, Size size,
									GqlRecordView *result);

#endif
