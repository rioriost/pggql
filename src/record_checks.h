/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_RECORD_CHECKS_H
#define PG_GQL_RECORD_CHECKS_H

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(left) && left->kind == GQL_PROPERTY_STRING; // @{
    requires \valid_read(left->value.string.bytes+(0..left->value.string.length-1)); // @{
    requires \valid_read(right+(0..length-1)); // @{
    assigns \nothing; // @{
    ensures \result == 0 <==> left->value.string.length == length && equal_bytes(left->value.string.bytes,right,length); // @{
    ensures left->value.string.length < length && equal_bytes(left->value.string.bytes,right,left->value.string.length) ==> \result < 0; // @{
    ensures left->value.string.length > length && equal_bytes(left->value.string.bytes,right,length) ==> \result > 0; // @{
*/
int
gql_compare_property_strings(const GqlPropertyScalar *left, const char *right, Size length)
{
	Size		left_length = left->value.string.length;
	int			order = memcmp(left->value.string.bytes, right, Min(left_length, length));

	//@ assert left_length <= length ==> ((order == 0) <==> equal_bytes(left->value.string.bytes,right,left_length));
	//@ assert length < left_length ==> ((order == 0) <==> equal_bytes(left->value.string.bytes,right,length));
	return property_byte_order(order, left_length, length);
}

#endif
