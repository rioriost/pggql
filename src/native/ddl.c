/* SPDX-License-Identifier: MIT */

#include "postgres.h"

#include "access/table.h"
#include "commands/event_trigger.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "nodes/parsenodes.h"

#include "native.h"

PG_FUNCTION_INFO_V1(pg_gql_validate_native_ddl);

Datum
pg_gql_validate_native_ddl(PG_FUNCTION_ARGS)
{
	EventTriggerData *event;
	uint64		i;

	if (!CALLED_AS_EVENT_TRIGGER(fcinfo))
		ereport(ERROR,
				(errcode(ERRCODE_E_R_I_E_EVENT_TRIGGER_PROTOCOL_VIOLATED),
				 errmsg("native layout validation requires an event trigger")));
	event = (EventTriggerData *) fcinfo->context;
	if (strcmp(event->event, "ddl_command_start") == 0)
	{
		if (IsA(event->parsetree, AlterTableStmt))
		{
			AlterTableStmt *statement = (AlterTableStmt *) event->parsetree;
			ListCell   *cell;

			foreach(cell, statement->cmds)
			{
				AlterTableCmd *command = lfirst_node(AlterTableCmd, cell);
				const char *am;

				if (command->subtype != AT_SetAccessMethod)
					continue;
				am = command->name != NULL ? command->name : default_table_access_method;
				if (strcmp(am, "graph_node_am") == 0 || strcmp(am, "graph_edge_am") == 0)
					ereport(ERROR,
							(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
							 errmsg("conversion to a pggql native access method is not supported"),
							 errhint("Create a native table and copy logical rows instead.")));
			}
		}
		PG_RETURN_NULL();
	}
	if (SPI_connect() != SPI_OK_CONNECT)
		elog(ERROR, "could not connect to SPI for native layout validation");
	if (SPI_execute(
			"SELECT DISTINCT d.objid "
			"FROM pg_catalog.pg_event_trigger_ddl_commands() AS d "
			"JOIN pg_catalog.pg_class AS c ON c.oid = d.objid "
			"JOIN pg_catalog.pg_am AS a ON a.oid = c.relam "
			"WHERE d.classid = 'pg_catalog.pg_class'::pg_catalog.regclass "
			"AND a.amname IN ('graph_node_am', 'graph_edge_am')", true, 0) != SPI_OK_SELECT)
		elog(ERROR, "could not inspect native DDL commands");
	for (i = 0; i < SPI_processed; i++)
	{
		bool		isnull;
		Oid			oid = DatumGetObjectId(SPI_getbinval(SPI_tuptable->vals[i],
														 SPI_tuptable->tupdesc, 1, &isnull));
		Relation	rel;

		if (isnull)
			elog(ERROR, "native DDL command has no relation OID");
		rel = table_open(oid, AccessShareLock);
		gql_native_check_relation(rel);
		table_close(rel, AccessShareLock);
	}
	SPI_finish();
	PG_RETURN_NULL();
}
