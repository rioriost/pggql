/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PROPERTY_TYPES_H
#define PG_GQL_PROPERTY_TYPES_H

typedef struct GqlPropertyName
{
	Oid			type;
	const char *gql;
	const char *sql;
} GqlPropertyName;

enum { GQL_PROPERTY_NAMES = 30 };

#ifdef __FRAMAC__
/* Verify first-match behavior for arbitrary contents, including aliases.
 * The real table and case folding are exercised in test/types.c. */
extern const GqlPropertyName property_types[GQL_PROPERTY_NAMES];
#else
static const GqlPropertyName property_types[] = {
	{BOOLOID, "BOOLEAN", "bool"},
	{INT4OID, "INTEGER", "int4"},
	{INT8OID, "BIGINT", "int8"},
	{NUMERICOID, "DECIMAL", "numeric"},
	{FLOAT8OID, "FLOAT", "float8"},
	{TEXTOID, "STRING", "text"},
	{BOOLOID, "BOOL", "bool"},
	{INT4OID, "INT", "int4"},
	{INT4OID, "INT32", "int4"},
	{INT4OID, "INTEGER32", "int4"},
	{INT8OID, "INT64", "int8"},
	{INT8OID, "INTEGER64", "int8"},
	{NUMERICOID, "DEC", "numeric"},
	{FLOAT8OID, "REAL", "float8"},
	{FLOAT8OID, "DOUBLE", "float8"},
	{FLOAT8OID, "FLOAT64", "float8"},
	{TEXTOID, "VARCHAR", "text"},
	{INT4OID, "INT16", "int4"},
	{INT4OID, "INTEGER16", "int4"},
	{INT4OID, "SMALLINT", "int4"},
	{FLOAT8OID, "FLOAT32", "float8"},
	{TEXTOID, "CHAR", "text"},
	{BYTEAOID, "BYTES", "bytea"},
	{BYTEAOID, "BYTEA", "bytea"},
	{DATEOID, "DATE", "date"},
	{TIMEOID, "TIME", "time"},
	{TIMETZOID, "TIMETZ", "timetz"},
	{TIMESTAMPOID, "TIMESTAMP", "timestamp"},
	{TIMESTAMPTZOID, "TIMESTAMPTZ", "timestamptz"},
	{INTERVALOID, "DURATION", "interval"}
};

StaticAssertDecl(lengthof(property_types) == GQL_PROPERTY_NAMES,
                 "update the property type inventory and its proof");
#endif

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(entries+(0..GQL_PROPERTY_NAMES-1)); // @{
    requires valid_read_string(name); // @{
    requires \forall integer i; 0 <= i < GQL_PROPERTY_NAMES ==> valid_read_string(entries[i].gql); // @{
    assigns \nothing; // @{
    ensures (\forall integer i; 0 <= i < GQL_PROPERTY_NAMES ==>
             property_name_cmp(name,entries[i].gql) != 0) ==> \result == InvalidOid; // @{
    ensures \forall integer i; 0 <= i < GQL_PROPERTY_NAMES &&
             property_name_cmp(name,entries[i].gql) == 0 &&
             (\forall integer j; 0 <= j < i ==> property_name_cmp(name,entries[j].gql) != 0)
             ==> \result == entries[i].type; // @{
*/
static Oid
lookup_property_type(const GqlPropertyName *entries, const char *name)
{
	/*@ loop invariant 0 <= i <= GQL_PROPERTY_NAMES;
	    loop invariant \forall integer j; 0 <= j < i ==> property_name_cmp(name,entries[j].gql) != 0;
	    loop assigns i;
	    loop variant GQL_PROPERTY_NAMES - i;
	*/
	for (int i = 0; i < GQL_PROPERTY_NAMES; i++)
		if (pg_strcasecmp(name, entries[i].gql) == 0)
			return entries[i].type;
	return InvalidOid;
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(entries+(0..GQL_PROPERTY_NAMES-1)); // @{
    assigns \result \from type, entries, entries[0..GQL_PROPERTY_NAMES-1]; // @{
    ensures (\forall integer i; 0 <= i < GQL_PROPERTY_NAMES ==>
             type != entries[i].type) ==> \result == \null; // @{
    ensures \forall integer i; 0 <= i < GQL_PROPERTY_NAMES && type == entries[i].type &&
             (\forall integer j; 0 <= j < i ==> type != entries[j].type)
             ==> \result == entries[i].sql; // @{
*/
static const char *
lookup_property_sql_type(const GqlPropertyName *entries, Oid type)
{
	/*@ loop invariant 0 <= i <= GQL_PROPERTY_NAMES;
	    loop invariant \forall integer j; 0 <= j < i ==> type != entries[j].type;
	    loop assigns i;
	    loop variant GQL_PROPERTY_NAMES - i;
	*/
	for (int i = 0; i < GQL_PROPERTY_NAMES; i++)
		if (type == entries[i].type)
			return entries[i].sql;
	return NULL;
}

Oid
gql_property_type(const char *name)
{
	return lookup_property_type(property_types, name);
}

const char *
gql_property_sql_type(Oid type)
{
	return lookup_property_sql_type(property_types, type);
}

#endif
