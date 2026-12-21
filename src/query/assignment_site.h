/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ASSIGNMENT_SITE_H
#define PG_GQL_ASSIGNMENT_SITE_H

#ifdef PG_GQL_ASSIGN_SITE_CURSOR_MODEL
/* The proof isolates the program cursor from scalar output writes.
 * The leaf adapter preserves the interpreter and the program window. */
/*@ requires \valid(tree) && assignment_window(tree); // @{
    decreases assignment_remaining(tree); // @{
    assigns tree->next \from tree->next,tree->end,tree->width,
                tree->next[0..assignment_remaining(tree)-1]; // @{
    ensures assignment_window(tree) && assignment_remaining(tree) < \old(assignment_remaining(tree)); // @{
*/
#endif
static int
assign_site(AssignmentTree *tree, bool active, bool check_only)
{
	int			count = assignment_site_count(tree);
	int			first = 0;
	bool		selected = false;

#ifdef PG_GQL_ASSIGN_SITE_CURSOR_MODEL
	/*@ loop invariant 0 <= i <= count;
	    loop invariant assignment_window(tree);
	    loop invariant assignment_remaining(tree) < \at(assignment_remaining(tree),Pre);
	    loop assigns i,first,selected,tree->next;
	    loop variant count-i;
	*/
#endif
	for (int i = 0; i < count; i++)
	{
		int			children = assignment_word(tree);
		int			failure = 0;
		bool		attempt = active && !selected;

		if (children > 0)
		{
			failure = assignment_branch_status(tree);
#ifdef PG_GQL_ASSIGN_SITE_CURSOR_MODEL
			/*@ loop invariant 0 <= j <= children;
			    loop invariant assignment_window(tree);
			    loop invariant assignment_remaining(tree) < \at(assignment_remaining(tree),Pre);
			    loop assigns j,failure,tree->next;
			    loop variant children-j;
			*/
#endif
			for (int j = 0; j < children; j++)
			{
				GqlAssignmentVisit visit = assignment_child_visit(attempt, check_only, failure);
#ifdef PG_GQL_ASSIGN_SITE_CURSOR_MODEL
				//@ ghost int child_remaining = (int) (tree->end - tree->next);
#endif
				int			status = assign_site(tree, visit.active, visit.check_only);

#ifdef PG_GQL_ASSIGN_SITE_CURSOR_MODEL
				//@ assert assignment_remaining(tree) < child_remaining;
#endif
				failure = assignment_child_status(failure, status);
			}
		}
		else
		{
#ifdef PG_GQL_ASSIGN_SITE_CURSOR_MODEL
			//@ ghost const int32 *leaf_start = tree->next;
#endif
			int			n = assignment_word(tree);
			int			tag = assignment_word(tree);
			int			status = assignment_word(tree);
			const int32 *options = NULL;

			if (!assignment_leaf_header_valid(tree->width, n, status, children))
				goto invalid;
			if (children == -1)
			{
				options = assignment_take(tree, 4);
				if (!options)
					goto invalid;
			}
			failure = assign_leaf(tree, n, tag, status, attempt, check_only, options);
#ifdef PG_GQL_ASSIGN_SITE_CURSOR_MODEL
			//@ assert tree->next == leaf_start + (children == -1 ? 7 : 3);
#endif
		}
		if (attempt && !failure)
			selected = true;
		if (failure)
			first = assignment_first_diagnostic(first, failure);
	}
	return selected || !active ? 0 : first;
invalid:
	ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					errmsg("invalid GQL constructor assignment tree")));
	return 0;
}

#endif
