/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_PACK_RECORD_ID_H
#define PG_GQL_PACK_RECORD_ID_H

// codeql[cpp/commented-out-code]
/*@ requires \valid(cursor + (0 .. 7));
    assigns cursor[0 .. 7] \from id;
    assigns \result \from cursor;
    ensures \result == cursor + 8;
    ensures native_edge_be64(cursor) == (uint64) id;
*/
static char *
pack_id(char *cursor, int64 id)
{
	uint64		bits = pg_hton64((uint64) id);

	memcpy(cursor, &bits, sizeof(bits));
	return cursor + sizeof(bits);
}

#endif /* PG_GQL_PACK_RECORD_ID_H */
