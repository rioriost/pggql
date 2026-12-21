/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_AGGREGATE_NAMES_H
#define PG_GQL_AGGREGATE_NAMES_H

/* The parser and the SQL planner use the same aggregate spelling. */
/*@ requires GQL_AGG_COUNT <= aggregate <= GQL_AGG_PERCENTILE_DISC;
    assigns \result \from aggregate;
    ensures aggregate == GQL_AGG_COUNT ==>
      \valid_read(\result+(0..5)) && \result[5] == '\0' &&
      \result[0] == 'c' && \result[1] == 'o' && \result[2] == 'u' &&
      \result[3] == 'n' && \result[4] == 't';
    ensures aggregate == GQL_AGG_SUM ==>
      \valid_read(\result+(0..3)) && \result[3] == '\0' &&
      \result[0] == 's' && \result[1] == 'u' && \result[2] == 'm';
    ensures aggregate == GQL_AGG_AVG ==>
      \valid_read(\result+(0..3)) && \result[3] == '\0' &&
      \result[0] == 'a' && \result[1] == 'v' && \result[2] == 'g';
    ensures aggregate == GQL_AGG_MIN ==>
      \valid_read(\result+(0..3)) && \result[3] == '\0' &&
      \result[0] == 'm' && \result[1] == 'i' && \result[2] == 'n';
    ensures aggregate == GQL_AGG_MAX ==>
      \valid_read(\result+(0..3)) && \result[3] == '\0' &&
      \result[0] == 'm' && \result[1] == 'a' && \result[2] == 'x';
    ensures aggregate == GQL_AGG_COLLECT_LIST ==>
      \valid_read(\result+(0..12)) && \result[12] == '\0' &&
      \result[0] == 'c' && \result[1] == 'o' && \result[2] == 'l' &&
      \result[3] == 'l' && \result[4] == 'e' && \result[5] == 'c' &&
      \result[6] == 't' && \result[7] == '_' && \result[8] == 'l' &&
      \result[9] == 'i' && \result[10] == 's' && \result[11] == 't';
    ensures aggregate == GQL_AGG_STDDEV_SAMP ==>
      \valid_read(\result+(0..11)) && \result[11] == '\0' &&
      \result[0] == 's' && \result[1] == 't' && \result[2] == 'd' &&
      \result[3] == 'd' && \result[4] == 'e' && \result[5] == 'v' &&
      \result[6] == '_' && \result[7] == 's' && \result[8] == 'a' &&
      \result[9] == 'm' && \result[10] == 'p';
    ensures aggregate == GQL_AGG_STDDEV_POP ==>
      \valid_read(\result+(0..10)) && \result[10] == '\0' &&
      \result[0] == 's' && \result[1] == 't' && \result[2] == 'd' &&
      \result[3] == 'd' && \result[4] == 'e' && \result[5] == 'v' &&
      \result[6] == '_' && \result[7] == 'p' && \result[8] == 'o' &&
      \result[9] == 'p';
    ensures aggregate == GQL_AGG_PERCENTILE_CONT ==>
      \valid_read(\result+(0..15)) && \result[15] == '\0' &&
      \result[0] == 'p' && \result[1] == 'e' && \result[2] == 'r' &&
      \result[3] == 'c' && \result[4] == 'e' && \result[5] == 'n' &&
      \result[6] == 't' && \result[7] == 'i' && \result[8] == 'l' &&
      \result[9] == 'e' && \result[10] == '_' && \result[11] == 'c' &&
      \result[12] == 'o' && \result[13] == 'n' && \result[14] == 't';
    ensures aggregate == GQL_AGG_PERCENTILE_DISC ==>
      \valid_read(\result+(0..15)) && \result[15] == '\0' &&
      \result[0] == 'p' && \result[1] == 'e' && \result[2] == 'r' &&
      \result[3] == 'c' && \result[4] == 'e' && \result[5] == 'n' &&
      \result[6] == 't' && \result[7] == 'i' && \result[8] == 'l' &&
      \result[9] == 'e' && \result[10] == '_' && \result[11] == 'd' &&
      \result[12] == 'i' && \result[13] == 's' && \result[14] == 'c';
*/
const char *
gql_aggregate_name(GqlAggregate aggregate)
{
	static const char names[][sizeof("percentile_cont")] = {
		[GQL_AGG_COUNT] = "count", [GQL_AGG_SUM] = "sum", [GQL_AGG_AVG] = "avg",
		[GQL_AGG_MIN] = "min", [GQL_AGG_MAX] = "max",
		[GQL_AGG_COLLECT_LIST] = "collect_list",
		[GQL_AGG_STDDEV_SAMP] = "stddev_samp",
		[GQL_AGG_STDDEV_POP] = "stddev_pop",
		[GQL_AGG_PERCENTILE_CONT] = "percentile_cont",
		[GQL_AGG_PERCENTILE_DISC] = "percentile_disc"
	};

	Assert(aggregate >= GQL_AGG_COUNT && aggregate <= GQL_AGG_PERCENTILE_DISC);
	return names[aggregate];
}

#endif /* PG_GQL_AGGREGATE_NAMES_H */
