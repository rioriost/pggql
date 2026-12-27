/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_INSPECTION_H
#define PG_GQL_DESCRIPTOR_INSPECTION_H

/* Descriptor inspection shared by types.c and its WP verification unit. */

/* §§4.12.1–5 and 18.9. The family is the dictionary key in each descriptor.
 * Store declared names once, independent of the SQL carrier, spelling,
 * constraints and nullability. ID090 and ID091 prefer NODE and EDGE. */
// codeql[cpp/commented-out-code]
/*@ requires family == GQL_TYPED_NULL || // @{
             family == GQL_TYPED_BOOL || // @{
             family == GQL_TYPED_INT || // @{
             family == GQL_TYPED_DEC || // @{
             family == GQL_TYPED_FLOAT || // @{
             family == GQL_TYPED_STRING || // @{
             family == GQL_TYPED_BYTES || // @{
             family == GQL_TYPED_DATE || // @{
             family == GQL_TYPED_LOCAL_TIME || // @{
             family == GQL_TYPED_ZONED_TIME || // @{
             family == GQL_TYPED_LOCAL_DATETIME || // @{
             family == GQL_TYPED_ZONED_DATETIME || // @{
             family == GQL_TYPED_DAY_TIME || // @{
             family == GQL_TYPED_YEAR_MONTH || // @{
             family == GQL_TYPED_PATH || // @{
             family == GQL_TYPED_LIST || // @{
             family == GQL_TYPED_RECORD || // @{
             family == GQL_TYPED_NODE || // @{
             family == GQL_TYPED_EDGE || // @{
             family == GQL_TYPED_TABLE || // @{
             family == GQL_TYPED_GRAPH || // @{
             family == GQL_TYPED_ANY; // @{
    assigns \result \from family; // @{
    ensures \result != \null && \valid_read(\result); // @{
    ensures \result->families == ((family == GQL_TYPED_INT || family == GQL_TYPED_DEC) ? // @{
            (GQL_TYPED_INT | GQL_TYPED_DEC) : // @{
            (family == GQL_TYPED_DAY_TIME || family == GQL_TYPED_YEAR_MONTH) ? GQL_TYPED_DURATION : // @{
            (family == GQL_TYPED_DATE || family == GQL_TYPED_LOCAL_TIME || family == GQL_TYPED_ZONED_TIME || // @{
             family == GQL_TYPED_LOCAL_DATETIME || family == GQL_TYPED_ZONED_DATETIME) ? // @{
            (GQL_TYPED_TEMPORAL & ~GQL_TYPED_DURATION) : family); // @{
    ensures family == GQL_TYPED_ANY ==> \result->kind == GQL_DYNAMIC_TYPE; // @{
    ensures family == GQL_TYPED_NULL ==> \result->kind == GQL_IMMATERIAL_TYPE; // @{
    ensures family == GQL_TYPED_LIST || family == GQL_TYPED_RECORD || // @{
            family == GQL_TYPED_PATH ==> \result->kind == GQL_CONSTRUCTED_TYPE; // @{
    ensures \result->object_base != \null <==> // @{
            family == GQL_TYPED_NODE || family == GQL_TYPED_EDGE || // @{
            family == GQL_TYPED_GRAPH || family == GQL_TYPED_TABLE; // @{
*/
const GqlTypeBase *
gql_type_base(uint32 family)
{
	static const GqlTypeBase boolean =
		{GQL_TYPED_BOOL, GQL_PREDEFINED_TYPE, "BOOLEAN DATA", "BOOLEAN", NULL};
	static const GqlTypeBase exact =
		{GQL_TYPED_INT | GQL_TYPED_DEC, GQL_PREDEFINED_TYPE, "EXACT NUMERIC DATA", NULL, NULL};
	static const GqlTypeBase approximate =
		{GQL_TYPED_FLOAT, GQL_PREDEFINED_TYPE, "FLOAT NUMERIC DATA", NULL, NULL};
	static const GqlTypeBase string =
		{GQL_TYPED_STRING, GQL_PREDEFINED_TYPE, "STRING DATA", "STRING", NULL};
	static const GqlTypeBase bytes =
		{GQL_TYPED_BYTES, GQL_PREDEFINED_TYPE, "BINARY DATA", "BYTES", NULL};
	static const GqlTypeBase instant =
		{GQL_TYPED_TEMPORAL & ~GQL_TYPED_DURATION, GQL_PREDEFINED_TYPE, "TEMPORAL INSTANT DATA", NULL, NULL};
	static const GqlTypeBase duration =
		{GQL_TYPED_DURATION, GQL_PREDEFINED_TYPE, "TEMPORAL DURATION DATA", NULL, NULL};
	static const GqlTypeBase node =
		{GQL_TYPED_NODE, GQL_PREDEFINED_TYPE, "NODE REFERENCE", "NODE", "NODE DATA"};
	static const GqlTypeBase edge =
		{GQL_TYPED_EDGE, GQL_PREDEFINED_TYPE, "EDGE REFERENCE", "EDGE", "EDGE DATA"};
	static const GqlTypeBase graph =
		{GQL_TYPED_GRAPH, GQL_PREDEFINED_TYPE, "GRAPH REFERENCE", "GRAPH", "GRAPH DATA"};
	static const GqlTypeBase table =
		{GQL_TYPED_TABLE, GQL_PREDEFINED_TYPE, "BINDING TABLE REFERENCE", "BINDING TABLE", "BINDING TABLE DATA"};
	static const GqlTypeBase record =
		{GQL_TYPED_RECORD, GQL_CONSTRUCTED_TYPE, "RECORD DATA", "RECORD", NULL};
	static const GqlTypeBase list =
		{GQL_TYPED_LIST, GQL_CONSTRUCTED_TYPE, "LIST VALUE DATA", "LIST", NULL};
	static const GqlTypeBase path =
		{GQL_TYPED_PATH, GQL_CONSTRUCTED_TYPE, "PATH VALUE DATA", "PATH", NULL};
	static const GqlTypeBase immaterial =
		{GQL_TYPED_NULL, GQL_IMMATERIAL_TYPE, "NULL DATA", NULL, NULL};
	static const GqlTypeBase dynamic =
		{GQL_TYPED_ANY, GQL_DYNAMIC_TYPE, "ANY DATA", "ANY", NULL};

	switch (family)
	{
		case GQL_TYPED_BOOL: return &boolean;
		case GQL_TYPED_INT:
		case GQL_TYPED_DEC: return &exact;
		case GQL_TYPED_FLOAT: return &approximate;
		case GQL_TYPED_STRING: return &string;
		case GQL_TYPED_BYTES: return &bytes;
		case GQL_TYPED_DATE:
		case GQL_TYPED_LOCAL_TIME:
		case GQL_TYPED_ZONED_TIME:
		case GQL_TYPED_LOCAL_DATETIME:
		case GQL_TYPED_ZONED_DATETIME: return &instant;
		case GQL_TYPED_DAY_TIME:
		case GQL_TYPED_YEAR_MONTH: return &duration;
		case GQL_TYPED_NODE: return &node;
		case GQL_TYPED_EDGE: return &edge;
		case GQL_TYPED_GRAPH: return &graph;
		case GQL_TYPED_TABLE: return &table;
		case GQL_TYPED_RECORD: return &record;
		case GQL_TYPED_LIST: return &list;
		case GQL_TYPED_PATH: return &path;
		case GQL_TYPED_NULL: return &immaterial;
		case GQL_TYPED_ANY: return &dynamic;
		default: elog(ERROR, "invalid GQL type family %u", family);
	}
	pg_unreachable();
}

/* §18.9 GR 1–2. GQL_BOUND_NONE is the compact representation
 * of the full STRING interval. Never use the SQL text size as its limit. */
// codeql[cpp/commented-out-code]
/*@ requires type == \null || \valid_read(type); // @{
    requires \valid(result); // @{
    requires type == \null || \separated(type, result); // @{
    assigns \result, *result; // @{
    ensures \result ==> type != \null && result->nullable == type->nullable; // @{
    ensures \result <==> type != \null && // @{
            ((type->family == GQL_TYPED_BOOL && type->bounds.kind == GQL_BOUND_NONE) || // @{
             (type->family == GQL_TYPED_STRING && (type->bounds.kind == GQL_BOUND_NONE || // @{
              (type->bounds.kind == GQL_BOUND_LENGTH && 0 <= type->bounds.lower <= type->bounds.upper && // @{
               1 <= type->bounds.upper <= 131072)))); // @{
    ensures \result ==> result->minimum == (type->family == GQL_TYPED_BOOL ? -1 : // @{
            type->bounds.kind == GQL_BOUND_NONE ? 0 : type->bounds.lower); // @{
    ensures \result ==> result->maximum == (type->family == GQL_TYPED_BOOL ? -1 : // @{
            type->bounds.kind == GQL_BOUND_NONE ? 131072 : type->bounds.upper); // @{
*/
bool
gql_simple_descriptor(const GqlValueType *type, GqlSimpleDescriptor *result)
{
	GqlTypeBounds b;
	const GqlTypeBase *base;

	if (!type || (type->family != GQL_TYPED_BOOL && type->family != GQL_TYPED_STRING))
		return false;
	base = gql_type_base(type->family);
	b = type->bounds;
	if (type->family == GQL_TYPED_BOOL && b.kind == GQL_BOUND_NONE)
	{
		*result = (GqlSimpleDescriptor) {base->name, base->preferred, -1, -1, type->nullable};
		return true;
	}
	if (type->family != GQL_TYPED_STRING)
		return false;
	if (b.kind == GQL_BOUND_NONE)
		b = (GqlTypeBounds) {GQL_BOUND_LENGTH, 0, GQL_MAX_STRING_CHARS};
	if (b.kind != GQL_BOUND_LENGTH || !valid_character_dimensions(b.lower, b.upper))
		return false;
	*result = (GqlSimpleDescriptor) {base->name, base->preferred, b.lower, b.upper, type->nullable};
	return true;
}

/* IW021. Keep numeric types together, local instants before zoned ones,
 * and day-time intervals before year-month intervals. */
// codeql[cpp/commented-out-code]
/*@ requires family == GQL_TYPED_NULL || // @{
             family == GQL_TYPED_BOOL || // @{
             family == GQL_TYPED_INT || // @{
             family == GQL_TYPED_DEC || // @{
             family == GQL_TYPED_FLOAT || // @{
             family == GQL_TYPED_STRING || // @{
             family == GQL_TYPED_BYTES || // @{
             family == GQL_TYPED_DATE || // @{
             family == GQL_TYPED_LOCAL_TIME || // @{
             family == GQL_TYPED_ZONED_TIME || // @{
             family == GQL_TYPED_LOCAL_DATETIME || // @{
             family == GQL_TYPED_ZONED_DATETIME || // @{
             family == GQL_TYPED_DAY_TIME || // @{
             family == GQL_TYPED_YEAR_MONTH || // @{
             family == GQL_TYPED_PATH || // @{
             family == GQL_TYPED_LIST || // @{
             family == GQL_TYPED_RECORD || // @{
             family == GQL_TYPED_NODE || // @{
             family == GQL_TYPED_EDGE || // @{
             family == GQL_TYPED_TABLE || // @{
             family == GQL_TYPED_GRAPH || // @{
             family == GQL_TYPED_ANY; // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= 20; // @{
    ensures \result == (family == GQL_TYPED_NULL ? 0 : family == GQL_TYPED_BOOL ? 1 : // @{
            (family == GQL_TYPED_INT || family == GQL_TYPED_DEC) ? 2 : // @{
            family == GQL_TYPED_FLOAT ? 3 : family == GQL_TYPED_STRING ? 4 : // @{
            family == GQL_TYPED_BYTES ? 5 : family == GQL_TYPED_DATE ? 6 : // @{
            family == GQL_TYPED_LOCAL_TIME ? 7 : family == GQL_TYPED_ZONED_TIME ? 8 : // @{
            family == GQL_TYPED_LOCAL_DATETIME ? 9 : family == GQL_TYPED_ZONED_DATETIME ? 10 : // @{
            family == GQL_TYPED_DAY_TIME ? 11 : family == GQL_TYPED_YEAR_MONTH ? 12 : // @{
            family == GQL_TYPED_PATH ? 13 : family == GQL_TYPED_LIST ? 14 : // @{
            family == GQL_TYPED_RECORD ? 15 : family == GQL_TYPED_NODE ? 16 : // @{
            family == GQL_TYPED_EDGE ? 17 : family == GQL_TYPED_TABLE ? 18 : // @{
            family == GQL_TYPED_GRAPH ? 19 : 20); // @{
*/
static int
family_order(uint32 family)
{
	switch (family)
	{
		case GQL_TYPED_NULL: return 0;
		case GQL_TYPED_BOOL: return 1;
		case GQL_TYPED_INT:
		case GQL_TYPED_DEC: return 2;
		case GQL_TYPED_FLOAT: return 3;
		case GQL_TYPED_STRING: return 4;
		case GQL_TYPED_BYTES: return 5;
		case GQL_TYPED_DATE: return 6;
		case GQL_TYPED_LOCAL_TIME: return 7;
		case GQL_TYPED_ZONED_TIME: return 8;
		case GQL_TYPED_LOCAL_DATETIME: return 9;
		case GQL_TYPED_ZONED_DATETIME: return 10;
		case GQL_TYPED_DAY_TIME: return 11;
		case GQL_TYPED_YEAR_MONTH: return 12;
		case GQL_TYPED_PATH: return 13;
		case GQL_TYPED_LIST: return 14;
		case GQL_TYPED_RECORD: return 15;
		case GQL_TYPED_NODE: return 16;
		case GQL_TYPED_EDGE: return 17;
		case GQL_TYPED_TABLE: return 18;
		case GQL_TYPED_GRAPH: return 19;
		case GQL_TYPED_ANY: return 20;
		default: elog(ERROR, "invalid GQL value type family %u", family);
	}
	pg_unreachable();
}

/* §§4.12.4 and 4.16.5.1. The declared name consists of keywords.
 * Precision and scale are separate attributes. In particular, the
 * name of a general decimal is known even before its scale is fixed. */
// codeql[cpp/commented-out-code]
/*@ requires type == \null || \valid_read(type); // @{
    assigns \nothing; // @{
*/
const char *
gql_numeric_name(const GqlValueType *type)
{
	GqlTypeBounds b;

	if (!type || !gql_is_numeric_family(type->family))
		return NULL;
	b = type->bounds;
	if (type->family == GQL_TYPED_FLOAT)
		return b.kind == GQL_BOUND_FLOAT32 ? "FLOAT32" : "FLOAT64";
	if (b.kind == GQL_BOUND_SIGNED)
		return psprintf("INT%d", b.upper);
	if (b.kind == GQL_BOUND_UNSIGNED)
		return b.upper == 63 ? "UINT" : psprintf("UINT%d", b.upper);
	/* The integer test mask alone is not a normalized integer type. */
	if (type->family == GQL_TYPED_INT)
		return NULL;
	return b.kind == GQL_BOUND_UNSIGNED_DECIMAL ? "UNSIGNED DECIMAL" : "DECIMAL";
}

/* Render the parameterized normal form for concrete descriptors.
 * Comparisons need not allocate strings on every sort step. */
// codeql[cpp/commented-out-code]
/*@ requires type != \null && type->bounds.kind == GQL_BOUND_SIGNED ==> type->bounds.upper >= 1; // @{
    requires type == \null || \valid_read(type); // @{
    requires \valid(result); // @{
    requires type == \null || \separated(type, result); // @{
    assigns \result, *result; // @{
    ensures \result ==> type != \null && result->nullable == type->nullable; // @{
    ensures \result ==> type->family == GQL_TYPED_INT || type->family == GQL_TYPED_DEC || // @{
                          type->family == GQL_TYPED_FLOAT; // @{
    ensures \result ==> 0 <= result->scale <= result->precision && 1 <= result->precision && // @{
                         result->scale == type->scale; // @{
    ensures \result ==> result->radix == ((type->family == GQL_TYPED_FLOAT || // @{
                         type->bounds.kind == GQL_BOUND_SIGNED || type->bounds.kind == GQL_BOUND_UNSIGNED) ? 2 : 10); // @{
    ensures type != \null && type->family == GQL_TYPED_FLOAT ==> // @{
            (\result <==> 0 <= type->scale <= (type->bounds.kind == GQL_BOUND_FLOAT32 ? 23 : 52)); // @{
    ensures \result && type->family == GQL_TYPED_FLOAT ==> // @{
            result->precision == (type->bounds.kind == GQL_BOUND_FLOAT32 ? 23 : 52); // @{
    ensures \result && type->family != GQL_TYPED_FLOAT && type->bounds.kind == GQL_BOUND_SIGNED ==> // @{
            result->precision == type->bounds.upper - 1; // @{
    ensures \result && type->family != GQL_TYPED_FLOAT && type->bounds.kind == GQL_BOUND_NONE ==> // @{
            result->precision == 131072 + type->scale; // @{
    ensures \result && type->family != GQL_TYPED_FLOAT && // @{
            type->bounds.kind != GQL_BOUND_NONE && type->bounds.kind != GQL_BOUND_SIGNED ==> // @{
            result->precision == type->bounds.upper; // @{
*/
bool
gql_numeric_descriptor(const GqlValueType *type, GqlNumericDescriptor *result)
{
	GqlTypeBounds b;
	bool		approximate;
	bool		binary;
	int64		precision;
	const char *name;

	if (!type || !gql_is_numeric_family(type->family))
		return false;
	b = type->bounds;
	approximate = type->family == GQL_TYPED_FLOAT;
	binary = b.kind == GQL_BOUND_SIGNED || b.kind == GQL_BOUND_UNSIGNED;
	precision = numeric_precision(type);
	if (precision < 1 || type->scale < 0 || type->scale > precision)
		return false;
	name = gql_numeric_name(type);
	if (!name)
		return false;
	if (!approximate && !binary)
		name = psprintf("%s(" INT64_FORMAT "," INT64_FORMAT ")", name, precision, type->scale);
	else if (!approximate && b.kind == GQL_BOUND_UNSIGNED && b.upper == 63)
		/* UINT(10)..UINT(18) use a legacy 63-bit unsigned domain. */
		name = "UINT(18)";
	*result = (GqlNumericDescriptor) {
		.base = gql_type_base(type->family)->name,
		.preferred = name,
		.radix = binary || approximate ? 2 : 10,
		.precision = precision,
		.scale = type->scale,
		.nullable = type->nullable
	};
	return true;
}

#endif
