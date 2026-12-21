/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_CHARACTER_ASSIGNMENT_H
#define PG_GQL_CHARACTER_ASSIGNMENT_H

/* Character limits and §22.10 assignment of framed strings. */

// codeql[cpp/commented-out-code]
/*@ requires 0 <= clip <= bytes && \valid_read(data+(0..bytes-1)); // @{
    assigns \nothing; // @{
    ensures !truncate_whitespace ==> clip == bytes; // @{
    ensures \forall integer i; 0 <= i < bytes-clip ==> data[clip+i] == 32; // @{
*/
static __attribute__((unused)) void
check_string_suffix(const char *data, int bytes, int clip, bool truncate_whitespace, bool request) // lgtm[cpp/unused-static-function]
{
	if (clip < bytes && !character_suffix_fits(data + clip, bytes - clip, truncate_whitespace))
		ereport(ERROR,
				(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
				 errmsg("GQL string result exceeds %d characters", GQL_MAX_STRING_CHARS),
				 request ? gql_status_detail(ERRCODE_STRING_DATA_RIGHT_TRUNCATION) : 0));
}

// codeql[cpp/commented-out-code]
/*@ requires 0 <= bytes && \valid_read(data+(0..bytes-1)); // @{
    assigns \nothing; // @{
    ensures 0 <= \result <= bytes; // @{
    ensures !truncate_whitespace ==> \result == bytes; // @{
    ensures framed_utf8 ==> \result <= 4*GQL_MAX_STRING_CHARS; // @{
    ensures framed_utf8 ==> \result == bytes || \result >= GQL_MAX_STRING_CHARS; // @{
    ensures framed_utf8 && (\forall integer i; 0 <= i < bytes ==> 0 <= data[i] <= 127) ==>
            \result == (bytes < GQL_MAX_STRING_CHARS ? bytes : GQL_MAX_STRING_CHARS); // @{
    ensures \forall integer i; 0 <= i < bytes-\result ==> data[\result+i] == 32; // @{
*/
static int
bounded_string_prefix(const char *data, int bytes, bool truncate_whitespace, bool framed_utf8, bool request)
{
	int			clip = framed_utf8 ? utf8_prefix_bytes(data, bytes, GQL_MAX_STRING_CHARS) :
		pg_mbcharcliplen(data, bytes, GQL_MAX_STRING_CHARS);

	check_string_suffix(data, bytes, clip, truncate_whitespace, request);
	return clip;
}

// codeql[cpp/commented-out-code]
/*@ requires 0 <= bytes && \valid_read(data+(0..bytes-1)); // @{
    assigns \result \from bytes,data[0..bytes-1],truncate_whitespace,request; // @{
    ensures \result != \null; // @{
    ensures 0 <= packed_length(\result) <= bytes && packed_length(\result) <= 4*GQL_MAX_STRING_CHARS; // @{
    ensures !truncate_whitespace ==> packed_length(\result) == bytes; // @{
    ensures packed_length(\result) == bytes || packed_length(\result) >= GQL_MAX_STRING_CHARS; // @{
*/
static bytea *
pack_string_result(const char *data, int bytes, bool truncate_whitespace, bool request)
{
	GqlPropertyScalar result = {.kind = GQL_PROPERTY_STRING};

	result.value.string.bytes = data;
	result.value.string.length = bounded_string_prefix(data, bytes, truncate_whitespace, true, request);
	return gql_pack_property_scalar(&result);
}

/* §22.10 GR 4 b. The caller supplies the normalized §22.20 order. Evaluate
 * the source once, then try each applicable component against the original
 * value. Never catch an exception from evaluation of the source expression. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(value) && value->kind == GQL_PROPERTY_STRING; // @{
    requires 0 <= b.lower <= b.upper && 1 <= b.upper <= GQL_MAX_STRING_CHARS; // @{
    requires 0 <= value->value.string.characters <= GQL_MAX_STRING_CHARS; // @{
    requires value->value.string.characters <= value->value.string.length <= 4*GQL_MAX_STRING_CHARS; // @{
    requires value->value.string.bytes != \null; // @{
    requires \valid_read(value->value.string.bytes+(0..value->value.string.length-1)); // @{
    requires \separated(&wp_pad,value); // @{
    requires \separated(&wp_pad,
                        value->value.string.bytes+(0..value->value.string.length-1)); // @{
    assigns wp_padding[0..5*GQL_MAX_STRING_CHARS-1],wp_storage_size; // @{
    assigns \result \from value,*value,b,value->value.string.bytes[0..value->value.string.length-1]; // @{
    ensures value->value.string.characters <= b.upper ==> \result != \null; // @{
    behavior in_bounds:
        assumes b.lower <= value->value.string.characters <= b.upper; // @{
        ensures packed_length(\result) == \old(value->value.string.length); // @{
    behavior extend:
        assumes value->value.string.characters < b.lower; // @{
        ensures packed_length(\result) == \old(value->value.string.length+b.lower-value->value.string.characters); // @{
        ensures packed_length(\result) == wp_storage_size; // @{
        ensures \forall integer i; 0 <= i < \old(value->value.string.length) ==>
                wp_padding[i] == \old(value->value.string.bytes[i]); // @{
    behavior clip:
        assumes value->value.string.characters > b.upper; // @{
        ensures \result != \null ==> b.upper <= packed_length(\result) <= value->value.string.length &&
                packed_length(\result) <= 4*b.upper; // @{
        ensures \result == \null ==> value->value.string.length > b.upper; // @{
    complete behaviors; // @{
    disjoint behaviors; // @{
*/
static bytea *
assign_string(const GqlPropertyScalar *value, GqlTypeBounds b)
{
	GqlPropertyScalar result = *value;
	int			n = value->value.string.characters;
	int			bytes = value->value.string.length;
	const char *data = value->value.string.bytes;
	int			delta = character_adjustment(n, b.lower, b.upper);

	if (delta < 0)
	{
		int			clip = utf8_prefix_bytes(data, bytes, b.upper);

		//@ assert b.upper <= clip <= bytes;
		if (!character_suffix_fits(data + clip, bytes - clip, true))
			//@ assert \exists integer j; 0 <= j < bytes-clip && data[clip+j] != 32;
			return NULL;
		//@ assert \forall integer i; 0 <= i < bytes-clip ==> data[clip+i] == 32;
		result.value.string.length = clip;
	}
	else if (delta > 0)
	{
		char	   *padded = palloc(bytes + delta);

		memcpy(padded, data, bytes);
		memset(padded + bytes, ' ', delta);
		//@ assert \forall integer i; 0 <= i < bytes ==> padded[i] == \at(value->value.string.bytes[i],Pre);
		//@ assert space_run(&wp_padding[0],bytes,delta);
		result.value.string.bytes = padded;
		result.value.string.length = bytes + delta;
	}
	//@ assert result.value.string.bytes == (delta > 0 ? (const char *)wp_padding : data);
	return gql_pack_property_scalar(&result);
}

#endif
