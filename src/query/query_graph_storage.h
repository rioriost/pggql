/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_QUERY_GRAPH_STORAGE_H
#define PG_GQL_QUERY_GRAPH_STORAGE_H

#define GQL_QUERY_GRAPH_RELATION "_graph"

/* A read derives its storage capabilities from the format confirmed by
 * the host. Legacy formats leave the existing reference OID untouched. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(graph) && graph->schema != \null && !writable; // @{
    assigns graph->typed_properties,graph->has_edge_direction,graph->reference_graph; // @{
    ensures graph->typed_properties <==> // @{
        \old(graph_storage_format(graph->schema,graph->auth_role != 0)) != WP_GRAPH_JSONB; // @{
    ensures graph->has_edge_direction <==> // @{
        \old(graph_storage_format(graph->schema,graph->auth_role != 0)) == WP_GRAPH_DIRECTION || // @{
        \old(graph_storage_format(graph->schema,graph->auth_role != 0)) == WP_GRAPH_INCARNATION; // @{
    ensures \old(graph_storage_format(graph->schema,graph->auth_role != 0)) == WP_GRAPH_INCARNATION ==> // @{
        graph->reference_graph == \old(graph_catalog_oid(graph_namespace_oid(graph->schema))); // @{
    ensures \old(graph_storage_format(graph->schema,graph->auth_role != 0)) != WP_GRAPH_INCARNATION ==> // @{
        graph->reference_graph == \old(graph->reference_graph); // @{
    ensures graph->name == \old(graph->name) && graph->schema == \old(graph->schema) && // @{
            graph->auth_role == \old(graph->auth_role); // @{
*/
static void
validate_query_graph_storage(GqlGraphRef *graph, bool writable)
{
	const char *version = gql_graph_storage_version(graph->schema, writable,
													OidIsValid(graph->auth_role));

	graph->typed_properties = strcmp(version, GQL_FORMAT_JSONB) != 0;
	graph->has_edge_direction = strcmp(version, GQL_FORMAT_TYPED_DIRECTION) == 0 ||
		strcmp(version, GQL_FORMAT_TYPED_INCARNATION) == 0;
	if (strcmp(version, GQL_FORMAT_TYPED_INCARNATION) == 0)
		graph->reference_graph = get_relname_relid(GQL_QUERY_GRAPH_RELATION, get_namespace_oid(graph->schema, false));
}

#undef GQL_QUERY_GRAPH_RELATION

#endif /* PG_GQL_QUERY_GRAPH_STORAGE_H */
