/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_JSONB_COMPARISON_H
#define PG_GQL_JSONB_COMPARISON_H

typedef enum GqlJsonbComparison
{
	GQL_JSONB_COMPARE_NULL,
	GQL_JSONB_COMPARE_NUMERIC,
	GQL_JSONB_COMPARE_STRING,
	GQL_JSONB_COMPARE_BOOLEAN,
	GQL_JSONB_COMPARE_CONTAINER,
	GQL_JSONB_COMPARE_INCOMPATIBLE
} GqlJsonbComparison;

/* §19.3. The caller passes scalar views returned by JsonbExtractScalar.
 * A missing view denotes a container. An extracted JSON null produces
 * Unknown even when the other operand would be incompatible. */
// codeql[cpp/commented-out-code]
/*@ predicate jsonb_view_kind{L}(JsonbValue *view, integer kind) =
        view != \null && view->type == kind; // @{
    predicate jsonb_views_match{L}(JsonbValue *left, JsonbValue *right, integer kind) =
        jsonb_view_kind(left,kind) && jsonb_view_kind(right,kind); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires left == \null || (\valid_read(&left->type) && \initialized(&left->type)); // @{
    requires right == \null || (\valid_read(&right->type) && \initialized(&right->type)); // @{
    assigns \nothing; // @{
    ensures (\result == GQL_JSONB_COMPARE_NULL) <==>
        jsonb_view_kind(left,jbvNull) || jsonb_view_kind(right,jbvNull); // @{
    ensures (\result == GQL_JSONB_COMPARE_NUMERIC) <==> jsonb_views_match(left,right,jbvNumeric); // @{
    ensures (\result == GQL_JSONB_COMPARE_STRING) <==> jsonb_views_match(left,right,jbvString); // @{
    ensures (\result == GQL_JSONB_COMPARE_BOOLEAN) <==> jsonb_views_match(left,right,jbvBool); // @{
    ensures (\result == GQL_JSONB_COMPARE_CONTAINER) <==> allow_containers && left == \null && right == \null; // @{
    ensures (\result == GQL_JSONB_COMPARE_INCOMPATIBLE) <==>
        !jsonb_view_kind(left,jbvNull) && !jsonb_view_kind(right,jbvNull) &&
        !jsonb_views_match(left,right,jbvNumeric) && !jsonb_views_match(left,right,jbvString) &&
        !jsonb_views_match(left,right,jbvBool) && !(allow_containers && left == \null && right == \null); // @{
*/
static inline GqlJsonbComparison
gql_jsonb_comparison(const JsonbValue *left, const JsonbValue *right, bool allow_containers)
{
	if ((left && left->type == jbvNull) || (right && right->type == jbvNull))
		return GQL_JSONB_COMPARE_NULL;
	if (!left || !right)
		return allow_containers && !left && !right ?
			GQL_JSONB_COMPARE_CONTAINER : GQL_JSONB_COMPARE_INCOMPATIBLE;
	if (left->type != right->type)
		return GQL_JSONB_COMPARE_INCOMPATIBLE;
	switch (left->type)
	{
		case jbvNumeric:
			return GQL_JSONB_COMPARE_NUMERIC;
		case jbvString:
			return GQL_JSONB_COMPARE_STRING;
		case jbvBool:
			return GQL_JSONB_COMPARE_BOOLEAN;
		default:
			return GQL_JSONB_COMPARE_INCOMPATIBLE;
	}
}

#endif
