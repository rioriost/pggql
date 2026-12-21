/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_READ_RECORD_ID_H
#define PG_GQL_READ_RECORD_ID_H

// codeql[cpp/commented-out-code]
/*@ requires \valid(cursor) && \valid(result);
    requires *cursor != \null && end != \null;
    requires \base_addr(*cursor) == \base_addr(end) && 0 <= end - *cursor <= PTRDIFF_MAX;
    requires \valid_read(*cursor + (0 .. end - *cursor - 1));
    requires \separated(cursor, result, *cursor + (0 .. end - *cursor - 1));
    assigns *cursor \from *cursor, end, (*cursor)[0 .. end - *cursor - 1];
    assigns *result;
    ensures \result <==> end - \old(*cursor) >= 8 &&
                          1 <= native_edge_be64{Pre}(\old(*cursor)) <= PG_INT64_MAX;
    ensures \result ==> *cursor == \old(*cursor) + 8;
    ensures \result ==> *result == native_edge_be64{Pre}(\old(*cursor));
    behavior rejected:
      assumes end - *cursor < 8 ||
              native_edge_be64(*cursor) == 0 || native_edge_be64(*cursor) > PG_INT64_MAX;
      assigns \nothing;
*/
static bool
read_id(const char **cursor, const char *end, int64 *result)
{
	uint64		bits;

	if (end - *cursor < sizeof(bits))
		return false;
	memcpy(&bits, *cursor, sizeof(bits));
	bits = pg_ntoh64(bits);
	if (bits == 0 || bits > PG_INT64_MAX)
		return false;
	*cursor += sizeof(bits);
	*result = (int64) bits;
	return true;
}

#endif /* PG_GQL_READ_RECORD_ID_H */
