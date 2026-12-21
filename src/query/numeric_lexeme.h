/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_NUMERIC_LEXEME_H
#define PG_GQL_NUMERIC_LEXEME_H

#include <stdbool.h>

/* Specify ASCII byte values independently of the C character literals.
 * Unicode decimal digits go through number_digit_width in the parser. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> 48 <= c <= 57; // @{
*/
static bool
digit(char c)
{
	return c >= '0' && c <= '9';
}

// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures 0 <= \result <= 16; // @{
    ensures 48 <= c <= 57 ==> \result == c - 48; // @{
    ensures 65 <= c <= 70 ==> \result == c - 55; // @{
    ensures 97 <= c <= 102 ==> \result == c - 87; // @{
    ensures \result == 16 <==> !(48 <= c <= 57 || 65 <= c <= 70 || 97 <= c <= 102); // @{
*/
static int
integer_digit(char c)
{
	if (digit(c))
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return 16;
}

/* The lexer can pass a pointer to the final NUL. A second byte is
 * required only after a leading ASCII zero. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(str); // @{
    requires str[0] == 48 ==> \valid_read(str + 1); // @{
    assigns \nothing; // @{
    ensures \result == 2 || \result == 8 || \result == 10 || \result == 16; // @{
    ensures \result == 2 <==> str[0] == 48 && str[1] == 98; // @{
    ensures \result == 8 <==> str[0] == 48 && str[1] == 111; // @{
    ensures \result == 16 <==> str[0] == 48 && str[1] == 120; // @{
    ensures \result == 10 <==> str[0] != 48 || (str[1] != 98 && str[1] != 111 && str[1] != 120); // @{
*/
static int
integer_base(const char *str)
{
	if (str[0] == '0')
	{
		switch (str[1])
		{
			case 'x':
				return 16;
			case 'o':
				return 8;
			case 'b':
				return 2;
		}
	}
	return 10;
}

#endif
