/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_MEMBER_CHECKS_H
#define PG_GQL_MEMBER_CHECKS_H

/* Inspect the immediate members of the normalized choice. */

// codeql[cpp/commented-out-code]
/*@ predicate readable_members{L}(List *m) =
      \forall integer i; 0 <= i < type_count(m) ==> \valid_read(type_member(m,i)); // @{
    predicate structural_member{L}(GqlValueType *t) =
      t->family == GQL_TYPED_RECORD || t->family == GQL_TYPED_LIST; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires type != \null ==> \valid_read(type); // @{
    requires type != \null && type->family == GQL_TYPED_ANY ==> readable_members(type->members); // @{
    assigns \nothing; // @{
    ensures type == \null ==> !\result; // @{
    ensures type != \null && type->family != GQL_TYPED_ANY ==> (\result <==> structural_member(type)); // @{
    ensures type != \null && type->family == GQL_TYPED_ANY ==>
            (\result <==> (\exists integer i; 0 <= i < type_count(type->members) &&
                           structural_member(type_member(type->members,i)))); // @{
*/
static bool
has_collection_member(const GqlValueType *type)
{
	int			n;

	if (!type)
		return false;
	if (type->family != GQL_TYPED_ANY)
		return type->family == GQL_TYPED_RECORD || type->family == GQL_TYPED_LIST;
	n = list_length(type->members);

	/*@ loop invariant 0 <= i <= n == type_count(type->members);
	    loop invariant \forall integer j; 0 <= j < i ==> !structural_member(type_member(type->members,j));
	    loop assigns i;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlValueType *member = list_nth(type->members, i);

		if (member->family == GQL_TYPED_RECORD || member->family == GQL_TYPED_LIST)
			return true;
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(type); // @{
    requires type->family == GQL_TYPED_ANY && !type->open && type->members != \null ==> readable_members(type->members); // @{
    assigns \nothing; // @{
    ensures \result <==> type->family == GQL_TYPED_ANY && !type->open && type->members != \null &&
            (\forall integer i; 0 <= i < type_count(type->members) ==> numeric_family(type_member(type->members,i)->family)); // @{
*/
static bool
numeric_alternatives(const GqlValueType *type)
{
	int			n;

	if (type->family != GQL_TYPED_ANY || type->open || !type->members)
		return false;
	n = list_length(type->members);

	/*@ loop invariant 0 <= i <= n == type_count(type->members);
	    loop invariant \forall integer j; 0 <= j < i ==> numeric_family(type_member(type->members,j)->family);
	    loop assigns i;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
		if (!gql_is_numeric_family(((const GqlValueType *) list_nth(type->members, i))->family))
			return false;
	return true;
}

// codeql[cpp/commented-out-code]
/*@ predicate tag_member{L}(GqlValueType *t) =
      (t->family & (GQL_TYPED_TEMPORAL | GQL_TYPED_NODE | GQL_TYPED_EDGE)) != 0; // @{
    predicate tag_choice{L}(GqlScalarExpr *e) =
      e->union_result && e->declared_type != \null && e->union_targets != \null &&
      ((e->union_targets->family & GQL_TYPED_TEMPORAL) != 0 ||
       (\exists integer i; 0 <= i < type_count(e->union_targets->members) &&
        tag_member(type_member(e->union_targets->members,i)))); // @{
    predicate readable_choice{L}(GqlScalarExpr *e) =
      \valid_read(e) && (e->union_result && e->declared_type != \null && e->union_targets != \null ==>
        \valid_read(e->union_targets) && readable_members(e->union_targets->members)); // @{
*/

/* A conditional leaf may choose between a date and a scalar that has
 * exactly the same external JSON representation. Retain the selected
 * partition and the lossless scalar frame until a site succeeds. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(value); // @{
    requires value->kind == GQL_SCALAR_SIMPLE_CASE ==> readable_choice(value->right); // @{
    requires value->kind == GQL_SCALAR_CASE || value->kind == GQL_SCALAR_COALESCE ==> readable_choice(value); // @{
    assigns \nothing; // @{
    ensures value->kind == GQL_SCALAR_SIMPLE_CASE ==> (\result <==> tag_choice(value->right)); // @{
    ensures value->kind == GQL_SCALAR_CASE || value->kind == GQL_SCALAR_COALESCE ==>
            (\result <==> tag_choice(value)); // @{
    ensures value->kind != GQL_SCALAR_CASE && value->kind != GQL_SCALAR_SIMPLE_CASE &&
            value->kind != GQL_SCALAR_COALESCE ==> !\result; // @{
*/
static bool
tagged_assignment_choice(const GqlScalarExpr *value)
{
	const GqlScalarExpr *root;
	int			n;

	if (!is_choice(value))
		return false;
	root = value->kind == GQL_SCALAR_SIMPLE_CASE ? value->right : value;
	if (!root->union_result || !root->declared_type || !root->union_targets)
		return false;
	n = list_length(root->union_targets->members);

	/*@ loop invariant 0 <= i <= n == type_count(root->union_targets->members);
	    loop invariant \forall integer j; 0 <= j < i ==> !tag_member(type_member(root->union_targets->members,j));
	    loop assigns i;
	    loop variant n - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlValueType *t = list_nth(root->union_targets->members, i);

		if (t->family & (GQL_TYPED_TEMPORAL | GQL_TYPED_NODE | GQL_TYPED_EDGE))
			return true;
	}
	return (root->union_targets->family & GQL_TYPED_TEMPORAL) != 0;
}

#endif
