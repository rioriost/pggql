-- SPDX-License-Identifier: MIT

\set fixture_properties '{}'
\ir bench-expand-fixture.sql

CREATE TEMP TABLE expand_layouts (
    layout text PRIMARY KEY,
    base_chunks bigint NOT NULL,
    delta_rows bigint NOT NULL
);
CREATE TEMP TABLE expand_samples (
    layout text NOT NULL,
    workload text NOT NULL,
    strategy text NOT NULL,
    elapsed_ms numeric NOT NULL CHECK (elapsed_ms >= 0)
);

CREATE FUNCTION pg_temp.measure_expand(layout_name text)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
    workload_row record;
    trials integer := (SELECT samples FROM expand_config);
    edges bigint := (SELECT nodes - 2 + fanout FROM expand_config);
    chunks bigint := (SELECT count(*) FROM expand_bench._adj_base);
    deltas bigint := (SELECT count(*) FROM expand_bench._adj_delta);
    use_chunks boolean;
    matches jsonb;
    indexed_matches jsonb;
    observed bigint;
    started_at timestamptz;
    duration_ms numeric;
BEGIN
    IF NOT gql._use_adjacency('expand_bench') THEN
        RAISE EXCEPTION 'fixture is not eligible for chunk expansion';
    END IF;
    IF (layout_name = 'delta' AND (chunks <> 0 OR deltas <> 2 * edges)) OR
       (layout_name = 'compacted' AND (chunks = 0 OR deltas <> 0)) THEN
        RAISE EXCEPTION 'unexpected % layout: % chunks, % deltas', layout_name, chunks, deltas;
    END IF;
    INSERT INTO expand_layouts VALUES (layout_name, chunks, deltas);

    FOR workload_row IN SELECT * FROM expand_workloads ORDER BY workload LOOP
        FOREACH use_chunks IN ARRAY ARRAY[false, true] LOOP
            PERFORM set_config('pg_gql.enable_chunk_expand', use_chunks::text, true);
            SELECT count(*), jsonb_agg(to_jsonb(t) ORDER BY end_id, edge_ids)
            INTO observed, matches
            FROM gql.query('expand_bench', workload_row.statement, workload_row.parameters,
                           greatest(1, workload_row.rows), workload_row.max_states)
                AS t(end_id gql.graphid, edge_ids gql.graphid[]);
            IF observed <> workload_row.rows OR
               (use_chunks AND matches IS DISTINCT FROM indexed_matches) THEN
                RAISE EXCEPTION 'incorrect result for % / % (chunk = %, expected % rows, got %)',
                    layout_name, workload_row.workload, use_chunks, workload_row.rows, observed;
            END IF;
            IF NOT use_chunks THEN
                indexed_matches := matches;
            END IF;
        END LOOP;

        FOR trial IN 1..trials LOOP
            FOR strategy_order IN 0..1 LOOP
                use_chunks := trial % 2 = strategy_order;
                PERFORM set_config('pg_gql.enable_chunk_expand', use_chunks::text, true);
                started_at := clock_timestamp();
                SELECT count(*) INTO observed
                FROM gql.query('expand_bench', workload_row.statement, workload_row.parameters,
                               greatest(1, workload_row.rows), workload_row.max_states)
                    AS t(end_id gql.graphid, edge_ids gql.graphid[]);
                duration_ms := extract(epoch FROM clock_timestamp() - started_at) * 1000;
                IF observed <> workload_row.rows THEN
                    RAISE EXCEPTION 'result count changed while timing % / % (chunk = %)',
                        layout_name, workload_row.workload, use_chunks;
                END IF;
                INSERT INTO expand_samples
                VALUES (layout_name, workload_row.workload,
                        CASE WHEN use_chunks THEN 'chunk' ELSE 'indexed' END, duration_ms);
            END LOOP;
        END LOOP;
    END LOOP;
END;
$$;

VACUUM (ANALYZE) expand_bench.nodes, expand_bench.edges, expand_bench._adj_base, expand_bench._adj_delta;
SELECT pg_temp.measure_expand('delta') AS finished_delta \gset

DO $$
BEGIN
    WHILE gql.compact('expand_bench', 2048) <> 0 LOOP
    END LOOP;
END;
$$;
VACUUM (ANALYZE) expand_bench._adj_base, expand_bench._adj_delta;
SELECT pg_temp.measure_expand('compacted') AS finished_compacted \gset

SELECT version() AS postgres_version, gql.version() AS extension_version, :loaded_nodes AS nodes, fanout, samples,
       :loaded_edges AS edges, current_setting('shared_buffers') AS shared_buffers,
       current_setting('work_mem') AS work_mem, current_setting('jit') AS jit,
       current_setting('max_parallel_workers_per_gather') AS parallel_workers,
       current_setting('fsync') AS fsync
FROM expand_config;
SELECT layout, base_chunks, delta_rows FROM expand_layouts ORDER BY layout;
SELECT layout, workload, strategy, w.rows AS result_rows, w.max_states AS expected_states, count(*) AS samples,
       round(min(elapsed_ms), 3) AS min_ms,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 3) AS median_ms,
       round(max(elapsed_ms), 3) AS max_ms
FROM expand_samples AS s JOIN expand_workloads AS w USING (workload)
GROUP BY layout, workload, strategy, w.rows, w.max_states
ORDER BY layout, workload, strategy;
