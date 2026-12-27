# SPDX-License-Identifier: MIT
# §§4.6.1, 4.6.2 and 4.6.4. Compare recovery by the SQL host with an
# unhandled request error. Observe both the SQL rows and the GQL catalog
# from an independent connection before and after the coordinator acts.
use strict;
use warnings;

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More tests => 48;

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
    my $kept = 't|f|t|t|f|t';
    my $empty = 'f|f|f|f|f|f';
    my $restore = $form eq 'savepoint' ? qq{
        ROLLBACK TO inner_sp;
        RELEASE inner_sp;
        INSERT INTO host_log VALUES ('$after');
    } : '';
    my $resume = $recover ? qq{
        $restore
        SELECT gql.request('CREATE GRAPH $after ANY');
        SELECT pg_current_xact_id() = :'xid'::xid8;
        $view
    } : '';
    my $finish = $recover || $action eq 'PREPARE' ? "PREPARE TRANSACTION '$gid'" : 'COMMIT';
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
        \\set QUIET off
        $finish;
        \\set QUIET on
        SELECT v, pg_current_xact_id_if_assigned() IS NULL
        FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
    });
    $reader->quit;
    my $caught = $form eq 'catch';
    is(!!$failed, !$caught, 'only the handler absorbs the error');
    my @lines = split /\n/, $trace;
    my @expected = $caught ? ('00000', 'alive', '00000') : ("$state $message", '25P02');
    is_deeply([splice @lines, 0, scalar @expected], \@expected, 'request diagnostic and host state');
    is_deeply([splice @lines, 0, 2], ['t', $kept], 'outer XID and only the surviving writes')
        if $recover;
    is_deeply(\@lines, [$recover ? 'PREPARE TRANSACTION' : 'ROLLBACK', 't|t'],
              'actual command tag and a fresh request');

    my $branch = qq{
        SELECT count(*), count(*) FILTER (WHERE transaction::text = '$xid')
        FROM pg_prepared_xacts WHERE gid = '$gid';
    };
    is($node->safe_psql('postgres', $branch . $view),
       ($recover ? '1|1' : '0|0') . "\n$empty", 'branch identity and unpublished writes');
    if ($recover)
    {
        is($node->safe_psql('postgres', qq{
            SELECT pg_backend_pid() <> $pid;
            $action PREPARED '$gid';
        }), 't', 'independent coordinator');
    }
    my $published = $recover && $action eq 'COMMIT' ? $kept : $empty;
    is($node->safe_psql('postgres', qq{
        $branch
        $view
        SELECT '$victim._graph'::regclass::oid = $new_oid;
    }), "0|0\n$published\nt", 'final SQL rows, catalog and peer replacement');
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
            for my $action ($recover ? ('COMMIT', 'ROLLBACK') : ('PREPARE', 'COMMIT'))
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
$node->stop;
