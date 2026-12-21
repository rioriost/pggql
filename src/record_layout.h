/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RECORD_LAYOUT_H
#define PG_GQL_RECORD_LAYOUT_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#define GQL_MAX_STRING_CHARS 131072
#define GQL_MAX_EXACT_INTEGER_DIGITS 131072
#define GQL_MAX_EXACT_SCALE 16383

/* The high nibble is the version and the low nibble denotes a node or edge. */
#define GQL_NODE_RECORD_V1 0x11
#define GQL_EDGE_RECORD_V1 0x12
#define GQL_EDGE_RECORD_V2 0x22
#define GQL_NODE_RECORD_V3 0x31
#define GQL_EDGE_RECORD_V3 0x32
#define GQL_NODE_RECORD_V4 0x41
#define GQL_EDGE_RECORD_V4 0x42
#define GQL_NODE_RECORD_V5 0x51
#define GQL_EDGE_RECORD_V5 0x52

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> kind % 16 == 2 && 1 <= kind / 16 <= 5; // @{
*/
static inline bool
gql_edge_record_kind(uint8_t kind)
{
	return kind == GQL_EDGE_RECORD_V1 || kind == GQL_EDGE_RECORD_V2 ||
		kind == GQL_EDGE_RECORD_V3 || kind == GQL_EDGE_RECORD_V4 ||
		kind == GQL_EDGE_RECORD_V5;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> kind % 16 == 2 && 4 <= kind / 16 <= 5; // @{
*/
static inline bool
gql_directed_record_layout(uint8_t kind)
{
	return kind == GQL_EDGE_RECORD_V4 || kind == GQL_EDGE_RECORD_V5;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> kind / 16 == 5 && 1 <= kind % 16 <= 2; // @{
*/
static inline bool
gql_incarnation_record_layout(uint8_t kind)
{
	return kind == GQL_NODE_RECORD_V5 || kind == GQL_EDGE_RECORD_V5;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> (kind % 16 == 1 && 3 <= kind / 16 <= 5) ||
         (kind % 16 == 2 && 2 <= kind / 16 <= 5); // @{
*/
static inline bool
gql_stored_record_kind(uint8_t kind)
{
	return kind == GQL_NODE_RECORD_V3 || kind == GQL_EDGE_RECORD_V2 ||
		kind == GQL_NODE_RECORD_V4 || kind == GQL_EDGE_RECORD_V3 ||
		kind == GQL_EDGE_RECORD_V4 || gql_incarnation_record_layout(kind);
}

#define GQL_REQUEST_NULL 0x16
#define GQL_REQUEST_NODE 0x17
#define GQL_REQUEST_EDGE 0x18

typedef enum GqlPropertyScalarKind
{
	GQL_PROPERTY_BOOL = 0x11,
	GQL_PROPERTY_INT = 0x12,
	GQL_PROPERTY_FLOAT = 0x13,
	GQL_PROPERTY_STRING = 0x14,
	GQL_PROPERTY_EXACT = 0x15
} GqlPropertyScalarKind;

typedef struct GqlPropertyScalar
{
	GqlPropertyScalarKind kind;
	union
	{
		bool		boolean;
		int32_t		integer;
		double		floating;
		struct
		{
			const char *bytes;
			size_t		length;
		}			exact;
		struct
		{
			const char *bytes;
			size_t		length;
			int			characters;		/* Set by the decoder. */
		}			string;
	}			value;
} GqlPropertyScalar;

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(scalar); // @{
    assigns \nothing; // @{
    ensures \result <==> scalar->kind == 0x12 || scalar->kind == 0x13 || scalar->kind == 0x15; // @{
*/
static inline bool
gql_property_is_numeric(const GqlPropertyScalar *scalar)
{
	return scalar->kind == GQL_PROPERTY_INT ||
		scalar->kind == GQL_PROPERTY_FLOAT ||
		scalar->kind == GQL_PROPERTY_EXACT;
}

#endif
