/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_FOR_TABLE_POSITION_H
#define PG_GQL_FOR_TABLE_POSITION_H

/* The row value contributes one public column. A requested position
 * contributes one more, for either spelling. */
/*@ assigns \nothing;
    ensures \result <==> columns >= 0 &&
            columns + (has_position ? 2 : 1) <= GQL_QUERY_MAX_COLUMNS;
*/
static inline bool
for_table_columns_fit(int columns, bool has_position)
{
	return columns >= 0 && columns <= GQL_QUERY_MAX_COLUMNS - (has_position ? 2 : 1);
}

/* PostgreSQL supplies a one-based position for each table row. */
/*@ requires \valid(sql) && sql->appends == 0;
    assigns sql->appends, sql->suffix_bytes;
    ensures sql->appends == 1 &&
            sql->suffix_bytes == (is_offset ? WP_FOR_OFFSET_BYTES : WP_FOR_ORDINAL_BYTES);
*/
static inline void
emit_for_table_position(StringInfo sql, bool is_offset)
{
	if (is_offset)
		appendStringInfoString(sql, ", table_row.ord - 1");
	else
		appendStringInfoString(sql, ", table_row.ord");
}

#endif /* PG_GQL_FOR_TABLE_POSITION_H */
