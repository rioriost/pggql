/* SPDX-License-Identifier: MIT */

/* The layout adapter models an initialized pointer slot in a
 * PostgreSQL list cell. Sorting by canonical key precedes compaction. */
/*@ axiomatic CanonicalRunObservations {
      logic integer canonical_key(GqlValueType *type);
      logic integer rank_compact_length{L}(WpRankSlot *cells, integer used)
        reads cells[0..used-1];
    }
    predicate rank_run_start{L}(WpRankSlot *cells, integer i) =
        i == 0 || canonical_key(rank_slot_at{L}(cells,i-1)) !=
                  canonical_key(rank_slot_at{L}(cells,i));
    predicate rank_compact_measure{L}(WpRankSlot *cells, integer count) =
        rank_compact_length{L}(cells,0) == 0 &&
        (\forall integer i; 0 <= i < count ==>
          (rank_run_start{L}(cells,i) ==>
            rank_compact_length{L}(cells,i+1) == rank_compact_length{L}(cells,i) + 1) &&
          (!rank_run_start{L}(cells,i) ==>
            rank_compact_length{L}(cells,i+1) == rank_compact_length{L}(cells,i)));
*/
/*@ requires \valid_read(left) && \valid_read(right); // @{
    assigns \result; // @{
    ensures \result == 0 <==> canonical_key(left->value) ==
                              canonical_key(right->value); // @{
*/
extern int canonical_order(const WpRankSlot *left, const WpRankSlot *right);
/*@ assigns \result; // @{
*/
extern bool needs_pair_order(const GqlValueType *type);

#define ListCell WpRankSlot
#define lfirst(slot) ((slot)->value)
#include "../../src/query/rank_compaction.h"
#undef lfirst
#undef ListCell
