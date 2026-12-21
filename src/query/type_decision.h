/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_TYPE_DECISION_H
#define PG_GQL_TYPE_DECISION_H

#include "numeric_precision.h"
#include "site_domain.h"

/* §22.10. Decide the quantifier before descending. A source union
 * always takes precedence over a target union, allowing each source
 * member to choose a different target. */
typedef enum GqlAssignmentStep
{
	GQL_ASSIGN_NO,
	GQL_ASSIGN_YES,
	GQL_ASSIGN_ALL,
	GQL_ASSIGN_ONE,
	GQL_ASSIGN_SAME
} GqlAssignmentStep;

// codeql[cpp/commented-out-code]
/*@ predicate admissible_nulls{L}(GqlValueType *x, GqlValueType *y, integer store) =
        store != 0 || !x->nullable || y->nullable; // @{
    predicate implicit_pair(integer a, integer b) =
        (numeric_family(a) && numeric_family(b)) ||
        pair_of(a,b,GQL_TYPED_LOCAL_TIME,GQL_TYPED_ZONED_TIME) ||
        pair_of(a,b,GQL_TYPED_LOCAL_DATETIME,GQL_TYPED_ZONED_DATETIME); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(value) && \valid_read(target); // @{
    assigns \nothing; // @{
    ensures !admissible_nulls(value,target,store) ==> \result == GQL_ASSIGN_NO; // @{
    ensures admissible_nulls(value,target,store) && value->family == GQL_TYPED_NULL ==>
            \result == GQL_ASSIGN_YES; // @{
    ensures admissible_nulls(value,target,store) && value->family == GQL_TYPED_ANY && value->open ==>
            \result == ((store || (target->family == GQL_TYPED_ANY && target->open))
                        ? GQL_ASSIGN_YES : GQL_ASSIGN_NO); // @{
    ensures (\result == GQL_ASSIGN_ALL) <==> admissible_nulls(value,target,store) &&
            value->family == GQL_TYPED_ANY && !value->open; // @{
    ensures (\result == GQL_ASSIGN_ONE) <==> admissible_nulls(value,target,store) &&
            value->family != GQL_TYPED_NULL && value->family != GQL_TYPED_ANY &&
            target->family == GQL_TYPED_ANY && !target->open; // @{
    ensures admissible_nulls(value,target,store) && value->family != GQL_TYPED_ANY &&
            target->family == GQL_TYPED_ANY && target->open ==> \result == GQL_ASSIGN_YES; // @{
    ensures admissible_nulls(value,target,store) && value->family != GQL_TYPED_NULL &&
            value->family != GQL_TYPED_ANY && target->family != GQL_TYPED_ANY &&
            value->family != target->family ==>
            ((implicit_pair(value->family,target->family) ==> \result == GQL_ASSIGN_YES) &&
             (!implicit_pair(value->family,target->family) ==> \result == GQL_ASSIGN_NO)); // @{
    ensures admissible_nulls(value,target,store) && value->family != GQL_TYPED_NULL &&
            value->family != GQL_TYPED_ANY && value->family == target->family ==>
            \result == (target->open || (store && value->open) ? GQL_ASSIGN_YES :
                        value->open ? GQL_ASSIGN_NO : GQL_ASSIGN_SAME); // @{
*/
static inline GqlAssignmentStep
assignment_step(const GqlValueType *value, const GqlValueType *target, bool store)
{
	if (!store && !gql_nullability_aligned(value->nullable, target->nullable))
		return GQL_ASSIGN_NO;
	if (value->family == GQL_TYPED_NULL)
		return GQL_ASSIGN_YES;
	if (value->family == GQL_TYPED_ANY)
	{
		if (!value->open)
			return GQL_ASSIGN_ALL;
		return store || (target->family == GQL_TYPED_ANY && target->open) ?
			GQL_ASSIGN_YES : GQL_ASSIGN_NO;
	}
	if (target->family == GQL_TYPED_ANY)
		return target->open ? GQL_ASSIGN_YES : GQL_ASSIGN_ONE;
	if (value->family != target->family)
		return gql_common_family(value->family, target->family) ? GQL_ASSIGN_YES : GQL_ASSIGN_NO;
	if (target->open || (store && value->open))
		return GQL_ASSIGN_YES;
	return value->open ? GQL_ASSIGN_NO : GQL_ASSIGN_SAME;
}

typedef enum GqlListCheck
{
	GQL_LIST_REJECT,
	GQL_LIST_ACCEPT,
	GQL_LIST_DESCEND
} GqlListCheck;

/* §4.12.8. Site compatibility requires identical group markers and
 * identical openness. Directional assignment sees two closed lists
 * here after assignment_step handles unconstrained lists. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(x) && \valid_read(y); // @{
    assigns \nothing; // @{
    ensures sites && (x->group != y->group || x->open != y->open) ==> \result == GQL_LIST_REJECT; // @{
    ensures !sites && !store && x->group && !y->group ==> \result == GQL_LIST_REJECT; // @{
    ensures (\result == GQL_LIST_DESCEND) <==>
            x->element != \null && y->element != \null &&
            (sites ? x->group == y->group && x->open == y->open : store || !x->group || y->group); // @{
    ensures sites && x->group == y->group && x->open == y->open &&
            (x->element == \null || y->element == \null) ==>
            \result == (x->element == y->element ? GQL_LIST_ACCEPT : GQL_LIST_REJECT); // @{
    ensures !sites && (store || !x->group || y->group) && (x->element == \null || y->element == \null)
            ==> \result == GQL_LIST_ACCEPT; // @{
*/
static inline GqlListCheck
list_type_check(const GqlValueType *x, const GqlValueType *y, bool sites, bool store)
{
	if (sites ? x->group != y->group || x->open != y->open : !store && x->group && !y->group)
		return GQL_LIST_REJECT;
	if (x->element && y->element)
		return GQL_LIST_DESCEND;
	return !sites || x->element == y->element ? GQL_LIST_ACCEPT : GQL_LIST_REJECT;
}

/* §22.20. Compare radix-adjusted precision before scale. A tie
 * between an inferred and an explicit full decimal is final even
 * when both nullability flags are equal. Other ties still need the
 * canonical bounds and family comparisons in type_key. */
// codeql[cpp/commented-out-code]
/*@ predicate decimal_alias{L}(GqlValueType *a, GqlValueType *b) =
        a->family == GQL_TYPED_DEC && b->family == GQL_TYPED_DEC &&
        pair_of(a->bounds.kind,b->bounds.kind,GQL_BOUND_NONE,GQL_BOUND_DECIMAL); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(a) && \valid_read(b) && \valid(final); // @{
    requires \separated(a,final) && \separated(b,final); // @{
    assigns *final; // @{
    ensures -1 <= \result <= 1; // @{
    ensures *final <==> x != y || a->scale != b->scale || decimal_alias(a,b); // @{
    ensures x != y ==> \result == (x < y ? -1 : 1); // @{
    ensures x == y && a->scale != b->scale ==> \result == (a->scale < b->scale ? -1 : 1); // @{
    ensures x == y && a->scale == b->scale && decimal_alias(a,b) ==>
             \result == (a->nullable ? 1 : 0) - (b->nullable ? 1 : 0); // @{
    ensures !*final ==> \result == 0; // @{
*/
static inline int
numeric_precedence_step(const GqlValueType *a, const GqlValueType *b, int64 x, int64 y, bool *final)
{
	*final = true;
	if (x != y)
		return compare_int(x, y);
	if (a->scale != b->scale)
		return compare_int(a->scale, b->scale);
	if (a->family == GQL_TYPED_DEC && b->family == GQL_TYPED_DEC &&
		((a->bounds.kind == GQL_BOUND_NONE && b->bounds.kind == GQL_BOUND_DECIMAL) ||
		 (b->bounds.kind == GQL_BOUND_NONE && a->bounds.kind == GQL_BOUND_DECIMAL)))
		return (int) a->nullable - (int) b->nullable;
	*final = false;
	return 0;
}

#endif
