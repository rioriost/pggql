/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_FAST_NATIVE_EDGE_H
#define PG_GQL_FAST_NATIVE_EDGE_H

#ifndef __FRAMAC__
#define GQL_NATIVE_HEAP_BYTES(tuple) ((const char *) (tuple)->t_data)
#endif

/*@ logic integer native_edge_label_offset(integer kind) =
      kind == GQL_EDGE_RECORD_V5 ? 42 : kind == GQL_EDGE_RECORD_V4 ? 26 : 25;
    logic integer native_edge_short_size(integer header) = header >> 1;
    predicate native_edge_has_label{L}(char *data, integer size, integer offset) =
      size > offset && ((uint8) data[offset] & 1) != 0 &&
      native_edge_short_size((uint8) data[offset]) > VARHDRSZ_SHORT &&
      offset + native_edge_short_size((uint8) data[offset]) < size;
    predicate native_edge_label_carrier{L}(HeapTuple tuple) =
      (tuple->t_data->t_infomask2 & GQL_NATIVE_TUPLE) != 0 &&
      tuple->t_data->t_hoff == MAXALIGN(SizeofHeapTupleHeader) &&
      tuple->t_data->t_hoff < tuple->t_len;
*/

/* The byte encoding in this contract is for a little-endian PostgreSQL host. */
/*@ requires \valid_read(tuple) && \valid_read(tuple->t_data);
    requires \valid_read(native_edge_heap_bytes(tuple) + (0 .. tuple->t_len - 1));
    requires \valid(data_out) && \valid(label_ptr_out) && \valid(label_len_out);
    requires \separated(data_out, label_ptr_out, label_len_out, tuple, tuple->t_data);
    requires \separated(data_out, native_edge_heap_bytes(tuple) + (0 .. tuple->t_len - 1));
    requires \separated(label_ptr_out, native_edge_heap_bytes(tuple) + (0 .. tuple->t_len - 1));
    requires \separated(label_len_out, native_edge_heap_bytes(tuple) + (0 .. tuple->t_len - 1));
    assigns *data_out \from GQL_NATIVE_HEAP_BYTES(tuple), tuple->t_len,
                            tuple->t_data->t_hoff, tuple->t_data->t_infomask2,
                            GQL_NATIVE_HEAP_BYTES(tuple)[0 .. tuple->t_len - 1];
    assigns *label_ptr_out, *label_len_out \from GQL_NATIVE_HEAP_BYTES(tuple), tuple->t_len,
                                               tuple->t_data->t_hoff, tuple->t_data->t_infomask2,
                                               GQL_NATIVE_HEAP_BYTES(tuple)[0 .. tuple->t_len - 1];
    ensures \let data = native_edge_heap_bytes{Pre}(tuple) + \old(tuple->t_data->t_hoff);
            \let size = \old(tuple->t_len) - \old(tuple->t_data->t_hoff);
            \let offset = native_edge_label_offset((uint8) \at(data[0], Pre));
            (\result != 0) <==>
              (native_edge_label_carrier{Pre}(tuple) && native_edge_has_label{Pre}(data, size, offset));
    ensures \result != 0 ==>
              *data_out == native_edge_heap_bytes{Pre}(tuple) + \old(tuple->t_data->t_hoff);
    ensures \result != 0 ==>
              *label_ptr_out == *data_out + native_edge_label_offset((uint8) \at((*data_out)[0], Post))
                                         + VARHDRSZ_SHORT;
    ensures \result != 0 ==>
              *label_len_out == native_edge_short_size((uint8) (*label_ptr_out)[-VARHDRSZ_SHORT])
                                 - VARHDRSZ_SHORT;
    ensures \result != 0 ==> 1 <= *label_len_out <= 126;
    ensures \result != 0 ==> \valid_read(*label_ptr_out + (0 .. *label_len_out - 1));
    ensures \result != 0 ==> \valid_read(*data_out + (0 .. 24));
    behavior rejected:
      assumes !native_edge_label_carrier(tuple) ||
              (\let data = native_edge_heap_bytes(tuple) + tuple->t_data->t_hoff;
               !native_edge_has_label(data, tuple->t_len - tuple->t_data->t_hoff,
                                      native_edge_label_offset((uint8) data[0])));
      assigns \nothing;
*/
static inline bool
fast_native_edge_label(HeapTuple tuple, const char **data_out,
					   const char **label_ptr_out, Size *label_len_out)
{
	Size		header = tuple->t_data->t_hoff;
	const char *data;
	Size		size;
	uint8		kind;
	Size		label_off;
	const char *lcursor;
	Size		lsize;

	if (unlikely(!(tuple->t_data->t_infomask2 & GQL_NATIVE_TUPLE) ||
				 header != MAXALIGN(SizeofHeapTupleHeader) ||
				 header >= tuple->t_len))
		return false;
	data = GQL_NATIVE_HEAP_BYTES(tuple) + header;
	size = tuple->t_len - header;
	kind = (uint8) data[0];
	label_off = kind == GQL_EDGE_RECORD_V5 ? 42 :
		(kind == GQL_EDGE_RECORD_V4 ? 26 : 25);
	if (unlikely(size <= label_off || !VARATT_IS_1B(data + label_off) ||
				 VARATT_IS_1B_E(data + label_off)))
		return false;
	lcursor = data + label_off;
	lsize = VARSIZE_1B(lcursor);
	if (unlikely(lsize <= VARHDRSZ_SHORT || label_off + lsize >= size))
		return false;
	*data_out = data;
	*label_ptr_out = lcursor + VARHDRSZ_SHORT;
	*label_len_out = lsize - VARHDRSZ_SHORT;
	return true;
}

/*@ logic integer native_edge_be64{L}(char *p) =
      (uint8) p[0] * 72057594037927936 + (uint8) p[1] * 281474976710656 +
      (uint8) p[2] * 1099511627776 + (uint8) p[3] * 4294967296 +
      (uint8) p[4] * 16777216 + (uint8) p[5] * 65536 +
      (uint8) p[6] * 256 + (uint8) p[7];
*/

/*@ requires \valid_read(data + (0 .. 24));
    requires \valid(source_out) && \valid(target_out);
    requires \separated(source_out, target_out, data + (0 .. 24));
    requires 1 <= native_edge_be64(data + 9) <= INT64_MAX;
    requires 1 <= native_edge_be64(data + 17) <= INT64_MAX;
    assigns *source_out, *target_out;
    ensures *source_out == native_edge_be64{Pre}(data + 9);
    ensures *target_out == native_edge_be64{Pre}(data + 17);
*/
static inline void
fast_native_edge_endpoints(const char *data, int64 *source_out, int64 *target_out)
{
	uint64		sbits;
	uint64		tbits;

	memcpy(&sbits, data + 9, sizeof(uint64));
	memcpy(&tbits, data + 17, sizeof(uint64));
	*source_out = (int64) pg_ntoh64(sbits);
	*target_out = (int64) pg_ntoh64(tbits);
}

#endif /* PG_GQL_FAST_NATIVE_EDGE_H */
