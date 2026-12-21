/* SPDX-License-Identifier: MIT */

/*@ logic integer numeric_ascii_digit(integer c) =
      48 <= c <= 57 ? c - 48 :
      65 <= c <= 70 ? c - 55 :
      97 <= c <= 102 ? c - 87 : 16;
    logic integer numeric_utf8_byte{L}(char *s, integer i) = (unsigned char) s[i];
    logic integer numeric_utf8_width{L}(char *s) =
      numeric_utf8_byte(s,0) < 224 ? 2 : numeric_utf8_byte(s,0) < 240 ? 3 : 4;
    logic integer numeric_utf8_scalar{L}(char *s) =
      numeric_utf8_width(s) == 2 ?
        64 * (numeric_utf8_byte(s,0) - 192) + numeric_utf8_byte(s,1) - 128 :
      numeric_utf8_width(s) == 3 ?
        4096 * (numeric_utf8_byte(s,0) - 224) +
        64 * (numeric_utf8_byte(s,1) - 128) + numeric_utf8_byte(s,2) - 128 :
        262144 * (numeric_utf8_byte(s,0) - 240) +
        4096 * (numeric_utf8_byte(s,1) - 128) +
        64 * (numeric_utf8_byte(s,2) - 128) + numeric_utf8_byte(s,3) - 128;
    predicate numeric_utf8_prefix{L}(char *s) =
      \valid_read(s) && 194 <= numeric_utf8_byte(s,0) <= 244 &&
      \valid_read(s+(0..numeric_utf8_width(s)-1)) &&
      (\forall integer i; 1 <= i < numeric_utf8_width(s) ==> 128 <= numeric_utf8_byte(s,i) <= 191) &&
      (numeric_utf8_width(s) == 3 ==> 2048 <= numeric_utf8_scalar(s)) &&
      (numeric_utf8_width(s) == 4 ==> 65536 <= numeric_utf8_scalar(s)) &&
      !(55296 <= numeric_utf8_scalar(s) <= 57343) &&
      numeric_utf8_scalar(s) <= 1114111;
    predicate numeric_uses_utf8{L}(char *s, integer base, boolean utf8) =
      base == 10 && utf8 && numeric_utf8_byte(s,0) >= 128;
*/

/*@ axiomatic NumericUnicodeCategory {
      predicate numeric_unicode_decimal(integer scalar);
    }
*/

/* Character category equality and UTF-8 decoding are PostgreSQL
 * observations. For the UTF-8 branch the caller supplies a validated
 * scalar prefix; for other branches a single byte suffices. */
enum {PG_U_DECIMAL_NUMBER = 1};
/*@ requires numeric_utf8_prefix(s);
    assigns \result \from s[0 .. numeric_utf8_width(s)-1];
    ensures \result == numeric_utf8_scalar(s);
*/
extern uint32 wp_numeric_utf8_to_unicode(const char *s);
/*@ requires numeric_utf8_prefix(s);
    assigns \result \from s[0];
    ensures \result == numeric_utf8_width(s);
*/
extern int wp_numeric_utf8_width(const char *s);
/*@ assigns \nothing;
    ensures \result == PG_U_DECIMAL_NUMBER <==> numeric_unicode_decimal(scalar);
*/
extern int wp_numeric_unicode_category(uint32 scalar);
#define utf8_to_unicode(s) wp_numeric_utf8_to_unicode((const char *) (s))
#define pg_utf_mblen(s) wp_numeric_utf8_width((const char *) (s))
#define unicode_category wp_numeric_unicode_category
#include "../../src/query/number_digit_width.h"
#undef unicode_category
#undef pg_utf_mblen
#undef utf8_to_unicode
