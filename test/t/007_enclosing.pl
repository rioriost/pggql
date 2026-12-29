# SPDX-License-Identifier: MIT
# §§4.6.1, 4.6.2 and 4.6.4. Compare recovery by the SQL host with an
# unhandled request error. Observe both the SQL rows and the GQL catalog
# from an independent connection before and after the coordinator acts.
use strict;
use warnings;

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More tests => 66;

my $node = PostgreSQL::Test::Cluster->new('enclosing');
$node->init;
$node->append_conf('postgresql.conf', 'max_prepared_transactions = 2');
$node->start;
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql;
    CREATE TABLE host_log (id text PRIMARY KEY);
});

my $id = 0;
sub exercise
{
    my ($level, $state, $form, $action) = @_;
    my $recover = $form eq 'savepoint' || $form eq 'catch';
    my $explicit = $form eq 'savepoint' || $form eq 'abandon';
    my $gid = 'branch_' . ++$id;
    my ($before, $inside, $after, $victim) = map { $_ . "_$gid" } qw(a b c victim);
    my $stale = $state eq '40001';
    my $source = $stale ? "DROP GRAPH $victim" : 'RETURN 1/0 AS v';
    my $call = $stale ? "gql.request('$source')" : "v FROM gql.request('$source') AS t(v numeric)";
    my $message = $stale ? 'GQL graph metadata is newer than the active snapshot' : 'division by zero';
    my $reader = $node->background_psql('postgres');

    # Inspect features outside the reader. Do not lock the victim in the
    # reader until the other backend has committed its replacement.
    my $setup = $node->safe_psql('postgres', qq{
        SELECT gql.request('CREATE GRAPH $victim ANY');
        SELECT '$victim._graph'::regclass::oid,
               coalesce((SELECT string_agg(feature_id, ',' ORDER BY feature_id)
                         FROM gql.flag('$source')), '-');
    });
    my ($oid, $flags) = split /\|/, $setup;
    is($flags, $stale ? 'GC04' : '-', 'failure uses only profile features');
    my $ids = $reader->query_safe(qq{
        SET client_min_messages = warning;
        BEGIN ISOLATION LEVEL $level;
        INSERT INTO host_log VALUES ('$before');
        SELECT gql.request('CREATE GRAPH $before ANY');
        SELECT pg_current_xact_id() AS xid, pg_backend_pid() AS pid \\gset
        SELECT :xid, :pid, current_setting('transaction_isolation');
    });
    my ($xid, $pid) = split /\|/, $ids;
    my $chosen = lc($level);
    like($ids, qr/^\d+\|\d+\|\Q$chosen\E$/, 'outer XID, backend and isolation');
    my $replacement = $node->safe_psql('postgres', qq{
        SET lock_timeout = '5s';
        SELECT gql.request('CREATE OR REPLACE GRAPH $victim ANY');
        SELECT '$victim._graph'::regclass::oid, pg_backend_pid() <> $pid;
    });
    my ($new_oid, $peer) = split /\|/, $replacement;
    ok($peer eq 't' && $new_oid =~ /^\d+$/ && $new_oid ne $oid, 'peer replaced the victim');

    my $written = qq{
        EXISTS (SELECT FROM host_log WHERE id = '$inside') AND
        to_regclass('$inside._graph') IS NOT NULL
    };
    my $fault;
    if ($explicit)
    {
        is($reader->query_safe(qq{
            SAVEPOINT inner_sp;
            INSERT INTO host_log VALUES ('$inside');
            SELECT gql.request('CREATE GRAPH $inside ANY');
            SELECT $written;
        }), 't', 'both inner writes succeeded before the failing request');
        $fault = "SELECT $call;";
    }
    else
    {
        # The boolean survives PL/pgSQL's rollback of the exception block.
        # Do not accept a matching SQLSTATE from the setup statements.
        my $handle = $recover ? "INSERT INTO host_log VALUES ('$after');" : 'RAISE;';
        $fault = qq{
            DO \$\$
            DECLARE
                reached boolean := false;
            BEGIN
                INSERT INTO host_log VALUES ('$inside');
                PERFORM gql.request('CREATE GRAPH $inside ANY');
                reached := ($written);
                PERFORM $call;
                RAISE EXCEPTION 'failing request succeeded';
            EXCEPTION WHEN SQLSTATE '$state' THEN
                IF NOT reached OR SQLERRM <> '$message' THEN
                    RAISE EXCEPTION 'unexpected failure in nested block';
                END IF;
                $handle
            END \$\$;
        };
    }
    my $view = qq{
        SELECT to_regnamespace('$before') IS NOT NULL,
               to_regnamespace('$inside') IS NOT NULL,
               to_regnamespace('$after') IS NOT NULL,
               EXISTS (SELECT FROM host_log WHERE id = '$before'),
               EXISTS (SELECT FROM host_log WHERE id = '$inside'),
               EXISTS (SELECT FROM host_log WHERE id = '$after');
    };
    my $kept = 't|f|f|t|f|t';
    my $empty = 'f|f|f|f|f|f';
    my $restore = $form eq 'savepoint' ? qq{
        ROLLBACK TO inner_sp;
        RELEASE inner_sp;
        INSERT INTO host_log VALUES ('$after');
    } : '';
    my $later = qq{
        DO \$\$ BEGIN
            BEGIN
                PERFORM gql.request('CREATE GRAPH $after ANY');
                RAISE EXCEPTION 'procedure succeeded after rollback was requested';
            EXCEPTION WHEN SQLSTATE '25P02' THEN
                ASSERT SQLERRM='cannot start a GQL procedure after a failed GQL procedure', SQLERRM;
            END;
        END \$\$;
    };
    my $resume = $recover ? qq{
        $restore
        $later
        SELECT pg_current_xact_id() = :'xid'::xid8;
        $view
    } : '';
    my $finish = $action eq 'PREPARE' ? "PREPARE TRANSACTION '$gid'" : 'COMMIT';
    # Capture the failing statement and recovery in one exchange. Background
    # psql retains stderr from a failed query until the connection closes.
    my ($trace, $failed) = $reader->query(qq{
        \\set ON_ERROR_STOP off
        $fault
        \\if :ERROR
            \\echo :SQLSTATE :LAST_ERROR_MESSAGE
        \\else
            \\echo :SQLSTATE
        \\endif
        SELECT 'alive';
        \\echo :SQLSTATE
        \\set ON_ERROR_STOP on
        $resume
        \\set ON_ERROR_STOP off
        \\set QUIET off
        $finish;
        \\if :ERROR
            \\echo :SQLSTATE :LAST_ERROR_MESSAGE
        \\endif
        \\set QUIET on
        \\set ON_ERROR_STOP on
        SELECT v, pg_current_xact_id_if_assigned() IS NULL
        FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
    });
    $reader->quit;
    my $caught = $form eq 'catch';
    ok($failed, 'the request or transaction end returns an error');
    my @lines = split /\n/, $trace;
    my @expected = $caught ? ('00000', 'alive', '00000') : ("$state $message", '25P02');
    is_deeply([splice @lines, 0, scalar @expected], \@expected, 'request diagnostic and host state');
    is_deeply([splice @lines, 0, 2], ['t', $kept], 'outer XID and only the surviving writes')
        if $recover;
    is(shift @lines, '40000 cannot commit after a failed GQL procedure',
       'recovery cannot publish or prepare the enclosing transaction') if $recover;
    is_deeply(\@lines, [$recover ? () : 'ROLLBACK', 't|t'],
              'transaction end and a fresh request');

    my $branch = qq{
        SELECT count(*), count(*) FILTER (WHERE transaction::text = '$xid')
        FROM pg_prepared_xacts WHERE gid = '$gid';
    };
    is($node->safe_psql('postgres', $branch . $view),
       "0|0\n$empty", 'branch identity and unpublished writes');
    is($node->safe_psql('postgres', qq{
        $branch
        $view
        SELECT '$victim._graph'::regclass::oid = $new_oid;
    }), "0|0\n$empty\nt", 'final SQL rows, catalog and peer replacement');
}

for my $level ('READ UNCOMMITTED', 'READ COMMITTED', 'REPEATABLE READ', 'SERIALIZABLE')
{
    my @states = ('22012');
    push @states, '40001' if $level eq 'REPEATABLE READ' || $level eq 'SERIALIZABLE';
    for my $state (@states)
    {
        for my $form ('savepoint', 'catch', 'abandon', 'rethrow')
        {
            my $recover = $form eq 'savepoint' || $form eq 'catch';
            for my $action ('PREPARE', 'COMMIT')
            {
                subtest "$level $state $form $action" => sub {
                    plan tests => 8 + ($form eq 'savepoint' || $form eq 'abandon' ? 1 : 0)
                                    + ($recover ? 2 : 0);
                    exercise($level, $state, $form, $action);
                };
            }
        }
    }
}

# §§4.7.3 and 4.6.2. The host catches 42501 in both cases. A missing
# privilege on a storage helper prevents the procedure from starting,
# while an event trigger can reject a DROP already in progress.
my $original = $node->safe_psql('postgres', q{
    CREATE ROLE drop_owner;
    GRANT USAGE ON SCHEMA gql TO drop_owner;
    GRANT CREATE ON DATABASE postgres TO drop_owner;
    SET ROLE drop_owner;
    SELECT gql.request('CREATE GRAPH drop_target ANY');
    RESET ROLE;
    SELECT 'drop_target._graph'::regclass::oid;
    CREATE FUNCTION deny_drop() RETURNS event_trigger LANGUAGE plpgsql AS $$
    BEGIN
        RAISE insufficient_privilege USING MESSAGE = 'drop in progress';
    END $$;
    CREATE EVENT TRIGGER deny_drop ON ddl_command_start
        WHEN TAG IN ('DROP TABLE') EXECUTE FUNCTION deny_drop();
    CREATE FUNCTION try_drop(src text) RETURNS text LANGUAGE plpgsql AS $$
    BEGIN
        PERFORM gql.request(src);
        RAISE EXCEPTION 'unexpected success for %', src;
    EXCEPTION
        WHEN insufficient_privilege THEN RETURN SQLSTATE || ' ' || SQLERRM;
        WHEN SQLSTATE '25G03' THEN RETURN SQLSTATE;
    END $$;
});
for my $helper ('_check_graph(text,boolean)', '_graph_storage_version(text,boolean,boolean)', '')
{
    my ($func) = split /\(/, $helper;
    my $revoke = $helper ? "REVOKE EXECUTE ON FUNCTION gql.$helper FROM PUBLIC;" : '';
    my $restore = $helper ? "GRANT EXECUTE ON FUNCTION gql.$helper TO PUBLIC;" : '';
    my $message = $helper ? "permission denied for function $func" : 'drop in progress';
    my $state = $helper ? '00000' : '40000';
    my $visible = $helper ? 't|t|t' : 'f|f|t';
    if ($helper)
    {
        is($node->safe_psql('postgres', qq{
            BEGIN;
            $revoke
            SET LOCAL ROLE drop_owner;
            SELECT gql.request('DROP GRAPH IF EXISTS drop_absent');
            SELECT gql.request('CREATE OR REPLACE GRAPH drop_absent ANY');
            SELECT to_regclass('drop_absent._graph') IS NOT NULL;
            ROLLBACK;
        }), 't', "missing optional target needs no $func");
    }
    for my $src ('DROP GRAPH drop_target', 'DROP GRAPH IF EXISTS drop_target',
                 'CREATE OR REPLACE GRAPH drop_target ANY',
                 'DROP GRAPH drop_target CREATE GRAPH drop_target ANY')
    {
        subtest "$message / $src" => sub {
            plan tests => 2;
            my $marker = 'prior_' . ++$id;
            my ($rc, $out, $err) = $node->psql('postgres', qq{
                \\set ON_ERROR_STOP on
                BEGIN;
                INSERT INTO host_log VALUES ('$marker');
                SELECT gql.request('CREATE GRAPH $marker ANY');
                $revoke
                SET LOCAL ROLE drop_owner;
                SELECT try_drop('$src');
                RESET ROLE;
                $restore
                \\set ON_ERROR_STOP off
                COMMIT;
                \\echo :SQLSTATE
            });
            is_deeply([$rc, $out], [0, "42501 $message\n$state"], 'caught diagnostic and commit')
                or diag $err;
            is($node->safe_psql('postgres', qq{
                SELECT EXISTS (SELECT FROM host_log WHERE id = '$marker'),
                       to_regclass('$marker._graph') IS NOT NULL,
                       'drop_target._graph'::regclass::oid = $original;
            }), $visible, 'prior SQL and GQL writes and original target identity');
        };
    }
}
for my $helper ('_check_graph(text,boolean)', '_graph_storage_version(text,boolean,boolean)',
                'create_graph(text)')
{
    my ($func) = split /\(/, $helper;
    my $statement = $func eq 'create_graph' ? 'CREATE GRAPH drop_absent ANY' : 'DROP GRAPH drop_target';
    my $denied = "42501 permission denied for function $func";
    is($node->safe_psql('postgres', qq{
        REVOKE EXECUTE ON FUNCTION gql.$helper FROM PUBLIC;
        BEGIN READ ONLY;
        SET LOCAL ROLE drop_owner;
        SELECT try_drop('$statement');
        SELECT try_drop('CREATE OR REPLACE GRAPH drop_target ANY');
        ROLLBACK;
        GRANT EXECUTE ON FUNCTION gql.$helper TO PUBLIC;
        BEGIN READ ONLY;
        SET LOCAL ROLE drop_owner;
        SELECT try_drop('$statement');
        ROLLBACK;
    }), "$denied\n$denied\n25G03", "check $func before read-only execution");
}
is($node->safe_psql('postgres', q{
    DROP EVENT TRIGGER deny_drop;
    SET ROLE drop_owner;
    SELECT gql.request('DROP GRAPH drop_target');
    SELECT to_regnamespace('drop_target') IS NULL;
}), 't', 'owner can drop the same target after restoring privileges and removing the trigger');
$node->stop;
