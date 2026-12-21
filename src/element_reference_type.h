/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ELEMENT_REFERENCE_TYPE_H
#define PG_GQL_ELEMENT_REFERENCE_TYPE_H

#define GQL_REFERENCE_BYTES (1 + 8 + 4 + 4 + 8 + UUID_LEN)

typedef struct GqlElementReference
{
	uint64		system;
	Oid			database;
	Oid			graph;
	int64		id;
	pg_uuid_t	incarnation;
	bool		node;
} GqlElementReference;

#endif /* PG_GQL_ELEMENT_REFERENCE_TYPE_H */
