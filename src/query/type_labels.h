/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_TYPE_LABELS_H
#define PG_GQL_TYPE_LABELS_H

/* All label set comparisons are made in the same bytewise order. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(left) && \valid_read(right); // @{
    requires valid_read_string(left->label) && valid_read_string(right->label); // @{
    assigns \nothing; // @{
    ensures \result == key_cmp(left->label,right->label); // @{
*/
static int
compare_type_labels(const ListCell *left, const ListCell *right)
{
	return strcmp(lfirst(left), lfirst(right));
}

// codeql[cpp/commented-out-code]
/*@ predicate same_labels(List *a, List *b) =
      type_count(a) == type_count(b) &&
      (\forall integer i; 0 <= i < type_count(a) ==> key_cmp(label_at(a,i),label_at(b,i)) == 0); // @{
    predicate untyped_endpoint{L}(GqlEndpointType *e) =
      e->name == \null && e->labels == \null && !e->has_implication && e->property_record == \null; // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires label_names(left) && label_names(right); // @{
    assigns \nothing; // @{
    ensures \result <==> same_labels(left,right); // @{
*/
static bool
same_type_labels(const List *left, const List *right)
{
	int			n = list_length(left);

	if (n != list_length(right))
		return false;
	/*@ loop invariant 0 <= i <= type_count(left);
	    loop invariant \forall integer j; 0 <= j < i ==> key_cmp(label_at(left,j),label_at(right,j)) == 0;
	    loop assigns i;
	    loop variant type_count(left) - i;
	*/
	for (int i = 0; i < n; i++)
		if (strcmp(list_nth(left, i), list_nth(right, i)) != 0)
			return false;
	return true;
}

/* A resolved endpoint may be constrained to the empty set. Only
 * the completely unspecified endpoint is a wildcard. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(left) && \valid_read(right); // @{
    requires label_names(left->labels) && label_names(right->labels); // @{
    assigns \nothing; // @{
    ensures \result <==> untyped_endpoint(left) || untyped_endpoint(right) ||
            same_labels(left->labels,right->labels); // @{
*/
static bool
endpoint_types_overlap(const GqlEndpointType *left, const GqlEndpointType *right)
{
	return !gql_typed_endpoint(left) || !gql_typed_endpoint(right) ||
		same_type_labels(left->labels, right->labels);
}

/* A missing key set must not match an empty label set. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(node); // @{
    requires label_names(node->labels) && label_names(node->key_labels) && label_names(labels); // @{
    assigns \nothing; // @{
    ensures \result <==> same_labels(node->labels,labels) ||
            (node->key_labels != \null && same_labels(node->key_labels,labels)); // @{
*/
static bool
node_type_matches_labels(const GqlElementType *node, const List *labels)
{
	return same_type_labels(node->labels, labels) ||
		(node->key_labels != NIL && same_type_labels(node->key_labels, labels));
}

/* For each requested label give its position in the first list, or
 * -1 when missing. Common names occur once in both canonical lists
 * and their positions increase strictly. */
// codeql[cpp/commented-out-code]
/*@ predicate ordered_labels(List *a, List *b) =
      (\forall integer i; 0 <= i < type_count(b) ==>
        -1 <= label_position(a,b,i) < type_count(a)) &&
      (\forall integer i,j; 0 <= i < type_count(b) && 0 <= j < type_count(a) ==>
        (key_cmp(label_at(a,j),label_at(b,i)) == 0 <==> label_position(a,b,i) == j)) &&
      (\forall integer i,k; 0 <= i < k < type_count(b) &&
        label_position(a,b,i) >= 0 && label_position(a,b,k) >= 0 ==>
        label_position(a,b,i) < label_position(a,b,k)); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires label_names(labels) && label_names(subset) && ordered_labels(labels,subset); // @{
    assigns \nothing; // @{
    ensures \result <==> (\forall integer i; 0 <= i < type_count(subset) ==>
            label_position(labels,subset,i) >= 0); // @{
*/
static bool
contains_type_labels(const List *labels, const List *subset)
{
	int			i = 0;
	int			n = list_length(labels);
	int			m = list_length(subset);

	/*@ loop invariant 0 <= j <= type_count(labels) && 0 <= i <= type_count(subset);
	    loop invariant \forall integer k; 0 <= k < i ==> 0 <= label_position(labels,subset,k);
	    loop invariant i < type_count(subset) ==> label_position(labels,subset,i) == -1 ||
	                  j <= label_position(labels,subset,i);
	    loop assigns i, j;
	    loop variant type_count(labels) - j;
	*/
	for (int j = 0; j < n && i < m; j++)
		if (strcmp(list_nth(labels, j), list_nth(subset, i)) == 0)
		{
			//@ assert label_position(labels,subset,i) == j;
			//@ assert \forall integer k; 0 <= k < i + 1 ==> 0 <= label_position(labels,subset,k);
			i++;
		}
	return i == m;
}

#endif
