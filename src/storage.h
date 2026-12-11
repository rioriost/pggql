/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_STORAGE_H
#define PG_GQL_STORAGE_H

extern bool gql_adjacency_allowed(const char *graph);
#define GQL_FORMAT_JSONB "native-v2"
#define GQL_FORMAT_TYPED "native-typed-v1"
#define GQL_FORMAT_TYPED_DIRECTION "native-typed-v2"
#define GQL_FORMAT_TYPED_INCARNATION "native-typed-v3"

extern Oid gql_lock_graph(const char *graph_name, const char **version, bool request);
extern const char *gql_graph_storage_version(const char *graph_name, bool require_jsonb, bool request);
extern void gql_check_graph_read_acl(const char *graph_name, Oid namespace_oid);

#endif
