/* SPDX-License-Identifier: MIT */
/* Decoded assignment stages. Scalar payloads are local samples. The
 * site interpreter, width helpers and prior-stage loop come from C. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int32_t int32;
typedef uint32_t uint32;
typedef intptr_t Datum;
typedef int bytea;
enum
{
	ERRCODE_NULL_VALUE_NOT_ALLOWED = 1,
	GQL_STATUS_INVALID_CONSTRAINT,
	GQL_STATUS_INVALID_VALUE_TYPE,
	NUMERIC_OVERFLOW,
	STRING_TRUNCATION,
	GQL_STATUS_ARRAY_TRUNCATION
};

#define Int32GetDatum(v) ((Datum) (v))
#define PointerGetDatum(p) ((Datum) (p))
#define DatumGetByteaPP(v) ((bytea *) (v))
#define ereport(level, args) abort()
#define check_stack_depth() ((void) 0)
#include <stdarg.h>
#include <string.h>

#include "store_limits.h"

/* Samples are NULL, "a", "ab", an incompatible number, and the
 * intermediate padded forms. Scalar encoding is local to the fixture. */
static int	codes[] = {0,1,2,3,4,5,6};
static const char *words[] = {"", "a", "ab", "", "a ", "a  ", "ab "};

static bytea *
try_assignment(bytea *frame, const int32 *items, int count, int *error, bool check_only)
{
	char		out[4] = {0};
	int			len;
	int			width = items[3];
	int			change;

	if (count != 4 || width < 1 || width > 3 || *frame < 1 || *frame > 6)
		abort();
	if (*frame == 3)
	{
		*error = GQL_STATUS_INVALID_VALUE_TYPE;
		return NULL;
	}
	if (check_only)
		return frame;
	len = (int) strlen(words[*frame]);
	change = character_adjustment(len, width, width);
	if (change < 0 && !character_suffix_fits(words[*frame] + width, (size_t) -change, true))
	{
		*error = STRING_TRUNCATION;
		return NULL;
	}
	memset(out, ' ', width);
	memcpy(out, words[*frame], len < width ? len : width);
	for (int i = 1; i <= 6; i++)
		if (strcmp(out, words[i]) == 0)
			return &codes[i];
	abort();
}

#include "assignment_nodes.h"

/* Destination modes vary the kept length, element nullability and CHAR
 * width. The last stage always allows three slots with CHAR(2). */
static int
step(int mode, Datum *tags, int *row, bool required)
{
	int32		program[32] = {1,3,0};
	int			n = 3;
	int			keep = gql_list_keep(3, mode == 8 ? -1 : 1 + mode % 3);
	int			width = mode == 8 ? 2 : (mode & 1) ? 3 : 1;
	bool		nullable = mode >= 4;
	Datum		input[3];
	Datum		output[3] = {0};
	bool		nulls[3];
	bool		empty[3] = {true,true,true};

	for (int i = 0; i < 3; i++)
	{
		nulls[i] = row[i] == 0;
		input[i] = (Datum) &codes[row[i]];
		if (i >= keep && !nulls[i])
			program[2] = 1;
		program[n++] = 1;
		program[n++] = i < keep ? -1 : 0;
		program[n++] = i;
		int32		prior = (int32) tags[i];

		program[n++] = i >= keep ? 0 : prior <= 0 ? prior : 16;
		program[n++] = i < keep && (prior < 0 ? required && i == 0 :
									 prior > 0 && !nullable && nulls[i]);
		if (i < keep)
		{
			program[n++] = 16;
			program[n++] = 4;
			program[n++] = width;
			program[n++] = width;
		}
	}
	AssignmentTree tree = {program, program + n, 3, input, nulls, output, empty, tags};
	int			status = assign_site(&tree, true, false);

	if (tree.next != tree.end)
		abort();
	if (!status)
		for (int i = 0; i < 3; i++)
			row[i] = empty[i] ? 0 : *(int *) output[i];
	return status;
}

static void
trial(int x, int a, int b)
{
	int			row[3] = {x / 16, x / 4 % 4, x % 4};
	Datum		tags[3] = {1,1,1};
	int			modes[3] = {a,b,8};

	for (int i = 0; i < 3; i++)
	{
		int			status = step(modes[i], tags, row, false);

		if (status)
		{
			putchar('A' + status);
			return;
		}
	}
	for (int i = 0; i < 3; i++)
		putchar(tags[i] ? '0' + row[i] : '-');
}

/* 85 present lists (all prefixes up to three entries) and three
 * possible negative prefixes. Length zero is a present empty LIST. */
static void
signed_trial(int x, int a, int b)
{
	const int	offsets[] = {0,1,5,21};
	int			used = x < 1 ? 0 : x < 5 ? 1 : x < 21 ? 2 : 3;
	int			value = x - offsets[used];
	int			row[3] = {0};
	Datum		tags[3] = {0};
	int			modes[] = {a,b};
	const int	stage[] = {0,1,4,5};

	if (x >= 85)
	{
		for (int i = 0; i <= x - 85; i++)
			tags[i] = Int32GetDatum(-1);
	}
	else
		for (int i = used - 1; i >= 0; i--)
		{
			tags[i] = Int32GetDatum(1);
			row[i] = value % 4;
			value /= 4;
		}
	for (int i = 0; i < 2; i++)
	{
		int			status = step(stage[modes[i] % 4], tags, row, modes[i] >= 4);

		if (status)
		{
			putchar('A' + status);
			return;
		}
	}
	for (int i = 0; i < 3; i++)
		putchar((int32) tags[i] < 0 ? 'n' : tags[i] ? '0' + row[i] : '-');
}

/* Compile the prior-stage materialization loop and the actual leaf
 * tag/null guard. Child selection and scalar metadata are fixed here. */
typedef struct { bool array; int count; } Literal;
typedef struct GqlScalarExpr
{
	const struct GqlScalarExpr *left;
	int			kind;
	bool		constructed_collection;
	bool		frame_slot_tags;
	bool		frame_predicate_tags;
	bool		varying_list_frame;
	bool		nullable_frame_member;
	struct List *constructor_items;
	struct { const Literal *literal; } value;
} GqlScalarExpr;
typedef struct { int column; const GqlScalarExpr *value; const char *name; } GqlConstructorItem;
typedef const union Cell { int mode; void *item; } ListCell;
typedef struct List
{
	int			count;
	union Cell	items[5];
	const GqlScalarExpr *exprs;
	const GqlConstructorItem *first;
} List;
typedef struct
{
	const List *varying_items;
	int			case_operand_type;
	bool		required_member;
	bool		slot_tags;
	bool		frame_predicate_tag, projected_frame_payload;
	const List *nullable_items;
} GqlScalarSource;
#define GQL_TYPED_LIST (1u << 8)
#define GQL_TYPED_ANY ((1u << 21) - 1)
#define GQL_SCALAR_LITERAL 1
#define JB_ROOT_IS_ARRAY(x) ((x)->array)
#define JB_ROOT_COUNT(x) ((x)->count)
#define list_nth(lst,n) (&(lst)->exprs[n])
#define linitial(lst) ((lst)->first)
typedef struct
{
	const List *leaves;
	GqlScalarSource *inputs;
	bool	   *framed;
	bool		prior;
} ConstructorSite;
typedef struct { char data[4096]; int used; } Buffer;
typedef Buffer *StringInfo;
#define JSONBOID 1
#define list_length(lst) ((lst)->count)
#define foreach(cell,lst) for (int pos = 0; pos < list_length(lst) && ((cell) = &(lst)->items[pos]); pos++)
#define lfirst(cell) ((cell)->mode)
#define appendStringInfoString(s,v) appendStringInfo(s, "%s", (v))

static void
appendStringInfo(StringInfo s, const char *fmt, ...)
{
	va_list		args;
	size_t		free_space = sizeof(s->data) - s->used;
	int			n;

	va_start(args, fmt);
	n = vsnprintf(s->data + s->used, free_space, fmt, args);
	va_end(args);
	if (n < 0 || (size_t) n >= free_space)
		abort();
	s->used += n;
}

#include "store_empty.h"
#include "store_null.h"

/* The extracted [] branch exits this leaf, not the enclosing loop. */
static void
leaf_guard(StringInfo sql, const ConstructorSite *site, int n, unsigned family, bool nullable)
{
	const GqlScalarExpr *leaf = list_nth(site->leaves, n);
	bool		frame = site->framed[n];
	bool		projected_tag = site->inputs[n].frame_predicate_tag;

#include "store_leaf.h"
	appendStringInfoString(sql, "ELSE 0 END");
}

static void
emit_site_choices(StringInfo sql, const ConstructorSite *site, const List *items,
				  void *leaf, int mode, bool nullable)
{
	if (leaf || nullable || items != site->leaves)
		abort();
	for (int n = 0; n < items->count; n++)
		leaf_guard(sql, site, n, (unsigned) mode, nullable);
}

#include "store_prior.h"

/* Constructor cells now hold pointers instead of scalar stage modes. */
#undef lfirst
#undef linitial
#undef list_nth
#undef list_length
#define list_nth(lst,n) ((lst)->items[n].item)
#define list_length(lst) ((lst) ? (lst)->count : 0)
#define lfirst(cell) ((cell)->item)
#define linitial(lst) ((lst)->items[0].item)
#define llast(lst) ((lst)->items[(lst)->count - 1].item)
#define NIL NULL
#define check_stack_depth() ((void) 0)
#define palloc_object(type) allocate(sizeof(type))

/* A private pool per small tree, including the two rebased copies. */
static void *pool[64];
static size_t used;

static void *
allocate(size_t size)
{
	if (used == sizeof(pool) / sizeof(*pool) || !(pool[used] = calloc(1, size)))
		exit(EXIT_FAILURE);
	return pool[used++];
}

static List *
lappend(List *items, void *item)
{
	if (!items)
		items = palloc_object(List);
	if (items->count >= 5)
		exit(EXIT_FAILURE);
	items->items[items->count++].item = item;
	return items;
}

#include "store_layout.h"
#include "store_slice.h"

static GqlConstructorItem *
add_field(GqlScalarExpr *part, int column, GqlScalarExpr *child)
{
	GqlConstructorItem *item = palloc_object(GqlConstructorItem);

	item->column = column;
	item->value = child;
	part->constructor_items = lappend(part->constructor_items, item);
	return item;
}

static int
verify_columns(const GqlScalarExpr *part, int next)
{
	ListCell   *cell;

	if (!part || !part->constructor_items)
		exit(EXIT_FAILURE);
	foreach(cell, part->constructor_items)
	{
		const GqlConstructorItem *item = lfirst(cell);

		if (item->column < 0)
			next = verify_columns(item->value, next);
		else if (item->column != next++)
			exit(EXIT_FAILURE);
	}
	return next;
}

/* Inclusive endpoints and the deepest varying owner on the right edge.
 * Missing owners use 99, outside the sample range. */
static void
observe_layout(const GqlScalarExpr *part)
{
	const List *owner = NULL;
	int			last = last_frame_column(part, &owner);

	printf("%d%d", first_frame_column(part), last);
	if (owner)
	{
		GqlScalarExpr varying = {.constructor_items = (List *) owner};

		printf("%d%d", first_frame_column(&varying), last_frame_column(&varying, &owner));
	}
	else
		printf("99");
}

static void
slice_trial(int count, int first, int last, int mask, bool tags, bool observe)
{
	GqlScalarExpr tail = {.varying_list_frame = (mask & 1) != 0};
	GqlScalarExpr local = {.varying_list_frame = (mask & 2) != 0, .frame_slot_tags = tags};
	GqlScalarExpr root = {.varying_list_frame = (mask & 4) != 0};
	GqlConstructorItem *field;
	GqlScalarExpr *detached;
	Buffer		sql = {0};

	/* Flat lists can be compacted. Structured elements need their
	 * tags even when the expression carries no explicit request. */
	if (observe || tags)
	{
		if (first < last)
			add_field(&local, 0, NULL);
		for (int n = first < last; n <= last - first; n++)
			add_field(&tail, n, NULL);
		add_field(&local, -1, &tail);
	}
	else
		for (int n = 0; n <= last - first; n++)
			add_field(&local, n, NULL);
	for (int n = 0; n < first; n++)
		add_field(&root, n, NULL);
	field = add_field(&root, -1, rebase_frame_fields(&local, -first));
	for (int n = last + 1; n < count; n++)
		add_field(&root, n, NULL);
	detached = rebase_frame_fields(field->value, first_frame_column(field->value));
	if (verify_columns(&root, 0) != count ||
		verify_columns(&local, 0) != last - first + 1 ||
		verify_columns(detached, 0) != last - first + 1)
		exit(EXIT_FAILURE);
	if (observe)
	{
		observe_layout(&root);
		observe_layout(field->value);
		observe_layout(detached);
		putchar(';');
	}
	else
	{
		GqlScalarExpr *child = (GqlScalarExpr *) field->value;

		emit_slot_slice(&sql, &root, field, "f");
		child->frame_slot_tags = false;
		if (retain_member_tags(child) != tags)
			exit(EXIT_FAILURE);
		if (tags)
		{
			Buffer		implicit = {0};

			emit_slot_slice(&implicit, &root, field, "f");
			if (strcmp(sql.data, implicit.data))
				exit(EXIT_FAILURE);
			((GqlConstructorItem *) linitial(child->constructor_items))->name = "x";
			if (retain_member_tags(child))
				exit(EXIT_FAILURE);
		}
		puts(sql.data);
	}
	while (used)
		free(pool[--used]);
}

static void
slices(bool observe)
{
	for (int count = 1; count <= 5; count++)
	{
		if (!observe)
		{
			Buffer		sql = {0};

			emit_slot_tags(&sql, "f", count, "prior");
			puts(sql.data);
		}
		for (int first = 0; first < count; first++)
			for (int last = first; last < count; last++)
				if (observe)
				{
					for (int mask = 0; mask < 8; mask++)
						slice_trial(count, first, last, mask, false, true);
				}
				else
				{
					slice_trial(count, first, last, 0, false, false);
					slice_trial(count, first, last, 0, true, false);
				}
	}
	if (observe)
		putchar('\n');
}

/* Each of the two members is a fixed-width record containing two
 * nullable payloads. Supply a single known candidate per level. */
typedef struct GqlValueType
{
	unsigned	family;
	bool		nullable;
	bool		open;
	int			max_items;
	struct GqlValueType *element;
	List	   *members;
} GqlValueType;

#define list_make1(item) lappend(NULL, item)
static ListCell *
member_cell(const List *items, int pos)
{
	if (pos < 0 || pos >= 5 || pos >= list_length(items))
		exit(EXIT_FAILURE);
	return &items->items[pos];
}

#define for_each_from(cell,lst,n) for (int pos = (n); pos < list_length(lst) && ((cell) = member_cell(lst,pos)); pos++)
#define foreach_current_index(cell) pos
#define appendStringInfoChar(s,c) appendStringInfo(s,"%c",(c))
#define constructor_descriptor(items,leaves,flag,framed) NULL
#define expression_descriptor(expr) NULL
#define gql_store_candidate(actual,member) ((actual) == NULL && (member) != NULL)
#define gql_closed_field_type(type,name) ((type)->element)

static void
emit_site_leaf(StringInfo sql, const ConstructorSite *site, const GqlConstructorItem *item,
			   GqlValueType *type, bool nullable)
{
	leaf_guard(sql, site, item->column, type->family, nullable);
}

#define emit_site_choices emit_member_choices
#include "store_members.h"
#undef emit_site_choices

static void
members(void)
{
	for (int mode = 0; mode < 8; mode++)
	{
		GqlScalarExpr source = {0};
		GqlScalarExpr cols[4] = {0};
		GqlScalarExpr rows[2] = {0};
		GqlScalarExpr root = {0};
		GqlScalarSource inputs[4] = {0};
		bool		framed[4] = {false};
		List		leaves = {.count = 4, .exprs = cols};
		ConstructorSite site = {&leaves, inputs, framed, true};
		GqlValueType scalar = {.family = 16, .nullable = !(mode & 4)};
		GqlValueType row = {.family = 128, .nullable = !(mode & 2), .element = &scalar};
		GqlValueType list = {.family = GQL_TYPED_LIST, .max_items = 1 + mode % 2, .element = &row};
		Buffer		sql = {0};

		inputs[0].slot_tags = true;
		for (int i = 0; i < 2; i++)
		{
			rows[i].nullable_frame_member = true;
			add_field(&root, -1, &rows[i]);
			for (int j = 0; j < 2; j++)
			{
				int			k = 2 * i + j;

				cols[k].left = &source;
				add_field(&rows[i], k, &source)->name = j ? "b" : "a";
			}
		}
		mark_nullable_lists(&root, inputs);
		emit_member_choices(&sql, &site, root.constructor_items, NULL, list_make1(&list), false);
		puts(sql.data);
		while (used)
			free(pool[--used]);
	}
}

static void
check_empty_layouts(void)
{
	GqlScalarExpr empty = {.varying_list_frame = true};
	GqlScalarExpr missing = {.varying_list_frame = true};
	GqlScalarExpr root = {0};
	GqlScalarExpr right = {.varying_list_frame = true};
	const List *owner;

	add_field(&missing, -1, &empty);
	owner = missing.constructor_items;
	if (last_frame_column(&missing, &owner) != -1 || owner != missing.constructor_items)
		exit(EXIT_FAILURE);
	add_field(&root, 0, NULL);
	add_field(&root, -1, &missing);
	owner = NULL;
	if (last_frame_column(&root, &owner) != 0 || owner != NULL)
		exit(EXIT_FAILURE);
	add_field(&right, 1, NULL);
	add_field(&right, -1, &missing);
	add_field(&root, -1, &right);
	add_field(&root, -1, &empty);
	owner = NULL;
	if (last_frame_column(&root, &owner) != 1 || owner != right.constructor_items)
		exit(EXIT_FAILURE);
	while (used)
		free(pool[--used]);
}

int
main(int argc, char **argv)
{
	if (argc == 2 && strcmp(argv[1], "members") == 0)
	{
		members();
		return 0;
	}
	if (argc == 2 && strcmp(argv[1], "layouts") == 0)
	{
		check_empty_layouts();
		slices(true);
		return 0;
	}
	for (int x = 0; x < 64; x++)
		for (int a = 0; a < 8; a++)
			for (int b = 0; b < 8; b++)
			{
				trial(x, a, b);
				putchar(';');
			}
	putchar('\n');
	for (int x = 0; x < 88; x++)
		for (int a = 0; a < 8; a++)
			for (int b = 0; b < 8; b++)
			{
				signed_trial(x, a, b);
				putchar(';');
			}
	putchar('\n');
	slices(false);
	for (int i = 0; i < 4; i++)
	{
		/* Fixed slots, varying from slot zero or one, and a literal
		 * [] between two scalar fields. Check suffix NULL separately. */
		for (int layout = 0; layout < 4; layout++)
		{
			Literal		json = {true, layout == 3 ? 0 : 1};
			GqlScalarExpr source[] = {{0}, {.kind = GQL_SCALAR_LITERAL,
				.constructed_collection = true, .value.literal = &json}, {0}};
			GqlScalarExpr cols[] = {{.left = source}, {.left = source + 1}, {.left = source + 2}};
			GqlConstructorItem first = {.column = layout == 2 ? 1 : 0};
			List		varying = {.count = 3 - first.column, .first = &first};
			List		leaves = {.count = 3, .exprs = cols};
			List		stages = {.count = i, .items = {{2}, {GQL_TYPED_LIST}, {GQL_TYPED_ANY}}};
			GqlScalarSource inputs[3] = {{.varying_items = layout == 1 || layout == 2 ? &varying : NULL},
				{.case_operand_type = JSONBOID}, {.required_member = true}};
			bool		framed[] = {true, false, true};
			ConstructorSite site = {&leaves, inputs, framed, false};
			Buffer		sql = {0};

			emit_prior_stores(&sql, &site, &leaves, &stages, "raw", "frames");
			if (site.prior != (i != 0))
				return 1;
			appendStringInfoString(&sql, "|");
			emit_site_null(&sql, 1, &site);
			printf("%s%s", layout ? "|" : "", sql.data);
		}
		putchar('\n');
	}
	return 0;
}
