/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_BYTE_ASSIGNMENT_H
#define PG_GQL_BYTE_ASSIGNMENT_H

/* Byte-string assignment on a length-delimited value. */

/* §22.10 GR 4 b v-vi. Byte strings use zero octets for both padding
 * and truncation. A failed attempt leaves the input untouched. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(input) && 0 <= input->len <= MaxAllocSize-VARHDRSZ; // @{
    requires input->data != \null; // @{
    requires \valid_read(input->data+(0..input->len-1)); // @{
    requires \separated(input,&wp_byte_value,wp_byte_data+(0 .. MaxAllocSize-VARHDRSZ-1)); // @{
    requires \separated(input->data+(0..input->len-1),&wp_byte_value,wp_byte_data+(0 .. MaxAllocSize-VARHDRSZ-1)); // @{
    assigns wp_byte_value.data \from \nothing; // @{
    assigns wp_byte_capacity,wp_byte_value.len,wp_byte_data[0 .. MaxAllocSize-VARHDRSZ-1]; // @{
    assigns \result \from input,*input,b,input->data[0..input->len-1]; // @{
    ensures b.kind == GQL_BOUND_LENGTH && 0 <= b.lower <= b.upper; // @{
    ensures \result == input <==> b.lower <= input->len <= b.upper; // @{
    behavior extend:
        assumes input->len < b.lower; // @{
        ensures \result == \null <==> b.lower > MaxAllocSize-VARHDRSZ; // @{
        ensures \result != \null ==> \result == &wp_byte_value && \result->len == b.lower &&
                \result->data == wp_byte_data && \result->len == wp_byte_capacity; // @{
        ensures \result != \null ==> (\forall integer i; 0 <= i < \old(input->len) ==>
                wp_byte_data[i] == \old(input->data[i])); // @{
        ensures \result != \null ==> zero_run(&wp_byte_data[0],\old(input->len),b.lower); // @{
    behavior clip:
        assumes input->len > b.upper; // @{
        ensures \result == \null ==> (\exists integer i; b.upper <= i < input->len && input->data[i] != 0); // @{
        ensures \result != \null ==> (\forall integer i; b.upper <= i < \old(input->len) ==> \old(input->data[i]) == 0); // @{
        ensures \result != \null ==> \result == &wp_byte_value && \result->len == b.upper &&
                \result->data == wp_byte_data && \result->len == wp_byte_capacity; // @{
        ensures \result != \null ==> (\forall integer i; 0 <= i < b.upper ==>
                wp_byte_data[i] == \old(input->data[i])); // @{
*/
static bytea *
assign_bytes(bytea *input, GqlTypeBounds b)
{
	const char *data = VARDATA_ANY(input);
	int			len = VARSIZE_ANY_EXHDR(input);
	bytea	   *result;
	int			size;

	if (b.kind != GQL_BOUND_LENGTH || b.lower < 0 || b.upper < b.lower)
		ereport(ERROR, (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("invalid GQL byte string assignment bounds")));
	/*@ loop invariant b.upper <= i <= len || i == b.upper;
	    loop invariant \forall integer j; b.upper <= j < i ==> data[j] == 0;
	    loop assigns i;
	    loop variant 2147483647-i;
	*/
	for (int i = b.upper; i < len; i++)
		if (data[i] != 0)
			return NULL;
	//@ assert \forall integer j; b.upper <= j < len ==> data[j] == 0;
	size = Max(b.lower, Min(len, b.upper));
	if (size == len)
		return input;
	if (size > MaxAllocSize - VARHDRSZ)
		return NULL;
	result = palloc0(VARHDRSZ + size);
	SET_VARSIZE(result, VARHDRSZ + size);
	//@ assert zero_run(&wp_byte_data[0],0,size);
	memcpy(VARDATA(result), data, Min(len, size));
	//@ assert len < size ==> zero_run(&wp_byte_data[0],len,size);
	return result;
}

#endif
