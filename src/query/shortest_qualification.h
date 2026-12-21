/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_SHORTEST_QUALIFICATION_H
#define PG_GQL_SHORTEST_QUALIFICATION_H

/* A missing plan needs no qualification. A prepared length predicate
 * returns one Boolean column, whose Datum can outlive its tuple table. */
static bool
qualifies_length(SPIPlanPtr qualify, GqlQueryPlan *plan)
{
	bool		isnull;
	Datum		result;

	if (qualify == NULL)
		return true;
	if (SPI_execute_plan(qualify, plan->values, plan->nulls, true, 1) != SPI_OK_SELECT || SPI_processed != 1)
		elog(ERROR, "could not qualify GQL shortest search length range");
	result = SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull);
	SPI_freetuptable(SPI_tuptable);
	return !isnull && DatumGetBool(result);
}

#endif /* PG_GQL_SHORTEST_QUALIFICATION_H */
