/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_STATIC_TYPE_SUMMARY_H
#define PG_GQL_STATIC_TYPE_SUMMARY_H

/* The proof adapter observes the original and aligned arguments. */
#ifndef GQL_COMPARE_STATIC_REFERENCE
#define GQL_COMPARE_STATIC_REFERENCE(first, aligned, source) gql_types_compatible(first, aligned)
#endif

/* The common-reference check aligns only the outer nullability.
 * The other descriptor fields are passed to the existing comparator. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(first) && \valid_read(type); // @{
    assigns \nothing; // @{
    ensures \result <==> same_static_reference(first,type); // @{
*/
static bool
static_reference_compatible(const GqlValueType *first, const GqlValueType *type)
{
	GqlValueType material = *type;

	material.nullable = first->nullable;
	return GQL_COMPARE_STATIC_REFERENCE(first, &material, type);
}

#undef GQL_COMPARE_STATIC_REFERENCE

typedef struct GqlStaticTypeSummary
{
	uint32		family;
	int64		scale;
	bool		nullable;
	bool		same_reference;
} GqlStaticTypeSummary;

/* §22.18. Accumulate one nonempty static partition. Family zero
 * denotes rejection. A negative scale denotes an unspecified scale
 * and remains unspecified for the rest of the partition. */
// codeql[cpp/commented-out-code]
/*@ logic integer join_static_family(integer a, integer b) =
        a == 0 || b == GQL_TYPED_ANY ? 0 :
        (a == GQL_TYPED_INT || a == GQL_TYPED_DEC || a == GQL_TYPED_FLOAT) &&
        (b == GQL_TYPED_INT || b == GQL_TYPED_DEC || b == GQL_TYPED_FLOAT) ?
            (a == GQL_TYPED_FLOAT || b == GQL_TYPED_FLOAT ? GQL_TYPED_FLOAT : GQL_TYPED_DEC) :
        a == b ? a :
        ((a == GQL_TYPED_LOCAL_TIME && b == GQL_TYPED_ZONED_TIME) ||
         (a == GQL_TYPED_ZONED_TIME && b == GQL_TYPED_LOCAL_TIME)) ? GQL_TYPED_ZONED_TIME :
        ((a == GQL_TYPED_LOCAL_DATETIME && b == GQL_TYPED_ZONED_DATETIME) ||
         (a == GQL_TYPED_ZONED_DATETIME && b == GQL_TYPED_LOCAL_DATETIME)) ? GQL_TYPED_ZONED_DATETIME :
        0; // @{
    logic integer join_static_scale(integer a, integer b) =
        a < 0 || b < 0 ? -1 : (a >= b ? a : b); // @{
    predicate reference_family(integer family) =
        (family & (GQL_TYPED_NODE | GQL_TYPED_EDGE | GQL_TYPED_GRAPH | GQL_TYPED_TABLE)) != 0; // @{
    axiomatic StaticTypeFolds {
      logic integer static_family_at{L}(List *types, integer n)
        reads { type_member(types,k)->family | integer k; k == 0 || 0 <= k < n };
      logic integer static_scale_at{L}(List *types, integer n)
        reads { type_member(types,k)->scale | integer k; 0 <= k < n };
      axiom static_family_empty{L}: \forall List *types;
        static_family_at(types,0) == type_member(types,0)->family;
      axiom static_scale_empty{L}: \forall List *types;
        static_scale_at(types,0) == 0;
      axiom static_family_next{L}: \forall List *types, integer n;
        0 <= n < type_count(types) ==>
        static_family_at(types,n+1) == join_static_family(static_family_at(types,n),
                                                        type_member(types,n)->family);
      axiom static_scale_next{L}: \forall List *types, integer n;
        0 <= n < type_count(types) ==>
        static_scale_at(types,n+1) == join_static_scale(static_scale_at(types,n),
                                                       type_member(types,n)->scale);
    }
    predicate static_prefix_accepted{L}(List *types, integer n) =
        \forall integer k; 1 <= k <= n ==> static_family_at(types,k) != 0; // @{
    predicate nullable_prefix{L}(List *types, integer n) =
        \exists integer k; 0 <= k < n && type_member(types,k)->nullable; // @{
    predicate consistent_reference_prefix{L}(List *types, integer n) =
        \forall integer k; 0 <= k < n && reference_family(static_family_at(types,k+1)) ==>
        same_static_reference(type_member(types,0),type_member(types,k)); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires type_count(types) > 0; // @{
    requires \forall integer i; 0 <= i < type_count(types) ==> \valid_read(type_member(types,i)); // @{
    assigns \nothing; // @{
    ensures (\result.family != 0) <==> static_prefix_accepted(types,type_count(types)); // @{
    ensures \result.family != 0 ==> \result.family == static_family_at(types,type_count(types)); // @{
    ensures \result.family != 0 ==> \result.scale == static_scale_at(types,type_count(types)); // @{
    ensures \result.family != 0 ==>
        (\result.nullable <==> nullable_prefix(types,type_count(types))); // @{
    ensures \result.family != 0 ==>
        (\result.same_reference <==> consistent_reference_prefix(types,type_count(types))); // @{
*/
static GqlStaticTypeSummary
summarize_static_types(const List *types)
{
	const GqlValueType *first = list_nth(types, 0);
	GqlStaticTypeSummary result = { .family = first->family, .same_reference = true };

	/*@ assert static_scale_at(types,0) == 0; */
	/*@ loop invariant 0 <= i <= type_count(types);
	    loop invariant static_prefix_accepted(types,i);
	    loop invariant result.family == static_family_at(types,i);
	    loop invariant result.scale == static_scale_at(types,i);
	    loop invariant result.scale >= -1;
	    loop invariant result.nullable <==> nullable_prefix(types,i);
	    loop invariant result.same_reference <==> consistent_reference_prefix(types,i);
	    loop assigns i, result;
	    loop variant type_count(types) - i;
	*/
	for (int i = 0; i < list_length(types); i++)
	{
		const GqlValueType *t = list_nth(types, i);

		result.nullable |= t->nullable;
		result.family = gql_common_family(result.family, t->family);
		if (!result.family || t->family == GQL_TYPED_ANY)
		{
			result.family = 0;
			return result;
		}
		if (t->scale < 0)
			result.scale = -1;
		else if (result.scale >= 0)
			result.scale = Max(result.scale, t->scale);
		if (result.family & (GQL_TYPED_NODE | GQL_TYPED_EDGE | GQL_TYPED_GRAPH | GQL_TYPED_TABLE))
			result.same_reference &= static_reference_compatible(first, t);
	}
	return result;
}

#endif
