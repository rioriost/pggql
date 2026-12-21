/* SPDX-License-Identifier: MIT */

#ifndef __FRAMAC__
#include "postgres.h"
#include "nodes/bitmapset.h"

#include "query.h"
#endif /* !__FRAMAC__ */

typedef struct
{
	int			code;
	const char *description;
} GqlServerCondition;

enum { GQL_SERVER_CONDITIONS = 25 };

#ifdef __FRAMAC__
/* WP checks the first matching index for any contents, including duplicates
 * and missing keys. The server fixture checks the actual code list,
 * cardinality and digest of the descriptions against the standard. */
extern const GqlServerCondition server_conditions[GQL_SERVER_CONDITIONS];
#else
/* §23.1. One inventory for server conditions, including completions.
 * Host SQLSTATEs without a GQL mapping are not additional GQLSTATUSes. */
static const GqlServerCondition server_conditions[] = {
	{ERRCODE_SUCCESSFUL_COMPLETION, "note: successful completion"},
	{GQL_STATUS_OMITTED_RESULT, "note: successful completion - omitted result"},
	{ERRCODE_NO_DATA, "note: no data"},
	{ERRCODE_WARNING_STRING_DATA_RIGHT_TRUNCATION, "warn: string data, right truncation"},
	{GQL_STATUS_MISSING_GRAPH, "warn: graph does not exist"},
	{GQL_STATUS_NULL_ELIMINATED, "warn: null value eliminated in set function"},
	{ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION, "error: syntax error or access rule violation"},
	{ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE, "error: data exception - numeric value out of range"},
	{ERRCODE_DIVISION_BY_ZERO, "error: data exception - division by zero"},
	{ERRCODE_INVALID_ARGUMENT_FOR_LOG, "error: data exception - invalid argument for natural logarithm"},
	{ERRCODE_INVALID_ARGUMENT_FOR_POWER_FUNCTION, "error: data exception - invalid argument for power function"},
	{ERRCODE_STRING_DATA_RIGHT_TRUNCATION, "error: data exception - string data, right truncation"},
	{ERRCODE_TRIM_ERROR, "error: data exception - trim error"},
	{ERRCODE_SUBSTRING_ERROR, "error: data exception - substring error"},
	{ERRCODE_INVALID_CHARACTER_VALUE_FOR_CAST, "error: data exception - invalid character value for cast"},
	{ERRCODE_NULL_VALUE_NOT_ALLOWED, "error: data exception - null value not allowed"},
	{GQL_STATUS_NEGATIVE_LIMIT, "error: data exception - negative limit value"},
	{GQL_STATUS_INVALID_VALUE_TYPE, "error: data exception - invalid value type"},
	{GQL_STATUS_VALUES_NOT_COMPARABLE, "error: data exception - values not comparable"},
	{GQL_STATUS_INVALID_DURATION, "error: data exception - invalid duration format"},
	{GQL_STATUS_ARRAY_TRUNCATION, "error: data exception - array data, right truncation"},
	{GQL_STATUS_MULTIPLE_ASSIGNMENTS, "error: data exception - multiple assignments to a graph element property"},
	{GQL_STATUS_INVALID_CONSTRAINT, "error: data exception - reference value, invalid constrained type"},
	{GQL_STATUS_REFERENT_DELETED, "error: data exception - reference value, referent deleted"},
	{GQL_STATUS_READ_ONLY_TRANSACTION, "error: invalid transaction state - read-only GQL-transaction"},
};
StaticAssertDecl(lengthof(server_conditions) == GQL_SERVER_CONDITIONS,
                 "update the GQL condition inventory and its proof");
#endif

// codeql[cpp/commented-out-code]
/*@ assigns \nothing;
    ensures \result == sizeof(server_conditions) / sizeof(GqlServerCondition);
*/
int
gql_status_count(void)
{
	return lengthof(server_conditions);
}

/*@ predicate gql_status_first_match{L}(integer i, integer status) =
      0 <= i < GQL_SERVER_CONDITIONS && server_conditions[i].code == status &&
      (\forall integer j; 0 <= j < i ==> server_conditions[j].code != status);
    predicate gql_status_absent{L}(integer status) =
      \forall integer i; 0 <= i < GQL_SERVER_CONDITIONS ==> server_conditions[i].code != status;
*/

// codeql[cpp/commented-out-code]
/*@ assigns \result \from status, server_conditions[0..GQL_SERVER_CONDITIONS-1]; // @{
    ensures -1 <= \result < GQL_SERVER_CONDITIONS;
    ensures \result >= 0 ==> server_conditions[\result].code == status;
    ensures \forall integer j; 0 <= j < \result ==> server_conditions[j].code != status;
    ensures gql_status_absent(status) <==> \result == -1;
    ensures \result >= 0 ==> gql_status_first_match(\result, status);
    ensures \forall integer i; gql_status_first_match(i, status) ==> \result == i;
*/
static int
gql_condition_index(int status)
{
	/*@ loop invariant 0 <= i <= GQL_SERVER_CONDITIONS;
	    loop invariant \forall integer j; 0 <= j < i ==> status != server_conditions[j].code;
	    loop assigns i;
	    loop variant GQL_SERVER_CONDITIONS - i;
	*/
	for (int i = 0; i < lengthof(server_conditions); i++)
		if (status == server_conditions[i].code)
			return i;
	return -1;
}

/* gql_condition_index returns the first matching slot, or -1.
 * Verify selection of the actual description for every such slot. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(entries+(0..GQL_SERVER_CONDITIONS-1)); // @{
    requires -1 <= index < GQL_SERVER_CONDITIONS; // @{
    assigns \result \from index, entries, entries[0..GQL_SERVER_CONDITIONS-1]; // @{
    ensures index == -1 ==> \result == \null; // @{
    ensures index >= 0 ==> \result == entries[index].description; // @{
*/
static const char *
lookup_status_description(const GqlServerCondition *entries, int index)
{
	return index < 0 ? NULL : entries[index].description;
}

// codeql[cpp/commented-out-code]
/*@ assigns \result \from status, server_conditions[0..GQL_SERVER_CONDITIONS-1]; // @{
    ensures gql_status_absent(status) ==> \result == \null;
*/
const char *
gql_status_description(int status)
{
	int			index = gql_condition_index(status);
	const char *description = lookup_status_description(server_conditions, index);

	/*@ assert !gql_status_absent(status) ==> 0 <= index < GQL_SERVER_CONDITIONS; */
	/*@ assert !gql_status_absent(status) ==> gql_status_first_match(index, status); */
	/*@ assert !gql_status_absent(status) ==> description == server_conditions[index].description; */
	return description;
}
