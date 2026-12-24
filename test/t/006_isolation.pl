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

$writer->quit;
$reader->quit;
$node->stop;
done_testing();
