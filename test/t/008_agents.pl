# SPDX-License-Identifier: MIT
# §4.2.1 D2, UA001. Compare connections using the same role with
# shared and independent catalogs in the same cluster.
use strict;
use warnings;

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More tests => 102;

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

sub recovered_creator
{
    my ($waiter, $observer, $pid, $form, $action) = @_;
    my $label = "$form $action";
    my $name = lc "retry_${form}_$action";
    my $owner = $node->background_psql('postgres');
    my $create = "SELECT gql.request('CREATE GRAPH $name ANY');";
    my $identity = "'$name._graph'::regclass::oid, col_description('$name._graph'::regclass, 2)";
    my $issued = $owner->query_safe(qq{
        SET client_min_messages = warning;
        BEGIN;
        INSERT INTO retry_log VALUES ('$name', 'owner');
        $create
        SELECT pg_backend_pid(), pg_current_xact_id(), $identity;
    });
    like($issued, qr/^\d+\|\d+\|\d+\|pggql graph instance: [0-9a-f]{32}$/, "$label owner identity");
    my ($holder, $xid, $oid, $generation) = split /\|/, $issued;
    $waiter->query_until(qr/start_retry/, qq{
        BEGIN;
        \\echo start_retry
        $create
    });
    my $wait = qq{
        SELECT pg_blocking_pids($pid) = ARRAY[$holder] AND wait_event = 'advisory'
        FROM pg_stat_activity WHERE pid = $pid;
    };
    ok($node->poll_query_until('postgres', $wait), "$label creator waits");

    # Recover only the failed read. The graph and its name lock predate it.
    my $recover = $form eq 'savepoint' ? q{
        SAVEPOINT s;
        \set ON_ERROR_STOP off
        SELECT v FROM gql.request('RETURN 1/0 AS v') t(v numeric);
        \echo :SQLSTATE :LAST_ERROR_MESSAGE
        \set ON_ERROR_STOP on
        ROLLBACK TO s;
        RELEASE s;
    } : q{
        DO $$ BEGIN
            PERFORM v FROM gql.request('RETURN 1/0 AS v') t(v numeric);
            RAISE EXCEPTION 'expected division by zero';
        EXCEPTION WHEN division_by_zero THEN
            PERFORM set_config('retry.diagnostic', SQLSTATE || ' ' || SQLERRM, true);
        END $$;
        SELECT current_setting('retry.diagnostic');
    };
    my ($trace) = $owner->query($recover . qq{
        SELECT pg_current_xact_id() = '$xid'::xid8, $identity;
    });
    is($trace, "22012 division by zero\nt|$oid|$generation", "$label original transaction survives");
    is($observer->query_safe($wait), 't', "$label still blocked");
    my $hidden = qq{
        SELECT to_regnamespace('$name') IS NULL, NOT EXISTS (SELECT FROM retry_log WHERE graph = '$name');
    };
    is($observer->query_safe($hidden), 't|t', "$label owner invisible");
    my $finish = $action eq 'PREPARE' ? "PREPARE TRANSACTION '$name'" : 'COMMIT';
    my ($end) = $owner->query(qq{
        \\set ON_ERROR_STOP off
        $finish;
        \\echo :SQLSTATE :LAST_ERROR_MESSAGE
        \\set ON_ERROR_STOP on
        SELECT pg_backend_pid() = $holder, pg_current_xact_id_if_assigned() IS NULL;
    });
    is($end, "40000 cannot commit after a failed GQL procedure\nt|t", "$label termination rejected");
    my $pending = $observer->query_safe(qq{
        SELECT count(*) FROM pg_prepared_xacts WHERE gid = '$name' OR transaction::text = '$xid';
    });
    is($pending, '0', "$label no branch");
    $observer->query_safe("ROLLBACK PREPARED '$name';") if $pending;

    # Keep the winner uncommitted until a third connection checks both effects.
    my $won = $waiter->query_safe(qq{
        INSERT INTO retry_log VALUES ('$name', 'waiter');
        SELECT $identity;
    });
    like($won, qr/^\d+\|pggql graph instance: [0-9a-f]{32}$/, "$label waiter created graph");
    my ($new_oid, $new_generation) = split /\|/, $won;
    isnt($new_oid, $oid, "$label new OID");
    isnt($new_generation, $generation, "$label new generation");
    is($observer->query_safe($hidden), 't|t', "$label waiter invisible");
    $waiter->query_safe('COMMIT;');
    is($observer->query_safe("SELECT $identity, writer FROM retry_log WHERE graph = '$name';"),
       "$won|waiter", "$label only winner published");
    $owner->quit;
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
subtest 'Failed catalog owner releases a competing creator' => sub {
    plan tests => 48;
    $node->safe_psql('postgres', 'CREATE TABLE retry_log (graph text PRIMARY KEY, writer text)');
    my ($waiter, $observer) = map { $node->background_psql('postgres') } 1..2;
    my $pid = $waiter->query_safe(q{
        SET client_min_messages = warning;
        SET statement_timeout = '60s';
        SELECT pg_backend_pid();
    });
    for my $form ('savepoint', 'handler')
    {
        recovered_creator($waiter, $observer, $pid, $form, $_) for ('COMMIT', 'PREPARE');
    }
    $waiter->quit;
    $observer->quit;
};

# A failed execution bars a new procedure even after host recovery.
# Check this separately from the outcome of COMMIT or PREPARE.
sub recovery_probe
{
    return q{
        DO $$ BEGIN
            PERFORM v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
            ASSERT FOUND;
            PERFORM set_config('probe.follow','00000',true);
        EXCEPTION WHEN SQLSTATE '25P02' THEN
            ASSERT SQLERRM = 'cannot start a GQL procedure after a failed GQL procedure';
            PERFORM set_config('probe.follow',SQLSTATE,true);
        END $$;
        SELECT current_setting('probe.follow');
    };
}

# The catalog name lock is taken before the first catalog write.
# Compare a deadlock there with a cycle entirely in host SQL.
sub deadlock_recovery
{
    my ($form, $action, $source) = @_;
    my $label = "$form $action $source";
    my $name = 'dead_' . lc join('_', $form, $action, $source);
    my $peer = "peer_$name";
    my $request = $source eq 'catalog';
    my ($a, $b, $observer) = map { $node->background_psql('postgres') } 1..3;
    my $ids = $a->query_safe(qq{
        SET client_min_messages = warning;
        BEGIN;
        SET LOCAL deadlock_timeout = '100ms';
        SET LOCAL lock_timeout = '10s';
        INSERT INTO dead_log VALUES ('$name');
        SELECT gql.request('CREATE GRAPH $name ANY');
        DO \$\$ BEGIN PERFORM pg_advisory_xact_lock(63820, 1); END \$\$;
        SELECT pg_backend_pid(), pg_current_xact_id(), '$name._graph'::regclass::oid;
    });
    like($ids, qr/^\d+\|\d+\|\d+$/, "$label owner");
    my ($holder, $xid, $oid) = split /\|/, $ids;
    my $pid = $b->query_safe(qq{
        SET client_min_messages = warning;
        BEGIN;
        SET LOCAL deadlock_timeout = '30s';
        SET LOCAL lock_timeout = '45s';
        SELECT gql.request('CREATE GRAPH $peer ANY');
        DO \$\$ BEGIN PERFORM pg_advisory_xact_lock(63820, 2); END \$\$;
        SELECT pg_backend_pid();
    });
    # The first edge must exist before A closes the cycle. Only A has
    # a short deadlock timeout, so the exception is delivered to A.
    $b->query_until(qr/start_cycle/, q{
        \echo start_cycle
        DO $$ BEGIN PERFORM pg_advisory_xact_lock(63820, 1); END $$;
    });
    my $wait = qq{
        SELECT pg_blocking_pids($pid) = ARRAY[$holder] AND wait_event = 'advisory'
        FROM pg_stat_activity WHERE pid = $pid;
    };
    ok($node->poll_query_until('postgres', $wait), "$label first edge");
    my $call = $request ? "gql.request('CREATE GRAPH $peer ANY')" : 'pg_advisory_xact_lock(63820, 2)';
    my $recover = $form eq 'savepoint' ? qq{
        SAVEPOINT s;
        \\set ON_ERROR_STOP off
        SELECT $call;
        \\echo :SQLSTATE :LAST_ERROR_MESSAGE
        \\set ON_ERROR_STOP on
        ROLLBACK TO s;
        RELEASE s;
    } : qq{
        DO \$\$ BEGIN
            PERFORM $call;
            RAISE EXCEPTION 'expected deadlock';
        EXCEPTION WHEN deadlock_detected THEN
            PERFORM set_config('cycle.diagnostic', SQLSTATE || ' ' || SQLERRM, true);
        END \$\$;
        SELECT current_setting('cycle.diagnostic');
    };
    my ($trace) = $a->query($recover . recovery_probe() . qq{
        SELECT pg_current_xact_id() = '$xid'::xid8, '$name._graph'::regclass::oid = $oid;
    });
    is($trace, "40P01 deadlock detected\n00000\nt|t", "$label recovered in original XID");
    is($observer->query_safe($wait), 't', "$label peer still waiting");
    my $prepare = $action eq 'PREPARE';
    my $finish = $prepare ? "PREPARE TRANSACTION '$name'" : 'COMMIT';
    my ($end) = $a->query(qq{
        \\set ON_ERROR_STOP off
        $finish;
        \\echo :SQLSTATE
        \\set ON_ERROR_STOP on
        SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
    });
    is($end, ($request ? '40000' : '00000') . "\nt", "$label termination and fresh request");
    my $branch = "SELECT count(*) FROM pg_prepared_xacts WHERE gid='$name' AND transaction::text='$xid';";
    my $pending = $observer->query_safe($branch);
    is($pending, $prepare && !$request ? '1' : '0', "$label original branch");
    if ($pending)
    {
        my $decision = $request ? 'ROLLBACK' : 'COMMIT';
        $observer->query_safe("$decision PREPARED '$name';");
    }
    $b->query_safe('ROLLBACK;');
    my $visible = $observer->query_safe(qq{
        SELECT to_regnamespace('$name') IS NOT NULL, EXISTS (SELECT FROM dead_log WHERE graph = '$name'),
               to_regnamespace('$peer') IS NULL;
        $branch
    });
    is($visible, $request ? "f|f|t\n0" : "t|t|t\n0", "$label graph, SQL and cleanup");
    $_->quit for ($a, $b, $observer);
}

subtest 'Recovered deadlocks in catalog requests and host SQL' => sub {
    plan tests => 56;
    $node->safe_psql('postgres', 'CREATE TABLE dead_log (graph text PRIMARY KEY)');
    for my $form ('savepoint', 'handler')
    {
        for my $action ('COMMIT', 'PREPARE')
        {
            deadlock_recovery($form, $action, $_) for ('catalog', 'host');
        }
    }
};

# A peer can replace a graph after the snapshot is taken, before
# the first read or catalog write has locked the original relation.
sub stale_recovery
{
    my ($b, $level, $op, $form, $action) = @_;
    my $a = $node->background_psql('postgres');
    my $key = lc join('_', split(' ', $level), $op, $form, $action);
    my $call = $op eq 'read' ? "count(*) FROM gql.request('USE stale_target MATCH (n) RETURN n') AS r(n gql.typed_node_value)"
        : $op eq 'drop' ? "gql.request('DROP GRAPH stale_target')" : "gql.request('CREATE OR REPLACE GRAPH stale_target ANY')";
    my $xid = $a->query_safe(qq{
        SET client_min_messages = warning;
        BEGIN ISOLATION LEVEL $level;
        INSERT INTO log_seen VALUES ('$key');
        SELECT pg_current_xact_id();
    });
    $b->query_safe("SELECT gql.request('CREATE OR REPLACE GRAPH stale_target ANY');");
    my $query = $form eq 'savepoint' ? qq{
        SAVEPOINT s;
        \\set ON_ERROR_STOP off
        SELECT $call;
        \\echo :SQLSTATE
        \\set ON_ERROR_STOP on
        ROLLBACK TO s;
        RELEASE s;
    } : qq{
        DO \$\$ BEGIN
            PERFORM $call;
        EXCEPTION WHEN serialization_failure THEN
            PERFORM set_config('probe.stale', SQLSTATE, true);
        END \$\$;
        SELECT current_setting('probe.stale');
    };
    my $next = $op eq 'read' ? '00000' : '25P02';
    my ($trace) = $a->query($query . recovery_probe() . "SELECT pg_current_xact_id()='$xid'::xid8;");
    is($trace, "40001\n$next\nt", "$key recovered");
    my $finish = $action eq 'COMMIT' ? 'COMMIT' : "PREPARE TRANSACTION '$key'";
    my ($end) = $a->query(qq{
        \\set ON_ERROR_STOP off
        $finish;
        \\echo :SQLSTATE
        \\set ON_ERROR_STOP on
        SELECT count(*) FROM gql.request('USE stale_target MATCH (n) RETURN n') AS r(n gql.typed_node_value);
    });
    is($end, "40000\n0", "$key termination and next request");
    my $visible = $b->query_safe(qq{
        SELECT EXISTS (SELECT FROM log_seen WHERE k='$key'),
            EXISTS (SELECT FROM pg_prepared_xacts WHERE gid='$key');
    });
    is($visible, 'f|f', "$key durable effects");
    $b->query_safe("ROLLBACK PREPARED '$key';") if $visible =~ /t$/;
    $a->quit;
}

subtest 'Recovered conflicts with a replaced graph' => sub {
    plan tests => 72;
    $node->safe_psql('postgres', q{
        CREATE TABLE log_seen (k text PRIMARY KEY);
        SELECT gql.request('CREATE GRAPH stale_target ANY');
    });
    my $b = $node->background_psql('postgres');
    $b->query_safe("SET lock_timeout = '5s'; SET client_min_messages = warning;");
    for my $level ('REPEATABLE READ', 'SERIALIZABLE')
    {
        for my $op (qw(read drop replace))
        {
            for my $form (qw(savepoint handler))
            {
                stale_recovery($b, $level, $op, $form, $_) for qw(COMMIT PREPARE);
            }
        }
    }
    $b->quit;
};

home_scope();
$node->stop;
