/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_STORAGE_H
#define PG_GQL_STORAGE_H

extern bool gql_adjacency_allowed(const char *graph);
extern Oid gql_lock_graph(const char *graph_name);

#endif
