# SPDX-License-Identifier: MIT

use strict;
use warnings;

use FindBin;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('reference');
$node->init;
$node->append_conf('postgresql.conf', qq(
listen_addresses = ''
fsync = on
full_page_writes = on
synchronous_commit = on
));
$node->start;
$node->safe_psql('postgres',
    "CREATE EXTENSION pg_gql;\n" .
    slurp_file("$FindBin::RealBin/../reference/graph.sql"));
$node->safe_psql('postgres', q(
    INSERT INTO gql_reference.graphs VALUES (1, 'one');
    INSERT INTO gql_reference.nodes (graph_id, id) VALUES (1, '1'), (1, '2');
    CHECKPOINT;
));

my $writer = $node->background_psql('postgres');
$writer->query_safe(q(
    BEGIN;
    INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
    VALUES (1, '11', '2', '1', 'UNCOMMITTED');
));
$node->safe_psql('postgres', q(
    INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
    VALUES (1, '10', '1', '2', 'COMMITTED');
));

$node->stop('immediate');
$node->start;
$writer->reconnect_and_clear;
is($writer->query_safe('SELECT count(*) FROM gql_reference.edges WHERE id::bigint = 11'),
    '0', 'uncommitted edge stays invisible after crash recovery');
$writer->quit;

my $walk = q(
    SELECT depth, node_id, edge_ids FROM gql_reference.walk(1, '1', 3)
    ORDER BY depth, edge_ids;
);
my $expected_walk = "0|1|{}\n1|2|{10}";
is($node->safe_psql('postgres', $walk), $expected_walk,
    'committed graph IDs and traversal survive WAL replay');
is($node->safe_psql('postgres',
        q(SELECT depth, node_id, edge_ids FROM gql_reference.walk(1, '2', 1, 'in')
          ORDER BY depth, edge_ids)),
    "0|2|{}\n1|1|{10}", 'incoming traversal agrees after recovery');

my $dump = $node->basedir . '/reference.dump';
$node->command_ok(
    ['pg_dump', '--format=custom', '--file', $dump,
     '--dbname', $node->connstr('postgres')],
    'dump extension and reference graph data');
$node->safe_psql('postgres', 'CREATE DATABASE restored');
$node->command_ok(
    ['pg_restore', '--exit-on-error', '--dbname', $node->connstr('restored'), $dump],
    'restore extension, reference schema, graph IDs, and data');
is($node->safe_psql('restored', $walk), $expected_walk,
    'restored traversal matches the recovered graph');

my $error = '';
isnt($node->psql('restored', q(
        INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
        VALUES (1, '12', '1', '99', 'INVALID');
    ), stderr => \$error),
    0, 'restored endpoint constraints reject a dangling edge');
like($error, qr/foreign key constraint "edge_target"/,
    'restore preserves the target-node foreign key');

$node->stop;
done_testing();
