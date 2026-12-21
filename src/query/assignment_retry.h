/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ASSIGNMENT_RETRY_H
#define PG_GQL_ASSIGNMENT_RETRY_H

typedef struct GqlAssignmentVisit
{
	bool		active;
	bool		check_only;
} GqlAssignmentVisit;

/* §22.10 GR 4 b i. A conversion failure can precede a later incompatible
 * child. Continue checking compatibility after the failure. A candidate
 * already known to be incompatible only needs to be read, not evaluated. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result.active <==> attempt && failure != GQL_STATUS_INVALID_VALUE_TYPE; // @{
    ensures \result.check_only <==> check_only || failure != 0; // @{
*/
static inline GqlAssignmentVisit
assignment_child_visit(bool attempt, bool check_only, int failure)
{
	return (GqlAssignmentVisit) {
		.active = attempt && failure != GQL_STATUS_INVALID_VALUE_TYPE,
		.check_only = check_only || failure != 0
	};
}

/* Within one candidate, an incompatible child excludes the candidate.
 * Otherwise the earliest failure tells why this candidate failed. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures status == GQL_STATUS_INVALID_VALUE_TYPE ==> \result == status; // @{
    ensures failure == 0 ==> \result == status; // @{
    ensures failure != 0 && status != GQL_STATUS_INVALID_VALUE_TYPE ==> \result == failure; // @{
*/
static inline int
assignment_child_status(int failure, int status)
{
	return !failure || status == GQL_STATUS_INVALID_VALUE_TYPE ? status : failure;
}

/* Across candidates, keep the first failure from a compatible
 * candidate. Incompatibility is the fallback when none are compatible. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures first != 0 && first != GQL_STATUS_INVALID_VALUE_TYPE ==> \result == first; // @{
    ensures first == 0 || first == GQL_STATUS_INVALID_VALUE_TYPE ==> \result == failure; // @{
*/
static inline int
assignment_first_diagnostic(int first, int failure)
{
	return !first || first == GQL_STATUS_INVALID_VALUE_TYPE ? failure : first;
}

#endif
