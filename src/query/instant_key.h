/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_INSTANT_KEY_H
#define PG_GQL_INSTANT_KEY_H

// codeql[cpp/commented-out-code]
/*@ requires type == TIMETZOID || type == TIMESTAMPTZOID; // @{
    requires \valid(sql) && 0 <= sql->count <= 5 - wp_instant_key_length(type); // @{
    requires valid_read_string(input); // @{
    assigns sql->count, sql->operation[sql->count .. sql->count+wp_instant_key_length(type)-1]; // @{
    assigns sql->fragment[sql->count .. sql->count+wp_instant_key_length(type)-1]
      \from input,type,sql->count,sql->fragment[sql->count .. sql->count+wp_instant_key_length(type)-1]; // @{
    assigns sql->cast_name \from type,json,sql->cast_name; // @{
    ensures sql->count == \old(sql->count) + wp_instant_key_length(type); // @{
    ensures wp_has_instant_key(sql,\old(sql->count),type,input,json != 0); // @{
*/
static void
emit_instant_key(StringInfo sql, Oid type, const char *input, bool json)
{
	/* §19.3 GR 3 d). The SQL timetz operator also compares the
	 * offset on an instant tie. Compare only the elapsed time. */
	//@ ghost int key_start = sql->count;
	if (type == TIMETZOID)
		appendStringInfoString(sql, "EXTRACT(EPOCH FROM ");
	/*@ assert sql->count == key_start + wp_instant_value_slot(type); */
	//@ ghost int operand_slot = sql->count;
	if (json)
		appendStringInfo(sql, "(%s OPERATOR(pg_catalog.#>>) '{}')::%s", input, format_type_be_qualified(type));
	else
		appendStringInfoString(sql, input);
	/*@ assert sql->count == operand_slot + 1; */
	/*@ assert sql->fragment[operand_slot] == input; */
	/*@ assert json != 0 ==> sql->operation[operand_slot] == WP_INSTANT_JSON &&
	                         sql->cast_name == wp_instant_type_name(type); */
	/*@ assert json == 0 ==> sql->operation[operand_slot] == WP_INSTANT_TEXT; */
	/*@ assert type == TIMETZOID ==> sql->operation[key_start] == WP_INSTANT_TEXT; */
	if (type == TIMETZOID)
		appendStringInfoChar(sql, ')');
	/*@ assert operand_slot == key_start + wp_instant_value_slot(type); */
	/*@ assert sql->fragment[operand_slot] == input; */
	/*@ assert json != 0 ==> sql->operation[operand_slot] == WP_INSTANT_JSON; */
	/*@ assert json != 0 ==> sql->cast_name == wp_instant_type_name(type); */
	/*@ assert json == 0 ==> sql->operation[operand_slot] == WP_INSTANT_TEXT; */
	/*@ assert type == TIMETZOID ==> sql->operation[key_start] == WP_INSTANT_TEXT; */
	/*@ assert type == TIMETZOID ==> sql->operation[key_start+2] == WP_INSTANT_CLOSE; */
	/*@ assert operand_slot == \at(sql->count,Pre) + wp_instant_value_slot(type); */
	/*@ assert &sql->fragment[operand_slot] ==
	           &sql->fragment[\at(sql->count,Pre)+wp_instant_value_slot(type)]; */
	/*@ assert sql->fragment[\at(sql->count,Pre)+wp_instant_value_slot(type)] == input; */
}

// codeql[cpp/commented-out-code]
/*@ requires \valid(sql) && sql->count == 0; // @{
    requires valid_read_string(value); // @{
    assigns sql->count, sql->operation[0..4]; // @{
    assigns sql->fragment[0..4] \from value,sql->fragment[0..4]; // @{
    assigns sql->cast_name \from \nothing; // @{
    ensures sql->count == 5 && sql->operation[0] == WP_INSTANT_TEXT && sql->operation[4] == WP_INSTANT_CLOSE; // @{
    ensures wp_has_instant_key(sql,1,TIMETZOID,value,\true); // @{
*/
static void
emit_zoned_time_comparison_view(StringInfo sql, const char *value)
{
	appendStringInfoString(sql, "pg_catalog.to_jsonb(");
	emit_instant_key(sql, TIMETZOID, value, true);
	appendStringInfoChar(sql, ')');
}

#endif /* PG_GQL_INSTANT_KEY_H */
