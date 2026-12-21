/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_NUMBER_DIGIT_WIDTH_H
#define PG_GQL_NUMBER_DIGIT_WIDTH_H

/* PostgreSQL text in the UTF-8 branch already has a valid encoding.
 * ASCII and the terminating NUL require only one readable byte. */
/*@ requires \valid_read(str);
    requires base == 2 || base == 8 || base == 10 || base == 16;
    requires numeric_uses_utf8(str,base,utf8 != 0) ==> numeric_utf8_prefix(str);
    assigns \nothing;
    ensures numeric_ascii_digit(str[0]) < base ==> \result == 1;
    ensures numeric_ascii_digit(str[0]) >= base && numeric_uses_utf8(str,base,utf8 != 0) &&
            numeric_unicode_decimal(numeric_utf8_scalar(str)) ==> \result == numeric_utf8_width(str);
    ensures numeric_ascii_digit(str[0]) >= base &&
            !(numeric_uses_utf8(str,base,utf8 != 0) && numeric_unicode_decimal(numeric_utf8_scalar(str))) ==>
            \result == 0;
*/
static int
number_digit_width(const char *str, int base, bool utf8)
{
	if (integer_digit(*str) < base)
		return 1;
	if (base == 10 && utf8 && (unsigned char) *str >= 0x80 &&
		unicode_category(utf8_to_unicode((const unsigned char *) str)) == PG_U_DECIMAL_NUMBER)
		return pg_utf_mblen((const unsigned char *) str);
	return 0;
}

#endif /* PG_GQL_NUMBER_DIGIT_WIDTH_H */
