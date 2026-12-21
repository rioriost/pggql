/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_BINDING_LAYOUT_FILL_H
#define PG_GQL_BINDING_LAYOUT_FILL_H

/* Before the host sort, attach each column's original ordinal to the
 * resolved expression. The caller allocates the occupied slots. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(input); // @{
    requires 0 <= count == type_count(input->projections) <= GQL_QUERY_MAX_INPUT_COLUMNS; // @{
    requires \valid(&layout->producer) && \valid(&layout->count); // @{
    requires count == 0 || \valid(&layout->columns[0]+(0..count-1)); // @{
    requires \separated(input,&layout->producer,&layout->count,&layout->columns[0]+(0..count-1)); // @{
    requires \forall integer i; 0 <= i < count ==>
             \valid_read(projection_at(input->projections,i)) &&
             projection_at(input->projections,i)->alias != \null &&
             \separated(projection_at(input->projections,i),&layout->producer,&layout->count,
                        &layout->columns[0]+(0..count-1)); // @{
    assigns layout->producer \from input; // @{
    assigns layout->count \from count; // @{
    assigns layout->columns[0..count-1] \from input,input->projections,count,
             { *p | char *p; \valid_read(p) }; // @{
    ensures layout->producer == input && layout->count == count; // @{
    ensures input->projections == \old(input->projections); // @{
    ensures \forall integer i; 0 <= i < count ==>
             layout->columns[i].field == projection_at(\old(input->projections),i) &&
             layout->columns[i].ordinal == i+1; // @{
*/
static inline void
fill_binding_layout(GqlBindingLayout *layout, const GqlQuery *input, int count)
{
	ListCell   *cell;

	layout->producer = input;
	layout->count = count;
	/*@ loop invariant 0 <= cell_index <= count;
	    loop invariant layout->producer == input && layout->count == count;
	    loop invariant \forall integer j; 0 <= j < cell_index ==>
	                   layout->columns[j].field == projection_at(input->projections,j);
	    loop invariant \forall integer j; 0 <= j < cell_index ==>
	                   layout->columns[j].ordinal == j+1;
	    loop assigns cell, cell_index, layout->columns[0..count-1];
	    loop variant count - cell_index;
	*/
	foreach(cell, input->projections)
	{
		int			i = foreach_current_index(cell);

		layout->columns[i].field = lfirst(cell);
		layout->columns[i].ordinal = i + 1;
		//@ assert layout->columns[i].field == projection_at(input->projections,i);
		//@ assert layout->columns[i].ordinal == i+1;
	}
}

#endif /* PG_GQL_BINDING_LAYOUT_FILL_H */
