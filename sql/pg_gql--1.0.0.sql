-- SPDX-License-Identifier: MIT

\echo Use "CREATE EXTENSION pg_gql" to load this file. \quit

CREATE FUNCTION gql.version()
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_version'
LANGUAGE C STABLE PARALLEL SAFE;

COMMENT ON FUNCTION gql.version() IS
    'Loaded pggql library version; GQL execution is not implemented';

CREATE TYPE gql.graphid;

CREATE FUNCTION gql.graphid_in(pg_catalog.cstring)
RETURNS gql.graphid
AS 'MODULE_PATHNAME', 'pg_gql_graphid_in'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.graphid_out(gql.graphid)
RETURNS pg_catalog.cstring
AS 'int8out'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.graphid_recv(pg_catalog.internal)
RETURNS gql.graphid
AS 'MODULE_PATHNAME', 'pg_gql_graphid_recv'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.graphid_send(gql.graphid)
RETURNS pg_catalog.bytea
AS 'int8send'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE TYPE gql.graphid (
    INPUT = gql.graphid_in,
    OUTPUT = gql.graphid_out,
    RECEIVE = gql.graphid_recv,
    SEND = gql.graphid_send,
    LIKE = pg_catalog.int8
);

COMMENT ON TYPE gql.graphid IS
    'Positive 64-bit logical entity ID; graph membership and allocation are separate';

CREATE TYPE gql.property_scalar;

CREATE FUNCTION gql.property_scalar_in(pg_catalog.cstring)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_in'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.property_scalar_out(gql.property_scalar)
RETURNS pg_catalog.cstring
AS 'byteaout'
LANGUAGE internal STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.property_scalar_recv(pg_catalog.internal)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_recv'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.property_scalar_send(gql.property_scalar)
RETURNS pg_catalog.bytea
AS 'byteasend'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE TYPE gql.property_scalar (
    INPUT = gql.property_scalar_in,
    OUTPUT = gql.property_scalar_out,
    RECEIVE = gql.property_scalar_recv,
    SEND = gql.property_scalar_send,
    LIKE = pg_catalog.bytea
);

COMMENT ON TYPE gql.property_scalar IS
    'Lossless SQL carrier for stored GQL scalars and typed request values';

CREATE FUNCTION gql._element_reference_kind(gql.property_scalar)
RETURNS pg_catalog."char"
AS 'MODULE_PATHNAME', 'pg_gql_element_reference_kind'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE DOMAIN gql.node_reference AS gql.property_scalar
    CHECK (gql._element_reference_kind(VALUE) OPERATOR(pg_catalog.=) 'n'::pg_catalog."char");
CREATE DOMAIN gql.edge_reference AS gql.property_scalar
    CHECK (gql._element_reference_kind(VALUE) OPERATOR(pg_catalog.=) 'e'::pg_catalog."char");

CREATE FUNCTION gql.pack_node_reference(pg_catalog.text, gql.graphid)
RETURNS gql.node_reference
AS 'MODULE_PATHNAME', 'pg_gql_pack_node_reference'
LANGUAGE C STABLE STRICT PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

CREATE FUNCTION gql.pack_edge_reference(pg_catalog.text, gql.graphid)
RETURNS gql.edge_reference
AS 'MODULE_PATHNAME', 'pg_gql_pack_edge_reference'
LANGUAGE C STABLE STRICT PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

CREATE FUNCTION gql._reference_property(gql.property_scalar, pg_catalog.text)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_reference_property'
LANGUAGE C STABLE STRICT PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

CREATE FUNCTION gql._matched_element_reference(pg_catalog.oid, gql.graphid, pg_catalog.uuid, pg_catalog.bool)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_matched_element_reference'
LANGUAGE C STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_references(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_references'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql.pack_property_scalar(pg_catalog.bool)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.pack_property_scalar(pg_catalog.int4)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.pack_property_scalar(pg_catalog.int8)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.pack_property_scalar(pg_catalog.numeric)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.pack_property_scalar(pg_catalog.float8)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.pack_property_scalar(pg_catalog.bytea)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.unpack_property_scalar(gql.property_scalar, OUT truth pg_catalog.bool,
    OUT whole pg_catalog.int4, OUT approximate pg_catalog.float8, OUT utf8 pg_catalog.bytea)
RETURNS pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_unpack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.unpack_numeric_scalar(gql.property_scalar,
    OUT exact pg_catalog.numeric, OUT approximate pg_catalog.float8)
RETURNS pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_unpack_numeric_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.pack_exact_scalar(pg_catalog.numeric)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

COMMENT ON FUNCTION gql.pack_exact_scalar(pg_catalog.numeric) IS
    'Lossless exact numeric carrier for GQL parameters and property values';

CREATE FUNCTION gql.pack_null_parameter(declared_type pg_catalog.regtype, exact_scale pg_catalog.int4 DEFAULT 0)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_null_parameter'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

COMMENT ON FUNCTION gql.pack_null_parameter(pg_catalog.regtype, pg_catalog.int4) IS
    'Declared value type and optional numeric scale of a NULL gql.request parameter';

CREATE FUNCTION gql._pack_exact_scalar(pg_catalog.numeric)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._pack_exact_scalar(pg_catalog.jsonb, pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_jsonb_exact_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._pack_json_scalar(pg_catalog.jsonb)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_jsonb_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE TYPE gql.property_map;

CREATE FUNCTION gql.property_map_in(pg_catalog.cstring)
RETURNS gql.property_map
AS 'MODULE_PATHNAME', 'pg_gql_property_map_in'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.property_map_out(gql.property_map)
RETURNS pg_catalog.cstring
AS 'byteaout'
LANGUAGE internal STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.property_map_recv(pg_catalog.internal)
RETURNS gql.property_map
AS 'MODULE_PATHNAME', 'pg_gql_property_map_recv'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.property_map_send(gql.property_map)
RETURNS pg_catalog.bytea
AS 'byteasend'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE TYPE gql.property_map (
    INPUT = gql.property_map_in,
    OUTPUT = gql.property_map_out,
    RECEIVE = gql.property_map_recv,
    SEND = gql.property_map_send,
    LIKE = pg_catalog.bytea
);

COMMENT ON TYPE gql.property_map IS
    'Lossless map of exact UTF-8 property names to scalar values; supported by native SQL table access methods';

CREATE FUNCTION gql.pack_property_map(pg_catalog.text[], gql.property_scalar[])
RETURNS gql.property_map
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_map'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.get_property_scalar(gql.property_map, pg_catalog.text)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_get_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_map_cardinality(gql.property_map)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_property_map_cardinality'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE TYPE gql._scalar_inputs AS (
    plain_values pg_catalog.jsonb[],
    framed_values gql.property_scalar[]
);

CREATE FUNCTION gql._property_scalar_boolean(gql.property_scalar, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_boolean'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._run_exists_probe(pg_catalog.bytea, pg_catalog.int4, pg_catalog.int4, pg_catalog.record)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_run_exists_probe'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE;

CREATE FUNCTION gql._run_initial_page_batches(pg_catalog.bytea, pg_catalog.int4, pg_catalog.record)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_run_initial_page_batches'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE;

CREATE FUNCTION gql._eval_boolean_properties(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_eval_boolean_properties'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._eval_scalar_properties(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_eval_scalar_properties'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._eval_unit_scalar_properties(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_eval_unit_scalar_properties'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE;

CREATE FUNCTION gql._eval_unit_identity(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS gql.graphid
AS 'MODULE_PATHNAME', 'pg_gql_eval_unit_identity'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE;

CREATE FUNCTION gql._eval_unit_identity(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[], gql.property_scalar)
RETURNS gql.graphid
AS 'MODULE_PATHNAME', 'pg_gql_eval_unit_identity'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE;

CREATE FUNCTION gql._eval_unit_jsonb(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS pg_catalog.jsonb
AS 'MODULE_PATHNAME', 'pg_gql_eval_unit_jsonb'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE;

CREATE FUNCTION gql._eval_unit_jsonb(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[], gql.property_scalar)
RETURNS pg_catalog.jsonb
AS 'MODULE_PATHNAME', 'pg_gql_eval_unit_jsonb'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE;

CREATE FUNCTION gql._eval_scalar_prefix(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS gql.property_scalar[]
AS 'MODULE_PATHNAME', 'pg_gql_eval_scalar_prefix'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._eval_unit_scalar_prefix(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS gql.property_scalar[]
AS 'MODULE_PATHNAME', 'pg_gql_eval_unit_scalar_prefix'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE;

CREATE FUNCTION gql._eval_scalar_properties(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[], gql.property_scalar)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_eval_scalar_properties'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._eval_scalar_prefix(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[], gql.property_scalar)
RETURNS gql.property_scalar[]
AS 'MODULE_PATHNAME', 'pg_gql_eval_scalar_prefix'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._eval_unit_scalar_properties(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[], gql.property_scalar)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_eval_unit_scalar_properties'
LANGUAGE C VOLATILE PARALLEL UNSAFE;

CREATE FUNCTION gql._eval_unit_scalar_prefix(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[], gql.property_scalar)
RETURNS gql.property_scalar[]
AS 'MODULE_PATHNAME', 'pg_gql_eval_unit_scalar_prefix'
LANGUAGE C VOLATILE PARALLEL UNSAFE;

CREATE FUNCTION gql._property_scalar_numeric(gql.property_scalar, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_numeric'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_scalar_float(gql.property_scalar, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_float'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_scalar_sign(gql.property_scalar, pg_catalog.bool, pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_sign'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_scalar_arithmetic(gql.property_scalar, gql.property_scalar, pg_catalog.int4,
    pg_catalog.bool DEFAULT false, pg_catalog.bool DEFAULT false, pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_arithmetic'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_open_property(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_open_property'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_open_property(gql.property_scalar, gql.property_scalar, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_open_property'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._compare_open_property(gql.property_scalar, pg_catalog.jsonb)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_open_property'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_open_property(gql.property_scalar, pg_catalog.jsonb, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_open_property'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._property_scalar_char_length(gql.property_scalar, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_char_length'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_property_string(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_property_string'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_property_string(gql.property_scalar, gql.property_scalar, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_property_string'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._compare_property_string(gql.property_scalar, pg_catalog.jsonb)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_property_string'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_property_string(gql.property_scalar, pg_catalog.jsonb, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_property_string'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql.uca_compare(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_uca_compare'
LANGUAGE C STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._require_property_string(gql.property_scalar)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_require_property_string'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_string_concat(gql.property_scalar, gql.property_scalar, pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_string_concat'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_string_normalized(gql.property_scalar, pg_catalog.text, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_property_string_normalized'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_string_normalize(gql.property_scalar, pg_catalog.text, pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_string_normalize'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_string_case(gql.property_scalar, pg_catalog.bool, pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_string_case'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_string_trim(gql.property_scalar, pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_string_trim'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_string_trim(gql.property_scalar, pg_catalog.int4, pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_string_trim'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_string_trim(gql.property_scalar, gql.property_scalar, pg_catalog.int4,
    pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_string_trim'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_string_slice(gql.property_scalar, pg_catalog.numeric, pg_catalog.bool)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_string_slice'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

-- A request evaluates both slice operands before testing for NULL.
CREATE FUNCTION gql._property_string_slice(gql.property_scalar, pg_catalog.numeric, pg_catalog.bool,
    pg_catalog.bool)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_string_slice'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._property_scalar_cmp(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_cmp'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_scalar_lt(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._property_scalar_cmp($1, $2) OPERATOR(pg_catalog.<) 0;

CREATE FUNCTION gql._property_scalar_le(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._property_scalar_cmp($1, $2) OPERATOR(pg_catalog.<=) 0;

CREATE FUNCTION gql._property_scalar_eq(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._property_scalar_cmp($1, $2) OPERATOR(pg_catalog.=) 0;

CREATE FUNCTION gql._property_scalar_ge(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._property_scalar_cmp($1, $2) OPERATOR(pg_catalog.>=) 0;

CREATE FUNCTION gql._property_scalar_gt(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._property_scalar_cmp($1, $2) OPERATOR(pg_catalog.>) 0;

CREATE OPERATOR gql.< (
    LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar,
    FUNCTION = gql._property_scalar_lt, COMMUTATOR = OPERATOR(gql.>)
);
CREATE OPERATOR gql.<= (
    LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar,
    FUNCTION = gql._property_scalar_le, COMMUTATOR = OPERATOR(gql.>=)
);
CREATE OPERATOR gql.= (
    LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar,
    FUNCTION = gql._property_scalar_eq, COMMUTATOR = OPERATOR(gql.=), MERGES
);
CREATE OPERATOR gql.>= (
    LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar,
    FUNCTION = gql._property_scalar_ge, COMMUTATOR = OPERATOR(gql.<=)
);
CREATE OPERATOR gql.> (
    LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar,
    FUNCTION = gql._property_scalar_gt, COMMUTATOR = OPERATOR(gql.<)
);

CREATE OPERATOR CLASS gql.property_scalar_ops
DEFAULT FOR TYPE gql.property_scalar USING btree AS
    OPERATOR 1 gql.<,
    OPERATOR 2 gql.<=,
    OPERATOR 3 gql.=,
    OPERATOR 4 gql.>=,
    OPERATOR 5 gql.>,
    FUNCTION 1 gql._property_scalar_cmp(gql.property_scalar, gql.property_scalar);

CREATE TYPE gql.node_value AS (
    id gql.graphid,
    graph pg_catalog.text COLLATE pg_catalog."C",
    labels pg_catalog.text[] COLLATE pg_catalog."C",
    properties pg_catalog.jsonb
);

CREATE TYPE gql.edge_value AS (
    id gql.graphid,
    graph pg_catalog.text COLLATE pg_catalog."C",
    source gql.graphid,
    target gql.graphid,
    label pg_catalog.text COLLATE pg_catalog."C",
    properties pg_catalog.jsonb
);

COMMENT ON TYPE gql.node_value IS 'Snapshot of a matched graph node';
COMMENT ON TYPE gql.edge_value IS 'Snapshot of a matched graph edge in its stored direction';

CREATE TYPE gql.path_value AS (
    nodes gql.node_value[],
    edges gql.edge_value[]
);

COMMENT ON TYPE gql.path_value IS 'Snapshot of matched nodes and edges in path traversal order';

CREATE TYPE gql.path_element AS (
    node gql.node_value,
    edge gql.edge_value
);

COMMENT ON TYPE gql.path_element IS 'One node or edge in an ordered GQL path';

CREATE TYPE gql.typed_node_value AS (
    id gql.graphid,
    graph pg_catalog.text COLLATE pg_catalog."C",
    labels pg_catalog.text[] COLLATE pg_catalog."C",
    properties gql.property_map
);

CREATE TYPE gql.typed_edge_value AS (
    id gql.graphid,
    graph pg_catalog.text COLLATE pg_catalog."C",
    source gql.graphid,
    target gql.graphid,
    label pg_catalog.text COLLATE pg_catalog."C",
    properties gql.property_map,
    directed pg_catalog.bool
);

CREATE FUNCTION gql._fixed_product(pg_catalog.bytea, pg_catalog.int4,
    pg_catalog.anyarray, pg_catalog.anycompatiblearray,
    OUT nodes pg_catalog.anyarray, OUT edges pg_catalog.anycompatiblearray,
    OUT incarnations pg_catalog.uuid[],
    OUT left_ids gql.graphid[], OUT right_ids gql.graphid[])
RETURNS SETOF pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_fixed_product'
LANGUAGE C VOLATILE PARALLEL UNSAFE;

CREATE FUNCTION gql._packed_path_ids(pg_catalog.anyarray, pg_catalog.int4[])
RETURNS gql.graphid[]
AS 'MODULE_PATHNAME', 'pg_gql_packed_path_ids'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE TYPE gql.typed_path_value AS (
    nodes gql.typed_node_value[],
    edges gql.typed_edge_value[]
);

CREATE TYPE gql.typed_path_element AS (
    node gql.typed_node_value,
    edge gql.typed_edge_value
);

CREATE FUNCTION gql._assemble_path(p_nodes gql.node_value[], p_edges gql.edge_value[],
                                   p_hops pg_catalog.int4)
RETURNS gql.path_value
LANGUAGE plpgsql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    IF cardinality(p_nodes) <> p_hops + 1 OR cardinality(p_edges) <> p_hops THEN
        RAISE EXCEPTION 'matched GQL path elements are not all visible during projection'
            USING ERRCODE = '42501';
    END IF;
    RETURN ROW(p_nodes, p_edges)::gql.path_value;
END;
$$;

CREATE FUNCTION gql._path_elements(p_path gql.path_value)
RETURNS gql.path_element[]
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
RETURN ARRAY(
    SELECT CASE WHEN step % 2 = 1
                THEN ROW(((p_path).nodes)[step / 2 + 1], NULL)::gql.path_element
                ELSE ROW(NULL, ((p_path).edges)[step / 2])::gql.path_element END
    FROM pg_catalog.generate_series(1, pg_catalog.cardinality((p_path).nodes) +
                                        pg_catalog.cardinality((p_path).edges)) AS s(step)
    ORDER BY step
);

CREATE FUNCTION gql._check_visible_elements(p_elements pg_catalog.anyarray, p_count pg_catalog.int4)
RETURNS pg_catalog.anyarray
LANGUAGE plpgsql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    IF cardinality(p_elements) <> p_count THEN
        RAISE EXCEPTION 'matched GQL elements are not all visible during projection'
            USING ERRCODE = '42501';
    END IF;
    RETURN p_elements;
END;
$$;

CREATE FUNCTION gql._assemble_path(p_nodes gql.typed_node_value[], p_edges gql.typed_edge_value[],
                                   p_hops pg_catalog.int4)
RETURNS gql.typed_path_value
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
RETURN ROW(gql._check_visible_elements(p_nodes, p_hops + 1),
           gql._check_visible_elements(p_edges, p_hops))::gql.typed_path_value;

CREATE FUNCTION gql._path_elements(p_path gql.typed_path_value)
RETURNS gql.typed_path_element[]
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
RETURN ARRAY(
    SELECT CASE WHEN step % 2 = 1
                THEN ROW(((p_path).nodes)[step / 2 + 1], NULL)::gql.typed_path_element
                ELSE ROW(NULL, ((p_path).edges)[step / 2])::gql.typed_path_element END
    FROM pg_catalog.generate_series(1, pg_catalog.cardinality((p_path).nodes) +
                                        pg_catalog.cardinality((p_path).edges)) AS s(step)
    ORDER BY step
);

CREATE FUNCTION gql.graphid_from_bigint(pg_catalog.int8)
RETURNS gql.graphid
AS 'MODULE_PATHNAME', 'pg_gql_graphid_from_bigint'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE CAST (pg_catalog.int8 AS gql.graphid)
WITH FUNCTION gql.graphid_from_bigint(pg_catalog.int8);

CREATE CAST (gql.graphid AS pg_catalog.int8) WITHOUT FUNCTION;

CREATE FUNCTION gql.graphid_eq(gql.graphid, gql.graphid)
RETURNS pg_catalog.bool
AS 'int8eq'
LANGUAGE internal IMMUTABLE STRICT LEAKPROOF PARALLEL SAFE;

CREATE FUNCTION gql.graphid_ne(gql.graphid, gql.graphid)
RETURNS pg_catalog.bool
AS 'int8ne'
LANGUAGE internal IMMUTABLE STRICT LEAKPROOF PARALLEL SAFE;

CREATE FUNCTION gql.graphid_lt(gql.graphid, gql.graphid)
RETURNS pg_catalog.bool
AS 'int8lt'
LANGUAGE internal IMMUTABLE STRICT LEAKPROOF PARALLEL SAFE;

CREATE FUNCTION gql.graphid_le(gql.graphid, gql.graphid)
RETURNS pg_catalog.bool
AS 'int8le'
LANGUAGE internal IMMUTABLE STRICT LEAKPROOF PARALLEL SAFE;

CREATE FUNCTION gql.graphid_gt(gql.graphid, gql.graphid)
RETURNS pg_catalog.bool
AS 'int8gt'
LANGUAGE internal IMMUTABLE STRICT LEAKPROOF PARALLEL SAFE;

CREATE FUNCTION gql.graphid_ge(gql.graphid, gql.graphid)
RETURNS pg_catalog.bool
AS 'int8ge'
LANGUAGE internal IMMUTABLE STRICT LEAKPROOF PARALLEL SAFE;

CREATE FUNCTION gql.graphid_cmp(gql.graphid, gql.graphid)
RETURNS pg_catalog.int4
AS 'btint8cmp'
LANGUAGE internal IMMUTABLE STRICT LEAKPROOF PARALLEL SAFE;

CREATE FUNCTION gql.graphid_sortsupport(pg_catalog.internal)
RETURNS pg_catalog.void
AS 'btint8sortsupport'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.graphid_hash(gql.graphid)
RETURNS pg_catalog.int4
AS 'hashint8'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.graphid_hash_extended(gql.graphid, pg_catalog.int8)
RETURNS pg_catalog.int8
AS 'hashint8extended'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE OPERATOR gql.= (
    LEFTARG = gql.graphid, RIGHTARG = gql.graphid,
    FUNCTION = gql.graphid_eq,
    COMMUTATOR = OPERATOR(gql.=), NEGATOR = OPERATOR(gql.<>),
    RESTRICT = pg_catalog.eqsel, JOIN = pg_catalog.eqjoinsel,
    HASHES, MERGES
);

CREATE OPERATOR gql.<> (
    LEFTARG = gql.graphid, RIGHTARG = gql.graphid,
    FUNCTION = gql.graphid_ne,
    COMMUTATOR = OPERATOR(gql.<>), NEGATOR = OPERATOR(gql.=),
    RESTRICT = pg_catalog.neqsel, JOIN = pg_catalog.neqjoinsel
);

CREATE OPERATOR gql.< (
    LEFTARG = gql.graphid, RIGHTARG = gql.graphid,
    FUNCTION = gql.graphid_lt,
    COMMUTATOR = OPERATOR(gql.>), NEGATOR = OPERATOR(gql.>=),
    RESTRICT = pg_catalog.scalarltsel, JOIN = pg_catalog.scalarltjoinsel
);

CREATE OPERATOR gql.<= (
    LEFTARG = gql.graphid, RIGHTARG = gql.graphid,
    FUNCTION = gql.graphid_le,
    COMMUTATOR = OPERATOR(gql.>=), NEGATOR = OPERATOR(gql.>),
    RESTRICT = pg_catalog.scalarlesel, JOIN = pg_catalog.scalarlejoinsel
);

CREATE OPERATOR gql.> (
    LEFTARG = gql.graphid, RIGHTARG = gql.graphid,
    FUNCTION = gql.graphid_gt,
    COMMUTATOR = OPERATOR(gql.<), NEGATOR = OPERATOR(gql.<=),
    RESTRICT = pg_catalog.scalargtsel, JOIN = pg_catalog.scalargtjoinsel
);

CREATE OPERATOR gql.>= (
    LEFTARG = gql.graphid, RIGHTARG = gql.graphid,
    FUNCTION = gql.graphid_ge,
    COMMUTATOR = OPERATOR(gql.<=), NEGATOR = OPERATOR(gql.<),
    RESTRICT = pg_catalog.scalargesel, JOIN = pg_catalog.scalargejoinsel
);

CREATE OPERATOR CLASS gql.graphid_ops
DEFAULT FOR TYPE gql.graphid USING btree AS
    OPERATOR 1 gql.<,
    OPERATOR 2 gql.<=,
    OPERATOR 3 gql.=,
    OPERATOR 4 gql.>=,
    OPERATOR 5 gql.>,
    FUNCTION 1 gql.graphid_cmp(gql.graphid, gql.graphid),
    FUNCTION 2 gql.graphid_sortsupport(pg_catalog.internal);

CREATE OPERATOR CLASS gql.graphid_ops
DEFAULT FOR TYPE gql.graphid USING hash AS
    OPERATOR 1 gql.=,
    FUNCTION 1 gql.graphid_hash(gql.graphid),
    FUNCTION 2 gql.graphid_hash_extended(gql.graphid, pg_catalog.int8);

CREATE FUNCTION gql.node_am_handler(pg_catalog.internal)
RETURNS pg_catalog.table_am_handler
AS 'MODULE_PATHNAME', 'pg_gql_node_am_handler'
LANGUAGE C STRICT;

CREATE FUNCTION gql.edge_am_handler(pg_catalog.internal)
RETURNS pg_catalog.table_am_handler
AS 'MODULE_PATHNAME', 'pg_gql_edge_am_handler'
LANGUAGE C STRICT;

CREATE ACCESS METHOD graph_node_am TYPE TABLE HANDLER gql.node_am_handler;
CREATE ACCESS METHOD graph_edge_am TYPE TABLE HANDLER gql.edge_am_handler;

CREATE FUNCTION gql._validate_native_ddl()
RETURNS event_trigger
AS 'MODULE_PATHNAME', 'pg_gql_validate_native_ddl'
LANGUAGE C
SET search_path = pg_catalog;
REVOKE ALL ON FUNCTION gql._validate_native_ddl() FROM PUBLIC;
CREATE EVENT TRIGGER gql_native_conversion ON ddl_command_start
EXECUTE FUNCTION gql._validate_native_ddl();
CREATE EVENT TRIGGER gql_native_layout ON ddl_command_end
EXECUTE FUNCTION gql._validate_native_ddl();

COMMENT ON ACCESS METHOD graph_node_am IS
    'pggql native node records; heap-compatible pages, MVCC and physical WAL';
COMMENT ON ACCESS METHOD graph_edge_am IS
    'pggql native edge records; heap-compatible pages, MVCC and physical WAL';

CREATE TYPE gql.storage_version AS ENUM ('native-v2', 'native-typed-v1', 'native-typed-v2', 'native-typed-v3');

CREATE FUNCTION gql._catalog_graph_name(pg_catalog.name, pg_catalog.oid)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_catalog_graph_name'
LANGUAGE C STABLE STRICT PARALLEL SAFE;

CREATE VIEW gql.graphs AS
SELECT gql._catalog_graph_name(n.nspname, n.oid) COLLATE pg_catalog."C" AS graph_name,
       n.nspowner::pg_catalog.regrole AS owner, n.nspname AS storage_schema
FROM pg_catalog.pg_namespace AS n
JOIN pg_catalog.pg_class AS c ON c.relnamespace = n.oid AND c.relname = '_graph'
JOIN pg_catalog.pg_attribute AS a ON a.attrelid = c.oid AND a.attname = 'format'
WHERE c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped
  AND a.atttypid = 'gql.storage_version'::pg_catalog.regtype
  AND gql._catalog_graph_name(n.nspname, n.oid) IS NOT NULL;

GRANT SELECT ON gql.graphs TO PUBLIC;

CREATE FUNCTION gql._lock_graph(pg_catalog.text, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_lock_graph'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION gql._graph_storage_version(p_graph pg_catalog.text,
    p_require_jsonb pg_catalog.bool DEFAULT false, p_request pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_graph_storage_version'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION gql._check_graph(p_graph pg_catalog.text, p_require_jsonb pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.bool
LANGUAGE sql STABLE PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
RETURN gql._graph_storage_version(p_graph, p_require_jsonb) <> 'native-v2';

CREATE FUNCTION gql._check_properties(p_properties pg_catalog.jsonb)
RETURNS pg_catalog.void
LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    IF p_properties IS NULL THEN
        RAISE EXCEPTION 'properties must not be null' USING ERRCODE = '22004';
    END IF;
    IF jsonb_typeof(p_properties) <> 'object' THEN
        RAISE EXCEPTION 'properties must be a JSON object' USING ERRCODE = '22023';
    END IF;
END;
$$;

CREATE FUNCTION gql._cast_property(pg_catalog.jsonb, pg_catalog.anyelement, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.anyelement
AS 'MODULE_PATHNAME', 'pg_gql_cast_property'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._cure_property(pg_catalog.jsonb, pg_catalog.anyelement)
RETURNS pg_catalog.anyelement
AS 'MODULE_PATHNAME', 'pg_gql_cure_property'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._set_function_operand(pg_catalog.anyelement)
RETURNS pg_catalog.anyelement
AS 'MODULE_PATHNAME', 'pg_gql_set_function_operand'
LANGUAGE C VOLATILE PARALLEL SAFE;

CREATE FUNCTION gql._set_function_operand(pg_catalog.anyelement, pg_catalog.bool)
RETURNS pg_catalog.anyelement
AS 'MODULE_PATHNAME', 'pg_gql_set_function_operand'
LANGUAGE C VOLATILE PARALLEL RESTRICTED;

CREATE FUNCTION gql._invalid_page_count(pg_catalog.int4, pg_catalog.bool)
RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME', 'pg_gql_invalid_page_count'
LANGUAGE C VOLATILE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._match_node_labels(pg_catalog.text[], pg_catalog.bytea)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_match_node_labels'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._match_edge_label(pg_catalog.text, pg_catalog.bytea)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_match_edge_label'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._multiply_exact(pg_catalog.numeric, pg_catalog.numeric)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_multiply_exact'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._divide_exact(pg_catalog.numeric, pg_catalog.numeric, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_divide_exact'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._request_exact_arithmetic(pg_catalog.numeric, pg_catalog.numeric, pg_catalog.int4)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_request_exact_arithmetic'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._request_integer_negate(pg_catalog.int4, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_request_int4_negate'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._request_integer_negate(pg_catalog.int8, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME', 'pg_gql_request_int8_negate'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._float_unary_fn(pg_catalog.float8, pg_catalog.int4,
    pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_float_unary_fn'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._float_binary_fn(pg_catalog.float8, pg_catalog.float8, pg_catalog.int4,
    pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_float_binary_fn'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._numeric_mod(pg_catalog.numeric, pg_catalog.numeric,
    pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_numeric_mod'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_scalar_exact_int(gql.property_scalar,
    pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_exact_int'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_scalar_numeric_fn(gql.property_scalar, pg_catalog.int4,
    pg_catalog.bool DEFAULT false)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_property_scalar_numeric_fn'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._unit_avg_exact(pg_catalog.numeric)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_unit_avg_exact'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._unit_avg_exact(pg_catalog.numeric, pg_catalog.int4)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_unit_avg_exact'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._bytea_trim(pg_catalog.bytea, pg_catalog.bytea, pg_catalog.int4)
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_bytea_trim'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._avg_exact_step(pg_catalog.internal, pg_catalog.numeric)
RETURNS pg_catalog.internal
AS 'MODULE_PATHNAME', 'pg_gql_avg_exact_step'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._avg_exact_step(pg_catalog.internal, pg_catalog.numeric, pg_catalog.int4)
RETURNS pg_catalog.internal
AS 'MODULE_PATHNAME', 'pg_gql_avg_exact_step'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._avg_exact_final(pg_catalog.internal)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_avg_exact_final'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE gql._avg_exact(pg_catalog.numeric) (
    SFUNC = gql._avg_exact_step,
    STYPE = pg_catalog.internal,
    FINALFUNC = gql._avg_exact_final,
    PARALLEL = SAFE
);

CREATE AGGREGATE gql._avg_exact(pg_catalog.numeric, pg_catalog.int4) (
    SFUNC = gql._avg_exact_step,
    STYPE = pg_catalog.internal,
    FINALFUNC = gql._avg_exact_final,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._request_sum_numeric_final(pg_catalog.internal)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_request_sum_final'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._request_sum_int4_final(pg_catalog.internal)
RETURNS pg_catalog.int8
AS 'MODULE_PATHNAME', 'pg_gql_request_sum_final'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE gql._request_sum_numeric(pg_catalog.numeric) (
    SFUNC = pg_catalog.numeric_avg_accum,
    STYPE = pg_catalog.internal,
    SSPACE = 128,
    FINALFUNC = gql._request_sum_numeric_final,
    COMBINEFUNC = pg_catalog.numeric_avg_combine,
    SERIALFUNC = pg_catalog.numeric_avg_serialize,
    DESERIALFUNC = pg_catalog.numeric_avg_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE gql._request_sum_int4(pg_catalog.numeric) (
    SFUNC = pg_catalog.numeric_avg_accum,
    STYPE = pg_catalog.internal,
    SSPACE = 128,
    FINALFUNC = gql._request_sum_int4_final,
    COMBINEFUNC = pg_catalog.numeric_avg_combine,
    SERIALFUNC = pg_catalog.numeric_avg_serialize,
    DESERIALFUNC = pg_catalog.numeric_avg_deserialize,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._float_to_jsonb(pg_catalog.float8)
RETURNS pg_catalog.jsonb
AS 'MODULE_PATHNAME', 'pg_gql_float_to_jsonb'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._float_to_exact_numeric(pg_catalog.float8)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_float_to_exact_numeric'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._float_sum_result(pg_catalog.numeric)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_float_sum_result'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._float_sum_result(pg_catalog.numeric, pg_catalog.bool)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_float_sum_result'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._float_avg_step(pg_catalog.internal, pg_catalog.float8)
RETURNS pg_catalog.internal
AS 'MODULE_PATHNAME', 'pg_gql_float_avg_step'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._float_avg_final(pg_catalog.internal)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_float_avg_final'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE gql._float_avg(pg_catalog.float8) (
    SFUNC = gql._float_avg_step,
    STYPE = pg_catalog.internal,
    FINALFUNC = gql._float_avg_final,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._request_float_avg_final(pg_catalog.internal)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_request_float_avg_final'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE gql._request_float_avg(pg_catalog.float8) (
    SFUNC = gql._float_avg_step,
    STYPE = pg_catalog.internal,
    FINALFUNC = gql._request_float_avg_final,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._float_exact_arithmetic(pg_catalog.float8, pg_catalog.numeric, pg_catalog.int4, pg_catalog.bool,
    pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_float_exact_arithmetic'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._request_float_arithmetic(pg_catalog.float8, pg_catalog.float8, pg_catalog.int4)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_request_float_arithmetic'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._string_concat(pg_catalog.text, pg_catalog.text, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_string_concat'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._string_normalize(pg_catalog.text, pg_catalog.text, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_string_normalize'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._string_case(pg_catalog.text, pg_catalog.bool, pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_string_case'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._string_trim(pg_catalog.text, pg_catalog.text, pg_catalog.int4,
    pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_string_trim'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._string_slice(pg_catalog.text, pg_catalog.numeric, pg_catalog.bool)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_string_slice'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._string_slice(pg_catalog.text, pg_catalog.numeric, pg_catalog.bool, pg_catalog.bool)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_string_slice'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._compare_ordered_scalars(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_ordered_scalars'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_ordered_scalars(pg_catalog.jsonb, pg_catalog.jsonb, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_ordered_scalars'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._equal_scalars(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_equal_scalars'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._equal_scalars(pg_catalog.jsonb, pg_catalog.jsonb, pg_catalog.bool)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_equal_scalars'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._sort_scalars(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_sort_scalars'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._sort_scalars_lt(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._sort_scalars($1, $2) OPERATOR(pg_catalog.<) 0;

CREATE FUNCTION gql._sort_scalars_gt(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._sort_scalars($1, $2) OPERATOR(pg_catalog.>) 0;

CREATE OPERATOR gql.<^ (
    FUNCTION = gql._sort_scalars_lt, LEFTARG = pg_catalog.jsonb, RIGHTARG = pg_catalog.jsonb
);
CREATE OPERATOR gql.>^ (
    FUNCTION = gql._sort_scalars_gt, LEFTARG = pg_catalog.jsonb, RIGHTARG = pg_catalog.jsonb
);

CREATE OPERATOR FAMILY gql._scalar_sort USING btree;
ALTER OPERATOR FAMILY gql._scalar_sort USING btree ADD
    OPERATOR 1 gql.<^ (pg_catalog.jsonb, pg_catalog.jsonb),
    OPERATOR 3 pg_catalog.= (pg_catalog.jsonb, pg_catalog.jsonb),
    OPERATOR 5 gql.>^ (pg_catalog.jsonb, pg_catalog.jsonb),
    FUNCTION 1 gql._sort_scalars(pg_catalog.jsonb, pg_catalog.jsonb);

CREATE FUNCTION gql._sort_scalars_lt(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._compare_open_property($1, $2) OPERATOR(pg_catalog.<) 0;

CREATE FUNCTION gql._sort_scalars_gt(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._compare_open_property($1, $2) OPERATOR(pg_catalog.>) 0;

CREATE FUNCTION gql._sort_scalars_eq(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._compare_open_property($1, $2) OPERATOR(pg_catalog.=) 0;

CREATE OPERATOR gql.<^ (
    FUNCTION = gql._sort_scalars_lt, LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar
);
CREATE OPERATOR gql.>^ (
    FUNCTION = gql._sort_scalars_gt, LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar
);
CREATE OPERATOR gql.=^ (
    FUNCTION = gql._sort_scalars_eq, LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar
);

ALTER OPERATOR FAMILY gql._scalar_sort USING btree ADD
    OPERATOR 1 gql.<^ (gql.property_scalar, gql.property_scalar),
    OPERATOR 3 gql.=^ (gql.property_scalar, gql.property_scalar),
    OPERATOR 5 gql.>^ (gql.property_scalar, gql.property_scalar),
    FUNCTION 1 gql._compare_open_property(gql.property_scalar, gql.property_scalar);

-- A btree comparator has no diagnostic argument; select the family in the request plan.
CREATE FUNCTION gql._request_sort_scalars(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_request_sort_scalars'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._request_sort_scalars(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_request_sort_property_scalars'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._request_sort_scalars_lt(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._request_sort_scalars($1, $2) OPERATOR(pg_catalog.<) 0;

CREATE FUNCTION gql._request_sort_scalars_gt(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._request_sort_scalars($1, $2) OPERATOR(pg_catalog.>) 0;

CREATE FUNCTION gql._request_sort_scalars_lt(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._request_sort_scalars($1, $2) OPERATOR(pg_catalog.<) 0;

CREATE FUNCTION gql._request_sort_scalars_gt(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._request_sort_scalars($1, $2) OPERATOR(pg_catalog.>) 0;

CREATE FUNCTION gql._request_sort_scalars_eq(gql.property_scalar, gql.property_scalar)
RETURNS pg_catalog.bool LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN gql._request_sort_scalars($1, $2) OPERATOR(pg_catalog.=) 0;

CREATE OPERATOR gql.<^! (
    FUNCTION = gql._request_sort_scalars_lt, LEFTARG = pg_catalog.jsonb, RIGHTARG = pg_catalog.jsonb
);
CREATE OPERATOR gql.>^! (
    FUNCTION = gql._request_sort_scalars_gt, LEFTARG = pg_catalog.jsonb, RIGHTARG = pg_catalog.jsonb
);
CREATE OPERATOR gql.<^! (
    FUNCTION = gql._request_sort_scalars_lt, LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar
);
CREATE OPERATOR gql.>^! (
    FUNCTION = gql._request_sort_scalars_gt, LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar
);
CREATE OPERATOR gql.=^! (
    FUNCTION = gql._request_sort_scalars_eq, LEFTARG = gql.property_scalar, RIGHTARG = gql.property_scalar
);

CREATE OPERATOR FAMILY gql._request_scalar_sort USING btree;
ALTER OPERATOR FAMILY gql._request_scalar_sort USING btree ADD
    OPERATOR 1 gql.<^! (pg_catalog.jsonb, pg_catalog.jsonb),
    OPERATOR 3 pg_catalog.= (pg_catalog.jsonb, pg_catalog.jsonb),
    OPERATOR 5 gql.>^! (pg_catalog.jsonb, pg_catalog.jsonb),
    FUNCTION 1 gql._request_sort_scalars(pg_catalog.jsonb, pg_catalog.jsonb),
    OPERATOR 1 gql.<^! (gql.property_scalar, gql.property_scalar),
    OPERATOR 3 gql.=^! (gql.property_scalar, gql.property_scalar),
    OPERATOR 5 gql.>^! (gql.property_scalar, gql.property_scalar),
    FUNCTION 1 gql._request_sort_scalars(gql.property_scalar, gql.property_scalar);

CREATE FUNCTION gql._distinct_scalar_domain_trans(pg_catalog.int4, pg_catalog.jsonb)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_distinct_scalar_domain_trans'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._distinct_scalar_domain_trans(pg_catalog.int4, gql.property_scalar)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_distinct_scalar_domain_trans'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE gql._distinct_scalar_domain(pg_catalog.jsonb) (
    SFUNC = gql._distinct_scalar_domain_trans,
    STYPE = pg_catalog.int4,
    INITCOND = '0',
    PARALLEL = SAFE
);

CREATE AGGREGATE gql._distinct_scalar_domain(gql.property_scalar) (
    SFUNC = gql._distinct_scalar_domain_trans,
    STYPE = pg_catalog.int4,
    INITCOND = '0',
    PARALLEL = SAFE
);

CREATE FUNCTION gql._distinct_scalar_domain_trans(pg_catalog.int4, pg_catalog.jsonb, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_distinct_scalar_domain_trans'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._distinct_scalar_domain_trans(pg_catalog.int4, gql.property_scalar, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_distinct_scalar_domain_trans'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE gql._distinct_scalar_domain(pg_catalog.jsonb, pg_catalog.bool) (
    SFUNC = gql._distinct_scalar_domain_trans,
    STYPE = pg_catalog.int4,
    INITCOND = '0',
    PARALLEL = SAFE
);

CREATE AGGREGATE gql._distinct_scalar_domain(gql.property_scalar, pg_catalog.bool) (
    SFUNC = gql._distinct_scalar_domain_trans,
    STYPE = pg_catalog.int4,
    INITCOND = '0',
    PARALLEL = SAFE
);

CREATE FUNCTION gql._min_scalar_trans(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.jsonb
AS 'MODULE_PATHNAME', 'pg_gql_min_scalar_trans'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._max_scalar_trans(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.jsonb
AS 'MODULE_PATHNAME', 'pg_gql_max_scalar_trans'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE gql._min_scalar(pg_catalog.jsonb) (
    SFUNC = gql._min_scalar_trans,
    STYPE = pg_catalog.jsonb,
    COMBINEFUNC = gql._min_scalar_trans,
    PARALLEL = SAFE
);

CREATE AGGREGATE gql._max_scalar(pg_catalog.jsonb) (
    SFUNC = gql._max_scalar_trans,
    STYPE = pg_catalog.jsonb,
    COMBINEFUNC = gql._max_scalar_trans,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._min_scalar_trans(gql.property_scalar, gql.property_scalar)
RETURNS gql.property_scalar LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN CASE WHEN gql._compare_open_property($1, $2) OPERATOR(pg_catalog.<=) 0 THEN $1 ELSE $2 END;

CREATE FUNCTION gql._max_scalar_trans(gql.property_scalar, gql.property_scalar)
RETURNS gql.property_scalar LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN CASE WHEN gql._compare_open_property($1, $2) OPERATOR(pg_catalog.>=) 0 THEN $1 ELSE $2 END;

CREATE AGGREGATE gql._min_scalar(gql.property_scalar) (
    SFUNC = gql._min_scalar_trans,
    STYPE = gql.property_scalar,
    COMBINEFUNC = gql._min_scalar_trans,
    PARALLEL = SAFE
);

CREATE AGGREGATE gql._max_scalar(gql.property_scalar) (
    SFUNC = gql._max_scalar_trans,
    STYPE = gql.property_scalar,
    COMBINEFUNC = gql._max_scalar_trans,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._request_min_scalar_trans(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.jsonb
AS 'MODULE_PATHNAME', 'pg_gql_request_min_scalar_trans'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._request_max_scalar_trans(pg_catalog.jsonb, pg_catalog.jsonb)
RETURNS pg_catalog.jsonb
AS 'MODULE_PATHNAME', 'pg_gql_request_max_scalar_trans'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE gql._request_min_scalar(pg_catalog.jsonb) (
    SFUNC = gql._request_min_scalar_trans,
    STYPE = pg_catalog.jsonb,
    COMBINEFUNC = gql._request_min_scalar_trans,
    PARALLEL = SAFE
);

CREATE AGGREGATE gql._request_max_scalar(pg_catalog.jsonb) (
    SFUNC = gql._request_max_scalar_trans,
    STYPE = pg_catalog.jsonb,
    COMBINEFUNC = gql._request_max_scalar_trans,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._request_min_scalar_trans(gql.property_scalar, gql.property_scalar)
RETURNS gql.property_scalar LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN CASE WHEN gql._request_sort_scalars($1, $2) OPERATOR(pg_catalog.<=) 0 THEN $1 ELSE $2 END;

CREATE FUNCTION gql._request_max_scalar_trans(gql.property_scalar, gql.property_scalar)
RETURNS gql.property_scalar LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN CASE WHEN gql._request_sort_scalars($1, $2) OPERATOR(pg_catalog.>=) 0 THEN $1 ELSE $2 END;

CREATE AGGREGATE gql._request_min_scalar(gql.property_scalar) (
    SFUNC = gql._request_min_scalar_trans,
    STYPE = gql.property_scalar,
    COMBINEFUNC = gql._request_min_scalar_trans,
    PARALLEL = SAFE
);

CREATE AGGREGATE gql._request_max_scalar(gql.property_scalar) (
    SFUNC = gql._request_max_scalar_trans,
    STYPE = gql.property_scalar,
    COMBINEFUNC = gql._request_max_scalar_trans,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._compare_float_scalar(pg_catalog.float8, pg_catalog.jsonb)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_float_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._compare_float_scalar(pg_catalog.float8, pg_catalog.jsonb, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_float_scalar'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._compare_float_scalar(pg_catalog.float8, pg_catalog.float8, pg_catalog.bool)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_compare_float_scalar'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._percentile(pg_catalog.float8[], pg_catalog.float8, pg_catalog.bool)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_percentile'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql.property_satisfies(
    p_value pg_catalog.jsonb,
    p_type pg_catalog.regtype,
    p_required pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_property_satisfies'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

COMMENT ON FUNCTION gql.property_satisfies(pg_catalog.jsonb, pg_catalog.regtype, pg_catalog.bool) IS
    'Validate a JSONB property with strict GQL scalar rules; missing or JSON null passes only if optional';

CREATE FUNCTION gql._valid_node_labels(pg_catalog.text[])
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_valid_node_labels'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._valid_node_labels(pg_catalog.text[], pg_catalog.bool)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_valid_node_labels'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._valid_typed_label(pg_catalog.text)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_valid_typed_label'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._sort_node_labels()
RETURNS pg_catalog.trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    IF cardinality(NEW.labels) > 1 AND gql._valid_node_labels(NEW.labels) THEN
        NEW.labels := array_sort(NEW.labels COLLATE pg_catalog."C");
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION gql._query_support(pg_catalog.internal)
RETURNS pg_catalog.internal
AS 'MODULE_PATHNAME', 'pg_gql_query_support'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.query(
    p_graph pg_catalog.text,
    p_query pg_catalog.text,
    p_parameters pg_catalog.jsonb DEFAULT '{}'::pg_catalog.jsonb,
    p_max_rows pg_catalog.int4 DEFAULT 100000,
    p_max_states pg_catalog.int4 DEFAULT 100000)
RETURNS SETOF pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_query'
LANGUAGE C STABLE PARALLEL SAFE
SUPPORT gql._query_support
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.query(pg_catalog.text, pg_catalog.text, pg_catalog.jsonb, pg_catalog.int4, pg_catalog.int4) IS
    'Read-only GQL with explicit typed result columns; NULL p_graph leaves the working graph unset; p_max_states caps the chosen quantified-path strategy, not a plan-independent prefix count';

CREATE TYPE gql.parameter AS (
    name pg_catalog.text,
    value gql.property_scalar
);

CREATE FUNCTION gql.query_typed(
    p_graph pg_catalog.text,
    p_query pg_catalog.text,
    p_parameters gql.parameter[],
    p_max_rows pg_catalog.int4 DEFAULT 100000,
    p_max_states pg_catalog.int4 DEFAULT 100000)
RETURNS SETOF pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_query_typed'
LANGUAGE C STABLE PARALLEL SAFE
SUPPORT gql._query_support
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.query_typed(pg_catalog.text, pg_catalog.text, gql.parameter[], pg_catalog.int4, pg_catalog.int4) IS
    'Read-only GQL with lossless named scalar parameters and explicit SQL result columns';

CREATE FUNCTION gql.request(
    p_query pg_catalog.text,
    p_parameters gql.parameter[] DEFAULT ARRAY[]::gql.parameter[],
    p_max_rows pg_catalog.int4 DEFAULT 100000,
    p_max_states pg_catalog.int4 DEFAULT 100000)
RETURNS SETOF pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_request'
LANGUAGE C VOLATILE PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.request(pg_catalog.text, gql.parameter[], pg_catalog.int4, pg_catalog.int4) IS
    'GQL read or graph catalog request with lossless parameters and a final PostgreSQL completion notice';

CREATE FUNCTION gql.session_time_zone_displacement()
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_session_time_zone_displacement'
LANGUAGE C VOLATILE PARALLEL UNSAFE;

COMMENT ON FUNCTION gql.session_time_zone_displacement() IS
    'GQL session time zone displacement, or NULL if the current authorization has no GQL session';

CREATE FUNCTION gql.flag(p_statement pg_catalog.text)
RETURNS TABLE (feature_id pg_catalog.text, character_position pg_catalog.int4)
AS 'MODULE_PATHNAME', 'pg_gql_flag'
LANGUAGE C STABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.flag(pg_catalog.text) IS
    'Parse GQL without executing it and report recognized extensions, optional features, and processing alternatives';

CREATE FUNCTION gql.execute(
    p_graph pg_catalog.text,
    p_query pg_catalog.text,
    p_parameters pg_catalog.jsonb DEFAULT '{}'::pg_catalog.jsonb,
    p_max_rows pg_catalog.int4 DEFAULT 100000,
    p_max_mutations pg_catalog.int4 DEFAULT 100000)
RETURNS SETOF pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_execute'
LANGUAGE C VOLATILE PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.execute(pg_catalog.text, pg_catalog.text, pg_catalog.jsonb, pg_catalog.int4, pg_catalog.int4) IS
    'Experimental invoker INSERT/SET/REMOVE/DELETE with typed RETURN and independent output/affected-entity bounds';

CREATE FUNCTION gql.execute(
    p_graph pg_catalog.text,
    p_query pg_catalog.text,
    p_parameters pg_catalog.jsonb,
    p_max_rows pg_catalog.int4,
    p_max_mutations pg_catalog.int4,
    p_max_bindings pg_catalog.int4)
RETURNS SETOF pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_execute'
LANGUAGE C VOLATILE PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.execute(pg_catalog.text, pg_catalog.text, pg_catalog.jsonb, pg_catalog.int4, pg_catalog.int4, pg_catalog.int4) IS
    'Experimental invoker INSERT with an explicit input-binding bound in addition to output and affected-entity bounds';

CREATE FUNCTION gql.execute(
    p_graph pg_catalog.text,
    p_query pg_catalog.text,
    p_parameters pg_catalog.jsonb,
    p_max_rows pg_catalog.int4,
    p_max_mutations pg_catalog.int4,
    p_max_bindings pg_catalog.int4,
    p_max_states pg_catalog.int4)
RETURNS SETOF pg_catalog.record
AS 'MODULE_PATHNAME', 'pg_gql_execute'
LANGUAGE C VOLATILE PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.execute(pg_catalog.text, pg_catalog.text, pg_catalog.jsonb, pg_catalog.int4, pg_catalog.int4, pg_catalog.int4, pg_catalog.int4) IS
    'Experimental invoker INSERT/SET/REMOVE/DELETE from a bounded quantified MATCH with an explicit path-state bound; p_max_bindings must be 1 for non-INSERT and does not limit their targets';

CREATE DOMAIN gql._graph_type_definition AS pg_catalog.text;

CREATE FUNCTION gql.execute_ddl(p_statement pg_catalog.text)
RETURNS pg_catalog.void
AS 'MODULE_PATHNAME', 'pg_gql_execute_ddl'
LANGUAGE C VOLATILE PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.execute_ddl(pg_catalog.text) IS
    'Experimental invoker CREATE/DROP GRAPH and CREATE/DROP GRAPH TYPE';

CREATE FUNCTION gql._immutable_entity()
RETURNS pg_catalog.trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, gql, pg_temp
AS $$
BEGIN
    IF NEW.id IS DISTINCT FROM OLD.id THEN
        RAISE EXCEPTION 'graph entity identity is immutable' USING ERRCODE = '0A000';
    END IF;
    IF TG_ARGV[1] = 'incarnation' THEN
        IF NEW._incarnation IS DISTINCT FROM OLD._incarnation THEN
            RAISE EXCEPTION 'graph entity incarnation is immutable' USING ERRCODE = '0A000';
        END IF;
    END IF;
    IF TG_ARGV[0] = 'edge' THEN
        IF ROW(NEW.source, NEW.target) IS DISTINCT FROM ROW(OLD.source, OLD.target) THEN
            RAISE EXCEPTION 'graph edge endpoints are immutable' USING ERRCODE = '0A000';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION gql._protect_ids()
RETURNS pg_catalog.trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    RAISE EXCEPTION 'allocated graph IDs cannot be changed or deleted'
        USING ERRCODE = '0A000';
END;
$$;

CREATE FUNCTION gql._reservation_token()
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_reservation_token'
LANGUAGE C VOLATILE;

CREATE FUNCTION gql._is_current_reservation(pg_catalog.bytea)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_is_current_reservation'
LANGUAGE C STABLE STRICT;

CREATE FUNCTION gql._fresh_id()
RETURNS pg_catalog.trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    fresh boolean;
BEGIN
    EXECUTE format(
        'SELECT gql._is_current_reservation(reservation) FROM %I._ids WHERE id = $1 AND kind = $2',
        TG_TABLE_SCHEMA) INTO fresh USING NEW.id, TG_ARGV[0];
    IF fresh IS NOT TRUE THEN
        RAISE EXCEPTION 'graph ID must be reserved for this entity kind in the inserting transaction'
            USING ERRCODE = '23505';
    END IF;
    IF TG_ARGV[1] = 'incarnation' THEN
        NEW._incarnation := pg_catalog.gen_random_uuid();
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION gql._reject_truncate()
RETURNS pg_catalog.trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    RAISE EXCEPTION 'TRUNCATE is not supported for managed graph relations'
        USING ERRCODE = '0A000', HINT = 'Delete entities or drop the graph explicitly.';
END;
$$;

CREATE FUNCTION gql._use_adjacency(pg_catalog.text)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_use_adjacency'
LANGUAGE C STABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._pack_adjacency(gql.graphid[], gql.graphid[])
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_pack_adjacency'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._unpack_adjacency(pg_catalog.bytea)
RETURNS TABLE (edge_id gql.graphid, neighbor_id gql.graphid)
AS 'MODULE_PATHNAME', 'pg_gql_unpack_adjacency'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE ROWS 256;

CREATE FUNCTION gql._lock_endpoints(
    p_graph pg_catalog.text, p_source gql.graphid, p_target gql.graphid
)
RETURNS pg_catalog.void
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    locked_nodes bigint;
BEGIN
    EXECUTE format(
        'SELECT id FROM %I.nodes WHERE id = $1 OR id = $2 ORDER BY id FOR KEY SHARE',
        p_graph) USING p_source, p_target;
    GET DIAGNOSTICS locked_nodes = ROW_COUNT;
    IF locked_nodes <> (CASE WHEN p_source = p_target THEN 1 ELSE 2 END) THEN
        RAISE EXCEPTION 'edge endpoints must be visible nodes in the selected graph'
            USING ERRCODE = '23503';
    END IF;
END;
$$;

CREATE FUNCTION gql._visible_endpoints()
RETURNS pg_catalog.trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, gql, pg_temp
AS $$
BEGIN
    PERFORM gql._lock_endpoints(TG_TABLE_SCHEMA, NEW.source, NEW.target);
    RETURN NEW;
END;
$$;

CREATE FUNCTION gql._lock_graph_ddl(pg_catalog.text)
RETURNS pg_catalog.void
AS 'MODULE_PATHNAME', 'pg_gql_lock_graph_ddl'
LANGUAGE C STRICT VOLATILE PARALLEL UNSAFE;

CREATE FUNCTION gql._prepare_graph_storage(pg_catalog.text, pg_catalog.text, pg_catalog.bool,
    pg_catalog.bool DEFAULT false)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME', 'pg_gql_prepare_graph_storage'
LANGUAGE C STRICT VOLATILE PARALLEL UNSAFE;

CREATE FUNCTION gql._check_graph_catalog_name(pg_catalog.text, pg_catalog.bool)
RETURNS pg_catalog.void
AS 'MODULE_PATHNAME', 'pg_gql_check_graph_catalog_name'
LANGUAGE C STRICT VOLATILE PARALLEL UNSAFE;

CREATE FUNCTION gql._create_graph_storage(
    p_graph pg_catalog.text, p_logical_graph pg_catalog.text,
    p_format gql.storage_version DEFAULT 'native-v2',
    p_catalog_create pg_catalog.bool DEFAULT false,
    p_request pg_catalog.bool DEFAULT false
)
RETURNS pg_catalog.void
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    logical_name_marker text;
    property_column text;
    node_label_check text := 'gql._valid_node_labels(labels)';
    edge_label_check text := 'label <> ''''';
    edge_direction_column text := '';
    incarnation_column text := '';
    incarnation_trigger_column text := '';
    incarnation_trigger_arg text := '';
BEGIN
    IF NOT pg_catalog.has_function_privilege('gql.create_graph(pg_catalog.text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'permission denied for function create_graph' USING ERRCODE = '42501';
    END IF;
    IF p_graph IS NULL OR p_logical_graph IS NULL THEN
        RAISE EXCEPTION 'graph name must not be null' USING ERRCODE = '22004';
    END IF;
    IF octet_length(p_graph) = 0 OR
       octet_length(p_graph) > current_setting('max_identifier_length')::integer THEN
        RAISE EXCEPTION 'invalid graph name length' USING ERRCODE = '22023';
    END IF;
    IF p_format IS NULL THEN
        RAISE EXCEPTION 'graph storage version must not be null' USING ERRCODE = '22004';
    END IF;
    IF p_catalog_create IS NULL THEN
        RAISE EXCEPTION 'catalog create flag must not be null' USING ERRCODE = '22004';
    END IF;
    IF p_request IS NULL THEN
        RAISE EXCEPTION 'catalog request flag must not be null' USING ERRCODE = '22004';
    END IF;
    CASE p_format
        WHEN 'native-v2' THEN
            property_column := 'jsonb NOT NULL DEFAULT jsonb_build_object()
                CHECK (jsonb_typeof(properties) = ''object'')';
        WHEN 'native-typed-v1', 'native-typed-v2', 'native-typed-v3' THEN
            IF getdatabaseencoding() <> 'UTF8' THEN
                RAISE EXCEPTION 'typed open graphs require a UTF-8 database' USING ERRCODE = '0A000';
            END IF;
            property_column := 'gql.property_map NOT NULL
                DEFAULT gql.pack_property_map(ARRAY[]::text[], ARRAY[]::gql.property_scalar[])
                CHECK (gql._property_map_cardinality(properties) <= 65536)';
            node_label_check := 'gql._valid_node_labels(labels, true)';
            edge_label_check := 'gql._valid_typed_label(label)';
            IF p_format IN ('native-typed-v2', 'native-typed-v3') THEN
                edge_direction_column := 'directed boolean NOT NULL DEFAULT true,';
            END IF;
            IF p_format = 'native-typed-v3' THEN
                incarnation_column := '_incarnation uuid NOT NULL,';
                incarnation_trigger_column := ', _incarnation';
                incarnation_trigger_arg := ', ''incarnation''';
            END IF;
    END CASE;

    logical_name_marker := gql._prepare_graph_storage(p_graph, p_logical_graph, p_catalog_create, p_request);
    EXECUTE format($ddl$
        CREATE SCHEMA %1$I;
        CREATE SEQUENCE %1$I.id_seq AS bigint MINVALUE 1 NO CYCLE CACHE 1;
        CREATE TABLE %1$I._graph (
            format gql.storage_version PRIMARY KEY DEFAULT %3$L,
            generation bigint NOT NULL DEFAULT 0 CHECK (generation >= 0)
        ) USING heap;
        INSERT INTO %1$I._graph DEFAULT VALUES;
        -- Analyzed while tiny, this append-only registry can get a cached
        -- sequential foreign-key check that stays expensive as it grows.
        CREATE TABLE %1$I._ids (
            id gql.graphid PRIMARY KEY
                DEFAULT pg_catalog.nextval(%2$L::pg_catalog.regclass)::gql.graphid,
            kind text NOT NULL CHECK (kind IN ('n', 'e')),
            reservation bytea NOT NULL DEFAULT gql._reservation_token()
                CHECK (octet_length(reservation) = 16),
            UNIQUE (id, kind)
        ) USING heap WITH (autovacuum_analyze_threshold = 1000);
        ALTER SEQUENCE %1$I.id_seq OWNED BY %1$I._ids.id;
        ALTER TABLE %1$I._ids ENABLE ROW LEVEL SECURITY;
        CREATE POLICY fresh_reservations ON %1$I._ids FOR SELECT
            USING (gql._is_current_reservation(reservation));
        CREATE POLICY reserve_id ON %1$I._ids FOR INSERT WITH CHECK (true);
        CREATE TABLE %1$I.nodes (
            id gql.graphid PRIMARY KEY,
            properties %4$s,
            labels text[] COLLATE pg_catalog."C" NOT NULL DEFAULT '{}'::text[]
                CHECK (%5$s),
            kind text GENERATED ALWAYS AS ('n'::text) STORED,
            %8$s
            FOREIGN KEY (id, kind) REFERENCES %1$I._ids (id, kind)
                ON UPDATE RESTRICT ON DELETE RESTRICT
        ) USING graph_node_am;
        CREATE TABLE %1$I.edges (
            id gql.graphid PRIMARY KEY,
            source gql.graphid NOT NULL,
            target gql.graphid NOT NULL,
            label text NOT NULL CHECK (%6$s),
            properties %4$s,
            kind text GENERATED ALWAYS AS ('e'::text) STORED,
            %7$s
            %8$s
            FOREIGN KEY (id, kind) REFERENCES %1$I._ids (id, kind)
                ON UPDATE RESTRICT ON DELETE RESTRICT,
            CONSTRAINT edge_source FOREIGN KEY (source) REFERENCES %1$I.nodes (id)
                ON UPDATE RESTRICT ON DELETE RESTRICT,
            CONSTRAINT edge_target FOREIGN KEY (target) REFERENCES %1$I.nodes (id)
                ON UPDATE RESTRICT ON DELETE RESTRICT
        ) USING graph_edge_am;
        CREATE INDEX outgoing ON %1$I.edges (source, id) INCLUDE (target);
        CREATE INDEX incoming ON %1$I.edges (target, id) INCLUDE (source);
        CREATE TABLE %1$I._adj_base (
            node_id gql.graphid NOT NULL,
            incoming boolean NOT NULL,
            upper_id gql.graphid NOT NULL,
            generation bigint NOT NULL CHECK (generation > 0),
            payload bytea NOT NULL,
            PRIMARY KEY (node_id, incoming, upper_id)
        ) USING heap;
        CREATE TABLE %1$I._adj_delta (
            node_id gql.graphid NOT NULL,
            incoming boolean NOT NULL,
            edge_id gql.graphid NOT NULL,
            neighbor_id gql.graphid NOT NULL,
            present boolean NOT NULL,
            PRIMARY KEY (node_id, incoming, edge_id)
        ) USING heap;
        ALTER TABLE %1$I._adj_base ENABLE ROW LEVEL SECURITY;
        ALTER TABLE %1$I._adj_delta ENABLE ROW LEVEL SECURITY;
        CREATE FUNCTION %1$I._record_adjacency()
        RETURNS trigger
        LANGUAGE plpgsql SECURITY DEFINER
        SET search_path = pg_catalog, gql, pg_temp
        AS $trigger$
        DECLARE
            edge_id gql.graphid;
            source_id gql.graphid;
            target_id gql.graphid;
        BEGIN
            IF TG_TABLE_NAME <> 'edges' OR
               (SELECT nspowner FROM pg_catalog.pg_namespace
                WHERE nspname = TG_TABLE_SCHEMA) <> current_user::pg_catalog.regrole THEN
                RAISE EXCEPTION 'adjacency maintenance requires its graph owner'
                    USING ERRCODE = '42501';
            END IF;
            IF TG_OP = 'INSERT' THEN
                edge_id := NEW.id;
                source_id := NEW.source;
                target_id := NEW.target;
            ELSE
                edge_id := OLD.id;
                source_id := OLD.source;
                target_id := OLD.target;
            END IF;
            EXECUTE pg_catalog.format(
                'INSERT INTO %%I._adj_delta
                    (node_id, incoming, edge_id, neighbor_id, present)
                 VALUES ($1, false, $3, $2, $4), ($2, true, $3, $1, $4)
                 ON CONFLICT (node_id, incoming, edge_id)
                 DO UPDATE SET neighbor_id = excluded.neighbor_id,
                               present = excluded.present', TG_TABLE_SCHEMA)
                USING source_id, target_id, edge_id, TG_OP = 'INSERT';
            RETURN NULL;
        END;
        $trigger$;
        REVOKE ALL ON FUNCTION %1$I._record_adjacency() FROM PUBLIC;
        CREATE TRIGGER node_identity BEFORE UPDATE OF id%9$s ON %1$I.nodes
            FOR EACH ROW EXECUTE FUNCTION gql._immutable_entity('node'%10$s);
        CREATE TRIGGER edge_identity BEFORE UPDATE OF id, source, target%9$s ON %1$I.edges
            FOR EACH ROW EXECUTE FUNCTION gql._immutable_entity('edge'%10$s);
        CREATE TRIGGER node_fresh_id BEFORE INSERT ON %1$I.nodes
            FOR EACH ROW EXECUTE FUNCTION gql._fresh_id('n'%10$s);
        CREATE TRIGGER edge_fresh_id BEFORE INSERT ON %1$I.edges
            FOR EACH ROW EXECUTE FUNCTION gql._fresh_id('e'%10$s);
        CREATE TRIGGER edge_endpoints BEFORE INSERT ON %1$I.edges
            FOR EACH ROW EXECUTE FUNCTION gql._visible_endpoints();
        CREATE TRIGGER edge_adjacency AFTER INSERT OR DELETE ON %1$I.edges
            FOR EACH ROW EXECUTE FUNCTION %1$I._record_adjacency();
        CREATE TRIGGER protect_ids BEFORE UPDATE OR DELETE ON %1$I._ids
            FOR EACH ROW EXECUTE FUNCTION gql._protect_ids();
        CREATE TRIGGER no_truncate BEFORE TRUNCATE ON %1$I._graph
            FOR EACH STATEMENT EXECUTE FUNCTION gql._reject_truncate();
        CREATE TRIGGER no_truncate BEFORE TRUNCATE ON %1$I._ids
            FOR EACH STATEMENT EXECUTE FUNCTION gql._reject_truncate();
        CREATE TRIGGER no_truncate BEFORE TRUNCATE ON %1$I.nodes
            FOR EACH STATEMENT EXECUTE FUNCTION gql._reject_truncate();
        CREATE TRIGGER no_truncate BEFORE TRUNCATE ON %1$I.edges
            FOR EACH STATEMENT EXECUTE FUNCTION gql._reject_truncate();
        CREATE TRIGGER no_truncate BEFORE TRUNCATE ON %1$I._adj_base
            FOR EACH STATEMENT EXECUTE FUNCTION gql._reject_truncate();
        CREATE TRIGGER no_truncate BEFORE TRUNCATE ON %1$I._adj_delta
            FOR EACH STATEMENT EXECUTE FUNCTION gql._reject_truncate();
    $ddl$, p_graph, format('%I.id_seq', p_graph), p_format, property_column,
           node_label_check, edge_label_check, edge_direction_column, incarnation_column,
           incarnation_trigger_column, incarnation_trigger_arg);
    IF logical_name_marker IS NOT NULL THEN
        EXECUTE format('COMMENT ON COLUMN %I._graph.format IS %L', p_graph, logical_name_marker);
    END IF;
    -- DDL event triggers can run a nested graph-type creation under the same lock.
    PERFORM gql._check_graph_catalog_name(p_logical_graph, p_request);
END;
$$;

CREATE FUNCTION gql.create_graph(p_graph pg_catalog.text)
RETURNS pg_catalog.void
LANGUAGE sql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$ SELECT gql._create_graph_storage(p_graph, p_graph) $$;

CREATE FUNCTION gql.drop_graph(p_graph pg_catalog.text)
RETURNS pg_catalog.void
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
BEGIN
    PERFORM gql._lock_graph_ddl(p_graph);
    PERFORM gql._check_graph(p_graph);
    EXECUTE format('DROP SCHEMA %I CASCADE', p_graph);
END;
$$;

COMMENT ON FUNCTION gql.drop_graph(pg_catalog.text) IS
    'Drop a graph schema and ALL contained objects and dependents; requires schema ownership';

CREATE FUNCTION gql.create_node(
    p_graph pg_catalog.text,
    p_properties pg_catalog.jsonb DEFAULT pg_catalog.jsonb_build_object()
)
RETURNS gql.graphid
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    new_id gql.graphid;
BEGIN
    PERFORM gql._check_graph(p_graph, true);
    PERFORM gql._check_properties(p_properties);
    EXECUTE format('INSERT INTO %I._ids (kind) VALUES (''n'') RETURNING id', p_graph)
        INTO new_id;
    EXECUTE format('INSERT INTO %I.nodes (id, properties) VALUES ($1, $2)', p_graph)
        USING new_id, p_properties;
    RETURN new_id;
END;
$$;

CREATE FUNCTION gql.create_edge(
    p_graph pg_catalog.text,
    p_source gql.graphid,
    p_target gql.graphid,
    p_label pg_catalog.text,
    p_properties pg_catalog.jsonb DEFAULT pg_catalog.jsonb_build_object()
)
RETURNS gql.graphid
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    new_id gql.graphid;
BEGIN
    PERFORM gql._check_graph(p_graph, true);
    PERFORM gql._check_properties(p_properties);
    IF p_source IS NULL OR p_target IS NULL OR p_label IS NULL THEN
        RAISE EXCEPTION 'edge endpoints and label must not be null' USING ERRCODE = '22004';
    END IF;
    IF p_label = '' THEN
        RAISE EXCEPTION 'edge label must not be empty' USING ERRCODE = '22023';
    END IF;

    PERFORM gql._lock_endpoints(p_graph, p_source, p_target);
    EXECUTE format('INSERT INTO %I._ids (kind) VALUES (''e'') RETURNING id', p_graph)
        INTO new_id;
    EXECUTE format(
        'INSERT INTO %I.edges (id, source, target, label, properties)
         VALUES ($1, $2, $3, $4, $5)', p_graph)
        USING new_id, p_source, p_target, p_label, p_properties;
    RETURN new_id;
END;
$$;

CREATE FUNCTION gql.delete_node(p_graph pg_catalog.text, p_id gql.graphid)
RETURNS pg_catalog.bool
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    affected bigint;
BEGIN
    PERFORM gql._check_graph(p_graph);
    IF p_id IS NULL THEN
        RAISE EXCEPTION 'node ID must not be null' USING ERRCODE = '22004';
    END IF;
    EXECUTE format('DELETE FROM %I.nodes WHERE id = $1', p_graph) USING p_id;
    GET DIAGNOSTICS affected = ROW_COUNT;
    RETURN affected = 1;
END;
$$;

CREATE FUNCTION gql.delete_edge(p_graph pg_catalog.text, p_id gql.graphid)
RETURNS pg_catalog.bool
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    affected bigint;
BEGIN
    PERFORM gql._check_graph(p_graph);
    IF p_id IS NULL THEN
        RAISE EXCEPTION 'edge ID must not be null' USING ERRCODE = '22004';
    END IF;
    EXECUTE format('DELETE FROM %I.edges WHERE id = $1', p_graph) USING p_id;
    GET DIAGNOSTICS affected = ROW_COUNT;
    RETURN affected = 1;
END;
$$;

CREATE FUNCTION gql.set_properties(
    p_graph pg_catalog.text, p_id gql.graphid, p_properties pg_catalog.jsonb
)
RETURNS pg_catalog.bool
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    affected bigint;
BEGIN
    PERFORM gql._check_graph(p_graph, true);
    PERFORM gql._check_properties(p_properties);
    IF p_id IS NULL THEN
        RAISE EXCEPTION 'entity ID must not be null' USING ERRCODE = '22004';
    END IF;
    EXECUTE format('UPDATE %I.nodes SET properties = $1 WHERE id = $2', p_graph)
        USING p_properties, p_id;
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected = 0 THEN
        EXECUTE format('UPDATE %I.edges SET properties = $1 WHERE id = $2', p_graph)
            USING p_properties, p_id;
        GET DIAGNOSTICS affected = ROW_COUNT;
    END IF;
    RETURN affected = 1;
END;
$$;

CREATE FUNCTION gql.nodes(p_graph pg_catalog.text)
RETURNS TABLE (id gql.graphid, properties pg_catalog.jsonb)
LANGUAGE plpgsql STABLE PARALLEL SAFE
SET search_path = pg_catalog, gql, pg_temp
AS $$
BEGIN
    PERFORM gql._check_graph(p_graph, true);
    RETURN QUERY EXECUTE format('SELECT id, properties FROM %I.nodes', p_graph);
END;
$$;

CREATE FUNCTION gql.edges(p_graph pg_catalog.text)
RETURNS TABLE (
    id gql.graphid, source gql.graphid, target gql.graphid,
    label pg_catalog.text, properties pg_catalog.jsonb
)
LANGUAGE plpgsql STABLE PARALLEL SAFE
SET search_path = pg_catalog, gql, pg_temp
AS $$
BEGIN
    PERFORM gql._check_graph(p_graph, true);
    RETURN QUERY EXECUTE format(
        'SELECT e.id, e.source, e.target, e.label, e.properties
         FROM %1$I.edges AS e
         JOIN %1$I.nodes AS s ON s.id = e.source
         JOIN %1$I.nodes AS t ON t.id = e.target', p_graph);
END;
$$;

CREATE FUNCTION gql.compact(
    p_graph pg_catalog.text, p_max_chunks pg_catalog.int4 DEFAULT 128
)
RETURNS pg_catalog.int8
LANGUAGE plpgsql VOLATILE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    new_generation bigint;
    processed bigint;
BEGIN
    PERFORM gql._check_graph(p_graph);
    IF p_max_chunks IS NULL THEN
        RAISE EXCEPTION 'compaction chunk limit must not be null' USING ERRCODE = '22004';
    END IF;
    IF p_max_chunks < 1 OR p_max_chunks > 65536 THEN
        RAISE EXCEPTION 'compaction chunk limit must be between 1 and 65536'
            USING ERRCODE = '22023';
    END IF;
    IF NOT gql._use_adjacency(p_graph) THEN
        RAISE EXCEPTION 'compaction requires graph ownership and unfiltered row access'
            USING ERRCODE = '42501';
    END IF;

    EXECUTE format('UPDATE %I._graph SET generation = generation + 1 RETURNING generation',
                   p_graph) INTO new_generation;
    EXECUTE format($query$
        WITH RECURSIVE dirty_keys (node_id, incoming, edge_id, ordinal) AS (
            (SELECT node_id, incoming, edge_id, 1 FROM %1$I._adj_delta
             ORDER BY node_id, incoming, edge_id LIMIT 1)
            UNION ALL
            SELECT d.node_id, d.incoming, d.edge_id, k.ordinal + 1
            FROM dirty_keys AS k
            CROSS JOIN LATERAL (
                SELECT node_id, incoming, edge_id FROM %1$I._adj_delta AS d
                WHERE (d.node_id, d.incoming) > (k.node_id, k.incoming)
                ORDER BY node_id, incoming, edge_id LIMIT 1
            ) AS d
            WHERE k.ordinal < $1
        ), old_chunks AS MATERIALIZED (
            SELECT k.node_id, k.incoming, b.upper_id, b.payload
            FROM dirty_keys AS k
            CROSS JOIN LATERAL (
                SELECT upper_id, payload FROM %1$I._adj_base AS b
                WHERE b.node_id = k.node_id AND b.incoming = k.incoming
                  AND b.upper_id >= k.edge_id
                ORDER BY upper_id LIMIT 2
            ) AS b
        ), picked AS MATERIALIZED (
            SELECT k.node_id, k.incoming,
                   coalesce(max(b.upper_id::bigint), 9223372036854775807)::gql.graphid AS upper_id
            FROM dirty_keys AS k LEFT JOIN old_chunks AS b
              ON b.node_id = k.node_id AND b.incoming = k.incoming
            GROUP BY k.node_id, k.incoming
        ), retiring AS MATERIALIZED (
            SELECT d.* FROM picked AS p
            CROSS JOIN LATERAL (
                SELECT d.ctid AS tid, d.node_id, d.incoming, d.edge_id,
                       d.neighbor_id, d.present
                FROM %1$I._adj_delta AS d
                WHERE d.node_id = p.node_id AND d.incoming = p.incoming
                  AND d.edge_id <= p.upper_id
                ORDER BY d.edge_id LIMIT 256
            ) AS d
        ), candidates AS MATERIALIZED (
            SELECT b.node_id, b.incoming, u.edge_id, u.neighbor_id
            FROM old_chunks AS b
            CROSS JOIN LATERAL gql._unpack_adjacency(b.payload) AS u
            UNION
            SELECT d.node_id, d.incoming, d.edge_id, d.neighbor_id
            FROM retiring AS d WHERE d.present
        ), live AS MATERIALIZED (
            SELECT c.node_id, c.incoming, e.id, c.neighbor_id,
                   row_number() OVER neighborhood AS position,
                   count(*) OVER (PARTITION BY c.node_id, c.incoming) AS population
            FROM candidates AS c JOIN %1$I.edges AS e ON e.id = c.edge_id
              AND ((NOT c.incoming AND e.source = c.node_id AND e.target = c.neighbor_id)
                   OR (c.incoming AND e.target = c.node_id AND e.source = c.neighbor_id))
            WINDOW neighborhood AS (PARTITION BY c.node_id, c.incoming ORDER BY e.id)
        ), batches AS MATERIALIZED (
            SELECT node_id, incoming, (position - 1) / 256 AS part, population,
                   array_agg(id ORDER BY id) AS ids,
                   array_agg(neighbor_id ORDER BY id) AS neighbors
            FROM live
            GROUP BY node_id, incoming, (position - 1) / 256, population
        ), replacements AS MATERIALIZED (
            SELECT b.node_id, b.incoming,
                   CASE WHEN b.part < (b.population - 1) / 256
                        THEN b.ids[cardinality(b.ids)] ELSE p.upper_id END AS upper_id,
                   gql._pack_adjacency(b.ids, b.neighbors) AS payload
            FROM batches AS b JOIN picked AS p
              ON b.node_id = p.node_id AND b.incoming = p.incoming
        ), published AS (
            INSERT INTO %1$I._adj_base (node_id, incoming, upper_id, generation, payload)
            SELECT node_id, incoming, upper_id, $2, payload FROM replacements
            ON CONFLICT (node_id, incoming, upper_id) DO UPDATE
                SET generation = excluded.generation, payload = excluded.payload
        ), retired AS (
            DELETE FROM %1$I._adj_base AS b USING old_chunks AS o
            WHERE b.node_id = o.node_id AND b.incoming = o.incoming AND b.upper_id = o.upper_id
              AND NOT EXISTS (
                  SELECT FROM replacements AS r WHERE r.node_id = b.node_id
                    AND r.incoming = b.incoming AND r.upper_id = b.upper_id
              )
        ), cleaned AS (
            DELETE FROM %1$I._adj_delta AS d USING retiring AS r WHERE d.ctid = r.tid
        )
        SELECT count(*) FROM picked
    $query$, p_graph) INTO processed USING p_max_chunks, new_generation;
    RETURN processed;
END;
$$;

CREATE FUNCTION gql.walk(
    p_graph pg_catalog.text, p_start gql.graphid, p_max_hops pg_catalog.int4,
    p_direction pg_catalog.text DEFAULT 'out',
    p_max_results pg_catalog.int4 DEFAULT 100000
)
RETURNS TABLE (depth pg_catalog.int4, node_id gql.graphid, edge_ids gql.graphid[])
LANGUAGE plpgsql STABLE
SET search_path = pg_catalog, gql, pg_temp
AS $$
DECLARE
    result record;
    result_count integer := 0;
    expansion text;
    storage_version text;
BEGIN
    storage_version := gql._graph_storage_version(p_graph);
    IF p_start IS NULL OR p_max_hops IS NULL OR
       p_direction IS NULL OR p_max_results IS NULL THEN
        RAISE EXCEPTION 'walk arguments must not be null' USING ERRCODE = '22004';
    END IF;
    IF p_max_hops < 0 OR p_max_hops > 3 THEN
        RAISE EXCEPTION 'walk hop limit must be between 0 and 3' USING ERRCODE = '22023';
    END IF;
    IF p_direction NOT IN ('out', 'in') THEN
        RAISE EXCEPTION 'walk direction must be out or in' USING ERRCODE = '22023';
    END IF;
    IF p_max_results < 1 OR p_max_results > 1000000 THEN
        RAISE EXCEPTION 'walk result limit must be between 1 and 1000000'
            USING ERRCODE = '22023';
    END IF;

    IF gql._use_adjacency(p_graph) THEN
        expansion := format($expand$
            JOIN LATERAL (
                SELECT u.edge_id, u.neighbor_id
                FROM %1$I._adj_base AS b
                CROSS JOIN LATERAL gql._unpack_adjacency(b.payload) AS u
                WHERE b.node_id = p.node_id AND b.incoming = %2$L::boolean
                UNION
                SELECT d.edge_id, d.neighbor_id FROM %1$I._adj_delta AS d
                WHERE d.node_id = p.node_id AND d.incoming = %2$L::boolean AND d.present
            ) AS a ON true
            JOIN %1$I.edges AS e ON e.id = a.edge_id
                AND e.%3$I = p.node_id AND e.%4$I = a.neighbor_id
        $expand$, p_graph, p_direction = 'in',
            CASE p_direction WHEN 'out' THEN 'source' ELSE 'target' END,
            CASE p_direction WHEN 'out' THEN 'target' ELSE 'source' END);
    ELSE
        expansion := format('JOIN %I.edges AS e ON e.%I = p.node_id',
            p_graph, CASE p_direction WHEN 'out' THEN 'source' ELSE 'target' END);
    END IF;

    FOR result IN EXECUTE format($query$
        WITH RECURSIVE paths (depth, node_id, edge_ids) AS (
            SELECT 0, n.id, ARRAY[]::gql.graphid[]
            FROM %1$I.nodes AS n WHERE n.id = $1
            UNION ALL
            SELECT p.depth + 1, e.%2$I, p.edge_ids || e.id
            FROM paths AS p %3$s
            JOIN %1$I.nodes AS n ON n.id = e.%2$I
            WHERE p.depth < $2%4$s
        )
        SELECT p.depth, p.node_id, p.edge_ids FROM paths AS p LIMIT $3
    $query$, p_graph,
        CASE p_direction WHEN 'out' THEN 'target' ELSE 'source' END,
        expansion, CASE WHEN storage_version IN ('native-typed-v2', 'native-typed-v3')
                        THEN ' AND e.directed' ELSE '' END)
        USING p_start, p_max_hops, p_max_results + 1
    LOOP
        result_count := result_count + 1;
        IF result_count > p_max_results THEN
            RAISE EXCEPTION 'walk result limit exceeded'
                USING ERRCODE = '54000', HINT = 'Use a smaller hop bound or a larger explicit result limit.';
        END IF;
        depth := result.depth;
        node_id := result.node_id;
        edge_ids := result.edge_ids;
        RETURN NEXT;
    END LOOP;
END;
$$;
