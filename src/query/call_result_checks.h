/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_CALL_RESULT_CHECKS_H
#define PG_GQL_CALL_RESULT_CHECKS_H

/* §15.1 SR 9 as corrected by Cor.1. The caller's record
 * applies even when an explicit scope hides some of its names. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(output) && valid_read_string(name); // @{
    requires !list_for && output->program_input.record != \null ==>
             \valid_read(output->program_input.record); // @{
    requires !list_for && closed_row(output->program_input.record) ==>
             named_fields(output->program_input.record->fields) &&
             comparison_order(output->program_input.record->fields,name); // @{
    assigns \nothing; // @{
    ensures list_for ==> (\result <==> caller_table_name(output,name)); // @{
    ensures !list_for ==> (\result <==> caller_table_name(output,name) ||
             caller_fixed_name(output,name) || caller_inherited_name(output,ambient,name)); // @{
*/
static bool
call_result_name_conflicts(const GqlQuery *output, const GqlBindings *ambient,
						   bool list_for, const char *name)
{
	return select_input_column(output, name, NULL) ||
		(!list_for &&
		 (gql_closed_field_type(output->program_input.record, name) ||
		  (ambient && nested_name_is_inherited(output, ambient, output->ambient_pattern_end, name))));
}

#endif
