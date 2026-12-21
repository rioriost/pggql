/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_ELEMENT_REFERENCE_WRITE_H
#define PG_GQL_ELEMENT_REFERENCE_WRITE_H

#ifndef GQL_STORE_REFERENCE_WORD64
#define GQL_STORE_REFERENCE_WORD64(dst, src) memcpy((dst), (src), sizeof(uint64))
#endif
#ifndef GQL_STORE_REFERENCE_WORD32
#define GQL_STORE_REFERENCE_WORD32(dst, src) memcpy((dst), (src), sizeof(uint32))
#endif
#ifndef GQL_STORE_REFERENCE_UUID
#define GQL_STORE_REFERENCE_UUID(dst, src) memcpy((dst), (src)->data, UUID_LEN)
#endif

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(reference) && \valid(data + (0 .. GQL_REFERENCE_BYTES - 1)); // @{
    requires \separated(reference, data + (0 .. GQL_REFERENCE_BYTES - 1)); // @{
    assigns data[0 .. GQL_REFERENCE_BYTES - 1] \from *reference; // @{
    ensures data[0] == (reference->node ? GQL_REQUEST_NODE : GQL_REQUEST_EDGE); // @{
    ensures native_edge_be64(data + 1) == reference->system; // @{
    ensures reference_be32(data + 9) == reference->database; // @{
    ensures reference_be32(data + 13) == reference->graph; // @{
    ensures native_edge_be64(data + 17) == (uint64) reference->id; // @{
    ensures \forall integer i; 0 <= i < UUID_LEN ==> (uint8) data[25 + i] == reference->incarnation.data[i]; // @{
*/
static void
gql_write_element_reference(char *data, const GqlElementReference *reference)
{
	uint64		system = pg_hton64(reference->system);
	uint32		database = pg_hton32(reference->database);
	uint32		graph = pg_hton32(reference->graph);
	uint64		id = pg_hton64(reference->id);

	data[0] = reference->node ? GQL_REQUEST_NODE : GQL_REQUEST_EDGE;
	GQL_STORE_REFERENCE_WORD64(data + 1, &system);
	GQL_STORE_REFERENCE_WORD32(data + 9, &database);
	GQL_STORE_REFERENCE_WORD32(data + 13, &graph);
	GQL_STORE_REFERENCE_WORD64(data + 17, &id);
	GQL_STORE_REFERENCE_UUID(data + 25, &reference->incarnation);
}

#endif /* PG_GQL_ELEMENT_REFERENCE_WRITE_H */
