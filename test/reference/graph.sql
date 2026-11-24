-- SPDX-License-Identifier: MIT
-- Test oracle only; this schema is not installed by pg_gql.

CREATE SCHEMA gql_reference;

CREATE TABLE gql_reference.graphs (
    graph_id bigint PRIMARY KEY CHECK (graph_id > 0),
    name text NOT NULL UNIQUE CHECK (name <> '')
);

CREATE TABLE gql_reference.elements (
    graph_id bigint NOT NULL REFERENCES gql_reference.graphs ON DELETE RESTRICT,
    id gql.graphid NOT NULL,
    source gql.graphid,
    target gql.graphid,
    label text,
    properties jsonb NOT NULL DEFAULT jsonb_build_object()
        CHECK (jsonb_typeof(properties) = 'object'),
    node_id gql.graphid GENERATED ALWAYS AS (
        CASE WHEN source IS NULL THEN id END
    ) STORED,
    PRIMARY KEY (graph_id, id),
    UNIQUE (graph_id, node_id),
    CONSTRAINT element_shape CHECK (
        (source IS NULL AND target IS NULL AND label IS NULL) OR
        (source IS NOT NULL AND target IS NOT NULL AND label IS NOT NULL AND label <> '')
    ),
    CONSTRAINT edge_source FOREIGN KEY (graph_id, source)
        REFERENCES gql_reference.elements (graph_id, node_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT edge_target FOREIGN KEY (graph_id, target)
        REFERENCES gql_reference.elements (graph_id, node_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT
);

CREATE INDEX reference_outgoing ON gql_reference.elements (graph_id, source, id)
WHERE source IS NOT NULL;
CREATE INDEX reference_incoming ON gql_reference.elements (graph_id, target, id)
WHERE target IS NOT NULL;

CREATE VIEW gql_reference.nodes AS
SELECT graph_id, id, properties
FROM gql_reference.elements WHERE source IS NULL
WITH LOCAL CHECK OPTION;

CREATE VIEW gql_reference.edges AS
SELECT graph_id, id, source, target, label, properties
FROM gql_reference.elements WHERE source IS NOT NULL
WITH LOCAL CHECK OPTION;

CREATE FUNCTION gql_reference.prevent_relink()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, gql
AS $$
BEGIN
    IF ROW(NEW.graph_id, NEW.id, NEW.source, NEW.target)
       IS DISTINCT FROM ROW(OLD.graph_id, OLD.id, OLD.source, OLD.target) THEN
        RAISE EXCEPTION 'reference identity and endpoints are immutable'
            USING ERRCODE = '0A000';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER reference_identity
BEFORE UPDATE OF graph_id, id, source, target ON gql_reference.elements
FOR EACH ROW EXECUTE FUNCTION gql_reference.prevent_relink();

CREATE FUNCTION gql_reference.walk(
    p_graph_id bigint,
    p_start gql.graphid,
    p_max_hops integer,
    p_direction text DEFAULT 'out'
)
RETURNS TABLE (depth integer, node_id gql.graphid, edge_ids gql.graphid[])
LANGUAGE plpgsql STABLE
SET search_path = pg_catalog, gql_reference, gql
AS $$
BEGIN
    IF p_graph_id IS NULL OR p_start IS NULL OR
       p_max_hops IS NULL OR p_direction IS NULL THEN
        RAISE EXCEPTION 'reference walk arguments must not be null'
            USING ERRCODE = '22004';
    END IF;
    IF p_graph_id <= 0 THEN
        RAISE EXCEPTION 'reference graph ID must be positive'
            USING ERRCODE = '22023';
    END IF;
    IF p_max_hops < 0 OR p_max_hops > 3 THEN
        RAISE EXCEPTION 'reference walk hop limit must be between 0 and 3'
            USING ERRCODE = '22023';
    END IF;
    IF p_direction NOT IN ('out', 'in') THEN
        RAISE EXCEPTION 'reference walk direction must be out or in'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    WITH RECURSIVE paths (depth, node_id, edge_ids) AS (
        SELECT 0, n.id, ARRAY[]::gql.graphid[]
        FROM gql_reference.nodes AS n
        WHERE n.graph_id = p_graph_id AND n.id = p_start
        UNION ALL
        SELECT p.depth + 1,
               CASE WHEN p_direction = 'out' THEN e.target ELSE e.source END,
               p.edge_ids || e.id
        FROM paths AS p
        JOIN gql_reference.edges AS e
          ON e.graph_id = p_graph_id
         AND CASE WHEN p_direction = 'out' THEN e.source ELSE e.target END = p.node_id
        WHERE p.depth < p_max_hops
    )
    SELECT p.depth, p.node_id, p.edge_ids FROM paths AS p;
END;
$$;
