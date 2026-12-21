/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_PACK_RECORD_VALUE_H
#define PG_GQL_PACK_RECORD_VALUE_H

#ifndef GQL_PACK_VALUE_BYTES
#define GQL_PACK_VALUE_BYTES(value) (value)
#endif

/* PostgreSQL's varlena macros supply the size and a view of the original
 * bytes. This contract describes the little-endian storage layout. */
/*@ logic char *packed_value_bytes{L}(struct varlena *value) = GQL_PACK_VALUE_BYTES(value);
    logic integer packed_value_original_size{L}(struct varlena *value) = VARSIZE_ANY(value);
    logic integer packed_value_size{L}(struct varlena *value) =
      \let original = packed_value_original_size(value);
      \let abbreviated = original - VARHDRSZ + VARHDRSZ_SHORT;
      ((uint8_t) packed_value_bytes(value)[0] & 3) == 0 && abbreviated <= VARATT_SHORT_MAX ?
         abbreviated : original;
    predicate packed_value_can_shorten{L}(struct varlena *value) =
      packed_value_size(value) != packed_value_original_size(value);
    predicate packed_value_source{L}(struct varlena *value) =
      \valid_read(value) &&
      (\let original = packed_value_original_size(value);
       0 < original <= 1073741823 &&
       \valid_read(packed_value_bytes(value) + (0 .. original - 1)) &&
       (((uint8_t) packed_value_bytes(value)[0] & 3) == 0 ==> original >= VARHDRSZ));
    predicate packed_value_preserved{Source,Destination}(char *dst, char *src, integer size) =
      \forall integer i; 0 <= i < size ==> \at(dst[i], Destination) == \at(src[i], Source);
*/

/*@ requires packed_value_source(value);
    assigns \nothing;
    ensures \result == packed_value_size(value);
    ensures 1 <= \result <= packed_value_original_size(value);
*/
static Size
packed_size(const struct varlena *value)
{
	if (VARATT_CAN_MAKE_SHORT(value))
		return VARATT_CONVERTED_SHORT_SIZE(value);
	return VARSIZE_ANY(value);
}

/*@ requires packed_value_source(value);
    requires \valid(cursor + (0 .. packed_value_size(value) - 1));
    requires \separated(cursor + (0 .. packed_value_size(value) - 1), value);
    requires \separated(cursor + (0 .. packed_value_size(value) - 1),
                         packed_value_bytes(value) + (0 .. packed_value_original_size(value) - 1));
    assigns \result \from cursor, VARSIZE_ANY(value), GQL_PACK_VALUE_BYTES(value)[0];
    assigns cursor[0 .. packed_value_size(value) - 1] \from VARSIZE_ANY(value),
       GQL_PACK_VALUE_BYTES(value)[0 .. packed_value_original_size(value) - 1];
    ensures \result == cursor + packed_value_size{Pre}(value);
    behavior abbreviated:
      assumes packed_value_can_shorten(value);
      ensures cursor[0] == (char) ((packed_value_size{Pre}(value) << 1) | 1);
      ensures \forall integer i; 0 <= i < packed_value_size{Pre}(value) - VARHDRSZ_SHORT ==>
          cursor[VARHDRSZ_SHORT + i] == \at(packed_value_bytes(value)[VARHDRSZ + i], Pre);
    behavior unchanged:
      assumes !packed_value_can_shorten(value);
      ensures packed_value_preserved{Pre,Post}(cursor, packed_value_bytes{Pre}(value),
                                              packed_value_size{Pre}(value));
    complete behaviors;
    disjoint behaviors;
*/
static char *
pack_value(char *cursor, const struct varlena *value)
{
	Size		size = packed_size(value);

	if (VARATT_CAN_MAKE_SHORT(value))
	{
		/*@ assert packed_value_can_shorten{Pre}(value); */
		/*@ assert VARDATA(value) == packed_value_bytes{Pre}(value) + VARHDRSZ; */
		/*@ assert size == packed_value_size{Pre}(value); */
		SET_VARSIZE_SHORT(cursor, size);
		/*@ assert cursor[0] == (char) ((size << 1) | 1); */
		/*@ assert VARDATA(value) == packed_value_bytes{Pre}(value) + VARHDRSZ; */
		/*@ assert \forall integer i; 0 <= i < size - VARHDRSZ_SHORT ==>
		        VARDATA(value)[i] == \at(packed_value_bytes(value)[VARHDRSZ + i], Pre); */
		memcpy(cursor + VARHDRSZ_SHORT, VARDATA(value), size - VARHDRSZ_SHORT);
	}
	else
	{
		/*@ assert !packed_value_can_shorten{Pre}(value); */
		/*@ assert GQL_PACK_VALUE_BYTES(value) == packed_value_bytes{Pre}(value); */
		memcpy(cursor, GQL_PACK_VALUE_BYTES(value), size);
		/*@ assert packed_value_preserved{Pre,Here}(cursor, packed_value_bytes{Pre}(value), size); */
	}
	return cursor + size;
}

#undef GQL_PACK_VALUE_BYTES

#endif /* PG_GQL_PACK_RECORD_VALUE_H */
