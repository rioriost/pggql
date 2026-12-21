/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_READ_RECORD_VALUE_H
#define PG_GQL_READ_RECORD_VALUE_H

/* The model keeps the on-disk pointer and compressed payload opaque.
 * Only the frame header is inspected. */
/*@ logic integer record_value_word{L}(char *data) =
      (integer)(uint8_t) data[0] + (integer)(uint8_t) data[1] * 256 +
      (integer)(uint8_t) data[2] * 65536 + (integer)(uint8_t) data[3] * 16777216;
    logic integer record_value_header_size{L}(char *data) =
      \let tag = (uint8_t) data[0];
      tag == 1 ? VARHDRSZ_EXTERNAL : (tag & 1) != 0 ? VARHDRSZ_SHORT :
      (tag & 3) == 2 ? VARHDRSZ_COMPRESSED : VARHDRSZ;
    logic integer record_value_frame_size{L}(char *data) =
      \let tag = (uint8_t) data[0];
      tag == 1 ? VARHDRSZ_EXTERNAL + sizeof(varatt_external) : (tag & 1) != 0 ? tag >> 1 :
      (uint32_t) record_value_word(data) >> 2;
    predicate record_value_span{L}(char *data, integer size) =
      \valid_read(data + (0 .. size - 1));
    predicate record_value_layout{L}(char *start, char *next, GqlRecordBytes *result,
                                    integer header, integer size) =
      result->datum == start && result->datum_size == size &&
      result->data == start + header && result->size == size - header &&
      next == start + size;
    predicate record_value_borrowed{L}(GqlRecordBytes *result) =
      record_value_span(result->datum, result->datum_size) &&
      record_value_span(result->data, result->size);
    predicate record_value_readable{L}(char *data, integer remaining, integer stored) =
      remaining > 0 &&
      (\let tag = (uint8_t) data[0];
       (tag == 1 ? stored != 0 && remaining >= VARHDRSZ_EXTERNAL &&
                    (uint8_t) data[1] == VARTAG_ONDISK :
        (tag & 1) != 0 ||
          (remaining >= VARHDRSZ && ((tag & 3) == 0 || (stored != 0 && (tag & 3) == 2))))) &&
      record_value_header_size(data) <= record_value_frame_size(data) <= remaining;
*/

/*@ requires \valid(cursor) && \valid(result) && *cursor != \null && end != \null;
    requires \base_addr(*cursor) == \base_addr(end) && 0 <= end - *cursor <= PTRDIFF_MAX;
    requires \valid_read(*cursor + (0 .. end - *cursor - 1));
    requires \separated(cursor, result, *cursor + (0 .. end - *cursor - 1));
    assigns result->data, result->datum \from *cursor, end, stored, (*cursor)[0 .. end - *cursor - 1];
    assigns *cursor \from *cursor, end, stored, (*cursor)[0 .. end - *cursor - 1];
    assigns result->size, result->datum_size;
    ensures \result ==> record_value_readable{Pre}(\old(*cursor),end - \old(*cursor),stored);
    ensures \result ==> record_value_layout(\old(*cursor), *cursor, result,
                                            record_value_header_size{Pre}(\old(*cursor)),
                                            record_value_frame_size{Pre}(\old(*cursor)));
    ensures \result ==> record_value_borrowed(result);
    behavior rejected:
      assumes !record_value_readable(*cursor,end - *cursor,stored);
      assigns \nothing;
      ensures !\result;
    behavior external:
      assumes record_value_readable(*cursor, end - *cursor, stored);
      assumes (uint8_t) (*cursor)[0] == 1;
      ensures \result;
    behavior short_value:
      assumes record_value_readable(*cursor, end - *cursor, stored);
      assumes (uint8_t) (*cursor)[0] != 1;
      assumes ((uint8_t) (*cursor)[0] & 1) != 0;
      ensures \result;
    behavior ordinary:
      assumes record_value_readable(*cursor, end - *cursor, stored);
      assumes (uint8_t) (*cursor)[0] != 1;
      assumes ((uint8_t) (*cursor)[0] & 1) == 0;
      assumes ((uint8_t) (*cursor)[0] & 3) == 0;
      ensures \result;
    behavior compressed:
      assumes record_value_readable(*cursor, end - *cursor, stored);
      assumes (uint8_t) (*cursor)[0] != 1;
      assumes ((uint8_t) (*cursor)[0] & 1) == 0;
      assumes ((uint8_t) (*cursor)[0] & 3) != 0;
      ensures \result;
    complete behaviors;
    disjoint behaviors;
*/
static bool
read_value(const char **cursor, const char *end, GqlRecordBytes *result,
		   bool stored)
{
	Size		size;
	Size		header;

	/*@ assert record_value_readable{Pre}(*cursor, end - *cursor, stored) ==> *cursor != end; */
	if (*cursor == end)
		return false;
	if (VARATT_IS_1B_E(*cursor))
	{
		/*@ assert record_value_readable{Pre}(*cursor, end - *cursor, stored) ==>
		           stored && end - *cursor >= VARHDRSZ_EXTERNAL && VARATT_IS_EXTERNAL_ONDISK(*cursor); */
		if (!stored || end - *cursor < VARHDRSZ_EXTERNAL ||
			!VARATT_IS_EXTERNAL_ONDISK(*cursor))
			return false;
		size = VARHDRSZ_EXTERNAL + sizeof(varatt_external);
		header = VARHDRSZ_EXTERNAL;
		/*@ assert size == record_value_frame_size(*cursor); */
	}
	else if (VARATT_IS_1B(*cursor))
	{
		size = VARSIZE_1B(*cursor);
		header = VARHDRSZ_SHORT;
		/*@ assert size == record_value_frame_size(*cursor); */
	}
	else
	{
		varattrib_4b word;

		/*@ assert record_value_readable{Pre}(*cursor, end - *cursor, stored) ==> end - *cursor >= VARHDRSZ; */
		if (end - *cursor < VARHDRSZ)
			return false;
		memcpy(&word, *cursor, VARHDRSZ);
		/*@ assert *cursor == \at(*cursor, Pre); */
		/*@ assert word == record_value_word(*cursor); */
		/*@ assert (word & 3) == ((uint8_t) (*cursor)[0] & 3); */
		/*@ assert record_value_readable{Pre}(\at(*cursor, Pre), end - \at(*cursor, Pre), stored) ==>
		           VARATT_IS_4B_U(&word) || (stored && VARATT_IS_4B_C(&word)); */
		if (!VARATT_IS_4B_U(&word) && !(stored && VARATT_IS_4B_C(&word)))
			return false;
		size = VARSIZE_4B(&word);
		header = VARATT_IS_4B_C(&word) ? VARHDRSZ_COMPRESSED : VARHDRSZ;
		/*@ assert record_value_frame_size(*cursor) == (uint32_t) record_value_word(*cursor) >> 2; */
		/*@ assert size == record_value_frame_size(*cursor); */
	}
	/*@ assert size == record_value_frame_size(*cursor); */
	/*@ assert header == record_value_header_size(*cursor); */
	/*@ assert *cursor == \at(*cursor, Pre); */
	/*@ assert record_value_readable{Pre}(\at(*cursor, Pre), end - \at(*cursor, Pre), stored) ==>
	           header <= size && size <= (Size) (end - *cursor); */
	if (size < header || size > (Size) (end - *cursor))
		return false;
	/*@ assert record_value_readable{Pre}(*cursor, end - *cursor, stored); */
	/*@ assert record_value_span(*cursor, size); */
	/*@ assert record_value_span(*cursor + header, size - header); */
	/*@ assert *cursor == \at(*cursor, Pre); */
	/*@ assert size == record_value_frame_size{Pre}(*cursor); */
	/*@ assert header == record_value_header_size{Pre}(*cursor); */
	/*@ assert 0 < header <= size <= end - *cursor; */
	/*@ assert \separated(cursor, &result->data); */
	/*@ assert \separated(cursor, &result->datum); */
	result->data = *cursor + header;
	/*@ assert *cursor == \at(*cursor, Pre); */
	/*@ assert result->data == \at(*cursor, Pre) + header; */
	result->size = size - header;
	/*@ assert result->size == size - header; */
	result->datum = *cursor;
	/*@ assert *cursor == \at(*cursor, Pre); */
	/*@ assert result->datum == \at(*cursor, Pre); */
	result->datum_size = size;
	/*@ assert result->datum_size == size; */
	*cursor += size;
	/*@ assert *cursor == \at(*cursor, Pre) + size; */
	/*@ assert result->data == \at(*cursor, Pre) + header; */
	/*@ assert result->datum == \at(*cursor, Pre); */
	/*@ assert record_value_layout(\at(*cursor, Pre), *cursor, result, header, size); */
	/*@ assert record_value_borrowed(result); */
	return true;
}

#endif /* PG_GQL_READ_RECORD_VALUE_H */
