/* SPDX-License-Identifier: MIT */

/* The local contract only admits a plan with reserved argument space.
 * WP must prove that this call cannot report a limit or allocate storage. */
/*@ requires \false;
    assigns \nothing;
*/
extern void wp_plan_slot_limit(void);

/*@ requires \false;
    assigns \result \from \nothing;
*/
extern MemoryContext wp_plan_slot_context(const GqlQueryPlan *plan);

/*@ requires \false;
    assigns \nothing;
*/
extern void wp_plan_slot_allocate(MemoryContext context, size_t size);

/*@ requires \false;
    assigns \nothing;
*/
extern void wp_plan_slot_reallocate(size_t size);

#define ereport(...) wp_plan_slot_limit()
#define GetMemoryChunkContext(plan) wp_plan_slot_context(plan)
#define MemoryContextAlloc(context,size) (wp_plan_slot_allocate(context,size), (void *) 0)
#define repalloc_array(data,T,count) ((void) (data), wp_plan_slot_reallocate((count)*sizeof(T)), (T *) 0)
#include "../../src/query/plan_argument_slots.h"
#undef repalloc_array
#undef MemoryContextAlloc
#undef GetMemoryChunkContext
#undef ereport
