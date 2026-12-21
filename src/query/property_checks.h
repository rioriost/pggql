/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PROPERTY_CHECKS_H
#define PG_GQL_PROPERTY_CHECKS_H

/* Local guards on tagged values and comparison operands. */

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures string; // @{
*/
static void
require_string_operand(bool string, bool request)
{
	if (!string)
		ereport(ERROR,
				(errcode(GQL_STATUS_VALUES_NOT_COMPARABLE),
				 errmsg("GQL values are not comparable"),
				 request ? gql_status_detail(GQL_STATUS_VALUES_NOT_COMPARABLE) :
				 errdetail("A scalar comparison with STRING requires another string.")));
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures numeric; // @{
*/
static void
require_numeric_operand(bool numeric, bool request)
{
	if (!numeric)
		ereport(ERROR,
				(errcode(GQL_STATUS_INVALID_VALUE_TYPE),
				 errmsg("GQL numeric expression requires a numeric operand"),
				 request ? gql_status_detail(GQL_STATUS_INVALID_VALUE_TYPE) : 0));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(value); // @{
    assigns \nothing; // @{
    ensures value->kind == GQL_PROPERTY_STRING; // @{
*/
static void
check_property_string(const GqlPropertyScalar *value, bool request)
{
	if (value->kind != GQL_PROPERTY_STRING)
		ereport(ERROR,
				(errcode(GQL_STATUS_INVALID_VALUE_TYPE),
				 errmsg("GQL string operation requires a string operand"),
				 request ? gql_status_detail(GQL_STATUS_INVALID_VALUE_TYPE) : 0));
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(scalar); // @{
    assigns \nothing; // @{
    ensures scalar->kind == GQL_PROPERTY_BOOL; // @{
    ensures \result == scalar->value.boolean; // @{
*/
static __attribute__((unused)) bool
property_scalar_boolean(const GqlPropertyScalar *scalar, bool request) // lgtm[cpp/unused-static-function]
{
	if (scalar->kind != GQL_PROPERTY_BOOL)
		ereport(ERROR,
				(errcode(GQL_STATUS_INVALID_VALUE_TYPE),
				 errmsg("GQL Boolean expression requires a Boolean operand"),
				 request ? gql_status_detail(GQL_STATUS_INVALID_VALUE_TYPE) : 0));
	return scalar->value.boolean;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(scalar); // @{
    assigns \nothing; // @{
    ensures scalar->kind == GQL_PROPERTY_STRING; // @{
    ensures \result == scalar->value.string.characters; // @{
*/
static __attribute__((unused)) int32
property_scalar_characters(const GqlPropertyScalar *scalar, bool request) // lgtm[cpp/unused-static-function]
{
	if (scalar->kind != GQL_PROPERTY_STRING)
		ereport(ERROR,
				(errcode(GQL_STATUS_INVALID_VALUE_TYPE),
				 errmsg("GQL CHAR_LENGTH requires a string"),
				 request ? gql_status_detail(GQL_STATUS_INVALID_VALUE_TYPE) : 0));
	return scalar->value.string.characters;
}

// codeql[cpp/commented-out-code]
/*@ requires asize == bsize && a != b ==> \valid_read(a+(0..asize-1)) && \valid_read(b+(0..asize-1)); // @{
    assigns \nothing; // @{
    ensures asize != bsize ==> !\result; // @{
    ensures asize == bsize && a == b ==> \result; // @{
    ensures asize == bsize && a != b ==> (\result <==> equal_bytes(a,b,asize)); // @{
*/
static bool
same_boolean_string_bytes(const char *a, Size asize, const char *b, Size bsize)
{
	return asize == bsize && (a == b || memcmp(a, b, asize) == 0);
}

// codeql[cpp/commented-out-code]
/*@ requires frame != \null && \valid(value); // @{
    assigns *value \from frame; // @{
    ensures value->kind == GQL_PROPERTY_STRING; // @{
    ensures decoded_kind(frame) == GQL_PROPERTY_STRING; // @{
*/
static void
decode_property_string(const bytea *frame, GqlPropertyScalar *value, bool request)
{
	gql_decode_property_scalar(frame, value);
	check_property_string(value, request);
}

#endif
