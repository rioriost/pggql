/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DECLARATION_FIELDS_H
#define PG_GQL_DECLARATION_FIELDS_H

/* Field resolution in an already loaded graph declaration. */

// codeql[cpp/commented-out-code]
/*@ logic List *element_kinds{L}(GqlGraphDdl *d, integer k) =
          k == 0 ? d->node_types : d->edge_types; // @{
    logic GqlValueType *element_row{L}(List *m, integer i) =
          declaration_at(m,i)->property_record; // @{
    predicate readable_declarations{L}(List *m, char *key) =
          0 <= type_count(m) <= 2147483647 &&
          (\forall integer i; 0 <= i < type_count(m) ==>
             \valid_read(declaration_at(m,i)) &&
             (element_row(m,i) == \null || \valid_read(element_row(m,i))) &&
             (closed_row(element_row(m,i)) ==> named_fields(element_row(m,i)->fields) &&
               comparison_order(element_row(m,i)->fields,key))); // @{
    predicate declaration_miss{L}(List *m, char *key, integer j) =
          \forall integer i; 0 <= i < j && closed_row(element_row(m,i)) ==>
            field_miss(element_row(m,i)->fields,key); // @{
    predicate declaration_absent{L}(List *m, char *key) =
          declaration_miss(m,key,type_count(m)); // @{
    predicate declaration_type{L}(List *m, char *key, GqlValueType *t) =
          \exists integer i,j; 0 <= i < type_count(m) && closed_row(element_row(m,i)) &&
           field_hit(element_row(m,i)->fields,key,j) && record_field(element_row(m,i)->fields,j)->type == t; // @{
*/

/* GG26 is excluded at declaration time: within one graph all occurrences
 * of a key have the same scalar domain, though their nullability can differ.
 * The table CHECK still governs the actual labels and mandatory fields. */
// codeql[cpp/commented-out-code]
/*@ requires ddl != \null ==> \valid_read(ddl) && valid_read_string(key) &&
             readable_declarations(ddl->node_types,key) && readable_declarations(ddl->edge_types,key); // @{
    assigns \result \from ddl,*ddl,key,
            { *declaration_at(m,i) | List *m, integer i; ddl != \null &&
              (m == ddl->node_types || m == ddl->edge_types) && 0 <= i < type_count(m) },
            { *element_row(m,i) | List *m, integer i; ddl != \null &&
              (m == ddl->node_types || m == ddl->edge_types) && 0 <= i < type_count(m) && element_row(m,i) != \null },
            { *record_field(element_row(m,i)->fields,j) | List *m, integer i,j; ddl != \null &&
              (m == ddl->node_types || m == ddl->edge_types) && 0 <= i < type_count(m) &&
              closed_row(element_row(m,i)) && 0 <= j < type_count(element_row(m,i)->fields) }; // @{
    ensures ddl == \null ==> \result == \null; // @{
    ensures ddl != \null && \result == \null ==>
            declaration_absent(ddl->node_types,key) && declaration_absent(ddl->edge_types,key); // @{
    ensures \result != \null ==> declaration_type(ddl->node_types,key,\result) ||
            (declaration_absent(ddl->node_types,key) && declaration_type(ddl->edge_types,key,\result)); // @{
*/
static GqlValueType *
closed_graph_field(const GqlGraphDdl *ddl, const char *key)
{
	if (ddl)
	{
		/*@ loop invariant 0 <= k <= 2;
		    loop invariant k > 0 ==> declaration_absent(ddl->node_types,key);
		    loop invariant k > 1 ==> declaration_absent(ddl->edge_types,key);
		    loop assigns k;
		    loop variant 2-k;
		*/
		for (int k = 0; k < 2; k++)
		{
			ListCell   *cell;

			//@ assert k == 0 ==> element_kinds(ddl,k) == ddl->node_types;
			//@ assert k == 1 ==> element_kinds(ddl,k) == ddl->edge_types;
			//@ assert k == 0 || k == 1;
			//@ assert k == 0 ==> readable_declarations(element_kinds(ddl,k),key);
			//@ assert k == 1 ==> readable_declarations(element_kinds(ddl,k),key);
			/*@ loop invariant 0 <= cell_index <= type_count(element_kinds(ddl,k));
			    loop invariant declaration_miss(element_kinds(ddl,k),key,cell_index);
			    loop assigns cell,cell_index;
			    loop variant type_count(element_kinds(ddl,k))-cell_index;
			*/
			foreach(cell, k ? ddl->edge_types : ddl->node_types)
			{
				const GqlElementType *element = lfirst(cell);
				//@ assert element == declaration_at(element_kinds(ddl,k),cell_index);
				//@ assert \valid_read(element);
				GqlValueType *type = gql_closed_field_type(element->property_record, key);

				if (type)
					return type;
			}
		}
	}
	return NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(plan); // @{
    requires plan->write_declaration != \null ==> \valid_read(plan->write_declaration) && valid_read_string(key) &&
             readable_declarations(plan->write_declaration->node_types,key) && readable_declarations(plan->write_declaration->edge_types,key); // @{
    assigns \result \from plan,plan->write_declaration,*plan->write_declaration,key,
            { *declaration_at(m,i) | List *m, integer i; plan->write_declaration != \null &&
              (m == plan->write_declaration->node_types || m == plan->write_declaration->edge_types) && 0 <= i < type_count(m) },
            { *element_row(m,i) | List *m, integer i; plan->write_declaration != \null &&
              (m == plan->write_declaration->node_types || m == plan->write_declaration->edge_types) && 0 <= i < type_count(m) && element_row(m,i) != \null },
            { *record_field(element_row(m,i)->fields,j) | List *m, integer i,j; plan->write_declaration != \null &&
              (m == plan->write_declaration->node_types || m == plan->write_declaration->edge_types) && 0 <= i < type_count(m) &&
              closed_row(element_row(m,i)) && 0 <= j < type_count(element_row(m,i)->fields) }; // @{
    ensures plan->write_declaration == \null ==> \result == \null; // @{
    ensures plan->write_declaration != \null && \result == \null ==>
            declaration_absent(plan->write_declaration->node_types,key) && declaration_absent(plan->write_declaration->edge_types,key); // @{
    ensures \result != \null ==> declaration_type(plan->write_declaration->node_types,key,\result) ||
            (declaration_absent(plan->write_declaration->node_types,key) && declaration_type(plan->write_declaration->edge_types,key,\result)); // @{
*/
static GqlValueType *
closed_write_field(const GqlQueryPlan *plan, const char *key)
{
	return closed_graph_field(plan->write_declaration, key);
}

#endif
