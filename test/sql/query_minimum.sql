-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- Named root MATCH fixtures below retain their local value/type obligations,
-- but unequal incoming and pattern headings require GA04 (§16.3 SR20).
-- Every caller supplies the expected positions from its own source template.
-- Compare the complete diagnostics, including any independently expected
-- optional features; do not discard GA04 or infer expectations from gql.flag.
CREATE FUNCTION pg_temp.check_heading_flags(
    source text, positions integer[], graph text DEFAULT NULL, other jsonb DEFAULT '[]')
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE
    expected jsonb;
    actual jsonb;
BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_array('GA04',p)),'[]') || other
        INTO expected FROM unnest(positions) AS t(p);
    SELECT coalesce(jsonb_agg(v ORDER BY (v->>1)::integer,v->>0),'[]')
        INTO expected FROM jsonb_array_elements(expected) AS t(v);
    IF graph IS NULL THEN
        SELECT coalesce(jsonb_agg(jsonb_build_array(feature_id,character_position)
                                 ORDER BY character_position,feature_id),'[]')
            INTO actual FROM gql.flag(source);
    ELSE
        SELECT coalesce(jsonb_agg(jsonb_build_array(feature_id,character_position)
                                 ORDER BY character_position,feature_id),'[]')
            INTO actual FROM gql.flag(source,graph);
    END IF;
    RETURN actual = expected;
END $$;

DO $heading_flag_contract$
DECLARE
    q constant text := 'MATCH (n) RETURN CAST(1 AS INTEGER) AS v';
BEGIN
    ASSERT pg_temp.check_heading_flags('MATCH () RETURN TRUE AS v',ARRAY[]::integer[]);
    ASSERT NOT pg_temp.check_heading_flags('MATCH (n) RETURN TRUE AS v',ARRAY[]::integer[]);
    ASSERT NOT pg_temp.check_heading_flags('MATCH (n) RETURN TRUE AS v',ARRAY[2]);
    ASSERT NOT pg_temp.check_heading_flags('MATCH (n) RETURN TRUE AS v',ARRAY[1,1]);
    ASSERT NOT pg_temp.check_heading_flags(q,ARRAY[1]);
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1],NULL,
        jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST'))));
END $heading_flag_contract$;

-- §24.2. Independent cross-checks of the opening obligations.
BEGIN;
DO $open_model_probe$
DECLARE
    source text := 'CREATE GRAPH opening65 ANY';
    a_id gql.graphid;
    b_id gql.graphid;
    c_id gql.graphid;
    edge_id gql.graphid;
    payload gql.property_map := gql.pack_property_map(
        ARRAY['i','f','b','s'], ARRAY[gql.pack_property_scalar(1),
        gql.pack_property_scalar('-0'::float8),gql.pack_property_scalar(true),
        gql.pack_property_scalar(decode('610062','hex'))]);
BEGIN
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id)=ARRAY['GC04','GG01']
            FROM gql.flag(source)),source;
    PERFORM gql.request(source);
    PERFORM gql.request('SESSION SET GRAPH opening65');
    -- SQL seeds two distinct nodes with identical properties, an isolated
    -- node, two parallel edges with identical properties, and one loop.
    INSERT INTO opening65._ids(kind) VALUES ('n') RETURNING id INTO a_id;
    INSERT INTO opening65._ids(kind) VALUES ('n') RETURNING id INTO b_id;
    INSERT INTO opening65._ids(kind) VALUES ('n') RETURNING id INTO c_id;
    INSERT INTO opening65.nodes(id,labels,properties)
        VALUES (a_id,ARRAY['Seed'],payload),(b_id,ARRAY['Seed'],payload);
    INSERT INTO opening65.nodes(id,labels) VALUES (c_id,ARRAY['Seed']);
    FOR i IN 1..3 LOOP
        INSERT INTO opening65._ids(kind) VALUES ('e') RETURNING id INTO edge_id;
        INSERT INTO opening65.edges(id,source,target,label,properties)
            VALUES (edge_id,CASE WHEN i<3 THEN a_id ELSE b_id END,b_id,'Arc',payload);
    END LOOP;
    source := 'MATCH (u:Seed)-[e:Arc]->(v:Seed) RETURN u,e,v';
    ASSERT pg_temp.check_heading_flags(source, ARRAY[1]),source;
    ASSERT (SELECT count(*)=3 AND count(DISTINCT (e).id)=3
            AND count(*) FILTER (WHERE (u).id=a_id)=2
            AND count(*) FILTER (WHERE (u).id=b_id)=1
            AND bool_and((u).graph='opening65' AND (v).graph='opening65'
                AND (e).graph='opening65' AND (v).id=b_id
                AND (e).source=(u).id AND (e).target=(v).id
                AND (e).directed AND (e).label='Arc')
            FROM gql.request(source) t(u gql.typed_node_value,e gql.typed_edge_value,v gql.typed_node_value)),source;
    -- The empty-heading minimum control checks the independent bag size;
    -- the named extension above additionally checks stored identities.
    source := 'MATCH (:Seed)-[:Arc]->(:Seed) RETURN TRUE AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source)),source;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source,'opening65')),source;
    ASSERT (SELECT count(*)=3 AND bool_and(hit)
            FROM gql.request(source) t(hit boolean)),source;
END $open_model_probe$;

-- §§4.8.2 and 16.3. Retain incoming occurrences and compare the endpoint
-- bindings separately from the stored endpoints of the edge they share.
DO $path_orientations$
DECLARE
    node_id gql.graphid;
    source text := 'MATCH (:Repeat),(u:Seed)-[e:Arc]-(v:Seed)
                    MATCH (x)-[e]-(y) RETURN u,v,e,x,y';
BEGIN
    FOR i IN 1..2 LOOP
        INSERT INTO opening65._ids(kind) VALUES ('n') RETURNING id INTO node_id;
        INSERT INTO opening65.nodes(id,labels) VALUES (node_id,ARRAY['Repeat']);
    END LOOP;
    ASSERT pg_temp.check_heading_flags(source, ARRAY[1,strpos(source,'MATCH (x)')]),source;
    ASSERT NOT EXISTS (
        WITH orientation AS (
            SELECT id, e.source AS u, e.target AS v, e.source AS stored_source, e.target AS stored_target
                FROM opening65.edges e
            UNION ALL
            SELECT id, e.target, e.source, e.source, e.target FROM opening65.edges e WHERE e.source<>e.target
        ), expected AS (
            SELECT a.u,a.v,a.id,b.u AS x,b.v AS y,a.stored_source,a.stored_target
                FROM orientation a JOIN orientation b USING (id) CROSS JOIN generate_series(1,2)
        ), actual AS (
            SELECT (u).id,(v).id,(e).id,(x).id,(y).id,(e).source,(e).target
                FROM gql.request(source) t(u gql.typed_node_value,v gql.typed_node_value,
                    e gql.typed_edge_value,x gql.typed_node_value,y gql.typed_node_value)
        )
        (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
        UNION ALL
        (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
    ),source;

    -- Separately exercise the quantified and NEXT optional features.
    FOREACH source IN ARRAY ARRAY[
        'MATCH (:Repeat),(u:Seed) RETURN u NEXT
         MATCH p=(u)-[:Arc]-{0,2}(v:Seed) RETURN u,v,p',
        'MATCH (:Repeat),(v:Seed) RETURN v NEXT
         MATCH p=(u:Seed)-[:Arc]-{0,2}(v) RETURN u,v,p',
        'MATCH (:Repeat),(u:Seed),(v:Seed) RETURN u,v NEXT
         MATCH p=(u)-[:Arc]-{0,2}(v) RETURN u,v,p'
    ] LOOP
        ASSERT NOT EXISTS (
            WITH RECURSIVE orientation AS (
                SELECT id, e.source AS u, e.target AS v FROM opening65.edges e
                UNION ALL
                SELECT id, e.target, e.source FROM opening65.edges e WHERE e.source<>e.target
            ), walk(u,v,nodes,edges) AS (
                SELECT id,id,ARRAY[id],ARRAY[]::gql.graphid[]
                    FROM opening65.nodes WHERE labels @> ARRAY['Seed']
                UNION ALL
                SELECT w.u,o.v,w.nodes||o.v,w.edges||o.id
                    FROM walk w JOIN orientation o ON w.v=o.u WHERE cardinality(w.edges)<2
            ), expected AS (
                SELECT w.* FROM walk w CROSS JOIN generate_series(1,2)
            ), actual AS (
                SELECT (u).id,(v).id,
                    ARRAY(SELECT n.id FROM unnest((p).nodes) WITH ORDINALITY n ORDER BY n.ordinality),
                    ARRAY(SELECT e.id FROM unnest((p).edges) WITH ORDINALITY e ORDER BY e.ordinality)
                    FROM gql.request(source) t(u gql.typed_node_value,v gql.typed_node_value,
                        p gql.typed_path_value)
            )
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
        ),source;
    END LOOP;

    ASSERT (SELECT count(*)=2 AND bool_and((u).id=(v).id AND cardinality((p).edges)=0)
            FROM gql.request('MATCH (:Repeat),(u:Seed) RETURN u NEXT
                MATCH p=(u)-[:Arc]-{0,2}(v:Seed) ORDER BY PATH_LENGTH(p) LIMIT 2
                MATCH (u)-[:Arc]-{0}(v) RETURN u,v,p')
                t(u gql.typed_node_value,v gql.typed_node_value,p gql.typed_path_value));
    ASSERT (SELECT count(*)=1 AND bool_and(u IS NULL AND v IS NULL AND p IS NULL)
            FROM gql.request('OPTIONAL MATCH (u:Missing) RETURN u NEXT
                OPTIONAL MATCH p=(u)-[:Arc]-{0,2}(v:Seed) RETURN u,v,p')
                t(u gql.typed_node_value,v gql.typed_node_value,p gql.typed_path_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (u:Missing) RETURN u NEXT
                MATCH p=(u)-[:Arc]-{0,2}(v:Seed) WHERE 1/0=0 RETURN u,v,p', p_max_states=>1)
                t(u gql.typed_node_value,v gql.typed_node_value,p gql.typed_path_value));
END $path_orientations$;

-- §§16.3 GR 6, 16.4 GR 9 and 20.20. Compare each complete binding
-- multiset, including the preserved caller fields of an optional row.
DO $fixed_match_natural_join$
DECLARE
    seed_ids gql.graphid[];
    accepted gql.graphid[] := ARRAY[]::gql.graphid[];
    rejected gql.graphid[] := ARRAY[]::gql.graphid[];
    edge_id gql.graphid;
    fixture_edge record;
    c record;
    join_kind text;
    stmt text;
    agreed boolean;
BEGIN
    SELECT array_agg(id ORDER BY id) INTO seed_ids FROM opening65.nodes WHERE labels @> ARRAY['Seed'];
    FOR fixture_edge IN SELECT * FROM (VALUES
        (1,2,true),(1,2,true),(2,1,false),(2,2,NULL),(3,1,false),(1,3,NULL)
    ) t(a,b,keep) LOOP
        INSERT INTO opening65._ids(kind) VALUES ('e') RETURNING id INTO edge_id;
        INSERT INTO opening65.edges(id,source,target,label,properties)
            VALUES (edge_id,seed_ids[fixture_edge.a],seed_ids[fixture_edge.b],'Choice',
                CASE WHEN fixture_edge.keep IS NOT NULL THEN gql.pack_property_map(
                    ARRAY['keep'],ARRAY[gql.pack_property_scalar(fixture_edge.keep)])
                    ELSE gql.pack_property_map(ARRAY[]::text[],ARRAY[]::gql.property_scalar[]) END);
        IF fixture_edge.keep IS TRUE THEN
            accepted := array_append(accepted,edge_id);
        ELSIF fixture_edge.keep IS FALSE THEN
            rejected := array_append(rejected,edge_id);
        END IF;
    END LOOP;

    FOR c IN SELECT * FROM (VALUES
        ('TRUE','e.keep=TRUE','e.keep'),
        ('TRUE','NOT (e.keep=TRUE)','NOT e.keep'),
        ('TRUE','(e.keep=TRUE) IS UNKNOWN','e.keep IS UNKNOWN'),
        ('TRUE','(e.keep=TRUE) IS NOT TRUE','e.keep IS NOT TRUE'),
        ('TRUE','(a.b=TRUE) AND (e.keep=TRUE)','a.b AND e.keep'),
        ('TRUE','(a.b=TRUE) OR (e.keep=TRUE)','a.b OR e.keep'),
        ('a.b IS NULL','e.keep=TRUE','e.keep'),
        ('FALSE','e.keep=TRUE','e.keep'),
        ('UNKNOWN','e.keep=TRUE','e.keep')
    ) t(caller_test,gql_condition,sql_condition) LOOP
        FOREACH join_kind IN ARRAY ARRAY['JOIN','LEFT JOIN'] LOOP
            stmt := 'MATCH (:Repeat),(a:Seed) WHERE '||c.caller_test||
                CASE WHEN join_kind='LEFT JOIN' THEN ' OPTIONAL MATCH ' ELSE ' MATCH ' END||
                '(x:Seed)-[e:Choice]->(a:Seed) WHERE '||c.gql_condition||
                ' RETURN a,x,e,a.b IS NULL AS an,x.b IS NULL AS xn,e.keep IS NULL AS en';
            ASSERT pg_temp.check_heading_flags(stmt, CASE WHEN join_kind='JOIN' THEN ARRAY[1,strpos(stmt,' MATCH ')+1] ELSE ARRAY[]::integer[] END),stmt;
            EXECUTE format($sql$
                WITH nodes AS (
                    SELECT id, CASE WHEN id<>($2)[3] THEN true END AS b
                        FROM unnest($2) ids(id)
                ), edges AS (
                    SELECT id,source,target, CASE WHEN id=ANY($3) THEN true
                                                      WHEN id=ANY($4) THEN false END AS keep
                        FROM opening65.edges WHERE label='Choice'
                ), expected AS (
                    SELECT a.id,q.x,q.e,a.b IS NULL,q.b IS NULL,q.keep IS NULL
                        FROM nodes a CROSS JOIN generate_series(1,2)
                        %1$s LATERAL (
                            SELECT x.id AS x,e.id AS e,x.b,e.keep
                                FROM edges e JOIN nodes x ON x.id=e.source
                                WHERE e.target=a.id AND (%2$s) IS TRUE
                        ) AS q ON true WHERE (%3$s) IS TRUE
                ), actual AS (
                    SELECT (a).id,(x).id,(e).id,an,xn,en
                        FROM gql.request($1) t(a gql.typed_node_value,x gql.typed_node_value,
                            e gql.typed_edge_value,an boolean,xn boolean,en boolean)
                )
                SELECT NOT EXISTS (
                    (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                    UNION ALL
                    (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected))
            $sql$,join_kind,c.sql_condition,
                CASE WHEN c.caller_test='UNKNOWN' THEN 'NULL::boolean' ELSE c.caller_test END)
            INTO agreed USING stmt,seed_ids,accepted,rejected;
            ASSERT agreed,stmt;
        END LOOP;
    END LOOP;

    -- A redeclared edge and node keep their original identities even
    -- when the local search condition produces an optional fallback.
    stmt := 'MATCH (:Repeat),(x:Seed)-[e:Choice]->(a:Seed)
             OPTIONAL MATCH (x:Seed)-[e]->(b:Seed) WHERE e.keep=TRUE RETURN a,b,x,e';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(stmt)),stmt;
    ASSERT NOT EXISTS (
        WITH expected AS (
            SELECT e.target AS a,CASE WHEN e.id=ANY(accepted) THEN e.target END AS b,e.source AS x,e.id
                FROM opening65.edges e CROSS JOIN generate_series(1,2) WHERE e.label='Choice'
        ), actual AS (
            SELECT (a).id,(b).id,(x).id,(e).id
                FROM gql.request(stmt) t(a gql.typed_node_value,b gql.typed_node_value,
                    x gql.typed_node_value,e gql.typed_edge_value)
        )
        (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
        UNION ALL
        (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
    ),stmt;

    -- Local conditions run before comparing the redeclared identity.
    -- A nonempty input whose only identity cannot join still reaches
    -- the failing candidate, while an earlier UNKNOWN leaves no input.
    stmt := 'MATCH (a:Seed) WHERE a.b IS NULL
             MATCH (a:Seed) WHERE CASE WHEN a.b IS TRUE THEN 1/0=0 ELSE TRUE END RETURN TRUE AS ok';
    ASSERT pg_temp.check_heading_flags(stmt, ARRAY[1]),stmt;
    BEGIN
        PERFORM FROM gql.request(stmt) t(ok boolean);
        RAISE EXCEPTION 'the unjoinable candidate did not evaluate its condition';
    EXCEPTION WHEN SQLSTATE '22012' THEN NULL;
    END;
    stmt := replace(stmt,'a.b IS NULL','UNKNOWN');
    ASSERT pg_temp.check_heading_flags(stmt, ARRAY[1]),stmt;
    ASSERT NOT EXISTS (SELECT FROM gql.request(stmt) t(ok boolean)),stmt;
END $fixed_match_natural_join$;

-- §4.3.6 D20. Both shared names identify the candidate. An anonymous
-- parallel edge adds another occurrence without adding an output column.
DO $optional_shared_names$
DECLARE
    optional_query constant text :=
        'MATCH (a:Seed),(b:Seed) OPTIONAL MATCH (b:Seed)<-[:Choice]-(a:Seed) RETURN a,b';
    complete_query constant text := 'MATCH (a:Seed)-[:Choice]->(b:Seed) RETURN a,b';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(optional_query)),optional_query;
    ASSERT pg_temp.check_heading_flags(complete_query, ARRAY[1]),complete_query;
    ASSERT (
        WITH seed AS (
            SELECT (n).id FROM gql.request('MATCH (n:Seed) RETURN n') t(n gql.typed_node_value)
        ), matched AS (
            SELECT (a).id AS src,(b).id AS dst FROM gql.request(complete_query)
                t(a gql.typed_node_value,b gql.typed_node_value)
        ), expected AS (
            SELECT a.id AS src,b.id AS dst,m.src IS NOT NULL AS has_witness
                FROM seed a CROSS JOIN seed b
                LEFT JOIN matched m ON m.src=a.id AND m.dst=b.id
        ), actual AS (
            SELECT (a).id AS src,(b).id AS dst FROM gql.request(optional_query)
                t(a gql.typed_node_value,b gql.typed_node_value)
        )
        SELECT EXISTS (SELECT FROM expected WHERE NOT has_witness)
            AND EXISTS (SELECT FROM matched GROUP BY src,dst HAVING count(*)>1)
            AND NOT EXISTS (
                (SELECT src,dst FROM expected EXCEPT ALL SELECT src,dst FROM actual)
                UNION ALL
                (SELECT src,dst FROM actual EXCEPT ALL SELECT src,dst FROM expected))
    ),optional_query;
END $optional_shared_names$;

-- §16.3 GR 6. Compare the full result bag for equal, overlapping and
-- disjoint implicit headings. Cases with unequal headings record the
-- public request's overlap-only behavior.
DO $pattern_record_headings$
DECLARE
    c record;
    stmt text;
    agreed boolean;
BEGIN
    FOR c IN SELECT * FROM (VALUES
        ('MATCH (a:Seed) RETURN a,a AS b',
            'SELECT a.id,a.id FROM seed a',ARRAY[1]),
        ('MATCH (a:Missing) RETURN a,a AS b',
            'SELECT a.id,a.id FROM seed a WHERE false',ARRAY[1]),
        ('MATCH (:Repeat) MATCH (a:Seed) RETURN a,a AS b',
            'SELECT a.id,a.id FROM seed a CROSS JOIN repetitions',ARRAY[17]),
        ('MATCH (:Repeat),(a:Seed),(b:Seed) MATCH (b:Seed),(a:Seed)
            WHERE b.i IS NULL OR a.i IS NULL RETURN a,b',
            'SELECT a.id,b.id FROM seed a CROSS JOIN seed b CROSS JOIN repetitions
                WHERE a.missing_i OR b.missing_i',ARRAY[1]),
        ('MATCH (:Repeat),(a:Seed),(b:Seed) WHERE b.i IS NULL
            MATCH (b:Seed),(a:Seed) WHERE b.i=1 RETURN a,b',
            'SELECT a.id,b.id FROM seed a CROSS JOIN seed b WHERE false',ARRAY[1]),
        ('MATCH (:Repeat),(a:Seed),(b:Seed) MATCH (a:Seed) RETURN a,b',
            'SELECT a.id,b.id FROM seed a CROSS JOIN seed b CROSS JOIN repetitions',ARRAY[1,35]),
        ('MATCH (:Repeat),(a:Seed) MATCH (a:Seed),(b:Seed) RETURN a,b',
            'SELECT a.id,b.id FROM seed a CROSS JOIN seed b CROSS JOIN repetitions',ARRAY[1,26]),
        ('MATCH (:Repeat),(a:Seed),(b:Seed) WHERE b.i IS NULL
            MATCH (b:Seed),(c:Seed) WHERE c.i=1 RETURN a,c AS b',
            'SELECT a.id,c.id FROM seed a CROSS JOIN seed b CROSS JOIN seed c CROSS JOIN repetitions
                WHERE b.missing_i AND NOT c.missing_i',ARRAY[1,65]),
        ('MATCH (:Repeat),(a:Seed) MATCH (b:Seed) RETURN a,b',
            'SELECT a.id,b.id FROM seed a CROSS JOIN seed b CROSS JOIN repetitions',ARRAY[1,26]),
        ('MATCH (:Repeat),(a:Seed) OPTIONAL MATCH (a:Missing),(b:Seed) RETURN a,b',
            'SELECT a.id,NULL::gql.graphid FROM seed a CROSS JOIN repetitions',ARRAY[]::integer[]),
        ('OPTIONAL MATCH (a:Missing) MATCH (:Repeat),(b:Seed) RETURN a,b',
            'SELECT NULL::gql.graphid,b.id FROM seed b CROSS JOIN repetitions',ARRAY[]::integer[]),
        ('MATCH (a:Missing) MATCH (:Repeat),(b:Seed) RETURN a,b',
            'SELECT a.id,b.id FROM seed a CROSS JOIN seed b WHERE false',ARRAY[1,19]),
        ('OPTIONAL MATCH (a:Missing) MATCH (a:Seed) RETURN a,a AS b',
            'SELECT a.id,a.id FROM seed a WHERE false',ARRAY[]::integer[])
    ) t(gql_query, sql_bag, heading_positions) LOOP
        ASSERT pg_temp.check_heading_flags(c.gql_query, c.heading_positions),c.gql_query;
        EXECUTE format($sql$
            WITH seed AS (
                SELECT id,gql.get_property_scalar(properties,'i') IS NULL AS missing_i
                    FROM opening65.nodes WHERE labels @> ARRAY['Seed']
            ), repetitions AS (
                SELECT id FROM opening65.nodes WHERE labels @> ARRAY['Repeat']
            ), expected AS (%s), actual AS (
                SELECT (a).id,(b).id FROM gql.request($1)
                    t(a gql.typed_node_value,b gql.typed_node_value)
            ) SELECT NOT EXISTS (
                (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                UNION ALL
                (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected))
        $sql$,c.sql_bag) INTO agreed USING c.gql_query;
        ASSERT agreed,c.gql_query;
    END LOOP;

    -- The child match has both an inherited working record and rows from
    -- its own preceding MATCH. Joining the complete heading requires both
    -- the caller's reference and the child's reference to keep their IDs.
    stmt := 'MATCH (:Repeat),(a:Seed) RETURN a,EXISTS {
             MATCH (b:Seed) WHERE b.i IS NULL
             MATCH (b:Seed),(a:Seed) WHERE b.i IS NULL AND a.i=1
             RETURN TRUE AS witness } AS present';
    ASSERT pg_temp.check_heading_flags(stmt, ARRAY[1]),stmt;
    ASSERT NOT EXISTS (
        WITH expected AS (
            SELECT a.id,gql.get_property_scalar(a.properties,'i') IS NOT NULL
                FROM opening65.nodes a CROSS JOIN opening65.nodes r
                WHERE a.labels @> ARRAY['Seed'] AND r.labels @> ARRAY['Repeat']
        ), actual AS (
            SELECT (a).id,present FROM gql.request(stmt) t(a gql.typed_node_value,present boolean)
        )
        (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
        UNION ALL
        (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
    ),stmt;
END $pattern_record_headings$;

-- §4.17.4.1. Objects have no null membership. A nullable reference
-- created by OPTIONAL MATCH does not add a node or edge to the graph.
DO $material_objects$
DECLARE
    stmt text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM opening65._graph WHERE format IS NULL OR generation IS NULL);
    ASSERT NOT EXISTS (SELECT FROM opening65.nodes WHERE id IS NULL);
    ASSERT NOT EXISTS (SELECT FROM opening65.edges WHERE id IS NULL OR source IS NULL OR target IS NULL);
    ASSERT (SELECT count(*)=0 FROM gql.request('MATCH (n:Missing) RETURN n AS v')
            AS t(v gql.typed_node_value));
    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL)
            FROM gql.request('OPTIONAL MATCH (n:Missing) RETURN n AS v')
            AS t(v gql.typed_node_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH ()-[e:Missing]->() RETURN e AS v')
            AS t(v gql.typed_edge_value));
    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL)
            FROM gql.request('OPTIONAL MATCH ()-[e:Missing]->() RETURN e AS v')
            AS t(v gql.typed_edge_value));
    ASSERT (SELECT count(*)=1 FROM gql.request('RETURN TRUE AS v') AS t(v boolean));
    ASSERT (SELECT count(*)=0 FROM gql.request('FILTER FALSE RETURN TRUE AS v')
            AS t(v boolean));

    -- A graph-less session has no graph site. It still supports the
    -- starting working table of a linear query without a graph.
    PERFORM gql.request('SESSION RESET GRAPH');
    ASSERT (SELECT count(*)=1 AND bool_and(v)
            FROM gql.request('RETURN TRUE AS v') AS t(v boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN n AS v') AS t(v gql.typed_node_value);
        RAISE EXCEPTION 'MATCH unexpectedly acquired a graph';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'this GQL expression requires a working graph';
    END;

    -- A child MATCH requires the same graph during annotation of an
    -- unselected CASE or COALESCE branch.
    ASSERT (SELECT v FROM gql.request('RETURN EXISTS { RETURN TRUE AS witness } AS v') t(v boolean));
    FOREACH stmt IN ARRAY ARRAY[
        'RETURN CASE WHEN TRUE THEN TRUE ELSE EXISTS { MATCH (:Seed) RETURN TRUE AS witness } END AS v',
        'RETURN COALESCE(TRUE, EXISTS { MATCH (:Seed) RETURN TRUE AS witness }) AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(stmt)),stmt;
        BEGIN
            PERFORM FROM gql.request(stmt) t(v boolean);
            RAISE EXCEPTION 'accepted a child MATCH without a graph in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'this GQL expression requires a working graph',stmt;
        END;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH opening65');
END $material_objects$;

DO $syntax_semantics_probe$
DECLARE
    prefix constant text := 'MATCH (u:Seed) OPTIONAL MATCH (u)-[e:Arc]->(v:Seed) RETURN ';
    source text;
BEGIN
    -- §19.3 and §20.7. Compare both forms to an independently known
    -- multiset. Equality with the unbound endpoint must remain Unknown.
    source := prefix||'u=v AS eq, NOT (u<>v) AS rev,
        CASE u WHEN v THEN TRUE WHEN <> v THEN FALSE END AS simple_hit,
        CASE WHEN u=v THEN TRUE WHEN u<>v THEN FALSE ELSE NULL END AS searched_hit,
        e IS NULL AS absent';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source)),source;
    ASSERT (SELECT count(*)=4 AND count(*) FILTER(WHERE eq)=1
            AND count(*) FILTER(WHERE NOT eq)=2 AND count(*) FILTER(WHERE eq IS NULL)=1
            AND bool_and((eq IS NOT DISTINCT FROM rev)
                AND (eq IS NOT DISTINCT FROM simple_hit)
                AND (eq IS NOT DISTINCT FROM searched_hit)
                AND (absent IS NOT DISTINCT FROM (eq IS NULL)))
            FROM gql.request(source) t(eq bool,rev bool,simple_hit bool,searched_hit bool,absent bool)),source;
    source := prefix||'DISTINCT u=v AS eq';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source)),source;
    ASSERT (SELECT count(*)=3 AND count(*) FILTER(WHERE eq)=1
            AND count(*) FILTER(WHERE NOT eq)=1 AND count(*) FILTER(WHERE eq IS NULL)=1
            FROM gql.request(source) t(eq bool)),source;
END $syntax_semantics_probe$;

-- §4.3.6 D20. Both child MATCH headings contain the same two nodes and
-- edge as the fixed outer row. The parallel edges differ only in keep.
DO $correlated_shared_edge$
DECLARE
    q constant text := $gql$MATCH (a:SharedSite)-[e:SharedRoad]->(b:SharedSite)
        RETURN e.keep IS TRUE AS chosen, a=b AS is_loop,
            EXISTS { MATCH (b)<-[e]-(a) WHERE e.keep IS TRUE
                     RETURN TRUE AS witness } AS aligned,
            EXISTS { MATCH (b)-[e]->(a) WHERE e.keep IS TRUE
                     RETURN TRUE AS witness } AS opposing$gql$;
BEGIN
    PERFORM gql.request($gql$INSERT (src:SharedSite)-[:SharedRoad {keep:TRUE}]->(dst:SharedSite),
        (src)-[:SharedRoad {keep:FALSE}]->(dst),
        (loop_site:SharedSite)-[:SharedRoad {keep:TRUE}]->(loop_site)$gql$);
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT NOT EXISTS (
        WITH expected(chosen,is_loop,aligned,opposing) AS (VALUES
            (true,false,true,false),
            (false,false,false,false),
            (true,true,true,true)
        ), actual AS (
            SELECT * FROM gql.request(q)
                t(chosen boolean,is_loop boolean,aligned boolean,opposing boolean)
        )
        (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
        UNION ALL
        (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
    ),q;
END $correlated_shared_edge$;

-- §24.2 and §4.3.5.1. Two non-OPTIONAL MATCH clauses can traverse the
-- same mixed-graph edge independently without changing its identity.
CREATE FUNCTION pg_temp.mixed_graph_heading(text,text,boolean DEFAULT false) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_mixed_graph_heading' LANGUAGE C STRICT;
DO $mixed_graph_model$
DECLARE
    a_id gql.graphid;
    b_id gql.graphid;
    edge_id gql.graphid;
    c record;
    q text;
    empty_q text;
    edge_properties gql.property_map := (SELECT properties FROM opening65.edges WHERE label='Arc' LIMIT 1);
BEGIN
    SELECT DISTINCT source,target INTO STRICT a_id,b_id FROM opening65.edges
        WHERE label='Arc' AND source<>target;
    FOR c IN SELECT * FROM (VALUES
        (true,false),(true,false),(false,false),(false,false),(true,true),(false,true)
    ) shapes(directed,is_loop) LOOP
        INSERT INTO opening65._ids(kind) VALUES ('e') RETURNING id INTO edge_id;
        INSERT INTO opening65.edges(id,source,target,label,directed,properties)
            VALUES (edge_id,a_id,CASE WHEN c.is_loop THEN a_id ELSE b_id END,'Mixed',c.directed,edge_properties);
    END LOOP;

    FOR c IN
        WITH modes(direction, before_edge, after_edge) AS (VALUES
            ('any','-[',']-'),('right','-[',']->'),('left','<-[',']-')
        ) SELECT first.direction AS first_mode, second.direction AS second_mode,
            format('MATCH (:Repeat),(u)%se:Mixed%s(v) MATCH (x)%se%s(y) RETURN u,e,v,x,y',
                first.before_edge,first.after_edge,second.before_edge,second.after_edge) AS source
            FROM modes first CROSS JOIN modes second
    LOOP
        q := c.source;
        empty_q := replace(q,':Repeat',':Missing');
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1,strpos(q,' MATCH ')+1]),q;
        ASSERT pg_temp.mixed_graph_heading('opening65',q),q;
        ASSERT pg_temp.mixed_graph_heading('opening65',empty_q),empty_q;
        ASSERT NOT EXISTS (SELECT FROM gql.request(empty_q)
            t(u gql.typed_node_value,e gql.typed_edge_value,v gql.typed_node_value,
              x gql.typed_node_value,y gql.typed_node_value)),empty_q;
        ASSERT NOT EXISTS (
            WITH edges AS (
                SELECT id,source,target,directed,gql.property_map_send(properties) AS payload
                    FROM opening65.edges WHERE label='Mixed'
            ), orientations AS (
                SELECT *,source AS first_node,target AS second_node,true AS forward FROM edges
                UNION ALL
                SELECT *,target,source,false FROM edges WHERE source<>target
            ), expected AS (
                SELECT a.first_node,a.id,a.second_node,b.first_node,b.second_node,a.directed,
                       CASE WHEN a.directed THEN a.source ELSE least(a.source,a.target) END,
                       CASE WHEN a.directed THEN a.target ELSE greatest(a.source,a.target) END,
                       a.payload,true
                    FROM orientations a JOIN orientations b USING (id) CROSS JOIN generate_series(1,2)
                    WHERE (c.first_mode='any' OR a.directed AND (a.source=a.target OR a.forward=(c.first_mode='right')))
                      AND (c.second_mode='any' OR b.directed AND (b.source=b.target OR b.forward=(c.second_mode='right')))
            ), actual AS (
                SELECT (u).id,(e).id,(v).id,(x).id,(y).id,(e).directed,
                       CASE WHEN (e).directed THEN (e).source ELSE least((e).source,(e).target) END,
                       CASE WHEN (e).directed THEN (e).target ELSE greatest((e).source,(e).target) END,
                       gql.property_map_send((e).properties),
                       (u).graph='opening65' AND (v).graph='opening65' AND (x).graph='opening65'
                           AND (y).graph='opening65' AND (e).graph='opening65' AND (e).label='Mixed'
                    FROM gql.request(q) t(u gql.typed_node_value,e gql.typed_edge_value,v gql.typed_node_value,
                        x gql.typed_node_value,y gql.typed_node_value)
            )
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
        ),q;
    END LOOP;

    -- Compare all three shared identities while independent anonymous
    -- witnesses multiply the incoming rows and the local candidates.
    FOR c IN SELECT * FROM (VALUES
        (' MATCH ',']->',false,true),
        (' OPTIONAL MATCH ',']->',true,true),
        (' MATCH ',']-',false,false),
        (' OPTIONAL MATCH ',']-',true,false)
    ) cases(clause,after_edge,is_optional,directed_only) LOOP
        q := 'MATCH (:Repeat),(u)-[e:Mixed]-(v)' || c.clause
             || '(v)-[e' || c.after_edge || '(u),(:Repeat) RETURN u,e,v';
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN c.is_optional THEN ARRAY[]::integer[] ELSE ARRAY[1] END),q;
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN c.is_optional THEN ARRAY[]::integer[] ELSE ARRAY[1] END,'opening65'),q;
        ASSERT pg_temp.mixed_graph_heading('opening65',q,true),q;
        ASSERT NOT EXISTS (
            WITH edges AS (
                SELECT id,source,target,directed,label,gql.property_map_send(properties) AS payload
                    FROM opening65.edges WHERE label='Mixed'
            ), orientations AS (
                SELECT *,source AS u,target AS v,true AS forward FROM edges
                UNION ALL
                SELECT *,target,source,false FROM edges WHERE source<>target
            ), repetitions AS (
                SELECT id FROM opening65.nodes WHERE labels @> ARRAY['Repeat']
            ), expected AS (
                SELECT incoming.u,incoming.id,incoming.v,incoming.directed,incoming.label,incoming.payload,
                       CASE WHEN incoming.directed THEN incoming.source ELSE least(incoming.source,incoming.target) END,
                       CASE WHEN incoming.directed THEN incoming.target ELSE greatest(incoming.source,incoming.target) END,true
                    FROM orientations incoming CROSS JOIN repetitions outer_witness
                    LEFT JOIN LATERAL (
                        SELECT candidate.id FROM orientations candidate CROSS JOIN repetitions inner_witness
                            WHERE candidate.id=incoming.id AND candidate.u=incoming.v AND candidate.v=incoming.u
                              AND (NOT c.directed_only OR candidate.directed AND candidate.forward)
                    ) matched ON true
                    WHERE c.is_optional OR matched.id IS NOT NULL
            ), actual AS (
                SELECT (u).id,(e).id,(v).id,(e).directed,(e).label,gql.property_map_send((e).properties),
                       CASE WHEN (e).directed THEN (e).source ELSE least((e).source,(e).target) END,
                       CASE WHEN (e).directed THEN (e).target ELSE greatest((e).source,(e).target) END,
                       (u).graph='opening65' AND (e).graph='opening65' AND (v).graph='opening65'
                    FROM gql.request(q) t(u gql.typed_node_value,e gql.typed_edge_value,v gql.typed_node_value)
            )
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
        ),q;
    END LOOP;
END $mixed_graph_model$;

-- §4.3.6. A nullable shared binding can compare with a local candidate
-- without joining it. The OPTIONAL fallback retains each incoming row.
CREATE FUNCTION pg_temp.nullable_match_heading(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_nullable_match_heading' LANGUAGE C STRICT;
DO $nullable_shared_match$
DECLARE
    c record;
    q text;
BEGIN
    PERFORM gql.request('INSERT (:NullableJoinStart)-[:NullableChosen {marker:TRUE}]->(:NullableJoinEnd),
        (:NullableJoinStart)-[:NullableOther {marker:FALSE}]->(:NullableJoinEnd)');
    FOR c IN SELECT * FROM (VALUES
        ('Repeat','Repeat',false,4),('Repeat','Repeat',true,6),
        ('Repeat','Missing',false,0),('Repeat','Missing',true,4),
        ('Missing','Repeat',false,0),('Missing','Repeat',true,0)
    ) cases(outer_label,inner_label,is_optional,expected_rows) LOOP
        q := format('MATCH (:%s),(u:NullableJoinStart)
                     OPTIONAL MATCH (u)-[e:NullableChosen]->(v:NullableJoinEnd)
                     %s (u)-[e]->(v),(:%s) RETURN u,e,v',
            c.outer_label, CASE WHEN c.is_optional THEN 'OPTIONAL MATCH' ELSE 'MATCH' END,
            c.inner_label);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'opening65')),q;
        ASSERT pg_temp.nullable_match_heading('opening65',q,c.is_optional),q;
        ASSERT (
            WITH edges AS (
                SELECT id,source,target,label,directed,gql.property_map_send(properties) AS payload
                    FROM opening65.edges WHERE label IN ('NullableChosen','NullableOther')
            ), incoming AS (
                SELECT u.id AS u,e.id AS e,e.target AS v,e.label,e.directed,e.payload
                    FROM opening65.nodes u CROSS JOIN opening65.nodes outer_witness
                    LEFT JOIN edges e ON e.source=u.id AND e.label='NullableChosen'
                    WHERE u.labels @> ARRAY['NullableJoinStart'] AND outer_witness.labels @> ARRAY[c.outer_label]
            ), expected AS (
                SELECT a.*,true
                    FROM incoming a LEFT JOIN LATERAL (
                        SELECT b.id FROM edges b CROSS JOIN opening65.nodes inner_witness
                            WHERE b.id=a.e AND b.source=a.u AND b.target=a.v AND b.directed
                              AND inner_witness.labels @> ARRAY[c.inner_label]
                    ) matched ON true
                    WHERE c.is_optional OR matched.id IS NOT NULL
            ), actual AS (
                SELECT (u).id,(e).id,(v).id,(e).label,(e).directed,gql.property_map_send((e).properties),
                       (u).graph='opening65' AND ((e).id IS NULL OR (e).graph='opening65')
                           AND ((v).id IS NULL OR (v).graph='opening65')
                    FROM gql.request(q) t(u gql.typed_node_value,e gql.typed_edge_value,v gql.typed_node_value)
            )
            SELECT (SELECT count(*) FROM expected)=c.expected_rows AND NOT EXISTS (
                (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                UNION ALL
                (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
            )
        ),q;
    END LOOP;
END $nullable_shared_match$;
ROLLBACK;

-- §24.2(1), Cor. 1. One root schema, GC04 + GG01. No automatic population.
DO $catalog$
DECLARE
    stmt text := 'CREATE PROPERTY GRAPH /minimum TYPED ANY PROPERTY GRAPH';
    previous oid;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'minimum');
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GC04','GG01']
            FROM gql.flag(stmt));
    -- GRAPH can itself be a catalog name. It must not consume the type or
    -- a following catalog clause as a graph value expression.
    ASSERT (SELECT array_agg(feature_id || '@' || character_position ORDER BY character_position)
                   = ARRAY['GC04@1','GG01@20','GC04@24']
            FROM gql.flag('CREATE GRAPH graph ANY DROP GRAPH graph'));
    PERFORM gql.request('CREATE GRAPH graph ANY CREATE GRAPH property ANY');
    ASSERT (SELECT count(*) = 2 FROM gql.graphs WHERE graph_name IN ('graph','property'));
    PERFORM gql.request('CREATE OR REPLACE PROPERTY GRAPH graph TYPED ANY DROP GRAPH graph DROP GRAPH property');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name IN ('graph','property'));
    PERFORM gql.request(stmt);
    SELECT storage_schema::regnamespace::oid INTO STRICT previous
    FROM gql.graphs WHERE graph_name = 'minimum';
    BEGIN
        PERFORM gql.request('DROP GRAPH ./minimum DROP GRAPH CURRENT_SCHEMA/missing');
        RAISE EXCEPTION 'a missing graph did not abort the catalog statement';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    ASSERT (SELECT storage_schema::regnamespace::oid = previous FROM gql.graphs WHERE graph_name = 'minimum');
    PERFORM gql.request('CREATE OR REPLACE GRAPH HOME_SCHEMA/minimum :: ANY GRAPH');
    ASSERT gql._check_graph('minimum') AND NOT EXISTS (SELECT FROM minimum.nodes);
END $catalog$;

-- §5.3.2.4. GC04 and GG01 have CREATE, REPLACE and DROP. Observe
-- actual storage operations, including attempts that roll back.
BEGIN;
CREATE SEQUENCE public.gql_catalog_step_count;
CREATE FUNCTION public.gql_observe_catalog_order() RETURNS event_trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM nextval('public.gql_catalog_step_count');
    PERFORM set_config('gql_probe.catalog_steps',coalesce(current_setting('gql_probe.catalog_steps',true),'') ||
        CASE TG_TAG WHEN 'CREATE SCHEMA' THEN 'C' ELSE 'D' END,true);
END $$;
CREATE EVENT TRIGGER gql_observe_catalog_order ON ddl_command_start
    WHEN TAG IN ('CREATE SCHEMA','DROP SCHEMA') EXECUTE FUNCTION public.gql_observe_catalog_order();
DO $catalog_order$
DECLARE
    initial boolean;
    live boolean;
    valid boolean;
    q text;
    ops text;
    op text;
    run text[];
    guard_id oid;
    before_id oid;
    first_step bigint;
    clauses text[] := ARRAY['CREATE GRAPH /eval_subject ANY',
        'CREATE OR REPLACE PROPERTY GRAPH HOME_SCHEMA/eval_subject TYPED ANY GRAPH',
        'DROP GRAPH ./eval_subject'];
BEGIN
    PERFORM gql.request('CREATE GRAPH eval_guard ANY');
    PERFORM gql.request('USE eval_guard INSERT (:Keep)');
    guard_id := 'eval_guard._graph'::regclass;
    FOR initial IN VALUES (false),(true) LOOP
        IF initial THEN
            PERFORM gql.request('CREATE GRAPH eval_subject ANY');
            PERFORM gql.request('USE eval_subject INSERT (:A {k:1})-[:E]->(:B)');
            before_id := 'eval_subject._graph'::regclass;
        END IF;
        -- Every operation and every pair from either initial state.
        FOR run IN
            SELECT ARRAY[a] FROM unnest(clauses) a
            UNION ALL
            SELECT ARRAY[a,b] FROM unnest(clauses) a CROSS JOIN unnest(clauses) b
        LOOP
            live := initial;
            ops := '';
            q := '';
            valid := true;
            FOREACH op IN ARRAY run LOOP
                q := q || ' ' || op;
                IF op=clauses[3] THEN
                    valid := valid AND live;
                    live := false;
                    ops := ops || 'D';
                ELSE
                    valid := valid AND (NOT live OR op=clauses[2]);
                    ops := ops || CASE WHEN live THEN 'DC' ELSE 'C' END;
                    live := true;
                END IF;
            END LOOP;
            ASSERT (SELECT count(*) FILTER (WHERE feature_id='GC04')=cardinality(run)
                       AND count(*) FILTER (WHERE feature_id='GG01')=
                           cardinality(array_remove(run,clauses[3]))
                       AND bool_and(feature_id IN ('GC04','GG01')) FROM gql.flag(q)),q;
            BEGIN
                PERFORM set_config('gql_probe.catalog_steps','',true);
                first_step := nextval('public.gql_catalog_step_count');
                BEGIN
                    PERFORM gql.request(q);
                    ASSERT valid,q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    ASSERT NOT valid,q || ' ' || SQLERRM;
                END;
                IF valid THEN
                    ASSERT current_setting('gql_probe.catalog_steps')=ops,q || ' ' || current_setting('gql_probe.catalog_steps');
                    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name='eval_subject')=live,q;
                    IF live THEN
                        ASSERT to_regclass('eval_subject._graph') IS DISTINCT FROM before_id,q;
                        ASSERT gql._check_graph('eval_subject');
                        ASSERT NOT EXISTS (SELECT FROM eval_subject.nodes);
                        ASSERT NOT EXISTS (SELECT FROM eval_subject.edges);
                    ELSE
                        ASSERT to_regnamespace('eval_subject') IS NULL;
                    END IF;
                ELSE
                    -- nextval survives exception rollback, unlike DDL.
                    ASSERT currval('public.gql_catalog_step_count')=first_step,q;
                    ASSERT to_regclass('eval_subject._graph') IS NOT DISTINCT FROM before_id,q;
                    IF initial THEN
                        ASSERT (SELECT count(*)=2 FROM eval_subject.nodes);
                        ASSERT (SELECT count(*)=1 FROM eval_subject.edges);
                    END IF;
                END IF;
                ASSERT 'eval_guard._graph'::regclass=guard_id;
                ASSERT (SELECT count(*)=1 AND bool_and(labels=ARRAY['Keep']) FROM eval_guard.nodes);
                -- Restore the same initial state for the next sequence.
                RAISE SQLSTATE 'P9999';
            EXCEPTION WHEN SQLSTATE 'P9999' THEN NULL;
            END;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'CREATE OR REPLACE GRAPH eval_subject ANY CREATE GRAPH bad ANY PROPERTY',
        'DROP GRAPH eval_subject CREATE GRAPH bad',
        'DROP GRAPH eval_subject CREATE GRAPH bad ANY DROP GRAPH ../bad'
    ] LOOP
        first_step := nextval('public.gql_catalog_step_count');
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'accepted invalid suffix in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        ASSERT currval('public.gql_catalog_step_count')=first_step,q;
    END LOOP;
END $catalog_order$;
ROLLBACK;

-- §21.1. Application names are independent of the spelling used to quote
-- them. A graph can also be distinguished by case or Unicode composition.
DO $catalog_names$
DECLARE
    item record;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('Náme','"N\u00E1me"','`Náme`'),('náme','`náme`','náme'),
        (U&'Na\0301me','"Na\u0301me"',U&'Na\0301me'),
        ('TYPE','"TYPE"','`TYPE`'),('a b','`a b`','"a\u0020b"')
    ) AS cases(decoded,spelling,alternate) LOOP
        PERFORM gql.request('CREATE GRAPH /' || item.spelling || ' ANY GRAPH');
        ASSERT (SELECT count(*) = 1 FROM gql.graphs WHERE graph_name = item.decoded);
        PERFORM gql.request('DROP GRAPH /' || item.alternate);
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = item.decoded);
    END LOOP;
    PERFORM gql.request('CREATE GRAPH NÁME ANY GRAPH CREATE GRAPH náme ANY GRAPH CREATE GRAPH "na\u0301me" ANY GRAPH');
    ASSERT (SELECT count(DISTINCT storage_schema) = 3 FROM gql.graphs
            WHERE graph_name IN ('NÁME','náme',U&'na\0301me'));
    PERFORM gql.request('DROP GRAPH `NÁME` DROP GRAPH náme DROP GRAPH "na\u0301me"');
END $catalog_names$;

-- §§11.1, 16.2, 17.1, 21.1. Neither a target nor a binding alone
-- introduces an object expression. Each explicit USE does.
DO $name_scope$
DECLARE
    q text;
    saved oid;
    item record;
BEGIN
    q := 'CREATE GRAPH /scope_graph ANY';
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GC04','GG01']
            FROM gql.flag(q));
    PERFORM gql.request(q);
    saved := 'scope_graph._graph'::regclass::oid;
    q := 'MATCH (scope_graph) RETURN scope_graph';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]);
    q := '/* 語 */ uSe scope_graph RETURN 1 AS k NEXT USE minimum RETURN k';
    ASSERT (SELECT array_agg(character_position ORDER BY character_position) =
                   ARRAY[strpos(q,'uSe'), strpos(q,'USE')] FROM gql.flag(q) WHERE feature_id='GQ01');
    ASSERT (SELECT count(*)=1 FROM gql.flag(q) WHERE feature_id='GT03');
    FOR item IN VALUES ('USE CURRENT_GRAPH RETURN 1 AS n','GQ01'),
                       ('USE /scope_graph MATCH (n) RETURN n','GQ01'),
                       ('USE "scope_graph" RETURN 1 AS n','GQ01'),
                       ('SESSION SET GRAPH scope_graph','GS17'),
                       ('RETURN GRAPH scope_graph AS g','GE01'),
                       ('RETURN TABLE scope_graph AS t','GE02')
    LOOP
        ASSERT (SELECT count(*)=1 FROM gql.flag(item.column1) WHERE feature_id=item.column2),item.column1;
    END LOOP;
    -- Slashes and periods *inside* a delimited graph name are data.
    PERFORM gql.request('CREATE GRAPH /"scope_graph/child" ANY CREATE GRAPH /"scope_graph.child" ANY');
    FOR q IN VALUES ('DROP GRAPH /scope_graph/child'),
                    ('DROP GRAPH /"scope_graph"/"child"'),
                    ('DROP GRAPH /"scope_graph".child'),
                    ('DROP GRAPH /"scope_graph/child".scope_graph'),
                    ('DROP GRAPH ../"scope_graph"/child'),
                    ('CREATE GRAPH /"scope_graph"/"scope_graph"/child ANY')
    LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'unexpected catalog resolution in %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT 'scope_graph._graph'::regclass::oid=saved;
    ASSERT (SELECT count(*)=2 FROM gql.graphs WHERE graph_name IN ('scope_graph/child','scope_graph.child'));
    PERFORM gql.request('DROP GRAPH ./`scope_graph/child` DROP GRAPH HOME_SCHEMA/"scope_graph.child" DROP GRAPH scope_graph');
END $name_scope$;

-- §§4.3.3 and 5.3.3. A host rename can shadow a mapped graph without
-- touching its schema or its logical-name marker. No operation should
-- silently choose the direct graph or redirect an existing reference.
DO $descriptor_dictionary$
DECLARE
    alias_name name;
    old_id oid;
    other_id oid;
    q text;
    n bigint;
    stmt constant text := ' MATCH (:A)-[:L]->(:B) RETURN COUNT(*) AS k GROUP BY ()';
BEGIN
    CREATE SCHEMA shadowed;
    PERFORM gql.request('CREATE GRAPH shadowed ANY CREATE GRAPH direct_graph ANY');
    PERFORM gql.request('SESSION SET GRAPH shadowed SESSION SET GRAPH $saved = CURRENT_GRAPH');
    PERFORM gql.request('INSERT (:A {v:1})-[:L {v:2}]->(:B {v:3})');
    SELECT storage_schema INTO STRICT alias_name FROM gql.graphs WHERE graph_name='shadowed';
    ASSERT alias_name <> 'shadowed';
    old_id := format('%I._graph',alias_name)::regclass;
    other_id := 'direct_graph._graph'::regclass;
    ASSERT old_id <> other_id;
    ALTER SCHEMA shadowed RENAME TO unrelated_schema;
    ASSERT (SELECT k=1 FROM gql.request('USE $saved' || stmt) AS t(k bigint));
    ALTER SCHEMA direct_graph RENAME TO shadowed;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name='shadowed');
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name='minimum');
    FOREACH q IN ARRAY ARRAY[
        'USE shadowed' || stmt, 'USE $saved' || stmt, 'USE CURRENT_GRAPH' || stmt,
        'SESSION SET GRAPH shadowed', 'INSERT (:C)', 'USE $saved INSERT (:C)',
        'CREATE GRAPH shadowed ANY', 'CREATE OR REPLACE GRAPH shadowed ANY',
        'CREATE GRAPH IF NOT EXISTS shadowed ANY', 'DROP GRAPH IF EXISTS shadowed',
        'DROP GRAPH shadowed'
    ] LOOP
        BEGIN
            IF q LIKE '%COUNT(*)%' THEN
                PERFORM * FROM gql.request(q) AS t(k bigint);
            ELSE
                PERFORM gql.request(q);
            END IF;
            RAISE EXCEPTION 'ambiguous descriptor resolved by %',q;
        EXCEPTION WHEN SQLSTATE '55000' THEN
            ASSERT SQLERRM LIKE 'multiple storage schemas%';
        END;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.query('shadowed', 'MATCH (n) RETURN n') AS t(n jsonb);
        RAISE EXCEPTION 'ambiguous SQL access accepted';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    ALTER SCHEMA shadowed RENAME TO direct_graph;
    ASSERT (SELECT count(*)=1 FROM gql.graphs WHERE graph_name='shadowed' AND storage_schema=alias_name);
    ASSERT format('%I._graph',alias_name)::regclass::oid=old_id;
    ASSERT 'direct_graph._graph'::regclass::oid=other_id;
    ASSERT NOT EXISTS (SELECT FROM direct_graph.nodes);
    EXECUTE format('SELECT count(*) FROM %I.nodes',alias_name) INTO n;
    ASSERT n=2;
    ASSERT (SELECT k=1 FROM gql.request('USE $saved' || stmt) AS t(k bigint));
    ASSERT (SELECT ok FROM gql.request(
        'USE shadowed MATCH (x:A)-[y:L]->(z:B) RETURN x.v=1 AND y.v=2 AND z.v=3 AS ok'
    ) AS t(ok boolean));
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH shadowed DROP GRAPH direct_graph');
    DROP SCHEMA unrelated_schema;
END $descriptor_dictionary$;

-- §§4.3.3 and 5.3.3. Host edits cannot make two mapped sites
-- interchangeable, even when the primary alias is absent.
DO $alias_dictionary$
DECLARE
    original name;
    retry_name name;
    later_name name;
    marker text;
    q text;
    k integer;
BEGIN
    CREATE SCHEMA occupied_site;
    PERFORM gql.request('CREATE GRAPH occupied_site ANY CREATE GRAPH site_peer ANY');
    PERFORM gql.request('SESSION SET GRAPH occupied_site SESSION SET GRAPH $saved = CURRENT_GRAPH');
    PERFORM gql.request('INSERT (:Original)');
    SELECT storage_schema INTO STRICT original FROM gql.graphs WHERE graph_name='occupied_site';
    retry_name := left(original,length(original)-9)||'_00000008';
    later_name := left(original,length(original)-9)||'_fffffffe';
    marker := col_description(format('%I._graph',original)::regclass,1);
    ASSERT marker = 'pggql logical graph: occupied_site';
    EXECUTE format('ALTER SCHEMA site_peer RENAME TO %I',retry_name);
    FOR k IN 1..2 LOOP
        IF k=2 THEN EXECUTE format('ALTER SCHEMA %I RENAME TO %I',original,later_name); END IF;
        ASSERT (SELECT count(*)=1 FROM gql.graphs WHERE graph_name='occupied_site');
        -- No schema change here: editing a comment alone introduces a duplicate.
        EXECUTE format('COMMENT ON COLUMN %I._graph.format IS %L',retry_name,marker);
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name='occupied_site');
        ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name='minimum');
        FOREACH q IN ARRAY ARRAY['DROP GRAPH occupied_site','CREATE OR REPLACE GRAPH occupied_site ANY',
                                  'USE occupied_site INSERT (:Wrong)','USE $saved INSERT (:Wrong)','INSERT (:Wrong)']
        LOOP
            BEGIN
                PERFORM gql.request(q);
                RAISE EXCEPTION 'resolved duplicate aliases in %',q;
            EXCEPTION WHEN SQLSTATE '55000' THEN
                ASSERT SQLERRM LIKE 'multiple storage schemas%';
            END;
        END LOOP;
        EXECUTE format('COMMENT ON COLUMN %I._graph.format IS NULL',retry_name);
        ASSERT (SELECT count(*)=1 FROM gql.graphs WHERE graph_name='occupied_site');
    END LOOP;
    EXECUTE format('ALTER SCHEMA %I RENAME TO site_peer',retry_name);
    ASSERT NOT EXISTS (SELECT FROM site_peer.nodes);
    EXECUTE format('ALTER SCHEMA %I RENAME TO wrong_name',later_name);
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name='wrong_name');
    FOREACH q IN ARRAY ARRAY['DROP GRAPH wrong_name','USE wrong_name INSERT (:Wrong)','INSERT (:Wrong)']
    LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'renamed marked schema accepted by %',q;
        EXCEPTION WHEN SQLSTATE '55000' THEN
            ASSERT SQLERRM LIKE 'invalid GQL graph name metadata%';
        END;
    END LOOP;
    EXECUTE format('ALTER SCHEMA wrong_name RENAME TO %I',original);
    EXECUTE format('COMMENT ON COLUMN %I._graph.format IS NULL',original);
    FOREACH q IN ARRAY ARRAY['INSERT (:Wrong)','USE $saved INSERT (:Wrong)'] LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'lost logical name silently rebound in %',q;
        EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
        END;
    END LOOP;
    EXECUTE format('COMMENT ON COLUMN %I._graph.format IS %L',original,marker);
    ASSERT (SELECT k1=1 FROM gql.request('USE $saved MATCH (n) RETURN COUNT(*) AS k1 GROUP BY ()') AS t(k1 bigint));
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH occupied_site DROP GRAPH site_peer');
    DROP SCHEMA occupied_site;
END $alias_dictionary$;

-- §§5.3.2.3 and 5.3.3. PostgreSQL event triggers can run inside a
-- single catalog action, after annotation has pinned its target.
BEGIN;
CREATE SCHEMA hold_site;
CREATE SCHEMA empty_site;
CREATE TABLE empty_site._graph (v integer);
CREATE FUNCTION empty_site._record_adjacency() RETURNS integer LANGUAGE SQL RETURN 1;
CREATE SCHEMA spare_schema;
CREATE FUNCTION public.gql_swap_storage() RETURNS event_trigger LANGUAGE plpgsql AS $$
DECLARE
    action text := current_setting('site_probe.action',true);
BEGIN
    IF action IS NULL OR action='' OR TG_TAG<>current_setting('site_probe.tag',true) THEN RETURN; END IF;
    IF TG_TAG='CREATE TRIGGER' AND NOT EXISTS (
        SELECT FROM pg_trigger WHERE tgrelid=to_regclass('create_site._adj_delta') AND tgname='no_truncate'
    ) THEN RETURN; END IF;
    PERFORM set_config('site_probe.action','',true);
    CASE action
    WHEN 'create' THEN
        ALTER SCHEMA create_site RENAME TO displaced_site;
        ALTER SCHEMA protected_site RENAME TO create_site;
    WHEN 'swap' THEN
        ALTER SCHEMA drop_site RENAME TO displaced_site;
        ALTER SCHEMA protected_site RENAME TO drop_site;
    WHEN 'double' THEN
        PERFORM gql.execute_ddl('DROP GRAPH drop_site');
        ALTER SCHEMA protected_site RENAME TO drop_site;
    WHEN 'table' THEN
        ALTER TABLE drop_site._graph SET SCHEMA hold_site;
        ALTER TABLE empty_site._graph SET SCHEMA drop_site;
    WHEN 'function' THEN
        ALTER FUNCTION drop_site._record_adjacency() SET SCHEMA hold_site;
        ALTER FUNCTION empty_site._record_adjacency() SET SCHEMA drop_site;
    WHEN 'schema' THEN
        ALTER SCHEMA drop_site RENAME TO displaced_site;
        ALTER SCHEMA spare_schema RENAME TO drop_site;
    WHEN 'unrelated' THEN
        PERFORM gql.execute_ddl('DROP GRAPH nested_site');
        DROP TABLE empty_site._graph;
    WHEN 'exception' THEN
        ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name='prior_action');
        RAISE EXCEPTION 'trigger failure';
    END CASE;
END $$;
CREATE EVENT TRIGGER gql_swap_create ON ddl_command_end
    WHEN TAG IN ('CREATE TRIGGER') EXECUTE FUNCTION public.gql_swap_storage();
CREATE EVENT TRIGGER gql_swap_drop ON ddl_command_start
    WHEN TAG IN ('DROP TABLE','DROP FUNCTION','DROP SCHEMA') EXECUTE FUNCTION public.gql_swap_storage();
DO $catalog_action$
DECLARE
    item record;
    old_id oid;
    keep_id oid;
BEGIN
    PERFORM gql.request('CREATE GRAPH protected_site ANY CREATE GRAPH drop_site ANY CREATE GRAPH nested_site ANY');
    PERFORM gql.request('USE protected_site INSERT (:Survivor)');
    old_id := 'drop_site._graph'::regclass;
    keep_id := 'protected_site._graph'::regclass;
    FOR item IN VALUES
        ('create','CREATE TRIGGER','CREATE GRAPH create_site ANY DROP GRAPH create_site'),
        ('swap','DROP TABLE','DROP GRAPH drop_site'),
        ('swap','DROP TABLE','CREATE OR REPLACE GRAPH drop_site ANY'),
        ('double','DROP TABLE','DROP GRAPH drop_site'),
        ('table','DROP TABLE','DROP GRAPH drop_site'),
        ('function','DROP FUNCTION','DROP GRAPH drop_site'),
        ('schema','DROP SCHEMA','DROP GRAPH drop_site')
    LOOP
        BEGIN
            PERFORM set_config('site_probe.action',item.column1,true);
            PERFORM set_config('site_probe.tag',item.column2,true);
            PERFORM gql.request(item.column3);
            RAISE EXCEPTION 'catalog action changed its target in %',item.column1;
        EXCEPTION WHEN serialization_failure THEN
            ASSERT SQLERRM LIKE 'GQL graph %changed during %',SQLERRM;
        END;
        ASSERT to_regnamespace('create_site') IS NULL AND to_regnamespace('displaced_site') IS NULL;
        ASSERT 'drop_site._graph'::regclass::oid=old_id AND 'protected_site._graph'::regclass::oid=keep_id;
        ASSERT (SELECT count(*)=1 FROM protected_site.nodes);
    END LOOP;
    PERFORM set_config('site_probe.tag','DROP TABLE',true);
    BEGIN
        PERFORM set_config('site_probe.action','exception',true);
        -- This failure occurs during execution after the first action,
        -- not during the up-front validation of catalog names.
        PERFORM gql.request('CREATE GRAPH prior_action ANY DROP GRAPH drop_site');
        RAISE EXCEPTION 'event trigger error ignored';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM='trigger failure',SQLERRM;
    END;
    ASSERT to_regnamespace('prior_action') IS NULL AND 'drop_site._graph'::regclass::oid=old_id;
    PERFORM set_config('site_probe.action','unrelated',true);
    PERFORM gql.request('DROP GRAPH drop_site');
    ASSERT to_regnamespace('drop_site') IS NULL AND to_regnamespace('nested_site') IS NULL;
    ASSERT to_regclass('empty_site._graph') IS NULL;
    ASSERT 'protected_site._graph'::regclass::oid=keep_id;
    PERFORM gql.request('CREATE GRAPH drop_site ANY DROP GRAPH drop_site');
    ASSERT to_regnamespace('drop_site') IS NULL;
END $catalog_action$;
ROLLBACK;

-- §§5.3.2.3, 5.3.3. A newly stamped metadata row can still be an
-- older object created in the same transaction. COPY must also retain
-- the original source across all DDL for the destination.
BEGIN;
CREATE FUNCTION public.gql_swap_creation() RETURNS event_trigger LANGUAGE plpgsql AS $$
DECLARE
    action text := current_setting('site_probe.create_action',true);
BEGIN
    IF action IS NULL OR action='' THEN RETURN; END IF;
    IF action='late' THEN
        IF TG_TAG<>'ALTER TABLE' OR NOT EXISTS (
            SELECT FROM pg_attribute WHERE attrelid=to_regclass('test_create._graph')
                AND attname='_type_declaration'
        ) THEN RETURN; END IF;
    ELSIF TG_TAG<>'CREATE TRIGGER' OR NOT EXISTS (
        SELECT FROM pg_trigger WHERE tgrelid=to_regclass('test_create._adj_delta') AND tgname='no_truncate'
    ) THEN RETURN; END IF;
    PERFORM set_config('site_probe.create_action','',true);
    CASE action
    WHEN 'copy' THEN
        ALTER SCHEMA old_schema RENAME TO displaced_schema;
        ALTER SCHEMA safe_schema RENAME TO old_schema;
    WHEN 'relation' THEN
        ALTER TABLE test_create._adj_delta RENAME TO saved_delta;
        CREATE TABLE test_create._adj_delta (v integer);
    WHEN 'nested' THEN
        PERFORM gql._check_graph_catalog_name('test_create',true);
        PERFORM gql.execute_ddl('CREATE GRAPH child_schema ANY DROP GRAPH child_schema');
        BEGIN
            PERFORM gql.execute_ddl('CREATE GRAPH child_schema ANY');
            RAISE EXCEPTION 'cancel nested creation';
        EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM='cancel nested creation',SQLERRM;
        END;
    WHEN 'early','late' THEN
        IF action='early' THEN COMMENT ON COLUMN safe_schema._graph.generation IS NULL; END IF;
        ALTER SCHEMA test_create RENAME TO displaced_schema;
        ALTER SCHEMA safe_schema RENAME TO test_create;
    END CASE;
END $$;
CREATE EVENT TRIGGER gql_swap_create ON ddl_command_end
    WHEN TAG IN ('CREATE TRIGGER','ALTER TABLE') EXECUTE FUNCTION public.gql_swap_creation();
DO $catalog_creation$
DECLARE
    action text;
    safe_id oid;
    old_id oid;
BEGIN
    PERFORM gql.request('CREATE GRAPH safe_schema ANY CREATE GRAPH old_schema ANY');
    PERFORM gql.request('USE safe_schema INSERT (:Safe)');
    PERFORM gql.request('USE old_schema INSERT (:Old)');
    safe_id := 'safe_schema._graph'::regclass;
    old_id := 'old_schema._graph'::regclass;
    FOREACH action IN ARRAY ARRAY['early','late','relation','copy']
    LOOP
        BEGIN
            PERFORM set_config('site_probe.create_action',action,true);
            CASE action
            WHEN 'early' THEN PERFORM gql.request('CREATE GRAPH test_create ANY DROP GRAPH test_create');
            WHEN 'late' THEN PERFORM gql.execute_ddl('CREATE GRAPH test_create GRAPH { (:Safe) }');
            WHEN 'relation' THEN PERFORM gql.request('CREATE GRAPH test_create ANY');
            WHEN 'copy' THEN PERFORM gql.execute_ddl('CREATE GRAPH test_create ANY AS COPY OF old_schema');
            END CASE;
            RAISE EXCEPTION 'accepted a different graph during creation in %',action;
        EXCEPTION WHEN serialization_failure THEN
            ASSERT SQLERRM LIKE 'GQL graph %changed during creation',SQLERRM;
        END;
        ASSERT to_regnamespace('test_create') IS NULL AND to_regnamespace('displaced_schema') IS NULL;
        ASSERT 'safe_schema._graph'::regclass::oid=safe_id AND 'old_schema._graph'::regclass::oid=old_id;
        ASSERT (SELECT count(*)=1 FROM safe_schema.nodes);
    END LOOP;
    PERFORM set_config('site_probe.create_action','nested',true);
    PERFORM gql.execute_ddl('CREATE GRAPH test_create ANY AS COPY OF old_schema');
    ASSERT to_regnamespace('child_schema') IS NULL;
    ASSERT (SELECT count(*)=1 AND bool_and(labels=ARRAY['Old']) FROM test_create.nodes);
    ASSERT current_setting('site_probe.create_action')='';
    PERFORM gql.request('DROP GRAPH test_create');
    PERFORM gql.request('SESSION CLOSE');
END $catalog_creation$;
ROLLBACK;

-- §§4.3.1, 4.3.3, 4.4.4, 5.3.3, 11.2. Compare references inside GQL.
-- Equal SQL renderings of independent referents must not collapse them.
DO $table_identity$
DECLARE
    data_row jsonb := '[{"a":1}]';
    cmd text;
    select_grouping text := current_setting('pg_gql.legacy_select_grouping');
BEGIN
    PERFORM gql.request('CREATE GRAPH table_identity ANY');
    PERFORM gql.execute_ddl('CREATE GRAPH table_identity_copy ANY AS COPY OF table_identity');
    PERFORM gql.request('SESSION SET GRAPH table_identity
                         SESSION SET GRAPH $saved = CURRENT_GRAPH SESSION SET GRAPH $snapshot = $saved
                         SESSION SET GRAPH $dup = table_identity_copy
                         SESSION SET TABLE $t = TABLE { RETURN 1 AS a }
                         SESSION SET TABLE $u = $t
                         SESSION SET TABLE $v = TABLE { RETURN 1 AS a }
                         SESSION SET TABLE $with_null = TABLE { RETURN NULL AS a }
                         SESSION SET TABLE $null_alias = $with_null');
    ASSERT (SELECT eq AND NOT copied AND aliases AND NOT fresh FROM gql.request(
        'RETURN $saved = $snapshot AS eq, $saved = $dup AS copied,
                TABLE $t = TABLE $u AS aliases, $t = $v AS fresh')
        r(eq bool, copied bool, aliases bool, fresh bool));
    -- Equal rows do not make a new constant TABLE refer to the
    -- same object as a session table parameter.
    ASSERT (SELECT NOT literal_left AND NOT literal_right AND NOT picked
                   AND fresh_rows=data_row AND stored_rows=data_row
            FROM gql.request('RETURN TABLE { RETURN 1 AS a } = TABLE $t AS literal_left,
              TABLE $t = TABLE { RETURN 1 AS a } AS literal_right,
              CASE TABLE { RETURN 1 AS a } WHEN TABLE $t THEN TRUE ELSE FALSE END AS picked,
              TABLE { RETURN 1 AS a } AS fresh_rows,TABLE $t AS stored_rows')
            r(literal_left bool,literal_right bool,picked bool,fresh_rows jsonb,stored_rows jsonb));
    ASSERT (SELECT NOT same_object AND self_match AND forwarded FROM gql.request(
        'RETURN TABLE { RETURN 1 AS a } AS first_ref, TABLE $t AS second_ref NEXT
         RETURN first_ref=second_ref AS same_object, first_ref=first_ref AS self_match,
                second_ref=TABLE $u AS forwarded')
        r(same_object bool,self_match bool,forwarded bool));
    -- §19.3 GR 3 h). A TABLE comparison uses the referent's identity
    -- even when its contents have another heading or include NULL.
    ASSERT (SELECT NOT left_eq AND NOT right_eq AND left_ne AND right_ne AND chosen AND same_ref
            FROM gql.request('RETURN TABLE { RETURN FALSE AS b }=TABLE $t AS left_eq,
              TABLE $t=TABLE { RETURN FALSE AS b } AS right_eq,
              TABLE { RETURN 1 AS a,2 AS b }<>TABLE $t AS left_ne,
              TABLE $t<>TABLE { RETURN 1 AS a,2 AS b } AS right_ne,
              CASE TABLE $t WHEN TABLE { RETURN FALSE AS b } THEN FALSE ELSE TRUE END AS chosen,
              CASE TABLE $with_null WHEN TABLE $null_alias THEN TRUE ELSE FALSE END AS same_ref')
            r(left_eq bool,right_eq bool,left_ne bool,right_ne bool,chosen bool,same_ref bool));
    ASSERT (SELECT left_unknown IS NULL AND right_unknown IS NULL AND both_unknown IS NULL AND hit
            FROM gql.request('RETURN (CASE WHEN FALSE THEN TABLE $t END)=TABLE { RETURN 1 AS b } AS left_unknown,
              TABLE { RETURN 1 AS b }<>(CASE WHEN FALSE THEN TABLE $t END) AS right_unknown,
              (CASE WHEN FALSE THEN TABLE $t END)=(CASE WHEN FALSE THEN TABLE $u END) AS both_unknown,
              CASE CASE WHEN FALSE THEN TABLE $t END WHEN TABLE { RETURN 1 AS b } THEN FALSE
                   WHEN IS NULL THEN TRUE ELSE FALSE END AS hit')
            r(left_unknown bool,right_unknown bool,both_unknown bool,hit bool));
    ASSERT (SELECT retained AND separate_ref FROM gql.request(
        'RETURN TABLE $with_null AS a,TABLE $null_alias AS b,TABLE { RETURN FALSE AS z } AS c
         NEXT RETURN a=b AS retained,a<>c AS separate_ref') r(retained bool,separate_ref bool));
    ASSERT (SELECT same_ref AND retained AND missing FROM gql.request(
        'RETURN NULLIF(TABLE $t,TABLE $u) IS NULL AS same_ref,
           NULLIF(TABLE $t,TABLE { RETURN FALSE AS b })=TABLE $t AS retained,
           NULLIF(CASE WHEN FALSE THEN TABLE $u END,TABLE $t) IS NULL AS missing')
        r(same_ref bool,retained bool,missing bool));
    ASSERT (SELECT NOT equal_lists AND chosen FROM gql.request(
        'RETURN [1,2,3]=[4,5,3] AS equal_lists,
           CASE [1,2,3] WHEN [4,5,3] THEN FALSE ELSE TRUE END AS chosen')
        r(equal_lists bool,chosen bool));
    ASSERT (SELECT equal_lists AND chosen FROM gql.request(
        'RETURN [1,2,3]=[1,2,3] AS equal_lists,
           CASE [1,2,3] WHEN [1,2,3] THEN TRUE ELSE FALSE END AS chosen')
        r(equal_lists bool,chosen bool));
    ASSERT (SELECT eq AND NOT copied AND NOT same_rows AND p=data_row FROM gql.request(
        'RETURN $t AS x, TABLE $u AS y, $v AS z NEXT YIELD x,y,z
         RETURN x=y AS eq, x=z AS copied,
                TABLE { RETURN 1 AS a } = TABLE { RETURN 1 AS a } AS same_rows, x AS p')
        r(eq bool, copied bool, same_rows bool, p jsonb));
    ASSERT (SELECT ok AND v=data_row FROM gql.request(
        'LET x = TABLE { RETURN 1 AS a } RETURN x=x AS ok, x AS v') r(ok bool,v jsonb));
    ASSERT (SELECT ok AND v=data_row FROM gql.request(
        'RETURN TABLE { RETURN 1 AS a } AS x NEXT RETURN x=x AS ok, x AS v') r(ok bool,v jsonb));
    ASSERT (SELECT count(*)=2 AND bool_and(x=data_row) FROM gql.request(
        'RETURN $t AS x UNION RETURN $u AS x UNION RETURN $v AS x') r(x jsonb));
    ASSERT (SELECT eq AND typed AND NOT is_list AND v=data_row FROM gql.request(
        'RETURN RECORD {t:$t} AS x NEXT RETURN x.t=$u AS eq, x.t IS TYPED TABLE {a INT} AS ok,
         x.t IS TYPED LIST<ANY>[3] AS is_list, x.t AS v') r(eq bool,typed bool,is_list bool,v jsonb));
    ASSERT (SELECT eq FROM gql.request('RETURN RECORD {t:$t}.t=$u AS eq') r(eq bool));
    ASSERT (SELECT plain AND ok AND NOT other AND NOT is_list FROM gql.request(
        'RETURN [$t] AS x NEXT RETURN x AS y NEXT RETURN y IS TYPED LIST<TABLE> AS plain,
         y IS TYPED LIST<TABLE {a INT}> AS ok,
         y IS TYPED LIST<TABLE {a STRING}> AS other, y IS TYPED LIST<LIST<ANY>[3]> AS is_list')
        r(plain bool,ok bool,other bool,is_list bool));
    ASSERT (SELECT ok AND NOT other FROM gql.request(
        'RETURN RECORD {r:[$t]} AS x NEXT RETURN x IS TYPED RECORD {r LIST<TABLE {a INT}>} AS ok,
         x IS TYPED RECORD {r LIST<TABLE {a STRING}>} AS other') r(ok bool,other bool));
    ASSERT (SELECT count(*)=3 AND bool_and(x=data_row) FROM gql.request(
        'FOR n IN [1,2,3] RETURN DISTINCT TABLE { RETURN 1 AS a } AS x') r(x jsonb));
    ASSERT (SELECT count(*)=1 AND bool_and(x=data_row) FROM gql.request(
        'FOR n IN [1,2,3] RETURN DISTINCT $u AS x') r(x jsonb));
    -- Force the projection store past work_mem. A separate JSONB
    -- column must pass through intact, including on spilled tuples.
    PERFORM set_config('work_mem','64kB',true);
    cmd := 'FOR n IN [' || repeat('1,',79) || '1] RETURN TABLE { RETURN 1 AS a } AS x, [' ||
           quote_literal(repeat('z',2048)) || '] AS y';
    ASSERT (SELECT count(*)=80 AND bool_and(x=data_row AND y=jsonb_build_array(repeat('z',2048)))
            FROM gql.request(cmd) r(x jsonb,y jsonb));
    ASSERT (SELECT ok AND NOT bad AND nr='{"k":[[{"a":1}]]}'
            AND untouched='[{"a":1},"01234567890123456789012345678901","1234"]'
        FROM gql.request('RETURN $u IS TYPED TABLE {a INT} AS ok,
                         $u IS TYPED TABLE {a STRING} AS bad, RECORD {k:[$t]} AS nr,
                         [RECORD {a:1},"01234567890123456789012345678901","1234"] AS untouched')
        r(ok bool,bad bool,nr jsonb,untouched jsonb));
    -- Nested TABLE results preserve list order and expose only their rows.
    ASSERT (SELECT payload='{"items":[[{"a":2}],[{"a":1}]],"tail":[9,7]}'::jsonb
        FROM gql.request('RETURN RECORD {items:[TABLE { RETURN 2 AS a },TABLE { RETURN 1 AS a }],
                                         tail:[9,7]} AS payload') r(payload jsonb));
    PERFORM gql.request('INSERT (:LetRow {k:1}),(:LetRow {k:2}),(:LetRow {k:3})');
    ASSERT (SELECT count(*)=3 AND bool_and(hit) FROM gql.request(
        'MATCH (n:LetRow) WHERE TABLE $t <> TABLE { RETURN FALSE AS b }
         RETURN CASE TABLE $t WHEN TABLE { RETURN FALSE AS b } THEN FALSE ELSE TRUE END AS hit') r(hit bool));
    FOREACH cmd IN ARRAY ARRAY['FOR n IN [1,1,1]', 'MATCH (n:LetRow)'] LOOP
        ASSERT (SELECT count(*)=3 AND bool_and(x=data_row) FROM gql.request(
            cmd || ' LET x = TABLE { RETURN 1 AS a } RETURN DISTINCT x') r(x jsonb)),cmd;
        ASSERT (SELECT count(*)=3 AND bool_and(ok) FROM gql.request(
            cmd || ' LET x = TABLE { RETURN 1 AS a } RETURN x AS a, x AS b NEXT RETURN a=b AS ok')
            r(ok bool)),cmd;
        ASSERT (SELECT count(*)=1 AND bool_and(x=data_row) FROM gql.request(
            cmd || ' LET x = TABLE $t RETURN DISTINCT x') r(x jsonb)),cmd;
    END LOOP;
    -- Same row contents can denote different table objects. A chosen
    -- session reference is forwarded while each chosen literal is new.
    FOREACH cmd IN ARRAY ARRAY[
        'MATCH (n:LetRow) LET t = COALESCE(NULL,TABLE { RETURN 1 AS a }) RETURN DISTINCT t',
        'MATCH (n:LetRow) LET r = RECORD {t:TABLE { RETURN 1 AS a }} RETURN DISTINCT r.t AS t',
        'MATCH (n:LetRow) LET t = CASE WHEN n.k=2 THEN $t ELSE TABLE { RETURN 1 AS a } END RETURN DISTINCT t',
        'MATCH (n:LetRow) LET t = CASE WHEN n.k=2 THEN TABLE { RETURN 1 AS a } ELSE $t END RETURN DISTINCT t'
    ] LOOP
        ASSERT (SELECT count(*)=CASE WHEN cmd LIKE '%THEN TABLE%' THEN 2 ELSE 3 END
                    AND bool_and(t=data_row) FROM gql.request(cmd) r(t jsonb)),cmd;
    END LOOP;
    ASSERT (SELECT count(*)=1 AND bool_and(t=data_row) FROM gql.request(
        'MATCH (n:LetRow) LET t = COALESCE($t,TABLE { RETURN 1 AS a }) RETURN DISTINCT t') r(t jsonb));
    ASSERT (SELECT count(*)=3 AND bool_and(ok AND NOT fresh) FROM gql.request(
        'MATCH (n:LetRow) LET r = RECORD {t:TABLE { RETURN 1 AS a }}
        LET v = r.t RETURN r.t=v AS ok, v=$t AS fresh') r(ok bool,fresh bool));
    ASSERT (SELECT count(*)=3 AND bool_and(ok) AND count(*) FILTER (WHERE saved)=1
        FROM gql.request('MATCH (n:LetRow)
            LET t = CASE WHEN n.k=2 THEN $t ELSE TABLE { RETURN 1 AS a } END
            RETURN t AS a, t AS b NEXT RETURN a=b AS ok, a=$t AS saved')
        r(ok bool,saved bool));
    ASSERT (SELECT count(*)=9 AND bool_and(t=data_row) FROM gql.request(
        'MATCH (:LetRow),(:LetRow)
        LET t = COALESCE(NULL,TABLE { RETURN 1 AS a }) RETURN DISTINCT t') r(t jsonb));
    -- Preserve the same occurrence when the working row is paged
    -- before projection or used as an input to a grouped reduction.
    FOREACH cmd IN ARRAY ARRAY[
        'MATCH (n:LetRow) LET t = COALESCE(NULL,TABLE { RETURN 1 AS a })
            ORDER BY n.k LIMIT 2 RETURN DISTINCT t',
        'MATCH (n:LetRow) ORDER BY n.k LIMIT 2
            LET t = COALESCE(NULL,TABLE { RETURN 1 AS a }) RETURN DISTINCT t',
        'MATCH (n:LetRow) LET t = COALESCE(NULL,TABLE { RETURN 1 AS a })
            ORDER BY n.k DESC LIMIT 3 ORDER BY n.k LIMIT 2 RETURN DISTINCT t',
        'MATCH (n:LetRow) LET t = COALESCE(NULL,TABLE { RETURN 1 AS a })
            ORDER BY n.k DESC LIMIT 2' || repeat(' ORDER BY n.k',16) || ' RETURN DISTINCT t'
    ] LOOP
        ASSERT (SELECT count(*)=2 AND bool_and(t=data_row) FROM gql.request(cmd) r(t jsonb)),cmd;
    END LOOP;
    ASSERT (SELECT count(*)=3 AND bool_and(t=data_row) FROM gql.request(
        'MATCH (n:LetRow) LET t = COALESCE(NULL,TABLE { RETURN 1 AS a }) RETURN t GROUP BY t') r(t jsonb));
    ASSERT (SELECT c=3 FROM gql.request('MATCH (n:LetRow)
        LET t = CASE WHEN n.k=2 THEN $t ELSE TABLE { RETURN 1 AS a } END
        RETURN COUNT(DISTINCT t) AS c GROUP BY ()') r(c bigint));
    ASSERT (SELECT c=2 FROM gql.request('MATCH (n:LetRow)
        LET t = CASE WHEN n.k<=2 THEN $t ELSE TABLE { RETURN 1 AS a } END
        RETURN COUNT(DISTINCT t) AS c GROUP BY ()') r(c bigint));
    ASSERT (SELECT c=2 FROM gql.request('MATCH (n:LetRow)
        LET t = COALESCE(NULL,TABLE { RETURN 1 AS a }) ORDER BY n.k LIMIT 2
        RETURN COUNT(DISTINCT t) AS c GROUP BY ()') r(c bigint));
    ASSERT (SELECT c=0 FROM gql.request('MATCH (n:Missing)
        LET t = COALESCE(NULL,TABLE { RETURN 1 AS a })
        RETURN COUNT(DISTINCT t) AS c GROUP BY ()') r(c bigint));
    -- The SELECT clauses use the published table occurrences from the
    -- child. A private LET in the child is outside that scope.
    PERFORM set_config('pg_gql.legacy_select_grouping','off',true);
    ASSERT (SELECT count(*)=1 AND bool_and(t=data_row AND c=2) FROM gql.request(
        'SELECT t,COUNT(*) AS c FROM { USE CURRENT_GRAPH MATCH (n:LetRow)
            LET t = CASE WHEN n.k<=2 THEN $t ELSE TABLE { RETURN 1 AS a } END
            RETURN t
        } GROUP BY t HAVING COUNT(*)=2') r(t jsonb,c bigint));
    ASSERT (SELECT c=2 FROM gql.request(
        'SELECT COUNT(DISTINCT t) AS c FROM { USE CURRENT_GRAPH MATCH (n:LetRow)
            LET t = CASE WHEN n.k<=2 THEN $t ELSE TABLE { RETURN 1 AS a } END
            RETURN t,TRUE AS g
        } GROUP BY g HAVING COUNT(DISTINCT t)=2') r(c bigint));
    ASSERT (SELECT c=3 FROM gql.request(
        'SELECT COUNT(DISTINCT t) AS c FROM { USE CURRENT_GRAPH MATCH (n:LetRow)
            LET t = TABLE { RETURN 1 AS a } RETURN t,TRUE AS g
        } GROUP BY g HAVING COUNT(DISTINCT t)=3') r(c bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'SELECT COUNT(DISTINCT t) AS c FROM { USE CURRENT_GRAPH MATCH (n:Missing)
            LET t = TABLE { RETURN 1 AS a } RETURN t,TRUE AS g
        } GROUP BY g HAVING COUNT(DISTINCT t)=0') r(c bigint));
    BEGIN
        PERFORM FROM gql.request(
            'SELECT exposed IS TRUE AS ok FROM { USE CURRENT_GRAPH
                LET private = 1 RETURN TRUE AS exposed
            } WHERE private=1') r(ok bool);
        RAISE EXCEPTION 'accepted a private LET from a SELECT source';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE '%undefined GQL variable%';
    END;
    PERFORM set_config('pg_gql.legacy_select_grouping',select_grouping,true);
    PERFORM gql.request('SESSION SET TABLE $t = TABLE { RETURN 1 AS a }
                         SESSION SET TABLE $w = $u');
    ASSERT (SELECT NOT eq AND copied AND p=data_row FROM gql.request(
        'RETURN $t=$u AS eq, $u=$w AS copied, NULLIF($t,$u) AS p') r(eq bool,copied bool,p jsonb));
    ASSERT (SELECT a='1' FROM gql.request('FOR r IN TABLE $w RETURN r.a AS a') r(a jsonb));
    -- Comparison operands retain identity in both native and legacy writes.
    PERFORM gql.request('INSERT (:N {x:$t=$v, y:$u=$w})');
    ASSERT (SELECT NOT x AND y FROM gql.request('MATCH (n:N) RETURN
        CAST(n.x AS BOOL) AS x, CAST(n.y AS BOOL) AS y') r(x bool,y bool));
    PERFORM gql.request('MATCH (n:N) SET n.y=($t=$v)');
    ASSERT (SELECT NOT y FROM gql.request('MATCH (n:N) RETURN CAST(n.y AS BOOL) AS y') r(y bool));
    PERFORM gql.request('DROP GRAPH table_identity CREATE GRAPH table_identity ANY');
    PERFORM gql.request('SESSION SET GRAPH $stale = $snapshot SESSION SET GRAPH table_identity_copy
                         SESSION SET GRAPH $fresh = table_identity');
    FOREACH cmd IN ARRAY ARRAY['USE $saved', 'USE $snapshot', 'USE $stale'] LOOP
        BEGIN
            PERFORM FROM gql.request(cmd || ' RETURN 1 AS x') r(x jsonb);
            RAISE EXCEPTION 'followed a stale graph through %',cmd;
        EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT ok AND NOT same_graph AND same_table FROM gql.request(
        'USE $fresh RETURN CURRENT_GRAPH=GRAPH table_identity AS ok,
          $fresh=$dup AS same_graph, $w=$u AS same_table') r(ok bool,same_graph bool,same_table bool));
    PERFORM gql.request('DROP GRAPH table_identity DROP GRAPH table_identity_copy');

    -- Legacy JSONB property assignments continue to persist ordinary
    -- rows only. Read storage directly so output adaptation cannot hide
    -- a private identity accidentally written into a property.
    PERFORM gql.create_graph('table_identity_legacy');
    PERFORM gql.request('SESSION SET GRAPH table_identity_legacy');
    PERFORM gql.request('INSERT (:N {x:$t, y:TABLE $t, z:[$t], q:RECORD {f:$t},
                                    r:TABLE { RETURN 3 AS a }})');
    ASSERT (SELECT properties='{"q":{"f":[{"a":1}]},"r":[{"a":3}],"x":[{"a":1}],
                                 "y":[{"a":1}],"z":[[{"a":1}]]}' FROM table_identity_legacy.nodes);
    PERFORM gql.request('MATCH (n:N) SET n.x=TABLE { RETURN 2 AS a }, n.y=$t');
    ASSERT (SELECT properties->'x'='[{"a":2}]' AND properties->'y'=data_row
            FROM table_identity_legacy.nodes);
    PERFORM gql.request('MATCH (n:N) SET n.b=($t=$v), n.c=CASE WHEN $t=$v THEN 2 ELSE 3 END,
                         n.d=CASE $t WHEN $v THEN 2 ELSE 3 END, n.e=NULLIF($t,$v),
                         n.f=NULLIF([$t],[$v]), n.g=[$t]=[$v]');
    ASSERT (SELECT properties @> '{"b":false,"c":3,"d":3,"e":[{"a":1}],"f":[[{"a":1}]],"g":false}'
            FROM table_identity_legacy.nodes);
    ASSERT (SELECT n=1 FROM gql.execute('table_identity_legacy',
        'INSERT (:N {x:TABLE { RETURN 33 AS a }})') t(n bigint));
    ASSERT EXISTS (SELECT FROM table_identity_legacy.nodes WHERE properties='{"x":[{"a":33}]}');
    ASSERT (SELECT x='[{"a":4}]' FROM gql.request(
        'INSERT (m:N {x:TABLE { RETURN 4 AS a }}) RETURN m.x AS x') r(x jsonb));
    ASSERT (SELECT count(*)=3 AND bool_and(x=data_row AND y=data_row) FROM gql.request(
        'MATCH ANY SHORTEST (a)-[e]->{0,2}(b) RETURN TABLE { RETURN 1 AS a } AS x, $t AS y')
        r(x jsonb,y jsonb));
    PERFORM gql.drop_graph('table_identity_legacy');
    PERFORM gql.request('SESSION CLOSE');
END $table_identity$;

-- §§4.8.1–2, 14.4, 14.11, 19.4. Amendment fixes the outer row,
-- the child starts with its own unit table, and RETURN preserves the
-- fixed names. Only EXISTS shorthands invent a private result name.
CREATE FUNCTION pg_temp.check_child_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_child_sites' LANGUAGE C;

DO $child_sites$
DECLARE
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH ctx25 ANY');
    PERFORM gql.request('SESSION SET GRAPH ctx25');
    PERFORM gql.request('INSERT (:N {v:1}),(:N {v:2})');
    ASSERT pg_temp.check_child_sites();
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:N) RETURN EXISTS { MATCH (n) RETURN TRUE AS n } AS v',
        'MATCH (n:N) RETURN EXISTS { MATCH (m) RETURN n } AS v',
        'MATCH (n:Missing) RETURN EXISTS { RETURN TRUE AS n } AS v',
        'MATCH (n:N) RETURN TRUE OR EXISTS { RETURN TRUE AS n } AS v',
        'MATCH (n:N) RETURN EXISTS { MATCH (m) RETURN EXISTS { RETURN FALSE AS n } AS z } AS v',
        'MATCH (n:N) RETURN EXISTS { MATCH (m) RETURN EXISTS { RETURN FALSE AS m } AS z } AS v',
        'MATCH (n:N) RETURN EXISTS { RETURN TRUE AS x } OR EXISTS { RETURN TRUE AS n } AS v',
        'MATCH (n:N) WHERE n.v=1 AND EXISTS { RETURN TRUE AS n } RETURN TRUE AS v',
        'MATCH (n:N) MATCH (m:N) WHERE EXISTS { RETURN TRUE AS n } RETURN TRUE AS v',
        'MATCH (n:N) WHERE EXISTS { RETURN n } MATCH (m:N) RETURN TRUE AS v'
    ] LOOP
        ASSERT pg_temp.check_heading_flags(q, CASE
            WHEN q LIKE '%MATCH (m:N)%' THEN ARRAY[1,strpos(q,'MATCH (m:N)')]
            WHEN q LIKE '%MATCH (m)%' THEN ARRAY[1,strpos(q,'MATCH (m)')]
            ELSE ARRAY[1] END),q;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'duplicate fixed/iterated name accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding'
                   AND detail='Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
    -- A fixed name cannot reappear in the iterated RETURN heading,
    -- including empty paths, unselected branches and a second child.
    FOREACH q IN ARRAY ARRAY[
        'SELECT EXISTS { RETURN TRUE AS n } AS v FROM ctx25 MATCH (n:N)',
        'SELECT TRUE OR EXISTS { RETURN TRUE AS n } AS v FROM ctx25 MATCH (n:Missing)',
        'SELECT EXISTS { RETURN TRUE AS n } AS v FROM { SELECT n FROM ctx25 MATCH (n:N) }',
        'SELECT EXISTS { MATCH (m:N) RETURN EXISTS { RETURN FALSE AS n } AS z } AS v FROM ctx25 MATCH (n:N)',
        'MATCH (n:N)-[e]->{1,2}(b) RETURN EXISTS { RETURN TRUE AS e } AS v',
        'MATCH ANY SHORTEST (n:N)-[e]->+(b) RETURN EXISTS { RETURN TRUE AS n } AS v',
        'MATCH (n:N) RETURN EXISTS { MATCH (x)-[e]->{1,2}(b) RETURN TRUE AS n } AS v',
        'SELECT EXISTS { RETURN TRUE AS e } AS v FROM ctx25 OPTIONAL MATCH (n)-[e]->{1,2}(m)',
        'SELECT TRUE AS v FROM ctx25 MATCH (n:N) WHERE EXISTS { RETURN TRUE AS n }'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'duplicate correlated name accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding'
                   AND detail='Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'SELECT EXISTS { SELECT n FROM ctx25 MATCH (n:N) } AS v FROM ctx25 MATCH (n:N)') t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'SELECT EXISTS { SELECT n AS y FROM { SELECT TRUE AS z,FALSE AS n,TRUE AS a } WHERE NOT n }
         AS v FROM ctx25 MATCH (n:N)') t(v boolean));
    -- The SELECT source can shadow a fixed LET name in the extension
    -- just as it can shadow a fixed pattern variable.
    ASSERT (SELECT hit AND parent FROM gql.request('LET x=TRUE RETURN
        EXISTS { SELECT x FROM { SELECT FALSE AS x } WHERE NOT x } AS hit,
        x IS TRUE AS parent') t(hit boolean,parent boolean));
    ASSERT (SELECT hit FROM gql.request('LET x=TRUE RETURN EXISTS {
        SELECT v FROM { SELECT x IS FALSE AS v FROM { SELECT FALSE AS x } } WHERE v
        } AS hit') t(hit boolean));
    ASSERT (SELECT hit FROM gql.request('LET x={a:1} RETURN EXISTS {
        SELECT v FROM { SELECT x.a=2 AS v FROM { SELECT {a:2} AS x } } WHERE v
        } AS hit') t(hit boolean));
    ASSERT (SELECT hit AND parent FROM gql.request('LET x=TRUE RETURN
        EXISTS { SELECT k FROM { SELECT TRUE AS k } WHERE k AND x } AS hit,
        x IS TRUE AS parent') t(hit boolean,parent boolean));
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS {
        SELECT v FROM { SELECT LET x=TRUE IN x END AS v FROM { SELECT FALSE AS x } }
        WHERE v
        } AS hit') t(hit boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'SELECT EXISTS { RETURN n AS x } AS v FROM ctx25 MATCH (n:N)') t(v boolean));
    ASSERT (SELECT count(*)=1 AND bool_and(v) FROM gql.request(
        'OPTIONAL MATCH (n)-[e]->{1,2}(m) RETURN EXISTS { RETURN TRUE AS ok } AS v') t(v boolean));
    -- §§16.3, 22.6. This condition never references n. The current
    -- graph pattern need not project that field into the child record.
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:N) WHERE EXISTS { RETURN TRUE AS n } RETURN TRUE AS v') t(v boolean));
    -- The same name can be a later MATCH column, a nested field or a
    -- local output alias when it is absent from the fixed record.
    ASSERT (SELECT count(*)=4 AND bool_and(v) FROM gql.request(
        'MATCH (n:N) WHERE EXISTS { RETURN TRUE AS m } MATCH (m:N) RETURN TRUE AS v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { MATCH (n),(m) RETURN * } AS v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { RETURN RECORD {n:n} AS x } AS v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { MATCH (m) WHERE m=n RETURN m ORDER BY m } AS v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { MATCH (m) RETURN EXISTS { MATCH (n),(r) RETURN r } AS z } AS v') t(v boolean));
    -- The legacy SQL extension continues to admit alias shadowing.
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.query('ctx25',
        'MATCH (n:N) RETURN EXISTS { MATCH (n) RETURN TRUE AS n } AS v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.query_typed('ctx25',
        'MATCH (n:N) RETURN EXISTS { MATCH (n) RETURN TRUE AS n } AS v',
        ARRAY[]::gql.parameter[]) t(v boolean));
END $child_sites$;

-- §§4.8.2 L2.1–L2.2. Each grandchild sees the fixed caller and
-- the current child row. Reusing local names in a sibling preserves
-- that sibling's own working table.
BEGIN;
DO $child_amended_rows$
DECLARE
    left_operand constant text := 'EXISTS { MATCH (m:Child482) WHERE EXISTS {
        MATCH (p:Witness482) WHERE p.caller=n.k AND p.child=m.k
        RETURN FALSE AS witness } RETURN m }';
    right_operand constant text := 'EXISTS { MATCH (m:Control482) WHERE EXISTS {
        MATCH (p:Witness482) WHERE p.caller=n.k AND p.child=m.k
        RETURN TRUE AS witness } RETURN m }';
    q text;
    swapped boolean;
BEGIN
    PERFORM gql.request('INSERT (:Parent482 {k:1,key:10}),(:Parent482 {k:2,key:20}),
        (:Parent482 {k:3,key:30})');
    PERFORM gql.request('INSERT (:Child482 {k:10}),(:Child482 {k:20}),
        (:Control482 {k:10}),(:Control482 {k:99})');
    PERFORM gql.request('INSERT (:Witness482 {caller:1,child:20}),(:Witness482 {caller:2,child:10}),
        (:Witness482 {caller:3,child:30,free:TRUE})');
    PERFORM gql.request('INSERT (:Repeat482),(:Repeat482)');

    FOREACH swapped IN ARRAY ARRAY[false,true] LOOP
        q := format('MATCH (:Repeat482),(n:Parent482)
            RETURN n.k=1 AS is_one,n.k=2 AS is_two,%s AS a,%s AS b,
            EXISTS { OPTIONAL MATCH (m:Child482) WHERE m.k=n.key
                MATCH (p:Witness482)
                WHERE p.caller=n.k AND ((m IS NULL AND p.free IS TRUE) OR m.k=p.child)
                RETURN p } AS fallback',
            CASE WHEN swapped THEN right_operand ELSE left_operand END,
            CASE WHEN swapped THEN left_operand ELSE right_operand END);
        -- The two siblings have single MATCHes. Neither the grandchildren
        -- nor the two-clause fallback contributes a position here.
        ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:Child482)'),
            strpos(q,'MATCH (m:Control482)')]),q;
        ASSERT (SELECT count(*)=6 AND count(*) FILTER (WHERE is_one)=2
                    AND count(*) FILTER (WHERE is_two)=2
                    AND bool_and((a IS NOT DISTINCT FROM (CASE WHEN swapped THEN is_two ELSE is_one OR is_two END))
                        AND (b IS NOT DISTINCT FROM (CASE WHEN swapped THEN is_one OR is_two ELSE is_two END))
                        AND (fallback IS NOT DISTINCT FROM (NOT is_one AND NOT is_two)))
                FROM gql.request(q) t(is_one boolean,is_two boolean,a boolean,b boolean,fallback boolean)),q;
    END LOOP;
END $child_amended_rows$;
ROLLBACK;

-- §4.15.4 D16. A nested predicate reads the fixed caller row,
-- including its optional field, alongside the current candidate.
BEGIN;
CREATE FUNCTION pg_temp.check_nullable_child_amendment(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_nullable_child_amendment' LANGUAGE C STRICT;
DO $child_nullable_amendment$
DECLARE
    q constant text := $gql$MATCH (n:CallerD16) OPTIONAL MATCH (n)-[e:ChoiceD16]->(o:OptionLeafD16)
        RETURN n.v='yes' AS caller_yes,n.enabled IS TRUE AS caller_enabled,o IS NULL AS missing,
            EXISTS { MATCH (c:CandidateD16) WHERE EXISTS {
                MATCH (w:WitnessD16) WHERE w.v=c.v AND c.v=n.v AND n.enabled IS TRUE AND o IS NULL AND e IS NULL
                RETURN TRUE AS witness } RETURN c } AS hit$gql$;
BEGIN
    PERFORM gql.request('INSERT (:CallerD16 {v:''yes'',enabled:TRUE})-[:ChoiceD16]->(:OptionLeafD16),
        (:CallerD16 {v:''yes'',enabled:TRUE}),(:CallerD16 {v:''no'',enabled:TRUE}),
        (:CallerD16 {v:''yes'',enabled:FALSE})');
    PERFORM gql.request('INSERT (:CandidateD16 {v:''yes''}),(:CandidateD16 {v:''no''}),
        (:WitnessD16 {v:''yes''})');
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT pg_temp.check_nullable_child_amendment('ctx25',q,false);
    ASSERT (
        WITH expected AS (
            VALUES (true,true,false,false),(true,true,true,true),
                   (false,true,true,false),(true,false,true,false)
        ), actual AS (
            SELECT * FROM gql.request(q)
                t(caller_yes boolean,caller_enabled boolean,missing boolean,hit boolean)
        )
        SELECT NOT EXISTS (
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected))
    ),q;
END $child_nullable_amendment$;
ROLLBACK;

-- §4.8.2 D4. The innermost predicate receives one independently
-- nullable binding from each of its two ancestor scopes.
BEGIN;
DO $nested_optional_null_matrix$
DECLARE
    condition text;
    expected_hit text;
    q text;
BEGIN
    PERFORM gql.request($gql$INSERT
        (:NullParent {tag:'both',k:'yes'})-[:NullOuter]->(:NullLeaf),
        (:NullParent {tag:'outer',k:'no'})-[:NullOuter]->(:NullLeaf),
        (:NullParent {tag:'inner',k:'yes'}),(:NullParent {tag:'neither',k:'no'})$gql$);
    PERFORM gql.request($gql$INSERT (:NullInner {k:'yes'}),(:NullWitness)$gql$);
    FOR condition,expected_hit IN VALUES
        ('a IS NULL AND b IS NOT NULL','inner'),
        ('a IS NOT NULL AND b IS NULL','outer')
    LOOP
        q := format($gql$MATCH (p:NullParent)
            OPTIONAL MATCH (p)-[:NullOuter]->(a:NullLeaf)
            RETURN p.tag AS tag,a IS NULL AS outer_missing,
                EXISTS {
                    OPTIONAL MATCH (b:NullInner) WHERE b.k=p.k
                    MATCH (:NullWitness) WHERE EXISTS {
                        MATCH (:NullWitness) WHERE %s RETURN TRUE AS seen
                    }
                    RETURN TRUE AS witness
                } AS hit$gql$,condition);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (
            WITH expected AS (
                SELECT tag,outer_missing,tag=expected_hit AS hit FROM (VALUES
                    ('both',false),('outer',false),('inner',true),('neither',true)
                ) expected_rows(tag,outer_missing)
            ), actual AS (
                SELECT convert_from((gql.unpack_property_scalar(tag)).utf8,'UTF8'),outer_missing,hit
                    FROM gql.request(q) t(tag gql.property_scalar,outer_missing boolean,hit boolean)
            )
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
        ),q;
    END LOOP;
END $nested_optional_null_matrix$;
ROLLBACK;

-- §4.8.2 D9. The same EXISTS text observes the candidate in WHERE
-- and the resulting row after OPTIONAL MATCH in RETURN.
BEGIN;
DO $optional_child_occurrences$
DECLARE
    witness constant text := 'EXISTS { MATCH (w:ScopeWitness183)
        WHERE w.s=m.s RETURN TRUE AS present }';
    q text;
    after_optional boolean;
BEGIN
    PERFORM gql.request('INSERT
        (:ScopeParent183 {blocked:TRUE})-[:Choice]->(:ScopeMatch183 {s:''yes''}),
        (:ScopeParent183 {blocked:FALSE})-[:Choice]->(:ScopeMatch183 {s:''yes''}),
        (:ScopeParent183 {blocked:TRUE})-[:Choice]->(:ScopeMatch183 {s:''no''})');
    PERFORM gql.request('INSERT (:ScopeWitness183 {s:''yes''})');

    FOR q,after_optional IN VALUES
        (format('MATCH (n:ScopeParent183)-[:Choice]->(m:ScopeMatch183)
            RETURN n.blocked IS TRUE AS blocked,m IS NULL AS missing,%s AS hit',witness),false),
        (format('MATCH (n:ScopeParent183) OPTIONAL MATCH (n)-[:Choice]->(m:ScopeMatch183)
            WHERE NOT (n.blocked IS TRUE AND %1$s)
            RETURN n.blocked IS TRUE AS blocked,m IS NULL AS missing,%1$s AS hit',witness),true)
    LOOP
        ASSERT pg_temp.check_heading_flags(q,
            CASE WHEN after_optional THEN ARRAY[]::integer[]
                 ELSE ARRAY[1,strpos(q,'MATCH (w:ScopeWitness183)')] END),q;
        ASSERT (
            WITH expected AS (
                VALUES (true,after_optional,NOT after_optional),(false,false,true),(true,false,false)
            ), actual AS (
                SELECT * FROM gql.request(q) t(blocked boolean,missing boolean,hit boolean)
            )
            SELECT NOT EXISTS (
                (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                UNION ALL
                (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected))
        ),q;
    END LOOP;
END $optional_child_occurrences$;
ROLLBACK;

-- §§4.8.2 and 16.13. A NULL-filled caller still invokes its child.
-- Sorting preserves the caller and the preceding MATCH candidates.
DO $child_null_input$
DECLARE
    item record;
    observed boolean[];
BEGIN
    FOR item IN VALUES
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS { MATCH (m:N) WHERE n IS NULL RETURN TRUE AS r } AS hit',
         ARRAY[true]),
        ('MATCH (n:Missing) RETURN EXISTS { MATCH (m:N) WHERE n IS NULL RETURN TRUE AS r } AS hit',
         NULL::boolean[]),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS { MATCH (n:N) RETURN n AS r } AS hit',
         ARRAY[false]),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS { ORDER BY n MATCH (m:N) WHERE n IS NULL RETURN TRUE AS r } AS hit',
         ARRAY[true]),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS { OPTIONAL MATCH (m:Missing) ORDER BY m
            MATCH (p:N) WHERE n IS NULL AND m IS NULL RETURN TRUE AS r } AS hit', ARRAY[true]),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS { MATCH (m:Missing) ORDER BY m
            MATCH (p:N) WHERE 1/0=0 RETURN TRUE AS r } AS hit', ARRAY[false]),
        ('MATCH (n:Missing) RETURN EXISTS { RETURN 1/0 AS r } AS hit', NULL::boolean[])
    LOOP
        ASSERT pg_temp.check_heading_flags(item.column1, CASE WHEN item.column1 LIKE '%MATCH (m:N)%'
            THEN ARRAY[strpos(item.column1,'MATCH'),strpos(item.column1,'MATCH (m:N)')]
            ELSE ARRAY[strpos(item.column1,'MATCH')] END),item.column1;
        SELECT array_agg(hit) INTO observed FROM gql.request(item.column1) t(hit boolean);
        ASSERT observed IS NOT DISTINCT FROM item.column2, item.column1;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('OPTIONAL MATCH (n:Missing) RETURN EXISTS {
            ORDER BY n MATCH (m:N) WHERE 1/0=0 RETURN TRUE AS r } AS hit') t(hit boolean);
        RAISE EXCEPTION 'skipped MATCH qualification for a present NULL row';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END $child_null_input$;

-- LIMIT can suppress downstream qualification. It still observes
-- diagnostics from the stages before it, even for an empty result.
DO $child_page_qualification$
DECLARE
    input text := 'OPTIONAL MATCH (n:Missing) RETURN EXISTS { ';
    body text;
BEGIN
    FOREACH body IN ARRAY ARRAY[
        'ORDER BY n LIMIT 0 MATCH (m:N) WHERE 1/0=0 RETURN TRUE AS r',
        'OPTIONAL MATCH (m:Missing) ORDER BY m LIMIT 0 MATCH (p:N) WHERE 1/0=0 RETURN TRUE AS r'
    ] LOOP
        ASSERT (SELECT hit IS FALSE FROM gql.request(input || body || ' } AS hit') t(hit boolean)), body;
    END LOOP;
    FOREACH body IN ARRAY ARRAY[
        'ORDER BY n LIMIT 1 MATCH (m:N) WHERE 1/0=0 RETURN TRUE AS r',
        'MATCH (m:N) WHERE 1/0=0 ORDER BY m LIMIT 0 MATCH (p:N) RETURN TRUE AS r',
        'MATCH (m:N) WHERE 1/0=0 RETURN TRUE AS r LIMIT 0'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(input || body || ' } AS hit') t(hit boolean);
            RAISE EXCEPTION 'skipped reachable qualification in %', body;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
END $child_page_qualification$;

-- §§4.8.2 and 14.6. Each leading FILTER reads its caller's row
-- before the local MATCH runs. The leading stage has no columns.
CREATE FUNCTION pg_temp.check_child_filter_row() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_child_filter_row' LANGUAGE C;

DO $child_filter_row$
DECLARE
    item record;
    q text;
    result boolean[];
BEGIN
    ASSERT pg_temp.check_child_filter_row();
    FOR item IN VALUES ('CALL',ARRAY[2],ARRAY[true]),
                       ('OPTIONAL CALL',ARRAY[1,2],ARRAY[NULL,true])
    LOOP
        q := 'MATCH (n:N) ' || item.column1 || ' (n) {
            FILTER n.v=2 RETURN TRUE AS w }
            RETURN CAST(n.v AS INT) AS i,w AS chosen';
        ASSERT (SELECT array_agg(i ORDER BY i) = item.column2
                   AND array_agg(chosen ORDER BY i) IS NOT DISTINCT FROM item.column3
                FROM gql.request(q) t(i integer,chosen boolean)), q;
    END LOOP;
    FOR item IN VALUES
        ('FILTER n.v=2 RETURN TRUE AS r', ARRAY[false,true]),
        ('{ FILTER n.v=2 RETURN TRUE AS r }', ARRAY[false,true]),
        ('FILTER n.v=2 MATCH (m:N) RETURN m AS r', ARRAY[false,true]),
        ('FILTER n.v=2 OPTIONAL MATCH (m:Missing) RETURN m AS r', ARRAY[false,true]),
        ('FILTER n.v=2 AND EXISTS { FILTER n.v=2 RETURN TRUE AS w } RETURN TRUE AS r', ARRAY[false,true]),
        ('FILTER n.v=2 RETURN DISTINCT TRUE AS r LIMIT 0', ARRAY[false,false]),
        ('LIMIT 0 FILTER 1/0=0 RETURN TRUE AS r', ARRAY[false,false]),
        ('LIMIT 0 FILTER 1/0=0 MATCH (m:N) RETURN TRUE AS r', ARRAY[false,false]),
        ('FILTER FALSE MATCH (m:N) WHERE 1/0=0 RETURN TRUE AS r', ARRAY[false,false]),
        ('MATCH (m:N) FILTER m.v=1 AND n.v=2 RETURN TRUE AS r', ARRAY[false,true]),
        ('OPTIONAL MATCH (m:Missing) FILTER m IS NULL AND n.v=2 RETURN TRUE AS r', ARRAY[false,true])
    LOOP
        q := 'MATCH (n:N) RETURN CAST(n.v AS INT) AS i, EXISTS { ' || item.column1 || ' } AS hit';
        SELECT array_agg(hit ORDER BY i) INTO result FROM gql.request(q) t(i integer,hit boolean);
        ASSERT result IS NOT DISTINCT FROM item.column2, q;
        ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GQ08'), q;
    END LOOP;
    -- Reaching the predicate still reports its own diagnostic even
    -- when the final page of the EXISTS result is empty.
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN EXISTS { FILTER 1/(2-n.v)>0
            RETURN TRUE AS r LIMIT 0 } AS hit') t(hit boolean);
        RAISE EXCEPTION 'correlated FILTER error was skipped';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END $child_filter_row$;

-- §§9.1–9.2. NEXT passes the result table while retaining the
-- original correlated record on both sides of the boundary.
CREATE FUNCTION pg_temp.check_child_next_rows() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_child_next_rows' LANGUAGE C;

DO $child_next_rows$
DECLARE
    item record;
    observed boolean[];
BEGIN
    ASSERT pg_temp.check_child_next_rows();
    FOR item IN VALUES
        ('RETURN EXISTS { RETURN TRUE AS x NEXT RETURN x AS y NEXT RETURN y AS r } AS hit', ARRAY[true]),
        ('RETURN EXISTS { { RETURN TRUE AS x NEXT YIELD x AS y RETURN y AS r } } AS hit', ARRAY[true]),
        ('MATCH (n:N) RETURN EXISTS { RETURN n.v AS x NEXT MATCH (m:N)
            WHERE n.v=x AND m.v=x AND m.v=2 RETURN TRUE AS r } AS hit', ARRAY[false,true]),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS { RETURN n AS x NEXT
            MATCH (m:N) WHERE x IS NULL AND n IS NULL RETURN * } AS hit', ARRAY[true]),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS { MATCH (z:Missing) RETURN z NEXT
            MATCH (m:N) WHERE 1/0=0 RETURN TRUE AS r } AS hit', ARRAY[false]),
        ('RETURN EXISTS { MATCH (z:Missing) RETURN z NEXT RETURN 1/0 AS r } AS hit', ARRAY[false]),
        ('RETURN EXISTS { RETURN TRUE AS x LIMIT 0 NEXT RETURN 1/0 AS r } AS hit', ARRAY[false]),
        ('MATCH (n:Missing) RETURN EXISTS { RETURN TRUE AS x NEXT RETURN 1/0 AS r } AS hit', NULL::boolean[])
    LOOP
        ASSERT EXISTS (SELECT FROM gql.flag(item.column1) WHERE feature_id='GQ20'), item.column1;
        SELECT array_agg(hit ORDER BY hit) INTO observed FROM gql.request(item.column1) t(hit boolean);
        ASSERT observed IS NOT DISTINCT FROM item.column2, item.column1;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { MATCH (m:N) RETURN TRUE AS x NEXT RETURN m AS r } AS hit')
            t(hit boolean);
        RAISE EXCEPTION 'a private MATCH name crossed NEXT';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN EXISTS { SELECT TRUE AS n NEXT SELECT n } AS hit')
            t(hit boolean);
        RAISE EXCEPTION 'a NEXT column replaced a fixed field';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $child_next_rows$;

DO $child_next_diagnostics$
DECLARE
    q text;
    params gql.parameter[] := ARRAY[ROW('page_count', gql.pack_property_scalar(-1))::gql.parameter];
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN EXISTS { MATCH (m:N) RETURN 1/(1-m.v) AS x NEXT MATCH (p:Missing) RETURN TRUE AS r } AS hit',
        'RETURN EXISTS { MATCH (m:N) RETURN 1/(1-m.v) AS x LIMIT 0 NEXT MATCH (p:Missing) RETURN TRUE AS r } AS hit',
        'RETURN EXISTS { MATCH (m:N) RETURN 1/(1-m.v) AS x NEXT LIMIT 0 MATCH (p:N) RETURN TRUE AS r } AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(hit boolean);
            RAISE EXCEPTION 'skipped a completed NEXT producer in %', q;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
    q := 'EXISTS { RETURN TRUE AS x NEXT RETURN x AS y LIMIT $page_count NEXT RETURN y AS r } AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n:Missing) RETURN ' || q, params) t(hit boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN ' || q, params) t(hit boolean);
        RAISE EXCEPTION 'skipped a reached NEXT producer page diagnostic';
    EXCEPTION WHEN SQLSTATE '22G02' THEN NULL;
    END;
END $child_next_diagnostics$;

-- Optional grouped controls. In the 1.0.0 SELECT mode, an alias
-- inside a grouped EXISTS may still shadow the grouping name.
CREATE FUNCTION pg_temp.check_grouped_children() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_grouped_children' LANGUAGE C;
DO $grouped_children$
DECLARE
    q text;
    detail text;
BEGIN
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'SELECT EXISTS { RETURN TRUE AS n } AS v, COUNT(*) AS c FROM ctx25 MATCH (n:N) GROUP BY n')
        t(v boolean,c bigint));
    SET LOCAL pg_gql.legacy_select_grouping = off;
    ASSERT pg_temp.check_grouped_children();
    FOREACH q IN ARRAY ARRAY[
        'SELECT EXISTS { RETURN TRUE AS n } AS v,COUNT(*) AS c FROM ctx25 MATCH (n:N) GROUP BY n',
        'SELECT EXISTS { RETURN n } AS v,COUNT(*) AS c FROM ctx25 MATCH (n:Missing) GROUP BY n',
        'SELECT EXISTS { RETURN n } AS v,COUNT(*) AS c FROM ctx25 OPTIONAL MATCH (n:Missing) GROUP BY n',
        'SELECT DISTINCT EXISTS { MATCH (m) RETURN EXISTS { RETURN TRUE AS n } AS z } AS v,
         COUNT(*) AS c FROM ctx25 MATCH (n:N) GROUP BY n',
        'SELECT EXISTS { RETURN TRUE AS n } AS v,COUNT(*) AS c FROM { SELECT n FROM ctx25 MATCH (n) } GROUP BY n',
        'SELECT 1=1 AS v,COUNT(*) AS c FROM ctx25 MATCH (n:N) GROUP BY n HAVING EXISTS { RETURN TRUE AS n }',
        'SELECT 1=1 AS v,COUNT(*) AS c FROM ctx25 MATCH (n:N) GROUP BY () HAVING EXISTS { RETURN TRUE AS n }',
        'SELECT EXISTS { RETURN TRUE AS n } AS v,COUNT(*) AS c FROM ctx25 MATCH (n)-[e]->{1,2}(m) GROUP BY n',
        'MATCH (n:N) RETURN EXISTS { RETURN TRUE AS n } AS v,COUNT(*) AS c GROUP BY v',
        'MATCH (n:N) ORDER BY EXISTS { RETURN TRUE AS n } RETURN TRUE AS v,COUNT(*) AS c GROUP BY v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean,c bigint);
            RAISE EXCEPTION 'fixed group name accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding'
                   AND detail='Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND bool_and(v AND c=2) FROM gql.request(
        'SELECT EXISTS { RETURN TRUE AS m } AS v,COUNT(*) AS c FROM ctx25 MATCH (n:N),(m:N)
         GROUP BY n HAVING EXISTS { RETURN n AS valid }') t(v boolean,c bigint));
    ASSERT (SELECT count(*)=2 AND bool_and(c=1 AND v) FROM gql.request(
        'SELECT EXISTS { RETURN TRUE AS n } AS v,COUNT(*) AS c FROM ctx25 MATCH (n:N)
         GROUP BY () HAVING EXISTS { RETURN TRUE AS ok }') t(v boolean,c bigint));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'SELECT EXISTS { SELECT n FROM ctx25 MATCH (n:N) } AS v,COUNT(*) AS c
         FROM ctx25 MATCH (n:N) GROUP BY n') t(v boolean,c bigint));
    BEGIN
        PERFORM FROM gql.request('SELECT EXISTS { RETURN m AS ok } AS v,COUNT(*) AS c
            FROM ctx25 MATCH (n:N),(m:N) GROUP BY n') t(v boolean,c bigint);
        RAISE EXCEPTION 'ungrouped m was available to a nested SELECT';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
END $grouped_children$;

-- §§16.3, 20 and 21.2. Check the planned descriptors before SQL
-- coercion, then exercise both delivery and consumption through NEXT.
CREATE FUNCTION pg_temp.check_result_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_result_sites' LANGUAGE C;
DO $result_sites$
DECLARE
    q text;
    slice constant text := 'RETURN $p AS src,LEFT($p,$len) AS cut,RIGHT($p,$len) AS tail';
    input constant gql.parameter[] :=
        ARRAY[ROW('p',gql.pack_property_scalar(decode('610062','hex')))::gql.parameter];
BEGIN
    ASSERT pg_temp.check_result_sites();
    ASSERT (SELECT b AND d IS NULL FROM gql.request(
        'RETURN $b AS b,$d AS d',
        ARRAY[ROW('b',gql.pack_property_scalar(true))::gql.parameter,
              ROW('d',gql.pack_null_parameter('numeric',4))::gql.parameter]) t(b boolean,d numeric));
    ASSERT (SELECT ok FROM gql.request(
        'RETURN 1.200 AS a,1e0 AS f NEXT RETURN -a AS m,+f AS p
         NEXT RETURN m=-1.2 AND p=1e0 AS ok') t(ok boolean));
    FOREACH q IN ARRAY ARRAY[
        $q$RETURN UPPER('a\u0000b') AS s NEXT RETURN CHAR_LENGTH(s)=3 AND s='A\u0000B' AS ok$q$,
        $q$RETURN TRIM('x' FROM 'xa\u0000bx') AS s NEXT RETURN CHAR_LENGTH(s)=3 AS ok$q$,
        $q$RETURN RIGHT('a\u0000b',2) AS s NEXT RETURN CHAR_LENGTH(s)=2 AS ok$q$,
        $q$RETURN 'a'||'\u0000b' AS s NEXT RETURN CHAR_LENGTH(s)=3 AS ok$q$,
        $q$RETURN LEFT('xy',NULLIF(1,1)) IS NULL AND TRIM(NULL FROM 'ab') IS NULL AS ok$q$,
        $q$RETURN NORMALIZE(NULL,NFC) IS NULL AND LOWER(NULL) IS NULL AS ok$q$
    ] LOOP
        ASSERT (SELECT ok FROM gql.request(q) t(ok boolean)),q;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(slice));
    ASSERT (SELECT count(*)=1 AND bool_and((gql.unpack_property_scalar(src)).utf8=decode('610062','hex')
        AND (gql.unpack_property_scalar(cut)).utf8=convert_to('a','UTF8')
        AND (gql.unpack_property_scalar(tail)).utf8=convert_to('b','UTF8'))
        FROM gql.request(slice,input || ROW('len',gql.pack_property_scalar(1))::gql.parameter)
        t(src gql.property_scalar,cut gql.property_scalar,tail gql.property_scalar));
    ASSERT (SELECT count(*)=1 AND bool_and(src IS NOT NULL AND cut IS NULL AND tail IS NULL)
        FROM gql.request(slice,input || ROW('len',gql.pack_null_parameter('integer'))::gql.parameter)
        t(src gql.property_scalar,cut gql.property_scalar,tail gql.property_scalar));
END $result_sites$;

-- A shared CASE may have one named caller or no caller clause. Check
-- both flag entry points, independently of the headings inside EXISTS.
CREATE FUNCTION pg_temp.check_shared_headings(source text, named_prefix text, other jsonb DEFAULT '[]')
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE
    positions integer[] := CASE WHEN named_prefix='' THEN ARRAY[]::integer[]
                                ELSE ARRAY[strpos(named_prefix,'MATCH')] END;
BEGIN
    RETURN pg_temp.check_heading_flags(source,positions,NULL,other)
       AND pg_temp.check_heading_flags(source,positions,'ctx25',other);
END $$;

-- Positions in the written CASE precede sharing of equivalent child plans.
CREATE FUNCTION pg_temp.arm_features(source text, arms text, copies integer, feature text, site text)
RETURNS jsonb LANGUAGE sql AS $$
    WITH layout AS MATERIALIZED (
        SELECT strpos(source,arms)-1 AS start_at, length(arms) AS stride
    ), sites AS MATERIALIZED (
        SELECT regexp_instr(arms,site,1,i) AS p
        FROM generate_series(1,regexp_count(arms,site)) AS s(i)
    )
    SELECT coalesce(jsonb_agg(jsonb_build_array(feature,start_at + copy*stride + p)),'[]')
    FROM layout CROSS JOIN sites CROSS JOIN generate_series(0,copies-1) AS c(copy)
$$;

-- §21.2 SR 67. The shared EXISTS tests use distinct literal values and
-- both populated and empty child input. The C probe checks the declaration.
DO $shared_literal_context$
DECLARE
    peer record;
    expr text;
    label text;
    arms text;
    q text;
BEGIN
    FOR peer IN VALUES ('1','2'),('1e0','2e0'),($v$'a'$v$,$v$'bb'$v$) LOOP
        FOREACH expr IN ARRAY ARRAY[
            '(NULL) = %s',
            '%s = NULL',
            'CASE NULL WHEN = %s THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END'
        ] LOOP
            FOREACH label IN ARRAY ARRAY['N','Missing'] LOOP
                arms := format('WHEN EXISTS { MATCH (n:%1$s) RETURN CASE WHEN %2$s THEN 1/0 ELSE 1 END AS k } THEN FALSE ' ||
                               'WHEN EXISTS { MATCH (n:%1$s) RETURN CASE WHEN %3$s THEN 1/0 ELSE 1 END AS k } THEN FALSE ',
                               label,format(expr,peer.column1),format(expr,peer.column2));
                q := 'RETURN CASE '||repeat(arms,260)||'ELSE TRUE END AS v';
                ASSERT pg_temp.check_shared_headings(q,'',
                    pg_temp.arm_features(q,arms,260,'GA04','MATCH')),q;
                ASSERT (SELECT v = (label='Missing') FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $shared_literal_context$;

-- §§20.21 SR 1 and 21.2 SR 67. Compare ordinary, empty and padded
-- inputs with a typed FLOAT NULL as one of the arithmetic operands.
DO $open_float_context$
DECLARE
    graph_input record;
    peer record;
    q text;
    rows bigint;
    valid boolean;
    input constant gql.parameter[] :=
        ARRAY[ROW('p',gql.pack_null_parameter('float8'))::gql.parameter];
BEGIN
    FOR graph_input IN VALUES ('MATCH (n:N)',2),('MATCH (n:Missing)',0),
                              ('OPTIONAL MATCH (n:Missing)',1) LOOP
        FOR peer IN VALUES ('n.v+1e0',false),('1e0-n.v',false),('1e0/n.v',false),
                           ('n.v*$p',true) LOOP
            q := format('%1$s RETURN %2$s AS f, NULL=(%2$s) AS l, (%2$s)=(NULL) AS r, ' ||
                        'CASE NULL WHEN = (%2$s) THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END AS c',
                        graph_input.column1,peer.column1);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN graph_input.column1 LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN graph_input.column1 LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END,'ctx25'),q;
            SELECT count(*), coalesce(bool_and(l IS NULL AND r IS NULL AND c IS FALSE AND
                   (f IS NULL) = (peer.column2 OR graph_input.column2<>2)),true)
            INTO rows,valid FROM gql.request(q,input) t(f float8,l boolean,r boolean,c boolean);
            ASSERT rows=graph_input.column2 AND valid,q;
        END LOOP;
    END LOOP;
END $open_float_context$;

-- One repeated captured term keeps the FLOAT64 result of the first
-- operation, including when the declared FLOAT operand is NULL.
DO $replayed_open_float_context$
DECLARE
    operation record;
    seed record;
    args gql.parameter[];
    q text;
    values_seen float8[];
BEGIN
    FOR operation IN SELECT * FROM (VALUES
        ('$q+n.v+n.v',ARRAY[3::float8,5::float8]),
        ('$q' || repeat('*n.v',520),ARRAY[1::float8,power(2::float8,520)]),
        ('n.v' || repeat('*$q',520),ARRAY[1::float8,2::float8]),
        ('$q' || repeat('+n.v*n.v+n.v',260),ARRAY[521::float8,1561::float8]),
        ('n.v' || repeat('*$q*n.v',260),ARRAY[1::float8,power(2::float8,261)])
    ) AS cases(peer,expected) LOOP
        FOR seed IN SELECT * FROM (VALUES
            (gql.pack_property_scalar(1::float8),false),
            (gql.pack_null_parameter('float8'),true)
        ) AS seeds(parameter,is_null) LOOP
            args := ARRAY[ROW('q',seed.parameter)::gql.parameter];
            q := format('MATCH (n:N) RETURN %s AS v',operation.peer);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'ctx25'),q;
            SELECT array_agg(v ORDER BY v) INTO values_seen FROM gql.request(q,args) t(v float8);
            ASSERT values_seen = CASE WHEN seed.is_null THEN ARRAY[NULL::float8,NULL::float8]
                                      ELSE operation.expected END,q;

            q := format('MATCH (n:N) RETURN (NULL) = (%1$s) AS l, (%1$s) = NULL AS r, ' ||
                        'CASE NULL WHEN = (%1$s) THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END AS c',
                        operation.peer);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'ctx25'),q;
            ASSERT (SELECT count(*) = 2 AND bool_and(l IS NULL AND r IS NULL AND c IS FALSE)
                    FROM gql.request(q,args) t(l boolean,r boolean,c boolean)),q;
        END LOOP;
    END LOOP;
END $replayed_open_float_context$;

-- §§20.21 SR 1 and 21.2 SR 67. check_result_sites inspects the
-- captured and replayed comparison inputs. Check public execution and flags.
DO $captured_comparison_context$
DECLARE
    op record;
    seed record;
    args gql.parameter[];
    peer text;
    q text;
    value numeric;
    comparison boolean;
BEGIN
    FOR op IN SELECT * FROM (VALUES
        ('*$p',1001,1),('+$p',481,521),('+ -2',481,-1039),('+8/-2',1000,-2079)
    ) AS ops(term,result_scale,result_value) LOOP
        peer := '$q' || repeat(op.term,520);
        FOR seed IN SELECT * FROM (VALUES
            (gql.pack_exact_scalar(('1.' || repeat('0',481))::numeric),false),
            (gql.pack_null_parameter('numeric',481),true),
            (NULL::gql.property_scalar,true)
        ) AS seeds(parameter,is_null) LOOP
            args := ARRAY[ROW('p',gql.pack_exact_scalar(1.0))::gql.parameter,
                          ROW('q',seed.parameter)::gql.parameter];
            q := format('RETURN %s AS v',peer);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            SELECT v INTO STRICT value FROM gql.request(q,args) t(v numeric);
            ASSERT CASE WHEN seed.is_null THEN value IS NULL
                        ELSE value = op.result_value AND scale(value) = op.result_scale END,q;
            FOREACH q IN ARRAY ARRAY[
                format('RETURN (NULL) = (%s) AS v',peer),
                format('RETURN (%s) = NULL AS v',peer)
            ] LOOP
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                SELECT v INTO STRICT comparison FROM gql.request(q,args) t(v boolean);
                ASSERT comparison IS NULL,q;
            END LOOP;
            q := format('RETURN CASE NULL WHEN = (%s) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v',peer);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            SELECT v INTO STRICT comparison FROM gql.request(q,args) t(v boolean);
            ASSERT comparison IS FALSE,q;
        END LOOP;
    END LOOP;
END $captured_comparison_context$;

-- Keep open and approximate operands outside the exact declaration proof.
-- Ordered replay must still raise the first reached arithmetic error.
DO $literal_suffix_context$
DECLARE
    maximum constant gql.property_scalar := gql.pack_exact_scalar(repeat('9',131072)::numeric);
    typed_null constant gql.property_scalar := gql.pack_null_parameter('numeric',481);
    item record;
    args gql.parameter[];
    q text;
    comparison boolean;
    detail text;
BEGIN
    q := 'MATCH (n:N) RETURN (NULL) = (n.v' || repeat('+8/-2',520) || ') AS v';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'ctx25'),q;
    ASSERT (SELECT count(*) = 2 AND bool_and(v IS NULL) FROM gql.request(q) t(v boolean)),q;
    args := ARRAY[ROW('q',gql.pack_property_scalar(1::float8))::gql.parameter];
    q := 'RETURN $q' || repeat('+ -2',520) || ' AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
    ASSERT (SELECT v = -1039 FROM gql.request(q,args) t(v float8)),q;
    q := 'RETURN (NULL) = ($q' || repeat('+ -2',520) || ') AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
    SELECT v INTO STRICT comparison FROM gql.request(q,args) t(v boolean);
    ASSERT comparison IS NULL,q;

    FOR item IN SELECT * FROM (VALUES
        ('$q' || repeat('+1-1',260) || '+1/0',maximum,'22003'),
        ('$q' || repeat('+1-1',260) || '+1/0',typed_null,'22012'),
        ('1/0+$q' || repeat('+1',520),maximum,'22012'),
        ('$q' || repeat('-1+1',260),maximum,NULL)
    ) AS cases(peer,seed,status) LOOP
        args := ARRAY[ROW('q',item.seed)::gql.parameter];
        FOREACH q IN ARRAY ARRAY[
            format('RETURN (%s) = NULL AS v',item.peer),
            format('RETURN (NULL) = (%s) AS v',item.peer)
        ] LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                SELECT v INTO STRICT comparison FROM gql.request(q,args) t(v boolean);
                ASSERT item.status IS NULL AND comparison IS NULL,q;
            EXCEPTION WHEN division_by_zero OR numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLSTATE = item.status AND detail = 'Status: error: data exception - ' ||
                    CASE item.status WHEN '22003' THEN 'numeric value out of range' ELSE 'division by zero' END,q;
            END;
        END LOOP;
    END LOOP;
END $literal_suffix_context$;

-- §20.21 SR 1 a. Binary64 is selected whether the declared FLOAT
-- operand is the seed or one of the repeated operands.
DO $replayed_float_context$
DECLARE
    operation record;
    seed record;
    diagnostic record;
    args gql.parameter[];
    q text;
    comparison boolean;
    value float8;
    detail text;
BEGIN
    PERFORM set_config('client_min_messages','warning',true);
    FOR operation IN SELECT * FROM (VALUES
        ('$q' || repeat('+ -2',520),-1039::float8),
        ('$p' || repeat('*$p*$q',520),1::float8),
        ('-(CASE WHEN TRUE THEN ($q' || repeat('+$p',520) || ') ELSE 7 END)',-521::float8)
    ) AS cases(peer,expected) LOOP
        FOR seed IN SELECT * FROM (VALUES
            (gql.pack_property_scalar(1::float8),false),
            (gql.pack_null_parameter('double precision'),true)
        ) AS seeds(parameter,is_null) LOOP
            args := ARRAY[ROW('p',gql.pack_exact_scalar(1.0))::gql.parameter,
                          ROW('q',seed.parameter)::gql.parameter];
            q := format('RETURN %s AS v',operation.peer);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            SELECT v INTO STRICT value FROM gql.request(q,args) t(v float8);
            ASSERT value IS NOT DISTINCT FROM CASE WHEN NOT seed.is_null THEN operation.expected END,q;
            FOREACH q IN ARRAY ARRAY[
                format('RETURN (%s) = NULL AS v',operation.peer),
                format('RETURN (NULL) = (%s) AS v',operation.peer)
            ] LOOP
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                SELECT v INTO STRICT comparison FROM gql.request(q,args) t(v boolean);
                ASSERT comparison IS NULL,q;
            END LOOP;
            q := format('RETURN CASE NULL WHEN = (%s) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v',
                        operation.peer);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            SELECT v INTO STRICT comparison FROM gql.request(q,args) t(v boolean);
            ASSERT comparison IS FALSE,q;
        END LOOP;
    END LOOP;

    q := 'RETURN $q' || repeat('+$p',520) || ' AS v';
    args := ARRAY[ROW('q',gql.pack_property_scalar(9007199254740992::float8))::gql.parameter,
                  ROW('p',gql.pack_exact_scalar(1))::gql.parameter];
    ASSERT (SELECT v = 9007199254740992::float8 FROM gql.request(q,args) t(v float8)),q;
    FOR diagnostic IN SELECT * FROM (VALUES
        ('$q' || repeat('*$p',520),1e308::float8,2,'22003'),
        ('$q' || repeat('*$p',520) || '/0',1::float8,1,'22012')
    ) AS cases(peer,seed,factor,status) LOOP
        args := ARRAY[ROW('q',gql.pack_property_scalar(diagnostic.seed))::gql.parameter,
                      ROW('p',gql.pack_exact_scalar(diagnostic.factor))::gql.parameter];
        q := format('RETURN (NULL) = (%s) AS v',diagnostic.peer);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
        BEGIN
            PERFORM FROM gql.request(q,args) t(v boolean);
            RAISE EXCEPTION 'replayed FLOAT arithmetic did not report %',diagnostic.status;
        EXCEPTION WHEN division_by_zero OR numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = diagnostic.status AND detail = 'Status: error: data exception - ' ||
                CASE diagnostic.status WHEN '22003' THEN 'numeric value out of range' ELSE 'division by zero' END,q;
        END;
    END LOOP;
END $replayed_float_context$;

-- §20.21 SR 2. The signs retain the material declaration of COUNT
-- while a null operand or padded element supplies the value zero.
DO $signed_counts$
DECLARE
    sample record;
    q text;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        (''::text,'1',1,1),('', 'NULL',1,0),
        ('MATCH (n:N) ','n',2,1),('OPTIONAL MATCH (n:Missing) ','n',1,0),
        ('MATCH (n:Missing) ','1',0,0)
    ) forms(prefix,operand,cardinality,expected) LOOP
        q := sample.prefix || format('RETURN COUNT(%1$s) AS c,+COUNT(%1$s) AS p,-COUNT(%1$s) AS m',
                                     sample.operand);
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN sample.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN sample.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),q;
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN sample.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN sample.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END,'ctx25'),q;
        ASSERT (SELECT count(*)=sample.cardinality AND (sample.cardinality=0 OR
                       bool_and(c=sample.expected AND p=c AND m=-c))
                FROM gql.request(q) t(c bigint,p bigint,m bigint)),q;
    END LOOP;
END $signed_counts$;

-- §20.4 SR 3. A typed NULL keeps its parameter value type in a
-- string operand. A plain SQL NULL uses the legacy host convention.
DO $parameter_null_type_boundary$
DECLARE
    plain constant gql.parameter[] := ARRAY[ROW('p',NULL)::gql.parameter];
    bool_null constant gql.parameter[] := ARRAY[
        ROW('p',gql.pack_null_parameter('boolean'))::gql.parameter];
    string_null constant gql.parameter[] := ARRAY[
        ROW('p',gql.pack_null_parameter('text'))::gql.parameter];
    projection constant text := 'RETURN $p AS v';
    string_operand constant text := 'RETURN CHAR_LENGTH($p) AS v';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(projection));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(string_operand));
    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL)
        FROM gql.request(projection,plain) t(v boolean));
    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL)
        FROM gql.request(projection,bool_null) t(v boolean));
    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL)
        FROM gql.request(projection,string_null) t(v gql.property_scalar));
    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL)
        FROM gql.request(string_operand,plain) t(v integer));
    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL)
        FROM gql.request(string_operand,string_null) t(v integer));
    BEGIN
        PERFORM FROM gql.request(string_operand,bool_null) t(v integer);
        RAISE EXCEPTION 'CHAR_LENGTH accepted a parameter with Boolean PVT';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        NULL;
    END;
END $parameter_null_type_boundary$;

-- §§20.4 SR 3 and 22.1 SR 5. One request dictionary entry has one
-- parameter value type, even in a dead branch or on an empty input.
-- Under IW006 the host's untagged NULL has no saved declaration here.
-- IS NULL imposes no family. Distinct names $p and $P are independent.
DO $parameter_null_families$
DECLARE
    pair record;
    binding record;
    args gql.parameter[];
    shared_q text;
    q text;
    flags jsonb;
    conflict boolean;
    matched boolean;
    detail text;
    accepted integer := 0;
    rejected integer := 0;
    unflagged_conflicts integer := 0;
BEGIN
    FOR pair IN
        WITH operands(expr,family,expected) AS (VALUES
            ('$p IS TRUE','bool',false),('$p=TRUE','bool',NULL),
            ('CHAR_LENGTH($p) IS NULL','string',true),('$p=''a''','string',NULL),
            ('($p+1) IS NULL','number',true),('$p=1','number',NULL),
            ('$p IS NULL',NULL,true)
        )
        SELECT l.expr AS lhs,r.expr AS rhs,l.family AS lf,r.family AS rf,
               l.expected AS xval,coalesce(f.fixed_y,r.expected) AS yval,f.fmt,f.n
        FROM operands l CROSS JOIN operands r CROSS JOIN (VALUES
            ('RETURN %s AS x,%s AS y',1,NULL),
            ('MATCH (:N) RETURN %s AS x,%s AS y',2,NULL),
            ('MATCH (:Missing) RETURN %s AS x,%s AS y',0,NULL),
            ('RETURN %s AS x,CASE WHEN TRUE THEN TRUE ELSE %s END AS y',1,true),
            ('RETURN %s AS x,EXISTS { MATCH (:Missing) RETURN %s AS hit } AS y',1,false)
        ) f(fmt,n,fixed_y)
    LOOP
        shared_q := format(pair.fmt,pair.lhs,pair.rhs);
        flags := pg_temp.arm_features(shared_q,shared_q,1,'PGGQL_NULL_TEST_EXPRESSION',
                                      '(?<=CHAR_LENGTH[(][$]p[)] )IS');
        ASSERT pg_temp.check_shared_headings(shared_q,'',flags),shared_q;
        FOR binding IN SELECT * FROM (VALUES
            ('plain',NULL,NULL::gql.property_scalar),
            ('bool','bool',gql.pack_null_parameter('bool')),
            ('text','string',gql.pack_null_parameter('text')),
            ('int','number',gql.pack_null_parameter('int4')),
            ('decimal','number',gql.pack_null_parameter('numeric',3)),
            ('split',NULL,NULL)
        ) b(kind,family,frame) LOOP
            args := ARRAY[ROW('p',binding.frame)::gql.parameter];
            q := shared_q;
            IF binding.kind='split' THEN
                q := format(pair.fmt,pair.lhs,replace(pair.rhs,'$p','$P'));
                ASSERT pg_temp.check_shared_headings(q,'',flags),q;
                args := args || ROW('P',NULL)::gql.parameter;
                conflict := false;
            ELSIF binding.kind='plain' THEN
                conflict := coalesce(pair.lf<>pair.rf,false);
                IF conflict AND flags='[]'::jsonb THEN
                    unflagged_conflicts := unflagged_conflicts+1;
                END IF;
            ELSE
                conflict := coalesce(binding.family<>pair.lf OR binding.family<>pair.rf,false);
            END IF;
            BEGIN
                SELECT count(*)=pair.n AND count(*) FILTER (WHERE
                    x IS NOT DISTINCT FROM pair.xval AND y IS NOT DISTINCT FROM pair.yval)=pair.n
                INTO STRICT matched FROM gql.request(q,args) t(x boolean,y boolean);
                ASSERT NOT conflict AND matched,binding.kind||' '||q;
                accepted := accepted+1;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT conflict,binding.kind||' '||q||' '||SQLERRM;
                rejected := rejected+1;
            END;
        END LOOP;
    END LOOP;
    ASSERT accepted=550 AND rejected=920 AND unflagged_conflicts=80;

    -- The simple CASE selector has a placeholder at each WHEN. A WHERE
    -- truth test can use a separate Boolean operand path.
    args := ARRAY[ROW('p',NULL)::gql.parameter];
    FOREACH q IN ARRAY ARRAY[
        'RETURN CASE $p WHEN 1 THEN TRUE ELSE FALSE END AS x,$p IS TRUE AS y',
        'RETURN CASE 1 WHEN $p THEN TRUE ELSE FALSE END AS x,$p IS TRUE AS y',
        'RETURN (-$p) IS NULL AS x,$p IS TRUE AS y',
        'RETURN 1=$"p" AS x,$p IS TRUE AS y',
        'MATCH (:N) WHERE $p IS TRUE RETURN TRUE AS x,$p=1 AS y',
        'RETURN $p IS TRUE AS x NEXT RETURN x,$p=1 AS y'
    ] LOOP
        flags := CASE WHEN strpos(q,'NEXT')>0
            THEN jsonb_build_array(jsonb_build_array('GQ20',strpos(q,'NEXT'))) ELSE '[]'::jsonb END;
        ASSERT pg_temp.check_shared_headings(q,'',flags),q;
        BEGIN
            PERFORM FROM gql.request(q,args) t(x boolean,y boolean);
            RAISE EXCEPTION 'inconsistent uses accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: syntax error or access rule violation',detail;
        END;
    END LOOP;
    ASSERT (SELECT x AND y IS NULL FROM gql.request(
        'RETURN CASE $p WHEN IS NULL THEN TRUE ELSE FALSE END AS x,$p=1 AS y',args) t(x boolean,y boolean));
END $parameter_null_families$;
\echo NULL parameter families checked on 551 valid and 926 conflicting uses

-- §§14.11 SR 11–12, 20.4 SR 3 and 22.1 SR 5. A direct projection of
-- a request parameter shares the type of its other occurrences. Check
-- both dictionaries against the same declaration before SQL delivery.
CREATE FUNCTION pg_temp.check_parameter_projection(text,gql.parameter[],text,integer)
RETURNS boolean AS '$libdir/pg_gql','pg_gql_test_parameter_projection' LANGUAGE C STRICT;

DO $parameter_null_projections$
DECLARE
    sample record;
    frame gql.property_scalar;
    args gql.parameter[];
    q text;
    flags jsonb;
    matched boolean;
    accepted integer := 0;
    rejected integer := 0;
BEGIN
    FOR sample IN
        SELECT * FROM (VALUES
            ('$p=1','DECIMAL',0,'numeric',gql.pack_null_parameter('numeric',0),NULL),
            ('$p=1.234','DECIMAL',3,'numeric',gql.pack_null_parameter('numeric',3),NULL),
            ('$p=1e0','FLOAT64',10,'float8',gql.pack_null_parameter('float8'),NULL),
            ('$p=''a''','STRING',0,'gql.property_scalar',gql.pack_null_parameter('text'),NULL),
            ('$p=TRUE','BOOL',0,'boolean',gql.pack_null_parameter('bool'),NULL),
            ('$p IS TRUE','BOOL',0,'boolean',gql.pack_null_parameter('bool'),false),
            ('($p+1) IS NULL','DECIMAL',0,'numeric',gql.pack_null_parameter('numeric',0),true),
            ('CHAR_LENGTH($p) IS NULL','STRING',0,'gql.property_scalar',gql.pack_null_parameter('text'),true),
            ('$p IS NULL','BOOL',0,'boolean',gql.pack_null_parameter('bool'),true)
        ) peers(expr,declared,scale,carrier,typed,expected)
        CROSS JOIN (VALUES ('',1),('MATCH (:Missing) ',0),('MATCH (:N) ',2)) inputs(prefix,n)
        CROSS JOIN (VALUES
            ('RETURN $p AS v,%s AS b','v %s,b boolean',false),
            ('RETURN %s AS b,$p AS v','b boolean,v %s',false),
            ('RETURN $p AS v NEXT RETURN v,%s AS b','v %s,b boolean',false),
            ('RETURN $p AS v NEXT RETURN v,%s AS b','v %s,b boolean',true)
        ) forms(fmt,layout,via_alias)
    LOOP
        q := sample.prefix||format(sample.fmt,CASE WHEN sample.via_alias
            THEN replace(sample.expr,'$p','v') ELSE sample.expr END);
        flags := pg_temp.arm_features(q,q,1,'GQ20','NEXT')
              || pg_temp.arm_features(q,q,1,'GL04','1[.]234');
        IF strpos(q,'CHAR_LENGTH')>0 THEN
            flags := flags||jsonb_build_array(jsonb_build_array('PGGQL_NULL_TEST_EXPRESSION',strpos(q,'IS NULL')));
        END IF;
        ASSERT pg_temp.check_shared_headings(q,'',flags),q;
        FOREACH frame IN ARRAY ARRAY[NULL::gql.property_scalar,sample.typed] LOOP
            args := ARRAY[ROW('p',frame)::gql.parameter];
            -- An alias after NEXT is not another occurrence of $p.
            -- With no other occurrence the host still defaults to BOOL.
            IF frame IS NULL AND sample.via_alias AND sample.declared<>'BOOL' THEN
                BEGIN
                    PERFORM FROM gql.request(q,args) t(v boolean,b boolean);
                    RAISE EXCEPTION 'alias changed the input declaration in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    rejected := rejected+1;
                END;
                CONTINUE;
            END IF;
            ASSERT pg_temp.check_parameter_projection(q,args,sample.declared,sample.scale),q;
            EXECUTE format('SELECT count(*)=$3 AND count(*) FILTER (WHERE v IS NULL AND
                b IS NOT DISTINCT FROM $4)=$3 FROM gql.request($1,$2) t(%s)',format(sample.layout,sample.carrier))
                INTO STRICT matched USING q,args,sample.n,sample.expected;
            ASSERT matched,q;
            accepted := accepted+1;
        END LOOP;
    END LOOP;
    ASSERT accepted=198 AND rejected=18;
END $parameter_null_projections$;
\echo NULL parameter projections checked on 198 declarations and 18 incompatible alias uses

-- Same dictionary entry across comparisons, simple CASE, child scopes
-- and sort keys. Literal scale selection is an IW006 host decision.
DO $parameter_projection_peers$
DECLARE
    sample record;
    args gql.parameter[] := ARRAY[ROW('p',NULL)::gql.parameter,ROW('P',NULL)::gql.parameter];
    q text;
    flags jsonb;
    matched boolean;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('$p=-1.230',3,NULL),('(1.230)=($p)',3,NULL),('(+$p)=1.23',2,NULL),
        ('($p*1.20) IS NULL',2,true),('(1.20/$p) IS NULL',2,true),
        ('$p=1 AND $p=1.2340',4,NULL),('$p=1.2340 AND $p=1',4,NULL),
        ('$p=1.20 AND $p=1e0',10,NULL),('$p=1e0 AND $p=1.20',10,NULL),
        ('CASE $p WHEN 1 THEN TRUE ELSE FALSE END',0,false),
        ('CASE 1 WHEN $p THEN TRUE ELSE FALSE END',0,false),
        ('CASE $p WHEN 1,2.200 THEN TRUE ELSE FALSE END',3,false),
        ('CASE WHEN TRUE THEN TRUE ELSE $p=1.20 END',2,true),
        ('EXISTS { MATCH (:Missing) RETURN $p=1.20 AS b }',2,false),
        ('NULLIF($p,1.20) IS NULL',2,true),
        ('RETURN $p AS v,TRUE AS b ORDER BY $p=1.20',2,true),
        ('MATCH (:N) WHERE $p=1.20 RETURN $p AS v,TRUE AS b',2,true),
        ('MATCH (:N) WHERE 1.20=$p RETURN $p AS v,TRUE AS b',2,true),
        ('RETURN $p=1.20 AS b NEXT RETURN $p AS v,b',2,NULL),
        ('RETURN $p AS v,$P=1.20 AS b',-1,NULL),
        ('RETURN $p AS v,$"p"=1.20 AS b',2,NULL)
    ) peers(body,scale,expected) LOOP
        q := CASE WHEN sample.body LIKE 'MATCH %' OR sample.body LIKE 'RETURN %' THEN sample.body
                  ELSE 'RETURN $p AS v,'||sample.body||' AS b' END;
        flags := pg_temp.arm_features(q,q,1,'GL04','[0-9]+[.][0-9]+')
              || pg_temp.arm_features(q,q,1,'GQ20','NEXT');
        IF strpos(q,'ORDER BY')>0 THEN
            flags := flags||jsonb_build_array(jsonb_build_array('GQ14',strpos(q,'$p=1.20')));
        END IF;
        ASSERT pg_temp.check_shared_headings(q,'',flags),q;
        ASSERT pg_temp.check_parameter_projection(q,args,
            CASE sample.scale WHEN -1 THEN 'BOOL' WHEN 10 THEN 'FLOAT64' ELSE 'DECIMAL' END,
            greatest(sample.scale,0)),q;
        EXECUTE format('SELECT count(*)=$3 AND count(*) FILTER (WHERE v IS NULL AND
            b IS NOT DISTINCT FROM $4)=$3 FROM gql.request($1,$2) t(v %s,b boolean)',
            CASE sample.scale WHEN -1 THEN 'boolean' WHEN 10 THEN 'float8' ELSE 'numeric' END)
            INTO STRICT matched USING q,args,CASE WHEN q LIKE 'MATCH %' THEN 0 ELSE 1 END,sample.expected;
        ASSERT matched,q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['RETURN $p AS v,$p=1 AND $p=TRUE AS b',
                             'RETURN $p AS v,$p=TRUE AS b NEXT RETURN v,($p=1) AS b'] LOOP
        ASSERT pg_temp.check_shared_headings(q,'',pg_temp.arm_features(q,q,1,'GQ20','NEXT')),q;
        BEGIN
            PERFORM FROM gql.request(q,args) t(v boolean,b boolean);
            RAISE EXCEPTION 'inconsistent parameter declaration in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $parameter_projection_peers$;

-- §§20.9 SR 8 and 20.21 SR 2. A numeric extremum shares its
-- argument's declaration. Compare the parameter heading before execution.
DO $parameter_numeric_extrema$
DECLARE
    sample record;
    q text;
    args gql.parameter[];
    flags jsonb;
    matched boolean;
    n int := 0;
BEGIN
    FOR sample IN SELECT * FROM
      (VALUES ('1','DECIMAL',0),('1.230','DECIMAL',3),('1e0','FLOAT64',10)) nums(lit,kind,s)
      CROSS JOIN (VALUES ('#'),('+#'),('-#'),('ABS(#)'),('MIN(#)'),('MAX(#)'),('MIN(-#)'),('MAX(ABS(#))')) ops(op)
      CROSS JOIN (VALUES (''),('MATCH (:Missing) ')) labels(prefix)
      CROSS JOIN (VALUES ('#=$p'),('$p=#')) sides(cmp)
      CROSS JOIN (VALUES (true),(false)) tags(typed)
    LOOP
        q:=sample.prefix||'RETURN '||replace(sample.cmp,'#',replace(sample.op,'#',sample.lit))||' AS b,$p AS v';
        args:=ARRAY[ROW('p',CASE WHEN sample.typed THEN CASE WHEN sample.kind='FLOAT64'
            THEN gql.pack_null_parameter('float8') ELSE gql.pack_null_parameter('numeric',sample.s) END END)::gql.parameter];
        flags:=pg_temp.arm_features(q,q,1,'GL04','1[.]230')||pg_temp.arm_features(q,q,1,'GF01','ABS');
        ASSERT pg_temp.check_shared_headings(q,'',flags),q;
        ASSERT pg_temp.check_parameter_projection(q,args,sample.kind,sample.s),q;
        EXECUTE format('SELECT count(*)=$3 AND count(*) FILTER (WHERE v IS NULL AND b IS NULL)=$3
                        FROM gql.request($1,$2) t(b boolean,v %s)',
                       CASE sample.kind WHEN 'FLOAT64' THEN 'float8' ELSE 'numeric' END)
            INTO STRICT matched USING q,args,CASE WHEN sample.prefix='' THEN 1 ELSE 0 END;
        ASSERT matched,q;
        n:=n+1;
    END LOOP;
    ASSERT n=192;
    -- Negative control. Diagnose a nonnumeric descriptor before inspecting its numeric name.
    BEGIN
        PERFORM pg_temp.check_parameter_projection('RETURN $p AS v',
            ARRAY[ROW('p',gql.pack_null_parameter('bool'))::gql.parameter],'DECIMAL',0);
        RAISE EXCEPTION 'accepted a Boolean field as numeric';
    EXCEPTION WHEN SQLSTATE 'XX000' THEN
        ASSERT SQLERRM LIKE 'GQL type resolution failed at line %: gql_is_numeric_family(field->family)',SQLERRM;
    END;
END $parameter_numeric_extrema$;
DROP FUNCTION pg_temp.check_parameter_projection(text,gql.parameter[],text,integer);

-- §21.2 SR 67. The wire type applies to a comparison with a NULL
-- literal, including comparison WHENs and the equality inside NULLIF.
DO $parameter_comparison_nulls$
DECLARE
    frame gql.property_scalar;
    args gql.parameter[];
    q text;
BEGIN
    FOREACH frame IN ARRAY ARRAY[
        gql.pack_property_scalar(0.2500::numeric),gql.pack_null_parameter('numeric',4),
        gql.pack_property_scalar(convert_to('ant','UTF8')),gql.pack_null_parameter('text'),
        NULL::gql.property_scalar
    ] LOOP
        args := ARRAY[ROW('p',frame)::gql.parameter];
        q := 'RETURN (NULL)=$p AS cmp,CASE NULL WHEN $p THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q));
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25'));
        ASSERT (SELECT count(*)=1 AND bool_and(cmp IS NULL AND hit IS FALSE)
            FROM gql.request(q,args) t(cmp boolean,hit boolean));
        q := 'MATCH (n:N) ORDER BY NULLIF((NULL),$p) RETURN TRUE AS ok';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]);
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'ctx25');
        ASSERT (SELECT count(*)=2 AND bool_and(ok) FROM gql.request(q,args) t(ok boolean));
    END LOOP;
END $parameter_comparison_nulls$;

-- §§20.4 SR 3, 5.3.2.3 and 5.3.2.4. The supplied parameter type
-- applies to a string operand before the CASE branch is selected.
DO $parameter_annotation_branch$
DECLARE
    item record;
    q text;
    result text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        (FALSE,gql.pack_property_scalar(convert_to('fox','UTF8')),TRUE,'keep'::text),
        (TRUE,gql.pack_property_scalar(convert_to('fox','UTF8')),TRUE,'FOX'),
        (TRUE,gql.pack_null_parameter('text'),TRUE,NULL),
        (FALSE,gql.pack_property_scalar(TRUE),FALSE,NULL),
        (TRUE,gql.pack_property_scalar(TRUE),FALSE,NULL),
        (FALSE,gql.pack_null_parameter('boolean'),FALSE,NULL)
    ) AS cases(take_branch,payload,valid,expected)
    LOOP
        q := format('RETURN CASE WHEN %s THEN UPPER($p) ELSE ''keep'' END AS v',
                    CASE WHEN item.take_branch THEN 'TRUE' ELSE 'FALSE' END);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        BEGIN
            SELECT convert_from((gql.unpack_property_scalar(v)).utf8,'UTF8') INTO STRICT result
            FROM gql.request(q,ARRAY[ROW('p',item.payload)::gql.parameter]) t(v gql.property_scalar);
            ASSERT item.valid AND result IS NOT DISTINCT FROM item.expected,q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT NOT item.valid,q;
        END;
    END LOOP;
END $parameter_annotation_branch$;

-- §§5.3.1, 20.7 SR1(b), and 24.3. The implicit NULLIF comparison
-- is evaluated only when its branch is reached.
DO $nullif_implicit_comparison$
DECLARE
    q text;
    trial record;
    code text;
    detail text;
    args constant gql.parameter[] := ARRAY[
        ROW('b',gql.pack_null_parameter('boolean'))::gql.parameter,
        ROW('s',gql.pack_null_parameter('text'))::gql.parameter];
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN CASE WHEN TRUE THEN TRUE ELSE NULLIF(TRUE,''fox'') END AS ok',
        'RETURN CASE WHEN FALSE THEN NULLIF(''fox'',TRUE) IS NULL ELSE TRUE END AS ok',
        'RETURN NULLIF(TRUE,FALSE) IS TRUE AND NULLIF(TRUE,TRUE) IS NULL AS ok',
        'RETURN NULLIF(''fox'',''wolf'')=''fox'' AND NULLIF(''fox'',''fox'') IS NULL AS ok',
        'RETURN NULLIF($b,''fox'') IS NULL AND NULLIF(TRUE,$s) IS TRUE AS ok',
        'RETURN NULLIF($s,TRUE) IS NULL AND NULLIF(''fox'',$b)=''fox'' AS ok'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT (SELECT ok IS TRUE FROM gql.request(q,args) t(ok boolean)),q;
    END LOOP;
    FOR trial IN SELECT * FROM (VALUES
        ('RETURN NULLIF(TRUE,''fox'') IS NULL AS ok','22G04',NULL),
        ('RETURN NULLIF(''fox'',TRUE) IS NULL AS ok','22G04',NULL),
        ('RETURN CASE WHEN TRUE THEN TRUE ELSE TRUE = ''fox'' END AS ok','42000','GA04'),
        ('RETURN CASE TRUE WHEN ''fox'' THEN FALSE ELSE TRUE END AS ok','42000','GA04')
    ) AS cases(statement,sqlstate,feature) LOOP
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(trial.statement))
            = array_remove(ARRAY[trial.feature],NULL),trial.statement;
        BEGIN
            PERFORM FROM gql.request(trial.statement) t(ok boolean);
            RAISE EXCEPTION 'expected % in %',trial.sqlstate,trial.statement;
        EXCEPTION WHEN SQLSTATE '22G04' OR SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS code = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT code = trial.sqlstate,trial.statement || ': ' || code;
            IF code = '22G04' THEN
                ASSERT detail = 'Status: error: data exception - values not comparable',trial.statement;
            END IF;
        END;
    END LOOP;
END $nullif_implicit_comparison$;

-- §§20.21 SR 2, 20.22 GR 5. A field keeps its own integer range,
-- including through ABS and extrema. A CASE (including NULLIF) or
-- dyadic expression combines exact numbers at general precision.
DO $factor_domains$
DECLARE
    typ text;
    floor_value numeric;
    head text;
    expr text;
    q text;
BEGIN
    FOR typ, floor_value IN VALUES ('INT8',-128), ('INT16',-32768),
        ('INT32',-2147483648), ('INT64',-9223372036854775808)
    LOOP
        head := format('LET x TYPED RECORD {v %s} = {v:%s} RETURN ', typ, floor_value);
        FOREACH expr IN ARRAY ARRAY[
            '-x.v', 'ABS(x.v)', 'ABS(ABS(x.v))', 'ABS(+x.v)',
            'ABS(CAST(' || floor_value || ' AS ' || typ || '))',
            '-{z:CAST(' || floor_value || ' AS ' || typ || ')}.z',
            'x.v AS a NEXT RETURN ABS(a)', 'MIN(x.v) AS a NEXT RETURN -a',
            'MAX(x.v) AS a NEXT RETURN ABS(a)'
        ] LOOP
            q := head || expr || '=0 AS ok';
            BEGIN
                PERFORM FROM gql.request(q) t(ok boolean);
                RAISE EXCEPTION 'missed integer overflow in %', q;
            EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
            END;
        END LOOP;
        FOREACH expr IN ARRAY ARRAY[
            'NULLIF(x.v,0)', 'COALESCE(x.v,x.v)', 'CASE WHEN TRUE THEN x.v END',
            'CASE 1 WHEN 1 THEN x.v ELSE x.v END', 'x.v+0'
        ] LOOP
            q := head || expr || ' AS y NEXT RETURN y AS z NEXT RETURN -z=' ||
                 (-floor_value) || ' AND ABS(z)=' || (-floor_value) || ' AS ok';
            ASSERT (SELECT ok FROM gql.request(q) t(ok boolean)),q;
        END LOOP;
        q := head || 'CASE WHEN TRUE THEN 7 ELSE ABS(x.v) END = 7 AS ok';
        ASSERT (SELECT ok FROM gql.request(q) t(ok boolean)),q;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request(
        'LET x TYPED RECORD {v INT8}={v:-127} RETURN ABS(x.v)=127 AND -x.v=127 AS ok') t(ok boolean));
    ASSERT (SELECT ok FROM gql.request(
        'RETURN ABS(CAST(NULL AS INT8)) IS NULL AND ABS(CAST(255 AS UINT8))=255 AS ok') t(ok boolean));
    BEGIN
        PERFORM FROM gql.request('LET x TYPED RECORD {v UINT8}={v:1} RETURN -ABS(x.v)=0 AS ok') t(ok boolean);
        RAISE EXCEPTION 'unsigned ABS lost its domain';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    -- An unselected overflow cannot poison the widened output.
    ASSERT (SELECT ok FROM gql.request(
        'LET x TYPED RECORD {v INT8}={v:-128} RETURN CASE WHEN TRUE THEN x.v ELSE ABS(x.v) END AS v
         NEXT RETURN ABS(v)=128 AS ok') t(ok boolean));
    ASSERT (SELECT ok FROM gql.request(
        'LET x TYPED RECORD {v INT8}={v:-128} RETURN NULLIF(x.v,x.v) AS v
         NEXT RETURN ABS(v) IS NULL AS ok') t(ok boolean));
    q := 'RETURN ' || repeat('ABS(',28) || 'CAST(-127 AS INT8)' || repeat(')',28) || '=127 AS ok';
    ASSERT (SELECT ok FROM gql.request(q) t(ok boolean)),q;
END $factor_domains$;

-- §§16.3, 22.6 and 22.13. Keep both complete operands separate
-- from the child record used to evaluate the local candidate.
CREATE FUNCTION pg_temp.check_pattern_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_pattern_sites' LANGUAGE C;
BEGIN;
DO $pattern_sites$
DECLARE
    stmt text;
    pattern text;
    cond text;
    expected integer;
BEGIN
    ASSERT pg_temp.check_pattern_sites();
    FOR stmt,expected IN VALUES
        ('MATCH () WHERE EXISTS { RETURN TRUE AS t } RETURN TRUE AS b',2),
        ('MATCH (x:N),(y:N) MATCH (y),(x) WHERE EXISTS { RETURN x AS t } RETURN TRUE AS b',4),
        ('MATCH (x:N),(f:N) RETURN EXISTS { MATCH (y:N),(p:N) ORDER BY y.v MATCH (x),(y),(z)
            WHERE EXISTS { RETURN x.v+z.v AS k } RETURN z } AS b',4),
        ('MATCH (n:N) RETURN EXISTS { OPTIONAL MATCH (n:Missing)
            MATCH (m:N) WHERE EXISTS { RETURN n AS z } RETURN m } AS b',2),
        ('MATCH (x:N) MATCH (x:Missing) WHERE EXISTS { RETURN x AS k } RETURN TRUE AS b',0)
    LOOP
        ASSERT pg_temp.check_heading_flags(stmt,
            CASE WHEN stmt LIKE 'MATCH ()%' THEN ARRAY[]::integer[] ELSE ARRAY[1] END),stmt;
        ASSERT (SELECT count(*)=expected AND coalesce(bool_and(b),true)
                FROM gql.request(stmt) t(b boolean)),stmt;
    END LOOP;
    PERFORM gql.request('INSERT (:A {b:TRUE,v:1})-[:E {b:TRUE,v:1}]->(:A {b:TRUE,v:1})');
    FOR pattern,expected IN VALUES
        ('(x:A%s)',2), ('(z:A)<-[x:E%s]-(w:A)',1),
        ('(z:A)-[x:E%s]->(w:A)',1), ('(z:A)-[x:E%s]-(w:A)',2)
    LOOP
        FOREACH cond IN ARRAY ARRAY[
            ' WHERE EXISTS { RETURN TRUE AS x }',
            ' WHERE x.b = (EXISTS { RETURN TRUE AS t })',
            ' {b: EXISTS { RETURN TRUE AS t }}',
            ' {v:1,b: EXISTS { RETURN x AS t }}']
        LOOP
            stmt := 'MATCH '||format(pattern,cond)||' RETURN TRUE AS b';
            ASSERT pg_temp.check_heading_flags(stmt, ARRAY[1]),stmt;
            ASSERT (SELECT count(*)=expected AND bool_and(b)
                    FROM gql.request(stmt) t(b boolean)),stmt;
        END LOOP;
        FOREACH cond IN ARRAY ARRAY[
            ' WHERE x.b = (EXISTS { RETURN TRUE AS x })',
            ' {b: EXISTS { RETURN TRUE AS x }}',
            ' {v:1,b: EXISTS { RETURN EXISTS { RETURN TRUE AS x } AS t }}']
        LOOP
            stmt := 'MATCH '||format(pattern,cond)||' RETURN TRUE AS b';
            BEGIN
                PERFORM FROM gql.request(stmt) t(b boolean);
                RAISE EXCEPTION 'missing property owner in %',stmt;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM LIKE '%"x" conflicts with a fixed outer binding%',SQLERRM;
            END;
        END LOOP;
    END LOOP;
    -- An anonymous property owner introduces no visible x.
    ASSERT (SELECT count(*)=2 FROM gql.request(
        'MATCH (:A {b: EXISTS { RETURN TRUE AS x }}) RETURN TRUE AS b') t(b boolean));
END $pattern_sites$;
ROLLBACK;

-- §4.8.2 and §16.3 GR 6 d). An unreferenced overlap disappears
-- only inside the candidate. The caller keeps every original field.
DO $child_overrides$
DECLARE
    q text;
    expected int;
    hits int;
    name text;
BEGIN
    FOR q,expected,hits IN VALUES
        ('MATCH (x:N) MATCH (x:N) WHERE EXISTS { RETURN TRUE AS x } RETURN x.v=1 AS b',2,1),
        ('MATCH (x:N) OPTIONAL MATCH (x:Missing) WHERE EXISTS { RETURN TRUE AS x }
          RETURN x.v=1 AS b',2,1),
        ('MATCH (x:N),(p:N) MATCH (x:N WHERE EXISTS { RETURN TRUE AS x })
          MATCH (p:N) RETURN x IS NOT NULL AS b',4,4),
        ('MATCH (x:N),(f:N) RETURN EXISTS { MATCH (y:N),(p:N) ORDER BY y MATCH (x),(y),(z)
          WHERE EXISTS { RETURN TRUE AS x,TRUE AS y } RETURN z } AS b',4,4),
        ('MATCH (x:N) RETURN EXISTS { MATCH (x:N WHERE EXISTS { RETURN TRUE AS x })
          RETURN x AS inner_node } AS b',2,2)
    LOOP
        ASSERT pg_temp.check_heading_flags(q, CASE
            WHEN q LIKE 'MATCH (x:N) OPTIONAL%' THEN ARRAY[]::integer[]
            WHEN q LIKE 'MATCH (x:N),(p:N)%' THEN ARRAY[1,strpos(q,'MATCH (x:N WHERE'),strpos(q,'MATCH (p:N)')]
            ELSE ARRAY[1] END),q;
        ASSERT (SELECT count(*)=expected AND count(*) FILTER (WHERE b)=hits
                FROM gql.request(q) t(b boolean)),q;
    END LOOP;
    FOR q,name IN VALUES
        ('MATCH (x:N),(f:N) RETURN EXISTS { MATCH (y:N),(p:N) ORDER BY y MATCH (x),(y),(z)
          WHERE EXISTS { RETURN TRUE AS f } RETURN z } AS b','f'),
        ('MATCH (x:N),(f:N) RETURN EXISTS { MATCH (y:N),(p:N) ORDER BY y MATCH (x),(y),(z)
          WHERE EXISTS { RETURN TRUE AS p } RETURN z } AS b','p'),
        ('MATCH (x:N) MATCH (x:N) WHERE EXISTS { RETURN TRUE AS x }
          MATCH (m:N) WHERE EXISTS { RETURN TRUE AS x } RETURN TRUE AS b','x'),
        ('MATCH (x:N) MATCH (x:N) WHERE EXISTS { RETURN TRUE AS x }
          ORDER BY EXISTS { RETURN TRUE AS x } RETURN TRUE AS b','x'),
        ('MATCH (x:N) MATCH (x:N) WHERE EXISTS { RETURN TRUE AS x }
          RETURN EXISTS { RETURN TRUE AS x } AS b','x'),
        ('MATCH (x:N) RETURN EXISTS { MATCH (x:N) WHERE EXISTS { RETURN TRUE AS x }
          RETURN TRUE AS t } AND EXISTS { RETURN TRUE AS x } AS b','x')
    LOOP
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN q LIKE '%MATCH (m:N)%'
            THEN ARRAY[1,strpos(q,'MATCH (m:N)')] ELSE ARRAY[1] END),q;
        BEGIN
            PERFORM FROM gql.request(q) t(b boolean);
            RAISE EXCEPTION 'child hid a caller field in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM=format('GQL RETURN name "%s" conflicts with a fixed outer binding',name),q;
        END;
    END LOOP;
    PERFORM gql.request('CREATE GRAPH edge_override ANY');
    PERFORM gql.request('USE edge_override INSERT (:A)-[:E]->(:B)');
    PERFORM gql.request('SESSION SET GRAPH edge_override');
    q := 'MATCH ()-[e:E]->() MATCH ()-[e:E WHERE EXISTS { RETURN TRUE AS e }]->()
          RETURN e IS NOT NULL AS b';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT (SELECT count(*)=1 AND bool_and(b) FROM gql.request(q) t(b boolean));
    PERFORM gql.request('SESSION SET GRAPH ctx25');
    PERFORM gql.request('DROP GRAPH edge_override');
END $child_overrides$;

-- §§14.4 and 16.3. A later required pattern narrows a shared
-- reference. An unbound OPTIONAL row cannot match a material node.
DO $pattern_boundaries$
DECLARE
    stmt text;
    expected integer;
BEGIN
    FOR stmt,expected IN VALUES
        ('OPTIONAL MATCH (n:N) ORDER BY n MATCH (n:N)
          WHERE EXISTS { RETURN n AS t } RETURN n IS NOT NULL AS b',2),
        ('OPTIONAL MATCH (n:Missing) ORDER BY n MATCH (n:N)
          WHERE EXISTS { RETURN n AS t } RETURN n IS NOT NULL AS b',0),
        ('OPTIONAL MATCH (x:N),(f:N) RETURN EXISTS {
            OPTIONAL MATCH (x:N),(z:N),(a:N) ORDER BY z MATCH (x:N),(a:N)
            WHERE EXISTS { RETURN x AS t } RETURN z,a } AS b',4),
        ('OPTIONAL MATCH (n:N) ORDER BY n' || repeat(' MATCH (n:N)',129) ||
            ' RETURN n IS NOT NULL AS b',2)
    LOOP
        ASSERT pg_temp.check_heading_flags(stmt,
            CASE WHEN stmt LIKE '%RETURN EXISTS%' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),stmt;
        ASSERT (SELECT count(*)=expected AND coalesce(bool_and(b),true)
                FROM gql.request(stmt) t(b boolean)),stmt;
    END LOOP;
END $pattern_boundaries$;

-- A present row with a null binding still evaluates local conditions
-- before joining. An empty table contributes no comparisons at all.
DO $pattern_candidate_order$
DECLARE
    stmt text;
BEGIN
    FOR stmt IN VALUES
        ('OPTIONAL MATCH (n:Missing) ORDER BY n MATCH (n:N)
          WHERE n.v=TRUE RETURN TRUE AS b'),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS {
            MATCH (n:N) WHERE n.v=TRUE RETURN TRUE AS t } AS b'),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS {
            OPTIONAL MATCH (n:Missing) MATCH (n:N) WHERE n.v=TRUE RETURN TRUE AS t } AS b')
    LOOP
        ASSERT pg_temp.check_heading_flags(stmt,
            CASE WHEN stmt LIKE '%RETURN EXISTS%' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),stmt;
        BEGIN
            PERFORM FROM gql.request(stmt) t(b boolean);
            RAISE EXCEPTION 'suppressed a reached local comparison in %',stmt;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ASSERT NOT EXISTS (SELECT FROM gql.request(substr(stmt,length('OPTIONAL ')+1)) t(b boolean)),stmt;
    END LOOP;
    FOR stmt IN VALUES
        ('OPTIONAL MATCH (n:Missing) ORDER BY n MATCH ()-[n]->() RETURN TRUE AS b'),
        ('OPTIONAL MATCH (n:Missing) RETURN EXISTS { MATCH ()-[n]->() RETURN TRUE AS t } AS b')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) t(b boolean);
            RAISE EXCEPTION 'accepted a node as an edge in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $pattern_candidate_order$;

-- §§4.8.1–2. Check the boundaries before, between and after the
-- simple statements of a child with one inherited field.
-- §4.8.1. A catalog statement has an omitted result. An ordered
-- query with no matching rows still publishes its table heading.
CREATE FUNCTION pg_temp.check_statement_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_statement_sites' LANGUAGE C;
DO $statement_sites$
BEGIN
    ASSERT pg_temp.check_statement_sites();
    PERFORM gql.request('CREATE GRAPH site72 ANY DROP GRAPH site72');
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n:N) WHERE FALSE RETURN n.v AS x ORDER BY x') t(x gql.property_scalar));
    ASSERT (SELECT count(*)=2 FROM gql.request(
        'MATCH (n:N) RETURN n.v AS x ORDER BY x') t(x gql.property_scalar));
END $statement_sites$;

-- §§4.8.1 and 14.11. A shared EXISTS probe has its own logical heading
-- at each source occurrence, including arms removed from the outer CASE.
CREATE FUNCTION pg_temp.check_shared_exists_occurrence_sites(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_shared_exists_occurrence_sites' LANGUAGE C STRICT;
DO $shared_exists_occurrence_sites$
DECLARE
    form record;
    p record;
    q text;
    body text;
BEGIN
    FOR form IN SELECT * FROM (VALUES ('stable',false),('scheduled',true),('rollback',false),
                                     ('nulls',false),('scale',true),('computed',false),
                                     ('computed_text',false),('choices',false)) AS f(mode,expected) LOOP
        SELECT string_agg('WHEN EXISTS { RETURN ' ||
                   CASE WHEN form.mode='nulls' THEN 'NULL AS z, UNKNOWN AS a'
                        WHEN form.mode='computed' AND n%2=1 THEN '1+2 AS z, TRUE OR FALSE AS a'
                        WHEN form.mode='computed' THEN '1+2 AS a, TRUE OR FALSE AS z'
                        WHEN form.mode='computed_text' AND n%2=1 THEN $q$LEFT('fox',2) AS z, UPPER('ant') AS a$q$
                        WHEN form.mode='computed_text' THEN $q$LEFT('fox',2) AS a, UPPER('ant') AS z$q$
                        WHEN form.mode='choices' AND n%2=1 THEN 'CASE WHEN TRUE THEN 1 END AS z, COALESCE((NULL),FALSE) AS a'
                        WHEN form.mode='choices' THEN 'CASE WHEN TRUE THEN 1 END AS a, COALESCE((NULL),FALSE) AS z'
                        WHEN n%2=1 THEN '1 AS z, TRUE AS a'
                        WHEN form.mode='scale' THEN '2.0 AS a, FALSE AS z'
                        ELSE '2 AS a, FALSE AS z' END ||
                   ' }' ||
                   CASE WHEN form.mode IN ('stable','nulls','computed','computed_text','choices') THEN ''
                        WHEN form.mode='rollback' AND n=91 THEN
                            ' AND (CASE WHEN EXISTS { RETURN TRUE AS checkpoint } THEN TRUE ELSE FALSE END)'
                        ELSE ' AND FALSE' END ||
                   ' THEN FALSE ', '' ORDER BY n) || 'ELSE TRUE END AS v'
            INTO body FROM generate_series(1,180) n;
        FOR p IN SELECT * FROM (VALUES ('',1),('MATCH (host:N) ',2),('MATCH (host:Missing) ',0),
                        ('OPTIONAL MATCH (host:Missing) ',1)) AS i(prefix,rows) LOOP
            q := p.prefix || 'RETURN CASE ' || body;
            IF form.mode='scale' THEN
                ASSERT pg_temp.check_shared_headings(q,p.prefix,
                    pg_temp.arm_features(q,body,1,'GL04','2[.]0')),q;
            ELSE
                ASSERT pg_temp.check_shared_headings(q,p.prefix),q;
            END IF;
            ASSERT pg_temp.check_shared_exists_occurrence_sites(q,form.mode),form.mode || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=form.expected)=count(*)
                    FROM gql.request(q) t(v boolean)),form.mode || ' ' || p.prefix;
        END LOOP;
    END LOOP;
END $shared_exists_occurrence_sites$;

-- §4.15.4: a terminal sort receives both numeric fields from a unit RETURN.
CREATE FUNCTION pg_temp.check_unit_sort_numeric_record() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_unit_sort_numeric_record' LANGUAGE C;
DO $unit_sort_numeric_record$
DECLARE
    q constant text := 'RETURN 7 AS z,7e0 AS a ORDER BY z';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
    ASSERT pg_temp.check_unit_sort_numeric_record();
    ASSERT (SELECT count(*) = 1 AND bool_and(z = 7 AND a = 7::float8)
            FROM gql.request(q) AS t(z numeric,a float8)),q;
END $unit_sort_numeric_record$;
DROP FUNCTION pg_temp.check_unit_sort_numeric_record();

-- §§20.4 and 22.1. Each shared unit EXISTS keeps the declaration
-- of the scalar parameter supplied at its own RETURN site.
CREATE FUNCTION pg_temp.check_shared_bound_parameter_sites(text,text,text,gql.parameter[],boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_shared_bound_parameter_sites' LANGUAGE C STRICT;
DO $shared_bound_parameter_sites$
DECLARE
    trial record;
    args gql.parameter[];
    outer_prefix text;
    first_body constant text := 'RETURN $p285 AS a,$q285 AS z';
    body text;
    q text;
    rows_expected int;
BEGIN
    FOR trial IN SELECT * FROM (VALUES
        (gql.pack_property_scalar(7::integer),gql.pack_exact_scalar(7::numeric),
            'RETURN $p285 AS a,$q285 AS z',true),
        (gql.pack_property_scalar(7::integer),gql.pack_exact_scalar(7.0000),
            'RETURN $p285 AS z,$q285 AS a',true),
        (gql.pack_null_parameter('int4'),gql.pack_exact_scalar(7.0000),
            'RETURN $q285 AS a,$p285 AS z',true),
        (gql.pack_null_parameter('numeric',4),gql.pack_null_parameter('numeric'),
            'RETURN $p285 AS z,$q285 AS a',true),
        (gql.pack_property_scalar('-0'::float8),gql.pack_null_parameter('float8'),
            'RETURN $p285 AS z,$q285 AS a',true),
        (gql.pack_property_scalar(decode('610062','hex')),gql.pack_null_parameter('text'),
            'RETURN $q285 AS a,$p285 AS z',true),
        (gql.pack_property_scalar(TRUE),gql.pack_null_parameter('boolean'),
            'RETURN $p285 AS z,$q285 AS a',true),
        (NULL::gql.property_scalar,gql.pack_null_parameter('boolean'),
            'RETURN $p285 AS a,$q285 AS z',false)
    ) AS cases(p,q,second_body,typed) LOOP
        args := ARRAY[ROW('p285',trial.p)::gql.parameter,ROW('q285',trial.q)::gql.parameter];
        body := repeat('WHEN EXISTS { '||first_body||' } AND FALSE THEN FALSE '||
                       'WHEN EXISTS { '||trial.second_body||' } AND FALSE THEN FALSE ',89)||
                'WHEN EXISTS { '||first_body||' } AND FALSE THEN FALSE '||
                'WHEN EXISTS { '||trial.second_body||' } THEN FALSE ELSE TRUE END AS hit';
        FOREACH outer_prefix IN ARRAY ARRAY['','MATCH (host:N) ','MATCH (host:Missing) '] LOOP
            q := outer_prefix||'RETURN CASE '||body;
            rows_expected := CASE outer_prefix WHEN '' THEN 1 WHEN 'MATCH (host:N) ' THEN 2 ELSE 0 END;
            ASSERT pg_temp.check_shared_headings(q,outer_prefix),q;
            ASSERT pg_temp.check_shared_bound_parameter_sites(q,first_body,trial.second_body,args,trial.typed),
                trial.second_body;
            ASSERT (SELECT count(*)=rows_expected AND count(*) FILTER (WHERE hit IS FALSE)=rows_expected
                    FROM gql.request(q,args) t(hit boolean)),trial.second_body;
        END LOOP;
    END LOOP;
END $shared_bound_parameter_sites$;

-- §20.21 SR 2. Compare every signed occurrence in the shared run
-- against independent unsigned projections, including typed NULLs.
DO $signed_parameter_sites$
DECLARE
    trial record;
    args gql.parameter[];
    prefix text;
    q text;
    first_body constant text := 'RETURN $p285 AS a,$q285 AS z';
    second_body constant text := 'RETURN $q285 AS z,$p285 AS a';
    first_test constant text := 'WHEN EXISTS { RETURN +$p285 AS a,-$q285 AS z } ';
    second_test constant text := 'WHEN EXISTS { RETURN +$q285 AS z,-$p285 AS a } ';
BEGIN
    FOR trial IN SELECT * FROM (VALUES
        (gql.pack_property_scalar(7::integer),gql.pack_exact_scalar(7.0000)),
        (gql.pack_null_parameter('numeric',4),gql.pack_null_parameter('int4')),
        (gql.pack_property_scalar(2.5::float8),gql.pack_null_parameter('float8'))
    ) AS cases(p,q) LOOP
        args := ARRAY[ROW('p285',trial.p)::gql.parameter,ROW('q285',trial.q)::gql.parameter];
        FOREACH prefix IN ARRAY ARRAY['','MATCH (:N) ','MATCH (:Missing) '] LOOP
            q := prefix||'RETURN CASE '||
                repeat(first_test||'AND FALSE THEN FALSE '||second_test||'AND FALSE THEN FALSE ',89)||
                first_test||'AND FALSE THEN FALSE '||second_test||'THEN FALSE ELSE TRUE END AS hit';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25'));
            ASSERT pg_temp.check_shared_bound_parameter_sites(q,first_body,second_body,args,true);
            ASSERT (SELECT count(*)=CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:N) ' THEN 2 ELSE 0 END
                    AND count(*) FILTER (WHERE hit IS FALSE)=count(*) FROM gql.request(q,args) t(hit boolean));
        END LOOP;
    END LOOP;
END $signed_parameter_sites$;
DROP FUNCTION pg_temp.check_shared_bound_parameter_sites(text,text,text,gql.parameter[],boolean);

-- Compare the public declaration before PostgreSQL coercion. A sign
-- on COUNT or another set function belongs outside the call.
CREATE FUNCTION pg_temp.factor_heading(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_aggregate_site' LANGUAGE C STRICT;
DO $signed_numeric_results$
DECLARE
    src text;
    item record;
    sign_text text;
    q text;
BEGIN
    FOREACH src IN ARRAY ARRAY['','MATCH (:N) ','MATCH (:Missing) '] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('1','DECIMAL(131072,0)',false),
            ('1e0','FLOAT64',false),
            ('CHAR_LENGTH(''x'')','INT32',true),
            ('CHARACTER_LENGTH(NULL)','INT32',true),
            ('CASE WHEN TRUE THEN 1/2 ELSE 1 END','DECIMAL(132072,1000)',true),
            ('CASE 1 WHEN 1 THEN 1/2 ELSE 1 END','DECIMAL(132072,1000)',true),
            ('COALESCE(NULL,1/2)','DECIMAL(132072,1000)',true),
            ('NULLIF(1/2,1/2)','DECIMAL(132072,1000)',true),
            ('((1/2)*(1/2))','DECIMAL(133072,2000)',true),
            ('COUNT(*)','INT64',false),
            ('COUNT(1)','INT64',false),
            ('MIN(1)','DECIMAL(131072,0)',false),
            ('MAX(1)','DECIMAL(131072,0)',false),
            ('AVG(1)','DECIMAL(131091,19)',true),
            ('SUM(1)','DECIMAL(131072,0)',true),
            ('SUM(CHAR_LENGTH(''x''))','INT64',true),
            ('AVG(CHAR_LENGTH(''x''))','DECIMAL(131091,19)',true),
            ('MIN(CHAR_LENGTH(''x''))','INT32',true),
            ('MAX(CHAR_LENGTH(''x''))','INT32',true),
            ('COALESCE(1/2,1/3)','DECIMAL(132072,1000)',true),
            ('CASE WHEN TRUE THEN 1/2 ELSE NULL END','DECIMAL(132072,1000)',true),
            ('CASE WHEN TRUE THEN 1/2 ELSE 1e0 END','FLOAT64',true),
            ('COALESCE(1/2,1e0)','FLOAT64',true),
            ('AVG(1/2)','DECIMAL(132091,1019)',true),
            ('SUM(1/2)','DECIMAL(132072,1000)',true),
            ('MAX(1/2)','DECIMAL(132072,1000)',true),
            ('MIN(1/2)','DECIMAL(132072,1000)',true),
            ('AVG(1e0)','FLOAT64',true),
            ('SUM(1e0)','FLOAT64',true)
        ) cases(e,decl,nullable) LOOP
            FOREACH sign_text IN ARRAY ARRAY['','+','-'] LOOP
                q := src||'RETURN '||sign_text||item.e||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.factor_heading('USE ctx25 '||q,item.decl,item.nullable),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $signed_numeric_results$;

-- §§20.9 SR 8 c), 20.21 SR 2 and 20.22 SR 4. Each singleton
-- extremum keeps the argument declaration even if NEXT precedes
-- the aggregate and the result is consumed by a sign or ABS.
DO $projected_extrema$
DECLARE
    prefix text;
    item record;
    fn text;
    op text;
    stage int;
    sub text;
    q text;
    wanted int;
    value numeric;
    n int := 0;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:N) ','MATCH (:Missing) ',
                                  'OPTIONAL MATCH (:Missing) '] LOOP
        wanted := CASE prefix WHEN 'MATCH (:N) ' THEN 2 WHEN 'MATCH (:Missing) ' THEN 0 ELSE 1 END;
        FOR item IN SELECT * FROM (VALUES
            ('1','DECIMAL(131072,0)',false,1),
            ('1.2500','DECIMAL(131076,4)',false,1.25),
            ('1/2','DECIMAL(132072,1000)',true,0.5),
            ('COALESCE(1.2500,NULL)','DECIMAL(131076,4)',true,1.25),
            ('NULLIF(1,1)','DECIMAL(131072,0)',true,NULL),
            ('CASE WHEN TRUE THEN 1 ELSE 1.2500 END','DECIMAL(131076,4)',false,1)
        ) t(arg,decl,nullable,answer) LOOP
            FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
                FOREACH op IN ARRAY ARRAY['#','+#','-#','ABS(#)','-ABS(#)'] LOOP
                    value := CASE WHEN left(op,1)='-' THEN -item.answer ELSE item.answer END;
                    FOR stage IN 0..3 LOOP
                        sub := replace(op,'#',fn||'('||CASE WHEN stage=1 THEN 'a' ELSE item.arg END||')');
                        q := prefix||'RETURN '||CASE stage WHEN 0 THEN sub
                             WHEN 1 THEN item.arg||' AS a NEXT RETURN '||sub
                             WHEN 2 THEN sub||' AS a NEXT RETURN a'
                             ELSE fn||'('||item.arg||') AS x NEXT RETURN '||replace(op,'#','x') END||' AS v';
                        ASSERT pg_temp.factor_heading('USE ctx25 '||q,item.decl,item.nullable),q;
                        ASSERT (SELECT count(*)=wanted AND
                                   count(*) FILTER (WHERE v IS NOT DISTINCT FROM value)=wanted
                                FROM gql.request(q) t(v numeric)),q;
                        n := n+1;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=960,n;
END $projected_extrema$;
DROP FUNCTION pg_temp.factor_heading(text,text,boolean);

-- §4.16.5.1 D8–9. The declared name and nullability come from
-- the projected expression. Check them before choosing an SQL carrier.
CREATE FUNCTION pg_temp.numeric_site(text,text,boolean,integer,gql.parameter[]) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_numeric_site' LANGUAGE C STRICT;
DO $numeric_names$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('p',gql.pack_exact_scalar(7.1250))::gql.parameter,
        ROW('i',gql.pack_property_scalar(7::integer))::gql.parameter,
        ROW('z',gql.pack_null_parameter('integer'))::gql.parameter];
    prefix text;
    item record;
    op text;
    q text;
    kind text;
    nullable boolean;
    places int;
    n int := 0;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:N) ','MATCH (:Missing) ','OPTIONAL MATCH (:Missing) '] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('1','DECIMAL',false,0),('1/2','DECIMAL',true,1000),
            ('(1/2)*(1/2)','DECIMAL',true,2000),('1e0','FLOAT64',false,10),
            ('2e0+3','FLOAT64',true,10),('CHAR_LENGTH(''x'')','INT32',true,0),
            ('$p','DECIMAL',false,4),('CASE WHEN TRUE THEN $p ELSE NULL END','DECIMAL',true,4),
            ('CASE WHEN TRUE THEN 1 ELSE 1e0 END','FLOAT64',false,10),
            ('COALESCE(NULL,1)','DECIMAL',true,0),('NULLIF(1,1)','DECIMAL',true,0),
            ('NULLIF(1/2,1)','DECIMAL',true,1000),
            ('$i','INT32',false,0),('$z','INT32',true,0)
        ) t(arg,name,optional,scale) LOOP
            FOREACH op IN ARRAY ARRAY['#','+(#)','-(#)','-MIN(#)','MIN(#)','MAX(#)','COUNT(#)',
                                      'SUM(#)','AVG(#)','-AVG(#)','COALESCE(#,NULL)','(#)*(1/2)'] LOOP
                kind := item.name;
                places := item.scale;
                nullable := item.optional;
                IF op='COUNT(#)' THEN
                    kind := 'INT64';
                    places := 0;
                    nullable := false;
                ELSIF op IN ('AVG(#)','-AVG(#)','(#)*(1/2)') THEN
                    nullable := true;
                    IF kind<>'FLOAT64' THEN
                        kind := 'DECIMAL';
                        places := places + CASE WHEN op='(#)*(1/2)' THEN 1000 ELSE 19 END;
                    END IF;
                ELSIF op IN ('SUM(#)','COALESCE(#,NULL)') THEN
                    nullable := true;
                    IF kind='INT32' THEN
                        kind := CASE WHEN op='SUM(#)' THEN 'INT64' ELSE 'DECIMAL' END;
                    END IF;
                END IF;
                q := prefix||'RETURN '||replace(op,'#',item.arg)||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.numeric_site(q,kind,nullable,places,args),q;
                n := n+1;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=672,n;
END $numeric_names$;

BEGIN;
-- §§4.16.5.1 D8–9 and 20.21 SR 2. The input frame can cross NEXT
-- either before or after CAST. Inspect the target before evaluating it.
DO $projected_integer_casts$
DECLARE
    arg record;
    base text;
    op text;
    stage int;
    expr text;
    q text;
    want bigint;
    got bigint[];
    ns int := 0;
BEGIN
    PERFORM gql.request('INSERT (:ProjectedInt {i:-7,s:''-23'',z:0,b:TRUE,bad:''x'',wide:9007199254740993})');
    FOREACH base IN ARRAY ARRAY['INT','INT64'] LOOP
      FOR arg IN SELECT * FROM (VALUES ('i',-7,NULL),('s',-23,NULL),('z',0,NULL),('absent',NULL,NULL),
            ('b',NULL,'22G03'),('bad',NULL,'22018'),
            ('wide',9007199254740993,CASE WHEN base='INT' THEN '22003' END)
        ) AS t(key,v,err) LOOP
        FOREACH op IN ARRAY ARRAY['#','+(#)','-(#)','ABS(#)','MIN(#)','MAX(#)','-MIN(#)','+MAX(#)','ABS(MIN(#))','ABS(MAX(#))','MIN(-#)','MAX(ABS(#))'] LOOP
            expr := 'CAST(n.'||arg.key||' AS '||base||')';
            want := CASE WHEN op LIKE '%ABS%' THEN abs(arg.v) WHEN op LIKE '%-%' THEN -arg.v ELSE arg.v END;
            FOR stage IN 0..3 LOOP
              q := 'MATCH (n:ProjectedInt) RETURN '||CASE stage
                WHEN 0 THEN replace(op,'#',expr)
                WHEN 1 THEN expr||' AS a NEXT RETURN '||replace(op,'#','a')
                WHEN 2 THEN 'n.'||arg.key||' AS a NEXT RETURN '||replace(op,'#','CAST(a AS '||base||')')
                WHEN 3 THEN replace(op,'#',expr)||' AS a NEXT RETURN a'
              END||' AS v';
              ASSERT pg_temp.numeric_site(q,CASE base WHEN 'INT' THEN 'INT32' ELSE 'INT64' END,true,0,
                                          ARRAY[]::gql.parameter[]),q;
              BEGIN
                EXECUTE format('SELECT array_agg(v::bigint) FROM gql.request($1) t(v %s)',
                               CASE base WHEN 'INT' THEN 'integer' ELSE 'bigint' END)
                    INTO got USING q;
                ASSERT arg.err IS NULL AND got IS NOT DISTINCT FROM ARRAY[want],q;
              EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '22018' OR SQLSTATE '22003' THEN
                ASSERT SQLSTATE IS NOT DISTINCT FROM arg.err,q;
              END;
              ns := ns+1;
            END LOOP;
        END LOOP;
      END LOOP;
    END LOOP;
    ASSERT ns=672;
END $projected_integer_casts$;
ROLLBACK;
DROP FUNCTION pg_temp.numeric_site(text,text,boolean,integer,gql.parameter[]);

CREATE FUNCTION pg_temp.signed_factor(text,text,boolean,boolean,integer) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_signed_factor' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.signed_factor(text,text,boolean,boolean,integer,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_signed_factor' LANGUAGE C STRICT;

-- The unsigned column has a separate plan node. Check the type of
-- each retained sign and its child in the key and the first column.
DO $signed_factors$
DECLARE
    item record;
    shape record;
    src text;
    signed text;
    q text;
    n int;
BEGIN
    FOREACH src IN ARRAY ARRAY['MATCH (:N) ','MATCH (:Missing) '] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('CHAR_LENGTH(''x'')','INT32',true),
            ('CHARACTER_LENGTH(NULL)','INT32',true),
            ('CASE WHEN TRUE THEN 1/2 ELSE 1 END','DECIMAL(132072,1000)',true),
            ('CASE 1 WHEN 1 THEN 1/2 ELSE 1 END','DECIMAL(132072,1000)',true),
            ('COALESCE(NULL,1/2)','DECIMAL(132072,1000)',true),
            ('NULLIF(1/2,1/2)','DECIMAL(132072,1000)',true),
            ('(1/2)*(1/2)','DECIMAL(133072,2000)',true),
            ('CASE WHEN TRUE THEN 1/2 ELSE 1e0 END','FLOAT64',true),
            ('COALESCE(1/2,1e0)','FLOAT64',true),
            ('CASE WHEN FALSE THEN 1 ELSE 2 END','DECIMAL(131072,0)',false)
        ) cases(e,decl,nullable) LOOP
            FOR shape IN VALUES ('+(%s)',1),('-(%s)',1),('-(+(%s))',2) LOOP
                signed := format(shape.column1,item.e);
                q := src||format('ORDER BY %1$s RETURN %1$s AS v, %2$s AS u',signed,item.e);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.signed_factor(q,item.decl,item.nullable,false,shape.column2),q;
            END LOOP;
        END LOOP;
        FOREACH n IN ARRAY ARRAY[254,255,256] LOOP
            signed := '1e0'||repeat('+NULL',n);
            q := src||format('ORDER BY -(%1$s) RETURN -(%1$s) AS v, %1$s AS u',signed);
            ASSERT pg_temp.signed_factor(q,'FLOAT64',true,false,1,n>=255),q;
        END LOOP;
    END LOOP;
END $signed_factors$;

-- The named MATCH adds GA04. Its open numeric result must retain
-- both members, even on empty input. A rounded SQL value can hide
-- a widened declaration, so check scale and actual values separately.
DO $signed_open_choices$
DECLARE
    item record;
    shape record;
    src text;
    signed text;
    q text;
    decl text;
    wanted int;
    expected text[];
BEGIN
    FOREACH src IN ARRAY ARRAY['MATCH (n:N) ','MATCH (n:Missing) '] LOOP
        wanted := CASE src WHEN 'MATCH (n:N) ' THEN 2 ELSE 0 END;
        FOR item IN SELECT * FROM (VALUES
            ('n.v/2',1000,1000,0.5),
            ('CASE WHEN TRUE THEN n.v/2 ELSE NULL END',1000,1000,0.5),
            ('CASE 1 WHEN 1 THEN n.v/2 ELSE NULL END',1000,1000,0.5),
            ('CASE WHEN FALSE THEN n.v/2 ELSE n.v/4 END',1000,1000,0.25),
            ('COALESCE(n.v/2,NULL)',1000,1000,0.5),
            ('COALESCE(n.v/2,n.v/4)',1000,1000,0.5),
            ('NULLIF(n.v/2,NULL)',1000,1000,0.5),
            ('NULLIF(n.v/2,n.v/4)',1000,1000,0.5),
            ('NULLIF(n.v/2,(n.v/4)*(1/2))',1000,1000,0.5),
            ('CASE WHEN TRUE THEN NULLIF(n.v/2,n.v/4) ELSE NULL END',1000,1000,0.5),
            ('COALESCE(+(CASE WHEN TRUE THEN n.v/2 ELSE NULL END),NULL)',1000,1000,0.5),
            ('COALESCE('||repeat('NULL,',520)||'n.v/2)',1000,1000,0.5),
            ('(n.v/2)*(1/2)',2000,2000,0.25),
            ('COALESCE((n.v/2)*(1/2),NULL)',2000,2000,0.25),
            ('COALESCE(n.v/2,NULL)*(1/2)',2000,2000,0.25),
            -- Distinct dynamic children retain both exact alternatives.
            ('COALESCE(n.v/2,(n.v/4)*(1/2))',2000,1000,0.5),
            ('COALESCE(n.v/2,n.v+1)',16383,1000,0.5),
            ('n.v+1',16383,0,2)
        ) cases(e,s,actual,lo) LOOP
            decl := format('DECIMAL(%s,%s)',131072+item.s,item.s);
            IF item.s<>item.actual AND item.actual=1000 THEN
                decl := 'DECIMAL(132072,1000)|'||decl;
            END IF;
            FOR shape IN VALUES ('(%s)',0,1),('+(%s)',1,1),('-(%s)',1,-1),('-(+(%s))',2,-1) LOOP
                signed := format(shape.column1,item.e);
                q := src||format('ORDER BY %1$s RETURN %1$s AS v, %2$s AS u',signed,item.e);
                -- Each choice combines one dynamic numeric type or two
                -- distinct ones. NULLIF's comparator is not a result.
                expected := ARRAY['GA04@1']||ARRAY(
                    SELECT id||'@'||p FROM (
                        SELECT regexp_instr(q,'CASE |COALESCE[(]|NULLIF[(]',1,i) AS p
                          FROM generate_series(1,regexp_count(q,'CASE |COALESCE[(]|NULLIF[(]')) i
                    ) choices CROSS JOIN (VALUES ('GV65'),('GV67')) flags(id)
                    WHERE id='GV65' OR strpos(decl,'|')>0 ORDER BY p,id);
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'ctx25')
                             ORDER BY character_position,feature_id)=expected,q;
                FOREACH q IN ARRAY ARRAY[
                    q,src||format('RETURN %s AS x NEXT RETURN %s AS v, x AS u',item.e,format(shape.column1,'x'))
                ] LOOP
                    ASSERT pg_temp.signed_factor(q,decl,true,true,shape.column2),q;
                    ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE
                              a.exact=b.exact*shape.column3 AND a.approximate IS NULL AND b.approximate IS NULL
                              AND scale(a.exact)=item.actual AND scale(b.exact)=item.actual)=wanted
                              AND (wanted=0 OR (min(b.exact)=item.lo AND
                                   max(b.exact)=CASE WHEN item.actual=0 THEN 3 ELSE item.lo*2 END))
                            FROM gql.request(q) r(v gql.property_scalar,u gql.property_scalar),
                            LATERAL gql.unpack_numeric_scalar(r.v) a,LATERAL gql.unpack_numeric_scalar(r.u) b),q;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $signed_open_choices$;
DROP FUNCTION pg_temp.signed_factor(text,text,boolean,boolean,integer);
DROP FUNCTION pg_temp.signed_factor(text,text,boolean,boolean,integer,boolean);

-- §§4.8.1, 14.4 and 14.11. Each shared MATCH keeps its own local
-- variable and RETURN alias even if the child table has no rows.
CREATE FUNCTION pg_temp.check_shared_exists_projection_sites(text,text,boolean,
    integer DEFAULT 1,integer DEFAULT 180,boolean DEFAULT true) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_shared_exists_projection_sites' LANGUAGE C STRICT;
DO $shared_exists_match_sites$
DECLARE
    form record;
    p record;
    arm text;
    sibling text;
    body text;
    control text;
    q text;
BEGIN
    FOR form IN SELECT * FROM (VALUES
        ('MATCH (n:N) RETURN n AS a','MATCH (n:N) RETURN n AS b',false,false),
        ('MATCH (n:N) RETURN n AS a','MATCH (m:N) RETURN m AS b',false,false),
        ('MATCH (n:Missing) RETURN n AS a','MATCH (m:Missing) RETURN m AS b',false,true),
        ('OPTIONAL MATCH (n:Missing) RETURN n AS a','OPTIONAL MATCH (m:Missing) RETURN m AS b',true,false)
    ) AS f(first_body,second_body,nullable,expected) LOOP
        arm := format('WHEN EXISTS { %s } THEN FALSE ',form.first_body);
        sibling := format('WHEN EXISTS { %s } THEN TRUE ',form.second_body);
        body := 'RETURN CASE ' || repeat(arm || sibling,90) || 'ELSE TRUE END AS v';
        FOR p IN SELECT * FROM (VALUES ('',1),('MATCH (host:N) ',2),('MATCH (host:Missing) ',0),
                        ('OPTIONAL MATCH (host:Missing) ',1)) AS i(prefix,rows) LOOP
            q := p.prefix || body;
            control := p.prefix || 'RETURN CASE ' || arm || sibling || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix,
                pg_temp.arm_features(q,arm||sibling,90,'GA04','MATCH')),q;
            ASSERT pg_temp.check_shared_exists_projection_sites(q,control,form.nullable),form.second_body || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=form.expected)=count(*)
                    FROM gql.request(q) t(v boolean)),form.second_body || ' ' || p.prefix;
        END LOOP;
    END LOOP;
END $shared_exists_match_sites$;

-- §§4.8.1, 14.4 and 14.11. A directed hop keeps its lexical EDGE
-- declaration in a shared EXISTS, including on a null-complemented row.
BEGIN;
DO $shared_exists_edge_sites$
DECLARE
    form record;
    p record;
    arms text;
    body text;
    control text;
    q text;
BEGIN
    PERFORM gql.request('INSERT (:Q280Source)-[:Q280Link]->(:Q280Target)');
    FOR form IN SELECT * FROM (VALUES
        ('MATCH (n:Q280Source)-[e:Q280Link]->(m:Q280Target) RETURN e AS a',
         'MATCH (n:Q280Source)-[e:Q280Link]->(m:Q280Target) RETURN e AS b',false,false),
        ('MATCH (n:Q280Source)-[e:Q280Link]->(m:Q280Target) RETURN e AS a',
         'MATCH (x:Q280Source)-[f:Q280Link]->(y:Q280Target) RETURN f AS b',false,false),
        ('MATCH ()<-[e:Q280Link]-() RETURN e AS a',
         'MATCH ()<-[f:Q280Link]-() RETURN f AS b',false,false),
        ('MATCH ()-[e:Missing]->() RETURN e AS a',
         'MATCH ()-[f:Missing]->() RETURN f AS b',false,true),
        ('OPTIONAL MATCH (n:Q280Source)-[e:Missing]->() RETURN e AS a',
         'OPTIONAL MATCH (m:Q280Source)-[f:Missing]->() RETURN f AS b',true,false)
    ) AS f(first_body,second_body,nullable,expected) LOOP
        arms := format('WHEN EXISTS { %s } THEN FALSE WHEN EXISTS { %s } THEN TRUE ',
                       form.first_body,form.second_body);
        body := 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
        FOR p IN SELECT * FROM (VALUES ('',1),('MATCH (host:N) ',2),('MATCH (host:Missing) ',0),
                        ('OPTIONAL MATCH (host:Missing) ',1)) AS i(prefix,rows) LOOP
            q := p.prefix || body;
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix,
                pg_temp.arm_features(q,arms,90,'GA04','MATCH')),q;
            ASSERT pg_temp.check_shared_exists_projection_sites(q,control,form.nullable),form.second_body || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=form.expected)=count(*)
                    FROM gql.request(q) t(v boolean)),form.second_body || ' ' || p.prefix;
        END LOOP;
    END LOOP;
END $shared_exists_edge_sites$;
ROLLBACK;

-- §§4.8.1 and 14.11. An all-local MATCH preserves a fixed incoming
-- reference and its declared nullability in each shared EXISTS child.
BEGIN;
DO $shared_exists_inherited_sites$
DECLARE
    form record;
    p record;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:Q283Source)-[:Q283Link]->(:Q283Target)');
    FOR form IN SELECT * FROM (VALUES
        ('MATCH (n:N) RETURN host AS a','MATCH (m:N) RETURN host AS b',false),
        ('MATCH (n:Missing) RETURN host AS a','MATCH (m:Missing) RETURN host AS b',true),
        ('OPTIONAL MATCH (n:Missing) RETURN host AS a','OPTIONAL MATCH (m:Missing) RETURN host AS b',false),
        ('MATCH ()-[e:Q283Link]->() RETURN host AS a','MATCH ()-[f:Q283Link]->() RETURN host AS b',false)
    ) AS f(first_body,second_body,expected) LOOP
        arms := format('WHEN EXISTS { %s } THEN FALSE WHEN EXISTS { %s } THEN TRUE ',
                       form.first_body,form.second_body);
        FOR p IN SELECT * FROM (VALUES
            ('MATCH (host:N) ',2,false),
            ('MATCH (host:Missing) ',0,false),
            ('OPTIONAL MATCH (host:Missing) ',1,true),
            ('MATCH ()-[host:Q283Link]->() ',1,false),
            ('MATCH ()-[host:Missing]->() ',0,false),
            ('OPTIONAL MATCH ()-[host:Missing]->() ',1,true)
        ) AS i(prefix,rows,nullable) LOOP
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix,
                pg_temp.arm_features(q,arms,90,'GA04','MATCH')),q;
            ASSERT pg_temp.check_shared_exists_projection_sites(q,control,p.nullable),form.second_body || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=form.expected)=count(*)
                    FROM gql.request(q) t(v boolean)),form.second_body || ' ' || p.prefix;
        END LOOP;
    END LOOP;
END $shared_exists_inherited_sites$;
ROLLBACK;

-- §§4.8.1 and 14.4. A required MATCH refines an inherited NODE at
-- RETURN. OPTIONAL MATCH preserves its nullability.
DO $shared_exists_inherited_match_sites$
DECLARE
    form record;
    p record;
    arms text;
    q text;
    control text;
    first_exists text;
    second_exists text;
BEGIN
    FOR form IN SELECT * FROM (VALUES
        ('MATCH (n:N) RETURN n AS a','MATCH (n:N) RETURN n AS b',false,false),
        ('MATCH (n:N) RETURN n AS a','MATCH (n:N) RETURN n AS a',false,false),
        ('OPTIONAL MATCH (n:N) RETURN n AS a','OPTIONAL MATCH (n:N) RETURN n AS b',true,false),
        ('OPTIONAL MATCH (n:N) RETURN n AS a','OPTIONAL MATCH (n:N) RETURN n AS a',true,false),
        ('MATCH (n:N) RETURN n AS a','MATCH (m:N) RETURN m AS b',false,true)
    ) AS f(first_body,second_body,optional,fresh) LOOP
        first_exists := format('EXISTS { %s }',form.first_body);
        second_exists := format('EXISTS { %s }',form.second_body);
        arms := format('WHEN %s THEN FALSE WHEN %s THEN TRUE ',first_exists,second_exists);
        FOR p IN SELECT * FROM (VALUES
            ('MATCH (n:N) ',2,false,false),
            ('OPTIONAL MATCH (n:N) ',2,true,false),
            ('OPTIONAL MATCH (n:Missing) ',1,true,true),
            ('MATCH (n:Missing) ',0,false,false)
        ) AS i(prefix,rows,nullable,padded) LOOP
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE FALSE END AS v';
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE FALSE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix,CASE WHEN form.fresh THEN
                pg_temp.arm_features(q,arms,90,'GA04','MATCH [(]m:') ELSE '[]'::jsonb END),q;
            ASSERT pg_temp.check_shared_exists_projection_sites(q,control,p.nullable AND form.optional),
                   form.second_body || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=(p.padded AND form.fresh))=count(*)
                    FROM gql.request(q) t(v boolean)),form.second_body || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=(form.optional OR NOT p.padded))=count(*)
                    FROM gql.request(p.prefix || 'RETURN ' || first_exists || ' AS v') t(v boolean)),
                   form.first_body || ' ' || p.prefix;
        END LOOP;
    END LOOP;
END $shared_exists_inherited_match_sites$;

-- §§4.8.1 and 14.11. Without MATCH the child projects its fixed
-- input declaration with its own RETURN alias.
BEGIN;
DO $shared_exists_unit_reference_sites$
DECLARE
    p record;
    arms constant text := 'WHEN EXISTS { RETURN host AS a } THEN FALSE ' ||
                          'WHEN EXISTS { RETURN host AS b } THEN TRUE ';
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:Q289Source)-[:Q289Link]->(:Q289Target)');
    FOR p IN SELECT * FROM (VALUES
        ('MATCH (host:N) ',2,false),
        ('MATCH (host:Missing) ',0,false),
        ('OPTIONAL MATCH (host:Missing) ',1,true),
        ('MATCH ()-[host:Q289Link]->() ',1,false),
        ('MATCH ()-[host:Missing]->() ',0,false),
        ('OPTIONAL MATCH ()-[host:Missing]->() ',1,true)
    ) AS prefixes(prefix,rows,nullable) LOOP
        q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
        control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
        ASSERT pg_temp.check_shared_headings(q,p.prefix),q;
        ASSERT pg_temp.check_shared_exists_projection_sites(q,control,p.nullable,0),p.prefix;
        ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v IS FALSE)=count(*)
                FROM gql.request(q) t(v boolean)),p.prefix;
    END LOOP;
END $shared_exists_unit_reference_sites$;
ROLLBACK;

-- §14.11 SR 11. A shared unit keeps its own aliases and declared
-- types for fixed references, properties and literals.
CREATE FUNCTION pg_temp.check_shared_exists_return_sites(text,text,integer,boolean,boolean DEFAULT true,
    gql.parameter[] DEFAULT ARRAY[]::gql.parameter[],integer DEFAULT -1) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_shared_exists_return_sites' LANGUAGE C STRICT;
-- §§14.11 GR3-4 and 16.17 SR5. The second lexical RETURN is
-- unselected, but its columns and keys still need declarations.
BEGIN;
DO $shared_unit_pairs$
DECLARE
    src record;
    form record;
    quantifier text;
    keys text;
    first_item text;
    second_item text;
    arms text;
    control text;
    q text;
BEGIN
    FOR src IN SELECT * FROM (VALUES
        ('',1),('OPTIONAL MATCH (p:PairMissing) ',1),('MATCH (:PairMissing) ',0)
    ) AS sources(prefix,nrows) LOOP
    FOR form IN SELECT * FROM (VALUES
        ('1 AS z,2 AS a','1 AS y,2 AS b'),
        ('MIN(1) AS z,MIN(1) AS a','MIN(1) AS y,MIN(1) AS b'),
        ('MAX(1/1) AS z,MIN(1) AS a','MAX(2/2) AS y,MIN(2) AS b'),
        ('MIN(1) AS z,MAX(NULLIF(1,1)) AS a','MIN(2) AS y,MAX(NULLIF(2,2)) AS b'),
        ('MIN(1) AS z,1 AS a','MIN(1) AS y,1 AS b'),
        ('COUNT(*) AS z,COUNT(*) AS a','COUNT(*) AS y,COUNT(*) AS b'),
        ('COUNT(NULL) AS z,COUNT(NULL) AS a','COUNT(NULL) AS y,COUNT(NULL) AS b'),
        ('SUM(1) AS z,AVG(1) AS a','SUM(1) AS y,AVG(1) AS b')
    ) AS expressions(left_items,right_items) LOOP
    FOREACH quantifier IN ARRAY ARRAY['','DISTINCT '] LOOP
    FOREACH keys IN ARRAY ARRAY['',' ORDER BY z DESC,z ASC,a',' ORDER BY a,z DESC,z ASC'] LOOP
        first_item := quantifier||form.left_items||keys;
        second_item := quantifier||form.right_items||translate(keys,'za','yb');
        arms := 'WHEN EXISTS { RETURN '||first_item||' } THEN FALSE '||
                'WHEN EXISTS { RETURN '||second_item||' } THEN TRUE ';
        q := src.prefix||'RETURN CASE '||repeat(arms,90)||'ELSE TRUE END AS v';
        control := src.prefix||'RETURN CASE '||arms||'ELSE TRUE END AS v';
        ASSERT pg_temp.check_shared_headings(q,
            CASE WHEN src.prefix LIKE 'OPTIONAL%' THEN src.prefix ELSE '' END),control;
        ASSERT pg_temp.check_shared_exists_return_sites(q,control,180,true,false),control;
        ASSERT (SELECT count(*)=src.nrows AND count(*) FILTER (WHERE v IS FALSE)=count(*)
                FROM gql.request(q) t(v boolean)),control;
    END LOOP;
    END LOOP;
    END LOOP;
    END LOOP;
END $shared_unit_pairs$;
ROLLBACK;

BEGIN;
DO $shared_exists_mixed_projection$
DECLARE
    p record;
    form record;
    arms text;
    q text;
    control text;
    detail text;
BEGIN
    PERFORM gql.request('INSERT (:Q299Source{word:''ant'',code:17})-[:Q299Link{word:''bee'',code:42}]->(:Q299Target)');
    FOR p IN SELECT * FROM (VALUES
        ('MATCH (host:Q299Source) ',1),
        ('OPTIONAL MATCH (host:Q299Source) ',1),
        ('OPTIONAL MATCH (host:Missing) ',1),
        ('MATCH (host:Missing) ',0),
        ('MATCH ()-[host:Q299Link]->() ',1),
        ('OPTIONAL MATCH ()-[host:Q299Link]->() ',1),
        ('OPTIONAL MATCH ()-[host:Missing]->() ',1),
        ('MATCH ()-[host:Missing]->() ',0)
    ) AS prefixes(prefix,rows) LOOP
        FOR form IN SELECT * FROM (VALUES
            ('host AS z,1 AS a','host AS y,2 AS b',true),
            ('FALSE AS z,host AS a','TRUE AS y,host AS b',true),
            ('host AS z,''ant'' AS a','host AS y,''bee'' AS b',true),
            ('UNKNOWN AS z,host AS a','UNKNOWN AS y,host AS b',true),
            ('host AS z,host.word AS a','host AS y,host.word AS b',true),
            ('host AS z,host.word AS a','host AS y,host.missing AS b',true),
            ('host.word AS z,host AS a','host.missing AS y,host AS b',true),
            ('host AS z,host.word AS a,host.code AS k,17 AS i',
             'host AS y,host.code AS b,host.word AS j,42 AS m',true),
            ('host AS z,host.word IS NULL AS a','host AS y,host.missing IS NULL AS b',false)
        ) AS projections(first_items,second_items,lexical) LOOP
            arms := format('WHEN EXISTS { RETURN %s } THEN FALSE WHEN EXISTS { RETURN %s } THEN TRUE ',
                           form.first_items,form.second_items);
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix),control;
            ASSERT pg_temp.check_shared_exists_return_sites(q,control,180,true,form.lexical),control;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v IS FALSE)=count(*)
                    FROM gql.request(q) t(v boolean)),control;
        END LOOP;
    END LOOP;
    arms := 'WHEN EXISTS { USE CURRENT_GRAPH RETURN host AS z,host.word AS a } THEN FALSE ' ||
            'WHEN EXISTS { USE CURRENT_GRAPH RETURN host AS y,host.word AS b } THEN TRUE ';
    q := 'MATCH (host:Q299Source) RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
    control := 'MATCH (host:Q299Source) RETURN CASE ' || arms || 'ELSE TRUE END AS v';
    ASSERT pg_temp.check_shared_headings(q,split_part(q,'RETURN CASE',1),
        pg_temp.arm_features(q,arms,90,'GQ01','USE CURRENT_GRAPH')),control;
    ASSERT pg_temp.check_shared_exists_return_sites(q,control,1,false),control;
    ASSERT (SELECT count(*)=1 AND bool_and(v IS FALSE) FROM gql.request(q) t(v boolean)),control;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (host:Q299Source) RETURN EXISTS { RETURN host.word AS host,host AS a } AS v',
        'MATCH (host:Q299Source) RETURN EXISTS { RETURN host AS a,host.word AS host } AS v'
    ] LOOP
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1])
           AND pg_temp.check_heading_flags(q, ARRAY[1], 'ctx25'),q;
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'duplicate fixed/iterated name accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding'
                   AND detail='Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
END $shared_exists_mixed_projection$;
ROLLBACK;

-- §§14.11 SR 11 and 20.7. The skipped result also contributes its
-- declaration when a shared EXISTS only needs to know that a row exists.
DO $shared_exists_conditional_headings$
DECLARE
    form record;
    route record;
    arms text;
    rewrite_arms text;
    q text;
    control text;
BEGIN
    FOR form IN SELECT * FROM (VALUES
        ('CASE 1 WHEN 1 THEN 1 ELSE 1/3 END',
         'CASE WHEN 1=1 THEN 1 ELSE 1/3 END'),
        ('CASE WHEN 1=1 THEN 1 ELSE 1/3 END',
         'CASE WHEN TRUE THEN 1 ELSE 1/3 END'),
        ($q$CASE 'ant' WHEN 'bee','ant' THEN 1 ELSE 1/3 END$q$,
         $q$CASE WHEN 'ant'='bee' OR 'ant'='ant' THEN 1 ELSE 1/3 END$q$),
        ('CASE NULL WHEN IS NULL THEN 1 ELSE 1/3 END',
         'CASE WHEN NULL IS NULL THEN 1 ELSE 1/3 END'),
        ('NULLIF(1/3,2)',
         'CASE WHEN 1/3=2 THEN NULL ELSE 1/3 END'),
        ($q$NULLIF('ant','ant')$q$,
         $q$CASE WHEN 'ant'='ant' THEN NULL ELSE 'ant' END$q$)
    ) f(expression,rewritten) LOOP
        arms := format('WHEN EXISTS { RETURN %1$s AS a } THEN FALSE ' ||
                       'WHEN EXISTS { RETURN %1$s AS z } THEN TRUE ',form.expression);
        rewrite_arms := format('WHEN EXISTS { RETURN %1$s AS a } THEN FALSE ' ||
                               'WHEN EXISTS { RETURN %1$s AS z } THEN TRUE ',form.rewritten);
        FOR route IN SELECT * FROM (VALUES
            ('',1),('MATCH (host:N) ',2),
            ('OPTIONAL MATCH (host:Missing) ',1),('MATCH (host:Missing) ',0)
        ) r(prefix,rows) LOOP
            q := route.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            control := route.prefix || 'RETURN CASE ' || rewrite_arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,route.prefix),q;
            ASSERT pg_temp.check_shared_headings(control,route.prefix),control;
            ASSERT pg_temp.check_shared_exists_return_sites(q,control,180,true,false),form.expression;
            ASSERT (SELECT count(*)=route.rows AND count(*) FILTER (WHERE v IS FALSE)=route.rows
                    FROM gql.request(q) t(v boolean)),form.expression;
        END LOOP;
    END LOOP;
END $shared_exists_conditional_headings$;

-- §§14.11 SR 11 and 20.24. An unfused pair with literal or nullable
-- lengths supplies independent STRING declarations. EXISTS observes
-- the unit row even when its slice is NULL. Keep GF01 cases separate
-- from the CHAR_LENGTH and NULLIF controls in the feature checks.
DO $shared_exists_slice_headings$
DECLARE
    op text;
    sample record;
    route record;
    arms text;
    q text;
    control text;
    pair constant text := 'WHEN EXISTS { RETURN %1$s(''ab'',%2$s) AS a } THEN FALSE ' ||
                          'WHEN EXISTS { RETURN %1$s(''ab'',%2$s) AS z } THEN TRUE ';
BEGIN
    FOREACH op IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
        FOR sample IN SELECT * FROM (VALUES
            ('CHAR_LENGTH(''x'')','1'),
            ('CHAR_LENGTH(NULLIF(''x'',''x''))','NULLIF(1,1)'),
            ('CHAR_LENGTH(COALESCE(NULL,''x''))','1'),
            ('CHAR_LENGTH(CASE WHEN FALSE THEN COALESCE(NULL,''x'') END)','NULLIF(1,1)'),
            ('ABS(-1)','1'),
            ('ABS(CHAR_LENGTH(''x''))','1'),
            ('ABS(CHAR_LENGTH(NULLIF(''x'',''x'')))','NULLIF(1,1)'),
            ('CEIL(1)','1'),
            ('CEIL(NULLIF(1,1))','NULLIF(1,1)'),
            ('FLOOR(1)','1'),
            ('FLOOR(NULLIF(1,1))','NULLIF(1,1)'),
            ('MOD(1,2)','1'),
            ('MOD(NULLIF(1,1),2)','NULLIF(1,1)'),
            ('MOD(1,NULLIF(2,2))','NULLIF(1,1)'),
            ('MOD(1,NULLIF(2,0))','NULLIF(1,0)')
        ) f(len,reference_len) LOOP
            arms := format(pair,op,sample.len);
            FOR route IN SELECT * FROM (VALUES
                ('',1),('MATCH (host:N) ',2),
                ('OPTIONAL MATCH (host:Missing) ',1),('MATCH (host:Missing) ',0)
            ) r(prefix,nrows) LOOP
                q := route.prefix||'RETURN CASE '||repeat(arms,90)||'ELSE TRUE END AS v';
                control := route.prefix||'RETURN CASE '||format(pair,op,sample.reference_len)||'ELSE TRUE END AS v';
                ASSERT pg_temp.check_shared_headings(q,route.prefix,
                    pg_temp.arm_features(q,arms,90,'GF01','(ABS|CEIL|FLOOR|MOD)[(]')),sample.len;
                ASSERT pg_temp.check_shared_headings(control,route.prefix),control;
                ASSERT pg_temp.check_shared_exists_return_sites(q,control,180,true,false),sample.len;
                ASSERT (SELECT count(*)=route.nrows AND count(*) FILTER (WHERE v IS FALSE)=route.nrows
                        FROM gql.request(q) t(v boolean)),sample.len;
            END LOOP;
        END LOOP;
    END LOOP;
END $shared_exists_slice_headings$;

-- A closed numeric length need not have scale zero. The ordinary
-- two-arm plan and every shared occurrence should agree on STRING
-- even when the value or the evaluation path changes.
DO $shared_slice_choices$
DECLARE
    op text;
    len text;
    prefix text;
    arms text;
    q text;
    ctl text;
    args gql.parameter[];
    choose boolean;
    failure text;
BEGIN
    FOREACH op IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
        FOREACH len IN ARRAY ARRAY[
            'CHAR_LENGTH(NULL)','CHAR_LENGTH((NULL))','CHAR_LENGTH($s)',
            'CHAR_LENGTH(CASE WHEN $b THEN ''x'' ELSE NULL END)',
            '0.5','1.5e0','1/3','NULLIF(1.00,1.00)',
            'CASE WHEN $b THEN CHAR_LENGTH(''x'') ELSE NULL END',
            'CASE WHEN $b THEN 1 ELSE 1/0 END','CASE WHEN $b THEN 1 ELSE -1 END'
        ] LOOP
            arms := format('WHEN EXISTS { RETURN %1$s AS a } THEN FALSE '||
                           'WHEN EXISTS { RETURN %1$s AS z } THEN TRUE ',op||'(''ab'','||len||')');
            FOREACH prefix IN ARRAY ARRAY['','MATCH (host:Missing) '] LOOP
                q := prefix||'RETURN CASE '||repeat(arms,90)||'ELSE TRUE END AS v';
                ctl := prefix||'RETURN CASE '||arms||'ELSE TRUE END AS v';
                ASSERT pg_temp.check_shared_headings(q,prefix,
                    pg_temp.arm_features(q,arms,90,'GL04','0[.]5|1[.]00')),ctl;
                ASSERT pg_temp.check_shared_headings(ctl,prefix,
                    pg_temp.arm_features(ctl,arms,1,'GL04','0[.]5|1[.]00')),ctl;
                FOREACH choose IN ARRAY ARRAY[true,false] LOOP
                    args := ARRAY[ROW('b',gql.pack_property_scalar(choose))::gql.parameter,
                        ROW('s',CASE WHEN choose THEN gql.pack_property_scalar(convert_to('x','UTF8'))
                                     ELSE gql.pack_null_parameter('text') END)::gql.parameter];
                    ASSERT pg_temp.check_shared_exists_return_sites(q,ctl,180,true,false,args),ctl;
                    failure := CASE WHEN prefix='' AND NOT choose THEN
                        CASE WHEN len LIKE '%1/0 END' THEN '22012' WHEN len LIKE '%-1 END' THEN '22011' END END;
                    BEGIN
                        ASSERT ARRAY(SELECT v FROM gql.request(q,args) t(v boolean))=
                            CASE WHEN prefix='' THEN ARRAY[false] ELSE ARRAY[]::boolean[] END,ctl;
                        ASSERT failure IS NULL,ctl;
                    EXCEPTION WHEN SQLSTATE '22011' OR SQLSTATE '22012' THEN
                        ASSERT SQLSTATE=failure,ctl;
                    END;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $shared_slice_choices$;

-- §14.11 SR 11. Each closed scalar item is typed at its own
-- occurrence when an adjacent item is supplied by the working record.
BEGIN;
DO $shared_exists_mixed_scalar_headings$
DECLARE
    route record;
    form record;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request($gql$INSERT
        (:Q312Host {word:'ant',code:7})-[:Q312Edge {word:'bee',code:11}]->(:Q312Target)$gql$);
    FOR route IN SELECT * FROM (VALUES
        ('MATCH (host:Q312Host) ',1),
        ('OPTIONAL MATCH (host:Missing) ',1),
        ('MATCH (host:Missing) ',0),
        ('MATCH ()-[host:Q312Edge]->() ',1),
        ('OPTIONAL MATCH ()-[host:Missing]->() ',1),
        ('MATCH ()-[host:Missing]->() ',0)
    ) routes(prefix,rows) LOOP
        FOR form IN SELECT * FROM (VALUES
            ('host AS z,CASE 1 WHEN 1 THEN 1 ELSE 1/3 END AS a',
             'host AS y,CASE 2 WHEN 2 THEN 2 ELSE 2/3 END AS b'),
            ('CASE WHEN 1=1 THEN 1 ELSE 1/3 END AS z,host AS a',
             'CASE WHEN 2=2 THEN 2 ELSE 2/3 END AS y,host AS b'),
            ('host.word AS z,NULLIF(1/3,2) AS a',
             'host.code AS y,NULLIF(2/3,1) AS b'),
            ($q$host AS z,CASE NULL WHEN IS NULL THEN 1 WHEN 'ant' THEN 1/3 ELSE 2 END AS b,host.word AS a$q$,
             $q$host AS y,CASE NULL WHEN IS NULL THEN 2 WHEN 'bee' THEN 2/3 ELSE 1 END AS a,host.code AS c$q$)
        ) forms(items,paired_items) LOOP
            arms := format('WHEN EXISTS { RETURN %s } THEN FALSE WHEN EXISTS { RETURN %s } THEN TRUE ',
                           form.items,form.paired_items);
            q := route.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            control := route.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,route.prefix),control;
            ASSERT pg_temp.check_shared_exists_return_sites(q,control,180,true,false),control;
            ASSERT (SELECT count(*)=route.rows AND count(*) FILTER (WHERE v IS FALSE)=route.rows
                    FROM gql.request(q) t(v boolean)),control;
        END LOOP;
    END LOOP;
END $shared_exists_mixed_scalar_headings$;
ROLLBACK;

-- §§4.8.1 and 20.4. A bound scalar keeps its PVT inside a shared
-- conditional expression, including a typed NULL with its own scale.
BEGIN;
DO $shared_exists_bound_conditional_headings$
DECLARE
    kind record;
    route record;
    form record;
    arguments gql.parameter[];
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request($gql$INSERT (:Q313Host {word:'ant',code:7})$gql$);
    FOR kind IN SELECT * FROM (VALUES
        (gql.pack_exact_scalar(7.00),gql.pack_exact_scalar(7.0000),180),
        (gql.pack_null_parameter('numeric',2),gql.pack_null_parameter('numeric',4),180),
        (NULL::gql.property_scalar,gql.pack_exact_scalar(7.0000),91)
    ) pairs(p,q,sites) LOOP
        arguments := ARRAY[ROW('p',kind.p)::gql.parameter,ROW('q',kind.q)::gql.parameter];
        FOR form IN SELECT * FROM (VALUES
            ('host AS z,$p AS a','host AS y,$q AS b'),
            ('host AS z,NULLIF($p,99) AS a','host AS y,NULLIF($q,99) AS b'),
            ('NULLIF($p,99) AS a','NULLIF($q,99) AS b'),
            ('CASE WHEN TRUE THEN $p ELSE 9 END AS z,host.word AS a',
             'CASE WHEN TRUE THEN $q ELSE 9 END AS y,host.code AS b'),
            ('CASE $p WHEN 7 THEN $p ELSE 9 END AS z,host.word AS a',
             'CASE $q WHEN 7 THEN $q ELSE 9 END AS y,host.code AS b')
        ) forms(items,paired_items) LOOP
            arms := format('WHEN EXISTS { RETURN %s } THEN FALSE WHEN EXISTS { RETURN %s } THEN TRUE ',
                           form.items,form.paired_items);
            FOR route IN SELECT * FROM (VALUES
                ('MATCH (host:Q313Host) ',1),
                ('OPTIONAL MATCH (host:Missing) ',1),
                ('MATCH (host:Missing) ',0)
            ) routes(prefix,rows) LOOP
                q := route.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
                control := route.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
                ASSERT pg_temp.check_shared_headings(q,route.prefix),control;
                ASSERT pg_temp.check_shared_exists_return_sites(q,control,kind.sites,true,false,arguments,90),control;
                ASSERT (SELECT count(*)=route.rows AND count(*) FILTER (WHERE v IS FALSE)=route.rows
                        FROM gql.request(q,arguments) t(v boolean)),control;
            END LOOP;
        END LOOP;
    END LOOP;
END $shared_exists_bound_conditional_headings$;
ROLLBACK;

-- §§14.11, 16.17 and 20.9. The ID used to count a singleton
-- does not change the declared type of the written operand.
BEGIN;
CREATE FUNCTION pg_temp.countref(text,boolean,boolean,boolean,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_counted_reference' LANGUAGE C STRICT;
DO $shared_fixed_aggregates$
DECLARE
    node boolean;
    opt boolean;
    explicit_id boolean;
    nested boolean;
    src record;
    form record;
    quantifier text;
    keys text;
    items text;
    arms text;
    control text;
    q text;
    sites text;
    positions integer[];
BEGIN
    FOR node,opt,explicit_id,nested IN
        SELECT * FROM unnest(ARRAY[true,false]) n CROSS JOIN unnest(ARRAY[false,true]) o
        CROSS JOIN unnest(ARRAY[false,true]) i CROSS JOIN unnest(ARRAY[false,true]) a
    LOOP
        q := CASE WHEN opt THEN 'OPTIONAL ' ELSE '' END||'MATCH '||
             CASE WHEN node THEN '(host:FixedMissing)' ELSE '()-[host:FixedMissing]->()' END||
             CASE WHEN nested THEN ' RETURN EXISTS { ' ELSE ' ' END||
             'RETURN COUNT('||CASE WHEN explicit_id THEN 'GRAPH_ID(host)' ELSE 'host' END||') AS z'||
             CASE WHEN nested THEN ' } AS hit' ELSE '' END;
        ASSERT pg_temp.countref(q,nested,node,opt,explicit_id),q;
    END LOOP;
    PERFORM gql.request('INSERT (:FixedH {word:1})-[:FixedR {word:2}]->(:FixedD {word:3}),
                                (:FixedH {word:4})-[:FixedR {word:5}]->(:FixedD {word:6})');
    FOR src IN SELECT * FROM (VALUES
        ('MATCH (host:FixedH)-[e:FixedR]->(dst:FixedD) ',2,1),
        ('OPTIONAL MATCH (host:FixedH)-[e:FixedR]->(dst:FixedD) ',2,1),
        ('OPTIONAL MATCH (host:FixedH)-[e:FixedMissing]->(dst:FixedD) ',1,0),
        ('MATCH (host:FixedH)-[e:FixedMissing]->(dst:FixedD) ',0,0)
    ) AS sources(prefix,nrows,bound) LOOP
        q := src.prefix||'RETURN COUNT(host) AS z,COUNT(e) AS a,COUNT(*) AS c';
        ASSERT (SELECT count(*)=src.nrows AND count(*) FILTER
                       (WHERE z=src.bound AND a=src.bound AND c=1)=src.nrows
                FROM gql.request(q) t(z bigint,a bigint,c bigint)),q;
        FOR form IN SELECT * FROM (VALUES
            ('COUNT(host)','COUNT(e)',false),
            ('MIN(host)','MAX(e)',false),
            ('MIN((e))','MAX((host))',false),
            ('e','MIN(host)',false),
            ('COUNT(host.word)','MIN(e.word)',true),
            ('MIN((host).word)','MAX((e.word))',true),
            ('COUNT(host)','e.word',false),
            ('COUNT(host)','COUNT(host.word)',false),
            ('MIN(COALESCE(host,dst))','MAX(COALESCE(e,e))',false),
            ('MIN(CASE WHEN host IS NULL THEN dst ELSE host END)','COUNT(e)',false),
            ('MIN(CASE host WHEN IS NULL THEN 1 ELSE 2 END)','COUNT(e)',false),
            ('MIN(NULLIF(host,dst))','MAX(e)',false),
            ('MAX(CASE WHEN host=dst THEN 1 ELSE 0 END)','COUNT(e)',false)
        ) AS expressions(z,a,open_extremum) LOOP
        FOREACH quantifier IN ARRAY ARRAY['','DISTINCT '] LOOP
        FOREACH keys IN ARRAY ARRAY['',' ORDER BY z DESC,z ASC,a',' ORDER BY a,z DESC,z ASC'] LOOP
            items := quantifier||form.z||' AS z,'||form.a||' AS a'||keys;
            arms := 'WHEN EXISTS { RETURN '||items||' } THEN FALSE '||
                    'WHEN EXISTS { RETURN '||replace(quantifier||form.z||' AS y,'||form.a||
                    ' AS b','.word','.missing')||translate(keys,'za','yb')||' } THEN TRUE ';
            q := src.prefix||'RETURN CASE '||repeat(arms,90)||'ELSE TRUE END AS v';
            control := src.prefix||'RETURN CASE '||arms||'ELSE TRUE END AS v';
            positions := ARRAY[strpos(src.prefix,'MATCH')];
            ASSERT pg_temp.check_heading_flags(q,positions),control;
            -- A key over an open result is flagged at each written alias.
            -- The argument of MIN/MAX is flagged at its own first token.
            sites := CASE
                WHEN form.open_extremum AND form.z LIKE 'MIN%' THEN
                    '(?<=MIN[(])[(]host[)][.]|(?<=MAX[(])[(]e[.]|(?<=BY |,)[zayb](?=,| )'
                WHEN form.open_extremum THEN '(?<=MIN[(])e[.]|(?<=BY |,)[ab](?=,| )'
                WHEN form.a='e.word' THEN '(?<=BY |,)[ab](?=,| )'
            END;
            ASSERT pg_temp.check_heading_flags(q,positions,'ctx25',
                CASE WHEN sites IS NULL THEN '[]'::jsonb
                     ELSE pg_temp.arm_features(q,arms,90,'GA04',sites) END),control;
            ASSERT pg_temp.check_shared_exists_return_sites(q,control,180,true,false),control;
            ASSERT (SELECT count(*)=src.nrows AND count(*) FILTER (WHERE v IS FALSE)=count(*)
                    FROM gql.request(q) t(v boolean)),control;
        END LOOP;
        END LOOP;
        END LOOP;
    END LOOP;
END $shared_fixed_aggregates$;
ROLLBACK;

-- §14.11 SR11. A shared unit RETURN needs its own heading even
-- when duplicate removal is a no-op and no terminal key reads it.
BEGIN;
DO $shared_distinct_headings$
DECLARE
    src record;
    quantifier text;
    form text;
    items text;
    other text;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:UnitH {x:1,y:1e0})-[:UnitR {x:"a"}]->(:UnitD),
                                (:UnitH {x:2})-[:UnitR {x:TRUE}]->(:UnitD)');
    FOR src IN SELECT * FROM (VALUES
        ('MATCH (host:UnitH)-[e:UnitR]->(dst:UnitD) ',2),
        ('OPTIONAL MATCH (host:UnitH)-[e:UnitR]->(dst:UnitD) ',2),
        ('OPTIONAL MATCH (host:UnitH)-[e:Missing]->(dst:UnitD) ',1),
        ('MATCH (host:UnitH)-[e:Missing]->(dst:UnitD) ',0)
    ) AS routes(prefix,nrows) LOOP
    FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
    FOREACH form IN ARRAY ARRAY[
        'host AS z','host.x AS z','(host.x) AS z','e AS z,host AS a',
        'host AS z,host.x AS a','host.x AS z,e.y AS a',
        'host AS z,host.x IS NULL AS a','host.x IS NOT NULL AS z,e AS a',
        'COALESCE(host.x,host.y) AS z,e.y AS a',
        'CASE WHEN host.x IS NULL THEN host.y ELSE host.x END AS z,host AS a',
        'CASE host.x WHEN IS NULL THEN host.y ELSE host.x END AS z,1 AS a',
        'COALESCE(e,e) AS z,COALESCE(host,dst) AS a','NULLIF(host,dst) AS z,e AS a',
        'COALESCE(host.x,host.y) AS z,CASE WHEN e.x IS NULL THEN e.y ELSE e.x END AS a,host AS c',
        'host AS z,host.x AS a,e AS c,e.x AS d','1 AS z,2 AS a','(host) AS z,1 AS a',
        'CASE WHEN host=dst THEN 1 ELSE 0 END AS z,e AS a'
    ] LOOP
        items := quantifier||form;
        other := replace(replace(items,'.y','.missing'),'.x','.y');
        other := replace(replace(other,' AS z',' AS w'),' AS a',' AS b');
        other := replace(replace(other,' AS c',' AS f'),' AS d',' AS g');
        arms := 'WHEN EXISTS { RETURN '||items||' } THEN FALSE '||
                'WHEN EXISTS { RETURN '||other||' } THEN TRUE ';
        q := src.prefix||'RETURN CASE '||repeat(arms,90)||'ELSE TRUE END AS v';
        control := src.prefix||'RETURN CASE '||arms||'ELSE TRUE END AS v';
        ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(src.prefix,'MATCH')]),control;
        -- Each written IV011 choice has its own location before the
        -- fixed EXISTS projections are shared. Identical property domains
        -- need GV65 alone. Reference choices need neither union feature.
        ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(src.prefix,'MATCH')],'ctx25',
            pg_temp.arm_features(q,arms,90,'GV65','COALESCE[(]host[.]|CASE (WHEN )?(host|e)[.]')),control;
        ASSERT pg_temp.check_shared_exists_return_sites(q,control,180,true,false),control;
        ASSERT (SELECT count(*)=src.nrows AND count(*) FILTER (WHERE v IS FALSE)=count(*)
                FROM gql.request(q) t(v boolean)),control;
    END LOOP;
    END LOOP;
    END LOOP;
END $shared_distinct_headings$;
ROLLBACK;

-- §§4.14.4.2–3, 21.3 SR 22–23. An EXISTS run shares its decision,
-- but the dynamic operands belong to each written RETURN. Compare
-- both headings with unshared controls, including the unreached arm.
BEGIN;
DO $dynamic_scope$
DECLARE
    src record;
    form record;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:Dyn72 {i:7,b:TRUE,s:''ant''})-[:Link72 {i:3,b:FALSE,s:''bee''}]->(:End72)');
    FOR src IN SELECT * FROM (VALUES
        ('MATCH (n:Dyn72) ',1),('MATCH ()-[n:Link72]->() ',1),
        ('OPTIONAL MATCH (n:Missing) ',1),('MATCH (n:Missing) ',0)
    ) AS input(prefix,nrows) LOOP
        FOR form IN SELECT * FROM (VALUES
            ('n.i+n.i AS p1','n.i+CAST(n.i AS INT) AS ready'),
            ('n.i*CAST(n.i AS INT) AS ready','CAST(n.i AS INT)*CAST(n.i AS INT) AS p1'),
            ('n.b IS TRUE AS numeric_guard','CAST(n.b AS BOOL) IS NOT FALSE AS numeric_primaries'),
            ('n.s IS NORMALIZED AS ready','CAST(n.s AS STRING) IS NORMALIZED AS p1'),
            ('(n.i+n.i)*(n.i+n.i) AS p1','CASE WHEN n.b THEN ABS(n.i) ELSE n.i-2 END AS ready'),
            ('n.s||n.s AS ready','CHAR_LENGTH(n.s) AS p1'),
            ('DISTINCT n.i*n.i AS p1, n.b IS TRUE AS ready ORDER BY p1 DESC,p1,ready',
             'DISTINCT n.i+CAST(n.i AS INT) AS ready, n.s IS NORMALIZED AS p1 ORDER BY p1,ready DESC,ready')
        ) AS items(first_items,second_items) LOOP
            arms := format('WHEN EXISTS { RETURN %s } THEN FALSE WHEN EXISTS { RETURN %s } THEN TRUE ',
                           form.first_items,form.second_items);
            control := src.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            q := src.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_exists_return_sites(q,control,180,true,false),control;
            ASSERT (SELECT count(*)=src.nrows AND count(*) FILTER (WHERE v IS FALSE)=count(*)
                    FROM gql.request(q) t(v boolean)),control;
        END LOOP;
    END LOOP;
END $dynamic_scope$;
ROLLBACK;
DROP FUNCTION pg_temp.check_shared_exists_return_sites(text,text,integer,boolean,boolean,gql.parameter[],integer);

-- §§4.8.1 and 20.11 SR 3 b). Each shared raw property projection
-- declares IV011 under its own alias, including on a padded row.
-- §20.11 SR 3 b). A varying key neither changes the declared
-- result domain nor changes the fixed owner's declaration.
BEGIN;
DO $shared_exists_unit_property_sites$
DECLARE
    form record;
    p record;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:Q292Source{word:''ant''})-[:Q292Link{word:''bee''}]->(:Q292Target)');
    FOR p IN SELECT * FROM (VALUES
        ('MATCH (host:Q292Source) ',1,false,'ant'),
        ('OPTIONAL MATCH (host:Q292Source) ',1,true,'ant'),
        ('OPTIONAL MATCH (host:Missing) ',1,true,NULL),
        ('MATCH (host:Missing) ',0,false,NULL),
        ('MATCH ()-[host:Q292Link]->() ',1,false,'bee'),
        ('OPTIONAL MATCH ()-[host:Q292Link]->() ',1,true,'bee'),
        ('OPTIONAL MATCH ()-[host:Missing]->() ',1,true,NULL),
        ('MATCH ()-[host:Missing]->() ',0,false,NULL)
    ) AS prefixes(prefix,rows,nullable,word) LOOP
        ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (
                    WHERE gql._property_frame_to_jsonb(v) IS NOT DISTINCT FROM to_jsonb(p.word))=count(*)
                FROM gql.request(p.prefix || 'RETURN host.word AS v') t(v gql.property_scalar)),p.prefix;
        FOR form IN SELECT * FROM (VALUES
            ('word','word','b',180),('word','word','a',180),
            ('missing','missing','b',180),('word','missing','b',180)
        ) AS properties(first_key,second_key,second_alias,sites) LOOP
            arms := format('WHEN EXISTS { RETURN host.%s AS a } THEN FALSE WHEN EXISTS { RETURN host.%s AS %s } THEN TRUE ',
                           form.first_key,form.second_key,form.second_alias);
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix),q;
            ASSERT pg_temp.check_shared_exists_projection_sites(q,control,p.nullable,0,form.sites),
                   p.prefix || form.first_key || ' ' || form.second_key;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v IS FALSE)=count(*)
                    FROM gql.request(q) t(v boolean)),p.prefix;
        END LOOP;
    END LOOP;
    arms := 'WHEN EXISTS { USE CURRENT_GRAPH RETURN host.word AS a } THEN FALSE ' ||
            'WHEN EXISTS { USE CURRENT_GRAPH RETURN host.word AS b } THEN TRUE ';
    q := 'MATCH (host:Q292Source) RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
    control := 'MATCH (host:Q292Source) RETURN CASE ' || arms || 'ELSE TRUE END AS v';
    ASSERT pg_temp.check_shared_headings(q,split_part(q,'RETURN CASE',1),
        pg_temp.arm_features(q,arms,90,'GQ01','USE CURRENT_GRAPH')),q;
    ASSERT pg_temp.check_shared_exists_projection_sites(q,control,false,0,1,false),control;
    ASSERT (SELECT count(*)=1 AND bool_and(v IS FALSE) FROM gql.request(q) t(v boolean)),control;
END $shared_exists_unit_property_sites$;
ROLLBACK;

-- §§4.8.1 and 19.4 SR 2. A shared graph-pattern shortcut still
-- declares the system-named TRUE result at every source occurrence.
CREATE FUNCTION pg_temp.check_shared_exists_shorthand_sites(text,text,boolean,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_shared_exists_shorthand_sites' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.check_shared_filtered_exists_sites(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_shared_filtered_exists_sites' LANGUAGE C STRICT;
BEGIN;
DO $shared_exists_filtered_implicit_sites$
DECLARE
    r record;
    p record;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:Q286Materialized {active:FALSE})');
    FOR r IN SELECT * FROM (VALUES
        ('TRUE','FALSE',true),('FALSE','TRUE',false)
    ) AS pairs(first_value,second_value,expected) LOOP
        arms := format('WHEN EXISTS { (:Q286Materialized {active:%s}) } THEN FALSE ' ||
                       'WHEN EXISTS { (:Q286Materialized {active:%s}) } THEN TRUE ',
                       r.first_value,r.second_value);
        FOR p IN SELECT * FROM (VALUES ('',1),('MATCH (:N) ',2),('MATCH (:Missing) ',0))
            AS roots(prefix,rows) LOOP
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS `exists`';
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS `exists`';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(control)) AND NOT EXISTS (SELECT FROM gql.flag(control,'ctx25')),control;
            ASSERT pg_temp.check_shared_filtered_exists_sites(q,control),r.first_value || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=r.expected)=count(*)
                    FROM gql.request(q) t(v boolean)),q;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=r.expected)=count(*)
                    FROM gql.request(control) t(v boolean)),control;
        END LOOP;
    END LOOP;
END $shared_exists_filtered_implicit_sites$;
DO $shared_exists_shorthand_sites$
DECLARE
    form record;
    p record;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:Q286Source)-[:Q286Link]->(:Q286Target)');
    FOR form IN SELECT * FROM (VALUES
        ('EXISTS { (n:N) }','EXISTS { (m:N) }',true,true,false,ARRAY[]::text[]),
        ('EXISTS { (:Missing) }','EXISTS { (:Missing) }',true,false,true,ARRAY[]::text[]),
        ('EXISTS ((n:N))','EXISTS ((m:N))',true,false,false,ARRAY[]::text[]),
        ('EXISTS { (n:Q286Source)-[e:Q286Link]->(m:Q286Target) }',
         'EXISTS { (x:Q286Source)-[f:Q286Link]->(y:Q286Target) }',true,false,false,ARRAY[]::text[]),
        ('EXISTS { ()-[:Q286Link]->() }','EXISTS { ()-[:Q286Link]->() }',
         true,false,false,ARRAY[]::text[]),
        ('EXISTS (()<-[e:Q286Link]-())','EXISTS (()<-[f:Q286Link]-())',
         true,false,false,ARRAY[]::text[]),
        ('EXISTS { (n:Q286Source)-[:Missing]->() }','EXISTS { (x:Q286Source)-[:Missing]->() }',
         true,false,true,ARRAY[]::text[]),
        ('EXISTS { OPTIONAL MATCH (n:Missing) }','EXISTS { OPTIONAL MATCH (m:Missing) }',
         false,false,false,ARRAY['GQ22']),
        ('EXISTS { MATCH (n:Missing) RETURN TRUE AS a }','EXISTS { MATCH (m:Missing) RETURN TRUE AS b }',
         false,false,true,ARRAY[]::text[])
    ) AS f(first_test,second_test,shorthand,stable,expected,flags) LOOP
        arms := format('WHEN %s THEN FALSE WHEN %s THEN %s ',form.first_test,form.second_test,
                       CASE WHEN form.stable THEN 'FALSE' ELSE 'TRUE' END);
        FOR p IN SELECT * FROM (VALUES ('',1),('MATCH (host:N) ',2),('MATCH (host:Missing) ',0),
                        ('OPTIONAL MATCH (host:Missing) ',1)) AS i(prefix,rows) LOOP
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix,
                CASE WHEN form.shorthand THEN '[]'::jsonb ELSE pg_temp.arm_features(q,arms,90,'GA04','MATCH') END ||
                CASE WHEN form.flags=ARRAY['GQ22'] THEN pg_temp.arm_features(q,arms,90,'GQ22','OPTIONAL')
                     ELSE '[]'::jsonb END),q;
            ASSERT pg_temp.check_shared_exists_shorthand_sites(q,control,form.shorthand,form.stable),
                form.second_test || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=form.expected)=count(*)
                    FROM gql.request(q) t(v boolean)),form.second_test || ' ' || p.prefix;
        END LOOP;
    END LOOP;
    -- One anonymous child uses the bare witness path; the other requires an
    -- implicit TRUE projection. Their independent truth values stay scoped,
    -- and public alias `exists` is not the private child result key.
    q := 'RETURN EXISTS { ()-[:Q286Link]->() } AS `g1`, ' ||
         'EXISTS { (:Q286Materialized {active:TRUE}) } AS `exists`';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
    ASSERT (SELECT count(*)=1 AND bool_and(g1 IS TRUE AND "exists" IS FALSE)
            FROM gql.request(q) t(g1 boolean,"exists" boolean)),q;
    q := 'RETURN EXISTS { ()-[:Q286Absent]->() } AS `g1`, ' ||
         'EXISTS { (:Q286Materialized {active:FALSE}) } AS `exists`';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
    ASSERT (SELECT count(*)=1 AND bool_and(g1 IS FALSE AND "exists" IS TRUE)
            FROM gql.request(q) t(g1 boolean,"exists" boolean)),q;
END $shared_exists_shorthand_sites$;

-- §§19.4 SR 2–3 and 21.3 SR 23. Compare each shared occurrence
-- with its own unshared declaration, even on an empty outer input.
DO $witness_scope$
DECLARE
    form record;
    p record;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:Witness70 {k:1})-[:Link70 {k:1}]->(:Witness70 {k:2})');
    FOR form IN SELECT * FROM (VALUES
        ('EXISTS { (:Witness70 {k:0}) }','EXISTS ((:Witness70 {k:2}))',true,false),
        ('EXISTS ((x:Witness70 {k:0}))','EXISTS { (y:Witness70 {k:2}) }',true,false),
        ('EXISTS { ()-[:Link70 {k:0}]->() }','EXISTS (()-[:Link70 {k:1}]->())',true,false),
        ('EXISTS { MATCH (x:Witness70) }','EXISTS (MATCH (y:Witness70))',false,true),
        ('EXISTS (MATCH (x:Witness70 {k:0}))','EXISTS { MATCH (y:Witness70 {k:2}) }',false,false),
        ('EXISTS { MATCH (x:Witness70 {k:0}) RETURN TRUE AS a }',
         'EXISTS { MATCH (y:Witness70 {k:2}) RETURN TRUE AS b }',false,false),
        ('EXISTS { MATCH (:Witness70 {k:0}) RETURN TRUE AS `exists` }',
         'EXISTS { MATCH (:Witness70 {k:2}) RETURN TRUE AS "exists" }',false,false)
    ) AS f(first_test,second_test,graph_pattern,first_hit) LOOP
        arms := format('WHEN %s THEN FALSE WHEN %s THEN TRUE ',form.first_test,form.second_test);
        FOR p IN SELECT * FROM (VALUES ('MATCH (exists_probe_1:Witness70) ',2),
                ('MATCH (exists_probe_1:Missing) ',0),('OPTIONAL MATCH (exists_probe_1:Missing) ',1))
                AS input(prefix,rows) LOOP
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE FALSE END AS `exists`';
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE FALSE END AS `exists`';
            ASSERT pg_temp.check_shared_exists_shorthand_sites(q,control,form.graph_pattern,false),control;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=(NOT form.first_hit))=count(*)
                    FROM gql.request(q) t(v boolean)),control;
        END LOOP;
    END LOOP;
    -- A later explicit alias cannot capture a fixed name, even if
    -- the first probe could answer the entire CASE on its own.
    q := 'MATCH (`exists`:Missing) RETURN CASE ' ||
         repeat('WHEN EXISTS { MATCH (:Witness70) RETURN TRUE AS a } THEN FALSE '
                'WHEN EXISTS { MATCH (:Witness70) RETURN TRUE AS "exists" } THEN TRUE ',90) ||
         'ELSE FALSE END AS v';
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'shared EXISTS accepted a conflicting alias';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM='GQL RETURN name "exists" conflicts with a fixed outer binding',SQLERRM;
    END;
    -- A written TRUE requires an alias. The child alias never
    -- supplies an unprefixed binding in the parent.
    q := 'RETURN EXISTS { MATCH (:Witness70) RETURN TRUE } AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'missing alias accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM='a GQL RETURN expression requires an AS alias',SQLERRM;
    END;
    q := 'RETURN EXISTS { MATCH (:Witness70) RETURN TRUE AS truth } AND truth AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'child alias escaped its scope';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM='undefined GQL variable "truth"',SQLERRM;
    END;
END $witness_scope$;

-- §§16.3 SR 21(c), 25 and 21.3 SR 22–23. The same keys on five
-- elements address different owners. Only written names can escape.
DO $owner_scope$
DECLARE
    pat text;
    bad text;
    arms text;
    q text;
    control text;
    form record;
BEGIN
    PERFORM gql.request('INSERT (:Owner71 {k:1,j:11})-[:Part71 {k:2,j:12}]->(:Owner71 {k:3,j:13})' ||
                        '-[:Part71 {k:4,j:14}]->(:Owner71 {k:5,j:15})');
    FOREACH pat IN ARRAY ARRAY[
        '(:Owner71 {k:1,j:11})-[:Part71 {k:2,j:12}]->(:Owner71 {k:3,j:13})' ||
        '-[:Part71 {k:4,j:14}]->(:Owner71 {k:5,j:15})',
        '(a:Owner71 {k:1,j:11})-[e:Part71 {k:2,j:12}]->(b:Owner71 {k:3,j:13})' ||
        '-[f:Part71 {k:4,j:14}]->(c:Owner71 {k:5,j:15})'
    ] LOOP
        FOREACH bad IN ARRAY ARRAY['j:11','j:12','j:13','j:14','j:15'] LOOP
            q := 'MATCH ' || replace(pat,bad,'j:0') || ' RETURN TRUE AS ok';
            ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(ok boolean)),q;
        END LOOP;
        FOR form IN SELECT * FROM (VALUES
            ('EXISTS { %s }','EXISTS (%s)',true),
            ('EXISTS { MATCH %s RETURN TRUE AS owner2 }','EXISTS { MATCH %s RETURN TRUE AS owner3 }',false)
        ) AS f(first_test,second_test,implicit_result) LOOP
            arms := 'WHEN ' || format(form.first_test,replace(pat,'j:14','j:12')) || ' THEN FALSE WHEN ' ||
                    format(form.second_test,replace(replace(pat,'(c:', '(z:'),'[f:', '[w:')) || ' THEN TRUE ';
            control := 'MATCH (owner1:Owner71) RETURN CASE ' || arms || 'ELSE FALSE END AS ok';
            q := replace(control,arms,repeat(arms,90));
            ASSERT pg_temp.check_shared_exists_shorthand_sites(q,control,form.implicit_result,false),control;
            ASSERT (SELECT count(*)=3 AND bool_and(ok) FROM gql.request(q) t(ok boolean)),control;
        END LOOP;
    END LOOP;
END $owner_scope$;

-- §§14.1 SR 2, 14.4 SR 5 and 19.4 SR 2. Each required shorthand
-- refines the inherited NODE and declares its own Boolean result.
DO $shared_exists_inherited_shorthand_sites$
DECLARE
    form text;
    p record;
    arms text;
    q text;
    control text;
BEGIN
    FOREACH form IN ARRAY ARRAY['EXISTS { (host:N) }','EXISTS ((host))'] LOOP
        arms := format('WHEN %s THEN FALSE WHEN %s THEN TRUE ',form,form);
        FOR p IN SELECT * FROM (VALUES
            ('MATCH (host:N) ',2,false),
            ('OPTIONAL MATCH (host:N) ',2,false),
            ('OPTIONAL MATCH (host:Missing) ',1,true),
            ('MATCH (host:Missing) ',0,false)
        ) AS i(prefix,rows,expected) LOOP
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix),q;
            ASSERT pg_temp.check_shared_exists_shorthand_sites(q,control,true,false),form || ' ' || p.prefix;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE v=p.expected)=count(*)
                    FROM gql.request(q) t(v boolean)),form || ' ' || p.prefix;
        END LOOP;
    END LOOP;
END $shared_exists_inherited_shorthand_sites$;
ROLLBACK;

-- §14.11 SR 11. Shared stars expose the lexical local NODE and EDGE
-- in canonical order. The imported endpoint stays fixed.
CREATE FUNCTION pg_temp.check_shared_exists_star_sites(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_shared_exists_star_sites' LANGUAGE C STRICT;
BEGIN;
DO $shared_exists_star_sites$
DECLARE
    form record;
    p record;
    arms text;
    q text;
    control text;
BEGIN
    PERFORM gql.request('INSERT (:Q298Root)-[:Q298Link]->(:Q298Leaf)');
    FOR form IN SELECT * FROM (VALUES
        ('(host)-[seed_edge:Q298Link]->(leaf_node:Q298Leaf)',
         '(host)-[leaf_node:Q298Link]->(seed_edge:Q298Leaf)',true),
        ('(leaf_node:Q298Leaf)<-[seed_edge:Q298Link]-(host)',
         '(seed_edge:Q298Leaf)<-[leaf_node:Q298Link]-(host)',true),
        ('(new_root:Q298Root)-[seed_edge:Q298Link]->(leaf_node:Q298Leaf)',
         '(new_root:Q298Root)-[leaf_node:Q298Link]->(seed_edge:Q298Leaf)',false)
    ) AS forms(first_match,second_match,correlated) LOOP
        arms := format('WHEN EXISTS { MATCH %s RETURN * } THEN FALSE WHEN EXISTS { MATCH %s RETURN * } THEN TRUE ',
                       form.first_match,form.second_match);
        FOR p IN SELECT * FROM (VALUES
            ('MATCH (host:Q298Root) ',1,false),
            ('OPTIONAL MATCH (host:Q298Root) ',1,false),
            ('OPTIONAL MATCH (host:Missing) ',1,true),
            ('MATCH (host:Missing) ',0,false)
        ) AS prefixes(prefix,rows,padded) LOOP
            q := p.prefix || 'RETURN CASE ' || repeat(arms,90) || 'ELSE TRUE END AS v';
            control := p.prefix || 'RETURN CASE ' || arms || 'ELSE TRUE END AS v';
            ASSERT pg_temp.check_shared_headings(q,p.prefix,
                pg_temp.arm_features(q,arms,90,'GA04','MATCH')),q;
            ASSERT pg_temp.check_shared_exists_star_sites(q,control,form.correlated),control;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (
                        WHERE v=(form.correlated AND p.padded))=count(*)
                    FROM gql.request(q) t(v boolean)),control;
        END LOOP;
    END LOOP;
END $shared_exists_star_sites$;
ROLLBACK;

-- §20.11 SR 3. CASE and COALESCE select the owner before the
-- property lookup. Neither the chosen row nor its JSONB fixes the type.
BEGIN;
CREATE FUNCTION pg_temp.computed_property_sites(text,text,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_key_declaration' LANGUAGE C STRICT;
DO $computed_property_sites$
DECLARE
    graph_name text;
    sample record;
    field record;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH site_open ANY');
    PERFORM gql.request('CREATE GRAPH site_closed {
        (a:Source {word STRING(12), k INT32, local_only STRING(8)}),
        (b:Leaf {word STRING(12), k INT32}),
        (a)-[:Link {tag STRING(7), mark BOOL}]->(b),
        (a)-[:EmptyLink {tag STRING(7), mark BOOL}]->(b)
    }');
    FOREACH graph_name IN ARRAY ARRAY['site_closed','site_open'] LOOP
        PERFORM gql.request('USE '||graph_name||
            ' INSERT (:Source {word:''node'',k:7,local_only:''one''})-[:Link {tag:''edge'',mark:TRUE}]->(:Leaf)');
        FOR sample IN SELECT * FROM (VALUES
            ('MATCH (n:Source)-[e:Link]->()',1,true),
            ('MATCH (n:Source)-[e:EmptyLink]->()',0,false),
            ('OPTIONAL MATCH (n:Source)-[e:EmptyLink]->()',1,false)
        ) s(root,rows,hit) LOOP
            FOR field IN SELECT * FROM (VALUES
                ('n.word','STRING(12)','"node"'),
                ('(CASE WHEN TRUE THEN n ELSE n END).word','STRING(12)','"node"'),
                ('(COALESCE(n,n)).k','INT32','7'),
                ('(COALESCE(e,e)).tag','STRING(7)','"edge"'),
                ('(CASE WHEN TRUE THEN e ELSE e END).mark','BOOL','true'),
                ('(COALESCE(n,n)).local_only','ANY','"one"'),
                ('COALESCE((COALESCE(n,n)).word,(COALESCE(n,n)).word)','STRING(12)','"node"')
            ) f(expr,declared,wanted) LOOP
                q := format('%s ORDER BY %s RETURN %s AS v',sample.root,field.expr,field.expr);
                IF graph_name='site_closed' THEN
                    ASSERT pg_temp.computed_property_sites(graph_name,q,field.declared),q;
                    ASSERT (SELECT count(*)=sample.rows AND count(*) FILTER (
                                WHERE v IS NOT DISTINCT FROM CASE WHEN sample.hit THEN field.wanted::jsonb END)=sample.rows
                            FROM gql.request('USE site_closed '||q) t(v jsonb)),q;
                ELSE
                    ASSERT pg_temp.computed_property_sites(graph_name,q,'IV011'),q;
                    ASSERT (SELECT count(*)=sample.rows AND count(v)=CASE WHEN sample.hit THEN 1 ELSE 0 END
                            FROM gql.request('USE site_open '||q) t(v gql.property_scalar)),q;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
END $computed_property_sites$;
ROLLBACK;

-- §§4.8.1 and 20.1. Equal values with different declarations, both
-- under the amended sort record and in the ordered RETURN input.
BEGIN;
CREATE FUNCTION pg_temp.check_common_value_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_common_value_sites' LANGUAGE C;
DO $common_value_sites$
DECLARE
    sample record;
    q text;
    refs text;
BEGIN
    PERFORM gql.request('INSERT (:SiteNode)-[:SiteEdge]->()');
    ASSERT pg_temp.check_common_value_sites();
    FOR sample IN SELECT * FROM (VALUES
        ('MATCH (:SiteNode)',false,1,true),
        ('MATCH (:SiteAbsent)',false,0,false),
        ('MATCH (n:SiteNode)-[e:SiteEdge]->()',true,1,true),
        ('MATCH (n:SiteAbsent)-[e:SiteEdge]->()',true,0,false),
        ('OPTIONAL MATCH (n:SiteNode)-[e:SiteEdge]->()',true,1,true),
        ('OPTIONAL MATCH (n:SiteAbsent)-[e:SiteEdge]->()',true,1,false)
    ) f(root,named,rows,hit) LOOP
        refs := CASE WHEN sample.named THEN ',n,e' ELSE '' END;
        q := sample.root||' ORDER BY 1,CASE WHEN TRUE THEN 1 ELSE 1/1 END,''x'',COALESCE(''x'',NULL)'||refs||
            ' RETURN 1 AS i,CASE WHEN TRUE THEN 1 ELSE 1/1 END AS d,''x'' AS s,COALESCE(''x'',NULL) AS t'||refs;
        IF sample.named THEN
            ASSERT (SELECT count(*)=sample.rows AND count(*) FILTER (
                        WHERE i=1 AND d=1 AND s='x' AND t='x'
                        AND ((n).id IS NOT NULL)=sample.hit AND ((e).id IS NOT NULL)=sample.hit)=sample.rows
                    FROM gql.request(q) r(i numeric,d numeric,s text,t text,n gql.typed_node_value,e gql.typed_edge_value)),q;
        ELSE
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT (SELECT count(*)=sample.rows AND count(*) FILTER (
                        WHERE i=1 AND d=1 AND s='x' AND t='x')=sample.rows
                    FROM gql.request(q) r(i numeric,d numeric,s text,t text)),q;
        END IF;
    END LOOP;
END $common_value_sites$;
ROLLBACK;

-- §§4.8.1 and 20.23. Inspect the input and each intermediate
-- declaration as well as the runtime result of the same expressions.
BEGIN;
CREATE FUNCTION pg_temp.check_string_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_string_sites' LANGUAGE C;
CREATE FUNCTION pg_temp.string_declaration(text,text,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_key_declaration' LANGUAGE C STRICT;
DO $string_sites$
DECLARE
    label text;
    root text;
    sample record;
    q text;
    bad text;
    rows_wanted int;
    width int;
    prefix text;
BEGIN
    PERFORM gql.request('INSERT (:StrRow),(:StrRow)');
    ASSERT pg_temp.check_string_sites();
    FOREACH label IN ARRAY ARRAY['StrRow','StrAbsent'] LOOP
        root := format('MATCH (:%s) ',label);
        rows_wanted := CASE WHEN label='StrRow' THEN 2 ELSE 0 END;
        FOR sample IN SELECT * FROM (VALUES
            ($x$UPPER('a')$x$,'A',false),
            ($x$LOWER(COALESCE('B',NULL))$x$,'b',true),
            ($x$UPPER('a')||LOWER('B')$x$,'Ab',false),
            ($x$COALESCE('A',NULL)||LOWER('B')$x$,'Ab',true),
            ($x$UPPER('a')||COALESCE('b',NULL)$x$,'Ab',true),
            ($x$NULLIF('A','A')||LOWER('B')$x$,NULL,true),
            ($x$UPPER('a')||NULLIF('b','b')$x$,NULL,true),
            ($x$UPPER('a')||COALESCE('',NULL)||LOWER('B')$x$,'Ab',true),
            ($x$UPPER('a')||LOWER('B')||COALESCE('',NULL)$x$,'Ab',true),
            ($x$CASE WHEN EXISTS { MATCH (:StrRow) RETURN TRUE AS v } THEN 'A' ELSE 'a' END ||
                CASE WHEN EXISTS { MATCH (:StrAbsent) RETURN TRUE AS v } THEN 'B' ELSE 'b' END$x$,'Ab',false),
            ($x$'A'||NULL||'b'$x$,NULL,true),
            ($x$(NULL)||'b'$x$,NULL,true)
        ) f(expr,wanted,nullable) LOOP
            q := format('%sORDER BY %s RETURN %s AS v',root,sample.expr,sample.expr);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT pg_temp.string_declaration('ctx25',q,CASE WHEN sample.nullable THEN 'STRING' ELSE 'STRING NOT NULL' END),q;
            ASSERT (SELECT count(*)=rows_wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM sample.wanted)=rows_wanted
                    FROM gql.request(q) t(v text)),q;
        END LOOP;
        FOREACH bad IN ARRAY ARRAY['TRUE||''x''','''x''||5','''x''||TRUE||''y''','NULL||TRUE','1||NULL'] LOOP
            BEGIN
                PERFORM FROM gql.request(root||'ORDER BY '||bad||' RETURN TRUE AS v') t(v boolean);
                RAISE EXCEPTION 'accepted invalid sort expression %',bad;
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
        END LOOP;

        -- A repeated prefix can still fit on its own while leaving
        -- too little space for a final CASE. Check both sides of 512.
        FOREACH width IN ARRAY ARRAY[3,252,253,254,255,256] LOOP
            prefix := $x$'x'$x$||repeat($x$||'鳥'$x$,width);
            FOR sample IN SELECT * FROM (VALUES
                ($x$CASE WHEN TRUE THEN '' ELSE NULL END$x$,'','STRING'),
                ($x$CASE 1 WHEN 1 THEN '' ELSE 'y' END$x$,'','STRING NOT NULL'),
                ($x$CASE WHEN FALSE THEN 'y' ELSE NULL END$x$,NULL,'STRING'),
                ($x$(CASE WHEN TRUE THEN '' ELSE NULL END)$x$,'','STRING'),
                ($x$CASE WHEN TRUE THEN NULLIF('','x') ELSE NULL END$x$,'','STRING'),
                ($x$CASE WHEN TRUE THEN '' ELSE '' END||'y'$x$,'y','STRING NOT NULL'),
                ($x$UPPER(CASE WHEN TRUE THEN 'a' ELSE NULL END)$x$,'A','STRING')
            ) f(suffix,wanted,declared) LOOP
                q := format('%sORDER BY %s||%s RETURN %s||%s AS v',root,prefix,sample.suffix,prefix,sample.suffix);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.string_declaration('ctx25',q,sample.declared),q;
                ASSERT (SELECT count(*)=rows_wanted AND count(*) FILTER (
                            WHERE v IS NOT DISTINCT FROM ('x'||repeat('鳥',width)||sample.wanted))=rows_wanted
                        FROM gql.request(q) t(v text)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $string_sites$;

-- GQ14 controls. Repeated spans before CASE can be stored once.
-- DISTINCT still requires the same operands and NULL guard boundaries.
DO $concat_order$
DECLARE
    sample record;
    label text;
    swapped boolean;
    q text;
    suffix text := $x$||CASE WHEN TRUE THEN 'Y' ELSE NULL END$x$;
BEGIN
    FOREACH label IN ARRAY ARRAY['StrRow','StrAbsent'] LOOP
        FOREACH swapped IN ARRAY ARRAY[false,true] LOOP
            FOR sample IN SELECT * FROM (VALUES
                ($x$'X'||'a'||'b'||'a'$x$,$x$'X'||'a' ||'b'||'a'$x$,'XabaY'),
                ($x$'X'||'a'||'b'||'a'||'a'$x$,$x$'X'||'a' ||'b'||'a'||'a'$x$,'XabaaY'),
                ($x$'X'||COALESCE('a',NULL)||'b'||COALESCE('a',NULL)$x$,
                 $x$'X'||COALESCE('a', NULL)||'b'||COALESCE('a',NULL)$x$,'XabaY'),
                ($x$'X'||'a'||'b'||'a'$x$,$x$'X'||'a'||'a'||'b'$x$,NULL),
                ($x$'X'||'a'||'b'||'a'$x$,$x$'X'||'a' ||'b'||'x'$x$,NULL),
                ($x$'X'||'a'||'b'||'a'$x$,$x$('X'||'a')||'b'||'a'$x$,NULL),
                ($x$'X'||'a'||'b'||'a'$x$,$x$'X'||'b'||'a'$x$,NULL)
            ) f(a,b,wanted) LOOP
                q := format('MATCH (:%s) RETURN DISTINCT %s AS v ORDER BY %s',label,
                            (CASE WHEN swapped THEN sample.b ELSE sample.a END)||suffix,
                            (CASE WHEN swapped THEN sample.a ELSE sample.b END)||suffix);
                IF sample.wanted IS NOT NULL THEN
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GQ14']
                        AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=ARRAY['GQ14'],q;
                    ASSERT (SELECT count(*)=CASE WHEN label='StrRow' THEN 1 ELSE 0 END
                                   AND count(*) FILTER (WHERE v=sample.wanted)=count(*)
                            FROM gql.request(q) t(v text)),q;
                ELSE
                    BEGIN
                        PERFORM FROM gql.request(q) t(v text);
                        RAISE EXCEPTION 'accepted a different DISTINCT key %',q;
                    EXCEPTION WHEN SQLSTATE '0A000' THEN
                        ASSERT SQLERRM='GQL ORDER BY keys must be projected with RETURN DISTINCT',q;
                    END;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
END $concat_order$;
ROLLBACK;

-- §20.24 SR 1 and GR 1 c. The length can be known to produce
-- a number even though CHAR_LENGTH itself has a nullable declaration.
BEGIN;
CREATE FUNCTION pg_temp.slice_key(text,text,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_key_declaration' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.slice_key(text,text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_key_declaration' LANGUAGE C STRICT;
DO $slice_lengths$
DECLARE
    label text;
    op text;
    suffix text;
    sample record;
    q text;
    expr text;
    n int;
    result text;
    rows_wanted int;
BEGIN
    PERFORM gql.request('INSERT (:SliceRow),(:SliceRow)');
    FOREACH label IN ARRAY ARRAY['SliceRow','SliceEmpty'] LOOP
        rows_wanted := CASE WHEN label='SliceRow' THEN 2 ELSE 0 END;
        FOREACH op IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
            result := CASE WHEN op='LEFT' THEN 'a' ELSE 'b' END;
            -- Four terms precede the suffix. With two terms reserved
            -- by the scanner, 253 pairs fit and 254 use replay.
            FOREACH n IN ARRAY ARRAY[253,254] LOOP
                FOREACH suffix IN ARRAY ARRAY['+0','-0','*1'] LOOP
                    expr := format('%s(''ab'',CHAR_LENGTH(''x'')%s)',op,repeat(suffix,n));
                    q := format('MATCH (:%s) ORDER BY %s RETURN %s AS v',label,expr,expr);
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    ASSERT pg_temp.slice_key('ctx25',q,'STRING NOT NULL',n=254),q;
                    ASSERT (SELECT count(*)=rows_wanted AND count(*) FILTER (WHERE v=result)=rows_wanted
                            FROM gql.request(q) t(v text)),q;
                END LOOP;
            END LOOP;
            FOR sample IN SELECT * FROM (VALUES
                ('CHAR_LENGTH(NULLIF(''x'',''x''))'||repeat('+0',254),true,NULL),
                ('1'||repeat('+0',254)||'+NULLIF(1,1)',true,NULL),
                ('1'||repeat('+0',254)||'+NULLIF(0,1)',true,result),
                ('1'||repeat('+0',254)||'+CASE WHEN TRUE THEN 0 ELSE 0 END',false,result),
                ('1'||repeat('+0',254)||'+CASE WHEN TRUE THEN 0 ELSE NULL END',true,result),
                ('1'||repeat('+0',254)||'+COALESCE(NULL,0)',false,result),
                ('1'||repeat('*1',254)||'*NULLIF(1,1)',true,NULL),
                ('CHAR_LENGTH(''x'')'||repeat('+0*1',130),false,result)
            ) f(len,nullable,wanted) LOOP
                expr := format('%s(''ab'',%s)',op,sample.len);
                q := format('MATCH (:%s) ORDER BY %s RETURN %s AS v',label,expr,expr);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.slice_key('ctx25',q,CASE WHEN sample.nullable THEN 'STRING' ELSE 'STRING NOT NULL' END),q;
                ASSERT (SELECT count(*)=rows_wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM sample.wanted)=rows_wanted
                        FROM gql.request(q) t(v text)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $slice_lengths$;

-- §§20.22 and 20.24. Compare the key and result declarations before
-- reading the values. A nullable length can yield the same text as a
-- material one. The enhanced numeric functions are GF01 controls.
DO $slice_numeric_lengths$
DECLARE
    op text;
    direction text;
    src record;
    sample record;
    expr text;
    q text;
    wanted text;
    flags jsonb;
BEGIN
    FOREACH op IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
        FOR sample IN SELECT * FROM (VALUES
            ('1',false,false),
            ('NULLIF(1,0)',true,false),
            ('NULLIF(1,1)',true,true),
            ('CHAR_LENGTH(''x'')',false,false),
            ('CHAR_LENGTH(NULLIF(''x'',''y''))',true,false),
            ('CHAR_LENGTH(NULLIF(''x'',''x''))',true,true),
            ('ABS(-1)',false,false),
            ('ABS(-CHAR_LENGTH(''x''))',false,false),
            ('ABS(ABS(CHAR_LENGTH(''x'')))',false,false),
            ('ABS(CHAR_LENGTH(NULLIF(''x'',''x'')))',true,true),
            ('CEIL(1)',false,false),
            ('CEIL(CHAR_LENGTH(''x''))',false,false),
            ('CEIL(NULLIF(1,1))',true,true),
            ('FLOOR(1)',false,false),
            ('FLOOR(CHAR_LENGTH(''x''))',false,false),
            ('FLOOR(NULLIF(1,1))',true,true),
            ('MOD(1,2)',false,false),
            ('MOD(CHAR_LENGTH(''x''),CHAR_LENGTH(''xx''))',false,false),
            ('MOD(NULLIF(1,1),2)',true,true),
            ('MOD(1,NULLIF(2,2))',true,true),
            ('MOD(1,NULLIF(2,0))',true,false)
        ) f(len,nullable,is_null) LOOP
            expr := format('%s(''ab'',%s)',op,sample.len);
            wanted := CASE WHEN sample.is_null THEN NULL WHEN op='LEFT' THEN 'a' ELSE 'b' END;
            FOR src IN SELECT * FROM (VALUES ('SliceRow',2),('SliceEmpty',0)) r(label,nrows) LOOP
                FOREACH direction IN ARRAY ARRAY['ASC','DESC'] LOOP
                    q := format('MATCH (:%s) ORDER BY %s %s RETURN %s AS v',src.label,expr,direction,expr);
                    flags := pg_temp.arm_features(q,q,1,'GF01','(ABS|CEIL|FLOOR|MOD)[(]');
                    ASSERT pg_temp.check_heading_flags(q,ARRAY[]::integer[],NULL,flags),q;
                    ASSERT pg_temp.check_heading_flags(q,ARRAY[]::integer[],'ctx25',flags),q;
                    ASSERT pg_temp.slice_key('ctx25',q,
                        CASE WHEN sample.nullable THEN 'STRING' ELSE 'STRING NOT NULL' END),q;
                    ASSERT (SELECT count(*)=src.nrows AND
                                   count(*) FILTER (WHERE v IS NOT DISTINCT FROM wanted)=src.nrows
                            FROM gql.request(q) t(v text)),q;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $slice_numeric_lengths$;

-- §§20.21, 20.24 and 21.2 SR 67. A length requires a number but
-- does not choose a concrete numeric type for a NULL literal.
CREATE FUNCTION pg_temp.check_slice_context() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_slice_context' LANGUAGE C;
DO $slice_context$
DECLARE
    label text;
    op text;
    len text;
    expr text;
    q text;
    detail text;
    flags text[];
    wanted int;
BEGIN
    ASSERT pg_temp.check_slice_context();
    FOREACH label IN ARRAY ARRAY['SliceRow','SliceEmpty'] LOOP
        wanted := CASE WHEN label='SliceRow' THEN 2 ELSE 0 END;
        FOREACH op IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
            FOREACH len IN ARRAY ARRAY[
                'NULLIF(1,1)','CHAR_LENGTH(NULL)','+NULL+1','1 + -NULL','+CAST(NULL AS INT32)',
                'CASE WHEN TRUE THEN NULL ELSE 1 END','CASE WHEN TRUE THEN NULLIF(NULL,1) ELSE 1 END'
            ] LOOP
                expr := format('%s(NULLIF(''ab'',''cd''),%s)',op,len);
                q := format('MATCH (:%s) ORDER BY %s RETURN %s AS v',label,expr,expr);
                flags := CASE WHEN len LIKE '+CAST%' THEN ARRAY['GA05','GV07','GA05','GV07']
                              ELSE ARRAY[]::text[] END;
                ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=flags
                    AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=flags,q;
                ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q) t(v text)),q;
            END LOOP;
            FOREACH len IN ARRAY ARRAY['NULL','(NULL)','+NULL','-(NULL)','+((NULL))','-(-NULL)',
                                       'COALESCE(NULL,NULL)','NULLIF(NULL,1)','CAST(NULL AS BOOL)',
                                       'CASE WHEN TRUE THEN +NULL ELSE NULL END','COALESCE(+NULL,NULL)',
                                       'CASE WHEN TRUE THEN NULLIF(NULL,1) ELSE NULL END',
                                       'COALESCE(NULLIF(NULL,1),NULL)','NULLIF(+NULL,1)'] LOOP
                expr := format('%s(''ab'',%s)',op,len);
                flags := CASE WHEN len LIKE 'CAST%' THEN ARRAY['GA05'] ELSE ARRAY[]::text[] END;
                FOREACH q IN ARRAY ARRAY[
                    format('MATCH (:%s) ORDER BY %s RETURN ''ok'' AS v',label,expr),
                    format('MATCH (:%s) RETURN %s AS v',label,expr)
                ] LOOP
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=flags
                        AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=flags,q;
                    BEGIN
                        PERFORM FROM gql.request(q) t(v text);
                        RAISE EXCEPTION 'accepted a nonnumeric length in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT SQLERRM = 'GQL LEFT and RIGHT require a numeric length'
                            AND detail = 'Status: error: syntax error or access rule violation',q;
                    END;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    -- Unreached results and the optional byte-string form share the length grammar.
    FOREACH q IN ARRAY ARRAY[
        $q$RETURN CASE WHEN FALSE THEN LEFT('ab',NULL) ELSE 'ok' END AS v$q$,
        $q$RETURN CASE WHEN RIGHT('xy',-(NULL)) IS NULL THEN 'y' ELSE 'n' END AS v$q$,
        $q$RETURN CASE WHEN LEFT(X'AA',NULL) IS NULL THEN 'y' ELSE 'n' END AS v$q$
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v text);
            RAISE EXCEPTION 'accepted a nonnumeric length in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'GQL LEFT and RIGHT require a numeric length'
                AND detail = 'Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
END $slice_context$;

-- §§20.9 SR 6, 8 c), 20.21 SR 3 and 21.2 SR 67. A length
-- needs a number but cannot supply a concrete type to a unit MIN/MAX.
-- Check the sort and projection independently, even on an empty input.
DO $slice_extrema$
DECLARE
    src record;
    op text;
    item record;
    expr text;
    q text;
    stage int;
    detail text;
    expected text;
    rejected int := 0;
    accepted int := 0;
BEGIN
    FOR src IN SELECT * FROM (VALUES
        ('',1),('MATCH (:SliceRow) ',2),('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)
    ) AS inputs(prefix,nrows) LOOP
        FOREACH op IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('MIN(NULL)',false),('MAX((NULL))',false),('MIN(ALL NULL)',false),
                ('MAX(DISTINCT NULL)',false),('MIN(NULLIF(NULL,1))',false),
                ('MAX(COALESCE(NULL,NULL))',false),('-MIN(NULL)',false),('+MAX((NULL))',false),
                ('MIN(NULL)+NULL',false),('NULL+MAX(NULL)',false),
                ('NULLIF(NULL,1)-MAX(NULL)',false),('-MIN(NULL)*MAX(NULL)',false),
                ('MAX(NULL)/NULL',false),('MAX(NULL)'||repeat('*NULL',260),false),
                ('MIN(NULL)+1',true),('1+MIN(NULL)',true),('MIN(NULL)+NULLIF(1,1)',true),
                ('MIN(NULL)+MAX(1)',true),('NULL+COUNT(NULL)',true),('MIN(NULLIF(1,1))',true),
                ('MAX((NULL))'||repeat('+0',260),true),('MIN(1)',true),('COUNT(NULL)',true)
            ) AS t(term,valid) LOOP
                expr := format('%s(''ab'',%s)',op,item.term);
                FOR stage IN 0..CASE WHEN src.prefix='' THEN 0 ELSE 2 END LOOP
                    q := src.prefix||CASE stage WHEN 0 THEN 'RETURN '||expr
                        WHEN 1 THEN 'ORDER BY '||expr||' RETURN ''ok'''
                        ELSE 'ORDER BY '||expr||' RETURN '||expr END||' AS v';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
                       AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    IF item.valid THEN
                        expected := CASE WHEN stage=1 THEN 'ok' WHEN item.term='COUNT(NULL)' THEN ''
                            WHEN item.term='MIN(1)' THEN CASE op WHEN 'LEFT' THEN 'a' ELSE 'b' END END;
                        ASSERT (SELECT count(*)=src.nrows AND
                                count(*) FILTER (WHERE v IS NOT DISTINCT FROM expected)=src.nrows
                                FROM gql.request(q) t(v text)),q;
                        accepted := accepted+1;
                    ELSE
                        BEGIN
                            PERFORM FROM gql.request(q) t(v text);
                            RAISE EXCEPTION 'accepted an untyped length in %',q;
                        EXCEPTION WHEN SQLSTATE '42000' THEN
                            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                            ASSERT SQLERRM='GQL LEFT and RIGHT require a numeric length'
                                AND detail='Status: error: syntax error or access rule violation',q;
                        END;
                        rejected := rejected+1;
                    END IF;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT rejected=280 AND accepted=180;
END $slice_extrema$;

-- IW022 and §§20.7, 20.22, 20.24. A material fallback establishes a
-- material count on successful evaluation without changing the nullable
-- declarations of COALESCE or CHAR_LENGTH when projected on their own.
DO $slice_character_choices$
DECLARE
    src record;
    op text;
    item record;
    expr text;
    q text;
    expected text;
    n int := 0;
BEGIN
    FOR src IN SELECT * FROM (VALUES
        ('MATCH (:SliceRow) ',2),('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)
    ) AS inputs(prefix,nrows) LOOP
        FOREACH op IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('''ab''','UPPER(COALESCE(NULL,''x''))'||repeat('||''''',260)||'||NULLIF(''x'',''x'')',true,false),
                ('''ab''','UPPER(COALESCE(NULL,''x''))',false,true),
                ('''ab''','LOWER(COALESCE(NULLIF(''x'',''x''),''x''))',false,true),
                ('''ab''','TRIM(COALESCE(NULL,''x''))',false,true),
                ('''ab''','NORMALIZE(COALESCE(NULL,''x''))',false,true),
                ('''ab''','LEFT(COALESCE(NULL,''x''),1)',false,true),
                ('''ab''','RIGHT(UPPER(COALESCE(NULL,''x'')),COALESCE(NULL,1))',false,true),
                ('''ab''','RIGHT(COALESCE(NULL,''x''),NULLIF(1,1))',true,false),
                ('''ab''','COALESCE(NULL,''x'')'||repeat('||''''',260),false,true),
                ('''ab''','''''||COALESCE(NULL,''x'')',false,true),
                ('''ab''','COALESCE(NULL,''x'')||NULLIF(''x'',''x'')',true,false),
                ('''ab''','UPPER(CASE WHEN FALSE THEN COALESCE(NULL,''x'') END)',true,false),
                ('NULLIF(''ab'',''ab'')','TRIM(COALESCE(NULL,''x''))',true,false),
                ('''ab''','MIN(COALESCE(NULL,''x''))',false,true),
                ('''ab''','MAX(COALESCE(NULLIF(''x'',''x''),''x''))',false,true),
                ('''ab''','MIN(UPPER(COALESCE(NULL,''x'')))',false,true),
                ('''ab''','LOWER(MAX(COALESCE(NULL,''x'')))',false,true),
                ('''ab''','MAX(NULLIF(''x'',''x''))',true,false),
                ('''ab''','MIN(CASE WHEN FALSE THEN ''x'' END)',true,false),
                ('''ab''','COALESCE(NULL,''x'')',false,true),
                ('''ab''','COALESCE(NULLIF(''x'',''x''),''x'')',false,true),
                ('''ab''','CASE WHEN TRUE THEN COALESCE(NULL,''x'') ELSE ''y'' END',false,true),
                ('''ab''','CASE WHEN TRUE THEN COALESCE(NULL,''x'') END',true,true),
                ('''ab''','CASE WHEN FALSE THEN COALESCE(NULL,''x'') END',true,false),
                ('''ab''','COALESCE(NULLIF(''x'',''x''),NULL)',true,false),
                ('NULLIF(''ab'',''ab'')','COALESCE(NULL,''x'')',true,false),
                ('COALESCE(NULL,''ab'')','''x''',true,true)
            ) AS t(source,term,nullable,present) LOOP
                expr := format('%s(%s,CHAR_LENGTH(%s))',op,item.source,item.term);
                q := src.prefix||'ORDER BY '||expr||' RETURN '||expr||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
                   AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.slice_key('ctx25',q,
                    CASE WHEN item.nullable THEN 'STRING' ELSE 'STRING NOT NULL' END),q;
                expected := CASE WHEN item.present THEN CASE op WHEN 'LEFT' THEN 'a' ELSE 'b' END END;
                ASSERT (SELECT count(*)=src.nrows AND
                        count(*) FILTER (WHERE v IS NOT DISTINCT FROM expected)=src.nrows
                        FROM gql.request(q) t(v text)),q;
                n := n+1;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=162;
END $slice_character_choices$;

-- The material-value test for a length must not narrow the input
-- string or the nullable integer declared by CHAR_LENGTH (ID068).
DO $slice_input_types$
DECLARE
    prefix text;
    expr text;
    q text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['MATCH (:SliceRow) ','MATCH (:SliceEmpty) ','OPTIONAL MATCH (:SliceEmpty) '] LOOP
        FOREACH expr IN ARRAY ARRAY[
            'COALESCE(NULL,''x'')','UPPER(COALESCE(NULL,''x''))',
            'MIN(COALESCE(NULL,''x''))','MAX(UPPER(COALESCE(NULL,''x'')))',
            'UPPER(COALESCE(NULL,''x''))'||repeat('||''''',260),
            'UPPER(COALESCE(NULL,''x''))'||repeat('||''''',260)||'||NULLIF(''x'',''x'')',
            'MIN(NULLIF(''x'',''x''))'
        ] LOOP
            q := prefix||format('ORDER BY %1$s RETURN %1$s AS v',expr);
            ASSERT pg_temp.slice_key('ctx25',q,'STRING'),q;
            q := prefix||format('ORDER BY CHAR_LENGTH(%1$s) RETURN CHAR_LENGTH(%1$s) AS v',expr);
            ASSERT pg_temp.slice_key('ctx25',q,'INT32'),q;
        END LOOP;
    END LOOP;
END $slice_input_types$;

-- §§20.9 SR 8 c), 20.21 SR 2 and 20.24 GR 1 c)–d). A typed
-- parameter keeps its own type under an extremum. Reject a nonnumeric
-- length before reading rows, but check for a negative length only
-- when both arguments have a value.
DO $slice_extremum_parameters$
DECLARE
    saved_level constant text := current_setting('client_min_messages');
    src record;
    op text;
    item record;
    args gql.parameter[];
    null_source boolean;
    arg text;
    q text;
    expected text;
    invalid boolean;
    negative boolean;
    detail text;
    successes int := 0;
    type_errors int := 0;
    length_errors int := 0;
BEGIN
    PERFORM set_config('client_min_messages','error',true);
    FOR src IN SELECT * FROM (VALUES
        ('',1),('MATCH (:SliceRow) ',2),('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)
    ) AS inputs(prefix,nrows) LOOP
        FOREACH op IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('one',gql.pack_property_scalar(1::integer)),
                ('minus',gql.pack_property_scalar((-1)::integer)),
                ('integer',gql.pack_null_parameter('int4')),
                ('decimal',gql.pack_null_parameter('numeric',4)),
                ('boolean',gql.pack_null_parameter('boolean')),
                ('string',gql.pack_null_parameter('text'))
            ) AS parameters(tag,val) LOOP
                args := ARRAY[ROW('len',item.val)::gql.parameter];
                invalid := item.tag IN ('boolean','string');
                FOREACH null_source IN ARRAY ARRAY[false,true] LOOP
                    expected := CASE WHEN NOT null_source AND item.tag='one'
                                     THEN CASE op WHEN 'LEFT' THEN 'a' ELSE 'b' END END;
                    negative := item.tag='minus' AND NOT null_source AND src.nrows>0;
                    FOREACH arg IN ARRAY ARRAY['$len','MIN($len)','MAX($len)','+MIN($len)'] LOOP
                        q := src.prefix||format('RETURN %s(%s,%s) AS v',op,
                            CASE WHEN null_source THEN 'NULLIF(''ab'',''ab'')' ELSE '''ab''' END,arg);
                        BEGIN
                            ASSERT (SELECT count(*)=src.nrows AND
                                           count(*) FILTER (WHERE v IS NOT DISTINCT FROM expected)=src.nrows
                                    FROM gql.request(q,args) t(v text)),item.tag||' '||q;
                            ASSERT NOT invalid AND NOT negative,item.tag||' '||q;
                            successes := successes+1;
                        EXCEPTION WHEN SQLSTATE '42000' THEN
                            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                            ASSERT invalid AND SQLERRM = CASE WHEN arg='+MIN($len)'
                                        THEN 'GQL arithmetic requires numeric operands'
                                        ELSE 'GQL LEFT and RIGHT require a numeric length' END
                                AND detail='Status: error: syntax error or access rule violation',item.tag||' '||q;
                            type_errors := type_errors+1;
                        WHEN SQLSTATE '22011' THEN
                            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                            ASSERT negative AND SQLERRM='GQL substring length cannot be negative'
                                AND detail='Status: error: data exception - substring error',item.tag||' '||q;
                            length_errors := length_errors+1;
                        END;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT successes=232 AND type_errors=128 AND length_errors=24;
    PERFORM set_config('client_min_messages',saved_level,true);
END $slice_extremum_parameters$;

-- §§20.9 SR 8 c), 20.21 and 21.2 SR 67. A unit extremum alone
-- supplies no numeric type for arithmetic on untyped NULLs. Check
-- each complete sort key and result, including an empty MATCH.
DO $unit_extremum_arithmetic$
DECLARE
    saved_level constant text := current_setting('client_min_messages');
    src record;
    item record;
    stage int;
    q text;
    flags jsonb;
    got text[];
    wanted text;
    detail text;
    rejected int := 0;
    accepted int := 0;
BEGIN
    PERFORM set_config('client_min_messages','error',true);
    FOR src IN SELECT * FROM (VALUES
        ('',1),('MATCH (:SliceRow) ',2),('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)
    ) AS inputs(prefix,nrows) LOOP
        FOR item IN SELECT * FROM (VALUES
            ('-MIN(NULL)',NULL,NULL),('+MAX((NULL))',NULL,NULL),
            ('MIN(NULL)+NULL',NULL,NULL),('NULL+MAX(NULL)',NULL,NULL),
            ('MIN(NULL)*MAX(NULL)',NULL,NULL),('NULLIF(NULL,1)-MAX(NULL)',NULL,NULL),
            ('MAX(NULL)/NULL',NULL,NULL),('MAX(NULL)'||repeat('*NULL',260),NULL,NULL),
            ('-MIN(COALESCE(NULL,NULL))',NULL,NULL),('-MIN(NULLIF(NULL,1))',NULL,NULL),
            ('MIN(NULL)+1','numeric',NULL),('1+MIN(NULL)','numeric',NULL),
            ('MIN(NULL)+MAX(1)','numeric',NULL),('+MIN(NULLIF(1,1))','numeric',NULL),
            ('MAX(NULL)'||repeat('*NULL',260)||'+1','numeric',NULL),
            ('-MIN(1)','numeric','-1'),('-MAX(CAST(NULL AS INT))','integer',NULL),
            ('-COUNT(NULL)','bigint','0'),('MIN(NULL)','boolean',NULL),('MAX((NULL))','boolean',NULL)
        ) AS examples(term,carrier,answer) LOOP
            FOR stage IN 0..CASE WHEN src.prefix='' THEN 0 ELSE 2 END LOOP
                q := src.prefix||CASE stage WHEN 0 THEN 'RETURN '||item.term
                    WHEN 1 THEN 'ORDER BY '||item.term||' RETURN 1'
                    ELSE 'ORDER BY '||item.term||' RETURN '||item.term END||' AS v';
                flags := pg_temp.arm_features(q,q,1,'GA05','CAST[(]');
                ASSERT pg_temp.check_heading_flags(q,ARRAY[]::integer[],NULL,flags)
                   AND pg_temp.check_heading_flags(q,ARRAY[]::integer[],'ctx25',flags),q;
                IF item.carrier IS NULL THEN
                    BEGIN
                        PERFORM FROM gql.request(q) t(v numeric);
                        RAISE EXCEPTION 'accepted arithmetic without a numeric operand in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                            AND detail='Status: error: syntax error or access rule violation',q;
                    END;
                    rejected := rejected+1;
                ELSE
                    EXECUTE format('SELECT ARRAY(SELECT v::text FROM gql.request($1) t(v %s))',
                                   CASE WHEN stage=1 THEN 'numeric' ELSE item.carrier END)
                        INTO STRICT got USING q;
                    wanted := CASE WHEN stage=1 THEN '1' ELSE item.answer END;
                    ASSERT got IS NOT DISTINCT FROM array_fill(wanted,ARRAY[src.nrows]),q;
                    accepted := accepted+1;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT rejected=100 AND accepted=100;
    PERFORM set_config('client_min_messages',saved_level,true);
END $unit_extremum_arithmetic$;

-- A direct numeric comparison can supply a declaration through signs.
-- It does not change a CAST or a parameter's own declared type.
CREATE FUNCTION pg_temp.signed_comparison(text,text,boolean,integer) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_signed_comparison' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.signed_comparison(text,text,boolean,integer,gql.parameter[]) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_signed_comparison' LANGUAGE C STRICT;
DO $signed_comparisons$
DECLARE
    prefix text;
    item record;
    arg record;
    args gql.parameter[];
    q text;
    wanted int;
    features text[];
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOR item IN SELECT * FROM (VALUES
            ('(-NULL)=1e0','FLOAT64',true,1),
            ('CHAR_LENGTH(''x'') < -((NULL))','INT32',false,1),
            ('+(-(NULL)) = 1.2300','DECIMAL(131076,4)',true,2),
            ('(1/2) >= +NULL','DECIMAL(132072,1000)',false,1),
            ('-NULL = NULLIF(1e0,1e0)','FLOAT64',true,1),
            ('COALESCE(NULL,1/2) = -(+NULL)','DECIMAL(132072,1000)',false,2),
            ('1e0 = -CAST(NULL AS INT32)','INT32',false,1),
            ('-CAST(NULL AS DECIMAL(9,4)) = 1e0','DECIMAL(9,4)',true,1),
            ('NULLIF(1e0,-NULL)','FLOAT64',false,1),
            ('CASE 1e0 WHEN = -(+NULL) THEN TRUE ELSE FALSE END','FLOAT64',false,2)
        ) cases(e,decl,lhs,signs) LOOP
            q := prefix||'RETURN '||item.e||' AS v';
            features := CASE WHEN item.e LIKE '%1.2300%' THEN ARRAY['GL04']
                             WHEN item.e LIKE '%INT32%' THEN ARRAY['GA05','GV07']
                             WHEN item.e LIKE '%CAST%' THEN ARRAY['GA05','GV17','GV09']
                             ELSE ARRAY[]::text[] END;
            ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=features
                AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=features,q;
            ASSERT pg_temp.signed_comparison(q,item.decl,item.lhs,item.signs),q;
            IF item.e LIKE 'NULLIF%' THEN
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v=1)=wanted
                        FROM gql.request(q) t(v float8)),q;
            ELSIF item.e LIKE 'CASE%' THEN
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS FALSE)=wanted
                        FROM gql.request(q) t(v boolean)),q;
            ELSE
                ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
            END IF;
        END LOOP;
        FOR arg IN SELECT * FROM (VALUES
            (gql.pack_null_parameter('int4'),'INT32'),
            (gql.pack_null_parameter('numeric',4),'DECIMAL(131076,4)'),
            (gql.pack_null_parameter('float8'),'FLOAT64')
        ) params(p,decl) LOOP
            args := ARRAY[ROW('p',arg.p)::gql.parameter];
            FOREACH q IN ARRAY ARRAY[prefix||'RETURN -NULL = $p AS v',
                                     prefix||'RETURN -$p = 1e0 AS v'] LOOP
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.signed_comparison(q,arg.decl,true,1,args),q;
                ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q,args) t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $signed_comparisons$;
DROP FUNCTION pg_temp.signed_comparison(text,text,boolean,integer);
DROP FUNCTION pg_temp.signed_comparison(text,text,boolean,integer,gql.parameter[]);

-- Inspect one shared selector and every signed WHEN operand before
-- SQL coercion, including comma alternatives and unreachable arms.
CREATE FUNCTION pg_temp.shared_when(text,text,integer,integer) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_shared_when_signs' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.shared_when(text,text,integer,integer,gql.parameter[]) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_shared_when_signs' LANGUAGE C STRICT;
DO $shared_when_signs$
DECLARE
    prefix text;
    peer record;
    item record;
    arg record;
    args gql.parameter[];
    q text;
    wanted int;
    detail text;
    body text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOR peer IN SELECT * FROM (VALUES
            ('1e0','FLOAT64'),
            ('1/2','DECIMAL(132072,1000)'),
            ('CHAR_LENGTH(NULL)','INT32'),
            ('NULLIF(1,1)','DECIMAL(131072,0)')
        ) cases(e,decl) LOOP
            FOR item IN SELECT * FROM (VALUES
                ('= (-NULL) THEN TRUE WHEN = (%1$s)',1,1,false),
                ('= (%1$s) THEN TRUE WHEN = +(-(NULL))',1,2,false),
                ('= (-NULL), = (%1$s)',1,1,false),
                ('= (%1$s), = +(-(NULL))',1,2,false),
                ('= (NULL+NULL), = (%1$s)',0,0,false),
                ('= (NULL+NULL), = -NULL THEN TRUE WHEN = (%1$s)',1,1,false),
                ('= -NULL, = (NULL+NULL) THEN TRUE WHEN = (%1$s)',1,1,false),
                ('IS NULL THEN TRUE WHEN = -NULL, = (NULL) THEN FALSE WHEN = (%1$s)',1,1,true),
                ('= (%1$s), = -NULL THEN TRUE WHEN = (%1$s), = +(-(NULL)), = (NULL)',2,3,false)
            ) forms(pattern,operands,signs,hit) LOOP
                q := prefix||'RETURN CASE NULL WHEN '||format(item.pattern,peer.e)||' THEN TRUE ELSE FALSE END AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.shared_when(q,peer.decl,item.operands,item.signs),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v=item.hit)=wanted
                        FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
        -- Current controls for unresolved mixed declarations. No
        -- shared annotation is justified by the first or last peer.
        FOREACH body IN ARRAY ARRAY[
            '1, = -NULL, 1e0', '1e0, = -NULL, 1', '1, = (1/2), = -NULL',
            'TRUE, ''x'', = -NULL, 1', '1, = -NULL, ''x'', TRUE'
        ] LOOP
            q := prefix||'RETURN CASE NULL WHEN '||body||' THEN TRUE ELSE FALSE END AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT pg_temp.shared_when(q,'',1,1),q;
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS FALSE)=wanted
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
        -- A typed NULL supplies or preserves its own declaration.
        FOREACH body IN ARRAY ARRAY[
            'NULL WHEN = -NULL THEN TRUE WHEN CAST(NULL AS INT32)',
            'NULL WHEN = -CAST(NULL AS INT32) THEN TRUE WHEN = (NULL)',
            'CAST(NULL AS INT32) WHEN = -NULL THEN TRUE WHEN = (NULL)'
        ] LOOP
            q := prefix||'RETURN CASE '||body||' THEN TRUE ELSE FALSE END AS v';
            ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GA05','GV07']
                AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=ARRAY['GA05','GV07'],q;
            ASSERT pg_temp.shared_when(q,'INT32',1,1),q;
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS FALSE)=wanted
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
        FOR arg IN SELECT * FROM (VALUES
            (gql.pack_null_parameter('int4'),'INT32'),
            (gql.pack_null_parameter('numeric',4),'DECIMAL(131076,4)'),
            (gql.pack_null_parameter('float8'),'FLOAT64')
        ) cases(p,decl) LOOP
            args := ARRAY[ROW('p',arg.p)::gql.parameter];
            FOR item IN SELECT * FROM (VALUES
                ('NULL WHEN = -NULL THEN TRUE WHEN $p',1),
                ('NULL WHEN $p, = +(-(NULL))',2),
                ('NULL WHEN = -$p, = (NULL)',1),
                ('$p WHEN = -NULL, = (NULL)',1)
            ) forms(pattern,signs) LOOP
                q := prefix||'RETURN CASE '||item.pattern||' THEN TRUE ELSE FALSE END AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.shared_when(q,arg.decl,1,item.signs,args),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS FALSE)=wanted
                        FROM gql.request(q,args) t(v boolean)),q;
            END LOOP;
        END LOOP;
        FOREACH body IN ARRAY ARRAY[
            '= -NULL THEN TRUE WHEN TRUE', '''x'', = +(-(NULL))',
            'IS NULL THEN TRUE WHEN = (-NULL) THEN FALSE WHEN ''x''',
            'TRUE, ''x'', = -NULL', '= -NULL, ''x'', TRUE',
            'TRUE THEN TRUE WHEN = (NULL+NULL)',
            'TRUE THEN TRUE WHEN = NULLIF(NULL,1e0) THEN TRUE WHEN = -NULL'
        ] LOOP
            q := prefix||'RETURN CASE NULL WHEN '||body||' THEN TRUE ELSE FALSE END AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted arithmetic with only nonnumeric peers in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                    AND detail='Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
    END LOOP;
END $shared_when_signs$;
DROP FUNCTION pg_temp.shared_when(text,text,integer,integer);
DROP FUNCTION pg_temp.shared_when(text,text,integer,integer,gql.parameter[]);

-- §20.7 GR 2 and §22.19 SR 4 d). Inspect both the SQL-independent
-- result descriptor and the selected value, including an empty MATCH.
CREATE FUNCTION pg_temp.bound_choice(text,gql.parameter[],text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_bound_choice' LANGUAGE C STRICT;
DO $bound_numeric_choice$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('i',gql.pack_property_scalar(7::integer))::gql.parameter,
        ROW('x',gql.pack_exact_scalar(9007199254740993.2000))::gql.parameter,
        ROW('u',gql.pack_null_parameter('numeric',4))::gql.parameter,
        ROW('w',gql.pack_null_parameter('float8'))::gql.parameter,
        ROW('z',gql.pack_property_scalar('-0'::float8))::gql.parameter];
    prefix text;
    wanted int;
    item record;
    q text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOR item IN SELECT * FROM (VALUES
            ('CASE WHEN TRUE THEN $i ELSE $x END',4,false,7),
            ('CASE 1 WHEN 2 THEN $x ELSE $i END',4,false,7),
            ('CASE WHEN TRUE THEN $u WHEN TRUE THEN 1/0 ELSE $x END',1000,true,NULL),
            ('CASE 1 WHEN 1 THEN $u WHEN 1 THEN $x END',4,true,NULL),
            ('CASE WHEN UNKNOWN THEN $x END',4,true,NULL),
            ('CASE 1 WHEN 2 THEN $x END',4,true,NULL),
            ('COALESCE($u,$i)',4,true,7),
            ('COALESCE($x,$u,1/0)',1000,true,9007199254740993.2),
            ('COALESCE(NULLIF($i,$i),$x)',4,true,9007199254740993.2),
            ('NULLIF($x,1/2)',4,true,9007199254740993.2),
            ('NULLIF($x,$w)',4,true,9007199254740993.2)
        ) AS t(expr,places,nullable,result) LOOP
            q := prefix||'RETURN '||item.expr||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT pg_temp.bound_choice(q,args,format('DECIMAL(%s,%s)',131072+item.places,item.places),item.nullable),q;
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.result
                    AND (v IS NULL OR scale(v)=item.places))=wanted FROM gql.request(q,args) t(v numeric)),q;
        END LOOP;
        FOR item IN SELECT * FROM (VALUES
            ('CASE WHEN TRUE THEN $x ELSE $z END',false,'4340000000000001'),
            ('CASE 1 WHEN 2 THEN $w ELSE $x END',true,'4340000000000001'),
            ('CASE 1 WHEN 1 THEN $w WHEN 1 THEN $x ELSE $z END',true,NULL),
            ('COALESCE($z,$x)',false,'8000000000000000'),
            ('COALESCE($u,$x,$w)',true,'4340000000000001'),
            ('NULLIF($z,$x)',true,'8000000000000000')
        ) AS t(expr,nullable,bits) LOOP
            q := prefix||'RETURN '||item.expr||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT pg_temp.bound_choice(q,args,'FLOAT64',item.nullable),q;
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE encode(float8send(v),'hex')
                    IS NOT DISTINCT FROM item.bits)=wanted FROM gql.request(q,args) t(v float8)),q;
        END LOOP;
    END LOOP;
END $bound_numeric_choice$;

-- Exact results can feed another operation without fitting in an SQL
-- numeric. Keep the chosen arm exact up to the actual destination.
DO $wide_choice_conversion$
DECLARE
    args constant gql.parameter[] := ARRAY[ROW('x',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter];
    prefix text;
    wanted int;
    item record;
    p text;
    q text;
    detail text;
    choice text;
    places int;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOREACH places IN ARRAY ARRAY[16000,17000,17383] LOOP
            p := CASE WHEN places=17383 THEN '($x*(1/2))'
                      ELSE '((1/3)'||repeat('*(1/3)',places/1000-1)||')' END;
            FOR item IN SELECT * FROM (VALUES
                ('(CASE 1 WHEN 1 THEN %1$s ELSE %1$s END)=%1$s',true),
                ('(CASE 1 WHEN 1 THEN %1$s END)>0',true),
                ('(CASE 1 WHEN 1 THEN %1$s WHEN 1 THEN 1/0 ELSE 0 END)>0',true),
                ('(CASE 1 WHEN 2 THEN 1/0 ELSE %1$s END)>0',true),
                ('(CASE WHEN FALSE THEN 1/0 ELSE %1$s END)>0',true),
                ('(CASE WHEN TRUE THEN %1$s ELSE 0 END)>0',true),
                ('(CASE 1 WHEN 1 THEN NULL WHEN 1 THEN %1$s END)>0',NULL),
                ('COALESCE(%1$s,0)>0',true),
                ('(CASE 1 WHEN 1 THEN %1$s ELSE 0 END)/%1$s=1',true),
                ('(CASE 1 WHEN 1 THEN %1$s ELSE 0 END)-%1$s=0',true),
                ('(CASE 1 WHEN 1 THEN %1$s ELSE 0 END) IS NULL',false),
                ('COUNT(CASE 1 WHEN 1 THEN %1$s ELSE 0 END)=1',true),
                ('MIN(CASE 1 WHEN 1 THEN %1$s ELSE 0 END)>0',true),
                ('MAX(CASE 1 WHEN 1 THEN %1$s ELSE %1$s END)>0',true),
                ('SUM(CASE 1 WHEN 1 THEN %1$s ELSE 0 END)>0',true),
                -- A digit beyond the SQL scale limit can decide a binary64 tie.
                ('(CASE WHEN TRUE THEN (9007199254740993+%1$s) ELSE 0e0 END)=9007199254740994e0',true),
                ('(CASE 1 WHEN 1 THEN (9007199254740993-%1$s) ELSE 0e0 END)=9007199254740992e0',true),
                ('COALESCE(0,%1$s)>0',false),
                ('COALESCE(NULLIF(%1$s,%1$s),%1$s,0)>0',true),
                ('(CASE 1 WHEN 2 THEN %1$s ELSE 1e0 END)=1e0',true)
            ) AS t(expr,result) LOOP
                q := prefix||'RETURN '||format(item.expr,p)||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.result)=wanted
                        FROM gql.request(q,args) t(v boolean)),q;
            END LOOP;
            FOREACH choice IN ARRAY ARRAY['CASE 1 WHEN 2 THEN %s ELSE 7 END',
                                           'CASE WHEN TRUE THEN 7 ELSE %s END','COALESCE(7,%s)',
                                           'COALESCE(NULLIF(7,%1$s),%1$s)'] LOOP
                q := prefix||'RETURN '||format(choice,p)||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.bound_choice(q,args,format('DECIMAL(%s,%s)',131072+places,places),true),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER
                        (WHERE v=7 AND scale(v)=least(places,16383))=wanted FROM gql.request(q,args) t(v numeric)),q;
            END LOOP;
            FOREACH choice IN ARRAY ARRAY['CASE 1 WHEN 1 THEN %s ELSE 1e0 END',
                                          'CASE WHEN FALSE THEN 1e0 ELSE %s END','COALESCE(%s,1e0)'] LOOP
                q := prefix||'RETURN '||format(choice,p)||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.bound_choice(q,args,'FLOAT64',true),q;
                BEGIN
                    ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v=1::float8/
                        CASE places WHEN 16000 THEN 43046721 ELSE 129140163 END)=wanted
                            FROM gql.request(q,args) t(v float8)),q;
                    ASSERT wanted=0 OR places<>17383,q;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT places=17383 AND wanted>0 AND SQLERRM='double precision out of range'
                        AND detail='Status: error: data exception - numeric value out of range',q;
                END;
            END LOOP;
            q := prefix||'RETURN CASE 1 WHEN 1 THEN '||p||' ELSE 0 END AS v';
            ASSERT pg_temp.bound_choice(q,args,format('DECIMAL(%s,%s)',131072+places,places),true),q;
            BEGIN
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v>0 AND scale(v)=16000)=wanted
                        FROM gql.request(q,args) t(v numeric)),q;
                ASSERT wanted=0 OR places=16000,q;
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT places>16000 AND wanted>0 AND SQLERRM='GQL exact arithmetic exceeds the supported result precision'
                    AND detail='Status: error: data exception - numeric value out of range',q;
            END;
        END LOOP;
    END LOOP;
END $wide_choice_conversion$;

-- §§20.7, 20.9 and 19.3. NULLIF and its searched CASE expansion
-- must preserve a wide exact argument through SUM and its comparison.
DO $nullif_sum$
DECLARE
    tiny constant gql.parameter[] := ARRAY[ROW('x',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter];
    saved_level constant text := current_setting('client_min_messages');
    args gql.parameter[];
    prefix text;
    wanted int;
    w text;
    form text;
    item record;
    q text;
    detail text;
    comparisons int := 0;
    destinations int := 0;
    divisions int := 0;
BEGIN
    -- Equal operands yield a NULL eliminated by SUM.
    PERFORM set_config('client_min_messages','error',true);
    FOREACH w IN ARRAY ARRAY['($x*(1/2))','((1/3)'||repeat('*(1/3)',16)||')'] LOOP
        args := CASE WHEN w LIKE '%$x%' THEN tiny ELSE ARRAY[]::gql.parameter[] END;
        FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
            wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
            FOREACH form IN ARRAY ARRAY['','ALL '] LOOP
                FOR item IN SELECT * FROM (VALUES
                    ('SUM(%2$sNULLIF(%1$s,0))>0',true),
                    ('SUM(%2$sCASE WHEN %1$s=0 THEN NULL ELSE %1$s END)>0',true),
                    ('0<SUM(%2$sNULLIF(%1$s,0))',true),
                    ('0<SUM(%2$sCASE WHEN %1$s=0 THEN NULL ELSE %1$s END)',true),
                    ('SUM(%2$sNULLIF(%1$s,NULL))>0',true),
                    ('SUM(%2$sCASE WHEN %1$s=NULL THEN NULL ELSE %1$s END)>0',true),
                    ('SUM(%2$sNULLIF(%1$s,%1$s))>0',NULL),
                    ('SUM(%2$sCASE WHEN %1$s=%1$s THEN NULL ELSE %1$s END)>0',NULL),
                    ('SUM(%2$sNULLIF(%1$s,0))=%1$s',true),
                    ('SUM(%2$sNULLIF(%1$s,0))=NULL',NULL),
                    ('SUM(%2$sNULLIF(%1$s,0))<0',false)
                ) t(expr,result) LOOP
                    q := prefix||'RETURN '||format(item.expr,w,form)||' AS v';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.result)=wanted
                            FROM gql.request(q,args) t(v boolean)),q;
                    comparisons := comparisons+1;
                END LOOP;

                -- Publishing this exact value to SQL numeric still overflows.
                q := prefix||'RETURN SUM('||form||'NULLIF('||w||',0)) AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                BEGIN
                    ASSERT (SELECT count(*)=0 FROM gql.request(q,args) t(v numeric)),q;
                    ASSERT wanted=0,q;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT wanted>0 AND SQLERRM='GQL exact arithmetic exceeds the supported result precision'
                        AND detail='Status: error: data exception - numeric value out of range',q;
                END;
                destinations := destinations+1;

                -- The second operand is evaluated when a row reaches NULLIF.
                q := prefix||'RETURN SUM('||form||'NULLIF('||w||',1/0))>0 AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                BEGIN
                    ASSERT (SELECT count(*)=0 FROM gql.request(q,args) t(v boolean)),q;
                    ASSERT wanted=0,q;
                EXCEPTION WHEN division_by_zero THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT wanted>0 AND detail='Status: error: data exception - division by zero',q;
                END;
                divisions := divisions+1;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM set_config('client_min_messages',saved_level,true);
    ASSERT comparisons=132,comparisons;
    ASSERT destinations=12,destinations;
    ASSERT divisions=12,divisions;
END $nullif_sum$;

-- §§20.9 and 20.21. Keep each exact value through arithmetic on a
-- single-row aggregate. Even adding one must preserve a positive tail.
DO $unit_math$
DECLARE
    tiny constant gql.parameter[] := ARRAY[ROW('x',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter];
    ties constant gql.parameter[] := tiny||ARRAY[ROW('q',gql.pack_exact_scalar(1e-1000::numeric))::gql.parameter];
    args gql.parameter[];
    w text;
    prefix text;
    wanted int;
    item record;
    q text;
    saved_level text := current_setting('client_min_messages');
    detail text;
    n int := 0;
BEGIN
    PERFORM set_config('client_min_messages','error',true);
    FOREACH w IN ARRAY ARRAY['($x*(1/2))','((1/3)'||repeat('*(1/3)',16)||')'] LOOP
        args := CASE WHEN w LIKE '%$x%' THEN tiny ELSE ARRAY[]::gql.parameter[] END;
        FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
            wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
            FOR item IN SELECT * FROM (VALUES
                ('%1$s>0',true),
                ('SUM(%1$s)>0',true),
                ('%1$s+1>1',true),
                ('+SUM(%1$s)>0',true),
                ('-SUM(%1$s)<0',true),
                ('+SUM(NULLIF(%1$s,0))>0',true),
                ('-SUM(NULLIF(%1$s,0))<0',true),
                ('SUM(NULLIF(%1$s,0))+0>0',true),
                ('0+SUM(NULLIF(%1$s,0))>0',true),
                ('SUM(NULLIF(%1$s,0))-0>0',true),
                ('0-SUM(NULLIF(%1$s,0))<0',true),
                ('SUM(NULLIF(%1$s,0))*1>0',true),
                ('1*SUM(NULLIF(%1$s,0))>0',true),
                ('SUM(NULLIF(%1$s,0))+1>1',true),
                ('SUM(NULLIF(%1$s,0))*0=0',true),
                ('SUM(NULLIF(%1$s,0))+NULL>0',NULL),
                ('NULL*SUM(NULLIF(%1$s,0))>0',NULL),
                ('0<SUM(CASE WHEN %1$s=0 THEN NULL ELSE %1$s END)+0',true),
                ('SUM(CASE WHEN %1$s=0 THEN NULL ELSE %1$s END)+1>1',true),
                ('-SUM(COALESCE(%1$s,NULL))<0',true),
                ('SUM(COALESCE(%1$s,NULL))*1>0',true),
                ('+MIN(NULLIF(%1$s,0))>0',true),
                ('MIN(NULLIF(%1$s,0))+1>1',true),
                ('-MAX(NULLIF(%1$s,0))<0',true),
                ('1*MAX(NULLIF(%1$s,0))>0',true),
                ('1/SUM(NULLIF(%1$s,0))>1',true),
                ('SUM(NULLIF(%1$s,0))/NULL>0',NULL),
                ('NULL/MAX(NULLIF(%1$s,0))>0',NULL),
                ('SUM(NULLIF(%1$s,0))-MAX(NULLIF(%1$s,0))=0',true),
                ('MAX(NULLIF(%1$s,0))/MIN(NULLIF(%1$s,0))=1',true),
                ('SUM(NULLIF(%1$s,0))*MAX(NULLIF(%1$s,%1$s))>0',NULL),
                ('MIN(NULLIF(%1$s,0))+0=MAX(NULLIF(%1$s,0))+0',true)
            ) t(expr,result) LOOP
                q := prefix||'RETURN '||format(item.expr,w)||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.result)=wanted
                        FROM gql.request(q,args) t(v boolean)),q;
                n := n+1;
            END LOOP;

            -- ID067 and IA011. Dividing a nonzero value by two can
            -- round away every significant digit at scale 1000.
            q := prefix||'RETURN SUM(NULLIF('||w||',0))/2>0 AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v)=wanted
                        FROM gql.request(q,args) t(v boolean)),q;
                ASSERT wanted=0 OR w NOT LIKE '%$x%',q;
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT wanted>0 AND w LIKE '%$x%' AND detail='Status: error: data exception - numeric value out of range',q;
            END;
            q := prefix||'RETURN MIN(NULLIF('||w||',0))/0>0 AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                ASSERT (SELECT count(*)=0 FROM gql.request(q,args) t(v boolean)),q;
                ASSERT wanted=0,q;
            EXCEPTION WHEN division_by_zero THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT wanted>0 AND detail='Status: error: data exception - division by zero',q;
            END;
            n := n+2;
        END LOOP;
    END LOOP;
    -- At scale 1000 a tail smaller than SQL numeric can hold still
    -- separates the results on either side of the 1.5-unit tie.
    FOR item IN SELECT * FROM (VALUES
        ('(($q*3)-($x*(1/2)))','$q'),
        ('(($q*3)+($x*0*(1/2)))','$q*2'),
        ('(($q*3)+($x*(1/2)))','$q*2')
    ) t(wide,rounded) LOOP
        q := format('RETURN SUM(NULLIF(%s,0))/2=%s AS v',item.wide,item.rounded);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
        ASSERT (SELECT count(*)=1 AND bool_and(v IS TRUE) FROM gql.request(q,ties) t(v boolean)),q;
        n := n+1;
    END LOOP;
    PERFORM set_config('client_min_messages',saved_level,true);
    ASSERT n=207,n;
END $unit_math$;

-- §§19.4 and 20.9. Evaluate the child projection on each reached
-- binding. Its value does not decide whether the result is empty.
SAVEPOINT nested_reductions;
DO $nested_reductions$
DECLARE
    tiny constant gql.parameter[] := ARRAY[ROW('x',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter];
    parent constant text := 'MATCH (n:WideParent) OPTIONAL MATCH (n)-[e:WideLink]->(b) RETURN ';
    args gql.parameter[];
    saved_level text := current_setting('client_min_messages');
    w text;
    fn text;
    a text;
    item record;
    child text;
    q text;
    detail text;
    n int := 0;
BEGIN
    PERFORM set_config('client_min_messages','error',true);
    PERFORM gql.request('INSERT (:WideParent)-[:WideLink]->(:WideParent)');
    FOREACH w IN ARRAY ARRAY['($x*(1/2))','((1/3)'||repeat('*(1/3)',16)||')'] LOOP
        args := CASE WHEN w LIKE '%$x%' THEN tiny ELSE ARRAY[]::gql.parameter[] END;
        FOREACH fn IN ARRAY ARRAY['MIN','MAX','SUM'] LOOP
            a := fn||'('||w||')';
            FOR item IN SELECT * FROM (VALUES
                ('%1$s>0',true),
                ('%1$s<0',false),
                ('0e0<%1$s',true),
                ('-%1$s<0',true),
                ('%1$s+1>1',true),
                ('%1$s*0=0',true),
                ('1/%1$s>0',true),
                ('%2$s(NULLIF(%3$s,0))>0',true),
                ('%2$s(NULLIF(%3$s,%3$s))>0',NULL)
            ) t(expr,result) LOOP
                child := 'RETURN '||format(item.expr,a,fn,w)||' AS z';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(child)) AND NOT EXISTS (SELECT FROM gql.flag(child,'ctx25')),child;
                ASSERT (SELECT count(*)=1 AND bool_and(v IS NOT DISTINCT FROM item.result)
                        FROM gql.request(child,args) t(v boolean)),child;
                q := 'RETURN EXISTS { '||child||' } AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=1 AND bool_and(v IS TRUE) FROM gql.request(q,args) t(v boolean)),q;
                n := n+2;
            END LOOP;
            child := 'EXISTS { MATCH (:SliceRow) RETURN '||a||'>0 AS z }';
            q := 'MATCH (:SliceRow) RETURN '||child||' AS x, '||child||' AS y';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT (SELECT count(*)=2 AND bool_and(x IS TRUE AND y IS TRUE)
                    FROM gql.request(q,args) t(x boolean,y boolean)),q;
            -- The outer guard skips the child on the null-extended row.
            child := 'EXISTS { RETURN '||fn||'(CASE WHEN e IS NULL THEN 1/0 ELSE '||w||' END)>0 AS z }';
            q := parent||'CASE WHEN e IS NOT NULL THEN '||child||' ELSE FALSE END AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[false,true] FROM gql.request(q,args) t(v boolean)),q;
            q := parent||child||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                PERFORM * FROM gql.request(q,args) t(v boolean);
                ASSERT false,q;
            EXCEPTION WHEN division_by_zero THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - division by zero',q;
            END;
            q := 'RETURN EXISTS { MATCH (:SliceEmpty) RETURN '||a||'/0>0 AS z } AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT (SELECT count(*)=1 AND bool_and(v IS FALSE) FROM gql.request(q,args) t(v boolean)),q;
            n := n+4;
        END LOOP;
    END LOOP;
    PERFORM set_config('client_min_messages',saved_level,true);
    ASSERT n=132,n;
END $nested_reductions$;
ROLLBACK TO nested_reductions;

-- §§20.7, 20.9 and 20.21. Half the smallest positive SQL numeric
-- survives inside a comparison. The aggregate still sees one value per row.
DO $product_choices$
DECLARE
    tiny constant gql.parameter[] := ARRAY[ROW('x',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter];
    w constant text := '($x*(1/2))';
    thirds constant text := '((1/3)'||repeat('*(1/3)',16)||')';
    args gql.parameter[];
    p boolean;
    fn text;
    item record;
    q text;
    detail text;
    saved_level text := current_setting('client_min_messages');
    n int := 0;
BEGIN
    PERFORM set_config('client_min_messages','error',true);
    FOREACH p IN ARRAY ARRAY[true,false] LOOP
        args := tiny||ARRAY[ROW('p',gql.pack_property_scalar(p))::gql.parameter];
        FOREACH fn IN ARRAY ARRAY['SUM','MIN','MAX'] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('%1$s(%2$s*(CASE WHEN $p THEN 1 ELSE 2 END))=$x',NOT p),
                ('%1$s((CASE $p WHEN TRUE THEN 2 ELSE 1 END)*%2$s)=$x',p),
                ('%1$s(%2$s*CHAR_LENGTH(CASE WHEN $p THEN ''a'' ELSE ''aa'' END))=$x',NOT p),
                ('%1$s(CHAR_LENGTH(CASE WHEN $p THEN '''' ELSE ''a'' END)*%2$s)=0',p),
                ('%1$s(%2$s*COALESCE(1,1/0))>0',true),
                ('%1$s(NULLIF(1,2)*%2$s)>0',true),
                ('%1$s(%2$s*NULLIF(1,1))>0',NULL),
                ('%1$s(%3$s*(CASE WHEN $p THEN 1 ELSE 2 END))>0',true),
                ('0<%1$s(%2$s)+0+0',true),
                ('%1$s(%2$s)+1-1+2>2',true),
                ('%1$s(%2$s)+1-1+NULL>0',NULL),
                ('%1$s(%2$s*(CASE WHEN $p THEN 1 ELSE 2 END))+1-1=$x',NOT p),
                ('%1$s(ALL %2$s*(CASE WHEN $p THEN NULL ELSE 2 END))+0+0>0',CASE WHEN NOT p THEN true END),
                ('%1$s(DISTINCT %2$s*CHAR_LENGTH(CASE WHEN $p THEN ''a'' ELSE NULL END))+1-1>0',CASE WHEN p THEN true END),
                ('EXISTS { MATCH (:SliceRow) RETURN %1$s(%2$s*(CASE WHEN $p THEN NULL ELSE 1 END))+1-1>0 AS z }',true),
                ('EXISTS { MATCH (:SliceEmpty) RETURN %1$s(%2$s*(CASE WHEN $p THEN 1 ELSE 1/0 END))>0 AS z }',false)
            ) t(expr,result) LOOP
                q := 'RETURN '||format(item.expr,fn,w,thirds)||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=1 AND bool_and(v IS NOT DISTINCT FROM item.result)
                        FROM gql.request(q,args) t(v boolean)),q;
                n := n+1;
            END LOOP;
            q := format('RETURN %s(%s*(CASE WHEN $p THEN 1 ELSE 2 END)) AS v',fn,w);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                ASSERT (SELECT count(*)=1 AND bool_and(v IS NOT DISTINCT FROM 1e-16383::numeric)
                        FROM gql.request(q,args) t(v numeric)),q;
                ASSERT NOT p,q;
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT p AND detail='Status: error: data exception - numeric value out of range',q;
            END;
            q := format('RETURN %s(%s*(CASE WHEN $p THEN 1 ELSE 1/0 END))+1-1>0 AS v',fn,w);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                ASSERT (SELECT count(*)=1 AND bool_and(v IS TRUE) FROM gql.request(q,args) t(v boolean)),q;
                ASSERT p,q;
            EXCEPTION WHEN division_by_zero THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT NOT p AND detail='Status: error: data exception - division by zero',q;
            END;
            n := n+2;
        END LOOP;
    END LOOP;
    PERFORM set_config('client_min_messages',saved_level,true);
    ASSERT n=108,n;
END $product_choices$;

-- §19.3 GR 3 a). Compare the numerical values before rounding either
-- one. At 1 the two exact neighbours below would both round to 1e0.
DO $wide_comparison_peers$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('x',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter,
        ROW('z',gql.pack_property_scalar('-0'::float8))::gql.parameter,
        ROW('u',gql.pack_null_parameter('float8'))::gql.parameter];
    prefix text;
    wanted int;
    p text;
    item record;
    q text;
    detail text;
    expr text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOREACH p IN ARRAY ARRAY['((1/3)'||repeat('*(1/3)',16)||')','($x*(1/2))'] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('(1+%1$s)<>1e0',true), ('1e0=(1-%1$s)',false),
                ('(1+%1$s)<=1e0',false), ('1e0<=(1+%1$s)',true),
                ('(1-%1$s)>=1e0',false), ('1e0>=(1-%1$s)',true),
                ('(-%1$s)<$z',true), ('(%1$s-%1$s)=$z',true),
                ('(CASE 1 WHEN 1 THEN %1$s ELSE 0 END)>$z',true),
                ('0e0<COALESCE(%1$s,1)',true),
                ('(CASE WHEN FALSE THEN %1$s END)>0e0',NULL),
                ('$u=%1$s',NULL), ('%1$s<$u',NULL),
                ('NULLIF((1+%1$s),1e0)>1e0',true),
                ('NULLIF(1e0,(1+%1$s)) IS NULL',false),
                ('NULLIF((%1$s-%1$s),$z) IS NULL',true),
                ('CASE 1e0 WHEN < (1+%1$s) THEN TRUE ELSE FALSE END',true),
                ('CASE 0 WHEN = %1$s THEN FALSE ELSE TRUE END',true),
                ('CASE COALESCE(%1$s,0) WHEN IS NULL THEN FALSE WHEN $z, > 0 THEN TRUE ELSE FALSE END',true),
                ('CASE NULLIF(%1$s,%1$s) WHEN IS NULL THEN TRUE WHEN 0e0 THEN FALSE ELSE FALSE END',true),
                ('CASE NULLIF(%1$s,0) WHEN = %1$s THEN %1$s ELSE 0 END>0e0',true),
                ('CASE NULLIF(%1$s,0) WHEN $u THEN FALSE WHEN = %1$s THEN TRUE END',true),
                ('MIN(CASE 1 WHEN 1 THEN %1$s ELSE 0 END)>0e0',true),
                ('MAX(%1$s)<1e0',true), ('SUM(%1$s)>$z',true)
            ) AS t(pattern,result) LOOP
                q := prefix||'RETURN '||format(item.pattern,p)||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.result)=wanted
                        FROM gql.request(q,args) t(v boolean)),q;
            END LOOP;
            FOREACH expr IN ARRAY ARRAY['$u>(%1$s+1/0)','NULLIF(%1$s,1e0/0e0)>0e0',
                                        '(CASE WHEN FALSE THEN %1$s END)=(1e0/0e0)'] LOOP
                q := prefix||'RETURN '||format(expr,p)||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                BEGIN
                    PERFORM FROM gql.request(q,args) t(v boolean);
                    ASSERT wanted=0,q;
                EXCEPTION WHEN division_by_zero THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT wanted>0 AND detail='Status: error: data exception - division by zero',q;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
END $wide_comparison_peers$;

-- §20.21 GR 1, 4 and 6. Arithmetic checks the exact magnitude before
-- rounding. A digit beyond the SQL scale can decide a binary64 tie.
DO $wide_mixed_arithmetic$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('x',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter,
        ROW('d',gql.pack_exact_scalar(power(5::numeric,53)*1e-53::numeric))::gql.parameter,
        ROW('m',gql.pack_property_scalar('5e-324'::float8))::gql.parameter,
        ROW('h',gql.pack_property_scalar('1.5e-323'::float8))::gql.parameter,
        ROW('top',gql.pack_property_scalar('1.7976931348623157e308'::float8))::gql.parameter,
        ROW('z',gql.pack_property_scalar('-0'::float8))::gql.parameter,
        ROW('u',gql.pack_null_parameter('float8'))::gql.parameter];
    p constant text := '((1/3)'||repeat('*(1/3)',16)||')';
    tiny constant text := '($x*(1/2))';
    prefix text;
    wanted int;
    item record;
    q text;
    detail text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOR item IN SELECT * FROM (VALUES
            ('%1$s+1e0','3ff0000002142185'), ('1e0+%1$s','3ff0000002142185'),
            ('(1+%1$s)-1e0','3e40a10c2bec5da9'), ('(%1$s+1e0)-1e0','3e40a10c28000000'),
            ('1e0/%1$s','419eca170c000000'), ('%1$s*1e0','3e40a10c2bec5da9'),
            ('%1$s*$u',NULL), ('$u/%1$s',NULL), ('%1$s/0e0*$u',NULL), ('(%1$s/0)+$u',NULL),
            ('%1$s*$z','8000000000000000'), ('$z/(0-%1$s)','0000000000000000'),
            ('$z-(%1$s-%1$s)','8000000000000000'),
            ('(CASE WHEN FALSE THEN %1$s END)/0e0',NULL),
            ('CASE WHEN FALSE THEN %1$s/0e0 ELSE 1e0 END','3ff0000000000000'),
            ('SUM(COALESCE(%1$s,1))+1e0','3ff0000002142185'),
            ('MAX(CASE 1 WHEN 1 THEN %1$s ELSE 1 END)+1e0','3ff0000002142185'),
            ('1e0-MIN(%1$s)','3feffffffbd7bcf5'),
            ('NULLIF(%1$s,0)*1e0','3e40a10c2bec5da9'),
            ('($d+%2$s)+1e0','3ff0000000000001'), ('(1+$d-%2$s)*1e0','3ff0000000000000'),
            ('(1+$d+%2$s)/1e0','3ff0000000000001'), ('(1+$d+%2$s-%2$s)/1e0','3ff0000000000000'),
            ('$h/(2+%2$s)','0000000000000001'), ('$h/(2-%2$s)','0000000000000002'),
            ('$h/(2+%2$s-%2$s)','0000000000000002'),
            ('$m/(1-%2$s)','0000000000000001'), ('$top/(1+%2$s)','7fefffffffffffff'),
            ('%1$s/$z','division'), ('0e0/(%1$s-%1$s)','division'),
            ('(%1$s/0)*$u','division'), ('$u*(%1$s/0e0)','division'),
            ('(1/0)*%1$s*$u','division'), ('$u+(%1$s/0)','division'),
            ('(1+%2$s)-1e0','underflow'), ('1e0-(1-%2$s)','underflow'),
            ('$m/(1+%2$s)','underflow'), ('$m*(1-%2$s)','underflow'),
            ('$top+%2$s','overflow'), ('$top/(1-%2$s)','overflow'),
            ('%2$s*1e0','underflow'), ('1e0/%2$s','overflow')
        ) AS t(pattern,result) LOOP
            q := prefix||'RETURN '||format(item.pattern,p,tiny)||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER
                        (WHERE encode(float8send(v),'hex') IS NOT DISTINCT FROM item.result)=wanted
                        FROM gql.request(q,args) t(v float8)),q;
            EXCEPTION WHEN division_by_zero THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT wanted>0 AND item.result='division' AND SQLERRM='division by zero'
                    AND detail='Status: error: data exception - division by zero',q;
            WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT wanted>0 AND item.result IN ('underflow','overflow')
                    AND SQLERRM='value out of range: '||item.result
                    AND detail='Status: error: data exception - numeric value out of range',q;
            END;
        END LOOP;
    END LOOP;
END $wide_mixed_arithmetic$;

-- §20.21. A compact instruction stream must keep the same primary
-- guards and exact intermediates as the syntax tree on the short side.
DO $mixed_replay$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('x',gql.pack_exact_scalar(9007199254740993+1e-9000::numeric))::gql.parameter,
        ROW('y',gql.pack_exact_scalar(1+1e-8000::numeric))::gql.parameter,
        ROW('m',gql.pack_property_scalar('5e-324'::float8))::gql.parameter,
        ROW('u',gql.pack_null_parameter('float8'))::gql.parameter];
    p constant text := '((1/3)'||repeat('*(1/3)',16)||')';
    prefix text;
    wanted int;
    n int;
    item record;
    q text;
    detail text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOREACH n IN ARRAY ARRAY[219,220,221,520] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('%1$s%2$s+1e0','3ff0000002142185'),
                ('%1$s%2$s/0e0','division'),
                ('%1$s%2$s*$u',NULL), ('%1$s%2$s*1e0','3e40a10c2bec5da9'),
                ('%1$s%3$s+1e0','3ff0000002142185'),
                ('(%1$s%3$s)/0e0','division'),
                ('%1$s+1e0%3$s','3ff0000002142185'),
                ('%1$s*$u%2$s',NULL), ('%1$s/0e0%3$s','division'),
                ('%1$s%2$s/0*$u',NULL), ('(%1$s%2$s/0)*$u','division'),
                ('%1$s%2$s/1e0','3e40a10c2bec5da9'),
                ('%1$s%2$s/0e0*$u',NULL), ('%1$s%2$s*0e0','0000000000000000'),
                ('%1$s%2$s*$m','underflow'), ('(%1$s%3$s)*1e0','3e40a10c2bec5da9'),
                ('%1$s%4$s/1e0',encode(float8send(power(2::float8,n)/129140163),'hex')),
                ('%1$s%4$s*0e0','0000000000000000'),
                ('(%1$s%5$s)/0e0','division'),
                ('%1$s%4$s*$u',NULL),
                ('$x%6$s*$y*3e0%6$s/7*11','4362db6db6db6db8'),
                ('1+$x*$y/0e0%3$s','division'),
                ('1+$x*$y*0e0%3$s','3ff0000000000000'),
                ('%1$s+9007199254740992e0%7$s-9007199254740992e0','0000000000000000'),
                ('(%1$s%7$s)+9007199254740992e0-9007199254740992e0',
                    encode(float8send((n+n%2)::float8),'hex')),
                ('$u+%1$s%2$s/0e0','division'), ('%1$s%2$s/0e0+$u',NULL),
                ('-%1$s%2$s*1e0','be40a10c2bec5da9'),
                ('%1$s%3$s+COALESCE(0,1)+1e0','3ff0000002142185'),
                ('%1$s%3$s+CASE WHEN TRUE THEN 0 ELSE 1 END+1e0','3ff0000002142185'),
                ('%1$s%3$s+1e0+NULLIF(0,1)','3ff0000002142185'),
                ('(%1$s%3$s+COALESCE(0,1))*$m','underflow'),
                ('(%1$s%3$s+NULLIF(0,1))/0e0','division'),
                ('%1$s%3$s+COALESCE(0,1)+1/0+$u',NULL),
                ('%1$s%3$s+NULL+$x*$y/0e0','division'),
                ('%1$s%3$s+NULL+$x*$y*0e0',NULL),
                ('1+$x*$y/0e0%3$s+COALESCE(0,1)','division'),
                ('%1$s*1e0%3$s+COALESCE(0,1)','3e40a10c2bec5da9'),
                ('%1$s%3$s+($x*$y)*0e0','3e40a10c2bec5da9'),
                ('%1$s%3$s+($x*$y)+NULL+1e0',NULL)
            ) AS t(pattern,result) LOOP
                q := prefix||'RETURN '||format(item.pattern,p,repeat('*1',n),repeat('+0',n),
                    repeat('*2',n),repeat('+2-1',n/2)||repeat('+2',n%2),
                    repeat('*1',n/2),repeat('+1',n))||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                BEGIN
                    ASSERT (SELECT count(*)=wanted AND count(*) FILTER
                            (WHERE encode(float8send(v),'hex') IS NOT DISTINCT FROM item.result)=wanted
                            FROM gql.request(q,args) t(v float8)),q;
                EXCEPTION WHEN division_by_zero THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT wanted>0 AND item.result='division' AND SQLERRM='division by zero'
                        AND detail='Status: error: data exception - division by zero',q;
                WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT wanted>0 AND item.result='underflow' AND SQLERRM='value out of range: underflow'
                        AND detail='Status: error: data exception - numeric value out of range',q;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
END $mixed_replay$;

-- §20.7 GR 2. Equal local IDs do not make references to two graphs
-- interchangeable. Check the declared family even when no row survives.
CREATE FUNCTION pg_temp.reference_null_sites(text,text,text,integer,gql.parameter[],text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_comparison_null_sites' LANGUAGE C STRICT;
DO $bound_reference_choice$
DECLARE
    kind text;
    carrier regtype;
    a gql.property_scalar;
    b gql.property_scalar;
    args gql.parameter[];
    prefix text;
    wanted int;
    mode record;
    item record;
    q text;
    expected bytea;
    matched boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH ref_choice_a ANY CREATE GRAPH ref_choice_b ANY');
    PERFORM gql.request('USE ref_choice_a INSERT (:Src)-[:Link]->(:Dst)');
    PERFORM gql.request('USE ref_choice_b INSERT (:Src)-[:Link]->(:Dst)');
    ASSERT (SELECT l.id OPERATOR(gql.=) r.id FROM ref_choice_a.nodes l,ref_choice_b.nodes r
            WHERE 'Src'=ANY(l.labels) AND 'Src'=ANY(r.labels));
    ASSERT (SELECT l.id OPERATOR(gql.=) r.id FROM ref_choice_a.edges l,ref_choice_b.edges r);
    FOREACH kind IN ARRAY ARRAY['node','edge'] LOOP
        carrier := format('gql.%s_reference',kind)::regtype;
        IF kind='node' THEN
            SELECT gql.pack_node_reference('ref_choice_a',id) INTO STRICT a FROM ref_choice_a.nodes WHERE 'Src'=ANY(labels);
            SELECT gql.pack_node_reference('ref_choice_b',id) INTO STRICT b FROM ref_choice_b.nodes WHERE 'Src'=ANY(labels);
        ELSE
            SELECT gql.pack_edge_reference('ref_choice_a',id) INTO STRICT a FROM ref_choice_a.edges;
            SELECT gql.pack_edge_reference('ref_choice_b',id) INTO STRICT b FROM ref_choice_b.edges;
        END IF;
        ASSERT gql.property_scalar_send(a)<>gql.property_scalar_send(b);
        args := ARRAY[ROW('a',a)::gql.parameter,ROW('b',b)::gql.parameter,
                      ROW('c',gql.pack_null_parameter(carrier))::gql.parameter];
        FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
            wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
            -- §§5.3.4, 22.11 and 22.12. Inspect the whole representative.
            -- The two references have the same local ID but different owners.
            FOR item IN SELECT * FROM (VALUES
                ('$a','$a',a,a,true),('$a','$b',a,b,false),('$b','$a',b,a,false),
                ('$a','$c',a,NULL,NULL),('$c','$b',NULL,b,NULL),('$c','$c',NULL,NULL,NULL)
            ) AS t(x,y,lhs,rhs,eq) LOOP
                FOR mode IN VALUES ('ALL ',wanted),('DISTINCT ',least(wanted,1)) LOOP
                    q := prefix||'RETURN '||mode.column1||format(
                        '%1$s AS x,%2$s AS y,CASE WHEN TRUE THEN %1$s ELSE %2$s END AS z,
                         %1$s=%2$s AS eq,NULLIF(%1$s,%2$s) AS d',item.x,item.y);
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    EXECUTE format('SELECT count(*)=$3 AND count(*) FILTER (WHERE
                        gql.property_scalar_send(x) IS NOT DISTINCT FROM $4 AND
                        gql.property_scalar_send(y) IS NOT DISTINCT FROM $5 AND
                        gql.property_scalar_send(z) IS NOT DISTINCT FROM $4 AND
                        eq IS NOT DISTINCT FROM $6 AND
                        gql.property_scalar_send(d) IS NOT DISTINCT FROM CASE WHEN $6 THEN NULL ELSE $4 END)=$3
                        FROM gql.request($1,$2) t(x %1$s,y %1$s,z %1$s,eq boolean,d %1$s)',carrier)
                        INTO STRICT matched USING q,args,mode.column2,
                            gql.property_scalar_send(item.lhs),gql.property_scalar_send(item.rhs),item.eq;
                    ASSERT matched,q;
                END LOOP;
            END LOOP;
            FOR item IN SELECT * FROM (VALUES
                ('CASE WHEN TRUE THEN $a WHEN 1/0=1 THEN $b ELSE $b END',false,a),
                ('CASE WHEN TRUE THEN $c WHEN TRUE THEN $a ELSE $b END',true,NULL),
                ('CASE WHEN UNKNOWN THEN $a ELSE $b END',false,b),
                ('CASE WHEN FALSE THEN $a END',true,NULL),
                ('CASE $a WHEN $b THEN $a ELSE $b END',false,b),
                ('CASE $a WHEN $a THEN NULL WHEN $a THEN $b ELSE $a END',true,NULL),
                ('CASE $c WHEN $a THEN $b END',true,NULL),
                ('CASE 1 WHEN 1 THEN $b WHEN = (1/0) THEN $a END',true,b),
                ('COALESCE($c,$b,$a)',true,b),
                ('COALESCE($a,$b)',false,a),
                -- §20.7 SR 1,5 and §21.2 SR 67. Follow result arms
                -- through nested choices. NULLIF compares its first
                -- argument separately from its implicit ELSE.
                ('COALESCE(NULL,$a)',true,a),
                ('COALESCE(COALESCE(NULL,NULL),$a)',true,a),
                ('COALESCE($a,COALESCE((NULL),NULL,NULL))',true,a),
                ('CASE WHEN NOT COALESCE(NULL,NULL) IS NULL THEN COALESCE(NULL,NULL) ELSE $a END',true,a),
                ('COALESCE($a,CASE WHEN TRUE THEN (NULL) END)',true,a),
                ('COALESCE(CASE 1 WHEN 1 THEN (NULL) END,$a)',true,a),
                ('COALESCE(NULLIF(NULL,1),$a)',true,a),
                ('COALESCE($a,NULLIF(NULL,$a))',true,a),
                ('COALESCE(NULLIF(NULL,TRUE),$a)',true,a),
                ('COALESCE(NULLIF(COALESCE(NULL,NULL),$a),$a)',true,a),
                ('CASE WHEN NOT $a IS NULL THEN $a ELSE NULLIF(NULL,$a) END',true,a),
                ('NULLIF($a,$b)',true,a),
                ('COALESCE(NULLIF($a,$a),$b)',true,b)
            ) AS t(expr,nullable,result) LOOP
                q := prefix||'RETURN '||item.expr||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.bound_choice(q,args,upper(kind),item.nullable),q;
                expected := gql.property_scalar_send(item.result);
                EXECUTE format('SELECT count(*)=$3 AND count(*) FILTER
                    (WHERE gql.property_scalar_send(v) IS NOT DISTINCT FROM $4)=$3
                    FROM gql.request($1,$2) t(v %s)',carrier)
                    INTO STRICT matched USING q,args,wanted,expected;
                ASSERT matched,q;
            END LOOP;
            -- The outer NULL takes the reference family. The inner NULL
            -- in NULLIF's comparison has its own independent peer.
            FOR item IN SELECT * FROM (VALUES
                ('1','DECIMAL(131072,0)'),('TRUE','BOOLEAN'),('$a',upper(kind))
            ) AS controls(peer,inner_type) LOOP
                q := prefix||'RETURN COALESCE(NULLIF(NULL,'||item.peer||'),$a)=NULL AS v';
                ASSERT pg_temp.reference_null_sites('ctx25',q,upper(kind),2,args,item.inner_type),q;
                ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q,args) t(v boolean)),q;
            END LOOP;
            -- A sign or a numeric expression is not an untyped result
            -- NULL. A typed Boolean NULL also keeps its own family.
            FOREACH q IN ARRAY ARRAY['-NULL','NULL+NULL','COALESCE(-NULL,NULL)',
                                     'NULLIF(-NULL,1)','UNKNOWN','CAST(NULL AS BOOL)'] LOOP
                q := prefix||'RETURN COALESCE($a,'||q||') AS v';
                BEGIN
                    EXECUTE format('SELECT v FROM gql.request($1,$2) t(v %s)',carrier) USING q,args;
                    RAISE EXCEPTION 'unexpected reference result for %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    ASSERT SQLERRM LIKE 'GQL COALESCE result expressions have incompatible types%'
                        OR SQLERRM='GQL arithmetic requires numeric operands',q;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('DROP GRAPH ref_choice_a DROP GRAPH ref_choice_b');
END $bound_reference_choice$;
DROP FUNCTION pg_temp.reference_null_sites(text,text,text,integer,gql.parameter[],text);

-- §§5.3.4 D2, 20.7 GR 2 and 22.11–12. Compaction of repeated WHEN
-- arms must compare the actual UTF-8 values of packed parameters.
-- Check each surviving field independently of GQL equality.
DO $packed_string_pairs$
DECLARE
    pair record;
    args gql.parameter[];
    depth integer;
    prefix text;
    mode record;
    ordering text;
    q text;
    lhs bytea;
    rhs bytea;
    n integer;
    matched boolean;
BEGIN
    FOR pair IN SELECT * FROM (VALUES
        ('65cc81','c3a9','1.000','1',true),
        ('610062','610063','9007199254740993.000','9007199254740992',false),
        ('65cc810061','c3a90061','0.000','-0',true),
        ('610062','61','-0.0100','-0.01',false),
        (repeat('61',124)||'00',repeat('61',124)||'01','7.00','7',true),
        (repeat('61',125)||'00',repeat('61',125)||'01','8.00','8',true),
        ('','',NULL,'2',NULL),(NULL,'00','42.00',NULL,NULL),
        ('00',NULL,'1','2',false),(NULL,NULL,NULL,NULL,NULL)
    ) t(l,r,ex,ap,eq) LOOP
        lhs := decode(pair.l,'hex');
        rhs := decode(pair.r,'hex');
        FOREACH depth IN ARRAY ARRAY[0,520] LOOP
            args := ARRAY[
                ROW('a',coalesce(gql.pack_property_scalar(lhs),gql.pack_null_parameter('text')))::gql.parameter,
                ROW('b',coalesce(gql.pack_property_scalar(rhs),gql.pack_null_parameter('text')))::gql.parameter,
                ROW('x',coalesce(gql.pack_exact_scalar(pair.ex::numeric),gql.pack_null_parameter('numeric',4)))::gql.parameter,
                ROW('y',coalesce(gql.pack_property_scalar(pair.ap::float8),gql.pack_null_parameter('float8')))::gql.parameter];
            IF depth>0 THEN
                args := ARRAY[args[4],args[2],args[3],args[1]];
            END IF;
            FOREACH prefix IN ARRAY ARRAY['MATCH (:SliceRow) ','MATCH (:SliceEmpty) ','OPTIONAL MATCH (:SliceEmpty) '] LOOP
                n := CASE prefix WHEN 'MATCH (:SliceRow) ' THEN 2 WHEN 'MATCH (:SliceEmpty) ' THEN 0 ELSE 1 END;
                FOR mode IN VALUES ('ALL ',n),('DISTINCT ',least(n,1)) LOOP
                    FOREACH ordering IN ARRAY ARRAY['',' ORDER BY ax,byx DESC,x',' ORDER BY x DESC,y,byx,ax DESC'] LOOP
                        q := prefix||'RETURN '||mode.column1||'CASE '||repeat('WHEN FALSE THEN $b ',depth)||
                             'WHEN TRUE THEN $a ELSE $b END AS ax,$b AS byx,$x AS x,$y AS y,
                              $x=$y AS eq,$a=$b AS sem,NULLIF($x,$y) AS d,NULLIF($a,$b) AS e'||ordering;
                        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                        SELECT count(*)=mode.column2 AND count(*) FILTER (WHERE
                            (gql.unpack_property_scalar(ax)).utf8 IS NOT DISTINCT FROM lhs AND
                            (gql.unpack_property_scalar(byx)).utf8 IS NOT DISTINCT FROM rhs AND
                            x::text IS NOT DISTINCT FROM pair.ex AND
                            float8send(y) IS NOT DISTINCT FROM float8send(pair.ap::float8) AND
                            eq IS NOT DISTINCT FROM pair.eq AND sem IS NOT DISTINCT FROM (lhs=rhs) AND
                            d::text IS NOT DISTINCT FROM CASE WHEN pair.eq THEN NULL ELSE pair.ex END AND
                            (gql.unpack_property_scalar(e)).utf8 IS NOT DISTINCT FROM nullif(lhs,rhs))=mode.column2
                        INTO STRICT matched FROM gql.request(q,args)
                            t(ax gql.property_scalar,byx gql.property_scalar,x numeric,y float8,
                              eq boolean,sem boolean,d numeric,e gql.property_scalar);
                        ASSERT matched,format('unexpected field in %s with %s and %s',left(q,72),pair.l,pair.r);
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $packed_string_pairs$;

-- The last comparand changes the result if two strings that differ
-- after U+0000 were mistakenly compacted as one. Mix a literal, two
-- independently bound copies of the same value and a different value.
DO $packed_comparands$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('a',gql.pack_property_scalar(decode('610062','hex')))::gql.parameter,
        ROW('b',gql.pack_property_scalar(decode('610063','hex')))::gql.parameter,
        ROW('c',gql.pack_property_scalar(decode('610063','hex')))::gql.parameter];
    last_value text;
    q text;
    depth integer;
    ok boolean;
BEGIN
    FOREACH depth IN ARRAY ARRAY[1,260] LOOP
        FOREACH last_value IN ARRAY ARRAY['$a',$v$'a\u0000b'$v$,'$b','$c',$v$'a\u0000c'$v$] LOOP
            q := 'RETURN CASE $a '||repeat('WHEN $b THEN TRUE WHEN $c THEN TRUE ',depth)||
                 'WHEN '||last_value||' THEN TRUE ELSE FALSE END AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            SELECT v INTO STRICT ok FROM gql.request(q,args) t(v boolean);
            ASSERT ok=(last_value IN ('$a',$v$'a\u0000b'$v$)),q;
        END LOOP;
    END LOOP;
END $packed_comparands$;

-- §20.7 SR 1, 5 and §22.19 SR 4 n, 5. The type of the parameter
-- does not depend on the row. The other arm may be null-extended.
-- Test the expression site and result column before checking identity.
SAVEPOINT mixed_reference_choice;
DO $mixed_reference_choice$
DECLARE
    kind text;
    carrier regtype;
    binding text;
    actual gql.property_scalar;
    fallback gql.property_scalar;
    args gql.parameter[];
    src record;
    item record;
    projection text;
    q text;
    observed bytea[];
    expected bytea[];
BEGIN
    PERFORM gql.request('INSERT (:ChoiceH)-[:FirstRef]->(:ChoiceM)-[:NextRef]->(:ChoiceD),(:ChoiceH)');
    FOREACH kind IN ARRAY ARRAY['NODE','EDGE'] LOOP
        carrier := format('gql.%s_reference',lower(kind))::regtype;
        IF kind='NODE' THEN
            binding := 'm';
            SELECT gql.pack_node_reference('ctx25',id) INTO STRICT actual FROM ctx25.nodes WHERE 'ChoiceM'=ANY(labels);
            SELECT gql.pack_node_reference('ctx25',id) INTO STRICT fallback FROM ctx25.nodes WHERE 'ChoiceD'=ANY(labels);
        ELSE
            binding := 'e';
            SELECT gql.pack_edge_reference('ctx25',id) INTO STRICT actual FROM ctx25.edges WHERE label='FirstRef';
            SELECT gql.pack_edge_reference('ctx25',id) INTO STRICT fallback FROM ctx25.edges WHERE label='NextRef';
        END IF;
        ASSERT gql.property_scalar_send(actual)<>gql.property_scalar_send(fallback);
        args := ARRAY[ROW('p',fallback)::gql.parameter,ROW('q',gql.pack_null_parameter(carrier))::gql.parameter];
        FOR src IN SELECT * FROM (VALUES
            ('MATCH (h:ChoiceH)-[e:FirstRef]->(m:ChoiceM) ',1),
            ('MATCH (h:ChoiceH) OPTIONAL MATCH (h)-[e:FirstRef]->(m:ChoiceM) ',2),
            ('MATCH (h:NoChoice)-[e:FirstRef]->(m:ChoiceM) ',0)
        ) AS inputs(prefix,nrows) LOOP
            FOR item IN SELECT * FROM (VALUES
                ('COALESCE(@,$p)',src.nrows=2,actual,fallback),
                ('CASE WHEN NOT @ IS NULL THEN @ ELSE $p END',src.nrows=2,actual,fallback),
                ('CASE @ WHEN IS NULL THEN $p ELSE @ END',src.nrows=2,actual,fallback),
                ('COALESCE($p,@)',src.nrows=2,fallback,fallback),
                ('CASE WHEN TRUE THEN $p ELSE @ END',src.nrows=2,fallback,fallback),
                ('CASE @ WHEN @ THEN $p ELSE $p END',false,fallback,fallback),
                ('COALESCE($p,@,$q)',true,fallback,fallback),
                ('COALESCE($q,@,$p)',true,actual,fallback),
                ('COALESCE(@,COALESCE(NULL,NULL),$p)',true,actual,fallback),
                ('COALESCE(NULLIF(NULL,@),@,$p)',true,actual,fallback),
                ('COALESCE(CASE WHEN TRUE THEN (NULL) END,@,$p)',true,actual,fallback),
                ('CASE WHEN TRUE THEN @ ELSE $q END',true,actual,NULL),
                ('COALESCE(NULLIF(@,@),$p)',true,fallback,fallback)
            ) AS choices(expr,nullable,matched,padded) LOOP
                SELECT array_agg(v ORDER BY v) INTO expected
                FROM (VALUES (1,gql.property_scalar_send(item.matched)),
                             (2,gql.property_scalar_send(item.padded))) AS wanted(i,v)
                WHERE i<=src.nrows;
                FOREACH projection IN ARRAY ARRAY['%s','MIN(%s)','MAX(%s)'] LOOP
                    q := src.prefix||'RETURN '||format(projection,replace(item.expr,'@',binding))||' AS v';
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=
                           CASE WHEN src.nrows=2 THEN ARRAY[]::text[] ELSE ARRAY['GA04'] END,q;
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=
                           CASE WHEN src.nrows=2 THEN ARRAY[]::text[] ELSE ARRAY['GA04'] END,q;
                    ASSERT pg_temp.bound_choice(q,args,kind,item.nullable),q;
                    EXECUTE format('SELECT array_agg(gql.property_scalar_send(v) ORDER BY gql.property_scalar_send(v))
                                    FROM gql.request($1,$2) t(v %s)',carrier)
                        INTO observed USING q,args;
                    ASSERT observed IS NOT DISTINCT FROM expected,q;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $mixed_reference_choice$;
ROLLBACK TO mixed_reference_choice;
RELEASE mixed_reference_choice;
DROP FUNCTION pg_temp.bound_choice(text,gql.parameter[],text,boolean);

-- §§4.17.3 and 14.11. Check the five declarations before supplying the
-- SQL result types, including on empty input. Compare exact scale, the
-- sign of floating zero and every UTF-8 byte, including embedded NUL.
CREATE FUNCTION pg_temp.parameter_row(text,gql.parameter[],integer,integer,boolean,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_parameter_row' LANGUAGE C STRICT;
DO $parameter_rows$
DECLARE
    args gql.parameter[];
    sample record;
    ex numeric;
    ap float8;
    flag boolean;
    bytes bytea;
    i32 integer;
    src record;
    mode record;
    ord text;
    rev boolean;
    q text;
    cols text;
    types text;
    matched boolean;
    n integer := 0;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('1.00','1',false,'610062'),
        ('9007199254740993.000','-0',true,'610063'),
        ('0','1.5',false,'')
    ) vals(ex,ap,b,str) LOOP
        FOR mask IN 0..31 LOOP
            ex := CASE WHEN mask & 1 = 0 THEN sample.ex::numeric END;
            ap := CASE WHEN mask & 2 = 0 THEN sample.ap::float8 END;
            flag := CASE WHEN mask & 4 = 0 THEN sample.b END;
            bytes := CASE WHEN mask & 8 = 0 THEN decode(sample.str,'hex') END;
            i32 := CASE WHEN mask & 16 = 0 THEN -2147483647 END;
            args := ARRAY[
                ROW('b',coalesce(gql.pack_property_scalar(flag),gql.pack_null_parameter('boolean')))::gql.parameter,
                ROW('u',coalesce(gql.pack_property_scalar(i32),gql.pack_null_parameter('int')))::gql.parameter,
                ROW('i',coalesce(gql.pack_exact_scalar(ex),
                    gql.pack_null_parameter('numeric',scale(sample.ex::numeric))))::gql.parameter,
                ROW('s',coalesce(gql.pack_property_scalar(bytes),gql.pack_null_parameter('text')))::gql.parameter,
                ROW('f',coalesce(gql.pack_property_scalar(ap),gql.pack_null_parameter('float8')))::gql.parameter];
            FOR src IN SELECT * FROM (VALUES
                ('',1),('MATCH (:SliceRow) ',2),('MATCH (:SliceEmpty) ',0)
            ) AS r(prefix,nrows) LOOP
                FOR mode IN SELECT * FROM (VALUES
                    ('ALL ',src.nrows),('DISTINCT ',least(src.nrows,1))
                ) AS m(quantifier,wanted) LOOP
                    FOREACH ord IN ARRAY ARRAY['',' ORDER BY z DESC, a'] LOOP
                        FOREACH rev IN ARRAY ARRAY[false,true] LOOP
                            cols := CASE WHEN rev THEN '$u AS u,$s AS s,$b AS b,$f AS a,$i AS z'
                                         ELSE '$i AS z,$f AS a,$b AS b,$s AS s,$u AS u' END;
                            types := CASE WHEN rev THEN 'u integer,s gql.property_scalar,b boolean,a float8,z numeric'
                                          ELSE 'z numeric,a float8,b boolean,s gql.property_scalar,u integer' END;
                            q := src.prefix||'RETURN '||mode.quantifier||cols||ord;
                            ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
                                AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                            ASSERT pg_temp.parameter_row(q,args,scale(sample.ex::numeric),mask,rev,false),q;
                            EXECUTE 'SELECT count(*)=$3 AND count(*) FILTER (WHERE z::text IS NOT DISTINCT FROM $4
                                AND float8send(a) IS NOT DISTINCT FROM float8send($5) AND b IS NOT DISTINCT FROM $6
                                AND (gql.unpack_property_scalar(s)).utf8 IS NOT DISTINCT FROM $7
                                AND u IS NOT DISTINCT FROM $8)=$3 FROM gql.request($1,$2) t('||types||')'
                                INTO STRICT matched USING q,args,mode.wanted,ex::text,ap,flag,bytes,i32;
                            ASSERT matched,format('%s mask=%s sample=%s',q,mask,sample);
                            n := n+1;
                        END LOOP;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=2304,n;
END $parameter_rows$;

-- §4.17.3. Keep the source types and destination declarations fixed.
-- A missing ELSE allows NULL regardless of the selected branch.
DO $conditional_rows$
DECLARE
    args gql.parameter[];
    q text;
    key text;
    cols text;
    prefix text;
    expected int;
    fallback boolean;
    nulls int;
    matched boolean;
    n integer := 0;
BEGIN
    FOR mask IN 0..31 LOOP
        args := ARRAY[
            ROW('i',gql.pack_exact_scalar(9007199254740993.00))::gql.parameter,
            ROW('f',gql.pack_property_scalar('-0'::float8))::gql.parameter,
            ROW('b',gql.pack_property_scalar(false))::gql.parameter,
            ROW('s',gql.pack_property_scalar(decode('610062','hex')))::gql.parameter,
            ROW('u',gql.pack_property_scalar(-17))::gql.parameter];
        FOREACH fallback IN ARRAY ARRAY[false,true] LOOP
            nulls := CASE WHEN fallback THEN 0 ELSE mask END;
            cols := '';
            FOR k IN 0..4 LOOP
                key := substr('ifbsu',k+1,1);
                cols := cols||CASE WHEN k=0 THEN '' ELSE ',' END||
                    format('CASE WHEN %s THEN $%s%s END AS %s',
                        CASE WHEN (mask & (1<<k))=0 THEN 'TRUE' ELSE 'FALSE' END,key,
                        CASE WHEN fallback THEN ' ELSE $'||key ELSE '' END,substr('zabsu',k+1,1));
            END LOOP;
            FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
                expected := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
                q := prefix||'RETURN '||cols||' ORDER BY z DESC, a';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.parameter_row(q,args,2,CASE WHEN fallback THEN 0 ELSE 31 END,false,true),q;
                SELECT count(*)=expected AND count(*) FILTER (WHERE
                    z::text IS NOT DISTINCT FROM CASE WHEN nulls & 1 = 0 THEN '9007199254740993.00' END AND
                    float8send(a) IS NOT DISTINCT FROM CASE WHEN nulls & 2 = 0 THEN float8send('-0'::float8) END AND
                    b IS NOT DISTINCT FROM CASE WHEN nulls & 4 = 0 THEN false END AND
                    (gql.unpack_property_scalar(s)).utf8 IS NOT DISTINCT FROM
                        CASE WHEN nulls & 8 = 0 THEN decode('610062','hex') END AND
                    u::text IS NOT DISTINCT FROM CASE WHEN nulls & 16 = 0 THEN '-17' END)=expected
                INTO STRICT matched FROM gql.request(q,args) t(z numeric,a float8,b boolean,s gql.property_scalar,u integer);
                ASSERT matched,q;
                n := n+1;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=192,n;
END $conditional_rows$;
DROP FUNCTION pg_temp.parameter_row(text,gql.parameter[],integer,integer,boolean,boolean);

-- §4.17.3. A complemented anonymous row is distinct from no row.
-- Observe the descriptor separately from every value on each row.
CREATE FUNCTION pg_temp.optional_site(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_null_site' LANGUAGE C STRICT;
DO $optional_null_rows$
DECLARE
    item record;
    src record;
    ordering text;
    matched boolean;
    q text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('COUNT(*)','EXACT NUMERIC DATA',false,'bigint','1'),
        ('COUNT(NULLIF(1,1))','EXACT NUMERIC DATA',false,'bigint','0'),
        ('MAX(CASE WHEN UNKNOWN THEN 1 END)','EXACT NUMERIC DATA',true,'numeric',NULL),
        ('MIN(CASE WHEN UNKNOWN THEN 1 ELSE 2 END)','EXACT NUMERIC DATA',false,'numeric','2'),
        ('MIN(CASE WHEN UNKNOWN THEN TRUE END) IS UNKNOWN','BOOLEAN DATA',false,'boolean','true'),
        ('NOT (MAX(NULLIF(1,1))=1)','BOOLEAN DATA',true,'boolean',NULL),
        ('LEFT(''ab'',MIN(CASE WHEN UNKNOWN THEN 1 END))','STRING DATA',true,'text',NULL),
        ('RIGHT(''ab'',COUNT(NULLIF(1,1)))','STRING DATA',false,'text',''),
        ('LEFT(''ab'',CHAR_LENGTH(NULLIF(''x'',''x'')))||''y''','STRING DATA',true,'text',NULL),
        ('CASE WHEN COUNT(*)=1 THEN TRUE END','BOOLEAN DATA',true,'boolean','true')
    ) a(expr,base,nullable,carrier,want) LOOP
        FOR src IN SELECT * FROM (VALUES
            ('',1),('MATCH (:SliceRow) ',2),('MATCH (:SliceEmpty) ',0),
            ('OPTIONAL MATCH (:SliceEmpty) ',1),('OPTIONAL MATCH (:SliceRow) ',2)
        ) p(prefix,nrows) LOOP
            FOREACH ordering IN ARRAY ARRAY['',' ORDER BY v DESC'] LOOP
                q := src.prefix||'RETURN '||item.expr||' AS v'||ordering;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.optional_site('USE ctx25 '||q,item.base,item.nullable),q;
                EXECUTE 'SELECT count(*)=$2 AND count(*) FILTER (WHERE v::text IS NOT DISTINCT FROM $3)=$2
                    FROM gql.request($1) t(v '||item.carrier||')'
                    INTO STRICT matched USING q,src.nrows,item.want;
                ASSERT matched,q;
            END LOOP;
        END LOOP;
    END LOOP;
END $optional_null_rows$;
DROP FUNCTION pg_temp.optional_site(text,text,boolean);

SAVEPOINT implicit_property_rows;
-- §§4.14.3 and 4.17.3. Inspect the two owners inside the EXISTS
-- predicate, without projecting an open column or using a typed store.
DO $implicit_property_rows$
DECLARE
    props gql.property_map := gql.pack_property_map(
        ARRAY['b','j','i','d','f','s','z'], ARRAY[
            gql.pack_property_scalar(false),gql.pack_property_scalar(7),
            gql.pack_property_scalar('-9223372036854775808'::bigint),
            gql.pack_exact_scalar(9007199254740993.00),gql.pack_property_scalar('-0'::float8),
            gql.pack_property_scalar(decode('610062','hex')),NULL]);
    owner_name text;
    item record;
    q text;
    actual boolean;
BEGIN
    PERFORM gql.request('INSERT (:AssignmentStart)-[:AssignmentEdge]->(:AssignmentEnd)');
    UPDATE ctx25.nodes SET properties=props WHERE 'AssignmentStart'=ANY(labels);
    UPDATE ctx25.edges SET properties=props WHERE label='AssignmentEdge';
    FOREACH owner_name IN ARRAY ARRAY['n','e'] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('%.b IS FALSE',true),('%.b IS UNKNOWN',false),
            ('%.j+1=8',true),('%.i+1=-9223372036854775807',true),
            ('%.d-9007199254740992=1',true),('%.f+1=1',true),
            ('%.s IS NULL',false),('%.s IS NOT NULL',true),
            ('CHAR_LENGTH(%.s)=3',true),('CHAR_LENGTH(%.s)=1',false),
            ('%.z IS NULL',true),('%.missing IS NULL',true),
            ('(%.z+1) IS NOT NULL',false),('(%.missing+1) IS NOT NULL',false)
        ) a(term,want) LOOP
            q := format('RETURN EXISTS { (n:AssignmentStart)-[e:AssignmentEdge]->() WHERE %s } AS v',
                        replace(item.term,'%',owner_name));
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            SELECT v INTO STRICT actual FROM gql.request(q) t(v boolean);
            ASSERT actual=item.want,q;
        END LOOP;
    END LOOP;
END $implicit_property_rows$;
ROLLBACK TO implicit_property_rows;
RELEASE implicit_property_rows;

-- §4.15.4 D24. Each field is material, nullable with a value, or
-- nullable with NULL. The mask follows names even after permutation.
SAVEPOINT row_masks;
CREATE FUNCTION pg_temp.parameter_row(text,gql.parameter[],integer,integer,boolean,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_parameter_row' LANGUAGE C STRICT;
DO $row_masks$
DECLARE
    args gql.parameter[];
    q text;
    key text;
    cols text;
    prefix text;
    expected int;
    rev boolean;
    slot int;
    types text;
    matched boolean;
    n integer := 0;
BEGIN
    FOR declared IN 0..31 LOOP
        args := ARRAY[
            ROW('i',gql.pack_exact_scalar(9007199254740993.00))::gql.parameter,
            ROW('f',gql.pack_property_scalar('-0'::float8))::gql.parameter,
            ROW('b',gql.pack_property_scalar(false))::gql.parameter,
            ROW('s',gql.pack_property_scalar(decode('610062','hex')))::gql.parameter,
            ROW('u',gql.pack_property_scalar(-17))::gql.parameter];
        FOR absent IN 0..31 LOOP
            CONTINUE WHEN (absent & declared)<>absent;
            FOREACH rev IN ARRAY ARRAY[false,true] LOOP
                cols := '';
                types := CASE WHEN rev THEN 'u integer,s gql.property_scalar,b boolean,a float8,z numeric'
                              ELSE 'z numeric,a float8,b boolean,s gql.property_scalar,u integer' END;
                FOR k IN 0..4 LOOP
                    slot := CASE WHEN rev THEN 4-k ELSE k END;
                    key := substr('ifbsu',slot+1,1);
                    cols := cols||CASE WHEN k=0 THEN '' ELSE ',' END||
                        format('CASE WHEN %s THEN $%s%s END AS %s',
                            CASE WHEN (absent & (1<<slot))=0 THEN 'TRUE' ELSE 'FALSE' END,key,
                            CASE WHEN (declared & (1<<slot))=0 THEN ' ELSE $'||key ELSE '' END,
                            substr('zabsu',slot+1,1));
                END LOOP;
                FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
                    expected := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
                    q := prefix||'RETURN '||cols||' ORDER BY z DESC, a';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    ASSERT pg_temp.parameter_row(q,args,2,declared,rev,true),q;
                    EXECUTE $stmt$SELECT count(*)=$3 AND count(*) FILTER (WHERE
                        z::text IS NOT DISTINCT FROM CASE WHEN $4 & 1 = 0 THEN '9007199254740993.00' END AND
                        float8send(a) IS NOT DISTINCT FROM CASE WHEN $4 & 2 = 0 THEN float8send('-0'::float8) END AND
                        b IS NOT DISTINCT FROM CASE WHEN $4 & 4 = 0 THEN false END AND
                        (gql.unpack_property_scalar(s)).utf8 IS NOT DISTINCT FROM
                            CASE WHEN $4 & 8 = 0 THEN decode('610062','hex') END AND
                        u IS NOT DISTINCT FROM CASE WHEN $4 & 16 = 0 THEN -17 END)=$3
                        FROM gql.request($1,$2) t($stmt$||types||')'
                        INTO STRICT matched USING q,args,expected,absent;
                    ASSERT matched,q;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=1458,n;
END $row_masks$;
ROLLBACK TO row_masks;
RELEASE row_masks;

SAVEPOINT union_components;
CREATE FUNCTION pg_temp.frame_member(text,integer,gql.property_scalar) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_union_component' LANGUAGE C;
-- §4.14.3 D8. Exchange the node and edge maps without changing the
-- graph. Equal numbers can come from different components of IV011.
CREATE FUNCTION pg_temp.union_component_site(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_null_site' LANGUAGE C STRICT;
DO $union_components$
DECLARE
    names constant text[] := ARRAY['x','y','odd','s','z','h','b','m','i','t'];
    a constant gql.property_scalar := gql.pack_exact_scalar(9007199254740992.00);
    b constant gql.property_scalar := gql.pack_property_scalar(9007199254740992::float8);
    lhs gql.property_map;
    rhs gql.property_map;
    node boolean;
    exact_x boolean;
    owner_name text;
    item record;
    q text;
    hit boolean;
    scales constant integer[] := ARRAY[-1,16383,1000,1001];
    descs constant text[] := ARRAY['IV011','DECIMAL(147455,16383) | FLOAT64',
        'DECIMAL(132072,1000) | FLOAT64','DECIMAL(132073,1001) | FLOAT64'];
    ordinary constant text := 'MATCH (n:IvStart)-[e:IvEdge]->() RETURN ';
    paired constant text := 'MATCH (n:IvStart) OPTIONAL MATCH (n)-[e:IvEdge]->(m) RETURN ';
    prefix text;
    expected text[];
    wanted gql.property_scalar;
    total integer;
    match_count integer;
    predicates integer := 0;
    projections integer := 0;
    pair_route record;
    pair_reverse boolean;
    pair_distinct boolean;
    pair_values bytea[];
    pair_checks integer := 0;
BEGIN
    PERFORM gql.request('INSERT (:IvStart)-[:IvEdge]->(:IvEnd)');
    lhs := gql.pack_property_map(names, ARRAY[
        a,b,gql.pack_exact_scalar(9007199254740993.00),gql.pack_property_scalar(decode('610062','hex')),NULL,
        gql.pack_exact_scalar(1e400::numeric),gql.pack_property_scalar(false),
        gql.pack_property_scalar(-2147483647),gql.pack_property_scalar('9223372036854775807'::bigint),
        gql.pack_exact_scalar(1e-16383::numeric)]);
    rhs := gql.pack_property_map(names, ARRAY[
        b,a,gql.pack_exact_scalar(9007199254740993.00),gql.pack_property_scalar(decode('610063','hex')),NULL,
        gql.pack_exact_scalar(-1e400::numeric),gql.pack_property_scalar(true),
        gql.pack_property_scalar(2147483647),gql.pack_property_scalar('-9223372036854775808'::bigint),
        gql.pack_exact_scalar(-1e-16383::numeric)]);
    FOR idx IN 0..1 LOOP
        UPDATE ctx25.nodes SET properties=CASE WHEN idx=0 THEN lhs ELSE rhs END WHERE 'IvStart'=ANY(labels);
        UPDATE ctx25.edges SET properties=CASE WHEN idx=0 THEN rhs ELSE lhs END WHERE label='IvEdge';
        -- Optional LET controls. Check the recovered tag for a dynamic
        -- source, including the frame read from a NEXT column.
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:IvStart) LET x TYPED PROPERTY VALUE = n.x RETURN x AS v',
            'MATCH (n:IvStart) RETURN LET x TYPED ANY PROPERTY VALUE = n.x IN x END AS v',
            'MATCH (n:IvStart) RETURN n.x AS y NEXT LET x TYPED PROPERTY VALUE = y RETURN x AS v'
        ] LOOP
            SELECT v INTO STRICT wanted FROM gql.request(q) t(v gql.property_scalar);
            ASSERT gql.property_scalar_send(wanted) = gql.property_scalar_send(CASE WHEN idx=0 THEN a ELSE b END),q;
        END LOOP;

        -- Compare both owners on the same row. The exact and approximate
        -- values compare equal, and the strings only differ after NUL.
        FOR pair_route IN SELECT * FROM (VALUES
            (paired,1,false),
            (replace(paired,':IvEdge',':NoEdge'),1,true),
            (replace(paired,':IvStart',':NoStart'),0,false),
            (replace(paired,' RETURN ',' MATCH (:SliceRow) RETURN '),2,false),
            (replace(replace(paired,':IvEdge',':NoEdge'),' RETURN ',' MATCH (:SliceRow) RETURN '),2,true),
            (replace(paired,' RETURN ',' MATCH (:SliceEmpty) RETURN '),0,false)
        ) r(source,nrows,null_edge) LOOP
            FOREACH pair_reverse IN ARRAY ARRAY[false,true] LOOP
                pair_values := ARRAY[
                    gql.property_scalar_send(CASE WHEN idx=0 THEN a ELSE b END),
                    CASE WHEN NOT pair_route.null_edge THEN gql.property_scalar_send(CASE WHEN idx=0 THEN b ELSE a END) END,
                    gql.property_scalar_send(gql.pack_property_scalar(decode(CASE WHEN idx=0 THEN '610062' ELSE '610063' END,'hex'))),
                    CASE WHEN NOT pair_route.null_edge THEN gql.property_scalar_send(gql.pack_property_scalar(
                        decode(CASE WHEN idx=0 THEN '610063' ELSE '610062' END,'hex'))) END];
                IF pair_reverse THEN
                    pair_values := ARRAY[pair_values[4],pair_values[3],pair_values[2],pair_values[1]];
                END IF;
                FOREACH pair_distinct IN ARRAY ARRAY[false,true] LOOP
                    q := pair_route.source||CASE WHEN pair_distinct THEN 'DISTINCT ' ELSE 'ALL ' END||
                         CASE WHEN pair_reverse THEN 'e.s AS es,n.s AS ns,e.x AS ex,n.x AS nx'
                              ELSE 'n.x AS nx,e.x AS ex,n.s AS ns,e.s AS es' END;
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    SELECT count(*),count(*) FILTER (WHERE ARRAY[
                        gql.property_scalar_send(v1),gql.property_scalar_send(v2),
                        gql.property_scalar_send(v3),gql.property_scalar_send(v4)] IS NOT DISTINCT FROM pair_values)
                    INTO STRICT total,match_count FROM gql.request(q)
                        t(v1 gql.property_scalar,v2 gql.property_scalar,v3 gql.property_scalar,v4 gql.property_scalar);
                    ASSERT total=CASE WHEN pair_distinct THEN least(1,pair_route.nrows) ELSE pair_route.nrows END
                           AND match_count=total,q;
                    pair_checks := pair_checks+1;
                END LOOP;
            END LOOP;
        END LOOP;
        ASSERT pair_checks=24*(idx+1),pair_checks;

        FOREACH node IN ARRAY ARRAY[true,false] LOOP
            exact_x := (idx=0)=node;
            owner_name := CASE WHEN node THEN 'n' ELSE 'e' END;

            -- The shorthand pattern has no feature diagnostics. Adding
            -- 0e0 first rounds the odd integer before the subtraction.
            FOR item IN SELECT * FROM (VALUES
                ('(@.x+1)-9007199254740992=1',exact_x),('(@.x+1)-9007199254740992=0',NOT exact_x),
                ('(@.y+1)-9007199254740992=1',NOT exact_x),('(@.y+1)-9007199254740992=0',exact_x),
                ('@.odd-@.x=1',true),('@.odd-@.y=1',true),
                ('@.x-@.odd=-1',true),('@.y-@.odd=-1',true),
                ('(@.odd+0e0)-@.x=0',true),('(@.odd+0e0)-@.y=0',true),
                ('RIGHT(@.s,1)=''b''',exact_x),('RIGHT(@.s,1)=''c''',NOT exact_x),
                ('(@.s||'''')=''a\u0000b''',exact_x),('(@.s||'''')=''a\u0000c''',NOT exact_x),
                ('@.b IS FALSE',exact_x),('@.b IS TRUE',NOT exact_x),
                ('@.z IS NULL',true),('@.missing IS NULL',true),
                ('(@.missing+@.x) IS NULL',true),('(@.z+@.y) IS NULL',true),
                ('@.m+2147483647=0',exact_x),('@.i-9223372036854775806=1',exact_x),
                ('@.h+0>1',exact_x),('@.h-0<0',NOT exact_x),
                ('@.t+0>0',exact_x),('@.t-0<0',NOT exact_x)
            ) p(term,want) LOOP
                q := format('RETURN EXISTS { (n:IvStart)-[e:IvEdge]->() WHERE %s } AS ok',
                            replace(item.term,'@',owner_name));
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                SELECT ok INTO STRICT hit FROM gql.request(q) t(ok boolean);
                ASSERT hit=item.want,q;
                predicates := predicates+1;
            END LOOP;

            -- Direct named MATCH adds GA04 and 1.0 adds GL04. Inspect
            -- the declaration even when there are no rows to compare.
            FOR item IN SELECT * FROM (VALUES
                ('@.x',1,a,b),('@.y',1,b,a),
                ('@.odd',1,gql.pack_exact_scalar(9007199254740993.00),gql.pack_exact_scalar(9007199254740993.00)),
                ('@.s',1,gql.pack_property_scalar(decode('610062','hex')),gql.pack_property_scalar(decode('610063','hex'))),
                ('@.z',1,NULL,NULL),('@.missing',1,NULL,NULL),
                ('@.b',1,gql.pack_property_scalar(false),gql.pack_property_scalar(true)),
                ('@.h',1,gql.pack_exact_scalar(1e400::numeric),gql.pack_exact_scalar(-1e400::numeric)),
                ('@.t',1,gql.pack_exact_scalar(1e-16383::numeric),gql.pack_exact_scalar(-1e-16383::numeric)),
                ('@.m',1,gql.pack_property_scalar(-2147483647),gql.pack_property_scalar(2147483647)),
                ('@.i',1,gql.pack_property_scalar('9223372036854775807'::bigint),gql.pack_property_scalar('-9223372036854775808'::bigint)),
                ('@.x+1',2,gql.pack_exact_scalar(9007199254740993),b),
                ('@.x-1',2,gql.pack_exact_scalar(9007199254740991),gql.pack_property_scalar(9007199254740991::float8)),
                ('@.x+@.y',2,gql.pack_property_scalar(18014398509481984::float8),gql.pack_property_scalar(18014398509481984::float8)),
                ('@.x-9007199254740992',2,gql.pack_exact_scalar(0),gql.pack_property_scalar(0::float8)),
                ('@.x*@.x',2,gql.pack_exact_scalar(81129638414606681695789005144064),gql.pack_property_scalar(81129638414606681695789005144064::float8)),
                ('@.x/1',3,gql.pack_exact_scalar(round(9007199254740992::numeric,1000)),b),
                ('(@.x/1)*1.0',4,gql.pack_exact_scalar(round(9007199254740992::numeric,1001)),b),
                ('-(@.x/1)',3,gql.pack_exact_scalar(round(-9007199254740992::numeric,1000)),
                    gql.pack_property_scalar(-9007199254740992::float8)),
                ('@.x+@.missing',2,NULL,NULL),('@.z/@.x',3,NULL,NULL)
            ) x(term,dom,l,r) LOOP
                wanted := CASE WHEN exact_x THEN item.l ELSE item.r END;
                FOR mode IN 0..3 LOOP
                    prefix := CASE mode WHEN 0 THEN ordinary WHEN 1 THEN paired
                                   WHEN 2 THEN replace(paired,':IvEdge',':NoEdge')
                                   ELSE replace(paired,':IvStart',':NoStart') END;
                    q := prefix||replace(item.term,'@',owner_name)||' AS v';
                    expected := CASE WHEN mode=0 THEN ARRAY['GA04'] ELSE ARRAY[]::text[] END;
                    IF item.dom=4 THEN expected := array_prepend('GL04',expected); END IF;
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=expected AND
                           ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=expected,q;
                    ASSERT pg_temp.union_component_site('USE ctx25 '||q,descs[item.dom],true),q;
                    ASSERT pg_temp.frame_member('USE ctx25 '||q,scales[item.dom],gql.pack_property_scalar(false))
                        = (item.dom=1),q;
                    ASSERT pg_temp.frame_member('USE ctx25 '||q,scales[item.dom],gql.pack_property_scalar(decode('61','hex')))
                        = (item.dom=1),q;
                    SELECT count(*),count(*) FILTER (WHERE
                        pg_temp.frame_member('USE ctx25 '||q,scales[item.dom],v) AND
                        gql.property_scalar_send(v) IS NOT DISTINCT FROM
                        CASE WHEN mode=2 AND NOT node THEN NULL ELSE gql.property_scalar_send(wanted) END)
                        INTO STRICT total,match_count FROM gql.request(q) t(v gql.property_scalar);
                    ASSERT total=(mode<3)::int AND match_count=total,q;
                    projections := projections+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT predicates=104,predicates;
    ASSERT projections=336,projections;
END $union_components$;
ROLLBACK TO union_components;
RELEASE union_components;

-- §§20.21 SR 2 and 20.9 SR 8. Compare the declaration before reading
-- the value. Equal quotients on the node and edge use different numeric
-- components. NEXT and ABS exercise GQ20 and GF01 separately.
SAVEPOINT signed_extrema;
-- The missing edge supplies a NULL operand to MIN and MAX.
SET LOCAL client_min_messages = error;
CREATE FUNCTION pg_temp.signed_extrema_site(text,integer,gql.property_scalar) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_union_component' LANGUAGE C;
DO $signed_extrema$
DECLARE
    base constant text := 'MATCH (n:Owner114) OPTIONAL MATCH (n)-[e:Arc114]->(b) ';
    path record;
    source text;
    owner text;
    operation record;
    q text;
    expected text[];
    frame gql.property_scalar;
    n int := 0;
    total int;
    matched int;
    staged boolean;
BEGIN
    PERFORM gql.request('INSERT (:Owner114)-[:Arc114]->(:Leaf114),(:Dup114),(:Dup114)');
    UPDATE ctx25.nodes SET properties=gql.pack_property_map(ARRAY['x'],ARRAY[gql.pack_exact_scalar(1.2500)])
        WHERE 'Owner114'=ANY(labels);
    UPDATE ctx25.edges SET properties=gql.pack_property_map(ARRAY['x'],ARRAY[gql.pack_property_scalar(1.25::float8)])
        WHERE label='Arc114';
    FOR path IN SELECT * FROM (VALUES
        (base,1,false),(base||'MATCH (:Dup114) ',2,false),
        (replace(base,':Arc114',':Gone114'),1,true),
        (replace(base,':Owner114',':Empty114'),0,false)
    ) t(prefix,nrows,missing) LOOP
        FOREACH owner IN ARRAY ARRAY['n','e'] LOOP
            source := owner||'.x/2';
            FOREACH staged IN ARRAY ARRAY[false,true] LOOP
                FOR operation IN SELECT * FROM (VALUES
                    ('%s',false),('+(%s)',false),('-(%s)',true),
                    ('MIN(%s)',false),('MAX(%s)',false),
                    ('+MIN(%s)',false),('-MIN(%s)',true),('+MAX(%s)',false),('-MAX(%s)',true),
                    ('MIN(-(%s))',true),('MAX(+(%s))',false),('-MIN((%s))',true),
                    ('ABS(-(%s))',false),('-ABS(%s)',true),('ABS(MIN(%s))',false),('MAX(ABS(%s))',false),
                    ('ABS(%s)*1',false),('ABS(%s)'||repeat('*1',256),false)
                ) op(template,negated) LOOP
                    expected := CASE WHEN staged THEN ARRAY['GQ20'] ELSE ARRAY[]::text[] END;
                    IF operation.template LIKE '%ABS%' THEN expected := array_append(expected,'GF01'); END IF;
                    q := path.prefix||CASE WHEN staged THEN 'RETURN '||source||' AS x NEXT ' ELSE '' END||
                        'RETURN '||format(operation.template,CASE WHEN staged THEN 'x' ELSE source END)||' AS v';
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=expected AND
                           ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=expected,q;
                    ASSERT pg_temp.signed_extrema_site('USE ctx25 '||q,1000,NULL),q;
                    frame := CASE WHEN owner='n' THEN
                        gql.pack_exact_scalar(round(CASE WHEN operation.negated THEN -0.625 ELSE 0.625 END,1000))
                        WHEN NOT path.missing THEN
                        gql.pack_property_scalar((CASE WHEN operation.negated THEN -0.625 ELSE 0.625 END)::float8)
                        ELSE NULL END;
                    SELECT count(*),count(*) FILTER (WHERE
                        pg_temp.signed_extrema_site('USE ctx25 '||q,1000,v) AND
                        gql.property_scalar_send(v) IS NOT DISTINCT FROM gql.property_scalar_send(frame))
                        INTO STRICT total,matched FROM gql.request(q) t(v gql.property_scalar);
                    ASSERT total=path.nrows AND matched=total,q||' '||total||' '||matched;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=288,n;

    -- §20.1 SR 7. Parentheses around the aggregate introduce an
    -- ordinary value expression. Parentheses around its argument do not.
    FOREACH owner IN ARRAY ARRAY['n','e'] LOOP
        q := base||'RETURN -(MIN('||owner||'.x/2)) AS v';
        BEGIN
            PERFORM * FROM gql.request(q) t(v gql.property_scalar);
            RAISE EXCEPTION 'accepted a vertical aggregate inside an ordinary expression';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='a GQL aggregate in an ordinary value expression requires a group binding',q;
        END;
    END LOOP;
END $signed_extrema$;
ROLLBACK TO signed_extrema;
RELEASE signed_extrema;

-- §20.21 SR 1(b), SR 2 and GR 1. A product adds the operand scales.
-- ID066 uses 131072 integer digits here. Neither an empty input nor
-- a typed NULL value can reveal a missing result declaration.
SAVEPOINT declared_precision;
CREATE FUNCTION pg_temp.precision_site(text,gql.parameter[],text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_bound_choice' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.declared_order() RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_declared_order' LANGUAGE C;
DO $declared_precision$
DECLARE
    base constant gql.parameter[] := ARRAY[
        ROW('p',gql.pack_null_parameter('numeric',16383))::gql.parameter];
    args gql.parameter[];
    item record;
    product text;
    places bigint;
    q text;
    expected text[];
    wanted text;
    prefix text;
    ordinary int := 0;
    controls int := 0;
    detail text;
BEGIN
    ASSERT pg_temp.declared_order();
    FOR item IN SELECT * FROM (VALUES
        -- Precision at INT32_MAX and one higher, including the same
        -- declaration on both a unit row and an empty binding table.
        (131071,16382,'%s',true),
        (131071,16383,'%s',true),
        (131071,16383,'%s',false),
        (131071,16383,'-(%s)',false),
        (131071,16383,'MIN(%s)',true),
        (131071,16383,'MAX(%s)',true),
        (131071,16383,'CASE WHEN TRUE THEN %s ELSE $p END',false),
        (131071,16383,'CASE WHEN TRUE THEN $p ELSE %s END',false),
        -- The scale itself crosses the old unknown-scale sentinel,
        -- then exceeds even the unsigned 32-bit range.
        (131080,6,'%s',true),
        (131080,7,'%s',true),
        (131080,8,'%s',true),
        (262160,16383,'%s',false),
        -- Optional GF01 control.
        (131071,16383,'ABS(%s)',true)
    ) t(factors,tail,template,empty_input) LOOP
        args := array_append(base,ROW('q',gql.pack_null_parameter('numeric',item.tail))::gql.parameter);
        product := repeat('$p*',item.factors)||'$q';
        places := 16383::bigint*item.factors+item.tail;
        wanted := format('DECIMAL(%s,%s)',131072+places,places);
        prefix := CASE WHEN item.empty_input THEN 'MATCH (:SliceEmpty) ' ELSE '' END;
        q := prefix||'RETURN '||format(item.template,product)||' AS v';
        expected := CASE WHEN item.template LIKE 'ABS%' THEN ARRAY['GF01'] ELSE ARRAY[]::text[] END;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=expected AND
               ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=expected,item;
        ASSERT pg_temp.precision_site(q,args,wanted,true),item;
        ASSERT (SELECT count(*)=(NOT item.empty_input)::int AND count(v)=0
                FROM gql.request(q,args) t(v numeric)),item;
        IF cardinality(expected)=0 THEN ordinary := ordinary+1;
        ELSE controls := controls+1;
        END IF;
    END LOOP;

    -- Optional GQ20 control. Seventeen squarings produce the same
    -- declaration as 131072 factors, with a diagnostic at each NEXT.
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceEmpty) '] LOOP
        q := prefix||'RETURN $p AS x'||repeat(' NEXT RETURN x*x AS x',16)||' NEXT RETURN x*x AS v';
        expected := array_fill('GQ20'::text,ARRAY[17]);
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=expected AND
               ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=expected,q;
        ASSERT pg_temp.precision_site(q,base,'DECIMAL(2147483648,2147352576)',true),q;
        ASSERT (SELECT count(*)=(prefix='')::int AND count(v)=0 FROM gql.request(q,base) t(v numeric)),q;
        controls := controls+1;
    END LOOP;
    ASSERT ordinary=12,ordinary;
    ASSERT controls=3,controls;

    -- A short NEXT chain reaches the 64-bit declaration boundary.
    -- Start at 8191 and apply S := 32*S + d ten times.
    FOR tail IN 31..32 LOOP
        args := ARRAY[ROW('p',gql.pack_null_parameter('numeric',8191))::gql.parameter,
                      ROW('a',gql.pack_null_parameter('numeric',31))::gql.parameter,
                      ROW('b',gql.pack_null_parameter('numeric',27))::gql.parameter,
                      ROW('q',gql.pack_null_parameter('numeric',tail))::gql.parameter];
        q := 'RETURN $p AS x';
        FOR i IN 1..10 LOOP
            q := q||' NEXT RETURN '||repeat('x*',32)||
                 CASE i WHEN 7 THEN '$b AS x' WHEN 10 THEN '$q AS v' ELSE '$a AS x' END;
        END LOOP;
        IF tail=31 THEN
            ASSERT pg_temp.precision_site(q,args,'DECIMAL(9223372036854775807,9223372036854644735)',true);
            ASSERT (SELECT count(*)=1 AND count(v)=0 FROM gql.request(q,args) t(v numeric));
        ELSE
            BEGIN
                PERFORM * FROM gql.request(q,args) t(v numeric);
                ASSERT false,'missing declared precision limit';
            EXCEPTION WHEN SQLSTATE '54000' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM='GQL declared decimal precision exceeds the implementation limit' AND
                       detail='Status: error: program limit exceeded',detail;
            END;
        END IF;
    END LOOP;
END $declared_precision$;
ROLLBACK TO declared_precision;
RELEASE declared_precision;

-- §20.21 SR 1(b) and SR 2. The scale of (n.x/2)*$p is 1000+15383.
-- The exact component of n.x+0 admits the same scale but its actual
-- scale is unknown. Only the known scale can be added to the next 1000.
SAVEPOINT dynamic_scale;
CREATE FUNCTION pg_temp.dynamic_component(text,integer,gql.property_scalar,gql.parameter[]) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_union_component' LANGUAGE C;
DO $dynamic_scale$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('p',gql.pack_exact_scalar(round(1::numeric,15383)))::gql.parameter];
    fixed constant text := '((n.x/2)*$p)';
    unresolved constant text := '(n.x+0)';
    empty_input boolean;
    staged boolean;
    item record;
    prefix text;
    expr text;
    q text;
    flags text[];
    graph_flags text[];
    ordinary int := 0;
    controls int := 0;
BEGIN
    PERFORM gql.request('INSERT (:ScaleOwner120)-[:ScaleArc120]->(:ScaleLeaf120)');
    UPDATE ctx25.nodes SET properties=gql.pack_property_map(ARRAY['x'],ARRAY[gql.pack_exact_scalar(1.2500)])
        WHERE 'ScaleOwner120'=ANY(labels);
    FOREACH empty_input IN ARRAY ARRAY[false,true] LOOP
        prefix := 'MATCH (n:'||CASE WHEN empty_input THEN 'ScaleEmpty120' ELSE 'ScaleOwner120' END||
                  ') OPTIONAL MATCH (n)-[e:ScaleArc120]->(b) ';
        FOREACH staged IN ARRAY ARRAY[false,true] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('%1$s',17383,0.3125,false),
                ('%2$s',16383,0.625,false),
                ('-(%1$s)',17383,-0.3125,false),
                ('ABS(%1$s)',17383,0.3125,false),
                ('CASE WHEN TRUE THEN %1$s ELSE NULL END',17383,0.3125,false),
                ('COALESCE(%1$s,NULL)',17383,0.3125,false),
                ('CASE WHEN TRUE THEN %1$s ELSE %1$s END',17383,0.3125,false),
                ('COALESCE(%1$s,%1$s)',17383,0.3125,false),
                ('CASE WHEN TRUE THEN %1$s ELSE %2$s END',16383,0.3125,true),
                ('CASE WHEN FALSE THEN %2$s ELSE %1$s END',16383,0.3125,true),
                ('COALESCE(%1$s,%2$s)',16383,0.3125,true),
                ('COALESCE(%2$s,%1$s)',16383,0.625,true)
            ) t(template,places,wanted,mixed) LOOP
                expr := format(item.template,fixed,unresolved);
                q := prefix||CASE WHEN staged THEN 'RETURN '||expr||' AS x NEXT ' ELSE '' END||
                     'RETURN ('||CASE WHEN staged THEN 'x' ELSE expr END||')*(1/2) AS v';
                flags := CASE WHEN item.template LIKE 'ABS%' THEN ARRAY['GF01'] ELSE ARRAY[]::text[] END;
                IF staged THEN flags := array_append(flags,'GQ20'); END IF;
                graph_flags := CASE WHEN item.mixed AND NOT staged THEN ARRAY['GV65'] ELSE flags END;
                ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=flags AND
                       ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=graph_flags,q;
                ASSERT pg_temp.dynamic_component(q,item.places,NULL,args),q;
                ASSERT (SELECT count(*)=(NOT empty_input)::int AND count(*) FILTER (WHERE
                            pg_temp.dynamic_component(q,item.places,v,args) AND
                            (gql.unpack_numeric_scalar(v)).exact=item.wanted AND
                            (gql.unpack_numeric_scalar(v)).approximate IS NULL)=count(*)
                        FROM gql.request(q,args) t(v gql.property_scalar)),q;
                IF cardinality(graph_flags)=0 THEN ordinary := ordinary+1;
                ELSE controls := controls+1;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT ordinary=14,ordinary;
    ASSERT controls=34,controls;
END $dynamic_scale$;

-- §§20.8 SR 6 and 20.21 SR 1–2. Integer property CAST fixes one
-- factor's scale at zero. A quotient has a known scale in the exact
-- component, whereas addition to an open property remains deferred.
DO $integer_product$
DECLARE
    args constant gql.parameter[] := ARRAY[]::gql.parameter[];
    target text;
    factor text;
    rest text;
    prefix text;
    empty_input boolean;
    rev boolean;
    mode int;
    a text;
    b text;
    q text;
    stmt text;
    places int;
    wanted numeric;
    n int := 0;
BEGIN
    PERFORM gql.request('INSERT (:IntegerProduct {v:2,i:3})');
    FOREACH empty_input IN ARRAY ARRAY[false,true] LOOP
        prefix := 'MATCH (n:'||CASE WHEN empty_input THEN 'NoIntegerProduct' ELSE 'IntegerProduct' END||') ';
        FOREACH target IN ARRAY ARRAY['INT','INT64','INT16','INT32'] LOOP
            FOREACH factor IN ARRAY ARRAY['#','+(#)','-(#)','ABS(#)'] LOOP
                FOREACH rest IN ARRAY ARRAY['(n.i/2)','(n.i+1)'] LOOP
                    places := CASE WHEN rest='(n.i/2)' THEN 1000 ELSE 16383 END;
                    wanted := CASE WHEN rest='(n.i/2)' THEN 3 ELSE 8 END *
                              CASE WHEN factor='-(#)' THEN -1 ELSE 1 END;
                    FOR mode IN 0..2 LOOP
                        a := replace(factor,'#','CAST(n.v AS '||target||')');
                        b := rest;
                        IF mode=1 THEN
                            q := prefix||'RETURN '||a||' AS a,'||b||' AS b NEXT ';
                            a := 'a';
                            b := 'b';
                        ELSIF mode=2 THEN
                            q := prefix||'RETURN n.v AS x,n.i AS y NEXT ';
                            a := replace(a,'n.v','x');
                            b := replace(b,'n.i','y');
                        ELSE
                            q := prefix;
                        END IF;
                        FOREACH rev IN ARRAY ARRAY[false,true] LOOP
                            stmt := q||'RETURN '||CASE WHEN rev THEN b||'*'||a ELSE a||'*'||b END||' AS v';
                            ASSERT pg_temp.dynamic_component(stmt,places,NULL,args),stmt;
                            ASSERT (SELECT count(*)=(NOT empty_input)::int AND count(*) FILTER (WHERE
                                        pg_temp.dynamic_component(stmt,places,v,args) AND
                                        (gql.unpack_numeric_scalar(v)).exact=wanted AND
                                        (gql.unpack_numeric_scalar(v)).approximate IS NULL)=count(*)
                                    FROM gql.request(stmt,args) t(v gql.property_scalar)),stmt;
                            n := n+1;
                        END LOOP;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=384,n;
END $integer_product$;
ROLLBACK TO dynamic_scale;
RELEASE dynamic_scale;

-- §§4.16.5.1 and 20.9 SR 6 and 8(c). A product of this scale
-- and a deferred property can have the same decimal bound. Inspect
-- both the bound and the deferred bit before executing each request.
SAVEPOINT numeric_extrema;
CREATE FUNCTION pg_temp.numeric_keywords() RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_numeric_keywords' LANGUAGE C;
CREATE FUNCTION pg_temp.extremum_domain(text,integer,gql.property_scalar,gql.parameter[],boolean)
RETURNS boolean AS '$libdir/pg_gql','pg_gql_test_union_component' LANGUAGE C;
DO $numeric_extrema$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('p',gql.pack_property_scalar(2::integer))::gql.parameter,
        ROW('d',gql.pack_exact_scalar(round(2::numeric,15383)))::gql.parameter];
    prefix text;
    owner text;
    item record;
    expr text;
    operation text;
    suffix text;
    q text;
    stage int;
    label text;
    wanted numeric;
    values_seen numeric[];
    flags text[];
    ordinary int := 0;
    total int := 0;
BEGIN
    ASSERT pg_temp.numeric_keywords();
    PERFORM gql.request('INSERT (:DomainRow {x:3})-[:DomainArc {x:3}]->(:DomainLeaf)');
    FOREACH owner IN ARRAY ARRAY['n','e'] LOOP
        FOREACH label IN ARRAY ARRAY['DomainRow','DomainEmpty'] LOOP
            prefix := 'MATCH (n:'||label||') OPTIONAL MATCH (n)-[e:DomainArc]->(b) ';
            FOR item IN SELECT * FROM (VALUES
                ('$p*(#.x/2)',1000,false,3),('$d*(#.x/2)',16383,false,3),
                ('#.x+1',16383,true,4)
            ) t(term,places,deferred,answer) LOOP
                expr := '('||replace(item.term,'#',owner)||')';
                FOREACH operation IN ARRAY ARRAY['MIN(#)','MAX(#)','-MIN(#)','+MAX(#)','MIN(-#)','ABS(MAX(#))'] LOOP
                    wanted := CASE WHEN operation LIKE '%-%' THEN -item.answer ELSE item.answer END;
                    FOREACH suffix IN ARRAY ARRAY['',' GROUP BY ()',' GROUP BY () NEXT RETURN v AS v'] LOOP
                        FOR stage IN 0..1 LOOP
                            q := prefix||'RETURN '||CASE stage WHEN 0 THEN replace(operation,'#',expr)
                                ELSE expr||' AS a NEXT RETURN '||replace(operation,'#','a') END||' AS v'||suffix;
                            flags := ARRAY(SELECT feature_id FROM gql.flag(q));
                            ASSERT flags=ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25')),q;
                            ASSERT (cardinality(flags)=0)=(stage=0 AND suffix='' AND operation NOT LIKE '%ABS%'),q;
                            IF cardinality(flags)=0 THEN ordinary := ordinary+1; END IF;
                            ASSERT pg_temp.extremum_domain(q,item.places,NULL,args,item.deferred),q;
                            SELECT array_agg((gql.unpack_numeric_scalar(t.v)).exact) INTO values_seen
                                FROM gql.request(q,args) t(v gql.property_scalar);
                            ASSERT values_seen IS NOT DISTINCT FROM CASE WHEN label='DomainRow' THEN ARRAY[wanted]
                                WHEN suffix<>'' THEN ARRAY[NULL::numeric] END,q;
                            total := total+1;
                        END LOOP;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT total=432 AND ordinary=60;
END $numeric_extrema$;

-- A key can split the input or produce no groups. One group here
-- has two distinct values and another has no non-null value.
DO $keyed_extrema$
DECLARE
    item record;
    label text;
    op text;
    q text;
    values_seen numeric[];
    wanted numeric[];
    n int := 0;
BEGIN
    PERFORM gql.request('INSERT (a:DomainKey)-[:DomainVal {x:2}]->(:Leaf), (a)-[:DomainVal {x:4}]->(:Leaf),
        (:DomainKey)-[:DomainVal {x:6}]->(:Leaf), (:DomainKey)-[:DomainVal]->(:Leaf)');
    FOREACH label IN ARRAY ARRAY['DomainKey','NoKey'] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('e.x/2',1000,false,1,2,3),('e.x+1',16383,true,3,5,7)
        ) t(term,places,deferred,lo,hi,other) LOOP
            FOREACH op IN ARRAY ARRAY['MIN(#)','MAX(#)','-MIN(#)','ABS(MAX(#))'] LOOP
                q := 'MATCH (n:'||label||') OPTIONAL MATCH (n)-[e:DomainVal]->(b) RETURN '||
                     replace(op,'#',item.term)||' AS v GROUP BY n';
                ASSERT pg_temp.extremum_domain(q,item.places,NULL,ARRAY[]::gql.parameter[],item.deferred),q;
                SELECT array_agg(x ORDER BY x) INTO values_seen FROM
                    (SELECT (gql.unpack_numeric_scalar(t.v)).exact x FROM gql.request(q) t(v gql.property_scalar)) z;
                wanted := CASE WHEN label='NoKey' THEN NULL
                    WHEN op='-MIN(#)' THEN ARRAY[-item.other,-item.lo,NULL]
                    WHEN op='MIN(#)' THEN ARRAY[item.lo,item.other,NULL]
                    ELSE ARRAY[item.hi,item.other,NULL] END;
                ASSERT values_seen IS NOT DISTINCT FROM wanted,q;
                n := n+1;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=16;
END $keyed_extrema$;

-- §§20.9 SR 7 b) and 8 c)–d), 20.21 SR 1–2 and 20.22 SR 1.
-- Measure the exact alternative even for a FLOAT64 value or no row.
-- A scale of 16383 can be either the known sum or a deferred scale.
DO $product_factor_scales$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('d',gql.pack_exact_scalar(round(2::numeric,3)))::gql.parameter,
        ROW('p',gql.pack_exact_scalar(round(2::numeric,15383)))::gql.parameter];
    label text;
    prefix text;
    item record;
    suffix text;
    lhs text;
    rhs text;
    rev boolean;
    stage int;
    q text;
    flags text[];
    v gql.property_scalar;
    nrows int;
    ordinary int := 0;
    n int := 0;
BEGIN
    PERFORM gql.request('INSERT (:ProductRow {x:3,i:2,s:''xyz''})-[:ProductArc]->(:ProductLeaf)');
    PERFORM gql.request('INSERT (:ProductFloat {x:3e0,i:2,s:''xyz''})-[:ProductArc]->(:ProductLeaf)');
    FOREACH label IN ARRAY ARRAY['ProductRow','ProductFloat','ProductEmpty'] LOOP
        prefix := 'MATCH (n:'||label||') OPTIONAL MATCH (n)-[e:ProductArc]->(leaf) RETURN ';
        FOR item IN SELECT * FROM (VALUES
            ('#','2',1000,3,true),('MIN(#)','2',1000,3,true),
            ('#','COUNT(*)',1000,1.5,true),('#','-COUNT(n.x)',1000,-1.5,true),
            ('#','COUNT(n.missing)',1000,0,true),('#','ABS(COUNT(*))',1000,1.5,false),
            ('#','CHAR_LENGTH(n.s)',1000,4.5,true),('#','-CHAR_LENGTH(''x'')',1000,-1.5,true),
            ('#','CHAR_LENGTH(n.missing)',1000,NULL,true),('#','BYTE_LENGTH(X''4142'')',1000,3,false),
            ('-MIN(#)','CAST(n.i AS INT)',1000,-3,false),
            ('ABS(MAX(#))','CAST(n.i AS INT64)',1000,3,false),
            ('MAX(#)','1.2500',1004,1.875,false),('MIN(#)','$p',16383,3,true),
            ('SUM(#)','$d',1003,3,true),('AVG(#)','$d',1022,3,true),
            ('SUM(#)','1/2',2000,0.75,true),('AVG(#)','1/2',2019,0.75,true),
            ('#','n.i',NULL,3,true)
        ) t(op,term,places,answer,mandatory) LOOP
            lhs := replace(item.op,'#',item.term);
            FOREACH suffix IN ARRAY ARRAY['',' GROUP BY ()'] LOOP
                -- Unaggregated input properties cannot occur alongside GROUP BY ().
                CONTINUE WHEN suffix<>'' AND (item.places IS NULL OR item.term LIKE 'CHAR_LENGTH(n.%');
                rhs := CASE WHEN suffix='' THEN '(n.x/2)' ELSE 'MAX(n.x/2)' END;
                FOREACH rev IN ARRAY ARRAY[false,true] LOOP
                    FOR stage IN 0..2 LOOP
                        CONTINUE WHEN stage=2 AND item.op='#';
                        q := prefix||CASE stage
                            WHEN 0 THEN (CASE WHEN rev THEN rhs||'*'||lhs ELSE lhs||'*'||rhs END)||' AS v'||suffix
                            WHEN 1 THEN lhs||' AS a,'||rhs||' AS b'||suffix||' NEXT RETURN '||
                                CASE WHEN rev THEN 'b*a' ELSE 'a*b' END||' AS v'
                            ELSE item.term||' AS a,n.x/2 AS b NEXT RETURN '||
                                CASE WHEN rev THEN 'MAX(b)*'||replace(item.op,'#','a')
                                     ELSE replace(item.op,'#','a')||'*MAX(b)' END||' AS v'||suffix END;
                        flags := ARRAY(SELECT feature_id FROM gql.flag(q));
                        ASSERT flags=ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25')),q;
                        ASSERT (cardinality(flags)=0)=(stage=0 AND suffix='' AND item.mandatory),q;
                        IF cardinality(flags)=0 THEN ordinary := ordinary+1; END IF;
                        SELECT count(*),(array_agg(t.v))[1] INTO nrows,v
                            FROM gql.request(q,args) t(v gql.property_scalar);
                        ASSERT nrows=CASE WHEN label='ProductEmpty' AND suffix='' THEN 0 ELSE 1 END,q;
                        ASSERT pg_temp.extremum_domain(q,coalesce(item.places,16383),v,args,item.places IS NULL),q;
                        IF label='ProductEmpty' OR item.answer IS NULL THEN
                            ASSERT v IS NULL,q;
                        ELSIF label='ProductFloat' THEN
                            ASSERT (gql.unpack_numeric_scalar(v)).approximate=item.answer::float8,q;
                        ELSE
                            ASSERT (gql.unpack_numeric_scalar(v)).exact=item.answer,q;
                        END IF;
                        n := n+1;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=528 AND ordinary=84;
END $product_factor_scales$;

-- §§4.16.5.1, 20.4 SR 3 and 20.21 SR 1. Additive replay can
-- keep a folded suffix or one copy of each distinct term. A quotient
-- resets the scale within its term. The sum still takes the maximum.
DO $parameter_sum_scales$
DECLARE
    places int;
    missing boolean;
    seed numeric;
    args gql.parameter[];
    label text;
    item record;
    width int;
    staged boolean;
    q text;
    flags text[];
    v gql.property_scalar;
    expected numeric;
    nrows int;
    n int := 0;
    ordinary int := 0;
BEGIN
    PERFORM gql.request('INSERT (:SumExact {x:2})-[:SumArc]->(:SumLeaf)');
    PERFORM gql.request('INSERT (:SumFloat {x:2e0})-[:SumArc]->(:SumLeaf)');
    FOR places,missing IN VALUES (4,false),(4,true),(1001,false) LOOP
        seed := CASE WHEN missing THEN NULL WHEN places=4 THEN 1.2500 ELSE round(1::numeric,places) END;
        args := ARRAY[ROW('p',coalesce(gql.pack_exact_scalar(seed),
                         gql.pack_null_parameter('numeric',places)))::gql.parameter,
                      ROW('other',gql.pack_exact_scalar(0.12500))::gql.parameter];
        FOR item IN SELECT * FROM (VALUES
            ('n.x/2','+$p',520,greatest(1000,places),seed),
            ('n.x/2','-$p+$other',128,greatest(1000,places),0.125-seed),
            ('n.x/2','+$p*$other',128,greatest(1000,places+5),seed*0.125),
            ('n.x/2','+1',520,1000,1),
            ('n.x/2','+1/1',520,1000,1),
            ('n.x/2','+$p/2',128,1000,seed/2),
            ('1','+n.x/2',128,1000,1),
            ('1','+$p*n.x/2',128,1000,seed),
            ('1','+n.x/2*$p',128,1000+places,seed),
            ('1','+n.x/2*$p-n.x/2*$other',8,1000+greatest(places,5),seed-0.125),
            ('1','-n.x/2*$other+n.x/2*$p',8,1000+greatest(places,5),seed-0.125),
            ('1','+n.x*$p',128,NULL,2*seed),
            ('n.x','+$p',520,NULL,seed)
        ) t(first_term,suffix,repeats,declared,delta) LOOP
            FOREACH width IN ARRAY ARRAY[1,item.repeats] LOOP
                expected := CASE WHEN item.first_term='n.x' THEN 2 ELSE 1 END + width*item.delta;
                FOREACH label IN ARRAY ARRAY['SumExact','SumFloat','SumEmpty'] LOOP
                    FOREACH staged IN ARRAY ARRAY[false,true] LOOP
                        q := 'MATCH (n:'||label||') OPTIONAL MATCH (n)-[e:SumArc]->(leaf) RETURN '||
                            item.first_term||repeat(item.suffix,width)||
                            CASE WHEN staged THEN ' AS a NEXT RETURN a' ELSE '' END||' AS v';
                        flags := ARRAY(SELECT feature_id FROM gql.flag(q));
                        ASSERT flags=ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25')),q;
                        ASSERT flags=CASE WHEN staged THEN ARRAY['GQ20'] ELSE ARRAY[]::text[] END,q;
                        IF cardinality(flags)=0 THEN ordinary := ordinary+1; END IF;
                        SELECT count(*),(array_agg(t.v))[1] INTO nrows,v
                            FROM gql.request(q,args) t(v gql.property_scalar);
                        ASSERT nrows=CASE WHEN label='SumEmpty' THEN 0 ELSE 1 END,q;
                        ASSERT pg_temp.extremum_domain(q,coalesce(item.declared,16383),v,args,item.declared IS NULL),q;
                        IF label='SumEmpty' OR expected IS NULL THEN
                            ASSERT v IS NULL,q;
                        ELSIF label='SumFloat' THEN
                            ASSERT (gql.unpack_numeric_scalar(v)).approximate=expected::float8,q;
                        ELSE
                            ASSERT (gql.unpack_numeric_scalar(v)).exact=expected,q;
                            ASSERT scale((gql.unpack_numeric_scalar(v)).exact)=coalesce(item.declared,places),q;
                        END IF;
                        n := n+1;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=468 AND ordinary=234;
END $parameter_sum_scales$;

-- §20.21 SR 1 and §21.2 SR 67. A closed operand can type its own
-- NULL before the dynamic operation. A bare summand and NULL+NULL
-- still defer the exact scale, even when the quotient has scale 1000.
DO $closed_operand_scales$
DECLARE
    args gql.parameter[] := ARRAY[ROW('p',gql.pack_null_parameter('numeric',4))::gql.parameter];
    item record;
    label text;
    staged boolean;
    q text;
    flags jsonb;
    v gql.property_scalar;
    nrows int;
    n int := 0;
    ordinary int := 0;
BEGIN
    FOR item IN
        SELECT * FROM (VALUES
            ('(n.x/2)',1000,NULL,NULL),
            ('(n.x/2)+(1+NULL)',1000,NULL,NULL),
            ('(1+NULL)+(n.x/2)',1000,NULL,NULL),
            ('(NULL+1)-(n.x/2)',1000,NULL,NULL),
            ('(n.x/2)*(1+NULL)',1000,NULL,NULL),
            ('(n.x/2)+(-(1+NULL))',1000,NULL,NULL),
            ('(n.x/2)+(ABS(1+NULL))',1000,'GF01','ABS'),
            ('(n.x/2)+(1.230+NULL)',1000,'GL04','1.230'),
            ('(n.x/2)*(1.230*NULL)',1003,'GL04','1.230'),
            ('(n.x/2)*(1+$p)',1004,NULL,NULL),
            ('(n.x/2)+(1+CAST(NULL AS INT))',1000,'GA05','CAST'),
            ('(n.x/2)*(NULL/NULL)',2000,NULL,NULL),
            -- A captured roster can contain both NULL and 1 without
            -- there being a parenthesized NULL+1 in the source.
            ('(n.x/2)+NULL'||repeat('+1',256),NULL,NULL,NULL),
            ('(n.x/2)+(1+NULL)'||repeat('+1',256),1000,NULL,NULL),
            ('(n.x/2)+(NULL+NULL)',NULL,NULL,NULL),
            ('(n.x/2)+NULL',NULL,NULL,NULL)
        ) t(expr,declared,feature,site)
        UNION ALL
        SELECT '(n.x/2)'||op||'(1'||repeat(op||'NULL',width)||')',1000,NULL,NULL
        FROM (VALUES ('+'),('*')) signs(op) CROSS JOIN generate_series(254,256) widths(width)
    LOOP
        FOREACH label IN ARRAY ARRAY['SumExact','SumEmpty'] LOOP
            FOREACH staged IN ARRAY ARRAY[false,true] LOOP
                q := 'MATCH (n:'||label||') OPTIONAL MATCH (n)-[e:SumArc]->(leaf) RETURN '||
                    item.expr||CASE WHEN staged THEN ' AS a NEXT RETURN a' ELSE '' END||' AS v';
                flags := '[]';
                IF item.feature IS NOT NULL THEN
                    flags := jsonb_build_array(jsonb_build_array(item.feature,strpos(q,item.site)));
                END IF;
                IF staged THEN
                    flags := flags || jsonb_build_array(jsonb_build_array('GQ20',strpos(q,'NEXT')));
                END IF;
                ASSERT pg_temp.check_shared_headings(q,'',flags),q;
                IF flags='[]' THEN ordinary := ordinary+1; END IF;
                SELECT count(*),(array_agg(t.v))[1] INTO nrows,v
                    FROM gql.request(q,args) t(v gql.property_scalar);
                ASSERT nrows=CASE WHEN label='SumEmpty' THEN 0 ELSE 1 END,q;
                ASSERT pg_temp.extremum_domain(q,coalesce(item.declared,16383),v,args,item.declared IS NULL),q;
                IF label='SumExact' AND item.expr='(n.x/2)' THEN
                    ASSERT (gql.unpack_numeric_scalar(v)).exact=1,q;
                    ASSERT scale((gql.unpack_numeric_scalar(v)).exact)=1000,q;
                ELSE
                    ASSERT v IS NULL,q;
                END IF;
                n := n+1;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=88 AND ordinary=36;
END $closed_operand_scales$;

-- §20.21 SR 1–2. The terms captured in an additive run can be
-- products. Rebuilding a term must preserve its own NULL context.
DO $captured_term_scales$
DECLARE
    args gql.parameter[] := ARRAY[ROW('p',gql.pack_null_parameter('numeric',1001))::gql.parameter];
    item record;
    label text;
    q text;
    v gql.property_scalar;
    nrows int;
    n int := 0;
BEGIN
    FOR item IN
        SELECT term||repeat('+1',width) AS suffix, declared
        FROM (VALUES ('+1*NULL',1000),('-NULL*1',1000),('+-1*NULL',1000),('+-NULL*1',1000),('+(1*NULL)',1000),
                     ('+1*NULL*1',1000),('+NULL*NULL',NULL),('+1*NULL+NULL',NULL)) terms(term,declared)
        CROSS JOIN (VALUES (250),(251),(252),(256)) widths(width)
        UNION ALL
        SELECT repeat(term,width), declared
        FROM (VALUES ('+1*NULL',1000),('-NULL*1',1000),('+-1*NULL',1000),('+-NULL*1',1000),('+1/NULL',1000),
                     ('+1*$p',1001),('+1/2*$p',2001),('+1*$p/2',1000)) terms(term,declared)
        CROSS JOIN generate_series(126,128) widths(width)
        UNION ALL
        SELECT repeat(term,width), declared
        FROM (VALUES ('+1/2*$p',2001),('+1*$p/2',1000)) terms(term,declared)
        CROSS JOIN (VALUES (84),(85)) widths(width)
    LOOP
        FOREACH label IN ARRAY ARRAY['SumExact','SumEmpty'] LOOP
            q := 'MATCH (n:'||label||') OPTIONAL MATCH (n)-[e:SumArc]->(leaf) RETURN (n.x/2)'||
                item.suffix||' AS v';
            ASSERT pg_temp.check_shared_headings(q,''),q;
            SELECT count(*),(array_agg(t.v))[1] INTO nrows,v
                FROM gql.request(q,args) t(v gql.property_scalar);
            ASSERT nrows=CASE WHEN label='SumEmpty' THEN 0 ELSE 1 END AND v IS NULL,q;
            ASSERT pg_temp.extremum_domain(q,coalesce(item.declared,16383),v,args,item.declared IS NULL),q;
            n := n+1;
        END LOOP;
    END LOOP;
    ASSERT n=120;
END $captured_term_scales$;

-- The two conditions have different answers even when the planner
-- shares an arithmetic program across adjacent EXISTS occurrences.
CREATE FUNCTION pg_temp.check_exists_term_program(text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_exists_term_program' LANGUAGE C STRICT;
DO $captured_term_peers$
DECLARE
    item record;
    width int;
    flip boolean;
    prefix text := 'EXISTS { MATCH (n:SumExact) WHERE ((n.x/2)';
    suffix text;
    arms text;
    q text;
    answer numeric;
    n int := 0;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('+1*1','+1*NULL'),('+2/2','+2*2'),('+1*1','-1*1'),('+1*1','+1*2')
    ) t(hit,miss) LOOP
        FOREACH width IN ARRAY ARRAY[124,125,256] LOOP
            suffix := repeat('+1',width)||') = '||(width+2)||
                ' OPTIONAL MATCH (n)-[e:SumArc]->(leaf) RETURN TRUE AS ok }';
            FOREACH flip IN ARRAY ARRAY[false,true] LOOP
                arms := 'WHEN '||prefix||CASE WHEN flip THEN item.miss ELSE item.hit END||suffix||
                        ' THEN 1 WHEN '||prefix||CASE WHEN flip THEN item.hit ELSE item.miss END||suffix||
                        ' THEN 2 ';
                q := 'RETURN CASE '||repeat(arms,90)||'ELSE 3 END AS v';
                ASSERT pg_temp.check_shared_headings(q,''),item.hit;
                ASSERT pg_temp.check_exists_term_program(q,width=124 AND item.miss<>'+1*NULL'),item.miss;
                SELECT t.v INTO STRICT answer FROM gql.request(q) t(v numeric);
                ASSERT answer=CASE WHEN flip THEN 2 ELSE 1 END,item.miss;
                n := n+1;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=24;
END $captured_term_peers$;

-- IV011 and §20.21 SR 1 b). Compare the declared exact component
-- with the independently selected scale of a material property.
DO $open_scale_limits$
DECLARE
    last_digit constant numeric := 4e-16383::numeric;
    label text;
    high int;
    args gql.parameter[];
    item record;
    op record;
    x numeric;
    term text;
    q text;
    stage int;
    flags text[];
    deferred boolean;
    places int;
    answer numeric;
    rows_seen int;
    v gql.property_scalar;
    total int := 0;
    pending int := 0;
BEGIN
    PERFORM gql.request('INSERT (:LimitInt {x:2})-[:LimitArc]->(:LimitLeaf),
                                (:LimitExact)-[:LimitArc]->(:LimitLeaf),
                                (:LimitFloat {x:2e0})-[:LimitArc]->(:LimitLeaf)');
    UPDATE ctx25.nodes SET properties=gql.pack_property_map(ARRAY['x'],
        ARRAY[gql.pack_exact_scalar(2+last_digit)]) WHERE 'LimitExact'=ANY(labels);
    ASSERT FOUND;
    -- The negative entry supplies a typed NULL with the same scale.
    FOREACH high IN ARRAY ARRAY[16382,16383,-16383] LOOP
        args := ARRAY[ROW('h',CASE WHEN high<0 THEN gql.pack_null_parameter('numeric',abs(high))
                                  ELSE gql.pack_exact_scalar(round(1::numeric,high)) END)::gql.parameter,
                      ROW('p',gql.pack_exact_scalar(2.0000))::gql.parameter,
                      ROW('one',gql.pack_exact_scalar(1::numeric))::gql.parameter];
        FOREACH label IN ARRAY ARRAY['LimitInt','LimitExact','LimitFloat','LimitEmpty'] LOOP
            x := CASE WHEN label='LimitExact' THEN 2+last_digit ELSE 2 END;
            FOR item IN SELECT * FROM (VALUES
                ('n.x',16383,x), ('n.x+1',16383,x+1),
                ('n.x*$p',16387,2*x), ('n.x/2',1000,1),
                ('n.x'||repeat('*$one',256),16383,x),
                ('n.x*$p'||repeat('*$one',520),16387,2*x)
            ) t(expr,upper_scale,val) LOOP
                FOR op IN SELECT * FROM (VALUES
                    ('#+$h',0,0,item.val+1), ('$h-#',0,0,1-item.val),
                    ('(#+$h)*(1/2)',0,1000,(item.val+1)*0.5),
                    ('(#+$h)/2',0,NULL,round((item.val+1)*0.5,1000)),
                    ('#+($p*$h)',4,0,item.val+2)
                ) t(pattern,extra,shift_by,wanted) LOOP
                    deferred := op.shift_by IS NOT NULL AND item.upper_scale>abs(high)+op.extra;
                    places := CASE WHEN deferred THEN 16383 WHEN op.shift_by IS NULL THEN 1000
                                   ELSE abs(high)+op.extra+op.shift_by END;
                    FOR stage IN 0..2 LOOP
                        term := CASE WHEN stage=1 THEN 'a' ELSE '('||item.expr||')' END;
                        q := 'MATCH (n:'||label||') OPTIONAL MATCH (n)-[e:LimitArc]->(leaf) RETURN '||
                             CASE WHEN stage=1 THEN item.expr||' AS a NEXT RETURN ' ELSE '' END||
                             replace(op.pattern,'#',term)||
                             CASE WHEN stage=2 THEN ' AS b NEXT RETURN b' ELSE '' END||' AS v';
                        flags := ARRAY(SELECT feature_id FROM gql.flag(q));
                        ASSERT flags=ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25')),q;
                        ASSERT flags=CASE WHEN stage=0 THEN ARRAY[]::text[] ELSE ARRAY['GQ20'] END,q;
                        SELECT count(*),(array_agg(t.v))[1] INTO rows_seen,v
                            FROM gql.request(q,args) t(v gql.property_scalar);
                        ASSERT rows_seen=(label<>'LimitEmpty')::int,q;
                        ASSERT pg_temp.extremum_domain(q,places,v,args,deferred),q;
                        IF label='LimitEmpty' OR high<0 THEN
                            ASSERT v IS NULL,q;
                        ELSIF label='LimitFloat' THEN
                            ASSERT (gql.unpack_numeric_scalar(v)).approximate=op.wanted::float8,q;
                        ELSE
                            answer := (gql.unpack_numeric_scalar(v)).exact;
                            ASSERT answer=op.wanted,q;
                            ASSERT scale(answer)=CASE WHEN op.shift_by IS NULL THEN 1000
                                WHEN op.shift_by=1000 OR op.extra=4 OR
                                    (label='LimitExact' AND item.expr<>'n.x/2') THEN 16383 ELSE high END,q;
                        END IF;
                        total := total+1;
                        IF deferred THEN pending := pending+1; END IF;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT total=1080 AND pending=348;
END $open_scale_limits$;

-- §§20.4, 20.9 SR 8 c), 20.11 SR 3 b) and 20.21 SR 1-2.
-- A supplied reference reads the same stored scalar as a MATCH.
DO $reference_scale_limits$
DECLARE
    node_arg gql.node_reference;
    edge_arg gql.edge_reference;
    args gql.parameter[];
    high int;
    owner text;
    attr text;
    item record;
    st int;
    lhs text;
    rhs text;
    q text;
    flags text[];
    v gql.property_scalar;
    rows_seen int;
    present int;
    want numeric;
    pending boolean;
    places int;
    total int := 0;
BEGIN
    PERFORM gql.request('INSERT (:RefScale {x:-2,f:-2e0})-[:RefScaleArc {x:5,f:5e0}]->(:RefEnd)');
    SELECT gql.pack_node_reference('ctx25',id) INTO STRICT node_arg
        FROM ctx25.nodes WHERE 'RefScale'=ANY(labels);
    SELECT gql.pack_edge_reference('ctx25',id) INTO STRICT edge_arg
        FROM ctx25.edges WHERE label='RefScaleArc';
    FOREACH high IN ARRAY ARRAY[16382,16383] LOOP
        args := ARRAY[ROW('n',node_arg)::gql.parameter, ROW('e',edge_arg)::gql.parameter,
                      ROW('h',gql.pack_exact_scalar(round(1::numeric,high)))::gql.parameter,
                      ROW('p',gql.pack_exact_scalar(2.0000))::gql.parameter];
        FOREACH owner IN ARRAY ARRAY['$n','$e'] LOOP
            FOREACH attr IN ARRAY ARRAY['.x','.f','.missing'] LOOP
                FOR item IN SELECT * FROM (VALUES
                    ('#',1,0,0), ('-#',-1,0,0), ('MIN(-#)',-1,0,0), ('+MAX(+#)',1,0,0),
                    ('-MIN(#)',-1,0,0), ('MAX(#)',1,0,0),
                    ('MIN(#*$p)',2,4,0), ('MAX(#*$p)',2,4,4)
                ) t(pattern,factor,extra,shift_by) LOOP
                    rhs := CASE WHEN item.shift_by=0 THEN '$h' ELSE '($p*$h)' END;
                    want := item.factor*(CASE owner WHEN '$n' THEN -2 ELSE 5 END)
                          + CASE item.shift_by WHEN 0 THEN 1 ELSE 2 END;
                    pending := high+item.shift_by<16383+item.extra;
                    places := CASE WHEN pending THEN 16383 ELSE high+item.shift_by END;
                    FOR st IN 0..4 LOOP
                        CONTINUE WHEN st=2 AND item.pattern='#';
                        lhs := replace(item.pattern,'#',CASE st WHEN 1 THEN 'a' ELSE owner||attr END);
                        q := CASE WHEN st=4 THEN 'MATCH (:NoRefScale) ' ELSE '' END||'RETURN '||
                             CASE st WHEN 1 THEN owner||attr||' AS a NEXT RETURN '||lhs
                                     WHEN 2 THEN lhs||' AS b NEXT RETURN b' ELSE lhs END||
                             '+'||rhs||CASE WHEN st=3 THEN ' AS c NEXT RETURN c' ELSE '' END||' AS v';
                        flags := ARRAY(SELECT feature_id FROM gql.flag(q));
                        ASSERT flags=ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25')),q;
                        ASSERT flags=CASE WHEN st BETWEEN 1 AND 3 THEN ARRAY['GQ20'] ELSE ARRAY[]::text[] END,q;
                        SELECT count(*),count(t.v),(array_agg(t.v))[1] INTO rows_seen,present,v
                            FROM gql.request(q,args) t(v gql.property_scalar);
                        ASSERT rows_seen=(st<>4)::int AND present=(st<>4 AND attr<>'.missing')::int,q;
                        ASSERT pg_temp.extremum_domain(q,places,v,args,pending),q;
                        IF present=0 THEN
                            ASSERT v IS NULL,q;
                        ELSIF attr='.f' THEN
                            ASSERT (gql.unpack_numeric_scalar(v)).approximate=want::float8,q;
                        ELSE
                            ASSERT (gql.unpack_numeric_scalar(v)).exact=want,q;
                            ASSERT scale((gql.unpack_numeric_scalar(v)).exact)=least(16383,high+item.shift_by),q;
                        END IF;
                        total := total+1;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT total=468;
END $reference_scale_limits$;

-- §20.7 SR 5 and §20.21 SR 1. A larger bound on either arm
-- matters even when the selected value and its scale are unchanged.
DO $choice_scale_limits$
DECLARE
    p gql.parameter[];
    step record;
    high int;
    st int;
    wide boolean;
    q text;
    flags text[];
    v gql.property_scalar;
    pending boolean;
    total int := 0;
BEGIN
    PERFORM gql.request('INSERT (:RangeChoice {x:5})-[:RangeArc]->(:RangeLeaf)');
    FOREACH high IN ARRAY ARRAY[16382,16383] LOOP
        p := ARRAY[ROW('one',gql.pack_exact_scalar(1::numeric))::gql.parameter,
                   ROW('p',gql.pack_exact_scalar(2.0000))::gql.parameter,
                   ROW('h',gql.pack_exact_scalar(round(1::numeric,high)))::gql.parameter];
        FOR step IN SELECT * FROM (VALUES
            ('COALESCE(#,#)',16383),
            ('CASE WHEN TRUE THEN # ELSE # END',16383),
            ('COALESCE(#,n.x*$p)',16387),
            ('CASE WHEN FALSE THEN n.x*$p ELSE # END',16387),
            ('CASE WHEN TRUE THEN # ELSE $p*$h END',high+4),
            ('CASE WHEN FALSE THEN $p*$h ELSE # END',high+4)
        ) t(pattern,upper_scale) LOOP
            FOREACH wide IN ARRAY ARRAY[false,true] LOOP
                FOR st IN 0..2 LOOP
                    q := 'MATCH (n:RangeChoice) OPTIONAL MATCH (n)-[e:RangeArc]->(leaf) RETURN '||
                         replace(step.pattern,'#','n.x*$one')||
                         CASE WHEN st=1 THEN ' AS a NEXT RETURN a' ELSE '' END||
                         CASE WHEN wide THEN '+($p*$h)' ELSE '+$h' END||
                         CASE WHEN st=2 THEN ' AS b NEXT RETURN b' ELSE '' END||' AS v';
                    flags := ARRAY(SELECT feature_id FROM gql.flag(q));
                    ASSERT flags=ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25')),q;
                    ASSERT flags=CASE WHEN st=0 THEN ARRAY[]::text[] ELSE ARRAY['GQ20'] END,q;
                    SELECT t.v INTO STRICT v FROM gql.request(q,p) t(v gql.property_scalar);
                    pending := step.upper_scale>high+CASE WHEN wide THEN 4 ELSE 0 END;
                    ASSERT pg_temp.extremum_domain(q,CASE WHEN pending THEN 16383
                        WHEN wide THEN high+4 ELSE high END,v,p,pending),q;
                    ASSERT (gql.unpack_numeric_scalar(v)).exact=CASE WHEN wide THEN 7 ELSE 6 END,q;
                    total := total+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT total=72;
END $choice_scale_limits$;
ROLLBACK TO numeric_extrema;
RELEASE numeric_extrema;

-- §§20.7 SR 1, 5, 20.21 SR 2–3 and 21.2 SR 67. Check every
-- intervening sign and ABS, not just the endpoints. The comparison
-- inside NULLIF and the result arm can have different declarations.
CREATE FUNCTION pg_temp.choice_factor(text,gql.parameter[],boolean,text,text,text,text,integer)
RETURNS boolean AS '$libdir/pg_gql','pg_gql_test_choice_factor' LANGUAGE C STRICT;
DO $choice_factor_sites$
DECLARE
    args gql.parameter[] := ARRAY[ROW('i',gql.pack_null_parameter('int4'))::gql.parameter,
                                  ROW('d',gql.pack_null_parameter('numeric',4))::gql.parameter,
                                  ROW('f',gql.pack_null_parameter('float8'))::gql.parameter];
    item record;
    wrapper record;
    prefix text;
    first boolean;
    term text;
    expr text;
    q text;
    flags jsonb;
    heading text;
    n int := 0;
    ordinary int := 0;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('NULL','',''),
        ('NULLIF(NULL,1)','','DECIMAL(131072,0)'),
        ('NULLIF(NULL,$d)','','DECIMAL(131076,4)'),
        ('NULLIF(NULL,$f)','','FLOAT64'),
        ('COALESCE(NULL,NULL)','',''),
        ('COALESCE(NULLIF(NULL,1),NULL)','','DECIMAL(131072,0)'),
        ('NULLIF($d,NULL)','DECIMAL(131076,4)','DECIMAL(131076,4)'),
        -- §22.19 SR 4 d). Static numeric combination uses IL011.
        ('$i','INT32',''),
        ('COALESCE(NULL,$i)','DECIMAL(131072,0)',''),
        ('NULLIF($i,NULL)','DECIMAL(131072,0)','INT32'),
        ('NULLIF($f,NULL)','FLOAT64','FLOAT64'),
        ('CASE WHEN TRUE THEN NULL ELSE 1 END','DECIMAL(131072,0)','')
    ) t(arg,primary_type,comparison) LOOP
        FOR wrapper IN SELECT * FROM (VALUES
            ('-#','-'),('+(-#)','+-'),('ABS(#)','A'),('-ABS(#)','-A'),
            ('ABS(-#)','A-'),('-ABS(-#)','-A-')
        ) w(pattern,ops) LOOP
            term := replace(wrapper.pattern,'#',item.arg);
            FOREACH first IN ARRAY ARRAY[false,true] LOOP
                expr := CASE WHEN first THEN term||' * 1' ELSE '1 + '||term END;
                heading := CASE WHEN item.primary_type IN ('DECIMAL(131076,4)','FLOAT64')
                    THEN item.primary_type ELSE 'DECIMAL(131072,0)' END;
                FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceEmpty) '] LOOP
                    q := prefix||'ORDER BY '||expr||' RETURN '||expr||' AS v';
                    flags := '[]';
                    IF strpos(term,'ABS')>0 THEN
                        flags := jsonb_build_array(jsonb_build_array('GF01',strpos(q,'ABS')),
                            jsonb_build_array('GF01',strpos(q,' RETURN ')+7+strpos(expr,'ABS')));
                    ELSE
                        ordinary := ordinary+1;
                    END IF;
                    ASSERT pg_temp.check_shared_headings(q,'',flags),q;
                    ASSERT pg_temp.choice_factor(q,args,first,wrapper.ops,item.primary_type,
                        heading,item.comparison,CASE WHEN prefix='' THEN 1 ELSE 2 END),q;
                    IF heading='FLOAT64' THEN
                        ASSERT (SELECT count(*)=CASE WHEN prefix='' THEN 1 ELSE 0 END AND count(v)=0
                                FROM gql.request(q,args) t(v double precision)),q;
                    ELSE
                        ASSERT (SELECT count(*)=CASE WHEN prefix='' THEN 1 ELSE 0 END AND count(v)=0
                                FROM gql.request(q,args) t(v numeric)),q;
                    END IF;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=288 AND ordinary=96;
END $choice_factor_sites$;

-- §20.7 SR 1 b). Equality sees the signed V1 at its own comparison
-- site. The separate ELSE occurrence must not acquire V2's scale.
CREATE FUNCTION pg_temp.signed_nullif(text,gql.parameter[],boolean,integer,text,text,text,boolean)
RETURNS boolean AS '$libdir/pg_gql','pg_gql_test_signed_nullif' LANGUAGE C STRICT;
DO $signed_nullif_sites$
DECLARE
    args gql.parameter[] := ARRAY[ROW('i',gql.pack_null_parameter('int4'))::gql.parameter,
                                  ROW('p',gql.pack_null_parameter('numeric',2))::gql.parameter,
                                  ROW('d',gql.pack_null_parameter('numeric',4))::gql.parameter,
                                  ROW('f',gql.pack_null_parameter('float8'))::gql.parameter];
    item record;
    wrapper record;
    prefix text;
    expanded boolean;
    compare_result boolean;
    arg text;
    expr text;
    q text;
    ok boolean;
    n int := 0;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('NULL','$i','INT32','','DECIMAL(131074,2)'),
        ('(NULL)','$d','DECIMAL(131076,4)','','DECIMAL(131074,2)'),
        ('NULL','$f','FLOAT64','','DECIMAL(131074,2)'),
        ('(NULL)','1+1','DECIMAL(131072,0)','','DECIMAL(131074,2)'),
        ('$i','$f','INT32','DECIMAL(131072,0)','DECIMAL(131074,2)'),
        ('$d','$i','DECIMAL(131076,4)','DECIMAL(131076,4)','DECIMAL(131078,6)'),
        ('$d','$f','DECIMAL(131076,4)','DECIMAL(131076,4)','DECIMAL(131078,6)'),
        ('$f','$d','FLOAT64','FLOAT64','FLOAT64')
    ) t(x,y,comparison,result,product) LOOP
        FOR wrapper IN SELECT * FROM (VALUES ('-#',1),('+#',1),('+(-#)',2)) w(pattern,signs) LOOP
            arg := replace(wrapper.pattern,'#',item.x);
            FOREACH expanded IN ARRAY ARRAY[false,true] LOOP
                FOREACH compare_result IN ARRAY ARRAY[false,true] LOOP
                    expr := '$p * '||CASE WHEN expanded
                        THEN format('CASE WHEN (%s)=(%s) THEN NULL ELSE %s END',arg,item.y,arg)
                        ELSE format('NULLIF(%s,%s)',arg,item.y) END;
                    IF compare_result THEN
                        expr := 'NULL=('||expr||')';
                    END IF;
                    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceEmpty) '] LOOP
                        q := prefix||'ORDER BY '||expr||' RETURN '||expr||' AS v';
                        ASSERT pg_temp.check_shared_headings(q,''),q;
                        ASSERT pg_temp.signed_nullif(q,args,expanded,wrapper.signs,item.comparison,
                            item.result,item.product,prefix=''),q;
                        EXECUTE format('SELECT count(*)=$1 AND count(v)=0 FROM gql.request($2,$3) t(v %s)',
                            CASE WHEN compare_result THEN 'boolean' WHEN item.product='FLOAT64'
                                 THEN 'double precision' ELSE 'numeric' END)
                            INTO STRICT ok USING CASE WHEN prefix='' THEN 1 ELSE 0 END,q,args;
                        ASSERT ok,q;
                        n := n+1;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=192;
END $signed_nullif_sites$;

-- §§19.6, 20.21 SR 1–3 and 21.2 SR 67. Neither a membership target
-- nor result precision and scale choose an arithmetic operand type.
-- ID085 supplies nullable BOOL only when no declaration is available.
CREATE FUNCTION pg_temp.dyadic_replay(text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_dyadic_replay' LANGUAGE C STRICT;
DO $dyadic_nulls$
DECLARE
    prefix text;
    flags text[];
    expr text;
    arg text;
    q text;
    fixture record;
    detail text;
    wanted int;
    n int;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        -- Test the operands before evaluating IS [NOT] TYPED, even on empty input.
        FOREACH arg IN ARRAY ARRAY['+NULL','-(NULL)','+COALESCE(NULL,NULL)',
                                   'NULL+NULL','COALESCE(NULL,NULL)+NULL'] LOOP
            FOREACH expr IN ARRAY ARRAY['IS TYPED FLOAT','IS NOT TYPED INT'] LOOP
                q := prefix||'RETURN ('||arg||') '||expr||' AS v';
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'accepted untyped arithmetic in a type predicate: %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                        AND detail='Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
        END LOOP;
        -- A bare NULL needs no arithmetic declaration. A typed input or a
        -- declared numeric sibling makes arithmetic possible before the test.
        FOREACH arg IN ARRAY ARRAY['NULL','COALESCE(NULL,NULL)','+CAST(NULL AS FLOAT)',
                                   'CAST(NULL AS FLOAT)+NULL','COALESCE(NULL,NULL)+1'] LOOP
            q := prefix||'RETURN ('||arg||') IS TYPED FLOAT AS a, ('||arg||') IS NOT TYPED INT AS b';
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE a AND NOT b)=wanted
                    FROM gql.request(q) t(a boolean,b boolean)),q;
        END LOOP;
        FOREACH arg IN ARRAY ARRAY[
            'NULL+NULL','(NULL) - NULL','NULL * (NULL)','NULL / NULL','+NULL + -(NULL)',
            '-(NULL+NULL)','NULL + NULL / NULL','NULL+NULLIF(NULL,1)','COALESCE(NULL,NULL)+NULL',
            'NULLIF(NULL,NULL)*NULL'
        ] LOOP
            FOR fixture IN SELECT * FROM (VALUES
                ('RETURN %s AS v','numeric'),
                ('ORDER BY %s RETURN TRUE AS v','boolean'),
                ('RETURN COUNT(%s) AS v','bigint'),
                ('RETURN SUM(%s) AS v','numeric'),
                ('RETURN LEFT(''ab'',%s) AS v','text'),
                ('RETURN (%s) IS NULL AS v','boolean')
            ) f(pattern,carrier) LOOP
                q := prefix||format(fixture.pattern,arg);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
                    AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                BEGIN
                    EXECUTE format('SELECT count(*) FROM gql.request($1) t(v %s)',fixture.carrier) INTO n USING q;
                    RAISE EXCEPTION 'accepted arithmetic without a numeric input in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = CASE WHEN fixture.carrier='text' THEN 'GQL LEFT and RIGHT require a numeric length'
                                          ELSE 'GQL arithmetic requires numeric operands' END
                        AND detail='Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
        END LOOP;
        FOREACH arg IN ARRAY ARRAY['NULL+1','1 + -NULL','NULL+(NULL+1)','NULL+NULLIF(1,1)',
                                   'NULL+CHAR_LENGTH(NULL)','NULL+CAST(NULL AS INT32)'] LOOP
            q := prefix||'ORDER BY '||arg||' RETURN '||arg||' AS v';
            flags := CASE WHEN arg NOT LIKE '%CAST%' THEN ARRAY[]::text[]
                          ELSE ARRAY['GA05','GV07','GA05','GV07'] END;
            ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=flags
                AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=flags,q;
            ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q) t(v numeric)),q;
        END LOOP;
    END LOOP;
    -- A nonfinal COALESCE argument is also a null test. The
    -- comparison inside NULLIF supplies no type to its ELSE occurrence.
    FOREACH q IN ARRAY ARRAY[
        'RETURN COALESCE(NULL+NULL,1) AS v',
        'RETURN NULLIF(NULL+NULL,1) AS v',
        'RETURN CASE WHEN TRUE THEN NULL+NULL ELSE NULL END AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v numeric);
            RAISE EXCEPTION 'accepted untyped choice arithmetic: %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL arithmetic requires numeric operands',q;
        END;
    END LOOP;
    ASSERT (SELECT a=1 AND b IS NULL AND c IS NULL FROM gql.request(
        'RETURN COALESCE(NULL+1,1) AS a, NULLIF(NULL+1,1) AS b,
                CASE WHEN TRUE THEN NULL+1 ELSE NULL END AS c') t(a numeric,b numeric,c numeric));
    BEGIN
        PERFORM FROM gql.request('RETURN (NULL+NULL)=NULL AS v') t(v boolean);
        RAISE EXCEPTION 'accepted comparison without a numeric operand';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM='GQL arithmetic requires numeric operands';
    END;
    -- The numeric input can be the seed or a single term at the end.
    FOREACH n IN ARRAY ARRAY[254,255,256] LOOP
        FOREACH arg IN ARRAY ARRAY[repeat('+NULL',n),repeat('*NULL',n)] LOOP
            q := 'MATCH (:SliceEmpty) ORDER BY NULL'||arg||' RETURN TRUE AS v';
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted repeated NULLs: %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM='GQL arithmetic requires numeric operands',q;
            END;
            FOREACH expr IN ARRAY ARRAY['1'||arg, 'NULL'||left(arg,-4)||'1'] LOOP
                q := format('MATCH (:SliceRow) ORDER BY %s RETURN %s AS v',expr,expr);
                ASSERT pg_temp.dyadic_replay(q,n>=255),q;
                ASSERT (SELECT count(*)=2 AND count(v)=0 FROM gql.request(q) t(v numeric)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $dyadic_nulls$;

-- Distinguish a signed INT32 length, the quotient and the product.
-- All three NULL products return the same value with different scales.
CREATE FUNCTION pg_temp.check_numeric_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_numeric_sites' LANGUAGE C;
DO $numeric_sites$
DECLARE
    label text;
    fixture record;
    q text;
    wanted int;
BEGIN
    ASSERT pg_temp.check_numeric_sites();
    FOREACH label IN ARRAY ARRAY['SliceRow','SliceEmpty'] LOOP
        wanted := CASE WHEN label='SliceRow' THEN 2 ELSE 0 END;
        FOR fixture IN SELECT * FROM (VALUES
            ($e$3 + -CHAR_LENGTH('x') * (1/1)$e$,1000,2),
            ($e$3 - +CHAR_LENGTH('x') / (1/1)$e$,1000,2),
            ('NULLIF(1,1)*(1/1)',1000,NULL),
            ('-NULLIF(1/1,1/1)*(1/1)',2000,NULL),
            ('CAST(NULL AS DECIMAL(6,3))*(1/1)',1003,NULL)
        ) cases(e,s,v) LOOP
            q := format('MATCH (:%s) ORDER BY %s RETURN %s AS v',label,fixture.e,fixture.e);
            ASSERT pg_temp.slice_key('ctx25',q,format('DECIMAL(%s,%s)',131072+fixture.s,fixture.s)),q;
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM fixture.v)=wanted
                    FROM gql.request(q) t(v numeric)),q;
        END LOOP;
    END LOOP;
END $numeric_sites$;

-- §20.21 SR 1-3. Inspect the actual primary under each sign, the
-- product and its public column even when the MATCH produces no row.
CREATE FUNCTION pg_temp.product_factor(text,gql.parameter[],boolean,integer,text,text,integer) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_product_factor' LANGUAGE C STRICT;
DO $product_factors$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('u',NULL::gql.property_scalar)::gql.parameter,
        ROW('s',gql.pack_null_parameter('numeric',3))::gql.parameter,
        ROW('i',gql.pack_null_parameter('int4'))::gql.parameter,
        ROW('a',gql.pack_null_parameter('float8'))::gql.parameter];
    prefix text;
    wanted int;
    item record;
    n int;
    first boolean;
    e text;
    q text;
    pos int;
    flags text[];
    detail text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ORDER BY %s ','MATCH (:SliceEmpty) ORDER BY %s '] LOOP
        wanted := CASE WHEN prefix='' THEN 1 WHEN prefix LIKE '%SliceRow%' THEN 2 ELSE 0 END;
        FOREACH n IN ARRAY ARRAY[0,520] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('-NULL',1,'',''), ('+(NULL)',1,'',''), ('+(-NULL)',2,'',''),
                ('NULL',0,'',''), ('(NULL)',0,'',''), ('-$u',1,'',''),
                ('-$s',1,'DECIMAL(131075,3)','DECIMAL(132075,1003)'),
                ('+$i',1,'INT32','DECIMAL(132072,1000)'), ('-$a',1,'FLOAT64','FLOAT64'),
                ('NULLIF(1/1,1/1)',0,'DECIMAL(132072,1000)','DECIMAL(133072,2000)'),
                ('CAST(NULL AS DECIMAL(6,3))',0,'DECIMAL(6,3)','DECIMAL(132075,1003)')
            ) t(x,signs,primary_type,result_type) LOOP
                FOREACH first IN ARRAY ARRAY[true,false] LOOP
                    e := CASE WHEN first THEN item.x||'*(1/1)'||repeat('*1',n)
                              ELSE '(1/1)'||repeat('*1',n)||'*'||item.x END;
                    q := format(prefix,e)||'RETURN '||e||' AS v';
                    flags := CASE WHEN item.x NOT LIKE 'CAST%' THEN ARRAY[]::text[]
                              WHEN prefix='' THEN ARRAY['GA05','GV17','GV09']
                              ELSE ARRAY['GA05','GV17','GV09','GA05','GV17','GV09'] END;
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=flags
                       AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=flags,q;
                    ASSERT pg_temp.product_factor(q,args,first,item.signs,item.primary_type,item.result_type,n),q;
                    IF item.result_type='FLOAT64' THEN
                        ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q,args)t(v float8)),q;
                    ELSE
                        ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q,args)t(v numeric)),q;
                    END IF;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    -- A grouped division is an independent primary. An ungrouped
    -- division belongs to the term guarded by the NULL factor.
    FOREACH n IN ARRAY ARRAY[0,520] LOOP
        q := 'RETURN 1/0*(1/1)'||repeat('*1',n)||'*COALESCE(NULL,$s) AS v';
        ASSERT (SELECT v IS NULL FROM gql.request(q,args)t(v numeric)),q;
        q := 'RETURN 1*(1/0)'||repeat('*1',n)||'*$s AS v';
        BEGIN
            PERFORM FROM gql.request(q,args)t(v numeric);
            RAISE EXCEPTION 'missed division in grouped primary';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - division by zero',q;
        END;
        q := 'RETURN 1*(1/1)'||repeat('*1',n)||'*';
        pos := length(q)+1;
        e := 'CAST(NULL AS DECIMAL(6,3))';
        q := q||e||'*'||e||' AS v';
        SELECT array_agg(f||'@'||(p+off) ORDER BY p,ord) INTO flags
          FROM unnest(ARRAY[pos,pos+length(e)+1]) p
          CROSS JOIN (VALUES ('GA05',0,1),('GV17',13,2),('GV09',13,3)) z(f,off,ord);
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=flags
           AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'ctx25'))=flags,q;
    END LOOP;
END $product_factors$;
DROP FUNCTION pg_temp.product_factor(text,gql.parameter[],boolean,integer,text,text,integer);

-- §20.21 SR 1 a and §21.2 SR 67. A declared approximate input
-- determines the arithmetic result. Observe the separate NULL at
-- the enclosing comparison, including both abbreviated comparisons.
CREATE FUNCTION pg_temp.numeric_comparison(text,text,text,integer) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_comparison_null_sites' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.dyadic_replay(text,boolean,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_dyadic_replay' LANGUAGE C STRICT;

-- The comparison and ELSE occurrences of NULLIF have separate
-- contexts. Inspect all result arms, including compacted choices,
-- before deciding that the arithmetic has no numeric input.
DO $untyped_comparisons$
DECLARE
    prefix text;
    e text;
    q text;
    detail text;
    wanted int;
    many text := repeat('NULL,',520);
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOREACH e IN ARRAY ARRAY[
            '(-NULL) = NULLIF(NULL,1)',
            'COALESCE(NULL,NULL) < +(-(NULL))',
            'NULLIF(COALESCE(NULL,NULL),1) <> (NULL+NULL)',
            'CASE WHEN TRUE THEN (NULL) END = -(NULLIF(NULL,1))',
            'NULL = CASE WHEN TRUE THEN -NULL ELSE NULL END',
            'COALESCE(NULL,-NULL) = NULL',
            'CASE WHEN TRUE THEN TRUE ELSE (-NULL) = NULLIF(NULL,1) END',
            'CASE WHEN COALESCE(NULL,NULL) = -NULL THEN TRUE ELSE FALSE END',
            'TRUE OR (COALESCE(NULL,-NULL) = NULLIF(NULL,1))',
            'NULLIF(CASE WHEN TRUE THEN -NULL ELSE NULL END,1e0) IS NULL',
            'NULLIF(COALESCE(NULL,-NULL),1) IS NULL',
            'NULLIF(NULLIF(NULL,1),-NULL) IS NULL',
            'CASE NULLIF(NULL,1) WHEN = -NULL THEN TRUE ELSE FALSE END',
            'CASE NULL WHEN = COALESCE(NULL,-NULL) THEN TRUE WHEN = NULLIF(NULL,1) THEN FALSE END',
            'CASE NULL WHEN = NULLIF(NULL,1) THEN TRUE WHEN = -(NULL) THEN FALSE END',
            'COALESCE('||many||'NULL) = (+NULL)',
            'COALESCE('||many||'-NULL) IS NULL',
            'COALESCE('||many||'-NULL,1) IS NULL'
        ] LOOP
            q := prefix||'RETURN '||e||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted untyped comparison arithmetic in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                    AND detail='Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOREACH e IN ARRAY ARRAY[
            '(-NULL) = NULLIF(1,1)',
            'CASE WHEN TRUE THEN NULLIF(NULL,1) ELSE 1 END = -NULL',
            'COALESCE(NULL,-NULL) = 1',
            '(1/2) = CASE WHEN TRUE THEN -NULL ELSE NULL END',
            'NULLIF(1,COALESCE(NULL,-NULL)) IS NULL',
            'COALESCE(1,'||many||'-NULL) IS NULL',
            'CASE NULL WHEN = -NULL THEN TRUE WHEN 1 THEN TRUE ELSE FALSE END'
        ] LOOP
            q := prefix||'RETURN '||e||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE
                    CASE WHEN e LIKE '%IS NULL' OR e LIKE 'CASE NULL WHEN%' THEN v IS FALSE ELSE v IS NULL END)=wanted
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
        FOREACH e IN ARRAY ARRAY['COALESCE(NULL,NULL)','NULLIF(NULL,1)'] LOOP
            q := prefix||'RETURN CASE NULL WHEN = '||e||' THEN TRUE ELSE FALSE END AS v';
            ASSERT pg_temp.numeric_comparison('ctx25',q,'BOOLEAN',1),q;
            q := prefix||'RETURN CASE NULL WHEN = '||e||' THEN TRUE WHEN 1e0 THEN TRUE ELSE FALSE END AS v';
            ASSERT pg_temp.numeric_comparison('ctx25',q,'FLOAT64',1),q;
        END LOOP;
    END LOOP;
END $untyped_comparisons$;

-- §§20.7 SR 1–2 and 21.2 SR 67. A NULLIF's comparison peer
-- supplies no declaration for the implicit ELSE. Check the outer
-- occurrence independently of any comparisons within the choice.
DO $null_choice_comparisons$
DECLARE
    prefix text;
    arm text;
    fixture record;
    wanted int;
    q text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOREACH arm IN ARRAY ARRAY['NULLIF(NULL,1e0)','COALESCE(NULL,NULL)',
            'CASE WHEN TRUE THEN (NULL) END','CASE 1 WHEN 1 THEN (NULL) END',
            'NULLIF(COALESCE(NULL,NULL),NULL)','COALESCE(NULLIF(NULL,1),NULLIF(NULL,1e0))'] LOOP
            FOR fixture IN SELECT * FROM (VALUES
                ('NULL = (@)','BOOLEAN',1),
                ('(@) <> (NULL)','BOOLEAN',1),
                ('NULLIF(NULL,@)','BOOLEAN',1),
                ('NULLIF(@,(NULL))','BOOLEAN',1),
                ('CASE @ WHEN = NULL THEN TRUE ELSE FALSE END','BOOLEAN',1),
                ('CASE @ WHEN = NULL, = (NULL) THEN TRUE ELSE FALSE END','BOOLEAN',2),
                ('CASE @ WHEN = UNKNOWN THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END','BOOLEAN',2),
                ('CASE @ WHEN = NULL THEN TRUE WHEN 1 THEN TRUE ELSE FALSE END','DECIMAL(131072,0)',1),
                ('CASE @ WHEN 1 THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END','DECIMAL(131072,0)',1),
                ('CASE @ WHEN = NULL, = @ THEN TRUE WHEN 1e0 THEN TRUE ELSE FALSE END','FLOAT64',1),
                ('CASE @ WHEN = 1/1 THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END','DECIMAL(132072,1000)',1),
                ('CASE @ WHEN = NULL THEN TRUE WHEN ''s'' THEN TRUE ELSE FALSE END','STRING',1),
                -- No common declaration is proven for this selector.
                ('CASE @ WHEN 1 THEN TRUE WHEN = NULL THEN TRUE WHEN 1e0 THEN TRUE ELSE FALSE END','',0)
            ) AS t(body,declared,sites) LOOP
                q := prefix||'RETURN '||replace(fixture.body,'@',arm)||' AS v';
                ASSERT pg_temp.numeric_comparison('ctx25',q,fixture.declared,fixture.sites),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE
                        CASE WHEN fixture.body LIKE 'CASE%' THEN v IS FALSE ELSE v IS NULL END)=wanted
                        FROM gql.request(q) t(v boolean)),q;
            END LOOP;
            q := prefix||'RETURN CASE '||arm||' WHEN = NULL THEN TRUE
                WHEN = CAST(NULL AS INT32) THEN TRUE ELSE FALSE END AS v';
            ASSERT pg_temp.numeric_comparison('ctx25',q,'INT32',2),q;
            ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GA05','GV07']
               AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=ARRAY['GA05','GV07'],q;
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS FALSE)=wanted
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
END $null_choice_comparisons$;

-- §§20.9 SR 6, 8 c) and 21.2 SR 67. Observe the argument and
-- the aggregate separately from the NULL on the other side. A
-- later WHEN or a signed comparison may prevent the default.
DO $extremum_null_comparisons$
DECLARE
    input record;
    item record;
    agg text;
    arg text;
    peer text;
    q text;
BEGIN
    FOR input IN SELECT * FROM (VALUES ('',1),('MATCH (:SliceRow) ',2),
            ('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)) AS f(prefix,rows) LOOP
        FOREACH agg IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH arg IN ARRAY ARRAY['NULL','(NULL)','NULLIF(NULL,1e0)','COALESCE(NULL,NULL)',
                'CASE WHEN TRUE THEN (NULL) END','CASE 1 WHEN 1 THEN (NULL) END',
                'NULLIF(COALESCE(NULL,NULL),NULL)','COALESCE(NULLIF(NULL,1),NULLIF(NULL,1e0))'] LOOP
                peer := agg||'('||arg||')';
                FOR item IN SELECT * FROM (VALUES
                    ('NULL = @',2),('@ <> (NULL)',2),('COALESCE(NULL,NULL) < @',1),
                    ('@ = MAX(NULL)',2),
                    ('CASE @ WHEN = MAX(NULL) THEN TRUE ELSE FALSE END',2),
                    ('CASE @ WHEN = NULL THEN TRUE ELSE FALSE END',2),
                    ('CASE NULL WHEN = @ THEN TRUE ELSE FALSE END',2),
                    ('CASE NULL WHEN = @ THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',3),
                    ('CASE NULL WHEN = NULL, = @ THEN TRUE ELSE FALSE END',3)
                ) AS t(body,sites) LOOP
                    q := input.prefix||'RETURN '||replace(item.body,'@',peer)||' AS v';
                    ASSERT pg_temp.numeric_comparison('ctx25',q,'DEFAULT EXTREMUM',item.sites),q;
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    ASSERT (SELECT count(*)=input.rows AND count(*) FILTER (WHERE
                        CASE WHEN item.body LIKE 'CASE%' THEN v IS FALSE ELSE v IS NULL END)=input.rows
                        FROM gql.request(q) t(v boolean)),q;
                END LOOP;
            END LOOP;
        END LOOP;
        -- The first two comparisons have typed peers. Check their
        -- argument sites separately below. Normalization and shared
        -- WHENs require separate analysis.
        FOR item IN SELECT * FROM (VALUES
            ('MIN(NULL)=1',NULL),('1=MAX(NULL)',NULL),('MIN(NULL) IS NORMALIZED',NULL),
            ('CASE NULL WHEN = MIN(NULL) THEN TRUE WHEN 1 THEN TRUE ELSE FALSE END',false),
            ('CASE NULL WHEN 1 THEN TRUE WHEN = MAX(NULL) THEN TRUE ELSE FALSE END',false),
            ('CASE MAX(NULL) WHEN = (NULL) THEN TRUE WHEN 1e0 THEN TRUE ELSE FALSE END',false),
            ('CASE NULL WHEN = MIN(NULL) THEN TRUE WHEN = -NULL THEN TRUE ELSE FALSE END',false)
        ) AS t(body,answer) LOOP
            q := input.prefix||'RETURN '||item.body||' AS v';
            IF item.body LIKE 'CASE%' THEN
                ASSERT pg_temp.numeric_comparison('ctx25',q,'',0),q;
            END IF;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT (SELECT count(*)=input.rows AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.answer)=input.rows
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
END $extremum_null_comparisons$;

-- §§19.3, 20.9 SR 6 and 8 c), 21.2 SR 67 a). Check both
-- declarations even on empty input. Neither a Boolean result column
-- nor an unknown truth value distinguishes these cases from ID085.
CREATE FUNCTION pg_temp.extremum_comparison(text,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_extremum_comparison' LANGUAGE C STRICT;
DO $extremum_typed_peers$
DECLARE
    input record;
    peer record;
    extreme text;
    op text;
    lhs boolean;
    q text;
    flags text[];
    n int := 0;
    ordinary int := 0;
BEGIN
    FOR input IN SELECT * FROM (VALUES ('',1),('MATCH (:SliceRow) ',2),
            ('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)) AS f(prefix,rows) LOOP
        FOREACH extreme IN ARRAY ARRAY['MIN(NULL)','MAX((NULL))','MIN((NULL))','MAX(NULL)',
                                       '-MIN(NULL)','+MAX((NULL))','+MIN((NULL))','-MAX(NULL)'] LOOP
            FOR peer IN SELECT * FROM (VALUES
                ('MAX(1)','DECIMAL(131072,0)'),('MIN(1e0)','FLOAT64'),
                ('1/2','DECIMAL(132072,1000)'),('1+2','DECIMAL(131072,0)'),('1e0*2','FLOAT64'),
                ('CHAR_LENGTH(''x'')','INT32'),('COUNT(NULL)','INT64'),('SUM(1)','DECIMAL(131072,0)'),
                ('-MAX(1)','DECIMAL(131072,0)'),('MIN(1/2)','DECIMAL(132072,1000)'),
                ('NULLIF(1,1)','DECIMAL(131072,0)'),('COALESCE(1,2)','DECIMAL(131072,0)'),
                ('CASE WHEN TRUE THEN 1 ELSE 2 END','DECIMAL(131072,0)'),
                ('1','DECIMAL(131072,0)'),('1e0','FLOAT64'),('''abc''','STRING'),
                ('-1','DECIMAL(131072,0)'),('+1e0','FLOAT64'),('1.50','DECIMAL(131074,2)'),
                ('CAST(NULL AS INT)','INT32'),('CAST(NULL AS INT64)','INT64'),
                ('CAST(NULL AS STRING)','STRING'),('CAST(NULL AS STRING(12))','STRING(12)'),
                ('CAST(NULL AS DECIMAL(9,4))','DECIMAL(9,4)'),('CAST(1 AS FLOAT64)','FLOAT64')
            ) AS t(term,declared) LOOP
                CONTINUE WHEN left(extreme,1) IN ('+','-') AND peer.declared LIKE 'STRING%';
                FOREACH op IN ARRAY ARRAY['=','<>','<','>','<=','>='] LOOP
                    FOREACH lhs IN ARRAY ARRAY[false,true] LOOP
                        q := input.prefix||'RETURN '||CASE WHEN lhs THEN extreme||op||peer.term
                            ELSE peer.term||op||extreme END||' AS v';
                        flags := ARRAY(SELECT feature_id FROM gql.flag(q));
                        ASSERT flags=ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25')),q;
                        IF peer.term LIKE 'CAST%' THEN
                            ASSERT flags=CASE peer.declared
                                WHEN 'INT64' THEN ARRAY['GA05','GV12']
                                WHEN 'STRING(12)' THEN ARRAY['GA05','GV31']
                                WHEN 'DECIMAL(9,4)' THEN ARRAY['GA05','GV17','GV09']
                                WHEN 'FLOAT64' THEN ARRAY['GA05','GV24']
                                ELSE ARRAY['GA05'] END,q;
                        ELSIF peer.term='1.50' THEN
                            ASSERT flags=ARRAY['GL04'],q;
                        ELSE
                            ASSERT cardinality(flags)=0,q;
                            ordinary := ordinary+1;
                        END IF;
                        ASSERT pg_temp.extremum_comparison(q,peer.declared),q;
                        ASSERT (SELECT count(*)=input.rows AND count(v)=0
                                FROM gql.request(q) t(v boolean)),q;
                        n := n+1;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=9024 AND ordinary=6720;
END $extremum_typed_peers$;

-- §§19.3, 20.9 SR 8 c), 20.21 SR 2–3 and 21.2 SR 67.
-- Look for a concrete numeric type across both operands before
-- rejecting the arithmetic. Bare extrema alone still compare as BOOL.
DO $extremum_arithmetic_comparisons$
DECLARE
    input record;
    item record;
    peer record;
    op text;
    reverse_order boolean;
    q text;
    detail text;
    rejected int := 0;
    accepted int := 0;
BEGIN
    FOR input IN SELECT * FROM (VALUES ('',1),('MATCH (:SliceRow) ',2),
            ('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)) AS f(prefix,rows) LOOP
        FOR item IN SELECT * FROM (VALUES
            ('-MIN(NULL)',true,false),('+MAX((NULL))',true,false),
            ('NULL+MIN(NULL)',true,false),('MAX(NULL)*MIN(NULL)',true,false),
            ('MIN(NULL)+NULL',true,false),('MIN(NULLIF(NULL,1))/NULL',true,false),
            ('-MIN(COALESCE(NULL,NULL))',true,false),('-NULL',true,false),
            ('MIN(NULL)',false,false),('-MIN(NULLIF(1,1))',true,true),('MIN(NULL)+1',true,true)
        ) AS terms(expr,arithmetic,typed) LOOP
            FOR peer IN SELECT * FROM (VALUES
                ('NULL',false,false),('MAX(NULL)',false,false),('-NULL',true,false),
                ('1',false,true),('NULLIF(NULL,1)',false,false),('MAX(1)',false,true)
            ) AS terms(expr,arithmetic,typed) LOOP
                FOREACH op IN ARRAY ARRAY['=','<>','<','>','<=','>='] LOOP
                    FOREACH reverse_order IN ARRAY ARRAY[false,true] LOOP
                        q := input.prefix||'RETURN '||CASE WHEN reverse_order
                            THEN peer.expr||' '||op||' '||item.expr
                            ELSE item.expr||' '||op||' '||peer.expr END||' AS v';
                        ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
                            AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                        IF (item.arithmetic OR peer.arithmetic) AND NOT (item.typed OR peer.typed) THEN
                            BEGIN
                                PERFORM FROM gql.request(q) t(v boolean);
                                RAISE EXCEPTION 'accepted comparison without numeric context in %',q;
                            EXCEPTION WHEN SQLSTATE '42000' THEN
                                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                                ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                                    AND detail='Status: error: syntax error or access rule violation',q;
                            END;
                            rejected := rejected+1;
                        ELSE
                            ASSERT (SELECT count(*)=input.rows AND count(v)=0
                                    FROM gql.request(q) t(v boolean)),q;
                            accepted := accepted+1;
                        END IF;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT accepted=1584 AND rejected=1584;
END $extremum_arithmetic_comparisons$;

-- A typed argument already supplies its own domain. Even a second
-- typed NULL cannot make the incompatible families comparable.
DO $extremum_fixed_arguments$
DECLARE
    agg text;
    pair record;
    op text;
    lhs boolean;
    extreme text;
    q text;
    flags text[];
    n int := 0;
BEGIN
    FOREACH agg IN ARRAY ARRAY['MIN','MAX'] LOOP
        FOR pair IN SELECT * FROM (VALUES
            ('INT','1e0',true),('STRING(12)','''abc''',true),
            ('INT','CAST(NULL AS STRING)',false),('STRING','CAST(NULL AS INT)',false)
        ) AS t(target,term,compatible) LOOP
            extreme := agg||'(CAST(NULL AS '||pair.target||'))';
            FOREACH op IN ARRAY ARRAY['=','<>','<','>','<=','>='] LOOP
                FOREACH lhs IN ARRAY ARRAY[false,true] LOOP
                    q := 'RETURN '||CASE WHEN lhs THEN extreme||op||pair.term
                        ELSE pair.term||op||extreme END||' AS v';
                    flags := ARRAY(SELECT feature_id FROM gql.flag(q));
                    ASSERT flags=ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25')),q;
                    ASSERT flags=CASE WHEN NOT pair.compatible THEN ARRAY['GA05','GA05','GA04']
                        WHEN pair.target='INT' THEN ARRAY['GA05'] ELSE ARRAY['GA05','GV31'] END,q;
                    IF pair.compatible THEN
                        ASSERT (SELECT count(*)=1 AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
                    ELSE
                        BEGIN
                            PERFORM FROM gql.request(q) t(v boolean);
                            RAISE EXCEPTION 'accepted incompatible comparison %',q;
                        EXCEPTION WHEN SQLSTATE '42000' THEN
                            ASSERT SQLERRM='GQL comparison operands have incompatible types',q;
                        END;
                    END IF;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=96;
END $extremum_fixed_arguments$;

-- §§19.5, 20.9 SR 6 and 8 c), 20.20 SR 3 and 21.2 SR 67.
-- IS NULL gives no context. A truth test needs a Boolean. Both
-- must resolve the untyped operand before exposing the predicate.
DO $extremum_null_tests$
DECLARE
    input record;
    fn text;
    arg text;
    item record;
    q text;
    n int := 0;
BEGIN
    FOR input IN SELECT * FROM (VALUES ('',1),('MATCH (:SliceRow) ',2),
            ('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)) AS f(prefix,rows) LOOP
        FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH arg IN ARRAY ARRAY['NULL','(NULL)','COALESCE(NULL,NULL)','NULLIF(NULL,1)'] LOOP
                FOR item IN SELECT * FROM (VALUES
                    ('# IS NULL',true),('# IS NOT NULL',false),
                    ('# IS TRUE',false),('# IS NOT TRUE',true),
                    ('# IS FALSE',false),('# IS NOT FALSE',true),
                    ('# IS UNKNOWN',true),('# IS NOT UNKNOWN',false),
                    ('CASE WHEN # IS NULL THEN TRUE ELSE FALSE END',true),
                    ('CASE WHEN # IS NOT NULL THEN TRUE ELSE FALSE END',false),
                    ('CASE # WHEN IS NULL THEN TRUE ELSE FALSE END',true)
                ) t(body,answer) LOOP
                    q := input.prefix||'RETURN '||replace(item.body,'#',fn||'('||arg||')')||' AS v';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    ASSERT pg_temp.numeric_comparison('ctx25',q,'DEFAULT EXTREMUM',1),q;
                    ASSERT (SELECT count(*)=input.rows AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.answer)=input.rows
                            FROM gql.request(q) t(v boolean)),q;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=352,n;
END $extremum_null_tests$;

-- §20.9 SR 8 c). An explicit Boolean peer and the default
-- declaration agree, including for a typed UNKNOWN on either side.
DO $extremum_boolean_peers$
DECLARE
    input record;
    fn text;
    arg text;
    peer text;
    op text;
    rev boolean;
    agg text;
    q text;
    n int := 0;
BEGIN
    FOR input IN SELECT * FROM (VALUES ('',1),('MATCH (:SliceRow) ',2),
            ('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)) AS f(prefix,rows) LOOP
        FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH arg IN ARRAY ARRAY['NULL','(NULL)','COALESCE(NULL,NULL)','NULLIF(NULL,1)'] LOOP
                agg := fn||'('||arg||')';
                FOREACH peer IN ARRAY ARRAY['TRUE','FALSE','UNKNOWN','NOT FALSE'] LOOP
                    FOREACH op IN ARRAY ARRAY['=','<>','<','>='] LOOP
                        FOREACH rev IN ARRAY ARRAY[false,true] LOOP
                            q := input.prefix||'RETURN '||CASE WHEN rev THEN '('||peer||')'||op||agg
                                 ELSE agg||op||'('||peer||')' END||' AS v';
                            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                            ASSERT pg_temp.numeric_comparison('ctx25',q,'DEFAULT EXTREMUM',
                                CASE WHEN peer='UNKNOWN' THEN 2 ELSE 1 END),q;
                            ASSERT (SELECT count(*)=input.rows AND count(v)=0
                                    FROM gql.request(q) t(v boolean)),q;
                            n := n+1;
                        END LOOP;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=1024,n;
END $extremum_boolean_peers$;

CREATE FUNCTION pg_temp.extremum_sort_key(text,text,text,boolean,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_input_sort_key' LANGUAGE C STRICT;
DO $nested_extremum_tests$
DECLARE
    input record;
    key_test record;
    result_test record;
    fn text;
    arg text;
    reduction text;
    child text;
    q text;
    nested boolean;
    n int := 0;
BEGIN
    FOR input IN SELECT * FROM (VALUES
            ('MATCH (:SliceRow)',2),
            ('MATCH (:SliceEmpty)',0),
            ('OPTIONAL MATCH (:SliceEmpty)',1)
    ) t(prefix,nrows) LOOP
        FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH arg IN ARRAY ARRAY['NULL','(NULL)','COALESCE(NULL,NULL)','NULLIF(NULL,1)'] LOOP
                reduction := fn||'('||arg||')';
                FOR key_test IN SELECT * FROM (VALUES
                        ('#',true),('# IS NULL',false),('# IS UNKNOWN',false)
                ) t(body,nullable) LOOP
                    FOR result_test IN SELECT * FROM (VALUES
                            ('# IS NULL',true),('# IS NOT UNKNOWN',false),
                            ('CASE WHEN # IS NOT NULL THEN TRUE ELSE FALSE END',false),
                            ('CASE WHEN # IS UNKNOWN THEN TRUE ELSE FALSE END',true)
                    ) t(body,answer) LOOP
                        child := input.prefix||' ORDER BY '||replace(key_test.body,'#',reduction)
                                 ||' RETURN '||replace(result_test.body,'#',reduction)||' AS v';
                        FOREACH nested IN ARRAY ARRAY[false,true] LOOP
                            q := CASE WHEN nested THEN 'RETURN EXISTS { '||child||' } AS hit'
                                      ELSE child END;
                            ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
                               AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                            ASSERT pg_temp.extremum_sort_key('ctx25',q,'BOOLEAN DATA',
                                                             key_test.nullable,'DEFAULT EXTREMUM'),q;
                            ASSERT pg_temp.numeric_comparison('ctx25',q,'DEFAULT EXTREMUM',1),q;
                            IF nested THEN
                                ASSERT (SELECT count(*)=1 AND bool_and(hit IS NOT DISTINCT FROM (input.nrows>0))
                                        FROM gql.request(q) t(hit boolean)),q;
                            ELSE
                                ASSERT (SELECT count(*)=input.nrows AND count(*) FILTER
                                        (WHERE v IS NOT DISTINCT FROM result_test.answer)=input.nrows
                                        FROM gql.request(q) t(v boolean)),q;
                            END IF;
                            n := n+1;
                        END LOOP;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=576,n;
END $nested_extremum_tests$;
DROP FUNCTION pg_temp.extremum_sort_key(text,text,text,boolean,text);

-- §§20.7, 20.9 SR 8 c), 20.20 SR 3 and 21.2 SR 67. The truth
-- operand is nullable even when a searched CASE never selects it.
DO $logical_extrema$
DECLARE
    src record;
    fn text;
    arg text;
    item record;
    q text;
    n int := 0;
BEGIN
    FOR src IN SELECT * FROM (VALUES ('',1),('MATCH (:SliceRow) ',2),
            ('MATCH (:SliceEmpty) ',0),('OPTIONAL MATCH (:SliceEmpty) ',1)) AS f(prefix,rows) LOOP
        FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH arg IN ARRAY ARRAY['NULL','(NULL)','COALESCE(NULL,NULL)','NULLIF(NULL,1)'] LOOP
                FOR item IN SELECT * FROM (VALUES
                    ('NOT #',NULL::boolean),('# AND TRUE',NULL),('TRUE AND #',NULL),
                    ('# OR FALSE',NULL),('FALSE OR #',NULL),
                    ('CASE WHEN # THEN TRUE ELSE FALSE END',false),
                    ('CASE WHEN # THEN TRUE WHEN FALSE THEN FALSE ELSE FALSE END',false),
                    ('CASE WHEN FALSE THEN TRUE WHEN # THEN FALSE WHEN TRUE THEN TRUE ELSE FALSE END',true),
                    ('CASE WHEN FALSE THEN TRUE WHEN # THEN TRUE ELSE FALSE END',false),
                    ('CASE WHEN TRUE THEN TRUE WHEN # THEN FALSE ELSE FALSE END',true),
                    ('CASE WHEN FALSE AND # THEN TRUE ELSE FALSE END',false),
                    ('CASE WHEN TRUE OR # THEN FALSE ELSE TRUE END',false),
                    ('CASE # WHEN TRUE THEN TRUE ELSE FALSE END',false),
                    ('CASE TRUE WHEN # THEN TRUE ELSE FALSE END',false),
                    ('CASE # WHEN IS NULL THEN TRUE WHEN TRUE THEN FALSE ELSE TRUE END',true),
                    ('CASE # WHEN TRUE THEN TRUE WHEN FALSE THEN FALSE ELSE FALSE END',false),
                    ('CASE # WHEN # THEN TRUE WHEN TRUE THEN TRUE ELSE FALSE END',false),
                    ('CASE WHEN # THEN FALSE WHEN NOT # THEN FALSE ELSE TRUE END',true)
                ) t(body,answer) LOOP
                    q := src.prefix||'RETURN '||replace(item.body,'#',fn||'('||arg||')')||' AS v';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    ASSERT pg_temp.numeric_comparison('ctx25',q,'BOOLEAN EXTREMA',
                        length(item.body)-length(replace(item.body,'#',''))),q;
                    ASSERT (SELECT count(*)=src.rows AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.answer)=src.rows
                            FROM gql.request(q) t(v boolean)),q;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=576,n;
END $logical_extrema$;

-- §§20.7, 20.21 and 21.2 SR 67. A NULL-only result arm does
-- not erase the declaration supplied by the other arm. Test that
-- declaration separately from the value and the SQL result carrier.
DO $outer_numeric_choices$
DECLARE
    prefix text;
    arm text;
    form text;
    op text;
    expr text;
    cmp text;
    q text;
    decl text;
    wanted int;
    answer int;
    detail text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOREACH arm IN ARRAY ARRAY[
            'NULL','(NULL)','NULLIF(NULL,1)','COALESCE(NULL,NULL)',
            'CASE WHEN TRUE THEN (NULL) END','CASE 0 WHEN 1 THEN (NULL) ELSE NULL END','NULLIF(1,1)'
        ] LOOP
            FOREACH form IN ARRAY ARRAY['COALESCE(@,1)','CASE WHEN FALSE THEN @ ELSE 1 END','COALESCE(@,1e0)'] LOOP
                decl := CASE WHEN form='COALESCE(@,1e0)' THEN 'FLOAT64' ELSE 'DECIMAL(131072,0)' END;
                FOREACH op IN ARRAY ARRAY['%s','(%s)+1','1*(%s)'] LOOP
                    expr := format(op,replace(form,'@',arm));
                    answer := CASE WHEN op='(%s)+1' THEN 2 ELSE 1 END;
                    q := prefix||'RETURN '||expr||' AS v';
                    IF decl='FLOAT64' THEN
                        ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v=answer)=wanted
                                FROM gql.request(q) t(v float8)),q;
                    ELSE
                        ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v=answer AND scale(v)=0)=wanted
                                FROM gql.request(q) t(v numeric)),q;
                    END IF;
                    FOREACH cmp IN ARRAY ARRAY['NULL = (%s)','(%s) = NULL',
                        'CASE NULL WHEN = (%s) THEN TRUE ELSE FALSE END','NULLIF(NULL,(%s))'] LOOP
                        -- A top-level NULLIF exposes only its own comparison.
                        -- Wrapping it in IS NULL would also count inner NULLIFs.
                        q := prefix||'RETURN '||format(cmp,expr)||' AS v';
                        ASSERT pg_temp.numeric_comparison('ctx25',q,decl,1),q;
                        IF cmp LIKE 'NULLIF%' THEN
                            q := prefix||'RETURN '||format(cmp,expr)||' IS NULL AS v';
                        END IF;
                        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                        ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM
                                CASE WHEN cmp LIKE 'CASE%' THEN false WHEN cmp LIKE 'NULLIF%' THEN true END)=wanted
                                FROM gql.request(q) t(v boolean)),q;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
        -- With no material input ID085 supplies BOOLEAN for direct
        -- comparisons. An explicit cast supplies its own declaration.
        q := prefix||'RETURN NULL = (NULL) AS v';
        ASSERT pg_temp.numeric_comparison('ctx25',q,'BOOLEAN',2),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
        ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
        q := prefix||'RETURN (NULL) = CAST(NULL AS INT32) AS v';
        ASSERT pg_temp.numeric_comparison('ctx25',q,'INT32',2),q;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GA05','GV07']
           AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=ARRAY['GA05','GV07'],q;
        ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
        -- The default cannot establish a numeric input even on empty rows.
        q := prefix||'RETURN NULL = (NULL+NULL) AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'accepted untyped arithmetic in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                AND detail='Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
END $outer_numeric_choices$;

-- The comparator inside NULLIF supplies no type to the implicit
-- ELSE. Check the other result's declaration in both positions.
DO $outer_choice_domains$
DECLARE
    prefix text;
    arm text;
    form text;
    sample record;
    q text;
    wanted int;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['MATCH (n:SliceRow) ','MATCH (n:SliceEmpty) '] LOOP
        wanted := CASE WHEN prefix='MATCH (n:SliceRow) ' THEN 2 ELSE 0 END;
        FOREACH arm IN ARRAY ARRAY['NULLIF(NULL,1e0)','NULLIF(NULL,TRUE)','COALESCE(NULL,NULL)'] LOOP
            FOREACH form IN ARRAY ARRAY['COALESCE(@,%)','CASE 1 WHEN 0 THEN % ELSE @ END'] LOOP
                FOR sample IN SELECT * FROM (VALUES
                    ('1','DECIMAL(131072,0)'),('1/1','DECIMAL(132072,1000)'),('1e0','FLOAT64'),
                    ('TRUE','BOOLEAN'),('"z"','STRING'),('n.x','IV011'),
                    ('COALESCE(n.x,1)','IV011 | DECIMAL(131072,0)')
                ) AS t(body,decl) LOOP
                    q := prefix||'RETURN NULL = ('||replace(replace(form,'@',arm),'%',sample.body)||') AS v';
                    ASSERT pg_temp.numeric_comparison('ctx25',q,sample.decl,1),q;
                    ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $outer_choice_domains$;

DO $approximate_context$
DECLARE
    prefix text;
    expr text;
    template text;
    q text;
    wanted int;
    n int;
    suffix text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOREACH expr IN ARRAY ARRAY['NULL+1e0','1e0 - (NULL)','(-NULL)*1e0','1e0/(+(NULL))',
                                    '(NULL+1)*1e0','NULL+(1*1e0)','NULL*NULLIF(1e0,1e0)',
                                    'NULLIF(1,1)*1e0','1e0+NULLIF(NULL,1)',
                                    'COALESCE(NULL,NULL)-1e0','1e0*(CASE WHEN TRUE THEN (NULL) END)',
                                    '(CASE 1 WHEN 1 THEN (NULL) END)/1e0',
                                    '1e0+COALESCE(NULLIF(NULL,1),NULL)'] LOOP
            FOREACH template IN ARRAY ARRAY['NULL=(%s)','(%s)=(NULL)',
                'CASE NULL WHEN = (%s) THEN TRUE ELSE FALSE END',
                'NULLIF(NULL,(%s)) IS NULL','NULLIF((%s),NULL) IS NULL'] LOOP
                q := prefix||format('RETURN '||template||' AS v',expr);
                ASSERT pg_temp.numeric_comparison('ctx25',q,'FLOAT64',1),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM
                    CASE WHEN template LIKE 'CASE%' THEN false WHEN template LIKE 'NULLIF%' THEN true END)=wanted
                    FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
        q := prefix||'RETURN CASE NULL WHEN = (NULL+1e0) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v';
        ASSERT pg_temp.numeric_comparison('ctx25',q,'FLOAT64',2),q;
        ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE NOT v)=wanted FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- The implicit equality in NULLIF cannot supply an approximate
    -- result. Only an independently typed arithmetic input can.
    q := 'RETURN NULL=(NULLIF(NULL,1e0)+1) AS v';
    ASSERT pg_temp.numeric_comparison('ctx25',q,'DECIMAL(131072,0)',1),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    FOREACH n IN ARRAY ARRAY[254,255,256] LOOP
        FOREACH suffix IN ARRAY ARRAY[repeat('+NULL',n),repeat('*NULL',n)] LOOP
            FOREACH expr IN ARRAY ARRAY['1e0'||suffix,'NULL'||left(suffix,-4)||'1e0'] LOOP
                q := format('MATCH (:SliceRow) ORDER BY %s RETURN %s AS v',expr,expr);
                ASSERT pg_temp.dyadic_replay(q,n>=255,'FLOAT64'),q;
                ASSERT (SELECT count(*)=2 AND count(v)=0 FROM gql.request(q) t(v double precision)),q;
                q := format('RETURN (NULL)=(%s) AS v',expr);
                ASSERT pg_temp.numeric_comparison('ctx25',q,'FLOAT64',1),q;
                ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $approximate_context$;

-- §§20.21 SR 1 and 21.2 SR 67. Check the arithmetic heading separately
-- from the NULL on the other side of the outer comparison.
CREATE FUNCTION pg_temp.arithmetic_heading(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_aggregate_site' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.numeric_comparison(text,text,text,integer,gql.parameter[],text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_comparison_null_sites' LANGUAGE C STRICT;
DO $exact_arithmetic_context$
DECLARE
    prefix text;
    expr text;
    decl text;
    inner_decl text;
    template text;
    q text;
    wanted int;
    n int;
    suffix text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOR expr,decl IN VALUES
            ('1+NULL','DECIMAL(131072,0)'), ('(NULL)-1','DECIMAL(131072,0)'),
            ('(-NULL)*1','DECIMAL(131072,0)'), ('1/(+(NULL))','DECIMAL(132072,1000)'),
            ('-(1+NULL)','DECIMAL(131072,0)'), ('1+COALESCE(NULL,NULL)','DECIMAL(131072,0)'),
            ('(CASE WHEN TRUE THEN (NULL) END)/1','DECIMAL(132072,1000)'),
            ('(1/NULL)*1.0','DECIMAL(132073,1001)'), ('(1.00*NULL)/1','DECIMAL(132072,1000)'),
            ('CAST(NULL AS INT32)+1','DECIMAL(131072,0)'), ('1e0+NULL','FLOAT64')
        LOOP
            q := prefix||format('RETURN (%s) AS v',expr);
            ASSERT pg_temp.arithmetic_heading('USE ctx25 '||q,decl,true),q;
            FOREACH template IN ARRAY ARRAY['NULL=(%s)','(%s)=(NULL)',
                'CASE NULL WHEN = (%s) THEN TRUE ELSE FALSE END',
                'NULLIF(NULL,(%s)) IS NULL','NULLIF((%s),NULL) IS NULL'] LOOP
                q := prefix||format('RETURN '||template||' AS v',expr);
                ASSERT pg_temp.numeric_comparison('ctx25',q,decl,1),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04')
                   AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25') WHERE feature_id='GA04'),q;
                ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM
                    CASE WHEN template LIKE 'CASE%' THEN false WHEN template LIKE 'NULLIF%' THEN true END)=wanted
                    FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
        FOR expr,decl,inner_decl IN VALUES
            ('NULLIF(NULL,1e0)+1','DECIMAL(131072,0)','FLOAT64'),
            ('1.00*NULLIF(NULL,1.000)','DECIMAL(131074,2)','DECIMAL(131075,3)'),
            ('1e0+NULLIF(NULL,CAST(1 AS INT32))','FLOAT64','INT32')
        LOOP
            q := prefix||format('RETURN (%s) AS v',expr);
            ASSERT pg_temp.arithmetic_heading('USE ctx25 '||q,decl,true),q;
            FOREACH template IN ARRAY ARRAY['NULL=(%s)','(%s)=(NULL)'] LOOP
                q := prefix||format('RETURN '||template||' AS v',expr);
                ASSERT pg_temp.numeric_comparison('ctx25',q,decl,1,'{}',inner_decl),q;
                ASSERT (SELECT count(*)=wanted AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
        q := prefix||'RETURN CASE NULL WHEN = (NULL+1) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v';
        ASSERT pg_temp.numeric_comparison('ctx25',q,'DECIMAL(131072,0)',2),q;
        q := prefix||'RETURN CASE NULL WHEN = (NULL+1) THEN TRUE WHEN = (1/NULL) THEN TRUE ELSE FALSE END AS v';
        ASSERT pg_temp.numeric_comparison('ctx25',q,'',0),q;
    END LOOP;
    -- An open operand can still be approximate.
    FOREACH expr IN ARRAY ARRAY['n.x+(1+NULL)','(n.x+1)+NULL','n.x+(1/NULL)'] LOOP
        q := format('MATCH (n:SliceRow) RETURN NULL=(%s) AS v',expr);
        ASSERT pg_temp.numeric_comparison('ctx25',q,'',0),q;
    END LOOP;
    FOREACH n IN ARRAY ARRAY[254,255,256] LOOP
        FOREACH suffix IN ARRAY ARRAY[repeat('+NULL',n),repeat('*NULL',n)] LOOP
            FOREACH expr IN ARRAY ARRAY['1'||suffix,'NULL'||left(suffix,-4)||'1'] LOOP
                q := format('MATCH (:SliceRow) ORDER BY %s RETURN %s AS v',expr,expr);
                ASSERT pg_temp.dyadic_replay(q,n>=255,'DECIMAL(131072,0)'),q;
                q := format('RETURN (NULL)=(%s) AS v',expr);
                ASSERT pg_temp.numeric_comparison('ctx25',q,'DECIMAL(131072,0)',1),q;
                ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $exact_arithmetic_context$;
DROP FUNCTION pg_temp.numeric_comparison(text,text,text,integer,gql.parameter[],text);

-- §§20.7 SR 5, 21.2 SR 67 and 22.19 SR 4. A sibling can establish
-- a numeric family, but every result arm contributes to the scale.
DO $numeric_choice_context$
DECLARE
    prefix text;
    item record;
    expr text;
    form text;
    q text;
    wanted int;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END;
        FOR item IN SELECT * FROM (VALUES
            ('CASE WHEN TRUE THEN +NULL ELSE 1 END','DECIMAL(131072,0)'),
            ('CASE 0 WHEN 1 THEN 1 ELSE -NULL END','DECIMAL(131072,0)'),
            ('CASE WHEN TRUE THEN NULL+NULL ELSE 1/1 END','DECIMAL(132072,1000)'),
            ('CASE 1 WHEN 1 THEN NULL*NULL ELSE 1e0 END','FLOAT64'),
            ('CASE WHEN TRUE THEN NULLIF(-NULL,1e0) ELSE 1 END','DECIMAL(131072,0)'),
            ('CASE WHEN TRUE THEN NULL/NULL ELSE 1 END','DECIMAL(132072,1000)'),
            ('CASE 0 WHEN 1 THEN 1 ELSE NULLIF(NULL/NULL,1e0) END','DECIMAL(132072,1000)'),
            ('CASE WHEN FALSE THEN 1 ELSE (NULL/NULL)*(NULL/NULL) END','DECIMAL(133072,2000)'),
            ('CASE WHEN TRUE THEN COALESCE(NULL,-NULL) ELSE 1e0 END','FLOAT64'),
            ('CASE 1 WHEN 1 THEN CASE WHEN TRUE THEN -NULL END ELSE 1 END','DECIMAL(131072,0)'),
            ('CASE WHEN TRUE THEN NULL/NULL ELSE 1e0 END','FLOAT64'),
            ('CASE WHEN TRUE THEN (NULL) ELSE 1 END','DECIMAL(131072,0)')
        ) AS t(body,decl) LOOP
            FOREACH expr IN ARRAY ARRAY[item.body,'1+('||item.body||')','('||item.body||')*1'] LOOP
                q := prefix||format('RETURN (%s) AS v',expr);
                ASSERT pg_temp.arithmetic_heading('USE ctx25 '||q,item.decl,true),q;
                FOREACH form IN ARRAY ARRAY['NULL=(%s)','(%s)=(NULL)',
                    'CASE NULL WHEN = (%s) THEN TRUE ELSE FALSE END',
                    'NULLIF(NULL,(%s)) IS NULL','NULLIF((%s),NULL) IS NULL'] LOOP
                    q := prefix||format('RETURN '||form||' AS v',expr);
                    ASSERT pg_temp.numeric_comparison('ctx25',q,item.decl,1),q;
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM
                        CASE WHEN form LIKE 'CASE%' THEN false WHEN form LIKE 'NULLIF%' THEN true END)=wanted
                        FROM gql.request(q) t(v boolean)),q;
                END LOOP;
            END LOOP;
        END LOOP;
        FOREACH expr IN ARRAY ARRAY['CASE WHEN TRUE THEN -NULL ELSE (NULL) END',
            'CASE 1 WHEN 1 THEN NULL/NULL ELSE -NULL END','CASE WHEN FALSE THEN NULL ELSE NULL*NULL END'] LOOP
            q := prefix||format('RETURN NULL=(%s) AS v',expr);
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted arithmetic without a numeric declaration in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM='GQL arithmetic requires numeric operands',q;
            END;
        END LOOP;
    END LOOP;
END $numeric_choice_context$;
DROP FUNCTION pg_temp.arithmetic_heading(text,text,boolean);

-- §§5.3.2.4 and 19.4. A child must be well typed even if its
-- projected value is discarded, no row survives or evaluation skips it.
DO $exists_numeric_inputs$
DECLARE
    item text;
    clause text;
    outer_form text;
    q text;
    detail text;
    long_query text;
BEGIN
    FOREACH item IN ARRAY ARRAY['NULL=(NULL+NULL)','(NULL*(NULL))=(NULL)',
        '(-NULL) IS NULL','NOT (NULL=(NULL/NULL))','TRUE OR NULL=(NULL+NULL)',
        'CASE WHEN NULL=(NULL-NULL) THEN TRUE ELSE FALSE END',
        'COALESCE(NULL+NULL,1)=1','NULLIF(NULL+NULL,1) IS NULL'] LOOP
        FOREACH clause IN ARRAY ARRAY['RETURN %s AS h',
            'MATCH (:SliceEmpty) RETURN %s AS h',
            'MATCH (:SliceRow) WHERE %s RETURN TRUE AS h',
            'MATCH (:SliceRow) MATCH (:SliceEmpty) WHERE %s RETURN TRUE AS h',
            'RETURN EXISTS { RETURN %s AS h } AS inner_hit'] LOOP
            FOREACH outer_form IN ARRAY ARRAY['RETURN EXISTS { %s } AS v',
                'MATCH (:SliceEmpty) RETURN EXISTS { %s } AS v',
                'RETURN CASE WHEN TRUE THEN TRUE ELSE EXISTS { %s } END AS v',
                'RETURN 1/0=0 OR EXISTS { %s } AS v'] LOOP
                q := format(outer_form,format(clause,item));
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'accepted invalid child %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM='GQL arithmetic requires numeric operands' AND
                        detail='Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
    -- A later child cannot borrow an earlier numeric input.
    long_query := 'MATCH (:SliceEmpty) RETURN COALESCE(' ||
        repeat('NULLIF(EXISTS { RETURN NULL=(NULL+1) AS h },TRUE),',520) ||
        'EXISTS { RETURN NULL=(NULL+%s) AS h }) AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.request(format(long_query,'2')) t(v boolean));
    BEGIN
        PERFORM FROM gql.request(format(long_query,'NULL')) t(v boolean);
        RAISE EXCEPTION 'accepted untyped arithmetic in the final child';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM='GQL arithmetic requires numeric operands';
    END;
    FOREACH item IN ARRAY ARRAY['NULL=(NULL+1)','(NULLIF(1,1)*NULL)=(NULL)',
                                'COALESCE(NULL+1,1)=1','NULLIF(NULL+1,1) IS NULL'] LOOP
        q := format('RETURN EXISTS { RETURN %s AS h } AS v',item);
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    q := 'RETURN EXISTS { RETURN 1/0 AS h } AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:SliceEmpty) '||q) t(v boolean));
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'lost a reached division by zero';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END $exists_numeric_inputs$;

-- §20.7 SR 2 (Cor.1). Compare the same operands before and after
-- expanding the selector. An independent WHEN can supply a type.
DO $when_arithmetic$
DECLARE
    arg text;
    e text;
    pattern text;
    q text;
    detail text;
BEGIN
    FOREACH arg IN ARRAY ARRAY['NULL+NULL','-NULL','NULL*(NULL)','NULL/NULL'] LOOP
        FOREACH e IN ARRAY ARRAY['NULL=(%s)','(%s)=(NULL)','(-NULL)=(%s)',
            'CASE NULL WHEN = (%s) THEN TRUE ELSE FALSE END',
            'CASE WHEN NULL=(%s) THEN TRUE ELSE FALSE END',
            'CASE NULL WHEN IS NULL THEN TRUE WHEN = (%s) THEN TRUE ELSE FALSE END',
            'CASE NULL WHEN = (NULL), = (%s) THEN TRUE ELSE FALSE END',
            'CASE NULL WHEN = (%s) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',
            '(CASE WHEN TRUE THEN NULL=(%s) ELSE FALSE END) IS NULL',
            '(CASE WHEN TRUE THEN (+NULL)=(%s) ELSE FALSE END) IS NULL'] LOOP
            FOREACH pattern IN ARRAY ARRAY[
                'RETURN %s AS v',
                'MATCH (:SliceEmpty) RETURN DISTINCT %s AS v',
                'MATCH (:SliceRow) WHERE %s MATCH (:SliceEmpty) RETURN TRUE AS v',
                'MATCH (:SliceEmpty) MATCH (:SliceRow) WHERE TRUE OR %s RETURN TRUE AS v',
                'MATCH (:SliceEmpty) ORDER BY %s RETURN TRUE AS v',
                'RETURN COUNT(%s) IS NULL AS v',
                'RETURN EXISTS { MATCH (:SliceEmpty) WHERE %s RETURN TRUE AS hit } AS v',
                'RETURN %s OR EXISTS { RETURN TRUE AS hit } AS v'] LOOP
                q := format(pattern,format(e,arg));
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'accepted comparison without a numeric input %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM='GQL arithmetic requires numeric operands' AND
                        detail='Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
    -- These are acceptance controls only. The selector's declaration
    -- in a mixed comparison list is a separate inference question.
    FOREACH e IN ARRAY ARRAY[
        'CASE NULL WHEN = (NULL) THEN TRUE ELSE FALSE END',
        'CASE NULL WHEN = (NULL+1e0) THEN TRUE ELSE FALSE END',
        'CASE NULL WHEN = (-CAST(NULL AS INT32)) THEN TRUE ELSE FALSE END',
        'CASE NULL WHEN = (NULL+NULL) THEN TRUE WHEN 1 THEN TRUE ELSE FALSE END',
        'CASE NULL WHEN 1 THEN TRUE WHEN = (NULL+NULL) THEN TRUE ELSE FALSE END',
        'CASE NULL WHEN = (-NULL), 1 THEN TRUE ELSE FALSE END',
        'CASE 1 WHEN = (NULL+NULL) THEN TRUE ELSE FALSE END'] LOOP
        q := 'RETURN '||e||' AS v';
        ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $when_arithmetic$;

-- §§19.5 and 20.7 SR 1–2. Each nonfinal COALESCE argument appears
-- in a null test independent of the selector, WHEN and result types.
DO $selector_choices$
DECLARE
    arg text;
    choice text;
    predicate text;
    site text;
    q text;
    detail text;
    prefix text;
    wanted int;
BEGIN
    FOREACH arg IN ARRAY ARRAY['NULL+NULL','-NULL'] LOOP
        FOREACH choice IN ARRAY ARRAY[
            format('COALESCE(%s,1)',arg),
            format('CASE WHEN NOT (%1$s) IS NULL THEN %1$s ELSE 1 END',arg),
            format('COALESCE(1,%s,1e0)',arg),
            format('NULLIF(COALESCE(%s,1),1)',arg),
            format('COALESCE(1+COALESCE(%s,1),1)',arg),
            format('CASE WHEN TRUE THEN 1 ELSE COALESCE(%s,1) END',arg)
        ] LOOP
            FOREACH predicate IN ARRAY ARRAY[
                'CASE %s WHEN = (NULL) THEN TRUE ELSE FALSE END',
                'CASE %s WHEN IS NULL THEN TRUE ELSE FALSE END',
                'CASE NULL WHEN %s THEN TRUE ELSE FALSE END',
                'CASE 1 WHEN 1 THEN TRUE WHEN = (%s) THEN TRUE ELSE FALSE END',
                'CASE 1 WHEN 1, %s THEN TRUE ELSE FALSE END',
                'CASE NULL WHEN IS NULL THEN TRUE WHEN = (1+(%s)) THEN TRUE ELSE FALSE END',
                'CASE WHEN (%s)=(NULL) THEN TRUE ELSE FALSE END',
                '(%s) IS NULL'
            ] LOOP
                FOREACH site IN ARRAY ARRAY[
                    'RETURN %s AS v',
                    'MATCH (:SliceEmpty) RETURN DISTINCT %s AS v',
                    'MATCH (:SliceRow) WHERE %s RETURN TRUE AS v',
                    'MATCH (:SliceEmpty) ORDER BY %s RETURN TRUE AS v',
                    'RETURN COUNT(%s) IS NULL AS v',
                    'RETURN EXISTS { RETURN %s AS h } AS v',
                    'RETURN %s OR EXISTS { RETURN FALSE AS h } AS v'
                ] LOOP
                    q := format(site,format(predicate,choice));
                    BEGIN
                        PERFORM FROM gql.request(q) t(v boolean);
                        RAISE EXCEPTION 'accepted invalid choice predicate in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                            AND detail='Status: error: syntax error or access rule violation',q;
                    END;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    -- Removing redundant arguments must retain the nonfinal test.
    FOREACH predicate IN ARRAY ARRAY['CASE %s WHEN IS NULL THEN TRUE ELSE FALSE END',
                                     'CASE 1 WHEN 1, %s THEN TRUE ELSE FALSE END'] LOOP
        choice := 'COALESCE(' || repeat('NULL,',520) || 'NULL+NULL,1)';
        q := 'MATCH (:SliceEmpty) RETURN ' || format(predicate,choice) || ' AS v';
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'lost the nonfinal test in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL arithmetic requires numeric operands',q;
        END;
    END LOOP;
    -- The last ELSE has no independent null test. Check values and
    -- skipped evaluation separately from the type of that last arm.
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceEmpty) ','MATCH (:SliceRow) '] LOOP
        wanted := CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceEmpty) ' THEN 0 ELSE 2 END;
        FOREACH choice IN ARRAY ARRAY['COALESCE(1,NULL+NULL)','COALESCE(1,-NULL)',
            'COALESCE(NULL,1)','COALESCE(NULL+1,1)','COALESCE(CAST(NULL AS INT32)+NULL,1)',
            'COALESCE(1,1/0,2)','COALESCE('||repeat('1,',520)||'NULL+NULL)'] LOOP
            q := prefix || format('RETURN CASE %1$s WHEN 1 THEN TRUE ELSE FALSE END AS v,
                                          CASE 1 WHEN %1$s THEN TRUE ELSE FALSE END AS w',choice);
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v AND w)=wanted
                    FROM gql.request(q) t(v boolean,w boolean)),q;
        END LOOP;
    END LOOP;
END $selector_choices$;

-- §14.11 SR 10–11. COUNT(*) cannot supply a declaration to a
-- neighbouring expression, even if EXISTS discards both columns.
DO $grouped_null_inputs$
DECLARE
    arg text;
    item text;
    src text;
    body text;
    q text;
    detail text;
    flags text[];
    wanted int;
BEGIN
    FOREACH arg IN ARRAY ARRAY['NULL+NULL','-NULL'] LOOP
        FOREACH item IN ARRAY ARRAY[
            arg,format('COALESCE(%s,1)',arg),format('CASE WHEN TRUE THEN %s ELSE NULL END',arg),
            format('COALESCE(NULL,CASE WHEN FALSE THEN %s ELSE NULL END)',arg),
            format('CASE WHEN FALSE THEN COALESCE(NULL,%s) ELSE NULL END',arg)
        ] LOOP
            FOREACH src IN ARRAY ARRAY['','MATCH (:SliceEmpty) ','MATCH (:SliceRow) '] LOOP
                FOREACH body IN ARRAY ARRAY[
                    'RETURN %s AS v, COUNT(*) AS c',
                    'RETURN DISTINCT %s AS v, COUNT(*) AS c ORDER BY v',
                    'RETURN %s AS v, COUNT(*) AS c GROUP BY v',
                    'RETURN %s AS v, COUNT(*) AS c GROUP BY ()'
                ] LOOP
                    q := src || format(body,item);
                    flags := CASE WHEN body LIKE '%GROUP BY%' THEN ARRAY['GQ15'] ELSE ARRAY[]::text[] END;
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=flags
                        AND ARRAY(SELECT feature_id FROM gql.flag(q,'ctx25'))=flags,q;
                    BEGIN
                        PERFORM FROM gql.request(q) t(v numeric,c bigint);
                        RAISE EXCEPTION 'accepted untyped result next to COUNT in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                        ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                            AND detail='Status: error: syntax error or access rule violation',q;
                    END;
                    q := 'RETURN FALSE AND EXISTS { ' || q || ' } AS hit';
                    BEGIN
                        PERFORM FROM gql.request(q) t(hit boolean);
                        RAISE EXCEPTION 'accepted invalid result inside EXISTS in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        ASSERT SQLERRM='GQL arithmetic requires numeric operands',q;
                    END;
                END LOOP;
            END LOOP;
        END LOOP;
        FOREACH body IN ARRAY ARRAY[
            'MATCH (:SliceRow) RETURN COUNT(%s) AS c GROUP BY ()',
            'MATCH (:SliceEmpty) RETURN SUM(%s) AS c GROUP BY ()',
            'MATCH (:SliceRow) RETURN COUNT(*) AS c GROUP BY %s',
            'MATCH (:SliceEmpty) WHERE (%s) IS NULL RETURN COUNT(*) AS c',
            'MATCH (:SliceRow) WHERE TRUE MATCH (:SliceEmpty) WHERE (%s) IS NULL RETURN COUNT(*) AS c',
            'MATCH (:SliceRow) RETURN COALESCE('||repeat('NULL,',520)||'%s,1) AS v, COUNT(*) AS c'
        ] LOOP
            q := 'RETURN EXISTS { ' || format(body,arg) || ' } AS hit';
            BEGIN
                PERFORM FROM gql.request(q) t(hit boolean);
                RAISE EXCEPTION 'accepted untyped arithmetic in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM='GQL arithmetic requires numeric operands',q;
            END;
        END LOOP;
    END LOOP;
    FOREACH src IN ARRAY ARRAY['','MATCH (:SliceEmpty) ','MATCH (:SliceRow) '] LOOP
        wanted := CASE src WHEN '' THEN 1 WHEN 'MATCH (:SliceEmpty) ' THEN 0 ELSE 2 END;
        FOREACH item IN ARRAY ARRAY['NULL+1','CAST(NULL AS INT32)+NULL',
            'CASE WHEN TRUE THEN COALESCE(NULL,-NULL) ELSE 1 END',
            'COALESCE(NULL,CASE WHEN TRUE THEN NULL+1 ELSE NULL END)'] LOOP
            q := src||format('RETURN %s AS v, COUNT(*) AS c',item);
            ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NULL AND c=1)=wanted
                    FROM gql.request(q) t(v numeric,c bigint)),q;
        END LOOP;
        q := src||'RETURN COALESCE(1,CASE WHEN TRUE THEN -NULL ELSE NULL END) AS v, COUNT(*) AS c';
        ASSERT (SELECT count(*)=wanted AND count(*) FILTER (WHERE v=1 AND c=1)=wanted
                FROM gql.request(q) t(v numeric,c bigint)),q;
    END LOOP;
END $grouped_null_inputs$;

-- §§19.5 and 20.7 SR 1. Test the recursive expansion as written,
-- including independent null tests hidden in a skipped ELSE arm.
DO $recursive_choice_inputs$
DECLARE
    prefix text;
    pair record;
    site record;
    arg text;
    q text;
    detail text;
    n int;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:SliceRow) ','MATCH (:SliceEmpty) '] LOOP
        FOR pair IN SELECT * FROM (VALUES
            ('COALESCE(1,NULL+NULL,2)',
             'CASE WHEN NOT 1 IS NULL THEN 1 ELSE CASE WHEN NOT (NULL+NULL) IS NULL THEN NULL+NULL ELSE 2 END END'),
            ('COALESCE(1,2,-NULL,3)',
             'CASE WHEN NOT 1 IS NULL THEN 1 ELSE CASE WHEN NOT 2 IS NULL THEN 2 ELSE CASE WHEN NOT (-NULL) IS NULL THEN -NULL ELSE 3 END END END'),
            ('COALESCE(NULL+NULL,1)',
             'CASE WHEN NOT (NULL+NULL) IS NULL THEN NULL+NULL ELSE 1 END'),
            ('COALESCE(-NULL,1)',
             'CASE WHEN NOT (-NULL) IS NULL THEN -NULL ELSE 1 END'),
            ('COALESCE(NULLIF(-NULL,1),2)',
             'CASE WHEN NOT (NULLIF(-NULL,1)) IS NULL THEN NULLIF(-NULL,1) ELSE 2 END'),
            ('COALESCE(NULLIF(-NULL,1),2)',
             'CASE WHEN NOT (CASE WHEN (-NULL)=1 THEN NULL ELSE -NULL END) IS NULL
                   THEN CASE WHEN (-NULL)=1 THEN NULL ELSE -NULL END ELSE 2 END'),
            ('COALESCE(CASE WHEN TRUE THEN NULL+NULL ELSE NULL END,2)',
             'CASE WHEN NOT (CASE WHEN TRUE THEN NULL+NULL ELSE NULL END) IS NULL
                   THEN CASE WHEN TRUE THEN NULL+NULL ELSE NULL END ELSE 2 END'),
            ('NULLIF(NULL+NULL,1)',
             'CASE WHEN (NULL+NULL)=1 THEN NULL ELSE NULL+NULL END')
        ) f(short,expanded) LOOP
            FOREACH arg IN ARRAY ARRAY[pair.short,pair.expanded] LOOP
                FOR site IN SELECT * FROM (VALUES
                    ('ORDER BY %s RETURN TRUE AS v','boolean'),
                    ('RETURN %s AS v','numeric'),
                    ('RETURN COUNT(%s) AS v','bigint'),
                    ('RETURN SUM(%s) AS v','numeric'),
                    ('RETURN LEFT(''ab'',%s) AS v','text'),
                    ('RETURN RIGHT(''ab'',%s) AS v','text'),
                    ('RETURN (%s) IS NULL AS v','boolean'),
                    ('RETURN (%s) IS NOT NULL AS v','boolean')
                ) g(pattern,carrier) LOOP
                    q := prefix||format(site.pattern,arg);
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    BEGIN
                        EXECUTE format('SELECT count(*) FROM gql.request($1) t(v %s)',site.carrier) INTO n USING q;
                        RAISE EXCEPTION 'accepted a choice with untyped arithmetic in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT detail='Status: error: syntax error or access rule violation'
                            AND SQLERRM=CASE WHEN site.carrier='text' AND pair.short='NULLIF(NULL+NULL,1)'
                                           THEN 'GQL LEFT and RIGHT require a numeric length'
                                           ELSE 'GQL arithmetic requires numeric operands' END,q;
                    END;
                END LOOP;
            END LOOP;
        END LOOP;
        -- With numeric inputs the later division is valid but must
        -- never run. The implicit null tests supply no result type.
        FOR pair IN SELECT * FROM (VALUES
            ('COALESCE(1,NULL+1,1/0)',
             'CASE WHEN NOT 1 IS NULL THEN 1 ELSE CASE WHEN NOT (NULL+1) IS NULL THEN NULL+1 ELSE 1/0 END END'),
            ('COALESCE(NULL+1,1)',
             'CASE WHEN NOT (NULL+1) IS NULL THEN NULL+1 ELSE 1 END'),
            ('COALESCE(1,NULLIF(-NULL,1))',
             'CASE WHEN NOT 1 IS NULL THEN 1 ELSE NULLIF(-NULL,1) END')
        ) f(short,expanded) LOOP
            FOREACH arg IN ARRAY ARRAY[pair.short,pair.expanded] LOOP
                q := prefix||format('ORDER BY %1$s RETURN %1$s AS v, LEFT(''ab'',%1$s) AS s, (%1$s) IS NOT NULL AS b',arg);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=CASE prefix WHEN '' THEN 1 WHEN 'MATCH (:SliceRow) ' THEN 2 ELSE 0 END
                            AND count(*) FILTER (WHERE v=1 AND s='a' AND b)=count(*)
                        FROM gql.request(q) t(v numeric,s text,b boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $recursive_choice_inputs$;
ROLLBACK;

CREATE FUNCTION pg_temp.check_boolean_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_boolean_sites' LANGUAGE C;
DO $boolean_sites$
DECLARE
    q text := 'MATCH (n:N) RETURN n IS NULL OR UNKNOWN AS x, UNKNOWN AND n IS NOT NULL AS y';
BEGIN
    ASSERT pg_temp.check_boolean_sites();
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]);
    ASSERT (SELECT count(*)=2 AND count(x)=0 AND count(y)=0
            FROM gql.request(q) t(x boolean,y boolean));
END $boolean_sites$;

-- §20.1 SR 1. An operand can be NULL while its enclosing expression
-- has a regular result. Empty constructors also produce real values.
CREATE FUNCTION pg_temp.check_value_expression_types() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_value_expression_types' LANGUAGE C;
DO $value_expression_types$
DECLARE
    child_case record;
    q text := 'RETURN NULL IS NULL AS a, (NULL = TRUE) IS UNKNOWN AS b,
        (CASE WHEN TRUE THEN NULL ELSE FALSE END) IS NULL AS c';
BEGIN
    ASSERT pg_temp.check_value_expression_types();
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=1 AND bool_and(a AND b AND c) FROM gql.request(q)
        t(a boolean,b boolean,c boolean)),q;
    q := 'RETURN CASE WHEN FALSE THEN NULL WHEN TRUE THEN FALSE END AS branch';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=1 AND bool_and(branch IS FALSE)
        FROM gql.request(q) t(branch boolean)),q;
    q := 'RETURN COALESCE(NULL, UNKNOWN, FALSE, TRUE) AS chosen,
                 COALESCE(NULL, UNKNOWN, NULL) AS absent';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=1 AND bool_and(chosen IS FALSE AND absent IS UNKNOWN)
        FROM gql.request(q) t(chosen boolean,absent boolean)),q;
    q := 'MATCH (:Missing) ' || q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(chosen boolean,absent boolean)),q;
    q := 'MATCH (n:N)
        WHERE (CASE WHEN n.v=1 THEN NULL ELSE FALSE END) IS UNKNOWN
            AND (NULL = TRUE) IS UNKNOWN
        RETURN TRUE AS hit';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(q) t(hit boolean)),q;
    ASSERT (SELECT count(*)=1 AND bool_and(rec='{}'::jsonb AND xs='[]'::jsonb
               AND obj='[{"item":null}]'::jsonb)
        FROM gql.request('RETURN RECORD {} AS rec, [] AS xs, TABLE { RETURN NULL AS item } AS obj')
        t(rec jsonb,xs jsonb,obj jsonb));
    q := 'RETURN {d:1.230,f:1e0,n:NULL} AS source
        NEXT RETURN source AS copied
        NEXT RETURN copied.d AS d,copied.f AS f,copied.n AS n';
    ASSERT ARRAY(SELECT feature_id::text FROM gql.flag(q))
        = ARRAY['GV45','GL04','GQ20','GQ20'],q;
    ASSERT (SELECT d='1.230'::jsonb AND f='1'::jsonb AND n IS NULL
        FROM gql.request(q) t(d jsonb,f jsonb,n jsonb)),q;
    q := 'RETURN CASE WHEN FALSE THEN {d:1.230} ELSE NULL END AS source
        NEXT RETURN CASE WHEN TRUE THEN -ABS(source.d) ELSE 1.20 END AS choice
        NEXT RETURN choice AS inherited';
    ASSERT (SELECT count(*)=1 AND bool_and(inherited IS NULL)
        FROM gql.request(q) t(inherited numeric)),q;
    q := replace(q, 'WHEN FALSE THEN {d:1.230}', 'WHEN TRUE THEN {d:1.230}');
    ASSERT (SELECT count(*)=1 AND bool_and(inherited=-1.230)
        FROM gql.request(q) t(inherited numeric)),q;
    q := 'RETURN 1.230 AS source
        NEXT RETURN CASE 1 WHEN 1 THEN source ELSE 1.20 END AS choice
        NEXT RETURN choice AS inherited';
    ASSERT (SELECT count(*)=1 AND bool_and(inherited=1.230)
        FROM gql.request(q) t(inherited numeric)),q;
    q := 'RETURN TABLE { RETURN 1.230 AS a } AS source
        NEXT RETURN source AS copied
        NEXT RETURN CASE WHEN TRUE THEN copied ELSE copied END AS selected
        NEXT RETURN selected AS inherited';
    ASSERT (SELECT count(*)=1 AND bool_and(inherited='[{"a":1.230}]'::jsonb)
        FROM gql.request(q) t(inherited jsonb)),q;
    q := 'MATCH (n:N) RETURN {a:(CASE WHEN TRUE THEN n ELSE n END).v} AS rec';
    ASSERT (SELECT count(*)=2 AND bool_and(rec='{"a":1}'::jsonb OR rec='{"a":2}'::jsonb)
        FROM gql.request(q) t(rec jsonb)),q;
    q := 'MATCH (n:N) RETURN CASE WHEN TRUE THEN (CASE WHEN TRUE THEN n ELSE n END).v
        ELSE 1 END AS v';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT (SELECT count(*)=2 AND bool_and((gql.unpack_numeric_scalar(v)).exact IN (1,2))
        FROM gql.request(q) t(v gql.property_scalar)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n:N) WHERE FALSE RETURN NULL AS absent,
         CASE WHEN FALSE THEN NULL WHEN TRUE THEN FALSE END AS branch') t(absent boolean,branch boolean));

    q := 'MATCH (n:N) RETURN TRUE AS b, ''hi'' AS s, 1e0 AS f';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(b AND s='hi' AND f=1)
        FROM gql.request(q) t(b boolean,s text,f float8)),q;
    q := replace(q, '(n:N)', '(:Missing)');
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(b boolean,s text,f float8)),q;

    -- The anonymous input has a material record with no fields.
    -- The aggregate runs once per binding, including duplicate rows.
    FOR child_case IN SELECT * FROM (VALUES
        ('(:N)',2), ('(:Missing)',0)
    ) AS cases(pattern, nrows) LOOP
        q := 'MATCH ' || child_case.pattern ||
            ' RETURN CASE WHEN TRUE THEN TRUE END AS direct_value,
                     MIN(CASE WHEN TRUE THEN TRUE END) AS aggregate_value,
                     CASE WHEN FALSE THEN TRUE END AS absent';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
        ASSERT (SELECT count(*)=child_case.nrows AND count(*) FILTER
            (WHERE direct_value IS TRUE AND aggregate_value IS TRUE AND absent IS NULL)=child_case.nrows
            FROM gql.request(q) t(direct_value boolean,aggregate_value boolean,absent boolean)),q;
    END LOOP;
    FOR child_case IN SELECT * FROM (VALUES
        ('MATCH (n) ', true),
        ('MATCH (n)-[:Missing]->(m:N) ', false),
        ('OPTIONAL MATCH (n)-[:Missing]->(m:N) ', true)
    ) AS cases(pattern, hit) LOOP
        q := 'MATCH (n:N) RETURN EXISTS { ' || child_case.pattern || 'RETURN MIN(NULL) AS c } AS v';
        ASSERT pg_temp.check_heading_flags(q,CASE WHEN child_case.pattern='MATCH (n) '
            THEN ARRAY[1] ELSE ARRAY[1,strpos(q,'MATCH (n)-')] END),q;
        ASSERT (SELECT count(*)=2 AND bool_and(v IS NOT DISTINCT FROM child_case.hit)
            FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $value_expression_types$;

CREATE FUNCTION pg_temp.check_predicate_inheritance() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_predicate_inheritance' LANGUAGE C;

-- A null test gives a regular Boolean result, even though the unary
-- <predicate> and <boolean primary> declare no independent outputs.
DO $predicate_inheritance$
DECLARE
    q text := 'OPTIONAL MATCH (n:Missing) RETURN EXISTS { MATCH (m:N)
        WHERE n IS NULL AND NOT (m IS NULL) RETURN n IS NULL AS outer_null } AS hit';
BEGIN
    ASSERT pg_temp.check_predicate_inheritance();
    ASSERT pg_temp.check_heading_flags(q,ARRAY[10,strpos(q,'MATCH (m:N)')]),q;
    ASSERT (SELECT hit IS TRUE FROM gql.request(q) t(hit boolean)),q;
    q := replace(q,'NOT (m IS NULL)','(m IS NULL)');
    ASSERT (SELECT hit IS FALSE FROM gql.request(q) t(hit boolean)),q;
    q := 'MATCH (n:N) WHERE UNKNOWN RETURN n AS r';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(r gql.typed_node_value)),q;
END $predicate_inheritance$;

CREATE FUNCTION pg_temp.check_sort_inheritance() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_sort_inheritance' LANGUAGE C;
DO $sort_inheritance$
DECLARE
    q text := 'MATCH (n:N) RETURN EXISTS { MATCH (m:N)
        ORDER BY EXISTS { RETURN COUNT(m) AS v },
        EXISTS { RETURN COUNT(n) AS v } DESC RETURN UNKNOWN AS z } AS hit';
BEGIN
    ASSERT pg_temp.check_sort_inheritance();
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N)')]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit IS TRUE) FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(hit IS TRUE)
            FROM gql.request(replace(q, 'AS v },', 'AS v } ASC,')) t(hit boolean));
    -- Neither the comma in the comment nor the inner RETURN separates keys.
    q := 'MATCH (n:N) RETURN EXISTS { MATCH (m:N)
          ORDER BY EXISTS { RETURN COUNT(m) AS v } DESCENDING /*, ASC*/,
          EXISTS { RETURN COUNT(n) AS v, COUNT(m) AS w },
          EXISTS { RETURN COUNT(n) AS v } ASCENDING RETURN UNKNOWN AS z } AS hit';
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N)')])
       AND pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N)')],'ctx25'),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit IS TRUE) FROM gql.request(q) t(hit boolean)),q;
    -- The first key ties. The second correlated key must decide the page.
    q := 'MATCH (n:N) ORDER BY EXISTS { RETURN COUNT(n) AS v },
          EXISTS { MATCH (m:N) WHERE m=n AND m.v=1 RETURN m } DESC
          LIMIT 1 RETURN n.v=1 AS ok';
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N)')],NULL,
        jsonb_build_array(jsonb_build_array('GQ13',strpos(q,'LIMIT')))),q;
    ASSERT (SELECT ok FROM gql.request(q) t(ok boolean));
    ASSERT (SELECT ok FROM gql.request(replace(q, 'AS v },', 'AS v } ASC,')) t(ok boolean));
    ASSERT (SELECT NOT ok FROM gql.request(replace(q, ' DESC', ' ASC')) t(ok boolean));
END $sort_inheritance$;

-- §16.17 SR5. A direct input key keeps its NODE or EDGE type even
-- when order is computed from an ID and no element is returned.
CREATE FUNCTION pg_temp.check_reference_sort_keys() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_reference_sort_keys' LANGUAGE C;
BEGIN;
DO $reference_sort_keys$
DECLARE
    trial record;
    actual boolean[];
BEGIN
    PERFORM gql.request('INSERT (:SortRefStart {mark:TRUE})-[:SortRefLink {mark:TRUE}]->()');
    PERFORM gql.request('INSERT (:SortRefStart {mark:FALSE})-[:SortRefLink {mark:FALSE}]->()');
    PERFORM gql.request('INSERT (:SortRefPass)');
    ASSERT pg_temp.check_reference_sort_keys();
    FOR trial IN SELECT * FROM (VALUES
        ('MATCH (n:SortRefStart) ORDER BY n RETURN n.mark IS TRUE AS v',ARRAY[true,false],ARRAY[1]),
        ('MATCH (n:SortRefStart) ORDER BY n ORDER BY n DESC RETURN n.mark IS TRUE AS v',ARRAY[false,true],ARRAY[1]),
        ('MATCH ()-[e:SortRefLink]->() ORDER BY e DESC RETURN e.mark IS TRUE AS v',ARRAY[false,true],ARRAY[1]),
        ('OPTIONAL MATCH (n:SortRefMissing) ORDER BY n RETURN n IS NULL AS v',ARRAY[true],ARRAY[10]),
        ('OPTIONAL MATCH ()-[e:SortRefMissing]->() ORDER BY e RETURN e IS NULL AS v',ARRAY[true],ARRAY[10]),
        ('MATCH (n:SortRefMissing) ORDER BY n RETURN n IS NULL AS v',ARRAY[]::boolean[],ARRAY[1]),
        ('MATCH ()-[e:SortRefMissing]->() ORDER BY e RETURN e IS NULL AS v',ARRAY[]::boolean[],ARRAY[1]),
        ('OPTIONAL MATCH (n:SortRefStart) ORDER BY n MATCH (n:SortRefStart) RETURN n IS NULL AS v',ARRAY[false,false],ARRAY[]::integer[]),
        ('MATCH ()-[e:SortRefLink]->() ORDER BY e MATCH (:SortRefPass) RETURN e IS NULL AS v',ARRAY[false,false],ARRAY[1,41])
    ) AS cases(q, expected, heading_positions) LOOP
        ASSERT pg_temp.check_heading_flags(trial.q, trial.heading_positions),trial.q;
        ASSERT pg_temp.check_heading_flags(trial.q, trial.heading_positions,'ctx25'),trial.q;
        SELECT coalesce(array_agg(v ORDER BY pos),ARRAY[]::boolean[]) INTO actual
        FROM ROWS FROM (gql.request(trial.q) AS (v boolean)) WITH ORDINALITY t(v,pos);
        ASSERT actual IS NOT DISTINCT FROM trial.expected,trial.q;
    END LOOP;
END $reference_sort_keys$;
ROLLBACK;

-- §16.17 SR5. Reconstruct the same key type on both sides of the
-- packed MATCH threshold while leaving the packed row layouts private.
CREATE FUNCTION pg_temp.check_packed_reference_sort_keys(text,boolean,boolean,boolean,integer) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_packed_reference_sort_keys' LANGUAGE C;
BEGIN;
DO $packed_reference_sort_keys$
DECLARE
    start_from constant text := 'MATCH (p:PackedSortPad) ';
    reference_match constant text := 'MATCH (n:PackedSortSource)-[e:PackedSortRef]->(:PackedSortLeaf) ';
    missing_match constant text := 'MATCH (n:PackedSortMissing)-[e:PackedSortNever]->(:PackedSortLeaf) ';
    stages integer;
    prefix text;
    suffix text;
    trial record;
    q text;
    actual boolean[];
BEGIN
    PERFORM gql.request('INSERT (p:PackedSortPad)-[:PackedSortForward]->(:PackedSortMid)-[:PackedSortBack]->(p)');
    PERFORM gql.request('INSERT (:PackedSortSource {mark:TRUE})-[:PackedSortRef]->(:PackedSortLeaf)');
    PERFORM gql.request('INSERT (:PackedSortSource {mark:FALSE})-[:PackedSortRef]->(:PackedSortLeaf)');
    FOR stages IN 24..25 LOOP
        SELECT string_agg(format(' MATCH (p)-[:PackedSortForward]->(m%s:PackedSortMid)-[:PackedSortBack]->(p)',i),
                          '' ORDER BY i) FILTER (WHERE i <= 13),
               string_agg(format(' MATCH (p)-[:PackedSortForward]->(m%s:PackedSortMid)-[:PackedSortBack]->(p)',i),
                          '' ORDER BY i) FILTER (WHERE i > 13)
          INTO prefix,suffix FROM generate_series(1,stages) AS s(i);
        FOR trial IN SELECT * FROM (VALUES
            (reference_match,'e DESC,n','',false,false,2,'n.mark IS TRUE',ARRAY[false,true]),
            (reference_match,'e DESC,n ORDER BY n DESC,e','',false,false,4,'n.mark IS TRUE',ARRAY[false,true]),
            ('OPTIONAL '||missing_match,'n,e DESC','',true,false,2,'n IS NULL AND e IS NULL',ARRAY[true]),
            (missing_match,'n,e DESC','',false,false,2,'n IS NULL AND e IS NULL',ARRAY[]::boolean[]),
            ('OPTIONAL '||reference_match,'n,e DESC',reference_match,true,false,2,'n IS NULL AND e IS NULL',ARRAY[false,false]),
            ('OPTIONAL '||reference_match||reference_match,'n,e DESC','',false,false,2,'n IS NULL AND e IS NULL',ARRAY[false,false]),
            (reference_match,'GRAPH_ID(n) DESC,n,e','',false,true,3,'n.mark IS TRUE',ARRAY[false,true])
        ) AS cases(matches,keys,after_sort,nullable,explicit_id,key_count,value_expr,expected) LOOP
            q := start_from||trial.matches||prefix||' ORDER BY '||trial.keys||' '||trial.after_sort||
                suffix||' RETURN '||trial.value_expr||' AS v';
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN trial.matches LIKE '%OPTIONAL%' THEN ARRAY[]::integer[] ELSE ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i) FROM generate_series(1,stages+2) AS t(i)) END,NULL,CASE WHEN trial.explicit_id THEN jsonb_build_array(jsonb_build_array('PGGQL_GRAPH_ID',strpos(q,'GRAPH_ID'))) ELSE '[]'::jsonb END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN trial.matches LIKE '%OPTIONAL%' THEN ARRAY[]::integer[] ELSE ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i) FROM generate_series(1,stages+2) AS t(i)) END,'ctx25',CASE WHEN trial.explicit_id THEN jsonb_build_array(jsonb_build_array('PGGQL_GRAPH_ID',strpos(q,'GRAPH_ID'))) ELSE '[]'::jsonb END),q;
            ASSERT pg_temp.check_packed_reference_sort_keys(q,stages=25,trial.nullable,trial.explicit_id,trial.key_count),q;
            SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::boolean[]) INTO actual
            FROM gql.request(q) AS t(v boolean);
            ASSERT actual IS NOT DISTINCT FROM trial.expected,q;
        END LOOP;
        -- The first sort selects a row before the next MATCH. The
        -- simple LIMIT is an optional control for the runtime order.
        FOREACH q IN ARRAY ARRAY[
            start_from||reference_match||prefix||' ORDER BY n,e DESC LIMIT 1'||suffix||' RETURN n.mark IS TRUE AS v',
            start_from||reference_match||prefix||' ORDER BY e DESC,n LIMIT 1'||suffix||' RETURN n.mark IS FALSE AS v'
        ] LOOP
            ASSERT pg_temp.check_heading_flags(q, ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i) FROM generate_series(1,stages+2) AS t(i)),NULL,jsonb_build_array(jsonb_build_array('GQ13',strpos(q,'LIMIT')))),q;
            ASSERT pg_temp.check_heading_flags(q, ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i) FROM generate_series(1,stages+2) AS t(i)),'ctx25',jsonb_build_array(jsonb_build_array('GQ13',strpos(q,'LIMIT')))),q;
            ASSERT pg_temp.check_packed_reference_sort_keys(q,stages=25,false,false,2),q;
            ASSERT (SELECT array_agg(v)=ARRAY[true] FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
        q := start_from||reference_match||prefix||' ORDER BY m14'||suffix||' RETURN TRUE AS v';
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'accepted a binding from the next MATCH in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%undefined GQL variable "m14"%',SQLERRM;
        END;
    END LOOP;
END $packed_reference_sort_keys$;
CREATE FUNCTION pg_temp.conditional_sort_keys(text,boolean,boolean,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_conditional_sort_keys' LANGUAGE C STRICT;
-- §16.17 SR5. Use two consecutive intermediate sorts. The following
-- MATCH creates a new table, so check its rows as a multiset.
DO $conditional_sort_keys$
DECLARE
    probe constant text := 'EXISTS { MATCH (:Watcher) WHERE m13 IS NOT NULL AND n.mark IS TRUE AND e IS NOT NULL RETURN TRUE AS v }';
    keys constant text := 'CASE WHEN TRUE THEN n ELSE n END DESCENDING,'||probe||
        ',CASE WHEN TRUE THEN e ELSE NULL END ASCENDING ORDER BY COALESCE(e,e),
        CASE WHEN TRUE THEN n END DESC,'||probe||' ASC,NULLIF(n,n),n.mark,
        CASE WHEN n.mark IS TRUE THEN TRUE ELSE NULL END,MIN(n),MAX(e),
        MIN(CASE WHEN TRUE THEN n ELSE n END),MAX(COALESCE(e,e)),MIN(CASE WHEN FALSE THEN n ELSE NULL END)';
    stages int;
    pre text;
    post text;
    sample record;
    q text;
    vals boolean[];
    raw boolean;
    positions integer[];
BEGIN
    PERFORM gql.request('INSERT (p:SortPad)-[:SortF]->(:SortMid)-[:SortB]->(p),(:Watcher)');
    PERFORM gql.request('INSERT (:SortOwner {mark:TRUE})-[:SortLink]->(:SortLeaf),
        (:SortOwner {mark:TRUE})-[:SortLink]->(:SortLeaf),(:SortOwner {mark:FALSE})-[:SortLink]->(:SortLeaf)');
    FOR stages IN 24..25 LOOP
        SELECT string_agg(format(' MATCH (p)-[:SortF]->(m%s:SortMid)-[:SortB]->(p)',i),'' ORDER BY i)
                   FILTER (WHERE i<=13),
               string_agg(format(' MATCH (p)-[:SortF]->(m%s:SortMid)-[:SortB]->(p)',i),'' ORDER BY i)
                   FILTER (WHERE i>13)
          INTO pre,post FROM generate_series(1,stages) AS s(i);
        FOR sample IN SELECT * FROM (VALUES
            ('MATCH (n:SortOwner)',false,ARRAY[false,true,true]),
            ('MATCH (n:SortEmpty)',false,ARRAY[]::boolean[]),
            ('OPTIONAL MATCH (n:SortEmpty)',true,ARRAY[false])
        ) x(root,nullable,wanted) LOOP
            q := 'MATCH (p:SortPad) '||sample.root||'-[e:SortLink]->(:SortLeaf)'||pre||
                ' ORDER BY '||keys||post||' RETURN n.mark IS TRUE AS v';
            FOREACH raw IN ARRAY ARRAY[true,false] LOOP
                IF NOT raw THEN
                    q := replace(q,',n.mark,',',n.mark IS TRUE,');
                END IF;
                -- The two MATCH (:Watcher) children have empty headings but
                -- see the named outer row at their respective sort keys.
                positions := CASE WHEN sample.nullable THEN ARRAY[]::integer[] ELSE
                    ARRAY(SELECT regexp_instr(q,'MATCH ',1,i)
                          FROM generate_series(1,stages+4) AS s(i)) END;
                ASSERT pg_temp.check_heading_flags(q,positions),q;
                ASSERT pg_temp.check_heading_flags(q,positions,'ctx25',
                    CASE WHEN raw THEN jsonb_build_array(jsonb_build_array('GA04',strpos(q,',n.mark,')+1))
                         ELSE '[]'::jsonb END),q;
                ASSERT pg_temp.conditional_sort_keys(q,stages=25,sample.nullable,raw),q;
                SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::boolean[]) INTO vals FROM gql.request(q) t(v boolean);
                ASSERT vals IS NOT DISTINCT FROM sample.wanted,q;
                BEGIN
                    PERFORM FROM gql.request(replace(q,'m13 IS NOT NULL','m14 IS NOT NULL')) t(v boolean);
                    RAISE EXCEPTION 'accepted later binding';
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    ASSERT SQLERRM='undefined GQL variable "m14"',SQLERRM;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
END $conditional_sort_keys$;

-- §16.17 SR 5 c–e. The intervening MATCH reuses only n. If required,
-- it makes n material without changing the earlier edge e.
CREATE FUNCTION pg_temp.prefix_sort_keys(text,boolean,boolean,boolean,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_prefix_sort_keys' LANGUAGE C STRICT;
DO $prefix_sort_keys$
DECLARE
    keys constant text := ' ORDER BY EXISTS { MATCH (:Watcher) WHERE n IS NOT NULL AND e IS NOT NULL
        RETURN TRUE AS v },n DESC,e,MIN(n),MAX(e),CASE WHEN TRUE THEN n ELSE n END,COALESCE(e,e)';
    stages int;
    sample record;
    q text;
    positions integer[];
BEGIN
    -- Final input page, then two intermediate pages at widths 127 and 132.
    FOREACH stages IN ARRAY ARRAY[0,24,25] LOOP
        FOR sample IN SELECT * FROM (VALUES
            ('MATCH (n:SortOwner)',false,'MATCH',false,'SortLink',3,true,true),
            ('MATCH (n:SortEmpty)',false,'OPTIONAL MATCH',true,'SortLink',0,false,false),
            ('MATCH (n:SortOwner)',false,'OPTIONAL MATCH',true,'MissingLink',3,true,false),
            ('OPTIONAL MATCH (n:SortOwner)',true,'MATCH',false,'SortLink',3,true,true),
            ('OPTIONAL MATCH (n:SortOwner)',true,'OPTIONAL MATCH',true,'SortLink',3,true,true),
            ('OPTIONAL MATCH (n:SortEmpty)',true,'MATCH',false,'SortLink',0,false,false),
            ('OPTIONAL MATCH (n:SortEmpty)',true,'OPTIONAL MATCH',true,'SortLink',1,false,false)
        ) s(root,first_optional,follow,second_optional,label,rows,first_hit,second_hit) LOOP
            q := 'MATCH (p:SortPad) '||sample.root||'-[e:SortLink]->(:SortLeaf)'||keys||
                 ' '||sample.follow||' (n)-[f:'||sample.label||']->(b:SortLeaf)'||keys||',b,f DESC'||
                 repeat(' MATCH (p)-[:SortF]->(:SortMid)-[:SortB]->(p)',stages)||
                 ' RETURN n IS NOT NULL AS v,e IS NOT NULL AS w,b IS NOT NULL AS x,f IS NOT NULL AS y';
            positions := CASE WHEN sample.first_optional OR sample.second_optional
                THEN ARRAY[]::integer[] ELSE
                ARRAY(SELECT regexp_instr(q,'MATCH ',1,i)
                      FROM generate_series(1,stages+5) AS s(i)) END;
            ASSERT pg_temp.check_heading_flags(q,positions)
               AND pg_temp.check_heading_flags(q,positions,'ctx25'),q;
            ASSERT pg_temp.prefix_sort_keys(q,stages=25,sample.first_optional,sample.second_optional,false),q;
            ASSERT (SELECT count(*)=sample.rows AND count(*) FILTER (
                        WHERE v=sample.first_hit AND w=sample.first_hit
                        AND x=sample.second_hit AND y=sample.second_hit)=sample.rows
                    FROM gql.request(q) t(v boolean,w boolean,x boolean,y boolean)),q;
            BEGIN
                PERFORM FROM gql.request(regexp_replace(q,'n IS NOT NULL','b IS NOT NULL'))
                    t(v boolean,w boolean,x boolean,y boolean);
                RAISE EXCEPTION 'accepted a later MATCH name';
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM='undefined GQL variable "b"',SQLERRM;
            END;

            -- p now belongs to the fixed outer record, not the local table.
            q := 'MATCH (p:SortPad) RETURN EXISTS { '||q||' } AS hit';
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1])
               AND pg_temp.check_heading_flags(q, ARRAY[1], 'ctx25'),q;
            ASSERT pg_temp.prefix_sort_keys(q,stages=25,sample.first_optional,sample.second_optional,true),q;
            ASSERT (SELECT array_agg(hit)=ARRAY[sample.rows>0] FROM gql.request(q) t(hit boolean)),q;
        END LOOP;
    END LOOP;
END $prefix_sort_keys$;

-- §20.9 SR 8 c). The final input page has the same unit operand
-- context as an intermediate sort, even without a surviving row.
CREATE FUNCTION pg_temp.extremum_sort_key(text,text,text,boolean,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_input_sort_key' LANGUAGE C STRICT;
DO $extremum_sort_keys$
DECLARE
    sample record;
    item record;
    q text;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('MATCH (n:SortOwner)',false,3),('MATCH (n:SortEmpty)',false,0),
        ('OPTIONAL MATCH (n:SortEmpty)',true,1)
    ) x(root,nullable,rows) LOOP
        FOR item IN SELECT * FROM (VALUES
            ('MIN(n)','NODE REFERENCE',sample.nullable),
            ('MAX(e)','EDGE REFERENCE',sample.nullable),
            ('MIN(CASE WHEN TRUE THEN n ELSE n END)','NODE REFERENCE',sample.nullable),
            ('MAX(COALESCE(e,e))','EDGE REFERENCE',sample.nullable),
            ('MIN(CASE WHEN FALSE THEN n ELSE NULL END)','NODE REFERENCE',true),
            ('MAX(CASE WHEN TRUE THEN TRUE ELSE NULL END)','BOOLEAN DATA',true)
        ) y(expr,base,nullable) LOOP
            q := sample.root||'-[e:SortLink]->(:SortLeaf) ORDER BY '||item.expr||' RETURN TRUE AS v';
            ASSERT ARRAY(SELECT DISTINCT feature_id FROM gql.flag(q))=ARRAY['GA04'],q;
            ASSERT ARRAY(SELECT DISTINCT feature_id FROM gql.flag(q,'ctx25'))=ARRAY['GA04'],q;
            ASSERT pg_temp.extremum_sort_key('ctx25',q,item.base,item.nullable,''),q;
            ASSERT (SELECT count(*)=sample.rows AND count(*) FILTER (WHERE v)=count(*)
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
END $extremum_sort_keys$;

CREATE FUNCTION pg_temp.anonymous_sort_keys(text,boolean,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_anonymous_sort_keys' LANGUAGE C STRICT;
-- A minimum-profile direction control independent of named MATCH
-- comparisons. The following MATCH need not retain the input order.
DO $anonymous_sort_keys$
DECLARE
    q text;
    first_key constant text := 'CASE WHEN TRUE THEN TRUE ELSE NULL END';
    second_key constant text := 'EXISTS { MATCH (:Watcher) RETURN TRUE AS v }';
    label text;
    between_sort text;
    width int;
    suffix text;
BEGIN
    FOREACH label IN ARRAY ARRAY['SortOwner','SortEmpty'] LOOP
        -- A fresh MATCH resets the ordering even with the same empty heading.
        FOREACH between_sort IN ARRAY ARRAY['',' MATCH (:SortPad)'] LOOP
            -- Each anonymous two-edge MATCH adds five positions.
            -- Keep both sorts before the tail, at widths 128 and 129.
            FOREACH width IN ARRAY ARRAY[0,128,129] LOOP
                suffix := CASE WHEN width=0 THEN ' MATCH (:Watcher)' ELSE
                    repeat(' MATCH (:SortPad)-[:SortF]->(:SortMid)-[:SortB]->(:SortPad)',25)||
                    repeat(' MATCH (:Watcher)',width-126-(between_sort<>'')::int) END;
                q := 'MATCH (:'||label||') ORDER BY '||first_key||' DESCENDING,'||second_key||between_sort||
                     ' ORDER BY '||second_key||' DESC,'||first_key||' ASCENDING'||suffix||' RETURN TRUE AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT pg_temp.anonymous_sort_keys(q,width=129,between_sort<>''),q;
                ASSERT (SELECT count(*)=CASE WHEN label='SortOwner' THEN 3 ELSE 0 END AND count(*) FILTER (WHERE v)=count(*)
                        FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $anonymous_sort_keys$;
ROLLBACK;

-- §16.17 SR5. Project both declared keys before terminal ORDER BY.
-- The second key orders peers of the first key, including FALSE rows.
BEGIN;
DO $nullable_sort_keys$
DECLARE
    q text;
    quantifier text;
    flags boolean[];
    labels text[];
BEGIN
    PERFORM gql.request($gql$INSERT (:BoolStringSort184 {mark:FALSE,word:'fox'}),
        (:BoolStringSort184 {mark:FALSE,word:'owl'}),
        (:BoolStringSort184 {mark:TRUE,word:'fox'}),(:BoolStringSort184)$gql$);
    FOREACH quantifier IN ARRAY ARRAY['','DISTINCT '] LOOP
        q := 'MATCH (n:BoolStringSort184) RETURN '||quantifier||
            'CASE WHEN n.mark IS NULL THEN NULL WHEN n.mark IS TRUE THEN TRUE ELSE FALSE END AS flag,
             CASE WHEN n.word IS NULL THEN NULL WHEN n.word=''owl'' THEN ''OWL'' ELSE ''FOX'' END AS label_word
             ORDER BY flag,label_word DESC';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        SELECT array_agg(flag ORDER BY pos),array_agg(label_word ORDER BY pos)
          INTO flags,labels
          FROM ROWS FROM (gql.request(q) AS (flag boolean,label_word text))
              WITH ORDINALITY t(flag,label_word,pos);
        ASSERT flags IS NOT DISTINCT FROM ARRAY[false,false,true,NULL]
            AND labels IS NOT DISTINCT FROM ARRAY['OWL','FOX','FOX',NULL],q;
        q := replace(q,':BoolStringSort184)',':NoBoolStringSort184)');
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(flag boolean,label_word text)),q;
    END LOOP;
END $nullable_sort_keys$;
ROLLBACK;

CREATE FUNCTION pg_temp.check_simple_match_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_simple_match_sites' LANGUAGE C;
DO $simple_match_sites$
DECLARE
    q text := 'MATCH (n:N) RETURN EXISTS { MATCH (m:N) WHERE n=m RETURN UNKNOWN AS v } AS hit,
                  EXISTS { MATCH (m:N) WHERE n=m AND FALSE RETURN UNKNOWN AS v } AS miss';
    positions integer[];
BEGIN
    ASSERT pg_temp.check_simple_match_sites();
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N) WHERE n=m RETURN'),
        strpos(q,'MATCH (m:N) WHERE n=m AND')]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit IS TRUE AND miss IS FALSE)
            FROM gql.request(q) t(hit boolean,miss boolean));
    -- Keep both occurrences of the anonymous caller. Its WHERE child
    -- introduces m locally, without contributing a root heading.
    q := 'MATCH (:N) WHERE EXISTS { MATCH (m:N) RETURN m }
          RETURN EXISTS { MATCH (m:N) RETURN UNKNOWN AS v } AS hit,
                 EXISTS { MATCH (m:N) WHERE FALSE RETURN UNKNOWN AS v } AS miss';
    positions := ARRAY[strpos(q,'MATCH (m:N) RETURN m'),strpos(q,'MATCH (m:N) RETURN UNKNOWN'),
                       strpos(q,'MATCH (m:N) WHERE FALSE')];
    ASSERT pg_temp.check_heading_flags(q,positions)
       AND pg_temp.check_heading_flags(q,positions,'ctx25'),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit IS TRUE AND miss IS FALSE)
            FROM gql.request(q) t(hit boolean,miss boolean));
    -- With anonymous patterns in RETURN only the WHERE child needs GA04.
    q := replace(replace(q,'(m:N) RETURN UNKNOWN','(:N) RETURN UNKNOWN'),'(m:N) WHERE FALSE','(:N) WHERE FALSE');
    ASSERT pg_temp.check_heading_flags(q,positions[1:1])
       AND pg_temp.check_heading_flags(q,positions[1:1],'ctx25'),q;
    q := replace(q,'(m:N) RETURN m','(:N) RETURN TRUE AS ok');
    ASSERT pg_temp.check_heading_flags(q, ARRAY[]::integer[])
       AND pg_temp.check_heading_flags(q, ARRAY[]::integer[], 'ctx25'),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit IS TRUE AND miss IS FALSE)
            FROM gql.request(q) t(hit boolean,miss boolean));
END $simple_match_sites$;

CREATE FUNCTION pg_temp.check_inherited_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_inherited_sites' LANGUAGE C;
DO $inherited_sites$
BEGIN
    ASSERT pg_temp.check_inherited_sites();
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { ORDER BY n.v MATCH (m:N) ORDER BY m.v
           RETURN m AS v ORDER BY v } AS hit') t(hit boolean));
END $inherited_sites$;

CREATE FUNCTION pg_temp.check_nested_optional_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_nested_optional_sites' LANGUAGE C;
DO $nested_optional_sites$
DECLARE
    nested text;
    q text;
BEGIN
    ASSERT pg_temp.check_nested_optional_sites();
    FOREACH nested IN ARRAY ARRAY['%s','{ %s }'] LOOP
        q := 'MATCH (n:N) RETURN EXISTS { '||
             format(nested,'MATCH (l:N) WHERE l=n ORDER BY l.v
                 OPTIONAL MATCH (m:N) WHERE l=m AND n.v=1
                 ORDER BY m.v MATCH (m) RETURN UNKNOWN AS z ORDER BY z')||
             ' } AS hit, n.v=1 AS is_first';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT (SELECT array_agg(hit ORDER BY is_first DESC)=ARRAY[true,false]
                FROM gql.request(q) t(hit boolean,is_first boolean)),q;
        q := replace(q,'MATCH (m) RETURN','RETURN');
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT (SELECT array_agg(hit ORDER BY is_first DESC)=ARRAY[true,true]
                FROM gql.request(q) t(hit boolean,is_first boolean)),q;
    END LOOP;
END $nested_optional_sites$;

CREATE FUNCTION pg_temp.check_aggregate_contexts() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_aggregate_contexts' LANGUAGE C;
DO $aggregate_contexts$
DECLARE
    op text;
    q text;
BEGIN
    ASSERT pg_temp.check_aggregate_contexts();
    FOREACH op IN ARRAY ARRAY['COUNT','MIN','MAX','SUM','AVG'] LOOP
        q := format('MATCH (n:N) RETURN EXISTS { OPTIONAL MATCH (m:N) ORDER BY m.v
            RETURN %1$s(CASE WHEN n.v=m.v THEN NULL ELSE 1 END) AS x,
                   %1$s(1)*%1$s(1) AS y,COUNT(*) AS k } AS hit',op);
        ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N)')]),q;
        ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(q) t(hit boolean)),q;
    END LOOP;
END $aggregate_contexts$;

-- §20.9 SR 6. The type of the argument is independent of the type
-- returned by the set function. Named root MATCH and explicit CAST
-- are controls. Check both components of the arithmetic union and
-- all five alternatives of the mixed property and decimal union.
CREATE FUNCTION pg_temp.check_set_operands(text,text,text,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_set_operands' LANGUAGE C STRICT;
DO $set_operand_types$
DECLARE
    fixture record;
    prefix text;
    fn text;
    quantifier text;
    reduction text;
    q text;
BEGIN
    FOR fixture IN SELECT * FROM (VALUES
        ('1/3','DECIMAL(132072,1000)',false),
        ('NULLIF(1,1)','DECIMAL(131072,0)',false),
        ('CAST(n.v AS INT)','INT32',false),
        ('-CAST((n.v) AS INT64)','INT64',false),
        ('ABS(CAST(n.v AS INT64))','INT64',false),
        ('+n.v','DECIMAL(147455,16383) | FLOAT64',true),
        ('n.v+1','DECIMAL(147455,16383) | FLOAT64',true),
        ('CASE WHEN TRUE THEN n.v ELSE 1 END','IV011 | DECIMAL(131072,0)',true),
        ('COALESCE(n.v,1)','IV011 | DECIMAL(131072,0)',true)
    ) t(arg,expected,dynamic) LOOP
        FOREACH prefix IN ARRAY ARRAY['MATCH (n:N)','MATCH (n:Missing)','MATCH (:N)','MATCH (:Missing)'] LOOP
            CONTINUE WHEN strpos(fixture.arg,'n.v')>0 AND strpos(prefix,'(n:')=0;
            FOREACH fn IN ARRAY ARRAY['COUNT','MIN','MAX','SUM','AVG'] LOOP
                CONTINUE WHEN fixture.dynamic AND fn IN ('SUM','AVG');
                FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                    reduction := fn||'('||quantifier||fixture.arg||')';
                    IF strpos(prefix,'(:')>0 THEN
                        q := prefix||' ORDER BY '||reduction||' RETURN '||reduction||' AS v';
                        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                    END IF;
                    ASSERT pg_temp.check_set_operands(prefix,fixture.arg,reduction,fixture.expected),
                        prefix||' '||reduction;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $set_operand_types$;

-- §16.7 SR12 and §16.4 GR7–9. Form the fixed candidate before
-- testing element conditions. pggql short-circuits a false conjunct
-- in written order and requires TRUE before testing the graph WHERE.
BEGIN;
DO $element_conditions$
DECLARE
    trial record;
    q text;
    fail constant text := 'EXISTS { RETURN COUNT(1/0) AS w }';
BEGIN
    PERFORM gql.request('INSERT (:GuardSrc {b:TRUE})-[:GuardEdge {b:TRUE}]->(:GuardDst)');
    FOR trial IN SELECT * FROM (VALUES
        ('FALSE',fail,'TRUE','',0),
        (fail,'FALSE','TRUE','',-1),
        ('TRUE','FALSE',fail,'',0),
        ('UNKNOWN','TRUE',fail,'',0),
        ('TRUE','TRUE',fail,'',-1),
        (fail,fail,fail,',(:GuardMissing)',0),
        ('TRUE','TRUE','TRUE','',1)
    ) AS cases(src,edge,whole,extra,expected) LOOP
        q := format('MATCH (:GuardSrc {b:%s})-[:GuardEdge {b:%s}]->(:GuardDst)%s WHERE %s RETURN TRUE AS v',
                    trial.src,trial.edge,trial.extra,trial.whole);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
        BEGIN
            ASSERT (SELECT count(*) FROM gql.request(q) t(v boolean))=trial.expected,q;
        EXCEPTION WHEN division_by_zero THEN
            ASSERT trial.expected=-1,q;
        END;
    END LOOP;
    q := format('MATCH (n:GuardSrc WHERE %s),(n:GuardDst) RETURN TRUE AS v',fail);
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
END $element_conditions$;
ROLLBACK;

-- §§4.8.2, 14.4, 14.9 and 16.16–17. ORDER BY receives the whole
-- input even when each occurrence has an empty heading. The next
-- MATCH consumes every occurrence, including OPTIONAL's fallback.
BEGIN;
DO $inherited_page_rows$
DECLARE
    source record;
    step record;
    depth integer;
    q text;
    expected integer;
BEGIN
    PERFORM gql.request('INSERT (:PageTriple),(:PageTriple),(:PageTriple)');
    FOR source IN SELECT * FROM (VALUES
        ('MATCH (:Missing) ',0),('MATCH (:N) ',2),('MATCH (:N) MATCH (:N) ',4)
    ) AS incoming(prefix,n) LOOP
        FOR step IN SELECT * FROM (VALUES
            ('MATCH (:Missing) ',0),('OPTIONAL MATCH (:Missing) ',1),
            ('MATCH (:PageTriple) ',3),('OPTIONAL MATCH (:PageTriple) ',3)
        ) AS following(body,n) LOOP
            expected := source.n * step.n;
            FOREACH depth IN ARRAY ARRAY[0,14,15,31] LOOP
                q := source.prefix||'ORDER BY COUNT(NULL) '||repeat('ORDER BY 1+1 ',depth)||
                     'ORDER BY COUNT(NULL) '||step.body||'ORDER BY COUNT(NULL) '||
                     'RETURN COUNT(*) AS k,COUNT(*)+1 AS w,COUNT(NULL) AS c';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
                   AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=expected AND count(*) FILTER
                        (WHERE k=1 AND w=2 AND c=0)=expected
                        FROM gql.request(q) t(k bigint,w numeric,c bigint)),q;
                q := 'MATCH (:N) RETURN EXISTS { '||q||' } AS hit';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
                   AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
                ASSERT (SELECT count(*)=2 AND count(*) FILTER
                        (WHERE hit=(expected>0))=2 FROM gql.request(q) t(hit boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $inherited_page_rows$;
ROLLBACK;

-- §§4.8.2, 14.11 and 20.9. An operator around COUNT must preserve the
-- current row's unit table. DISTINCT only removes duplicates afterwards.
BEGIN;
DO $wrapped_unit_aggregate$
DECLARE
    p record;
    q text;
    expr text;
BEGIN
    PERFORM gql.request('INSERT (:UnitRow),(:UnitRow),(:UnitRow)');
    FOR p IN SELECT * FROM (VALUES
        ('',1),('MATCH (:UnitRow) ',3),('MATCH (:N) ',2),('MATCH (:Missing) ',0)
    ) AS roots(prefix,rows) LOOP
        q := p.prefix||'RETURN COUNT(*) + 1 AS c';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
        ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE c=2)=p.rows
                FROM gql.request(q) t(c numeric)),q;
        q := p.prefix||'RETURN DISTINCT COUNT(*) + 1 AS c ORDER BY c';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
        ASSERT (SELECT count(*)=least(1,p.rows) AND count(*) FILTER (WHERE c=2)=count(*)
                FROM gql.request(q) t(c numeric)),q;
        FOREACH expr IN ARRAY ARRAY[
            'COUNT(*) + 1 = 2', 'COUNT(1+(-NULL)) + 1 = 1',
            'CASE WHEN COUNT((-NULL)=1)=0 THEN TRUE ELSE FALSE END',
            'EXISTS { RETURN COUNT(1+(-NULL)) AS c ORDER BY c }'
        ] LOOP
            q := p.prefix||'RETURN '||expr||' AS ok';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            ASSERT (SELECT count(*)=p.rows AND count(*) FILTER (WHERE ok)=p.rows
                    FROM gql.request(q) t(ok boolean)),q;
        END LOOP;
    END LOOP;
END $wrapped_unit_aggregate$;
ROLLBACK;

-- §§20.21 SR 3 and 21.2 SR 67. Neither an enclosing arithmetic
-- expression nor an EXISTS child can type a signed NULL inside COUNT.
DO $wrapped_count_signs$
DECLARE
    prefix text;
    expr text;
    q text;
    detail text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['','MATCH (:N) ','MATCH (:Missing) '] LOOP
        FOREACH expr IN ARRAY ARRAY[
            'COUNT(-NULL) + 1 = 1',
            'CASE WHEN COUNT(+(NULL))=0 THEN TRUE ELSE FALSE END',
            'EXISTS { RETURN COUNT(-NULL) AS c }',
            'EXISTS { RETURN COUNT(-NULL) AS c ORDER BY c }',
            'EXISTS { ORDER BY COUNT(-NULL) RETURN TRUE AS c }',
            'EXISTS { MATCH (:Missing) RETURN COUNT(-NULL) + 1 AS c }',
            'CASE WHEN FALSE THEN EXISTS { RETURN COUNT(-NULL) AS c } ELSE TRUE END'
        ] LOOP
            q := prefix||'RETURN '||expr||' AS ok';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'ctx25')),q;
            BEGIN
                PERFORM FROM gql.request(q) t(ok boolean);
                RAISE EXCEPTION 'accepted a nonnumeric COUNT operand in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
    END LOOP;
END $wrapped_count_signs$;

-- §§4.8.2, 14.11 and 19.4. Each written child takes the current
-- amended record and a unit table, even when its plan is shared.
CREATE FUNCTION pg_temp.fixed_match_packing(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_fixed_match_packing' LANGUAGE C STRICT;
BEGIN;
CREATE FUNCTION pg_temp.scalar_probe_sites(text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_scalar_probe_sites' LANGUAGE C STRICT;
DO $correlated_probe_sites$
DECLARE
    width int;
    depth int;
    route record;
    root text;
    pad text;
    missing boolean;
    nested boolean;
    body text;
    probe text;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH cx {
        (caller:Caller {word STRING,enabled BOOL}),(leaf:Leaf {word STRING}),(:Replica),(:EmptyReplica),
        (:Candidate {word STRING}),(:Witness {word STRING}),(:EmptyWitness {word STRING}),
        (caller)-[:Chosen {enabled BOOL}]->(leaf)
    }');
    PERFORM gql.request('SESSION SET GRAPH cx');
    PERFORM gql.request('INSERT
       (:Caller {word:''yes'',enabled:TRUE})-[:Chosen {enabled:TRUE}]->(:Leaf {word:''kept''}),
       (:Caller {word:''yes'',enabled:TRUE}),(:Caller {word:''no'',enabled:TRUE}),
       (:Caller {word:''yes'',enabled:FALSE})');
    PERFORM gql.request('INSERT (:Candidate {word:''yes''}),(:Candidate {word:''no''}),(:Witness {word:''yes''})');
    PERFORM gql.request('INSERT (:Replica),(:Replica)');
    -- §§4.15.4 D16, D24. Each anonymous Witness adds one physical
    -- slot but changes neither the three caller fields nor their bag.
    FOREACH width IN ARRAY ARRAY[5,129] LOOP
        FOREACH depth IN ARRAY ARRAY[0,520] LOOP
            pad := repeat('NULLIF(EXISTS { RETURN COUNT(*) AS ok }, TRUE),',depth);
            FOR route IN SELECT * FROM (VALUES
                ('Replica','Witness'),('EmptyReplica','Witness'),('Replica','EmptyWitness')
            ) r(replica,witness) LOOP
                root := 'MATCH (n:Caller) OPTIONAL MATCH (n)-[e:Chosen]->(o:Leaf) MATCH (:'||
                        route.replica||')'||repeat(',(:Witness)',width-5)||' ';
                IF route.witness='Witness' THEN
                    q := root||'RETURN COALESCE('||pad||
                        'EXISTS { MATCH (:Witness) WHERE 1/(CASE WHEN e IS NULL THEN 0 ELSE 1 END)>0 RETURN TRUE AS t },FALSE) AS hit';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'cx')),q;
                    ASSERT pg_temp.fixed_match_packing('cx',q)=(width=129),q;
                    IF route.replica='EmptyReplica' THEN
                        ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(hit boolean)),q;
                    ELSE
                        BEGIN
                            PERFORM FROM gql.request(q) t(hit boolean);
                            RAISE EXCEPTION 'missed error in a reached child';
                        EXCEPTION WHEN division_by_zero THEN
                            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                            ASSERT detail='Status: error: data exception - division by zero',q;
                        END;
                    END IF;
                END IF;
                FOREACH nested IN ARRAY ARRAY[false,true] LOOP
                    FOREACH missing IN ARRAY ARRAY[false,true] LOOP
                        body := 'MATCH (w:'||route.witness||') WHERE '||
                            CASE WHEN nested THEN 'w.word=c.word AND c.word=n.word' ELSE 'w.word=n.word' END||
                            ' AND n.enabled IS TRUE AND '||
                            CASE WHEN missing THEN 'o IS NULL AND e IS NULL' ELSE 'o.word=''kept'' AND e.enabled IS TRUE' END||
                            ' RETURN TRUE AS t';
                        IF nested THEN
                            body := 'MATCH (c:Candidate) WHERE EXISTS { '||body||' } RETURN TRUE AS t';
                        END IF;
                        probe := 'EXISTS { '||body||' }';
                        q := root||'RETURN COALESCE('||pad||'NULLIF('||probe||',FALSE),'||probe||') AS hit,
                            n.word=''yes'' AS y,n.enabled IS TRUE AS en,o IS NULL AS absent,
                            EXISTS { MATCH (:Witness) WHERE e IS NULL RETURN TRUE AS t } AS again,
                            o.word=''kept'' AS kept,e.enabled=TRUE AS edge_ok';
                        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'cx')),q;
                        ASSERT pg_temp.fixed_match_packing('cx',q)=(width=129),q;
                        ASSERT pg_temp.scalar_probe_sites(q,depth>0),q;
                        ASSERT NOT EXISTS (
                            WITH expected AS (
                                SELECT route.witness='Witness' AND y AND en AND (absent=missing) AS hit,
                                       y,en,absent,absent AS again,CASE WHEN NOT absent THEN TRUE END AS kept,
                                       CASE WHEN NOT absent THEN TRUE END AS edge_ok
                                FROM (VALUES (true,true,false),(true,true,true),(false,true,true),(true,false,true))
                                    AS cases(y,en,absent) CROSS JOIN generate_series(1,2)
                                WHERE route.replica='Replica'
                            ), actual AS (
                                SELECT * FROM gql.request(q) t(hit boolean,y boolean,en boolean,absent boolean,
                                                               again boolean,kept boolean,edge_ok boolean)
                            )
                            (TABLE actual EXCEPT ALL TABLE expected) UNION ALL (TABLE expected EXCEPT ALL TABLE actual)
                        ),q;
                    END LOOP;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $correlated_probe_sites$;
-- The reached pair emits two warnings. The primary status is repeated
-- as a notice. Empty input and a skipped branch report only their status.
SET client_min_messages = notice;
\set VERBOSITY sqlstate
\echo two reached scalar probes on a null-extended parent
DO $correlated_probe_warnings$
DECLARE
    probe constant text := 'EXISTS { RETURN COUNT(m) AS c }';
    depth int;
    expr text;
    q text;
BEGIN
    FOREACH depth IN ARRAY ARRAY[0,520] LOOP
        expr := 'COALESCE(' || repeat('NULLIF(EXISTS { RETURN COUNT(*) AS ok }, TRUE),',depth) ||
                'NULLIF(' || probe || ',TRUE),' || probe || ') AS hit';
        q := 'OPTIONAL MATCH (m:Missing) RETURN ' || expr;
        ASSERT pg_temp.check_heading_flags(q, ARRAY[10])
           AND pg_temp.check_heading_flags(q, ARRAY[10], 'cx'),q;
        ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(q) t(hit boolean)),q;
        q := 'MATCH (m:Missing) RETURN ' || expr;
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1])
           AND pg_temp.check_heading_flags(q, ARRAY[1], 'cx'),q;
        ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(hit boolean)),q;
        q := 'OPTIONAL MATCH (m:Missing) RETURN ' || replace(expr,'COALESCE(','COALESCE(TRUE,');
        ASSERT pg_temp.check_heading_flags(q, ARRAY[10])
           AND pg_temp.check_heading_flags(q, ARRAY[10], 'cx'),q;
        ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(q) t(hit boolean)),q;
    END LOOP;
END $correlated_probe_warnings$;
\set VERBOSITY default
SET client_min_messages = error;
-- SESSION SET survives transaction rollback.
SELECT gql.request('SESSION SET GRAPH ctx25');
ROLLBACK;

-- §14.3 SR 3-6. Nested specifications carry the same fixed record
-- and unit table through each wrapper, including empty MATCH results.
CREATE FUNCTION pg_temp.check_linear_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_linear_sites' LANGUAGE C;
DO $linear_sites$
DECLARE
    stmt text;
    expected integer;
BEGIN
    ASSERT pg_temp.check_linear_sites();
    FOR stmt,expected IN VALUES
        ('{ { ORDER BY TRUE RETURN TRUE AS b } }',1),
        ('{ { MATCH (n:N) ORDER BY n.v ORDER BY n.v MATCH (m:N) WHERE n=m RETURN TRUE AS b ORDER BY b } }',2),
        ('MATCH (n:N) RETURN EXISTS { { { RETURN n AS z } } } AS b',2),
        ('MATCH (n:N) RETURN EXISTS { { ORDER BY TRUE ORDER BY FALSE MATCH (n),(m:N)
            ORDER BY m.v ORDER BY m.v MATCH (r:N) ORDER BY r.v RETURN m AS z ORDER BY z } } AS b',2)
    LOOP
        ASSERT pg_temp.check_heading_flags(stmt,
            CASE WHEN stmt LIKE 'MATCH%' THEN ARRAY[1] ELSE ARRAY[]::integer[] END),stmt;
        ASSERT (SELECT count(*)=expected AND bool_and(b) FROM gql.request(stmt) t(b boolean)),stmt;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND NOT bool_or(b) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { { MATCH (m:Missing) ORDER BY m.v
            MATCH (r:N) RETURN m AS z ORDER BY z } } AS b') t(b boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN EXISTS { { ORDER BY TRUE MATCH (m:N)
            ORDER BY m.v MATCH (r:N) RETURN r AS n } } AS b') t(b boolean);
        RAISE EXCEPTION 'nested RETURN lost the fixed incoming name';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding';
    END;
END $linear_sites$;

-- §19.4 GR 1. A child with a successful witness must still finish
-- its predicates. Exercise both possible failing values so the
-- test does not depend on the physical scan order of the two nodes.
DO $existential_completion$
DECLARE
    q text;
    template text;
    bad int;
    positions integer[];
BEGIN
    PERFORM gql.request('INSERT (:S),(:T {w:1}),(:T {w:TRUE})');
    FOREACH template IN ARRAY ARRAY[
        'MATCH (m:N) WHERE @ RETURN DISTINCT TRUE AS b',
        'RETURN EXISTS { (m:N) WHERE @ } AS b',
        'RETURN EXISTS ((m:N) WHERE @) AS b',
        'RETURN EXISTS { MATCH (m:N) WHERE @ RETURN DISTINCT TRUE AS k } AS b',
        'RETURN EXISTS { MATCH (m:N WHERE @) RETURN DISTINCT NULL AS k } AS b',
        'RETURN EXISTS { OPTIONAL MATCH (m:N) WHERE @ RETURN DISTINCT FALSE AS k } AS b',
        'RETURN EXISTS { MATCH (z:S) MATCH (m:N) WHERE @ RETURN DISTINCT TRUE AS k } AS b',
        'RETURN EXISTS { MATCH (m:N) WHERE @ MATCH (z:S) RETURN DISTINCT FALSE AS k } AS b',
        'RETURN EXISTS { MATCH (m:N) WHERE @ MATCH (:Missing) RETURN TRUE AS k } AS b',
        'RETURN EXISTS { MATCH (m:N) ORDER BY @ MATCH (:Missing) RETURN TRUE AS k } AS b',
        'RETURN EXISTS { MATCH (m:N)'||repeat(',(:S)',127)||
            ' WHERE @ RETURN DISTINCT TRUE AS k } AS b',
        'RETURN EXISTS { '||repeat('MATCH (z:S) ',128)||
            'MATCH (m:N) WHERE @ RETURN DISTINCT TRUE AS k } AS b',
        'RETURN COALESCE('||repeat('NULLIF(EXISTS { RETURN TRUE AS t },TRUE),',520)||
            'EXISTS { MATCH (m:N) WHERE @ RETURN DISTINCT TRUE AS k }) AS b'
    ] LOOP
        FOR bad IN 1..2 LOOP
            q := replace(template,'@',format('EXISTS { RETURN 1/(%s-m.v) AS x }',bad));
            -- A single explicit MATCH introduces m. Neither shorthand
            -- nor multi-clause children are explicit single MATCHes.
            positions := CASE WHEN regexp_count(template,'MATCH ')=1
                              THEN ARRAY[strpos(q,'MATCH ')] ELSE ARRAY[]::integer[] END;
            ASSERT pg_temp.check_heading_flags(q,positions)
               AND pg_temp.check_heading_flags(q,positions,'minimum'),q;
            BEGIN
                PERFORM FROM gql.request(q) t(b boolean);
                RAISE EXCEPTION 'EXISTS skipped a failed candidate in %',q;
            EXCEPTION WHEN division_by_zero THEN NULL;
            END;
        END LOOP;
    END LOOP;
    q := 'RETURN EXISTS { MATCH (m:T) WHERE m.w=1 RETURN DISTINCT FALSE AS k } AS b';
    ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH ')]),q;
    BEGIN
        PERFORM FROM gql.request(q) t(b boolean);
        RAISE EXCEPTION 'EXISTS skipped a non-comparable value';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    -- A false or missing value in a surviving row is still a witness.
    -- An empty input and an unselected branch must not reach an error.
    FOR q IN VALUES
        ('RETURN EXISTS { MATCH (m:N) WHERE m.v=1 RETURN DISTINCT FALSE AS k } AS b'),
        ('RETURN EXISTS { MATCH (m:N) WHERE m.v>0 RETURN DISTINCT * } AS b'),
        ('RETURN EXISTS { MATCH (m:N) WHERE m.v>0 ORDER BY m.v RETURN DISTINCT m.v AS k } AS b'),
        ('RETURN NOT EXISTS { MATCH (m:N) WHERE m.v>0 MATCH (:Missing) RETURN DISTINCT TRUE AS k } AS b'),
        ('RETURN EXISTS { OPTIONAL MATCH (m:N) WHERE m.v=3 RETURN DISTINCT NULL AS k } AS b'),
        ('RETURN NOT EXISTS { MATCH (m:Missing) WHERE 1/0=0 RETURN DISTINCT TRUE AS k } AS b'),
        ('RETURN CASE WHEN TRUE THEN TRUE ELSE EXISTS {
            MATCH (m:N) WHERE 1/(2-m.v)>0 RETURN DISTINCT TRUE AS k } END AS b')
    LOOP
        positions := CASE WHEN q LIKE '%MATCH (:Missing)%' THEN ARRAY[]::integer[]
                          ELSE ARRAY[strpos(q,'MATCH ')] END;
        ASSERT pg_temp.check_heading_flags(q,positions),q;
        ASSERT (SELECT b FROM gql.request(q) t(b boolean)),q;
    END LOOP;
END $existential_completion$;

-- §4.7.6. A caught error in an inner execution must leave no current
-- dispatch in the next request. Exercise inline and outlined children.
DO $current_frame$
DECLARE
    depth int;
    q text;
    arg int;
BEGIN
    FOREACH depth IN ARRAY ARRAY[0,67,520] LOOP
        q := 'RETURN COALESCE('||
             repeat('NULLIF(EXISTS { RETURN TRUE AS k },TRUE),',depth)||
             'EXISTS { MATCH (m:N) WHERE EXISTS { RETURN 1/($d-m.v) AS x }
                       RETURN DISTINCT TRUE AS k }, FALSE) AS b';
        ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH ')]),q;
        FOREACH arg IN ARRAY ARRAY[1,3,2,4] LOOP
            BEGIN
                ASSERT (SELECT b FROM gql.request(q,ARRAY[ROW('d',gql.pack_exact_scalar(arg::numeric))::gql.parameter]) t(b boolean)),q;
                ASSERT arg>2,q;
            EXCEPTION WHEN division_by_zero THEN
                ASSERT arg<=2,q;
            END;
            ASSERT (SELECT b FROM gql.request('RETURN EXISTS { RETURN TRUE AS hit } AS b')
                    t(b boolean)),q;
        END LOOP;
    END LOOP;
END $current_frame$;

-- GQ12 and GQ13. Pagination affects only the completed cardinality.
DO $existential_pages$
DECLARE
    suffix text;
    expected boolean;
BEGIN
    FOR suffix,expected IN VALUES
        ('',true),(' LIMIT 0',false),(' LIMIT 1',true),
        (' OFFSET 1',true),(' OFFSET 1 LIMIT 0',false),(' OFFSET 2 LIMIT 1',false),
        (' OFFSET 9223372036854775807 LIMIT 1',false)
    LOOP
        ASSERT (SELECT b=expected FROM gql.request(
            'RETURN EXISTS { MATCH (m:N) RETURN NULL AS k'||suffix||' } AS b') t(b boolean)),suffix;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { MATCH (m:N) WHERE 1/(2-m.v)>0
            RETURN DISTINCT TRUE AS k LIMIT 0 } AS b') t(b boolean);
        RAISE EXCEPTION 'terminal LIMIT 0 bypassed child completion';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END $existential_pages$;

-- §4.8.2. Each reached occurrence eliminates NULL exactly once on its
-- own unit table. One warning on each row makes accidental sharing and
-- duplicate evaluation observable independently of the Boolean result.
SET client_min_messages = warning;
\set VERBOSITY sqlstate
-- §4.8.2 and §20.9 GR 5. Of the four candidate pairs, only
-- the two equal ones supply a null operand. DISTINCT
-- operates on results and cannot merge the two written occurrences.
\echo two matching pairs in each of two independent operands
DO $child_factors$
DECLARE
    q text := 'MATCH (n:N) RETURN EXISTS { MATCH (m:N)
               RETURN DISTINCT MIN(CASE WHEN n.v=m.v THEN NULL ELSE 1 END)
                      *MAX(CASE WHEN n.v=m.v THEN NULL ELSE 2 END) AS x } AS hit';
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N)')]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
END $child_factors$;
\echo optional fallback runs one nested operand per parent
DO $child_optional_operand$
DECLARE
    q text := 'MATCH (n:N) RETURN EXISTS { OPTIONAL MATCH (m:Missing)
               RETURN EXISTS { RETURN SUM(CASE WHEN n.v=m.v THEN 1 ELSE NULL END) AS x } AS y } AS hit';
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:Missing)')]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(q,'(n:N)','(n:Missing)')) t(hit boolean));
END $child_optional_operand$;
\echo two occurrences on two outer rows
DO $child_occurrences$
BEGIN
    ASSERT (SELECT count(*)=2 AND bool_and(v AND w) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { RETURN COUNT(NULL) AS x } AS v,
         EXISTS { RETURN COUNT(NULL) AS x } AS w') t(v boolean,w boolean));
END $child_occurrences$;
-- §§20.7 SR 1 and 4.9.2. The effective CASE and abbreviated forms
-- agree on row results and primary status. Secondary warning counts
-- show the two written uses of the selected CASE operand.
SET client_min_messages = notice;
\echo abbreviation and CASE completion on unit fixed packed and empty inputs
DO $case_abbreviation_occurrences$
DECLARE
    operand constant text := 'CASE WHEN TRUE THEN EXISTS { RETURN COUNT(NULL) AS c } ELSE FALSE END';
    padding constant text := repeat('MATCH (:N {v:1}) ',128);
    route record;
    sample record;
    q text;
BEGIN
    FOR route IN SELECT * FROM (VALUES
        (''::text,1,false,ARRAY[]::integer[]),('MATCH (n:N) ',2,false,ARRAY[1]),
        (padding || 'MATCH (n:N) ',2,true,ARRAY[length(padding)+1]),
        ('MATCH (n:Missing) ',0,false,ARRAY[1])
    ) inputs(prefix,cardinality,packed,positions) LOOP
        FOR sample IN SELECT * FROM (VALUES
            ('COALESCE(%1$s,FALSE)',true),
            ('CASE WHEN NOT %1$s IS NULL THEN %1$s ELSE FALSE END',true),
            ('NULLIF(%1$s,FALSE)',true),
            ('CASE WHEN %1$s=FALSE THEN NULL ELSE %1$s END',true),
            ('NULLIF(%1$s,TRUE)',NULL::boolean),
            ('CASE WHEN %1$s=TRUE THEN NULL ELSE %1$s END',NULL::boolean)
        ) probes(expression,expected) LOOP
            q := route.prefix || 'RETURN ' || format(sample.expression,operand) || ' AS v';
            ASSERT pg_temp.check_heading_flags(q,route.positions)
               AND pg_temp.check_heading_flags(q,route.positions,'ctx25'),q;
            ASSERT pg_temp.fixed_match_packing('ctx25',q)=route.packed,q;
            ASSERT (SELECT count(*)=route.cardinality AND
                           (route.cardinality=0 OR bool_and(v IS NOT DISTINCT FROM sample.expected))
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
END $case_abbreviation_occurrences$;
SET client_min_messages = warning;
-- §§4.8.2, 19.4 and 20.9. A child query runs for each reached
-- occurrence, including equal rows in the preceding NEXT result.
\echo two warnings for equal NEXT input rows
DO $next_child_occurrences$
DECLARE
    q text := 'MATCH (n:N) RETURN NULL AS a NEXT
               RETURN EXISTS { RETURN COUNT(NULL) AS c } AS v';
BEGIN
    ASSERT ARRAY(SELECT feature_id::text FROM gql.flag(q)) = ARRAY['GQ20'],q;
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(q) t(v boolean)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(q,'(n:N)','(n:Missing)')) t(v boolean));
END $next_child_occurrences$;
\echo two warnings for reached arms in four NEXT input rows
DO $next_child_branch$
DECLARE
    q text := 'MATCH (n:N),(m:N) RETURN n.v AS a,m.v AS b NEXT
               RETURN CASE WHEN a=b THEN EXISTS { RETURN COUNT(NULL) AS c } ELSE FALSE END AS v';
BEGIN
    ASSERT ARRAY(SELECT feature_id::text FROM gql.flag(q)) = ARRAY['GQ20'],q;
    ASSERT (SELECT count(*)=4 AND count(*) FILTER (WHERE v)=2 FROM gql.request(q) t(v boolean)),q;
END $next_child_branch$;
\echo four warnings in two nested NEXT invocations
DO $nested_next_child$
DECLARE
    q text := 'MATCH (n:N) RETURN EXISTS { MATCH (m:N) RETURN m.v AS a NEXT
               RETURN EXISTS { RETURN COUNT(NULL) AS c } AS h } AS v';
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1],NULL,
        jsonb_build_array(jsonb_build_array('GQ20',strpos(q,'NEXT')))),q;
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(q) t(v boolean)),q;
END $nested_next_child$;
\echo one predicate on two candidates
DO $child_predicate_unit$
DECLARE
    q text := 'MATCH (:N) WHERE EXISTS { RETURN COUNT(NULL) AS x } RETURN TRUE AS hit';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
END $child_predicate_unit$;
\echo one sort key on two rows
DO $child_sort_unit$
DECLARE
    q text := 'MATCH (:N) ORDER BY EXISTS { RETURN COUNT(NULL) AS x } RETURN TRUE AS hit';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
END $child_sort_unit$;

-- §4.8.2. The two written keys see the same current node independently.
-- Removing every row before the sort differs from doing so after the sort.
CREATE FUNCTION pg_temp.repeated_sort_child(before_sort text, after_sort text)
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE
    k constant text := 'EXISTS { RETURN COUNT(CASE WHEN n IS NOT NULL THEN NULL ELSE TRUE END) AS x }';
    q text := format('MATCH (n:%s) ORDER BY %s,%s ASC MATCH (:%s) RETURN TRUE AS v',
                     before_sort,k,k,after_sort);
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (:')])
       AND pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (:')],'ctx25'),q;
    RETURN NOT EXISTS (SELECT FROM gql.request(q) t(v boolean));
END $$;
\echo no sort child on empty input
DO $empty_sort_children$
BEGIN
    ASSERT pg_temp.repeated_sort_child('Missing','N');
END $empty_sort_children$;
\echo two correlated sort keys on two rows before an empty match
DO $repeated_sort_children$
BEGIN
    ASSERT pg_temp.repeated_sort_child('N','Missing');
END $repeated_sort_children$;

-- §§4.15.4 and 16.17 GR 1 e)–f). A key's amended value record
-- keeps the fixed bindings and the current candidate, including NULLs.
CREATE FUNCTION pg_temp.check_sort_value_amendment(q text, expected boolean,
    positions integer[] DEFAULT ARRAY[]::integer[]) RETURNS boolean
LANGUAGE sql AS $$
    SELECT pg_temp.check_heading_flags(q,positions)
       AND pg_temp.check_heading_flags(q,positions,'ctx25')
       AND (SELECT array_agg(hit)=ARRAY[expected] FROM gql.request(q) t(hit boolean)
            HAVING count(*)=1) IS TRUE
$$;

CREATE FUNCTION pg_temp.sort_value_presence(present integer, flipped integer) RETURNS text
LANGUAGE sql AS $$
    SELECT format('OPTIONAL MATCH (n:%s) OPTIONAL MATCH ()-[e:%s]->()
        RETURN EXISTS {
            OPTIONAL MATCH (m:%s) OPTIONAL MATCH ()-[f:%s]->()
            ORDER BY EXISTS { RETURN COUNT(CASE WHEN
                n IS %sNULL AND e IS %sNULL AND m IS %sNULL AND f IS %sNULL
                THEN NULL ELSE TRUE END) AS v }
            RETURN TRUE AS selected
        } AS hit',
        CASE WHEN present & 1 <> 0 THEN 'D16First' ELSE 'D16Missing' END,
        CASE WHEN present & 2 <> 0 THEN 'D16FirstLink' ELSE 'D16MissingLink' END,
        CASE WHEN present & 4 <> 0 THEN 'D16Second' ELSE 'D16Missing' END,
        CASE WHEN present & 8 <> 0 THEN 'D16SecondLink' ELSE 'D16MissingLink' END,
        CASE WHEN (present # flipped) & 1 <> 0 THEN 'NOT ' ELSE '' END,
        CASE WHEN (present # flipped) & 2 <> 0 THEN 'NOT ' ELSE '' END,
        CASE WHEN (present # flipped) & 4 <> 0 THEN 'NOT ' ELSE '' END,
        CASE WHEN (present # flipped) & 8 <> 0 THEN 'NOT ' ELSE '' END)
$$;
BEGIN;
SELECT gql.request('INSERT (:D16First)-[:D16FirstLink]->(:D16End),
                           (:D16Second)-[:D16SecondLink]->(:D16End)');
\echo one warning for each of sixteen matching amended binding combinations
DO $sort_value_amendment$
BEGIN
    FOR present IN 0..15 LOOP
        ASSERT pg_temp.check_sort_value_amendment(pg_temp.sort_value_presence(present,0),true),present::text;
    END LOOP;
END $sort_value_amendment$;
\echo no warnings when any one amended binding has the opposite presence
DO $sort_value_presence_controls$
BEGIN
    FOR present IN 0..15 LOOP
        FOR binding IN 0..3 LOOP
            ASSERT pg_temp.check_sort_value_amendment(pg_temp.sort_value_presence(present,1 << binding),true),
                format('presence %s binding %s',present,binding);
        END LOOP;
    END LOOP;
    ASSERT pg_temp.check_sort_value_amendment(
        replace(pg_temp.sort_value_presence(0,0),'OPTIONAL MATCH (m:D16Missing)','MATCH (m:D16Missing)'),
        false);
END $sort_value_presence_controls$;

CREATE FUNCTION pg_temp.sort_value_identity(node_label text, edge_label text) RETURNS text
LANGUAGE sql AS $$
    SELECT format('MATCH (n:D16First) MATCH ()-[e:D16FirstLink]->()
        RETURN EXISTS {
            MATCH (m:%s) MATCH ()-[f:%s]->()
            ORDER BY EXISTS { RETURN COUNT(CASE WHEN
                n=m AND e=f THEN NULL ELSE TRUE END) AS v }
            RETURN TRUE AS selected
        } AS hit',node_label,edge_label)
$$;
\echo one warning when both node and edge identities agree
DO $sort_value_identity$
BEGIN
    ASSERT pg_temp.check_sort_value_amendment(pg_temp.sort_value_identity('D16First','D16FirstLink'),true,
            ARRAY[1,length('MATCH (n:D16First) ')+1]);
END $sort_value_identity$;
\echo no warnings when either material identity differs
DO $sort_value_identity_controls$
DECLARE
    candidate record;
BEGIN
    FOR candidate IN SELECT * FROM (VALUES
         ('D16First','D16SecondLink'),('D16Second','D16FirstLink'),('D16Second','D16SecondLink')
    ) AS candidates(node_label,edge_label) LOOP
        ASSERT pg_temp.check_sort_value_amendment(
            pg_temp.sort_value_identity(candidate.node_label,candidate.edge_label),true,
            ARRAY[1,length('MATCH (n:D16First) ')+1]),
            candidate.node_label || ' ' || candidate.edge_label;
    END LOOP;
END $sort_value_identity_controls$;
ROLLBACK;
-- §4.8.2 D9 / §20.9 GR5. Repeated aggregate keys are separate
-- occurrences even when the first key already determines the order.
\echo two keys on two rows before an empty MATCH
DO $sort_occurrences$
DECLARE
    q text := 'MATCH (n:N) ORDER BY n.v, COUNT(n.x), COUNT(n.x)
               MATCH (m:Missing) RETURN TRUE AS hit';
BEGIN
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1,strpos(q,'MATCH (m:Missing)')]),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(hit boolean));
END $sort_occurrences$;
\echo two keys on two rows before a second sort
DO $sort_repeated$
DECLARE
    q text := 'MATCH (n:N) ORDER BY COUNT(n.x), COUNT(n.x) DESC
               ORDER BY n.v DESC RETURN n.v=1 AS hit';
BEGIN
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT (SELECT array_agg(hit ORDER BY pos)=ARRAY[FALSE,TRUE] FROM ROWS FROM
        (gql.request(q) AS (hit boolean)) WITH ORDINALITY t(hit,pos));
END $sort_repeated$;
\echo two callers each evaluating two rows and two keys
DO $sort_child_batch$
DECLARE
    q text := 'MATCH (:N) RETURN EXISTS { MATCH (n:N) ' ||
        repeat('ORDER BY n.v ORDER BY n.x ',33) ||
        'ORDER BY COUNT(n.x), COUNT(n.x) RETURN DISTINCT TRUE AS v } AS hit';
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH (n:N)')]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(q,'(:N)','(:Missing)')) t(hit boolean));
END $sort_child_batch$;
\echo one null per repeated key in separate rank batches
DO $sort_key_batch$
DECLARE
    q text := 'MATCH (n:N) ORDER BY COUNT(NULLIF(n.v,1)), ' ||
        (SELECT string_agg('n.blank'||i,',' ORDER BY i) FROM generate_series(1,835) t(i)) ||
        ',COUNT(NULLIF(n.v,1)) RETURN TRUE AS hit';
BEGIN
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
END $sort_key_batch$;
\echo two byte casts on two rows in the same ranked page
DO $sort_cast_batch$
BEGIN
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(
        $q$MATCH (n:N) ORDER BY CAST(X'4100' AS BINARY(1)), CAST(X'4100' AS BINARY(1))
           ORDER BY n.v RETURN TRUE AS hit$q$) t(hit boolean));
END $sort_cast_batch$;
-- GF20. A written aggregate gets its own generated column under
-- §14.10 SR4 c VII. Reading an alias never evaluates its source again.
\echo two rows with one projected and two hidden occurrences
DO $sort_hidden_warnings$
DECLARE
    q text := 'MATCH (n:N) RETURN COUNT(n.x) AS z ORDER BY z,COUNT(n.x),COUNT(n.x) DESC';
BEGIN
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,'[["GF20",47],["GQ14",47],["GA07",53],
                 ["GF20",58],["GQ14",58],["GA07",64]]'),q;
    ASSERT (SELECT count(*)=2 AND bool_and(z=0) FROM gql.request(q) t(z bigint));
END $sort_hidden_warnings$;
\echo one grouped result with two nulls in each hidden occurrence
DO $sort_group_warnings$
BEGIN
    ASSERT (SELECT z=2 FROM gql.request(
        'MATCH (n:N) RETURN COUNT(*) AS z GROUP BY () ORDER BY COUNT(n.x),COUNT(n.x)')
        t(z bigint));
    -- A list longer than the SQL target list still accepts the
    -- previous non-null, repeated expression without adding columns.
    ASSERT (SELECT count(*)=2 AND bool_and(z=1) FROM gql.request(
        'MATCH (n:N) RETURN COUNT(n.v) AS z ORDER BY ' ||
        repeat('COUNT(n.v),',1699) || 'COUNT(n.v)') t(z bigint));
END $sort_group_warnings$;
-- GF20. The repeated COUNT(*) is a peer key and cannot eliminate
-- NULL. Keep the warning oracle small even across the SQL column limit.
\echo two hidden occurrences among 1700 keys before LIMIT zero
DO $sort_shared_warnings$
DECLARE
    q text := 'MATCH (n:N) RETURN COUNT(*) AS z ORDER BY COUNT(n.x),' ||
              repeat('COUNT(*),',1698) || 'COUNT(n.x) DESC LIMIT 0';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(z bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(q,'(n:N)','(n:Missing)')) t(z bigint));
END $sort_shared_warnings$;
\echo a projected constant and two repeated expressions before DISTINCT
DO $sort_distinct_warnings$
BEGIN
    ASSERT (SELECT array_agg(z)=ARRAY[0::bigint] FROM gql.request(
        'MATCH (n:N) RETURN DISTINCT COUNT(NULL) AS z ORDER BY z,COUNT(NULL),COUNT(NULL) DESC')
        t(z bigint));
END $sort_distinct_warnings$;
\echo two hidden aggregates before DISTINCT and LIMIT zero
DO $sort_distinct_hidden$
DECLARE
    q text := 'MATCH (n:N) RETURN DISTINCT COUNT(*) AS z ORDER BY COUNT(n.x),' ||
              repeat('COUNT(*),',1698) || 'COUNT(n.x) DESC LIMIT 0';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(z bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(q,'(n:N)','(n:Missing)')) t(z bigint));
END $sort_distinct_hidden$;
\echo two hidden aggregate occurrences with both levels of DISTINCT
DO $sort_distinct_grouped$
BEGIN
    ASSERT (SELECT z=2 FROM gql.request(
        'MATCH (n:N) RETURN DISTINCT COUNT(*) AS z GROUP BY () ORDER BY COUNT(DISTINCT n.x),COUNT(DISTINCT n.x)')
        t(z bigint));
END $sort_distinct_grouped$;
\echo three aggregate occurrences in compound and direct keys
DO $sort_mixed_aggregates$
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n:N) RETURN COUNT(*) AS z ORDER BY COUNT(n.x)+1,COUNT(n.x),COUNT(n.x) LIMIT 0')
        t(z bigint));
END $sort_mixed_aggregates$;
\echo two compound keys before grouped DISTINCT
DO $sort_compound_aggregates$
BEGIN
    ASSERT (SELECT z=2 FROM gql.request(
        'MATCH (n:N) RETURN DISTINCT COUNT(*) AS z GROUP BY () ORDER BY COUNT(DISTINCT n.x)+1,COUNT(DISTINCT n.x)+1')
        t(z bigint));
END $sort_compound_aggregates$;
\echo three occurrences with a shared visible aggregate and a result alias
DO $sort_aggregate_alias$
BEGIN
    ASSERT (SELECT z=0 FROM gql.request(
        'MATCH (n:N) RETURN COUNT(n.x) AS z GROUP BY () ORDER BY COUNT(n.x)+z+COUNT(n.x)')
        t(z bigint));
END $sort_aggregate_alias$;
\echo two written aggregates and one shared alias before DISTINCT
DO $sort_distinct_alias$
BEGIN
    ASSERT (SELECT array_agg(z)=ARRAY[0::bigint] FROM gql.request(
        'MATCH (n:N) RETURN DISTINCT COUNT(n.x) AS z ORDER BY COUNT(n.x)+z')
        t(z bigint));
END $sort_distinct_alias$;
\echo one visible and two hidden occurrences before pagination
DO $sort_distinct_alias_page$
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n:N) RETURN DISTINCT COUNT(n.x) AS z GROUP BY () ORDER BY COUNT(n.x)+z,COUNT(n.x) LIMIT 0')
        t(z bigint));
END $sort_distinct_alias_page$;
\echo two hidden DISTINCT operands on two grouped rows
DO $sort_group_batch$
BEGIN
    ASSERT (SELECT z=2 FROM gql.request(
        'MATCH (n:N) RETURN COUNT(*) AS z GROUP BY () ORDER BY COUNT(DISTINCT n.x),' ||
        repeat('COUNT(*),',831) || 'COUNT(DISTINCT n.x)') t(z bigint));
END $sort_group_batch$;
-- §4.8.2 and §16.3 GR 6. Each of two callers must evaluate
-- both candidates before the identity join. Neither a witness
-- cached across callers nor an early DISTINCT stop is equivalent.
\echo two candidates for each of two correlated calls
DO $child_witnesses$
DECLARE
    q text := 'MATCH (n:N) RETURN EXISTS { MATCH (n:N)
               WHERE EXISTS { RETURN COUNT(NULL) AS w } RETURN TRUE AS k } AS b';
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(b) FROM gql.request(q) t(b boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(q,'MATCH (n:N) RETURN EXISTS',
                                                       'MATCH (n:Missing) RETURN EXISTS')) t(b boolean));
END $child_witnesses$;
\echo complete both candidates before DISTINCT
DO $child_distinct_witnesses$
DECLARE
    q text := 'MATCH (n:N) RETURN EXISTS { MATCH (n:N WHERE EXISTS { RETURN COUNT(NULL) AS w })
               RETURN DISTINCT TRUE AS k } AS b';
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(b) FROM gql.request(q) t(b boolean));
END $child_distinct_witnesses$;
\echo complete both candidates before an uncorrelated DISTINCT
DO $child_distinct_candidates$
DECLARE
    q text := 'MATCH (:N) RETURN EXISTS { MATCH (m:N)
               WHERE EXISTS { RETURN COUNT(NULL) AS w } RETURN DISTINCT TRUE AS k } AS b';
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH (m:N)')]),q;
    ASSERT pg_temp.check_heading_flags(replace(q,'(m:N)','(:N)'),ARRAY[]::integer[]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(b) FROM gql.request(q) t(b boolean));
END $child_distinct_candidates$;
\echo one null candidate per caller
DO $child_candidate_value$
DECLARE
    q text := 'MATCH (n:N) RETURN EXISTS { MATCH (n:N)
               WHERE EXISTS { RETURN COUNT(NULLIF(n.v,1)) AS w } RETURN TRUE AS k } AS b';
BEGIN
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(b) FROM gql.request(q) t(b boolean));
END $child_candidate_value$;
\echo complete the top level candidates before DISTINCT
DO $root_distinct_candidates$
DECLARE
    q text := 'MATCH (:N) WHERE EXISTS { RETURN COUNT(NULL) AS w } RETURN DISTINCT TRUE AS b';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=1 AND bool_and(b) FROM gql.request(q) t(b boolean));
END $root_distinct_candidates$;
\echo one occurrence on four nested rows
DO $child_nested$
BEGIN
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { MATCH (m:N) RETURN EXISTS { RETURN COUNT(NULL) AS x } AS z } AS v')
        t(v boolean));
END $child_nested$;
\echo one reached branch and an empty input
DO $child_branch$
BEGIN
    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE v)=1 FROM gql.request(
        'MATCH (n:N) RETURN CASE WHEN n.v=1 THEN EXISTS { RETURN COUNT(NULL) AS x } ELSE FALSE END AS v')
        t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n:Missing) RETURN EXISTS { RETURN COUNT(NULL) AS x } AS v') t(v boolean));
END $child_branch$;
-- §§4.8.2 L2.3 and 20.7. Evaluate the selected second child in its own
-- context. The following MATCH still sees the original pair, including
-- the two occurrences of each input row.
BEGIN;
DO $child_order_fixture$
BEGIN
    PERFORM gql.request('INSERT (:ParentOrder482 {k:1}),(:ParentOrder482 {k:2}),
        (:RepeatOrder482),(:RepeatOrder482)');
    PERFORM gql.request('INSERT (:MiddleOrder482 {k:1}),(:MiddleOrder482 {k:2}),
        (:MiddleOrder482 {k:3})');
    PERFORM gql.request('INSERT (:LeftOrder482 {p:1,m:1}),(:LeftOrder482 {p:1,m:2}),
        (:LeftOrder482 {p:1,m:3}),(:LeftOrder482 {p:2,m:1})');
    PERFORM gql.request('INSERT (:RightOrder482 {p:1,m:2}),(:RightOrder482 {p:2,m:1}),
        (:RightOrder482 {p:2,m:2})');
    PERFORM gql.request('INSERT (:EndOrder482 {p:1,m:2,mark:TRUE}),(:EndOrder482 {p:2,m:1,mark:FALSE})');
END $child_order_fixture$;

CREATE FUNCTION pg_temp.child_execution_order(swapped boolean) RETURNS boolean LANGUAGE plpgsql AS $case$
DECLARE
    left_operand constant text := 'EXISTS { MATCH (p:LeftOrder482)
        WHERE p.p=n.k AND p.m=m.k RETURN COUNT(p.absent) AS observed }';
    right_operand constant text := 'EXISTS { MATCH (p:RightOrder482)
        WHERE p.p=n.k AND p.m=m.k RETURN COUNT(p.absent) AS observed }';
    q text := format('MATCH (:RepeatOrder482),(n:ParentOrder482)
        MATCH (m:MiddleOrder482) WHERE CASE WHEN %s THEN %s ELSE FALSE END
        MATCH (z:EndOrder482) WHERE z.p=n.k AND z.m=m.k
        RETURN n.k=1 AS is_left,m.k=2 AS is_high,z.mark IS TRUE AS marked',
        CASE WHEN swapped THEN right_operand ELSE left_operand END,
        CASE WHEN swapped THEN left_operand ELSE right_operand END);
BEGIN
    ASSERT pg_temp.check_heading_flags(q,
        ARRAY[1,strpos(q,'MATCH (m:MiddleOrder482)'),strpos(q,'MATCH (p:LeftOrder482)'),
              strpos(q,'MATCH (p:RightOrder482)'),strpos(q,'MATCH (z:EndOrder482)')]),q;
    RETURN (SELECT count(*)=4 AND count(*) FILTER (WHERE is_left)=2
                   AND bool_and(is_left IS NOT DISTINCT FROM is_high)
                   AND bool_and(is_left IS NOT DISTINCT FROM marked)
            FROM gql.request(q) t(is_left boolean,is_high boolean,marked boolean));
END $case$;

\echo left condition selects the second child
DO $child_execution_order$
BEGIN
    ASSERT pg_temp.child_execution_order(false);
END $child_execution_order$;
\echo right condition selects the second child
DO $child_execution_order_swap$
BEGIN
    ASSERT pg_temp.child_execution_order(true);
END $child_execution_order_swap$;
ROLLBACK;

-- §§4.15.4 D23 and 22.12 GR 2. Compare the values of corresponding
-- fields even when another field already distinguishes the rows.
BEGIN;
CREATE FUNCTION pg_temp.check_distinct_field_domains(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_distinct_field_domains' LANGUAGE C STRICT;
DO $distinct_field_values$
DECLARE
    value_expr constant text := 'CASE WHEN n.active IS TRUE THEN n.v END AS val';
    projection text;
    item record;
    q text;
BEGIN
    PERFORM gql.request('INSERT (:D23ProbeMixed {mark:TRUE,active:TRUE,v:TRUE}),
        (:D23ProbeMixed {mark:FALSE,active:TRUE,v:''yes''})');
    PERFORM gql.request('INSERT (:D23ProbeBools {mark:TRUE,active:TRUE,v:TRUE}),
        (:D23ProbeBools {mark:TRUE,active:TRUE,v:TRUE}),(:D23ProbeBools {mark:TRUE,active:TRUE,v:FALSE})');
    PERFORM gql.request('INSERT (:D23ProbeTexts {mark:TRUE,active:TRUE,v:''yes''}),
        (:D23ProbeTexts {mark:TRUE,active:TRUE,v:''yes''}),(:D23ProbeTexts {mark:FALSE,active:TRUE,v:''yes''}),
        (:D23ProbeTexts {mark:FALSE,active:TRUE,v:''no''})');
    PERFORM gql.request('INSERT (:D23ProbeNulls {mark:TRUE,active:FALSE,v:TRUE}),
        (:D23ProbeNulls {mark:TRUE,active:FALSE,v:''yes''}),(:D23ProbeNulls {mark:FALSE,active:TRUE,v:''yes''}),
        (:D23ProbeNulls {mark:FALSE,active:FALSE})');

    FOREACH projection IN ARRAY ARRAY['TRUE','n.mark IS TRUE'] LOOP
        q := 'MATCH (n:D23ProbeMixed) RETURN DISTINCT '||projection||' AS mark,'||value_expr;
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT pg_temp.check_distinct_field_domains('ctx25',q,projection = 'TRUE');
        BEGIN
            PERFORM FROM gql.request(q) t(mark boolean,val gql.property_scalar);
            RAISE EXCEPTION 'accepted incomparable corresponding values in %',q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
    END LOOP;

    FOR item IN VALUES
        ('D23ProbeBools',ARRAY['[true,true,null,false]','[true,false,null,false]']::jsonb[]),
        ('D23ProbeTexts',ARRAY['[true,null,"yes",false]','[false,null,"yes",false]',
                               '[false,null,"no",false]']::jsonb[]),
        ('D23ProbeNulls',ARRAY['[true,null,null,true]','[false,null,"yes",false]',
                               '[false,null,null,true]']::jsonb[])
    LOOP
        q := format('MATCH (n:%s) RETURN DISTINCT n.mark IS TRUE AS mark,%s',item.column1,value_expr);
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT pg_temp.check_distinct_field_domains('ctx25',q,false);
        ASSERT (
            WITH expected AS (
                SELECT * FROM unnest(item.column2)
            ), actual AS (
                SELECT jsonb_build_array(mark,scalar.truth,convert_from(scalar.utf8,'UTF8'),val IS NULL)
                    FROM gql.request(q) t(mark boolean,val gql.property_scalar)
                    LEFT JOIN LATERAL gql.unpack_property_scalar(val) AS scalar ON true
            )
            SELECT NOT EXISTS (
                (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                UNION ALL
                (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected))
        ),q;
    END LOOP;
END $distinct_field_values$;
ROLLBACK;

-- §§14.11 GR 3–4 and 19.4 GR 1. Complete the projected rows before
-- DISTINCT compares their values, even when EXISTS needs only cardinality.
\echo projections complete before a DISTINCT comparison failure
DO $distinct_projection_completion$
DECLARE
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH distinct_completion ANY');
    PERFORM gql.request('SESSION SET GRAPH distinct_completion');
    PERFORM gql.request('INSERT (:N {a:1,k:1}),(:N {a:"x",k:2}),(:N {a:2,k:3}),(:N {a:1,k:4})');
    FOR q IN VALUES
        ('RETURN EXISTS { MATCH (n:N) RETURN DISTINCT n.a AS a,
            CASE WHEN n.k=3 THEN 1/0 ELSE 1 END AS b } AS v'),
        ('RETURN EXISTS { MATCH (n:N) RETURN DISTINCT CASE WHEN n.k=3 THEN 1/0 ELSE 1 END AS b,
            n.a AS a } AS v')
    LOOP
        ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH ')]),q;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'DISTINCT bypassed a failing projection in %',q;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
    q := 'RETURN EXISTS { MATCH (n:N) RETURN DISTINCT n.a AS a,
        EXISTS { RETURN COUNT(NULL) AS c } AS b } AS v';
    ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH ')]),q;
    BEGIN
        PERFORM FROM gql.request(q) AS t(v boolean);
        RAISE EXCEPTION 'DISTINCT accepted incompatible domains in %',q;
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT NOT v FROM gql.request(replace(q,'(n:N)','(n:Missing)')) AS t(v boolean)),q;
    q := 'RETURN EXISTS { MATCH (n:N) RETURN DISTINCT n.missing AS a, TRUE AS b } AS v';
    ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH ')]),q;
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    PERFORM gql.request('SESSION SET GRAPH ctx25');
    PERFORM gql.request('DROP GRAPH distinct_completion');
END $distinct_projection_completion$;

-- §§14.10 GR1 and 14.11 GR3. RETURN completes before a terminal
-- key is compared. GA04 and computed GQ14 keys are diagnostic controls.
BEGIN;
DO $terminal_projection_completion$
DECLARE
    quantifier text;
    keys text;
    nested boolean;
    fail boolean;
    q text;
    state text;
    detail text;
    expected text[];
BEGIN
    PERFORM gql.request('INSERT (:TerminalOrder {k:1,x:1}),(:TerminalOrder {k:2}),
                                (:TerminalOrder {k:3,x:TRUE}),(:TerminalOrder {k:4,x:"x"})');
    FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
    FOREACH keys IN ARRAY ARRAY['z','z,a','a,z','z DESC,z ASC,a','a,z DESC,z ASC',
                                'COALESCE(z,NULL),a','COALESCE(a,NULL),z'] LOOP
    FOREACH nested IN ARRAY ARRAY[false,true] LOOP
    FOREACH fail IN ARRAY ARRAY[true,false] LOOP
        q := 'MATCH (n:TerminalOrder) RETURN '||quantifier||'n.x AS z,'||
             'CASE WHEN n.k=4 THEN 1/'||CASE WHEN fail THEN '0' ELSE '1' END||
             ' ELSE 1 END AS a ORDER BY '||keys;
        IF nested THEN
            q := 'RETURN EXISTS { '||q||' } AS hit';
        END IF;
        expected := CASE WHEN keys LIKE 'COALESCE%' THEN ARRAY['GA04','GQ14'] ELSE ARRAY['GA04'] END;
        ASSERT ARRAY(SELECT DISTINCT feature_id FROM gql.flag(q,'ctx25') ORDER BY 1)=expected,q;
        BEGIN
            IF nested THEN
                PERFORM FROM gql.request(q) t(hit boolean);
            ELSE
                PERFORM FROM gql.request(q) t(z gql.property_scalar,a numeric);
            END IF;
            RAISE EXCEPTION 'missing projection or comparison error in %',q;
        EXCEPTION WHEN division_by_zero OR SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE, detail=PG_EXCEPTION_DETAIL;
            IF fail THEN
                ASSERT state='22012' AND detail='Status: error: data exception - division by zero',q;
            ELSE
                ASSERT state='22G04' AND detail='Status: error: data exception - values not comparable',q;
            END IF;
        END;
    END LOOP;
    END LOOP;
    END LOOP;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean));
END $terminal_projection_completion$;
ROLLBACK;

-- §19.4 GR 1 a). A nonempty child still evaluates each projected value.
BEGIN;
DO $existential_string_projection$
DECLARE
    queries constant text[] := ARRAY[
        'RETURN EXISTS { MATCH (n:ExistsProjection182) RETURN UPPER(n.s) AS text_value } AS hit',
        'RETURN EXISTS { MATCH (n:ExistsProjection182) RETURN MIN(UPPER(n.s)) AS text_value } AS hit'];
    q text;
BEGIN
    FOREACH q IN ARRAY queries LOOP
        ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH ')]),q;
        ASSERT ARRAY(SELECT hit FROM gql.request(q) t(hit boolean))
            IS NOT DISTINCT FROM ARRAY[false],q;
    END LOOP;

    PERFORM gql.request('INSERT (:ExistsProjection182 {s:''fox''}),(:ExistsProjection182 {s:''Fox''})');
    ASSERT ARRAY(SELECT folded_ok FROM gql.request(
        'MATCH (n:ExistsProjection182) RETURN UPPER(n.s) = ''FOX'' AS folded_ok') t(folded_ok boolean))
        IS NOT DISTINCT FROM ARRAY[true,true];
    FOREACH q IN ARRAY queries LOOP
        ASSERT ARRAY(SELECT hit FROM gql.request(q) t(hit boolean))
            IS NOT DISTINCT FROM ARRAY[true],q;
    END LOOP;

    PERFORM gql.request('INSERT (:ExistsProjection182 {s:TRUE})');
    FOREACH q IN ARRAY queries LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(hit boolean);
            RAISE EXCEPTION 'EXISTS accepted a non-string operand in %',q;
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
    END LOOP;

    PERFORM gql.request('INSERT (:ExistsMinWarning)');
END $existential_string_projection$;

-- §5.3.2.4 D9. Qualify a reached MATCH before its empty sibling.
DO $sibling_match_order$
DECLARE
    q text;
    code text;
    detail text;
BEGIN
    q := 'MATCH (n:ExistsProjection182) WHERE UPPER(n.s) = ''FOX''
          MATCH (:SiblingOrderMissing) RETURN TRUE AS hit';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1,strpos(q,'MATCH (:SiblingOrderMissing)')]),q;
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'later empty MATCH suppressed a prior diagnostic';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS code = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
        ASSERT code = '22G03' AND detail = 'Status: error: data exception - invalid value type';
    END;
    q := 'MATCH (:SiblingOrderMissing)
          MATCH (n:ExistsProjection182) WHERE UPPER(n.s) = ''FOX'' RETURN TRUE AS hit';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[strpos(q,'MATCH (n:ExistsProjection182)')]),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(hit boolean)),q;
END $sibling_match_order$;

-- §§5.3.2.4 D5, 19.4 GR1, and 20.7 GR2. Resolve a reached child
-- before NOT, CASE, and UPPER consume its result.
DO $nested_rule_order$
DECLARE
    trial record;
    q text;
    args gql.parameter[];
    result text;
    detail text;
BEGIN
    FOR trial IN VALUES
        (TRUE,'MATCH (w:NestedRuleMissing)','ABSENT'),
        (TRUE,'OPTIONAL MATCH (w:NestedRuleMissing)','FOUND'),
        (FALSE,'MATCH (w:ExistsProjection182)','SKIPPED'),
        (TRUE,'MATCH (w:ExistsProjection182)','22G03')
    LOOP
        q := format('RETURN UPPER(CASE WHEN $take THEN
             CASE WHEN NOT EXISTS { %s RETURN UPPER(w.s) AS word }
                  THEN ''absent'' ELSE ''found'' END ELSE ''skipped'' END) AS v',
             trial.column2);
        args := ARRAY[ROW('take',gql.pack_property_scalar(trial.column1))::gql.parameter];
        ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(q,'MATCH ')]),q;
        BEGIN
            SELECT t.v INTO STRICT result FROM gql.request(q,args) t(v text);
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS result = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type',q;
        END;
        ASSERT result IS NOT DISTINCT FROM trial.column3,q;
    END LOOP;
END $nested_rule_order$;

-- §20.7 SR1(b). Resolve the implicit NULLIF equality only in the
-- chosen branch, using the types of the stored-value expressions.
DO $nullif_stored_operands$
DECLARE
    trial record;
    q text;
    observed boolean;
    code text;
    detail text;
BEGIN
    PERFORM gql.request('INSERT (:NullifStored194 {active:TRUE,word:''fox''}),(:NullifGuard194)');
    FOR trial IN SELECT * FROM (VALUES
        ('NullifGuard194','NULLIF(n.active IS TRUE,UPPER(n.word)) IS TRUE','00000'),
        ('NullifMissing194','NULLIF(n.active IS TRUE,UPPER(n.word)) IS TRUE','22G04'),
        ('NullifGuard194','NULLIF(UPPER(n.word),n.active IS TRUE) IS NULL','00000'),
        ('NullifMissing194','NULLIF(UPPER(n.word),n.active IS TRUE) IS NULL','22G04'),
        ('NullifMissing194','NULLIF(n.active IS TRUE,UPPER(n.absent)) IS TRUE AND
                             NULLIF(UPPER(n.absent),n.active IS TRUE) IS NULL','00000'),
        ('NullifMissing194','NULLIF(n.active IS TRUE,TRUE) IS NULL AND
                             NULLIF(UPPER(n.word),''fox'')=''FOX''','00000')
    ) AS cases(label,expr,expected) LOOP
        q := format('MATCH (n:NullifStored194) RETURN
                     CASE WHEN EXISTS { (:%s) } THEN TRUE ELSE %s END AS ok',
                     trial.label,trial.expr);
        ASSERT pg_temp.check_heading_flags(q,ARRAY[1]),q;
        code := '00000';
        BEGIN
            SELECT ok INTO STRICT observed FROM gql.request(q) t(ok boolean);
            ASSERT observed IS TRUE,q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS code = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable',q;
        END;
        ASSERT code = trial.expected,q;
    END LOOP;
END $nullif_stored_operands$;

-- §5.3.1 D4. A NULL reference stops the property read. LEFT and
-- RIGHT then return NULL before checking the length. COUNT(*) still
-- counts the row supplied by OPTIONAL MATCH. The named heading is
-- independently an extension; the operator checks remain unchanged.
DO $rule_transfer$
DECLARE
    unmatched constant text := 'MATCH (n:RuleTransferMissing)';
    count_result constant text := ' RETURN COUNT(*) AS nrows';
    slice text;
    q text;
    detail text;
    flags text[];
    counted bigint;
    word gql.property_scalar;
BEGIN
    PERFORM gql.request('INSERT (:RuleTransferString {s:''fox''})');
    SELECT ARRAY(SELECT feature_id||'@'||character_position
                 FROM gql.flag('OPTIONAL '||unmatched||count_result)) INTO flags;
    ASSERT flags = ARRAY['GA04@10'], 'COUNT flags: '||flags::text;
    SELECT nrows INTO STRICT counted FROM gql.request('OPTIONAL '||unmatched||count_result) t(nrows bigint);
    ASSERT counted = 1, format('count on optional row: %s',counted);
    ASSERT NOT EXISTS (SELECT FROM gql.request(unmatched||count_result) t(nrows bigint)), 'count on empty input';
    FOREACH slice IN ARRAY ARRAY['LEFT','RIGHT'] LOOP
        q := format(' RETURN %s(n.s,-1) AS word',slice);
        SELECT ARRAY(SELECT feature_id||'@'||character_position
                     FROM gql.flag('OPTIONAL '||unmatched||q)) INTO flags;
        ASSERT flags = ARRAY['GA04@10'], q||' flags: '||flags::text;
        SELECT t.word INTO STRICT word
        FROM gql.request('OPTIONAL '||unmatched||q) t(word gql.property_scalar);
        ASSERT word IS NULL,q;
        ASSERT NOT EXISTS (SELECT FROM gql.request(unmatched||q) t(word gql.property_scalar)),q;
        BEGIN
            SELECT t.word INTO STRICT word
            FROM gql.request('MATCH (n:RuleTransferString)'||q) t(word gql.property_scalar);
            RAISE EXCEPTION 'negative length accepted on a non-NULL source in %',q;
        EXCEPTION WHEN SQLSTATE '22011' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - substring error',q;
        END;
    END LOOP;
END $rule_transfer$;

-- §5.3.1 D3. Apply the fixed MATCH condition before computing
-- projected fields, then eliminate duplicates from the completed rows.
DO $general_rule_order$
DECLARE
    projection constant text := ' RETURN DISTINCT UPPER(n.word) = ''FOX'' AS ok';
    query_prefix constant text := 'MATCH (n:GeneralRuleOrder) WHERE n.enabled IS ';
    q text;
    observed boolean;
    detail text;
BEGIN
    PERFORM gql.request($gql$INSERT
        (:GeneralRuleOrder {word:'Fox',enabled:TRUE}),
        (:GeneralRuleOrder {word:'fox',enabled:TRUE}),
        (:GeneralRuleOrder {word:FALSE,enabled:FALSE})$gql$);
    q := query_prefix||'TRUE'||projection;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    SELECT t.ok INTO STRICT observed FROM gql.request(q) t(ok boolean);
    ASSERT observed IS TRUE,q;

    q := query_prefix||'FALSE'||projection;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    BEGIN
        SELECT t.ok INTO STRICT observed FROM gql.request(q) t(ok boolean);
        RAISE EXCEPTION 'invalid projected value survived %',q;
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type',q;
    END;
END $general_rule_order$;

-- A unit aggregate eliminating NULL produces a row and a warning.
SET LOCAL client_min_messages = notice;
\echo EXISTS keeps the null-elimination warning from its STRING aggregate
SELECT hit FROM gql.request('RETURN EXISTS { MATCH (n:ExistsMinWarning)
    RETURN MIN(UPPER(n.word)) AS text_value } AS hit') t(hit boolean);
ROLLBACK;

-- GA05 and GV38. A truncating byte CAST can issue 01004 even
-- without any aggregate. An unselected arm must stay silent.
\echo two byte truncations in two child evaluations
DO $child_byte_warnings$
BEGIN
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(
        $q$MATCH (n:N) RETURN EXISTS { RETURN CAST(X'4100' AS BINARY(1)) AS w } AS hit$q$)
        t(hit boolean));
    ASSERT (SELECT count(*)=2 AND NOT bool_or(hit) FROM gql.request(
        $q$MATCH (n:N) RETURN CASE WHEN FALSE THEN EXISTS {
            RETURN CAST(X'4100' AS BINARY(1)) AS w } ELSE FALSE END AS hit$q$)
        t(hit boolean));
END $child_byte_warnings$;
-- §§15.1, 16.17: the preceding page can consume the only input row.
\echo no warnings from CALL with empty input
DO $paged_call_empty$
BEGIN
    ASSERT (SELECT NOT v FROM gql.request(
        $q$RETURN EXISTS { LIMIT 0 CALL { RETURN CAST(X'4100' AS BINARY(1)) AS item }
            RETURN item } AS v$q$) t(v boolean));
END $paged_call_empty$;
\echo one warning from the page and none from the skipped CALL
DO $paged_call_key$
BEGIN
    ASSERT (SELECT NOT v FROM gql.request(
        $q$RETURN EXISTS { ORDER BY CAST(X'4100' AS BINARY(1)) LIMIT 0
            CALL { RETURN CAST(X'4100' AS BINARY(1)) AS item } RETURN item } AS v$q$) t(v boolean));
END $paged_call_key$;
\echo two warnings from two CALL input rows
DO $paged_call_live$
BEGIN
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        $q$MATCH (n:N) RETURN EXISTS { LIMIT 1 CALL () { RETURN CAST(X'4100' AS BINARY(1)) AS item }
            RETURN item } AS v$q$) t(v boolean));
END $paged_call_live$;
\echo four byte truncations before the identity join
DO $child_candidate_byte_warnings$
BEGIN
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(
        $q$MATCH (n:N) RETURN EXISTS { MATCH (n:N)
            WHERE EXISTS { RETURN CAST(X'4100' AS BINARY(1)) AS w }
            RETURN DISTINCT TRUE AS k } AS hit$q$) t(hit boolean));
END $child_candidate_byte_warnings$;
\echo one optional fallback and two outlined probes
DO $child_dispatch$
BEGIN
    ASSERT (SELECT count(*)=1 AND bool_and(v) FROM gql.request(
        'OPTIONAL MATCH (n:Missing) RETURN EXISTS { RETURN COUNT(NULL) AS x } AS v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:N) RETURN COALESCE('||repeat('NULLIF(EXISTS { RETURN COUNT(*) AS ok }, TRUE),',520)||
        'EXISTS { RETURN COUNT(NULL) AS warn }) AS v') t(v boolean));
    PERFORM gql.request('DROP GRAPH ctx25');
    PERFORM gql.request('SESSION CLOSE');
END $child_dispatch$;
\set VERBOSITY default
SET client_min_messages = error;

-- §4.8.4. The compiled CASE produces NULL on a selected arm and
-- evaluates the EXISTS fallback only when no prefix arm matches.
-- Alternating results keeps the planner from merging identical arms.
CREATE FUNCTION pg_temp.check_scalar_outcome_fallback(text, text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_scalar_outcome_fallback' LANGUAGE C STRICT;
DO $scalar_outcome_fallback$
DECLARE
    q constant text := 'MATCH (p:OutcomeP) OPTIONAL MATCH (p)-[:Hit]->(n:OutcomeN)
        RETURN CASE WHEN p.selected IS TRUE THEN NULL '||
        repeat('WHEN FALSE THEN TRUE WHEN FALSE THEN FALSE ',260)||
        'ELSE EXISTS { MATCH (m:OutcomeN)
            WHERE 1/(CASE WHEN n IS NULL THEN 0 ELSE 1 END)>0 RETURN TRUE AS hit }
        END AS v,n IS NOT NULL AS k ORDER BY k';
BEGIN
    PERFORM gql.request('CREATE GRAPH scalar_outcome ANY');
    PERFORM gql.request('SESSION SET GRAPH scalar_outcome');
    PERFORM gql.request('INSERT (:OutcomeP {selected:FALSE})-[:Hit]->(:OutcomeN),
                                (:OutcomeP {selected:TRUE})');
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'scalar_outcome'));
    ASSERT pg_temp.check_scalar_outcome_fallback('scalar_outcome',q);
    ASSERT (SELECT array_agg(v ORDER BY k) IS NOT DISTINCT FROM ARRAY[NULL,true]
               AND array_agg(k ORDER BY k) IS NOT DISTINCT FROM ARRAY[false,true]
            FROM gql.request(q) t(v boolean,k boolean));
    PERFORM gql.request('DROP GRAPH scalar_outcome SESSION CLOSE');
END $scalar_outcome_fallback$;

-- §5.3.2.3. Reuse the same SQL call site after changing the catalog,
-- session and request descriptors. Neither an empty input nor a true
-- left operand can hide a missing or incompatible static binding.
DO $descriptor_time$
DECLARE
    args gql.parameter[];
    expected text;
    stage integer;
    rows_seen integer;
BEGIN
    PERFORM gql.request('CREATE GRAPH descriptor_time ANY');
    PERFORM gql.request('SESSION SET GRAPH descriptor_time SESSION SET VALUE $v = TRUE');
    FOR stage IN 1..12 LOOP
        expected := NULL;
        args := ARRAY[]::gql.parameter[];
        CASE stage
        WHEN 1 THEN NULL;
        WHEN 2 THEN
            PERFORM gql.request('SESSION RESET PARAMETER $v');
            expected := '42000';
        WHEN 3 THEN
            PERFORM gql.request('SESSION SET VALUE $v = 7');
            expected := '42000';
        WHEN 4 THEN
            PERFORM gql.request('SESSION RESET PARAMETER $v');
            args := ARRAY[ROW('v',gql.pack_property_scalar(false))::gql.parameter];
        WHEN 5 THEN expected := '42000';
        WHEN 6 THEN
            PERFORM gql.request('SESSION SET VALUE $v = FALSE');
        WHEN 7 THEN
            args := ARRAY[ROW('v',gql.pack_property_scalar(1))::gql.parameter];
            expected := '42000';
        WHEN 8 THEN
            PERFORM gql.request('INSERT (:N)');
        WHEN 9 THEN
            PERFORM gql.request('DROP GRAPH descriptor_time');
            expected := '22G11';
        WHEN 10 THEN
            PERFORM gql.request('CREATE GRAPH descriptor_time ANY');
            expected := '22G11';
        WHEN 11 THEN
            PERFORM gql.request('SESSION SET GRAPH descriptor_time');
        WHEN 12 THEN
            PERFORM gql.request('INSERT (:N)');
        END CASE;
        BEGIN
            SELECT count(*) INTO rows_seen FROM gql.request(
                'MATCH (:N) RETURN TRUE OR $v AS ok',args) AS t(ok boolean) WHERE ok;
            ASSERT expected IS NULL AND rows_seen=CASE WHEN stage IN (8,12) THEN 1 ELSE 0 END,stage;
        EXCEPTION WHEN SQLSTATE '42000' OR SQLSTATE '22G11' THEN
            ASSERT expected=SQLSTATE,stage;
        END;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH descriptor_time');
END $descriptor_time$;

-- §4.3.4 (IV011). Exercise every open graph property tag through both
-- kinds of element, including stored NULL and absent entries. Test both
-- the property site and a column transmitted through a query boundary.
DO $property_sites$
DECLARE
    props gql.property_map := gql.pack_property_map(
        ARRAY['b','j','i','d','f','s','z'], ARRAY[
            gql.pack_property_scalar(false),gql.pack_property_scalar(7),
            gql.pack_property_scalar('-9223372036854775808'::bigint),
            gql.pack_property_scalar(7.250::numeric),gql.pack_property_scalar(1.75::float8),
            gql.pack_property_scalar(decode('6100e69db1','hex')),NULL]);
    prefix constant text := 'USE property_sites MATCH (n:A)-[e:L]->() RETURN ';
    item record;
    owner_name text;
    expr text;
    q text;
    r record;
BEGIN
    PERFORM gql.request('CREATE GRAPH property_sites ANY');
    PERFORM gql.request('USE property_sites INSERT (:A)-[:L]->(:B)');
    UPDATE property_sites.nodes SET properties=props WHERE 'A'=ANY(labels);
    UPDATE property_sites.edges SET properties=props;
    FOREACH owner_name IN ARRAY ARRAY['n','e'] LOOP
        FOR item IN VALUES ('b','BOOLEAN'),('j','INT32'),('i','INT64'),('d','DECIMAL(6,3)'),
                           ('f','FLOAT64'),('s','STRING'),('z',NULL),('missing',NULL) LOOP
            expr := owner_name || '.' || item.column1;
            FOREACH q IN ARRAY ARRAY[
                prefix || format('%1$s IS TYPED PROPERTY VALUE AS a, %1$s IS TYPED ANY PROPERTY VALUE NOT NULL AS b,
                                 %1$s IS TYPED %2$s AS c',expr,coalesce(item.column2,'NULL')),
                prefix || expr || ' AS p NEXT RETURN p IS TYPED ANY PROPERTY VALUE AS a,
                    p IS TYPED PROPERTY VALUE NOT NULL AS b, p IS TYPED ' || coalesce(item.column2,'NULL') || ' AS c'
            ] LOOP
                SELECT * INTO STRICT r FROM gql.request(q) AS t(a boolean,b boolean,c boolean);
                ASSERT r.a AND r.b=(item.column2 IS NOT NULL) AND r.c,q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('DROP GRAPH property_sites');
END $property_sites$;

-- §5.3.3. Capture every dependent catalog object, including implicit
-- indexes, row types and internal triggers. Inspect the old OIDs after
-- replacement and deletion, even when the same names are reused.
BEGIN;
CREATE TEMP TABLE graph_parts (classid oid, objid oid, PRIMARY KEY(classid,objid)) ON COMMIT DROP;
CREATE TEMP TABLE shared_parts (classid oid, objid oid, PRIMARY KEY(classid,objid)) ON COMMIT DROP;
DO $auxiliary_objects$
DECLARE
    item record;
    storage oid;
    peer oid;
    live boolean;
    replace_first boolean := true;
    g text;
BEGIN
    PERFORM gql.request('CREATE GRAPH aux_peer ANY CREATE GRAPH aux_owner ANY');
    peer := 'aux_peer._graph'::regclass::oid;
    FOREACH g IN ARRAY ARRAY['aux_owner','aux_owner','aux_peer'] LOOP
        SELECT storage_schema::regnamespace::oid INTO STRICT storage FROM gql.graphs WHERE graph_name = g;
        ASSERT gql._check_graph(g);
        ASSERT (SELECT array_agg(relname::text ORDER BY relname::text COLLATE "C") =
                       ARRAY['_adj_base','_adj_delta','_graph','_ids','edges','nodes']
                FROM pg_class WHERE relnamespace=storage AND relkind='r');
        ASSERT (SELECT count(*)=1 FROM pg_class WHERE relnamespace=storage
                AND relkind='S' AND relname='id_seq');
        ASSERT (SELECT count(*)=2 FROM pg_class WHERE relnamespace=storage
                AND relkind='i' AND relname IN ('incoming','outgoing'));
        ASSERT (SELECT count(*)=1 FROM pg_proc WHERE pronamespace=storage AND proname='_record_adjacency');
        ASSERT (SELECT count(*)=2 FROM pg_policy p JOIN pg_class c ON c.oid=p.polrelid
                WHERE c.relnamespace=storage AND c.relname='_ids');
        ASSERT (SELECT count(*)=13 AND bool_and(tgenabled='O')
                FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
                WHERE c.relnamespace=storage AND NOT tgisinternal);
        INSERT INTO pg_temp.graph_parts
            WITH RECURSIVE owned(classid,objid) AS (
                VALUES ('pg_namespace'::regclass::oid,storage)
                UNION
                SELECT d.classid,d.objid FROM pg_depend d JOIN owned p
                    ON (d.refclassid,d.refobjid)=(p.classid,p.objid)
            ) SELECT * FROM owned;
        ASSERT (SELECT count(DISTINCT classid)=8 FROM pg_temp.graph_parts WHERE classid IN (
            'pg_class'::regclass,'pg_type'::regclass,'pg_namespace'::regclass,'pg_trigger'::regclass,
            'pg_policy'::regclass,'pg_proc'::regclass,'pg_constraint'::regclass,'pg_attrdef'::regclass));
        -- References out of this closure must survive, including the
        -- graph access methods, SQL types and shared trigger functions.
        INSERT INTO pg_temp.shared_parts
            SELECT DISTINCT d.refclassid,d.refobjid FROM pg_depend d
                JOIN pg_temp.graph_parts p USING (classid,objid)
                WHERE NOT EXISTS (SELECT FROM pg_temp.graph_parts x
                                  WHERE (x.classid,x.objid)=(d.refclassid,d.refobjid));
        ASSERT (SELECT count(DISTINCT classid)=2 FROM pg_temp.shared_parts
                WHERE classid IN ('pg_proc'::regclass,'pg_type'::regclass));
        IF replace_first THEN
            replace_first := false;
            PERFORM gql.request('USE aux_owner INSERT (:N)-[:E]->(:N)');
            BEGIN
                PERFORM gql.request('CREATE OR REPLACE GRAPH aux_owner ANY');
                RAISE SQLSTATE 'PZ001';
            EXCEPTION WHEN SQLSTATE 'PZ001' THEN NULL;
            END;
            ASSERT (SELECT count(*)=1 FROM aux_owner.edges);
            ASSERT storage='aux_owner'::regnamespace::oid;
            PERFORM gql.request('CREATE OR REPLACE GRAPH aux_owner ANY');
            ASSERT (SELECT count(*)=0 FROM aux_owner.nodes);
            PERFORM gql.request('USE aux_owner INSERT (:N)');
        ELSE
            PERFORM gql.request('DROP GRAPH ' || g);
        END IF;
        IF g='aux_owner' THEN
            ASSERT 'aux_peer._graph'::regclass::oid=peer AND gql._check_graph('aux_peer');
        END IF;
        FOR item IN SELECT DISTINCT classid::regclass AS catalog FROM pg_temp.graph_parts LOOP
            EXECUTE format('SELECT EXISTS (SELECT FROM %s c JOIN pg_temp.graph_parts p
                ON p.classid=$1 AND p.objid=c.oid)',item.catalog) INTO live USING item.catalog;
            ASSERT NOT live, item.catalog::text;
        END LOOP;
        FOR item IN SELECT DISTINCT classid::regclass AS catalog FROM pg_temp.shared_parts LOOP
            EXECUTE format('SELECT NOT EXISTS (SELECT FROM pg_temp.shared_parts p
                WHERE p.classid=$1 AND NOT EXISTS (SELECT FROM %s c WHERE c.oid=p.objid))',
                item.catalog) INTO live USING item.catalog;
            ASSERT live, item.catalog::text;
        END LOOP;
        DELETE FROM pg_temp.shared_parts;
        DELETE FROM pg_temp.graph_parts;
    END LOOP;
END $auxiliary_objects$;
ROLLBACK;

BEGIN;
CREATE ROLE "Principal 東";
GRANT USAGE ON SCHEMA gql TO "Principal 東";
SET LOCAL SESSION AUTHORIZATION "Principal 東";
DO $authorization_name$
BEGIN
    ASSERT (SELECT v = 'Principal 東' FROM gql.request('RETURN SESSION_USER AS v') AS t(v text));
    ASSERT NOT has_schema_privilege(SESSION_USER,'minimum','CREATE');
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN TRUE AS v') AS t(v boolean);
        RAISE EXCEPTION 'new principal inherited a working graph';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'this GQL expression requires a working graph', SQLERRM;
    END;
    PERFORM gql.request('SESSION SET VALUE $local_key = 5');
    ASSERT (SELECT v FROM gql.request('RETURN $local_key = 5 AS v') AS t(v boolean));
    PERFORM gql.request('SESSION CLOSE');
    ASSERT gql.session_time_zone_displacement() IS NULL;
    BEGIN
        PERFORM FROM gql.request('RETURN $local_key = 5 AS v') AS t(v boolean);
        RAISE EXCEPTION 'new session inherited a session parameter';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    ASSERT (SELECT v = 'Principal 東' FROM gql.request('RETURN SESSION_USER AS v') AS t(v text));
    ASSERT gql.session_time_zone_displacement() = '+00:00';
END $authorization_name$;
ROLLBACK;

-- The host selects the initial graph. Graph updates and USE are optional.
SELECT gql.request('SESSION SET GRAPH minimum');

-- §5.3.2.4. Containing and contained restrictions apply together.
-- A prohibited construct must fail even if its parent runs zero times.
DO $static_order$
DECLARE
    enclosing text;
    expr text;
    q text;
    forbidden constant text[] := ARRAY[
        'EXISTS { MATCH (q) RETURN NO BINDINGS }',
        'EXISTS { MATCH (q) YIELD NO BINDINGS RETURN q }',
        'EXISTS { MATCH (TEMP q) RETURN q }',
        'EXISTS { MATCH ()-[TEMP e]->() RETURN e }',
        'EXISTS { RETURN 1 IS TYPED GROUP LIST<INT> AS v }',
        'EXISTS { RETURN 1 IS TYPED LIST<ANY<INT>> AS v }'
    ];
    invalid constant text[] := ARRAY[
        'missing IS NULL','missing.k IS NULL','$missing IS NULL','NOT 1','1 AND TRUE',
        '1 = TRUE','TRUE < 1','TRUE+1=0','(TRUE-1)=0','UPPER(1) IS NULL',
        'SUM(TRUE) IS NULL','AVG(FALSE) IS NULL','COUNT(missing) = 0',
        'CASE WHEN 1 THEN TRUE ELSE FALSE END','CASE WHEN FALSE THEN 1 ELSE TRUE END',
        'COALESCE(TRUE,1)','NULLIF(TRUE,1)','1 || TRUE IS NULL','NOT (1=TRUE)','(1=TRUE) IS FALSE',
        'EXISTS { MATCH (q) RETURN missing AS v }','EXISTS { MATCH (q) RETURN 1 AS v,2 AS v }',
        'EXISTS { MATCH (q) RETURN 1 }','EXISTS { MATCH (q) WHERE missing=1 RETURN q }',
        'EXISTS { MATCH (q) RETURN q ORDER BY unknown_name }','EXISTS { RETURN * }',
        'EXISTS { MATCH (q) RETURN q AS x ORDER BY COUNT(*) }'
    ];
BEGIN
    ASSERT NOT EXISTS (SELECT FROM minimum.nodes);
    FOREACH enclosing IN ARRAY ARRAY[
        'RETURN %s AS ok',
        'MATCH (n) RETURN %s AS ok',
        'MATCH (n WHERE %s) RETURN TRUE AS ok',
        'MATCH (n) WHERE %s RETURN TRUE AS ok',
        'MATCH (n) OPTIONAL MATCH (m) WHERE %s RETURN TRUE AS ok',
        'MATCH (n) MATCH (m) WHERE %s RETURN TRUE AS ok',
        'MATCH (n) WHERE FALSE AND %s RETURN TRUE AS ok',
        'RETURN CASE WHEN TRUE THEN TRUE ELSE %s END AS ok',
        'RETURN TRUE OR %s AS ok',
        'RETURN COALESCE(TRUE,%s) AS ok',
        'RETURN CASE WHEN 1/0=0 THEN TRUE ELSE %s END AS ok',
        'RETURN COALESCE(1/0=0,%s) AS ok',
        'RETURN EXISTS { MATCH (m) RETURN %s AS v } AS ok',
        'RETURN EXISTS { MATCH (m) WHERE %s RETURN TRUE AS v } AS ok',
        'RETURN EXISTS { MATCH (m) RETURN %s AS v LIMIT 0 } AS ok',
        'RETURN CASE WHEN FALSE THEN EXISTS { MATCH (m) RETURN %s AS v } ELSE TRUE END AS ok'
    ] LOOP
        -- First prove the enclosing grammar and result type independently.
        q := format(replace(enclosing,'1/0','1/1'),'EXISTS { MATCH (TEMP) RETURN TEMP }');
        PERFORM FROM gql.request(q) t(ok boolean);
        PERFORM FROM gql.flag(q);
        FOREACH expr IN ARRAY forbidden || invalid LOOP
            q := format(enclosing,expr);
            IF expr = ANY(forbidden) THEN
                BEGIN
                    PERFORM FROM gql.flag(q);
                    RAISE EXCEPTION 'flagger accepted %',q;
                EXCEPTION WHEN syntax_error OR SQLSTATE '42000' THEN NULL;
                END;
            END IF;
            BEGIN
                PERFORM FROM gql.request(q) t(ok boolean);
                RAISE EXCEPTION 'accepted %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
        END LOOP;
    END LOOP;

    -- The one differing child cannot borrow a previous valid
    -- annotation merely because its inputs and all probes are empty.
    FOREACH expr IN ARRAY ARRAY['missing','m AS x,m AS x','NO BINDINGS','m AS n',
        'm ORDER BY unknown_name','1','TRUE + 1 AS x','1 AND TRUE AS x']
    LOOP
        q := 'MATCH (n) RETURN COALESCE(' ||
             repeat('NULLIF(EXISTS { MATCH (m) RETURN m },TRUE),',520) ||
             'EXISTS { MATCH (m) RETURN ' || expr || ' }) AS v';
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'accepted invalid final probe %',expr;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- These operands are well-typed. A missing outer row never
    -- reaches the child and a non-empty input reports the inner error.
    FOR expr IN VALUES ('ABS(1/0)>0'),('EXISTS { RETURN 1/0 AS v }'),
        ('EXISTS { RETURN EXISTS { RETURN 1/0 AS v } AS hit }')
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n) RETURN ' || expr || ' AS v')
            t(v boolean)),expr;
        BEGIN
            PERFORM FROM gql.request('RETURN ' || expr || ' AS v') t(v boolean);
            RAISE EXCEPTION 'missed reached child error %',expr;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
END $static_order$;

CREATE FUNCTION pg_temp.status_count() RETURNS integer
AS '$libdir/pg_gql', 'pg_gql_test_status_count' LANGUAGE C;
CREATE FUNCTION pg_temp.status_description(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_status_description' LANGUAGE C STRICT;

-- §4.9.2. Rebuild the expected digest independently with index.py.
-- This covers all standard server mappings without publishing a copy of Table 8.
DO $status_descriptions$
DECLARE
    code text;
    descriptions text := '';
    checked text[] := '{}';
BEGIN
    FOREACH code IN ARRAY ARRAY[
        '00000','00001','01004','01G03','01G11','02000','22001','22003','22004',
        '22011','22012','22018','2201E','2201F','22027','2202F','22G02','22G03',
        '22G04','22G0H','22G0M','22G0W','22G11','25G03','42000'
    ] LOOP
        -- §23.1. Every registered server code is standard and must
        -- occur exactly once in the XML-checked list. 40PGA is client-only.
        ASSERT code COLLATE "C" ~ '^[0-4A-H][0-9A-Z][0-4A-H][0-9A-Z]{2}$', code;
        ASSERT NOT code = ANY(checked), code;
        checked := array_append(checked,code);
        ASSERT pg_temp.status_description(code) IS NOT NULL, code;
        descriptions := descriptions || code || ' ' || pg_temp.status_description(code) || chr(10);
    END LOOP;
    ASSERT cardinality(checked) = pg_temp.status_count();
    ASSERT pg_temp.status_description('00000') = 'note: successful completion';
    ASSERT pg_temp.status_description('22012') = 'error: data exception - division by zero';
    ASSERT pg_temp.status_description('25G03') = 'error: invalid transaction state - read-only GQL-transaction';
    FOREACH code IN ARRAY ARRAY['22000', '23505', '42P01', '54000', 'ZZZZZ'] LOOP
        ASSERT pg_temp.status_description(code) IS NULL, code;
    END LOOP;
    ASSERT encode(sha256(convert_to(descriptions, 'UTF8')), 'hex') =
        'e474a28ebab59fe5dea4824f573f20ec9e5095acf59cb7dcc6cde7418e035ee5';
END $status_descriptions$;

-- The source budget is a request exception, not a syntax error or a
-- mapping for unrelated PostgreSQL program-limit failures.
DO $request_source_limit$
DECLARE
    source text := 'RETURN TRUE AS v';
    detail text;
    marker text;
BEGIN
    source := source || repeat(' ',2097152-octet_length(source));
    ASSERT (SELECT v FROM gql.request(source) t(v boolean));
    BEGIN
        PERFORM FROM gql.request(source || ' ') t(v boolean);
        RAISE EXCEPTION 'accepted a request over the source byte limit';
    EXCEPTION WHEN program_limit_exceeded THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, marker = PG_EXCEPTION_CONTEXT;
        -- §23.1. Class 54 is implementation-defined. 000 means no subclass.
        ASSERT SQLSTATE COLLATE "C" ~ '^[5-9I-Z][0-9A-Z]000$';
        ASSERT split_part(marker,E'\n',1)='GQL request exception '||SQLSTATE,marker;
        ASSERT SQLSTATE='54000' AND detail='Status: error: program limit exceeded',detail;
    END;
    BEGIN
        PERFORM FROM gql.request(source || ' ',ARRAY[NULL::gql.parameter]) t(v boolean);
        RAISE EXCEPTION 'accepted an oversized source with malformed parameters';
    EXCEPTION WHEN program_limit_exceeded THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLSTATE='54000' AND detail='Status: error: program limit exceeded',detail;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL,source || ' ') t(v boolean);
        RAISE EXCEPTION 'accepted a direct query over the source byte limit';
    EXCEPTION WHEN program_limit_exceeded THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, marker = PG_EXCEPTION_CONTEXT;
        ASSERT split_part(marker,E'\n',1)<>'GQL request exception '||SQLSTATE,marker;
        ASSERT SQLSTATE='54000' AND detail='',detail;
    END;
    ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean));
END $request_source_limit$;

-- §4.9.2 and §23.1. The parser charges two terms per CHAR_LENGTH
-- and one per addition. The first expression uses exactly 512 terms.
DO $request_term_limit$
DECLARE
    source text := 'RETURN '||repeat('CHAR_LENGTH(''x'')+',170)||'CHAR_LENGTH(''x'')';
    detail text;
    marker text;
    call_sql text;
BEGIN
    ASSERT (SELECT v=171 FROM gql.request(source||' AS v') t(v numeric));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source||' AS v'));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source||' AS v','minimum'));
    source := source||'+CHAR_LENGTH(''x'') AS v';
    FOREACH call_sql IN ARRAY ARRAY[
        'SELECT * FROM gql.request($1) t(v numeric)',
        'SELECT * FROM gql.query(NULL,$1) t(v numeric)',
        'SELECT * FROM gql.flag($1)',
        'SELECT * FROM gql.flag($1,''minimum'')'
    ] LOOP
        BEGIN
            EXECUTE call_sql USING source;
            RAISE EXCEPTION 'missed the scalar term limit in %',call_sql;
        EXCEPTION WHEN program_limit_exceeded THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, marker = PG_EXCEPTION_CONTEXT;
            ASSERT SQLERRM='too many GQL scalar expression terms',SQLERRM;
            IF call_sql LIKE '%gql.request(%' THEN
                ASSERT detail='Status: error: program limit exceeded',call_sql;
                ASSERT split_part(marker,E'\n',1)='GQL request exception 54000',call_sql;
            ELSE
                ASSERT detail='' AND split_part(marker,E'\n',1)<>'GQL request exception 54000',call_sql;
            END IF;
        END;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean));
END $request_term_limit$;

-- §4.9.2 D5 and §23.1 D9. The bound applies to published GQL rows.
BEGIN;
DO $request_row_limit$
DECLARE
    q text;
    detail text;
    marker text;
    hint text;
BEGIN
    PERFORM gql.request('CREATE GRAPH row_bound ANY');
    PERFORM gql.request('SESSION SET GRAPH row_bound');
    PERFORM gql.request('INSERT (:Two)-[:Arc]->(:Dest),(:Two)-[:Arc]->(:Dest)');
    FOREACH q IN ARRAY ARRAY[
        'MATCH (:Two) RETURN TRUE AS v',
        'MATCH (:Two)-[:Arc]->(:Dest) RETURN TRUE AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'row_bound')),q;
        ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(q,p_max_rows=>2) t(v boolean)),q;
        ASSERT (SELECT count(*)=1 AND bool_and(v) FROM gql.request(q||' LIMIT 1',p_max_rows=>1) t(v boolean)),q;
        ASSERT (SELECT count(*)=1 AND bool_and(v) FROM gql.request(
            replace(q,'RETURN TRUE','RETURN DISTINCT TRUE'),p_max_rows=>1) t(v boolean)),q;
        BEGIN
            PERFORM v FROM gql.request(q,p_max_rows=>1) t(v boolean) LIMIT 1;
            RAISE EXCEPTION 'outer SQL limit masked the request limit in %',q;
        EXCEPTION WHEN program_limit_exceeded THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, marker = PG_EXCEPTION_CONTEXT,
                hint = PG_EXCEPTION_HINT;
            ASSERT SQLSTATE='54000' AND SQLERRM='GQL query exceeded max_rows (1)',q;
            ASSERT split_part(marker,E'\n',1)='GQL request exception '||SQLSTATE,q;
            ASSERT detail='Status: error: program limit exceeded',q;
            ASSERT hint='Narrow the MATCH/WHERE clauses or explicitly raise the row bound.',q;
        END;
    END LOOP;
    BEGIN
        PERFORM v FROM gql.request(q,p_max_rows=>0) t(v boolean);
        RAISE EXCEPTION 'accepted invalid SQL bound';
    EXCEPTION WHEN invalid_parameter_value THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, marker = PG_EXCEPTION_CONTEXT;
        ASSERT detail='' AND split_part(marker,E'\n',1)<>'GQL request exception '||SQLSTATE;
    END;
    FOREACH q IN ARRAY ARRAY[
        'SELECT * FROM gql.query(''row_bound'',$1,p_max_rows=>1) t(v gql.graphid)',
        'SELECT * FROM gql.query_typed(''row_bound'',$1,ARRAY[]::gql.parameter[],p_max_rows=>1) t(v gql.graphid)'
    ] LOOP
        BEGIN
            EXECUTE q USING 'MATCH (n:Two) RETURN GRAPH_ID(n) AS v'::text;
            RAISE EXCEPTION 'missed the SQL row bound in %',q;
        EXCEPTION WHEN program_limit_exceeded THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, marker = PG_EXCEPTION_CONTEXT;
            ASSERT SQLERRM='GQL query exceeded max_rows (1)',q;
            ASSERT detail='' AND split_part(marker,E'\n',1)<>'GQL request exception '||SQLSTATE,q;
        END;
    END LOOP;
END $request_row_limit$;
ROLLBACK;

-- §4.7.3 step 4. Language errors use one status even when the SQL
-- entry points historically distinguish several parser conditions.
DO $invalid_programs$
DECLARE
    q text;
    detail text;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN TABLE { RETURN 1 AS x, 2 AS x } AS v',
        'RETURN 1 IS TYPED LIST<unknown_type> AS v',
        'RETURN CAST(1 AS unknown_type) AS v',
        'LET x TYPED unknown_type = 1 RETURN x AS v',
        'MATCH (a)-[e]->{2,1}(b) RETURN a AS v',
        'MATCH ((x)-[e]->(y)){0} RETURN x AS v',
        'INSERT (:N&N)',
        'SESSION SET TABLE $bad_table = TABLE { RETURN 1 AS a, 2 AS a }',
        'CREATE GRAPH bad_source { NODE TYPE N LABEL N {p INT, p INT} }',
        'CREATE GRAPH bad_source { NODE TYPE N LABEL N, NODE TYPE N LABEL M }',
        'CREATE GRAPH bad_source LIKE missing_source',
        'CREATE GRAPH TYPE bad_source LIKE missing_source',
        'CREATE GRAPH bad_source LIKE pg_catalog',
        'CREATE GRAPH IF NOT EXISTS minimum LIKE missing_source',
        'CREATE GRAPH new_source ANY DROP GRAPH new_source CREATE GRAPH bad_source LIKE new_source'
    ] LOOP
        BEGIN
            IF q ~ '^(SESSION|CREATE)' THEN
                PERFORM gql.request(q);
            ELSE
                PERFORM FROM gql.request(q) AS t(v jsonb);
            END IF;
            RAISE EXCEPTION 'accepted invalid program %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: ' || pg_temp.status_description('42000'), q;
        END;
        ASSERT to_regnamespace('bad_source') IS NULL AND to_regnamespace('new_source') IS NULL;
        ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean));
    END LOOP;
    PERFORM gql.request('CREATE GRAPH new_source { NODE TYPE N LABEL N }
                         CREATE GRAPH good_copy LIKE new_source');
    ASSERT to_regnamespace('good_copy') IS NOT NULL;
    PERFORM gql.request('DROP GRAPH good_copy DROP GRAPH new_source');
    BEGIN
        PERFORM FROM gql.query('minimum','MATCH (a)-[e]->{2,1}(b) RETURN GRAPH_ID(a)') AS t(v gql.graphid);
        RAISE EXCEPTION 'reversed path bounds accepted by direct SQL';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH bad_source LIKE missing_source');
        RAISE EXCEPTION 'unknown LIKE graph accepted by direct SQL';
    EXCEPTION WHEN SQLSTATE '3F000' THEN NULL;
    END;
END $invalid_programs$;

BEGIN READ ONLY;
DO $readonly_source$
DECLARE
    detail text;
BEGIN
    BEGIN
        PERFORM gql.request('CREATE GRAPH bad_source LIKE missing_source');
        RAISE EXCEPTION 'missing graph not detected during annotation';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: ' || pg_temp.status_description('42000');
    END;
    BEGIN
        PERFORM gql.request('CREATE GRAPH bad_source LIKE minimum');
        RAISE EXCEPTION 'accepted graph creation while read only';
    EXCEPTION WHEN SQLSTATE '25G03' THEN NULL;
    END;
END $readonly_source$;
ROLLBACK;

BEGIN;
CREATE ROLE source_reader;
GRANT USAGE ON SCHEMA gql TO source_reader;
SELECT format('GRANT CREATE ON DATABASE %I TO source_reader', current_database()) \gexec
SET LOCAL ROLE source_reader;
DO $source_privileges$
DECLARE
    detail text;
    hint text;
    stmt text;
BEGIN
    FOR stmt IN VALUES ('CREATE GRAPH bad_copy LIKE minimum'),
                       ('CREATE GRAPH TYPE bad_copy_type LIKE minimum')
    LOOP
        BEGIN
            PERFORM gql.request(stmt);
            RAISE EXCEPTION 'read inaccessible source in %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, hint = PG_EXCEPTION_HINT;
            ASSERT SQLERRM = 'permission denied to read a GQL graph', stmt;
            ASSERT detail = 'Status: error: syntax error or access rule violation', stmt;
            ASSERT hint LIKE 'USAGE privilege is required on schema %', stmt;
        END;
    END LOOP;
END $source_privileges$;
ROLLBACK;

-- §§4.6.4 and 4.7.3. An exception block is a host subtransaction.
-- Recover twice, including rethrow from an inner handler. The original
-- graph and the outer transaction survive, but neither inner graph does.
BEGIN;
DO $host_recovery$
DECLARE
    original oid := 'minimum._graph'::regclass;
    detail text;
    outer_xid xid8;
    item record;
BEGIN
    PERFORM gql.request('CREATE GRAPH outer_saved ANY');
    outer_xid := pg_current_xact_id();
    BEGIN
        PERFORM gql.request('CREATE GRAPH middle_lost ANY');
        BEGIN
            PERFORM gql.request('CREATE OR REPLACE GRAPH minimum ANY CREATE GRAPH inner_lost ANY');
            ASSERT 'minimum._graph'::regclass::oid <> original;
            PERFORM FROM gql.request('RETURN 1/0 AS v') AS t(v numeric);
            RAISE EXCEPTION 'zero divisor accepted';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: ' || pg_temp.status_description('22012'),detail;
            ASSERT 'minimum._graph'::regclass::oid = original;
            ASSERT to_regnamespace('inner_lost') IS NULL AND to_regnamespace('middle_lost') IS NOT NULL;
            ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean));
            RAISE;
        END;
    EXCEPTION WHEN division_by_zero THEN
        ASSERT to_regnamespace('middle_lost') IS NULL AND to_regnamespace('outer_saved') IS NOT NULL;
        ASSERT pg_current_xact_id() = outer_xid;
    END;
    -- Validation, narrow bounded casts, arithmetic and substring errors
    -- must all return the status and its matching description.
    FOR item IN SELECT * FROM (VALUES
        ('RETURN CAST(TRUE AS STRING(2)) AS v','text','22001'),
        ('RETURN CAST(FALSE AS VARCHAR(1)) AS v','text','22001'),
        ('RETURN CAST(256 AS UINT8) AS v','int','22003'),
        ('RETURN CAST(-129 AS INT8) AS v','int','22003'),
        ('RETURN CAST(100 AS DECIMAL(3,1)) AS v','numeric','22003'),
        ('RETURN 1e308 * 2 AS v','float8','22003'),
        ('RETURN 1e-300 / 1e300 AS v','float8','22003'),
        ('RETURN SUM(1/0) AS v','numeric','22012'),
        ('RETURN RIGHT(''abc'',-1) AS v','text','22011'),
        ('RETURN LEFT(''abc'',-1) AS v','text','22011'),
        ('RETURN CASE WHEN TRUE THEN 1 ELSE $absent END AS v','numeric','42000')
    ) AS failures(source,carrier,state)
    LOOP
        BEGIN
            PERFORM gql.request('CREATE GRAPH inner_lost ANY');
            EXECUTE format('SELECT v FROM gql.request($1) AS t(v %s)',item.carrier) USING item.source;
            RAISE EXCEPTION 'accepted %',item.source;
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = item.state AND detail = 'Status: ' || pg_temp.status_description(item.state),
                item.source || ' -> ' || SQLSTATE || ' ' || SQLERRM || ' ' || detail;
        END;
        ASSERT to_regnamespace('inner_lost') IS NULL AND pg_current_xact_id() = outer_xid;
        ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean));
    END LOOP;
    PERFORM gql.request('DROP GRAPH outer_saved');
END $host_recovery$;
ROLLBACK;

DO $shift_sign$
DECLARE
    item record;
    bad text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('Z','+00:00'), ('+00','+00:00'), ('+0000','+00:00'), ('+00:00','+00:00'),
        ('-00:01','-00:01'), ('-0030','-00:30'), ('-01','-01:00'), ('+1359','+13:59'),
        ('+14:00','+14:00'), ('-14','-14:00')
    ) AS shifts(src,expected)
    LOOP
        PERFORM gql.request(format('SESSION SET TIME ZONE %L',item.src));
        ASSERT gql.session_time_zone_displacement() = item.expected, item.src;
    END LOOP;
    FOREACH bad IN ARRAY ARRAY['-00', '-0000', '-00:00', '-14:01', '+1460',
                               '+15', '-12:60', '+0X', '+0:0', '+000:', '-00:0x', '+00:00 ']
    LOOP
        BEGIN
            PERFORM gql.request(format('SESSION SET TIME ZONE %L',bad));
            RAISE EXCEPTION 'accepted invalid offset %',bad;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: ' || pg_temp.status_description(SQLSTATE), bad;
        END;
        ASSERT gql.session_time_zone_displacement() = '-14:00';
    END LOOP;
    PERFORM gql.request('SESSION RESET TIME ZONE');
    ASSERT gql.session_time_zone_displacement() = '+00:00';
END $shift_sign$;

-- §20.8 GR4 q and §23.1. An explicit conversion must not change
-- the input domain of a predicate or of a store assignment.
BEGIN;
DO $cast_diagnostics$
DECLARE
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH cast_checks ANY');
    PERFORM gql.request('SESSION SET GRAPH cast_checks');
    PERFORM gql.request($q$INSERT (:N {s:' True ',f:'FaLse',b:TRUE,u:'UNKNOWN',bad:'t'})$q$);
    ASSERT (SELECT a AND NOT b AND c IS NULL AND d='TRUE' AND e='FALSE'
            FROM gql.request($q$MATCH (n:N) RETURN CAST(n.s AS BOOLEAN) AS a,
                CAST(n.f AS BOOLEAN) AS b, CAST(n.u AS BOOLEAN) AS c,
                CAST(n.b AS STRING) AS d, CAST(FALSE AS STRING) AS e$q$)
            AS t(a bool,b bool,c bool,d text,e text));
    ASSERT (SELECT v FROM gql.request($q$MATCH (n:N) WHERE CAST(n.s AS BOOLEAN)
        LET x TYPED BOOLEAN = n.b RETURN x AS y NEXT RETURN
        CAST(y AS STRING)='TRUE' AND EXISTS {MATCH (m:N) WHERE CAST(m.s AS BOOLEAN)} AS v$q$)
        AS t(v bool));
    ASSERT (SELECT v FROM gql.request($q$RETURN CASE WHEN FALSE THEN CAST('bad' AS BOOLEAN)
        ELSE CAST('tRuE' AS BOOLEAN) END AS v$q$) AS t(v bool));
    FOREACH q IN ARRAY ARRAY[
        'RETURN CAST(''yes'' AS BOOLEAN) AS v',
        'RETURN CAST(''1'' AS BOOLEAN) AS v',
        'RETURN CAST(''TRUE!'' AS BOOLEAN) AS v',
        'MATCH (n:N) WHERE CAST(n.bad AS BOOLEAN) RETURN TRUE AS v',
        'MATCH (n:N) LET x TYPED STRING = n.bad RETURN x AS y NEXT RETURN CAST(y AS BOOLEAN) AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v bool);
            RAISE EXCEPTION 'accepted %',q;
        EXCEPTION WHEN SQLSTATE '22018' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: ' || pg_temp.status_description(SQLSTATE), q;
        END;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:N) RETURN n.s AND TRUE AS v',
        'MATCH (n:N) LET x TYPED BOOLEAN = n.s RETURN x IS TRUE AS v',
        'MATCH (n:N) RETURN n.s=n.b AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v bool);
            RAISE EXCEPTION 'accepted %',q;
        EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = CASE WHEN q LIKE '%n.s=n.b%' THEN '22G04' ELSE '22G03' END
                AND detail = 'Status: ' || pg_temp.status_description(SQLSTATE), q;
        END;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH minimum');
END $cast_diagnostics$;
ROLLBACK;

DO $values$
DECLARE
    keys text[] := ARRAY['s','b','i','f','d','wide','nothing_here'];
    frames gql.property_scalar[] := ARRAY[
        gql.pack_property_scalar(decode('65cc8100e69db1','hex')), gql.pack_property_scalar(true),
        gql.pack_property_scalar('-2147483648'::integer), gql.pack_property_scalar('-0'::float8),
        gql.pack_property_scalar(9007199254740993.1250::numeric),
        gql.pack_property_scalar('9223372036854775807'::bigint), NULL];
    props gql.property_map := gql.pack_property_map(keys, frames);
    a gql.graphid;
    b gql.graphid;
    e gql.graphid;
    stmt text;
    hit boolean;
    item record;
    pos integer;
    detail text;
BEGIN
    INSERT INTO minimum._ids(kind) VALUES ('n') RETURNING id INTO a;
    INSERT INTO minimum.nodes(id, labels, properties) VALUES (a, ARRAY['L','M'], props);
    INSERT INTO minimum._ids(kind) VALUES ('n') RETURNING id INTO b;
    INSERT INTO minimum.nodes(id, labels) VALUES (b, ARRAY['M']);
    INSERT INTO minimum._ids(kind) VALUES ('e') RETURNING id INTO e;
    INSERT INTO minimum.edges(id, source, target, label, properties) VALUES (e, a, b, 'E', props);
    INSERT INTO minimum._ids(kind) VALUES ('e') RETURNING id INTO e;
    INSERT INTO minimum.edges(id, source, target, label, directed) VALUES (e, a, b, 'U', false);

    -- §24.2(3). Compare frames, since SQL equality collapses signed zeros
    -- and numerically equal values of different GQL types.
    FOR pos IN 1..cardinality(keys) LOOP
        stmt := format('MATCH (x:L)-[y:E]->() RETURN x.%1$s AS nx, y.%1$s AS ey', keys[pos]);
        ASSERT pg_temp.check_heading_flags(stmt, ARRAY[1]), stmt;
        SELECT * INTO STRICT item FROM gql.request(stmt) AS t(nx gql.property_scalar, ey gql.property_scalar);
        ASSERT gql.property_scalar_send(item.nx) IS NOT DISTINCT FROM gql.property_scalar_send(frames[pos])
           AND gql.property_scalar_send(item.ey) IS NOT DISTINCT FROM gql.property_scalar_send(frames[pos]), stmt;
    END LOOP;
    -- §18.9 spelling witnesses only. Explicit CAST itself is optional (GA05).
    SELECT * INTO STRICT item FROM gql.request($q$
        RETURN CAST(1 AS SIGNED INTEGER) AS i, CAST(1 AS INTEGER) AS j, CAST(1 AS INT) AS k,
            CAST('文' AS STRING) AS s, CAST('文' AS VARCHAR) AS t, CAST(TRUE AS BOOLEAN) AS b,
            CAST(TRUE AS BOOL) AS c, CAST(1 AS FLOAT) AS f
    $q$) AS t(i integer, j integer, k integer, s text, t text, b boolean, c boolean, f float8);
    ASSERT item.i = 1 AND item.j = 1 AND item.k = 1 AND item.s = '文' AND item.t = '文'
       AND item.b AND item.c AND item.f = 1;

    -- §21.1/§21.3. Non-reserved words and spellings also used by extensions
    -- remain valid binding names. Exercise declaration, correlation and ORDER BY.
    FOREACH stmt IN ARRAY ARRAY[
        'GRAPH','TABLE','Graph','table','NaN','nan','NAN','東京','binding','bindings','property',
        'node','vertex','edge','edges','relationship','relationships','element','ELEMENTS',
        'source','destination','directed','undirected','connecting','label','labels','labeled',
        'acyclic','simple','walk','trail','shortest','groups','keep','different','repeatable',
        'nfc','nfd','nfkc','nfkd','normalized','first','last','no','only','ordinality','read',
        'write','transaction','temp','to','without','zone'
    ] LOOP
        FOR item IN SELECT format(template, stmt) AS q FROM (VALUES
            ('MATCH (%1$s:L) RETURN %1$s IS NOT NULL AS ok'),
            ('MATCH (%1$s:L) ORDER BY %1$s RETURN %1$s.b IS TRUE AS ok'),
            ('MATCH (%1$s:L) RETURN CASE %1$s WHEN %1$s THEN TRUE ELSE FALSE END AS ok'),
            ('MATCH (%1$s:L) RETURN COALESCE(%1$s,NULL) = %1$s AS ok'),
            ('MATCH (%1$s:L WHERE %1$s.b) RETURN EXISTS { (q) WHERE q = %1$s } AS ok'),
            ('MATCH ()-[%1$s:E]->() RETURN %1$s IS NOT NULL AS ok'),
            ('MATCH (x:L) RETURN x.b IS TRUE AS %1$s ORDER BY %1$s DESC'),
            ('MATCH (%1$s:L) RETURN %1$s IS NOT NULL AS %1$s ORDER BY %1$s'),
            ('MATCH (%1$s:L) RETURN EXISTS { (q) WHERE q=%1$s } AS %1$s ORDER BY %1$s DESC'),
            ('MATCH (%1$s:L) RETURN EXISTS { MATCH (q) RETURN %1$s IS NOT NULL AS v } AS ok'),
            ('MATCH (%1$s:L) RETURN %1$s = %1$s AS ok'),
            ('MATCH (%1$s:L) RETURN MAX(%1$s) = %1$s AS ok'),
            ('MATCH (%1$s:L) RETURN %1$s.i = -2147483648 AS ok'),
            ('MATCH (%1$s:L) WHERE %1$s.b RETURN TRUE AS ok'),
            ('MATCH (%1$s:L) RETURN %1$s.b IS TRUE AS ok'),
            ('MATCH (p:L) RETURN EXISTS { (%1$s) WHERE p=%1$s } AS ok'),
            ('MATCH (p:L) RETURN EXISTS { (%1$s WHERE %1$s.b) } AS ok')
        ) AS examples(template) LOOP
            ASSERT pg_temp.check_heading_flags(item.q,CASE WHEN item.q LIKE '%EXISTS { MATCH (q)%'
                THEN ARRAY[1,strpos(item.q,'MATCH (q)')] ELSE ARRAY[1] END),item.q;
            SELECT v INTO STRICT hit FROM gql.request(item.q) AS t(v boolean);
            ASSERT hit, item.q;
        END LOOP;
    END LOOP;
    ASSERT (SELECT z = 'NaN'::float8 FROM gql.request('MATCH (nan:L) RETURN NAN AS z') AS t(z float8));
    ASSERT (SELECT count(*) = 2 FROM gql.request('MATCH (graph)-[table:U]-(x) RETURN graph')
            AS t(g gql.typed_node_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH ()-[e:U]->() RETURN e') AS t(e gql.typed_edge_value));

    -- §16.3 CR 1. NO, BINDINGS and TEMP are identifiers when used alone.
    FOR stmt IN VALUES
        ('MATCH (NO:L) YIELD NO RETURN NO.b IS TRUE AS ok'),
        ('MATCH (no:L)-[bindings:E]->(TEMP) YIELD no, bindings, TEMP RETURN no.b AND bindings.b AND TEMP IS NOT NULL AS ok'),
        ('MATCH (bindings:L) YIELD bindings RETURN bindings.b IS TRUE AS ok'),
        ('MATCH (TEMP:L) YIELD TEMP RETURN TEMP.b IS TRUE AS ok')
    LOOP
        ASSERT (SELECT count(*) = 1 FROM gql.flag(stmt) WHERE feature_id = 'GQ19'), stmt;
        SELECT v INTO STRICT hit FROM gql.request(stmt) AS t(v boolean);
        ASSERT hit, stmt;
    END LOOP;

    -- Static flagging must also reject specification-only syntax.
    FOREACH stmt IN ARRAY ARRAY[
        'RETURN NO BINDINGS',
        'MATCH (p) YIELD NO BINDINGS RETURN TRUE AS v',
        'MATCH (TEMP p) RETURN TRUE AS v',
        'RETURN 1 IS TYPED GROUP LIST<INT> AS v',
        'RETURN 1 IS TYPED ANY<INT> AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.flag(stmt);
            RAISE EXCEPTION 'flagger accepted %', stmt;
        EXCEPTION WHEN syntax_error OR SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;

    -- §18.9 CR 1 and 51 also apply within procedure and session declarations.
    -- A valid but unsupported session initializer must still report 0A000.
    FOR stmt IN VALUES
        ('SESSION SET TABLE $t TABLE { k ANY<INT> } = $other'),
        ('SESSION SET VALUE $v GROUP ARRAY = 1'),
        ('SESSION SET GRAPH $g GRAPH { (:T { a GROUP ARRAY }) } = minimum'),
        ('SESSION SET TABLE $t TYPED TABLE { k ANY<INT> } = $other'),
        ('SESSION SET TABLE $t :: TABLE { k GROUP LIST<INT> } = $other'),
        ('SESSION SET TABLE $t :: ANY BINDING TABLE { k LIST<ANY<INT>> } = $other'),
        ('SESSION SET VALUE $v TYPED ANY<INT> = 1'),
        ('SESSION SET VALUE $v :: INT GROUP ARRAY = 1'),
        ('SESSION SET GRAPH $g TYPED GRAPH { (:T { a ANY<INT> }) } = minimum'),
        ('{ TABLE t :: TABLE { k GROUP LIST<INT> } = $other RETURN TRUE AS ok }'),
        ('{ TABLE t :: TABLE { k RECORD { a :: ANY<INT> } } = $other RETURN TRUE AS ok }'),
        ('{ VALUE v TYPED ANY<INT> = 1 RETURN TRUE AS ok }'),
        ('{ GRAPH g TYPED GRAPH { (:T { a GROUP ARRAY }) } = minimum RETURN TRUE AS ok }')
    LOOP
        BEGIN
            PERFORM FROM gql.flag(stmt);
            RAISE EXCEPTION 'flagger accepted a prohibited annotation in %', stmt;
        EXCEPTION WHEN syntax_error OR SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            IF starts_with(stmt, 'SESSION') THEN
                PERFORM gql.request(stmt);
            ELSE
                PERFORM FROM gql.request(stmt) AS q(ok boolean);
            END IF;
            RAISE EXCEPTION 'request accepted a prohibited annotation in %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', stmt;
        END;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('SESSION SET TABLE $t TABLE { k ANY<INT | STRING> } = $other', 'GV67'),
        ('SESSION SET VALUE $v ANY<INT | STRING> = 1', 'GV67'),
        ('SESSION SET GRAPH $g ANY PROPERTY GRAPH = minimum', 'GV60'),
        ('SESSION SET TABLE $t :: ANY TABLE { k INT } = $other', 'GV61'),
        ('SESSION SET TABLE $t :: BINDING TABLE { k :: ANY VALUE<INT | STRING> } = $other', 'GV67'),
        ('SESSION SET VALUE $v TYPED ANY<INT | STRING> = 1', 'GV67'),
        ('SESSION SET GRAPH $g TYPED ANY PROPERTY GRAPH = minimum', 'GV60')
    ) AS annotations(q, feature) LOOP
        ASSERT EXISTS (SELECT FROM gql.flag(item.q) WHERE feature_id = item.feature), item.q;
        BEGIN
            PERFORM gql.request(item.q);
            RAISE EXCEPTION 'unexpected execution of %', item.q;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    FOR stmt IN VALUES
        ('{ VALUE v ANY<INT | STRING> = 1 RETURN v = 1 AS ok }'),
        ('{ TABLE t TABLE { k ANY<INT | STRING> } = TABLE { RETURN 1 AS k } RETURN TRUE AS ok }'),
        ('{ VALUE v TYPED ANY<INT | STRING> = 1 RETURN v = 1 AS ok }'),
        ('{ VALUE v :: ANY VALUE<INT | INT> = 1 RETURN v = 1 AS ok }'),
        ('{ TABLE t :: TABLE { k ANY<INT | STRING> } = TABLE { RETURN 1 AS k } RETURN TRUE AS ok }')
    LOOP
        ASSERT EXISTS (SELECT FROM gql.flag(stmt) WHERE feature_id = 'GV67'), stmt;
        ASSERT (SELECT ok FROM gql.request(stmt) AS q(ok boolean)), stmt;
    END LOOP;

    stmt := '{ GRAPH g ANY PROPERTY GRAPH = minimum RETURN TRUE AS ok }';
    ASSERT EXISTS (SELECT FROM gql.flag(stmt) WHERE feature_id = 'GV60'), stmt;
    ASSERT (SELECT ok FROM gql.request(stmt) AS q(ok boolean)), stmt;

    -- §21.3 SR 1–6, 14–21, 24–25. Escapes contribute their decoded
    -- length. Ordinary identifiers preserve case, even across delimiters.
    FOR stmt IN VALUES
        ('mAtCh (a:L)-[e:E]->(A) rEtUrN `a` <> A AND e.b IS TRUE AS ok'),
        ('MATCH (`a`:L) RETURN a.b IS TRUE AS ok'),
        ('MATCH (`a b`:L) RETURN `a\u0020b`.b IS TRUE AS ok'),
        ('MATCH (`\uE000`:L) RETURN `' || chr(57344) || '`.b IS TRUE AS ok'),
        ('MATCH (' || repeat('東',127) || ':L) RETURN `' || repeat('\u6771',127) || '`.b IS TRUE AS ok'),
        ('RETURN' || chr(133) || 'TRUE' || chr(8232) || 'AS' || chr(12288) || 'ok'),
        ('RETURN/* gap */TRUE/* gap */AS/* gap */ok')
    LOOP
        SELECT v INTO STRICT hit FROM gql.request(stmt) AS t(v boolean);
        ASSERT hit, stmt;
    END LOOP;

    -- §21.2 SR 54–57, §21.3 SR 13–16. Each byte literal part must
    -- contain complete octets, including after comment replacement.
    FOR stmt IN VALUES
        ($q$RETURN x'4 1 4 2' AS v$q$),
        ($q$RETURN X'41'
            '42' AS v$q$),
        ($q$RETURN X'4 1'/* line
            break */'4 2' AS v$q$),
        (E'RETURN X''41''// line\r\n''42'' AS v'),
        (E'RETURN X''''\n''4142''\n'''' AS v')
    LOOP
        ASSERT (SELECT count(*) = 1 AND min(character_position) = 8
                FROM gql.flag(stmt) WHERE feature_id = 'GV35'), stmt;
        ASSERT (SELECT v = decode('4142','hex') FROM gql.request(stmt) AS t(v bytea)), stmt;
    END LOOP;

    -- §§14,16,19–22. Explicit and absent null properties, optional matches,
    -- three-valued logic, Unicode, numeric combination, unit set functions.
    FOR stmt IN VALUES
        ('MATCH (p IS L & (M|!M)) RETURN p.nothing_here IS NULL AND p.absent IS NULL AS ok'),
        ('MATCH (p:L) OPTIONAL MATCH (p)-[q:Missing]->(r) RETURN q IS NULL AND r IS NULL AND p.b AS ok'),
        ('MATCH (p:L) MATCH (p)-[e:E]->(q) RETURN EXISTS {(p)-[e]-(q)} AND p <> q AS ok'),
        ('MATCH (p:L) RETURN NOT p.s IS NORMALIZED AND NORMALIZE(p.s) IS NFC NORMALIZED AS ok'),
        ($q$MATCH (p:L) RETURN CHAR_LENGTH(p.s) = 4 AND RIGHT(p.s,2) = '\u0000東'
              AND LEFT(NORMALIZE(p.s),1) = 'é' AND p.s <> NORMALIZE(p.s) AS ok$q$),
        ('MATCH (p:L) RETURN p.d > 9007199254740992e0 AND p.wide < 9223372036854775808 AS ok'),
        ('MATCH (p:L) RETURN +p.i = -2147483648 AND p.f = 0 AND p.b IS NOT UNKNOWN AS ok'),
        ('MATCH (p:L) RETURN MIN(p).b AND MAX(p) = p AND COUNT(p.i) = 1 AS ok'),
        ('RETURN CASE WHEN UNKNOWN THEN FALSE ELSE (TRUE AND UNKNOWN) IS UNKNOWN END AS ok'),
        ('RETURN COALESCE(NULL,1,2e0) = 1 AND NULLIF(1,1) IS NULL AS ok'),
        ('RETURN SUM(3) = 3 AND AVG(2e0) = 2 AND COUNT(*) = 1 AS ok'),
        ('RETURN LOWER(TRIM('' XYZ '')) = ''xyz'' AND UPPER(''ß'') = ''SS'' AS ok'),
        ('RETURN 1_0 + 2 * 3 = 16 AND 2e0 / 4 = 5e-1 AS ok'),
        ('{ RETURN DISTINCT TRUE AS ok ORDER BY ok }')
    LOOP
        ASSERT pg_temp.check_heading_flags(stmt,CASE
            WHEN stmt LIKE 'MATCH (p:L) MATCH %' THEN ARRAY[1,strpos(stmt,'MATCH (p)-')]
            WHEN stmt LIKE 'MATCH %' AND stmt NOT LIKE '%OPTIONAL MATCH%' THEN ARRAY[1]
            ELSE ARRAY[]::integer[] END),stmt;
        SELECT v INTO STRICT hit FROM gql.request(stmt) AS t(v boolean);
        ASSERT hit, stmt;
    END LOOP;
    ASSERT (SELECT array_agg(v) = ARRAY[false,true] FROM gql.request(
        'MATCH (p) RETURN DISTINCT p.b IS TRUE AS v ORDER BY v ASCENDING') AS t(v boolean));
    ASSERT (SELECT ok FROM gql.request($q$RETURN $東京 = 7 AND $"two words" = 1e0 AS ok$q$,
        ARRAY[ROW('東京', gql.pack_property_scalar(7))::gql.parameter,
              ROW('two words', gql.pack_property_scalar(1::float8))::gql.parameter]) AS t(ok boolean));

    -- §§4.7, 22.1, 23.1. Validation of unreachable code precedes evaluation.
    FOR item IN SELECT * FROM (VALUES
        ('MATCH (p:L) RETURN p.b + 1 AS v','22G03'),
        ('MATCH (p:L) RETURN UPPER(p.i) AS v','22G03'),
        ('RETURN TRIM(BOTH ''ab'' FROM ''abba'') IS NULL AS v','22027'),
        ('RETURN 1 / 0 AS v','22012'),
        ('MATCH (p:L) RETURN -p.i AS v','22003'),
        ('MATCH (p:L) RETURN p.b = p.s AS v','22G04'),
        ('MATCH (p:L) RETURN LEFT(p.s,-1) AS v','22011'),
        ('RETURN CASE WHEN TRUE THEN TRUE ELSE $missing END AS v','42000'),
        ('MATCH (p:Missing) RETURN unknown_name AS v','42000'),
        ('MATCH (type) RETURN type','42000'),
        -- §14.11, §16.3, §16.7 CR 1 and §18.9 CR 1, 51. These
        -- prohibitions apply even with optional features enabled.
        ('MATCH (NO) RETURN NO BINDINGS','42000'),
        ('MATCH (p) YIELD NO BINDINGS RETURN TRUE AS v','42000'),
        ('MATCH (NO) YIELD NO BINDINGS RETURN TRUE AS v','42000'),
        ('MATCH (p) WHERE EXISTS { MATCH (q) YIELD NO BINDINGS RETURN TRUE AS v } RETURN TRUE AS v','42000'),
        ('MATCH (a)-[TEMP b]->(d) RETURN TRUE AS v','42000'),
        ('RETURN 1 IS TYPED GROUP LIST<INT> AS v','42000'),
        ('RETURN 1 IS TYPED GROUP ARRAY AS v','42000'),
        ('RETURN 1 IS TYPED INT GROUP LIST AS v','42000'),
        ('RETURN 1 IS TYPED LIST<ANY<INT>> AS v','42000'),
        ('RETURN 1 IS TYPED ANY VALUE<INT> AS v','42000'),
        -- §21.3 SR 3–5, 11, 14, 17–18 and CR 1; §21.2 SR 54–57.
        ('MATCH (``:L) RETURN TRUE AS v','42000'),
        ('MATCH (`\u0000`:L) RETURN TRUE AS v','42000'),
        ('MATCH (`\u00A0`:L) RETURN TRUE AS v','42000'),
        ('MATCH (`\u200D`:L) RETURN TRUE AS v','42000'),
        ('MATCH (`\u2028`:L) RETURN TRUE AS v','42000'),
        ('MATCH (`\u2029`:L) RETURN TRUE AS v','42000'),
        ('MATCH (`' || repeat('\u6771',128) || '`:L) RETURN TRUE AS v','42000'),
        ('MATCH (' || repeat('東',128) || ':L) RETURN TRUE AS v','42000'),
        ('MATCH (ſelect:L) RETURN TRUE AS v','42000'),
        ('MATCH (`\u0378`:L) RETURN TRUE AS v','42000'),
        ('RETURN /*' || chr(8238) || '*/TRUE AS v','42000'),
        ('RETURN TRUE AS v //' || chr(8294),'42000'),
        ('RETURN 1AS v','42000'),
        ('RETURN X''41''AS v','42000'),
        ('RETURN X''41'' ''42'' AS v','42000'),
        ('RETURN X''41''/* gap */''42'' AS v','42000'),
        (E'RETURN X''4''\n''142'' AS v','42000'),
        (E'RETURN X''41\n42'' AS v','42000'),
        ('MATCH (TEMP p) RETURN p IS NOT NULL AS ok','42000'),
        ('RETURN NO BINDINGS','42000'),
        ('RETURN *','42000'),
        ('RETURN 1 AS x, 2 AS x','42000'),
        ('RETURN 1','42000')
    ) AS failures(q, state) LOOP
        BEGIN
            IF item.state = '22012' THEN
                PERFORM FROM gql.request(item.q) AS t(v numeric);
            ELSIF item.state IN ('22003','22011','22G03') THEN
                PERFORM FROM gql.request(item.q) AS t(v gql.property_scalar);
            ELSE
                PERFORM FROM gql.request(item.q) AS t(v boolean);
            END IF;
            RAISE EXCEPTION 'accepted %', item.q;
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = item.state AND detail = 'Status: ' || pg_temp.status_description(item.state),
                item.q || ' -> ' || SQLSTATE || ' ' || SQLERRM || ' ' || detail;
        END;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request('MATCH (p:L) RETURN p.b AND $p = 7 AS ok',
            ARRAY[ROW('p', gql.pack_property_scalar(7))::gql.parameter]) AS t(ok boolean));
END $values$;

-- §§5.3.2.6 D1–D2 and 20.24 SR 3. Preserve the written TRIM syntax
-- for feature detection while applying the same defaults to graph values.
BEGIN;
DO $trim_defaults_fixed$
DECLARE
    item record;
    q text;
    observed text[];
BEGIN
    PERFORM gql.request('INSERT (:TrimDefaults181 {kind:''both'',s:'' fox ''}),
        (:TrimDefaults181 {kind:''left'',s:'' fox''}),(:TrimDefaults181 {kind:''right'',s:''fox ''}),
        (:TrimDefaults181 {kind:''other'',s:'' fox# ''})');
    PERFORM gql.request('INSERT (:TrimDefaults181 {kind:''missing''}),
        (:TrimCharacter181 {s:'' fox '',c:''ab''})');

    FOR item IN VALUES
        ('n.s',ARRAY[]::text[],ARRAY['both','left','right']),
        ('BOTH FROM n.s',ARRAY['GF06'],ARRAY['both','left','right']),
        (''' '' FROM n.s',ARRAY['GF06'],ARRAY['both','left','right']),
        ('BOTH '' '' FROM n.s',ARRAY['GF06'],ARRAY['both','left','right']),
        ('LEADING FROM n.s',ARRAY['GF06'],ARRAY['left']),
        ('TRAILING FROM n.s',ARRAY['GF06'],ARRAY['right'])
    LOOP
        q := format('MATCH (n:TrimDefaults181) WHERE TRIM(%s) = ''fox'' RETURN n.kind AS kind',
                    item.column1);
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,CASE WHEN cardinality(item.column2)=0 THEN '[]'::jsonb
                ELSE jsonb_build_array(jsonb_build_array('GF06',strpos(q,'TRIM')+
                    CASE WHEN item.column1 ~ '^(BOTH|LEADING|TRAILING)' THEN 5 ELSE 0 END)) END),q;
        SELECT array_agg(name ORDER BY name) INTO observed
        FROM (SELECT convert_from((gql.unpack_property_scalar(kind)).utf8,'UTF8') AS name
              FROM gql.request(q) t(kind gql.property_scalar)) AS names;
        ASSERT observed IS NOT DISTINCT FROM item.column3,q;
    END LOOP;

    q := 'MATCH (n:TrimDefaults181) WHERE n.kind = ''missing'' RETURN (TRIM(n.s)) IS NULL AS ok';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT ARRAY(SELECT ok FROM gql.request(q) t(ok boolean))
        IS NOT DISTINCT FROM ARRAY[true],q;

    q := 'MATCH (n:TrimDefaults181) WHERE TRIM(FROM n.s) = ''fox'' RETURN TRUE AS ok';
    BEGIN
        PERFORM FROM gql.flag(q);
        RAISE EXCEPTION 'accepted bare FROM in %',q;
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request(q) t(ok boolean);
        RAISE EXCEPTION 'accepted bare FROM in %',q;
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;

    q := 'MATCH (n:TrimCharacter181) WHERE TRIM(n.c FROM n.s) = ''fox'' RETURN TRUE AS ok';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,jsonb_build_array(jsonb_build_array('GF06',strpos(q,'TRIM')))),q;
    BEGIN
        PERFORM FROM gql.request(q) t(ok boolean);
        RAISE EXCEPTION 'accepted a two-character trim string in %',q;
    EXCEPTION WHEN SQLSTATE '22027' THEN NULL;
    END;
END $trim_defaults_fixed$;
ROLLBACK;

-- §19.4. The shorthand, its explicit expansion and a query projecting
-- false or null have the same test of non-emptiness. A private result name
-- keeps the output disjoint from the fixed outer bindings.
DO $existential_scope$
DECLARE
    q text;
    pattern text;
    item record;
    detail text;
BEGIN
    FOREACH pattern IN ARRAY ARRAY[
        '(n:L)', '(n)-[:E]->()', '(m:M) WHERE m=n AND m.b',
        '(m:M) WHERE EXISTS { (n)-[:E]->(m) }'
    ] LOOP
        FOREACH q IN ARRAY ARRAY[
            'EXISTS { '||pattern||' }',
            'EXISTS ('||pattern||')',
            'EXISTS { MATCH '||pattern||' RETURN TRUE AS z }',
            'EXISTS { MATCH '||pattern||' RETURN FALSE AS z }',
            'EXISTS { MATCH '||pattern||' RETURN NULL AS z }'
        ] LOOP
            q := 'MATCH (n:M) RETURN '||q||' AS hit, n.b IS TRUE AS expected ORDER BY expected';
            ASSERT pg_temp.check_heading_flags(q,CASE WHEN q LIKE '%EXISTS { MATCH (m:M)%'
                THEN ARRAY[1,strpos(q,'MATCH (m:M)')] ELSE ARRAY[1] END),q;
            ASSERT (SELECT array_agg(hit)=ARRAY[false,true] AND bool_and(hit=expected)
                    FROM gql.request(q) AS t(hit boolean,expected boolean)),q;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'EXISTS { (m) }','EXISTS ((m))','EXISTS { ()-[e]->() }',
        'EXISTS { MATCH (m) RETURN TRUE AS z }',
        'EXISTS { MATCH ()-[e]->() RETURN TRUE AS z }'
    ] LOOP
        q := 'MATCH (n:M) OPTIONAL MATCH (n)-[e:E]->(m) RETURN '||q||' AS hit ORDER BY hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT (SELECT array_agg(hit)=ARRAY[false,true] FROM gql.request(q) AS t(hit boolean)),q;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('RETURN NULL AS v',true), ('RETURN FALSE AS v',true),
        ('{ RETURN DISTINCT FALSE AS v ORDER BY v }',true),
        ('MATCH (n:Missing) RETURN n',false),
        ('OPTIONAL MATCH (n:Missing) RETURN n',true),
        ('MATCH (n:M) RETURN DISTINCT *',true),
        ('MATCH (n:M) RETURN EXISTS { (:Missing) } AS v',true)
    ) AS cases(body,expected) LOOP
        q := 'RETURN EXISTS { '||item.body||' } AS v';
        ASSERT pg_temp.check_heading_flags(q,CASE WHEN item.body LIKE '%MATCH (n:%'
            THEN ARRAY[strpos(q,'MATCH ')] ELSE ARRAY[]::integer[] END),q;
        ASSERT (SELECT v=item.expected FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['RETURN EXISTS { MATCH (:L) } AS hit',
                               'RETURN EXISTS (MATCH (:L) MATCH (:M)) AS hit'] LOOP
        ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GQ22'),q;
        ASSERT (SELECT hit FROM gql.request(q) AS t(hit boolean)),q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN EXISTS { FINISH } AS v',
        'RETURN EXISTS { CREATE GRAPH invalid_child ANY } AS v',
        'RETURN EXISTS { MATCH (n:M) RETURN TRUE AS v,FALSE AS v } AS v',
        'RETURN EXISTS { (:L) RETURN TRUE AS v } AS v',
        'RETURN EXISTS (MATCH (:L) RETURN TRUE AS v) AS v',
        'RETURN EXISTS { (m:M) } AND m IS NOT NULL AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'invalid existential body or leaked binding in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- A successful witness does not suppress the error from a different
    -- row when executing the nested query to completion.
    FOREACH q IN ARRAY ARRAY[
        'EXISTS { (m:M) WHERE 1 / CASE WHEN m.b THEN 1 ELSE 0 END > 0 }',
        'EXISTS ((m:M) WHERE 1 / CASE WHEN m.b THEN 1 ELSE 0 END > 0)',
        'EXISTS { MATCH (m:M) RETURN 1 / CASE WHEN m.b THEN 1 ELSE 0 END AS v }'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN '||q||' AS v') AS t(v boolean);
            RAISE EXCEPTION 'suppressed a nested query error in %',q;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - division by zero',q;
        END;
    END LOOP;
END $existential_scope$;

-- §19.5 and §20.2. Test the syntax boundary in both parsers.
-- Every input row here binds exactly one node/edge pair.
DO $null_primaries$
DECLARE
    prefix constant text := 'MATCH (n:L)-[e:E]->(m) ';
    args constant gql.parameter[] := ARRAY[ROW('arg', gql.pack_exact_scalar(7))::gql.parameter];
    item record;
    q text;
    term text;
    suffix text;
    expected boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n',false),('e',false),('n.b',false),('e.d',false),('m.b',true),
        ('NULL',true),('TRUE',false),('FALSE',false),('UNKNOWN',true),
        ('1',false),('1e0',false),('''abc''',false),
        ('SESSION_USER',false),('$arg',false),
        ('(-1)',false),('(+1)',false),('(1+2)',false),('(n=m)',false),
        ('(TRUE AND UNKNOWN)',true),('(''a''||''b'')',false),
        ('(EXISTS { (n:L) })',false),('(CHAR_LENGTH(''a''))',false),
        ('COALESCE(NULL,n.b)',false),('NULLIF(n.b,e.b)',true),
        ('CASE n.b WHEN TRUE THEN FALSE END',false),
        ('CASE WHEN m.b THEN TRUE END',true),
        ('COUNT(*)',false),('COUNT(DISTINCT n.b)',false),('COUNT(NULL)',false),
        ('MIN(NULL)',true),('MAX(TRUE)',false),('AVG(1)',false),('SUM(1)',false)
    ) AS cases(expr,missing) LOOP
        FOREACH suffix IN ARRAY ARRAY[' IS NULL',' IS NOT NULL'] LOOP
            term := item.expr||suffix;
            expected := item.missing=(suffix=' IS NULL');
            q := prefix||'RETURN '||term||' AS hit';
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
            ASSERT (SELECT hit=expected FROM gql.request(q,args) t(hit boolean)),q;
            IF item.expr !~ '^(COUNT|MIN|MAX|AVG|SUM)' THEN
                q := prefix||'WHERE '||term||' RETURN TRUE AS hit';
                ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
                ASSERT (SELECT count(*)=expected::int FROM gql.request(q,args) t(hit boolean)),q;
            END IF;
        END LOOP;
    END LOOP;
    FOREACH term IN ARRAY ARRAY[
        '-1','+1','1+2','''a''||''b''','CHAR_LENGTH(''a'')','EXISTS { (n:L) }'
    ] LOOP
        FOREACH q IN ARRAY ARRAY[
            prefix||'RETURN '||term||' IS NULL AS hit',
            prefix||'WHERE '||term||' IS NOT NULL RETURN TRUE AS hit'
        ] LOOP
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,
                jsonb_build_array(jsonb_build_array('PGGQL_NULL_TEST_EXPRESSION',strpos(q,' IS ')+1))),q;
        END LOOP;
    END LOOP;
END $null_primaries$;

-- §19.4. Cross the EXISTS batch threshold with a live outer binding.
-- The nullable endpoint must not turn into an unconstrained pattern.
DO $existential_batches$
DECLARE
    prefix constant text := 'MATCH (n:M) OPTIONAL MATCH (n)-[e:E]->(m) RETURN CASE ';
    probe text;
    q text;
BEGIN
    FOREACH probe IN ARRAY ARRAY[
        'EXISTS { (m) }','EXISTS ((m))','EXISTS { ()-[e]->() }',
        'EXISTS { MATCH (m) RETURN NULL AS v }',
        'EXISTS { MATCH ()-[e]->() RETURN FALSE AS v }'
    ] LOOP
        q := prefix||repeat('WHEN '||probe||' THEN TRUE ',520)||
             'ELSE FALSE END AS hit,n.b IS TRUE AS expected ORDER BY expected';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT (SELECT array_agg(hit)=ARRAY[false,true] AND bool_and(hit=expected)
                FROM gql.request(q) t(hit boolean,expected boolean)),q;
    END LOOP;
    q := prefix||repeat('WHEN EXISTS { (m:Missing) } THEN FALSE ',520)||
         'WHEN EXISTS { MATCH (m) RETURN NULL AS v } THEN TRUE ELSE FALSE END AS hit ORDER BY hit';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT array_agg(hit)=ARRAY[false,true] FROM gql.request(q) t(hit boolean)),q;
    -- A late child must still complete when an early match in that
    -- child has already produced a row.
    FOREACH probe IN ARRAY ARRAY[
        'EXISTS { (a:M) WHERE 1 / CASE WHEN a.b THEN 1 ELSE 0 END > 0 }',
        'EXISTS { MATCH (a:M) RETURN 1 / CASE WHEN a.b THEN 1 ELSE 0 END AS v }'
    ] LOOP
        q := prefix||repeat('WHEN EXISTS { (m:Missing) } THEN FALSE ',520)||
             'WHEN '||probe||' THEN TRUE ELSE FALSE END AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        BEGIN
            PERFORM FROM gql.request(q) t(hit boolean);
            RAISE EXCEPTION 'suppressed late child error in %',probe;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
END $existential_batches$;

-- §19.3 SR 4. Compare the six operators against a known order and
-- against the four equivalent expressions. NULL means Unknown.
DO $comparison_rewrites$
DECLARE
    prefix constant text := 'MATCH (n:L)-[e:E]->(m) ';
    item record;
    q text;
    op text;
    term text;
    observed record;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n','m',-1),('m','n',1),('e','e',0),('n','NULL',NULL),
        ('CASE WHEN TRUE THEN n ELSE m END','n',0),
        ('COALESCE(NULL,e)','e',0),('NULLIF(n,n)','m',NULL),
        ('CASE WHEN m.b THEN n END','n',NULL),
        ('n.b','FALSE',1),('UNKNOWN','n.b',NULL),('FALSE','TRUE',-1),
        ('n.s','e.s',0),('CASE WHEN n.b THEN n.s ELSE n.i END','e.s',0),('''a''','''ab''',-1),('''a ''','''a''',1),
        ('n.i','e.f',-1),('n.d','9007199254740992e0',1),
        ('n.wide','9223372036854775808e0',-1),
        ('9007199254740993','9007199254740992e0',1),
        ('1','1e0',0),('m.b','TRUE',NULL),('NULL','NULL',NULL),
        ('COUNT(*)','1',0),('MAX(NULL)','TRUE',NULL)
    ) a(l,r,cmp) LOOP
        q := prefix||format('RETURN %1$s=%2$s AS eq,%1$s<>%2$s AS ne,
                %1$s<%2$s AS lt,%1$s>%2$s AS gt,%1$s<=%2$s AS le,%1$s>=%2$s AS ge,
                NOT (%1$s=%2$s) AS neq,%2$s<%1$s AS rev,
                (%1$s<%2$s OR %1$s=%2$s) AS lo,(%2$s<%1$s OR %2$s=%1$s) AS hi',
                item.l,item.r);
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        SELECT * INTO STRICT observed FROM gql.request(q) t(eq boolean,ne boolean,
          lt boolean,gt boolean,le boolean,ge boolean,neq boolean,rev boolean,lo boolean,hi boolean);
        ASSERT ARRAY[observed.eq,observed.ne,observed.lt,observed.gt,observed.le,observed.ge]
             = ARRAY[item.cmp=0,item.cmp<>0,item.cmp<0,item.cmp>0,item.cmp<=0,item.cmp>=0]
          AND ARRAY[observed.ne,observed.gt,observed.le,observed.ge]
             = ARRAY[observed.neq,observed.rev,observed.lo,observed.hi],
             q||' returned '||observed::text;
    END LOOP;
    -- WHERE drops Unknown and keeps True for comparisons of a nullable
    -- binding with itself. NOT does not turn Unknown into True.
    FOREACH term IN ARRAY ARRAY['m=m','e=e','m<=m','m>=m','NOT (e<>e)',
                                  'NOT (m<m)','NOT (e>e)'] LOOP
        q := 'MATCH (n:M) OPTIONAL MATCH (n)-[e:E]->(m) MATCH (n) WHERE '||
             term||' RETURN n.b IS TRUE AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT (SELECT array_agg(hit)=ARRAY[true] FROM gql.request(q) t(hit boolean)),q;
    END LOOP;
    FOREACH op IN ARRAY ARRAY['=','<>','<','>','<=','>='] LOOP
        FOREACH term IN ARRAY ARRAY['n%se','e%sn','n%sTRUE','e%s1','TRUE%s1','1%s''a''',
                                    'n.b%sn.i','e.f%sn.s','n.s%sTRUE','CASE WHEN n.b THEN n.i ELSE n.s END%se.s'] LOOP
            term := format(term,op);
            FOREACH q IN ARRAY ARRAY[prefix||'RETURN '||term||' AS hit',
                                     prefix||'WHERE '||term||' RETURN TRUE AS hit'] LOOP
                BEGIN
                    PERFORM FROM gql.request(q) t(hit boolean);
                    RAISE EXCEPTION 'accepted incompatible operands in %',q;
                EXCEPTION WHEN SQLSTATE '42000' OR SQLSTATE '22G04' THEN
                    ASSERT SQLSTATE=CASE WHEN term LIKE '%.%' THEN '22G04' ELSE '42000' END,
                           q||' raised '||SQLSTATE;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
END $comparison_rewrites$;

-- §19.3 GR2–3. Force both ordinary and compiled comparisons. The
-- last arm must run, including inside a correlated existential query.
DO $comparison_status$
DECLARE
    prefix constant text := 'MATCH (n:L)-[e:E]->(m) ';
    item record;
    q text;
    op text;
    term text;
    wrapper text;
    detail text;
    caught int := 0;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n.b','n.i'),('n.i','n.b'),('n.b','n.s'),('n.s','n.b'),
        ('n.s','e.f'),('e.f','n.s'),('n.s','1e0'),('TRUE','n.i'),
        ('n.d','''a'''),('''a''','n.b')
    ) AS a(l,r) LOOP
        FOREACH op IN ARRAY ARRAY['=','<>','<','>','<=','>='] LOOP
            term := item.l||op||item.r;
            FOREACH wrapper IN ARRAY ARRAY[term,'CASE '||repeat('WHEN FALSE THEN FALSE ',520)||
                                                  'ELSE '||term||' END'] LOOP
                FOREACH q IN ARRAY ARRAY[
                    prefix||'RETURN '||wrapper||' AS hit',
                    prefix||'RETURN EXISTS { RETURN '||wrapper||' AS v } AS hit'
                ] LOOP
                    BEGIN
                        PERFORM FROM gql.request(q) AS t(hit boolean);
                        RAISE EXCEPTION 'missed incomparable pair %',term;
                    EXCEPTION WHEN SQLSTATE '22G04' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT detail = 'Status: error: data exception - values not comparable',term;
                        caught := caught + 1;
                    END;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT caught=240;
    FOREACH term IN ARRAY ARRAY['n.b=TRUE','FALSE<n.b','n.b>FALSE','n.b=n.b',
                                'NOT (n.b<FALSE)','NOT (TRUE<n.b)','n.b<>FALSE'] LOOP
        q := prefix||'RETURN CASE '||repeat('WHEN FALSE THEN FALSE ',520)||'ELSE '||term||' END AS hit';
        ASSERT (SELECT hit FROM gql.request(q) AS t(hit boolean)),term;
    END LOOP;
END $comparison_status$;

-- §19.3 GR 2. Observe typed NULL separately from a false comparison.
BEGIN;
DO $essential_comparison$
DECLARE
    q text;
    probe record;
    modes record;
    comparison record;
    args gql.parameter[];
    result record;
    reference_value gql.property_scalar;
BEGIN
    PERFORM gql.request('CREATE GRAPH gr2_essential_a ANY');
    PERFORM gql.request('CREATE GRAPH gr2_essential_b ANY');
    FOREACH q IN ARRAY ARRAY['gr2_essential_a','gr2_essential_b'] LOOP
        PERFORM gql.request('SESSION SET GRAPH '||q);
        PERFORM gql.request('INSERT (:Gr2Start {k:1})-[:Gr2Link]->(:Gr2End)');
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH gr2_essential_a');

    FOR probe IN SELECT * FROM (VALUES
        (gql.pack_property_scalar(FALSE),gql.pack_property_scalar(TRUE),
         gql.pack_null_parameter('bool'),gql.pack_null_parameter('bool'),-1),
        (gql.pack_property_scalar(-1),gql.pack_property_scalar(1),
         gql.pack_null_parameter('int4'),gql.pack_null_parameter('int4'),-1),
        (gql.pack_exact_scalar(9007199254740993.0000),gql.pack_property_scalar(9007199254740992::float8),
         gql.pack_null_parameter('numeric',4),gql.pack_null_parameter('float8'),1),
        (gql.pack_property_scalar('-0'::float8),gql.pack_property_scalar('0'::float8),
         gql.pack_null_parameter('float8'),gql.pack_null_parameter('float8'),0),
        (gql.pack_property_scalar(decode('610062','hex')),gql.pack_property_scalar(decode('610063','hex')),
         gql.pack_null_parameter('text'),gql.pack_null_parameter('text'),-1)
    ) AS scalar_pairs(lhs,rhs,lhs_null,rhs_null,sign)
        UNION ALL
        SELECT value,value,typed_null,typed_null,0 FROM (
            SELECT gql.pack_node_reference('gr2_essential_a',id)::gql.property_scalar,
                   gql.pack_null_parameter('gql.node_reference')
            FROM gr2_essential_a.nodes WHERE 'Gr2Start'=ANY(labels)
            UNION ALL
            SELECT gql.pack_edge_reference('gr2_essential_a',id)::gql.property_scalar,
                   gql.pack_null_parameter('gql.edge_reference')
            FROM gr2_essential_a.edges WHERE label='Gr2Link'
        ) AS references_by_kind(value,typed_null)
    LOOP
        FOR modes IN VALUES
            (probe.lhs,probe.rhs,probe.sign),
            (probe.rhs,probe.lhs,-probe.sign),
            (probe.lhs,probe.rhs_null,NULL),
            (probe.lhs_null,probe.rhs,NULL),
            (probe.lhs_null,probe.rhs_null,NULL)
        LOOP
            args := ARRAY[ROW('x',modes.column1)::gql.parameter,ROW('y',modes.column2)::gql.parameter];
            FOR comparison IN VALUES
                ('=', '$x = $y', modes.column3=0),
                ('<>','NOT ($x = $y)',modes.column3<>0),
                ('<', '$x < $y',modes.column3<0),
                ('>', '$y < $x',modes.column3>0),
                ('<=','($x < $y OR $x = $y)',modes.column3<=0),
                ('>=','($y < $x OR $y = $x)',modes.column3>=0)
            LOOP
                q := 'RETURN $x '||comparison.column1||' $y AS v,'||comparison.column2||' AS w';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                    NOT EXISTS (SELECT FROM gql.flag(q,'gr2_essential_a')),q;
                SELECT * INTO STRICT result FROM gql.request(q,args) t(v boolean,w boolean);
                ASSERT result.v IS NOT DISTINCT FROM comparison.column3 AND
                    result.w IS NOT DISTINCT FROM comparison.column3,q;
            END LOOP;
        END LOOP;
    END LOOP;

    FOR probe IN VALUES
        ('n',gql.pack_node_reference('gr2_essential_b',
                (SELECT id FROM gr2_essential_b.nodes WHERE 'Gr2Start'=ANY(labels)))::gql.property_scalar),
        ('e',gql.pack_edge_reference('gr2_essential_b',
                (SELECT id FROM gr2_essential_b.edges WHERE label='Gr2Link'))::gql.property_scalar)
    LOOP
        reference_value := probe.column2;
        q := 'MATCH (n:Gr2Start)-[e:Gr2Link]->() WHERE '||repeat('n.k IS NOT NULL AND ',300)||
             '('||probe.column1||' = $x) IS FALSE RETURN TRUE AS v';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]) AND
            pg_temp.check_heading_flags(q, ARRAY[1],'gr2_essential_a'),q;
        ASSERT (SELECT v FROM gql.request(q,ARRAY[ROW('x',reference_value)::gql.parameter]) t(v boolean)),q;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH minimum');
END $essential_comparison$;
ROLLBACK;

-- §§4.4.4 and 22.12 GR 2. Compare two references within each row.
-- Anonymous matches repeat the same row, even for parallel edges
-- or equal local IDs in separate graphs. DISTINCT must keep its value.
BEGIN;
DO $reference_distinct_parameters$
DECLARE
    graph_name text;
    probe record;
    item record;
    args gql.parameter[];
    q text;
    wanted integer;
    matched boolean;
    cases integer := 0;
BEGIN
    FOREACH graph_name IN ARRAY ARRAY['ref_distinct_a','ref_distinct_b'] LOOP
        PERFORM gql.request('CREATE GRAPH '||graph_name||' ANY');
        EXECUTE format('INSERT INTO %I._ids(id,kind) VALUES (''1'',''n''),(''2'',''n''),(''3'',''e''),(''4'',''e'')',graph_name);
        EXECUTE format('INSERT INTO %I.nodes(id,labels) VALUES (''1'',ARRAY[''Pair'']),(''2'',ARRAY[''Pair''])',graph_name);
        EXECUTE format('INSERT INTO %I.edges(id,source,target,label)
            VALUES (''3'',''1'',''2'',''Link''),(''4'',''1'',''2'',''Link'')',graph_name);
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH ref_distinct_a');
    FOR probe IN SELECT * FROM (VALUES
        ('gql.node_reference'::regtype,gql.pack_node_reference('ref_distinct_a','1')::gql.property_scalar,
         gql.pack_node_reference('ref_distinct_a','2')::gql.property_scalar,
         gql.pack_node_reference('ref_distinct_b','1')::gql.property_scalar),
        ('gql.edge_reference'::regtype,gql.pack_edge_reference('ref_distinct_a','3')::gql.property_scalar,
         gql.pack_edge_reference('ref_distinct_a','4')::gql.property_scalar,
         gql.pack_edge_reference('ref_distinct_b','3')::gql.property_scalar)
    ) AS refs(carrier,a,b,peer) LOOP
        FOR item IN SELECT * FROM (VALUES
            (probe.a,probe.a,true),(probe.a,probe.b,false),(probe.a,probe.peer,false),
            (NULL,probe.a,NULL),(probe.a,NULL,NULL),(NULL,NULL,NULL)
        ) AS pairs(lhs,rhs,eq)
        CROSS JOIN (VALUES ('',1),('MATCH (:Absent) ',0),('MATCH (:Pair) ',2),
                          ('MATCH (:Pair),(:Pair) ',4)) AS inputs(prefix,n)
        CROSS JOIN (VALUES ('',false),('DISTINCT ',true)) AS modes(modifier,dedup)
        CROSS JOIN LATERAL (VALUES ('$x=$y',eq),('CASE $x WHEN $y THEN TRUE ELSE FALSE END',eq IS TRUE))
            AS comparisons(expr,expected)
        CROSS JOIN (VALUES (true),(false)) AS outputs(with_ref)
        LOOP
            args := ARRAY[ROW('x',coalesce(item.lhs,gql.pack_null_parameter(probe.carrier)))::gql.parameter,
                          ROW('y',coalesce(item.rhs,gql.pack_null_parameter(probe.carrier)))::gql.parameter];
            q := item.prefix||'RETURN '||item.modifier||item.expr||' AS v'||
                CASE WHEN item.with_ref THEN ',$y AS r' ELSE '' END;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'ref_distinct_a')),q;
            wanted := CASE WHEN item.dedup THEN least(1,item.n) ELSE item.n END;
            IF item.with_ref THEN
                EXECUTE format('SELECT count(*)=$3 AND count(*) FILTER (WHERE
                    v IS NOT DISTINCT FROM $4 AND gql.property_scalar_send(r) IS NOT DISTINCT FROM $5)=$3
                    FROM gql.request($1,$2) t(v boolean,r %s)',probe.carrier)
                    INTO STRICT matched USING q,args,wanted,item.expected,gql.property_scalar_send(item.rhs);
            ELSE
                SELECT count(*)=wanted AND count(*) FILTER (WHERE v IS NOT DISTINCT FROM item.expected)=wanted
                    INTO STRICT matched FROM gql.request(q,args) t(v boolean);
            END IF;
            ASSERT matched,q;
            cases := cases+1;
        END LOOP;
    END LOOP;
    ASSERT cases=384;
END $reference_distinct_parameters$;

-- §4.4.4. Copying the old identity is valid. Looking up the deleted
-- referent must fail, even with a replacement at the same local ID.
DO $reference_distinct_incarnations$
DECLARE
    old_node gql.property_scalar := gql.pack_node_reference('ref_distinct_a','1');
    old_edge gql.property_scalar := gql.pack_edge_reference('ref_distinct_a','3');
    probe record;
    item record;
    args gql.parameter[];
    q text;
    choice text;
    result boolean;
    detail text;
BEGIN
    DELETE FROM ref_distinct_a.edges;
    DELETE FROM ref_distinct_a.nodes;
    INSERT INTO ref_distinct_a.nodes(id,labels) VALUES ('1',ARRAY['Pair']),('2',ARRAY['Pair']);
    INSERT INTO ref_distinct_a.edges(id,source,target,label)
        VALUES ('3','1','2','Link'),('4','1','2','Link');
    FOR probe IN SELECT * FROM (VALUES
        ('gql.node_reference'::regtype,'(n:Pair)','n',old_node,
         gql.pack_node_reference('ref_distinct_a','1')::gql.property_scalar,
         gql.pack_node_reference('ref_distinct_b','1')::gql.property_scalar),
        ('gql.edge_reference'::regtype,'()-[e:Link]->()','e',old_edge,
         gql.pack_edge_reference('ref_distinct_a','3')::gql.property_scalar,
         gql.pack_edge_reference('ref_distinct_b','3')::gql.property_scalar)
    ) AS refs(carrier,pattern,var,prior,live,peer) LOOP
        args := ARRAY[ROW('x',probe.prior)::gql.parameter,ROW('y',probe.live)::gql.parameter];
        q := 'MATCH (:Pair) RETURN DISTINCT $x=$x AS same_ref,$x<>$y AS changed,$x AS r';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'ref_distinct_a')),q;
        EXECUTE format('SELECT count(*)=1 AND count(*) FILTER (WHERE same_ref AND changed AND
            gql.property_scalar_send(r)=$3)=1 FROM gql.request($1,$2) t(same_ref boolean,changed boolean,r %s)',
            probe.carrier) INTO STRICT result USING q,args,gql.property_scalar_send(probe.prior);
        ASSERT result,q;
        q := 'MATCH (:Pair) RETURN DISTINCT CASE WHEN TRUE THEN TRUE ELSE $x.k IS NULL END AS v';
        ASSERT (SELECT count(*)=1 AND bool_and(v) FROM gql.request(q,args) t(v boolean)),q;
        q := 'MATCH (:Absent) RETURN DISTINCT $x.k IS NULL AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.request(q,args) t(v boolean)),q;
        q := 'MATCH (:Pair) RETURN DISTINCT $x.k IS NULL AS v';
        BEGIN
            PERFORM v FROM gql.request(q,args) t(v boolean);
            RAISE EXCEPTION 'read replacement via stale reference';
        EXCEPTION WHEN SQLSTATE '22G11' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - reference value, referent deleted',detail;
        END;

        -- A named MATCH is a GA04 control. Change only one reference
        -- column across rows. Local IDs alone cannot identify its values.
        FOR item IN SELECT * FROM (VALUES (probe.prior,2),(probe.live,1),(probe.peer,2)) AS refs(rhs,wanted)
            CROSS JOIN (VALUES (probe.var),('$x')) AS sources(lhs)
            CROSS JOIN (VALUES ('#'),('MIN(#)'),('MAX(#)')) AS projections(body)
        LOOP
            args := ARRAY[ROW('x',probe.live)::gql.parameter,ROW('y',item.rhs)::gql.parameter];
            choice := format('CASE WHEN %s=$x THEN %s ELSE $y END',probe.var,item.lhs);
            q := 'MATCH '||probe.pattern||',(:Pair) RETURN DISTINCT '||replace(item.body,'#',choice)||' AS v';
            ASSERT pg_temp.check_heading_flags(q,ARRAY[1]) AND
                pg_temp.check_heading_flags(q,ARRAY[1],'ref_distinct_a'),q;
            EXECUTE format('SELECT count(*)=$3 AND count(*) FILTER (WHERE gql.property_scalar_send(v)=$4)=1
                AND count(*) FILTER (WHERE gql.property_scalar_send(v)=$5)=1 FROM gql.request($1,$2) t(v %s)',
                probe.carrier) INTO STRICT result USING q,args,
                item.wanted,
                gql.property_scalar_send(probe.live),gql.property_scalar_send(item.rhs);
            ASSERT result,q;
        END LOOP;
    END LOOP;
END $reference_distinct_incarnations$;

-- §20.9 GR 5. The implicit singleton group is evaluated once per row.
SET LOCAL client_min_messages = warning;
\set VERBOSITY sqlstate
\echo COUNT of reference parameters eliminates NULL only on reached rows
DO $reference_distinct_counts$
DECLARE
    probe record;
    item record;
    q text;
    args gql.parameter[];
BEGIN
    FOR probe IN SELECT * FROM (VALUES
        ('gql.node_reference'::regtype,gql.pack_node_reference('ref_distinct_a','1')::gql.property_scalar),
        ('gql.edge_reference'::regtype,gql.pack_edge_reference('ref_distinct_a','3')::gql.property_scalar)
    ) AS refs(carrier,live) LOOP
        FOR item IN SELECT * FROM (VALUES ('',1),('MATCH (:Absent) ',0),('MATCH (:Pair) ',2)) AS inputs(prefix,n)
            CROSS JOIN (VALUES ('ALL'),('DISTINCT')) AS modes(modifier)
            CROSS JOIN (VALUES (probe.live,1),(gql.pack_null_parameter(probe.carrier),0)) AS vals(value,expected)
        LOOP
            args := ARRAY[ROW('x',item.value)::gql.parameter];
            q := item.prefix||'RETURN COUNT('||item.modifier||' $x) AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'ref_distinct_a')),q;
            ASSERT (SELECT count(*)=item.n AND count(*) FILTER (WHERE v=item.expected)=item.n
                    FROM gql.request(q,args) t(v bigint)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH minimum');
END $reference_distinct_counts$;
\set VERBOSITY default
ROLLBACK;


-- A single wide child takes the buffered read route, unlike repeated
-- sibling probes. Preserve the outer identity across the page boundary.
DO $existential_chain$
DECLARE
    q text;
    projection text;
BEGIN
    FOREACH projection IN ARRAY ARRAY['FALSE','NULL'] LOOP
        q := 'MATCH (n:M) RETURN EXISTS { '||repeat('MATCH (n:M) ',128)||
             'MATCH (n:L) RETURN '||projection||' AS z } AS hit,n.b IS TRUE AS expected ORDER BY expected';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT (SELECT array_agg(hit)=ARRAY[false,true] AND bool_and(hit=expected)
                FROM gql.request(q) t(hit boolean,expected boolean)),q;
    END LOOP;
    q := 'RETURN EXISTS { '||repeat('MATCH (a:L) ',128)||
         'MATCH (b:M) RETURN 1 / CASE WHEN b.b THEN 1 ELSE 0 END AS z } AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'suppressed child error across MATCH batches';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END $existential_chain$;

-- §§22.15 and 4.16.7. DISTINCT in a set function covers just its input.
-- A separate RETURN DISTINCT groups the projected rows, including nulls.
DO $grouping_operands$
DECLARE
    prefix constant text := 'MATCH (n:M),(q:M) RETURN ';
    q text;
    r record;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'COUNT(DISTINCT n) AS c',
        'DISTINCT COUNT(DISTINCT n) AS c',
        'DISTINCT n.b AS b',
        'DISTINCT n.b IS TRUE AS x,q.b IS TRUE AS y',
        'DISTINCT n'
    ] LOOP
        ASSERT pg_temp.check_heading_flags(prefix||q, ARRAY[1]),q;
    END LOOP;
    ASSERT (SELECT count(*)=4 AND bool_and(c=1)
            FROM gql.request(prefix||'COUNT(DISTINCT n) AS c') AS t(c bigint));
    ASSERT (SELECT count(*)=1 AND bool_and(c=1)
            FROM gql.request(prefix||'DISTINCT COUNT(DISTINCT n) AS c') AS t(c bigint));
    ASSERT (SELECT count(*)=2 AND count(b)=1
            FROM gql.request(prefix||'DISTINCT n.b AS b') AS t(b gql.property_scalar));
    ASSERT (SELECT count(*)=4 AND count(DISTINCT (x,y))=4
            FROM gql.request(prefix||'DISTINCT n.b IS TRUE AS x,q.b IS TRUE AS y') AS t(x bool,y bool));
    ASSERT (SELECT count(*)=2 AND count(DISTINCT (n).id)=2 AND bool_and((n).graph='minimum')
            FROM gql.request(prefix||'DISTINCT n') AS t(n gql.typed_node_value));
    q := 'MATCH (a)-[e:E]->(b),(q:M) RETURN DISTINCT a,e,b';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    SELECT * INTO STRICT r FROM gql.request(q)
        AS t(a gql.typed_node_value,e gql.typed_edge_value,b gql.typed_node_value);
    ASSERT (r.a).graph='minimum' AND (r.e).graph='minimum' AND (r.b).graph='minimum';
    ASSERT (r.e).source=(r.a).id AND (r.e).target=(r.b).id AND (r.a).id<>(r.b).id;
    ASSERT (r.e).directed AND (r.e).label='E';
    ASSERT EXISTS (SELECT FROM minimum.edges WHERE id=(r.e).id AND source=(r.a).id AND target=(r.b).id);
END $grouping_operands$;

-- §20.21 GR 4 and GR 6 remain mandatory when GA01 is disabled.
DO $finite_results$
DECLARE
    item record;
    q text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('0e0/0e0','22012'),('1e0/-0e0','22012'),('1/-0e0','22012'),
        ('1.7976931348623157e308*2','22003'),('5e-324/2e0','22003')
    ) AS cases(expression,code) LOOP
        q := 'RETURN '||item.expression||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v float8);
            RAISE EXCEPTION 'accepted exceptional result in %',q;
        EXCEPTION WHEN division_by_zero OR numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE=item.code AND detail LIKE 'Status: error: data exception - %',q;
        END;
    END LOOP;
    ASSERT EXISTS (SELECT FROM gql.flag('RETURN INFINITY AS v') WHERE feature_id='GA01');
    ASSERT EXISTS (SELECT FROM gql.flag('RETURN NAN AS v') WHERE feature_id='GA01');
END $finite_results$;

-- §4.9.3 and §23.1. Observe notices in addition to row counts. A
-- populated result with an aggregate warning retains its warning status.
SET client_min_messages = notice;
\set VERBOSITY sqlstate
DO $completion$
BEGIN
    ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (p:Missing) RETURN TRUE AS v') AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[0,1]::bigint[] FROM gql.request('MATCH (p) RETURN COUNT(p.b) AS v') AS t(v bigint));
    PERFORM gql.request('CREATE GRAPH status_probe ANY DROP GRAPH status_probe');
    ASSERT NOT FOUND;
END $completion$;
\set VERBOSITY default
SET client_min_messages = error;
-- §21.3 SR 3–5, GB01 off. Count decoded characters in regular,
-- extended, backtick and double-quoted forms, including parameter names.
DO $identifier_forms$
DECLARE
    ch text;
    delim text;
    spelling text;
    decoded text;
    q text;
    params gql.parameter[];
BEGIN
    PERFORM set_config('pg_gql.allow_long_identifiers', 'off', true);
    FOREACH ch IN ARRAY ARRAY['a','é','東','𠮷'] LOOP
        decoded := repeat(ch,127);
        FOREACH delim IN ARRAY ARRAY['','`','"'] LOOP
            spelling := delim || decoded || delim;
            q := format('MATCH (%s:L) RETURN `%s`.b IS TRUE AS v', spelling, decoded);
            ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)), q;
            -- Leading digits are allowed in extended names after $.
            IF delim = '' THEN
                spelling := '0' || repeat(ch,126);
            END IF;
            params := ARRAY[ROW(CASE WHEN delim = '' THEN spelling ELSE decoded END,
                            gql.pack_property_scalar(7))::gql.parameter];
            q := 'RETURN $' || spelling || ' = 7 AS v';
            ASSERT (SELECT v FROM gql.request(q,params) AS t(v boolean)), q;
        END LOOP;
    END LOOP;
    -- Ordinary space and private-use characters are admitted by IA020.
    FOREACH delim IN ARRAY ARRAY['`','"'] LOOP
        FOR spelling, decoded IN VALUES
            ('a\u0020b', 'a b'), ('\uE000', chr(57344)),
            (repeat('\U020BB7',127), repeat('𠮷',127)),
            (repeat(delim,254), repeat(delim,127))
        LOOP
            q := format('MATCH (%s:L) RETURN %s.b IS TRUE AS v', delim || spelling || delim,
                        delim || replace(decoded,delim,delim||delim) || delim);
            ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)), q;
            q := 'RETURN $' || delim || spelling || delim || ' = 7 AS v';
            params := ARRAY[ROW(decoded,gql.pack_property_scalar(7))::gql.parameter];
            ASSERT (SELECT v FROM gql.request(q,params) AS t(v boolean)), q;
        END LOOP;
    END LOOP;
    -- Cc (including NUL and DEL), Cf, Cn, Cs, Zl, Zp, Zs.
    FOREACH delim IN ARRAY ARRAY['','`','"'] LOOP
        FOREACH decoded IN ARRAY ARRAY[
            '', 'a\u0000b','\u007F','\u0080','\u200D','\u0378',
            '\uD800','\uDFFF','\u2028','\u2029','\u00A0',
            repeat('a',128), repeat('é',128), repeat('東',128), repeat('𠮷',128),
            repeat('\U020BB7',128), repeat(delim,256)
        ] LOOP
            IF delim = '' AND (decoded = '' OR strpos(decoded,'\') > 0) THEN
                CONTINUE;
            END IF;
            spelling := delim || decoded || delim;
            FOR q IN VALUES
                ('MATCH (' || spelling || ':L) RETURN TRUE AS v'),
                ('RETURN TRUE AS ' || spelling),
                ('RETURN $' || spelling || ' = 7 AS v')
            LOOP
                BEGIN
                    PERFORM FROM gql.flag(q);
                    RAISE EXCEPTION 'flagger accepted %', q;
                EXCEPTION WHEN syntax_error OR name_too_long OR SQLSTATE '42000' THEN NULL;
                END;
                BEGIN
                    PERFORM FROM gql.request(q) AS t(v boolean);
                    RAISE EXCEPTION 'request accepted %', q;
                EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
    -- Bare parameter names use the extended character set from the start.
    FOR q IN VALUES ('RETURN $ AS v'), ('RETURN $0' || repeat('東',127) || ' AS v') LOOP
        BEGIN
            PERFORM FROM gql.flag(q);
            RAISE EXCEPTION 'flagger accepted %', q;
        EXCEPTION WHEN syntax_error OR name_too_long OR SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- Invalid host parameters must also fail before any lookup.
    FOREACH decoded IN ARRAY ARRAY['', chr(8), chr(127), chr(128), chr(8205),
        chr(888), chr(8232), chr(8233), chr(160), repeat('a',128), repeat('𠮷',128)]
    LOOP
        BEGIN
            params := ARRAY[ROW(decoded,gql.pack_property_scalar(7))::gql.parameter];
            PERFORM FROM gql.request('RETURN TRUE AS v',params) AS t(v boolean);
            RAISE EXCEPTION 'accepted parameter key %', decoded;
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
    END LOOP;
END $identifier_forms$;

-- §21.3 SR 17–18, 25. The independent annex check in conformance/index.py
-- pins the sorted word set. Exercise the parser, including the last entry.
CREATE FUNCTION pg_temp.reserved_word(integer) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_reserved_word' LANGUAGE C STRICT;

DO $keywords$
DECLARE
    word text;
    spelling text;
    q text;
    params gql.parameter[];
BEGIN
    ASSERT pg_temp.reserved_word(264) IS NULL;
    FOR i IN 1..263 LOOP
        word := pg_temp.reserved_word(i);
        ASSERT word IS NOT NULL;
        FOREACH spelling IN ARRAY ARRAY[word,lower(word COLLATE "C"),
            left(word,1) || lower(substr(word,2) COLLATE "C")] LOOP
            FOR q IN VALUES ('RETURN TRUE AS ' || spelling),
                            ('RETURN $' || spelling || ' AS v'),
                            ('MATCH (n:' || spelling || ') RETURN TRUE AS v')
            LOOP
                BEGIN
                    PERFORM FROM gql.flag(q);
                    RAISE EXCEPTION 'flag accepted %',q;
                EXCEPTION WHEN syntax_error OR SQLSTATE '42000' THEN NULL;
                END;
                BEGIN
                    PERFORM FROM gql.request(q) AS t(v boolean);
                    RAISE EXCEPTION 'request accepted %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
                END;
            END LOOP;
        END LOOP;
        params := ARRAY[ROW(word,gql.pack_property_scalar(true))::gql.parameter];
        q := format('rEtUrN $"%1$s" aS "%1$s"',word);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        q := format('rEtUrN $`%1$s` aS "%1$s"',word);
        ASSERT (SELECT v FROM gql.request(q,params) AS t(v boolean)),q;
    END LOOP;
    -- Unicode case-normalization is used for exclusion only. The long s,
    -- dotless i, sharp s and ligatures can expand to ASCII.
    FOREACH spelling IN ARRAY ARRAY['ſelect','ın','seßion','ﬂoat','oﬀset','conﬆraint','caﬅ'] LOOP
        q := 'RETURN TRUE AS ' || spelling;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'accepted %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('RETURN TRUE AS ſelect_') AS t(v boolean));
END $keywords$;

-- §21.1, §21.3. Canonical names preserve case and the exact scalar sequence.
CREATE FUNCTION pg_temp.parameter_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_expression_syntax' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.parameter_tokens(text, boolean) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_literal_tokens' LANGUAGE C STRICT;
CREATE TEMP TABLE extended_parameter_evidence (
    source text, syntax text, tokens text, public_value boolean
);
BEGIN;
DO $canonical_names$
DECLARE
    params gql.parameter[] := ARRAY[
        ROW('X',gql.pack_property_scalar(1))::gql.parameter,
        ROW('x',gql.pack_property_scalar(2))::gql.parameter,
        ROW('é',gql.pack_property_scalar(3))::gql.parameter,
        ROW(U&'e\0301',gql.pack_property_scalar(4))::gql.parameter,
        ROW(U&'\0301',gql.pack_property_scalar(5))::gql.parameter];
    q text;
    a gql.graphid;
BEGIN
    FOR q IN VALUES
        ('RETURN $X = 1 AND $x = 2 AND $"\u0058" = 1 AND $`x` = 2 AS v'),
        (U&'RETURN $é = 3 AND $e\0301 = 4 AND $\0301 = 5 AS v'),
        ('RETURN $`\u00E9` = 3 AND $"e\u0301" = 4 AND $"\u0301" = 5 AS v'),
        ('MATCH (X:L)-[x:E]->(y) RETURN X.b AND x IS NOT NULL AND y <> X AS v')
    LOOP
        ASSERT (SELECT v FROM gql.request(q,params) AS t(v boolean)),q;
    END LOOP;
    q := U&'RETURN $\0301 AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
    ASSERT pg_temp.parameter_syntax(q) = 'P[' || U&'\0301' || ']', q;
    ASSERT (SELECT v=5 FROM gql.request(q,params) AS t(v integer)), q;
    INSERT INTO extended_parameter_evidence
        SELECT q, pg_temp.parameter_syntax(q), pg_temp.parameter_tokens(q,true), v=5
        FROM gql.request(q,params) AS t(v integer);
    BEGIN
        PERFORM pg_temp.parameter_tokens(U&'RETURN $\0378 AS v',true);
        RAISE EXCEPTION 'tokenized unassigned character in bare parameter';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request(U&'RETURN $\0378 AS v') AS t(v integer);
        RAISE EXCEPTION 'accepted unassigned character in bare parameter';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    INSERT INTO minimum._ids(kind) VALUES ('n') RETURNING id INTO a;
    INSERT INTO minimum.nodes(id,labels,properties)
        VALUES (a,ARRAY['É'],gql.pack_property_map(
            ARRAY['X','x','é',U&'e\0301'],ARRAY[gql.pack_property_scalar(1),gql.pack_property_scalar(2),
            gql.pack_property_scalar(3),gql.pack_property_scalar(4)]));
    FOR q IN VALUES
        ('MATCH (n:É) RETURN n.X = 1 AND n.x = 2 AND n.é = 3 AND n."e\u0301" = 4 AS v'),
        ('MATCH (n:"\u00C9") RETURN n.`X` = 1 AND n."x" = 2 AND n."é" = 3 AND n.`e\u0301` = 4 AS v'),
        ('MATCH (n:`É`) RETURN n."\u0058" = 1 AND n.x = 2 AS v')
    LOOP
        ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n:é) RETURN TRUE AS v') AS t(v boolean));
END $canonical_names$;
\if :{?parameter_evidence}
COPY (SELECT * FROM extended_parameter_evidence)
    TO :'parameter_evidence' WITH CSV HEADER;
\endif
ROLLBACK;
DROP TABLE extended_parameter_evidence;
DROP FUNCTION pg_temp.parameter_syntax(text);
DROP FUNCTION pg_temp.parameter_tokens(text,boolean);

CREATE FUNCTION pg_temp.whitespace_tokens(text, boolean) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_literal_tokens' LANGUAGE C STRICT;
CREATE TEMP TABLE whitespace_evidence (
    codepoint integer PRIMARY KEY, source text, public_outcome text, flag_count integer,
    token_state text, tokens text, server_version_num integer, unicode_version text
);

DO $token_separation$
DECLARE
    cp integer;
    q text;
    gap text;
    value boolean;
    flag_count integer;
    trace text;
    token_state text;
BEGIN
    -- §21.2 SR 9 and §21.3 SR 1, 2, 10–12. Exercise the five lexical
    -- witnesses used in check_sites.py. The byte continuation requires LF.
    q := 'RETURN/*x*/9E9 AS _0, X''41''' || chr(10) || '''42'' AS b';
    ASSERT (SELECT _0 = 9000000000::float8 AND b = decode('4142','hex')
            FROM gql.request(q) AS t(_0 float8,b bytea)),q;
    FOREACH cp IN ARRAY ARRAY[9,10,11,12,13,32,133,160,5760,8192,8193,8194,8195,
        8196,8197,8198,8199,8200,8201,8202,8232,8233,8239,8287,12288] LOOP
        gap := chr(cp);
        q := format('%1$sRETURN%1$s%1$sTRUE%1$sAS%1$sv%1$s',gap);
        SELECT count(*) INTO flag_count FROM gql.flag(q);
        SELECT v INTO STRICT value FROM gql.request(q) AS t(v boolean);
        ASSERT flag_count = 0 AND value,cp;
        INSERT INTO whitespace_evidence VALUES
            (cp,q,'accepted',flag_count,'00000',pg_temp.whitespace_tokens(q,true),
             current_setting('server_version_num')::integer,unicode_version());
    END LOOP;
    FOREACH gap IN ARRAY ARRAY['/**/','/*/*/','/***/','/*a*/ /**/','/*東/*''"*/'] LOOP
        q := format('RETURN%1$sTRUE%1$sAS%1$sv',gap);
        ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('RETURN(1=1)AS"v"') AS t(v boolean));
    FOR q IN VALUES
        ('RETURN/*x*/9E AS _0'),('RETURN/*x*/9E9 AS 0'),
        ('RETURN$param AS v'),('RETURN 1AS v'),('RETURN 1e0AS v'),
        ('RETURN 1$param AS v'),('RETURN $"x"AS v'),('RETURN $/**/x AS v'),
        ('RET/**/URN TRUE AS v'),('RETURN 1/**/0 AS v'),('RETURN /*/'),
        ('RETURN TR' || chr(9) || 'UE AS v'),('RETURN' || chr(8203) || 'TRUE AS v'),
        ('RETURN' || chr(65279) || 'TRUE AS v'),('RETURN' || chr(28) || 'TRUE AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.flag(q);
            RAISE EXCEPTION 'flag accepted %',q;
        EXCEPTION WHEN syntax_error OR SQLSTATE '42000' OR feature_not_supported THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'request accepted %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        IF q IN ('RETURN' || chr(8203) || 'TRUE AS v',
                 'RETURN' || chr(65279) || 'TRUE AS v',
                 'RETURN' || chr(28) || 'TRUE AS v') THEN
            token_state := '00000';
            trace := NULL;
            BEGIN
                trace := pg_temp.whitespace_tokens(q,true);
            EXCEPTION WHEN SQLSTATE '42000' THEN
                token_state := SQLSTATE;
            END;
            cp := ascii(substr(q,7,1));
            INSERT INTO whitespace_evidence VALUES
                (cp,q,'rejected',NULL,token_state,trace,
                 current_setting('server_version_num')::integer,unicode_version());
        END IF;
    END LOOP;
END $token_separation$;
\if :{?whitespace_evidence}
COPY (SELECT * FROM whitespace_evidence ORDER BY codepoint)
    TO :'whitespace_evidence' WITH CSV HEADER;
\endif
DROP TABLE whitespace_evidence;
DROP FUNCTION pg_temp.whitespace_tokens(text,boolean);

-- §21.3 SR 8, 11–12 and 16. Distinguish ordinary whitespace from a
-- line break using a byte literal whose continuation requires a break.
DO $line_separators$
DECLARE
    line text;
    gap text;
    q text;
    cp integer;
BEGIN
    PERFORM set_config('pg_gql.allow_double_minus_comments', 'on', true);
    FOREACH line IN ARRAY ARRAY[chr(10),chr(13),chr(13)||chr(10)] LOOP
        FOREACH gap IN ARRAY ARRAY[line, '/*' || line || '*/', '/*a*//*' || line || '*//*b*/',
                                     '// note' || line, '-- note' || line] LOOP
            q := 'RETURN' || gap || 'TRUE AS v';
            ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)), q;
            q := 'RETURN X''41''' || gap || '''42'' AS v';
            ASSERT (SELECT v = decode('4142','hex') FROM gql.request(q) AS t(v bytea)), q;
        END LOOP;
    END LOOP;
    FOREACH gap IN ARRAY ARRAY[' ',chr(9),chr(133),chr(8232),chr(8233),'/*x*//*y*/'] LOOP
        ASSERT (SELECT v FROM gql.request('RETURN' || gap || 'TRUE AS v') AS t(v boolean));
        BEGIN
            PERFORM FROM gql.request('RETURN X''41''' || gap || '''42'' AS v') AS t(v bytea);
            RAISE EXCEPTION 'accepted non-newline separator %', gap;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    FOREACH cp IN ARRAY ARRAY[8234,8235,8236,8237,8238,8294,8295,8296,8297] LOOP
        FOREACH gap IN ARRAY ARRAY['/*' || chr(cp) || '*/', '//' || chr(cp) || chr(10),
                                    '--' || chr(cp) || chr(13)] LOOP
            BEGIN
                PERFORM FROM gql.request('RETURN' || gap || 'TRUE AS v') AS t(v boolean);
                RAISE EXCEPTION 'accepted control % in comment', cp;
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
        END LOOP;
    END LOOP;
END $line_separators$;
-- §21.2. Read the decoded value through the public result column. A
-- framed property is required for strings containing an embedded U+0000.
DO $quoted_literals$
DECLARE
    mark text;
    item record;
    cp integer;
    esc text;
    q text;
    bytes bytea;
BEGIN
    FOREACH mark IN ARRAY ARRAY[chr(39),chr(34)] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('',''), ('a' || mark || mark || 'b','a' || mark || 'b'),
            ('/*outer*/ // -- ','/*outer*/ // -- '),
            ($s$\\$s$,chr(92)), ($s$\'$s$,chr(39)), ($s$\"$s$,chr(34)), ($s$\`$s$,chr(96)),
            ('\t',chr(9)), ('\b',chr(8)), ('\n',chr(10)), ('\r',chr(13)), ('\f',chr(12)),
            ('\u00e9','é'), ('\U0000E9','é'), ('\U01F600','😀'),
            ('\u005Cn',chr(92)||'n'), ('\u0041B','AB'), ('\U000041B','AB'),
            ('文\u0301\U010000','文'||chr(769)||chr(65536))
        ) AS src(spelling, decoded) LOOP
            q := 'RETURN ' || mark || item.spelling || mark || ' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
            ASSERT (SELECT convert_to(v,'UTF8')=convert_to(item.decoded,'UTF8')
                    FROM gql.request(q) AS t(v text)),q;
        END LOOP;
        -- GL11 is optional. It disables escapes while retaining doubled delimiters.
        q := 'RETURN @' || mark || '\t\n\u0041' || mark || mark || mark || ' AS v';
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q)) = ARRAY['GL11'],q;
        ASSERT (SELECT v='\t\n\u0041'||mark FROM gql.request(q) AS t(v text)),q;
        -- Every nonzero Cc plus unassigned and directional controls. Escapes
        -- always work. Only White_Space controls can also occur directly.
        FOR cp IN SELECT n FROM generate_series(1,159) AS s(n) WHERE n < 32 OR n >= 127
                  UNION ALL SELECT unnest(ARRAY[888,65535,1114111,8234,8235,8236,8237,8238,
                                                8294,8295,8296,8297]) LOOP
            esc := '\U'||lpad(to_hex(cp),6,'0');
            q := 'RETURN ' || mark || esc || mark || ' AS v';
            ASSERT (SELECT v=chr(cp) FROM gql.request(q) AS t(v text)),cp;
            q := 'RETURN ' || mark || chr(cp) || mark || ' AS v';
            IF cp IN (9,10,11,12,13,133) THEN
                ASSERT (SELECT v=chr(cp) FROM gql.request(q) AS t(v text)),cp;
            ELSE
                BEGIN
                    PERFORM FROM gql.request(q) AS t(v text);
                    RAISE EXCEPTION 'accepted unescaped code point %', cp;
                EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
                END;
            END IF;
        END LOOP;
        q := 'RETURN ' || mark || '\u0000é\U000000\U01F600' || mark || ' AS v';
        SELECT (gql.unpack_property_scalar(v)).utf8 INTO STRICT bytes
            FROM gql.request(q) AS t(v gql.property_scalar);
        ASSERT bytes = decode('00c3a900f09f9880','hex'),q;
        FOREACH esc IN ARRAY ARRAY['\0','\N','\x41','\ t','\'||chr(10)||'n','\/**/t',
            '\u','\uABC','\U00041','\u00G0','\u00 0','\U110000','\UD80000','\uD800',
            '\uDFFF','\U00D800','\uD83D\uDE00','\',mark||' '||mark,mark||'/**/'||mark] LOOP
            q := 'RETURN ' || mark || esc || mark || ' AS v';
            BEGIN
                PERFORM FROM gql.request(q) AS t(v text);
                RAISE EXCEPTION 'accepted malformed quoted string %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
        END LOOP;
    END LOOP;
    ASSERT (SELECT a AND b AND c FROM gql.request($q$
        RETURN '' IS TYPED STRING NOT NULL AS a, "x" IS TYPED STRING NOT NULL AS b,
               'a\u0000b' IS TYPED STRING NOT NULL AS c$q$) AS t(a boolean,b boolean,c boolean));
    -- Decode doubled and escaped delimiters by resolving the same binding.
    FOR q IN VALUES
        ($q$MATCH (`a``b`:L) RETURN `a\`b`.b IS TRUE AS v$q$),
        ($q$MATCH ("a""b":L) RETURN "a\"b".b IS TRUE AS v$q$),
        ($q$MATCH (`a\u0062`:L) RETURN "ab".b IS TRUE AS v$q$),
        ($q$MATCH (@`a\n`:L) RETURN `a\\n`.b IS TRUE AS v$q$),
        ($q$MATCH (x:L) RETURN "x"='x' AS v$q$)
    LOOP
        ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    FOR q IN VALUES ($q$MATCH (`a` `b`) RETURN TRUE AS v$q$),
                    ($q$MATCH (`a`/**/`b`) RETURN TRUE AS v$q$),
                    ($q$MATCH (`a\ t`) RETURN TRUE AS v$q$),
                    ($q$RETURN @ 'x' AS v$q$)
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'accepted malformed quote in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $quoted_literals$;

-- §21.2 SR 21 and 67. UNKNOWN is Boolean. Bare NULL can obtain a
-- contextual type or the implementation's nullable Boolean default.
BEGIN;
DO $truth_literals$
DECLARE
    r record;
    q text;
BEGIN
    q := 'RETURN tRuE AS a, FaLsE AS b, UnKnOwN AS c, NuLl AS d,
                 (NULL) AS e, COALESCE(NULL,NULL) AS f, NULLIF(NULL,1) AS g,
                 CASE WHEN TRUE THEN (NULL) ELSE NULL END AS h, MIN(NULL) AS i, MAX(NULL) AS j';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    SELECT * INTO STRICT r FROM gql.request(q) AS t(a boolean,b boolean,c boolean,d boolean,e boolean,
        f boolean,g boolean,h boolean,i boolean,j boolean);
    ASSERT r.a AND NOT r.b AND ROW(r.c,r.d,r.e,r.f,r.g,r.h,r.i,r.j) IS NULL;
    q := $q$RETURN CASE WHEN TRUE THEN NULL ELSE 'text' END AS s,
                   NULL||'text' AS t, 1+NULL AS i, NULL+1e0 AS f,
                   CASE WHEN FALSE THEN 1e0 ELSE NULL END AS f2,
                   COALESCE(NULL,TRUE) AS b, NULL=42 AS e, UNKNOWN IS UNKNOWN AS u$q$;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    SELECT * INTO STRICT r FROM gql.request(q) AS t(s text,t text,i numeric,f float8,
                                                   f2 float8,b boolean,e boolean,u boolean);
    ASSERT ROW(r.s,r.t,r.i,r.f,r.f2,r.e) IS NULL AND r.b AND r.u;
    -- Optional writes must use the same Boolean literal as projections.
    PERFORM gql.request('INSERT (:TruthLiteral {k: UNKNOWN})');
    ASSERT (SELECT v FROM gql.request('MATCH (a:TruthLiteral) RETURN a.k IS UNKNOWN AS v') AS t(v boolean));
    PERFORM gql.request('MATCH (a:TruthLiteral) SET a.k=TRUE');
    ASSERT (SELECT v FROM gql.request('MATCH (a:TruthLiteral) RETURN a.k IS TRUE AS v') AS t(v boolean));
    PERFORM gql.request('MATCH (a:TruthLiteral) SET a.k=UNKNOWN');
    ASSERT (SELECT v FROM gql.request('MATCH (a:TruthLiteral) RETURN a.k IS NULL AS v') AS t(v boolean));
    FOREACH q IN ARRAY ARRAY['RETURN UNKNOWN+1 AS v','INSERT (:TruthLiteral {k: UNKNOWN+1})',
                             'MATCH (a:TruthLiteral) SET a.k=UNKNOWN+1'] LOOP
        BEGIN
            IF starts_with(q,'RETURN') THEN
                PERFORM FROM gql.request(q) AS t(v numeric);
            ELSE
                PERFORM gql.request(q);
            END IF;
            RAISE EXCEPTION 'accepted arithmetic on UNKNOWN in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $truth_literals$;
ROLLBACK;

-- §21.2 SR 67. An unresolved result defaults only at the projection
-- boundary. In particular, the generated NULL in a CASE arm can still
-- inherit the type from the other result. Check actual SQL carriers.
DO $contextual_nulls$
DECLARE
    item text;
    q text;
    r record;
BEGIN
    FOREACH item IN ARRAY ARRAY['NULL','(NULL)','COALESCE(NULL,NULL)',
        'CASE WHEN TRUE THEN (NULL) END','CASE 1 WHEN 1 THEN (NULL) END','NULLIF(NULL,1)'] LOOP
        q := format($q$RETURN %1$s AS a, COALESCE(%1$s,7) AS b,
            CASE WHEN TRUE THEN %1$s ELSE 7 END AS c, %1$s||'s' AS d,
            CASE WHEN FALSE THEN 's' ELSE %1$s END AS e,
            COALESCE(%1$s,7e0) AS f, NULLIF(7,%1$s) AS g,
            %1$s=TRUE AS h, %1$s=7 AS i, %1$s='s' AS j,
            %1$s IS UNKNOWN AS k, COALESCE(%1$s,'text') AS l$q$,item);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        SELECT * INTO STRICT r FROM gql.request(q) t(a boolean,b numeric,c numeric,d text,
            e text,f float8,g numeric,h boolean,i boolean,j boolean,k boolean,l text);
        ASSERT ROW(r.a,r.c,r.d,r.e,r.h,r.i,r.j) IS NULL AND r.b=7 AND r.f=7
            AND r.g=7 AND r.k AND r.l='text',item;
    END LOOP;
    q := $q$RETURN COUNT(NULL) AS a,MIN(NULL) AS b,MAX(COALESCE(NULL,NULL)) AS c,
        SUM(CASE WHEN TRUE THEN NULL ELSE 1 END) AS d,
        AVG(CASE WHEN TRUE THEN NULL ELSE 1e0 END) AS e,
        MIN(CASE WHEN FALSE THEN 's' END) AS f,MAX(NULLIF(1,1)) AS g$q$;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    SELECT * INTO STRICT r FROM gql.request(q) t(a bigint,b boolean,c boolean,d numeric,
        e float8,f text,g numeric);
    ASSERT r.a=0 AND ROW(r.b,r.c,r.d,r.e,r.f,r.g) IS NULL;
    q := 'MATCH (n) RETURN CASE WHEN TRUE THEN NULL ELSE n END AS a,
             COALESCE(NULL,n)=n AS b, n=NULL AS c, NULL=n AS d';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT (SELECT count(*)>0 AND bool_and(a IS NULL AND b AND c IS NULL AND d IS NULL)
            FROM gql.request(q) t(a gql.typed_node_value,b boolean,c boolean,d boolean));
END $contextual_nulls$;

-- §21.2 SR 67. Compare the planned NULL operand's declared type
-- separately from the comparison's UNKNOWN value and Boolean carrier.
CREATE FUNCTION pg_temp.check_comparison_null_sites(text,text,text,integer) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_comparison_null_sites' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.null_site(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_null_site' LANGUAGE C STRICT;
BEGIN;
-- §20.7 GR 2 and §20.8 GR 4 a. These final unions contain a
-- decimal component covering the selected integer, even when the
-- contributed FLOAT64 comes from an unselected static sibling.
DO $open_numeric_partition$
DECLARE
    prefix text;
    arm text;
    sample record;
    q text;
    got bytea[];
    wide constant bytea := gql.property_scalar_send(gql.pack_exact_scalar(9007199254740993));
    scaled constant bytea := gql.property_scalar_send(gql.pack_exact_scalar(round(1::numeric,1000)));
BEGIN
    PERFORM gql.request('CREATE GRAPH numeric_partition ANY');
    PERFORM gql.request('USE numeric_partition INSERT (:H)-[:R]->(:N {x:7})');
    FOREACH prefix IN ARRAY ARRAY[
        'MATCH (h:H) OPTIONAL MATCH (h)-[:R]->(n:N) ',
        'MATCH (h:H) OPTIONAL MATCH (h)-[:S]->(n:N) ',
        'MATCH (h:Absent) OPTIONAL MATCH (h)-[:R]->(n:N) '
    ] LOOP
        FOREACH arm IN ARRAY ARRAY['n.x','COALESCE(n.x,n.x)','COALESCE(n.x,NULL)',
            'NULLIF(n.x,NULL)','CASE WHEN TRUE THEN n.x END','COALESCE(NULL,CASE WHEN TRUE THEN n.x END)','n.x+0']
        LOOP
            FOR sample IN SELECT * FROM (VALUES
                ('CASE WHEN TRUE THEN 9007199254740993 WHEN FALSE THEN 1e0 ELSE @ END',wide),
                ('CASE 1 WHEN 1 THEN 9007199254740993 WHEN 0 THEN 1e0 ELSE @ END',wide),
                ('CASE WHEN FALSE THEN @ WHEN FALSE THEN 1e0 ELSE 9007199254740993 END',wide),
                ('CASE WHEN TRUE THEN 1 WHEN FALSE THEN 1/2 ELSE @ END',scaled),
                ('CASE WHEN TRUE THEN 9007199254740993 '||repeat('WHEN FALSE THEN 1e0 ',260)||'ELSE @ END',wide)
            ) AS forms(body,wanted) LOOP
                q := 'USE numeric_partition '||prefix||'RETURN '||replace(sample.body,'@',arm)||' AS v';
                IF arm<>'n.x+0' AND sample.wanted=wide THEN
                    ASSERT pg_temp.null_site(q,'IV011',true),q;
                END IF;
                SELECT ARRAY(SELECT gql.property_scalar_send(v) FROM gql.request(q) t(v gql.property_scalar)) INTO got;
                ASSERT got=CASE WHEN prefix LIKE 'MATCH (h:Absent)%' THEN ARRAY[]::bytea[]
                                ELSE ARRAY[sample.wanted] END,q;
            END LOOP;
        END LOOP;
    END LOOP;
END $open_numeric_partition$;

-- §§20.7 SR 1 d, 5 and 22.18 SR 7–9. The outer choice sees
-- each child's normalized declaration, before flattening its own union.
DO $nested_property_choices$
DECLARE
    src text;
    sample record;
    form text;
    q text;
    pos int;
    child int;
    expected text[];
    observed text[];
    got bytea[];
    one constant bytea := gql.property_scalar_send(gql.pack_exact_scalar(1));
    seven constant bytea := gql.property_scalar_send(gql.pack_exact_scalar(7));
BEGIN
    PERFORM gql.request('CREATE GRAPH nested_props ANY');
    PERFORM gql.request('USE nested_props INSERT (:H)-[:R]->(:N {x:7})');
    PERFORM gql.execute_ddl('CREATE GRAPH nested_legacy ANY');
    FOREACH src IN ARRAY ARRAY[
        '/* 蟻 */ MATCH (h:H) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN ',
        'MATCH (h:H) OPTIONAL MATCH (h)-[:S]->(n:N) RETURN ',
        'MATCH (h:Absent) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN '
    ] LOOP
        pos := length(src)+1;
        FOR sample IN SELECT * FROM (VALUES
            ('COALESCE(n.x,1)',true,one),
            ('COALESCE(n.x,"z")',false,gql.property_scalar_send(gql.pack_property_scalar(convert_to('z','UTF8')))),
            ('COALESCE(n.x,1,1e0)',false,gql.property_scalar_send(gql.pack_property_scalar(1::float8))),
            ('COALESCE(1,n.x,1e0)',true,one),
            ('CASE WHEN TRUE THEN n.x WHEN FALSE THEN 1 ELSE 1e0 END',false,NULL),
            ('CASE 1 WHEN 1 THEN (n).x ELSE -2 END',true,NULL)
        ) AS t(body,extra,fallback) LOOP
            FOREACH form IN ARRAY ARRAY[
                'CASE WHEN TRUE THEN n.x ELSE @ END','CASE WHEN FALSE THEN @ ELSE n.x END',
                'CASE 1 WHEN 1 THEN n.x ELSE @ END','CASE 1 WHEN 0 THEN @ ELSE n.x END',
                'COALESCE(n.x,@)','COALESCE(@,n.x)'
            ] LOOP
                child := pos+strpos(form,'@')-1;
                q := src||replace(form,'@',sample.body)||' AS v';
                expected := ARRAY['GV65@'||pos];
                IF sample.extra THEN expected := expected||ARRAY['GV67@'||pos]; END IF;
                expected := expected||ARRAY['GV65@'||child,'GV67@'||child];
                observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_props')
                                  ORDER BY character_position,feature_id);
                ASSERT observed=expected,format('%s expected %s got %s',q,expected,observed);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'nested_legacy')
                                   WHERE feature_id='GV67' AND character_position=pos),q;
                q := 'USE nested_props '||q;
                ASSERT pg_temp.null_site(q,CASE WHEN sample.extra THEN 'IV011 | DECIMAL(131072,0)'
                                                ELSE 'IV011' END,true),q;
                SELECT ARRAY(SELECT gql.property_scalar_send(v) FROM gql.request(q) t(v gql.property_scalar)) INTO got;
                IF src LIKE 'MATCH (h:Absent)%' THEN
                    ASSERT cardinality(got)=0,q;
                ELSIF form LIKE 'CASE%' AND src LIKE '%[:S]%' THEN
                    ASSERT got=ARRAY[NULL::bytea],q;
                ELSIF src LIKE '%[:R]%' AND NOT (sample.body LIKE 'COALESCE(1,%' AND form='COALESCE(@,n.x)') THEN
                    ASSERT got=ARRAY[seven],q;
                ELSE
                    ASSERT got=ARRAY[sample.fallback],q;
                END IF;
            END LOOP;
        END LOOP;
        -- Two children can have the same number of members and
        -- different scales, or different values and the same declaration.
        FOR sample IN SELECT * FROM (VALUES
            ('COALESCE(n.x,2)',false),
            ('COALESCE(n.x,1.0)',true),
            ('COALESCE(n.x,"z")',true),
            ('CASE NULL WHEN IS NULL THEN n.x ELSE 3 END',false),
            ('CASE NULL WHEN IS NULL THEN n.x ELSE 3.0 END',true)
        ) AS t(body,extra) LOOP
            q := src||'CASE WHEN TRUE THEN COALESCE(n.x,1) ELSE '||sample.body||' END AS v';
            child := strpos(q,'COALESCE');
            expected := ARRAY['GV65@'||pos];
            IF sample.extra THEN expected := expected||ARRAY['GV67@'||pos]; END IF;
            expected := expected||ARRAY['GV65@'||child,'GV67@'||child];
            child := strpos(q,' ELSE ')+6;
            expected := expected||ARRAY['GV65@'||child,'GV67@'||child];
            IF strpos(sample.body,'.0')>0 THEN
                expected := expected||ARRAY['GL04@'||(strpos(q,'.0')-1)];
            END IF;
            observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_props')
                              ORDER BY character_position,feature_id);
            ASSERT observed=expected,format('%s expected %s got %s',q,expected,observed);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'nested_legacy')
                               WHERE feature_id='GV67' AND character_position=pos),q;
            q := 'USE nested_props '||q;
            ASSERT pg_temp.null_site(q,CASE WHEN strpos(sample.body,'.0')>0
                THEN 'IV011 | DECIMAL(131072,0) | DECIMAL(131073,1)' ELSE 'IV011 | DECIMAL(131072,0)' END,true),q;
            SELECT ARRAY(SELECT gql.property_scalar_send(v) FROM gql.request(q) t(v gql.property_scalar)) INTO got;
            ASSERT got=CASE WHEN src LIKE 'MATCH (h:Absent)%' THEN ARRAY[]::bytea[]
                            ELSE ARRAY[CASE WHEN src LIKE '%[:S]%' THEN one ELSE seven END] END,q;
        END LOOP;
        -- Do not combine across an unresolved COALESCE argument.
        FOREACH form IN ARRAY ARRAY['COALESCE(n.x,$p,COALESCE(n.x,1))','COALESCE($p,n.x,COALESCE(n.x,1))'] LOOP
            q := src||form||' AS v';
            ASSERT EXISTS (SELECT FROM gql.flag(q,'nested_props')
                           WHERE feature_id='GV67' AND character_position=pos)=(form LIKE 'COALESCE($p,%'),q;
        END LOOP;
    END LOOP;
END $nested_property_choices$;

-- §§20.7, 20.21 and 22.18–19. A computed fallback can contribute
-- a new exact scale to IV011, or be absorbed as FLOAT64. Compare
-- the outer diagnostics with the actual heading even on empty input.
DO $computed_property_choices$
DECLARE
    src text;
    form text;
    sample record;
    paired boolean;
    q text;
    pos int;
    n int;
    child int;
    expected text[];
    observed text[];
    got bytea[];
    one constant bytea := gql.property_scalar_send(gql.pack_exact_scalar(1));
    approx constant bytea := gql.property_scalar_send(gql.pack_property_scalar(1::float8));
    seven constant bytea := gql.property_scalar_send(gql.pack_exact_scalar(7));
BEGIN
    FOREACH src IN ARRAY ARRAY[
        'MATCH (h:H) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN ',
        'MATCH (h:H) OPTIONAL MATCH (h)-[:S]->(n:N) RETURN ',
        'MATCH (h:Absent) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN '
    ] LOOP
        pos := length(src)+1;
        FOREACH form IN ARRAY ARRAY[
            'CASE WHEN TRUE THEN n.x ELSE @ END','CASE 1 WHEN 0 THEN @ ELSE n.x END',
            'COALESCE(n.x,@)','COALESCE(@,n.x)',
            'CASE WHEN TRUE THEN COALESCE(n.x,1) ELSE @ END'
        ] LOOP
            paired := strpos(form,'COALESCE(n.x,1)')>0;
            child := pos+strpos(form,'@')-1;
            -- Compare with IV011 in the first four forms and with
            -- IV011 plus scale zero in the last. The last form never
            -- executes NULLIF's comparator or the scale-one expressions.
            FOR sample IN SELECT * FROM (VALUES
                ('1',0),('(1)',0),('+1',0),('-(-1)',0),('1+0',0),('1*1',0),
                ('COALESCE(1,1)',0),('NULLIF(1,2)',0),('CASE WHEN TRUE THEN 1 ELSE 2 END',0),
                ('1e0',NULL),('1+0e0',NULL),('0e0+1',NULL),('1*1e0',NULL),
                ('COALESCE(1,1e0)',NULL),('CASE WHEN TRUE THEN 1 ELSE 2e0 END',NULL),
                ('1+0.0',1),('1.0*1',1),('NULLIF(1,1/0)',0),
                ('UPPER("z")',NULL),('"z"||""',NULL),('1=1',NULL)
            ) AS t(arg,scale) WHERE paired OR
                (scale IS DISTINCT FROM 1 AND arg NOT IN ('NULLIF(1,1/0)','UPPER("z")','"z"||""','1=1'))
            UNION ALL
            -- A resolved NULL-only choice is neutral. It must not
            -- hide a typed sibling or supply its own material type.
            SELECT replace(wrapper,'%',arm),scale
            FROM (VALUES ('NULL'),('(NULL)'),('NULLIF(NULL,1e0)'),('NULLIF(NULL,TRUE)'),
                         ('COALESCE(NULL,NULL)'),('CASE WHEN TRUE THEN (NULL) END'),
                         ('CASE 0 WHEN 1 THEN (NULL) ELSE NULL END'),('NULLIF(1,1)')) a(arm)
            CROSS JOIN (VALUES ('COALESCE(%,1)',0),('CASE WHEN TRUE THEN % ELSE 1 END',0),
                               ('COALESCE(%,1e0)',NULL),('COALESCE(%,1)+1',0)) b(wrapper,scale)
            WHERE paired OR form='CASE WHEN TRUE THEN n.x ELSE @ END' LOOP
                q := src||replace(form,'@','COALESCE(n.x,'||sample.arg||')')||' AS v';
                expected := ARRAY['GV65@'||pos];
                IF sample.scale IS DISTINCT FROM (CASE WHEN paired THEN 0 END) THEN
                    expected := expected||ARRAY['GV67@'||pos];
                END IF;
                IF paired THEN
                    expected := expected||ARRAY['GV65@'||strpos(q,'COALESCE'),'GV67@'||strpos(q,'COALESCE')];
                END IF;
                expected := expected||ARRAY['GV65@'||child,'GV67@'||child];
                IF sample.scale=1 THEN
                    expected := expected||ARRAY['GL04@'||(strpos(q,'.0')-1)];
                END IF;
                observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_props')
                                  ORDER BY character_position,feature_id);
                ASSERT observed=expected,format('%s expected %s got %s',q,expected,observed);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'nested_legacy')
                                   WHERE feature_id='GV67' AND character_position=pos),q;
                q := 'USE nested_props '||q;
                ASSERT pg_temp.null_site(q,CASE
                    WHEN sample.scale=1 THEN 'IV011 | DECIMAL(131072,0) | DECIMAL(131073,1)'
                    WHEN paired OR sample.scale=0 THEN 'IV011 | DECIMAL(131072,0)'
                    ELSE 'IV011' END,true),q;
                SELECT ARRAY(SELECT gql.property_scalar_send(v) FROM gql.request(q) t(v gql.property_scalar)) INTO got;
                ASSERT got=CASE WHEN src LIKE 'MATCH (h:Absent)%' THEN ARRAY[]::bytea[]
                                WHEN src LIKE '%[:R]%' THEN ARRAY[seven]
                                WHEN paired THEN ARRAY[one]
                                WHEN form LIKE 'CASE%' THEN ARRAY[NULL::bytea]
                                WHEN sample.scale=0 THEN ARRAY[one]
                                ELSE ARRAY[approx] END,q;
                IF sample.arg='NULLIF(1,1/0)' AND src LIKE '%[:S]%' THEN
                    q := replace(q,'WHEN TRUE','WHEN FALSE');
                    BEGIN
                        PERFORM FROM gql.request(q) t(v gql.property_scalar);
                        RAISE EXCEPTION 'did not evaluate selected comparator in %',q;
                    EXCEPTION WHEN division_by_zero THEN NULL;
                    END;
                END IF;
            END LOOP;
        END LOOP;
        -- Replayed products keep the last quotient's scale. A later
        -- multiplication can increase it. The order family is identical.
        FOREACH n IN ARRAY ARRAY[0,520] LOOP
            FOR sample IN SELECT * FROM (VALUES
                ('1'||repeat('*1',n)||'/1',false),
                ('1'||repeat('+1',n)||'+1/1',false),
                ('1'||repeat('*1',n)||'/1*1.0',true)
            ) AS t(body,extra) LOOP
                q := src||'CASE WHEN TRUE THEN COALESCE(n.x,1/1) ELSE COALESCE(n.x,'||sample.body||') END AS v';
                observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_props')
                                  WHERE feature_id IN ('GV65','GV67') ORDER BY character_position,feature_id);
                child := strpos(q,'COALESCE');
                expected := ARRAY['GV65@'||pos];
                IF sample.extra THEN expected := expected||ARRAY['GV67@'||pos]; END IF;
                expected := expected||ARRAY['GV65@'||child,'GV67@'||child];
                child := strpos(q,' ELSE ')+6;
                expected := expected||ARRAY['GV65@'||child,'GV67@'||child];
                ASSERT observed=expected,format('%s expected %s got %s',q,expected,observed);
                ASSERT pg_temp.null_site('USE nested_props '||q,CASE WHEN sample.extra
                    THEN 'IV011 | DECIMAL(132072,1000) | DECIMAL(132073,1001)'
                    ELSE 'IV011 | DECIMAL(132072,1000)' END,true),q;
            END LOOP;
        END LOOP;
        -- Only the middle product has the same exact declaration as
        -- the existing member of IV011. Never materialize the product.
        FOREACH n IN ARRAY ARRAY[16382,16383,16384] LOOP
            q := src||'CASE WHEN TRUE THEN n.x ELSE COALESCE(n.x,1.'||repeat('0',9000)||
                 '*1.'||repeat('0',n-9000)||') END AS v';
            ASSERT EXISTS (SELECT FROM gql.flag(q,'nested_props')
                           WHERE feature_id='GV67' AND character_position=pos)=(n<>16383),n;
            ASSERT pg_temp.null_site('USE nested_props '||q,CASE WHEN n=16383 THEN 'IV011'
                ELSE format('IV011 | DECIMAL(%s,%s)',131072+n,n) END,true),n;
        END LOOP;
    END LOOP;
END $computed_property_choices$;

-- §§20.7 SR 5, 20.21 SR 1 and 22.18 SR 7–9. Observe each child
-- before combining it. A NULL result does not erase its exact scale.
DO $property_arithmetic_choices$
DECLARE
    src text;
    sample record;
    paired boolean;
    body text;
    q text;
    pos int;
    child int;
    expected text[];
    observed text[];
    got bytea[];
    one constant bytea := gql.property_scalar_send(gql.pack_exact_scalar(1));
    seven constant bytea := gql.property_scalar_send(gql.pack_exact_scalar(7));
    d0 constant text := 'IV011 | DECIMAL(131072,0)';
    d1000 constant text := 'IV011 | DECIMAL(132072,1000)';
BEGIN
    PERFORM gql.request('CREATE GRAPH arith_closed { (:N {x INT32}) }');
    FOREACH src IN ARRAY ARRAY[
        '/* 数 */ MATCH (h:H) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN ',
        'MATCH (h:H) OPTIONAL MATCH (h)-[:S]->(n:N) RETURN ',
        'MATCH (h:Absent) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN '
    ] LOOP
        pos := length(src)+1;
        FOR sample IN SELECT * FROM (VALUES
            ('1+NULL',d0),('(NULL)+1',d0),('-(1+NULL)',d0),('NULL-1',d0),
            ('1*COALESCE(NULL,NULL)',d0),('NULLIF(NULL,1e0)+1',d0),
            ('1+CAST(NULL AS INT32)',d0),('CASE WHEN TRUE THEN 1+NULL END',d0),
            ('1'||repeat('+NULLIF(NULL,1)',128),d0),
            ('1'||repeat('*COALESCE(NULL,NULL)',128),d0),
            ('1/NULL',d1000),('NULL/1',d1000),('1e0+NULL','IV011'),
            ('n.x+0','IV011'),('0+n.x','IV011'),('(n.x)+0','IV011'),('0+(n).x','IV011'),
            ('n.x-n.x','IV011'),('n.x*1','IV011'),('n.x+1e0','IV011'),('1e0-n.x','IV011'),
            ('-(n.x+0)','IV011'),('n.x+1+0','IV011'),('(n.x+1e0)+0','IV011'),
            ('n.x+NULL','IV011'),('(NULL) - n.x','IV011'),('n.x * +NULL','IV011'),
            ('NULLIF(NULL,1e0)+n.x','IV011'),('n.x+COALESCE(NULL,NULL)','IV011'),
            ('n.x/NULL',d1000),('NULLIF(-NULL,1e0)/n.x',d1000),('n.x/(NULL+NULL)',d1000),
            ('n.x / CASE WHEN TRUE THEN -NULL END',d1000),('n.x'||repeat('/NULL',255),d1000),
            ('n.x / CASE WHEN TRUE THEN -NULL ELSE 1 END',d1000),
            ('n.x / CASE WHEN TRUE THEN -NULL ELSE 1e0 END','IV011'),
            ('CASE 0 WHEN 1 THEN 1 ELSE NULL/NULL END / n.x',d1000),
            ('CASE 0 WHEN 1 THEN 1e0 ELSE NULL/NULL END / n.x','IV011'),
            ('n.x/1',d1000),('1/n.x',d1000),('1/n.x+1',d1000),('n.x/1*1',d1000)
        ) AS t(arg,domain) LOOP
            body := 'COALESCE(n.x,'||sample.arg||')';
            ASSERT pg_temp.null_site('USE nested_props '||src||body||' AS v',sample.domain,true),sample.arg;
            FOREACH paired IN ARRAY ARRAY[false,true] LOOP
                q := src||CASE WHEN paired THEN 'CASE 1 WHEN 1 THEN COALESCE(n.x,1)'
                               ELSE 'CASE WHEN TRUE THEN n.x' END||' ELSE '||body||' END AS v';
                child := strpos(q,' ELSE ')+6;
                expected := ARRAY['GV65@'||pos];
                IF sample.domain<>(CASE WHEN paired THEN d0 ELSE 'IV011' END) THEN
                    expected := expected||ARRAY['GV67@'||pos];
                END IF;
                IF paired THEN
                    expected := expected||ARRAY['GV65@'||strpos(q,'COALESCE'),'GV67@'||strpos(q,'COALESCE')];
                END IF;
                expected := expected||ARRAY['GV65@'||child,'GV67@'||child];
                observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_props')
                                  WHERE feature_id IN ('GV65','GV67') ORDER BY character_position,feature_id);
                ASSERT observed=expected,format('%s expected %s got %s',q,expected,observed);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id IN ('GV65','GV67')),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'arith_closed') WHERE feature_id IN ('GV65','GV67')),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'nested_legacy')
                                   WHERE feature_id='GV67' AND character_position=pos),q;
                q := 'USE nested_props '||q;
                ASSERT pg_temp.null_site(q,CASE WHEN NOT paired THEN sample.domain
                    WHEN sample.domain=d1000 THEN 'IV011 | DECIMAL(131072,0) | DECIMAL(132072,1000)'
                    ELSE d0 END,true),q;
                SELECT ARRAY(SELECT gql.property_scalar_send(v) FROM gql.request(q) t(v gql.property_scalar)) INTO got;
                ASSERT got=CASE WHEN src LIKE 'MATCH (h:Absent)%' THEN ARRAY[]::bytea[]
                                WHEN src LIKE '%[:R]%' THEN ARRAY[seven]
                                WHEN paired THEN ARRAY[one] ELSE ARRAY[NULL::bytea] END,q;
            END LOOP;
        END LOOP;
        -- A numeric arm can be the only source of a dynamic type.
        -- Do not introduce Boolean or string alternatives from n.x.
        FOR sample IN SELECT * FROM (VALUES
            ('n.x+0','DECIMAL(147455,16383) | FLOAT64','DECIMAL(131072,0) | DECIMAL(147455,16383) | FLOAT64'),
            ('n.x/1','DECIMAL(132072,1000) | FLOAT64','DECIMAL(131072,0) | DECIMAL(132072,1000) | FLOAT64')
        ) AS t(arg,domain,combined) LOOP
            ASSERT pg_temp.null_site('USE nested_props '||src||sample.arg||' AS v',sample.domain,true),sample.arg;
            q := src||'CASE WHEN TRUE THEN 1 ELSE '||sample.arg||' END AS v';
            observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_props')
                              ORDER BY character_position,feature_id);
            ASSERT observed=ARRAY['GV65@'||pos,'GV67@'||pos],q;
            ASSERT pg_temp.null_site('USE nested_props '||q,sample.combined,true),q;
        END LOOP;
    END LOOP;
END $property_arithmetic_choices$;

-- §§20.7 SR 1, 5 and 22.18 SR 2, 7–9. A NULL-only operand does
-- not erase the arithmetic alternatives or add its comparator's type.
DO $open_null_arithmetic$
DECLARE
    src text;
    sample record;
    form text;
    q text;
    pos int;
    n int;
    expected text[];
    observed text[];
    general constant text := 'DECIMAL(147455,16383) | FLOAT64';
    quotient constant text := 'DECIMAL(132072,1000) | FLOAT64';
BEGIN
    FOREACH src IN ARRAY ARRAY[
        '/* 数 */ MATCH (h:H) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN ',
        'MATCH (h:H) OPTIONAL MATCH (h)-[:S]->(n:N) RETURN ',
        'MATCH (h:Absent) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN '
    ] LOOP
        pos := length(src)+1;
        FOR sample IN SELECT * FROM (VALUES
            ('n.x+NULL',general),('(NULL) - n.x',general),('n.x * -NULL',general),
            ('NULLIF(NULL,1e0)/n.x',quotient),('n.x/COALESCE(NULL,NULL)',quotient),
            ('n.x+(NULL*NULL)',general),('n.x/(NULL/NULL)',quotient),
            ('n.x + CASE WHEN TRUE THEN -NULL END',general),
            ('CASE 1 WHEN 1 THEN +(NULL) END / n.x',quotient),
            ('n.x*NULLIF(-NULL,1e0)',general),('n.x/CAST(NULL AS INT32)',quotient)
        ) AS t(arg,domain) LOOP
            ASSERT pg_temp.null_site('USE nested_props '||src||sample.arg||' AS v',sample.domain,true),sample.arg;
            FOREACH form IN ARRAY ARRAY['CASE WHEN TRUE THEN %s ELSE NULL END','COALESCE(%s,NULL)',
                                        'COALESCE(n.x+1,%s)','COALESCE(n.x/1,%s)'] LOOP
                q := src||format(form,sample.arg)||' AS v';
                expected := ARRAY['GV65@'||pos];
                IF (form='COALESCE(n.x+1,%s)' AND sample.domain<>general) OR
                   (form='COALESCE(n.x/1,%s)' AND sample.domain<>quotient) THEN
                    expected := expected||ARRAY['GV67@'||pos];
                END IF;
                observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_props')
                                  WHERE feature_id IN ('GV65','GV67') ORDER BY character_position,feature_id);
                ASSERT observed=expected,format('%s expected %s got %s',q,expected,observed);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id IN ('GV65','GV67')),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'arith_closed') WHERE feature_id IN ('GV65','GV67')),q;
                ASSERT pg_temp.null_site('USE nested_props '||q,CASE WHEN cardinality(expected)=1 THEN sample.domain
                    ELSE 'DECIMAL(132072,1000) | DECIMAL(147455,16383) | FLOAT64' END,true),q;
                IF form NOT LIKE 'COALESCE(n.x%' THEN
                    ASSERT (SELECT count(*)=CASE WHEN src LIKE 'MATCH (h:Absent)%' THEN 0 ELSE 1 END
                            AND count(v)=0 FROM gql.request('USE nested_props '||q) t(v gql.property_scalar)),q;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
    -- The exact alternative follows the last division in source order
    -- and each subsequent factor, even when the operator list is replayed.
    src := 'MATCH (n:N) RETURN ';
    FOREACH n IN ARRAY ARRAY[254,255,256,520] LOOP
        FOR sample IN SELECT * FROM (VALUES
            ('n.x'||repeat('/NULL',n),quotient),
            ('n.x'||repeat('/2',n),quotient),
            ('n.x'||repeat('*NULL',n)||'/2',quotient),
            ('n.x'||repeat('/NULL',n)||'*1',quotient),
            ('(n.x'||repeat('/NULL',n)||')*1.0','DECIMAL(132073,1001) | FLOAT64'),
            ('n.x'||repeat('/NULL',n)||'*n.x',general)
        ) AS t(arg,domain) LOOP
            q := src||sample.arg||' AS v';
            ASSERT pg_temp.null_site('USE nested_props '||q,sample.domain,true),q;
            q := src||'CASE WHEN TRUE THEN n.x/1 ELSE '||sample.arg||' END AS v';
            observed := ARRAY(SELECT feature_id FROM gql.flag(q,'nested_props')
                              WHERE feature_id IN ('GV65','GV67') ORDER BY feature_id);
            ASSERT observed=CASE WHEN sample.domain=quotient THEN ARRAY['GV65'] ELSE ARRAY['GV65','GV67'] END,q;
        END LOOP;
    END LOOP;
END $open_null_arithmetic$;

-- In the character fixtures only these written subexpressions combine
-- n.word. NULLIF has no static result arm. NULLIF(2,2) is unrelated.
CREATE FUNCTION pg_temp.word_choice_flags(q text) RETURNS jsonb LANGUAGE sql AS $$
    SELECT coalesce(jsonb_agg(jsonb_build_array(feature,p)),'[]')
    FROM (SELECT regexp_instr(q,'CASE (TRUE )?WHEN TRUE THEN n[.]word|COALESCE[(]n[.]word|NULLIF[(]n[.]word',1,i) p
          FROM generate_series(1,4) s(i)) positions
    CROSS JOIN (VALUES ('GV65'),('GV67')) ids(feature)
    WHERE p>0 AND (feature='GV65' OR substr(q,p,6)<>'NULLIF')
$$;
DO $comparison_null_sites$
DECLARE
    fixture record;
    pattern text;
    q text;
    wanted jsonb;
    nrows integer;
    nnull integer;
    headings integer[];
BEGIN
    PERFORM gql.request('CREATE GRAPH comparison_null_open ANY');
    PERFORM gql.request($gql$CREATE GRAPH comparison_null_closed {
        (:Probe {word STRING(12), flag BOOL, amount INT32}),
        (:OtherProbe {word STRING(12), flag BOOL, amount INT32, other BOOL})
    }$gql$);
    PERFORM gql.request($gql$USE comparison_null_open INSERT (:Probe {word:'ant',flag:TRUE,amount:3})$gql$);
    PERFORM gql.request($gql$USE comparison_null_closed INSERT (:Probe {word:'ant',flag:TRUE,amount:3})$gql$);
    -- Neither an omitted ELSE nor the comparison in NULLIF
    -- supplies a result type under the sign. Compare a numeric peer.
    FOR fixture IN SELECT * FROM (VALUES
        ('-(CASE WHEN TRUE THEN (NULL) END)'), ('-(NULLIF((NULL),17))')
    ) cases(expr) LOOP
        FOREACH pattern IN ARRAY ARRAY['Probe','AbsentProbe'] LOOP
            q := format('USE comparison_null_open MATCH (n:%s) RETURN (NULL) = %s AS v',pattern,fixture.expr);
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted a sign without a numeric declaration: %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM='GQL arithmetic requires numeric operands',q;
            END;
            q := format('USE comparison_null_open MATCH (n:%s) RETURN 1 = %s AS v',pattern,fixture.expr);
            ASSERT (SELECT count(*)=CASE WHEN pattern='Probe' THEN 1 ELSE 0 END AND count(v)=0
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    FOR fixture IN SELECT * FROM (VALUES
        ('comparison_null_open','n.word = NULL','IV011',1),
        ('comparison_null_open','(NULL) < n.word','IV011',1),
        ('comparison_null_open','n.word <> (NULL)','IV011',1),
        ('comparison_null_open','(COALESCE(n,n)).word = NULL','IV011',1),
        ('comparison_null_closed','n.word = NULL','STRING(12)',1),
        ('comparison_null_closed','(NULL) < n.word','STRING(12)',1),
        ('comparison_null_closed','n.flag = (NULL)','BOOLEAN',1),
        ('comparison_null_open','NULL = (NULL)','BOOLEAN',2),
        ('comparison_null_open','n.word = UNKNOWN','UNKNOWN',1),
        ('comparison_null_open','n.word = CAST(NULL AS STRING(12))','CAST STRING(12)',1),
        ('comparison_null_open','TRUE = (NULL)','BOOLEAN',1),
        ('comparison_null_open','NULL <> FALSE','BOOLEAN',1),
        ('comparison_null_open','NULL = COALESCE(NULL,NULL)','BOOLEAN',1),
        ('comparison_null_open','NULLIF(NULL,1e0) <> (NULL)','BOOLEAN',1),
        ('comparison_null_open','(NULL) <= CASE WHEN TRUE THEN (NULL) END','BOOLEAN',1),
        ('comparison_null_open','(NULL) = UNKNOWN','BOOLEAN',2),
        ('comparison_null_open',$q$'ant' = NULL$q$,'STRING',1),
        ('comparison_null_open',$q$(NULL) < 'ant'$q$,'STRING',1),
        ('comparison_null_open','(NULL) = 17','DECIMAL(131072,0)',1),
        ('comparison_null_open','2147483648 < (NULL)','DECIMAL(131072,0)',1),
        ('comparison_null_open','(NULL) = 1e0','FLOAT64',1),
        ('comparison_null_open','(NULL) = -(17)','DECIMAL(131072,0)',1),
        ('comparison_null_open','+(-(-0.2500)) = NULL','DECIMAL(131076,4)',1),
        ('comparison_null_open','(NULL) = -(1e0)','FLOAT64',1),
        ('comparison_null_open','+(CAST(NULL AS INT8)) = (NULL)','INT8',1),
        ('comparison_null_open','(NULL) = -(CAST(NULL AS DECIMAL(9,4)))','DECIMAL(9,4)',1),
        ('comparison_null_open','(NULL) = -(1 + 1)','DECIMAL(131072,0)',1),
        ('comparison_null_open','(NULL) = 3 - 2','DECIMAL(131072,0)',1),
        ('comparison_null_open','(NULL) = (3 * 2e0)','FLOAT64',1),
        ('comparison_null_open','(NULL) = 1 / 4','DECIMAL(132072,1000)',1),
        ('comparison_null_open','(NULL) = -((8 / 4) + 3)','DECIMAL(132072,1000)',1),
        ('comparison_null_open','(NULL) = CAST(NULL AS DECIMAL(9,4)) * CAST(1 AS DECIMAL(5,2))',
         'DECIMAL(131078,6)',1),
        ('comparison_null_open','(NULL) = n.amount * 1','',0),
        ('comparison_null_open','(NULL) = n.amount / 2','',0),
        ('comparison_null_open','(NULL) = CASE WHEN TRUE THEN UNKNOWN ELSE (NULL) END','BOOLEAN',1),
        ('comparison_null_open','(NULL) = CASE TRUE WHEN FALSE THEN 17 ELSE 19 END','DECIMAL(131072,0)',1),
        ('comparison_null_open','(NULL) = CASE WHEN FALSE THEN 17 ELSE 1e0 END','FLOAT64',1),
        ('comparison_null_open','(NULL) = -(CASE WHEN TRUE THEN 17 ELSE 1e0 END)','FLOAT64',1),
        ('comparison_null_open','(NULL) = (CASE TRUE WHEN FALSE THEN 17 ELSE 19 END) + 1','DECIMAL(131072,0)',1),
        ('comparison_null_open','(NULL) = 3 * COALESCE(NULL,17)','DECIMAL(131072,0)',1),
        ('comparison_null_open','(NULL) = -NULLIF(17,18)','DECIMAL(131072,0)',1),
        ('comparison_null_open','(NULL) = -NULLIF(17,17)','DECIMAL(131072,0)',1),
        ('comparison_null_open','(NULL) = (CASE WHEN TRUE THEN (NULL) END) + 1','DECIMAL(131072,0)',1),
        ('comparison_null_open',$q$COALESCE((NULL),'ant','bat') = NULL$q$,'STRING',1),
        ('comparison_null_open',$q$(NULL) = NULLIF('ant','bat')$q$,'STRING',1),
        ('comparison_null_open',$q$(NULL) = CASE WHEN TRUE THEN CAST(NULL AS STRING(12))
                                               ELSE CAST('ant' AS STRING(12)) END$q$,'STRING(12)',1),
        ('comparison_null_open','(NULL) = CASE WHEN FALSE THEN (NULL) END','BOOLEAN',1),
        ('comparison_null_open','(NULL) = COALESCE((NULL),NULL)','BOOLEAN',1),
        ('comparison_null_open',$q$(NULL) = NULLIF((NULL),'ant')$q$,'BOOLEAN',1),
        ('comparison_null_open','(NULL) = CASE WHEN TRUE THEN n.amount ELSE 17 END','IV011 | DECIMAL(131072,0)',1),
        ('comparison_null_open',$q$COALESCE(n.word,'fallback') = (NULL)$q$,'IV011',1),
        ('comparison_null_open',$q$(NULL) < CASE WHEN FALSE THEN 'fallback' ELSE (n.word) END$q$,'IV011',1),
        ('comparison_null_open','(NULL) = CASE WHEN TRUE THEN n.word END','IV011',1),
        ('comparison_null_open',$q$NULL = CASE TRUE WHEN FALSE THEN n.word ELSE 'fallback' END$q$,'IV011',1),
        ('comparison_null_open','(NULL) = NULLIF(n.word,(NULL))','IV011',1),
        ('comparison_null_closed','(NULL) = NULLIF(n.word,(NULL))','STRING(12)',1),
        ('comparison_null_closed','(NULL) = COALESCE(n.word,CAST(NULL AS STRING(12)))','STRING(12)',1),
        ('comparison_null_open','CAST(NULL AS INT8) = (NULL)','INT8',2),
        ('comparison_null_open','(NULL) = CAST(NULL AS DECIMAL(9,4))','DECIMAL(9,4)',2),
        ('comparison_null_open','CAST(NULL AS STRING(12)) = (NULL)','STRING(12)',2),
        ('comparison_null_open','(NULL) <> (CAST(NULL AS STRING(12)))','STRING(12)',2),
        ('comparison_null_closed','n.other = NULL','',0),
        ('comparison_null_closed','n.missing = NULL','',0)
    ) cases(graph,comparison,declared,checked) LOOP
        FOREACH pattern IN ARRAY ARRAY['Probe','AbsentProbe'] LOOP
            q := format('MATCH (n:%s) RETURN %s AS v',pattern,fixture.comparison);
            ASSERT pg_temp.check_comparison_null_sites(fixture.graph,q,fixture.declared,fixture.checked),q;
            SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
                FROM gql.request('USE '||fixture.graph||' '||q) t(v boolean);
            ASSERT nrows = nnull AND nrows = CASE WHEN pattern='Probe' THEN 1 ELSE 0 END,q;
            q := format('MATCH (n:%s) WHERE %s RETURN TRUE AS v',pattern,fixture.comparison);
            ASSERT pg_temp.check_comparison_null_sites(fixture.graph,q,fixture.declared,fixture.checked),q;
            ASSERT NOT EXISTS (SELECT FROM gql.request('USE '||fixture.graph||' '||q) t(v boolean)),q;
        END LOOP;
    END LOOP;

    -- §§14.11 SR 11 and 20.7 SR 5. The same combined declaration
    -- applies when a choice is published or supplies NULL's context.
    FOR fixture IN SELECT * FROM (VALUES
        ('n.word','IV011',to_jsonb('ant'::text),NULL::jsonb),
        ($q$CASE WHEN TRUE THEN n.word ELSE 'fallback' END$q$,'IV011',to_jsonb('ant'::text),NULL::jsonb),
        ('CASE WHEN TRUE THEN n.word ELSE 17 END','IV011 | DECIMAL(131072,0)',to_jsonb('ant'::text),NULL::jsonb),
        ('CASE TRUE WHEN TRUE THEN n.word ELSE 17 END','IV011 | DECIMAL(131072,0)',to_jsonb('ant'::text),NULL::jsonb),
        ('COALESCE(n.word,17)','IV011 | DECIMAL(131072,0)',to_jsonb('ant'::text),to_jsonb(17)),
        ('COALESCE(n.word,n.flag)','IV011',to_jsonb('ant'::text),NULL::jsonb),
        ('COALESCE(n.flag,n.word,FALSE)','IV011','true'::jsonb,'false'::jsonb),
        ('CASE WHEN NOT n.flag IS NULL THEN n.flag ELSE
                   CASE WHEN NOT n.word IS NULL THEN n.word ELSE FALSE END END',
            'IV011','true'::jsonb,'false'::jsonb),
        ('CASE n.flag WHEN IS NULL THEN n.word ELSE n.flag END','IV011','true'::jsonb,NULL::jsonb),
        ('COALESCE(n.word,n.flag,17)','IV011 | DECIMAL(131072,0)',to_jsonb('ant'::text),to_jsonb(17)),
        ('CASE WHEN NOT n.word IS NULL THEN n.word ELSE
                   CASE WHEN NOT n.flag IS NULL THEN n.flag ELSE 17 END END',
            'IV011 | DECIMAL(131072,0)',to_jsonb('ant'::text),to_jsonb(17)),
        ('COALESCE(17,n.word,n.flag)','IV011 | DECIMAL(131072,0)',to_jsonb(17),to_jsonb(17)),
        ('COALESCE(17,n.word)','IV011 | DECIMAL(131072,0)',to_jsonb(17),to_jsonb(17))
    ) cases(expression,declared,material,padded) LOOP
        FOREACH pattern IN ARRAY ARRAY['MATCH (n:Probe)','MATCH (n:AbsentProbe)','OPTIONAL MATCH (n:AbsentProbe)'] LOOP
            q := format('USE comparison_null_open %s RETURN %s AS v',pattern,fixture.expression);
            ASSERT pg_temp.null_site(q,fixture.declared,true),q;
            wanted := CASE WHEN pattern='MATCH (n:Probe)' THEN fixture.material ELSE fixture.padded END;
            ASSERT (SELECT count(*) = CASE WHEN pattern='MATCH (n:AbsentProbe)' THEN 0 ELSE 1 END
                       AND count(*) FILTER (WHERE CASE WHEN wanted IS NULL THEN v IS NULL
                                                       ELSE gql._compare_open_property(v,wanted)=0 END) = count(*)
                    FROM gql.request(q) t(v gql.property_scalar)),q;
        END LOOP;
    END LOOP;

    -- §20.7 SR 2 g). The same declaration passes through a result
    -- choice when it is the selector or a comparison WHEN operand.
    FOR fixture IN SELECT * FROM (VALUES
        ($q$CASE NULL WHEN COALESCE(n.word,'fallback') THEN TRUE ELSE FALSE END$q$,1),
        ($q$CASE COALESCE(n.word,'fallback') WHEN = (NULL) THEN TRUE ELSE FALSE END$q$,1),
        ($q$CASE NULL WHEN COALESCE(n.word,'fallback') THEN TRUE WHEN n.word THEN TRUE ELSE FALSE END$q$,1),
        ($q$CASE NULL WHEN COALESCE(n.word,'fallback') THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END$q$,2)
    ) cases(expression,checked) LOOP
        FOREACH pattern IN ARRAY ARRAY['Probe','AbsentProbe'] LOOP
            q := format('MATCH (n:%s) RETURN %s AS v',pattern,fixture.expression);
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'IV011',fixture.checked),q;
            ASSERT (SELECT count(*) = CASE WHEN pattern='Probe' THEN 1 ELSE 0 END
                           AND count(*) FILTER (WHERE v IS FALSE) = count(*)
                    FROM gql.request('USE comparison_null_open '||q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    q := $q$MATCH (n:Probe) RETURN
            CASE NULL WHEN COALESCE(n.word,'fallback') THEN TRUE WHEN 'ant' THEN TRUE ELSE FALSE END AS v$q$;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'',0),q;
    ASSERT (SELECT v IS FALSE FROM gql.request('USE comparison_null_open '||q) t(v boolean)),q;

    -- §§20.9 and 21.2 SR 67. A reduction can supply the type even
    -- when there is no row or no material value to reduce.
    PERFORM gql.request('SESSION SET GRAPH comparison_null_open');
    FOR fixture IN SELECT * FROM (VALUES
        ('','COUNT(1)','INT64',1),
        ('','SUM(17)','DECIMAL(131072,0)',1),
        ('','SUM(1e0)','FLOAT64',1),
        ('','AVG(17)','DECIMAL(131091,19)',1),
        ('','MIN(TRUE)','BOOLEAN',1),
        ('MATCH (n:Probe) ','COUNT(*)','INT64',1),
        ('MATCH (n:Probe) ','COUNT(n.amount)','INT64',1),
        ('MATCH (n:Probe) ','+COUNT(n.amount)','INT64',1),
        ('MATCH (n:Probe) ',$q$MAX('ant')$q$,'STRING',1),
        ('MATCH (n:AbsentProbe) ','COUNT(NULL)','INT64',0),
        ('MATCH (n:AbsentProbe) ','MIN(17)','DECIMAL(131072,0)',0),
        ('OPTIONAL MATCH (n:AbsentProbe) ','COUNT(n.amount)','INT64',1),
        ('OPTIONAL MATCH (n:AbsentProbe) ',$q$MIN('ant')$q$,'STRING',1),
        ('','MIN(NULL)','BOOLEAN',1)
    ) cases(prefix,peer,declared,cardinality) LOOP
        q := fixture.prefix || 'RETURN (NULL) = ' || fixture.peer || ' AS v';
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),q;
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END,'comparison_null_open'),q;
        ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,fixture.declared,
            CASE WHEN fixture.declared='' THEN 0 ELSE 1 END),q;
        SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
            FROM gql.request(q) t(v boolean);
        ASSERT nrows=nnull AND nrows=fixture.cardinality,q;
    END LOOP;
    q := 'RETURN CASE NULL WHEN = COUNT(NULL) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'INT64',2),q;
    ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    -- Optional CAST control. The extremum's string length is part of
    -- the contextual declaration even when its SQL carrier has no bound.
    q := $q$RETURN (NULL) = MIN(CAST('ant' AS STRING(12))) AS v$q$;
    ASSERT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open') WHERE feature_id='GA05'),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING(12)',1),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;

    -- A Boolean expression supplies a comparison type before it runs.
    -- In particular, an EXISTS child need not return a row.
    FOR fixture IN SELECT * FROM (VALUES
        ('','(EXISTS { (a:Probe) })',1),
        ('','(EXISTS { MATCH (a:AbsentProbe) RETURN TRUE AS hit })',1),
        ('MATCH (n:Probe) ','(EXISTS { (n) })',1),
        ('MATCH (n:AbsentProbe) ','(EXISTS { (n) })',0),
        ('OPTIONAL MATCH (n:AbsentProbe) ','(EXISTS { (n) })',1),
        ('','(NOT EXISTS { (a:AbsentProbe) })',1),
        ('','(FALSE IS UNKNOWN)',1),
        ('MATCH (n:Probe) ','(n.word IS NULL)',1),
        ('','((NULL) IS NULL)',1),
        ('','(1 < 2)',1),
        ('','(TRUE AND UNKNOWN)',1),
        ('','(FALSE OR TRUE)',1),
        ('','(CASE WHEN FALSE THEN TRUE ELSE (NOT FALSE) END)',1)
    ) cases(prefix,peer,cardinality) LOOP
        FOREACH pattern IN ARRAY ARRAY['RETURN NULL = %s AS v','RETURN %s = (NULL) AS v'] LOOP
            q := fixture.prefix || format(pattern,fixture.peer);
            headings := CASE WHEN fixture.prefix<>'' THEN ARRAY[strpos(fixture.prefix,'MATCH')]
                             WHEN fixture.peer LIKE '%MATCH (a:AbsentProbe)%' THEN ARRAY[strpos(q,'MATCH ')]
                             ELSE ARRAY[]::integer[] END;
            ASSERT pg_temp.check_heading_flags(q,headings),q;
            ASSERT pg_temp.check_heading_flags(q,headings,'comparison_null_open'),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'BOOLEAN',1),q;
            SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
                FROM gql.request(q) t(v boolean);
            ASSERT nrows=nnull AND nrows=fixture.cardinality,q;
        END LOOP;
    END LOOP;
    q := 'RETURN CASE NULL WHEN = (EXISTS { (a:Probe) }) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'BOOLEAN',2),q;
    ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    q := 'RETURN UNKNOWN = (EXISTS { (a:Probe) }) AS v';
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'UNKNOWN',1),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;

    -- General STRING operands retain their common length domain through
    -- concatenation, including compact literal and captured inputs.
    FOR fixture IN SELECT * FROM (VALUES
        ('',$q$'ant'||'bird'$q$,'STRING',1),
        ('',$q$''||''$q$,'STRING',1),
        ('',$q$'a'$q$ || repeat($q$||'b'$q$,265),'STRING',1),
        ('',$q$'a'$q$ || repeat($q$||'鳥'$q$,265),'STRING',1),
        ('MATCH (n:Probe) ',$q$'ant'||('bo'||'ok')$q$,'STRING',1),
        ('MATCH (n:AbsentProbe) ',$q$'ant'||'bird'$q$,'STRING',0),
        ('OPTIONAL MATCH (n:AbsentProbe) ',$q$'ant'||'bird'$q$,'STRING',1),
        ('MATCH (n:Probe) ',$q$n.word||'bird'$q$,'STRING',1),
        ('MATCH (n:Probe) ',$q$'bird'||(n).word$q$,'STRING',1),
        ('MATCH (n:Probe) ',$q$(n.word)||n.word$q$,'STRING',1),
        ('MATCH (n:Probe) ',$q$n.word||n.missing$q$,'STRING',1),
        ('MATCH (n:AbsentProbe) ',$q$n.word||'bird'$q$,'STRING',0),
        ('OPTIONAL MATCH (n:AbsentProbe) ',$q$n.word||'bird'$q$,'STRING',1)
    ) cases(prefix,peer,declared,cardinality) LOOP
        FOREACH pattern IN ARRAY ARRAY['RETURN NULL = %s AS v','RETURN (%s) = (NULL) AS v'] LOOP
            q := fixture.prefix || format(pattern,fixture.peer);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END,'comparison_null_open'),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,fixture.declared,
                CASE WHEN fixture.declared='' THEN 0 ELSE 1 END),q;
            SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
                FROM gql.request(q) t(v boolean);
            ASSERT nrows=nnull AND nrows=fixture.cardinality,q;
        END LOOP;
    END LOOP;
    q := $q$RETURN CASE NULL WHEN = ('ant'||'bird') THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v$q$;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',2),q;
    ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    q := $q$MATCH (n:Probe) RETURN CASE NULL WHEN = UPPER(n.word||'bird')
        THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v$q$;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'comparison_null_open'),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',2),q;
    ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (n:Probe) RETURN NULL=(n.amount||n.word) AS v';
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',1),q;
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'numeric property accepted as a character operand';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;

    -- §20.24. The length affects the value while the string source
    -- determines the comparison domain.
    FOR fixture IN SELECT * FROM (VALUES
        ($q$LEFT('bird',2)$q$),($q$LEFT('bird',NULLIF(1,1))$q$),($q$RIGHT('bird',NULLIF(2,2))$q$),
        ($q$UPPER(LEFT('bird',2))$q$),($q$LOWER('ANT')$q$),($q$TRIM(' ant ')$q$),
        ($q$NORMALIZE('café',NFD)$q$)
    ) cases(peer) LOOP
        FOREACH pattern IN ARRAY ARRAY['RETURN (NULL) = %s AS v','RETURN %s = NULL AS v'] LOOP
            q := format(pattern,fixture.peer);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',1),q;
            ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    q := $q$RETURN CASE NULL WHEN = TRIM(' ant ') THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v$q$;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',2),q;
    ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    -- The IV011 source contributes only its character alternative to
    -- these functions even when the property is missing.
    FOR fixture IN SELECT * FROM (VALUES
        ('MATCH (n:Probe) ',            'UPPER(n.word)',1),
        ('MATCH (n:Probe) ',            'LOWER((n).word)',1),
        ('MATCH (n:Probe) ',            'LEFT((n.word),2)',1),
        ('MATCH (n:Probe) ',            'RIGHT(n.word,NULLIF(1,1))',1),
        ('MATCH (n:Probe) ',            'TRIM(n.word)',1),
        ('MATCH (n:Probe) ',            'NORMALIZE(n.word,NFD)',1),
        ('MATCH (n:Probe) ',            'LEFT(UPPER(n.word),2)',1),
        ('MATCH (n:Probe) ',            'UPPER(n.missing)',1),
        ('MATCH (n:AbsentProbe) ',      'UPPER(n.word)',0),
        ('OPTIONAL MATCH (n:AbsentProbe) ', 'UPPER(n.word)',1)
    ) cases(prefix,peer,cardinality) LOOP
        FOREACH pattern IN ARRAY ARRAY['RETURN (NULL) = %s AS v','RETURN %s = NULL AS v'] LOOP
            q := fixture.prefix || format(pattern,fixture.peer);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END,'comparison_null_open'),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',1),q;
            SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
            FROM gql.request(q) t(v boolean);
            ASSERT nrows=nnull AND nrows=fixture.cardinality,q;
        END LOOP;
    END LOOP;
    q := 'MATCH (n:Probe) RETURN CASE NULL WHEN = UPPER(n.word) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'comparison_null_open'),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',2),q;
    ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (n:Probe) RETURN NULL=UPPER(n.amount) AS v';
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',1),q;
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'numeric property accepted as a character source';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    -- A closed result choice can supply a general STRING operand
    -- to character functions and concatenation. Observe NULL's type.
    FOR fixture IN SELECT * FROM (VALUES
        ($q$LEFT(CASE WHEN TRUE THEN n.word ELSE 'fallback' END,2)$q$,'an',NULL::text),
        ($q$RIGHT(COALESCE(n.word,'fallback'),2)$q$,'nt','ck'),
        ($q$RIGHT(COALESCE(n.word,'fallback'),NULLIF(2,2))$q$,NULL,NULL),
        ($q$UPPER(CASE TRUE WHEN TRUE THEN n.word ELSE 'fallback' END)$q$,'ANT',NULL::text),
        ($q$UPPER(NULLIF(n.word,'other'))$q$,'ANT',NULL::text),
        ($q$LOWER(COALESCE(n.word,'BIRD'))$q$,'ant','bird'),
        ($q$TRIM(COALESCE(n.word,' fallback '))$q$,'ant','fallback'),
        ($q$NORMALIZE(COALESCE(n.word,'é'),NFD)$q$,'ant',U&'e\0301'),
        ($q$UPPER(LEFT(COALESCE(n.word,'fallback'),2))$q$,'AN','FA'),
        ($q$LEFT(UPPER(COALESCE(n.word,'fallback')),2)$q$,'AN','FA'),
        ($q$TRIM(NORMALIZE(COALESCE(n.word,' é '),NFD))$q$,'ant',U&'e\0301'),
        ($q$COALESCE(n.word,'fallback')||'!'$q$,'ant!','fallback!'),
        ($q$'!'||(CASE WHEN TRUE THEN n.word ELSE 'fallback' END)$q$,'!ant',NULL),
        ($q$COALESCE(n.word,'left')||COALESCE(n.word,'right')$q$,'antant','leftright'),
        ($q$LEFT(COALESCE(n.word,'fallback'),2)||LOWER(COALESCE(n.word,'SECOND'))$q$,'anant','fasecond')
    ) cases(peer,material,padded) LOOP
        FOREACH pattern IN ARRAY ARRAY['MATCH (n:Probe)','MATCH (n:AbsentProbe)',
                                       'OPTIONAL MATCH (n:AbsentProbe)'] LOOP
            q := format('%s RETURN %s AS v',pattern,fixture.peer);
            ASSERT pg_temp.null_site('USE comparison_null_open '||q,'STRING DATA',true),q;
            ASSERT (SELECT count(*) = CASE WHEN pattern='MATCH (n:AbsentProbe)' THEN 0 ELSE 1 END
                           AND count(*) FILTER (WHERE (gql.unpack_property_scalar(v)).utf8
                               IS NOT DISTINCT FROM convert_to(CASE WHEN pattern='MATCH (n:Probe)'
                                   THEN fixture.material ELSE fixture.padded END,'UTF8')) = count(*)
                    FROM gql.request(q) t(v gql.property_scalar)),q;
            q := format('%s RETURN (NULL) = %s AS l,%s = NULL AS r',pattern,fixture.peer,fixture.peer);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN pattern LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN pattern LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END,
                'comparison_null_open',pg_temp.word_choice_flags(q)),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',
                format('%s RETURN (NULL) = %s AS v',pattern,fixture.peer),'STRING',1),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',
                format('%s RETURN %s = NULL AS v',pattern,fixture.peer),'STRING',1),q;
            ASSERT (SELECT count(*) = CASE WHEN pattern='MATCH (n:AbsentProbe)' THEN 0 ELSE 1 END
                           AND count(*) FILTER (WHERE l IS NULL AND r IS NULL) = count(*)
                    FROM gql.request(q) t(l boolean,r boolean)),q;
            q := format('%s RETURN CASE NULL WHEN = %s THEN TRUE
                         WHEN = (NULL) THEN TRUE ELSE FALSE END AS v',pattern,fixture.peer);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN pattern LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN pattern LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END,
                'comparison_null_open',pg_temp.word_choice_flags(q)),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',2),q;
            ASSERT (SELECT count(*) = CASE WHEN pattern='MATCH (n:AbsentProbe)' THEN 0 ELSE 1 END
                           AND count(*) FILTER (WHERE v IS FALSE) = count(*)
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    q := $q$MATCH (n:Probe) RETURN NULL = UPPER(COALESCE(n.amount,'other')) AS v$q$;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',1),q;
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'numeric choice accepted as a character source';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    q := $q$MATCH (n:Probe) RETURN (NULL) = COALESCE(n.amount,'other')||'!' AS v$q$;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',1),q;
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'numeric choice accepted as a concatenation operand';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    q := $q$MATCH (n:Probe) RETURN COALESCE(n.word,'other')||'!' < (NULL) AS v$q$;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'comparison_null_open',pg_temp.word_choice_flags(q)),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',1),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    q := $q$MATCH (n:Probe) RETURN COALESCE(n.word,'other')||'!' = CAST(NULL AS STRING(12)) AS v$q$;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST')),jsonb_build_array('GV31',strpos(q,'STRING')))),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'comparison_null_open',
        pg_temp.word_choice_flags(q)||jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST')),jsonb_build_array('GV31',strpos(q,'STRING')))),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'CAST STRING(12)',1),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    q := $q$MATCH (n:Probe) RETURN COALESCE(n.word,'other')||'!' = UNKNOWN AS v$q$;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,jsonb_build_array(jsonb_build_array('GA04',strpos(q,' = ')+1))),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'comparison_null_open',
        pg_temp.word_choice_flags(q)||jsonb_build_array(jsonb_build_array('GA04',strpos(q,' = ')+1))),q;
    q := $q$RETURN (NULL) = LEFT('bird',-1) AS v$q$;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',1),q;
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'negative character length accepted';
    EXCEPTION WHEN SQLSTATE '22011' THEN NULL;
    END;

    -- A unit extremum keeps the operand declaration for comparison
    -- NULLs even when no operand row supplies a material value.
    FOR fixture IN
        SELECT * FROM (VALUES
            ('MATCH (n:Probe) ',1),
            ('MATCH (n:AbsentProbe) ',0),
            ('OPTIONAL MATCH (n:AbsentProbe) ',NULL)
        ) branches(prefix,cardinality) CROSS JOIN (VALUES
            ('MIN(n.word)','IV011'),
            ('MAX((n).word)','IV011'),
            ('MAX(CASE WHEN TRUE THEN n.word ELSE 17 END)','IV011 | DECIMAL(131072,0)'),
            ('MIN(COALESCE(n.word,17))','IV011 | DECIMAL(131072,0)'),
            ($q$MAX(CASE WHEN TRUE THEN n.word ELSE 'ant' END)$q$,'IV011')
        ) expressions(peer,declared)
    LOOP
        q := fixture.prefix || 'RETURN ' || fixture.peer || ' AS v';
        ASSERT pg_temp.null_site('USE comparison_null_open '||q,fixture.declared,true),q;
        FOREACH pattern IN ARRAY ARRAY['RETURN NULL = %s AS v','RETURN %s = (NULL) AS v'] LOOP
            q := fixture.prefix || format(pattern,fixture.peer);
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,fixture.declared,1),q;
            IF fixture.cardinality IS NOT NULL THEN
                SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
                    FROM gql.request(q) t(v boolean);
                ASSERT nrows=nnull AND nrows=fixture.cardinality,q;
            END IF;
        END LOOP;
    END LOOP;

    -- The closed declaration can determine the comparison type even
    -- when JSONB carries the value and no operand row is present.
    FOR fixture IN
        SELECT * FROM (VALUES
            ('MATCH (n:Probe) ',1),
            ('MATCH (n:OtherProbe) ',0),
            ('OPTIONAL MATCH (n:OtherProbe) ',1)
        ) branches(prefix,cardinality) CROSS JOIN (VALUES
            ('MIN(n.word)','STRING(12)'),
            ('MAX((n).word)','STRING(12)'),
            ('MAX(n.flag)','BOOLEAN'),
            ('MIN(n.amount)','INT32')
        ) expressions(peer,declared)
    LOOP
        FOREACH pattern IN ARRAY ARRAY['RETURN NULL = %s AS v','RETURN %s = (NULL) AS v'] LOOP
            q := fixture.prefix || format(pattern,fixture.peer);
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_closed',q,fixture.declared,1),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END,'comparison_null_closed'),q;
            SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
                FROM gql.request('USE comparison_null_closed '||q) t(v boolean);
            ASSERT nrows=nnull AND nrows=fixture.cardinality,q;
        END LOOP;
    END LOOP;
    q := 'MATCH (n:Probe) RETURN CASE NULL WHEN = MIN(n.word) THEN TRUE ELSE FALSE END AS v';
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_closed',q,'STRING(12)',1),q;
    ASSERT (SELECT v IS FALSE FROM gql.request('USE comparison_null_closed '||q) t(v boolean)),q;
    q := 'MATCH (n:Probe) RETURN MAX((n).word) = CAST(NULL AS STRING(12)) AS v';
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_closed',q,'CAST STRING(12)',1),q;
    ASSERT (SELECT v IS NULL FROM gql.request('USE comparison_null_closed '||q) t(v boolean)),q;

    -- §20.22 SR 1. The declared length type does not depend on the
    -- runtime type or presence of the source character string.
    FOR fixture IN SELECT * FROM (VALUES
        ('',$q$CHAR_LENGTH('café')$q$,'INT32',1),
        ('','CHARACTER_LENGTH((NULL))','INT32',1),
        ('',$q$-CHAR_LENGTH(NULLIF('a','a'))$q$,'INT32',1),
        ('',$q$CHAR_LENGTH('ant') + 1$q$,'DECIMAL(131072,0)',1),
        ('MATCH (n:Probe) ','CHAR_LENGTH(n.word)','INT32',1),
        ('MATCH (n:AbsentProbe) ','CHAR_LENGTH(n.word)','INT32',0),
        ('OPTIONAL MATCH (n:AbsentProbe) ','CHAR_LENGTH(n.word)','INT32',1)
    ) cases(prefix,peer,declared,cardinality) LOOP
        FOREACH pattern IN ARRAY ARRAY['RETURN NULL = %s AS v','RETURN %s = (NULL) AS v'] LOOP
            q := fixture.prefix || format(pattern,fixture.peer);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END,'comparison_null_open'),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,fixture.declared,1),q;
            SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
                FROM gql.request(q) t(v boolean);
            ASSERT nrows=nnull AND nrows=fixture.cardinality,q;
        END LOOP;
    END LOOP;
    q := $q$RETURN CASE NULL WHEN = CHAR_LENGTH('ant') THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v$q$;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'INT32',2),q;
    ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    q := $q$RETURN (NULL) = BYTE_LENGTH(X'6162') AS v$q$;
    ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GV35'),q;
    ASSERT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open') WHERE feature_id='GV35'),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'INT32',1),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;

    -- The predicate result is BOOL for both polarities. The session
    -- authorization name has the ID061 string declaration.
    FOR fixture IN SELECT * FROM (VALUES
        ('',$q$('é' IS NORMALIZED)$q$,'BOOLEAN',1),
        ('',$q$('é' IS NOT NFC NORMALIZED)$q$,'BOOLEAN',1),
        ('',$q$('e\u0301' IS NFD NORMALIZED)$q$,'BOOLEAN',1),
        ('MATCH (n:Probe) ','(n.word IS NORMALIZED)','BOOLEAN',1),
        ('MATCH (n:AbsentProbe) ','(n.word IS NFC NORMALIZED)','BOOLEAN',0),
        ('OPTIONAL MATCH (n:AbsentProbe) ','(n.word IS NORMALIZED)','BOOLEAN',1),
        ('','SESSION_USER','STRING',1),
        ('','UPPER(SESSION_USER)','STRING',1),
        ('',$q$SESSION_USER||'!'$q$,'STRING',1)
    ) cases(prefix,peer,declared,cardinality) LOOP
        FOREACH pattern IN ARRAY ARRAY['RETURN NULL = %s AS v','RETURN %s = (NULL) AS v'] LOOP
            q := fixture.prefix || format(pattern,fixture.peer);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END),q;
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN fixture.prefix LIKE 'MATCH %' THEN ARRAY[1] WHEN fixture.prefix LIKE 'OPTIONAL MATCH %' THEN ARRAY[10] ELSE ARRAY[]::integer[] END,'comparison_null_open'),q;
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,fixture.declared,1),q;
            SELECT count(*),count(*) FILTER (WHERE v IS NULL) INTO nrows,nnull
                FROM gql.request(q) t(v boolean);
            ASSERT nrows=nnull AND nrows=fixture.cardinality,q;
        END LOOP;
    END LOOP;
    q := 'RETURN CASE NULL WHEN = SESSION_USER THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING',2),q;
    ASSERT (SELECT v IS FALSE FROM gql.request(q) t(v boolean)),q;
    q := $q$RETURN (NULL) = ('ant' IS TYPED STRING) AS v$q$;
    ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA06'),q;
    ASSERT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open') WHERE feature_id='GA06'),q;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'BOOLEAN',1),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    PERFORM gql.request('SESSION SET GRAPH minimum');

    FOR fixture IN SELECT * FROM (VALUES
        ('comparison_null_open','CASE n.word WHEN NULL THEN TRUE ELSE FALSE END','IV011',1),
        ('comparison_null_closed','CASE n.word WHEN = (NULL) THEN TRUE ELSE FALSE END','STRING(12)',1),
        ('comparison_null_open','CASE UNKNOWN WHEN NULL THEN TRUE ELSE FALSE END','BOOLEAN',2),
        ('comparison_null_open','CASE CAST(NULL AS STRING(12)) WHEN = (NULL) THEN TRUE ELSE FALSE END','STRING(12)',2),
        ('comparison_null_open','CASE NULL WHEN n.word THEN TRUE WHEN 1 THEN TRUE ELSE FALSE END','',0),
        ('comparison_null_closed',
         $q$CASE NULL WHEN n.word THEN TRUE WHEN CAST('bat' AS STRING(12)) THEN TRUE ELSE FALSE END$q$,
         'STRING(12)',1),
        ('comparison_null_closed',
         $q$CASE NULL WHEN CAST('bat' AS STRING(12)) THEN TRUE WHEN n.other THEN TRUE ELSE FALSE END$q$,
         '',0)
    ) cases(graph,comparison,declared,checked) LOOP
        q := 'MATCH (n:Probe) RETURN '||fixture.comparison||' AS v';
        ASSERT pg_temp.check_comparison_null_sites(fixture.graph,q,fixture.declared,fixture.checked),q;
        ASSERT (SELECT v IS FALSE FROM gql.request('USE '||fixture.graph||' '||q) t(v boolean)),q;
        q := 'MATCH (n:Probe) WHERE '||fixture.comparison||' RETURN TRUE AS v';
        ASSERT pg_temp.check_comparison_null_sites(fixture.graph,q,fixture.declared,fixture.checked),q;
        ASSERT NOT EXISTS (SELECT FROM gql.request('USE '||fixture.graph||' '||q) t(v boolean)),q;
    END LOOP;

    -- §20.7 SR 2 and §21.2 SR 67. A comma list shares the selector
    -- just like successive WHEN clauses. Compare declarations before using ID085.
    FOR fixture IN SELECT * FROM (VALUES
        ('CASE NULL WHEN TRUE, FALSE THEN TRUE WHEN UNKNOWN THEN TRUE WHEN NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',3,FALSE),
        ('CASE NULL WHEN 17, 2147483648 THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',
         'DECIMAL(131072,0)',2,FALSE),
        ('CASE NULL WHEN 1e0 THEN TRUE WHEN 2e0 THEN TRUE WHEN NULL THEN TRUE ELSE FALSE END',
         'FLOAT64',2,FALSE),
        ('CASE NULL WHEN = -(17), = +(18) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',
         'DECIMAL(131072,0)',2,FALSE),
        ('CASE NULL WHEN = -(1e0) THEN TRUE WHEN = +(18) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',
         '',0,FALSE),
        ('CASE NULL WHEN = 1 + 1, = 2 * 4 THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',
         'DECIMAL(131072,0)',2,FALSE),
        ('CASE NULL WHEN = 1 + 1, = 1 / 4 THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',
         '',0,FALSE),
        ($q$CASE NULL WHEN = COALESCE((NULL),'ant'), = NULLIF('ant','bat') THEN TRUE
                      WHEN = (NULL) THEN TRUE ELSE FALSE END$q$,'STRING',2,FALSE),
        ($q$CASE NULL WHEN = COALESCE((NULL),'ant'), = CASE WHEN TRUE THEN 17 ELSE 19 END THEN TRUE
                      WHEN = (NULL) THEN TRUE ELSE FALSE END$q$,'',0,FALSE),
        ('CASE NULL WHEN = -(CASE TRUE WHEN TRUE THEN 17 ELSE 18 END), = +NULLIF(19,20) THEN TRUE
                    WHEN = (NULL) THEN TRUE ELSE FALSE END','DECIMAL(131072,0)',2,FALSE),
        ('CASE NULL WHEN CAST(NULL AS DECIMAL(9,4)) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',
         'DECIMAL(9,4)',3,FALSE),
        ('CASE NULL WHEN 17 THEN TRUE WHEN 1e0 THEN TRUE WHEN NULL THEN TRUE ELSE FALSE END',
         '',0,FALSE),
        ('CASE NULL WHEN CAST(17 AS INT8) THEN TRUE WHEN CAST(18 AS INT16) THEN TRUE
                   WHEN = (NULL) THEN TRUE ELSE FALSE END',
         '',0,FALSE),
        ($q$CASE NULL WHEN 'ant' THEN TRUE WHEN = 'bat' THEN TRUE ELSE FALSE END$q$,
         'STRING',1,FALSE),
        ($q$CASE NULL WHEN CAST(NULL AS STRING(12)), CAST('bat' AS STRING(12)) THEN TRUE
                  WHEN = (NULL) THEN TRUE ELSE FALSE END$q$,
         'STRING(12)',3,FALSE),
        ('CASE NULL WHEN NULL, = (NULL) THEN TRUE WHEN NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',4,FALSE),
        ($q$CASE NULL WHEN TRUE THEN TRUE WHEN 'ant' THEN TRUE ELSE FALSE END$q$,
         '',0,FALSE),
        ($q$CASE NULL WHEN NULL, 'ant' THEN TRUE WHEN TRUE THEN TRUE ELSE FALSE END$q$,
         '',0,FALSE),
        ($q$CASE NULL WHEN TRUE, 'ant' THEN TRUE WHEN FALSE THEN TRUE ELSE FALSE END$q$,
         '',0,FALSE),
        ($q$CASE NULL WHEN CAST('ant' AS STRING(12)) THEN TRUE WHEN CAST('bat' AS STRING(8)) THEN TRUE
                  WHEN = (NULL) THEN TRUE ELSE FALSE END$q$,
         '',0,FALSE),
        ('CASE UNKNOWN WHEN TRUE THEN TRUE WHEN NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',2,FALSE),
        ($q$CASE CAST(NULL AS STRING(12)) WHEN CAST('bat' AS STRING(8)) THEN TRUE
                  WHEN = (NULL) THEN TRUE ELSE FALSE END$q$,
         'STRING(12)',2,FALSE),
        -- §19.5 supplies no type constraint. A later comparison still supplies context.
        ('CASE NULL WHEN IS NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',1,TRUE),
        ('CASE NULL WHEN IS NOT NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',1,FALSE),
        ('CASE NULL WHEN IS NOT NULL, = (NULL) THEN FALSE WHEN IS NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',2,TRUE),
        ('CASE NULL WHEN TRUE, IS NULL THEN TRUE WHEN UNKNOWN THEN FALSE ELSE FALSE END',
         'BOOLEAN',2,TRUE),
        ($q$CASE NULL WHEN IS NULL THEN TRUE WHEN CAST('bat' AS STRING(12)) THEN FALSE
                  WHEN = (NULL) THEN FALSE ELSE FALSE END$q$,
         'STRING(12)',2,TRUE),
        ($q$CASE NULL WHEN IS NULL THEN TRUE WHEN TRUE THEN FALSE WHEN 'ant' THEN FALSE ELSE FALSE END$q$,
         '',0,TRUE),
        ('CASE UNKNOWN WHEN IS NOT NULL THEN FALSE WHEN IS NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',1,TRUE),
        ('CASE CAST(NULL AS STRING(12)) WHEN IS NULL THEN TRUE WHEN = (NULL) THEN FALSE ELSE FALSE END',
         'STRING(12)',2,TRUE),
        -- §19.6 tests membership in the target type. It supplies no selector declaration.
        ('CASE NULL WHEN IS TYPED STRING(12) THEN TRUE ELSE FALSE END',
         'BOOLEAN',1,TRUE),
        ('CASE NULL WHEN IS TYPED STRING(12) NOT NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',1,FALSE),
        ('CASE NULL WHEN IS NOT TYPED STRING(12) THEN TRUE ELSE FALSE END',
         'BOOLEAN',1,FALSE),
        ('CASE NULL WHEN IS NOT TYPED STRING(12) NOT NULL THEN TRUE ELSE FALSE END',
         'BOOLEAN',1,TRUE),
        ('CASE NULL WHEN IS NOT TYPED STRING, = (NULL) THEN TRUE ELSE FALSE END',
         'BOOLEAN',2,FALSE),
        ($q$CASE NULL WHEN IS TYPED BOOL THEN TRUE WHEN CAST('bat' AS STRING(12)) THEN FALSE
                  WHEN = (NULL) THEN FALSE ELSE FALSE END$q$,
         'STRING(12)',2,TRUE),
        ($q$CASE NULL WHEN CAST('bat' AS STRING(12)), IS NOT TYPED BOOL NOT NULL THEN TRUE
                  WHEN = (NULL) THEN FALSE ELSE FALSE END$q$,
         'STRING(12)',2,TRUE),
        ($q$CASE NULL WHEN IS TYPED STRING THEN TRUE WHEN TRUE THEN FALSE WHEN 'ant' THEN FALSE ELSE FALSE END$q$,
         '',0,TRUE),
        ('CASE UNKNOWN WHEN IS TYPED STRING THEN TRUE ELSE FALSE END',
         'BOOLEAN',1,TRUE),
        ('CASE CAST(NULL AS STRING(12)) WHEN IS NOT TYPED BOOL NOT NULL THEN TRUE
             WHEN = (NULL) THEN FALSE ELSE FALSE END',
         'STRING(12)',2,TRUE),
        -- §19.7 constrains the family. A proven comparison supplies the declaration.
        ($q$CASE NULL WHEN IS NORMALIZED THEN TRUE WHEN 'ant' THEN TRUE ELSE FALSE END$q$,
         'STRING',1,FALSE),
        ($q$CASE NULL WHEN CAST('ant' AS STRING(12)), IS NOT NFKD NORMALIZED THEN TRUE
                  WHEN = (NULL) THEN TRUE WHEN CAST('bat' AS STRING(12)) THEN TRUE ELSE FALSE END$q$,
         'STRING(12)',2,FALSE),
        ('CASE NULL WHEN IS NORMALIZED THEN TRUE ELSE FALSE END',
         '',0,FALSE),
        ('CASE NULL WHEN IS NOT NORMALIZED THEN TRUE WHEN IS NFD NORMALIZED THEN TRUE ELSE FALSE END',
         '',0,FALSE),
        ('CASE NULL WHEN IS NOT NFC NORMALIZED, = (NULL) THEN TRUE ELSE FALSE END',
         '',0,FALSE),
        ('CASE NULL WHEN TRUE THEN TRUE WHEN IS NFKC NORMALIZED THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END',
         '',0,FALSE),
        ($q$CASE NULL WHEN IS NFC NORMALIZED THEN TRUE WHEN CAST('ant' AS STRING(12)) THEN TRUE
                  WHEN CAST('bat' AS STRING(8)) THEN TRUE ELSE FALSE END$q$,
         '',0,FALSE),
        ('CASE CAST(NULL AS STRING(12)) WHEN IS NOT NFD NORMALIZED THEN TRUE
             WHEN = (NULL) THEN TRUE ELSE FALSE END',
         'STRING(12)',2,FALSE)
    ) cases(comparison,declared,checked,result) LOOP
        FOREACH pattern IN ARRAY ARRAY['RETURN %s AS v',
                                        'MATCH (n:Probe) RETURN %s AS v',
                                        'MATCH (n:Probe) WHERE %s RETURN TRUE AS v'] LOOP
            q := format(pattern,fixture.comparison);
            ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,fixture.declared,fixture.checked),q;
            IF pattern LIKE '% WHERE %' THEN
                ASSERT (SELECT count(*) = CASE WHEN fixture.result THEN 1 ELSE 0 END
                        FROM gql.request('USE comparison_null_open '||q) t(v boolean)),q;
            ELSE
                ASSERT (SELECT v = fixture.result FROM gql.request('USE comparison_null_open '||q) t(v boolean)),q;
            END IF;
        END LOOP;
    END LOOP;

    q := 'RETURN CASE UNKNOWN WHEN IS NORMALIZED THEN TRUE ELSE FALSE END AS v';
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'typed BOOL NULL accepted by NORMALIZED';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;

    q := 'RETURN (NULL) = CAST(NULL AS STRING(12)) AS v';
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'STRING(12)',2),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    q := 'RETURN NULL = (NULL) AS v';
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'BOOLEAN',2),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    q := $q$RETURN LET word = 'ant' IN word = (NULL) END AS v$q$;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'',0),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    q := $q$MATCH (n:Probe) WHERE (NULL) = (LET word = 'ant' IN word END) RETURN TRUE AS v$q$;
    ASSERT pg_temp.check_comparison_null_sites('comparison_null_open',q,'',0),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request('USE comparison_null_open '||q) t(v boolean)),q;
END $comparison_null_sites$;
DROP FUNCTION pg_temp.word_choice_flags(text);

CREATE FUNCTION pg_temp.check_parameter_comparison_null_site(text,text,text,integer,gql.parameter[]) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_comparison_null_sites' LANGUAGE C STRICT;
DO $parameter_nullif_factors$
DECLARE
    sample record;
    body text;
    args gql.parameter[];
    q text;
    detail text;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        (gql.pack_property_scalar('-2147483648'::integer),2147483648::numeric,true),
        (gql.pack_property_scalar(0::integer),NULL::numeric,false),
        (gql.pack_null_parameter('integer'),NULL::numeric,false)
    ) cases(parameter,expected,minimum) LOOP
        args := ARRAY[ROW('int_arg',sample.parameter)::gql.parameter];
        FOREACH body IN ARRAY ARRAY['-NULLIF($int_arg,0)',
            '-(CASE WHEN $int_arg=0 THEN NULL ELSE $int_arg END)'] LOOP
            q := format('RETURN %s AS v',body);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
            ASSERT (SELECT v IS NOT DISTINCT FROM sample.expected AND (v IS NULL OR scale(v)=0)
                    FROM gql.request(q,args) t(v numeric)),q;
            q := format('RETURN (NULL) = (%s) AS v',body);
            ASSERT pg_temp.check_parameter_comparison_null_site('comparison_null_open',q,
                'DECIMAL(131072,0)',1,args),q;
        END LOOP;
        IF sample.minimum THEN
            BEGIN
                PERFORM FROM gql.request('RETURN -$int_arg AS v',args) t(v integer);
                RAISE EXCEPTION 'direct sign did not preserve INT32 range';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = 'Status: error: data exception - numeric value out of range',detail;
            END;
        END IF;
    END LOOP;
END $parameter_nullif_factors$;

-- The parameter reference retains its PVT whether it supplies an
-- operand directly or the comparison of a simple CASE selector.
DO $saved_parameter_null_sites$
DECLARE
    sample record;
    args gql.parameter[];
    form text;
    q text;
    expected_checks integer;
    empty_args gql.parameter[] := ARRAY[]::gql.parameter[];
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('saved_int',gql.pack_property_scalar(17::integer),'INT32'),
        ('saved_int_null',gql.pack_null_parameter('integer'),'INT32'),
        ('saved_exact',gql.pack_exact_scalar(1.2500),'DECIMAL(131076,4)'),
        ('saved_exact_null',gql.pack_null_parameter('numeric',4),'DECIMAL(131076,4)'),
        ('saved_text_null',gql.pack_null_parameter('text'),'STRING'),
        ('saved_bool',gql.pack_property_scalar(false),'BOOLEAN')
    ) cases(parameter_name,parameter,declared) LOOP
        args := ARRAY[ROW(sample.parameter_name,sample.parameter)::gql.parameter];
        PERFORM gql.request(format('SESSION SET VALUE $%s = $%s',sample.parameter_name,sample.parameter_name),args);
        FOREACH form IN ARRAY ARRAY['RETURN NULL = $%s AS v','RETURN $%s = (NULL) AS v',
            'RETURN CASE NULL WHEN = $%s THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v']
        LOOP
            q := format(form,sample.parameter_name);
            expected_checks := CASE WHEN form LIKE '%CASE%' THEN 2 ELSE 1 END;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
            ASSERT pg_temp.check_parameter_comparison_null_site('comparison_null_open',q,
                sample.declared,expected_checks,args),q;
            ASSERT pg_temp.check_parameter_comparison_null_site('comparison_null_open',q,
                sample.declared,expected_checks,empty_args),q;
            ASSERT (SELECT v IS NOT DISTINCT FROM CASE WHEN expected_checks = 2 THEN FALSE END
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
        PERFORM gql.request(format('SESSION RESET PARAMETER $%s',sample.parameter_name));
    END LOOP;
END $saved_parameter_null_sites$;

-- §§20.4 SR 3, 22.1 SR 5. A plain SQL NULL overriding a saved scalar
-- uses its declared type, including the scale of a saved decimal NULL.
-- The comparison literals expose that type even when every value is NULL.
DO $saved_parameter_overrides$
DECLARE
    sample record;
    saved_null boolean;
    wire record;
    form record;
    args gql.parameter[];
    empty_args constant gql.parameter[] := ARRAY[]::gql.parameter[];
    q text;
    detail text;
    guard text;
    extra integer;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('BOOLEAN',gql.pack_property_scalar(TRUE),gql.pack_null_parameter('boolean'),'TRUE'),
        ('INT32',gql.pack_property_scalar(17::integer),gql.pack_null_parameter('integer'),'17'),
        ('STRING',gql.pack_property_scalar(convert_to('ant','UTF8')),gql.pack_null_parameter('text'),'''ant'''),
        ('DECIMAL(131076,4)',gql.pack_exact_scalar(1.2500),gql.pack_null_parameter('numeric',4),'1.2500')
    ) cases(declared,seed,typed_null,literal) LOOP
        FOREACH saved_null IN ARRAY ARRAY[false,true] LOOP
            PERFORM gql.request('SESSION SET VALUE $source91 = $seed91',
                ARRAY[ROW('seed91',sample.seed)::gql.parameter]);
            IF saved_null THEN
                PERFORM gql.request('SESSION SET VALUE $source91 = NULL');
            END IF;
            guard := CASE WHEN sample.declared='BOOLEAN' THEN '''guard''' ELSE 'TRUE' END;
            PERFORM gql.request('SESSION SET VALUE $other91 = '||guard);
            FOR wire IN SELECT * FROM (VALUES (NULL::gql.property_scalar),(sample.typed_null)) w(frame) LOOP
                args := ARRAY[ROW('source91',wire.frame)::gql.parameter];
                ASSERT (SELECT v FROM gql.request('RETURN $source91 IS NULL AS v',args) t(v boolean));
                PERFORM gql.request('SESSION SET VALUE $copied91 = $source91',args);
                ASSERT (SELECT v FROM gql.request('RETURN $copied91 IS NULL AS v') t(v boolean));
                FOR form IN SELECT * FROM (VALUES
                    ('RETURN NULL = $%s AS v',1,NULL::boolean),
                    ('RETURN $%s = (NULL) AS v',1,NULL::boolean),
                    ('RETURN CASE NULL WHEN = $%s THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS v',2,false)
                ) forms(template,checks,expected) LOOP
                    q := format(form.template,'source91');
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'comparison_null_open')),q;
                    ASSERT pg_temp.check_parameter_comparison_null_site('comparison_null_open',q,
                        sample.declared,form.checks,args),q;
                    ASSERT (SELECT v IS NOT DISTINCT FROM form.expected FROM gql.request(q,args) t(v boolean)),q;
                    -- The site checker counts a saved Boolean NULL as UNKNOWN
                    -- in addition to each contextual comparison literal.
                    extra := CASE WHEN sample.declared='BOOLEAN' THEN 1 ELSE 0 END;
                    q := format(form.template,'copied91');
                    ASSERT pg_temp.check_parameter_comparison_null_site('comparison_null_open',q,
                        sample.declared,form.checks+extra,empty_args),q;
                    ASSERT (SELECT v IS NOT DISTINCT FROM form.expected FROM gql.request(q) t(v boolean)),q;
                END LOOP;
                BEGIN
                    PERFORM gql.request('SESSION SET VALUE $other91 = $source91',args);
                    RAISE EXCEPTION 'accepted incompatible override of %',sample.declared;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM='incompatible assignment to GQL session parameter "other91"',SQLERRM;
                    ASSERT detail='Status: error: syntax error or access rule violation',detail;
                END;
                ASSERT (SELECT v FROM gql.request('RETURN $other91 = '||guard||' AS v') t(v boolean));
                q := 'RETURN $source91 IS NULL AS n,$source91 = '||sample.literal||' AS same_value';
                ASSERT (SELECT n=saved_null AND same_value IS NOT DISTINCT FROM CASE WHEN NOT saved_null THEN TRUE END
                        FROM gql.request(q) t(n boolean,same_value boolean)),q;
                ASSERT pg_temp.check_parameter_comparison_null_site('comparison_null_open',
                    'RETURN NULL = $source91 AS v',sample.declared,1+CASE WHEN saved_null THEN extra ELSE 0 END,
                    empty_args),sample.declared;
                PERFORM gql.request('SESSION RESET PARAMETER $copied91');
            END LOOP;
            PERFORM gql.request('SESSION RESET PARAMETER $other91');
            PERFORM gql.request('SESSION RESET PARAMETER $source91');
        END LOOP;
    END LOOP;
END $saved_parameter_overrides$;

-- §22.1 SR 5 d). One entry must serve all references. Do not pick
-- a new type for a dead arm, for an empty input or for a child.
DO $saved_parameter_mixed$
DECLARE
    saved text;
    q text;
    args constant gql.parameter[] := ARRAY[ROW('saved_p',NULL)::gql.parameter];
    decimals constant gql.parameter[] := ARRAY[ROW('saved_d',NULL)::gql.parameter];
    detail text;
BEGIN
    FOREACH saved IN ARRAY ARRAY['TRUE','''ant'''] LOOP
        PERFORM gql.request('SESSION SET VALUE $saved_p = '||saved);
        FOREACH q IN ARRAY ARRAY[
            'RETURN $saved_p IS TRUE AS b,CHAR_LENGTH($saved_p) IS NULL AS n',
            'RETURN CHAR_LENGTH($saved_p) IS NULL AS b,$saved_p IS TRUE AS n',
            'RETURN CASE WHEN TRUE THEN TRUE ELSE CHAR_LENGTH($saved_p) IS NULL END AS b,$saved_p IS TRUE AS n',
            'MATCH (:MissingOverride) RETURN $saved_p IS TRUE AS b,CHAR_LENGTH($saved_p) IS NULL AS n',
            'RETURN $saved_p IS TRUE AS b,EXISTS { MATCH (:MissingOverride) RETURN CHAR_LENGTH($saved_p) AS len } AS n'
        ] LOOP
            BEGIN
                PERFORM FROM gql.request(q,args) t(b boolean,n boolean);
                RAISE EXCEPTION 'incompatible uses of a saved scalar were accepted in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: syntax error or access rule violation',detail;
            END;
        END LOOP;
        -- A preceding SET in the same request takes precedence.
        PERFORM gql.request('SESSION SET VALUE $saved_p = '||saved||
            ' SESSION SET VALUE $saved_copy = $saved_p',args);
        ASSERT (SELECT v FROM gql.request('RETURN $saved_copy = '||saved||' AS v') t(v boolean));
        PERFORM gql.request('SESSION RESET PARAMETER $saved_p SESSION RESET PARAMETER $saved_copy');
    END LOOP;

    FOREACH saved IN ARRAY ARRAY['42.00','42.00 SESSION SET VALUE $saved_d = NULL'] LOOP
        PERFORM gql.request('SESSION SET VALUE $saved_d = '||saved||' SESSION SET VALUE $dst_d = 1.0');
        ASSERT (SELECT v=7 AND scale(v)=2 FROM gql.request(
            'RETURN COALESCE($saved_d,7) AS v',decimals) t(v numeric));
        PERFORM gql.request('SESSION SET VALUE $dst_d = $saved_d SESSION SET VALUE $new_d = $saved_d',decimals);
        ASSERT (SELECT v=7 AND scale(v)=1 AND w=7 AND scale(w)=2 FROM gql.request(
            'RETURN COALESCE($dst_d,7) AS v,COALESCE($new_d,7) AS w') t(v numeric,w numeric));
        PERFORM gql.request('SESSION RESET PARAMETER $saved_d SESSION RESET PARAMETER $dst_d SESSION RESET PARAMETER $new_d');
    END LOOP;
END $saved_parameter_mixed$;
-- The GG02 control keeps the same JSONB carrier for two different
-- declared types. Empty input must not erase either declaration.
CREATE FUNCTION pg_temp.property_sort_keys(text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_property_sort_keys' LANGUAGE C STRICT;
DO $property_sort_keys$
DECLARE
    label text;
    q text;
BEGIN
    FOREACH label IN ARRAY ARRAY['Probe','OtherProbe'] LOOP
        q := 'MATCH (n:'||label||') ORDER BY n.flag,n.word DESC RETURN n.flag AS b,n.word AS s ORDER BY s,b';
        ASSERT pg_temp.property_sort_keys(q),q;
        ASSERT (SELECT count(*) = CASE WHEN label='Probe' THEN 1 ELSE 0 END
                   AND count(*) FILTER (WHERE b='true'::jsonb AND s='"ant"'::jsonb)=count(*)
                FROM gql.request('USE comparison_null_closed '||q) t(b jsonb,s jsonb)),q;
    END LOOP;
END $property_sort_keys$;
ROLLBACK;

-- §21.2 SR 67. A local singleton retains its reference declaration in
-- comparison contexts even when the evaluator uses a graph-local ID.
BEGIN;
DO $reference_null_sites$
DECLARE
    fixture record;
    choice record;
    q text;
    args gql.parameter[];
    result record;
BEGIN
    PERFORM gql.request('CREATE GRAPH reference_null_open ANY');
    PERFORM gql.request('SESSION SET GRAPH reference_null_open');
    PERFORM gql.request('INSERT (:Head)-[:Link]->(:Tail)');
    FOR fixture IN SELECT * FROM (VALUES
        ('(NULL) = n','NODE',1,NULL::boolean),
        ('n = (NULL)','NODE',1,NULL),
        ('e < NULL','EDGE',1,NULL),
        ('(NULL) = COALESCE(n,m)','NODE',1,NULL),
        ('(CASE WHEN FALSE THEN e END) = (NULL)','EDGE',1,NULL),
        ('NULLIF((NULL),n)','NODE',1,NULL),
        ('NULLIF(e,(NULL)) IS NULL','EDGE',1,FALSE),
        ('NULLIF(NULLIF(n,NULL),(NULL)) IS NULL','NODE',2,FALSE),
        ('(CASE WHEN FALSE THEN NULLIF(e,(NULL)) ELSE e END) IS NULL','EDGE',1,FALSE),
        ('COALESCE(NULLIF(e,(NULL)),e) IS NULL','EDGE',1,FALSE),
        ('(CASE n WHEN n THEN NULLIF(e,NULL) ELSE e END) IS NULL','EDGE',1,FALSE),
        ('NULLIF(COALESCE(NULLIF(e,(NULL)),e),(NULL)) = NULL','EDGE',3,NULL),
        ('COALESCE((NULL),e) IS NULL','',0,FALSE),
        ('CASE NULL WHEN = n, = m THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END','NODE',2,FALSE),
        ('CASE NULL WHEN IS NULL THEN TRUE WHEN = e THEN FALSE WHEN NULL THEN FALSE ELSE FALSE END','EDGE',2,TRUE),
        ('CASE e WHEN = (NULL) THEN TRUE ELSE FALSE END','EDGE',1,FALSE),
        ('CASE NULL WHEN e THEN TRUE WHEN n THEN TRUE WHEN NULL THEN TRUE ELSE FALSE END','',0,FALSE),
        ('CASE NULL WHEN n THEN TRUE WHEN 17 THEN TRUE WHEN NULL THEN TRUE ELSE FALSE END','',0,FALSE)
    ) AS cases(comparison,declared,checked,result) LOOP
        q := 'MATCH (n:Head)-[e:Link]->(m:Tail) RETURN '||fixture.comparison||' AS v';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'reference_null_open'),q;
        ASSERT pg_temp.check_comparison_null_sites('reference_null_open',q,fixture.declared,fixture.checked),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM fixture.result FROM gql.request(q) t(v boolean)),q;
    END LOOP;

    FOR fixture IN VALUES ('WHERE (NULL) = n','NODE'),('WHERE e = (NULL)','EDGE') LOOP
        q := 'MATCH (n:Head)-[e:Link]->(m:Tail) '||fixture.column1||' RETURN TRUE AS v';
        ASSERT pg_temp.check_comparison_null_sites('reference_null_open',q,fixture.column2,1),q;
        ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    q := 'OPTIONAL MATCH (n:Absent)-[e:Link]->(m:Tail) RETURN (NULL) = e AS v';
    ASSERT pg_temp.check_comparison_null_sites('reference_null_open',q,'EDGE',1),q;
    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL) FROM gql.request(q) t(v boolean)),q;
    q := 'OPTIONAL MATCH (n:Absent)-[e:Link]->(m:Tail) RETURN COALESCE(NULLIF(e,(NULL)),e) IS NULL AS v';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[10],'reference_null_open'),q;
    ASSERT pg_temp.check_comparison_null_sites('reference_null_open',q,'EDGE',1),q;
    ASSERT (SELECT count(*)=1 AND bool_and(v) FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (n:Absent)-[e:Link]->(m:Tail) RETURN n = (NULL) AS v';
    ASSERT pg_temp.check_comparison_null_sites('reference_null_open',q,'NODE',1),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;

    q := 'MATCH (n:Head) RETURN (NULL) = GRAPH_ID(n) AS v';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'reference_null_open',jsonb_build_array(jsonb_build_array('PGGQL_GRAPH_ID',strpos(q,'GRAPH_ID')))),q;
    ASSERT pg_temp.check_comparison_null_sites('reference_null_open',q,'',0),q;

    -- The inner plan must retain the declaration of the original MATCH binding.
    FOR fixture IN SELECT * FROM (VALUES
        ('MATCH (n:Head)-[e:Link]->(m:Tail)',
         'MATCH (a:Tail) WHERE (NULL) = n RETURN TRUE AS v','NODE',1,1,FALSE),
        ('MATCH (n:Head)-[e:Link]->(m:Tail)',
         'MATCH (a:Tail) WHERE (NULL) = a RETURN TRUE AS v','NODE',1,1,FALSE),
        ('MATCH (n:Head)-[e:Link]->(m:Tail)',
         'MATCH (a:Tail) RETURN CASE e WHEN = (NULL) THEN TRUE ELSE FALSE END AS v','EDGE',1,1,TRUE),
        ('MATCH (n:Head)-[e:Link]->(m:Tail)',
         'MATCH (a:Tail) WHERE CASE NULL WHEN = e THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END RETURN TRUE AS v',
         'EDGE',2,1,FALSE),
        ('MATCH (n:Head)-[e:Link]->(m:Tail)',
         'MATCH (a:Tail) RETURN EXISTS { MATCH (b:Head) WHERE n = NULL RETURN TRUE AS u } AS v','NODE',1,1,TRUE),
        ('MATCH (n:Head)-[e:Link]->(m:Tail)',
         'MATCH (a:Tail) RETURN EXISTS { MATCH (b:Head) WHERE a = NULL RETURN TRUE AS u } AS v','NODE',1,1,TRUE),
        ('OPTIONAL MATCH (n:Absent)-[e:Link]->(m:Tail)',
         'MATCH (a:Tail) WHERE e = NULL RETURN TRUE AS v','EDGE',1,1,FALSE),
        ('MATCH (n:Absent)',
         'MATCH (a:Tail) WHERE n = NULL RETURN TRUE AS v','NODE',1,0,FALSE),
        ('MATCH (n:Head)',
         'MATCH (a:Absent) WHERE n = NULL RETURN TRUE AS v','NODE',1,1,FALSE)
    ) AS cases(prefix,body,declared,checked,nrows,result) LOOP
        q := fixture.prefix || ' RETURN EXISTS { ' || fixture.body || ' } AS v';
        ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(fixture.prefix,'MATCH'),strpos(q,'MATCH (a:')])
           AND pg_temp.check_heading_flags(q,ARRAY[strpos(fixture.prefix,'MATCH'),strpos(q,'MATCH (a:')],'reference_null_open'),q;
        ASSERT pg_temp.check_comparison_null_sites('reference_null_open',q,fixture.declared,fixture.checked),q;
        ASSERT (SELECT count(*) = fixture.nrows AND (fixture.nrows = 0 OR bool_and(v = fixture.result))
                FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    q := 'MATCH (n:Head) RETURN EXISTS { MATCH (a:Tail) WHERE (NULL) = GRAPH_ID(n) RETURN TRUE AS v } AS v';
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (a:Tail)')],'reference_null_open',
        jsonb_build_array(jsonb_build_array('PGGQL_GRAPH_ID',strpos(q,'GRAPH_ID')))),q;
    ASSERT pg_temp.check_comparison_null_sites('reference_null_open',q,'',0),q;

    FOR fixture IN SELECT * FROM (VALUES
        (gql.pack_node_reference('reference_null_open',
             (SELECT id FROM reference_null_open.nodes WHERE 'Head'=ANY(labels)))::gql.property_scalar,FALSE),
        (gql.pack_edge_reference('reference_null_open',
             (SELECT id FROM reference_null_open.edges WHERE label='Link'))::gql.property_scalar,FALSE),
        (gql.pack_null_parameter('gql.node_reference'),TRUE),
        (gql.pack_null_parameter('gql.edge_reference'),TRUE),
        (NULL::gql.property_scalar,TRUE)
    ) AS cases(value,is_null) LOOP
        args := ARRAY[ROW('p',fixture.value)::gql.parameter];
        q := 'RETURN (NULL) = $p AS a, $p = NULL AS b, '||
             'CASE NULL WHEN = $p THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END AS c, '||
             'NULLIF($p,(NULL)) IS NULL AS d';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'reference_null_open')),q;
        SELECT * INTO STRICT result FROM gql.request(q,args) t(a boolean,b boolean,c boolean,d boolean);
        ASSERT result.a IS NULL AND result.b IS NULL AND result.c IS FALSE AND
            result.d IS NOT DISTINCT FROM fixture.is_null,q;
        q := 'MATCH (n:Head) RETURN EXISTS { MATCH (a:Tail) '||
             'WHERE CASE NULL WHEN = $p THEN TRUE ELSE FALSE END RETURN TRUE AS v } AS v';
        ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (a:Tail)')])
           AND pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (a:Tail)')],'reference_null_open'),q;
        ASSERT (SELECT v IS FALSE FROM gql.request(q,args) t(v boolean)),q;
    END LOOP;

    FOR fixture IN SELECT * FROM (VALUES
        (gql.pack_node_reference('reference_null_open',
             (SELECT id FROM reference_null_open.nodes WHERE 'Head'=ANY(labels)))::gql.property_scalar,
         'gql.node_reference'::regtype,'n'),
        (gql.pack_edge_reference('reference_null_open',
             (SELECT id FROM reference_null_open.edges WHERE label='Link'))::gql.property_scalar,
         'gql.edge_reference'::regtype,'e')
    ) AS cases(value,carrier,variable) LOOP
        args := ARRAY[ROW('p',fixture.value)::gql.parameter,
                      ROW('q',gql.pack_null_parameter(fixture.carrier))::gql.parameter];
        FOR choice IN VALUES
            ('COALESCE($p,$q)',TRUE),
            ('COALESCE(NULL,$p)',TRUE),
            ('COALESCE($p,(NULL))',TRUE),
            ('COALESCE('||repeat('(NULL),',520)||'$p,$p)',TRUE),
            ('CASE WHEN $p IS NOT NULL THEN $p ELSE $q END',TRUE),
            ('CASE FALSE WHEN TRUE THEN $q ELSE $p END',TRUE),
            ('CASE WHEN TRUE THEN NULL ELSE $p END',FALSE),
            ('CASE WHEN (NULL) IS NOT NULL THEN (NULL) ELSE $p END',TRUE),
            ('CASE WHEN FALSE THEN $p END',FALSE),
            ('NULLIF($p,$p)',FALSE),
            ('NULLIF($p,$q)',TRUE),
            ('COALESCE(NULLIF($p,$p),CASE WHEN TRUE THEN $p END)',TRUE)
        LOOP
            q := format('RETURN %1$s AS v, (NULL) = (%1$s) AS l, (%1$s) = NULL AS r',
                        choice.column1);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'reference_null_open')),q;
            EXECUTE format('SELECT gql.property_scalar_send(v) AS v,l,r
                            FROM gql.request($1,$2) t(v %s,l boolean,r boolean)',
                           fixture.carrier)
                INTO STRICT result USING q,args;
            ASSERT result.l IS NULL AND result.r IS NULL AND result.v IS NOT DISTINCT FROM
                CASE WHEN choice.column2 THEN gql.property_scalar_send(fixture.value) END,q;
        END LOOP;
        FOR choice IN VALUES
            ('MATCH (n:Head)-[e:Link]->(m:Tail)',1),
            ('OPTIONAL MATCH (n:Absent)-[e:Link]->(m:Tail)',1),
            ('MATCH (n:Absent)-[e:Link]->(m:Tail)',0)
        LOOP
            q := format('%s RETURN COALESCE(%s,$p) AS v',choice.column1,fixture.variable);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN choice.column1 LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END) AND
                pg_temp.check_heading_flags(q, CASE WHEN choice.column1 LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END,'reference_null_open'),q;
            EXECUTE format('SELECT count(*) AS n,
                    count(*) FILTER (WHERE gql.property_scalar_send(v)=gql.property_scalar_send($3)) AS matched
                    FROM gql.request($1,$2) t(v %s)',fixture.carrier)
                INTO STRICT result USING q,args,fixture.value;
            ASSERT result.n=choice.column2 AND result.matched=result.n,q;
            q := format('%s RETURN (NULL) = MIN(COALESCE(%s,$p)) AS l, MAX($q) = NULL AS r, ' ||
                        'CASE NULL WHEN = MIN($p) THEN TRUE WHEN = (NULL) THEN TRUE ELSE FALSE END AS c, ' ||
                        'CASE $q WHEN = MAX($p) THEN TRUE WHEN = NULL THEN TRUE ELSE FALSE END AS t',
                        choice.column1,fixture.variable);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN choice.column1 LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END) AND
                pg_temp.check_heading_flags(q, CASE WHEN choice.column1 LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[10] END,'reference_null_open'),q;
            ASSERT (SELECT count(*)=choice.column2 AND
                           count(*) FILTER (WHERE l IS NULL AND r IS NULL AND c IS FALSE AND t IS FALSE)=count(*)
                    FROM gql.request(q,args) t(l boolean,r boolean,c boolean,t boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH minimum');
END $reference_null_sites$;

-- §20.9 GR 3. A unit reduction keeps at most one nonnull value.
-- Check short expressions and compiled conditions with the same inputs.
-- Use typed parameters so no MATCH or optional grouping is required.
DO $unit_ranges$
DECLARE
    high constant numeric := (repeat('9',131072)||'.'||repeat('9',16383))::numeric;
    small constant numeric := 1e-16383::numeric;
    label_text constant bytea := convert_to(repeat('猫',131072),'UTF8');
    item record;
    args gql.parameter[];
    fn text;
    qual text;
    agg text;
    test text;
    q text;
    arms integer;
    result boolean;
    detail text;
    expected text;
    checked integer := 0;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH reference_null_open');
    FOR item IN SELECT * FROM (VALUES
        ('upper',gql.pack_exact_scalar(high),'$x'),
        ('lower',gql.pack_exact_scalar(-high),'$x'),
        ('tiny',gql.pack_exact_scalar(small),'$x'),
        ('large',gql.pack_property_scalar('1.7976931348623157e308'::float8),'$x'),
        ('subnormal',gql.pack_property_scalar('5e-324'::float8),'$x'),
        ('integer',gql.pack_property_scalar('-2147483648'::integer),'$x'),
        ('long',gql.pack_property_scalar('-9223372036854775808'::bigint),'$x'),
        ('text',gql.pack_property_scalar(label_text),'$x'),
        ('nul',gql.pack_property_scalar(decode(repeat('00f09f9982',65536),'hex')),'$x'),
        ('blank',gql.pack_property_scalar(label_text),'$x || '' '''),
        ('overs',gql.pack_property_scalar(label_text),'$x || ''X'''),
        ('overf',gql.pack_property_scalar(1e308::float8),'$x*1e308'),
        ('overn',gql.pack_exact_scalar(high),'$x+1'),
        ('absent',gql.pack_exact_scalar(small),'NULLIF($x,$x)*(1/2)'),
        ('negative',gql.pack_exact_scalar(small),'-$x*(2/2)'),
        ('other',gql.pack_exact_scalar(small),'NULLIF(($x*(1/2)),$x)'),
        ('node',gql.pack_node_reference('reference_null_open',
            (SELECT id FROM reference_null_open.nodes WHERE 'Head'=ANY(labels)))::gql.property_scalar,'$x'),
        ('edge',gql.pack_edge_reference('reference_null_open',
            (SELECT id FROM reference_null_open.edges WHERE label='Link'))::gql.property_scalar,'$x'),
        ('node-null',gql.pack_null_parameter('gql.node_reference'),'$x'),
        ('edge-null',gql.pack_null_parameter('gql.edge_reference'),'$x'),
        ('bool',gql.pack_property_scalar(TRUE),'$x'),
        ('bool-null',gql.pack_null_parameter('boolean'),'$x')
    ) t(tag,data,operand) LOOP
        args := ARRAY[ROW('x',item.data)::gql.parameter];
        FOREACH fn IN ARRAY ARRAY['COUNT','MIN','MAX','SUM','AVG'] LOOP
            CONTINUE WHEN fn IN ('SUM','AVG') AND item.tag IN ('text','nul','blank','overs',
                'node','edge','node-null','edge-null','bool','bool-null');
            FOREACH qual IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                agg := fn||'('||qual||item.operand||')';
                test := CASE
                    WHEN fn='COUNT' AND item.tag IN ('absent','node-null','edge-null','bool-null')
                        THEN agg||'=0'
                    WHEN fn='COUNT' THEN agg||'=1'
                    WHEN item.tag IN ('absent','node-null','edge-null','bool-null') THEN agg||' IS NULL'
                    WHEN item.tag='negative' THEN agg||'=-$x'
                    WHEN item.tag='other' THEN agg||'>0'
                    WHEN item.tag IN ('text','nul','blank','overs') THEN 'CHAR_LENGTH('||agg||')=131072'
                    ELSE agg||'=$x' END;
                FOREACH arms IN ARRAY ARRAY[0,260] LOOP
                    q := 'RETURN CASE '||repeat('WHEN FALSE THEN FALSE WHEN FALSE THEN TRUE ',arms)||
                         'WHEN '||test||' THEN TRUE ELSE FALSE END AS v';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                           NOT EXISTS (SELECT FROM gql.flag(q,'reference_null_open')),test;
                    -- Concatenation fails in the argument even for COUNT.
                    -- A tiny nonzero product reaches the SQL numeric boundary
                    -- or the compiled multiplication before this CASE finishes.
                    expected := CASE WHEN item.tag='overs' THEN '22001'
                        WHEN item.tag IN ('overf','overn') OR
                            (item.tag='other' AND (arms>0 OR fn<>'COUNT')) THEN '22003' END;
                    BEGIN
                        SELECT v INTO STRICT result FROM gql.request(q,args) t(v boolean);
                        ASSERT expected IS NULL,test;
                        ASSERT result IS TRUE,test;
                    EXCEPTION WHEN string_data_right_truncation OR numeric_value_out_of_range THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                        ASSERT expected IS NOT NULL AND SQLSTATE=expected,test;
                        ASSERT detail=CASE WHEN expected='22001'
                            THEN 'Status: error: data exception - string data, right truncation'
                            ELSE 'Status: error: data exception - numeric value out of range' END,test;
                    END;
                    checked := checked+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT checked=540,checked;
    PERFORM gql.request('SESSION SET GRAPH minimum');
END $unit_ranges$;
ROLLBACK;

-- §21.2 SR 67 and §4.17.4.3. A SQL NULL alone cannot distinguish an
-- inferred material type from a nullable type or identify a reference.
DO $null_sites$
DECLARE
    atom record;
    choice record;
    item record;
    q text;
BEGIN
    FOR atom IN SELECT * FROM (VALUES
        ('TRUE','BOOLEAN DATA'),('''s''','STRING DATA'),
        ('1','EXACT NUMERIC DATA'),('1e0','FLOAT NUMERIC DATA')
    ) a(term,base) LOOP
        FOR choice IN SELECT * FROM (VALUES
            ('%1$s',false),
            ('COALESCE(NULL,%1$s)',true),
            ('CASE WHEN TRUE THEN %1$s ELSE %1$s END',false),
            ('CASE WHEN TRUE THEN %1$s END',true),
            ('NULLIF(%1$s,NULL)',true),
            ('MIN(%1$s)',false),
            ('MAX(CASE WHEN TRUE THEN %1$s ELSE %1$s END)',false),
            ('MIN(COALESCE(NULL,%1$s))',true)
        ) c(body,nullable) LOOP
            q := 'RETURN '||format(choice.body,atom.term)||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT pg_temp.null_site(q,atom.base,choice.nullable),q;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['NULL','UNKNOWN','COALESCE(NULL,NULL)',
            'CASE WHEN FALSE THEN (NULL) ELSE (NULL) END','MIN(COALESCE(NULL,NULL))',
            'MIN(CASE WHEN FALSE THEN (NULL) ELSE (NULL) END)','MAX(NULLIF(NULL,1))',
            'MAX(CASE WHEN FALSE THEN TRUE END)','CASE WHEN TRUE THEN UNKNOWN ELSE FALSE END'] LOOP
        q := 'RETURN '||q||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT pg_temp.null_site(q,'BOOLEAN DATA',true),q;
        ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- The second MATCH inherits a mandatory n, but may add NULL for m and e.
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN TRUE THEN n END','NODE REFERENCE',true,true),
        ('CASE WHEN TRUE THEN e END','EDGE REFERENCE',true,true),
        ('CASE WHEN TRUE THEN n ELSE n END','NODE REFERENCE',false,false),
        ('CASE WHEN FALSE THEN n ELSE m END','NODE REFERENCE',false,true),
        ('CASE 1 WHEN 1 THEN e ELSE e END','EDGE REFERENCE',false,true),
        ('COALESCE(NULL,n)','NODE REFERENCE',true,true),
        ('COALESCE((NULL),n)','NODE REFERENCE',true,true),
        ('CASE WHEN (NULL) IS NOT NULL THEN (NULL) ELSE n END','NODE REFERENCE',true,true),
        ('COALESCE(n,NULL)','NODE REFERENCE',true,true),
        ('COALESCE(n,(NULL))','NODE REFERENCE',true,true),
        ('CASE WHEN n IS NOT NULL THEN n ELSE (NULL) END','NODE REFERENCE',true,true),
        ('COALESCE(NULL,m)','NODE REFERENCE',true,true),
        ('COALESCE(NULL,e)','EDGE REFERENCE',true,true),
        ('COALESCE(e,(NULL))','EDGE REFERENCE',true,true),
        ('COALESCE(m,n)','NODE REFERENCE',false,true),
        ('COALESCE(n,m)','NODE REFERENCE',false,true),
        ('COALESCE(CASE WHEN FALSE THEN n END,m)','NODE REFERENCE',true,true),
        ('MAX(CASE WHEN TRUE THEN n ELSE n END)','NODE REFERENCE',false,false),
        ('MIN(CASE WHEN TRUE THEN e END)','EDGE REFERENCE',true,true),
        ('MIN(COALESCE(NULL,e))','EDGE REFERENCE',true,true)
    ) a(expr,base,mandatory,outer_match) LOOP
        q := 'MATCH (n)-[e]->(m) RETURN '||item.expr||' AS v';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT pg_temp.null_site('USE minimum '||q,item.base,item.mandatory),q;
        q := 'MATCH (n) OPTIONAL MATCH (n)-[e]->(m) RETURN '||item.expr||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT pg_temp.null_site('USE minimum '||q,item.base,item.outer_match),q;
    END LOOP;
    q := 'MATCH (n)-[e]->(m) RETURN COALESCE('||repeat('NULL,',520)||'n,m) AS v';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'minimum'),q;
    ASSERT pg_temp.null_site('USE minimum '||q,'NODE REFERENCE',true),q;
END $null_sites$;

-- §§20.7 SR 1, 3–5, 21.2 SR 67 and 22.19 SR 5. Inspect the GQL
-- heading before the SQL column declaration can hide a type mismatch.
DO $coalesce_result_types$
DECLARE
    atom record;
    choice record;
    null_arm text;
    expr text;
    q text;
    actual jsonb;
BEGIN
    FOR atom IN SELECT * FROM (VALUES
        ('TRUE','UNKNOWN','BOOLEAN DATA','boolean','true'::jsonb),
        ('''sand''','CASE WHEN FALSE THEN ''sand'' END','STRING DATA','text','"sand"'::jsonb),
        ('1','CASE WHEN FALSE THEN 1 END','EXACT NUMERIC DATA','numeric','1'::jsonb),
        ('1e0','CASE WHEN FALSE THEN 1e0 END','FLOAT NUMERIC DATA','float8','1'::jsonb)
    ) a(material,typed_null,family,carrier,expected) LOOP
        FOR choice IN SELECT * FROM (VALUES
            ('COALESCE(%1$s,%1$s)','CASE WHEN %1$s IS NOT NULL THEN %1$s ELSE %1$s END',false),
            ('COALESCE(%2$s,%1$s)','CASE WHEN (%2$s) IS NOT NULL THEN %2$s ELSE %1$s END',true),
            ('COALESCE(%1$s,%2$s)','CASE WHEN %1$s IS NOT NULL THEN %1$s ELSE %2$s END',true),
            ('COALESCE(%1$s,%2$s,%2$s)',
             'CASE WHEN %1$s IS NOT NULL THEN %1$s
                   ELSE CASE WHEN (%2$s) IS NOT NULL THEN %2$s ELSE %2$s END END',true)
        ) c(abbreviated,expanded,nullable) LOOP
            FOREACH null_arm IN ARRAY ARRAY['NULL','(NULL)',atom.typed_null] LOOP
                FOREACH expr IN ARRAY ARRAY[
                    format(choice.abbreviated,atom.material,null_arm),
                    format(choice.expanded,atom.material,
                           CASE WHEN null_arm='NULL' THEN '(NULL)' ELSE null_arm END)
                ] LOOP
                    q := 'RETURN '||expr||' AS v';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                    ASSERT pg_temp.null_site(q,atom.family,choice.nullable),q;
                    ASSERT pg_temp.null_site('USE minimum MATCH (:Missing) '||q,atom.family,choice.nullable),q;
                    EXECUTE format('SELECT to_jsonb(v) FROM gql.request($1) t(v %s)',atom.carrier)
                        INTO STRICT actual USING q;
                    ASSERT actual IS NOT DISTINCT FROM atom.expected,q;
                END LOOP;
            END LOOP;
        END LOOP;
        FOREACH expr IN ARRAY ARRAY[
            format('CASE WHEN NULL IS NOT NULL THEN NULL ELSE %s END',atom.material),
            format('CASE WHEN %1$s IS NOT NULL THEN %1$s ELSE NULL END',atom.material)
        ] LOOP
            q := 'RETURN '||expr||' AS v';
            ASSERT pg_temp.null_site(q,atom.family,true),q;
            EXECUTE format('SELECT to_jsonb(v) FROM gql.request($1) t(v %s)',atom.carrier)
                INTO STRICT actual USING q;
            ASSERT actual IS NOT DISTINCT FROM atom.expected,q;
        END LOOP;
        -- Both material ends survive compaction even when every NULL
        -- argument between them is removed from the execution plan.
        q := format('RETURN COALESCE(%1$s,%2$s%1$s) AS v',atom.material,repeat('NULL,',520));
        ASSERT pg_temp.null_site('USE minimum MATCH (:Missing) '||q,atom.family,true),q;
        EXECUTE format('SELECT to_jsonb(v) FROM gql.request($1) t(v %s)',atom.carrier)
            INTO STRICT actual USING q;
        ASSERT actual IS NOT DISTINCT FROM atom.expected,q;
    END LOOP;

    -- Static combination widens exact and approximate arms to FLOAT
    -- without narrowing the nullability of a trailing NULL result.
    FOREACH expr IN ARRAY ARRAY[
        'COALESCE(1,2e0,NULL)',
        'CASE WHEN 1 IS NOT NULL THEN 1
              ELSE CASE WHEN 2e0 IS NOT NULL THEN 2e0 ELSE (NULL) END END'
    ] LOOP
        q := 'RETURN '||expr||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT pg_temp.null_site(q,'FLOAT NUMERIC DATA',true),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM 1::float8 FROM gql.request(q) t(v float8)),q;
    END LOOP;

    -- A written CASE needs a result expression. The abbreviation
    -- already supplies value expressions, even when every value is NULL.
    FOREACH expr IN ARRAY ARRAY[
        'COALESCE(NULL,NULL,NULL)',
        'CASE WHEN NULL IS NOT NULL THEN (NULL)
              ELSE CASE WHEN NULL IS NOT NULL THEN (NULL) ELSE (NULL) END END'
    ] LOOP
        q := 'RETURN '||expr||' AS v';
        ASSERT pg_temp.null_site(q,'BOOLEAN DATA',true),q;
        ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
        q := 'RETURN ('||expr||') || ''suffix'' AS v';
        ASSERT pg_temp.null_site(q,'STRING DATA',true),q;
        ASSERT (SELECT v IS NULL FROM gql.request(q) t(v text)),q;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN CASE WHEN NULL IS NOT NULL THEN NULL ELSE NULL END AS v')
            t(v boolean);
        RAISE EXCEPTION 'all-bare CASE was accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $coalesce_result_types$;

-- §21.2 SR 67, §§19.4–5 and Table 7. An unknown operand still
-- gives a material Boolean for IS and its negation. Check descriptors
-- as well as runtime values through the public projection.
DO $predicate_nulls$
DECLARE
    term text;
    suffix text;
    predicate text;
    wrapper text;
    q text;
    expected boolean;
    actual boolean;
BEGIN
    FOREACH term IN ARRAY ARRAY['NULL','(NULL)','UNKNOWN','COALESCE(NULL,NULL)',
            'CASE WHEN FALSE THEN TRUE END','NULLIF(NULL,1)'] LOOP
        FOREACH suffix IN ARRAY ARRAY['NULL','NOT NULL','TRUE','NOT TRUE',
                                      'FALSE','NOT FALSE','UNKNOWN','NOT UNKNOWN'] LOOP
            predicate := '('||term||' IS '||suffix||')';
            FOREACH wrapper IN ARRAY ARRAY['%s','NOT %s','MIN(%s)',
                    'CASE WHEN TRUE THEN %s ELSE TRUE END','COALESCE(NULL,%s)'] LOOP
                expected := (suffix IN ('NULL','UNKNOWN','NOT TRUE','NOT FALSE')) <> (wrapper='NOT %s');
                q := format('RETURN '||wrapper||' AS v',predicate);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                ASSERT pg_temp.null_site(q,'BOOLEAN DATA',wrapper='COALESCE(NULL,%s)'),q;
                SELECT v INTO STRICT actual FROM gql.request(q) t(v boolean);
                ASSERT actual IS NOT DISTINCT FROM expected,q;
            END LOOP;
        END LOOP;
    END LOOP;
    FOREACH term IN ARRAY ARRAY['NULL=TRUE','NOT UNKNOWN','NULL IS NORMALIZED',
            'CASE WHEN FALSE THEN NULL IS NULL END','NULLIF(UNKNOWN IS UNKNOWN,TRUE)'] LOOP
        q := 'RETURN '||term||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT pg_temp.null_site(q,'BOOLEAN DATA',true),q;
        ASSERT (SELECT v IS NULL FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    FOREACH term IN ARRAY ARRAY['EXISTS { RETURN TRUE AS ok }','NOT EXISTS { RETURN TRUE AS ok }',
            'CASE WHEN TRUE THEN EXISTS { RETURN TRUE AS ok } ELSE FALSE END'] LOOP
        q := 'RETURN '||term||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT pg_temp.null_site(q,'BOOLEAN DATA',false),q;
        ASSERT (SELECT v=(term NOT LIKE 'NOT %') FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $predicate_nulls$;

-- The aggregate is a primary in each predicate. The Boolean result
-- of an IS test must not acquire the operand's nullability.
DO $aggregate_nulls$
DECLARE
    item record;
    q text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('MIN(NULL) IS NULL',true),
        ('MAX(COALESCE(NULL,NULL)) IS UNKNOWN',true),
        ('MIN(NULL) IS TRUE',false),
        ('MAX(NULL) IS NOT UNKNOWN',false),
        ('MAX(NULL)=TRUE',NULL),
        ('MIN(NULL)=1',NULL),
        ('NOT (MAX(NULL) IS FALSE)',true),
        ('MAX(CASE WHEN FALSE THEN TRUE END) IS NOT TRUE',true),
        ('MIN(NULLIF(NULL,1)) IS NOT NULL',false),
        ('COUNT(NULL) IS NULL',false),
        ('MAX(NULL) IS NORMALIZED',NULL),
        ('MAX(NULL)=MIN(NULL)',NULL),
        ('MAX(COALESCE(NULL,NULL)) IS NOT NULL',false)
    ) a(expr,expected) LOOP
        q := 'MATCH (n) RETURN '||item.expr||' AS v';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        ASSERT pg_temp.null_site('USE minimum '||q,'BOOLEAN DATA',item.expected IS NULL),q;
        ASSERT (SELECT count(*)>0 AND bool_and(v IS NOT DISTINCT FROM item.expected)
                  FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $aggregate_nulls$;

-- §§20.9 SR 5 a and 21.2 SR 67 b. COUNT declares an integer result.
-- Its value operand has an independent type even when it returns NULL.
CREATE FUNCTION pg_temp.check_count_operand_site(text,text,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_count_operand_site' LANGUAGE C STRICT;
BEGIN;
DO $count_null_operand$
DECLARE
    graph constant text := 'count_null_operand';
    input record;
    fixture record;
    arg text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH count_null_operand ANY');
    PERFORM gql.request('SESSION SET GRAPH count_null_operand');
    PERFORM gql.request('INSERT (:Counter {word: ''same''}),(:Counter {word: ''same''}),(:Counter)');
    FOR input IN SELECT * FROM (VALUES ('',1),('MATCH (:Counter) ',3),
            ('MATCH (:Missing) ',0),('OPTIONAL MATCH (:Missing) ',1)) AS i(prefix, rows) LOOP
        FOREACH arg IN ARRAY ARRAY['NULL','(NULL)','ALL NULL','ALL (NULL)',
                                   'DISTINCT NULL','DISTINCT (NULL)'] LOOP
            q := input.prefix||'RETURN COUNT('||arg||') AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,graph)),q;
            ASSERT pg_temp.check_count_operand_site(graph,q,'default'),q;
            ASSERT (SELECT count(*)=input.rows AND count(*) FILTER (WHERE v=0)=count(*)
                    FROM gql.request(q) t(v bigint)),q;
        END LOOP;
        FOR fixture IN SELECT * FROM (VALUES
            ('CASE WHEN TRUE THEN (NULL) ELSE NULL END','choice'),
            ('ALL CASE WHEN TRUE THEN (NULL) END','choice'),
            ('DISTINCT CASE TRUE WHEN FALSE THEN (NULL) ELSE NULL END','choice'),
            ('DISTINCT COALESCE(NULL,(NULL))','choice'),
            ('COALESCE(CASE WHEN FALSE THEN (NULL) END,(NULL))','choice'),
            ($q$ALL NULLIF(NULL,'ant')$q$,'nullif'),
            ($q$DISTINCT NULLIF((NULL),'ant')$q$,'nullif'),
            ('ALL COALESCE(NULLIF(NULL,1),NULL)','choice'),
            ('CASE WHEN TRUE THEN NULLIF((NULL),1e0) END','choice'),
            ('DISTINCT CASE 0 WHEN 0 THEN NULLIF(NULL,COALESCE(NULL,NULL)) END','choice'),
            ('COALESCE(NULL,NULLIF(NULLIF(NULL,1),NULL))','choice'),
            ('NULLIF(COALESCE(NULL,NULL),1)','nested_nullif'),
            ('ALL NULLIF(CASE 1 WHEN 1 THEN (NULL) END,1)','nested_nullif'),
            ('DISTINCT NULLIF(NULLIF(NULL,1e0),1)','nested_nullif'),
            ('CASE WHEN TRUE THEN NULLIF(NULL,1e0) ELSE 1 END','numeric_choice'),
            ('DISTINCT CASE WHEN TRUE THEN NULL ELSE 17 END','numeric_choice')
        ) cases(expression, site) LOOP
            q := input.prefix||'RETURN COUNT('||fixture.expression||') AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,graph)),q;
            ASSERT pg_temp.check_count_operand_site(graph,q,fixture.site),q;
            ASSERT (SELECT count(*)=input.rows AND count(*) FILTER (WHERE v=0)=count(*)
                    FROM gql.request(q) t(v bigint)),q;
        END LOOP;
    END LOOP;
    q := 'RETURN COUNT(*) AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,graph)),q;
    ASSERT pg_temp.check_count_operand_site(graph,q,'star'),q;
    ASSERT (SELECT v=1 FROM gql.request(q) t(v bigint)),q;
    FOREACH arg IN ARRAY ARRAY['ALL ','DISTINCT '] LOOP
        q := 'RETURN COUNT('||arg||'UNKNOWN) AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,graph)),q;
        ASSERT pg_temp.check_count_operand_site(graph,q,'unknown'),q;
        ASSERT (SELECT v=0 FROM gql.request(q) t(v bigint)),q;
        q := 'RETURN COUNT('||arg||'CAST(NULL AS STRING)) AS v';
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GA05'] AND
               ARRAY(SELECT feature_id FROM gql.flag(q,graph))=ARRAY['GA05'],q;
        ASSERT pg_temp.check_count_operand_site(graph,q,'cast'),q;
        ASSERT (SELECT v=0 FROM gql.request(q) t(v bigint)),q;
        q := 'RETURN COUNT('||arg||$q$NULLIF(CAST(NULL AS STRING),'ant')) AS v$q$;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GA05'] AND
               ARRAY(SELECT feature_id FROM gql.flag(q,graph))=ARRAY['GA05'],q;
        ASSERT pg_temp.check_count_operand_site(graph,q,'typed_nullif'),q;
        ASSERT (SELECT v=0 FROM gql.request(q) t(v bigint)),q;
        q := 'MATCH (n:Counter) RETURN COUNT('||arg||'n.word) AS v';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]) AND pg_temp.check_heading_flags(q, ARRAY[1],graph),q;
        ASSERT pg_temp.check_count_operand_site(graph,q,'property'),q;
        ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[0,1,1]::bigint[]
                FROM gql.request(q) t(v bigint)),q;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH minimum');
END $count_null_operand$;
ROLLBACK;
DROP FUNCTION pg_temp.check_count_operand_site(text,text,text);

SET client_min_messages = warning;
\set VERBOSITY sqlstate
\echo COUNT eliminates NULL with ALL and DISTINCT
DO $count_null_warnings$
BEGIN
    ASSERT (SELECT v=0 FROM gql.request('RETURN COUNT(ALL NULL) AS v') t(v bigint));
    ASSERT (SELECT v=0 FROM gql.request('RETURN COUNT(DISTINCT (NULL)) AS v') t(v bigint));
    ASSERT (SELECT v=1 FROM gql.request('RETURN COUNT(*) AS v') t(v bigint));
END $count_null_warnings$;
\set VERBOSITY default
SET client_min_messages = error;

-- §§5.3, 20.9 GR 5, 20.21 GR 1 and 21.2 SR 67. An additive
-- prefix is a separate numeric expression. All factors of the
-- current term are still primaries of the enclosing expression.
SET client_min_messages = warning;
\set VERBOSITY sqlstate
\echo null right term skips the additive prefix
DO $null_prefix$
DECLARE
    q text;
BEGIN
    FOREACH q IN ARRAY ARRAY['MIN(1/0)+MIN(NULL)', 'MIN(1/0)-MAX(NULLIF(1,1))*1',
                              'MIN(1/0)+1+MIN(COALESCE(NULL,NULL))'] LOOP
        q := 'RETURN '||q||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT pg_temp.null_site(q,'EXACT NUMERIC DATA',true),q;
        ASSERT (SELECT v IS NULL FROM gql.request(q) t(v numeric)),q;
    END LOOP;
END $null_prefix$;
\echo both factors eliminate a null
DO $null_factors$
DECLARE
    q text := 'RETURN MIN(1/0)+COUNT(NULL)*MIN(NULL) AS v';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT pg_temp.null_site(q,'EXACT NUMERIC DATA',true),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v numeric)),q;
END $null_factors$;
\set VERBOSITY default
SET client_min_messages = error;
DO $null_factor_errors$
DECLARE
    pre text;
    term text;
    q text;
BEGIN
    FOREACH pre IN ARRAY ARRAY['','MATCH (n) ','MATCH (n) RETURN DISTINCT '] LOOP
        FOREACH term IN ARRAY ARRAY['MIN(1/0)*MIN(NULL)','MAX(NULL)*MIN(1/0)',
                                     'COUNT(NULL)+MIN(NULL)*MIN(1/0)'] LOOP
            q := pre||CASE WHEN pre LIKE '%DISTINCT %' THEN '' ELSE 'RETURN ' END||term||' AS v';
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN pre LIKE 'MATCH %' THEN ARRAY[1] ELSE ARRAY[]::integer[] END),q;
            BEGIN
                PERFORM FROM gql.request(q) t(v numeric);
                RAISE EXCEPTION 'missed division by zero %',q;
            EXCEPTION WHEN SQLSTATE '22012' THEN NULL;
            END;
        END LOOP;
    END LOOP;
END $null_factor_errors$;

DROP FUNCTION pg_temp.null_site(text,text,boolean);

-- Optional bindings and statement boundaries retain the chosen type
-- even through an empty input or when a consumer is skipped.
DO $bound_nulls$
DECLARE
    prefix text;
    item text;
    q text;
    detail text;
    r record;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['RETURN NULL AS x NEXT RETURN ',
        'RETURN NULL AS y NEXT YIELD y AS x RETURN ',
        'RETURN MIN(NULL) AS x NEXT RETURN ',
        'CALL { RETURN COALESCE(NULL,NULL) AS x } RETURN ',
        'LET x=NULL RETURN ','LET x=NULLIF(NULL,1) RETURN ','LET x=COALESCE(NULL,NULL) RETURN ',
        'LET x=CASE 1 WHEN 1 THEN (NULL) END RETURN '] LOOP
        SELECT * INTO STRICT r FROM gql.request(prefix||
            'x IS UNKNOWN AS a, NOT x AS b, COALESCE(x,TRUE) AS c, COALESCE(x,7) AS d')
            t(a boolean,b boolean,c boolean,d jsonb);
        ASSERT r.a AND r.b IS NULL AND r.c AND r.d='7',prefix;
        FOREACH item IN ARRAY ARRAY['x+1','x=1','CHAR_LENGTH(x)','x||''s'''] LOOP
            q := prefix||'CASE WHEN TRUE THEN TRUE ELSE ('||item||') IS NULL END AS v';
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'lost nullable Boolean declaration in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
    END LOOP;
    q := $q$RETURN CASE WHEN FALSE THEN 's' END AS x NEXT RETURN
            CHAR_LENGTH(x) AS a,COALESCE(x,'ok') AS b,COALESCE(x,7) AS c$q$;
    SELECT * INTO STRICT r FROM gql.request(q) t(a integer,b text,c jsonb);
    ASSERT r.a IS NULL AND r.b='ok' AND r.c='7';
    FOREACH q IN ARRAY ARRAY[
        $q$RETURN CASE WHEN FALSE THEN 's' END AS x NEXT RETURN x IS UNKNOWN AS v$q$,
        $q$RETURN CASE WHEN FALSE THEN 's' END AS x NEXT RETURN (x+1) IS NULL AS v$q$,
        'RETURN LET x=NULL IN x=1 END AS v',
        'MATCH (n:NotHere) RETURN NULL AS x NEXT RETURN x=1 AS v'] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'accepted incompatible operand in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('LET x TYPED INT=NULL RETURN x+1 IS NULL AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request('RETURN LET x TYPED STRING=NULL IN CHAR_LENGTH(x) IS NULL END AS v') t(v boolean));
END $bound_nulls$;

-- Optional SESSION SET VALUE uses the same typed UNKNOWN. In a session
-- parameter it must remain distinguishable from RESET and from a number.
DO $session_truth$
DECLARE
    q text;
    detail text;
BEGIN
    PERFORM gql.request('SESSION SET VALUE $probe = UNKNOWN');
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN $probe AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('RETURN $probe IS TRUE AS v',
            ARRAY[ROW('probe', gql.pack_property_scalar(TRUE))::gql.parameter]) AS t(v boolean));
    PERFORM gql.request('SESSION SET VALUE IF NOT EXISTS $probe = 42');
    ASSERT (SELECT v FROM gql.request('RETURN $probe IS UNKNOWN AS v') AS t(v boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN $probe+1 AS v') AS t(v numeric);
        RAISE EXCEPTION 'the session parameter lost its Boolean type';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    FOREACH q IN ARRAY ARRAY['SESSION SET VALUE $probe = 42',
                             'SESSION SET VALUE $probe = ''x''',
                             'SESSION SET VALUE $probe = FALSE SESSION SET VALUE $probe = 42'] LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'accepted a non-Boolean value in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'incompatible assignment to GQL session parameter "probe"'
               AND detail = 'Status: error: syntax error or access rule violation',q;
        END;
        ASSERT (SELECT v FROM gql.request('RETURN $probe IS UNKNOWN AS v') AS t(v boolean));
    END LOOP;
    PERFORM gql.request('SESSION SET VALUE $probe = TRUE');
    ASSERT (SELECT v FROM gql.request('RETURN $probe AS v') AS t(v boolean));
    PERFORM gql.request('SESSION SET VALUE $probe = UNKNOWN');
    ASSERT (SELECT v FROM gql.request('RETURN $probe IS UNKNOWN AS v') AS t(v boolean));
    PERFORM gql.request('SESSION SET VALUE $probe = FALSE');
    ASSERT (SELECT NOT v FROM gql.request('RETURN $probe AS v') AS t(v boolean));
    PERFORM gql.request('SESSION RESET PARAMETER $probe');
    PERFORM gql.request('SESSION SET VALUE $probe = 42');
    BEGIN
        PERFORM gql.request('SESSION SET VALUE $probe = UNKNOWN');
        RAISE EXCEPTION 'a Boolean UNKNOWN replaced an exact number';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'incompatible assignment to GQL session parameter "probe"';
    END;
    ASSERT (SELECT v=42 FROM gql.request('RETURN $probe AS v') AS t(v numeric));
    PERFORM gql.request('SESSION RESET PARAMETER $probe');
END $session_truth$;

-- §7.1 SR6 and §21.2 SR67. A prior setting supplies the type of NULL,
-- even when both settings are in one request. RESET forgets the type.
DO $session_nulls$
DECLARE
    q text;
    detail text;
BEGIN
    PERFORM gql.request('SESSION SET VALUE $probe = NULL');
    ASSERT (SELECT v FROM gql.request('RETURN $probe IS UNKNOWN AS v') AS t(v boolean));
    PERFORM gql.request('SESSION SET VALUE $probe = TRUE SESSION SET VALUE $probe = NULL');
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN $probe AS v') AS t(v boolean));
    PERFORM gql.request('SESSION RESET PARAMETER $probe');
    PERFORM gql.request('SESSION SET VALUE $probe = 42 SESSION SET VALUE $probe = NULL');
    PERFORM gql.request('SESSION SET VALUE $probe = NULL');
    PERFORM gql.request('SESSION SET VALUE IF NOT EXISTS $probe = 7');
    ASSERT (SELECT v IS NULL AND hit AND x=7 FROM gql.request(
            'RETURN $probe AS v, $probe+1 IS NULL AS hit, COALESCE($probe,7) AS x')
            AS t(v numeric,hit boolean,x numeric));
    ASSERT (SELECT v FROM gql.request('RETURN $probe=8 AS v',
            ARRAY[ROW('probe',gql.pack_property_scalar(8))::gql.parameter]) AS t(v boolean));
    PERFORM gql.request('SESSION SET VALUE $fraction = 1.00 SESSION SET VALUE $fraction = NULL');
    ASSERT (SELECT v=2 AND scale(v)=2 FROM gql.request('RETURN COALESCE($fraction,2) AS v')
            AS t(v numeric));
    PERFORM gql.request('SESSION SET VALUE $txt = ''foo''');
    PERFORM gql.request('SESSION SET VALUE $txt = NULL');
    PERFORM gql.request('SESSION SET GRAPH $g = minimum');
    PERFORM gql.request('SESSION SET TABLE $t = TABLE { RETURN 1 AS a }');
    FOREACH q IN ARRAY ARRAY['SESSION SET VALUE $probe = UNKNOWN',
                             'SESSION SET VALUE $txt = UNKNOWN',
                             'SESSION SET VALUE $txt = 42',
                             'SESSION SET VALUE $txt = ''bad'' SESSION SET VALUE $probe = TRUE',
                             'SESSION SET GRAPH $probe = minimum',
                             'SESSION SET TABLE $txt = TABLE { RETURN 1 AS a }',
                             'SESSION SET VALUE $g = NULL',
                             'SESSION SET VALUE $t = NULL'] LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'accepted an incompatible assignment in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT starts_with(SQLERRM,'incompatible assignment to GQL session parameter')
               AND detail = 'Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
    ASSERT (SELECT v IS NULL AND hit AND x='ok' FROM gql.request(
            'RETURN $txt AS v, $txt || ''!'' IS NULL AS hit, COALESCE($txt,''ok'') AS x')
            AS t(v text,hit boolean,x text));
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN $probe AS v') AS t(v numeric));
    PERFORM gql.request('SESSION SET VALUE $probe = 9 SESSION SET VALUE $txt = ''new''');
    ASSERT (SELECT v=9 AND x='new' FROM gql.request('RETURN $probe AS v, $txt AS x')
            AS t(v numeric,x text));
    PERFORM gql.request('SESSION RESET PARAMETER $probe SESSION RESET PARAMETER $txt
                         SESSION RESET PARAMETER $fraction SESSION RESET PARAMETER $g
                         SESSION RESET PARAMETER $t');
END $session_nulls$;

-- §4.3.5.1 IL001 and IL002. Populate through SQL and read the exact
-- boundary through the current request graph. Both edge kinds are live.
DO $cardinality$
DECLARE
    at_limit gql.property_map;
    above_limit gql.property_map;
    labels16 text[];
    bad text[];
BEGIN
    SELECT array_agg('p' || i ORDER BY i) INTO labels16 FROM generate_series(1,16) AS s(i);
    SELECT gql.pack_property_map(array_agg('p' || i ORDER BY i) FILTER (WHERE i <= 65536),
                                 array_fill(gql.pack_property_scalar(TRUE), ARRAY[65536])),
           gql.pack_property_map(array_agg('p' || i ORDER BY i),
                                 array_fill(gql.pack_property_scalar(TRUE), ARRAY[65536]) ||
                                 ARRAY[NULL]::gql.property_scalar[])
    INTO at_limit, above_limit FROM generate_series(1,65537) AS s(i);
    UPDATE minimum.nodes SET labels = '{}' WHERE cardinality(labels) = 1;
    UPDATE minimum.nodes SET labels = labels16, properties = at_limit WHERE cardinality(labels) > 0;
    UPDATE minimum.edges SET label = 'p1', properties = at_limit;
    ASSERT (SELECT count(*) = 1 FROM minimum.nodes WHERE labels = '{}');
    ASSERT (SELECT count(*) = 2 FROM gql.request('MATCH (a) RETURN TRUE AS v') AS t(v boolean));
    ASSERT (SELECT count(*) = 1 AND bool_and((gql.unpack_property_scalar(v)).truth)
            FROM gql.request('MATCH (a:p16) RETURN a.p65536 AS v') AS t(v gql.property_scalar));
    ASSERT (SELECT count(*) = 1 AND bool_and((gql.unpack_property_scalar(x)).truth AND
                                            (gql.unpack_property_scalar(y)).truth)
            FROM gql.request('MATCH (a:p1)-[e:p1]->() RETURN a.p1 AS x, e.p1 AS y')
                AS t(x gql.property_scalar, y gql.property_scalar));
    ASSERT (SELECT count(*) = 2 AND bool_and((gql.unpack_property_scalar(v)).truth)
            FROM gql.request('MATCH (a:p16)-[e:p1]-() RETURN e.p65536 AS v') AS t(v gql.property_scalar));
    FOREACH bad SLICE 1 IN ARRAY ARRAY[labels16 || ARRAY['p17'], labels16 || ARRAY['p1']] LOOP
        BEGIN
            UPDATE minimum.nodes SET labels = bad;
            RAISE EXCEPTION 'node accepted an excess label';
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
    BEGIN
        UPDATE minimum.nodes SET labels = ARRAY['p1','p1'];
        RAISE EXCEPTION 'duplicate node label';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE minimum.edges SET label = NULL;
        RAISE EXCEPTION 'edge accepted a null label';
    EXCEPTION WHEN not_null_violation THEN NULL;
    END;
    BEGIN
        UPDATE minimum.edges SET label = '';
        RAISE EXCEPTION 'edge accepted an empty label';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE minimum.nodes SET properties = above_limit;
        RAISE EXCEPTION 'node accepted a 65537th property';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE minimum.edges SET properties = above_limit;
        RAISE EXCEPTION 'edge accepted a 65537th property';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.pack_property_map(ARRAY['p1','p1'], ARRAY[gql.pack_property_scalar(TRUE), NULL]);
        RAISE EXCEPTION 'duplicate property name with NULL was accepted';
    EXCEPTION WHEN duplicate_object THEN NULL;
    END;
END $cardinality$;
SELECT gql.request('SESSION CLOSE');
SELECT gql.request('DROP GRAPH CURRENT_SCHEMA/minimum');

-- §21.3 SR22–23. User identifiers and parameters can look exactly like
-- the private names in the Lean model. Anonymous elements, a shorthand
-- EXISTS and a hidden aggregate must not introduce public columns.
BEGIN;
DO $private_names$
DECLARE
    prefix text := 'z' || repeat('a', 59);
    site text := prefix || 'aaa';
    key_name text := prefix || 'aab';
    session_name text := prefix || 'aba';
    supplied text := prefix || 'abb';
    arg gql.parameter[] := ARRAY[ROW(supplied,gql.pack_property_scalar(2))::gql.parameter];
    bound gql.parameter[];
    name text;
    q text;
    values_seen integer[];
BEGIN
    PERFORM gql.request('CREATE GRAPH '||site||' ANY');
    PERFORM gql.request('SESSION SET GRAPH '||site||' SESSION SET VALUE $'||session_name||' = 1');
    PERFORM gql.request('INSERT (:N {k:1})-[:R {k:1}]->(:N {k:2}), (:N {k:2}), (:N {k:3})');
    FOREACH name IN ARRAY ARRAY[site, key_name, session_name, supplied, prefix||'baa',
                                 prefix||'bab', prefix||'bba', prefix||'bbb', 'z'||repeat('b',62)]
    LOOP
        q := format('MATCH (%1$s:N) RETURN CAST(%1$s.k AS INT) AS %2$s ' ||
                    'GROUP BY %2$s ORDER BY COUNT(*) DESC, %2$s NEXT RETURN *', name, key_name);
        SELECT array_agg(k ORDER BY pos) INTO STRICT values_seen
            FROM ROWS FROM (gql.request(q,arg) AS (k integer)) WITH ORDINALITY t(k,pos);
        ASSERT values_seen = ARRAY[2,1,3],q;
        q := format('MATCH (%1$s:N) RETURN %1$s.k AS %2$s, ' ||
                    'EXISTS { (%1$s)-[:R {k:$%3$s}]->(:N {k:$%4$s}) } AS hit ' ||
                    'NEXT RETURN hit, %2$s = $%3$s AS expected', name, key_name, session_name, supplied);
        ASSERT (SELECT count(*)=4 AND count(*) FILTER (WHERE hit)=1
                       AND bool_and(hit IS NOT DISTINCT FROM expected)
                FROM gql.request(q,arg) AS t(hit boolean,expected boolean)),q;
    END LOOP;
    -- §21.1 SR 3. Both shorthands, anonymous property owners, and the
    -- numeric operands keep their identities beside the same public
    -- spelling used as an element binding and a parameter name.
    FOREACH name IN ARRAY ARRAY[site, 'z'||repeat('b',62)] LOOP
        bound := ARRAY[ROW(name,gql.pack_property_scalar(1))::gql.parameter];
        q := format('MATCH (%1$s:N)-[:R {k:$%1$s}]->(:N {k:2}) ' ||
            'RETURN -(%1$s.k - 2) = 1 AS %1$s, ' ||
            'EXISTS { (%1$s)-[:R {`k`:$%1$s}]->(:N {k:2}) } AS braces, ' ||
            'EXISTS ((%1$s)-[:R {k:$%1$s}]->(:Missing {`k`:2})) AS parens',name);
        ASSERT pg_temp.check_heading_flags(q,ARRAY[1]),q;
        ASSERT pg_temp.check_heading_flags(q,ARRAY[1],site),q;
        ASSERT (SELECT count(*)=1 AND bool_and(calc AND braces AND NOT parens)
                FROM gql.request(q,bound) AS t(calc boolean,braces boolean,parens boolean)),q;
        q := format('MATCH (%1$s:N)-[:R {k:$%1$s}]->(:N {k:2}) RETURN *',name);
        ASSERT (SELECT count(*)=1 AND bool_and(n IS NOT NULL)
                FROM gql.request(q,bound) AS t(n gql.node_reference)),q;
    END LOOP;
    -- The candidate is already a session parameter. Unprefixed use
    -- may not resolve to either a parameter or an implicit output slot.
    q := format('MATCH (n:N) RETURN n.k AS k GROUP BY k ORDER BY COUNT(*) NEXT RETURN %s AS v',
                session_name);
    BEGIN
        PERFORM * FROM gql.request(q,arg) AS t(v bigint);
        RAISE EXCEPTION 'implicit column escaped its scope';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH '||site);
END $private_names$;
ROLLBACK;

-- §§14.10 SR4 and 21.3 SR22–23. Inspect each generated name before
-- NEXT removes the auxiliary columns, including shared aggregate keys.
BEGIN;
CREATE FUNCTION pg_temp.check_generated_sort() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_generated_sort' LANGUAGE C;
DO $generated_sort$
DECLARE
    spelling text;
    quantifier text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH generated_sort ANY');
    PERFORM gql.request('SESSION SET GRAPH generated_sort');
    PERFORM gql.request('INSERT (:M {k:1}),(:M {k:2}),(:M {k:2})');
    ASSERT pg_temp.check_generated_sort();
    FOREACH spelling IN ARRAY ARRAY['sort1','"sort1"','`\u0073ort1`'] LOOP
        FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
            q := 'MATCH (sort0:M) RETURN '||quantifier||'CAST(sort0.k AS INT) AS '||spelling||
                 ' GROUP BY sort1 ORDER BY COUNT(*)+sort1 DESC, COUNT(*), COUNT(*) DESC, sort1 NEXT RETURN *';
            ASSERT ARRAY(SELECT v FROM gql.request(q) t(v integer))=ARRAY[2,1],q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH generated_sort');
END $generated_sort$;
ROLLBACK;

-- §21.3 SR 23 and §14.10 SR 4. Remove sort columns before crossing
-- a scope boundary, preserving the references owned by public fields.
BEGIN;
CREATE FUNCTION pg_temp.check_sort_scope() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_sort_scope' LANGUAGE C;
DO $sort_scope$
DECLARE
    label text;
    body text;
    q text;
    expected integer;
    hits integer;
BEGIN
    PERFORM gql.request('CREATE GRAPH sort_scope ANY');
    PERFORM gql.request('SESSION SET GRAPH sort_scope');
    PERFORM gql.request('INSERT (:M)-[:R]->(:M),(:M)');
    ASSERT pg_temp.check_sort_scope();
    FOREACH label IN ARRAY ARRAY['M','Absent'] LOOP
        expected := CASE WHEN label='M' THEN 3 ELSE 0 END;
        hits := CASE WHEN label='M' THEN 1 ELSE 0 END;
        -- A hidden extremum must not capture its own reference.
        body := 'MATCH (n:'||label||') RETURN COUNT(*) AS sort1 ORDER BY COUNT(n)+1, MIN(n)';
        FOREACH q IN ARRAY ARRAY[body||' NEXT RETURN sort1', 'CALL () { '||body||' } RETURN sort1'] LOOP
            ASSERT (SELECT count(*)=expected AND count(*) FILTER (WHERE v=1)=expected
                    FROM gql.request(q) t(v bigint)),q;
        END LOOP;
        -- Two public extrema enclose a scalar. Both references must
        -- survive the sort, but neither is a field of RETURN *.
        body := 'MATCH (n:'||label||')-[:R]->(m) RETURN MIN(n) AS sort1, COUNT(*) AS c, MAX(m) AS call_reference1 '
                'ORDER BY COUNT(n)+1, COUNT(n)';
        FOREACH q IN ARRAY ARRAY[body||' NEXT ', 'CALL () { '||body||' } '] LOOP
            ASSERT (SELECT count(*)=hits AND count(*) FILTER (WHERE c=1 AND a AND NOT b)=hits
                    FROM gql.request(q||'RETURN EXISTS { FILTER EXISTS { MATCH (sort1)-[:R]->() } '
                                     'RETURN TRUE AS y } AS a, EXISTS { MATCH (call_reference1)-[:R]->() } AS b, c')
                         t(a boolean,b boolean,c bigint)),q;
        END LOOP;
    END LOOP;
    ASSERT (SELECT count(*)=3 AND bool_and(ok) FROM gql.request(
        'MATCH (sort1:M) RETURN EXISTS { MATCH (m:M)
         RETURN EXISTS { MATCH (r:M) RETURN COUNT(*) AS x ORDER BY COUNT(r)+1 } AS hit
         GROUP BY hit ORDER BY COUNT(m)+1 } AS ok') t(ok boolean));
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:M) RETURN COUNT(*) AS c ORDER BY COUNT(n)+1 NEXT RETURN sort1',
        'CALL () { MATCH (n:M) RETURN COUNT(*) AS c ORDER BY COUNT(n)+1 } YIELD sort1 RETURN sort1',
        'MATCH (n:M) RETURN COUNT(*) AS c ORDER BY COUNT(n)+1 NEXT
         RETURN EXISTS { RETURN EXISTS { RETURN sort1 } AS hit } AS ok']
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'unbound sort name escaped its scope in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH sort_scope');
END $sort_scope$;
ROLLBACK;

-- §21.3 SR 23. Reject the internal prefix on public names even when
-- escaped. Its printable suffix has no special meaning to the planner.
BEGIN;
DO $private_slots$
DECLARE
    suffix text;
    bad text;
    q text;
    ref text;
    dynamic_arg gql.parameter[];
BEGIN
    PERFORM gql.request('CREATE GRAPH private_slots ANY');
    PERFORM gql.request('SESSION SET GRAPH private_slots');
    PERFORM gql.request('INSERT (a:M {k:1})-[:R]->(b:M {k:2})-[:R]->(:M {k:3})');
    FOREACH suffix IN ARRAY ARRAY['sort0','sort1','exists','yield_1_z','let_1_a',
                                  'for_table','select0','call_capture1','call_reference1',
                                  'c1','s0','si0','exists_probe_1'] LOOP
        bad := chr(1)||suffix;
        dynamic_arg := ARRAY[ROW(bad,gql.pack_property_scalar(3))::gql.parameter];
        BEGIN
            PERFORM FROM gql.request('RETURN 1 AS v',dynamic_arg) t(v numeric);
            RAISE EXCEPTION 'accepted private parameter';
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
        FOREACH ref IN ARRAY ARRAY[bad,chr(92)||'u0001'||suffix] LOOP
            q := 'RETURN 1 AS `'||ref||'`';
            BEGIN
                PERFORM FROM gql.request(q) t(v numeric);
                RAISE EXCEPTION 'accepted private identifier';
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
        END LOOP;
        -- EXISTS itself is reserved.
        IF suffix = 'exists' THEN suffix := 'exists_'; END IF;
        q := format('MATCH (%1$s) MATCH (z) YIELD z RETURN %1$s ORDER BY %1$s',suffix);
        ASSERT (SELECT count(*)=9 FROM gql.request(q) t(v gql.typed_node_value)),q;
        q := format('MATCH (%1$s) LET a=%1$s MATCH (a) RETURN *',suffix);
        ASSERT (SELECT count(*)=3 AND bool_and((a).id=(b).id)
                FROM gql.request(q) t(a gql.typed_node_value,b gql.typed_node_value)),q;
        q := format('MATCH (z), (%1$s) YIELD %1$s RETURN *',suffix);
        ASSERT (SELECT count(*)=9 FROM gql.request(q) t(a gql.typed_node_value)),q;
        q := format('MATCH (n) RETURN CAST(n.k AS INT) AS %1$s GROUP BY %1$s ORDER BY COUNT(*) DESC,%1$s NEXT RETURN *',suffix);
        ASSERT ARRAY(SELECT v FROM gql.request(q) t(v integer))=ARRAY[1,2,3],q;
    END LOOP;
    -- Repeated local ordinals must remain separate across producers,
    -- nested CALLs and EXISTS, while shared sort operands retain one value.
    ASSERT (SELECT count(*)=3 AND bool_and(ok) FROM gql.request(
        'MATCH (n:M),(m:M) WHERE n.k<m.k
         CALL (n) { RETURN n AS a }
         CALL (m) { CALL (m) { RETURN m AS picked } RETURN picked AS b }
         RETURN a=n AND b=m AND a<>b AS ok') t(ok boolean));
    ASSERT (SELECT count(*)=4 AND sum(a)=6 AND sum(b)=14 FROM gql.request(
        'CALL () { FOR a IN TABLE { RETURN 1 AS v UNION ALL RETURN 2 AS v }
                   RETURN CAST(a.v AS INT) AS a }
         CALL () { FOR b IN TABLE { RETURN 3 AS v UNION ALL RETURN 4 AS v }
                   RETURN CAST(b.v AS INT) AS b }
         RETURN a,b') t(a int,b int));
    ASSERT (SELECT count(*)=9 AND bool_and(ok) FROM gql.request(
        'MATCH (n:M) LET a=n MATCH (a) MATCH (x:M) YIELD x
         LET b=x MATCH (b) RETURN n=a AND x=b AS ok') t(ok boolean));
    ASSERT ARRAY(SELECT v FROM gql.request(
        'CALL () { MATCH (n:M) RETURN CAST(n.k AS INT) AS k GROUP BY k
                   ORDER BY COUNT(*)+k DESC,COUNT(*) DESC,k }
         RETURN k ORDER BY k DESC NEXT RETURN *') t(v integer))=ARRAY[3,2,1];
    ASSERT (SELECT n=2 FROM gql.request('MATCH -[:R]-> RETURN COUNT(*) AS n GROUP BY ()') t(n bigint));
    ASSERT (SELECT n=1 FROM gql.request(
        'MATCH -[:R]->-[:R]-> RETURN COUNT(*) AS n GROUP BY ()') t(n bigint));
    ASSERT (SELECT n=1 FROM gql.request(
        'MATCH ((:M)-[:R]->(:M))-[:R]->(:M) RETURN COUNT(*) AS n GROUP BY ()') t(n bigint));
    ASSERT (SELECT n=1 FROM gql.request(
        'MATCH (:M)-[:R]->{2}(:M) RETURN COUNT(*) AS n GROUP BY ()') t(n bigint));
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE a)=1
                   AND count(*) FILTER (WHERE b)=1 AND bool_and(b=c)
            FROM gql.request(
                'MATCH (n:M) RETURN
                 EXISTS { MATCH (n)-[:R]->(:M {k:2}) } AS a,
                 EXISTS { MATCH (n)-[:R]->(:M {k:3}) } AS b,
                 EXISTS { MATCH (m:M) WHERE m.k=n.k AND
                          EXISTS { MATCH (m)-[:R]->(:M {k:3}) } } AS c')
                t(a boolean,b boolean,c boolean));
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE a)=1
                   AND count(*) FILTER (WHERE b)=1 AND bool_and(NOT (a AND b))
            FROM gql.request(
                'MATCH (n:M) RETURN EXISTS {
                     SELECT n.k AS n FROM { SELECT TRUE AS gate1 } WHERE n.k=1 } AS a,
                 EXISTS { SELECT n.k AS n FROM { SELECT TRUE AS gate2 } WHERE
                          EXISTS { SELECT n.k AS n FROM { SELECT TRUE AS gate3 }
                                   WHERE n.k=2 } } AS b')
                t(a boolean,b boolean));
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH private_slots');
END $private_slots$;
ROLLBACK;

-- §§4.7.7 and 4.10.2.4. Leave writes enabled to catch even successful
-- reads that accidentally change the catalog, storage or session.
BEGIN;
CREATE FUNCTION pg_temp.read_image() RETURNS text[] LANGUAGE plpgsql AS $image$
DECLARE
    g record;
    r record;
    rows text[];
    image text[] := ARRAY[]::text[];
BEGIN
    FOR g IN SELECT graph_name, owner, storage_schema::regnamespace::oid AS site
             FROM gql.graphs ORDER BY graph_name LOOP
        image := array_append(image,g::text);
        IF g.graph_name IN ('read_a','read_b') THEN
            FOR r IN SELECT oid, relname, relkind FROM pg_class
                     WHERE relnamespace = g.site ORDER BY oid LOOP
                image := array_append(image,r::text);
                IF r.relkind = 'r' THEN
                    EXECUTE format('SELECT array_agg(ROW(ctid,xmin,t)::text ORDER BY ctid) FROM %s t',
                                   r.oid::regclass) INTO rows;
                    image := image || rows;
                ELSIF r.relkind = 'S' THEN
                    EXECUTE format('SELECT ARRAY[ROW(last_value,log_cnt,is_called)::text] FROM %s t',r.oid::regclass) INTO rows;
                    image := image || rows;
                END IF;
            END LOOP;
        END IF;
    END LOOP;
    RETURN image;
END $image$;
DO $read_effects$
DECLARE
    image text[];
    xid xid8;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH read_a ANY CREATE GRAPH read_b ANY');
    PERFORM gql.request('SESSION SET GRAPH read_a SESSION SET GRAPH $other = read_b ' ||
                        'SESSION SET VALUE $n = 7 SESSION SET TABLE $t = { RETURN 3 AS v } ' ||
                        'SESSION SET TIME ZONE ''+09:30''');
    PERFORM gql.request('INSERT (:N {v:7})-[:L]->(:N {v:8})');
    PERFORM gql.compact('read_a');
    PERFORM gql.request('USE read_b INSERT (:N {v:9})-[:L]->(:N {v:10})');
    ASSERT EXISTS (SELECT FROM read_a._adj_base) AND EXISTS (SELECT FROM read_b._adj_delta);
    -- Nested effects are visible after the compound operation, and a
    -- failed suffix must not publish its earlier session or catalog edits.
    ASSERT (SELECT count(*)=2 FROM read_a.nodes) AND (SELECT count(*)=2 FROM read_b.nodes);
    image := pg_temp.read_image();
    BEGIN
        PERFORM gql.request('SESSION SET GRAPH read_b SESSION SET VALUE $n = 12 ' ||
                            'SESSION SET TIME ZONE ''-04:00'' SESSION SET GRAPH $missing');
        RAISE EXCEPTION 'unbound graph parameter accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM gql.request('DROP GRAPH read_b CREATE GRAPH read_b ANY DROP GRAPH read_missing');
        RAISE EXCEPTION 'missing graph accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    ASSERT image = pg_temp.read_image();
    xid := pg_current_xact_id();
    FOREACH q IN ARRAY ARRAY[
        '{ { RETURN TRUE AS ok } }',
        'MATCH (x:N {v:7})-[:L]->(y:N) RETURN y.v = 8 AS ok',
        'RETURN EXISTS { MATCH (:N {v:$n}) } AS ok',
        'USE $other MATCH (x:N {v:9}) RETURN x.v = 9 AS ok NEXT RETURN ok',
        'USE /read_b MATCH (x:N) RETURN COUNT(*) = 2 AS ok GROUP BY ()',
        'SELECT DISTINCT TRUE AS ok FROM read_a MATCH (x:N) ORDER BY ok',
        'MATCH (a:N)-[:L]->{1,2}(b:N) RETURN b.v = 8 AS ok',
        'MATCH ANY SHORTEST WALK (a:N)-[:L]->+(b:N) RETURN b.v = 8 AS ok',
        'USE read_b MATCH TRAIL (a:N)-[:L]->+(b:N) RETURN b.v = 10 AS ok',
        'USE read_b MATCH (a:N)-[:L]->{1,2}(b:N) RETURN 1/0 AS v',
        'RETURN missing AS ok'
    ] LOOP
        IF q = 'RETURN missing AS ok' THEN
            BEGIN
                PERFORM FROM gql.request(q) AS t(ok boolean);
                RAISE EXCEPTION 'unbound variable accepted';
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
        ELSIF q LIKE '%1/0%' THEN
            BEGIN
                PERFORM FROM gql.request(q) AS t(v numeric);
                RAISE EXCEPTION 'missing runtime error';
            EXCEPTION WHEN division_by_zero THEN NULL;
            END;
        ELSIF q LIKE 'SELECT %' THEN
            ASSERT (SELECT count(*) = 1 AND bool_and(ok = 'true') FROM gql.request(q) AS t(ok jsonb)),q;
        ELSE
            ASSERT (SELECT count(*) = 1 AND bool_and(ok) FROM gql.request(q) AS t(ok boolean)),q;
        END IF;
        ASSERT (SELECT g = '"read_a"' AND h = '"read_b"' AND n = 7 AND a = '[{"v":3}]'
                FROM gql.request('RETURN CURRENT_GRAPH AS g, GRAPH $other AS h, $n AS n, TABLE $t AS a')
                AS t(g jsonb,h jsonb,n numeric,a jsonb)),q;
        ASSERT gql.session_time_zone_displacement() = '+09:30' AND pg_current_xact_id() = xid,q;
        ASSERT image = pg_temp.read_image(),q;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $read_effects$;
ROLLBACK;

-- §§19.3 and 24.2. The named open-property extension checks runtime
-- comparability and value preservation. Independent empty-heading MATCH
-- controls use typed parameters for the comparable minimum cases. Numeric
-- ranks distinguish exact 0.1 and 2^53+1 from nearby binary64 values.
BEGIN;
DO $scalar_comparison_matrix$
DECLARE
    probe record;
    q text;
    actual boolean;
    expected boolean;
    comparable boolean;
    checked int := 0;
    incompatible int := 0;
    minimum_checked int := 0;
    args gql.parameter[];
BEGIN
    PERFORM gql.request('CREATE GRAPH mandatory_comparison ANY');
    PERFORM gql.request('SESSION SET GRAPH mandatory_comparison');
    CREATE TEMP TABLE sample_comparands(key integer, domain text, precedence integer, image gql.property_scalar);
    INSERT INTO sample_comparands VALUES
        (0,'missing',NULL,NULL),
        (1,'number',1,gql.pack_property_scalar(-1)),
        (2,'number',2,gql.pack_property_scalar(0)),
        (3,'number',2,gql.pack_property_scalar('-0'::float8)),
        (4,'number',3,gql.pack_exact_scalar(0.1)),
        (5,'number',4,gql.pack_property_scalar(0.1::float8)),
        (6,'number',5,gql.pack_exact_scalar(9007199254740992)),
        (7,'number',5,gql.pack_property_scalar(9007199254740992::float8)),
        (8,'number',6,gql.pack_exact_scalar(9007199254740993)),
        (9,'number',7,gql.pack_property_scalar(9007199254740994::float8)),
        (10,'truth',0,gql.pack_property_scalar(false)),
        (11,'truth',1,gql.pack_property_scalar(true)),
        (12,'text',0,gql.pack_property_scalar(decode('610062','hex'))),
        (13,'text',1,gql.pack_property_scalar(decode('610063','hex')));
    WITH ids AS (
        INSERT INTO mandatory_comparison._ids(kind) SELECT 'n' FROM sample_comparands RETURNING id
    ), ranked AS (
        SELECT id,(row_number() OVER (ORDER BY id)-1)::int AS key FROM ids
    )
    INSERT INTO mandatory_comparison.nodes(id,labels,properties)
    SELECT ranked.id, ARRAY['Sample'||ranked.key], CASE WHEN image IS NULL
        THEN gql.pack_property_map(ARRAY[]::text[],ARRAY[]::gql.property_scalar[])
        ELSE gql.pack_property_map(ARRAY['p'], ARRAY[image]) END
    FROM ranked JOIN sample_comparands USING (key);

    FOR probe IN
        SELECT l.key AS left_key,r.key AS right_key,l.domain AS left_domain,r.domain AS right_domain,
               l.precedence AS left_rank,r.precedence AS right_rank,
               l.image AS left_image,r.image AS right_image,comparator,predicate
        FROM sample_comparands l CROSS JOIN sample_comparands r
        CROSS JOIN (VALUES ('=',false),('<>',false),('<',false),('<=',false),
                           ('>',false),('>=',false),('<',true)) ops(comparator,predicate)
        ORDER BY l.key,r.key,comparator,predicate
    LOOP
        comparable := 'missing' IN (probe.left_domain,probe.right_domain) OR probe.left_domain=probe.right_domain;
        expected := CASE probe.comparator
            WHEN '=' THEN probe.left_rank=probe.right_rank
            WHEN '<>' THEN probe.left_rank<>probe.right_rank
            WHEN '<' THEN probe.left_rank<probe.right_rank
            WHEN '<=' THEN probe.left_rank<=probe.right_rank
            WHEN '>' THEN probe.left_rank>probe.right_rank
            WHEN '>=' THEN probe.left_rank>=probe.right_rank END;
        IF probe.predicate THEN
            q := format('MATCH (l:Sample%s),(r:Sample%s) WHERE l.p %s r.p RETURN TRUE AS v',
                        probe.left_key,probe.right_key,probe.comparator);
        ELSE
            q := format('MATCH (l:Sample%s),(r:Sample%s) RETURN l.p %s r.p AS v',
                        probe.left_key,probe.right_key,probe.comparator);
        END IF;
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
        BEGIN
            IF probe.predicate THEN
                SELECT EXISTS (SELECT FROM gql.request(q) t(v boolean)) INTO actual;
                expected := expected IS TRUE;
            ELSE
                SELECT v INTO STRICT actual FROM gql.request(q) t(v boolean);
            END IF;
            ASSERT comparable AND actual IS NOT DISTINCT FROM expected,q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            ASSERT NOT comparable,q;
            incompatible := incompatible+1;
        END;
        IF comparable THEN
            args := ARRAY[
                ROW('lhs',coalesce(probe.left_image,gql.pack_null_parameter(
                    CASE probe.right_domain WHEN 'text' THEN 'text' WHEN 'number' THEN 'numeric'
                        ELSE 'boolean' END::regtype)))::gql.parameter,
                ROW('rhs',coalesce(probe.right_image,gql.pack_null_parameter(
                    CASE probe.left_domain WHEN 'text' THEN 'text' WHEN 'number' THEN 'numeric'
                        ELSE 'boolean' END::regtype)))::gql.parameter
            ];
            IF probe.predicate THEN
                q := format('MATCH (:Sample%s),(:Sample%s) WHERE $lhs %s $rhs RETURN TRUE AS v',
                            probe.left_key,probe.right_key,probe.comparator);
            ELSE
                q := format('MATCH (:Sample%s),(:Sample%s) RETURN $lhs %s $rhs AS v',
                            probe.left_key,probe.right_key,probe.comparator);
            END IF;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'mandatory_comparison')),q;
            IF probe.predicate THEN
                SELECT EXISTS (SELECT FROM gql.request(q,args) t(v boolean)) INTO actual;
            ELSE
                SELECT v INTO STRICT actual FROM gql.request(q,args) t(v boolean);
            END IF;
            ASSERT actual IS NOT DISTINCT FROM expected,q;
            minimum_checked := minimum_checked+1;
        END IF;
        checked := checked+1;
    END LOOP;
    ASSERT checked = 1372 AND incompatible = 560;
    ASSERT minimum_checked = 812;
    PERFORM gql.request('SESSION CLOSE');
END $scalar_comparison_matrix$;
ROLLBACK;

-- §§20.4 and 22.1. The same parameter type and value follow the name
-- into every candidate occurrence and into a nested fixed read.
BEGIN;
DO $parameter_domain_bindings$
DECLARE
    sample record;
    node_id gql.graphid;
    node_ids gql.graphid[];
    params gql.parameter[];
    statement text;
    expected gql.graphid[];
    row_count integer;
    cases integer := 0;
BEGIN
    PERFORM gql.request('CREATE GRAPH parambind ANY');
    PERFORM gql.request('SESSION SET GRAPH parambind');

    FOR sample IN SELECT * FROM (VALUES
        ('ParamBool', gql.pack_property_scalar(true), gql.pack_property_scalar(false)),
        ('ParamInt', gql.pack_property_scalar(-2147483648::bigint), gql.pack_property_scalar(-2147483647::bigint)),
        ('ParamExact', gql.pack_exact_scalar(9007199254740993.0150), gql.pack_exact_scalar(9007199254740993.0151)),
        ('ParamFloat', gql.pack_property_scalar('-0'::float8), gql.pack_property_scalar(0.001::float8)),
        ('ParamString', gql.pack_property_scalar(decode('610062','hex')), gql.pack_property_scalar(decode('6162','hex')))
    ) s(label, matching, other)
    LOOP
        node_ids := ARRAY[]::gql.graphid[];
        FOR i IN 1..4 LOOP
            INSERT INTO parambind._ids(kind) VALUES ('n') RETURNING id INTO node_id;
            node_ids := array_append(node_ids,node_id);
            INSERT INTO parambind.nodes(id,labels,properties)
                VALUES (node_id,ARRAY[sample.label],
                    CASE WHEN i=4 THEN gql.pack_property_map(ARRAY['id'],ARRAY[gql.pack_property_scalar(i)])
                         ELSE gql.pack_property_map(ARRAY['id','v'],ARRAY[gql.pack_property_scalar(i),
                             CASE WHEN i=3 THEN sample.other ELSE sample.matching END])
                    END);
        END LOOP;
        params := ARRAY[ROW('unused',sample.other)::gql.parameter,ROW('p',sample.matching)::gql.parameter];
        FOR statement,expected,row_count IN VALUES
            (format('MATCH (n:%s) WHERE n.v=$p RETURN n AS material_ref,TRUE AS b',sample.label),node_ids[1:2],2),
            (format('MATCH (n:%s) WHERE $p=n.v RETURN n AS material_ref,TRUE AS b',sample.label),node_ids[1:2],2),
            (format('MATCH (n:%s) RETURN n AS material_ref,(n.v=$p) IS UNKNOWN AS b',sample.label),node_ids[4:4],4),
            (format('MATCH (n:%s) RETURN n AS material_ref, EXISTS { MATCH (n:%s) WHERE $p=n.v
                              RETURN TRUE AS hit } AS b',sample.label,sample.label),node_ids[1:2],4)
        LOOP
            ASSERT pg_temp.check_heading_flags(statement,ARRAY[1]),statement;
            ASSERT (SELECT count(*)=row_count
                    AND array_agg((material_ref).id ORDER BY (material_ref).id) FILTER (WHERE b)=expected
                    FROM gql.request(statement,params) t(material_ref gql.typed_node_value,b boolean)),statement;
            cases := cases+1;
        END LOOP;
        statement := format('MATCH (n:%s) RETURN ($p=n.v) AND ($p=n.v) AS check_eq',sample.label);
        ASSERT pg_temp.check_heading_flags(statement, ARRAY[1]),statement;
        ASSERT (SELECT count(*)=4 AND count(*) FILTER (WHERE check_eq)=2 AND
                count(*) FILTER (WHERE NOT check_eq)=1 AND count(*) FILTER (WHERE check_eq IS NULL)=1
                FROM gql.request(statement,params) t(check_eq boolean)),statement;
        cases := cases+1;
    END LOOP;

    ASSERT (SELECT d=9007199254740993.0150 AND scale(d)=4 FROM gql.request(
        'RETURN $d AS d',ARRAY[ROW('d',gql.pack_exact_scalar(9007199254740993.0150))::gql.parameter])
        t(d numeric));
    ASSERT (SELECT encode(float8send(f),'hex')='8000000000000000' FROM gql.request(
        'RETURN $f AS f',ARRAY[ROW('f',gql.pack_property_scalar('-0'::float8))::gql.parameter])
        t(f float8));
    ASSERT cases=25,cases;
END $parameter_domain_bindings$;
ROLLBACK;

-- A local element name and a parameter name use separate dictionaries.
BEGIN;
DO $parameter_null_nested$
DECLARE
    params gql.parameter[] := ARRAY[
        ROW('unused',gql.pack_property_scalar(2))::gql.parameter,
        ROW('p',gql.pack_null_parameter('numeric',4))::gql.parameter
    ];
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH param_null_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH param_null_probe');
    PERFORM gql.request('INSERT (:N {v:1}), (:N {v:2})');

    q := 'MATCH (p:N) RETURN $p AS d, ((p.v=$p) AND ($p=p.v)) IS UNKNOWN AS unknown_value,
          EXISTS { MATCH (p:N) WHERE $p=p.v RETURN TRUE AS hit } AS present';
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(d IS NULL AND unknown_value AND NOT present)
            FROM gql.request(q,params) t(d numeric,unknown_value boolean,present boolean)),q;

    q := 'MATCH (p:N) WHERE $p=p.v RETURN TRUE AS hit';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q,params) t(hit boolean)),q;

    q := 'MATCH (p:N) RETURN EXISTS { MATCH (p:N) WHERE p.v IS NOT NULL AND $p IS NULL
                                      RETURN TRUE AS hit } AS present';
    ASSERT pg_temp.check_heading_flags(q,ARRAY[1]),q;
    ASSERT (SELECT count(*)=2 AND bool_and(present)
            FROM gql.request(q,params) t(present boolean)),q;
    PERFORM gql.request('SESSION RESET GRAPH');
END $parameter_null_nested$;
ROLLBACK;

-- §4.17.2 D2 and D8. The optional row supplies a dynamic binding
-- and the same-spelled parameter comes from a fixed request dictionary.
BEGIN;
DO $dynamic_optional_sites$
DECLARE
    q constant text := $gql$MATCH (n:SiteParent) OPTIONAL MATCH (n)-[:Choice]->(m:SiteChild)
        RETURN n.connected=TRUE AS is_connected,m IS NULL AS missing_child,
            m.v='yes' AS selected_yes,$m='yes' AS argument_yes,m.v=$m AS parent_equal,
            EXISTS { MATCH (m:SiteChild) WHERE m.v=$m RETURN TRUE AS witness } AS child_equal$gql$;
    argument text;
    is_yes boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH dynamic_site_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH dynamic_site_probe');
    PERFORM gql.request('INSERT (:SiteParent {connected:TRUE})-[:Choice]->(:SiteChild {v:''yes''}),
        (:SiteParent {connected:FALSE}),(:SiteChild {v:''no''})');
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;

    FOREACH argument IN ARRAY ARRAY['yes','no'] LOOP
        is_yes := argument='yes';
        ASSERT (
            WITH expected AS (
                VALUES (true,false,true,is_yes,is_yes,is_yes),
                       (false,true,NULL::boolean,is_yes,NULL::boolean,false)
            ), actual AS (
                SELECT * FROM gql.request(q,
                    ARRAY[ROW('m',gql.pack_property_scalar(convert_to(argument,'UTF8')))::gql.parameter])
                    t(is_connected boolean,missing_child boolean,selected_yes boolean,
                      argument_yes boolean,parent_equal boolean,child_equal boolean)
            )
            SELECT NOT EXISTS (
                (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                UNION ALL
                (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected))
        ),argument;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $dynamic_optional_sites$;
ROLLBACK;

-- §§20.4 SR 3 and 22.1 SR 5. A child and its parent share the request
-- dictionary. The child checks the guard type before scanning for rows.
BEGIN;
DO $parameter_child_result_types$
DECLARE
    params gql.parameter[] := ARRAY[
        ROW('p',gql.pack_null_parameter('text'))::gql.parameter,
        ROW('b',gql.pack_property_scalar(false))::gql.parameter,
        ROW('guard',gql.pack_property_scalar(true))::gql.parameter
    ];
    child_label text;
    wrong_guard gql.property_scalar;
    q text;
    message text;
BEGIN
    PERFORM gql.request('CREATE GRAPH param_child_types ANY');
    PERFORM gql.request('SESSION SET GRAPH param_child_types');
    PERFORM gql.request('INSERT (:N), (:N)');

    FOREACH child_label IN ARRAY ARRAY['N','Missing'] LOOP
        q := format('MATCH (p:N) RETURN EXISTS { MATCH (p),(m:%s) WHERE $guard
                        RETURN $b AS cb,$p AS cs } AS present,$p AS s,$b AS b', child_label);
        ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (p),')]),q;
        ASSERT (SELECT count(*)=2 AND bool_and(s IS NULL AND NOT b AND present=(child_label='N'))
                FROM gql.request(q,params) t(present bool,s gql.property_scalar,b bool)),q;
        ASSERT (SELECT count(*)=2 AND bool_and(s IS NULL AND NOT b AND present IS FALSE)
                FROM gql.request(q,params[1:2] ||
                    ROW('guard',gql.pack_null_parameter('boolean'))::gql.parameter)
                    t(present bool,s gql.property_scalar,b bool)),q;
        FOREACH wrong_guard IN ARRAY ARRAY[gql.pack_property_scalar(convert_to('true','UTF8')),
                                            gql.pack_null_parameter('text')] LOOP
            BEGIN
                PERFORM FROM gql.request(q,params[1:2] || ROW('guard',wrong_guard)::gql.parameter)
                    t(present bool,s gql.property_scalar,b bool);
                RAISE EXCEPTION 'accepted a STRING guard in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS message = MESSAGE_TEXT;
                ASSERT message LIKE '%require Boolean operands%',message;
            END;
        END LOOP;
    END LOOP;

    BEGIN
        PERFORM FROM gql.request(q,params[1:2]) t(present bool,s gql.property_scalar,b bool);
        RAISE EXCEPTION 'accepted an unbound parameter in the child';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS message = MESSAGE_TEXT;
        ASSERT message LIKE '%missing GQL parameter "guard"%',message;
    END;

    PERFORM gql.request('SESSION RESET GRAPH');
END $parameter_child_result_types$;
ROLLBACK;

-- §§20.4 SR 3, 20.7 SR 5 and 16.17. Sort a nullable STRING chosen
-- by CASE in the result heading, keeping the embedded zero in the key.
BEGIN;
DO $parameter_sort_keys$
DECLARE
    params gql.parameter[] := ARRAY[
        ROW('framed',gql.pack_property_scalar(decode('610062','hex')))::gql.parameter,
        ROW('plain',gql.pack_property_scalar(decode('6162','hex')))::gql.parameter,
        ROW('missing',gql.pack_null_parameter('text'))::gql.parameter
    ];
    choice text;
    direction text;
    q text;
    payload text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH parameter_sort_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH parameter_sort_probe');
    PERFORM gql.request('INSERT (:N {k:2}),(:N {k:3}),(:N {k:1})');

    FOREACH choice IN ARRAY ARRAY[
        'CASE WHEN n.k=1 THEN $framed WHEN n.k=2 THEN $plain ELSE $missing END',
        'CASE n.k WHEN 1 THEN $framed WHEN 2 THEN $plain ELSE $missing END'
    ] LOOP
        FOREACH direction IN ARRAY ARRAY['',' DESC'] LOOP
            q := 'MATCH (n:N) RETURN '||choice||' AS v ORDER BY v'||direction;
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
            SELECT array_agg(encode(gql.property_scalar_send(v),'hex') ORDER BY pos)
            INTO payload
            FROM ROWS FROM(gql.request(q,params) AS (v gql.property_scalar))
            WITH ORDINALITY AS t(v,pos);
            ASSERT payload IS NOT DISTINCT FROM CASE WHEN direction=''
                THEN ARRAY['14610062','146162',NULL] ELSE ARRAY[NULL,'146162','14610062'] END,q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $parameter_sort_keys$;
ROLLBACK;

-- §§20.4 SR 3, 20.9 SR 8 c). Keep a known STRING through grouping and NEXT.
BEGIN;
DO $grouped_parameter_frame$
DECLARE
    params gql.parameter[] := ARRAY[
        ROW('p',gql.pack_property_scalar(decode('610062','hex')))::gql.parameter
    ];
    q constant text := 'MATCH (n:%s) RETURN MIN($p) AS lo,MAX($p) AS hi GROUP BY ()
                        NEXT RETURN CHAR_LENGTH(lo) AS a,CHAR_LENGTH(hi) AS b';
BEGIN
    PERFORM gql.request('CREATE GRAPH grouped_param ANY');
    PERFORM gql.request('SESSION SET GRAPH grouped_param');
    PERFORM gql.request('INSERT (:Present),(:Present)');
    ASSERT (SELECT count(*)=1 AND bool_and(a=3 AND b=3)
            FROM gql.request(format(q,'Present'),params) t(a int4,b int4));
    ASSERT (SELECT count(*)=1 AND bool_and(a IS NULL AND b IS NULL)
            FROM gql.request(format(q,'Missing'),params) t(a int4,b int4));
    PERFORM gql.request('SESSION RESET GRAPH');
END $grouped_parameter_frame$;
ROLLBACK;

-- §20.9 SR 8 and GR 5. An OPTIONAL MATCH fallback contributes one
-- NULL operand to each reduction. Reading the result alias for sorting
-- preserves its scale and does not evaluate MAX a second time.
BEGIN;
SET LOCAL client_min_messages = warning;
\set VERBOSITY sqlstate
\echo three independent unit reductions over an optional fallback
DO $optional_unit_exact_sort$
DECLARE
    params gql.parameter[] := ARRAY[
        ROW('lo_arg',gql.pack_exact_scalar(1.2500))::gql.parameter,
        ROW('hi_arg',gql.pack_exact_scalar(2.5))::gql.parameter
    ];
    q text := 'MATCH (n:Parent) OPTIONAL MATCH (n)-[:R]->(m:Child)
               RETURN n.k=1 AS first_row,n.k=2 AS second_row,COUNT(ALL m.k) AS c,
                  SUM(CASE WHEN m.k=30 THEN $lo_arg WHEN m.k=10 THEN $hi_arg END) AS total,
                  MAX(CASE WHEN m.k=30 THEN $hi_arg WHEN m.k=10 THEN $lo_arg END) AS sort_key
               ORDER BY sort_key';
    seen int[];
    counts bigint[];
    totals numeric[];
    scales int[];
    keys numeric[];
    key_scales int[];
BEGIN
    PERFORM gql.request('CREATE GRAPH optional_units ANY');
    PERFORM gql.request('SESSION SET GRAPH optional_units');
    PERFORM gql.request('INSERT (:Parent {k:1})-[:R]->(:Child {k:30}),
                         (:Parent {k:3}),(:Parent {k:2})-[:R]->(:Child {k:10})');
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    SELECT array_agg(CASE WHEN first_row THEN 1 WHEN second_row THEN 2 ELSE 3 END ORDER BY pos),
           array_agg(c ORDER BY pos),array_agg(total ORDER BY pos),array_agg(scale(total) ORDER BY pos),
           array_agg(sort_key ORDER BY pos),array_agg(scale(sort_key) ORDER BY pos)
    INTO seen,counts,totals,scales,keys,key_scales
    FROM ROWS FROM(gql.request(q,params) AS (first_row boolean,second_row boolean,c bigint,total numeric,sort_key numeric))
    WITH ORDINALITY AS t(first_row,second_row,c,total,sort_key,pos);
    ASSERT seen IS NOT DISTINCT FROM ARRAY[2,1,3],seen;
    ASSERT counts IS NOT DISTINCT FROM ARRAY[1,1,0]::bigint[],counts;
    ASSERT totals IS NOT DISTINCT FROM ARRAY[2.5000,1.2500,NULL],totals;
    ASSERT scales IS NOT DISTINCT FROM ARRAY[4,4,NULL],scales;
    ASSERT keys IS NOT DISTINCT FROM ARRAY[1.2500,2.5000,NULL],keys;
    ASSERT key_scales IS NOT DISTINCT FROM ARRAY[4,4,NULL],key_scales;
    PERFORM gql.request('SESSION RESET GRAPH');
END $optional_unit_exact_sort$;
\set VERBOSITY default
ROLLBACK;

-- §16.17 SR 5. Sort a correlated result using projected DECIMAL and
-- node names, for ordinary and deduplicated headings.
BEGIN;
DO $correlated_terminal_keys$
DECLARE
    params gql.parameter[] := ARRAY[ROW('amount',gql.pack_exact_scalar(2.5000))::gql.parameter];
    quantifier text;
    ascending text;
    choice text;
    q text;
    match_count bigint;
    hit_count bigint;
    ordered text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH sort_terminal_keys ANY');
    PERFORM gql.request('SESSION SET GRAPH sort_terminal_keys');
    PERFORM gql.request('INSERT (:N {k:2}),(:N {k:1}),(:N {k:3})');

    FOREACH quantifier IN ARRAY ARRAY['','DISTINCT '] LOOP
        FOREACH ascending IN ARRAY ARRAY['',' ASC'] LOOP
            choice := 'RETURN '||quantifier||'CASE WHEN m.k=1 THEN $amount END AS score,
                        m AS chosen ORDER BY score'||ascending||',chosen DESC';
            q := 'MATCH (n:N) RETURN EXISTS {
                      MATCH (m:N) WHERE (n.k=2 AND m.k=1) OR (n.k=3 AND (m.k=1 OR m.k=2)) '
                      ||choice||' } AS hit';
            ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N)')]),q;
            SELECT count(*),count(*) FILTER (WHERE hit) INTO match_count,hit_count
            FROM gql.request(q,params) t(hit boolean);
            ASSERT (match_count,hit_count)=(3::bigint,2::bigint),q;

            q := 'MATCH (m:N) '||choice;
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
            SELECT array_agg((chosen).id::text ORDER BY pos) INTO ordered
            FROM ROWS FROM(gql.request(q,params) AS (score numeric,chosen gql.typed_node_value))
            WITH ORDINALITY AS t(score,chosen,pos);
            ASSERT ordered IS NOT DISTINCT FROM ARRAY['2','3','1'],q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $correlated_terminal_keys$;
ROLLBACK;

-- §16.17. A middle page must read the same key on either side of
-- the planner's fixed MATCH width threshold.
BEGIN;
DO $packed_intermediate_order$
DECLARE
    stages integer;
    limit_text text;
    sort_keys text;
    prefix text;
    suffix text;
    q text;
    keys integer[];
BEGIN
    PERFORM gql.request('CREATE GRAPH packed_order_graph ANY');
    PERFORM gql.request('SESSION SET GRAPH packed_order_graph');
    PERFORM gql.request('INSERT (a:Anchor {k:1})-[:F]->(:Middle {k:1})-[:B]->(a)');
    PERFORM gql.request('INSERT (a:Anchor {k:2})-[:F]->(:Middle {k:1})-[:B]->(a)');
    FOR stages IN 25..26 LOOP
        SELECT string_agg(format(' MATCH (n)-[:F]->(m%s:Middle)-[:B]->(n) WHERE m%s.k=1',i,i),'' ORDER BY i)
            FILTER (WHERE i<=13),
          string_agg(format(' MATCH (n)-[:F]->(m%s:Middle)-[:B]->(n) WHERE m%s.k=1',i,i),'' ORDER BY i)
            FILTER (WHERE i>13)
        INTO prefix,suffix FROM generate_series(1,stages) x(i);
        FOREACH sort_keys IN ARRAY ARRAY[
            'n DESC','EXISTS { RETURN COUNT(m13) AS v } DESC,n DESC'
        ] LOOP
            FOREACH limit_text IN ARRAY ARRAY['',' LIMIT 1'] LOOP
                q := 'MATCH (n:Anchor)'||prefix||' ORDER BY '||sort_keys||limit_text||suffix||
                    ' RETURN n.k=2 AS high_key';
                SELECT array_agg(CASE WHEN high_key THEN 2 ELSE 1 END ORDER BY high_key)
                    INTO keys FROM gql.request(q) t(high_key bool);
                ASSERT keys=CASE WHEN limit_text='' THEN ARRAY[1,2] ELSE ARRAY[2] END,q;
                -- Each stage adds a fresh middle node. The sort's EXISTS
                -- contains only RETURN and contributes no MATCH heading.
                ASSERT pg_temp.check_heading_flags(q,
                    ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i)
                          FROM generate_series(1,stages+1) AS t(i)),
                    NULL,CASE WHEN limit_text='' THEN '[]'::jsonb
                        ELSE jsonb_build_array(jsonb_build_array('GQ13',strpos(q,'LIMIT'))) END),q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $packed_intermediate_order$;
ROLLBACK;

-- §§19.3 and 20.7. Compare ordinary and normalized strings in NULLIF
-- across direct, computed MATCH and correlated contexts.
BEGIN;
DO $string_null_choice$
DECLARE
    pair record;
    ctx record;
    q text;
    inputs gql.parameter[];
    left_bytes bytea;
    right_bytes bytea;
    equals boolean;
    null_result boolean;
    expected boolean[];
    actual boolean[];
    checked int := 0;
BEGIN
    PERFORM gql.request('CREATE GRAPH string_choice_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH string_choice_probe');
    PERFORM gql.request('INSERT (:N {k:1})');

    FOR pair IN SELECT * FROM (VALUES
        ('empty','', '',true),
        ('empty versus zero','', '00',false),
        ('equal after zero','610062','610062',true),
        ('different after zero','610062','610063',false),
        ('prefix before zero','61','610062',false),
        ('trailing space','61','6120',false),
        ('different normal forms','65cc81','c3a9',true),
        ('normalize before zero','65cc810078','c3a90078',true),
        ('zero blocks composition','6500cc81','c3a9',false),
        ('non-BMP order','efbfbf','f09f9880',false),
        ('typed NULL on left',NULL,'00',NULL),
        ('typed NULL on right','00',NULL,NULL),
        ('two typed NULLs',NULL,NULL,NULL)
    ) t(label,l,r,nfc_equal) LOOP
        left_bytes := decode(pair.l,'hex');
        right_bytes := decode(pair.r,'hex');
        equals := left_bytes=right_bytes;
        null_result := (left_bytes IS NULL OR equals IS TRUE);
        inputs := ARRAY[
            ROW('lhs',coalesce(gql.pack_property_scalar(left_bytes),gql.pack_null_parameter('text')))::gql.parameter,
            ROW('rhs',coalesce(gql.pack_property_scalar(right_bytes),gql.pack_null_parameter('text')))::gql.parameter,
            ROW('fallback',gql.pack_property_scalar(convert_to('fallback!','UTF8')))::gql.parameter
        ];
        expected := ARRAY[null_result,CASE WHEN NOT null_result THEN true END,
            left_bytes<right_bytes,equals IS TRUE,left_bytes IS NULL OR pair.nfc_equal IS TRUE,
            null_result,null_result];

        FOR ctx IN SELECT * FROM (VALUES
            ('direct','','$lhs','$rhs'),
            ('MATCH parameter','MATCH (n:N) ','$lhs','$rhs'),
            ('MATCH CASE','MATCH (n:N) ',
                'CASE WHEN n.k=1 THEN $lhs END','CASE WHEN n.k=1 THEN $rhs END')
        ) t(label,prefix,lhs,rhs) LOOP
            q := ctx.prefix||format('RETURN
                NULLIF(%1$s,%2$s) IS NULL AS a,
                NULLIF(%1$s,%2$s)=(%1$s) AS b,
                (%1$s)<(%2$s) AS c,
                CASE %1$s WHEN %2$s THEN TRUE ELSE FALSE END AS d,
                NULLIF(NORMALIZE(%1$s),NORMALIZE(%2$s)) IS NULL AS e,
                COALESCE(NULLIF(%1$s,%2$s),$fallback)=$fallback AS f,
                (CASE WHEN (%1$s)=(%2$s) THEN NULL ELSE %1$s END) IS NULL AS g',ctx.lhs,ctx.rhs);
            ASSERT pg_temp.check_heading_flags(q, CASE WHEN ctx.prefix='' THEN ARRAY[]::integer[] ELSE ARRAY[1] END),q;
            SELECT ARRAY[a,b,c,d,e,f,g] INTO STRICT actual
            FROM gql.request(q,inputs) t(a boolean,b boolean,c boolean,d boolean,e boolean,f boolean,g boolean);
            ASSERT actual IS NOT DISTINCT FROM expected,format('%s/%s returned %s for %s',pair.label,ctx.label,actual,q);
            checked := checked+1;
        END LOOP;

        q := 'MATCH (n:N) RETURN EXISTS { MATCH (m:N) WHERE m.k=n.k AND
              NULLIF(CASE WHEN n.k=1 THEN $lhs END,CASE WHEN m.k=1 THEN $rhs END) IS NULL
              RETURN TRUE AS witness } AS a';
        ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (m:N)')]),q;
        SELECT ARRAY[a] INTO STRICT actual FROM gql.request(q,inputs) t(a boolean);
        ASSERT actual IS NOT DISTINCT FROM ARRAY[null_result],pair.label;
        checked := checked+1;
    END LOOP;
    ASSERT checked=52,checked;
    PERFORM gql.request('SESSION RESET GRAPH');
END $string_null_choice$;
ROLLBACK;

-- §§16.17 SR 5, 20.9 SR 8 c) and 21.2 SR 67. The input sort has a
-- declared key over a working table, even if every key value is NULL.
BEGIN;
CREATE FUNCTION pg_temp.check_input_sort_key(text,text,text,boolean,text DEFAULT 'STRING') RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_input_sort_key' LANGUAGE C STRICT;
DO $input_sort_null_sites$
DECLARE
    fixture record;
    key record;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH sort_null_sites ANY');
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    PERFORM gql.request('INSERT (:SortRow {word:''ant''}),(:SortRow),(:Anchor)');
    PERFORM gql.request('INSERT (:SortStart)-[:SortEdge]->(:SortEnd)');
    FOR key IN VALUES ('(NULL) = n','NODE'),('(NULL) < e','EDGE') LOOP
        q := 'MATCH (n:SortStart)-[e:SortEdge]->() ORDER BY '||key.column1||' RETURN TRUE AS v';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites'),q;
        ASSERT pg_temp.check_input_sort_key('sort_null_sites',q,'BOOLEAN DATA',true,key.column2),q;
        ASSERT (SELECT v IS TRUE FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    FOR fixture IN SELECT * FROM (VALUES
        ('ORDER BY %s RETURN TRUE AS v',1,ARRAY[]::integer[]),
        ('MATCH (n:SortRow) ORDER BY %s RETURN TRUE AS v',2,ARRAY[1]),
        ('MATCH (n:Absent) ORDER BY %s RETURN TRUE AS v',0,ARRAY[1]),
        ('OPTIONAL MATCH (n:Absent) ORDER BY %s RETURN TRUE AS v',1,ARRAY[10]),
        ('MATCH (n:SortRow) ORDER BY %s MATCH (a:Anchor) RETURN TRUE AS v',2,NULL),
        ('MATCH (a:Anchor) RETURN EXISTS { MATCH (n:SortRow) ORDER BY %s RETURN TRUE AS hit } AS v',1,NULL)
    ) AS t(source,rows,heading_positions)
    LOOP
        FOR key IN SELECT * FROM (VALUES
            ('NULL','BOOLEAN DATA',true),
            ('(NULL)','BOOLEAN DATA',true),
            ('COALESCE(NULL,(NULL),NULL)','BOOLEAN DATA',true),
            ('COALESCE((NULL),COALESCE(NULL,(NULL)))','BOOLEAN DATA',true),
            ('CASE WHEN FALSE THEN (NULL) ELSE (NULL) END','BOOLEAN DATA',true),
            ('CASE WHEN TRUE THEN NULL ELSE (NULL) END','BOOLEAN DATA',true),
            ('CASE WHEN FALSE THEN (NULL) END','BOOLEAN DATA',true),
            ('CASE TRUE WHEN FALSE THEN (NULL) ELSE (NULL) END','BOOLEAN DATA',true),
            ('NULLIF((NULL),(NULL))','BOOLEAN DATA',true),
            ('NULLIF(COALESCE(NULL,(NULL)),COALESCE((NULL),NULL))','BOOLEAN DATA',true),
            ('NULLIF(NULL,''ant'')','BOOLEAN DATA',true),
            ('NULLIF((NULL),''ant'')','BOOLEAN DATA',true),
            ('NULLIF((NULL),''ant''||''bird'')','BOOLEAN DATA',true),
            ('NULLIF((NULL),TRIM('' ant ''))','BOOLEAN DATA',true),
            ('NULLIF((NULL),17)','BOOLEAN DATA',true),
            ('NULLIF((NULL),1e0)','BOOLEAN DATA',true),
            ('NULLIF((NULL),1 / 4)','BOOLEAN DATA',true),
            ('NULLIF((NULL),CASE WHEN TRUE THEN ''ant'' ELSE ''bat'' END)','BOOLEAN DATA',true),
            ('NULLIF((NULL),-(CASE WHEN TRUE THEN 17 ELSE 1e0 END))','BOOLEAN DATA',true),
            ('CASE WHEN (NULL)=''ant'' THEN NULL ELSE (NULL) END','BOOLEAN DATA',true),
            ('COALESCE(NULLIF((NULL),''ant''),NULL)','BOOLEAN DATA',true),
            ('CASE WHEN TRUE THEN NULLIF((NULL),''ant'') END','BOOLEAN DATA',true),
            ('MIN(NULLIF((NULL),''ant''))','BOOLEAN DATA',true),
            ('COALESCE(NULLIF((NULL),''ant''),''beet'')','STRING DATA',true),
            ('NULLIF(''ant'',(NULL))','STRING DATA',true),
            ('MIN(CASE WHEN FALSE THEN (NULL) ELSE (NULL) END)','BOOLEAN DATA',true),
            ('MIN((NULL))','BOOLEAN DATA',true),
            ('MAX(NULL)','BOOLEAN DATA',true),
            ('+COUNT(1)','EXACT NUMERIC DATA',false),
            ('UNKNOWN','BOOLEAN DATA',true),
            ('MIN(UNKNOWN)','BOOLEAN DATA',true),
            ('CASE WHEN FALSE THEN TRUE END','BOOLEAN DATA',true),
            ('NULLIF(TRUE,TRUE)','BOOLEAN DATA',true),
            ('((NULL) = ''ant'')','BOOLEAN DATA',true),
            ('(NULL) = COALESCE((NULL),''ant'',''bat'')','BOOLEAN DATA',true),
            ('COALESCE(NULL,''ant'')','STRING DATA',true),
            ('CASE WHEN FALSE THEN (NULL) ELSE ''ant'' END','STRING DATA',true),
            ('COALESCE(CASE WHEN TRUE THEN (NULL) END,''ant'')','STRING DATA',true),
            ('TRUE','BOOLEAN DATA',false)
        ) AS t(expr,base,nullable)
        LOOP
            q := format(fixture.source,key.expr);
            ASSERT pg_temp.check_heading_flags(q, coalesce(fixture.heading_positions,ARRAY[1,regexp_instr(q,'MATCH ',1,2)])),q;
            ASSERT pg_temp.check_heading_flags(q, coalesce(fixture.heading_positions,ARRAY[1,regexp_instr(q,'MATCH ',1,2)]),'sort_null_sites'),q;
            ASSERT pg_temp.check_input_sort_key('sort_null_sites',q,key.base,key.nullable),q;
            ASSERT (SELECT count(*) = fixture.rows AND coalesce(bool_and(v),true)
                    FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
        FOR key IN SELECT * FROM (VALUES
            ('COALESCE(NULL,NULL)','BOOLEAN'),('NULLIF(NULL,1e0)','BOOLEAN'),
            ('CASE WHEN TRUE THEN (NULL) END','BOOLEAN'),
            ('COUNT(1)','INT64'),('+COUNT(NULL)','INT64'),
            ('SUM(17)','DECIMAL(131072,0)'),($q$MIN('ant')$q$,'STRING'),('MIN(NULL)','DEFAULT EXTREMUM'),
            ('MAX((NULL))','DEFAULT EXTREMUM'),('MIN(NULLIF(NULL,1e0))','DEFAULT EXTREMUM'),
            ('MAX(COALESCE(NULL,NULL))','DEFAULT EXTREMUM'),
            ('(EXISTS { (a:SortRow) })','BOOLEAN'),('((NULL) IS NULL)','BOOLEAN'),
            ($q$'ant'||'bird'$q$,'STRING'),($q$UPPER('ant')$q$,'STRING'),
            ('CHAR_LENGTH(NULL)','INT32'),($q$CHARACTER_LENGTH('ant')$q$,'INT32'),
            ($q$('ant' IS NORMALIZED)$q$,'BOOLEAN'),('SESSION_USER','STRING')
        ) peers(expression,declared) LOOP
            q := format(fixture.source,'(NULL) = ' || key.expression);
            ASSERT pg_temp.check_heading_flags(q, coalesce(fixture.heading_positions,ARRAY[1,regexp_instr(q,'MATCH ',1,2)])),q;
            ASSERT pg_temp.check_heading_flags(q, coalesce(fixture.heading_positions,ARRAY[1,regexp_instr(q,'MATCH ',1,2)]),'sort_null_sites'),q;
            ASSERT pg_temp.check_input_sort_key('sort_null_sites',q,'BOOLEAN DATA',true,key.declared),q;
            ASSERT (SELECT count(*) = fixture.rows AND coalesce(bool_and(v),true)
                    FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
    END LOOP;
    FOR key IN SELECT * FROM (VALUES
        ('CAST(NULL AS STRING(12))','STRING DATA'),
        ('NULLIF(CAST(NULL AS STRING(12)),''ant'')','STRING DATA'),
        ('NULLIF((NULL),CAST(NULL AS STRING(12)))','BOOLEAN DATA'),
        ('CASE WHEN (NULL)=CAST(NULL AS STRING(12)) THEN NULL ELSE (NULL) END','BOOLEAN DATA')
    ) AS t(expr,base)
    LOOP
        q := format('MATCH (n:SortRow) ORDER BY %s RETURN TRUE AS v',key.expr);
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST')),jsonb_build_array('GV31',strpos(q,'STRING')))),q;
        ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites',jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST')),jsonb_build_array('GV31',strpos(q,'STRING')))),q;
        ASSERT pg_temp.check_input_sort_key('sort_null_sites',q,key.base,true),q;
        ASSERT (SELECT count(*) = 2 AND bool_and(v) FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    q := 'MATCH (n:SortRow) ORDER BY NULLIF((NULL),n.word) RETURN TRUE AS v';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites'),q;
    ASSERT pg_temp.check_input_sort_key('sort_null_sites',q,'BOOLEAN DATA',true),q;
    ASSERT (SELECT count(*) = 2 AND bool_and(v) FROM gql.request(q) AS t(v boolean)),q;
    PERFORM gql.request('SESSION RESET GRAPH');
END $input_sort_null_sites$;

-- §16.17 SR 5 b–e. Anonymous inputs keep the empty record heading.
CREATE FUNCTION pg_temp.check_sort_key_pair(text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_sort_key_pair' LANGUAGE C STRICT;
-- Exact division gives the other key scale 1000 without GL04 literals.
DO $sort_key_pair$
DECLARE
    fixture record;
    reversed boolean;
    pair text;
    q text;
    choice constant text := 'CASE WHEN TRUE THEN 1/1 ELSE NULL END';
BEGIN
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    FOR fixture IN SELECT * FROM (VALUES
        ('ORDER BY %s RETURN 1 AS z,%s AS a',false,1),
        ('MATCH (:SortRow) ORDER BY %s RETURN 1 AS z,%s AS a',false,2),
        ('MATCH (:Absent) ORDER BY %s RETURN 1 AS z,%s AS a',false,0),
        ('MATCH (:SortRow) ORDER BY %s MATCH (:Anchor) RETURN 1 AS z,%s AS a',false,2),
        ('MATCH (:Absent) ORDER BY %s MATCH (:Anchor) RETURN 1 AS z,%s AS a',false,0),
        ('MATCH (:SortRow) RETURN 1 AS z,%2$s AS a ORDER BY %1$s',true,2),
        ('MATCH (:Absent) RETURN 1 AS z,%2$s AS a ORDER BY %1$s',true,0),
        ('MATCH (:SortRow) RETURN DISTINCT 1 AS z,%2$s AS a ORDER BY %1$s',true,1),
        ('MATCH (:Absent) RETURN DISTINCT 1 AS z,%2$s AS a ORDER BY %1$s',true,0)
    ) AS f(template,terminal,expected)
    LOOP
        FOREACH reversed IN ARRAY ARRAY[false,true] LOOP
            pair := CASE WHEN fixture.terminal THEN
                        CASE WHEN reversed THEN 'a,z ASC' ELSE 'z,a ASC' END
                    ELSE
                        CASE WHEN reversed THEN choice||',1 ASC' ELSE '1,'||choice||' ASC' END
                    END;
            q := format(fixture.template,pair,choice);
            ASSERT pg_temp.check_heading_flags(q,ARRAY[]::integer[])
                AND pg_temp.check_heading_flags(q,ARRAY[]::integer[],'sort_null_sites'),q;
            ASSERT pg_temp.check_sort_key_pair(q,reversed),q;
            ASSERT (SELECT count(*)=fixture.expected AND count(z)=fixture.expected AND count(a)=fixture.expected
                AND coalesce(bool_and(z=1 AND a=1),true)
                FROM gql.request(q) t(z numeric,a numeric)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $sort_key_pair$;
DROP FUNCTION pg_temp.check_sort_key_pair(text,boolean);

-- §§14.10 SR 4, 14.11 SR 6 and 16.17 SR 5. The first occurrence
-- decides direction. Later keys still break ties in that column.
SAVEPOINT terminal_aliases;
CREATE FUNCTION pg_temp.check_terminal_aliases(text,text,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_terminal_aliases' LANGUAGE C STRICT;
DO $terminal_aliases$
DECLARE
    fixture record;
    quant text;
    empty_input boolean;
    projection record;
    q text;
    expected text;
    actual text;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    PERFORM gql.request('INSERT (:KeyRow {mark:FALSE}),(:KeyRow {mark:FALSE}),
        (:KeyRow {mark:FALSE,tag:TRUE}),(:KeyRow {mark:TRUE,tag:TRUE})');
    PERFORM gql.request('INSERT (:KeyRow)');
    FOR fixture IN SELECT * FROM (VALUES
        ('z DESC,z ASC,a','Zza','?B,1A,0A,0B,0B'),
        ('z,a DESC,z DESC','zAZ','0B,0B,0A,1A,?B'),
        ('a,z DESC,z ASC','aZz','1A,0A,?B,0B,0B'),
        ('z DESC,a,a DESC','ZaA','?B,1A,0A,0B,0B'),
        ('a DESC,z,z DESC','AzZ','0B,0B,?B,0A,1A')
    ) AS f(keys,directions,rows_text)
    LOOP
        FOREACH quant IN ARRAY ARRAY['','DISTINCT '] LOOP
            FOREACH empty_input IN ARRAY ARRAY[false,true] LOOP
                -- Anonymous input needs no optional feature.
                q := format('MATCH (:%s) RETURN %s1 AS z,
                    CASE WHEN TRUE THEN 1/1 ELSE NULL END AS a ORDER BY %s',
                    CASE WHEN empty_input THEN 'Absent' ELSE 'SortRow' END,quant,fixture.keys);
                ASSERT pg_temp.check_heading_flags(q,ARRAY[]::integer[])
                    AND pg_temp.check_heading_flags(q,ARRAY[]::integer[],'sort_null_sites'),q;
                ASSERT pg_temp.check_terminal_aliases(q,'decimal',fixture.directions),q;
                ASSERT (SELECT count(*)=CASE WHEN empty_input THEN 0 WHEN quant='' THEN 2 ELSE 1 END
                        AND count(*) FILTER (WHERE z=1 AND a=1)=count(*)
                        FROM gql.request(q) t(z numeric,a numeric)),q;

                -- With GQ14 the same aliases pass through projected_order.
                IF fixture.directions='Zza' THEN
                    q := q||'+1';
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GQ14']
                        AND ARRAY(SELECT feature_id FROM gql.flag(q,'sort_null_sites'))=ARRAY['GQ14'],q;
                    ASSERT pg_temp.check_terminal_aliases(q,'decimal','Zz+'),q;
                    ASSERT (SELECT count(*)=CASE WHEN empty_input THEN 0 WHEN quant='' THEN 2 ELSE 1 END
                            AND count(*) FILTER (WHERE z=1 AND a=1)=count(*)
                            FROM gql.request(q) t(z numeric,a numeric)),q;
                END IF;

                -- Named MATCH controls. Check ordinality, including ties,
                -- NULL placement and elimination of just the duplicate.
                q := format('MATCH (n:%s) RETURN %s
                    CASE WHEN n.mark IS NULL THEN NULL WHEN n.mark IS TRUE THEN TRUE ELSE FALSE END AS z,
                    CASE WHEN n.tag IS TRUE THEN ''A'' ELSE ''B'' END AS a ORDER BY %s',
                    CASE WHEN empty_input THEN 'Absent' ELSE 'KeyRow' END,quant,fixture.keys);
                ASSERT pg_temp.check_terminal_aliases(q,'scalars',fixture.directions),q;
                expected := CASE WHEN empty_input THEN NULL WHEN quant='' THEN fixture.rows_text
                    ELSE replace(fixture.rows_text,'0B,0B','0B') END;
                SELECT string_agg(coalesce(z::int::text,'?')||coalesce(a,'?'),',' ORDER BY seq) INTO actual
                FROM ROWS FROM (gql.request(q) AS (z boolean,a text)) WITH ORDINALITY t(z,a,seq);
                ASSERT actual IS NOT DISTINCT FROM expected,q;

                -- Star sorts names. Swapped aliases instead keep the
                -- explicit sequence and shadow both input bindings.
                FOR projection IN VALUES ('z,a','references'),('*','star'),('z AS a,a AS z','swapped') LOOP
                    q := format('MATCH (z:%s)-[a:SortEdge]->() RETURN %s%s ORDER BY %s',
                        CASE WHEN empty_input THEN 'Absent' ELSE 'SortStart' END,
                        quant,projection.column1,fixture.keys);
                    ASSERT pg_temp.check_terminal_aliases(q,projection.column2,fixture.directions),q;
                    IF projection.column2='star' THEN
                        ASSERT (SELECT count(*)=CASE WHEN empty_input THEN 0 ELSE 1 END
                            FROM gql.request(q) t(a gql.typed_edge_value,z gql.typed_node_value)),q;
                    ELSE
                        ASSERT (SELECT count(*)=CASE WHEN empty_input THEN 0 ELSE 1 END
                            FROM gql.request(q) t(v gql.typed_node_value,w gql.typed_edge_value)),q;
                    END IF;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $terminal_aliases$;

-- A repeated non-leading alias can disappear from the physical key.
-- Correct rows cannot reveal a wrong direction on that last occurrence.
DO $terminal_tail$
DECLARE
    fixture record;
    q text;
    direction text;
BEGIN
    FOR fixture IN VALUES
        ('MATCH (:Absent) RETURN 1 AS z,CASE WHEN TRUE THEN 1/1 ELSE NULL END AS a','decimal'),
        ('MATCH (z)-[a]->() RETURN DISTINCT *','star'),
        ('MATCH (z)-[a]->() RETURN z AS a,a AS z','swapped')
    LOOP
        FOREACH direction IN ARRAY ARRAY['',' ASC',' DESC',' DESCENDING'] LOOP
            q := fixture.column1||' ORDER BY a,z DESC,z'||direction;
            IF direction LIKE ' DESC%' THEN
                ASSERT pg_temp.check_terminal_aliases(q,fixture.column2,'aZZ'),q;
                BEGIN
                    PERFORM pg_temp.check_terminal_aliases(q,fixture.column2,'aZz');
                    RAISE EXCEPTION 'missed reversed direction in %',q;
                EXCEPTION WHEN internal_error THEN
                    ASSERT SQLERRM LIKE 'GQL type resolution failed at line %: key->descending == %',SQLERRM;
                END;
            ELSE
                ASSERT pg_temp.check_terminal_aliases(q,fixture.column2,'aZz'),q;
            END IF;
        END LOOP;
    END LOOP;
END $terminal_tail$;

-- §§14.4, 14.10 and 16.17. Keep the fixed outer p separate from the
-- local columns a and z, even when an inner endpoint refines p.
CREATE FUNCTION pg_temp.correlated_order(text,text,boolean,boolean,boolean,boolean,integer,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_correlated_order' LANGUAGE C STRICT;
DO $correlated_order$
DECLARE
    src record;
    f record;
    shared boolean;
    opt boolean;
    present boolean;
    dedup boolean;
    keys text;
    q text;
    hits int;
    seen int;
    yes int;
    correct int;
    witness text;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    PERFORM gql.request('INSERT (:OuterRow&HasTail)-[:TailEdge]->(:InnerRow),(:OuterRow)');
    SELECT (p).id::text INTO STRICT witness
    FROM gql.request('MATCH (p:HasTail) RETURN p') t(p gql.typed_node_value);
    FOR src IN SELECT * FROM (VALUES
        ('MATCH (p:OuterRow)',false,2,1),
        ('MATCH (p:Absent)',false,0,0),
        ('OPTIONAL MATCH (p:OuterRow)',true,2,1),
        ('OPTIONAL MATCH (p:Absent)',true,1,0)
    ) AS cases(prefix,nullable,rows_wanted,connected)
    LOOP
        FOR shared,opt,present,dedup IN
            SELECT * FROM unnest(ARRAY[true,false]) s CROSS JOIN unnest(ARRAY[true,false]) o
                     CROSS JOIN unnest(ARRAY[true,false]) r CROSS JOIN unnest(ARRAY[true,false]) d
        LOOP
            hits := CASE WHEN opt THEN src.rows_wanted WHEN NOT present THEN 0
                         WHEN shared THEN src.connected ELSE src.rows_wanted END;
            FOR f IN SELECT * FROM (VALUES
                ('*','star','z',3), ('z,a','explicit','z',3), ('z AS a,a AS z','swapped','z',3),
                ('p AS z,a','outer','z',3), ('p AS a,a AS z','fixed_first','z',3),
                ('p AS v,a','renamed','v',3),
                ('p AS v,a AS e','both','v',3), ('p AS z,a','outer','z',522), ('*','star','z',522)
            ) AS projections(items,layout,name,nkeys)
                CROSS JOIN unnest(ARRAY[false,true]) AS direction(reversed)
            LOOP
                -- Reverse the leading alias and the directions independently of
                -- the projection. Every trailing occurrence has a declared input.
                IF f.reversed THEN
                    keys := f.name||' DESC,'||CASE WHEN f.layout='both' THEN 'e,e DESC' ELSE 'a,a DESC' END||
                            CASE WHEN f.nkeys=3 THEN '' ELSE repeat(',a,a DESC',259)||',a' END;
                ELSE
                    keys := CASE WHEN f.layout='both' THEN 'e,' ELSE 'a,' END||f.name||' DESC'||
                            CASE WHEN f.nkeys=3 THEN ','||f.name||' ASC' ELSE repeat(',z,z DESC',260) END;
                END IF;
                q := src.prefix||' RETURN EXISTS { '||CASE WHEN opt THEN 'OPTIONAL ' ELSE '' END||
                     'MATCH ('||CASE WHEN shared THEN 'p' ELSE '' END||')-[a:TailEdge]->(z:'||
                     CASE WHEN present THEN 'InnerRow' ELSE 'Absent' END||') RETURN '||
                     CASE WHEN dedup THEN 'DISTINCT ' WHEN shared THEN 'ALL ' ELSE '' END||
                     replace(f.items,',',' /* , */ , ')||' ORDER BY '||
                     CASE WHEN f.nkeys=3 AND shared THEN
                         replace(replace(replace(keys,' DESC',' dEsCeNdInG'),' ASC',' aScEnDiNg'),',',' /*,ASC*/, ')
                     ELSE keys END||' } AS hit,p';
                ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(src.prefix,'MATCH'),regexp_instr(q,'MATCH ',1,2)])
                   AND pg_temp.check_heading_flags(q,ARRAY[strpos(src.prefix,'MATCH'),regexp_instr(q,'MATCH ',1,2)],'sort_null_sites'),q;
                ASSERT pg_temp.correlated_order(q,f.layout,src.nullable,
                    src.nullable AND (opt OR NOT shared),opt,dedup,f.nkeys,f.reversed),q;
                -- The correct hit count alone would miss a swapped pair of parent rows.
                SELECT count(*),count(*) FILTER (WHERE hit),
                       count(*) FILTER (WHERE hit IS NOT DISTINCT FROM
                           (opt OR (present AND (NOT shared OR coalesce((p).id::text=witness,false)))))
                INTO seen,yes,correct FROM gql.request(q) t(hit boolean,p gql.typed_node_value);
                ASSERT seen=src.rows_wanted AND correct=seen AND yes=hits,q;
            END LOOP;
        END LOOP;
        -- The conflict is static, including a parent with zero rows.
        FOREACH dedup IN ARRAY ARRAY[false,true] LOOP
            q := src.prefix||' RETURN EXISTS { MATCH (p)-[a:TailEdge]->(z:InnerRow) RETURN '||
                 CASE WHEN dedup THEN 'DISTINCT ' ELSE '' END||'a AS p,z ORDER BY z } AS hit';
            ASSERT pg_temp.check_heading_flags(q,ARRAY[strpos(src.prefix,'MATCH'),regexp_instr(q,'MATCH ',1,2)])
               AND pg_temp.check_heading_flags(q,ARRAY[strpos(src.prefix,'MATCH'),regexp_instr(q,'MATCH ',1,2)],'sort_null_sites'),q;
            BEGIN
                PERFORM FROM gql.request(q) t(hit boolean);
                RAISE EXCEPTION 'missed fixed alias conflict in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM='GQL RETURN name "p" conflicts with a fixed outer binding',SQLERRM;
            END;
        END LOOP;
    END LOOP;
END $correlated_order$;

CREATE FUNCTION pg_temp.check_return_inheritance() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_return_inheritance' LANGUAGE C;
DO $return_inheritance$
DECLARE
    quantifier text;
    items text;
    first_name text;
    second_name text;
    q text;
BEGIN
    ASSERT pg_temp.check_return_inheritance();
    FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
        FOREACH items IN ARRAY ARRAY['*','z /* , */ , a','z AS z, a AS a','z AS a, a AS z',
                                            'p AS z, z AS a','z AS "v,1", a AS `e``2`',
                                            'z AS Tag, a AS "ta\u0067"','z AS `\U000054ag`, a AS tag',
                                            'z AS "v""1", a AS `v\u002C1`','z AS "TYPE", a AS `TYPE `',
                                            'z AS café, a AS "cafe\u0301"'] LOOP
            q := 'MATCH (p:OuterRow) RETURN EXISTS { MATCH (p)-[a:TailEdge]->(z:InnerRow) RETURN '||
                 quantifier||items||' } AS hit';
            ASSERT pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (p)-')])
               AND pg_temp.check_heading_flags(q,ARRAY[1,strpos(q,'MATCH (p)-')],'sort_null_sites'),q;
            ASSERT (SELECT count(*)=2 AND count(*) FILTER(WHERE hit)=1 FROM gql.request(q) t(hit boolean)),q;
        END LOOP;
    END LOOP;
    -- §§14.11 SR9, 21.3 SR19–21,24. All spellings of the same
    -- decoded name collide, even in an empty correlated input.
    FOREACH first_name IN ARRAY ARRAY['都市','"都市"','`都市`','"都\u5E02"','`\u90FD市`'] LOOP
        FOREACH second_name IN ARRAY ARRAY['都市','"都市"','`都市`'] LOOP
            q := 'MATCH (p:Absent) RETURN EXISTS { MATCH (p)-[a:TailEdge]->(z:InnerRow) RETURN z AS '||
                 first_name||', a AS '||second_name||' } AS hit';
            FOR api IN 1..3 LOOP
                BEGIN
                    IF api=1 THEN PERFORM FROM gql.flag(q);
                    ELSIF api=2 THEN PERFORM FROM gql.flag(q,'sort_null_sites');
                    ELSE PERFORM FROM gql.request(q) t(hit boolean);
                    END IF;
                    RAISE EXCEPTION 'accepted duplicate RETURN aliases: %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    ASSERT SQLERRM='duplicate GQL RETURN alias "都市"',q;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
END $return_inheritance$;
ROLLBACK TO terminal_aliases;
RELEASE terminal_aliases;

-- §§16.17 SR 5 e), 20.21 SR 3 and 21.2 SR 67. Each input sort key
-- must admit its signed primary before sorting any rows.
DO $input_sort_signed_null$
DECLARE
    fixture record;
    control record;
    key text;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    FOR fixture IN SELECT * FROM (VALUES
        ('SortRow',2),('Absent',0)
    ) AS inputs(label,row_count) LOOP
        FOREACH key IN ARRAY ARRAY[
            '-NULL','+(NULL)','-NULLIF(NULL,NULL)','1, -NULL','-UNKNOWN'
        ] LOOP
            q := format('MATCH (n:%s) ORDER BY %s RETURN TRUE AS v',fixture.label,key);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1])
                AND pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites'),q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted a nonnumeric input sort key in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOR control IN SELECT * FROM (VALUES
            ('NULL',ARRAY[]::text[]),('(-NULL) + 1e0',ARRAY[]::text[]),
            ('-NULLIF(1,1)',ARRAY[]::text[]),
            ('-CAST(NULL AS INTEGER)',ARRAY['GA05']),('+CAST(NULL AS FLOAT)',ARRAY['GA05'])
        ) AS controls(expr,flags) LOOP
            q := format('MATCH (n:%s) ORDER BY %s RETURN TRUE AS v',fixture.label,control.expr);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,CASE WHEN cardinality(control.flags)=0 THEN '[]'::jsonb ELSE jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST'))) END) AND
                pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites',CASE WHEN cardinality(control.flags)=0 THEN '[]'::jsonb ELSE jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST'))) END),q;
            ASSERT (SELECT count(*)=fixture.row_count AND coalesce(bool_and(v),true)
                FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $input_sort_signed_null$;

-- §§16.17 SR 5 e), 20.7 SR 1, 20.21 SR 3 and 21.2 SR 67.
-- A conditional sort key keeps the local predicate's type requirements.
DO $input_sort_choice_predicate_null$
DECLARE
    fixture record;
    control record;
    key text;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    FOR fixture IN SELECT * FROM (VALUES
        ('SortRow',2),('Absent',0)
    ) AS inputs(label,row_count) LOOP
        FOREACH key IN ARRAY ARRAY[
            'COALESCE(-NULL,1)',
            'CASE WHEN (-NULL) IS NULL THEN 1 ELSE 2 END',
            'CASE WHEN (-NULL) < (+NULL) THEN 1 ELSE 2 END',
            'NULLIF(-NULL,NULL)','NULLIF(NULL,+(NULL))',
            '1, COALESCE(-NULL,1)'
        ] LOOP
            q := format('MATCH (n:%s) ORDER BY %s RETURN TRUE AS v',fixture.label,key);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1])
                AND pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites'),q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted a signed NULL in an input sort choice predicate in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOR control IN SELECT * FROM (VALUES
            ('COALESCE(-CAST(NULL AS INTEGER),1)','EXACT NUMERIC DATA',true,ARRAY['GA05']),
            ('CASE WHEN (-CAST(NULL AS INTEGER)) IS NULL THEN 1 ELSE 2 END','EXACT NUMERIC DATA',false,ARRAY['GA05']),
            ('CASE WHEN (-NULL) < 1e0 THEN 1 ELSE 2 END',NULL,false,ARRAY[]::text[]),
            ('NULLIF(-CAST(NULL AS INTEGER),NULL)','EXACT NUMERIC DATA',true,ARRAY['GA05']),
            ('COALESCE(NULL,NULL)','BOOLEAN DATA',true,ARRAY[]::text[])
        ) AS controls(expr,base,nullable,flags) LOOP
            q := format('MATCH (n:%s) ORDER BY %s RETURN TRUE AS v',fixture.label,control.expr);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,CASE WHEN cardinality(control.flags)=0 THEN '[]'::jsonb ELSE jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST'))) END) AND
                pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites',CASE WHEN cardinality(control.flags)=0 THEN '[]'::jsonb ELSE jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST'))) END),q;
            IF control.base IS NOT NULL THEN
                ASSERT pg_temp.check_input_sort_key('sort_null_sites',q,control.base,control.nullable),q;
            END IF;
            ASSERT (SELECT count(*)=fixture.row_count AND count(v)=fixture.row_count AND coalesce(bool_and(v),true)
                FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $input_sort_choice_predicate_null$;

-- §§16.17 SR 5 e), 20.7 SR 1 and SR 5, 20.21 SR 3 and 21.2 SR 67.
-- A fixed input sort takes an independently declared choice result.
DO $input_sort_choice_result_null$
DECLARE
    fixture record;
    control record;
    key text;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    FOR fixture IN SELECT * FROM (VALUES
        ('SortRow',2),('Absent',0)
    ) AS inputs(label,row_count) LOOP
        FOREACH key IN ARRAY ARRAY[
            'CASE WHEN TRUE THEN -NULL ELSE NULL END',
            'CASE TRUE WHEN TRUE THEN +(NULL) ELSE NULL END',
            'CASE WHEN TRUE THEN (NULL) WHEN TRUE THEN -NULL END',
            'COALESCE(NULL,+(NULL))','COALESCE(NULL,NULL,-NULL)',
            'NULLIF(-NULL,1)','NULLIF(+(NULL),1e0)',
            'CASE WHEN (-NULL)=1 THEN NULL ELSE -NULL END',
            '1, CASE WHEN TRUE THEN -NULL ELSE NULL END',
            'CASE WHEN TRUE THEN -UNKNOWN ELSE NULL END'
        ] LOOP
            q := format('MATCH (n:%s) ORDER BY %s RETURN TRUE AS v',fixture.label,key);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1])
                AND pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites'),q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted an untyped signed input sort choice result in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOR control IN SELECT * FROM (VALUES
            ('CASE WHEN TRUE THEN -NULL ELSE 1 END','EXACT NUMERIC DATA',true,ARRAY[]::text[]),
            ('CASE TRUE WHEN TRUE THEN +(NULL) ELSE 1e0 END','FLOAT NUMERIC DATA',true,ARRAY[]::text[]),
            ('CASE WHEN TRUE THEN -CAST(NULL AS INTEGER) ELSE NULL END','EXACT NUMERIC DATA',true,ARRAY['GA05']),
            ('NULLIF(1,+CAST(NULL AS INTEGER))','EXACT NUMERIC DATA',true,ARRAY['GA05']),
            ('COALESCE(NULL,NULL)','BOOLEAN DATA',true,ARRAY[]::text[]),
            ('COALESCE(1,+(NULL))','EXACT NUMERIC DATA',true,ARRAY[]::text[]),
            ('COALESCE(NULLIF(-(NULL+1),1),2)',NULL,true,ARRAY[]::text[])
        ) AS controls(expr,base,nullable,flags) LOOP
            q := format('MATCH (n:%s) ORDER BY %s RETURN TRUE AS v',fixture.label,control.expr);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,CASE WHEN cardinality(control.flags)=0 THEN '[]'::jsonb ELSE jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST'))) END) AND
                pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites',CASE WHEN cardinality(control.flags)=0 THEN '[]'::jsonb ELSE jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST'))) END),q;
            IF control.base IS NOT NULL THEN
                ASSERT pg_temp.check_input_sort_key('sort_null_sites',q,control.base,control.nullable),q;
            END IF;
            ASSERT (SELECT count(*)=fixture.row_count AND count(v)=fixture.row_count AND coalesce(bool_and(v),true)
                FROM gql.request(q) t(v boolean)),q;
        END LOOP;
        FOREACH key IN ARRAY ARRAY[
            'CASE WHEN TRUE THEN -NULL ELSE NULL END',
            'CASE TRUE WHEN TRUE THEN +(NULL) ELSE NULL END',
            'COALESCE(NULL,+(NULL))','NULLIF(-NULL,1)'
        ] LOOP
            q := format('MATCH (n:%s) RETURN TRUE AS v ORDER BY %s',fixture.label,key);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1],NULL,jsonb_build_array(jsonb_build_array('GQ14',strpos(q,'ORDER BY ')+9))) AND
                pg_temp.check_heading_flags(q, ARRAY[1],'sort_null_sites',jsonb_build_array(jsonb_build_array('GQ14',strpos(q,'ORDER BY ')+9))),q;
            ASSERT (SELECT count(*)=fixture.row_count AND count(v)=fixture.row_count AND coalesce(bool_and(v),true)
                FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $input_sort_choice_result_null$;

-- §§16.17 SR 5, 20.9, 20.21 SR 3 and 21.2 SR 67. A unit aggregate
-- supplies no numeric type to a signed NULL. Inspect each written key
-- before compacting long conditionals or visiting any input rows.
DO $input_sort_aggregate_signs$
DECLARE
    fixture record;
    k text;
    q text;
    flags jsonb;
    detail text;
    arms constant text := repeat('WHEN FALSE THEN -NULL ',260);
    nulls constant text := repeat('NULL,',550);
BEGIN
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    FOR fixture IN SELECT * FROM (VALUES
        ('ORDER BY %s RETURN TRUE AS v',1),
        ('MATCH (:SortRow) ORDER BY %s RETURN TRUE AS v',2),
        ('MATCH (:Absent) ORDER BY %s RETURN TRUE AS v',0),
        ('MATCH (:SortRow) ORDER BY %s MATCH (:Anchor) RETURN TRUE AS v',2),
        ('MATCH (:Absent) ORDER BY %s MATCH (:Anchor) RETURN TRUE AS v',0)
    ) AS inputs(template,rows) LOOP
        FOREACH k IN ARRAY ARRAY[
            'COUNT(-NULL)','COUNT(DISTINCT +(NULL))','TRUE,MIN(+(NULL))',
            'MAX(-NULLIF(NULL,NULL))','SUM(-NULL)','AVG(-NULL)',
            'COUNT(1)+COUNT(-NULL)','CASE WHEN COUNT(-NULL)=0 THEN TRUE END',
            'CASE WHEN COUNT(*)=1 THEN -NULL ELSE NULL END',
            'COUNT(COALESCE(-NULL,1))','COUNT(NULLIF(-NULL,1))',
            '(-NULL) IS NULL','TRUE,FALSE AND ((-NULL) IS NULL)','(-NULL)=NULL',
            'COUNT(NOT ((-NULL) IS NULL))','COUNT((-NULL)=(+NULL))',
            'COUNT(CASE '||arms||'ELSE NULL END)','COUNT(COALESCE('||nulls||'-NULL))'
        ] LOOP
            q := format(fixture.template,k);
            ASSERT pg_temp.check_heading_flags(q,ARRAY[]::integer[])
                AND pg_temp.check_heading_flags(q,ARRAY[]::integer[],'sort_null_sites'),q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted a nonnumeric signed sort operand in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOREACH k IN ARRAY ARRAY[
            'COUNT(NULL)','TRUE,MIN(-NULLIF(1,1))','COUNT(-CAST(NULL AS INTEGER))','COUNT(1+(-NULL))',
            'SUM(1+(-NULL))','AVG(1+(-NULL))','COUNT((-NULL)=1)',
            'CASE WHEN COUNT(*)=1 THEN -NULL ELSE 1 END',
            'COUNT(CASE '||arms||'ELSE 1 END)','COUNT(COALESCE('||nulls||'1,-NULL))'
        ] LOOP
            q := format(fixture.template,k);
            flags := CASE WHEN strpos(q,'CAST')>0
                THEN jsonb_build_array(jsonb_build_array('GA05',strpos(q,'CAST'))) ELSE '[]'::jsonb END;
            ASSERT pg_temp.check_heading_flags(q,ARRAY[]::integer[],NULL,flags)
                AND pg_temp.check_heading_flags(q,ARRAY[]::integer[],'sort_null_sites',flags),q;
            IF k IN ('COUNT(NULL)','COUNT(-CAST(NULL AS INTEGER))','COUNT(1+(-NULL))') THEN
                ASSERT pg_temp.check_input_sort_key('sort_null_sites',q,'EXACT NUMERIC DATA',false,
                    CASE k WHEN 'COUNT(NULL)' THEN 'BOOLEAN'
                           WHEN 'COUNT(-CAST(NULL AS INTEGER))' THEN 'INT32'
                           ELSE 'DECIMAL(131072,0)' END),q;
            END IF;
            ASSERT (SELECT count(*)=fixture.rows AND count(v)=fixture.rows AND coalesce(bool_and(v),true)
                    FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $input_sort_aggregate_signs$;

-- The final key is a projected name. Its INT64 declaration must not
-- change the argument check, even when the first RETURN sees no rows.
DO $projected_count_signs$
DECLARE
    fixture record;
    arg text;
    q text;
    detail text;
    arms constant text := repeat('WHEN FALSE THEN -NULL ',260);
    nulls constant text := repeat('NULL,',550);
BEGIN
    PERFORM gql.request('SESSION SET GRAPH sort_null_sites');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (:SortRow) ',2),('MATCH (:Absent) ',0)
    ) AS f(prefix,rows) LOOP
        FOREACH arg IN ARRAY ARRAY[
            '(-NULL) IS NULL','(-NULL)=NULL','CASE '||arms||'ELSE NULL END','COALESCE('||nulls||'-NULL)'
        ] LOOP
            q := fixture.prefix||'RETURN COUNT('||arg||') AS v ORDER BY v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'sort_null_sites')),q;
            BEGIN
                PERFORM FROM gql.request(q) t(v bigint);
                RAISE EXCEPTION 'accepted a nonnumeric signed projection operand in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOREACH arg IN ARRAY ARRAY['CASE '||arms||'ELSE 1 END','COALESCE('||nulls||'1,-NULL)'] LOOP
            q := fixture.prefix||'RETURN COUNT('||arg||') AS v ORDER BY v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'sort_null_sites')),q;
            ASSERT (SELECT count(*)=fixture.rows AND count(v)=fixture.rows AND coalesce(bool_and(v=1),true)
                    FROM gql.request(q) t(v bigint)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $projected_count_signs$;
ROLLBACK;

-- §§16.17 SR 5 e), 20.21 SR 3 and 21.2 SR 67. Intermediate
-- sort admission is independent of packing and input cardinality.
BEGIN;
DO $packed_sort_null_admission$
DECLARE
    stages integer;
    fixture record;
    key text;
    prefix text;
    suffix text;
    source text;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH packed_sort_null_sites ANY');
    PERFORM gql.request('SESSION SET GRAPH packed_sort_null_sites');
    PERFORM gql.request('INSERT (p:Pad)-[:Forward]->(:Middle)-[:Back]->(p)');
    PERFORM gql.request('INSERT (:Source)-[:Link]->(:Leaf)');
    PERFORM gql.request('INSERT (:Source)-[:Link]->(:Leaf)');
    FOR stages IN 24..25 LOOP
        SELECT string_agg(format(' MATCH (p)-[:Forward]->(m%s:Middle)-[:Back]->(p)',i),
                          '' ORDER BY i) FILTER (WHERE i<=13),
               string_agg(format(' MATCH (p)-[:Forward]->(m%s:Middle)-[:Back]->(p)',i),
                          '' ORDER BY i) FILTER (WHERE i>13)
            INTO prefix,suffix FROM generate_series(1,stages) AS s(i);
        FOR fixture IN SELECT * FROM (VALUES ('Source',2),('Absent',0)) AS inputs(label,row_count) LOOP
            source := format('MATCH (p:Pad) MATCH (n:%s)-[:Link]->(:Leaf)',fixture.label)||prefix;
            q := source||' ORDER BY n'||suffix||' RETURN TRUE AS v';
            ASSERT pg_temp.fixed_match_packing('packed_sort_null_sites',q)=(stages=25),q;
            FOREACH key IN ARRAY ARRAY[
                '-NULL','1, -NULL','CASE WHEN TRUE THEN -NULL ELSE NULL END','COALESCE(-NULL,1)',
                '1, COUNT(-NULL)'
            ] LOOP
                q := source||' ORDER BY '||key||suffix||' RETURN TRUE AS v';
                ASSERT pg_temp.check_heading_flags(q, ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i) FROM generate_series(1,stages+2) AS t(i)))
                    AND pg_temp.check_heading_flags(q, ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i) FROM generate_series(1,stages+2) AS t(i)),'packed_sort_null_sites'),q;
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'accepted a nonnumeric intermediate sort key in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
            FOREACH key IN ARRAY ARRAY[
                'NULL','(-NULL) + 1e0','CASE WHEN TRUE THEN -NULL ELSE 1 END','1, COUNT(1+(-NULL))'
            ] LOOP
                q := source||' ORDER BY '||key||suffix||' RETURN TRUE AS v';
                ASSERT pg_temp.check_heading_flags(q, ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i) FROM generate_series(1,stages+2) AS t(i)))
                    AND pg_temp.check_heading_flags(q, ARRAY(SELECT regexp_instr(q,'\mMATCH\M',1,i) FROM generate_series(1,stages+2) AS t(i)),'packed_sort_null_sites'),q;
                ASSERT pg_temp.fixed_match_packing('packed_sort_null_sites',q)=(stages=25),q;
                ASSERT (SELECT count(*)=fixture.row_count AND coalesce(bool_and(v),true)
                    FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
    q := 'ORDER BY -NULL RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
        AND NOT EXISTS (SELECT FROM gql.flag(q,'packed_sort_null_sites')),q;
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'accepted a nonnumeric initial sort key in %',q;
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
            AND detail = 'Status: error: syntax error or access rule violation',q;
    END;
    q := 'ORDER BY NULL RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
        AND NOT EXISTS (SELECT FROM gql.flag(q,'packed_sort_null_sites')),q;
    ASSERT (SELECT count(*)=1 AND bool_and(v) FROM gql.request(q) t(v boolean)),q;
END $packed_sort_null_admission$;
ROLLBACK;

-- §4.15.4 D16. Read the same material and null-extended parent
-- fields from an inner candidate on both sides of the pack threshold.
BEGIN;
CREATE FUNCTION pg_temp.check_nullable_child_amendment(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_nullable_child_amendment' LANGUAGE C STRICT;
DO $packed_child_amendment$
DECLARE
    stages integer;
    predicate text;
    seek_missing boolean;
    padding text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH child_amendment {
        (caller:Caller {word STRING,enabled BOOL}), (leaf:Leaf {word STRING}),
        (:Candidate {word STRING}), (:Witness {word STRING}), (pad:Pad),
        (caller)-[:Chosen {enabled BOOL}]->(leaf),
        (caller)-[:Fwd]->(pad), (pad)-[:Back]->(caller)
    }');
    PERFORM gql.request('SESSION SET GRAPH child_amendment');
    PERFORM gql.request('INSERT
        (:Caller {word:''yes'',enabled:TRUE})-[:Chosen {enabled:TRUE}]->(:Leaf {word:''kept''}),
        (:Caller {word:''yes'',enabled:TRUE}),(:Caller {word:''no'',enabled:TRUE}),
        (:Caller {word:''yes'',enabled:FALSE})');
    PERFORM gql.request('INSERT (:Candidate {word:''yes''}),(:Candidate {word:''no''}),(:Witness {word:''yes''})');
    PERFORM gql.request('MATCH (n:Caller) INSERT (n)-[:Fwd]->(:Pad)-[:Back]->(n)');

    FOR stages IN 24..25 LOOP
        SELECT string_agg(format(' MATCH (n)-[:Fwd]->(pad%s:Pad)-[:Back]->(n)',i),'' ORDER BY i)
            INTO STRICT padding FROM generate_series(1,stages) AS t(i);
        FOR predicate,seek_missing IN VALUES
            ('o IS NULL AND e IS NULL',true),
            ('o.word=''kept'' AND e.enabled IS TRUE',false)
        LOOP
            q := format($gql$MATCH (n:Caller) OPTIONAL MATCH (n)-[e:Chosen]->(o:Leaf)%s
                RETURN n.word='yes' AS caller_yes,n.enabled IS TRUE AS caller_enabled,o IS NULL AS missing,
                    EXISTS { MATCH (c:Candidate) WHERE EXISTS {
                        MATCH (w:Witness) WHERE w.word=c.word AND c.word=n.word AND n.enabled IS TRUE AND (%s)
                        RETURN TRUE AS witness } RETURN c } AS hit$gql$,padding,predicate);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'child_amendment')),q;
            ASSERT pg_temp.check_nullable_child_amendment('child_amendment',q,stages=25),q;
            ASSERT NOT EXISTS (
                WITH expected AS (
                    VALUES (true,true,false,NOT seek_missing),(true,true,true,seek_missing),
                           (false,true,true,false),(true,false,true,false)
                ), actual AS (
                    SELECT * FROM gql.request(q)
                        t(caller_yes boolean,caller_enabled boolean,missing boolean,hit boolean)
                )
                (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                UNION ALL
                (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
            ),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $packed_child_amendment$;
ROLLBACK;

-- §5.3.4 D2. Check the arguments supplied at each invocation, including
-- requests that must fail before, or only during, child evaluation.
BEGIN;
CREATE FUNCTION pg_temp.check_invocation(q text, graph_name text, args gql.parameter[],
                                         want boolean, expected_state text) RETURNS boolean
LANGUAGE plpgsql AS $check$
DECLARE
    hit boolean;
    detail text;
    marker text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,graph_name)),q;
    BEGIN
        SELECT v INTO STRICT hit FROM gql.request(q,args) t(v boolean);
        RETURN expected_state='00000' AND hit IS NOT DISTINCT FROM want;
    EXCEPTION WHEN SQLSTATE '42000' OR division_by_zero THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL,marker=PG_EXCEPTION_CONTEXT;
        ASSERT SQLSTATE=expected_state AND split_part(marker,E'\n',1)='GQL request exception '||SQLSTATE,q;
        IF SQLSTATE='42000' THEN
            RETURN SQLERRM='missing GQL parameter "missing103"'
                AND detail='Status: error: syntax error or access rule violation';
        ELSE
            RETURN SQLERRM='division by zero' AND detail='Status: error: data exception - division by zero';
        END IF;
    END;
END $check$;

-- §4.7.3 and §22.1. The initial graph and named arguments belong to
-- this request. A missing argument fails even with no candidate path.
DO $invocation_sites$
DECLARE
    g text;
    depth integer;
    sample record;
    swapped constant gql.parameter[] := ARRAY[
        ROW('first103',gql.pack_property_scalar(false))::gql.parameter,
        ROW('second103',gql.pack_property_scalar(true))::gql.parameter];
    args gql.parameter[];
    first_test text;
    second_test text;
    premise text;
    q text;
    code text;
BEGIN
    PERFORM gql.request('CREATE GRAPH pos103 ANY CREATE GRAPH neg103 ANY CREATE GRAPH empty103 ANY');
    PERFORM gql.request('SESSION SET GRAPH pos103');
    PERFORM gql.request('INSERT (:A {p:TRUE})-[:L {p:TRUE}]->(:B {p:FALSE}),(:D),(:D)');
    PERFORM gql.request('SESSION SET GRAPH neg103');
    PERFORM gql.request('INSERT (:A {p:FALSE})-[:L {p:TRUE}]->(:B {p:TRUE}),(:D),(:D)');
    PERFORM gql.request('SESSION SET VALUE $first103 = TRUE SESSION SET VALUE $second103 = FALSE');
    FOREACH g IN ARRAY ARRAY['pos103','neg103','empty103'] LOOP
        PERFORM gql.request('SESSION SET GRAPH '||g);
        FOREACH depth IN ARRAY ARRAY[0,520] LOOP
            FOR sample IN SELECT * FROM (VALUES
                ('saved','both',true,false),
                ('opposite','both',false,true),
                ('reverse','both',false,true),
                ('null','first',false,true),
                ('null','both',false,false),
                ('missing','first',false,false),
                ('saved','flip',false,true)
            ) AS cases(binding,form,pos_ok,neg_ok) LOOP
                args := CASE sample.binding
                    WHEN 'opposite' THEN swapped
                    WHEN 'reverse' THEN ARRAY[swapped[2],swapped[1]]
                    WHEN 'null' THEN ARRAY[ROW('first103',gql.pack_null_parameter('boolean'))::gql.parameter]
                    ELSE ARRAY[]::gql.parameter[] END;
                first_test := '(CASE WHEN $first103 IS TRUE THEN a.p IS TRUE ELSE b.p IS TRUE END)';
                second_test := replace(first_test,'first103','second103');
                IF sample.binding='missing' THEN
                    first_test := replace(first_test,'first103','missing103');
                END IF;
                premise := CASE sample.form WHEN 'first' THEN first_test
                    WHEN 'both' THEN first_test||' AND NOT '||second_test
                    ELSE second_test||' AND NOT '||first_test END;
                q := 'RETURN COALESCE('||repeat('NULLIF(EXISTS { RETURN COUNT(*) AS ok }, TRUE),',depth)||
                    'EXISTS { (a:A)-[e:L]->(b:B) WHERE a IS NOT NULL AND b IS NOT NULL AND e IS NOT NULL AND
                     EXISTS { MATCH (a)-[e:L]->(b),(:D) RETURN COUNT(1/CASE WHEN e.p IS TRUE AND '||
                     premise||' THEN 1 ELSE 0 END) AS proof } }, FALSE) AS v';
                code := CASE WHEN sample.binding='missing' THEN '42000'
                    WHEN g='empty103' OR (g='pos103' AND sample.pos_ok) OR (g='neg103' AND sample.neg_ok)
                    THEN '00000' ELSE '22012' END;
                ASSERT pg_temp.check_invocation(q,g,args,g<>'empty103',code),q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET PARAMETER $first103');
    PERFORM gql.request('SESSION RESET PARAMETER $second103');
    PERFORM gql.request('SESSION RESET GRAPH');
END $invocation_sites$;

-- §§16.3, 16.4 and 22.6. NULL in the expectation table means that no
-- directed path reaches the predicate. FALSE means a reached false test.
DO $invocation_patterns$
DECLARE
    g text;
    sample record;
    value_arg boolean;
    args gql.parameter[];
    mode text;
    predicate text;
    q text;
    observed_path boolean;
    ok boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH one103 ANY CREATE GRAPH two103 ANY');
    PERFORM gql.request('SESSION SET GRAPH one103');
    PERFORM gql.request('INSERT (:A {p:TRUE})-[:L {p:TRUE}]->(:B {p:FALSE}),
        (:B {p:FALSE})-[:M {p:FALSE}]->(:A {p:TRUE}),(:D),(:D)');
    PERFORM gql.request('SESSION SET GRAPH two103');
    PERFORM gql.request('INSERT (:B {p:TRUE})-[:L {p:FALSE}]->(:A {p:FALSE}),
        (:A {p:FALSE})-[:M {p:TRUE}]->(:B {p:TRUE}),(:D),(:D)');
    FOREACH g IN ARRAY ARRAY['one103','two103'] LOOP
        PERFORM gql.request('SESSION SET GRAPH '||g);
        FOR sample IN SELECT * FROM (VALUES
            ('(a:A)-[e:L]->(b:B)','a.p IS TRUE',true,NULL),
            ('(b:B)<-[e:L]-(a:A)','a.p IS TRUE',true,NULL),
            ('(a:A)-[e:L]->(b:B)','b.p IS TRUE',false,NULL),
            ('(a:A)<-[e:L]-(b:B)','e.p IS TRUE',NULL,false),
            ('(a:A)<-[e:L]-(b:B)','a.p IS FALSE AND b.p IS TRUE',NULL,true),
            ('(a:A)-[e:M]->(b:B)','e.p IS TRUE',NULL,true),
            ('(a:A)<-[e:M]-(b:B)','e.p IS TRUE',false,NULL),
            ('(a:A)-[e:Z]->(b:B)','e.p IS TRUE',NULL,NULL)
        ) AS cases(path,condition,one_value,two_value) LOOP
            observed_path := CASE WHEN g='one103' THEN sample.one_value ELSE sample.two_value END;
            FOREACH value_arg IN ARRAY ARRAY[true,false,NULL::boolean] LOOP
                args := ARRAY[ROW('arg',CASE WHEN value_arg IS NULL THEN gql.pack_null_parameter('boolean')
                                            ELSE gql.pack_property_scalar(value_arg) END)::gql.parameter];
                ok := coalesce(value_arg=observed_path,false);
                predicate := 'CASE $arg WHEN TRUE THEN '||sample.condition||
                    ' WHEN FALSE THEN NOT ('||sample.condition||') ELSE FALSE END';
                FOREACH mode IN ARRAY ARRAY['guard','child','aggregate'] LOOP
                    q := 'RETURN EXISTS { '||sample.path||
                        ' WHERE a IS NOT NULL AND b IS NOT NULL AND e IS NOT NULL AND '||
                        CASE mode WHEN 'guard' THEN '('||predicate||')'
                            WHEN 'child' THEN 'EXISTS { MATCH (:D) WHERE ('||predicate||') RETURN TRUE AS c }'
                            ELSE 'EXISTS { MATCH (:D) RETURN COUNT(1/CASE WHEN '||predicate||
                                 ' THEN 1 ELSE 0 END) AS c }' END||' } AS v';
                    ASSERT pg_temp.check_invocation(q,g,args,ok,
                        CASE WHEN mode='aggregate' AND observed_path IS NOT NULL AND NOT ok
                             THEN '22012' ELSE '00000' END),q;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $invocation_patterns$;
ROLLBACK;

-- §5.3.4 D2. A packed path product seeks by its preceding node slot.
-- The following match consumes that product and preserves all earlier slots.
BEGIN;
CREATE FUNCTION pg_temp.check_packed_product_positions(text,text,boolean DEFAULT false) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_packed_product_positions' LANGUAGE C STRICT;
DO $packed_product_positions$
DECLARE
    optional boolean;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH packed_producer ANY');
    PERFORM gql.request('SESSION SET GRAPH packed_producer');
    PERFORM gql.request('INSERT (:P305Owner)-[:Carry]->(:P305Start)-[:Enter]->(a:P305Cycle)-[:Loop]->(a),
        (:P305Owner)-[:Carry]->(:P305Start)-[:Enter]->(b:P305Cycle)-[:Loop]->(b),
        (a)-[:Offer]->(:P305Addon)');

    FOREACH optional IN ARRAY ARRAY[false,true] LOOP
        q := 'MATCH (host:P305Owner)-[saved:Carry]->(prior:P305Start)
            MATCH (prior:P305Start)-[step:Enter]->(tail:P305Cycle)' ||
            repeat('-[:Loop]->()',63) || CASE WHEN optional THEN ' OPTIONAL' ELSE '' END ||
            ' MATCH (tail)-[added:Offer]->(addon:P305Addon)
            RETURN host,saved,prior,step,tail,added,addon';
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN optional THEN ARRAY[]::integer[] ELSE ARRAY[1,strpos(q,'MATCH (prior:'),strpos(q,'MATCH (tail)')] END),q;
        ASSERT pg_temp.check_heading_flags(q, CASE WHEN optional THEN ARRAY[]::integer[] ELSE ARRAY[1,strpos(q,'MATCH (prior:'),strpos(q,'MATCH (tail)')] END,'packed_producer'),q;
        ASSERT pg_temp.check_packed_product_positions('packed_producer',q),q;
        ASSERT (
            WITH expected AS (
                SELECT saved.source,saved.id,saved.target,step.id,step.target,added.id,added.target,
                       added.id IS NULL,added.target IS NULL
                FROM packed_producer.edges saved
                JOIN packed_producer.edges step ON step.source=saved.target AND step.label='Enter'
                LEFT JOIN packed_producer.edges added ON added.source=step.target AND added.label='Offer'
                WHERE saved.label='Carry' AND (optional OR added.id IS NOT NULL)
            ), actual AS (
                SELECT (host).id,(saved).id,(prior).id,(step).id,(tail).id,(added).id,(addon).id,
                       added IS NOT DISTINCT FROM NULL,addon IS NOT DISTINCT FROM NULL
                FROM gql.request(q) AS t(host gql.typed_node_value,saved gql.typed_edge_value,
                    prior gql.typed_node_value,step gql.typed_edge_value,tail gql.typed_node_value,
                    added gql.typed_edge_value,addon gql.typed_node_value)
            )
            SELECT (SELECT count(*) FROM actual) = CASE WHEN optional THEN 2 ELSE 1 END
                AND NOT EXISTS (
                    (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                    UNION ALL
                    (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
                )
        ),q;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $packed_product_positions$;

-- §5.3.4 D2. Two parallel edges on the same endpoints need separate
-- inherited identities. A NULL edge eliminates the required product
-- even when both material endpoint nodes have candidate edges.
DO $packed_predecessor_edges$
DECLARE
    loops integer;
    optional boolean;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH packed_predecessor ANY');
    PERFORM gql.request('SESSION SET GRAPH packed_predecessor');
    PERFORM gql.request('INSERT
        (host:P317Owner)-[:Anchor]->(prior:P317Start)-[:Enter]->(tail:P317Cycle)-[:Loop]->(tail),
        (host)-[:Carry {ok:TRUE}]->(prior),(host)-[:Carry {ok:TRUE}]->(prior)');
    PERFORM gql.request('INSERT
        (host:P317Owner)-[:Anchor]->(prior:P317Start)-[:Enter]->(tail:P317Cycle)-[:Loop]->(tail),
        (host)-[:Carry {ok:FALSE}]->(prior),(host)-[:Carry {ok:FALSE}]->(prior)');

    ASSERT (SELECT count(*)=4 FROM packed_predecessor.edges WHERE label='Carry');
    FOREACH loops IN ARRAY ARRAY[0,62] LOOP
        FOREACH optional IN ARRAY ARRAY[false,true] LOOP
            q := 'MATCH (host:P317Owner)-[anchor:Anchor]->(prior:P317Start)
                OPTIONAL MATCH (host)-[saved:Carry]->(prior) WHERE saved.ok IS TRUE ' ||
                CASE WHEN optional THEN 'OPTIONAL ' ELSE '' END ||
                'MATCH (host)-[saved:Carry]->(prior)-[step:Enter]->(tail:P317Cycle)' ||
                repeat('-[:Loop]->()',loops) ||
                ' RETURN host,anchor,prior,saved,step,tail';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'packed_predecessor')),q;
            IF loops=0 THEN
                ASSERT NOT pg_temp.fixed_match_packing('packed_predecessor',q),q;
            ELSE
                ASSERT pg_temp.check_packed_product_positions('packed_predecessor',q,true),q;
            END IF;
            ASSERT (
                WITH expected AS (
                    SELECT anchor.source,anchor.id,anchor.target,saved.id,
                           CASE WHEN saved.id IS NOT NULL THEN step.id END,
                           CASE WHEN saved.id IS NOT NULL THEN step.target END,
                           saved.id IS NULL,saved.id IS NULL,saved.id IS NULL
                    FROM packed_predecessor.edges anchor
                    LEFT JOIN packed_predecessor.edges saved ON saved.source=anchor.source
                        AND saved.target=anchor.target AND saved.label='Carry'
                        AND gql._property_frame_to_jsonb(gql.get_property_scalar(saved.properties,'ok'))='true'::jsonb
                    JOIN packed_predecessor.edges step ON step.source=anchor.target AND step.label='Enter'
                    WHERE anchor.label='Anchor' AND (optional OR saved.id IS NOT NULL)
                ), actual AS MATERIALIZED (
                    SELECT (host).id,(anchor).id,(prior).id,(saved).id AS saved_id,(step).id,(tail).id,
                           saved IS NOT DISTINCT FROM NULL,step IS NOT DISTINCT FROM NULL,tail IS NOT DISTINCT FROM NULL
                    FROM gql.request(q) AS t(host gql.typed_node_value,anchor gql.typed_edge_value,
                        prior gql.typed_node_value,saved gql.typed_edge_value,
                        step gql.typed_edge_value,tail gql.typed_node_value)
                )
                SELECT (SELECT count(*) FROM actual)=CASE WHEN optional THEN 3 ELSE 2 END
                    AND (SELECT count(DISTINCT saved_id) FROM actual)=2
                    AND NOT EXISTS (
                        (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                        UNION ALL
                        (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
                    )
            ),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $packed_predecessor_edges$;
ROLLBACK;

-- §4.3.6 D20, D24. In the outer shorthand all three names have
-- explicit references. Both child forms receive the complete record.
BEGIN;
DO $join_fixed_fields$
DECLARE
    seed text;
    c record;
    child text;
    predicate text;
    q text;
    z boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH fixed_join ANY');
    PERFORM gql.request('SESSION SET GRAPH fixed_join');
    PERFORM gql.request('INSERT (u:A)-[:L]->(v:B),(u)-[:R]->(v),(v)-[:L]->(u),(u)-[:L]->(u)');
    FOREACH seed IN ARRAY ARRAY['(a:A)-[e:L]->(b:B)','(a:Missing)-[e:L]->(b:B)'] LOOP
        FOR c IN SELECT * FROM (VALUES
            ('(a)-[e:L]->(b)',true), ('(b)<-[e:L]-(a)',true),
            ('(b)-[e:L]->(a)',false), ('(a)-[e:R]->(b)',false),
            ('(a)-[e:Missing]->(b)',false), ('(b)<-[e]-(a)',true),
            ('(a)<-[e]-(b)',false), ('(a:A)-[e]-(b:B)',true), ('(b:A)-[e]-(a:B)',false)
        ) t(pattern,hit) LOOP
            FOREACH child IN ARRAY ARRAY['MATCH '||c.pattern||' RETURN TRUE AS w',c.pattern] LOOP
                FOREACH predicate IN ARRAY ARRAY[
                    'a IS NOT NULL AND b IS NOT NULL AND e IS NOT NULL AND EXISTS { '||child||' }',
                    'EXISTS { '||child||' } AND e IS NOT NULL AND a IS NOT NULL AND b IS NOT NULL'
                ] LOOP
                    q := 'RETURN EXISTS { '||seed||' WHERE '||predicate||' } AS z';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'fixed_join')),q;
                    SELECT * INTO STRICT z FROM gql.request(q) t(z boolean);
                    ASSERT z IS NOT DISTINCT FROM (c.hit AND strpos(seed,'Missing')=0),q;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $join_fixed_fields$;

-- §§4.15.4 D16, 5.3.2.6 D1. Keep the incoming names distinct from
-- those added by a child. An explicit YIELD is a GQ19 control only.
CREATE FUNCTION pg_temp.check_nested_yield(text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_nested_yield' LANGUAGE C STRICT;
DO $nested_record_inputs$
DECLARE
    seed text;
    edge record;
    policy text;
    condition text;
    field text;
    names text;
    q text;
    hit boolean;
    flags text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH child_records ANY');
    PERFORM gql.request('SESSION SET GRAPH child_records');
    PERFORM gql.request('INSERT (a:A {p:TRUE})-[:L {p:TRUE}]->(b:B {p:FALSE}),(:D),(:D)');
    FOREACH seed IN ARRAY ARRAY['A','Missing'] LOOP
        FOR edge IN VALUES ('(a)-[e:L]->(b)',true),('(b)<-[e:L]-(a)',true),('(a)<-[e:L]-(b)',false) LOOP
            -- The two duplicate witnesses must not obscure a wrong
            -- endpoint or a missing edge in the aggregate operand.
            FOREACH field IN ARRAY ARRAY['','a','b','e'] LOOP
                condition := 'a.p IS TRUE AND b.p IS FALSE AND e.p IS TRUE';
                IF field<>'' THEN
                    condition := replace(condition,field||'.p IS ',field||'.p IS NOT ');
                END IF;
                q := 'RETURN EXISTS { (a:'||seed||')-[e:L]->(b:B) WHERE a IS NOT NULL AND b IS NOT NULL
                    AND e IS NOT NULL AND EXISTS { MATCH '||edge.column1||',(:D)
                    RETURN COUNT(1/CASE WHEN '||condition||' THEN 1 ELSE 0 END) AS proof } } AS hit';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'child_records')),q;
                BEGIN
                    SELECT * INTO STRICT hit FROM gql.request(q) t(hit boolean);
                    ASSERT hit IS NOT DISTINCT FROM (seed='A' AND edge.column2 AND field=''),q;
                    ASSERT seed='Missing' OR NOT edge.column2 OR field='',q;
                EXCEPTION WHEN division_by_zero THEN
                    ASSERT seed='A' AND edge.column2 AND field<>'',q;
                END;
            END LOOP;
        END LOOP;
        FOREACH policy IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
            FOREACH names IN ARRAY ARRAY['','YIELD a,m'] LOOP
                FOREACH field IN ARRAY ARRAY['m','m AS m','*'] LOOP
                    q := 'RETURN EXISTS { (a:'||seed||') WHERE a IS NOT NULL AND EXISTS {
                        MATCH (a:A),(m:B) '||names||' RETURN '||policy||field||' } } AS hit';
                    flags := CASE WHEN names='' THEN ARRAY[]::text[] ELSE ARRAY['GQ19@'||strpos(q,'YIELD')] END;
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=flags,q;
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'child_records'))=flags,q;
                    SELECT * INTO STRICT hit FROM gql.request(q) t(hit boolean);
                    ASSERT pg_temp.check_nested_yield(q),q;
                    ASSERT hit IS NOT DISTINCT FROM (seed='A'),q;
                END LOOP;
            END LOOP;
            FOREACH field IN ARRAY ARRAY['a','a AS a'] LOOP
                q := 'RETURN EXISTS { (a:'||seed||') WHERE a IS NOT NULL AND EXISTS {
                    MATCH (a:A) RETURN '||policy||field||' } } AS hit';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'child_records')),q;
                BEGIN
                    PERFORM FROM gql.request(q) t(hit boolean);
                    RAISE EXCEPTION 'missed a fixed name conflict in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    ASSERT SQLERRM='GQL RETURN name "a" conflicts with a fixed outer binding',q;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $nested_record_inputs$;
ROLLBACK;

-- §4.3.6 D20/D24: equal complete headings at the join under test.
-- The named seed and the nullable preparation are fixture setup, not
-- evidence about the conformance of joins between different headings.
BEGIN;
DO $join_setup$
BEGIN
    PERFORM gql.request('CREATE GRAPH join_bags ANY');
    PERFORM gql.request('SESSION SET GRAPH join_bags');
    PERFORM gql.request('INSERT
        (a:JoinSite)-[:JoinArc {keep:TRUE}]->(b:JoinSite),
        (a)-[:JoinArc {keep:FALSE}]->(b),
        (b)-[:JoinArc {keep:TRUE}]->(a),
        (c:JoinSite)-[:JoinArc {keep:TRUE}]->(c)');
    PERFORM gql.request('INSERT (d:JoinSite)-[:JoinArc {keep:FALSE}]->(d),
        (:JoinDup),(:JoinDup),(p:JoinOne)-[:JoinPad]->(p)');
END $join_setup$;

-- Independent relation over stored IDs. The two parallel arcs have the
-- same endpoints but different identities. Only one is selected.
CREATE TEMP VIEW join_arc AS
SELECT source AS u,id AS e,target AS v,
       gql._property_frame_to_jsonb(gql.get_property_scalar(properties,'keep'))='true'::jsonb AS chosen,
       gql.property_map_send(properties) AS payload
FROM join_bags.edges WHERE label='JoinArc' AND directed;
CREATE TEMP VIEW join_incoming AS
SELECT false AS nullable_seed,a.u,a.e,a.v,a.payload FROM join_arc a
UNION ALL
SELECT true,n.id,a.e,a.v,a.payload FROM join_bags.nodes n
LEFT JOIN join_arc a ON a.u=n.id AND a.chosen
WHERE n.labels @> ARRAY['JoinSite'];

DO $join_bags$
DECLARE
    packed boolean;
    nullable boolean;
    fallback boolean;
    pad text;
    seed text;
    q text;
    c record;
    target_rows integer;
    checked integer := 0;
BEGIN
    ASSERT (SELECT count(*)=5 AND count(*) FILTER (WHERE chosen)=3
                    AND count(*) FILTER (WHERE u=v)=2 FROM join_arc);
    ASSERT (SELECT count(*)=4 AND count(*) FILTER (WHERE e IS NULL AND v IS NULL)=1
            FROM join_incoming WHERE nullable_seed);
    ASSERT (SELECT count(*)=2 FROM join_bags.nodes WHERE labels @> ARRAY['JoinDup']);
    FOREACH packed IN ARRAY ARRAY[false,true] LOOP
        -- The anonymous self-loop has exactly one walk at either length.
        -- Three or more patterns plus 2*63 slots exceed the 128-slot threshold.
        pad := '(:JoinOne)'||repeat('-[:JoinPad]->()',CASE WHEN packed THEN 63 ELSE 0 END);

        -- Empty headings preserve independent anonymous witnesses, including
        -- all four copies of the empty record when both sides have two rows.
        FOR c IN SELECT * FROM (VALUES
            ('JoinDup','JoinDup',4),('JoinDup','JoinNone',0),
            ('JoinNone','JoinDup',0),('JoinNone','JoinNone',0)
        ) t(lhs,rhs,n) LOOP
            q := format('MATCH %s,(:%s) MATCH (:%s) RETURN TRUE AS hit',pad,c.lhs,c.rhs);
            ASSERT pg_temp.fixed_match_packing('join_bags',q)=packed,q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'join_bags')),q;
            ASSERT (SELECT count(*)=c.n AND count(*) FILTER (WHERE hit)=c.n
                    FROM gql.request(q) t(hit boolean)),q;
            checked := checked+1;
        END LOOP;

        -- Shared u,v only. Independent anonymous arcs may have different IDs.
        -- Parallel edges contribute 2*2 aligned matches and 2*1 reversed.
        FOR c IN SELECT * FROM (VALUES
            ('(v)<-[:JoinArc]-(u)',false,28),('(v)-[:JoinArc]->(u)',true,24)
        ) t(pattern,opposed,n) LOOP
            q := format('MATCH %s,(:JoinDup),(u:JoinSite)-[:JoinArc]->(v:JoinSite)
                         MATCH %s,(:JoinDup) RETURN u,v',pad,c.pattern);
            ASSERT pg_temp.fixed_match_packing('join_bags',q)=packed,q;
            ASSERT (
                WITH expected AS (
                    SELECT a.u,a.v FROM join_arc a JOIN join_arc b
                        ON a.u=CASE WHEN c.opposed THEN b.v ELSE b.u END
                       AND a.v=CASE WHEN c.opposed THEN b.u ELSE b.v END
                    CROSS JOIN generate_series(1,4)
                ), actual AS MATERIALIZED (
                    SELECT (u).id,(v).id FROM gql.request(q) t(u gql.typed_node_value,v gql.typed_node_value)
                )
                SELECT (SELECT count(*) FROM expected)=c.n AND NOT EXISTS (
                    (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
                    UNION ALL (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                )
            ),q;
            checked := checked+1;
        END LOOP;

        FOREACH nullable IN ARRAY ARRAY[false,true] LOOP
            -- The last site has a real loop, but no selected loop. A
            -- null-extended edge must never bind to that real candidate.
            seed := 'MATCH '||pad||',(:JoinDup),(u:JoinSite)'||
                CASE WHEN nullable THEN
                    ' OPTIONAL MATCH (u)-[e:JoinArc]->(v:JoinSite) WHERE e.keep IS TRUE'
                ELSE '-[e:JoinArc]->(v:JoinSite)' END;

            -- Shared u,e,v in a different declaration order. Two incoming
            -- witnesses times two right witnesses per full identity match.
            FOR c IN SELECT * FROM (VALUES
                (false,false,'JoinDup', 20,20,12,14),
                (false,true, 'JoinDup', 12,16,12,14),
                (true, false,'JoinDup',  8,14, 4,10),
                (true, true, 'JoinDup',  4,12, 4,10),
                (false,false,'JoinNone', 0,10, 0, 8)
            ) t(opposed,selected,witness,ordinary_n,optional_n,nullable_n,nullable_optional_n) LOOP
                FOREACH fallback IN ARRAY ARRAY[false,true] LOOP
                    q := seed||CASE WHEN fallback THEN ' OPTIONAL MATCH ' ELSE ' MATCH ' END||
                        CASE WHEN c.opposed THEN '(v)-[e:JoinArc]->(u)' ELSE '(v)<-[e:JoinArc]-(u)' END||
                        ',(:'||c.witness||')'||CASE WHEN c.selected THEN ' WHERE e.keep IS TRUE' ELSE '' END||
                        ' RETURN u,e,v';
                    ASSERT pg_temp.fixed_match_packing('join_bags',q)=packed,q;
                    target_rows := CASE WHEN nullable AND fallback THEN c.nullable_optional_n
                                        WHEN nullable THEN c.nullable_n
                                        WHEN fallback THEN c.optional_n ELSE c.ordinary_n END;
                    ASSERT (
                        WITH candidates AS (
                            SELECT CASE WHEN c.opposed THEN b.v ELSE b.u END AS u,b.e,
                                   CASE WHEN c.opposed THEN b.u ELSE b.v END AS v
                            FROM join_arc b CROSS JOIN join_bags.nodes w
                            WHERE w.labels @> ARRAY[c.witness] AND (NOT c.selected OR b.chosen)
                        ), expected AS (
                            SELECT a.u,a.e,a.v,a.payload,true FROM join_incoming a
                            CROSS JOIN generate_series(1,2)
                            LEFT JOIN candidates b ON a.u=b.u AND a.e=b.e AND a.v=b.v
                            WHERE a.nullable_seed=nullable AND (fallback OR b.e IS NOT NULL)
                        ), actual AS MATERIALIZED (
                            SELECT (u).id,(e).id,(v).id,gql.property_map_send((e).properties),
                                   (u).graph='join_bags' AND
                                   CASE WHEN e IS NOT DISTINCT FROM NULL THEN v IS NOT DISTINCT FROM NULL
                                   ELSE (e).graph='join_bags' AND (v).graph='join_bags' AND (e).directed
                                       AND (e).label='JoinArc' AND (e).source=(u).id AND (e).target=(v).id END
                            FROM gql.request(q) t(u gql.typed_node_value,e gql.typed_edge_value,v gql.typed_node_value)
                        )
                        SELECT (SELECT count(*) FROM expected)=target_rows AND NOT EXISTS (
                            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
                            UNION ALL (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                        )
                    ),q;
                    checked := checked+1;
                END LOOP;
            END LOOP;

            -- The child starts from a fixed record and its own unit table.
            -- Count duplicate outer witnesses, but EXISTS is Boolean even
            -- when both inner witnesses match the fixed record.
            q := seed||' RETURN u,e,v,
                EXISTS { MATCH (v)<-[e:JoinArc]-(u),(:JoinDup) RETURN TRUE AS hit } AS aligned,
                EXISTS { MATCH (v)<-[e:JoinArc]-(u),(:JoinDup) WHERE e.keep IS TRUE RETURN TRUE AS hit } AS chosen,
                EXISTS { MATCH (v)-[e:JoinArc]->(u),(:JoinDup) RETURN TRUE AS hit } AS opposing,
                EXISTS { MATCH (v)<-[e:JoinArc]-(u),(:JoinNone) RETURN TRUE AS hit } AS absent';
            ASSERT pg_temp.fixed_match_packing('join_bags',q)=packed,q;
            ASSERT (
                WITH expected AS (
                    SELECT a.u,a.e,a.v,
                           EXISTS (SELECT FROM join_arc b WHERE b.u=a.u AND b.e=a.e AND b.v=a.v),
                           EXISTS (SELECT FROM join_arc b WHERE b.u=a.u AND b.e=a.e AND b.v=a.v AND b.chosen),
                           EXISTS (SELECT FROM join_arc b WHERE b.v=a.u AND b.e=a.e AND b.u=a.v),false
                    FROM join_incoming a CROSS JOIN generate_series(1,2) WHERE a.nullable_seed=nullable
                ), actual AS MATERIALIZED (
                    SELECT (u).id,(e).id,(v).id,aligned,chosen,opposing,absent
                    FROM gql.request(q) t(u gql.typed_node_value,e gql.typed_edge_value,v gql.typed_node_value,
                                          aligned boolean,chosen boolean,opposing boolean,absent boolean)
                )
                SELECT (SELECT count(*) FROM expected)=CASE WHEN nullable THEN 8 ELSE 10 END AND NOT EXISTS (
                    (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
                    UNION ALL (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                )
            ),q;
            checked := checked+1;
        END LOOP;
    END LOOP;
    ASSERT checked=56;
    PERFORM gql.request('SESSION RESET GRAPH');
END $join_bags$;
ROLLBACK;

-- Cross the packing boundary on the two sides independently. The
-- last shared field is an edge or node. For the negative controls all
-- earlier names match and the candidate exists, but that field differs.
BEGIN;
CREATE FUNCTION pg_temp.shared_join_widths(text,text,integer,integer,integer) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_shared_join_widths' LANGUAGE C STRICT;
DO $join_widths$
DECLARE
    path text := '(host)-[e1:Enter]->(n1:Cycle)';
    route record;
    seed text;
    tail text;
    pattern text;
    q text;
    outer_width integer;
    inner_width integer;
    names integer;
BEGIN
    PERFORM gql.request('CREATE GRAPH join_widths ANY');
    PERFORM gql.request('SESSION SET GRAPH join_widths');
    PERFORM gql.request('INSERT (u:Owner)-[:Enter {ok:TRUE}]->(a:Cycle)-[:Loop]->(a),
        (u)-[:Enter {ok:FALSE}]->(a),
        (a)-[:JoinFinish]->(z:EndPoint)<-[:JoinTwin]-(a)-[:JoinOther]->(:EndPoint),(:Owner)');
    PERFORM gql.request('INSERT (:One),(:Pad),(:Pad)');
    FOR i IN 2..31 LOOP
        path := path||format('-[e%s:Loop]->(n%s)',i,i);
    END LOOP;
    FOREACH names IN ARRAY ARRAY[64,65] LOOP
        FOREACH outer_width IN ARRAY ARRAY[128,129] LOOP
            FOREACH inner_width IN ARRAY ARRAY[128,129] LOOP
                FOR route IN SELECT * FROM (VALUES
                    ('JoinFinish',1,true), ('JoinFinish',2,false), ('JoinTwin',0,false), ('JoinOther',0,false)
                ) r(label,skipped,hit) LOOP
                    -- For JoinOther the final edge is anonymous. To reach 65
                    -- shared names bind one additional node in the gap.
                    tail := path||repeat('-[:Loop]->()',30)||
                        CASE WHEN route.label='JoinOther' AND names=65 THEN '-[:Loop]->(n62)'
                             ELSE '-[:Loop]->()' END||
                        CASE WHEN route.label='JoinOther' THEN '-[:JoinFinish]->(n63:EndPoint)'
                             WHEN names=65 THEN '-[e63:JoinFinish]->(n63:EndPoint)'
                             ELSE '-[e63:JoinFinish]->(:EndPoint)' END;
                    seed := 'MATCH (host:Owner)'||CASE WHEN outer_width=129 THEN ',(:One)' ELSE '' END||
                        ' OPTIONAL MATCH '||tail;
                    pattern := replace(tail,':JoinFinish',':'||route.label)||',(:Pad)'||
                        CASE WHEN inner_width=129 THEN ',(:One)' ELSE '' END;
                    q := seed||' RETURN host AS u,e1 AS e,EXISTS { MATCH '||pattern||
                        ' WHERE e1.ok IS TRUE OFFSET '||route.skipped||' RETURN TRUE AS w } AS hit';
                    ASSERT pg_temp.shared_join_widths('join_widths',q,outer_width,inner_width,names),q;
                    ASSERT (
                        WITH expected AS (
                            SELECT a.id AS u,e.id AS e,route.hit AND coalesce(
                                gql._property_frame_to_jsonb(gql.get_property_scalar(e.properties,'ok'))='true'::jsonb,
                                false) AS hit
                            FROM join_widths.nodes a LEFT JOIN join_widths.edges e
                                ON e.source=a.id AND e.label='Enter'
                            WHERE a.labels @> ARRAY['Owner']
                        ), actual AS MATERIALIZED (
                            SELECT (u).id,(e).id,hit
                            FROM gql.request(q) t(u gql.typed_node_value,e gql.typed_edge_value,hit boolean)
                        )
                        SELECT (SELECT count(*) FROM expected)=3 AND NOT EXISTS (
                            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                            UNION ALL (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
                        )
                    ),q;
                    -- Without a filter or OFFSET the child may seek by identity.
                    IF names=65 AND outer_width=129 AND inner_width=129 AND route.skipped<>2 THEN
                        q := replace(q,' WHERE e1.ok IS TRUE OFFSET '||route.skipped,'');
                        ASSERT ARRAY(SELECT hit FROM gql.request(q)
                                     t(u gql.typed_node_value,e gql.typed_edge_value,hit boolean) ORDER BY hit)=
                            CASE WHEN route.hit THEN ARRAY[false,true,true] ELSE ARRAY[false,false,false] END,q;
                    END IF;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $join_widths$;
ROLLBACK;

-- §5.3.4 D2. The child's earlier MATCH contributes one slot.
-- The enclosing prefix still contains the anonymous gap between names.
BEGIN;
CREATE FUNCTION pg_temp.check_packed_enclosing_capture(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_packed_enclosing_capture' LANGUAGE C STRICT;
DO $packed_enclosing_capture$
DECLARE
    path text := '(host)-[e1:Enter]->(n1:P318Cycle)';
    short_path text := path;
    full_width boolean;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH packed_enclosing_edge ANY');
    PERFORM gql.request('SESSION SET GRAPH packed_enclosing_edge');
    PERFORM gql.request('INSERT
        (:P318Owner {ok:TRUE})-[:Enter {ok:TRUE}]->(a:P318Cycle)-[:Loop]->(a),
        (a)-[:P318Finish]->(:P318End),(:P318Pad)');
    PERFORM gql.request('INSERT
        (:P318Owner {ok:FALSE})-[:Enter {ok:FALSE}]->(b:P318Cycle)-[:Loop]->(b),
        (b)-[:P318Finish]->(:P318End)');

    FOR i IN 2..32 LOOP
        path := path || format('-[e%s:Loop]->(n%s)',i,i);
    END LOOP;
    path := path || repeat('-[:Loop]->()',31) || '-[e64:P318Finish]->(n64:P318End)';
    FOREACH full_width IN ARRAY ARRAY[false,true] LOOP
        q := 'MATCH (host:P318Owner) OPTIONAL MATCH ' || path || ' WHERE e1.ok IS TRUE ' ||
            'RETURN host.ok IS TRUE AS owner_ok,EXISTS { MATCH (:P318Pad) MATCH ' ||
            CASE WHEN full_width THEN path ELSE short_path END || ' RETURN TRUE AS witness } AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'packed_enclosing_edge')),q;
        ASSERT pg_temp.check_packed_enclosing_capture('packed_enclosing_edge',q,full_width),q;
        ASSERT NOT EXISTS (
            WITH expected AS (VALUES (TRUE,TRUE),(FALSE,FALSE)),
            actual AS MATERIALIZED (SELECT * FROM gql.request(q) AS t(owner_ok boolean,hit boolean))
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
        ),q;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $packed_enclosing_capture$;
ROLLBACK;

-- §§4.11.5 and 20.12 SR 11. A missing optional binding keeps
-- singleton degree. Fixed and packed patterns preserve both kinds of
-- element reference when a later predicate or nested pattern uses it.
BEGIN;
DO $nonlocal_singleton$
DECLARE
    route record;
    probe record;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH nonlocal_singleton ANY');
    PERFORM gql.request('SESSION SET GRAPH nonlocal_singleton');
    PERFORM gql.request('INSERT (:Origin {k:1})-[:Link {k:1}]->(:Target {k:1}),(:Origin),
        (:Other)-[:OtherLink]->(:Target),(:Pad)');

    FOR route IN SELECT * FROM (VALUES
        (''::text,false),(repeat('MATCH (:Pad) ',129),true)
    ) inputs(prefix,packed) LOOP
        FOR probe IN SELECT * FROM (VALUES
            ('EXISTS { (a)-[r:Link]->(b) }',true),
            ('EXISTS { MATCH (x)-[t:Link]->(y) WHERE t=r AND y=b RETURN TRUE AS yes }',true),
            ('EXISTS { MATCH (:Other)-[t:OtherLink]->(y) WHERE t=r OR y=b RETURN TRUE AS yes }',false)
        ) probes(body,match_present) LOOP
            q := route.prefix || 'MATCH (a:Origin) OPTIONAL MATCH (a)-[r:Link]->(b:Target) ' ||
                'RETURN b IS NOT NULL AS present,' || probe.body || ' AS hit';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'nonlocal_singleton')),q;
            ASSERT pg_temp.fixed_match_packing('nonlocal_singleton',q)=route.packed,q;
            ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE present)=1
                           AND bool_and(hit IS NOT DISTINCT FROM (present AND probe.match_present))
                    FROM gql.request(q) t(present boolean,hit boolean)),q;
        END LOOP;

        q := route.prefix || 'MATCH (a:Origin)-[r:Link {k:a.k}]->' ||
            '(:Target {k:r.k}) RETURN TRUE AS hit';
        ASSERT pg_temp.check_heading_flags(q, ARRAY[length(route.prefix)+1]),q;
        ASSERT pg_temp.check_heading_flags(q, ARRAY[length(route.prefix)+1],'nonlocal_singleton'),q;
        ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(q) t(hit boolean)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.request(replace(q,'{k:r.k}','{k:r.k+1}')) t(hit boolean)),q;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $nonlocal_singleton$;
ROLLBACK;

-- §4.12.6 P1. The selected member of an open conditional preserves
-- its base even when another base can represent the same number.
BEGIN;
DO $material_static_base$
DECLARE
    item record;
    expression text;
    q text;
    value_id gql.graphid;
    source_id gql.graphid;
    target_id gql.graphid;
    frame gql.property_scalar;
    numeric_value record;
BEGIN
    PERFORM gql.request('CREATE GRAPH base_carries ANY');
    PERFORM gql.request('SESSION SET GRAPH base_carries');
    FOR item IN SELECT * FROM (VALUES
        ('ExactValue',gql.pack_exact_scalar(9007199254740992.000)),
        ('ApproxValue',gql.pack_property_scalar(9007199254740992::float8)),
        ('TruthValue',gql.pack_property_scalar(true)),
        ('WordValue',gql.pack_property_scalar(decode('610062','hex')))
    ) AS input(label,property) LOOP
        INSERT INTO base_carries._ids(kind) VALUES ('n') RETURNING id INTO value_id;
        INSERT INTO base_carries.nodes(id,labels,properties)
        VALUES (value_id,ARRAY[item.label],gql.pack_property_map(ARRAY['p'],ARRAY[item.property]));

        FOREACH expression IN ARRAY ARRAY['n.p','CASE WHEN TRUE THEN n.p ELSE FALSE END',
            'CASE 1 WHEN 1 THEN n.p ELSE FALSE END','COALESCE(n.p,FALSE)','NULLIF(n.p,NULL)'] LOOP
            q := format('MATCH (n:%s) RETURN %s AS v',item.label,expression);
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
            ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'base_carries',
                CASE WHEN expression='n.p' THEN '[]'::jsonb
                     WHEN expression LIKE 'NULLIF%' THEN jsonb_build_array(jsonb_build_array('GV65',strpos(q,expression)))
                     ELSE jsonb_build_array(jsonb_build_array('GV65',strpos(q,expression)),
                                            jsonb_build_array('GV67',strpos(q,expression))) END),q;
            SELECT v INTO STRICT frame FROM gql.request(q) t(v gql.property_scalar);
            IF item.label IN ('ExactValue','ApproxValue') THEN
                SELECT * INTO STRICT numeric_value FROM gql.unpack_numeric_scalar(frame);
                IF item.label='ExactValue' THEN
                    ASSERT numeric_value.exact=9007199254740992 AND scale(numeric_value.exact)=3
                        AND numeric_value.approximate IS NULL,q;
                ELSE
                    ASSERT numeric_value.approximate=9007199254740992 AND numeric_value.exact IS NULL,q;
                END IF;
                q := format('MATCH (n:%s) RETURN (%s)+1 > 9007199254740992 AS v',item.label,expression);
                ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
                ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'base_carries',
                    CASE WHEN expression='n.p' THEN '[]'::jsonb
                         WHEN expression LIKE 'NULLIF%' THEN jsonb_build_array(jsonb_build_array('GV65',strpos(q,expression)))
                         ELSE jsonb_build_array(jsonb_build_array('GV65',strpos(q,expression)),
                                                jsonb_build_array('GV67',strpos(q,expression))) END),q;
                ASSERT (SELECT v=(item.label='ExactValue') FROM gql.request(q) t(v boolean)),q;
            ELSIF item.label='TruthValue' THEN
                ASSERT (gql.unpack_property_scalar(frame)).truth IS TRUE,q;
            ELSE
                ASSERT (gql.unpack_property_scalar(frame)).utf8=decode('610062','hex'),q;
            END IF;
        END LOOP;
    END LOOP;

    SELECT id INTO STRICT source_id FROM base_carries.nodes WHERE 'ExactValue'=ANY(labels);
    SELECT id INTO STRICT target_id FROM base_carries.nodes WHERE 'ApproxValue'=ANY(labels);
    INSERT INTO base_carries._ids(kind) VALUES ('e') RETURNING id INTO value_id;
    INSERT INTO base_carries.edges(id,source,target,label) VALUES (value_id,source_id,target_id,'Link');
    q := 'MATCH (n:ExactValue)-[e:Link]->() RETURN CASE WHEN TRUE THEN n END AS x,COALESCE(NULL,e) AS y';
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1]),q;
    ASSERT pg_temp.check_heading_flags(q, ARRAY[1],'base_carries'),q;
    ASSERT (SELECT gql._element_reference_kind(x)='n' AND gql._element_reference_kind(y)='e'
            FROM gql.request(q) t(x gql.node_reference,y gql.edge_reference)),q;
    PERFORM gql.request('SESSION RESET GRAPH');
END $material_static_base$;
ROLLBACK;

-- §19.4 GR 1 and ID003. Shortened EXISTS and the expanded child
-- complete the same PostgreSQL row qualifications.
BEGIN;
DO $exists_policy_setup$
BEGIN
    PERFORM gql.request('CREATE GRAPH exists_policy_completion ANY');
    PERFORM gql.request('USE exists_policy_completion INSERT (:Visible),(:Visible),(:Visible),(:Hidden)');
    PERFORM gql.request('USE exists_policy_completion INSERT (:Caller),(:Caller)');
    PERFORM gql.request('USE exists_policy_completion INSERT (:EdgeOrigin)-[:Visible]->(:EdgeEnd),
        (:EdgeOrigin)-[:Visible]->(:EdgeEnd),
        (:EdgeOrigin)-[:Visible]->(:EdgeEnd)');
END $exists_policy_setup$;
CREATE ROLE gql_exists_policy_reader;
GRANT USAGE ON SCHEMA exists_policy_completion,gql TO gql_exists_policy_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA exists_policy_completion TO gql_exists_policy_reader;
CREATE SEQUENCE exists_policy_completion.calls;
GRANT USAGE,SELECT ON SEQUENCE exists_policy_completion.calls TO gql_exists_policy_reader;
CREATE FUNCTION exists_policy_completion.visible(labels text[]) RETURNS boolean
LANGUAGE plpgsql VOLATILE STRICT AS $policy$
BEGIN
    IF 'Visible'=ANY(labels) THEN
        PERFORM nextval('exists_policy_completion.calls');
        RETURN TRUE;
    END IF;
    RETURN FALSE;
END $policy$;
ALTER TABLE exists_policy_completion.nodes ENABLE ROW LEVEL SECURITY;
CREATE POLICY fixture_visibility ON exists_policy_completion.nodes FOR SELECT TO gql_exists_policy_reader
    USING (exists_policy_completion.visible(labels));
SET SESSION AUTHORIZATION gql_exists_policy_reader;
DO $exists_policy_completion$
DECLARE
    sample record;
    q text;
    first_count bigint;
    prior_count bigint;
    qualified_count bigint;
    headings integer[];
BEGIN
    PERFORM gql.request('SESSION SET GRAPH exists_policy_completion');
    FOR sample IN SELECT * FROM (VALUES
        ('RETURN EXISTS { (:Visible) } AS v',
         'RETURN EXISTS { MATCH (:Visible) RETURN TRUE AS t } AS v',1,TRUE,3),
        ('RETURN EXISTS ((:Visible)) AS v',
         'RETURN EXISTS { MATCH (:Visible) RETURN ALL TRUE AS t } AS v',1,TRUE,3),
        ('RETURN EXISTS { (:Hidden) } AS v',
         'RETURN EXISTS { MATCH (:Hidden) RETURN TRUE AS t } AS v',1,FALSE,NULL),
        ('MATCH (n:Visible) RETURN EXISTS { (n:Visible) } AS v',
         'MATCH (n:Visible) RETURN EXISTS { MATCH (n:Visible) RETURN TRUE AS t } AS v',3,TRUE,NULL)
    ) AS cases(short,expanded,nrows,result,calls) LOOP
        first_count := NULL;
        headings := CASE WHEN starts_with(sample.short,'MATCH ') THEN ARRAY[1] ELSE ARRAY[]::integer[] END;
        FOREACH q IN ARRAY ARRAY[sample.expanded,sample.short] LOOP
            ASSERT pg_temp.check_heading_flags(q,headings) AND
                pg_temp.check_heading_flags(q,headings,'exists_policy_completion'),q;
            SELECT CASE WHEN is_called THEN last_value ELSE 0 END INTO STRICT prior_count
                FROM exists_policy_completion.calls;
            ASSERT (SELECT count(*)=sample.nrows AND bool_and(v IS NOT DISTINCT FROM sample.result)
                    FROM gql.request(q) t(v boolean)),q;
            SELECT CASE WHEN is_called THEN last_value ELSE 0 END - prior_count INTO STRICT qualified_count
                FROM exists_policy_completion.calls;
            ASSERT sample.calls IS NULL OR qualified_count=sample.calls,q;
            ASSERT first_count IS NULL OR qualified_count=first_count,q;
            first_count := qualified_count;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $exists_policy_completion$;
RESET SESSION AUTHORIZATION;

-- Applying row security to edges makes the count independent of the
-- outer node scans. Each reached child occurrence qualifies all edges.
ALTER TABLE exists_policy_completion.nodes DISABLE ROW LEVEL SECURITY;
ALTER TABLE exists_policy_completion.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY fixture_edge_visibility ON exists_policy_completion.edges FOR SELECT TO gql_exists_policy_reader
    USING (exists_policy_completion.visible(ARRAY[label]));
SET SESSION AUTHORIZATION gql_exists_policy_reader;
DO $exists_edge_policy_completion$
DECLARE
    sample record;
    prior_count bigint;
    qualified_count bigint;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH exists_policy_completion');
    FOR sample IN SELECT * FROM (VALUES
        ('MATCH (:Caller) RETURN EXISTS { ()-[:Visible]->() } AS v',6),
        ('MATCH (:Caller) RETURN EXISTS { MATCH ()-[:Visible]->() RETURN TRUE AS t } AS v',6),
        ('MATCH (:Caller) RETURN CASE WHEN TRUE THEN TRUE
            ELSE EXISTS { ()-[:Visible]->() } END AS v',0)
    ) AS cases(q,calls) LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(sample.q)) AND
            NOT EXISTS (SELECT FROM gql.flag(sample.q,'exists_policy_completion')),sample.q;
        SELECT last_value INTO STRICT prior_count FROM exists_policy_completion.calls;
        ASSERT (SELECT count(*)=2 AND bool_and(v IS TRUE) FROM gql.request(sample.q) t(v boolean)),sample.q;
        SELECT last_value - prior_count INTO STRICT qualified_count FROM exists_policy_completion.calls;
        ASSERT qualified_count=sample.calls,format('%s qualified %s rows',sample.q,qualified_count);
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $exists_edge_policy_completion$;
RESET SESSION AUTHORIZATION;

-- A policy for a different role does not affect this reader's witness.
CREATE ROLE gql_exists_policy_other;
ALTER TABLE exists_policy_completion.nodes ENABLE ROW LEVEL SECURITY;
ALTER POLICY fixture_visibility ON exists_policy_completion.nodes USING (true);
CREATE POLICY other_visibility ON exists_policy_completion.nodes FOR SELECT TO gql_exists_policy_other
    USING (exists_policy_completion.visible(labels));
SET SESSION AUTHORIZATION gql_exists_policy_reader;
DO $exists_total_policy$
DECLARE
    q constant text := 'RETURN EXISTS { '||repeat('(:Visible),',128)||'(:Visible) } AS v';
    prior_count bigint;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH exists_policy_completion');
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'exists_policy_completion')),q;
    SELECT last_value INTO STRICT prior_count FROM exists_policy_completion.calls;
    ASSERT (SELECT v IS TRUE FROM gql.request(q) t(v boolean)),q;
    ASSERT (SELECT last_value = prior_count FROM exists_policy_completion.calls),q;
    PERFORM gql.request('SESSION CLOSE');
END $exists_total_policy$;
RESET SESSION AUTHORIZATION;
ROLLBACK;

DROP EXTENSION pg_gql;
SELECT 'minimum profile checked';
