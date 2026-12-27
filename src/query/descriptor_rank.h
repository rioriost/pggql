/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_RANK_H
#define PG_GQL_DESCRIPTOR_RANK_H

#include "numeric_precision.h"

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(type); // @{
    assigns \nothing; // @{
    ensures \result <==> type->family == GQL_TYPED_STRING && // @{
            (type->bounds.kind == GQL_BOUND_NONE || // @{
             (type->bounds.lower == 0 && type->bounds.upper == GQL_MAX_STRING_CHARS)); // @{
*/
static bool
full_character_domain(const GqlValueType *type)
{
	return type->family == GQL_TYPED_STRING &&
		(type->bounds.kind == GQL_BOUND_NONE ||
		 (type->bounds.lower == 0 && type->bounds.upper == GQL_MAX_STRING_CHARS));
}

/* §22.20. Maximum length sorts first, then minimum, then nullability. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(x) && \valid_read(y); // @{
    assigns \nothing; // @{
    ensures -1 <= \result <= 1; // @{
    ensures \result == 0 <==> x->maximum == y->maximum && x->minimum == y->minimum && // @{
            x->nullable == y->nullable; // @{
    ensures \result < 0 <==> x->maximum < y->maximum || // @{
            (x->maximum == y->maximum && (x->minimum < y->minimum || // @{
             (x->minimum == y->minimum && !x->nullable && y->nullable))); // @{
*/
static int
character_order(const GqlSimpleDescriptor *x, const GqlSimpleDescriptor *y)
{
	int			diff = compare_int(x->maximum, y->maximum);

	if (!diff)
		diff = compare_int(x->minimum, y->minimum);
	return diff ? diff : (int) x->nullable - (int) y->nullable;
}

/* The general exact descriptor includes the full declared scale.
 * A deferred scale has no concrete decimal precision. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(type); // @{
    requires type->bounds.kind == GQL_BOUND_SIGNED ==> type->bounds.upper >= 1; // @{
    assigns \nothing; // @{
    ensures type->family == GQL_TYPED_FLOAT ==> // @{
            \result == (type->bounds.kind == GQL_BOUND_FLOAT32 ? 23 : 52); // @{
    ensures type->family != GQL_TYPED_FLOAT && type->bounds.kind == GQL_BOUND_SIGNED ==> // @{
            \result == type->bounds.upper - 1; // @{
    ensures type->family != GQL_TYPED_FLOAT && (type->bounds.kind == GQL_BOUND_UNSIGNED || // @{
            type->bounds.kind == GQL_BOUND_DECIMAL || type->bounds.kind == GQL_BOUND_UNSIGNED_DECIMAL) ==> // @{
            \result == type->bounds.upper; // @{
    ensures type->family != GQL_TYPED_FLOAT && type->bounds.kind == GQL_BOUND_NONE ==> // @{
            \result == (0 <= type->scale <= GQL_MAX_DECLARED_EXACT_SCALE ? 131072 + type->scale : -1); // @{
    ensures type->family != GQL_TYPED_FLOAT && type->bounds.kind != GQL_BOUND_NONE && // @{
            type->bounds.kind != GQL_BOUND_SIGNED && type->bounds.kind != GQL_BOUND_UNSIGNED && // @{
            type->bounds.kind != GQL_BOUND_DECIMAL && type->bounds.kind != GQL_BOUND_UNSIGNED_DECIMAL ==> // @{
            \result == -1; // @{
*/
static int64
numeric_precision(const GqlValueType *type)
{
	GqlTypeBounds b = type->bounds;

	if (type->family == GQL_TYPED_FLOAT)
		return floating_precision(b.kind == GQL_BOUND_FLOAT32);
	switch (b.kind)
	{
		case GQL_BOUND_SIGNED:
			return b.upper - 1;
		case GQL_BOUND_UNSIGNED:
		case GQL_BOUND_DECIMAL:
		case GQL_BOUND_UNSIGNED_DECIMAL:
			return b.upper;
		case GQL_BOUND_NONE:
			if (type->scale >= 0 && type->scale <= GQL_MAX_DECLARED_EXACT_SCALE)
				return general_decimal_precision(type->scale);
			break;
		default:
			break;
	}
	return -1;
}

/* Only the ordering of radix^precision matters. For all supported
 * binary precisions (0..256), 3322*d vs 1000*b has exactly the sign
 * of 10^d vs 2^b. At d >= 78 both exceed the binary maximum. See
 * mixed_precision in PggqlFormal.lean. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(type); // @{
    requires type->bounds.kind == GQL_BOUND_SIGNED || type->bounds.kind == GQL_BOUND_UNSIGNED ==> // @{
            1 <= type->bounds.upper <= 256; // @{
    assigns \nothing; // @{
    ensures 0 <= \result; // @{
    ensures type->bounds.kind == GQL_BOUND_SIGNED ==> \result == 1000 * (type->bounds.upper - 1); // @{
    ensures type->bounds.kind == GQL_BOUND_UNSIGNED ==> \result == 1000 * type->bounds.upper; // @{
    ensures type->bounds.kind != GQL_BOUND_SIGNED && type->bounds.kind != GQL_BOUND_UNSIGNED && // @{
            type->family == GQL_TYPED_FLOAT ==> \result == (type->bounds.kind == GQL_BOUND_FLOAT32 ? 23000 : 52000); // @{
    ensures type->family != GQL_TYPED_FLOAT && type->bounds.kind == GQL_BOUND_NONE ==> // @{
            \result == (0 <= type->scale <= GQL_MAX_DECLARED_EXACT_SCALE ? // @{
              (131072 + type->scale <= 2147483647 ? 3322 * (131072 + type->scale) : 9223372036854775806) : // @{
              9223372036854775807); // @{
    ensures type->family != GQL_TYPED_FLOAT && // @{
            (type->bounds.kind == GQL_BOUND_DECIMAL || type->bounds.kind == GQL_BOUND_UNSIGNED_DECIMAL) ==> // @{
            \result == (type->bounds.upper < 0 ? 9223372036854775807 : 3322 * type->bounds.upper); // @{
*/
static int64
precision_units(const GqlValueType *type)
{
	GqlTypeBounds b = type->bounds;
	int64		precision;

	if (b.kind == GQL_BOUND_SIGNED || b.kind == GQL_BOUND_UNSIGNED)
	{
		Assert(b.upper >= 1 && b.upper <= 256);
		return binary_precision_units(b.upper, b.kind == GQL_BOUND_SIGNED);
	}
	precision = numeric_precision(type);
	if (precision < 0)
		return INT64_MAX;
	if (type->family == GQL_TYPED_FLOAT)
		return binary_precision_units((int32_t) precision, false);
	/* Only general decimals can exceed every bounded precision. They
	 * precede the unknown marker and share a rank here. The very next
	 * key in numeric_precedence_step is their full scale, which orders
	 * them exactly since P = 131072 + S. Never multiply a wide P. */
	if (precision > INT32_MAX)
		return INT64_MAX - 1;
	return decimal_precision_units((int32_t) precision);
}

#endif
