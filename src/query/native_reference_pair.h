/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_NATIVE_REFERENCE_PAIR_H
#define PG_GQL_NATIVE_REFERENCE_PAIR_H

/* A fixed binding can contribute its native carrier when both
 * bindings describe the same element kind and have graph identities. */
/*@ requires left != \null && right != \null ==>
             \valid_read(left) && \valid_read(right);
    requires left != \null && right != \null && left->node == right->node ==>
             \valid_read(left->graph);
    requires left != \null && right != \null && left->node == right->node &&
             left->graph->reference_graph != InvalidOid ==> \valid_read(right->graph);
    assigns \nothing;
    ensures \result <==> left != \null && right != \null && left->node == right->node &&
            left->graph->reference_graph != InvalidOid &&
            right->graph->reference_graph != InvalidOid;
*/
static bool
native_reference_pair(const GqlBinding *left, const GqlBinding *right)
{
	return left != NULL && right != NULL && left->node == right->node &&
		OidIsValid(left->graph->reference_graph) && OidIsValid(right->graph->reference_graph);
}

#endif /* PG_GQL_NATIVE_REFERENCE_PAIR_H */
