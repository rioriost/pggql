/* SPDX-License-Identifier: MIT */
#ifndef PGGQL_SHORTEST_CUT_MODEL_H
#define PGGQL_SHORTEST_CUT_MODEL_H

#include "../../src/query/shortest_frontier.h"

/* The caller owns a live dynahash table of shortest-path vertices. HASH_FIND
 * observes one entry using both fields of its binary key; a hit remains
 * readable for the layer comparison. Internal table bookkeeping is opaque. */
#define HASH_FIND 0
/*@ axiomatic ShortestCutObservation {
      logic GqlBfsVertex *wp_cut_lookup(HTAB *table, integer id, integer partition);
    }
*/

/*@ requires table != \null && \valid_read(key);
    requires action == HASH_FIND && found == \null;
    assigns \result \from table, key, *key, action, found;
    ensures \result == wp_cut_lookup(table, key->id, key->partition);
    ensures \result != \null ==> \valid_read(\result) &&
      \result->key.id == key->id && \result->key.partition == key->partition;
*/
extern GqlBfsVertex *wp_cut_hash_search(HTAB *table, const GqlBfsKey *key,
									 int action, bool *found);

/*@ requires \valid_read(other) && \valid_read(vertex) && other->visited != \null;
    assigns \result \from other, other->visited, other->depth, vertex, vertex->key;
    ensures \let match = wp_cut_lookup(other->visited, vertex->key.id, vertex->key.partition);
      \result == (match != \null && match->depth == other->depth ? match : (GqlBfsVertex *) \null);
    ensures \result != \null ==> \valid_read(\result) && \result->depth == other->depth &&
      \result->key.id == vertex->key.id && \result->key.partition == vertex->key.partition;
*/
static GqlBfsVertex *match_cut(const GqlBfsSide *other, const GqlBfsVertex *vertex);

#define hash_search wp_cut_hash_search
#include "../../src/query/shortest_cut.h"
#undef hash_search
#undef HASH_FIND

#endif /* PGGQL_SHORTEST_CUT_MODEL_H */
