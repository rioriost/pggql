/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_STORAGE_DOMAIN_H
#define PG_GQL_STORAGE_DOMAIN_H

/* Label lengths come from a PostgreSQL varlena. Strict names also
 * reject controls. Non-strict names still observe the length bounds. */
// codeql[cpp/commented-out-code]
/*@ requires size <= 2147483647 && \valid_read(name+(0..size-1)); // @{
    assigns \nothing; // @{
    ensures \result ==> 0 < size < GQL_IDENTIFIER_BUFSIZE; // @{
    ensures \result && size > GQL_MAX_IDENTIFIER_CHARS ==>
            name_length(name,size) <= GQL_MAX_IDENTIFIER_CHARS; // @{
    ensures !strict_names ==> (\result <==> 0 < size < GQL_IDENTIFIER_BUFSIZE &&
            (size <= GQL_MAX_IDENTIFIER_CHARS || name_length(name,size) <= GQL_MAX_IDENTIFIER_CHARS)); // @{
    ensures strict_names && size > 0 && name[0] == 1 ==> !\result; // @{
    ensures strict_names && 0 < size <= GQL_MAX_IDENTIFIER_CHARS && gql_ascii_name(name,size)
            && \result ==>
        (\forall integer j; 0 <= j < size ==> 32 <= (unsigned char)name[j] < 127); // @{
    ensures strict_names && 0 < size <= GQL_MAX_IDENTIFIER_CHARS && gql_printable_name(name,size)
            ==> \result; // @{
*/
static inline bool
valid_label_name(const char *name, Size size, bool strict_names)
{
	/*@ assert (int)size == size; */
	return size > 0 && !gql_identifier_too_long(name, size) &&
		(!strict_names || !gql_identifier_has_forbidden_chars(name, size, GetDatabaseEncoding()));
}

/* Reader ACLs cover graph metadata and the two element tables. */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures \result <==> index == 0 || index == 2 || index == 3; // @{
*/
static inline bool
graph_table_requires_select(int index)
{
	return index == 0 || index == 2 || index == 3;
}

#endif
