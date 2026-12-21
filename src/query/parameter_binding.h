/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PARAMETER_BINDING_H
#define PG_GQL_PARAMETER_BINDING_H

/* §§20.4 and 22.1. A typed NULL has the carrier of its declared
 * category, even though there is no material value to bind. The
 * frame reader has already validated the category and scale. */
// codeql[cpp/commented-out-code]
/*@ requires \valid(value) && request_type(kind,scale); // @{
    assigns value->bound_isnull,value->bound_exact_scale,value->bound_type,value->bound_reference; // @{
    ensures value->bound_isnull && value->bound_exact_scale == scale; // @{
    ensures value->bound_reference <==> \old(value->bound_reference) ||
            kind == GQL_REQUEST_NODE || kind == GQL_REQUEST_EDGE; // @{
    ensures kind == GQL_PROPERTY_BOOL ==> value->bound_type == BOOLOID; // @{
    ensures kind == GQL_PROPERTY_INT ==> value->bound_type == INT4OID; // @{
    ensures kind == GQL_PROPERTY_FLOAT ==> value->bound_type == FLOAT8OID; // @{
    ensures kind == GQL_PROPERTY_STRING ==> value->bound_type == scalar_type; // @{
    ensures kind == GQL_PROPERTY_EXACT ==> value->bound_type == NUMERICOID; // @{
    ensures kind == GQL_REQUEST_NODE ==> value->bound_type == input_oid(WP_node_reference); // @{
    ensures kind == GQL_REQUEST_EDGE ==> value->bound_type == input_oid(WP_edge_reference); // @{
*/
static inline void
bind_typed_null_parameter(GqlValue *value, uint8 kind, int scale, Oid scalar_type)
{
	value->bound_isnull = true;
	value->bound_exact_scale = scale;
	switch (kind)
	{
		case GQL_PROPERTY_BOOL:
			value->bound_type = BOOLOID;
			break;
		case GQL_PROPERTY_INT:
			value->bound_type = INT4OID;
			break;
		case GQL_PROPERTY_FLOAT:
			value->bound_type = FLOAT8OID;
			break;
		case GQL_PROPERTY_STRING:
			value->bound_type = scalar_type;
			break;
		case GQL_PROPERTY_EXACT:
			value->bound_type = NUMERICOID;
			break;
		case GQL_REQUEST_NODE:
		case GQL_REQUEST_EDGE:
			value->bound_type = kind == GQL_REQUEST_NODE ?
				GQL_INPUT_TYPE(node_reference) : GQL_INPUT_TYPE(edge_reference);
			value->bound_reference = true;
			break;
	}
}

#endif
