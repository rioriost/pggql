/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PROPERTY_PROGRAM_H
#define PG_GQL_PROPERTY_PROGRAM_H

/* Bounded reads of compiled Boolean and arithmetic operands. */

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures op == GQL_SCALAR_ADD || op == GQL_SCALAR_SUBTRACT; // @{
    ensures \result == op; // @{
*/
static GqlScalarKind
checked_additive_operator(int op)
{
	if (op != GQL_SCALAR_ADD && op != GQL_SCALAR_SUBTRACT)
		invalid_boolean_program();
	return op;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(code) && 0 <= code->cursor <= code->len; // @{
    requires \valid_read(code->data+(0..code->len-1)); // @{
    requires \separated(code,code->data+(0..code->len-1)); // @{
    assigns code->cursor; // @{
    ensures code->cursor == \old(code->cursor)+4; // @{
    ensures code->cursor <= \result <= code->len; // @{
    ensures \result == code->cursor + map_word(code->data+\old(code->cursor)); // @{
*/
static int
read_boolean_end(StringInfo code)
{
	uint32		span;

	if (code->len - code->cursor < 4)
		invalid_boolean_program();
	span = pq_getmsgint(code, 4);
	if (span > (uint32) (code->len - code->cursor))
		invalid_boolean_program();
	return code->cursor + span;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(code) && 0 <= code->cursor <= code->len; // @{
    requires \valid_read(code->data+(0..code->len-1)); // @{
    requires \separated(code,code->data+(0..code->len-1)); // @{
    requires step_bytes > 0; // @{
    assigns code->cursor; // @{
    ensures \result.data == code->data+\old(code->cursor)+4; // @{
    ensures \result.cursor == 0 && \result.maxlen == 0; // @{
    ensures 0 < \result.len && \result.len % step_bytes == 0; // @{
    ensures code->cursor == \old(code->cursor)+4+\result.len; // @{
    ensures code->cursor < code->len; // @{
    ensures \result.len == (int32)map_word(code->data+\old(code->cursor)); // @{
*/
static StringInfoData
read_arithmetic_steps(StringInfo code, int step_bytes)
{
	int			size = pq_getmsgint(code, 4);
	StringInfoData steps;

	if (size <= 0 || size % step_bytes != 0 || size >= code->len - code->cursor)
		invalid_boolean_program();
	steps = (StringInfoData) {.data = code->data + code->cursor, .len = size};
	code->cursor += size;
	return steps;
}

// codeql[cpp/commented-out-code]
/*@ logic integer sign_flag{L}(char *p) = (uint8_t)p[0]; // @{
    logic integer sign_width{L}(char *p) = (integer)(uint8_t)p[1]*256+(integer)(uint8_t)p[2]; // @{
    predicate exact_sign{L}(char *p) = (sign_flag(p) & GQL_BOOL_SIGN_EXACT) != 0; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid(code) && 0 <= code->cursor <= code->len; // @{
    requires \valid_read(code->data+(0..code->len-1)); // @{
    requires \separated(code,code->data+(0..code->len-1)); // @{
    assigns code->cursor; // @{
    ensures 0 <= \result; // @{
    ensures \old(code->cursor)+1 <= code->cursor <= code->len; // @{
    ensures !exact_sign(code->data+\old(code->cursor)) ==> code->cursor == \old(code->cursor)+1; // @{
    ensures !exact_sign(code->data+\old(code->cursor)) ==> \result == sign_flag(code->data+\old(code->cursor)); // @{
    ensures !exact_sign(code->data+\old(code->cursor)) ==>
            (\result & ~(GQL_BOOL_SIGN_NEGATE | GQL_BOOL_SIGN_CURE)) == 0; // @{
    ensures exact_sign(code->data+\old(code->cursor)) ==> code->cursor == \old(code->cursor)+3; // @{
    ensures exact_sign(code->data+\old(code->cursor)) ==> 0 <= sign_width(code->data+\old(code->cursor)) <= 256; // @{
    ensures exact_sign(code->data+\old(code->cursor)) ==>
            (sign_flag(code->data+\old(code->cursor)) & ~(GQL_BOOL_SIGN_NEGATE | GQL_BOOL_SIGN_EXACT | GQL_BOOL_SIGN_UNSIGNED)) == 0; // @{
    ensures exact_sign(code->data+\old(code->cursor)) ==>
            \result == (sign_flag(code->data+\old(code->cursor)) + (sign_width(code->data+\old(code->cursor)) * (1 << GQL_BOOL_SIGN_WIDTH_SHIFT))); // @{
*/
static int
read_boolean_sign(StringInfo code)
{
	int			sign = pq_getmsgbyte(code);

	if (sign & GQL_BOOL_SIGN_EXACT)
	{
		int			width = pq_getmsgint(code, 2);

		if ((sign & ~(GQL_BOOL_SIGN_NEGATE | GQL_BOOL_SIGN_EXACT | GQL_BOOL_SIGN_UNSIGNED)) != 0 ||
			width < 0 || width > 256)
			invalid_boolean_program();
		//@ assert width == sign_width(code->data+\at(code->cursor,Pre));
		/* The low byte already holds the validated flags. */
		sign += width * (1 << GQL_BOOL_SIGN_WIDTH_SHIFT);
	}
	else if ((sign & ~(GQL_BOOL_SIGN_NEGATE | GQL_BOOL_SIGN_CURE)) != 0)
		invalid_boolean_program();
	return sign;
}

// codeql[cpp/commented-out-code]
/*@ predicate term_sign{L}(StringInfo code) = code->cursor < code->len &&
          code->data[code->cursor] == GQL_BOOL_INPUT_TERM_SIGN; // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid(code) && 0 <= code->cursor <= code->len; // @{
    requires \valid_read(code->data+(0..code->len-1)); // @{
    requires \separated(code,code->data+(0..code->len-1)); // @{
    assigns code->cursor; // @{
    ensures !\old(term_sign(code)) ==> \result == -1 && code->cursor == \old(code->cursor); // @{
    ensures \old(term_sign(code)) ==> 0 <= \result; // @{
    ensures \old(term_sign(code)) ==> \old(code->cursor)+1+1 <= code->cursor <= code->len; // @{
    ensures \old(term_sign(code)) ==> !exact_sign(code->data+\old(code->cursor)+1) ==> code->cursor == \old(code->cursor)+1+1; // @{
    ensures \old(term_sign(code)) ==> !exact_sign(code->data+\old(code->cursor)+1) ==> \result == sign_flag(code->data+\old(code->cursor)+1); // @{
    ensures \old(term_sign(code)) ==> !exact_sign(code->data+\old(code->cursor)+1) ==>
            (\result & ~(GQL_BOOL_SIGN_NEGATE | GQL_BOOL_SIGN_CURE)) == 0; // @{
    ensures \old(term_sign(code)) ==> exact_sign(code->data+\old(code->cursor)+1) ==> code->cursor == \old(code->cursor)+1+3; // @{
    ensures \old(term_sign(code)) ==> exact_sign(code->data+\old(code->cursor)+1) ==> 0 <= sign_width(code->data+\old(code->cursor)+1) <= 256; // @{
    ensures \old(term_sign(code)) ==> exact_sign(code->data+\old(code->cursor)+1) ==>
            (sign_flag(code->data+\old(code->cursor)+1) & ~(GQL_BOOL_SIGN_NEGATE | GQL_BOOL_SIGN_EXACT | GQL_BOOL_SIGN_UNSIGNED)) == 0; // @{
    ensures \old(term_sign(code)) ==> exact_sign(code->data+\old(code->cursor)+1) ==>
            \result == (sign_flag(code->data+\old(code->cursor)+1) + (sign_width(code->data+\old(code->cursor)+1) * (1 << GQL_BOOL_SIGN_WIDTH_SHIFT))); // @{
*/
static int
read_boolean_term_sign(StringInfo code)
{
	if (code->cursor == code->len || code->data[code->cursor] != GQL_BOOL_INPUT_TERM_SIGN)
		return -1;
	code->cursor++;
	return read_boolean_sign(code);
}

typedef struct GqlBooleanFrame
{
	bytea	   *bytes;
	GqlPropertyScalar scalar;
} GqlBooleanFrame;

typedef struct GqlBooleanString
{
	GqlScalarKind op;
	GqlNormalForm form;
	GqlPropertyScalar left;
	GqlPropertyScalar right;
	char	   *left_copy;
	char	   *right_copy;
	GqlBooleanFrame result;
	int			references;
} GqlBooleanString;

typedef struct GqlBooleanValue
{
	Datum		value;
	GqlBooleanOperand kind;
	uint32		slot;
	bool		temporary;
	bool		cached_string;
	bool		borrowed;
	bool		wide_exact;		/* Private decimal coefficient, never a property frame. */
	bool		open_numeric;	/* Dynamic operand in request arithmetic. */
	bool		json_numeric;	/* Cured JSONB input, not an open result type. */
} GqlBooleanValue;

typedef struct GqlBooleanProperty
{
	const char *name;
	uint32		length;
	uint32		slot;
} GqlBooleanProperty;

typedef struct GqlBooleanPropertyValue
{
	GqlBooleanProperty property;
	const char *bytes;
	Size		size;
	GqlPropertyScalar scalar;
	bool		decoded;
} GqlBooleanPropertyValue;

typedef struct GqlScalarProbePlan
{
	const GqlExistsFragment *fragment;
	SPIPlanPtr	stmt;
} GqlScalarProbePlan;

typedef struct GqlScalarCapture
{
	Oid			type;
	Datum		value;
	bool		isnull;
	HeapTupleHeader copy;
} GqlScalarCapture;

typedef struct GqlBooleanInputs
{
	int			count;
	Datum	   *values;
	bool	   *nulls;
	bool	   *identities;
	bytea	  **maps;
	Jsonb	  **json_maps;
	bool	   *json_map_slots;
	bool		wide_deferred;	/* Lazy choices use the ordinary frame reader. */
	bool		wide_replay;	/* Separate exact and property slots in a closed arithmetic chain. */
	int			nconstants[2];
	Datum	   *constants[2];
	bool	   *constant_nulls[2];
	GqlBooleanFrame *frames[2];
	HTAB	   *properties;
	const GqlBooleanValue *case_operand;
	const GqlQueryPlan *dispatch;
	int			capture_count;
	bool	   *reference_captures;
	GqlScalarCapture *probe_captures;
	GqlScalarProbePlan probe_plans[8];
	const List *matched_graphs;
	SPIPlanPtr *matched_plans;
	bool		unit_sets;
	bool		spi_connected;
	MemoryContext string_scratch;
	GqlBooleanString strings[4];
} GqlBooleanInputs;

// codeql[cpp/commented-out-code]
/*@ logic integer constant_column(integer k) =
          k == GQL_BOOL_INPUT_JSON || k == GQL_BOOL_INPUT_RAW_JSON ? 0 : 1; // @{
    predicate constant_inputs{L}(GqlBooleanInputs *a, integer c) =
          0 <= a->nconstants[c] && \valid_read(a->constant_nulls[c]+(0..a->nconstants[c]-1)) &&
          \valid_read(a->constants[c]+(0..a->nconstants[c]-1)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(inputs) && constant_inputs(inputs,constant_column(kind)); // @{
    assigns \nothing; // @{
    ensures 0 <= slot < inputs->nconstants[constant_column(kind)]; // @{
    ensures \result.kind == kind && \result.slot == slot; // @{
    ensures !\result.temporary && !\result.cached_string && !\result.borrowed; // @{
    ensures !\result.open_numeric && !\result.json_numeric; // @{
    ensures inputs->constant_nulls[constant_column(kind)][slot] ==> \result.value == 0; // @{
    ensures !inputs->constant_nulls[constant_column(kind)][slot] ==>
            \result.value == inputs->constants[constant_column(kind)][slot]; // @{
*/
static GqlBooleanValue
read_boolean_constant(GqlBooleanInputs *inputs, GqlBooleanOperand kind, uint32 slot)
{
	int			column = kind == GQL_BOOL_INPUT_JSON || kind == GQL_BOOL_INPUT_RAW_JSON ? 0 : 1;

	//@ assert column == constant_column(kind);
	if (slot >= (uint32) inputs->nconstants[column])
		invalid_boolean_program();
	return (GqlBooleanValue) {.kind = kind, .slot = slot,
		.value = inputs->constant_nulls[column][slot] ? (Datum) 0 : inputs->constants[column][slot]};
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(code) && 0 <= code->cursor <= code->len; // @{
    requires \valid_read(code->data+(0..code->len-1)); // @{
    requires \separated(code,code->data+(0..code->len-1)); // @{
    requires \valid_read(inputs) && \separated(inputs,code) && 0 <= inputs->count; // @{
    requires inputs->identities != \null ==> \valid_read(inputs->identities+(0..inputs->count-1)) &&
             \separated(code,inputs->identities+(0..inputs->count-1)); // @{
    requires inputs->json_map_slots != \null ==> \valid_read(inputs->json_map_slots+(0..inputs->count-1)) &&
             \separated(code,inputs->json_map_slots+(0..inputs->count-1)); // @{
    assigns code->cursor; // @{
    ensures 0 <= \result.slot < inputs->count; // @{
    ensures \result.slot == (uint32)(map_word(code->data+\old(code->cursor))-1); // @{
    ensures \result.length == map_word(code->data+\old(code->cursor)+4); // @{
    ensures code->cursor == \old(code->cursor)+8+\result.length && code->cursor <= code->len; // @{
    ensures \result.name == code->data+\old(code->cursor)+8; // @{
    ensures inputs->identities != \null ==> !inputs->identities[\result.slot]; // @{
    ensures json <==> inputs->json_map_slots != \null && inputs->json_map_slots[\result.slot]; // @{
*/
static __attribute__((unused)) GqlBooleanProperty
read_boolean_property_key(StringInfo code, GqlBooleanInputs *inputs, bool json) // lgtm[cpp/unused-static-function]
{
	GqlBooleanProperty key;

	if (code->len - code->cursor < 8)
		invalid_boolean_program();
	key.slot = (uint32) pq_getmsgint(code, 4) - 1;
	key.length = pq_getmsgint(code, 4);
	if (key.slot >= (uint32) inputs->count || key.length > (uint32) (code->len - code->cursor))
		invalid_boolean_program();
	//@ assert 0 <= key.slot < inputs->count;
	//@ assert 0 <= key.length <= code->len - code->cursor;
	if (inputs->identities != NULL && inputs->identities[key.slot])
		invalid_boolean_program();
	if (json != (inputs->json_map_slots != NULL && inputs->json_map_slots[key.slot]))
		invalid_boolean_program();
	key.name = pq_getmsgbytes(code, key.length);
	return key;
}

#endif
