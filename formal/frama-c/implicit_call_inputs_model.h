/* SPDX-License-Identifier: MIT */

/* Observe the inherited scope for each name at the actual pattern
 * boundary. The list model specifies stable, ordered append versions. */
/*@ predicate has_call_record{L}(GqlQuery *output, GqlBindings *ambient) =
      ambient != \null && closed_row(output->program_input.record);
    axiomatic CallNames {
      logic integer wp_call_name_slot;
      logic integer inherited_call_name(GqlQuery *output, GqlBindings *ambient, integer end, char *name);
      logic integer selected_call_name{L}(GqlQuery *output, GqlBindings *ambient, List *fields, integer i) =
        record_field(fields,i)->name[0] == 1 ? 0 :
        inherited_call_name(output,ambient,output->ambient_pattern_end,record_field(fields,i)->name);
      logic integer call_name_count{L}(GqlQuery *output, GqlBindings *ambient, List *fields, integer i)
        reads output->ambient_pattern_end,
              { record_field(fields,j)->name | integer j; 0 <= j < type_count(fields) },
              { record_field(fields,j)->name[0] | integer j; 0 <= j < type_count(fields) };
      logic char *call_name_at{L}(GqlQuery *output, GqlBindings *ambient, List *fields, integer i, integer k)
        reads output->ambient_pattern_end,
              { record_field(fields,j)->name | integer j; 0 <= j < type_count(fields) },
              { record_field(fields,j)->name[0] | integer j; 0 <= j < type_count(fields) };
      logic char *call_name_element(List *names, integer k);
      axiom empty_call_names{L}:
        \forall GqlQuery *output, GqlBindings *ambient, List *fields;
          call_name_count(output,ambient,fields,0) == 0;
      axiom call_name_count_step{L}:
        \forall GqlQuery *output, GqlBindings *ambient, List *fields, integer i;
          0 <= i < type_count(fields) ==>
          call_name_count(output,ambient,fields,i+1) == call_name_count(output,ambient,fields,i) +
            selected_call_name(output,ambient,fields,i);
      axiom call_names_keep_prefix{L}:
        \forall GqlQuery *output, GqlBindings *ambient, List *fields, integer i, k;
          0 <= i < type_count(fields) && 0 <= k < call_name_count(output,ambient,fields,i) ==>
          call_name_at(output,ambient,fields,i+1,k) == call_name_at(output,ambient,fields,i,k);
      axiom call_names_append_selected{L}:
        \forall GqlQuery *output, GqlBindings *ambient, List *fields, integer i;
          0 <= i < type_count(fields) && selected_call_name(output,ambient,fields,i) == 1 ==>
          call_name_at(output,ambient,fields,i+1,call_name_count(output,ambient,fields,i)) ==
            record_field(fields,i)->name;
    }
    predicate call_name_selection{L}(GqlQuery *output, GqlBindings *ambient, List *fields, integer i, List *names) =
      type_count(names) == call_name_count(output,ambient,fields,i) &&
      (0 <= wp_call_name_slot < type_count(names) ==>
        call_name_element(names,wp_call_name_slot) == call_name_at(output,ambient,fields,i,wp_call_name_slot));
*/
/*@ requires ambient != \null && \valid_read(output) && valid_read_string(name);
    assigns \result;
    ensures inherited_call_name(output,ambient,end,name) == (\result ? 1 : 0);
*/
extern bool nested_name_is_inherited(const GqlQuery *output, const GqlBindings *ambient,
									 int end, const char *name);
/*@ requires 0 <= type_count(names) < INT32_MAX;
    assigns \result \from names, name;
    ensures \result != \null && type_count(\result) == type_count(names) + 1;
    ensures call_name_element(\result,type_count(names)) == name;
    ensures \forall integer k; 0 <= k < type_count(names) ==>
            call_name_element(\result,k) == call_name_element(names,k);
*/
extern List *wp_append_call_name(List *names, char *name);

#define list_nth wp_field_at
#define lappend wp_append_call_name
#define unconstify(type,value) ((type) (value))
#include "../../src/query/implicit_call_inputs.h"
#undef unconstify
#undef lappend
#undef list_nth

/* Observe the caller table lookup in its read-only, alias-only mode.
 * The closed fixed record uses the verified field lookup directly. */
/*@ axiomatic CallHeading {
      predicate caller_table_name(GqlQuery *output, char *name);
    }
    predicate caller_fixed_name{L}(GqlQuery *output, char *name) =
      closed_row(output->program_input.record) && !field_miss(output->program_input.record->fields,name);
    predicate caller_inherited_name{L}(GqlQuery *output, GqlBindings *ambient, char *name) =
      ambient != \null && inherited_call_name(output,ambient,output->ambient_pattern_end,name) == 1;
*/
/*@ requires \valid_read(output) && valid_read_string(name) && column == \null;
    assigns \result \from output, name, column, { *p | char *p; \valid_read(p) };
    ensures (\result != \null) <==> caller_table_name(output,name);
*/
extern const GqlExpr *wp_call_result_table_column(const GqlQuery *output, const char *name, int *column);

#define select_input_column wp_call_result_table_column
#include "../../src/query/call_result_checks.h"
#undef select_input_column
