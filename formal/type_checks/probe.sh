#!/bin/sh
# SPDX-License-Identifier: MIT
# Only in an isolated PostgreSQL test cluster, as the test superuser.
set -eu
cd "$(dirname "$0")"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cc -Wall -Wextra -Werror -o "$dir/client" client.c
"$dir/client"
cc -fPIC -shared -Wall -Werror -I"$(pg_config --includedir-server)" -o "$dir/probe.so" probe.c -lm
psql -X -qAt -v ON_ERROR_STOP=1 -v lib="$dir/probe.so" <<'SQL'
BEGIN;
CREATE FUNCTION pg_temp.type_probe(int,int,int,boolean,boolean DEFAULT false) RETURNS text
AS :'lib', 'pggql_type_probe' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.numeric_probe(int) RETURNS text
AS :'lib', 'pggql_numeric_probe' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.numeric_order_probe() RETURNS text
AS :'lib', 'pggql_numeric_order_probe' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.reference_probe(boolean,int) RETURNS text
AS :'lib', 'pggql_reference_probe' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.descriptor_probe(int,boolean) RETURNS text
AS :'lib', 'pggql_descriptor_probe' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.simple_probe(int,int,boolean) RETURNS text
AS :'lib', 'pggql_simple_probe' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.base_name_probe(int) RETURNS text
AS :'lib', 'pggql_base_name_probe' LANGUAGE C STRICT;
SELECT 'base', i, pg_temp.base_name_probe(i)
FROM generate_series(0,21) AS i ORDER BY i;
CREATE FUNCTION pg_temp.bounded_bool_list_probe(int,int) RETURNS text
AS :'lib', 'pggql_bounded_bool_list_probe' LANGUAGE C STRICT;
SELECT 'closed-shape', i, j, pg_temp.bounded_bool_list_probe(i,j)
FROM generate_series(0,11) AS i CROSS JOIN generate_series(0,11) AS j ORDER BY i,j;
SELECT 'text', 'descriptor', i, pg_temp.simple_probe(i,-1,n)
FROM generate_series(0,7) AS i CROSS JOIN unnest(ARRAY[false,true]) AS n ORDER BY i,n;
SELECT 'text', 'join', i,j, pg_temp.simple_probe(i,j,false)
FROM generate_series(0,7) AS i CROSS JOIN generate_series(0,7) AS j ORDER BY i,j;
SELECT 'num', 'descriptor', i, pg_temp.descriptor_probe(i, n)
FROM generate_series(0,15) AS i CROSS JOIN unnest(ARRAY[false,true]) AS n ORDER BY i,n;
SELECT 'num', i, pg_temp.numeric_probe(i)
FROM (SELECT generate_series(1,78) AS i UNION ALL SELECT 1000) d ORDER BY i;
SELECT 'node', i, pg_temp.reference_probe(false,i) FROM generate_series(0,11) AS i ORDER BY i;
SELECT 'edge', i, pg_temp.reference_probe(true,i) FROM generate_series(0,95) AS i ORDER BY i;
SELECT 'variant', i, pg_temp.type_probe(i,-1,0,false,true) FROM generate_series(0,14) AS i ORDER BY i;
SELECT 'nested', i,j,k, pg_temp.type_probe(i,j,k,false,true), pg_temp.type_probe(i,j,k,true,true)
FROM generate_series(0,14) AS i CROSS JOIN generate_series(0,14) AS j
CROSS JOIN unnest(ARRAY[0,1,3,7,9,10,14]) AS k ORDER BY i,j,k;
SELECT 'cmp', i, pg_temp.type_probe(i,-1,0,false) FROM generate_series(0,17) AS i ORDER BY i;
SELECT 'union', i,j,k, pg_temp.type_probe(i,j,k,false), pg_temp.type_probe(i,j,k,true)
FROM generate_series(0,20) AS i CROSS JOIN generate_series(0,20) AS j CROSS JOIN generate_series(0,20) AS k
ORDER BY i,j,k;
DO $numeric_order$
DECLARE
    observation text := pg_temp.numeric_order_probe();
BEGIN
    IF observation <> '1414 descriptors, 1396 equivalence classes and 1000405 type pairs' THEN
        RAISE EXCEPTION 'unexpected numeric order observation: %', observation;
    END IF;
END $numeric_order$;
ROLLBACK;
SQL
