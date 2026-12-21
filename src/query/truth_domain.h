/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_TRUTH_DOMAIN_H
#define PG_GQL_TRUTH_DOMAIN_H

/* Three-valued logic for the compiled evaluator. The ordering of the
 * three states is also the truth order for conjunction and disjunction. */
typedef enum GqlBooleanTruth
{
	GQL_BOOL_FALSE,
	GQL_BOOL_UNKNOWN,
	GQL_BOOL_TRUE
} GqlBooleanTruth;

typedef enum GqlDistinctScalarDomain
{
	GQL_DISTINCT_NO_VALUE = 0,
	GQL_DISTINCT_NUMBER,
	GQL_DISTINCT_STRING,
	GQL_DISTINCT_BOOLEAN,
	GQL_DISTINCT_CONTAINER
} GqlDistinctScalarDomain;

/* §22.12 GR2. A null contributes no type constraint. All three
 * numeric representations are classified as the same domain. The
 * container tag alone says nothing about nested comparability. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures !\result <==> previous != GQL_DISTINCT_NO_VALUE &&
            current != GQL_DISTINCT_NO_VALUE && previous != current; // @{
*/
static inline bool
gql_distinct_domains_compatible(GqlDistinctScalarDomain previous, GqlDistinctScalarDomain current)
{
	return previous == GQL_DISTINCT_NO_VALUE || current == GQL_DISTINCT_NO_VALUE || previous == current;
}

/* §19.3 GR3 g. NULL has already been handled by the caller. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures -1 <= \result <= 1; // @{
    ensures \result == 0 <==> left == right; // @{
    ensures \result == -1 <==> !left && right; // @{
    ensures \result == 1 <==> left && !right; // @{
*/
static inline int
gql_boolean_order(bool left, bool right)
{
	return left == right ? 0 : (left ? 1 : -1);
}

// codeql[cpp/commented-out-code]
/*@ requires GQL_COMPARE_EQ <= op <= GQL_COMPARE_GE; // @{
    assigns \nothing; // @{
    ensures \result == GQL_BOOL_FALSE || \result == GQL_BOOL_TRUE; // @{
    ensures \result == GQL_BOOL_TRUE <==> // @{
        (op == GQL_COMPARE_EQ && order == 0) || (op == GQL_COMPARE_NE && order != 0) || // @{
        (op == GQL_COMPARE_LT && order < 0) || (op == GQL_COMPARE_LE && order <= 0) || // @{
        (op == GQL_COMPARE_GT && order > 0) || (op == GQL_COMPARE_GE && order >= 0); // @{
*/
static inline GqlBooleanTruth
gql_order_truth(GqlComparison op, int order)
{
	bool		result;

	switch (op)
	{
		case GQL_COMPARE_EQ: result = order == 0; break;
		case GQL_COMPARE_NE: result = order != 0; break;
		case GQL_COMPARE_LT: result = order < 0; break;
		case GQL_COMPARE_LE: result = order <= 0; break;
		case GQL_COMPARE_GT: result = order > 0; break;
		case GQL_COMPARE_GE: result = order >= 0; break;
		default: return GQL_BOOL_UNKNOWN;
	}
	return result ? GQL_BOOL_TRUE : GQL_BOOL_FALSE;
}

// codeql[cpp/commented-out-code]
/*@ requires GQL_BOOL_FALSE <= value <= GQL_BOOL_TRUE; // @{
    assigns \nothing; // @{
    ensures \result == GQL_BOOL_TRUE <==> value == GQL_BOOL_FALSE; // @{
    ensures \result == GQL_BOOL_FALSE <==> value == GQL_BOOL_TRUE; // @{
    ensures \result == GQL_BOOL_UNKNOWN <==> value == GQL_BOOL_UNKNOWN; // @{
*/
static inline GqlBooleanTruth
gql_negate_truth(GqlBooleanTruth value)
{
	return GQL_BOOL_TRUE - value;
}

// codeql[cpp/commented-out-code]
/*@ requires GQL_BOOL_FALSE <= left <= GQL_BOOL_TRUE; // @{
    requires GQL_BOOL_FALSE <= right <= GQL_BOOL_TRUE; // @{
    assigns \nothing; // @{
    ensures \result == GQL_BOOL_UNKNOWN <==> left == GQL_BOOL_UNKNOWN || right == GQL_BOOL_UNKNOWN; // @{
    ensures \result == GQL_BOOL_TRUE <==> (left == GQL_BOOL_TRUE && right == GQL_BOOL_FALSE) || // @{
        (left == GQL_BOOL_FALSE && right == GQL_BOOL_TRUE); // @{
    ensures \result == GQL_BOOL_FALSE <==> left == right && left != GQL_BOOL_UNKNOWN; // @{
*/
static inline GqlBooleanTruth
gql_xor_truth(GqlBooleanTruth left, GqlBooleanTruth right)
{
	if (left == GQL_BOOL_UNKNOWN || right == GQL_BOOL_UNKNOWN)
		return GQL_BOOL_UNKNOWN;
	return left != right ? GQL_BOOL_TRUE : GQL_BOOL_FALSE;
}

// codeql[cpp/commented-out-code]
/*@ requires GQL_BOOL_FALSE <= left <= GQL_BOOL_TRUE; // @{
    requires GQL_BOOL_FALSE <= right <= GQL_BOOL_TRUE; // @{
    assigns \nothing; // @{
    ensures GQL_BOOL_FALSE <= \result <= GQL_BOOL_TRUE; // @{
    ensures is_and ==> (\result == GQL_BOOL_FALSE <==> left == GQL_BOOL_FALSE || right == GQL_BOOL_FALSE); // @{
    ensures is_and ==> (\result == GQL_BOOL_TRUE <==> left == GQL_BOOL_TRUE && right == GQL_BOOL_TRUE); // @{
    ensures !is_and ==> (\result == GQL_BOOL_TRUE <==> left == GQL_BOOL_TRUE || right == GQL_BOOL_TRUE); // @{
    ensures !is_and ==> (\result == GQL_BOOL_FALSE <==> left == GQL_BOOL_FALSE && right == GQL_BOOL_FALSE); // @{
    ensures \result == GQL_BOOL_UNKNOWN ==> left == GQL_BOOL_UNKNOWN || right == GQL_BOOL_UNKNOWN; // @{
*/
static inline GqlBooleanTruth
gql_binary_truth(bool is_and, GqlBooleanTruth left, GqlBooleanTruth right)
{
	return is_and ? Min(left, right) : Max(left, right);
}

// codeql[cpp/commented-out-code]
/*@ requires GQL_BOOL_FALSE <= value <= GQL_BOOL_TRUE; // @{
    requires GQL_COMPARE_IS_TRUE <= test <= GQL_COMPARE_IS_NOT_UNKNOWN; // @{
    assigns \nothing; // @{
    ensures \result == GQL_BOOL_FALSE || \result == GQL_BOOL_TRUE; // @{
    ensures \result == GQL_BOOL_TRUE <==> // @{
        (test == GQL_COMPARE_IS_TRUE && value == GQL_BOOL_TRUE) || // @{
        (test == GQL_COMPARE_IS_NOT_TRUE && value != GQL_BOOL_TRUE) || // @{
        (test == GQL_COMPARE_IS_FALSE && value == GQL_BOOL_FALSE) || // @{
        (test == GQL_COMPARE_IS_NOT_FALSE && value != GQL_BOOL_FALSE) || // @{
        (test == GQL_COMPARE_IS_UNKNOWN && value == GQL_BOOL_UNKNOWN) || // @{
        (test == GQL_COMPARE_IS_NOT_UNKNOWN && value != GQL_BOOL_UNKNOWN); // @{
*/
static inline GqlBooleanTruth
gql_truth_result(GqlComparison test, GqlBooleanTruth value)
{
	bool		matches;

	switch (test)
	{
		case GQL_COMPARE_IS_TRUE:
		case GQL_COMPARE_IS_NOT_TRUE:
			matches = (value == GQL_BOOL_TRUE) == (test == GQL_COMPARE_IS_TRUE);
			break;
		case GQL_COMPARE_IS_FALSE:
		case GQL_COMPARE_IS_NOT_FALSE:
			matches = (value == GQL_BOOL_FALSE) == (test == GQL_COMPARE_IS_FALSE);
			break;
		case GQL_COMPARE_IS_UNKNOWN:
		case GQL_COMPARE_IS_NOT_UNKNOWN:
			matches = (value == GQL_BOOL_UNKNOWN) == (test == GQL_COMPARE_IS_UNKNOWN);
			break;
		default:
			return GQL_BOOL_UNKNOWN;
	}
	return matches ? GQL_BOOL_TRUE : GQL_BOOL_FALSE;
}

#endif
