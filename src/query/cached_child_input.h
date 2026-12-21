/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_CACHED_CHILD_INPUT_H
#define PG_GQL_CACHED_CHILD_INPUT_H

/* A cached row belongs to the MATCH prefix that produced it.
 * A child uses that row as fixed fields and starts with a unit table. */
/*@ predicate child_cache_hit{L}(GqlBindings *bindings, integer end) =
      bindings->child_record != \null && bindings->child_record_end == end;
*/
/*@ requires \valid(input) && \valid_read(bindings) && \separated(input,bindings);
    requires child_cache_hit(bindings,end) ==>
             material_record(bindings->child_record) &&
             \separated(input,&wp_unit,&wp_value) &&
             \separated(bindings,&wp_unit,&wp_value) &&
             \separated(bindings->child_record,input,&wp_unit,&wp_value);

    behavior different_prefix:
      assumes !child_cache_hit(bindings,end);
      assigns \nothing;
      ensures !\result && *input == \old(*input);

    behavior matching_prefix:
      assumes child_cache_hit(bindings,end);
      assigns *input \from bindings->child_record;
      assigns wp_unit, wp_value;
      ensures \result;
      ensures input->record == \old(bindings->child_record) && material_record(input->record);
      ensures input->table == &wp_value && wp_value.element == &wp_unit;
      ensures wp_value.family == GQL_TYPED_TABLE && !wp_value.open && !wp_value.nullable;
      ensures material_record(&wp_unit) && wp_unit.fields == \null;
      ensures !input->ordered && !input->has_preference && input->preferred == \null;

    complete behaviors;
    disjoint behaviors;
*/
static bool
bind_cached_child_input(GqlWorkingTypes *input, const GqlBindings *bindings, int end)
{
	const GqlValueType *record = bindings->child_record;

	if (record == NULL || bindings->child_record_end != end)
		return false;
	*input = bind_child_record(gql_unit_working_types(), record);
	return true;
}

#endif /* PG_GQL_CACHED_CHILD_INPUT_H */
