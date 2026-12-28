/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_SCALAR_SOURCE_H
#define PG_GQL_SCALAR_SOURCE_H

typedef struct GqlScalarSource
{
	const GqlQueryPlan *plan;
	GqlQuery   *binding_query;
	GqlQueryPlan *binding_plan;
	const char *unit_row_guard;
	const GqlPackedProgramSource *packed;
	const GqlInsertElement *elements;
	const char *row_inputs;
	const char *table_row;
	const char *constructor_row_guard;
	const char *result_row;
	const GqlQueryPlan *staged_result_plan;
	GqlScalarPrimaries *arithmetic_inputs;
	const GqlScalarExpr *projected_sort;
	const GqlScalarExpr *unit_predicate;
	const char *exact_row_guard;
	const List *hybrid_inputs;
	bool		result_raw;
	bool		grouped_unit_scalar;
	bool		has_framed_inputs;
	bool		compile_predicate_probes;
	const GqlScalarExpr *pad_frame;	/* Class requiring a distinct physical length. */
	int			frame_padding;
	const GqlScalarExpr *slot_layout; /* Common field ranges of independent LISTs. */
	int			slot_width;		/* Common width of tagged conditional result arms. */
	int			nested_slots;	/* Maximum number of bound child slots. */
	bool		nullable_member;	/* The child can be absent. */
	const List *varying_items;	/* List whose selected length is typed_inputs.kept. */
	bool		tree_assignment;
	bool		slot_tags;
	const List *nullable_items;	/* Constructor whose absence this slot represents. */
	bool		required_member;
	bool		tag_assignment;
	bool		projected_json;	/* Leaf recovered from a fixed constructor column. */
	bool		predicate_tag;	/* Leaf bound as a selected type tag and value. */
	bool		frame_predicate_tag; /* The chosen family is in typed_inputs.tags. */
	bool		projected_frame_payload; /* A non-scalar conversion can reuse an input frame. */
	bool		compare_components;
	List	   *nullif_outputs;
	List	   *typed_outputs;
	bool		case_operand_open;
	bool		case_operand_untyped;
	bool		case_operand_number;	/* Private exact or tagged numeric selector. */
	bool		case_operand_table;
	Oid			case_operand_type;
	Oid			case_operand_family;
	uint32		case_operand_duration;
	const GqlScalarExpr *constructor_predicate;
	GqlValueType *choice_type;
	Oid			element_result_type;
} GqlScalarSource;

#endif /* PG_GQL_SCALAR_SOURCE_H */
