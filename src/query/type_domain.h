/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_TYPE_DOMAIN_H
#define PG_GQL_TYPE_DOMAIN_H

/* §22.19. The single-family operation takes a descriptor's family,
 * never its union membership mask. A zero result means there is no
 * shared static family. A JSONB carrier can still transport a union. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures (\result != 0) <==> family == GQL_TYPED_INT || family == GQL_TYPED_DEC ||
            family == GQL_TYPED_FLOAT; // @{
*/
static inline bool
gql_is_numeric_family(uint32 family)
{
	return family == GQL_TYPED_DEC || family == GQL_TYPED_INT || family == GQL_TYPED_FLOAT;
}

// codeql[cpp/commented-out-code]
/*@ predicate numeric_family(integer x) =
        x == GQL_TYPED_INT || x == GQL_TYPED_DEC || x == GQL_TYPED_FLOAT; // @{
    predicate pair_of(integer a, integer b, integer x, integer y) =
        (a == x && b == y) || (a == y && b == x); // @{
*/
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures numeric_family(a) && numeric_family(b) ==>
            \result == (a == GQL_TYPED_FLOAT || b == GQL_TYPED_FLOAT ? GQL_TYPED_FLOAT : GQL_TYPED_DEC); // @{
    ensures !numeric_family(a) && a == b ==> \result == a; // @{
    ensures pair_of(a, b, GQL_TYPED_LOCAL_TIME, GQL_TYPED_ZONED_TIME) ==>
            \result == GQL_TYPED_ZONED_TIME; // @{
    ensures pair_of(a, b, GQL_TYPED_LOCAL_DATETIME, GQL_TYPED_ZONED_DATETIME) ==>
            \result == GQL_TYPED_ZONED_DATETIME; // @{
    ensures a != b && !(numeric_family(a) && numeric_family(b)) &&
            !pair_of(a, b, GQL_TYPED_LOCAL_TIME, GQL_TYPED_ZONED_TIME) &&
            !pair_of(a, b, GQL_TYPED_LOCAL_DATETIME, GQL_TYPED_ZONED_DATETIME) ==> \result == 0; // @{
*/
static inline uint32
gql_common_family(uint32 a, uint32 b)
{
	if (gql_is_numeric_family(a) && gql_is_numeric_family(b))
		return a == GQL_TYPED_FLOAT || b == GQL_TYPED_FLOAT ? GQL_TYPED_FLOAT : GQL_TYPED_DEC;
	if (a == b)
		return a;
	if ((a == GQL_TYPED_LOCAL_TIME && b == GQL_TYPED_ZONED_TIME) ||
		(a == GQL_TYPED_ZONED_TIME && b == GQL_TYPED_LOCAL_TIME))
		return GQL_TYPED_ZONED_TIME;
	if ((a == GQL_TYPED_LOCAL_DATETIME && b == GQL_TYPED_ZONED_DATETIME) ||
		(a == GQL_TYPED_ZONED_DATETIME && b == GQL_TYPED_LOCAL_DATETIME))
		return GQL_TYPED_ZONED_DATETIME;
	return 0;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures (\result & GQL_TYPED_TEMPORAL) != 0 <==>
            oid == DATEOID || oid == TIMEOID || oid == TIMETZOID ||
            oid == TIMESTAMPOID || oid == TIMESTAMPTZOID; // @{
    ensures oid == INT4OID ==> \result == GQL_TYPED_DEC; // @{
    ensures oid == INT8OID ==> \result == GQL_TYPED_DEC; // @{
    ensures oid == NUMERICOID ==> \result == GQL_TYPED_DEC; // @{
    ensures oid == FLOAT8OID ==> \result == GQL_TYPED_FLOAT; // @{
    ensures oid == TEXTOID ==> \result == GQL_TYPED_STRING; // @{
    ensures oid == BYTEAOID ==> \result == GQL_TYPED_BYTES; // @{
    ensures oid == BOOLOID ==> \result == GQL_TYPED_BOOL; // @{
    ensures oid == DATEOID ==> \result == GQL_TYPED_DATE; // @{
    ensures oid == TIMEOID ==> \result == GQL_TYPED_LOCAL_TIME; // @{
    ensures oid == TIMETZOID ==> \result == GQL_TYPED_ZONED_TIME; // @{
    ensures oid == TIMESTAMPOID ==> \result == GQL_TYPED_LOCAL_DATETIME; // @{
    ensures oid == TIMESTAMPTZOID ==> \result == GQL_TYPED_ZONED_DATETIME; // @{
    ensures oid != INT4OID && oid != INT8OID && oid != NUMERICOID && oid != FLOAT8OID &&
            oid != TEXTOID && oid != BYTEAOID && oid != BOOLOID && oid != DATEOID &&
            oid != TIMEOID && oid != TIMETZOID && oid != TIMESTAMPOID &&
            oid != TIMESTAMPTZOID ==> \result == 0; // @{
*/
static inline uint32
gql_carrier_family(Oid oid)
{
	switch (oid)
	{
		case INT4OID:
		case INT8OID:
		case NUMERICOID: return GQL_TYPED_DEC;
		case FLOAT8OID: return GQL_TYPED_FLOAT;
		case TEXTOID: return GQL_TYPED_STRING;
		case BYTEAOID: return GQL_TYPED_BYTES;
		case BOOLOID: return GQL_TYPED_BOOL;
		case DATEOID: return GQL_TYPED_DATE;
		case TIMEOID: return GQL_TYPED_LOCAL_TIME;
		case TIMETZOID: return GQL_TYPED_ZONED_TIME;
		case TIMESTAMPOID: return GQL_TYPED_LOCAL_DATETIME;
		case TIMESTAMPTZOID: return GQL_TYPED_ZONED_DATETIME;
		default: return 0;	/* Includes ambiguous interval and JSONB. */
	}
}

// codeql[cpp/commented-out-code]
/*@ predicate exact_oid(integer t) = t == INT4OID || t == INT8OID || t == NUMERICOID; // @{
    predicate approximate_pair(integer a, integer b) =
        (a == FLOAT8OID && exact_oid(b)) || (b == FLOAT8OID && exact_oid(a)); // @{
*/
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures left == 0 ==> \result == right; // @{
    ensures right == 0 || left == right ==> \result == left; // @{
    ensures left != right && exact_oid(left) && exact_oid(right) ==> \result == NUMERICOID; // @{
    ensures approximate_pair(left, right) ==> \result == FLOAT8OID; // @{
    ensures pair_of(left, right, TIMEOID, TIMETZOID) ==> \result == TIMETZOID; // @{
    ensures pair_of(left, right, TIMESTAMPOID, TIMESTAMPTZOID) ==> \result == TIMESTAMPTZOID; // @{
    ensures left != 0 && right != 0 && left != right && !(exact_oid(left) && exact_oid(right)) &&
            !approximate_pair(left, right) && !pair_of(left, right, TIMEOID, TIMETZOID) &&
            !pair_of(left, right, TIMESTAMPOID, TIMESTAMPTZOID) ==> \result == JSONBOID; // @{
*/
static inline Oid
gql_combined_carrier(Oid left, Oid right)
{
	if (!OidIsValid(left))
		return right;
	if (!OidIsValid(right) || left == right)
		return left;
	switch (gql_common_family(gql_carrier_family(left), gql_carrier_family(right)))
	{
		case GQL_TYPED_FLOAT: return FLOAT8OID;
		case GQL_TYPED_DEC: return NUMERICOID;
		case GQL_TYPED_ZONED_TIME: return TIMETZOID;
		case GQL_TYPED_ZONED_DATETIME: return TIMESTAMPTZOID;
		default: return JSONBOID;
	}
}

#endif
