/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_CONSTRUCTORS_H
#define PG_GQL_DESCRIPTOR_CONSTRUCTORS_H

/* External definitions for types.c. The WP unit includes the same bodies
 * with one successful typed allocation per constructor chain. */

/* The allocator supplies a distinct zeroed object on each call.
 * Every descriptor, including nested defaults, uses this initializer. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(type); // @{
    assigns \result \from type; // @{
    ensures \result == type && \valid(\result); // @{
    assigns type->family, type->open, type->scale \from family; // @{
    assigns type->nullable \from nullable; // @{
    assigns type->max_items \from \nothing; // @{
    ensures \result->family == family && \result->nullable == nullable; // @{
    ensures \result->max_items == -1; // @{
    ensures \result->scale == (family == GQL_TYPED_FLOAT ? 10 : -1); // @{
    ensures (\result->open != 0) <==> family == GQL_TYPED_ANY || // @{
            family == GQL_TYPED_LIST || family == GQL_TYPED_RECORD || // @{
            family == GQL_TYPED_NODE || family == GQL_TYPED_EDGE || // @{
            family == GQL_TYPED_GRAPH || family == GQL_TYPED_TABLE; // @{
*/
static inline GqlValueType *
init_value_type(GqlValueType *type, uint32 family, bool nullable)
{
	type->family = family;
	type->nullable = nullable;
	type->open = family == GQL_TYPED_ANY || family == GQL_TYPED_LIST ||
		family == GQL_TYPED_RECORD || family == GQL_TYPED_NODE ||
		family == GQL_TYPED_EDGE || family == GQL_TYPED_GRAPH || family == GQL_TYPED_TABLE;
	type->max_items = -1;
	/* A bare FLOAT and a combined approximate result have the same
	 * descriptor as FLOAT64, regardless of which constructor created it. */
	type->scale = family == GQL_TYPED_FLOAT ? floating_scale(false) : -1;
	return type;
}

// codeql[cpp/commented-out-code]
/*@ assigns \result \from \nothing; // @{
    ensures \result == &wp_value && \valid(\result); // @{
    assigns wp_value.family, wp_value.open, wp_value.scale \from family; // @{
    assigns wp_value.nullable \from nullable; // @{
    assigns wp_value.max_items \from \nothing; // @{
    ensures \result->family == family && \result->nullable == nullable; // @{
    ensures \result->max_items == -1; // @{
    ensures \result->scale == (family == GQL_TYPED_FLOAT ? 10 : -1); // @{
    ensures (\result->open != 0) <==> family == GQL_TYPED_ANY || // @{
            family == GQL_TYPED_LIST || family == GQL_TYPED_RECORD || // @{
            family == GQL_TYPED_NODE || family == GQL_TYPED_EDGE || // @{
            family == GQL_TYPED_GRAPH || family == GQL_TYPED_TABLE; // @{
*/
GqlValueType *
gql_value_type(uint32 family, bool nullable)
{
	GqlValueType *type = palloc0_object(GqlValueType);

	return init_value_type(type, family, nullable);
}

/* §18.8 SR 2 (IV003). The normal form is determined solely by the
 * canonical closed material row and the nullability of the reference.
 * Row construction sorts unique names. Filtering preserves their order
 * and amendment merges in that order. Preferred column order belongs
 * to the working table and cannot enter this constructor. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(row) && \separated(row, &wp_value); // @{
    requires row->family == GQL_TYPED_RECORD && !row->open && !row->nullable; // @{
    assigns \result \from \nothing; // @{
    assigns wp_value.family, wp_value.open, wp_value.scale, wp_value.max_items \from \nothing; // @{
    assigns wp_value.nullable \from nullable; // @{
    assigns wp_value.element \from row; // @{
    ensures \result == &wp_value && \valid(\result); // @{
    ensures \result->family == GQL_TYPED_TABLE && !\result->open; // @{
    ensures \result->nullable == nullable && \result->element == row; // @{
    ensures \result->element->family == GQL_TYPED_RECORD && // @{
            !\result->element->nullable && !\result->element->open; // @{
    ensures \result->scale == -1 && \result->max_items == -1; // @{
*/
GqlValueType *
gql_binding_table_type(GqlValueType *row, bool nullable)
{
	GqlValueType *type;

	if (!gql_material_row(row))
		elog(ERROR, "GQL table requires a closed material record type");
	type = gql_value_type(GQL_TYPED_TABLE, nullable);
	type->open = false;
	type->element = row;
	return type;
}

// codeql[cpp/commented-out-code]
/*@ assigns \result \from \nothing; // @{
    ensures \result == &wp_value && \valid(\result); // @{
    assigns wp_value.family, wp_value.open, wp_value.scale, wp_value.nullable, wp_value.max_items \from \nothing; // @{
    ensures \result->family == GQL_TYPED_BOOL && \result->nullable; // @{
    ensures !\result->open && \result->scale == -1 && \result->max_items == -1; // @{
*/
/* Do not use the internal NULL-only type (also used for missing arms)
 * as the default declared type. Contextual casts keep the site's type. */
GqlValueType *
gql_null_static_type(void)
{
	return gql_value_type(gql_carrier_family(GQL_DEFAULT_NULL_OID), true);
}

// codeql[cpp/commented-out-code]
/*@ assigns \result \from \nothing; // @{
    ensures \result == &wp_value && \valid(\result); // @{
    assigns wp_value.family, wp_value.open \from carrier; // @{
    assigns wp_value.bounds \from bounds, carrier; // @{
    assigns wp_value.scale \from carrier, bounds, scale; // @{
    assigns wp_value.nullable \from nullable; // @{
    assigns wp_value.max_items \from \nothing; // @{
    ensures \result->family == (carrier == FLOAT8OID ? GQL_TYPED_FLOAT : GQL_TYPED_DEC); // @{
    ensures \result->nullable == nullable && !\result->open && \result->max_items == -1; // @{
    ensures carrier == FLOAT8OID ==> \result->scale == (bounds.kind == GQL_BOUND_FLOAT32 ? 7 : 10); // @{
    ensures carrier == FLOAT8OID && bounds.kind == GQL_BOUND_FLOAT32 ==> // @{
            \result->bounds.kind == GQL_BOUND_FLOAT32 && \result->bounds.lower == 0 && \result->bounds.upper == 32; // @{
    ensures (carrier == INT4OID || carrier == INT8OID) && bounds.kind == GQL_BOUND_NONE ==> // @{
            \result->bounds.kind == GQL_BOUND_SIGNED && \result->bounds.lower == 0 && // @{
            \result->bounds.upper == (carrier == INT4OID ? 32 : 64) && \result->scale == 0; // @{
    ensures carrier != FLOAT8OID ==> \result->scale == // @{
            (\result->bounds.kind == GQL_BOUND_NONE ? scale : \result->bounds.lower); // @{
    ensures !((carrier == INT4OID || carrier == INT8OID) && bounds.kind == GQL_BOUND_NONE) && // @{
            !(carrier == FLOAT8OID && bounds.kind == GQL_BOUND_FLOAT32) ==> // @{
            \result->bounds.kind == bounds.kind && \result->bounds.lower == bounds.lower && // @{
            \result->bounds.upper == bounds.upper; // @{
*/
GqlValueType *
gql_numeric_type(Oid carrier, GqlTypeBounds bounds, int64 scale, bool nullable)
{
	GqlValueType *type = gql_value_type(carrier == FLOAT8OID ? GQL_TYPED_FLOAT : GQL_TYPED_DEC, nullable);

	if (bounds.kind == GQL_BOUND_NONE && (carrier == INT4OID || carrier == INT8OID))
		bounds = (GqlTypeBounds) {GQL_BOUND_SIGNED, 0, carrier == INT4OID ? 32 : 64};
	type->bounds = bounds;
	if (carrier == FLOAT8OID)
	{
		bool		single = bounds.kind == GQL_BOUND_FLOAT32;

		type->scale = floating_scale(single);
		if (single)
			type->bounds = (GqlTypeBounds) {GQL_BOUND_FLOAT32, 0, 32};
	}
	else
		type->scale = bounds.kind == GQL_BOUND_NONE ? scale : bounds.lower;
	return type;
}

// codeql[cpp/commented-out-code]
/*@ requires \separated(&wp_field, name) && \separated(&wp_field, type); // @{
    assigns \result \from \nothing; // @{
    assigns wp_field.name \from name; // @{
    assigns wp_field.type \from type; // @{
    ensures \result == &wp_field && \valid(\result); // @{
    ensures \result->name == name && \result->type == type; // @{
*/
GqlTypeField *
gql_type_field(const char *name, GqlValueType *type)
{
	GqlTypeField *field = palloc_object(GqlTypeField);

	field->name = name;
	field->type = type;
	return field;
}

/* Retain all descriptor fields when changing the outer nullability.
 * A closed union changes the nullability of its own members separately. */
// codeql[cpp/commented-out-code]
/*@ assigns \result \from type,nullable; // @{
    ensures \result == { \old(type) \with .nullable = nullable }; // @{
*/
static inline GqlValueType
copy_nullable_descriptor(GqlValueType type, bool nullable)
{
	type.nullable = nullable;
	return type;
}

#endif
