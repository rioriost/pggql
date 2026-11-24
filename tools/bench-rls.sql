-- SPDX-License-Identifier: MIT

\set fixture_properties '{"tenant":"expand_reader"}'
\ir bench-expand-fixture.sql

SET pg_gql.enable_chunk_expand = off;
SET row_security = on;
SELECT gql.create_node('expand_bench', '{"tenant":"other_tenant"}') AS hidden_node \gset
SELECT gql.create_edge('expand_bench', :'hidden_node', :'hidden_node', 'STEP',
                       '{"tenant":"other_tenant"}') AS hidden_edge \gset

CREATE ROLE expand_reader NOLOGIN;
GRANT USAGE ON SCHEMA gql, expand_bench TO expand_reader;
GRANT SELECT ON expand_bench._graph, expand_bench.nodes, expand_bench.edges TO expand_reader;
CREATE POLICY tenant_nodes ON expand_bench.nodes FOR SELECT TO expand_reader
    USING (properties->>'tenant' = current_user);
CREATE POLICY tenant_edges ON expand_bench.edges FOR SELECT TO expand_reader
    USING (properties->>'tenant' = current_user);

VACUUM (ANALYZE) expand_bench.nodes, expand_bench.edges;

CREATE TEMP TABLE rls_samples (
    workload text NOT NULL,
    rls boolean NOT NULL,
    elapsed_ms numeric NOT NULL CHECK (elapsed_ms >= 0)
);

CREATE FUNCTION pg_temp.measure_rls(hidden_node gql.graphid, hidden_edge gql.graphid)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
    workload_row record;
    trials integer := (SELECT samples FROM expand_config);
    protected boolean;
    rls_enabled boolean := false;
    matches jsonb;
    unprotected_matches jsonb;
    observed bigint;
    started_at timestamptz;
    duration_ms numeric;
BEGIN
    FOR workload_row IN SELECT * FROM expand_workloads ORDER BY workload LOOP
        FOR trial IN 0..trials LOOP
            FOREACH protected IN ARRAY ARRAY[trial % 2 = 1, trial % 2 = 0] LOOP
                -- Change only the disposable fixture, outside the timed interval.
                IF protected <> rls_enabled THEN
                    IF protected THEN
                        ALTER TABLE expand_bench.nodes ENABLE ROW LEVEL SECURITY;
                        ALTER TABLE expand_bench.edges ENABLE ROW LEVEL SECURITY;
                    ELSE
                        ALTER TABLE expand_bench.nodes DISABLE ROW LEVEL SECURITY;
                        ALTER TABLE expand_bench.edges DISABLE ROW LEVEL SECURITY;
                    END IF;
                    rls_enabled := protected;
                END IF;

                SET LOCAL ROLE expand_reader;
                IF current_user <> 'expand_reader' OR
                   row_security_active('expand_bench.nodes') <> protected OR
                   row_security_active('expand_bench.edges') <> protected THEN
                    RAISE EXCEPTION 'unexpected role or RLS state (expected RLS = %)', protected;
                END IF;

                IF trial = 0 THEN
                    IF EXISTS (SELECT FROM expand_bench.nodes WHERE id = hidden_node) = protected OR
                       EXISTS (SELECT FROM expand_bench.edges WHERE id = hidden_edge) = protected THEN
                        RAISE EXCEPTION 'unexpected canary visibility (RLS = %)', protected;
                    END IF;
                    SELECT count(*), jsonb_agg(to_jsonb(t) ORDER BY end_id, edge_ids)
                    INTO observed, matches
                    FROM gql.query('expand_bench', workload_row.statement, workload_row.parameters,
                                   greatest(1, workload_row.rows), workload_row.max_states)
                        AS t(end_id gql.graphid, edge_ids gql.graphid[]);
                ELSE
                    started_at := clock_timestamp();
                    SELECT count(*) INTO observed
                    FROM gql.query('expand_bench', workload_row.statement, workload_row.parameters,
                                   greatest(1, workload_row.rows), workload_row.max_states)
                        AS t(end_id gql.graphid, edge_ids gql.graphid[]);
                    duration_ms := extract(epoch FROM clock_timestamp() - started_at) * 1000;
                END IF;
                RESET ROLE;

                IF observed <> workload_row.rows THEN
                    RAISE EXCEPTION 'incorrect result for % (RLS = %, expected % rows, got %)',
                        workload_row.workload, protected, workload_row.rows, observed;
                END IF;
                IF trial = 0 THEN
                    IF NOT protected THEN
                        unprotected_matches := matches;
                    ELSIF matches IS DISTINCT FROM unprotected_matches THEN
                        RAISE EXCEPTION 'RLS changed the result for %', workload_row.workload;
                    END IF;
                ELSE
                    INSERT INTO rls_samples VALUES (workload_row.workload, protected, duration_ms);
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;

    IF NOT rls_enabled THEN
        ALTER TABLE expand_bench.nodes ENABLE ROW LEVEL SECURITY;
        ALTER TABLE expand_bench.edges ENABLE ROW LEVEL SECURITY;
    END IF;
END;
$$;
SELECT pg_temp.measure_rls(:'hidden_node', :'hidden_edge') AS finished \gset

SELECT version() AS postgres_version, gql.version() AS extension_version, :loaded_nodes AS nodes, fanout, samples,
       :loaded_edges AS edges, current_setting('shared_buffers') AS shared_buffers,
       current_setting('work_mem') AS work_mem, current_setting('jit') AS jit,
       current_setting('max_parallel_workers_per_gather') AS parallel_workers,
       current_setting('fsync') AS fsync, current_setting('pg_gql.enable_chunk_expand') AS chunk_expand
FROM expand_config;
SELECT workload, CASE WHEN s.rls THEN 'on' ELSE 'off' END AS rls,
       w.rows AS result_rows, w.max_states AS expected_states, count(*) AS samples,
       round(min(elapsed_ms), 3) AS min_ms,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 3) AS median_ms,
       round(max(elapsed_ms), 3) AS max_ms
FROM rls_samples AS s JOIN expand_workloads AS w USING (workload)
GROUP BY workload, s.rls, w.rows, w.max_states
ORDER BY workload, s.rls;
