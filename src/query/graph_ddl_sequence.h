/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_GRAPH_DDL_SEQUENCE_H
#define PG_GQL_GRAPH_DDL_SEQUENCE_H

/* A mixed catalog sequence must never take the open-graph path
 * merely because the first statement is eligible. */
// codeql[cpp/commented-out-code]
/*@ predicate open_ddl{L}(GqlGraphDdl *d) =
      d->kind == GQL_CREATE_OPEN_GRAPH || d->kind == GQL_DROP_GRAPH ||
      d->kind == GQL_CREATE_SCHEMA || d->kind == GQL_DROP_SCHEMA; // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \forall integer i; 0 <= i < type_count(statements) ==> \valid_read(ddl_at(statements,i)); // @{
    assigns \nothing; // @{
    ensures \result <==> (\forall integer i; 0 <= i < type_count(statements) ==> open_ddl(ddl_at(statements,i))); // @{
*/
bool
gql_is_open_graph_ddl_sequence(const List *statements)
{
	int			n = list_length(statements);

	/*@ loop invariant 0 <= i <= type_count(statements);
	    loop invariant \forall integer j; 0 <= j < i ==> open_ddl(ddl_at(statements,j));
	    loop assigns i;
	    loop variant type_count(statements) - i;
	*/
	for (int i = 0; i < n; i++)
	{
		const GqlGraphDdl *ddl = list_nth(statements, i);

		if (ddl->kind != GQL_CREATE_OPEN_GRAPH && ddl->kind != GQL_DROP_GRAPH &&
			ddl->kind != GQL_CREATE_SCHEMA && ddl->kind != GQL_DROP_SCHEMA)
			return false;
	}
	return true;
}

#endif
