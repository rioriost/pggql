/* SPDX-License-Identifier: MIT */
/* Differential driver for check_sites.py. Host value and list payloads are
 * opaque sentinels. The working, statement and query descriptors are
 * extracted from query.h by the driver before compiling this file. */
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct List { unsigned id; } List;
enum { GQL_TYPED_NULL, GQL_TYPED_RECORD, GQL_TYPED_TABLE };
typedef struct GqlValueType
{
	int family;
	bool open;
	bool nullable;
	struct GqlValueType *element;
	List *fields;
} GqlValueType;

#include "site_descriptors.h"
#include "page_order.h"
#include "working_types.h"
#include "request_context.h"
#include "lexical_profile.h"
#define Min(a,b) ((a) < (b) ? (a) : (b))
#define Max(a,b) ((a) > (b) ? (a) : (b))
#include "truth_domain.h"

/* Compile the transition after classification. A rejected step returns
 * a sentinel in place of PostgreSQL's nonlocal exit. */
static int
remember(GqlDistinctScalarDomain previous, GqlDistinctScalarDomain current)
{
#define ereport(...) return -1
#define PG_RETURN_INT32(x) return (x)
#include "distinct_tail.h"
#undef PG_RETURN_INT32
#undef ereport
}

static int
distinct_pairs(void)
{
	const GqlDistinctScalarDomain tags[] = {
		GQL_DISTINCT_NO_VALUE, GQL_DISTINCT_NUMBER, GQL_DISTINCT_STRING,
		GQL_DISTINCT_BOOLEAN, GQL_DISTINCT_CONTAINER
	};

	putchar('\n');
	for (int i = 0; i < 5; i++)
		for (int j = 0; j < 5; j++)
			putchar(gql_distinct_domains_compatible(tags[i], tags[j]) ? '1' : '0');
	putchar('\n');
	for (int i = 0; i < 5; i++)
		for (int j = 0; j < 5; j++)
		{
			int result = remember(tags[i], tags[j]);
			int k = 0;

			while (k < 5 && (int) tags[k] != result)
				k++;
			if (k == 5 && result != -1)
				return 15;
			putchar(result == -1 ? 'A' : 'B' + k);
		}
	putchar('\n');
	for (int i = 0; i < 2; i++)
		for (int j = 0; j < 2; j++)
		{
			GqlBooleanTruth t = gql_order_truth(GQL_COMPARE_EQ, gql_boolean_order(i != 0, j != 0));

			if (t != GQL_BOOL_FALSE && t != GQL_BOOL_TRUE)
				return 16;
			putchar(t == GQL_BOOL_TRUE ? '1' : '0');
		}
	return 0;
}

/* Exactly one origin has no preference list. Rotate it to exercise
 * unordered and ordered copies, absent preferences and present NIL. */
static unsigned scenario;
static List preferences[3] = {{0}, {1}, {2}};
static GqlValueType records[3], tables[3], results[3];

static GqlWorkingTypes
packet(unsigned origin, unsigned bits)
{
	return (GqlWorkingTypes) {
		.record = (bits & 1) ? &records[origin] : NULL,
		.table = (bits & 2) ? &tables[origin] : NULL,
		.ordered = origin == scenario % 3,
		.has_preference = scenario >= 3 || origin != scenario % 3,
		.preferred = origin == scenario % 3 ? NULL : &preferences[origin]
	};
}

static GqlStatementTypes
frame(unsigned origin, unsigned mask)
{
	return (GqlStatementTypes) {
		.input = packet(origin, mask),
		.output = packet(origin, mask >> 2),
		.result = (mask & 16) ? &results[origin] : NULL
	};
}

static bool
same(GqlWorkingTypes a, GqlWorkingTypes b)
{
	return a.record == b.record && a.table == b.table &&
		a.ordered == b.ordered && a.has_preference == b.has_preference &&
		a.preferred == b.preferred;
}

/* §14.2. Replanning a single primary must ignore stale child
 * declarations. Observe the presence bits for Lean and check actual
 * descriptor identity and ordering separately for each payload. */
static int
primary_masks(char *codes)
{
	for (unsigned m = 0; m < 32; m++)
	{
		GqlQuerySites sites = {
			.composite = frame(0, m), .primitive = frame(1, m),
			.expression = frame(2, 31), .primary = frame(2, 31), .linear = frame(2, 31)
		};

		gql_start_linear(&sites);
		gql_finish_linear(&sites);
		GqlStatementTypes p = sites.primary;
		if (!same(sites.expression.input, sites.composite.input) ||
			!same(p.input, sites.expression.input) || !same(sites.linear.input, p.input) ||
			!same(p.output, sites.primitive.output) || p.result != sites.primitive.result ||
			sites.expression.output.record || sites.expression.output.table ||
			sites.expression.result != p.output.table ||
			sites.composite.output.record != sites.composite.input.record ||
			sites.composite.output.table != p.output.table ||
			sites.composite.result != sites.expression.result)
			return 1;
		char code = (char) ('0' + !!p.input.record + 2 * !!p.input.table +
							4 * !!p.output.record + 8 * !!p.output.table + 16 * !!p.result);
		if (scenario && codes[m] != code)
			return 1;
		codes[m] = code;
	}
	return 0;
}

/* §4.8.1 D5–10. A partial leaf is legal. Keep the output owner
 * observable even when all three descriptors are absent. */
static int
exit_gaps(void)
{
	GqlValueType empty = {.family = GQL_TYPED_NULL};
	GqlValueType value = {.family = GQL_TYPED_NULL, .nullable = true};
	GqlValueType table = {.family = GQL_TYPED_TABLE};
	GqlValueType wrapper[] = {empty, empty};
	const GqlValueType *types[] = {NULL, &empty, &table, &value};

	for (unsigned a = 0; a < 16; a++)
		for (unsigned b = 0; b < 16; b++)
			for (unsigned m = 0; m < 16; m++)
			{
				GqlStatementTypes leaf = {.output = packet(0, m), .result = types[m >> 2]};
				GqlStatementTypes outer = frame(1, a << 2), child = frame(2, b << 2);
				/* Use a declared empty type for each present wrapper result. */
				if (outer.result)
					outer.result = &wrapper[0];
				if (child.result)
					child.result = &wrapper[1];
				const GqlStatementTypes original[] = {leaf, outer, child};
				int			owner = -1;

				gql_default_output(&child, &leaf, (b & 8) != 0);
				gql_default_output(&outer, &child, (a & 8) != 0);
				for (int i = 0; i < 3; i++)
					if (same(outer.output, original[i].output) && outer.result == original[i].result)
						owner = i;
				if (owner < 0)
					return 1;
				putchar('0' + owner);
				putchar('A' + !outer.output.record + 2 * !outer.output.table +
						4 * !outer.result + 8 * gql_omitted_type(outer.result));
			}
	putchar('\n');
	return 0;
}

static int
run(char *codes)
{
	GqlStatementTypes catalog = {.input = packet(0, 3)};
	GqlValueType empty = {.family = GQL_TYPED_NULL};

	if (!ascii_separator_byte(' ') || needs_quoted_escape('x', false, false, false))
		return 1;
	gql_catalog_statement(&catalog, &empty);
	if (!same(catalog.input, catalog.output) || catalog.result != &empty)
		return 2;

	for (unsigned a = 0; a < 64; a++)
		for (unsigned b = 0; b < 64; b++)
		{
			const GqlStatementTypes original[] = {frame(0, 31), frame(1, a), frame(2, b)};
			GqlStatementTypes first = original[1], second = original[2];
			unsigned in = 3, out = 3;

			gql_default_input(&original[0], &first);
			gql_default_input(&first, &second);
			gql_default_output(&second, &original[0], (b & 32) != 0);
			gql_default_output(&first, &second, (a & 32) != 0);
			for (unsigned i = 0; i < 3; i++)
			{
				if (same(second.input, original[i].input))
					in = i;
				if (same(first.output, original[i].output) && first.result == original[i].result)
					out = i;
			}
			if (in == 3 || out == 3)
				return 3;
			char code = (char) ('A' + 3 * in + out);
			if (scenario != 0 && codes[a * 64 + b] != code)
				return 4;
			codes[a * 64 + b] = code;
		}
	return 0;
}

/* Validate descriptor shape independently of the cardinality of the
 * runtime table. Bit 16 varies the contents of the fixed record. */
static int
layouts(void)
{
	for (unsigned m = 0; m < (1u << 17); m++)
	{
		GqlValueType fixed = {
			.family = m & 2 ? GQL_TYPED_TABLE : GQL_TYPED_RECORD,
			.open = (m & 4) != 0, .nullable = (m & 8) != 0,
			.fields = m & 65536 ? &preferences[1] : NULL
		};
		GqlValueType row = {
			.family = m & 512 ? GQL_TYPED_TABLE : GQL_TYPED_RECORD,
			.open = (m & 1024) != 0, .nullable = (m & 2048) != 0,
			.fields = m & 4096 ? &preferences[2] : NULL
		};
		GqlValueType table = {
			.family = m & 32 ? GQL_TYPED_RECORD : GQL_TYPED_TABLE,
			.open = (m & 64) != 0, .nullable = (m & 128) != 0,
			.element = m & 256 ? NULL : &row
		};
		GqlStatementTypes outer = frame(0, 31);
		GqlStatementTypes child = {.input = {
			.record = m & 1 ? NULL : &fixed, .table = m & 16 ? NULL : &table,
			.ordered = (m & 8192) != 0, .has_preference = (m & 16384) != 0,
			.preferred = m & 32768 ? &preferences[0] : NULL
		}};

		if (gql_unit_child_input(&child.input))
		{
			GqlWorkingTypes prior = child.input;

			gql_default_input(&outer, &child);
			if (!same(prior, child.input))
				return 5;
			printf("%u,", m);
		}
	}
	return 0;
}

static const int warning_codes[] = {0, 17, 23};
static const GqlResultKind result_kinds[] = {
	GQL_RESULT_OMITTED, GQL_RESULT_EMPTY_TABLE, GQL_RESULT_TABLE
};

static GqlExecutionOutcome
reply(unsigned index)
{
	return (GqlExecutionOutcome) {result_kinds[index / 3], warning_codes[index % 3]};
}

static bool
same_reply(GqlExecutionOutcome a, GqlExecutionOutcome b)
{
	return a.result == b.result && a.warning == b.warning;
}

/* Prepare a request, parent and child with distinct plan identities.
 * Try all result/warning substitutions and three ordinary page actions.
 * Exercise both publication and discard, including refused publication. */
static int
dispatch(bool evaluate, unsigned before, unsigned action, bool publish)
{
	GqlRequestState state;
	GqlExecutionFrame parent = {0}, child = {0};
	struct GqlQueryPlan plan = {0}, replacement = {0};
	GqlExecutionOutcome seed = reply((before + 1) % 9);

	gql_init_request(&state);
	state.executing = true;
	state.outcome = seed;
	gql_push_frame(&state, &parent);
	if (parent.parent || parent.plan || !same_reply(parent.outcome, seed))
		return 6;
	parent.outcome = reply(before);
	gql_set_current_plan(&state, &plan);
	child.plan = &replacement;
	if (evaluate)
		gql_push_evaluation(&state, &child);
	else
		gql_push_frame(&state, &child);
	if (state.top != &child || child.parent != &parent ||
		gql_current_plan(&state) != (evaluate ? &plan : NULL) ||
		!same_reply(child.outcome, reply(before)) || gql_current_outcome(&state) != &child.outcome)
		return 7;
	gql_set_current_plan(&state, &replacement);
	if (action < 9)
		child.outcome = reply(action);
	else
	{
		gql_keep_first_warning(&child.outcome, warning_codes[action - 9]);
		gql_keep_first_warning(&child.outcome, 23);
		gql_finish_page(&child.outcome);
	}

	GqlExecutionOutcome pending = child.outcome;

	if (gql_pop_frame(&state, &parent, publish))
		return 8;
	state.executing = false;
	if (gql_pop_frame(&state, &child, publish))
		return 9;
	state.executing = true;
	if (state.top != &child || !same_reply(child.outcome, pending) ||
		!same_reply(parent.outcome, reply(before)))
		return 10;

	bool accepted = gql_pop_frame(&state, &child, publish);

	if (state.top != (accepted ? &parent : &child) || parent.plan != &plan ||
		!same_reply(state.outcome, seed) || !same_reply(child.outcome, pending))
		return 11;
	if (!accepted && !gql_pop_frame(&state, &child, false))
		return 12;
	if (gql_current_plan(&state) != &plan || gql_current_outcome(&state) != &parent.outcome)
		return 13;
	for (unsigned i = 0; i < 9; i++)
		if (same_reply(parent.outcome, reply(i)))
		{
			putchar('A' + (accepted ? 9 : 0) + i);
			return 0;
		}
	return 14;
}

/* The last two positive bounds exercise combinations in which
 * offset + limit would overflow a signed 64-bit counter. */
static void
exists_checks(void)
{
	const int64_t bounds[] = {-1, 0, 1, 2, 127, INT32_MAX, INT64_MAX - 1, INT64_MAX};

	putchar('\n');
	for (unsigned mask = 0; mask < 32; mask++)
	{
		GqlQuery query = {0};
		GqlQueryPlan plan = {0};

		plan.request_semantics = (mask & 1) != 0;
		query.distinct = (mask & 2) != 0;
		query.has_scalar_where = (mask & 4) != 0;
		query.is_select = (mask & 8) != 0;
		query.quantified = (mask & 16) != 0;
		putchar(complete_distinct_match(&query, &plan) ? '1' : '0');
	}
	putchar('\n');
	for (int o = 1; o < 8; o++)
		for (int l = 0; l < 8; l++)
			printf("%" PRId64 ",", gql_exists_threshold(bounds[o], bounds[l]));
	putchar('\n');
	for (int n = 1; n < 8; n++)
		for (int o = 1; o < 8; o++)
			for (int l = 0; l < 8; l++)
				printf("%" PRId64 ",", gql_page_size(bounds[n], bounds[o], bounds[l]));
}

/* The two extracted parser fragments see complete token spellings.
 * Keep the feature ID and source position instead of emitting a row. */
typedef struct GqlParser
{
	const char *cursor;
	const char **words;
	unsigned start;
	const char *id;
	unsigned at;
	const char *text;
	int token;
	bool request_syntax;
} GqlParser;

static bool
keyword(GqlParser *p, const char *word)
{
	return strcmp(p->words[p->start], word) == 0;
}

static bool
name_followed_by(GqlParser *p, char c)
{
	return p->words[p->start + 1][0] == c;
}

static void
next_token(GqlParser *p)
{
	p->start++;
}

static void
flag_feature(GqlParser *p, const char *id, unsigned at)
{
	if (p->id)
		exit(17);
	p->id = id;
	p->at = at;
}

static void
expect_keyword(GqlParser *p, const char *word)
{
	if (!keyword(p, word))
		exit(18);
	next_token(p);
}

#define parse_error(...) exit(19)
#include "match_syntax.h"

typedef struct ProbeKey { bool descending, nulls_first; } ProbeKey;

static void
parse_nulls(GqlParser *parser, ProbeKey *key)
{
#include "null_syntax.h"
}
#undef parse_error

/* Request RETURN after name resolution. K is a LET variable whose
 * bound expression now points to X. The last three shapes are not
 * bare references, even when their lowered expression is a variable. */
static char
alias_of(unsigned shape, const char *alias)
{
	const char *words[] = {"", "", "", "", ""};
	const char *text = shape == 1 || shape == 3 ? "K" : "X";
	const bool select = false;
	GqlParser start = {.words = words, .text = text, .token = shape == 2 ? '(' : 'x'};
	GqlParser current = {.words = words, .request_syntax = true, .start = shape < 2 ? 1 : 3};
	GqlParser *parser = &current;
	enum { GQL_EXPR_VARIABLE, OTHER };
	struct { int kind; const char *alias, *variable; } item = {
		.kind = shape <= 2 ? GQL_EXPR_VARIABLE : OTHER, .variable = "X"
	}, *expr = &item;

	if (alias)
	{
		words[current.start] = "AS";
		words[current.start + 1] = alias;
	}
#define record_name_span(p,s) ((void) 0)
#define identifier(p) ((p)->words[(p)->start])
#define name_token(p) ((p)->token == 'x')
#define find_let_binding(p,n) ((n)[0] == 'K' ? (n) : NULL)
#define pstrdup(x) (x)
#define parse_error(...) return '-'
#include "return_alias.h"
#undef parse_error
#undef pstrdup
#undef find_let_binding
#undef name_token
#undef identifier
#undef record_name_span
	if (parser->id || !expr->alias || expr->alias[1] || (alias && start.start != parser->start))
		exit(22);
	return expr->alias[0];
}

static void
default_checks(void)
{
	const char *modes[][4] = {
		{"(", "", "", ""}, {"REPEATABLE", "ELEMENTS", "(", ""},
		{"REPEATABLE", "ELEMENT", "BINDINGS", "("},
		{"DIFFERENT", "EDGES", "(", ""}, {"DIFFERENT", "RELATIONSHIP", "BINDINGS", "("},
		{"DIFFERENT", "=", "", ""}, {"REPEATABLE", "=", "", ""}
	};
	const char *orders[][3] = {{"", "", ""}, {"NULLS", "FIRST", ""}, {"NULLS", "LAST", ""}};
	const GqlPathMode paths[] = {
		GQL_PATH_UNSPECIFIED, GQL_PATH_WALK, GQL_PATH_TRAIL, GQL_PATH_SIMPLE, GQL_PATH_ACYCLIC
	};

	putchar('\n');
	for (unsigned i = 0; i < sizeof(modes) / sizeof(modes[0]); i++)
	{
		GqlParser parser = {.words = modes[i]};
		GqlQuery query = {0};

		parse_match_mode(&parser, &query);
		if (parser.at || parser.start != (i == 2 || i == 4 ? 3U : i >= 1 && i <= 4 ? 2U : 0U))
			exit(20);
		putchar(query.match_mode == GQL_MATCH_UNSPECIFIED ? 'U' :
				query.match_mode == GQL_MATCH_REPEATABLE_ELEMENTS ? 'R' :
				query.match_mode == GQL_MATCH_DIFFERENT_EDGES ? 'D' : '?');
		putchar(!parser.id ? '-' : !strcmp(parser.id, "G002") ? '2' :
				!strcmp(parser.id, "G003") ? '3' : '?');
		for (unsigned j = 0; j < sizeof(paths) / sizeof(paths[0]); j++)
		{
			GqlPattern pattern = {.path_mode = paths[j]};

			putchar(gql_path_requires_distinct_edges(&query, &pattern) ? '1' : '0');
		}
	}
	putchar('\n');
	for (unsigned d = 0; d < 2; d++)
		for (unsigned i = 0; i < sizeof(orders) / sizeof(orders[0]); i++)
		{
			GqlParser parser = {.words = orders[i]};
			ProbeKey key = {.descending = d != 0};

			parse_nulls(&parser, &key);
			if (parser.at || parser.start != (i ? 2U : 0U))
				exit(21);
			putchar(key.nulls_first ? '1' : '0');
			putchar(!parser.id ? '-' : !strcmp(parser.id, "GA03") ? '3' : '?');
		}
	putchar('\n');
	for (unsigned mask = 0; mask < 8; mask++)
		putchar(gql_nulls_first(mask & 1, mask & 2, mask & 4) ? '1' : '0');
}

static void
alias_checks(void)
{
	const char *aliases[] = {NULL, "X", "K", "Y"};

	putchar('\n');
	for (unsigned i = 0; i < 5; i++)
		for (unsigned j = 0; j < 4; j++)
			putchar(alias_of(i, aliases[j]));
}

/* ASCII and marker-only probe. Non-ASCII decoding must never be
 * reached: a private first byte is rejected before reading any suffix. */
#include "reserved_words.h"
#define PG_UTF8 6
#define pg_encoding_mblen(e,s) (abort(), 0)
#define gql_forbidden_category(c) (abort(), false)
#include "private_names.h"
#undef gql_forbidden_category
#undef pg_encoding_mblen
#undef PG_UTF8

static void
observe_private(const char *name)
{
	if (gql_visible_binding_name(name) ||
		!gql_identifier_has_forbidden_chars(name, (int) strlen(name), 6))
		exit(23);
	printf("%s,", name);
}

static void
private_names(void)
{
	const int samples[] = {1, 2, 9, 10, 127, 512, 8192};
	const char *bases[] = {"exists", "sort1", "x_y"};
	char name[128];

	putchar('\n');
	putchar(gql_visible_binding_name(NULL) ? '1' : '0');
	putchar(gql_visible_binding_name("") ? '1' : '0');
	for (unsigned i = 0; i < 128; i++)
	{
		char text[] = {(char) i, 0};

		putchar(gql_visible_binding_name(text) ? '1' : '0');
		putchar(gql_identifier_has_forbidden_chars(text, 1, 6) ? '0' : '1');
		putchar(ascii_identifier_byte(i, true) ? '1' : '0');
		putchar(ascii_identifier_byte(i, false) ? '1' : '0');
	}
	putchar('\n');
	observe_private(EXISTS_NAME);
	observe_private(FOR_TABLE_NAME);
	for (unsigned i = 0; i < sizeof(samples) / sizeof(samples[0]); i++)
	{
		int serial = samples[i];

		for (unsigned j = 0; j < sizeof(bases) / sizeof(bases[0]); j++)
		{
			snprintf(name, sizeof(name), YIELD_NAME, serial, bases[j]);
			observe_private(name);
			snprintf(name, sizeof(name), LET_NAME, serial, bases[j]);
			observe_private(name);
		}
		snprintf(name, sizeof(name), ORDER_NAME, serial);
		observe_private(name);
		snprintf(name, sizeof(name), SELECT_NAME, serial - 1);
		observe_private(name);
		for (unsigned j = 0; j < 2; j++)
		{
			char prior[128];

			memcpy(prior, name, sizeof(prior));
			if (snprintf(name, sizeof(name), EXTEND_NAME, prior) >= (int) sizeof(name))
				exit(24);
			observe_private(name);
		}
		snprintf(name, sizeof(name), SHADOW_NAME, serial - 1);
		observe_private(name);
		snprintf(name, sizeof(name), CALL_NAME, serial);
		observe_private(name);
		snprintf(name, sizeof(name), CALL_REFERENCE_NAME, serial);
		observe_private(name);
		snprintf(name, sizeof(name), OWNER_NAME, serial);
		observe_private(name);
	}
	putchar('\n');
	for (unsigned i = 0; i < sizeof(reserved_words) / sizeof(reserved_words[0]); i++)
	{
		if (i && strcmp(reserved_words[i - 1], reserved_words[i]) >= 0)
			exit(25);
		printf("%zu,", strlen(reserved_words[i]));
	}
}

/* Run the parser's escape loop with a one-scalar sink. The server
 * conversion hook observes nonzero scalar values before encoding.
 * Zero must take the counted character path. */
typedef uint32_t pg_wchar;
typedef struct
{
	bool failed;
	int written;
	uint32_t scalar;
} ScalarSink, *StringInfo;

static void
capture_scalar(StringInfo sink, const char *encoded)
{
	memcpy(&sink->scalar, encoded, sizeof(sink->scalar));
	if (!sink->scalar)
		exit(26);
	sink->written++;
}

#define MAX_UNICODE_EQUIVALENT_STRING sizeof(uint32_t)
#define parse_error(...) do { value->failed = true; return; } while (0)
#define appendStringInfoChar(s,c) do { (s)->written++; (s)->scalar = (unsigned char) (c); } while (0)
#define pg_unicode_to_server(u,d) memcpy((d), &(u), sizeof(uint32_t))
#define appendStringInfoString(s,d) capture_scalar(s,d)

/* Supply the host Nd category at the parser boundary. */
#define PG_U_DECIMAL_NUMBER 1
#define utf8_to_unicode(s) ((((s)[0] & 31U) << 6) | ((s)[1] & 63U))
#define unicode_category(u) ((u) == 0x0661 ? PG_U_DECIMAL_NUMBER : 0)
#define pg_utf_mblen(s) 2
#include "source_probe.h"
#undef pg_utf_mblen
#undef unicode_category
#undef utf8_to_unicode
#undef PG_U_DECIMAL_NUMBER
#undef appendStringInfoString
#undef pg_unicode_to_server
#undef appendStringInfoChar
#undef parse_error
#undef MAX_UNICODE_EQUIVALENT_STRING

static void
escape_bands(int width, const char *hex)
{
	uint32_t limit = 1U << (4 * width);
	bool prior = false;

	putchar('\n');
	for (uint32_t u = 0; u < limit; u++)
	{
		char digits[10] = {width == 4 ? 'u' : 'U'};
		GqlParser parser = {.cursor = digits};
		ScalarSink sink = {0};

		for (int i = 0; i < width; i++)
			digits[width - i] = hex[(u >> (4 * i)) & 15];
		digits[width + 1] = 'F';
		append_quoted_escape(&parser, &sink);
		if (parser.cursor != digits + width + 1 ||
			(sink.failed ? sink.written != 0 : (sink.written != 1 || sink.scalar != u)))
			exit(27);
		if (sink.failed == prior)
		{
			printf("%" PRIu32 ",", u);
			prior = !sink.failed;
		}
	}
	if (prior)
		printf("%" PRIu32 ",", limit);
}

static void
source_checks(void)
{
	const char *bad[] = {"u", "u000", "u000G", "U00000", "U0000x0", "U+12345"};

	for (unsigned i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
	{
		GqlParser parser = {.cursor = bad[i]};
		ScalarSink sink = {0};

		append_quoted_escape(&parser, &sink);
		if (!sink.failed || sink.written)
			exit(28);
	}
	for (int i = 0; i < 3; i++)
	{
		char name[] = "xyz";

		name[i] = 0;
		if (!gql_identifier_has_forbidden_chars(name, 3, 6))
			exit(29);
	}
	escape_bands(4, "0123456789abcdef");
	escape_bands(6, "0123456789ABCDEF");
	putchar('\n');
	for (int i = 0; i < 128; i++)
	{
		char seq[] = {(char) i, 0};
		int width = number_digit_width(seq, 10, true);

		if (width != 0 && width != 1)
			exit(30);
		putchar(width ? '1' : '0');
		putchar(needs_quoted_escape(i, false, i < 32 || i == 127,
								   ascii_separator_byte(i)) ? '0' : '1');
	}
	if (number_digit_width("\331\241", 10, true) != 2 ||
		number_digit_width("\303\251", 10, true) ||
		number_digit_width("\331\241", 16, true) ||
		number_digit_width("\331\241", 10, false))
		exit(31);
	putchar('\n');
	for (int i = 0; i < 128; i++)
		printf("%u,", (unsigned) keyword_upper_byte((uint8_t) i));
}

/* Distinct probe OIDs and operator names. The seven family flags,
 * conditional traversal and operator dispatch come from production. */
typedef uint32_t Oid;
typedef uint32_t uint32;
enum {InvalidOid, DATEOID, TIMEOID, TIMETZOID, TIMESTAMPOID,
	TIMESTAMPTZOID, INTERVALOID, INT4OID};
enum {GQL_SCALAR_ADD, GQL_SCALAR_SUBTRACT, GQL_SCALAR_MULTIPLY, GQL_SCALAR_DIVIDE,
	GQL_SCALAR_CASE, GQL_SCALAR_SIMPLE_CASE, GQL_SCALAR_COALESCE, GQL_SCALAR_NULLIF,
	PROBE_LEAF};
typedef struct GqlScalarExpr
{
	bool request_semantics;
	int kind;
	uint32 duration_family;
	const struct GqlScalarExpr *left;
	const struct GqlScalarExpr *right;
	const struct GqlScalarExpr *otherwise;
} GqlScalarExpr;
#define check_stack_depth() ((void) 0)
#include "temporal_probe.h"
#undef check_stack_depth

static void
temporal_checks(void)
{
	const uint32 tags[] = {GQL_TYPED_DATE, GQL_TYPED_LOCAL_TIME, GQL_TYPED_ZONED_TIME,
		GQL_TYPED_LOCAL_DATETIME, GQL_TYPED_ZONED_DATETIME, GQL_TYPED_DAY_TIME, GQL_TYPED_YEAR_MONTH};
	const Oid carriers[] = {DATEOID, TIMEOID, TIMETZOID, TIMESTAMPOID,
		TIMESTAMPTZOID, INTERVALOID, INTERVALOID, INT4OID};
	const uint32 units[] = {0, GQL_TYPED_DAY_TIME, GQL_TYPED_YEAR_MONTH,
		GQL_TYPED_DAY_TIME | GQL_TYPED_YEAR_MONTH};

	putchar('\n');
	for (unsigned i = 0; i < 7; i++)
		printf("%" PRIu32 ",", tags[i]);
	putchar('\n');
	for (int req = 0; req <= 1; req++)
		for (int op = GQL_SCALAR_ADD; op <= GQL_SCALAR_DIVIDE; op++)
			for (int i = 0; i < 8; i++)
				for (int j = 0; j < 8; j++)
				{
					GqlScalarExpr probe = {.request_semantics = req != 0, .kind = op};
					Oid result = datetime_arithmetic_type(&probe, carriers[i], carriers[j]);

					if (result != InvalidOid && result != TIMESTAMPOID && result != TIMESTAMPTZOID)
						exit(32);
					putchar(result == InvalidOid ? '-' : result == TIMESTAMPOID ? 'L' : 'Z');
				}
	putchar('\n');
	for (int i = 0; i < 4; i++)
		for (int j = 0; j < 4; j++)
			for (int k = 0; k < 4; k++)
			{
				GqlScalarExpr a = {.kind = PROBE_LEAF, .duration_family = units[i]};
				GqlScalarExpr b = {.kind = PROBE_LEAF, .duration_family = units[j]};
				GqlScalarExpr c = {.kind = PROBE_LEAF, .duration_family = units[k]};
				GqlScalarExpr test = {.kind = GQL_SCALAR_CASE, .left = &a, .right = &b, .otherwise = &c};
				GqlScalarExpr arms = {.kind = GQL_SCALAR_SIMPLE_CASE, .left = &a, .right = &test};
				GqlScalarExpr drop = {.kind = GQL_SCALAR_NULLIF, .left = &a, .right = &arms};
				GqlScalarExpr first = {.kind = GQL_SCALAR_COALESCE, .left = &drop, .right = &b};

				printf("%" PRIu32 ",%" PRIu32 ",%" PRIu32 ",%" PRIu32 ",",
					   duration_family(&test), duration_family(&arms),
					   duration_family(&drop), duration_family(&first));
			}
}

/* Graph-local ID validation and projection spelling. Replace the
 * PostgreSQL error boundary and the output destination only. */
typedef int64_t int64;
typedef void Node;
#define ereturn(ctx,v,...) do { (void) (ctx); return (v); } while (0)
#define StringInfo char *
#define appendStringInfo(buf,...) snprintf(buf, 128, __VA_ARGS__)
#include "element_probe.h"
#undef appendStringInfo
#undef StringInfo
#undef ereturn

/* The input row fields and NULL bits have already been fetched.
 * An out-of-range index terminates the projection. */
static void
packed_check(unsigned mask, const int *indices)
{
	const int width = 3;
	const int nslots = 3;
	int max_slot = -1;
	const int ids[] = {'A', 'B', 'C'};
	bool missing[] = {(mask & 1) != 0, (mask & 2) != 0, (mask & 4) != 0};
	int values[3] = {0};
	bool nulls[3] = {false};

#define elog(...) do { putchar('X'); return; } while (0)
#include "packed_probe.h"
#undef elog
	if (max_slot < 0 || max_slot >= width)
		exit(33);
	for (int i = 0; i < nslots; i++)
	{
		if (indices[i] > max_slot)
			exit(34);
		putchar(nulls[i] ? '-' : values[i]);
	}
}

static void
projection_checks(void)
{
	char sql[128] = {0};
	const int64 cases[] = {INT64_MIN, -1, 0, 1, 9, 10, 4294967296, INT64_MAX};

	emit_element_id(sql, "id");
	if (strcmp(sql, "id::pg_catalog.text COLLATE pg_catalog.\"C\"") != 0)
		exit(35);
	putchar('\n');
	for (unsigned i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
	{
		if (graphid_check(cases[i], NULL))
			printf("%" PRId64 ",", cases[i]);
		else
			putchar('X');
	}
	putchar('\n');
	for (unsigned mask = 0; mask < 8; mask++)
		for (int a = 0; a < 4; a++)
			for (int b = 0; b < 4; b++)
				for (int c = 0; c < 4; c++)
					packed_check(mask, (int[]) {a, b, c});
}

/* Recorded feature counters and edits stand in for parser allocations. */
typedef struct SessionCursor
{
	const char *text;
	int quoted_length;
	const char **tokens;
	int at;
	int token;
	const char *features[2];
	int nfeatures;
} SessionCursor;
typedef struct SessionPlan
{
	bool session_reset_seen;
	const char *session_set_tz;
	int changes;
} SessionPlan;
enum {TOKEN_PARAMETER = 1, GQL_SESSION_PARAMETER, GQL_SESSION_RESET_GRAPH};
enum {jbvNumeric, jbvString, jbvBool, jbvNull};
typedef struct { int type; } ScalarTag;

static void
session_advance(SessionCursor *p)
{
	p->text = p->tokens[++p->at];
	p->token = strcmp(p->text, "x") == 0 ? TOKEN_PARAMETER : 0;
}

static void
session_feature(SessionCursor *p, const char *name)
{
	if (p->nfeatures >= 2)
		exit(36);
	p->features[p->nfeatures++] = name;
}

static void
session_edit(SessionPlan *q, int kind, const char *name)
{
	if (kind == GQL_SESSION_RESET_GRAPH)
		q->changes |= 1;
	else if (kind == GQL_SESSION_PARAMETER)
		q->changes |= name ? 4 : 2;
	else
		exit(37);
}

static char zone_text[32];
#define GqlParser SessionCursor
#define GqlQuery SessionPlan
#define keyword(p,k) (strcmp((p)->text,(k)) == 0)
#define next_token session_advance
#define expect_keyword(p,k) do { if (!keyword(p,k)) exit(38); next_token(p); } while (0)
#define record_session_edit(p,q,k,n,...) session_edit(q,k,n)
#define parse_error(...) ((void) 0)
#define flag_feature(p,k,s) ((void) (s), session_feature(p,k))
#define psprintf(...) (snprintf(zone_text, sizeof(zone_text), __VA_ARGS__), zone_text)
#include "session_probe.h"
#undef psprintf
#undef flag_feature
#undef parse_error
#undef record_session_edit
#undef expect_keyword
#undef next_token
#undef keyword
#undef GqlQuery
#undef GqlParser

static void
zone_ranges(void)
{
	const char *bad[] = {"-00", "z", "", " 00", "+00:0", "+1A", "+00X11", "+00:0x"};
	SessionCursor z = {.text = "Z", .quoted_length = 1};

	if (!session_offset(&z) || strcmp(session_offset(&z), "+00:00"))
		exit(39);
	z.quoted_length = 2;
	if (session_offset(&z))
		exit(40);
	for (unsigned i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
	{
		z.text = bad[i];
		z.quoted_length = (int) strlen(z.text);
		if (session_offset(&z))
			exit(41);
	}
	putchar('\n');
	for (int sign = 0; sign < 2; sign++)
		for (int h = 0; h < 100; h++)
		{
			int lo = 0;
			int hi = 0;

			for (int m = 0; m < 100; m++)
			{
				char raw[32];
				char canonical[32];
				int accepted = 0;
				int total = m == 0 ? 3 : 2;
				char mark = sign ? '-' : '+';

				snprintf(canonical, sizeof(canonical), "%c%02d:%02d", mark, h, m);
				for (int i = 0; i < total; i++)
				{
					snprintf(raw, sizeof(raw), "%c%02d%02d", mark, h, m);
					if (i == 2)
						raw[3] = 0;
					z.text = i == 0 ? canonical : raw;
					z.quoted_length = (int) strlen(z.text);
					const char *result = session_offset(&z);

					if (result && strcmp(result, canonical) != 0)
						exit(42);
					accepted += result != NULL;
				}
				if (accepted)
				{
					if (accepted != total || (hi && m != hi))
						exit(43);
					if (!hi)
						lo = m;
					hi = m+1;
				}
			}
			printf("%d,%d,", lo, hi);
		}
}

static void
session_checks(void)
{
	const char *forms[][4] = {
		{"RESET",""}, {"RESET","CHARACTERISTICS",""}, {"RESET","ALL","CHARACTERISTICS",""},
		{"RESET","SCHEMA",""}, {"RESET","GRAPH",""}, {"RESET","PROPERTY","GRAPH",""},
		{"RESET","TIME","ZONE",""}, {"RESET","PARAMETERS",""}, {"RESET","ALL","PARAMETERS",""},
		{"RESET","x",""}, {"RESET","PARAMETER","x",""}
	};

	zone_ranges();
	putchar('\n');
	for (int i = 0; i < 4; i++)
		for (int j = 0; j < 4; j++)
			putchar(scalar_gate((ScalarTag){i}, (ScalarTag){j}) ? '1' : '0');
	putchar('\n');
	for (unsigned i = 0; i < sizeof(forms) / sizeof(forms[0]); i++)
	{
		SessionPlan plan = {0};
		SessionCursor parser = {.tokens = forms[i], .text = forms[i][0]};

		if (!reset_command(&parser, &plan) || !plan.session_reset_seen || *parser.text)
			exit(44);
		for (int k = 0; k < parser.nfeatures; k++)
			printf("%s", parser.features[k]);
		if (plan.session_set_tz && strcmp(plan.session_set_tz, "+00:00"))
			exit(45);
		printf("/%d%d,", plan.changes, plan.session_set_tz != NULL);
	}
}

int
main(void)
{
	char codes[4096 + 32];

	for (scenario = 0; scenario < 6; scenario++)
	{
		int result = run(codes) || primary_masks(codes + 4096);

		if (result)
			return result;
	}
	if (fwrite(codes, 1, sizeof(codes), stdout) != sizeof(codes))
		return 1;
	putchar('\n');
	if (exit_gaps() || layouts())
		return 5;
	putchar('\n');
	for (unsigned e = 0; e < 2; e++)
		for (unsigned p = 0; p < 9; p++)
			for (unsigned a = 0; a < 12; a++)
				for (unsigned b = 0; b < 2; b++)
				{
					int status = dispatch(e != 0, p, a, b != 0);

					if (status)
						return status;
				}
	int status = distinct_pairs();

	if (status)
		return status;
	exists_checks();
	default_checks();
	alias_checks();
	private_names();
	source_checks();
	temporal_checks();
	projection_checks();
	session_checks();
	return 0;
}
