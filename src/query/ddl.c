/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/detoast.h"
#include "access/htup_details.h"
#include "access/table.h"
#include "catalog/namespace.h"
#include "catalog/objectaddress.h"
#include "catalog/pg_class_d.h"
#include "catalog/pg_constraint.h"
#include "catalog/pg_database_d.h"
#include "catalog/pg_namespace_d.h"
#include "catalog/pg_proc_d.h"
#include "catalog/pg_type.h"
#include "commands/dbcommands.h"
#include "common/hashfn.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "parser/parse_type.h"
#include "storage/lmgr.h"
#include "utils/acl.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/guc.h"
#include "utils/hsearch.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/rel.h"
#include "utils/syscache.h"

#include "../storage.h"
#include "query.h"

PG_FUNCTION_INFO_V1(pg_gql_execute_ddl);
PG_FUNCTION_INFO_V1(pg_gql_lock_graph_ddl);

#define GQL_GRAPH_TYPE_DOMAIN "_graph_type_definition"
#define GQL_GRAPH_DECLARATION "_type_declaration"
#define GQL_GRAPH_TYPE_CHECK "gql_graph_type"

typedef struct GqlInferredTypeKey
{
	char		kind;			/* ':' for nodes (first), '>' for edges. */
	char		labels[GQL_MAX_NODE_LABELS][NAMEDATALEN];	/* Sorted, zero-padded decoded names. */
} GqlInferredTypeKey;

typedef struct GqlInferredPair
{
	struct GqlInferredType *source;
	struct GqlInferredType *target;
	struct GqlInferredPair *next;
} GqlInferredPair;

typedef struct GqlInferredType
{
	GqlInferredTypeKey key;
	HTAB	   *property_keys;
	GqlInferredPair *pairs;
	int			node_number;
} GqlInferredType;

typedef struct GqlInferredProperty
{
	char		name[NAMEDATALEN];
	const char *type;
} GqlInferredProperty;

static void
lock_ddl_name(const char *name, bool graph_type)
{
	uint64		key = hash_bytes_extended((const unsigned char *) name, strlen(name),
										  UINT64CONST(0x706767716c5f646c) + graph_type);

	DirectFunctionCall1(pg_advisory_xact_lock_int8, Int64GetDatum((int64) key));
	/* Catalog lookups after a wait must see the previous holder's changes. */
	AcceptInvalidationMessages();
}

Datum
pg_gql_lock_graph_ddl(PG_FUNCTION_ARGS)
{
	lock_ddl_name(text_to_cstring(PG_GETARG_TEXT_PP(0)), false);
	PG_RETURN_VOID();
}

static void
emit_property_checks(StringInfo sql, List *properties)
{
	ListCell   *cell;

	if (properties == NIL)
	{
		appendStringInfoString(sql, "properties = '{}'::pg_catalog.jsonb");
		return;
	}
	appendStringInfoString(sql, "(properties - ARRAY[");
	foreach(cell, properties)
	{
		const GqlPropertyType *property = lfirst(cell);

		if (cell != list_head(properties))
			appendStringInfoChar(sql, ',');
		appendStringInfoString(sql, quote_literal_cstr(property->name));
	}
	appendStringInfoString(sql, "]::pg_catalog.text[]) = '{}'::pg_catalog.jsonb");
	foreach(cell, properties)
	{
		const GqlPropertyType *property = lfirst(cell);

		appendStringInfo(sql,
						 " AND gql.property_satisfies(properties -> %s, "
						 "'pg_catalog.%s'::pg_catalog.regtype, %s)",
						 quote_literal_cstr(property->name),
						 gql_property_sql_type(property->type),
						 property->required ? "true" : "false");
	}
}

static void
emit_type_labels(StringInfo sql, List *labels)
{
	ListCell   *cell;

	appendStringInfoString(sql, "ARRAY[");
	foreach(cell, labels)
	{
		if (cell != list_head(labels))
			appendStringInfoChar(sql, ',');
		appendStringInfoString(sql, quote_literal_cstr(lfirst(cell)));
	}
	appendStringInfoString(sql, "]::pg_catalog.text[]");
}

static void
add_type_check(const char *graph, List *types, bool edge)
{
	const char *table = quote_qualified_identifier(graph, edge ? "edges" : "nodes");
	StringInfoData sql;
	ListCell   *cell;
	bool		multilabel = false;

	initStringInfo(&sql);
	appendStringInfo(&sql, "ALTER TABLE %s ADD CONSTRAINT " GQL_GRAPH_TYPE_CHECK " CHECK (", table);
	if (types == NIL)
		appendStringInfoString(&sql, "false");
	else
	{
		appendStringInfoString(&sql, edge ? "CASE label COLLATE pg_catalog.\"C\""
										 : "CASE labels");
		foreach(cell, types)
		{
			const GqlElementType *element = lfirst(cell);

			if (element->alternative)
				continue;
			appendStringInfoString(&sql, " WHEN ");
			if (edge)
				appendStringInfoString(&sql, quote_literal_cstr(linitial(element->labels)));
			else
			{
				emit_type_labels(&sql, element->labels);
				multilabel |= list_length(element->labels) > 1;
			}
			appendStringInfoString(&sql, " THEN ");
			emit_property_checks(&sql, element->properties);
		}
		appendStringInfoString(&sql, " ELSE false END");
	}
	appendStringInfoString(&sql, ");");
	if (multilabel)
		appendStringInfo(&sql, "CREATE TRIGGER gql_sort_node_labels BEFORE INSERT OR UPDATE OF labels ON %s "
						 "FOR EACH ROW EXECUTE FUNCTION gql._sort_node_labels()", table);
	if (SPI_execute(sql.data, false, 0) != SPI_OK_UTILITY)
		elog(ERROR, "could not install the GQL graph type constraint");
}

static void
emit_family_labels(StringInfo sql, List *types)
{
	ListCell   *cell;
	bool		first = true;

	appendStringInfoChar(sql, '(');
	foreach(cell, types)
	{
		const GqlElementType *edge = lfirst(cell);

		if (edge->variant == 0 || edge->alternative)
			continue;
		appendStringInfo(sql, "%s%s", first ? "" : ", ",
						 quote_literal_cstr(linitial(edge->labels)));
		first = false;
	}
	appendStringInfoChar(sql, ')');
}

static void
emit_edge_variant_check(StringInfo sql, List *types)
{
	ListCell   *cell;

	appendStringInfoString(sql, ", variant integer, CONSTRAINT edge_endpoint_pair CHECK "
						   "((variant IS NULL AND label NOT IN ");
	emit_family_labels(sql, types);
	appendStringInfoString(sql, ") OR (CASE variant");
	foreach(cell, types)
	{
		const GqlElementType *edge = lfirst(cell);

		if (edge->variant != 0)
			appendStringInfo(sql, " WHEN %d THEN %s", edge->variant,
							 quote_literal_cstr(linitial(edge->labels)));
	}
	appendStringInfoString(sql, " END = label) IS TRUE)");
}

static void
emit_edge_variant_lookup(StringInfo body, List *types)
{
	StringInfoData lookup;
	ListCell   *cell;

	initStringInfo(&lookup);
	appendStringInfoString(&lookup, "SELECT CASE");
	foreach(cell, types)
	{
		const GqlElementType *edge = lfirst(cell);

		if (edge->variant == 0)
			continue;
		appendStringInfo(&lookup, " WHEN $1 COLLATE pg_catalog.\"C\" = %s",
						 quote_literal_cstr(linitial(edge->labels)));
		if (gql_typed_endpoint(&edge->source))
		{
			appendStringInfoString(&lookup, " AND s.labels = ");
			emit_type_labels(&lookup, edge->source.labels);
		}
		if (gql_typed_endpoint(&edge->target))
		{
			appendStringInfoString(&lookup, " AND t.labels = ");
			emit_type_labels(&lookup, edge->target.labels);
		}
		appendStringInfo(&lookup, " THEN %d", edge->variant);
	}
	appendStringInfoString(&lookup, " END");
	appendStringInfoString(body, " IF NEW.label COLLATE pg_catalog.\"C\" IN ");
	emit_family_labels(body, types);
	appendStringInfo(body,
					 " THEN EXECUTE %s || pg_catalog.format("
					 "   ' FROM ONLY %%I.nodes AS s CROSS JOIN ONLY %%I.nodes AS t"
					 "     WHERE s.id OPERATOR(gql.=) $2 AND t.id OPERATOR(gql.=) $3',"
					 "    TG_TABLE_SCHEMA, TG_TABLE_SCHEMA)"
					 " INTO edge_variant USING NEW.label, NEW.source, NEW.target;"
					 " IF edge_variant IS NULL THEN"
					 "   RAISE EXCEPTION 'no GQL edge type matches the directed endpoint pair'"
					 "     USING ERRCODE = '23503', CONSTRAINT = 'edge_endpoint_pair';"
					 " END IF; END IF;",
					 quote_literal_cstr(lookup.data));
}

static void
emit_typed_endpoint(StringInfo sql, List *types, const char *nodes, bool source)
{
	const char *side = source ? "source" : "target";
	ListCell   *cell;

	appendStringInfo(sql, ", %s_labels pg_catalog.text[] COLLATE pg_catalog.\"C\" "
					 "GENERATED ALWAYS AS (CASE", side);
	foreach(cell, types)
	{
		const GqlElementType *edge = lfirst(cell);
		const GqlEndpointType *endpoint = source ? &edge->source : &edge->target;

		if (gql_typed_endpoint(endpoint))
		{
			if (edge->variant != 0)
				appendStringInfo(sql, " WHEN variant = %d THEN ", edge->variant);
			else
				appendStringInfo(sql, " WHEN label COLLATE pg_catalog.\"C\" = %s THEN ",
								 quote_literal_cstr(linitial(edge->labels)));
			emit_type_labels(sql, endpoint->labels);
		}
	}
	appendStringInfo(sql, " END) STORED, CONSTRAINT edge_%s_type "
					 "FOREIGN KEY (%s, %s_labels) REFERENCES %s (id, labels) "
					 "ON UPDATE RESTRICT ON DELETE RESTRICT", side, side, side, nodes);
}

static void
add_endpoint_checks(const char *graph, List *types)
{
	const char *nodes;
	const char *edges;
	const char *keys;
	const char *sync;
	StringInfoData sql;
	StringInfoData body;
	ListCell   *cell;
	bool		source = false;
	bool		target = false;
	bool		family = false;

	foreach(cell, types)
	{
		const GqlElementType *edge = lfirst(cell);

		source |= gql_typed_endpoint(&edge->source);
		target |= gql_typed_endpoint(&edge->target);
		family |= edge->variant != 0;
	}
	if (!source && !target)
		return;

	nodes = quote_qualified_identifier(graph, "nodes");
	edges = quote_qualified_identifier(graph, "edges");
	keys = quote_qualified_identifier(graph, "_edge_type_keys");
	sync = quote_qualified_identifier(graph, "_sync_edge_type_key");
	initStringInfo(&sql);
	appendStringInfo(&sql,
					 "ALTER TABLE %s ADD CONSTRAINT gql_node_type_key UNIQUE (id, labels);"
					 "CREATE TABLE %s ("
					 " id gql.graphid PRIMARY KEY REFERENCES %s (id) ON DELETE CASCADE,"
					 " source gql.graphid NOT NULL, target gql.graphid NOT NULL,"
					 " label pg_catalog.text COLLATE pg_catalog.\"C\" NOT NULL, UNIQUE (id, source, target, label)",
					 nodes, keys, edges);
	if (family)
		emit_edge_variant_check(&sql, types);
	if (source)
		emit_typed_endpoint(&sql, types, nodes, true);
	if (target)
		emit_typed_endpoint(&sql, types, nodes, false);
	appendStringInfo(&sql,
					 ") USING heap;"
					 "ALTER TABLE %s ENABLE ROW LEVEL SECURITY;"
					 "CREATE TRIGGER no_truncate BEFORE TRUNCATE ON %s "
					 "FOR EACH STATEMENT EXECUTE FUNCTION gql._reject_truncate();",
					 keys, keys);
	if (source)
		appendStringInfo(&sql, "CREATE INDEX ON %s (source, source_labels);", keys);
	if (target)
		appendStringInfo(&sql, "CREATE INDEX ON %s (target, target_labels);", keys);

	initStringInfo(&body);
	if (family)
		appendStringInfoString(&body, "DECLARE edge_variant integer; ");
	appendStringInfoString(&body,
					 "BEGIN "
					 " IF TG_TABLE_NAME <> 'edges' OR "
					 "   (SELECT nspowner FROM pg_catalog.pg_namespace WHERE nspname = TG_TABLE_SCHEMA)"
					 "     IS DISTINCT FROM current_user::pg_catalog.regrole THEN "
					 "   RAISE EXCEPTION 'endpoint type maintenance requires its graph owner' USING ERRCODE = '42501';"
					 " END IF;"
					 " IF TG_OP = 'UPDATE' AND "
					 "    ROW(NEW.id, NEW.source, NEW.target, NEW.label COLLATE pg_catalog.\"C\") = "
					 "    ROW(OLD.id, OLD.source, OLD.target, OLD.label COLLATE pg_catalog.\"C\") THEN "
					 "   RETURN NULL;"
					 " END IF;");
	if (family)
		emit_edge_variant_lookup(&body, types);
	appendStringInfo(&body,
					 " EXECUTE pg_catalog.format("
					 "   'INSERT INTO %%I._edge_type_keys (id, source, target, label%s) VALUES ($1, $2, $3, $4%s)"
					 "    ON CONFLICT (id) DO UPDATE SET source = excluded.source, target = excluded.target,"
					 "    label = excluded.label%s', TG_TABLE_SCHEMA)"
					 " USING NEW.id, NEW.source, NEW.target, NEW.label%s;"
					 " RETURN NULL;"
					 "END;",
					 family ? ", variant" : "", family ? ", $5" : "",
					 family ? ", variant = excluded.variant" : "", family ? ", edge_variant" : "");
	/* A reverse FK requires an exact key row without changing the native row format. */
	appendStringInfo(&sql,
					 "CREATE FUNCTION %s() RETURNS pg_catalog.trigger "
					 "LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, gql, pg_temp "
					 "AS %s;"
					 "REVOKE ALL ON FUNCTION %s() FROM PUBLIC;",
					 sync, quote_literal_cstr(body.data), sync);
	/* The sync trigger must run before PostgreSQL's RI_ConstraintTrigger checks. */
	appendStringInfo(&sql,
					 "CREATE TRIGGER \"00_edge_type_key\" AFTER INSERT OR UPDATE ON %s "
					 "FOR EACH ROW EXECUTE FUNCTION %s();"
					 "ALTER TABLE %s ADD CONSTRAINT gql_edge_type_key FOREIGN KEY (id, source, target, label)"
					 " REFERENCES %s (id, source, target, label);",
					 edges, sync, edges, keys);
	if (SPI_execute(sql.data, false, 0) != SPI_OK_UTILITY)
		elog(ERROR, "could not install GQL edge endpoint type constraints");
}

static HeapTuple
fetch_graph_type(Oid oid, const char *qualified)
{
	TypeName   *marker = makeTypeNameFromNameList(list_make2(makeString("gql"),
														  makeString(GQL_GRAPH_TYPE_DOMAIN)));
	Oid			marker_oid = typenameTypeId(NULL, marker);
	HeapTuple	tuple;
	Form_pg_type type;

	tuple = SearchSysCache1(TYPEOID, ObjectIdGetDatum(oid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for graph type %u", oid);
	type = (Form_pg_type) GETSTRUCT(tuple);
	if (type->typtype != TYPTYPE_DOMAIN || type->typbasetype != marker_oid)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("%s is not a GQL graph type", qualified)));
	return tuple;
}

static HeapTuple
lock_graph_type(const GqlGraphTypeName *type, const char *qualified, LOCKMODE lockmode,
				bool missing_ok)
{
	TypeName   *name = makeTypeNameFromNameList(list_make2(makeString(pstrdup(type->schema)),
														 makeString(pstrdup(type->name))));
	ObjectAddress address;

	address = get_object_address(OBJECT_TYPE, (Node *) name, NULL, lockmode, missing_ok);
	return OidIsValid(address.objectId) ? fetch_graph_type(address.objectId, qualified) : NULL;
}

static GqlGraphDdl *
parse_stored_type(Node *expr, const char *object, const char **source_out)
{
	Const	   *literal = expr != NULL && IsA(expr, Const) ? castNode(Const, expr) : NULL;
	const char *source;
	GqlGraphDdl *definition;

	/* Read only a literal, never run SQL supplied by a graph or type owner. */
	if (literal == NULL || literal->consttype != TEXTOID || literal->constisnull ||
		toast_raw_datum_size(literal->constvalue) - VARHDRSZ > GQL_QUERY_MAX_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				 errmsg("invalid stored GQL type declaration for %s", object)));
	source = TextDatumGetCString(literal->constvalue);
	definition = gql_parse_graph_ddl(source);
	if ((definition->kind != GQL_CREATE_GRAPH_TYPE &&
		 definition->kind != GQL_CREATE_CLOSED_GRAPH) ||
		definition->copy_from.name != NULL || definition->like_graph != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				 errmsg("invalid stored GQL type declaration for %s", object)));
	*source_out = source;
	return definition;
}

static GqlGraphDdl *
load_graph_type(HeapTuple tuple, const char *qualified, const char **source_out)
{
	Form_pg_type type = (Form_pg_type) GETSTRUCT(tuple);
	AclResult	aclresult;
	Datum		stored;
	bool		isnull;
	Node	   *expr;

	aclresult = object_aclcheck(TypeRelationId, type->oid, GetUserId(), ACL_USAGE);
	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_TYPE, qualified);
	stored = SysCacheGetAttr(TYPEOID, tuple, Anum_pg_type_typdefaultbin, &isnull);
	expr = isnull ? NULL : stringToNode(TextDatumGetCString(stored));
	if (expr != NULL && IsA(expr, CoerceToDomain) &&
		((CoerceToDomain *) expr)->resulttype == type->typbasetype)
		expr = (Node *) castNode(CoerceToDomain, expr)->arg;
	return parse_stored_type(expr, qualified, source_out);
}

static HTAB *
make_inference_hash(const char *name, Size keysize, Size entrysize, int key_flag,
					MemoryContext context)
{
	HASHCTL		ctl = {.keysize = keysize, .entrysize = entrysize, .hcxt = context};

	return hash_create(name, 16, &ctl, HASH_ELEM | key_flag | HASH_CONTEXT);
}

static void
check_inferred_identifier(const char *name, int len)
{
	if (len >= NAMEDATALEN)
		ereport(ERROR,
				(errcode(ERRCODE_NAME_TOO_LONG),
				 errmsg("observed GQL label or property name exceeds 63 bytes")));
	if (len == 0 || memchr(name, '\0', len) != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("observed GQL label or property name must be nonempty and contain no null bytes")));
}

static void
count_inferred_type(int *ntypes)
{
	if (++*ntypes > GQL_DDL_MAX_TYPES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("too many observed element types for a GQL graph type")));
}

static GqlInferredType *
infer_element_type(HTAB *types, const GqlInferredTypeKey *key, int *ntypes)
{
	bool		found;
	GqlInferredType *type = hash_search(types, key, HASH_ENTER, &found);

	if (!found)
	{
		if (key->kind == ':')
			count_inferred_type(ntypes);
		type->property_keys = NULL;
		type->pairs = NULL;
		type->node_number = 0;
	}
	return type;
}

static int
compare_inferred_names(const void *a, const void *b)
{
	return strcmp(a, b);
}

static int
compare_inferred_keys(const void *a, const void *b)
{
	return strcmp(*(const char *const *) a, *(const char *const *) b);
}

static int
compare_inferred_types(const void *a, const void *b)
{
	const GqlInferredType *left = *(const GqlInferredType *const *) a;
	const GqlInferredType *right = *(const GqlInferredType *const *) b;

	return memcmp(&left->key, &right->key, sizeof(left->key));
}

static int
compare_inferred_pairs(const void *a, const void *b)
{
	const GqlInferredPair *left = *(const GqlInferredPair *const *) a;
	const GqlInferredPair *right = *(const GqlInferredPair *const *) b;
	int			cmp = left->source->node_number - right->source->node_number;

	return cmp != 0 ? cmp : left->target->node_number - right->target->node_number;
}

static GqlInferredType *
infer_node_type(HTAB *types, Datum raw, int *ntypes)
{
	ArrayType  *labels = DatumGetArrayTypeP(raw);
	Datum	   *values;
	int			count;
	GqlInferredTypeKey key = {.kind = ':'};

	if (ARR_NDIM(labels) != 0 &&
		(ARR_NDIM(labels) != 1 || ARR_LBOUND(labels)[0] != 1 ||
		 ARR_DIMS(labels)[0] > GQL_MAX_NODE_LABELS || ARR_HASNULL(labels)))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("observed node labels do not form a supported GQL label set")));
	deconstruct_array_builtin(labels, TEXTOID, &values, NULL, &count);
	for (int i = 0; i < count; i++)
	{
		text	   *value = DatumGetTextPP(values[i]);
		int			len = VARSIZE_ANY_EXHDR(value);

		check_inferred_identifier(VARDATA_ANY(value), len);
		memcpy(key.labels[i], VARDATA_ANY(value), len);
	}
	qsort(key.labels, count, sizeof(key.labels[0]), compare_inferred_names);
	for (int i = 1; i < count; i++)
		if (strcmp(key.labels[i - 1], key.labels[i]) == 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("observed node labels do not form a supported GQL label set")));
	return infer_element_type(types, &key, ntypes);
}

static void
infer_properties(GqlInferredType *type, HTAB *property_types, Datum raw, MemoryContext context)
{
	Jsonb	   *properties = DatumGetJsonbP(raw);
	JsonbIterator *iter;
	JsonbValue	key;

	if (!JB_ROOT_IS_OBJECT(properties))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("observed GQL properties must form a JSON object")));
	iter = JsonbIteratorInit(&properties->root);
	JsonbIteratorNext(&iter, &key, true);
	while (JsonbIteratorNext(&iter, &key, true) == WJB_KEY)
	{
		char		name[NAMEDATALEN];
		JsonbValue	value;
		const char *observed = NULL;
		GqlInferredProperty *property;
		bool		found;

		check_inferred_identifier(key.val.string.val, key.val.string.len);
		memcpy(name, key.val.string.val, key.val.string.len);
		name[key.val.string.len] = '\0';
		JsonbIteratorNext(&iter, &value, true);
		switch (value.type)
		{
			case jbvBool:
				observed = "BOOLEAN";
				break;
			case jbvNumeric:
				observed = "DECIMAL";
				break;
			case jbvString:
				observed = "STRING";
				break;
			case jbvNull:
				break;
			default:
				ereport(ERROR,
						(errcode(ERRCODE_DATATYPE_MISMATCH),
						 errmsg("observed GQL property is not a supported JSON scalar")));
		}
		if (type->property_keys == NULL)
			type->property_keys = make_inference_hash("GQL inferred property keys", NAMEDATALEN,
													 NAMEDATALEN, HASH_STRINGS, context);
		hash_search(type->property_keys, name, HASH_ENTER, &found);
		if (!found && hash_get_num_entries(type->property_keys) > GQL_DDL_MAX_PROPERTIES)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("too many observed properties for a GQL element type")));

		property = hash_search(property_types, name, HASH_ENTER, &found);
		if (!found)
			property->type = observed;
		else if (observed != NULL)
		{
			if (property->type != NULL && strcmp(property->type, observed) != 0)
				ereport(ERROR,
						(errcode(ERRCODE_DATATYPE_MISMATCH),
						 errmsg("observed GQL property has mixed scalar types")));
			property->type = observed;
		}
	}
}

static Datum
inference_column(HeapTuple tuple, TupleDesc desc, int col)
{
	bool		isnull;
	Datum		value = SPI_getbinval(tuple, desc, col, &isnull);

	if (isnull)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				 errmsg("GQL inference source has a missing endpoint or storage value")));
	return value;
}

static void
infer_row(HTAB *types, HTAB *property_types, HeapTuple tuple, TupleDesc desc, MemoryContext context,
		  int *ntypes)
{
	bool		is_node;
	Datum		label = SPI_getbinval(tuple, desc, 2, &is_node);
	GqlInferredType *type;

	if (is_node)
		type = infer_node_type(types, inference_column(tuple, desc, 1), ntypes);
	else
	{
		text	   *edge_label = DatumGetTextPP(label);
		int			len = VARSIZE_ANY_EXHDR(edge_label);
		GqlInferredTypeKey key = {.kind = '>'};
		GqlInferredType *source;
		GqlInferredType *target;
		GqlInferredPair *pair;

		check_inferred_identifier(VARDATA_ANY(edge_label), len);
		memcpy(key.labels[0], VARDATA_ANY(edge_label), len);
		type = infer_element_type(types, &key, ntypes);
		source = infer_node_type(types, inference_column(tuple, desc, 3), ntypes);
		target = infer_node_type(types, inference_column(tuple, desc, 4), ntypes);
		for (pair = type->pairs; pair != NULL; pair = pair->next)
			if (pair->source == source && pair->target == target)
				break;
		if (pair == NULL)
		{
			count_inferred_type(ntypes);
			pair = MemoryContextAlloc(context, sizeof(GqlInferredPair));
			*pair = (GqlInferredPair) {.source = source, .target = target, .next = type->pairs};
			type->pairs = pair;
		}
	}
	infer_properties(type, property_types, inference_column(tuple, desc, 5), context);
}

static void
emit_inferred_identifier(StringInfo declaration, const char *name)
{
	if (gql_is_bare_identifier(name, strlen(name)))
	{
		appendStringInfoString(declaration, name);
		return;
	}

	appendStringInfoChar(declaration, '`');
	while (*name != '\0')
	{
		int			width = pg_mblen(name);

		switch (*name)
		{
			case '`':
				appendStringInfoString(declaration, "``");
				break;
			case '\\':
				appendStringInfoString(declaration, "\\\\");
				break;
			case '\r':
				appendStringInfoString(declaration, "\\r");
				break;
			case '\n':
				appendStringInfoString(declaration, "\\n");
				break;
			default:
				appendBinaryStringInfo(declaration, name, width);
		}
		name += width;
	}
	appendStringInfoChar(declaration, '`');
}

static void
emit_inferred_properties(StringInfo declaration, HTAB *property_keys, HTAB *property_types)
{
	HASH_SEQ_STATUS scan;
	const char *name;
	const char *names[GQL_DDL_MAX_PROPERTIES];
	int			count = 0;

	if (property_keys == NULL)
		return;
	hash_seq_init(&scan, property_keys);
	while ((name = hash_seq_search(&scan)) != NULL)
		names[count++] = name;
	qsort(names, count, sizeof(names[0]), compare_inferred_keys);
	for (int i = 0; i < count; i++)
	{
		const GqlInferredProperty *property = hash_search(property_types, names[i], HASH_FIND, NULL);

		if (property->type == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("observed GQL property %s has only null values in the source graph",
							quote_identifier(property->name))));
		appendStringInfoString(declaration, i == 0 ? " {" : ", ");
		emit_inferred_identifier(declaration, property->name);
		appendStringInfo(declaration, " %s", property->type);
	}
	appendStringInfoChar(declaration, '}');
}

static const char *
emit_inferred_declaration(HTAB *types, HTAB *property_types)
{
	StringInfoData declaration;
	HASH_SEQ_STATUS scan;
	GqlInferredType *type;
	GqlInferredType *ranked[GQL_DDL_MAX_TYPES];
	int			count = 0;

	hash_seq_init(&scan, types);
	while ((type = hash_seq_search(&scan)) != NULL)
		ranked[count++] = type;

	qsort(ranked, count, sizeof(ranked[0]), compare_inferred_types);
	initStringInfo(&declaration);
	appendStringInfoString(&declaration, "CREATE GRAPH inferred {");
	for (int i = 0; i < count; i++)
	{
		type = ranked[i];
		if (i > 0)
			appendStringInfoString(&declaration, ", ");
		/* Node aliases also let edges require the exact empty label set. */
		if (type->key.kind == ':')
		{
			type->node_number = i + 1;
			appendStringInfo(&declaration, "(_node%d", type->node_number);
			for (int j = 0; j < GQL_MAX_NODE_LABELS && type->key.labels[j][0] != '\0'; j++)
			{
				appendStringInfoString(&declaration, j == 0 ? " :" : "&");
				emit_inferred_identifier(&declaration, type->key.labels[j]);
			}
			emit_inferred_properties(&declaration, type->property_keys, property_types);
			appendStringInfoChar(&declaration, ')');
		}
		else
		{
			GqlInferredPair *pairs[GQL_DDL_MAX_TYPES];
			int			npairs = 0;

			for (GqlInferredPair *pair = type->pairs; pair != NULL; pair = pair->next)
				pairs[npairs++] = pair;
			qsort(pairs, npairs, sizeof(pairs[0]), compare_inferred_pairs);
			for (int j = 0; j < npairs; j++)
			{
				appendStringInfo(&declaration, "%s(_node%d)-[:", j == 0 ? "" : ", ",
								 pairs[j]->source->node_number);
				emit_inferred_identifier(&declaration, type->key.labels[0]);
				emit_inferred_properties(&declaration, type->property_keys, property_types);
				appendStringInfo(&declaration, "]->(_node%d)", pairs[j]->target->node_number);
			}
		}
		if (declaration.len >= GQL_QUERY_MAX_BYTES)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("inferred GQL type declaration exceeds 65536 bytes")));
	}
	appendStringInfoChar(&declaration, '}');
	return declaration.data;
}

static GqlGraphDdl *
infer_graph_declaration(const char *graph, Oid nsp, int metadata_columns, const char **source_out)
{
	Oid			nodes = get_relname_relid("nodes", nsp);
	Oid			edges = get_relname_relid("edges", nsp);
	Oid			argtype = TEXTOID;
	Datum		arg = CStringGetTextDatum(graph);
	const char *node_table = quote_qualified_identifier(graph, "nodes");
	const char *edge_table = quote_qualified_identifier(graph, "edges");
	const char *sql;
	Portal		portal;
	HTAB	   *types;
	HTAB	   *property_types;
	MemoryContext context = CurrentMemoryContext;
	MemoryContext row;
	int			ntypes = 0;
	int			guc_level;

	/* Older closed graphs have enforcement objects but no saved declaration. */
	if (metadata_columns != 2 || OidIsValid(get_relname_relid("_edge_type_keys", nsp)) ||
		OidIsValid(get_relation_constraint_oid(nodes, GQL_GRAPH_TYPE_CHECK, true)) ||
		OidIsValid(get_relation_constraint_oid(edges, GQL_GRAPH_TYPE_CHECK, true)))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("cannot infer a GQL type from a graph with ambiguous closed type metadata")));

	/* This makes PostgreSQL reject active RLS during rewrite; it never bypasses it. */
	guc_level = NewGUCNestLevel();
	set_config_option("row_security", "off", PGC_USERSET, PGC_S_SESSION,
					  GUC_ACTION_SAVE, true, ERROR, false);
	/* Read-only SPI uses the calling statement's snapshot for both reads. */
	if (SPI_execute_with_args("SELECT gql._check_graph($1)", 1, &argtype, &arg, NULL, true, 0) != SPI_OK_SELECT)
		elog(ERROR, "could not validate the GQL inference source");
	SPI_freetuptable(SPI_tuptable);
	sql = psprintf("SELECT n.labels, NULL::pg_catalog.text, NULL::pg_catalog.text[], "
				   "NULL::pg_catalog.text[], n.properties FROM ONLY %s AS n "
				   "UNION ALL SELECT NULL::pg_catalog.text[], e.label, s.labels, t.labels, e.properties "
				   "FROM ONLY %s AS e "
				   "LEFT JOIN ONLY %s AS s ON s.id OPERATOR(gql.=) e.source "
				   "LEFT JOIN ONLY %s AS t ON t.id OPERATOR(gql.=) e.target",
				   node_table, edge_table, node_table, node_table);
	portal = SPI_cursor_open_with_args(NULL, sql, 0, NULL, NULL, NULL, true, 0);
	if (portal == NULL)
		elog(ERROR, "could not scan the GQL inference source");
	types = make_inference_hash("GQL inferred types", sizeof(GqlInferredTypeKey),
								sizeof(GqlInferredType), HASH_BLOBS, context);
	property_types = make_inference_hash("GQL inferred property types", NAMEDATALEN,
										 sizeof(GqlInferredProperty), HASH_STRINGS, context);
	row = AllocSetContextCreate(context, "GQL inference row", ALLOCSET_DEFAULT_SIZES);
	for (;;)
	{
		uint64		fetched;

		SPI_cursor_fetch(portal, true, 128);
		fetched = SPI_processed;
		for (uint64 i = 0; i < fetched; i++)
		{
			MemoryContextSwitchTo(row);
			infer_row(types, property_types, SPI_tuptable->vals[i], SPI_tuptable->tupdesc, context, &ntypes);
			MemoryContextSwitchTo(context);
			MemoryContextReset(row);
		}
		SPI_freetuptable(SPI_tuptable);
		if (fetched == 0)
			break;
	}
	SPI_cursor_close(portal);
	AtEOXact_GUC(true, guc_level);
	MemoryContextDelete(row);
	*source_out = emit_inferred_declaration(types, property_types);
	return gql_parse_graph_ddl(*source_out);
}

static GqlGraphDdl *
load_graph_declaration(const char *graph, const char **source_out)
{
	Oid			relid = gql_lock_graph(graph);
	Relation	metadata = table_open(relid, NoLock);
	TupleDesc	desc = RelationGetDescr(metadata);
	AttrNumber	attnum = get_attnum(relid, GQL_GRAPH_DECLARATION);
	Form_pg_attribute attr;
	Node	   *expr;

	if (!AttributeNumberIsValid(attnum))
	{
		Oid			nsp = RelationGetNamespace(metadata);
		int			columns = desc->natts;

		table_close(metadata, NoLock);
		return infer_graph_declaration(graph, nsp, columns, source_out);
	}
	attr = TupleDescAttr(desc, attnum - 1);
	if (attr->atttypid != TEXTOID || attr->attgenerated != ATTRIBUTE_GENERATED_STORED)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_OBJECT_DEFINITION),
				 errmsg("invalid stored GQL type declaration for %s", quote_identifier(graph))));
	expr = TupleDescGetDefault(desc, attnum);
	table_close(metadata, NoLock);
	return parse_stored_type(expr, quote_identifier(graph), source_out);
}

static void
store_graph_declaration(const char *graph, const char *source)
{
	char	   *sql = psprintf("ALTER TABLE %s ADD COLUMN " GQL_GRAPH_DECLARATION
							  " pg_catalog.text GENERATED ALWAYS AS (%s::pg_catalog.text) STORED",
							  quote_qualified_identifier(graph, "_graph"),
							  quote_literal_cstr(source));

	if (SPI_execute(sql, false, 0) != SPI_OK_UTILITY)
		elog(ERROR, "could not store GQL graph type declaration");
}

static const char *
qualify_graph_type(const GqlGraphTypeName *type)
{
	if (strcmp(type->schema, "pg_temp") == 0 ||
		isAnyTempNamespace(get_namespace_oid(type->schema, true)))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL graph types require a persistent PostgreSQL schema")));
	return quote_qualified_identifier(type->schema, type->name);
}

static void
execute_graph_type_ddl(const GqlGraphDdl *ddl, const char *source, const char *qualified)
{
	char	   *sql;

	lock_ddl_name(psprintf("%s.%s", ddl->type.schema, ddl->type.name), true);
	if (ddl->kind == GQL_CREATE_GRAPH_TYPE)
	{
		HeapTuple	replaced = NULL;

		if (ddl->conditional)
		{
			Oid			nsp = LookupCreationNamespace(ddl->type.schema);
			Oid			oid = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
											  CStringGetDatum(ddl->type.name),
											  ObjectIdGetDatum(nsp));

			if (OidIsValid(oid))
			{
				ReleaseSysCache(fetch_graph_type(oid, qualified));
				ereport(NOTICE,
						(errcode(ERRCODE_DUPLICATE_OBJECT),
						 errmsg("GQL graph type %s already exists, skipping", qualified)));
				return;
			}
		}
		if (ddl->replace)
		{
			get_object_address(OBJECT_SCHEMA, (Node *) makeString(pstrdup(ddl->type.schema)),
							   NULL, AccessShareLock, false);
			LookupCreationNamespace(ddl->type.schema);
			replaced = lock_graph_type(&ddl->type, qualified, AccessExclusiveLock, true);
		}
		if (ddl->copy_from.name != NULL)
		{
			const char *original = qualify_graph_type(&ddl->copy_from);
			HeapTuple	tuple = lock_graph_type(&ddl->copy_from, original,
												AccessShareLock, false);

			/* Persist the validated inline definition, not the COPY OF reference. */
			load_graph_type(tuple, original, &source);
			ReleaseSysCache(tuple);
		}
		else if (ddl->like_graph != NULL)
			load_graph_declaration(ddl->like_graph, &source);
		if (HeapTupleIsValid(replaced))
		{
			ReleaseSysCache(replaced);
			if (SPI_execute(psprintf("DROP DOMAIN %s RESTRICT", qualified), false, 0) != SPI_OK_UTILITY)
				elog(ERROR, "could not drop the replaced GQL graph type");
		}
		sql = psprintf("CREATE DOMAIN %s AS gql." GQL_GRAPH_TYPE_DOMAIN " DEFAULT %s",
					   qualified, quote_literal_cstr(source));
	}
	else
	{
		HeapTuple	tuple = lock_graph_type(&ddl->type, qualified, AccessExclusiveLock,
											ddl->conditional);

		if (!HeapTupleIsValid(tuple))
		{
			ereport(NOTICE,
					(errcode(ERRCODE_UNDEFINED_OBJECT),
					 errmsg("GQL graph type %s does not exist, skipping", qualified)));
			return;
		}
		ReleaseSysCache(tuple);
		sql = psprintf("DROP DOMAIN %s RESTRICT", qualified);
	}
	if (SPI_execute(sql, false, 0) != SPI_OK_UTILITY)
		elog(ERROR, "could not execute named GQL graph type DDL");
}

static void
check_graph_creation_acl(void)
{
	AclResult	aclresult = object_aclcheck(DatabaseRelationId, MyDatabaseId,
											GetUserId(), ACL_CREATE);

	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_DATABASE, get_database_name(MyDatabaseId));
}

static void
check_graph_identity(const char *graph, Oid nsp)
{
	/* Match gql.graphs; deletion also validates the underlying storage. */
	Oid			metadata = get_relname_relid("_graph", nsp);
	Oid			version = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
							  CStringGetDatum("storage_version"),
							  ObjectIdGetDatum(get_namespace_oid("gql", false)));

	if (!OidIsValid(metadata) || get_rel_relkind(metadata) != RELKIND_RELATION ||
		get_atttype(metadata, get_attnum(metadata, "format")) != version)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("schema \"%s\" is not a GQL graph", graph)));
}

static bool
skip_conditional_graph_ddl(const GqlGraphDdl *ddl)
{
	bool		create = ddl->kind != GQL_DROP_GRAPH;
	Oid			nsp;

	if (create)
		check_graph_creation_acl();
	nsp = get_namespace_oid(ddl->name, true);
	if (!OidIsValid(nsp))
	{
		if (!create)
			ereport(NOTICE,
					(errcode(ERRCODE_UNDEFINED_SCHEMA),
					 errmsg("GQL graph \"%s\" does not exist, skipping", ddl->name)));
		return !create;
	}
	check_graph_identity(ddl->name, nsp);
	if (create)
		ereport(NOTICE,
				(errcode(ERRCODE_DUPLICATE_SCHEMA),
				 errmsg("GQL graph \"%s\" already exists, skipping", ddl->name)));
	return create;
}

static Oid
lock_replaced_graph(const char *graph)
{
	ObjectAddress address;

	check_graph_creation_acl();
	address = get_object_address(OBJECT_SCHEMA, (Node *) makeString(pstrdup(graph)),
								 NULL, AccessExclusiveLock, true);
	if (OidIsValid(address.objectId))
	{
		check_graph_identity(graph, address.objectId);
		if (!object_ownercheck(NamespaceRelationId, address.objectId, GetUserId()))
			aclcheck_error(ACLCHECK_NOT_OWNER, OBJECT_SCHEMA, graph);
	}
	return address.objectId;
}

static bool
lock_graph_endpoint_keys(Oid nsp)
{
	Oid			edges = get_relname_relid("edges", nsp);
	Oid			keys = get_relname_relid("_edge_type_keys", nsp);
	Oid			constraint = get_relation_constraint_oid(edges, "gql_edge_type_key", true);
	HeapTuple	tuple;
	Form_pg_constraint fk;
	bool		typed;

	if (!OidIsValid(constraint) || !OidIsValid(keys))
		return false;
	tuple = SearchSysCache1(CONSTROID, ObjectIdGetDatum(constraint));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for graph endpoint constraint %u", constraint);
	fk = (Form_pg_constraint) GETSTRUCT(tuple);
	typed = fk->contype == CONSTRAINT_FOREIGN && fk->confrelid == keys;
	ReleaseSysCache(tuple);
	if (typed)
	{
		LockRelationOid(keys, AccessShareLock);
		if (get_relname_relid("_edge_type_keys", nsp) != keys)
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("GQL graph endpoint storage changed during replacement")));
	}
	return typed;
}

static void
lock_graph_storage_function(Relation edges, Oid nsp, const char *trigger, const char *function)
{
	TriggerDesc *desc = edges->trigdesc;

	for (int i = 0; desc != NULL && i < desc->numtriggers; i++)
	{
		Trigger    *entry = &desc->triggers[i];

		if (strcmp(entry->tgname, trigger) == 0)
		{
			Oid			oid = entry->tgfoid;
			char	   *name;

			LockDatabaseObject(ProcedureRelationId, oid, 0, AccessExclusiveLock);
			name = get_func_name(oid);
			if (name != NULL && strcmp(name, function) == 0 && get_func_namespace(oid) == nsp)
				return;
			break;
		}
	}
	ereport(ERROR,
			(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
			 errmsg("GQL graph storage trigger \"%s\" does not use its expected function", trigger)));
}

static void
drop_replaced_graph(const char *graph, Oid nsp, Oid argtype, Datum name)
{
	static const char *const tables[] = {"_graph", "_ids", "nodes", "edges", "_adj_base", "_adj_delta"};
	StringInfoData sql;
	Relation	edges;
	bool		typed;

	if (SPI_execute_with_args("SELECT gql._check_graph($1)", 1, &argtype, &name, NULL,
							  false, 0) != SPI_OK_SELECT)
		elog(ERROR, "could not validate the replaced GQL graph");
	typed = lock_graph_endpoint_keys(nsp);
	edges = table_open(get_relname_relid("edges", nsp), NoLock);
	lock_graph_storage_function(edges, nsp, "edge_adjacency", "_record_adjacency");
	if (typed)
		lock_graph_storage_function(edges, nsp, "00_edge_type_key", "_sync_edge_type_key");
	table_close(edges, NoLock);

	/* Drop the storage as a set so its internal FKs do not need CASCADE. */
	initStringInfo(&sql);
	appendStringInfoString(&sql, "DROP TABLE ");
	for (int i = 0; i < lengthof(tables); i++)
		appendStringInfo(&sql, "%s%s", i == 0 ? "" : ", ",
						 quote_qualified_identifier(graph, tables[i]));
	if (typed)
		appendStringInfo(&sql, ", %s", quote_qualified_identifier(graph, "_edge_type_keys"));
	appendStringInfo(&sql, " RESTRICT; DROP FUNCTION %s()",
					 quote_qualified_identifier(graph, "_record_adjacency"));
	if (typed)
		appendStringInfo(&sql, ", %s()", quote_qualified_identifier(graph, "_sync_edge_type_key"));
	appendStringInfo(&sql, " RESTRICT; DROP SCHEMA %s RESTRICT", quote_identifier(graph));
	if (SPI_execute(sql.data, false, 0) != SPI_OK_UTILITY)
		elog(ERROR, "could not drop the replaced GQL graph");
}

Datum
pg_gql_execute_ddl(PG_FUNCTION_ARGS)
{
	GqlGraphDdl *ddl;
	GqlGraphDdl *definition = NULL;
	const char *source;
	const char *qualified = NULL;
	Oid			replaced_graph = InvalidOid;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("GQL DDL statement must not be null")));
	if (toast_raw_datum_size(PG_GETARG_DATUM(0)) - VARHDRSZ > GQL_QUERY_MAX_BYTES)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL DDL statement exceeds 65536 bytes")));
	source = text_to_cstring(PG_GETARG_TEXT_PP(0));
	ddl = gql_parse_graph_ddl(source);
	if (ddl->name != NULL)
	{
		lock_ddl_name(ddl->name, false);
		if (ddl->conditional && skip_conditional_graph_ddl(ddl))
			PG_RETURN_VOID();
		if (ddl->replace)
			replaced_graph = lock_replaced_graph(ddl->name);
	}
	if (ddl->type.name != NULL)
		qualified = qualify_graph_type(&ddl->type);

	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL DDL");

	if (ddl->kind == GQL_CREATE_GRAPH_TYPE || ddl->kind == GQL_DROP_GRAPH_TYPE)
		execute_graph_type_ddl(ddl, source, qualified);
	else
	{
		Oid			argtype = TEXTOID;
		Datum		name = CStringGetTextDatum(ddl->name);
		Oid			array_oid = InvalidOid;

		if (ddl->kind == GQL_CREATE_GRAPH_OF_TYPE)
		{
			HeapTuple	tuple = lock_graph_type(&ddl->type, qualified, AccessShareLock, false);

			definition = load_graph_type(tuple, qualified, &source);
			array_oid = ((Form_pg_type) GETSTRUCT(tuple))->typarray;
			ReleaseSysCache(tuple);
		}
		else if (ddl->kind == GQL_CREATE_CLOSED_GRAPH)
			definition = ddl;
		else if (ddl->kind == GQL_CREATE_GRAPH_LIKE)
			definition = load_graph_declaration(ddl->like_graph, &source);

		if (OidIsValid(replaced_graph))
			drop_replaced_graph(ddl->name, replaced_graph, argtype, name);
		if (SPI_execute_with_args(ddl->kind == GQL_DROP_GRAPH
								  ? "SELECT gql.drop_graph($1)" : "SELECT gql.create_graph($1)",
								  1, &argtype, &name, NULL, false, 0) != SPI_OK_SELECT)
			elog(ERROR, "could not execute GQL graph DDL");
		if (OidIsValid(array_oid))
		{
			const char *metadata = quote_qualified_identifier(ddl->name, "_graph");
			char	   *sql;
			Oid			relid;

			/* A nullable array records the dependency without invoking a domain default. */
			sql = psprintf("ALTER TABLE %s ADD COLUMN graph_type %s[]", metadata, qualified);
			if (SPI_execute(sql, false, 0) != SPI_OK_UTILITY)
				elog(ERROR, "could not bind GQL graph type");
			relid = get_relname_relid("_graph", get_namespace_oid(ddl->name, false));
			if (get_atttype(relid, get_attnum(relid, "graph_type")) != array_oid)
				ereport(ERROR,
						(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
						 errmsg("GQL graph type %s changed during binding", qualified)));
		}
		if (definition != NULL)
		{
			add_type_check(ddl->name, definition->node_types, false);
			add_type_check(ddl->name, definition->edge_types, true);
			add_endpoint_checks(ddl->name, definition->edge_types);
			store_graph_declaration(ddl->name, source);
		}
	}
	SPI_finish();
	PG_RETURN_VOID();
}
