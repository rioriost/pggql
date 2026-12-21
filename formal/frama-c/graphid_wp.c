/* SPDX-License-Identifier: MIT */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef int64_t int64;
typedef int64_t Datum;

typedef struct Node
{
	bool		soft;
	int			error_code;
} Node;

typedef struct GraphidMessage
{
	int length;
	int cursor;
	int64 decoded;
} *StringInfo;

typedef struct GraphidText
{
	int64 decoded;
	int status;
} GraphidText;

typedef struct GraphidCall
{
	Node *context;
	const GraphidText *text;
	StringInfo message;
	int64 integer;
} *FunctionCallInfo;

/* These fields model the server's hard and soft error contexts.
 * The status represents the diagnostic selected by the server when
 * requested. This harness uses distinct diagnostic tags, with zero
 * representing an initialized, error-free context. */
#define ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE 22003
#define ERRCODE_INVALID_TEXT_REPRESENTATION 1

/*@ predicate graphid_context(Node *ctx) = ctx == \null || \valid(ctx);
    predicate graphid_soft{L}(Node *ctx) = ctx != \null && ctx->soft;
    logic integer graphid_context_limit{L}(Node *ctx) = ctx == \null ? -1 : ctx->soft ? 0 : -1;
    predicate graphid_input_status(integer code) = code == 0 ||
        code == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE || code == ERRCODE_INVALID_TEXT_REPRESENTATION;
*/

/*@ requires code == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE;
    assigns \nothing;
    ensures \false;
*/
extern void wp_graphid_raise(int code);

/* Observe the PostgreSQL text decoder and its diagnostic through the
 * fmgr argument. The caller initializes a soft context before parsing. */
/*@ requires \valid_read(input) && graphid_context(ctx);
    requires ctx == \null || \separated(ctx,input);
    requires graphid_soft(ctx) ==> ctx->error_code == 0;
    requires graphid_input_status(input->status);
    assigns \result, ctx[0 .. graphid_context_limit(ctx)];
    ensures ctx == \null || ctx->soft == \old(ctx->soft);
    ensures !graphid_soft{Pre}(ctx) ==> \old(input->status) == 0;
    ensures graphid_soft{Pre}(ctx) ==> ctx->error_code == \old(input->status);
    ensures \result == (\old(input->status) == 0 ? \old(input->decoded) : 0);
*/
extern int64 pg_strtoint64_safe(const GraphidText *input, Node *ctx);

/* PostgreSQL decodes the next signed word in network order and reports
 * a protocol error without returning if fewer than eight bytes remain. */
/*@ requires \valid(msg) && 0 <= msg->cursor <= msg->length;
    assigns \result \from msg->decoded, msg->length, msg->cursor;
    assigns msg->cursor \from msg->cursor, msg->length;
    ensures \old(msg->length) - \old(msg->cursor) >= 8;
    ensures msg->cursor == \old(msg->cursor) + 8;
    ensures \result == \old(msg->decoded);
*/
extern int64 pq_getmsgint64(StringInfo msg);

#define PG_FUNCTION_INFO_V1(name)
#define PG_FUNCTION_ARGS FunctionCallInfo fcinfo
#define PG_GETARG_CSTRING(n) (fcinfo->text)
#define PG_GETARG_POINTER(n) (fcinfo->message)
#define PG_GETARG_INT64(n) (fcinfo->integer)
#define PG_RETURN_INT64(value) return (value)
#define SOFT_ERROR_OCCURRED(ctx) ((ctx) && (ctx)->soft && (ctx)->error_code != 0)

#define errcode(code) (wp_sqlstate = (code))
#define errmsg(msg) ((void) sizeof(msg))
#define ereturn(ctx, value, details) \
	do { \
		int wp_sqlstate = 0; \
		details; \
		if (!(ctx) || !(ctx)->soft) \
			wp_graphid_raise(wp_sqlstate); \
		(ctx)->error_code = wp_sqlstate; \
		return (value); \
	} while (0)

#include "../../src/graphid.c"
