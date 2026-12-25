/* SPDX-License-Identifier: MIT */
#ifndef PGGQL_CLIENT_STATUS_H
#define PGGQL_CLIENT_STATUS_H

#include <stdbool.h>

/* First CONTEXT line on a request exception, followed by its SQLSTATE. */
#define PGGQL_REQUEST_EXCEPTION_PREFIX "GQL request exception "

/* Additional transaction outcomes at the GQL client boundary. A known
 * server response takes precedence over a later transport failure. */
typedef enum PggqlCondition
{
	PGGQL_NO_OVERRIDE,
	PGGQL_COMMIT_FAILED,
	PGGQL_STATEMENT_UNKNOWN,
	PGGQL_COMMIT_UNKNOWN,
	PGGQL_ACCESS_DENIED,
	PGGQL_TRANSACTION_ROLLBACK
} PggqlCondition;

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result == PGGQL_NO_OVERRIDE <==>
        (known && (!failed || (!commit && !denied && !rollback))) || (!known && !lost); // @{
    ensures \result == PGGQL_ACCESS_DENIED <==> known && !commit && failed && denied && !rollback; // @{
    ensures \result == PGGQL_TRANSACTION_ROLLBACK <==>
        known && !commit && failed && rollback; // @{
    ensures \result == PGGQL_COMMIT_FAILED <==> known && commit && failed; // @{
    ensures \result == PGGQL_STATEMENT_UNKNOWN <==> !known && lost && !commit; // @{
    ensures \result == PGGQL_COMMIT_UNKNOWN <==> !known && lost && commit; // @{
*/
static inline PggqlCondition
pggql_client_condition(bool commit, bool known, bool failed, bool lost, bool denied,
					   bool rollback)
{
	if (known)
	{
		if (commit && failed)
			return PGGQL_COMMIT_FAILED;
		if (failed && rollback)
			return PGGQL_TRANSACTION_ROLLBACK;
		if (failed && denied)
			return PGGQL_ACCESS_DENIED;
		return PGGQL_NO_OVERRIDE;
	}
	if (lost)
		return commit ? PGGQL_COMMIT_UNKNOWN : PGGQL_STATEMENT_UNKNOWN;
	return PGGQL_NO_OVERRIDE;
}

#endif
