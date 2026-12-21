/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_FAST_NATIVE_NODE_H
#define PG_GQL_FAST_NATIVE_NODE_H

/*@ logic integer native_node_labels_offset(integer kind) =
      kind == GQL_NODE_RECORD_V5 ? 25 : 9;
    predicate native_node_decodable{L}(HeapTuple tuple) =
      native_edge_label_carrier(tuple) &&
      (\let data = native_edge_heap_bytes(tuple) + tuple->t_data->t_hoff;
       \let size = tuple->t_len - tuple->t_data->t_hoff;
       native_edge_has_label(data, size, native_node_labels_offset((uint8) data[0])) &&
       1 <= native_edge_be64(data + 1) <= PG_INT64_MAX);
*/

/*@ requires \valid_read(tuple) && \valid_read(tuple->t_data);
    requires \valid_read(native_edge_heap_bytes(tuple) + (0 .. tuple->t_len - 1));
    requires \valid(id_out) && \valid(labels_out);
    requires \separated(id_out, labels_out, tuple, tuple->t_data);
    requires \separated(id_out, native_edge_heap_bytes(tuple) + (0 .. tuple->t_len - 1));
    requires \separated(labels_out, native_edge_heap_bytes(tuple) + (0 .. tuple->t_len - 1));
    assigns *id_out, labels_out->datum_size, labels_out->size;
    assigns labels_out->datum, labels_out->data \from GQL_NATIVE_HEAP_BYTES(tuple),
              tuple->t_len, tuple->t_data->t_hoff, tuple->t_data->t_infomask2,
              GQL_NATIVE_HEAP_BYTES(tuple)[0 .. tuple->t_len - 1];
    ensures \result != 0 ==> native_node_decodable{Pre}(tuple);
    ensures native_node_decodable{Pre}(tuple) ==> \result != 0;
    ensures \result != 0 ==>
       *id_out == native_edge_be64{Pre}(native_edge_heap_bytes{Pre}(tuple) + \old(tuple->t_data->t_hoff) + 1);
    ensures \result != 0 ==>
       (\let data = native_edge_heap_bytes{Pre}(tuple) + \old(tuple->t_data->t_hoff);
        labels_out->datum == data + native_node_labels_offset((uint8) \at(data[0], Pre)));
    ensures \result != 0 ==> labels_out->datum_size == native_edge_short_size((uint8) labels_out->datum[0]);
    ensures \result != 0 ==> labels_out->data == labels_out->datum + VARHDRSZ_SHORT;
    ensures \result != 0 ==> labels_out->size == labels_out->datum_size - VARHDRSZ_SHORT;
    ensures \result != 0 ==> 1 <= labels_out->size <= 126;
    ensures \result != 0 ==> \valid_read(labels_out->data + (0 .. labels_out->size - 1));
    behavior rejected:
      assumes !native_node_decodable(tuple);
      assigns \nothing;
*/
static inline bool
fast_native_node_header(HeapTuple tuple, int64 *id_out, GqlRecordBytes *labels_out)
{
	Size		header = tuple->t_data->t_hoff;
	const char *data;
	Size		size;
	uint8		kind;
	Size		labels_off;
	uint64		id_bits;
	const char *lcursor;
	Size		lsize;

	if (unlikely(!(tuple->t_data->t_infomask2 & GQL_NATIVE_TUPLE) ||
				 header != MAXALIGN(SizeofHeapTupleHeader) ||
				 header >= tuple->t_len))
		return false;
	data = GQL_NATIVE_HEAP_BYTES(tuple) + header;
	size = tuple->t_len - header;
	kind = (uint8) data[0];
	labels_off = kind == GQL_NODE_RECORD_V5 ? 25 : 9;
	if (unlikely(size <= labels_off || !VARATT_IS_1B(data + labels_off) ||
				 VARATT_IS_1B_E(data + labels_off)))
		return false;
	lcursor = data + labels_off;
	lsize = VARSIZE_1B(lcursor);
	if (unlikely(lsize <= VARHDRSZ_SHORT || labels_off + lsize >= size))
		return false;
	/*@ assert 9 <= labels_off < size; */
	/*@ assert \valid_read(data + (1 .. 8)); */
	/*@ assert native_edge_has_label(data,size,labels_off); */
	memcpy(&id_bits, data + 1, sizeof(uint64));
	/*@ assert native_memory_word(id_bits) == native_edge_be64(data + 1); */
	id_bits = pg_ntoh64(id_bits);
	/*@ assert id_bits == native_edge_be64(data + 1); */
	if (unlikely(id_bits == 0 || id_bits > PG_INT64_MAX))
		return false;
	/*@ assert native_node_decodable{Pre}(tuple); */
	*id_out = (int64) id_bits;
	labels_out->datum = lcursor;
	labels_out->datum_size = lsize;
	labels_out->data = lcursor + VARHDRSZ_SHORT;
	labels_out->size = lsize - VARHDRSZ_SHORT;
	return true;
}

#endif /* PG_GQL_FAST_NATIVE_NODE_H */
