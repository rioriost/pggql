/* SPDX-License-Identifier: MIT */

/* ISO/IEC 39075 §§18.9, 22.18-20. Shared value type algebra. */
#include "postgres.h"

#include "catalog/pg_type_d.h"
#include "miscadmin.h"
#include "nodes/bitmapset.h"

#include "query.h"

static int	type_key(const GqlValueType *a, const GqlValueType *b, bool precedence);

static int
compare_int(int64 a, int64 b)
{
	return a < b ? -1 : a > b ? 1 : 0;
}

GqlValueType *
gql_value_type(uint32 family, bool nullable)
{
	GqlValueType *type = palloc0_object(GqlValueType);

	type->family = family;
	type->nullable = nullable;
	type->open = family == GQL_TYPED_ANY || family == GQL_TYPED_LIST ||
		family == GQL_TYPED_RECORD || family == GQL_TYPED_NODE ||
		family == GQL_TYPED_EDGE || family == GQL_TYPED_GRAPH || family == GQL_TYPED_TABLE;
	type->max_items = -1;
	type->scale = -1;
	return type;
}

GqlValueType *
gql_type_variant(GqlValueType *type, bool nullable)
{
	GqlValueType *copy;
	ListCell   *lc;

	if (type->nullable == nullable)
		return type;
	copy = palloc_object(GqlValueType);
	*copy = *type;
	copy->nullable = nullable;
	if (type->family == GQL_TYPED_ANY && !type->open)
	{
		copy->members = NIL;
		foreach(lc, type->members)
			copy->members = lappend(copy->members, gql_type_variant(lfirst(lc), nullable));
	}
	return copy;
}

GqlValueType *
gql_numeric_type(Oid carrier, GqlTypeBounds bounds, int scale, bool nullable)
{
	GqlValueType *type = gql_value_type(carrier == FLOAT8OID ? GQL_TYPED_FLOAT : GQL_TYPED_DEC, nullable);

	if (bounds.kind == GQL_BOUND_NONE && (carrier == INT4OID || carrier == INT8OID))
		bounds = (GqlTypeBounds) {GQL_BOUND_SIGNED, 0, carrier == INT4OID ? 32 : 64};
	type->bounds = bounds;
	type->scale = bounds.kind == GQL_BOUND_NONE ? scale : bounds.lower;
	return type;
}

GqlValueType *
gql_list_type(GqlValueType *element, int64 maximum, bool group, bool nullable)
{
	GqlValueType *type = gql_value_type(GQL_TYPED_LIST, nullable);

	type->element = element;
	type->open = element == NULL;
	type->group = group;
	type->max_items = maximum;
	return type;
}

GqlTypeField *
gql_type_field(const char *name, GqlValueType *type)
{
	GqlTypeField *field = palloc_object(GqlTypeField);

	field->name = name;
	field->type = type;
	return field;
}

static int
field_order(const ListCell *a, const ListCell *b)
{
	const GqlTypeField *l = lfirst(a);
	const GqlTypeField *r = lfirst(b);

	return strcmp(l->name, r->name);
}

GqlValueType *
gql_record_type(List *fields, bool nullable)
{
	GqlValueType *type = gql_value_type(GQL_TYPED_RECORD, nullable);

	type->open = false;
	type->fields = list_copy(fields);
	list_sort(type->fields, field_order);
	for (int i = 1; i < list_length(type->fields); i++)
		if (!field_order(list_nth_cell(type->fields, i - 1), list_nth_cell(type->fields, i)))
			ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
							errmsg("duplicate GQL record field type")));
	return type;
}

static int
label_order(const ListCell *a, const ListCell *b)
{
	return strcmp(lfirst(a), lfirst(b));
}

GqlValueType *
gql_reference_type(uint32 family, List *labels, GqlValueType *record,
				   GqlValueType *source, GqlValueType *target, bool directed)
{
	GqlValueType *type = gql_value_type(family, false);

	type->open = false;
	type->labels = list_copy(labels);
	list_sort(type->labels, label_order);
	for (int i = 1; i < list_length(type->labels); i++)
		if (!label_order(list_nth_cell(type->labels, i - 1), list_nth_cell(type->labels, i)))
			ereport(ERROR, (errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
							errmsg("duplicate GQL reference type label")));
	type->element = record;
	type->directed = directed;
	if (!directed && source && target && gql_type_precedence(source, target) > 0)
	{
		type->source = target;
		type->target = source;
	}
	else
	{
		type->source = source;
		type->target = target;
	}
	return type;
}

GqlValueType *
gql_graph_type(List *elements)
{
	GqlValueType *type = gql_value_type(GQL_TYPED_GRAPH, false);

	type->open = false;
	type->members = gql_order_types(elements);
	return type;
}

/* IW021. Keep numeric types together, local instants before zoned ones,
 * and day-time intervals before year-month intervals. */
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

static bool
is_numeric(uint32 family)
{
	return family == GQL_TYPED_DEC || family == GQL_TYPED_INT || family == GQL_TYPED_FLOAT;
}

/* Only the ordering of radix^precision matters. For all supported
 * binary precisions (0..256), 3322*d vs 1000*b has exactly the sign
 * of 10^d vs 2^b. At d >= 78 both exceed the binary maximum. See
 * mixed_precision in PggqlFormal.lean. Promote before multiplying,
 * including descriptor bounds retained by the flagger. */
static int64
precision_units(const GqlValueType *type)
{
	GqlTypeBounds b = type->bounds;

	switch (b.kind)
	{
		case GQL_BOUND_DECIMAL:
		case GQL_BOUND_UNSIGNED_DECIMAL:
			return INT64CONST(3322) * b.upper;
		case GQL_BOUND_SIGNED:
			Assert(b.upper >= 1 && b.upper <= 256);
			return INT64CONST(1000) * (b.upper - 1);
		case GQL_BOUND_UNSIGNED:
			Assert(b.upper >= 1 && b.upper <= 256);
			return INT64CONST(1000) * b.upper;
		case GQL_BOUND_FLOAT32:
			return 24000;
		default:
			return type->family == GQL_TYPED_FLOAT ? 53000 : PG_INT64_MAX;
	}
}

static int
compare_labels(const List *a, const List *b, bool precedence)
{
	int			i = 0;
	int			j = 0;
	int			first = 0;
	int			common = 0;

	while (i < list_length(a) && j < list_length(b))
	{
		int			diff = strcmp(list_nth(a, i), list_nth(b, j));

		if (!first)
			first = diff;
		if (diff == 0)
			common++;
		if (diff <= 0)
			i++;
		if (diff >= 0)
			j++;
	}
	if (precedence && common != Min(list_length(a), list_length(b)))
		return 0;
	if (list_length(a) != list_length(b))
		return list_length(b) - list_length(a);
	return first;
}

/* SR 5 r-t. Only comparable component pairs contribute. An unordered
 * pair must not spuriously determine BEFORE or AFTER. */
static int
union_direction(const GqlValueType *a, const GqlValueType *b)
{
	bool		ua = a->family == GQL_TYPED_ANY;
	bool		ub = b->family == GQL_TYPED_ANY;
	int			result = 0;

	for (int i = 0; i < (ua ? list_length(a->members) : 1); i++)
	{
		const GqlValueType *l = ua ? list_nth(a->members, i) : a;

		for (int j = 0; j < (ub ? list_length(b->members) : 1); j++)
		{
			const GqlValueType *r = ub ? list_nth(b->members, j) : b;
			int			diff;

			if (l->family != r->family && !(is_numeric(l->family) && is_numeric(r->family)))
				continue;
			diff = gql_type_precedence(l, r);
			if (!diff)
				continue;
			if (result && (result < 0) != (diff < 0))
				return 0;
			result = diff;
		}
	}
	return result;
}

static int
type_key(const GqlValueType *a, const GqlValueType *b, bool precedence)
{
	ListCell   *lc;
	ListCell   *rc;
	int			diff;
	uint32		f;

	if (a == b)
		return 0;
	if (!a || !b)
		return a ? -1 : 1;
	check_stack_depth();
	f = a->family;
	if (precedence && f != GQL_TYPED_NULL && b->family != GQL_TYPED_NULL &&
		((f == GQL_TYPED_ANY && !a->open) || (b->family == GQL_TYPED_ANY && !b->open)))
	{
		diff = union_direction(a, b);
		if (diff)
			return diff;
		/* No dominant direction. Anchor the tie at the earliest member
		 * instead of placing every closed union after all static types.
		 * For example INT|STRING < BIGINT < BYTES has no reverse edge. */
		if (!a->open && !b->open)
		{
			const GqlValueType *l = f == GQL_TYPED_ANY ? linitial(a->members) : a;
			const GqlValueType *r = b->family == GQL_TYPED_ANY ? linitial(b->members) : b;

			diff = type_key(l, r, true);
			if (diff)
				return diff;
		}
	}
	diff = family_order(f) - family_order(b->family);
	if (diff)
		return diff;
	if (f == GQL_TYPED_NULL)
		return (int) b->nullable - (int) a->nullable;
	if (a->open != b->open)
		return a->open ? 1 : -1;
	if (is_numeric(f))
	{
		diff = compare_int(precision_units(a), precision_units(b));
		if (diff)
			return diff;
		diff = compare_int(a->scale, b->scale);
		if (diff)
			return diff;
	}
	if (f == GQL_TYPED_STRING || f == GQL_TYPED_BYTES)
	{
		int64		x = a->bounds.kind ? a->bounds.upper : PG_INT64_MAX;
		int64		y = b->bounds.kind ? b->bounds.upper : PG_INT64_MAX;

		if (f == GQL_TYPED_BYTES)
		{
			x -= a->bounds.lower;
			y -= b->bounds.lower;
		}
		if (x != y)
			return compare_int(x, y);
	}
	if (f == GQL_TYPED_LIST)
	{
		if (a->group != b->group)
			return a->group ? -1 : 1;
		if (a->max_items != b->max_items)
			return a->max_items < 0 ? 1 : b->max_items < 0 ? -1 :
				compare_int(a->max_items, b->max_items);
	}
	if (f == GQL_TYPED_NODE || f == GQL_TYPED_EDGE)
	{
		diff = compare_labels(a->labels, b->labels, precedence);
		if (diff)
			return diff;
		if (a->directed != b->directed)
			return a->directed ? -1 : 1;
	}
	if (list_length(a->fields) != list_length(b->fields))
		return list_length(a->fields) - list_length(b->fields);
	forboth(lc, a->fields, rc, b->fields)
	{
		const GqlTypeField *l = lfirst(lc);
		const GqlTypeField *r = lfirst(rc);

		diff = strcmp(l->name, r->name);
		if (!diff)
			diff = type_key(l->type, r->type, precedence);
		if (diff)
			return diff;
	}
	diff = type_key(a->element, b->element, precedence);
	if (!diff)
		diff = type_key(a->source, b->source, precedence);
	if (!diff)
		diff = type_key(a->target, b->target, precedence);
	if (diff)
		return diff;
	if (f == GQL_TYPED_NODE || f == GQL_TYPED_EDGE)
	{
		if (a->type_name || b->type_name)
		{
			diff = strcmp(a->type_name ? a->type_name : "", b->type_name ? b->type_name : "");
			if (diff)
				return diff;
		}
		diff = compare_labels(a->labels, b->labels, false);
		if (diff)
			return diff;
	}
	/* A proper graph-element subset always has fewer members. */
	if (list_length(a->members) != list_length(b->members))
		return list_length(a->members) - list_length(b->members);
	forboth(lc, a->members, rc, b->members)
	{
		diff = type_key(lfirst(lc), lfirst(rc), precedence);
		if (diff)
			return diff;
	}
	if (a->bounds.kind != b->bounds.kind)
		return (int) a->bounds.kind - (int) b->bounds.kind;
	if (a->bounds.lower != b->bounds.lower)
		return compare_int(a->bounds.lower, b->bounds.lower);
	if (a->bounds.upper != b->bounds.upper)
		return compare_int(a->bounds.upper, b->bounds.upper);
	if (f != b->family)
		return compare_int(f, b->family);
	return (int) a->nullable - (int) b->nullable;
}

int
gql_type_precedence(const GqlValueType *a, const GqlValueType *b)
{
	return type_key(a, b, true);
}

static int
canonical_order(const ListCell *a, const ListCell *b)
{
	return type_key(lfirst(a), lfirst(b), false);
}

static bool
needs_pair_order(const GqlValueType *type)
{
	ListCell   *lc;

	if (!type)
		return false;
	check_stack_depth();
	if (!type->open && (type->family == GQL_TYPED_NODE || type->family == GQL_TYPED_EDGE ||
						type->family == GQL_TYPED_ANY))
		return true;
	foreach(lc, type->fields)
		if (needs_pair_order(((GqlTypeField *) lfirst(lc))->type))
			return true;
	foreach(lc, type->members)
		if (needs_pair_order(lfirst(lc)))
			return true;
	return needs_pair_order(type->element);
}

/* Two distinct types of equal rank witness a cycle. If A precedes B,
 * B has A as a predecessor, so at least one predecessor C of A cannot
 * precede B. Thus A < B < C < A. Report canonical positions, independent
 * of input order. SR 5(u) rules out breaking a tie only in the larger set.
 * The standard does not specify a diagnostic for inconsistent orders. */
static void
precedence_cycle(List *types, int a, int b)
{
	if (gql_type_precedence(list_nth(types, a), list_nth(types, b)) > 0)
	{
		int			tmp = a;

		a = b;
		b = tmp;
	}
	for (int c = 0; c < list_length(types); c++)
	{
		CHECK_FOR_INTERRUPTS();
		if (gql_type_precedence(list_nth(types, b), list_nth(types, c)) < 0 &&
			gql_type_precedence(list_nth(types, c), list_nth(types, a)) < 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GQL type constraints have no consistent pairwise precedence order"),
					 errdetail("Precedence cycle in canonical type order: %d < %d < %d < %d.",
							   a + 1, b + 1, c + 1, a + 1)));
	}
	elog(ERROR, "inconsistent GQL type comparator");
}

/*
 * Deduplicate by structural identity. Never pass potentially non-transitive
 * dominance between union components or references to qsort. A finite,
 * consistent set has a unique rank for each member in the pairwise order.
 */
List *
gql_order_types(List *types)
{
	List	   *result = list_copy(types);
	int			n = 0;
	bool		pairs = false;
	ListCell   *lc;

	list_sort(result, canonical_order);
	foreach(lc, result)
	{
		if (n && !canonical_order(list_nth_cell(result, n - 1), lc))
			continue;
		pairs |= needs_pair_order(lfirst(lc));
		lfirst(list_nth_cell(result, n)) = lfirst(lc);
		n++;
	}
	result = list_truncate(result, n);
	if (pairs && n > 1)
	{
		int		   *rank = palloc0_array(int, n);
		List	   *ordered = NIL;

		for (int i = 0; i < n; i++)
		{
			CHECK_FOR_INTERRUPTS();
			for (int j = 0; j < i; j++)
			{
				if (gql_type_precedence(list_nth(result, i), list_nth(result, j)) < 0)
					rank[j]++;
				else
					rank[i]++;
			}
			ordered = lappend(ordered, NULL);
		}
		for (int i = 0; i < n; i++)
		{
			if (list_nth(ordered, rank[i]))
			{
				int			j = 0;

				while (rank[j] != rank[i])
					j++;
				precedence_cycle(result, j, i);
			}
			lfirst(list_nth_cell(ordered, rank[i])) = list_nth(result, i);
		}
		pfree(rank);
		list_free(result);
		result = ordered;
	}
	return result;
}

/* §18.9 SR 89. Flatten only union nodes, never their records or elements.
 * Membership in INT | FLOAT does not promote INT to FLOAT. */
GqlValueType *
gql_union_type(List *types)
{
	List	   *flat = NIL;
	List	   *material = NIL;
	ListCell   *lc;
	bool		nullable = false;
	bool		any = false;
	bool		regular = false;
	uint32		open = 0;
	uint32		unbounded = 0;
	GqlValueType *result;

	foreach(lc, types)
	{
		GqlValueType *t = lfirst(lc);

		nullable |= t->nullable;
		if (t->family == GQL_TYPED_ANY)
		{
			any |= t->open;
			flat = list_concat(flat, t->members);
		}
		else if (t->family != GQL_TYPED_NULL)
			flat = lappend(flat, t);
	}
	if (any || !flat)
		return gql_value_type(any ? GQL_TYPED_ANY : GQL_TYPED_NULL, nullable);
	foreach(lc, flat)
	{
		const GqlValueType *t = lfirst(lc);

		if (t->open && t->max_items < 0)
			open |= t->family;
		if (t->bounds.kind == GQL_BOUND_NONE &&
			(t->family == GQL_TYPED_STRING || t->family == GQL_TYPED_BYTES ||
			 t->family == GQL_TYPED_FLOAT || (t->family == GQL_TYPED_DEC && t->scale < 0)))
			unbounded |= t->family;
		if (t->family == GQL_TYPED_LIST && !t->group)
			regular = true;
	}
	foreach(lc, flat)
	{
		GqlValueType *t = lfirst(lc);

		if ((t->family & open) && (!t->open || t->max_items >= 0))
			continue;
		if ((t->family & unbounded) && t->bounds.kind != GQL_BOUND_NONE)
			continue;
		if (t->group && regular)
			t = gql_list_type(t->element, t->max_items, false, nullable);
		material = lappend(material, gql_type_variant(t, nullable));
	}
	material = gql_order_types(material);
	if (list_length(material) == 1)
		return linitial(material);
	result = gql_value_type(GQL_TYPED_ANY, nullable);
	result->open = false;
	result->members = material;
	return result;
}

GqlValueType *
gql_type_component(GqlValueType *type, uint32 family)
{
	ListCell   *lc;

	if (!type)
		return NULL;
	if (type->family == family)
		return type;
	if (type->family == GQL_TYPED_ANY)
	{
		foreach(lc, type->members)
		{
			GqlValueType *component = lfirst(lc);

			if (component->family == family)
				return component;
		}
	}
	return NULL;
}

/* SR 4 d-f share the same family decision on fast scalar and recursive
 * paths. Invalid combinations have no static result. */
static uint32
common_family(uint32 a, uint32 b)
{
	uint32		mask = a | b;

	if (is_numeric(a) && is_numeric(b))
		return mask & GQL_TYPED_FLOAT ? GQL_TYPED_FLOAT : GQL_TYPED_DEC;
	if (a == b)
		return a;
	if (mask == (GQL_TYPED_LOCAL_TIME | GQL_TYPED_ZONED_TIME))
		return GQL_TYPED_ZONED_TIME;
	if (mask == (GQL_TYPED_LOCAL_DATETIME | GQL_TYPED_ZONED_DATETIME))
		return GQL_TYPED_ZONED_DATETIME;
	return 0;
}

uint32
gql_carrier_family(Oid oid)
{
	switch (oid)
	{
		case INT4OID:
		case INT8OID:
		case NUMERICOID: return GQL_TYPED_DEC;
		case FLOAT8OID: return GQL_TYPED_FLOAT;
		case TEXTOID: return GQL_TYPED_STRING;
		case BYTEAOID: return GQL_TYPED_BYTES;
		case BOOLOID: return GQL_TYPED_BOOL;
		case DATEOID: return GQL_TYPED_DATE;
		case TIMEOID: return GQL_TYPED_LOCAL_TIME;
		case TIMETZOID: return GQL_TYPED_ZONED_TIME;
		case TIMESTAMPOID: return GQL_TYPED_LOCAL_DATETIME;
		case TIMESTAMPTZOID: return GQL_TYPED_ZONED_DATETIME;
		default: return 0;	/* Includes ambiguous interval and JSONB. */
	}
}

Oid
gql_combined_carrier(Oid left, Oid right)
{
	if (!OidIsValid(left))
		return right;
	if (!OidIsValid(right) || left == right)
		return left;
	switch (common_family(gql_carrier_family(left), gql_carrier_family(right)))
	{
		case GQL_TYPED_FLOAT: return FLOAT8OID;
		case GQL_TYPED_DEC: return NUMERICOID;
		case GQL_TYPED_ZONED_TIME: return TIMETZOID;
		case GQL_TYPED_ZONED_DATETIME: return TIMESTAMPTZOID;
		default: return JSONBOID;
	}
}

/* Keep the narrowest length interval containing all the input intervals.
 * A member with no length constraint makes the result unbounded. */
static GqlValueType *
combine_lengths(const List *types, uint32 family, bool nullable)
{
	ListCell   *lc;
	GqlValueType *result = gql_value_type(family, nullable);
	GqlTypeBounds bounds = {GQL_BOUND_LENGTH, PG_INT32_MAX, 0};

	foreach(lc, types)
	{
		const GqlValueType *t = lfirst(lc);

		if (t->bounds.kind != GQL_BOUND_LENGTH)
			return result;
		bounds.lower = Min(bounds.lower, t->bounds.lower);
		bounds.upper = Max(bounds.upper, t->bounds.upper);
	}
	result->bounds = bounds;
	return result;
}

/* A list can be a group only when every member is a group. */
static GqlValueType *
combine_lists(const List *types, bool nullable)
{
	ListCell   *lc;
	List	   *elements = NIL;
	bool		group = true;
	bool		unbounded = false;
	int64		maximum = 0;
	GqlValueType *element;

	foreach(lc, types)
	{
		GqlValueType *t = lfirst(lc);

		group &= t->group;
		unbounded |= t->max_items < 0;
		maximum = Max(maximum, t->max_items);
		elements = lappend(elements, t->element ? t->element : gql_value_type(GQL_TYPED_ANY, true));
	}
	element = gql_combine_types(elements, GQL_COMBINE_STATIC);
	if (!element)
		return NULL;
	return gql_list_type(element, unbounded ? -1 : maximum, group, nullable);
}

/* Closed records use canonical field order. Check arity before indexing
 * the other records, then combine each complete column recursively. */
static GqlValueType *
combine_records(const List *types, bool nullable)
{
	const GqlValueType *first = linitial(types);
	ListCell   *lc;
	List	   *fields = NIL;

	foreach(lc, types)
	{
		const GqlValueType *t = lfirst(lc);

		if (t->open || list_length(first->fields) != list_length(t->fields))
			return NULL;
	}
	for (int i = 0; i < list_length(first->fields); i++)
	{
		const GqlTypeField *field = list_nth(first->fields, i);
		List	   *column = NIL;
		GqlValueType *combined;

		foreach(lc, types)
		{
			const GqlValueType *t = lfirst(lc);
			const GqlTypeField *other = list_nth(t->fields, i);

			if (strcmp(field->name, other->name))
				return NULL;
			column = lappend(column, other->type);
		}
		combined = gql_combine_types(column, GQL_COMBINE_STATIC);
		if (!combined)
			return NULL;
		fields = lappend(fields, gql_type_field(field->name, combined));
	}
	return gql_record_type(fields, nullable);
}

/*
 * Combine one nonempty static partition after removing empty and null types.
 * Determine the common family, nullability and decimal scale in a single pass.
 * Reference constraints are compared independently of outer nullability.
 * For lists and records the children must also admit a static combination.
 * NULL signals incompatibility to the caller, which decides whether it may
 * form a union. The GQL null and empty types have their own descriptors.
 */
static GqlValueType *
combine_static(List *types)
{
	GqlValueType *first = linitial(types);
	uint32		family = first->family;
	bool		nullable = false;
	bool		same = true;
	int			scale = 0;
	ListCell   *lc;

	check_stack_depth();
	foreach(lc, types)
	{
		GqlValueType *t = lfirst(lc);

		nullable |= t->nullable;
		family = common_family(family, t->family);
		if (!family || t->family == GQL_TYPED_ANY)
			return NULL;
		if (t->scale < 0)
			scale = -1;
		else if (scale >= 0)
			scale = Max(scale, t->scale);
		if (family & (GQL_TYPED_NODE | GQL_TYPED_EDGE | GQL_TYPED_GRAPH | GQL_TYPED_TABLE))
		{
			GqlValueType material = *t;

			material.nullable = first->nullable;
			same &= type_key(first, &material, false) == 0;
		}
	}
	switch (family)
	{
		case GQL_TYPED_STRING:
		case GQL_TYPED_BYTES:
			return combine_lengths(types, family, nullable);
		case GQL_TYPED_DEC:
			return gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, scale, nullable);
		case GQL_TYPED_LIST:
			return combine_lists(types, nullable);
		case GQL_TYPED_RECORD:
			return combine_records(types, nullable);
		case GQL_TYPED_NODE:
		case GQL_TYPED_EDGE:
		case GQL_TYPED_GRAPH:
		case GQL_TYPED_TABLE:
			/* IW019: retain equal constraints, otherwise the open reference
			 * of this primary base type is a supported common supertype. */
			if (same)
				return gql_type_variant(first, nullable);
			break;
		default:
			break;
	}
	return gql_value_type(family, nullable);
}

/*
 * §22.18. Partition static types before flattening dynamic alternatives.
 * The empty type is neutral and the null type contributes only nullability.
 * Combine all members of a part at once: a previous widening must not hide
 * a field-set mismatch or make the result depend on branch order.
 */
GqlValueType *
gql_combine_types(List *types, GqlCombinationMode mode)
{
	List	   *statics = NIL;
	List	   *results = NIL;
	bool		nullable = false;
	ListCell   *lc;
	GqlValueType *result;

	check_stack_depth();
	foreach(lc, types)
	{
		GqlValueType *t = lfirst(lc);

		nullable |= t->nullable;
		if (t->family == GQL_TYPED_ANY)
		{
			if (mode == GQL_COMBINE_STATIC)
				return NULL;
			results = lappend(results, t);
		}
		else if (t->family != GQL_TYPED_NULL)
			statics = lappend(statics, t);
	}
	if (!statics && !results)
		return gql_value_type(GQL_TYPED_NULL, nullable);
	if (statics)
	{
		result = combine_static(statics);
		if (result)
			results = lappend(results, result);
		else if (mode == GQL_COMBINE_STATIC)
			return NULL;
		else
		{
			List	   *parts = NIL;
			ListCell   *part;

			statics = gql_order_types(statics);
			foreach(lc, statics)
			{
				GqlValueType *t = lfirst(lc);

				foreach(part, parts)
				{
					List	   *group = lfirst(part);
					GqlValueType *head = linitial(group);

					if (!common_family(head->family, t->family))
						continue;
					if (t->family == GQL_TYPED_LIST || t->family == GQL_TYPED_RECORD)
					{
						/* A NULL field in the first member can match two
						 * mutually incompatible types. Check the whole part. */
						GqlValueType *merged = combine_static(list_make2(head, t));

						if (!merged)
							continue;
						linitial(group) = merged;
					}
					else
						lfirst(part) = lappend(group, t);
					break;
				}
				if (part == NULL)
					parts = lappend(parts, list_make1(t));
			}
			foreach(part, parts)
			{
				List	   *group = lfirst(part);

				result = combine_static(group);
				if (!result && list_length(group) != 1)
					return NULL;
				results = lappend(results, result ? result : linitial(group));
			}
		}
	}
	if (list_length(results) == 1)
		result = linitial(results);
	else if (mode == GQL_COMBINE_OPEN && list_length(gql_order_types(results)) > 1)
		result = gql_value_type(GQL_TYPED_ANY, nullable);
	else
		result = gql_union_type(results);
	return gql_type_variant(result, nullable);
}
