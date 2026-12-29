/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/detoast.h"
#include "access/genam.h"
#include "access/htup_details.h"
#include "access/stratnum.h"
#include "access/table.h"
#include "access/xact.h"
#include "catalog/namespace.h"
#include "catalog/objectaccess.h"
#include "catalog/objectaddress.h"
#include "catalog/pg_authid_d.h"
#include "catalog/pg_class_d.h"
#include "catalog/pg_collation_d.h"
#include "catalog/pg_constraint.h"
#include "catalog/pg_database_d.h"
#include "catalog/pg_language_d.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_proc_d.h"
#include "catalog/pg_type.h"
#include "commands/comment.h"
#include "commands/dbcommands.h"
#include "commands/proclang.h"
#include "common/cryptohash.h"
#include "common/hashfn.h"
#include "common/sha2.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "parser/parse_func.h"
#include "storage/lmgr.h"
#include "utils/acl.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/fmgroids.h"
#include "utils/guc.h"
#include "utils/hsearch.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/rel.h"
#include "utils/resowner.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"

#include "../storage.h"
#include "query.h"

PG_FUNCTION_INFO_V1(pg_gql_execute_ddl);
PG_FUNCTION_INFO_V1(pg_gql_revalidate_graph_type);
PG_FUNCTION_INFO_V1(pg_gql_lock_graph_ddl);
PG_FUNCTION_INFO_V1(pg_gql_prepare_graph_storage);
PG_FUNCTION_INFO_V1(pg_gql_check_graph_catalog_name);
PG_FUNCTION_INFO_V1(pg_gql_catalog_graph_name);

#define GQL_GRAPH_TYPE_DOMAIN "_graph_type_definition"
#define GQL_GRAPH_DECLARATION "_type_declaration"
#define GQL_GRAPH_TYPE_CHECK "gql_graph_type"
#define GQL_GRAPH_ALIAS_PREFIX "_pggql_"
#define GQL_GRAPH_NAME_MARKER "pggql logical graph: "
#define GQL_GRAPH_RETIRED_MARKER "pggql retired graph"
#define GQL_GRAPH_INSTANCE_MARKER "pggql graph instance: "
#define GQL_GRAPH_ALIAS_RETRY_START (NAMEDATALEN - sizeof("_00000000"))

StaticAssertDecl(NAMEDATALEN - sizeof(GQL_GRAPH_ALIAS_PREFIX) <= 2 * PG_SHA256_DIGEST_LENGTH,
				 "GQL graph storage alias exceeds SHA-256 digest");
StaticAssertDecl(GQL_GRAPH_ALIAS_RETRY_START > sizeof(GQL_GRAPH_ALIAS_PREFIX) - 1,
				 "GQL graph retry alias has no hash prefix");

static const char graph_alias_hex[] = "0123456789abcdef";

typedef struct GqlInferredTypeKey
{
	char		kind;			/* ':' for nodes (first), '>' for edges. */
	char		labels[GQL_MAX_NODE_LABELS][GQL_IDENTIFIER_BUFSIZE];	/* Sorted, zero-padded decoded names. */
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
	char		name[GQL_IDENTIFIER_BUFSIZE];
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

static bool
graph_alias_spelling(const char *name)
{
	const size_t prefix = strlen(GQL_GRAPH_ALIAS_PREFIX);
	size_t		hex;

	if (strlen(name) != NAMEDATALEN - 1 ||
		strncmp(name, GQL_GRAPH_ALIAS_PREFIX, prefix) != 0)
		return false;
	hex = strspn(name + prefix, graph_alias_hex);
	return hex == NAMEDATALEN - 1 - prefix ||
		(prefix + hex == GQL_GRAPH_ALIAS_RETRY_START && name[GQL_GRAPH_ALIAS_RETRY_START] == '_' &&
		 strspn(name + GQL_GRAPH_ALIAS_RETRY_START + 1, graph_alias_hex) == 8);
}

static char *
graph_storage_alias(const char *name)
{
	const size_t prefix = strlen(GQL_GRAPH_ALIAS_PREFIX);
	uint8		hash[PG_SHA256_DIGEST_LENGTH];
	pg_cryptohash_ctx *ctx;
	char	   *schema;

	ctx = pg_cryptohash_create(PG_SHA256);
	if (ctx == NULL)
		elog(ERROR, "could not allocate GQL graph name hash context");
	if (pg_cryptohash_init(ctx) < 0 ||
		pg_cryptohash_update(ctx, (const uint8 *) name, strlen(name)) < 0 ||
		pg_cryptohash_final(ctx, hash, sizeof(hash)) < 0)
		elog(ERROR, "could not derive GQL graph storage alias: %s", pg_cryptohash_error(ctx));
	pg_cryptohash_free(ctx);
	schema = palloc(NAMEDATALEN);
	memcpy(schema, GQL_GRAPH_ALIAS_PREFIX, prefix);
	for (size_t i = 0; i < NAMEDATALEN - 1 - prefix; i++)
		schema[prefix + i] = graph_alias_hex[(i & 1) ? hash[i / 2] & 15 : hash[i / 2] >> 4];
	schema[NAMEDATALEN - 1] = '\0';
	return schema;
}

static void
set_graph_retry_alias(char *alias, uint32 ordinal)
{
	snprintf(alias + GQL_GRAPH_ALIAS_RETRY_START, NAMEDATALEN - GQL_GRAPH_ALIAS_RETRY_START,
			 "_%08x", ordinal);
}

static bool
graph_storage_alias_matches(const char *schema, const char *primary)
{
	return strcmp(schema, primary) == 0 ||
		(graph_alias_spelling(schema) && schema[GQL_GRAPH_ALIAS_RETRY_START] == '_' &&
		 strncmp(schema, primary, GQL_GRAPH_ALIAS_RETRY_START) == 0);
}

static bool
graph_storage_unavailable(Oid metadata, AttrNumber format, bool listing)
{
	char	   *comment = AttributeNumberIsValid(format) ?
		GetComment(metadata, RelationRelationId, format) : NULL;
	bool		retired = comment != NULL && strcmp(comment, GQL_GRAPH_RETIRED_MARKER) == 0;

	/* A host rename can move a marked graph out of its alias range. Do
	 * not publish or resolve that storage as a new direct graph. */
	if (comment && strncmp(comment, GQL_GRAPH_NAME_MARKER, sizeof(GQL_GRAPH_NAME_MARKER) - 1) == 0)
	{
		const char *name = comment + sizeof(GQL_GRAPH_NAME_MARKER) - 1;
		const char *schema = get_namespace_name(get_rel_namespace(metadata));

		if (!schema || !*name || gql_identifier_too_long(name, strlen(name)) ||
			!graph_storage_alias_matches(schema, graph_storage_alias(name)))
		{
			if (!listing)
				ereport(ERROR,
						(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
						 errmsg("invalid GQL graph name metadata in storage relation %u", metadata)));
			retired = true;
		}
	}
	if (comment != NULL)
		pfree(comment);
	return retired;
}

static bool
has_graph_identity(Oid nsp)
{
	/* Match gql.graphs; graph access also validates the underlying storage. */
	Oid			metadata = get_relname_relid("_graph", nsp);
	Oid			version;
	AttrNumber	format;

	if (!OidIsValid(metadata) || get_rel_relkind(metadata) != RELKIND_RELATION)
		return false;
	version = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
							 CStringGetDatum("storage_version"),
							 ObjectIdGetDatum(get_namespace_oid("gql", false)));
	format = get_attnum(metadata, "format");
	return OidIsValid(version) && get_atttype(metadata, format) == version &&
		!graph_storage_unavailable(metadata, format, false);
}

static const char *
stored_graph_name(const char *schema, Oid nsp)
{
	Oid			metadata;
	AttrNumber	format;
	const char *description;
	const char *name;
	const char *candidate;

	if (!graph_alias_spelling(schema))
		return NULL;
	metadata = get_relname_relid("_graph", nsp);
	if (!OidIsValid(metadata))
		return NULL;
	format = get_attnum(metadata, "format");
	if (format == InvalidAttrNumber)
		return NULL;
	description = GetComment(metadata, RelationRelationId, format);
	if (description == NULL ||
		strncmp(description, GQL_GRAPH_NAME_MARKER, strlen(GQL_GRAPH_NAME_MARKER)) != 0)
		return NULL;
	name = description + strlen(GQL_GRAPH_NAME_MARKER);
	candidate = graph_storage_alias(name);
	if (!graph_storage_alias_matches(schema, candidate) ||
		gql_identifier_too_long(name, strlen(name)))
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("invalid GQL graph name metadata in schema \"%s\"", schema)));
	return name;
}

static void
report_ambiguous_graph(const char *name)
{
	ereport(ERROR,
			(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
			 errmsg("multiple storage schemas identify GQL graph \"%s\"", name),
			 errhint("Restore unique PostgreSQL schema names and the original managed graph comments.")));
}

/* Remember only the absence of any possible namespace for one short
 * name. Never cache a graph, a marker, or an occupied alias. COMMENT
 * and relation changes can therefore change the next lookup freely. */
static char empty_alias_name[NAMEDATALEN];
static uint64 namespace_epoch;

static void
forget_empty_alias(Datum arg, int cacheid, uint32 hashvalue)
{
	(void) arg;
	(void) cacheid;
	(void) hashvalue;
	empty_alias_name[0] = '\0';
	namespace_epoch++;
}

static bool
no_graph_alias(const char *name)
{
	return empty_alias_name[0] != '\0' && strcmp(empty_alias_name, name) == 0;
}

static const char *
find_mapped_graph_schema(const char *name, const char *primary, bool *ambiguous)
{
	static bool registered;
	uint64		epoch;
	bool		empty;
	Oid			nsp;
	const char *stored;
	Relation	catalog;
	NameData	first;
	NameData	last;
	ScanKeyData keys[2];
	SysScanDesc scan;
	HeapTuple	tuple;
	const char *schema = NULL;

	if (!registered)
	{
		CacheRegisterSyscacheCallback(NAMESPACENAME, forget_empty_alias, (Datum) 0);
		registered = true;
	}
	epoch = namespace_epoch;
	nsp = get_namespace_oid(primary, true);
	empty = !OidIsValid(nsp);
	stored = !empty && has_graph_identity(nsp) ? stored_graph_name(primary, nsp) : NULL;
	if (stored != NULL && strcmp(stored, name) == 0)
		schema = primary;

	/* Search the hash prefix, not just consecutive slots: SQL schemas can disappear. */
	namestrcpy(&first, primary);
	namestrcpy(&last, primary);
	set_graph_retry_alias(NameStr(first), 0);
	set_graph_retry_alias(NameStr(last), PG_UINT32_MAX);
	ScanKeyEntryInitialize(&keys[0], 0, Anum_pg_namespace_nspname, BTGreaterEqualStrategyNumber,
						   InvalidOid, C_COLLATION_OID, F_NAMEGE, NameGetDatum(&first));
	ScanKeyEntryInitialize(&keys[1], 0, Anum_pg_namespace_nspname, BTLessEqualStrategyNumber,
						   InvalidOid, C_COLLATION_OID, F_NAMELE, NameGetDatum(&last));
	catalog = table_open(NamespaceRelationId, AccessShareLock);
	scan = systable_beginscan(catalog, NamespaceNameIndexId, true, NULL, lengthof(keys), keys);
	while (HeapTupleIsValid(tuple = systable_getnext(scan)))
	{
		Form_pg_namespace entry = (Form_pg_namespace) GETSTRUCT(tuple);
		const char *candidate = NameStr(entry->nspname);

		empty = false;
		if (!graph_storage_alias_matches(candidate, primary) || !has_graph_identity(entry->oid))
			continue;
		stored = stored_graph_name(candidate, entry->oid);
		if (stored != NULL && strcmp(stored, name) == 0)
		{
			if (schema != NULL)
			{
				if (ambiguous != NULL)
					*ambiguous = true;
				else
					report_ambiguous_graph(name);
				break;
			}
			schema = pstrdup(candidate);
		}
	}
	systable_endscan(scan);
	table_close(catalog, AccessShareLock);
	/* Ignore a negative result if invalidations arrived during the scan. */
	if (empty && epoch == namespace_epoch && strlen(name) < NAMEDATALEN)
		strlcpy(empty_alias_name, name, sizeof(empty_alias_name));
	return schema;
}

static const char *
allocate_graph_retry_alias(const char *name)
{
	char	   *schema = graph_storage_alias(name);

	for (uint32 ordinal = 0;; ordinal++)
	{
		CHECK_FOR_INTERRUPTS();
		set_graph_retry_alias(schema, ordinal);
		if (!OidIsValid(get_namespace_oid(schema, true)))
		{
			lock_ddl_name(schema, false);
			if (!OidIsValid(get_namespace_oid(schema, true)))
				return schema;
		}
		if (ordinal == PG_UINT32_MAX)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("no available storage schema for GQL graph \"%s\"", name)));
	}
}

Datum
pg_gql_lock_graph_ddl(PG_FUNCTION_ARGS)
{
	lock_ddl_name(text_to_cstring(PG_GETARG_TEXT_PP(0)), false);
	PG_RETURN_VOID();
}

static void
check_graph_creation_acl(bool request)
{
	AclResult	aclresult = object_aclcheck(DatabaseRelationId, MyDatabaseId,
											GetUserId(), ACL_CREATE);

	if (aclresult != ACLCHECK_OK)
	{
		if (request)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errmsg("permission denied to create a GQL graph"),
					 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errhint("CREATE privilege is required on database \"%s\".", get_database_name(MyDatabaseId))));
		aclcheck_error(aclresult, OBJECT_DATABASE, get_database_name(MyDatabaseId));
	}
}

static void
check_catalog_helper_acl(const char *name, int nargs, Oid *argtypes)
{
	Oid			function = LookupFuncName(list_make2(makeString("gql"), makeString(pstrdup(name))),
										  nargs, argtypes, false);
	AclResult	aclresult = object_aclcheck(ProcedureRelationId, function, GetUserId(), ACL_EXECUTE);

	if (aclresult != ACLCHECK_OK)
		aclcheck_error(aclresult, OBJECT_FUNCTION, name);
}

/* ALTER DEFAULT PRIVILEGES can even revoke the creator's own rights.
 * A new storage schema has no per-schema defaults. Respect inherited
 * grants and PostgreSQL's predefined data roles as well as direct ACLs. */
static bool
new_graph_privileges(ObjectType kind, AclMode required)
{
	Oid			role = GetUserId();
	Acl		   *acl;
	AclMode		held;

	if (superuser())
		return true;
	acl = get_user_default_acl(kind, role, InvalidOid);
	if (!acl)
		return true;
	if (kind == OBJECT_FUNCTION)
	{
		/* _create_graph_storage revokes PUBLIC before CREATE TRIGGER. */
		AclItem    *items = ACL_DAT(acl);

		for (int i = 0; i < ACL_NUM(acl); i++)
			if (items[i].ai_grantee == ACL_ID_PUBLIC)
				ACLITEM_SET_PRIVS(items[i], 0);
	}
	held = aclmask(acl, role, role, required, ACLMASK_ALL);
	pfree(acl);
	if (held != required)
	{
		if (kind == OBJECT_SCHEMA && (has_privs_of_role(role, ROLE_PG_READ_ALL_DATA) ||
									  has_privs_of_role(role, ROLE_PG_WRITE_ALL_DATA)))
			held |= ACL_USAGE;
		else if (kind == OBJECT_TABLE)
		{
			if (has_privs_of_role(role, ROLE_PG_READ_ALL_DATA))
				held |= ACL_SELECT;
			if (has_privs_of_role(role, ROLE_PG_WRITE_ALL_DATA))
				held |= ACL_INSERT;
		}
	}
	return (held & required) == required;
}

/*
 * Check the storage entry points before the first catalog mutation. A later
 * permission failure rolls back the catalog but cannot undo, for example, a
 * sequence advance by a DROP event trigger during OR REPLACE.
 */
static void
check_graph_creation_helper_acl(void)
{
	Oid			schema = get_namespace_oid("gql", false);
	Oid			version = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
										 CStringGetDatum("storage_version"), ObjectIdGetDatum(schema));
	Oid			create_args[] = {TEXTOID, TEXTOID, version, BOOLOID, BOOLOID};
	Oid			prepare_args[] = {TEXTOID, TEXTOID, BOOLOID, BOOLOID};
	Oid			check_args[] = {TEXTOID, BOOLOID};
	Oid			required_types[] = {
		version, INT8OID,
		GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid, CStringGetDatum("graphid"), ObjectIdGetDatum(schema)),
		TEXTOID, BYTEAOID,
		GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid, CStringGetDatum("property_map"), ObjectIdGetDatum(schema)),
		UUIDOID, BOOLOID, TRIGGEROID
	};
	AclResult	acl;

	check_catalog_helper_acl("create_graph", 1, create_args);
	check_catalog_helper_acl("_create_graph_storage", lengthof(create_args), create_args);
	check_catalog_helper_acl("_prepare_graph_storage", lengthof(prepare_args), prepare_args);
	check_catalog_helper_acl("_check_graph_catalog_name", lengthof(check_args), check_args);
	/* CREATE TRIGGER requires EXECUTE even for a new, empty graph. */
	check_catalog_helper_acl("_immutable_entity", 0, NULL);
	check_catalog_helper_acl("_fresh_id", 0, NULL);
	check_catalog_helper_acl("_visible_endpoints", 0, NULL);
	check_catalog_helper_acl("_protect_ids", 0, NULL);
	check_catalog_helper_acl("_reject_truncate", 0, NULL);

	/* GG01 requests create native-typed-v3 storage. PostgreSQL requires
	 * USAGE on column types and on the language and result type of the
	 * per-graph adjacency function. Check before an implicit DROP or an
	 * earlier clause can fire a nontransactional SQL event trigger. */
	for (int i = 0; i < lengthof(required_types); i++)
	{
		acl = object_aclcheck(TypeRelationId, required_types[i], GetUserId(), ACL_USAGE);
		if (acl != ACLCHECK_OK)
			aclcheck_error(acl, OBJECT_TYPE, format_type_be(required_types[i]));
	}
	acl = object_aclcheck(LanguageRelationId, get_language_oid("plpgsql", false), GetUserId(), ACL_USAGE);
	if (acl != ACLCHECK_OK)
		aclcheck_error(acl, OBJECT_LANGUAGE, "plpgsql");
	if (!new_graph_privileges(OBJECT_SCHEMA, ACL_CREATE | ACL_USAGE) ||
		!new_graph_privileges(OBJECT_TABLE, ACL_INSERT | ACL_REFERENCES | ACL_TRIGGER) ||
		!new_graph_privileges(OBJECT_FUNCTION, ACL_EXECUTE))
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("default privileges prevent creating GQL graph storage")));
}

static void
check_graph_drop_helper_acl(void)
{
	Oid			args[] = {TEXTOID, BOOLOID, BOOLOID};

	check_catalog_helper_acl("_check_graph", 2, args);
	check_catalog_helper_acl("_graph_storage_version", 3, args);
}

static void
report_existing_graph(const char *name, int sqlstate, bool request)
{
	ereport(ERROR,
			(errcode(sqlstate),
			 errmsg("GQL graph \"%s\" already exists", name),
			 request ? gql_status_detail(sqlstate) : 0));
}

static bool
is_graph_type(Form_pg_type type)
{
	Oid			marker_oid;

	if (type->typtype != TYPTYPE_DOMAIN)
		return false;
	marker_oid = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
								 CStringGetDatum(GQL_GRAPH_TYPE_DOMAIN),
								 ObjectIdGetDatum(get_namespace_oid("gql", false)));
	return OidIsValid(marker_oid) && type->typbasetype == marker_oid;
}

static bool
has_root_graph_type(const char *name)
{
	Oid			schema;
	HeapTuple	tuple;
	bool		result;

	if (strlen(name) >= NAMEDATALEN)
		return false;
	schema = get_namespace_oid(GQL_ROOT_TYPE_SCHEMA, true);
	if (!OidIsValid(schema))
		return false;
	tuple = SearchSysCache2(TYPENAMENSP, CStringGetDatum(name), ObjectIdGetDatum(schema));
	if (!HeapTupleIsValid(tuple))
		return false;
	result = is_graph_type((Form_pg_type) GETSTRUCT(tuple));
	ReleaseSysCache(tuple);
	return result;
}

static void
report_catalog_name_conflict(const char *name, bool existing_type, bool request)
{
	ereport(ERROR,
			(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
			 existing_type ? errmsg("GQL catalog name \"%s\" already identifies a graph type", name) :
			 errmsg("GQL catalog name \"%s\" already identifies a graph", name),
			 request ? gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION) : 0));
}

static void
check_graph_catalog_name(const char *name, bool request)
{
	if (has_root_graph_type(name))
		report_catalog_name_conflict(name, true, request);
}

/* _create_graph_storage calls this hook after creating the relations and
 * publishing any logical name. Reserve a separate metadata comment: neither
 * the existing format marker nor the table layout changes on upgrade. */
static bool
mark_new_graph_instance(Oid metadata)
{
	Relation	relation;
	AttrNumber	generation;
	bool		marked = false;

	if (!OidIsValid(metadata) || !object_ownercheck(RelationRelationId, metadata, GetUserId()))
		return false;
	relation = table_open(metadata, AccessShareLock);
	generation = get_attnum(metadata, "generation");
	/* The hook is also SQL-callable. Never stamp an old relation or
	 * overwrite an existing marker, even on a second call by its owner. */
	if (relation->rd_createSubid != InvalidSubTransactionId &&
		RelationGetForm(relation)->relowner == GetUserId() &&
		AttributeNumberIsValid(generation) && !GetComment(metadata, RelationRelationId, generation))
	{
		char		random[GQL_GRAPH_INSTANCE_BYTES];
		char		marker[sizeof(GQL_GRAPH_INSTANCE_MARKER) + 2 * GQL_GRAPH_INSTANCE_BYTES] =
			GQL_GRAPH_INSTANCE_MARKER;

		if (!pg_strong_random(random, sizeof(random)))
			ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR), errmsg("could not generate GQL graph identity")));
		(void) hex_encode(random, sizeof(random), marker + sizeof(GQL_GRAPH_INSTANCE_MARKER) - 1);
		CreateComments(metadata, RelationRelationId, generation, marker);
		CommandCounterIncrement();
		marked = true;
	}
	table_close(relation, AccessShareLock);
	return marked;
}

/* A graph may be renamed or moved by a trigger in this very backend.
 * Keep the actual storage addresses for each CREATE, including nested
 * calls. An existing table may have been created in this transaction,
 * so rd_createSubid by itself cannot identify the intended instance. */
#define GQL_PRIMARY_TABLES "_graph", "_ids", "nodes", "edges", "_adj_base", "_adj_delta"
static const char *const base_storage[] = {GQL_PRIMARY_TABLES, "id_seq"};

typedef struct GqlStorageSite
{
	const char *schema;
	Oid			nsp;
	Oid			relations[lengthof(base_storage)];
	GqlGraphIdentity identity;
} GqlStorageSite;

static GqlStorageSite *active_create;

Datum
pg_gql_check_graph_catalog_name(PG_FUNCTION_ARGS)
{
	const char *name = text_to_cstring(PG_GETARG_TEXT_PP(0));
	Oid			metadata;

	check_graph_catalog_name(name, PG_GETARG_BOOL(1));
	metadata = gql_graph_catalog_id(name);
	if (mark_new_graph_instance(metadata) && active_create && metadata == active_create->relations[0])
		active_create->identity = gql_graph_identity(metadata);
	PG_RETURN_VOID();
}

Datum
pg_gql_prepare_graph_storage(PG_FUNCTION_ARGS)
{
	const char *schema = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *name = text_to_cstring(PG_GETARG_TEXT_PP(1));
	bool		catalog_create = PG_GETARG_BOOL(2);
	bool		request = PG_GETARG_BOOL(3);
	bool		direct = strcmp(schema, name) == 0;
	int			duplicate_code = catalog_create ?
		ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION : ERRCODE_DUPLICATE_SCHEMA;
	const char *alias;
	const char *stored;
	Oid			nsp;

	if (name[0] == '\0' || gql_identifier_too_long(name, strlen(name)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid GQL graph name length")));
	lock_ddl_name(name, false);
	alias = graph_storage_alias(name);
	if (!direct)
	{
		if (!graph_storage_alias_matches(schema, alias))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("schema \"%s\" is not the storage alias for GQL graph \"%s\"", schema, name)));
		lock_ddl_name(schema, false);
	}

	if (catalog_create)
	{
		check_graph_creation_acl(false);
		nsp = get_namespace_oid(schema, true);
		if (OidIsValid(nsp) && has_graph_identity(nsp))
		{
			stored = stored_graph_name(schema, nsp);
			if (strcmp(name, stored != NULL ? stored : schema) == 0)
				report_existing_graph(name, duplicate_code, request);
		}
	}
	check_graph_catalog_name(name, request);
	stored = find_mapped_graph_schema(name, alias, NULL);
	if (stored != NULL && (direct || strcmp(stored, schema) != 0))
	{
		ereport(ERROR,
				(errcode(duplicate_code),
				 errmsg("GQL graph \"%s\" already exists in storage schema \"%s\"", name, stored),
				 request ? gql_status_detail(duplicate_code) : 0));
	}
	if (direct)
		PG_RETURN_NULL();

	nsp = strlen(name) < NAMEDATALEN ? get_namespace_oid(name, true) : InvalidOid;
	if (OidIsValid(nsp) && has_graph_identity(nsp) && stored_graph_name(name, nsp) == NULL)
		report_existing_graph(name, duplicate_code, request);
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%s%s", GQL_GRAPH_NAME_MARKER, name)));
}

/* A host ALTER SCHEMA can give an ordinary graph the logical name of a
 * mapped graph. Never pick the first one: a saved graph can be resolved
 * by identity and then used by name in the same statement. */
static bool
direct_graph_exists(const char *name, Oid nsp)
{
	return OidIsValid(nsp) && has_graph_identity(nsp) && stored_graph_name(name, nsp) == NULL;
}

static bool
graph_name_ambiguous(const char *schema, const char *stored)
{
	if (stored != NULL)
	{
		bool		ambiguous = false;

		if (strlen(stored) < NAMEDATALEN && direct_graph_exists(stored, get_namespace_oid(stored, true)))
			return true;
		(void) find_mapped_graph_schema(stored, graph_storage_alias(stored), &ambiguous);
		return ambiguous;
	}
	if (!no_graph_alias(schema))
	{
		bool		ambiguous = false;

		return find_mapped_graph_schema(schema, graph_storage_alias(schema), &ambiguous) != NULL;
	}
	return false;
}

Datum
pg_gql_catalog_graph_name(PG_FUNCTION_ARGS)
{
	const char *schema = NameStr(*PG_GETARG_NAME(0));
	Oid			nsp = PG_GETARG_OID(1);
	Oid			metadata = get_relname_relid("_graph", nsp);
	const char *name;

	if (OidIsValid(metadata) && graph_storage_unavailable(metadata, get_attnum(metadata, "format"), true))
		PG_RETURN_NULL();
	name = stored_graph_name(schema, nsp);
	/* Neither conflicting row is an unambiguous dictionary entry. Keep
	 * unrelated entries available to callers of gql.graphs. */
	if (OidIsValid(metadata) && graph_name_ambiguous(schema, name))
		PG_RETURN_NULL();

	return CStringGetTextDatum(name != NULL ? name : schema);
}

static const char *
graph_storage_candidate(const char *name)
{
	bool		short_name = strlen(name) < NAMEDATALEN;
	bool		alias_spelling = short_name && graph_alias_spelling(name);
	bool		ordinary = short_name && !alias_spelling && strncmp(name, "pg_", 3) != 0;
	Oid			direct = ordinary || alias_spelling ? get_namespace_oid(name, true) : InvalidOid;
	const char *alias;
	const char *mapped;

	if (direct_graph_exists(name, direct))
	{
		if (graph_name_ambiguous(name, NULL))
			report_ambiguous_graph(name);
		return name;
	}
	alias = graph_storage_alias(name);
	mapped = find_mapped_graph_schema(name, alias, NULL);
	if (mapped != NULL)
		return mapped;
	if (ordinary && !OidIsValid(direct))
		return name;
	return alias;
}

static bool
storage_graph_name_matches(const char *name, const char *schema, Oid nsp)
{
	const char *stored = stored_graph_name(schema, nsp);

	return strcmp(name, stored != NULL ? stored : schema) == 0;
}

static void
check_storage_graph_name(const char *name, const char *schema, Oid nsp)
{
	Oid			metadata = get_relname_relid("_graph", nsp);

	if (OidIsValid(metadata) && graph_storage_unavailable(metadata, get_attnum(metadata, "format"), false))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_SCHEMA),
				 errmsg("GQL graph \"%s\" does not exist", name)));
	if (!storage_graph_name_matches(name, schema, nsp))
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("storage schema \"%s\" does not belong to GQL graph \"%s\"", schema, name)));
}

static bool
is_catalog_graph(const char *name, const char *schema, Oid nsp)
{
	return OidIsValid(nsp) && has_graph_identity(nsp) &&
		storage_graph_name_matches(name, schema, nsp);
}

Oid
gql_graph_catalog_id(const char *name)
{
	const char *schema = graph_storage_candidate(name);
	Oid			nsp = get_namespace_oid(schema, true);

	return is_catalog_graph(name, schema, nsp) ?
		get_relname_relid("_graph", nsp) : InvalidOid;
}

GqlGraphIdentity
gql_graph_identity(Oid metadata)
{
	GqlGraphIdentity graph = {.metadata = metadata};
	AttrNumber	generation;
	char	   *marker;
	Oid			nsp;
	const char *schema;
	char	   *instance = graph.instance;
	const size_t digits = 2 * GQL_GRAPH_INSTANCE_BYTES;

	if (!OidIsValid(metadata))
		return graph;
	/* Stored instance markers keep their existing 128-bit format.
	 * Only the in-memory pin distinguishes alias-backed and direct sites:
	 * removing a name marker must not retarget an already bound graph. */
	nsp = get_rel_namespace(metadata);
	schema = OidIsValid(nsp) ? get_namespace_name(nsp) : NULL;
	if (schema && stored_graph_name(schema, nsp) != NULL)
		*instance++ = 'M';
	generation = get_attnum(metadata, "generation");
	marker = AttributeNumberIsValid(generation) ?
		GetComment(metadata, RelationRelationId, generation) : NULL;
	if (marker && strncmp(marker, GQL_GRAPH_INSTANCE_MARKER, sizeof(GQL_GRAPH_INSTANCE_MARKER) - 1) == 0 &&
		strlen(marker) == sizeof(GQL_GRAPH_INSTANCE_MARKER) - 1 + digits &&
		strspn(marker + sizeof(GQL_GRAPH_INSTANCE_MARKER) - 1, graph_alias_hex) == digits)
		memcpy(instance, marker + sizeof(GQL_GRAPH_INSTANCE_MARKER) - 1, digits + 1);
	else
	{
		/* Pre-upgrade graphs need no write on first use. Keep their
		 * namespace and element relations in a disjoint identity space. */
		snprintf(instance, digits + 1, "L%08x%08x%08x", nsp,
				 get_relname_relid("nodes", nsp), get_relname_relid("edges", nsp));
	}
	if (marker)
		pfree(marker);
	return graph;
}

bool
gql_resolve_graph_identity(Oid graph, GqlGraphRef *ref)
{
	Oid			nsp = get_rel_namespace(graph);
	const char *schema;
	const char *name;

	if (!OidIsValid(nsp))
		return false;
	LockDatabaseObject(NamespaceRelationId, nsp, 0, AccessShareLock);
	schema = get_namespace_name(nsp);
	if (schema == NULL || get_relname_relid("_graph", nsp) != graph || !has_graph_identity(nsp))
		return false;
	name = stored_graph_name(schema, nsp);
	if (graph_name_ambiguous(schema, name))
		report_ambiguous_graph(name != NULL ? name : schema);
	ref->name = name != NULL ? name : schema;
	ref->schema = schema;
	return true;
}

const char *
gql_resolve_graph_storage(const char *name)
{
	const char *schema = graph_storage_candidate(name);
	ObjectAddress address;

	if (schema == name)
		return schema;
	address = get_object_address(OBJECT_SCHEMA, (Node *) makeString(pstrdup(schema)),
								 NULL, AccessShareLock, true);
	if (!OidIsValid(address.objectId))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_SCHEMA),
				 errmsg("GQL graph \"%s\" does not exist", name)));
	check_storage_graph_name(name, schema, address.objectId);
	return schema;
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
						 "'pg_catalog.%s'::pg_catalog.regtype, %s",
						 quote_literal_cstr(property->name),
						 gql_property_sql_type(property->type),
						 property->required ? "true" : "false");
		if (property->bounds.kind != GQL_BOUND_NONE)
			appendStringInfo(sql, ", %d, %d, %d", property->bounds.kind,
							 property->bounds.lower, property->bounds.upper);
		appendStringInfoChar(sql, ')');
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
add_type_check(const char *graph, List *types, bool edge, bool replace)
{
	const char *table = quote_qualified_identifier(graph, edge ? "edges" : "nodes");
	StringInfoData sql;
	ListCell   *cell;
	bool		multilabel = false;

	initStringInfo(&sql);
	if (replace)
		appendStringInfo(&sql, "ALTER TABLE %s DROP CONSTRAINT " GQL_GRAPH_TYPE_CHECK ";", table);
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
	if (multilabel && !replace)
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
	/*
	 * Install endpoint label foreign-key triggers and constraints on the
	 * graph's nodes and edges tables for closed graph type specifications.
	 */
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
	HeapTuple	tuple;

	tuple = SearchSysCache1(TYPEOID, ObjectIdGetDatum(oid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for graph type %u", oid);
	if (!is_graph_type((Form_pg_type) GETSTRUCT(tuple)))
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
		toast_raw_datum_size(literal->constvalue) - VARHDRSZ > GQL_DDL_MAX_BYTES)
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
	if (gql_identifier_too_long(name, len))
		ereport(ERROR,
				(errcode(ERRCODE_NAME_TOO_LONG),
				 errmsg("observed GQL label or property name exceeds %d characters", GQL_MAX_IDENTIFIER_CHARS)));
	if (len == 0 || memchr(name, '\0', len) != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("observed GQL label or property name must be nonempty and contain no null bytes")));
	if (gql_identifier_has_forbidden_chars(name, len, GetDatabaseEncoding()))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("observed GQL label or property name contains a character not permitted in an identifier")));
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
		char		name[GQL_IDENTIFIER_BUFSIZE];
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
			type->property_keys = make_inference_hash("GQL inferred property keys", GQL_IDENTIFIER_BUFSIZE,
													 GQL_IDENTIFIER_BUFSIZE, HASH_STRINGS, context);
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
		gql_emit_identifier(declaration, property->name);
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
				gql_emit_identifier(&declaration, type->key.labels[j]);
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
				gql_emit_identifier(&declaration, type->key.labels[0]);
				emit_inferred_properties(&declaration, type->property_keys, property_types);
				appendStringInfo(&declaration, "]->(_node%d)", pairs[j]->target->node_number);
			}
		}
		if (declaration.len >= GQL_DDL_MAX_BYTES)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("inferred GQL type declaration exceeds 65536 bytes")));
	}
	appendStringInfoChar(&declaration, '}');
	return declaration.data;
}

static bool
legacy_graph_has_open_type(Oid nsp, int metadata_columns)
{
	Oid			nodes = get_relname_relid("nodes", nsp);
	Oid			edges = get_relname_relid("edges", nsp);

	/* Older closed graphs have enforcement objects but no saved declaration. */
	return metadata_columns == 2 &&
		!OidIsValid(get_relname_relid("_edge_type_keys", nsp)) &&
		!OidIsValid(get_relation_constraint_oid(nodes, GQL_GRAPH_TYPE_CHECK, true)) &&
		!OidIsValid(get_relation_constraint_oid(edges, GQL_GRAPH_TYPE_CHECK, true));
}

bool
gql_graph_has_open_property_type(const GqlGraphRef *graph)
{
	Oid			nsp;
	Relation	metadata;
	bool		open;

	/* The caller has validated and locked the storage for reading. */
	if (graph->typed_properties)
		return true;
	nsp = get_namespace_oid(graph->schema, false);
	metadata = table_open(get_relname_relid("_graph", nsp), NoLock);
	open = legacy_graph_has_open_type(nsp, RelationGetDescr(metadata)->natts);
	table_close(metadata, NoLock);
	return open;
}

static GqlGraphDdl *
infer_graph_declaration(const char *graph, Oid nsp, int metadata_columns, const char **source_out)
{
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

	if (!legacy_graph_has_open_type(nsp, metadata_columns))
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
	property_types = make_inference_hash("GQL inferred property types", GQL_IDENTIFIER_BUFSIZE,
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
load_graph_declaration(const char *name, const char **source_out, bool require_stored)
{
	const char *graph = gql_resolve_graph_storage(name);
	const char *version;
	Oid			relid = gql_lock_graph(graph, &version, false);
	Relation	metadata = table_open(relid, NoLock);
	TupleDesc	desc = RelationGetDescr(metadata);
	AttrNumber	attnum = get_attnum(relid, GQL_GRAPH_DECLARATION);
	Form_pg_attribute attr;
	Node	   *expr;

	if (strcmp(version, GQL_FORMAT_JSONB) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL LIKE does not support typed open graph properties yet")));
	if (require_stored && !AttributeNumberIsValid(attnum))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL type validation requires a stored closed graph declaration")));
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

/* A type test must not infer a schema from the currently visible rows. */
GqlGraphDdl *
gql_stored_declaration(const char *name)
{
	const char *source;
	const char *version;
	Oid			relid = gql_lock_graph(gql_resolve_graph_storage(name), &version, false);

	if (strcmp(version, GQL_FORMAT_JSONB) != 0 ||
		!AttributeNumberIsValid(get_attnum(relid, GQL_GRAPH_DECLARATION)))
		return NULL;
	return load_graph_declaration(name, &source, true);
}

/*
 * The old CHECK expressions only recorded PostgreSQL type OIDs. Rebuild
 * them as the table owner, never by scanning user schemas as the extension
 * installer. A validation failure rolls back both replacements.
 */
Datum
pg_gql_revalidate_graph_type(PG_FUNCTION_ARGS)
{
	const char *name = text_to_cstring(PG_GETARG_TEXT_PP(0));
	const char *graph;
	const char *source;
	const GqlGraphDdl *definition;

	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL type validation");
	lock_ddl_name(name, false);
	graph = gql_resolve_graph_storage(name);
	definition = load_graph_declaration(name, &source, true);
	add_type_check(graph, definition->node_types, false, true);
	add_type_check(graph, definition->edge_types, true, true);
	SPI_finish();
	PG_RETURN_VOID();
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
execute_graph_type_ddl(const GqlGraphDdl *ddl, const char *source, const char *qualified,
					   bool request)
{
	char	   *sql;
	bool		root = strcmp(ddl->type.schema, GQL_ROOT_TYPE_SCHEMA) == 0;

	if (root)
		lock_ddl_name(ddl->type.name, false);
	lock_ddl_name(psprintf("%s.%s", ddl->type.schema, ddl->type.name), true);
	if (ddl->kind == GQL_CREATE_GRAPH_TYPE)
	{
		HeapTuple	replaced = NULL;

		if (root && OidIsValid(gql_graph_catalog_id(ddl->type.name)))
			report_catalog_name_conflict(ddl->type.name, false, request);
		if (ddl->conditional)
		{
			Oid			nsp = LookupCreationNamespace(ddl->type.schema);
			Oid			oid = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
											  CStringGetDatum(ddl->type.name),
											  ObjectIdGetDatum(nsp));

			if (OidIsValid(oid))
			{
				ReleaseSysCache(fetch_graph_type(oid, qualified));
				if (request)
					gql_check_procedure_start();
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
			load_graph_declaration(ddl->like_graph, &source, false);
		if (HeapTupleIsValid(replaced))
		{
			ReleaseSysCache(replaced);
			if (request)
				gql_begin_procedure_execution();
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
			if (request)
				gql_check_procedure_start();
			ereport(NOTICE,
					(errcode(ERRCODE_UNDEFINED_OBJECT),
					 errmsg("GQL graph type %s does not exist, skipping", qualified)));
			return;
		}
		ReleaseSysCache(tuple);
		sql = psprintf("DROP DOMAIN %s RESTRICT", qualified);
	}
	if (request)
		gql_begin_procedure_execution();
	if (SPI_execute(sql, false, 0) != SPI_OK_UTILITY)
		elog(ERROR, "could not execute named GQL graph type DDL");
	/* A SQL event trigger can run managed graph DDL under the same name lock. */
	if (root && ddl->kind == GQL_CREATE_GRAPH_TYPE &&
		OidIsValid(gql_graph_catalog_id(ddl->type.name)))
		report_catalog_name_conflict(ddl->type.name, false, request);
}

static void
check_graph_identity(const char *graph, Oid nsp)
{
	if (!has_graph_identity(nsp))
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("schema \"%s\" is not a GQL graph", graph)));
}

static bool
skip_existing_graph_create(const char *name, const char *graph, bool request)
{
	Oid			nsp;

	nsp = get_namespace_oid(graph, true);
	if (!OidIsValid(nsp) || (request && !is_catalog_graph(name, graph, nsp)))
		return false;
	check_graph_identity(graph, nsp);
	check_storage_graph_name(name, graph, nsp);
	if (request)
		gql_check_procedure_start();
	ereport(NOTICE,
			(errcode(ERRCODE_DUPLICATE_SCHEMA),
			 errmsg("GQL graph \"%s\" already exists, skipping", name)));
	return true;
}

static void
report_missing_graph(const char *name, bool request)
{
	ereport(ERROR,
			(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
			 errmsg("GQL graph \"%s\" does not exist", name),
			 request ? gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION) : 0));
}

static void
check_graph_drop_acl(const char *name, Oid nsp, bool request)
{
	if (!OidIsValid(nsp))
	{
		/* A graph created by an earlier clause has no actual OID yet.
		 * Apply the same SELECT check as gql_check_graph_read_acl. */
		if (!new_graph_privileges(OBJECT_TABLE, ACL_SELECT))
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errmsg("permission denied to read a GQL graph"),
					 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
		return;
	}
	if (!object_ownercheck(NamespaceRelationId, nsp, GetUserId()))
	{
		if (request)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION),
					 errmsg("must be owner of GQL graph \"%s\"", name),
					 gql_status_detail(ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION)));
		aclcheck_error(ACLCHECK_NOT_OWNER, OBJECT_SCHEMA, get_namespace_name(nsp));
	}
	if (request)
	{
		const char *schema = get_namespace_name(nsp);

		if (schema == NULL)
			report_missing_graph(name, true);
		gql_check_graph_read_acl(schema, nsp);
	}
}

static Oid
lock_graph_for_drop(const char *name, const char *graph, bool missing_ok, bool request)
{
	ObjectAddress address;
	Oid			prior = get_namespace_oid(graph, true);

	address = get_object_address(OBJECT_SCHEMA, (Node *) makeString(pstrdup(graph)),
								 NULL, AccessExclusiveLock, true);
	/* SQL ALTER SCHEMA does not take the logical-name lock. PostgreSQL
	 * may retry lookup under the lock and return a different namespace
	 * after a wait. A disappearing target still follows IF EXISTS. */
	if (OidIsValid(address.objectId) && address.objectId != prior)
		ereport(ERROR,
				(errcode(ERRCODE_T_R_SERIALIZATION_FAILURE),
				 errmsg("GQL graph \"%s\" changed while locking storage", name)));
	if (request && OidIsValid(address.objectId) &&
		!is_catalog_graph(name, graph, address.objectId))
	{
		UnlockDatabaseObject(NamespaceRelationId, address.objectId, 0, AccessExclusiveLock);
		address.objectId = InvalidOid;
	}
	if (OidIsValid(address.objectId))
	{
		if (!request)
		{
			check_graph_identity(graph, address.objectId);
			check_storage_graph_name(name, graph, address.objectId);
		}
		check_graph_drop_acl(name, address.objectId, request);
	}
	else if (!missing_ok)
		report_missing_graph(name, request);
	return address.objectId;
}

typedef struct GqlCatalogNameState
{
	char		name[GQL_IDENTIFIER_BUFSIZE];
	Oid			graph_schema;	/* InvalidOid for a graph created within the sequence. */
	bool		graph_exists;
	bool		type_exists;
	GqlGraphIdentity occupant;	/* Pinned at annotation or by the producing clause. */
} GqlCatalogNameState;

/* LIKE is a graph reference, not a direct SQL schema lookup. Resolve
 * the logical name before storage details or read-only errors can hide
 * an invalid reference. Earlier clauses can change the visible graph. */
static void
check_like_graph_source(const char *name, HTAB *names)
{
	GqlCatalogNameState *prior = names ? hash_search(names, name, HASH_FIND, NULL) : NULL;
	Oid			nsp;
	const char *schema;

	if (prior)
	{
		if (!prior->graph_exists)
			report_missing_graph(name, true);
		if (!OidIsValid(prior->graph_schema))
			return;				/* Created earlier in this sequence. */
		nsp = prior->graph_schema;
	}
	else
	{
		Oid			graph = gql_graph_catalog_id(name);

		if (!OidIsValid(graph))
			report_missing_graph(name, true);
		nsp = get_rel_namespace(graph);
	}
	schema = get_namespace_name(nsp);
	if (!schema)
		report_missing_graph(name, true);
	gql_check_graph_read_acl(schema, nsp);
}

static HTAB *
annotate_catalog_request_names(List *statements, bool check_graph_state)
{
	HASHCTL		ctl = {.keysize = GQL_IDENTIFIER_BUFSIZE,
		.entrysize = sizeof(GqlCatalogNameState), .hcxt = CurrentMemoryContext};
	HTAB	   *names = hash_create("GQL request catalog names", list_length(statements),
									 &ctl, HASH_ELEM | HASH_STRINGS | HASH_CONTEXT);
	ListCell   *cell;
	bool		creates_open_graph = false;
	bool		drops_graph = false;

	foreach(cell, statements)
	{
		const GqlGraphDdl *ddl = lfirst(cell);
		const char *name = ddl->name;
		bool		graph_type = name == NULL;
		GqlCatalogNameState *state;
		bool		found;

		if (ddl->kind == GQL_CREATE_SCHEMA || ddl->kind == GQL_DROP_SCHEMA)
			continue;
		if (ddl->like_graph)
			check_like_graph_source(ddl->like_graph, names);
		if (graph_type)
		{
			if (strcmp(ddl->type.schema, GQL_ROOT_TYPE_SCHEMA) != 0)
				continue;
			name = ddl->type.name;
		}
		state = hash_search(names, name, HASH_ENTER, &found);
		if (!found)
		{
			Oid			graph;

			/* Serialize writable requests with other DDL on the logical name. */
			if (!XactReadOnly)
				lock_ddl_name(name, false);
			graph = gql_graph_catalog_id(name);
			if (check_graph_state && !XactReadOnly)
				state->occupant = gql_graph_identity(graph);
			state->graph_schema = OidIsValid(graph) ? get_rel_namespace(graph) : InvalidOid;
			state->graph_exists = OidIsValid(state->graph_schema);
			state->type_exists = has_root_graph_type(name);
		}
		if (graph_type)
		{
			if (ddl->kind == GQL_CREATE_GRAPH_TYPE && state->graph_exists)
				report_catalog_name_conflict(name, false, true);
			state->type_exists = ddl->kind == GQL_CREATE_GRAPH_TYPE;
			continue;
		}
		if (ddl->kind == GQL_DROP_GRAPH)
		{
			if (state->type_exists)
				report_catalog_name_conflict(name, true, true);
			if (check_graph_state)
			{
				if (!state->graph_exists && !ddl->conditional)
					report_missing_graph(name, true);
				if (state->graph_exists)
					check_graph_drop_acl(name, state->graph_schema, true);
				drops_graph |= state->graph_exists;
			}
			state->graph_exists = false;
		}
		else
		{
			if (check_graph_state)
				check_graph_creation_acl(true);
			if (state->type_exists)
				report_catalog_name_conflict(name, true, true);
			if (state->graph_exists)
			{
				if (ddl->conditional)
					continue;
				if (check_graph_state)
				{
					if (!ddl->replace)
						report_existing_graph(name, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION, true);
					check_graph_drop_acl(name, state->graph_schema, true);
					drops_graph = true;
				}
			}
			creates_open_graph |= ddl->kind == GQL_CREATE_OPEN_GRAPH;
			state->graph_exists = true;
		}
		state->graph_schema = InvalidOid;
	}
	/* §4.7.3 step 4(d) precedes even the read-only error in §12.1 GR 1. */
	if (check_graph_state)
	{
		if (creates_open_graph)
			check_graph_creation_helper_acl();
		if (drops_graph)
			check_graph_drop_helper_acl();
	}
	return check_graph_state && !XactReadOnly ? names : NULL;
}

/*
 * §4.17.2. A catalog name denotes a static site. Name locks prevent
 * another backend from rebinding it, but an SQL event trigger can run
 * nested DDL in this very transaction. Never substitute a new occupant
 * for the object determined by annotation or by an earlier CREATE.
 */
static GqlCatalogNameState *
check_catalog_site(HTAB *sites, const GqlGraphDdl *ddl)
{
	GqlCatalogNameState *site;
	GqlGraphIdentity current;

	if (!sites || ddl->kind == GQL_CREATE_SCHEMA || ddl->kind == GQL_DROP_SCHEMA)
		return NULL;
	site = hash_search(sites, ddl->name, HASH_FIND, NULL);
	if (!site)
		elog(ERROR, "missing GQL catalog site annotation");
	current = gql_graph_identity(gql_graph_catalog_id(ddl->name));
	if (current.metadata != site->occupant.metadata ||
		strcmp(current.instance, site->occupant.instance) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_T_R_SERIALIZATION_FAILURE),
				 errmsg("GQL graph \"%s\" changed during catalog request", ddl->name)));
	return site;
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
					 errmsg("GQL graph endpoint storage changed during removal")));
	}
	return typed;
}

static Oid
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
				return oid;
			break;
		}
	}
	ereport(ERROR,
			(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
			 errmsg("GQL graph storage trigger \"%s\" does not use its expected function", trigger)));
}

static inline sigjmp_buf *
gql_ddl_exception_stack_frame(sigjmp_buf *frame)
{
	return frame;
}

#undef PG_TRY
#define PG_TRY(...)  \
	do { \
		sigjmp_buf *_save_exception_stack##__VA_ARGS__ = PG_exception_stack; \
		ErrorContextCallback *_save_context_stack##__VA_ARGS__ = error_context_stack; \
		sigjmp_buf _local_sigjmp_buf##__VA_ARGS__; \
		bool _do_rethrow##__VA_ARGS__ = false; \
		if (sigsetjmp(_local_sigjmp_buf##__VA_ARGS__, 0) == 0) \
		{ \
			PG_exception_stack = gql_ddl_exception_stack_frame(&_local_sigjmp_buf##__VA_ARGS__)

/* PostgreSQL invokes ddl_command_start before looking up the names in
 * DROP. A nested trigger can even remove the original objects and put
 * different ones in their place. Check the actual addresses passed to
 * deleteOneObject, independently of whether the original OIDs survive. */
static const char *const drop_tables[] = {
	GQL_PRIMARY_TABLES, "_edge_type_keys"
};

typedef struct GqlDropTargets
{
	struct GqlDropTargets *parent;
	const char *graph;
	Oid			nsp;
	Oid			relations[lengthof(drop_tables)];
	int			count;
	Oid			adjacency;
	Oid			endpoints;
} GqlDropTargets;

static GqlDropTargets *active_drop;
static object_access_hook_type previous_storage_hook;
static bool storage_hook_installed;

/* OAT_POST_CREATE may precede the command counter increment. SnapshotSelf
 * sees the row just inserted, without making other writes visible early.
 * Record only the first address for each required storage name. */
static void
capture_created_storage(GqlStorageSite *site, Oid classId, Oid objectId)
{
	bool		schema = classId == NamespaceRelationId;
	ScanKeyData key;
	Relation	catalog;
	SysScanDesc scan;
	HeapTuple	tuple;

	if (schema ? OidIsValid(site->nsp) : (classId != RelationRelationId || !OidIsValid(site->nsp)))
		return;
	ScanKeyInit(&key, schema ? Anum_pg_namespace_oid : Anum_pg_class_oid,
				BTEqualStrategyNumber, F_OIDEQ, ObjectIdGetDatum(objectId));
	catalog = table_open(classId, AccessShareLock);
	scan = systable_beginscan(catalog, schema ? NamespaceOidIndexId : ClassOidIndexId,
							   true, SnapshotSelf, 1, &key);
	tuple = systable_getnext(scan);
	if (HeapTupleIsValid(tuple))
	{
		if (schema)
		{
			Form_pg_namespace ns = (Form_pg_namespace) GETSTRUCT(tuple);

			if (strcmp(NameStr(ns->nspname), site->schema) == 0)
				site->nsp = objectId;
		}
		else
		{
			Form_pg_class rel = (Form_pg_class) GETSTRUCT(tuple);

			if (rel->relnamespace == site->nsp)
			{
				for (int i = 0; i < lengthof(base_storage); i++)
					if (!OidIsValid(site->relations[i]) && strcmp(NameStr(rel->relname), base_storage[i]) == 0)
						site->relations[i] = objectId;
			}
		}
	}
	systable_endscan(scan);
	table_close(catalog, AccessShareLock);
}

static void
guard_storage_access(ObjectAccessType access, Oid classId, Oid objectId, int subId, void *arg)
{
	GqlDropTargets *targets;
	Oid			nsp;
	const char *schema;

	if (active_create && access == OAT_POST_CREATE && subId == 0)
		capture_created_storage(active_create, classId, objectId);
	if (previous_storage_hook)
		previous_storage_hook(access, classId, objectId, subId, arg);
	if (!active_drop || access != OAT_DROP || subId != 0)
		return;
	if (classId == NamespaceRelationId)
		nsp = objectId;
	else if (classId == RelationRelationId)
		nsp = get_rel_namespace(objectId);
	else if (classId == ProcedureRelationId)
		nsp = get_func_namespace(objectId);
	else
		return;
	schema = OidIsValid(nsp) ? get_namespace_name(nsp) : NULL;
	if (!schema)
		return;
	for (targets = active_drop; targets; targets = targets->parent)
	{
		Oid			expected = InvalidOid;

		if (strcmp(schema, targets->graph) != 0)
			continue;
		if (classId == NamespaceRelationId)
			expected = targets->nsp;
		else if (classId == RelationRelationId)
		{
			const char *name = get_rel_name(objectId);

			for (int i = 0; name && i < targets->count; i++)
				if (strcmp(name, drop_tables[i]) == 0)
					expected = targets->relations[i];
		}
		else if (get_func_nargs(objectId) == 0)
		{
			const char *name = get_func_name(objectId);

			if (name && strcmp(name, "_record_adjacency") == 0)
				expected = targets->adjacency;
			else if (name && strcmp(name, "_sync_edge_type_key") == 0)
				expected = targets->endpoints;
		}
		if (OidIsValid(expected) && expected != objectId)
			ereport(ERROR,
					(errcode(ERRCODE_T_R_SERIALIZATION_FAILURE),
					 errmsg("GQL graph storage \"%s\" changed during removal", targets->graph)));
	}
}

static void
install_storage_hook(void)
{
	if (!storage_hook_installed)
	{
		previous_storage_hook = object_access_hook;
		object_access_hook = guard_storage_access;
		storage_hook_installed = true;
	}
}

static void
restore_storage_hook(void)
{
	/* Do not displace a later hook installed by an event trigger.
	 * In that case we remain an inert delegate outside this scope. */
	if (!active_drop && !active_create && object_access_hook == guard_storage_access)
	{
		object_access_hook = previous_storage_hook;
		storage_hook_installed = false;
	}
}

static void
execute_storage_drop(const char *sql, GqlDropTargets *targets)
{
	targets->parent = active_drop;
	active_drop = targets;
	install_storage_hook();
	PG_TRY();
	{
		if (SPI_execute(sql, false, 0) != SPI_OK_UTILITY)
			elog(ERROR, "could not drop GQL graph storage");
	}
	PG_FINALLY();
	{
		active_drop = targets->parent;
		restore_storage_hook();
	}
	PG_END_TRY();
}

static void
execute_storage_create(GqlStorageSite *site, const char *sql, int nargs, Oid *types, Datum *args)
{
	GqlStorageSite *parent = active_create;

	active_create = site;
	install_storage_hook();
	PG_TRY();
	{
		if (SPI_execute_with_args(sql, nargs, types, args, NULL, false, 0) != SPI_OK_SELECT)
			elog(ERROR, "could not create GQL graph");
	}
	PG_FINALLY();
	{
		active_create = parent;
		restore_storage_hook();
	}
	PG_END_TRY();
}

static void
check_storage_site(const GqlStorageSite *site, const char *name)
{
	GqlGraphIdentity current;
	bool		matches = OidIsValid(site->nsp) && site->nsp == get_namespace_oid(site->schema, true);

	for (int i = 0; matches && i < lengthof(base_storage); i++)
		matches = OidIsValid(site->relations[i]) &&
			site->relations[i] == get_relname_relid(base_storage[i], site->nsp);
	if (matches && site->identity.metadata == site->relations[0])
	{
		current = gql_graph_identity(gql_graph_catalog_id(name));
		if (current.metadata == site->identity.metadata &&
			strcmp(current.instance, site->identity.instance) == 0)
			return;
	}
	ereport(ERROR,
			(errcode(ERRCODE_T_R_SERIALIZATION_FAILURE),
			 errmsg("GQL graph \"%s\" changed during creation", name)));
}

typedef struct GqlStorageDropContext
{
	ErrorContextCallback callback;
	volatile bool direct;
} GqlStorageDropContext;

static void
check_storage_drop_context(void *arg)
{
	GqlStorageDropContext *drop = arg;

	/* A direct dependency error has only the executing SPI frame above us. */
	drop->direct = error_context_stack->previous == &drop->callback;
}

static bool
drop_graph_storage(const char *graph, Oid nsp, Oid argtype, Datum name, bool request)
{
	GqlDropTargets targets = {.graph = graph, .nsp = nsp};
	StringInfoData sql;
	Relation	edges;
	bool		typed;
	bool		retain_dependencies;
	volatile bool retained = false;

	if (SPI_execute_with_args("SELECT gql._check_graph($1)", 1, &argtype, &name, NULL,
							  false, 0) != SPI_OK_SELECT)
		elog(ERROR, "could not validate GQL graph before removal");
	typed = lock_graph_endpoint_keys(nsp);
	edges = table_open(get_relname_relid("edges", nsp), NoLock);
	retain_dependencies = request &&
		AttributeNumberIsValid(get_attnum(RelationGetRelid(edges), "_incarnation"));
	targets.adjacency = lock_graph_storage_function(edges, nsp, "edge_adjacency", "_record_adjacency");
	if (typed)
		targets.endpoints = lock_graph_storage_function(edges, nsp, "00_edge_type_key", "_sync_edge_type_key");
	table_close(edges, NoLock);

	/* Drop the storage as a set so its internal FKs do not need CASCADE. */
	initStringInfo(&sql);
	appendStringInfoString(&sql, "DROP TABLE ");
	targets.count = typed ? lengthof(drop_tables) : lengthof(drop_tables) - 1;
	for (int i = 0; i < targets.count; i++)
	{
		targets.relations[i] = get_relname_relid(drop_tables[i], nsp);
		appendStringInfo(&sql, "%s%s", i == 0 ? "" : ", ",
						 quote_qualified_identifier(graph, drop_tables[i]));
	}
	appendStringInfo(&sql, " RESTRICT; DROP FUNCTION %s()",
					 quote_qualified_identifier(graph, "_record_adjacency"));
	if (typed)
		appendStringInfo(&sql, ", %s()", quote_qualified_identifier(graph, "_sync_edge_type_key"));
	appendStringInfo(&sql, " RESTRICT; DROP SCHEMA %s RESTRICT", quote_identifier(graph));
	if (!retain_dependencies)
		execute_storage_drop(sql.data, &targets);
	else
	{
		MemoryContext context = CurrentMemoryContext;
		ResourceOwner owner = CurrentResourceOwner;
		GqlStorageDropContext *drop = palloc0_object(GqlStorageDropContext);

		drop->callback.callback = check_storage_drop_context;
		drop->callback.previous = error_context_stack;
		drop->callback.arg = drop;
		BeginInternalSubTransaction(NULL);
		MemoryContextSwitchTo(context);
		PG_TRY();
		{
			error_context_stack = &drop->callback;
			execute_storage_drop(sql.data, &targets);
			error_context_stack = drop->callback.previous;
			ReleaseCurrentSubTransaction();
			MemoryContextSwitchTo(context);
			CurrentResourceOwner = owner;
		}
		PG_CATCH();
		{
			ErrorData  *error;
			bool		direct = drop->direct;

			MemoryContextSwitchTo(context);
			error = CopyErrorData();
			FlushErrorState();
			RollbackAndReleaseCurrentSubTransaction();
			MemoryContextSwitchTo(context);
			CurrentResourceOwner = owner;
			/* Do not reinterpret a DDL event trigger's exception as a storage dependency. */
			if (!direct || error->sqlerrcode != ERRCODE_DEPENDENT_OBJECTS_STILL_EXIST ||
				error->funcname == NULL || strcmp(error->funcname, "reportDependentObjects") != 0)
				ReThrowError(error);
			FreeErrorData(error);
			retained = true;
		}
		PG_END_TRY();
		pfree(drop);
	}
	if (retained)
	{
		Oid			metadata = get_relname_relid("_graph", nsp);

		/* Preserve the backing objects for SQL dependencies but invalidate GQL identity. */
		CreateComments(metadata, RelationRelationId, get_attnum(metadata, "format"),
					   GQL_GRAPH_RETIRED_MARKER);
		CommandCounterIncrement();
	}
	else
	{
		/* A ddl_command_start trigger in the same backend can rename or
		 * exchange locked schemas, relations and functions. Name-based
		 * DROP may then succeed on an unrelated graph. Abort the entire
		 * operation if any of the originally locked targets survived. */
		bool		survived = SearchSysCacheExists1(NAMESPACEOID, ObjectIdGetDatum(nsp)) ||
			SearchSysCacheExists1(PROCOID, ObjectIdGetDatum(targets.adjacency)) ||
			(typed && SearchSysCacheExists1(PROCOID, ObjectIdGetDatum(targets.endpoints)));

		for (int i = 0; i < targets.count && !survived; i++)
			survived = SearchSysCacheExists1(RELOID, ObjectIdGetDatum(targets.relations[i]));
		if (survived)
			ereport(ERROR,
					(errcode(ERRCODE_T_R_SERIALIZATION_FAILURE),
					 errmsg("GQL graph storage \"%s\" changed during removal", graph)));
	}
	pfree(sql.data);
	return retained;
}

static void
execute_graph_ddl(const GqlGraphDdl *ddl, bool request)
{
	/*
	 * Execute a parsed GQL catalog DDL statement (CREATE/DROP SCHEMA,
	 * CREATE/DROP GRAPH TYPE, or CREATE/DROP GRAPH), resolving LIKE
	 * declarations or catalog graph types and updating backing storage
	 * tables and catalog metadata atomically.
	 */
	const GqlGraphDdl *definition = NULL;
	const char *source = ddl->source;
	const char *qualified = NULL;
	const char *graph = NULL;
	Oid			graph_to_drop = InvalidOid;

	if (request && ddl->like_graph)
		check_like_graph_source(ddl->like_graph, NULL);
	if (ddl->kind == GQL_CREATE_SCHEMA || ddl->kind == GQL_DROP_SCHEMA)
	{
		char	   *sql;

		if (ddl->kind == GQL_CREATE_SCHEMA)
			sql = psprintf("CREATE SCHEMA %s%s",
						   ddl->conditional ? "IF NOT EXISTS " : "",
						   quote_identifier(ddl->name));
		else
			sql = psprintf("DROP SCHEMA %s%s RESTRICT",
						   ddl->conditional ? "IF EXISTS " : "",
						   quote_identifier(ddl->name));
		if (SPI_execute(sql, false, 0) != SPI_OK_UTILITY)
			elog(ERROR, "could not execute GQL schema DDL");
		return;
	}

	if (ddl->name != NULL)
	{
		lock_ddl_name(ddl->name, false);
		graph = graph_storage_candidate(ddl->name);
		if (graph != ddl->name)
			lock_ddl_name(graph, false);
		if (ddl->kind != GQL_DROP_GRAPH && (request || ddl->replace || ddl->conditional))
			check_graph_creation_acl(request);
		if (request || ddl->kind != GQL_DROP_GRAPH)
			check_graph_catalog_name(ddl->name, request);
		if (ddl->replace || ddl->kind == GQL_DROP_GRAPH)
		{
			graph_to_drop = lock_graph_for_drop(ddl->name, graph, ddl->replace || ddl->conditional, request);
			if (ddl->kind == GQL_DROP_GRAPH && !OidIsValid(graph_to_drop))
			{
				if (request)
				{
					gql_check_procedure_start();
					gql_record_request_warning(GQL_STATUS_MISSING_GRAPH);
				}
				ereport(WARNING,
						(errcode(GQL_STATUS_MISSING_GRAPH),
						 errmsg("GQL graph \"%s\" does not exist, skipping", ddl->name),
						 request ? gql_status_detail(GQL_STATUS_MISSING_GRAPH) : 0));
				return;
			}
		}
		else if (ddl->conditional && skip_existing_graph_create(ddl->name, graph, request))
			return;
		if (request && ddl->kind != GQL_DROP_GRAPH && !OidIsValid(graph_to_drop))
		{
			Oid			nsp = get_namespace_oid(graph, true);

			if (OidIsValid(nsp))
			{
				if (!is_catalog_graph(ddl->name, graph, nsp))
					graph = allocate_graph_retry_alias(ddl->name);
				else if (ddl->kind == GQL_CREATE_OPEN_GRAPH && !ddl->replace && !ddl->conditional)
					report_existing_graph(ddl->name, ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION, true);
			}
		}
		if (request && ddl->kind == GQL_CREATE_OPEN_GRAPH)
			check_graph_creation_helper_acl();
	}
	if (ddl->kind == GQL_CREATE_GRAPH_TYPE || ddl->kind == GQL_DROP_GRAPH_TYPE ||
		ddl->kind == GQL_CREATE_GRAPH_OF_TYPE)
	{
		if (ddl->type.name == NULL || ddl->type.schema == NULL)
			elog(ERROR, "missing GQL graph type name in catalog statement");
		qualified = qualify_graph_type(&ddl->type);
	}

	if (ddl->kind == GQL_CREATE_GRAPH_TYPE || ddl->kind == GQL_DROP_GRAPH_TYPE)
		execute_graph_type_ddl(ddl, source, qualified, request);
	else
	{
		Oid			argtype = TEXTOID;
		Datum		name = CStringGetTextDatum(graph);
		Oid			array_oid = InvalidOid;
		const char *src_graph = NULL;
		const char *src_version = NULL;
		GqlStorageSite created = {0};
		GqlStorageSite original = {0};

		/* Resolve once, before OR REPLACE can destroy the source. */
		if (ddl->copy_of_graph != NULL)
		{
			src_graph = gql_resolve_graph_storage(ddl->copy_of_graph);
			original.schema = src_graph;
			original.identity = gql_graph_identity(gql_lock_graph(src_graph, &src_version, request));
			original.nsp = get_rel_namespace(original.identity.metadata);
			for (int i = 0; i < lengthof(base_storage); i++)
				original.relations[i] = get_relname_relid(base_storage[i], original.nsp);
			if (OidIsValid(graph_to_drop) &&
				get_namespace_oid(src_graph, false) == graph_to_drop)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("cannot replace a GQL graph with a copy of itself")));
			if (ddl->kind != GQL_CREATE_OPEN_GRAPH && strcmp(src_version, GQL_FORMAT_JSONB) != 0)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("cannot copy typed open graph properties into a closed graph")));
		}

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
			definition = load_graph_declaration(ddl->like_graph, &source, false);

		if (request)
		{
			/* A missing EXECUTE privilege is a determination error, including
			 * for the implicit DROP in §12.4 GR 2. Keep failures inside the
			 * actual DROP (e.g. an event trigger) on the execution path. */
			if (OidIsValid(graph_to_drop))
				check_graph_drop_helper_acl();
			gql_begin_procedure_execution();
		}
		if (OidIsValid(graph_to_drop) &&
			drop_graph_storage(graph, graph_to_drop, argtype, name, request) &&
			ddl->kind != GQL_DROP_GRAPH)
		{
			graph = allocate_graph_retry_alias(ddl->name);
			name = CStringGetTextDatum(graph);
		}
		/*
		 * §12.4 GR 3–4 introduces a fresh graph type target. For GG01
		 * no subsequent rule reads or binds it: GR 9a omits the type.
		 * Leave this private name unmaterialized. Even 62 binary letter
		 * choices after a fixed initial letter suffice to avoid all catalog
		 * OIDs, parameter names and identifiers of a bounded program.
		 */
		if (ddl->kind != GQL_DROP_GRAPH)
		{
			Oid			types[] = {TEXTOID, TEXTOID, BOOLOID, BOOLOID};
			Datum		args[] = {name, CStringGetTextDatum(ddl->name),
				BoolGetDatum(!ddl->conditional && !ddl->replace), BoolGetDatum(request)};
			const char *format = src_version != NULL ? src_version :
				ddl->kind != GQL_CREATE_OPEN_GRAPH ? GQL_FORMAT_JSONB :
				request ? GQL_FORMAT_TYPED_INCARNATION :
				gql_typed_open_graphs ? GQL_FORMAT_TYPED_DIRECTION : GQL_FORMAT_JSONB;
			const char *sql = psprintf("SELECT gql._create_graph_storage($1, $2, %s, $3, $4)",
									   quote_literal_cstr(format));

			created.schema = graph;
			execute_storage_create(&created, sql, lengthof(types), types, args);
			check_storage_site(&created, ddl->name);
		}
		if (OidIsValid(array_oid))
		{
			const char *metadata = quote_qualified_identifier(graph, "_graph");
			char	   *sql;
			Oid			relid;

			/* A nullable array records the dependency without invoking a domain default. */
			sql = psprintf("ALTER TABLE %s ADD COLUMN graph_type %s[]", metadata, qualified);
			if (SPI_execute(sql, false, 0) != SPI_OK_UTILITY)
				elog(ERROR, "could not bind GQL graph type");
			relid = get_relname_relid("_graph", get_namespace_oid(graph, false));
			if (get_atttype(relid, get_attnum(relid, "graph_type")) != array_oid)
				ereport(ERROR,
						(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
						 errmsg("GQL graph type %s changed during binding", qualified)));
		}
		if (definition != NULL)
		{
			add_type_check(graph, definition->node_types, false, false);
			add_type_check(graph, definition->edge_types, true, false);
			add_endpoint_checks(graph, definition->edge_types);
			store_graph_declaration(graph, source);
			check_storage_site(&created, ddl->name);
		}
		if (src_graph != NULL)
		{
			const char *direction = (strcmp(src_version, GQL_FORMAT_TYPED_DIRECTION) == 0 ||
									 strcmp(src_version, GQL_FORMAT_TYPED_INCARNATION) == 0) ? ", directed" : "";
			char	   *copy_sql;

			/* The destination's insertion triggers assign fresh incarnations. */
			check_storage_site(&original, ddl->copy_of_graph);
			copy_sql = psprintf(
				"INSERT INTO %s (id, kind) "
				"SELECT id, 'n' FROM ONLY %s UNION ALL SELECT id, 'e' FROM ONLY %s; "
				"INSERT INTO %s (id, properties, labels) "
				"SELECT id, properties, labels FROM ONLY %s; "
				"INSERT INTO %s (id, source, target, label, properties%s) "
				"SELECT id, source, target, label, properties%s FROM ONLY %s; "
				"SELECT pg_catalog.setval(%s, "
				"COALESCE((SELECT pg_catalog.max(id::pg_catalog.int8) FROM ONLY %s), 1), "
				"EXISTS (SELECT 1 FROM ONLY %s));",
				quote_qualified_identifier(graph, "_ids"),
				quote_qualified_identifier(src_graph, "nodes"),
				quote_qualified_identifier(src_graph, "edges"),
				quote_qualified_identifier(graph, "nodes"),
				quote_qualified_identifier(src_graph, "nodes"),
				quote_qualified_identifier(graph, "edges"), direction, direction,
				quote_qualified_identifier(src_graph, "edges"),
				quote_literal_cstr(quote_qualified_identifier(graph, "id_seq")),
				quote_qualified_identifier(graph, "_ids"),
				quote_qualified_identifier(graph, "_ids"));
			if (SPI_execute(copy_sql, false, 0) != SPI_OK_SELECT)
				elog(ERROR, "could not copy GQL graph elements");
			check_storage_site(&original, ddl->copy_of_graph);
			check_storage_site(&created, ddl->name);
		}
	}
}

Datum
pg_gql_execute_ddl(PG_FUNCTION_ARGS)
{
	List	   *statements;
	ListCell   *cell;
	bool		sequence;
	HTAB	   *sites = NULL;
	bool		request = gql_claim_catalog_request();
	int			max_bytes = request ? GQL_QUERY_MAX_BYTES : GQL_DDL_MAX_BYTES;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("GQL DDL statement must not be null")));
	if (toast_raw_datum_size(PG_GETARG_DATUM(0)) - VARHDRSZ > max_bytes)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL DDL statement exceeds %d bytes", max_bytes)));
	statements = gql_parse_graph_ddl_sequence(text_to_cstring(PG_GETARG_TEXT_PP(0)));
	sequence = list_length(statements) > 1;
	if (request && (XactReadOnly || sequence))
		sites = annotate_catalog_request_names(statements,
											   XactReadOnly || gql_is_open_graph_ddl_sequence(statements));
	if (request && XactReadOnly)
		gql_begin_procedure_execution();
	if (XactReadOnly)
		ereport(ERROR,
				(errcode(GQL_STATUS_READ_ONLY_TRANSACTION),
				 errmsg("cannot modify the GQL catalog in a read-only transaction"),
				 request ? gql_status_detail(GQL_STATUS_READ_ONLY_TRANSACTION) : 0));
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for GQL DDL");
	if (sequence)
		PushCopiedSnapshot(GetActiveSnapshot());
	foreach(cell, statements)
	{
		const GqlGraphDdl *ddl = lfirst(cell);
		GqlCatalogNameState *site;

		if (cell != list_head(statements))
		{
			/* Later clauses see this statement's earlier changes, also in read-only SPI calls. */
			CommandCounterIncrement();
			UpdateActiveSnapshotCommandId();
		}
		site = check_catalog_site(sites, ddl);
		execute_graph_ddl(ddl, request);
		if (site)
		{
			if (ddl->kind == GQL_DROP_GRAPH)
				site->occupant = (GqlGraphIdentity) {0};
			else if (!ddl->conditional || !OidIsValid(site->occupant.metadata))
				site->occupant = gql_graph_identity(gql_graph_catalog_id(ddl->name));
		}
	}
	if (sequence)
		PopActiveSnapshot();
	SPI_finish();
	PG_RETURN_VOID();
}
