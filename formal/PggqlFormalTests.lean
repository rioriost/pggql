import PggqlFormal

open PggqlFormal

private def graph : Graph := {
  nodes := [⟨1, ["Start", "Core"]⟩, ⟨2, ["End", "Core"]⟩, ⟨3, ["Mid"]⟩, ⟨4, []⟩]
  edges := [⟨10, 1, 2, "L"⟩, ⟨11, 1, 2, "L"⟩, ⟨12, 2, 1, "Back"⟩,
            ⟨13, 1, 1, "Loop"⟩, ⟨14, 1, 3, "L"⟩, ⟨15, 3, 2, "L"⟩, ⟨16, 1, 99, "L"⟩]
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
example : (matchPattern graph { start, terms := [⟨{direction := .either}, .single, start⟩] }).map
    (·.path.nodes) = [[1, 1]] := by decide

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

-- Mapping one group preserves member positions and multiplicity, including an empty group.
example : mapGroup 3 (fun bonus (amount : Nat) => amount + bonus) [9, 4, 9] = [12, 7, 12] :=
  by decide
example : mapGroup 3 (fun bonus (amount : Nat) => amount + bonus) [] = [] := by decide
