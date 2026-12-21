/* SPDX-License-Identifier: MIT */

typedef struct WpPropertyMapFrame
{
	const char *data;
	Size		size;
} WpPropertyMapFrame;

/* The server provides the detoasted UTF-8 frame and its readable span. */
#define VARDATA_ANY(frame) ((frame)->data)
#define VARSIZE_ANY_EXHDR(frame) ((frame)->size)
#define GetDatabaseEncoding() PG_UTF8
#define PG_UTF8 6
#define GQL_MAX_IDENTIFIER_CHARS 127

/* One observation of the standard byte-prefix comparison, UTF-8
 * character count, Unicode name filter, and ordered-frame position.
 * The local contracts relate each observation to the inspected input. */
/*@ axiomatic PropertyLookup {
      logic integer property_name_prefix(char *a, char *b, integer size);
      predicate property_name_has_nul(char *name, integer size);
      logic integer property_name_characters(char *name, integer size);
      predicate property_name_forbidden(char *name, integer size);
      logic integer property_lookup_location(char *data, integer size, char *name, integer length);
      logic integer property_lookup_order_at(char *data, integer size, char *name, integer length, integer index);
      logic char *property_lookup_observed_name(char *data, integer size, integer index);
      logic integer property_lookup_observed_name_size(char *data, integer size, integer index);
      logic char *property_lookup_observed_value(char *data, integer size, integer index);
      logic integer property_lookup_observed_value_size(char *data, integer size, integer index);
    }
*/

/*@ requires size > 0 && \valid_read(a + (0 .. size - 1)) && \valid_read(b + (0 .. size - 1));
    assigns \nothing;
    ensures \result == property_name_prefix(a,b,size);
*/
extern int wp_property_memcmp(const char *a, const char *b, Size size);

/*@ requires byte == 0 && size > 0 && \valid_read(name + (0 .. size - 1));
    assigns \result \from name, name[0 .. size - 1], size, byte;
    ensures (\result != \null) <==> property_name_has_nul(name,size);
    ensures !property_name_has_nul(name,size) <==> (\forall integer i; 0 <= i < size ==> name[i] != 0);
*/
extern const char *wp_property_memchr(const char *name, int byte, Size size);

/*@ requires \valid_read(name + (0 .. size - 1));
    assigns \nothing;
    ensures \result == property_name_characters(name,size);
*/
extern int wp_property_characters(const char *name, Size size);

/*@ requires encoding == PG_UTF8 && \valid_read(name + (0 .. size - 1));
    assigns \nothing;
    ensures \result <==> property_name_forbidden(name,size);
*/
extern bool wp_property_forbidden(const char *name, Size size, int encoding);

/* PostgreSQL reports an error through its nonreturning exception path. */
/*@ assigns \nothing;
    ensures \false;
*/
extern void wp_property_error(void);

/* No malformed entry is selected from a validated frame. */
/*@ requires \false;
    assigns \nothing;
    ensures \false;
*/
extern void invalid_property_map(void);

#define memcmp wp_property_memcmp
#define memchr wp_property_memchr
#define gql_property_string_length wp_property_characters
#define gql_identifier_has_forbidden_chars wp_property_forbidden
#define GQL_MAP_NAME_ARG(type) type
#include "../../src/property_names.h"
#undef memcmp
#undef memchr
#undef gql_property_string_length
#undef gql_identifier_has_forbidden_chars

#define bytea WpPropertyMapFrame
#define ereport(...) wp_property_error()
#include "../../src/property_lookup.h"
#undef ereport
#undef bytea
#undef VARDATA_ANY
#undef VARSIZE_ANY_EXHDR
#undef GetDatabaseEncoding
#undef PG_UTF8
#undef GQL_MAX_IDENTIFIER_CHARS
