/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_TABLE_ROW_TYPE_TEST_H
#define PG_GQL_TABLE_ROW_TYPE_TEST_H

/* §4.13.3. A binding table satisfies a row constraint when every
 * record does. The final two slots are private reference metadata. */
/*@ requires \valid(sql) && sql->stage == WP_TABLE_ROW_START;
    requires \valid_read(row) && valid_read_string(value);
    requires \separated(sql,row);
    assigns sql->stage, sql->mask, sql->nullable, sql->approximate;
    assigns sql->input \from value;
    assigns sql->limits \from row->limits;
    assigns sql->declared \from declared;
    assigns sql->collection \from \nothing;
    ensures sql->stage == WP_TABLE_ROW_FINISH && sql->input == value;
    ensures sql->mask == \old(row->mask) && sql->limits == \old(row->limits);
    ensures !sql->nullable && !sql->approximate;
    ensures sql->declared == declared && sql->collection == \null;
*/
static void
emit_table_row_type_test(StringInfo sql, const char *value, const GqlTypeTest *row,
						 GqlValueType *declared)
{
	appendStringInfo(sql, "NOT EXISTS (SELECT FROM (SELECT %s AS value) AS gql_table, "
					 "LATERAL pg_catalog.jsonb_array_elements(gql_table.value) WITH ORDINALITY "
					 "AS typed_test(v, ord) WHERE CASE WHEN typed_test.ord <= "
					 "pg_catalog.jsonb_array_length(gql_table.value) - 2 THEN (", value);
	emit_json_type_test(sql, row->mask, row->limits, false, false, declared, NULL);
	appendStringInfoString(sql, ") IS NOT TRUE ELSE FALSE END)");
}

#endif /* PG_GQL_TABLE_ROW_TYPE_TEST_H */
