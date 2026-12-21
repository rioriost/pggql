/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_SHORTEST_BUDGET_H
#define PG_GQL_SHORTEST_BUDGET_H

typedef enum GqlBfsOutput
{
	GQL_BFS_WITNESSES,
	GQL_BFS_SCALAR_ROWS,
	GQL_BFS_DISTINCT_SCALARS
} GqlBfsOutput;

typedef struct GqlBfs
{
	GqlQuery *query;
	GqlQueryPlan *plan;
	GqlBfsDirect *direct;
	SPIPlanPtr	project;
	TupleDesc	project_desc;
	Datum	   *project_values;
	bool	   *project_nulls;
	GqlBfsOutput output;
	Datum	   *nodes;
	Datum	   *edges;
	Datum	   *path_nodes;
	Datum	   *path_edges;
	GqlBfsParent **choices;
	HTAB	   *viable;
	int			max_states;
	int			states;
	int			min_hops;
	int			max_hops;
	int64		path_limit;
	int64		groups_left;
	int			selected;
	int			batch_rows;
	int			buffer_depth;
	int			rows;
	int			depth;
	int			depth_key_limit;	/* Zero unless depth contributes to the key. */
	void		(*emit) (HeapTuple, TupleDesc, void *);
	void	   *emit_data;
} GqlBfs;

/* §16.3. On a successful search the budget includes explored states
 * as well as selected paths. Server interrupts and exhausted budgets
 * unwind the query and are outside this normal-return contract. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(search); // @{
    requires 0 <= search->states <= search->max_states; // @{
    requires 0 <= count <= search->max_states - search->states; // @{
    assigns search->states; // @{
    ensures search->states == \old(search->states) + count; // @{
    ensures search->states <= search->max_states; // @{
*/
static inline void
charge_states(GqlBfs *search, int count)
{
	CHECK_FOR_INTERRUPTS();
	if (count > search->max_states - search->states)
	{
		close_direct_scan(search->direct);
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL shortest search exceeded max_states (%d)", search->max_states),
				 errhint("Use a smaller hop bound or a larger state bound.")));
	}
	search->states += count;
}

/* A single scalar row can represent many shortest witnesses. Clamp
 * the wide multiplicity before narrowing and respect a counted selector. */
// codeql[cpp/commented-out-code]
/*@ logic integer gql_path_charge(integer paths, integer maximum, integer lim, integer selected) =
        lim > 0 && lim - selected < (paths < maximum ? paths : maximum)
        ? lim - selected : (paths < maximum ? paths : maximum); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid(search); // @{
    requires 0 <= search->selected <= search->states <= search->max_states; // @{
    requires paths >= 0 && (search->path_limit <= 0 || search->selected <= search->path_limit); // @{
    requires gql_path_charge(paths, search->max_states, search->path_limit, search->selected)
             <= search->max_states - search->states; // @{
    assigns search->states, search->selected; // @{
    ensures search->selected == \old(search->selected) +
             gql_path_charge(paths, search->max_states, search->path_limit, \old(search->selected)); // @{
    ensures search->states - search->selected == \old(search->states - search->selected); // @{
    ensures \old(search->selected) <= search->selected <= search->states <= search->max_states; // @{
    ensures search->path_limit > 0 ==> search->selected <= search->path_limit; // @{
*/
static inline void
charge_paths(GqlBfs *search, int64 paths)
{
	int			count = Min(paths, search->max_states);

	if (search->path_limit > 0)
		count = Min(count, search->path_limit - search->selected);
	charge_states(search, count);
	search->selected += count;
}

#endif
