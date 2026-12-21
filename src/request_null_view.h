/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_REQUEST_NULL_VIEW_H
#define PG_GQL_REQUEST_NULL_VIEW_H

/* The server supplies the readable payload of a detoasted bytea. */
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(frame) && \valid_read(null_view_data(frame)+(0..null_view_size(frame)-1)); // @{
    requires \valid(kind) && \valid(scale); // @{
    requires \separated(kind,scale,frame,null_view_data(frame)+(0..null_view_size(frame)-1)); // @{
    assigns *kind,*scale; // @{
    ensures \result <==> null_view_size(frame) == 4 && null_view_data(frame)[0] == GQL_REQUEST_NULL &&
        request_type(null_view_data(frame)[1],256*null_view_data(frame)[2]+null_view_data(frame)[3]); // @{
    ensures \result ==> *kind == null_view_data(frame)[1] &&
        *scale == 256*null_view_data(frame)[2]+null_view_data(frame)[3]; // @{
    ensures !\result ==> *kind == \old(*kind) && *scale == \old(*scale); // @{
*/
bool
gql_request_null_view(const bytea *frame, uint8 *kind, int *scale)
{
	const unsigned char *data = (const unsigned char *) VARDATA_ANY(frame);

	return request_null_payload(data, VARSIZE_ANY_EXHDR(frame), kind, scale);
}

#endif
