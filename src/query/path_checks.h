/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PATH_CHECKS_H
#define PG_GQL_PATH_CHECKS_H

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(pattern); // @{
    requires \forall integer j; 0 <= j < type_count(pattern->local_modes) ==>
             \valid_read(mode_at(pattern->local_modes,j)); // @{
    assigns \nothing; // @{
    ensures \result <==> (\exists integer j; 0 <= j < type_count(pattern->local_modes) &&
            (mode_at(pattern->local_modes,j)->mode == GQL_PATH_ACYCLIC || mode_at(pattern->local_modes,j)->mode == GQL_PATH_SIMPLE)); // @{
*/
static bool
local_modes_need_node_ids(const GqlPattern *pattern)
{
	int			n = list_length(pattern->local_modes);

	/*@ loop invariant 0 <= i <= n == type_count(pattern->local_modes);
	    loop invariant \forall integer j; 0 <= j < i ==> !(mode_at(pattern->local_modes,j)->mode == GQL_PATH_ACYCLIC || mode_at(pattern->local_modes,j)->mode == GQL_PATH_SIMPLE);
	    loop assigns i;
	    loop variant n-i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlPathModeRange *range = list_nth(pattern->local_modes, i);

		if (range->mode == GQL_PATH_ACYCLIC || range->mode == GQL_PATH_SIMPLE)
			return true;
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ logic integer trails_before{L}(List *m, integer i) =
      i <= 0 ? 0 : trails_before(m,i-1) + (mode_at(m,i-1)->mode == GQL_PATH_TRAIL ? 1 : 0); // @{
    logic integer simple_before{L}(List *m, integer i) =
      i <= 0 ? 0 : simple_before(m,i-1) + (mode_at(m,i-1)->mode == GQL_PATH_SIMPLE ? 1 : 0); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(pattern); // @{
    requires \forall integer j; 0 <= j < type_count(pattern->local_modes) ==>
             \valid_read(mode_at(pattern->local_modes,j)); // @{
    requires \valid(trails) && \valid(node_modes) && \valid(simple); // @{
    requires \separated(trails,node_modes,simple,pattern); // @{
    requires \forall integer j; 0 <= j < type_count(pattern->local_modes) ==>
             \separated(mode_at(pattern->local_modes,j),trails,node_modes,simple); // @{
    requires 0 <= *trails <= 2147483647-type_count(pattern->local_modes); // @{
    requires 0 <= *node_modes <= 2147483647-type_count(pattern->local_modes); // @{
    requires 0 <= *simple <= 2147483647-type_count(pattern->local_modes); // @{
    assigns *trails,*node_modes,*simple; // @{
    ensures *trails == \old(*trails) + trails_before(pattern->local_modes,type_count(pattern->local_modes)); // @{
    ensures *simple == \old(*simple) + simple_before(pattern->local_modes,type_count(pattern->local_modes)); // @{
    ensures *trails + *node_modes == \old(*trails) + \old(*node_modes) + type_count(pattern->local_modes); // @{
*/
static void
count_walk_mode_ranges(const GqlPattern *pattern, int *trails, int *node_modes, int *simple)
{
	int			n = list_length(pattern->local_modes);

	/*@ loop invariant 0 <= i <= n == type_count(pattern->local_modes);
	    loop invariant 0 <= *trails-\at(*trails,Pre) <= i;
	    loop invariant 0 <= *simple-\at(*simple,Pre) <= i;
	    loop invariant 0 <= *node_modes-\at(*node_modes,Pre) <= i;
	    loop invariant *trails == \at(*trails,Pre) + trails_before(pattern->local_modes,i);
	    loop invariant *simple == \at(*simple,Pre) + simple_before(pattern->local_modes,i);
	    loop invariant *trails + *node_modes == \at(*trails,Pre) + \at(*node_modes,Pre) + i;
	    loop assigns i,*trails,*node_modes,*simple;
	    loop variant n-i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlPathModeRange *range = list_nth(pattern->local_modes, i);

		if (range->mode == GQL_PATH_TRAIL)
			(*trails)++;
		else
		{
			(*node_modes)++;
			*simple += range->mode == GQL_PATH_SIMPLE;
		}
	}
}

typedef struct GqlWalkWitnessBounds
{
	int			length_offset;
	int			slice_counts[2]; /* Bounded lengths/edge lists and node lists. */
} GqlWalkWitnessBounds;

typedef struct GqlWalkHistory
{
	int64		length_cut;
	int			slice_states;
	int			node_ids;
	int			edge_ids;
	const GqlQuery *query;
	unsigned int available;
	GqlWalkWitnessBounds witnesses[GQL_QUERY_MAX_PATTERNS];
} GqlWalkHistory;

// codeql[cpp/commented-out-code]
/*@ logic integer clipped_states(integer count, integer factor) =
      count * factor > GQL_QUERY_MAX_WORK ? GQL_QUERY_MAX_WORK+1 : count * factor; // @{
    logic integer larger_cut(integer a, integer b) = a >= b ? a : b; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid(history) && 0 <= history->slice_states <= GQL_QUERY_MAX_WORK+1; // @{
    requires factor >= 0 && history->slice_states * factor <= 9223372036854775807; // @{
    assigns history->slice_states; // @{
    ensures history->slice_states == clipped_states(\old(history->slice_states),factor); // @{
    ensures 0 <= history->slice_states <= GQL_QUERY_MAX_WORK+1; // @{
*/
static void
multiply_walk_states(GqlWalkHistory *history, int64 factor)
{
	history->slice_states = Min(history->slice_states * factor, GQL_QUERY_MAX_WORK + 1);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(expr) && \valid(history) && \separated(expr,history); // @{
    requires 0 <= history->slice_states <= GQL_QUERY_MAX_WORK+1; // @{
    requires 0 <= items && (expr->subpath != \null ==> items <= 2147483645); // @{
    assigns history->length_cut,history->slice_states; // @{
    ensures expr->subpath == \null ==>
            history->length_cut == larger_cut(\old(history->length_cut),items+(nodes ? 0 : 1)) &&
            history->slice_states == \old(history->slice_states); // @{
    ensures expr->subpath != \null ==>
            history->slice_states == clipped_states(\old(history->slice_states),items+2) &&
            history->length_cut == \old(history->length_cut); // @{
*/
static void
regular_id_prefix(const GqlExpr *expr, bool nodes, int items, GqlWalkHistory *history)
{
	if (expr->subpath == NULL)
		history->length_cut = Max(history->length_cut, (int64) items + !nodes);
	else
		multiply_walk_states(history, items + 2);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(bounds) && \valid_read(local) && \separated(bounds,local); // @{
    requires local->subpath != \null ==> bounds->slice_counts[external_nodes] < 2147483647; // @{
    assigns bounds->length_offset,bounds->slice_counts[0..1]; // @{
    ensures local->subpath == \null ==>
            bounds->length_offset == larger_cut(\old(bounds->length_offset),external_nodes && !local_nodes ? 2 : 1); // @{
    ensures local->subpath != \null ==> bounds->length_offset == \old(bounds->length_offset); // @{
    ensures bounds->slice_counts[0] == \old(bounds->slice_counts[0]) + (local->subpath != \null && !external_nodes ? 1 : 0); // @{
    ensures bounds->slice_counts[1] == \old(bounds->slice_counts[1]) + (local->subpath != \null && external_nodes ? 1 : 0); // @{
*/
static void
regular_witness_history(GqlWalkWitnessBounds *bounds, const GqlExpr *local, bool local_nodes, bool external_nodes)
{
	/* Beyond this cutoff the whole path can no longer tie the witness's count. */
	if (local->subpath == NULL)
		bounds->length_offset = Max(bounds->length_offset, external_nodes && !local_nodes ? 2 : 1);
	else
		bounds->slice_counts[external_nodes]++;
}

// codeql[cpp/commented-out-code]
/*@ predicate split_shape{L}(GqlQuery *q, GqlPattern *p) =
      q->npatterns >= 2 && q->mutation == GQL_MUTATION_NONE && q->deferred_pattern_filters == \null &&
      p->nedges != 0 && p->repeat_scopes == \null && p->subpaths == \null &&
      p->local_modes == \null && p->selector == GQL_SELECT_ALL_PATHS; // @{
    logic integer variable_edges{L}(GqlPattern *p, integer n) =
      n <= 0 ? 0 : variable_edges(p,n-1) + (p->edges[n-1].min_hops == p->edges[n-1].max_hops ? 0 : 1); // @{
    predicate no_deferred_edges{L}(GqlPattern *p, integer n) =
      n <= 0 || (p->edges[n-1].deferred_predicate == \null && no_deferred_edges(p,n-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && \valid_read(pattern) && pattern->nedges >= 0; // @{
    requires split_shape(query,pattern) ==> \valid_read(pattern->edges+(0..pattern->nedges-1)); // @{
    assigns \nothing; // @{
    ensures \result ==> split_shape(query,pattern) && no_deferred_edges(pattern,pattern->nedges) &&
            variable_edges(pattern,pattern->nedges) <= 1; // @{
    ensures !\result ==> !split_shape(query,pattern) ||
            (\exists integer i; 0 <= i < pattern->nedges && pattern->edges[i].deferred_predicate != \null) ||
            variable_edges(pattern,pattern->nedges) > 1; // @{
*/
static bool
unique_split_component(const GqlQuery *query, const GqlPattern *pattern)
{
	int			variable = 0;

	if (query->npatterns < 2 || query->mutation != GQL_MUTATION_NONE ||
		query->deferred_pattern_filters != NIL || pattern->nedges == 0 ||
		pattern->repeat_scopes != NIL || pattern->subpaths != NIL ||
		pattern->local_modes != NIL || pattern->selector != GQL_SELECT_ALL_PATHS)
		return false;
	/*@ loop invariant 0 <= i <= pattern->nedges;
	    loop invariant 0 <= variable <= i;
	    loop invariant variable == variable_edges(pattern,i);
	    loop invariant no_deferred_edges(pattern,i);
	    loop assigns i,variable;
	    loop variant pattern->nedges-i;
	*/
	for (int i = 0; i < pattern->nedges; i++)
	{
		if (pattern->edges[i].deferred_predicate != NULL)
			return false;
		if (pattern->edges[i].min_hops != pattern->edges[i].max_hops)
			variable++;
	}
	return variable <= 1;
}

#define GQL_FIXED_SQL_WIDTH_THRESHOLD 64

// codeql[cpp/commented-out-code]
/*@ logic integer match_width{L}(GqlQuery *q, integer start, integer end) =
      end <= start ? 0 : match_width(q,start,end-1) + 1 + q->patterns[end-1].nedges; // @{
    predicate fixed_request{L}(GqlQuery *q) =
      !q->is_select && !q->quantified && q->working_graph.auth_role != 0; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query) && 0 <= first <= end <= query->npatterns; // @{
    requires fixed_request(query) ==> \valid_read(query->patterns+(first..end-1)); // @{
    requires fixed_request(query) ==> (\forall integer i; first <= i < end ==>
             0 <= query->patterns[i].nedges < 2147483647-GQL_FIXED_SQL_WIDTH_THRESHOLD); // @{
    assigns \nothing; // @{
    ensures \result ==> fixed_request(query) &&
            (\exists integer i; first < i <= end && match_width(query,first,i) > GQL_FIXED_SQL_WIDTH_THRESHOLD); // @{
    ensures !\result && fixed_request(query) ==> match_width(query,first,end) <= GQL_FIXED_SQL_WIDTH_THRESHOLD; // @{
*/
static bool
has_wide_fixed_match(const GqlQuery *query, int first, int end)
{
	int			width = 0;

	if (!request_reference_diagnostics(query) || query->quantified)
		return false;
	/*@ loop invariant first <= p <= end;
	    loop invariant 0 <= width <= GQL_FIXED_SQL_WIDTH_THRESHOLD;
	    loop invariant width == match_width(query,first,p);
	    loop assigns p,width;
	    loop variant end-p;
	*/
	for (int p = first; p < end; p++)
	{
		/* Even a path without edges can add a scan and a restored binding. */
		width += 1 + query->patterns[p].nedges;
		//@ assert width == match_width(query,first,p+1);
		if (width > GQL_FIXED_SQL_WIDTH_THRESHOLD)
			return true;
	}
	return false;
}

#endif
