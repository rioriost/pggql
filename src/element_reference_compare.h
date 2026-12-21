/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ELEMENT_REFERENCE_COMPARE_H
#define PG_GQL_ELEMENT_REFERENCE_COMPARE_H

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(a) && \valid_read(b); // @{
    requires \valid_read(&a->data) && \valid_read(&b->data); // @{
    requires \valid_read(a->data) && \valid_read(b->data); // @{
    requires reference_header(a) && reference_header(b); // @{
    requires \valid_read(a->data + (0 .. GQL_REFERENCE_BYTES - 1)) &&
             \valid_read(b->data + (0 .. GQL_REFERENCE_BYTES - 1)); // @{
    requires reference_ids(a->data) && reference_ids(b->data); // @{
    requires a->data[0] == b->data[0]; // @{
    assigns \nothing; // @{
    ensures \result == 0 <==> same_reference_bytes(a->data,b->data,GQL_REFERENCE_BYTES); // @{
    ensures \result < 0 <==> reference_bytes_before(a->data,b->data,GQL_REFERENCE_BYTES); // @{
    ensures \result > 0 <==> reference_bytes_before(b->data,a->data,GQL_REFERENCE_BYTES); // @{
*/
int
gql_compare_element_references(const bytea *a, const bytea *b)
{
	GqlElementReference ref;

	if (!gql_element_reference_view(a, &ref) || !gql_element_reference_view(b, &ref) ||
		*VARDATA_ANY(a) != *VARDATA_ANY(b))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL reference comparison requires two element references of the same kind")));
	return memcmp(VARDATA_ANY(a), VARDATA_ANY(b), GQL_REFERENCE_BYTES);
}

#endif /* PG_GQL_ELEMENT_REFERENCE_COMPARE_H */
