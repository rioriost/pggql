/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ELEMENT_REFERENCE_VIEW_H
#define PG_GQL_ELEMENT_REFERENCE_VIEW_H

/* The typed proof adapters model libc's byte copies to host word
 * objects separately from the network-to-host integer conversions. */
#ifndef GQL_COPY_REFERENCE_WORD64
#define GQL_COPY_REFERENCE_WORD64(dst, src) memcpy(dst, src, sizeof(uint64))
#endif
#ifndef GQL_COPY_REFERENCE_WORD32
#define GQL_COPY_REFERENCE_WORD32(dst, src) memcpy(dst, src, sizeof(uint32))
#endif
#ifndef GQL_COPY_REFERENCE_UUID
#define GQL_COPY_REFERENCE_UUID(dst, src) memcpy((dst)->data, src, UUID_LEN)
#endif

/* A detoasted bytea supplies the readable frame payload. */
// codeql[cpp/commented-out-code]
/*@ predicate reference_header{L}(bytea *frame) =
      frame->size == GQL_REFERENCE_BYTES &&
      (frame->data[0] == GQL_REQUEST_NODE ||
       frame->data[0] == GQL_REQUEST_EDGE); // @{
    predicate reference_ids{L}(char *data) =
      native_edge_be64(data + 1) != 0 && reference_be32(data + 9) != 0 &&
      reference_be32(data + 13) != 0 && 1 <= native_edge_be64(data + 17) <= PG_INT64_MAX; // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(frame) && \valid(reference); // @{
    requires frame->size == GQL_REFERENCE_BYTES ==>
      \valid_read(frame->data + (0 .. GQL_REFERENCE_BYTES - 1)); // @{
    requires \separated(frame,reference); // @{
    requires frame->size == GQL_REFERENCE_BYTES ==>
      \separated(reference,frame->data + (0 .. GQL_REFERENCE_BYTES - 1)); // @{
    assigns *reference; // @{
    ensures \result ==> reference_header(frame); // @{
    ensures \result ==> reference_ids(frame->data); // @{
    ensures reference_header(frame) && reference_ids(frame->data) ==> \result; // @{
    ensures reference_header(frame) ==> reference->system == native_edge_be64(frame->data + 1); // @{
    ensures reference_header(frame) ==> reference->database == reference_be32(frame->data + 9); // @{
    ensures reference_header(frame) ==> reference->graph == reference_be32(frame->data + 13); // @{
    ensures \result ==> reference->id == native_edge_be64(frame->data + 17); // @{
    ensures \result ==> (reference->node <==> frame->data[0] == GQL_REQUEST_NODE); // @{
    ensures \result ==> (\forall integer i; 0 <= i < UUID_LEN ==>
      reference->incarnation.data[i] == (uint8) frame->data[25 + i]); // @{
    behavior bad_header:
      assumes !reference_header(frame); // @{
      assigns \nothing; // @{
    behavior bad_ids:
      assumes reference_header(frame) && !reference_ids(frame->data); // @{
      assigns reference->system,reference->database,reference->graph; // @{
*/
bool
gql_element_reference_view(const bytea *frame, GqlElementReference *reference)
{
	const char *data = VARDATA_ANY(frame);
	uint64		system;
	uint32		database;
	uint32		graph;
	uint64		id;

	if (VARSIZE_ANY_EXHDR(frame) != GQL_REFERENCE_BYTES ||
		(*data != GQL_REQUEST_NODE && *data != GQL_REQUEST_EDGE))
		return false;
	GQL_COPY_REFERENCE_WORD64(&system, data + 1);
	GQL_COPY_REFERENCE_WORD32(&database, data + 9);
	GQL_COPY_REFERENCE_WORD32(&graph, data + 13);
	GQL_COPY_REFERENCE_WORD64(&id, data + 17);
	reference->system = pg_ntoh64(system);
	reference->database = pg_ntoh32(database);
	reference->graph = pg_ntoh32(graph);
	id = pg_ntoh64(id);
	if (reference->system == 0 || !OidIsValid(reference->database) ||
		!OidIsValid(reference->graph) || id == 0 || id > PG_INT64_MAX)
		return false;
	reference->id = (int64) id;
	reference->node = *data == GQL_REQUEST_NODE;
	GQL_COPY_REFERENCE_UUID(&reference->incarnation, data + 25);
	return true;
}

#undef GQL_COPY_REFERENCE_WORD64
#undef GQL_COPY_REFERENCE_WORD32
#undef GQL_COPY_REFERENCE_UUID

#endif /* PG_GQL_ELEMENT_REFERENCE_VIEW_H */
