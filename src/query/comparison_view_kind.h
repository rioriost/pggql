/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_COMPARISON_VIEW_KIND_H
#define PG_GQL_COMPARISON_VIEW_KIND_H

typedef enum GqlComparisonViewKind
{
	GQL_COMPARISON_VIEW_NONE,
	GQL_COMPARISON_VIEW_LIST,
	GQL_COMPARISON_VIEW_RECORD,
	GQL_COMPARISON_VIEW_FLOAT,
	GQL_COMPARISON_VIEW_ZONED_DATETIME,
	GQL_COMPARISON_VIEW_ZONED_TIME
} GqlComparisonViewKind;

// codeql[cpp/commented-out-code]
/*@ predicate closed_comparison_view_type{L}(GqlValueType *type) =
      type != \null && !type->open; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires type != \null ==> \valid_read(type); // @{
    assigns \nothing; // @{
    ensures \result == GQL_COMPARISON_VIEW_LIST <==>
            closed_comparison_view_type(type) && type->family == GQL_TYPED_LIST; // @{
    ensures \result == GQL_COMPARISON_VIEW_RECORD <==>
            closed_comparison_view_type(type) && type->family == GQL_TYPED_RECORD; // @{
    ensures \result == GQL_COMPARISON_VIEW_FLOAT <==>
            closed_comparison_view_type(type) && type->family == GQL_TYPED_FLOAT; // @{
    ensures \result == GQL_COMPARISON_VIEW_ZONED_DATETIME <==>
            closed_comparison_view_type(type) && type->family == GQL_TYPED_ZONED_DATETIME; // @{
    ensures \result == GQL_COMPARISON_VIEW_ZONED_TIME <==>
            closed_comparison_view_type(type) && type->family == GQL_TYPED_ZONED_TIME; // @{
    ensures \result == GQL_COMPARISON_VIEW_NONE <==>
            !closed_comparison_view_type(type) ||
            (type->family != GQL_TYPED_LIST && type->family != GQL_TYPED_RECORD &&
             type->family != GQL_TYPED_FLOAT && type->family != GQL_TYPED_ZONED_DATETIME &&
             type->family != GQL_TYPED_ZONED_TIME); // @{
*/
static inline GqlComparisonViewKind
comparison_view_kind(const GqlValueType *type)
{
	if (!type || type->open)
		return GQL_COMPARISON_VIEW_NONE;

	switch (type->family)
	{
		case GQL_TYPED_LIST:
			return GQL_COMPARISON_VIEW_LIST;
		case GQL_TYPED_RECORD:
			return GQL_COMPARISON_VIEW_RECORD;
		case GQL_TYPED_FLOAT:
			return GQL_COMPARISON_VIEW_FLOAT;
		case GQL_TYPED_ZONED_DATETIME:
			return GQL_COMPARISON_VIEW_ZONED_DATETIME;
		case GQL_TYPED_ZONED_TIME:
			return GQL_COMPARISON_VIEW_ZONED_TIME;
		default:
			return GQL_COMPARISON_VIEW_NONE;
	}
}

#endif /* PG_GQL_COMPARISON_VIEW_KIND_H */
