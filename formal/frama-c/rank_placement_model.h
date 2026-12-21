/* SPDX-License-Identifier: MIT */

/* Logical view of each pointer slot in a PostgreSQL list cell. Its
 * contiguity, storage and length are supplied by the list builder. */
typedef struct WpRankSlot {
	GqlValueType *value;
} WpRankSlot;

/*@ logic GqlValueType *rank_slot_at{L}(WpRankSlot *slots, integer index) =
      slots[index].value;
*/
#define ListCell WpRankSlot
#define lfirst(slot) ((slot)->value)
#include "../../src/query/rank_placement.h"
#undef lfirst
#undef ListCell
