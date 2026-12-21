/* SPDX-License-Identifier: MIT */

/* Observe an immutable variant result for a normalized descriptor.
 * Static variants follow the same shape contract as union members.
 * For a closed union the outer descriptor retains its family and
 * children and its rewritten member list keeps the original length. */
/*@ axiomatic ProjectionField {
      logic integer wp_projected_field_slot;
    }
    predicate projection_closed_union{L}(GqlValueType *source) =
        source->family == GQL_TYPED_ANY && !source->open;
    predicate projection_variant_input{L}(GqlValueType *source) =
        \valid_read(source) && (source->nullable || static_variant_input(source) ||
        (projection_closed_union(source) && 0 <= type_count(source->members) <= INT32_MAX &&
         (\forall integer i; 0 <= i < type_count(source->members) ==>
          static_variant_input(type_member(source->members,i)))));
    predicate projection_variant_shape{L}(GqlValueType *source, GqlValueType *result) =
        \valid_read(result) && result->nullable &&
        (source->nullable ==> result == source) &&
        (!source->nullable ==> \separated(source,result)) &&
        result->family == source->family && result->open == source->open &&
        result->element == source->element &&
        (static_variant_input(source) ==> variant_member_shape(source,result,1)) &&
        (projection_closed_union(source) ==>
            type_count(result->members) == type_count(source->members) &&
            result->fields == source->fields && result->source == source->source &&
            result->target == source->target);
*/
/*@ requires projection_variant_input(type) && nullable;
    assigns \result \from type,*type,nullable;
    ensures projection_variant_shape(type,\result);
    ensures \valid_read(\result) && \result->nullable;
    ensures \result->family == type->family && \result->element == type->element;
    ensures type->nullable ==> \result == type;
    ensures projection_closed_union(type) ==> type_count(\result->members) == type_count(type->members);
*/
extern GqlValueType *wp_projected_variant(GqlValueType *type, bool nullable);

#define gql_type_variant wp_projected_variant
#include "../../src/query/projected_field_type.h"
#undef gql_type_variant
