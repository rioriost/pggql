/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/genam.h"
#include "access/htup_details.h"
#include "access/table.h"
#include "catalog/namespace.h"
#include "catalog/pg_am_d.h"
#include "catalog/pg_class.h"
#include "catalog/pg_statistic.h"
#include "catalog/pg_type.h"
#include "executor/spi.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "nodes/bitmapset.h"
#include "port/pg_bitutils.h"
#include "utils/acl.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/lsyscache.h"
#include "utils/numeric.h"
#include "utils/rel.h"
#include "utils/rls.h"
#include "utils/syscache.h"

#include "query.h"

#define GQL_AUTOPLAN_MIN_EDGES 4096
#define GQL_FIXED_AGG_MIN_INPUT_ROWS 512
#define GQL_FIXED_AGG_MIN_LABEL_NODES 16
#define GQL_FIXED_AGG_BATCH_SIZE 16384
#define GQL_CYCLE_MIN_FORWARD_DEGREE 32
#define GQL_CYCLE_MAX_REVERSE_DEGREE 32
#define GQL_OLD_ELEMENT "old_element"

typedef enum GqlBindingScope
{
	GQL_BIND_SINGLETON,
	GQL_BIND_QUANTIFIED_EDGE,
	GQL_BIND_REPEATED_BODY,
	GQL_BIND_REPEATED_QUANTIFIED_EDGE
} GqlBindingScope;

typedef struct GqlBinding
{
	const char *name;
	const GqlRepeatedPath *owner;
	int			control_term;
	int			body_term;
	GqlBindingScope scope;
	int			orientation_of;
	bool		node;
	bool		properties;
	bool		labels;
	bool		endpoints;
	unsigned int patterns;
	unsigned int oriented_patterns;
} GqlBinding;

typedef struct GqlNodeAlias
{
	const char *name;
	const char *canonical;
} GqlNodeAlias;

typedef struct GqlBindings
{
	GqlBinding	entities[GQL_MAX_BINDINGS];
	int			count;
	List	   *node_aliases;
} GqlBindings;

typedef struct GqlTermFilter
{
	const Bitmapset *prefix;
	GqlRepeatedPath *iteration;
	GqlEdgePattern *hop;
	int			first_node;
	bool		deferred;
} GqlTermFilter;

static void emit_result_inputs(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
							   const char *insert_nodes, int returning_binding);
static void emit_fixed_match(StringInfo sql, GqlQuery *query, const GqlBinding *bindings,
							 int nbindings, GqlQueryPlan *plan, const char *graph, Oid graphid,
							 int target, int only_pattern, bool recheck_witness, int skip_edge);
static void emit_fixed_selected_match(StringInfo sql, GqlQuery *query, const GqlBinding *bindings,
									  int nbindings, GqlQueryPlan *plan, const char *graph, Oid graphid);
static void emit_scalar_member(StringInfo sql, const GqlScalarExpr *expr, bool as_json);
static void emit_member_reference(StringInfo sql, const GqlExpr *ref, Oid type);
static void bind_compound_mapping(GqlQueryPlan *plan, GqlScalarExpr *expr);
static void bind_group_mapping(GqlQueryPlan *plan, GqlExpr *expr);
static void emit_hydrated_group(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr,
								const char *group, int levels, bool as_json);

static bool
same_name(const char *left, const char *right)
{
	return left != NULL && right != NULL && strcmp(left, right) == 0;
}

static const char *
canonical_node_name(const GqlBindings *bindings, const char *name)
{
	ListCell   *cell;

	foreach(cell, bindings->node_aliases)
	{
		const GqlNodeAlias *alias = lfirst(cell);

		if (same_name(name, alias->name))
			return alias->canonical;
	}
	return name;
}

static int
find_entity(const GqlBindings *bindings, const char *name)
{
	if (name != NULL)
	{
		name = canonical_node_name(bindings, name);
		for (int i = 0; i < bindings->count; i++)
			if (same_name(name, bindings->entities[i].name))
				return i;
	}
	return -1;
}

static const GqlPattern *
find_pattern_path(const GqlPattern *patterns, int count, const char *name,
				  const GqlSubpath **subpath)
{
	if (subpath != NULL)
		*subpath = NULL;
	if (name == NULL)
		return NULL;
	for (int i = 0; i < count; i++)
	{
		ListCell   *cell;

		if (same_name(name, patterns[i].name))
			return &patterns[i];
		foreach(cell, patterns[i].subpaths)
		{
			const GqlSubpath *range = lfirst(cell);

			if (same_name(name, range->name))
			{
				if (subpath != NULL)
					*subpath = range;
				return &patterns[i];
			}
		}
	}
	return NULL;
}

static const GqlPattern *
find_path(const GqlQuery *query, const char *name, const GqlSubpath **subpath)
{
	const GqlPattern *path = find_pattern_path(query->patterns, query->npatterns, name, subpath);

	if (path == NULL && query->insert != NULL)
		path = find_pattern_path(query->insert->patterns, query->insert->npatterns, name, subpath);
	return path;
}

static const GqlPattern *
find_repeated_path(const GqlQuery *query, const char *name, const GqlSubpath **subpath,
				   const GqlRepeatedPath **owner)
{
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];
		ListCell   *cell;

		foreach(cell, pattern->repeat_scopes)
		{
			const GqlRepeatedPath *repeat = lfirst(cell);

			if (find_pattern_path(&repeat->body, 1, name, subpath) != NULL)
			{
				*owner = repeat;
				return pattern;
			}
		}
	}
	return NULL;
}

static const GqlPattern *
find_declared_path(const GqlQuery *query, const char *name, const GqlSubpath **subpath)
{
	const GqlPattern *path = find_path(query, name, subpath);
	const GqlRepeatedPath *owner;

	/* Iteration-local names still share the query's declaration namespace. */
	if (path == NULL && name != NULL)
	{
		path = find_repeated_path(query, name, subpath, &owner);
		if (path != NULL)
			path = &owner->body;
	}
	return path;
}

static bool
supports_typed_group_results(const GqlQuery *query)
{
	return query->mutation == GQL_MUTATION_NONE || query->mutation == GQL_MUTATION_INSERT ||
		query->batch_quantified_mutation;
}

static bool
is_group_list(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_VARIABLE ||
		expr->kind == GQL_EXPR_GROUP_ELEMENTS || expr->kind == GQL_EXPR_GROUP_IDENTITY ||
		expr->elementwise;
}

static void
collect_node_aliases(const GqlQuery *query, GqlBindings *bindings, const GqlPattern *pattern)
{
	for (int i = 0; i <= pattern->nedges; i++)
	{
		const GqlNodePattern *node = &pattern->nodes[i];
		ListCell   *cell;

		foreach(cell, node->aliases)
		{
			const char *name = lfirst(cell);
			const char *canonical = canonical_node_name(bindings, node->name);
			const char *other = canonical_node_name(bindings, name);
			GqlNodeAlias *alias;
			ListCell   *entry;

			if (find_declared_path(query, name, NULL) != NULL)
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_ALIAS),
						 errmsg("GQL path variable conflicts with a node or edge variable")));
			if (same_name(canonical, other))
				continue;
			/* Co-located declarations can link previously distinct alias sets. */
			foreach(entry, bindings->node_aliases)
			{
				alias = lfirst(entry);
				if (same_name(alias->canonical, other))
					alias->canonical = canonical;
			}
			alias = palloc(sizeof(GqlNodeAlias));
			alias->name = other;
			alias->canonical = canonical;
			bindings->node_aliases = lappend(bindings->node_aliases, alias);
		}
		if (i < pattern->nedges && pattern->repeats[i] != NULL)
			collect_node_aliases(query, bindings, &pattern->repeats[i]->body);
	}
}

static int
bind_entity(GqlQuery *query, GqlBindings *bindings, const char *name, bool node, int pattern,
			GqlBindingScope scope, const GqlRepeatedPath *owner)
{
	int			binding = find_entity(bindings, name);

	if (find_declared_path(query, name, NULL) != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_DUPLICATE_ALIAS),
				 errmsg("GQL path variable conflicts with a node or edge variable")));
	if (binding < 0)
	{
		if (bindings->count == GQL_MAX_BINDINGS)
			elog(ERROR, "GQL plan exceeded its entity binding bound");
		binding = bindings->count++;
		bindings->entities[binding].name = canonical_node_name(bindings, name);
		bindings->entities[binding].node = node;
		bindings->entities[binding].scope = scope;
		bindings->entities[binding].owner = owner;
	}
	else if (scope != bindings->entities[binding].scope ||
			 owner != bindings->entities[binding].owner || scope == GQL_BIND_QUANTIFIED_EDGE ||
			 scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE)
		ereport(ERROR,
				(errcode(ERRCODE_DUPLICATE_ALIAS),
				 errmsg("GQL variable \"%s\" conflicts with a binding in another scope", name)));
	else if (node != bindings->entities[binding].node)
		ereport(ERROR,
				(errcode(ERRCODE_DUPLICATE_ALIAS),
				 errmsg("GQL variable cannot refer to both a node and an edge")));
	if (pattern >= 0)
		bindings->entities[binding].patterns |= 1U << pattern;
	return binding;
}

static void
bind_edge(GqlQuery *query, GqlBindings *bindings, GqlEdgePattern *edge, int pattern)
{
	int			prior_count = bindings->count;

	edge->binding = bind_entity(query, bindings, edge->name, false, pattern, GQL_BIND_SINGLETON, NULL);
	edge->match_binding = edge->binding;
	if (edge->direction == GQL_EDGE_EITHER)
	{
		/* A repeated edge shares identity, but not its order in the path. */
		if (edge->binding < prior_count)
			edge->match_binding = bind_entity(query, bindings, NULL, false, pattern, GQL_BIND_SINGLETON, NULL);
		bindings->entities[edge->match_binding].oriented_patterns = 1U << pattern;
		bindings->entities[edge->match_binding].orientation_of = edge->binding;
	}
}

static int
number_repeat_scopes(GqlPattern *root, GqlPattern *scope, int term)
{
	for (int i = 0; i < scope->nedges; i++)
	{
		GqlRepeatedPath *repeat = scope->repeats[i];

		if (repeat == NULL)
			term++;
		else
		{
			repeat->entry = term++;
			repeat->pattern = root;
			root->repeat_scopes = lappend(root->repeat_scopes, repeat);
			repeat->slot = list_length(root->repeat_scopes);
			term = repeat->after = number_repeat_scopes(root, &repeat->body, term);
		}
	}
	return term;
}

static void check_pattern_path_names(const GqlQuery *query, const GqlPattern *pattern);

static void
bind_repeated_body(GqlQuery *query, GqlBindings *bindings, GqlRepeatedPath *repeat, int pattern)
{
	GqlPattern *body = &repeat->body;
	int			term = repeat->entry + 1;

	check_pattern_path_names(query, body);
	for (int i = 0; i <= body->nedges; i++)
	{
		GqlNodePattern *node = &body->nodes[i];

		node->binding = bind_entity(query, bindings, node->name, true, pattern,
									GQL_BIND_REPEATED_BODY, repeat);
		if (i < body->nedges && body->repeats[i] != NULL)
		{
			GqlRepeatedPath *child = body->repeats[i];

			bind_repeated_body(query, bindings, child, pattern);
			term = child->after;
		}
		else if (i < body->nedges)
		{
			GqlEdgePattern *edge = &body->edges[i];

			edge->binding = bind_entity(query, bindings, edge->name, false, pattern,
										edge->quantified ? GQL_BIND_REPEATED_QUANTIFIED_EDGE :
										GQL_BIND_REPEATED_BODY, repeat);
			bindings->entities[edge->binding].control_term = term++;
			bindings->entities[edge->binding].body_term = i;
		}
	}
}

static void
check_pattern_path_names(const GqlQuery *query, const GqlPattern *pattern)
{
	ListCell   *cell;

	if (pattern->name != NULL && find_declared_path(query, pattern->name, NULL) != pattern)
		ereport(ERROR,
				(errcode(ERRCODE_DUPLICATE_ALIAS),
				 errmsg("GQL path variable \"%s\" is declared more than once", pattern->name)));
	foreach(cell, pattern->subpaths)
	{
		const GqlSubpath *subpath = lfirst(cell);
		const GqlSubpath *first;

		find_declared_path(query, subpath->name, &first);
		if (first != subpath)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_ALIAS),
					 errmsg("GQL path variable \"%s\" is declared more than once", subpath->name)));
	}
}

static void
resolve_bindings(GqlQuery *query, GqlBindings *bindings)
{
	for (int i = 0; i < query->npatterns; i++)
		number_repeat_scopes(&query->patterns[i], &query->patterns[i], 0);
	for (int i = 0; i < query->npatterns; i++)
		collect_node_aliases(query, bindings, &query->patterns[i]);
	for (int i = 0; i < query->npatterns; i++)
	{
		GqlPattern *pattern = &query->patterns[i];

		check_pattern_path_names(query, pattern);
		for (int j = 0; j <= pattern->nedges; j++)
		{
			GqlNodePattern *node = &pattern->nodes[j];

			node->binding = bind_entity(query, bindings, node->name, true, i, GQL_BIND_SINGLETON, NULL);
			if (j == pattern->nedges)
				break;
			if (pattern->repeats[j] != NULL)
				bind_repeated_body(query, bindings, pattern->repeats[j], i);
			else
			{
				GqlEdgePattern *edge = &pattern->edges[j];

				if (query->quantified)
					edge->binding = bind_entity(query, bindings, edge->name, false, i,
												edge->quantified ? GQL_BIND_QUANTIFIED_EDGE : GQL_BIND_SINGLETON, NULL);
				else
					bind_edge(query, bindings, edge, i);
			}
		}
	}
}

static Oid
gql_type_oid(const char *name)
{
	Oid			type = GetSysCacheOid2(TYPENAMENSP, Anum_pg_type_oid,
									   CStringGetDatum(name),
									   ObjectIdGetDatum(get_namespace_oid("gql", false)));

	if (!OidIsValid(type))
		elog(ERROR, "gql.%s type is missing", name);
	return type;
}

static int
group_parent_levels(const GqlRepeatedPath *owner)
{
	int			levels = 0;

	for (; owner != NULL && owner->parent != NULL; owner = owner->parent)
		levels++;
	return levels;
}

static void
resolve_expression(GqlQuery *query, GqlBindings *bindings, GqlExpr *expr, Oid graphid,
				   int local_binding, bool projection)
{
	bool		path_metadata = gql_is_path_metadata(expr);
	bool		path_expression = path_metadata || expr->kind == GQL_EXPR_PATH_IDENTITY ||
		gql_is_path_projection(expr);
	bool		binding_columns = local_binding < 0 &&
		(!query->quantified || gql_segmented_path(query) || query->insert != NULL);
	bool		group_list = expr->kind == GQL_EXPR_GROUP_ELEMENTS || expr->kind == GQL_EXPR_GROUP_IDENTITY;
	bool		group;
	bool		properties;
	bool		labels;

	if (expr->kind == GQL_EXPR_COMPOUND)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("compound GQL expressions here require a group result expression"),
				 internalerrquery(query->source),
				 internalerrposition(expr->position)));
	expr->binding = local_binding >= 0 ? local_binding : find_entity(bindings, expr->variable);
	if (gql_is_path_group(expr))
	{
		if (!supports_typed_group_results(query) || (!projection && expr->kind == GQL_EXPR_GROUP_PATHS))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GROUP_PATHS requires a GQL result projection with a selected witness")));
		expr->path = find_repeated_path(query, expr->variable, &expr->subpath, &expr->repeat);
		if (expr->path == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GROUP_PATHS requires a named GQL subpath inside a repeated body")));
		query->need_node_ids = query->need_edge_ids = true;
		if (expr->kind == GQL_EXPR_GROUP_PATHS)
		{
			query->has_hydrated_projection = true;
			expr->group_levels = group_parent_levels(expr->repeat);
			expr->type = expr->group_levels != 0 ? JSONBARRAYOID : get_array_type(gql_type_oid("path_value"));
		}
		else
			expr->type = get_array_type(graphid);
		return;
	}
	if (expr->binding < 0 && !expr->iteration_path)
		expr->path = find_path(query, expr->variable, &expr->subpath);
	if (expr->binding < 0 && expr->path == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_COLUMN),
				 errmsg("undefined GQL variable \"%s\"", expr->variable),
				 internalerrquery(query->source),
				 internalerrposition(expr->position)));
	if (expr->iteration_path && !path_metadata && expr->kind != GQL_EXPR_PATH_IDENTITY)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL repeated subpath variables support only path comparison and ID or length metadata"),
				 internalerrquery(query->source),
				 internalerrposition(expr->position)));
	group = local_binding < 0 && expr->binding >= 0 &&
		bindings->entities[expr->binding].scope != GQL_BIND_SINGLETON;
	if (group)
	{
		expr->repeat = bindings->entities[expr->binding].owner;
		expr->group_edge_term = bindings->entities[expr->binding].scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE ?
			bindings->entities[expr->binding].body_term : -1;
	}
	if (expr->kind == GQL_EXPR_VARIABLE && !group)
	{
		expr->kind = expr->path != NULL ? GQL_EXPR_PATH_VALUE : GQL_EXPR_ELEMENT;
		path_expression = expr->path != NULL;
	}
	if (!projection && (expr->kind == GQL_EXPR_ELEMENT || gql_is_path_projection(expr)))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 (expr->kind == GQL_EXPR_ELEMENT ?
				  errmsg("GQL element values are supported only as direct RETURN projections") :
				  errmsg("GQL path values are supported only as direct RETURN projections")),
				 errhint("Use a scalar expression or path metadata here.")));
	if (group_list && !group)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GROUP_ELEMENTS requires a GQL group variable")));
	if (expr->kind == GQL_EXPR_GROUP_ELEMENTS && (!projection || !supports_typed_group_results(query)))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL group element values require a result projection with a selected witness")));
	if (group && expr->kind != GQL_EXPR_VARIABLE && !group_list)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL group variable \"%s\" is a list, not a single element or path", expr->variable),
				 internalerrquery(query->source),
				 internalerrposition(expr->position)));
	if (group && expr->kind != GQL_EXPR_GROUP_IDENTITY &&
		(bindings->entities[expr->binding].scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE ||
		 group_parent_levels(expr->repeat) != 0))
	{
		if (!supports_typed_group_results(query))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("nested GQL groups require a result projection with a selected witness")));
		expr->nested_edge_group = bindings->entities[expr->binding].scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE;
		expr->group_levels = group_parent_levels(expr->repeat);
		expr->group_node = bindings->entities[expr->binding].node;
		expr->type = JSONBARRAYOID;
		query->has_hydrated_projection = true;
		return;
	}
	if (path_expression != (expr->path != NULL))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("path metadata functions require a path variable; entity expressions require a node or edge")));
	if (expr->kind == GQL_EXPR_LABEL && bindings->entities[expr->binding].node)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("LABEL requires an edge variable")));
	if (expr->kind == GQL_EXPR_LABELS && !bindings->entities[expr->binding].node)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("LABELS requires a node variable")));
	properties = expr->kind == GQL_EXPR_ELEMENT || expr->kind == GQL_EXPR_PROPERTY;
	labels = expr->kind == GQL_EXPR_ELEMENT || expr->kind == GQL_EXPR_LABEL ||
		expr->kind == GQL_EXPR_LABELS || expr->kind == GQL_EXPR_LABELED;
	if (properties || labels)
	{
		if (binding_columns)
		{
			bindings->entities[expr->binding].properties |= properties;
			bindings->entities[expr->binding].labels |= labels;
		}
		else if (query->quantified && local_binding < 0)
		{
			query->need_start_properties |= properties && expr->binding == 0;
			query->need_end_properties |= properties && expr->binding == 2;
			query->need_start_labels |= labels && expr->binding == 0;
			query->need_end_labels |= labels && expr->binding == 2;
		}
	}
	switch (expr->kind)
	{
		case GQL_EXPR_ELEMENT:
			expr->element_node = bindings->entities[expr->binding].node;
			expr->type = gql_type_oid(expr->element_node ? "node_value" : "edge_value");
			bindings->entities[expr->binding].endpoints = !expr->element_node;
			break;
		case GQL_EXPR_PROPERTY:
			if (!OidIsValid(expr->type))
				expr->type = JSONBOID;
			break;
		case GQL_EXPR_LABEL:
		case GQL_EXPR_LABELS:
		case GQL_EXPR_LABELED:
			if (expr->kind == GQL_EXPR_LABELS && query->quantified &&
				!gql_segmented_path(query) && query->mutation == GQL_MUTATION_NONE)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("LABELS currently requires a fixed pattern")));
			if (expr->kind == GQL_EXPR_LABELED)
			{
				expr->label_node = bindings->entities[expr->binding].node;
				expr->type = BOOLOID;
			}
			else
				expr->type = expr->kind == GQL_EXPR_LABELS ? TEXTARRAYOID : TEXTOID;
			break;
		case GQL_EXPR_GRAPH_ID:
			expr->type = graphid;
			break;
		case GQL_EXPR_ELEMENT_ID:
			expr->type = TEXTOID;
			break;
		case GQL_EXPR_PATH_LENGTH:
			expr->type = INT4OID;
			break;
		case GQL_EXPR_PATH_VALUE:
		case GQL_EXPR_PATH_ELEMENTS:
		case GQL_EXPR_PATH_NODES:
		case GQL_EXPR_PATH_EDGES:
		{
			bool		nodes = expr->kind != GQL_EXPR_PATH_EDGES;
			bool		edges = expr->kind != GQL_EXPR_PATH_NODES;

			query->has_hydrated_projection = true;
			expr->path_from_rows = query->mutation != GQL_MUTATION_NONE &&
				!query->batch_quantified_mutation &&
				(query->insert == NULL ||
				 find_pattern_path(query->insert->patterns, query->insert->npatterns, expr->variable, NULL) != NULL);
			if (!expr->path_from_rows)
			{
				query->need_node_ids |= nodes;
				query->need_edge_ids |= edges;
			}
			else if (query->insert != NULL)
			{
				const GqlPattern *pattern = expr->path;

				for (int i = 0; i <= pattern->nedges; i++)
				{
					if (nodes)
					{
						GqlBinding *node = &bindings->entities[pattern->nodes[i].binding];

						node->properties = node->labels = true;
					}
					if (edges && i < pattern->nedges)
					{
						GqlBinding *edge = &bindings->entities[pattern->edges[i].binding];

						edge->properties = edge->labels = edge->endpoints = true;
					}
				}
			}
			if (gql_is_path_members(expr))
				expr->type = get_array_type(gql_type_oid(nodes ? "node_value" : "edge_value"));
			else
				expr->type = expr->kind == GQL_EXPR_PATH_ELEMENTS ?
					get_array_type(gql_type_oid("path_element")) : gql_type_oid("path_value");
			break;
		}
		case GQL_EXPR_PATH_IDENTITY:
			query->need_node_ids = query->need_edge_ids = true;
			expr->type = get_array_type(graphid);
			break;
		case GQL_EXPR_NODE_IDS:
			query->need_node_ids = true;
			expr->type = get_array_type(graphid);
			break;
		case GQL_EXPR_EDGE_IDS:
			query->need_edge_ids = true;
			expr->type = get_array_type(graphid);
			break;
		case GQL_EXPR_GROUP_ELEMENTS:
			query->has_hydrated_projection = true;
			expr->group_node = bindings->entities[expr->binding].node;
			if (!gql_segmented_path(query))
				query->need_edge_ids = true;
			expr->type = get_array_type(gql_type_oid(expr->group_node ? "node_value" : "edge_value"));
			break;
		case GQL_EXPR_GROUP_IDENTITY:
		case GQL_EXPR_VARIABLE:
			if (!gql_segmented_path(query))
				query->need_edge_ids = true;
			expr->type = get_array_type(graphid);
			break;
		case GQL_EXPR_AGGREGATE:
		case GQL_EXPR_COMPOUND:
		case GQL_EXPR_GROUP_PATHS:
		case GQL_EXPR_PATH_GROUP_IDENTITY:
			elog(ERROR, "unexpected expression in GQL scalar type resolution");
	}
}

static bool
supported_numeric_type(Oid type)
{
	return type == INT4OID || type == INT8OID || type == NUMERICOID;
}

static void
use_result_list_identity(const GqlQuery *query, GqlExpr *expr)
{
	if (expr->kind == GQL_EXPR_GROUP_ELEMENTS && supports_typed_group_results(query))
		expr->kind = GQL_EXPR_GROUP_IDENTITY;
	else if (expr->kind == GQL_EXPR_GROUP_PATHS)
		expr->kind = GQL_EXPR_PATH_GROUP_IDENTITY;
	else if (gql_is_path_members(expr))
		expr->kind = expr->kind == GQL_EXPR_PATH_NODES ? GQL_EXPR_NODE_IDS : GQL_EXPR_EDGE_IDS;
	else if (gql_is_path_projection(expr) ||
			 (expr->kind == GQL_EXPR_VARIABLE && find_path(query, expr->variable, NULL) != NULL))
		expr->kind = GQL_EXPR_PATH_IDENTITY;
}

static Oid
aggregate_result_type(const GqlExpr *expr, Oid type)
{
	int			levels = expr->group_levels + expr->nested_edge_group;

	return levels == 0 ? type : get_array_type(levels == 1 ? type : JSONBOID);
}

static Oid
scalar_operator_type(const GqlScalarExpr *expr)
{
	switch (expr->kind)
	{
		case GQL_SCALAR_CAST:
			return expr->type;
		case GQL_SCALAR_CONCAT:
			return TEXTOID;
		case GQL_SCALAR_CASE:
			return JSONBOID;
		case GQL_SCALAR_COMPARE:
		case GQL_SCALAR_NULL_TEST:
		case GQL_SCALAR_NOT:
		case GQL_SCALAR_AND:
		case GQL_SCALAR_OR:
			return BOOLOID;
		default:
			return NUMERICOID;
	}
}

static bool
group_member_kind(GqlExprKind kind)
{
	return kind == GQL_EXPR_PROPERTY || kind == GQL_EXPR_GRAPH_ID ||
		kind == GQL_EXPR_ELEMENT_ID || kind == GQL_EXPR_LABEL ||
		kind == GQL_EXPR_LABELS || kind == GQL_EXPR_LABELED;
}

static void
set_group_source(GqlExpr *expr, const GqlBindings *bindings, int binding)
{
	const GqlBinding *source = &bindings->entities[binding];

	expr->binding = binding;
	expr->group_node = source->node;
	expr->repeat = source->owner;
	expr->group_levels = group_parent_levels(expr->repeat);
	expr->nested_edge_group = source->scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE;
	expr->group_edge_term = expr->nested_edge_group ? source->body_term : -1;
}

static void
collect_compound_members(const GqlQuery *query, const GqlBindings *bindings, GqlScalarExpr *scalar,
						 GqlExpr *mapping)
{
	if (scalar->kind == GQL_SCALAR_REFERENCE)
	{
		GqlExpr    *ref = scalar->reference;
		int			index = find_entity(bindings, ref->variable);
		List	  **refs;
		ListCell   *cell;

		if (index < 0 || bindings->entities[index].patterns == 0)
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_COLUMN),
					 errmsg("a compound GQL group expression can reference only MATCH variables: \"%s\"",
							ref->variable),
					 internalerrquery(query->source),
					 internalerrposition(ref->position)));
		ref->binding = index;
		ref->group_broadcast = bindings->entities[index].scope == GQL_BIND_SINGLETON;
		if (query->fabric_compatibility && !ref->for_member && !ref->group_broadcast)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("a GQL group variable is a list, not a scalar, in Fabric compatibility mode"),
					 internalerrquery(query->source),
					 internalerrposition(ref->position)));
		refs = ref->group_broadcast ? &mapping->group_broadcasts : &mapping->group_members;
		foreach(cell, *refs)
		{
			const GqlExpr *other = lfirst(cell);

			if (other->binding == index)
			{
				ref->group_column = foreach_current_index(cell);
				return;
			}
		}
		if (!ref->group_broadcast && *refs != NIL)
		{
			const GqlExpr *first = linitial(*refs);
			const GqlBinding *left = &bindings->entities[first->binding];
			const GqlBinding *right = &bindings->entities[index];

			if (left->scope != GQL_BIND_REPEATED_BODY || right->scope != GQL_BIND_REPEATED_BODY ||
				left->owner != right->owner)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("GQL group references in one expression must share an iteration"),
						 internalerrquery(query->source),
						 internalerrposition(ref->position)));
		}
		ref->group_column = list_length(*refs);
		*refs = lappend(*refs, ref);
		return;
	}
	if (scalar->left != NULL)
		collect_compound_members(query, bindings, scalar->left, mapping);
	if (scalar->right != NULL)
		collect_compound_members(query, bindings, scalar->right, mapping);
	if (scalar->otherwise != NULL)
		collect_compound_members(query, bindings, scalar->otherwise, mapping);
}

static void
resolve_compound_members(GqlQuery *query, GqlBindings *bindings, GqlScalarExpr *scalar,
						 Oid graphid)
{
	if (scalar->kind == GQL_SCALAR_REFERENCE)
	{
		GqlExpr    *ref = scalar->reference;

		if (!group_member_kind(ref->kind))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("a compound GQL group expression requires scalar member references"),
					 internalerrquery(query->source),
					 internalerrposition(ref->position)));
		resolve_expression(query, bindings, ref, graphid, ref->binding, false);
		ref->group_node = bindings->entities[ref->binding].node;
		return;
	}
	if (scalar->left != NULL)
		resolve_compound_members(query, bindings, scalar->left, graphid);
	if (scalar->right != NULL)
		resolve_compound_members(query, bindings, scalar->right, graphid);
	if (scalar->otherwise != NULL)
		resolve_compound_members(query, bindings, scalar->otherwise, graphid);
}

static int
require_compound_group(const GqlQuery *query, const GqlBindings *bindings, GqlExpr *expr)
{
	if (expr->group_members == NIL)
		collect_compound_members(query, bindings, expr->compound, expr);
	if (expr->group_members == NIL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("a compound GQL expression requires a group binding"),
				 internalerrquery(query->source),
				 internalerrposition(expr->position)));
	return ((GqlExpr *) linitial(expr->group_members))->binding;
}

static List *
compound_group_members(const GqlExpr *expr)
{
	return expr->horizontal ? expr->operand->group_members : expr->group_members;
}

static List *
compound_group_broadcasts(const GqlExpr *expr)
{
	return expr->horizontal ? expr->operand->group_broadcasts : expr->group_broadcasts;
}

static bool
needs_dedicated_group_witness(const GqlExpr *expr)
{
	return compound_group_broadcasts(expr) != NIL || list_length(compound_group_members(expr)) > 1 ||
		(expr->repeat != NULL && expr->repeat->parent != NULL);
}

static void
resolve_result_expr(GqlQuery *query, GqlBindings *bindings, GqlExpr *expr, Oid graphid,
					bool projection)
{
	GqlExpr    *operand = expr->operand;
	bool		extremum;

	if (expr->kind == GQL_EXPR_COMPOUND && supports_typed_group_results(query))
	{
		int			binding = require_compound_group(query, bindings, expr);

		resolve_compound_members(query, bindings, expr->compound, graphid);
		set_group_source(expr, bindings, binding);
		expr->elementwise = true;
		expr->member_type = scalar_operator_type(expr->compound);
		expr->type = get_array_type(expr->nested_edge_group || expr->group_levels != 0 ?
								   JSONBOID : expr->member_type);
		query->has_hydrated_projection = true;
		/* Preserve expression errors even when the final result page is empty. */
		query->has_strict_group_result = true;
		query->need_edge_ids |= !gql_segmented_path(query);
		return;
	}
	if (expr->kind != GQL_EXPR_AGGREGATE)
	{
		if (supports_typed_group_results(query) && group_member_kind(expr->kind))
		{
			int			binding = find_entity(bindings, expr->variable);

			if (binding >= 0 && bindings->entities[binding].scope != GQL_BIND_SINGLETON)
			{
				resolve_expression(query, bindings, expr, graphid, binding, projection);
				set_group_source(expr, bindings, binding);
				expr->elementwise = true;
				expr->member_type = expr->type;
				expr->type = get_array_type(expr->kind == GQL_EXPR_LABELS || expr->nested_edge_group || expr->group_levels != 0 ?
										   JSONBOID : expr->member_type);
				query->has_hydrated_projection = true;
				query->need_edge_ids |= !gql_segmented_path(query);
				return;
			}
		}
		if (!projection && list_member_ptr(query->group_by, expr))
			use_result_list_identity(query, expr);
		resolve_expression(query, bindings, expr, graphid, -1, projection);
		return;
	}
	if (operand != NULL && operand->horizontal)
		resolve_result_expr(query, bindings, operand, graphid, false);
	else if (operand != NULL && operand->kind == GQL_EXPR_COMPOUND)
	{
		Assert(expr->horizontal);
		resolve_compound_members(query, bindings, operand->compound, graphid);
		operand->type = scalar_operator_type(operand->compound);
	}
	else if (expr->horizontal && operand->kind != GQL_EXPR_VARIABLE && operand->kind != GQL_EXPR_PROPERTY)
		resolve_expression(query, bindings, operand, graphid, expr->binding, false);
	if (expr->aggregate == GQL_AGG_COUNT)
	{
		expr->type = aggregate_result_type(expr, INT8OID);
		if (operand != NULL && !expr->horizontal && !operand->horizontal)
		{
			use_result_list_identity(query, operand);
			/* A singleton element is counted by its identity. */
			if (operand->kind == GQL_EXPR_VARIABLE)
				operand->kind = GQL_EXPR_GRAPH_ID;
			resolve_expression(query, bindings, operand, graphid, -1, false);
		}
		return;
	}

	Assert(operand != NULL);
	if (!expr->horizontal && !operand->horizontal)
		resolve_expression(query, bindings, operand, graphid, -1, false);
	extremum = expr->aggregate == GQL_AGG_MIN || expr->aggregate == GQL_AGG_MAX;
	if (!supported_numeric_type(operand->type) && !(extremum && operand->type == TEXTOID))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL %s requires %s input, not %s", gql_aggregate_name(expr->aggregate),
						extremum ? "numeric or text" : "numeric", format_type_be(operand->type)),
				 operand->type == JSONBOID ? errhint("Cast the property to a supported scalar type.") : 0,
				 internalerrquery(query->source),
				 internalerrposition(operand->position)));
	if (extremum)
		expr->type = aggregate_result_type(expr, operand->type);
	else if (expr->aggregate == GQL_AGG_SUM && operand->type == INT4OID)
		expr->type = aggregate_result_type(expr, INT8OID);
	else
		expr->type = aggregate_result_type(expr, NUMERICOID);
}

static void
resolve_aggregate_scope(GqlQuery *query, const GqlBindings *bindings, GqlExpr *expr)
{
	GqlExpr    *operand = expr->operand;
	int			binding;

	if (expr->kind != GQL_EXPR_AGGREGATE || operand == NULL)
		return;
	if (operand->kind == GQL_EXPR_AGGREGATE)
	{
		resolve_aggregate_scope(query, bindings, operand);
		if (!operand->horizontal)
			ereport(ERROR,
					(errcode(ERRCODE_GROUPING_ERROR),
					 errmsg("a nested GQL aggregate must be horizontal"),
					 internalerrquery(query->source),
					 internalerrposition(operand->position)));
		return;
	}
	if (operand->kind == GQL_EXPR_COMPOUND)
		binding = require_compound_group(query, bindings, operand);
	else if (operand->kind == GQL_EXPR_VARIABLE || group_member_kind(operand->kind))
		binding = find_entity(bindings, operand->variable);
	else
		return;
	if (binding < 0 || bindings->entities[binding].scope == GQL_BIND_SINGLETON)
		return;
	if (query->mutation != GQL_MUTATION_NONE && !query->batch_quantified_mutation &&
		query->insert == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL horizontal aggregates require a read or a batched mutation"),
				 internalerrquery(query->source),
				 internalerrposition(expr->position)));
	if (query->fabric_compatibility && expr->aggregate != GQL_AGG_COUNT &&
		operand->kind == GQL_EXPR_PROPERTY && !OidIsValid(operand->type))
		operand->type = NUMERICOID;
	if (expr->aggregate != GQL_AGG_COUNT && operand->kind != GQL_EXPR_COMPOUND &&
		(operand->kind == GQL_EXPR_VARIABLE ||
		 (operand->kind == GQL_EXPR_PROPERTY && !OidIsValid(operand->type))))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL horizontal %s requires a typed group property",
						gql_aggregate_name(expr->aggregate)),
				 errhint("Cast the group property to a supported scalar type."),
				 internalerrquery(query->source),
				 internalerrposition(operand->position)));
	expr->horizontal = true;
	set_group_source(expr, bindings, binding);
	query->has_strict_group_result |= gql_is_deferred_horizontal(expr);
	if (!gql_segmented_path(query) && (expr->distinct || operand->kind != GQL_EXPR_VARIABLE))
		query->need_edge_ids = true;
}

static void
resolve_projection_aggregates(GqlQuery *query, const GqlBindings *bindings)
{
	ListCell   *cell;
	bool		vertical = false;

	foreach(cell, query->projections)
	{
		GqlExpr    *expr = lfirst(cell);

		resolve_aggregate_scope(query, bindings, expr);
		vertical |= gql_is_vertical_aggregate(expr);
	}
	if (query->grouping == GQL_GROUP_IMPLICIT && !vertical)
		query->grouping = GQL_GROUP_NONE;
}

static int
bind_value(GqlQueryPlan *plan, Oid type, Datum datum, bool isnull)
{
	int			index = plan->nargs++;

	if (index >= GQL_QUERY_MAX_ARGS)
		elog(ERROR, "GQL plan exceeded its parameter bound");
	plan->types[index] = type;
	plan->values[index] = datum;
	plan->nulls[index] = isnull ? 'n' : ' ';
	return index + 1;
}

static int
bind_node_labels(GqlQueryPlan *plan, List *labels)
{
	Datum		small[GQL_MAX_NODE_LABELS];
	Datum	   *values = list_length(labels) > lengthof(small) ?
		palloc_array(Datum, list_length(labels)) : small;
	ArrayType  *array;
	ListCell   *cell;
	int			count = 0;

	foreach(cell, labels)
		values[count++] = CStringGetTextDatum(lfirst(cell));
	array = construct_array_builtin(values, count, TEXTOID);
	if (values != small)
		pfree(values);
	return bind_value(plan, TEXTARRAYOID, PointerGetDatum(array), false);
}

static int
bind_label_filter(GqlQueryPlan *plan, const GqlLabelFilter *labels, bool node)
{
	if (labels->names == NIL)
		return 0;
	if (node || labels->expr != NULL)
		return bind_node_labels(plan, labels->names);
	return bind_value(plan, TEXTOID, CStringGetTextDatum(linitial(labels->names)), false);
}

static bool
has_label_filter(const GqlLabelFilter *labels)
{
	return labels->expr != NULL || labels->names != NIL;
}

static void
emit_label_expr(StringInfo sql, const GqlLabelExpr *expr, const char *column, int argument, bool node)
{
	if (expr->kind == GQL_LABEL_NAME)
	{
		Assert(argument > 0);
		if (node)
			appendStringInfo(sql, "%s COLLATE pg_catalog.\"C\" OPERATOR(pg_catalog.@>) ARRAY[($%d)[%d]]",
							 column, argument, expr->index);
		else
			appendStringInfo(sql, "%s OPERATOR(pg_catalog.=) ($%d)[%d]",
							 column, argument, expr->index);
		return;
	}
	if (expr->kind == GQL_LABEL_WILDCARD)
	{
		if (node)
			appendStringInfo(sql, "pg_catalog.cardinality(%s) OPERATOR(pg_catalog.>) 0", column);
		else
			appendStringInfo(sql, "(%s IS NOT NULL)", column);
		return;
	}

	appendStringInfoChar(sql, '(');
	if (expr->kind == GQL_LABEL_NOT)
		appendStringInfoString(sql, "NOT ");
	emit_label_expr(sql, expr->left, column, argument, node);
	if (expr->kind != GQL_LABEL_NOT)
	{
		appendStringInfoString(sql, expr->kind == GQL_LABEL_AND ? " AND " : " OR ");
		emit_label_expr(sql, expr->right, column, argument, node);
	}
	appendStringInfoChar(sql, ')');
}

static void
emit_label_filter(StringInfo sql, const GqlLabelFilter *labels, const char *column, int argument, bool node)
{
	Assert(labels->expr != NULL || argument > 0);
	if (labels->expr != NULL)
		emit_label_expr(sql, labels->expr, column, argument, node);
	else if (node)
		appendStringInfo(sql, "%s COLLATE pg_catalog.\"C\" OPERATOR(pg_catalog.@>) $%d",
						 column, argument);
	else
		appendStringInfo(sql, "%s OPERATOR(pg_catalog.=) $%d", column, argument);
}

static const char *
edge_endpoint(GqlEdgeDirection direction, bool left)
{
	if (direction == GQL_EDGE_EITHER)
		return left ? "left_id" : "right_id";
	return left != (direction == GQL_EDGE_INCOMING) ? "source" : "target";
}

static GqlEdgeDirection
reverse_edge_direction(GqlEdgeDirection direction)
{
	if (direction == GQL_EDGE_EITHER)
		return direction;
	return direction == GQL_EDGE_OUTGOING ? GQL_EDGE_INCOMING : GQL_EDGE_OUTGOING;
}

static const char *
insert_endpoint(const GqlPattern *pattern, int binding)
{
	Assert(pattern->edges[0].direction != GQL_EDGE_EITHER);
	return edge_endpoint(pattern->edges[0].direction, binding == 0);
}

static void
emit_property_expression(StringInfo sql, const char *column, int key_arg, Oid type)
{
	if (type == JSONBOID)
		appendStringInfo(sql, "NULLIF(%s OPERATOR(pg_catalog.->) $%d, 'null'::pg_catalog.jsonb)",
						 column, key_arg);
	else
		appendStringInfo(sql, "gql._cast_property(%s OPERATOR(pg_catalog.->) $%d, NULL::pg_catalog.%s)",
						 column, key_arg, gql_property_sql_type(type));
}

static char *
entity_column(const GqlQuery *query, int binding, const char *name, bool path, int row_binding)
{
	if (!path)
		return psprintf("g%d.%s", row_binding >= 0 ? row_binding : binding, name);
	if (gql_segmented_path(query))
		return psprintf("p.g%d_%s", binding, name);
	return psprintf("p.%s_%s", binding == 0 ? "start" : "end", name);
}

static bool
expr_is_element_identity(const GqlExpr *expr)
{
	return expr->kind == GQL_EXPR_GRAPH_ID || expr->kind == GQL_EXPR_ELEMENT_ID;
}

static void
emit_element_id(StringInfo sql, const char *column)
{
	appendStringInfo(sql, "%s::pg_catalog.text COLLATE pg_catalog.\"C\"", column);
}

static void
emit_group_ids(StringInfo sql, const GqlQuery *query, int binding)
{
	Assert(query->quantified);
	if (gql_segmented_path(query))
		appendStringInfo(sql, "p.g%d_ids", binding);
	else
		appendStringInfoString(sql, "p.edge_ids");
}

static void
emit_element_value(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan,
				   int binding, bool node, bool path, bool old)
{
	static const char *const node_columns[] = {"labels", "properties"};
	static const char *const edge_columns[] = {"source", "target", "label", "properties"};
	const char *const *columns = node ? node_columns : edge_columns;
	int			ncolumns = node ? lengthof(node_columns) : lengthof(edge_columns);
	char	   *row = old ? NULL : entity_column(query, binding, "", path, -1);
	const char *prefix = old ? GQL_OLD_ELEMENT "." : row;
	char	   *graph = quote_literal_cstr(plan->graph);

	appendStringInfo(sql, "ROW(%sid, %s::pg_catalog.text", prefix, graph);
	pfree(graph);
	for (int i = 0; i < ncolumns; i++)
		appendStringInfo(sql, ", %s%s", prefix, columns[i]);
	appendStringInfo(sql, ")::gql.%s", node ? "node_value" : "edge_value");
	if (row != NULL)
		pfree(row);
}

static int
path_terms(const GqlExpr *expr)
{
	return expr->subpath != NULL ? expr->subpath->last_node - expr->subpath->first_node :
		expr->path->nedges;
}

static void
emit_path_slice(StringInfo sql, const GqlSubpath *subpath, bool nodes, const char *row)
{
	appendStringInfo(sql, "%s.%s_ids[(%s.outer_depths[%d] + 1):%s.outer_depths[%d]%s]",
					 row, nodes ? "node" : "edge", row, subpath->first_node + 1,
					 row, subpath->last_node + 1,
					 nodes ? " + 1" : "");
}

typedef struct GqlIteration
{
	const GqlRepeatedPath *repeat;
	const char *row;
	const char *index;			/* One-based ordinal across all invocations. */
	bool		end_pending;
} GqlIteration;

static void
emit_iteration_depth(StringInfo sql, const GqlIteration *iteration, int node)
{
	int			width = iteration->repeat->body.nedges;
	const char *row = iteration->row;

	if (iteration->end_pending && node == width)
		appendStringInfo(sql, "%s.depth", row);
	else
		appendStringInfo(sql, "%s.r%d_depths[((%s) - 1) * %d + %d]", row,
						 iteration->repeat->slot, iteration->index, width + 1, node + 1);
}

static void
emit_iteration_slice(StringInfo sql, const GqlSubpath *subpath, bool nodes, const GqlIteration *iteration)
{
	appendStringInfo(sql, "%s.%s_ids[", iteration->row, nodes ? "node" : "edge");
	emit_iteration_depth(sql, iteration, subpath->first_node);
	appendStringInfoString(sql, " + 1:");
	emit_iteration_depth(sql, iteration, subpath->last_node);
	appendStringInfoString(sql, nodes ? " + 1]" : "]");
}

static void
emit_iteration_rows(StringInfo sql, const GqlIteration *iteration)
{
	appendStringInfo(sql, "pg_catalog.generate_series(1, %s.iterations[%d]) AS iteration(n)",
					 iteration->row, iteration->repeat->slot);
}

static void
emit_group_span(StringInfo sql, const GqlRepeatedPath *repeat, const char *row, bool lower)
{
	if (repeat->parent == NULL)
	{
		if (lower)
			appendStringInfoChar(sql, '1');
		else
			appendStringInfo(sql, "%s.iterations[%d]", row, repeat->slot);
	}
	else if (lower)
		appendStringInfo(sql, "COALESCE(%s.r%d_ends[ord%d.n - 1], 0) + 1",
						 row, repeat->slot, repeat->parent->slot);
	else
		appendStringInfo(sql, "%s.r%d_ends[ord%d.n]", row, repeat->slot, repeat->parent->slot);
}

static void
emit_repeat_group_ids(StringInfo sql, const GqlRepeatedPath *const *chain, int level,
					  const GqlSubpath *subpath, int binding, int hop, List *members, const char *row)
{
	const GqlRepeatedPath *repeat = chain[level];
	int			slot = repeat->slot;
	bool		leaf = level == 0;
	char	   *ordinal;
	GqlIteration iteration;

	if (leaf && subpath == NULL && hop < 0 && members == NIL)
	{
		appendStringInfo(sql, "%s.g%d_ids[", row, binding);
		emit_group_span(sql, repeat, row, true);
		appendStringInfoChar(sql, ':');
		emit_group_span(sql, repeat, row, false);
		appendStringInfoChar(sql, ']');
		return;
	}

	appendStringInfo(sql, "ARRAY(SELECT m%d.id FROM pg_catalog.generate_series(", slot);
	emit_group_span(sql, repeat, row, true);
	appendStringInfoString(sql, ", ");
	emit_group_span(sql, repeat, row, false);
	appendStringInfo(sql, ") AS ord%d(n)", slot);
	if (!leaf)
	{
		/* Frame each child with its length including the marker (graph IDs are positive). */
		appendStringInfoString(sql, " CROSS JOIN LATERAL (SELECT ");
		emit_repeat_group_ids(sql, chain, level - 1, subpath, binding, hop, members, row);
		appendStringInfo(sql, " AS ids OFFSET 0) AS frame%d"
						 " CROSS JOIN LATERAL pg_catalog.unnest(pg_catalog.array_prepend("
						 " (pg_catalog.cardinality(frame%d.ids)::pg_catalog.int8 + 1)::gql.graphid, frame%d.ids))",
						 slot, slot, slot);
	}
	else if (members != NIL)
	{
		ListCell   *cell;

		/* Keep one contiguous tuple of member IDs for each leaf iteration. */
		appendStringInfoString(sql, " CROSS JOIN LATERAL pg_catalog.unnest(ARRAY[");
		foreach(cell, members)
		{
			const GqlExpr *ref = lfirst(cell);

			appendStringInfo(sql, "%s%s.g%d_ids[ord%d.n]", cell == list_head(members) ? "" : ", ",
							 row, ref->binding, slot);
		}
		appendStringInfoString(sql, "])");
	}
	else
	{
		ordinal = psprintf("ord%d.n", slot);
		iteration = (GqlIteration) {repeat, row, ordinal, false};
		appendStringInfoString(sql, " CROSS JOIN LATERAL pg_catalog.unnest(pg_catalog.array_append(");
		if (subpath != NULL)
		{
			emit_iteration_slice(sql, subpath, true, &iteration);
			if (subpath->first_node != subpath->last_node)
			{
				appendStringInfoString(sql, " OPERATOR(pg_catalog.||) ");
				emit_iteration_slice(sql, subpath, false, &iteration);
			}
		}
		else
		{
			GqlSubpath span = {.first_node = hop, .last_node = hop + 1};

			emit_iteration_slice(sql, &span, false, &iteration);
		}
		appendStringInfoString(sql, ", NULL::gql.graphid))");
		pfree(ordinal);
	}
	appendStringInfo(sql, " WITH ORDINALITY AS m%d(id,pos) ORDER BY ord%d.n, m%d.pos)", slot, slot, slot);
}

static void
emit_nested_group_ids(StringInfo sql, const GqlRepeatedPath *repeat, const GqlSubpath *subpath,
					  int binding, int hop, List *members, const char *row)
{
	const GqlRepeatedPath *chain[GQL_QUERY_MAX_PATH_NESTING];
	int			count = 0;

	for (; repeat != NULL; repeat = repeat->parent)
		chain[count++] = repeat;
	emit_repeat_group_ids(sql, chain, count - 1, subpath, binding, hop, members, row);
}

static void
emit_path_length(StringInfo sql, const GqlExpr *expr, const char *path_row)
{
	if (path_row == NULL)
		appendStringInfo(sql, "%d::pg_catalog.int4", path_terms(expr));
	else if (expr->subpath == NULL)
		appendStringInfo(sql, "%s.depth", path_row);
	else
		appendStringInfo(sql, "(%s.outer_depths[%d] - %s.outer_depths[%d])",
						 path_row, expr->subpath->last_node + 1, path_row, expr->subpath->first_node + 1);
}

static void
emit_path_ids(StringInfo sql, const GqlExpr *expr, const char *path_row, bool nodes,
			  bool fast_edge_insert, int selected_pattern)
{
	const GqlPattern *pattern = expr->path;
	int			start = expr->subpath != NULL ? expr->subpath->first_node : 0;
	int			count = path_terms(expr) + (nodes ? 1 : 0);

	if (path_row != NULL)
	{
		if (expr->subpath != NULL)
			emit_path_slice(sql, expr->subpath, nodes, path_row);
		else
			appendStringInfo(sql, "%s.%s_ids", path_row, nodes ? "node" : "edge");
	}
	else if (count == 0)
		appendStringInfoString(sql, "ARRAY[]::gql.graphid[]");
	else if (nodes && fast_edge_insert)
	{
		Assert(expr->subpath == NULL);
		appendStringInfo(sql, "ARRAY[g1.%s, g1.%s]", insert_endpoint(pattern, 0), insert_endpoint(pattern, 2));
	}
	else
	{
		appendStringInfoString(sql, "ARRAY[");
		for (int i = start; i < start + count; i++)
		{
			int			binding = nodes ? pattern->nodes[i].binding : pattern->edges[i].binding;

			if (i != start)
				appendStringInfoString(sql, ", ");
			if (selected_pattern >= 0)
				appendStringInfo(sql, "s%d.id%d", selected_pattern, binding);
			else
				appendStringInfo(sql, "g%d.id", binding);
		}
		appendStringInfoChar(sql, ']');
	}
}

static void
emit_path_identity(StringInfo sql, const GqlExpr *expr, const char *path_row, bool fast_edge_insert,
				   int selected_pattern)
{
	appendStringInfoChar(sql, '(');
	emit_path_ids(sql, expr, path_row, true, fast_edge_insert, selected_pattern);
	appendStringInfoString(sql, " OPERATOR(pg_catalog.||) ");
	emit_path_ids(sql, expr, path_row, false, false, selected_pattern);
	appendStringInfoChar(sql, ')');
}

static void
emit_expression(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, GqlExpr *expr, bool path,
				const char *insert_nodes, int row_binding, bool defer_cast)
{
	char	   *column;
	const char *name;
	const char *path_row = path ? "p" : NULL;
	char		alias[16];
	const GqlPattern *owner = expr->repeat != NULL && !expr->iteration_path ?
		expr->repeat->pattern : expr->path;

	if (expr->witness_arg != 0)
	{
		appendStringInfo(sql, "$%d", expr->witness_arg);
		return;
	}
	if (path && query->joined_paths && owner != NULL &&
		(query->active_pattern < 0 || owner != &query->patterns[query->active_pattern]))
	{
		snprintf(alias, sizeof(alias), "s%d", (int) (owner - query->patterns));
		path_row = alias;
	}

	if (expr->kind == GQL_EXPR_ELEMENT)
	{
		Assert(row_binding < 0);
		if (insert_nodes != NULL && expr->binding != 1)
			appendStringInfo(sql, "(SELECT node%d FROM matched)", expr->binding);
		else
			emit_element_value(sql, query, plan, expr->binding, expr->element_node, path, false);
		return;
	}
	if (is_group_list(expr) || expr->horizontal)
	{
		List	   *members = compound_group_members(expr);
		List	   *broadcasts = compound_group_broadcasts(expr);
		bool		tuple = list_length(members) > 1;
		ListCell   *cell;

		Assert(path);
		/* Prepend one ID per singleton, leaving all group frames unchanged. */
		foreach(cell, broadcasts)
		{
			const GqlExpr *ref = lfirst(cell);
			char	   *id = entity_column(query, ref->binding, "id", path, -1);

			appendStringInfo(sql, "%s%s", cell == list_head(broadcasts) ? "ARRAY[" : ", ", id);
			pfree(id);
		}
		if (broadcasts != NIL)
			appendStringInfoString(sql, "] OPERATOR(pg_catalog.||) ");
		if (tuple || (expr->repeat != NULL && expr->repeat->parent != NULL))
			emit_nested_group_ids(sql, expr->repeat, NULL, expr->binding, expr->group_edge_term,
								  tuple ? members : NIL, path_row);
		else
			emit_group_ids(sql, query, expr->binding);
		return;
	}
	if (gql_is_path_group(expr))
	{
		Assert(path && expr->subpath != NULL);
		emit_nested_group_ids(sql, expr->repeat, expr->subpath, -1, -1, NIL, path_row);
		return;
	}
	if (expr->kind == GQL_EXPR_PATH_LENGTH)
	{
		emit_path_length(sql, expr, path_row);
		return;
	}
	if (expr->kind == GQL_EXPR_NODE_IDS || expr->kind == GQL_EXPR_EDGE_IDS || gql_is_path_members(expr))
	{
		emit_path_ids(sql, expr, path_row, expr->kind == GQL_EXPR_NODE_IDS ||
					  expr->kind == GQL_EXPR_PATH_NODES, insert_nodes != NULL, -1);
		return;
	}
	if (expr->kind == GQL_EXPR_PATH_IDENTITY || gql_is_path_projection(expr))
	{
		/* Compare or hydrate k+1 node IDs followed by k edge IDs. */
		emit_path_identity(sql, expr, path_row, insert_nodes != NULL, -1);
		return;
	}
	if (expr->kind == GQL_EXPR_LABELED)
		name = expr->label_node ? "labels" : "label";
	else
		name = expr->kind == GQL_EXPR_PROPERTY ? "properties" :
			expr->kind == GQL_EXPR_LABELS ? "labels" :
			expr->kind == GQL_EXPR_LABEL ? "label" : "id";
	if (insert_nodes != NULL && expr->binding != 1)
	{
		const char *endpoint = insert_endpoint(&query->patterns[0], expr->binding);

		column = expr_is_element_identity(expr) ? psprintf("(SELECT %s FROM matched)", endpoint) :
			psprintf("(SELECT n.%s FROM %s AS n WHERE n.id OPERATOR(gql.=) (SELECT %s FROM matched))",
					 name, insert_nodes, endpoint);
	}
	else
		column = entity_column(query, expr->binding, name, path, row_binding);

	if (expr->kind == GQL_EXPR_PROPERTY)
	{
		if (expr->argument == 0)
			expr->argument = bind_value(plan, TEXTOID, CStringGetTextDatum(expr->property), false);
		emit_property_expression(sql, column, expr->argument, defer_cast ? JSONBOID : expr->type);
	}
	else if (expr->kind == GQL_EXPR_ELEMENT_ID)
		emit_element_id(sql, column);
	else if (expr->kind == GQL_EXPR_LABELED)
	{
		if (expr->argument == 0)
			expr->argument = bind_label_filter(plan, expr->label_filter, expr->label_node);
		appendStringInfoString(sql, expr->label_negated ? "(NOT " : "(");
		emit_label_filter(sql, expr->label_filter, column, expr->argument, expr->label_node);
		appendStringInfoChar(sql, ')');
	}
	else
		appendStringInfoString(sql, column);
	pfree(column);
}

static Jsonb *
resolve_value(GqlValue *value, Jsonb *parameters)
{
	JsonbValue *found;

	if (value->parameter == NULL)
		return value->literal;
	found = getKeyJsonValueFromContainer(&parameters->root, value->parameter,
										strlen(value->parameter), NULL);
	if (found == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("missing GQL parameter \"%s\"", value->parameter)));
	return JsonbValueToJsonb(found);
}

static int64
resolve_page_count(GqlValue *value, Jsonb *parameters, const char *clause)
{
	bool		isnull;
	int64		count = DatumGetInt64(gql_cast_property(resolve_value(value, parameters), INT8OID, &isnull));

	if (isnull || count < 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL %s must be a nonnegative integer", clause)));
	return count;
}

static void
resolve_window(const GqlPageClause *page, GqlResultWindow *window, Jsonb *parameters)
{
	window->offset = page->offset == NULL ? 0 : resolve_page_count(page->offset, parameters, "OFFSET");
	window->limit = page->limit == NULL ? -1 : resolve_page_count(page->limit, parameters, "LIMIT");
}

static bool
equivalent_label_expr(const GqlLabelExpr *left, const GqlLabelExpr *right)
{
	if (left == NULL || right == NULL)
		return left == right;
	return left->kind == right->kind && left->index == right->index &&
		equivalent_label_expr(left->left, right->left) &&
		equivalent_label_expr(left->right, right->right);
}

static bool
equivalent_label_filter(const GqlLabelFilter *left, const GqlLabelFilter *right)
{
	ListCell   *a;
	ListCell   *b;

	if (list_length(left->names) != list_length(right->names))
		return false;
	forboth(a, left->names, b, right->names)
		if (!same_name(lfirst(a), lfirst(b)))
			return false;
	return equivalent_label_expr(left->expr, right->expr);
}

static bool
equivalent_result_expr(const GqlExpr *left, const GqlExpr *right);

static bool
equivalent_scalar_expr(const GqlScalarExpr *left, const GqlScalarExpr *right)
{
	if (left == NULL || right == NULL)
		return left == right;
	if (left->kind != right->kind || left->type != right->type || left->comparison != right->comparison)
		return false;
	if (left->kind == GQL_SCALAR_REFERENCE)
		return equivalent_result_expr(left->reference, right->reference);
	if (left->kind == GQL_SCALAR_LITERAL)
	{
		if (left->value.parameter != NULL || right->value.parameter != NULL)
			return same_name(left->value.parameter, right->value.parameter);
		if (left->value.literal == NULL || right->value.literal == NULL)
			return left->value.literal == right->value.literal;
		return compareJsonbContainers(&left->value.literal->root, &right->value.literal->root) == 0;
	}
	return equivalent_scalar_expr(left->left, right->left) &&
		equivalent_scalar_expr(left->right, right->right) &&
		equivalent_scalar_expr(left->otherwise, right->otherwise);
}

static bool
equivalent_result_expr(const GqlExpr *left, const GqlExpr *right)
{
	if (left->kind != right->kind || left->type != right->type)
		return false;
	if (left->kind == GQL_EXPR_AGGREGATE)
		return left->aggregate == right->aggregate && left->distinct == right->distinct &&
			(left->operand == NULL || right->operand == NULL ?
			 left->operand == right->operand : equivalent_result_expr(left->operand, right->operand));
	if (left->kind == GQL_EXPR_COMPOUND)
		return equivalent_scalar_expr(left->compound, right->compound);
	if (!same_name(left->variable, right->variable))
		return false;
	if (left->kind == GQL_EXPR_LABELED)
		return left->label_negated == right->label_negated &&
			equivalent_label_filter(left->label_filter, right->label_filter);
	return left->kind != GQL_EXPR_PROPERTY || same_name(left->property, right->property);
}

static int
find_result_column(const GqlQuery *query, const GqlExpr *expr, const char *clause)
{
	ListCell   *cell;
	int			alias = 0;
	int			equivalent = 0;

	foreach(cell, query->projections)
	{
		const GqlExpr *projection = lfirst(cell);
		int			column = foreach_current_index(cell) + 1;

		if (expr->kind == GQL_EXPR_VARIABLE && same_name(expr->variable, projection->alias))
		{
			if (alias != 0)
				ereport(ERROR,
						(errcode(ERRCODE_AMBIGUOUS_COLUMN),
						 errmsg("GQL %s key \"%s\" matches more than one RETURN alias", clause, expr->variable),
						 internalerrquery(query->source),
						 internalerrposition(expr->position)));
			alias = column;
		}
		if (equivalent == 0 && equivalent_result_expr(expr, projection))
			equivalent = column;
	}
	return alias != 0 ? alias : equivalent;
}

static int
append_result_input(const GqlQuery *query, GqlQueryPlan *plan, GqlExpr *expr)
{
	if (plan->result_inputs == query->projections)
		plan->result_inputs = list_copy(query->projections);
	plan->result_inputs = lappend(plan->result_inputs, expr);
	return list_length(plan->result_inputs);
}

static void
resolve_grouping(const GqlQuery *query, const GqlBindings *bindings, GqlQueryPlan *plan)
{
	ListCell   *cell;
	List	   *keys = NIL;
	bool		grouped_elements[GQL_MAX_BINDINGS] = {false};

	if (query->grouping != GQL_GROUP_EXPLICIT)
		return;
	foreach(cell, query->group_by)
	{
		GqlExpr    *key = lfirst(cell);
		int			column = find_result_column(query, key, "GROUP BY");
		GqlExpr    *source = column == 0 ? key : list_nth(query->projections, column - 1);

		if (source->kind == GQL_EXPR_VARIABLE)
		{
			int			binding = find_entity(bindings, source->variable);

			if (binding >= 0 && bindings->entities[binding].scope == GQL_BIND_SINGLETON)
			{
				grouped_elements[binding] = true;
				key->kind = GQL_EXPR_GRAPH_ID;
				key->variable = source->variable;
				column = find_result_column(query, key, "GROUP BY");
			}
		}
		if (column == 0)
		{
			append_result_input(query, plan, key);
			continue;
		}
		source = list_nth(query->projections, column - 1);
		if (gql_is_vertical_aggregate(source))
			ereport(ERROR,
					(errcode(ERRCODE_GROUPING_ERROR),
					 errmsg("GQL GROUP BY cannot use an aggregate result"),
					 internalerrquery(query->source),
					 internalerrposition(key->position)));
		keys = lappend(keys, source);
	}
	foreach(cell, query->projections)
	{
		const GqlExpr *projection = lfirst(cell);
		ListCell   *item;
		int			binding;

		if (gql_is_vertical_aggregate(projection))
			continue;
		binding = find_entity(bindings, projection->variable);
		/* Scalar values of the same element image do not split its identity group. */
		if (binding >= 0 && grouped_elements[binding])
			continue;
		foreach(item, keys)
			if (equivalent_result_expr(projection, lfirst(item)))
				break;
		if (item == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_GROUPING_ERROR),
					 errmsg("nonaggregate GQL RETURN expressions must be listed in GROUP BY"),
					 internalerrquery(query->source),
					 internalerrposition(projection->position)));
	}
	list_free(keys);
}

static void
resolve_result_order_columns(const GqlQuery *query)
{
	ListCell   *cell;

	foreach(cell, query->result_page.order_by)
	{
		GqlOrderKey *key = lfirst(cell);

		key->column = find_result_column(query, key->expr, "ORDER BY");
		if (key->column != 0)
			continue;
		if (query->distinct)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GQL ORDER BY keys must be projected with RETURN DISTINCT"),
					 internalerrquery(query->source),
					 internalerrposition(key->expr->position)));
		if (query->mutation != GQL_MUTATION_NONE)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GQL ORDER BY after a write requires projected keys"),
					 internalerrquery(query->source),
					 internalerrposition(key->expr->position)));
	}
}

static void
resolve_result_order(GqlQuery *query, const GqlBindings *bindings, GqlQueryPlan *plan)
{
	ListCell   *cell;

	resolve_result_order_columns(query);
	/* A vertical sort aggregate can establish implicit grouping for every sort key. */
	foreach(cell, query->result_page.order_by)
	{
		GqlOrderKey *key = lfirst(cell);

		if (key->column != 0)
			continue;
		resolve_aggregate_scope(query, bindings, key->expr);
		if (gql_is_vertical_aggregate(key->expr) && query->grouping == GQL_GROUP_NONE)
			query->grouping = GQL_GROUP_IMPLICIT;
	}
	foreach(cell, query->result_page.order_by)
	{
		GqlOrderKey *key = lfirst(cell);
		ListCell   *input;

		if (key->column != 0)
			continue;
		for_each_from(input, plan->result_inputs, list_length(query->projections))
			if (equivalent_result_expr(key->expr, lfirst(input)))
			{
				key->column = foreach_current_index(input) + 1;
				break;
			}
		if (key->column != 0)
			continue;
		if (query->grouping != GQL_GROUP_NONE && !gql_is_vertical_aggregate(key->expr))
			ereport(ERROR,
					(errcode(ERRCODE_GROUPING_ERROR),
					 errmsg("unprojected GQL ORDER BY expressions must be listed in GROUP BY"),
					 internalerrquery(query->source),
					 internalerrposition(key->expr->position)));
		key->column = append_result_input(query, plan, key->expr);
	}
}

static void
resolve_result_layout(GqlQuery *query, const GqlBindings *bindings, GqlQueryPlan *plan)
{
	ListCell   *cell;

	resolve_projection_aggregates(query, bindings);
	foreach(cell, query->group_by)
	{
		GqlExpr    *key = lfirst(cell);

		resolve_aggregate_scope(query, bindings, key);
		if (gql_is_vertical_aggregate(key))
			ereport(ERROR,
					(errcode(ERRCODE_GROUPING_ERROR),
					 errmsg("GQL GROUP BY cannot use a vertical aggregate"),
					 internalerrquery(query->source),
					 internalerrposition(key->position)));
	}
	resolve_grouping(query, bindings, plan);
	resolve_result_order(query, bindings, plan);
	plan->nresult_inputs = list_length(plan->result_inputs);
}

static Datum
integer_value(Numeric number, bool graphid)
{
	Datum		datum = graphid ?
		DirectFunctionCall1(numeric_int8, NumericGetDatum(number)) :
		DirectFunctionCall1(numeric_int4, NumericGetDatum(number));
	Datum		converted = graphid ? DirectFunctionCall1(int8_numeric, datum) :
		DirectFunctionCall1(int4_numeric, datum);

	if ((graphid && DatumGetInt64(datum) <= 0) ||
		!DatumGetBool(DirectFunctionCall2(numeric_eq, NumericGetDatum(number), converted)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("%s", graphid ?
						"GRAPH_ID comparison requires a positive 64-bit integer" :
						"PATH_LENGTH comparison requires a 32-bit integer")));
	return datum;
}

static Datum
id_array_value(Jsonb *value, Oid graphid)
{
	Datum		ids[GQL_QUERY_MAX_HOPS + 1];
	int			count = 0;
	JsonbIterator *iterator;
	JsonbValue	element;
	JsonbIteratorToken token;

	if (!JB_ROOT_IS_ARRAY(value) || JB_ROOT_IS_SCALAR(value))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL ID-list comparison requires a JSON array")));
	if (JB_ROOT_COUNT(value) > GQL_QUERY_MAX_HOPS + 1)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("GQL ID-list comparison array exceeds 65 elements")));
	iterator = JsonbIteratorInit(&value->root);
	while ((token = JsonbIteratorNext(&iterator, &element, true)) != WJB_DONE)
	{
		if (token != WJB_ELEM)
			continue;
		if (element.type != jbvNumeric)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL ID lists require non-null numeric graph IDs")));
		ids[count++] = integer_value(element.val.numeric, true);
	}
	return PointerGetDatum(construct_array(ids, count, graphid, sizeof(int64), true, TYPALIGN_DOUBLE));
}

static int
bind_comparison_value(GqlQueryPlan *plan, Oid type, Oid graphid, Jsonb *value)
{
	JsonbValue	scalar = {0};
	bool		is_scalar = value != NULL && JsonbExtractScalar(&value->root, &scalar);
	Datum		datum;

	if (value == NULL || (is_scalar && scalar.type == jbvNull))
		return bind_value(plan, type, (Datum) 0, true);
	if (type == JSONBOID)
		datum = JsonbPGetDatum(value);
	else if (type == TEXTOID && is_scalar && scalar.type == jbvString)
		datum = PointerGetDatum(cstring_to_text_with_len(scalar.val.string.val,
														scalar.val.string.len));
	else if ((type == graphid || type == INT4OID) && is_scalar && scalar.type == jbvNumeric)
		datum = integer_value(scalar.val.numeric, type == graphid);
	else if (type == get_array_type(graphid))
		datum = id_array_value(value, graphid);
	else
	{
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL comparison value has the wrong type")));
		pg_unreachable();
	}
	return bind_value(plan, type, datum, false);
}

static bool
term_local_binding(const GqlBindings *bindings, int binding, const GqlTermFilter *term)
{
	return binding >= 0 &&
		((term->hop != NULL && binding == term->hop->binding) ||
		 (term->iteration != NULL && bindings->entities[binding].owner == term->iteration));
}

static bool
term_ancestor_binding(const GqlBindings *bindings, int binding, const GqlTermFilter *term)
{
	if (binding >= 0 && term->iteration != NULL)
		for (const GqlRepeatedPath *at = term->iteration->parent; at != NULL; at = at->parent)
			if (bindings->entities[binding].owner == at)
				return true;
	return false;
}

static const GqlRepeatedPath *
term_iteration_path(const GqlTermFilter *term, const char *name, const GqlSubpath **subpath)
{
	for (const GqlRepeatedPath *at = term->iteration; at != NULL; at = at->parent)
		if (find_pattern_path(&at->body, 1, name, subpath) != NULL)
			return at;
	return NULL;
}

static bool
term_prefix_reference(const GqlQuery *query, const GqlExpr *expr, int binding,
					  const GqlTermFilter *term)
{
	const GqlSubpath *subpath = NULL;

	if (binding >= 0)
		return bms_is_member(binding, term->prefix);
	find_pattern_path(&query->patterns[query->active_pattern], 1, expr->variable, &subpath);
	return subpath != NULL && subpath->last_node <= term->first_node;
}

static Bitmapset *
add_repeat_prefix(const GqlRepeatedPath *repeat, Bitmapset *prefix)
{
	const GqlPattern *body = &repeat->body;

	for (int i = 0; i <= body->nedges; i++)
	{
		prefix = bms_add_member(prefix, body->nodes[i].binding);
		if (i < body->nedges)
		{
			if (body->repeats[i] != NULL)
				prefix = add_repeat_prefix(body->repeats[i], prefix);
			else
				prefix = bms_add_member(prefix, body->edges[i].binding);
		}
	}
	return prefix;
}

static void
resolve_filter_expression(GqlQuery *query, GqlBindings *bindings, GqlExpr *expr,
						  Oid graphid, int local_binding, const GqlTermFilter *term)
{
	int			index = find_entity(bindings, expr->variable);

	if (expr->kind == GQL_EXPR_VARIABLE && index >= 0 && local_binding != index &&
		group_parent_levels(bindings->entities[index].owner) != 0 &&
		!(term != NULL && (term_local_binding(bindings, index, term) ||
						   term_ancestor_binding(bindings, index, term))))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL predicates over nested group values are not implemented")));
	if (index >= 0 && bindings->entities[index].scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE &&
		index != local_binding && !(term != NULL && term->hop != NULL && index == term->hop->binding))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("a nested GQL edge group can be tested only in its own local hop predicate")));
	if (query->quantified && query->npatterns > 1 && query->active_pattern >= 0)
	{
		const GqlPattern *path = find_path(query, expr->variable, NULL);
		unsigned int owners = index >= 0 ? bindings->entities[index].patterns :
			(path == NULL ? 0 : 1U << (path - query->patterns));

		if (owners != 0 && !(owners & (1U << query->active_pattern)))
			query->path_dependencies[query->active_pattern] |= 1U << pg_rightmost_one_pos32(owners);
	}
	if (term != NULL)
	{
		if (term_local_binding(bindings, index, term) || term_ancestor_binding(bindings, index, term))
		{
			local_binding = index;
			if (term->iteration != NULL && !(term->hop != NULL && index == term->hop->binding))
			{
				List	  **used = term->deferred ? &term->iteration->deferred_filter_bindings :
					&term->iteration->filter_bindings;

				*used = list_append_unique_int(*used, index);
			}
		}
		else if ((expr->repeat = term_iteration_path(term, expr->variable, &expr->subpath)) != NULL)
		{
			expr->path = &expr->repeat->body;
			expr->iteration_path = true;
		}
		else
		{
			Assert(term->deferred || term_prefix_reference(query, expr, index, term));
			expr->outer_binding = true;
		}
	}
	else if (local_binding >= 0 && find_entity(bindings, expr->variable) != local_binding)
		local_binding = -1;
	if (query->insert != NULL &&
		find_pattern_path(query->insert->patterns, query->insert->npatterns, expr->variable, NULL) != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_COLUMN),
				 errmsg("GQL INSERT path variables are not in scope in MATCH WHERE")));
	if (expr->kind == GQL_EXPR_VARIABLE &&
		(expr->iteration_path || find_path(query, expr->variable, NULL) != NULL))
		expr->kind = GQL_EXPR_PATH_IDENTITY;
	resolve_expression(query, bindings, expr, graphid, local_binding, false);
	if (query->mutation == GQL_MUTATION_INSERT && query->insert == NULL &&
		query->patterns[0].nedges != 0 && (expr->binding != 0 && expr->binding != 2))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_COLUMN),
				 errmsg("GQL MATCH WHERE cannot reference INSERT variable \"%s\"", expr->variable),
				 internalerrquery(query->source),
				 internalerrposition(expr->position)));
	if (expr->kind == GQL_EXPR_LABELS)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("LABELS is only supported in RETURN; match node labels in the pattern")));
	if (expr->kind == GQL_EXPR_PROPERTY && expr->type != JSONBOID &&
		(query->npatterns != 1 || query->patterns[0].nedges != 0))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL property CAST in WHERE currently requires a single node pattern"),
				 errdetail("A cast error must not precede the visibility checks for the entire match.")));
}

static bool
mapped_predicate_operand(const GqlBindings *bindings, const GqlExpr *expr)
{
	int			binding;

	if (expr->kind == GQL_EXPR_COMPOUND)
		return true;
	if (!group_member_kind(expr->kind))
		return false;
	binding = find_entity(bindings, expr->variable);
	return binding >= 0 && bindings->entities[binding].scope != GQL_BIND_SINGLETON;
}

static bool
predicate_uses_group_values(const GqlPredicate *predicate, const GqlBindings *bindings)
{
	if (predicate == NULL)
		return false;
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;
		const GqlExpr *left = test->left;
		const GqlExpr *right = test->right_expr;

		return left->kind == GQL_EXPR_AGGREGATE || mapped_predicate_operand(bindings, left) ||
			(right != NULL && (right->kind == GQL_EXPR_AGGREGATE || mapped_predicate_operand(bindings, right)));
	}
	return predicate_uses_group_values(predicate->data.operands.left, bindings) ||
		predicate_uses_group_values(predicate->data.operands.right, bindings);
}

static void
plan_clause_where(GqlQuery *query, const GqlBindings *bindings)
{
	query->has_group_where = query->post_hop_filter != NULL || predicate_uses_group_values(query->where, bindings);
	if (query->has_group_where && query->requires_shortest_bfs)
	{
		Assert(query->npatterns == 1);
		query->patterns[0].regular_unbounded_walk = true;
		query->requires_shortest_bfs = false;
	}
}

static void
resolve_predicate_operand(GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
						  GqlExpr *expr, Oid graphid, int local_binding, const GqlTermFilter *term)
{
	bool		strict_result = query->has_strict_group_result;
	bool		hydrated_result = query->has_hydrated_projection;

	if (expr->kind == GQL_EXPR_AGGREGATE)
	{
		Assert(query->has_group_where && local_binding < 0 && term == NULL);
		resolve_aggregate_scope(query, bindings, expr);
		if (!expr->horizontal)
			ereport(ERROR,
					(errcode(ERRCODE_GROUPING_ERROR),
					 errmsg("GQL MATCH WHERE aggregates require a group binding"),
					 internalerrquery(query->source),
					 internalerrposition(expr->position)));
		resolve_result_expr(query, bindings, expr, graphid, false);
		bind_group_mapping(plan, expr->operand);
	}
	else if (local_binding < 0 && term == NULL && mapped_predicate_operand(bindings, expr))
	{
		Assert(query->has_group_where);
		resolve_result_expr(query, bindings, expr, graphid, false);
		Assert(expr->elementwise);
		bind_group_mapping(plan, expr);
	}
	else
	{
		resolve_filter_expression(query, bindings, expr, graphid, local_binding, term);
		return;
	}
	query->has_strict_group_result = strict_result;
	query->has_hydrated_projection = hydrated_result;
}

static void
resolve_inline_numeric_operand(GqlQuery *query, GqlQueryPlan *plan, GqlExpr *expr, Jsonb *parameters)
{
	GqlInlineOffset *offset = expr->inline_offset;

	if (!(expr->kind == GQL_EXPR_PROPERTY && expr->type == JSONBOID) &&
		!supported_numeric_type(expr->type))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("a Fabric-compatible inline numeric comparison requires numeric operands"),
				 internalerrquery(query->source),
				 internalerrposition(expr->position)));
	if (offset != NULL)
	{
		bool		isnull;
		Datum		number = gql_cast_property(resolve_value(&offset->value, parameters), NUMERICOID, &isnull);

		offset->argument = bind_value(plan, NUMERICOID, number, isnull);
	}
}

static void
resolve_test(GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
			 GqlTest *test, Oid graphid, Jsonb *parameters, int local_binding,
			 const GqlTermFilter *term)
{
	GqlExpr    *left = test->left;
	GqlExpr    *right = test->right_expr;
	bool		typed_property;
	bool		horizontal;
	Jsonb	   *value;

	resolve_predicate_operand(query, bindings, plan, left, graphid, local_binding, term);
	if (test->comparison == GQL_COMPARE_BOOLEAN)
	{
		if (left->elementwise)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("a GQL mapped label predicate yields a list, not a Boolean")));
		left->argument = bind_label_filter(plan, left->label_filter, left->label_node);
		return;
	}
	if (test->inline_numeric)
	{
		resolve_inline_numeric_operand(query, plan, left, parameters);
		if (right != NULL)
		{
			resolve_predicate_operand(query, bindings, plan, right, graphid, local_binding, term);
			resolve_inline_numeric_operand(query, plan, right, parameters);
		}
		else if (test->comparison != GQL_COMPARE_IS_NULL && test->comparison != GQL_COMPARE_IS_NOT_NULL)
		{
			bool		isnull;
			Datum		number = gql_cast_property(resolve_value(&test->right, parameters), NUMERICOID, &isnull);

			test->argument = bind_value(plan, NUMERICOID, number, isnull);
		}
		return;
	}
	typed_property = left->kind == GQL_EXPR_PROPERTY && !left->elementwise && left->type != JSONBOID;
	if (test->comparison == GQL_COMPARE_IS_NULL || test->comparison == GQL_COMPARE_IS_NOT_NULL)
		return;
	if (right != NULL)
		resolve_predicate_operand(query, bindings, plan, right, graphid, local_binding, term);
	if ((left->elementwise || (right != NULL && right->elementwise)) &&
		test->comparison != GQL_COMPARE_EQ && test->comparison != GQL_COMPARE_NE)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL mapped list comparisons support only equality and inequality")));
	horizontal = left->horizontal || (right != NULL && right->horizontal);
	if (test->comparison != GQL_COMPARE_EQ && test->comparison != GQL_COMPARE_NE &&
		left->kind != GQL_EXPR_PATH_LENGTH && !((typed_property || horizontal) && supported_numeric_type(left->type)) &&
		!(horizontal && left->type == TEXTOID))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("ordered GQL comparisons require PATH_LENGTH, a numeric property cast or a scalar numeric or text aggregate")));
	if (right != NULL)
	{
		if ((left->kind == GQL_EXPR_PATH_IDENTITY) != (right->kind == GQL_EXPR_PATH_IDENTITY))
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL path comparisons require two path variables"),
					 internalerrquery(query->source),
					 internalerrposition(right->position)));
		if (left->elementwise != right->elementwise)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL mapped list comparisons require two mapped lists or a JSON array parameter")));
		if (left->type != right->type)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL comparison expressions must have the same type"),
					 internalerrquery(query->source),
					 internalerrposition(right->position)));
		return;
	}
	if (left->kind == GQL_EXPR_PATH_IDENTITY)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("GQL path comparisons require two path variables"),
				 internalerrquery(query->source),
				 internalerrposition(left->position)));
	value = resolve_value(&test->right, parameters);
	if (left->elementwise)
	{
		JsonbValue	scalar;

		if (value != NULL && (!JB_ROOT_IS_ARRAY(value) || JB_ROOT_IS_SCALAR(value)) &&
			!(JsonbExtractScalar(&value->root, &scalar) && scalar.type == jbvNull))
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("GQL mapped list comparisons require a JSON array parameter")));
		test->argument = bind_comparison_value(plan, JSONBOID, graphid, value);
	}
	else if (typed_property || (horizontal && gql_property_sql_type(left->type) != NULL))
	{
		bool		isnull;
		Datum		datum = gql_cast_property(value, left->type, &isnull);

		test->argument = bind_value(plan, left->type, datum, isnull);
	}
	else
		test->argument = bind_comparison_value(plan, left->type, graphid, value);
}

static GqlPredicateScope
expression_scope(const GqlExpr *expr)
{
	if (expr->kind == GQL_EXPR_VARIABLE || expr->horizontal || expr->elementwise)
		return GQL_SCOPE_PATH;
	if (expr->binding == 0)
		return GQL_SCOPE_START;
	return expr->binding == 2 ? GQL_SCOPE_ENDPOINTS : GQL_SCOPE_PATH;
}

static void
resolve_predicate(GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
				  GqlPredicate *predicate, Oid graphid, Jsonb *parameters, int local_binding,
				  const GqlTermFilter *term)
{
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		GqlTest    *test = &predicate->data.test;

		resolve_test(query, bindings, plan, test, graphid, parameters, local_binding, term);
		predicate->scope = expression_scope(test->left);
		if (test->right_expr != NULL)
			predicate->scope = Max(predicate->scope, expression_scope(test->right_expr));
	}
	else
	{
		GqlPredicate *left = predicate->data.operands.left;
		GqlPredicate *right = predicate->data.operands.right;

		resolve_predicate(query, bindings, plan, left, graphid, parameters, local_binding, term);
		if (right != NULL)
			resolve_predicate(query, bindings, plan, right, graphid, parameters, local_binding, term);
		predicate->scope = right == NULL ? left->scope : Max(left->scope, right->scope);
	}
}

static bool
predicate_has_other_variable(const GqlPredicate *predicate, const GqlBindings *bindings, int local)
{
	if (predicate == NULL)
		return false;
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;

		return find_entity(bindings, test->left->variable) != local ||
			(test->right_expr != NULL && find_entity(bindings, test->right_expr->variable) != local);
	}
	return predicate_has_other_variable(predicate->data.operands.left, bindings, local) ||
		predicate_has_other_variable(predicate->data.operands.right, bindings, local);
}

static void
check_fabric_term_scope(const GqlPredicate *predicate, const GqlQuery *query,
						const GqlBindings *bindings, const GqlTermFilter *term)
{
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;
		const GqlExpr *operands[] = {test->left, test->right_expr};

		for (int i = 0; i < lengthof(operands) && operands[i] != NULL; i++)
		{
			const GqlExpr *expr = operands[i];
			int			binding = find_entity(bindings, expr->variable);

			if (term_local_binding(bindings, binding, term))
				continue;
			if (binding < 0 && find_declared_path(query, expr->variable, NULL) == NULL)
				ereport(ERROR,
						(errcode(ERRCODE_UNDEFINED_COLUMN),
						 errmsg("undefined GQL variable \"%s\"", expr->variable),
						 internalerrquery(query->source),
						 internalerrposition(expr->position)));
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GQL variable \"%s\" is outside the quantified predicate's Fabric-compatible scope",
							expr->variable),
					 internalerrquery(query->source),
					 internalerrposition(expr->position)));
		}
		return;
	}
	check_fabric_term_scope(predicate->data.operands.left, query, bindings, term);
	if (predicate->data.operands.right != NULL)
		check_fabric_term_scope(predicate->data.operands.right, query, bindings, term);
}

static bool
term_predicate_needs_candidate(const GqlPredicate *predicate, const GqlQuery *query,
							   const GqlBindings *bindings, const GqlTermFilter *term)
{
	if (predicate == NULL)
		return false;
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;
		const GqlExpr *operands[] = {test->left, test->right_expr};

		for (int i = 0; i < lengthof(operands); i++)
		{
			const GqlExpr *expr = operands[i];

			if (expr != NULL)
			{
				int			binding = find_entity(bindings, expr->variable);

				if (!term_local_binding(bindings, binding, term) &&
					(term->iteration == NULL ||
					 term_iteration_path(term, expr->variable, NULL) != term->iteration) &&
					!term_prefix_reference(query, expr, binding, term))
					return true;
			}
		}
		return false;
	}
	return term_predicate_needs_candidate(predicate->data.operands.left, query, bindings, term) ||
		term_predicate_needs_candidate(predicate->data.operands.right, query, bindings, term);
}

static GqlPredicate *
join_term_conjuncts(GqlPredicate *original, GqlPredicate *left, GqlPredicate *right)
{
	if (left == NULL || right == NULL)
		return left == NULL ? right : left;
	if (left == original->data.operands.left && right == original->data.operands.right)
		return original;
	return gql_combine_predicates(GQL_PREDICATE_AND, left, right);
}

static GqlPredicate *
split_term_predicate(GqlPredicate *predicate, const GqlQuery *query, const GqlBindings *bindings,
					 const GqlTermFilter *term, GqlPredicate **deferred)
{
	/* Only AND lets a false or unknown conjunct discard the prefix on its own. */
	if (predicate->kind == GQL_PREDICATE_AND)
	{
		GqlPredicate *late_left;
		GqlPredicate *late_right;
		GqlPredicate *left = split_term_predicate(predicate->data.operands.left, query, bindings,
												 term, &late_left);
		GqlPredicate *right = split_term_predicate(predicate->data.operands.right, query, bindings,
												  term, &late_right);

		*deferred = join_term_conjuncts(predicate, late_left, late_right);
		return join_term_conjuncts(predicate, left, right);
	}
	if (term_predicate_needs_candidate(predicate, query, bindings, term))
	{
		*deferred = predicate;
		return NULL;
	}
	*deferred = NULL;
	return predicate;
}

static void
resolve_inline_predicate(GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
						 GqlPredicate **slot, int binding, Oid graphid, Jsonb *parameters,
						 const GqlTermFilter *term)
{
	const GqlBinding *local = &bindings->entities[binding];

	if (*slot == NULL)
		return;
	if (query->fabric_compatibility && term != NULL && term->iteration == NULL && term->hop->quantified)
		check_fabric_term_scope(*slot, query, bindings, term);
	if (!query->quantified)
	{
		resolve_predicate(query, bindings, plan, *slot, graphid, parameters, -1, NULL);
		return;
	}
	if (!predicate_has_other_variable(*slot, bindings, binding))
	{
		resolve_predicate(query, bindings, plan, *slot, graphid, parameters, binding, NULL);
		return;
	}
	if (term != NULL && term->iteration != NULL)
	{
		term->iteration->filters = lappend(term->iteration->filters, gql_iteration_filter(*slot, -1));
		*slot = NULL;
		return;
	}
	if (local->scope == GQL_BIND_QUANTIFIED_EDGE)
	{
		Assert(term != NULL && term->hop->binding == binding);
		*slot = split_term_predicate(*slot, query, bindings, term, &term->hop->deferred_predicate);
		if (*slot != NULL)
			resolve_predicate(query, bindings, plan, *slot, graphid, parameters, -1, term);
		if (term->hop->deferred_predicate != NULL)
		{
			resolve_predicate(query, bindings, plan, term->hop->deferred_predicate, graphid, parameters,
							  binding, NULL);
			query->need_edge_ids |= !query->requires_shortest_bfs;
		}
		return;
	}
	resolve_predicate(query, bindings, plan, *slot, graphid, parameters, -1, NULL);
	if (query->requires_shortest_bfs && local->node && (*slot)->scope != GQL_SCOPE_PATH)
		return;					/* Both endpoint rows are available before BFS. */
	/* Other pattern bindings may not exist until a complete candidate is built. */
	query->deferred_pattern_filters = lappend(query->deferred_pattern_filters, *slot);
	*slot = NULL;
}

static void
resolve_repeat_predicates(GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
						  GqlRepeatedPath *repeat, Oid graphid, Jsonb *parameters,
						  const Bitmapset *prefix, int first_node)
{
	GqlPattern *body = &repeat->body;
	GqlTermFilter term = {.prefix = prefix, .iteration = repeat, .first_node = first_node};
	ListCell   *cell;

	for (int i = 0; i <= body->nedges; i++)
	{
		resolve_inline_predicate(query, bindings, plan, &body->nodes[i].predicate,
								 body->nodes[i].binding, graphid, parameters, &term);
		if (i < body->nedges && body->repeats[i] != NULL)
			resolve_repeat_predicates(query, bindings, plan, body->repeats[i], graphid, parameters, prefix, first_node);
		else if (i < body->nedges)
		{
			GqlEdgePattern *edge = &body->edges[i];

			if (edge->predicate != NULL && predicate_has_other_variable(edge->predicate, bindings, edge->binding))
			{
				repeat->filters = lappend(repeat->filters, gql_iteration_filter(edge->predicate, i));
				edge->predicate = NULL;
			}
			else
			{
				resolve_inline_predicate(query, bindings, plan, &edge->predicate,
										 edge->binding, graphid, parameters, &term);
			}
		}
	}
	foreach(cell, repeat->filters)
	{
		GqlIterationFilter *filter = lfirst(cell);
		GqlPredicate *deferred;
		GqlPredicate *early;

		term.hop = filter->edge_term >= 0 ? &body->edges[filter->edge_term] : NULL;
		if (query->fabric_compatibility)
			check_fabric_term_scope(filter->predicate, query, bindings, &term);
		early = split_term_predicate(filter->predicate, query, bindings, &term, &deferred);

		if (early != NULL)
		{
			term.deferred = false;
			resolve_predicate(query, bindings, plan, early, graphid, parameters, -1, &term);
			filter->predicate = early;
		}
		else
			repeat->filters = foreach_delete_current(repeat->filters, cell);
		if (deferred != NULL)
		{
			term.deferred = true;
			resolve_predicate(query, bindings, plan, deferred, graphid, parameters, -1, &term);
			repeat->deferred_filters = lappend(repeat->deferred_filters, gql_iteration_filter(deferred, filter->edge_term));
		}
	}
}

static int64
fixed_selector_limit(const GqlPattern *pattern)
{
	int64		limit = gql_selector_path_limit(pattern->selector, pattern->selector_count);

	if (limit == 0 || (pattern->selector == GQL_SELECT_COUNTED_GROUPS && pattern->selector_count == 0))
		return 0;
	/* All fixed candidates have one length, and a node-only pair has one match. */
	return pattern->nedges == 0 ? -1 : limit;
}

static bool
fixed_has_path_ranking(const GqlQuery *query)
{
	if (!query->quantified)
		for (int i = 0; i < query->npatterns; i++)
			if (fixed_selector_limit(&query->patterns[i]) >= 0)
				return true;
	return false;
}

static unsigned int
fixed_predicate_dependencies(const GqlPredicate *predicate, const GqlQuery *query,
							 const GqlBindings *bindings, int index)
{
	if (predicate == NULL)
		return 0;
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;
		const GqlExpr *operands[] = {test->left, test->right_expr};
		unsigned int dependencies = 0;

		for (int i = 0; i < lengthof(operands) && operands[i] != NULL; i++)
		{
			const GqlExpr *expr = operands[i];
			unsigned int patterns = expr->path != NULL ? 1U << (expr->path - query->patterns) :
				bindings->entities[expr->binding].patterns;

			/* Local bindings shadow the shared alias from the first textual path. */
			if (!(patterns & (1U << index)))
				dependencies |= 1U << pg_rightmost_one_pos32(patterns);
		}
		return dependencies;
	}
	return fixed_predicate_dependencies(predicate->data.operands.left, query, bindings, index) |
		fixed_predicate_dependencies(predicate->data.operands.right, query, bindings, index);
}

static void
separate_cross_pattern_filter(GqlQuery *query, const GqlBindings *bindings, int index,
							  GqlPredicate **filter)
{
	const GqlPattern *pattern = &query->patterns[index];
	unsigned int dependencies = fixed_predicate_dependencies(*filter, query, bindings, index);

	if (dependencies == 0)
		return;
	if (fixed_selector_limit(pattern) >= 0)
		query->path_dependencies[index] |= dependencies;
	else
	{
		query->deferred_pattern_filters = lappend(query->deferred_pattern_filters, *filter);
		*filter = NULL;
	}
}

static void
resolve_match_predicates(GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
						 Oid graphid, Jsonb *parameters, bool single_quantified)
{
	bool		separate = query->npatterns > 1 && fixed_has_path_ranking(query);

	for (int i = 0; i < query->npatterns; i++)
	{
		GqlPattern *pattern = &query->patterns[i];
		Bitmapset  *prefix = NULL;

		query->active_pattern = i;
		for (int j = 0; j <= pattern->nedges; j++)
		{
			/* The left boundary is bound before the next hop or iteration starts. */
			if (query->quantified)
				prefix = bms_add_member(prefix, pattern->nodes[j].binding);
			if (!single_quantified && j < pattern->nedges)
			{
				GqlRepeatedPath *repeat = pattern->repeats[j];

				if (repeat != NULL)
				{
					resolve_repeat_predicates(query, bindings, plan, repeat, graphid, parameters, prefix, j);
					prefix = add_repeat_prefix(repeat, prefix);
				}
				else
				{
					GqlEdgePattern *edge = &pattern->edges[j];
					GqlTermFilter term = {.prefix = prefix, .hop = edge, .first_node = j};

					resolve_inline_predicate(query, bindings, plan, &edge->predicate,
											 edge->binding, graphid, parameters, &term);
					if (query->quantified)
						prefix = bms_add_member(prefix, edge->binding);
					if (separate)
						separate_cross_pattern_filter(query, bindings, i, &edge->predicate);
				}
			}
			resolve_inline_predicate(query, bindings, plan, &pattern->nodes[j].predicate,
									 pattern->nodes[j].binding, graphid, parameters, NULL);
			if (separate)
				separate_cross_pattern_filter(query, bindings, i, &pattern->nodes[j].predicate);
		}
		bms_free(prefix);
		if (query->quantified && query->npatterns > 1)
		{
			query->path_filters[i] = query->deferred_pattern_filters;
			query->deferred_pattern_filters = NIL;
		}
	}
	query->active_pattern = query->npatterns == 1 ? 0 : -1;
}

static void
emit_predicate_operand(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, GqlExpr *expr,
					   bool path, int row_binding, int fixed_candidate, const GqlIteration *iteration)
{
	if (expr->horizontal || expr->elementwise)
	{
		Assert(path && query->joined_paths);
		appendStringInfoString(sql, "(SELECT ");
		emit_hydrated_group(sql, plan, expr, "group_input.ids", expr->group_levels, false);
		appendStringInfoString(sql, " FROM (SELECT ");
		emit_expression(sql, query, plan, expr, true, NULL, -1, false);
		appendStringInfoString(sql, " AS ids OFFSET 0) AS group_input)");
		return;
	}
	if (expr->iteration_path)
	{
		GqlIteration frame;
		char	   *ancestor = NULL;

		Assert(iteration != NULL && expr->subpath != NULL);
		if (expr->repeat != iteration->repeat)
		{
			ancestor = psprintf("ancestor%d.n", expr->repeat->slot);
			frame = (GqlIteration) {expr->repeat, iteration->row, ancestor, false};
			iteration = &frame;
		}
		if (expr->kind == GQL_EXPR_PATH_LENGTH)
		{
			appendStringInfoChar(sql, '(');
			emit_iteration_depth(sql, iteration, expr->subpath->last_node);
			appendStringInfoString(sql, " - ");
			emit_iteration_depth(sql, iteration, expr->subpath->first_node);
			appendStringInfoChar(sql, ')');
		}
		else if (expr->kind == GQL_EXPR_PATH_IDENTITY)
		{
			appendStringInfoChar(sql, '(');
			emit_iteration_slice(sql, expr->subpath, true, iteration);
			appendStringInfoString(sql, " OPERATOR(pg_catalog.||) ");
			emit_iteration_slice(sql, expr->subpath, false, iteration);
			appendStringInfoChar(sql, ')');
		}
		else
		{
			bool		nodes = expr->kind == GQL_EXPR_NODE_IDS;

			Assert(nodes || expr->kind == GQL_EXPR_EDGE_IDS);
			emit_iteration_slice(sql, expr->subpath, nodes, iteration);
		}
		if (ancestor != NULL)
			pfree(ancestor);
		return;
	}
	if (fixed_candidate >= 0 &&
		(expr->kind == GQL_EXPR_NODE_IDS || expr->kind == GQL_EXPR_EDGE_IDS ||
		 expr->kind == GQL_EXPR_PATH_IDENTITY))
	{
		int			index = expr->path - query->patterns;

		Assert(index >= 0 && index < query->npatterns);
		if (index != fixed_candidate)
		{
			/* A shared binding can refer to a different candidate before the join. */
			if (expr->kind == GQL_EXPR_PATH_IDENTITY)
				emit_path_identity(sql, expr, NULL, false, index);
			else
				emit_path_ids(sql, expr, NULL, expr->kind == GQL_EXPR_NODE_IDS, false, index);
			return;
		}
	}
	emit_expression(sql, query, plan, expr,
					path && (row_binding < 0 || expr->binding != row_binding),
					NULL, row_binding, false);
}

static const char *
comparison_operator(GqlComparison op)
{
	static const char *const operators[] = {
		[GQL_COMPARE_EQ] = "=",
		[GQL_COMPARE_NE] = "<>",
		[GQL_COMPARE_LT] = "<",
		[GQL_COMPARE_LE] = "<=",
		[GQL_COMPARE_GT] = ">",
		[GQL_COMPARE_GE] = ">="
	};

	Assert(op >= GQL_COMPARE_EQ && op <= GQL_COMPARE_GE);
	return operators[op];
}

static void
emit_test_operand(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, GqlExpr *expr,
				  bool path, int row_binding, int fixed_candidate, const GqlIteration *iteration,
				  bool numeric)
{
	bool		json_number = numeric && expr->type == JSONBOID;
	const GqlInlineOffset *offset = expr->inline_offset;

	if (offset != NULL)
		appendStringInfoChar(sql, '(');
	/* Ignore non-numeric candidate rows without attempting to cast them. */
	if (json_number)
		appendStringInfoString(sql, "(pg_catalog.jsonb_path_query_first(");
	emit_predicate_operand(sql, query, plan, expr, path, row_binding, fixed_candidate, iteration);
	if (json_number)
		appendStringInfoString(sql, ", 'strict $ ? (@.type() == \"number\")'::pg_catalog.jsonpath)::pg_catalog.numeric)");
	if (offset != NULL)
		appendStringInfo(sql, " OPERATOR(pg_catalog.%c) $%d)", offset->subtract ? '-' : '+', offset->argument);
}

static void
emit_test(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, GqlTest *test, Oid graphid,
		  bool path, int row_binding, bool term_scope, int fixed_candidate, const GqlIteration *iteration)
{
	bool		json_list = test->left->elementwise && test->right_expr == NULL && test->argument != 0;

	if (json_list)
		appendStringInfoString(sql, "pg_catalog.to_jsonb(");
	emit_test_operand(sql, query, plan, test->left, path || (term_scope && test->left->outer_binding),
					  row_binding, fixed_candidate, iteration, test->inline_numeric);
	if (json_list)
		appendStringInfoChar(sql, ')');
	if (test->comparison == GQL_COMPARE_BOOLEAN)
		return;
	if (test->comparison == GQL_COMPARE_IS_NULL)
		appendStringInfoString(sql, " IS NULL");
	else if (test->comparison == GQL_COMPARE_IS_NOT_NULL)
		appendStringInfoString(sql, " IS NOT NULL");
	else
	{
		appendStringInfo(sql, " OPERATOR(%s.%s) ",
						 test->left->type == graphid ? "gql" : "pg_catalog",
						 comparison_operator(test->comparison));
		if (test->right_expr != NULL)
			emit_test_operand(sql, query, plan, test->right_expr,
							  path || (term_scope && test->right_expr->outer_binding),
							  row_binding, fixed_candidate, iteration, test->inline_numeric);
		else
			appendStringInfo(sql, "$%d", test->argument);
	}
}

static void
emit_predicate_rows(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
					GqlPredicate *predicate, Oid graphid, bool path, int row_binding, bool term_scope,
					int fixed_candidate, const GqlIteration *iteration)
{
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		emit_test(sql, query, plan, &predicate->data.test, graphid, path, row_binding, term_scope,
				  fixed_candidate, iteration);
		return;
	}
	appendStringInfoChar(sql, '(');
	if (predicate->kind == GQL_PREDICATE_NOT)
		appendStringInfoString(sql, "NOT ");
	emit_predicate_rows(sql, query, plan, predicate->data.operands.left, graphid, path, row_binding, term_scope,
						fixed_candidate, iteration);
	if (predicate->kind != GQL_PREDICATE_NOT)
	{
		appendStringInfoString(sql, predicate->kind == GQL_PREDICATE_AND ? " AND " : " OR ");
		emit_predicate_rows(sql, query, plan, predicate->data.operands.right, graphid, path, row_binding, term_scope,
							fixed_candidate, iteration);
	}
	appendStringInfoChar(sql, ')');
}

static void
emit_predicate(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
			   GqlPredicate *predicate, Oid graphid, bool path, int row_binding)
{
	emit_predicate_rows(sql, query, plan, predicate, graphid, path, row_binding, false, -1, NULL);
}

static void
emit_every_hop_predicate(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
						 GqlPredicate *predicate, Oid graphid, int binding, const GqlSubpath *slice)
{
	appendStringInfoString(sql, "NOT EXISTS (SELECT 1 FROM pg_catalog.unnest(");
	if (slice != NULL)
		emit_path_slice(sql, slice, false, "p");
	else
		emit_group_ids(sql, query, binding);
	/* Every hop must be visible and satisfy the predicate; an empty term passes. */
	appendStringInfo(sql, ") AS hop(id) LEFT JOIN %s AS g%d ON g%d.id OPERATOR(gql.=) hop.id"
					 " WHERE g%d.id IS NULL OR (",
					 quote_qualified_identifier(plan->graph, "edges"), binding, binding, binding);
	emit_predicate(sql, query, plan, predicate, graphid, true, binding);
	appendStringInfoString(sql, ") IS NOT TRUE)");
}

static void
emit_deferred_pattern_filters(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid)
{
	const GqlPattern *pattern = &query->patterns[query->active_pattern];
	List	   *filters = query->npatterns > 1 ? query->path_filters[query->active_pattern] :
		query->deferred_pattern_filters;
	ListCell   *cell;

	foreach(cell, filters)
	{
		appendStringInfoString(sql, " AND ");
		emit_predicate(sql, query, plan, lfirst(cell), graphid, true, -1);
	}
	for (int i = 0; i < pattern->nedges; i++)
	{
		const GqlEdgePattern *edge = &pattern->edges[i];
		const GqlSubpath term = {.first_node = i, .last_node = i + 1};

		if (edge->deferred_predicate == NULL)
			continue;
		appendStringInfoString(sql, " AND ");
		emit_every_hop_predicate(sql, query, plan, edge->deferred_predicate, graphid, edge->binding,
								 gql_segmented_path(query) ? &term : NULL);
	}
}

static void
emit_predicate_conjuncts(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
						GqlPredicate *predicate, Oid graphid, GqlPredicateScope scope, bool path)
{
	if (predicate->kind == GQL_PREDICATE_AND)
	{
		emit_predicate_conjuncts(sql, query, plan, predicate->data.operands.left, graphid, scope, path);
		emit_predicate_conjuncts(sql, query, plan, predicate->data.operands.right, graphid, scope, path);
	}
	else if (predicate->scope == scope)
	{
		appendStringInfoString(sql, " AND ");
		emit_predicate(sql, query, plan, predicate, graphid, path, -1);
	}
}

static bool
has_node_filter(const GqlNodePattern *node)
{
	return has_label_filter(&node->labels) || node->predicate != NULL;
}

static bool
has_edge_filter(const GqlEdgePattern *edge)
{
	return has_label_filter(&edge->labels) || edge->predicate != NULL;
}

static void
emit_node_filter(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
				 const GqlNodePattern *node, int row_binding, int labels, int fixed_candidate)
{
	bool		has_labels = has_label_filter(&node->labels);

	Assert(has_node_filter(node));
	appendStringInfoChar(sql, '(');
	if (has_labels)
	{
		char	   *column = psprintf("g%d.labels", row_binding);

		emit_label_filter(sql, &node->labels, column, labels, true);
		pfree(column);
	}
	if (node->predicate != NULL)
	{
		if (has_labels)
			appendStringInfoString(sql, " AND ");
		emit_predicate_rows(sql, query, plan, node->predicate, graphid, false,
							query->quantified && !query->requires_shortest_bfs ? row_binding : -1,
							false, fixed_candidate, NULL);
	}
	appendStringInfoChar(sql, ')');
}

static void
emit_edge_filter(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
				 const GqlEdgePattern *edge, const char *conjunction, int fixed_candidate)
{
	if (has_label_filter(&edge->labels))
	{
		char	   *column = psprintf("g%d.label", edge->binding);

		appendStringInfoString(sql, conjunction);
		emit_label_filter(sql, &edge->labels, column,
						  bind_label_filter(plan, &edge->labels, false), false);
		pfree(column);
		conjunction = " AND ";
	}
	if (edge->predicate != NULL)
	{
		appendStringInfoString(sql, conjunction);
		emit_predicate_rows(sql, query, plan, edge->predicate, graphid, false, -1, edge->quantified,
							fixed_candidate, NULL);
	}
}

static void
emit_expand_branch(StringInfo sql, const char *graph, const char *edges,
				   GqlEdgeDirection direction, bool chunk_expand, bool exclude_loops,
				   bool properties, bool endpoints, const char *frontier)
{
	const char *from = edge_endpoint(direction, true);
	const char *to = edge_endpoint(direction, false);

	Assert(direction != GQL_EDGE_EITHER);
	appendStringInfo(sql, "SELECT e.id, e.%s AS next_id, e.label%s%s FROM %s AS e"
					 " WHERE e.%s OPERATOR(gql.=) p.%s",
					 to, properties ? ", e.properties" : "",
					 endpoints ? ", e.source, e.target" : "", edges, from, frontier);
	if (exclude_loops)
		appendStringInfoString(sql, " AND e.source OPERATOR(gql.<>) e.target");
	if (chunk_expand)
	{
		const char *incoming = direction == GQL_EDGE_INCOMING ? "true" : "false";

		/* Allow a semijoin within the neighborhood instead of a subplan per edge. */
		appendStringInfo(sql,
						 " AND EXISTS (SELECT FROM (SELECT u.edge_id, u.neighbor_id FROM %s AS b"
						 " CROSS JOIN LATERAL gql._unpack_adjacency(b.payload) AS u"
						 " WHERE b.node_id OPERATOR(gql.=) p.end_id AND b.incoming = %s"
						 " UNION ALL SELECT d.edge_id, d.neighbor_id FROM %s AS d"
						 " WHERE d.node_id OPERATOR(gql.=) p.end_id AND d.incoming = %s AND d.present) AS c"
						 " WHERE c.edge_id OPERATOR(gql.=) e.id AND c.neighbor_id OPERATOR(gql.=) e.%s)",
						 quote_qualified_identifier(graph, "_adj_base"), incoming,
						 quote_qualified_identifier(graph, "_adj_delta"), incoming, to);
	}
}

static void
emit_expand(StringInfo sql, const char *graph, const GqlEdgePattern *edge, bool chunk_expand,
			const char *frontier, bool properties)
{
	const char *edges = quote_qualified_identifier(graph, "edges");
	const char *to = "next_id";
	GqlEdgeDirection direction = edge->direction;

	appendStringInfoString(sql, " FROM paths AS p");
	if (direction == GQL_EDGE_EITHER || chunk_expand)
	{
		appendStringInfoString(sql, " JOIN LATERAL (");
		if (direction == GQL_EDGE_EITHER)
		{
			emit_expand_branch(sql, graph, edges, GQL_EDGE_OUTGOING, chunk_expand, false, properties, false, frontier);
			appendStringInfoString(sql, " UNION ALL ");
			emit_expand_branch(sql, graph, edges, GQL_EDGE_INCOMING, chunk_expand, true, properties, false, frontier);
		}
		else
			emit_expand_branch(sql, graph, edges, direction, true, false, properties, false, frontier);
		appendStringInfoString(sql, ") AS g1 ON true");
	}
	else
	{
		appendStringInfo(sql, " JOIN %s AS g1 ON g1.%s OPERATOR(gql.=) p.%s",
						 edges, edge_endpoint(direction, true), frontier);
		to = edge_endpoint(direction, false);
	}
	appendStringInfo(sql, " JOIN %s AS g2 ON g2.id OPERATOR(gql.=) g1.%s",
					 quote_qualified_identifier(graph, "nodes"), to);
}

static int
graph_id_equality_arg(const GqlTest *test)
{
	return test->right_expr == NULL && test->comparison == GQL_COMPARE_EQ &&
		test->left->kind == GQL_EXPR_GRAPH_ID ? test->argument : 0;
}

static void
find_shortest_endpoints(const GqlPredicate *predicate, int *start, int *end)
{
	if (predicate == NULL)
		return;
	if (predicate->kind == GQL_PREDICATE_AND)
	{
		find_shortest_endpoints(predicate->data.operands.left, start, end);
		find_shortest_endpoints(predicate->data.operands.right, start, end);
	}
	else if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;
		int			argument = graph_id_equality_arg(test);

		if (argument != 0)
		{
			if (test->left->binding == 0)
				*start = argument;
			else if (test->left->binding == 2)
				*end = argument;
		}
	}
}

static void
shortest_endpoints(const GqlQuery *query, int *start, int *end)
{
	const GqlNodePattern *nodes = query->patterns[0].nodes;

	*start = *end = 0;
	find_shortest_endpoints(query->where, start, end);
	find_shortest_endpoints(nodes[0].predicate, start, end);
	find_shortest_endpoints(nodes[1].predicate, start, end);
	if (nodes[1].binding == 0)
		*end = *start;
}

static bool
fixed_shortest_endpoints(const GqlQuery *query, const GqlQueryPlan *plan, int *start, int *end)
{
	const GqlNodePattern *nodes = query->patterns[0].nodes;

	if (nodes[1].binding != 0 && nodes[1].binding != 2)
		return false;
	shortest_endpoints(query, start, end);
	return *start != 0 && *end != 0 &&
		plan->nulls[*start - 1] != 'n' && plan->nulls[*end - 1] != 'n';
}

static bool
graph_has_active_rls(const char *graph)
{
	Oid			namespace_oid = get_namespace_oid(graph, false);

	return check_enable_rls(get_relname_relid("nodes", namespace_oid), InvalidOid, true) == RLS_ENABLED ||
		check_enable_rls(get_relname_relid("edges", namespace_oid), InvalidOid, true) == RLS_ENABLED;
}

static Oid
autoplan_edges(const char *graph)
{
	Oid			namespace_oid = get_namespace_oid(graph, false);
	Oid			nodes = get_relname_relid("nodes", namespace_oid);
	Oid			edges = get_relname_relid("edges", namespace_oid);

	if (object_aclcheck(RelationRelationId, nodes, GetUserId(), ACL_SELECT) != ACLCHECK_OK ||
		object_aclcheck(RelationRelationId, edges, GetUserId(), ACL_SELECT) != ACLCHECK_OK)
		return InvalidOid;
	return edges;
}

static double
autoplan_relation_rows(Oid relation)
{
	HeapTuple	tuple = SearchSysCache1(RELOID, ObjectIdGetDatum(relation));
	double		rows;

	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "could not find GQL relation %u", relation);
	rows = ((Form_pg_class) GETSTRUCT(tuple))->reltuples;
	ReleaseSysCache(tuple);
	return rows;
}

static double
estimate_root_work(Oid edges, const char *endpoint, int64 id, double rows, double *peak)
{
	HeapTuple	tuple = SearchSysCache3(STATRELATTINH, ObjectIdGetDatum(edges),
										Int16GetDatum(get_attnum(edges, endpoint)), BoolGetDatum(false));
	double		estimate = 1;

	if (peak != NULL)
		*peak = 0;
	if (HeapTupleIsValid(tuple))
	{
		Form_pg_statistic stats = (Form_pg_statistic) GETSTRUCT(tuple);
		double		distinct = stats->stadistinct < 0 ? -stats->stadistinct * rows : stats->stadistinct;
		double		residual = 1 - stats->stanullfrac;
		AttStatsSlot slot;
		bool		matched = false;

		if (get_attstatsslot(&slot, tuple, STATISTIC_KIND_MCV, InvalidOid,
							ATTSTATSSLOT_VALUES | ATTSTATSSLOT_NUMBERS))
		{
			Assert(slot.nvalues == slot.nnumbers);
			if (peak != NULL)
				for (int i = 0; i < slot.nnumbers; i++)
					*peak = Max(*peak, rows * slot.numbers[i]);
			for (int i = 0; i < slot.nvalues; i++)
			{
				if (DatumGetInt64(slot.values[i]) == id)
				{
					estimate = rows * slot.numbers[i];
					matched = true;
					break;
				}
				residual -= slot.numbers[i];
			}
			distinct -= slot.nvalues;
			free_attstatsslot(&slot);
		}
		if (!matched && distinct > 0)
			estimate = rows * residual / distinct;
		ReleaseSysCache(tuple);
	}
	/* A low work estimate does not certify that the frontier is empty. */
	return Max(1, estimate);
}

static bool
autoplan_reverse_cycle(const GqlQuery *query, const GqlQueryPlan *plan, const char *graph)
{
	const GqlPattern *pattern = &query->patterns[0];
	const GqlEdgePattern *first = &pattern->edges[0];
	const GqlEdgePattern *last = &pattern->edges[1];
	const GqlTest *anchor;
	int			arg;
	int64		root;
	Oid			edges;
	double		rows;
	double		forward;
	double		reverse;
	double		reverse_peak;

	/* Only two terms, with a unique split and no exposed ordered path history. */
	if (query->mutation != GQL_MUTATION_NONE || query->fabric_compatibility ||
		pattern->nedges != 2 || pattern->path_mode != GQL_PATH_TRAIL ||
		pattern->selector != GQL_SELECT_ALL_PATHS || pattern->name != NULL ||
		pattern->local_modes != NIL || pattern->subpaths != NIL || pattern->repeat_scopes != NIL ||
		query->deferred_pattern_filters != NIL ||
		!first->quantified || first->min_hops != 1 || first->max_hops != 2 || last->quantified ||
		first->name != NULL || last->name != NULL ||
		first->direction == GQL_EDGE_EITHER || first->direction != last->direction ||
		first->labels.expr != NULL || last->labels.expr != NULL ||
		first->labels.names == NIL || last->labels.names == NIL ||
		same_name(linitial(first->labels.names), linitial(last->labels.names)) ||
		first->predicate != NULL || last->predicate != NULL ||
		first->deferred_predicate != NULL || last->deferred_predicate != NULL ||
		pattern->nodes[0].binding != pattern->nodes[2].binding ||
		pattern->nodes[0].predicate != NULL || pattern->nodes[1].predicate != NULL ||
		pattern->nodes[2].predicate != NULL ||
		query->where == NULL || query->where->kind != GQL_PREDICATE_TEST)
		return false;

	anchor = &query->where->data.test;
	arg = graph_id_equality_arg(anchor);
	if (arg == 0 || anchor->left->binding != pattern->nodes[0].binding || plan->nulls[arg - 1] == 'n')
		return false;
	edges = autoplan_edges(graph);
	if (!OidIsValid(edges) || graph_has_active_rls(graph))
		return false;
	rows = autoplan_relation_rows(edges);
	if (rows < GQL_AUTOPLAN_MIN_EDGES)
		return false;

	root = DatumGetInt64(plan->values[arg - 1]);
	forward = estimate_root_work(edges, edge_endpoint(first->direction, true), root, rows, NULL);
	if (forward < GQL_CYCLE_MIN_FORWARD_DEGREE)
		return false;
	reverse = estimate_root_work(edges, edge_endpoint(last->direction, false), root, rows, &reverse_peak);
	/* A small root alone is not enough if the reverse side has hubs. */
	return forward >= 3 * reverse && reverse_peak > 0 && reverse_peak <= GQL_CYCLE_MAX_REVERSE_DEGREE;
}

static bool
autoplan_share_layer(const GqlQuery *query, const GqlQueryPlan *plan, const char *graph, int start_arg)
{
	const GqlEdgePattern *edge = &query->patterns[0].edges[0];
	Oid			edges;
	const char *relation;
	const char *from;
	const char *to;
	char	   *sql;
	Oid			types[] = {plan->types[start_arg - 1], TEXTOID};
	Datum		values[] = {plan->values[start_arg - 1], (Datum) 0};
	char		nulls[] = {' ', 'n'};
	bool		isnull;
	bool		share;

	if (edge->labels.expr != NULL || edge->predicate != NULL ||
		query->patterns[0].nodes[1].predicate != NULL)
		return false;
	edges = autoplan_edges(graph);
	if (!OidIsValid(edges) || autoplan_relation_rows(edges) < GQL_AUTOPLAN_MIN_EDGES)
		return false;

	relation = quote_qualified_identifier(graph, "edges");
	from = edge_endpoint(edge->direction, true);
	to = edge_endpoint(edge->direction, false);
	/* Apply label filters after sampling so a rare label cannot make the probe scan a hub. */
	sql = psprintf("SELECT count(*) >= 32 AND count(*) >= 2 * count(DISTINCT h.next_id)"
				   " FROM (SELECT e.%s AS next_id, e.label FROM %s AS e"
				   " WHERE e.%s OPERATOR(gql.=) $1 LIMIT 8) AS f"
				   " CROSS JOIN LATERAL (SELECT e.%s AS next_id, e.label FROM %s AS e"
				   " WHERE e.%s OPERATOR(gql.=) f.next_id LIMIT 8) AS h"
				   " WHERE $2 IS NULL OR (f.label OPERATOR(pg_catalog.=) $2"
				   " AND h.label OPERATOR(pg_catalog.=) $2)", to, relation, from, to, relation, from);
	if (edge->labels.names != NIL)
	{
		values[1] = CStringGetTextDatum(linitial(edge->labels.names));
		nulls[1] = ' ';
	}
	if (SPI_execute_with_args(sql, lengthof(types), types, values, nulls, true, 1) != SPI_OK_SELECT ||
		SPI_processed != 1)
		elog(ERROR, "could not sample GQL shortest layer convergence");
	share = DatumGetBool(SPI_getbinval(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1, &isnull));
	Assert(!isnull);
	SPI_freetuptable(SPI_tuptable);
	return share;
}
static void
emit_bfs_either_branch(StringInfo sql, const char *edges, const char *nodes,
					   GqlEdgeDirection direction, bool properties)
{
	const char *from = edge_endpoint(direction, true);
	const char *to = edge_endpoint(direction, false);

	appendStringInfo(sql, "SELECT e.%s AS from_id, n.id AS next_id, e.id, e.label%s"
					 " FROM %s AS e JOIN %s AS n ON n.id OPERATOR(gql.=) e.%s"
					 " WHERE e.%s OPERATOR(gql.=) ANY($1)",
					 from, properties ? ", e.properties" : "", edges, nodes, to, from);
	if (direction == GQL_EDGE_INCOMING)
		appendStringInfoString(sql, " AND e.source OPERATOR(gql.<>) e.target");
}

static void
emit_bfs_expand(StringInfo sql, const char *graph, const GqlEdgePattern *edge,
				const char *edge_filter, const char *endpoint_columns, bool with_id, bool branch_by_edge)
{
	const char *id = with_id ? "g1.id" : "NULL::gql.graphid";
	bool		either = edge->direction == GQL_EDGE_EITHER;
	bool		rls_either = either && !branch_by_edge && graph_has_active_rls(graph);
	bool		properties = edge->predicate != NULL || edge->deferred_predicate != NULL;
	const char *from = edge_endpoint(edge->direction, true);

	if (rls_either)
	{
		const char *edges = quote_qualified_identifier(graph, "edges");
		const char *nodes = quote_qualified_identifier(graph, "nodes");

		/* Join visible nodes inside each arm so RLS estimates cannot cause a rescan of the union. */
		appendStringInfo(sql, "SELECT g1.from_id, g1.next_id, %s FROM (", id);
		emit_bfs_either_branch(sql, edges, nodes, GQL_EDGE_OUTGOING, properties);
		appendStringInfoString(sql, " UNION ALL ");
		emit_bfs_either_branch(sql, edges, nodes, GQL_EDGE_INCOMING, properties);
		appendStringInfoString(sql, ") AS g1");
	}
	else if (either)
	{
		appendStringInfoString(sql, branch_by_edge ? "WITH paths AS (SELECT *" :
							   "WITH paths AS (SELECT pg_catalog.unnest($1) AS frontier_id");
		if (endpoint_columns != NULL)
			appendStringInfo(sql, ", %s", endpoint_columns);
		if (branch_by_edge)
			appendStringInfoString(sql, " FROM ROWS FROM (pg_catalog.unnest($1), pg_catalog.unnest($2))"
								   " AS f(frontier_id, first_edge)");
		appendStringInfo(sql, ") SELECT p.frontier_id, g2.id, %s%s", id,
						 branch_by_edge ? ", p.first_edge" : "");
		emit_expand(sql, graph, edge, false, "frontier_id", properties);
	}
	else
	{
		const char *to = edge_endpoint(edge->direction, false);

		/* IDs in a BFS frontier are unique, so membership replaces the unnest join. */
		appendStringInfo(sql, "SELECT g1.%s, g2.id, %s FROM %s AS g1"
						 " JOIN %s AS g2 ON g2.id OPERATOR(gql.=) g1.%s",
						 from, id, quote_qualified_identifier(graph, "edges"),
						 quote_qualified_identifier(graph, "nodes"), to);
	}
	if (endpoint_columns != NULL && (!either || rls_either))
		appendStringInfo(sql, " CROSS JOIN (SELECT %s) AS p", endpoint_columns);
	if (either)
		appendStringInfoString(sql, " WHERE true");
	else
		appendStringInfo(sql, " WHERE g1.%s OPERATOR(gql.=) ANY($1)", from);
	if (edge_filter != NULL)
		appendStringInfoString(sql, edge_filter);
}

static bool
collect_bfs_length_cuts(const GqlPredicate *predicate, const GqlQueryPlan *plan,
						List **cuts, List **history_depths, bool *history_columns)
{
	const GqlTest *test;
	const GqlExpr *operands[2];
	int			bound;

	if (predicate == NULL)
		return true;
	if (predicate->kind != GQL_PREDICATE_TEST)
		return collect_bfs_length_cuts(predicate->data.operands.left, plan, cuts, history_depths, history_columns) &&
			collect_bfs_length_cuts(predicate->data.operands.right, plan, cuts, history_depths, history_columns);
	test = &predicate->data.test;
	operands[0] = test->left;
	operands[1] = test->right_expr;
	for (int i = 0; i < lengthof(operands) && operands[i] != NULL; i++)
	{
		const GqlExpr *expr = operands[i];

		if (expr->kind == GQL_EXPR_NODE_IDS || expr->kind == GQL_EXPR_EDGE_IDS ||
			expr->kind == GQL_EXPR_PATH_IDENTITY)
			*history_columns = true;
		else if ((expr->path != NULL && expr->kind != GQL_EXPR_PATH_LENGTH) ||
				 expr->kind == GQL_EXPR_VARIABLE)
			return false;
	}
	if (test->right_expr != NULL || test->argument == 0 || plan->nulls[test->argument - 1] == 'n')
		return true;

	if (test->left->kind == GQL_EXPR_NODE_IDS || test->left->kind == GQL_EXPR_EDGE_IDS)
	{
		ArrayType  *ids = DatumGetArrayTypeP(plan->values[test->argument - 1]);

		bound = ArrayGetNItems(ARR_NDIM(ids), ARR_DIMS(ids)) -
			(test->left->kind == GQL_EXPR_NODE_IDS ? 1 : 0);
		if (bound >= 0)
		{
			*history_depths = list_append_unique_int(*history_depths, bound);
			*cuts = list_append_unique_int(*cuts, bound);
			*cuts = list_append_unique_int(*cuts, bound + 1);
		}
		return true;
	}
	if (test->left->kind != GQL_EXPR_PATH_LENGTH)
		return true;

	/* Partition depths where any primitive length test can change truth value. */
	bound = DatumGetInt32(plan->values[test->argument - 1]);
	if (bound > 0 && test->comparison != GQL_COMPARE_LE && test->comparison != GQL_COMPARE_GT)
		*cuts = list_append_unique_int(*cuts, bound);
	if (bound >= 0 && bound < PG_INT32_MAX &&
		test->comparison != GQL_COMPARE_LT && test->comparison != GQL_COMPARE_GE)
		*cuts = list_append_unique_int(*cuts, bound + 1);
	return true;
}

static char *
emit_bfs_history(GqlQuery *query, GqlQueryPlan *plan, const char *graph, Oid graphid,
				 const char *endpoint_columns, const char *edge_filter, int start_id, int length_arg)
{
	const GqlEdgePattern *edge = &query->patterns[0].edges[0];
	StringInfoData sql;

	initStringInfo(&sql);
	appendStringInfo(&sql,
					 "WITH RECURSIVE paths AS (SELECT 0 AS depth, $%d AS frontier_id,"
					 " ARRAY[$%d] AS node_ids, ARRAY[]::gql.graphid[] AS edge_ids, %s"
					 " UNION ALL SELECT p.depth + 1, g2.id, pg_catalog.array_append(p.node_ids, g2.id),"
					 " pg_catalog.array_append(p.edge_ids, g1.id), %s",
					 start_id, start_id, endpoint_columns, endpoint_columns);
	emit_expand(&sql, graph, edge, false, "frontier_id", edge->predicate != NULL);
	appendStringInfo(&sql, " WHERE p.depth < $%d", length_arg);
	if (edge_filter != NULL)
		appendStringInfoString(&sql, edge_filter);
	appendStringInfo(&sql, ") SELECT p.node_ids, p.edge_ids, CASE"
					 " WHEN p.depth = $%d AND p.frontier_id OPERATOR(gql.=) p.end_id THEN (true",
					 length_arg);
	emit_deferred_pattern_filters(&sql, query, plan, graphid);
	appendStringInfoString(&sql, ") ELSE false END FROM paths AS p");
	return sql.data;
}

static bool
plan_shortest_bfs(GqlQuery *query, GqlQueryPlan *plan, const char *graph, Oid graphid,
				  const char *edge_filter, bool uses_endpoints, int expand_nargs,
				  GqlShortestBfsSelection selection)
{
	const GqlPattern *pattern = &query->patterns[0];
	const GqlNodePattern *start = &pattern->nodes[0];
	const GqlNodePattern *end = &pattern->nodes[1];
	const GqlEdgePattern *edge = &pattern->edges[0];
	GqlShortestPlan *shortest;
	StringInfoData sql;
	char	   *nodes;
	List	   *length_starts = NIL;
	List	   *history_depths = NIL;
	ListCell   *cell;
	const char *endpoint_columns = NULL;
	const char *end_alias;
	bool		fixed;
	bool		same_id;
	bool		two_nodes;
	bool		zero_hop;
	bool		bidirectional;
	bool		either = edge->direction == GQL_EDGE_EITHER;
	bool		history_columns = false;
	int			start_arg;
	int			end_arg;
	int			start_id;
	int			end_id;
	int			count_arg;
	int			depth_arg;
	int			start_properties;
	int			end_properties;
	int			start_labels;
	int			end_labels;
	int			node_ids;
	int			edge_ids;
	Oid			edges;
	double		rows = -1;

	if (query->deferred_pattern_filters != NIL || edge->deferred_predicate != NULL)
	{
		Assert(query->requires_shortest_bfs);
		/* Zero hops vacuously satisfy even a false hop predicate. */
		length_starts = list_make2_int(0, 1);
		foreach(cell, query->deferred_pattern_filters)
			if (!collect_bfs_length_cuts(lfirst(cell), plan, &length_starts, &history_depths, &history_columns))
				return false;
		if (!collect_bfs_length_cuts(edge->deferred_predicate, plan, &length_starts,
									 &history_depths, &history_columns))
			return false;
		list_sort(length_starts, list_int_cmp);
	}
	fixed = fixed_shortest_endpoints(query, plan, &start_arg, &end_arg);
	if (!fixed && !query->requires_shortest_bfs)
		return false;
	if (!fixed)
		shortest_endpoints(query, &start_arg, &end_arg);
	same_id = start->binding == end->binding ||
		(fixed && DatumGetInt64(plan->values[start_arg - 1]) == DatumGetInt64(plan->values[end_arg - 1]));
	zero_hop = same_id && edge->min_hops == 0;
	if (!same_id && edge->max_hops == 0)
		return false;
	/* Unbounded either-direction searches can share the frontier plan for a single minimum. */
	bidirectional = fixed && !same_id && edge->min_hops <= 1 &&
		edge->predicate == NULL && length_starts == NIL &&
		(query->requires_shortest_bfs ? either && selection == GQL_BFS_ONE :
		 !either && selection != GQL_BFS_GROUPS);
	edges = !query->requires_shortest_bfs || bidirectional ? autoplan_edges(graph) : InvalidOid;
	if (!query->requires_shortest_bfs && !OidIsValid(edges))
		return false;
	if (bidirectional && OidIsValid(edges) && !graph_has_active_rls(graph))
		rows = autoplan_relation_rows(edges);

	shortest = palloc0(sizeof(GqlShortestPlan));
	plan->shortest = shortest;
	shortest->graphid = graphid;
	shortest->array_type = get_array_type(graphid);
	shortest->length_starts = length_starts;
	shortest->history_depths = history_depths;
	shortest->branch_by_edge = same_id && !zero_hop &&
		edge->direction == GQL_EDGE_EITHER && gql_path_requires_distinct_edges(query, pattern);
	shortest->layered_walk = selection == GQL_BFS_GROUPS ||
		(selection == GQL_BFS_COUNTED &&
		 (query->requires_shortest_bfs || gql_bounded_unrestricted_walk(query, pattern)));
	nodes = quote_qualified_identifier(graph, "nodes");
	/* Unbounded pair discovery may push any predicate constant for the pair. */
	two_nodes = query->requires_shortest_bfs ? start->binding != end->binding : !same_id;
	end_alias = two_nodes ? "g2" : "g0";

	initStringInfo(&sql);
	appendStringInfo(&sql, "SELECT g0.id, %s.id, %s, %s",
					 end_alias,
					 query->need_start_properties ? "g0.properties" : "NULL::pg_catalog.jsonb",
					 query->need_end_properties ? psprintf("%s.properties", end_alias) :
					 "NULL::pg_catalog.jsonb");
	if (query->need_start_labels)
		appendStringInfoString(&sql, ", g0.labels");
	if (query->need_end_labels)
		appendStringInfo(&sql, ", %s.labels", end_alias);
	appendStringInfo(&sql, " FROM %s AS g0", nodes);
	if (two_nodes)
		appendStringInfo(&sql, " CROSS JOIN %s AS g2", nodes);
	appendStringInfoString(&sql, " WHERE true");
	if (start_arg != 0)
		appendStringInfo(&sql, " AND g0.id OPERATOR(gql.=) $%d", start_arg);
	if (end_arg != 0 && two_nodes)
		appendStringInfo(&sql, " AND g2.id OPERATOR(gql.=) $%d", end_arg);
	if (has_node_filter(start))
	{
		appendStringInfoString(&sql, " AND ");
		emit_node_filter(&sql, query, plan, graphid, start, 0,
						 bind_label_filter(plan, &start->labels, true), -1);
	}
	if (has_node_filter(end))
	{
		appendStringInfoString(&sql, " AND ");
		emit_node_filter(&sql, query, plan, graphid, end, two_nodes ? 2 : 0,
						 bind_label_filter(plan, &end->labels, true), -1);
	}
	if (query->where != NULL)
	{
		emit_predicate_conjuncts(&sql, query, plan, query->where, graphid, GQL_SCOPE_START, false);
		if (query->requires_shortest_bfs)
			emit_predicate_conjuncts(&sql, query, plan, query->where, graphid, GQL_SCOPE_ENDPOINTS, false);
	}
	shortest->endpoints_sql = sql.data;
	shortest->endpoint_nargs = plan->nargs;

	shortest->result_base = plan->nargs;
	start_id = bind_value(plan, graphid, (Datum) 0, true);
	end_id = bind_value(plan, graphid, (Datum) 0, true);
	count_arg = bind_value(plan, INT4OID, (Datum) 0, true);
	depth_arg = bind_value(plan, INT4OID, (Datum) 0, true);
	start_properties = bind_value(plan, JSONBOID, (Datum) 0, true);
	end_properties = bind_value(plan, JSONBOID, (Datum) 0, true);
	start_labels = bind_value(plan, TEXTARRAYOID, (Datum) 0, true);
	end_labels = bind_value(plan, TEXTARRAYOID, (Datum) 0, true);
	node_ids = bind_value(plan, shortest->array_type, (Datum) 0, true);
	edge_ids = bind_value(plan, shortest->array_type, (Datum) 0, true);
	if (uses_endpoints || length_starts != NIL)
		endpoint_columns = psprintf("$%d AS start_id, $%d AS start_properties, $%d AS start_labels,"
									" $%d AS end_id, $%d AS end_properties, $%d AS end_labels",
									start_id, start_properties, start_labels,
									end_id, end_properties, end_labels);
	shortest->expand_nargs = uses_endpoints ? end_labels : expand_nargs;
	if (length_starts != NIL)
	{
		StringInfoData qualify;
		const char *length_columns;
		const char *local_edge_filter = edge_filter;

		if (query->deferred_pattern_filters != NIL)
		{
			initStringInfo(&qualify);
			appendStringInfoString(&qualify, "SELECT true");
			foreach(cell, query->deferred_pattern_filters)
			{
				appendStringInfoString(&qualify, " AND ");
				emit_predicate(&qualify, query, plan, lfirst(cell), graphid, true, -1);
			}
		}
		if (edge->deferred_predicate != NULL)
		{
			initStringInfo(&sql);
			if (edge_filter != NULL)
				appendStringInfoString(&sql, edge_filter);
			appendStringInfoString(&sql, " AND ");
			emit_predicate(&sql, query, plan, edge->deferred_predicate, graphid, true, edge->binding);
			edge_filter = sql.data;
		}
		shortest->length_arg = bind_value(plan, INT4OID, (Datum) 0, true);
		length_columns = psprintf("%s, $%d AS depth", endpoint_columns, shortest->length_arg);
		if (history_depths != NIL)
		{
			shortest->history_sql = emit_bfs_history(query, plan, graph, graphid, endpoint_columns,
													local_edge_filter, start_id, shortest->length_arg);
			shortest->history_nargs = plan->nargs;
		}
		if (history_columns)
			/* Only equality distinguishes histories here; neither array can equal a parameter. */
			length_columns = psprintf("%s, pg_catalog.array_fill($%d, ARRAY[%d]) AS node_ids,"
									  " pg_catalog.array_fill($%d, ARRAY[%d]) AS edge_ids",
									  length_columns, start_id, GQL_QUERY_MAX_HOPS + 3,
									  start_id, GQL_QUERY_MAX_HOPS + 2);
		if (query->deferred_pattern_filters != NIL)
		{
			appendStringInfo(&qualify, " FROM (SELECT %s) AS p", length_columns);
			shortest->length_sql = qualify.data;
		}
		if (edge->deferred_predicate != NULL)
		{
			endpoint_columns = length_columns;
			shortest->expand_nargs = shortest->length_arg;
		}
		else if (!uses_endpoints)
			endpoint_columns = NULL;
	}

	initStringInfo(&sql);
	emit_bfs_expand(&sql, graph, edge, edge_filter, endpoint_columns,
					query->need_edge_ids || shortest->branch_by_edge,
					shortest->branch_by_edge);
	shortest->expand_sql = sql.data;

	if (edge->max_hops == GQL_UNBOUNDED && shortest->layered_walk)
	{
		GqlEdgePattern reverse = *edge;

		reverse.direction = reverse_edge_direction(edge->direction);
		initStringInfo(&sql);
		emit_bfs_expand(&sql, graph, &reverse, edge_filter, endpoint_columns, false, false);
		shortest->reach_sql = sql.data;
	}
	if (rows >= GQL_AUTOPLAN_MIN_EDGES)
	{
		int64		start_key = DatumGetInt64(plan->values[start_arg - 1]);
		int64		end_key = DatumGetInt64(plan->values[end_arg - 1]);

		if (either)
		{
			shortest->reverse_sql = shortest->expand_sql;
			shortest->start_work = estimate_root_work(edges, "source", start_key, rows, NULL) +
				estimate_root_work(edges, "target", start_key, rows, NULL);
			shortest->end_work = estimate_root_work(edges, "source", end_key, rows, NULL) +
				estimate_root_work(edges, "target", end_key, rows, NULL);
		}
		else
		{
			GqlEdgePattern reverse = *edge;

			reverse.direction = reverse_edge_direction(edge->direction);
			initStringInfo(&sql);
			emit_bfs_expand(&sql, graph, &reverse, edge_filter, NULL, query->need_edge_ids, false);
			shortest->reverse_sql = sql.data;
			shortest->start_work = estimate_root_work(edges, edge_endpoint(edge->direction, true), start_key, rows, NULL);
			shortest->end_work = estimate_root_work(edges, edge_endpoint(reverse.direction, true), end_key, rows, NULL);
		}
	}

	initStringInfo(&sql);
	appendStringInfoString(&sql, "SELECT ");
	emit_result_inputs(&sql, query, plan, NULL, -1);
	appendStringInfo(&sql, " FROM (SELECT $%d AS start_id, $%d AS end_id, $%d AS depth,"
					 " $%d AS start_properties, $%d AS end_properties",
					 start_id, end_id, depth_arg, start_properties, end_properties);
	if (query->need_start_labels)
		appendStringInfo(&sql, ", $%d AS start_labels", start_labels);
	if (query->need_end_labels)
		appendStringInfo(&sql, ", $%d AS end_labels", end_labels);
	if (query->need_node_ids)
		appendStringInfo(&sql, ", $%d[(i-1)*($%d+1)+1:i*($%d+1)] AS node_ids",
						 node_ids, depth_arg, depth_arg);
	if (query->need_edge_ids)
	{
		if (zero_hop && !shortest->layered_walk && length_starts == NIL)
			appendStringInfoString(&sql, ", ARRAY[]::gql.graphid[] AS edge_ids");
		else if (edge->min_hops == 0 && (shortest->layered_walk || !fixed || length_starts != NIL))
			appendStringInfo(&sql, ", CASE WHEN $%d = 0 THEN ARRAY[]::gql.graphid[]"
							 " ELSE $%d[(i-1)*$%d+1:i*$%d] END AS edge_ids",
							 depth_arg, edge_ids, depth_arg, depth_arg);
		else
			appendStringInfo(&sql, ", $%d[(i-1)*$%d+1:i*$%d] AS edge_ids",
							 edge_ids, depth_arg, depth_arg);
	}
	appendStringInfo(&sql, " FROM pg_catalog.generate_series(1, $%d) AS r(i)) AS p",
					 count_arg);
	if (query->where != NULL)
	{
		appendStringInfoString(&sql, " WHERE ");
		emit_predicate(&sql, query, plan, query->where, graphid, true, -1);
	}
	plan->sql = sql.data;
	return true;
}

static void
emit_layer_hops(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const char *graph,
				Oid graphid, const char *edge_filter, int end_labels)
{
	const GqlPattern *pattern = &query->patterns[0];
	const GqlEdgePattern *edge = &pattern->edges[0];
	const GqlNodePattern *end = &pattern->nodes[1];

	appendStringInfo(sql, "(WITH layer AS MATERIALIZED (SELECT * FROM paths WHERE depth < %d",
					 edge->max_hops);
	if (pattern->path_mode == GQL_PATH_SIMPLE)
		appendStringInfoString(sql, " AND (depth = 0 OR end_id OPERATOR(gql.<>) start_id)");
	/* Keep the authority joins attached to the distinct frontier, not to each prefix. */
	appendStringInfoString(sql, "), frontier AS (SELECT DISTINCT end_id FROM layer),"
						   " hops AS MATERIALIZED (SELECT f.end_id AS from_id, g1.id AS edge_id,"
						   " g2.id AS next_id");
	if (query->need_end_properties)
		appendStringInfoString(sql, ", g2.properties");
	if (query->need_end_labels)
		appendStringInfoString(sql, ", g2.labels");
	if (has_node_filter(end))
	{
		appendStringInfoString(sql, ", ");
		emit_node_filter(sql, query, plan, graphid, end, 2, end_labels, -1);
		appendStringInfoString(sql, " AS end_matches");
	}
	appendStringInfo(sql, " FROM frontier AS f JOIN %s AS g1 ON g1.%s OPERATOR(gql.=) f.end_id"
					 " JOIN %s AS g2 ON g2.id OPERATOR(gql.=) g1.%s WHERE true",
					 quote_qualified_identifier(graph, "edges"), edge_endpoint(edge->direction, true),
					 quote_qualified_identifier(graph, "nodes"), edge_endpoint(edge->direction, false));
	if (edge_filter != NULL)
		appendStringInfoString(sql, edge_filter);
	appendStringInfoString(sql, ") ");
}

static void
emit_paths(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const char *graph,
		   Oid graphid, bool chunk_expand, const char *edge_filter, bool layer_expand)
{
	const GqlPattern *pattern = &query->patterns[0];
	const GqlEdgePattern *edge = &pattern->edges[0];
	const GqlNodePattern *start = &pattern->nodes[0];
	const GqlNodePattern *end = &pattern->nodes[1];
	bool		simple = pattern->path_mode == GQL_PATH_SIMPLE;
	bool		node_ids = query->need_node_ids || simple || pattern->path_mode == GQL_PATH_ACYCLIC;
	bool		distinct_edges = gql_path_requires_distinct_edges(query, pattern);
	bool		edge_ids = query->need_edge_ids || distinct_edges;
	bool		end_filter = has_node_filter(end);
	int			end_labels = bind_label_filter(plan, &end->labels, true);
	const char *next_id = layer_expand ? "h.next_id" : "g2.id";
	const char *edge_id = layer_expand ? "h.edge_id" : "g1.id";

	appendStringInfo(sql,
					 "WITH RECURSIVE paths (start_id, end_id, depth, start_properties, end_properties%s%s%s%s%s) AS ("
					 "SELECT g0.id, g0.id, 0, %s, %s",
					 node_ids ? ", node_ids" : "", edge_ids ? ", edge_ids" : "",
					 end_filter ? ", end_matches" : "",
					 query->need_start_labels ? ", start_labels" : "",
					 query->need_end_labels ? ", end_labels" : "",
					 query->need_start_properties ? "g0.properties" : "NULL::pg_catalog.jsonb",
					 query->need_end_properties ? "g0.properties" : "NULL::pg_catalog.jsonb");
	if (node_ids)
		appendStringInfoString(sql, ", ARRAY[g0.id]");
	if (edge_ids)
		appendStringInfoString(sql, ", ARRAY[]::gql.graphid[]");
	if (end_filter)
	{
		appendStringInfoString(sql, ", ");
		emit_node_filter(sql, query, plan, graphid, end, 0, end_labels, -1);
	}
	if (query->need_start_labels)
		appendStringInfoString(sql, ", g0.labels");
	if (query->need_end_labels)
		appendStringInfoString(sql, ", g0.labels");
	appendStringInfo(sql, " FROM %s AS g0 WHERE true", quote_qualified_identifier(graph, "nodes"));
	if (has_node_filter(start))
	{
		appendStringInfoString(sql, " AND ");
		emit_node_filter(sql, query, plan, graphid, start, 0,
						 bind_label_filter(plan, &start->labels, true), -1);
	}
	if (query->where != NULL)
		emit_predicate_conjuncts(sql, query, plan, query->where, graphid, GQL_SCOPE_START, false);
	appendStringInfoString(sql, " UNION ALL ");
	if (layer_expand)
		emit_layer_hops(sql, query, plan, graph, graphid, edge_filter, end_labels);
	appendStringInfo(sql,
					 "SELECT p.start_id, %s, p.depth + 1, p.start_properties, %s",
					 next_id, !query->need_end_properties ? "NULL::pg_catalog.jsonb" :
					 layer_expand ? "h.properties" : "g2.properties");
	if (node_ids)
		appendStringInfo(sql, ", pg_catalog.array_append(p.node_ids, %s)", next_id);
	if (edge_ids)
		appendStringInfo(sql, ", pg_catalog.array_append(p.edge_ids, %s)", edge_id);
	if (end_filter)
	{
		appendStringInfoString(sql, ", ");
		if (layer_expand)
			appendStringInfoString(sql, "h.end_matches");
		else
			emit_node_filter(sql, query, plan, graphid, end, 2, end_labels, -1);
	}
	if (query->need_start_labels)
		appendStringInfoString(sql, ", p.start_labels");
	if (query->need_end_labels)
		appendStringInfoString(sql, layer_expand ? ", h.labels" : ", g2.labels");
	if (layer_expand)
		appendStringInfoString(sql, " FROM layer AS p JOIN hops AS h ON h.from_id OPERATOR(gql.=) p.end_id WHERE true");
	else
	{
		emit_expand(sql, graph, edge, chunk_expand, "end_id", edge->predicate != NULL);
		appendStringInfoString(sql, " WHERE true");
		if (edge->max_hops != GQL_UNBOUNDED)
			appendStringInfo(sql, " AND p.depth < %d", edge->max_hops);
		if (edge_filter != NULL)
			appendStringInfoString(sql, edge_filter);
	}
	if (distinct_edges)
		appendStringInfo(sql, " AND NOT (%s OPERATOR(gql.=) ANY(p.edge_ids))", edge_id);
	if (pattern->path_mode == GQL_PATH_ACYCLIC)
		appendStringInfo(sql, " AND NOT (%s OPERATOR(gql.=) ANY(p.node_ids))", next_id);
	if (simple)
	{
		if (!layer_expand)
			appendStringInfoString(sql, " AND (p.depth = 0 OR p.end_id OPERATOR(gql.<>) p.start_id)");
		appendStringInfo(sql, " AND (%s OPERATOR(gql.=) p.start_id"
						 " OR NOT (%s OPERATOR(gql.=) ANY(p.node_ids)))", next_id, next_id);
	}
	appendStringInfoString(sql, layer_expand ? ")) " : ") ");
}

static void
emit_path_qualification(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid)
{
	const GqlPattern *pattern = &query->patterns[0];

	appendStringInfo(sql, "(p.depth >= %d", pattern->edges[0].min_hops);
	if (has_node_filter(&pattern->nodes[1]))
		appendStringInfoString(sql, " AND p.end_matches");
	if (pattern->nodes[1].binding == 0)
		appendStringInfoString(sql, " AND p.start_id OPERATOR(gql.=) p.end_id");
	emit_deferred_pattern_filters(sql, query, plan, graphid);
	if (query->patterns[0].selector != GQL_SELECT_ALL_PATHS)
	{
		/* A required predicate constant for a pair cannot change its selected paths. */
		if (query->where != NULL)
			emit_predicate_conjuncts(sql, query, plan, query->where, graphid, GQL_SCOPE_ENDPOINTS, true);
		appendStringInfoString(sql, "), (true");
		if (query->where != NULL)
			emit_predicate_conjuncts(sql, query, plan, query->where, graphid, GQL_SCOPE_PATH, true);
	}
	else if (query->where != NULL)
	{
		appendStringInfoString(sql, " AND ");
		emit_predicate(sql, query, plan, query->where, graphid, true, -1);
	}
	appendStringInfoChar(sql, ')');
}

static void
record_write_witness(const GqlQuery *query, GqlQueryPlan *plan, GqlExpr *source)
{
	plan->write_witness_inputs = lappend(plan->write_witness_inputs, source);
	if (query->insert == NULL)
		source->argument = list_length(plan->write_witness_inputs);
}

static bool
resolve_write_expr(GqlScalarExpr *expr, GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
				   Jsonb *parameters, Oid graphid, int nmatched)
{
	if (expr->kind == GQL_SCALAR_LITERAL)
		expr->argument = bind_comparison_value(plan, JSONBOID, graphid, resolve_value(&expr->value, parameters));
	else if (expr->kind == GQL_SCALAR_REFERENCE)
	{
		GqlExpr    *source = expr->reference;
		int			match = find_entity(bindings, source->variable);
		bool		property = source->kind == GQL_EXPR_PROPERTY;
		bool		labels = source->kind == GQL_EXPR_LABEL || source->kind == GQL_EXPR_LABELS ||
			source->kind == GQL_EXPR_LABELED;
		bool		match_path;

		if (source->kind == GQL_EXPR_AGGREGATE)
		{
			resolve_aggregate_scope(query, bindings, source);
			if (!source->horizontal)
				ereport(ERROR,
						(errcode(ERRCODE_GROUPING_ERROR),
						 errmsg("GQL write aggregates require a MATCH group variable"),
						 internalerrquery(query->source),
						 internalerrposition(source->position)));
			resolve_result_expr(query, bindings, source, graphid, false);
			bind_group_mapping(plan, source->operand);
			query->need_edge_ids |= !gql_segmented_path(query);
			record_write_witness(query, plan, source);
			return true;
		}
		/* Scalar resolution diagnoses a path used where an element is required. */
		match_path = !property && match < 0 &&
			find_pattern_path(query->patterns, query->npatterns, source->variable, NULL) != NULL;
		if (gql_is_path_metadata(source))
		{
			if (!match_path)
				ereport(ERROR,
						(errcode(match < 0 ? ERRCODE_UNDEFINED_COLUMN : ERRCODE_DATATYPE_MISMATCH),
						 errmsg("GQL write path metadata requires a named MATCH path: \"%s\"", source->variable),
						 internalerrquery(query->source),
						 internalerrposition(source->position)));
			resolve_expression(query, bindings, source, graphid, -1, false);
			if (query->insert != NULL || query->quantified)
				record_write_witness(query, plan, source);
			return false;
		}
		if (!match_path &&
			(match < 0 || match >= nmatched ||
			 (property && bindings->entities[match].scope != GQL_BIND_SINGLETON)))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_COLUMN),
					 errmsg("GQL %s property reference requires a MATCH node or edge: \"%s\"",
							query->mutation == GQL_MUTATION_INSERT ? "INSERT" : "SET",
							source->variable),
					 internalerrquery(query->source),
					 internalerrposition(source->position)));
		resolve_expression(query, bindings, source, graphid,
						   match >= 0 && bindings->entities[match].scope == GQL_BIND_SINGLETON ? match : -1,
						   false);
		Assert(match >= 0 && match < nmatched);
		if (property)
			source->argument = bind_value(plan, TEXTOID, CStringGetTextDatum(source->property), false);
		else if (source->kind == GQL_EXPR_LABELED)
			source->argument = bind_label_filter(plan, source->label_filter, source->label_node);
		if (query->mutation == GQL_MUTATION_INSERT)
		{
			bindings->entities[match].properties |= property;
			bindings->entities[match].labels |= labels;
		}
	}
	else
	{
		bool		group = resolve_write_expr(expr->left, query, bindings, plan, parameters, graphid, nmatched);

		if (expr->right != NULL)
			group |= resolve_write_expr(expr->right, query, bindings, plan, parameters, graphid, nmatched);
		if (expr->otherwise != NULL)
			group |= resolve_write_expr(expr->otherwise, query, bindings, plan, parameters, graphid, nmatched);
		return group;
	}
	return false;
}

static int
write_group_position(const GqlScalarExpr *expr, const GqlBindings *bindings, int nmatched)
{
	int			position;

	if (expr->kind == GQL_SCALAR_REFERENCE)
	{
		const GqlExpr *ref = expr->reference;
		int			index = find_entity(bindings, ref->variable);

		return group_member_kind(ref->kind) && index >= 0 && index < nmatched &&
			bindings->entities[index].scope != GQL_BIND_SINGLETON ? ref->position : 0;
	}
	if (expr->left != NULL && (position = write_group_position(expr->left, bindings, nmatched)) != 0)
		return position;
	if (expr->right != NULL && (position = write_group_position(expr->right, bindings, nmatched)) != 0)
		return position;
	return expr->otherwise == NULL ? 0 : write_group_position(expr->otherwise, bindings, nmatched);
}

static bool
resolve_properties(List *updates, GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
				   Jsonb *parameters, Oid graphid, int nmatched)
{
	ListCell   *cell;
	bool		group = false;

	foreach(cell, updates)
	{
		GqlUpdate  *update = lfirst(cell);
		ListCell   *previous;
		int			position;

		foreach(previous, updates)
		{
			GqlUpdate  *other = lfirst(previous);

			if (previous == cell)
				break;
			if (strcmp(update->target->property, other->target->property) == 0)
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_COLUMN),
						 errmsg("GQL property \"%s\" is updated more than once", update->target->property)));
		}
		update->target->argument = bind_value(plan, TEXTOID,
											 CStringGetTextDatum(update->target->property), false);
		if (update->value == NULL)
			continue;
		position = write_group_position(update->value, bindings, nmatched);
		if (position == 0)
			group |= resolve_write_expr(update->value, query, bindings, plan, parameters, graphid, nmatched);
		else
		{
			GqlExpr    *mapping = update->group_value = palloc0(sizeof(GqlExpr));
			int			binding;

			Assert(query->insert != NULL || query->batch_quantified_mutation);
			mapping->kind = GQL_EXPR_COMPOUND;
			mapping->compound = update->value;
			mapping->position = position;
			binding = require_compound_group(query, bindings, mapping);
			resolve_compound_members(query, bindings, mapping->compound, graphid);
			bind_compound_mapping(plan, mapping->compound);
			set_group_source(mapping, bindings, binding);
			mapping->elementwise = true;
			query->need_edge_ids |= !gql_segmented_path(query);
			record_write_witness(query, plan, mapping);
			group = true;
		}
	}
	return group;
}

static bool
write_expr_has_other_binding(const GqlScalarExpr *expr, const GqlBindings *bindings, int target)
{
	if (expr == NULL)
		return false;
	if (expr->kind == GQL_SCALAR_REFERENCE)
		return find_entity(bindings, expr->reference->variable) != target;
	return write_expr_has_other_binding(expr->left, bindings, target) ||
		write_expr_has_other_binding(expr->right, bindings, target) ||
		write_expr_has_other_binding(expr->otherwise, bindings, target);
}

static bool
update_needs_rhs_witness(const GqlUpdate *update, const GqlBindings *bindings, int target)
{
	ListCell   *cell;

	if (write_expr_has_other_binding(update->value, bindings, target))
		return true;
	foreach(cell, update->replacement)
	{
		const GqlUpdate *item = lfirst(cell);

		if (write_expr_has_other_binding(item->value, bindings, target))
			return true;
	}
	return false;
}

static bool
mutation_has_unique_match(const GqlQuery *query, int target)
{
	const GqlPattern *pattern = &query->patterns[0];

	return !query->quantified && query->npatterns == 1 &&
		(pattern->nedges == 0 || (pattern->nedges == 1 &&
								 pattern->edges[0].binding == target &&
								 pattern->edges[0].direction != GQL_EDGE_EITHER));
}

typedef struct GqlMutationEdit
{
	List	   *properties;
	List	   *labels;
	int			replacement_arg;
	bool		replace;
} GqlMutationEdit;

static int
bind_replacement_parameter(GqlQueryPlan *plan, GqlValue *parameter, Jsonb *parameters)
{
	Jsonb	   *object = resolve_value(parameter, parameters);
	JsonbIterator *iter;
	JsonbParseState *state = NULL;
	JsonbValue	key;

	if (!JB_ROOT_IS_OBJECT(object))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("GQL property replacement parameter \"%s\" must be a JSON object",
						parameter->parameter)));

	/* As in a property list, only immediate null-valued keys are omitted. */
	iter = JsonbIteratorInit(&object->root);
	JsonbIteratorNext(&iter, &key, true);
	pushJsonbValue(&state, WJB_BEGIN_OBJECT, NULL);
	while (JsonbIteratorNext(&iter, &key, true) == WJB_KEY)
	{
		JsonbValue	member;

		JsonbIteratorNext(&iter, &member, true);
		if (member.type != jbvNull)
		{
			pushJsonbValue(&state, WJB_KEY, &key);
			pushJsonbValue(&state, WJB_VALUE, &member);
		}
	}
	object = JsonbValueToJsonb(pushJsonbValue(&state, WJB_END_OBJECT, NULL));
	return bind_value(plan, JSONBOID, JsonbPGetDatum(object), false);
}

static int
resolve_mutation(GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan,
				 Jsonb *parameters, Oid graphid, GqlMutationEdit *edits)
{
	ListCell   *cell;
	int			target = -1;
	bool		multiple = false;
	bool		rhs_witness = false;

	if (query->delete_targets != NIL)
	{
		foreach(cell, query->delete_targets)
		{
			GqlExpr    *expr = lfirst(cell);

			resolve_expression(query, bindings, expr, graphid, -1, false);
			multiple |= target >= 0 && target != expr->binding;
			target = expr->binding;
		}
		return multiple ? -1 : target;
	}
	if (query->mutation == GQL_MUTATION_INSERT)
	{
		resolve_properties(query->updates, query, bindings, plan, parameters, graphid, 0);
		return -1;
	}
	foreach(cell, query->updates)
	{
		GqlUpdate  *update = lfirst(cell);
		GqlMutationEdit *edit;

		resolve_expression(query, bindings, update->target, graphid, -1, false);
		multiple |= target >= 0 && update->target->binding != target;
		target = update->target->binding;
		rhs_witness |= update_needs_rhs_witness(update, bindings, target);
		edit = &edits[target];
		if (update->labels != NIL)
		{
			ListCell   *label;

			if (!bindings->entities[target].node && query->mutation == GQL_MUTATION_REMOVE)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("GQL REMOVE cannot remove labels from a single-label edge"),
						 errhint("Use SET to replace the edge label."),
						 internalerrquery(query->source),
						 internalerrposition(update->target->position)));
			foreach(label, update->labels)
			{
				char	   *name = lfirst(label);
				ListCell   *existing;

				foreach(existing, edit->labels)
					if (same_name(lfirst(existing), name))
						break;
				if (existing == NULL)
					edit->labels = lappend(edit->labels, name);
			}
			if (!bindings->entities[target].node && list_length(edit->labels) > 1)
				ereport(ERROR,
						(errcode(ERRCODE_CARDINALITY_VIOLATION),
						 errmsg("GQL SET requires exactly one label for an edge"),
						 internalerrquery(query->source),
						 internalerrposition(update->target->position)));
		}
		else
		{
			bool		replace = update->target->kind == GQL_EXPR_GRAPH_ID;

			if (edit->replace || (replace && edit->properties != NIL))
				ereport(ERROR,
						(errcode(ERRCODE_DUPLICATE_COLUMN),
						 errmsg("GQL property replacement cannot be combined with other property updates on the same variable")));
			edit->replace = replace;
			edit->properties = replace ? update->replacement : lappend(edit->properties, update);
			if (update->replacement_parameter.parameter != NULL)
				edit->replacement_arg = bind_replacement_parameter(plan, &update->replacement_parameter, parameters);
		}
	}
	for (int i = 0; i < bindings->count; i++)
		resolve_properties(edits[i].properties, query, bindings, plan, parameters, graphid, bindings->count);
	return multiple || (rhs_witness && !mutation_has_unique_match(query, target)) ? -1 : target;
}

static void
emit_group_member_rows(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr,
					   const char *ids, bool identity)
{
	List	   *members = compound_group_members(expr);
	int			width = list_length(members);
	ListCell   *cell;

	if (width <= 1)
	{
		appendStringInfo(sql, " FROM pg_catalog.unnest(%s) WITH ORDINALITY AS u(id,pos)", ids);
		if (!identity)
			appendStringInfo(sql, " JOIN %s AS m0 ON m0.id OPERATOR(gql.=) u.id",
							 quote_qualified_identifier(plan->graph, expr->group_node ? "nodes" : "edges"));
		return;
	}
	Assert(!identity);
	appendStringInfo(sql, " FROM pg_catalog.generate_series(1, pg_catalog.cardinality(%s), %d) AS u(pos)", ids, width);
	foreach(cell, members)
	{
		const GqlExpr *ref = lfirst(cell);
		int			index = ref->group_column;

		appendStringInfo(sql, " JOIN %s AS m%d ON m%d.id OPERATOR(gql.=) (%s)[u.pos + %d]",
						 quote_qualified_identifier(plan->graph, ref->group_node ? "nodes" : "edges"),
						 index, index, ids, index);
	}
}

static void
emit_group_aggregate(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr, const char *ids)
{
	const GqlExpr *operand = expr->operand;
	bool		identity = operand->kind == GQL_EXPR_VARIABLE;

	if (identity && !expr->distinct)
	{
		appendStringInfo(sql, "pg_catalog.cardinality(%s)::pg_catalog.int8", ids);
		return;
	}
	appendStringInfo(sql, "(SELECT pg_catalog.%s(%s", gql_aggregate_name(expr->aggregate),
					 expr->distinct ? "DISTINCT " : "");
	if (operand->kind == GQL_EXPR_COMPOUND)
		emit_scalar_member(sql, operand->compound, false);
	else if (identity)
		appendStringInfoString(sql, "u.id");
	else
		emit_member_reference(sql, operand, OidIsValid(operand->type) ? operand->type : JSONBOID);
	appendStringInfoChar(sql, ')');
	emit_group_member_rows(sql, plan, expr, ids, identity);
	appendStringInfoChar(sql, ')');
}

static void
emit_horizontal_input(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, GqlExpr *expr)
{
	GqlExpr    *operand = expr->operand;
	StringInfoData ids;

	if (gql_is_deferred_horizontal(expr))
	{
		/* Retain the group boundaries until the stage that uses this key. */
		emit_expression(sql, query, plan, expr, true, NULL, -1, false);
		return;
	}
	if (operand->kind != GQL_EXPR_PROPERTY && !expr->distinct && !gql_segmented_path(query))
	{
		appendStringInfoString(sql, "p.depth::pg_catalog.int8");
		return;
	}
	if (operand->kind == GQL_EXPR_PROPERTY)
		operand->argument = bind_value(plan, TEXTOID, CStringGetTextDatum(operand->property), false);
	initStringInfo(&ids);
	emit_expression(&ids, query, plan, expr, true, NULL, -1, false);
	emit_group_aggregate(sql, plan, expr, ids.data);
	pfree(ids.data);
}

static bool
read_has_result_stage(const GqlQuery *query, const GqlQueryPlan *plan)
{
	return gql_has_page(&query->input_page) || query->grouping != GQL_GROUP_NONE ||
		query->has_strict_group_result || query->has_hydrated_projection ||
		fixed_has_path_ranking(query) ||
		list_length(plan->result_inputs) > list_length(query->projections);
}

static void emit_hydrated_value(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr,
								int column);
static void emit_bound_path_value(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan,
								  const GqlExpr *expr, bool fast_edge, int old_binding);

static void
bind_compound_mapping(GqlQueryPlan *plan, GqlScalarExpr *expr)
{
	if (expr->kind == GQL_SCALAR_LITERAL)
	{
		Jsonb	   *value = resolve_value(&expr->value, plan->parameters);

		expr->argument = bind_comparison_value(plan, JSONBOID, InvalidOid, value) - plan->result_args;
	}
	else if (expr->kind == GQL_SCALAR_REFERENCE)
		bind_group_mapping(plan, expr->reference);
	else
	{
		bind_compound_mapping(plan, expr->left);
		if (expr->right != NULL)
			bind_compound_mapping(plan, expr->right);
		if (expr->otherwise != NULL)
			bind_compound_mapping(plan, expr->otherwise);
	}
}

static void
bind_group_mapping(GqlQueryPlan *plan, GqlExpr *expr)
{
	int			arg = 0;

	if (expr->kind == GQL_EXPR_COMPOUND)
		bind_compound_mapping(plan, expr->compound);
	else if (expr->kind == GQL_EXPR_PROPERTY)
		arg = bind_value(plan, TEXTOID, CStringGetTextDatum(expr->property), false);
	else if (expr->kind == GQL_EXPR_LABELED)
		arg = bind_label_filter(plan, expr->label_filter, expr->label_node);
	expr->argument = arg == 0 ? 0 : arg - plan->result_args;
}

static bool
mutation_witness_projection(const GqlExpr *expr)
{
	return expr != NULL && (expr->path != NULL || is_group_list(expr) || expr->horizontal);
}

static void
emit_result_inputs(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
				   const char *insert_nodes, int returning_binding)
{
	ListCell   *cell;
	int			column = 0;
	int			old_binding = query->mutation == GQL_MUTATION_SET || query->mutation == GQL_MUTATION_REMOVE ?
		returning_binding : -1;
	bool		read_path = query->quantified && query->mutation == GQL_MUTATION_NONE;
	bool		guard_match = read_path && gql_segmented_path(query);
	bool		defer_cast = read_path || (query->mutation == GQL_MUTATION_NONE &&
										   read_has_result_stage(query, plan));

	foreach(cell, plan->result_inputs)
	{
		GqlExpr    *expr = lfirst(cell);
		GqlExpr    *input = gql_is_vertical_aggregate(expr) ? expr->operand : expr;
		bool		check_visibility = column == 0 && returning_binding >= 0 &&
			(query->mutation == GQL_MUTATION_INSERT || input == NULL);
		bool		path = read_path;

		if (query->quantified && query->insert != NULL && input != NULL)
		{
			path = is_group_list(input) || input->horizontal;
			for (int i = 0; i < query->npatterns && !path; i++)
				path = input->path == &query->patterns[i];
		}

		if (column++ != 0)
			appendStringInfoString(sql, ", ");
		/* A constant RETURN must still require SELECT on the target. */
		if (check_visibility)
			appendStringInfo(sql, "CASE WHEN g%d.id IS NOT NULL THEN ", returning_binding);
		if (guard_match)
			appendStringInfoString(sql, "CASE WHEN p.matched THEN ");
		/* Do not evaluate strict casts on prefixes or rejected candidates. */
		if (query->batch_quantified_mutation && mutation_witness_projection(input))
		{
			if (!gql_is_hydrated_projection(input) && !gql_is_deferred_horizontal(input))
				appendStringInfo(sql, "chosen.w%d", column);
			else
			{
				if (input->horizontal)
					bind_group_mapping(plan, input->operand);
				else if (input->elementwise)
					bind_group_mapping(plan, input);
				appendStringInfoString(sql, "(SELECT ");
				emit_hydrated_value(sql, plan, input, 1);
				appendStringInfo(sql, " FROM (SELECT chosen.w%d AS c1) AS i)", column);
			}
		}
		else if (input != NULL && input->path_from_rows && plan->mutation_limit_arg == 0)
			emit_bound_path_value(sql, query, plan, input, insert_nodes != NULL, old_binding);
		else if (input != NULL && (query->insert != NULL || plan->mutation_limit_arg != 0) &&
				 (gql_is_hydrated_projection(input) || gql_is_deferred_horizontal(input)))
		{
			/* The INSERT projection runs under the pinned MATCH snapshot. */
			if (input->horizontal)
				bind_group_mapping(plan, input->operand);
			else if (input->elementwise)
				bind_group_mapping(plan, input);
			appendStringInfoString(sql, "(SELECT ");
			emit_hydrated_value(sql, plan, input, 1);
			appendStringInfoString(sql, " FROM (SELECT ");
			emit_expression(sql, query, plan, input, path, NULL, -1, false);
			appendStringInfoString(sql, " AS c1) AS i)");
		}
		else if (input != NULL && input->horizontal)
			emit_horizontal_input(sql, query, plan, input);
		else if (input != NULL)
			emit_expression(sql, query, plan, input, path, insert_nodes, -1, defer_cast);
		else if (plan->counted_leaf != 0)
			appendStringInfo(sql, "g%d.multiplicity",
							 query->patterns[0].edges[plan->counted_leaf - 1].binding);
		else
			appendStringInfoChar(sql, '1');
		if (check_visibility || guard_match)
			appendStringInfoString(sql, " END");
		if (expr->alias != NULL)
			appendStringInfo(sql, " AS %s", quote_identifier(expr->alias));
	}
}

static bool
result_inputs_require_casts(const List *inputs)
{
	ListCell   *cell;

	foreach(cell, inputs)
	{
		const GqlExpr *input = gql_projection_input(lfirst(cell));

		if (input != NULL && input->kind == GQL_EXPR_PROPERTY && !input->elementwise && input->type != JSONBOID)
			return true;
	}
	return false;
}

static void
emit_result_columns(StringInfo sql, int columns)
{
	appendStringInfoChar(sql, '(');
	for (int i = 1; i <= columns; i++)
		appendStringInfo(sql, "%sc%d", i == 1 ? "" : ", ", i);
	appendStringInfoChar(sql, ')');
}

static void
emit_result_input_ref(StringInfo sql, int column, const GqlExpr *source, bool raw)
{
	if (raw && source->kind == GQL_EXPR_PROPERTY && source->type != JSONBOID)
		appendStringInfo(sql, "gql._cast_property(i.c%d, NULL::pg_catalog.%s)",
						 column, gql_property_sql_type(source->type));
	else
		appendStringInfo(sql, "i.c%d", column);
}

static void
emit_element_members(StringInfo sql, const GqlQueryPlan *plan, const char *ids, bool nodes)
{
	char	   *graph = quote_literal_cstr(plan->graph);
	const char *relation = quote_qualified_identifier(plan->graph, nodes ? "nodes" : "edges");

	appendStringInfo(sql, "ARRAY(SELECT ROW(m.id, %s::pg_catalog.text, %s)::gql.%s"
					 " FROM pg_catalog.unnest(%s) WITH ORDINALITY AS u(id,pos)"
					 " JOIN %s AS m ON m.id OPERATOR(gql.=) u.id ORDER BY u.pos)", graph,
					 nodes ? "m.labels, m.properties" : "m.source, m.target, m.label, m.properties",
					 nodes ? "node_value" : "edge_value", ids, relation);
	pfree(graph);
}

static void
emit_bound_path_members(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan,
						const GqlExpr *expr, bool nodes, int old_binding)
{
	const GqlPattern *pattern = expr->path;
	int			first = expr->subpath != NULL ? expr->subpath->first_node : 0;
	int			count = path_terms(expr) + (nodes ? 1 : 0);

	appendStringInfoString(sql, "ARRAY[");
	for (int i = 0; i < count; i++)
	{
		int			binding = nodes ? pattern->nodes[first + i].binding : pattern->edges[first + i].binding;

		if (i != 0)
			appendStringInfoString(sql, ", ");
		emit_element_value(sql, query, plan, binding, nodes, false, binding == old_binding);
	}
	appendStringInfo(sql, "]::gql.%s[]", nodes ? "node_value" : "edge_value");
}

static void
emit_bound_path_nodes(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan,
					  const GqlExpr *expr, bool fast_edge, int old_binding)
{
	if (fast_edge)
	{
		StringInfoData ids;

		/* A BEFORE trigger may redirect the edge; follow the actual RETURNING endpoints. */
		initStringInfo(&ids);
		emit_path_ids(&ids, expr, NULL, true, true, -1);
		emit_element_members(sql, plan, ids.data, true);
		pfree(ids.data);
	}
	else
		emit_bound_path_members(sql, query, plan, expr, true, old_binding);
}

static void
emit_bound_path_value(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan,
					  const GqlExpr *expr, bool fast_edge, int old_binding)
{
	if (expr->kind == GQL_EXPR_PATH_NODES)
	{
		if (fast_edge)
			appendStringInfoString(sql, "gql._check_visible_elements(");
		emit_bound_path_nodes(sql, query, plan, expr, fast_edge, old_binding);
		if (fast_edge)
			appendStringInfo(sql, ", %d)", path_terms(expr) + 1);
		return;
	}
	if (expr->kind == GQL_EXPR_PATH_EDGES)
	{
		emit_bound_path_members(sql, query, plan, expr, false, old_binding);
		return;
	}
	if (expr->kind == GQL_EXPR_PATH_ELEMENTS)
		appendStringInfoString(sql, "gql._path_elements(");
	appendStringInfoString(sql, "gql._assemble_path(");
	emit_bound_path_nodes(sql, query, plan, expr, fast_edge, old_binding);
	appendStringInfoString(sql, ", ");
	emit_bound_path_members(sql, query, plan, expr, false, old_binding);
	appendStringInfo(sql, ", %d)", path_terms(expr));
	if (expr->kind == GQL_EXPR_PATH_ELEMENTS)
		appendStringInfoChar(sql, ')');
}

static void
emit_path_value(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr, int column)
{
	if (expr->kind == GQL_EXPR_PATH_ELEMENTS)
		appendStringInfoString(sql, "gql._path_elements(");
	appendStringInfoString(sql, "gql._assemble_path(");
	emit_element_members(sql, plan, psprintf("i.c%d[1:pg_catalog.cardinality(i.c%d) / 2 + 1]", column, column), true);
	appendStringInfoString(sql, ", ");
	if (path_terms(expr) == 0)
		appendStringInfoString(sql, "ARRAY[]::gql.edge_value[]");
	else
		emit_element_members(sql, plan, psprintf("i.c%d[pg_catalog.cardinality(i.c%d) / 2 + 2:]", column, column), false);
	appendStringInfo(sql, ", pg_catalog.cardinality(i.c%d) / 2)", column);
	if (expr->kind == GQL_EXPR_PATH_ELEMENTS)
		appendStringInfoChar(sql, ')');
}

static void
emit_group_delimiters(StringInfo sql, const char *ids)
{
	appendStringInfo(sql, " FROM (SELECT pos AS stop, pg_catalog.lag(pos, 1, 0) OVER (ORDER BY pos) AS prev"
					 " FROM pg_catalog.generate_subscripts(%s, 1) AS marker(pos) WHERE %s[pos] IS NULL) AS member",
					 ids, ids);
}

static void
emit_path_group_value(StringInfo sql, const GqlQueryPlan *plan, const char *group)
{
	char	   *ids = psprintf("%s[member.prev + 1:member.prev + 1 + size.hops]", group);

	appendStringInfoString(sql, "ARRAY(SELECT gql._assemble_path(");
	emit_element_members(sql, plan, ids, true);
	pfree(ids);
	appendStringInfoString(sql, ", ");
	ids = psprintf("%s[member.prev + 2 + size.hops:member.stop - 1]", group);
	emit_element_members(sql, plan, ids, false);
	pfree(ids);
	appendStringInfoString(sql, ", size.hops)");
	emit_group_delimiters(sql, group);
	appendStringInfoString(sql, " CROSS JOIN LATERAL (SELECT (member.stop - member.prev - 2) / 2 AS hops) AS size"
						   " ORDER BY member.stop)");
}

static void
emit_mapped_group(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr, const char *ids,
				  bool as_json)
{
	int			width = list_length(compound_group_members(expr));

	appendStringInfoString(sql, "gql._check_visible_elements(ARRAY(SELECT ");
	if (expr->kind == GQL_EXPR_COMPOUND)
		emit_scalar_member(sql, expr->compound, as_json);
	else if (expr->kind == GQL_EXPR_LABELS)
	{
		/* SQL multidimensional arrays cannot represent lists of unequal lengths. */
		appendStringInfoString(sql, "pg_catalog.to_jsonb(m0.labels)");
	}
	else
		emit_member_reference(sql, expr, expr->member_type);
	emit_group_member_rows(sql, plan, expr, ids, false);
	appendStringInfo(sql, " ORDER BY u.pos), pg_catalog.cardinality(%s)", ids);
	if (width > 1)
		appendStringInfo(sql, " OPERATOR(pg_catalog./) %d", width);
	appendStringInfoChar(sql, ')');
}

static void
emit_hydrated_group_frames(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr,
						   const char *group, int levels, bool as_json)
{
	if (levels != 0)
	{
		char	   *ids = psprintf("frame%d.ids", levels);
		bool		json = !expr->horizontal || levels > 1 || expr->nested_edge_group;

		appendStringInfo(sql, "ARRAY(WITH RECURSIVE offsets%d(pos) AS (SELECT 1 UNION ALL"
						 " SELECT pos + %s[pos]::pg_catalog.int8::pg_catalog.int4 FROM offsets%d"
						 " WHERE pos <= pg_catalog.cardinality(%s)) SELECT ",
						 levels, group, levels, group);
		if (json)
			appendStringInfoString(sql, "pg_catalog.to_jsonb(");
		emit_hydrated_group_frames(sql, plan, expr, ids, levels - 1, as_json);
		if (json)
			appendStringInfoChar(sql, ')');
		appendStringInfo(sql, " FROM offsets%d CROSS JOIN LATERAL (SELECT"
						 " %s[pos + 1:pos + %s[pos]::pg_catalog.int8::pg_catalog.int4 - 1] AS ids OFFSET 0) AS frame%d"
						 " WHERE pos <= pg_catalog.cardinality(%s) ORDER BY pos)",
						 levels, group, group, levels, group);
		pfree(ids);
	}
	else if (expr->nested_edge_group)
	{
		char	   *ids = psprintf("%s[member.prev + 1:member.stop - 1]", group);

		appendStringInfoString(sql, "ARRAY(SELECT ");
		if (expr->horizontal)
			emit_group_aggregate(sql, plan, expr, ids);
		else
		{
			appendStringInfoString(sql, "pg_catalog.to_jsonb(");
			if (expr->elementwise)
				emit_mapped_group(sql, plan, expr, ids, as_json);
			else if (expr->kind == GQL_EXPR_GROUP_ELEMENTS)
			{
				appendStringInfoString(sql, "gql._check_visible_elements(");
				emit_element_members(sql, plan, ids, false);
				appendStringInfoString(sql, ", member.stop - member.prev - 1)");
			}
			else
				appendStringInfoString(sql, ids);
			appendStringInfoChar(sql, ')');
		}
		emit_group_delimiters(sql, group);
		appendStringInfoString(sql, " ORDER BY member.stop)");
		pfree(ids);
	}
	else if (expr->horizontal)
		emit_group_aggregate(sql, plan, expr, group);
	else if (expr->elementwise)
		emit_mapped_group(sql, plan, expr, group, as_json);
	else if (expr->kind == GQL_EXPR_GROUP_PATHS)
		emit_path_group_value(sql, plan, group);
	else if (expr->kind == GQL_EXPR_GROUP_ELEMENTS || gql_is_path_members(expr))
	{
		appendStringInfoString(sql, "gql._check_visible_elements(");
		emit_element_members(sql, plan, group, expr->kind == GQL_EXPR_PATH_NODES || expr->group_node);
		appendStringInfo(sql, ", pg_catalog.cardinality(%s))", group);
	}
	else
	{
		Assert(expr->kind == GQL_EXPR_VARIABLE);
		appendStringInfoString(sql, group);
	}
}

static void
emit_hydrated_group(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr,
					const char *group, int levels, bool as_json)
{
	List	   *broadcasts = compound_group_broadcasts(expr);
	ListCell   *cell;

	if (broadcasts == NIL)
	{
		emit_hydrated_group_frames(sql, plan, expr, group, levels, as_json);
		return;
	}

	appendStringInfoString(sql, "(SELECT ");
	emit_hydrated_group_frames(sql, plan, expr, "broadcast_input.ids", levels, as_json);
	appendStringInfo(sql, " FROM (SELECT (%s)[%d:] AS ids) AS broadcast_input",
					 group, list_length(broadcasts) + 1);
	foreach(cell, broadcasts)
	{
		const GqlExpr *ref = lfirst(cell);
		int			index = ref->group_column;

		appendStringInfo(sql, " LEFT JOIN %s AS b%d ON b%d.id OPERATOR(gql.=) (%s)[%d]",
						 quote_qualified_identifier(plan->graph, ref->group_node ? "nodes" : "edges"),
						 index, index, group, index + 1);
	}
	appendStringInfoChar(sql, ')');
}

static void
emit_write_group_value(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *group, bool insert)
{
	char	   *ids = insert ? psprintf("($%d)", group->witness_arg) :
		psprintf("chosen.rhs%d", group->argument);

	Assert(insert ? group->witness_arg > 0 : group->argument > 0);
	appendStringInfoString(sql, "pg_catalog.to_jsonb(");
	emit_hydrated_group(sql, plan, group, ids, group->group_levels, true);
	appendStringInfoChar(sql, ')');
	pfree(ids);
}

static void
emit_hydrated_value(StringInfo sql, const GqlQueryPlan *plan, const GqlExpr *expr, int column)
{
	if (gql_is_path_projection(expr) && !gql_is_path_members(expr))
		emit_path_value(sql, plan, expr, column);
	else
	{
		char	   *ids = psprintf("i.c%d", column);

		emit_hydrated_group(sql, plan, expr, ids, expr->group_levels, false);
		pfree(ids);
	}
}

static void
emit_result_expr(StringInfo sql, const GqlQueryPlan *plan, int column, const GqlExpr *expr, bool raw)
{
	const GqlExpr *source = gql_projection_input(expr);
	bool		aggregate = gql_is_vertical_aggregate(expr);

	if (source == NULL)
	{
		if (plan->counted_leaf != 0)
			appendStringInfo(sql, "pg_catalog.sum(i.c%d)::pg_catalog.int8", column);
		else
			appendStringInfoString(sql, "pg_catalog.count(*)");
		return;
	}
	if (plan->insert == NULL && plan->mutation_limit_arg == 0 &&
		!source->path_from_rows && gql_is_hydrated_projection(source))
	{
		Assert(!aggregate);
		emit_hydrated_value(sql, plan, source, column);
		return;
	}
	if (aggregate)
		appendStringInfo(sql, "pg_catalog.%s(%s", gql_aggregate_name(expr->aggregate),
						 expr->distinct ? "DISTINCT " : "");
	if (plan->insert == NULL && plan->mutation_limit_arg == 0 && gql_is_deferred_horizontal(source))
		emit_hydrated_value(sql, plan, source, column);
	else
		emit_result_input_ref(sql, column, source, raw);
	if (aggregate)
		appendStringInfoChar(sql, ')');
}

static void
emit_order_direction(StringInfo sql, const GqlOrderKey *key)
{
	appendStringInfo(sql, " %s NULLS %s", key->descending ? "DESC" : "ASC",
					 key->nulls_first ? "FIRST" : "LAST");
}

static void
emit_order_by(StringInfo sql, const List *keys, const GqlQueryPlan *plan, int positions, bool raw)
{
	ListCell   *cell;

	foreach(cell, keys)
	{
		const GqlOrderKey *key = lfirst(cell);

		appendStringInfoString(sql, cell == list_head(keys) ? " ORDER BY " : ", ");
		if (key->column <= positions)
			appendStringInfo(sql, "%d", key->column);
		else if (key->column > plan->nresult_inputs)
			appendStringInfo(sql, "i.c%d", key->column);
		else
			emit_result_expr(sql, plan, key->column, list_nth(plan->result_inputs, key->column - 1), raw);
		emit_order_direction(sql, key);
	}
}

static void
emit_window(StringInfo sql, const GqlPageClause *page, const GqlResultWindow *window,
			GqlQueryPlan *plan, int first)
{
	if (page->offset != NULL)
		appendStringInfo(sql, " OFFSET $%d", bind_value(plan, INT8OID, Int64GetDatum(window->offset), false) - first);
	if (page->limit != NULL)
		appendStringInfo(sql, " LIMIT $%d", bind_value(plan, INT8OID, Int64GetDatum(window->limit), false) - first);
}

static void
resolve_write_order(GqlQuery *query, GqlBindings *bindings, GqlQueryPlan *plan, Oid graphid)
{
	ListCell   *cell;

	foreach(cell, query->input_page.order_by)
	{
		GqlOrderKey *key = lfirst(cell);
		GqlExpr    *expr = key->expr;

		resolve_aggregate_scope(query, bindings, expr);
		if (gql_is_vertical_aggregate(expr))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GQL ORDER BY before a write does not support vertical aggregates"),
					 internalerrquery(query->source),
					 internalerrposition(expr->position)));
		resolve_result_expr(query, bindings, expr, graphid, false);
		if (expr->path != NULL && find_pattern_path(query->patterns, query->npatterns, expr->variable, NULL) == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_COLUMN),
					 errmsg("GQL input ORDER BY can reference only MATCH variables"),
					 internalerrquery(query->source),
					 internalerrposition(expr->position)));
		if (gql_is_deferred_horizontal(expr))
			bind_group_mapping(plan, expr->operand);
		else if (expr->elementwise)
			bind_group_mapping(plan, expr);
	}
}

static void
emit_write_order_input(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, GqlExpr *key)
{
	if (key->horizontal)
		emit_horizontal_input(sql, query, plan, key);
	else
		emit_expression(sql, query, plan, key, query->quantified, NULL, -1, true);
}

static void
emit_write_order_inputs(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan)
{
	ListCell   *cell;

	foreach(cell, query->input_page.order_by)
	{
		GqlOrderKey *key = lfirst(cell);

		appendStringInfoString(sql, ", ");
		emit_write_order_input(sql, query, plan, key->expr);
	}
}

static void
emit_write_order_key(StringInfo sql, const GqlQueryPlan *plan, const GqlOrderKey *key, int column, bool first)
{
	appendStringInfoString(sql, first ? " ORDER BY " : ", ");
	if (gql_is_deferred_horizontal(key->expr) || gql_is_hydrated_projection(key->expr))
		emit_hydrated_value(sql, plan, key->expr, column);
	else
		emit_result_input_ref(sql, column, key->expr, true);
	emit_order_direction(sql, key);
}

static void
emit_qualified_write_cte(StringInfo sql, const GqlQuery *query, int columns, const char *input)
{
	bool		materialize = false;
	ListCell   *cell;

	foreach(cell, query->input_page.order_by)
	{
		const GqlOrderKey *key = lfirst(cell);

		materialize |= key->expr->kind == GQL_EXPR_PROPERTY && key->expr->type != JSONBOID;
	}
	appendStringInfoString(sql, "WITH qualified");
	emit_result_columns(sql, columns + list_length(query->input_page.order_by));
	/* Strict sort keys must not be evaluated before the match joins and filters. */
	appendStringInfo(sql, " AS %s(%s) ", materialize ? "MATERIALIZED " : "", input);
}

static void
emit_write_input_page(StringInfo sql, const GqlQuery *query, GqlQueryPlan *plan, int columns)
{
	ListCell   *cell;

	if (query->quantified)
	{
		appendStringInfoString(sql, "SELECT i.* FROM " GQL_WRITE_INPUT " AS i");
		emit_result_columns(sql, columns + list_length(query->input_page.order_by));
	}
	else
	{
		appendStringInfoString(sql, "SELECT ");
		for (int i = 1; i <= columns; i++)
			appendStringInfo(sql, "%si.c%d", i == 1 ? "" : ", ", i);
		appendStringInfoString(sql, " FROM qualified AS i");
	}
	foreach(cell, query->input_page.order_by)
	{
		const GqlOrderKey *key = lfirst(cell);

		emit_write_order_key(sql, plan, key, columns + foreach_current_index(cell) + 1,
							 cell == list_head(query->input_page.order_by));
	}
	emit_window(sql, &query->input_page, &plan->input_window, plan, 0);
}

static void
plan_quantified_write_page(const GqlQuery *query, GqlQueryPlan *plan, int columns)
{
	StringInfoData sql;

	if (!gql_has_page(&query->input_page))
		return;
	initStringInfo(&sql);
	emit_write_input_page(&sql, query, plan, columns);
	plan->write_page_sql = sql.data;
}

static void
bind_result_expression_args(GqlQueryPlan *plan)
{
	ListCell   *cell;

	foreach(cell, plan->result_inputs)
	{
		GqlExpr    *expr = lfirst(cell);
		const GqlExpr *input = gql_projection_input(expr);

		if (input != NULL && gql_is_deferred_horizontal(input))
			bind_group_mapping(plan, input->operand);
		if (expr->elementwise)
			bind_group_mapping(plan, expr);
	}
}

static void
emit_result_grouping(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan, bool raw)
{
	ListCell   *cell;
	bool		have_key = false;

	appendStringInfoString(sql, " GROUP BY ");
	foreach(cell, plan->result_inputs)
	{
		const GqlExpr *expr = lfirst(cell);
		int			column = foreach_current_index(cell) + 1;

		if (column > plan->nresult_inputs)
			break;
		if (gql_is_vertical_aggregate(expr))
			continue;
		/* Explicit element keys already have a GRAPH_ID input. */
		if (expr->kind == GQL_EXPR_ELEMENT && query->grouping == GQL_GROUP_EXPLICIT)
			continue;
		if (have_key)
			appendStringInfoString(sql, ", ");
		if (expr->kind == GQL_EXPR_ELEMENT)
			appendStringInfo(sql, "(i.c%d).id", column);
		else if (column <= list_length(query->projections) &&
				 (!gql_is_hydrated_projection(expr) || expr->elementwise))
			appendStringInfo(sql, "%d", column);
		else if (expr->horizontal || expr->elementwise)
			emit_result_expr(sql, plan, column, expr, raw);
		else
			emit_result_input_ref(sql, column, expr, raw);
		have_key = true;
	}
	if (!have_key)
		appendStringInfoString(sql, "()");
}

static void
emit_result_source(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan,
				   const char *input, bool materialized)
{
	if (query->quantified)
		appendStringInfoString(sql, " FROM " GQL_RESULT_INPUT " AS i");
	else if (materialized)
		appendStringInfoString(sql, " FROM qualified AS i");
	else
	{
		appendStringInfo(sql, " FROM (%s) AS i", input);
		emit_result_columns(sql, list_length(plan->result_inputs));
	}
}

static void
emit_input_page(StringInfo sql, const GqlQuery *query, GqlQueryPlan *plan,
				const char *input, bool materialized, bool raw)
{
	ListCell   *cell;

	appendStringInfoString(sql, " FROM (SELECT ");
	foreach(cell, plan->result_inputs)
	{
		int			column = foreach_current_index(cell) + 1;

		if (column != 1)
			appendStringInfoString(sql, ", ");
		/* Only input sort keys are cast before paging; RETURN sees the selected raw rows. */
		if (column > plan->nresult_inputs)
		{
			emit_result_expr(sql, plan, column, lfirst(cell), raw);
			appendStringInfo(sql, " AS c%d", column);
		}
		else
			emit_result_input_ref(sql, column, lfirst(cell), false);
	}
	emit_result_source(sql, query, plan, input, materialized);
	emit_order_by(sql, query->input_page.order_by, plan, list_length(plan->result_inputs), false);
	emit_window(sql, &query->input_page, &plan->input_window, plan, plan->result_args);
	appendStringInfoString(sql, ") AS i");
}

static void
emit_result_select(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan, bool raw)
{
	ListCell   *cell;

	appendStringInfoString(sql, query->distinct ? "SELECT DISTINCT " : "SELECT ");
	foreach(cell, query->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		int			column = foreach_current_index(cell) + 1;

		if (column != 1)
			appendStringInfoString(sql, ", ");
		/* Every match of a grouped identity sees the same element image. */
		if (expr->kind == GQL_EXPR_ELEMENT && query->grouping != GQL_GROUP_NONE)
			appendStringInfo(sql, "pg_catalog.any_value(i.c%d)", column);
		else
			emit_result_expr(sql, plan, column, expr, raw);
	}
}

static void
emit_result_clauses(StringInfo sql, const GqlQuery *query, const GqlQueryPlan *plan, bool raw)
{
	if (query->grouping != GQL_GROUP_NONE)
		emit_result_grouping(sql, query, plan, raw);
	if (query->result_page.order_by != NIL)
		emit_order_by(sql, query->result_page.order_by, plan, list_length(query->projections), raw);
}

static GqlQueryPlan *
finish_write_plan(const GqlQuery *query, GqlQueryPlan *plan)
{
	StringInfoData sql;

	if (query->grouping == GQL_GROUP_NONE)
		return plan;
	plan->result_args = plan->nargs;
	initStringInfo(&sql);
	emit_result_select(&sql, query, plan, false);
	appendStringInfoString(&sql, " FROM " GQL_RESULT_INPUT " AS i");
	emit_result_clauses(&sql, query, plan, false);
	plan->result_sql = sql.data;
	return plan;
}

static GqlQueryPlan *
finish_read_plan(const GqlQuery *query, GqlQueryPlan *plan, char *input)
{
	StringInfoData sql;
	bool		input_page = gql_has_page(&query->input_page);
	bool		raw;
	bool		materialize;

	plan->sql = input;
	if (!read_has_result_stage(query, plan))
		return plan;
	if (query->quantified)
	{
		/* The result cursor must not read transient BFS projection parameters. */
		plan->result_args = plan->nargs;
		bind_result_expression_args(plan);
	}

	raw = (!query->quantified || input_page) && result_inputs_require_casts(plan->result_inputs);
	materialize = !query->quantified && raw;
	initStringInfo(&sql);
	if (materialize)
	{
		/* Keep strict casts above all match joins and filters. */
		appendStringInfoString(&sql, "WITH qualified");
		emit_result_columns(&sql, list_length(plan->result_inputs));
		appendStringInfo(&sql, " AS MATERIALIZED (%s) ", input);
	}
	emit_result_select(&sql, query, plan, raw);
	if (input_page)
		emit_input_page(&sql, query, plan, input, materialize, raw);
	else
		emit_result_source(&sql, query, plan, input, materialize);
	emit_result_clauses(&sql, query, plan, raw);
	if (query->result_page.order_by == NIL && !query->distinct && query->grouping == GQL_GROUP_NONE)
		emit_order_by(&sql, query->input_page.order_by, plan, 0, false);
	if (query->quantified)
	{
		if (!input_page && !query->has_strict_group_result)
			emit_window(&sql, &query->result_page, &plan->window, plan, plan->result_args);
		plan->result_sql = sql.data;
	}
	else
	{
		emit_window(&sql, &query->result_page, &plan->window, plan, 0);
		plan->sql = sql.data;
	}
	return plan;
}

static bool
predicate_reads(const GqlPredicate *predicate, GqlExprKind kind)
{
	if (predicate == NULL)
		return false;
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;

		return test->left->kind == kind || (test->right_expr != NULL && test->right_expr->kind == kind);
	}
	return predicate_reads(predicate->data.operands.left, kind) ||
		predicate_reads(predicate->data.operands.right, kind);
}

static void
emit_segment_binding(StringInfo sql, int binding, const char *column, const char *type,
					 const char *transition, bool seed, int start)
{
	if (!seed)
		appendStringInfo(sql, ", CASE WHEN t.binding = %d THEN t.%s ELSE p.g%d_%s END",
						 binding, transition, binding, column);
	else if (binding == start)
		appendStringInfo(sql, ", g0.%s", column);
	else
		appendStringInfo(sql, ", NULL::%s%s", type,
						 strcmp(column, "labels") == 0 ? " COLLATE pg_catalog.\"C\"" : "");
	appendStringInfo(sql, " AS g%d_%s", binding, column);
}

static void
emit_segment_bindings(StringInfo sql, const GqlBindings *bindings, int nmatched, bool seed,
					  int start, unsigned int mask)
{
	for (int i = 0; i < nmatched; i++)
	{
		const GqlBinding *binding = &bindings->entities[i];

		if (binding->name == NULL || !(binding->patterns & mask))
			continue;
		if (binding->scope != GQL_BIND_SINGLETON)
		{
			if (seed)
				appendStringInfo(sql, ", ARRAY[]::gql.graphid[] AS g%d_ids", i);
			else
			{
				appendStringInfoString(sql, ", CASE");
				if (binding->scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE)
					appendStringInfo(sql, " WHEN t.advance AND p.term = %d THEN"
									 " pg_catalog.array_append(p.g%d_ids, NULL::gql.graphid)",
									 binding->control_term, i);
				appendStringInfo(sql, " WHEN t.binding = %d", i);
				if (binding->scope == GQL_BIND_REPEATED_BODY)
					appendStringInfo(sql, " AND p.g%d_ids[p.iterations[%d] + 1] IS NULL",
									 i, binding->owner->slot);
				appendStringInfo(sql, " THEN pg_catalog.array_append(p.g%d_ids, t.%s)"
								 " ELSE p.g%d_ids END AS g%d_ids",
								 i, binding->node ? "next_id" : "edge_id", i, i);
			}
			continue;
		}
		emit_segment_binding(sql, i, "id", "gql.graphid",
							 binding->node ? "next_id" : "edge_id", seed, start);
		if (binding->properties)
			emit_segment_binding(sql, i, "properties", "pg_catalog.jsonb",
								 binding->node ? "node_properties" : "edge_properties", seed, start);
		if (binding->labels)
			emit_segment_binding(sql, i, binding->node ? "labels" : "label",
								 binding->node ? "pg_catalog.text[]" : "pg_catalog.text",
								 binding->node ? "node_labels" : "edge_label", seed, start);
		if (binding->endpoints)
		{
			emit_segment_binding(sql, i, "source", "gql.graphid", "edge_source", seed, start);
			emit_segment_binding(sql, i, "target", "gql.graphid", "edge_target", seed, start);
		}
	}
}

static void
emit_reused_binding_test(StringInfo sql, const GqlBinding *binding, int index, int row_binding)
{
	char	   *repeated = binding->scope == GQL_BIND_REPEATED_BODY ?
		psprintf("ids[p.iterations[%d] + 1]", binding->owner->slot) : NULL;
	const char *column = repeated == NULL ? "id" : repeated;

	if (binding->scope != GQL_BIND_QUANTIFIED_EDGE && binding->scope != GQL_BIND_REPEATED_QUANTIFIED_EDGE)
		appendStringInfo(sql, " AND (p.g%d_%s IS NULL OR p.g%d_%s OPERATOR(gql.=) g%d.id)",
						 index, column, index, column, row_binding);
	if (repeated != NULL)
		pfree(repeated);
}

static void
emit_segment_hop(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const GqlEdgePattern *edge,
				 const GqlBinding *binding, const char *graph, const char *nodes, const char *edges,
				 Oid graphid, int position, bool node_properties, bool node_labels)
{
	const char *to = edge_endpoint(edge->direction, false);
	int			e = edge->binding;
	bool		named = binding->name != NULL;
	bool		edge_properties = named && binding->properties;
	const GqlPattern *pattern = &query->patterns[query->active_pattern];
	GqlPathMode mode = pattern->path_mode;

	appendStringInfo(sql, "SELECT g0.id, %s, %s, g%d.id, ",
					 node_properties ? "g0.properties" : "NULL::pg_catalog.jsonb",
					 node_labels ? "g0.labels" : "NULL::pg_catalog.text[] COLLATE pg_catalog.\"C\"", e);
	if (edge_properties)
		appendStringInfo(sql, "g%d.properties, ", e);
	else
		appendStringInfoString(sql, "NULL::pg_catalog.jsonb, ");
	if (named && binding->labels)
		appendStringInfo(sql, "g%d.label, ", e);
	else
		appendStringInfoString(sql, "NULL::pg_catalog.text, ");
	if (binding->endpoints)
		appendStringInfo(sql, "g%d.source, g%d.target, ", e, e);
	else
		appendStringInfoString(sql, "NULL::gql.graphid, NULL::gql.graphid, ");
	appendStringInfo(sql, "false, %d, %d, -1, 0, 0 FROM ", named ? e : -1, position);
	if (edge->direction == GQL_EDGE_EITHER)
	{
		bool		properties = edge_properties || predicate_reads(edge->predicate, GQL_EXPR_PROPERTY);

		appendStringInfoString(sql, "(");
		emit_expand_branch(sql, graph, edges, GQL_EDGE_OUTGOING, false, false, properties, binding->endpoints, "end_id");
		appendStringInfoString(sql, " UNION ALL ");
		emit_expand_branch(sql, graph, edges, GQL_EDGE_INCOMING, false, true, properties, binding->endpoints, "end_id");
		appendStringInfo(sql, ") AS g%d", e);
		to = "next_id";
	}
	else
		appendStringInfo(sql, "%s AS g%d", edges, e);
	appendStringInfo(sql, " JOIN %s AS g0 ON g0.id OPERATOR(gql.=) g%d.%s"
					 " WHERE p.term = %d", nodes, e, to, position);
	if (pattern->regular_unbounded_walk)
		appendStringInfoString(sql, " AND p.depth < (SELECT hops FROM walk_limit)");
	if (edge->max_hops != GQL_UNBOUNDED)
		appendStringInfo(sql, " AND p.hops < %d", edge->max_hops);
	if (edge->direction != GQL_EDGE_EITHER)
		appendStringInfo(sql, " AND g%d.%s OPERATOR(gql.=) p.end_id", e, edge_endpoint(edge->direction, true));
	if (named)
		emit_reused_binding_test(sql, binding, e, e);
	emit_edge_filter(sql, query, plan, graphid, edge, " AND ", -1);
	if (gql_path_requires_distinct_edges(query, pattern))
		appendStringInfo(sql, " AND NOT (g%d.id OPERATOR(gql.=) ANY(p.edge_ids))", e);
	if (mode == GQL_PATH_ACYCLIC)
		appendStringInfoString(sql, " AND NOT (g0.id OPERATOR(gql.=) ANY(p.node_ids))");
	if (mode == GQL_PATH_SIMPLE)
		appendStringInfoString(sql, " AND (p.depth = 0 OR p.end_id OPERATOR(gql.<>) p.start_id)"
							   " AND (g0.id OPERATOR(gql.=) p.start_id OR NOT (g0.id OPERATOR(gql.=) ANY(p.node_ids)))");
}

static void
emit_segment_local_modes(StringInfo sql, const GqlQuery *query, const GqlPattern *scope,
						 int index, int edge_binding, const GqlIteration *iteration)
{
	const GqlPattern *outer = &query->patterns[query->active_pattern];
	ListCell   *cell;

	foreach(cell, scope->local_modes)
	{
		const GqlPathModeRange *range = lfirst(cell);
		char	   *start;

		if (index < range->first_node || index >= range->last_node)
			continue;
		if (range->mode == GQL_PATH_TRAIL && gql_path_requires_distinct_edges(query, outer))
			continue;
		if (scope == outer)
			start = psprintf("p.outer_depths[%d]", range->first_node + 1);
		else
		{
			StringInfoData depth;

			initStringInfo(&depth);
			emit_iteration_depth(&depth, iteration, range->first_node);
			start = depth.data;
		}
		if (range->mode == GQL_PATH_TRAIL)
			appendStringInfo(sql, " AND NOT (g%d.id OPERATOR(gql.=) ANY(p.edge_ids[(%s) + 1:]))",
							 edge_binding, start);
		else if (range->mode == GQL_PATH_ACYCLIC)
			appendStringInfo(sql, " AND NOT (g0.id OPERATOR(gql.=) ANY(p.node_ids[(%s) + 1:]))", start);
		else
		{
			Assert(range->mode == GQL_PATH_SIMPLE);
			/* A return to the start may end the range but cannot precede another hop. */
			appendStringInfo(sql, " AND (p.depth = (%s) OR p.end_id OPERATOR(gql.<>) p.node_ids[(%s) + 1])"
							 " AND (g0.id OPERATOR(gql.=) p.node_ids[(%s) + 1]"
							 " OR NOT (g0.id OPERATOR(gql.=) ANY(p.node_ids[(%s) + 1:])))",
							 start, start, start, start);
		}
		pfree(start);
	}
}

static bool
local_modes_need_node_ids(const GqlPattern *pattern)
{
	ListCell   *cell;

	foreach(cell, pattern->local_modes)
	{
		const GqlPathModeRange *range = lfirst(cell);

		if (range->mode == GQL_PATH_ACYCLIC || range->mode == GQL_PATH_SIMPLE)
			return true;
	}
	return false;
}

static void
emit_segment_advance(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
					 const GqlNodePattern *node, const GqlBinding *binding, int from, int to, int min_hops,
					 int record, int finish, int exit)
{
	bool		named = binding->name != NULL;

	appendStringInfo(sql, "SELECT p.end_id, p.end_properties, p.end_labels,"
					 " NULL::gql.graphid, NULL::pg_catalog.jsonb, NULL::pg_catalog.text,"
					 " NULL::gql.graphid, NULL::gql.graphid,"
					 " true, %d, %d, %d, %d, %d"
					 " FROM (SELECT p.end_id AS id, p.end_properties AS properties, p.end_labels AS labels) AS g0"
					 " WHERE p.term = %d AND p.hops >= %d",
					 named ? node->binding : -1, to, record, finish, exit, from, min_hops);
	if (named)
		emit_reused_binding_test(sql, binding, node->binding, 0);
	if (has_node_filter(node))
	{
		appendStringInfoString(sql, " AND ");
		emit_node_filter(sql, query, plan, graphid, node, 0,
						 bind_label_filter(plan, &node->labels, true), -1);
	}
}

static void
emit_iteration_predicate(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
						 const GqlIteration *iteration, const GqlIterationFilter *filter,
						 const char *edges)
{
	int			edge = filter->edge_term;
	bool		optional = edge >= 0 && iteration->repeat->body.edges[edge].min_hops == 0;

	if (edge >= 0 && iteration->repeat->body.edges[edge].name != NULL)
	{
		int			binding = iteration->repeat->body.edges[edge].binding;

		appendStringInfo(sql, "NOT EXISTS (SELECT 1 FROM pg_catalog.unnest(%s.edge_ids[",
						 iteration->row);
		emit_iteration_depth(sql, iteration, edge);
		appendStringInfoString(sql, " + 1:");
		emit_iteration_depth(sql, iteration, edge + 1);
		appendStringInfo(sql, "]) AS hop(id) LEFT JOIN %s AS g%d ON g%d.id OPERATOR(gql.=) hop.id"
						 " WHERE g%d.id IS NULL OR (", edges, binding, binding, binding);
		emit_predicate_rows(sql, query, plan, filter->predicate, graphid, false, -1, true, -1, iteration);
		appendStringInfoString(sql, ") IS NOT TRUE)");
		return;
	}
	if (optional)
	{
		appendStringInfoString(sql, "CASE WHEN ");
		emit_iteration_depth(sql, iteration, edge);
		appendStringInfoString(sql, " = ");
		emit_iteration_depth(sql, iteration, edge + 1);
		appendStringInfoString(sql, " THEN true ELSE ");
	}
	emit_predicate_rows(sql, query, plan, filter->predicate, graphid, false, -1, true, -1, iteration);
	if (optional)
		appendStringInfoString(sql, " END");
}

static void
emit_iteration_filter(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const GqlBindings *bindings,
					  const GqlIteration *iteration, Oid graphid, const char *nodes, const char *edges)
{
	const GqlRepeatedPath *repeat = iteration->repeat;
	int			end = repeat->body.nodes[repeat->body.nedges].binding;
	ListCell   *cell;

	appendStringInfoString(sql, " AND EXISTS (SELECT 1");
	foreach(cell, repeat->filter_bindings)
	{
		int			index = lfirst_int(cell);

		appendStringInfo(sql, "%s%s AS g%d",
						 cell == list_head(repeat->filter_bindings) ? " FROM " : " CROSS JOIN ",
						 bindings->entities[index].node ? nodes : edges, index);
	}
	appendStringInfoString(sql, " WHERE true");
	foreach(cell, repeat->filter_bindings)
	{
		int			index = lfirst_int(cell);

		appendStringInfo(sql, " AND g%d.id OPERATOR(gql.=) ", index);
		/* The final node is not added to its group until this transition succeeds. */
		if (index == end)
			appendStringInfoString(sql, "p.end_id");
		else
			appendStringInfo(sql, "p.g%d_ids[%s]", index, iteration->index);
	}
	foreach(cell, repeat->filters)
	{
		appendStringInfoString(sql, " AND ");
		emit_iteration_predicate(sql, query, plan, graphid, iteration, lfirst(cell), edges);
	}
	appendStringInfoChar(sql, ')');
}

static void
emit_deferred_iteration_filter(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
							   const GqlBindings *bindings, const GqlRepeatedPath *repeat,
							   Oid graphid, const char *nodes, const char *edges)
{
	const GqlIteration iteration = {repeat, "p", "iteration.n", false};
	const char *ordinal = iteration.index;
	ListCell   *cell;

	appendStringInfoString(sql, " AND NOT EXISTS (SELECT 1 FROM ");
	emit_iteration_rows(sql, &iteration);
	for (const GqlRepeatedPath *at = repeat; at->parent != NULL; at = at->parent)
	{
		/* The enclosing iteration is the first whose child list reaches this ordinal. */
		appendStringInfo(sql, " CROSS JOIN LATERAL (SELECT pg_catalog.min(ends.pos) AS n"
						 " FROM pg_catalog.generate_subscripts(p.r%d_ends, 1) AS ends(pos)"
						 " WHERE p.r%d_ends[ends.pos] >= %s) AS ancestor%d",
						 at->slot, at->slot, ordinal, at->parent->slot);
		if (ordinal != iteration.index)
			pfree((char *) ordinal);
		ordinal = psprintf("ancestor%d.n", at->parent->slot);
	}
	if (ordinal != iteration.index)
		pfree((char *) ordinal);
	foreach(cell, repeat->deferred_filter_bindings)
	{
		int			index = lfirst_int(cell);
		const GqlBinding *binding = &bindings->entities[index];

		appendStringInfo(sql, " LEFT JOIN %s AS g%d ON g%d.id OPERATOR(gql.=) p.g%d_ids[",
						 binding->node ? nodes : edges, index, index, index);
		if (binding->owner == repeat)
			appendStringInfoString(sql, "iteration.n]");
		else
			appendStringInfo(sql, "ancestor%d.n]", binding->owner->slot);
	}
	appendStringInfoString(sql, " WHERE ");
	foreach(cell, repeat->deferred_filter_bindings)
		appendStringInfo(sql, "g%d.id IS NULL OR ", lfirst_int(cell));
	appendStringInfoChar(sql, '(');
	foreach(cell, repeat->deferred_filters)
	{
		if (cell != list_head(repeat->deferred_filters))
			appendStringInfoString(sql, " AND ");
		emit_iteration_predicate(sql, query, plan, graphid, &iteration, lfirst(cell), edges);
	}
	appendStringInfoString(sql, ") IS NOT TRUE)");
}

typedef struct GqlWalkWitnessBounds
{
	int			length_offset;
	int			slice_counts[2]; /* Bounded lengths/edge lists and node lists. */
} GqlWalkWitnessBounds;

typedef struct GqlWalkHistory
{
	int64		length_cut;
	int			slice_states;
	int			node_ids;
	int			edge_ids;
	const GqlQuery *query;
	unsigned int available;
	GqlWalkWitnessBounds witnesses[GQL_QUERY_MAX_PATTERNS];
} GqlWalkHistory;

static void
multiply_walk_states(GqlWalkHistory *history, int64 factor)
{
	history->slice_states = Min(history->slice_states * factor, GQL_QUERY_MAX_WORK + 1);
}

static void
regular_id_prefix(const GqlExpr *expr, bool nodes, int items, GqlWalkHistory *history)
{
	if (expr->subpath == NULL)
		history->length_cut = Max(history->length_cut, (int64) items + !nodes);
	else
		multiply_walk_states(history, items + 2);
}

static bool
regular_slice_qualifier(const GqlExpr *expr, const GqlTest *test, const GqlQueryPlan *plan,
						GqlWalkHistory *history)
{
	if (!gql_is_path_metadata(expr) || test->right_expr != NULL)
		return false;
	if (test->argument == 0 || plan->nulls[test->argument - 1] == 'n' ||
		(expr->kind != GQL_EXPR_NODE_IDS && expr->subpath->first_node == expr->subpath->last_node))
		return true;
	if (expr->kind == GQL_EXPR_PATH_LENGTH)
		multiply_walk_states(history, Max((int64) DatumGetInt32(plan->values[test->argument - 1]) + 2, 1));
	else
	{
		ArrayType  *ids = DatumGetArrayTypeP(plan->values[test->argument - 1]);

		/* A matched prefix of the constant list or a permanent mismatch. */
		regular_id_prefix(expr, expr->kind == GQL_EXPR_NODE_IDS,
						  ArrayGetNItems(ARR_NDIM(ids), ARR_DIMS(ids)), history);
	}
	return true;
}

static int
path_length_upper_bound(const GqlPattern *pattern, int first, int last)
{
	int			hops = 0;

	for (int i = first; i < last; i++)
	{
		const GqlRepeatedPath *repeat = pattern->repeats[i];
		int			upper = repeat == NULL ? pattern->edges[i].max_hops : repeat->max_repeats;

		if (upper == 0)
			continue;
		if (upper == GQL_UNBOUNDED || (repeat != NULL && repeat->unbounded_body))
			return GQL_UNBOUNDED;
		hops += repeat == NULL ? upper : upper * repeat->bounded_body_hops;
	}
	return hops;
}

static bool
regular_local_path(const GqlExpr *expr, const GqlPattern *pattern, const GqlRepeatedPath *repeat)
{
	return expr->iteration_path ? expr->repeat == repeat : expr->path == pattern;
}

static void
regular_length_pair(const GqlExpr **operands, const bool *local, const int *upper, GqlWalkHistory *history)
{
	for (int i = 0; i < 2; i++)
	{
		/* All larger counts are equivalent in comparisons to the bounded side. */
		int			cut = upper[i] == GQL_UNBOUNDED ? upper[1 - i] + 1 : upper[i];

		if (!local[i])
			continue;
		if (operands[i]->subpath == NULL)
			history->length_cut = Max(history->length_cut, cut);
		else
			multiply_walk_states(history, cut + 1);
	}
}

static void
regular_id_pair(const GqlExpr **operands, const bool *local, const int *upper,
				const bool *nodes, GqlWalkHistory *history)
{
	int			items[2];
	int			cap;

	for (int i = 0; i < lengthof(items); i++)
		items[i] = upper[i] == GQL_UNBOUNDED ? PG_INT32_MAX : upper[i] + nodes[i];
	cap = Min(items[0], items[1]);
	for (int i = 0; i < lengthof(items); i++)
	{
		const GqlExpr *expr = operands[i];

		if (!local[i])
			continue;
		if (!local[1 - i] || expr->subpath == NULL)
			regular_id_prefix(expr, nodes[i], cap, history);
		else if (operands[1 - i]->subpath != NULL)
		{
			/* Keep both candidate slices up to cap, plus an overflow state. */
			if (nodes[i])
				history->node_ids += cap;
			else
				history->edge_ids += cap;
			if (items[i] > cap)
				multiply_walk_states(history, 2);
		}
	}
}

static bool
regular_path_pair(const GqlTest *test)
{
	return test->right_expr != NULL &&
		((gql_is_path_metadata(test->left) && gql_is_path_metadata(test->right_expr)) ||
		 (test->left->kind == GQL_EXPR_PATH_IDENTITY && test->right_expr->kind == GQL_EXPR_PATH_IDENTITY));
}

static void
regular_witness_history(GqlWalkWitnessBounds *bounds, const GqlExpr *local, bool local_nodes, bool external_nodes)
{
	/* Beyond this cutoff the whole path can no longer tie the witness's count. */
	if (local->subpath == NULL)
		bounds->length_offset = Max(bounds->length_offset, external_nodes && !local_nodes ? 2 : 1);
	else
		bounds->slice_counts[external_nodes]++;
}

static bool
regular_external_qualifier(const GqlExpr *local, const GqlExpr *external, GqlWalkHistory *history)
{
	for (int i = 0; i < history->query->npatterns; i++)
	{
		GqlWalkWitnessBounds *bounds = &history->witnesses[i];

		if (!(history->available & (1U << i)) || external->path != &history->query->patterns[i])
			continue;
		/* External slices cannot exceed their complete witness's depth. */
		regular_witness_history(bounds, local, local->kind == GQL_EXPR_NODE_IDS,
								external->kind == GQL_EXPR_NODE_IDS);
		if (local->kind == GQL_EXPR_PATH_IDENTITY)
			regular_witness_history(bounds, local, true, true);
		return true;
	}
	return false;
}

static bool
regular_path_qualifier(const GqlTest *test, const GqlPattern *pattern, const GqlRepeatedPath *repeat,
					   GqlWalkHistory *history)
{
	const GqlExpr *operands[] = {test->left, test->right_expr};
	int			first[2];
	int			last[2];
	bool		local[2];
	int			upper[2];

	for (int i = 0; i < lengthof(operands); i++)
	{
		const GqlExpr *expr = operands[i];

		local[i] = regular_local_path(expr, pattern, repeat);
		if (expr->iteration_path && !local[i])
			return false;
		first[i] = expr->subpath == NULL ? 0 : expr->subpath->first_node;
		last[i] = expr->subpath == NULL ? expr->path->nedges : expr->subpath->last_node;
		upper[i] = path_length_upper_bound(expr->path, first[i], last[i]);
	}
	/* External paths are already fixed for the candidate's selection quota. */
	if (!local[0] && !local[1])
		return true;
	if (upper[0] == GQL_UNBOUNDED && upper[1] == GQL_UNBOUNDED)
	{
		const GqlPattern *body = operands[0]->path;
		int			overlap_start = Max(first[0], first[1]);
		int			overlap_end = Min(last[0], last[1]);

		if (!local[0] || !local[1])
			return regular_external_qualifier(operands[local[0] ? 0 : 1], operands[local[0] ? 1 : 0], history);
		if (body != operands[1]->path || overlap_start >= overlap_end)
			return false;
		if (test->left->kind != GQL_EXPR_PATH_LENGTH)
		{
			if (operands[0]->kind != operands[1]->kind ||
				!((first[0] == overlap_start && last[0] == overlap_end) ||
				  (first[1] == overlap_start && last[1] == overlap_end)))
				return false;
			/* The lists agree exactly when the containing span adds no hops. */
			if (first[0] != first[1] || last[0] != last[1])
				multiply_walk_states(history, 2);
			return true;
		}
		/* Shared terms cancel, so only the unmatched lengths need counters. */
		for (int i = 0; i < lengthof(operands); i++)
		{
			int			leading = path_length_upper_bound(body, first[i], overlap_start);
			int			trailing = path_length_upper_bound(body, overlap_end, last[i]);

			upper[i] = leading == GQL_UNBOUNDED || trailing == GQL_UNBOUNDED ?
				GQL_UNBOUNDED : leading + trailing;
		}
		if (upper[0] == GQL_UNBOUNDED && upper[1] == GQL_UNBOUNDED)
			return false;
		for (int i = 0; i < lengthof(operands); i++)
			multiply_walk_states(history, 1 + (upper[i] == GQL_UNBOUNDED ? upper[1 - i] + 1 : upper[i]));
		return true;
	}
	if (test->left->kind == GQL_EXPR_PATH_LENGTH)
		regular_length_pair(operands, local, upper, history);
	else if (test->left->kind == GQL_EXPR_PATH_IDENTITY)
	{
		/* Path identity compares both ID sequences, including traversal direction. */
		regular_id_pair(operands, local, upper, (bool[]) {true, true}, history);
		regular_id_pair(operands, local, upper, (bool[]) {false, false}, history);
	}
	else
	{
		bool		nodes[] = {test->left->kind == GQL_EXPR_NODE_IDS, test->right_expr->kind == GQL_EXPR_NODE_IDS};

		regular_id_pair(operands, local, upper, nodes, history);
	}
	return true;
}

static bool
regular_walk_qualifier(const GqlPredicate *predicate, const GqlPattern *pattern, const GqlBindings *bindings,
					   const GqlQueryPlan *plan, int hop, GqlWalkHistory *history)
{
	const GqlTest *test;
	const GqlExpr *operands[2];

	if (predicate == NULL)
		return true;
	if (predicate->kind != GQL_PREDICATE_TEST)
		return regular_walk_qualifier(predicate->data.operands.left, pattern, bindings, plan, hop,
									  history) &&
			regular_walk_qualifier(predicate->data.operands.right, pattern, bindings, plan, hop,
								   history);
	test = &predicate->data.test;
	if (regular_path_pair(test))
		return regular_path_qualifier(test, pattern, NULL, history);
	operands[0] = test->left;
	operands[1] = test->right_expr;
	for (int i = 0; i < lengthof(operands) && operands[i] != NULL; i++)
	{
		const GqlExpr *expr = operands[i];

		if (expr->path == NULL)
		{
			if (expr->binding < 0 ||
				(expr->binding != hop && bindings->entities[expr->binding].scope != GQL_BIND_SINGLETON))
				return false;
			continue;
		}
		if (expr->iteration_path || test->right_expr != NULL || !gql_is_path_metadata(expr))
			return false;
		if (expr->path != pattern)
			continue;
		if (expr->subpath != NULL)
			return regular_slice_qualifier(expr, test, plan, history);
		if (test->argument == 0 || plan->nulls[test->argument - 1] == 'n')
			continue;
		if (expr->kind == GQL_EXPR_PATH_LENGTH)
			history->length_cut = Max(history->length_cut, (int64) DatumGetInt32(plan->values[test->argument - 1]) + 1);
		else
		{
			ArrayType  *ids = DatumGetArrayTypeP(plan->values[test->argument - 1]);
			int			items = ArrayGetNItems(ARR_NDIM(ids), ARR_DIMS(ids));

			regular_id_prefix(expr, expr->kind == GQL_EXPR_NODE_IDS, items, history);
		}
	}
	return true;
}

static bool
regular_iteration_qualifier(const GqlPredicate *predicate, const GqlBindings *bindings,
							const GqlRepeatedPath *repeat, const GqlQueryPlan *plan, int hop,
							GqlWalkHistory *history)
{
	const GqlTest *test;
	const GqlExpr *operands[2];

	if (predicate == NULL)
		return true;
	if (predicate->kind != GQL_PREDICATE_TEST)
		return regular_iteration_qualifier(predicate->data.operands.left, bindings, repeat, plan,
										   hop, history) &&
			regular_iteration_qualifier(predicate->data.operands.right, bindings, repeat, plan,
										hop, history);
	test = &predicate->data.test;
	if (regular_path_pair(test))
		return regular_path_qualifier(test, repeat->pattern, repeat, history);
	operands[0] = test->left;
	operands[1] = test->right_expr;
	for (int i = 0; i < lengthof(operands) && operands[i] != NULL; i++)
	{
		const GqlExpr *expr = operands[i];
		const GqlBinding *binding;

		if (expr->iteration_path && expr->repeat == repeat)
			return regular_slice_qualifier(expr, test, plan, history);
		if (expr->path != NULL && !expr->iteration_path)
			return regular_walk_qualifier(predicate, repeat->pattern, bindings, plan, hop, history);
		if (expr->path != NULL || expr->binding < 0)
			return false;
		binding = &bindings->entities[expr->binding];
		if (expr->binding != hop && binding->scope != GQL_BIND_SINGLETON &&
			(binding->scope != GQL_BIND_REPEATED_BODY || binding->owner != repeat))
			return false;
	}
	return true;
}

static bool
regular_iteration_registers(const GqlRepeatedPath *repeat, const GqlBindings *bindings,
							const GqlQueryPlan *plan, Bitmapset **registers,
							int *hop_sets, GqlWalkHistory *history)
{
	List	   *filters[] = {repeat->filters, repeat->deferred_filters};
	Bitmapset  *tested_hops = NULL;

	for (int i = 0; i < lengthof(filters); i++)
	{
		ListCell   *cell;

		foreach(cell, filters[i])
		{
			const GqlIterationFilter *filter = lfirst(cell);
			const GqlEdgePattern *hop = filter->edge_term < 0 ? NULL : &repeat->body.edges[filter->edge_term];

			if (!regular_iteration_qualifier(filter->predicate, bindings, repeat, plan,
											 hop == NULL ? -1 : hop->binding, history))
				return false;
			if (hop != NULL)
			{
				if (hop->quantified)
					tested_hops = bms_add_member(tested_hops, filter->edge_term);
				else if (hop->name != NULL)
					*registers = bms_add_member(*registers, hop->binding);
			}
		}
	}
	*hop_sets += bms_num_members(tested_hops);
	bms_free(tested_hops);
	for (int i = 0; i < lengthof(filters); i++)
	{
		ListCell   *cell;

		foreach(cell, i == 0 ? repeat->filter_bindings : repeat->deferred_filter_bindings)
			*registers = bms_add_member(*registers, lfirst_int(cell));
	}
	return true;
}

static int
regular_walk_control_states(const GqlPattern *pattern, const GqlBindings *bindings, Bitmapset **seen,
							Bitmapset **registers, int *hop_sets, const GqlQueryPlan *plan,
							GqlWalkHistory *history, bool repeated)
{
	int			states = 1;

	for (int i = 0; i <= pattern->nedges; i++)
	{
		const GqlNodePattern *node = &pattern->nodes[i];
		const GqlRepeatedPath *repeat;
		const GqlEdgePattern *edge;

		if (predicate_has_other_variable(node->predicate, bindings, node->binding))
			return 0;
		if (repeated)
		{
			if (bms_is_member(node->binding, *seen))
				*registers = bms_add_member(*registers, node->binding);
			*seen = bms_add_member(*seen, node->binding);
		}
		if (i == pattern->nedges)
			break;
		repeat = pattern->repeats[i];
		if (repeat != NULL)
		{
			int			body;
			int			reps = repeat->max_repeats == GQL_UNBOUNDED ? repeat->min_repeats : repeat->max_repeats;

			if (!regular_iteration_registers(repeat, bindings, plan, registers, hop_sets, history))
				return 0;
			body = regular_walk_control_states(&repeat->body, bindings, seen, registers, hop_sets,
											   plan, history, true);
			if (body == 0)
				return 0;
			states = Min((int64) states + (reps + 1) * (int64) body, GQL_QUERY_MAX_WORK + 1);
			continue;
		}
		edge = &pattern->edges[i];
		if (!regular_walk_qualifier(edge->deferred_predicate, pattern, bindings, plan, edge->binding,
									history) ||
			!regular_walk_qualifier(edge->predicate, pattern, bindings, plan, edge->binding,
									history))
			return 0;
		if (repeated)
		{
			if (bms_is_member(edge->binding, *seen))
				*registers = bms_add_member(*registers, edge->binding);
			*seen = bms_add_member(*seen, edge->binding);
		}
		states = Min(states + 1 + (edge->max_hops == GQL_UNBOUNDED ? edge->min_hops : edge->max_hops),
					 GQL_QUERY_MAX_WORK + 1);
	}
	return states;
}

static void
count_walk_mode_ranges(const GqlPattern *pattern, int *trails, int *node_modes, int *simple)
{
	ListCell   *cell;

	foreach(cell, pattern->local_modes)
	{
		const GqlPathModeRange *range = lfirst(cell);

		if (range->mode == GQL_PATH_TRAIL)
			(*trails)++;
		else
		{
			(*node_modes)++;
			*simple += range->mode == GQL_PATH_SIMPLE;
		}
	}
}

static bool
emit_regular_walk_limit(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
						const GqlBindings *bindings, const GqlPattern *pattern, const char *nodes, const char *edges,
						unsigned int available)
{
	Bitmapset  *seen = NULL;
	Bitmapset  *registers = NULL;
	GqlWalkHistory history = {
		.length_cut = pattern->has_outer_node ? 0 : 1,
		.slice_states = 1,
		.query = query,
		.available = available & query->path_dependencies[query->active_pattern]
	};
	int			hop_sets = 0;
	int64		quota = pattern->selector == GQL_SELECT_COUNTED_GROUPS ? pattern->selector_count :
		Max(1, gql_selector_path_limit(pattern->selector, pattern->selector_count));
	int			states = regular_walk_control_states(pattern, bindings, &seen, &registers, &hop_sets,
													  plan, &history, false);
	bool		empty = (pattern->selector == GQL_SELECT_COUNTED_GROUPS && pattern->selector_count == 0) ||
		gql_selector_path_limit(pattern->selector, pattern->selector_count) == 0;
	List	   *deferred = query->npatterns == 1 ? query->deferred_pattern_filters :
		query->path_filters[query->active_pattern];
	ListCell   *cell;

	bms_free(seen);
	foreach(cell, deferred)
		if (!regular_walk_qualifier(lfirst(cell), pattern, bindings, plan, -1, &history))
			break;
	if (states == 0 || cell != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("unbounded segmented GQL WALK cannot qualify this inline predicate"),
				 errhint("Use a reuse restriction for this pattern or move eligible filters to the clause WHERE."),
				 internalerrquery(query->source)));
	if (empty)
		appendStringInfoString(sql, "walk_limit AS (SELECT 0 AS hops), ");
	else
	{
		int			arg = bind_value(plan, INT8OID, Int64GetDatum(quota), false);
		int			cut = bind_value(plan, INT8OID, Int64GetDatum(history.length_cut), false);
		int			edge_sets = hop_sets;
		int			node_modes = 0;
		int			simple = 0;
		int			node_registers = 0;
		int			edge_registers = 0;
		int			member = -1;

		count_walk_mode_ranges(pattern, &edge_sets, &node_modes, &simple);
		foreach(cell, pattern->repeat_scopes)
		{
			const GqlRepeatedPath *repeat = lfirst(cell);

			count_walk_mode_ranges(&repeat->body, &edge_sets, &node_modes, &simple);
		}
		while ((member = bms_next_member(registers, member)) >= 0)
			if (bindings->entities[member].node)
				node_registers++;
			else
				edge_registers++;

		/*
		 * Pump only beyond the last length test boundary, between equal
		 * vertex, control, local visited-set and repeated-register states.
		 * SIMPLE also remembers the start and whether it has closed.
		 * Each qualified repeated hop term remembers its edge set until
		 * the iteration ends. Its universal test ignores order and counts.
		 * Local slices retain saturated lengths, fixed-list prefix-match
		 * states or bounded candidate ID sequences and reset per invocation.
		 * Outer singleton slots are acyclic and survive the cut. Repeating
		 * the shortening bounds the kth distinct length by k product sizes.
		 */
		appendStringInfo(sql, "walk_limit AS (SELECT LEAST(%d, sizes.n * %d * $%d",
						 GQL_QUERY_MAX_WORK + 1, states, arg);
		if (history.slice_states != 1)
			appendStringInfo(sql, " * %d", history.slice_states);
		/* Reaching the saturation depth necessarily exhausts the state budget. */
		if (edge_sets != 0 || node_modes != 0)
		{
			appendStringInfo(sql, " * pg_catalog.power(2::pg_catalog.numeric,"
							 " LEAST(%d, %d * (sizes.n + 1)",
							 pg_leftmost_one_pos32(GQL_QUERY_MAX_WORK) + 1, node_modes);
			if (edge_sets != 0)
				appendStringInfo(sql, " + %d * (sizes.e + 1)", edge_sets);
			appendStringInfoString(sql, ")::pg_catalog.int4)");
		}
		if (simple != 0)
			appendStringInfo(sql, " * pg_catalog.power(2 * sizes.n + 1, %d)", simple);
		/* ID slots include an absent value; larger powers already exceed max_states. */
		if (node_registers != 0 || history.node_ids != 0)
			appendStringInfo(sql, " * pg_catalog.power(sizes.n + 1, %d)",
							 Min(pg_leftmost_one_pos32(GQL_QUERY_MAX_WORK) + 1, node_registers + history.node_ids));
		if (edge_registers != 0 || history.edge_ids != 0)
			appendStringInfo(sql, " * pg_catalog.power(sizes.e + 1, %d)",
							 Min(pg_leftmost_one_pos32(GQL_QUERY_MAX_WORK) + 1, edge_registers + history.edge_ids));
		for (int i = 0; i < query->npatterns; i++)
			for (int kind = 0; kind < lengthof(history.witnesses[i].slice_counts); kind++)
			{
				int			count = history.witnesses[i].slice_counts[kind];

				/* One state per count or matching prefix, plus overflow or mismatch. */
				if (count != 0)
					appendStringInfo(sql, " * pg_catalog.power(wb%d.hops + %d, %d)", i, kind + 2, count);
			}
		appendStringInfo(sql, " + GREATEST($%d", cut);
		for (int i = 0; i < query->npatterns; i++)
			if (history.witnesses[i].length_offset != 0)
				appendStringInfo(sql, ", wb%d.hops + %d", i, history.witnesses[i].length_offset);
		appendStringInfoString(sql, ")) AS hops FROM (SELECT pg_catalog.count(id)::pg_catalog.numeric AS n");
		if (edge_sets != 0 || edge_registers != 0 || history.edge_ids != 0)
			appendStringInfo(sql, ", (SELECT pg_catalog.count(id)::pg_catalog.numeric FROM %s) AS e", edges);
		appendStringInfo(sql, " FROM %s) AS sizes", nodes);
		for (int i = 0; i < query->npatterns; i++)
		{
			const GqlWalkWitnessBounds *bounds = &history.witnesses[i];

			if (bounds->length_offset != 0 || bounds->slice_counts[0] != 0 || bounds->slice_counts[1] != 0)
				appendStringInfo(sql, " CROSS JOIN witness_bound%d AS wb%d", i, i);
		}
		appendStringInfoString(sql, "), ");
	}
	bms_free(registers);
	return empty;
}

typedef struct GqlSegmentContext
{
	GqlQuery   *query;
	GqlQueryPlan *plan;
	const GqlBindings *bindings;
	const char *graph;
	const char *nodes;
	const char *edges;
	Oid			graphid;
	bool		node_properties;
	bool		node_labels;
	bool		fixed_columns;
} GqlSegmentContext;

static bool
plain_fixed_component(const GqlQuery *query, const GqlPattern *pattern)
{
	if (query->npatterns < 2 || query->mutation != GQL_MUTATION_NONE ||
		query->deferred_pattern_filters != NIL || pattern->nedges == 0 ||
		pattern->repeat_scopes != NIL || pattern->subpaths != NIL ||
		pattern->local_modes != NIL || pattern->selector != GQL_SELECT_ALL_PATHS)
		return false;
	for (int i = 0; i < pattern->nedges; i++)
		if (pattern->edges[i].quantified || pattern->edges[i].deferred_predicate != NULL)
			return false;
	return true;
}

static void
segment_boundary_columns(const GqlBindings *bindings, const GqlNodePattern *node,
						 bool *properties, bool *labels)
{
	const GqlBinding *binding = &bindings->entities[node->binding];

	*properties |= binding->properties || predicate_reads(node->predicate, GQL_EXPR_PROPERTY);
	*labels |= binding->labels || has_label_filter(&node->labels) ||
		predicate_reads(node->predicate, GQL_EXPR_LABELED);
}

typedef struct GqlSegmentPosition
{
	const struct GqlSegmentPosition *parent;
	const GqlPattern *scope;
	const GqlIteration *iteration;
	int			index;
} GqlSegmentPosition;

static int
emit_segment_transitions(StringInfo sql, const GqlSegmentContext *ctx, const GqlPattern *scope,
						 const GqlRepeatedPath *owner, const GqlSegmentPosition *parent, int term)
{
	const GqlBinding *bindings = ctx->bindings->entities;
	char	   *ordinal = owner == NULL ? NULL : psprintf("p.iterations[%d] + 1", owner->slot);
	const GqlIteration iteration = {owner, "p", ordinal, true};

	for (int i = 0; i < scope->nedges; i++)
	{
		const GqlRepeatedPath *repeat = scope->repeats[i];
		const GqlNodePattern *end = &scope->nodes[i + 1];
		const GqlSegmentPosition position = {parent, scope, owner == NULL ? NULL : &iteration, i};
		int			after = repeat == NULL ? term + 1 : repeat->after;
		bool		last = owner != NULL && i == scope->nedges - 1;
		int			slot = owner == NULL ? 0 : owner->slot;
		int			to = last ? owner->entry : after;

		if (term != 0)
			appendStringInfoString(sql, " UNION ALL ");
		if (repeat == NULL)
		{
			const GqlEdgePattern *edge = &scope->edges[i];
			GqlEdgePattern reversed;
			bool		properties = ctx->node_properties;
			bool		labels = ctx->node_labels;

			if (ctx->fixed_columns)
			{
				/* A fixed hop replaces the boundary before the next advance. */
				properties = labels = false;
				segment_boundary_columns(ctx->bindings, end, &properties, &labels);
			}
			if (ctx->plan->reverse_cycle)
			{
				Assert(owner == NULL && scope->nedges == 2);
				/* Both ends bind the same node; only the edges change order. */
				reversed = scope->edges[1 - i];
				reversed.direction = reverse_edge_direction(reversed.direction);
				edge = &reversed;
			}
			emit_segment_hop(sql, ctx->query, ctx->plan, edge, &bindings[edge->binding],
							 ctx->graph, ctx->nodes, ctx->edges, ctx->graphid, term,
							 properties, labels);
			for (const GqlSegmentPosition *at = &position; at != NULL; at = at->parent)
				emit_segment_local_modes(sql, ctx->query, at->scope, at->index, edge->binding, at->iteration);
			appendStringInfoString(sql, " UNION ALL ");
			emit_segment_advance(sql, ctx->query, ctx->plan, ctx->graphid, end, &bindings[end->binding],
								 term, to, edge->min_hops, slot, last ? slot : 0, 0);
		}
		else
		{
			const GqlNodePattern *start = &repeat->body.nodes[0];
			char	   *count = owner == NULL ? psprintf("p.iterations[%d]", repeat->slot) :
				psprintf("(p.iterations[%d] - COALESCE(p.r%d_ends[p.iterations[%d]], 0))",
						 repeat->slot, repeat->slot, slot);

			Assert(term == repeat->entry);
			/* Exiting a child closes its invocation, even if it made no iterations. */
			emit_segment_advance(sql, ctx->query, ctx->plan, ctx->graphid, end, &bindings[end->binding],
								 term, to, 0, slot, last ? slot : 0, owner != NULL ? repeat->slot : 0);
			appendStringInfo(sql, " AND %s >= %d", count, repeat->min_repeats);
			if (last && owner->filters != NIL)
				emit_iteration_filter(sql, ctx->query, ctx->plan, ctx->bindings, &iteration,
									  ctx->graphid, ctx->nodes, ctx->edges);
			appendStringInfoString(sql, " UNION ALL ");
			emit_segment_advance(sql, ctx->query, ctx->plan, ctx->graphid, start, &bindings[start->binding],
								 term, term + 1, 0, repeat->slot, 0, 0);
			if (repeat->max_repeats != GQL_UNBOUNDED)
				appendStringInfo(sql, " AND %s < %d", count, repeat->max_repeats);
			pfree(count);
			emit_segment_transitions(sql, ctx, &repeat->body, repeat, &position, term + 1);
		}
		if (repeat == NULL && last && owner->filters != NIL)
			emit_iteration_filter(sql, ctx->query, ctx->plan, ctx->bindings, &iteration,
								  ctx->graphid, ctx->nodes, ctx->edges);
		term = after;
	}
	if (ordinal != NULL)
		pfree(ordinal);
	return term;
}

static void
segment_node_columns(GqlSegmentContext *ctx, const GqlPattern *scope)
{
	for (int i = 0; i <= scope->nedges; i++)
		segment_boundary_columns(ctx->bindings, &scope->nodes[i], &ctx->node_properties, &ctx->node_labels);
}

static int
emit_segmented_states(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const GqlBindings *bindings,
					  const char *graph, Oid graphid, int nmatched, unsigned int available)
{
	const GqlPattern *pattern = &query->patterns[query->active_pattern];
	const GqlNodePattern *start = &pattern->nodes[0];
	unsigned int mask = 1U << query->active_pattern;
	const char *nodes = quote_qualified_identifier(graph, "nodes");
	const char *edges = quote_qualified_identifier(graph, "edges");
	GqlSegmentContext ctx = {query, plan, bindings, graph, nodes, edges, graphid, false, false,
		plain_fixed_component(query, pattern)};
	bool		track_outer_depths = pattern->local_modes != NIL || pattern->subpaths != NIL;
	bool		node_ids = query->need_node_ids || pattern->subpaths != NIL ||
		pattern->path_mode == GQL_PATH_SIMPLE || pattern->path_mode == GQL_PATH_ACYCLIC ||
		local_modes_need_node_ids(pattern);
	bool		empty = false;
	int			nrepeats = list_length(pattern->repeat_scopes);
	int			term;
	ListCell   *cell;

	for (int i = 0; i < pattern->nedges; i++)
		track_outer_depths |= pattern->edges[i].deferred_predicate != NULL;
	if (ctx.fixed_columns)
		segment_boundary_columns(bindings, start, &ctx.node_properties, &ctx.node_labels);
	else
		segment_node_columns(&ctx, pattern);
	foreach(cell, pattern->repeat_scopes)
	{
		const GqlRepeatedPath *repeat = lfirst(cell);

		node_ids |= repeat->body.subpaths != NIL || local_modes_need_node_ids(&repeat->body);
		segment_node_columns(&ctx, &repeat->body);
	}
	appendStringInfoString(sql, "WITH RECURSIVE ");
	if (pattern->regular_unbounded_walk)
		empty = emit_regular_walk_limit(sql, query, plan, bindings, pattern, nodes, edges, available);
	appendStringInfo(sql, "paths AS (SELECT 0 AS term, 0 AS hops, 0 AS depth,"
					 " g0.id AS start_id, g0.id AS end_id, %s AS end_properties, %s AS end_labels,"
					 " ARRAY[]::gql.graphid[] AS edge_ids",
					 ctx.node_properties ? "g0.properties" : "NULL::pg_catalog.jsonb",
					 ctx.node_labels ? "g0.labels" : "NULL::pg_catalog.text[] COLLATE pg_catalog.\"C\"");
	if (node_ids)
		appendStringInfoString(sql, ", ARRAY[g0.id] AS node_ids");
	if (track_outer_depths)
		appendStringInfoString(sql, ", ARRAY[0] AS outer_depths");
	if (nrepeats != 0)
		appendStringInfo(sql, ", pg_catalog.array_fill(0, ARRAY[%d]) AS iterations", nrepeats);
	foreach(cell, pattern->repeat_scopes)
	{
		const GqlRepeatedPath *repeat = lfirst(cell);

		appendStringInfo(sql, ", ARRAY[]::pg_catalog.int4[] AS r%d_depths", repeat->slot);
		if (repeat->parent != NULL)
			appendStringInfo(sql, ", ARRAY[]::pg_catalog.int4[] AS r%d_ends", repeat->slot);
	}
	emit_segment_bindings(sql, bindings, nmatched, true, start->binding, mask);
	appendStringInfo(sql, " FROM %s AS g0 WHERE %s", nodes, empty ? "false" : "true");
	if (has_node_filter(start))
	{
		appendStringInfoString(sql, " AND ");
		emit_node_filter(sql, query, plan, graphid, start, 0,
						 bind_label_filter(plan, &start->labels, true), -1);
	}
	if (query->where != NULL && query->npatterns == 1)
		emit_predicate_conjuncts(sql, query, plan, query->where, graphid, GQL_SCOPE_START, false);
	if (pattern->nedges == 0)
	{
		appendStringInfoChar(sql, ')');
		return 0;
	}

	/* A hop extends the history; advancing a term consumes no edge or node. */
	appendStringInfoString(sql, " UNION ALL SELECT t.term,"
						   " CASE WHEN t.advance THEN 0 ELSE p.hops + 1 END,"
						   " p.depth + (NOT t.advance)::pg_catalog.int4, p.start_id, t.next_id,"
						   " t.node_properties, t.node_labels,"
						   " CASE WHEN t.advance THEN p.edge_ids ELSE pg_catalog.array_append(p.edge_ids, t.edge_id) END");
	if (node_ids)
		appendStringInfoString(sql, ", CASE WHEN t.advance THEN p.node_ids ELSE pg_catalog.array_append(p.node_ids, t.next_id) END");
	if (track_outer_depths)
		appendStringInfoString(sql, ", CASE WHEN t.record = 0 THEN pg_catalog.array_append(p.outer_depths, p.depth)"
							   " ELSE p.outer_depths END");
	if (nrepeats != 0)
	{
		appendStringInfoString(sql, ", CASE WHEN t.finish = 0 THEN p.iterations ELSE ARRAY[");
		for (int slot = 1; slot <= nrepeats; slot++)
			appendStringInfo(sql, "%sp.iterations[%d] + (t.finish = %d)::pg_catalog.int4",
							 slot == 1 ? "" : ", ", slot, slot);
		appendStringInfoString(sql, "] END");
	}
	/* Record the entry and every body-term boundary, including zero-hop advances. */
	foreach(cell, pattern->repeat_scopes)
	{
		const GqlRepeatedPath *repeat = lfirst(cell);
		int			slot = repeat->slot;

		appendStringInfo(sql, ", CASE WHEN t.record = %d"
						 " THEN pg_catalog.array_append(p.r%d_depths, p.depth) ELSE p.r%d_depths END",
						 slot, slot, slot);
		if (repeat->parent != NULL)
			appendStringInfo(sql, ", CASE WHEN t.repeat_exit = %d"
							 " THEN pg_catalog.array_append(p.r%d_ends, p.iterations[%d]) ELSE p.r%d_ends END",
							 slot, slot, slot, slot);
	}
	emit_segment_bindings(sql, bindings, nmatched, false, start->binding, mask);
	appendStringInfoString(sql, " FROM paths AS p CROSS JOIN LATERAL (");
	term = emit_segment_transitions(sql, &ctx, pattern, NULL, NULL, 0);
	appendStringInfoString(sql, ") AS t(next_id, node_properties, node_labels, edge_id,"
						   " edge_properties, edge_label, edge_source, edge_target, advance, binding, term, record, finish, repeat_exit))");
	return term;
}

static void
emit_segmented_path_complete(StringInfo sql, const GqlPattern *pattern, int term)
{
	appendStringInfo(sql, "p.term = %d%s", term, pattern->has_outer_node ? "" : " AND p.depth > 0");
}

static void
emit_segmented_match_test(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const GqlBindings *bindings,
						  const char *graph, Oid graphid, int term)
{
	const GqlPattern *pattern = &query->patterns[query->active_pattern];
	const char *nodes = quote_qualified_identifier(graph, "nodes");
	const char *edges = quote_qualified_identifier(graph, "edges");
	ListCell   *cell;

	appendStringInfoString(sql, "CASE WHEN ");
	emit_segmented_path_complete(sql, pattern, term);
	appendStringInfoString(sql, " THEN (true");
	emit_deferred_pattern_filters(sql, query, plan, graphid);
	foreach(cell, pattern->repeat_scopes)
	{
		const GqlRepeatedPath *repeat = lfirst(cell);

		if (repeat->deferred_filters != NIL)
			emit_deferred_iteration_filter(sql, query, plan, bindings, repeat, graphid, nodes, edges);
	}
	appendStringInfoString(sql, ") ELSE false END");
}

static void
emit_segmented_paths(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const GqlBindings *bindings,
					 const char *graph, Oid graphid, int nmatched)
{
	int			term = emit_segmented_states(sql, query, plan, bindings, graph, graphid, nmatched, 0);

	appendStringInfoString(sql, ", candidates AS (SELECT p.*, ");
	emit_segmented_match_test(sql, query, plan, bindings, graph, graphid, term);
	appendStringInfoString(sql, " AS matched FROM paths AS p) ");
}

static void
emit_segmented_qualification(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
							 Oid graphid, bool separate_where)
{
	appendStringInfoString(sql, separate_where ? "p.matched, " : "p.matched AND ");
	if (query->where != NULL)
	{
		appendStringInfoString(sql, "CASE WHEN p.matched THEN ");
		emit_predicate(sql, query, plan, query->where, graphid, true, -1);
		appendStringInfoString(sql, " END");
	}
	else
		appendStringInfoString(sql, "true");
}

static void
emit_framed_group_key(StringInfo sql, const GqlRepeatedPath *repeat, const GqlSubpath *subpath,
					  int binding, int hop)
{
	appendStringInfoString(sql, " OPERATOR(pg_catalog.||) (SELECT pg_catalog.array_prepend("
						 " (pg_catalog.cardinality(f.ids)::pg_catalog.int8 + 1)::gql.graphid, f.ids) FROM (SELECT ");
	emit_nested_group_ids(sql, repeat, subpath, binding, hop, NIL, "p");
	appendStringInfoString(sql, " AS ids OFFSET 0) AS f)");
}

static void
emit_segmented_match_key(StringInfo sql, const GqlPattern *pattern, const GqlBindings *bindings,
						 int nmatched, bool include_pair, unsigned int mask, bool reverse_cycle)
{
	bool		have_key_binding = false;
	ListCell   *cell;

	/* Reads sort by endpoint pair and depth separately; INSERT needs a self-contained key. */
	appendStringInfoString(sql, include_pair ?
						   "ARRAY[p.start_id, p.end_id] OPERATOR(pg_catalog.||)"
						   " pg_catalog.array_append(p.edge_ids, NULL::gql.graphid)" :
						   reverse_cycle ? "pg_catalog.array_reverse(p.edge_ids)" : "p.edge_ids");
	for (int i = 0; i < nmatched; i++)
	{
		if (bindings->entities[i].name == NULL || bindings->entities[i].scope != GQL_BIND_SINGLETON ||
			!(bindings->entities[i].patterns & mask))
			continue;
		appendStringInfo(sql, "%sp.g%d_id", have_key_binding ? ", " : " OPERATOR(pg_catalog.||) ARRAY[", i);
		have_key_binding = true;
	}
	if (have_key_binding)
		appendStringInfoChar(sql, ']');
	/* Graph IDs are non-null, so delimiters distinguish even adjacent empty groups. */
	for (int i = 0; i < nmatched; i++)
	{
		const GqlBinding *binding = &bindings->entities[i];

		if (binding->name != NULL && binding->scope != GQL_BIND_SINGLETON && (binding->patterns & mask))
		{
			if (binding->owner != NULL && binding->owner->parent != NULL)
			{
				emit_framed_group_key(sql, binding->owner, NULL, i,
									  binding->scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE ? binding->body_term : -1);
				continue;
			}
			/* Repeated edge lists contain nulls of their own, so frame their whole length. */
			if (binding->scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE)
				appendStringInfo(sql, " OPERATOR(pg_catalog.||) ARRAY[(pg_catalog.cardinality(p.g%d_ids)"
								 "::pg_catalog.int8 + 1)::gql.graphid]", i);
			appendStringInfo(sql, " OPERATOR(pg_catalog.||) pg_catalog.array_append(p.g%d_ids, NULL::gql.graphid)", i);
		}
	}
	foreach(cell, pattern->subpaths)
	{
		const GqlSubpath *subpath = lfirst(cell);

		/* Compare path values, not offsets: a repeated slice may bind the same value. */
		appendStringInfoString(sql, " OPERATOR(pg_catalog.||) pg_catalog.array_append(");
		emit_path_slice(sql, subpath, true, "p");
		appendStringInfoString(sql, ", NULL::gql.graphid) OPERATOR(pg_catalog.||) pg_catalog.array_append(");
		emit_path_slice(sql, subpath, false, "p");
		appendStringInfoString(sql, ", NULL::gql.graphid)");
	}
	foreach(cell, pattern->repeat_scopes)
	{
		const GqlRepeatedPath *repeat = lfirst(cell);
		ListCell   *subpath;

		foreach(subpath, repeat->body.subpaths)
			emit_framed_group_key(sql, repeat, lfirst(subpath), -1, -1);
	}
}

static void
emit_path_match_order(StringInfo sql, GqlQuery *query, const GqlQueryPlan *plan,
					  const GqlBindings *bindings, int nmatched)
{
	appendStringInfoString(sql, ", p.start_id, p.end_id, p.depth");
	if (gql_segmented_path(query))
	{
		appendStringInfoString(sql, ", CASE WHEN p.matched THEN ");
		emit_segmented_match_key(sql, &query->patterns[0], bindings, nmatched, false, 1U, plan->reverse_cycle);
		appendStringInfoString(sql, " END");
	}
}

static void
emit_composed_bindings(StringInfo sql, const GqlBindings *bindings, unsigned int selected,
					  unsigned int local)
{
	for (int i = 0; i < bindings->count; i++)
	{
		const GqlBinding *binding = &bindings->entities[i];
		int			owner = pg_rightmost_one_pos32(binding->patterns);

		if (binding->name == NULL || (binding->patterns & local) || !(selected & (1U << owner)))
			continue;
		if (binding->scope != GQL_BIND_SINGLETON)
			appendStringInfo(sql, ", s%d.g%d_ids", owner, i);
		else
		{
			appendStringInfo(sql, ", s%d.g%d_id", owner, i);
			if (binding->properties)
				appendStringInfo(sql, ", s%d.g%d_properties", owner, i);
			if (binding->labels)
				appendStringInfo(sql, ", s%d.g%d_%s", owner, i, binding->node ? "labels" : "label");
			if (binding->endpoints)
				appendStringInfo(sql, ", s%d.g%d_source, s%d.g%d_target", owner, i, owner, i);
		}
	}
}

static int
next_path_in_dependency_order(const GqlQuery *query, unsigned int selected, unsigned int deferred)
{
	for (int i = 0; i < query->npatterns; i++)
		if (!(selected & (1U << i)) &&
			((deferred & (1U << i)) || (query->path_dependencies[i] & ~selected) == 0))
			return i;
	ereport(ERROR,
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
			 errmsg("GQL path predicates have a circular dependency"),
			 errhint("Move a cross-path condition to the MATCH WHERE clause to evaluate it after selection."),
			 internalerrquery(query->source)));
	pg_unreachable();
}

static unsigned int
deferred_path_checks(const GqlQuery *query)
{
	unsigned int required = 0;
	unsigned int expanded;
	unsigned int dependent = 0;

	for (int i = 0; i < query->npatterns; i++)
	{
		if (query->patterns[i].selector != GQL_SELECT_ALL_PATHS)
			required |= 1U << i;
		if (query->path_dependencies[i] != 0)
			dependent |= 1U << i;
	}
	/* Only ranking and its transitive inputs require pre-join qualification. */
	do
	{
		expanded = required;
		for (int i = 0; i < query->npatterns; i++)
			if (required & (1U << i))
				required |= query->path_dependencies[i];
	} while (required != expanded);
	return dependent & ~required;
}

static void
emit_mutation_witness_inputs(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
							 const GqlBindings *bindings)
{
	ListCell   *cell;

	for (int i = 0; i < bindings->count; i++)
	{
		const GqlBinding *binding = &bindings->entities[i];

		if (i != 0)
			appendStringInfoString(sql, ", ");
		if (binding->name != NULL && binding->scope == GQL_BIND_SINGLETON)
			appendStringInfo(sql, "p.g%d_id", i);
		else
			appendStringInfoString(sql, "NULL::gql.graphid");
		appendStringInfo(sql, " AS c%d", i + 1);
	}
	foreach(cell, plan->result_inputs)
	{
		GqlExpr    *expr = lfirst(cell);
		GqlExpr    *input = gql_is_vertical_aggregate(expr) ? expr->operand : expr;

		if (!mutation_witness_projection(input))
			continue;
		appendStringInfoString(sql, ", ");
		if (input->horizontal)
			emit_horizontal_input(sql, query, plan, input);
		else
			emit_expression(sql, query, plan, input, true, NULL, -1, false);
		appendStringInfo(sql, " AS w%d", foreach_current_index(cell) + 1);
	}
	foreach(cell, plan->write_witness_inputs)
	{
		GqlExpr    *expr = lfirst(cell);

		appendStringInfoString(sql, ", ");
		emit_expression(sql, query, plan, expr, true, NULL, -1, false);
		appendStringInfo(sql, " AS rhs%d", expr->argument);
	}
	foreach(cell, query->input_page.order_by)
	{
		GqlOrderKey *key = lfirst(cell);

		appendStringInfoString(sql, ", ");
		emit_write_order_input(sql, query, plan, key->expr);
		appendStringInfo(sql, " AS c%d", bindings->count + foreach_current_index(cell) + 1);
	}
}

static void
emit_composed_compatibility(StringInfo sql, const GqlQuery *query, const GqlBindings *bindings, int budget)
{
	appendStringInfo(sql, "total.used OPERATOR(pg_catalog.<) $%d", budget);
	for (int i = 0; i < bindings->count; i++)
	{
		unsigned int mask = bindings->entities[i].patterns;
		int			owner = pg_rightmost_one_pos32(mask);

		for (int j = owner + 1; j < query->npatterns; j++)
			if (mask & (1U << j))
				appendStringInfo(sql, " AND s%d.g%d_id OPERATOR(gql.=) s%d.g%d_id", owner, i, j, i);
	}
	if (query->match_mode == GQL_MATCH_DIFFERENT_EDGES)
		for (int i = 1; i < query->npatterns; i++)
			for (int j = 0; j < i; j++)
				appendStringInfo(sql, " AND NOT (s%d.edge_ids OPERATOR(pg_catalog.&&) s%d.edge_ids)", i, j);
}

static void
emit_composed_match(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const GqlBindings *bindings,
					const char *graph, Oid graphid, const char *projection)
{
	int			terms[GQL_QUERY_MAX_PATTERNS];
	int			order[GQL_QUERY_MAX_PATTERNS];
	int			budget = plan->path_budget_arg = bind_value(plan, INT8OID, Int64GetDatum(0), false);
	unsigned int available = 0;
	unsigned int deferred = deferred_path_checks(query);

	/* Dependency order exposes finite witness bounds without exploring any stream twice. */
	appendStringInfoString(sql, "WITH w0 AS (SELECT 0::pg_catalog.int8 AS used)");
	for (int n = 0; n < query->npatterns; n++)
	{
		int			i = order[n] = next_path_in_dependency_order(query, available, deferred);

		query->active_pattern = i;
		appendStringInfo(sql, ", states%d AS MATERIALIZED (", i);
		terms[i] = emit_segmented_states(sql, query, plan, bindings, graph, graphid, bindings->count, available);
		appendStringInfo(sql, " SELECT * FROM paths LIMIT (SELECT $%d OPERATOR(pg_catalog.-) used FROM w%d)),"
						 " w%d AS MATERIALIZED (SELECT used OPERATOR(pg_catalog.+)"
						 " (SELECT pg_catalog.count(*) FROM states%d) AS used FROM w%d)",
						 budget, n, n + 1, i, n);
		/*
		 * Every selected witness, and hence every slice, fits this bound on
		 * complete candidates. If any stream is truncated, total reports
		 * budget exhaustion instead of using a partial match.
		 */
		appendStringInfo(sql, ", witness_bound%d AS MATERIALIZED (SELECT COALESCE(pg_catalog.max(depth), 0)"
						 "::pg_catalog.numeric AS hops FROM states%d WHERE term = %d)", i, i, terms[i]);
		available |= 1U << i;
	}
	appendStringInfo(sql, " SELECT projected.*, total.used OPERATOR(pg_catalog.>=) $%d AS exhausted"
					 " FROM w%d AS total LEFT JOIN LATERAL (SELECT ", budget, query->npatterns);
	if (deferred != 0)
	{
		/* An equivalent split may fail its term predicate, so deduplicate only after qualification. */
		appendStringInfoString(sql, "DISTINCT ON (");
		for (int i = 0; i < query->npatterns; i++)
			appendStringInfo(sql, "%ss%d.path_key", i == 0 ? "" : ", ", i);
		appendStringInfoString(sql, ") ");
	}
	query->active_pattern = -1;
	query->joined_paths = true;
	if (projection != NULL)
		appendStringInfoString(sql, projection);
	else if (query->batch_quantified_mutation)
		emit_mutation_witness_inputs(sql, query, plan, bindings);
	else
		emit_result_inputs(sql, query, plan, NULL, -1);
	appendStringInfoString(sql, ", true AS matched");
	for (int n = 0; n < query->npatterns; n++)
	{
		int			i = order[n];
		const GqlPattern *pattern = &query->patterns[i];
		unsigned int dependencies = query->path_dependencies[i];
		bool		late = (deferred & (1U << i)) != 0;
		bool		fixed = deferred == 0 && dependencies == 0 && plain_fixed_component(query, pattern);
		bool		groups = pattern->selector == GQL_SELECT_ALL_SHORTEST ||
			pattern->selector == GQL_SELECT_COUNTED_GROUPS;
		int64		count = groups ? (pattern->selector == GQL_SELECT_ALL_SHORTEST ? 1 : pattern->selector_count) :
			gql_selector_path_limit(pattern->selector, pattern->selector_count);

		query->active_pattern = i;
		appendStringInfoString(sql, n == 0 ? " FROM (" : " CROSS JOIN LATERAL (");
		if (count > 0)
			appendStringInfo(sql, "SELECT * FROM (SELECT unique_paths.*, pg_catalog.%s() OVER"
							 " (PARTITION BY start_id, end_id ORDER BY depth%s) AS path_rank FROM (",
							 groups ? "dense_rank" : "row_number", groups ? "" : ", path_key");
		/* A fixed sequence of hops has no alternative split of the same witness. */
		appendStringInfoString(sql, fixed || late ? "SELECT p.*" : "SELECT DISTINCT ON (path_key) p.*");
		if (!fixed)
		{
			appendStringInfoString(sql, ", ");
			emit_segmented_match_key(sql, pattern, bindings, bindings->count, true, 1U << i, false);
			appendStringInfoString(sql, " AS path_key");
		}
		if (dependencies == 0 || late)
			appendStringInfo(sql, " FROM states%d AS p", i);
		else
		{
			appendStringInfo(sql, " FROM states%d AS own CROSS JOIN LATERAL (SELECT own.*", i);
			emit_composed_bindings(sql, bindings, dependencies, 1U << i);
			appendStringInfoString(sql, ") AS p");
		}
		appendStringInfoString(sql, " WHERE ");
		if (late)
			emit_segmented_path_complete(sql, pattern, terms[i]);
		else
			emit_segmented_match_test(sql, query, plan, bindings, graph, graphid, terms[i]);
		if (count == 0)
			appendStringInfoString(sql, " LIMIT 0");
		else if (count > 0)
			appendStringInfo(sql, ") AS unique_paths) AS ranked WHERE path_rank OPERATOR(pg_catalog.<=) $%d",
							 bind_value(plan, INT8OID, Int64GetDatum(count), false));
		appendStringInfo(sql, ") AS s%d", i);
	}
	query->active_pattern = -1;
	appendStringInfoString(sql, " CROSS JOIN LATERAL (SELECT true AS matched");
	emit_composed_bindings(sql, bindings, available, 0);
	appendStringInfoString(sql, ") AS p WHERE ");
	emit_composed_compatibility(sql, query, bindings, budget);
	if (query->has_group_where)
	{
		/* Preserve join keys while guarding strict group evaluation from reordering. */
		appendStringInfoString(sql, " AND CASE WHEN ");
		emit_composed_compatibility(sql, query, bindings, budget);
	}
	if (deferred != 0)
	{
		for (int i = 0; i < query->npatterns; i++)
		{
			unsigned int dependencies = query->path_dependencies[i];

			if ((deferred & (1U << i)) == 0)
				continue;
			query->active_pattern = i;
			appendStringInfo(sql, " AND EXISTS (SELECT FROM (SELECT s%d.*", i);
			emit_composed_bindings(sql, bindings, dependencies, 1U << i);
			appendStringInfoString(sql, ") AS p WHERE ");
			emit_segmented_match_test(sql, query, plan, bindings, graph, graphid, terms[i]);
			appendStringInfoChar(sql, ')');
		}
		query->active_pattern = -1;
	}
	if (query->post_hop_filter != NULL)
	{
		Assert(query->has_group_where && query->where == NULL);
		appendStringInfoString(sql, " THEN ");
		emit_every_hop_predicate(sql, query, plan, query->post_hop_filter, graphid,
								 query->patterns[0].edges[0].binding, NULL);
		appendStringInfoString(sql, " ELSE false END");
	}
	else if (query->where != NULL)
	{
		appendStringInfoString(sql, query->has_group_where ? " THEN (" : " AND ");
		emit_predicate(sql, query, plan, query->where, graphid, true, -1);
		if (query->has_group_where)
			appendStringInfoString(sql, ") ELSE false END");
	}
	appendStringInfoString(sql, " OFFSET 0) AS projected ON true");
	query->joined_paths = false;
}

static void
emit_different_ids(StringInfo sql, int first, int second, bool *has_where)
{
	appendStringInfo(sql, "%s g%d.id OPERATOR(gql.<>) g%d.id",
					 *has_where ? " AND" : " WHERE", first, second);
	*has_where = true;
}

static void
emit_fixed_path_mode(StringInfo sql, const GqlPattern *pattern, GqlPathMode mode,
					 int first_node, int last_node, bool distinct_edges, bool *has_where)
{
	bool		trail = mode == GQL_PATH_TRAIL && !distinct_edges;
	int			end = last_node + (trail ? 0 : 1);

	if (!trail && mode != GQL_PATH_SIMPLE && mode != GQL_PATH_ACYCLIC)
		return;
	for (int j = first_node + 1; j < end; j++)
		for (int i = first_node; i < j; i++)
		{
			/* SIMPLE permits only the two endpoints to have equal IDs. */
			if (mode == GQL_PATH_SIMPLE && i == first_node && j == last_node)
				continue;
			emit_different_ids(sql, trail ? pattern->edges[i].binding : pattern->nodes[i].binding,
							   trail ? pattern->edges[j].binding : pattern->nodes[j].binding, has_where);
		}
}

static void
emit_fixed_where(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid, bool has_where)
{
	if (query->where == NULL)
		return;
	appendStringInfoString(sql, has_where ? " AND " : " WHERE ");
	emit_predicate(sql, query, plan, query->where, graphid, false, -1);
}

static void
emit_fixed_filters(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
				   bool has_where, int only_pattern, int skip_edge, int skip_node)
{
	/* The single-statement INSERT fast path has only matched nodes. */
	bool		match_edges = query->mutation != GQL_MUTATION_INSERT || query->insert != NULL;
	bool		distinct_edges = query->match_mode == GQL_MATCH_DIFFERENT_EDGES;
	int			previous_edges[GQL_QUERY_MAX_EDGE_TERMS];
	int			nprevious = 0;

	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];
		ListCell   *cell;

		if (only_pattern >= 0 && i != only_pattern)
			continue;
		if (match_edges)
		{
			emit_fixed_path_mode(sql, pattern, pattern->path_mode, 0, pattern->nedges,
								 distinct_edges, &has_where);
			foreach(cell, pattern->local_modes)
			{
				const GqlPathModeRange *range = lfirst(cell);

				emit_fixed_path_mode(sql, pattern, range->mode, range->first_node, range->last_node,
									 distinct_edges || pattern->path_mode == GQL_PATH_TRAIL, &has_where);
			}
		}
		for (int j = 0; j <= pattern->nedges; j++)
		{
			const GqlNodePattern *node = &pattern->nodes[j];

			if (node->binding == skip_node || !has_node_filter(node))
				continue;
			appendStringInfoString(sql, has_where ? " AND " : " WHERE ");
			emit_node_filter(sql, query, plan, graphid, node, node->binding,
							 bind_label_filter(plan, &node->labels, true), only_pattern);
			has_where = true;
		}
		for (int j = 0; match_edges && j < pattern->nedges; j++)
		{
			const GqlEdgePattern *edge = &pattern->edges[j];

			if (edge->binding == skip_edge)
				continue;
			if (distinct_edges)
			{
				for (int k = 0; k < nprevious; k++)
					emit_different_ids(sql, previous_edges[k], edge->binding, &has_where);
				previous_edges[nprevious++] = edge->binding;
			}
			if (!has_edge_filter(edge))
				continue;
			emit_edge_filter(sql, query, plan, graphid, edge, has_where ? " AND " : " WHERE ", only_pattern);
			has_where = true;
		}
	}
	if (only_pattern < 0)
		emit_fixed_where(sql, query, plan, graphid, has_where);
}

static void
emit_literal_property_object(StringInfo sql, List *updates, const GqlQueryPlan *plan)
{
	ListCell   *cell;
	bool		patch = false;

	foreach(cell, updates)
	{
		GqlUpdate  *update = lfirst(cell);

		Assert(update->value != NULL && update->value->kind == GQL_SCALAR_LITERAL);
		/* Whole-value null omits/removes the property; nested JSON null is retained. */
		if (plan->nulls[update->value->argument - 1] == 'n')
			continue;
		if (patch)
			appendStringInfoString(sql, ", ");
		else
			appendStringInfoString(sql, "pg_catalog.jsonb_build_object(");
		appendStringInfo(sql, "$%d, $%d", update->target->argument, update->value->argument);
		patch = true;
	}
	if (patch)
		appendStringInfoChar(sql, ')');
	else
		appendStringInfoString(sql, "'{}'::pg_catalog.jsonb");
}

struct GqlInsertElement;
static void emit_write_property_object(StringInfo sql, List *updates, const GqlQueryPlan *plan,
									   const struct GqlInsertElement *insert_elements, bool keep_nulls);

static void
emit_insert(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const char *graph, Oid graphid)
{
	const GqlPattern *pattern = &query->patterns[0];
	const char *nodes = quote_qualified_identifier(graph, "nodes");
	const char *ids = quote_qualified_identifier(graph, "_ids");

	if (pattern->nedges != 0)
	{
		const GqlEdgePattern *edge = &pattern->edges[0];
		bool		incoming = edge->direction == GQL_EDGE_INCOMING;
		bool		same_node = pattern->nodes[1].binding == 0;
		bool		captured[3] = {false};
		ListCell   *cell;
		int			label;

		appendStringInfo(sql, "WITH matched AS MATERIALIZED (SELECT g%d.id AS source, g%d.id AS target",
						 incoming && !same_node ? 2 : 0,
						 incoming || same_node ? 0 : 2);
		/* Preserve the MATCH image even if a trigger redirects the inserted edge. */
		foreach(cell, plan->result_inputs)
		{
			const GqlExpr *expr = lfirst(cell);

			if (expr->kind != GQL_EXPR_ELEMENT || !expr->element_node || captured[expr->binding])
				continue;
			appendStringInfoString(sql, ", ");
			emit_element_value(sql, query, plan, expr->binding, true, false, false);
			appendStringInfo(sql, " AS node%d", expr->binding);
			captured[expr->binding] = true;
		}
		appendStringInfo(sql, " FROM %s AS g0", nodes);
		if (!same_node)
			appendStringInfo(sql, " CROSS JOIN %s AS g2", nodes);
		emit_fixed_filters(sql, query, plan, graphid, false, -1, -1, -1);
		label = bind_label_filter(plan, &edge->labels, false);
		appendStringInfo(sql,
						 "), reserved AS (INSERT INTO %s (kind) SELECT 'e' FROM matched RETURNING id)"
						 " INSERT INTO %s AS g1 (id, source, target, label, properties)"
						 " SELECT reserved.id, matched.source, matched.target, $%d, ",
						 ids, quote_qualified_identifier(graph, "edges"), label);
	}
	else
	{
		List	   *labels = pattern->nodes[0].labels.names;

		appendStringInfo(sql,
						 "WITH reserved AS (INSERT INTO %s (kind) VALUES ('n') RETURNING id)"
						 " INSERT INTO %s AS g0 (id, %sproperties) SELECT reserved.id, ",
						 ids, nodes, labels == NIL ? "" : "labels, ");
		if (labels != NIL)
			appendStringInfo(sql, "$%d, ", bind_node_labels(plan, labels));
	}
	emit_write_property_object(sql, query->updates, plan, NULL, false);
	appendStringInfoString(sql, pattern->nedges != 0 ?
						   " FROM reserved CROSS JOIN matched RETURNING " : " FROM reserved RETURNING ");
	emit_result_inputs(sql, query, plan, pattern->nedges != 0 ? nodes : NULL,
					   pattern->nedges != 0 ? 1 : 0);
}

typedef struct GqlInsertElement
{
	const GqlNodePattern *node;
	const GqlEdgePattern *edge;
	int			source;
	int			target;
	int			id_arg;
	int			properties_arg;
	int			label_arg;
	int			source_arg;
	int			target_arg;
	int			group_arg;
	int			group_properties_arg;
} GqlInsertElement;

typedef struct GqlScalarWriteSource
{
	const GqlQueryPlan *plan;
	const GqlInsertElement *elements;
} GqlScalarWriteSource;

typedef struct GqlInsertPathImage
{
	int			depth;
	int			node_ids;
	int			edge_ids;
	int			outer_depths;
} GqlInsertPathImage;

static List *
insert_element_properties(const GqlInsertElement *element)
{
	return element->node != NULL ? element->node->insert_properties : element->edge->insert_properties;
}

static void
emit_write_match_value(StringInfo sql, const GqlExpr *source, const GqlScalarWriteSource *write)
{
	const GqlInsertElement *insert_elements = write->elements;
	const GqlInsertElement *element;
	bool		identity = expr_is_element_identity(source);
	bool		property = source->kind == GQL_EXPR_PROPERTY;
	bool		node_labels = source->kind == GQL_EXPR_LABELS ||
		(source->kind == GQL_EXPR_LABELED && source->label_node);
	const char *field = identity ? "id" : property ? "properties" : node_labels ? "labels" : "label";
	int			arg;
	char	   *column;

	if (source->horizontal)
	{
		emit_write_group_value(sql, write->plan, source, insert_elements != NULL);
		return;
	}
	if (gql_is_path_metadata(source))
	{
		appendStringInfoString(sql, "pg_catalog.to_jsonb(");
		if (insert_elements != NULL)
		{
			Assert(source->witness_arg > 0);
			appendStringInfo(sql, "$%d", source->witness_arg);
		}
		else if (source->argument != 0)
			appendStringInfo(sql, "chosen.rhs%d", source->argument);
		else if (source->kind == GQL_EXPR_PATH_LENGTH)
			emit_path_length(sql, source, NULL);
		else
			emit_path_ids(sql, source, NULL, source->kind == GQL_EXPR_NODE_IDS, false, -1);
		if (source->kind != GQL_EXPR_PATH_LENGTH)
			appendStringInfoString(sql, "::pg_catalog.int8[]");
		appendStringInfoChar(sql, ')');
		return;
	}

	element = insert_elements == NULL ? NULL : &insert_elements[source->binding];
	arg = element == NULL ? 0 :
		identity ? element->id_arg : property ? element->properties_arg : element->label_arg;
	column = element == NULL ? psprintf("g%d.%s", source->binding, field) : psprintf("$%d", arg);
	Assert(element == NULL || arg > 0);
	if (source->type != JSONBOID)
		appendStringInfoString(sql, "pg_catalog.to_jsonb(");
	if (source->kind == GQL_EXPR_ELEMENT_ID)
		emit_element_id(sql, column);
	else if (source->kind == GQL_EXPR_GRAPH_ID)
		appendStringInfo(sql, "%s::pg_catalog.int8", column);
	else if (source->kind == GQL_EXPR_LABELED)
	{
		if (source->label_negated)
			appendStringInfoString(sql, "NOT ");
		emit_label_filter(sql, source->label_filter, column, source->argument, source->label_node);
	}
	else if (property)
		emit_property_expression(sql, column, source->argument, source->type);
	else
		appendStringInfoString(sql, column);
	if (source->type != JSONBOID)
		appendStringInfoChar(sql, ')');
	pfree(column);
}

static void
emit_member_reference(StringInfo sql, const GqlExpr *ref, Oid type)
{
	int			index = ref->group_column;
	char		alias[16];
	char	   *column;

	snprintf(alias, sizeof(alias), "%c%d", ref->group_broadcast ? 'b' : 'm', index);
	switch (ref->kind)
	{
		case GQL_EXPR_PROPERTY:
			column = psprintf("%s.properties", alias);
			emit_property_expression(sql, column, ref->argument, type);
			pfree(column);
			break;
		case GQL_EXPR_ELEMENT_ID:
			column = psprintf("%s.id", alias);
			emit_element_id(sql, column);
			pfree(column);
			break;
		case GQL_EXPR_GRAPH_ID:
			appendStringInfo(sql, "%s.id", alias);
			break;
		case GQL_EXPR_LABEL:
			appendStringInfo(sql, "%s.label", alias);
			break;
		case GQL_EXPR_LABELS:
			appendStringInfo(sql, "%s.labels", alias);
			break;
		case GQL_EXPR_LABELED:
			column = psprintf("%s.%s", alias, ref->label_node ? "labels" : "label");
			appendStringInfoString(sql, ref->label_negated ? "(NOT " : "(");
			emit_label_filter(sql, ref->label_filter, column, ref->argument, ref->label_node);
			appendStringInfoChar(sql, ')');
			pfree(column);
			break;
		default:
			elog(ERROR, "unexpected GQL group member expression");
	}
}

static void emit_scalar_value(StringInfo sql, const GqlScalarExpr *expr,
							  const GqlScalarWriteSource *write, bool conditional);

static void
emit_scalar_cast(StringInfo sql, const GqlScalarExpr *expr,
				 const GqlScalarWriteSource *write, bool conditional, Oid type)
{
	if (type == JSONBOID)
	{
		emit_scalar_value(sql, expr, write, conditional);
		return;
	}
	appendStringInfoString(sql, "gql._cast_property(");
	emit_scalar_value(sql, expr, write, conditional);
	appendStringInfo(sql, ", NULL::pg_catalog.%s)", gql_property_sql_type(type));
}

static void
emit_scalar_value(StringInfo sql, const GqlScalarExpr *expr,
				  const GqlScalarWriteSource *write, bool conditional)
{
	const char *op;
	Oid			type;

	switch (expr->kind)
	{
		case GQL_SCALAR_LITERAL:
			/* An initplan parameter prevents eager folding of a skipped CASE arm. */
			appendStringInfo(sql, conditional ? "(SELECT $%d)" : "$%d", expr->argument);
			return;
		case GQL_SCALAR_REFERENCE:
			if (write == NULL)
			{
				const GqlExpr *ref = expr->reference;

				if (ref->group_broadcast)
					appendStringInfo(sql, "(CASE WHEN b%d.id IS NOT NULL THEN ", ref->group_column);
				if (ref->type != JSONBOID)
					appendStringInfoString(sql, "pg_catalog.to_jsonb(");
				emit_member_reference(sql, ref, ref->type);
				if (ref->kind == GQL_EXPR_GRAPH_ID)
					appendStringInfoString(sql, "::pg_catalog.int8");
				if (ref->type != JSONBOID)
					appendStringInfoChar(sql, ')');
				/* Keep the visibility check inside the branch that uses this operand. */
				if (ref->group_broadcast)
					appendStringInfo(sql, " ELSE (gql._check_visible_elements(ARRAY[]::pg_catalog.jsonb[],"
									 " (b%d.id IS NULL)::pg_catalog.int4))[1] END)", ref->group_column);
			}
			else
				emit_write_match_value(sql, expr->reference, write);
			return;
		case GQL_SCALAR_CAST:
			appendStringInfoString(sql, "pg_catalog.to_jsonb(");
			emit_scalar_cast(sql, expr->left, write, conditional, expr->type);
			appendStringInfoChar(sql, ')');
			return;
		case GQL_SCALAR_CASE:
			appendStringInfoString(sql, "(CASE");
			do
			{
				appendStringInfoString(sql, " WHEN ");
				emit_scalar_cast(sql, expr->left, write, true, BOOLOID);
				appendStringInfoString(sql, " THEN ");
				emit_scalar_value(sql, expr->right, write, true);
				expr = expr->otherwise;
			} while (expr != NULL && expr->kind == GQL_SCALAR_CASE);
			if (expr != NULL)
			{
				appendStringInfoString(sql, " ELSE ");
				emit_scalar_value(sql, expr, write, true);
			}
			appendStringInfoString(sql, " END)");
			return;
		case GQL_SCALAR_COMPARE:
			type = expr->comparison == GQL_COMPARE_EQ || expr->comparison == GQL_COMPARE_NE ?
				JSONBOID : NUMERICOID;
			appendStringInfoString(sql, "pg_catalog.to_jsonb((");
			emit_scalar_cast(sql, expr->left, write, conditional, type);
			appendStringInfo(sql, " OPERATOR(pg_catalog.%s) ", comparison_operator(expr->comparison));
			emit_scalar_cast(sql, expr->right, write, conditional, type);
			appendStringInfoString(sql, "))");
			return;
		case GQL_SCALAR_NULL_TEST:
			appendStringInfoString(sql, "pg_catalog.to_jsonb((");
			emit_scalar_value(sql, expr->left, write, conditional);
			appendStringInfoString(sql, expr->comparison == GQL_COMPARE_IS_NULL ?
								   " IS NULL))" : " IS NOT NULL))");
			return;
		case GQL_SCALAR_ADD:
			op = "OPERATOR(pg_catalog.+)";
			break;
		case GQL_SCALAR_SUBTRACT:
			op = "OPERATOR(pg_catalog.-)";
			break;
		case GQL_SCALAR_MULTIPLY:
			op = "OPERATOR(pg_catalog.*)";
			break;
		case GQL_SCALAR_DIVIDE:
			op = "OPERATOR(pg_catalog./)";
			break;
		case GQL_SCALAR_CONCAT:
			op = "OPERATOR(pg_catalog.||)";
			break;
		case GQL_SCALAR_NOT:
		case GQL_SCALAR_AND:
		case GQL_SCALAR_OR:
			op = expr->kind == GQL_SCALAR_NOT ? "NOT" : expr->kind == GQL_SCALAR_AND ? "AND" : "OR";
			break;
		default:
			pg_unreachable();
	}
	type = scalar_operator_type(expr);
	appendStringInfoString(sql, "pg_catalog.to_jsonb((");
	if (expr->right == NULL && expr->kind != GQL_SCALAR_ADD)
		appendStringInfo(sql, "%s ", op);
	emit_scalar_cast(sql, expr->left, write, conditional, type);
	if (expr->right != NULL)
	{
		appendStringInfo(sql, " %s ", op);
		emit_scalar_cast(sql, expr->right, write, conditional, type);
	}
	appendStringInfoString(sql, "))");
}

static void
emit_scalar_member(StringInfo sql, const GqlScalarExpr *expr, bool as_json)
{
	emit_scalar_cast(sql, expr, NULL, false, as_json ? JSONBOID : scalar_operator_type(expr));
}

static void
emit_write_property_object(StringInfo sql, List *updates, const GqlQueryPlan *plan,
						   const GqlInsertElement *insert_elements, bool keep_nulls)
{
	ListCell   *cell;
	GqlScalarWriteSource write = {plan, insert_elements};

	if (updates == NIL)
	{
		appendStringInfoString(sql, "'{}'::pg_catalog.jsonb");
		return;
	}
	if (!keep_nulls)
	{
		foreach(cell, updates)
		{
			const GqlUpdate *update = lfirst(cell);

			if (update->value == NULL || update->value->kind != GQL_SCALAR_LITERAL)
				break;
		}
		if (cell == NULL)
		{
			emit_literal_property_object(sql, updates, plan);
			return;
		}
	}
	appendStringInfoString(sql, "(SELECT COALESCE(pg_catalog.jsonb_object_agg(entry.k, entry.v),"
						   " '{}'::pg_catalog.jsonb) FROM (VALUES ");
	foreach(cell, updates)
	{
		const GqlUpdate *update = lfirst(cell);

		appendStringInfo(sql, "%s($%d, ", cell == list_head(updates) ? "" : ", ",
						 update->target->argument);
		if (update->value == NULL)
			appendStringInfoString(sql, "NULL::pg_catalog.jsonb");
		else if (update->group_value != NULL)
			emit_write_group_value(sql, plan, update->group_value, insert_elements != NULL);
		else
			emit_scalar_value(sql, update->value, &write, false);
		appendStringInfoChar(sql, ')');
	}
	appendStringInfo(sql, ") AS entry(k, v)%s)", keep_nulls ? "" : " WHERE entry.v IS NOT NULL");
}

static void
resolve_insert_patterns(GqlQuery *query, GqlBindings *bindings, GqlInsertElement *elements)
{
	int			nmatched = bindings->count;

	for (int i = 0; i < query->insert->npatterns; i++)
	{
		GqlPattern *pattern = &query->insert->patterns[i];

		check_pattern_path_names(query, pattern);
		for (int j = 0; j <= pattern->nedges; j++)
		{
			GqlNodePattern *node = &pattern->nodes[j];
			int			previous = find_entity(bindings, node->name);

			node->binding = bind_entity(query, bindings, node->name, true, -1, GQL_BIND_SINGLETON, NULL);
			if (previous < 0)
				elements[node->binding].node = node;
			else if (node->labels.names != NIL || node->insert_properties != NIL)
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("a reused GQL INSERT node cannot declare labels or properties")));
			if (j < pattern->nedges)
			{
				GqlEdgePattern *edge = &pattern->edges[j];

				if (find_entity(bindings, edge->name) >= 0)
					ereport(ERROR,
							(errcode(ERRCODE_DUPLICATE_ALIAS),
							 errmsg("GQL INSERT edge variable \"%s\" is already bound", edge->name)));
				edge->binding = bind_entity(query, bindings, edge->name, false, -1, GQL_BIND_SINGLETON, NULL);
				elements[edge->binding].edge = edge;
			}
		}
		for (int j = 0; j < pattern->nedges; j++)
		{
			const GqlEdgePattern *edge = &pattern->edges[j];
			bool		incoming = edge->direction == GQL_EDGE_INCOMING;

			elements[edge->binding].source = pattern->nodes[j + incoming].binding;
			elements[edge->binding].target = pattern->nodes[j + !incoming].binding;
		}
	}
	if (bindings->count == nmatched)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL INSERT must create at least one element")));
}

static void
emit_insert_column(StringInfo sql, GqlInsertStage *stage, int arg, const char *prefix, const char *column)
{
	if (arg == 0)
		return;
	appendStringInfo(sql, "%s%s%s", stage->ncolumns == 0 ? "" : ", ", prefix, column);
	stage->columns[stage->ncolumns++] = arg;
}

static void
emit_insert_columns(StringInfo sql, GqlInsertStage *stage, const char *prefix,
					const GqlInsertElement *element, bool node)
{
	emit_insert_column(sql, stage, element->id_arg, prefix, "id");
	emit_insert_column(sql, stage, element->properties_arg, prefix, "properties");
	emit_insert_column(sql, stage, element->label_arg, prefix, node ? "labels" : "label");
	emit_insert_column(sql, stage, element->source_arg, prefix, "source");
	emit_insert_column(sql, stage, element->target_arg, prefix, "target");
}

static void
plan_insert_property_inputs(GqlQueryPlan *plan, const GqlInsertElement *elements, int nmatched, int nbindings)
{
	GqlInsertStage *stage = &plan->insert->property_inputs;
	StringInfoData sql;

	for (int i = nmatched; i < nbindings; i++)
	{
		const GqlInsertElement *element = &elements[i];

		if (element->group_properties_arg == 0)
			continue;
		if (stage->ncolumns == 0)
		{
			initStringInfo(&sql);
			appendStringInfoString(&sql, "SELECT ");
			stage->columns = palloc_array(int, nbindings - nmatched);
		}
		else
			appendStringInfoString(&sql, ", ");
		/* Keep each aggregate inside its RHS so CASE can skip an unused branch. */
		emit_write_property_object(&sql, insert_element_properties(element), plan, elements, false);
		stage->columns[stage->ncolumns++] = element->group_properties_arg;
	}
	if (stage->ncolumns != 0)
		stage->sql = sql.data;
}

static void
emit_insert_stage(GqlQueryPlan *plan, const char *graph, GqlInsertElement *elements, int binding)
{
	GqlInsertStage *stage = &plan->insert->writes[plan->insert->nwrites++];
	GqlInsertElement *element = &elements[binding];
	const GqlNodePattern *node = element->node;
	const GqlEdgePattern *edge = element->edge;
	StringInfoData sql;

	stage->columns = palloc_array(int, GQL_INSERT_IMAGE_COLUMNS);
	initStringInfo(&sql);
	appendStringInfo(&sql, "WITH reserved AS (INSERT INTO %s (kind) VALUES ('%c') RETURNING id)"
					 " INSERT INTO %s AS g%d (id, ",
					 quote_qualified_identifier(graph, "_ids"), node != NULL ? 'n' : 'e',
					 quote_qualified_identifier(graph, node != NULL ? "nodes" : "edges"), binding);
	if (node != NULL)
	{
		appendStringInfo(&sql, "%sproperties) SELECT reserved.id, ", node->labels.names == NIL ? "" : "labels, ");
		if (node->labels.names != NIL)
			appendStringInfo(&sql, "$%d, ", bind_node_labels(plan, node->labels.names));
	}
	else
	{
		int			label = bind_label_filter(plan, &edge->labels, false);

		appendStringInfo(&sql, "source, target, label, properties) SELECT reserved.id, $%d, $%d, $%d, ",
						 elements[element->source].id_arg, elements[element->target].id_arg, label);
	}
	if (element->group_properties_arg != 0)
		appendStringInfo(&sql, "$%d", element->group_properties_arg);
	else
		emit_write_property_object(&sql, insert_element_properties(element), plan, elements, false);
	appendStringInfoString(&sql, " FROM reserved RETURNING ");
	emit_insert_columns(&sql, stage, psprintf("g%d.", binding), element, node != NULL);
	if (edge != NULL)
	{
		appendStringInfo(&sql, ", g%d.source OPERATOR(gql.=) $%d AND g%d.target OPERATOR(gql.=) $%d",
						 binding, elements[element->source].id_arg, binding, elements[element->target].id_arg);
		stage->check_endpoints = true;
	}
	stage->sql = sql.data;
}

static void
plan_pattern_insert(GqlQuery *query, GqlQueryPlan *plan, const char *graph, Oid graphid, Jsonb *parameters)
{
	const GqlPattern *pattern = &query->patterns[0];
	GqlBindings bindings = {0};
	GqlInsertElement elements[GQL_MAX_BINDINGS] = {0};
	GqlInsertPathImage paths[GQL_QUERY_MAX_PATTERNS] = {0};
	GqlInsertPlan *insert = plan->insert = palloc0(sizeof(GqlInsertPlan));
	bool		lock_nodes[GQL_QUERY_MAX_ENTITIES] = {0};
	bool		segmented;
	bool		composed;
	bool		input_page = gql_has_page(&query->input_page);
	bool		select_paths = pattern->selector != GQL_SELECT_ALL_PATHS;
	bool		rank_matches;
	const char *path_source;
	bool		has_from = false;
	int			nmatched;
	StringInfoData sql;
	ListCell   *cell;

	if (query->requires_shortest_bfs)
	{
		query->patterns[0].regular_unbounded_walk = true;
		query->requires_shortest_bfs = false;
	}
	resolve_bindings(query, &bindings);
	plan_clause_where(query, &bindings);
	segmented = gql_segmented_path(query);
	composed = query->quantified && (query->npatterns > 1 || query->has_group_where);
	rank_matches = select_paths || (segmented && input_page);
	path_source = segmented ? " FROM candidates AS p" : " FROM paths AS p";
	nmatched = bindings.count;
	Assert(nmatched <= GQL_QUERY_MAX_ENTITIES);
	resolve_match_predicates(query, &bindings, plan, graphid, parameters, false);
	if (query->where != NULL)
		resolve_predicate(query, &bindings, plan, query->where, graphid, parameters, -1, NULL);
	resolve_write_order(query, &bindings, plan, graphid);
	resolve_insert_patterns(query, &bindings, elements);
	Assert(bindings.count - nmatched <= GQL_FIXED_MAX_ENTITIES);
	resolve_result_layout(query, &bindings, plan);
	if (query->quantified)
		for (int i = 0; i < query->npatterns; i++)
			if (query->patterns[i].subpaths != NIL)
				paths[i].outer_depths = bind_value(plan, INT4ARRAYOID, (Datum) 0, true);
	foreach(cell, plan->result_inputs)
	{
		GqlExpr    *expr = lfirst(cell);
		const GqlExpr *input;

		resolve_result_expr(query, &bindings, expr, graphid,
							foreach_current_index(cell) < list_length(query->projections));
		input = gql_projection_input(expr);
		if (segmented && input != NULL && (is_group_list(input) || input->horizontal) &&
			!needs_dedicated_group_witness(input))
		{
			int			binding = input->binding;

			if (elements[binding].group_arg == 0)
				elements[binding].group_arg = bind_value(plan, plan->graphid_array, (Datum) 0, true);
		}
	}
	for (int i = nmatched; i < bindings.count; i++)
	{
		GqlInsertElement *element = &elements[i];
		List	   *properties = insert_element_properties(element);

		if (resolve_properties(properties, query, &bindings, plan, parameters, graphid, nmatched))
			element->group_properties_arg = bind_value(plan, JSONBOID, (Datum) 0, true);
		if (element->edge != NULL)
		{
			if (element->source < nmatched)
				lock_nodes[element->source] = true;
			if (element->target < nmatched)
				lock_nodes[element->target] = true;
		}
	}
	for (int i = 0; i < bindings.count; i++)
	{
		const GqlBinding *binding = &bindings.entities[i];
		GqlInsertElement *element = &elements[i];

		if (binding->scope != GQL_BIND_SINGLETON || (segmented && i < nmatched && binding->name == NULL))
			continue;
		element->id_arg = bind_value(plan, graphid, (Datum) 0, true);
		if (binding->properties)
			element->properties_arg = bind_value(plan, JSONBOID, (Datum) 0, true);
		if (binding->labels)
			element->label_arg = bind_value(plan, binding->node ? TEXTARRAYOID : TEXTOID, (Datum) 0, true);
		if (binding->endpoints)
		{
			element->source_arg = bind_value(plan, graphid, (Datum) 0, true);
			element->target_arg = bind_value(plan, graphid, (Datum) 0, true);
		}
	}
	if (nmatched > 0)
	{
		initStringInfo(&sql);
		if (segmented && !composed)
			emit_segmented_paths(&sql, query, plan, &bindings, graph, graphid, nmatched);
		else if (query->quantified && !composed)
		{
			const GqlInsertElement *end = &elements[pattern->nodes[1].binding];
			StringInfoData edge_filter;

			query->need_start_properties = elements[0].properties_arg != 0;
			query->need_end_properties = end != &elements[0] && end->properties_arg != 0;
			query->need_start_labels = elements[0].label_arg != 0;
			query->need_end_labels = end != &elements[0] && end->label_arg != 0;
			initStringInfo(&edge_filter);
			emit_edge_filter(&edge_filter, query, plan, graphid, &pattern->edges[0], " AND ", -1);
			emit_paths(&sql, query, plan, graph, graphid, false, edge_filter.data, false);
		}
		insert->match.columns = palloc_array(int, GQL_INSERT_IMAGE_COLUMNS * nmatched +
											 list_length(plan->write_witness_inputs) +
											 (query->quantified ? 4 * query->npatterns + list_length(plan->result_inputs) : 0));
		if (composed)
			query->active_pattern = -1;
		else
			appendStringInfoString(&sql, "SELECT ");
		for (int i = 0; i < nmatched; i++)
		{
			if (lock_nodes[i])
			{
				Assert(insert->nlock_columns < lengthof(insert->lock_columns));
				insert->lock_columns[insert->nlock_columns++] = insert->match.ncolumns + 1;
			}
			if (elements[i].id_arg != 0)
			{
				const char *prefix = segmented ? psprintf("p.g%d_", i) :
					query->quantified ? (i == 0 ? "p.start_" : "p.end_") : psprintf("g%d.", i);

				emit_insert_columns(&sql, &insert->match, prefix, &elements[i], bindings.entities[i].node);
			}
			else if (elements[i].group_arg != 0)
				emit_insert_column(&sql, &insert->match, elements[i].group_arg, "p.", psprintf("g%d_ids", i));
		}
		query->joined_paths = composed;
		foreach(cell, plan->write_witness_inputs)
		{
			GqlExpr    *source = lfirst(cell);
			int			column = insert->match.ncolumns++;

			appendStringInfoString(&sql, column == 0 ? "" : ", ");
			emit_expression(&sql, query, plan, source, query->quantified, NULL, -1, false);
			source->witness_arg = bind_value(plan, source->elementwise || source->horizontal ?
											plan->graphid_array : source->type, (Datum) 0, true);
			insert->match.columns[column] = source->witness_arg;
		}
		query->joined_paths = false;
		if (query->quantified)
		{
			for (int i = 0; i < query->npatterns; i++)
			{
				GqlInsertPathImage *image = &paths[i];
				const char *prefix = composed ? psprintf("s%d.", i) : "p.";

				image->depth = bind_value(plan, INT4OID, (Datum) 0, true);
				if (query->need_node_ids)
					image->node_ids = bind_value(plan, plan->graphid_array, (Datum) 0, true);
				if (query->need_edge_ids)
					image->edge_ids = bind_value(plan, plan->graphid_array, (Datum) 0, true);
				emit_insert_column(&sql, &insert->match, image->depth, prefix, "depth");
				emit_insert_column(&sql, &insert->match, image->node_ids, prefix, "node_ids");
				emit_insert_column(&sql, &insert->match, image->edge_ids, prefix, "edge_ids");
				emit_insert_column(&sql, &insert->match, image->outer_depths, prefix, "outer_depths");
			}
			query->joined_paths = composed;
			foreach(cell, plan->result_inputs)
			{
				GqlExpr    *expr = lfirst(cell);
				GqlExpr    *input = gql_is_vertical_aggregate(expr) ? expr->operand : expr;
				int			column;

				if (input == NULL || input->witness_arg != 0 ||
					(!gql_is_path_group(input) && !needs_dedicated_group_witness(input)))
					continue;
				column = insert->match.ncolumns++;
				appendStringInfoString(&sql, column == 0 ? "" : ", ");
				emit_expression(&sql, query, plan, input, true, NULL, -1, false);
				input->witness_arg = bind_value(plan, plan->graphid_array, (Datum) 0, true);
				insert->match.columns[column] = input->witness_arg;
			}
			emit_write_order_inputs(&sql, query, plan);
			query->joined_paths = false;
			insert->match.nkeys = list_length(query->input_page.order_by);
			insert->match.match_filter = true;
			if (composed)
			{
				GqlBindings matched = bindings;
				StringInfoData match;

				matched.count = nmatched;
				initStringInfo(&match);
				emit_composed_match(&match, query, plan, &matched, graph, graphid, sql.data);
				pfree(sql.data);
				sql = match;
				insert->match.check_path_budget = true;
			}
			else
			{
				appendStringInfoString(&sql, ", ");
				if (segmented)
				{
					emit_segmented_qualification(&sql, query, plan, graphid, rank_matches);
					if (!rank_matches)
					{
						appendStringInfoString(&sql, ", CASE WHEN p.matched THEN ");
						emit_segmented_match_key(&sql, pattern, &bindings, nmatched, true, 1U, false);
						appendStringInfoString(&sql, " END");
					}
					insert->match.match_key = true;
				}
				else
					emit_path_qualification(&sql, query, plan, graphid);
				if (rank_matches)
					emit_path_match_order(&sql, query, plan, &bindings, nmatched);
				appendStringInfoString(&sql, path_source);
				insert->match.rank_matches = rank_matches;
				insert->match.selector = pattern->selector;
				insert->match.selector_count = pattern->selector_count;
			}
			plan_quantified_write_page(query, plan, insert->match.ncolumns);
		}
		else if (input_page)
		{
			StringInfoData paged;

			emit_write_order_inputs(&sql, query, plan);
			emit_fixed_selected_match(&sql, query, bindings.entities, nmatched, plan, graph, graphid);
			initStringInfo(&paged);
			emit_qualified_write_cte(&paged, query, insert->match.ncolumns, sql.data);
			emit_write_input_page(&paged, query, plan, insert->match.ncolumns);
			pfree(sql.data);
			sql = paged;
		}
		else
		{
			emit_fixed_selected_match(&sql, query, bindings.entities, nmatched, plan, graph, graphid);
			insert->match_limit_arg = bind_value(plan, INT4OID, (Datum) 0, false);
			appendStringInfo(&sql, " LIMIT $%d", insert->match_limit_arg);
		}
		insert->match.sql = sql.data;
	}
	if (insert->nlock_columns != 0)
	{
		insert->lock_arg = bind_value(plan, get_array_type(graphid), (Datum) 0, true);

		insert->lock_sql = psprintf("WITH locked AS MATERIALIZED (SELECT id FROM %s"
									" WHERE id OPERATOR(gql.=) ANY($%d)"
									" ORDER BY id USING OPERATOR(gql.<) FOR KEY SHARE)"
									" SELECT (SELECT count(*) FROM locked) ="
									" (SELECT count(DISTINCT id) FROM pg_catalog.unnest($%d) AS e(id))",
									quote_qualified_identifier(graph, "nodes"),
									insert->lock_arg, insert->lock_arg);
	}
	plan_insert_property_inputs(plan, elements, nmatched, bindings.count);
	/* All new nodes must exist before any native edge checks or policies run. */
	for (int i = nmatched; i < bindings.count; i++)
		if (bindings.entities[i].node)
			emit_insert_stage(plan, graph, elements, i);
	for (int i = nmatched; i < bindings.count; i++)
		if (!bindings.entities[i].node)
			emit_insert_stage(plan, graph, elements, i);

	initStringInfo(&sql);
	appendStringInfoString(&sql, "SELECT ");
	query->joined_paths = composed;
	emit_result_inputs(&sql, query, plan, NULL, -1);
	query->joined_paths = false;
	for (int i = 0; i < bindings.count; i++)
	{
		const GqlInsertElement *element = &elements[i];

		if (element->id_arg == 0)
			continue;
		appendStringInfo(&sql, "%s(SELECT $%d AS id", has_from ? " CROSS JOIN " : " FROM ", element->id_arg);
		has_from = true;
		if (element->properties_arg != 0)
			appendStringInfo(&sql, ", $%d AS properties", element->properties_arg);
		if (element->label_arg != 0)
			appendStringInfo(&sql, ", $%d AS %s", element->label_arg,
							 bindings.entities[i].node ? "labels" : "label");
		if (element->source_arg != 0)
			appendStringInfo(&sql, ", $%d AS source, $%d AS target", element->source_arg, element->target_arg);
		appendStringInfo(&sql, ") AS g%d", i);
	}
	if (query->quantified)
	{
		for (int i = 0; i < query->npatterns; i++)
		{
			const GqlInsertPathImage *image = &paths[i];

			appendStringInfo(&sql, " CROSS JOIN (SELECT $%d AS depth", image->depth);
			if (image->node_ids != 0)
				appendStringInfo(&sql, ", $%d AS node_ids", image->node_ids);
			if (image->edge_ids != 0)
				appendStringInfo(&sql, ", $%d AS edge_ids", image->edge_ids);
			if (image->outer_depths != 0)
				appendStringInfo(&sql, ", $%d AS outer_depths", image->outer_depths);
			if (!composed)
				for (int j = 0; j < nmatched; j++)
					if (elements[j].group_arg != 0)
						appendStringInfo(&sql, ", $%d AS g%d_ids", elements[j].group_arg, j);
			if (composed)
				appendStringInfo(&sql, ") AS s%d", i);
			else
				appendStringInfoString(&sql, ") AS p");
		}
		if (composed)
		{
			appendStringInfoString(&sql, " CROSS JOIN (SELECT true");
			for (int i = 0; i < nmatched; i++)
				if (elements[i].group_arg != 0)
					appendStringInfo(&sql, ", $%d AS g%d_ids", elements[i].group_arg, i);
			appendStringInfoString(&sql, ") AS p");
		}
	}
	plan->sql = sql.data;
}

static void
emit_endpoints_join(StringInfo sql, int edge, GqlEdgeDirection direction, int left, int right)
{
	appendStringInfo(sql, "g%d.%s OPERATOR(gql.=) g%d.id AND g%d.%s OPERATOR(gql.=) g%d.id",
					 edge, edge_endpoint(direction, true), left,
					 edge, edge_endpoint(direction, false), right);
}

static void
emit_edge_connections(StringInfo sql, const GqlPattern *pattern, int index, int target)
{
	const GqlEdgePattern *edge = &pattern->edges[index];
	int			left = pattern->nodes[index].binding;
	int			right = pattern->nodes[index + 1].binding;

	if (edge->direction == GQL_EDGE_EITHER && edge->binding == target)
	{
		/* Use the actual target tuple in both orientations, including on recheck. */
		appendStringInfoChar(sql, '(');
		emit_endpoints_join(sql, target, GQL_EDGE_OUTGOING, left, right);
		appendStringInfoString(sql, " OR ");
		emit_endpoints_join(sql, target, GQL_EDGE_INCOMING, left, right);
		appendStringInfoChar(sql, ')');
		return;
	}
	emit_endpoints_join(sql, edge->match_binding, edge->direction, left, right);
	if (edge->match_binding != edge->binding)
		appendStringInfo(sql, " AND g%d.id OPERATOR(gql.=) g%d.id",
						 edge->match_binding, edge->binding);
}

static void
mutation_predicate_refs(const GqlPredicate *predicate, const GqlBindings *unresolved,
						int target, bool *target_value, bool *witness)
{
	if (predicate->kind == GQL_PREDICATE_TEST)
	{
		const GqlTest *test = &predicate->data.test;
		const GqlExpr *operands[] = {test->left, test->right_expr};

		for (int i = 0; i < lengthof(operands) && operands[i] != NULL; i++)
		{
			int			binding = unresolved != NULL ? find_entity(unresolved, operands[i]->variable) : operands[i]->binding;

			if (binding != target)
				*witness = true;
			else if (!expr_is_element_identity(operands[i]))
				*target_value = true;
		}
		return;
	}
	mutation_predicate_refs(predicate->data.operands.left, unresolved, target, target_value, witness);
	if (predicate->data.operands.right != NULL)
		mutation_predicate_refs(predicate->data.operands.right, unresolved, target, target_value, witness);
}

static bool
mutation_needs_witness(const GqlPredicate *predicate, const GqlBindings *bindings, int target, bool required)
{
	bool		target_value = false;
	bool		witness = false;

	if (predicate == NULL)
		return false;
	if (predicate->kind == GQL_PREDICATE_AND)
		return mutation_needs_witness(predicate->data.operands.left, bindings, target, required) ||
			mutation_needs_witness(predicate->data.operands.right, bindings, target, required);
	mutation_predicate_refs(predicate, bindings, target, &target_value, &witness);
	return target_value && (witness || !required);
}

static bool
mutation_pattern_needs_witness(const GqlPattern *pattern, const GqlBindings *bindings, int target, bool required)
{
	for (int i = 0; i <= pattern->nedges; i++)
	{
		const GqlRepeatedPath *repeat;
		ListCell   *cell;

		if (mutation_needs_witness(pattern->nodes[i].predicate, bindings, target, required))
			return true;
		if (i == pattern->nedges)
			break;
		repeat = pattern->repeats[i];
		if (repeat == NULL)
		{
			const GqlEdgePattern *edge = &pattern->edges[i];

			if (mutation_needs_witness(edge->predicate, bindings, target, required && edge->min_hops > 0))
				return true;
			continue;
		}
		if (mutation_pattern_needs_witness(&repeat->body, bindings, target, required && repeat->min_repeats > 0))
			return true;
		foreach(cell, repeat->filters)
		{
			const GqlIterationFilter *filter = lfirst(cell);

			if (mutation_needs_witness(filter->predicate, bindings, target, required && repeat->min_repeats > 0))
				return true;
		}
	}
	return false;
}

static void
emit_mutation_recheck(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
					  GqlPredicate *predicate, Oid graphid, int target, bool required)
{
	bool		target_value = false;
	bool		witness = false;

	if (predicate->kind == GQL_PREDICATE_AND)
	{
		emit_mutation_recheck(sql, query, plan, predicate->data.operands.left, graphid, target, required);
		emit_mutation_recheck(sql, query, plan, predicate->data.operands.right, graphid, target, required);
		return;
	}
	mutation_predicate_refs(predicate, NULL, target, &target_value, &witness);
	if (!target_value)
		return;
	if (witness)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL staged mutation predicates must keep target property and label conditions separate"),
				 errhint("Use top-level AND to combine target-only conditions with path or non-target conditions.")));
	if (!required)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("GQL staged mutation predicates cannot test target properties or labels in an optional path term"),
				 errdetail("A zero-hop or zero-repetition match does not require the term predicate.")));
	appendStringInfoString(sql, " AND ");
	emit_predicate(sql, query, plan, predicate, graphid, false, -1);
}

static void
emit_mutation_label_recheck(StringInfo sql, GqlQueryPlan *plan, const GqlLabelFilter *labels,
							int target, bool node)
{
	char	   *column;

	if (!has_label_filter(labels))
		return;
	column = psprintf("g%d.%s", target, node ? "labels" : "label");
	appendStringInfoString(sql, " AND ");
	emit_label_filter(sql, labels, column, bind_label_filter(plan, labels, node), node);
	pfree(column);
}

static void
emit_iteration_rechecks(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
						const GqlRepeatedPath *repeat, List *filters, int target)
{
	ListCell   *cell;

	foreach(cell, filters)
	{
		const GqlIterationFilter *filter = lfirst(cell);
		int			edge = filter->edge_term;
		bool		required = repeat->min_repeats > 0 &&
			(edge < 0 || repeat->body.edges[edge].min_hops > 0);

		emit_mutation_recheck(sql, query, plan, filter->predicate, graphid, target, required);
	}
}

static void
emit_staged_mutation_rechecks(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
							  Oid graphid, int target)
{
	ListCell   *cell;

	for (int p = 0; p < query->npatterns; p++)
	{
		const GqlPattern *pattern = &query->patterns[p];

		for (int i = 0; i <= pattern->nedges; i++)
		{
			const GqlNodePattern *at = &pattern->nodes[i];

			if (at->binding == target)
				emit_mutation_label_recheck(sql, plan, &at->labels, target, true);
			if (at->predicate != NULL)
				emit_mutation_recheck(sql, query, plan, at->predicate, graphid, target, true);
		}
		for (int i = 0; i < pattern->nedges; i++)
		{
			const GqlEdgePattern *at = &pattern->edges[i];
			const GqlRepeatedPath *repeat = pattern->repeats[i];
			bool		required = !at->quantified || at->min_hops > 0;

			if (repeat != NULL)
			{
				emit_iteration_rechecks(sql, query, plan, graphid, repeat, repeat->filters, target);
				emit_iteration_rechecks(sql, query, plan, graphid, repeat, repeat->deferred_filters, target);
				continue;
			}
			if (at->binding == target)
				emit_mutation_label_recheck(sql, plan, &at->labels, target, false);
			if (at->predicate != NULL)
				emit_mutation_recheck(sql, query, plan, at->predicate, graphid, target, required);
			if (at->deferred_predicate != NULL)
				emit_mutation_recheck(sql, query, plan, at->deferred_predicate, graphid, target, required);
		}
	}
	foreach(cell, query->deferred_pattern_filters)
		emit_mutation_recheck(sql, query, plan, lfirst(cell), graphid, target, true);
	if (query->where != NULL)
		emit_mutation_recheck(sql, query, plan, query->where, graphid, target, true);
}

static void
emit_fixed_mutation_targets(StringInfo sql, GqlQuery *query, const GqlBindings *bindings,
							GqlQueryPlan *plan, const char *graph, Oid graphid)
{
	StringInfoData input;
	bool		input_page = gql_has_page(&query->input_page);

	initStringInfo(&input);
	appendStringInfoString(&input, "SELECT ");
	for (int i = 0; i < bindings->count; i++)
		appendStringInfo(&input, "%sg%d.id", i == 0 ? "" : ", ", i);
	if (input_page)
		emit_write_order_inputs(&input, query, plan);
	emit_fixed_selected_match(&input, query, bindings->entities, bindings->count, plan, graph, graphid);
	if (input_page)
	{
		emit_qualified_write_cte(sql, query, bindings->count, input.data);
		appendStringInfoString(sql, ", mutation_targets AS MATERIALIZED (");
		emit_write_input_page(sql, query, plan, bindings->count);
		appendStringInfoString(sql, ") ");
	}
	else
	{
		appendStringInfoString(sql, "WITH mutation_targets");
		emit_result_columns(sql, bindings->count);
		appendStringInfo(sql, " AS MATERIALIZED (%s) ", input.data);
	}
	pfree(input.data);
}

static void
emit_detach_plan(GqlQueryPlan *plan, const char *edges)
{
	plan->detach_sql = psprintf("DELETE FROM %s AS e USING pg_catalog.unnest($1) AS n(id)"
								" WHERE e.source OPERATOR(gql.=) n.id OR e.target OPERATOR(gql.=) n.id"
								" RETURNING 1", edges);
}

static void
emit_mutation_binding_rows(StringInfo sql, const GqlBindings *bindings, const char **tables,
						   Bitmapset *const *targets, bool quantified)
{
	for (int i = 0; i < bindings->count; i++)
	{
		const GqlBinding *binding = &bindings->entities[i];
		int			k = binding->node ? 1 : 0;

		if (quantified && (binding->name == NULL || binding->scope != GQL_BIND_SINGLETON))
			continue;

		if (targets == NULL || targets[k] == NULL)
			appendStringInfo(sql, " JOIN %s AS g%d ON g%d.id OPERATOR(gql.=) chosen.c%d",
							 tables[k], i, i, i + 1);
		else
		{
			appendStringInfo(sql, " JOIN %s AS old%d ON old%d.id OPERATOR(gql.=) chosen.c%d"
							 " LEFT JOIN applied%d AS new%d ON new%d.id OPERATOR(gql.=) chosen.c%d"
							 " CROSS JOIN LATERAL (SELECT old%d.id, ", tables[k], i, i, i + 1,
							 k, i, i, i + 1, i);
			if (binding->properties)
				appendStringInfo(sql, "COALESCE(new%d.properties, old%d.properties), ", i, i);
			else
				appendStringInfoString(sql, "NULL::pg_catalog.jsonb, ");
			if (k == 0)
			{
				if (binding->endpoints)
					appendStringInfo(sql, "old%d.source, old%d.target, ", i, i);
				else
					appendStringInfoString(sql, "NULL::gql.graphid, NULL::gql.graphid, ");
				if (binding->labels)
					appendStringInfo(sql, "COALESCE(new%d.label, old%d.label)", i, i);
				else
					appendStringInfoString(sql, "NULL::pg_catalog.text");
			}
			else if (binding->labels)
				appendStringInfo(sql, "COALESCE(new%d.labels, old%d.labels)", i, i);
			else
				appendStringInfoString(sql, "NULL::pg_catalog.text[]");
			appendStringInfo(sql, ") AS g%d(id, properties, %s)", i, k == 1 ? "labels" : "source, target, label");
		}
	}
}

static void
emit_mutation_property_object(StringInfo sql, const GqlMutationEdit *edit, const GqlQueryPlan *plan)
{
	if (edit->replacement_arg > 0)
		appendStringInfo(sql, "$%d", edit->replacement_arg);
	else
		emit_write_property_object(sql, edit->properties, plan, NULL, false);
}

static void
emit_staged_edits(StringInfo sql, GqlQuery *query, const GqlBindings *bindings, GqlQueryPlan *plan,
				  const char **tables, Bitmapset *targets, const GqlMutationEdit *edits, int k,
				  bool properties, bool labels)
{
	int			i = -1;
	bool		first = true;
	bool		node = k == 1;

	appendStringInfo(sql, ", edits%d AS MATERIALIZED (", k);
	while ((i = bms_next_member(targets, i)) >= 0)
	{
		const GqlMutationEdit *edit = &edits[i];

		appendStringInfo(sql, "%sSELECT g%d.id, ", first ? "" : " UNION ALL ", i);
		first = false;
		if (edit->replace)
			emit_mutation_property_object(sql, edit, plan);
		else if (edit->properties != NIL)
			emit_write_property_object(sql, edit->properties, plan, NULL, true);
		else
			appendStringInfoString(sql, "NULL::pg_catalog.jsonb");
		appendStringInfo(sql, " AS patch, %s AS replace", edit->replace ? "true" : "false");
		if (labels)
		{
			if (node)
			{
				if (edit->labels != NIL)
					appendStringInfo(sql, ", $%d AS labels", bind_node_labels(plan, edit->labels));
				else
					appendStringInfoString(sql, ", NULL::pg_catalog.text[] AS labels");
			}
			else if (edit->labels != NIL)
				appendStringInfo(sql, ", $%d AS label",
								 bind_value(plan, TEXTOID, CStringGetTextDatum(linitial(edit->labels)), false));
			else
				appendStringInfoString(sql, ", NULL::pg_catalog.text AS label");
		}
		appendStringInfoString(sql, " FROM mutation_targets AS chosen");
		emit_mutation_binding_rows(sql, bindings, tables, NULL, query->quantified);
	}
	appendStringInfoChar(sql, ')');
	if (properties)
	{
		appendStringInfo(sql, ", edit_values%d AS (SELECT e.id, v.key COLLATE pg_catalog.\"C\" AS key,"
						 " pg_catalog.min(v.value::pg_catalog.text COLLATE pg_catalog.\"C\")::pg_catalog.jsonb AS value,"
						 " pg_catalog.count(DISTINCT v.value) OPERATOR(pg_catalog.>) 1 AS conflict"
						 " FROM edits%d AS e CROSS JOIN LATERAL pg_catalog.jsonb_each(e.patch) AS v"
						 " WHERE NOT e.replace GROUP BY e.id, v.key COLLATE pg_catalog.\"C\")", k, k);
		appendStringInfo(sql, ", edit_patches%d AS (SELECT id, pg_catalog.array_agg(key) AS keys,"
						 " pg_catalog.jsonb_object_agg(key, value) FILTER"
						 " (WHERE value OPERATOR(pg_catalog.<>) 'null'::pg_catalog.jsonb) AS patch,"
						 " pg_catalog.bool_or(conflict) AS conflict FROM edit_values%d GROUP BY id)", k, k);
	}
	if (labels && node)
		appendStringInfo(sql, ", edit_labels%d AS (SELECT e.id, pg_catalog.array_agg(DISTINCT l.label"
						 " COLLATE pg_catalog.\"C\" ORDER BY l.label COLLATE pg_catalog.\"C\") AS labels"
						 " FROM edits%d AS e CROSS JOIN LATERAL pg_catalog.unnest(e.labels) AS l(label) GROUP BY e.id)", k, k);
	else if (labels)
		appendStringInfo(sql, ", edit_labels%d AS (SELECT id, pg_catalog.min(label COLLATE pg_catalog.\"C\") AS label,"
						 " pg_catalog.count(DISTINCT label COLLATE pg_catalog.\"C\") OPERATOR(pg_catalog.>) 1 AS conflict"
						 " FROM edits%d WHERE label IS NOT NULL GROUP BY id)", k, k);
	appendStringInfo(sql, ", wanted%d AS MATERIALIZED (SELECT e.id, g.ctid", k);
	if (properties)
		appendStringInfoString(sql, ", COALESCE(e.replacement, (g.properties OPERATOR(pg_catalog.-)"
							   " COALESCE(p.keys, ARRAY[]::pg_catalog.text[])) OPERATOR(pg_catalog.||)"
							   " COALESCE(p.patch, '{}'::pg_catalog.jsonb)) AS properties,"
							   " (e.replacement IS NOT NULL OR p.id IS NOT NULL) AS edit_properties");
	appendStringInfoString(sql, ", (false");
	if (properties)
		appendStringInfoString(sql, " OR e.conflict OR (e.replacement IS NOT NULL AND p.id IS NOT NULL)"
							   " OR COALESCE(p.conflict, false)");
	if (labels && !node)
		appendStringInfoString(sql, " OR COALESCE(l.conflict, false)");
	appendStringInfoString(sql, ") AS conflict");
	if (labels)
	{
		appendStringInfoString(sql, ", l.id IS NOT NULL AS edit_labels");
		if (!node)
			appendStringInfoString(sql, ", l.label");
		else if (query->mutation == GQL_MUTATION_SET)
			appendStringInfoString(sql, ", g.labels OPERATOR(pg_catalog.||)"
								   " ARRAY(SELECT label FROM pg_catalog.unnest(l.labels) WITH ORDINALITY AS v(label, pos)"
								   " WHERE NOT (label COLLATE pg_catalog.\"C\" OPERATOR(pg_catalog.=) ANY(g.labels))"
								   " ORDER BY pos) AS labels");
		else
			appendStringInfoString(sql, ", ARRAY(SELECT label FROM pg_catalog.unnest(g.labels) WITH ORDINALITY AS v(label, pos)"
								   " WHERE NOT (label COLLATE pg_catalog.\"C\" OPERATOR(pg_catalog.=)"
								   " ANY(COALESCE(l.labels, ARRAY[]::pg_catalog.text[]))) ORDER BY pos) AS labels");
	}
	appendStringInfoString(sql, " FROM (SELECT id");
	if (properties)
		appendStringInfoString(sql, ", (pg_catalog.min(patch::pg_catalog.text COLLATE pg_catalog.\"C\")"
							   " FILTER (WHERE replace))::pg_catalog.jsonb AS replacement,"
							   " pg_catalog.count(DISTINCT patch) FILTER (WHERE replace)"
							   " OPERATOR(pg_catalog.>) 1 AS conflict");
	appendStringInfo(sql, " FROM edits%d GROUP BY id) AS e LEFT JOIN %s AS g ON g.id OPERATOR(gql.=) e.id", k, tables[k]);
	if (properties)
		appendStringInfo(sql, " LEFT JOIN edit_patches%d AS p ON p.id OPERATOR(gql.=) e.id", k);
	if (labels)
		appendStringInfo(sql, " LEFT JOIN edit_labels%d AS l ON l.id OPERATOR(gql.=) e.id", k);
	appendStringInfoChar(sql, ')');
}

static void
emit_batch_dml(StringInfo sql, const char *table, int k, bool deleting, bool properties, bool labels,
			   bool return_properties, bool return_labels)
{
	bool		split_columns = properties && labels;
	int			ncommands = split_columns ? 3 : 1;

	for (int mask = 1; mask <= ncommands; mask++)
	{
		bool		edit_properties = properties && (!split_columns || (mask & 1));
		bool		edit_labels = labels && (!split_columns || (mask & 2));

		appendStringInfo(sql, ", changed%d_%d AS (%s %s AS g", k, mask, deleting ? "DELETE FROM" : "UPDATE", table);
		if (!deleting)
		{
			appendStringInfoString(sql, " SET ");
			if (edit_properties)
				appendStringInfoString(sql, "properties = w.properties");
			if (edit_labels)
				appendStringInfo(sql, "%s%s", edit_properties ? ", " : "",
								 k == 1 ? "labels = w.labels" : "label = w.label");
		}
		/* EPQ must not substitute a changed tuple and partially invalidate the matched input. */
		appendStringInfo(sql, " %s wanted%d AS w, permitted AS b"
						 " WHERE b.ok AND g.id OPERATOR(gql.=) w.id AND g.ctid OPERATOR(pg_catalog.=) w.ctid",
						 deleting ? "USING" : "FROM", k);
		if (split_columns)
			appendStringInfo(sql, " AND %sw.edit_properties AND %sw.edit_labels",
							 edit_properties ? "" : "NOT ", edit_labels ? "" : "NOT ");
		appendStringInfoString(sql, " RETURNING g.id");
		if (return_properties)
			appendStringInfoString(sql, ", g.properties");
		if (return_labels)
			appendStringInfoString(sql, k == 1 ? ", g.labels" : ", g.label");
		appendStringInfoChar(sql, ')');
	}
	appendStringInfo(sql, ", applied%d AS (", k);
	for (int mask = 1; mask <= ncommands; mask++)
		appendStringInfo(sql, "%sSELECT * FROM changed%d_%d", mask == 1 ? "" : " UNION ALL ", k, mask);
	appendStringInfoChar(sql, ')');
}

static void
emit_quantified_mutation_targets(StringInfo sql, GqlQuery *query, const GqlBindings *bindings,
								GqlQueryPlan *plan, const char *graph, Oid graphid)
{
	ListCell   *cell;

	appendStringInfoString(sql, "WITH candidate_input AS MATERIALIZED (");
	emit_composed_match(sql, query, plan, bindings, graph, graphid, NULL);
	appendStringInfoString(sql, "), mutation_targets AS MATERIALIZED ("
						   "SELECT i.* FROM candidate_input AS i WHERE matched");
	foreach(cell, query->input_page.order_by)
	{
		GqlOrderKey *key = lfirst(cell);

		emit_write_order_key(sql, plan, key, bindings->count + foreach_current_index(cell) + 1,
							 cell == list_head(query->input_page.order_by));
	}
	emit_window(sql, &query->input_page, &plan->input_window, plan, 0);
	appendStringInfoChar(sql, ')');
}

static void
emit_multi_mutation(StringInfo sql, GqlQuery *query, const GqlBindings *bindings,
					GqlQueryPlan *plan, const char *graph, Oid graphid, const GqlMutationEdit *edits)
{
	const char *tables[] = {quote_qualified_identifier(graph, "edges"),
		quote_qualified_identifier(graph, "nodes")};
	Bitmapset  *targets[2] = {NULL, NULL};
	bool		properties[2] = {false, false};
	bool		labels[2] = {false, false};
	bool		return_properties[2] = {false, false};
	bool		return_labels[2] = {false, false};
	bool		deleting = query->mutation == GQL_MUTATION_DELETE;
	ListCell   *cell;

	plan->mutation_limit_arg = bind_value(plan, INT4OID, Int32GetDatum(0), false);
	if (query->quantified)
		emit_quantified_mutation_targets(sql, query, bindings, plan, graph, graphid);
	else
		emit_fixed_mutation_targets(sql, query, bindings, plan, graph, graphid);
	if (deleting)
	{
		foreach(cell, query->delete_targets)
		{
			const GqlExpr *target = lfirst(cell);
			int			k = bindings->entities[target->binding].node ? 1 : 0;

			targets[k] = bms_add_member(targets[k], target->binding);
		}
	}
	else
		for (int i = 0; i < bindings->count; i++)
		{
			const GqlMutationEdit *edit = &edits[i];
			int			k = bindings->entities[i].node ? 1 : 0;

			if (edit->replace || edit->properties != NIL || edit->labels != NIL)
				targets[k] = bms_add_member(targets[k], i);
			properties[k] |= edit->replace || edit->properties != NIL;
			labels[k] |= edit->labels != NIL;
			return_properties[k] |= bindings->entities[i].properties;
			return_labels[k] |= bindings->entities[i].labels;
		}
	for (int k = 0; k < lengthof(tables); k++)
	{
		int			i = -1;

		if (targets[k] == NULL)
			continue;
		if (!deleting)
		{
			emit_staged_edits(sql, query, bindings, plan, tables, targets[k], edits, k, properties[k], labels[k]);
			continue;
		}
		appendStringInfo(sql, ", wanted%d AS MATERIALIZED (SELECT ids.id, g.ctid FROM (", k);
		while ((i = bms_next_member(targets[k], i)) >= 0)
			appendStringInfo(sql, "%sSELECT %sc%d AS id FROM mutation_targets",
							 i == bms_next_member(targets[k], -1) ? "" : " UNION ",
							 bms_membership(targets[k]) == BMS_SINGLETON ? "DISTINCT " : "", i + 1);
		appendStringInfo(sql, ") AS ids LEFT JOIN %s AS g ON g.id OPERATOR(gql.=) ids.id)", tables[k]);
	}
	appendStringInfoString(sql, ", checks AS (SELECT (0::pg_catalog.int8");
	for (int k = 0; k < lengthof(tables); k++)
		if (targets[k] != NULL)
			appendStringInfo(sql, " OPERATOR(pg_catalog.+) (SELECT pg_catalog.count(*) FROM wanted%d)", k);
	appendStringInfo(sql, ") OPERATOR(pg_catalog.<=) $%d AS within_limit, (false", plan->mutation_limit_arg);
	if (!deleting)
		for (int k = 0; k < lengthof(tables); k++)
			if (targets[k] != NULL)
				appendStringInfo(sql, " OR EXISTS (SELECT 1 FROM wanted%d WHERE conflict)", k);
	appendStringInfo(sql, ") AS conflict, %s AS exhausted), permitted AS MATERIALIZED"
					 " (SELECT *, within_limit AND NOT conflict AND NOT exhausted AS ok FROM checks)",
					 query->quantified ? "EXISTS (SELECT FROM candidate_input WHERE exhausted)" : "false");
	for (int k = 0; k < lengthof(tables); k++)
		if (targets[k] != NULL)
			emit_batch_dml(sql, tables[k], k, deleting, properties[k], labels[k], return_properties[k], return_labels[k]);
	if (query->detach_delete && targets[1] != NULL)
		emit_detach_plan(plan, tables[0]);
	appendStringInfo(sql, ", receipts AS (SELECT CASE WHEN exhausted THEN %d"
					 " WHEN NOT within_limit THEN %d ELSE %d END AS status,"
					 " NULL::gql.graphid AS node FROM permitted WHERE NOT ok",
					 GQL_MUTATION_PATH_LIMIT, GQL_MUTATION_LIMIT, GQL_MUTATION_AMBIGUOUS);
	for (int k = 0; k < lengthof(tables); k++)
		if (targets[k] != NULL)
			appendStringInfo(sql, " UNION ALL SELECT CASE WHEN r.id IS NULL THEN %d ELSE %d END, %s"
							 " FROM permitted AS b CROSS JOIN wanted%d AS w"
							 " LEFT JOIN applied%d AS r ON r.id OPERATOR(gql.=) w.id WHERE b.ok",
							 GQL_MUTATION_CONCURRENT, GQL_MUTATION_APPLIED,
							 deleting && k == 1 ? "r.id" : "NULL::gql.graphid", k, k);
	appendStringInfoString(sql, ") SELECT ");
	for (int i = 0; i < list_length(plan->result_inputs); i++)
		appendStringInfoString(sql, "NULL, ");
	appendStringInfoString(sql, "status, node FROM receipts UNION ALL SELECT ");
	emit_result_inputs(sql, query, plan, NULL, -1);
	appendStringInfo(sql, ", %d, NULL::gql.graphid FROM permitted AS b CROSS JOIN mutation_targets AS chosen",
					 GQL_MUTATION_RESULT);
	emit_mutation_binding_rows(sql, bindings, tables, deleting ? NULL : targets, query->quantified);
	appendStringInfoString(sql, " WHERE b.ok");
	bms_free(targets[0]);
	bms_free(targets[1]);
}

static void
emit_mutation(StringInfo sql, GqlQuery *query, const GqlBindings *bindings, GqlQueryPlan *plan,
			  const char *graph, Oid graphid, int target, const GqlMutationEdit *edit)
{
	const GqlPattern *pattern = &query->patterns[0];
	ListCell   *cell;
	bool		node = bindings->entities[target].node;
	bool		deleting = query->mutation == GQL_MUTATION_DELETE;
	bool		single_match = mutation_has_unique_match(query, target);
	bool		input_page = gql_has_page(&query->input_page);
	bool		staged_fixed = !query->quantified && (gql_has_path_selection(query) || input_page);
	bool		return_path = false;

	foreach(cell, plan->result_inputs)
	{
		const GqlExpr *input = gql_projection_input(lfirst(cell));

		if (input == NULL)
			continue;
		if (!single_match && input->binding != target)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("GQL mutation RETURN can reference only the target in this MATCH"),
					 errdetail("More than one binding can match the same target."),
					 internalerrquery(query->source),
					 internalerrposition(input->position)));
		return_path |= input->path_from_rows;
	}

	if (staged_fixed)
		emit_fixed_mutation_targets(sql, query, bindings, plan, graph, graphid);
	appendStringInfo(sql, "%s %s AS g%d", deleting ? "DELETE FROM" : "UPDATE",
					 quote_qualified_identifier(graph, node ? "nodes" : "edges"), target);
	if (edit->labels != NIL)
	{
		Assert(!deleting);
		if (!node)
			appendStringInfo(sql, " SET label = $%d",
							 bind_value(plan, TEXTOID, CStringGetTextDatum(linitial(edit->labels)), false));
		else
		{
			int			labels = bind_node_labels(plan, edit->labels);

			appendStringInfoString(sql, " SET labels = ");
			if (query->mutation == GQL_MUTATION_SET)
				appendStringInfo(sql, "g%d.labels OPERATOR(pg_catalog.||)"
								 " ARRAY(SELECT value FROM pg_catalog.unnest($%d) WITH ORDINALITY AS l(value, pos)"
								 " WHERE NOT (value COLLATE pg_catalog.\"C\" OPERATOR(pg_catalog.=) ANY(g%d.labels))"
								 " ORDER BY pos)", target, labels, target);
			else
				appendStringInfo(sql, "ARRAY(SELECT value FROM pg_catalog.unnest(g%d.labels) WITH ORDINALITY AS l(value, pos)"
								 " WHERE NOT (value COLLATE pg_catalog.\"C\" OPERATOR(pg_catalog.=) ANY($%d))"
								 " ORDER BY pos)", target, labels);
		}
	}
	if (!deleting && (edit->properties != NIL || edit->replace))
	{
		appendStringInfo(sql, "%s properties = ", edit->labels == NIL ? " SET" : ",");
		if (!edit->replace)
			appendStringInfo(sql, "(g%d.properties", target);
		foreach(cell, edit->properties)
		{
			GqlUpdate  *update = lfirst(cell);

			if (!edit->replace)
				appendStringInfo(sql, " OPERATOR(pg_catalog.-) $%d", update->target->argument);
		}
		if (!edit->replace)
			appendStringInfoChar(sql, ')');
		if (query->mutation == GQL_MUTATION_SET)
		{
			if (!edit->replace)
				appendStringInfoString(sql, " OPERATOR(pg_catalog.||) ");
			emit_mutation_property_object(sql, edit, plan);
		}
	}
	if (query->quantified)
	{
		appendStringInfo(sql, " WHERE g%d.id OPERATOR(gql.=) ANY($%d)", target, plan->mutation_ids_arg);
		emit_staged_mutation_rechecks(sql, query, plan, graphid, target);
	}
	else if (staged_fixed || single_match)
	{
		bool		join_endpoints = single_match && !node;

		if (join_endpoints)
		{
			appendStringInfo(sql, "%s%s AS g0", deleting ? " USING " : " FROM ",
							 quote_qualified_identifier(graph, "nodes"));
			if (pattern->nodes[1].binding != 0)
				appendStringInfo(sql, ", %s AS g2", quote_qualified_identifier(graph, "nodes"));
			appendStringInfoString(sql, " WHERE ");
			emit_edge_connections(sql, pattern, 0, target);
		}
		if (staged_fixed)
		{
			/* Never refill the selection or page after EPQ changes the target. */
			appendStringInfo(sql, "%s EXISTS (SELECT 1 FROM mutation_targets AS chosen"
							 " WHERE g%d.id OPERATOR(gql.=) chosen.c%d AND EXISTS (SELECT 1",
							 join_endpoints ? " AND" : " WHERE", target, target + 1);
			emit_fixed_match(sql, query, bindings->entities, bindings->count, plan,
							 graph, graphid, target, -1, true, -1);
			appendStringInfoString(sql, "))");
		}
		else
			emit_fixed_filters(sql, query, plan, graphid, join_endpoints, -1, -1, -1);
	}
	else
	{
		appendStringInfoString(sql, " WHERE EXISTS (SELECT 1");
		emit_fixed_match(sql, query, bindings->entities, bindings->count, plan,
						 graph, graphid, target, -1, false, -1);
		appendStringInfoChar(sql, ')');
	}
	/* Paths use the row that passed the DML recheck, not the rewritten target. */
	appendStringInfoString(sql, return_path && !deleting ?
						   " RETURNING WITH (OLD AS " GQL_OLD_ELEMENT ") " : " RETURNING ");
	emit_result_inputs(sql, query, plan, NULL, target);
	if (node && query->detach_delete)
	{
		appendStringInfo(sql, ", g%d.id", target);
		emit_detach_plan(plan, quote_qualified_identifier(graph, "edges"));
	}
}

static void
emit_fixed_witness_ids(StringInfo sql, const GqlBinding *bindings, int nbindings, int target)
{
	for (int i = 0; i < nbindings; i++)
	{
		const GqlBinding *binding = &bindings[i];
		int			row = binding->oriented_patterns != 0 && binding->orientation_of == target ?
			target : i;

		appendStringInfo(sql, "%sg%d.id OPERATOR(gql.=) chosen.c%d",
						 i == 0 ? "" : " AND ", row, i + 1);
	}
}

static void
emit_fixed_aggregate_node_filter(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
								 Oid graphid, const GqlNodePattern *node, bool scalar_labels)
{
	if (scalar_labels && node->predicate == NULL &&
		node->labels.expr == NULL && list_length(node->labels.names) == 1)
		appendStringInfo(sql, "$%d OPERATOR(pg_catalog.=) ANY(g%d.labels COLLATE pg_catalog.\"C\")",
						 bind_label_filter(plan, &node->labels, false), node->binding);
	else
		emit_node_filter(sql, query, plan, graphid, node, node->binding,
						 bind_label_filter(plan, &node->labels, true), -1);
}

static void
emit_fixed_leaf_source(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
					   const GqlNodePattern *node, const GqlEdgePattern *edge, bool leaf_left,
					   const char *nodes, const char *edges, bool scalar_labels)
{
	appendStringInfo(sql, " FROM %s AS g%d, %s AS g%d WHERE g%d.%s OPERATOR(gql.=) g%d.id",
					 edges, edge->binding, nodes, node->binding,
					 edge->binding, edge_endpoint(edge->direction, leaf_left), node->binding);
	if (has_node_filter(node))
	{
		appendStringInfoString(sql, " AND ");
		emit_fixed_aggregate_node_filter(sql, query, plan, graphid, node, scalar_labels);
	}
	emit_edge_filter(sql, query, plan, graphid, edge, " AND ", -1);
}

static void
emit_counted_leaf(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
				  const GqlNodePattern *node, const GqlEdgePattern *edge, bool leaf_left,
				  const char *nodes, const char *edges, bool scalar_labels)
{
	appendStringInfo(sql, "(SELECT g%d.%s, pg_catalog.count(*) AS multiplicity",
					 edge->binding, edge_endpoint(edge->direction, !leaf_left));
	emit_fixed_leaf_source(sql, query, plan, graphid, node, edge, leaf_left, nodes, edges, scalar_labels);
	appendStringInfoString(sql, " GROUP BY 1)");
}

static void
emit_counted_pair(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const char *graph, Oid graphid)
{
	const GqlPattern *pattern = &query->patterns[0];
	int			leaf_index = plan->counted_leaf - 1;
	bool		leaf_left = leaf_index == 0;
	const GqlNodePattern *leaf = &pattern->nodes[leaf_left ? 0 : 2];
	const GqlNodePattern *key = &pattern->nodes[leaf_left ? 2 : 0];
	const GqlNodePattern *middle = &pattern->nodes[1];
	const GqlEdgePattern *leaf_edge = &pattern->edges[leaf_index];
	const GqlEdgePattern *key_edge = &pattern->edges[1 - leaf_index];
	const char *nodes = quote_qualified_identifier(graph, "nodes");
	const char *edges = quote_qualified_identifier(graph, "edges");
	const char *leaf_join = edge_endpoint(leaf_edge->direction, !leaf_left);
	int			weight = leaf_edge->binding;

	/* Form weighted endpoint pairs before validating the two remaining node labels. */
	appendStringInfo(sql,
					 " FROM (SELECT g%d.%s AS key_id, g%d.%s AS middle_id,"
					 " pg_catalog.sum(g%d.multiplicity) AS multiplicity FROM %s AS g%d, ",
					 key_edge->binding, edge_endpoint(key_edge->direction, !leaf_left),
					 weight, leaf_join, weight, edges, key_edge->binding);
	emit_counted_leaf(sql, query, plan, graphid, leaf, leaf_edge, leaf_left, nodes, edges, false);
	appendStringInfo(sql, " AS g%d WHERE g%d.%s OPERATOR(gql.=) g%d.%s",
					 weight, key_edge->binding, edge_endpoint(key_edge->direction, leaf_left),
					 weight, leaf_join);
	emit_edge_filter(sql, query, plan, graphid, key_edge, " AND ", -1);
	appendStringInfo(sql, " GROUP BY 1, 2) AS g%d, %s AS g%d, %s AS g%d"
					 " WHERE g%d.key_id OPERATOR(gql.=) g%d.id AND g%d.middle_id OPERATOR(gql.=) g%d.id",
					 weight, nodes, key->binding, nodes, middle->binding,
					 weight, key->binding, weight, middle->binding);
	for (int i = 0; i <= pattern->nedges; i++)
	{
		const GqlNodePattern *node = &pattern->nodes[i];

		if (node == leaf || !has_node_filter(node))
			continue;
		appendStringInfoString(sql, " AND ");
		emit_node_filter(sql, query, plan, graphid, node, node->binding,
						 bind_label_filter(plan, &node->labels, true), -1);
	}
}

static void
emit_counted_batched_pairs(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
						  const char *graph, Oid graphid, bool simple_nodes)
{
	const GqlPattern *pattern = &query->patterns[0];
	bool		leaf_left = plan->counted_leaf == 1;
	const GqlNodePattern *leaf = &pattern->nodes[leaf_left ? 0 : 2];
	const GqlNodePattern *key = &pattern->nodes[leaf_left ? 2 : 0];
	const GqlNodePattern *middle = &pattern->nodes[1];
	const GqlEdgePattern *leaf_edge = &pattern->edges[leaf_left ? 0 : 1];
	const GqlEdgePattern *key_edge = &pattern->edges[leaf_left ? 1 : 0];
	const char *nodes = quote_qualified_identifier(graph, "nodes");
	const char *edges = quote_qualified_identifier(graph, "edges");
	const char *middle_endpoint = edge_endpoint(key_edge->direction, leaf_left);
	int			weight = leaf_edge->binding;
	int			bucket = key->binding;

	appendStringInfo(sql, "WITH weights(middle_id, multiplicity) AS MATERIALIZED"
					 " (SELECT g%d.id, g%d.multiplicity FROM %s AS g%d, ",
					 middle->binding, weight, nodes, middle->binding);
	emit_counted_leaf(sql, query, plan, graphid, leaf, leaf_edge, leaf_left, nodes, edges, simple_nodes);
	appendStringInfo(sql, " AS g%d WHERE g%d.id OPERATOR(gql.=) g%d.%s",
					 weight, middle->binding, weight, edge_endpoint(leaf_edge->direction, !leaf_left));
	if (has_node_filter(middle))
	{
		appendStringInfoString(sql, " AND ");
		emit_fixed_aggregate_node_filter(sql, query, plan, graphid, middle, simple_nodes);
	}
	/* A plain node primary key makes weights unique per middle ID. */
	appendStringInfo(sql,
					 "), batches AS (SELECT pg_catalog.array_agg(middle_id) AS ids FROM"
					 " (SELECT middle_id, (pg_catalog.row_number() OVER (ORDER BY middle_id) - 1) / %d AS batch"
					 " FROM %s) AS numbered GROUP BY batch)"
					 ", pairs AS MATERIALIZED (SELECT e.key_id, w.middle_id, w.multiplicity"
					 " FROM batches AS b CROSS JOIN LATERAL"
					 " (SELECT g%d.%s AS key_id, g%d.%s AS middle_id FROM %s AS g%d"
					 " WHERE g%d.%s OPERATOR(gql.=) ANY(b.ids)",
					 GQL_FIXED_AGG_BATCH_SIZE,
					 simple_nodes ? "weights" : "(SELECT DISTINCT middle_id FROM weights) AS distinct_ids",
					 key_edge->binding, edge_endpoint(key_edge->direction, !leaf_left),
					 key_edge->binding, middle_endpoint, edges, key_edge->binding,
					 key_edge->binding, middle_endpoint);
	emit_edge_filter(sql, query, plan, graphid, key_edge, " AND ", -1);
	appendStringInfo(sql, " OFFSET 0) AS e JOIN weights AS w ON e.middle_id OPERATOR(gql.=) w.middle_id)"
					 ", keys AS MATERIALIZED (SELECT k.id, k.properties FROM (SELECT DISTINCT key_id FROM pairs) AS ids"
					 " CROSS JOIN LATERAL (SELECT g%d.id, g%d.properties FROM %s AS g%d"
					 " WHERE g%d.id OPERATOR(gql.=) ids.key_id",
					 bucket, bucket, nodes, bucket, bucket);
	if (has_node_filter(key))
	{
		appendStringInfoString(sql, " AND ");
		emit_fixed_aggregate_node_filter(sql, query, plan, graphid, key, simple_nodes);
	}
	appendStringInfoString(sql, " OFFSET 0) AS k) SELECT ");
	emit_result_inputs(sql, query, plan, NULL, -1);
	appendStringInfo(sql, " FROM pairs AS g%d JOIN keys AS g%d ON g%d.key_id OPERATOR(gql.=) g%d.id"
					 " CROSS JOIN LATERAL (SELECT g%d.middle_id AS id) AS g%d",
					 weight, bucket, weight, bucket, weight, middle->binding);
}

static void
emit_counted_tail(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, const char *graph, Oid graphid)
{
	const GqlPattern *pattern = &query->patterns[0];
	bool		leaf_left = plan->counted_leaf == 1;
	int			end = leaf_left ? 2 : 0;
	const GqlNodePattern *leaf = &pattern->nodes[leaf_left ? 0 : 3];
	const GqlNodePattern *anchor = &pattern->nodes[leaf_left ? 1 : 2];
	const GqlNodePattern *joint = &pattern->nodes[leaf_left ? 2 : 1];
	const GqlNodePattern *key = &pattern->nodes[leaf_left ? 3 : 0];
	const GqlNodePattern *tail_nodes[] = {joint, key};
	const GqlEdgePattern *leaf_edge = &pattern->edges[plan->counted_leaf - 1];
	const GqlEdgePattern *middle = &pattern->edges[1];
	const GqlEdgePattern *last = &pattern->edges[end];
	const char *nodes = quote_qualified_identifier(graph, "nodes");
	const char *edges = quote_qualified_identifier(graph, "edges");

	/* Keep the selective two-hop side independent of the much larger leaf input. */
	appendStringInfo(sql,
					 "WITH tail_matches AS MATERIALIZED (SELECT g%d.properties, g%d.%s AS anchor_id"
					 " FROM %s AS g%d, %s AS g%d, %s AS g%d, %s AS g%d"
					 " WHERE g%d.%s OPERATOR(gql.=) g%d.id AND ",
					 key->binding, middle->binding, edge_endpoint(middle->direction, leaf_left),
					 nodes, key->binding, edges, last->binding, nodes, joint->binding,
					 edges, middle->binding, middle->binding,
					 edge_endpoint(middle->direction, !leaf_left), joint->binding);
	emit_edge_connections(sql, pattern, end, -1);
	for (int i = 0; i < lengthof(tail_nodes); i++)
	{
		const GqlNodePattern *node = tail_nodes[i];

		if (has_node_filter(node))
		{
			appendStringInfoString(sql, " AND ");
			emit_node_filter(sql, query, plan, graphid, node, node->binding,
							 bind_label_filter(plan, &node->labels, true), -1);
		}
	}
	emit_edge_filter(sql, query, plan, graphid, last, " AND ", -1);
	emit_edge_filter(sql, query, plan, graphid, middle, " AND ", -1);
	appendStringInfoString(sql, ") SELECT ");
	emit_result_inputs(sql, query, plan, NULL, -1);
	appendStringInfo(sql, " FROM tail_matches AS g%d, %s AS g%d, ", key->binding, nodes, anchor->binding);
	emit_counted_leaf(sql, query, plan, graphid, leaf, leaf_edge, leaf_left, nodes, edges, false);
	appendStringInfo(sql, " AS g%d WHERE g%d.anchor_id OPERATOR(gql.=) g%d.id"
					 " AND g%d.%s OPERATOR(gql.=) g%d.id",
					 leaf_edge->binding, key->binding, anchor->binding, leaf_edge->binding,
					 edge_endpoint(leaf_edge->direction, !leaf_left), anchor->binding);
	if (has_node_filter(anchor))
	{
		appendStringInfoString(sql, " AND ");
		emit_node_filter(sql, query, plan, graphid, anchor, anchor->binding,
						 bind_label_filter(plan, &anchor->labels, true), -1);
	}
}

static void
emit_fixed_match(StringInfo sql, GqlQuery *query, const GqlBinding *bindings,
				 int nbindings, GqlQueryPlan *plan, const char *graph, Oid graphid,
				 int target, int only_pattern, bool recheck_witness, int skip_edge)
{
	const char *nodes = quote_qualified_identifier(graph, "nodes");
	const char *edges = quote_qualified_identifier(graph, "edges");
	unsigned int mask = only_pattern < 0 ? ~0U : 1U << only_pattern;
	const GqlPattern *first = &query->patterns[0];
	int			leaf_index = plan->counted_leaf - 1;
	bool		leaf_left = leaf_index == 0;
	const GqlNodePattern *leaf = leaf_index < 0 ? NULL :
		&first->nodes[leaf_left ? 0 : first->nedges];
	const GqlEdgePattern *leaf_edge = leaf_index < 0 ? NULL : &first->edges[leaf_index];
	int			skip_node = leaf != NULL ? leaf->binding : -1;
	bool		has_from = false;
	bool		has_where = false;

	Assert(leaf == NULL || (skip_edge < 0 && target < 0 && only_pattern < 0 && !recheck_witness));
	for (int i = 0; i < nbindings; i++)
	{
		const GqlBinding *binding = &bindings[i];
		bool		oriented = (binding->oriented_patterns & mask) != 0;

		if (!(binding->patterns & mask))
			continue;
		if (i == skip_edge || i == skip_node || i == target || (oriented && binding->orientation_of == target))
			continue;
		appendStringInfoString(sql, has_from ? ", " : " FROM ");
		has_from = true;
		if (leaf_edge != NULL && i == leaf_edge->binding)
			emit_counted_leaf(sql, query, plan, graphid, leaf, leaf_edge, leaf_left, nodes, edges, false);
		else if (oriented)
		{
			/* Keep indexable endpoint equalities and emit only one orientation for loops. */
			appendStringInfo(sql,
							 "(SELECT id, label, properties, source, target, source AS left_id, target AS right_id FROM %s"
							 " UNION ALL SELECT id, label, properties, source, target, target, source FROM %s"
							 " WHERE source OPERATOR(gql.<>) target)", edges, edges);
		}
		else
			appendStringInfoString(sql, binding->node ? nodes : edges);
		appendStringInfo(sql, " AS g%d", i);
	}
	if (recheck_witness)
	{
		Assert(target >= 0 && only_pattern < 0);
		appendStringInfoString(sql, " WHERE ");
		emit_fixed_witness_ids(sql, bindings, nbindings, target);
		/* Keep strict target tests from being pushed to unselected rows. */
		appendStringInfoString(sql, " AND CASE WHEN ");
		emit_fixed_witness_ids(sql, bindings, nbindings, target);
		appendStringInfoString(sql, " THEN (true");
		has_where = true;
	}
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];

		if (only_pattern >= 0 && i != only_pattern)
			continue;
		for (int j = 0; j < pattern->nedges; j++)
		{
			if (pattern->edges[j].binding == skip_edge)
				continue;
			appendStringInfoString(sql, has_where ? " AND " : " WHERE ");
			if (leaf_edge == &pattern->edges[j])
				appendStringInfo(sql, "g%d.%s OPERATOR(gql.=) g%d.id",
								 leaf_edge->binding, edge_endpoint(leaf_edge->direction, !leaf_left),
								 pattern->nodes[leaf_left ? j + 1 : j].binding);
			else
				emit_edge_connections(sql, pattern, j, target);
			has_where = true;
		}
	}
	emit_fixed_filters(sql, query, plan, graphid, has_where, only_pattern,
					   leaf_edge != NULL ? leaf_edge->binding : skip_edge, skip_node);
	if (recheck_witness)
	{
		ListCell   *cell;

		foreach(cell, query->deferred_pattern_filters)
		{
			appendStringInfoString(sql, " AND ");
			emit_predicate(sql, query, plan, lfirst(cell), graphid, false, -1);
		}
		appendStringInfoString(sql, ") ELSE false END");
	}
}

typedef struct GqlFixedClosure
{
	const GqlEdgePattern *edge;
	int			left;
	int			right;
} GqlFixedClosure;

static bool
read_label_frequencies(Oid relation, const char *column, int kind, AttStatsSlot *slot)
{
	HeapTuple	tuple = SearchSysCache3(STATRELATTINH, ObjectIdGetDatum(relation),
										Int16GetDatum(get_attnum(relation, column)), BoolGetDatum(false));
	bool		found;

	if (!HeapTupleIsValid(tuple))
		return false;
	found = get_attstatsslot(slot, tuple, kind, InvalidOid,
							 ATTSTATSSLOT_VALUES | ATTSTATSSLOT_NUMBERS);
	ReleaseSysCache(tuple);
	return found;
}

static double
estimated_label_rows(const GqlLabelFilter *label, double rows, const AttStatsSlot *slot)
{
	Datum		name;
	double		estimate = 0;

	if (label->expr != NULL || list_length(label->names) != 1)
		return 0;
	name = CStringGetTextDatum(linitial(label->names));
	for (int i = 0; i < Min(slot->nvalues, slot->nnumbers); i++)
		if (DatumGetBool(DirectFunctionCall2Coll(texteq, slot->stacoll, name, slot->values[i])))
		{
			estimate = rows * slot->numbers[i];
			break;
		}
	pfree(DatumGetPointer(name));
	return estimate;
}

static Oid
fixed_aggregate_edge_stats(const char *graph, double *rows, AttStatsSlot *labels)
{
	Oid			edges = autoplan_edges(graph);

	if (!OidIsValid(edges) || graph_has_active_rls(graph))
		return InvalidOid;
	*rows = autoplan_relation_rows(edges);
	if (*rows < GQL_AUTOPLAN_MIN_EDGES ||
		!read_label_frequencies(edges, "label", STATISTIC_KIND_MCV, labels))
		return InvalidOid;
	return edges;
}

static bool
fixed_aggregate_broad_nodes(const GqlQuery *query, Oid edges, double min_nodes, double *node_rows)
{
	Oid			nodes = get_relname_relid("nodes", get_rel_namespace(edges));
	double		rows = autoplan_relation_rows(nodes);
	AttStatsSlot labels;
	bool		have_labels = false;
	bool		broad = true;

	for (int i = 0; i < query->npatterns && broad; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];

		for (int j = 0; j <= pattern->nedges; j++)
		{
			const GqlNodePattern *node = &pattern->nodes[j];
			double		estimate = rows;

			if (has_label_filter(&node->labels))
			{
				if (!have_labels)
				{
					if (!read_label_frequencies(nodes, "labels", STATISTIC_KIND_MCELEM, &labels))
						return false;
					have_labels = true;
				}
				estimate = estimated_label_rows(&node->labels, rows, &labels);
				/* A rare label can drive a cheap join even if all edges are common. */
				if (estimate < min_nodes)
				{
					broad = false;
					break;
				}
			}
			if (node_rows != NULL)
				node_rows[node->binding] = estimate;
		}
	}
	if (have_labels)
		free_attstatsslot(&labels);
	return broad;
}

static Oid
autoplan_fixed_aggregate(const GqlQuery *query, const char *graph, const GqlEdgePattern *grouped,
						 bool *stage_side)
{
	double		rows;
	AttStatsSlot labels;
	Oid			edges = fixed_aggregate_edge_stats(graph, &rows, &labels);
	double		grouped_rows = 0;
	double		smallest_input;
	double		largest_input = 0;
	const GqlPattern *pattern = &query->patterns[0];
	bool		cycle = grouped->direction == GQL_EDGE_EITHER;
	bool		leaf_left = grouped == &pattern->edges[0];
	int			anchor = leaf_left ? 1 : pattern->nedges - 1;
	const GqlEdgePattern *adjacent = cycle ? NULL : &pattern->edges[leaf_left ? 1 : anchor - 1];
	double		adjacent_rows = 0;
	double		node_rows[GQL_FIXED_MAX_ENTITIES] = {0};

	if (!OidIsValid(edges))
		return InvalidOid;

	smallest_input = rows;
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *input = &query->patterns[i];

		for (int j = 0; j < input->nedges; j++)
		{
			const GqlEdgePattern *edge = &input->edges[j];
			double		estimate = estimated_label_rows(&edge->labels, rows, &labels);

			if (edge == grouped)
				grouped_rows = estimate;
			else
			{
				smallest_input = Min(smallest_input, estimate);
				largest_input = Max(largest_input, estimate);
			}
			if (edge == adjacent)
				adjacent_rows = estimate;
		}
	}
	free_attstatsslot(&labels);

	if (grouped_rows < GQL_AUTOPLAN_MIN_EDGES ||
		smallest_input < (cycle ? grouped_rows : GQL_FIXED_AGG_MIN_INPUT_ROWS) ||
		!fixed_aggregate_broad_nodes(query, edges, GQL_FIXED_AGG_MIN_LABEL_NODES,
									 cycle ? NULL : node_rows))
		return InvalidOid;

	/* Leaf aggregation scans a whole edge label: require a broad neighboring join. */
	if (!cycle)
	{
		double		anchor_rows = node_rows[pattern->nodes[anchor].binding];

		if (anchor_rows <= 0 || Min(grouped_rows, adjacent_rows) < 0.5 * anchor_rows)
			return InvalidOid;
		if (stage_side != NULL)
		{
			double		key_rows = node_rows[pattern->nodes[leaf_left ? pattern->nedges : 0].binding];

			if (pattern->nedges == 2)
			{
				/* Many middle IDs and repeated keys, without a wide edge fanout. */
				*stage_side = key_rows <= anchor_rows / 4 &&
					adjacent_rows >= 4 * key_rows && adjacent_rows <= 2 * anchor_rows;
			}
			else
			{
				double		joint_rows = node_rows[pattern->nodes[leaf_left ? 2 : 1].binding];

				/* Require a selective key and small, low-fanout inputs on the two-hop side. */
				*stage_side = key_rows <= anchor_rows / 8 &&
					largest_input <= Min(grouped_rows / 8, 2 * joint_rows);
			}
		}
	}
	return edges;
}

typedef struct GqlFixedAggregateIndexes
{
	bool		label_covering;
	bool		endpoint;
} GqlFixedAggregateIndexes;

static GqlFixedAggregateIndexes
fixed_aggregate_indexes(Oid edges, const char *endpoint)
{
	Relation	relation = table_open(edges, AccessShareLock);
	AttrNumber	label = get_attnum(edges, "label");
	AttrNumber	source = get_attnum(edges, "source");
	AttrNumber	target = get_attnum(edges, "target");
	AttrNumber	probe = endpoint == NULL ? InvalidAttrNumber : get_attnum(edges, endpoint);
	List	   *indexes = RelationGetIndexList(relation);
	ListCell   *cell;
	GqlFixedAggregateIndexes found = {0};

	foreach(cell, indexes)
	{
		Relation	index = try_index_open(lfirst_oid(cell), AccessShareLock);

		if (index == NULL)
			continue;
		if (index->rd_rel->relam == BTREE_AM_OID && index->rd_index->indisvalid &&
			!index->rd_index->indcheckxmin && RelationGetIndexPredicate(index) == NIL)
		{
			AttrNumber	first = index->rd_index->indkey.values[0];

			if (probe != InvalidAttrNumber && first == probe)
				found.endpoint = true;
			if (first == label)
			{
				bool		has_source = false;
				bool		has_target = false;

				for (int i = 1; i < index->rd_index->indnatts; i++)
				{
					has_source |= index->rd_index->indkey.values[i] == source;
					has_target |= index->rd_index->indkey.values[i] == target;
				}
				found.label_covering = has_source && has_target;
			}
		}
		index_close(index, AccessShareLock);
		if (found.label_covering)
			break;
	}
	list_free(indexes);
	table_close(relation, AccessShareLock);
	return found;
}

static bool
fixed_aggregate_simple_nodes(Oid edges)
{
	Oid			nodes = get_relname_relid("nodes", get_rel_namespace(edges));
	Relation	relation = table_open(nodes, AccessShareLock);
	List	   *indexes = RelationGetIndexList(relation);
	bool		simple = false;

	/* Keep array containment available to application-defined indexes. */
	if (list_length(indexes) == 1 && !relation->rd_rel->relhassubclass)
	{
		Relation	pkey = try_index_open(linitial_oid(indexes), AccessShareLock);

		if (pkey != NULL)
		{
			simple = pkey->rd_index->indisprimary && pkey->rd_index->indisvalid &&
				!pkey->rd_index->indcheckxmin && pkey->rd_index->indimmediate &&
				pkey->rd_index->indnkeyatts == 1 &&
				pkey->rd_index->indkey.values[0] == get_attnum(nodes, "id");
			index_close(pkey, AccessShareLock);
		}
	}
	list_free(indexes);
	table_close(relation, AccessShareLock);
	return simple;
}

static bool
fixed_scalar_count(const GqlQuery *query)
{
	const GqlExpr *expr;

	Assert(!query->quantified && query->mutation == GQL_MUTATION_NONE);
	if (query->fabric_compatibility || query->distinct ||
		query->match_mode == GQL_MATCH_DIFFERENT_EDGES ||
		query->grouping != GQL_GROUP_IMPLICIT || list_length(query->projections) != 1 ||
		gql_has_page(&query->input_page) || gql_has_page(&query->result_page))
		return false;
	expr = linitial(query->projections);
	return gql_is_vertical_aggregate(expr) && expr->aggregate == GQL_AGG_COUNT &&
		expr->operand == NULL && !expr->distinct;
}

static bool
same_single_label(const GqlLabelFilter *left, const GqlLabelFilter *right)
{
	return left->expr == NULL && right->expr == NULL &&
		list_length(left->names) == 1 && list_length(right->names) == 1 &&
		strcmp(linitial(left->names), linitial(right->names)) == 0;
}

static bool
fixed_count_closure(const GqlQuery *query, const GqlBindings *bindings, GqlFixedClosure *closure)
{
	int			neighbors[GQL_FIXED_MAX_ENTITIES][2];
	int			degree[GQL_FIXED_MAX_ENTITIES] = {0};
	bool		used[GQL_FIXED_MAX_ENTITIES] = {false};
	int			nlinks = 0;
	int			current;
	int			previous = -1;

	if (!fixed_scalar_count(query) || query->where != NULL ||
		bindings->count > GQL_FIXED_MAX_ENTITIES)
		return false;

	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];

		if (pattern->nedges == 0 ||
			(pattern->path_mode != GQL_PATH_UNSPECIFIED && pattern->path_mode != GQL_PATH_WALK) ||
			pattern->selector != GQL_SELECT_ALL_PATHS || pattern->local_modes != NIL)
			return false;
		for (int j = 0; j <= pattern->nedges; j++)
			if (pattern->nodes[j].predicate != NULL)
				return false;
		for (int j = 0; j < pattern->nedges; j++)
		{
			const GqlEdgePattern *edge = &pattern->edges[j];
			int			left = pattern->nodes[j].binding;
			int			right = pattern->nodes[j + 1].binding;

			if (left == right || edge->predicate != NULL || used[edge->binding])
				return false;
			used[edge->binding] = true;
			if (edge->direction == GQL_EDGE_EITHER)
			{
				if (closure->edge != NULL || edge->labels.expr != NULL ||
					list_length(edge->labels.names) != 1)
					return false;
				*closure = (GqlFixedClosure) {edge, left, right};
			}
			else
			{
				if (degree[left] == 2 || degree[right] == 2)
					return false;
				neighbors[left][degree[left]++] = right;
				neighbors[right][degree[right]++] = left;
				nlinks++;
			}
		}
	}
	if (closure->edge == NULL || nlinks < 2 ||
		degree[closure->left] != 1 || degree[closure->right] != 1)
		return false;

	/* Removing the closing edge must leave a single chain. */
	current = closure->left;
	for (int i = 0; i < nlinks; i++)
	{
		int			next = neighbors[current][0];

		if (next == previous)
		{
			if (degree[current] != 2)
				return false;
			next = neighbors[current][1];
		}
		previous = current;
		current = next;
	}
	return current == closure->right;
}

static bool
emit_cycle_shared_leaves(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan, Oid graphid,
						 const char *graph, Oid edges, const GqlBindings *bindings,
						 const GqlFixedClosure *closure, bool *leaf_source)
{
	const GqlNodePattern *labels[GQL_FIXED_MAX_ENTITIES] = {0};
	const GqlEdgePattern *leaves[2] = {NULL, NULL};
	bool		leaf_left[2] = {false, false};
	const GqlPattern *middle = NULL;
	const GqlEdgePattern *middle_edge;
	int			term = -1;
	const char *node_table;
	const char *edge_table;

	/* The validated closure must leave exactly three directed links. */
	if (bindings->count != 8)
		return false;
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];

		for (int j = 0; j <= pattern->nedges; j++)
		{
			const GqlNodePattern *node = &pattern->nodes[j];
			const GqlNodePattern *previous = labels[node->binding];

			if (!has_label_filter(&node->labels))
				continue;
			if (previous != NULL && !same_single_label(&node->labels, &previous->labels))
				return false;
			labels[node->binding] = node;
		}
		for (int j = 0; j < pattern->nedges; j++)
		{
			const GqlEdgePattern *edge = &pattern->edges[j];
			int			left = pattern->nodes[j].binding;
			int			right = pattern->nodes[j + 1].binding;

			if (edge == closure->edge)
				continue;
			if (left == closure->left || right == closure->left)
			{
				leaves[0] = edge;
				leaf_left[0] = left == closure->left;
			}
			else if (left == closure->right || right == closure->right)
			{
				leaves[1] = edge;
				leaf_left[1] = left == closure->right;
			}
			else
			{
				middle = pattern;
				term = j;
			}
		}
	}
	Assert(leaves[0] != NULL && leaves[1] != NULL && middle != NULL);
	for (int i = 0; i < bindings->count; i++)
		if (bindings->entities[i].node && labels[i] == NULL)
			return false;
	*leaf_source = leaf_left[0] == (leaves[0]->direction == GQL_EDGE_OUTGOING);
	if (*leaf_source != (leaf_left[1] == (leaves[1]->direction == GQL_EDGE_OUTGOING)) ||
		!same_single_label(&leaves[0]->labels, &leaves[1]->labels) ||
		!same_single_label(&labels[closure->left]->labels, &labels[closure->right]->labels) ||
		!fixed_aggregate_broad_nodes(query, edges, GQL_FIXED_AGG_MIN_INPUT_ROWS, NULL))
		return false;

	node_table = quote_qualified_identifier(graph, "nodes");
	edge_table = quote_qualified_identifier(graph, "edges");
	middle_edge = &middle->edges[term];
	appendStringInfo(sql, "WITH leaf_matches AS MATERIALIZED (SELECT g%d.source, g%d.target",
					 leaves[0]->binding, leaves[0]->binding);
	emit_fixed_leaf_source(sql, query, plan, graphid, labels[closure->left], leaves[0],
						   leaf_left[0], node_table, edge_table, false);
	appendStringInfo(sql, "), middle_matches AS (SELECT g%d.source, g%d.target FROM %s AS g%d",
					 middle_edge->binding, middle_edge->binding, edge_table, middle_edge->binding);
	/* Qualify the central edge in bulk instead of probing each node per leaf match. */
	for (int i = term; i <= term + 1; i++)
	{
		const GqlNodePattern *node = labels[middle->nodes[i].binding];

		appendStringInfo(sql, ", (SELECT g%d.id FROM %s AS g%d WHERE ",
						 node->binding, node_table, node->binding);
		emit_node_filter(sql, query, plan, graphid, node, node->binding,
						 bind_label_filter(plan, &node->labels, true), -1);
		appendStringInfo(sql, " OFFSET 0) AS g%d", node->binding);
	}
	appendStringInfoString(sql, " WHERE ");
	emit_edge_connections(sql, middle, term, -1);
	emit_edge_filter(sql, query, plan, graphid, middle_edge, " AND ", -1);
	appendStringInfoString(sql, " OFFSET 0) ");
	return true;
}

static bool
emit_fixed_cycle_count(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
					   const GqlBindings *bindings, const char *graph, Oid graphid)
{
	GqlFixedClosure closure = {0};
	Oid			edges;
	int			edge;
	bool		shared_leaves;
	bool		leaf_source;

	if (!fixed_count_closure(query, bindings, &closure))
		return false;
	edges = autoplan_fixed_aggregate(query, graph, closure.edge, NULL);
	if (!OidIsValid(edges))
		return false;
	shared_leaves = emit_cycle_shared_leaves(sql, query, plan, graphid, graph, edges,
										   bindings, &closure, &leaf_source);
	edge = closure.edge->binding;
	elog(DEBUG1, "GQL selected fixed-cycle aggregation%s",
		 shared_leaves ? " with shared leaves" : "");

	/* Each prefix pairs with each stored closing edge, including one copy of a loop. */
	appendStringInfoString(sql, "SELECT COALESCE(pg_catalog.sum(prefixes::pg_catalog.numeric"
						   " OPERATOR(pg_catalog.*) closings), 0)::pg_catalog.int8"
						   " FROM (SELECT pg_catalog.count(*) FILTER (WHERE prefix) AS prefixes,"
						   " pg_catalog.count(*) FILTER (WHERE NOT prefix) AS closings FROM (");
	if (shared_leaves)
	{
		const char *leaf = leaf_source ? "source" : "target";
		const char *inner = leaf_source ? "target" : "source";

		appendStringInfo(sql, "SELECT LEAST(a.%s, b.%s), GREATEST(a.%s, b.%s), true"
						 " FROM middle_matches AS m JOIN leaf_matches AS a ON a.%s OPERATOR(gql.=) m.source"
						 " JOIN leaf_matches AS b ON b.%s OPERATOR(gql.=) m.target",
						 leaf, leaf, leaf, leaf, inner, inner);
	}
	else
	{
		appendStringInfo(sql, "SELECT LEAST(g%d.id, g%d.id), GREATEST(g%d.id, g%d.id), true",
						 closure.left, closure.right, closure.left, closure.right);
		emit_fixed_match(sql, query, bindings->entities, bindings->count, plan,
						 graph, graphid, -1, -1, false, edge);
	}
	appendStringInfo(sql, " UNION ALL SELECT LEAST(g%d.source, g%d.target),"
					 " GREATEST(g%d.source, g%d.target), false FROM %s AS g%d",
					 edge, edge, edge, edge, quote_qualified_identifier(graph, "edges"), edge);
	emit_edge_filter(sql, query, plan, graphid, closure.edge, " WHERE ", -1);
	appendStringInfoString(sql, ") AS pairs(lo, hi, prefix) GROUP BY lo, hi) AS multiplicities");
	return true;
}

typedef struct GqlFixedSpoke
{
	const GqlNodePattern *leaf;
	const GqlEdgePattern *edge;
	bool		leaf_left;
} GqlFixedSpoke;

static int
fixed_count_star(const GqlQuery *query, const GqlBindings *bindings, GqlFixedSpoke *spokes)
{
	int			degree[GQL_FIXED_MAX_ENTITIES] = {0};
	const GqlNodePattern *left[GQL_QUERY_MAX_EDGE_TERMS];
	const GqlNodePattern *right[GQL_QUERY_MAX_EDGE_TERMS];
	bool		used[GQL_FIXED_MAX_ENTITIES] = {false};
	int			count = 0;
	int			labelled = 0;
	int			center;

	if (!fixed_scalar_count(query) || query->where != NULL ||
		bindings->count > GQL_FIXED_MAX_ENTITIES)
		return 0;
	for (int i = 0; i < query->npatterns; i++)
	{
		const GqlPattern *pattern = &query->patterns[i];

		if (pattern->nedges == 0 || pattern->nedges > 2 ||
			(pattern->path_mode != GQL_PATH_UNSPECIFIED && pattern->path_mode != GQL_PATH_WALK) ||
			pattern->selector != GQL_SELECT_ALL_PATHS || pattern->local_modes != NIL)
			return 0;
		for (int j = 0; j <= pattern->nedges; j++)
			if (pattern->nodes[j].predicate != NULL)
				return 0;
		for (int j = 0; j < pattern->nedges; j++)
		{
			const GqlEdgePattern *edge = &pattern->edges[j];
			int			a = pattern->nodes[j].binding;
			int			b = pattern->nodes[j + 1].binding;

			if (a == b || edge->direction == GQL_EDGE_EITHER || edge->predicate != NULL ||
				used[edge->binding])
				return 0;
			used[edge->binding] = true;
			degree[a]++;
			degree[b]++;
			left[count] = &pattern->nodes[j];
			right[count] = &pattern->nodes[j + 1];
			spokes[count++].edge = edge;
		}
	}
	if (count < 3 || bindings->count != 2 * count + 1)
		return 0;
	center = degree[left[0]->binding] == count ? left[0]->binding : right[0]->binding;
	if (degree[center] != count)
		return 0;

	for (int i = 0; i < count; i++)
	{
		bool		leaf_left = right[i]->binding == center;
		const GqlNodePattern *hub = leaf_left ? right[i] : left[i];

		if (has_label_filter(&hub->labels))
			return 0;
		spokes[i].leaf_left = leaf_left;
		spokes[i].leaf = leaf_left ? left[i] : right[i];
		labelled += has_label_filter(&spokes[i].leaf->labels);
	}
	return labelled >= 2 ? count : 0;
}

static bool
emit_fixed_star_count(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
					  const GqlBindings *bindings, const char *graph)
{
	GqlFixedSpoke spokes[GQL_QUERY_MAX_EDGE_TERMS];
	int			count = fixed_count_star(query, bindings, spokes);
	double		rows;
	AttStatsSlot labels;
	AttStatsSlot node_labels;
	Oid			edges;
	Oid			nodes;
	double		node_rows;
	bool		broad = true;
	const char *node_table;
	const char *edge_table;

	if (count == 0)
		return false;
	edges = fixed_aggregate_edge_stats(graph, &rows, &labels);
	if (!OidIsValid(edges))
		return false;
	nodes = get_relname_relid("nodes", get_rel_namespace(edges));
	node_rows = autoplan_relation_rows(nodes);
	if (!read_label_frequencies(nodes, "labels", STATISTIC_KIND_MCELEM, &node_labels))
	{
		free_attstatsslot(&labels);
		return false;
	}
	for (int i = 0; i < count; i++)
	{
		const GqlLabelFilter *leaf = &spokes[i].leaf->labels;
		double		input = estimated_label_rows(&spokes[i].edge->labels, rows, &labels);
		double		fraction = has_label_filter(leaf) ? estimated_label_rows(leaf, 1, &node_labels) : 1;

		/* Don't scan whole arms when a narrow label-driven join could be cheaper. */
		if (input < Max(GQL_AUTOPLAN_MIN_EDGES, rows / 32) ||
			fraction * node_rows < GQL_FIXED_AGG_MIN_LABEL_NODES ||
			fraction * input < GQL_FIXED_AGG_MIN_INPUT_ROWS)
		{
			broad = false;
			break;
		}
	}
	free_attstatsslot(&node_labels);
	free_attstatsslot(&labels);
	if (!broad)
		return false;

	elog(DEBUG1, "GQL selected fixed-star aggregation");
	node_table = quote_qualified_identifier(graph, "nodes");
	edge_table = quote_qualified_identifier(graph, "edges");
	/* A hub's independent arms contribute the product of their matching degrees. */
	appendStringInfoString(sql, "SELECT COALESCE(pg_catalog.sum(");
	for (int i = 0; i < count; i++)
		appendStringInfo(sql, "%sw.n%d%s", i == 0 ? "" : " OPERATOR(pg_catalog.*) ", i,
						 i == 0 ? "::pg_catalog.numeric" : "");
	appendStringInfoString(sql, "), 0)::pg_catalog.int8"
						   " FROM (SELECT CASE WHEN arm.incoming THEN e.target ELSE e.source END AS hub");
	for (int i = 0; i < count; i++)
		appendStringInfo(sql, ", pg_catalog.count(*) FILTER (WHERE arm.branch"
						 " OPERATOR(pg_catalog.=) %d) AS n%d", i, i);
	appendStringInfo(sql, " FROM %s AS e JOIN (VALUES ", edge_table);
	for (int i = 0; i < count; i++)
	{
		const GqlFixedSpoke *spoke = &spokes[i];
		const GqlEdgePattern *edge = spoke->edge;
		bool		incoming = spoke->leaf_left == (edge->direction == GQL_EDGE_OUTGOING);
		int			label = bind_label_filter(plan, &edge->labels, false);
		int			leaf_labels = bind_node_labels(plan, spoke->leaf->labels.names);

		appendStringInfo(sql, "%s($%d, %s, $%d, %d)", i == 0 ? "" : ", ",
						 label, incoming ? "true" : "false", leaf_labels, i);
	}
	appendStringInfo(sql, ") AS arm(label, incoming, labels, branch)"
					 " ON e.label OPERATOR(pg_catalog.=) arm.label"
					 " JOIN %s AS v ON v.id OPERATOR(gql.=) (CASE WHEN arm.incoming THEN e.source ELSE e.target END)"
					 " WHERE v.labels COLLATE pg_catalog.\"C\" OPERATOR(pg_catalog.@>) arm.labels"
					 " GROUP BY 1) AS w JOIN %s AS h ON h.id OPERATOR(gql.=) w.hub", node_table, node_table);
	for (int i = 0; i < count; i++)
		appendStringInfo(sql, "%s w.n%d OPERATOR(pg_catalog.>) 0", i == 0 ? " WHERE" : " AND", i);
	return true;
}

static bool
fixed_count_shared_leaf(const GqlQuery *query, const GqlBindings *bindings)
{
	const GqlPattern *pattern = &query->patterns[0];

	if (!fixed_scalar_count(query) || query->npatterns != 1 || pattern->nedges != 3 ||
		bindings->count != 7 ||
		(pattern->path_mode != GQL_PATH_UNSPECIFIED && pattern->path_mode != GQL_PATH_WALK) ||
		pattern->selector != GQL_SELECT_ALL_PATHS || pattern->local_modes != NIL)
		return false;

	for (int i = 0; i <= 3; i++)
		if (pattern->nodes[i].predicate != NULL ||
			(i < 3 && (pattern->edges[i].predicate != NULL || pattern->edges[i].direction == GQL_EDGE_EITHER)))
			return false;

	if (pattern->edges[0].direction == pattern->edges[2].direction ||
		!same_single_label(&pattern->edges[0].labels, &pattern->edges[2].labels) ||
		!same_single_label(&pattern->nodes[0].labels, &pattern->nodes[3].labels))
		return false;
	if (query->where != NULL)
	{
		const GqlTest *test = &query->where->data.test;
		int			left = pattern->nodes[0].binding;
		int			right = pattern->nodes[3].binding;

		if (query->where->kind != GQL_PREDICATE_TEST || test->comparison != GQL_COMPARE_NE ||
			test->left->kind != GQL_EXPR_GRAPH_ID || test->right_expr == NULL ||
			test->right_expr->kind != GQL_EXPR_GRAPH_ID)
			return false;
		return (test->left->binding == left && test->right_expr->binding == right) ||
			(test->left->binding == right && test->right_expr->binding == left);
	}
	return true;
}

static bool
emit_fixed_shared_leaf_count(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
							 const GqlBindings *bindings, const char *graph, Oid graphid)
{
	const GqlPattern *pattern = &query->patterns[0];
	const GqlEdgePattern *leaf = &pattern->edges[0];
	const GqlEdgePattern *middle = &pattern->edges[1];
	const char *leaf_id;
	const char *inner_id;
	const char *node_table;
	const char *edge_table;
	double		rows;
	AttStatsSlot labels;
	Oid			edges;
	bool		broad;

	if (!fixed_count_shared_leaf(query, bindings))
		return false;
	edges = fixed_aggregate_edge_stats(graph, &rows, &labels);
	if (!OidIsValid(edges))
		return false;
	broad = Min(estimated_label_rows(&leaf->labels, rows, &labels),
				estimated_label_rows(&middle->labels, rows, &labels)) >= Max(GQL_AUTOPLAN_MIN_EDGES, rows / 32);
	free_attstatsslot(&labels);
	if (!broad || !fixed_aggregate_broad_nodes(query, edges, GQL_FIXED_AGG_MIN_INPUT_ROWS, NULL))
		return false;

	elog(DEBUG1, "GQL selected shared fixed-leaf scans");
	leaf_id = edge_endpoint(leaf->direction, true);
	inner_id = edge_endpoint(leaf->direction, false);
	node_table = quote_qualified_identifier(graph, "nodes");
	edge_table = quote_qualified_identifier(graph, "edges");
	/* Qualify each source once, without merging parallel witnesses. */
	appendStringInfo(sql, "WITH leaf_matches AS MATERIALIZED (SELECT g%d.source, g%d.target",
					 leaf->binding, leaf->binding);
	emit_fixed_leaf_source(sql, query, plan, graphid, &pattern->nodes[0], leaf, true,
						   node_table, edge_table, false);
	appendStringInfo(sql, "), middle_matches AS MATERIALIZED (SELECT g%d.source, g%d.target"
					 " FROM %s AS g%d, %s AS g%d, %s AS g%d WHERE ",
					 middle->binding, middle->binding, edge_table, middle->binding,
					 node_table, pattern->nodes[1].binding, node_table, pattern->nodes[2].binding);
	emit_edge_connections(sql, pattern, 1, -1);
	emit_edge_filter(sql, query, plan, graphid, middle, " AND ", -1);
	for (int i = 1; i <= 2; i++)
	{
		const GqlNodePattern *node = &pattern->nodes[i];

		if (has_node_filter(node))
		{
			appendStringInfoString(sql, " AND ");
			emit_node_filter(sql, query, plan, graphid, node, node->binding,
							 bind_label_filter(plan, &node->labels, true), -1);
		}
	}
	appendStringInfo(sql, ") SELECT pg_catalog.count(*)"
					 " FROM leaf_matches AS x JOIN middle_matches AS m ON x.%s OPERATOR(gql.=) m.%s"
					 " JOIN leaf_matches AS y ON y.%s OPERATOR(gql.=) m.%s",
					 inner_id, edge_endpoint(middle->direction, true),
					 inner_id, edge_endpoint(middle->direction, false));
	if (query->where != NULL)
		appendStringInfo(sql, " AND x.%s OPERATOR(gql.<>) y.%s", leaf_id, leaf_id);
	return true;
}

static int
fixed_chain_count_direction(const GqlQuery *query, const GqlBindings *bindings, const char *graph)
{
	const GqlPattern *pattern = &query->patterns[0];
	int			last = pattern->nedges;
	AttStatsSlot labels;
	double		rows;
	Oid			edges;
	double		edge_rows[GQL_QUERY_MAX_EDGE_TERMS];
	double		node_rows[GQL_FIXED_MAX_ENTITIES] = {0};
	double		forward = 0;
	double		backward = 0;
	bool		broad = true;

	if (last < 4 || query->npatterns != 1 || bindings->count != 2 * last + 1 ||
		!fixed_scalar_count(query) || query->where != NULL ||
		(pattern->path_mode != GQL_PATH_UNSPECIFIED && pattern->path_mode != GQL_PATH_WALK) ||
		pattern->selector != GQL_SELECT_ALL_PATHS || pattern->local_modes != NIL)
		return 0;
	for (int i = 0; i <= last; i++)
		if (pattern->nodes[i].predicate != NULL ||
			(i < last && (pattern->edges[i].direction == GQL_EDGE_EITHER ||
						  pattern->edges[i].predicate != NULL)))
			return 0;

	edges = fixed_aggregate_edge_stats(graph, &rows, &labels);
	if (!OidIsValid(edges))
		return 0;
	for (int i = 0; i < last; i++)
	{
		edge_rows[i] = estimated_label_rows(&pattern->edges[i].labels, rows, &labels);
		broad &= edge_rows[i] >= GQL_FIXED_AGG_MIN_INPUT_ROWS;
	}
	free_attstatsslot(&labels);
	if (!broad || !fixed_aggregate_broad_nodes(query, edges, GQL_FIXED_AGG_MIN_LABEL_NODES, node_rows))
		return 0;

	/* Favor the direction with more prefixes per node before another broad edge. */
	for (int i = 1; i < last; i++)
	{
		double		joint = node_rows[pattern->nodes[i].binding];

		if (joint < GQL_FIXED_AGG_MIN_LABEL_NODES)
			return 0;
		if (edge_rows[i] >= joint)
			forward = Max(forward, edge_rows[i - 1] / joint);
		if (edge_rows[i - 1] >= joint)
			backward = Max(backward, edge_rows[i] / joint);
	}
	if (Max(forward, backward) < 8)
		return 0;
	if (forward > backward || (forward == backward && edge_rows[0] <= edge_rows[last - 1]))
		return 1;
	return -1;
}

static bool
emit_fixed_chain_count(StringInfo sql, GqlQuery *query, GqlQueryPlan *plan,
					   const GqlBindings *bindings, const char *graph, Oid graphid)
{
	const GqlPattern *pattern = &query->patterns[0];
	int			direction = fixed_chain_count_direction(query, bindings, graph);
	int			last = pattern->nedges;
	const char *nodes;
	const char *edges;
	const GqlNodePattern *end;

	if (direction == 0)
		return false;
	nodes = quote_qualified_identifier(graph, "nodes");
	edges = quote_qualified_identifier(graph, "edges");
	end = &pattern->nodes[direction > 0 ? last : 0];
	elog(DEBUG1, "GQL selected fixed-chain prefix aggregation");

	/* Carry only the count and endpoint; the suffix cannot distinguish prefixes at that ID. */
	for (int i = 0; i < last; i++)
	{
		const GqlEdgePattern *edge = &pattern->edges[direction > 0 ? i : last - 1 - i];
		const GqlNodePattern *node = &pattern->nodes[direction > 0 ? i : last - i];
		const char *from = edge_endpoint(edge->direction, direction > 0);
		const char *to = edge_endpoint(edge->direction, direction < 0);

		appendStringInfo(sql, "%s w%d(id, multiplicity) AS ", i == 0 ? "WITH" : ",", i);
		if (i == 0)
		{
			emit_counted_leaf(sql, query, plan, graphid, node, edge, direction > 0,
							  nodes, edges, false);
			continue;
		}
		appendStringInfo(sql, "(SELECT g%d.%s, pg_catalog.sum(w%d.multiplicity)"
						 " FROM w%d, %s AS g%d, %s AS g%d"
						 " WHERE w%d.id OPERATOR(gql.=) g%d.id AND g%d.id OPERATOR(gql.=) g%d.%s",
						 edge->binding, to, i - 1, i - 1, nodes, node->binding, edges, edge->binding,
						 i - 1, node->binding, node->binding, edge->binding, from);
		if (has_node_filter(node))
		{
			appendStringInfoString(sql, " AND ");
			emit_node_filter(sql, query, plan, graphid, node, node->binding,
							 bind_label_filter(plan, &node->labels, true), -1);
		}
		emit_edge_filter(sql, query, plan, graphid, edge, " AND ", -1);
		appendStringInfoString(sql, " GROUP BY 1)");
	}
	appendStringInfo(sql, " SELECT COALESCE(pg_catalog.sum(w.multiplicity), 0)::pg_catalog.int8"
					 " FROM w%d AS w, %s AS g%d WHERE w.id OPERATOR(gql.=) g%d.id",
					 last - 1, nodes, end->binding, end->binding);
	if (has_node_filter(end))
	{
		appendStringInfoString(sql, " AND ");
		emit_node_filter(sql, query, plan, graphid, end, end->binding,
						 bind_label_filter(plan, &end->labels, true), -1);
	}
	return true;
}

static int
fixed_count_leaf(const GqlQuery *query, const GqlQueryPlan *plan, const GqlBindings *bindings)
{
	const GqlPattern *pattern = &query->patterns[0];
	const GqlExpr *key = NULL;
	const GqlExpr *entity = NULL;
	bool		count_all = false;
	ListCell   *cell;
	int			last = pattern->nedges;
	bool		leaf_left;
	int			index;

	Assert(!query->quantified && query->mutation == GQL_MUTATION_NONE);
	if (query->fabric_compatibility || query->npatterns != 1 || (last != 2 && last != 3) ||
		bindings->count != 2 * last + 1 || query->distinct || query->where != NULL ||
		query->match_mode == GQL_MATCH_DIFFERENT_EDGES ||
		(pattern->path_mode != GQL_PATH_UNSPECIFIED && pattern->path_mode != GQL_PATH_WALK) ||
		pattern->selector != GQL_SELECT_ALL_PATHS || pattern->local_modes != NIL ||
		query->grouping != GQL_GROUP_EXPLICIT || list_length(query->group_by) != 1 ||
		list_length(query->projections) != 3 || plan->nresult_inputs != 3 ||
		gql_has_page(&query->input_page))
		return 0;

	for (int i = 0; i <= last; i++)
	{
		if (pattern->nodes[i].predicate != NULL)
			return 0;
		if (i < last && (pattern->edges[i].direction == GQL_EDGE_EITHER ||
						 pattern->edges[i].predicate != NULL))
			return 0;
	}
	foreach(cell, query->projections)
	{
		const GqlExpr *expr = lfirst(cell);

		if (expr->kind == GQL_EXPR_PROPERTY && expr->type == INT8OID && key == NULL)
			key = expr;
		else if (gql_is_vertical_aggregate(expr) && expr->aggregate == GQL_AGG_COUNT &&
				 !expr->distinct && expr->operand == NULL && !count_all)
			count_all = true;
		else if (gql_is_vertical_aggregate(expr) && expr->aggregate == GQL_AGG_COUNT &&
				 expr->distinct && expr->operand != NULL && expr->operand->kind == GQL_EXPR_GRAPH_ID &&
				 entity == NULL)
			entity = expr->operand;
		else
			return 0;
	}
	if (key == NULL || entity == NULL || !count_all)
		return 0;

	/* Only the count of matches depends on which leaf witness was used. */
	leaf_left = key->binding == pattern->nodes[last].binding;
	if ((!leaf_left && key->binding != pattern->nodes[0].binding) ||
		entity->binding != pattern->nodes[leaf_left ? 1 : last - 1].binding)
		return 0;
	index = leaf_left ? 0 : last - 1;
	for (int i = 0; i < last; i++)
		if ((i == index || last == 2) &&
			(pattern->edges[i].labels.expr != NULL || list_length(pattern->edges[i].labels.names) != 1))
			return 0;
	return index + 1;
}

static void
emit_fixed_path_candidates(StringInfo sql, GqlQuery *query, const GqlBinding *bindings,
						   int nbindings, GqlQueryPlan *plan, const char *graph, Oid graphid,
						   int index, bool first_path)
{
	const GqlPattern *pattern = &query->patterns[index];
	unsigned int mask = 1U << index;
	int64		limit = fixed_selector_limit(pattern);
	bool		first = true;

	appendStringInfoString(sql, first_path ? " FROM (" : " CROSS JOIN LATERAL (");
	if (limit > 0)
		appendStringInfoString(sql, "SELECT * FROM (");
	appendStringInfoString(sql, "SELECT ");
	for (int i = 0; i < nbindings; i++)
	{
		const GqlBinding *binding = &bindings[i];

		if (!(binding->patterns & mask))
			continue;
		appendStringInfo(sql, "%sg%d.id AS id%d", first ? "" : ", ", i, i);
		first = false;
		if (binding->properties)
			appendStringInfo(sql, ", g%d.properties AS properties%d", i, i);
		if (binding->labels)
			appendStringInfo(sql, ", g%d.%s AS label%d", i, binding->node ? "labels" : "label", i);
		if (binding->endpoints)
			appendStringInfo(sql, ", g%d.source AS source%d, g%d.target AS target%d", i, i, i, i);
	}
	if (limit > 0)
	{
		appendStringInfo(sql, ", pg_catalog.row_number() OVER (PARTITION BY g%d.id, g%d.id ORDER BY ",
						 pattern->nodes[0].binding, pattern->nodes[pattern->nedges].binding);
		for (int i = 0; i < pattern->nedges; i++)
			appendStringInfo(sql, "%sg%d.id", i == 0 ? "" : ", ", pattern->edges[i].binding);
		appendStringInfoString(sql, ") AS path_rank");
	}
	emit_fixed_match(sql, query, bindings, nbindings, plan, graph, graphid, -1, index, false, -1);
	if (limit == 0)
		appendStringInfoString(sql, " LIMIT 0");
	else if (limit > 0)
		appendStringInfo(sql, ") AS ranked WHERE ranked.path_rank OPERATOR(pg_catalog.<=) $%d",
						 bind_value(plan, INT8OID, Int64GetDatum(limit), false));
	appendStringInfo(sql, ") AS s%d", index);
}

static void
emit_cross_path_edge_distinctness(StringInfo sql, const GqlQuery *query, bool *has_where)
{
	for (int p = 1; p < query->npatterns; p++)
	{
		const GqlPattern *right = &query->patterns[p];

		for (int q = 0; q < p; q++)
		{
			const GqlPattern *left = &query->patterns[q];

			for (int i = 0; i < left->nedges; i++)
				for (int j = 0; j < right->nedges; j++)
					emit_different_ids(sql, left->edges[i].binding, right->edges[j].binding, has_where);
		}
	}
}

static void
emit_fixed_selected_match(StringInfo sql, GqlQuery *query, const GqlBinding *bindings,
						  int nbindings, GqlQueryPlan *plan, const char *graph, Oid graphid)
{
	unsigned int selected = 0;
	bool		has_where = false;
	ListCell   *cell;

	if (!fixed_has_path_ranking(query))
	{
		if (plan->counted_pair)
			emit_counted_pair(sql, query, plan, graph, graphid);
		else
			emit_fixed_match(sql, query, bindings, nbindings, plan, graph, graphid, -1, -1, false, -1);
		return;
	}
	for (int n = 0; n < query->npatterns; n++)
	{
		int			p = next_path_in_dependency_order(query, selected, 0);

		emit_fixed_path_candidates(sql, query, bindings, nbindings, plan, graph, graphid, p, n == 0);
		selected |= 1U << p;
		/* Keep the same owner of each shared binding regardless of selection order. */
		for (int i = 0; i < nbindings; i++)
		{
			const GqlBinding *binding = &bindings[i];

			if (pg_rightmost_one_pos32(binding->patterns) != p)
				continue;
			appendStringInfo(sql, " CROSS JOIN LATERAL (SELECT s%d.id%d AS id", p, i);
			if (binding->properties)
				appendStringInfo(sql, ", s%d.properties%d AS properties", p, i);
			if (binding->labels)
				appendStringInfo(sql, ", s%d.label%d AS %s", p, i, binding->node ? "labels" : "label");
			if (binding->endpoints)
				appendStringInfo(sql, ", s%d.source%d AS source, s%d.target%d AS target", p, i, p, i);
			appendStringInfo(sql, ") AS g%d", i);
		}
	}
	for (int i = 0; i < nbindings; i++)
	{
		int			owner = pg_rightmost_one_pos32(bindings[i].patterns);

		for (int p = owner + 1; p < query->npatterns; p++)
			if (bindings[i].patterns & (1U << p))
			{
				appendStringInfo(sql, "%s s%d.id%d OPERATOR(gql.=) g%d.id",
								 has_where ? " AND" : " WHERE", p, i, i);
				has_where = true;
			}
	}
	/* Within-path uniqueness was checked in each candidate subquery. */
	if (query->match_mode == GQL_MATCH_DIFFERENT_EDGES)
		emit_cross_path_edge_distinctness(sql, query, &has_where);
	foreach(cell, query->deferred_pattern_filters)
	{
		appendStringInfoString(sql, has_where ? " AND " : " WHERE ");
		emit_predicate(sql, query, plan, lfirst(cell), graphid, false, -1);
		has_where = true;
	}
	emit_fixed_where(sql, query, plan, graphid, has_where);
}

static bool
needs_quantified_write_batch(const GqlQuery *query, const GqlBindings *bindings)
{
	ListCell   *cell;
	int			target = -1;

	if (!query->quantified || query->mutation == GQL_MUTATION_NONE || query->mutation == GQL_MUTATION_INSERT)
		return false;
	if (query->npatterns > 1 || query->unbounded || query->has_group_where)
		return true;
	foreach(cell, query->patterns[0].repeat_scopes)
	{
		const GqlRepeatedPath *repeat = lfirst(cell);

		if (repeat->parent != NULL)
			return true;
	}
	foreach(cell, query->mutation == GQL_MUTATION_DELETE ? query->delete_targets : query->updates)
	{
		const GqlExpr *expr = query->mutation == GQL_MUTATION_DELETE ?
			lfirst(cell) : ((GqlUpdate *) lfirst(cell))->target;
		int			binding = find_entity(bindings, expr->variable);

		if (binding < 0)
			continue;
		if (target >= 0 && binding != target)
			return true;
		if (query->mutation == GQL_MUTATION_SET &&
			update_needs_rhs_witness(lfirst(cell), bindings, binding))
			return true;
		target = binding;
	}
	if (target >= 0 &&
		(mutation_needs_witness(query->where, bindings, target, true) ||
		 mutation_pattern_needs_witness(&query->patterns[0], bindings, target, true)))
		return true;
	foreach(cell, query->input_page.order_by)
	{
		const GqlOrderKey *key = lfirst(cell);
		const GqlExpr *expr = key->expr;
		int			binding = find_entity(bindings, expr->variable);

		if (expr->kind == GQL_EXPR_AGGREGATE || expr->kind == GQL_EXPR_COMPOUND ||
			(binding >= 0 && bindings->entities[binding].scope != GQL_BIND_SINGLETON &&
			 (expr->kind != GQL_EXPR_VARIABLE ||
			  bindings->entities[binding].scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE)))
			return true;
	}
	foreach(cell, query->projections)
	{
		const GqlExpr *expr = lfirst(cell);
		bool		aggregate = expr->kind == GQL_EXPR_AGGREGATE;
		int			binding;

		if (expr->kind == GQL_EXPR_GROUP_PATHS)
			return true;
		while (expr->kind == GQL_EXPR_AGGREGATE && expr->operand != NULL)
			expr = expr->operand;
		if (expr->kind == GQL_EXPR_COMPOUND)
			return true;
		if (expr->variable == NULL ||
			(aggregate && expr->kind != GQL_EXPR_VARIABLE && !group_member_kind(expr->kind)))
			continue;
		binding = find_entity(bindings, expr->variable);
		if (binding >= 0 && bindings->entities[binding].scope != GQL_BIND_SINGLETON)
			return true;
	}
	return false;
}

static void
check_for_call(const GqlQuery *query, const GqlBindings *bindings)
{
	int			group = find_entity(bindings, query->for_group);

	if (group < 0 && find_declared_path(query, query->for_group, NULL) == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_COLUMN),
				 errmsg("undefined GQL variable \"%s\"", query->for_group)));
	if (group < 0 || bindings->entities[group].scope == GQL_BIND_SINGLETON ||
		bindings->entities[group].scope == GQL_BIND_REPEATED_QUANTIFIED_EDGE ||
		group_parent_levels(bindings->entities[group].owner) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("Fabric-compatible FOR requires a flat GQL group binding")));
	if (find_entity(bindings, query->for_alias) >= 0 || find_declared_path(query, query->for_alias, NULL) != NULL)
		ereport(ERROR,
				(errcode(ERRCODE_DUPLICATE_ALIAS),
				 errmsg("GQL CALL output \"%s\" conflicts with a MATCH variable", query->for_alias)));
}

GqlQueryPlan *
gql_plan_query(GqlQuery *query, const char *graph, Jsonb *parameters,
			   bool chunk_expand, bool shortest_bfs, bool layer_expand,
			   bool fixed_cycle_count, bool fixed_leaf_count)
{
	GqlPattern *pattern = &query->patterns[0];
	GqlEdgePattern *edge = &pattern->edges[0];
	GqlBindings bindings = {0};
	GqlQueryPlan *plan = palloc0(sizeof(GqlQueryPlan));
	StringInfoData sql;
	ListCell   *cell;
	const char *edge_filter = NULL;
	int			expand_nargs = 0;
	int			target = -1;
	GqlMutationEdit edits[GQL_QUERY_MAX_ENTITIES] = {0};
	bool		single_quantified;
	bool		select_paths = pattern->selector != GQL_SELECT_ALL_PATHS;
	GqlShortestBfsSelection bfs_selection = GQL_BFS_NONE;
	bool		bfs_candidate = false;
	Oid			graphid = gql_type_oid("graphid");

	plan->graph = graph;
	plan->parameters = parameters;
	plan->graphid_array = get_array_type(graphid);
	plan->result_inputs = query->projections;
	resolve_window(&query->input_page, &plan->input_window, parameters);
	resolve_window(&query->result_page, &plan->window, parameters);
	if (query->insert != NULL)
	{
		plan_pattern_insert(query, plan, graph, graphid, parameters);
		return finish_write_plan(query, plan);
	}
	resolve_bindings(query, &bindings);
	if (query->for_group != NULL)
		check_for_call(query, &bindings);
	plan_clause_where(query, &bindings);
	query->batch_quantified_mutation = needs_quantified_write_batch(query, &bindings);
	if (query->batch_quantified_mutation && query->requires_shortest_bfs)
	{
		pattern->regular_unbounded_walk = true;
		query->requires_shortest_bfs = false;
	}
	single_quantified = query->quantified && !gql_segmented_path(query);
	resolve_result_layout(query, &bindings, plan);
	if (query->mutation != GQL_MUTATION_NONE)
		resolve_write_order(query, &bindings, plan, graphid);
	else
		foreach(cell, query->input_page.order_by)
		{
			GqlOrderKey *key = lfirst(cell);

			resolve_aggregate_scope(query, &bindings, key->expr);
			if (gql_is_vertical_aggregate(key->expr))
				ereport(ERROR,
						(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
						 errmsg("GQL ORDER BY before RETURN does not support vertical aggregates"),
						 internalerrquery(query->source),
						 internalerrposition(key->expr->position)));
			key->column = append_result_input(query, plan, key->expr);
		}
	for_each_from(cell, plan->result_inputs, list_length(query->projections))
		resolve_result_expr(query, &bindings, lfirst(cell), graphid, false);
	if (single_quantified)
	{
		Bitmapset  *prefix = bms_make_singleton(pattern->nodes[0].binding);
		GqlTermFilter term = {.hop = edge, .first_node = 0};

		if (query->requires_shortest_bfs)
			prefix = bms_add_member(prefix, pattern->nodes[1].binding);
		term.prefix = prefix;

		Assert(edge->binding == 1);
		bfs_selection = gql_shortest_bfs_selection(query, pattern);
		bfs_candidate = query->requires_shortest_bfs ||
			(shortest_bfs && !chunk_expand && bfs_selection != GQL_BFS_NONE &&
			 query->mutation == GQL_MUTATION_NONE);
		if (bfs_candidate)
		{
			/* The frontier ID arrays occupy $1 and, for branched TRAIL, $2. */
			bind_value(plan, get_array_type(graphid), (Datum) 0, true);
			if (edge->direction == GQL_EDGE_EITHER && gql_path_requires_distinct_edges(query, pattern))
				bind_value(plan, INT8ARRAYOID, (Datum) 0, true);
		}
		resolve_inline_predicate(query, &bindings, plan, &edge->predicate, edge->binding,
								 graphid, parameters, &term);
		bms_free(prefix);
		if (has_edge_filter(edge))
		{
			initStringInfo(&sql);
			emit_edge_filter(&sql, query, plan, graphid, edge, " AND ", -1);
			edge_filter = sql.data;
		}
		if (bfs_candidate)
			expand_nargs = plan->nargs;
	}
	resolve_match_predicates(query, &bindings, plan, graphid, parameters, single_quantified);
	if (query->mutation != GQL_MUTATION_NONE)
		target = resolve_mutation(query, &bindings, plan, parameters, graphid, edits);
	foreach(cell, query->projections)
		resolve_result_expr(query, &bindings, lfirst(cell), graphid, true);
	if (query->where != NULL)
		resolve_predicate(query, &bindings, plan, query->where, graphid, parameters, -1, NULL);

	if (query->post_hop_filter != NULL)
		resolve_predicate(query, &bindings, plan, query->post_hop_filter, graphid, parameters, edge->binding, NULL);

	if (bfs_candidate && (query->requires_shortest_bfs ||
						  (query->deferred_pattern_filters == NIL && edge->deferred_predicate == NULL)))
	{
		bool		uses_endpoints = predicate_has_other_variable(edge->predicate, &bindings, edge->binding);

		if (plan_shortest_bfs(query, plan, graph, graphid, edge_filter, uses_endpoints, expand_nargs, bfs_selection))
			return finish_read_plan(query, plan, plan->sql);
	}
	if (query->requires_shortest_bfs)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("unbounded GQL WALK cannot qualify this inline predicate"),
				 errhint("Use the endpoint bindings, current hop or supported path metadata; clause WHERE applies after selection."),
				 internalerrquery(query->source)));

	initStringInfo(&sql);
	if (query->batch_quantified_mutation)
	{
		emit_multi_mutation(&sql, query, &bindings, plan, graph, graphid, edits);
		plan->sql = sql.data;
		return finish_write_plan(query, plan);
	}
	if (query->quantified && (query->npatterns > 1 || query->has_group_where))
	{
		emit_composed_match(&sql, query, plan, &bindings, graph, graphid, NULL);
		return finish_read_plan(query, plan, sql.data);
	}
	if (query->quantified && target >= 0)
	{
		const char *path_source;
		bool		rank_matches = select_paths ||
			(!single_quantified && gql_has_page(&query->input_page));

		if (single_quantified)
		{
			Assert(target == 0 || target == 2);
			emit_paths(&sql, query, plan, graph, graphid, false, edge_filter, false);
			appendStringInfo(&sql, "SELECT p.%s_id", target == 0 ? "start" : "end");
			emit_write_order_inputs(&sql, query, plan);
			appendStringInfoString(&sql, ", ");
			emit_path_qualification(&sql, query, plan, graphid);
			path_source = " FROM paths AS p";
		}
		else
		{
			emit_segmented_paths(&sql, query, plan, &bindings, graph, graphid, bindings.count);
			appendStringInfo(&sql, "SELECT p.g%d_id", target);
			emit_write_order_inputs(&sql, query, plan);
			appendStringInfoString(&sql, ", ");
			emit_segmented_qualification(&sql, query, plan, graphid, rank_matches);
			path_source = " FROM candidates AS p";
		}
		if (rank_matches)
			emit_path_match_order(&sql, query, plan, &bindings, bindings.count);
		appendStringInfoString(&sql, path_source);
		plan->mutation_match_sql = sql.data;
		plan_quantified_write_page(query, plan, 1);
		plan->mutation_ids_arg = bind_value(plan, get_array_type(graphid), (Datum) 0, true);
		initStringInfo(&sql);
		emit_mutation(&sql, query, &bindings, plan, graph, graphid, target, &edits[target]);
		plan->sql = sql.data;
		return finish_write_plan(query, plan);
	}
	if (gql_segmented_path(query))
	{
		plan->reverse_cycle = autoplan_reverse_cycle(query, plan, graph);
		emit_segmented_paths(&sql, query, plan, &bindings, graph, graphid, bindings.count);
		appendStringInfoString(&sql, "SELECT ");
		emit_result_inputs(&sql, query, plan, NULL, -1);
		appendStringInfoString(&sql, ", ");
		emit_segmented_qualification(&sql, query, plan, graphid, true);
		emit_path_match_order(&sql, query, plan, &bindings, bindings.count);
		appendStringInfoString(&sql, " FROM candidates AS p");
		return finish_read_plan(query, plan, sql.data);
	}
	if (query->mutation != GQL_MUTATION_NONE)
	{
		if (query->mutation == GQL_MUTATION_INSERT)
			emit_insert(&sql, query, plan, graph, graphid);
		else if (target < 0)
			emit_multi_mutation(&sql, query, &bindings, plan, graph, graphid, edits);
		else
			emit_mutation(&sql, query, &bindings, plan, graph, graphid, target, &edits[target]);
		plan->sql = sql.data;
		return finish_write_plan(query, plan);
	}
	if (!query->quantified && fixed_cycle_count &&
		emit_fixed_cycle_count(&sql, query, plan, &bindings, graph, graphid))
	{
		plan->sql = sql.data;
		return plan;
	}
	if (!query->quantified && fixed_leaf_count)
	{
		int			leaf;
		Oid			aggregate_edges;
		bool		stage_side = false;

		if (emit_fixed_star_count(&sql, query, plan, &bindings, graph) ||
			emit_fixed_shared_leaf_count(&sql, query, plan, &bindings, graph, graphid) ||
			emit_fixed_chain_count(&sql, query, plan, &bindings, graph, graphid))
		{
			plan->sql = sql.data;
			return plan;
		}
		leaf = fixed_count_leaf(query, plan, &bindings);
		aggregate_edges = leaf != 0 ?
			autoplan_fixed_aggregate(query, graph, &pattern->edges[leaf - 1], &stage_side) : InvalidOid;
		if (OidIsValid(aggregate_edges))
		{
			const char *endpoint = stage_side && pattern->nedges == 2 ?
				edge_endpoint(pattern->edges[2 - leaf].direction, leaf == 1) : NULL;
			GqlFixedAggregateIndexes indexes = {0};

			if (pattern->nedges == 2 || stage_side)
				indexes = fixed_aggregate_indexes(aggregate_edges, endpoint);
			plan->counted_leaf = leaf;
			plan->counted_pair = pattern->nedges == 2 && indexes.label_covering;
			if (stage_side && !indexes.label_covering && (indexes.endpoint || pattern->nedges == 3))
			{
				if (pattern->nedges == 2)
				{
					elog(DEBUG1, "GQL selected fixed-leaf aggregation with batched endpoint probes");
					emit_counted_batched_pairs(&sql, query, plan, graph, graphid,
											   fixed_aggregate_simple_nodes(aggregate_edges));
				}
				else
				{
					elog(DEBUG1, "GQL selected fixed-leaf aggregation with a selective tail");
					emit_counted_tail(&sql, query, plan, graph, graphid);
				}
				return finish_read_plan(query, plan, sql.data);
			}
			elog(DEBUG1, "GQL selected fixed-leaf aggregation%s",
				 plan->counted_pair ? " with endpoint pairs" : "");
		}
	}
	if (query->quantified)
	{
		int			start_arg;
		int			end_arg;
		bool		reuse_layer = layer_expand && !chunk_expand && edge->max_hops >= 3 &&
			select_paths && pattern->selector != GQL_SELECT_ANY_PATHS &&
			pattern->edges[0].direction != GQL_EDGE_EITHER &&
			fixed_shortest_endpoints(query, plan, &start_arg, &end_arg) && !graph_has_active_rls(graph);

		reuse_layer = reuse_layer && autoplan_share_layer(query, plan, graph, start_arg);
		emit_paths(&sql, query, plan, graph, graphid, chunk_expand, edge_filter, reuse_layer);
	}
	appendStringInfoString(&sql, query->distinct && !query->quantified &&
						   !read_has_result_stage(query, plan) ? "SELECT DISTINCT " : "SELECT ");
	emit_result_inputs(&sql, query, plan, NULL, -1);
	if (query->quantified)
	{
		/* Keep every prefix visible to the executor's independent state budget. */
		appendStringInfoString(&sql, ", ");
		emit_path_qualification(&sql, query, plan, graphid);
		if (select_paths)
			emit_path_match_order(&sql, query, plan, &bindings, bindings.count);
		appendStringInfoString(&sql, " FROM paths AS p");
		return finish_read_plan(query, plan, sql.data);
	}
	emit_fixed_selected_match(&sql, query, bindings.entities, bindings.count, plan, graph, graphid);
	if (!read_has_result_stage(query, plan))
	{
		emit_order_by(&sql, query->result_page.order_by, plan, list_length(query->projections), false);
		emit_window(&sql, &query->result_page, &plan->window, plan, 0);
	}
	return finish_read_plan(query, plan, sql.data);
}
