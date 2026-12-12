import PggqlFormal

open PggqlFormal

private def graph : Graph := {
  nodes := [⟨1, ["Start", "Core"]⟩, ⟨2, ["End", "Core"]⟩, ⟨3, ["Mid"]⟩, ⟨4, []⟩]
  edges := [⟨10, 1, 2, "L", true⟩, ⟨11, 1, 2, "L", true⟩, ⟨12, 2, 1, "Back", true⟩,
            ⟨13, 1, 1, "Loop", true⟩, ⟨14, 1, 3, "L", true⟩, ⟨15, 3, 2, "L", true⟩,
            ⟨16, 1, 99, "L", true⟩]
}

private def start : NodeAtom := { label := some "Start" }
private def finish : NodeAtom := { label := some "End" }
private def term (label : String) (dest : NodeAtom := {}) : Term :=
  { atom := { label := some label }, dest }
private def edgeIds (rows : List Match) : List (List Id) :=
  rows.map (fun m => m.path.edges)

-- Zero hops check both boundary atoms, ignore edge labels/direction, and bind an empty group.
private def zero (dest : NodeAtom) : Pattern := {
  start := { start with name := some "a" }
  terms := [⟨{ direction := .incoming, name := some "g", label := some "Missing" },
    .bounded 0 0, dest⟩]
}
example : (matchPattern graph (zero { start with name := some "b" })).map Match.binding =
    [[("a", .node 1), ("g", .edgeGroup []), ("b", .node 1)]] := by decide
example : matchPattern graph (zero finish) = [] := by decide
example : matchPattern graph { start, terms := [{ term "L" with quantifier := .bounded 2 1 }] } =
    [] := by decide
example : (matchPattern graph {}).length = 4 := by decide

-- Parallel edges survive, and a visible edge cannot reach a missing vertex.
example : edgeIds (matchPattern graph { start, terms := [term "L"] }) = [[10], [11], [14]] :=
  by decide
example : (matchPattern graph { start, terms := [term "L" finish] }).map (·.path.endpoints) =
    [(1, 2), (1, 2)] := by decide
example : edgeIds (matchPattern graph { start, terms := [⟨{direction := .incoming}, .single, finish⟩] }) =
    [[12]] := by decide
example : (matchPattern graph { start, terms := [⟨{direction := .anyDirection}, .single, start⟩] }).map
    (·.path.nodes) = [[1, 1]] := by decide

private def mixed : Graph := { graph with edges := graph.edges ++ [⟨17, 2, 1, "L", false⟩] }
private def across (direction : Direction) : List (List Id) :=
  edgeIds (matchPattern mixed { start, terms := [⟨{direction}, .single, finish⟩] })

example : across .anyDirected = [[10], [11], [12]] := by decide
example : across .anyDirection = [[10], [11], [12], [17]] := by decide
example : across .undirected = [[17]] := by decide
example : across .outgoingOrUndirected = [[10], [11], [17]] := by decide
example : across .incomingOrUndirected = [[12], [17]] := by decide

-- A repeated singleton name has to identify the same element, regardless of traversal direction.
private def turnBack : Pattern := {
  start := { start with name := some "a" }
  terms := [⟨{name := some "e", label := some "L"}, .single, finish⟩,
            ⟨{direction := .incoming, name := some "e"}, .single, {name := some "a"}⟩]
}
example : edgeIds (matchPattern graph turnBack) = [[10, 10], [11, 11]] := by decide
example : matchPattern graph { turnBack with mode := .trail } = [] := by decide
example : edgeIds (matchPattern graph { turnBack with mode := .simple }) = [[10, 10], [11, 11]] :=
  by decide
example : matchPattern graph { turnBack with mode := .acyclic } = [] := by decide
example : matchPattern graph { turnBack with mode := .simple, terms := turnBack.terms ++ [term "Loop"] }
    = [] := by decide
example : edgeIds (matchPattern graph { turnBack with
    mode := .simple
    terms := turnBack.terms ++ [{ term "Missing" with quantifier := .bounded 0 0 }] }) =
    [[10, 10], [11, 11]] := by decide
example : matchPattern graph { turnBack with selector := .anyShortest } true = [] := by decide
example : matchPattern graph { turnBack with terms :=
    [term "L" { finish with name := some "a" }] } = [] := by decide

-- A written quantifier binds an ordered edge group, not a singleton, even at length one.
private def grouped : Term := ⟨{name := some "g", label := some "L"}, .bounded 1 2, finish⟩
example : (matchPattern graph { start, terms := [grouped] }).map Match.binding =
    [[("g", .edgeGroup [10])], [("g", .edgeGroup [11])], [("g", .edgeGroup [14, 15])]] := by decide

-- Two anonymous split points may produce one path; a named split makes them distinct matches.
private def split (mid : NodeAtom) : Pattern := {
  start, terms := [{ term "L" mid with quantifier := .bounded 0 1 },
                   { term "L" finish with quantifier := .bounded 0 1 }]
}
example : (matchPattern graph (split {})).length = 3 := by decide
example : (matchPattern graph (split { name := some "mid" })).length = 5 := by decide

-- Minimum length is per ordered pair, over candidates already satisfying the bounds.
private def ranked : Pattern := { start, terms := [grouped], selector := .allShortest }
example : edgeIds (matchPattern graph ranked) = [[10], [11]] := by decide
example : (matchPattern graph { ranked with selector := .anyShortest }).length = 1 := by decide
example : edgeIds (matchPattern graph { ranked with
    terms := [{ grouped with quantifier := .bounded 2 2 }] }) = [[14, 15]] := by decide
example : edgeIds (matchPattern graph { ranked with terms := [{ grouped with dest := {} }] }) =
    [[10], [11], [14]] := by decide
example : edgeIds (matchPattern graph { start, selector := .allShortest, terms :=
    [{ term "Loop" start with quantifier := .bounded 0 2 }] }) = [[]] := by decide
example : (matchPattern graph ranked).filter (fun m => m.path.length == 2) = [] := by decide

-- Accepted clauses distinguish an empty join from a rejected clause.
private def left : Pattern := { start, terms := [term "L" { finish with name := some "b" }] }
private def right : Pattern := { start := { finish with name := some "b" }, terms := [term "Back" start] }
private def noParallel : Graph := { graph with edges := graph.edges.filter (·.id != 11) }

example : (matchClause graph [left, right]).map List.length = some 2 := by decide
example : matchClause graph [left, { start := { start with name := some "b" } }] = some [] :=
  by decide
example : (matchClause noParallel [left, ranked]).map List.length = some 1 := by decide
example : (matchClause graph [ranked] true).map List.length = some 2 := by decide
example : matchClause graph [{ turnBack with selector := .anyShortest }] true = some [] := by decide
example : (matchClause noParallel [left, { ranked with selector := .all }] true).map List.length =
    some 1 := by decide
example : matchClause noParallel [left, left] true = some [] := by decide

-- Either selective selector makes a multi-path DIFFERENT EDGES clause invalid,
-- even when independent path matching or a join would produce no rows.
example : matchClause noParallel [left, ranked] true = none := by decide
example : matchClause graph [{ turnBack with selector := .anyShortest }, left] true = none := by decide
example : matchClause graph [left, right, ranked] true = none := by decide

example : (optionalMatchClause graph [left]).map (List.map Option.isSome) =
    some [true, true] := by decide
example : optionalMatchClause { nodes := [], edges := [] } [{}] =
    some [none] := by decide
example : optionalMatchClause graph [ranked]
    (whereClause := fun m => some (m.paths.any (·.length == 2))) = some [none] := by decide
example : optionalMatchClause graph [left, ranked] true = none := by decide

example : matchChain graph [] = some [⟨[], []⟩] := by decide
-- The back edge occurs twice in the working table, once for each incoming row.
example : (matchChain graph [{patterns := [left]}, {patterns := [right]}]).map
    (List.map fun row => row.paths.map (Option.map Path.edges)) =
    some [[some [10], some [12]], [some [11], some [12]]] := by decide
example : matchChain graph [
  {patterns := [left], whereClause := fun _ _ => some false}, {patterns := [right]}] = some [] := by decide
example : matchChain graph [
  {patterns := [left]}, {patterns := [{start := { start with name := some "b" }}]}] =
    some [] := by decide
private def maybeBack : List MatchStep := [
  {patterns := [{ start := {name := some "b"} }]},
  {optional := true, patterns := [{right with terms := [term "Back" {start with name := some "c"}]}]}]

example : (matchChain graph maybeBack).map
    (List.map fun row => (row.binding.lookup "b", row.binding.lookup "c")) =
    some [(some (.node 1), some .null), (some (.node 2), some (.node 1)),
      (some (.node 3), some .null), (some (.node 4), some .null)] := by decide
example : matchChain graph [
  {patterns := [left], whereClause := fun _ _ => some false}, {patterns := [right], optional := true}] =
    some [] := by decide
example : (matchChain graph (maybeBack ++ [{patterns := [{start := {name := some "c"}}]}])).map
    (List.map fun row => row.binding.lookup "b") = some [some (.node 2)] := by decide
example : (matchChain graph (maybeBack ++ [{optional := true, patterns := [
    {start := {name := some "c"}}]}])).map (List.map fun row => row.binding.lookup "c") =
    some [some .null, some (.node 1), some .null, some .null] := by decide

example : returnStar [] unitWorkingTable = none := by simp [returnStar, returnStarNames]
example : returnStar ["n"] unitWorkingTable = none := by decide +kernel
example : (matchChain graph maybeBack).bind (returnStar ["c", "b", "b"] ·) =
    some (["b", "c"], [[.node 1, .null], [.node 2, .node 1], [.node 3, .null], [.node 4, .null]]) := by
  have dedup : ["c", "b", "b"].eraseDups = ["c", "b"] := by decide
  have names : returnStarNames ["c", "b", "b"] = ["b", "c"] := by
    simp [returnStarNames, dedup, List.mergeSort, show ¬ "c" ≤ "b" from by decide]
  simp only [returnStar, names]
  decide

-- Mapping one group preserves member positions and multiplicity, including an empty group.
example : mapGroup 3 (fun bonus (amount : Nat) => amount + bonus) [9, 4, 9] = [12, 7, 12] :=
  by decide
example : mapGroup 3 (fun bonus (amount : Nat) => amount + bonus) [] = [] := by decide

-- Label expression algebra, scalar type lattice (IW019/IW021), and star-count factorization.
example :
    let lbls := ["Start", "Core"]
    let expr := LabelExpr.conj (.label "Start") (.neg (.label "Missing"))
    expr.matches lbls = true ∧
    (LabelExpr.neg expr).matches lbls = false ∧
    LabelExpr.wildcard.matches lbls = true ∧
    LabelExpr.wildcard.matches [] = false := by decide

example :
    ScalarType.commonType .int32Type .decimalType = .decimalType ∧
    ScalarType.commonType .int64Type .float64Type = .float64Type ∧
    ScalarType.commonType .nullType .dateType = .dateType ∧
    ScalarType.commonType .stringType .int64Type = .dynamicAnyType ∧
    resolveCandidateType [.nullType, .nullType, .int64Type, .float64Type] = .int64Type := by
  decide

example :
    let branches := [[10, 11, 14], [12, 13], [15, 16]]
    factorizedStarCount branches = 12 ∧
    starMatchCount branches = 12 := by decide

private def engineGraph : Graph := {
  nodes := [⟨1, []⟩, ⟨2, []⟩, ⟨3, []⟩]
  edges := [⟨4, 1, 2, "L", true⟩, ⟨5, 1, 2, "L", true⟩, ⟨6, 3, 2, "L", true⟩,
            ⟨7, 2, 2, "Loop", true⟩, ⟨8, 2, 3, "Back", true⟩]
}

private def sqlText (s : String) : String := "'" ++ s.replace "'" "''" ++ "'"

private def arrayText (ids : List Id) : String :=
  "{" ++ String.intercalate "," (ids.map toString) ++ "}"

private def pathText (p : Path) : String := arrayText p.nodes ++ ":" ++ arrayText p.edges

private def emitBagComparison (query columns witness : String) (witnesses : List String)
    (graphName : String := "lean_direction") : IO Unit := do
  let expected := String.intercalate ";" (witnesses.mergeSort fun a b => decide (a ≤ b))
  let query := sqlText query
  IO.println s!"DO $check$
DECLARE actual text;
BEGIN
  SELECT coalesce(string_agg(witness, ';' ORDER BY witness COLLATE \"C\"), '') INTO actual
  FROM (SELECT {witness} AS witness
        FROM gql.query({sqlText graphName}, {query}) AS q({columns})) AS paths;
  IF actual IS DISTINCT FROM {sqlText expected} THEN
    RAISE EXCEPTION 'Lean/SQL mismatch for %: got %, expected %', {query}, actual, {sqlText expected};
  END IF;
END
$check$;"

private def emitWitnesses (clause : String) (paths : List (Option Path))
    (graphName : String := "lean_direction") : IO Unit :=
  emitBagComparison (clause ++ " RETURN NODE_IDS(p), EDGE_IDS(p)")
    "nodes gql.graphid[], edges gql.graphid[]"
    "coalesce(nodes::text, 'NULL') || ':' || coalesce(edges::text, 'NULL')"
    (paths.map fun p => (p.map pathText).getD "NULL:NULL") graphName

private def emitComparison (clause : String) (pattern : Pattern) : IO Unit :=
  emitWitnesses clause ((matchPattern engineGraph pattern).map fun m => some m.path)

private def emitClauseComparison (clause : String) (patterns : List Pattern)
    (differentEdges : Bool := false) : IO Unit := do
  let some rows := matchClause engineGraph patterns differentEdges
    | throw (IO.userError s!"invalid match fixture: {clause}")
  let paths ← rows.mapM fun row => do
    let some path := row.paths.head? | throw (IO.userError s!"missing witness: {clause}")
    pure (some path)
  emitWitnesses clause paths

private def emitOptionalComparison (clause : String) (pattern : Pattern)
    (whereClause : ClauseMatch → Option Bool := fun _ => some true) : IO Unit := do
  match optionalMatchClause engineGraph [pattern] (whereClause := whereClause) with
  | none => throw (IO.userError s!"invalid optional fixture: {clause}")
  | some rows => emitWitnesses clause (rows.map fun row => row.bind fun m => m.paths.head?)

private def emitChainComparison (clause : String) (steps : List MatchStep) : IO Unit := do
  let some rows := matchChain engineGraph steps
    | throw (IO.userError s!"invalid match chain fixture: {clause}")
  let witnesses ← rows.mapM fun row => do
    let [some p, some q] := row.paths | throw (IO.userError s!"expected two paths: {clause}")
    pure (pathText p ++ "/" ++ pathText q)
  emitBagComparison (clause ++ " RETURN NODE_IDS(p), EDGE_IDS(p), NODE_IDS(q), EDGE_IDS(q)")
    "pn gql.graphid[], pe gql.graphid[], qn gql.graphid[], qe gql.graphid[]"
    "pn::text || ':' || pe::text || '/' || qn::text || ':' || qe::text" witnesses

private def emitNodeStar (clause : String) (rows : Option (List WorkingMatch)) (declared : List String)
    (distinct : Bool := false) : IO Unit := do
  let some (names, projected) := rows.bind (returnStar declared · distinct)
    | throw (IO.userError s!"invalid RETURN star fixture: {clause}")
  let witnesses ← projected.mapM fun row => do
    let fields ← row.mapM fun
      | .node id => pure (toString id)
      | .null => pure "NULL"
      | _ => throw (IO.userError s!"unexpected non-node binding: {clause}")
    pure (String.intercalate ":" fields)
  let columns := String.intercalate ", " (names.map (· ++ " gql.node_value"))
  let witness := String.intercalate " || ':' || " (names.map fun n => s!"coalesce(({n}).id::text, 'NULL')")
  emitBagComparison (clause ++ (if distinct then " RETURN DISTINCT *" else " RETURN *"))
    columns witness witnesses

def main : IO Unit := do
  IO.println "CREATE EXTENSION pg_gql;\nSELECT gql.create_graph('lean_direction');"
  let project : WorkingMatch → String := fun _ => "unit row"
  emitBagComparison "RETURN ALL 'unit' || ' row' AS marker"
    "marker text" "marker" (returnAll unitWorkingTable project)
  let multibyte := String.ofList [Char.ofNat 0x00E9, Char.ofNat 0x1F642, Char.ofNat 0x0301]
  let nonspace := String.ofList [Char.ofNat 0x00A0, 'a', '\t']
  for s in ["", "  ", " " ++ multibyte ++ "  ", " " ++ nonspace ++ " "] do
    let trimmed := trimSpaces s.toList
    emitBagComparison s!"RETURN TRIM({sqlText s}), CHARACTER_LENGTH({sqlText s}), CHAR_LENGTH(TRIM({sqlText s}))"
      "s text, n int, trimmed_n int" "s || ':' || n::text || ':' || trimmed_n::text"
      [s!"{String.ofList trimmed}:{s.toList.length}:{trimmed.length}"]
  for s in ["", multibyte, "a" ++ multibyte ++ "b"] do
    for n in [0, 1, 2, s.toList.length, 18446744073709551616] do
      let left := String.ofList (leftCharacters s.toList n)
      let right := String.ofList (rightCharacters s.toList n)
      emitBagComparison s!"RETURN LEFT({sqlText s}, {n}), RIGHT({sqlText s}, {n})"
        "lhs text, rhs text" "lhs || ':' || rhs" [s!"{left}:{right}"]
  let supplementary := String.singleton (Char.ofNat 0x10000)
  let privateUse := String.singleton (Char.ofNat 0xE000)
  for (a, b) in [("", ""), ("", "b"), ("z", "aa"), ("a", "a "), (multibyte, multibyte),
      (privateUse, supplementary), (supplementary, privateUse)] do
    let order := compareCharacters a.toList b.toList
    emitBagComparison s!"RETURN {sqlText a} < {sqlText b}, {sqlText a} <= {sqlText b}, \
      {sqlText a} > {sqlText b}, {sqlText a} >= {sqlText b}"
      "lt bool, le bool, gt bool, ge bool" "lt::text || ':' || le::text || ':' || gt::text || ':' || ge::text"
      [s!"{order == .lt}:{order != .gt}:{order == .gt}:{order != .lt}"]
  let boolLiteral := fun (x : Option Bool) => x.map toString |>.getD "NULL"
  for a in [none, some false, some true] do
    for b in [none, some false, some true] do
      let aSql := boolLiteral a
      let bSql := boolLiteral b
      let expected := match compareBooleans a b with
        | some order => s!"{order == .lt}:{order != .gt}:{order == .gt}:{order != .lt}"
        | none => "unknown:unknown:unknown:unknown"
      emitBagComparison s!"RETURN {aSql} < {bSql}, {aSql} <= {bSql}, {aSql} > {bSql}, {aSql} >= {bSql}"
        "lt bool, le bool, gt bool, ge bool"
        "coalesce(lt::text,'unknown') || ':' || coalesce(le::text,'unknown') || ':' || \
         coalesce(gt::text,'unknown') || ':' || coalesce(ge::text,'unknown')" [expected]
  let emptyGraph : Graph := {nodes := [], edges := []}
  let optionalNode : MatchStep := {patterns := [{start := {name := some "n"}}], optional := true}
  for (offset, limit) in [(0, 1), (0, 0), (1, 1)] do
    let rows := pageRows unitWorkingTable (some fun _ _ => true) offset (some limit)
    let before := s!"ORDER BY 7 OFFSET {offset} LIMIT {limit}"
    emitBagComparison (before ++ " RETURN 'unit' || ' row' AS marker")
      "marker text" "marker" (returnAll rows project)
    emitBagComparison (before ++ " RETURN COUNT(*) AS n")
      "n bigint" "n::text" (rows.map fun _ => "1")
    emitBagComparison (before ++ " RETURN COUNT(*) AS n GROUP BY ()")
      "n bigint" "n::text" [toString rows.length]
    emitNodeStar (before ++ " OPTIONAL MATCH (n)") (matchChainFrom emptyGraph rows [optionalNode]) ["n"]
  let some noMatches := matchChain emptyGraph [{patterns := [{}]}]
    | throw (IO.userError "invalid empty graph fixture")
  emitBagComparison "MATCH (n) RETURN GRAPH_ID(n) AS id"
    "id gql.graphid" "id::text" (returnAll noMatches project)
  for n in [9007199254740991, 9007199254740993, 9007199254740995, 18014398509481987] do
    emitBagComparison s!"RETURN CAST({n} AS FLOAT) AS x"
      "x double precision" "x::bigint::text" [toString (roundFloatNat n)]
  IO.println s!"SELECT gql.create_node('lean_direction') FROM generate_series(1, {engineGraph.nodes.length});"
  for edge in engineGraph.edges do
    IO.println s!"SELECT gql.create_edge('lean_direction', '{edge.src}', '{edge.dst}', {sqlText edge.label});"
  IO.println "SELECT gql.set_properties('lean_direction', '1', '{\"age\":10,\"active\":true}');"
  IO.println "SELECT gql.set_properties('lean_direction', '2', '{\"age\":20}');"
  IO.println "SELECT gql.set_properties('lean_direction', '3', '{\"active\":false}');"
  let nodeId (binding : Binding) (name : String) : Option Id := do
    let .node id ← binding.lookup name | none
    pure id
  let age (binding : Binding) (name : String) : Option Int :=
    (nodeId binding name).bind fun id => [(1, 10), (2, 20)].lookup id
  let active (binding : Binding) (name : String) : Option Bool :=
    (nodeId binding name).bind fun id => [(1, true), (3, false)].lookup id
  let nullPath : Pattern := {
    start := {name := some "a"}
    terms := [⟨{label := some "L", name := some "e"}, .single, {name := some "b"}⟩]
  }
  let some optionalRows := matchChain engineGraph [
    {patterns := [{start := {name := some "a"}}]}, {optional := true, patterns := [nullPath]}]
    | throw (IO.userError "invalid binding NULL fixture")
  let expectedNulls := optionalRows.map fun row =>
    let nodeNull := decide (row.binding.lookup "b" = some .null)
    let edgeNull := decide (row.binding.lookup "e" = some .null)
    let pathNull := (row.paths[1]?.join).isNone
    s!"{nodeNull}:{edgeNull}:{pathNull}"
  emitBagComparison
    "MATCH (a) OPTIONAL MATCH p = (a)-[e:L]->(b) RETURN b IS NULL, e IS NULL, p IS NULL"
    "n bool, e bool, p bool" "n::text || ':' || e::text || ':' || p::text" expectedNulls
  let edgeWitness : MatchStep := {
    patterns := [{terms := [⟨{name := some "e"}, .single, {}⟩]}]
    whereClause := fun _ row => some (row.binding.lookup "e" != some (.edge 5))
  }
  let some filteredRows := matchChain engineGraph [
    {patterns := [{start := {name := some "a"}}]},
    {patterns := [nullPath], optional := true,
     whereClause := fun _ row => existsFixedMatch engineGraph row.binding edgeWitness}]
    | throw (IO.userError "invalid inline EXISTS fixture")
  let expectedEdges := filteredRows.map fun row =>
    let edge := match row.binding.lookup "e" with
      | some (.edge id) => toString id
      | _ => "NULL"
    s!"{(nodeId row.binding "a").getD 0}:{edge}"
  emitBagComparison
    ("MATCH (a) OPTIONAL MATCH (a)-[e:L WHERE EXISTS { ()-[e]->() WHERE GRAPH_ID(e) <> 5 }]->(b) "
      ++ "RETURN GRAPH_ID(a), GRAPH_ID(e)")
    "a gql.graphid, e gql.graphid" "a::text || ':' || coalesce(e::text, 'NULL')" expectedEdges
  for (spelling, expected) in [("TRUE", some true), ("FALSE", some false), ("UNKNOWN", none)] do
    for (modifier, negated) in [("", false), ("NOT ", true)] do
      let step : MatchStep := {
        patterns := [{start := {name := some "n"}}]
        whereClause := fun _ row => some (truthTest (active row.binding "n") expected negated)
      }
      emitNodeStar s!"MATCH (n) WHERE n.active IS {modifier}{spelling}"
        (matchChain engineGraph [step]) ["n"]
      let projected := engineGraph.nodes.map fun n =>
        s!"{n.id}:{truthTest ([(1, true), (3, false)].lookup n.id) expected negated}"
      emitBagComparison s!"MATCH (n) RETURN GRAPH_ID(n), n.active IS {modifier}{spelling}"
        "id gql.graphid, flag bool" "id::text || ':' || flag::text" projected
  let outerExists : MatchStep := {patterns := [
    {start := {name := some "a"}}, {start := {name := some "b"}}]}
  for (label, negated) in [("L", false), ("Back", true), ("Missing", false)] do
    let innerExists : MatchStep := {
      patterns := [{start := {name := some "b"}, terms := [term label {name := some "a"}]}]
    }
    let step := {outerExists with
      whereClause := fun _ row =>
        (existsFixedMatch engineGraph row.binding innerExists).map (fun found => found != negated)}
    let modifier := if negated then "NOT " else ""
    emitNodeStar s!"MATCH (a), (b) WHERE {modifier}EXISTS ((b)-[:{label}]->(a))"
      (matchChain engineGraph [step]) ["a", "b"]
  let innerWithAmbient : MatchStep := {
    patterns := [{start := {name := some "a"}, terms := [term "L" {name := some "peer"}]}]
    whereClause := fun ambient current => do
      let floor ← age ambient "b"
      let peerAge ← age current.binding "peer"
      pure (decide (peerAge > floor))
  }
  let correlatedStep := {outerExists with
    whereClause := fun _ row => existsFixedMatch engineGraph row.binding innerWithAmbient}
  emitNodeStar "MATCH (a), (b) WHERE EXISTS ((a)-[:L]->(peer) WHERE peer.age > b.age)"
    (matchChain engineGraph [correlatedStep]) ["a", "b"]
  let projectExists (row : WorkingMatch) : Option String := do
    let a ← nodeId row.binding "a"
    let b ← nodeId row.binding "b"
    let found ← existsFixedMatch engineGraph row.binding innerWithAmbient
    pure s!"{a}:{b}:{found}"
  let some projected := (matchChain engineGraph [outerExists]).bind (·.mapM projectExists)
    | throw (IO.userError "invalid EXISTS projection fixture")
  emitBagComparison
    "MATCH (a), (b) RETURN GRAPH_ID(a), GRAPH_ID(b), EXISTS ((a)-[:L]->(peer) WHERE peer.age > b.age)"
    "a gql.graphid, b gql.graphid, flag bool" "a::text || ':' || b::text || ':' || flag::text" projected
  for (optional, offset, limit) in
      [(false, 0, 0), (false, 0, 1), (false, 1, 1), (false, 2, 1), (true, 0, 1), (true, 1, 1)] do
    let innerStep := {innerWithAmbient with optional := optional}
    let qualifyAndPage (row : WorkingMatch) : Option String := do
      let a ← nodeId row.binding "a"
      let b ← nodeId row.binding "b"
      let matchedRows ← matchChainFrom engineGraph [row] [innerStep]
      let results := pageRows (matchedRows.map fun _ => true) none offset (some limit)
      pure s!"{a}:{b}:{!results.isEmpty}"
    let some expected := (matchChain engineGraph [outerExists]).bind (·.mapM qualifyAndPage)
      | throw (IO.userError "invalid nested RETURN fixture")
    let modifier := if optional then "OPTIONAL " else ""
    emitBagComparison
      ("MATCH (a), (b) RETURN GRAPH_ID(a), GRAPH_ID(b), EXISTS { " ++ modifier ++
        s!"MATCH (a)-[:L]->(peer) WHERE peer.age > b.age RETURN TRUE OFFSET {offset} LIMIT {limit}" ++ " }")
      "a gql.graphid, b gql.graphid, flag bool" "a::text || ':' || b::text || ':' || flag::text" expected
  for (optional, offset) in [(false, 0), (true, 0), (true, 1)] do
    let first := {innerWithAmbient with optional := optional}
    let second : MatchStep := {patterns := [
      {start := {name := some "b"}, terms := [term "Back" {name := some "a"}]}]}
    let chainExists (row : WorkingMatch) : Option String := do
      let a ← nodeId row.binding "a"
      let b ← nodeId row.binding "b"
      let rows ← matchChainFrom engineGraph [row] [first, second]
      pure s!"{a}:{b}:{!((rows.drop offset).isEmpty)}"
    let some expected := (matchChain engineGraph [outerExists]).bind (·.mapM chainExists)
      | throw (IO.userError "invalid nested MATCH chain fixture")
    let modifier := if optional then "OPTIONAL " else ""
    emitBagComparison
      ("MATCH (a), (b) RETURN GRAPH_ID(a), GRAPH_ID(b), EXISTS { " ++ modifier ++
        s!"MATCH (a)-[:L]->(peer) WHERE peer.age > b.age MATCH (b)-[:Back]->(a) RETURN peer OFFSET {offset}" ++ " }")
      "a gql.graphid, b gql.graphid, flag bool" "a::text || ':' || b::text || ':' || flag::text" expected
  for (offset, limit) in [(0, 0), (0, 1), (1, 1)] do
    let first := {innerWithAmbient with optional := true}
    let pageThenMatch (row : WorkingMatch) : Option String := do
      let a ← nodeId row.binding "a"
      let b ← nodeId row.binding "b"
      let rows ← matchChainFrom engineGraph (pageRows [row] none offset (some limit)) [first]
      pure s!"{a}:{b}:{!rows.isEmpty}"
    let some expected := (matchChain engineGraph [outerExists]).bind (·.mapM pageThenMatch)
      | throw (IO.userError "invalid nested initial page fixture")
    emitBagComparison
      ("MATCH (a), (b) RETURN GRAPH_ID(a), GRAPH_ID(b), EXISTS { " ++ s!"OFFSET {offset} LIMIT {limit}" ++
        " OPTIONAL MATCH (a)-[:L]->(peer) WHERE peer.age > b.age RETURN peer }")
      "a gql.graphid, b gql.graphid, flag bool" "a::text || ':' || b::text || ':' || flag::text" expected
  let deeper : MatchStep := {
    patterns := [{start := {name := some "b"}}]
    whereClause := fun ambient current => do
      let joined ← ambient.merge current.binding
      existsFixedMatch engineGraph joined {
        patterns := [{start := {name := some "a"}, terms := [term "L" {name := some "b"}]}]}}
  let filtered : MatchStep := {
    patterns := [{start := {name := some "a"}}]
    whereClause := fun _ row => existsFixedMatch engineGraph row.binding deeper}
  emitNodeStar
    "MATCH (a) WHERE EXISTS { MATCH (b) WHERE EXISTS { (a)-[:L]->(b) } RETURN b }"
    (matchChain engineGraph [filtered]) ["a"]
  let withCase := {outerExists with
    whereClause := fun _ row =>
      let label := if active row.binding "a" = some true then "L" else "Back"
      existsFixedMatch engineGraph row.binding {
        patterns := [{start := {name := some "a"}, terms := [term label {name := some "b"}]}]}}
  emitNodeStar
    "MATCH (a), (b) WHERE CASE WHEN a.active IS TRUE
        THEN EXISTS ((a)-[:L]->(b)) ELSE EXISTS ((a)-[:Back]->(b)) END"
    (matchChain engineGraph [withCase]) ["a", "b"]
  let lPaths : MatchStep := {patterns := [{terms := [term "L"]}]}
  let withPathExists := {lPaths with
    whereClause := fun _ row =>
      let outerPath := row.paths.head?.join
      existsFixedMatch engineGraph row.binding {lPaths with
        whereClause := fun _ current =>
          some (current.paths.any (fun p => decide (outerPath = some p) && p.edges == [5]))}}
  let some rows := matchChain engineGraph [withPathExists]
    | throw (IO.userError "invalid shared path EXISTS fixture")
  emitWitnesses
    "MATCH p = ()-[:L]->() WHERE EXISTS (p = ()-[e:L]->() WHERE GRAPH_ID(e) = 5)"
    (rows.map fun row => row.paths.head?.join)
  let ageTotal (binding : Binding) : Option Int := addNullable (age binding "a") (age binding "b")
  let agePattern : Pattern := {start := {name := some "a"}, terms := [term "L" {name := some "b"}]}
  for floor in [20, 30] do
    emitOptionalComparison
      s!"OPTIONAL MATCH p = (a)-[:L]->(b) WHERE a.age + b.age > {floor}" agePattern
      (whereClause := fun row => (ageTotal row.binding).map (fun n => decide (n > floor)))
  let some nodeRows := matchChain engineGraph [{patterns := [{start := {name := some "a"}}]}]
    | throw (IO.userError "invalid SELECT source fixture")
  let sourceId (row : WorkingMatch) := (nodeId row.binding "a").getD 0
  let idLe (a b : WorkingMatch) := decide (sourceId a ≤ sourceId b)
  for (offset, limit) in [(0, 1), (0, 3), (1, 3)] do
    let source := pageRows nodeRows (some idLe) offset (some limit)
    let qualified := selectWhere source fun row => (age row.binding "a").map (fun n => decide (n > 10))
    emitBagComparison
      ("SELECT GRAPH_ID(hit) AS id FROM CURRENT_GRAPH { MATCH (a) RETURN a AS hit " ++
        s!"ORDER BY GRAPH_ID(a) OFFSET {offset} LIMIT {limit}" ++ " } WHERE hit.age > 10")
      "id gql.graphid" "id::text" (returnAll qualified (toString ∘ sourceId))
  let some scalarRows := matchChain engineGraph
    [{patterns := [{start := {name := some "a"}}]},
     {patterns := [agePattern], optional := true}]
    | throw (IO.userError "invalid scalar fixture")
  let scalarWitness (row : WorkingMatch) : String :=
    let n := addNullable (ageTotal row.binding) (some 1)
    let flag := andNullable (active row.binding "a") (active row.binding "b")
    (n.map toString).getD "NULL" ++ ":" ++ (flag.map toString).getD "NULL"
  emitBagComparison
    "MATCH (a) OPTIONAL MATCH (a)-[:L]->(b)
     RETURN a.age + b.age + 1 AS n, a.active AND b.active AS flag"
    "n numeric, flag boolean" "coalesce(n::text, 'NULL') || ':' || coalesce(flag::text, 'NULL')"
    (returnAll scalarRows scalarWitness)
  let ageLe (a b : WorkingMatch) : Bool :=
    match ageTotal a.binding, ageTotal b.binding with
    | some x, some y => decide (x ≤ y)
    | none, some _ => false
    | _, none => true
  let ageNext : MatchStep := {
    patterns := [{start := {name := some "b"}, terms := [term "Back" {name := some "c"}]}]
    optional := true
  }
  for (offset, limit) in [(0, 2), (2, 2)] do
    let rows := pageRows scalarRows (some ageLe) offset (some limit)
    emitNodeStar
      s!"MATCH (a) OPTIONAL MATCH (a)-[:L]->(b)
        ORDER BY a.age + b.age ASC NULLS LAST OFFSET {offset} LIMIT {limit}
        OPTIONAL MATCH (b)-[:Back]->(c)"
      (matchChainFrom engineGraph rows [ageNext]) ["a", "b", "c"]
  let forms : List (String × Direction) := [
    ("-[]->", .outgoing), ("<-[]-", .incoming), ("-[]-", .anyDirection), ("<-[e]->", .anyDirected),
    ("->", .outgoing), ("<-", .incoming), ("-", .anyDirection), ("<->", .anyDirected)]
  for (spelling, direction) in forms do
    emitComparison s!"MATCH p = (){spelling}()" { terms := [{ atom := {direction} }] }
  let typed : Graph := { engineGraph with edges :=
    engineGraph.edges ++ [⟨9, 2, 1, "L", false⟩, ⟨10, 2, 2, "Loop", false⟩] }
  IO.println "BEGIN;
SET LOCAL pg_gql.typed_open_graphs = on;
SELECT gql.execute_ddl('CREATE GRAPH lean_mixed ANY');"
  for node in typed.nodes do
    IO.println s!"INSERT INTO lean_mixed._ids (kind) VALUES ('n');
INSERT INTO lean_mixed.nodes (id) VALUES ('{node.id}');"
  for edge in typed.edges do
    IO.println s!"INSERT INTO lean_mixed._ids (kind) VALUES ('e');
INSERT INTO lean_mixed.edges (id,source,target,label,directed)
VALUES ('{edge.id}','{edge.src}','{edge.dst}',{sqlText edge.label},{edge.directed});"
  IO.println "COMMIT;"
  for (spelling, direction) in forms do
    let rows := matchPattern typed { terms := [{ atom := {direction} }] }
    emitWitnesses s!"MATCH p = (){spelling}()" (rows.map fun m => some m.path) "lean_mixed"
  emitComparison "MATCH p = (()<->())" { terms := [{ atom := { direction := .anyDirected } }] }
  emitComparison "MATCH p = ALL SHORTEST ()<-[:L]->{1,2}()" {
    terms := [{ atom := { direction := .anyDirected, label := some "L" }, quantifier := .bounded 1 2 }]
    selector := .allShortest
  }
  let shared : Pattern := { start := { name := some "a" }, terms := [term "L" { name := some "b" }] }
  let startStar : MatchStep :=
    { patterns := [{start := {name := some "z"}, terms := [term "L" {name := some "a"}]}] }
  let extendStar : MatchStep :=
    { patterns := [{start := {name := some "a"}, terms := [term "Back" {name := some "m"}]}],
      optional := true, whereClause := fun prior row => some (prior.lookup "z" != row.binding.lookup "m") }
  let before := "MATCH (z)-[:L]->(a)"
  let after := " OPTIONAL MATCH (a)-[:Back]->(m) WHERE GRAPH_ID(z) <> GRAPH_ID(m)"
  let names := ["z", "a", "a", "m"]
  let starRows := matchChain engineGraph [startStar, extendStar]
  emitNodeStar (before ++ after) starRows names
  emitNodeStar (before ++ after) starRows names true
  let some incoming := matchChain engineGraph [startStar]
    | throw (IO.userError "invalid paging fixture")
  let startId (row : WorkingMatch) : Id := match row.binding.lookup "z" with
    | some (.node id) => id
    | _ => 0
  for (offset, limit) in [(0, 1), (1, 2)] do
    let rows := pageRows incoming (some fun a b => decide (startId b ≤ startId a)) offset (some limit)
    emitNodeStar (before ++ s!" ORDER BY GRAPH_ID(z) DESC OFFSET {offset} LIMIT {limit}" ++ after)
      (matchChainFrom engineGraph rows [extendStar]) names
  let patternList := "p = (a)-[:L]->(b), (a)-[:L]->(b)"
  emitClauseComparison ("MATCH " ++ patternList) [shared, shared]
  emitClauseComparison ("MATCH DIFFERENT EDGES " ++ patternList) [shared, shared] true
  emitOptionalComparison "OPTIONAL MATCH p = ()-[:L]->()" { terms := [term "L"] }
  emitOptionalComparison "OPTIONAL MATCH p = ()-[:Missing]->()" { terms := [term "Missing"] }
  emitOptionalComparison
    "OPTIONAL MATCH p = ALL SHORTEST (a)-[]->{1,2}(b)
     WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND PATH_LENGTH(p) = 2"
    { terms := [{ atom := {}, quantifier := .bounded 1 2 }], selector := .allShortest }
    (whereClause := fun m => some (m.paths.any (fun p => p.endpoints == (1, 2) && p.length == 2)))
  let first : Pattern := {
    start := {name := some "a"}, terms := [{atom := {}, dest := {name := some "b"}}]}
  let back : Pattern := {start := {name := some "b"}, terms := [term "Back" {name := some "c"}]}
  for floor in [20, 30] do
    let qualify : MatchStep := {patterns := [back], optional := true, whereClause := fun ambient row =>
      (addNullable (age ambient "a") (age row.binding "b")).map (fun n => decide (n > floor))}
    emitNodeStar
      s!"MATCH (a)-[:L]->(b) OPTIONAL MATCH (b)-[:Back]->(c) WHERE a.age + b.age > {floor}"
      (matchChain engineGraph [{patterns := [agePattern]}, qualify]) ["a", "b", "c"]
  let qualify : MatchStep := {
    patterns := [back]
    optional := true
    whereClause := fun ambient row =>
      orNullable (andNullable (active ambient "a") (notNullable (active row.binding "c")))
        (active row.binding "b")
  }
  emitNodeStar
    "MATCH (a)-[:L]->(b) OPTIONAL MATCH (b)-[:Back]->(c)
     WHERE a.active AND NOT c.active OR b.active"
    (matchChain engineGraph [{patterns := [agePattern]}, qualify]) ["a", "b", "c"]
  let admitUnknown := {qualify with
    whereClause := fun ambient row => some (truthTest (qualify.whereClause ambient row) (some false) true)
  }
  emitNodeStar
    "MATCH (a)-[:L]->(b) OPTIONAL MATCH (b)-[:Back]->(c)
     WHERE (a.active AND NOT c.active OR b.active) IS NOT FALSE"
    (matchChain engineGraph [{patterns := [agePattern]}, admitUnknown]) ["a", "b", "c"]
  emitChainComparison
    "MATCH p = (a)-[]->(b) WHERE GRAPH_ID(a) <> 2
     MATCH q = (b)-[:Back]->(c) WHERE GRAPH_ID(a) <> GRAPH_ID(c)"
    [{patterns := [first], whereClause := fun _ row => some (row.binding.lookup "a" != some (.node 2))},
     {patterns := [back], whereClause := fun ambient row =>
       some (ambient.lookup "a" != row.binding.lookup "c")}]
  let edge : Pattern := {shared with terms := [⟨{name := some "e", label := some "L"}, .single,
    {name := some "b"}⟩]}
  let reversed : Pattern := {start := {name := some "b"}, terms := [
    {atom := {name := some "e", direction := .anyDirected}, dest := {name := some "a"}}]}
  emitChainComparison
    "MATCH DIFFERENT EDGES p = (a)-[e:L]->(b) MATCH DIFFERENT EDGES q = (b)<-[e]->(a)"
    [{patterns := [edge], differentEdges := true}, {patterns := [reversed], differentEdges := true}]
  let optionalBack : MatchStep := {
    patterns := [back], optional := true
    whereClause := fun ambient inner => some (ambient.lookup "a" != inner.binding.lookup "c")}
  let some rows := matchChain engineGraph [{patterns := [shared]}, optionalBack]
    | throw (IO.userError "invalid correlated optional fixture")
  let witnesses ← rows.mapM fun row => do
    let [some p, q] := row.paths | throw (IO.userError "missing incoming path")
    let c := match row.binding.lookup "c" with
      | some (.node id) => toString id
      | _ => "NULL"
    pure (pathText p ++ "/" ++ c ++ "/" ++ (q.map pathText).getD "NULL:NULL")
  emitBagComparison
    "MATCH p = (a)-[:L]->(b)
     OPTIONAL MATCH q = (b)-[:Back]->(c) WHERE GRAPH_ID(a) <> GRAPH_ID(c)
     RETURN NODE_IDS(p), EDGE_IDS(p), GRAPH_ID(c), NODE_IDS(q), EDGE_IDS(q)"
    "pn gql.graphid[], pe gql.graphid[], c gql.graphid, qn gql.graphid[], qe gql.graphid[]"
    "pn::text || ':' || pe::text || '/' || coalesce(c::text, 'NULL') || '/' ||
     coalesce(qn::text, 'NULL') || ':' || coalesce(qe::text, 'NULL')" witnesses
  let some rows := matchChain engineGraph [{patterns := [shared]}, optionalBack,
      {patterns := [{ start := {name := some "c"} }]}]
    | throw (IO.userError "invalid nullable natural-join fixture")
  let witnesses ← rows.mapM fun row => do
    let [some p, some q, some _] := row.paths | throw (IO.userError "null binding was re-matched")
    pure (pathText p ++ "/" ++ pathText q)
  emitBagComparison
    "MATCH p = (a)-[:L]->(b)
     OPTIONAL MATCH q = (b)-[:Back]->(c) WHERE GRAPH_ID(a) <> GRAPH_ID(c)
     MATCH (c)
     RETURN NODE_IDS(p), EDGE_IDS(p), NODE_IDS(q), EDGE_IDS(q)"
    "pn gql.graphid[], pe gql.graphid[], qn gql.graphid[], qe gql.graphid[]"
    "pn::text || ':' || pe::text || '/' || qn::text || ':' || qe::text" witnesses
  let some rows := matchChain engineGraph [{patterns := [shared]}, optionalBack,
      {patterns := [{start := {name := some "d"}}], optional := true
       whereClause := fun ambient inner =>
        some (ambient.lookup "c" == some .null && ambient.lookup "a" == inner.binding.lookup "d")}]
    | throw (IO.userError "invalid repeated optional fixture")
  let witnesses ← rows.mapM fun row => do
    let [some p, _, r] := row.paths | throw (IO.userError "missing incoming path")
    pure (pathText p ++ "/" ++ (r.map pathText).getD "NULL:NULL")
  emitBagComparison
    "MATCH p = (a)-[:L]->(b)
     OPTIONAL MATCH q = (b)-[:Back]->(c) WHERE GRAPH_ID(a) <> GRAPH_ID(c)
     OPTIONAL MATCH r = (d) WHERE GRAPH_ID(c) IS NULL AND GRAPH_ID(d) = GRAPH_ID(a)
     RETURN NODE_IDS(p), EDGE_IDS(p), NODE_IDS(r), EDGE_IDS(r)"
    "pn gql.graphid[], pe gql.graphid[], rn gql.graphid[], re gql.graphid[]"
    "pn::text || ':' || pe::text || '/' || coalesce(rn::text, 'NULL') || ':' ||
     coalesce(re::text, 'NULL')" witnesses
  let starOutL := engineGraph.edges.filter (fun e => e.src == 1 && e.label == "L")
  let starInBack := engineGraph.edges.filter (fun e => e.dst == 3 && e.label == "Back")
  let expectedStar1 := toString (factorizedStarCount [starOutL, starOutL])
  let expectedStar2 := toString (factorizedStarCount [starInBack])
  emitBagComparison
    "MATCH (a)-[e1:L]->(b), (a)-[e2:L]->(c) WHERE GRAPH_ID(a) = 1 RETURN COUNT(*) GROUP BY ()"
    "c bigint" "c::text" [expectedStar1]
  emitBagComparison
    "MATCH (a)<-[e:Back]-(b) WHERE GRAPH_ID(a) = 3 RETURN COUNT(*) GROUP BY ()"
    "c bigint" "c::text" [expectedStar2]
  emitBagComparison
    "RETURN CAST(CASE WHEN FALSE THEN 1 ELSE 2.5 END AS DECIMAL), CAST(COALESCE(NULL, 7, 9.5) AS DECIMAL)"
    "v1 numeric, v2 numeric" "v1::text || ':' || v2::text" ["2.5:7"]

