/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_IMPLICIT_CALL_INPUTS_H
#define PG_GQL_IMPLICIT_CALL_INPUTS_H

/* §15.2 SR 3. Enumerate the declared fixed record of the caller.
 * Parser-local VALUE bindings and columns of the working table continue
 * to use their existing scope sources. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(output); // @{
    requires ambient != \null && output->program_input.record != \null ==>
             \valid_read(output->program_input.record); // @{
    requires has_call_record(output,ambient) ==> named_fields(output->program_input.record->fields) &&
             0 <= type_count(output->program_input.record->fields) < INT32_MAX; // @{
    requires type_count(\null) == 0; // @{
    assigns \result \from output, ambient, { *p | char *p; \valid_read(p) }; // @{
    ensures !has_call_record(output,ambient) ==> \result == \null; // @{
    ensures has_call_record(output,ambient) ==>
            call_name_selection(output,ambient,output->program_input.record->fields,
                                type_count(output->program_input.record->fields),\result); // @{
    ensures (\result == \null) <==> type_count(\result) == 0; // @{
*/
static List *
implicit_call_fixed_inputs(const GqlQuery *output, const GqlBindings *ambient)
{
	const GqlValueType *record = output->program_input.record;
	List	   *names = NIL;
	int			count;

	if (ambient == NULL || record == NULL || record->family != GQL_TYPED_RECORD || record->open)
		return NIL;
	count = list_length(record->fields);
	/*@ loop invariant 0 <= i <= count && count == type_count(record->fields);
	    loop invariant 0 <= type_count(names) <= i;
	    loop invariant (names == \null) <==> type_count(names) == 0;
	    loop invariant type_count(names) == call_name_count(output,ambient,record->fields,i);
	    loop invariant 0 <= wp_call_name_slot < type_count(names) ==>
	         call_name_element(names,wp_call_name_slot) ==
	           call_name_at(output,ambient,record->fields,i,wp_call_name_slot);
	    loop assigns i,names;
	    loop variant count - i;
	*/
	for (int i = 0; i < count; i++)
	{
		const GqlTypeField *field = list_nth(record->fields, i);
		bool		selected = gql_visible_binding_name(field->name) &&
			nested_name_is_inherited(output, ambient, output->ambient_pattern_end, field->name);
		//@ ghost List *previous = names;

		//@ assert selected_call_name(output,ambient,record->fields,i) == (selected ? 1 : 0);
		/*@ assert call_name_count(output,ambient,record->fields,i+1) ==
		           type_count(names) + (selected ? 1 : 0); */
		/*@ assert 0 <= wp_call_name_slot < type_count(names) ==>
		           call_name_at(output,ambient,record->fields,i+1,wp_call_name_slot) ==
		             call_name_at(output,ambient,record->fields,i,wp_call_name_slot); */
		/*@ assert 0 <= wp_call_name_slot < type_count(names) ==>
		           call_name_at(output,ambient,record->fields,i+1,wp_call_name_slot) ==
		             call_name_element(names,wp_call_name_slot); */
		if (selected)
		{
			/*@ assert call_name_at(output,ambient,record->fields,i+1,type_count(names)) ==
			           field->name; */
			names = lappend(names, unconstify(char *, field->name));
			/*@ assert call_name_element(names,type_count(previous)) ==
			           call_name_at(output,ambient,record->fields,i+1,type_count(previous)); */
			/*@ assert 0 <= wp_call_name_slot < type_count(previous) ==>
			           call_name_element(names,wp_call_name_slot) ==
			             call_name_at(output,ambient,record->fields,i+1,wp_call_name_slot); */
		}
		/*@ assert type_count(names) == call_name_count(output,ambient,record->fields,i+1); */
		/*@ assert 0 <= wp_call_name_slot < type_count(names) ==>
		           call_name_element(names,wp_call_name_slot) ==
		             call_name_at(output,ambient,record->fields,i+1,wp_call_name_slot); */
	}
	return names;
}

#endif
