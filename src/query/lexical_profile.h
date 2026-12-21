/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_LEXICAL_PROFILE_H
#define PG_GQL_LEXICAL_PROFILE_H

#include <stdbool.h>
#include <stdint.h>

/* §21.3 SR 1–2. The non-ASCII path uses versioned XID tables. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> 65 <= c <= 90 || 97 <= c <= 122 || c == 95 || (!start && 48 <= c <= 57); // @{
*/
static inline bool
ascii_identifier_byte(uint8_t c, bool start)
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		c == '_' || (!start && c >= '0' && c <= '9');
}

/* SR 6. White_Space in the ASCII range. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> 9 <= c <= 13 || c == 32; // @{
*/
static inline bool
ascii_separator_byte(uint8_t c)
{
	return c == ' ' || (c >= '\t' && c <= '\r');
}

/* SR 8. These two ranges exclude the directional marks. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> 8234 <= cp <= 8238 || 8294 <= cp <= 8297; // @{
*/
static inline bool
bidi_control(uint32_t cp)
{
	return (cp >= 0x202a && cp <= 0x202e) || (cp >= 0x2066 && cp <= 0x2069);
}

/* SR 12. Either byte ends a line. CRLF is consumed as whitespace. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> c == 10 || c == 13; // @{
*/
static inline bool
newline_byte(uint8_t c)
{
	return c == '\n' || c == '\r';
}

/* SR 17, 25. The ASCII branch of case-normalization is locale independent. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures 97 <= c <= 122 ==> \result == c - 32; // @{
    ensures !(97 <= c <= 122) ==> \result == c; // @{
    ensures c < 128 ==> \result < 128; // @{
*/
static inline uint8_t
keyword_upper_byte(uint8_t c)
{
	return (c >= 'a' && c <= 'z') ? c - 'a' + 'A' : c;
}

/* §21.2. Raw characters are checked before interpreting escapes.
 * The server supplies the version-specific Unicode properties. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> unassigned || (control && !space) || // @{
        (8234 <= cp <= 8238) || (8294 <= cp <= 8297); // @{
*/
static inline bool
needs_quoted_escape(uint32_t cp, bool unassigned, bool control, bool space)
{
	return unassigned || bidi_control(cp) || (control && !space);
}

/* Zero denotes an invalid short escape. Unicode escapes use a separate
 * path so their decoded U+0000 is ordinary string data. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures c == 92 || c == 39 || c == 34 || c == 96 ==> \result == c; // @{
    ensures c == 116 ==> \result == 9; // @{
    ensures c == 98 ==> \result == 8; // @{
    ensures c == 110 ==> \result == 10; // @{
    ensures c == 114 ==> \result == 13; // @{
    ensures c == 102 ==> \result == 12; // @{
    ensures \result == 0 <==> c != 92 && c != 39 && c != 34 && c != 96 && // @{
        c != 116 && c != 98 && c != 110 && c != 114 && c != 102; // @{
*/
static inline char
quoted_short_escape(char c)
{
	switch (c)
	{
		case '\\':
		case '\'':
		case '"':
		case '`':
			return c;
		case 't':
			return '\t';
		case 'b':
			return '\b';
		case 'n':
			return '\n';
		case 'r':
			return '\r';
		case 'f':
			return '\f';
		default:
			return 0;
	}
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result == 4 <==> c == 117; // @{
    ensures \result == 6 <==> c == 85; // @{
    ensures \result == 0 <==> c != 117 && c != 85; // @{
*/
static inline int
unicode_escape_width(char c)
{
	return c == 'u' ? 4 : c == 'U' ? 6 : 0;
}

/* At most five hexadecimal digits precede the last one. */
// codeql[cpp/commented-out-code]
/*@ requires prefix < 1048576 && 0 <= hex < 16; // @{
    assigns \nothing; // @{
    ensures \result == 16 * prefix + hex; // @{
    ensures 0 <= \result < 16777216; // @{
*/
static inline uint32_t
unicode_escape_step(uint32_t prefix, int hex)
{
	return prefix * 16 + hex;
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> cp < 55296 || 57344 <= cp <= 1114111; // @{
*/
static inline bool
unicode_escape_scalar(uint32_t cp)
{
	return cp <= 0x10ffff && (cp < 0xd800 || cp > 0xdfff);
}

#endif
