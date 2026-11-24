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
#include "utils/syscache.h"

#include "labels.h"
#include "native/native.h"
#include "storage.h"

#if PG_VERSION_NUM / 10000 != 18
#error "pg_gql storage currently requires PostgreSQL 18"
#endif

PG_FUNCTION_INFO_V1(pg_gql_node_am_handler);
PG_FUNCTION_INFO_V1(pg_gql_edge_am_handler);
PG_FUNCTION_INFO_V1(pg_gql_lock_graph);
PG_FUNCTION_INFO_V1(pg_gql_reservation_token);
PG_FUNCTION_INFO_V1(pg_gql_is_current_reservation);
PG_FUNCTION_INFO_V1(pg_gql_use_adjacency);
PG_FUNCTION_INFO_V1(pg_gql_valid_node_labels);

static unsigned char reservation_token[16];
static bool reservation_valid = false;
static bool reservation_callback_registered = false;

Datum
pg_gql_valid_node_labels(PG_FUNCTION_ARGS)
{
	ArrayType  *labels = PG_GETARG_ARRAYTYPE_P(0);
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

		if (size == 0 || size >= NAMEDATALEN)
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
reservation_xact_end(XactEvent event, void *arg)
{
	if (event == XACT_EVENT_COMMIT || event == XACT_EVENT_ABORT ||
		event == XACT_EVENT_PREPARE)
		reservation_valid = false;
}

Datum
pg_gql_reservation_token(PG_FUNCTION_ARGS)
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
pg_gql_node_am_handler(PG_FUNCTION_ARGS)
{
	PG_RETURN_POINTER(gql_GetHeapamTableAmRoutine());
}

Datum
pg_gql_edge_am_handler(PG_FUNCTION_ARGS)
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

Oid
gql_lock_graph(const char *graph_name)
{
	static const char *const names[] = {
		"_graph", "_ids", "nodes", "edges", "_adj_base", "_adj_delta"
	};
	Oid			namespace_oid;
	Oid			format_type;
	Oid			metadata_oid = InvalidOid;
	AclResult	aclresult;
	int			i;

	if (graph_name[0] == '\0' || strlen(graph_name) >= NAMEDATALEN)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("graph name must contain 1 to %d bytes", NAMEDATALEN - 1)));

	namespace_oid = get_namespace_oid(graph_name, false);
	aclresult = object_aclcheck(NamespaceRelationId, namespace_oid,
							   GetUserId(), ACL_USAGE);
	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_SCHEMA, graph_name);

	LockDatabaseObject(NamespaceRelationId, namespace_oid, 0, AccessShareLock);
	format_type = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
								 CStringGetDatum("storage_version"),
								 ObjectIdGetDatum(get_namespace_oid("gql", false)));

	for (i = 0; i < lengthof(names); i++)
	{
		Oid			relation_oid = get_relname_relid(names[i], namespace_oid);
		Oid			am_oid = HEAP_TABLE_AM_OID;
		Relation	relation;

		if (!OidIsValid(relation_oid))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_TABLE),
					 errmsg("graph relation %s does not exist",
							quote_qualified_identifier(graph_name, names[i]))));
		if (i == 2 || i == 3)
			am_oid = get_table_am_oid(i == 2 ? "graph_node_am" : "graph_edge_am",
									 false);
		relation = table_open(relation_oid, AccessShareLock);
		if (i == 0 || i == 2 || i == 3)
		{
			aclresult = object_aclcheck(RelationRelationId, relation_oid,
									   GetUserId(), ACL_SELECT);
			if (aclresult != ACLCHECK_OK)
				aclcheck_error(aclresult, OBJECT_TABLE, names[i]);
		}
		if (RelationGetNamespace(relation) != namespace_oid ||
			strcmp(RelationGetRelationName(relation), names[i]) != 0 ||
			relation->rd_rel->relkind != RELKIND_RELATION ||
			relation->rd_rel->relpersistence != RELPERSISTENCE_PERMANENT ||
			relation->rd_rel->relam != am_oid ||
			(i == 0 &&
			 get_atttype(relation_oid, get_attnum(relation_oid, "format")) != format_type))
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("graph relation %s has an unsupported storage layout",
							quote_qualified_identifier(graph_name, names[i]))));
		if (i == 0)
		{
			if (relation->rd_rel->relrowsecurity || relation->rd_rel->relforcerowsecurity)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("row security on shared graph metadata is not supported")));
			metadata_oid = relation_oid;
		}

		/* Keep the layout/policy stable until the transaction finishes. */
		table_close(relation, NoLock);
	}

	return metadata_oid;
}

Datum
pg_gql_lock_graph(PG_FUNCTION_ARGS)
{
	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("graph name must not be null")));
	gql_lock_graph(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	PG_RETURN_VOID();
}
