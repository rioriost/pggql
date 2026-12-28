# SPDX-License-Identifier: MIT

use strict;
use warnings;

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('statement_snapshot');
$node->init;
$node->start;
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql;
    SELECT gql.request('CREATE GRAPH statement_image ANY');
});
my $read = q{USE statement_image MATCH () RETURN TRUE AS v};
my $identity = q{
    SELECT 'statement_image._graph'::regclass::oid,
           col_description('statement_image._graph'::regclass, 2);
};
my $original = $node->safe_psql('postgres', $identity);
my $writer = $node->background_psql('postgres');
my $reader = $node->background_psql('postgres');
my $writer_identity = $writer->query_safe(q{
    SET client_min_messages = warning;
    BEGIN;
    DO $$ BEGIN PERFORM pg_advisory_xact_lock(804631); END $$;
    SELECT pg_backend_pid(), pg_current_xact_id();
});
like($writer_identity, qr/^\d+\|\d+$/, 'the gate holder has a real writer XID');
my ($writer_pid, $writer_xid) = split /\|/, $writer_identity;
my $reader_pid = $reader->query_safe(q{
    SET client_min_messages = warning;
    SET lock_timeout = '10s';
    SET statement_timeout = '20s';
    BEGIN ISOLATION LEVEL READ COMMITTED;
    SELECT pg_backend_pid();
});
like($reader_pid, qr/^\d+$/, 'identified the reader backend');
note("writer pid=$writer_pid xid=$writer_xid; reader pid=$reader_pid");

# Materialization and the correlated source force the first read, lock
# wait, and second read to run in that order within one host statement.
$reader->query_until(qr/statement_started/, qq{
    \\echo statement_started
    WITH first_read AS MATERIALIZED (
        SELECT count(*) AS n FROM gql.request('$read') AS r(v boolean)
    ), gate AS MATERIALIZED (
        SELECT n, pg_advisory_xact_lock(804631) FROM first_read
    )
    SELECT n,
           (SELECT count(*) FROM gql.request('$read' || repeat(' ', gate.n::integer))
            AS r(v boolean)),
           pg_visible_in_snapshot('$writer_xid'::xid8, pg_current_snapshot()),
           pg_current_xact_id_if_assigned() IS NULL
    FROM gate;
});
ok($node->poll_query_until('postgres', qq{
    SELECT pg_blocking_pids($reader_pid) = ARRAY[$writer_pid]
       AND backend_xid IS NULL
    FROM pg_stat_activity WHERE pid = $reader_pid
}), 'the reader actually waits behind this writer without allocating a write XID');
is($writer->query_safe(qq{
    SELECT gql.request('USE statement_image INSERT (:Visible)');
    SELECT count(*), pg_current_xact_id() = '$writer_xid'::xid8
    FROM gql.request('$read') AS r(v boolean);
}), '1|t', 'the writer sees its insert under the recorded XID before commit');
is($node->safe_psql('postgres', 'SELECT count(*) FROM statement_image.nodes'),
   '0', 'the uncommitted insert is not published to another host reader');
$writer->query_safe('COMMIT;');
is($reader->query_safe(''), '0|0|f|t',
   'both GQL reads retain the statement snapshot across the peer commit');
is($reader->query_safe(qq{
    SELECT count(*),
           pg_visible_in_snapshot('$writer_xid'::xid8, pg_current_snapshot()),
           pg_current_xact_id_if_assigned() IS NULL
    FROM gql.request('$read') AS r(v boolean);
}), '1|t|t', 'the next READ COMMITTED statement sees the committed writer XID and row');
$reader->query_safe('COMMIT;');
is($node->safe_psql('postgres', $identity), $original,
   'only graph data changed, not the graph OID or generation');

$node->safe_psql('postgres', q{
    SELECT gql.request('CREATE GRAPH statement_child ANY');
});
my $nested = q{RETURN EXISTS { MATCH (:Visible) RETURN TRUE AS hit } AS seen};
is($node->safe_psql('postgres', qq{
    SELECT (SELECT count(*) FROM gql.flag('$nested')),
           (SELECT count(*) FROM gql.flag('$nested', 'statement_child'));
}), '0|0', 'both flag entry points accept the same anonymous child EXISTS source');
my $child_identity = $node->safe_psql('postgres', q{
    SELECT 'statement_child._graph'::regclass::oid,
           col_description('statement_child._graph'::regclass, 2);
});
$writer_identity = $writer->query_safe(q{
    SELECT gql.request('SESSION SET GRAPH statement_child');
    BEGIN;
    DO $$ BEGIN PERFORM pg_advisory_xact_lock(804632); END $$;
    SELECT pg_backend_pid(), pg_current_xact_id();
});
like($writer_identity, qr/^\d+\|\d+$/, 'the child test gate holder has a real writer XID');
($writer_pid, $writer_xid) = split /\|/, $writer_identity;
$reader_pid = $reader->query_safe(q{
    SELECT gql.request('SESSION SET GRAPH statement_child');
    BEGIN ISOLATION LEVEL READ COMMITTED;
    SELECT pg_backend_pid();
});
like($reader_pid, qr/^\d+$/, 'identified the child test reader backend');
note("child writer pid=$writer_pid xid=$writer_xid; reader pid=$reader_pid");

# The correlated source cannot be evaluated before the materialized gate,
# which the writer releases only when its insert commits.
$reader->query_until(qr/child_statement_started/, qq{
    \\echo child_statement_started
    WITH first_read AS MATERIALIZED (
        SELECT count(*) AS n,
               pg_visible_in_snapshot('$writer_xid'::xid8, pg_current_snapshot()) AS writer_visible
        FROM statement_child.nodes
    ), gate AS MATERIALIZED (
        SELECT n, writer_visible, pg_advisory_xact_lock(804632) FROM first_read
    )
    SELECT n, writer_visible,
           (SELECT seen FROM gql.request('$nested' || repeat(' ', gate.n::integer))
            AS r(seen boolean)),
           pg_visible_in_snapshot('$writer_xid'::xid8, pg_current_snapshot()),
           pg_current_xact_id_if_assigned() IS NULL
    FROM gate;
});
ok($node->poll_query_until('postgres', qq{
    SELECT pg_blocking_pids($reader_pid) = ARRAY[$writer_pid]
       AND backend_xid IS NULL
    FROM pg_stat_activity WHERE pid = $reader_pid
}), 'the child test reader waits behind this writer without a write XID');
is($writer->query_safe(qq{
    SELECT gql.request('INSERT (:Visible)');
    SELECT seen, pg_current_xact_id() = '$writer_xid'::xid8
    FROM gql.request('$nested') AS r(seen boolean);
}), 't|t', 'the writer sees the child EXISTS hit under the recorded XID before commit');
is($node->safe_psql('postgres', 'SELECT count(*) FROM statement_child.nodes'),
   '0', 'the child test insert is not visible to another host reader before commit');
$writer->query_safe('COMMIT;');
is($reader->query_safe(''), '0|f|f|f|t',
   'post-commit child EXISTS uses the already established statement snapshot');
is($reader->query_safe(qq{
    SELECT seen,
           pg_visible_in_snapshot('$writer_xid'::xid8, pg_current_snapshot()),
           pg_current_xact_id_if_assigned() IS NULL
    FROM gql.request('$nested') AS r(seen boolean);
}), 't|t|t', 'the next READ COMMITTED statement sees the child hit and committed XID');
$reader->query_safe('COMMIT;');
is($node->safe_psql('postgres', q{
    SELECT 'statement_child._graph'::regclass::oid,
           col_description('statement_child._graph'::regclass, 2);
}), $child_identity, 'the child test does not replace the graph OID or generation');

subtest 'Statement and transaction snapshots' => sub {
    plan tests => 96;
    # §4.6.3. Use the same two GQL reads on both sides of a writer's
    # COMMIT or ROLLBACK, then in the next statement and transaction.
    # The INSERT precedes the first read, so both GQL paths must hide an uncommitted row.
    my $plain = 'MATCH () RETURN TRUE AS v';
    my $exists = 'RETURN EXISTS { MATCH (:Visible) RETURN TRUE AS hit } AS seen';
    my $id = 0;
    for my $level ('READ UNCOMMITTED', 'READ COMMITTED', 'REPEATABLE READ', 'SERIALIZABLE')
    {
        for my $finish ('COMMIT', 'ROLLBACK')
        {
            my $label = "$level $finish";
            my $graph = 'isolation_' . ++$id;
            my $lock = 804640 + $id;
            my $saved = $node->safe_psql('postgres', qq{
                SELECT gql.request('CREATE GRAPH $graph ANY');
                SELECT '$graph._graph'::regclass::oid,
                    col_description('$graph._graph'::regclass, 2);
            });
            like($saved, qr/^\d+\|pggql graph instance: [0-9a-f]{32}$/, "$label recorded the graph identity");
            is($reader->query_safe(qq{
                SELECT gql.request('SESSION SET GRAPH $graph');
                SELECT (SELECT count(*) FROM gql.flag('$plain')),
                       (SELECT count(*) FROM gql.flag('$plain','$graph')),
                       (SELECT count(*) FROM gql.flag('$exists')),
                       (SELECT count(*) FROM gql.flag('$exists','$graph'));
            }), '0|0|0|0', "$label both flag forms accept both GQL reads");
            my $hold = $writer->query_safe(qq{
                SELECT gql.request('SESSION SET GRAPH $graph');
                BEGIN;
                SELECT gql.request('INSERT (:Visible)');
                DO \$\$ BEGIN PERFORM pg_advisory_xact_lock($lock); END \$\$;
                SELECT pg_backend_pid(), pg_current_xact_id();
            });
            like($hold, qr/^\d+\|\d+$/, "$label identified writer and assigned XID");
            my ($wpid, $xid) = split /\|/, $hold;
            my $rpid = $reader->query_safe(qq{
                BEGIN ISOLATION LEVEL $level;
                SELECT pg_backend_pid();
            });
            like($rpid, qr/^\d+$/, "$label identified reader");
            is($reader->query_safe('SHOW transaction_isolation;'), lc($level), "$label selected level");
            my $reads = qq{
                SELECT (SELECT count(*) FROM gql.request('$plain') AS r(v boolean)) AS n,
                       (SELECT seen FROM gql.request('$exists') AS r(seen boolean)) AS hit,
                       pg_visible_in_snapshot('$xid'::xid8,pg_current_snapshot()) AS included,
                       pg_current_xact_id_if_assigned() IS NULL AS no_write
            };
            $reader->query_until(qr/gate_started/, qq{
                \\echo gate_started
                WITH first_pair AS MATERIALIZED ($reads),
                gate AS MATERIALIZED (
                    SELECT *, pg_advisory_xact_lock($lock) FROM first_pair
                )
                SELECT n, hit, included, no_write,
                       (SELECT count(*) FROM gql.request('$plain' || repeat(' ',gate.n::integer)) AS r(v boolean)),
                       (SELECT seen FROM gql.request('$exists' || repeat(' ',gate.n::integer)) AS r(seen boolean)),
                       pg_visible_in_snapshot('$xid'::xid8,pg_current_snapshot()),
                       pg_current_xact_id_if_assigned() IS NULL
                FROM gate;
            });
            ok($node->poll_query_until('postgres', qq{
                SELECT pg_blocking_pids($rpid) = ARRAY[$wpid] AND wait_event = 'advisory' AND backend_xid IS NULL
                FROM pg_stat_activity WHERE pid = $rpid
            }), "$label reader reached the gate without a write XID");
            is($writer->query_safe(qq{
                SELECT (SELECT count(*) FROM gql.request('$plain') AS r(v boolean)),
                       (SELECT seen FROM gql.request('$exists') AS r(seen boolean)),
                       pg_current_xact_id()='$xid'::xid8;
            }), '1|t|t', "$label writer sees both changes under the original XID");
            is($node->safe_psql('postgres', "SELECT count(*) FROM $graph.nodes;"),
               '0', "$label peer cannot see the uncommitted insert");
            $writer->query_safe("$finish;");
            is($reader->query_safe(''), '0|f|f|t|0|f|f|t', "$label both reads retain the statement snapshot");
            my $fresh = $level eq 'READ UNCOMMITTED' || $level eq 'READ COMMITTED';
            my $committed = $finish eq 'COMMIT';
            # Snapshot membership alone does not tell whether the writer committed.
            my $new_pair = $committed ? '1|t|t|t' : '0|f|t|t';
            is($reader->query_safe("$reads;"), $fresh ? $new_pair : '0|f|f|t',
               "$label next statement has the selected isolation");
            $reader->query_safe('COMMIT;');
            is($reader->query_safe("$reads;"), $new_pair, "$label next transaction sees only committed data");
            is($node->safe_psql('postgres', qq{
                SELECT '$graph._graph'::regclass::oid, col_description('$graph._graph'::regclass, 2);
            }), $saved, "$label graph identity unchanged");
        }
    }
};

subtest 'Concurrent catalog publication' => sub {
    plan tests => 288;
    # A competing catalog request starts before the name is published.
    # Test the catalog decision and the metadata identity independently.
    $reader->query_safe(q{
        CREATE FUNCTION pg_temp.try_catalog(src text) RETURNS text LANGUAGE plpgsql AS $$
        BEGIN
            PERFORM gql.request(src);
            RETURN 'ok';
        EXCEPTION WHEN SQLSTATE '42000' OR serialization_failure THEN
            RETURN SQLSTATE || ' ' || SQLERRM;
        END $$;
    });
    my $id = 0;
    for my $level ('READ UNCOMMITTED', 'READ COMMITTED', 'REPEATABLE READ', 'SERIALIZABLE')
    {
        for my $finish ('COMMIT', 'ROLLBACK')
        {
            for my $kind ('new', 'drop', 'replace', 'sequence')
            {
                my $graph = 'catalog_' . ++$id;
                my $label = "$level $finish $kind";
                my %calls = (
                    new => "CREATE GRAPH $graph ANY",
                    drop => "DROP GRAPH $graph",
                    replace => "CREATE OR REPLACE GRAPH $graph ANY",
                    sequence => "CREATE GRAPH scratch_$graph ANY CREATE OR REPLACE GRAPH $graph ANY DROP GRAPH scratch_$graph"
                );
                my $source = $calls{$kind};
                my $flags = $kind eq 'drop' ? 'GC04'
                    : $kind eq 'sequence' ? 'GC04,GC04,GC04,GG01,GG01' : 'GC04,GG01';
                is($reader->query_safe(qq{
                    SELECT string_agg(feature_id, ',' ORDER BY feature_id) FROM gql.flag('$source');
                }), $flags, "$label reports exactly the catalog features in use");
                my $reader_info = $reader->query_safe(qq{
                    BEGIN;
                    SET TRANSACTION ISOLATION LEVEL $level;
                    SELECT pg_backend_pid(), current_setting('transaction_isolation');
                });
                my ($rpid, $chosen) = split /\|/, $reader_info;
                is($chosen, lc($level), "$label selected level for the waiting agent");
                my $before = $writer->query_safe(qq{
                    BEGIN;
                    SELECT gql.request('CREATE GRAPH $graph ANY');
                    SELECT pg_backend_pid(), '$graph._graph'::regclass::oid,
                           col_description('$graph._graph'::regclass,2);
                });
                like($before, qr/^\d+\|\d+\|pggql graph instance: [0-9a-f]{32}$/, "$label writer issued a graph");
                my ($wpid, $oid, $generation) = split /\|/, $before;
                $reader->query_until(qr/catalog_started/, qq{
                    \\echo catalog_started
                    SELECT pg_temp.try_catalog('$source');
                });
                ok($node->poll_query_until('postgres', qq{
                    SELECT pg_blocking_pids($rpid) = ARRAY[$wpid] AND wait_event = 'advisory'
                    FROM pg_stat_activity WHERE pid = $rpid
                }), "$label reader actually waits for the writer's name lock");
                $writer->query_safe("$finish;");
                my $status = $reader->query_safe('');
                # A stale catalog snapshot requires a transaction retry.
                $reader->query_safe($status =~ /^40001 / ? 'ROLLBACK;' : 'COMMIT;');
                my $expected = 'ok';
                my $owner = $kind eq 'drop' ? 'absent' : 'reader';
                if ($finish eq 'COMMIT' && $kind eq 'new')
                {
                    $expected = qq{42000 GQL graph "$graph" already exists};
                    $owner = 'writer';
                }
                elsif ($finish eq 'COMMIT' && ($level eq 'REPEATABLE READ' || $level eq 'SERIALIZABLE'))
                {
                    $expected = '40001 GQL graph metadata is newer than the active snapshot';
                    $owner = 'writer';
                }
                elsif ($finish eq 'ROLLBACK' && $kind eq 'drop')
                {
                    $expected = qq{42000 GQL graph "$graph" does not exist};
                }
                is($status, $expected, "$label catalog outcome");
                my $after = $node->safe_psql('postgres', qq{
                    SELECT COALESCE(to_regclass('$graph._graph')::oid::text,'-'),
                           COALESCE(col_description(to_regclass('$graph._graph'),2),'-'),
                           to_regnamespace('scratch_$graph') IS NULL,
                           to_regnamespace('$graph') IS NULL;
                });
                my ($new_oid, $new_generation, $clean, $absent) = split /\|/, $after;
                is($clean, 't', "$label no scratch schema survives");
                is($absent, $owner eq 'absent' ? 't' : 'f', "$label graph schema has expected lifetime");
                if ($owner eq 'writer')
                {
                    is($new_oid, $oid, "$label preserves the writer's OID");
                    is($new_generation, $generation, "$label preserves the writer's generation");
                }
                elsif ($owner eq 'reader')
                {
                    ok($new_oid =~ /^\d+$/ && $new_oid ne $oid, "$label reader published a new OID");
                    ok($new_generation =~ /^pggql graph instance: [0-9a-f]{32}$/ && $new_generation ne $generation,
                       "$label reader published a new generation");
                }
                else
                {
                    is($new_oid, '-', "$label no graph OID remains");
                    is($new_generation, '-', "$label no generation remains");
                }
            }
        }
    }
};

$writer->quit;
$reader->quit;
$node->stop;
done_testing();
