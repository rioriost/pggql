import PggqlFormal

open PggqlFormal

private def graph : Graph := {
  nodes := [⟨1, ["Start", "Core"]⟩, ⟨2, ["End", "Core"]⟩, ⟨3, ["Mid"]⟩, ⟨4, []⟩]
  edges := [⟨10, 1, 2, "L", true⟩, ⟨11, 1, 2, "L", true⟩, ⟨12, 2, 1, "Back", true⟩,
            ⟨13, 1, 1, "Loop", true⟩, ⟨14, 1, 3, "L", true⟩, ⟨15, 3, 2, "L", true⟩,
            ⟨16, 1, 99, "L", true⟩]
}

private def refKey : RefKey := ⟨5, .node, 1, 2⟩
private def target : RefTarget := ⟨.node, ["S"], some [("i",.int32Type)], none⟩
private def readRef (r : RefKey) : Option ElementShape :=
  if r = refKey then some ⟨["S"],[("i",.int32Type)],none⟩ else none

example : Admits readRef (.list [.record [("x", .ref refKey)]])
    (.list (some 1) (.record [("x", .union [.scalar .dateType, .ref target])])) := by
  apply Admits.list
  · simp
  · intro v hv
    simp at hv
    subst v
    apply Admits.record (by simp) (by simp)
    intro k x t hv ht
    simp at hv ht
    obtain ⟨rfl,rfl⟩ := hv
    rw [ht.2]
    exact .union (t := .ref target) (by simp) (.ref (by rfl))

example : ¬Admits readRef (.list [.null]) (.list (some 0) (.nullable (.ref target))) := by
  simp [Admits.list_iff]

example : assignRef readRef {target with kind := .edge} refKey = .error "22G0V" := by rfl
example : assignRef readRef target {refKey with incarnation := 1} = .error "22G11" := by rfl
example : assignRef readRef {target with labels := ["T"]} refKey = .error "22G0W" := by rfl
example : assignRef readRef {target with fields := some []} refKey = .error "22G0W" := by rfl

private def edgeKey : RefKey := ⟨5,.edge,3,1⟩
private def stEnds : Ends NodeProfile := ⟨true, {labels := ["S"]}, {labels := ["T"]}⟩
private def readEdge (r : RefKey) : Option ElementShape :=
  if r = edgeKey then some {labels := ["R"], ends := some stEnds} else none
private def edgeTarget (a b : String) : RefTarget :=
  {kind := .edge, labels := ["R"], fields := some [],
   ends := some ⟨true, {labels := [a]}, {labels := [b]}⟩}

example : assignRef readEdge (edgeTarget "S" "T") edgeKey = .ok edgeKey := by rfl
example : assignRef readEdge (edgeTarget "T" "S") edgeKey = .error "22G0W" := by rfl
example : assignRef readEdge {edgeTarget "S" "T" with
    ends := some ⟨false, {labels := ["S"]}, {labels := ["T"]}⟩} edgeKey = .error "22G0W" := by rfl
example : endpointsFit ⟨false, {labels := ["T"]}, {labels := ["S"]}⟩
    {stEnds with directed := false} = true := by rfl
example : endpointsFit ⟨false, {labels := ["S"]}, {labels := ["S"]}⟩
    {stEnds with directed := false} = false := by rfl
example : endpointsFit ⟨false, {labels := ["S"]}, {labels := ["S"]}⟩
    ⟨false,stEnds.left,stEnds.left⟩ = true := by rfl

example : converted readRef (.scalar .int32Type) (.integer 2147483648 .int64Type) = .error "22003" := by
  rw [converted, convert]; rfl

example : converted readRef (.list (some 1) (.scalar .int32Type))
    (.list [.integer 1 .int64Type, .integer 2 .int64Type]) = .error "2202F" := by
  rw [converted, convert]; rfl

example : converted readRef (.record [("a",.scalar .boolType)]) (.record [("b",.null)]) =
    .error "22G0X" := by rw [converted, convert]; rfl

example : converted readRef (.record [("a",.scalar .boolType)]) (.record []) =
    .error "22G0Y" := by rw [converted, convert]; rfl

-- Finite witnesses exercise the obligation checker separately from
-- the previous structural conversion fragment.
private def required := materialBefore .text2024 id
private def directEdge (label : String) (a b : Nat) : EdgeSpec :=
  ⟨[label],0,⟨true,a,b⟩⟩
private def unionCatalog (i : Nat) : OrderType :=
  match i with
  | 0 => ⟨.character 2,false,none⟩
  | 1 => ⟨.character 5,false,none⟩
  | 2 => ⟨.boolean,false,none⟩
  | 3 => ⟨.union [0,2],false,none⟩
  | 4 => ⟨.union [1,2],false,none⟩
  | 5 => ⟨.union [],true,none⟩
  | 6 => ⟨.character 2,false,some 0⟩
  | _ => ⟨.record [],true,none⟩

example : SubtypeOf (.list (some 2) (.record [("x", .ref target)]))
    (.list (some 3) (.record [("x",.nullable (.union [.ref target,.scalar .dateType]))])) := by
  apply SubtypeOf.list
  · apply SubtypeOf.record (by simp)
    intro k t ht
    simp at ht
    obtain ⟨rfl,rfl⟩ := ht
    exact ⟨.ref target,by simp, (SubtypeOf.member (SubtypeOf.refl _) (by simp)).trans
      (SubtypeOf.material _)⟩
  · intro k h; simp at h ⊢; omega

example : ¬SubtypeOf (.record [("x",.nullable (.scalar .dateType))]) (.record []) := by
  intro h
  have mem : Admits readRef (.record [("x",.null)]) (.record [("x",.nullable (.scalar .dateType))]) :=
    Admits.record_cons (by simp) Admits.null (Admits.record (by simp) (by simp) (by simp))
  have impossible : Admits readRef (.record [("x",.null)]) (.record []) := h (_,_) mem
  cases impossible with
  | record _ names _ => simp at names

example : SubtypeOf (.list none (.scalar .int32Type)) (.list none (.scalar .int64Type)) :=
  SubtypeOf.list SubtypeOf.int32_strict.1 (fun _ h => h)
example : comparableBases .date (.datetime true) := by decide
example : comparableBases .dayTime .yearMonth := by decide
example : comparableBases .dayTime (.time false) = false := by decide
example : requiresBefore .text2024 unionCatalog id 6 1 = false := by decide
example : (let c := fun i => if i = 0 then unionCatalog 0
    else if i = 1 then unionCatalog 1 else (⟨.character 5,false,some 1⟩ : OrderType)
  requiresBefore .text2024 c id 0 2) := by decide
example : required .nullType .nothing = true := by decide
example : required (.character 3) (.character 4) = true := by decide
example : required (.bytes 5 6) (.bytes 1 4) = true := by decide
example : required (.number true ⟨true,3,0⟩) (.number true ⟨false,10,0⟩) = true := by decide
example : required (.number true ⟨true,4,0⟩) (.number true ⟨false,10,0⟩) = false := by decide
example : required (.number true ⟨true,5,0⟩) (.number true ⟨true,5,2⟩) = true := by decide
example : required (.number true ⟨false,64,0⟩) (.number false ⟨false,24,0⟩) = true := by decide
example : required .date (.time false) && required (.time false) (.time true) &&
    required (.time true) (.datetime false) && required (.datetime false) (.datetime true) := by decide
example : required .dayTime .yearMonth := by decide
example : required (.list true none 8) (.list false (some 1) 1) := by decide
example : required (.list false (some 2) 8) (.list false none 1) := by decide
example : required (.list false none 1) (.list false none 2) := by decide
example : required (.record [("a",1),("b",2)]) (.record [("b",3),("a",2)]) := by decide
example : required (.record [("a",1),("b",3)]) (.record [("a",2),("b",2)]) = false := by decide
example : required (.node ["A","B"] 2) (.node ["A"] 0) := by decide
example : required (.edge (directEdge "A" 0 1)) (.edge (directEdge "B" 1 0)) := by decide
example : edgeBefore .text2024 id (directEdge "A" 0 1) (directEdge "B" 0 2) = false := by decide
example : edgeBefore .symmetric id (directEdge "A" 0 1) (directEdge "B" 0 2) := by decide
example : required (.table 3) (.table 5) && required (.graph [2]) (.graph [1,2]) := by decide
example : requiresBefore .text2024 unionCatalog id 0 6 := by decide
example : requiresBefore .text2024 unionCatalog id 1 5 := by decide
example : requiresBefore .text2024 unionCatalog id 3 1 := by decide
example : requiresBefore .text2024 unionCatalog id 3 4 := by decide
example : checkedOrder .text2024 unionCatalog [0,3,1,2,4,5] [4,0,3,0] = some [0,3,4] := by decide
example : checkedOrder .text2024 unionCatalog [0,1,2,3,4] [3,1] = none := by decide
example : checkedOrder .text2024 unionCatalog [0,3] [0] = none := by decide
example : solveOrder .text2024 unionCatalog [1,0] = some [0,1] := by decide


-- Shared test IDs for formal/type_checks/probe.c. IDs 18–20 are the
-- constructors NOTHING, NULL and material ANY, outside the static order.
private def atomCatalog (i : Nat) : OrderType :=
  match i with
  | 0 => ⟨.boolean,false,none⟩
  | 1 => ⟨.number true ⟨false,31,0⟩,false,none⟩
  | 2 => ⟨.number true ⟨false,63,0⟩,false,none⟩
  | 3 => ⟨.number false ⟨false,53,0⟩,false,none⟩
  | 4 => ⟨.character 3,false,none⟩
  | 5 => ⟨.character 131072,false,none⟩
  | 6 => ⟨.list true (some 2) 1,false,none⟩
  | 7 => ⟨.list false (some 2) 1,false,none⟩
  | 8 => ⟨.list false (some 3) 2,false,none⟩
  | 9 => ⟨.list false none 0,true,none⟩
  | 10 => ⟨.record [("x",1)],false,none⟩
  | 11 => ⟨.record [("x",2)],false,none⟩
  | 12 => ⟨.node ["L","M"] 10,false,none⟩
  | 13 => ⟨.node ["L"] 11,false,none⟩
  | 14 => ⟨.node [] 0,true,none⟩
  | 15 => ⟨.date,false,none⟩
  | 16 => ⟨.time false,false,none⟩
  | 17 => ⟨.time true,false,none⟩
  | _ => ⟨.nothing,false,none⟩

private def atomSchema : UnionSchema := ⟨atomCatalog, (· == 5), fun i => if i == 6 then 7 else i⟩
private def atomOrder := [0,1,2,3,4,5,15,16,17,6,7,8,9,10,11,12,13,14]
private def nf := normalizeUnion .text2024 atomSchema atomOrder

set_option maxHeartbeats 2000000 in
private theorem fixture_order : orderValid .text2024 atomCatalog atomOrder := by decide

-- Replay the 18 signed rows independently collected by the C probe.
-- The standalone run also compares the full signs and detects any drift.
private def observedSigns := [
  "=<<<<<<<<<<<<<<<<<",
  ">=<<<<<<<<<<<<<<<<",
  ">>=<<<<<<<<<<<<<<<",
  ">>>=<<<<<<<<<<<<<<",
  ">>>>=<<<<<<<<<<<<<",
  ">>>>>=<<<<<<<<<<<<",
  ">>>>>>=<<<<<<<<>>>",
  ">>>>>>>=<<<<<<<>>>",
  ">>>>>>>>=<<<<<<>>>",
  ">>>>>>>>>=<<<<<>>>",
  ">>>>>>>>>>=<<<<>>>",
  ">>>>>>>>>>>=<<<>>>",
  ">>>>>>>>>>>>=<<>>>",
  ">>>>>>>>>>>>>=<>>>",
  ">>>>>>>>>>>>>>=>>>",
  ">>>>>><<<<<<<<<=<<",
  ">>>>>><<<<<<<<<>=<",
  ">>>>>><<<<<<<<<>>="
]

private def observedLt (i j : Nat) : Bool :=
  ((observedSigns[i]?.getD "").toList[j]?) == some '<'

set_option maxHeartbeats 2000000 in
private theorem observed_agreement :
    atomOrder.all (fun i => atomOrder.all fun j => observedLt i j == precedesAt atomOrder i j) := by
  decide

-- This applies to inputs of any length over the fixture. Structural
-- keys can differ from the final order, as in gql_order_types.
example {u r key out} (ok : normalizeForm .text2024 atomSchema atomOrder u = some r)
    (closed : u.universal = false) (inj : ∀ a b, key a = key b → a = b)
    (written : RankLayout observedLt (canonicalIds key (maskPrepare atomSchema u.ids)) out) :
    out = r.ids := by
  have known : ∀ i ∈ r.ids, i ∈ atomOrder := by
    have check := (normalize_closed ok closed).2.2.2
    unfold checkedOrder at check
    split at check
    · rw [← Option.some.inj check]
      exact fun _ hi => (List.mem_filter.mp hi).1
    · contradiction
  exact normalization_refinement ok closed inj (fun i hi j hj =>
    eq_of_beq (List.all_eq_true.mp (List.all_eq_true.mp observed_agreement i (known i hi))
      j (known j hj))) written

example : compactRuns [1,1,2,2,4,4,7] = [1,2,4,7] := by decide
example (out : List Nat) : ¬ RankLayout (fun i j => (i + 1) % 3 == j) [0,1,2] out := by
  intro h
  have bad : (0 : Nat) = 1 := h.no_collision (by decide) (by decide) (by decide)
  contradiction

private def fixtureForm (ids : List Nat) :=
  checkedOrder .text2024 atomCatalog atomOrder (atomSchema.prepare ids)

example : atomSchema.prepare [6,7,6] = [7,7,7] := by decide
example : atomSchema.prepare [4,5,12,14,13,6,9] = [5,14,9] := by decide
example : flattenUnion (.join .null (.join (.atom 10) (.atom 10))) =
    ⟨true,false,[10,10]⟩ := by decide
example : nf (.join .null .any) = some ⟨true,true,[]⟩ := by decide
example : nf (.atom 99) = none := by decide
example : fixtureForm [13,2,1,12,2] = some [1,2,12,13] := by
  unfold fixtureForm checkedOrder
  rw [fixture_order]
  decide
example : normalizeForm .text2024 atomSchema [0,1] ⟨false,false,[2]⟩ = none := by decide
example : normalizeForm .text2024 {atomSchema with regular := id} atomOrder ⟨false,false,[6,8]⟩ =
    none := by decide
example : pairRank (fun i j => (i + 1) % 3 == j) 0 [0,1,2] =
    pairRank (fun i j => (i + 1) % 3 == j) 1 [0,1,2] := by decide

private def rawInput : Nat → UnionTree
  | 18 => .empty
  | 19 => .null
  | 20 => .any
  | i => .atom i

private def encodeForm (u : UnionForm) : String :=
  (if u.nullable then "?" else "!") ++
    (if u.universal then "*" else String.join (u.ids.map fun i => "/" ++ toString i))

-- The interner maps the two closed targets to distinct catalog entries.
-- The older targetKey ties on references. Reversing the input must not
-- reverse the checked order, even when the first live check fails.
private def tight : ConstructedType := .ref {target with labels := ["S","T"]}
private def loose : ConstructedType := .ref target
private def refCatalog : Nat → OrderType
  | 0 => ⟨.number true ⟨false,31,0⟩,false,none⟩
  | 1 => ⟨.record [("i",0)],false,none⟩
  | 2 => ⟨.node ["S","T"] 1,false,none⟩
  | _ => ⟨.node ["S"] 1,false,none⟩
private def refOrder := [0,1,2,3]
private def targets := refOrder.map refCatalog
private def refs := descriptorSchema targets
private def refId := targetIndex targets
private def refAttempt (o : List Nat) (ts : List ConstructedType) :=
  match normalizedConvert .symmetric refs o refId readRef ts (.ref refKey) with
  | some (.ok (.ref r)) => some r
  | _ => none

example : targetKey loose = targetKey tight := by simp [loose,tight,targetKey]

private theorem ordered_ref_candidates : candidates [loose,tight] (.ref refKey) (targetKeyAt refId refOrder) =
    [⟨tight,by simp⟩, ⟨loose,by simp⟩] := by
  have first : refId tight = 2 := by decide +kernel
  have second : refId loose = 3 := by decide +kernel
  have keep (t : RefTarget) (h : t.kind = .node) :
      applicable (.ref t) (.ref refKey) = true := by simp [applicable,h,refKey]
  have a : applicable loose (.ref refKey) = true := keep _ rfl
  have b : applicable tight (.ref refKey) = true := keep _ rfl
  simp [candidates,a,b,List.attach_cons,List.mergeSort,targetKeyAt,first,second,refOrder,
    List.cons_le_cons_iff, List.idxOf_cons]

private theorem ref_success : refAttempt refOrder [loose,tight] = some refKey := by
  have check : normalizeForm .symmetric refs refOrder ⟨false,false,[loose,tight].map refId⟩ =
      some ⟨false,false,[2,3]⟩ := by decide +kernel
  have perm : ([loose,tight].map refId).Perm [2,3] := by decide +kernel
  unfold refAttempt normalizedConvert
  rw [check]
  simp only [Option.bind_eq_bind, Option.bind_some, perm, ↓reduceIte]
  rw [converted, convert_union, ordered_ref_candidates]
  simp only [assignInOrder, tryMember, tight, loose, convert]
  rfl

example : refAttempt [0,1,3,2] [loose,tight] = none := by decide +kernel
example : refAttempt [0,1,2] [loose,tight] = none := by decide +kernel
example : refAttempt refOrder [tight,tight] = none := by decide +kernel
example : compareNumber ⟨false,3321,42⟩ ⟨true,1000,-3⟩ = true := by decide +kernel
example : compareNumber ⟨true,1000,-350⟩ ⟨true,1000,0⟩ = true := by decide +kernel

private def signOf (lt gt : Bool) : Char := if lt then '<' else if gt then '>' else '='

private def probeDecimal (d i : Nat) : Char :=
  let a : NumericSpec := ⟨true,d,0⟩
  let b : NumericSpec := if i < 256 then ⟨false,i,0⟩
    else if i < 512 then ⟨false,i - 255,0⟩ else ⟨true,d, (i : Int) - 513⟩
  signOf (numericBefore a b) (numericBefore b a)

private def probeLabels (i : Nat) : List String :=
  match i % 6 with
  | 0 => []
  | 1 => ["A"]
  | 2 => ["B"]
  | 3 => ["A","B"]
  | 4 => ["A","C"]
  | _ => ["Y","Z"]

-- Deliberately reverse every pair of child IDs relative to its rank.
-- Property descriptors and endpoints correspond to probe.c, fixture 10–13.
private def children : Descriptors := [
  atomCatalog 2, atomCatalog 1,
  closedType (.record [("x",0)]), closedType (.record [("x",1)]),
  closedType (.node ["L"] 2), closedType (.node ["L","M"] 3)]

private def probeEdge (i : Nat) : EdgeSpec :=
  ⟨probeLabels i, 3 - i / 6 % 2, ⟨decide (48 ≤ i), 5 - i / 12 % 2, 5 - i / 24 % 2⟩⟩

private def probeRefLt (edge : Bool) (i j : Nat) : Bool :=
  let lt := recursiveLt children children.length
  if edge then edgeStep lt (probeEdge i) (probeEdge j)
  else nodeStep lt (probeLabels i) (probeLabels j) (3 - i / 6) (3 - j / 6)

private def assigned (ds : Descriptors) (ts : List ConstructedType) : Option RefKey :=
  match descriptorConvert ds readRef ts (.ref refKey) with
  | some (.ok (.ref r)) => some r
  | _ => none

set_option maxHeartbeats 3000000 in
example : certified children ∧ descriptorOrder children = [1,0,3,2,5,4] := by decide +kernel
private def withEdges := children ++ [closedType (.edge (probeEdge 60)),closedType (.edge (probeEdge 72))]
set_option maxHeartbeats 4000000 in
example : certified withEdges ∧ descriptorOrder withEdges = [1,0,3,2,5,4,7,6] := by decide +kernel
set_option maxHeartbeats 4000000 in
example : certified ((List.range 9).map triangleCatalog) = false := by decide +kernel
example : certified [atomCatalog 1,atomCatalog 1] = false := by decide
example : certified [closedType (.record [("x",0)])] = false := by decide
example : certified [closedType (.list false none 1),atomCatalog 1] = false := by decide
example : certified [closedType (.number true ⟨false,257,0⟩)] = false := by decide
example : targetId? targets (.scalar .int64Type) = none := by decide +kernel
example : targetId? targets loose = some 3 := by decide +kernel
example : targetId? targets tight = some 2 := by decide +kernel
example : targetId? children (.record [("x",.scalar .int32Type)]) = some 3 := by decide +kernel
example : targetId? (children ++ [closedType (.list false (some 3) 2)])
    (.list (some 3) (.record [("x",.scalar .int64Type)])) = some 6 := by decide +kernel
example : targetId? (children ++ [closedType (.edge (probeEdge 60))])
    (.ref ⟨.edge,[],some [("x",.int32Type)],some ⟨true,
      ⟨["L"],some [("x",.int64Type)]⟩,⟨["L","M"],some [("x",.int32Type)]⟩⟩⟩) = some 6 := by
  decide +kernel
set_option maxHeartbeats 3000000 in
example : assigned targets [loose,tight] = some refKey := by
  have ok : admittedTargets targets [loose,tight] := by decide +kernel
  have order : descriptorOrder targets = refOrder := by decide +kernel
  unfold assigned descriptorConvert
  rw [if_pos ok,order]
  exact ref_success
example : assigned targets [loose,loose] = none := by decide +kernel
example : assigned (targets.take 3) [loose,tight] = none := by decide +kernel
example : assigned (targets ++ [refCatalog 0]) [tight,loose] = none := by decide +kernel

private def variants : Descriptors :=
  [closedType .nothing, closedType .nullType,
   closedType (.number true ⟨false,31,0⟩),
   ⟨.number true ⟨false,31,0⟩,false,some 2⟩,
   closedType (.number true ⟨false,63,0⟩),
   ⟨.number true ⟨false,63,0⟩,false,some 4⟩,
   closedType (.union [2,4]), ⟨.union [2,4],false,some 6⟩,
   closedType (.list false none 6), closedType (.list false none 7),
   ⟨.list false none 6,false,some 8⟩,
   closedType (.record [("x",8)]), closedType (.record [("x",9)]),
   closedType (.union [8,9]), ⟨.union [8,9],false,some 13⟩]
private def nestedVariant : ConstructedType :=
  .union [.scalar .int64Type,.union [.nullable (.scalar .int32Type),.scalar .int64Type]]

example : targetId? variants (.nullable (.union [])) = some 1 := by decide +kernel
example : targetId? variants (.union []) = some 0 := by decide +kernel
example : targetId? variants (.nullable (.nullable (.scalar .int32Type))) = some 3 := by decide +kernel
example : targetId? variants (.union [.scalar .int32Type,.nullable (.union []),.scalar .int32Type])
    = some 3 := by decide +kernel
set_option maxHeartbeats 7000000 in
example : certified variants ∧ descriptorOrder variants = [1,0,2,6,3,7,4,5,8,13,10,14,9,11,12] :=
  by decide +kernel
set_option maxHeartbeats 4000000 in
example : targetId? variants nestedVariant = some 7 := by decide +kernel
set_option maxHeartbeats 4000000 in
example : targetId? variants (.record [("x",.list none nestedVariant)]) = some 12 := by decide +kernel
set_option maxHeartbeats 4000000 in
example : targetId? variants (.nullable (.list none (.union [.scalar .int64Type,.scalar .int32Type])))
    = some 10 := by decide +kernel
set_option maxHeartbeats 6000000 in
example : targetId? variants (.union [.list none nestedVariant,
    .nullable (.list none (.union [.scalar .int32Type,.scalar .int64Type]))]) = some 14 := by decide +kernel
example : targetId? (variants.take 7) nestedVariant = none := by decide +kernel
example : certified [atomCatalog 1,⟨(atomCatalog 2).body,false,some 0⟩] = false := by decide
example : certified (variants.take 6 ++ [closedType (.union [2,5])]) = false := by decide +kernel
example : certified (variants.take 6 ++ [closedType (.union [4,2])]) = false := by decide +kernel
example : certified (variants.take 7 ++ [closedType (.union [2,6])]) = false := by decide +kernel


private def numbered (v : Int) : ConstructedValue := .integer v .int64Type
private def recordTarget : ConstructedType := .record [("x",.list none nestedVariant)]
private def recordValue (xs : List ConstructedValue) : ConstructedValue :=
  .record [("x",.list xs)]
private def assignmentView (ds : Descriptors) (t : ConstructedType) (v : ConstructedValue) :
    Option (Sum String (List AssignedSlot)) :=
  (assignDescriptor ds readRef t v).map fun
    | .ok xs => .inr xs
    | .error e => .inl e

-- First two trials use INT32. The third retries the INT64 member.
set_option maxHeartbeats 10000000 in
example : assignmentView variants recordTarget (recordValue [.null,numbered 7,numbered 2147483648]) =
    some (.inr [⟨some 2,4,none⟩,⟨some 2,4,some 7⟩,⟨some 4,4,some 2147483648⟩]) := by decide +kernel

private def pairCatalog := [atomCatalog 1,closedType (.list false (some 1) 0)]
private def pairTarget : ConstructedType := .list (some 1) (.scalar .int32Type)

example : assignmentView pairCatalog pairTarget (.list [numbered 7,.null]) =
    some (.inr [⟨some 0,4,some 7⟩,⟨none,0,none⟩]) := by decide +kernel
example : assignmentView pairCatalog pairTarget (.list [numbered 2147483648,numbered 1]) =
    some (.inl "2202F") := by decide +kernel
example : assignmentView pairCatalog pairTarget (.list [.null]) = some (.inl "22004") :=
  by decide +kernel
example : assignmentView pairCatalog pairTarget (.list [numbered 2147483648]) =
    some (.inl "22003") := by decide +kernel
example : assignmentView pairCatalog pairTarget (.list [.scalar .dateType]) =
    some (.inl "22G03") := by decide +kernel
example : assignmentView pairCatalog pairTarget (.record []) = none := by decide +kernel
example : assignmentView [atomCatalog 1,atomCatalog 1] (.scalar .int32Type) (numbered 7) = none :=
  by decide +kernel

private def nodeCatalog := [atomCatalog 1,closedType (.record [("i",0)]),
  closedType (.node ["S"] 1),closedType (.list false none 2)]

example : assignmentView nodeCatalog (.list none (.ref target)) (.list [.ref refKey]) =
    some (.inr [⟨some 2,1024,none⟩]) := by decide +kernel

private def slotTrial (tag : Nat) (err : Option String := none) : AssignPlan AssignedSlot :=
  .write ⟨none,tag,none⟩ err

private def firstErrors : AssignPlan AssignedSlot :=
  .retry (slotTrial 2 (some "22G03"))
    (.retry (slotTrial 1024 (some "22G0W")) (slotTrial 2 (some "22004")))

example : firstErrors.result = .error "22G0W" := by rfl
example : (AssignPlan.retry firstErrors (slotTrial 64)).scan true [] =
    (none,[⟨none,64,none⟩]) := by rfl

private def overwrite : AssignPlan AssignedSlot :=
  .retry (.product (slotTrial 64) (slotTrial 2 (some "22G03")))
    (.retry (.product (slotTrial 32768) (slotTrial 65536))
      (.product (slotTrial 1024 (some "22G0W")) (slotTrial 1024)))

example : overwrite.scan true [] = (none,[⟨none,32768,none⟩,⟨none,65536,none⟩]) := by rfl
example : overwrite.scan false [] = (none,[]) := by rfl

private def emitVariants : IO Unit := do
  unless certified variants do throw (IO.userError "variant catalog rejected")
  let lt := recursiveLt variants variants.length
  for i in [:variants.length] do
    let signs := String.ofList ((List.range variants.length).map fun j => signOf (lt i j) (lt j i))
    IO.println s!"variant|{i}|{signs}"
  let nfV := normalizeForm .symmetric (descriptorSchema variants) (descriptorOrder variants)
  for i in [:variants.length] do
    for j in [:variants.length] do
      let some x := unpackId variants i | throw (IO.userError "missing variant")
      let some y := unpackId variants j | throw (IO.userError "missing variant")
      let some inner := nfV (x.merge y) | throw (IO.userError "invalid nested pair")
      for k in [0,1,3,7,9,10,14] do
        let some z := unpackId variants k | throw (IO.userError "missing variant")
        let some flat := nfV (x.merge (y.merge z)) | throw (IO.userError "invalid flat variant")
        let some nested := nfV (inner.merge z) | throw (IO.userError "invalid nested variant")
        unless flat == nested do throw (IO.userError "variant normalization changed under nesting")
        IO.println s!"nested|{i}|{j}|{k}|{encodeForm flat}|{encodeForm nested}"

private def emitComparisonProbe : IO Unit := do
  let precisions : List Nat := (List.range 78).map Nat.succ ++ [1000]
  for d in precisions do
    IO.println s!"num|{d}|{String.ofList ((List.range 515).map (probeDecimal d))}"
  let families : List (Bool × String × Nat) := [(false,"node",12),(true,"edge",96)]
  for (edge, family, n) in families do
    for i in [:n] do
      let row := String.ofList ((List.range n).map fun j =>
        signOf (probeRefLt edge i j) (probeRefLt edge j i))
      IO.println s!"{family}|{i}|{row}"

private def emitOrderProbe : IO Unit := do
  emitComparisonProbe
  emitVariants
  unless certified children do throw (IO.userError "child order rejected")
  let atoms := (List.range 18).map atomCatalog
  let lt := recursiveLt atoms atoms.length
  unless descriptorOrder atoms == atomOrder do throw (IO.userError "derived order changed")
  for i in [:18] do
    let signs := String.ofList ((List.range 18).map fun j => signOf (lt i j) (lt j i))
    unless observedSigns[i]? == some signs do throw (IO.userError "comparison fixture changed")
    IO.println s!"cmp|{i}|{signs}"
  for i in [:21] do
    for j in [:21] do
      let .some inner := nf (.join (rawInput i) (rawInput j))
        | throw (IO.userError "pair rejected")
      for k in [:21] do
        let .some flat := nf (.join (rawInput i) (.join (rawInput j) (rawInput k)))
          | throw (IO.userError "triple rejected")
        let .some nested := normalizeForm .text2024 atomSchema atomOrder
            (inner.merge (flattenUnion (rawInput k))) | throw (IO.userError "nested union rejected")
        unless flat == nested do throw (IO.userError "union grouping changed the result")
        IO.println s!"union|{i}|{j}|{k}|{encodeForm flat}|{encodeForm nested}"

example : countAll (horizontalAll (fun (_ : Nat) => (none : Option Int)) (some [1,2])) =
    some 2 := by rfl
example : sumValues (verticalAll [none, some 1, none, some 2]) = some 3 := by rfl
example : (detachDelete graph [1] []).edges.map Edge.id = [15] := by decide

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

example : edgeIds (matchPattern graph ranked (inlineFilter := fun m =>
    some (m.path.length == 2))) = [[14, 15]] := by decide
example : edgeIds (matchPattern graph { ranked with selector := .shortestGroups 2 }) =
    [[10], [11], [14, 15]] := by decide
example : edgeIds (matchPattern graph { ranked with selector := .shortest 2 }) =
    [[10], [11]] := by decide
example : edgeIds (matchPattern graph { ranked with selector := .anyPaths 1 }) = [[10]] := by decide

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

-- Label expression algebra, scalar combination and precedence, and star-count factorization.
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
    ScalarType.commonType .stringType .int64Type = .incompatible ∧
    combineScalars [.nullType, .stringType, .int64Type, .float64Type] =
      some ⟨true, [.float64Type, .stringType]⟩ ∧
    combineScalars [.timeType, .timetzType, .datetimetzType, .datetimeType] =
      some ⟨false, [.timetzType, .datetimetzType]⟩ ∧
    combineScalars [.dayTimeType, .yearMonthType] =
      some ⟨false, [.dayTimeType, .yearMonthType]⟩ := by
  refine ⟨rfl, rfl, rfl, rfl, ?_, ?_, ?_⟩
  · change some (ScalarUnion.mk true (orderedTypes [.float64Type, .stringType])) = _
    rw [orderedTypes, List.mergeSort_of_pairwise (by decide)]
    rfl
  · change some (ScalarUnion.mk false (orderedTypes [.datetimetzType, .timetzType])) = _
    have h : [ScalarType.datetimetzType, .timetzType].eraseDups = [.datetimetzType, .timetzType] := by decide
    simp [orderedTypes, h, List.mergeSort, ScalarType.rank]
  · change some (ScalarUnion.mk false (orderedTypes [.yearMonthType, .dayTimeType])) = _
    have h : [ScalarType.yearMonthType, .dayTimeType].eraseDups = [.yearMonthType, .dayTimeType] := by decide
    simp [orderedTypes, h, List.mergeSort, ScalarType.rank]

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
    (graphName : String := "lean_direction") (request : Bool := false) : IO Unit := do
  let sorted := witnesses.mergeSort fun a b => decide (a ≤ b)
  let expected := "ARRAY[" ++ String.intercalate "," (sorted.map sqlText) ++ "]::text[]"
  let query := sqlText query
  let call := if request then s!"gql.request({query})" else s!"gql.query({sqlText graphName}, {query})"
  IO.println s!"DO $check$
DECLARE actual text[];
BEGIN
  SELECT coalesce(array_agg(witness::text ORDER BY witness COLLATE \"C\"), ARRAY[]::text[]) INTO actual
  FROM (SELECT {witness} AS witness
        FROM {call} AS q({columns})) AS paths;
  IF actual IS DISTINCT FROM {expected} THEN
    RAISE EXCEPTION 'Lean/SQL mismatch for %: got %, expected %', {query}, actual, {expected};
  END IF;
END
$check$;"

private abbrev SiteView := Sum String (List (Int × Option Int))

private def decodedView (values : List (Option Int)) (words : List Int) : Option SiteView :=
  match executeWords values words [] with
  | none => none
  | some (.error e) => some (.inl e)
  | some (.ok xs) => some (.inr (xs.map fun x => (x.tag,x.exact)))

-- Structural checks also apply to skipped candidates. Reject duplicate
-- slots separately, at the narrower boundary of the slice model.
example : (decodeAssignment 1 [2,0,0,2,0,0,1,2,0]).isNone = true := by decide +kernel
example : (decodeAssignment 1 [1,0,0,2,0,99]).isNone = true := by decide +kernel
example : (executeWords [none,none] [1,2,0,1,0,0,2,0,1,0,0,2,0] []).isNone = true :=
  by decide +kernel
example : decodedView [some 128] [2,-1,0,2,0,2,1,0,8,-1,0,4,0,4,1,0,16] =
    some (.inr [(4,some 128)]) := by decide +kernel

-- Compare the independently supplied word stream with the specification.
-- Keep NULL frames as positional array entries, including a discarded suffix.
private def emitRawSiteCheck (name : String) (values : List (Option Int)) (words : List Int)
    (result : SiteView) : IO Unit := do
  let array (items : List String) := "ARRAY[" ++ String.intercalate "," items ++ "]"
  let input := array (values.map fun
    | none => "NULL::gql.property_scalar"
    | some n => s!"gql.pack_property_scalar(({n})::int8)")
  let code := array (words.map toString) ++ "::int4[]"
  let expected := match result with
    | .inl state => sqlText state
    | .inr xs =>
      let tags := array (xs.map fun (x : Int × Option Int) => toString x.1)
      let frames := array (xs.map fun (x : Int × Option Int) => x.2.elim "NULL" toString)
      s!"jsonb_build_array({tags},{frames}::numeric[])::text"
  IO.println s!"DO $site$
DECLARE actual text;
BEGIN
  BEGIN
    SELECT jsonb_build_array(tags, ARRAY(SELECT gql._property_frame_to_jsonb(f)
      FROM unnest(frames) WITH ORDINALITY AS u(f,n) ORDER BY n))::text INTO actual
    FROM gql._assign_tree({input},{code});
  EXCEPTION WHEN OTHERS THEN actual := SQLSTATE;
  END;
  IF actual IS DISTINCT FROM {expected} THEN
    RAISE EXCEPTION 'Lean/SQL mismatch for {name}: got %, expected %', actual, {expected};
  END IF;
END
$site$;"

private def emitSiteCheck (name : String) (values : List (Option Int)) (words : List Int)
    (plan : AssignPlan AssignedSlot) : IO Unit := do
  unless plan.uniform && values.length == plan.width do throw (IO.userError name)
  let expected : SiteView := match plan.result with
    | .error e => .inl e
    | .ok xs => .inr (xs.map fun (x : AssignedSlot) => (Int.ofNat x.tag,x.exact))
  unless decodedView values words == some expected do throw (IO.userError s!"plan mismatch: {name}")
  emitRawSiteCheck name values words expected

private def nestedWords : Nat → List WireBranch
  | 0 => [.leaf 0 2 0 (some (2,1,0,8)), .leaf 0 4 0 (some (4,1,0,64))]
  | depth+1 => [.group 0 [nestedWords depth]]

private def emitWireChecks : IO Unit := do
  let check (name : String) (n : Int) (words : List Int) : IO Unit := do
    let some view := decodedView [some n] words | throw (IO.userError name)
    emitRawSiteCheck name [some n] words view
  for bits in ([1,8,16,32,63] : List Nat) do
    for kind in ([1,2] : List Int) do
      let hi := (2 : Int) ^ (if kind == 1 then bits - 1 else bits)
      let lo := if kind == 1 then -hi else 0
      for n in [lo-1,lo,hi-1,hi] do
        if n < (2 : Int)^63 then
          check s!"binary {kind} {bits} {n}" n [1,-1,0,2,0,2,kind,0,bits]
  for n in ([-129,-128,127,128] : List Int) do
    check s!"nested retry {n}" n (siteWords (nestedWords 32))
  for words in ([[],[0],[-1],[1,0,0,2],[1,0,1,2,0],[1,0,0,2,4],[1,0,0,2,-1],
      [1,0,-1,2,0],[2,0,0,2,0,-1,0,2,0],[1,1,0,0],[1,-2,0,2,0],[1,0,0,2,0,99],
      [1,1,1,1,0,1,2,0],[2,0,0,2,0,0,1,2,0]] : List (List Int)) do
    unless (decodeAssignment 1 words).isNone do throw (IO.userError s!"accepted {words}")
    emitRawSiteCheck s!"malformed {words}" [some 1] words (.inl "22023")

private def timedTypes : Descriptors :=
  [closedType (.number true ⟨false,31,0⟩), closedType (.number true ⟨false,63,0⟩),
   closedType (.time false), closedType (.time true), closedType (.union [0,1]),
   closedType (.record [("d",2),("x",4)]), closedType (.list false none 5),
   closedType (.record [("d",2),("x",0)]), closedType (.record [("d",2),("x",1)]),
   closedType (.union [7,8]), closedType (.list false none 9),
   closedType (.record [("d",3),("x",1)]), closedType (.list false none 7),
   closedType (.list false none 11), closedType (.union [12,13])]

private def timedTargets : List (String × ConstructedType) :=
  let recType (zone : Bool) (x : ConstructedType) : ConstructedType :=
    .record [("d",.scalar (if zone then .timetzType else .timeType)),("x",x)]
  let a := recType false (.scalar .int32Type)
  let b := recType false (.scalar .int64Type)
  let c := recType true (.scalar .int64Type)
  [("LIST<RECORD {d LOCAL TIME,x INT32|INT64}>",
    .list none (recType false (.union [.scalar .int32Type,.scalar .int64Type]))),
   ("LIST<RECORD {d LOCAL TIME,x INT32}|RECORD {d LOCAL TIME,x INT64}>",
    .list none (.union [a,b])),
   ("LIST<RECORD {d LOCAL TIME,x INT32}>|LIST<RECORD {d ZONED TIME,x INT64}>",
    .union [.list none a,.list none c])]

private def timedProgram (target : ConstructedType) (ns : List Int) : Option (List Int) :=
  let values := ns.map fun n => ConstructedValue.record
      [("d",.scalar .timeType),("x",.integer n .int64Type)]
  generateAssignment timedTypes (fun _ => none) target (.list values)
    (ns.flatMap fun n => [none,some n])

private def timedResult : List WireSlot → Option (List String)
  | [] => some []
  | clock :: number :: rest => do
    let value ← number.exact
    let .ok t := (ClockValue.mk none 43200000000 none).assign 0 clock.tag | none
    let time := if t.zone.isSome then "12:00:00+00:00" else "12:00:00"
    return s!"jsonb_build_object('d','{time}','x',{value})" :: (← timedResult rest)
  | _ => none

-- Compare planner output before _assign_tree consumes it. Run only in
-- the fresh extension test database. ROLLBACK restores the original name.
private def emitPlannerChecks : IO Unit := do
  IO.println "BEGIN;
CREATE TEMP TABLE captured_assignment(words int[]) ON COMMIT DROP;
ALTER FUNCTION gql._assign_tree(gql.property_scalar[],int[]) RENAME TO _assign_tree_original;
CREATE FUNCTION gql._assign_tree(gql.property_scalar[],int[],
    OUT frames gql.property_scalar[], OUT tags int[])
RETURNS record LANGUAGE plpgsql STRICT AS $fn$
BEGIN
  INSERT INTO pg_temp.captured_assignment VALUES ($2);
  SELECT a.frames, a.tags INTO frames, tags FROM gql._assign_tree_original($1,$2) AS a;
END $fn$;"
  for (target,t) in timedTargets do
    for ns in ([[7],[2147483648],[-2147483649],[7,2147483648],[2147483648,7]] : List (List Int)) do
      let some words := timedProgram t ns | throw (IO.userError s!"cannot lower {target}")
      let expected := "ARRAY[" ++ String.intercalate "," (words.map toString) ++ "]"
      let input := ns.flatMap fun n => [none,some n]
      let some (.ok slots) := executeWords input words [] | throw (IO.userError "timed scan")
      let some records := timedResult slots | throw (IO.userError "timed result")
      let output := "jsonb_build_array(" ++ String.intercalate "," records ++ ")"
      let values := String.intercalate "," (ns.map fun n =>
        "{d:LOCAL TIME '12:00:00',x:" ++ toString n ++ "}")
      let query := sqlText s!"LET a TYPED {target} = [{values}] RETURN a"
      IO.println s!"DO $planner$
DECLARE actual int[]; result jsonb;
BEGIN
  DELETE FROM pg_temp.captured_assignment;
  SELECT v INTO STRICT result FROM gql.request({query}) AS t(v jsonb);
  SELECT words INTO STRICT actual FROM pg_temp.captured_assignment;
  IF actual IS DISTINCT FROM {expected} THEN
    RAISE EXCEPTION 'Lean/SQL mismatch for generated words %: got %, expected %',
      {query}, actual, {expected};
  END IF;
  IF result IS DISTINCT FROM {output} THEN
    RAISE EXCEPTION 'Lean/SQL mismatch for timed result %: got %, expected %',
      {query}, result, {output};
  END IF;
END $planner$;"
  IO.println "ROLLBACK;"

example : emitProgram [] [some 7] (.write ⟨none,8,none⟩) = none := by decide +kernel
example : leafStatus (some "22003") = some 0 := by decide
example : emitProgram [] [none] (.write ⟨none,4,none⟩ (some "22003")) = none :=
  by decide +kernel
example : exactAssignment ⟨-9990,3⟩ (.decimal true 3 2) = .ok ⟨-999,2⟩ := by rfl
example : exactAssignment ⟨1000,3⟩ (.decimal true 2 2) = .error "22003" := by rfl
example : exactAssignment ⟨-1,2⟩ (.decimal false 3 2) = .error "22003" := by rfl
example : exactAssignment ⟨125,2⟩ (.binary true 32) = .error "22003" := by rfl
example : (ClockValue.mk (some 3) 0 (some (-30))).assign 0 131072 =
    .ok ⟨some 2,84600000000,none⟩ := by rfl
example : (ClockValue.mk none 0 (some (-30))).assign 0 32768 =
    .ok ⟨none,84600000000,none⟩ := by rfl
example : (ClockValue.mk none 0 none).assign 330 65536 =
    .ok ⟨none,0,some 330⟩ := by rfl
example : (ClockValue.mk none 0 none).assign 0 131072 = .error "22G03" := by rfl

private def conversionCheck (name sql expected : String) : IO Unit :=
  IO.println s!"DO $conversion$
DECLARE actual text;
BEGIN
  BEGIN
    SELECT {sql} INTO actual;
  EXCEPTION WHEN OTHERS THEN actual := SQLSTATE;
  END;
  IF actual IS DISTINCT FROM {expected} THEN
    RAISE EXCEPTION 'Lean/SQL mismatch for {name}: got %, expected %', actual, {expected};
  END IF;
END $conversion$;"

private def fixedSql (x : FixedValue) :=
  s!"'{x.coefficient}e-{x.scale}'::numeric"

private def numericSql (x : FixedValue) (a : Int × Int × Int × Int) :=
  let (family,kind,lo,hi) := a
  s!"gql._assign_scalar(gql.pack_property_scalar({fixedSql x}),ARRAY[{family},{kind},{lo},{hi}])"

private def emitNumericChecks : IO Unit := do
  for signed in [false,true] do
    for (digits,scale) in ([(1,0),(3,2),(4,4),(20,9),(1000,1000)] : List (Nat × Nat)) do
      let b := ExactBound.decimal signed digits scale
      let m := (10 : Int)^digits
      for (n,s) in [(-m,scale),(1-m,scale),(-1,scale),(0,scale),(m-1,scale),
          (m,scale),(125,scale+1),(120,scale+1),(1,0)] do
        let x : FixedValue := ⟨n,s⟩
        let expected := match exactAssignment x b with
          | .ok y => s!"({fixedSql y})::text"
          | .error state => sqlText state
        conversionCheck s!"decimal {signed} {digits} {scale} input scale {s}"
          s!"gql._property_frame_to_jsonb({numericSql x b.component})::text" expected
    for bits in ([8,64,256] : List Nat) do
      let b := ExactBound.binary signed bits
      let m := (2 : Int)^(if signed then bits-1 else bits)
      for n in [-m*10,(m-1)*10,m*10,15,-10] do
        let x : FixedValue := ⟨n,1⟩
        let expected := match exactAssignment x b with
          | .ok y => s!"({fixedSql y})::text"
          | .error state => sqlText state
        conversionCheck s!"fixed to integer {signed} {bits} {n}"
          s!"gql._property_frame_to_jsonb({numericSql x b.component})::text" expected
  for single in [false,true] do
    let e := if single then 150 else 1074
    let top : Int := if single then (2^24-1)*2^104 else (2^53-1)*2^971
    let tiny : Int := 5^e
    for x in ([⟨0,0⟩,⟨top,0⟩,⟨-top,0⟩,⟨2*top,0⟩,⟨-2*top,0⟩,⟨tiny,e⟩,⟨-tiny,e⟩,
                ⟨2*tiny,e⟩,⟨tiny*5,e+1⟩] : List FixedValue) do
      let component := if single then (8,6,0,32) else (8,0,0,0)
      let fits := if single then inSingleRange x else inDoubleRange x
      conversionCheck s!"floating range single={single} scale {x.scale}"
        s!"({numericSql x component} IS NOT NULL)::text" (sqlText (if fits then "true" else "22003"))

private def zoneText (offset : Int) : String :=
  let pad (n : Nat) := (if n < 10 then "0" else "") ++ toString n
  (if offset < 0 then "-" else "+") ++ pad (offset.natAbs / 60) ++ ":" ++ pad (offset.natAbs % 60)

private def clockJson (x : ClockValue) : String :=
  let base := match x.day with
    | none => "time '00:00:00'"
    | some d => s!"(date '2000-01-01' + ({d})::int)::timestamp"
  let clock := s!"to_jsonb({base} + interval '{x.ticks} microseconds')"
  match x.zone with
  | none => clock
  | some z => "to_jsonb((" ++ clock ++ " #>> '{}') || '" ++ zoneText z ++ "')"

private def clockType (dt zoned : Bool) : String :=
  (if dt then "timestamp" else "time") ++ (if zoned then "tz" else "")

private def emitClockChecks : IO Unit := do
  for d in ([none,some 0,some 59] : List (Option Int)) do
    for ticks in ([0,86399999999] : List Int) do
      for z in ([none,some (-840),some (-30),some 0,some 345,some 840] : List (Option Int)) do
        for zoned in [false,true] do
          let x : ClockValue := ⟨d,ticks,z⟩
          let target : ClockValue := ⟨d,0,if zoned then some 0 else none⟩
          let session := if ticks = 0 then -30 else 345
          let .ok y := x.assign session target.tag | throw (IO.userError "clock assignment")
          let src := clockType d.isSome z.isSome
          let dst := clockType d.isSome zoned
          conversionCheck s!"clock {src} to {dst} {ticks} {z}"
            s!"gql._temporal_value({clockJson x},'{src}','{dst}','{zoneText session}')::text"
            s!"({clockJson y})::text"

private def bitsText (single : Bool) (bits : Nat) : String :=
  let digits := Nat.toDigits 16 bits
  (String.ofList (List.replicate ((if single then 8 else 16) - digits.length) '0' ++ digits)).toLower

private def floatLeaf (i : Nat) (single : Bool) : WireBranch :=
  .leaf i 8 0 (some (if single then (8,6,0,32) else (8,0,0,0)))

private def numericLeaf (i : Nat) (b : ExactBound) : WireBranch := .leaf i 4 0 (some b.component)

-- Compare what the backend stored, without a decimal rendering round trip.
private def frameBits (frame : String) (single : Bool) : String :=
  let f := s!"gql._property_scalar_float({frame})"
  let send := if single then s!"float4send(({f})::real)" else s!"float8send({f})"
  s!"encode({send},'hex')"

private def emitConvertedCheck (name : String) (values : List SiteValue) (session : Int)
    (xs : List WireBranch) : IO Unit := do
  let words := siteWords xs
  let some answer := executeValues values session words []
    | throw (IO.userError s!"unsupported program {name}")
  let join (a : List String) := String.intercalate "," a
  let input := join (values.map fun
    | .exact x => s!"gql.pack_property_scalar({fixedSql x})"
    | _ => "NULL::gql.property_scalar")
  let call := s!"gql._assign_tree(ARRAY[{input}],ARRAY[{join (words.map toString)}]::int4[])"
  let mut fields := ["tags"]
  let mut expected := ""
  match answer with
  | .error status => expected := sqlText status
  | .ok slots =>
    let mut wanted := ["ARRAY[" ++ join (slots.map (fun x => toString x.tag)) ++ "]"]
    for slot in slots do
      let i := slot.index+1
      let f := s!"frames[{i}]"
      match slot.value with
      | .missing =>
        fields := fields ++ [s!"{f} IS NULL"]
        wanted := wanted ++ ["true"]
      | .exact x =>
        fields := fields ++ [s!"gql._property_frame_to_jsonb({f})::text"]
        wanted := wanted ++ [s!"({fixedSql x})::text"]
      | .bits single bits =>
        fields := fields ++ [frameBits f single]
        wanted := wanted ++ [sqlText (bitsText single bits)]
        if single then
          -- A SQL cast to real would hide a missing narrowing in C.
          -- Compare the binary64 value stored in the frame as well.
          let some (.exact x) := values[slot.index]? | throw (IO.userError "wrong numeric slot")
          fields := fields ++ [frameBits f false]
          wanted := wanted ++ [sqlText (bitsText false x.singleFrame)]
      | .clock y =>
        let some (.clock x) := values[slot.index]? | throw (IO.userError "wrong temporal slot")
        let src := clockType x.day.isSome x.zone.isSome
        let dst := s!"CASE tags[{i}] WHEN 32768 THEN 'time' WHEN 65536 THEN 'timetz'
          WHEN 131072 THEN 'timestamp' WHEN 262144 THEN 'timestamptz' END"
        fields := fields ++ [s!"{f} IS NULL",s!"gql._temporal_value({clockJson x},'{src}',{dst},'{zoneText session}')"]
        wanted := wanted ++ ["true",clockJson y]
    expected := s!"jsonb_build_array({join wanted})::text"
  let sql := s!"(SELECT jsonb_build_array({join fields})::text FROM {call})"
  conversionCheck s!"wire {name}" sql expected

private def emitRoundedChecks : IO Unit := do
  for single in [false,true] do
    let p := if single then 24 else 53
    let e := if single then 149 else 1074
    let hi := if single then 104 else 971
    let t : Int := 5^e
    let last : Int := (2^p-1)*2^hi
    let midpoint : Int := 10^p + 5^p
    -- Halfway on either side of 1, subnormal/normal transition,
    -- significand carry, exact maximum and the first rejected value.
    let samples : List FixedValue := [⟨0,0⟩,⟨1,1⟩,⟨10^p-5^p, p⟩,
      ⟨midpoint-1,p⟩,⟨midpoint,p⟩,⟨midpoint+1,p⟩,⟨midpoint+2*5^p,p⟩,
      ⟨2*10^p-5^p,p⟩,⟨2^p-1,0⟩,⟨2^p+1,0⟩,⟨2^p+3,0⟩,
      ⟨5*t,e+1⟩,⟨10*t-1,e+1⟩,⟨t,e⟩,⟨15*t,e+1⟩,⟨25*t,e+1⟩,
      ⟨(2^(p-1)-1)*t,e⟩,⟨(2^p-1)*5*t,e+1⟩,⟨2^(p-1)*t,e⟩,
      ⟨last-1,0⟩,⟨last,0⟩,⟨last+1,0⟩,⟨last+2^hi,0⟩,
      ⟨10^90 + 5^p * 10^(90-p) + 1,90⟩,⟨1,400⟩,⟨1,1000⟩]
    for x in samples, j in [:samples.length] do
      for sign in ([-1,1] : List Int) do
        let arg := {x with coefficient := sign*x.coefficient}
        emitConvertedCheck s!"float {p} {j} {sign}" [.exact arg] 0 [floatLeaf 0 single]
  -- A whole-record retry replaces the first tag even if the first leaf
  -- succeeded. Moving the retry inside the record preserves that tag.
  let alternatives := clockNumberProgram false 131072 262144 (ExactBound.decimal true 3 2).component (8,0,0,0)
  let perField := clockNumberProgram true 131072 262144 (ExactBound.decimal true 3 2).component (8,0,0,0)
  for z in ([none,some (-840),some (-30),some 345,some 840] : List (Option Int)) do
    for ticks in ([0,86399999999] : List Int) do
      let v := SiteValue.clock ⟨some 59,ticks,z⟩
      for n in ([-1000,-999,0,999,1000] : List Int) do
        let args := [v,SiteValue.exact ⟨n,2⟩]
        emitConvertedCheck s!"record {z} {ticks} {n}" args 345 alternatives
        emitConvertedCheck s!"member {z} {ticks} {n}" args 345 perField
  for n in ([-129,-128,127,128] : List Int) do
    let args := [SiteValue.exact ⟨n,0⟩,SiteValue.clock ⟨none,0,some (-30)⟩]
    let time := WireBranch.leaf 1 32768 0 none
    let candidate := WireBranch.group 0 [[numericLeaf 0 (.binary true 8)],[time]]
    emitConvertedCheck s!"status {n}" args 0 [candidate, .group 1 [[floatLeaf 0 true],[time]]]
    emitConvertedCheck s!"retry {n}" args 0 [candidate, .group 0 [[floatLeaf 0 true],[time]]]
  emitConvertedCheck "null" [.missing] 0 [floatLeaf 0 true]
  emitConvertedCheck "null rejected" [.missing] 0 [.leaf 0 4 1 none]

example : evenQuotient 5 2 = 2 := by decide
example : evenQuotient 7 2 = 4 := by decide
example : binary32Grid.round 1 2 = 0 := by decide
example : binary32Grid.round 3 2 = 2 := by decide
example : binary32Grid.encode false 1 = 1 := by decide
example : binary32Grid.encode true 1 = 2147483649 := by decide
example : binary32Grid.encode false (2^23) = 8388608 := by decide
example : binary32Grid.encode false (2^149) = 1065353216 := by decide
example : binary32Grid.encode false (2^277) = 2139095040 := by decide +kernel

-- binary32 0.1 stored as binary64 differs from directly rounding to binary64.
example : (FixedValue.mk 1 1).singleFrame = 0x3fb99999a0000000 := by decide +kernel
example : assignBinary ⟨1,1⟩ false = .ok 0x3fb999999999999a := by
  rw [assignDouble_ok]
  decide +kernel
example : (FixedValue.mk (-1) 1).singleFrame = 0xbfb99999a0000000 := by decide +kernel

private def emitAssignments : IO Unit := do
  emitPlannerChecks
  emitNumericChecks
  emitClockChecks
  emitRoundedChecks
  emitWireChecks
  let leaf (i bits : Int) := [-1,i,4,0,4,1,0,bits]
  let material (i : Int) := [2] ++ leaf i 32 ++ leaf i 64
  for n in ([-2147483649,-2147483648,2147483647,2147483648] : List Int) do
    let some p := assignmentProgram variants readRef recordTarget
        (recordValue [.null,numbered 7,numbered n])
      | throw (IO.userError "missing nested record plan")
    let values := [none,some 7,some n]
    let some words := emitProgram variants values p | throw (IO.userError "missing record program")
    unless words == [1,1,0,1,3,0] ++ material 0 ++ material 1 ++ material 2 do
      throw (IO.userError "record word mismatch")
    emitSiteCheck s!"record list {n}" values words p
    let .ok [_,_,selected] := p.result | throw (IO.userError "nested selection failed")
    emitBagComparison ("LET a TYPED RECORD {x LIST<INT64|INT32>} = {x:[7," ++ toString n ++
        "]} RETURN a IS TYPED RECORD {x LIST<INT32>} AS v")
      "v boolean" "v::text" [toString (selected.member == some 2)] (request := true)
  for (n,drop) in ([(7,none),(2147483648,none),(2147483648,some 1)] : List (Int × Option Int)) do
    let some p := assignmentProgram pairCatalog readRef pairTarget
        (.list [numbered n,drop.elim .null numbered]) | throw (IO.userError "missing bounded plan")
    let some words := emitProgram pairCatalog [some n,drop] p | throw (IO.userError "missing bound program")
    unless words == [1,2,if drop.isSome then 1 else 0,1] ++ leaf 0 32 ++ [1,0,1,0,0] do
      throw (IO.userError "bound word mismatch")
    emitSiteCheck s!"bound {n} {drop.isSome}" [some n,drop] words p
  emitSiteCheck "first applicable failure" [none]
    [3,0,0,2,3,0,0,1024,2,0,0,2,1] firstErrors
  emitSiteCheck "failed partial writes" [none,none]
    [3,2,0,1,0,0,64,0,1,0,1,2,3,2,0,1,0,0,32768,0,1,0,1,65536,0,
       2,0,1,0,0,1024,2,1,0,1,1024,0] overwrite
  emitSiteCheck "nullability" [none] [1,0,0,2,1] (slotTrial 2 (some "22004"))
  emitSiteCheck "dynamic mismatch" [none] [1,0,0,64,3] (slotTrial 64 (some "22G03"))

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

private def emitPathAlternatives : IO Unit := do
  IO.println s!"SELECT gql.create_node('lean_direction') FROM generate_series(1, {engineGraph.nodes.length});"
  for edge in engineGraph.edges do
    IO.println s!"SELECT gql.create_edge('lean_direction', '{edge.src}', '{edge.dst}', {sqlText edge.label});"
  let leftArm : Pattern := {terms := [term "L"]}
  let otherArms : List (String × Pattern) := [
    ("(a)-[:L]->(b)", leftArm),
    ("(a)-[:Back]->()-[:Back]->(b)", {terms := [term "Back", term "Back"]}),
    ("(a)-[:L]->()<-[:L]-(b)",
      {terms := [term "L", ⟨{label := some "L", direction := .incoming}, .single, {}⟩]})]
  for (op, multiset) in [("|", false), ("|+|", true)] do
    for (rhs, rightArm) in otherArms do
      emitWitnesses s!"MATCH p = WALK (a)-[:L]->(b) {op} {rhs}"
        ((matchPathAlternatives engineGraph [leftArm, rightArm] multiset).map some)

private def emitBinaryBounds : IO Unit := do
  for n in ([-129, -128, -1, 0, 127, 128, 255, 256] : List Int) do
    let expected := s!"{fitsBinaryInteger true 8 n}:{fitsBinaryInteger false 8 n}"
    emitBagComparison
      s!"RETURN ({n}) IS TYPED INT8 AS x, ({n}) IS TYPED UINT8 AS y"
      "x boolean, y boolean" "x::text || ':' || y::text" [expected]

/-- Evaluate the same underlying paths as the typed-map regression. The
GQL expression and the observation of the SQL value are supplied separately. -/
private def typedGraph : Graph := {
  nodes := [⟨1, ["S"]⟩, ⟨2, ["M"]⟩, ⟨3, ["T"]⟩]
  edges := [⟨1, 1, 2, "R", true⟩, ⟨2, 2, 3, "R", true⟩, ⟨9, 1, 3, "R", true⟩]
}

private def tryInt (t : ScalarType) (v : Int) : Except String ScalarType :=
  if t == .int32Type && !fitsBinaryInteger true 32 v then .error "22003" else .ok t

private def emitTypedComparisons : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_typed ANY');
SELECT gql.request('USE lean_typed INSERT (:S {i:1})-[:R {x:1}]->(:M)-[:R {x:2}]->(:T {i:3})');
SELECT gql.request('USE lean_typed MATCH (s:S),(t:T) INSERT (s)-[:R {x:9}]->(t)');"
  let group : Term := ⟨{name := some "e", label := some "R"}, .bounded 1 2, {label := some "T"}⟩
  for (syntaxName, selector) in [("WALK", Selector.all), ("ALL SHORTEST", .allShortest),
      ("ANY SHORTEST", .anyShortest), ("SHORTEST 2 GROUPS", .shortestGroups 2),
      ("SHORTEST 2", .shortest 2)] do
    let pattern := { start := {label := some "S"}, terms := [group], selector : Pattern }
    for (inlineCond, postCond) in [(false, false), (true, false), (false, true)] do
      let candidates := matchPattern typedGraph pattern (inlineFilter := fun m =>
        some (!inlineCond || m.path.edges.all (· < 9)))
      let rows := selectWhere candidates (fun m => some (!postCond || m.path.length == 2))
      let inlineSql := if inlineCond then " WHERE e.x<9" else ""
      let postSql := if postCond then " WHERE COUNT(e.x)=2" else ""
      let expected := rows.map fun m =>
        let groupValues := mapGroup () (fun _ id => toString id) m.path.edges
        "[" ++ String.intercalate ", " groupValues ++ "]"
      emitBagComparison ("USE lean_typed MATCH " ++ syntaxName ++ " (a:S)-[e:R" ++ inlineSql ++
        "]->{1,2}(b:T)" ++ postSql ++ " RETURN COLLECT_LIST(e.x) AS v")
        "v jsonb" "v::text" expected (request := true)
  let types := orderedTypes [.float64Type, .int32Type]
  for v in ([-2147483649, -2147483648, 2147483647, 2147483648] : List Int) do
    let .ok selected := assignList tryInt "22G03" types [1, v]
      | throw (IO.userError "invalid assignment fixture")
    emitBagComparison s!"LET x TYPED LIST<INT32>|LIST<FLOAT> = [1,{v}] RETURN x IS TYPED LIST<FLOAT> AS v"
      "v boolean" "v::text" [toString (selected.all (· == .float64Type))] (request := true)
  let paths := matchPattern typedGraph {start := {label := some "S"}, terms := [group]}
  let accepted := paths.filter (fun m => m.path.edges.all (· < 9))
  let correlated := paths.map (fun m => toString (accepted.any (fun r => decide (m.path = r.path))))
  emitBagComparison ("USE lean_typed MATCH p = (s:S)-[e:R]->{1,2}(t:T) " ++
    "RETURN EXISTS { MATCH p = ()-[f:R WHERE f.x<9]->{1,2}() } AS v")
    "v boolean" "v::text" correlated (request := true)
  for offset in [0,1,2] do
    let page := pageRows paths (some fun a b => decide (a.path.length ≥ b.path.length)) offset (some 1)
    let hits := page.filter fun m => accepted.any (fun r => decide (m.path = r.path))
    emitBagComparison ("USE lean_typed MATCH p = (s:S)-[e:R]->{1,2}(t:T) ORDER BY PATH_LENGTH(p) DESC " ++
      s!"OFFSET {offset} LIMIT 1 " ++ "MATCH p = ()-[f:R WHERE f.x<9]->{1,2}() RETURN PATH_LENGTH(p) AS v")
      "v integer" "v::text" (hits.map (fun m => toString m.path.length)) (request := true)
  -- With one direct expensive edge and a cheaper two-hop path,
  -- filtering after selection would lose the second input row.
  IO.println "SELECT gql.request('USE lean_typed INSERT (:K {i:2}), (:K {i:9})');"
  let limits := [2,9]
  let ranked := limits.flatMap fun k =>
    matchPattern typedGraph {start := {label := some "S"}, terms := [group], selector := .allShortest}
      (inlineFilter := fun m => some (m.path.edges.all (· ≤ k)))
  emitBagComparison ("USE lean_typed MATCH (k:K) MATCH p = ALL SHORTEST " ++
    "(a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN PATH_LENGTH(p) AS v")
    "v integer" "v::text" (ranked.map (fun m => toString m.path.length)) (request := true)
  let weight := fun (m : Match) => m.path.edges.sum + m.path.length
  emitBagComparison ("USE lean_typed MATCH (a:S)-[e:R]->{1,2}(b:T) " ++
    "WHERE SUM(CAST(e.x AS INT))+COUNT(e.x)=5 RETURN COLLECT_LIST(e.x) AS v")
    "v jsonb" "v::text" ((paths.filter (fun m => weight m == 5)).map
      (fun m => "[" ++ String.intercalate ", " (m.path.edges.map toString) ++ "]")) (request := true)
  let top := pageRows paths (some fun a b => decide (weight a ≥ weight b)) 0 (some 1)
  emitBagComparison ("USE lean_typed MATCH p = (a:S)-[e:R]->{1,2}(b:T) " ++
    "ORDER BY SUM(CAST(e.x AS INT))+COUNT(e.x) DESC LIMIT 1 MATCH (b:T) RETURN PATH_LENGTH(p) AS v")
    "v integer" "v::text" (top.map (fun m => toString m.path.length)) (request := true)
  emitBagComparison ("USE lean_typed MATCH (leg = (a:S)-[e:R]->{1,2}(b:T)) " ++
    "WHERE EXISTS { MATCH leg = ()-[f:R WHERE f.x<9]->{1,2}() } RETURN PATH_LENGTH(leg) AS v")
    "v integer" "v::text" (accepted.map (fun m => toString m.path.length)) (request := true)
  -- SR 4 excludes syntactic nesting. A later statement or an outer
  -- SELECT can aggregate the projected results from a separate scope.
  let total := (paths.map weight).sum
  emitBagComparison ("USE lean_typed MATCH (a:S)-[e:R]->{1,2}(b:T) " ++
    "RETURN SUM(CAST(e.x AS INT))+COUNT(e.x) AS h NEXT RETURN SUM(h) AS v GROUP BY ()")
    "v numeric" "v::text" [toString total] (request := true)
  IO.println "SET pg_gql.legacy_select_grouping = off;"
  let selectCounts := "USE lean_typed SELECT SUM(h) AS v FROM { SELECT COUNT(e.x) AS h " ++
    "FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b:T) }"
  let source := " FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b:T)"
  for suffix in [""," GROUP BY ()"] do
    emitBagComparison (selectCounts ++ suffix)
      "v numeric" "v::text" (paths.map fun m => toString m.path.length) (request := true)
    emitBagComparison ("USE lean_typed SELECT COUNT(*) AS v" ++ source ++ suffix)
      "v bigint" "v::text" (paths.map fun _ => "1") (request := true)
    emitBagComparison ("USE lean_typed SELECT COUNT(*) AS v" ++ source ++ " WHERE FALSE" ++ suffix)
      "v bigint" "v::text" [] (request := true)
  IO.println "SET pg_gql.legacy_select_grouping = on;"
  emitBagComparison selectCounts "v numeric" "v::text"
    [toString (paths.map (fun m => m.path.length)).sum] (request := true)
  IO.println "RESET pg_gql.legacy_select_grouping;"
  IO.println "SELECT gql.request('USE lean_typed MATCH (k:K) DELETE k');"

  IO.println "SELECT gql.execute_ddl('CREATE GRAPH lean_endpoints {
    NODE TYPE S LABEL S {}, NODE TYPE T LABEL T {},
    DIRECTED EDGE TYPE R LABEL R {} CONNECTING (S TO T) }');
SELECT gql.request('USE lean_endpoints INSERT (:S)-[:R]->(:T)');"
  for (a,b) in [("S","T"),("T","S"),("S","S")] do
    let .ok (.ref _) := converted readEdge (.union [.ref (edgeTarget a b),.ref (edgeTarget "S" "T")])
        (.ref edgeKey) | throw (IO.userError "reference fallback failed")
    let hit := match assignRef readEdge (edgeTarget a b) edgeKey with
      | .ok _ => true
      | .error _ => false
    emitBagComparison ("USE lean_endpoints MATCH ()-[r:R]->() RETURN r IS TYPED DIRECTED EDGE LABEL R {} " ++
      s!"CONNECTING ({a} TO {b}) AS v") "v boolean" "v::text" [toString hit] (request := true)
  IO.println "SELECT gql.request('DROP GRAPH lean_endpoints');"
  let recordList (tag : ScalarType) := ConstructedType.list none (.record [("i",.scalar tag)])
  for n in ([-2147483649, -2147483648, 2147483647, 2147483648] : List Int) do
    let item (i : Int) := ConstructedValue.record [("i", .integer i .int64Type)]
    let .ok (.list [.record [("i",.integer 1 t)],.record [("i",.integer m u)]]) :=
        converted readRef (.union [recordList .int64Type,recordList .int32Type]) (.list [item 1,item n])
      | throw (IO.userError "recursive assignment failed")
    unless t == u && m == n do throw (IO.userError "partial record conversion")
    emitBagComparison ("LET x TYPED LIST<RECORD {i INT64}>|LIST<RECORD {i INT32}> = [{i:1},{i:" ++
      toString n ++ "}] RETURN x IS TYPED LIST<RECORD {i INT32}> AS v")
      "v boolean" "v::text" [toString (t == .int32Type)] (request := true)
    let .ok (.list [.integer 1 first,.integer _ second]) := converted readRef
        (.list (some 2) (.union [.scalar .int64Type,.scalar .int32Type]))
        (.list [.integer 1 .int64Type,.integer n .int64Type,.null])
      | throw (IO.userError "per-element conversion or truncation failed")
    unless first == .int32Type && second == t do throw (IO.userError "wrong per-element precedence")
    emitBagComparison ("LET x TYPED LIST<INT64|INT32> = [1," ++ toString n ++
      "] RETURN x IS TYPED LIST<INT32> AS v")
      "v boolean" "v::text" [toString (second == .int32Type)] (request := true)
  let prior (n : Nat) := if n == 1 then 1 else 3
  let .ok after := setProperties prior [(1, fun row => row 3), (3, fun row => row 1)]
    | throw (IO.userError "two distinct sites should not conflict")
  emitBagComparison "USE lean_typed MATCH WALK (a:S)-[e:R]->{2}(b:T) SET a.i=b.i,b.i=a.i RETURN a.i AS x,b.i AS y"
    "x gql.property_scalar,y gql.property_scalar"
    "gql._property_frame_to_jsonb(x)::text || ':' || gql._property_frame_to_jsonb(y)::text"
    [s!"{after 1}:{after 3}"] (request := true)
  for (low, label) in [(0,"Z"), (1,"Z"), (1,"R")] do
    let segment : Term := ⟨{name := some "e", label := some label}, .bounded low 2, {}⟩
    let pattern : Pattern := {start := {label := some "S"}, terms := [segment]}
    let paths := matchPattern typedGraph pattern
    let groups := if paths.isEmpty then [none] else paths.map (fun m => some m.path.edges)
    let expected := groups.map fun g =>
      match horizontalAll (fun id => some (toString id)) g with
      | none => "NULL"
      | some xs => "[" ++ String.intercalate ", " (xs.map (·.getD "null")) ++ "]"
    emitBagComparison ("USE lean_typed SELECT COLLECT_LIST(e.x) AS v FROM CURRENT_GRAPH " ++
      "OPTIONAL MATCH (a:S)-[e:" ++ label ++ "]->{" ++ toString low ++ ",2}(b)")
      "v jsonb" "coalesce(v::text,'NULL')" expected (request := true)
  let pathsToT := matchPattern typedGraph {start := {label := some "S"}, terms := [group]}
  let rows := typedGraph.nodes.map fun n => toString (pathsToT.any fun m => m.path.length == 2 &&
    m.path.nodes.head? == some n.id)
  emitBagComparison ("USE lean_typed MATCH (a) RETURN EXISTS { MATCH (a)-[e:R]->{1,2}(b:T) " ++
    "WHERE COUNT(e.x)=2 } AS v") "v boolean" "v::text" rows (request := true)
  let removed := removeProperties (fun i => some (prior i)) [1]
  emitBagComparison "USE lean_typed MATCH (a:S)-[e:R]->{2}(b:T) REMOVE a.i RETURN a.i IS NULL AS v"
    "v boolean" "v::text" [toString (removed 1).isNone] (request := true)
  IO.println "SELECT gql.request('DROP GRAPH lean_typed');"

def main (args : List String) : IO Unit := do
  if args == ["--type-probe"] then return ← emitOrderProbe
  IO.println "CREATE EXTENSION pg_gql;\nSELECT gql.create_graph('lean_direction');"
  emitAssignments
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
  emitPathAlternatives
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
  emitBinaryBounds
  emitTypedComparisons
