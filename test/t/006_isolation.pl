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
$writer->quit;
$reader->quit;
$node->stop;
done_testing();
