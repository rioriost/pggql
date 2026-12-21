/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_SHORTEST_FRONTIER_H
#define PG_GQL_SHORTEST_FRONTIER_H

typedef struct GqlBfsVertex GqlBfsVertex;

typedef struct GqlBfsKey
{
	int64		id;
	int64		partition;		/* First edge for branched TRAIL, depth for layered WALK. */
} GqlBfsKey;

typedef struct GqlBfsParent
{
	GqlBfsVertex *vertex;
	int64		edge_id;
	struct GqlBfsParent *next;
} GqlBfsParent;

struct GqlBfsVertex
{
	GqlBfsKey	key;
	int			depth;
	int			path_count;
	GqlBfsVertex *next;
	GqlBfsParent *parents;
};

typedef struct GqlBfsSide
{
	HTAB	   *visited;
	GqlBfsVertex *frontier;
	int			count;
	int			depth;
} GqlBfsSide;

#endif /* PG_GQL_SHORTEST_FRONTIER_H */
