/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ASSIGNMENT_WORD_H
#define PG_GQL_ASSIGNMENT_WORD_H

/* Read one slot of the assignment program without modifying the input. */

/* §22.10 GR 4 b. A choice belongs to a particular site. A failed child
 * invalidates the entire enclosing alternative. Every successful branch
 * writes the same leaf slots, including a zero tag for discarded NULLs.
 * Parse skipped branches as well, since this function is callable from SQL. */
typedef struct AssignmentTree
{
	const int32 *next;
	const int32 *end;
	int			width;
	Datum	   *input;
	bool	   *nulls;
	Datum	   *converted;
	bool	   *empty;
	Datum	   *tags;
} AssignmentTree;

// codeql[cpp/commented-out-code]
/*@ logic integer assignment_remaining{L}(AssignmentTree *tree) = tree->end-tree->next; // @{
    predicate assignment_window{L}(AssignmentTree *tree) =
        tree->next != \null && \base_addr(tree->next) == \base_addr(tree->end) &&
        0 <= assignment_remaining(tree) <= 2147483647 &&
        \valid_read(tree->next+(0..assignment_remaining(tree)-1)) &&
        \separated(tree,tree->next+(0..assignment_remaining(tree)-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid(tree) && assignment_window(tree); // @{
    assigns tree->next \from tree, tree->next; // @{
    ensures \old(tree->next) != tree->end; // @{
    ensures tree->next == \old(tree->next) + 1; // @{
    ensures \result == \old(*tree->next); // @{
    ensures assignment_window(tree) && assignment_remaining(tree) == \old(assignment_remaining(tree))-1; // @{
*/
static int
assignment_word(AssignmentTree *tree)
{
	if (tree->next == tree->end)
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("incomplete GQL constructor assignment")));
	return *tree->next++;
}

/* Read the site count before checking PostgreSQL's stack limit, as in
 * the recursive traversal. A site must supply at least one alternative. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(tree) && assignment_window(tree); // @{
    assigns tree->next \from tree,tree->next; // @{
    ensures \result > 0 && \result == \old(*tree->next); // @{
    ensures assignment_window(tree) && assignment_remaining(tree) == \old(assignment_remaining(tree))-1; // @{
*/
static inline int
assignment_site_count(AssignmentTree *tree)
{
	int			count = assignment_word(tree);

	check_stack_depth();
	if (count <= 0)
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("invalid GQL constructor assignment tree")));
	return count;
}

/* A positive child count is followed by a discarded-suffix flag.
 * Its word is always consumed, even for an unselected alternative. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(tree) && assignment_window(tree); // @{
    assigns tree->next \from tree,tree->next; // @{
    ensures \result == (\old(*tree->next) == 0 ? 0 : GQL_STATUS_ARRAY_TRUNCATION); // @{
    ensures assignment_window(tree) && assignment_remaining(tree) == \old(assignment_remaining(tree))-1; // @{
*/
static inline int
assignment_branch_status(AssignmentTree *tree)
{
	return assignment_word(tree) ? GQL_STATUS_ARRAY_TRUNCATION : 0;
}

/* Consume a contiguous slice of the remaining program. A truncated
 * slice leaves the cursor unchanged and does not read any payload. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(tree) && words > 0 && tree->next != \null; // @{
    requires \base_addr(tree->next) == \base_addr(tree->end); // @{
    requires 0 <= tree->end-tree->next <= 2147483647; // @{
    requires \valid_read(tree->next+(0..tree->end-tree->next-1)); // @{
    requires \separated(tree,tree->next+(0..tree->end-tree->next-1)); // @{
    assigns tree->next \from tree,tree->next,tree->end,words; // @{
    assigns \result \from tree,tree->next,tree->end,words; // @{
    ensures (\result == \null) <==> \old(tree->end-tree->next) < words; // @{
    ensures \result == \null ==> tree->next == \old(tree->next); // @{
    ensures \result != \null ==> \result == \old(tree->next) && \valid_read(\result+(0..words-1))
            && tree->next == \result+words; // @{
    ensures tree->next != \null && \base_addr(tree->next) == \base_addr(tree->end); // @{
    ensures 0 <= tree->end-tree->next <= \old(tree->end-tree->next); // @{
    ensures \valid_read(tree->next+(0..tree->end-tree->next-1)); // @{
    ensures \separated(tree,tree->next+(0..tree->end-tree->next-1)); // @{
*/
static inline const int32 *
assignment_take(AssignmentTree *tree, int words)
{
	const int32 *start = tree->next;

	if (tree->end - start < words)
		return NULL;
	tree->next += words;
	return start;
}

/* Child count zero describes a leaf with a tag alone. A count of -1
 * adds a scalar candidate. Positive counts are handled as branches. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> 0 <= index < width && 0 <= status <= 3 && -1 <= children <= 0; // @{
*/
static inline bool
assignment_leaf_header_valid(int width, int index, int status, int children)
{
	return index >= 0 && index < width && status >= 0 && status <= 3 &&
		children >= -1 && children <= 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(scalar); // @{
    assigns \nothing; // @{
    ensures \result <==> scalar->kind == GQL_PROPERTY_INT || scalar->kind == GQL_PROPERTY_FLOAT ||
            scalar->kind == GQL_PROPERTY_EXACT; // @{
*/
static bool
property_is_numeric(const GqlPropertyScalar *scalar)
{
	return gql_property_is_numeric(scalar);
}

#endif
