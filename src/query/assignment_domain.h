/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_ASSIGNMENT_DOMAIN_H
#define PG_GQL_ASSIGNMENT_DOMAIN_H

#include "character_domain.h"
#include "decimal_domain.h"

/* §22.10. Validate a decoded target before narrowing or attempting
 * conversion. For unconstrained targets the two bounds are unused. */
// codeql[cpp/commented-out-code]
/*@ predicate assignment_component_fits(integer family, integer kind, integer lower, integer upper) =
        (kind == GQL_BOUND_NONE && (family == GQL_TYPED_BOOL || family == GQL_TYPED_STRING || // @{
         family == GQL_TYPED_DEC || family == GQL_TYPED_FLOAT)) || // @{
        ((family == GQL_TYPED_INT || family == GQL_TYPED_DEC) && // @{
         (((kind == GQL_BOUND_SIGNED || kind == GQL_BOUND_UNSIGNED) && lower == 0 && 1 <= upper <= 256) || // @{
          ((kind == GQL_BOUND_DECIMAL || kind == GQL_BOUND_UNSIGNED_DECIMAL) && 0 <= lower <= 16383 && // @{
           upper > 0 && lower <= upper <= 131072 + lower))) || // @{
        (family == GQL_TYPED_STRING && kind == GQL_BOUND_LENGTH && 0 <= lower <= upper && 1 <= upper <= 131072) || // @{
        (family == GQL_TYPED_FLOAT && kind == GQL_BOUND_FLOAT32 && lower == 0 && upper == 32); // @{
*/
/*@ assigns \nothing; // @{
    ensures \result <==> assignment_component_fits(family,b.kind,b.lower,b.upper); // @{
*/
static inline bool
valid_assignment_component(uint32 family, GqlTypeBounds b)
{
	if (!b.kind)
		return family == GQL_TYPED_BOOL || family == GQL_TYPED_STRING ||
			family == GQL_TYPED_DEC || family == GQL_TYPED_FLOAT;
	if (b.lower < 0 || b.upper < b.lower)
		return false;
	switch (b.kind)
	{
		case GQL_BOUND_SIGNED:
		case GQL_BOUND_UNSIGNED:
			return (family == GQL_TYPED_INT || family == GQL_TYPED_DEC) && !b.lower && b.upper > 0 && b.upper <= 256;
		case GQL_BOUND_DECIMAL:
		case GQL_BOUND_UNSIGNED_DECIMAL:
			return (family == GQL_TYPED_DEC || family == GQL_TYPED_INT) &&
				valid_decimal_dimensions(b.upper, b.lower);
		case GQL_BOUND_FLOAT32:
			return family == GQL_TYPED_FLOAT && !b.lower && b.upper == 32;
		case GQL_BOUND_LENGTH:
			return family == GQL_TYPED_STRING && valid_character_dimensions(b.lower, b.upper);
		default:
			return false;
	}
}

typedef struct GqlAssignmentComponent
{
	uint32		family;
	GqlTypeBounds bounds;
} GqlAssignmentComponent;

/* Every component consumes one family and three encoded bounds. */
// codeql[cpp/commented-out-code]
/*@ predicate assignment_component_words{L}(int32_t *words) =
        \valid_read(words+(0..3)); // @{
    predicate assignment_encoded_component_fits{L}(int32_t *words) =
        assignment_component_fits((uint32) words[0],(GqlBoundKind) words[1],words[2],words[3]); // @{
*/
/*@ requires assignment_component_words(words); // @{
    assigns \nothing; // @{
    ensures \result.family == (uint32) words[0] && \result.bounds.kind == (GqlBoundKind) words[1]; // @{
    ensures \result.bounds.lower == words[2] && \result.bounds.upper == words[3]; // @{
*/
static inline GqlAssignmentComponent
assignment_read_component(const int32_t *words)
{
	return (GqlAssignmentComponent) {words[0], {words[1], words[2], words[3]}};
}

// codeql[cpp/commented-out-code]
/*@ axiomatic AssignmentComponentPosition {
      logic integer wp_assignment_component_slot;
    }
*/
/*@ requires 0 <= count && count % 4 == 0 && \valid_read(words+(0..count-1)); // @{
    assigns \nothing; // @{
    ensures \result && 0 <= wp_assignment_component_slot < count / 4 ==>
        assignment_encoded_component_fits(words+4*wp_assignment_component_slot); // @{
    ensures !\result ==> (\exists integer i; 0 <= i < count / 4 &&
        !assignment_encoded_component_fits(words+4*i)); // @{
*/
static inline bool
assignment_options_valid(const int32_t *words, int count)
{
	int			components = count / 4;

	/*@ loop invariant 0 <= i <= components;
	    loop invariant 0 <= wp_assignment_component_slot < i ==>
	        assignment_encoded_component_fits(words+4*wp_assignment_component_slot);
	    loop assigns i;
	    loop variant components - i;
	*/
	for (int i = 0; i < components; i++)
	{
		const int32_t *candidate = words + 4 * i;
		GqlAssignmentComponent component = assignment_read_component(candidate);
		bool		valid = valid_assignment_component(component.family, component.bounds);

		//@ assert valid <==> assignment_encoded_component_fits(words+4*i);
		if (!valid)
			return false;
	}
	return true;
}

#endif
