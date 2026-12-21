/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_WORKING_TYPES_H
#define PG_GQL_WORKING_TYPES_H

#include "working_state.h"

/* §4.3.6. An explicit empty preference is still a preference. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(table); // @{
    requires \valid_read(table->table) && \valid_read(table->table->element); // @{
    assigns \result \from table, table->has_preference, table->preferred, table->table,
            table->table->element, table->table->element->fields; // @{
    ensures table->has_preference ==> \result == table->preferred; // @{
    ensures !table->has_preference ==> \result == table->table->element->fields; // @{
*/
static inline List *
gql_effective_columns(const GqlWorkingTypes *table)
{
	return table->has_preference ? table->preferred : table->table->element->fields;
}

/* §4.8.1. The inherited site includes the order and preferred columns
 * of the table. One explicit declaration disables the entire default. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(outer) && \valid(inner) && \separated(outer, inner); // @{
    assigns inner->input; // @{
    ensures \old(inner->input.record) == \null && \old(inner->input.table) == \null ==>
            inner->input == outer->input; // @{
    ensures \old(inner->input.record) != \null || \old(inner->input.table) != \null ==>
            inner->input == \old(inner->input); // @{
*/
static inline void
gql_default_input(const GqlStatementTypes *outer, GqlStatementTypes *inner)
{
	if (gql_implicit_input(inner->input.record != NULL, inner->input.table != NULL))
		inner->input = outer->input;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(outer) && \valid_read(inner) && \separated(outer, inner); // @{
    assigns outer->output; // @{
    assigns outer->result \from unary, inner, outer, inner->result, outer->result,
            outer->output.record, outer->output.table; // @{
    ensures unary && \old(outer->output.record) == \null &&
            \old(outer->output.table) == \null && \old(outer->result) == \null ==>
            outer->output == inner->output && outer->result == inner->result; // @{
    ensures !unary || \old(outer->output.record) != \null ||
            \old(outer->output.table) != \null || \old(outer->result) != \null ==>
            outer->output == \old(outer->output) && outer->result == \old(outer->result); // @{
*/
static inline void
gql_default_output(GqlStatementTypes *outer, const GqlStatementTypes *inner, bool unary)
{
	if (gql_implicit_output(unary, outer->output.record != NULL,
							outer->output.table != NULL, outer->result != NULL))
	{
		outer->output = inner->output;
		outer->result = inner->result;
	}
}

// codeql[cpp/commented-out-code]
/*@ requires type == \null || \valid_read(type); // @{
    assigns \nothing; // @{
    ensures \result <==> type != \null && type->family == GQL_TYPED_NULL && !type->nullable; // @{
*/
static inline bool
gql_omitted_type(const GqlValueType *type)
{
	return type && gql_empty_result(type->family == GQL_TYPED_NULL, type->nullable);
}

/* A nullable closed record is a legitimate value type, but not the row
 * type of a material binding table. */
// codeql[cpp/commented-out-code]
/*@ requires row == \null || \valid_read(row); // @{
    assigns \nothing; // @{
    ensures \result <==> row != \null && row->family == GQL_TYPED_RECORD && !row->open; // @{
*/
static inline bool
gql_closed_record(const GqlValueType *row)
{
	return row && row->family == GQL_TYPED_RECORD && !row->open;
}

// codeql[cpp/commented-out-code]
/*@ requires row == \null || \valid_read(row); // @{
    assigns \nothing; // @{
    ensures \result <==> row != \null && row->family == GQL_TYPED_RECORD &&
            !row->open && !row->nullable; // @{
*/
static inline bool
gql_material_row(const GqlValueType *row)
{
	return gql_closed_record(row) && !row->nullable;
}

/* §4.8.2. Check the child before its first operation. The fixed
 * record can be populated, but the table has a closed empty heading
 * and neither ordering nor a preferred column sequence. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(input); // @{
    requires input->record != \null ==> \valid_read(input->record); // @{
    requires input->table != \null ==> \valid_read(input->table); // @{
    requires input->table != \null && input->table->element != \null ==>
             \valid_read(input->table->element); // @{
    assigns \nothing; // @{
    ensures \result <==> input->record != \null && input->record->family == GQL_TYPED_RECORD &&
            !input->record->open && !input->record->nullable &&
            input->table != \null && input->table->family == GQL_TYPED_TABLE &&
            !input->table->open && !input->table->nullable &&
            input->table->element != \null && input->table->element->family == GQL_TYPED_RECORD &&
            !input->table->element->open && !input->table->element->nullable &&
            input->table->element->fields == \null && !input->ordered &&
            !input->has_preference && input->preferred == \null; // @{
*/
static inline bool
gql_unit_child_input(const GqlWorkingTypes *input)
{
	const GqlValueType *table = input->table;

	return gql_material_row(input->record) && table && table->family == GQL_TYPED_TABLE &&
		!table->open && !table->nullable && gql_material_row(table->element) &&
		!table->element->fields && !input->ordered && !input->has_preference && !input->preferred;
}

/* §4.8.1. An unspecified result, an omitted result and a table with
 * zero rows are distinct. A completed read must publish the same
 * material table type that it leaves as its output working table. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(statement); // @{
    requires statement->result != \null ==> \valid_read(statement->result); // @{
    requires statement->result != \null && statement->result->family == GQL_TYPED_TABLE &&
             statement->result->element != \null ==> \valid_read(statement->result->element); // @{
    assigns \nothing; // @{
    ensures \result <==> statement->result != \null &&
            statement->result == statement->output.table && statement->result->family == GQL_TYPED_TABLE &&
            !statement->result->open && !statement->result->nullable &&
            statement->result->element != \null && statement->result->element->family == GQL_TYPED_RECORD &&
            !statement->result->element->open && !statement->result->element->nullable; // @{
*/
static inline bool
gql_returns_working_table(const GqlStatementTypes *statement)
{
	const GqlValueType *result = statement->result;

	return result && result == statement->output.table && result->family == GQL_TYPED_TABLE &&
		!result->open && !result->nullable && gql_material_row(result->element);
}

/* §12.1 SR 2–4. A linear catalog statement has explicit outputs.
 * The enclosing <statement> inherits them, even for several actions. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(statement) && \valid_read(empty); // @{
    requires \separated(statement, empty); // @{
    requires empty->family == GQL_TYPED_NULL && !empty->nullable; // @{
    requires statement->output.record == \null && statement->output.table == \null &&
             statement->result == \null; // @{
    assigns statement->output \from statement->input; // @{
    assigns statement->result \from empty; // @{
    ensures statement->output == statement->input && statement->result == empty; // @{
*/
static inline void
gql_catalog_statement(GqlStatementTypes *statement, const GqlValueType *empty)
{
	GqlStatementTypes linear = {0};

	gql_default_input(statement, &linear);
	linear.output = linear.input;
	linear.result = empty;
	gql_default_output(statement, &linear, true);
}

/* §4.8.1. The composite expression and primary inherit both
 * incoming sites. §14.2 SR 8–9 names the expression as the explicit
 * source for the linear statement. Apply defaults to fresh sites on
 * a replan, before any paging statement can change the input. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(sites); // @{
    assigns sites->expression.input, sites->primary.input, sites->linear.input
            \from sites->composite.input; // @{
    ensures sites->expression.input == sites->composite.input; // @{
    ensures sites->primary.input == sites->expression.input; // @{
    ensures sites->linear.input == sites->composite.input; // @{
*/
static inline void
gql_start_linear(GqlQuerySites *sites)
{
	GqlStatementTypes expression = {0};
	GqlStatementTypes primary = {0};

	gql_default_input(&sites->composite, &expression);
	gql_default_input(&expression, &primary);
	sites->expression.input = expression.input;
	sites->primary.input = primary.input;
	sites->linear.input = expression.input;
}

/* §14.4 SR 6. All MATCH statements declare the same immutable empty
 * type, independent of the size of their pattern list. Do not duplicate
 * every prefix of the working table just to represent these sites. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sites); // @{
    assigns \result \from index, sites, sites->match_count, sites->match.result; // @{
    ensures 0 <= index < sites->match_count ==> \result == sites->match.result; // @{
    ensures (index < 0 || sites->match_count <= index) ==> \result == \null; // @{
*/
static inline const GqlValueType *
gql_match_result_at(const GqlQuerySites *sites, int index)
{
	return index >= 0 && index < sites->match_count ? sites->match.result : NULL;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(sites) && \valid_read(empty) && \separated(sites, empty); // @{
    requires empty->family == GQL_TYPED_NULL && !empty->nullable; // @{
    requires clauses >= 0; // @{
    assigns sites->match_count \from clauses; // @{
    assigns sites->match.result \from empty; // @{
    ensures sites->match_count == (clauses == 0 ? 1 : clauses); // @{
    ensures sites->match.result == empty && !sites->match.result->nullable; // @{
*/
static inline void
gql_declare_matches(GqlQuerySites *sites, int clauses, const GqlValueType *empty)
{
	/* Zero staged clauses means one standalone MATCH. */
	sites->match_count = clauses ? clauses : 1;
	sites->match.result = empty;
}

/* §14.3 SR 6 assigns the last result, blocking §4.8.1's joint
 * default. Keep the working state left by §14.10 GR 1 separately.
 * The primary leaves that table for §14.2 SR 10 b). §14.1 SR 2–4
 * publishes it with the ORIGINAL record, even if a correlated MATCH
 * narrowed a field inside the linear query. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(sites); // @{
    requires \valid_read(&sites->composite.input.record); // @{
    requires \valid(&sites->composite.output.has_preference); // @{
    requires \valid(&sites->composite.output.ordered); // @{
    requires \valid(&sites->composite.output.preferred); // @{
    requires \valid(&sites->composite.output.record); // @{
    requires \valid(&sites->composite.output.table); // @{
    requires \valid(&sites->composite.result); // @{
    requires \valid(&sites->expression.output.has_preference); // @{
    requires \valid(&sites->expression.output.ordered); // @{
    requires \valid(&sites->expression.output.preferred); // @{
    requires \valid(&sites->expression.output.record); // @{
    requires \valid(&sites->expression.output.table); // @{
    requires \valid(&sites->expression.result); // @{
    requires \valid(&sites->linear.output.has_preference); // @{
    requires \valid(&sites->linear.output.ordered); // @{
    requires \valid(&sites->linear.output.preferred); // @{
    requires \valid(&sites->linear.output.record); // @{
    requires \valid(&sites->linear.output.table); // @{
    requires \valid(&sites->linear.result); // @{
    requires \valid(&sites->primary.output.has_preference); // @{
    requires \valid(&sites->primary.output.ordered); // @{
    requires \valid(&sites->primary.output.preferred); // @{
    requires \valid(&sites->primary.output.record); // @{
    requires \valid(&sites->primary.output.table); // @{
    requires \valid(&sites->primary.result); // @{
    requires \valid_read(&sites->primitive.output.has_preference); // @{
    requires \valid_read(&sites->primitive.output.ordered); // @{
    requires \valid_read(&sites->primitive.output.preferred); // @{
    requires \valid_read(&sites->primitive.output.record); // @{
    requires \valid_read(&sites->primitive.output.table); // @{
    requires \valid_read(&sites->primitive.result); // @{
    assigns sites->primary.output \from sites->primitive.output; // @{
    assigns sites->primary.result \from sites->primitive.result; // @{
    assigns sites->expression.output \from \nothing; // @{
    assigns sites->expression.result \from sites->primitive.output.table; // @{
    assigns sites->linear.output \from sites->primitive.output; // @{
    assigns sites->linear.result \from sites->primitive.result; // @{
    assigns sites->composite.output \from sites->primitive.output, sites->composite.input.record; // @{
    assigns sites->composite.result \from sites->primitive.output.table; // @{
    ensures sites->linear.output.record == sites->primitive.output.record; // @{
    ensures sites->linear.output.table == sites->primitive.output.table; // @{
    ensures sites->linear.output.ordered == sites->primitive.output.ordered; // @{
    ensures sites->linear.output.has_preference == sites->primitive.output.has_preference; // @{
    ensures sites->linear.output.preferred == sites->primitive.output.preferred; // @{
    ensures sites->linear.result == sites->primitive.result; // @{
    ensures sites->primary.output.record == sites->linear.output.record; // @{
    ensures sites->primary.output.table == sites->linear.output.table; // @{
    ensures sites->primary.output.ordered == sites->linear.output.ordered; // @{
    ensures sites->primary.output.has_preference == sites->linear.output.has_preference; // @{
    ensures sites->primary.output.preferred == sites->linear.output.preferred; // @{
    ensures sites->primary.result == sites->linear.result; // @{
    ensures sites->expression.output.record == \null && sites->expression.output.table == \null; // @{
    ensures sites->expression.result == sites->primary.output.table; // @{
    ensures sites->composite.output.record == sites->composite.input.record; // @{
    ensures sites->composite.output.table == sites->linear.output.table; // @{
    ensures sites->composite.output.preferred == sites->linear.output.preferred; // @{
    ensures sites->composite.output.has_preference == sites->linear.output.has_preference; // @{
    ensures sites->composite.output.ordered == sites->linear.output.ordered; // @{
    ensures sites->composite.result == sites->linear.output.table; // @{
*/
static inline void
gql_finish_linear(GqlQuerySites *sites)
{
	/* The primary has a single child and no explicit declarations.
	 * §4.8.1 therefore copies both outputs and the result together. */
	sites->linear.output.record = sites->primitive.output.record;
	sites->linear.output.table = sites->primitive.output.table;
	sites->linear.output.ordered = sites->primitive.output.ordered;
	sites->linear.output.has_preference = sites->primitive.output.has_preference;
	sites->linear.output.preferred = sites->primitive.output.preferred;
	sites->linear.result = sites->primitive.result;
	sites->primary.output.record = sites->linear.output.record;
	sites->primary.output.table = sites->linear.output.table;
	sites->primary.output.ordered = sites->linear.output.ordered;
	sites->primary.output.has_preference = sites->linear.output.has_preference;
	sites->primary.output.preferred = sites->linear.output.preferred;
	sites->primary.result = sites->linear.result;

	/* The expression has an explicit result and is not a unary
	 * production. An unspecified output is not an empty result. */
	sites->expression.output.record = NULL;
	sites->expression.output.table = NULL;
	sites->expression.output.ordered = false;
	sites->expression.output.has_preference = false;
	sites->expression.output.preferred = NULL;
	sites->expression.result = sites->primary.output.table;
	sites->composite.output.table = sites->primary.output.table;
	sites->composite.output.ordered = sites->primary.output.ordered;
	sites->composite.output.has_preference = sites->primary.output.has_preference;
	sites->composite.output.preferred = sites->primary.output.preferred;
	sites->composite.output.record = sites->composite.input.record;
	sites->composite.result = sites->expression.result;
}

/* Input inheritance preserves both immutable descriptors and the
 * table properties. Equal row counts cannot establish this relation. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(a) && \valid_read(b); // @{
    assigns \nothing; // @{
    ensures \result <==> a->record == b->record && a->table == b->table &&
            a->ordered == b->ordered && a->has_preference == b->has_preference &&
            a->preferred == b->preferred; // @{
*/
static inline bool
gql_same_working_sites(const GqlWorkingTypes *a, const GqlWorkingTypes *b)
{
	return a->record == b->record && a->table == b->table && a->ordered == b->ordered &&
		a->has_preference == b->has_preference && a->preferred == b->preferred;
}

/* Each predicate describes one boundary of the fixed read. Keep the
 * primary's result independent of the expression's combined table. */
// codeql[cpp/commented-out-code]
/*@ predicate gql_linear_inputs{L}(GqlQuerySites *s) =
        s->expression.input == s->composite.input &&
        s->primary.input == s->expression.input &&
        s->linear.input == s->expression.input; // @{
    predicate gql_linear_outputs{L}(GqlQuerySites *s) =
        s->primary.output == s->linear.output && s->linear.output == s->primitive.output &&
        s->primary.result == s->linear.result && s->linear.result == s->primitive.result; // @{
    predicate gql_composite_outputs{L}(GqlQuerySites *s) =
        s->composite.output.record == s->composite.input.record &&
        s->composite.result == s->expression.result &&
        s->composite.output.table == s->expression.result &&
        s->expression.output.record == \null && s->expression.output.table == \null; // @{
    predicate gql_linear_table{L}(GqlQuerySites *s) =
        s->linear.result != \null && s->linear.result == s->linear.output.table &&
        s->linear.result->family == GQL_TYPED_TABLE && !s->linear.result->open &&
        !s->linear.result->nullable && s->linear.result->element != \null &&
        s->linear.result->element->family == GQL_TYPED_RECORD &&
        !s->linear.result->element->open && !s->linear.result->element->nullable; // @{
    predicate gql_linear_omissions{L}(GqlQuerySites *s) =
        s->projection.result != \null && s->projection.result->family == GQL_TYPED_NULL &&
        !s->projection.result->nullable &&
        (s->match_count == 0 || (s->match.result != \null &&
         s->match.result->family == GQL_TYPED_NULL && !s->match.result->nullable)); // @{
*/

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sites); // @{
    assigns \nothing; // @{
    ensures \result <==> gql_linear_inputs(sites); // @{
*/
static inline bool
gql_linear_inputs_match(const GqlQuerySites *sites)
{
	return gql_same_working_sites(&sites->expression.input, &sites->composite.input) &&
		gql_same_working_sites(&sites->primary.input, &sites->expression.input) &&
		gql_same_working_sites(&sites->linear.input, &sites->expression.input);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sites); // @{
    assigns \nothing; // @{
    ensures \result <==> gql_linear_outputs(sites); // @{
*/
static inline bool
gql_linear_outputs_match(const GqlQuerySites *sites)
{
	return gql_same_working_sites(&sites->primary.output, &sites->linear.output) &&
		gql_same_working_sites(&sites->linear.output, &sites->primitive.output) &&
		sites->primary.result == sites->linear.result &&
		sites->linear.result == sites->primitive.result;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sites); // @{
    assigns \nothing; // @{
    ensures \result <==> gql_composite_outputs(sites); // @{
*/
static inline bool
gql_composite_outputs_match(const GqlQuerySites *sites)
{
	return sites->composite.output.record == sites->composite.input.record &&
		sites->composite.result == sites->expression.result &&
		sites->composite.output.table == sites->expression.result &&
		!sites->expression.output.record && !sites->expression.output.table;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sites); // @{
    requires sites->linear.result != \null ==> \valid_read(sites->linear.result); // @{
    requires sites->linear.result != \null && sites->linear.result->family == GQL_TYPED_TABLE &&
             sites->linear.result->element != \null ==> \valid_read(sites->linear.result->element); // @{
    assigns \nothing; // @{
    ensures \result <==> gql_linear_table(sites); // @{
*/
static inline bool
gql_linear_table_matches(const GqlQuerySites *sites)
{
	return gql_returns_working_table(&sites->linear);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sites); // @{
    requires sites->match.result != \null ==> \valid_read(sites->match.result); // @{
    requires sites->projection.result != \null ==> \valid_read(sites->projection.result); // @{
    requires sites->match_count >= 0; // @{
    assigns \nothing; // @{
    ensures \result <==> gql_linear_omissions(sites); // @{
*/
static inline bool
gql_linear_omissions_match(const GqlQuerySites *sites)
{
	return gql_omitted_type(sites->projection.result) &&
		(!sites->match_count || gql_omitted_type(gql_match_result_at(sites, sites->match_count - 1)));
}

/* Only the final table is returned to the client. Check that the fused
 * plan kept the two original incoming sites and did not replace the
 * omitted result of its last MATCH or RETURN with that material table. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(sites); // @{
    requires sites->match.result != \null ==> \valid_read(sites->match.result); // @{
    requires sites->projection.result != \null ==> \valid_read(sites->projection.result); // @{
    requires sites->linear.result != \null ==> \valid_read(sites->linear.result); // @{
    requires sites->linear.result != \null && sites->linear.result->family == GQL_TYPED_TABLE &&
             sites->linear.result->element != \null ==> \valid_read(sites->linear.result->element); // @{
    requires sites->match_count >= 0; // @{
    assigns \nothing; // @{
    ensures \result <==> gql_linear_inputs(sites) && gql_linear_outputs(sites) &&
            gql_composite_outputs(sites) && gql_linear_table(sites) && gql_linear_omissions(sites); // @{
*/
static inline bool
gql_linear_sites_match(const GqlQuerySites *sites)
{
	/* The five conditions inspect independent, immutable sites. */
	bool		inputs = gql_linear_inputs_match(sites);
	bool		outputs = gql_linear_outputs_match(sites);
	bool		composite = gql_composite_outputs_match(sites);
	bool		table = gql_linear_table_matches(sites);
	bool		omitted = gql_linear_omissions_match(sites);

	return inputs && outputs && composite && table && omitted;
}

#endif
