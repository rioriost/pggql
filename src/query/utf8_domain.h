/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_UTF8_DOMAIN_H
#define PG_GQL_UTF8_DOMAIN_H

#ifndef __FRAMAC__
#define GQL_UTF8_WIDTH(p) pg_utf_mblen((const unsigned char *) (p))
#define GQL_UTF8_COMPARE(a,b,n) memcmp((a),(b),(n))
#endif

/* Keep progress and avoid overflow even on a truncated final character. */
// codeql[cpp/commented-out-code]
/*@ requires available > 0;
    assigns \nothing;
    ensures 1 <= \result <= available;
    ensures 1 <= width <= available ==> \result == width;
    ensures width <= 0 || width > available ==> \result == 1;
*/
static inline int
utf8_character_span(int width, int available)
{
	return width > 0 && width <= available ? width : 1;
}

/* Count leading bytes, including ASCII and U+0000. The source position
 * checkpoint may be inside a character at either end of this block. */
/*@ logic integer gql_utf8_leads{L}(char *s, integer n) =
        n <= 0 ? 0 : gql_utf8_leads(s,n-1) +
            (((unsigned char)s[n-1] & 192) == 128 ? 0 : 1);
*/
// codeql[cpp/commented-out-code]
/*@ requires length <= 2147483647 - position;
    requires 0 <= position;
    requires \valid_read(str+(0..length-1));
    assigns \nothing;
    ensures position <= \result <= position + length;
    ensures \result == position + gql_utf8_leads(str,length);
*/
static inline int
utf8_position_advance(const char *str, size_t length, int position)
{
	/*@ loop invariant 0 <= i <= length;
	    loop invariant \at(position,Pre) <= position <= \at(position,Pre)+i;
	    loop invariant position == \at(position,Pre) + gql_utf8_leads(str,i);
	    loop assigns i,position;
	    loop variant length-i;
	*/
	for (size_t i = 0; i < length; i++)
		position += ((unsigned char) str[i] & 0xc0) != 0x80;
	return position;
}

/* Work in bytes while the limit counts characters. This includes NUL,
 * which cannot terminate a framed string. */
// codeql[cpp/commented-out-code]
/*@ requires bytes >= 0 && limit >= 0;
    requires \valid_read(data+(0..bytes-1));
    assigns \nothing;
    ensures 0 <= \result <= bytes;
    ensures \result <= 4 * limit;
    ensures \result == bytes || \result >= limit;
    ensures limit >= bytes ==> \result == bytes;
    ensures (\forall integer j; 0 <= j < bytes ==> 0 <= data[j] <= 127) ==>
        \result == (bytes < limit ? bytes : limit);
*/
static inline int
utf8_prefix_bytes(const char *data, int bytes, int limit)
{
	int			clip = 0;

	/*@ loop invariant 0 <= chars <= limit;
	    loop invariant chars <= clip <= bytes;
	    loop invariant clip <= 4 * chars;
	    loop invariant (\forall integer j; 0 <= j < bytes ==> 0 <= data[j] <= 127) ==>
	        clip == chars;
	    loop assigns chars,clip;
	    loop variant bytes-clip;
	*/
	for (int chars = 0; chars < limit && clip < bytes; chars++)
		clip += utf8_character_span(GQL_UTF8_WIDTH(data + clip), bytes - clip);
	return clip;
}

/* Return the start of the last character. No read before the supplied
 * buffer, even if it consists solely of continuation bytes. */
// codeql[cpp/commented-out-code]
/*@ requires end > 0 && \valid_read(data+(0..end-1));
    assigns \nothing;
    ensures 0 <= \result < end;
    ensures \result == 0 || ((unsigned char)data[\result] & 192) != 128;
    ensures \forall integer j; \result < j < end ==> ((unsigned char)data[j] & 192) == 128;
*/
static inline int
utf8_previous_offset(const char *data, int end)
{
	int			offset = end - 1;

	/*@ loop invariant 0 <= offset < end;
	    loop invariant \forall integer j; offset < j < end ==> ((unsigned char)data[j] & 192) == 128;
	    loop assigns offset;
	    loop variant offset;
	*/
	while (offset > 0 && (((unsigned char) data[offset]) & 0xc0) == 0x80)
		offset--;
	return offset;
}

/* Search explicit trim characters. Return the first matching offset or
 * -1. Equality uses bytes, including any embedded U+0000. */
// codeql[cpp/commented-out-code]
/*@ requires ch_len > 0 && \valid_read(ch+(0..ch_len-1));
    requires trim_len >= 0 && \valid_read(trim_chars+(0..trim_len-1));
    assigns \nothing;
    ensures -1 <= \result < trim_len;
    ensures \result >= 0 ==> \result + ch_len <= trim_len;
    ensures \result >= 0 ==> (\forall integer i; 0 <= i < ch_len ==>
        trim_chars[\result+i] == ch[i]);
    ensures trim_len < ch_len ==> \result == -1;
    ensures ch_len == 1 && (\forall integer j; 0 <= j < trim_len ==> 0 <= trim_chars[j] <= 127) ==>
        (\forall integer j; 0 <= j < (\result < 0 ? trim_len : \result) ==> trim_chars[j] != ch[0]);
*/
static inline int
utf8_trim_offset(const char *ch, int ch_len, const char *trim_chars, int trim_len)
{
	/*@ loop invariant 0 <= off <= trim_len;
	    loop invariant ch_len == 1 && (\forall integer j; 0 <= j < trim_len ==> 0 <= trim_chars[j] <= 127) ==>
	        (\forall integer j; 0 <= j < off ==> trim_chars[j] != ch[0]);
	    loop assigns off;
	    loop variant trim_len-off;
	*/
	for (int off = 0; off < trim_len;)
	{
		int			w = utf8_character_span(GQL_UTF8_WIDTH(trim_chars + off), trim_len - off);

		if (w == ch_len && GQL_UTF8_COMPARE(trim_chars + off, ch, ch_len) == 0)
			return off;
		off += w;
	}
	return -1;
}

// codeql[cpp/commented-out-code]
/*@ requires ch_len > 0 && \valid_read(ch+(0..ch_len-1));
    requires trim_chars != \null ==> trim_len >= 0 && \valid_read(trim_chars+(0..trim_len-1));
    assigns \nothing;
    ensures trim_chars == \null ==> (\result <==> ch_len == 1 && ch[0] == 32);
    ensures trim_chars != \null && trim_len < ch_len ==> !\result;
    ensures trim_chars != \null && ch_len == 1 &&
        (\forall integer j; 0 <= j < trim_len ==> 0 <= trim_chars[j] <= 127) ==>
        (!\result ==> (\forall integer j; 0 <= j < trim_len ==> trim_chars[j] != ch[0]));
*/
static inline bool
utf8_char_in_trim_set(const char *ch, int ch_len, const char *trim_chars, int trim_len)
{
	if (trim_chars == NULL)
		return ch_len == 1 && ch[0] == ' ';
	return utf8_trim_offset(ch, ch_len, trim_chars, trim_len) >= 0;
}

#ifndef __FRAMAC__
#undef GQL_UTF8_WIDTH
#undef GQL_UTF8_COMPARE
#endif

#endif
