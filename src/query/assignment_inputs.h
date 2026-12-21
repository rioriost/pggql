/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ASSIGNMENT_INPUTS_H
#define PG_GQL_ASSIGNMENT_INPUTS_H

/* The interpreter takes one input slot per element and a flat array
 * of program words. SQL NULLs in the input slots are meaningful. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(values) && \valid_read(program); // @{
    assigns \nothing; // @{
    ensures \result <==> assignment_array_shape(values,program); // @{
*/
static inline bool
assignment_input_shape(const ArrayType *values, const ArrayType *program)
{
	return ARR_NDIM(values) == 1 && ARR_NDIM(program) == 1 && !ARR_HASNULL(program);
}

/* Program length and input width are separate counts. Keep the
 * entire program window while deconstructing the input slots. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(tree) && \valid_read(values) && \valid_read(program); // @{
    requires assignment_array_shape(values,program); // @{
    requires 0 <= assignment_array_length(values) <= 2147483647; // @{
    requires 0 <= assignment_array_length(program) <= 2147483647; // @{
    requires assignment_array_words(program) != \null &&
             \valid_read(assignment_array_words(program)+(0..assignment_array_length(program)-1)); // @{
    requires \valid_read(assignment_array_slots(values)+(0..assignment_array_length(values)-1)) &&
             \valid_read(assignment_array_nulls(values)+(0..assignment_array_length(values)-1)); // @{
    requires \separated(tree,values,program,
                         assignment_array_words(program)+(0..assignment_array_length(program)-1),
                         assignment_array_slots(values)+(0..assignment_array_length(values)-1),
                         assignment_array_nulls(values)+(0..assignment_array_length(values)-1)); // @{
    assigns tree->next,tree->end \from program,*program; // @{
    assigns tree->input,tree->nulls,tree->width \from values,*values; // @{
    ensures tree->next == assignment_array_words(program); // @{
    ensures tree->end == tree->next+assignment_array_length(program); // @{
    ensures tree->width == assignment_array_length(values); // @{
    ensures tree->input == assignment_array_slots(values) && tree->nulls == assignment_array_nulls(values); // @{
    ensures \valid_read(tree->input+(0..tree->width-1)) && \valid_read(tree->nulls+(0..tree->width-1)); // @{
    ensures tree->next != \null && \base_addr(tree->next) == \base_addr(tree->end); // @{
    ensures 0 <= tree->end-tree->next <= 2147483647; // @{
    ensures \valid_read(tree->next+(0..tree->end-tree->next-1)); // @{
    ensures \separated(tree,tree->next+(0..tree->end-tree->next-1)); // @{
*/
static inline void
assignment_read_inputs(AssignmentTree *tree, ArrayType *values, ArrayType *program)
{
	Datum	   *input;
	bool	   *nulls;
	int			width;

	deconstruct_array(values, ARR_ELEMTYPE(values), -1, false, TYPALIGN_INT,
					  &input, &nulls, &width);
	tree->next = (const int32 *) ARR_DATA_PTR(program);
	tree->end = tree->next + ARR_DIMS(program)[0];
	tree->input = input;
	tree->nulls = nulls;
	tree->width = width;
}

/* The output arrays come from distinct allocations. Keep the
 * cursor and input slots when publishing their addresses. */
// codeql[cpp/commented-out-code]
/*@ predicate assignment_output_bases{L}(AssignmentTree *tree, Datum *converted, bool *empty, Datum *tags) =
      tree->width > 0 ==> (
         \base_addr(converted) != \base_addr(tree) && \base_addr(empty) != \base_addr(tree) &&
         \base_addr(tags) != \base_addr(tree) &&
         \base_addr(converted) != \base_addr(tree->input) && \base_addr(empty) != \base_addr(tree->input) &&
         \base_addr(tags) != \base_addr(tree->input) &&
         \base_addr(converted) != \base_addr(tree->nulls) && \base_addr(empty) != \base_addr(tree->nulls) &&
         \base_addr(tags) != \base_addr(tree->nulls) &&
         \base_addr(converted) != \base_addr(tree->end) && \base_addr(empty) != \base_addr(tree->end) &&
         \base_addr(tags) != \base_addr(tree->end) &&
         \base_addr(converted) != \base_addr(empty) && \base_addr(converted) != \base_addr(tags) &&
         \base_addr(empty) != \base_addr(tags)); // @{
*/
/*@ requires \valid(tree) && assignment_window(tree) && 0 <= tree->width; // @{
    requires \valid(converted+(0..tree->width-1)) && \valid(empty+(0..tree->width-1)) &&
             \valid(tags+(0..tree->width-1)); // @{
    requires assignment_output_bases(tree,converted,empty,tags); // @{
    assigns tree->converted \from converted; // @{
    assigns tree->empty \from empty; // @{
    assigns tree->tags \from tags; // @{
    ensures tree->converted == converted && tree->empty == empty && tree->tags == tags; // @{
    ensures tree->next == \old(tree->next) && tree->end == \old(tree->end) &&
            tree->width == \old(tree->width); // @{
    ensures tree->input == \old(tree->input) && tree->nulls == \old(tree->nulls); // @{
    ensures assignment_window(tree); // @{
    ensures \forall integer i; 0 <= i < assignment_remaining(tree) ==>
            tree->next[i] == \old(tree->next[i]); // @{
    ensures \valid(tree->converted+(0..tree->width-1)) &&
            \valid(tree->empty+(0..tree->width-1)) &&
            \valid(tree->tags+(0..tree->width-1)); // @{
    ensures assignment_output_bases(tree,tree->converted,tree->empty,tree->tags); // @{
*/
static inline void
assignment_set_output_slots(AssignmentTree *tree, Datum *converted, bool *empty, Datum *tags)
{
	tree->converted = converted;
	tree->empty = empty;
	tree->tags = tags;
}

#endif
