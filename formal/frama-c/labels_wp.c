/* SPDX-License-Identifier: MIT */

/* The caller supplies valid encoded input. We rely on the server's
 * character count. The decoder accepts a char pointer in this model.
 * Decoding and category lookup are abstract, with distinct placeholders
 * for the server's category codes. */
#include <stdbool.h>
#define MAX_MULTIBYTE_CHAR_LEN 4
#define PG_UTF8 6
typedef int pg_unicode_category;
enum
{
	PG_U_CONTROL, PG_U_FORMAT, PG_U_UNASSIGNED, PG_U_SURROGATE,
	PG_U_LINE_SEPARATOR, PG_U_PARAGRAPH_SEPARATOR, PG_U_SPACE_SEPARATOR
};

/*@ axiomatic IdentifierEncoding {
      logic integer name_length{L}(char *s, integer n) reads s[0..n-1];
    }
*/
/*@ requires n > 0 && \valid_read(name+(0..n-1));
    assigns \result \from n, name[0..n-1];
    ensures \result == name_length(name,n);
*/
extern int pg_mbstrlen_with_len(const char *name, int n);

/*@ requires \valid_read(s);
    assigns \nothing;
*/
extern int pg_encoding_mblen(int enc, const char *s);

/*@ requires \valid_read(s);
    assigns \nothing;
*/
extern unsigned int GQL_IDENTIFIER_CODEPOINT(const char *s);

/*@ assigns \nothing; */
extern pg_unicode_category unicode_category(unsigned int cp);
#include "../../src/labels.h"

#include <stddef.h>
typedef size_t Size;
/*@ assigns \nothing; */
extern int GetDatabaseEncoding(void);
#include "../../src/storage_domain.h"
