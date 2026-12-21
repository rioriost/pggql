/* SPDX-License-Identifier: MIT */
/* Run the real result-evaluation and initial page loops, replacing
 * SPI and the batched probe body by observable, fallible operations. */
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "request_context.h"

typedef struct GqlQueryPlan { int id; } GqlQueryPlan;
typedef struct { GqlRequestState state; } GqlRequestContext;
typedef int Datum;
typedef int *SPIPlanPtr;
typedef int MemoryContext;
typedef int Oid;
typedef void *ListCell;
typedef struct { ListCell items[3]; } List;
#define NIL NULL
#define foreach(c,l) for ((c) = (l)->items; (c) < (l)->items + 3; (c)++)
#define lfirst(c) (*(c))
static GqlRequestContext request;
static GqlRequestContext *current_request = &request;
#include "probe_layout.h"

static jmp_buf outer;
static jmp_buf *trap;
static GqlQueryPlan original = {1}, changed = {2};
static GqlExecutionFrame parent;
static Datum constants[6], captures[6];
static char flags[6];
static bool missing[6];
static GqlExistsFragment fragment;
static int cursor, jit, nesting, action[3], calls, stage, prepared;
static int SPI_processed, SPI_OK_SELECT = 1;
static bool value;
static SPIPlanPtr cached;
/* A transaction-context allocator. Error unwinding frees the pool. */
static void *pool[8];
static int used;

static void *
allocate(size_t n)
{
	if (used >= 8 || !(pool[used] = calloc(1, n)))
		abort();
	return pool[used++];
}

#define palloc_array(t,n) allocate((n)*sizeof(t))
#define pfree(p) ((void)(p))
#define CurrentMemoryContext 1
#define MemoryContextSwitchTo(c) ((void)(c))
#define elog(...) longjmp(*trap, 1)
#define PG_TRY() do { jmp_buf inner; jmp_buf *saved = trap; volatile bool failed = false; \
	trap = &inner; if (setjmp(inner) == 0) { (void)0
#define PG_FINALLY() } else { failed = true; } trap = saved; (void)0
#define PG_END_TRY() if (failed) longjmp(*saved, 1); } while (0)
#define NewGUCNestLevel() (++nesting)
#define set_config_option(...) (jit = 1)
#define AtEOXact_GUC(commit,level) do { jit = 0; nesting = (level)-1; } while (0)
#define SPI_prepare_cursor(...) (++prepared, &cursor)
#define SPI_getbinval(t,d,i,n) (*(n) = stage == 6, value)
#define DatumGetBool(x) (x)
#define SPI_freetuptable(t) ((void)0)
#define SPI_freeplan(s) ((s) == &cursor ? 0 : -1)
#define Int32GetDatum(x) (x)
#define DatumGetInt32(x) (x)

enum { SLOTS, RESTORE, PAGES };
static int test;

static bool
body(Datum *values, char *nulls, bool batch)
{
	GqlRequestState *state = &request.state;
	GqlExecutionFrame *child = state->top;

	if (calls >= 3 || !child || child == &parent || child->parent != &parent ||
		child->plan != parent.plan || child->outcome.result != parent.outcome.result ||
		child->outcome.warning != parent.outcome.warning ||
		values == constants || nulls == flags || jit != fragment.wide_fixed_match)
		abort();
	stage = action[calls++];
	if (test == SLOTS)
		for (int i = 0; i < fragment.nargs; i++)
			printf("%d%c", values[i], nulls[i] == 'n' ? 'n' : nulls[i] == ' ' ? 'v' : 'x');
	else if (test == PAGES)
		printf("%d", values[0]);
	else
		putchar(batch ? 'b' : 's');

	gql_set_current_plan(state, &changed);
	state->catalog_bridge = true;
	gql_keep_first_warning(&child->outcome, stage == 0 ? 0 : stage == 2 ? 8 : 7);
	switch (stage)
	{
		case 3: elog(ERROR, "body error");
		case 4: child->outcome.result = GQL_RESULT_TABLE; break;
		case 5: state->top = NULL; break;
		case 7: child->outcome.warning = 9; break;
	}
	return stage == 2;
}

static int
SPI_execute_plan(SPIPlanPtr plan, Datum *values, char *nulls, bool read_only, int limit)
{
	if (plan != &cursor || !read_only || limit != 0)
		abort();
	value = body(values, nulls, false);
	SPI_processed = stage == 8 ? 2 : 1;
	return SPI_OK_SELECT;
}

static bool
run_batched_exists(const GqlExistsFragment *f, Datum *values, char *nulls)
{
	if (f != &fragment)
		abort();
	return body(values, nulls, true);
}

#include "probe_evaluation.h"

static bool
pages(Datum *fields, const List *fragments)
{
	const ListCell *cell;
	bool survived;

#include "probe_pages.h"
	return survived;
}

static void
observe(int prior, int result, int mode)
{
	List list = {{&fragment, &fragment, &fragment}};
	int answer;

	fragment.read_batches = mode == 2 ? &list : NIL;
	fragment.wide_fixed_match = mode != 0;
	cached = mode == 1 ? &cursor : NULL;
	parent = (GqlExecutionFrame) {.plan = &original, .outcome = {result, prior}};
	request.state = (GqlRequestState) {.executing = true, .top = &parent};
	prepared = calls = 0;
	trap = &outer;
	if (setjmp(outer) == 0)
		answer = test == PAGES ? pages(captures, &list) :
			gql_run_exists_values(&fragment, captures, missing, &cached);
	else
		answer = 2;
	if (request.state.top != &parent || parent.plan != &original ||
		parent.outcome.result != (GqlResultKind) result ||
		request.state.catalog_bridge || jit || nesting)
		abort();
	if (test == SLOTS)
	{
		if (calls != 1 || answer != 0)
			abort();
	}
	else
		printf(":%d%d%d", answer, parent.outcome.warning, prepared);
	putchar(';');
	while (used)
		free(pool[--used]);
}

int
main(void)
{
	fragment.values = constants;
	fragment.nulls = flags;
	for (int n = -1; n <= 5; n++)
		for (int o = -1; o <= 6; o++)
			for (int f = -1; f <= 7; f++)
			{
				fragment.nargs = n;
				fragment.occurrence_arg = o;
				fragment.first_capture = f;
				int width = gql_capture_width(&fragment);
				printf("%d", width);
			}
	putchar('\n');
	for (int i = 0; i < 6; i++)
	{
		constants[i] = i;
		flags[i] = i % 2 ? 'n' : ' ';
		captures[i] = 6+i;
	}
	for (int n = 1; n <= 5; n++)
		for (int o = 1; o <= n; o++)
			for (int f = o+1; f <= n+1; f++)
				for (int m = 0; m < 2; m++)
				{
					fragment.nargs = n;
					fragment.occurrence_arg = o;
					fragment.first_capture = f;
					for (int i = 0; i < n; i++)
						missing[i] = (i+m) % 2;
					observe(0, 0, 0);
				}
	putchar('\n');
	test = RESTORE;
	fragment.nargs = 1;
	fragment.occurrence_arg = 1;
	fragment.first_capture = 2;
	missing[0] = false;
	for (int m = 0; m < 3; m++)
		for (int r = 0; r < 3; r++)
			for (int w = 0; w < 2; w++)
				for (int a = 0; a < 9; a++)
				{
					action[0] = a;
					observe(w, r, m);
				}
	putchar('\n');
	test = PAGES;
	for (int seed = 0; seed < 2; seed++)
		for (int code = 0; code < 64; code++)
		{
			for (int i = 0; i < 3; i++)
				action[i] = (code >> (2*i)) % 4;
			captures[0] = seed;
			observe(0, 0, 0);
		}
	return 0;
}
