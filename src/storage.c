/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/table.h"
#include "access/tableam.h"
#include "access/xact.h"
#include "catalog/namespace.h"
#include "catalog/pg_am_d.h"
#include "catalog/pg_class.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_type.h"
#include "commands/defrem.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "storage/lmgr.h"
#include "utils/acl.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/lsyscache.h"
#include "utils/rel.h"
#include "utils/rls.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"

#include "labels.h"
#include "native/native.h"
#include "query/query.h"
#include "storage.h"
#include "storage_domain.h"

#if PG_VERSION_NUM / 10000 != 18 && PG_VERSION_NUM / 10000 != 19
#error "pg_gql storage currently requires PostgreSQL 18 or 19"
#endif

PG_FUNCTION_INFO_V1(pg_gql_node_am_handler);
PG_FUNCTION_INFO_V1(pg_gql_edge_am_handler);
PG_FUNCTION_INFO_V1(pg_gql_lock_graph);
PG_FUNCTION_INFO_V1(pg_gql_graph_storage_version);
PG_FUNCTION_INFO_V1(pg_gql_reservation_token);
PG_FUNCTION_INFO_V1(pg_gql_is_current_reservation);
PG_FUNCTION_INFO_V1(pg_gql_use_adjacency);
PG_FUNCTION_INFO_V1(pg_gql_valid_node_labels);
PG_FUNCTION_INFO_V1(pg_gql_valid_typed_label);

static unsigned char reservation_token[16];
static bool reservation_valid = false;
static bool reservation_callback_registered = false;

Datum
pg_gql_valid_typed_label(PG_FUNCTION_ARGS)
{
	text	   *label = PG_GETARG_TEXT_PP(0);
	bool		valid = valid_label_name(VARDATA_ANY(label), VARSIZE_ANY_EXHDR(label), true);

	PG_FREE_IF_COPY(label, 0);
	PG_RETURN_BOOL(valid);
}

Datum
pg_gql_valid_node_labels(PG_FUNCTION_ARGS)
{
	ArrayType  *labels = PG_GETARG_ARRAYTYPE_P(0);
	bool		strict_names = PG_NARGS() > 1 && PG_GETARG_BOOL(1);
	Datum	   *values;
	bool		valid = true;
	int			count;
	int			i;

	if (ARR_NDIM(labels) == 0)
	{
		PG_FREE_IF_COPY(labels, 0);
		PG_RETURN_BOOL(true);
	}
	if (ARR_NDIM(labels) != 1 || ARR_LBOUND(labels)[0] != 1 ||
		ARR_DIMS(labels)[0] > GQL_MAX_NODE_LABELS || ARR_HASNULL(labels))
	{
		PG_FREE_IF_COPY(labels, 0);
		PG_RETURN_BOOL(false);
	}

	deconstruct_array_builtin(labels, TEXTOID, &values, NULL, &count);
	for (i = 0; i < count; i++)
	{
		text	   *value = (text *) DatumGetPointer(values[i]);
		Size		size = VARSIZE_ANY_EXHDR(value);
		int			j;

		if (!valid_label_name(VARDATA_ANY(value), size, strict_names))
		{
			valid = false;
			break;
		}
		for (j = 0; j < i; j++)
		{
			text	   *other = (text *) DatumGetPointer(values[j]);

			if (size == VARSIZE_ANY_EXHDR(other) &&
				memcmp(VARDATA_ANY(value), VARDATA_ANY(other), size) == 0)
			{
				valid = false;
				break;
			}
		}
		if (!valid)
			break;
	}
	pfree(values);
	PG_FREE_IF_COPY(labels, 0);
	PG_RETURN_BOOL(valid);
}

static void
reservation_xact_end(XactEvent event, void *arg pg_attribute_unused())
{
	if (event == XACT_EVENT_COMMIT || event == XACT_EVENT_ABORT ||
		event == XACT_EVENT_PREPARE)
		reservation_valid = false;
}

Datum
pg_gql_reservation_token(PG_FUNCTION_ARGS pg_attribute_unused())
{
	bytea	   *result;

	if (!reservation_callback_registered)
	{
		RegisterXactCallback(reservation_xact_end, NULL);
		reservation_callback_registered = true;
	}
	if (!reservation_valid)
	{
		if (!pg_strong_random(reservation_token, sizeof(reservation_token)))
			ereport(ERROR,
					(errcode(ERRCODE_INTERNAL_ERROR),
					 errmsg("could not generate graph reservation token")));
		reservation_valid = true;
	}
	result = palloc(VARHDRSZ + sizeof(reservation_token));
	SET_VARSIZE(result, VARHDRSZ + sizeof(reservation_token));
	memcpy(VARDATA(result), reservation_token, sizeof(reservation_token));
	PG_RETURN_BYTEA_P(result);
}

Datum
pg_gql_is_current_reservation(PG_FUNCTION_ARGS)
{
	bytea	   *token = PG_GETARG_BYTEA_PP(0);

	if (VARSIZE_ANY_EXHDR(token) != sizeof(reservation_token))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid graph reservation token length")));
	PG_RETURN_BOOL(reservation_valid &&
				   memcmp(VARDATA_ANY(token), reservation_token,
						  sizeof(reservation_token)) == 0);
}

Datum
pg_gql_node_am_handler(PG_FUNCTION_ARGS pg_attribute_unused())
{
	PG_RETURN_POINTER(gql_GetHeapamTableAmRoutine());
}

Datum
pg_gql_edge_am_handler(PG_FUNCTION_ARGS pg_attribute_unused())
{
	PG_RETURN_POINTER(gql_GetHeapamTableAmRoutine());
}

bool
gql_adjacency_allowed(const char *graph)
{
	Oid			namespace_oid = get_namespace_oid(graph, false);
	const char *const names[] = {"nodes", "edges", "_adj_base", "_adj_delta"};
	int			i;

	/* Private chunks may contain several tenants; never expose them via RLS. */
	if (!object_ownercheck(NamespaceRelationId, namespace_oid, GetUserId()))
		return false;
	for (i = 0; i < lengthof(names); i++)
	{
		Oid			relation_oid = get_relname_relid(names[i], namespace_oid);

		if (!OidIsValid(relation_oid))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_TABLE),
					 errmsg("graph relation %s does not exist", names[i])));
		if (check_enable_rls(relation_oid, InvalidOid, true) == RLS_ENABLED ||
			object_aclcheck(RelationRelationId, relation_oid, GetUserId(),
							ACL_SELECT) != ACLCHECK_OK)
			return false;
	}
	return true;
}

Datum
pg_gql_use_adjacency(PG_FUNCTION_ARGS)
{
	PG_RETURN_BOOL(gql_adjacency_allowed(text_to_cstring(PG_GETARG_TEXT_PP(0))));
}

static const char *const graph_storage_tables[] = {
	"_graph", "_ids", "nodes", "edges", "_adj_base", "_adj_delta"
};

static void
check_graph_schema_usage(const char *graph_name, Oid namespace_oid, bool request)
{
	AclResult	aclresult = object_aclcheck(NamespaceRelationId, namespace_oid,
											GetUserId(), ACL_USAGE);

	if (aclresult != ACLCHECK_OK)
	{
		if (request)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errmsg("permission denied to read a GQL graph"),
					 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errhint("USAGE privilege is required on schema \"%s\".", graph_name)));
		aclcheck_error(aclresult, OBJECT_SCHEMA, graph_name);
	}
}

static void
check_graph_table_select(const char *graph_name, const char *table_name, Oid relation_oid,
						 bool request)
{
	/* pg_class_aclmask also accounts for pg_read_all_data. */
	AclResult	aclresult = pg_class_aclmask(relation_oid, GetUserId(), ACL_SELECT,
										  ACLMASK_ANY) ? ACLCHECK_OK : ACLCHECK_NO_PRIV;

	if (aclresult != ACLCHECK_OK)
	{
		if (request)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errmsg("permission denied to read a GQL graph"),
					 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errhint("SELECT privilege is required on %s.",
							 quote_qualified_identifier(graph_name, table_name))));
		aclcheck_error(aclresult, OBJECT_TABLE, table_name);
	}
}

void
gql_check_graph_read_acl(const char *graph_name, Oid namespace_oid)
{
	check_graph_schema_usage(graph_name, namespace_oid, true);
	for (int i = 0; i < lengthof(graph_storage_tables); i++)
	{
		const char *table_name = graph_storage_tables[i];
		Oid			relation_oid;

		if (!graph_table_requires_select(i))
			continue;
		relation_oid = get_relname_relid(table_name, namespace_oid);
		if (OidIsValid(relation_oid))
			check_graph_table_select(graph_name, table_name, relation_oid, true);
	}
}

Oid
gql_lock_graph(const char *graph_name, const char **version, bool request)
{
	/*
	 * Resolve and lock the target graph schema, verify that every required
	 * backing storage table and column matches the expected pggql catalog
	 * layout, and read the active storage format version from metadata.
	 */
	Oid			namespace_oid;
	Oid			gql_namespace;
	Oid			format_type;
	Oid			property_type = InvalidOid;
	Oid			metadata_oid = InvalidOid;
	bool		has_edge_direction = false;
	bool		has_incarnation = false;
	int			i;

	if (graph_name[0] == '\0' || strlen(graph_name) >= NAMEDATALEN)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("graph name must contain 1 to %d bytes", NAMEDATALEN - 1)));

	namespace_oid = get_namespace_oid(graph_name, false);
	check_graph_schema_usage(graph_name, namespace_oid, request);
	LockDatabaseObject(NamespaceRelationId, namespace_oid, 0, AccessShareLock);
	gql_namespace = get_namespace_oid("gql", false);
	format_type = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
								 CStringGetDatum("storage_version"),
								 ObjectIdGetDatum(gql_namespace));

	for (i = 0; i < lengthof(graph_storage_tables); i++)
	{
		const char *table_name = graph_storage_tables[i];
		Oid			relation_oid = get_relname_relid(table_name, namespace_oid);
		Oid			am_oid = HEAP_TABLE_AM_OID;
		Relation	relation;

		if (!OidIsValid(relation_oid))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_TABLE),
					 errmsg("graph relation %s does not exist",
							quote_qualified_identifier(graph_name, table_name))));
		if (i == 2 || i == 3)
			am_oid = get_table_am_oid(i == 2 ? "graph_node_am" : "graph_edge_am",
									 false);
		relation = table_open(relation_oid, AccessShareLock);
		if (graph_table_requires_select(i))
			check_graph_table_select(graph_name, table_name, relation_oid, request);
		if (RelationGetNamespace(relation) != namespace_oid ||
			strcmp(RelationGetRelationName(relation), table_name) != 0 ||
			relation->rd_rel->relkind != RELKIND_RELATION ||
			relation->rd_rel->relpersistence != RELPERSISTENCE_PERMANENT ||
			relation->rd_rel->relam != am_oid ||
			(i == 0 &&
			 get_atttype(relation_oid, get_attnum(relation_oid, "format")) != format_type))
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("graph relation %s has an unsupported storage layout",
							quote_qualified_identifier(graph_name, table_name))));
		if (i == 0)
		{
			if (relation->rd_rel->relrowsecurity || relation->rd_rel->relforcerowsecurity)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("row security on shared graph metadata is not supported")));
			metadata_oid = relation_oid;
		}
		if (i == 2 || i == 3)
		{
			Oid			type = get_atttype(relation_oid, get_attnum(relation_oid, "properties"));
			AttrNumber	incarnation = get_attnum(relation_oid, "_incarnation");
			bool		present = AttributeNumberIsValid(incarnation);

			if (!OidIsValid(type) ||
				(i == 2 && type != JSONBOID &&
				 type != GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
										CStringGetDatum("property_map"), ObjectIdGetDatum(gql_namespace))) ||
				(i == 3 && type != property_type))
				ereport(ERROR,
						(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
						 errmsg("graph relation %s has an unsupported property column type",
								quote_qualified_identifier(graph_name, table_name))));
			property_type = type;
			if ((i == 3 && has_incarnation != present) ||
				(present && (property_type == JSONBOID ||
							 get_atttype(relation_oid, incarnation) != UUIDOID ||
							 !TupleDescAttr(RelationGetDescr(relation), incarnation - 1)->attnotnull)))
				ereport(ERROR,
						(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
						 errmsg("graph relation %s has an unsupported element incarnation column",
								quote_qualified_identifier(graph_name, table_name))));
			has_incarnation = present;
		}
		if (i == 3)
		{
			AttrNumber	directed = get_attnum(relation_oid, "directed");

			has_edge_direction = AttributeNumberIsValid(directed);
			if ((has_incarnation && !has_edge_direction) ||
				(has_edge_direction &&
				 (property_type == JSONBOID || get_atttype(relation_oid, directed) != BOOLOID)))
				ereport(ERROR,
						(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
						 errmsg("graph relation %s has an unsupported edge orientation column",
								quote_qualified_identifier(graph_name, table_name))));
		}

		/* Keep the layout/policy stable until the transaction finishes. */
		table_close(relation, NoLock);
	}

	*version = has_incarnation ? GQL_FORMAT_TYPED_INCARNATION :
		has_edge_direction ? GQL_FORMAT_TYPED_DIRECTION :
		property_type != JSONBOID ? GQL_FORMAT_TYPED : GQL_FORMAT_JSONB;
	return metadata_oid;
}

Datum
pg_gql_lock_graph(PG_FUNCTION_ARGS)
{
	const char *version;
	bool		request = PG_NARGS() > 1 && !PG_ARGISNULL(1) && PG_GETARG_BOOL(1);

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("graph name must not be null")));
	gql_lock_graph(text_to_cstring(PG_GETARG_TEXT_PP(0)), &version, request);
	PG_RETURN_TEXT_P(cstring_to_text(version));
}

/* A graph has exactly one format row, of type gql.storage_version. */
static bool
graph_format_matches(Relation metadata, AttrNumber format_attnum,
					 Snapshot snapshot, const char *expected, bool *empty)
{
	TupleTableSlot *slot;
	TableScanDesc scan;
	bool		matches = false;

	slot = table_slot_create(metadata, NULL);
	scan = gql_table_beginscan(metadata, snapshot, 0, NULL);
	*empty = !table_scan_getnextslot(scan, ForwardScanDirection, slot);
	if (!*empty)
	{
		bool		isnull;
		Datum		datum = slot_getattr(slot, format_attnum, &isnull);

		if (!isnull)
		{
			Oid			typoutput;
			bool		typIsVarlena;
			char	   *format;

			getTypeOutputInfo(TupleDescAttr(slot->tts_tupleDescriptor, format_attnum - 1)->atttypid,
							  &typoutput, &typIsVarlena);
			format = OidOutputFunctionCall(typoutput, datum);
			matches = strcmp(format, expected) == 0 &&
				!table_scan_getnextslot(scan, ForwardScanDirection, slot);
			pfree(format);
		}
	}
	table_endscan(scan);
	ExecDropSingleTupleTableSlot(slot);
	return matches;
}

const char *
gql_graph_storage_version(const char *graph_name, bool require_jsonb, bool request)
{
	const char *expected;
	Oid			metadata_oid;
	Relation	metadata;
	AttrNumber	format_attnum;
	bool		empty;
	bool		valid;
	bool		stale;

	if (graph_name == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("graph name must not be null")));
	metadata_oid = gql_lock_graph(graph_name, &expected, request);
	metadata = table_open(metadata_oid, AccessShareLock);
	format_attnum = get_attnum(metadata_oid, "format");
	if (format_attnum == InvalidAttrNumber)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_COLUMN),
				 errmsg("column \"format\" of relation \"%s\" does not exist",
						RelationGetRelationName(metadata))));

	valid = graph_format_matches(metadata, format_attnum, GetActiveSnapshot(),
								 expected, &empty);
	/*
	 * Catalog lookup can select a newly created or replaced relation whose
	 * contents postdate the active snapshot. Use SnapshotSelf only to
	 * distinguish that conflict from broken metadata. It must never allow
	 * the request to read or change a graph outside its original snapshot.
	 */
	stale = empty && graph_format_matches(metadata, format_attnum, SnapshotSelf,
										 expected, &empty);
	table_close(metadata, AccessShareLock);

	if (stale)
		ereport(ERROR,
				(errcode(ERRCODE_T_R_SERIALIZATION_FAILURE),
				 errmsg("GQL graph metadata is newer than the active snapshot"),
				 errhint("Retry the transaction.")));
	if (!valid)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("unsupported or missing graph storage version")));
	if (require_jsonb && strcmp(expected, GQL_FORMAT_JSONB) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("this operation requires JSONB graph properties")));
	return expected;
}

Datum
pg_gql_graph_storage_version(PG_FUNCTION_ARGS)
{
	const char *graph_name = PG_ARGISNULL(0) ? NULL : text_to_cstring(PG_GETARG_TEXT_PP(0));
	bool		require_jsonb = PG_NARGS() > 1 && !PG_ARGISNULL(1) && PG_GETARG_BOOL(1);
	bool		request = PG_NARGS() > 2 && !PG_ARGISNULL(2) && PG_GETARG_BOOL(2);

	PG_RETURN_TEXT_P(cstring_to_text(gql_graph_storage_version(graph_name, require_jsonb, request)));
}
