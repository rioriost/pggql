# SPDX-License-Identifier: MIT

use strict;
use warnings;

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('session');
$node->init;
$node->append_conf('postgresql.conf', "max_prepared_transactions = 2\n");
$node->start;
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql;
    CREATE ROLE session_owner;
    GRANT USAGE ON SCHEMA gql TO session_owner;
    GRANT CREATE ON DATABASE postgres TO session_owner;
    DROP SCHEMA public RESTRICT;
});

# The GQL home schema is the catalog root even when the host has neither
# a public schema nor a current SQL schema. No session commands are needed.
my $owner = q{
    SET SESSION AUTHORIZATION session_owner;
    SET search_path = '';
    SET client_min_messages = error;
};
my $before = $node->safe_psql('postgres', $owner . q{
    SELECT gql.request('CREATE GRAPH retained ANY CREATE GRAPH /restored ANY');
    SELECT current_schema IS NULL, 'retained._graph'::regclass::oid,
           'restored._graph'::regclass::oid;
});
like($before, qr/^t\|\d+\|\d+$/, 'bare and absolute graph targets work with no SQL schema');

# §§4.5.2.2 and 4.6.1. A fresh backend can start a GQL session in
# the host's read-only transaction. Neither reads nor session edits alone
# allocate a write XID. Successful session edits survive host boundaries.
is($node->safe_psql('postgres', $owner . q{
    BEGIN ISOLATION LEVEL SERIALIZABLE READ ONLY;
    SELECT gql.session_time_zone_displacement() IS NULL, pg_current_xact_id_if_assigned() IS NULL;
    SELECT gql.request('SESSION SET GRAPH retained SESSION SET TIME ZONE ''+08:30''
                        SESSION SET VALUE $saved = 17');
    SELECT pg_current_xact_id_if_assigned() IS NULL,
           current_setting('transaction_read_only'), current_setting('transaction_isolation');
    ROLLBACK;
    BEGIN;
    SELECT g,v,gql.session_time_zone_displacement() FROM gql.request(
        'RETURN CURRENT_GRAPH AS g, $saved AS v') AS r(g jsonb,v numeric);
    SELECT gql.request('SESSION SET GRAPH restored SESSION SET VALUE $saved = 23');
    COMMIT;
    SELECT g,v,gql.session_time_zone_displacement() FROM gql.request(
        'RETURN CURRENT_GRAPH AS g, $saved AS v') AS r(g jsonb,v numeric);
    SELECT gql.request('SESSION CLOSE');
    SELECT gql.session_time_zone_displacement() IS NULL;
}), join("\n", 't|t','t|on|serializable','"retained"|17|+08:30','"restored"|23|+08:30','t'),
   'session state outlives host rollback and commit until explicit close');

# Warm a direct lookup while no storage alias exists. An independent
# backend can create a matching namespace or alter its marker later.
my $probe = $node->background_psql('postgres');
my $alias_name = $node->safe_psql('postgres', $owner . q{
    CREATE SCHEMA cache_site;
    SELECT gql.request('CREATE GRAPH cache_site ANY');
    SELECT left(storage_schema,length(storage_schema)-9)||'_00000007'
        FROM gql.graphs WHERE graph_name='cache_site';
    SELECT gql.request('DROP GRAPH cache_site');
    DROP SCHEMA cache_site;
    SELECT gql.request('CREATE GRAPH cache_site ANY CREATE GRAPH cache_peer ANY');
});
like($alias_name, qr/^_pggql_[a-f0-9]+_00000007$/, 'retry alias for the namespace invalidation probe');
my $lookup = q{
    SELECT * FROM gql.request('USE cache_site RETURN CURRENT_GRAPH AS g') AS t(g jsonb);
};
my $collision = q{
    DO $$
    BEGIN
        PERFORM gql.request('USE cache_site INSERT (:Wrong)');
        RAISE EXCEPTION 'reused an invalidated namespace lookup';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END $$;
    SELECT count(*) FROM gql.graphs WHERE graph_name='cache_site';
};
my $rename = "ALTER SCHEMA cache_peer RENAME TO $alias_name;";
my $mark = "COMMENT ON COLUMN $alias_name._graph.format IS 'pggql logical graph: cache_site';";
my $clear = "COMMENT ON COLUMN $alias_name._graph.format IS NULL;";
is($probe->query_safe($owner . $lookup), '"cache_site"', 'cache a direct name with no aliases');
$node->safe_psql('postgres', $owner . "BEGIN; $rename $mark ROLLBACK;");
is($probe->query_safe($lookup), '"cache_site"', 'a peer rollback leaves the original site visible');
$node->safe_psql('postgres', $owner . "BEGIN; $rename $mark COMMIT;");
is($probe->query_safe($collision), '0', 'committing a peer rename invalidates a negative lookup');
$node->safe_psql('postgres', $owner . $clear);
is($probe->query_safe($lookup), '"cache_site"', 'an unmarked retry schema is a separate direct site');
$node->safe_psql('postgres', $owner . $mark);
is($probe->query_safe($collision), '0', 'a marker-only edit cannot be hidden by a previous lookup');
my $undo = "ALTER SCHEMA $alias_name RENAME TO cache_peer;";
is($probe->query_safe("BEGIN; $clear $undo" . $lookup . ' ROLLBACK;'), '"cache_site"',
   'a local rename can make a previously ambiguous site usable');
is($probe->query_safe($collision), '0', 'rollback invalidates a negative lookup from the aborted transaction');
$probe->quit;
is($node->safe_psql('postgres', $owner . $clear . $undo . q{
    SELECT NOT EXISTS (SELECT FROM cache_site.nodes) AND NOT EXISTS (SELECT FROM cache_peer.nodes);
    SELECT gql.request('DROP GRAPH cache_site DROP GRAPH cache_peer');
}), 't', 'both sites remained intact and can be removed normally');

# IE004. Both connections see an empty graph. The second commits a
# matching insert before the first re-reads and attempts its own insert.
# SERIALIZABLE must prevent both writers committing on the old predicate.
for my $level ('READ UNCOMMITTED', 'READ COMMITTED', 'REPEATABLE READ', 'SERIALIZABLE')
{
    $node->safe_psql('postgres', $owner . q{
        SELECT gql.request('CREATE GRAPH tx_probe ANY');
    });
    my $count = q{
        SELECT count(*) FROM gql.request('USE tx_probe MATCH (:Probe) RETURN TRUE AS v') AS t(v boolean);
    };
    my $insert = q{SELECT gql.request('USE tx_probe INSERT (:Probe)');};
    my $first = $node->background_psql('postgres');
    my $begin = "BEGIN ISOLATION LEVEL $level;";
    is($first->query_safe($owner . $begin . $count), '0', "$level starts with no matching node");
    is($node->safe_psql('postgres', $owner . $begin . $count . $insert . ' COMMIT;'),
        '0', "$level peer committed after observing the same empty predicate");
    my $refresh = $level eq 'READ COMMITTED' || $level eq 'READ UNCOMMITTED';
    is($first->query_safe($count), $refresh ? '1' : '0', "$level uses the host snapshot policy");
    my ($status, $failed) = $first->query(qq{
        \\set ON_ERROR_STOP off
        $insert
        \\echo :SQLSTATE
        COMMIT;
        \\echo :SQLSTATE
    });
    if ($level eq 'SERIALIZABLE')
    {
        ok($failed && $status =~ /^(?:40001\n00000|00000\n40001)$/,
            "SERIALIZABLE rejects a stale writer at statement or commit ($status)");
    }
    else
    {
        is($status, "00000\n00000", "$level permits the two inserts");
    }
    $first->quit;
    is($node->safe_psql('postgres', $owner . $count . q{
        SELECT gql.request('DROP GRAPH tx_probe');
    }), $level eq 'SERIALIZABLE' ? '1' : '2', "$level committed exactly the permitted writes");
}

# §§8.3 GR3 and 9.1 GR1. An enclosing rollback ends the transaction.
# Use the same backend, so reconnecting cannot mask a stale registration.
is($node->safe_psql('postgres', $owner . q{
    BEGIN;
    SELECT gql.request('CREATE GRAPH tx_cancelled ANY');
    SELECT pg_backend_pid() AS backend, pg_current_xact_id() AS old_id \gset
    SELECT to_regclass('tx_cancelled._graph') IS NOT NULL;
    ROLLBACK;
    BEGIN READ ONLY;
    SELECT pg_backend_pid() = :backend, pg_current_xact_id_if_assigned() IS NULL,
           to_regnamespace('tx_cancelled') IS NULL;
    SELECT v FROM gql.request('{ RETURN TRUE AS ok }') AS r(v boolean);
    COMMIT;
    BEGIN;
    SELECT gql.request('CREATE GRAPH tx_cancelled ANY');
    SELECT pg_backend_pid() = :backend, pg_current_xact_id() <> :'old_id'::xid8;
    SELECT gql.request('DROP GRAPH tx_cancelled');
    COMMIT;
}), "t\nt|t|t\nt\nt|t", 'rollback permits a fresh read-only query and a new catalog transaction');

# A failed GQL request must abort all earlier catalog effects in the same
# SQL transaction. No later request is eligible before rollback.
my ($abort_rc, $abort_out, $abort_err) = $node->psql('postgres', $owner . q{
    SELECT pg_backend_pid() AS backend \gset
    BEGIN;
    SELECT gql.request('CREATE GRAPH abort_first ANY');
    SELECT to_regnamespace('abort_first') IS NOT NULL;
    \set ON_ERROR_STOP off
    SELECT v FROM gql.request('RETURN 1/0 AS v') AS t(v numeric);
    \echo :SQLSTATE
    SELECT gql.request('CREATE GRAPH abort_second ANY');
    \echo :SQLSTATE
    ROLLBACK;
    \set ON_ERROR_STOP on
    SELECT pg_backend_pid() = :backend, pg_current_xact_id_if_assigned() IS NULL,
           to_regnamespace('abort_first') IS NULL, to_regnamespace('abort_second') IS NULL;
    SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
});
is_deeply([$abort_rc, $abort_out], [0, "t\n22012\n25P02\nt|t|t|t\nt"],
    'failure aborts the catalog transaction until rollback on the same connection') or diag $abort_err;

# §4.6.4. Only the host controls savepoints. Errors reach that agent,
# including the failed state until ROLLBACK TO. A released inner savepoint
# is still subordinate to an outer one. The original backend remains usable.
my ($sp_rc, $sp_out, $sp_err) = $node->psql('postgres', $owner . q{
    SELECT pg_backend_pid() AS pid, 'retained._graph'::regclass::oid AS old_id \gset
    BEGIN;
    SELECT gql.request('CREATE GRAPH sp_keep ANY');
    SELECT pg_current_xact_id() AS outer_xid \gset
    SAVEPOINT enclosing;
    SELECT gql.request('CREATE OR REPLACE GRAPH retained ANY');
    SAVEPOINT nested;
    SELECT gql.request('CREATE GRAPH sp_lost ANY');
    RELEASE SAVEPOINT nested;
    SELECT to_regnamespace('sp_lost') IS NOT NULL, 'retained._graph'::regclass::oid <> :old_id;
    \set ON_ERROR_STOP off
    SELECT v FROM gql.request('RETURN 1/0 AS v') AS t(v numeric);
    \echo :SQLSTATE
    SELECT gql.request('DROP GRAPH sp_keep');
    \echo :SQLSTATE
    ROLLBACK TO SAVEPOINT enclosing;
    \set ON_ERROR_STOP on
    SELECT pg_current_xact_id() = :'outer_xid'::xid8, 'retained._graph'::regclass::oid = :old_id,
           to_regnamespace('sp_lost') IS NULL, to_regnamespace('sp_keep') IS NOT NULL;
    DO $$ BEGIN
        BEGIN
            PERFORM gql.request('CREATE GRAPH sp_recovered ANY');
            RAISE EXCEPTION 'procedure succeeded after rollback was requested';
        EXCEPTION WHEN SQLSTATE '25P02' THEN
            ASSERT SQLERRM='cannot start a GQL procedure after a failed GQL procedure', SQLERRM;
        END;
        ASSERT to_regnamespace('sp_recovered') IS NULL;
    END $$;
    RELEASE SAVEPOINT enclosing;
    \set ON_ERROR_STOP off
    COMMIT;
    \echo :SQLSTATE
    \set ON_ERROR_STOP on
    SELECT pg_backend_pid() = :pid, v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
});
is_deeply([$sp_rc, $sp_out], [0, "t|t\n22012\n25P02\nt|t|t|t\n40000\nt|t"],
    'savepoint recovery preserves the outer XID but cannot commit a failed GQL transaction') or diag $sp_err;
is($node->safe_psql('postgres', $owner . q{
    SELECT to_regnamespace('sp_lost') IS NULL,
           to_regnamespace('sp_recovered') IS NULL, to_regnamespace('sp_keep') IS NULL;
}), 't|t|t', 'a fresh backend sees no effects before or after the recovered error');

# §4.6.4 and §8.4 GR 1(b). The surrounding SQL COMMIT runs after the
# GQL request has succeeded. Observe the host's own diagnostics here.
# This does not test a GQL client's mapping to a class 40 condition.
my ($rc, $out, $err) = $node->psql('postgres', $owner . q{
    CREATE TEMP TABLE commit_parent (id integer PRIMARY KEY);
    CREATE TEMP TABLE commit_child (
        id integer CONSTRAINT commit_failure_fk REFERENCES pg_temp.commit_parent(id)
        DEFERRABLE INITIALLY DEFERRED
    );
    BEGIN;
    INSERT INTO pg_temp.commit_child VALUES (42);
    SELECT gql.request('DROP GRAPH /restored CREATE OR REPLACE GRAPH retained ANY
                        CREATE GRAPH ./transient ANY');
    SELECT 'retained._graph'::regclass::oid,
           to_regnamespace('restored') IS NULL,
           to_regnamespace('transient') IS NOT NULL,
           (SELECT count(*) FROM pg_temp.commit_child);
    \set ON_ERROR_STOP off
    COMMIT;
    \echo :SQLSTATE
    \set ON_ERROR_STOP on
    SELECT 'retained._graph'::regclass::oid, 'restored._graph'::regclass::oid;
    SELECT count(*), to_regnamespace('transient') IS NULL,
           (SELECT count(*) FROM pg_temp.commit_child)
    FROM gql.graphs WHERE graph_name IN ('retained','restored');
    SELECT gql.request('CREATE GRAPH CURRENT_SCHEMA/transient ANY DROP GRAPH transient');
    SELECT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'transient');
});
is($rc, 0, 'the same SQL connection continued after the failed commit');
my ($pending, $state, $recovered, $catalog, $next) = split /\n/, $out;
like($pending, qr/^\d+\|t\|t\|1$/, 'the catalog changes and deferred constraint violation coexisted');
isnt((split /\|/, $pending)[0], (split /\|/, $before)[1],
    'the replacement was live before the commit attempt');
is($state, '23503', 'SQL COMMIT reported the host foreign key violation');
like($err, qr/commit_failure_fk/, 'the error came from the deferred constraint');
is($recovered, (split /\|/, $before, 2)[1], 'the failed commit restored both graph identities');
is($catalog, '2|t|0', 'both graph registrations returned and new SQL and GQL changes disappeared');
is($next, 't', 'the next request reused the rolled-back name in the same session');

# IW003: EOF ends the session. Leave the encompassing SQL transaction open
# and confirm that its catalog changes actually ran before disconnecting.
my $during = $node->safe_psql('postgres', $owner . q{
    BEGIN;
    SELECT gql.request('DROP GRAPH HOME_SCHEMA/restored
                        CREATE OR REPLACE GRAPH ./retained ANY
                        CREATE GRAPH CURRENT_SCHEMA/transient ANY');
    SELECT pg_backend_pid(), 'retained._graph'::regclass::oid,
           to_regnamespace('restored') IS NULL, to_regnamespace('transient') IS NOT NULL;
});
my ($pid, $replacement, $dropped, $created) = split /\|/, $during;
like($pid, qr/^\d+$/, 'identified the disconnecting client backend');
isnt($replacement, (split /\|/, $before)[1], 'replacement has a new graph identity');
is($dropped, 't', 'drop was visible to the issuing session');
is($created, 't', 'creation was visible to the issuing session');

ok($node->poll_query_until('postgres',
    "SELECT NOT EXISTS (SELECT FROM pg_stat_activity WHERE pid = $pid)"),
    'the client session ended with an uncommitted transaction');

# §4.5, §4.6.4 and §4.7.3(8): the server rolls back on disconnect. Probe
# identities as well as names so that a drop-and-recreate cannot pass.
is($node->safe_psql('postgres', $owner . q{
    SELECT current_schema IS NULL, 'retained._graph'::regclass::oid,
           'restored._graph'::regclass::oid;
}), $before, 'both previously committed graph identities were restored');
is($node->safe_psql('postgres', $owner . q{
    SELECT to_regnamespace('transient') IS NULL,
           NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'transient');
    SELECT gql.request('DROP GRAPH retained DROP GRAPH /restored');
}), 't|t', 'no physical or catalog residue and the next session can reuse the root');

# The backend keeps its initial graph and a copy in a session parameter
# across SQL transactions. Change the generation in a second connection to
# model a replacement at exactly the same catalog OID and logical name.
$node->safe_psql('postgres', q{
    ALTER ROLE session_owner SET pg_gql.home_graph = 'session_target';
} . $owner . q{
    SELECT gql.request('CREATE GRAPH session_target ANY CREATE GRAPH pg_session_peer ANY');
    SELECT gql.create_graph('session_legacy');
    COMMENT ON COLUMN session_legacy._graph.generation IS NULL;
});
my $reader = $node->background_psql('postgres');
$reader->query_safe($owner . q{
    SELECT gql.request('SESSION SET GRAPH $saved = CURRENT_GRAPH');
});
my $read = q{
    SELECT count(*) FROM gql.request('MATCH (n) RETURN n') AS r(n gql.typed_node_value);
    SELECT count(*) FROM gql.request('USE $saved MATCH (n) RETURN n') AS r(n gql.typed_node_value);
};
my $stale = q{
    DO $$
    DECLARE q text;
    BEGIN
        FOREACH q IN ARRAY ARRAY['MATCH (n) RETURN n','USE $saved MATCH (n) RETURN n'] LOOP
            BEGIN
                PERFORM FROM gql.request(q) AS r(n gql.typed_node_value);
                RAISE EXCEPTION 'stale session graph reached a replacement';
            EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
            END;
        END LOOP;
    END $$;
    SELECT count(*) FROM gql.request('USE session_target MATCH (n) RETURN n') AS r(n gql.typed_node_value);
};
my $stamp = q{
    SELECT 'session_target._graph'::regclass::oid, col_description('session_target._graph'::regclass,2);
};
my $change = q{
    SELECT format('COMMENT ON COLUMN session_target._graph.generation IS %L',
                  col_description(format('%I._graph',storage_schema)::regclass,2))
        FROM gql.graphs WHERE graph_name = 'pg_session_peer' \gexec
};
my $pinned = $node->safe_psql('postgres', $owner . $stamp);
like($pinned, qr/^\d+\|pggql graph instance: [0-9a-f]{32}$/, 'the metadata OID has a generation');
is($reader->query_safe($read), "0\n0", 'both pins initially resolve');
$node->safe_psql('postgres', $owner . 'BEGIN;' . $change . 'ROLLBACK;');
is($reader->query_safe($read), "0\n0", 'rollback preserved both pins across sessions');
my $changed = $node->safe_psql('postgres', $owner . $change . $stamp);
is((split /\|/, $changed)[0], (split /\|/, $pinned)[0], 'the simulated recycled OID is identical');
isnt($changed, $pinned, 'the committed generation differs');
is($reader->query_safe($stale), '0', 'OID reuse invalidates both pins but permits explicit lookup');
$reader->query_safe(q{
    SELECT gql.request('SESSION CLOSE');
    SELECT gql.request('SESSION SET GRAPH $saved = CURRENT_GRAPH');
});
is($reader->query_safe($read), "0\n0", 'a fresh session takes the current identity');
$node->safe_psql('postgres', $owner . q{
    SELECT gql.request('CREATE OR REPLACE GRAPH session_target ANY');
});
is($reader->query_safe($stale), '0', 'ordinary same-name replacement also invalidates both pins');
$reader->quit;

# A normal dump preserves the instance independently of the logical name.
# A graph with no generation marker simulates storage from an older release.
my $markers = $owner . q{
    SELECT graph_name, col_description(format('%I._graph',storage_schema)::regclass,2)
        FROM gql.graphs ORDER BY graph_name;
};
my $saved = $node->safe_psql('postgres', $markers);
like($saved, qr/^session_legacy\|$/m, 'the legacy graph has no marker');
like($saved, qr/^pg_session_peer\|pggql graph instance: [0-9a-f]{32}$/m, 'the mapped name still resolves');
my $dump = $node->basedir . '/session.dump';
$node->command_ok(['pg_dump', '--format=custom', '--file', $dump, '--dbname', $node->connstr('postgres')],
    'dump graph names and instance markers');
$node->safe_psql('postgres', 'CREATE DATABASE session_restored');
$node->command_ok(['pg_restore', '--exit-on-error', '--dbname', $node->connstr('session_restored'), $dump],
    'restore graphs with and without markers');
is($node->safe_psql('session_restored', $markers), $saved, 'names and markers survive logical restore');
is($node->safe_psql('session_restored', $owner . q{
    SELECT gql.request('SESSION SET GRAPH session_legacy SESSION SET GRAPH $old = CURRENT_GRAPH');
    SELECT count(*) FROM gql.request('USE $old MATCH (n) RETURN n') AS r(n gql.node_value);
    SELECT gql.request('SESSION SET GRAPH pg_session_peer');
    SELECT count(*) FROM gql.request('MATCH (n) RETURN n') AS r(n gql.typed_node_value);
}), "0\n0", 'restored legacy and mapped graphs both support session access');

# §§4.3.1, 4.4.4 and 4.16.7. A physical database copy preserves the
# graph metadata OID, graph and row generations and local IDs. The database
# itself must still distinguish the copied objects on lookup and comparison.
$node->safe_psql('postgres', q{
    SELECT gql.request('CREATE GRAPH scope_graph ANY');
    BEGIN;
    INSERT INTO scope_graph._ids (id,kind) VALUES ('1','n'),('2','e');
    INSERT INTO scope_graph.nodes (id,labels) VALUES ('1',ARRAY['N']);
    INSERT INTO scope_graph.edges (id,source,target,label) VALUES ('2','1','1','E');
    COMMIT;
    CREATE TABLE scope_graph.saved_refs AS
        SELECT * FROM gql.request('USE scope_graph MATCH (n:N)-[e:E]->() RETURN n, e')
        AS r(n gql.node_reference,e gql.edge_reference);
});
my $identity = q{
    SELECT 'scope_graph._graph'::regclass::oid, n._incarnation, e._incarnation
        FROM scope_graph.nodes n CROSS JOIN scope_graph.edges e;
};
my $base_ids = $node->safe_psql('postgres', $identity);
my $compare = q{
    SELECT gql._compare_references(n,gql.pack_node_reference('scope_graph','1')) = 0,
           gql._compare_references(e,gql.pack_edge_reference('scope_graph','2')) = 0
        FROM scope_graph.saved_refs;
};
is($node->safe_psql('postgres', $compare), 't|t', 'live MATCH references survive a backend change');
$node->safe_psql('postgres', 'CREATE DATABASE scope_clone TEMPLATE postgres');
is($node->safe_psql('scope_clone', $identity), $base_ids,
    'template copy preserves the graph OID and both row incarnations');
my $foreign = q{
    SET plpgsql.check_asserts = on;
    -- Isolate each expected execution failure, keeping the saved references.
    DO $refs$
    DECLARE
        params gql.parameter[];
        statement text;
    BEGIN
        SELECT ARRAY[ROW('n',n)::gql.parameter,ROW('e',e)::gql.parameter]
        INTO STRICT params FROM scope_graph.saved_refs;
        ASSERT (SELECT v FROM gql.request(
            'USE scope_graph MATCH (n:N)-[e:E]->() RETURN n <> $n AND e <> $e AS v',
            params) AS r(v boolean));
        ASSERT (SELECT gql._compare_references(n,params[1].value) = 0
                   AND gql._compare_references(e,params[2].value) = 0
            FROM gql.request('RETURN $n AS n, $e AS e',params) AS r(n gql.node_reference,e gql.edge_reference));
        FOR statement IN VALUES ('RETURN $n.p AS v'), ('RETURN $e.p AS v') LOOP
            BEGIN
                PERFORM FROM gql.request(statement,params) AS r(v gql.property_scalar);
                RAISE EXCEPTION 'a foreign reference read a local property in %',statement;
            EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
        FOR statement IN VALUES ('RETURN $n IS TYPED NODE LABEL N AS v'),
                                ('RETURN $e IS TYPED (:N)-[:E]->(:N) AS v') LOOP
            BEGIN
                PERFORM FROM gql.request(statement,params) AS r(v boolean);
                RAISE EXCEPTION 'a foreign reference read a local descriptor in %',statement;
            EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
    END $refs$;
};
is($node->safe_psql('scope_clone', $compare . $foreign), 'f|f',
    'references from another database can be copied but cannot bind or resolve locally');

# Use the MATCH encoder in a separate cluster with identical graph and
# row coordinates. Only the system identifier differs between the frames.
my $other = PostgreSQL::Test::Cluster->new('reference');
$other->init(force_initdb => 1);
$other->start;
my ($graph_oid, $node_uuid, $edge_uuid) = split /\|/, $base_ids;
my $encoded = $other->safe_psql('postgres', qq{
    CREATE EXTENSION pg_gql;
    SELECT gql._matched_element_reference($graph_oid,'1','$node_uuid',true),
           gql._matched_element_reference($graph_oid,'2','$edge_uuid',false);
});
$other->stop;
my ($node_ref, $edge_ref) = split /\|/, $encoded;
is($node->safe_psql('postgres', qq{
    UPDATE scope_graph.saved_refs SET n = '$node_ref', e = '$edge_ref';
} . $compare . $foreign), 'f|f',
    'another cluster cannot reuse either reference despite identical database and object coordinates');

# §20.9 GR5. Check every status from a wide GF20 terminal sort without
# writing thousands of warnings to a regression expected file.
my ($keys_rc, $keys_out, $keys_err) = $node->psql('postgres', $owner . q{
    SELECT gql.request('CREATE GRAPH wide_keys ANY');
    SELECT gql.request('SESSION SET GRAPH wide_keys');
    SELECT gql.request('INSERT (:N),(:N)');
    SET client_min_messages = warning;
    \set VERBOSITY sqlstate
    SELECT count(*) FROM gql.request(
        'MATCH (n:N) RETURN COUNT(*) AS z ORDER BY ' ||
        repeat('COUNT(n.x),',1699) || 'COUNT(n.x)') AS t(z bigint);
});
is($keys_rc, 0, 'wide terminal aggregate sort succeeds');
is($keys_out, '2', 'repeated terminal keys retain both input rows');
my @key_warnings = ($keys_err =~ /\bWARNING:\s+01G11\b/g);
is(scalar @key_warnings, 3400, 'each of 1700 key occurrences eliminates one NULL per row')
    or diag(substr($keys_err, 0, 200));

my ($count_rc, $count_out, $count_err) = $node->psql('postgres', $owner . q{
    SELECT gql.request('CREATE GRAPH wide_count_status ANY');
    SELECT gql.request('SESSION SET GRAPH wide_count_status');
    SELECT gql.request('INSERT (:One),(:Many),(:Many)');
    SET client_min_messages = warning;
    \set VERBOSITY verbose
    DO $$
    DECLARE
        p text := '((1/3)'||repeat('*(1/3)',16)||')';
        label text;
        quantifier text;
        q text;
    BEGIN
        FOREACH label IN ARRAY ARRAY['One','Many','Empty'] LOOP
            FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                q := 'MATCH (:'||label||') RETURN COUNT('||quantifier||'NULLIF('||p||','||p||')) AS v';
                PERFORM FROM gql.request(q) AS t(v bigint);
                q := 'MATCH (:'||label||') RETURN COUNT('||quantifier||'('||p||'*NULL)) AS v';
                PERFORM FROM gql.request(q) AS t(v bigint);
            END LOOP;
        END LOOP;
    END $$;
});
is($count_rc, 0, 'wide unit COUNT null elimination succeeds') or diag($count_err);
my @count_warnings = ($count_err =~ /WARNING:\s+01G11: null value eliminated in GQL set function/g);
my @count_details = ($count_err =~ /DETAIL:\s+Status: warn: null value eliminated in set function/g);
is(scalar @count_warnings, 18, 'each NULL operand emits one warning per binding')
    or diag($count_err);
is(scalar @count_details, 18, 'each NULL warning retains its request detail')
    or diag($count_err);

is($node->safe_psql('postgres', $owner . q{
    SELECT gql.request('CREATE GRAPH wide_extrema_status ANY');
    SELECT gql.request('SESSION SET GRAPH wide_extrema_status');
    SELECT gql.request('INSERT (:One {x:1}),(:Many {x:1}),(:Many {x:3})');
    SET plpgsql.check_asserts = on;
    -- Keep the fixture and loop counters across per-case rollbacks (§4.6.2 D5).
    DO $$
    DECLARE
        p text;
        bad text;
        operand text;
        q text;
        label text;
        fn text;
        quant text;
        n integer;
        actual integer;
        nonnull integer;
        expected integer;
        expected_value boolean;
        all_expected boolean;
        details text;
    BEGIN
        FOR n IN 16..17 LOOP
            p := '((1/3)'||repeat('*(1/3)',n-1)||')';
            bad := replace(p,'1/3','1/0');
            FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
                FOREACH label IN ARRAY ARRAY['One','Many','Empty'] LOOP
                    expected := CASE label WHEN 'One' THEN 1 WHEN 'Many' THEN 2 ELSE 0 END;
                    FOREACH quant IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                        FOR q,expected_value IN SELECT * FROM (VALUES
                            ('MATCH (:'||label||') RETURN '||fn||'('||quant||p||')='||p||' AS v',true),
                            ('MATCH (:'||label||') RETURN '||p||'='||fn||'('||quant||p||') AS v',true),
                            ('MATCH (:'||label||') RETURN '||fn||'('||quant||p||')=MAX('||p||') AS v',true),
                            ('MATCH (:'||label||') RETURN '||fn||'('||quant||p||')>0 AS v',true),
                            ('MATCH (:'||label||') RETURN 0<'||fn||'('||quant||p||') AS v',true),
                            ('MATCH (:'||label||') RETURN '||fn||'('||quant||p||')<0 AS v',false)
                        ) AS forms(source,value) LOOP
                            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                                NOT EXISTS (SELECT FROM gql.flag(q,'wide_extrema_status')),q;
                            SELECT count(*),count(v),
                                coalesce(bool_and(v IS NOT DISTINCT FROM expected_value),true)
                                INTO actual,nonnull,all_expected FROM gql.request(q) AS t(v boolean);
                            ASSERT actual=expected AND nonnull=expected AND all_expected,q;
                        END LOOP;
                        FOREACH operand IN ARRAY ARRAY[
                            'COALESCE('||p||','||p||')',
                            'CASE WHEN TRUE THEN '||p||' ELSE '||p||' END',
                            'NULLIF('||p||',('||p||'-'||p||'))',
                            'COALESCE('||p||','||bad||')',
                            'CASE WHEN FALSE THEN '||bad||' ELSE '||p||' END'] LOOP
                            FOR q,expected_value IN SELECT * FROM (VALUES
                                ('MATCH (:'||label||') RETURN '||fn||'('||quant||operand||')='||p||' AS v',true),
                                ('MATCH (:'||label||') RETURN '||p||'='||fn||'('||quant||operand||') AS v',true),
                                ('MATCH (:'||label||') RETURN '||fn||'('||quant||operand||')>0 AS v',true),
                                ('MATCH (:'||label||') RETURN '||fn||'('||quant||operand||')<0 AS v',false)
                            ) AS forms(source,value) LOOP
                                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                                    NOT EXISTS (SELECT FROM gql.flag(q,'wide_extrema_status')),q;
                                SELECT count(*),count(v),
                                    coalesce(bool_and(v IS NOT DISTINCT FROM expected_value),true)
                                    INTO actual,nonnull,all_expected FROM gql.request(q) AS t(v boolean);
                                ASSERT actual=expected AND nonnull=expected AND all_expected,q;
                            END LOOP;
                        END LOOP;
                        FOREACH operand IN ARRAY ARRAY[
                            'COALESCE('||bad||','||p||')',
                            'CASE WHEN TRUE THEN '||bad||' ELSE '||p||' END',
                            'NULLIF('||p||','||bad||')'] LOOP
                            q := 'MATCH (:'||label||') RETURN '||fn||'('||quant||operand||')>0 AS v';
                            BEGIN
                                PERFORM FROM gql.request(q) AS t(v boolean);
                                ASSERT expected=0,q;
                            EXCEPTION WHEN division_by_zero THEN
                                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                                ASSERT expected>0 AND
                                    details='Status: error: data exception - division by zero',q;
                            END;
                            ROLLBACK;
                        END LOOP;
                        q := 'MATCH (:'||label||') RETURN '||fn||'('||quant||p||'/('||p||'-'||p||'))>0 AS v';
                        BEGIN
                            PERFORM FROM gql.request(q) AS t(v boolean);
                            ASSERT expected=0,q;
                        EXCEPTION WHEN division_by_zero THEN
                            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                            ASSERT expected>0 AND
                                details='Status: error: data exception - division by zero',q;
                        END;
                        ROLLBACK;
                        q := 'MATCH (:'||label||') RETURN '||fn||'('||quant||p||'/('||p||'-'||p||')*NULL)=0 AS v';
                        SELECT count(*),coalesce(bool_and(v IS NULL),true) INTO actual,all_expected
                            FROM gql.request(q) AS t(v boolean);
                        ASSERT actual=expected AND all_expected,q;
                        q := 'MATCH (:'||label||') RETURN '||fn||'('||quant||'('||p||'/('||p||'-'||p||'))*NULL)=0 AS v';
                        BEGIN
                            PERFORM FROM gql.request(q) AS t(v boolean);
                            ASSERT expected=0,q;
                        EXCEPTION WHEN division_by_zero THEN
                            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                            ASSERT expected>0 AND
                                details='Status: error: data exception - division by zero',q;
                        END;
                        ROLLBACK;
                    END LOOP;
                END LOOP;
                FOREACH quant IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                    FOREACH operand IN ARRAY ARRAY[p,
                        'COALESCE('||p||','||p||')',
                        'CASE WHEN TRUE THEN '||p||' ELSE '||p||' END',
                        'NULLIF('||p||',('||p||'-'||p||'))'] LOOP
                        q := 'MATCH (:One) RETURN '||fn||'('||quant||operand||') AS v';
                        BEGIN
                            SELECT count(*),count(v),coalesce(bool_and(v>0 AND scale(v)=1000*n),true)
                                INTO actual,nonnull,all_expected FROM gql.request(q) AS t(v numeric);
                            ASSERT n=16 AND actual=1 AND nonnull=1 AND all_expected,q;
                        EXCEPTION WHEN numeric_value_out_of_range THEN
                            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                            ASSERT n=17 AND
                                details='Status: error: data exception - numeric value out of range',q;
                        END;
                        ROLLBACK;
                    END LOOP;
                END LOOP;
                q := 'MATCH (:One) RETURN '||fn||'(DISTINCT '||p||')>0 AS v';
                SELECT count(*),count(v),coalesce(bool_and(v IS TRUE),true)
                    INTO actual,nonnull,all_expected FROM gql.request(q) AS t(v boolean);
                ASSERT actual=1 AND nonnull=1 AND all_expected,q;
                IF n=17 THEN
                    q := 'MATCH (:One) RETURN '||fn||'((COALESCE('||p||','||p||')+0))>0 AS v';
                    ASSERT (SELECT v IS TRUE FROM gql.request(q) AS t(v boolean)),q;
                    FOREACH operand IN ARRAY ARRAY[
                        'COALESCE('||p||',('||p||'*1.0))',
                        'NULLIF('||p||',(('||p||'-'||p||')*1.0))'] LOOP
                        q := 'MATCH (:One) RETURN '||fn||'('||operand||')>0 AS v';
                        -- Both choices retain the exact selected value for comparison.
                        ASSERT (SELECT v IS TRUE FROM gql.request(q) AS t(v boolean)),q;
                        -- Publishing the same material value still exceeds the SQL scale limit.
                        q := 'MATCH (:One) RETURN '||fn||'('||operand||') AS v';
                        BEGIN
                            PERFORM FROM gql.request(q) AS t(v numeric);
                            RAISE EXCEPTION 'expected an exact output range error: %',q;
                        EXCEPTION WHEN numeric_value_out_of_range THEN
                            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                            ASSERT SQLERRM='GQL exact arithmetic exceeds the supported result precision'
                                AND details='Status: error: data exception - numeric value out of range',q;
                        END;
                        ROLLBACK;
                    END LOOP;
                END IF;
            END LOOP;
        END LOOP;
        FOREACH label IN ARRAY ARRAY['One','Many','Empty'] LOOP
            expected := CASE label WHEN 'One' THEN 1 WHEN 'Many' THEN 2 ELSE 0 END;
            q := 'MATCH (:'||label||') RETURN COUNT(DISTINCT COALESCE('||p||','||p||
                ')) AS c, MIN(DISTINCT '||p||')='||p||' AS lo, MAX('||p||')>0 AS hi';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'wide_extrema_status')),q;
            SELECT count(*),coalesce(bool_and(c IS NOT DISTINCT FROM 1 AND lo IS TRUE AND hi IS TRUE),true)
                INTO actual,all_expected FROM gql.request(q) AS t(c bigint,lo boolean,hi boolean);
            ASSERT actual=expected AND all_expected,q;
            q := 'MATCH (:'||label||') RETURN MAX('||p||')>0 AS hi, MIN(DISTINCT '||
                p||')='||p||' AS lo, COUNT(DISTINCT COALESCE('||p||','||p||')) AS c';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'wide_extrema_status')),q;
            SELECT count(*),coalesce(bool_and(c IS NOT DISTINCT FROM 1 AND lo IS TRUE AND hi IS TRUE),true)
                INTO actual,all_expected FROM gql.request(q) AS t(hi boolean,lo boolean,c bigint);
            ASSERT actual=expected AND all_expected,q;
        END LOOP;
    END $$;
    SELECT 'unit extrema checked';
}), 'unit extrema checked', 'unit MIN and MAX compare closed exact values without early numeric output');

my ($extrema_rc, $extrema_out, $extrema_err) = $node->psql('postgres', $owner . q{
    SELECT gql.request('SESSION SET GRAPH wide_extrema_status');
    SET client_min_messages = warning;
    SET plpgsql.check_asserts = on;
    \set VERBOSITY verbose
    DO $$
    DECLARE
        p text := '((1/3)'||repeat('*(1/3)',16)||')';
        p9 text := '((1/3)'||repeat('*(1/3)',8)||')';
        q text;
        label text;
        fn text;
        quant text;
        operand text;
        lhs boolean;
        expected integer;
        actual integer;
        all_null boolean;
        all_true boolean;
        args gql.parameter[] := ARRAY[ROW('s',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter];
    BEGIN
        FOREACH label IN ARRAY ARRAY['One','Many','Empty'] LOOP
            expected := CASE label WHEN 'One' THEN 1 WHEN 'Many' THEN 2 ELSE 0 END;
            FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
                FOREACH quant IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                    FOREACH lhs IN ARRAY ARRAY[true,false] LOOP
                        FOREACH operand IN ARRAY ARRAY['('||p||'*NULL)',
                            'NULLIF('||p||','||p||')','CASE WHEN FALSE THEN '||p||' END',
                            '(NULLIF('||p||','||p||')+0)',
                            '(0+NULLIF('||p||','||p||'))',
                            '(NULLIF('||p||','||p||')-0)',
                            '(0-NULLIF('||p||','||p||'))',
                            '(NULLIF('||p||','||p||')*1)',
                            '(1*NULLIF('||p||','||p||'))',
                            '(+NULLIF('||p||','||p||'))',
                            '(-NULLIF('||p||','||p||'))',
                            '((CASE WHEN FALSE THEN '||p||' END)+COALESCE('||p||','||p||'))',
                            '(COALESCE('||p||','||p||')+(CASE WHEN FALSE THEN '||p||' END))',
                            '((CASE WHEN FALSE THEN '||p||' END)-COALESCE('||p||','||p||'))',
                            '(COALESCE('||p||','||p||')-(CASE WHEN FALSE THEN '||p||' END))',
                            '((CASE WHEN FALSE THEN '||p9||' END)*COALESCE('||p9||','||p9||'))',
                            '(COALESCE('||p9||','||p9||')*(CASE WHEN FALSE THEN '||p9||' END))'] LOOP
                            q := 'MATCH (:'||label||') RETURN '||
                                CASE WHEN lhs THEN fn||'('||quant||operand||')=0'
                                     ELSE '0='||fn||'('||quant||operand||')' END||' AS v';
                            RAISE INFO 'unit extrema NULL expected=%',expected;
                            SELECT count(*),coalesce(bool_and(v IS NULL),true) INTO actual,all_null
                                FROM gql.request(q) AS t(v boolean);
                            ASSERT actual=expected AND all_null,q;
                        END LOOP;
                    END LOOP;
                END LOOP;
            END LOOP;
            -- NULLIF evaluates two identical products before the
            -- aggregate removes the NULL. COUNT returns zero.
            FOREACH fn IN ARRAY ARRAY['MIN','MAX','COUNT','SUM','AVG'] LOOP
                operand := '($s*(m.x/2))';
                IF fn IN ('SUM','AVG') THEN
                    operand := operand||'+1e0';
                END IF;
                FOREACH quant IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                    q := 'MATCH (m:'||label||') RETURN CASE '||fn||'('||quant||
                         'NULLIF('||operand||','||operand||')) WHEN '||
                         CASE WHEN fn='COUNT' THEN '= 0' ELSE 'IS NULL' END||
                         ' THEN TRUE ELSE FALSE END AS v';
                    RAISE INFO 'unit extrema NULL expected=%',expected;
                    SELECT count(*),coalesce(bool_and(v IS TRUE),true) INTO actual,all_true
                        FROM gql.request(q,args) AS t(v boolean);
                    ASSERT actual=expected AND all_true,q;
                END LOOP;
            END LOOP;
        END LOOP;
    END $$;
});
my @extrema_warnings = ($extrema_err =~ /WARNING:\s+01G11: null value eliminated in GQL set function/g);
my @extrema_details = ($extrema_err =~ /DETAIL:\s+Status: warn: null value eliminated in set function/g);
my @extrema_case_counts;
while ($extrema_err =~ /INFO:\s+00000: unit extrema NULL expected=(\d+)\n(.*?)(?=INFO:\s+00000: unit extrema NULL expected=|\z)/sg)
{
    my ($expected, $messages) = ($1, $2);
    my @warnings = ($messages =~ /WARNING:\s+01G11: null value eliminated in GQL set function/g);
    my @details = ($messages =~ /DETAIL:\s+Status: warn: null value eliminated in set function/g);
    push @extrema_case_counts, [$expected, scalar @warnings, scalar @details];
}
my @expected_extrema_counts = map { [$_,$_,$_] } ((1) x 219, (2) x 219, (0) x 219);
is_deeply([$extrema_rc, scalar @extrema_warnings, scalar @extrema_details, \@extrema_case_counts],
    [0,657,657,\@expected_extrema_counts],
    'each unit aggregate NULL emits one warning and detail per binding') or diag($extrema_err);

is($node->safe_psql('postgres', q{
    SELECT gql.request('SESSION SET GRAPH wide_extrema_status');
    BEGIN;
    CREATE TEMP TABLE exact_calls (v integer);
    CREATE FUNCTION pg_temp.orig_multiply(bytea,bytea) RETURNS bytea
        AS '$libdir/pg_gql','pg_gql_wide_exact_multiply'
        LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;
    CREATE OR REPLACE FUNCTION gql._wide_exact_multiply(bytea,bytea) RETURNS bytea
        LANGUAGE plpgsql VOLATILE STRICT AS $$
        BEGIN
            INSERT INTO pg_temp.exact_calls VALUES (1);
            RETURN pg_temp.orig_multiply($1,$2);
        END $$;
    SET plpgsql.check_asserts = on;
    DO $$
    DECLARE
        p text := '((1/3)'||repeat('*(1/3)',16)||')';
        q text;
        label text;
        fn text;
        quant text;
        operand text;
        actual integer;
        nonnull integer;
        expected integer;
        calls integer;
        per_binding integer;
        expect_null boolean;
        all_true boolean;
    BEGIN
        FOREACH label IN ARRAY ARRAY['One','Many','Empty'] LOOP
            expected := CASE label WHEN 'One' THEN 1 WHEN 'Many' THEN 2 ELSE 0 END;
            FOREACH fn IN ARRAY ARRAY['MIN','MAX','SUM'] LOOP
                FOREACH quant IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                    FOR operand,per_binding,expect_null IN SELECT * FROM (VALUES
                        (p,16,false),
                        ('NULLIF('||p||',0)',16,false),
                        ('NULLIF('||p||','||p||')',32,true),
                        ('COALESCE('||p||','||p||')',16,false),
                        ('CASE WHEN TRUE THEN '||p||' ELSE '||p||' END',16,false),
                        ('NULLIF('||p||',('||p||'-'||p||'))',48,false)
                    ) AS forms(source,evaluations,null_result) LOOP
                        DELETE FROM pg_temp.exact_calls;
                        q := 'MATCH (:'||label||') RETURN '||fn||'('||quant||operand||')>0 AS v';
                        SELECT count(*),count(v),coalesce(bool_and(v IS TRUE),true) INTO actual,nonnull,all_true
                            FROM gql.request(q) AS t(v boolean);
                        SELECT count(*) INTO calls FROM pg_temp.exact_calls;
                        ASSERT actual=expected AND calls=per_binding*expected AND
                            (CASE WHEN expect_null THEN nonnull=0 ELSE nonnull=expected AND all_true END),q;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END $$;

    -- Count reached dynamic products per binding, including repeated selector tests.
    CREATE TEMP TABLE number_calls(v integer);
    CREATE FUNCTION pg_temp.number_op(bytea,bytea,integer,boolean,boolean) RETURNS bytea
        AS '$libdir/pg_gql','pg_gql_wide_number_step'
        LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;
    CREATE OR REPLACE FUNCTION gql._wide_number_step(bytea,bytea,integer,boolean,boolean) RETURNS bytea
        LANGUAGE plpgsql VOLATILE STRICT AS $$
        BEGIN
            INSERT INTO pg_temp.number_calls VALUES ($3);
            RETURN pg_temp.number_op($1,$2,$3,$4,$5);
        END $$;
    DO $probe$
    DECLARE
        args gql.parameter[];
        n gql.node_reference;
        term text;
        fn text;
        quant text;
        prefix text;
        t record;
        q text;
        got boolean[];
        count_steps int;
        bindings int;
    BEGIN
        PERFORM gql.request('INSERT (:Two {x:1}),(:Two {x:3})');
        SELECT gql.pack_node_reference('wide_extrema_status',id) INTO STRICT n
            FROM wide_extrema_status.nodes WHERE 'One'=ANY(labels);
        args := ARRAY[ROW('s',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter,
                      ROW('n',n)::gql.parameter];
        FOREACH prefix IN ARRAY ARRAY['MATCH (m:Two) ','MATCH (m:Empty) '] LOOP
            bindings := CASE prefix WHEN 'MATCH (m:Two) ' THEN 2 ELSE 0 END;
            FOR t IN SELECT * FROM (VALUES
                ('CASE COALESCE(@,0) WHEN = 0 THEN FALSE WHEN > 0 THEN TRUE ELSE FALSE END',1),
                ('CASE NULLIF(@,@) WHEN IS NULL THEN TRUE ELSE FALSE END',2),
                ('CASE COALESCE(@,0) WHEN > 0 THEN TRUE WHEN = @ THEN FALSE ELSE FALSE END',1),
                ('@>0',1),('NULLIF(@,0)>0',1),('NULLIF(@,@) IS NULL',2),
                ('NULLIF(@,m.m)>0',1),
                ('COALESCE(@,@)>0',1),('COALESCE(@,1e0)>0',1),
                ('COALESCE(1,@)>0',0),('COALESCE(NULLIF(@,@),@)>0',3),
                ('COALESCE(NULLIF(@,0),@)>0',1),
                ('(CASE WHEN TRUE THEN @ ELSE @ END)>0',1),
                ('(CASE WHEN FALSE THEN @ ELSE 1 END)>0',0),
                ('(CASE WHEN FALSE THEN @ WHEN TRUE THEN @ ELSE @ END)>0',1),
                ('(CASE TRUE WHEN FALSE THEN @ ELSE 1 END)>0',0),
                ('(CASE TRUE WHEN TRUE THEN @ ELSE @ END)>0',1),
                ('(CASE WHEN TRUE THEN @ ELSE 1/0 END)>0',1),
                ('COALESCE(@,1/0)>0',1)
            ) forms(test,calls) LOOP
                DELETE FROM pg_temp.number_calls;
                q := prefix||'RETURN '||replace(t.test,'@','($s*(m.x/2))')||' AS v';
                got := ARRAY(SELECT v FROM gql.request(q,args) t(v boolean));
                SELECT count(*) INTO count_steps FROM pg_temp.number_calls;
                ASSERT got=CASE WHEN bindings=0 THEN ARRAY[]::boolean[] ELSE ARRAY[true,true] END
                    AND count_steps=t.calls*bindings,q;
            END LOOP;
            -- The reference may be independent of the binding.
            -- Each reached input still contributes once to its unit table.
            FOREACH term IN ARRAY ARRAY['($s*(m.x/2))','($s*($n.x/2))'] LOOP
                FOREACH fn IN ARRAY ARRAY['MIN','MAX','COUNT','SUM','AVG'] LOOP
                    FOREACH quant IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                        FOR t IN SELECT * FROM (VALUES
                            ('#(@)>0',1,false),
                            ('CASE #(@) WHEN IS NULL THEN FALSE WHEN = 0 THEN FALSE WHEN > 0 THEN TRUE ELSE FALSE END',1,false),
                            ('#(COALESCE(@,@))>0',1,false),
                            (CASE WHEN fn='COUNT' THEN '#(NULLIF(@,@))=0' ELSE '#(NULLIF(@,@)) IS NULL' END,2,false),
                            ('#(CASE WHEN FALSE THEN @ ELSE 1 END)>0',0,false),
                            ('#(@+1e0)>0',2,true),
                            ('CASE #(@+1e0) WHEN IS NULL THEN FALSE WHEN > 0 THEN TRUE ELSE FALSE END',2,true)
                        ) forms(test,calls,approximate) LOOP
                            CONTINUE WHEN fn IN ('SUM','AVG') AND NOT t.approximate;
                            DELETE FROM pg_temp.number_calls;
                            q := prefix||'RETURN '||replace(replace(t.test,'#(',fn||'('||quant),'@',term)||' AS v';
                            got := ARRAY(SELECT v FROM gql.request(q,args) AS r(v boolean));
                            SELECT count(*) INTO count_steps FROM pg_temp.number_calls;
                            ASSERT got=CASE WHEN bindings=0 THEN ARRAY[]::boolean[] ELSE ARRAY[true,true] END
                                AND count_steps=t.calls*bindings,q;
                        END LOOP;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END $probe$;
    ROLLBACK;
    SELECT 'evaluations checked';
}), 'evaluations checked', 'each unit MIN, MAX and SUM evaluates each selected product once per binding');

# §4.6.2 D6. Run the same trigger immediately and during termination.
# DO and CALL end transactions through SPI, outside the top-level
# transaction command path. Run a procedure in each transaction first.
my $spi_steps = q{
    prior xid8 := pg_current_xact_id();
    ok boolean;
BEGIN
    SELECT v INTO STRICT ok FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
    ASSERT ok;
    INSERT INTO event_queue(label) VALUES (origin||'_commit'),(origin||'_commit_loop');
    COMMIT;
    ASSERT pg_current_xact_id() <> prior;
    prior := pg_current_xact_id();
    -- A cursor need not restore the outer snapshot after COMMIT.
    -- Firing its event now must still be possible.
    FOR ok IN INSERT INTO event_queue(label) VALUES (origin||'_now')
              RETURNING TRUE LOOP
        ASSERT ok;
    END LOOP;
    SET CONSTRAINTS ALL IMMEDIATE;
    SELECT v INTO STRICT ok FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
    ASSERT ok;
    INSERT INTO event_queue(label) VALUES (origin||'_immediate'),(origin||'_immediate_loop');
    SET CONSTRAINTS ALL DEFERRED;
    INSERT INTO event_queue(label) VALUES (origin||'_chain'),(origin||'_chain_loop');
    COMMIT AND CHAIN;
    ASSERT pg_current_xact_id() <> prior;
    SELECT v INTO STRICT ok FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
    ASSERT ok;
END
};
my ($end_rc, $end_out, $end_err) = $node->psql('postgres', q{
CREATE SCHEMA d6_probe;
SET search_path = d6_probe, pg_catalog;
SET plpgsql.check_asserts = on;
CREATE TABLE event_queue(label text, program text DEFAULT 'RETURN TRUE AS v', xid xid8 DEFAULT pg_current_xact_id());
CREATE TABLE events(label text PRIMARY KEY, state text, same_xid boolean, result boolean);
CREATE FUNCTION dispatch() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    got boolean;
    state text := '00000';
BEGIN
    BEGIN
        IF starts_with(NEW.program, 'CREATE GRAPH ') THEN
            PERFORM gql.request(NEW.program);
            got := true;
        ELSIF right(NEW.label,5) = '_loop' THEN
            -- FOR SELECT opens a separate portal inside the trigger.
            FOR got IN SELECT v FROM gql.request(NEW.program) AS t(v boolean) LOOP
                EXIT;
            END LOOP;
        ELSE
            SELECT v INTO STRICT got FROM gql.request(NEW.program) AS t(v boolean);
        END IF;
    EXCEPTION WHEN SQLSTATE '25000' THEN
        IF SQLERRM <> 'cannot start a GQL request during transaction termination' OR NEW.label='uncaught' THEN
            RAISE;
        END IF;
        state := SQLSTATE;
    END;
    INSERT INTO events VALUES (NEW.label,state,pg_current_xact_id()=NEW.xid,got);
    RETURN NEW;
END $$;
CREATE CONSTRAINT TRIGGER at_end AFTER INSERT ON event_queue DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION dispatch();

BEGIN;
SELECT gql.request('CREATE GRAPH before_end ANY');
INSERT INTO event_queue(label) VALUES ('commit_1'),('commit_2');
SELECT count(*) FROM events;
COMMIT;
SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
BEGIN;
INSERT INTO event_queue(label) VALUES ('now');
SET CONSTRAINTS ALL IMMEDIATE;
INSERT INTO event_queue(label) VALUES ('immediate');
SET CONSTRAINTS ALL DEFERRED;
INSERT INTO event_queue(label) VALUES ('prepare');
PREPARE TRANSACTION 'test_d6';
SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
COMMIT PREPARED 'test_d6';
BEGIN;
SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
INSERT INTO event_queue(label) VALUES ('chain');
COMMIT AND CHAIN;
SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
INSERT INTO event_queue(label) VALUES ('abort');
ROLLBACK;
BEGIN;
SAVEPOINT a;
INSERT INTO event_queue(label) VALUES ('undone');
ROLLBACK TO a;
SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
INSERT INTO event_queue(label) VALUES ('release');
RELEASE SAVEPOINT a;
COMMIT;
BEGIN;
SELECT gql.request('CREATE GRAPH undone_by_end ANY');
INSERT INTO event_queue(label) VALUES ('uncaught');
\set ON_ERROR_STOP off
COMMIT;
\echo :SQLSTATE
\set ON_ERROR_STOP on
SELECT v, to_regnamespace('undone_by_end') IS NULL
    FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
BEGIN;
\set ON_ERROR_STOP off
SELECT 1/0;
\echo :SQLSTATE
\set ON_ERROR_STOP on
COMMIT;
SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
DO $$
DECLARE origin constant text := 'do';
} . $spi_steps . q{$$;
\set ON_ERROR_STOP off
DO $$
BEGIN
    PERFORM v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
    INSERT INTO event_queue(label) VALUES ('uncaught');
    COMMIT;
END $$;
\echo :SQLSTATE
\set ON_ERROR_STOP on
SELECT count(*) FROM event_queue WHERE label = 'uncaught';
CREATE PROCEDURE do_steps() LANGUAGE plpgsql AS $$
DECLARE origin constant text := 'call';
} . $spi_steps . q{$$;
CALL do_steps();
SELECT label,state,same_xid,coalesce(result,false) FROM events ORDER BY label COLLATE "C";
});
my @end_events = grep { length } split /\n/, $end_out;
is_deeply([$end_rc, @end_events],
    [0, qw(0 t t t t t 25000 t|t 22012 t 25000 0),
     qw(call_chain|25000|t|f call_chain_loop|25000|t|f call_commit|25000|t|f call_commit_loop|25000|t|f
        call_immediate|00000|t|t call_immediate_loop|00000|t|t call_now|00000|t|t
        chain|25000|t|f commit_1|25000|t|f commit_2|25000|t|f
        do_chain|25000|t|f do_chain_loop|25000|t|f do_commit|25000|t|f do_commit_loop|25000|t|f
        do_immediate|00000|t|t do_immediate_loop|00000|t|t do_now|00000|t|t
        immediate|00000|t|t now|00000|t|t prepare|25000|t|f release|25000|t|f)],
    'explicit transaction termination blocks deferred requests and resets on the next transaction')
    or diag($end_err);

# A fresh backend has not installed the utility hook when DO or CALL
# starts. The first request must still protect this transaction, even
# when CALL has an output row or a cursor hides the enclosing portal.
subtest 'first GQL request inside DO or CALL, or in a deferred trigger' => sub {
    my $setup = q{
        SET search_path = d6_probe, pg_catalog;
        SET plpgsql.check_asserts = on;
    };
    $node->safe_psql('postgres', $setup . q{
        CREATE PROCEDURE first_call(origin text) LANGUAGE plpgsql AS $$
        DECLARE
    } . $spi_steps . q{$$;
        CREATE PROCEDURE first_output(origin text, OUT reply text) LANGUAGE plpgsql AS $$
        BEGIN
            DECLARE
    } . $spi_steps . q{;
            reply := 'delivered';
        END $$;
    });
    my $first_do = q{
        DO $$
        DECLARE origin constant text := 'cold_do';
    } . $spi_steps . q{$$;};
    my $first_cursor = q{
        DO $$
        DECLARE ok boolean;
        BEGIN
            FOR ok IN SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean) LOOP
                ASSERT ok;
            END LOOP;
            ASSERT FOUND;
            INSERT INTO event_queue(label) VALUES ('cold_cursor_commit'),('cold_cursor_commit_loop');
            COMMIT;
        END $$;
    };
    my $fresh = q{
        SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
    };
    # Each safe_psql starts a separate connection. Issue the final
    # request on that same connection after the outer portal is gone.
    is($node->safe_psql('postgres', $setup . $first_do . $fresh), 't', 'after DO');
    is($node->safe_psql('postgres', $setup . q{CALL first_call('cold_call');} . $fresh),
        't', 'after CALL');
    is($node->safe_psql('postgres', $setup . q{CALL first_output('cold_out',NULL);} . $fresh),
        "delivered\nt", 'after delivery of the CALL output row');
    is($node->safe_psql('postgres', $setup . $first_cursor . $fresh), 't', 'after FOR SELECT and INSERT');

    my @expected = qw(cold_cursor_commit|25000|t|f cold_cursor_commit_loop|25000|t|f);
    for my $prefix (qw(cold_do cold_call cold_out))
    {
        push @expected, map { $prefix . '_' . $_ }
            qw(chain|25000|t|f chain_loop|25000|t|f commit|25000|t|f commit_loop|25000|t|f
               immediate|00000|t|t immediate_loop|00000|t|t now|00000|t|t);
    }
    my $seen = $node->safe_psql('postgres', q{
        SELECT label,state,same_xid,coalesce(result,false) FROM d6_probe.events
        WHERE starts_with(label,'cold_');
    });
    is_deeply([sort split /\n/, $seen], [sort @expected],
        'only deferred requests at COMMIT and COMMIT AND CHAIN are rejected in the original XID');

    # Queue SQL rows without touching GQL. The first trigger tries to
    # create a graph, the second to read. LOAD installs the hooks without
    # running a procedure. Each case starts on a separate connection.
    $node->safe_psql('postgres', $setup . q{
        CREATE PROCEDURE queue_and_commit(k text) LANGUAGE plpgsql AS $$
        BEGIN
            INSERT INTO event_queue(label,program) VALUES
                (k,'CREATE GRAPH '||k||' ANY'),(k||'_loop',DEFAULT);
            COMMIT;
        END $$;
    });
    for my $load (qw(cold loaded))
    {
        my $init = $setup . ($load eq 'loaded' ? "LOAD 'pg_gql';" : '');
        for my $kind (qw(implicit sync explicit prepare do call flush do_flush))
        {
            my $k = "d6_${load}_$kind";
            my $insert = "INSERT INTO event_queue(label,program) VALUES " .
                "('$k','CREATE GRAPH $k ANY'),('${k}_loop',DEFAULT)";
            my $flush = $kind =~ /flush$/ ? 'SET CONSTRAINTS ALL IMMEDIATE;' : '';
            my $cmd = $kind eq 'implicit' ? "$insert;"
                : $kind eq 'sync' ? "$insert\n\\bind\n\\g\n"
                : $kind eq 'prepare' ? "BEGIN; $insert; PREPARE TRANSACTION '$k'; COMMIT PREPARED '$k';"
                : $kind eq 'call' ? "CALL queue_and_commit('$k');"
                : $kind =~ /^do/ ? "DO \$\$ BEGIN $insert; $flush COMMIT; END \$\$;"
                : "BEGIN; $insert; $flush COMMIT;";
            my $observed = $node->safe_psql('postgres', $init . $cmd . qq{
                SELECT state,same_xid,result IS TRUE FROM events
                    WHERE label IN ('$k','${k}_loop') ORDER BY length(label);
                SELECT to_regnamespace('$k') IS NOT NULL,v
                    FROM gql.request('RETURN TRUE AS v') t(v boolean);
            });
            is($observed, $flush ? "00000|t|t\n00000|t|t\nt|t" : "25000|t|f\n25000|t|f\nf|t",
                "$k first and second requests, graph visibility and next transaction");
        }
    }
};

# No SQL command runs outside the cursor before the first commit.
subtest 'first request inside an INSERT RETURNING cursor' => sub {
    my $setup = q{
        SET search_path = d6_probe, pg_catalog;
        SET plpgsql.check_asserts = on;
    };
    my $queue = q{
        item text;
        BEGIN
            FOR item IN
                INSERT INTO event_queue(label)
                SELECT k FROM gql.request('RETURN TRUE AS v') AS t(v boolean)
                CROSS JOIN (VALUES (origin),(origin||'_loop')) labels(k)
                WHERE v RETURNING label
            LOOP
                ASSERT item IS NOT NULL;
            END LOOP;
            ASSERT FOUND;
    };
    my $finish = q{COMMIT; END $$;};
    my $fresh = q{SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);};
    # Install each procedure in a separate backend from its first invocation.
    $node->safe_psql('postgres', $setup .
        q{CREATE PROCEDURE via_insert(origin text) LANGUAGE plpgsql AS $$ DECLARE } .
        $queue . $finish .
        q{CREATE PROCEDURE via_output(origin text, OUT reply text) LANGUAGE plpgsql AS $$ DECLARE } .
        $queue . q{COMMIT; reply := 'delivered'; END $$;});
    for my $kind (qw(call do out now))
    {
        my $cmd = $kind eq 'call' ? q{CALL via_insert('via_call');}
            : $kind eq 'out' ? q{CALL via_output('via_out', NULL);}
            : "DO \$\$ DECLARE origin constant text := 'via_$kind';" . $queue .
              ($kind eq 'now' ? 'SET CONSTRAINTS ALL IMMEDIATE;' : '') . $finish;
        is($node->safe_psql('postgres', $setup . $cmd . $fresh),
            $kind eq 'out' ? "delivered\nt" : 't', "$kind next request");
        my $seen = $node->safe_psql('postgres', qq{
            SELECT label,state,same_xid,coalesce(result,false) FROM d6_probe.events
            WHERE label IN ('via_$kind','via_${kind}_loop') ORDER BY length(label);
        });
        my $state = $kind eq 'now' ? '00000|t|t' : '25000|t|f';
        is($seen, "via_$kind|$state\nvia_${kind}_loop|$state", "$kind in original transaction");
    }
};

# The first request can load pg_gql inside the value expression. The
# inner write is complete before even the BEFORE trigger on the outer row.
my $phase_setup = q{
    SET search_path = d6_probe, pg_catalog;
    SET plpgsql.check_asserts = on;
};
$node->safe_psql('postgres', $phase_setup . q{
    -- Force a request during constant folding, before the last portal exists.
    CREATE FUNCTION folded_request() RETURNS boolean LANGUAGE plpgsql IMMUTABLE AS $$
    DECLARE got boolean;
    BEGIN
        SELECT v INTO STRICT got FROM gql.request('RETURN TRUE AS v') t(v boolean);
        RETURN got;
    END $$;
    CREATE TABLE markers(k text PRIMARY KEY);
    CREATE TABLE swallowed(i integer);
    CREATE RULE swallow AS ON INSERT TO swallowed DO INSTEAD NOTHING;
    CREATE FUNCTION value_of(k text) RETURNS text LANGUAGE plpgsql AS $$
    DECLARE ok boolean;
    BEGIN
        SELECT v INTO STRICT ok FROM gql.request('RETURN TRUE AS v') t(v boolean);
        ASSERT ok;
        INSERT INTO markers VALUES (k);
        RETURN k;
    END $$;
    CREATE TABLE writes(k text, label text DEFAULT value_of(current_setting('test.label')),
                        xid xid8 DEFAULT pg_current_xact_id());
    CREATE TABLE history(label text, stage text, state text, ok boolean, same_xid boolean);
    CREATE FUNCTION observe_write() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE
        got boolean;
        state text := '00000';
    BEGIN
        BEGIN
            IF right(NEW.label,5) = '_loop' THEN
                FOR got IN SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean) LOOP
                    EXIT;
                END LOOP;
            ELSE
                SELECT v INTO STRICT got FROM gql.request('RETURN TRUE AS v') t(v boolean);
            END IF;
        EXCEPTION WHEN SQLSTATE '25000' THEN
            IF SQLERRM <> 'cannot start a GQL request during transaction termination' THEN
                RAISE;
            END IF;
            state := SQLSTATE;
        END;
        INSERT INTO history VALUES (NEW.label,TG_NAME,state,coalesce(got,false),
                                    pg_current_xact_id()=NEW.xid);
        RETURN NEW;
    END $$;
    CREATE TRIGGER bef BEFORE INSERT ON writes FOR EACH ROW EXECUTE FUNCTION observe_write();
    CREATE TRIGGER aft AFTER INSERT ON writes FOR EACH ROW EXECUTE FUNCTION observe_write();
    CREATE CONSTRAINT TRIGGER final AFTER INSERT ON writes DEFERRABLE INITIALLY DEFERRED
        FOR EACH ROW EXECUTE FUNCTION observe_write();
});
my $next_request = q{SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean);};

# §4.6.2 D6. The host may finish evaluating a SELECT to keep a cursor
# alive across a transaction boundary. Read the first row before the
# boundary, either without touching GQL or with a successful procedure.
subtest 'requests while holding a cursor across transaction end' => sub {
    $node->safe_psql('postgres', $phase_setup . q{
        CREATE FUNCTION hold_probe(via_cursor boolean) RETURNS text LANGUAGE plpgsql VOLATILE AS $$
        DECLARE
            c refcursor;
            got boolean;
        BEGIN
            IF via_cursor THEN
                OPEN c FOR SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean);
                FETCH c INTO got;
                CLOSE c;
            ELSE
                SELECT v INTO STRICT got FROM gql.request('RETURN TRUE AS v') t(v boolean);
            END IF;
            ASSERT got;
            RETURN '00000';
        EXCEPTION WHEN SQLSTATE '25000' THEN
            IF SQLERRM <> 'cannot start a GQL request during transaction termination' THEN
                RAISE;
            END IF;
            RETURN SQLSTATE;
        END $$;
    });
    for my $start (qw(cold prior))
    {
        for my $path (qw(direct fetch))
        {
            my $call = $path eq 'direct' ? 'hold_probe(false)' : 'hold_probe(true)';
            my $expr = $start eq 'cold' ? "CASE WHEN i=1 THEN 'skip' ELSE $call END" : $call;
            my $first = $start eq 'cold' ? 'skip' : '00000';
            my $query = "SELECT i,$expr AS state FROM generate_series(1,3) i";
            for my $kind (qw(hold early))
            {
                my $finish = $kind eq 'hold' ? 'COMMIT; FETCH ALL FROM h;' : 'FETCH ALL FROM h; COMMIT;';
                my $rest = $kind eq 'hold' ? '25000' : '00000';
                my $cmd = "BEGIN; DECLARE h NO SCROLL CURSOR WITH HOLD FOR $query; " .
                    "FETCH 1 FROM h; $finish CLOSE h;";
                is($node->safe_psql('postgres', $phase_setup . $cmd . $next_request),
                    "1|$first\n2|$rest\n3|$rest\nt", "$start $path $kind and next request");
            }
            for my $kind (qw(commit rollback ordinary))
            {
                my $action = $kind eq 'ordinary' ? 'NULL' : $kind;
                my $rest = $kind eq 'ordinary' ? '00000' : '25000';
                my $cmd = qq{
                    DO \$\$
                    DECLARE item record; states text[] := '{}';
                    BEGIN
                        FOR item IN $query LOOP
                            states := array_append(states, item.state);
                            IF item.i=1 THEN $action; END IF;
                        END LOOP;
                        ASSERT states = ARRAY['$first','$rest','$rest'], states::text;
                    END \$\$;
                };
                is($node->safe_psql('postgres', $phase_setup . $cmd . $next_request),
                    't', "$start $path FOR $kind and next request");
            }
        }
    }
};

my $check_write = sub {
    my ($label, $deferred) = @_;
    my $events = $node->safe_psql('postgres', qq{
        SELECT stage,state,ok,same_xid FROM d6_probe.history
        WHERE label='$label' ORDER BY stage COLLATE "C";
    });
    my $last = $deferred ? '25000|f|t' : '00000|t|t';
    is($events, "aft|00000|t|t\nbef|00000|t|t\nfinal|$last", "$label trigger phases");
};

subtest 'simple query implicit commit after nested writes' => sub {
    for my $kind (qw(insert returning copy flush))
    {
        for my $suffix ('', '_loop')
        {
            my $label = $kind . $suffix;
            my $cmd = $kind eq 'copy' ? "COPY writes(k) FROM STDIN;\nx\n\\.\n"
                : $kind eq 'returning' ? "INSERT INTO writes(k) VALUES ('x') RETURNING k;"
                : $kind eq 'flush' ? q{BEGIN; INSERT INTO writes(k) VALUES ('x');
                                       SET CONSTRAINTS ALL IMMEDIATE; COMMIT;}
                : "INSERT INTO writes(k) VALUES ('x');";
            my $seen = $node->safe_psql('postgres', $phase_setup .
                "SET test.label = '$label';\n" . $cmd . "\n" . $next_request);
            is($seen, $kind eq 'returning' ? "x\nt" : 't', "$label next request");
            $check_write->($label, $kind ne 'flush');
        }
    }
};

# psql's \; sends the statements in one simple-query message. The last
# statement need not execute GQL or even be a plannable query.
subtest 'implicit commit at the end of a simple query batch' => sub {
    for my $kind (qw(write select utility fold explicit split empty immediate))
    {
        for my $suffix ('', '_loop')
        {
            my $label = 'batch_' . $kind . $suffix;
            my $insert = "INSERT INTO writes(k) VALUES ('x')";
            my $cmd = $kind eq 'write' ? "SELECT 1 \\; $insert;"
                : $kind eq 'select' ? "$insert \\; SELECT 1;"
                : $kind eq 'utility' ? "$insert \\; SET LOCAL test.extra = 'done';"
                : $kind eq 'fold' ? "$insert \\; SELECT folded_request();"
                : $kind eq 'empty' ? "$insert \\; INSERT INTO swallowed VALUES (1);"
                : $kind eq 'immediate' ? "$insert \\; INSERT INTO swallowed VALUES (1) \\; SET CONSTRAINTS ALL IMMEDIATE;"
                : $kind eq 'explicit' ? "BEGIN \\; $insert \\; SET CONSTRAINTS ALL IMMEDIATE \\; COMMIT;"
                : "BEGIN \\; $insert \\; SELECT 1;\nSET CONSTRAINTS ALL IMMEDIATE; COMMIT;";
            my $seen = $node->safe_psql('postgres', $phase_setup .
                "SET test.label = '$label';\n" . $cmd . "\n" . $next_request);
            my $expected = $kind eq 'fold' ? "t\nt"
                : $kind =~ /^(utility|explicit|empty|immediate)$/ ? 't' : "1\nt";
            is($seen, $expected, "$label next request");
            $check_write->($label, $kind !~ /^(explicit|split|immediate)$/);
        }
    }
};

subtest 'cursor writes after internal commit without an outer snapshot' => sub {
    my $body = q{
        DECLARE item record;
        BEGIN
            FOR item IN INSERT INTO event_queue(label)
                SELECT origin||'_start' FROM gql.request('RETURN TRUE AS v') t(v boolean)
                WHERE v RETURNING label
            LOOP NULL; END LOOP;
            ASSERT FOUND;
            COMMIT;
            FOR item IN INSERT INTO event_queue(label)
                SELECT k FROM gql.request('RETURN TRUE AS v') t(v boolean)
                CROSS JOIN (VALUES (origin||'_again'),(origin||'_again_loop')) labels(k)
                WHERE v RETURNING label
            LOOP NULL; END LOOP;
            ASSERT FOUND;
            COMMIT AND CHAIN;
            FOR item IN INSERT INTO writes(label)
                SELECT k FROM gql.request('RETURN TRUE AS v') t(v boolean)
                CROSS JOIN (VALUES (origin),(origin||'_loop')) labels(k)
                WHERE v RETURNING label
            LOOP NULL; END LOOP;
            ASSERT FOUND;
            FOR item IN INSERT INTO writes(label) VALUES (origin||'_second_loop') RETURNING label
            LOOP NULL; END LOOP;
            ASSERT FOUND;
            COMMIT AND CHAIN;
            FOR item IN INSERT INTO writes(label)
                SELECT origin||'_now_loop' FROM gql.request('RETURN TRUE AS v') t(v boolean)
                WHERE v RETURNING label
            LOOP NULL; END LOOP;
            ASSERT FOUND;
            SET CONSTRAINTS ALL IMMEDIATE;
        END
    };
    $node->safe_psql('postgres', $phase_setup .
        q{CREATE PROCEDURE cursor_writes(origin text) LANGUAGE plpgsql AS $$} . $body . q{$$;});
    for my $kind (qw(do call))
    {
        my $cmd = $kind eq 'call' ? q{CALL cursor_writes('call');}
            : q{DO $$ DECLARE origin constant text := 'do'; BEGIN } . $body . q{; END $$;};
        is($node->safe_psql('postgres', $phase_setup . $cmd . $next_request), 't', "$kind next request");
        my $seen = $node->safe_psql('postgres', qq{
            SELECT label,state,same_xid,coalesce(result,false) FROM d6_probe.events
            WHERE label IN ('${kind}_start','${kind}_again','${kind}_again_loop')
            ORDER BY label COLLATE "C";
        });
        is_deeply([split /\n/, $seen],
            [map { "${kind}_$_|25000|t|f" } qw(again again_loop start)],
            "$kind initial and chained commit");
        $check_write->($kind . $_, 1) for ('', '_loop', '_second_loop');
        $check_write->($kind . '_now_loop', 0);
    }

    # The first request loads pg_gql after a transaction boundary. The
    # cursor write and its immediate triggers still run without an outer
    # snapshot. Only the final commit closes the new procedure sequence.
    for my $action (qw(commit rollback))
    {
        for my $finish (qw(chain flush))
        {
            my $end = $finish eq 'chain' ? 'COMMIT AND CHAIN;' : 'SET CONSTRAINTS ALL IMMEDIATE;';
            my $name = join('_', 'late', $action, $finish);
            my $out = $name . '_out';
            my $late = qq{
                DECLARE item record;
                BEGIN
                    $action;
                    FOR item IN INSERT INTO writes(label)
                        SELECT k FROM gql.request('RETURN TRUE AS v') t(v boolean)
                        CROSS JOIN (VALUES (origin||'_loop'),(origin)) labels(k)
                        WHERE v RETURNING label
                    LOOP NULL; END LOOP;
                    ASSERT FOUND;
                    $end
                END
            };
            $node->safe_psql('postgres', $phase_setup .
                "CREATE PROCEDURE $name(origin text) LANGUAGE plpgsql AS \$\$$late\$\$;" .
                "CREATE PROCEDURE $out(origin text, OUT reply int) LANGUAGE plpgsql AS \$\$" .
                "BEGIN $late; reply := 1; END \$\$;");
            for my $kind (qw(do call out))
            {
                my $label = join('_', $name, $kind);
                my $cmd = $kind eq 'call' ? "CALL $name('$label');"
                    : $kind eq 'out' ? "CALL $out('$label', NULL);"
                    : "DO \$\$ DECLARE origin constant text := '$label'; BEGIN $late; END \$\$;";
                is($node->safe_psql('postgres', $phase_setup . $cmd . $next_request),
                    $kind eq 'out' ? "1\nt" : 't', "$label next request");
                $check_write->($label . $_, $finish eq 'chain') for ('', '_loop');
            }
        }
    }
};

# §4.6.2 D5. Distinguish procedure execution from determination,
# host-side failure, and successful requests with warnings.
my ($vote_rc, $vote_out, $vote_err) = $node->psql('postgres', q{
SET client_min_messages = warning;
SET plpgsql.check_asserts = on;
CREATE SCHEMA d5_probe;
SET search_path = d5_probe, pg_catalog;
CREATE TABLE rows_seen (id int);

-- Determination, a host error with the same SQLSTATE, warnings, a
-- mismatched SQL result and an unreachable error cannot veto prepare.
BEGIN;
INSERT INTO rows_seen VALUES (1);
SELECT gql.request('CREATE GRAPH determined ANY');
DO $control$
BEGIN
    BEGIN
        PERFORM FROM gql.request('RETURN no_such_var AS v') AS t(v numeric);
        RAISE EXCEPTION 'missing binding accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM gql.request('CREATE GRAPH determined ANY');
        RAISE EXCEPTION 'duplicate catalog name accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM 1/0;
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('RETURN 1/0 AS v') AS t(v boolean);
        RAISE EXCEPTION 'mismatched SQL result accepted';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT n=0 FROM gql.request('RETURN COUNT(NULL) AS n') t(n bigint));
    ASSERT (SELECT v=1 FROM gql.request('RETURN CASE WHEN TRUE THEN 1 ELSE 1/0 END AS v') t(v numeric));
END $control$;
SELECT pg_current_xact_id() AS original_xid \gset
PREPARE TRANSACTION 'd5_allowed';
SELECT v, pg_current_xact_id_if_assigned() IS NULL,
       EXISTS (SELECT FROM pg_prepared_xacts
               WHERE gid='d5_allowed' AND transaction::text=:'original_xid')
FROM gql.request('RETURN TRUE AS v') t(v boolean);
COMMIT PREPARED 'd5_allowed';
SELECT to_regnamespace('determined') IS NOT NULL, count(*) FROM rows_seen;

-- The first write survives a subcommit. Recover in a separate handler
-- and verify that the whole implicit transaction is still cancelled.
\set ON_ERROR_STOP off
DO $implicit$
BEGIN
    INSERT INTO rows_seen VALUES (2);
    BEGIN
        PERFORM gql.request('CREATE GRAPH d5_implicit ANY');
    EXCEPTION WHEN OTHERS THEN RAISE;
    END;
    BEGIN
        PERFORM FROM gql.request('RETURN 1/0 AS v') t(v numeric);
        RAISE EXCEPTION 'zero divisor accepted';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END $implicit$;
\echo :SQLSTATE
\set ON_ERROR_STOP on
SELECT to_regnamespace('d5_implicit') IS NULL, count(*) FROM rows_seen;

-- Protect data changes on either side of the failed request, and
-- distinguish a named graph type from the open graph case above.
CREATE FUNCTION caught_failure() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    PERFORM FROM gql.request('RETURN 1/0 AS v') t(v numeric);
    RAISE EXCEPTION 'zero divisor accepted';
EXCEPTION WHEN division_by_zero THEN NULL;
END $$;
\set ON_ERROR_STOP off
DO $$ BEGIN
    PERFORM gql.request('USE determined INSERT (:Prior)');
    PERFORM caught_failure();
END $$;
\echo :SQLSTATE
DO $$ BEGIN
    PERFORM caught_failure();
    BEGIN
        PERFORM gql.request('USE determined INSERT (:Later)');
        RAISE EXCEPTION 'procedure succeeded after rollback was requested';
    EXCEPTION WHEN SQLSTATE '25P02' THEN
        ASSERT SQLERRM='cannot start a GQL procedure after a failed GQL procedure', SQLERRM;
    END;
END $$;
\echo :SQLSTATE
DO $$ BEGIN
    PERFORM gql.request('CREATE GRAPH TYPE d5_probe.d5_shape { (:Tag) }');
    PERFORM caught_failure();
END $$;
\echo :SQLSTATE
\set ON_ERROR_STOP on
SELECT NOT EXISTS (SELECT FROM determined.nodes),
       NOT EXISTS (SELECT FROM pg_type WHERE typname='d5_shape');

-- No earlier modifying request is needed for an explicit transaction.
BEGIN;
INSERT INTO rows_seen VALUES (3);
SAVEPOINT outer_sp;
\set ON_ERROR_STOP off
SELECT v FROM gql.request('RETURN 1/0 AS v') t(v numeric);
\echo :SQLSTATE
\set ON_ERROR_STOP on
ROLLBACK TO outer_sp;
\set ON_ERROR_STOP off
COMMIT AND CHAIN;
\echo :SQLSTATE
\set ON_ERROR_STOP on
SELECT count(*) FROM rows_seen;
BEGIN;
SELECT gql.request('DROP GRAPH determined');
INSERT INTO rows_seen VALUES (4);
COMMIT;
SELECT to_regnamespace('determined') IS NULL, array_agg(id ORDER BY id) FROM rows_seen;
});
my @votes = grep { length } split /\n/, $vote_out;
is_deeply([$vote_rc, @votes], [0, 't|t|t', 't|1', '40000', 't|1', (40000) x 3,
     't|t', '22012', '40000', 1, 't|{1,4}'],
    'failed procedures veto publication while determination and host errors allow prepare')
    or diag($vote_err);

# §§4.6.2 D5 and 4.6.4 D1. The enclosing transaction can have SQL
# effects even when no modifying GQL request survives the handler.
subtest 'implicit and SPI termination after a caught procedure failure' => sub {
    my ($rc, $out, $err) = $node->psql('postgres', q{
SET search_path = d5_probe, pg_catalog;
CREATE TABLE host_only (id int PRIMARY KEY);
\set ON_ERROR_STOP off
DO $$ BEGIN
    PERFORM caught_failure();
END $$;
\echo read_only :SQLSTATE
DO $$ BEGIN
    INSERT INTO host_only VALUES (1);
    PERFORM caught_failure();
    INSERT INTO host_only VALUES (2);
END $$;
\echo implicit :SQLSTATE
DO $$ BEGIN
    INSERT INTO host_only VALUES (3);
    COMMIT;
    INSERT INTO host_only VALUES (4);
    PERFORM caught_failure();
    INSERT INTO host_only VALUES (5);
    COMMIT;
END $$;
\echo spi :SQLSTATE
DO $$ BEGIN
    INSERT INTO host_only VALUES (6);
    BEGIN
        PERFORM gql.request('CREATE GRAPH d5_discarded ANY');
        RAISE EXCEPTION SQLSTATE 'PZ001';
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN NULL;
    END;
    PERFORM caught_failure();
END $$;
\echo discarded :SQLSTATE
\set ON_ERROR_STOP on
SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean);
DO $$ BEGIN
    BEGIN
        PERFORM 1/0;
        RAISE EXCEPTION 'host division accepted';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    INSERT INTO host_only VALUES (7);
    COMMIT;
    BEGIN
        PERFORM FROM gql.request('RETURN no_such_var AS v') AS t(v numeric);
        RAISE EXCEPTION 'missing binding accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    INSERT INTO host_only VALUES (8);
END $$;
});
    is($rc, 0, 'next request and controls succeed on the same connection') or diag($err);
    is_deeply([split /\n/, $out],
        ['read_only 40000', 'implicit 40000', 'spi 40000', 'discarded 40000', 't'],
        'both termination paths reject recovered execution errors without surviving graph writes')
        or diag($err);
    is($node->safe_psql('postgres', q{
        SELECT array_agg(id ORDER BY id), to_regnamespace('d5_discarded') IS NULL
        FROM d5_probe.host_only;
    }), '{3,7,8}|t', 'another backend sees only the earlier commit and the two controls');

    # §20.3 GR2. Each reached parameter error must independently veto
    # publication. A skipped branch or an SQL carrier error must not.
    my ($page_rc, $page_out, $page_err) = $node->psql('postgres', q{
CREATE FUNCTION pg_temp.page_probe(i int, q text, p gql.property_scalar, expected text)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    actual text := '00000';
BEGIN
    INSERT INTO d5_probe.host_only VALUES (i);
    BEGIN
        PERFORM FROM gql.request(q, ARRAY[ROW('p', p)::gql.parameter]) AS t(v boolean);
    EXCEPTION WHEN OTHERS THEN
        actual := SQLSTATE;
    END;
    IF actual <> expected THEN
        RAISE EXCEPTION 'page probe % got %, expected %', i, actual, expected;
    END IF;
END $$;
\set ON_ERROR_STOP off
SELECT pg_temp.page_probe(9, 'RETURN TRUE AS v LIMIT $p', gql.pack_property_scalar(-1), '22G02');
\echo negative :SQLSTATE
SELECT pg_temp.page_probe(10, 'RETURN TRUE AS v OFFSET $p', NULL, '22004');
\echo null_count :SQLSTATE
SELECT pg_temp.page_probe(11, 'RETURN TRUE AS x NEXT RETURN x AS v LIMIT $p',
                          gql.pack_property_scalar(1.5::numeric), '22G03');
\echo fraction :SQLSTATE
SELECT pg_temp.page_probe(12, 'RETURN EXISTS { RETURN TRUE AS x NEXT RETURN x AS y LIMIT $p NEXT RETURN y AS r } AS v',
                          gql.pack_property_scalar(-1), '22G02');
\echo nested :SQLSTATE
\set ON_ERROR_STOP on
SELECT pg_temp.page_probe(13, 'RETURN CASE WHEN TRUE THEN TRUE ELSE EXISTS {
    RETURN TRUE AS x NEXT RETURN x AS y LIMIT $p NEXT RETURN y AS r } END AS v',
    gql.pack_property_scalar(-1), '00000');
SELECT pg_temp.page_probe(14, 'RETURN 1 AS v', NULL, '42804');
});
    my @outcomes = grep { length } split /\n/, $page_out;
    is_deeply([$page_rc, @outcomes], [0, 'negative 40000', 'null_count 40000',
        'fraction 40000', 'nested 40000'], 'reached page failures veto the implicit commit')
        or diag($page_err);
    is($node->safe_psql('postgres', 'SELECT array_agg(id ORDER BY id) FROM d5_probe.host_only WHERE id >= 9'),
        '{13,14}', 'only skipped page and SQL type mismatch controls publish');
};

$node->stop;
done_testing();
