/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_SHORTEST_CUT_H
#define PG_GQL_SHORTEST_CUT_H

#include "shortest_frontier.h"

static GqlBfsVertex *
match_cut(const GqlBfsSide *other, const GqlBfsVertex *vertex)
{
	GqlBfsVertex *match = hash_search(other->visited, &vertex->key, HASH_FIND, NULL);

	return match != NULL && match->depth == other->depth ? match : NULL;
}

#endif /* PG_GQL_SHORTEST_CUT_H */
