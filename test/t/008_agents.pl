# SPDX-License-Identifier: MIT
# §4.2.1 D2, UA001. Compare three connections using the same role.
# Two share a catalog, the third uses a different database in this cluster.
use strict;
use warnings;

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More tests => 99;

my $node = PostgreSQL::Test::Cluster->new('agents');
$node->init;
$node->append_conf('postgresql.conf', 'max_prepared_transactions = 2');
$node->start;
$node->safe_psql('postgres', 'CREATE DATABASE independent');
for my $db (qw(postgres independent))
{
    $node->safe_psql($db, 'CREATE EXTENSION pg_gql');
}

sub connections
{
    return map { $node->background_psql($_) } qw(postgres postgres independent);
}

sub catalog_scope
{
    my @agents = connections();
    my ($a, $b, $c) = @agents;
    my @pid;
    # SESSION SET and CLOSE are optional controls for backend-local state.
    my @zones = ('+02:15', '-04:30', '+06:45');
    my $read = q{
        SELECT v, gql.session_time_zone_displacement()
        FROM gql.request('RETURN $saved AS v') AS t(v numeric);
    };
    for my $i (0..2)
    {
        my $value = 100 + $i;
        $pid[$i] = $agents[$i]->query_safe(qq{
            SET client_min_messages = warning;
            SET statement_timeout = '60s';
            SELECT gql.request('SESSION SET VALUE \$saved = $value SESSION SET TIME ZONE ''$zones[$i]''');
            SELECT pg_backend_pid();
        });
        like($pid[$i], qr/^\d+$/, "identified agent $i");
    }
    my %distinct = map { $_ => 1 } @pid;
    is(scalar keys %distinct, 3, 'different backends');
    $b->query_safe(q{
        CREATE FUNCTION pg_temp.try_create(src text) RETURNS text LANGUAGE plpgsql AS $$
        BEGIN
            PERFORM gql.request(src);
            RETURN 'ok';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            RETURN SQLSTATE || ' ' || SQLERRM;
        END $$;
    });

    my $id = 0;
    my $identity = qr/^\d+\|pggql graph instance: [0-9a-f]{32}$/;
    for my $prepared (0, 1)
    {
        for my $finish ('COMMIT', 'ROLLBACK')
        {
            my $name = 'agents_' . ++$id;
            my $label = ($prepared ? 'prepared' : 'active') . " $finish";
            my $create = "CREATE GRAPH $name ANY";
            my $graph = qq{
                SELECT '$name._graph'::regclass::oid, col_description('$name._graph'::regclass, 2);
            };
            is($node->safe_psql('postgres', qq{
                SELECT string_agg(feature_id, ',' ORDER BY feature_id) FROM gql.flag('$create');
            }), 'GC04,GG01', "$label catalog scope");
            my $issued = $a->query_safe(qq{
                BEGIN;
                SELECT gql.request('$create');
                $graph
            });
            like($issued, $identity, "$label first identity");
            # pg_blocking_pids reports a prepared transaction as PID zero.
            my $holder = $pid[0];
            if ($prepared)
            {
                $a->query_safe("PREPARE TRANSACTION '$name';");
                $holder = 0;
            }
            $b->query_until(qr/start_wait/, qq{
                \\echo start_wait
                SELECT pg_temp.try_create('$create');
            });
            my $wait = qq{
                SELECT pg_blocking_pids($pid[1]) = ARRAY[$holder] AND wait_event = 'advisory'
                FROM pg_stat_activity WHERE pid = $pid[1];
            };
            ok($node->poll_query_until('postgres', $wait), "$label second agent waits in the same database");
            is($node->safe_psql('postgres', "SELECT to_regnamespace('$name') IS NULL;"),
               't', "$label no uncommitted publication");

            my $foreign = $c->query_safe(qq{
                SET lock_timeout = '5s';
                BEGIN;
                SELECT gql.request('$create');
                $graph
            });
            like($foreign, $identity, "$label third agent has an identity");
            is($node->safe_psql('postgres', qq{
                SELECT count(*)
                FROM pg_locks b
                JOIN pg_locks c USING (locktype, classid, objid, objsubid)
                WHERE b.pid = $pid[1] AND c.pid = $pid[2] AND b.locktype = 'advisory'
                  AND NOT b.granted AND c.granted AND b.database <> c.database;
            }), '1', "$label same resource key in distinct database scopes");
            $c->query_safe('COMMIT;');
            is($node->safe_psql('independent', $graph), $foreign, "$label independent publication");
            is($node->safe_psql('postgres', $wait), 't', "$label independent commit does not release the waiter");

            if ($prepared)
            {
                $node->safe_psql('postgres', "$finish PREPARED '$name'");
            }
            else
            {
                $a->query_safe("$finish;");
            }
            my $committed = $finish eq 'COMMIT';
            is($b->query_safe(''), $committed ? qq{42000 GQL graph "$name" already exists} : 'ok',
               "$label waiting outcome");
            my $won = $b->query_safe($graph);
            like($won, $identity, "$label published identity");
            # OIDs and generation tokens are compared within one database.
            my @original = split /\|/, $issued;
            my @published = split /\|/, $won;
            for my $index (0, 1)
            {
                is($published[$index] eq $original[$index], $committed, "$label winner identity field $index");
            }
            is($node->safe_psql('postgres', $graph), $won, "$label visible to a new agent");
            $a->query_safe("SELECT gql.request('DROP GRAPH $name');");
            is($node->safe_psql('independent', $graph), $foreign, "$label other catalog survives the drop");
            for my $i (0..2)
            {
                is($agents[$i]->query_safe($read), (100 + $i) . "|$zones[$i]", "$label session control $i");
            }
        }
    }
    $a->query_safe("SELECT gql.request('SESSION CLOSE');");
    for my $i (1, 2)
    {
        is($agents[$i]->query_safe($read), (100 + $i) . "|$zones[$i]", "other session $i survives close");
    }
    $_->quit for @agents;
}

sub parameter
{
    my ($agent, $value) = @_;
    return $agent->query_safe(qq{
        SELECT v FROM gql.request('RETURN \$p AS v',
            ARRAY[ROW('p', gql.pack_property_scalar($value))::gql.parameter]) AS r(v integer);
    });
}

sub home_scope
{
    $node->safe_psql('postgres', q{
        ALTER ROLE CURRENT_USER SET pg_gql.home_graph = 'first_home';
        ALTER ROLE CURRENT_USER IN DATABASE independent SET pg_gql.home_graph = 'third_home';
    });
    my $read = 'MATCH () RETURN TRUE AS v';
    for my $db (qw(postgres independent))
    {
        # Distinguish the graph actually read by its node count.
        my $n = 0;
        for my $graph (qw(first_home second_home third_home))
        {
            $n++;
            $node->safe_psql($db, qq{
                SELECT gql.request('CREATE GRAPH $graph ANY');
                BEGIN;
                INSERT INTO $graph._ids (id, kind)
                    SELECT i::text::gql.graphid, 'n' FROM generate_series(1, $n) AS i;
                INSERT INTO $graph.nodes (id, labels)
                    SELECT i::text::gql.graphid, ARRAY['N'] FROM generate_series(1, $n) AS i;
                COMMIT;
            });
        }
        is($node->safe_psql($db, qq{
            SELECT (SELECT count(*) FROM gql.flag('$read')),
                   (SELECT count(*) FROM gql.flag('$read', 'first_home')),
                   (SELECT count(*) FROM gql.flag('RETURN \$p AS v')),
                   (SELECT count(*) FROM gql.flag('RETURN \$p AS v', 'second_home')),
                   (SELECT count(*) FROM gql.flag('RETURN SESSION_USER AS actor')),
                   (SELECT count(*) FROM gql.flag('RETURN 1/0 AS v'));
        }), '0|0|0|0|0|0', "$db profile diagnostics");
    }
    my $observe = qq{
        SELECT pg_backend_pid(), current_database(),
               (SELECT actor FROM gql.request('RETURN SESSION_USER AS actor') AS r(actor text)) = session_user,
               (SELECT count(*) FROM gql.request('$read') AS t(v boolean));
    };
    my $missing = q{
        DO $$
        BEGIN
            PERFORM v FROM gql.request('RETURN $p AS v') AS r(v integer);
            RAISE EXCEPTION 'bound value retained';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            IF SQLERRM NOT LIKE '%missing GQL parameter "p"%' THEN
                RAISE;
            END IF;
        END $$;
    };
    my @sessions = connections();
    my ($a, $b, $c) = @sessions;
    my @ids;
    for my $i (0..2)
    {
        $ids[$i] = $sessions[$i]->query_safe('SET client_min_messages = warning; SELECT pg_backend_pid();');
        like($ids[$i], qr/^\d+$/, "backend $i");
    }
    # B is already connected but has not yet issued a GQL request.
    my @expected = ("$ids[0]|postgres|t|1", "$ids[1]|postgres|t|2", "$ids[2]|independent|t|3");
    is($a->query_safe($observe), $expected[0], 'A uses global setting');
    is($c->query_safe($observe), $expected[2], 'C database override at session start');
    $node->safe_psql('postgres', q{
        ALTER ROLE CURRENT_USER IN DATABASE postgres SET pg_gql.home_graph = 'second_home';
    });
    is($b->query_safe($observe), $expected[1], 'B chooses on first request after role change');
    $node->safe_psql('postgres', q{
        ALTER ROLE CURRENT_USER IN DATABASE independent RESET pg_gql.home_graph;
    });
    for my $i (0..2)
    {
        is($sessions[$i]->query_safe('BEGIN;' . $observe), $expected[$i], "session $i retains its initial choice");
        is(parameter($sessions[$i], $i + 31), $i + 31, "first parameter $i");
    }
    for my $i (reverse 0..2)
    {
        is($sessions[$i]->query_safe($missing . $observe), $expected[$i], "missing argument and recovered read $i");
        is(parameter($sessions[$i], $i + 71), $i + 71, "second parameter $i");
    }
    my ($status, $failed) = $a->query(q{
        \set ON_ERROR_STOP off
        SELECT v FROM gql.request('RETURN 1/0 AS v') AS t(v numeric);
        \echo :SQLSTATE
        SELECT 1;
        \echo :SQLSTATE
        ROLLBACK;
        \set ON_ERROR_STOP on
    } . $observe);
    ok($failed && $status eq "22012\n25P02\n$expected[0]", 'A retains session after rollback') or diag $status;
    $a->quit;
    for my $i (1, 2)
    {
        is($sessions[$i]->query_safe($observe . 'COMMIT;' . $observe), "$expected[$i]\n$expected[$i]",
           "other agent $i survives rollback and disconnect");
        $sessions[$i]->quit;
    }
    like($node->safe_psql('postgres', $observe), qr/^\d+\|postgres\|t\|2$/, 'reconnect sees local setting');
    like($node->safe_psql('independent', $observe), qr/^\d+\|independent\|t\|1$/, 'reconnect sees restored global setting');
}

catalog_scope();
home_scope();
$node->stop;
