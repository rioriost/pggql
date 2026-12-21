/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PLAN_ARGUMENT_SLOTS_H
#define PG_GQL_PLAN_ARGUMENT_SLOTS_H

/* On a growable plan with its own reserved argument arrays, the slot
 * returned to the caller selects the stored carrier, datum and NULL flag. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(plan) && plan->argument_plan == \null && plan->grow_arguments; // @{
    requires 0 <= plan->nargs < plan->arg_capacity; // @{
    requires \valid(plan->types+(0..plan->arg_capacity-1)) && // @{
             \valid(plan->values+(0..plan->arg_capacity-1)) && // @{
             \valid(plan->nulls+(0..plan->arg_capacity-1)); // @{
    requires \separated(plan,plan->types+(0..plan->arg_capacity-1), // @{
        plan->values+(0..plan->arg_capacity-1),plan->nulls+(0..plan->arg_capacity-1)); // @{
    assigns plan->nargs,plan->types[plan->nargs],plan->values[plan->nargs],plan->nulls[plan->nargs]; // @{
    ensures \result == \old(plan->nargs)+1 && plan->nargs == \result; // @{
    ensures plan->types[\result-1] == type && plan->values[\result-1] == datum; // @{
    ensures plan->nulls[\result-1] == (isnull ? 'n' : ' '); // @{
    ensures plan->arg_capacity == \old(plan->arg_capacity); // @{
    ensures plan->types == \old(plan->types) && plan->values == \old(plan->values) && // @{
            plan->nulls == \old(plan->nulls); // @{
    ensures \forall integer i; 0 <= i < \old(plan->nargs) ==> // @{
            plan->types[i] == \old(plan->types[i]) && plan->values[i] == \old(plan->values[i]) && // @{
            plan->nulls[i] == \old(plan->nulls[i]); // @{
*/
static int
bind_value(GqlQueryPlan *plan, Oid type, Datum datum, bool isnull)
{
	int			index;

	if (plan->argument_plan != NULL)
		plan = plan->argument_plan;
	if (!plan->grow_arguments && plan->nargs >= GQL_QUERY_MAX_ARGS)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("too many GQL plan parameters")));
	if (plan->nargs == plan->arg_capacity)
	{
		if (plan->arg_capacity == 0)
		{
			MemoryContext context = GetMemoryChunkContext(plan);

			plan->arg_capacity = 32;
			plan->types = MemoryContextAlloc(context, plan->arg_capacity * sizeof(Oid));
			plan->values = MemoryContextAlloc(context, plan->arg_capacity * sizeof(Datum));
			plan->nulls = MemoryContextAlloc(context, plan->arg_capacity * sizeof(char));
		}
		else
		{
			plan->arg_capacity *= 2;
			plan->types = repalloc_array(plan->types, Oid, plan->arg_capacity);
			plan->values = repalloc_array(plan->values, Datum, plan->arg_capacity);
			plan->nulls = repalloc_array(plan->nulls, char, plan->arg_capacity);
		}
	}
	index = plan->nargs++;
	plan->types[index] = type;
	plan->values[index] = datum;
	plan->nulls[index] = isnull ? 'n' : ' ';
	return index + 1;
}

#endif /* PG_GQL_PLAN_ARGUMENT_SLOTS_H */
