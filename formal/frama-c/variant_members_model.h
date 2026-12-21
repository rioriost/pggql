/* SPDX-License-Identifier: MIT */

/* PostgreSQL's allocator gives each newly published descriptor its own
 * storage. In the model, stable observations stand for those immutable
 * results. This adapter is restricted to direct static union members. */
/*@ axiomatic VariantObservations {
      logic integer wp_variant_slot;
      logic GqlValueType *variant_observation(List *members, integer index, integer nullable);
    }
    predicate static_variant_input(GqlValueType *source) =
      \valid_read(source) && (source->family != GQL_TYPED_ANY || source->open) &&
      (source->family == GQL_TYPED_TABLE && !source->open ==>
       \valid_read(source->element) && closed_row(source->element) &&
       !source->element->nullable && source->scale == -1 && source->max_items == -1);


    predicate variant_member_shape(GqlValueType *source, GqlValueType *result, integer nullable) =
      \valid_read(source) && \valid_read(result) &&
      result->family == source->family && result->nullable == nullable &&
      (source->nullable == nullable ==> result == source) &&
      result->element == source->element && result->open == source->open &&
      result->scale == source->scale && result->max_items == source->max_items &&
      (source->family != GQL_TYPED_TABLE || source->open ==>
      result->fields == source->fields &&
      result->members == source->members &&
      result->bounds.kind == source->bounds.kind &&
      result->bounds.lower == source->bounds.lower && result->bounds.upper == source->bounds.upper &&
      result->group == source->group && result->directed == source->directed &&
      result->constraint_sql == source->constraint_sql && result->type_name == source->type_name &&
      result->source == source->source && result->target == source->target && result->labels == source->labels);
*/
/*@ requires static_variant_input(source);
    requires 0 <= i < type_count(members) && type_member(members,i) == source;
    assigns \result \from members,i,source,*source,nullable;
    ensures \result == variant_observation(members,i,nullable);
    ensures variant_member_shape(source,\result,nullable);
    ensures source->nullable == nullable ==> \result == source;
*/
extern GqlValueType *wp_direct_variant(const List *members, int i, GqlValueType *source, bool nullable);
/*@ requires 0 <= type_count(list) < INT32_MAX;
    requires member != \null;
    assigns \result \from list,member;
    ensures \result != \null && type_count(\result) == type_count(list) + 1;
    ensures type_member(\result,type_count(list)) == member;
    ensures \forall integer k; 0 <= k < type_count(list) ==>
            type_member(\result,k) == type_member(list,k);
*/
extern List *wp_append_variant(List *list, GqlValueType *member);
#define gql_type_variant(t,n) wp_direct_variant(members,i,t,n)
#define lappend wp_append_variant
#include "../../src/query/variant_members.h"
#undef lappend
#undef gql_type_variant
