# SPDX-License-Identifier: MIT
use strict;
use warnings;
use FindBin;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;
use IPC::Run qw(run);

my $node = PostgreSQL::Test::Cluster->new('client');
$node->init;
$node->append_conf('postgresql.conf', "max_prepared_transactions = 2");
$node->start;
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql;
    -- §4.6.2 D6. The same write can run during Bind, Execute or FunctionCall.
    -- Invoke the second request through an extra PL frame as well as directly.
    CREATE SCHEMA d6;
    CREATE TABLE d6.queue(k int, xid xid8 DEFAULT pg_current_xact_id());
    CREATE TABLE d6.firings(stage text PRIMARY KEY, rejected boolean NOT NULL);
    CREATE FUNCTION d6.answer() RETURNS boolean LANGUAGE plpgsql AS $$
    DECLARE got boolean;
    BEGIN
        SELECT v INTO STRICT got FROM gql.request('RETURN TRUE AS v') t(v boolean);
        RETURN got;
    END $$;
    CREATE FUNCTION d6.enqueue(k int) RETURNS int LANGUAGE plpgsql AS $$
    BEGIN
        IF d6.answer() IS NOT TRUE THEN RAISE EXCEPTION 'missing prior request'; END IF;
        INSERT INTO d6.queue VALUES (k);
        RETURN k;
    END $$;
    CREATE DOMAIN d6.incoming AS int CHECK (d6.enqueue(VALUE) = VALUE);
    CREATE FUNCTION d6.observe() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE got boolean; rejected boolean := false; cur refcursor;
    BEGIN
        IF NEW.xid <> pg_current_xact_id() THEN RAISE EXCEPTION 'different transaction'; END IF;
        BEGIN
            IF NEW.k = 1 THEN
                SELECT v INTO STRICT got FROM gql.request('RETURN TRUE AS v') t(v boolean);
            ELSIF NEW.k = 2 THEN
                SELECT d6.answer() INTO got;
            ELSE
                OPEN cur FOR SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean);
                FETCH cur INTO got;
                CLOSE cur;
            END IF;
            IF got IS NOT TRUE THEN RAISE EXCEPTION 'missing trigger result'; END IF;
        EXCEPTION WHEN SQLSTATE '25000' THEN
            IF SQLERRM <> 'cannot start a GQL request during transaction termination' THEN RAISE; END IF;
            rejected := true;
        END;
        INSERT INTO d6.firings VALUES (TG_NAME, rejected);
        RETURN NEW;
    END $$;
    CREATE TRIGGER bef BEFORE INSERT ON d6.queue FOR EACH ROW EXECUTE FUNCTION d6.observe();
    CREATE TRIGGER aft AFTER INSERT ON d6.queue FOR EACH ROW EXECUTE FUNCTION d6.observe();
    CREATE CONSTRAINT TRIGGER final AFTER INSERT ON d6.queue DEFERRABLE INITIALLY DEFERRED
        FOR EACH ROW EXECUTE FUNCTION d6.observe();
    CREATE ROLE limited_client;
    GRANT USAGE ON SCHEMA gql TO limited_client;
    GRANT CREATE ON DATABASE postgres TO limited_client;
    REVOKE EXECUTE ON FUNCTION gql._fresh_id() FROM PUBLIC;
    CREATE ROLE host_policy_reader NOSUPERUSER NOBYPASSRLS;
    SELECT gql.request('CREATE GRAPH client_host_policy ANY');
    SELECT gql.request('USE client_host_policy INSERT (:Probe)');
    SELECT gql.request('CREATE GRAPH client_rows ANY');
    SELECT gql.request('USE client_rows INSERT (:Two),(:Two)');
    SELECT gql.request('CREATE GRAPH client_no_usage ANY');
    SELECT gql.request('CREATE GRAPH client_no_select ANY');
    GRANT SELECT ON client_no_usage._graph, client_no_usage.nodes,
        client_no_usage.edges TO host_policy_reader;
    GRANT USAGE ON SCHEMA client_no_select TO host_policy_reader;
    GRANT SELECT ON client_no_select._graph, client_no_select.nodes TO host_policy_reader;
    GRANT USAGE ON SCHEMA gql, client_host_policy, client_rows TO host_policy_reader;
    GRANT SELECT ON client_host_policy._graph, client_host_policy.nodes,
        client_host_policy.edges, client_rows._graph, client_rows.nodes,
        client_rows.edges TO host_policy_reader;
    CREATE SEQUENCE client_host_policy.visits;
    GRANT USAGE, SELECT ON SEQUENCE client_host_policy.visits TO host_policy_reader;
    CREATE FUNCTION client_host_policy.visible_probe() RETURNS boolean
        LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $$
    DECLARE
        policy_error text := current_setting('pggql_test.host_policy_error', true);
    BEGIN
        PERFORM nextval('client_host_policy.visits');
        IF policy_error = 'on' THEN
            RAISE SQLSTATE '22012' USING MESSAGE = 'host SELECT policy after COUNT warning';
        ELSIF policy_error = 'detail' THEN
            RAISE SQLSTATE '22012' USING MESSAGE = 'host SELECT policy after COUNT warning',
                DETAIL = 'Status: error: data exception - division by zero';
        ELSIF policy_error IN ('avg0', 'caught_avg') THEN
            BEGIN
                PERFORM gql._avg_exact(v,0) FROM (VALUES (1::numeric),(0),(0)) t(v);
                RAISE EXCEPTION 'expected a nonzero average rounded to zero';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                IF policy_error <> 'caught_avg' THEN RAISE; END IF;
            END;
        ELSIF policy_error = 'avg19' THEN
            PERFORM gql._avg_exact(v,19) FROM (VALUES (1e-19::numeric),(0),(0)) t(v);
        ELSIF policy_error = 'avg16383' THEN
            PERFORM gql._avg_exact(v,16383) FROM (VALUES (1e-16383::numeric),(0),(0)) t(v);
        ELSIF policy_error = 'sum' THEN
            PERFORM gql._request_sum_int4(v) FROM (VALUES (9223372036854775807::numeric),(1)) t(v);
        ELSIF policy_error = 'divide' THEN
            PERFORM gql._divide_exact(1::numeric,0::numeric,true);
        -- The arithmetic helpers take GQL_SCALAR_DIVIDE (15).
        ELSIF policy_error = 'exact' THEN
            PERFORM gql._request_exact_arithmetic(1::numeric,0::numeric,15);
        ELSIF policy_error = 'float' THEN
            PERFORM gql._request_float_arithmetic(1::float8,0::float8,15);
        ELSIF policy_error = 'wrong_id' THEN
            PERFORM gql._request_exact_arithmetic(1::numeric,0::numeric,15,0::bigint);
        ELSIF policy_error = 'operand' THEN
            PERFORM gql._set_function_operand(NULL::integer,true);
        ELSIF policy_error = 'rows' THEN
            PERFORM v FROM gql.query('client_rows', 'MATCH (n:Two) RETURN GRAPH_ID(n) AS v',
                                     p_max_rows => 1) t(v gql.graphid);
        ELSIF policy_error = 'typed_rows' THEN
            PERFORM v FROM gql.query_typed('client_rows', 'MATCH (n:Two) RETURN GRAPH_ID(n) AS v',
                                           ARRAY[]::gql.parameter[], p_max_rows => 1) t(v gql.graphid);
        ELSIF policy_error = 'bounds' THEN
            PERFORM v FROM gql.query('client_rows', 'RETURN CAST(''abc'' AS STRING(1)) AS v') t(v text);
        ELSIF policy_error IN ('typed_bounds', 'caught_bounds') THEN
            BEGIN
                PERFORM v FROM gql.query_typed('client_rows', 'RETURN CAST(''abc'' AS STRING(1)) AS v',
                                               ARRAY[]::gql.parameter[]) t(v text);
                RAISE EXCEPTION 'expected a direct SQL assignment failure';
            EXCEPTION WHEN string_data_right_truncation THEN
                IF policy_error <> 'caught_bounds' THEN RAISE; END IF;
            END;
        ELSIF policy_error = 'node_graph' THEN
            PERFORM gql.pack_node_reference('missing_host_graph', '999');
        ELSIF policy_error = 'node_id' THEN
            PERFORM gql.pack_node_reference('client_rows', '999');
        ELSIF policy_error = 'edge_graph' THEN
            PERFORM gql.pack_edge_reference('missing_host_graph', '999');
        ELSIF policy_error = 'edge_id' THEN
            PERFORM gql.pack_edge_reference('client_rows', '999');
        ELSIF policy_error = 'no_usage' THEN
            PERFORM gql.pack_node_reference('client_no_usage', '999');
        ELSIF policy_error = 'no_select' THEN
            PERFORM gql.pack_edge_reference('client_no_select', '999');
        END IF;
        RETURN true;
    END $$;
    ALTER TABLE client_host_policy.nodes ENABLE ROW LEVEL SECURITY;
    CREATE POLICY visible_probe ON client_host_policy.nodes FOR SELECT TO host_policy_reader
        USING (client_host_policy.visible_probe());
    ALTER ROLE host_policy_reader SET pg_gql.home_graph TO 'client_host_policy';
    CREATE TABLE gated (id integer);
    CREATE FUNCTION block_commit() RETURNS trigger AS $$
    BEGIN
        PERFORM pg_advisory_xact_lock(80193);
        RETURN NEW;
    END $$ LANGUAGE plpgsql;
    CREATE CONSTRAINT TRIGGER gated_commit AFTER INSERT ON gated
        DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION block_commit();
    CREATE SEQUENCE warning_steps;
    CREATE FUNCTION block_request() RETURNS event_trigger AS $$
    BEGIN
        IF current_query() LIKE '%request_lost%' THEN
            PERFORM pg_advisory_xact_lock(80193);
        ELSIF current_query() LIKE '%warning_victim%' THEN
            -- Sequence advances survive rollback. The first CREATE must run
            -- and the third must never reach the event trigger.
            IF nextval('public.warning_steps') = 2 THEN
                RAISE SQLSTATE '42501' USING MESSAGE = 'denied after graph warning';
            END IF;
        END IF;
    END $$ LANGUAGE plpgsql;
    CREATE EVENT TRIGGER gated_request ON ddl_command_start
        WHEN TAG IN ('CREATE SCHEMA') EXECUTE FUNCTION block_request();
});
my $exe = PostgreSQL::Test::Utils::tempdir() . '/client';
chomp(my $inc = `pg_config --includedir`);
chomp(my $lib = `pg_config --libdir`);
command_ok(['cc', '-Wall', '-Wextra', '-Werror', "-I$inc", "$FindBin::RealBin/../client.c",
            "-L$lib", "-Wl,-rpath,$lib", '-lpq', '-o', $exe], 'build the libpq client');
my ($out, $err);
ok(run([$exe, $node->connstr('postgres'), '--warning'], '>', \$out, '2>', \$err),
   'catalog and nested diagnostics reach the client and leave the next outcome clean') or diag($err);
note $out;
ok(run([$exe, $node->connstr('postgres')], '>', \$out, '2>', \$err), 'client probe succeeds')
    or diag($err);
is_deeply([split /\n/, $out], ['implicit termination', 'deferred failure', 'aborted and recovered',
          'access denied',
          'transaction integrity rollback', 'commit priority', 'catalog snapshot',
          'snapshot graph pin', 'prepared graph pin',
          'request interrupted', 'commit interrupted'], 'all transaction diagnostics reached');
# §4.6.4. An external PostgreSQL transaction manager can terminate an
# encompassing transaction in a different session. The same decision
# applies to SQL data and graph catalog changes made in that transaction.
$node->safe_psql('postgres', 'CREATE TABLE coordinator_log (id integer PRIMARY KEY)');
for my $action ('ROLLBACK', 'COMMIT')
{
    my $id = lc($action);
    my $name = "host_$id";
    $node->safe_psql('postgres', qq{
        BEGIN;
        INSERT INTO coordinator_log VALUES (1);
        SELECT gql.request('CREATE GRAPH $name ANY');
        PREPARE TRANSACTION '$name';
    });
    is($node->safe_psql('postgres', qq{
        SELECT count(*), to_regnamespace('$name') IS NULL, NOT EXISTS (SELECT FROM coordinator_log)
          FROM pg_prepared_xacts WHERE gid = '$name';
    }), '1|t|t', "$action waits for a coordinator decision without publishing either write");
    $node->safe_psql('postgres', "$action PREPARED '$name'");
    is($node->safe_psql('postgres', qq{
        SELECT to_regnamespace('$name') IS NOT NULL, EXISTS (SELECT FROM coordinator_log),
               NOT EXISTS (SELECT FROM pg_prepared_xacts WHERE gid = '$name');
    }), $action eq 'COMMIT' ? 't|t|t' : 'f|f|t', "$action PREPARED applies to SQL and GQL together");
}
my ($rc, $trace, $errors) = $node->psql('postgres', q{
    BEGIN;
    INSERT INTO coordinator_log VALUES (2);
    SELECT gql.request('CREATE GRAPH host_failed ANY');
    \set ON_ERROR_STOP off
    SELECT gql.request('SESSION SET TABLE $bad = TABLE { RETURN 1 AS a, 2 AS a }');
    \echo :SQLSTATE
    SELECT 1;
    \echo :SQLSTATE
    PREPARE TRANSACTION 'host_failed';
    \set ON_ERROR_STOP on
    SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
});
is_deeply([$rc,$trace], [0, "42000\n25P02\nt"],
          'a failed program aborts host work before prepare and the connection recovers') or diag $errors;
is($node->safe_psql('postgres', q{
    SELECT NOT EXISTS (SELECT FROM pg_prepared_xacts WHERE gid = 'host_failed'),
           to_regnamespace('host_failed') IS NULL, NOT EXISTS (SELECT FROM coordinator_log WHERE id = 2);
}), 't|t|t', 'a failed transaction cannot leave a prepared branch or either provisional write');

$node->stop;
done_testing();
