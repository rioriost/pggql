# SPDX-License-Identifier: MIT

use strict;
use warnings;

use File::Copy qw(copy);
use FindBin;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('upgrade');
my $target = '1.0.2-alpha1';
$node->init;

# Compare each upgraded catalog with a fresh install from the system path.
$node->start;
$node->safe_psql('postgres', 'CREATE EXTENSION pg_gql');
my $signatures = q{
    SELECT p.oid::regprocedure, p.prorettype::regtype, p.prosrc
    FROM pg_proc p JOIN pg_depend d ON d.classid = 'pg_proc'::regclass AND d.objid = p.oid
    JOIN pg_extension e ON e.oid = d.refobjid AND d.refclassid = 'pg_extension'::regclass
    WHERE d.deptype = 'e' AND e.extname = 'pg_gql' AND p.proname = 'pack_property_scalar'
    ORDER BY p.oid::regprocedure::text;
};
my $fresh = $node->safe_psql('postgres', $signatures);
my $catalog = q{
    SELECT p.oid::regprocedure, pg_get_function_result(p.oid), p.prokind,
           p.provolatile, p.proparallel, p.proisstrict, p.prosecdef, p.proconfig,
           p.probin, md5(p.prosrc), obj_description(p.oid, 'pg_proc')
    FROM pg_proc AS p
    JOIN pg_depend AS d ON d.classid = 'pg_proc'::regclass AND d.objid = p.oid
    JOIN pg_extension AS e ON d.refclassid = 'pg_extension'::regclass AND d.refobjid = e.oid
    WHERE d.deptype = 'e' AND e.extname = 'pg_gql'
    ORDER BY p.oid::regprocedure::text COLLATE "C";
};
my $fresh_catalog = $node->safe_psql('postgres', $catalog);
my $versions = q{
    SELECT extversion, gql.version(), obj_description('gql.version()'::regprocedure, 'pg_proc')
    FROM pg_extension WHERE extname = 'pg_gql';
};
is($node->safe_psql('postgres', $versions),
    "$target|$target|Version of the loaded pg_gql shared library",
    'fresh default install has the correct library, catalog and description');
my $wide_requests = q{
    SET plpgsql.check_asserts = on;
    SELECT gql.request('CREATE GRAPH upgrade_wide ANY');
    SELECT gql.request('SESSION SET GRAPH upgrade_wide');
    SELECT gql.request('INSERT (:UpgradeUnit)');
    BEGIN;
    DO $$
    DECLARE
        factor constant text := '(1/3)';
        product constant text := '('||factor||repeat('*'||factor,16)||')';
        scale_factor constant text := '('||repeat('100000000*',77)||'10)';
        coefficient numeric := 1;
        digits text;
        expected numeric;
        details text;
    BEGIN
        ASSERT (SELECT v=1::float8/129140163 FROM gql.request(
            'RETURN CASE 1 WHEN 1 THEN '||product||' ELSE 0e0 END AS v') AS t(v float8));
        ASSERT (SELECT v FROM gql.request('MATCH (:UpgradeUnit) RETURN MIN('||product||')>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('MATCH (:UpgradeUnit) RETURN MAX('||product||')='||product||' AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('MATCH (:UpgradeUnit) RETURN MIN(DISTINCT '||product||')>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('MATCH (:UpgradeUnit) RETURN MAX(DISTINCT '||product||')='||product||' AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('MATCH (:UpgradeUnit) RETURN MIN(COALESCE('||
            product||','||product||'))='||product||' AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('MATCH (:UpgradeUnit) RETURN MAX(DISTINCT CASE WHEN TRUE THEN '||
            product||' ELSE '||product||' END)>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('MATCH (:UpgradeUnit) RETURN MIN(ALL NULLIF('||
            product||',('||product||'-'||product||')))>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('RETURN '||product||'>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('RETURN -'||product||'<0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request('RETURN +'||product||'='||product||' AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN -'||product||'=(0-'||product||') AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN (NULLIF('||product||','||product||')) IS NULL AS v') AS t(v boolean));
        ASSERT (SELECT v IS NULL FROM gql.request(
            'RETURN NULLIF('||product||','||product||') AS v') AS t(v numeric));
        ASSERT (SELECT v IS NULL FROM gql.request(
            'RETURN NULLIF('||product||','||product||')>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN NULLIF('||product||',('||product||'-'||product||'))>0 AS v') AS t(v boolean));
        ASSERT (SELECT NOT v FROM gql.request(
            'RETURN NULLIF(0,'||product||')>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN COALESCE('||product||','||product||')>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN (CASE WHEN TRUE THEN '||product||' ELSE '||product||' END)>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN (COALESCE('||product||','||product||')+0)>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN ((CASE WHEN TRUE THEN '||product||' ELSE '||product||' END)+0)>0 AS v') AS t(v boolean));
        ASSERT (SELECT v IS NULL FROM gql.request(
            'RETURN (NULLIF('||product||','||product||')+0) AS v') AS t(v numeric));
        ASSERT (SELECT v FROM gql.request('RETURN ('||product||'+0)>0 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN (0-'||product||')=(-1*'||product||') AS v') AS t(v boolean));
        ASSERT (SELECT v=0 AND scale(v)=16383 FROM gql.request(
            'RETURN ('||product||'-'||product||') AS v') AS t(v numeric));
        ASSERT (SELECT v=1 AND scale(v)=1000 FROM gql.request(
            'RETURN ('||product||'/'||product||') AS v') AS t(v numeric));
        ASSERT (SELECT v=0 AND scale(v)=1000 FROM gql.request(
            'RETURN (0/'||product||') AS v') AS t(v numeric));
        ASSERT (SELECT v=2 AND scale(v)=1000 FROM gql.request(
            'RETURN ((2*'||product||')/'||product||') AS v') AS t(v numeric));
        ASSERT (SELECT v FROM gql.request(
            'RETURN ((('||product||'/'||product||')*'||product||')/'||product||')=1 AS v') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'RETURN (1/0*'||factor||repeat('*'||factor,16)||'*NULL) IS NULL AS v') AS t(v boolean));
        FOR i IN 1..17 LOOP
            coefficient := coefficient*repeat('3',1000)::numeric;
        END LOOP;
        digits := coefficient::text;
        expected := (left(digits,length(digits)-16383)||'.'||right(digits,16383))::numeric;
        ASSERT (SELECT v=expected FROM gql.request(
            'RETURN ('||product||'*'||scale_factor||') AS v') AS t(v numeric));
        ASSERT (SELECT v=expected FROM gql.request(
            'RETURN (('||product||'+0)*'||scale_factor||') AS v') AS t(v numeric));
        ASSERT (SELECT v=expected FROM gql.request(
            'RETURN (COALESCE('||product||','||product||')*'||scale_factor||') AS v') AS t(v numeric));
        ASSERT (SELECT v=-expected FROM gql.request(
            'RETURN (-'||product||'*'||scale_factor||') AS v') AS t(v numeric));
        BEGIN
            PERFORM FROM gql.request('RETURN '||product||' AS v') AS t(v numeric);
            RAISE EXCEPTION 'expected SQL numeric output range error';
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
            ASSERT details='Status: error: data exception - numeric value out of range',details;
        END;
    END $$;
    ROLLBACK;
    SELECT gql.request('DROP GRAPH upgrade_wide');
    SELECT 'wide exact requests checked';
};
is($node->safe_psql('postgres', $wide_requests), 'wide exact requests checked',
    'fresh catalog executes wide exact arithmetic, division, choices, guards and numeric output');

# §4.6.2 D5. Keep each deliberately incomplete catalog across rollbacks
# without changing the installation used by the actual upgrade tests.
my $legacy_helpers = sub {
    my ($sql) = @_;
    $node->safe_psql('postgres', 'CREATE DATABASE legacy_helpers TEMPLATE postgres');
    my $output = $node->safe_psql('legacy_helpers', 'SET plpgsql.check_asserts = on;' . $sql);
    $node->safe_psql('postgres', 'DROP DATABASE legacy_helpers');
    return $output;
};

is($legacy_helpers->(q{
    SELECT gql.request('CREATE GRAPH upgrade_extrema ANY');
    SELECT gql.request('SESSION SET GRAPH upgrade_extrema');
    SELECT gql.request('INSERT (:One)');
    CREATE PROCEDURE pg_temp.old_extrema_status(OUT state text) LANGUAGE plpgsql AS $$
    DECLARE
        product text := '((1/3)'||repeat('*(1/3)',16)||')';
        fn text;
        quant text;
        q text;
        actual integer;
        nonnull integer;
        all_true boolean;
        previous_state text;
    BEGIN
        FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH quant IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                q := 'MATCH (:One) RETURN '||fn||'('||quant||product||')>0 AS v';
                BEGIN
                    SELECT count(*),count(v),coalesce(bool_and(v IS TRUE),true)
                        INTO actual,nonnull,all_true FROM gql.request(q) AS t(v boolean);
                    ASSERT actual=1 AND nonnull=1 AND all_true,q;
                    state := '00000';
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    state := SQLSTATE;
                END;
                ASSERT previous_state IS NULL OR previous_state=state,q;
                previous_state := state;
                IF state='22003' THEN ROLLBACK; END IF;
            END LOOP;
        END LOOP;
    END $$;
    CREATE PROCEDURE pg_temp.check_extrema_choices(states text[], add_states text[] DEFAULT NULL)
        LANGUAGE plpgsql AS $$
    DECLARE
        p text := '((1/3)'||repeat('*(1/3)',16)||')';
        divided text := '(('||p||'/'||p||')*'||p||')';
        operand text;
        fn text;
        quant text;
        q text;
        state text;
        details text;
        actual integer;
        nonnull integer;
        all_true boolean;
        slot integer := 0;
        form text;
        wanted text;
    BEGIN
        FOREACH operand IN ARRAY ARRAY[
            'COALESCE('||p||','||p||')',
            'CASE WHEN TRUE THEN '||p||' ELSE '||p||' END',
            'NULLIF('||p||',('||p||'-'||p||'))',
            'COALESCE('||divided||','||divided||')'] LOOP
            slot := slot+1;
            FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
                FOREACH quant IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                    FOREACH form IN ARRAY ARRAY['direct','left_add','right_add','left_sub','right_sub',
                        'mul_left','mul_right','plus','minus','pair_add','pair_sub','pair_mul'] LOOP
                        IF form<>'direct' AND slot=4 THEN CONTINUE; END IF;
                        IF form IN ('pair_add','pair_sub','pair_mul') AND slot<>1 THEN CONTINUE; END IF;
                        q := 'MATCH (:One) RETURN '||fn||'('||quant||
                            CASE form WHEN 'left_add' THEN '('||operand||'+0)'
                                WHEN 'right_add' THEN '(0+('||operand||'))'
                                WHEN 'left_sub' THEN '('||operand||'-0)'
                                WHEN 'right_sub' THEN '(0-('||operand||'))'
                                WHEN 'mul_left' THEN '(('||operand||')*1)'
                                WHEN 'mul_right' THEN '(1*('||operand||'))'
                                WHEN 'plus' THEN '(+('||operand||'))'
                                WHEN 'minus' THEN '(-('||operand||'))'
                                WHEN 'pair_add' THEN '('||operand||'+(CASE WHEN TRUE THEN '||p||' ELSE '||p||' END))'
                                WHEN 'pair_sub' THEN '('||operand||'-(CASE WHEN TRUE THEN ('||p||'*2) ELSE ('||p||'*2) END))'
                                WHEN 'pair_mul' THEN '('||operand||'*(CASE WHEN TRUE THEN '||p||' ELSE '||p||' END))'
                                ELSE operand END||
                            CASE WHEN form IN ('right_sub','minus','pair_sub') THEN ')<0 AS v' ELSE ')>0 AS v' END;
                        wanted := CASE WHEN form IN ('left_add','right_add','left_sub','right_sub','pair_add','pair_sub')
                            THEN coalesce(add_states[slot],states[slot])
                            ELSE states[slot] END;
                        state := '00000';
                        BEGIN
                            SELECT count(*),count(v),coalesce(bool_and(v IS TRUE),true)
                                INTO actual,nonnull,all_true FROM gql.request(q) AS t(v boolean);
                            ASSERT actual=1 AND nonnull=1 AND all_true,q;
                        EXCEPTION WHEN numeric_value_out_of_range THEN
                            state := SQLSTATE;
                            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                            ASSERT details='Status: error: data exception - numeric value out of range',q;
                        END;
                        ASSERT state=wanted,q||': '||state||' expected '||wanted;
                        IF state='22003' THEN ROLLBACK; END IF;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END $$;
    CALL pg_temp.check_extrema_choices(ARRAY['00000','00000','00000','00000']);
    CALL pg_temp.old_extrema_status(NULL);
    DO $$
    DECLARE
        signature constant text := 'gql._wide_exact_to_float8(bytea)';
        definition text := pg_get_functiondef(signature::regprocedure);
        p constant text := '((1/3)'||repeat('*(1/3)',16)||')';
        q constant text := 'RETURN CASE 1 WHEN 1 THEN '||p||' ELSE 0e0 END AS v';
    BEGIN
        ASSERT (SELECT v=1::float8/129140163 FROM gql.request(q) t(v float8));
        EXECUTE 'ALTER EXTENSION pg_gql DROP FUNCTION '||signature;
        EXECUTE 'DROP FUNCTION '||signature;
        FOR i IN 1..2 LOOP
            IF i=2 THEN
                EXECUTE 'CREATE FUNCTION '||signature||' RETURNS float8 LANGUAGE sql AS ''SELECT 1::float8''';
            END IF;
            COMMIT;
            BEGIN
                PERFORM FROM gql.request(q) t(v float8);
                RAISE EXCEPTION 'used an unavailable wide result conversion';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                ASSERT SQLERRM='GQL exact arithmetic exceeds the supported result precision';
            END;
            ROLLBACK;
            ASSERT (SELECT v FROM gql.request('RETURN (CASE 1 WHEN 1 THEN '||p||
                    ' ELSE 0 END)>0 AS v') t(v boolean));
        END LOOP;
        EXECUTE 'DROP FUNCTION '||signature;
        EXECUTE definition;
        EXECUTE 'ALTER EXTENSION pg_gql ADD FUNCTION '||signature;
        ASSERT (SELECT v=1::float8/129140163 FROM gql.request(q) t(v float8));
    END $$;
    DO $$
    DECLARE
        signature constant text := 'gql._wide_float_arithmetic(bytea,float8,int4,bool)';
        definition text := pg_get_functiondef(signature::regprocedure);
        p constant text := '((1/3)'||repeat('*(1/3)',16)||')';
        q constant text := 'RETURN '||p||'*1e0 AS v';
    BEGIN
        ASSERT (SELECT v=1::float8/129140163 FROM gql.request(q) t(v float8));
        EXECUTE 'ALTER EXTENSION pg_gql DROP FUNCTION '||signature;
        EXECUTE 'DROP FUNCTION '||signature;
        FOR i IN 1..2 LOOP
            IF i=2 THEN
                EXECUTE 'CREATE FUNCTION '||signature||' RETURNS float8 LANGUAGE sql AS ''SELECT 1::float8''';
            END IF;
            COMMIT;
            BEGIN
                PERFORM FROM gql.request(q) t(v float8);
                RAISE EXCEPTION 'used an unavailable mixed arithmetic helper';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                ASSERT SQLERRM='GQL exact arithmetic exceeds the supported result precision';
            END;
            ROLLBACK;
        END LOOP;
        EXECUTE 'DROP FUNCTION '||signature;
        EXECUTE definition;
        EXECUTE 'ALTER EXTENSION pg_gql ADD FUNCTION '||signature;
        ASSERT (SELECT v=1::float8/129140163 FROM gql.request(q) t(v float8));
    END $$;
    DO $$
    DECLARE
        helper text;
        signature text;
        definition text;
        p constant text := '((1/3)'||repeat('*(1/3)',16)||')'||repeat('*1',260);
        q text;
    BEGIN
        FOREACH helper IN ARRAY ARRAY['exact','float'] LOOP
            signature := 'gql._wide_'||helper||'_replay(bytea,bytea[],bytea[])';
            definition := pg_get_functiondef(signature::regprocedure);
            q := 'RETURN '||p||CASE helper WHEN 'exact' THEN '+1e0' ELSE '*1e0' END||' AS v';
            ASSERT (SELECT v>0 FROM gql.request(q) t(v float8)),q;
            EXECUTE 'ALTER EXTENSION pg_gql DROP FUNCTION '||signature;
            EXECUTE 'DROP FUNCTION '||signature;
            FOR i IN 1..2 LOOP
                IF i=2 THEN
                    EXECUTE 'CREATE FUNCTION '||signature||' RETURNS '||
                        CASE helper WHEN 'exact' THEN 'bytea' ELSE 'float8' END||
                        ' LANGUAGE sql AS '||quote_literal('SELECT NULL::'||
                            CASE helper WHEN 'exact' THEN 'bytea' ELSE 'float8' END);
                END IF;
                COMMIT;
                BEGIN
                    PERFORM FROM gql.request(q) t(v float8);
                    RAISE EXCEPTION 'used an unavailable replay helper %',signature;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    ASSERT SQLERRM='GQL exact arithmetic exceeds the supported result precision';
                END;
                ROLLBACK;
            END LOOP;
            EXECUTE 'DROP FUNCTION '||signature;
            EXECUTE definition;
            EXECUTE 'ALTER EXTENSION pg_gql ADD FUNCTION '||signature;
            ASSERT (SELECT v>0 FROM gql.request(q) t(v float8)),q;
        END LOOP;
    END $$;

    DO $$
    DECLARE
        helper text;
        signature text;
        definition text;
        p constant text := '((1/3)'||repeat('*(1/3)',16)||')'||repeat('+0',260)||'+COALESCE(0,1)';
        q text;
    BEGIN
        FOREACH helper IN ARRAY ARRAY['exact','float'] LOOP
            signature := 'gql._deferred_'||helper||'(bytea,record,jsonb[],bytea[])';
            definition := pg_get_functiondef(signature::regprocedure);
            q := 'RETURN '||CASE helper WHEN 'exact' THEN '(' ELSE '' END||p||
                 CASE helper WHEN 'exact' THEN ')*1e0' ELSE '+1e0' END||' AS v';
            ASSERT (SELECT v>0 FROM gql.request(q) t(v float8)),q;
            EXECUTE 'ALTER EXTENSION pg_gql DROP FUNCTION '||signature;
            EXECUTE 'DROP FUNCTION '||signature;
            FOR i IN 1..2 LOOP
                IF i=2 THEN
                    -- Restore the same signature without extension membership.
                    EXECUTE definition;
                END IF;
                COMMIT;
                BEGIN
                    PERFORM FROM gql.request(q) t(v float8);
                    RAISE EXCEPTION 'used an unavailable deferred helper %',signature;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    ASSERT SQLERRM='GQL exact multiplication exceeds the supported result scale';
                END;
                ROLLBACK;
            END LOOP;
            EXECUTE 'DROP FUNCTION '||signature;
            EXECUTE definition;
            EXECUTE 'ALTER EXTENSION pg_gql ADD FUNCTION '||signature;
            ASSERT (SELECT v>0 FROM gql.request(q) t(v float8)),q;
        END LOOP;
    END $$;

    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_compare(bytea,bytea);
    DROP FUNCTION gql._wide_exact_compare(bytea,bytea);
    CALL pg_temp.check_extrema_choices(ARRAY['22003','22003','22003','22003']);
    CALL pg_temp.old_extrema_status(NULL);
    CREATE FUNCTION gql._wide_exact_compare(bytea,bytea) RETURNS integer
        LANGUAGE sql AS 'SELECT 0';
    CALL pg_temp.check_extrema_choices(ARRAY['22003','22003','22003','22003']);
    CALL pg_temp.old_extrema_status(NULL);
    DROP FUNCTION gql._wide_exact_compare(bytea,bytea);
    CREATE FUNCTION gql._wide_exact_compare(bytea,bytea) RETURNS integer
        AS '$libdir/pg_gql','pg_gql_wide_exact_compare'
        LANGUAGE C IMMUTABLE PARALLEL SAFE;
    ALTER EXTENSION pg_gql ADD FUNCTION gql._wide_exact_compare(bytea,bytea);
    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_multiply(bytea,bytea);
    DROP FUNCTION gql._wide_exact_multiply(bytea,bytea);
    CALL pg_temp.check_extrema_choices(ARRAY['22003','22003','22003','22003']);
    CALL pg_temp.old_extrema_status(NULL);
    CREATE FUNCTION gql._wide_exact_multiply(bytea,bytea) RETURNS bytea
        LANGUAGE sql AS 'SELECT NULL::bytea';
    CALL pg_temp.check_extrema_choices(ARRAY['22003','22003','22003','22003']);
    CALL pg_temp.old_extrema_status(NULL);
    DROP FUNCTION gql._wide_exact_multiply(bytea,bytea);
    CREATE FUNCTION gql._wide_exact_multiply(bytea,bytea) RETURNS bytea
        AS '$libdir/pg_gql','pg_gql_wide_exact_multiply'
        LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;
    ALTER EXTENSION pg_gql ADD FUNCTION gql._wide_exact_multiply(bytea,bytea);
    DO $$
    DECLARE
        signature text;
        definition text;
        header text;
        states text[];
        add_states text[];
    BEGIN
        FOREACH signature IN ARRAY ARRAY[
            'gql._wide_exact_from_numeric(numeric)','gql._wide_exact_to_numeric(bytea)',
            'gql._wide_exact_add(bytea,bytea,boolean)','gql._wide_exact_divide(bytea,bytea)'] LOOP
            definition := pg_get_functiondef(signature::regprocedure);
            header := CASE signature
                WHEN 'gql._wide_exact_to_numeric(bytea)' THEN
                    'CREATE FUNCTION '||signature||' RETURNS numeric LANGUAGE sql AS ''SELECT NULL::numeric'''
                ELSE 'CREATE FUNCTION '||signature||' RETURNS bytea LANGUAGE sql AS ''SELECT NULL::bytea''' END;
            states := CASE
                WHEN signature LIKE '%_add(%' THEN ARRAY['00000','00000','22003','00000']
                WHEN signature LIKE '%_divide(%' THEN ARRAY['00000','00000','00000','22003']
                ELSE ARRAY['22003','22003','22003','22003'] END;
            add_states := CASE WHEN signature LIKE '%_add(%' THEN ARRAY['22003','22003','22003'] END;
            EXECUTE 'ALTER EXTENSION pg_gql DROP FUNCTION '||signature;
            EXECUTE 'DROP FUNCTION '||signature;
            COMMIT;
            CALL pg_temp.check_extrema_choices(states,add_states);
            EXECUTE header;
            COMMIT;
            CALL pg_temp.check_extrema_choices(states,add_states);
            EXECUTE 'DROP FUNCTION '||signature;
            EXECUTE definition;
            EXECUTE 'ALTER EXTENSION pg_gql ADD FUNCTION '||signature;
            CALL pg_temp.check_extrema_choices(ARRAY['00000','00000','00000','00000']);
        END LOOP;
    END $$;
}), "00000\n22003\n22003\n22003\n22003",
    'unit extrema retain the old path without owned exact helpers');

is($legacy_helpers->(q{
    SELECT gql.request('CREATE GRAPH upgrade_divide ANY');
    SELECT gql.request('SESSION SET GRAPH upgrade_divide');
    CREATE FUNCTION pg_temp.old_divide_status(nested boolean DEFAULT false,
        choice boolean DEFAULT false) RETURNS text LANGUAGE plpgsql AS $$
    DECLARE
        product text := '((1/3)'||repeat('*(1/3)',16)||')';
        expression text;
    BEGIN
        expression := CASE WHEN choice THEN
            'COALESCE('||product||','||product||')/'||product
            WHEN nested THEN
            '(('||product||'/'||product||')*'||product||')/'||product
            ELSE product||'/'||product END;
        PERFORM FROM gql.request('RETURN ('||expression||') AS v') AS t(v numeric);
        RETURN '00000';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        RETURN SQLSTATE;
    END $$;
    CREATE FUNCTION pg_temp.narrow_divide_guards() RETURNS text LANGUAGE plpgsql AS $$
    DECLARE
        product text := '((1/3)'||repeat('*(1/3)',16)||')';
        expression text;
        q text;
        details text;
        narrow text := '(1/3'||repeat('*(1/3)',16)||')';
        scale_factor text := '('||repeat('100000000*',77)||'10)';
        coefficient numeric := 1;
        digits text;
        expected numeric;
    BEGIN
        FOREACH expression IN ARRAY ARRAY[
            '(1/3'||repeat('*(1/3)',16)||')>0',
            product||'>0',
            '(1/0'||repeat('*(1/3)',16)||'*NULL) IS NULL'
        ] LOOP
            q := 'RETURN '||expression||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'upgrade_divide')),q;
            ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
        FOR i IN 1..17 LOOP
            coefficient := coefficient*repeat('3',1000)::numeric;
        END LOOP;
        digits := coefficient::text;
        expected := (left(digits,length(digits)-16383)||'.'||right(digits,16383))::numeric;
        FOREACH expression IN ARRAY ARRAY[product,narrow] LOOP
            q := 'RETURN (COALESCE('||expression||','||expression||')+0)>0 AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'upgrade_divide')),q;
            ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
            q := 'RETURN (COALESCE('||expression||','||expression||')*'||scale_factor||') AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'upgrade_divide')),q;
            ASSERT (SELECT v=expected AND scale(v)=16383 FROM gql.request(q) AS t(v numeric)),q;
        END LOOP;
        BEGIN
            PERFORM FROM gql.request('RETURN ((1/0)'||repeat('*(1/3)',16)||
                '*NULL) IS NULL AS v') AS t(v boolean);
            RAISE EXCEPTION 'expected reached parenthesized division by zero';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
            ASSERT details='Status: error: data exception - division by zero',details;
        END;
        RETURN 'narrow guards checked';
    END $$;
    BEGIN; SELECT pg_temp.narrow_divide_guards(); ROLLBACK;
    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_divide(bytea,bytea);
    DROP FUNCTION gql._wide_exact_divide(bytea,bytea);
    BEGIN; SELECT pg_temp.old_divide_status(); ROLLBACK;
    BEGIN; SELECT pg_temp.old_divide_status(true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_divide_status(false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.narrow_divide_guards(); ROLLBACK;
    BEGIN; SELECT (SELECT v=2 AND scale(v)=1000 FROM gql.request('RETURN 6/3 AS v') AS t(v numeric)); ROLLBACK;
    CREATE FUNCTION gql._wide_exact_divide(bytea,bytea) RETURNS bytea
        LANGUAGE sql AS 'SELECT NULL::bytea';
    BEGIN; SELECT pg_temp.old_divide_status(); ROLLBACK;
    BEGIN; SELECT pg_temp.old_divide_status(true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_divide_status(false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.narrow_divide_guards(); ROLLBACK;
    SELECT gql.request('SESSION CLOSE');
}), "narrow guards checked\n22003\n22003\n22003\nnarrow guards checked\nt\n22003\n22003\n22003\nnarrow guards checked",
    'development catalog without owned division helper retains the prior paths');

# An already-created catalog of this development version may predate the
# private exact helpers. Its ordinary requests must retain the old behavior.
is($legacy_helpers->(q{
    SELECT gql.request('CREATE GRAPH upgrade_exact ANY');
    SELECT gql.request('SESSION SET GRAPH upgrade_exact');
    SELECT gql.request('INSERT (:CountRow)');
    CREATE FUNCTION pg_temp.old_wide_status(is_comparison boolean DEFAULT false,
        is_addition boolean DEFAULT false,is_signed boolean DEFAULT false,is_choice boolean DEFAULT false,
        is_choice_primary boolean DEFAULT false,is_choice_product boolean DEFAULT false)
        RETURNS text LANGUAGE plpgsql AS $$
    DECLARE
        product text := '(1/3)' || repeat('*(1/3)',16);
    BEGIN
        IF is_choice_product THEN
            PERFORM FROM gql.request('RETURN (COALESCE(('||product||'),('||product||'))*('||
                repeat('100000000*',77)||'10)) AS v') AS t(v numeric);
            RETURN '00000';
        END IF;
        IF is_choice_primary THEN
            PERFORM FROM gql.request('RETURN (COALESCE(('||product||'),('||product||'))+0)>0 AS v') AS t(v boolean);
            RETURN '00000';
        END IF;
        IF is_choice THEN
            PERFORM FROM gql.request('RETURN (NULLIF(('||product||'),('||product||'))) IS NULL AS v') AS t(v boolean);
            RETURN '00000';
        END IF;
        PERFORM FROM gql.request('RETURN '||CASE WHEN is_signed THEN '-' ELSE '' END||'('||product||
            CASE WHEN is_addition THEN '+0' ELSE '' END||') '||
            CASE WHEN is_comparison THEN '>0' ELSE 'IS NOT NULL' END||' AS v') AS t(v boolean);
        RETURN '00000';
    EXCEPTION WHEN OTHERS THEN
        RETURN SQLSTATE;
    END $$;
    CREATE FUNCTION pg_temp.old_count_status(choice_kind text DEFAULT NULL) RETURNS text LANGUAGE plpgsql AS $$
    DECLARE
        product text := '((1/3)' || repeat('*(1/3)',16) || ')';
        result bigint;
    BEGIN
        product := CASE choice_kind
            WHEN 'coalesce' THEN 'COALESCE('||product||','||product||')'
            WHEN 'case' THEN '(CASE WHEN TRUE THEN '||product||' ELSE '||product||' END)'
            WHEN 'nullif' THEN 'NULLIF('||product||','||product||')'
            WHEN 'nullif_keep' THEN 'NULLIF('||product||',('||product||'-'||product||'))'
            ELSE product END;
        SELECT v INTO result FROM gql.request(
            'MATCH (:CountRow) RETURN COUNT(DISTINCT '||product||') AS v') AS t(v bigint);
        RETURN result::text;
    EXCEPTION WHEN numeric_value_out_of_range THEN
        RETURN SQLSTATE;
    END $$;
    CREATE PROCEDURE pg_temp.check_choice_counts(expected text[]) LANGUAGE plpgsql AS $$
    DECLARE
        kind text;
        got text;
        counts text[] := '{}';
    BEGIN
        FOREACH kind IN ARRAY ARRAY['coalesce','case','nullif','nullif_keep'] LOOP
            got := pg_temp.old_count_status(kind);
            counts := array_append(counts,got);
            IF got='22003' THEN ROLLBACK; END IF;
        END LOOP;
        ASSERT counts=expected,counts::text;
    END $$;
    BEGIN;
    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_divide(bytea,bytea);
    DROP FUNCTION gql._wide_exact_divide(bytea,bytea);
    CALL pg_temp.check_choice_counts(ARRAY['1','1','0','1']);
    CREATE FUNCTION gql._wide_exact_divide(bytea,bytea) RETURNS bytea
        LANGUAGE sql AS 'SELECT NULL::bytea';
    CALL pg_temp.check_choice_counts(ARRAY['1','1','0','1']);
    ROLLBACK;
    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_add(bytea,bytea,boolean);
    DROP FUNCTION gql._wide_exact_add(bytea,bytea,boolean);
    CALL pg_temp.check_choice_counts(ARRAY['1','1','0','22003']);
    BEGIN; SELECT pg_temp.old_wide_status(); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(true,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(true,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,false,true); ROLLBACK;
    CREATE FUNCTION gql._wide_exact_add(bytea,bytea,boolean) RETURNS bytea
        LANGUAGE sql AS 'SELECT NULL::bytea';
    CALL pg_temp.check_choice_counts(ARRAY['1','1','0','22003']);
    BEGIN; SELECT pg_temp.old_wide_status(true,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,false,true); ROLLBACK;
    DROP FUNCTION gql._wide_exact_add(bytea,bytea,boolean);
    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_compare(bytea,bytea);
    DROP FUNCTION gql._wide_exact_compare(bytea,bytea);
    CALL pg_temp.check_choice_counts(ARRAY['1','1','22003','22003']);
    CREATE FUNCTION gql._wide_exact_compare(bytea,bytea) RETURNS integer
        LANGUAGE sql AS 'SELECT 0';
    CALL pg_temp.check_choice_counts(ARRAY['1','1','22003','22003']);
    DROP FUNCTION gql._wide_exact_compare(bytea,bytea);
    BEGIN; SELECT pg_temp.old_wide_status(); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,false,true); ROLLBACK;
    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_from_numeric(numeric);
    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_multiply(bytea,bytea);
    ALTER EXTENSION pg_gql DROP FUNCTION gql._wide_exact_to_numeric(bytea);
    DROP FUNCTION gql._wide_exact_from_numeric(numeric);
    DROP FUNCTION gql._wide_exact_multiply(bytea,bytea);
    DROP FUNCTION gql._wide_exact_to_numeric(bytea);
    CALL pg_temp.check_choice_counts(ARRAY['22003','22003','22003','22003']);
    BEGIN; SELECT pg_temp.old_wide_status(); ROLLBACK;
    BEGIN; SELECT (SELECT v FROM gql.request('RETURN 6*7 AS v') AS t(v numeric)); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_count_status(); ROLLBACK;
    CREATE FUNCTION gql._wide_exact_from_numeric(numeric) RETURNS bytea
        LANGUAGE sql AS 'SELECT NULL::bytea';
    CREATE FUNCTION gql._wide_exact_multiply(bytea,bytea) RETURNS bytea
        LANGUAGE sql AS 'SELECT NULL::bytea';
    CREATE FUNCTION gql._wide_exact_to_numeric(bytea) RETURNS numeric
        LANGUAGE sql AS 'SELECT 0::numeric';
    CALL pg_temp.check_choice_counts(ARRAY['22003','22003','22003','22003']);
    BEGIN; SELECT pg_temp.old_wide_status(); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_wide_status(false,false,false,false,false,true); ROLLBACK;
    BEGIN; SELECT pg_temp.old_count_status(); ROLLBACK;
    DROP FUNCTION gql._wide_exact_from_numeric(numeric);
    DROP FUNCTION gql._wide_exact_multiply(bytea,bytea);
    DROP FUNCTION gql._wide_exact_to_numeric(bytea);
    SELECT gql.request('DROP GRAPH upgrade_exact');
}), "00000\n00000\n22003\n00000\n00000\n22003\n00000\n22003\n00000\n22003\n00000\n00000\n22003\n00000\n22003\n22003\n00000\n22003\n42\n22003\n22003\n22003\n22003\n22003\n22003\n22003\n22003\n22003\n22003\n22003",
    'development catalog without owned exact helpers keeps the original execution path');
$node->safe_psql('postgres', 'DROP EXTENSION pg_gql');

# Exercise the real GA install script before enabling the historical
# fixture path. Do not lose administrator settings or existing dependencies.
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql VERSION '1.0.0';
    CREATE VIEW public.ga_view AS
        SELECT gql.pack_property_scalar(9007199254740993::bigint) AS n;
    REVOKE EXECUTE ON FUNCTION gql.pack_property_scalar(bigint) FROM PUBLIC;
    ALTER FUNCTION gql.pack_property_scalar(bigint) COST 20;
    ALTER FUNCTION gql.pack_property_scalar(numeric) SET search_path TO pg_catalog;
    COMMENT ON FUNCTION gql.pack_exact_scalar(numeric) IS 'Local description';
});
my $settings = q{
    SELECT oid, procost, proconfig, proacl, obj_description(oid, 'pg_proc')
    FROM pg_proc
    WHERE oid IN ('gql.pack_property_scalar(bigint)'::regprocedure,
                  'gql.pack_property_scalar(numeric)'::regprocedure,
                  'gql.pack_exact_scalar(numeric)'::regprocedure)
    ORDER BY oid;
};
my $ga = $node->safe_psql('postgres', $settings);
$node->safe_psql('postgres', 'ALTER EXTENSION pg_gql UPDATE');
is($node->safe_psql('postgres', $settings), $ga,
    'GA upgrade retains OIDs, ACLs, costs, function settings and user comments');
is($node->safe_psql('postgres', q{
    SELECT extversion, exact, approximate IS NULL
    FROM pg_extension, public.ga_view CROSS JOIN LATERAL gql.unpack_numeric_scalar(n)
    WHERE extname = 'pg_gql';
}), "$target|9007199254740993|t", 'GA view still uses the original exact overload');
is($node->safe_psql('postgres', $wide_requests), 'wide exact requests checked',
    'GA upgrade executes unit extrema and wide exact requests');
$node->safe_psql('postgres', 'DROP VIEW public.ga_view');
$node->safe_psql('postgres', 'DROP EXTENSION pg_gql');

# Exercise a 1.0.1 catalog produced by the released installation scripts.
# These SQL catalogs use the current library, not historical binaries.
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql VERSION '1.0.1';
    SELECT gql.request('CREATE GRAPH flag_upgrade ANY');
    SET plpgsql.check_asserts = on;
    SELECT gql.request('SESSION SET GRAPH flag_upgrade');
    SELECT gql.request('INSERT (:WideLegacy {x:1})');
    DO $$
    DECLARE
        q text;
    BEGIN
        ASSERT to_regprocedure('gql._wide_number_compare(bytea,bytea)') IS NULL;
        ASSERT to_regprocedure('gql._set_function_operand(anyelement,boolean,bigint)') IS NULL;
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:WideLegacy) RETURN COALESCE(2.0*(n.x/2),0)=1 AS v',
            'MATCH (n:WideLegacy) RETURN CASE NULLIF(2.0*(n.x/2),0) WHEN > 0 THEN TRUE ELSE FALSE END AS v',
            'MATCH (n:WideLegacy) RETURN CASE MAX(2.0*(n.x/2)) WHEN > 0 THEN TRUE ELSE FALSE END AS v',
            'MATCH (n:WideLegacy) RETURN COUNT(DISTINCT 2.0*(n.x/2))=1 AS v',
            'MATCH (n:WideLegacy) RETURN AVG(2.0*(n.x/2)+1e0)>0 AS v'
        ] LOOP
            ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END $$;
    CREATE VIEW public.old_flag AS
        SELECT * FROM gql.flag('MATCH (n:Entry) ORDER BY n.word RETURN n');
});
is($node->safe_psql('postgres', q{
    SELECT extversion, to_regprocedure('gql.flag(text,text)') IS NULL
    FROM pg_extension WHERE extname = 'pg_gql';
}), '1.0.1|t', 'released 1.0.1 catalog has only the original flagger');
my $old_flag = $node->safe_psql('postgres', q{SELECT 'gql.flag(text)'::regprocedure::oid});
$node->safe_psql('postgres', 'ALTER EXTENSION pg_gql UPDATE');
$node->safe_psql('postgres', q{
    SET plpgsql.check_asserts = on;
    SELECT gql.request('SESSION SET GRAPH flag_upgrade');
    DO $$
    DECLARE
        args gql.parameter[] := ARRAY[ROW('s',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter];
        q text;
    BEGIN
        ASSERT to_regprocedure('gql._wide_number_compare(bytea,bytea)') IS NOT NULL;
        ASSERT to_regprocedure('gql._set_function_operand(anyelement,boolean,bigint)') IS NOT NULL;
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:WideLegacy) RETURN COALESCE($s*(n.x/2),0)>0 AS v',
            'MATCH (n:WideLegacy) RETURN CASE NULLIF($s*(n.x/2),0) WHEN > 0 THEN TRUE ELSE FALSE END AS v',
            'MATCH (n:WideLegacy) RETURN CASE MAX($s*(n.x/2)) WHEN > 0 THEN TRUE ELSE FALSE END AS v',
            'MATCH (n:WideLegacy) RETURN COUNT(DISTINCT $s*(n.x/2))=1 AS v',
            'MATCH (n:WideLegacy) RETURN AVG($s*(n.x/2)+1e0)>0 AS v'
        ] LOOP
            ASSERT (SELECT v FROM gql.request(q,args) t(v boolean)),q;
        END LOOP;
    END $$;
});
is($node->safe_psql('postgres', $versions),
    "$target|$target|Version of the loaded pg_gql shared library",
    '1.0.1 upgrade uses the new library and SQL version');
is($node->safe_psql('postgres', $catalog), $fresh_catalog,
    '1.0.1 upgrade matches all fresh extension routines');
is($node->safe_psql('postgres', $wide_requests), 'wide exact requests checked',
    'released 1.0.1 upgrade executes wide exact comparisons, NULL guards and late numeric output');
is($node->safe_psql('postgres', q{SELECT 'gql.flag(text)'::regprocedure::oid}), $old_flag,
    'existing flagger keeps its OID');
is($node->safe_psql('postgres', q{
    SELECT entry_point, feature_id, character_position
    FROM (
        SELECT 'graph-aware' AS entry_point, flag.feature_id, flag.character_position
        FROM gql.flag('MATCH (n:Entry) ORDER BY n.word RETURN n', 'flag_upgrade') AS flag
        UNION ALL
        SELECT 'legacy-view', feature_id, character_position FROM public.old_flag
    ) AS diagnostics
    ORDER BY entry_point COLLATE "C", feature_id COLLATE "C", character_position;
}), "graph-aware|GA04|1\ngraph-aware|GA04|26\nlegacy-view|GA04|1",
    'upgraded overload and legacy view keep independent heading and operand diagnostics');
$node->safe_psql('postgres', q{
    DROP VIEW public.old_flag;
    SELECT gql.request('DROP GRAPH flag_upgrade');
    DROP EXTENSION pg_gql;
});

# Working 1.0.1 builds can already own the two cast helpers.
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql VERSION '1.0.1';
    CREATE FUNCTION gql._numeric_cast_value(gql.property_scalar) RETURNS numeric
        AS '$libdir/pg_gql', 'pg_gql_numeric_cast_value' LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;
    CREATE FUNCTION gql._unsigned_numeric_cast_value(gql.property_scalar) RETURNS numeric
        AS '$libdir/pg_gql', 'pg_gql_unsigned_numeric_cast_value' LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;
    ALTER EXTENSION pg_gql ADD FUNCTION gql._numeric_cast_value(gql.property_scalar);
    ALTER EXTENSION pg_gql ADD FUNCTION gql._unsigned_numeric_cast_value(gql.property_scalar);
    REVOKE EXECUTE ON FUNCTION gql._numeric_cast_value(gql.property_scalar) FROM PUBLIC;
    ALTER FUNCTION gql._unsigned_numeric_cast_value(gql.property_scalar) SET search_path TO pg_catalog;
});
my $cast_settings = q{
    SELECT oid, proacl, proconfig
    FROM pg_proc
    WHERE oid IN ('gql._numeric_cast_value(gql.property_scalar)'::regprocedure,
                  'gql._unsigned_numeric_cast_value(gql.property_scalar)'::regprocedure)
    ORDER BY oid;
};
my $working_casts = $node->safe_psql('postgres', $cast_settings);
$node->safe_psql('postgres', 'ALTER EXTENSION pg_gql UPDATE');
is($node->safe_psql('postgres', $cast_settings), $working_casts,
    'working 1.0.1 upgrade preserves owned cast helpers and their OIDs, ACLs and settings');
is($node->safe_psql('postgres', q{
    SELECT extversion, to_regprocedure('gql.flag(text,text)') IS NOT NULL
    FROM pg_extension WHERE extname = 'pg_gql';
}), "$target|t", 'working 1.0.1 gets the graph-aware flagger');
$node->safe_psql('postgres', q{
    DROP EXTENSION pg_gql;
    CREATE EXTENSION pg_gql VERSION '1.0.1';
    CREATE FUNCTION gql._unsigned_numeric_cast_value(gql.property_scalar) RETURNS numeric
        LANGUAGE SQL AS 'SELECT 7::numeric';
});
my ($cast_conflict, undef, $cast_error) = $node->psql('postgres', 'ALTER EXTENSION pg_gql UPDATE');
isnt($cast_conflict, 0, 'an unrelated cast helper with the same signature prevents the upgrade');
like($cast_error, qr/function .* already exists/, 'upgrade reports the conflicting function');
is($node->safe_psql('postgres', q{
    SELECT extversion, to_regprocedure('gql.flag(text,text)') IS NULL,
           to_regprocedure('gql._numeric_cast_value(gql.property_scalar)') IS NULL,
           gql._unsigned_numeric_cast_value(NULL)
    FROM pg_extension WHERE extname = 'pg_gql';
}), '1.0.1|t|t|7', 'a rejected upgrade leaves 1.0.1 and the conflicting function intact');
$node->safe_psql('postgres', q{
    DROP FUNCTION gql._unsigned_numeric_cast_value(gql.property_scalar);
    DROP EXTENSION pg_gql;
});
$node->stop;

# Keep the historical install scripts private to this test cluster. The
# 0.1.0 and RC2 SQL catalogs differed from the GA base only by two overloads
# and a comment. RC2 already identified itself as 1.0.0.
my $root = $node->basedir;
my $dir = "$root/extension";
mkdir $dir or die "mkdir $dir: $!";
my $src = "$FindBin::RealBin/../..";
copy("$src/pg_gql.control", $dir) or die "copy control: $!";
for my $script (glob "$src/sql/pg_gql--*--*.sql")
{
    copy($script, $dir) or die "copy $script: $!";
}
my $old = slurp_file("$src/sql/pg_gql--1.0.0.sql");
my $removed = ($old =~ s/CREATE FUNCTION gql\.pack_property_scalar\(pg_catalog\.(?:int8|numeric)\)\n.*?PARALLEL SAFE;\n\n//sg);
is($removed, 2, 'reconstructed historical scalar overload set');
my $comment = ($old =~ s/Lossless exact numeric carrier for GQL parameters and property values/Lossless exact numeric carrier for gql.request parameters; not a stored property value/);
is($comment, 1, 'reconstructed historical scalar comment');
for my $version ('0.1.0', '1.0.0')
{
    append_to_file("$dir/pg_gql--$version.sql", $old);
}
$node->append_conf('postgresql.conf', "extension_control_path = '$root'\n");
$node->start;

# Run the documented single command in addition to the staged upgrade below.
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql VERSION '0.1.0';
});
$node->safe_psql('postgres', "ALTER EXTENSION pg_gql UPDATE TO '$target'");
is($node->safe_psql('postgres', $catalog), $fresh_catalog,
    'direct 0.1.0 update matches all fresh extension routines');
$node->safe_psql('postgres', 'DROP EXTENSION pg_gql');

# A user-defined overload in an RC2 database must not be adopted or
# replaced. The first missing overload must roll back on the second conflict.
$node->safe_psql('postgres', q{
    CREATE EXTENSION pg_gql VERSION '1.0.0';
    CREATE FUNCTION gql.pack_property_scalar(numeric) RETURNS gql.property_scalar
    LANGUAGE SQL AS 'SELECT NULL::gql.property_scalar';
});
my ($conflict_rc) = $node->psql('postgres', 'ALTER EXTENSION pg_gql UPDATE');
isnt($conflict_rc, 0, 'RC2 update rejects a conflicting user overload');
is($node->safe_psql('postgres', q{
    SELECT extversion, to_regprocedure('gql.pack_property_scalar(bigint)') IS NULL,
           gql.pack_property_scalar(1::numeric) IS NULL
    FROM pg_extension WHERE extname = 'pg_gql';
}), '1.0.0|t|t', 'failed update is atomic and leaves the user overload intact');
$node->safe_psql('postgres', q{
    DROP FUNCTION gql.pack_property_scalar(numeric);
    DROP EXTENSION pg_gql;
});

sub check_exact
{
    my ($label) = @_;
    is($node->safe_psql('postgres', $signatures), $fresh, "$label has the fresh overloads");
    is($node->safe_psql('postgres', q{
        SELECT bool_and(exact IS NOT DISTINCT FROM n::numeric AND approximate IS NULL)
        FROM unnest(ARRAY['-9223372036854775808', '9007199254740991',
                          '9007199254740993', '9223372036854775807']::bigint[]) AS v(n)
        CROSS JOIN LATERAL gql.unpack_numeric_scalar(gql.pack_property_scalar(n));
        SELECT exact, approximate IS NULL
        FROM gql.unpack_numeric_scalar(gql.pack_property_scalar(12345678901234567890.123456789::numeric));
        SELECT properties->>'key' FROM sample_graph.nodes;
    }), "t\n12345678901234567890.123456789|t\npreexisting",
        "$label preserves exact values and existing graph data");
}

for my $version ('0.1.0', '1.0.0')
{
    $node->safe_psql('postgres', "CREATE EXTENSION pg_gql VERSION '$version'");
    is($node->safe_psql('postgres', q{
        SELECT to_regprocedure('gql.pack_property_scalar(bigint)') IS NULL,
               to_regprocedure('gql.pack_property_scalar(numeric)') IS NULL;
    }), 't|t', "$version fixture lacks both exact overloads");
    $node->safe_psql('postgres', q{
        SELECT gql.create_graph('sample_graph');
        SELECT gql.create_node('sample_graph','{"key":"preexisting"}');
        CREATE TABLE public.originals(n bigint, d numeric);
        CREATE VIEW public.packed AS
            SELECT gql.pack_property_scalar(n) AS i, gql.pack_property_scalar(d) AS f
            FROM public.originals;
    });
    if ($version eq '0.1.0')
    {
        $node->safe_psql('postgres', "ALTER EXTENSION pg_gql UPDATE TO '1.0.0'");
        check_exact('0.1.0 to 1.0.0');
    }
    my ($rc, $stdout, $stderr) = $node->psql('postgres', "ALTER EXTENSION pg_gql UPDATE TO '1.0.1'");
    is($rc, 0, "$version upgrade with a dependent view") or diag $stderr;
    like($stderr, qr/stored expressions still depend on gql\.pack_property_scalar\(float8\)/,
        "$version warns about previously resolved expressions");
    check_exact("$version to 1.0.1");
    is($node->safe_psql('postgres', q{
        SELECT ok FROM gql.request($q$RETURN 'a\u0000b' IS TYPED VARCHAR(3) AS ok$q$) AS r(ok boolean);
    }), 't', "$version upgrade installs the lossless type predicate");
    is($node->safe_psql('postgres', q{
        SELECT gql._property_frame_to_jsonb(gql.pack_property_scalar(9007199254740993::bigint));
    }), '9007199254740993', "$version upgrade provides exact conversion for collection results");
    is($node->safe_psql('postgres', q{
        SELECT gql._property_map_has_key(gql._merge_property_maps(
            gql.pack_property_map(ARRAY['x'], ARRAY[gql.pack_property_scalar(1)]),
            gql.pack_property_map(ARRAY['y'], ARRAY[NULL::gql.property_scalar])), 'y'),
            gql._check_type_bounds(256::numeric, ARRAY[1,0,8,1,0,16]),
            to_regprocedure('gql._reference_is_typed(gql.property_scalar,text)') IS NOT NULL;
    }), 't|256|t', "$version upgrade installs typed assignments and referent checks");
    is($node->safe_psql('postgres', q{
        SELECT gql._scalar_is_typed(gql._assign_scalar(gql.pack_property_scalar(1.5::numeric),
                    ARRAY[4,1,0,8,8,0,0,0]), 8, ARRAY[]::integer[]),
            cardinality(gql._assign_components(ARRAY[gql.pack_property_scalar(1)],
                    ARRAY[1,1,1,4,1,0,8])),
            gql._property_map_has_key(gql._apply_property_maps(
                gql.pack_property_map(ARRAY['x'], ARRAY[gql.pack_property_scalar(1)]),
                ARRAY[gql.pack_property_map(ARRAY['y'], ARRAY[NULL::gql.property_scalar])],
                ARRAY[true]), 'x');
    }), 't|1|f', "$version upgrade installs runtime assignments and typed map edits");
    is($node->safe_psql('postgres', q{
        SELECT (gql._assign_tree(ARRAY[gql.pack_property_scalar(1)],
                    ARRAY[1,-1,0,4,0,4,1,0,8])).tags[1],
            gql._property_map_has_key(gql._apply_property_maps(
                gql.pack_property_map(ARRAY['x'], ARRAY[gql.pack_property_scalar(1)]),
                ARRAY[gql.pack_property_map(ARRAY['x'], ARRAY[NULL::gql.property_scalar])],
                ARRAY[false], true), 'x');
    }), '4|f', "$version upgrade installs nested assignments and typed removals");
    is($node->safe_psql('postgres', q{
        SELECT gql._check_path_states(1,2),
            gql._temporal_value('"2024-01-01T23:00:00+03:30"', 'timestamptz',
                                'timestamp', '+00:00') #>> '{}';
    }), 't|2024-01-02T02:30:00', "$version upgrade installs scoped paths and temporal conversions");
    is($node->safe_psql('postgres', q{
        INSERT INTO public.originals VALUES (9007199254740993,12345678901234567890.123456789);
        SELECT approximate::bigint FROM public.packed CROSS JOIN LATERAL gql.unpack_numeric_scalar(i);
        CREATE OR REPLACE VIEW public.packed AS
            SELECT gql.pack_property_scalar(n) AS i, gql.pack_property_scalar(d) AS f
            FROM public.originals;
        SELECT a.exact, b.exact FROM public.packed
        CROSS JOIN LATERAL gql.unpack_numeric_scalar(i) a
        CROSS JOIN LATERAL gql.unpack_numeric_scalar(f) b;
    }), "9007199254740992\n9007199254740993|12345678901234567890.123456789",
        "$version re-parsing the original DDL restores precision for both columns");
    $node->safe_psql('postgres', "ALTER EXTENSION pg_gql UPDATE TO '$target'");
    is($node->safe_psql('postgres', $catalog), $fresh_catalog,
        "$version staged update matches all fresh extension routines");
    $node->safe_psql('postgres', q{
        DROP VIEW public.packed;
        DROP TABLE public.originals;
        SELECT gql.drop_graph('sample_graph');
        DROP EXTENSION pg_gql;
    });
}
$node->stop;
done_testing();
