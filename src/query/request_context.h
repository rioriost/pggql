/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_REQUEST_CONTEXT_H
#define PG_GQL_REQUEST_CONTEXT_H

#include <stdbool.h>
#include <stdint.h>

/* §4.7–4.9. Only completed outcomes can cross the SQL interface. An
 * exception unwinds the request without publishing a partial table. */
typedef enum GqlResultKind
{
	GQL_RESULT_OMITTED,
	GQL_RESULT_EMPTY_TABLE,
	GQL_RESULT_TABLE
} GqlResultKind;

/* §4.8.2. A child inherits the outcome, never the ability to
 * dispatch a catalog statement or the request's dynamic arguments. */
typedef struct GqlExecutionOutcome
{
	GqlResultKind result;
	int			warning;
} GqlExecutionOutcome;

/* The SQL executor can fuse inner operations into the caller's plan.
 * Separate dispatches instead carry their own plan and outcome. The
 * caller provides fresh frame storage lasting until the matching pop. */
typedef struct GqlExecutionFrame
{
	struct GqlExecutionFrame *parent;
	GqlExecutionOutcome outcome;
	const struct GqlQueryPlan *plan;
} GqlExecutionFrame;

/* The declared result is independent of the row count, which is known
 * only at publication. The initial omitted outcome is not a declaration. */
typedef enum GqlResultDomain
{
	GQL_RESULT_UNDECLARED,
	GQL_RESULT_VOID,
	GQL_RESULT_BINDINGS
} GqlResultDomain;

typedef struct GqlRequestState
{
	GqlExecutionFrame *top;
	GqlResultDomain declared;
	GqlExecutionOutcome outcome;
	const int64_t *timestamp;	/* Unset until a request datetime is needed. */
	bool		executing;
	bool		catalog_bridge;
} GqlRequestState;

// codeql[cpp/commented-out-code]
/*@ requires \valid(s); // @{
    assigns *s; // @{
    ensures s->outcome.result == GQL_RESULT_OMITTED && s->outcome.warning == 0; // @{
    ensures s->declared == GQL_RESULT_UNDECLARED; // @{
    ensures s->top == \null && s->timestamp == \null && !s->executing && !s->catalog_bridge; // @{
*/
static inline void
gql_init_request(GqlRequestState *s)
{
	s->outcome.result = GQL_RESULT_OMITTED;
	s->outcome.warning = 0;
	s->top = 0;
	s->declared = GQL_RESULT_UNDECLARED;
	s->timestamp = 0;
	s->executing = false;
	s->catalog_bridge = false;
}

/* §4.8.1. Bind once, before entering any subquery. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(s); // @{
    assigns s->declared; // @{
    ensures \result <==> s->executing && !s->catalog_bridge &&
            \old(s->declared) == GQL_RESULT_UNDECLARED; // @{
    ensures !\result ==> s->declared == \old(s->declared); // @{
    ensures \result && omitted ==> s->declared == GQL_RESULT_VOID; // @{
    ensures \result && !omitted ==> s->declared == GQL_RESULT_BINDINGS; // @{
*/
static inline bool
gql_declare_result(GqlRequestState *s, bool omitted)
{
	if (!s->executing || s->catalog_bridge || s->declared != GQL_RESULT_UNDECLARED)
		return false;
	s->declared = omitted ? GQL_RESULT_VOID : GQL_RESULT_BINDINGS;
	return true;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> (declared == GQL_RESULT_VOID && kind == GQL_RESULT_OMITTED) ||
            (declared == GQL_RESULT_BINDINGS && (kind == GQL_RESULT_TABLE ||
             kind == GQL_RESULT_EMPTY_TABLE)); // @{
*/
static inline bool
gql_result_matches(GqlResultDomain declared, GqlResultKind kind)
{
	if (kind == GQL_RESULT_OMITTED)
		return declared == GQL_RESULT_VOID;
	return declared == GQL_RESULT_BINDINGS &&
		(kind == GQL_RESULT_EMPTY_TABLE || kind == GQL_RESULT_TABLE);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(child) && \valid_read(parent); // @{
    requires \separated(child, parent); // @{
    assigns *child; // @{
    ensures child->result == parent->result && child->warning == parent->warning; // @{
*/
static inline void
gql_copy_outcome(GqlExecutionOutcome *child, const GqlExecutionOutcome *parent)
{
	*child = *parent;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(s); // @{
    requires s->top != \null ==> \valid(s->top); // @{
    assigns \result \from s, s->top; // @{
    ensures s->top == \null ==> \result == &s->outcome; // @{
    ensures s->top != \null ==> \result == &s->top->outcome; // @{
*/
static inline GqlExecutionOutcome *
gql_current_outcome(GqlRequestState *s)
{
	return s->top ? &s->top->outcome : &s->outcome;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(s) && \valid(frame) && \separated(s, frame); // @{
    requires s->top != \null ==> \valid(s->top) && \separated(s, frame, s->top); // @{
    requires s->executing && !s->catalog_bridge; // @{
    assigns s->top \from frame; // @{
    assigns *frame; // @{
    ensures s->top == frame && frame->parent == \old(s->top) && frame->plan == \null; // @{
    ensures frame->parent == \null ==> frame->outcome.result == s->outcome.result && // @{
        frame->outcome.warning == s->outcome.warning; // @{
    ensures frame->parent != \null ==> frame->outcome.result == frame->parent->outcome.result && // @{
        frame->outcome.warning == frame->parent->outcome.warning; // @{
*/
static inline void
gql_push_frame(GqlRequestState *s, GqlExecutionFrame *frame)
{
	frame->parent = s->top;
	frame->plan = 0;
	gql_copy_outcome(&frame->outcome, gql_current_outcome(s));
	s->top = frame;
}

/* §14.9 GR 6. Only the working table changes. Preserve warnings. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(outcome); // @{
    assigns outcome->result \from \nothing; // @{
    ensures outcome->result == GQL_RESULT_OMITTED; // @{
    ensures outcome->warning == \old(outcome->warning); // @{
*/
static inline void
gql_finish_page(GqlExecutionOutcome *outcome)
{
	outcome->result = GQL_RESULT_OMITTED;
}

/* §4.8.2. A result evaluation sees the same compiled bindings, unlike
 * a separate statement. The outcome copy is private until success. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(s) && \valid(frame) && \valid(s->top); // @{
    requires \separated(s, frame, s->top); // @{
    requires s->executing && !s->catalog_bridge; // @{
    assigns s->top \from frame; // @{
    assigns *frame; // @{
    ensures s->top == frame && frame->parent == \old(s->top); // @{
    ensures frame->plan == \old(s->top->plan); // @{
    ensures frame->outcome == \old(s->top->outcome); // @{
*/
static inline void
gql_push_evaluation(GqlRequestState *s, GqlExecutionFrame *frame)
{
	const struct GqlQueryPlan *plan = s->top->plan;

	gql_push_frame(s, frame);
	frame->plan = plan;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(s); // @{
    assigns \nothing; // @{
    ensures \result <==> s->executing && frame != \null && s->top == frame; // @{
*/
static inline bool
gql_is_top_frame(const GqlRequestState *s, const GqlExecutionFrame *frame)
{
	return s->executing && frame && frame == (const GqlExecutionFrame *) s->top;
}

/* §4.7.6. Even the program context cannot publish while a child
 * owns the top of the stack. Only inspect the result of that program
 * after establishing that it is the current, bottommost frame. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(s) && \valid_read(program); // @{
    assigns \nothing; // @{
    ensures \result <==> s->executing && s->top == program &&
        program->parent == \null && !s->catalog_bridge &&
        program->outcome.result == GQL_RESULT_OMITTED; // @{
*/
static inline bool
gql_program_can_publish(const GqlRequestState *s, const GqlExecutionFrame *program)
{
	return gql_is_top_frame(s, program) && !program->parent &&
		!s->catalog_bridge && program->outcome.result == GQL_RESULT_OMITTED;
}

/* Restore a caller saved before PG_TRY. The current frame can have
 * indeterminate contents after a nonlocal exit. Never inspect it or
 * transfer any of its diagnostics or pending catalog dispatch. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(s) && \valid_read(parent) && \separated(s, parent); // @{
    requires s->executing; // @{
    assigns s->top \from parent; // @{
    assigns s->catalog_bridge \from \nothing; // @{
    ensures s->executing && s->top == parent && !s->catalog_bridge; // @{
    ensures s->top->plan == \old(parent->plan); // @{
    ensures s->top->outcome == \old(parent->outcome); // @{
*/
static inline void
gql_restore_evaluation(GqlRequestState *s, GqlExecutionFrame *parent)
{
	s->top = parent;
	s->catalog_bridge = false;
}

/* §§14.4 GR 3, 14.9 GR 6 and 14.11 GR 7. An intermediate frame
 * can transfer warnings, never a binding table. Its working rows
 * travel separately. A child starts with a copy of the parent's
 * outcome (§4.8.2), so an existing first warning must survive a
 * successful child. The caller owns its result even if the child
 * finished with an omitted result. Only the outermost frame can
 * publish a result. Discarding an invalid frame remains possible. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(s) && \valid_read(frame) && \separated(s, frame); // @{
    requires frame->parent != \null ==> \valid(frame->parent) && \separated(s, frame, frame->parent); // @{
    assigns s->top \from s->top, frame->parent; // @{
    assigns s->catalog_bridge, s->outcome,
            frame->parent[0..(frame->parent == \null ? -1 : 0)].outcome.warning; // @{
    ensures s->executing == \old(s->executing) && s->declared == \old(s->declared); // @{
    ensures frame->parent == \old(frame->parent); // @{
    ensures \result <==> s->executing && \old(s->top) == frame &&
            (!publish || frame->parent == \null ||
             (frame->outcome.result == GQL_RESULT_OMITTED &&
              (\old(frame->parent->outcome.warning) == 0 ||
               \old(frame->parent->outcome.warning) == frame->outcome.warning))); // @{
    ensures \result ==> !s->catalog_bridge && s->top == frame->parent; // @{
    ensures \result && publish && \old(frame->parent) == \null ==>
            s->outcome.warning == \old(frame->outcome.warning); // @{
    behavior reject: // @{
        assumes !s->executing || s->top != frame ||
                (publish && frame->parent != \null &&
                 (frame->outcome.result != GQL_RESULT_OMITTED ||
                  (frame->parent->outcome.warning != 0 &&
                   frame->parent->outcome.warning != frame->outcome.warning))); // @{
        assigns \nothing; // @{
    behavior discard: // @{
        assumes s->executing && s->top == frame && !publish; // @{
        assigns s->top \from frame->parent; // @{
        assigns s->catalog_bridge; // @{
    behavior root: // @{
        assumes s->executing && s->top == frame && publish && frame->parent == \null; // @{
        assigns s->top \from frame->parent; // @{
        assigns s->catalog_bridge, s->outcome; // @{
        ensures s->outcome.result == frame->outcome.result && s->outcome.warning == frame->outcome.warning; // @{
    behavior nested: // @{
        assumes s->executing && s->top == frame && publish && frame->parent != \null &&
                frame->outcome.result == GQL_RESULT_OMITTED &&
                (frame->parent->outcome.warning == 0 ||
                 frame->parent->outcome.warning == frame->outcome.warning); // @{
        assigns s->top \from frame->parent; // @{
        assigns s->catalog_bridge, frame->parent->outcome.warning; // @{
        ensures frame->parent->outcome.result == \old(frame->parent->outcome.result); // @{
        ensures frame->parent->plan == \old(frame->parent->plan); // @{
        ensures frame->parent->outcome.warning == frame->outcome.warning; // @{
    complete behaviors; // @{
    disjoint behaviors; // @{
*/
static inline bool
gql_pop_frame(GqlRequestState *s, const GqlExecutionFrame *frame, bool publish)
{
	if (!gql_is_top_frame(s, frame))
		return false;
	if (publish && frame->parent)
	{
		int			inherited = frame->parent->outcome.warning;

		if (frame->outcome.result != GQL_RESULT_OMITTED ||
			(inherited && inherited != frame->outcome.warning))
			return false;
	}
	s->top = frame->parent;
	s->catalog_bridge = false;
	if (publish && frame->parent)
		frame->parent->outcome.warning = frame->outcome.warning;
	else if (publish)
		gql_copy_outcome(&s->outcome, &frame->outcome);
	return true;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(s); // @{
    requires s->top != \null ==> \valid_read(s->top); // @{
    assigns \result \from s->top, *(s->top); // @{
    ensures s->top == \null ==> \result == \null; // @{
    ensures s->top != \null ==> \result == s->top->plan; // @{
*/
static inline const struct GqlQueryPlan *
gql_current_plan(const GqlRequestState *s)
{
	return s->top ? s->top->plan : 0;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(s) && \valid(s->top) && \separated(s, s->top); // @{
    requires s->executing; // @{
    assigns s->top->plan \from plan; // @{
    ensures s->top->plan == plan; // @{
*/
static inline void
gql_set_current_plan(GqlRequestState *s, const struct GqlQueryPlan *plan)
{
	s->top->plan = plan;
}

/* Only the immediate SPI call can consume a pending catalog dispatch. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(s); // @{
    assigns s->catalog_bridge; // @{
    ensures \result == \old(s->catalog_bridge) && !s->catalog_bridge; // @{
*/
static inline bool
gql_take_catalog_bridge(GqlRequestState *s)
{
	bool		pending = s->catalog_bridge;

	s->catalog_bridge = false;
	return pending;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(s); // @{
    assigns s->warning; // @{
    ensures \old(s->warning) == 0 ==> s->warning == code; // @{
    ensures \old(s->warning) != 0 ==> s->warning == \old(s->warning); // @{
*/
static inline void
gql_keep_first_warning(GqlExecutionOutcome *s, int code)
{
	if (s->warning == 0)
		s->warning = code;
}

/* §4.8.2. Only the running root may finish, once. The caller supplies
 * PostgreSQL's encoded 02000 and 00001. An empty table takes priority
 * over warnings. Refusal leaves both the outcome and status untouched. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(s) && \valid(status) && \separated(s, status); // @{
    requires GQL_RESULT_OMITTED <= kind <= GQL_RESULT_TABLE; // @{
    assigns s->outcome.result, s->executing, *status; // @{
    ensures \result <==> \old(s->executing) && !s->catalog_bridge && s->top == \null &&
            ((kind == GQL_RESULT_OMITTED && s->declared == GQL_RESULT_VOID) ||
             (kind != GQL_RESULT_OMITTED && s->declared == GQL_RESULT_BINDINGS)); // @{
    ensures !\result ==> *status == \old(*status) && s->executing == \old(s->executing) &&
            s->outcome.result == \old(s->outcome.result); // @{
    ensures \result ==> s->outcome.result == kind && !s->executing; // @{
    ensures s->outcome.warning == \old(s->outcome.warning); // @{
    ensures \result && kind == GQL_RESULT_EMPTY_TABLE ==> *status == no_data; // @{
    ensures \result && kind != GQL_RESULT_EMPTY_TABLE && s->outcome.warning != 0 ==>
            *status == s->outcome.warning; // @{
    ensures \result && kind == GQL_RESULT_OMITTED && s->outcome.warning == 0 ==> *status == omitted; // @{
    ensures \result && kind == GQL_RESULT_TABLE && s->outcome.warning == 0 ==> *status == 0; // @{
*/
static inline bool
gql_complete_request(GqlRequestState *s, GqlResultKind kind, int no_data, int omitted, int *status)
{
	if (!s->executing || s->catalog_bridge || s->top || !gql_result_matches(s->declared, kind))
		return false;
	s->outcome.result = kind;
	s->executing = false;
	if (kind == GQL_RESULT_EMPTY_TABLE)
		*status = no_data;
	else if (s->outcome.warning != 0)
		*status = s->outcome.warning;
	else
		*status = kind == GQL_RESULT_OMITTED ? omitted : 0;
	return true;
}

/* §22.1 SR 5 d) ii) 3). The stored scalar types use general decimal
 * precision (the same integer capacity at each scale). int32 fits scale
 * zero. A negative scale denotes an unconstrained decimal parameter. */
// codeql[cpp/commented-out-code]
/*@ requires stored_scale >= 0; // @{
    assigns \nothing; // @{
    ensures \result <==> 0 <= supplied_scale <= stored_scale; // @{
*/
static inline bool
gql_fits_session_decimal(int stored_scale, int supplied_scale)
{
	return supplied_scale >= 0 && supplied_scale <= stored_scale;
}

/* §4.5.2.1. Decode only ASCII digits in a fixed-width session offset. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures -1 <= \result <= 99; // @{
    ensures (\result >= 0) <==> ('0' <= a <= '9' && '0' <= b <= '9'); // @{
    ensures \result >= 0 ==> \result == 10 * (a - '0') + (b - '0'); // @{
*/
static inline int
gql_offset_pair(unsigned char a, unsigned char b)
{
	if (a < '0' || a > '9' || b < '0' || b > '9')
		return -1;
	return (a - '0') * 10 + (b - '0');
}

/* Keep the supported +/-14 hour interval. The sign of UTC is positive
 * under ISO 8601-1:2019 §4.3.13. A negative minute offset is valid. */
// codeql[cpp/commented-out-code]
/*@ requires -1 <= hour <= 99 && -1 <= minute <= 99; // @{
    assigns \nothing; // @{
    ensures \result <==> 0 <= hour && 0 <= minute < 60 && // @{
        60 * hour + minute <= 840 && (!negative || 60 * hour + minute > 0); // @{
*/
static inline bool
gql_session_offset_valid(bool negative, int hour, int minute)
{
	return hour >= 0 && minute >= 0 && minute < 60 &&
		(hour < 14 || (hour == 14 && minute == 0)) &&
		(!negative || hour != 0 || minute != 0);
}

#endif
