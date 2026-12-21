/* SPDX-License-Identifier: MIT */

/* The native comparator supplies a stable sign for this pair of
 * immutable descriptors. The rank update uses only its sign. */
/*@ axiomatic PairRanks {
      logic integer type_precedence_indicator(GqlValueType *left, GqlValueType *right);
      logic integer later_type_precedes(List *types, integer later, integer earlier) =
        type_precedence_indicator(type_member(types,later),type_member(types,earlier));
      predicate ranked_before(List *types, integer left, integer right) =
        (left > right && later_type_precedes(types,left,right) == 1) ||
        (left < right && later_type_precedes(types,right,left) == 0);
      logic integer later_rank_prefix(List *types, integer later, integer length);
      logic integer ranked_prefix(List *types, integer member, integer length);
      logic integer rank_output_size(List *list) = list == \null ? 0 : type_count(list);
      axiom empty_rank_prefix:
        \forall List *types, integer later; later_rank_prefix(types,later,0) == 0;
      axiom extend_rank_prefix:
        \forall List *types, integer later, length; 0 <= length < later ==>
        later_rank_prefix(types,later,length + 1) == later_rank_prefix(types,later,length) +
          1 - later_type_precedes(types,later,length);
    }
*/
/*@ assigns \result;
    ensures type_precedence_indicator(left,right) == (\result < 0 ? 1 : 0);
*/
extern int gql_type_precedence(const GqlValueType *left, const GqlValueType *right);

/* PostgreSQL creates one more NULL slot without modifying the rank
 * array or the canonical input descriptor sequence. */
/*@ assigns \result \from list, value; // @{
    ensures \result != \null;
    ensures rank_output_size(\result) == rank_output_size(list) + 1; // @{
*/
extern List *lappend(List *list, void *value);
#include "../../src/query/pair_ranks.h"
