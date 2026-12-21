/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_EDGE_IMPLICATION_H
#define PG_GQL_EDGE_IMPLICATION_H

/* §18.1 SR7,15. An unrestricted () in the SQL extension supplies no
 * shape. A resolved declaration, even the empty one, has a record. */
// codeql[cpp/commented-out-code]
/*@ predicate edge_records{L}(GqlValueType *actual, GqlValueType *required) =
      \valid_read(actual) && \valid_read(required) &&
      property_lists(required->fields,actual->fields) &&
      mismatch_index(required->fields,actual->fields); // @{
    predicate endpoint_inputs{L}(GqlEndpointType *a, GqlEndpointType *b) =
      (a->property_record != \null && b->property_record != \null ==>
        label_names(a->labels) && label_names(b->labels) &&
        ordered_labels(a->labels,b->labels) &&
        edge_records(a->property_record,b->property_record)); // @{
    predicate endpoint_refines{L}(GqlEndpointType *a, GqlEndpointType *b) =
      b->property_record == \null ||
      (a->property_record != \null && complete_labels(a->labels,b->labels) &&
       accepts_properties(b->property_record,a->property_record)); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sub) && \valid_read(super); // @{
    requires endpoint_inputs(sub,super); // @{
    assigns \nothing; // @{
    ensures \result <==> endpoint_refines(sub,super); // @{
*/
static bool
endpoint_covers(const GqlEndpointType *sub, const GqlEndpointType *super)
{
	return super->property_record == NULL ||
		(sub->property_record != NULL &&
		 contains_type_labels(sub->labels, super->labels) &&
		 property_shape_matches(super->property_record, sub->property_record));
}

/* The natural orientation takes priority. A failed direct match
 * permits the second orientation only on an undirected edge. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sub) && \valid_read(super); // @{
    requires \valid_read(&sub->source) && \valid_read(&super->source); // @{
    requires \valid_read(&sub->target) && \valid_read(&super->target); // @{
    requires \valid_read(&sub->undirected) && \valid_read(&super->undirected); // @{
    requires endpoint_inputs(&sub->source,&super->source) &&
            endpoint_inputs(&sub->target,&super->target); // @{
    requires sub->undirected ==> endpoint_inputs(&sub->source,&super->target) &&
                                endpoint_inputs(&sub->target,&super->source); // @{
    assigns \nothing; // @{
    ensures (endpoint_refines(&sub->source,&super->source) &&
            endpoint_refines(&sub->target,&super->target)) ==> \result; // @{
    ensures !(endpoint_refines(&sub->source,&super->source) && endpoint_refines(&sub->target,&super->target)) &&
            !sub->undirected ==> !\result; // @{
    ensures !(endpoint_refines(&sub->source,&super->source) && endpoint_refines(&sub->target,&super->target)) &&
            sub->undirected && !endpoint_refines(&sub->source,&super->target) ==> !\result; // @{
    ensures !(endpoint_refines(&sub->source,&super->source) && endpoint_refines(&sub->target,&super->target)) &&
            (sub->undirected && endpoint_refines(&sub->source,&super->target)) &&
            endpoint_refines(&sub->target,&super->source) ==> \result; // @{
    ensures !(endpoint_refines(&sub->source,&super->source) && endpoint_refines(&sub->target,&super->target)) &&
            (sub->undirected && endpoint_refines(&sub->source,&super->target)) &&
            !endpoint_refines(&sub->target,&super->source) ==> !\result; // @{
*/
static bool
edge_endpoints_match(const GqlElementType *sub, const GqlElementType *super)
{
	if (endpoint_covers(&sub->source, &super->source) &&
		endpoint_covers(&sub->target, &super->target))
	{
		//@ assert endpoint_refines(&sub->source,&super->source) && endpoint_refines(&sub->target,&super->target);
		return true;
	}
	//@ assert !(endpoint_refines(&sub->source,&super->source) && endpoint_refines(&sub->target,&super->target));
	if (!sub->undirected)
		return false;
	if (!endpoint_covers(&sub->source, &super->target))
	{
		//@ assert !(sub->undirected && endpoint_refines(&sub->source,&super->target));
		return false;
	}
	//@ assert sub->undirected && endpoint_refines(&sub->source,&super->target);
	return endpoint_covers(&sub->target, &super->source);
}

/* §18.1 SR6,14-16. Compare effective keys in both directions. It is
 * sufficient to store declared keys: an inferred key contains labels
 * unique to its declaration, so it cannot trigger a comparison or equal
 * another declared key. An explicit empty key triggers unconditionally. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sub) && \valid_read(super); // @{
    requires \valid_read(&sub->has_key) && \valid_read(&super->has_key); // @{
    requires \valid_read(&sub->undirected) && \valid_read(&super->undirected); // @{
    requires \valid_read(&sub->labels) && \valid_read(&super->labels); // @{
    requires \valid_read(&sub->key_labels) && \valid_read(&super->key_labels); // @{
    requires \valid_read(&sub->property_record) && \valid_read(&super->property_record); // @{
    requires label_names(sub->labels) && label_names(super->labels); // @{
    requires label_names(sub->key_labels) && label_names(super->key_labels); // @{
    requires ordered_labels(sub->labels,super->key_labels) && ordered_labels(sub->labels,super->labels); // @{
    requires \valid_read(sub->property_record) && \valid_read(super->property_record); // @{
    requires property_lists(super->property_record->fields,sub->property_record->fields); // @{
    requires mismatch_index(super->property_record->fields,sub->property_record->fields); // @{
    requires \valid_read(&sub->source) && \valid_read(&super->source); // @{
    requires \valid_read(&sub->target) && \valid_read(&super->target); // @{
    requires endpoint_inputs(&sub->source,&super->source) &&
            endpoint_inputs(&sub->target,&super->target); // @{
    requires sub->undirected ==> endpoint_inputs(&sub->source,&super->target) &&
                                endpoint_inputs(&sub->target,&super->source); // @{
    assigns \nothing; // @{
    ensures !(super->has_key && complete_labels(sub->labels,super->key_labels)) ==> \result; // @{
    ensures (super->has_key && complete_labels(sub->labels,super->key_labels)) && sub->undirected !=
            super->undirected ==> !\result; // @{
    ensures (super->has_key && complete_labels(sub->labels,super->key_labels)) && sub->undirected == super->undirected &&
            (sub->has_key && same_labels(sub->key_labels,super->key_labels)) ==>
            (\result <==> same_labels(sub->labels,super->labels) &&
                         endpoint_rank(sub->property_record,super->property_record) == 0); // @{
    ensures super->has_key && complete_labels(sub->labels,super->key_labels) &&
            !(sub->has_key && same_labels(sub->key_labels,super->key_labels)) &&
            !complete_labels(sub->labels,super->labels) ==> !\result; // @{
    ensures super->has_key && complete_labels(sub->labels,super->key_labels) &&
            !(sub->has_key && same_labels(sub->key_labels,super->key_labels)) &&
            complete_labels(sub->labels,super->labels) &&
            !accepts_properties(super->property_record,sub->property_record) ==> !\result; // @{
    ensures super->has_key && complete_labels(sub->labels,super->key_labels) &&
            !(sub->has_key && same_labels(sub->key_labels,super->key_labels)) &&
            sub->undirected == super->undirected && complete_labels(sub->labels,super->labels) &&
            accepts_properties(super->property_record,sub->property_record) &&
            (endpoint_refines(&sub->source,&super->source) &&
            endpoint_refines(&sub->target,&super->target)) ==> \result; // @{
    ensures super->has_key && complete_labels(sub->labels,super->key_labels) &&
            !(sub->has_key && same_labels(sub->key_labels,super->key_labels)) &&
            !sub->undirected && complete_labels(sub->labels,super->labels) &&
            accepts_properties(super->property_record,sub->property_record) &&
            !(endpoint_refines(&sub->source,&super->source) &&
            endpoint_refines(&sub->target,&super->target)) ==> !\result; // @{
    ensures super->has_key && complete_labels(sub->labels,super->key_labels) &&
            !(sub->has_key && same_labels(sub->key_labels,super->key_labels)) &&
            sub->undirected && complete_labels(sub->labels,super->labels) &&
            accepts_properties(super->property_record,sub->property_record) &&
            !(endpoint_refines(&sub->source,&super->source) &&
            endpoint_refines(&sub->target,&super->target)) &&
            !endpoint_refines(&sub->source,&super->target) ==> !\result; // @{
    ensures super->has_key && complete_labels(sub->labels,super->key_labels) &&
            !(sub->has_key && same_labels(sub->key_labels,super->key_labels)) &&
            sub->undirected == super->undirected && complete_labels(sub->labels,super->labels) &&
            accepts_properties(super->property_record,sub->property_record) &&
            !(endpoint_refines(&sub->source,&super->source) &&
            endpoint_refines(&sub->target,&super->target)) && (sub->undirected &&
            endpoint_refines(&sub->source,&super->target)) &&
            endpoint_refines(&sub->target,&super->source) ==> \result; // @{
    ensures super->has_key && complete_labels(sub->labels,super->key_labels) &&
            !(sub->has_key && same_labels(sub->key_labels,super->key_labels)) &&
            sub->undirected == super->undirected && complete_labels(sub->labels,super->labels) &&
            accepts_properties(super->property_record,sub->property_record) &&
            !(endpoint_refines(&sub->source,&super->source) &&
            endpoint_refines(&sub->target,&super->target)) && (sub->undirected &&
            endpoint_refines(&sub->source,&super->target)) &&
            !endpoint_refines(&sub->target,&super->source) ==> !\result; // @{
*/
static bool
edge_admits(const GqlElementType *sub, const GqlElementType *super)
{
	if (!super->has_key || !contains_type_labels(sub->labels, super->key_labels))
	{
		//@ assert !(super->has_key && complete_labels(sub->labels,super->key_labels));
		return true;
	}
	//@ assert super->has_key && complete_labels(sub->labels,super->key_labels);
	if (sub->undirected != super->undirected)
	{
		//@ assert sub->undirected != super->undirected;
		return false;
	}
	//@ assert sub->undirected == super->undirected;
	if (sub->has_key && same_type_labels(sub->key_labels, super->key_labels))
	{
		//@ assert sub->has_key && same_labels(sub->key_labels,super->key_labels);
		if (!same_type_labels(sub->labels, super->labels))
			return false;
		return gql_type_precedence(sub->property_record, super->property_record) == 0;
	}
	//@ assert !(sub->has_key && same_labels(sub->key_labels,super->key_labels));
	if (!contains_type_labels(sub->labels, super->labels))
	{
		//@ assert !complete_labels(sub->labels,super->labels);
		return false;
	}
	//@ assert complete_labels(sub->labels,super->labels);
	if (!property_shape_matches(super->property_record, sub->property_record))
	{
		//@ assert !accepts_properties(super->property_record,sub->property_record);
		return false;
	}
	//@ assert accepts_properties(super->property_record,sub->property_record);
	return edge_endpoints_match(sub, super);
}

#endif
