/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_CHILDREN_H
#define PG_GQL_DESCRIPTOR_CHILDREN_H

/* Compare the element before the endpoints, and the source before the
 * target. The caller chooses precedence or canonical identity for
 * the whole comparison, including each child. */
// codeql[cpp/commented-out-code]
/*@ predicate readable_descriptor(GqlValueType *child) =
        child == \null || \valid_read(child); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(a) && \valid_read(b); // @{
    requires readable_descriptor(a->element) && readable_descriptor(b->element); // @{
    requires readable_descriptor(a->source) && readable_descriptor(b->source); // @{
    requires readable_descriptor(a->target) && readable_descriptor(b->target); // @{
    assigns \nothing; // @{
    ensures descriptor_key(a->element,b->element,precedence) != 0 ==>
        \result == descriptor_key(a->element,b->element,precedence); // @{
    ensures descriptor_key(a->element,b->element,precedence) == 0 &&
            descriptor_key(a->source,b->source,precedence) != 0 ==>
        \result == descriptor_key(a->source,b->source,precedence); // @{
    ensures descriptor_key(a->element,b->element,precedence) == 0 &&
            descriptor_key(a->source,b->source,precedence) == 0 ==>
        \result == descriptor_key(a->target,b->target,precedence); // @{
    ensures (\result == 0) <==> descriptor_key(a->element,b->element,precedence) == 0 &&
            descriptor_key(a->source,b->source,precedence) == 0 &&
            descriptor_key(a->target,b->target,precedence) == 0; // @{
*/
static inline int
compare_descriptor_children(const GqlValueType *a, const GqlValueType *b, bool precedence)
{
	int			diff = type_key(a->element, b->element, precedence);

	if (!diff)
		diff = type_key(a->source, b->source, precedence);
	if (!diff)
		diff = type_key(a->target, b->target, precedence);
	return diff;
}

/* The canonical field name precedes the type of its value. Preserve
 * the caller's comparison mode when descending into equal names. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(a) && \valid_read(b); // @{
    requires valid_read_string(a->name) && valid_read_string(b->name); // @{
    requires readable_descriptor(a->type) && readable_descriptor(b->type); // @{
    assigns \nothing; // @{
    ensures key_cmp(a->name,b->name) != 0 ==> \result == key_cmp(a->name,b->name); // @{
    ensures key_cmp(a->name,b->name) == 0 ==>
      \result == descriptor_key(a->type,b->type,precedence); // @{
    ensures \result == 0 <==> key_cmp(a->name,b->name) == 0 &&
      descriptor_key(a->type,b->type,precedence) == 0; // @{
*/
static inline int
compare_descriptor_field(const GqlTypeField *a, const GqlTypeField *b, bool precedence)
{
	int			diff = strcmp(a->name, b->name);

	if (!diff)
		diff = type_key(a->type, b->type, precedence);
	return diff;
}

#endif
