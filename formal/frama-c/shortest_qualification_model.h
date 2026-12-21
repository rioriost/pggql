/* SPDX-License-Identifier: MIT */
#ifndef PGGQL_SHORTEST_QUALIFICATION_MODEL_H
#define PGGQL_SHORTEST_QUALIFICATION_MODEL_H

/* Observe one execution of a prepared, read-only Boolean SELECT.
 * SPI owns the plan, parameter interpretation, result bookkeeping and row
 * lifetime. The model reads the status, count, table and Boolean of that
 * execution. Its assigns clauses describe only this local memory model. */
typedef struct SPITupleTable
{
	HeapTuple  *vals;
	TupleDesc	tupdesc;
} SPITupleTable;

#define SPI_OK_SELECT 5

/*@ axiomatic ShortestQualificationObservation {
      logic integer wp_length_status;
      logic integer wp_length_rows;
      logic SPITupleTable *wp_length_table;
      logic boolean wp_length_isnull;
      logic boolean wp_length_truth;
    }
*/

/*@ requires qualify != \null && read_only && count == 1;
    assigns \result \from qualify, values, nulls, read_only, count;
    ensures \result == wp_length_status;
*/
extern int SPI_execute_plan(SPIPlanPtr qualify, Datum *values, const char *nulls,
							bool read_only, long count);

/*@ assigns \result \from \nothing;
    ensures \result == wp_length_rows;
*/
extern uint64_t wp_length_processed(void);

/*@ assigns \result \from \nothing;
    ensures \result == wp_length_table;
    ensures wp_length_status == SPI_OK_SELECT && wp_length_rows == 1 ==>
      \valid_read(\result) && \valid_read(\result->vals) &&
      \result->vals[0] != \null && \result->tupdesc != \null;
*/
extern SPITupleTable *wp_length_tuptable(void);

/* Only the copied non-null Boolean is interpreted as a Datum. */
/*@ requires \valid_read(wp_length_table) && \valid_read(wp_length_table->vals) && \valid(isnull);
    requires row == wp_length_table->vals[0] && row != \null;
    requires desc == wp_length_table->tupdesc && desc != \null && column == 1;
    assigns *isnull \from row, desc, column;
    assigns \result \from row, desc, column;
    ensures (*isnull != 0) <==> wp_length_isnull;
    ensures !wp_length_isnull ==> \result == (wp_length_truth ? 1 : 0);
*/
extern Datum SPI_getbinval(HeapTuple row, TupleDesc desc, int column, bool *isnull);

/* The caller uses the copied Datum after releasing the SPI-owned table. */
/*@ requires table == wp_length_table && \valid_read(table);
    assigns \nothing;
*/
extern void SPI_freetuptable(SPITupleTable *table);

/*@ assigns \nothing;
    ensures \false;
*/
extern void wp_length_sql_error(void);

/*@ requires qualify == \null || \valid_read(plan);
    behavior unconditional:
      assumes qualify == \null;
      assigns \nothing;
      ensures \result;
    behavior qualified:
      assumes qualify != \null;
      assigns \result \from qualify, plan, plan->values, plan->nulls;
      ensures wp_length_status == SPI_OK_SELECT && wp_length_rows == 1;
      ensures (\result != 0) <==> !wp_length_isnull && wp_length_truth;
    complete behaviors;
    disjoint behaviors;
*/
static bool qualifies_length(SPIPlanPtr qualify, GqlQueryPlan *plan);

#define SPI_processed wp_length_processed()
#define SPI_tuptable wp_length_tuptable()
#define elog(...) wp_length_sql_error()
#define DatumGetBool(value) ((value) != 0)
#include "../../src/query/shortest_qualification.h"
#undef DatumGetBool
#undef elog
#undef SPI_tuptable
#undef SPI_processed
#undef SPI_OK_SELECT

#endif /* PGGQL_SHORTEST_QUALIFICATION_MODEL_H */
