/* SPDX-License-Identifier: MIT */

#include "../../src/storage.h"

enum
{
    WP_GRAPH_JSONB, WP_GRAPH_TYPED, WP_GRAPH_DIRECTION, WP_GRAPH_INCARNATION,
    WP_GRAPH_METADATA_RELATION
};

/* Catalog lookup, storage validation and namespace resolution describe
 * successful observations. No choice of graph, lock or diagnostic is
 * inferred from them. */
/*@ axiomatic GraphStorageObservations {
      logic integer graph_storage_format(char *schema, boolean request);
      logic integer graph_storage_label(char *version);
      logic Oid graph_namespace_oid(char *schema);
      logic Oid graph_catalog_oid(Oid namespace);
    }
*/

/*@ requires schema != \null && !writable;
    assigns \result \from schema,request;
    ensures valid_read_string(\result);
    ensures WP_GRAPH_JSONB <= graph_storage_format(schema,request != 0) <= WP_GRAPH_INCARNATION;
    ensures graph_storage_label(\result) == graph_storage_format(schema,request != 0);
*/
extern const char *wp_graph_storage_version(const char *schema, bool writable, bool request);

/* The successful version is one of the four distinct strings from
 * storage.h. On that domain strcmp == 0 is equality of format labels. */
/*@ requires valid_read_string(version);
    requires WP_GRAPH_JSONB <= graph_storage_label(version) <= WP_GRAPH_INCARNATION;
    requires WP_GRAPH_JSONB <= expected <= WP_GRAPH_INCARNATION;
    assigns \nothing;
    ensures (\result == 0) <==> graph_storage_label(version) == expected;
*/
extern int wp_graph_version_compare(const char *version, int expected);

/*@ requires schema != \null && !missing_ok;
    assigns \nothing;
    ensures \result == graph_namespace_oid(schema) && \result != 0;
*/
extern Oid wp_graph_namespace(const char *schema, bool missing_ok);

/*@ requires relation == WP_GRAPH_METADATA_RELATION && namespace != 0;
    assigns \nothing;
    ensures \result == graph_catalog_oid(namespace) && \result != 0;
*/
extern Oid wp_graph_relation(int relation, Oid namespace);

#define gql_graph_storage_version wp_graph_storage_version
/* Token pasting ties each comparison to the exact named constant in
 * the production call. Other strings have no adapter. */
#define WP_GRAPH_LABEL_GQL_FORMAT_JSONB WP_GRAPH_JSONB
#define WP_GRAPH_LABEL_GQL_FORMAT_TYPED WP_GRAPH_TYPED
#define WP_GRAPH_LABEL_GQL_FORMAT_TYPED_DIRECTION WP_GRAPH_DIRECTION
#define WP_GRAPH_LABEL_GQL_FORMAT_TYPED_INCARNATION WP_GRAPH_INCARNATION
#define strcmp(version,format) wp_graph_version_compare(version,WP_GRAPH_LABEL_##format)
#define get_namespace_oid wp_graph_namespace
#define WP_GRAPH_RELATION_GQL_QUERY_GRAPH_RELATION WP_GRAPH_METADATA_RELATION
#define get_relname_relid(relation,ns) wp_graph_relation(WP_GRAPH_RELATION_##relation,ns)
#include "../../src/query/query_graph_storage.h"
#undef get_relname_relid
#undef WP_GRAPH_RELATION_GQL_QUERY_GRAPH_RELATION
#undef get_namespace_oid
#undef strcmp
#undef WP_GRAPH_LABEL_GQL_FORMAT_TYPED_INCARNATION
#undef WP_GRAPH_LABEL_GQL_FORMAT_TYPED_DIRECTION
#undef WP_GRAPH_LABEL_GQL_FORMAT_TYPED
#undef WP_GRAPH_LABEL_GQL_FORMAT_JSONB
#undef gql_graph_storage_version
