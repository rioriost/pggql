/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_NATIVE_REFERENCE_DOMAIN_H
#define PG_GQL_NATIVE_REFERENCE_DOMAIN_H

typedef struct GqlNativeReferenceDomain
{
	const GqlGraphRef *graph;
	Oid			type;
	bool		cross_graph;
	bool		has_carrier;
} GqlNativeReferenceDomain;

/*@ requires \valid(domain);
    requires (domain->type == InvalidOid || domain->type == type) &&
             domain->graph != \null && graph != \null && domain->graph != graph ==>
               \separated(domain,domain->graph) && \separated(domain,graph) &&
               native_reference_graphs_readable(domain->graph,graph);

    behavior incompatible_oid:
      assumes domain->type != InvalidOid && domain->type != type;
      assigns \nothing;
      ensures !\result && *domain == \old(*domain);

    behavior matching_oid:
      assumes domain->type == InvalidOid || domain->type == type;
      assigns domain->type, domain->cross_graph, domain->has_carrier;
      assigns domain->graph \from domain->graph,graph;
      ensures \result && domain->type == type;
      ensures domain->graph == (\old(domain->graph) != \null ? \old(domain->graph) : graph);
      ensures domain->has_carrier <==> \old(domain->has_carrier) || graph == \null;
      ensures domain->cross_graph <==> \old(domain->cross_graph) ||
              (\old(domain->graph) != \null && graph != \null &&
               !native_reference_same_graph{Pre}(\old(domain->graph),graph));

    complete behaviors;
    disjoint behaviors;
*/
static bool
add_native_reference_domain(GqlNativeReferenceDomain *domain, Oid type, const GqlGraphRef *graph)
{
	if (OidIsValid(domain->type) && type != domain->type)
		return false;
	domain->type = type;
	if (graph == NULL)
		domain->has_carrier = true;
	else if (domain->graph == NULL)
		domain->graph = graph;
	else if (!same_graph(domain->graph, graph))
		domain->cross_graph = true;
	return true;
}

#endif /* PG_GQL_NATIVE_REFERENCE_DOMAIN_H */
