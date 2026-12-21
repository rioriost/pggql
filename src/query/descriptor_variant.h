/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_VARIANT_H
#define PG_GQL_DESCRIPTOR_VARIANT_H

/* Reuse the declaration when possible. For a closed union the
 * normalized direct members must follow the new outer nullability. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(type);
    requires type->family == GQL_TYPED_BOOL || type->family == GQL_TYPED_STRING ||
             type->family == GQL_TYPED_NODE || type->family == GQL_TYPED_EDGE;
    requires type->family != GQL_TYPED_TABLE && type->family != GQL_TYPED_ANY;

    // Give callers a common frame for the two cases. // @{
    assigns \result \from type,*type,nullable;
    assigns wp_variant_value \from *type,nullable;

    behavior same:
      assumes type->nullable == nullable;
      assigns \result \from type;
      ensures \result == type;
      ensures \result->nullable == nullable;
      ensures \result->family == \old(type->family);
    behavior copy:
      assumes type->nullable != nullable;
      requires \valid(&wp_variant_value) && \separated(type,&wp_variant_value);
      assigns \result \from \nothing;
      assigns wp_variant_value \from *type,nullable;
      ensures \result == &wp_variant_value;
      ensures *\result == { \old(*type) \with .nullable = nullable };
    complete behaviors;
    disjoint behaviors;
*/
GqlValueType *
gql_type_variant(GqlValueType *type, bool nullable)
{
	GqlValueType *copy;

	if (type->nullable == nullable)
		return type;
	if (type->family == GQL_TYPED_TABLE && !type->open)
		return gql_binding_table_type(type->element, nullable);
	copy = palloc_object(GqlValueType);
	/*@ assert \separated(&type->family,copy); */
	*copy = copy_nullable_descriptor(*type, nullable);
	/*@ assert type->family == \at(type->family,Pre); */
	/*@ assert type->family != GQL_TYPED_ANY; */
	/*@ assert *copy == { \at(*type,Pre) \with .nullable = nullable }; */
	if (type->family == GQL_TYPED_ANY && !type->open)
		copy->members = nullable_union_members(type->members, nullable);
	return copy;
}

#endif /* PG_GQL_DESCRIPTOR_VARIANT_H */
