/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ZONED_COMPARISON_CARRIER_H
#define PG_GQL_ZONED_COMPARISON_CARRIER_H

/* The transported zoned instant's descriptor selects its native type. */
// codeql[cpp/commented-out-code]
/*@ requires declared != \null ==> \valid_read(&declared->family); // @{
    assigns \nothing; // @{
    ensures declared != \null && declared->family == GQL_TYPED_ZONED_DATETIME ==>
            \result == TIMESTAMPTZOID; // @{
    ensures declared != \null && declared->family == GQL_TYPED_ZONED_TIME ==>
            \result == TIMETZOID; // @{
    ensures declared == \null || (declared->family != GQL_TYPED_ZONED_DATETIME &&
            declared->family != GQL_TYPED_ZONED_TIME) ==>
            \result == family; // @{
*/
static inline Oid
zoned_comparison_carrier(Oid family, const GqlValueType *declared)
{
	if (declared && declared->family == GQL_TYPED_ZONED_TIME)
		return TIMETZOID;
	return declared && declared->family == GQL_TYPED_ZONED_DATETIME ? TIMESTAMPTZOID : family;
}

#endif /* PG_GQL_ZONED_COMPARISON_CARRIER_H */
