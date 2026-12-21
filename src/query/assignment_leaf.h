/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ASSIGNMENT_LEAF_H
#define PG_GQL_ASSIGNMENT_LEAF_H

/* The planner encodes NULL rejection, reference mismatch and incompatible
 * type as tags 1, 2 and 3. A check-only visit tests compatibility without
 * publishing output or rechecking an already failed conversion. */
// codeql[cpp/commented-out-code]
/*@ logic integer leaf_status(integer status, integer check_only) =
        status == 3 ? GQL_STATUS_INVALID_VALUE_TYPE :
        check_only != 0 ? 0 :
        status == 1 ? ERRCODE_NULL_VALUE_NOT_ALLOWED :
        status == 2 ? GQL_STATUS_INVALID_CONSTRAINT : 0; // @{
    predicate runs_scalar_leaf{L}(AssignmentTree *tree, integer n, integer status,
                                  integer attempt, integer check_only, int32 *options) =
        attempt != 0 && options != \null && leaf_status(status,check_only) == 0 && !tree->nulls[n]; // @{
    predicate assignment_leaf_cursor_unchanged{A,B}(AssignmentTree *tree) =
        \at(tree->next,A) == \at(tree->next,B) && \at(tree->end,A) == \at(tree->end,B) &&
        \at(tree->width,A) == \at(tree->width,B); // @{
    predicate assignment_leaf_window_disjoint{L}(AssignmentTree *tree, integer n) =
        assignment_window(tree) &&
        \separated(tree->next+(0..assignment_remaining(tree)-1),tree->tags+n) &&
        \separated(tree->next+(0..assignment_remaining(tree)-1),tree->empty+n) &&
        \separated(tree->next+(0..assignment_remaining(tree)-1),tree->converted+n); // @{
    predicate assignment_leaf_words_unchanged{A,B}(AssignmentTree *tree) =
        (\forall integer i; 0 <= i < \at(assignment_remaining(tree),A) ==>
            \at(tree->next[i],B) == \at(tree->next[i],A)); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(tree) && 0 <= n < tree->width && 0 <= status <= 3; // @{
    requires \valid_read(tree->nulls+n) && \valid_read(tree->input+n); // @{
    requires \valid(tree->tags+n) && \valid(tree->empty+n) && \valid(tree->converted+n); // @{
    requires \separated(tree,tree->tags+n,tree->empty+n,tree->converted+n,
                        tree->nulls+n,tree->input+n); // @{
    requires options != \null ==> assignment_component_words(options) &&
             \separated(options+(0..3),tree->tags+n,tree->empty+n,tree->converted+n); // @{
    requires runs_scalar_leaf(tree,n,status,attempt,check_only,options) ==> tree->input[n] != 0; // @{
    assigns tree->tags[n],tree->empty[n],tree->converted[n]; // @{
    ensures assignment_leaf_cursor_unchanged{Pre,Post}(tree); // @{
    ensures \old(assignment_leaf_window_disjoint(tree,n)) ==> assignment_window(tree); // @{
    ensures \old(assignment_leaf_window_disjoint(tree,n)) ==> assignment_leaf_words_unchanged{Pre,Post}(tree); // @{
    ensures options != \null ==> (\forall integer i; 0 <= i < 4 ==> options[i] == \old(options[i])); // @{
    ensures !attempt ==> \result == 0; // @{
    ensures attempt && !runs_scalar_leaf(tree,n,status,attempt,check_only,options) ==>
        \result == leaf_status(status,check_only); // @{
    ensures runs_scalar_leaf(tree,n,status,attempt,check_only,options) ==>
        \result == scalar_leaf_status(leaf_frame(tree->input[n]),options,check_only); // @{
    ensures !attempt || check_only ==>
        tree->tags[n] == \old(tree->tags[n]) && tree->empty[n] == \old(tree->empty[n]) &&
        tree->converted[n] == \old(tree->converted[n]); // @{
    ensures attempt && !check_only ==> tree->tags[n] == (Datum)(int32)tag; // @{
    ensures attempt && !check_only ==>
        (tree->empty[n] <==> !runs_scalar_leaf(tree,n,status,attempt,check_only,options) || \result != 0); // @{
    ensures !runs_scalar_leaf(tree,n,status,attempt,check_only,options) || \result != 0 || check_only ==>
        tree->converted[n] == \old(tree->converted[n]); // @{
    ensures runs_scalar_leaf(tree,n,status,attempt,check_only,options) && \result == 0 && !check_only ==>
        tree->converted[n] == leaf_datum(scalar_leaf_result(leaf_frame(tree->input[n]),options,check_only)); // @{
*/
static inline int
assign_leaf(const AssignmentTree *tree, int n, int tag, int status,
			bool attempt, bool check_only, const int32 *options)
{
	int			failure = 0;

	if (!attempt)
		return 0;
	if (!check_only)
	{
		tree->tags[n] = Int32GetDatum(tag);
		tree->empty[n] = true;
	}
	if (status && (!check_only || status == 3))
		failure = status == 1 ? ERRCODE_NULL_VALUE_NOT_ALLOWED :
			status == 2 ? GQL_STATUS_INVALID_CONSTRAINT : GQL_STATUS_INVALID_VALUE_TYPE;
	if (options && !failure && !tree->nulls[n])
	{
		bytea	   *frame = try_assignment(DatumGetByteaPP(tree->input[n]),
										   options, 4, &failure, check_only);

		if (frame && !check_only)
		{
			tree->converted[n] = PointerGetDatum(frame);
			tree->empty[n] = false;
		}
	}
	return failure;
}

#endif
