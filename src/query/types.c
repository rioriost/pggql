/* SPDX-License-Identifier: MIT */

/* ISO/IEC 39075 §§18.9, 22.18-20. Shared value type algebra. */
#include "postgres.h"

#include "catalog/pg_type_d.h"
#include "miscadmin.h"
#include "nodes/bitmapset.h"

#include "query.h"
#include "character_domain.h"
#include "descriptor_rank.h"
#include "pair_ranks.h"
#include "rank_placement.h"
#include "descriptor_constructors.h"
#include "descriptor_inspection.h"
#include "descriptor_members.h"
#include "variant_members.h"
#include "type_decision.h"
#include "descriptor_fields.h"
#include "descriptor_labels.h"
#include "record_constructor.h"
#include "reference_constructor.h"
#include "descriptor_defaults.h"
#include "working_records.h"

static int	type_key(const GqlValueType *a, const GqlValueType *b, bool precedence);

#include "descriptor_children.h"
#include "static_type_summary.h"

#include "descriptor_variant.h"

/* SR 5 d and s-t. A normalized union has static members whose outer
 * nullability follows the union. Compare material variants first. Never
 * strip a record field or list element's own nullability. */
static int
material_order(const GqlValueType *a, const GqlValueType *b)
{
	GqlValueType left;
	GqlValueType right;

	if (a->nullable == b->nullable)
		return type_key(a, b, true);
	left = *a;
	right = *b;
	left.nullable = right.nullable = false;
	return type_key(&left, &right, true);
}

#include "union_votes.h"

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

			if (!(gql_is_numeric_family(l->family) && gql_is_numeric_family(r->family)) &&
				gql_type_base(l->family) != gql_type_base(r->family))
				continue;
			diff = material_order(l, r);
			if (!gql_union_vote(&result, diff))
				return 0;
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
		(f == GQL_TYPED_ANY || b->family == GQL_TYPED_ANY) &&
		!(f == GQL_TYPED_ANY && a->open) && !(b->family == GQL_TYPED_ANY && b->open))
	{
		diff = union_direction(a, b);
		if (!diff)
			diff = material_order(union_anchor(a), union_anchor(b));
		if (diff)
			return diff;
	}
	diff = family_order(f) - family_order(b->family);
	if (diff)
		return diff;
	if (f == GQL_TYPED_NULL)
		return (int) b->nullable - (int) a->nullable;
	if (a->open != b->open)
		return a->open ? 1 : -1;
	if (gql_is_numeric_family(f))
	{
		bool		final;

		diff = numeric_precedence_step(a, b, precision_units(a), precision_units(b), &final);
		if (final)
			return diff;
	}
	if (f == GQL_TYPED_STRING)
	{
		GqlSimpleDescriptor x;
		GqlSimpleDescriptor y;

		if (!gql_simple_descriptor(a, &x) || !gql_simple_descriptor(b, &y))
			elog(ERROR, "invalid GQL character type");
		return character_order(&x, &y);
	}
	if (f == GQL_TYPED_BYTES)
	{
		int64		x = a->bounds.kind ? a->bounds.upper : PG_INT64_MAX;
		int64		y = b->bounds.kind ? b->bounds.upper : PG_INT64_MAX;

		x -= a->bounds.lower;
		y -= b->bounds.lower;
		if (x != y)
			return compare_int(x, y);
	}
	if (f == GQL_TYPED_LIST)
	{
		if (a->group != b->group)
			return a->group ? -1 : 1;
		diff = gql_list_bound_order(a->max_items, b->max_items);
		if (diff)
			return diff;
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

		diff = compare_descriptor_field(l, r, precedence);
		if (diff)
			return diff;
	}
	diff = compare_descriptor_children(a, b, precedence);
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
		if (precedence && f == GQL_TYPED_ANY)
			diff = material_order(lfirst(lc), lfirst(rc));
		else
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

#include "rank_compaction.h"

/* Two distinct types of equal rank witness a cycle. If A precedes B,
 * B has A as a predecessor, so at least one predecessor C of A cannot
 * precede B. Thus A < B < C < A. Report canonical positions, independent
 * of input order. SR 5(u) rules out breaking a tie only in the larger set.
 * The standard does not specify a diagnostic for inconsistent orders. */
static void
precedence_cycle(List *types, int a, int b)
{
	int			c;

	if (gql_rank_precedes(types, b, a))
	{
		int			tmp = a;

		a = b;
		b = tmp;
	}
	c = gql_rank_cycle_member(types, list_length(types), a, b);
	if (c >= 0)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL type constraints have no consistent pairwise precedence order"),
				 errdetail("Precedence cycle in canonical type order: %d < %d < %d < %d.",
						   a + 1, b + 1, c + 1, a + 1)));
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
	int			n = list_length(result);
	bool		pairs = false;

	list_sort(result, canonical_order);
	if (n > 0)
		n = gql_compact_rank_candidates(list_nth_cell(result, 0), n, &pairs);
	result = list_truncate(result, n);
	if (pairs && n > 1)
	{
		int		   *rank = palloc_array(int, n);
		List	   *ordered = NIL;
		int			collision;

		gql_build_pair_ranks(result, rank, n, &ordered);

		/* PostgreSQL stores the ListCell array contiguously. */
		collision = gql_place_ranked_types(result, rank, list_nth_cell(ordered, 0), n);
		if (collision < n)
			precedence_cycle(result, gql_first_rank_member(rank, collision), collision);
		pfree(rank);
		list_free(result);
		result = ordered;
	}
	return result;
}

/* §§20.7 SR 5 and 20.21 SR 1. Read the original alternatives
 * before equal members lose their provenance. A deferred union has
 * already accounted for its fixed arms. Its DECIMAL membership type
 * is not itself a declaration at the maximum storage scale. */
static int64
union_scale_limit(List *types)
{
	int64		limit = 0;
	ListCell   *lc;

	foreach(lc, types)
	{
		const GqlValueType *type = lfirst(lc);
		ListCell   *cell;

		if (type->deferred_exact_scale)
		{
			if (!type->deferred_scale_limit)
				return 0;
			limit = Max(limit, type->deferred_scale_limit);
		}
		else if (type->family == GQL_TYPED_DEC)
		{
			if (type->scale < 0 || type->scale == GQL_UNKNOWN_EXACT_SCALE)
				return 0;
			limit = Max(limit, type->scale);
		}
		else if (type->family == GQL_TYPED_ANY)
		{
			foreach(cell, type->members)
			{
				const GqlValueType *member = lfirst(cell);

				if (member->family != GQL_TYPED_DEC)
					continue;
				if (member->scale < 0 || member->scale == GQL_UNKNOWN_EXACT_SCALE)
					return 0;
				limit = Max(limit, member->scale);
			}
		}
	}
	return limit;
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
	bool		deferred_exact_scale = false;
	uint32		open = 0;
	uint32		unbounded = 0;
	GqlValueType *result;

	foreach(lc, types)
	{
		GqlValueType *t = lfirst(lc);

		nullable |= t->nullable;
		if (t->family == GQL_TYPED_ANY)
		{
			deferred_exact_scale |= t->deferred_exact_scale;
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
		if (full_character_domain(t))
			unbounded |= GQL_TYPED_STRING;
		if (t->bounds.kind == GQL_BOUND_NONE &&
			(t->family == GQL_TYPED_BYTES ||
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
		if ((t->family & unbounded) && t->bounds.kind != GQL_BOUND_NONE && !full_character_domain(t))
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
	result->deferred_exact_scale = deferred_exact_scale;
	if (deferred_exact_scale)
		result->deferred_scale_limit = union_scale_limit(types);
	return result;
}

/* IV011. The tagged open-graph carrier has four static alternatives.
 * DECIMAL(147455,16383) includes every stored exact value, including
 * integers. This describes membership only: evaluating the property
 * retains its original scale. Missing keys and explicit NULL are nullable.
 * A JSONB property can also be a record or list and uses a different path. */
GqlValueType *
gql_scalar_property_type(void)
{
	return gql_union_type(list_make4(gql_value_type(GQL_TYPED_BOOL, true),
									 gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, GQL_MAX_EXACT_SCALE, true),
									 gql_value_type(GQL_TYPED_FLOAT, true),
									 gql_value_type(GQL_TYPED_STRING, true)));
}

/* §22.10 SR 4–5 and §4.12.8. Admission of a store candidate is a
 * preliminary test: an actual NULL, open value, length, or reference
 * constraint is checked on assignment. For a declared site comparison
 * the source's nullability and reference constraints are already known. */
static bool
can_assign(const GqlValueType *value, const GqlValueType *target, bool store)
{
	ListCell   *cell;

	check_stack_depth();
	switch (assignment_step(value, target, store))
	{
		case GQL_ASSIGN_NO:
			return false;
		case GQL_ASSIGN_YES:
			return true;
		case GQL_ASSIGN_ALL:
			foreach(cell, value->members)
				if (!can_assign(lfirst(cell), target, store))
					return false;
			return true;
		case GQL_ASSIGN_ONE:
			foreach(cell, target->members)
				if (can_assign(value, lfirst(cell), store))
					return true;
			return false;
		case GQL_ASSIGN_SAME:
			break;
	}
	if (value->family == GQL_TYPED_LIST)
	{
		GqlListCheck step = list_type_check(value, target, false, store);

		return step == GQL_LIST_ACCEPT || (step == GQL_LIST_DESCEND &&
			can_assign(value->element, target->element, store));
	}
	if (value->family == GQL_TYPED_RECORD)
	{
		ListCell   *other;

		/* Both records are canonical, with one entry per field name. */
		if (list_length(value->fields) != list_length(target->fields))
			return false;
		forboth(cell, value->fields, other, target->fields)
		{
			const GqlTypeField *src = lfirst(cell);
			const GqlTypeField *dst = lfirst(other);

			if (strcmp(src->name, dst->name) || !can_assign(src->type, dst->type, store))
				return false;
		}
	}
	if (!store && gql_type_base(value->family)->object_base)
	{
		GqlValueType material = *value;

		/* Only resolved matching constraints establish a static witness.
		 * An open target was handled above. */
		material.nullable = target->nullable;
		return type_key(&material, target, false) == 0;
	}
	return true;
}

bool
gql_store_candidate(const GqlValueType *source, const GqlValueType *target)
{
	return can_assign(source, target, true);
}

/* The input descriptors are normalized. For records and lists compare
 * nested names and nullability recursively. For unions, the two calls
 * to can_assign search independently, allowing many-to-one mappings.
 * This is not an equality test for normalized precision or length. */
bool
gql_types_compatible(const GqlValueType *a, const GqlValueType *b)
{
	ListCell   *lc;
	ListCell   *rc;

	check_stack_depth();
	if (a->nullable != b->nullable || gql_type_base(a->family) != gql_type_base(b->family))
		return false;
	/* §4.12.8. The numeric name can be known before the precision
	 * and scale have been resolved. Binary exact names follow the
	 * normalized signedness and width. */
	if (a->family == GQL_TYPED_DEC && b->family == GQL_TYPED_DEC)
	{
		GqlTypeBounds left = a->bounds;
		GqlTypeBounds right = b->bounds;
		bool		left_binary = left.kind == GQL_BOUND_SIGNED || left.kind == GQL_BOUND_UNSIGNED;
		bool		right_binary = right.kind == GQL_BOUND_SIGNED || right.kind == GQL_BOUND_UNSIGNED;

		if ((left_binary || right_binary) && (left.kind != right.kind || left.upper != right.upper))
			return false;
	}
	if (a->family == GQL_TYPED_FLOAT && b->family == GQL_TYPED_FLOAT &&
		(a->bounds.kind == GQL_BOUND_FLOAT32) != (b->bounds.kind == GQL_BOUND_FLOAT32))
		return false;
	if (gql_type_base(a->family)->object_base)
		return gql_reference_compatible(a->open, b->open,
									   !a->open && !b->open && type_key(a, b, false) == 0);
	if (a->family == GQL_TYPED_RECORD)
	{
		if (a->open != b->open || list_length(a->fields) != list_length(b->fields))
			return false;
		forboth(lc, a->fields, rc, b->fields)
		{
			const GqlTypeField *x = lfirst(lc);
			const GqlTypeField *y = lfirst(rc);

			if (strcmp(x->name, y->name) || !gql_types_compatible(x->type, y->type))
				return false;
		}
		return true;
	}
	if (a->family == GQL_TYPED_LIST)
	{
		GqlListCheck step = list_type_check(a, b, true, false);

		return step == GQL_LIST_ACCEPT || (step == GQL_LIST_DESCEND &&
			gql_types_compatible(a->element, b->element));
	}
	return can_assign(a, b, false) && can_assign(b, a, false);
}

/* A list can be a group only when every member is a group. */
static GqlValueType *
combine_lists(const List *types, bool nullable)
{
	ListCell   *lc;
	List	   *elements = NIL;
	bool		group = true;
	int64		maximum = 0;
	GqlValueType *element;

	foreach(lc, types)
	{
		GqlValueType *t = lfirst(lc);

		group &= t->group;
		maximum = gql_list_join_max(maximum, t->max_items);
		elements = lappend(elements, t->element ? t->element : gql_value_type(GQL_TYPED_ANY, true));
	}
	element = gql_combine_types(elements, GQL_COMBINE_STATIC);
	if (!element)
		return NULL;
	return gql_list_type(element, maximum, group, nullable);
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
	GqlStaticTypeSummary summary;
	bool		nullable;

	check_stack_depth();
	summary = summarize_static_types(types);
	if (!summary.family)
		return NULL;
	nullable = summary.nullable;
	switch (summary.family)
	{
		case GQL_TYPED_STRING:
		case GQL_TYPED_BYTES:
			return combine_lengths(types, summary.family, nullable);
		case GQL_TYPED_DEC:
			return gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, summary.scale, nullable);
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
			if (summary.same_reference)
				return gql_type_variant(linitial(types), nullable);
			break;
		default:
			break;
	}
	return gql_value_type(summary.family, nullable);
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

					if (!gql_common_family(head->family, t->family))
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
/*
 * §20.7 SR 1 d. COALESCE(a,b,c) combines a with the result of
 * COALESCE(b,c). Once the suffix has a dynamic type, §22.18 does not
 * merge its numeric components with earlier arguments. Keep wide calls
 * flat: find the maximal statically combinable scalar suffix in one pass.
 * The prefix keeps each selected argument's own type. Constructed types
 * continue to use their recursive field/element combination.
 */
GqlValueType *
gql_coalesce_type(List *types, int *prefix, GqlValueType **target)
{
	uint32		family = 0;
	List	   *parts;
	int			count = list_length(types);

	*prefix = 0;
	*target = NULL;
	for (int i = count - 1; i >= 0; i--)
	{
		GqlValueType *t = list_nth(types, i);

		if (t->family == GQL_TYPED_LIST || t->family == GQL_TYPED_RECORD)
			return gql_combine_types(types, GQL_COMBINE_CLOSED);
		if (*prefix || t->family == GQL_TYPED_NULL)
			continue;
		family = family ? gql_common_family(t->family, family) : t->family;
		if (!family || family == GQL_TYPED_ANY)
			*prefix = i + 1;
	}
	/* Keep the nullability of the nested CASE result (§22.18 SR 9 d
	 * and §22.19 SR 5), even when one argument always has a value. */
	if (!*prefix)
	{
		*target = gql_combine_types(types, GQL_COMBINE_CLOSED);
		return *target;
	}
	parts = list_copy_head(types, *prefix);
	/* Each static argument before the suffix is a singleton partition
	 * of its own CASE. Match the nested combination for bounded exact
	 * operands without repeatedly rebuilding the entire union. */
	for (int i = 0; i < *prefix; i++)
	{
		const GqlValueType *t = list_nth(parts, i);

		if (t->family == GQL_TYPED_DEC && t->bounds.kind != GQL_BOUND_NONE)
			lfirst(list_nth_cell(parts, i)) =
				gql_numeric_type(NUMERICOID, (GqlTypeBounds) {0}, t->scale, t->nullable);
	}
	if (*prefix < count)
	{
		*target = gql_combine_types(list_copy_tail(types, *prefix), GQL_COMBINE_CLOSED);
		parts = lappend(parts, *target);
	}
	return gql_union_type(parts);
}
