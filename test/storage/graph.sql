-- SPDX-License-Identifier: MIT

DO $$
BEGIN
    PERFORM gql.create_graph('gql_native');
    PERFORM gql.create_node('gql_native') FROM generate_series(1, 2);
    PERFORM setval('gql_native.id_seq', 9);
END;
$$;
