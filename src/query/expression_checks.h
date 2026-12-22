/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_EXPRESSION_CHECKS_H
#define PG_GQL_EXPRESSION_CHECKS_H

/* Bindings, correlated CASE runs and first-stage SELECT grouping. */

struct GqlExistsRun
{
	List	   *probes;
	List	   *order;
	List	   *occurrences;	/* Source EXISTS expressions indexed by order. */
	const GqlQuery *ambient_query;	/* Scope used to collect all source occurrences. */
	int			ambient_pattern_end;
	List	   *label_first;
	List	   *label_slots;
	List	   *literal_first;
	List	   *literal_slots;
	List	   *property_first;
	List	   *property_slots;
	List	   *arithmetic_first;
	List	   *arithmetic_slots;
	List	   *arithmetic_program_first;
	List	   *arithmetic_programs;
	List	   *sql_results;
	List	   *result_order;
	List	   *steps;			/* Opcode/operand pairs, indexed by the recursive SQL. */
	List	   *scalar_tests;
	const char *probe_sql;
	const char *row_guard;
	const char *ordinal_sql;
	int			count;
	int			arm_count;
	int			nlabel_values;
	int			result_order_arg;
	bool		selects_arm;
};

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(arm) && \valid_read(arm->left); // @{
    requires arm->left->kind == GQL_SCALAR_REFERENCE ==> \valid_read(arm->left->reference); // @{
    requires arm->left->kind == GQL_SCALAR_REFERENCE && arm->left->reference->exists_run != \null ==>
             \valid_read(arm->left->reference->exists_run); // @{
    assigns \result \from arm,*arm,*arm->left,
            { *p | GqlExpr *p; arm->left->kind == GQL_SCALAR_REFERENCE && p == arm->left->reference },
            { *r | GqlExistsRun *r; arm->left->kind == GQL_SCALAR_REFERENCE &&
              r == arm->left->reference->exists_run && r != \null }; // @{
    ensures \result != \null <==> arm->left->kind == GQL_SCALAR_REFERENCE &&
            arm->left->reference->exists_run != \null && arm->left->reference->exists_run->sql_results != \null; // @{
    ensures \result != \null ==> \result == arm->left->reference->exists_run; // @{
*/
static const GqlExistsRun *
sql_case_run(const GqlScalarExpr *arm)
{
	const GqlExistsRun *run = arm->left->kind == GQL_SCALAR_REFERENCE ?
		arm->left->reference->exists_run : NULL;

	return run != NULL && run->sql_results != NIL ? run : NULL;
}

// codeql[cpp/commented-out-code]
/*@ predicate first_distinct_input{L}(GqlQuery *q) =
          q->is_select && q->distinct && !q->select_without_from && !legacy_select_enabled; // @{
    predicate first_stage_item{L}(GqlExpr *e) =
          e->kind == GQL_EXPR_AGGREGATE || e->unit_scalar || e->has_horizontal_aggregate; // @{
*/

/* §14.12 SR 14–16, 21, 27b. Only the items in RETURN_FIRST
 * participate in its DISTINCT. The input may also carry raw operands
 * for RETURN_LAST and the individual operands of the HAVING test. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires 0 <= type_count(query->projections) <= 2147483647; // @{
    requires first_distinct_input(query) ==>
             (\forall integer j; 0 <= j < type_count(query->projections) ==>
               \valid_read(projection_at(query->projections,j))); // @{
    assigns \nothing; // @{
    ensures \result <==> first_distinct_input(query) &&
            (\exists integer j; 0 <= j < type_count(query->projections) &&
               first_stage_item(projection_at(query->projections,j))); // @{
*/
static bool
select_first_distinct(const GqlQuery *query)
{
	ListCell   *cell;

	if (!query->is_select || !query->distinct || query->select_without_from ||
		gql_legacy_select_grouping)
		return false;
	/*@ loop invariant 0 <= cell_index <= type_count(query->projections);
	    loop invariant \forall integer j; 0 <= j < cell_index ==>
	                     !first_stage_item(projection_at(query->projections,j));
	    loop assigns cell,cell_index;
	    loop variant type_count(query->projections)-cell_index;
	*/
	foreach(cell, query->projections)
	{
		const GqlExpr *item = lfirst(cell);

		if (item->kind == GQL_EXPR_AGGREGATE || item->unit_scalar || item->has_horizontal_aggregate)
			return true;
	}
	return false;
}

// codeql[cpp/commented-out-code]
/*@ predicate no_image_keys{L}(List *m, integer n) =
          n <= 0 || (!image_key(projection_at(m,n-1)) && no_image_keys(m,n-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(query); // @{
    requires 0 <= type_count(query->projections) <= 2147483647; // @{
    requires query->distinct ==> (\forall integer j; 0 <= j < type_count(query->projections) ==>
             readable_result_image(projection_at(query->projections,j))); // @{
    assigns \nothing; // @{
    ensures !\result && query->distinct ==> no_image_keys(query->projections,type_count(query->projections)); // @{
    ensures \result ==> query->distinct && (\exists integer j; // @{
            0 <= j < type_count(query->projections) && image_key(projection_at(query->projections,j))); // @{
*/
static bool
has_image_distinct(const GqlQuery *query)
{
	ListCell   *cell;

	if (query->distinct)
		/*@ loop invariant 0 <= cell_index <= type_count(query->projections);
		    loop invariant no_image_keys(query->projections,cell_index);
		    loop assigns cell,cell_index;
		    loop variant type_count(query->projections)-cell_index;
		*/
		foreach(cell, query->projections)
		{
			if (distinct_image_key(lfirst(cell)))
				return true;
			//@ assert !image_key(projection_at(query->projections,cell_index));
			//@ assert no_image_keys(query->projections,cell_index+1);
		}
	return false;
}

#endif
