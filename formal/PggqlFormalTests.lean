import PggqlFormal

open PggqlFormal

private def hopImageEdges : List Edge :=
  [⟨10,1,2,"",true⟩,⟨11,1,2,"",false⟩,⟨12,1,1,"",true⟩,⟨13,3,1,"",false⟩,⟨14,2,3,"",true⟩]

example : eitherHopImages 1 hopImageEdges =
    [⟨10,1,2,2⟩,⟨11,1,2,2⟩,⟨12,1,1,1⟩,⟨13,3,1,3⟩] := by decide

example : eitherHopImages 2 hopImageEdges =
    [⟨14,2,3,3⟩,⟨10,1,2,1⟩,⟨11,1,2,1⟩] := by decide

example : eitherHopImages 4 hopImageEdges = [] := by decide

example : (eitherHopImages 1 (hopImageEdges ++ hopImageEdges)).length = 8 := by decide

example : (eitherExpansion hopImageEdges [⟨8,[⟨99,1⟩]⟩,⟨8,[⟨99,1⟩]⟩]).map
    (fun path => (path.nodes,path.edges)) =
    [([8,1,2],[99,10]),([8,1,2],[99,11]),([8,1,1],[99,12]),([8,1,3],[99,13]),
     ([8,1,2],[99,10]),([8,1,2],[99,11]),([8,1,1],[99,12]),([8,1,3],[99,13])] := by decide

example : (repeatEitherExpansion hopImageEdges 2 ⟨1,[]⟩).length = 12 := by decide

example : repeatEitherExpansion hopImageEdges 0 ⟨1,[]⟩ = [⟨1,[]⟩] := rfl

example : outgoingHopImages 1 hopImageEdges = [⟨10,1,2,2⟩,⟨12,1,1,1⟩] := by decide

example : outgoingHopImages 3 hopImageEdges = [] := by decide

example :
    ((outgoingHopImages 1 (hopImageEdges.map fun e => {e with directed := true})).map
      (·.extend ⟨1,[]⟩)).map (fun p => (p.nodes,p.edges)) =
      [([1,2],[10]),([1,2],[11]),([1,1],[12])] := by decide

#guard (match selectColumnLayout [("z",16),("a",23)] with
  | .ok columns => columns == [("a",23,2),("z",16,1)]
  | .error _ => false)

#guard (match selectColumnLayout [("z",16),("a",23),("z",1184)] with
  | .error code => code == "42000"
  | .ok _ => false)

example : readSelectSource "a" [[("a",23,2),("z",16,1)]] [[1,7]] = some (23,7) := by decide

example : readSelectSource "a" [[("a",23,2)],[("a",1184,1)]] [[some 1,none],[some 7]] =
    some (23,(none : Option Int)) := by decide

example : readSelectSource "b" [[("a",23,1)],[("b",1184,1)]] [[some 1],[some 7]] =
    some (1184,(some (7 : Int))) := by decide

example : readSelectSource "unprojected" [[("a",23,1)],[("b",1184,1)]] [[some 1,some 2],[some 7]] =
    (none : Option (Nat × Option Int)) := by decide

example : projectSelectOccurrences [[("a",23,1)],[("a",1184,1),("b",16,2)]]
    [[some 7,some 1]] ["a","b"] [[none],[none],[some 2]] =
      [[some (23,none),some (16,some 1)],[some (23,none),some (16,some 1)],
       [some (23,some (2 : Int)),some (16,some 1)]] := by decide

example :
    restoreSelectHeading [("a",16),("outer_only",1184)] [("z",1700),("private_a",23)]
      [some "z",some "a"] true =
        ([("outer_only",1184)],[("z",1700),("a",23)],true) := by decide

example :
    restoreSelectHeading [("outer_only",1184)] [("a",23)] [some "a"] false =
      ([("outer_only",1184)],[("a",23)],false) := by decide

example :
    restoreSelectHeading [("other",16)] [("z",1700)] [none] true =
      ([("other",16)],[("z",1700)],true) := by decide

private def restoredNullHeading :=
  restoreSelectHeading [("a",16),("outer_only",1184)] [("z",1700),("private_a",23)]
    [some "z",some "a"] true

#guard (match selectColumnLayout restoredNullHeading.2.1 with
  | .ok localLayout => readSelectSource "a" [localLayout,[("a",16,1)]]
      [[some (2 : Int),none],[some 1]] == some (23,none)
  | .error _ => false)

private def scopeRankShort (edge : Id) : Match := ⟨⟨1,[⟨edge,2⟩]⟩,[]⟩
private def scopeRankLong : Match := ⟨⟨1,[⟨20,3⟩,⟨21,2⟩]⟩,[]⟩
private def scopeRankMatches : List Match := [scopeRankShort 10,scopeRankShort 11,scopeRankLong]

private def scopeRankPredicate (input : Nat × Nat) (candidate : Match) : RankEligibility :=
  if input.1 = 0 then ⟨[77],.error "22012"⟩
  else ⟨if candidate.path.edges = [10] then [1004] else [],
    .ok (if input.1 = 3 then none else some (input.1 = 1 || candidate.path.length == 2))⟩

example :
    let result := completeRankedNext ({} : RankPage Nat) [1,1,2] false scopeRankMatches scopeRankPredicate
    result.warnings = [1004,1004,1004] ∧
    result.result.toOption = some
      [((1,1),scopeRankShort 10),((1,1),scopeRankShort 11),((1,2),scopeRankShort 10),
        ((1,2),scopeRankShort 11),((2,3),scopeRankLong)] := by decide +kernel

example :
    let result := terminalRankPage {limit := some 0}
      (completeRankedNext ({offset := 1} : RankPage Nat) [0,1,1] false scopeRankMatches scopeRankPredicate)
    result.warnings = [1004,1004] ∧ result.result = .ok [] := by constructor <;> rfl

example :
    let result := terminalRankPage {limit := some 0}
      (completeRankedNext ({} : RankPage Nat) [1,1,0,1] false scopeRankMatches scopeRankPredicate)
    result.warnings = [1004,1004,77] ∧ result.result = .error "22012" := by constructor <;> rfl

example :
    let result := completeRankedNext ({} : RankPage Nat) [3] false scopeRankMatches scopeRankPredicate
    result.warnings = [1004] ∧ result.result = .ok [] := by constructor <;> rfl

example :
    let result := completeRankedNext ({limit := some 0} : RankPage Nat) [0,1]
      false scopeRankMatches scopeRankPredicate
    result.warnings = [] ∧ result.result = .ok [] := by constructor <;> rfl

private def scopedPagedWarning :=
  terminalRankPage {limit := some 0} (completeRankedNext
    ({order := some (fun a b => a >= b),limit := some 2} : RankPage Nat)
    [0,1,1] false scopeRankMatches scopeRankPredicate)

#guard scopedPagedWarning.warnings == [1004,1004] && scopedPagedWarning.result.toOption == some []

private def scopedRankDedup :=
  completeRankedNext ({} : RankPage Nat) [1] true (scopeRankShort 10 :: scopeRankMatches) scopeRankPredicate

#guard scopedRankDedup.warnings == [1004,1004] &&
  scopedRankDedup.result.toOption == some [((1,1),scopeRankShort 10),((1,1),scopeRankShort 11)]

private def scopedEitherGraph : Graph :=
  ⟨[⟨1,[]⟩,⟨2,[]⟩,⟨3,[]⟩],
   [⟨10,1,2,"short",true⟩,⟨11,1,2,"short",true⟩,⟨20,1,3,"long",true⟩,⟨21,2,3,"long",false⟩]⟩

private def scopedEitherMatches : List Match :=
  let seed : Path := ⟨1,[]⟩
  let paths := repeatEitherExpansion scopedEitherGraph.edges 1 seed ++
    repeatEitherExpansion scopedEitherGraph.edges 2 seed
  paths.map fun path => ⟨path,[]⟩

private def scopedEitherRun :=
  completeRankedNext ({} : RankPage Nat) [2,1] false scopedEitherMatches
    (fun occurrence candidate => ⟨[],.ok (some (candidate.path.finish == 2 &&
      (occurrence.1 == 1 || candidate.path.length == 2)))⟩)
#guard (scopedEitherRun.result.toOption.map (List.map fun (occurrence,candidate) =>
  (occurrence.1,candidate.path.edges))) == some [(2,[20,21]),(1,[10]),(1,[11])]

section
set_option exponentiation.threshold 4096
set_option maxRecDepth 8192

private def rankBinaryTwo53 : SignedMagnitude := ⟨false,2^(53+1074)⟩
private def rankBinaryTenth : SignedMagnitude := ⟨false,7205759403792794 * 2^(1074-56)⟩

example : rankBinaryTwo53.bits = 0x4340000000000000 ∧ rankBinaryTenth.bits = 0x3fb999999999999a := by
  decide +kernel

example :
    rankNumericDecision Ordering.isGE (.number (.binary64 rankBinaryTwo53)) (.int8 9007199254740993) =
      .ok (some false) ∧
    rankNumericDecision Ordering.isGE (.number (.exact ⟨9007199254740993,0⟩)) (.float8 rankBinaryTwo53) =
      .ok (some true) := by constructor <;> rfl

example :
    rankNumericDecision Ordering.isGE (.number (.exact ⟨1,1⟩)) (.float8 rankBinaryTenth) = .ok (some false) ∧
    rankNumericDecision Ordering.isGE (.number (.binary64 rankBinaryTenth)) (.numeric ⟨1,1⟩) = .ok (some true) ∧
    rankNumericDecision Ordering.isGE (.number (.binary64 ⟨true,rankBinaryTenth.units⟩)) (.numeric ⟨-1,1⟩) =
      .ok (some false) := by exact ⟨rfl,rfl,rfl⟩

example :
    packRankNumericSource (.int8 (-2147483648)) = some (.exact ⟨-2147483648,0⟩) ∧
    packRankNumericSource (.int8 2147483647) = some (.integer 2147483647) ∧
    packRankNumericSource (.int8 2147483648) = some (.exact ⟨2147483648,0⟩) := by exact ⟨rfl,rfl,rfl⟩

private def rankNumericCandidate (edge : Id) : Match := ⟨⟨1,[⟨edge,2⟩]⟩,[]⟩

private def rankNumericExampleProperty (candidate : Match) : RankNumericProperty :=
  if candidate.path.edges = [10] then .number (.exact ⟨9007199254740993,0⟩)
  else if candidate.path.edges = [11] then .number (.binary64 rankBinaryTwo53)
  else .incompatible

example :
    let result := completeRankedNext ({} : RankPage Nat) [1,1,2] false
      [rankNumericCandidate 10,rankNumericCandidate 11]
      (rankNumericEligibility Ordering.isGE rankNumericExampleProperty fun occurrence =>
        if occurrence.1 = 1 then .int8 9007199254740993 else .float8 rankBinaryTwo53)
    result.result = .ok [((1,1),rankNumericCandidate 10),((1,2),rankNumericCandidate 10),
      ((2,3),rankNumericCandidate 10),((2,3),rankNumericCandidate 11)] := by rfl

private def rankNumericExampleSource (occurrence : Nat × Nat) : RankNumericSource :=
  if occurrence.1 = 0 then .null none
  else if occurrence.1 = 1 then .null (some 20)
  else .int8 9007199254740993

private def rankNumericExamplePage (limit : Nat) :=
  terminalRankPage {limit := some 0}
    (completeRankedNext ({limit := some limit} : RankPage Nat)
      [0,1,2] false [rankNumericCandidate 12]
      (rankNumericEligibility Ordering.isGE rankNumericExampleProperty rankNumericExampleSource))

example :
    (rankNumericExamplePage 2).warnings = [] ∧
    (rankNumericExamplePage 2).result.toOption = some [] ∧
    (match (rankNumericExamplePage 3).result with | .error status => some status | .ok _ => none) =
      some "22G04" := by decide +kernel

end

private def rankInlineShort : Match := ⟨⟨1,[⟨10,2⟩]⟩,[]⟩
private def rankInlineLong : Match := ⟨⟨1,[⟨20,3⟩,⟨21,2⟩]⟩,[]⟩

private def rankInlineTestFields (candidate : Match) : RowFields :=
  rankInlineEndpointFields "a" "b" candidate ++
    [("via",some (if candidate.path.length = 1 then 1 else 3))]

private def rankInlineTestOuter (m : Nat) : RowFields :=
  [("a",some 17),("b",some 18),("m",if m = 0 then none else some m)]

private def rankInlineTestRefs : List String := ["a","b","via"]

private def rankInlineTestChild (record : RowFields) : ReturnTrace RowFields :=
  let condition : Option Bool := do
    let m ← (record.lookup "m").join
    let a ← (record.lookup "a").join
    let b ← (record.lookup "b").join
    let via ← (record.lookup "via").join
    pure (a == 1 && b == 2 && (m == 1 || via == 3))
  ⟨[],.ok (selectWhere [[("projected",some 0)]] fun _ => condition)⟩

example :
    let record := predicateRecord (rankInlineTestOuter 0) (rankInlineTestFields rankInlineLong) rankInlineTestRefs
    record.lookup "a" = some (some 1) ∧ record.lookup "b" = some (some 2) ∧
    record.lookup "m" = some none ∧ (rankInlineTestChild record).result = .ok [] := by exact ⟨rfl,rfl,rfl,rfl⟩

example :
    (rankInlineExistsResult ⟨[],.ok [[("projected",some 0)]]⟩).decision = .ok (some true) ∧
    (rankInlineExistsResult ⟨[],.ok [[("projected",none)]]⟩).decision = .ok (some true) ∧
    (rankInlineExistsResult ⟨[],.ok []⟩).decision = .ok (some false) ∧
    (rankInlineExistsResult ⟨[],.ok (selectWhere [[]] fun _ => some false)⟩).decision = .ok (some false) ∧
    (rankInlineExistsResult ⟨[],.ok (selectWhere [[]] fun _ => none)⟩).decision = .ok (some false) := by
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

example :
    let result := completeRankedNext ({} : RankPage Nat) [1,1,2,0] false [rankInlineShort,rankInlineLong]
      (rankInlineExists rankInlineTestOuter rankInlineTestFields rankInlineTestRefs rankInlineTestChild)
    result.warnings = [] ∧ result.result = .ok
      [((1,1),rankInlineShort),((1,2),rankInlineShort),((2,3),rankInlineLong)] := by constructor <;> rfl

private def rankInlineWarningChild (record : RowFields) : ReturnTrace RowFields :=
  if record.lookup "m" = some (some 2) then ⟨[22012],.error "22012"⟩
  else ⟨[1004],.ok [[("projected",none)]]⟩

private def rankInlineTestPage (limit : Nat) :=
  terminalRankPage {limit := some 0}
    (completeRankedNext ({limit := some limit} : RankPage Nat) [1,1,2] false [rankInlineShort]
      (rankInlineExists rankInlineTestOuter rankInlineTestFields rankInlineTestRefs rankInlineWarningChild))

example :
    (rankInlineTestPage 0).warnings = [] ∧ (rankInlineTestPage 0).result = .ok [] ∧
    (rankInlineTestPage 2).warnings = [1004,1004] ∧ (rankInlineTestPage 2).result = .ok [] ∧
    (rankInlineTestPage 3).warnings = [1004,1004,22012] ∧ (rankInlineTestPage 3).result = .error "22012" := by
  exact ⟨rfl,rfl,rfl,rfl,rfl,rfl⟩

private def rankInlineLongError (record : RowFields) : ReturnTrace RowFields :=
  if record.lookup "via" = some (some 3) then ⟨[],.error "22012"⟩ else ⟨[1004],.ok [[]]⟩

example :
    let result := terminalRankPage {limit := some 0}
      (completeRankedNext ({} : RankPage Nat) [1] false [rankInlineShort,rankInlineLong]
        (rankInlineExists rankInlineTestOuter rankInlineTestFields rankInlineTestRefs rankInlineLongError))
    result.warnings = [1004] ∧ result.result = .error "22012" := by constructor <;> rfl

section
set_option exponentiation.threshold 4096
set_option maxRecDepth 8192
set_option maxHeartbeats 2000000

private abbrev MandatoryMatrixSample := Option MandatoryScalar × Option (Nat × Nat)

private def mandatoryMatrixSamples : List MandatoryMatrixSample :=
  [(none,none),
   (some (.number (.integer (-1))),some (0,1)),
   (some (.number (.integer 0)),some (0,2)),
   (some (.number (.binary64 ⟨true,0⟩)),some (0,2)),
   (some (.number (.exact ⟨1,1⟩)),some (0,3)),
   (some (.number (.binary64 ⟨false,7205759403792794 * 2^(1074-56)⟩)),some (0,4)),
   (some (.number (.exact ⟨9007199254740992,0⟩)),some (0,5)),
   (some (.number (.binary64 ⟨false,2^(53+1074)⟩)),some (0,5)),
   (some (.number (.exact ⟨9007199254740993,0⟩)),some (0,6)),
   (some (.number (.binary64 ⟨false,9007199254740994 * 2^1074⟩)),some (0,7)),
   (some (.truth false),some (1,0)),
   (some (.truth true),some (1,1)),
   (some (.text ['a','\x00','b']),some (2,0)),
   (some (.text ['a','\x00','c']),some (2,1))]

private def mandatoryMatrixRoutes : List (MandatoryCompareSite × MandatoryCompareOp) :=
  [(.projection,.eq),(.projection,.ne),(.projection,.lt),(.projection,.le),(.projection,.gt),
    (.projection,.ge),(.filter,.lt)]

private def mandatoryMatrixExpected (op : MandatoryCompareOp) (left right : Option (Nat × Nat)) :
    Except String (Option Bool) :=
  match left,right with
  | some (a,i),some (b,j) =>
    if a != b then .error "22G04" else .ok (some (match op with
      | .eq => i == j
      | .ne => i != j
      | .lt => decide (i < j)
      | .le => decide (i ≤ j)
      | .gt => decide (i > j)
      | .ge => decide (i ≥ j)))
  | _,_ => .ok none

private abbrev MandatoryMatrixEvent := MandatoryMatrixSample × MandatoryMatrixSample ×
  MandatoryCompareSite × MandatoryCompareOp

private def mandatoryMatrixCases : List MandatoryMatrixEvent :=
  mandatoryMatrixSamples.flatMap fun left => mandatoryMatrixSamples.flatMap fun right =>
    mandatoryMatrixRoutes.map fun (site,op) => (left,right,site,op)

private def mandatoryMatrixActual (event : MandatoryMatrixEvent) : Except String (List (Option Bool)) :=
  let (left,right,site,op) := event
  mandatoryComparisonResult site op left.1 right.1

private def mandatoryMatrixMatches (event : MandatoryMatrixEvent) : Bool :=
  let (left,right,site,op) := event
  match mandatoryMatrixActual event,mandatoryMatrixExpected op left.2 right.2 with
  | .error actual,.error expected => actual == expected
  | .ok actual,.ok expected =>
    match site with
    | .projection => actual == [expected]
    | .filter => actual == (if expected = some true then [some true] else [])
  | _,_ => false

private def mandatoryMatrixIncompatible (event : MandatoryMatrixEvent) : Bool :=
  match mandatoryMatrixActual event with
  | .error "22G04" => true
  | _ => false

example : mandatoryMatrixCases.length = 1372 ∧
    (mandatoryMatrixCases.filter mandatoryMatrixIncompatible).length = 560 := by decide +kernel

#guard mandatoryMatrixCases.all mandatoryMatrixMatches

private def mandatoryMatrixPairs : List (Option MandatoryScalar × Option MandatoryScalar) :=
  [(none,some (.truth true)),(some (.truth false),some (.truth true)),
    (some (.truth false),some (.truth true)),(some (.truth true),some (.truth false))]

example :
    (mandatoryComparisonScan .projection .lt mandatoryMatrixPairs).result = .ok [none,some true,some true,some false] ∧
    (mandatoryComparisonScan .filter .lt mandatoryMatrixPairs).result = .ok [some true,some true] := by
  exact ⟨rfl,rfl⟩

example :
    let incompatible : Option MandatoryScalar × Option MandatoryScalar :=
      (some (.truth true),some (.number (.integer 1)))
    (mandatoryComparisonScan .projection .lt (mandatoryMatrixPairs ++ [incompatible])).result = .error "22G04" ∧
    (mandatoryComparisonScan .filter .lt (mandatoryMatrixPairs ++ [incompatible])).result = .error "22G04" := by
  exact ⟨rfl,rfl⟩

end

private def fixedHeadingA : RefKey := ⟨1,.node,2,0⟩
private def fixedHeadingB : RefKey := ⟨1,.node,3,0⟩
private def fixedHeadingOtherGraph : RefKey := ⟨2,.node,2,0⟩
private def fixedHeadingEdge : RefKey := ⟨1,.edge,2,0⟩
private def fixedHeadingOne : FixedMatchHeader := [("a",.node)]
private def fixedHeadingAOnly : FixedMatchRow := [("a",some fixedHeadingA)]
private def fixedHeadingNull : FixedMatchRow := [("a",none)]

example :
    fixedMatchLiteral [] fixedHeadingOne [[]] [fixedHeadingAOnly] = .error .conformanceRestriction ∧
    fixedMatchObserved [] fixedHeadingOne [[]] [fixedHeadingAOnly] = .ok [fixedHeadingAOnly] ∧
    fixedMatchLiteral [] fixedHeadingOne [[]] [] = .error .conformanceRestriction ∧
    fixedMatchObserved [] fixedHeadingOne [[]] [] = .ok [] := by exact ⟨rfl,rfl,rfl,rfl⟩

example :
    fixedMatchLiteral fixedHeadingOne fixedHeadingOne [] [fixedHeadingAOnly] = .ok [] ∧
    fixedMatchObserved fixedHeadingOne fixedHeadingOne [] [fixedHeadingAOnly] = .ok [] ∧
    fixedMatchLiteral [] fixedHeadingOne [] [fixedHeadingAOnly] = .error .conformanceRestriction ∧
    fixedMatchObserved [] fixedHeadingOne [] [fixedHeadingAOnly] = .ok [] := by exact ⟨rfl,rfl,rfl,rfl⟩

example :
    fixedMatchLiteral fixedHeadingOne fixedHeadingOne
      [fixedHeadingNull,fixedHeadingAOnly] [fixedHeadingNull,fixedHeadingAOnly] = .ok [fixedHeadingAOnly] ∧
    fixedMatchObserved fixedHeadingOne fixedHeadingOne
      [fixedHeadingNull,fixedHeadingAOnly] [fixedHeadingNull,fixedHeadingAOnly] = .ok [fixedHeadingAOnly] := by
  exact ⟨rfl,rfl⟩

example :
    let leftHeading : FixedMatchHeader := [("a",.node),("b",.node)]
    let rightHeading : FixedMatchHeader := [("b",.node),("a",.node)]
    let left : FixedMatchRow := [("a",some fixedHeadingA),("b",some fixedHeadingB)]
    let right : FixedMatchRow := [("b",some fixedHeadingB),("a",some fixedHeadingA)]
    let wrong : FixedMatchRow := [("b",some fixedHeadingA),("a",some fixedHeadingA)]
    fixedMatchLiteral leftHeading rightHeading [left,left] [right,right,wrong] = .ok (List.replicate 4 right) ∧
    fixedMatchObserved leftHeading rightHeading [left,left] [right,right,wrong] = .ok (List.replicate 4 right) := by
  exact ⟨rfl,rfl⟩

example :
    let rightHeading : FixedMatchHeader := [("a",.node),("b",.node)]
    let right : FixedMatchRow := [("a",some fixedHeadingA),("b",some fixedHeadingB)]
    fixedMatchLiteral fixedHeadingOne rightHeading [fixedHeadingAOnly] [right] = .error .conformanceRestriction ∧
    fixedMatchObserved fixedHeadingOne rightHeading [fixedHeadingAOnly] [right] = .ok [right] ∧
    fixedMatchLiteral fixedHeadingOne [("b",.node)] [fixedHeadingAOnly] [[("b",some fixedHeadingB)]] =
      .error .conformanceRestriction ∧
    fixedMatchObserved fixedHeadingOne [("b",.node)] [fixedHeadingAOnly] [[("b",some fixedHeadingB)]] =
      .ok [right] := by exact ⟨rfl,rfl,rfl,rfl⟩

example :
    fixedMatchLiteral fixedHeadingOne fixedHeadingOne [fixedHeadingAOnly] [[("a",some fixedHeadingOtherGraph)]] =
      .ok [] ∧
    fixedMatchObserved fixedHeadingOne fixedHeadingOne [fixedHeadingAOnly] [[("a",some fixedHeadingOtherGraph)]] =
      .ok [] := by exact ⟨rfl,rfl⟩

/-- The runtime failure uses a row that violates its declared role.
The shared-role failure is static and holds even for empty bags. -/
example :
    fixedMatchLiteral fixedHeadingOne fixedHeadingOne [fixedHeadingAOnly] [[("a",some fixedHeadingEdge)]] =
      .error .incomparableRecord ∧
    fixedMatchLiteral fixedHeadingOne [("a",.edge)] [] [] = .error .conformanceRestriction ∧
    fixedMatchObserved fixedHeadingOne [("a",.edge)] [] [] = .error .sharedRole := by exact ⟨rfl,rfl,rfl⟩

section
set_option exponentiation.threshold 4096
set_option maxRecDepth 8192
set_option maxHeartbeats 2000000

private def fixedParameterSamples : List (FixedReadParameter ScalarType × MandatoryScalar) :=
  [(⟨.boolType,some (.truth true)⟩,.truth false),
   (⟨.decimalType,some (.number (.exact ⟨-2147483648,0⟩))⟩,.number (.integer (-2147483647))),
   (⟨.decimalType,some (.number (.exact ⟨90071992547409930150,4⟩))⟩,
      .number (.exact ⟨90071992547409930151,4⟩)),
   (⟨.float64Type,some (.number (.binary64 ⟨true,0⟩))⟩,
      .number (.binary64 ⟨false,1152921504606847 * 2^(1074-60)⟩)),
   (⟨.stringType,some (.text ['a','\x00','b'])⟩,.text ['a','b'])]

private def fixedParameterSampleObservations (sample : FixedReadParameter ScalarType × MandatoryScalar) :
    List Bool :=
  let (primary,other) := sample
  let args : FieldRow (FixedReadParameter ScalarType) := [("unused",⟨primary.declared,some other⟩),("p",primary)]
  let rows : List (Nat × Option MandatoryScalar) := [(1,primary.scalar),(2,primary.scalar),(3,some other),(4,none)]
  match fixedParameterRead (fun a b => decide (a = b)) [] args "p" (fun entry =>
    let matching := (fixedParameterWhere entry Prod.snd rows).result.toOption
    let reversed := rows.filterMap (fun row =>
      if (fixedParameterEquality entry row.2 false).toOption = some (some true) then some row.1 else none)
    let unknown := (fixedParameterScan entry Prod.snd rows fun row test =>
      [(row.1,test.isNone)]).result.toOption
    let child := rows.map (fun row => ((fixedParameterChildExists entry Prod.snd [row]).decision).toOption)
    let repeated := rows.map (fun row => (fixedParameterRepeated entry row.2).toOption)
    [(matching.map (List.map Prod.fst) == some [1,2]), reversed == [1,2],
     unknown == some [(1,false),(2,false),(3,false),(4,true)],
     child == [some (some true),some (some true),some (some false),some (some false)],
     repeated == [some (some true),some (some true),some (some false),some none]]) with
  | some (declared,observations) => if declared = primary.declared then observations else []
  | none => []

example :
    let observed := fixedParameterSamples.flatMap fixedParameterSampleObservations
    observed.length = 25 ∧ observed.all id = true := by decide +kernel

private def fixedParameterTypedNull : FixedReadParameter ScalarType := ⟨.float64Type,none⟩

example :
    let allowed := fun a b : ScalarType => decide (a = b)
    let args := [("p",fixedParameterTypedNull)]
    fixedParameterRead allowed [("p",.float64Type)] args "p" (fun x => x.scalar.isNone) = some (.float64Type,true) ∧
    fixedParameterRead allowed [("p",.boolType)] args "p" (fun x => x.scalar.isNone) = none ∧
    fixedParameterRead allowed [("p",.float64Type)] [] "p" (fun x => x.scalar.isNone) = none := by
  exact ⟨rfl,rfl,rfl⟩

private def fixedParameterScaleProbe (entry : FixedReadParameter ScalarType) : Option Nat :=
  match entry.scalar with | some (.number (.exact x)) => some x.scale | _ => none

private def fixedParameterFloatProbe (entry : FixedReadParameter ScalarType) : Option Nat :=
  match entry.scalar with | some (.number (.binary64 x)) => some x.bits | _ => none

example :
    let amount : FixedReadParameter ScalarType := ⟨.decimalType,some (.number (.exact ⟨90071992547409930150,4⟩))⟩
    let negativeZero : FixedReadParameter ScalarType := ⟨.float64Type,some (.number (.binary64 ⟨true,0⟩))⟩
    fixedParameterRead (fun _ _ => true) [] [("d",amount)] "d" fixedParameterScaleProbe =
      some (.decimalType,some 4) ∧
    fixedParameterRead (fun _ _ => true) [] [("f",negativeZero)] "f" fixedParameterFloatProbe =
      some (.float64Type,some 0x8000000000000000) := by exact ⟨rfl,rfl⟩

example :
    let entry : FixedReadParameter ScalarType := ⟨.boolType,some (.truth true)⟩
    let rows := [some (.truth true),some (.truth true),none]
    (fixedParameterWhere entry id rows).result = .ok [some (.truth true),some (.truth true)] ∧
    (fixedParameterChildExists entry id [none]).decision = .ok (some false) := by exact ⟨rfl,rfl⟩

end

section
set_option exponentiation.threshold 4096
set_option maxRecDepth 8192

example :
    signedCharacterCast .int32 (some (.exact ⟨25,1⟩)) = .ok (some 3) ∧
    signedCharacterCast .int64 (some (.exact ⟨-25,1⟩)) = .ok (some (-3)) ∧
    signedCharacterCast .int8 (some (.exact ⟨5,1⟩)) = .ok (some 1) ∧
    signedCharacterCast .int64 (some (.binary64 ⟨true,0⟩)) = .ok (some 0) := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example :
    signedCharacterCast .int32 (some (.exact ⟨214748364749999999,8⟩)) = .ok (some 2147483647) ∧
    signedCharacterCast .int32 (some (.exact ⟨-214748364849999999,8⟩)) = .ok (some (-2147483648)) ∧
    signedCharacterCast .int32 (some (.exact ⟨21474836475,1⟩)) = .error "22003" ∧
    signedCharacterCast .int32 (some (.exact ⟨-21474836485,1⟩)) = .error "22003" ∧
    signedCharacterCast .int32 (some (.binary64 ⟨false,4294967295 * 2^1073⟩)) = .error "22003" := by
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

example :
    signedCharacterCast .int64 (some (.exact ⟨922337203685477580749,2⟩)) = .ok (some 9223372036854775807) ∧
    signedCharacterCast .int64 (some (.exact ⟨-922337203685477580849,2⟩)) = .ok (some (-9223372036854775808)) ∧
    signedCharacterCast .int64 (some (.binary64 ⟨false,9223372036854774784 * 2^1074⟩)) =
      .ok (some 9223372036854774784) ∧
    signedCharacterCast .int64 (some (.binary64 ⟨false,2^(63+1074)⟩)) = .error "22003" ∧
    signedCharacterCast .int64 (some (.binary64 ⟨true,2^(63+1074)⟩)) = .ok (some (-9223372036854775808)) := by
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

example :
    signedCharacterCast .int8 (some (.exact ⟨-128,0⟩)) = .ok (some (-128)) ∧
    signedCharacterCast .int8 (some (.exact ⟨1275,1⟩)) = .error "22003" ∧
    signedCharacterCast .int8 (some (.exact ⟨-1285,1⟩)) = .error "22003" ∧
    signedCharacterCast .int32 none = .ok none ∧ signedCharacterCast .int64 none = .ok none := by
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

example :
    signedCharacterCast .int64 (some (.binary64 ⟨false,5 * 2^1073⟩)) = .ok (some 3) ∧
    signedCharacterCast .int64 (some (.binary64 ⟨true,5 * 2^1073⟩)) = .ok (some (-3)) := by
  exact ⟨rfl,rfl⟩

end

section
set_option maxRecDepth 2048

example :
    recognizedIntegerCharacterCast false .int8 none = .ok none ∧
    recognizedIntegerCharacterCast false .int8 (some (.plus,.ok (.exact ⟨0,0⟩))) = .error "22018" ∧
    recognizedIntegerCharacterCast false .int64 (some (.minus,.error "22003")) = .error "22018" ∧
    recognizedIntegerCharacterCast false .int64 (some (.absent,.error "22018")) = .error "22018" ∧
    recognizedIntegerCharacterCast true .int8 (some (.minus,.ok (.exact ⟨-25,1⟩))) = .ok (some (-3)) := by
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

example :
    recognizedIntegerCharacterCast false .int8 (some (.absent,.ok (.exact ⟨255499,3⟩))) =
      .ok (some 255) ∧
    recognizedIntegerCharacterCast false .int8 (some (.absent,.ok (.exact ⟨2555,1⟩))) = .error "22003" ∧
    recognizedIntegerCharacterCast false .int64 (some (.absent,.ok (.exact ⟨1844674407370955161549,2⟩))) =
      .ok (some 18446744073709551615) ∧
    recognizedIntegerCharacterCast false .int64 (some (.absent,.ok (.exact ⟨184467440737095516155,1⟩))) =
      .error "22003" := by
  exact ⟨rfl,rfl,rfl,rfl⟩

/-- The negative half-point is a property of the finishing function.
The unsigned character entry point rejects a written minus earlier. -/
example :
    integerCharacterCast false .int8 (some (.ok (.exact ⟨-49,2⟩))) = .ok (some 0) ∧
    integerCharacterCast false .int8 (some (.ok (.exact ⟨-5,1⟩))) = .error "22003" := by
  exact ⟨rfl,rfl⟩

example :
    integerCharacterRadixCast false .int8 .absent ([1,0,1,0,1,0] : List (Fin 2)) = .ok (some 42) ∧
    integerCharacterRadixCast false .int8 .absent ([5,2] : List (Fin 8)) = .ok (some 42) ∧
    integerCharacterRadixCast false .int8 .absent ([4,2] : List (Fin 10)) = .ok (some 42) ∧
    integerCharacterRadixCast false .int8 .absent ([2,10] : List (Fin 16)) = .ok (some 42) ∧
    integerCharacterRadixCast true .int8 .plus ([2,10] : List (Fin 16)) = .ok (some 42) ∧
    integerCharacterRadixCast true .int8 .minus ([8,0] : List (Fin 16)) = .ok (some (-128)) ∧
    integerCharacterRadixCast false .int8 .absent ([1,0,0] : List (Fin 16)) = .error "22003" ∧
    integerCharacterRadixCast false .int8 .minus ([0] : List (Fin 16)) = .error "22018" := by
  exact ⟨rfl,rfl,rfl,rfl,rfl,rfl,rfl,rfl⟩

set_option exponentiation.threshold 4096 in
set_option maxRecDepth 8192 in
example :
    recognizedIntegerCharacterCast false .int8 (some (.absent,
      .ok (.binary64 ⟨false,5 * 2^1073⟩))) = .ok (some 3) ∧
    recognizedIntegerCharacterCast false .int8 (some (.absent,
      .ok (.binary64 ⟨false,511 * 2^1073⟩))) = .error "22003" := by
  exact ⟨rfl,rfl⟩

#guard (match recognizedIntegerCharacterCast false .int8 (some (.absent,.ok (.exact ⟨25,1⟩))) with
  | .ok v => v == some 3
  | .error _ => false)

#guard (match recognizedIntegerCharacterCast false .int8 (some (.absent,
    (DecimalMantissa.literal ⟨[2,5],[]⟩ (-1) false).map .binary64)) with
  | .ok v => v == some 3
  | .error _ => false)

section
set_option exponentiation.threshold 4096
set_option maxRecDepth 8192

private def w128min : Int := -(2^127)
private def w128max : Int := 2^127 - 1
private def w256min : Int := -(2^255)
private def w256max : Int := 2^255 - 1
private def w128unsignedMax : Int := 2^128 - 1
private def w256unsignedMax : Int := 2^256 - 1

example :
    recognizedIntegerCharacterCast true .int128 (some (.minus,
      .ok (.exact ⟨100*w128min-49,2⟩))) = .ok (some w128min) ∧
    recognizedIntegerCharacterCast true .int128 (some (.minus,
      .ok (.exact ⟨10*w128min-5,1⟩))) = .error "22003" ∧
    recognizedIntegerCharacterCast true .int128 (some (.plus,
      .ok (.exact ⟨100*w128max+49,2⟩))) = .ok (some w128max) ∧
    recognizedIntegerCharacterCast true .int128 (some (.plus,
      .ok (.exact ⟨10*w128max+5,1⟩))) = .error "22003" := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example :
    recognizedIntegerCharacterCast true .int256 (some (.minus,
      .ok (.exact ⟨100*w256min-49,2⟩))) = .ok (some w256min) ∧
    recognizedIntegerCharacterCast true .int256 (some (.minus,
      .ok (.exact ⟨10*w256min-5,1⟩))) = .error "22003" ∧
    recognizedIntegerCharacterCast true .int256 (some (.absent,
      .ok (.exact ⟨100*w256max+49,2⟩))) = .ok (some w256max) ∧
    recognizedIntegerCharacterCast true .int256 (some (.absent,
      .ok (.exact ⟨10*w256max+5,1⟩))) = .error "22003" := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example :
    recognizedIntegerCharacterCast false .int128 (some (.absent,
      .ok (.exact ⟨100*w128unsignedMax+49,2⟩))) = .ok (some w128unsignedMax) ∧
    recognizedIntegerCharacterCast false .int128 (some (.absent,
      .ok (.exact ⟨10*w128unsignedMax+5,1⟩))) = .error "22003" ∧
    recognizedIntegerCharacterCast false .int256 (some (.absent,
      .ok (.exact ⟨100*w256unsignedMax+49,2⟩))) = .ok (some w256unsignedMax) ∧
    recognizedIntegerCharacterCast false .int256 (some (.absent,
      .ok (.exact ⟨10*w256unsignedMax+5,1⟩))) = .error "22003" := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example :
    integerCharacterRadixCast false .int128 .absent (List.replicate 32 (15 : Fin 16)) =
      .ok (some w128unsignedMax) ∧
    integerCharacterRadixCast true .int256 .minus ((8 : Fin 16) :: List.replicate 63 0) =
      .ok (some w256min) ∧
    integerCharacterRadixCast true .int256 .plus ((8 : Fin 16) :: List.replicate 63 0) =
      .error "22003" ∧
    integerCharacterRadixCast false .int256 .plus (List.replicate 64 (15 : Fin 16)) =
      .error "22018" ∧
    integerCharacterRadixCast false .int128 .minus ([0] : List (Fin 16)) = .error "22018" := by
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

example :
    recognizedIntegerCharacterCast true .int256 (some (.minus,
      .ok (.binary64 ⟨true,2^(255+1074)⟩))) = .ok (some w256min) ∧
    recognizedIntegerCharacterCast true .int256 (some (.absent,
      .ok (.binary64 ⟨false,2^(255+1074)⟩))) = .error "22003" ∧
    recognizedIntegerCharacterCast false .int256 (some (.absent,
      .ok (.binary64 ⟨false,2^(255+1074)⟩))) = .ok (some (2^255)) ∧
    recognizedIntegerCharacterCast false .int256 none = .ok none := by
  exact ⟨rfl,rfl,rfl,rfl⟩

/-- Widths outside the declared target set still have the same
arithmetic definition. This example is about the model only. -/
example :
    integerCharacterCastAtWidth true 1 (some (.ok (.exact ⟨5,1⟩))) = .error "22003" ∧
    integerCharacterCastAtWidth false 1 (some (.ok (.exact ⟨5,1⟩))) = .ok (some 1) ∧
    integerCharacterCastAtWidth false 257 (some (.ok (.exact ⟨2^256,0⟩))) = .ok (some (2^256)) := by
  exact ⟨rfl,rfl,rfl⟩

end

private def retainedLetOccurrences :=
  pageTableOccurrences ([7,3,3,2,2,1] : List Nat).zipIdx (fun n => n ≤ 3)
    (some fun a b => a ≥ b) 1 (some 3)

private def mixedLetInitializers (n : Nat) : List LetTableInitializer :=
  [if n = 2 then .argument 0 else .newTable .unit,.earlier 0]

#guard retainedLetOccurrences == [(3,2),(2,3),(2,4)]

example :
    let inputs := [(3,2),(2,3),(2,4)].map
      (fun r => readTableLetOccurrence [.unit] mixedLetInitializers r 1)
    inputs = [some (.created 2 0,.unit),some (.published 0,.unit),some (.published 0,.unit)] ∧
      countDistinctLetTables inputs = 2 := by decide +kernel

#guard (
    let second := pageTableOccurrences retainedLetOccurrences (fun _ => true)
      (some fun a b => a ≤ b) 0 (some 2)
    second == [(2,3),(2,4)] &&
      countDistinctLetTables (second.map (fun r => readTableLetOccurrence []
        (fun _ => [.newTable .unit,.earlier 0]) r 1)) == 2)

#guard (
    let cutoff := pageTableOccurrences retainedLetOccurrences (fun n => n = 2) none 0 none
    countDistinctLetTables (cutoff.map (fun r =>
      readTableLetOccurrence [.unit] mixedLetInitializers r 1)) == 1)

example :
    countDistinctLetTables ([(2,3),(2,4)].map (fun r => readTableLetOccurrence []
      (fun _ : Nat => [.newTable .unit,.earlier 0]) r 1)) = 2 := by decide

example :
    countDistinctLetTables [
      none, some (.published 0,.unit), some (.published 0,.unit),
      some (.published 1,.unit), some (.created 0 0,.unit)] = 3 ∧
      countDistinctLetTables [] = 0 := by decide +kernel

private def ordinaryExpressionDescriptors : Descriptors :=
  [closedType .nothing,closedType .nullType,closedType .boolean,
   {closedType .boolean with material := some 2},
   closedType (.list false (some 0) 0),closedType (.record []),
   closedType (.record [("n",2)]),closedType (.table 6)]

private def ordinaryPlainIndex : StaticIndex PlainValue where
  schema := descriptorSchema ordinaryExpressionDescriptors
  base := fun
    | .boolean _ => .boolean
    | .chars _ => .character
    | .null => .immaterial
  fits := fun i value => match value with
    | .boolean _ => i == 2
    | _ => false

private def ordinaryCollectionIndex : StaticIndex ConstructedValue where
  schema := descriptorSchema ordinaryExpressionDescriptors
  base := fun
    | .list _ => .list
    | .record _ => .record
    | _ => .dynamic
  fits := fun i value => match value with
    | .list [] => i == 4
    | .record [] => i == 5
    | _ => false

private def ordinaryTableIndex : StaticIndex TableImage where
  schema := descriptorSchema ordinaryExpressionDescriptors
  base := fun _ => .table
  fits := fun i value =>
    i == 7 && (ResultDeclaration.bindingTable [("n","BOOLEAN")]).accepts (.table value.data)

example :
    let noneOnly := SiteDescriptor.value (flattenUnion .null)
    let bottom := SiteDescriptor.value (flattenUnion .empty)
    noneOnly.contains ordinaryPlainIndex (.value none) = true ∧
      noneOnly.contains ordinaryPlainIndex (.value (some (.boolean true))) = false ∧
      bottom.contains ordinaryPlainIndex (.value none) = false ∧
      packForm ordinaryExpressionDescriptors (flattenUnion .null) = some (closedType .nullType) ∧
      packForm ordinaryExpressionDescriptors (flattenUnion .empty) = some (closedType .nothing) := by
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

example :
    let form := contextlessNullExpression 2
    packForm ordinaryExpressionDescriptors form = some {closedType .boolean with material := some 2} ∧
      (SiteDescriptor.value form).contains ordinaryPlainIndex (.value none) = true ∧
      (SiteDescriptor.value form).contains ordinaryPlainIndex (.value (some (.boolean false))) = true := by
  exact ⟨rfl,rfl,rfl⟩

example :
    let emptyList := flattenUnion (.atom 4)
    let emptyRecord := flattenUnion (.atom 5)
    (SiteDescriptor.value emptyList).contains ordinaryCollectionIndex (.value (some (.list []))) = true ∧
      (SiteDescriptor.value emptyRecord).contains ordinaryCollectionIndex (.value (some (.record []))) = true ∧
      (SiteDescriptor.value emptyList).contains ordinaryCollectionIndex (.value none) = false ∧
      packForm ordinaryExpressionDescriptors emptyList = some (closedType (.list false (some 0) 0)) ∧
      packForm ordinaryExpressionDescriptors emptyRecord = some (closedType (.record [])) := by
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

example :
    let table := emptyBinding (some [("n","BOOLEAN")])
    let form := flattenUnion (.atom 7)
    (SiteDescriptor.value form).contains ordinaryTableIndex (.value (some table)) = true ∧
      table.data.rows = [] ∧ (SiteDescriptor.value form).contains ordinaryTableIndex (.value none) = false ∧
      packForm ordinaryExpressionDescriptors form = some (closedType (.table 6)) := by
  have header : (tableDescriptor [("n","BOOLEAN")]).2.2 = [("n","BOOLEAN")] := by
    simp [tableDescriptor,bindingNormal]
  have accepted := empty_fixed_table_expression_site ordinaryTableIndex 7 6 [("n","BOOLEAN")]
    rfl rfl (fun _ => by simp [ordinaryTableIndex,header])
  exact ⟨accepted,rfl,rfl,rfl⟩

private def recordReadSentinel : RecordValueBorrow := ⟨136,123,135,456⟩
private def recordReadBeginning : RecordValueCursor := ⟨0,recordReadSentinel⟩

example :
    readRecordValue [16,0,0,0] 4 false recordReadBeginning = (true,⟨4,⟨4,0,0,4⟩⟩) ∧
    readRecordValue [20,0,0,0,170] 5 true recordReadBeginning = (true,⟨5,⟨4,1,0,5⟩⟩) ∧
    readRecordValue [0,0,0,0] 4 true recordReadBeginning = (false,recordReadBeginning) ∧
    readRecordValue [16,0,0] 3 true recordReadBeginning = (false,recordReadBeginning) := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example :
    let short := (255 : UInt8) :: List.replicate 126 170
    readRecordValue [3] 1 false recordReadBeginning = (true,⟨1,⟨1,0,0,1⟩⟩) ∧
    readRecordValue short 127 false recordReadBeginning = (true,⟨127,⟨1,126,0,127⟩⟩) ∧
    readRecordValue short 126 false recordReadBeginning = (false,recordReadBeginning) := by
  exact ⟨rfl,rfl,rfl⟩

example :
    let compressed := [34,0,0,0,170,187,204,221]
    readRecordValue compressed 8 true recordReadBeginning = (true,⟨8,⟨8,0,0,8⟩⟩) ∧
    readRecordValue compressed 8 false recordReadBeginning = (false,recordReadBeginning) ∧
    readRecordValue [30,0,0,0,170,187,204,221] 8 true recordReadBeginning = (false,recordReadBeginning) := by
  exact ⟨rfl,rfl,rfl⟩

example :
    let external := [1,18] ++ List.replicate 16 0
    readRecordValue external 18 true recordReadBeginning = (true,⟨18,⟨2,16,0,18⟩⟩) ∧
    readRecordValue external 17 true recordReadBeginning = (false,recordReadBeginning) ∧
    readRecordValue external 18 false recordReadBeginning = (false,recordReadBeginning) ∧
    readRecordValue ([1,1] ++ List.replicate 16 0) 18 true recordReadBeginning = (false,recordReadBeginning) := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example :
    let bytes := [250,249,3,16,0,0,0,1,18] ++ List.replicate 16 0
    let start : RecordValueCursor := ⟨2,recordReadSentinel⟩
    let first := (readRecordValue bytes 25 true start).2
    let second := (readRecordValue bytes 25 true first).2
    let final := (readRecordValue bytes 25 true second).2
    first = ⟨3,⟨3,0,2,1⟩⟩ ∧ second = ⟨7,⟨7,0,3,4⟩⟩ ∧ final = ⟨25,⟨9,16,7,18⟩⟩ ∧
    readRecordValue bytes 25 true final = (false,final) := by exact ⟨rfl,rfl,rfl,rfl⟩

end

private def workNameSort (scope : Nat) :=
  WorkTableAddress.fromSlot scope (.inr (.sort 1 0))

private def workNameExists (scope : Nat) :=
  WorkTableAddress.fromSlot scope (.inr .witness)

private def workNameAnonymous (scope : Nat) :=
  WorkTableAddress.fromSlot scope (.inl 1)

example :
    let values := [(workNameSort 0,7),(workNameExists 0,1),(workNameSort 1,5),
      (workNameExists 1,0),(workNameAnonymous 0,98),(workNameAnonymous 1,99)]
    (workNameSort 0).column = (workNameSort 1).column ∧
    (workNameExists 0).column = (workNameExists 1).column ∧
    values.lookup (workNameSort 0) = some 7 ∧ values.lookup (workNameSort 1) = some 5 ∧
    values.lookup (workNameExists 1) = some 0 ∧ values.lookup (workNameAnonymous 1) = some 99 ∧
    values.lookup (workNameSort 2) = none := by exact ⟨rfl,rfl,rfl,rfl,rfl,rfl,rfl⟩

example :
    publicWorkTableFields [(some "sort1",1),((workNameSort 0).column,4),((workNameAnonymous 0).column,3),
      (some "exists",2),((workNameExists 0).column,5)] = [("sort1",1),("exists",2)] := by rfl

private def workNameSortInput : List (Nat × Nat × Nat) := [(0,2,7),(1,9,8),(1,9,8)]

private def workNameSortValue (row : Nat × Nat × Nat) : Nat :=
  let (scope,score,_) := row
  let locals := [(workNameSort (scope+1),100-score),(workNameSort scope,score)]
  (locals.lookup (workNameSort scope)).getD 0

private def workNameSortProject (row : Nat × Nat × Nat) : FieldRow Nat :=
  let (scope,score,visible) := row
  publicWorkTableFields [((workNameSort scope).column,score),(some "value",visible),
    ((workNameAnonymous scope).column,scope),((workNameExists scope).column,1)]

#guard ((workNameSortInput.mergeSort fun a b => workNameSortValue a >= workNameSortValue b).map
  workNameSortProject) == [[("value",8)],[("value",8)],[("value",7)]]

example :
    ([[((workNameSort 0).column,9),(some "value",8),((workNameAnonymous 0).column,2)],
      [((workNameSort 4).column,9),(some "value",8),((workNameExists 4).column,1)],
      [((workNameSort 0).column,2),(some "value",7)]] : List (List (Option String × Nat))).map
      publicWorkTableFields = [[("value",8)],[("value",8)],[("value",7)]] := by rfl

private def tableLiteralFields : FieldRow LiteralTableField :=
  [("é",.exact 16383),("a",.approximate),("aa",.missing),("A",.truth),("あ",.text)]
example : ((literalTableType false tableLiteralFields).2.map Prod.fst).Perm
    ["é","a","aa","A","あ"] := by
  simpa [literalTableType, tableNF, literal_table_names, tableLiteralFields] using
    ((normal_fields (literalTableFields tableLiteralFields)).1.map Prod.fst)
example : closedProbe (literalTableType false tableLiteralFields).2 "aa" =
    some (.boolean,true,-1) := by
  rw [literal_table_lookup _ _ (by unfold tableLiteralFields; decide +kernel)]
  decide +kernel
example : closedProbe (literalTableType true tableLiteralFields).2 "A" =
    some (.boolean,false,-1) := by
  rw [literal_table_lookup _ _ (by unfold tableLiteralFields; decide +kernel)]
  decide +kernel
example : closedProbe (literalTableType false tableLiteralFields).2 "é" =
    some (.exact,false,16383) := by
  rw [literal_table_lookup _ _ (by unfold tableLiteralFields; decide +kernel)]
  decide +kernel
example : closedProbe (literalTableType false tableLiteralFields).2 "a" =
    some (.approx,false,10) := by
  rw [literal_table_lookup _ _ (by unfold tableLiteralFields; decide +kernel)]
  decide +kernel
example : closedProbe (literalTableType false tableLiteralFields).2 "Ä" =
    none := by
  rw [literal_table_lookup _ _ (by unfold tableLiteralFields; decide +kernel)]
  decide +kernel
example : literalTableType false [("x", LiteralTableField.exact 1)] ≠
    literalTableType false [("x", .exact 2)] := by decide +kernel
example : (literalTableType true []).2 = [] := by decide +kernel

private def requiredFlag : VariantTree String := .node "b" false false [] []
private def nullableInteger : VariantTree String := .node "d" true false [] []
private def exampleRecord : VariantTree String := .node "r" false false [] [nullableInteger]
private def exampleUnion : VariantTree String :=
  .node "u" false true [requiredFlag,exampleRecord] []

example : (exampleUnion.change true).memberTypes.map VariantTree.bit = [true,true] := by
  simp [exampleUnion,requiredFlag,exampleRecord,VariantTree.change_node,VariantTree.memberTypes,
    VariantTree.bit]
example : ((exampleUnion.change true).memberTypes[1]?).map VariantTree.retainedTypes =
    some [nullableInteger] := by
  simp [exampleUnion,requiredFlag,exampleRecord,VariantTree.change_node,VariantTree.memberTypes,
    VariantTree.retainedTypes]
example : ((exampleUnion.change true).change false).bit = false :=
  VariantTree.change_bit _ _
example : (exampleRecord.change true).retainedTypes = [nullableInteger] :=
  VariantTree.change_retained _ _
example : (VariantTree.node "g" false false [requiredFlag] []).change true =
    .node "g" true false [requiredFlag] [] := by simp [VariantTree.change_node]
example : (VariantTree.node "t" false false [] [exampleRecord]).change true =
    .node "t" true false [] [exampleRecord] := by simp [VariantTree.change_node]
example : (VariantTree.node "a" true false [] []).change false =
    .node "a" false false [] [] := by simp [VariantTree.change_node]
example : (VariantTree.node "z" false false [] []).change true =
    .node "z" true false [] [] := by simp [VariantTree.change_node]

-- A stored null, a replaced field and an absent name have different images.
example : mergeClosed ([("a",some 1),("b",some 2)] : RowFields)
    [("a",none),("c",some 3)] = [("a",none),("b",some 2),("c",some 3)] := by decide +kernel
example : closedProbe ([("a",none),("b",some 2)] : RowFields) "a" = some none := by decide +kernel
example : closedProbe ([("a",none),("b",some 2)] : RowFields) "c" = none := by decide +kernel
example : closedProbe ([] : TableHeader) "a" = none := by decide +kernel
example : closedProbe [("a",true),("ab",false),("abc",true)] "aa" = none := by decide +kernel
example : closedProbe [("a",1),("ab",2),("b",3),("c",4)] "a" = some 1 := by decide +kernel
example : closedProbe [("a",1),("ab",2),("b",3),("c",4)] "c" = some 4 := by decide +kernel
example : closedProbe [("a",1),("ab",2),("b",3),("c",4)] "ab" = some 2 := by decide +kernel
example : mergeClosed [("A",2),("あ",3),("🙂",1)]
    [("é",9),("あ",7)] = [("A",2),("é",9),("あ",7),("🙂",1)] := by decide +kernel
example : mergeClosed [("k",["a"])] [("k",["x","y"])] = [("k",["x","y"])] := by decide +kernel
example : mergeClosed [("a",1),("d",4)] [("b",2),("c",3)] =
    [("a",1),("b",2),("c",3),("d",4)] := by decide +kernel
example : mergeClosed [("a",1),("b",2)] [] = [("a",1),("b",2)] := by decide +kernel
example : mergeClosed [] [("b",2)] = [("b",2)] := by decide +kernel
example : mergeClosed ([] : TableHeader) [] = [] := by decide +kernel

example : fixedCountProduct 2147483647 4294967295 = 9223372030412324865 ∧
    fixedCountProduct 9223372036854775807 1 = 9223372036854775807 ∧
    fixedCountProduct 4611686018427387904 2 = fixedCountExcess := by decide

example : fixedCountPrefix 9223372036854775806 1 = 9223372036854775807 ∧
    fixedCountPrefix 9223372036854775807 1 = fixedCountExcess := by decide

example : fixedCountProductFold 1 [9223372036854775807,2,0] = 0 ∧
    fixedCountProductFold 1 [9223372036854775807,2,1] = fixedCountExcess := by decide

example : let g : Graph := ⟨[⟨1,[]⟩,⟨2,[]⟩,⟨3,[]⟩],
    [⟨1,1,2,"L",true⟩,⟨2,1,2,"L",true⟩,⟨3,2,3,"L",true⟩]⟩
    fixedQuantifierCount g {} (.bounded 0 0) ⟨1,[]⟩ = 1 ∧
    fixedQuantifierCount g {} (.bounded 0 2) ⟨1,[]⟩ = 5 ∧
    fixedQuantifierCount g {} (.bounded 3 3) ⟨1,[]⟩ = 0 := by decide

example : publishFixedReduction 1 [] = .ok 0 := by rfl
example : publishFixedReduction 1 [7,11] = .ok 18 := by rfl
example : publishFixedReduction 1 [9223372036854775806,1] = .ok 9223372036854775807 := by rfl
example : reduceFixedContributions 0 [9223372036854775807,0,1,2] = .error 2 := by rfl
example : publishFixedReduction 0 [9223372036854775807,1] = .error "22003" ∧
    publishFixedReduction 0 [9223372036854775807] = .error "54000" := by constructor <;> rfl

private def compressedCountGraph : Graph :=
  ⟨[⟨1,[]⟩,⟨2,[]⟩,⟨3,[]⟩,⟨4,[]⟩],
   [⟨10,1,2,"L",true⟩,⟨11,1,2,"L",true⟩,⟨12,1,3,"L",true⟩,
    ⟨21,2,4,"R",true⟩,⟨22,2,4,"R",true⟩,⟨23,3,4,"R",true⟩,⟨30,4,2,"S",true⟩]⟩

private def compressedCountStages : List (List Edge) :=
  ["L","R","S"].map fun name => compressedCountGraph.edges.filter fun edge => edge.label == name

private def compressedCountStart : List Path := [⟨1,[]⟩]

example : (enumerateChainPaths compressedCountStart (compressedCountStages.take 2)).map Path.edges =
    [[10,21],[11,21],[10,22],[11,22],[12,23]] := by decide

example : exactChainPrefixes (chainEndpointMultiplicity compressedCountStart)
    (chainEndpointStages (compressedCountStages.take 1)) 2 = 2 ∧
  exactChainPrefixes (chainEndpointMultiplicity compressedCountStart)
    (chainEndpointStages (compressedCountStages.take 2)) 4 = 5 := by decide

example : fixedChainPrefixes (capFixedCount ∘ chainEndpointMultiplicity compressedCountStart)
    (chainEndpointStages compressedCountStages) 2 = 5 ∧
  fixedChainPrefixes (capFixedCount ∘ chainEndpointMultiplicity compressedCountStart)
    (chainEndpointStages (compressedCountStages ++ [[]])) 2 = 0 := by decide

example : fixedChainPrefixes (fun v => if v = 1 then 4611686018427387904 else 0)
    (chainEndpointStages (compressedCountStages.take 1)) 2 = fixedCountExcess := by decide

example : repeatHops compressedCountGraph { label := some "L" } 1 ⟨1,[]⟩ =
    enumerateChainPaths compressedCountStart (compressedCountStages.take 1) := by decide

example : fixedChainPrefixes (capFixedCount ∘ chainEndpointMultiplicity compressedCountStart)
    (chainEndpointStages []) 1 = 1 ∧
  fixedChainPrefixes (capFixedCount ∘ chainEndpointMultiplicity compressedCountStart)
    (chainEndpointStages []) 2 = 0 := by decide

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
example : required (.number true ⟨false,64,0⟩) (.number false ⟨false,23,7⟩) = true := by decide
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
  | 3 => ⟨.number false ⟨false,52,10⟩,false,none⟩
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

example : scanUnionVotes 0 [] = some 0 ∧ scanUnionVotes 0 [0,0] = some 0 := by decide
example : scanUnionVotes 0 [0,-3,0,-11,0] = some (-11) ∧
    scanUnionVotes 7 [0,4,0,9] = some 9 := by decide
example : scanUnionVotes 0 [-3,0,6,-8,0] = none ∧
    scanUnionVotes 5 [0,-7,8] = none := by decide

private def unionVoteCatalog : Nat → OrderType
  | 0 => {body := .date}
  | 1 => {body := .time false}
  | 2 => {body := .datetime false}
  | _ => {body := .boolean}

private def unionVoteCompare (i j : Nat) : Int := (i : Int) - (j : Int)

example : unionComparableVotes unionVoteCatalog unionVoteCompare [0,3] [1] = [-1] ∧
    unionVotesBefore (unionComparableVotes unionVoteCatalog unionVoteCompare [0,3] [1]) = true := by decide
example : unionComparableVotes unionVoteCatalog unionVoteCompare [0,2] [1] = [-1,1] ∧
    unionVotesBefore (unionComparableVotes unionVoteCatalog unionVoteCompare [0,2] [1]) = false := by decide
example : unionComparableVotes unionVoteCatalog unionVoteCompare [1,3] [1] = [0] ∧
    unionBefore unionVoteCatalog id [1,3] [1] = false := by decide

example : compactRuns [1,1,2,2,4,4,7] = [1,2,4,7] := by decide

example : compactCanonicalRuns Prod.fst [(1,20),(1,32),(2,17),(3,9),(3,15)] =
    ([(1,20),(2,17),(3,9)] : List (Nat × Nat)) := by decide

example : compactCanonicalRuns Prod.fst [(1,2),(2,3),(1,4)] =
    ([(1,2),(2,3),(1,4)] : List (Nat × Nat)) := by decide

example : (compactCanonicalRuns Prod.fst [(0,20),(0,32),(3,9),(3,15)]).any
    (fun (key, _) => key % 2 != 0) = true := by decide
example :
    finishRankBuffer Prod.fst (1, 10) [(1, 10)] [] [(1, 11), (3, 12), (3, 13), (4, 14)] =
      (([(1, 10), (3, 12), (4, 14)], [(3, 13), (4, 14)]) :
        List (Nat × Nat) × List (Nat × Nat)) := by decide

example :
    finishRankBuffer Prod.fst (2, 10) [(2, 10)] [] [(2, 11), (2, 12)] =
      (([(2, 10)], [(2, 11), (2, 12)]) : List (Nat × Nat) × List (Nat × Nat)) := by decide

example (out : List Nat) : ¬ RankLayout (fun i j => (i + 1) % 3 == j) [0,1,2] out := by
  intro h
  have bad : (0 : Nat) = 1 := h.no_collision (by decide) (by decide) (by decide)
  contradiction

example : (placeRanks id (fun _ => none) []).placed = 0 ∧
    (placeRanks id (fun _ => none) []).collision = none := by decide

example : rankPlacementOutput
    (placeRanks (accumulatedRankFor (fun a b => (a : Int) - (b : Int)) [2,0,1])
      (fun _ => none) [2,0,1]) 3 = [0,1,2] := by decide

example : let result := placeRanks (fun x => x % 3) (fun _ => none) [9,4,7,5]
    result.placed = 2 ∧ result.collision = some (4,7) ∧
    result.slots 0 = some 9 ∧ result.slots 1 = some 4 ∧ result.slots 2 = none := by decide

private def rankRunMeasureCells : List (Nat × Nat) :=
  [(7,10),(7,20),(3,40),(7,60),(7,70)]

example : ([0,1,2,3,4,5,6] : List Nat).map
    (rankCompactPrefixLength Prod.fst rankRunMeasureCells) = [0,1,1,2,3,3,3] := by decide

example : ([0,1,2,3,4,5] : List Nat).map
    (canonicalRankRunStart Prod.fst rankRunMeasureCells) = [true,false,true,true,false,false] := by decide

example : (finishRankBuffer Prod.fst (7,10) [(7,10)] []
    [(7,20),(3,40),(7,60),(7,70)]).1 = [(7,10),(3,40),(7,60)] := by decide

example : rankCompactPrefixLength id ([-1,-1,0,-1] : List Int) 4 = 3 := by decide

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
  simp only [candidates, List.attach_cons, List.attach_nil, List.map_cons, List.map_nil,
    List.filter_cons, List.filter_nil, a, b, ↓reduceIte]
  rw [List.mergeSort]
  simp [targetKeyAt,first,second,refOrder,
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
  simp only [ok, ↓reduceIte, order]
  exact ref_success
example : assigned targets [loose,loose] = none := by decide +kernel
example : assigned (targets.take 3) [loose,tight] = none := by decide +kernel
example : assigned (targets ++ [refCatalog 0]) [tight,loose] = none := by decide +kernel

private def temporalUnions : Descriptors :=
  [closedType .boolean,closedType (.number true ⟨false,31,0⟩),
   closedType .date,closedType (.time false)]

-- The material DATE to TIME direction wins even though comparing the
-- two anchors alone would put INT32 before DATE.
example : variantStep temporalUnions (fun _ _ => false)
    (closedType (.union [0,2])) (closedType (.union [1,3])) := by decide +kernel
example : ¬variantStep temporalUnions (fun _ _ => false)
    (closedType (.union [1,3])) (closedType (.union [0,2])) := by decide +kernel

private def plainUnions : Descriptors :=
  [closedType .boolean,closedType (.number true ⟨false,31,0⟩),
   closedType (.number false ⟨false,52,10⟩),closedType (.character 131072)]

example : variantStep plainUnions (fun _ _ => false)
    (descriptorAt plainUnions 1) (closedType (.union [0,2])) := by decide +kernel
example : variantStep plainUnions (fun _ _ => false)
    (closedType (.union [0,2])) (closedType (.union [0,3])) := by decide +kernel
example : variantStep plainUnions (fun _ _ => false)
    (descriptorAt plainUnions 1) (closedType (.union [0,3])) := by decide +kernel
example : variantStep plainUnions (fun _ _ => false)
    (closedType (.union [0,2])) ⟨.union [],true,none⟩ := by decide +kernel
example : ¬variantStep plainUnions (fun _ _ => false)
    ⟨.union [],true,none⟩ (closedType (.union [0,2])) := by decide +kernel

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
example : certified variants ∧ descriptorOrder variants = [1,0,2,3,6,7,4,5,8,10,13,14,9,11,12] :=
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

example : (NumericName.integer .signedInteger .regular).normal true =
    some (.integer .int (.width 32),true) := by decide
example : (NumericName.integer .uint (.specified 10)).normal false =
    some (.integer .uint (.specified 18),false) := by decide
example : (NumericName.integer .uint (.specified 256)).normal false =
    some (.integer .uint (.width 256),false) := by decide
example : (NumericName.integer .int (.specified 256)).normal true = none := by decide
example : (NumericName.integer .int (.specified 30)).resolve =
    some (.binary true 127) := by decide
example : (NumericName.decimal true (.specified 1 (some 2))).resolve = none := by decide
example : (NumericName.decimal true (.specified 10 none)).normal true =
    some (.decimal false (.specified 10 (some 0)),true) := by decide
example : (NumericName.float (.specified 1 none)).resolve = none := by decide
example : (NumericName.float (.specified 2 (some 7))).resolve = some (.approximate true) := by decide
example : (NumericName.float (.specified 23 (some 8))).resolve = some (.approximate false) := by decide
example : (NumericName.float (.specified 24 none)).resolve = some (.approximate false) := by decide
example : (NumericName.float (.specified 52 (some 11))).resolve = none := by decide
example : generalExact 16383 = some ⟨true,147455,16383⟩ := by decide
example : generalExact 16384 = none := by decide
example : decimalDimensions 147455 16383 := by decide
example : ¬decimalDimensions 147456 16383 := by decide
example : ¬decimalDimensions 147455 16384 := by decide
example : ¬decimalDimensions 131073 0 := by decide
example : parseBound 4 3 16383 147455 = some (.decimal true 147455 16383) := by decide
example : parseBound 4 5 16383 147456 = none := by decide
example : (NumericName.decimal true (.specified 131072 none)).normal true =
    some (.decimal false (.specified 131072 (some 0)),true) := by decide

private def plainProbeName (required : Bool) : Nat → PlainName
  | 0 => .boolean true required
  | 1 => .chars (.varying none) required
  | 2 => .chars (.upto 1) required
  | 3 => .chars (.fixed none) required
  | 4 => .chars (.between 2 7) required
  | 5 => .chars (.fixed (some 7)) required
  | 6 => .chars (.between 1 characterLimit) required
  | _ => .chars (.between characterLimit characterLimit) required

private def plainProbeType (i : Nat) (nullable : Bool) : IO PlainType := do
  let some name := (plainProbeName (!nullable) i).normal | throw (IO.userError "invalid Boolean or string type")
  let some t := name.describe | throw (IO.userError "invalid normal form")
  return t

private def emitPlainProbe : IO Unit := do
  for i in [:8] do
    for n in [false,true] do
      let t ← plainProbeType i n
      let (base,name,lo,hi) := t.shape.fields
      IO.println s!"text|descriptor|{i}|{t.nullable.toNat}|{base}|{name}|{lo}|{hi}"
  for i in [:8] do
    let a ← plainProbeType i (i % 2 != 0)
    for j in [:8] do
      let b ← plainProbeType j (j % 3 == 2)
      match combinePlain [a,b] with
      | none => IO.println s!"text|join|{i}|{j}|-1|-1|-1"
      | some t =>
        let (_,_,lo,hi) := t.shape.fields
        IO.println s!"text|join|{i}|{j}|{t.nullable.toNat}|{lo}|{hi}"

example : PlainName.nothing.describe = some ⟨.empty,false⟩ := by rfl
example : PlainName.null.describe = some ⟨.empty,true⟩ := by rfl
example : (PlainName.boolean true false).normal = some (.boolean false false) := by rfl
example : (PlainName.chars (.fixed none) true).normal =
    some (.chars (.between 1 1) true) := by rfl
example : (PlainName.chars (.between 0 131072) false).normal =
    some (.chars .plain false) := by rfl
example : (PlainName.chars (.varying (some 3)) true).normal =
    some (.chars (.upto 3) true) := by rfl
example : (PlainName.chars (.fixed (some 0)) false).describe = none := by rfl
example : (PlainName.chars (.between 2 1) false).describe = none := by rfl
example : (PlainName.chars (.between 0 131073) false).describe = none := by rfl
example : combinePlain [] = some ⟨.empty,false⟩ := by rfl
example : combinePlain [⟨.boolean,false⟩,⟨.empty,true⟩] = some ⟨.boolean,true⟩ := by rfl
example : combinePlain [⟨.boolean,true⟩,⟨.chars ⟨0,1⟩,false⟩] = none := by rfl
example : combinePlain [⟨.chars ⟨5,7⟩,false⟩,⟨.empty,true⟩,⟨.chars ⟨1,1⟩,false⟩] =
    some ⟨.chars ⟨1,7⟩,true⟩ := by rfl
example : (CharBand.mk 2 2).store ['海'] = .ok ['海',' '] := by rfl
example : (CharBand.mk 1 2).store ['海',Char.ofNat 0,' '] = .ok ['海',Char.ofNat 0] := by rfl
example : (CharBand.mk 1 2).store ['海',' ','\t'] = .error "22001" := by rfl
example : (CharBand.mk 0 1).store ['e',Char.ofNat 769] = .error "22001" := by rfl
example : (CharBand.mk 0 1).store ['𐀀'] = .ok ['𐀀'] := by rfl
example : (PlainType.mk .boolean false).store .null = .error "22004" := by rfl
example : compareCharacters ['e',Char.ofNat 769] ['é'] = .lt := by rfl
example : compareCharacters ['x'] ['x',Char.ofNat 0] = .lt := by rfl
example : compareCharacters [Char.ofNat 57344] ['𐀀'] = .lt := by rfl
example : valueTypeForm [closedType (.graph [5])] (.reference (.graph [5]) false) =
    some (.reference ⟨.graph [5],false,some 0⟩) := by rfl

private def emitNumericDescriptors : IO Unit := do
  let names := (List.range 12).map (fun i =>
    NumericName.integer (if i < 6 then .signedInteger else .unsignedInteger)
      (.width (8 * 2^(i%6)))) ++
    [.real,.double true,.decimal true (.specified 8 (some 2)),
     .decimal false (.specified 1000 (some 1000))]
  for source in names, i in [:names.length] do
    for nullable in [false,true] do
      let some d := source.describe nullable | throw (IO.userError "numeric declaration rejected")
      let preferred ← match d.kind.preferred with
        | .integer .int (.width bits) => pure s!"INT{bits}"
        | .integer .uint (.width bits) => pure s!"UINT{bits}"
        | .floatWidth bits => pure s!"FLOAT{bits}"
        | .decimal false (.specified p (some s)) => pure s!"DECIMAL({p},{s})"
        | _ => throw (IO.userError "unexpected preferred name")
      let base := if d.kind.isExact then "EXACT NUMERIC DATA" else "FLOAT NUMERIC DATA"
      let spec := d.kind.spec
      let radix := if spec.decimal then 10 else 2
      IO.println s!"num|descriptor|{i}|{if d.nullable then 1 else 0}|{base}|{preferred}|{radix}|{spec.precision}|{spec.scale}"

private def emitComparisonProbe : IO Unit := do
  emitPlainProbe
  emitNumericDescriptors
  let precisions : List Nat := (List.range 78).map Nat.succ ++ [1000]
  for d in precisions do
    IO.println s!"num|{d}|{String.ofList ((List.range 515).map (probeDecimal d))}"
  let families : List (Bool × String × Nat) := [(false,"node",12),(true,"edge",96)]
  for (edge, family, n) in families do
    for i in [:n] do
      let row := String.ofList ((List.range n).map fun j =>
        signOf (probeRefLt edge i j) (probeRefLt edge j i))
      IO.println s!"{family}|{i}|{row}"

example : clientServerError false true (some "ERROR") "40001" = some "40000" := by decide
example : clientServerError true false (some "ERROR") "40001" = some "40PGA" := by decide
example : clientServerError false true (some "FATAL") "40001" = some "40003" := by decide
example : clientServerError true true none "40001" = some "08007" := by decide
example : clientServerError false false (some "ERROR") "40003" = none := by decide
example : clientServerError false false (some "ERROR") "40P01" = some "40000" := by decide
example : clientServerError true false (some "ERROR") "40P01" = some "40PGA" := by decide
example : clientServerError false false (some "ERROR") "40002" = some "40000" := by decide
example : clientServerError true false (some "ERROR") "40002" = some "40PGA" := by decide
example : clientStatus false true true false true true = some "40000" := by decide
example : clientStatus false true true true true true = some "40000" := by decide

private def emitOrderProbe : IO Unit := do
  for i in [:64] do
    let v := clientDecision (i.testBit 0) (i.testBit 1) (i.testBit 2)
      (i.testBit 3) (i.testBit 4) (i.testBit 5)
    IO.println s!"client|{i}|{v}"
  -- GQL_TYPED_* bit positions followed by the ANY mask. The names come
  -- from the model's value and object classes, independently of C.
  let bases : List (TypeFamily × Option ObjectBase) :=
    [(.boolean,none),(.exact,none),(.exact,none),(.approx,none),(.character,none),
     (.bytes,none),(.instant,none),(.record,none),(.list,none),(.path,none),
     (.node,some .node),(.edge,some .edge),(.graph,some .graph),(.table,some .table),
     (.immaterial,none),(.instant,none),(.instant,none),(.instant,none),(.instant,none),
     (.duration,none),(.duration,none),(.dynamic,none)]
  for ((family, object), i) in bases.zipIdx do
    let key : Nat := if family == .dynamic then 2^21 - 1 else 2^i
    let objectName := (object.map ObjectBase.declared).getD ""
    IO.println s!"base|{i}|{key}|{family.declared}|{objectName}"
  -- Each positive bound has two authored field orders, each with both
  -- Boolean leaf nullabilities. The equality test is the condition proved
  -- by bounded_bool_list_record_same, independent of C's comparator.
  let shapes := ([1,2,9223372036854775807] : List Nat).flatMap fun n =>
    [(n,false),(n,true),(n,false),(n,true)]
  for ((a, aNull), i) in shapes.zipIdx do
    for ((b, bNull), j) in shapes.zipIdx do
      let same := a == b && aNull == bNull
      IO.println s!"closed-shape|{i}|{j}|{a}|{b}|{if aNull then 1 else 0}|{if bNull then 1 else 0}|{if same then 1 else 0}"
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
    rw [returnStarNames, dedup, List.mergeSort]
    simp [show ¬ "c" ≤ "b" from by decide]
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
    rw [orderedTypes, h, List.mergeSort]
    simp [ScalarType.rank]
  · change some (ScalarUnion.mk false (orderedTypes [.yearMonthType, .dayTimeType])) = _
    have h : [ScalarType.yearMonthType, .dayTimeType].eraseDups = [.yearMonthType, .dayTimeType] := by decide
    rw [orderedTypes, h, List.mergeSort]
    simp [ScalarType.rank]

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

-- Same scale change under numeric rounding and the strict store policy.
example : (FixedValue.mk 125 2).nearest (.decimal true 3 1) = ⟨13,1⟩ := by rfl
example : (FixedValue.mk (-125) 2).nearest (.decimal true 3 1) = ⟨-13,1⟩ := by rfl
example : exactAssignment ⟨-125,2⟩ (.decimal true 3 1) = .error "22003" := by rfl
example : exactAssignment ⟨17,1⟩ (.decimal true 5 4) = .ok ⟨17000,4⟩ := by rfl
example : (ExactBound.decimal true 3 1).admits
    ((FixedValue.mk 9994 2).nearest (.decimal true 3 1)).coefficient = true := by rfl
example : (ExactBound.decimal true 3 1).admits
    ((FixedValue.mk 9995 2).nearest (.decimal true 3 1)).coefficient = false := by rfl
example : divideAtScale 2001 2 2 = 1001 := by rfl
example : divideAtScale (-2001) 2 2 = -1001 := by rfl
example : divideAtScale (-1) 3 2 = 0 := by rfl
example : divideAtScale (-1) 2 2 = -1 := by rfl

example : averageCorrection 0 1 = 0 := by decide
example : averageCorrection 4611686018427387903 9223372036854775806 = 1 ∧
    averageCorrection (-4611686018427387903) 9223372036854775806 = -1 := by decide
example : averageCorrection 4611686018427387903 9223372036854775807 = 0 ∧
    averageCorrection (-4611686018427387903) 9223372036854775807 = 0 ∧
    averageCorrection 4611686018427387904 9223372036854775807 = 1 ∧
    averageCorrection (-4611686018427387904) 9223372036854775807 = -1 := by decide
example : divideAtScale 4611686018427387904 9223372036854775807 17 = 1 ∧
    divideAtScale (-4611686018427387904) 9223372036854775807 17 = -1 := by decide

-- A nonzero integral prefix and a signed half-unit low remainder at scale 2.
example : nearestAway 301 2 = 151 ∧ nearestAway (-301) 2 = -151 := by
  constructor
  · exact (average_fixed_final_numeric_recompose 301 2 100 101 151 0 101 50 1 2
      (by decide) (by decide) (by decide) (by omega) (by omega)
      (by decide) (by decide) (by decide) (by decide) (by decide)).2.symm
  · exact (average_fixed_final_numeric_recompose (-301) 2 (-100) (-101) (-151) 0 (-101) (-50) (-1) 2
      (by decide) (by decide) (by decide) (by omega) (by omega)
      (by decide) (by decide) (by decide) (by decide) (by decide)).2.symm

example : (ClockValue.mk (some 3) 0 (some (-30))).assign 0 131072 =
    .ok ⟨some 2,84600000000,none⟩ := by rfl
example : (ClockValue.mk none 0 (some (-30))).assign 0 32768 =
    .ok ⟨none,84600000000,none⟩ := by rfl
example : (ClockValue.mk none 0 none).assign 330 65536 =
    .ok ⟨none,0,some 330⟩ := by rfl
example : (ClockValue.mk none 0 none).assign 0 131072 = .error "22G03" := by rfl

example : averageObserveScalePrefix (some 9) [none,none,some 4] 2 = none ∧
    ((averageObserveScalePrefix none [none,none] 2).map AverageScaleObservation.observed).getD 0 = 0 ∧
    averageObserveScalePrefix (some 9) [none,none,some 4] 3 = some ⟨some 9,4,1⟩ := by decide +kernel

example : averageObserveScalePrefix (some 8) [some 4,none,some 6,some 2,none] 5 =
    some ⟨some 8,6,3⟩ ∧ averageExactResultScale (some 8) 6 false 3 = 8 := by decide +kernel

example : let operands : List (Option FixedValue) := [some ⟨0,1005⟩,none,some ⟨12,1⟩]
    averageObserveScalePrefix none (operands.map (Option.map FixedValue.scale)) 3 =
      some ⟨none,1005,2⟩ := by decide +kernel

example : let rows : List (Option Nat) := List.replicate 10 (some 1001) ++ [none,some 1000]
    (averageObserveScalePrefix none rows 11).map (fun s =>
      averageExactResultScale s.requested s.observed true s.count) = some 1002 ∧
    (averageObserveScalePrefix none rows 12).map (fun s =>
      averageExactResultScale s.requested s.observed true s.count) = some 1003 := by decide +kernel

example : averageExactResultScale none 16382 false 11 = 16383 ∧
    averageExactResultScale none 16383 false 2 = 16383 := by decide +kernel

example : averageExactResultScale none 1000 true 2 = 1000 ∧
    averageExactResultScale none 1000 false 2 = 1001 ∧
    averageExactResultScale none 1001 false 1 = 1001 := by decide +kernel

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
  -- Feed one nonzero coefficient and count-1 zero inputs. Compare text
  -- to catch scale loss, including the NUMERIC_MAX_DISPLAY_SCALE boundary.
  for s in [0,1,2,7,1000,1001,16383] do
    for d in ([1,2,3,4,5,6,7,10,11] : List Int) do
      for n in ([-2001,-1000,-11,-10,-7,-5,-4,-3,-2,-1,0,1,2,3,4,5,7,10,11,1000,2001] : List Int) do
        let r := divideAtScale n d s
        let expected := if n != 0 && r == 0 then sqlText "22003" else s!"({fixedSql ⟨r,s⟩})::text"
        conversionCheck s!"exact AVG {n} {d} {s}"
          s!"(SELECT gql._avg_exact(CASE WHEN j = 1 THEN {fixedSql ⟨n,s⟩} ELSE 0 END,{s})::text
              FROM generate_series(1,{d}) AS t(j))" expected
  for signed in [false,true] do
    for (digits,scale) in ([(1,0),(3,2),(4,4),(20,9),(1000,1000),(1002,1)] : List (Nat × Nat)) do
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
    -- Exercise both ends of the scale budget using small coefficients.
    -- The exclusive integral limit 10^131072 is outside PostgreSQL numeric.
    for scale in [0,16383] do
      let b := ExactBound.decimal signed (131072+scale) scale
      let x : FixedValue := ⟨if signed then -1 else 1,scale⟩
      let expected := match exactAssignment x b with
        | .ok y => s!"({fixedSql y})::text"
        | .error state => sqlText state
      conversionCheck s!"full-width decimal {signed} {scale}"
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

private def minimumProfile : MinimumClaims :=
  { graph := {management := true, openGraph := true}
    unicode := (16,0,0), collation := (16,0,0), normalization := (16,0,0), identifiers := (16,0,0)
    supported := ["boolean","string","integer","float"], claimed := ["string","integer","float","boolean"] }

example : minimumProfile.check = true := by decide
example : ({minimumProfile with normalization := (15,0,0)}).check = false := by decide
example : ({minimumProfile with supported := "bytes" :: minimumProfile.supported}).check = false := by decide
example : ({minimumProfile with graph := {management := true, closedGraph := true}}).check = false := by decide
example : ({minimumProfile with graph := {automatic := true}}).check = true := by decide
example : permittedSyntax ["GV67"] ["GV67"] [.unionType ["INT","INT"]] = true := by decide
example : permittedSyntax ["GV67"] [] [.unionType ["INT"]] = false := by decide
example : joinByteParts [4] "\n" [1] = none := by decide
example : joinByteParts [4,1] "/*\n*/" [15,15] = some [65,255] := by decide

/-- Subtables for the scalars and possible reserved words in the
fixtures. Python also checks order over the full shipped C tables. -/
private def lexicalRows : List XidRow :=
  [⟨0xdf,0xdf,true⟩,⟨0xe9,0xe9,true⟩,⟨0x131,0x131,true⟩,⟨0x17f,0x17f,true⟩,
   ⟨0x301,0x301,false⟩,⟨0x4eac,0x4eac,true⟩,⟨0x6771,0x6771,true⟩,⟨0xfb00,0xfb06,true⟩]

private def lexicalWords :=
  ["ALL_DIFFERENT","CAST","FILTER","FLOAT","LIMIT","OFFSET","SELECT","SESSION","STRING","TYPE"]

private def lexicalUpper (c : Char) : List Char :=
  match c.toNat with
  | 0xdf => ['S','S']
  | 0x131 => ['I']
  | 0x17f => ['S']
  | 0xfb00 => ['F','F']
  | 0xfb01 => ['F','I']
  | 0xfb02 => ['F','L']
  | 0xfb03 => ['F','F','I']
  | 0xfb04 => ['F','F','L']
  | 0xfb05 | 0xfb06 => ['S','T']
  | _ => [c]

private def lexicalProfile : IdentifierProfile :=
  let rows := fun n => lexicalRows[n]?.getD ⟨0,0,false⟩
  { start := fun c => identifierScalar rows lexicalRows.length c.toNat true
    cont := fun c => identifierScalar rows lexicalRows.length c.toNat false
    admit := identifierChar (fun _ => .other)
    upper := caseExpansion lexicalUpper
    word := fun i => (lexicalWords[i]?.getD "").toList
    size := lexicalWords.length }

example : lexicalProfile.canonical .regular "seßion".toList = none := by decide
example : lexicalProfile.canonical .delimited "seßion".toList = some "seßion".toList := by decide
example : lexicalProfile.canonical .regular "0".toList = none := by decide
example : parameterKey lexicalProfile .substituted false ['0'] = some (.substituted,['0']) := by decide
example : latinKeyword 'ſ' = 'ſ' := by decide
example : bodyCheck true "x\ry".toList = false := by decide
example : bodyCheck false "x\ry".toList = true := by decide
example : bodyCheck false "a*/b".toList = false := by decide
example : tokenCheck false [⟨true,false,true,false⟩] = false := by decide
example : tokenCheck false [⟨true,false,true,true⟩] = true := by decide
example : tokenCheck true [⟨false,false,false,false⟩,⟨true,false,false,false⟩] = true := by decide

private def lexicalParameter (name : String) : String :=
  s!"ROW({sqlText name},gql.pack_property_scalar(7))::gql.parameter"

private def emitLexicalChecks : IO Unit := do
  let check := fun (name args : String) (ok : Bool) =>
    conversionCheck ("lexical " ++ name)
      s!"(SELECT v::text FROM gql.request({args}) AS t(v boolean))"
      (sqlText (if ok then "true" else "42000"))
  let names := ["all_different","TyPe","ſelect","seßion","oﬀset","ﬁlter","ﬂoat","lımıt",
    "caﬅ","caﬆ","xﬃ","xﬄ","Graph","type_","ſelect_","0","_","é","é","́a","東京"]
  for (name,i) in names.zipIdx do
    let ok := (lexicalProfile.canonical .regular name.toList).isSome
    check s!"regular {i}" (sqlText ("rEtUrN TRUE aS " ++ name)) ok
    let param := parameterKey lexicalProfile .general false name.toList
    check s!"extended {i}" (sqlText ("RETURN $" ++ name ++ " = 7 AS v") ++
      ",ARRAY[" ++ lexicalParameter name ++ "]") (param == some (.general,name.toList))
  for (name,i) in (names ++ ["two words","a" ++ String.singleton (Char.ofNat 96) ++ "b",
      "a\"b","a\\b"]).zipIdx do
    for q in [34,96] do
      let quote := Char.ofNat q
      let encoded := encodeName quote name.toList
      let spelling := String.ofList (quote :: encoded ++ [quote])
      let key := (decodeName quote encoded).bind (parameterKey lexicalProfile .general true)
      check s!"quoted {i} {q}" (sqlText ("RETURN $" ++ spelling ++ " = 7 AS v") ++
        ",ARRAY[" ++ lexicalParameter name ++ "]") (key == some (.general,name.toList))
  for ((a,b),i) in [("A","a"),("é","é"),("ß","ss")].zipIdx do
    let left := lexicalProfile.canonical .regular a.toList
    let right := lexicalProfile.canonical .regular b.toList
    check s!"distinct {i}" (sqlText ("RETURN $" ++ a ++ " = 7 AND $" ++ b ++ " = 9 AS v") ++
      ",ARRAY[" ++ lexicalParameter a ++ ",ROW(" ++ sqlText b ++
      ",gql.pack_property_scalar(9))::gql.parameter]") (left.isSome && right.isSome && left != right)
  for cp in [8,9,10,11,12,13,14,32,133,160,5760,8192,8193,8194,8195,8196,8197,
      8198,8199,8200,8201,8202,8203,8232,8233,8239,8287,8288,12288] do
    check s!"space {cp}" s!"'RETURN' || chr({cp}) || 'TRUE AS v'" (whiteSpace cp)
  for cp in [0x200e,0x200f,0x202a,0x202b,0x202c,0x202d,0x202e,0x2066,0x2067,0x2068,0x2069] do
    let body := [Char.ofNat cp]
    check s!"line {cp}" s!"'RETURN//' || chr({cp}) || chr(10) || 'TRUE AS v'" (bodyCheck true body)
    check s!"bracket {cp}" s!"'RETURN/*' || chr({cp}) || '*/TRUE AS v'" (bodyCheck false body)
  for (gap,i) in [""," ","/**/","/*x*/"].zipIdx do
    let args := sqlText ("RETURN" ++ gap ++ "$x = 7 AS v") ++ ",ARRAY[" ++ lexicalParameter "x" ++ "]"
    check s!"adjacency {i}" args (tokenCheck true [⟨true,!gap.isEmpty,false,false⟩])

/-- Restrict category data to the code points in the quotation fixtures. -/
private def quoteCategory (c : Char) : IdentifierCategory :=
  let u := c.toNat
  if u < 32 ∨ (127 ≤ u ∧ u ≤ 159) then .cc
  else if u = 0x378 ∨ u = 0xd7ff ∨ u = 0xffff ∨ u = 0x10ffff then .cn
  else if commentControl u || u == 0x200e then .cf
  else if u = 0x2028 then .zl else if u = 0x2029 then .zp else .other

private def quoteCase (q : Nat) (body : String) (raw gap : Bool) :=
  quotedBody ⟨Char.ofNat q,raw,quoteCategory⟩ gap body.toList

example : quoteCase 39 "\\u0000A" false false = some [Char.ofNat 0,'A'] := by decide
example : quoteCase 34 "\\U10FFFF" false false = some [Char.ofNat 0x10ffff] := by decide
example : quoteCase 34 "\\U110000" false false = none := by decide
example : quoteCase 96 "\\uD800" false false = none := by decide
example : quoteCase 39 "\\n" true false = some ['\\','n'] := by decide
example : quoteCase 39 "\\n" true true = none := by decide
example : quoteCase 39 "a''b" false false = some ['a',Char.ofNat 39,'b'] := by decide
example : quoteCase 39 "a' 'b" false false = none := by decide

private def quotedHex (s : String) : String :=
  let digits := "0123456789abcdef".toList
  let digit := fun (x : Nat) => digits[x]?.getD '?'
  String.ofList (s.toUTF8.data.toList.flatMap fun b => [digit (b.toNat / 16),digit (b.toNat % 16)])

private def emitQuotedChecks : IO Unit := do
  let source := fun (s : String) => s!"convert_from(decode('{quotedHex s}','hex'),'UTF8')"
  let check := fun (name args : String) (ok : Bool) =>
    conversionCheck ("quoted " ++ name)
      s!"(SELECT v::text FROM gql.request({args}) AS t(v boolean))"
      (sqlText (if ok then "true" else "42000"))
  for q in [39,34,96] do
    let delim := String.singleton (Char.ofNat q)
    let slash := "\\"
    let enabled := ["","ab","東京","a" ++ delim ++ delim ++ "b","a" ++ delim ++ " " ++ delim ++ "b",
      slash,slash ++ slash,slash ++ "'",slash ++ "\"",slash ++ String.singleton (Char.ofNat 96),
      "\\t","\\b","\\n","\\r","\\f","\\N","\\ n","\\x41","\\u00","\\U12345","\\u123G","\\u1_23",
      "\\u１２３４","\\u0000","a\\u0000b","\\u0008","\\u00e9","\\u202A","\\u0378","\\ud7ff",
      "\\uD800","\\udfff","\\uE000","\\uffff","\\U010000","\\U020bB7","\\U10FFFF",
      "\\U110000","\\UFFFFFF","\\u0041B","\\U000041B","\\uD83D\\uDE00","\\u005Cn"]
    let controls := [8,9,10,11,12,13,31,127,133,0x378,0x200e,0x2028,0x2029,0x202a,0x202b,
      0x202c,0x202d,0x202e,0x2066,0x2067,0x2068,0x2069]
    let verbatim := ["\\n",slash,slash ++ slash,"\\uD800",delim ++ delim,"\\u0041","\\q"]
    let cases := ((enabled ++ controls.map (fun u => String.singleton (Char.ofNat u))).map
        (fun b => (b,false,false))) ++ (verbatim.map fun b => (b,true,false)) ++ [("abc",true,true)]
    for ((body,raw,gap),i) in cases.zipIdx do
      let spelling := (if raw then if gap then "@ " else "@" else "") ++ delim ++ body ++ delim
      let decoded := quoteCase q body raw gap
      if q == 96 then
        let name := decoded.filter (validRepresentative (identifierChar quoteCategory))
        let ql := source ("RETURN $" ++ spelling ++ " = 7 AS v")
        let key := source (String.ofList (name.getD ['x']))
        check s!"{q} {i}" s!"{ql},ARRAY[ROW({key},gql.pack_property_scalar(7))::gql.parameter]" name.isSome
      else
        let ql := source ("RETURN " ++ spelling ++ " = $x AS v")
        let hex := quotedHex (String.ofList (decoded.getD []))
        let parameter := s!"ROW('x',gql.pack_property_scalar(decode('{hex}','hex')))::gql.parameter"
        check s!"{q} {i}" s!"{ql},ARRAY[{parameter}]" decoded.isSome

/-- Encode Boolean fields as 0 and 1 for the integer table model.
z precedes a in the preferred order, opposite the default order. -/
private def tableExample : TableImage :=
  let rows : List RowFields := [[("z",some 0),("a",some 1)],[("z",some 1),("a",some 0)]]
  let header := [("z","BOOLEAN"),("a","BOOLEAN")]
  let build : TableBuilder := ⟨[TableImage.unit],
    ⟨⟨header,rows.take 1⟩,true,some ["z","a"]⟩⟩
  (build.appendRows rows).pending

example : tableExample.effective = ["z","a"] := by decide
example : { tableExample with preferred := none }.effective.Pairwise (· ≤ ·) := effective_sorted rfl
example : (tableExample.project (fun _ => false)).data.rows = [[],[],[]] := by decide

private def emitTableChecks : IO Unit := do
  unless { tableExample with preferred := none }.effective == ["a","z"] do
    throw (IO.userError "default table order changed")
  for columns in [["z","a"],["z"],["a"]] do
    let selected := tableExample.project columns.contains
    let names := selected.effective
    let output := String.intercalate ", " (names.map fun n => if n == "z" then "x=1 AS z" else "x=2 AS a")
    let order := if columns == ["a"] then "a DESC" else "z"
    let types := String.intercalate "," (names.map (· ++ " boolean"))
    let fields := String.intercalate "||" (names.map fun n => s!"coalesce({n}::int::text,'?')")
    let aliases := String.intercalate "," (names ++ ["pos"])
    for n in [0,1,2,3,4] do
      let q := sqlText s!"FOR x IN [2,2,1] RETURN {output} ORDER BY {order} LIMIT {n}"
      let rows := (selected.traverse false []).take n
      let expected := String.intercalate "," (rows.map fun r => String.join
        (names.map fun name => toString (((r.lookup name).join).getD (-1))))
      let label := "table " ++ String.join names ++ " " ++ toString n
      let fromRows := s!"ROWS FROM(gql.request({q}) AS ({types})) WITH ORDINALITY AS t({aliases})"
      conversionCheck label
        s!"(SELECT coalesce(string_agg({fields},',' ORDER BY pos),'') FROM {fromRows})" (sqlText expected)

/-- Nullable sort keys. The last two populated rows share values
with earlier rows, including multiple nulls in the same key. -/
private structure SortSample where
  k : Option Int
  s : Option String
  b : Option Bool

private def sortSamples : List SortSample :=
  [⟨some 2,some "B",some true⟩,⟨some 2,some "a",some false⟩,⟨some 1,some "東",none⟩,
   ⟨some 1,some "Z",some true⟩,⟨some 1,none,some false⟩,⟨some 2,none,none⟩,
   ⟨none,some "B",none⟩,⟨none,none,some true⟩,⟨some 2,some "B",some true⟩,⟨none,none,none⟩]

private def sortTable : TableImage :=
  { data := ⟨[("i","INT")],(List.range sortSamples.length).map fun i => [("i",some (Int.ofNat (i+1)))]⟩ }

private def sortId (r : RowFields) : Option Int := (r.lookup "i").join

private def sortSample (r : RowFields) : SortSample :=
  sortSamples[((sortId r).getD 0).toNat - 1]?.getD ⟨none,none,none⟩

private def sortColumn (spec : String × String × Option Bool) : SortColumn ExecutionFrame :=
  let (name,dir,placement) := spec
  let field : SortField ExecutionFrame := match name with
    | "k" => .integer fun f => (sortSample f.record).k
    | "s" => .chars fun f => (sortSample f.record).s.map String.toList
    | "b" => .truth fun f => (sortSample f.record).b
    | _ => .integer fun f => sortId f.record
  ⟨field,⟨dir == " DESC" || dir == " DESCENDING",placement⟩⟩

private def sortCases : List (List (String × String × Option Bool)) :=
  let i := ("i","",none)
  let k := ("k","",none)
  let b := ("b","",none)
  let s := ("s","",none)
  [[k],[("k"," DESC",none)],[k,i],[("k"," DESCENDING",none),i],
   [s,("i"," DESC",none)],[("b"," DESC",none),("i"," ASCENDING",none)],
   [k,s,b,i],[("s"," DESC",none),("b"," ASC",none),("i"," DESC",none)],
   [b,("k"," DESC",none),s,i],[("k"," ASC",some true),i],
   [("s"," DESC",some false),("b"," ASC",some true),i],
   [("k"," DESC",some true),("s","",some false),("i"," DESC",none)],[]]

private def sortPages : List (Option Nat × Bool × Option Nat) :=
  [(none,false,none),(some 0,false,none),(some 2,false,some 4),(some 1,true,some 5),
   (none,false,some 0),(none,false,some 4),(some 9,false,some 4),(some 12,true,none)]

example : compareNullable (β := Int) {} none none = .eq := by decide
example : compareNullable ⟨true,none⟩ (some 2) none = .gt := by decide
example : compareNullable ⟨true,some false⟩ (some 2) none = .lt := by decide
example : compareNullable ⟨false,some true⟩ none (some 2) = .lt := by decide
example : compareNullable {} (some 2) none = .lt := by decide
example : compareNullable ⟨true,none⟩ (some 1) (some 2) = .gt := by decide
example : (PageStatement.mk [sortColumn ("i","",none)] none none).minimum := by decide
example : !(PageStatement.mk [sortColumn ("i","",some true)] none none).minimum := by decide
example : !(PageStatement.mk [sortColumn ("i","",none)] (some 0) none).minimum := by decide
example : !(PageStatement.mk [] none (some 3)).minimum := by decide

private def sortInsert (r : SortSample) (n : Nat) : String :=
  let props := [some s!"i:{n+1}", r.k.map fun k => s!"k:{k}",
    r.s.map fun s => s!"s:{sqlText s}", r.b.map fun b => if b then "b:TRUE" else "b:FALSE"]
  "(:PageRows {" ++ String.intercalate "," (props.filterMap id) ++ "})"

private def literalPage (n : Nat) : PageStatement :=
  ⟨[⟨.integer (fun _ => some (Int.ofNat n)),{}⟩],none,none⟩

example (n : Nat) : PeerOrder (literalPage n) := by
  refine ⟨by simp [literalPage],rfl,rfl,fun a b => (sort_peers _ _ _).mpr ?_⟩
  intro k mem
  simp [literalPage] at mem
  subst k
  rfl

example (n : Nat) : PageBlock.allowed ⟨directOrder sortId {},List.replicate n (directOrder sortId {})⟩ := by
  refine ⟨rfl,?_⟩
  intro q mem
  have equal := (List.mem_replicate.mp mem).2
  exact .inr ⟨sortId,{},rfl,equal⟩

example : (compactPage ⟨[],[]⟩ ({frame := {ExecutionFrame.root with table := ⟨[],[]⟩}},[])
    ⟨literalPage 0,[literalPage 1,literalPage 2]⟩).2 =
      [pageOmission,pageOmission,pageOmission] := by rfl

private def emitRepeatedSortChecks : IO Unit := do
  let initial : PageCursor := {frame := {ExecutionFrame.root with table := sortTable.data}}
  let types : WorkingTypes := ⟨[],sortTable.data.header⟩
  for n in [2,3,65,129] do
    for tag in ["i","i DESC","k","k DESC","literal"] do
      let literal := tag == "literal"
      let key := if tag.startsWith "k" then "k" else "i"
      let read := if key == "k" then fun row => (sortSample row).k else sortId
      let p := directOrder read {descending := tag.endsWith " DESC"}
      let statements := (List.range n).map fun i => if literal then literalPage (i+1) else p
      let stages := [PageBlock.mk (statements.headD p) [],
        PageBlock.mk ((statements.drop 1).headD p) (statements.drop 2)]
      let packed := stages.foldl (compactPage types) (initial,[])
      if packed.2 != List.replicate n pageOmission then throw (IO.userError "page event mismatch")
      let rows := packed.1.frame.table.rows
      let expected := if literal then toString rows.length
        else String.intercalate "," (rows.map fun r => ((read r).map toString).getD "_")
      let orders := (List.range n).map fun i =>
        " ORDER BY " ++ (if literal then toString (i+1) else "p." ++ tag)
      let q := "USE lean_sort MATCH (p:PageRows)" ++ String.join orders ++ " RETURN p." ++ key ++ " AS v"
      let source := s!"ROWS FROM(gql.request({sqlText q}) AS (v gql.property_scalar)) WITH ORDINALITY AS t(v,pos)"
      let agg := if literal then "count(*)::text" else
        "coalesce(string_agg(coalesce(gql._property_frame_to_jsonb(v)::text,'_'),',' ORDER BY pos),'')"
      conversionCheck s!"sorting repeat {n} {tag}" s!"(SELECT {agg} FROM {source})" (sqlText expected)

private def emitSortChecks : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_sort ANY');"
  for batch in [:3] do
    let rows := (sortSamples.zipIdx.drop (4*batch)).take 4
    let stmt := "USE lean_sort INSERT " ++ String.intercalate ", " (rows.map fun (r,i) => sortInsert r i)
    IO.println s!"SELECT gql.request({sqlText stmt});"
  let parent := { ExecutionFrame.root with table := sortTable.data }
  for (fields,i) in sortCases.zipIdx do
    for ((off,skip,lim),j) in sortPages.zipIdx do
      let plan : PageStatement := ⟨fields.map sortColumn,off,lim⟩
      if !plan.active then continue
      let result := plan.execute sortTable parent sortTable.data.rows
      -- If peer order is unspecified observe only the common key.
      -- Without any sort observe the cardinality, independent of US001.
      let key := if fields.length == 1 then "k" else "i"
      let values := result.table.rows.map fun row =>
        let v := if key == "k" then (sortSample row).k else sortId row
        (v.map toString).getD "_"
      let expected := if fields.isEmpty then toString values.length else String.intercalate "," values
      for input in [true,false] do
        let orderKeys := fields.map fun (name,dir,placement) =>
          (if input then "p." else "") ++ name ++ dir ++
            (placement.map fun first => if first then " NULLS FIRST" else " NULLS LAST").getD ""
        let order := if fields.isEmpty then "" else " ORDER BY " ++ String.intercalate "," orderKeys
        let offset := (off.map fun n => (if skip then " SKIP " else " OFFSET ") ++ toString n).getD ""
        let limit := (lim.map fun n => " LIMIT " ++ toString n).getD ""
        let page := order ++ offset ++ limit
        let projection := " RETURN p.k AS k,p.s AS s,p.b AS b,p.i AS i"
        let q := "USE lean_sort MATCH (p:PageRows)" ++
          (if input then page ++ projection else projection ++ page)
        let cols := "k gql.property_scalar,s gql.property_scalar,b gql.property_scalar,i gql.property_scalar"
        let source := s!"ROWS FROM(gql.request({sqlText q}) AS ({cols})) WITH ORDINALITY AS t(k,s,b,i,pos)"
        let agg := if fields.isEmpty then "count(*)::text" else
          s!"coalesce(string_agg(coalesce(gql._property_frame_to_jsonb({key})::text,'_'),',' ORDER BY pos),'')"
        conversionCheck s!"sorting {i} {j} {input}" s!"(SELECT {agg} FROM {source})" (sqlText expected)
  emitRepeatedSortChecks
  IO.println "SELECT gql.request('DROP GRAPH lean_sort');"

private def frameData : WorkTable :=
  ⟨[("x","INTEGER")],[2,3,2,1].map fun n => [("x",some n)]⟩

private def frameParent := {ExecutionFrame.root with table := frameData}

example : frameParent.runChanges [.record [("x",some 7)],.table .unit] = none := by decide
example : frameParent.runChanges [.table .unit,.record [("x",some 7)]] =
    some (ExecutionFrame.root.child [("x",some 7)]) := by decide
example : outgoingSites false [⟨⟨none,none⟩,none⟩] none = none := by decide
example : wrappedSites ⟨none,some []⟩ (fun s => ⟨s,none⟩) 3 =
    some ⟨⟨none,some []⟩,none⟩ := by decide

private def countVisits : Operand Nat := fun _ n parent =>
  (n+1,{parent with outcome := .ok (.scalar (some (n + parent.table.rows.length : Nat)))})

example : (Evaluation.run frameParent countVisits 0 [0,1,0,1,1]).state = 2 := by decide
example : (Evaluation.run frameParent countVisits 0 [0,1,0]).history.lookup 0 =
    some (.ok (.scalar (some 4))) := by decide
example : (Evaluation.run (frameParent.child []) countVisits 0 [0,1,0]).history.lookup 0 =
    some (.ok (.scalar (some 1))) := by decide

/-- CASE uses one operand occurrence in each row or aggregate group. SQL
can observe the selected result and failed branches, not an internal visit
counter. The counter above distinguishes re-evaluation of a pure result. -/
private def frameCases : List (String × String × String × List ExecutionFrame) :=
  let source := "FOR x IN [2,3,2,1] "
  let empty := source ++ "FILTER FALSE "
  let count := "COUNT(*)"
  let whole := " GROUP BY ()"
  let group := fun (i : Int) =>
    {frameParent with table := {frameData with
      rows := frameData.rows.filter (fun row => row.lookup "x" == some (some i))}}
  [("","1","",[.root]),
   (source,"x","",frameData.rows.map (frameParent.child ·)),
   (source,count," GROUP BY x",[1,2,3].map group),
   (source,count,whole,[frameParent]),
   (empty,count,whole,[group 0]),
   (empty,"x","",[])]

private def frameArms : List (Int × String × Int × String × String) :=
  [(1,"7",2,"5","-9"),(1,"NULL",2,"8","NULL"),(5,"1/0",4,"NULL","9"),
   (2,"7",1,"1/0","NULL"),(0,"1/0",2,"NULL","-3")]

private def frameValue (selector : String) (parent : ExecutionFrame)
    (arms : Int × String × Int × String × String) : ExecutionOutcome :=
  let (a,u,b,v,w) := arms
  let eval : Operand Nat := fun _ visits f =>
    let n : Option Int := if selector == "x" then (f.record.lookup "x").join
      else if selector == "1" then some 1 else some (Int.ofNat f.table.rows.length)
    (visits+1,{f with outcome := .ok (.scalar n)})
  let read := fun (e : Evaluation Nat) =>
    match e.history.lookup 0 with
    | some (.ok (.scalar n) _) => n
    | _ => none
  let first := Evaluation.run parent eval 0 [0]
  let chosen := if read first == some a then u
    else if read (Evaluation.demand parent eval first 0) == some b then v else w
  if chosen == "1/0" then .failed .zeroDivision else .ok (.scalar chosen.toInt?)

private def frameOutput (rows : List ExecutionOutcome) : ExecutionOutcome :=
  match rows.find? (fun r => r.result?.isNone) with
  | some failure => failure
  | none => .ok (.table ⟨[("v","NUMERIC")],rows.map fun r =>
    match r.result? with
    | some (.scalar n) => [("v",n)]
    | _ => []⟩)

private def emitFrameChecks : IO Unit := do
  for ((source,selector,grouping,frames),i) in frameCases.zipIdx do
    for (arms,j) in frameArms.zipIdx do
      let (a,u,b,v,w) := arms
      let expr := s!"CASE {selector} WHEN {a} THEN {u} WHEN {b} THEN {v} ELSE {w} END"
      let output := frameOutput (frames.map fun parent => frameValue selector parent arms)
      for depth in [0,1,2,4] do
        let stmt := String.join (List.replicate depth "{ ") ++
          source ++ "RETURN " ++ expr ++ " AS v" ++ grouping ++ String.join (List.replicate depth " }")
        let expected ← match output.result? with
          | none => pure output.status.code
          | some (.table t) => do
            let initial := ExecutionFrame.root.declarations.sites
            let types := wrappedSites initial (fun s => ⟨s,some (.statement (.bindingTable [("v","NUMERIC")]))⟩) depth
            unless types == some ⟨initial,some (.statement (.bindingTable t.header))⟩ do
              throw (IO.userError "lost the result descriptor")
            let texts := t.rows.map (fun row => ((row.lookup "v").join.map toString).getD "?")
            pure (String.intercalate "," (texts.mergeSort (· ≤ ·)))
          | _ => throw (IO.userError "expected a binding table")
        let fromStmt := s!"gql.request({sqlText stmt}) AS t(v numeric)"
        let agg := "coalesce(string_agg(s,',' ORDER BY s COLLATE \"C\"),'')"
        let project := s!"SELECT coalesce(trim_scale(v)::text,'?') AS s FROM {fromStmt}"
        conversionCheck s!"frame {i} {j} {depth}" s!"(SELECT {agg} FROM ({project}) a)" (sqlText expected)

private structure DecimalAtom where
  n : Int
  power : Int

private def DecimalAtom.value (x : DecimalAtom) : FixedValue :=
  ⟨x.n * (10:Int)^x.power.toNat,(-x.power).toNat⟩

private def DecimalAtom.spelling (x : DecimalAtom) : String := s!"{x.n}e{x.power}"

private def decimalPairs : List (DecimalAtom × DecimalAtom) :=
  [(⟨125,-2⟩,⟨4,0⟩),(⟨100,-2⟩,⟨0,-3⟩),(⟨0,-2⟩,⟨3,0⟩),
   (⟨1,-1000⟩,⟨2,0⟩),(⟨49,-1002⟩,⟨1,0⟩),(⟨51,-1002⟩,⟨1,0⟩),
   (⟨1,-1001⟩,⟨3,-1⟩),(⟨1,-8191⟩,⟨1,-8192⟩),(⟨1,-8192⟩,⟨1,-8192⟩),
   (⟨1,-16383⟩,⟨1,-16383⟩),(⟨9,131071⟩,⟨1,131071⟩),
   (⟨1,131071⟩,⟨10,0⟩),(⟨1,131071⟩,⟨1,-1⟩)]

private def decimalOpText : DecimalOp → String
  | .add => "+"
  | .sub => "-"
  | .mul => "*"
  | .div => "/"

/-- Handle the numeric output descriptor only after evaluating the expression.
A nested primary and a chain prefix remain arithmetic values. -/
private def numericOutput (value : DecimalInput) : DecimalInput :=
  match value with
  | .ok (some z) => z.publishDecimal.map some
  | other => other

/-- Compare numeric equality and scale separately. Compress runs of zeroes
in extreme expected results by an exact power-of-ten factor. -/
private def decimalCheck (name expr : String) (a b : DecimalAtom)
    (result : DecimalInput) (int32 := false) : IO Unit := do
  let input := if int32 then s!"gql.pack_property_scalar(({a.n})::integer)"
    else s!"gql.pack_exact_scalar({a.spelling})"
  let args := s!"ARRAY[('a',{input})::gql.parameter,('b',gql.pack_exact_scalar({b.spelling}))::gql.parameter]"
  let fromExpr := s!"gql.request('RETURN {expr} AS v',{args}) AS q(v numeric)"
  let (projection,expected) ← match numericOutput result with
    | .error e => pure ("v::text",e)
    | .ok none => pure ("(v IS NULL)::text","true")
    | .ok (some z) => do
      let shift := if z.coefficient.natAbs < 10^2048 then 0 else 131070
      let factor := (10:Int)^shift
      let n := z.coefficient / factor
      if n * factor ≠ z.coefficient then throw (IO.userError s!"unexpected decimal width {name}")
      let wanted : DecimalAtom := ⟨n,Int.ofNat shift - Int.ofNat z.scale⟩
      pure (s!"(v = {wanted.spelling} AND scale(v) = {z.scale})::text","true")
  conversionCheck ("operation " ++ name) s!"(SELECT {projection} FROM {fromExpr})" (sqlText expected)

private def emitExactChecks : IO Unit := do
  for ((a,b),i) in decimalPairs.zipIdx do
    for op in [DecimalOp.add,.sub,.mul,.div] do
      if i ≥ 11 && (op == .add || op == .sub) then continue
      for negative in [false,true] do
        let x := a.value.signedFactor negative
        let y := b.value.signedFactor (i % 2 == 0)
        let left := if negative then "-$a" else "+$a"
        let right := if i % 2 == 0 then "-$b" else "$b"
        let raw := op.guard (.ok (some x)) (.ok (some y))
        let symbol := decimalOpText op
        decimalCheck s!"{i} {symbol} {negative}" s!"{left} {symbol} {right}" a b raw
  for i in [1,8,11] do
    let some (a,b) := decimalPairs[i]? | throw (IO.userError "missing decimal")
    let op := if i == 1 then DecimalOp.div else .mul
    let expr := s!"$a {decimalOpText op} $b"
    let inner := op.guard (.ok (some a.value)) (.ok (some b.value))
    decimalCheck s!"{i} nested" s!"({expr}) * NULL" a b (DecimalOp.mul.guard inner (.ok none))
    let guarded := productGuard op (some a.value) (some b.value) none
    decimalCheck s!"{i} guarded" s!"{expr} * NULL" a b guarded
    let chain := decimalChain a.value [(op,b.value),(.div,⟨0,0⟩)]
    decimalCheck s!"{i} chain" s!"{expr} / 0" a b (chain.map some)

  for n in ([-2147483648,2147483647] : List Int) do
    let a : DecimalAtom := ⟨n,0⟩
    for b in ([⟨1,-3⟩,⟨3,-1000⟩] : List DecimalAtom) do
      for op in [DecimalOp.add,.sub,.mul,.div] do
        let symbol := decimalOpText op
        let result := op.guard (.ok (some a.value)) (.ok (some b.value))
        decimalCheck s!"int {n} {symbol} {b.power}" s!"$a {symbol} $b" a b result true

example : DecimalOp.add.raw ⟨-1,0⟩ ⟨1,2⟩ = ⟨-99,2⟩ := by decide
example : DecimalOp.mul.raw ⟨-1,8191⟩ ⟨-1,8192⟩ = ⟨1,16383⟩ := by decide
example : quotientUnits ⟨-7,2⟩ ⟨-3,1⟩ 2 = (7000,300) := by decide
example : DecimalOp.div.calculate ⟨0,16383⟩ ⟨0,1⟩ = .error "22012" :=
  (zero_divisor ..).mpr ⟨rfl,rfl⟩
example : DecimalOp.mul.calculate ⟨0,16383⟩ ⟨0,1⟩ = .ok ⟨0,16384⟩ ∧
    (FixedValue.mk 0 16384).publishDecimal = .ok ⟨0,16383⟩ := by
  constructor
  · exact (nondivision_exact .mul ⟨0,16383⟩ ⟨0,1⟩ (by decide)).1.mpr
      (Nat.pow_pos (by decide))
  · exact (decimal_publication _ _).mpr ⟨rfl,⟨Nat.le_refl _,Nat.pow_pos (by decide)⟩,
      by simp only [FixedValue.equivalent,Int.zero_mul]⟩

example : (FixedValue.mk (-10) 16384).publishDecimal = .ok ⟨-1,16383⟩ := by
  apply (decimal_publication _ _).mpr
  refine ⟨rfl,⟨Nat.le_refl _,?_⟩,?_⟩
  · exact Nat.lt_of_lt_of_le (show 1 < 10^1 by decide)
      (Nat.pow_le_pow_right (by decide) (by decide))
  · have eq (n : Nat) : -10 * (10:Int)^n = -1 * (10:Int)^(n+1) := by
      rw [Int.pow_succ,Int.neg_mul,Int.neg_mul,Int.one_mul,Int.mul_comm]
    exact eq 16383

example : let x : FixedValue := ⟨1,8192⟩
    let product := DecimalOp.mul.guard (.ok (some x)) (.ok (some x))
    product = .ok (some ⟨1,16384⟩) ∧ numericOutput product = .error "22003" ∧
    DecimalOp.mul.guard product (.ok none) = .ok none ∧
    decimalChain x [(.mul,x),(.div,⟨0,0⟩)] = .error "22012" := by
  let x : FixedValue := ⟨1,8192⟩
  have ok : DecimalOp.mul.calculate x x = .ok ⟨1,16384⟩ :=
    (nondivision_exact .mul x x (by decide)).1.mpr
      (Nat.lt_of_lt_of_le (show 1 < 10^1 by decide) (Nat.pow_le_pow_right (by decide) (by decide)))
  have fail := (product_scale_limit _ _ _ ok).mpr (by decide)
  have nested : DecimalOp.mul.guard (.ok (some x)) (.ok (some x)) = .ok (some ⟨1,16384⟩) := by
    simp [DecimalOp.guard,Bind.bind,Except.bind,ok]
    rfl
  change _ ∧ _ ∧ _ ∧ decimalChain x [(.mul,x),(.div,⟨0,0⟩)] = _
  refine ⟨nested,?_,?_,?_⟩
  · change numericOutput (DecimalOp.mul.guard (.ok (some x)) (.ok (some x))) = _
    rw [nested,numericOutput,fail]
    rfl
  · rw [show DecimalOp.mul.guard (.ok (some (FixedValue.mk 1 8192)))
      (.ok (some ⟨1,8192⟩)) = _ from nested]
    rfl
  · have div := (zero_divisor .div ⟨1,16384⟩ ⟨0,0⟩).mpr ⟨rfl,rfl⟩
    simp [decimalChain,Except.bind,ok,div]

private def identityInt (n : Int) := Observed.number false ⟨n,0⟩

private def identityCell := Compared.nullable Observed.compare

private def identityRow (a b : Option Int) : List (String × Option Observed) :=
  [("a",a.map identityInt),("b",b.map identityInt)]

example : recordReport identityCell (identityRow (some 1) none)
    (identityRow (some 1) none).reverse = ⟨true,true,false,none⟩ := by decide
example : recordReport identityCell (identityRow (some 1) none)
    (identityRow (some 2) none).reverse = ⟨true,false,true,some false⟩ := by decide
example : recordReport identityCell [("a",none)] [("b",none)] = Compared.reject := by decide
example : listReport identityCell [none,some (identityInt 1)] [none] =
    ⟨true,false,true,some false⟩ := by decide
example : Observed.compare (identityInt 1) (.number true ⟨10,1⟩) =
    ⟨true,false,false,some true⟩ := by decide
example : Observed.compare (.zoned true 0 60) (.zoned true 0 0) =
    ⟨true,false,false,some true⟩ := by decide

private def identityPredicate (label left right : String) (r : Compared) : IO Unit := do
  let test := s!"RETURN {left} = {right} AS x, {left} <> {right} AS y"
  let q := s!"gql.request({sqlText test}) AS t(x boolean,y boolean)"
  let display := fun (v : Option Bool) => (v.map toString).getD "?"
  let pair := "(coalesce(x::text,'?')||'/'||coalesce(y::text,'?'))"
  let expected := if r.comparable then display r.equal ++ "/" ++ display (notNullable r.equal)
    else "42000"
  conversionCheck ("identity " ++ label) s!"(SELECT {pair} FROM {q})" (sqlText expected)

private def identityDistinct (label left right : String) (r : Compared) : IO Unit := do
  let test := s!"FOR v IN [{left},{right}] RETURN DISTINCT v"
  let q := s!"gql.request({sqlText test}) AS t(v jsonb)"
  conversionCheck ("identity count " ++ label) s!"(SELECT count(*)::text FROM {q})"
    (sqlText (if r.distinct then "2" else "1"))

private def identitySamples : List (Option Int × Option Int) :=
  [(none,none),(some 1,none),(none,some 1),(some 1,some 1),(some 1,some 2),(some 2,some 1)]

private def emitIdentityChecks : IO Unit := do
  let render := fun (n : Option Int) => (n.map toString).getD "NULL"
  for ((a,b),i) in identitySamples.zipIdx do
    for ((c,d),j) in identitySamples.zipIdx do
      let left := "{a:" ++ render a ++ ",b:" ++ render b ++ "}"
      let right := "{b:" ++ render d ++ ",a:" ++ render c ++ "}"
      let x := identityRow a b
      let y := (identityRow c d).reverse
      let rows := recordReport identityCell x y
      identityPredicate s!"record {i} {j}" left right rows
      identityDistinct s!"record {i} {j}" left right rows
      let p := "[" ++ render a ++ "," ++ render b ++ "]"
      let q := "[" ++ render c ++ "," ++ render d ++ "]"
      let lists := listReport identityCell (x.map Prod.snd) (y.reverse.map Prod.snd)
      identityPredicate s!"list {i} {j}" p q lists
      identityDistinct s!"list {i} {j}" p q lists
      if i == j || j == 0 then
        identityPredicate s!"nested {i} {j}" ("[" ++ left ++ "]") ("[" ++ right ++ "]")
          (listReport (recordReport identityCell) [x] [y])
  let nulls := ["NULL","UNKNOWN","TRUE","FALSE","0","1.0","1e0","'abc'","{}","[1]"]
  for (text,i) in nulls.zipIdx do
    let other := if i < 2 then none else some text
    let cmp := Compared.nullable (fun a b => Compared.regular (a == b))
    identityPredicate s!"left {i}" "NULL" text (cmp none other)
    identityPredicate s!"right {i}" text "NULL" (cmp other none)
  identityPredicate "empty record" "{}" "{}" (recordReport identityCell [] [])
  identityPredicate "empty list" "[]" "[]" (listReport identityCell [] [])
  identityPredicate "size" "[NULL]" "[NULL,1]"
    (listReport identityCell [none] [none,some (identityInt 1)])
  identityPredicate "names" "{a:1}" "{b:1}"
    (recordReport identityCell [("a",some (identityInt 1))] [("b",some (identityInt 1))])
  identityPredicate "types" "{a:1}" "{a:TRUE}"
    (recordReport identityCell [("a",some (identityInt 1))] [("a",some (.truth true))])
  identityPredicate "mixed" "1.0" "1e0" (Observed.compare (.number false ⟨10,1⟩) (.number true ⟨1,0⟩))
  identityPredicate "scale" "1.0" "1" (Observed.compare (.number false ⟨10,1⟩) (identityInt 1))
  identityPredicate "unicode" "'é'" "'é'" (Observed.compare (.text "é".toList) (.text "é".toList))

private def workingHeader : TableHeader := [("x","INTEGER")]

-- §4.8.1 and §5.2. Alternatives with different child symbols may all
-- be unary. A nullable repeated group also permits zero and two or more.
example : SiteForm.unary (.either .child (.followed .terminal .child)) = true := by decide
example : SiteForm.unary (.copies .child) = false := by decide
example : SiteForm.arities (.copies (.optional .child)) = [0,1,2] := by decide
example : SiteForm.unary .disabled = false := by decide
example : SiteForm.arities (.followed .child (.optional .child)) = [1,2] := by decide
example : SiteForm.arities (.followed .child (.optional .disabled)) = [1] := by decide
example : childInputs ⟨some [],some workingHeader⟩ [.unset,⟨some [],none⟩,.unset] =
    [⟨some [],some workingHeader⟩,⟨some [],none⟩,⟨some [],some workingHeader⟩] := by decide
example : outgoingSites (SiteForm.unary (.followed .child (.optional .child)))
    [⟨.unset,some .integer⟩] none = none := by decide
example : outgoingSites (SiteForm.unary (.followed .child (.optional .disabled)))
    [⟨.unset,some .integer⟩] (some ⟨.unset,some (.statement .empty)⟩) =
    some ⟨.unset,some (.statement .empty)⟩ := by decide

example : (SiteTypes.mk (some []) (some [])).fill ⟨none,some workingHeader⟩ =
    ⟨none,some workingHeader⟩ := by decide
example : (ExitTypes.mk ⟨none,some []⟩ none).fill ⟨.unset,some (.statement .empty)⟩ true =
    ⟨⟨none,some []⟩,none⟩ := by decide
example : (WorkingTypes.mk workingHeader [("y","INTEGER")]).matched
    [("x","BOOLEAN"),("z","NODE"),("y","FLOAT")] =
    ⟨[("x","BOOLEAN")],[("z","NODE"),("y","FLOAT")]⟩ := by decide
example : ((ExecutionFrame.root.child [("x",some 7)]).applyMatch
    ⟨⟨workingHeader,[[("x",some 7)],[("x",some 7)]]⟩,false,none⟩).table =
      ⟨[],[[],[]]⟩ := by decide
example : groupingAllowed ["c"] ["z","c"] = false := by decide
example : groupingAllowed ["c"] ["z"] = true := by decide
example : (ReturnPlan.star [] false).isNone := by decide

/-- A supplied GPBT associates each node with its fixture ordinal. The
edge slots of a single OPTIONAL are null since the graph has no edges. -/
private def workingInput (optional empty : Bool) : TableImage :=
  let rows := if empty then [] else [0,1,2,3]
  let header := [("p","NODE")] ++ (if optional then [("e","EDGE?")] else [])
  {data := ⟨header,rows.map fun n =>
    [("p",some n)] ++ (if optional then [("e",none)] else [])⟩}

private def workingRead (field : String) (f : ExecutionFrame) : Option Int := do
  let n ← (f.record.lookup "p").join
  let value ← ([1,2,2,7] : List Int)[n.toNat]?
  match field with
  | "p.n=2" => some (if value == 2 then 1 else 0)
  | "p.n=7" => some (if value == 7 then 1 else 0)
  | "e IS NULL" => some (if f.record.lookup "e" == some none then 1 else 0)
  | _ => none

private def workingSummary (rows : List RowFields) :=
  String.intercalate "," ((rows.map (fun row =>
    String.join (row.map (fun x => (x.2.map toString).getD "?")))).mergeSort (· ≤ ·))

private def workingCheck (name query : String) (out : ExecutionFrame) (grouped : Bool) : IO Unit := do
  let some (.table result) := out.outcome.result? | throw (IO.userError "no outer result")
  unless result == out.table do throw (IO.userError "wrong working table published")
  let second := if grouped then "bigint" else "boolean"
  let output := if grouped then "b::text" else "coalesce(b::int::text,'?')"
  let fields := "coalesce(a::int::text,'?')||" ++ output
  let agg := "coalesce(string_agg(s,',' ORDER BY s COLLATE \"C\"),'')"
  let q := s!"gql.request({sqlText query}) AS t(a boolean,b {second})"
  conversionCheck ("working " ++ name) s!"(SELECT {agg} FROM (SELECT {fields} AS s FROM {q}) z)"
    (sqlText (workingSummary result.rows))

private def emitWorkingChecks : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_working ANY');
SELECT gql.request('USE lean_working INSERT (:W {n:1}),(:W {n:2}),(:W {n:2}),(:W {n:7})');"
  for optional in [false,true] do
    for empty in [false,true] do
      let source := "USE lean_working MATCH (p:W)" ++ (if empty then " WHERE FALSE" else "") ++
        (if optional then " OPTIONAL MATCH (p)-[e]->()" else "")
      let gp := workingInput optional empty
      let matched := ExecutionFrame.root.applyMatch gp
      for (field,i) in ["p.n=7","p.missing=1","e IS NULL"].zipIdx do
        if !optional && i == 2 then continue
        let label := s!"{optional} {empty} {i}"
        let a : ReturnColumn := ⟨"a","BOOLEAN",workingRead field⟩
        let z : ReturnColumn := ⟨"z","BOOLEAN",workingRead "p.n=2"⟩
        for distinct in [false,true] do
          let p : ReturnPlan := ⟨[z,a],distinct⟩
          let first := p.query .root gp
          let some star := ReturnPlan.star first.table.header false |
            throw (IO.userError "expected nonempty declaration")
          let named : ReturnPlan := ⟨[ReturnPlan.variable "z" "BOOLEAN",
            ReturnPlan.variable "a" "BOOLEAN"],false⟩
          let keyword := if distinct then " DISTINCT" else ""
          let base := s!"{source} RETURN{keyword} p.n=2 AS z,{field} AS a"
          let next := star.next first
          let stages := [("",first),(" NEXT RETURN *",next),(" NEXT RETURN z,a",named.next first),
            (" NEXT RETURN DISTINCT *",{star with distinct := true}.next first),
            (" NEXT RETURN * NEXT RETURN z,a",named.next next)]
          for ((tail,result),j) in stages.zipIdx do
            workingCheck s!"{label} {distinct} {j}" (base ++ tail) result false
        let group : ReturnPlan := ⟨[a],false⟩
        let rows := (group.keys matched).map fun k =>
          k ++ [("c",some (Int.ofNat (group.groupScope matched k).table.rows.length))]
        let table := matched.publishTable ⟨[("a","BOOLEAN"),("c","INTEGER")],rows⟩
        workingCheck s!"group {label}" s!"{source} RETURN {field} AS a,COUNT(*) AS c GROUP BY a" table true
  IO.println "SELECT gql.request('DROP GRAPH lean_working');"

example : statementBlock [.query true false true,.data false] = none := by decide
example : statementBlock [.query true false true,.query true true true] = none := by decide
example : statementBlock [.query true false true,.query true false false] = none := by decide
example : statementBlock [.query true false true,.data true] = some .data := by decide
example : classifyBody [] = none := by decide
example : classifyBody [.query,.data,.query] = some .data := by decide
example : classifyBody [.catalog,.query] = none := by decide
example : (GroupingForm.groupBy ([] : List Nat)).operands = some [] := by decide
example : (GroupingForm.projection true false [("a",true)]).operands = none := by decide
example : (GroupingForm.union (some false) ["v"]).operands = none := by decide
example : existsResult (.ok .omitted) = .error .syntax := by rfl

private def linearPattern (variableName : String) (values : List Int) : TableImage :=
  {data := ⟨[(variableName,"INTEGER")],values.map fun v => [(variableName,some v)]⟩}

private def linearRead (values : List Int) (key : Int) (project : ReturnPlan)
    (parent : ExecutionFrame) : Option Int := do
  let q := fun c : ExecutionFrame =>
    let inner := values.filter fun x => x == key && (c.record.lookup "n").join == some x
    project.query c (linearPattern "m" inner)
  let .ok hit := nestedExists parent q | none
  some (if hit then 1 else 0)

private def linearDdl (query : String) :=
  s!"(SELECT count(*)::text FROM (SELECT gql.request({sqlText query})) AS effects)"

private def linearDatabase (stage : String) (db : ProgramStore (List Int)) : IO Unit := do
  let graph := match db.catalog with
    | [(s,.graph none)] => String.ofList s
    | _ => "unexpected schema"
  let cat := "(SELECT string_agg(graph_name,',' ORDER BY graph_name) FROM gql.graphs " ++
    "WHERE graph_name IN ('linear_work','linear_temp'))"
  conversionCheck ("linear graph " ++ stage) cat (sqlText graph)
  let probe := s!"USE {graph} MATCH (n:N) RETURN n.x = 7 AS x"
  let query := s!"(SELECT count(*)::text FROM gql.request({sqlText probe}) AS t(x boolean))"
  conversionCheck ("linear data " ++ stage) query (sqlText (toString db.graphs.length))

/-- The host opens and aborts a transaction. This tests restoration of
the snapshot, not explicit GQL termination inside a host transaction. -/
private def emitLinearChecks : IO Unit := do
  let values : List Int := [1,2,2]
  let work := "linear_work".toList
  let tmp := "linear_temp".toList
  let request := RequestContext.start [] []
  let initial := (BasicActivity.catalog (.create work) []).submit request []
  let tx := ProgramTx.start (α := List Int) ⟨initial.catalog,values⟩
  IO.println "SELECT gql.request('CREATE GRAPH linear_work ANY');
SELECT gql.request('USE linear_work INSERT (:N {x:1}),(:N {x:2}),(:N {x:2})');"
  for (seq,query) in [([ProcedureKind.catalog,.query],"CREATE GRAPH linear_temp ANY NEXT RETURN 1 AS x"),
      ([.query,.catalog],"RETURN 1 AS x NEXT CREATE GRAPH linear_temp ANY")] do
    let reason := if (classifyBody seq).isNone then "42000" else "0"
    let label := if seq.head? == some .catalog then "before" else "after"
    conversionCheck ("linear mixed " ++ label) (linearDdl query) (sqlText reason)
  IO.println "BEGIN;"
  IO.println "SELECT gql.request('USE linear_work INSERT (:N {x:7})');"
  let staged := tx.change [fun db => {db with graphs := 7 :: db.graphs}]
  linearDatabase "insert" staged.current
  IO.println "SELECT gql.request('DROP GRAPH linear_work CREATE GRAPH linear_temp ANY');"
  let swap := (BasicActivity.catalog (.drop work) [.create tmp]).submit request
  let changed := staged.change [fun db => ⟨(swap db.catalog).catalog,[]⟩]
  linearDatabase "replace" changed.current
  IO.println "ROLLBACK;"
  let .ok (restored,none) := changed.rollback true true | throw (IO.userError "rollback failed")
  linearDatabase "restored" restored
  let inputs := linearPattern "n" restored.graphs
  for key in [0,1,2] do
    let pattern := s!"(m:N) WHERE m.x = n.x AND m.x = {key}"
    let block := "MATCH " ++ pattern
    let boolean := fun value distinct => ReturnPlan.mk [⟨"z","BOOLEAN",fun _ => value⟩] distinct
    let variants := [("{" ++ pattern ++ "}",existsPlan "fresh"),
      ("(" ++ pattern ++ ")",existsPlan "fresh"),("{" ++ block ++ "}",existsPlan "fresh"),
      ("{" ++ block ++ " RETURN TRUE AS z}",boolean (some 1) false),
      ("{" ++ block ++ " RETURN FALSE AS z}",boolean (some 0) false),
      ("{" ++ block ++ " RETURN DISTINCT NULL AS z}",boolean none true)]
    for (i,(source,p)) in variants.zipIdx.map Prod.swap do
      for distinct in [false,true] do
        let ret := if distinct then "RETURN DISTINCT" else "RETURN"
        let stmt := s!"USE linear_work MATCH (n:N) {ret} EXISTS {source} AS x"
        let read := linearRead restored.graphs key p
        let outer : ReturnPlan := ⟨[⟨"x","BOOLEAN",read⟩],distinct⟩
        let done := (BasicActivity.query outer inputs).submit request restored.catalog
        let .ok (.table result) _ := done.outcome | throw (IO.userError "no query result")
        let rows := result.rows.map fun r => ((r.lookup "x").join.getD (-1))
        let expected := String.intercalate "," ((rows.mergeSort).map toString)
        for nested in [false,true] do
          let query := if nested then "{ " ++ stmt ++ " }" else stmt
          let text := "(SELECT coalesce(string_agg(x::int::text,',' ORDER BY x),'') " ++
            s!"FROM gql.request({sqlText query}) AS t(x boolean))"
          conversionCheck s!"linear exists {key} {i} {distinct} {nested}" text (sqlText expected)
  IO.println "SELECT gql.request('DROP GRAPH linear_work');"


private def twoLetTables : List LetTableInitializer :=
  [.newTable .unit,.earlier 0,.newTable .unit,.earlier 2]

example :
    (tableLetRows [] [7,7] (fun _ => twoLetTables) [0,1,2,3]) =
      [[some (.created 0 0,.unit),some (.created 0 0,.unit),
        some (.created 0 2,.unit),some (.created 0 2,.unit)],
       [some (.created 1 0,.unit),some (.created 1 0,.unit),
        some (.created 1 2,.unit),some (.created 1 2,.unit)]] := by
  decide

example :
    (tableLetRows [.unit] [7,7] (fun _ =>
        [.argument 0,.earlier 0,.earlier 1,.newTable .unit]) [0,1,2,3]) =
      [[some (.published 0,.unit),some (.published 0,.unit),some (.published 0,.unit),some (.created 0 3,.unit)],
       [some (.published 0,.unit),some (.published 0,.unit),some (.published 0,.unit),some (.created 1 3,.unit)]] := by
  decide

example :
    tableLetRows [.unit,.unit] [0] (fun _ => [.argument 0,.argument 1,.earlier 0]) [2,1,0] =
      [[some (.published 0,.unit),some (.published 1,.unit),some (.published 0,.unit)]] := by
  decide

example :
    tableLetRows [] [7] (fun _ => [.newTable .unit,.earlier 2,.argument 0]) [1,0,2] =
      [[none,some (.created 0 0,.unit),none]] := by
  decide

example : (TableImage.unit.removeNames ["x"]).preferred = none := by decide
example : ((TableImage.mk .unit false (some [])).removeNames ["x"]).preferred =
    some [] := by decide
example : naturallyJoinable integerJoin [("a",none)] [("a",none)] = false := by decide
example : naturallyJoinable integerJoin [("a",none)] [("b",none)] = true := by decide
example : naturallyJoinable integerJoin [("k",some 2)] [("b",none),("k",some 2)] := by decide
example : naturallyJoinable integerJoin [("k",some 2)] [("k",some 1)] = false := by decide
example : (checkedJoin (fun _ _ : Int => .reject) [("a",1)] [[("b",1)],[("a",2)]]).toOption =
    none := by decide

/-- Ordinals stand for distinct nodes in one graph. Two occurrences of
the same pair stand for parallel E edges with separate edge identities. -/
private def edgeImage (a b : String) : TableImage :=
  let edges : List (Int × Int) := [(1,2),(2,3),(3,4),(1,2),(3,2)]
  {data := ⟨[(a,"NODE"),(b,"NODE")],edges.map fun (x,y) => [(a,some x),(b,some y)]⟩}

private def joinPatterns : List (String × TableImage) :=
  [("(a:N)-[:E]->(c:N)",edgeImage "a" "c"),
   ("(c:N)-[:E]->(a:N)",edgeImage "c" "a"),
   ("(z:N)-[:E]->(c:N)",edgeImage "z" "c"),
   ("(c:N)",{data := ⟨[("c","NODE")],([1,2,3,4] : List Int).map fun x => [("c",some x)]⟩}),
   ("(:N)-[:E]->(c:N)",(edgeImage "unused" "c").removeNames ["unused"]),
   ("(a:N)-[:Missing]->(c:N)",{data := ⟨[("a","NODE"),("c","NODE")],[]⟩})]

private def joinPage (t : TableImage) (desc page : Bool) : TableImage :=
  let keys := ["z","a","c"].map fun name =>
    let k : SortField ExecutionFrame := .integer fun f => (f.record.lookup name).join
    SortColumn.mk k ⟨name == "z" && desc,none⟩
  let order : PageStatement := ⟨keys,if page then some 1 else none,if page then some 3 else none⟩
  let plan := ReturnPlan.mk (["z","a","c"].map (ReturnPlan.variable · "INTEGER")) false
  order.result .root (plan.table (ExecutionFrame.root.applyMatch t)) []

private def joinSummary (page : TableImage) (drop : String) (star : Bool) : String :=
  let reduced := page.removeNames [drop]
  let order := if star then { reduced with preferred := none } else reduced
  String.intercalate "," <| order.data.rows.map fun row =>
    String.join <| order.effective.map fun k => toString ((row.lookup k).join.getD (-1))

private def emitJoinChecks : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_join ANY');
SELECT gql.request('USE lean_join INSERT (a:N {k:1})-[:E]->(b:N {k:2})-[:E]->(c:N {k:3})-[:E]->(d:N {k:4}),(a)-[:E]->(b),(c)-[:E]->(b)');"
  let left := edgeImage "z" "a"
  let source := "USE lean_join MATCH (z:N)-[:E]->(a:N) MATCH "
  for (i,(clause,other)) in joinPatterns.zipIdx.map Prod.swap do
    let input := left.joinBoth other
    for desc in [false,true] do
      for page in [false,true] do
        let ordered := joinPage input desc page
        let keys := (if desc then "z DESC" else "z") ++ ",a,c"
        let bounds := if page then " OFFSET 1 LIMIT 3" else ""
        for (drop,items,star) in [("a","z,c",true),("c","z,a",false),("z","a,c",true)] do
          let tail := if star then "*" else items
          let cmd := source ++ clause ++ " RETURN CAST(z.k AS INT) AS z,CAST(a.k AS INT) AS a," ++
            s!"CAST(c.k AS INT) AS c ORDER BY {keys}{bounds} NEXT YIELD {items} RETURN {tail}"
          let query := "(SELECT coalesce(string_agg(x::text||y::text,',' ORDER BY ord),'') " ++
            s!"FROM ROWS FROM (gql.request({sqlText cmd}) AS (x int,y int)) WITH ORDINALITY AS t(x,y,ord))"
          conversionCheck s!"join order {i} {desc} {page} {drop}" query (sqlText (joinSummary ordered drop star))
  for (i,(clause,right)) in [("(z:N)-[:E]->(a:N)",left),
      ("(a:N)-[:E]->(z:N)",edgeImage "a" "z")].zipIdx.map Prod.swap do
    let cmd := source ++ clause ++ " RETURN TRUE AS x"
    let result := (left.joinBoth right).data.rows.length
    conversionCheck s!"join both {i}" s!"(SELECT count(*)::text FROM gql.request({sqlText cmd}) AS t(x boolean))"
      (sqlText (toString result))
  IO.println "SELECT gql.request('DROP GRAPH lean_join');"


example : (GraphToken.mk 7 none) ≠ ⟨7,some 0⟩ := by decide
example : (OpenCatalog.mk 2 []).locate .absolute ["p".toList,"g".toList] = none := by decide
example : (OpenCatalog.mk 2 [("g".toList,⟨1,none⟩)]).install "g".toList ⟨2,none⟩ = none := by decide
example : SiteRole.requestParameter.static && SiteRole.primary.static := by decide
example : !SiteRole.workingBinding.static := by decide
example : siteNullable none = false := by decide
example : (inferSite .boolean none false).nullable := by decide
example : writeSite (· < 5) (fun _ => some 2) (fun _ => some 4) 6 = some (2 : Nat) := by decide
example : writeSite (· < 5) (fun _ => some 2) (fun _ => some 4) 6 .store = some (4 : Nat) := by decide

private def modelCheck (name query fields result : String) :=
  conversionCheck ("model " ++ name)
    s!"(SELECT {fields} FROM gql.request({sqlText query}) AS t(v boolean))" (sqlText result)

private def modelLet (label target source : String) (t : PlainType) (v : PlainValue) : IO Unit := do
  let result := writeSite (plainFits t) (fun _ => none) (fun x => (t.store x).toOption) v .store
  let expected := match result with
    | some .null => "?"
    | some (.chars xs) => "[" ++ String.ofList xs ++ "]"
    | some (.boolean b) => toString b
    | none => match t.store v with
      | .error code => code
      | _ => "invalid assignment"
  let q := sqlText s!"LET x TYPED {target} = {source} RETURN x"
  let field := if t.shape == .boolean then "v::text" else "'['||v||']'"
  let typ := if t.shape == .boolean then "boolean" else "text"
  conversionCheck ("model assignment " ++ label)
    s!"(SELECT coalesce({field},'?') FROM gql.request({q}) AS t(v {typ}))" (sqlText expected)

private def emitModelChecks : IO Unit := do
  let graph := "lean_model".toList
  let key : GraphToken := ⟨1,some 1⟩
  let initial : OpenCatalog := ⟨1,[]⟩
  let some installed := initial.install graph key | throw (IO.userError "graph creation")
  let some pinned := installed.pin graph | throw (IO.userError "pin")
  IO.println "SELECT gql.request('CREATE GRAPH /lean_model ANY');
SELECT gql.request('USE ./lean_model INSERT (:N {b:TRUE,i:7,d:1.5,f:2.5E0,s:''a'',z:NULL})');
SELECT gql.request('SESSION SET GRAPH CURRENT_SCHEMA/lean_model SESSION SET GRAPH $saved = CURRENT_GRAPH');"
  let tags : List (String × ScalarType) := [("b",.boolType),("i",.int32Type),("d",.decimalType),
    ("f",.float64Type),("s",.stringType),("z",.nullType)]
  let classes : List (String × PropertyClass) :=
    [("BOOLEAN",.boolean),("DECIMAL",.exact),("FLOAT64",.binary64),("STRING",.chars)]
  for (target,kind) in classes do
    for nullable in [false,true] do
      let ty := target ++ (if nullable then "" else " NOT NULL")
      let columns := tags.map fun (k,_) => s!"n.{k} IS TYPED {ty} AS {k}"
      let q := "USE $saved MATCH (n:N) RETURN " ++ String.intercalate "," columns
      let bits := tags.map fun (_,tag) => if kind.accepts nullable tag then "1" else "0"
      let fields := String.intercalate "||" (tags.map fun (k,_) => k ++ "::int::text")
      let decl := String.intercalate "," (tags.map fun (k,_) => k ++ " boolean")
      conversionCheck s!"model property {target} {nullable}"
        s!"(SELECT {fields} FROM gql.request({sqlText q}) AS t({decl}))" (sqlText (String.join bits))
  let some changed := (installed.eraseName graph).install graph ⟨1,some 2⟩
    | throw (IO.userError "replacement")
  IO.println "SELECT gql.request('CREATE OR REPLACE GRAPH HOME_SCHEMA/lean_model ANY');
SELECT gql.request('USE /lean_model INSERT (:N {i:8})');"
  for (i,source) in ["","USE $saved "].zipIdx.map Prod.swap do
    let expected := if (resolvePrimary changed [] (.graph pinned)).isNone then "22G11" else "true"
    modelCheck s!"stale {i}" (source ++ "MATCH (n:N) RETURN TRUE AS v") "v::text" expected
  let forms : List (String × RootQualifier) := [("",.implicit),("/",.absolute),("./",.relative),
    ("HOME_SCHEMA/",.home),("CURRENT_SCHEMA/",.current)]
  for (i,(path,kind)) in forms.zipIdx.map Prod.swap do
    let token := (changed.locate kind [graph]).bind changed.pin
    let fresh := token == some ⟨1,some 2⟩
    modelCheck s!"name {i}" s!"USE {path}lean_model MATCH (n:N) RETURN n.i = 8 AS v" "v::text" (toString fresh)
  IO.println "SELECT gql.request('DROP GRAPH lean_model SESSION CLOSE');"
  -- §4.6.2 D5. Observing an execution error inside a DO block leaves
  -- the enclosing transaction unable to commit. Roll back each group
  -- of negative probes after checking its diagnostics.
  IO.println "BEGIN;"
  for nullable in [false,true] do
    let suffix := if nullable then "" else " NOT NULL"
    for (i,(source,value)) in [("TRUE",PlainValue.boolean true),("FALSE",.boolean false),
        ("NULL",.null)].zipIdx.map Prod.swap do
      modelLet s!"boolean {nullable} {i}" ("BOOLEAN" ++ suffix) source ⟨.boolean,nullable⟩ value
    for band in [CharBand.mk 0 1,CharBand.mk 1 2,CharBand.mk 2 4] do
      let ty := s!"STRING({band.lower},{band.upper})" ++ suffix
      let samples := [none,some "",some "a",some "東b",some "a   ",some "abcde"]
      for (i,value) in samples.zipIdx.map Prod.swap do
        let v := (value.map fun x => PlainValue.chars x.toList).getD .null
        modelLet s!"string {nullable} {band.upper} {i}" ty ((value.map sqlText).getD "NULL")
          ⟨.chars band,nullable⟩ v
  IO.println "ROLLBACK;"


/-- Only the inserted material tags are used here. Their payloads
fit these representative scalar types. Tag equality alone would not
prove value membership for arbitrary bounded strings and decimals. -/
private def familyIndex : StaticIndex PropertyClass :=
  let atom : Nat → TypeBody := fun
    | 0 => .boolean
    | 1 => .number true ⟨true,8,2⟩
    | 2 => .number false ⟨false,52,10⟩
    | _ => .character 131072
  let base : PropertyClass → TypeFamily := fun
    | .boolean => .boolean
    | .exact => .exact
    | .binary64 => .approx
    | .chars => .character
  ⟨⟨fun i => closedType (atom i),fun _ => false,id⟩,base,fun _ _ => true⟩

private def familyOrder := [0,1,2,3]

example : mostSpecific .text2024 familyIndex familyOrder [2,0,1] (some .exact) =
    some (.descriptor 1) := by decide
example : mostSpecific .text2024 familyIndex familyOrder [2,0,1] (some .chars) = none := by decide
example : mostSpecific .text2024 familyIndex familyOrder [] none = some .nullFallback := by decide
example : (UnionForm.mk true false [0,3]).dynamicNames = some ("ANY DATA","ANY",false,true) := by decide
example : (UnionForm.mk true false [0]).dynamicNames = none := by decide
example : !(permitRepair [.dynamicMismatch,.forbiddenFeature]) := by decide
example : !(permitRepair [.staticMismatch,.dynamicMismatch]) := by decide
example : permitRepair [.wellTyped,.dynamicMismatch] := by decide
example : orderedCombinations [.dynamic [0,1],.unchanged,.dynamic [2,3]] =
    [[some 0,none,some 2],[some 0,none,some 3],[some 1,none,some 2],[some 1,none,some 3]] := by decide

private def unionCheck (label expr expected : String) : IO Unit := do
  let q := "USE lean_union MATCH (n:T) RETURN " ++ expr ++ " AS v"
  conversionCheck ("union " ++ label)
    s!"(SELECT v::text FROM gql.request({sqlText q}) AS t(v boolean))" (sqlText expected)

private def unionTags : List (String × Option PropertyClass) :=
  [("b",some .boolean),("i",some .exact),("f",some .binary64),
   ("s",some .chars),("z",none),("m",none)]

private def unionSpellings (nullable : Bool) : List (String × UnionTree) :=
  let suffix := if nullable then "" else " NOT NULL"
  let b := "BOOLEAN" ++ suffix
  let e := "DECIMAL" ++ suffix
  let f := "FLOAT64" ++ suffix
  let s := "STRING" ++ suffix
  [(s!"ANY<{b}|{s}>",.join (.atom 0) (.atom 3)),
   (s!"ANY<{s}|{b}>",.join (.atom 3) (.atom 0)),
   (s!"ANY<{e}|{f}>",.join (.atom 1) (.atom 2)),
   (s!"ANY<{s}|{s}>",.join (.atom 3) (.atom 3)),
   (s!"ANY<{s}|ANY<{b}|{f}>>",.join (.atom 3) (.join (.atom 0) (.atom 2)))]

private def strictMember (i : Nat) (x : Option PropertyClass) :=
  (UnionForm.mk true false [i]).includes familyIndex x

private def strictAnswer : Except String Bool → String
  | .ok b => toString b
  | .error code => code

private def emitUnionChecks : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_union ANY');
SELECT gql.request('USE lean_union INSERT (:T {i:2,f:4E0,s:''3'',b:TRUE,z:NULL})');"
  for nullable in [false,true] do
    for (i,(ty,tree)) in (unionSpellings nullable).zipIdx.map Prod.swap do
      let parsed := if nullable then UnionTree.join tree .null else tree
      let some u := normalizeUnion .text2024 familyIndex.schema familyOrder parsed
        | throw (IO.userError "invalid scalar precedence")
      for (k,v) in unionTags do
        unionCheck s!"test {nullable} {i} {k}" s!"n.{k} IS TYPED {ty}" (toString (u.includes familyIndex v))
  let boolean := strictLeaf familyOrder (· == 0) (fun _ => true)
  for (a,x) in unionTags do
    let guardResult := strictDispatch boolean (fun _ => .ok x) strictMember
      (fun _ tag => .ok (tag == some .boolean))
    unionCheck ("condition " ++ a) s!"CASE WHEN n.{a} THEN TRUE ELSE FALSE END" (strictAnswer guardResult)
    for (b,y) in unionTags do
      for (op,keys) in [("||",[3]),("+",[1,2])] do
        let opts := OperandChoices.dynamic keys
        let arms := strictArms [opts,opts] (fun _ => true)
        -- The numeric null guard precedes the operator dispatch. String
        -- primaries must already have passed their own family checks.
        let hit := if op == "+" && (x.isNone || y.isNone) then Except.ok true else
          strictDispatch arms (fun _ => .ok [x,y]) (strictTests strictMember)
            (fun _ values => .ok (values.any Option.isNone))
        let label := if op == "+" then "sum" else "concat"
        unionCheck s!"{label} {a} {b}" s!"(n.{a} {op} n.{b}) IS NULL" (strictAnswer hit)
  IO.println "SELECT gql.request('DROP GRAPH lean_union');"


example : (OctetName.binary 2).resolve false =
    (OctetName.bytes 2 2).resolve false := by decide
example : OctetType.cast ⟨0,1,true⟩ [255,0] = ([255],some "01004") := by decide
example : OctetType.cast ⟨2,3,false⟩ [255] = ([255,0],none) := by decide
example : octetConcat 2 (some [128]) (some [1,0]) = .ok (some [128,1]) := by rfl
example : octetConcat 2 (some [128]) (some [1,255]) = .error "22001" := by rfl
example : octetSlice true none (some (-1)) = .ok none := by rfl
example : octetSlice true (some [0,255]) (some (-1)) = .error "22011" := by rfl
example : octetSlice true (some [0,255]) (some 1) = .ok (some [255]) := by rfl
example : octetTrim true true none (some []) = .ok none := by rfl
example : wordBytes (signedWord (-2147483648)) = [128,0,0,0] := by decide

#guard decide (stringScanTrace (ByteArray.mk #[]) = ⟨[],true⟩)
#guard decide (stringScanTrace (ByteArray.mk #[0,0xe2,0x82,0xac,0]) = ⟨[1,3,1],true⟩)
#guard decide (stringScanTrace (ByteArray.mk #[0,0xc2,0x80,0xff,0]) = ⟨[1,2],false⟩)
#guard decide (stringScanTrace (ByteArray.mk #[0xf4,0x8f,0xbf,0xbf,0xe2,0x82]) =
    ⟨[4],false⟩)
#guard decide (stringScanCursors (ByteArray.mk #[0,0xc2,0x80,0xff,0]) =
    [⟨0,5,0⟩,⟨1,4,1⟩,⟨3,2,2⟩])
#guard decide (stringScanCursors (ByteArray.mk #[0xe0,0xa0,0x80,0]) =
    [⟨0,4,0⟩,⟨3,1,1⟩,⟨4,0,2⟩])
example : stringScanReturn (ByteArray.mk #[0,0xff]) = -1 := by
  rw [string_scan_c_result]
  decide

example : viewStringProperty (ByteArray.mk #[0x14]) = some #[] := by decide
example : viewStringProperty (ByteArray.mk #[0x14,0x61,0,0x62]) =
    some #['a',Char.ofNat 0,'b'] := by decide
example : viewStringProperty (ByteArray.mk #[0x14,0x65,0xcc,0x81]) =
    some #['e',Char.ofNat 0x301] := by decide
example : viewStringProperty (ByteArray.mk #[0x14,0xc3,0xa9]) = some #['é'] := by decide
example : viewStringProperty (ByteArray.mk #[0x14,0xf4,0x8f,0xbf,0xbf]) =
    some #[Char.ofNat 0x10ffff] := by decide
example : viewStringProperty (ByteArray.mk #[0x14,0xc0,0x80]) = none := by decide
example : viewStringProperty (ByteArray.mk #[0x14,0xed,0xa0,0x80]) = none := by decide
example : viewStringProperty (ByteArray.mk #[0x14,0xf4,0x90,0x80,0x80]) = none := by decide
example : viewStringProperty (ByteArray.mk #[0x14,0x61,0,0xe2,0x82]) = none := by decide
example : viewStringProperty (ByteArray.mk #[0x16,0x14,0,0]) = none := by decide
example : rawStringPropertyLength (List.replicate 131072 '🙂').utf8Encode = 131072 := by
  rw [string_property_count_repeat]
  decide
example : rawStringPropertyLength ((List.replicate 131072 '🙂').utf8Encode ++ ByteArray.mk #[255]) =
    131073 := by
  rw [string_property_bad_end]
  decide

example : RequiredPropertyWire.read [0x11,0] = some (.boolean false) := by decide
example : RequiredPropertyWire.read [0x11,1] = some (.boolean true) := by decide
example : RequiredPropertyWire.read [0x11,255] = none := by decide
example : RequiredPropertyWire.read [0x16,0x11,0,0] = none := by decide
example : assignmentCheckStatus true (some false) (some false) = .accepted := rfl
example : assignmentCheckStatus true none (some true) = .nullNotAllowed := rfl
example : assignmentCheckStatus false none (some true) = .incompatibleType := rfl
example : assignmentCheckStatus false (some false) none = .invalidConstraint := rfl

example : RequiredPropertyWire.read [0x12,128,0,0,0] = some (.regularInteger (-2147483648)) := by
  exact (required_property_wire_iff _ _).mpr ⟨by decide,by decide⟩
example : RequiredPropertyWire.read [0x12,127,255,255,255] = some (.regularInteger 2147483647) := by
  exact (required_property_wire_iff _ _).mpr ⟨by decide,by decide⟩
example : RequiredPropertyWire.read [0x12,0,0,0] = none := by decide
example : RequiredPropertyWire.read (.approximate 0x8000000000000000 : RequiredPropertyWire).frame =
    some (.approximate 0x8000000000000000) := by decide
example : RequiredPropertyWire.read (.approximate 1 : RequiredPropertyWire).frame =
    some (.approximate 1) := by decide
example : RequiredPropertyWire.read (.approximate 0xffefffffffffffff : RequiredPropertyWire).frame =
    some (.approximate 0xffefffffffffffff) := by decide
example : RequiredPropertyWire.read (.approximate 0x7ff0000000000000 : RequiredPropertyWire).frame =
    none := by decide
example : RequiredPropertyWire.read (.approximate 0xfff8000000000000 : RequiredPropertyWire).frame =
    none := by decide


private def octetHex (xs : List UInt8) : String :=
  let digit := fun (n : Nat) => "0123456789abcdef".toList[n]?.getD '?'
  String.ofList (xs.flatMap fun x => [digit (x.toNat / 16),digit (x.toNat % 16)])

private def octetLiteral (xs : List UInt8) : String := s!"X'{octetHex xs}'"

private def octetAnswer : Except String (Option (List UInt8)) → String
  | .ok (some xs) => octetHex xs
  | .ok none => "null"
  | .error code => code

private def octetCheck (label query expected : String)
    (ty := "bytea") (scalar := "coalesce(encode(v,'hex'),'null')") : IO Unit :=
  conversionCheck ("octet " ++ label)
    s!"(SELECT {scalar} FROM gql.request({sqlText query}) AS t(v {ty}))" (sqlText expected)

private def emitOctetChecks : IO Unit := do
  let values : List (List UInt8) := [[],[0],[0,0],[0,128],[0,255],[0,255,0],[0,255,1],[255]]
  let targets : List (String × OctetName) :=
    [("BINARY(2)",.binary 2),("VARBINARY(1)",.varbinary 1),("BYTES(1,2)",.bytes 1 2)]
  for (spelling,form) in targets do
    let t := form.resolve true
    for (xs,i) in values.zipIdx do
      octetCheck s!"member {spelling} {i}"
        s!"RETURN {octetLiteral xs} IS TYPED {spelling} AS v"
        (toString (t.contains (some xs))) "boolean" "v::text"
      octetCheck s!"store {spelling} {i}"
        s!"LET x TYPED {spelling} = {octetLiteral xs} RETURN x"
        (octetAnswer ((t.store xs).map some))
  for (xs,i) in values.zipIdx do
    for (ys,j) in values.zipIdx do
      let x := octetLiteral xs
      let y := octetLiteral ys
      let order := octetCompare xs ys
      let cmp := match order with | .lt => "lt" | .eq => "eq" | .gt => "gt"
      octetCheck s!"order {i} {j}"
        s!"RETURN CASE WHEN {x} < {y} THEN 'lt' WHEN {x} = {y} THEN 'eq' ELSE 'gt' END AS v"
        cmp "text" "v"
    let ys : List UInt8 := [0,255]
    let result := octetConcat 65534 (some xs) (some ys)
    let digits := octetAnswer result
    let n := match result with | .ok v => (octetLength v).getD 0 | .error _ => 0
    let expr := s!"{octetLiteral xs} || {octetLiteral ys}"
    conversionCheck s!"octet concat {i}"
      s!"(SELECT encode(v,'hex') || ':' || n::text FROM gql.request({sqlText s!"RETURN {expr} AS v, BYTE_LENGTH({expr}) AS n"}) AS t(v bytea,n int))"
      (sqlText s!"{digits}:{n}")
  for (xs,i) in ([[],[0,0],[0,255,0,128,0]] : List (List UInt8)).zipIdx do
    for (name,left,right) in [("LEADING",true,false),("TRAILING",false,true),("BOTH",true,true)] do
      octetCheck s!"trim {i} {name}"
        s!"RETURN TRIM({name} X'00' FROM {octetLiteral xs}) AS v"
        (octetAnswer (octetTrim left right (some xs) (some [0])))
  for arg in [[],[0,255]] do
    octetCheck s!"bad trim {arg.length}" s!"RETURN TRIM({octetLiteral arg} FROM X'ff') AS v"
      (octetAnswer (octetTrim true true (some [255]) (some arg)))
  octetCheck "null concat" "RETURN X'ff' || NULL AS v"
    (octetAnswer (octetConcat 65534 (some [255]) none))
  -- Check packing and decoding independently, to expose paired endianness mistakes.
  for x in ([-2147483648,-2147483647,-65537,-257,-256,-1,0,1,255,256,65536,16909060,2147483647] : List Int) do
    let payload := wordBytes (signedWord x)
    let hex := octetHex payload
    let restored := (readWord payload).map readSigned
    conversionCheck s!"integer encode {x}"
      s!"right(gql.pack_property_scalar('{x}'::int)::text,8)" (sqlText hex)
    conversionCheck s!"integer decode {hex}"
      s!"(gql.unpack_property_scalar('\\x12{hex}'::gql.property_scalar)).whole::text"
      (sqlText ((restored.map toString).getD "invalid"))

example : positional10 [0,0,4,5,6] = 456 := by decide
example : (DecimalMantissa.mk [0,1] [2,3,0]).exact true = ⟨-1230,3⟩ := by decide
example : (SignedMagnitude.mk true 0).applySign true = ⟨false,0⟩ := by decide
example : literalMagnitude binary32Grid 1 2 = .ok 0 := by rfl
example : literalMagnitude binary32Grid 2 3 = .ok 1 ∧
    literalMagnitude binary32Grid (binary32Grid.top + 1) 1 = .error "42000" := by
  exact ⟨rfl, rfl⟩

private def decimalSource (s : String) : List (Fin 10) :=
  s.toList.map fun c => ⟨(c.toNat - 48) % 10,Nat.mod_lt _ (by decide)⟩

private def signedCheck (label term expected : String) : IO Unit :=
  conversionCheck ("mantissa " ++ label)
    s!"(SELECT encode(float8send(v),'hex') FROM gql.request({sqlText s!"RETURN {term} AS v"}) AS t(v float8))"
    (sqlText expected)

/-- Check positional input before rounding. Include one decimal unit
on each side of the subnormal midpoint, and the first integer exceeding
the maximum, which would otherwise round back to the same bits. -/
private def emitMantissaChecks : IO Unit := do
  for ((w,f),i) in [("000",""),("00123","0400"),("","01"),("1","0"),
      ("9007199254740993",""),("999999999999999999999","00001")].zipIdx do
    let m : DecimalMantissa := ⟨decimalSource w,decimalSource f⟩
    for minus in [false,true] do
      let x := m.exact minus
      let token := (if minus then "-" else "+") ++ w ++ (if f.isEmpty then "" else "." ++ f)
      let q := sqlText s!"RETURN {token} AS v"
      conversionCheck s!"mantissa exact {i} {minus}"
        s!"(SELECT trim_scale(v * power(10::numeric,scale(v)))::text || ':' || scale(v)::text FROM gql.request({q}) AS t(v numeric))"
        (sqlText s!"{x.coefficient}:{x.scale}")
  let midpoint : Nat := 5^1075
  let largest : Nat := (2^53-1)*2^971
  let sources : List (String × String × Int) := [
    ("0","",0),("1","",-324),("3","",-324),("25","",-324),
    (toString (midpoint-1),"",-1075),(toString midpoint,"",-1075),(toString (midpoint+1),"",-1075),
    ("1","00000000000000011102230246251565404236316680908203125",0),
    ("1","00000000000000011102230246251565404236316680908203126",0),
    ("1","00000000000000033306690738754696212708950042724609375",0),
    ("125","00",-3),("0","125",2),("9007199254740993","",0),
    (toString largest,"",0),(toString (largest+1),"",0),("1","",309)]
  for ((w,f,e),i) in sources.zipIdx do
    let m : DecimalMantissa := ⟨decimalSource w,decimalSource f⟩
    let token := w ++ (if f.isEmpty then "" else "." ++ f) ++ "e" ++ toString e
    for minus in [false,true] do
      let term := (if minus then "-" else "+") ++ token
      let label := s!"{i} {minus}"
      match m.literal e minus with
      | .error code => signedCheck ("raw " ++ label) term code
      | .ok y =>
        signedCheck ("raw " ++ label) term (bitsText false y.bits)
        if i < 7 then
          signedCheck ("sign " ++ label) s!"-({term})" (bitsText false (y.applySign true).bits)
        if i < 7 || i == 10 || i == 13 then
          let quotient := (FloatOp.div.combine ⟨1,1⟩ y.value).finish
          let answer := match quotient with
            | .error code => code
            | .ok x => bitsText false (binary64Grid.encode (x.num < 0) x.num.natAbs)
          signedCheck ("divide " ++ label) s!"1e0 / ({term})" answer

private def emitOctetConversionChecks : IO Unit := do
  let source : List (Option (List UInt8)) :=
    [none,some [],some [255],some [128,0],some [128,0,0],some [128,0,255]]
  let targets : List (String × OctetName) :=
    [("BINARY(2)",.binary 2),("VARBINARY(1)",.varbinary 1),("BYTES(1,2)",.bytes 1 2)]
  IO.println "\\set VERBOSITY sqlstate\nSET client_min_messages = notice;"
  for ((name,form),j) in targets.zipIdx do
    let t := form.resolve true
    for (value,i) in source.zipIdx do
      let x := (value.map octetLiteral).getD "NULL"
      let (result,status) := match value with
        | none => ("null","00000")
        | some xs =>
          let (bytes,warning) := t.cast xs
          (octetHex bytes,warning.getD "00000")
      IO.println s!"\\warn LEAN-CAST {j} {i} {status}"
      octetCheck s!"cast {j} {i}" s!"RETURN CAST({x} AS {name}) AS v" result
      IO.println "\\warn LEAN-CAST-END"
  IO.println "\\set VERBOSITY default\nRESET client_min_messages;"
  for (value,i) in source.zipIdx do
    let x := (value.map octetLiteral).getD "CAST(NULL AS BYTES(3))"
    for (op,right) in [("LEFT",false),("RIGHT",true)] do
      -- ID085 gives the bare NULL a nonnumeric type. A typed NULL
      -- reaches the numeric length semantics of octetSlice.
      octetCheck s!"slice {i} {op} NULL" s!"RETURN {op}({x},NULL) AS v" "42000"
      for size in ([none,some (-1),some 0,some 1,some 2,some 18446744073709551616] : List (Option Int)) do
        let n := (size.map toString).getD "CAST(NULL AS INT)"
        octetCheck s!"slice {i} {op} {n}" s!"RETURN {op}({x},{n}) AS v"
          (octetAnswer (octetSlice right value size))

example : annotateParameter (fun x y : Nat => decide (x ≤ y)) [("k",3)] [("k",4)] [] "k" = none := by decide
example : annotateParameter (fun x y : Nat => decide (x ≤ y)) [("k",3)] [("k",2)] [("k",5),("k",1)] "k" =
    some 1 := by decide
example : ValueSpec.read (RequestContext.start [("k",some 3)] [("k",none)]) "u" (.parameter "k") =
    some (.inl none) := by decide
example : bindingValue (ExecutionFrame.root.child
    (singletonFields [("a",1)] [⟨["a"],[]⟩] ["a"])) "a" = some none := by decide
example : bindingValue (ExecutionFrame.root.child
    (singletonFields [("a",1)] [⟨["b"],[]⟩,⟨["a"],[("a",3)]⟩] ["a"])) "a" = some (some 3) := by decide
example : elementProperty (fun _ => [("k",some 1)]) "k" true (fun _ => false) (some 4) =
    .error "22G12" := by rfl
example : whenCondition none [.equal (some 1),.missing false] = some true := by decide
example : searchedValue (fun _ => .error "22003" : Option Int → ChoiceValue Int)
    (.error "22012") [(some true,.ok (some 2))] = .error "22003" := by rfl

private def choiceOutput (x : ChoiceValue Int) : String :=
  match x with
  | .ok (some n) => toString n
  | .ok none => "null"
  | .error code => code

private def choiceCheck (label expr : String) (x : ChoiceValue Int) (args := "") : IO Unit :=
  let input := sqlText s!"RETURN {expr} AS v"
  conversionCheck ("choice " ++ label)
    s!"(SELECT coalesce(trim_scale(v)::text,'null') FROM gql.request({input}{args}) AS t(v numeric))"
    (sqlText (choiceOutput x))

private def choiceArgs (v : Option Int) :=
  let arg := match v with
    | none => "NULL::gql.property_scalar"
    | some n => s!"gql.pack_property_scalar({n})"
  s!",ARRAY[ROW('k',{arg})::gql.parameter]"

private def choiceSimple (x : Option Int) : ChoiceValue Int :=
  let arms : List (List WhenTest × ChoiceValue Int) :=
    [([.missing false,.equal (some 1)],.ok (some 7)),([.less 3],.ok (some 9)),
      ([.equal (some 2)],.ok (some 3))]
  searchedValue Except.ok (.ok none) (arms.map (lowerWhen x))

private def choiceMatches : List (List (String × Int)) :=
  [[("a",1),("e",11),("b",2)],[("a",2),("e",12),("b",3)]]

private def choiceProperties : Int → RowFields
  | 1 => [("k",some 1)]
  | 2 | 11 => [("k",some 2)]
  | 3 => [("k",some 3)]
  | _ => []

private def choiceProperty (row : RowFields) (name : String) : Option Int :=
  let id := bindingValue (ExecutionFrame.root.child row) name
  match elementProperty choiceProperties "k" true (fun _ => true) id.join with
  | .ok n => n
  | .error _ => none

private def emitChoiceChecks : IO Unit := do
  let values : List (Option Int) := [none,some (-1),some 0,some 1,some 2,some 3]
  let simple := "CASE $k WHEN IS NULL, 1 THEN 7 WHEN < 3 THEN 9 WHEN 2 THEN 3 END"
  let searched := "CASE WHEN $k IS NULL OR $k = 1 THEN 7 WHEN $k < 3 THEN 9 WHEN $k = 2 THEN 3 END"
  for (v,i) in values.zipIdx do
    let q := RequestContext.start [] [("k",v)]
    let some (.inl x) := ValueSpec.read q "u" (.parameter "k")
      | throw (IO.userError "parameter not bound")
    let args := choiceArgs v
    choiceCheck s!"simple {i}" simple (choiceSimple x) args
    choiceCheck s!"searched {i}" searched (choiceSimple x) args
    choiceCheck s!"raise {i}" "CASE WHEN $k IS NULL THEN 1/0 WHEN $k < 3 THEN 2 ELSE 1/0 END"
      (searchedValue Except.ok (.error "22012")
        [(nullPredicate false x,.error "22012"),(WhenTest.eval x (.less 3),.ok (some 2))]) args
    for (y,j) in values.zipIdx do
      let token := (y.map toString).getD "NULL"
      -- The first NULLIF argument preserves the parameter carrier.
      let source := sqlText s!"RETURN NULLIF($k,{token}) AS v"
      conversionCheck s!"choice nullif {i} {j}"
        s!"(SELECT coalesce(v::text,'null') FROM gql.request({source}{args}) AS t(v jsonb))"
        (sqlText (choiceOutput (nullIfInt x y)))
      choiceCheck s!"coalesce {i} {j}" s!"COALESCE($k,{token},1/0)"
        (coalesceValue [.ok x,.ok y,.error "22012"]) args
  choiceCheck "unbound" simple (.error "42000")
  let some (.inr principal) := ValueSpec.read (RequestContext.start [] []) "principal" .principal
    | throw (IO.userError "missing principal")
  conversionCheck "choice user"
    "(SELECT (v = SESSION_USER)::text FROM gql.request('RETURN SESSION_USER AS v') AS t(v text))"
    (sqlText (toString (principal == "principal")))
  IO.println "SELECT gql.request('CREATE GRAPH lean_choice ANY');
SELECT gql.request('USE lean_choice INSERT (a:T {k:1})-[:R {k:2}]->(b:T {k:2})-[:R]->(c:T {k:3}), (d:T)');"
  for (source,j) in ["a","e","b"].zipIdx do
    for (v,i) in values.zipIdx do
      let test := if v.isSome then WhenTest.equal v else .missing false
      let suffix := if v.isSome then "= $k" else "IS NULL"
      let args := if v.isSome then choiceArgs v else ""
      let cond := fun full => test.eval (choiceProperty (singletonFields full [] [source]) source)
      let rows := selectWhere choiceMatches cond
      let output := rows.map fun full =>
        let row := yieldSingletons ExecutionFrame.root full ["a","e","b"]
        String.intercalate "/" (["a","e","b"].map fun k => choiceOutput (.ok (choiceProperty row k)))
      let q := s!"USE lean_choice MATCH (a:T)-[e:R]->(b:T) WHERE {source}.k {suffix} YIELD a,e,b RETURN a.k AS a, e.k AS e, b.k AS b"
      let fields := String.intercalate " || '/' || " (["a","e","b"].map fun k =>
        s!"coalesce(gql._property_frame_to_jsonb({k})::text,'null')")
      conversionCheck s!"choice match {j} {i}"
        s!"(SELECT coalesce(string_agg({fields},',' ORDER BY {fields}),'') FROM gql.request({sqlText q}{args}) AS t(a gql.property_scalar,e gql.property_scalar,b gql.property_scalar))"
        (sqlText (String.intercalate "," output))
  IO.println "SELECT gql.request('DROP GRAPH lean_choice');"

example : (resolveRootGraph ⟨none,false,[]⟩ [(['g'],.graphType)] ['g']).toOption =
    none := by decide

example : (resolveRootGraph ⟨none,false,[]⟩ [] ['g']).toOption =
    some none := by decide

example : elementDegree true (fun _ => [none,some .edge,some .node]) (.list true none 0) := by decide
example : ¬elementDegree true (fun _ => [some .node,some .path]) (.list true none 0) := by decide
example : ¬elementDegree true (fun _ => [some .node]) (.list false none 0) := by decide
example : ¬elementDegree false (fun _ => []) (.list true none 0) := by decide
example : ¬ReturnOrderScope.check ⟨["k"],["n"],some [],false,false⟩ ["n"] false false := by decide
example : ¬ReturnOrderScope.check ⟨["k"],["n"],none,false,true⟩ ["k"] true false := by decide
example : ReturnOrderScope.check ⟨["k"],["n"],none,false,true⟩ [] false true := by decide

private def emitTerminalChecks : IO Unit := do
  let parents : List (String × GraphParent) := [
    ("",⟨none,false,[]⟩), ("/",⟨some (.absolute []),false,[]⟩),
    ("./",⟨some .dot,true,[]⟩), ("HOME_SCHEMA/",⟨some .home,true,[]⟩),
    ("CURRENT_SCHEMA/",⟨some .current,true,[]⟩),
    ("../",⟨some (.ascend 0 []),true,[]⟩), ("../../",⟨some (.ascend 1 []),true,[]⟩),
    ("../d/",⟨some (.ascend 0 ["d"]),true,[]⟩),
    ("/s/",⟨some (.absolute ["s"]),true,[]⟩),
    ("/d/s/",⟨some (.absolute ["d","s"]),true,[]⟩),
    ("./p.",⟨some .dot,true,["p"]⟩), ("p.",⟨none,false,["p"]⟩),
    ("HOME_SCHEMA/p.q.",⟨some .home,true,["p","q"]⟩),
    ("HOME_SCHEMA ",⟨some .home,false,[]⟩), (". ",⟨some .dot,false,[]⟩),
    ("/ /* gap */ /",⟨some (.absolute []),true,[]⟩)]
  let name := "lean_terminal".toList
  let ddl := fun tag (stmt : String) (state : Option RootSchema) =>
    conversionCheck ("terminal " ++ tag)
      s!"(SELECT count(*)::text FROM (SELECT gql.request({sqlText stmt})) AS effects)"
      (sqlText (if state.isSome then "0" else "42000"))
  for ((path,p),i) in parents.zipIdx do
    let create := s!"CREATE GRAPH {path}lean_terminal ANY"
    let first := if p.qualifier.isSome then createOpenErased [] name else none
    ddl s!"create {i}" create first
    if let some s := first then
      let some (alt,q) := parents[(i+1)%5]? | throw (IO.userError "missing schema route")
      ddl s!"duplicate {i}" s!"CREATE GRAPH {alt}lean_terminal ANY" (createOpenErased s name)
      let after := dropRootGraph q s name
      ddl s!"drop {i}" s!"DROP GRAPH {alt}lean_terminal" after
      ddl s!"missing {i}" s!"DROP GRAPH {path}lean_terminal" (after.bind fun a => dropRootGraph p a name)
  IO.println "SELECT gql.request('CREATE GRAPH lean_terminal ANY');"
  IO.println "SELECT gql.request('USE lean_terminal INSERT (a:T {k:1,s:''b''})-[:R]->(b:T {k:2,s:''a''})-[:R]->(c:T {k:3,s:''c''})');"
  let base := "USE lean_terminal MATCH (n:T) RETURN "
  let order := fun tag (scope : ReturnOrderScope) (free : List String) (agg : Bool)
      (projection keys : String) (input : List (Nat × String)) => do
    let req := base ++ projection ++ " ORDER BY " ++ keys
    let ordered := pageRows input (some fun a b => decide (a.2 ≤ b.2)) 0 none
    let answer := if scope.check free false agg then
        String.intercalate "," (ordered.map (toString ∘ Prod.fst)) else "42000"
    conversionCheck ("terminal " ++ tag)
      s!"(SELECT string_agg(id::text,',' ORDER BY pos) FROM ROWS FROM(gql.request({sqlText req}) AS (id int)) WITH ORDINALITY t(id,pos))"
      (sqlText answer)
  let plain : ReturnOrderScope := ⟨["id"],["n"],none,false,false⟩
  let distinct := {plain with distinct := true}
  let grouped := {plain with groups := some ["id"]}
  let project := "CAST(n.k AS INT) AS id"
  let rows := [(1,"b"),(2,"a"),(3,"c")]
  order "hidden" plain ["n"] false project "n.s NEXT RETURN *" rows
  order "distinct" distinct ["n"] false ("DISTINCT " ++ project) "n.s" rows
  order "aggregate" plain [] true project "COUNT(*)" rows
  order "group" grouped ["id"] true (project ++ " GROUP BY id") "COUNT(*) DESC,id"
    (rows.map fun r => (r.1,toString r.1))
  order "alias" distinct ["id"] false ("DISTINCT " ++ project) "id DESC"
    (rows.map fun r => (r.1,toString (4-r.1)))
  let edges : List (Int × Int × Int) := [(1,10,2),(2,11,3)]
  let bindings := fun a e b => edges.map fun (x,y,z) =>
    [(a,some x),(e,some y),(b,some z)]
  for ((a,e,b),i) in [("x","f","z"),("m","f","z"),("n","f","z"),("x","e","z"),
      ("n","e","z"),("m","e","z"),("x","f","m"),("x","e","n")].zipIdx do
    let pattern := "USE lean_terminal MATCH (n:T)-[e:R]->(m:T) MATCH (" ++ a ++
      ":T)-[" ++ e ++ ":R]->(" ++ b ++ ":T) RETURN CAST(n.k AS INT) AS v"
    let joined := joinBags integerJoin (bindings "n" "e" "m") (bindings a e b)
    conversionCheck s!"terminal join {i}"
      s!"(SELECT count(*)::text FROM gql.request({sqlText pattern}) AS t(v int))"
      (sqlText (toString joined.length))
  IO.println "SELECT gql.request('DROP GRAPH lean_terminal');"
  let strings := ["","A","Aa","a","é","é","߿","ࠀ","Ａ","𐀀","🦁"]
  for (a,i) in strings.zipIdx do
    for (b,j) in strings.zipIdx do
      let expr := s!"RETURN '{a}' < '{b}' AS v"
      let key := fun (s : String) => s.toList.map (utf8OrderKey ∘ Char.toNat)
      conversionCheck s!"terminal collation {i} {j}"
        s!"(SELECT v::text FROM gql.request({sqlText expr}) AS t(v boolean))"
        (sqlText (toString (compare (key a) (key b) == .lt)))

example : bindingNormal [("y","STRING"),("x","BOOLEAN")] =
    bindingNormal [("x","BOOLEAN"),("y","STRING")] :=
  (binding_normal_iff _ _ (by decide)).mpr (.swap ..)
example : tableNF true [("z", some [1,2]), ("a", none)] =
    tableNF true [("a", none), ("z", some [1,2])] :=
  (table_nf_iff _ _ _ _ (by decide)).mpr ⟨rfl, .swap ..⟩
example : tableNF false [("a", some [1])] ≠ tableNF true [("a", some [1])] := by decide
example : tableNF true [("a", (none : Option Nat))] ≠
    tableNF true [("a", some 0)] := by simp [tableNF, bindingNormal]
example : tableNF false ([] : List (String × Nat)) = (false, []) := by simp [tableNF, bindingNormal]
example : (tableDescriptor []).2.2 = [] := List.mergeSort_of_pairwise .nil
example : copyOpenRef .edge true (some ⟨1,.node,3,0⟩) = none := by decide
example : copyOpenRef .node true none = some none := by decide
example : copyOpenRef .node false none = none := by decide
example : primaryAllowed 0 true .nothing none := by decide
example : ¬primaryAllowed 1 true .nothing none := by decide
example : primaryAllowed 4 false .nullType none := by decide
example : ¬primaryAllowed 1 false (.node [] 0) (some .edge) := by decide

/-- For this fixture alone, the only combining mark is acute, the only
canonical pair is e + acute, and the two compatibility mappings are
fullwidth A and the ff ligature. U+0000 remains a composition boundary. -/
private def fixtureNormal (form : UnicodeForm) (s : List Char) : List Char :=
  let canonical := (String.ofList s).replace "é" "é"
  let compat := if form == .nfkc || form == .nfkd then
    (canonical.replace "Ａ" "A").replace "ﬀ" "ff" else canonical
  (if form == .nfc || form == .nfkc then compat.replace "é" "é" else compat).toList

private def emitSiteChecks : IO Unit := do
  let forms : List (String × Option UnicodeForm) :=
    [("",none),("NFC ",some .nfc),("NFD ",some .nfd),("NFKC ",some .nfkc),("NFKD ",some .nfkd)]
  let samples : List (Option String) := none :: ["","e","é","é","Ａ","ﬀ","Ａé","éﬀ",
    "e\x00́","\x00é","é\x00é","Ａ\x00ﬀ","\x00"].map some
  for ((keyword,form),f) in forms.zipIdx do
    for (s,i) in samples.zipIdx do
      let token := (s.map fun t => "'" ++ t.replace "\x00" "\\u0000" ++ "'").getD "NULL"
      for neg in [false,true] do
        let op := if neg then "NOT " else ""
        let expr := s!"RETURN (({token})) IS {op}{keyword}NORMALIZED AS v"
        let result := isNormalized fixtureNormal form neg (s.map String.toList)
        conversionCheck s!"site unicode {f} {i} {neg}"
          s!"(SELECT coalesce(v::text,'null') FROM gql.request({sqlText expr}) AS t(v boolean))"
          (sqlText ((result.map toString).getD "null"))
  IO.println "SELECT gql.request('CREATE GRAPH lean_scalar_site ANY');"
  IO.println "SELECT gql.request('USE lean_scalar_site INSERT (a:T)-[:R]->(b:T)-[:R]->(c:T)');"
  let node := fun (i : Nat) => (⟨1,.node,i,1⟩ : RefKey)
  let edge := fun (i : Nat) => (⟨1,.edge,i,1⟩ : RefKey)
  let refs := [("n",node 1),("m",node 2),("e",edge 4),("f",edge 5)]
  let matchSite := "USE lean_scalar_site MATCH (n:T)-[e:R]->(m:T)-[f:R]->(z:T) RETURN "
  for (a,x) in refs do
    for (b,y) in refs do
      for (op,neg) in [("=",false),("<>",true)] do
        let expr := matchSite ++ s!"(({a})) {op} ({b}) AS v"
        let body : RefKey → TypeBody := fun k => if k.kind == .node then .node ["T"] 0
          else .edge ⟨["R"],0,⟨true,0,0⟩⟩
        let cmp := Observed.compare (.ref x) (.ref y)
        let actual := if primaryAllowed 2 false (body x) (some x.kind) &&
            primaryAllowed 1 false (body y) (some y.kind) && cmp.comparable then
            ((if neg then notNullable cmp.equal else cmp.equal).map toString).getD "null"
          else "42000"
        conversionCheck s!"site ref {a} {b} {neg}"
          s!"(SELECT coalesce(v::text,'null') FROM gql.request({sqlText expr}) AS t(v boolean))"
          (sqlText actual)
  IO.println "SELECT gql.request('DROP GRAPH lean_scalar_site');"

  let a := ("a","BOOLEAN","TRUE","true")
  let c := ("c","STRING","'hi'","hi")
  let z := ("z","INT","1","1")
  for row in [[a,c,z],[a,z,c],[c,a,z],[c,z,a],[z,a,c],[z,c,a]] do
    let order := String.join (row.map Prod.fst)
    let expr := "RETURN " ++ String.intercalate "," (row.map fun (k,_,t,_) => t ++ " AS " ++ k) ++
      " NEXT RETURN *"
    let header := row.map fun (k,ty,_,_) => (k,ty)
    let values := row.map fun (k,_,_,v) => (k,v)
    let normal := (tableDescriptor header).2.2
    let answer := String.intercalate "/" (normal.map fun (k,_) => (values.lookup k).getD "?")
    conversionCheck s!"site header {order}"
      s!"(SELECT a::text || '/' || c || '/' || z::text FROM gql.request({sqlText expr}) AS t(a boolean,c text,z numeric))"
      (sqlText answer)

example : startAgentRequest "b" none [] (some {principal := "a",stopping := true}) =
    none := by decide
example : (AgentSession.attach "b" none (some {principal := "a",settings := [("u",some 7)]})).settings =
    [] := by decide
example : (AgentSession.attach "a" none (some {principal := "a",settings := [("u",some 7)]})).settings =
    [("u",some 7)] := by decide
example : activeSlot WorkingLocation.schema [{graph := some none},{schema := some .current}] =
    some .current := by decide
example : activeSlot WorkingLocation.graph [{schema := some .current}] = none := by decide

private def grammarHoles : Bool → Option (Rhs Bool Unit)
  | true => some (.choice (.named false) (.literal ()))
  | false => none

private def holeLo (k : Bool) : Option (List Bool) := if k then some [true,false] else none
private def holeHi (k : Bool) : Option (List Bool) := if k then holeLo k else some [false]

example : boundaryCheck grammarHoles () [false,true] holeLo holeHi := by decide
example : ¬boundaryCheck grammarHoles () [false,true] holeLo holeLo := by decide
example : ¬boundaryCheck grammarHoles () [false,true] holeHi holeHi := by decide
example : boundedUnary (.named true : Rhs Bool Unit) id (fun _ => true) = some true := by decide
example : boundedUnary (.named false : Rhs Bool Unit) id (fun _ => true) = none := by decide
example : boundedUnary (.choice (.named true) (.plus (.named false)) : Rhs Bool Unit)
    id (fun _ => true) = none := by decide
example : boundedUnary (.optional (.named false) : Rhs Bool Unit)
    id (fun _ => true) = some false := by decide
example : boundedUnary (.sequence (.named false) (.named false) : Rhs Bool Unit)
    id (fun _ => true) = some false := by decide

example : witnessShape 667 "9e9" := by decide
example : ¬witnessShape 667 "9+9" := by decide
example : ¬witnessShape 667 "9E" := by decide
example : ¬witnessShape 712 "0" := by decide
example : witnessShape 713 "0" := by decide
example : ¬witnessShape 713 "#" := by decide
example : ¬witnessShape 766 "x*/" := by decide
example : ¬witnessShape 766 (String.singleton (Char.ofNat 8238)) := by decide
example : ¬witnessShape 767 " " := by decide
example : ¬witnessShape 767 "x\n" := by decide
example : lexicalWitness 756 = none := by decide
example : (withWitnesses (fun _ : Bool => some (.named false : Rhs Bool String))
    (fun _ => some "x") true).isSome := by decide
example : leftEmit (grammarFloor (withWitnesses (fun _ : Bool => some (.named false))
    (fun _ => some "x"))) [true,true] [.named true] = none := by decide

private def routeBody : Bool → Option (Rhs Bool Unit)
  | true => some (.choice (.named true) (.sequence (.named false) (.named false)))
  | false => some (.literal ())

example : checkRoute routeBody (fun _ => true) [true,true,false] := by decide
example : ¬checkRoute routeBody (fun _ => true) [false,true] := by decide
example : ¬checkRoute routeBody id [true,false] := by decide
example : ¬checkRoute routeBody id [] := by decide
example : (Rhs.sequence (.named true) (.named false) : Rhs Bool Unit).references id =
    [] := by decide
example : (Rhs.sequence (.named true) (.named true) : Rhs Bool Unit).references id =
    [true,true] := by decide
example : decideInput ⟨some [],none⟩ .unreviewed = .unknown := by decide
example : decideInput ⟨some [],none⟩ (.explicit .unset) = .specified .unset := by decide
example : decideInput ⟨some [],none⟩ .absent = .inheritGroup ⟨some [],none⟩ := by decide
example : decideOutput none [.unset] .absent = .unknown := by decide
example : decideOutput (some true) [.unset] .unreviewed = .unknown := by decide
example : decideOutput (some true) [.unset] .absent = .inheritGroup .unset := by decide
example : decideOutput (some true) [] .absent = .unknown := by decide
example : decideOutput (some true) [.unset,.unset] .absent = .unknown := by decide
example : decideOutput (some false) [.unset] .absent = .noDefault := by decide
example : decideOutput none [] (.explicit .unset) = .specified .unset := by decide

private def positionList : Rhs Nat String := listBody 3 1
example : isListBody 3 1 positionList := by decide
example : ¬isListBody 1 3 positionList := by decide
example : ¬isListBody 3 1 (.plus (.named 3) : Rhs Nat String) := by decide
example : (3 :: listTail 3 1 3)[4]? = some 3 := by decide
example : (3 :: listTail 3 1 3)[5]? = some 1 := by decide
example : (3 :: listTail 3 1 3)[7]? = none := by decide
example : isCompositeBody 1 2 3 (compositeBody 1 2 3 : Rhs Nat String) := by decide
example : ¬isCompositeBody 1 2 3 (compositeBody 3 2 1 : Rhs Nat String) := by decide
example : extraShape 640 "x" := by decide
example : ¬extraShape 641 "\"" := by decide
example : ¬extraShape 756 "x" := by decide
example : ¬extraShape 782 "1" := by decide
example : ¬extraShape 814 "e" := by decide
example : extraWord 643 = none := by decide

private def sampleChain : List (DescriptorStep Nat) :=
  [⟨(.unset,0),(.unset,1),true⟩,
   ⟨(⟨some [],none⟩,2),(.unset,3),true⟩,
   ⟨(.unset,4),(.unset,5),true⟩]
example : descriptorWalk (.unset,6) (fun i => (⟨i.1,none⟩,i.2)) sampleChain =
    (⟨⟨some [],none⟩,none⟩,2) := by decide
example : descriptorWalk (.unset,6) (fun i => (⟨i.1,none⟩,i.2))
    (⟨(.unset,7),(.unset,8),false⟩ :: sampleChain) = (.unset,8) := by decide

example : ({} : UnitLayout).accept := by decide
example : ¬({preference := true} : UnitLayout).accept := by decide
example : ¬({columns := ["k"]} : UnitLayout).accept := by decide
example : ¬({table := {present := false}} : UnitLayout).accept := by decide
example : ¬({element := {nullable := true}} : UnitLayout).accept := by decide
example : ¬({fixed := {openType := true}} : UnitLayout).accept := by decide
example : compactOutcome 17 (.ok (.table ⟨[],[]⟩)) = some ⟨.empty,0⟩ := by decide
example : compactOutcome 17 (.ok (.table .unit) [.nullEliminated]) = some ⟨.table,17⟩ := by decide
example : compactOutcome 17 (.ok (.scalar (some 1))) = none := by decide

private def liveSnapshot : FrameSnapshot := ⟨⟨.empty,17⟩,some 12⟩
example : liveSnapshot.descend [true,true] = liveSnapshot := by decide
example : (liveSnapshot.descend [true,false,true]).plan = none := by decide
example : nestedReturn true true true liveSnapshot.reply ⟨.omitted,0⟩ = none := by decide
example : nestedReturn true true true liveSnapshot.reply ⟨.empty,17⟩ = none := by decide
example : nestedReturn true true false liveSnapshot.reply ⟨.table,23⟩ =
    some liveSnapshot.reply := by decide
example : nestedReturn true false false liveSnapshot.reply ⟨.omitted,17⟩ = none := by decide
example : nestedReturn true true true liveSnapshot.reply
    (liveSnapshot.reply.keep 23).page = some ⟨.empty,17⟩ := by decide

example : ProjectedScalar.same .null .null ∧
    (Compared.nullable Observed.compare none none).equal = none := ⟨rfl,rfl⟩

example : checkedDistinct none (some (.truth false)) = .ok true ∧
    (Compared.nullable Observed.compare none (some (.truth false))).equal = none := ⟨rfl,rfl⟩

example : ProjectedScalar.same (.number false ⟨-25,1⟩) (.number true ⟨-250,2⟩) ∧
    (Observed.compare (.number false ⟨-25,1⟩) (.number true ⟨-250,2⟩)).identical = false :=
  ⟨rfl,rfl⟩

example : checkedDistinct (some (.truth false)) (some (.number false ⟨0,0⟩)) =
    .error "22G04" := rfl

example : DistinctDomain.scan .missing [.missing,.number,.missing] = some .number := rfl
example : DistinctDomain.scan .missing [.truth,.missing,.text] = none := rfl
example : ScalarProjection.validate (n := 0) [Fin.elim0,Fin.elim0] = true := by decide
example : ScalarProjection.validate (n := 3) [] = true := by decide

private def leftDistinctRecord : ScalarProjection 3 := fun k =>
  if k.val = 2 then .text ['x'] else .number false ⟨1,0⟩

private def rightDistinctRecord : ScalarProjection 3 := fun k =>
  if k.val = 2 then .truth true else .number false ⟨2,0⟩

example :
    checkedDistinct (leftDistinctRecord 0).observed (rightDistinctRecord 0).observed = .ok true ∧
    ScalarProjection.checkedDistinctRows [leftDistinctRecord,rightDistinctRecord] = .error "22G04" :=
  by constructor <;> rfl

private def numericDistinctRecord (approximate : Bool) (x : FixedValue) : ScalarProjection 2 :=
  fun k => if k.val = 0 then .number approximate x else .null

example :
    (match ScalarProjection.checkedDistinctRows [numericDistinctRecord false ⟨12,1⟩,
        numericDistinctRecord true ⟨120,2⟩,numericDistinctRecord false ⟨13,1⟩] with
      | .ok out => decide (out.map (fun row => (row 0).observed) =
          [some (.number false ⟨12,1⟩),some (.number false ⟨13,1⟩)])
      | .error _ => false) = true := by decide +kernel

example : let empty : ScalarProjection 0 := Fin.elim0
    (match ScalarProjection.checkedDistinctRows [empty,empty] with
    | .ok out => out.length == 1
    | .error _ => false) = true := by decide +kernel

example : let output := checkedScalarDistinctReturn [
    ⟨[1],.ok [leftDistinctRecord,rightDistinctRecord]⟩,⟨[2],.error "22023"⟩,⟨[3],.ok []⟩]
    output.warnings = [1,2] ∧ output.result = .error "22023" := by constructor <;> rfl

example : let output := checkedScalarDistinctReturn [
    ⟨[1],.ok [leftDistinctRecord]⟩,⟨[2],.ok [rightDistinctRecord]⟩,⟨[3],.ok []⟩]
    output.warnings = [1,2,3] ∧ output.result = .error "22G04" := by constructor <;> rfl

private def nestedFixtureObserve (_ : List DistinctPosition) : ConstructedValue → ProjectedScalar
  | .integer n .float64Type => .number true ⟨n,1⟩
  | .integer n _ => .number false ⟨n,0⟩
  | .scalar .boolType => .truth true
  | .scalar .stringType => .text ['1']
  | _ => .null

private def nestedFixtureRow (first : Int) (tail : ConstructedValue) : ConstructedValue :=
  .record [("first",.integer first .int32Type),("last",.list [.record [("deep",tail)]])]

private def nestedFixtureKey (row : ConstructedValue) : NestedDistinctKey :=
  row.distinctKey nestedFixtureObserve []

private def nestedFixtureLateFailure (x : Bool) : NestedDistinctKey :=
  nestedFixtureKey (if x then nestedFixtureRow 1 (.scalar .boolType)
    else nestedFixtureRow 2 (.scalar .stringType))

example :
    checkedDistinct (some (.number false ⟨1,0⟩)) (some (.number false ⟨2,0⟩)) = .ok true := rfl

#guard (match checkedNestedDistinctRows nestedFixtureLateFailure [true,false] with
      | .error code => code == "22G04"
      | .ok _ => false)

private def nestedFixtureCanonical (id : Nat) : NestedDistinctKey :=
  nestedFixtureKey (.record (if id = 0 then
    [("numeric",.list [.integer 3 .int32Type]),("null",.record [("v",.null)])]
  else [("null",.record [("v",.null)]),
    ("numeric",.list [.integer (if id = 1 then 30 else 31) .float64Type])]))

#guard (match checkedNestedDistinctRows nestedFixtureCanonical [0,1,2] with
      | .ok out => out == [0,2]
      | .error _ => false)

#guard (let key := fun id : Nat => nestedFixtureKey (.list (if id = 0 then [.integer 1 .int32Type]
      else if id = 1 then [.integer 10 .float64Type,.scalar .boolType] else []))
    match checkedNestedDistinctRows key [0,1,2] with
      | .ok out => out == [0,1,2]
      | .error _ => false)

#guard (let key := fun id : Bool => nestedFixtureKey (.list (if id then [.scalar .boolType]
      else [.integer 1 .int32Type,.null]))
    match checkedNestedDistinctRows key [true,false] with
      | .error code => code == "22G04"
      | .ok _ => false)

#guard (let key := fun id : Nat => nestedFixtureKey (nestedFixtureRow 1 (if id = 1 then .list [.null] else .null))
    match checkedNestedDistinctRows key [0,1,2] with
      | .ok out => out == [0,1]
      | .error _ => false)

#guard (let key := fun id : Bool => nestedFixtureKey (nestedFixtureRow 1 (if id then .list [] else .record []))
    match checkedNestedDistinctRows key [true,false] with
      | .error code => code == "22G04"
      | .ok _ => false)

#guard (let key := fun id : Bool => nestedFixtureKey (nestedFixtureRow 1 (.record
      (if id then [("x",.null)] else [("y",.null)])))
    match checkedNestedDistinctRows key [true,false] with
      | .error code => code == "22G04"
      | .ok _ => false)

#guard (let trace := checkedNestedDistinctReturn nestedFixtureLateFailure [
      ⟨[1],.ok [true,false]⟩,⟨[2],.error "22023"⟩,⟨[3],.ok []⟩]
    trace.warnings == [1,2] && (match trace.result with | .error code => code == "22023" | .ok _ => false))

#guard (let trace := checkedNestedDistinctReturn nestedFixtureLateFailure [
      ⟨[1],.ok [true]⟩,⟨[2],.ok [false]⟩,⟨[3],.ok []⟩]
    trace.warnings == [1,2,3] && (match trace.result with | .error code => code == "22G04" | .ok _ => false))


example :
    let key := fun first : Bool => [([.field "a"],DistinctObservation.scalar (.truth first)),
      ([.field "b",.index 0,.field "tail"],.scalar (if first then .truth true else .text ['a']))]
    checkedNestedDistinctRows key [true,false] = .error "22G04" := rfl

example :
    let key := fun _ : Bool => [([.field "a",.index 0,.field "leaf"],DistinctObservation.scalar .null)]
    checkedNestedDistinctRows key [true,false] = .ok [true] := rfl

private def projectedPair (x y : ProjectedScalar) : ScalarProjection 2 :=
  fun k => if k.val = 0 then x else y

example : ScalarProjection.validate [
    projectedPair (.truth true) (.number true ⟨12,0⟩),
    projectedPair .null .null,
    projectedPair (.truth false) (.number false ⟨120,1⟩)] = true := by decide

example : ScalarProjection.validate [
    projectedPair (.text ['a']) (.number true ⟨12,0⟩),
    projectedPair (.text ['b']) .null,
    projectedPair (.text ['c']) (.text ['1','2'])] = false := by decide

example : ScalarProjection.validate [
    projectedPair (.truth false) .null,
    projectedPair (.truth true) .null] = true := by decide

example : ScalarProjection.same
    (projectedPair .null (.number false ⟨5,1⟩))
    (projectedPair .null (.number true ⟨50,2⟩)) := by
  intro k
  unfold projectedPair
  split <;> rfl

private def d23CheckedColumn (k : Fin 2) : Bool := k.val == 1

private def d23Mixed (first : Bool) : List (ScalarProjection 2) :=
  [projectedPair (.truth true) (.truth true),projectedPair (.truth first) (.text ['y','e','s'])]

example : (ScalarProjection.validateDeferred (fun _ => true) (d23Mixed true) = false ∧
    ScalarProjection.validateDeferred d23CheckedColumn (d23Mixed false) = false) ∧
    (ScalarProjection.checkedDistinctRows (d23Mixed true) = .error "22G04" ∧
     ScalarProjection.checkedDistinctRows (d23Mixed false) = .error "22G04") := by
  exact ⟨⟨rfl,rfl⟩,⟨rfl,rfl⟩⟩

private def d23Outcome (rows : List (ScalarProjection 2)) :
    Except String (List (Option Observed × Option Observed)) :=
  (ScalarProjection.checkedDistinctRows rows).map (List.map fun row => ((row 0).observed,(row 1).observed))

example :
    let t := ProjectedScalar.truth true
    let f := ProjectedScalar.truth false
    let yes := ProjectedScalar.text ['y','e','s']
    let no := ProjectedScalar.text ['n','o']
    let bools := [projectedPair t t,projectedPair t t,projectedPair t f]
    let texts := [projectedPair t yes,projectedPair t yes,projectedPair f yes,projectedPair f no]
    let nulls := [projectedPair t .null,projectedPair t .null,projectedPair f yes,projectedPair f .null]
    ([bools,texts,nulls].all (ScalarProjection.validateDeferred d23CheckedColumn) = true) ∧
      d23Outcome bools = .ok [(t.observed,t.observed),(t.observed,f.observed)] ∧
      d23Outcome texts = .ok [(t.observed,yes.observed),(f.observed,yes.observed),(f.observed,no.observed)] ∧
      d23Outcome nulls = .ok [(t.observed,none),(f.observed,yes.observed),(f.observed,none)] := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example : (Rhs.choice (τ := String) (.named 1) (.named 2)).fixedSize = some 1 := rfl
example : (Rhs.sequence (τ := String) (.named 1) (.named 1)).fixedSize = some 2 := rfl
example : (Rhs.choice (.named 1) (.literal "x")).fixedSize = none := rfl
example : (Rhs.optional (τ := String) (.named 1)).fixedSize = none := rfl
example : (Rhs.plus (τ := String) (.named 1)).fixedSize = none := rfl
example : (Rhs.sequence (.sequence (.named 1) (.literal "E")) (.named 2)).fixedSize =
    some 2 := rfl
example : requiredShape 643 "x" := by decide
example : requiredShape 647 "x" := by decide
example : requiredShape 644 "''" := by decide
example : requiredShape 645 "\"\"" := by decide
example : requiredShape 646 "``" := by decide
example : requiredShape 644 "' '" = false := by decide
example : requiredShape 645 "\"'" = false := by decide
example : requiredShape 757 "\t" = false := by decide
example : requiredShape 757 " " := by decide
example : requiredShape 758 (String.singleton (Char.ofNat 0x2069)) := by decide
example : requiredShape 758 (String.singleton (Char.ofNat 0x206a)) = false := by decide
example : requiredWord 762 = none := by decide
example : requiredWord 687 = none := by decide

private def fixedCompletion : MatchCompletion := ⟨true,true,true,false,false⟩
private def existsParent : FrameSnapshot := ⟨⟨.table,0⟩,none⟩
private def oneNull : ChildStep := .ok ⟨[[("v",none)]],[]⟩
private def constantKey (rs : List RowFields) : ChildStep :=
  .ok ⟨rs.map (fun _ => [("v",some 1)]),[]⟩

example : existsCounted existsParent oneNull (.ok {}) = .ok (true,some ⟨.table,0⟩) := rfl
example : existsCounted existsParent (.ok ⟨[],[17]⟩) (.ok {}) =
    .ok (false,some ⟨.table,17⟩) := rfl
example : existsCounted existsParent (.ok ⟨[[("v",some 0)]],[]⟩) (.ok {}) =
    .ok (true,some ⟨.table,0⟩) := rfl

example : existsCounted existsParent (completeChild
    (fixedCompletion.materialize false false 1 [oneNull,.error "22012"])
    constantKey true) (.ok {limit := some 0}) = .error "22012" := rfl
example : existsCounted existsParent (completeChild
    (fixedCompletion.materialize false false 1 [oneNull,.error "22012"])
    constantKey true) (.ok {}) = .error "22012" := rfl

-- A hypothetical prefix-only execution loses the exception.
example : existsCounted existsParent (completeChild
    (collectChild ([oneNull,.error "22012"].take 1))
    constantKey true) (.ok {}) = .ok (true,some ⟨.table,0⟩) := rfl

example : fixedCompletion.materialize true false 1 [.error "22012"] = .ok ⟨[],[]⟩ := rfl
example : fixedCompletion.materialize true true 1 [.error "22012"] = .error "22012" := rfl
example : existsCounted existsParent (completeChild (collectChild [oneNull,oneNull])
    constantKey true) (.ok {offset := 1}) = .ok (false,some ⟨.table,0⟩) := rfl
example : existsCounted existsParent (completeChild (collectChild [oneNull,oneNull])
    constantKey false) (.ok {offset := 1}) = .ok (true,some ⟨.table,0⟩) := rfl
example : existsCounted existsParent (completeChild
    (fixedCompletion.materialize false false 1 [oneNull,.ok ⟨[],[17,23]⟩])
    constantKey true) (.ok {limit := some 0}) = .ok (false,some ⟨.table,17⟩) := rfl
example : existsCounted existsParent (completeChild oneNull (fun _ => .error "22G04") true)
    (.error "22023") = .error "22G04" := rfl
example : existsCounted existsParent oneNull (.error "22023") = .error "22023" := rfl
example : ExistsWindow.threshold ⟨existsMax - 1,some existsMax⟩ < existsMax := by decide
example : ¬ ExistsWindow.threshold ⟨0,some 0⟩ < existsMax := by decide

example : matchFeatures none = [] := rfl
example : matchFeatures (some false) = ["G003"] := rfl
example : requiresEdgeCheck (some true) .walk := rfl
example : requiresEdgeCheck none .trail := rfl
example : (placementSyntax ⟨false,none⟩).features (fun _ => ["GA03"]) = [] := rfl
example : (placementSyntax ⟨false,some false⟩).features (fun _ => ["GA03"]) = ["GA03"] := rfl
example : (placementSyntax ⟨true,some false⟩).value = false := rfl
example : (graphParentSyntax (some ⟨some .dot,true,[]⟩)).written := rfl
example : (graphParentSyntax (some ⟨none,true,[]⟩)).value.qualifier = none := rfl
example : varyingLength (some 4) 3 = none := rfl
example : varyingLength none 0 = none := rfl
example : fixedFeatures (some 1) = ["GV32"] := rfl
example : (substituteLocal (none : Option Int) (some none)).recover = some none := rfl
example : casePrimary none ⟨false,.error "22012"⟩ (fallbackSyntax none).value =
    (false,.ok .missing) := rfl
example : sumValues (setOperands none [some 2,none,some 2]) = some 4 := rfl
example : sumValues (setOperands (some true) [some 2,none,some 2]) = some 2 := rfl
example : CharacterTrim.run ⟨true,some .leading,none⟩ [' ','x',' '] = some ['x',' '] := rfl
example : CharacterTrim.run ⟨true,none,some 'x'⟩ ['x',' ','x'] = some [' '] := rfl
example : CharacterTrim.run ⟨false,none,none⟩ ['\t','x','\t'] = some ['\t','x','\t'] := rfl

example : literalFraction 17 (some [0,2,0]) = ⟨17020,3⟩ := rfl
example : literalFraction 17 (some [0]) ≠ literalFraction 17 none := by decide
example : (returnSyntax [] none).distinct = false := rfl

example : caseAdmitted (τ := Nat) (α := Int) [.bare] none = false := rfl
example : caseAdmitted (τ := Nat) (α := Int) [.bare] (some .bare) = false := rfl
example : caseAdmitted (τ := Nat) (α := Int) [.bare] (some (.expression 2 (.ok none))) := rfl
example : resultTypes (α := Int) [.expression 2 (.ok none),.bare] (some (.expression 3 (.error "22012"))) =
    [2,3] := rfl
example : selectPrefix (α := Int) [(none,.error "22012"),(some false,.ok none)] = none := rfl
example : selectPrefix (α := Int) [(some true,.ok none),(some true,.error "22012")] =
    some (.ok none) := rfl
example : simpleChoice none [([.equal none],.expression 1 (.error "22012"))]
    none (Except.ok (ε := String) (α := Option Int)) = .ok none := rfl
example : simpleChoice none [([.equal none,.missing false],.expression 1 (.ok (some 9)))]
    (some (.expression 1 (.error "22012"))) Except.ok = .ok (some 9) := rfl
example : simpleChoice (some 2) [([.less 3],.expression 1 (.error "22012"))]
    (some (.expression 1 (.ok (some 4)))) Except.ok = .error "22012" := rfl
example : simpleChoice (some 2) [([.equal (some 3)],.expression 1 (.ok (some 9)))]
    (some .bare) (fun _ => .error "cast" : Option Nat → ChoiceValue Nat) = .error "cast" := rfl
example : ReturnReference.pair ⟨"alias","a",none⟩ = ("a","alias") := rfl
example : ReturnReference.pair ⟨"alias","a",some "x"⟩ = ("a","x") := rfl

example : returnedName none none = none := rfl
example : returnedName none (some "v") = some "v" := rfl
example : returnedName (some "k") (some "x") = some "x" := rfl

example : visibleBindingName none = false := rfl
example : visibleBindingName (some "") = true := by decide
example : visibleBindingName (some "sort1") := by decide
example : visibleBindingName (some "exists") := by decide
example : visibleBindingName (some (InternalKey.sort 7 3).render) = false := internal_hidden _
example : visibleBindingName (some (InternalKey.yielded 1 "x").render) = false := internal_hidden _
example : visibleBindingName (some (InternalKey.bound 1 "x").render) = false := internal_hidden _
example : visibleBindingName (some InternalKey.table.render) = false := internal_hidden _
example : InternalKey.table.role = .leaf := by rfl
example : visibleBindingName (some (InternalKey.select 2).render) = false := internal_hidden _
example : (InternalKey.select 2).role = .operand := by rfl
example : visibleBindingName (some (InternalKey.capture 3).render) = false := internal_hidden _
example : (InternalKey.capture 3).role = .operand := by rfl
example : visibleBindingName (some (InternalKey.reference 3).render) = false := internal_hidden _
example : (InternalKey.reference 3).role = .operand := by rfl
example : visibleBindingName (some InternalKey.witness.render) = false := internal_hidden _
example : readScopedKeys [.witness,.witness] [1,2] [] = some [1,2] :=
  scoped_values _ _ _ rfl
example : privateRead [InternalKey.witness.render,InternalKey.witness.render] [1,2] [] ≠ some [1,2] :=
  simultaneous_alias _ _ _ _ (by decide)
example : callFixedNames [(InternalKey.witness.render,1),("n",2),("m",3)] (· != "m") =
    [("n",2)] := by decide
example : (amendFields (callFixedNames [("n",1),("m",2)] (· == "n"))
    [("n",3),("x",4)]).lookup "n" = some 3 := by decide

example : publicFields [(InternalKey.witness.render,1),("exists",2)] = [("exists",2)] := by decide

example : ((resolvedSlots 0 [[.operand,.operand],[],[.witness]]).map Prod.fst) =
    [⟨0,.inl 0⟩,⟨0,.inl 1⟩,⟨2,.inl 0⟩] := rfl
example : orderNameScan [1,3,2,2] 0 5 = some 4 ∧
    orderNameScan [1,3,2,2] 4 5 = some 5 := by decide
example : publicFields [("sort1",3),((InternalKey.sort 1 0).render,4),("sort1",5)] =
    [("sort1",3),("sort1",5)] := by decide

example : sourceScalar 0 = false := rfl
example : sourceScalar 1 := rfl
example : sourceScalar 0xd7ff := by decide
example : sourceScalar 0xd800 = false := by decide
example : sourceScalar 0xdfff = false := by decide
example : sourceScalar 0xe000 := by decide
example : sourceScalar 0x10ffff := by decide
example : sourceScalar 0x110000 = false := by decide
example : sourceText "#;^".toList := by decide
example : [35,59,94].all (otherPoint (fun _ => false)) := by decide
example : languagePoint (· == 1633) 1633 := by decide
example : otherPoint (· == 1633) 233 := by decide
example : otherPoint (fun _ => false) 0 := by decide
example : languagePoint (fun _ => true) 0xd800 = false := by decide
example : ((List.range 128).filter gqlSpecial).length = 30 := by decide
example : (scalarWord 4 "D800".toList).isSome = false := by decide
example : (scalarWord 6 "110000".toList).isSome = false := by decide
example : quotedBody ⟨'"',false,fun _ => .other⟩ false "\\u0000x".toList =
    some [Char.ofNat 0,'x'] := by decide
example : quotedBody ⟨'"',true,fun _ => .other⟩ false "\\u0000x".toList =
    some "\\u0000x".toList := by decide
example : identifierChar (fun _ => .other) (Char.ofNat 0) = false := rfl

example : (TemporalShape.date).code = 64 := rfl
example : (TemporalShape.duration true).fields true = (false,false,false,some true,true) := rfl
example : (TemporalShape.datetime false).fields true = (true,true,false,none,true) := rfl
example : (ClockValue.mk (some 0) 0 (some 345)).utc = -20700000000 := by decide
example : (ClockValue.mk none 0 (some 345)).utc = 65700000000 := by decide
example : (ClockValue.mk (some 0) 0 (some (-30))).utc = 1800000000 := by decide
example : (ClockValue.mk (some 0) 0 (some 345)).convert 0 0 true false =
    ⟨some 0,20700000000,none⟩ := by decide
example : moveDatetime 0 0 (some 345) (-1) = ⟨some (-1),86399999999,some 345⟩ := by decide
example : moveDatetime 0 86399999999 none 1 = ⟨some 1,0,none⟩ := by decide
example : durationCombine true true true 1 2 = some (-1) := by decide
example : durationCombine false false true 0 0 = none := rfl
example : temporalResult .sub .instant .instant = some .duration := rfl
example : temporalResult .div .number .duration = none := rfl
example : temporalResult .mul .number .duration = some .duration := rfl
example : datetimeResult true .add (some (.duration false)) (some (.datetime true)) =
    some true := rfl
example : datetimeResult true .sub (some (.duration true)) (some (.datetime false)) = none := rfl

example : (DurationChoice.cases (.term [false]) (.term [true])).code = 1572864 := rfl
example : (DurationChoice.nullif (.term [false]) (.term [true])).code = 524288 := rfl
example : (DurationChoice.simple (.term [true]) (.term [false])).code = 524288 := rfl
example : (DurationChoice.coalesce (.term []) (.term [false,true])).code = 1572864 := rfl

example : elementId none = none := rfl
example : elementId (some ⟨1,.node,42,0⟩) = some "42" := rfl
example : elementId (some ⟨1,.node,42,0⟩) = elementId (some ⟨2,.edge,42,0⟩) := rfl
example : pathElements none = none := rfl
example : (RefPath.mk ⟨1,.node,1,0⟩ []).elements = [⟨1,.node,1,0⟩] := rfl
example : RefPath.enumerate (fun _ => none) (fun _ => none) none [] = .error "22G0Z" := rfl
example : RefPath.enumerate (fun _ => some ⟨[],[],none⟩) (fun _ => none)
    (some ⟨1,.node,7,0⟩) [(none,none)] = .error "22G0Z" := rfl
example : RefPath.enumerate (fun _ => some ⟨[],[],none⟩) (fun _ => none)
    (some ⟨1,.node,7,0⟩) [] = .ok ⟨⟨1,.node,7,0⟩,[]⟩ := rfl
example : pathCat 0 none (some ⟨⟨1,.node,1,0⟩,[]⟩) = .ok none := rfl
example : pathCat 0 (some ⟨⟨1,.node,1,0⟩,[]⟩) (some ⟨⟨1,.node,1,1⟩,[]⟩) = .error "22G0Z" := rfl
example : pathCat 0 (some ⟨⟨1,.node,1,0⟩,[]⟩) (some ⟨⟨1,.node,1,0⟩,[]⟩) = .error "22G10" := rfl
example : listCat 0 (some [1]) none = .ok none := rfl
example : listCat 1 (some [1]) (some [2]) = .error "2202F" := rfl
example : listCat 2 (some [1]) (some [2]) = .ok (some [1,2]) := rfl
example : trimList (α := Nat) none (.error "22012") = .ok none := rfl
example : trimList (α := Nat) (some (-1)) (.ok none) = .error "2202E" := rfl
example : trimList (some 3) (.ok (some [1,2])) = .error "2202E" := rfl
example : trimList (some 2) (.ok (some [1,2])) = .ok (some []) := rfl
example : trimList (some 1) (.ok (some [none,some 1])) = .ok (some [none]) := rfl
example : plainEnumeration 0 [] = some (⟨.empty,false⟩,0,[]) := rfl
example : packedSlots [some 9,none,some 4] [2,0,1,2] = some [some 4,some 9,none,some 4] := rfl
example : packedSlots [some 9,none] [2] = none := rfl

example : SessionScalar.accepts .truth .unknown := rfl
example : SessionScalar.accepts .number .unknown = false := rfl
example : sessionMinutes true 0 = (1,60) := rfl
example : sessionMinutes false 14 = (0,1) := rfl
example : sessionMinutes true 15 = (0,0) := rfl
example : (SessionShift.mk true 0 0).valid = false := rfl
example : sessionReference {principal := "p",settings := [("x",some 8)]} [("x",none)] [] "x" =
    some none := by decide
example : sessionReference {principal := "p"} [("x",some 1)] [("x",some 2),("x",none)] "x" =
    some none := by decide
example : sessionReference {principal := "p"} [] [] "x" = none := rfl
example : sessionWrite {principal := "p"} [("x",none)] "x" true none = .error "42000" := rfl
example : sessionWrite {principal := "p"} [("x",none)] "x" true (some (.error "22003")) =
    .ok [("x",none),("x",none)] := rfl
example : sessionWrite {principal := "p"} [] "x" true (some (.error "22003")) =
    .error "22003" := rfl
example : (publishSettings {principal := "p"}
    [⟨"x",false,fun _ => some (.ok (some 2))⟩,⟨"y",false,fun _ => none⟩]).1.settings = [] := rfl
example : SessionReset.features .parameters = ["GS04","GS08"] := rfl
example : SessionReset.features (.parameter "k") = ["GS16"] := rfl
example : (SessionReset.apply none {principal := "p", settings := [("x",none),("y",some 1)]}
    (.parameter "x")).settings = [("y",some 1)] := rfl
example : (SessionReset.apply (some ⟨3,none⟩) {principal := "p",settings := [("x",some 4)]}
    .everything).graph = some ⟨3,none⟩ := rfl
example : (SessionReset.apply none {principal := "p",graph := some ⟨7,none⟩}
    .parameters).graph = some ⟨7,none⟩ := rfl

-- §14.12. A bare alias and a free reference in a compound key differ.
example : selectNames [(some "n",none),(some "k",some "n2"),(none,some "c")] =
    some ["n","n2","c"] := by decide
example : selectNames [(some "n",none),(none,none)] = none := by decide
example : selectLaterName ["n"] ["n","x"] "n" = false := by decide
example : selectLaterName ["n"] ["n","x"] "x" = true := by decide
example : selectGroupedKey ["k","c"] ["k"] (.variable "c") = true := by decide
example : selectGroupedKey ["k","c"] ["k"] (.combine (.variable "c") .constant) =
    false := by decide
example : selectGroupedKey ["k","c"] ["k"] (.combine (.aggregate (.variable "n"))
    (.variable "k")) = true := by decide
example : selectFirstDistinct true false true (some true)
    [⟨false,false,false⟩,⟨false,false,true⟩] = true := by decide
example : selectFirstDistinct true false false (some true) [⟨true,false,false⟩] = false := by decide
example : selectFirstDistinct true true true (some true) [⟨true,false,false⟩] = false := by decide
example : selectLast (some true) [⟨true,false,false⟩]
    [[("having",none)],[("having",some 1)],[("having",some 1)]]
    (fun r => r.lookup "having" == some (some 1)) (fun _ => [("c",some 1)]) =
    [[("c",some 1)]] := by decide
example : selectLast none [⟨true,false,false⟩] [[("n",some 1)],[("n",some 2)]]
    (fun _ => true) (fun _ => [("k",none)]) = [[("k",none)],[("k",none)]] := by decide
example : selectLast (some true) [⟨true,false,false⟩] [[("n",some 1)],[("n",some 2)]]
    (fun _ => true) (fun _ => [("k",none)]) = [[("k",none)]] := by decide

-- §4.8.1 and §4.13.3. An empty typed result is not a child seed.
example : workingSite [("a","T")] [("a","U")] false [] = none := by decide
example : workingSite [] [("b","T"),("a","U"),("b","V")] true [] = none := by decide
example : (workingSite [("a","T")] [("b","record(a)")] false []).isSome := by decide
example : ((workingImage [("b","T"),("a","U")] true []).project (· != "a")).preferred =
    some ["b"] := by decide
example : ((workingImage [("a","T")] true []).project (· != "a")).preferred = some [] := by decide
example : (workingImage [("b","T"),("a","U")] false []).effective = ["a","b"] := by
  rw [working_effective]
  have sorted := normal_fields ([("b","T"),("a","U")] : TableHeader)
  apply List.Perm.eq_of_pairwise _ (List.pairwise_map.mpr
    (sorted.2.imp fun h => of_decide_eq_true h)) (show ["a","b"].Pairwise (· ≤ ·) by decide)
  · exact (sorted.1.map Prod.fst).trans (List.Perm.swap _ _ [])
  · exact fun _ _ _ _ le ge => Std.le_antisymm le ge
example : (workingImage [("b","T"),("a","U")] true []).effective = ["b","a"] := by decide
example : (emptyBinding (some [("x","T")])).data = ⟨[("x","T")],[]⟩ := by simp [emptyBinding,workingImage,tableNF,bindingNormal]
example : publishesWorking false {} {} = false := by decide
example : publishesWorking true {nullable := true} {} = false := by decide
example : publishesWorking true {} {openType := true} = false := by decide
example : publishesWorking true {} {} = true := by decide

-- A hidden candidate must not fall through to the caller's binding.
example : predicateRecord [("n",1),("k",2)] [("n",3)] [] = [("k",2)] := by decide
example : predicateRecord [("n",some (1:Int))] [("n",none)] ["n"] = [("n",none)] := by decide
private def retainedPredicateNode : ConstructedType := .ref ⟨.node,[],none,none⟩

example :
    let read : Snapshot := fun _ => some ⟨[],[],none⟩
    let n : RefKey := ⟨1,.node,1,1⟩
    let c : RefKey := ⟨1,.node,2,1⟩
    let outer : FieldRow ConstructedValue := [("n",.ref n),("o",.null),("hidden",.ref n)]
    let candidate : FieldRow ConstructedValue := [("hidden",.ref n),("c",.ref c)]
    let outerType := [("hidden",retainedPredicateNode),("o",.nullable retainedPredicateNode),
                      ("n",retainedPredicateNode)]
    let candidateType := [("c",retainedPredicateNode),("hidden",retainedPredicateNode)]
    let visible := predicateRecord outer candidate ["c"]
    let visibleType := predicateRecord outerType candidateType ["c"]
    Admits read (.record visible) (.record visibleType) ∧
      visible.lookup "o" = some .null ∧ visibleType.lookup "o" = some (.nullable retainedPredicateNode) ∧
      visible.lookup "c" = some (.ref c) ∧
      visible.lookup "hidden" = none ∧ visibleType.lookup "hidden" = none := by
  intro read n c outer candidate outerType candidateType visible visibleType
  have empty : Admits read (.record []) (.record []) := .record (by simp) (by simp) (by simp)
  have outerFit : Admits read (.record outer) (.record outerType) := by
    have inOrder : Admits read (.record [("hidden",.ref n),("o",.null),("n",.ref n)])
        (.record outerType) := by
      exact .record_cons (by decide +kernel) (.ref rfl)
        (.record_cons (by decide +kernel) .null (.record_cons (by simp) (.ref rfl) empty))
    exact inOrder.record_perm ((List.reverse_perm _).symm)
  have currentFit : Admits read (.record candidate) (.record candidateType) := by
    have inOrder : Admits read (.record [("c",.ref c),("hidden",.ref n)]) (.record candidateType) := by
      exact .record_cons (by decide +kernel) (.ref rfl) (.record_cons (by simp) (.ref rfl) empty)
    exact inOrder.record_perm (List.Perm.swap _ _ _)
  exact ⟨(predicate_record_typed outerFit currentFit ["c"]).1,rfl,rfl,rfl,rfl,rfl⟩

example : predicateRecord [("n",1)] [("m",2)] ["m"] = [("n",1),("m",2)] := by decide
private def probeScope (test : Bool) : ExistsScope :=
  ⟨fun _ => ⟨[("n","node")],[("x","edge")]⟩,test,fun _ => [("x","edge")]⟩
example : (probeScope true).fields 0 = [("n","node"),("x","edge")] := by decide
example : (probeScope true).fields 1 = [("x","edge")] := by decide
example : (probeScope false).load (some (1,[])) 1 ≠ (probeScope false).load none 1 := by decide
example : (probeScope true).load (some (0,[])) 1 = (probeScope true).load none 1 := by decide
example : (scopedReads (probeScope true) (some (1,[])) [1,1]).1 =
    [⟨⟨[("x","edge")],[]⟩,false,false⟩,⟨⟨[("x","edge")],[]⟩,false,false⟩] := by decide
example : inheritedPath [.absent,.column,.path] = none := by decide
example : inheritedPath [.absent,.subpath,.path] = some (1,true) := by decide
example : inheritedPath [.path,.subpath] = some (0,false) := by decide
example : pathReference true true .path := by decide
example : pathReference true false .path = false := by decide
example : pathReference false true .path = false := by decide
example : pathReference true true (.list true none 0) = false := by decide

-- §22.17 strict and relaxed nullability are separate decisions.
example : propertyMember ("p",.nullType) ("p",.boolean,true) := by decide
example : propertyMember ("q",.boolType) ("p",.boolean,true) = false := by decide
example : propertyFits (1,true) (1,false) := by decide
example : propertyFits (1,false) (1,true) = false := by decide
example : propertyFits (1,true) (2,false) = false := by decide
example : graphPropertyType false (fun _ => true) (fun _ => none)
    [(1,true),(1,false)] = none := by decide
example : graphPropertyType false (fun _ => true) (fun _ => none)
    [(1,true),(1,true)] = some (1,true) := by decide
example : graphPropertyType true (fun _ => false) (fun _ => some 3) [1,2] = none := by decide
example : propertyWalk [("b",1,true),("d",2,false)]
    [("a",4,true),("b",1,false),("c",3,true),("d",2,false)] = 2 := by decide
example : propertyWalk [("a",1,true),("b",2,false)]
    [("a",1,false),("c",2,false)] = 1 := by decide
example : propertyWalk [("a",1,true),("b",2,false)]
    [("a",1,false),("b",2,true)] = 1 := by decide
example : propertyWalk [("q",1,true)] [] = 0 := by decide
example : PropertyNode.consistent (α := Nat) ⟨["N"],none,[]⟩
    ⟨["N"],some ["N"],[("p",1,true)]⟩ = false := by decide
example : PropertyNode.consistent (α := Nat) ⟨["M"],none,[]⟩
    ⟨["N"],some ["N"],[("p",1,true)]⟩ := by decide

example : declaredLabelKey (some []) none = some [] := by decide
example : declaredLabelKey none (some "N") = some ["N"] := by decide
example : effectiveLabelKey true none ["a","b","c"] [["a"],["a","c"]] = some ["b"] := by decide
example : effectiveLabelKey true none ["a","b"] [["a"],["b"]] = none := by decide
example : effectiveLabelKey true (some []) ["a"] [] = some [] := by decide
example : effectiveLabelKey false none ["a"] [] = none := by decide
example : localTypeAlias none (some "T") 2 = .inl "T" := by decide
example : localTypeAlias none none 2 ≠ localTypeAlias none none 3 := by decide

private def shapeA : PropertyNode Nat := ⟨["A"],none,[("p",2,false)]⟩
private def shapeB : PropertyNode Nat := ⟨["B"],none,[]⟩
private def shapeAB : PropertyNode Nat := ⟨["A","B"],some ["B"],[("p",2,false)]⟩
private def specEdge (dir keyed : Bool) (a b : PropertyNode Nat) : PropertyEdge Nat :=
  ⟨⟨["e"],if keyed then some ["e"] else none,[]⟩,⟨dir,a,b⟩⟩

-- Empty fields belong to a declaration. A wildcard has no declaration.
example : endpointCovers (some shapeA) none := by decide
example : endpointCovers (α := Nat) none none := by decide
example : ¬ endpointCovers (α := Nat) none (some ⟨[],none,[]⟩) := by decide
example : endpointCovers (some shapeB) (some ⟨[],none,[]⟩) := by decide
example : endpointCovers (some shapeA) (some ⟨["A"],none,[("p",2,true)]⟩) := by decide
example : ¬ endpointCovers (some ⟨["A"],none,[("p",2,true)]⟩) (some shapeA) := by decide
example : StoredEdge.scan (α := Nat) ⟨⟨["e"],none,[]⟩,⟨false,none,some shapeA⟩⟩
    ⟨⟨["e"],some [],[]⟩,⟨false,some shapeA,none⟩⟩ := by decide
example : ¬ StoredEdge.scan (α := Nat) ⟨⟨["e"],none,[]⟩,⟨true,none,some shapeA⟩⟩
    ⟨⟨["e"],some [],[]⟩,⟨true,some shapeA,none⟩⟩ := by decide
example : StoredEdge.scan (α := Nat) ⟨⟨[],some [],[]⟩,⟨true,none,none⟩⟩
    ⟨⟨[],some [],[]⟩,⟨true,some shapeA,some shapeB⟩⟩ := by decide
example : ¬ StoredEdge.scan (α := Nat) ⟨⟨[],some [],[]⟩,⟨false,none,none⟩⟩
    ⟨⟨[],some [],[]⟩,⟨true,some shapeA,some shapeB⟩⟩ := by decide
example : StoredEdge.scan (α := Nat) ⟨⟨[],some [],[]⟩,⟨false,none,none⟩⟩
    ⟨⟨[],none,[]⟩,⟨true,some shapeA,some shapeB⟩⟩ := by decide
example : let e := specEdge true false shapeA shapeB
          (inferredEdge [e,e] ⟨0,by decide⟩).shape.key = none := by decide
example : let e := specEdge true false shapeA shapeB
          (inferredEdge [e] ⟨0,by decide⟩).shape.key = some ["e"] := by decide
example : let e := specEdge true false shapeA shapeB
          let f := {e with shape := ⟨["e","f"],none,[]⟩}
          (inferredEdge [e,f] ⟨1,by decide⟩).shape.key = some ["f"] := by decide
example : let e := specEdge true false shapeA shapeB
          (inferredEdge [e.withKey (some [])] ⟨0,by decide⟩).shape.key = some [] := by decide

example : shapeAB.matchesLabels ["B"] := by decide
example : ¬ shapeB.matchesLabels [] := by decide
example : (specEdge false false shapeAB shapeA).admits (specEdge false true shapeA shapeB) := by decide
example : ¬ (specEdge true false shapeAB shapeA).admits (specEdge true true shapeA shapeB) := by decide
example : ¬ (specEdge false false shapeA shapeA).admits (specEdge false true shapeA shapeB) := by decide
example : ¬ (specEdge false false shapeA shapeB).admits (specEdge true true shapeA shapeB) := by decide
example : (specEdge true true shapeA shapeA).admits (specEdge true true shapeB shapeB) := by decide
example : ¬ (specEdge true true shapeA shapeB).admits (specEdge false true shapeA shapeB) := by decide
example : (specEdge true false shapeA shapeB).admits (specEdge false false shapeB shapeA) := by decide
example : (PropertyGraph.mk [shapeA,shapeB] []).nodesBy [] = [] := by rfl
example : ((PropertyGraph.mk [] [specEdge true true shapeA shapeB,
    specEdge true true shapeA shapeA]).edgesBy ["e"]).length = 2 := by decide
example : (PropertyGraph.mk [shapeA] []).guard (fun _ t => t.matchesLabels ["B"])
    (fun _ _ => true) [1] [2] = .error "G2000" := by rfl

private def triggerEdge (s t : PropertyNode Nat) : PropertyEdge Nat :=
  (specEdge true false s t).withKey (some [])
private def laterShape (x y : PropertyNode Nat) := decide (y.labels < x.labels)

example : (triggerEdge shapeA shapeB).keyIncluded := by
  simp [PropertyEdge.keyIncluded,triggerEdge,PropertyEdge.withKey]
example : (specEdge true false shapeAB shapeB).scanPair (triggerEdge shapeA shapeB) := by decide
example : ¬ (specEdge true false shapeB shapeA).scanPair (triggerEdge shapeA shapeB) := by decide
example : (specEdge true false shapeB shapeA).scanPair (specEdge true false shapeA shapeB) := by decide
example : checkEdgePairs [specEdge true true shapeA shapeB, specEdge true false shapeAB shapeB,
    triggerEdge shapeA shapeB] := by decide
example : ¬ checkEdgePairs [specEdge true true shapeA shapeB, specEdge true false shapeAB shapeB,
    triggerEdge shapeA shapeA] := by decide
example : ¬ checkEdgePairs [specEdge true false shapeA shapeB, specEdge true false shapeA shapeB,
    specEdge false true shapeA shapeB] := by decide
example : ¬ checkEdgePairs [specEdge false true shapeA shapeB, specEdge true false shapeA shapeB,
    specEdge true false shapeA shapeB] := by decide
example : Ends.sameNodes ⟨false,1,2⟩ ⟨false,2,1⟩ := by rw [same_nodes_cases]; decide
example : ¬ Ends.sameNodes ⟨true,1,2⟩ ⟨true,2,1⟩ := by rw [same_nodes_cases]; decide
example : ¬ Ends.sameNodes ⟨false,1,1⟩ ⟨false,1,2⟩ := by rw [same_nodes_cases]; decide
example : (specEdge false true shapeA shapeB).normal laterShape =
    (specEdge false false shapeB shapeA).normal laterShape := by rfl
example : (triggerEdge shapeA shapeB).normal laterShape =
    (specEdge true true shapeA shapeB).normal laterShape := by rfl
example : (PropertyGraph.mk [shapeA,shapeA,shapeB] []).typeSet.normal laterShape =
    (PropertyGraph.mk [shapeB,shapeA] []).typeSet.normal laterShape := by
  rw [graph_normal_iff]
  simp [or_comm]

/-- One nullable recursive symbol and one nonproductive loop. -/
private def cyclicGrammar : Bool → Rhs Bool Char
  | false => .named false
  | true => .choice (.optional (.literal 'x')) (.sequence (.named true) (.literal 'y'))

private def cyclicWitness (_ : Bool) := [false,false]
private def grammarPair : Rhs Bool Char :=
  .group (.sequence (.named true) (.plus (.literal 'z')))

example : checkProductivity cyclicGrammar [false,true] id cyclicWitness := by decide
example : ¬checkProductivity cyclicGrammar [false,true] (fun _ => false) cyclicWitness := by decide
example : ¬checkProductivity cyclicGrammar [false,true] (fun _ => true) cyclicWitness := by decide
example : ¬checkProductivity cyclicGrammar [false,true] id (fun _ => [true]) := by decide
example : ¬∃ trace xs, leftEmit cyclicGrammar trace [.named false] = some xs := by
  have valid : Productivity cyclicGrammar id :=
    checked_productivity (names := [false,true]) (witness := cyclicWitness)
      (by decide) (by decide)
  rintro ⟨p,xs,ok⟩
  exact Bool.false_ne_true ((valid false).mpr ⟨xs,(leftmost_iff _ _ _).mp ⟨p,ok⟩⟩)

example : leftEmit cyclicGrammar [false,false,false] [.named true] = some [] := by decide
example : leftEmit cyclicGrammar [false,true,false,false,false,true,false,false]
    [.named true] = some ['x','y'] := by decide
example : leftEmit cyclicGrammar [false,false,false,false,false,true,false,false,false]
    [grammarPair] = some ['z','z'] := by decide
example : leftEmit cyclicGrammar [false,false,false,false,false]
    [grammarPair] = none := by decide
example : leftEmit cyclicGrammar [false,false,false,false] [.named true] = none := by decide
example : leftEmit cyclicGrammar [] [(.plus (.literal 'z'))] = none := by decide
example : leftEmit cyclicGrammar [false] [.blocked] = none := by decide
example : (grammarPair.site id).unary := by decide
example : ¬((cyclicGrammar true).site id).unary := by decide
example : ((Rhs.choice (.named false) (.named true) : Rhs Bool Char).site id).unary := by decide
example : ¬((Rhs.plus (.named true) : Rhs Bool Char).site id).unary := by decide
example : (Rhs.plus (.named true) : Rhs Bool Char).possible id := by decide
example : leftEmit cyclicGrammar [false,false,false,true] [.named true,.literal 'y'] =
    some ['y'] := by decide

private def sortRoot40 : LinearInput :=
  ⟨⟨[("r","INT")],[("n","NODE?")]⟩,true,true⟩
private def sortFirst40 := sortChildAt sortRoot40 []
private def sortInner40 : List LinearClause :=
  [.matchDelta [("n","NODE"),("m","NODE")],.inputPage]
private def sortResult40 : OrderedReturn :=
  {projected := [("v","BOOL")],
   keys := [⟨.aggregate (.variable "n"),"hidden","NODE"⟩]}

example : sortFirst40.sites = ⟨[("r","INT"),("n","NODE?")],[]⟩ := by decide
example : sortFirst40.ordered = false ∧ sortFirst40.preference = false := by decide
example : clashesAtReturn sortFirst40 sortInner40 "n" := by decide
example : ¬clashesAtReturn sortFirst40 sortInner40 "m" := by decide
example : clashesAtReturn (sortChildAt sortFirst40 sortInner40) [] "m" := by decide
example : sortChildAt sortFirst40 (List.replicate 67 .inputPage) = sortFirst40 := by
  exact sorted_grandchild _ _ _
example : clashesAtReturn (nestedSort sortFirst40 [[],sortInner40,[]]) [] "r" := by decide
example : (linearOutput sortFirst40 sortInner40 sortResult40).sites.record =
    some [("r","INT"),("n","NODE")] := by decide
example : (publishComposite sortFirst40 sortInner40 sortResult40).sites.record =
    some [("r","INT"),("n","NODE?")] := by decide
example : (publishComposite sortFirst40 sortInner40 sortResult40).sites.table =
    some [("v","BOOL")] := by decide
example : (hiddenExtremum sortFirst40.sites "n" "h").map TypedSortTerm.resultType =
    some "NODE?" := by decide
example : (hiddenExtremum sortFirst40.sites "m" "h").isNone := by decide
example : keyInputs (ExecutionFrame.root.child [("n",none)]) "n" = some [none] := by decide
example : keyInputs (ExecutionFrame.root.child []) "n" = none := by decide
example : (keyInputs (ExecutionFrame.root.child [("n",some 8)]) "n").map (reduceKey min) =
    some (some 8) := by decide

private def useTree : FocusTree := .node .useGraph 8 .empty .empty
private def innerTree : FocusTree := .node .procedure 0 useTree .empty
private def openUse : OpenCatalog := ⟨1,[(['g'],⟨1,some 2⟩),(['h'],⟨2,none⟩)]⟩
private def priorSite : WorkingLocation := {graph := some (some ⟨1,some 2⟩)}

private def useCallerKey : GraphToken := ⟨1,none⟩
private def useChildKey : GraphToken := ⟨2,none⟩
private def useCatalog : OpenCatalog := ⟨1,
  [("caller".toList,useCallerKey),("child".toList,useChildKey)]⟩
private def useCallerState : SiteTypes × List WorkingLocation :=
  (⟨some [("p","INT")],some []⟩,[{schema := some .home},programGraphLocation (some useCallerKey)])
private def useNestedChild (arg : SiteTypes × List WorkingLocation) :
    ExitTypes × List WorkingLocation := (⟨arg.1,some .integer⟩,arg.2)

example :
    let single := focusedNestedUse useCallerState useChildKey 0 useNestedChild
    readWorkingGraph useCatalog single.2 = .ok useChildKey ∧
      single.1 = ⟨useCallerState.1,some .integer⟩ ∧
      readWorkingGraph useCatalog (single.2.drop 1) = .ok useCallerKey := by
  exact ⟨rfl,rfl,rfl⟩

example :
    let multiple := focusedNestedUse useCallerState useChildKey 3 useNestedChild
    multiple = focusedNestedUse useCallerState useChildKey 0 useNestedChild ∧
      multiple.2.length = useCallerState.2.length + 1 ∧
      multiple.2.drop 1 = useCallerState.2 ∧
      activeSlot WorkingLocation.schema multiple.2 = some .home := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example :
    graphAtUse useCatalog useCallerState.2 (.node .useGraph 9 .empty .empty)
        .empty 9 (fun _ => some useChildKey) =
      readWorkingGraph useCatalog (focusedNestedUse useCallerState useChildKey 2 useNestedChild).2 := by
  exact focused_nested_use_at_site _ _ _ _ _ _ _ rfl (by decide) rfl

private def parentSelectGraph : GraphToken := ⟨1,none⟩
private def namedSelectGraph : GraphToken := ⟨2,none⟩
private def selectedUseGraph : GraphToken := ⟨3,none⟩
private def selectGraphCatalog : OpenCatalog := ⟨1,
  [("parent".toList,parentSelectGraph),("named".toList,namedSelectGraph),("focus".toList,selectedUseGraph)]⟩
private def selectParentLocations : List WorkingLocation :=
  [{schema := some .home},programGraphLocation (some parentSelectGraph)]

example :
    let child := selectFromGraphScope selectParentLocations none none
    let grandchild := selectFromGraphScope child none none
    readWorkingGraph selectGraphCatalog child = .ok parentSelectGraph ∧
      readWorkingGraph selectGraphCatalog grandchild = .ok parentSelectGraph := by
  exact ⟨rfl,rfl⟩

example :
    let child := selectFromGraphScope selectParentLocations (some namedSelectGraph) none
    let grandchild := selectFromGraphScope child none none
    readWorkingGraph selectGraphCatalog grandchild = .ok namedSelectGraph ∧
      readWorkingGraph selectGraphCatalog (child.drop 2) = .ok parentSelectGraph := by
  exact ⟨rfl,rfl⟩

example :
    let child := selectFromGraphScope selectParentLocations (some namedSelectGraph) (some (some selectedUseGraph))
    let grandchild := selectFromGraphScope child none none
    let sibling := selectFromGraphScope (child.drop 2) none none
    readWorkingGraph selectGraphCatalog child = .ok selectedUseGraph ∧
      readWorkingGraph selectGraphCatalog grandchild = .ok selectedUseGraph ∧
      readWorkingGraph selectGraphCatalog sibling = .ok parentSelectGraph ∧
      activeSlot WorkingLocation.schema grandchild = some .home := by
  exact ⟨rfl,rfl,rfl,rfl⟩

example :
    readWorkingGraph selectGraphCatalog (selectFromGraphScope selectParentLocations none (some none)) =
      .error "42000" ∧
    readWorkingGraph selectGraphCatalog (selectFromGraphScope selectParentLocations (some ⟨2,some 9⟩) none) =
      .error "22G11" := by
  exact ⟨rfl,rfl⟩

example :
    graphAtUse selectGraphCatalog (programGraphLocation (some namedSelectGraph) :: selectParentLocations)
      (.node .useGraph 7 .empty .empty) .empty 7 (fun _ => some selectedUseGraph) =
      readWorkingGraph selectGraphCatalog
        (selectFromGraphScope selectParentLocations (some namedSelectGraph) (some (some selectedUseGraph))) := by
  exact select_from_graph_at_use _ _ _ _ _ _ _ (fun _ => by decide)

example :
    let child := selectFromGraphScope selectParentLocations none (some (some parentSelectGraph))
    let grandchild := selectFromGraphScope child none none
    readWorkingGraph selectGraphCatalog child = .ok parentSelectGraph ∧
      readWorkingGraph selectGraphCatalog grandchild = .ok parentSelectGraph ∧
      readWorkingGraph selectGraphCatalog (child.drop 2) = readWorkingGraph selectGraphCatalog selectParentLocations :=
  select_from_use_current_graph_twice _ _ none _ rfl

example : statementFocused .empty useTree := by decide
example : statementFocused useTree innerTree := by decide
example : ¬statementFocused innerTree innerTree := by decide
example : graphAtUse openUse [priorSite] innerTree .empty 8 (fun _ => none) =
    .ok ⟨1,some 2⟩ := by rfl
example : graphAtUse openUse [priorSite] .empty useTree 8 (fun _ => some ⟨2,none⟩) =
    .ok ⟨2,none⟩ := by rfl
example : graphAtUse openUse [priorSite] .empty useTree 8 (fun _ => some ⟨1,some 1⟩) =
    .error "22G11" := by rfl
example : graphAtUse openUse [priorSite] useTree .empty 7 (fun _ => some ⟨2,none⟩) =
    .error "42000" := by rfl

example : (([.enter .root,.observe 4,.leave,.observe 1] : List RequestStep).foldlM
    RequestStep.perform (.start [] [])).bind RequestContext.stamp = some 4 := by decide
example : (([.publish (.failed .syntax),.enter .root,.leave] : List RequestStep).foldlM
    RequestStep.perform (.start [] [])).map RequestContext.stamp = some none := by decide

private def sampleServer : RequestServer := ⟨[],fun _ => none⟩
private def channelCall (ch : Nat) (s : Submission) : ClientCall := ⟨ch,"a",none,[],s⟩
private def setTrial : Submission := .session (.put "m" (some 4))
private def installTrial : Submission := .program (.catalog (.create ['g']) [])
private def trialReply (calls : List ClientCall) :=
  (sampleServer.deliver calls).map fun p => p.1.map fun r => r.outcome.status.code
private def channelSlot (calls : List ClientCall) (i : Nat) :=
  (sampleServer.deliver calls).bind fun p => (p.2.clients i).map fun s => s.settings.lookup "m"

example : trialReply [channelCall 1 installTrial,channelCall 2 installTrial,
    channelCall 1 (.program (.catalog (.drop ['g']) []))] =
    some ["00001","42000","00001"] := by decide
example : trialReply [channelCall 1 (.program (.catalog (.create ['g']) [.create ['g']])),
    channelCall 2 installTrial] = some ["42000","00001"] := by decide
example : channelSlot [channelCall 1 setTrial,channelCall 2 (.rejected .syntax)] 2 =
    some none := by decide
example : channelSlot [channelCall 1 setTrial,channelCall 2 (.session .close)] 1 =
    some (some (some 4)) := by decide
example : channelSlot [channelCall 1 setTrial,channelCall 1 (.session .close)] 1 =
    none := by decide
example : channelSlot [channelCall 1 setTrial,channelCall 1 (.session .close),
    channelCall 1 (.rejected .syntax)] 1 = some none := by decide
example : channelSlot [channelCall 1 setTrial,{channelCall 1 installTrial with principal := "b"}] 1 =
    some none := by decide

private def emitAgentChecks : IO Unit := do
  let check := fun tag q result => conversionCheck ("agent " ++ tag) q (sqlText result)
  let command := fun tag (stmt : String) ok =>
    check tag s!"(SELECT count(*)::text FROM (SELECT gql.request({sqlText stmt})) AS effects)"
      (if ok then "0" else "42000")
  let zone := fun tag (s : Option AgentSession) =>
    check tag "coalesce(gql.session_time_zone_displacement(),'closed')"
      ((s.map fun a => a.zone.format).getD "closed")
  let account := "owner"
  let call := fun action => ClientCall.mk 0 account none [] action
  let some (closed,initialServer) := sampleServer.dispatch (call (.session .close))
    | throw (IO.userError "close not admitted")
  command "close" "SESSION CLOSE" (closed.outcome.result? == some .omitted)
  zone "unopened" (initialServer.clients 0)
  let some (response,server) := initialServer.dispatch (call (.rejected .syntax))
    | throw (IO.userError "not admitted")
  let some _ := server.clients 0 | throw (IO.userError "missing initialized session")
  check "invalid" "(SELECT count(*)::text FROM (SELECT gql.request('RETURN')) AS effects)" response.outcome.status.code
  zone "after error" (server.clients 0)
  check "principal" "(SELECT (v=SESSION_USER)::text FROM gql.request('RETURN SESSION_USER AS v') AS t(v text))"
    (toString (response.principal == account))
  let shifts : List (String × SessionShift) := [
    ("Z",⟨false,0,0⟩),("+00",⟨false,0,0⟩),("+0000",⟨false,0,0⟩),
    ("+01:01",⟨false,1,1⟩),("-00:01",⟨true,0,1⟩),("-0030",⟨true,0,30⟩),
    ("+1359",⟨false,13,59⟩),("-14",⟨true,14,0⟩),("-00",⟨true,0,0⟩),
    ("-00:00",⟨true,0,0⟩),("-14:01",⟨true,14,1⟩),("+1460",⟨false,14,60⟩),
    ("+15",⟨false,15,0⟩),("-12:60",⟨true,12,60⟩),("+14:00",⟨false,14,0⟩)]
  let mut currentServer := server
  for ((token,shift),i) in shifts.zipIdx do
    let body := if shift.valid then Submission.session (.setZone shift) else .rejected .syntax
    let some (reply,next) := currentServer.dispatch (call body)
      | throw (IO.userError "zone change not admitted")
    command s!"set {i}" s!"SESSION SET TIME ZONE '{token}'" (reply.outcome.result? == some .omitted)
    currentServer := next
    zone s!"zone {i}" (next.clients 0)
  let some state := currentServer.clients 0 | throw (IO.userError "session unexpectedly closed")
  IO.println "BEGIN;\nSAVEPOINT lean_agent_snapshot;"
  let localName := "lean_agent_trial".toList
  let initial : ProgramStore Unit := ⟨[],()⟩
  let tx := ProgramTx.start initial
  let some (created,trial) := currentServer.dispatch (call (.program (.catalog (.create localName) [])))
    | throw (IO.userError "catalog action not admitted")
  let op : ProgramStore Unit → ProgramStore Unit := fun db => {db with catalog := trial.catalog}
  command "create" "CREATE GRAPH lean_agent_trial ANY" (created.outcome.result? == some .omitted)
  command "vars" "SESSION SET VALUE $u = 42 SESSION SET TIME ZONE '+09:30'" true
  let saved := (state.change (.put "u" (some 42))).change (.setZone ⟨false,9,30⟩)
  let readName := fun tag (db : ProgramStore Unit) =>
    check tag "(SELECT count(*)::text FROM gql.graphs WHERE graph_name = 'lean_agent_trial')"
      (toString db.catalog.length)
  readName "tentative" (tx.change [op]).current
  IO.println "ROLLBACK TO SAVEPOINT lean_agent_snapshot;"
  let some (undone,kept) := (HostPhase.finish false (.ok .omitted) (tx.change [op])).confirm saved
    | throw (IO.userError "unconfirmed rollback")
  readName "undone" undone
  zone "retained" (some kept)
  for (supplied,i) in ([none,some 11,some (-3),none] : List (Option Int)).zipIdx do
    let args : RowFields := if let some v := supplied then [("u",some v)] else []
    let (some (some a),some (some b)) := readBoth kept args [("u",some 10)] "u"
      | throw (IO.userError "missing binding or parameter")
    let params := if let some v := supplied then
      s!",ARRAY[ROW('u',gql.pack_exact_scalar({v}::numeric))::gql.parameter]" else ""
    check s!"slots {i}" s!"(SELECT v::text FROM gql.request('LET u = 10 RETURN u+$u AS v'{params}) AS t(v numeric))"
      (toString (a+b))
  let outer : GraphToken := ⟨1,some 1⟩
  let inner : GraphToken := ⟨2,some 1⟩
  let catalog : OpenCatalog := ⟨1,[("lean_outside".toList,outer),("lean_inside".toList,inner)]⟩
  let root : WorkingLocation := {schema := some kept.schema,graph := some (some outer)}
  let localSite : WorkingLocation := {graph := some (some inner)}
  let graphName := fun c frames =>
    match readWorkingGraph c frames with
    | .error code => code
    | .ok id => if id == outer then "lean_outside" else "lean_inside"
  let observe := fun tag (req : String) c frames =>
    check tag s!"(SELECT g#>>ARRAY[]::text[] FROM gql.request({sqlText req}) AS t(g jsonb))" (graphName c frames)
  let current := "USE CURRENT_GRAPH RETURN CURRENT_GRAPH AS g"
  observe "absent" current catalog []
  command "pair" "CREATE GRAPH lean_outside ANY CREATE GRAPH lean_inside ANY" true
  command "pin" "SESSION SET GRAPH lean_outside" true
  observe "default" current catalog [root]
  observe "use" "USE lean_inside RETURN CURRENT_GRAPH AS g" catalog [localSite,root]
  for ((name,child),i) in [("CURRENT_GRAPH",({} : WorkingLocation)),("lean_outside",root)].zipIdx do
    let req := "USE lean_inside CALL { USE " ++ name ++ " RETURN CURRENT_GRAPH AS g } RETURN g, CURRENT_GRAPH AS h"
    check s!"nested {i}" s!"(SELECT (g#>>ARRAY[]::text[])||'/'||(h#>>ARRAY[]::text[]) FROM gql.request({sqlText req}) AS t(g jsonb,h jsonb))"
      (graphName catalog [child,localSite,root] ++ "/" ++ graphName catalog [localSite,root])
  observe "restored" ("USE lean_inside RETURN TRUE AS ok NEXT " ++ current) catalog [root]
  command "remove" "DROP GRAPH lean_outside" true
  observe "stale" current {catalog with entries := catalog.entries.tail} [root]
  command "end" "SESSION CLOSE" true
  zone "closed" ((kept.change .close).respond (.ok .omitted)).2
  IO.println "ROLLBACK;"
  let some reopened := startAgentRequest account none [] none | throw (IO.userError "not reopened")
  let after := if reopened.settings.lookup "u" == none then RequestFailure.syntax.code else "42"
  check "cleared" "(SELECT v::text FROM gql.request('RETURN $u AS v') AS t(v numeric))" after
  zone "reopened" (some reopened)
  command "cleanup" "SESSION CLOSE" true

private def privateKey (i : Nat) := String.ofList (typeCandidate i)

private def collisionSet : FreshContext :=
  { objects := [typeCandidate 0], constructs := [typeCandidate 1]
    session := [typeCandidate 2], dynamic := [typeCandidate 3]
    identifiers := [typeCandidate 4], separated := [typeCandidate 5]
    generated := [typeCandidate 6] }

example : lexicalProfile.canonical .regular (typeCandidate 42) = some (typeCandidate 42) := by
  decide +kernel
example : privateRead ["x","y"] [1,2] [("x",3)] = some [1,2] := by decide
example : privateRead ["x","x"] [1,2] [] = some [1,1] := by decide
example : privateRead ["x","y"] [1] ([] : FieldRow Nat) = none := by decide

private def emitPrivateChecks : IO Unit := do
  let check := fun tag q result => conversionCheck ("private " ++ tag) q (sqlText result)
  let jobs : List InternalRole := [.graphType,.leaf,.operand,.operand,.orderKey,.anonymous,.anonymous,.witness]
  let some names := collisionSet.allocate jobs | throw (IO.userError "no private names")
  let [ty,leaf,left,right,sortKey,edge,node,witness] := names.keys
    | throw (IO.userError "incorrect generated name count")
  let graphName := privateKey 0
  let session := privateKey 2
  let dynamic := privateKey 3
  let target := privateKey 5
  let head := s!"USE {graphName} MATCH "
  let command := fun tag (stmt : String) state =>
    check tag s!"(SELECT count(*)::text FROM (SELECT gql.request({sqlText stmt})) AS effects)"
      (if state then "0" else "42000")
  let original : RootSchema := [(typeCandidate 0,.graph none)]
  command "catalog" s!"CREATE GRAPH {graphName} ANY" true
  command "session" s!"SESSION SET VALUE ${session} = 1" true
  command "second" s!"CREATE GRAPH `{target}` ANY"
    (createOpenErased original target.toList).isSome
  command "fresh" s!"CREATE GRAPH {ty} ANY"
    (createOpenErased ((target.toList,.graph none)::original) ty.toList).isSome
  command "duplicate" s!"CREATE GRAPH {target} ANY"
    (createOpenErased ((target.toList,.graph none)::original) target.toList).isSome
  IO.println ("SELECT gql.request('USE " ++ graphName ++ " INSERT (a:T {k:1,v:TRUE})-[:R {k:1}]->(b:T {k:2,v:FALSE})-[:R {k:2}]->(c:T {k:3,v:TRUE}), (:T {k:2,v:TRUE})');")
  let rows : List (Nat × Bool) := [(1,true),(2,false),(3,true),(2,true)]
  let groups := rows.map Prod.fst |>.eraseDups
  let order := fun x : Nat => (rows.countP (fun r => r.1 == x),x)
  let le := fun (a b : Option (Nat × Nat)) =>
    let x := a.getD (0,0)
    let y := b.getD (0,0)
    decide (y.1 < x.1 ∨ (x.1 = y.1 ∧ x.2 ≤ y.2))
  let args := s!",ARRAY[ROW('{dynamic}',gql.pack_property_scalar(2))::gql.parameter]"
  for (binding,i) in ([privateKey 1,privateKey 4,leaf,left,right,sortKey,edge,node,witness,
      privateKey (2^62-1)] : List String).zipIdx do
    -- A spelling from an earlier program can be a user's variable in
    -- this one. Reserve every candidate-shaped public name again.
    let localContext := {collisionSet with
      objects := [typeCandidate 0,ty.toList,target.toList]
      identifiers := [typeCandidate 4,binding.toList,typeCandidate 63]}
    let some localSlots := localContext.allocate jobs.tail | throw (IO.userError "no local names")
    let [localLeaf,arg1,arg2,localKey,localEdge,localNode,localWitness] := localSlots.keys
      | throw (IO.userError "incomplete local allocation")
    let localProbe := ([localLeaf,arg1,arg2,localKey,localEdge,localNode,localWitness][i%7]?).getD ""
    check s!"regular {i}" s!"(SELECT v::text FROM gql.request('RETURN TRUE AS {localProbe}') AS t(v boolean))" "true"
    let beginMatch := head ++ s!"({binding}:T) RETURN "
    let projection := s!"CAST({binding}.k AS INT) AS {session}"
    let sorted := beginMatch ++ projection ++ s!" GROUP BY {session} ORDER BY COUNT(*) DESC,{session} NEXT RETURN "
    let ordered := String.intercalate "," ((sortThroughName localKey order le groups).map toString)
    check s!"order {i}" s!"(SELECT string_agg(k::text,',' ORDER BY pos) FROM ROWS FROM(gql.request({sqlText (sorted ++ "*")}) AS (k int)) WITH ORDINALITY t(k,pos))" ordered
    let dyn := beginMatch ++ projection ++ s!", CASE WHEN {binding}.v THEN {binding}.k+{binding}.k ELSE 0 END AS {dynamic} ORDER BY {session},{dynamic}"
    let mut values : List String := []
    for (k,b) in rows do
      let some [condition] := privateRead [localLeaf] [b] [(binding,!b)] | throw (IO.userError "missing leaf")
      let some [x,y] := privateRead [arg1,arg2] [k,k] [(binding,0)] | throw (IO.userError "missing operands")
      values := values ++ [s!"{k}/{if condition then x+y else 0}"]
    check s!"dispatch {i}"
      s!"(SELECT string_agg(k::text||'/'||(gql.unpack_numeric_scalar(v)).exact::text,',' ORDER BY k,(gql.unpack_numeric_scalar(v)).exact) FROM gql.request({sqlText dyn}) AS t(k int,v gql.property_scalar))"
      (String.intercalate "," (values.mergeSort (fun a b => decide (a ≤ b))))
    let predicate := "EXISTS { (" ++ binding ++ ")-[:R {k:$" ++ session ++ "}]->(:T {k:$" ++ dynamic ++ "}) }"
    let inner := beginMatch ++ projection ++ ", " ++ predicate ++ " AS " ++ target
    let hits := rows.map fun r =>
      let refs := singletonFields [(binding,Int.ofNat r.1)]
        [temporaryElement localEdge 4,temporaryElement localNode 2] [binding]
      let found := refs.lookup binding == some (some 1)
      s!"{r.1}/{if found then 1 else 0}"
    check s!"witness {i}"
      s!"(SELECT string_agg(k::text||'/'||ok::int::text,',' ORDER BY k,ok) FROM gql.request({sqlText inner}{args}) AS t(k int,ok boolean))"
      (String.intercalate "," (hits.mergeSort (fun a b => decide (a ≤ b))))
    let hidden := if i % 2 == 0 then sorted else inner ++ " NEXT RETURN "
    let hiddenQuery := hidden ++ privateKey 63 ++ " AS v"
    check s!"scope {i}"
      s!"(SELECT v::text FROM gql.request({sqlText hiddenQuery}{args}) AS t(v int))" "42000"
  command "cleanup" s!"DROP GRAPH {ty} DROP GRAPH {target} DROP GRAPH {graphName} SESSION CLOSE" true

private def bagGraph : Graph :=
  ⟨[⟨1,["N"]⟩,⟨2,["N"]⟩,⟨3,["N"]⟩,⟨4,["N"]⟩,⟨5,["N"]⟩,⟨6,["Z"]⟩],
    [⟨1,1,6,"E",true⟩,⟨2,1,6,"E",true⟩,⟨3,2,6,"E",true⟩,⟨4,2,6,"E",true⟩,
     ⟨5,3,6,"E",true⟩,⟨6,4,6,"E",true⟩,⟨7,5,6,"E",true⟩]⟩

private def bagProperty : Id → Option FixedValue
  | 1 => some ⟨1,0⟩
  | 2 => some ⟨100,2⟩
  | 3 => some ⟨2,0⟩
  | _ => none

private def bagCounts (rows : List RowFields) : String :=
  let values := rows.map fun r => ((r.lookup "c").join.getD (-1))
  String.intercalate "," ((values.mergeSort).map toString)

example : ((DirectedWord.mk "N" "E" "Z").walks bagGraph).length = 7 := by decide
example : keyReport (bagProperty 1) (bagProperty 2) = ⟨true,true,false,some true⟩ := by decide
example : keyReport (bagProperty 4) (bagProperty 5) = ⟨true,true,false,none⟩ := by decide
example : (countBag false false [[("k",none)],[("k",none)],[("k",some 1)]]).data.rows =
    [cellRow "c" (some 2),cellRow "c" (some 1)] := by decide
example : (countBag false true [[],[]]).data.rows ≠ (countBag false true [[]]).data.rows := by decide

private def emitBagChecks : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_bag ANY');"
  IO.println "SELECT gql.request('USE lean_bag INSERT (a:N {k:1})-[:E]->(z:Z), (a)-[:E]->(z), (b:N {k:1.00})-[:E]->(z), (b)-[:E]->(z)');"
  IO.println "SELECT gql.request('USE lean_bag MATCH (z:Z) INSERT (c:N {k:2})-[:E]->(z), (d:N)-[:E]->(z), (e:N)-[:E]->(z)');"
  for (src,dst) in [("N","Z"),("N","N"),("Absent","Z")] do
    let paths := (DirectedWord.mk src "E" dst).walks bagGraph
    let pattern := s!"USE lean_bag MATCH (n:{src})-[r:E]->(z:{dst}) "
    let check := fun (label q : String) (table : TableImage) =>
      let query := s!"(SELECT COALESCE(string_agg(c::text,',' ORDER BY c),'') FROM gql.request({sqlText (pattern ++ q)}) AS t(c bigint))"
      conversionCheck s!"bag {src} {dst} {label}" query (sqlText (bagCounts table.data.rows))
    let source := paths.map fun p => cellRow "n" (some p.start)
    let sink := paths.map fun p => cellRow "z" (some p.finish)
    let edge := paths.map fun p => cellRow "r" (p.edges.head?.map Int.ofNat)
    let property := paths.map fun p => cellRow "k" (alignedCell 2 (bagProperty p.start))
    for d in [false,true] do
      let tag := if d then "DISTINCT" else "ALL"
      let count := s!"RETURN {tag} COUNT(*) AS c GROUP BY "
      check s!"{tag} unit" (count ++ "()") (countBag true d source)
      for (name,keys) in [("n",source),("z",sink),("r",edge),("n.k",property)] do
        let proj := s!"RETURN {tag} {name} AS v NEXT RETURN COUNT(*) AS c GROUP BY ()"
        check s!"{tag} project {name}" proj (countBag true false (quantifyRows d keys))
        if name != "n.k" then
          check s!"{tag} by {name}" (count ++ name) (countBag false d keys)
      check s!"{tag} property group" ("RETURN n.k AS k NEXT " ++ count ++ "k")
        (countBag false d property)
      check s!"{tag} cast group" ("RETURN CAST(n.k AS INT) AS k NEXT " ++ count ++ "k")
        (countBag false d property)
      let grouped := (countBag false d source).data.rows
      check s!"{tag} regroup" (count ++ "n NEXT RETURN COUNT(*) AS c GROUP BY ()")
        (countBag true false grouped)
  IO.println "SELECT gql.request('DROP GRAPH lean_bag');"

private def transferInput (empty : Bool) : TableImage :=
  let row := fun x y => [("x",some x),("y",y)]
  {data := ⟨[("x","INT"),("y","INT")],
    if empty then [] else [row 1 (some 7),row 1 (some 8),row 2 none,row 3 (some 1)]⟩}

private def transferOutput (left right : String) : FieldTransfer := ⟨[(left,left),(right,right)]⟩

private def transferCondition (f : ExecutionFrame) :=
  (f.record.lookup "b").join.map fun x => decide (x > 1)

private def transferRun (t : TableImage) (y : FieldTransfer) (keep stage : Bool) :=
  let first : ReadStage := ⟨some y,if keep then some transferCondition else none,
                              transferOutput "a" "b"⟩
  let second : ReadStage := ⟨some ⟨[("b","d"),("a","c")]⟩,none,transferOutput "c" "d"⟩
  readPipeline .root (if stage then [first,second] else [first]) t

private def transferText (t : Option TableImage) : String :=
  match t with
  | none => "42000"
  | some out =>
    let rows := out.data.rows.map fun r =>
      String.intercalate "/" (r.map fun p => (p.2.map toString).getD "_")
    String.intercalate "," rows.mergeSort

example : (FieldTransfer.mk [("x","a"),("y","a")]).check .root (transferInput true) = false := by decide
example : (FieldTransfer.mk [("x","a"),("x","b")]).check .root (transferInput true) = true := by decide
example : (FieldTransfer.mk [("x","a")]).check
    (.child .root [("a",some 1)]) (transferInput false) = false := by decide
example : (FieldTransfer.mk [("outer","a")]).check
    (.child .root [("outer",some 5)]) (transferInput false) = false := by decide
example : ((transferRun (transferInput false) ⟨[("x","a"),("y","b")]⟩ true true).map
    fun out => out.data.rows) = some [[("c",some 1),("d",some 7)],[("c",some 1),("d",some 8)]] := by decide
example : pipelineHeader [⟨some ⟨[("x","b"),("y","a")]⟩,none,transferOutput "a" "b"⟩]
    [("x","INT8"),("y","INT64")] = [("a","INT64"),("b","INT8")] := by decide

private def emitTransferChecks : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_yield ANY');"
  IO.println "SELECT gql.request('USE lean_yield INSERT (:N {x:1,y:7}),(:N {x:1,y:8}),(:N {x:2}),(:N {x:3,y:1})');"
  IO.println "SELECT gql.request('SESSION SET GRAPH lean_yield');"
  let checked := fun (tag stmt expected : String) =>
    let q := s!"(SELECT COALESCE(string_agg(COALESCE(a::text,'_')||'/'||COALESCE(b::text,'_'),',' ORDER BY a NULLS LAST,b NULLS LAST),'') FROM gql.request({sqlText stmt}) AS t(a int,b int))"
    conversionCheck ("transfer " ++ tag) q (sqlText expected)
  for label in ["N","Missing"] do
    let t := transferInput (label == "Missing")
    let start := s!"MATCH (n:{label}) RETURN CAST(n.x AS INT) AS x, CAST(n.y AS INT) AS y NEXT "
    for (left,right) in [("x","y"),("y","x"),("x","x"),("y","y"),("missing","x")] do
      let y : FieldTransfer := ⟨[(right,"b"),(left,"a")]⟩
      for keep in [false,true] do
        let test := if keep then " FILTER WHERE b > 1" else ""
        for stage in [false,true] do
          let tail := if stage then " NEXT YIELD b AS d,a AS c RETURN c,d" else ""
          let stmt := s!"{start}YIELD {right} AS b,{left} AS a{test} RETURN *{tail}"
          checked s!"{label} {left} {right} {keep} {stage}" stmt
            (transferText (transferRun t y keep stage))
    let invalid : FieldTransfer := ⟨[("x","a"),("y","a")]⟩
    checked s!"{label} collision" (start ++ "YIELD x AS a,y AS a RETURN *")
      (transferText (transferRun t invalid false false))
    let swap : ReadStage := ⟨some ⟨[("x","y"),("y","x")]⟩,none,transferOutput "x" "y"⟩
    checked s!"{label} swap" (start ++ "YIELD x AS y,y AS x RETURN *")
      (transferText (readPipeline .root [swap] t))
    let dropped : ReadStage := ⟨some ⟨[("x","a")]⟩,none,⟨[("a","a"),("y","b")]⟩⟩
    checked s!"{label} dropped" (start ++ "YIELD x AS a RETURN a,y AS b")
      (transferText (readPipeline .root [dropped] t))
    let src := s!"MATCH (n:{label}) RETURN CAST(n.x AS INT) AS x, CAST(n.y AS INT64) AS y"
    let typed : TableImage := {t with data := {t.data with header := [("x","INT"),("y","INT64")]}}
    let reverse : FieldTransfer := ⟨[("y","a"),("x","b")]⟩
    for (form,tail,steps) in [
        ("direct","",[ReadStage.mk none none (transferOutput "x" "y")]),
        ("project"," NEXT RETURN y AS a,x AS b",[ReadStage.mk none none reverse]),
        ("yield"," NEXT YIELD x AS b,y AS a RETURN *",
          [ReadStage.mk (some ⟨[("x","b"),("y","a")]⟩) none (transferOutput "a" "b")])] do
      let result := readPipeline .root steps typed
      for wide in [false,true] do
        let carrier := if wide then "a bigint,b int" else "a int,b bigint"
        let declared := if wide then ["INT64","INT"] else ["INT","INT64"]
        let q := s!"(SELECT COALESCE(string_agg(COALESCE(a::text,'_')||'/'||COALESCE(b::text,'_'),',' ORDER BY a NULLS LAST,b NULLS LAST),'') FROM gql.request({sqlText (src ++ tail)}) AS t({carrier}))"
        let expected := if (result.map fun r => r.data.header.map Prod.snd) == some declared
          then transferText result else "42804"
        conversionCheck s!"transfer {label} {form} {wide}" q (sqlText expected)
  IO.println "SELECT gql.request('SESSION CLOSE');"
  IO.println "SELECT gql.request('DROP GRAPH lean_yield');"

private def closedSite : FieldRow ExactField :=
  [("a",⟨.binary true 8,false⟩),("b",⟨.decimal true 4 2,true⟩)]

private def closedValue (a b : Option FixedValue) : FieldRow (Option FixedValue) :=
  [("a",a),("b",b)]

private def closedTruth (cmp : α → α → Compared) (out : Except String (FieldRow α))
    (rhs : FieldRow α) : String :=
  match out with
  | .error e => e
  | .ok row =>
    let report := recordReport cmp row rhs
    if report.comparable then (report.equal.map toString).getD "unknown" else "42000"

example : sameFields [("a",1),("b",2)] [("b",false),("a",true)] = true := by decide
example : sameFields [("a",1),("a",2)] [("a",true),("a",false)] = false := by decide
example : (alignClosed ExactField.put closedSite (closedValue (some ⟨1,0⟩) (some ⟨1000,3⟩))).toOption =
    some (closedValue (some ⟨1,0⟩) (some ⟨100,2⟩)) := by decide
example : (alignClosed ExactField.put closedSite (closedValue (some ⟨1,0⟩) (some ⟨1001,3⟩))).toOption =
    none := by decide
example : (alignClosed combinePart [("a",⟨.boolean,false⟩),("b",⟨.chars ⟨0,3⟩,true⟩)]
    [("b",⟨.chars ⟨0,6⟩,false⟩),("a",⟨.boolean,true⟩)]).toOption =
    some [("a",⟨.boolean,true⟩),("b",⟨.chars ⟨0,6⟩,true⟩)] := by decide

private def emitClosedChecks : IO Unit := do
  let check := fun (tag ty lhs rhs expected : String) =>
    let stmt := s!"LET x TYPED RECORD {ty} = {lhs} RETURN x={rhs} AS v"
    let q := s!"(SELECT COALESCE(v::text,'unknown') FROM gql.request({sqlText stmt}) AS t(v boolean))"
    conversionCheck ("closed " ++ tag) q (sqlText expected)
  let samples : List (String × FieldRow (Option FixedValue)) := [
    ("a:1,b:1.25",closedValue (some ⟨1,0⟩) (some ⟨125,2⟩)),
    ("b:1.250,a:1.0",(closedValue (some ⟨10,1⟩) (some ⟨1250,3⟩)).reverse),
    ("a:1,b:NULL",closedValue (some ⟨1,0⟩) none),
    ("b:NULL,a:2",(closedValue (some ⟨2,0⟩) none).reverse),
    ("a:127,b:99.99",closedValue (some ⟨127,0⟩) (some ⟨9999,2⟩)),
    ("b:-99.99,a:-128",(closedValue (some ⟨-128,0⟩) (some ⟨-9999,2⟩)).reverse),
    ("a:128,b:1",closedValue (some ⟨128,0⟩) (some ⟨1,0⟩)),
    ("a:-129,b:1",closedValue (some ⟨-129,0⟩) (some ⟨1,0⟩)),
    ("b:100,a:1",(closedValue (some ⟨1,0⟩) (some ⟨100,0⟩)).reverse),
    ("b:1.251,a:1",(closedValue (some ⟨1,0⟩) (some ⟨1251,3⟩)).reverse),
    ("a:NULL,b:1",closedValue none (some ⟨1,0⟩)),
    ("a:1",[("a",some ⟨1,0⟩)]),
    ("a:1,b:NULL,c:1",closedValue (some ⟨1,0⟩) none ++ [("c",some ⟨1,0⟩)]),
    ("b:1,c:1",[("b",some ⟨1,0⟩),("c",some ⟨1,0⟩)])]
  let rhs : List (String × FieldRow (Option FixedValue)) := [
    ("{b:1.250,a:1}",(closedValue (some ⟨1,0⟩) (some ⟨1250,3⟩)).reverse),
    ("{a:1,b:NULL}",closedValue (some ⟨1,0⟩) none)]
  for reverse in [false,true] do
    let typ := if reverse then "{b DECIMAL(4,2),a INT8 NOT NULL}" else "{a INT8 NOT NULL,b DECIMAL(4,2)}"
    let site := if reverse then closedSite.reverse else closedSite
    for ((text,row),i) in samples.zipIdx do
      let lhs := "{" ++ text ++ "}"
      for ((target,other),j) in rhs.zipIdx do
        let out := alignClosed ExactField.put site row
        check s!"simple {reverse} {i} {j}" typ lhs target (closedTruth keyReport out other)
      let anchor := closedValue (some ⟨2,0⟩) none
      let nested := alignClosed (alignClosed ExactField.put) [("p",site),("q",site)]
        [("q",anchor),("p",row)]
      let shape := "{p RECORD " ++ typ ++ ",q RECORD " ++ typ ++ "}"
      let source := "{q:{a:2,b:NULL},p:" ++ lhs ++ "}"
      let other := [("p",closedValue (some ⟨1,0⟩) (some ⟨125,2⟩)),("q",anchor.reverse)]
      check s!"nested {reverse} {i}" shape source "{p:{a:1,b:1.25},q:{b:NULL,a:2}}"
        (closedTruth (recordReport keyReport) nested other)

private def callSeed (value : Int) : ExecutionFrame :=
  {ExecutionFrame.root with table := ⟨[("x","INTEGER")],[[("x",some value)]]⟩}

private def callOffset (dest src : String) (n : Int) : LocalDefinition :=
  ⟨dest,"INTEGER",[src],fun row => (row.lookup src).join.map (· + n)⟩

private def showCall (rows : List RowFields) (names : List String) :=
  String.intercalate "," (rows.map fun r => String.intercalate "/" (names.map fun k =>
    ((r.lookup k).join.map toString).getD "_"))

-- The SQL checks below exercise the scope and null extension cases.
example : checkDefinitions [] [⟨"x","INTEGER",[],fun _ => some 1⟩,callOffset "y" "x" 1] = false :=
  by decide
example : (CallScope.mk (some ["missing"]) [] [.query]).allowed .root = false := by decide
example : (CallScope.mk (some ["x","x"]) [] [.query]).allowed (callSeed 1) = false := by decide
example : ((CallScope.mk (some []) [] [.query]).enter (callSeed 1) [("x",some 1)]).record = [] :=
  by decide
example : ((CallScope.mk none [("v","INTEGER")] [.query]).execute .root true
    (fun _ => some [])).table.rows = [[("v",none)]] := by decide
example : ((CallScope.mk (some ["x"]) [("y","INTEGER")] [.query]).execute (callSeed 1) false
    (fun _ => some [[("y",some 2)]])).table.rows = [[("x",some 1),("y",some 2)]] := by decide
example : (CallScope.mk none [] [.data]).allowed .root = false := by decide

private def emitCallChecks : IO Unit := do
  let checked := fun (tag stmt shape expr expected : String) =>
    let q := s!"(SELECT COALESCE(string_agg({expr},','),'') FROM gql.request({sqlText stmt}) AS t({shape}))"
    conversionCheck ("inline " ++ tag) q (sqlText expected)
  for n in [-4,0,7,42] do
    let f := callSeed n
    let start := s!"LET x={n} "
    for (kind,scope,imports) in [("implicit","",none),("explicit","(x) ",some ["x"]),
                                   ("closed","() ",some [])] do
      let op : CallScope := ⟨imports,[("z","INTEGER")],[.query]⟩
      for delta in [1,3] do
        let init := if kind == "closed" then toString delta else s!"x+{delta}"
        for empty in [false,true] do
          let limit := if empty then " LIMIT 0" else ""
          let stmt := start ++ "CALL " ++ scope ++ "{ RETURN " ++ init ++ " AS z" ++ limit ++ " } RETURN x,z"
          let body := fun child : ExecutionFrame =>
            let z := if kind == "closed" then some delta else (callOffset "z" "x" delta).read child.record
            some (if empty then [] else [[("z",z)]])
          let rows := (op.execute f false body).table.rows
          checked s!"{n} {kind} {delta} {empty}" stmt "x numeric,z numeric" "x::text||'/'||z::text"
            (if op.allowed f then showCall rows ["x","z"] else "42000")
      let bad : CallScope := {op with exports := [("x","INTEGER")]}
      checked s!"{n} {kind} collision" (start ++ "CALL " ++ scope ++ "{ RETURN 1 AS x } RETURN x")
        "x numeric" "x::text" (if bad.allowed f then "unexpected binding" else "42000")
    let row : RowFields := [("x",some n)]
    for shift in [1,4] do
      let a := callOffset "a" "x" shift
      let b := callOffset "b" "x" 2
      let seq := callOffset "b" "a" 2
      let same := expandDefinitions ["x"] [a,b] row
      let chained := expandDefinitions ["x","a"] [seq] (expandDefinitions ["x"] [a] row)
      let triple := fun tag body result =>
        checked s!"{n} let {shift} {tag}" (start ++ body ++ " RETURN x,a,b")
          "x numeric,a numeric,b numeric" "x::text||'/'||a::text||'/'||b::text"
          (showCall [result] ["x","a","b"])
      triple "parallel" s!"LET a=x+{shift},b=x+2" same
      triple "sequential" s!"LET a=x+{shift} LET b=a+2" chained

private def correlatedFrame (pairs : List (Int × Int)) : ExecutionFrame :=
  {ExecutionFrame.root with table := ⟨[("x","INTEGER"),("z","INTEGER")],
    pairs.map fun p => [("x",some p.1),("z",some p.2)]⟩}

private def correlatedCall (imports : Option (List String)) : CallScope :=
  ⟨imports,[("y","INTEGER")],[.query]⟩

example : (correlatedCall (some ["x"])).canRead (correlatedFrame []) ["z"] = false := by decide
example : (correlatedCall (some [])).canRead (correlatedFrame []) [] = true := by decide
example : (correlatedCall (some ["z","x"])).canRead (correlatedFrame []) ["x","x"] = true :=
  by decide
example : (correlatedCall none).agrees (fun _ v => v ≠ none) true (some []) → False := by
  intro h
  exact h.2 rfl rfl ("y","INTEGER") (by decide) rfl
example : ((correlatedCall (some ["x"])).execute (correlatedFrame [(0,1),(0,1)])
    true (fun _ => some [])).table.rows.count [("x",some 0),("z",some 1),("y",none)] = 2 :=
  by decide

private def callComparison (tag stmt expected : String) (names : List String) : IO Unit :=
  let cols := String.intercalate "," names
  let shape := String.intercalate "," (names.map (· ++ " numeric"))
  let expr := String.intercalate "||'/'||" (names.map fun n => s!"COALESCE({n}::text,'_')")
  let q := s!"(SELECT COALESCE(string_agg({expr},',' ORDER BY {cols}),'') FROM gql.request({sqlText stmt}) AS t({shape}))"
  conversionCheck ("correlated " ++ tag) q (sqlText expected)

private def emitCorrelationChecks : IO Unit := do
  -- Canonical observation of a bag, independent of execution order.
  let cmp := fun (k : String) (a b : RowFields) =>
    match (a.lookup k).join, (b.lookup k).join with
    | _, none => true
    | none, some _ => false
    | some x, some y => decide (x ≤ y)
  for (label,start,pairs) in [
      ("empty","RETURN 0 AS x,1 AS z LIMIT 0 NEXT ",[]),
      ("one","RETURN 4 AS x,7 AS z NEXT ",[(4,7)]),
      ("bag","RETURN -1 AS x,7 AS z UNION ALL RETURN -1 AS x,7 AS z UNION ALL RETURN 2 AS x,3 AS z NEXT ",
       [(-1,7),(-1,7),(2,3)])] do
    let f := correlatedFrame pairs
    for opt in [false,true] do
      let beginCall := start ++ (if opt then "OPTIONAL " else "") ++ "CALL "
      let check := fun (tag call : String) (c : CallScope) (reads : List String)
          (body : ExecutionFrame → Option (List RowFields)) =>
        let stmt := beginCall ++ call ++ " RETURN x,z,y"
        let cols := ["x","z","y"]
        let rows := (c.execute f opt body).table.rows
        let sorted := cols.foldr (fun name rs => rs.mergeSort (cmp name)) rows
        callComparison s!"{label} {opt} {tag}" stmt
          (if c.canRead f reads then showCall sorted cols else "42000") cols
      let offset := fun child : ExecutionFrame =>
        let x := (child.record.lookup "x").join
        let z := (child.record.lookup "z").join
        some [[("y",x.bind (fun a => z.map (a + ·)))]]
      let plus := fun child : ExecutionFrame =>
        some [[("y",(callOffset "y" "x" 2).read child.record)]]
      let xOnly := correlatedCall (some ["x"])
      let closed := correlatedCall (some [])
      check "all" "{ RETURN x+z AS y }" (correlatedCall none) ["x","z"] offset
      check "reverse" "(z,x) { RETURN x+z AS y }" (correlatedCall (some ["z","x"])) ["x","z"] offset
      check "partial" "(x) { RETURN x+2 AS y }" xOnly ["x"] plus
      check "filter" "(x) { FILTER x>0 RETURN x+2 AS y }" xOnly ["x"] (fun child =>
        if (child.record.lookup "x").join.any (· > 0) then plus child else some [])
      check "empty" "(x) { RETURN x+2 AS y LIMIT 0 }" xOnly ["x"] (fun _ => some [])
      check "twice" "() { RETURN 2 AS y UNION ALL RETURN 2 AS y }" closed []
        (fun _ => some [[("y",some 2)],[("y",some 2)]])
      check "union" "(x) { RETURN x+1 AS y UNION ALL RETURN x+3 AS y }" xOnly ["x"]
        (fun child => some ([1,3].map fun n => [("y",(callOffset "y" "x" n).read child.record)]))
      check "hidden" "() { RETURN x+2 AS y }" closed ["x"] plus
      check "partial hidden" "(x) { RETURN x+z AS y }" xOnly ["x","z"] offset
      check "repeated" "(x,x) { RETURN x+2 AS y }" (correlatedCall (some ["x","x"])) ["x"] plus
      check "missing" "(x,missing) { RETURN x+2 AS y }"
        (correlatedCall (some ["x","missing"])) ["x"] plus
      let bad := {xOnly with exports := [("z","INTEGER")]}
      let collision := beginCall ++ "(x) { RETURN x+2 AS z } RETURN x,z"
      callComparison s!"{label} {opt} collision" collision
        (if bad.canRead f ["x"] then "invalid" else "42000") ["x","z"]
  let nullable := { (callSeed 0) with table := ⟨[("x","INTEGER")],[[("x",none)]]⟩ }
  for opt in [false,true] do
    let op := correlatedCall (some ["x"])
    for filtered in [false,true] do
      let stmt := "RETURN CAST(NULL AS DECIMAL(3,0)) AS x NEXT " ++
        (if opt then "OPTIONAL " else "") ++ "CALL (x) { " ++
        (if filtered then "FILTER x>0 " else "") ++ "RETURN x+1 AS y } RETURN x,y"
      let body := fun child : ExecutionFrame =>
        let x := (child.record.lookup "x").join
        some (if filtered && !x.any (· > 0) then [] else [[("y",x.map (· + 1))]])
      let rows := (op.execute nullable opt body).table.rows
      callComparison s!"null {opt} {filtered}" stmt (showCall rows ["x","y"]) ["x","y"]
  let empty := correlatedCall none
  let padded := (empty.execute .root true (fun _ => some [])).table.rows
  callComparison "unit" "OPTIONAL CALL { RETURN 1 AS y LIMIT 0 } RETURN y"
    (showCall padded ["y"]) ["y"]
  for n in [-3,1,7] do
    let x : LocalDefinition := ⟨"x","INTEGER",[],fun _ => some n⟩
    let y := callOffset "y" "x" 1
    for (tag,defs,text) in [("forward",[y,x],s!"y=x+1,x={n}"),("backward",[x,y],s!"x={n},y=x+1"),
                             ("self",[callOffset "y" "y" n],s!"y=y+({n})")] do
      callComparison s!"let {tag} {n}" ("LET " ++ text ++ " RETURN y")
        (if checkDefinitions [] defs then "invalid" else "42000") ["y"]

private def candidateInputs : List (String × FixedValue) :=
  [("d",⟨7250,3⟩),("u",⟨7000,3⟩),("i",⟨7,0⟩),("p",⟨2^31*1000,3⟩),
   ("w",⟨2^63*1000,3⟩),("m",⟨-(2^31)*1000,3⟩),("r",⟨-(2^63)*1000,3⟩)]

example : exactChoice true ⟨7000,3⟩ = some (some .i32) := by decide
example : exactChoice false ⟨7000,3⟩ = some none := by decide
example : exactChoice true ⟨(2^31)*1000,3⟩ = some (some .i64) := by decide
example : exactChoice true ⟨(2^63)*1000,3⟩ = some (some .general) := by decide
example : independentSlots ExactArm.matches [.dynamic [],.unchanged] [⟨1,0⟩,⟨0,0⟩] = none :=
  by decide
example : fieldsLegal (α := Nat) (β := Int) [⟨"a",1,fun _ => 2⟩,⟨"a",3,fun _ => 4⟩] 64 = false :=
  by decide

private def candidateCheck (expr : String) (answer : DecimalInput) : IO Unit := do
  let stmt := "USE lean_arms MATCH (n:N) RETURN " ++ expr ++ " AS v"
  let val := "(gql.unpack_numeric_scalar(v)).exact"
  let (check,expected) := match answer with
    | .error e => ("v::text",e)
    | .ok none => ("(v IS NULL)::text","true")
    | .ok (some z) =>
      (s!"({val} = {z.coefficient}e-{z.scale} AND scale({val}) = {z.scale})::text","true")
  conversionCheck ("candidate " ++ expr.replace ":" "=")
    s!"(SELECT {check} FROM gql.request({sqlText stmt}) AS t(v gql.property_scalar))" (sqlText expected)

private def candidateFields (u v : FixedValue) (localNames : Bool) : DecimalInput :=
  let fs : List (FieldSource String FixedValue) :=
    [⟨"a","NUMERIC",fun _ => u⟩,⟨"b","NUMERIC",fun _ => v⟩]
  let read := fun r : FieldRow FixedValue =>
    match r.lookup "a",r.lookup "b" with
    | some x,some y => (DecimalOp.add.calculate (selectFixed true x) (selectFixed true y)).map some
    | _,_ => .error "42000"
  if localNames then letValue fs [] read else read (fieldValues fs [])

private def twoChoices : List (OperandChoices Nat) := [.dynamic [1,2],.dynamic [1,2]]

/-- The independently selected pair [1,1] is illegal here. A valid
pair can require backtracking past a whole matching prefix. -/
example : eligibleProduct twoChoices (· == [some 2,some 1]) (fun _ _ => true) [3,4] =
    some [some 2,some 1] := by decide
example : eligibleProduct twoChoices (· == [some 2,some 1]) (· == ·) [1,1] = none := by decide
example : eligibleProduct twoChoices (fun ts => ts != [some 1,some 1]) (fun _ _ => true) [3,4] =
    some [some 1,some 2] := by decide
example : filteredDispatch twoChoices (fun _ => false) (fun _ => .error "22012")
    (fun _ (_ : Nat) => true) (fun _ _ => .ok 1) = .error "22G03" := by rfl
example : filteredDispatch twoChoices (· == [some 2,some 2]) (fun _ => .error "22012")
    (fun _ (_ : Nat) => false) (fun _ _ => .ok 1) = .error "22012" := by rfl
example : filteredDispatch twoChoices (fun _ => true) (fun _ => .ok [1,2])
    (fun _ _ => true) (fun ts _ => if ts == [some 1,some 1] then .error "22003" else .ok 1) =
      .error "22003" := by rfl

example : runScalarQuery .root .topOne (fun _ => .ok []) = .ok none := by rfl
example : runScalarQuery .root .topOne (fun _ => .ok [none,some 1]) = .ok none := by rfl
example : scalarDeclared [("v","INTEGER")] false true true = none := by rfl

private def emitFilteredChecks : IO Unit := do
  let cases : List (String × Except String FixedValue) :=
    [("n.d*4",openChain ⟨7250,3⟩ [(.mul,false,⟨4,0⟩)]),
     ("n.m+0",openChain ⟨-(2^31)*1000,3⟩ [(.add,false,⟨0,0⟩)]),
     ("n.r+0",openChain ⟨-(2^63)*1000,3⟩ [(.add,false,⟨0,0⟩)])]
  for (expr,result) in cases do
    let yes : CaseBranch := ⟨false,result.map NumericCell.number⟩
    let choices : List (String × CaseBranch) :=
      [("NULL",⟨false,.ok .missing⟩),(expr,yes),
       ("n.d",⟨true,.ok (.number ⟨7250,3⟩)⟩),("n.s",⟨true,.ok .other⟩)]
    for (text,fallback) in choices do
      for (condition,flag) in [("TRUE",true),("FALSE",false)] do
        let q := "CASE WHEN " ++ condition ++ " THEN " ++ expr ++ " ELSE " ++ text ++ " END"
        let evaluate := caseArithmetic (some flag) yes fallback
        candidateCheck (q ++ "*2") (evaluate fun _ x => DecimalOp.mul.calculate x ⟨2,0⟩)
        candidateCheck ("-(" ++ q ++ ")") (evaluate fun arm x => signedSlot arm x true)
  let aggregates : List (String × String × (List (Option Int) → Option Int)) :=
    [("USE lean_arms RETURN VALUE { RETURN COUNT(1) AS n } AS v","bigint",
      fun xs => some (Int.ofNat (xs.filterMap id).length)),
     ("RETURN COALESCE(VALUE { RETURN SUM(1) AS v },0) AS v","numeric",
      fun xs => if (xs.filterMap id).isEmpty then none else some (xs.filterMap id).sum)]
  for (query,ty,reduce) in aggregates do
    let answer := runScalarQuery .root (.reduction reduce)
      (fun f => .ok (f.table.rows.map fun _ => some 1))
    let result := match answer with
      | .ok v => toString (v.getD 0)
      | .error e => e
    conversionCheck ("candidate " ++ query)
      s!"(SELECT v::text FROM gql.request({sqlText query}) AS t(v {ty}))" (sqlText result)

private def emitCandidateChecks : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_arms ANY');
WITH k AS (INSERT INTO lean_arms._ids(kind) VALUES ('n') RETURNING id)
INSERT INTO lean_arms.nodes(id,labels,properties)
SELECT id,ARRAY['N'],gql.pack_property_map(
  ARRAY['d','u','i','p','w','m','r','s'],
  ARRAY[gql.pack_exact_scalar(7.250::numeric),
        gql.pack_exact_scalar(7.000::numeric),
        gql.pack_property_scalar(7::integer),
        gql.pack_exact_scalar(2147483648.000::numeric),
        gql.pack_exact_scalar(9223372036854775808.000::numeric),
        gql.pack_exact_scalar(-2147483648.000::numeric),
        gql.pack_exact_scalar(-9223372036854775808.000::numeric),
        gql.pack_property_scalar(decode('73','hex'))]) FROM k;"
  for (name,x) in candidateInputs do
    let a := "n." ++ name
    for (other,y) in candidateInputs do
      for op in [DecimalOp.add,.sub,.mul] do
        let result := strictDispatch (orderedCombinations [exactOptions true,exactOptions true])
          (fun _ => .ok [x,y]) (strictTests ExactArm.matches) (exactArmBody op)
        candidateCheck (a ++ decimalOpText op ++ "n." ++ other) (result.map some)
    let arm := (exactChoice true x).join.getD .general
    let input := selectFixed true x
    candidateCheck ("+" ++ a) ((signedSlot arm input false).map some)
    let neg := signedSlot arm input true
    candidateCheck ("-" ++ a) (neg.map some)
    candidateCheck ("-(-" ++ a ++ ")") ((neg.bind (signedSlot arm · true)).map some)
    let d : FixedValue := ⟨7250,3⟩
    candidateCheck ("LET a=" ++ a ++ ",b=n.d IN a+b END") (candidateFields x d true)
    candidateCheck ("{a:" ++ a ++ ",b:n.d}.a+{b:n.d,a:" ++ a ++ "}.b") (candidateFields x d false)
  let d : FixedValue := ⟨7250,3⟩
  let i : FixedValue := ⟨7,0⟩
  for expr in ["n.d*4*2","(n.d*4)*2","LET a=n.d*4 IN a*2 END","{x:n.d*4}.x*2"] do
    candidateCheck expr ((openChain d [(.mul,false,⟨4,0⟩),(.mul,false,⟨2,0⟩)]).map some)
  candidateCheck "(n.d-n.d)*2" ((openChain d [(.sub,true,d),(.mul,false,⟨2,0⟩)]).map some)
  candidateCheck "n.i/n.i+1" ((openChain i [(.div,true,i),(.add,false,⟨1,0⟩)]).map some)
  candidateCheck "-(n.i-2147483655)" (((openChain i [(.sub,false,⟨2147483655,0⟩)]).bind
    (signedSlot .general · true)).map some)
  candidateCheck "n.i/0" ((openChain i [(.div,false,⟨0,0⟩)]).map some)
  candidateCheck "n.z/0" (DecimalOp.div.guard (.ok none) (.ok (some ⟨0,0⟩)))
  let bad := strictDispatch (orderedCombinations [exactOptions true,exactOptions true])
    (fun _ => .ok [none,some i]) (strictTests (fun t x => x.any t.matches))
    (fun _ _ => .ok none)
  candidateCheck "n.s+n.i" bad
  emitFilteredChecks
  IO.println "SELECT gql.request('DROP GRAPH lean_arms');"

/-- Six roles, with two operands for the same site. Each independent
source of names blocks a different initial candidate. -/
private def generationFixture : GenerationInput := {
  graphs := [(typeCandidate 0,5)]
  types := [(typeCandidate 1,5)]
  session := [typeCandidate 2]
  dynamic := [typeCandidate 3]
  sites := [
    {offset := 0,identifier := some (typeCandidate 4),dynamicLeaf := true},
    {offset := 64,separated := some (typeCandidate 5),operandAt := fun i => i == 0 || i == 2},
    {offset := 128,construct := some (typeCandidate 6),openGraph := true},
    {offset := 192,sortAggregate := true},
    {offset := 256,implicitElement := true},
    {offset := 320,existsShorthand := true}] }

example : generationFixture.jobs =
    [.leaf,.operand,.operand,.graphType,.orderKey,.anonymous,.witness] := by decide +kernel

example : generationFixture.context.choose = some (typeCandidate 7) := by decide +kernel

example : (generationFixture.before [(.leaf,typeCandidate 7)]).choose =
    some (typeCandidate 8) := by decide +kernel

example : keyBytes [[],['日'],['a','b']] = 6 := by decide +kernel

example : ¬({sites := [{offset := 0},{offset := 0}]} : GenerationInput).limits := by
  simp [GenerationInput.limits]

example : ¬({graphs := [(['a'],2^32)]} : GenerationInput).limits := by
  simp [GenerationInput.limits]

example : hideGenerated [(.operand,"x".toList),(.anonymous,"y".toList)]
    [("v",1),("x",2),("v",1),("y",3)] = [("v",1),("v",1)] := by decide +kernel

-- The nested linear input from pg_gql_test_linear_sites. The fixed n
-- remains on the record even when both MATCH and ORDER BY use it.
private def ambientStart : LinearInput :=
  {sites := ⟨[("n","NODE")],[]⟩}

private def ambientClauses : List LinearClause :=
  [.inputPage,.inputPage,.matchDelta [("n","NODE"),("m","NODE")],
   .inputPage,.inputPage,.matchDelta [("r","NODE")],.inputPage]

private def ambientReturn : OrderedReturn :=
  {projected := [("m","NODE")],keys := [⟨.variable "r","","NODE"⟩]}

private def ambientFinal := (linearBoundary ambientStart ambientClauses).sites

example : linearBoundary ambientStart (ambientClauses.take 2) =
    {ambientStart with ordered := true} := by decide
example : linearBoundary ambientStart (ambientClauses.take 3) =
    ⟨⟨[("n","NODE")],[("m","NODE")]⟩,false,true⟩ := by decide
example : ambientFinal = ⟨[("n","NODE")],[("m","NODE"),("r","NODE")]⟩ := by decide
example : ambientReturn.extended ambientFinal false =
    [("m","NODE"),("n","NODE"),("r","NODE")] := by decide
example : ambientReturn.extended ambientFinal true =
    [("m","NODE"),("r","NODE")] := by decide
example : (ambientReturn.inner ambientFinal).result = some (.statement .empty) := by decide
example : (linearOutput ambientStart ambientClauses ambientReturn).result =
    some (.statement (.bindingTable [("m","NODE")])) := by decide

private def aggregateTerm : SortTerm :=
  .combine (.aggregate (.variable "r")) (.aggregate (.variable "n"))

private def groupedReturn : OrderedReturn :=
  {projected := [("m","NODE")],groups := some ["m"],
   keys := [⟨aggregateTerm,"private","INT64"⟩]}

example : aggregateTerm.allowed (groupedReturn.scope ambientFinal) := by decide
example : ¬aggregateTerm.allowed (ambientReturn.scope ambientFinal) := by decide
example : ¬(SortTerm.combine aggregateTerm (.variable "r")).allowed
    (groupedReturn.scope ambientFinal) := by decide
example : ¬(SortTerm.aggregate .nested).allowed (groupedReturn.scope ambientFinal) := by decide
example : groupedReturn.extended ambientFinal true =
    [("m","NODE"),("private","INT64")] := by decide
example : groupedReturn.publish ambientFinal = [("m","NODE")] := by decide
example : ({ambientReturn with distinct := true} : OrderedReturn).extended ambientFinal true =
    [("m","NODE")] := by decide
example : ({ambientReturn with projected := [("r","STRING")]} : OrderedReturn).extended
    ambientFinal true = [("r","STRING"),("m","NODE")] := by decide

/-- Compare the public request status for source sites with and without
the prohibited form. The typed fixture supplies one S node. -/
private def emitSyntaxChecks : IO Unit := do
  emitLexicalChecks
  emitQuotedChecks
  emitTableChecks
  emitSortChecks
  IO.println "BEGIN;"
  emitFrameChecks
  emitExactChecks
  IO.println "ROLLBACK;"
  emitIdentityChecks
  emitWorkingChecks
  emitLinearChecks
  emitJoinChecks
  emitModelChecks
  IO.println "BEGIN;"
  emitUnionChecks
  emitOctetChecks
  emitMantissaChecks
  emitOctetConversionChecks
  emitChoiceChecks
  IO.println "ROLLBACK;"
  emitTerminalChecks
  emitSiteChecks
  emitAgentChecks
  emitPrivateChecks
  emitBagChecks
  emitTransferChecks
  IO.println "BEGIN;"
  emitClosedChecks
  IO.println "ROLLBACK;"
  emitCallChecks
  emitCorrelationChecks
  IO.println "BEGIN;"
  emitCandidateChecks
  IO.println "ROLLBACK;"
  let check := fun (name statement : String) (ok : Bool) =>
    conversionCheck ("syntax " ++ name)
      s!"(SELECT v::text FROM gql.request({sqlText ("USE lean_typed " ++ statement)}) AS t(v boolean))"
      (sqlText (if ok then "true" else "42000"))
  let cases : List (String × GqlSite × String) := [
    ("projection", .result ["v"], "RETURN TRUE AS v"),
    ("no projection", .result [], "RETURN NO BINDINGS"),
    ("yield no", .yieldItems ["NO"], "MATCH (NO:S) YIELD NO RETURN NO IS NOT NULL AS v"),
    ("yield no bindings", .yieldItems [], "MATCH (NO:S) YIELD NO BINDINGS RETURN TRUE AS v"),
    ("regular name", .element false "TEMP", "MATCH (TEMP:S) RETURN TEMP IS NOT NULL AS v"),
    ("temporary variable", .element true "x", "MATCH (TEMP x:S) RETURN TRUE AS v"),
    ("plain list", .listType false, "RETURN LIST[1] IS TYPED LIST<INT> AS v"),
    ("group list", .listType true, "RETURN LIST[1] IS TYPED GROUP LIST<INT> AS v"),
    ("duplicate types", .unionType ["INT","INT"], "RETURN 1 IS TYPED ANY<INT | INT> AS v"),
    ("singleton union", .unionType ["INT"], "RETURN 1 IS TYPED ANY<INT> AS v")]
  for (name,site,statement) in cases do
    check name statement site.check
  for n in [0,1,127,128] do
    let chars := List.replicate n '東'
    check s!"identifier {n}" ("RETURN TRUE AS `" ++ String.ofList chars ++ "`")
      (validRepresentative (· == '東') chars)
  let pieces : List (String × List (Fin 16) × String × List (Fin 16)) :=
    [("4 1",[4,1],"4 2",[4,2]),("4",[4],"142",[1,4,2]),("ff",[15,15],"",[])]
  for ((first,x,second,y),i) in pieces.zipIdx do
    for (gap,j) in [" ","\n","/*x*/","/*\n*/","// line\r\n"].zipIdx do
      let source := "RETURN X'" ++ first ++ "'" ++ gap ++ "'" ++ second ++ "' AS b"
      let expected := match joinByteParts x gap y with
        | none => "42000"
        | some bytes => (String.join (bytes.map fun b =>
            let digits := Nat.toDigits 16 b
            String.ofList (List.replicate (2 - digits.length) '0' ++ digits))).toLower
      conversionCheck s!"syntax bytes {i} {j}"
        s!"(SELECT encode(b,'hex') FROM gql.request({sqlText source}) AS t(b bytea))"
        (sqlText expected)

/-- Same 63-byte shapes as query_graph_ddl/private_type_targets. -/
private def occupiedNames : FreshContext := {
  objects := ['z' :: List.replicate 62 'a', 'z' :: (List.replicate 61 'a' ++ ['b'])]
  session := ['z' :: List.replicate 62 'b']
  dynamic := ['z' :: (List.replicate 61 'b' ++ ['a'])]
}

example : occupiedNames.choose = some (typeCandidate 1) := by decide +kernel
example : ({occupiedNames with generated := [typeCandidate 1]} : FreshContext).choose =
    some (typeCandidate 2) := by decide +kernel
example : createOpenErased [(typeCandidate 0,.graphType)] (typeCandidate 1) =
    some [(typeCandidate 1,.graph none),(typeCandidate 0,.graphType)] := by decide +kernel
example : createOpenErased [(typeCandidate 0,.graphType)] (typeCandidate 0) =
    none := by decide +kernel

example : identifierTooLong (List.replicate 127 '𠮷') = false := by decide +kernel
example : identifierTooLong (List.replicate 128 '𠮷') = true := by decide +kernel
example : commentControl 0x2065 = false ∧ commentControl 0x2066 = true := by decide
example : (([.bracket "x",.whitespace " ",.bracket "\r\nx",.bracket "z"] : List SeparatorPart)
    |>.flatMap SeparatorPart.replacement) = [' ', ' ', '\n', ' '] := by decide

private def maxFinite : FiniteRatio := ⟨(2^53-1)*2^971,1⟩

section
set_option exponentiation.threshold 4096
set_option maxRecDepth 8192
set_option maxHeartbeats 800000

example : evenQuotient ((2^53-1)*2^971+1) (2^971) = 2^53-1 :=
  (top_plus_one _ _ (by decide +kernel)).1
example : binary64Grid.checkedRound ((FloatOp.add.combine maxFinite ⟨1,1⟩).magnitude) 1 =
    none := by decide +kernel
example : binary64Grid.checkedRound ((FloatOp.sub.combine maxFinite ⟨1,1⟩).magnitude) 1 =
    some binary64Grid.top := by decide +kernel
end

/-- Differential checks through the open-graph property decoder, mixed
arithmetic and request wrapper. Compare binary64 bytes, including the
sign for every nonzero result. -/
private def emitArithmeticChecks : IO Unit := do
  IO.println "WITH k AS (INSERT INTO lean_typed._ids(kind) VALUES ('n') RETURNING id)
INSERT INTO lean_typed.nodes(id,labels,properties)
SELECT id,ARRAY['Z'],gql.pack_property_map(
  ARRAY['hi','lo','tiny','up','down'],
  ARRAY[gql.pack_property_scalar('1.7976931348623157e308'::float8),
        gql.pack_property_scalar('-1.7976931348623157e308'::float8),
        gql.pack_property_scalar('5e-324'::float8),
        gql.pack_property_scalar(1.00000000000000001::numeric),
        gql.pack_property_scalar(0.99999999999999999::numeric)]) FROM k;"
  let hi : FloatExpr := .value maxFinite
  let lo : FloatExpr := .value ⟨-maxFinite.num,1⟩
  let tiny : FloatExpr := .value ⟨1,binary64Scale⟩
  let up : FloatExpr := .value ⟨10^17+1,10^17⟩
  let down : FloatExpr := .value ⟨10^17-1,10^17⟩
  let one : FloatExpr := .value ⟨1,1⟩
  let zero : FloatExpr := .value ⟨0,1⟩
  let cases : List (String × FloatExpr) := [
    ("p.hi + 1", .apply .add hi one), ("p.lo - 1", .apply .sub lo one),
    ("1e0 + p.hi", .apply .add one hi), ("1e0 - p.lo", .apply .sub one lo),
    ("p.hi + 1.0", .apply .add hi one), ("p.lo - 1.0", .apply .sub lo one),
    ("p.hi - 1", .apply .sub hi one), ("p.lo + 1.0", .apply .add lo one),
    ("p.hi + p.lo", .apply .add hi lo), ("p.hi / 0", .apply .div hi zero),
    ("p.hi * p.up", .apply .mul hi up), ("p.lo / p.down", .apply .div lo down),
    ("p.down * p.hi", .apply .mul down hi), ("p.lo / p.up", .apply .div lo up),
    ("p.tiny * p.down", .apply .mul tiny down), ("p.tiny / p.up", .apply .div tiny up),
    ("p.up * p.tiny", .apply .mul up tiny), ("p.tiny / p.down", .apply .div tiny down),
    ("(p.hi - 1) + 1", .apply .add (.apply .sub hi one) one),
    ("(p.hi + 1) - 1", .apply .sub (.apply .add hi one) one),
    ("1 - (p.lo + 1)", .apply .sub one (.apply .add lo one)),
    ("1 + (p.lo - 1)", .apply .add one (.apply .sub lo one)),
    ("(p.hi * p.down) * p.up", .apply .mul (.apply .mul hi down) up),
    ("(p.hi - 1) + p.lo", .apply .add (.apply .sub hi one) lo)]
  for (expr,tree) in cases do
    let source := "USE lean_typed MATCH (p:Z) RETURN " ++ expr ++ " AS v"
    let expected := match tree.eval with
      | .error code => code
      | .ok x =>
        let digits := Nat.toDigits 16 (binary64Grid.encode (x.num < 0) x.num.natAbs)
        String.ofList (List.replicate (16 - digits.length) '0' ++ digits) |>.toLower
    -- The approximate literal fixes the projected column type at bind time.
    let (projection,ty) := if expr.startsWith "1e0 " then ("v","float8")
      else ("(gql.unpack_property_scalar(v)).approximate","gql.property_scalar")
    conversionCheck ("arithmetic " ++ expr)
      s!"(SELECT encode(float8send({projection}),'hex') FROM gql.request({sqlText source}) AS t(v {ty}))"
      (sqlText expected)

-- Source restrictions precede substitution and name validation.
example : checkedYield [] ["x","y"] [] [] none = .ok ["x","y"] := by rfl
example : checkedYield [] ["x"] [] [] (some ["z"]) = .error .restriction := by rfl
example : checkedYield ["GQ19"] ["x"] [] [] (some ["z"]) = .error .names := by rfl
example : checkedYield ["GQ19"] ["x"] [] [] (some ["x","x"]) = .error .names := by rfl
example : checkedYield ["GQ19"] ["x","y","z","a","b"] ["z","y"] ["x","a"]
    (some ["b","y"]) = .ok ["z","x","a","b","y"] := by rfl
example : checkedYield [] [] [] [] none = .ok [] := by rfl
example : checkedYield ["GQ19"] [] [] [] (some []) = .error .restriction := by rfl
example : firstRule (some 10) [(false,1),(true,2),(true,3)] = some 2 := by decide
example : firstRule (none : Option Nat) [(false,1),(false,2)] = none := by decide

private def checkedEmpty (generation : Nat) (session supplied : FieldRow Nat) :=
  runCheckedRead ⟨0,[(['g'],⟨1,some generation⟩)]⟩
    [{graph := some (some ⟨1,some 3⟩)}] (· == ·) session supplied ["p"]
    (fun _ => ([] : List Int))

example : checkedEmpty 3 [("p",1)] [("p",1)] = some [] := by decide
example : checkedEmpty 4 [("p",1)] [("p",1)] = none := by decide
example : checkedEmpty 3 [("p",2)] [("p",1)] = none := by decide
example : checkedEmpty 3 [("p",1)] [] = none := by decide

private def nestedLayer : RuleTree NumericLayer (Option FixedValue) :=
  .node .term none (.node .expr none (.node .primary none .empty .empty) .empty)
    (.node .primary (some ⟨1,0⟩) (.node .primary none .empty .empty) .empty)

example : numericNullGuard nestedLayer = false := by decide
example : directContents .procedure .primary nestedLayer = [none,some ⟨1,0⟩,none] := by rfl
example : directContents .procedure .primary (.node .procedure none nestedLayer .empty) = [] := by rfl
example : "mATch".toList.map latinKeyword = "MATCH".toList := by decide

private def sourceRef : RefKey := ⟨1,.node,12,7⟩
private def localOtherRef : RefKey := ⟨1,.node,13,7⟩
private def foreignLocalId : RefKey := ⟨2,.node,12,7⟩
private def previousLocalId : RefKey := ⟨1,.node,12,6⟩

private def refReadAtSeven : Snapshot := fun key =>
  if key.incarnation = 7 then some ⟨[],[],none⟩ else none

private theorem refReadAtSeven_unique : snapshotIncarnationUnique refReadAtSeven := by
  intro a b ha hb _ _ _
  have currentA : a.incarnation = 7 := by
    by_cases same : a.incarnation = 7
    · exact same
    · simp [refReadAtSeven,same] at ha
  have currentB : b.incarnation = 7 := by
    by_cases same : b.incarnation = 7
    · exact same
    · simp [refReadAtSeven,same] at hb
  exact currentA.trans currentB.symm

example :
    localReferenceEqual (some sourceRef) (some localOtherRef) =
      (fixedMatchLiteralRef (some sourceRef) (some localOtherRef)).equal := by
  apply local_reference_equal refReadAtSeven refReadAtSeven_unique 1 .node
  · intro a present
    have : sourceRef = a := by simpa using present
    subst a
    exact ⟨rfl,rfl,rfl⟩
  · intro a present
    have : localOtherRef = a := by simpa using present
    subst a
    exact ⟨rfl,rfl,rfl⟩

example :
    localReferenceEqual (some sourceRef) (some sourceRef) = some true ∧
      localReferenceEqual (some sourceRef) (some localOtherRef) = some false ∧
      (fixedMatchLiteralRef (some sourceRef) (some sourceRef)).equal = some true := by
  exact ⟨rfl,rfl,rfl⟩

example :
    localReferenceEqual (some sourceRef) (some foreignLocalId) = some true ∧
      (fixedMatchObservedRef (some sourceRef) (some foreignLocalId)).equal = some false ∧
      (fixedMatchLiteralRef (some sourceRef) (some foreignLocalId)).equal = some false := by
  exact ⟨rfl,rfl,rfl⟩

/-- Reusing a local ID in a different incarnation is outside the
single-snapshot premise. It is an observable counterexample to
unconditionally narrowing reference comparison to the local ID. -/
example :
    localReferenceEqual (some sourceRef) (some previousLocalId) = some true ∧
      (fixedMatchLiteralRef (some sourceRef) (some previousLocalId)).equal = some false ∧
      refReadAtSeven previousLocalId = none := by
  exact ⟨rfl,rfl,rfl⟩

example :
    localReferenceEqual (some sourceRef) none = none ∧
      localReferenceEqual none (some sourceRef) = none ∧
      (fixedMatchLiteralRef none none).equal = none ∧
      notNullable (localReferenceEqual none (some sourceRef)) = none := by
  exact ⟨rfl,rfl,rfl,rfl⟩

private def caseLocalReference : Option RefKey := some ⟨1,.node,12,7⟩
private def caseForeignReference : Option RefKey := some ⟨2,.node,12,7⟩

private def referenceCaseValue (x : Nat) : ChoiceArm Unit Nat := .expression () (.ok (some x))

-- A local ID in another graph skips the first WHEN; matching the
-- complete key in the next list chooses its result before a later hit.
example :
    simpleReferenceChoice completeRefEquality caseLocalReference
      [([.equal caseForeignReference],referenceCaseValue 1),
       ([.equal caseForeignReference,.equal caseLocalReference],referenceCaseValue 2),
       ([.notEqual caseForeignReference],referenceCaseValue 3)]
      (some (referenceCaseValue 4)) Except.ok = .ok (some 2) := by
  rfl

example :
    simpleReferenceChoice completeRefEquality caseLocalReference
      [([.notEqual caseLocalReference,.equal caseForeignReference],referenceCaseValue 1),
       ([.notEqual caseForeignReference,.missing false],referenceCaseValue 2)]
      none Except.ok = .ok (some 2) := by
  rfl

-- Equality and inequality both yield UNKNOWN for a missing operand.
-- An explicit null test can turn a different WHEN list true.
example :
    referenceWhenCondition completeRefEquality none
      [.equal caseLocalReference,.notEqual caseForeignReference] = none ∧
    simpleReferenceChoice completeRefEquality none
      [([.equal caseLocalReference,.notEqual caseForeignReference],referenceCaseValue 1),
       ([.equal caseForeignReference,.missing false],referenceCaseValue 2)]
      (some (referenceCaseValue 3)) Except.ok = .ok (some 2) := by
  exact ⟨rfl,rfl⟩

-- FALSE OR UNKNOWN stays UNKNOWN. No true clause reaches implicit ELSE.
example :
    referenceWhenCondition completeRefEquality caseLocalReference
      [.equal caseForeignReference,.notEqual none] = none ∧
    simpleReferenceChoice completeRefEquality none
      [([.notEqual caseLocalReference,.missing true],referenceCaseValue 4)]
      none Except.ok = .ok none := by
  exact ⟨rfl,rfl⟩

-- A selected NULL is still a selected branch. Later errors and fallback
-- outcomes are not returned.
example :
    simpleReferenceChoice completeRefEquality caseLocalReference
      [([.equal caseLocalReference],.bare),
       ([.missing true],.expression () (.error "22012"))]
      (some (referenceCaseValue 4)) Except.ok = .ok none := by
  rfl

example :
    simpleReferenceChoice completeRefEquality caseLocalReference
      [([.equal caseForeignReference],.expression () (.error "22012")),
       ([.equal caseLocalReference],.expression () (.error "22003")),
       ([.missing true],referenceCaseValue 4)]
      none Except.ok = .error "22003" := by
  rfl

private def leftChoiceKey : RefKey := ⟨1,.node,12,7⟩
private def rightChoiceKey : RefKey := ⟨2,.node,12,7⟩

-- A missing candidate falls through to the first material reference.
-- The next candidate shares its local ID but belongs to another graph.
example :
    compareReferenceChoices
      (coalesceValue [.ok none,.ok (some rightChoiceKey),.ok (some leftChoiceKey)])
      (.ok (some leftChoiceKey)) = .ok (some false) := by
  rfl

example :
    compareReferenceChoices
      (searchedValue Except.ok (.error "22012")
        [(none,.ok (some leftChoiceKey)),(some true,.ok (some rightChoiceKey)),
         (some true,.ok (some leftChoiceKey))])
      (.ok (some rightChoiceKey)) = .ok (some true) := by
  rfl

-- NULLIF compares complete keys. A missing comparand still preserves
-- the left reference, while equality produces an unknown outer test.
example :
    compareReferenceChoices (nullIfReference (some leftChoiceKey) (some rightChoiceKey))
      (.ok (some leftChoiceKey)) = .ok (some true) ∧
    compareReferenceChoices (nullIfReference (some leftChoiceKey) none)
      (.ok (some rightChoiceKey)) = .ok (some false) ∧
    compareReferenceChoices (nullIfReference (some leftChoiceKey) (some leftChoiceKey))
      (.ok (some leftChoiceKey)) = .ok none := by
  exact ⟨rfl,rfl,rfl⟩

example :
    compareReferenceChoices
      (coalesceValue [nullIfReference (some leftChoiceKey) (some leftChoiceKey),
        searchedValue Except.ok (.ok (some leftChoiceKey)) [(some true,.ok (some rightChoiceKey))]])
      (.ok (some leftChoiceKey)) = .ok (some false) := by
  rfl

example :
    compareReferenceChoices (coalesceValue [.ok none,.ok none]) (.ok (some leftChoiceKey)) = .ok none ∧
    compareReferenceChoices (coalesceValue [.ok none,.error "22003",.ok (some rightChoiceKey)])
      (.ok (some leftChoiceKey)) = .error "22003" := by
  exact ⟨rfl,rfl⟩

-- An abstract carrier may add fields if decoding recovers the full key.
example :
    compareReferenceChoices
      (mapChoiceCells (Prod.snd : Bool × RefKey → RefKey) (coalesceValue
        [mapChoiceCells (fun k => (true,k)) (.ok none),
         mapChoiceCells (fun k => (true,k)) (.ok (some rightChoiceKey))]))
      (.ok (some leftChoiceKey)) = .ok (some false) := by
  rfl

private def childLocalTableName := InternalKey.bound 70 "hidden"

private def projectedTableColumns : FieldRow (Unit × Nat) :=
  (selectColumnLayout (restoreSelectHeading [("table",())] [(childLocalTableName.render,())]
    [some "table"] false).2.1).toOption.getD []

private def childTableOccurrence (i : Nat) : List (Option LetTableValue) :=
  nestedTableLet [] i [] [.newTable TableImage.unit]

-- The SELECT consumer's alias observes the same input table payload.
-- Its internal producer label cannot be read from this heading.
example :
    selectTableGroupValues "table" projectedTableColumns [childTableOccurrence 4] =
      [some (.created 4 0,TableImage.unit)] ∧
    selectTableGroupValues childLocalTableName.render projectedTableColumns [childTableOccurrence 4] =
      [none] := by decide +kernel

-- An unexported spelling in the child does not mask the parent's
-- legal outer name. Without that outer frame the name is absent.
example :
    let child := (selectColumnLayout [("table",())]).toOption.getD []
    let parent := (selectColumnLayout [("letName",())]).toOption.getD []
    readSelectSource "letName" [child,parent]
      ([[4],[9]] : List (List Nat)) = some ((),9) ∧
    readSelectSource "letName" [child] ([[4]] : List (List Nat)) = none := by decide +kernel

-- A public NULL still masks the outer table of the same name.
example :
    let outer := (selectColumnLayout [("table",())]).toOption.getD []
    readSelectSource "table" [projectedTableColumns,outer] [[none],childTableOccurrence 4] =
      some ((),none) := by decide +kernel

example :
    let group := [childTableOccurrence 4,childTableOccurrence 9]
    let count := countDistinctLetTables (selectTableGroupValues "table" projectedTableColumns group)
    count = 2 ∧ selectWhere [count] (fun n => some (n == 2)) = [2] ∧
      selectWhere [count] (fun _ => none) = [] := by decide +kernel

example :
    let shared : Option LetTableValue := some (.published 4,TableImage.unit)
    countDistinctLetTables (selectTableGroupValues "table" projectedTableColumns [[shared],[none],[shared]]) = 1 ∧
    countDistinctLetTables (selectTableGroupValues "table" projectedTableColumns [[none],[none]]) = 0 := by decide +kernel

private def optionalInputPage : LinearInput :=
  ⟨⟨[("n","NODE")],[("l","NODE")]⟩,true,true⟩

private def markOptionalSiteNullable (ty : String) := "NULLABLE " ++ ty

private def newOptionalSite : TableHeader := [("m","NODE")]

-- Downward inheritance does not need an always-unary output symbol.
-- The inactive child payload cannot discard order or preference.
example :
    let child : DescriptorStep (Bool × Bool) := ⟨(.unset,(false,false)),(.unset,(false,false)),false⟩
    let input := (optionalInputPage.sites.sites,(optionalInputPage.ordered,optionalInputPage.preference))
    decideInput optionalInputPage.sites.sites .absent = .inheritGroup optionalInputPage.sites.sites ∧
    child.down input = input := by
  exact ⟨rfl,rfl⟩

example :
    let optional := optionalInputPage.next (.matchDelta (optionalLocalDelta markOptionalSiteNullable newOptionalSite))
    let sorted := optional.next .inputPage
    sorted.sites.record = [("n","NODE")] ∧
    sorted.sites.table = [("l","NODE"),("m","NULLABLE NODE")] ∧
    sorted.ordered := by
  decide +kernel

example :
    let optional := optionalInputPage.next (.matchDelta (optionalLocalDelta markOptionalSiteNullable newOptionalSite))
    let required := (optional.next .inputPage).next (.matchDelta newOptionalSite)
    required.sites.record = [("n","NODE")] ∧
    required.sites.table = [("l","NODE"),("m","NODE")] ∧
    required.ordered = false := by
  decide +kernel

example :
    decideInput optionalInputPage.sites.sites (.explicit .unset) = .specified .unset ∧
    decideInput optionalInputPage.sites.sites (.explicit ⟨some [],none⟩) =
      .specified ⟨some [],none⟩ := by
  exact ⟨rfl,rfl⟩

private def capturedCallNode : RefKey := ⟨1,.node,12,7⟩
private def foreignCallNode : RefKey := ⟨2,.node,12,7⟩
private def capturedCallEdge : RefKey := ⟨1,.edge,44,8⟩

example :
    let fixed : FixedMatchRow := [("n",some capturedCallNode)]
    let entry := callAliasedFixedRecord fixed (· == "x") "n" "x"
    entry.lookup "x" = some (some capturedCallNode) ∧
      selectWhere [some capturedCallNode,some foreignCallNode]
        (fun m => completeRefEquality m (entry.lookup "x").join) = [some capturedCallNode] := by
  decide +kernel

example :
    let fixed : FixedMatchRow := [("e",some capturedCallEdge)]
    let entry := callAliasedFixedRecord fixed (fun _ => true) "e" "x"
    let localMatch := amendFields entry [("r",some capturedCallEdge)]
    localMatch.lookup "x" = some (some capturedCallEdge) ∧
      completeRefEquality (localMatch.lookup "r").join (localMatch.lookup "x").join = some true := by
  decide +kernel

example :
    let input : WorkingTypes := ⟨[("n","NODE")],[]⟩
    let declaration := callAliasedFixedRecord input.record (fun _ => true) "n" "x"
    let child : WorkingTypes := ⟨declaration,[]⟩
    let boundary := child.composite [("k","INTEGER")]
    let entry := callAliasedFixedRecord [("n",some capturedCallNode)] (fun _ => true) "n" "x"
    boundary.sites.record = some [("n","NODE"),("x","NODE")] ∧
    boundary.sites.table = some [("k","INTEGER")] ∧
    (amendFields entry [("r",some foreignCallNode)]).lookup "x" = some (some capturedCallNode) := by
  decide +kernel

example :
    let fixed : FixedMatchRow := [("n",none)]
    let entry := callAliasedFixedRecord fixed (fun _ => true) "n" "x"
    entry.lookup "x" = some none ∧
    completeRefEquality (some capturedCallNode) ((amendFields entry []).lookup "x").join = none ∧
    selectWhere [some capturedCallNode] (fun m => completeRefEquality m (entry.lookup "x").join) = [] ∧
    forwardedAliasField fixed "missing" "x" = [] := by
  decide +kernel

private def finiteReferenceOrder (a b : KindReference kind) : Ordering :=
  (compare a.val.graph b.val.graph).then
    ((compare a.val.id b.val.id).then (compare a.val.incarnation b.val.incarnation))

private def extremaNodeA : KindReference .node := ⟨⟨1,.node,12,7⟩,rfl⟩
private def extremaNodeB : KindReference .node := ⟨⟨2,.node,12,7⟩,rfl⟩
private def extremaEdge : KindReference .edge := ⟨⟨1,.edge,44,8⟩,rfl⟩

example :
    referenceExtremum false (finiteReferenceOrder (kind := .node)) [] = none ∧
    referenceExtremum true (finiteReferenceOrder (kind := .node)) [none,none] = none := by
  exact ⟨rfl,rfl⟩

example :
    let rows := [some extremaNodeB,none,some extremaNodeA,some extremaNodeB,none]
    referenceExtremum false finiteReferenceOrder rows = some extremaNodeA ∧
    referenceExtremum true finiteReferenceOrder rows = some extremaNodeB ∧
    (referenceExtremum true finiteReferenceOrder rows).map (fun k => k.val.id) =
      (referenceExtremum false finiteReferenceOrder rows).map (fun k => k.val.id) := by
  decide +kernel

example :
    let rows := [none,some extremaEdge,none]
    referenceExtremum false finiteReferenceOrder rows = some extremaEdge ∧
    referenceExtremum true finiteReferenceOrder rows = some extremaEdge := by
  exact ⟨rfl,rfl⟩

example :
    finiteReferenceOrder extremaNodeA extremaNodeB = .lt ∧
    completeRefEquality (some extremaNodeA.val) (some extremaNodeB.val) = some false := by
  decide +kernel

example :
    let previous : KindReference .node := ⟨⟨1,.node,12,6⟩,rfl⟩
    referenceExtremum false finiteReferenceOrder [some extremaNodeA,some previous] = some previous ∧
    referenceExtremum true finiteReferenceOrder [some previous,some extremaNodeA,none] = some extremaNodeA := by
  decide +kernel

private def unionLeftNode : KindReference .node := ⟨⟨1,.node,12,7⟩,rfl⟩
private def unionRightNode : KindReference .node := ⟨⟨2,.node,12,7⟩,rfl⟩
private def unionEdge : KindReference .edge := ⟨⟨1,.edge,44,8⟩,rfl⟩

private def referenceUnionInput : WorkingTypes := ⟨[("fixed","INTEGER")],[]⟩

private def describeUnionReference (kind : RefKind) (_ : Nat) (nullable : Bool) :=
  kind.base.reference.declared ++ if nullable then " NULLABLE" else ""

example :
    let branches : List (ReferenceUnionArm .node) :=
      [.bareNull 1,.reference false [some unionLeftNode,some unionLeftNode],
       .bareNull 1,.reference false [some unionRightNode],.bareNull 1]
    referenceUnionAll referenceUnionInput "v" describeUnionReference 4 branches =
      some (⟨referenceUnionInput.record,[("v","NODE REFERENCE NULLABLE")]⟩,
        [none,some unionLeftNode.val,some unionLeftNode.val,none,some unionRightNode.val,none]) := by
  decide +kernel

-- The reference's declared type is available even when its branch
-- produces no rows. The preceding bare NULL still appears in the output.
example :
    referenceUnionAll referenceUnionInput "v" describeUnionReference 8
      ([.bareNull 1,.reference false []] : List (ReferenceUnionArm .edge)) =
      some (⟨referenceUnionInput.record,[("v","EDGE REFERENCE NULLABLE")]⟩,[none]) := by
  decide +kernel

example :
    referenceUnionDescriptor 8 [.reference false] = some (8,false) ∧
    referenceUnionDescriptor 8 [.reference false,.bareNull] = some (8,true) ∧
    referenceUnionDescriptor 8 [.bareNull,.bareNull] = none := by
  exact ⟨rfl,rfl,rfl⟩

example :
    referenceUnionAll referenceUnionInput "v" describeUnionReference 8
      [.reference true [none,some unionEdge],.bareNull 2,.reference false [some unionEdge]] =
      some (⟨referenceUnionInput.record,[("v","EDGE REFERENCE NULLABLE")]⟩,
        [none,some unionEdge.val,none,none,some unionEdge.val]) := by
  decide +kernel

private def outerCallCaseRef : RefKey := ⟨1,.node,12,7⟩
private def localCallCaseRef : RefKey := ⟨2,.node,12,7⟩
private def outerCallCaseRow : FixedMatchRow := [("x",some outerCallCaseRef)]
private def localCallCaseRow : FixedMatchRow := [("m",some localCallCaseRef)]

private def chooseCallCaseRef (cond : Option Bool) :=
  correlatedCallReferenceCase outerCallCaseRow localCallCaseRow (· == "x") "x" "m" cond

example :
    chooseCallCaseRef (some true) = some (some outerCallCaseRef) ∧
    chooseCallCaseRef (some false) = some (some localCallCaseRef) ∧
    chooseCallCaseRef none = some (some localCallCaseRef) := by
  decide +kernel

example :
    completeRefEquality (chooseCallCaseRef (some true)).join (some outerCallCaseRef) = some true ∧
    completeRefEquality (chooseCallCaseRef none).join (some outerCallCaseRef) = some false := by
  decide +kernel

example :
    let selected := correlatedCallReferenceCase [("x",none)] localCallCaseRow (· == "x") "x" "m" (some true)
    selected = some none ∧ completeRefEquality selected.join (some localCallCaseRef) = none := by
  decide +kernel

example :
    let selected := correlatedCallReferenceCase outerCallCaseRow [("m",none)] (· == "x") "x" "m" none
    selected = some none ∧ completeRefEquality selected.join (some outerCallCaseRef) = none := by
  decide +kernel

private def callCaseSnapshot : Snapshot := fun key =>
  if key.incarnation = 7 then some ⟨[],[],none⟩ else none

example :
    snapshotIncarnationUnique callCaseSnapshot ∧
      (callCaseSnapshot outerCallCaseRef).isSome ∧ (callCaseSnapshot localCallCaseRef).isSome := by
  refine ⟨?_,rfl,rfl⟩
  intro a b ha hb _ _ _
  have epoch (r : RefKey) (live : (callCaseSnapshot r).isSome) : r.incarnation = 7 := by
    unfold callCaseSnapshot at live
    split at live
    · assumption
    · contradiction
  exact (epoch a ha).trans (epoch b hb).symm

private def callColumnNode : RefKey := ⟨1,.node,12,7⟩
private def callColumnEdge : RefKey := ⟨2,.edge,44,8⟩
private def callColumnFixed : FieldRow (CallColumnValue Nat) :=
  [("a",some 12,some callColumnNode),("b",some 44,some callColumnEdge),
   ("empty_value",none,none),("scalar",some 3,none)]

private def callColumnScope (names : List String) : CallScope :=
  ⟨some names,[],[.query]⟩

example :
    let first := callScopedColumns (callColumnScope ["empty_value","a","b"]) callColumnFixed []
    let second := callScopedColumns (callColumnScope ["b","a","empty_value"]) callColumnFixed []
    first = second ∧ first.lookup "empty_value" = some (none,none) ∧
      first.lookup "reference_payload" = none := by
  decide +kernel

example :
    let transfer : FieldTransfer := ⟨[("b","edge_out"),("empty_value","optional_out"),("a","node_out")]⟩
    let imported := callScopedColumns (callColumnScope ["empty_value","a","b"]) callColumnFixed []
    (projectCallColumns transfer imported).map CallColumnLanes.pack =
      some ⟨["edge_out","optional_out","node_out"],[some 44,none,some 12],
        [some callColumnEdge,none,some callColumnNode]⟩ := by
  decide +kernel

example :
    let first := (callColumnScope ["a","b"],[("b",some 2,some callColumnEdge)])
    let second := (callColumnScope ["a","scalar"],[("scalar",none,none)])
    [first,second].map (fun call => (callScopedColumns call.1 callColumnFixed call.2).lookup "a") =
      [some (some 12,some callColumnNode),some (some 12,some callColumnNode)] := by
  decide +kernel

example :
    let physical : CallColumnLanes Nat :=
      ⟨["optional_out","scalar_out"],[none,some 3],[none,none]⟩
    physical.unpack = [("optional_out",none,none),("scalar_out",some 3,none)] ∧
    physical.publicView = [("optional_out",none),("scalar_out",some 3)] ∧
    CallColumnLanes.pack physical.unpack = physical := by
  exact ⟨rfl,rfl,rfl⟩

private def aggregateReferenceSnapshot : Snapshot := fun k =>
  if k.incarnation = 7 then some ⟨[],[],none⟩ else none

private def aggregateLow : LocalLiveReference aggregateReferenceSnapshot 1 .node :=
  ⟨⟨⟨1,.node,1,7⟩,rfl⟩,rfl,rfl⟩

private def aggregateHigh : LocalLiveReference aggregateReferenceSnapshot 1 .node :=
  ⟨⟨⟨1,.node,9,7⟩,rfl⟩,rfl,rfl⟩

private def aggregateReferenceCompare (a b : KindReference .node) : Ordering :=
  compare a.val.id b.val.id

example :
    (referenceExtremum false aggregateReferenceCompare
       [some aggregateHigh.val,none,some aggregateLow.val,some aggregateHigh.val]).map Subtype.val =
      some aggregateLow.val.val ∧
    localIdExtremum false [some aggregateHigh.localId,none,some aggregateLow.localId,some aggregateHigh.localId] =
      some aggregateLow.localId := by decide +kernel

example :
    (referenceExtremum true aggregateReferenceCompare
       [none,some aggregateLow.val,some aggregateHigh.val,some aggregateLow.val]).map Subtype.val =
      some aggregateHigh.val.val ∧
    localIdExtremum true [none,some aggregateLow.localId,some aggregateHigh.localId,some aggregateLow.localId] =
      some aggregateHigh.localId := by decide +kernel

example :
    referenceExtremumReport true [none,some aggregateHigh,none]
      (localIdExtremum false [none,some aggregateHigh.localId,none]) =
        (some aggregateHigh.localId,[.nullEliminated,.nullEliminated]) ∧
    referenceExtremumReport false [none,some aggregateHigh,none]
      ((referenceExtremum false aggregateReferenceCompare [none,some aggregateHigh.val,none]).map Subtype.val) =
        (some aggregateHigh.val.val,[]) := by
  constructor <;> rfl

example :
    referenceExtremumReport true ([] : List (Option Id)) (localIdExtremum true []) = (none,[]) ∧
    referenceExtremumReport true ([none] : List (Option Id)) (localIdExtremum true [none]) =
      (none,[.nullEliminated]) ∧
    referenceExtremumReport false ([none] : List (Option Id))
      ((referenceExtremum true aggregateReferenceCompare [none]).map Subtype.val) = (none,[]) := by
  exact ⟨rfl,rfl,rfl⟩

example :
    octetBigEndianValue [0,255] = 255 ∧ octetBigEndianValue [1,0] = 256 ∧
      octetCompare [0,255] [1,0] = .lt ∧ octetCompare [1,0] [0,255] = .gt := by decide +kernel

example :
    octetBigEndianValue [0,0,0,0,0,0,0,0] = 0 ∧
    octetBigEndianValue [127,255,255,255,255,255,255,255] = 9223372036854775807 ∧
    octetBigEndianValue [128,0,0,0,0,0,0,0] = 9223372036854775808 ∧
    octetCompare [127,255,255,255,255,255,255,255] [128,0,0,0,0,0,0,0] = .lt := by decide +kernel

example : octetCompare ([1,3] ++ [0,255] ++ [255]) ([1,3] ++ [1,0] ++ [0]) = .lt ∧
    octetCompare ([1,3] ++ [1,0] ++ [7]) ([1,3] ++ [1,0] ++ [7]) = .eq := by decide +kernel

example : octetCompare [1] [0,2] = .gt ∧ compare (octetBigEndianValue [1]) (octetBigEndianValue [0,2]) = .lt :=
  by decide +kernel

example :
    octetCompare ([1,3] ++ [1,0] ++ [7]) ([1,3] ++ [1,0] ++ [8]) = .lt ∧
      compare (octetBigEndianValue [1,0]) (octetBigEndianValue [1,0]) = .eq := by decide +kernel

example : referenceBytesBefore [1,3,0,255] [1,3,1,0] 4 :=
  (reference_bytes_before_iff_first_difference _ _ _ rfl).mpr ⟨[1,3],0,1,[255],[0],rfl,rfl,by decide⟩

example : octetCompare [1,3,1,0] [1,3,0,255] = .gt :=
  (octet_compare_reference_bytes_contract [1,3,1,0] [1,3,0,255] 4 rfl rfl).2.2.mpr
    ((reference_bytes_before_iff_first_difference [1,3,0,255] [1,3,1,0] 4 rfl).mpr ⟨[1,3],0,1,[255],[0],rfl,rfl,by decide⟩)

example : ¬referenceBytesBefore [1,3,0,255] [1,3,1,0] 2 := by
  rintro ⟨i,inside,a,b,left,right,less,_⟩
  have index : i = 0 ∨ i = 1 := by omega
  rcases index with rfl | rfl <;> simp_all

example : referencePrefixEqual [0,255] [0,255] 2 ∧ ¬referenceBytesBefore [0,255] [0,255] 2 := by
  have sign := octet_compare_reference_bytes_contract [0,255] [0,255] 2 rfl rfl
  exact ⟨sign.1.mp rfl,fun before => by cases sign.2.1.mpr before⟩

example : ¬referenceBytesBefore [] [] 0 := by
  rintro ⟨i,inside,_⟩
  omega

private def referenceWriteSample : ReferenceWriteFields :=
  ⟨.node,0x0102030405060708,0x090a0b0c,0x0d0e0f10,0x1112131415161718,
    [0xf0,0xf1,0xf2,0xf3,0xf4,0xf5,0xf6,0xf7,0xf8,0xf9,0xfa,0xfb,0xfc,0xfd,0xfe,0xff]⟩

private def referenceWriteSampleBytes : List UInt8 :=
  [0x17,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,
    0xf0,0xf1,0xf2,0xf3,0xf4,0xf5,0xf6,0xf7,0xf8,0xf9,0xfa,0xfb,0xfc,0xfd,0xfe,0xff]

example : referenceWriteContract referenceWriteSample referenceWriteSampleBytes := by
  refine ⟨rfl,rfl,rfl,rfl,rfl,rfl,rfl,?_⟩
  intro i inside
  have tail :=
    (reference_prefix_equal_iff_take (referenceWriteSampleBytes.drop 25) referenceWriteSample.incarnation 16).mpr rfl
  simpa only [List.getElem?_drop] using tail i inside

example : referenceWriteFrame referenceWriteSample = referenceWriteSampleBytes := by decide +kernel

example :
    (referenceWriteFrame {referenceWriteSample with kind := .edge}).head? = some 0x18 ∧
      (referenceWriteFrame {referenceWriteSample with kind := .edge}).length = 41 := by decide +kernel

example :
    octetCompare referenceWriteSampleBytes
      ([0x17,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,25] ++
        List.replicate 16 0) = .lt := by decide +kernel

example :
    [255,255,255,255,255,255,255,255] = floatWireBytes 18446744073709551615 :=
  octet_big_endian_write_double_word _ _ rfl rfl

private def bindingPositionCompare (a b : String) : Ordering :=
  if a = b then .eq else if a < b then .lt else .gt

private def bindingPositionProducer : FieldRow Nat := [("z",2),("a",7),("m",11)]

private def bindingPositionLayout : FieldRow (Nat × Nat) :=
  [("a",7,2),("m",11,3),("z",2,1)]

private def reorderedBindingPositionLayout : FieldRow (Nat × Nat) :=
  [("a",7,1),("m",11,3),("z",2,2)]

#guard (selectColumnLayout bindingPositionProducer).toOption == some bindingPositionLayout
#guard (selectColumnLayout [("a",7),("z",2),("m",11)]).toOption == some reorderedBindingPositionLayout

example :
    bindingColumnIndex bindingPositionLayout bindingPositionCompare "a" = some 0 ∧
    bindingColumnIndex bindingPositionLayout bindingPositionCompare "z" = some 2 ∧
    fetchBindingColumn bindingPositionLayout bindingPositionCompare "a" = some (7,2) ∧
    fetchBindingColumn bindingPositionLayout bindingPositionCompare "z" = some (2,1) :=
  by decide +kernel

example :
    fetchBindingColumn reorderedBindingPositionLayout bindingPositionCompare "z" = some (2,2) ∧
    fetchBindingColumn bindingPositionLayout bindingPositionCompare "z" = some (2,1) :=
  by decide +kernel

example :
    yieldBindingColumns ⟨[("m","first"),("z","repeat"),("a","last"),("z","again")]⟩
      bindingPositionLayout bindingPositionCompare =
        some [("first",11,3),("repeat",2,1),("last",7,2),("again",2,1)] := by decide +kernel

example :
    bindingColumnIndex bindingPositionLayout bindingPositionCompare "b" = none ∧
    bindingColumnIndex ([] : FieldRow Nat) bindingPositionCompare "a" = none ∧
    yieldBindingColumns ⟨[("missing","value")]⟩ bindingPositionLayout
      bindingPositionCompare = none := by decide +kernel

example :
    selectColumnLayout ([("z",1),("a",2),("z",3)] : FieldRow Nat) = .error "42000" := by
  apply (select_layout_duplicate _).mpr
  decide +kernel

private def bindingSignLayout : FieldRow Nat := [("a",2),("m",5),("z",8)]

private def bindingSignHostCompare (a b : String) : Int :=
  if a = b then 0 else if a < b then -17 else 23

private def bindingSignComparator : {cmp : String → String → Ordering // BindingNameOrder cmp} :=
  ⟨fun a b => compare (bindingSignHostCompare a b) 0, by
    intro a b
    by_cases same : a = b
    · subst a
      simp [bindingSignHostCompare] <;> grind
    · by_cases less : a < b <;> simp [bindingSignHostCompare, same, less] <;> decide +kernel⟩

private def bindingSignCompare (a b : String) : Ordering :=
  bindingSignComparator.val a b

private def orderedBindingSignLayout : {xs : FieldRow Nat // FieldOrdered xs} :=
  ⟨bindingSignLayout,by unfold FieldOrdered bindingSignLayout; decide +kernel⟩

example : BindingColumnOrderedSigns bindingSignLayout bindingSignCompare "m" 1 :=
  binding_column_ordered_present bindingSignLayout orderedBindingSignLayout.property bindingSignCompare bindingSignComparator.property "m" 1 5 rfl

example :
    bindingColumnSignedPosition (bindingColumnIndex bindingSignLayout bindingSignCompare "b") = -1 ∧
    bindingSignHostCompare "b" "a" = 23 ∧ bindingSignHostCompare "b" "m" = -17 := by decide +kernel

example : BindingColumnOrderedSigns ([] : FieldRow Nat) bindingSignCompare "m" (-1) :=
  binding_column_ordered_search [] (by simp [FieldOrdered]) bindingSignCompare bindingSignComparator.property "m"

example :
    bindingColumnSignedPosition (bindingColumnIndex bindingSignLayout bindingSignCompare "a") = 0 ∧
    bindingColumnSignedPosition (bindingColumnIndex bindingSignLayout bindingSignCompare "z") = 2 :=
  by decide +kernel

example : 0 < bindingSignHostCompare "m" "a" ∧ bindingSignHostCompare "m" "z" < 0 := by
  have signs := binding_column_ordered_host_signs bindingSignLayout orderedBindingSignLayout.property
    bindingSignHostCompare bindingSignComparator.property "m"
  exact ⟨(signs.2.2 0 (by decide)).2.2 (by decide +kernel),
    (signs.2.2 2 (by decide)).2.1 (by decide +kernel) (by decide +kernel)⟩

private def callHeadingTestNullable (name : String) := name ++ "?"

example :
    callWorkingFields false callHeadingTestNullable [("z","BOOL")] [("a","LIST")] =
      [("z","BOOL"),("a","LIST")] := rfl

example :
    callWorkingFields true nullableSelection [("z",.scalar .boolType)] [("a",.list (some 2) (.scalar .boolType))] =
      [("z",.scalar .boolType),("a",.nullable (.list (some 2) (.scalar .boolType)))] := rfl

example :
    callWorkingFields true nullableSelection [("z",.nullable (.scalar .boolType))]
      [("a",.nullable (.scalar .boolType))] =
      [("z",.nullable (.scalar .boolType)),("a",.nullable (.scalar .boolType))] := rfl

private def callHeadingTestSnapshot : Snapshot := fun _ => none

example :
    Admits callHeadingTestSnapshot
      (.record [("z",.scalar .boolType),("a",.null)])
      (callMaterialRow true [("z",.scalar .boolType)] [("a",.list (some 2) (.scalar .boolType))]).declared := by
  have parent : Admits callHeadingTestSnapshot (.record [("z",.scalar .boolType)])
      (.record [("z",.scalar .boolType)]) := by
    refine .record (by decide +kernel) (.refl _) ?_
    intro k v t occurs declared
    have value : v = .scalar .boolType := congrArg Prod.snd (List.mem_singleton.mp occurs)
    have column : t = .scalar .boolType := congrArg Prod.snd (List.mem_singleton.mp declared)
    rw [value, column]
    exact .scalar (by decide) (by decide) rfl
  exact call_optional_missing_material_row (child := [("a",.list (some 2) (.scalar .boolType))])
    parent (by decide +kernel) (by intro name member; simp_all)

example :
    Admits callHeadingTestSnapshot (.record [("a",.list [])])
      (callMaterialRow true [] [("a",.list (some 2) (.scalar .boolType))]).declared := by
  have unit : Admits callHeadingTestSnapshot (.record []) (.record []) :=
    .record (by decide) (.refl _) (by simp)
  have child : Admits callHeadingTestSnapshot (.record [("a",.list [])])
      (.record [("a",.list (some 2) (.scalar .boolType))]) := by
    refine .record (by decide +kernel) (.refl _) ?_
    intro k v t occurs declared
    have value : v = .list [] := congrArg Prod.snd (List.mem_singleton.mp occurs)
    have column : t = .list (some 2) (.scalar .boolType) := congrArg Prod.snd (List.mem_singleton.mp declared)
    rw [value, column]
    exact .list (by simp) (by simp)
  exact call_matched_material_row true unit child (by simp)

example :
    ¬Admits callHeadingTestSnapshot .null
      (callMaterialRow true [] [("a",.list (some 2) (.scalar .boolType))]).declared :=
  (call_material_heading callHeadingTestSnapshot true [] [("a",.list (some 2) (.scalar .boolType))]).2.2

#guard (match callWorkingHeading ["hidden"] true callHeadingTestNullable
    [("z","BOOL")] [("a","LIST")] [[("z",some 1),("a",none)]] with
  | some image =>
      image.effective == ["z","a"] && image.data.header == [("a","LIST?"),("z","BOOL")] &&
        !image.ordered
  | none => false)

#guard (callWorkingHeading ["hidden"] true callHeadingTestNullable
    [("z","BOOL")] [("hidden","LIST")] []).isNone

#guard (callWorkingHeading [] false callHeadingTestNullable
    [("z","BOOL")] [("z","LIST")] []).isNone

private def referenceEqualityTable : TableImage :=
  {data := ⟨[("n","INT64")],[[("n",some 1)]]⟩}

private def otherReferenceEqualityTable : TableImage :=
  {data := ⟨[("name","INT64"),("other","INT64")],[[("name",some 1),("other",some 2)]]⟩}

private def firstTableReference : LetTableValue := (.published 0,referenceEqualityTable)
private def sameImageOtherReference : LetTableValue := (.published 1,referenceEqualityTable)
private def differentHeadingReference : LetTableValue := (.published 2,otherReferenceEqualityTable)

example :
    let forwarded := nestedTableLet [referenceEqualityTable] 0 [] [.argument 0,.earlier 0]
    tableReferenceEquality forwarded[0]?.join forwarded[1]?.join = some true := by decide +kernel

example : tableReferenceEquality (some firstTableReference) (some sameImageOtherReference) = some false :=
  by decide +kernel

example : tableReferenceEquality (some firstTableReference) (some differentHeadingReference) = some false :=
  by decide +kernel

example : tableReferenceEquality none (some firstTableReference) = none ∧
    tableReferenceEquality (some firstTableReference) none = none ∧ tableReferenceEquality none none = none :=
  by decide +kernel

private def tableReferenceArms : List (List (Option LetTableValue) × ChoiceArm Nat Nat) :=
  [([none],.expression 0 (.error "unreached")),
   ([some sameImageOtherReference],.expression 0 (.error "unreached")),
   ([some differentHeadingReference],.expression 0 (.error "unreached")),
   ([some firstTableReference],.expression 0 (.ok (some 7))),
   ([some firstTableReference],.expression 0 (.ok (some 9)))]

example : simpleTableReferenceChoice (some firstTableReference) tableReferenceArms
    (some (.expression 0 (.ok (some 0)))) Except.ok = .ok (some 7) := by rfl

example : simpleTableReferenceChoice none tableReferenceArms
    (some (.expression 0 (.ok (some 0)))) Except.ok = .ok (some 0) := by rfl

private def aliasProbeNode : ConstructedType :=
  .ref ⟨.node,["N"],none,none⟩

private def aliasProbeEdge : ConstructedType :=
  .ref ⟨.edge,["E"],none,some ⟨true,⟨["N"],none⟩,⟨["N"],none⟩⟩⟩

private def aliasProbeEvaluation : FieldRow ConstructedType :=
  [("e",aliasProbeEdge),("m",aliasProbeNode),("n",aliasProbeNode)]

private def aliasProbeItems : FieldTransfer :=
  ⟨[("n","z_node"),("e","a_edge")]⟩

private def aliasProbePublished : FieldRow ConstructedType :=
  [("z_node",aliasProbeNode),("a_edge",aliasProbeEdge)]

-- The declared columns exist before any row runs. Canonical names sort
-- the edge first, while the query writes the node at ordinal one.
example :
    let fields := aliasProbePublished
    let layout := bindingNormal (selectColumnPositions fields)
    fields[0]? = some ("z_node",aliasProbeNode) ∧
      fields[1]? = some ("a_edge",aliasProbeEdge) ∧
      (tableNF false fields).2.lookup "z_node" = some aliasProbeNode ∧
      (tableNF false fields).2.lookup "a_edge" = some aliasProbeEdge ∧
      fetchNamedForColumn layout "z_node" = some (aliasProbeNode,1) ∧
      fetchNamedForColumn layout "a_edge" = some (aliasProbeEdge,2) := by
  intro fields layout
  have accepted : selectColumnLayout fields = .ok layout :=
    (select_layout_success fields layout).mpr ⟨by decide,rfl⟩
  have node := return_alias_declared_type aliasProbeEvaluation aliasProbeItems fields
    rfl (by decide) 0 "n" "z_node" aliasProbeNode rfl rfl
  have edge := return_alias_declared_type aliasProbeEvaluation aliasProbeItems fields
    rfl (by decide) 1 "e" "a_edge" aliasProbeEdge rfl rfl
  exact ⟨node.1,edge.1,node.2.1,edge.2.1,
    node.2.2 layout _ accepted binding_utf8_name_order,
    edge.2.2 layout _ accepted binding_utf8_name_order⟩

private def observedBoolean := closedType .boolean
private def observedList := closedType (.list false (some 3) 1)
private def observedRecord := closedType (.record [("value",1)])
private def observedTable := closedType (.table 4)
private def observedNode := closedType (.node ["Required"] 4)
private def observedEdge := closedType (.edge ⟨["Required"],4,⟨false,8,8⟩⟩)
private def observedUnion := closedType (.union [2,4,6,8,10])
private def observedNestedList := closedType (.list false none 13)

private def observedRegistry : Descriptors :=
  [observedBoolean,retag observedBoolean 0 true,
   observedList,retag observedList 2 true,
   observedRecord,retag observedRecord 4 true,
   observedTable,retag observedTable 6 true,
   observedNode,retag observedNode 8 true,
   observedEdge,retag observedEdge 10 true,
   observedUnion,retag observedUnion 12 true,
   observedNestedList,retag observedNestedList 14 true]

private def observedLeaf (i : Nat) : VariantTree OrderType :=
  let d := descriptorAt observedRegistry i
  .node (materialMember d) d.material.isSome false [] []

private def observedChild (i : Nat) : VariantTree OrderType :=
  variantTreeOf observedRegistry observedLeaf (descriptorAt observedRegistry i)

example : nullableVariantId observedRegistry 13 true = some 13 ∧
    nullableVariantId observedRegistry 13 false = some 12 := by decide +kernel

example : (variantTreeOf observedRegistry observedChild (descriptorAt observedRegistry 13)).memberTypes.map
    VariantTree.bit = [true,true,true,true,true] := by decide +kernel

example : (variantTreeOf observedRegistry observedChild (descriptorAt observedRegistry 13)).memberTypes.map
    (fun member => member.retainedTypes.map VariantTree.bit) =
       [[true],[true],[false],[false],[false,false,false]] := by decide +kernel

example :
    variantTreeOf observedRegistry observedChild (descriptorAt observedRegistry 13) =
      (variantTreeOf observedRegistry observedChild observedUnion).change true :=
  (nullable_variant_id_tree observedRegistry observedChild 12 13 observedUnion
    (descriptorAt observedRegistry 13) true rfl (by decide +kernel) rfl).1

example :
    (variantTreeOf observedRegistry observedChild (descriptorAt observedRegistry 15)).retainedTypes =
      (variantTreeOf observedRegistry observedChild observedNestedList).retainedTypes :=
  (nullable_variant_id_tree observedRegistry observedChild 14 15 observedNestedList
    (descriptorAt observedRegistry 15) true rfl (by decide +kernel) rfl).2

example : ((variantTreeOf observedRegistry observedChild (descriptorAt observedRegistry 15)).retainedTypes.map
    (fun child => child.memberTypes.map VariantTree.bit)) = [[true,true,true,true,true]] := by decide +kernel

example :
    ((variantTreeOf observedRegistry observedChild observedUnion).change true).memberTypes[1]? =
      some (staticVariantTreeOf observedChild (retag observedRecord 4 true)) :=
  nullable_variant_union_slot_observed observedRegistry observedChild observedUnion 12 true
    [2,4,6,8,10] 1 rfl rfl

private def tableCarrierFirst : RowFields := [("value",some 1)]
private def tableCarrierSecond : RowFields := [("value",some 2)]

private def tableCarrierFixture : List (TableCarrierEntry Nat) :=
  tableRowCarrier [tableCarrierSecond,tableCarrierFirst,tableCarrierSecond] 7 (.published 0)

example :
    tableCarrierRows tableCarrierFixture = some [tableCarrierSecond,tableCarrierFirst,tableCarrierSecond] ∧
    (tableCarrierRowSlots tableCarrierFixture)[2]? = some (.row tableCarrierSecond,3) ∧
    (tableCarrierRowSlots tableCarrierFixture)[3]? = none := by decide +kernel

example :
    tableCarrierTypeCheck (fun _ => none) (tableRowCarrier [] (7 : Nat) (.published 0)) = true ∧
      tableCarrierTypeCheck (fun _ => some true) ([] : List (TableCarrierEntry Nat)) = false := by decide +kernel

example :
    tableCarrierTypeCheck (fun _ => some false) tableCarrierFixture = false ∧
    tableCarrierTypeCheck (fun _ => none) tableCarrierFixture = false ∧
    tableCarrierTypeCheck (fun _ => some true) tableCarrierFixture = true := by decide +kernel

example :
    tableCarrierTypeCheck (fun _ => some true)
      ([.marker 7,.row tableCarrierFirst,.marker 7,.identity (.published 0)] : List (TableCarrierEntry Nat)) =
        false := by decide +kernel

private def carrierReferenceFirst : LetTableValue :=
  (.published 0,{data := ⟨[("value","INT64")],[tableCarrierSecond,tableCarrierFirst,tableCarrierSecond]⟩})

private def carrierReferenceOtherImage : LetTableValue :=
  (.published 0,{data := ⟨[("different","INT64")],[[("different",some 2)],[("different",some 1)]]⟩})

example :
    tableCarrierReferenceEquality (some (encodeTableRowReference 7 carrierReferenceFirst))
      (some (encodeTableRowReference 7 carrierReferenceOtherImage)) = some true := by decide +kernel

example :
    tableCarrierReferenceEquality (some (encodeTableRowReference 7 carrierReferenceFirst))
      (some (encodeTableRowReference 7 (.published 1,carrierReferenceFirst.2))) = some false := by decide +kernel

example :
    tableCarrierReferenceEquality (some tableCarrierFixture) none = none ∧
      tableCarrierReferenceEquality none (some tableCarrierFixture) = none := by decide +kernel

private def forFirst : RowFields := [("value",some 1)]
private def forSecond : RowFields := [("value",some 2)]
private def forOuter : ExecutionFrame :=
  ⟨[("outer",some 9)],.unit,.ok .omitted⟩
private def forProjection : ReturnPlan := ⟨[ReturnPlan.variable "outer" "INT64"],false⟩
private def forTable : LetTableValue :=
  (.published 0,{data := ⟨[("value","INT64")],[forSecond,forFirst,forSecond]⟩, ordered := true})
private def forEmptyTable : LetTableValue :=
  (.published 1,{data := ⟨[("value","INT64")],[]⟩})

example :
    tableForCarrier (encodeTableRowReference (7 : Nat) forTable) =
      some [(forSecond,1),(forFirst,2),(forSecond,3)] := by decide +kernel

example :
    tableForCarrier (encodeTableRowReference (7 : Nat) forEmptyTable) = some [] := by decide +kernel

example :
    tableForCarrier ([.row forFirst,.marker 7] : List (TableCarrierEntry Nat)) = none := by decide +kernel

example :
    tableForCarrier
      (tableRowCarrier (forTable.2.traverse true [forFirst,forSecond,forSecond]) (7 : Nat) forTable.1) =
        some [(forFirst,1),(forSecond,2),(forSecond,3)] := by decide +kernel

example :
    let forwarded := nestedTableLet [forTable.2] 0 [] [.argument 0,.earlier 0]
    let each := forwarded[1]?.join.bind (tableForAfterNext (7 : Nat) forProjection forOuter)
    each.map (fun (frame,visits) => (frame.record,frame.table.header,visits)) =
      some ([("outer",some 9)],[("value","INT64")],[(forSecond,1),(forFirst,2),(forSecond,3)]) := rfl

example :
    (tableForAfterNext (7 : Nat) forProjection forOuter forEmptyTable).map
      (fun (frame,visits) => (frame.record,frame.table.header,visits)) =
        some ([("outer",some 9)],[("value","INT64")],[]) := rfl

private def offsetFirst : RowFields := [("key",some 1)]
private def offsetLast : RowFields := [("key",some 2)]
private def offsetNonempty : LetTableValue :=
  (.published 0,{data := ⟨[("key","INT64")],[offsetLast,offsetFirst,offsetLast]⟩})
private def offsetEmpty : LetTableValue :=
  (.published 1,{data := ⟨[("key","INT64")],[]⟩})
private def offsetParents : List (RowFields × Option LetTableValue) :=
  [([("outer",some 7)],some offsetNonempty),([("outer",none)],none),
    ([("outer",some 9)],some offsetEmpty),([("outer",some 7)],some offsetNonempty)]

example :
    tableForEntries (0 : Nat) true (some offsetNonempty) =
      [(offsetLast,0),(offsetFirst,1),(offsetLast,2)] := by decide +kernel

example :
    tableForEntries (0 : Nat) false (some offsetNonempty) =
      [(offsetLast,1),(offsetFirst,2),(offsetLast,3)] := by decide +kernel

example :
    tableForJoin (0 : Nat) false
      [([("outer",none)],none),([("outer",some 9)],some offsetEmpty)] = [] := rfl

example :
    tableForJoin (0 : Nat) true offsetParents =
      [⟨1,[("outer",some 7)],offsetLast,0⟩,⟨1,[("outer",some 7)],offsetFirst,1⟩,
        ⟨1,[("outer",some 7)],offsetLast,2⟩,⟨4,[("outer",some 7)],offsetLast,0⟩,
        ⟨4,[("outer",some 7)],offsetFirst,1⟩,⟨4,[("outer",some 7)],offsetLast,2⟩] := rfl

example :
    (tableForJoin (0 : Nat) false
      [([("outer",some 7)],some offsetNonempty),([("outer",some 10)],some offsetNonempty)]).map
      (fun visit => (visit.outer,visit.position)) =
      [([("outer",some 7)],1),([("outer",some 7)],2),([("outer",some 7)],3),
        ([("outer",some 10)],1),([("outer",some 10)],2),([("outer",some 10)],3)] := rfl

private def directForEven : RowFields := [("z",some 4)]
private def directForOdd : RowFields := [("z",some 2)]

private def directForExample (input : WorkTable) (occurrence : α × Nat) : LetTableValue :=
  let rows := if input.rows.isEmpty then [] else [directForEven,directForOdd,directForEven]
  (.published occurrence.2,{data := ⟨[("z","INT64")],rows⟩})

example :
    let result := runDirectTableFor (0 : Nat) false WorkTable.unit.rows directForExample
    result.1.map Prod.fst = [([],1)] ∧
      result.2.map (fun visit => (visit.row,visit.position)) =
        [(directForEven,1),(directForOdd,2),(directForEven,3)] :=
  ⟨rfl,rfl⟩

example :
    runDirectTableFor (0 : Nat) false ([] : List Nat) directForExample = ([],[]) :=
  rfl

example :
    let result := runDirectTableFor (0 : Nat) true [7,7] directForExample
    result.1.map Prod.fst = [(7,1),(7,2)] ∧ result.2.length = 6 :=
  ⟨rfl,rfl⟩

example :
    let page : RankPage (TableForJoinedRow Nat) := {offset := 2,limit := some 2}
    let result := pageDirectTableFor page (0 : Nat) true [7,7] directForExample
    result.1.map Prod.fst = [(7,1),(7,2)] ∧
      result.2.map (fun row => (row.parentOrdinal,row.position)) = [(1,2),(2,0)] :=
  ⟨rfl,rfl⟩

example :
    let page : RankPage (TableForJoinedRow Nat) := {limit := some 0}
    let result := pageDirectTableFor page (0 : Nat) false [7,7] directForExample
    result.1.length = 2 ∧ result.2 = [] :=
  ⟨rfl,rfl⟩

private def forNamedPublic : FieldRow String :=
  [("中","TABLE"),("key","INT64"),("a","BOOL")]
private def forNamedSuffix : FieldRow String :=
  [("match_payload","NODE"),("match_edge","EDGE")]
private def forNamedPhysical : FieldRow String := forNamedPublic ++ forNamedSuffix

private def forNamedCache : FieldRow (String × Nat) :=
  [("a","BOOL",3),("key","INT64",2),("中","TABLE",1)]

example :
    publicInputColumns forNamedPhysical forNamedSuffix.length = forNamedPublic := rfl

example :
    let name := "中"
    bindingColumnIndex forNamedCache
      (fun a b => compare (BindingOctets.encodedName a) (BindingOctets.encodedName b)) name = some 2 ∧
      fetchNamedForColumn forNamedCache name = some ("TABLE",1) :=
  ⟨rfl,rfl⟩

example :
    let physical : List Nat := [40,21,33,78,93]
    (fetchNamedForColumn forNamedCache "a").bind (fun found => physical[found.2-1]?) = some 33 ∧
      (fetchNamedForColumn forNamedCache "a").bind
        (fun found => (physical.take forNamedPublic.length)[found.2-1]?) = some 33 :=
  ⟨rfl,rfl⟩

private def tableClockLocal : ClockValue := ⟨some 2,45296000000,some 330⟩
private def tableClockUtc : ClockValue := ⟨some 2,25496000000,some 0⟩
private def tableClockLater : ClockValue := ⟨some 2,25497000000,some 0⟩
private def tableClockTime : ClockValue := ⟨none,45296000000,some 330⟩

private def tableClockLayout : FieldRow ((TemporalShape × Bool) × Nat) :=
  [("t",((.time true,false),2)),("z",((.datetime true,true),1))]

private def tableClockDecode : TemporalShape → String → Option ClockValue
  | .datetime true, "2025-04-02T12:34:56+05:30" => some tableClockLocal
  | .time true, "12:34:56+05:30" => some tableClockTime
  | _,_ => none

private def tableClockPayload : List (Option String) :=
  [some "2025-04-02T12:34:56+05:30",some "12:34:56+05:30"]

example :
    readTableClockField tableClockDecode "z" tableClockLayout tableClockPayload =
      some ((.datetime true,true),some tableClockLocal) ∧
    readTableClockField tableClockDecode "t" tableClockLayout tableClockPayload =
      some ((.time true,false),some tableClockTime) := ⟨rfl,rfl⟩

example :
    let field := readTableClockField tableClockDecode "z" tableClockLayout tableClockPayload
    field.bind (fun cell => cell.2.map ClockValue.zone) = some (some 330) ∧
      field.bind (fun cell => tableDatetimeOrder cell.2 (some tableClockUtc)) = some .eq ∧
      field.bind (fun cell => tableDatetimeOrder cell.2 (some tableClockLater)) = some .lt := ⟨rfl,rfl,rfl⟩

example :
    let left := Observed.zoned true tableClockLocal.utc (tableClockLocal.zone.getD 0)
    let right := Observed.zoned true tableClockUtc.utc (tableClockUtc.zone.getD 0)
    (Observed.compare left right).equal = some true ∧ (Observed.compare left right).identical = false :=
  ⟨rfl,rfl⟩

example :
    tableDatetimeOrder (some ⟨some 2,0,some 330⟩) (some ⟨some 1,66600000000,some 0⟩) = some .eq := rfl

example :
    let field := readTableClockField tableClockDecode "z" tableClockLayout [none,tableClockPayload[1]]
    field = some ((.datetime true,true),none) ∧
      field.bind (fun cell => tableDatetimeOrder cell.2 (some tableClockUtc)) = none := ⟨rfl,rfl⟩

private def compositeClockEast : ClockValue := ⟨some 2,45296000000,some 330⟩
private def compositeClockUtc : ClockValue := ⟨some 2,25496000000,some 0⟩
private def compositeClockNext : ClockValue := ⟨some 2,25497000000,some 0⟩

private def compositeClockSame : AlignedCompositeEquality :=
  .record [("history",.list [.record [("stamp",.datetime (some compositeClockEast) (some compositeClockUtc))]])]

example :
    compareAlignedComposite compositeClockSame = (compositeClockSame,some true) := by
  simp [compareAlignedComposite,compositeClockSame,AlignedCompositeEquality.report,
    Compared.combine,Compared.nullable,Compared.regular,compositeClockEast,compositeClockUtc,ClockValue.utc]

example :
    let value := AlignedCompositeEquality.list
      [.record [("absent",.datetime none (some compositeClockUtc))],compositeClockSame]
    (compareAlignedComposite value).2 = none := by
  simp [compareAlignedComposite,compositeClockSame,AlignedCompositeEquality.report,
    Compared.combine,Compared.nullable,Compared.regular,compositeClockEast,compositeClockUtc,ClockValue.utc]

example :
    let value := AlignedCompositeEquality.record
      [("nullable",.list [.datetime none none]),
        ("different",.list [.datetime (some compositeClockEast) (some compositeClockNext)])]
    (compareAlignedComposite value).2 = some false := by
  simp [compareAlignedComposite,AlignedCompositeEquality.report,
    Compared.combine,Compared.nullable,Compared.regular,compositeClockEast,compositeClockNext,ClockValue.utc]

example :
    let text := Observed.compare (.text "12:34:56+05:30".toList) (.text "07:04:56+00:00".toList)
    (compareAlignedComposite (.list [compositeClockSame,.ordinary text])).2 = some false := by
  simp [compareAlignedComposite,compositeClockSame,AlignedCompositeEquality.report,
    Compared.combine,Compared.nullable,Compared.regular,compositeClockEast,compositeClockUtc,ClockValue.utc,
    Observed.compare] <;> decide +kernel

example :
    let absent := Compared.nullable Observed.compare none (some (.truth true))
    (compareAlignedComposite (.record [("whole_null",.ordinary absent)])).2 = none := by
  simp [compareAlignedComposite,AlignedCompositeEquality.report,Compared.combine,
    Compared.nullable]

private def timeAxisNext : ClockValue := ⟨none,84600000000,some (-60)⟩
private def timeAxisSame : ClockValue := ⟨none,1800000000,some 0⟩
private def timeAxisPrior : ClockValue := ⟨none,900000000,some 30⟩
private def timeAxisEast : ClockValue := ⟨none,43200000001,some 60⟩
private def timeAxisUtc : ClockValue := ⟨none,39600000001,some 0⟩
private def timeAxisLater : ClockValue := ⟨none,39600000002,some 0⟩

example :
    zonedTimeCoordinate timeAxisNext = 88200000000 ∧
      zonedTimeCoordinate timeAxisSame = 1800000000 ∧
      zonedTimeCoordinate timeAxisPrior = -900000000 :=
  ⟨rfl,rfl,rfl⟩

example :
    timeAxisNext.utc = timeAxisSame.utc ∧
      zonedTimeCoordinate timeAxisNext - zonedTimeCoordinate timeAxisSame = dayMicros ∧
      zonedTimeOrder (some timeAxisNext) (some timeAxisSame) = some .gt :=
  ⟨rfl,rfl,rfl⟩

example :
    zonedTimeOrder (some timeAxisEast) (some timeAxisUtc) = some .eq ∧
      zonedTimeOrder (some timeAxisEast) (some timeAxisLater) = some .lt :=
  ⟨rfl,rfl⟩

example :
    zonedTimeOrder (some ⟨none,82800000000,some 840⟩) (some timeAxisUtc) = some .lt ∧
      zonedTimeOrder (some timeAxisPrior) (some timeAxisSame) = some .lt :=
  ⟨rfl,rfl⟩

example :
    (zonedTimeOrder none (some timeAxisUtc)).map (· == .eq) = none ∧
      (zonedTimeOrder (some timeAxisUtc) none).map (· == .lt) = none :=
  ⟨rfl,rfl⟩

example :
    let decoder : TemporalShape → String → Option ClockValue
      | .time true, "12:00:00.000001+01:00" => some timeAxisEast
      | _,_ => none
    let field := readTableClockField decoder "clock" [("clock",((.time true,true),1))]
      [some "12:00:00.000001+01:00"]
    field.bind (fun hit => hit.2.map ClockValue.zone) = some (some 60) ∧
      field.bind (fun hit => zonedTimeOrder hit.2 (some timeAxisUtc)) = some .eq :=
  ⟨rfl,rfl⟩

private def choiceClockDateLocal : ClockValue := ⟨some 2,0,some 330⟩
private def choiceClockDateSame : ClockValue := ⟨some 1,66600000000,some 0⟩
private def choiceClockDateOther : ClockValue := ⟨some 2,0,some 0⟩
private def choiceClockTimeNext : ClockValue := ⟨none,84600000000,some (-60)⟩
private def choiceClockTimeEarlier : ClockValue := ⟨none,1800000000,some 0⟩
private def choiceClockTimeSame : ClockValue := ⟨none,82800000000,some (-90)⟩

private def dateClockCases : List (List (Option ClockValue) × ChoiceArm TemporalShape ClockValue) :=
  [([some choiceClockDateOther],.expression (.datetime true) (.error "miss")),
   ([none,some choiceClockDateSame],.expression (.datetime true) (.ok (some choiceClockDateLocal))),
   ([some choiceClockDateSame],.expression (.datetime true) (.error "later"))]

private def timeClockCases : List (List (Option ClockValue) × ChoiceArm TemporalShape ClockValue) :=
  [([none,some choiceClockTimeEarlier],.expression (.time true) (.error "would wrap")),
   ([some choiceClockTimeSame],.expression (.time true) (.ok (some choiceClockTimeNext)))]

example :
    simpleZonedClockChoice true (some choiceClockDateLocal) dateClockCases none Except.ok =
      .ok (some choiceClockDateLocal) := rfl

example :
    simpleZonedClockChoice false (some choiceClockTimeNext) timeClockCases none Except.ok =
      .ok (some choiceClockTimeNext) := rfl

example :
    simpleZonedClockChoice true none dateClockCases none Except.ok = .ok none := rfl

example :
    let typedNull : ChoiceArm TemporalShape ClockValue := .expression (.datetime true) (.ok none)
    simpleZonedClockChoice true (some choiceClockDateLocal)
      (([some choiceClockDateSame],typedNull) :: dateClockCases) none Except.ok = .ok none := rfl

example :
    nullIfZonedClock true (some choiceClockDateLocal) (some choiceClockDateSame) = .ok none ∧
      nullIfZonedClock true (some choiceClockDateLocal) (some choiceClockDateOther) =
        .ok (some choiceClockDateLocal) := ⟨rfl,rfl⟩

example :
    nullIfZonedClock false (some choiceClockTimeNext) (some choiceClockTimeSame) = .ok none ∧
      nullIfZonedClock false (some choiceClockTimeNext) (some choiceClockTimeEarlier) =
        .ok (some choiceClockTimeNext) := ⟨rfl,rfl⟩

example :
    let decoder : TemporalShape → String → Option ClockValue
      | .datetime true, "2025-04-02T00:00:00+05:30" => some choiceClockDateLocal
      | _,_ => none
    let field := readTableClockField decoder "stamp" [("stamp",((.datetime true,true),1))]
      [some "2025-04-02T00:00:00+05:30"]
    field.map (fun hit => nullIfZonedClock true hit.2 none) = some (.ok (some choiceClockDateLocal)) ∧
      field.map (fun hit => nullIfZonedClock true none hit.2) = some (.ok none) := ⟨rfl,rfl⟩

private def selectInputExampleFields : TableHeader := [("z","INT64"),("a","BOOL")]
private def selectInputExampleCache : FieldRow (String × Nat) :=
  [("a","BOOL",2),("z","INT64",1)]
private def selectInputOtherCache : FieldRow (String × Nat) :=
  [("a","STRING",1),("z","INT64",2)]
private def selectInputRepeated : List (Option String × String) :=
  [(none,"STRING"),(some "x","INT64"),(some "x","BOOL")]

example :
    selectInputColumn 2 selectInputRepeated none "x" = some ("INT64",2) := rfl

example :
    selectInputColumn 2 (namedInputProjection selectInputExampleFields) (some (2,selectInputExampleCache)) "a" =
      some ("BOOL",2) := rfl

example :
    selectInputColumn 2 (namedInputProjection selectInputExampleFields) (some (9,selectInputOtherCache)) "a" =
      some ("BOOL",2) := rfl

example :
    firstInputColumn selectInputRepeated "missing" = none ∧
      selectInputColumn 2 (namedInputProjection selectInputExampleFields)
        (some (2,selectInputExampleCache)) "missing" = none :=
  ⟨rfl,rfl⟩

example :
    let image := workingSite [] selectInputExampleFields true []
    let typ := image.bind (fun table => (table.project (· == "a")).data.header.lookup "a")
    (selectInputColumn 2 (namedInputProjection selectInputExampleFields)
      (some (2,selectInputExampleCache)) "a").map Prod.fst = typ := by
  dsimp only
  have selected : selectInputColumn 2 (namedInputProjection selectInputExampleFields)
      (some (2,selectInputExampleCache)) "a" = some ("BOOL",2) := rfl
  have site : workingSite [] selectInputExampleFields true [] =
      some (workingImage selectInputExampleFields true []) :=
    (working_site_iff ..).mpr ⟨by simp [headingFits,selectInputExampleFields],rfl⟩
  have declared := (working_column_iff site "a" "BOOL" (· == "a")).mpr
    ⟨by simp [selectInputExampleFields],rfl⟩
  simp only [site,selected,Option.map_some,Option.bind_some,declared]

private def optReturnNode : ConstructedType := .ref ⟨.node,[],none,none⟩
private def optReturnEdge : ConstructedType := .ref ⟨.edge,[],none,none⟩
private def optReturnRootKey : RefKey := ⟨1,.node,1,1⟩
private def optReturnSeedKey : RefKey := ⟨1,.edge,2,2⟩
private def optReturnBaseKey : RefKey := ⟨1,.node,3,3⟩
private def optReturnTailKey : RefKey := ⟨1,.edge,4,4⟩
private def optReturnLeafKey : RefKey := ⟨1,.node,5,5⟩
private def optReturnRead : Snapshot := fun _ => some ⟨[],[],none⟩
private def optReturnFixed : FieldRow ConstructedType := [("root",optReturnNode)]
private def optReturnPrior : FieldRow ConstructedType := [("seed",optReturnEdge),("base",optReturnNode)]
private def optReturnAdded : FieldRow ConstructedType := [("tail",optReturnEdge),("leaf",optReturnNode)]
private def optReturnInput : FieldRow ConstructedValue :=
  [("root",.ref optReturnRootKey),("seed",.ref optReturnSeedKey),("base",.ref optReturnBaseKey)]
private def optReturnMatch : FieldRow ConstructedValue :=
  [("tail",.ref optReturnTailKey),("leaf",.ref optReturnLeafKey)]

example :
    fixedOptionalReturnRows optReturnFixed optReturnAdded optReturnInput [optReturnMatch] =
      [[("seed",.ref optReturnSeedKey),("base",.ref optReturnBaseKey),
        ("tail",.ref optReturnTailKey),("leaf",.ref optReturnLeafKey)]] := rfl

example :
    fixedOptionalReturnRows optReturnFixed optReturnAdded optReturnInput [] =
      [[("seed",.ref optReturnSeedKey),("base",.ref optReturnBaseKey),("tail",.null),("leaf",.null)]] := rfl

example :
    onlyFields (keepOptionalReturnField optReturnFixed)
        (callWorkingFields true nullableSelection (optReturnFixed ++ optReturnPrior) optReturnAdded) =
      [("seed",optReturnEdge),("base",optReturnNode),("tail",.nullable optReturnEdge),
        ("leaf",.nullable optReturnNode)] := rfl

example :
    let result := callMaterialRow true optReturnPrior optReturnAdded
    result.containsRows optReturnRead (fixedOptionalReturnRows optReturnFixed optReturnAdded optReturnInput [optReturnMatch]) ∧
      result.containsRows optReturnRead (fixedOptionalReturnRows optReturnFixed optReturnAdded optReturnInput []) := by
  have input : Admits optReturnRead (.record optReturnInput) (.record (optReturnFixed ++ optReturnPrior)) := by
    exact .record_cons (by decide +kernel) (.ref rfl)
      (.record_cons (by decide +kernel) (.ref rfl)
        (.record_cons (by simp) (.ref rfl) (.record (by simp) (.refl _) (by simp))))
  have matched : Admits optReturnRead (.record optReturnMatch) (.record optReturnAdded) := by
    exact .record_cons (by decide +kernel) (.ref rfl)
      (.record_cons (by simp) (.ref rfl) (.record (by simp) (.refl _) (by simp)))
  refine ⟨fixed_optional_return_membership _ _ _ _ _ _ (by decide +kernel) input ?_,
    fixed_optional_return_membership _ _ _ _ _ _ (by decide +kernel) input (by simp)⟩
  intro row present
  simpa [(List.mem_singleton.mp present)] using matched

example :
    let written : FieldRow ConstructedType :=
      [("tail",.nullable optReturnEdge),("seed",optReturnEdge),
       ("leaf",.nullable optReturnNode),("base",optReturnNode)]
    (selectColumnPositions written).lookup "tail" = some (.nullable optReturnEdge,1) ∧
      (selectColumnPositions (callWorkingFields true nullableSelection optReturnPrior optReturnAdded)).lookup "tail" =
        some (.nullable optReturnEdge,3) := ⟨rfl,rfl⟩

-- The combined type has witnesses independently of which branch runs.
example :
    let boolean : PlainType := ⟨.boolean,true⟩
    combinePlain [immaterial false,boolean] = some boolean ∧
      boolean.admits .null ∧ ∃ v, boolean.admits v := by
  change combinePlain [immaterial false,⟨.boolean,true⟩] = some ⟨.boolean,true⟩ ∧
    (PlainType.mk .boolean true).admits .null ∧ ∃ v, (PlainType.mk .boolean true).admits v
  refine ⟨rfl,rfl,(plain_combined_inhabited_iff (choices := [immaterial false,⟨.boolean,true⟩]) ?_ rfl).mpr ?_⟩
  · intro t member
    simp only [List.mem_cons,List.not_mem_nil,or_false] at member
    rcases member with rfl | rfl <;> rfl
  · exact ⟨⟨.boolean,true⟩,by simp,.boolean false,rfl⟩

example :
    let charType : PlainType := ⟨.chars ⟨1,4⟩,false⟩
    combinePlain [immaterial false,charType] = some charType ∧
      ¬ charType.admits .null ∧ ∃ v, charType.admits v := by
  change combinePlain [immaterial false,⟨.chars ⟨1,4⟩,false⟩] = some ⟨.chars ⟨1,4⟩,false⟩ ∧
    ¬ (PlainType.mk (.chars ⟨1,4⟩) false).admits .null ∧
      ∃ v, (PlainType.mk (.chars ⟨1,4⟩) false).admits v
  exact ⟨rfl,Bool.false_ne_true,(plain_type_inhabited_iff _ rfl).mpr (by decide)⟩

-- Both zero rows and a singleton containing a NULL cell are admitted.
example (read : Snapshot) :
    let heading : ClosedShape := ⟨[("flag",.nullable (.scalar .boolType))],false⟩
    heading.containsRows read [] ∧
      heading.containsRows read [[("flag",.null)]] := by
  intro heading
  refine ⟨(fixed_return_empty_population_iff read heading.fields (by simp [heading])).1,?_⟩
  intro row member
  obtain rfl := List.mem_singleton.mp member
  exact Admits.record_cons (by simp) .null ((unit_membership read []).mpr rfl)

-- A typed zero-row table can have a heading that admits no material row.
example (read : Snapshot) :
    let heading : ClosedShape :=
      ⟨[("flag",.nullable (.scalar .boolType)),("missing",.union [])],false⟩
    heading.containsRows read [] ∧ (∀ rows, heading.containsRows read rows → rows = []) := by
  intro heading
  obtain ⟨empty,only⟩ := fixed_return_empty_population_iff read heading.fields (by simp [heading])
  refine ⟨empty,only.mpr ⟨("missing",.union []),by simp [heading],?_⟩⟩
  intro value fit
  obtain ⟨_,member,_⟩ := Admits.union_iff.mp fit
  exact List.not_mem_nil member

example :
    booleanCaseCarrier [.bare,.expression false (.ok (some true)),.bare] none = true := rfl

example :
    let arms : List (ChoiceArm Bool Bool) := [.bare,.bare]
    let fallback : Option (ChoiceArm Bool Bool) := some (.expression false (.ok (some true)))
    caseAdmitted arms fallback = true ∧
      booleanCaseCarrier arms fallback = true ∧
      combinePlain ((arms ++ [(caseSyntax fallback).value]).map booleanCaseArmType) =
        some ⟨.boolean,true⟩ := ⟨rfl,rfl,rfl⟩

-- UNKNOWN is typed BOOLEAN even though its runtime result is NULL.
example :
    let arms : List (ChoiceArm Bool Bool) := [.expression true (.ok none)]
    booleanCaseCarrier arms none = true ∧
      combinePlain ((arms ++ [ChoiceArm.bare]).map booleanCaseArmType) = some ⟨.boolean,true⟩ :=
  ⟨rfl,rfl⟩

example :
    let arms : List (ChoiceArm Bool Bool) := [.bare,.bare]
    booleanCaseCarrier arms none = false ∧ caseAdmitted arms none = false ∧
      combinePlain ((arms ++ [ChoiceArm.bare]).map booleanCaseArmType) = some (immaterial true) :=
  ⟨rfl,rfl,rfl⟩

example :
    let arms : List (ChoiceArm Bool Bool) := [.expression false (.ok (some false))]
    let fallback : Option (ChoiceArm Bool Bool) := some (.expression false (.ok (some true)))
    combinePlain ((arms ++ [(caseSyntax fallback).value]).map booleanCaseArmType) =
      some ⟨.boolean,false⟩ := rfl

private def fixedVariantBool := closedType .boolean
private def fixedVariantText := closedType (.character 2)
private def fixedVariantNode := closedType (.node ["Left"] 0)
private def fixedVariantEdge := closedType (.edge ⟨["Link"],0,⟨true,5,7⟩⟩)

private def fixedVariantCatalog : Descriptors :=
  [closedType (.record []),fixedVariantBool,retag fixedVariantBool 1 true,
   fixedVariantText,retag fixedVariantText 3 true,
   fixedVariantNode,retag fixedVariantNode 5 true,closedType (.node ["Right"] 0),
   fixedVariantEdge,retag fixedVariantEdge 8 true]

example :
    unpackId fixedVariantCatalog 2 = some ⟨true,false,[1]⟩ ∧
      unpackId fixedVariantCatalog 1 = some ⟨false,false,[1]⟩ :=
  fixed_projection_variant_unpacks fixedVariantCatalog (by decide +kernel)
    2 1 (retag fixedVariantBool 1 true) false rfl (by decide) rfl rfl

private def fixedVariantChars : StaticIndex PlainValue :=
  ⟨descriptorSchema fixedVariantCatalog,
   (fun | .chars _ => .character | .boolean _ => .boolean | .null => .immaterial),
   (fun i value => i == 3 && match value with | .chars xs => decide (xs.length ≤ 2) | _ => false)⟩

example :
    let form : UnionForm := ⟨true,false,[3]⟩
    (∀ xs, (SiteDescriptor.value form).contains fixedVariantChars (.value (some (.chars xs))) ↔
      xs.length ≤ 2) ∧ (SiteDescriptor.value form).contains fixedVariantChars (.value none) := by
  let accepts (value : PlainValue) : Prop := match value with
    | .chars xs => xs.length ≤ 2
    | _ => False
  have material : ∀ value, fixedVariantChars.accepts 3 value ↔ accepts value := by
    intro value
    cases value with
    | chars xs =>
      change ((true && decide (xs.length ≤ 2)) = true) ↔ xs.length ≤ 2
      simp
    | null | boolean _ =>
      change false = true ↔ False
      simp
  have typed := fixed_projection_variant_admits fixedVariantCatalog (by decide +kernel)
    3 4 fixedVariantText true rfl (by decide) rfl rfl fixedVariantChars accepts material
    (form := ⟨true,false,[3]⟩) rfl
  exact ⟨fun xs => typed.1 (.chars xs),typed.2.mpr rfl⟩

example :
    nullableVariantId fixedVariantCatalog 6 true = some 6 ∧
      unpackId fixedVariantCatalog 6 = some ⟨true,false,[5]⟩ :=
  ⟨rfl,(fixed_projection_variant_unpacks fixedVariantCatalog (by decide +kernel)
    6 6 (retag fixedVariantNode 5 true) true rfl (by decide) rfl rfl).2⟩

example (read : Snapshot) (constraint : RefTarget) (index : StaticIndex RefKey)
    (checked : ∀ r, index.accepts 8 r ↔ Admits read (.ref r) (.ref constraint)) :
    let form : UnionForm := ⟨true,false,[8]⟩
    (∀ r, (SiteDescriptor.value form).contains index (.value (some r)) ↔
      Admits read (.ref r) (.ref constraint)) ∧
      (SiteDescriptor.value form).contains index (.value none) := by
  have typed := fixed_projection_variant_admits fixedVariantCatalog (by decide +kernel)
    8 9 fixedVariantEdge true rfl (by decide) rfl rfl index
    (fun r => Admits read (.ref r) (.ref constraint)) checked (form := ⟨true,false,[8]⟩) rfl
  exact ⟨typed.1,typed.2.mpr rfl⟩

private def preparedSlotSeed : ProgramLiteralBank String Nat :=
  ⟨["bool","property_scalar"],[1,48],[' ',' ']⟩

-- The physical Datum for FALSE can equal that for a typed NULL.
example :
    let result := preparedSlotSeed.append "bool" 0 false
    result.1 = 3 ∧ result.2.read result.1 = some ("bool",some 0) ∧
      result.2.read 2 = some ("property_scalar",some 48) :=
  ⟨rfl,rfl,(program_literal_append_retains preparedSlotSeed rfl rfl "bool" 0 false 1 (by decide)).2.2.2⟩

example :
    let result := preparedSlotSeed.append "property_scalar" 0 true
    result.1 = 3 ∧ result.2.values[2]? = some 0 ∧ result.2.nulls[2]? = some 'n' ∧
      result.2.read result.1 = some ("property_scalar",none) :=
  ⟨rfl,rfl,rfl,rfl⟩

example :
    let first := (preparedSlotSeed.append "bool" 0 false).2
    let second := first.append "bool" 0 true
    second.1 = 4 ∧ second.2.read 3 = some ("bool",some 0) ∧
      second.2.read second.1 = some ("bool",none) := ⟨rfl,rfl,rfl⟩

private def preparedTextEntry : FixedReadParameter ScalarType :=
  ⟨.stringType,some (.text ['a','\x00','b'])⟩

private def preparedTextArgs : FieldRow (FixedReadParameter ScalarType) :=
  [("unused",⟨.boolType,some (.truth true)⟩),("s",preparedTextEntry)]

private def preparedTextPhysical (entry : FixedReadParameter ScalarType) : String × List Char × Bool :=
  match entry.scalar with
  | some (.text bytes) => ("property_scalar",bytes,false)
  | _ => ("property_scalar",[],true)

private def preparedTextSeed : ProgramLiteralBank String (List Char) :=
  ⟨["property_scalar"],[['c']],[' ']⟩

example :
    fixedParameterRead (fun _ _ => true) [] preparedTextArgs "s" (fun chosen =>
      let physical := preparedTextPhysical chosen
      let result := preparedTextSeed.append physical.1 physical.2.1 physical.2.2
      (result.1,result.2.read result.1)) =
      some (.stringType,2,some ("property_scalar",some ['a','\x00','b'])) :=
  prepared_parameter_slot_read (fun _ _ => true) [] preparedTextArgs "s" preparedTextEntry
    rfl (by simp) preparedTextSeed preparedTextPhysical rfl rfl

-- The native RETURN can select row-local evaluation even with the
-- compatibility setting enabled. A SELECT uses its own earlier policy.
example :
    finishReturnGrouping .implicit false (unitReturnPolicy true false true true) =
      (.none,true,false) ∧
    finishReturnGrouping .implicit false (unitReturnPolicy true true true true) =
      (.implicit,false,true) := ⟨rfl,rfl⟩

example :
    finishReturnGrouping .explicit false (unitReturnPolicy true false false true) =
      (.explicit,false,true) ∧
    finishReturnGrouping .implicit false (unitReturnPolicy true false true false) =
      (.implicit,false,true) := ⟨rfl,rfl⟩

-- Only the transition for implicit grouping sets an additional flag.
example :
    finishReturnGrouping .none true (unitReturnPolicy true false false false) =
      (.none,true,false) ∧
    finishReturnGrouping .implicit false (unitReturnPolicy true false false false) =
      (.none,true,false) := ⟨rfl,rfl⟩

private def sampleNode : RefKey := ⟨1,.node,1,10⟩
private def samplePeer : RefKey := ⟨1,.node,2,11⟩
private def sampleEdge : RefKey := ⟨1,.edge,1,12⟩
private def sampleProps : ElementShape := ⟨["p"],[("p",.nullType)],none⟩
private def sampleEnds : Ends RefKey := ⟨true,sampleNode,samplePeer⟩

example : sampleProps.checkFields .node = true := by decide
example : sampleProps.checkFields .edge = true := by decide
example : ({sampleProps with labels := []}).checkFields .edge = false := by decide
example : ({sampleProps with labels := ["p","p"]}).checkFields .node = false := by decide
example : ({sampleProps with fields := [("p",.nullType),("p",.int32Type)]}).checkFields .node =
    false := by decide
example : (ElementQuery.hasProperty "p").run (fun _ => some sampleProps) (some sampleNode) =
    .ok (some true) := by rfl
example : (ElementQuery.labeled true .wildcard).run (fun _ => some sampleProps) (some sampleNode) =
    .ok (some false) := by rfl
example : (ElementQuery.hasProperty "p").run (fun _ => none) none = .ok none := by rfl
example : (ElementQuery.labeled false (.label "p")).run (fun _ => none) (some sampleEdge) =
    .error "22G11" := by rfl

example : validIncidence (fun _ => some sampleProps) sampleEdge sampleEnds = true := by decide
example : validIncidence (fun _ => some sampleProps) sampleEdge
    ⟨false,samplePeer,samplePeer⟩ = true := by decide
example : validIncidence (fun _ => some sampleProps) sampleEdge
    ⟨true,sampleNode,{samplePeer with graph := 2}⟩ = false := by decide
example : directedTest true none = none := by decide
example : endpointTest true false (some samplePeer) (some sampleEnds) = some true := by decide
example : endpointTest false false (some sampleNode) (some {sampleEnds with directed := false}) =
    some false := by decide
example : endpointTest false false (some {sampleNode with incarnation := 13}) (some sampleEnds) =
    some false := by decide
example : endpointIdTest false false {sampleNode with incarnation := 13} sampleEnds = true := by decide

example : ElementRelation.allDifferent.run [some sampleNode,some samplePeer] = .ok true := by rfl
example : ElementRelation.same.run [some sampleNode,some sampleNode] = .ok true := by rfl
example : ElementRelation.same.run [some sampleNode,some {sampleNode with incarnation := 13}] =
    .ok false := by rfl
example : ElementRelation.same.run [some sampleNode,some sampleEdge] = .error "22G04" := by rfl
example : ElementRelation.same.run [some sampleNode,some sampleEdge,none] = .error "22004" := by rfl
example : ElementRelation.allDifferent.run [some sampleNode,some sampleNode,some sampleEdge] =
    .error "22G04" := by rfl
example : ElementRelation.allDifferent.run [some sampleNode,some sampleNode,none] =
    .error "22004" := by rfl

private def dStore : DescriptorStore Nat := ⟨⟨7,[]⟩,fun _ => none,[97]⟩
private def dFirst : GraphToken := ⟨1,some 1⟩
private def dFresh : GraphToken := ⟨1,some 2⟩
private def dPackage (n : Nat) : GraphPackage Nat := ⟨fun _ => none,n,[n],[97]⟩
private def dSwap : List (DescriptorEdit Nat) :=
  [.create ['g'] dFirst (dPackage 1), .drop ['g'], .create ['g'] dFresh (dPackage 2)]

example : ((editSequence false dStore dSwap).bind (fun s => s.fetch dFresh)).map
    (fun p => p.data) = some 2 := by decide
example : ((editSequence true dStore dSwap).bind (fun s => s.fetch dFirst)).isNone = true := by decide
example : (editSequence false dStore (dSwap ++ [.drop ['x']])).isNone = true := by decide
example : (editSequence true dStore [.create ['g'] dFirst
    {dPackage 1 with dependencies := [97,98]}]).isNone = true := by decide
example : (checkedCatalogEdit none dStore (.create ['g'] dFirst (dPackage 1))).2 = none := by decide
example : (checkedCatalogEdit none
    (checkedCatalogEdit none dStore (.create ['g'] dFirst (dPackage 1))).1
    (.create ['g'] dFresh (dPackage 2))).2 = some "40000" := by decide

private def openPeerPackage (data : Nat) : GraphPackage Nat :=
  ⟨fun _ => if data = 2 then some ⟨["Probe"],[],none⟩ else none,data,[],[]⟩

private def openPeerStore (old peer : GraphToken) : DescriptorStore Nat :=
  ⟨⟨0,[("mapped".toList,old),("peer".toList,peer)]⟩,fun _ => some (openPeerPackage 2),[]⟩

private def openPeerNext (fresh peer : GraphToken) : OpenCatalog :=
  ⟨0,[("mapped".toList,fresh),("peer".toList,peer)]⟩

example (old fresh peer : GraphToken) (different : old ≠ peer) (unusedByPeer : fresh ≠ peer) :
    let before := openPeerStore old peer
    let after := (before.remove "mapped".toList).publish (openPeerNext fresh peer) fresh (openPeerPackage 3)
    after.catalog.pin "peer".toList = some peer ∧
      resolvePrimary after.catalog [] (.graph peer) = some (.graph peer none) ∧
      (after.fetch peer).map GraphPackage.data = some 2 ∧
      ∀ r, after.member peer r = before.member peer r := by
  intro before after
  have valid : before.valid := by
    refine ⟨?_,fun _ _ => ⟨openPeerPackage 2,rfl,by simp [openPeerPackage]⟩⟩
    simp [before,openPeerStore,OpenCatalog.unique,different] <;> decide
  have installed :
      (before.catalog.eraseName "mapped".toList).install "mapped".toList fresh = some (openPeerNext fresh peer) := by
    simp [before,openPeerStore,openPeerNext,OpenCatalog.install,OpenCatalog.eraseName,
      OpenCatalog.pin,OpenCatalog.live,unusedByPeer] <;> decide
  obtain ⟨pin,primary,package,member⟩ :=
    replacement_preserves_open_peer before "mapped".toList "peer".toList fresh peer
      (openPeerNext fresh peer) (openPeerPackage 3) valid (by decide) rfl installed
  refine ⟨pin,primary [],?_,member⟩
  have fetch : after.fetch peer = before.fetch peer := package
  have live : before.catalog.live peer := by simp [before,openPeerStore,OpenCatalog.live]
  rw [fetch,DescriptorStore.fetch]
  split
  · rfl
  · contradiction

private def dTree (items : List String) : RuleTree Nat (RuleStep Nat) :=
  .node 0 ⟨[],[],true,fun x => .ok (x*2)⟩
    (.node 1 ⟨[],[],true,fun x => .ok (x*3)⟩ .empty .empty)
    (.node 2 ⟨["GQ19"],[.yieldItems items],true,fun x => .ok (x+2)⟩ .empty .empty)
example : staticRules [] (dTree ["x"]) = false := by decide
example : staticRules ["GQ19"] (dTree ["x"]) = true := by decide
example : staticRules ["GQ19"] (dTree []) = false := by decide
example : runSteps 1 (dTree ["x"]).schedule = .ok 10 := by rfl
example : runSteps 1 (RuleTree.node 0 ⟨[],[],true,fun _ => .error "parent"⟩
    (.node 1 ⟨[],[],true,fun _ => .error "left"⟩ .empty .empty)
    (.node 2 ⟨[],[],true,fun _ => .error "right"⟩ .empty .empty)).schedule =
    .error "left" := by rfl

example : clauseInputs (fun k => if k = "a" then some 1 else some 2) ["b","a"] =
    some [2,1] := by decide
example : distinctInvocation (fun _ => some none) = some (.ok false) := by rfl
example : distinctInvocation (fun k => if k = "FIRST VALUE" then some none else none) =
    none := by rfl
example : oneInput combinePlain "DTSET" (fun _ => some []) = some (some ⟨.empty,false⟩) := by rfl
example : oneInput combinePlain "DTSET" (fun _ => none) = none := by rfl
example : oneInput combinePlain "DTSET" (fun _ =>
    some [⟨.boolean,true⟩,⟨.chars ⟨0,5⟩,false⟩]) = some none := by rfl

private def sampleDirs : DirectoryIndex :=
  ⟨0, fun d => List.replicate d "x", fun d => if d = 0 then none else some (d-1),
   fun d k => if k = "x" then some (d+1) else none, fun d _ => d == 2⟩
example : sampleDirs.down 0 ["x","x"] = .ok 2 := by rfl
example : sampleDirs.down 0 ["x","x","x","missing"] = .error "42004" := by rfl
example : sampleDirs.down 0 ["x","x","missing"] = .error "42000" := by rfl
example : sampleDirs.relative 2 ["x"] 1 = .ok 2 := by rfl
example : sampleDirs.relative 2 ["x"] 3 = .error "42000" := by rfl

-- Byte checkpoints may bisect an encoded character. Only the token
-- boundary has to coincide with the end of a complete encoding.
example : staticPosition [65,240,159,153,130,120] 5 2 = 3 := by decide +kernel
example : staticPosition [97,195,169,98] 3 2 = 3 := by decide +kernel
example : staticPosition [97,195,169,98] 3 64 = 3 := by decide +kernel
example : staticPosition [] 0 64 = 1 := by decide +kernel
example : flagCheckpoint [97,227,129,130] 2 1 = 3 := by decide +kernel
example : flagCheckpoint [97,227,129,130] 2 2 = 3 := by decide +kernel
example : flagReport true [] = some [] := by decide +kernel
example : flagReport false [(("PGGQL_UNKNOWN",3),true)] =
    some [("PGGQL_UNKNOWN",3)] := by decide
example : flagReport true [(("GB02",2),true),(("PGGQL_UNKNOWN",3),true)] = none := by decide
example : flagReport true [(("PGGQL_FLOAT53",5),true),(("PGGQL_FLOAT53",5),true),
    (("PGGQL_FLOAT53",5),false)] = some [("V040",5),("V040",5)] := by decide
example : flagReport true [(("GB02",1),false),(("GB02",1),true),
    (("GA04",1),true),(("GB02",2),true)] = some [("GB02",1),("GA04",1),("GB02",2)] := by decide
example : flagReport true [(("GA04",5),false),(("GB02",1),true),
    (("GA04",5),true)] = some [("GA04",5),("GB02",1)] := by decide
example : flagReport true [(("PGGQL_FLOAT53",3),true),(("PGGQL_ZERO_PATH_UPPER_BOUND",3),true)] =
    some [("V040",3),("V041",3)] := by decide
example : flagReport false [(("PGGQL_FLOAT53",3),false),(("PGGQL_FLOAT53",3),false)] =
    some [("PGGQL_FLOAT53",3),("PGGQL_FLOAT53",3)] := by decide

example : fieldDescriptors ([] : FieldRow Nat) = some [] := by decide +kernel
example : fieldDescriptors [("z",1),("aa",3),("a",2)] =
    some (bindingNormal [("z",1),("aa",3),("a",2)]) := by
  rw [field_descriptors_iff]
  exact ⟨by decide,rfl⟩
example (out : FieldRow Nat) : fieldDescriptors [("z",1),("a",2),("z",3)] ≠ some out := by
  simp [field_descriptors_iff]
example (out : FieldRow Nat) : fieldDescriptors [("x",1),("x",1)] ≠ some out := by
  simp [field_descriptors_iff]
example : adjacentNames ["A","a","aa","z","é"] := by decide +kernel
example : propertySupported [("INTEGER",23),("INT",23)] 23 := by decide
example : ¬ propertySupported [("INTEGER",23),("INT",23)] 16 := by decide
example : propertyDescriptors (fun (_ : Nat) => false) 0 (fun _ => none) [] = some [] := by decide +kernel
example : propertyDescriptors (fun _ => true) 2 (fun _ => some 1)
    [⟨"z",7,true⟩,⟨"a",8,false⟩] = some (bindingNormal [("z",7,false),("a",8,true)]) := by
  rw [property_descriptors_iff,field_descriptors_iff]
  simp [PropertyDecl.descriptor]
example : propertyDescriptors (fun _ => true) 2 (fun _ => some 2)
    [⟨"x",7,false⟩] = none := by decide
example : propertyDescriptors (fun _ => true) 2 (fun _ => some 1)
    [⟨"x",7,false⟩,⟨"y",8,true⟩,⟨"x",9,true⟩] = none := by decide
example : propertyDescriptors (propertySupported [("INT",23)]) 0 (fun _ => none)
    [⟨"a",23,false⟩,⟨"b",16,true⟩] = none := by decide
example : acceptProperties (propertySupported [("INT",23),("INTEGER",23)]) 0 (fun _ => none)
    [⟨"a",23,false⟩,⟨"b",23,true⟩] := by decide

example : ProbeLayout.width ⟨1,1,2⟩ = 1 := by decide
example : ProbeLayout.width ⟨4,1,5⟩ = 1 := by decide
example : ProbeLayout.width ⟨4,2,3⟩ = 3 := by decide
example : ProbeLayout.width ⟨4,2,2⟩ = 0 := by decide
example : ProbeLayout.width ⟨4,2,6⟩ = 0 := by decide
example : ProbeLayout.width ⟨4,-1,2⟩ = 0 := by decide
example : ProbeLayout.width ⟨-1,1,2⟩ = 0 := by decide
example : (List.range 6).map (probeWrites ⟨6,2,5⟩ (fun i => i) (fun i => 100+i) 3) =
    [0,100,2,3,101,102] := by decide
example : (List.range 4).map (probeWrites ⟨4,1,4⟩ (fun i => some i) (fun _ => none) 2) =
    [none,some 1,some 2,none] := by decide
example (p : ProbeContext) : (initialProbes p true [(some false,[]),(none,[5])]).seeds =
    [true,false] := by
  simp [initialProbes,runProbeStep,probeRestore,ProbeContext.keep,
    probe_result_context,FrameReply.page,nestedReturn]
example : probeRestore ⟨[],.unit,⟨⟨.omitted,1⟩,some 2⟩⟩
    ⟨[],.unit,⟨⟨.omitted,3⟩,none⟩⟩ true true (some false) =
    (none,⟨[],.unit,⟨⟨.omitted,1⟩,some 2⟩⟩) := by decide
example : probeRestore ⟨[],.unit,⟨⟨.omitted,0⟩,some 2⟩⟩
    ⟨[],.unit,⟨⟨.table,0⟩,none⟩⟩ true true (some true) =
    (none,⟨[],.unit,⟨⟨.omitted,0⟩,some 2⟩⟩) := by decide
example : initialProbes ⟨[],.unit,⟨⟨.omitted,0⟩,some 2⟩⟩ true
    [(some false,[4]),(some true,[5]),(none,[6]),(some true,[])] =
    ⟨[true,false,true],none,⟨[],.unit,⟨⟨.omitted,4⟩,some 2⟩⟩⟩ := by decide +kernel
example : initialProbes ⟨[],.unit,⟨⟨.omitted,0⟩,some 2⟩⟩ true
    [(some false,[]),(some true,[5])] =
    ⟨[true,false],some true,⟨[],.unit,⟨⟨.omitted,5⟩,some 2⟩⟩⟩ := by decide +kernel

example : exactScan ⟨3,0⟩ [64,32] = some 32 := by decide +kernel
example : exactScan ⟨3,0⟩ [32,64,32] = some 32 := by decide +kernel
example : propertyArm ⟨2147483647000,3⟩ = .i32 := by decide +kernel
example : propertyArm ⟨2147483648,0⟩ = .i64 := by decide +kernel
example : propertyArm ⟨-2147483649,0⟩ = .i64 := by decide +kernel
example : propertyArm ⟨-9223372036854775808,0⟩ = .i64 := by decide +kernel
example : propertyArm ⟨9223372036854775808,0⟩ = .general := by decide +kernel
example : propertyArm ⟨-9223372036854775809,0⟩ = .general := by decide +kernel
example : propertyArm ⟨-10001,4⟩ = .general := by decide +kernel
example : signExactProperty ⟨-214748364800,2⟩ true true = .error "22003" := rfl
example : signExactProperty ⟨-92233720368547758080,1⟩ true true = .error "22003" := rfl
example : signExactProperty ⟨-92233720368547758080,1⟩ true false =
    .ok ⟨92233720368547758080,1⟩ := rfl
example : signExactProperty ⟨214748364800,2⟩ true true = .ok ⟨-2147483648,0⟩ := rfl
example : signExactProperty ⟨214748364800,2⟩ false false = .ok ⟨214748364800,2⟩ := rfl
example : signExactProperty ⟨-9001,3⟩ true true = .ok ⟨9001,3⟩ := rfl

example : (AssignPlan.product (.write 1 (some "22003")) (.write 2 (some "22G03"))).checkedScan
    false [7,8] = (some "22G03", [1,8]) := by decide
example : (AssignPlan.product (.write 1 (some "22003")) (.write 2 (some "22001"))).checkedScan
    false [7,8] = (some "22003", [1,8]) := by decide
example : (AssignPlan.truncate (.write 1 (some "22G03"))).checkedScan
    false [9] = (some "22G03", [9]) := by decide
example : (AssignPlan.truncate (.write 1 (some "22004"))).checkedScan
    false [9] = (some "2202F", [9]) := by decide
example : (AssignPlan.retry (.truncate (.write 1 (some "22G03")))
    (.write 2 (some "22G0W"))).checkedScan false [0] = (some "22G0W", [2]) := by decide
example : (AssignPlan.retry (.write 1 (some "22003"))
    (.write 2 (some "22004"))).checkedScan false [0] = (some "22003", [2]) := by decide
example : (AssignPlan.retry (.write 1 (some "22003"))
    (.write 2)).checkedScan false [0] = (none, [2]) := by decide
example : (AssignPlan.retry (.write 1) (.write 2)).checkedScan false [0] = (none, [1]) := by decide
example : (AssignPlan.product (.write 1 (some "22003"))
    (.retry (.write 2 (some "22G03")) (.write 3 (some "22004")))).checkedScan
    true [7,8] = (none, [7,8]) := by decide
example : (AssignPlan.product (.write 1 (some "22003"))
    (.retry (.write 2 (some "22G03")) (.write 3 (some "22G03")))).checkedScan
    true [7,8] = (some "22G03", [7,8]) := by decide

example : orderedStoreResult ([.error "22G03",.error "22003",.ok 4,.ok 5] : List (Except String Nat)) =
    .ok 4 := by rfl
example : orderedStoreResult ([.error "22G03",.error "22003",.error "22001"] : List (Except String Nat)) =
    .error "22003" := by rfl
example : orderedStoreResult ([.error "22G03",.error "22G03"] : List (Except String Nat)) =
    .error "22G03" := by rfl
example : AssignPlan.checkedScan
    (.product (.write 1 (some "22003")) (.product (.write 2) (.write 3 (some "22G03"))))
    false [7,8,9] = (some "22G03",[1,8,9]) := by decide
example : AssignPlan.checkedScan
    (.product (.write 1 (some "22003")) (.product (.write 2) (.write 3 (some "22001"))))
    false [7,8,9] = (some "22003",[1,8,9]) := by decide

example : recoverProjectionLeaf (.element ⟨7,.node⟩) (some (.number 1 true)) =
    some (.element ⟨7,.node⟩ 1) := by decide
example : recoverProjectionLeaf (.element ⟨7,.edge⟩) (some (.number 1 true)) =
    some (.element ⟨7,.edge⟩ 1) := by decide
example : recoverProjectionLeaf (.element ⟨7,.edge⟩) none = some .null := by decide
example : readTaggedProjection none (some (.number 1 true)) = none := by decide
example : recoverProjectionSlots
    (fun path => if path == [.field "x",.index 0] then some (.number 1 true) else none)
    [⟨2,[.field "x",.index 0],.element ⟨7,.node⟩⟩,
     ⟨3,[.field "x",.index 1],.scalar .float64Type⟩] =
    some [(2,.element ⟨7,.node⟩ 1),(3,.null)] := by decide
example : fixedProjectionEligible
    [⟨some ⟨7,.node⟩,none,false⟩,⟨none,some .float64Type,false⟩,⟨none,some .dateType,false⟩] =
    true := by decide
example : fixedProjectionEligible
    [⟨some ⟨7,.node⟩,none,false⟩,⟨none,some .float64Type,true⟩] = false := by decide
example : projectedReferenceTest (fun source n => source.graph == 7 && n == 1)
    .node true false (.element ⟨9,.node⟩ 1) = false := by decide

example : readBooleanText "  TrUe   ".toList = .ok (.boolean true) := by rfl
example : readBooleanText "fALse".toList = .ok (.boolean false) := by rfl
example : readBooleanText " unkNoWn ".toList = .ok .null := by rfl
example : readBooleanText "trueX".toList = .error "22018" := by rfl
example : readBooleanText "t".toList = .error "22018" := by rfl
example : readBooleanText "  ".toList = .error "22018" := by rfl
example : readBooleanText "\ttrue".toList = .error "22018" := by rfl
example : readBooleanText "TRUE　".toList = .error "22018" := by rfl
example : PlainValue.requestBoolean false (.chars "TRUE".toList) = .error "22G03" := by rfl
example : CharBand.requestText ⟨0,3⟩ true (.boolean true) = .error "22001" := by rfl
example : CharBand.requestText ⟨0,4⟩ true (.boolean false) = .error "22001" := by rfl
example : CharBand.requestText ⟨6,6⟩ true (.boolean true) =
    .ok (.chars "TRUE  ".toList, none) := by rfl
example : CharBand.requestText ⟨0,3⟩ true (.chars "TRUE".toList) =
    .ok (.chars "TRU".toList, some "01004") := by rfl
example : CharBand.requestText ⟨0,3⟩ true .null = .ok (.null, none) := by rfl

example : explicitUpperExists ⟨0,20⟩ [] = .ok false := by rfl
example : explicitUpperExists ⟨0,20⟩ [.chars "fox".toList, .chars "Fox".toList] =
    .ok true := by rfl
example : explicitUpperExists ⟨0,20⟩
    [.chars "fox".toList, .chars "Fox".toList, .boolean true] = .error "22G03" := by rfl

example : CharBand.castText ⟨1,2⟩ "あ😀  ".toList = ("あ😀".toList, none) := by rfl
example : CharBand.castText ⟨1,2⟩ "あ😀 \t".toList = ("あ😀".toList, some "01004") := by rfl

example : DistinctDomain.setCheck [.number,.text] [] = true := by decide
example : DistinctDomain.setCheck [.missing] [.truth,.text] = true := by decide
example : DistinctDomain.setCheck [.number,.text] [.missing,.number] = false := by decide
example : DistinctDomain.setCheck [.number,.missing] [.number,.number] = true := by decide
example : SetRow.validateSet [[]] [[]] = true := by decide
example : SetRow.validateSet [[[.truth true]],[[.text []]]] [] = true := by decide
example : SetRow.validateSet [[[.truth true]],[[.text []]]] [[[.null]]] = true := by decide
example : SetRow.validateSet [[[.truth true,.null]]] [[[.null,.text []]]] = true := by decide
example : SetRow.validateSet [[[.truth true,.text []]]] [[[.truth false,.truth false]]] =
    false := by decide
example : SetRow.validateSet [[[.number true ⟨1,0⟩]]] [[[.number false ⟨10,1⟩]]] =
    true := by decide
example : SetOperator.intersectAll.checkedCount [[[.truth true],[.truth false]]]
    [[[.truth false],[.text []]]] 1 0 = .error "22G04" := by rfl
example : SetOperator.unionAll.checkedCount [[[.truth true]]] [[[.text []]]] 1 2 =
    .ok 3 := by rfl
example : SetOperator.exceptAll.checkedCount [[[.truth true]]] [[[.truth true]]] 1 2 =
    .ok 0 := by rfl
example : SetOperator.exceptDistinct.checkedCount [[[.truth true]]] [] 2 0 = .ok 1 := by rfl

example : readSlots (taggedSlots [some 1, none, none] 2) = [some 1, none, none] := by rfl
example : (StoreStage.mk 1 true (fun x : Nat => .ok x)).logical [some 1, none] =
    .ok [some 1] := by rfl
example : (StoreStage.mk 1 false (fun x : Nat => .ok x)).logical [none, none] =
    .error "22004" := by rfl
example : (StoreStage.mk 1 false (fun x : Nat => .ok x)).logical [none, some 2] =
    .error "2202F" := by rfl
example : (StoreStage.mk 1 true (fun _ : Nat => .error "22G03")).logical [some 1, some 2] =
    .error "22G03" := by rfl
example : (StoreStage.mk 1 true (fun _ : Nat => .error "22003")).logical [some 1, some 2] =
    .error "2202F" := by rfl
example : storeSteps StoreStage.physical [⟨1,true, .ok⟩, ⟨2,false, .ok⟩]
    (taggedSlots [some 1, none] 0) = .ok [some (some 1), none] := by rfl
example : storeSteps StoreStage.physical [⟨2,true, .ok⟩, ⟨2,false, .ok⟩]
    (taggedSlots [some 1, none] 0) = .error "22004" := by rfl
example : storeSteps StoreStage.physical [⟨2,true, .ok⟩, ⟨1,false, .ok⟩, ⟨3,true, .ok⟩]
    (taggedSlots [some 1, none] 1) = .ok [some (some 1), none, none] := by rfl
example : storeSteps StoreStage.physical [⟨1,true, fun x => .ok (x+1)⟩, ⟨1,true, fun x => .ok (2*x)⟩]
    (taggedSlots [some 1] 0) = .ok [some (some 4)] := by rfl
example : storeSteps StoreStage.physical [⟨1,true, fun _ => .error "22003"⟩,
    ⟨1,false, fun _ => .error "22G03"⟩] (taggedSlots [some 1] 0) = .error "22003" := by rfl
example : storeSteps StoreStage.physical [⟨1,true, .ok⟩, ⟨1,true, fun _ => .error "22001"⟩]
    (taggedSlots [some 1] 0) = .error "22001" := by rfl

-- §4.8.1. Absence, an empty declaration and a table with no columns.
example : ExitTypes.unset.gap.clauses = [6,8,10] := rfl
example : (ExitTypes.mk .unset (some (.statement .empty))).gap.clauses = [6,8,9] := rfl
example : (ExitTypes.mk ⟨some [],some []⟩ (some (.statement (.bindingTable [])))).gap.clauses =
    [5,7,9] := rfl
example : (ExitTypes.mk ⟨some [],none⟩ none).gap.clauses = [5,8,10] := rfl
example : (ExitTypes.mk ⟨none,some []⟩ none).gap.clauses = [6,7,10] := rfl
example : inheritedClauses (decideOutput (some true) [.unset] .absent) = some [6,8,10] := rfl
example : inheritedClauses (decideOutput (some true) [.unset] (.explicit .unset)) = none := rfl
example : inheritedClauses (decideOutput none [.unset] .absent) = none := rfl
example : inheritedClauses (decideOutput (some false) [.unset] .absent) = none := rfl
example :
    let outer : DescriptorStep Nat := ⟨(.unset,0),(.unset,1),true⟩
    let block : DescriptorStep Nat := ⟨(.unset,2),(⟨⟨none,some []⟩,none⟩,3),true⟩
    let leaf := fun _ : SiteTypes × Nat => (ExitTypes.mk .unset (some .integer),4)
    descriptorWalk (.unset,5) leaf [outer,block] = block.output := rfl

-- §22.10. Missing LIST, [], [NULL], removed suffix and material slots.
example : FrameSlot.ofTag (-1) (some 4) = none := rfl
example : FrameSlot.ofTag 0 (some 4) = some none := rfl
example : FrameSlot.ofTag 16 (none : Option Nat) = some (some none) := rfl
example : FrameSlot.ofTag 7 (some 4) = some (some (some 4)) := rfl
example : readFrame (negativeSlots Nat 2 1) = none := rfl
example : readFrame (frameInput 2 (some ([] : List (Option Nat)))) = some [] := rfl
example : readFrame (frameInput 2 (some [none, some 3])) = some [none, some 3] := rfl
example :
    let f : FrameStage Nat := ⟨0,false,false,Except.ok⟩
    f.physical (negativeSlots Nat 2 0) = .ok (negativeSlots Nat 0 2) := rfl
example :
    let f : FrameStage Nat := ⟨0,true,true,Except.ok⟩
    f.physical (negativeSlots Nat 0 2) = .error "22004" := rfl
example :
    let f : FrameStage Nat := ⟨0,false,false,Except.ok⟩
    f.physical (frameInput 1 (some [none])) = .error "22004" := rfl
example :
    let f : FrameStage Nat := ⟨0,false,true,Except.ok⟩
    (f.physical (frameInput 1 (some [none,none]))).map readFrame = .ok (some [none]) := rfl
example :
    let f : FrameStage Nat := ⟨0,true,true,Except.ok⟩
    f.physical (frameInput 0 (some [some 1, some 2])) = .error "2202F" := rfl

-- §14.11. The same first marker has different meaning on a parent and a terminal LIST.
example : slotProjection true (slotPacket [(none : FrameSlot Nat)]) 1 0 1 =
    some [.inl none, .inr (-1)] := rfl
example : slotProjection false (slotPacket [(none : FrameSlot Nat)]) 1 0 1 = none := rfl
example : slotProjection false (slotPacket (frameInput 2 (some ([] : List (Option Nat))))) 2 0 2 =
    some [] := rfl
example : slotProjection false (slotPacket (frameInput 1 (some [none,some 7]))) 3 0 3 =
    some [.inl none,.inl (some 7)] := rfl
example : slotProjection false (slotPacket (frameInput 0 (some [some 2,none,some 7]))) 3 1 1 =
    some [.inl none] := rfl
example : slotProjection true (slotPacket (frameInput 0 (some [some 2,none,some 7]))) 3 1 2 =
    some [.inl none,.inl (some 7),.inr 1,.inr 1] := rfl
example :
    let input := frameInput 1 (some [some 5, none,some 6])
    slotSlice (slotSlice (slotPacket input) 4 1 3) 3 1 2 =
      [.inl (some 6),.inl none,.inr 1,.inr 0] := rfl
example :
    let wire := slotPacket (negativeSlots Nat 0 2 ++ frameInput 1 (some [some 42]))
    slotProjection false wire 5 3 2 = some [.inl (some 42)] := rfl

open ColumnTree in
example : (wrap false (pair (leaf 3) (leaf 4))).width = 2 := rfl
open ColumnTree in
example : (wrap true (pair (leaf 3) (leaf 4))).first = 3 := rfl
open ColumnTree in
example : (pair (leaf 2) (wrap false (leaf 3))).last = 3 := rfl
open ColumnTree in
example : (pair (wrap true (leaf 2)) (leaf 3)).trailing = none := rfl
open ColumnTree in
example : (wrap true (pair (leaf 2) (wrap false (leaf 3)))).trailing = some (2,2) := rfl
open ColumnTree in
example : (wrap true (pair (leaf 2) (wrap true (leaf 3)))).trailing = some (3,1) := rfl
open ColumnTree in
example : ((wrap true (pair (leaf 2) (wrap true (leaf 3)))).rebase 2).trailing =
    some (1,1) := rfl
open ColumnTree in
example : (pair (leaf 0) (leaf 1)).rebase (-5) = pair (leaf 5) (leaf 6) := rfl
open ColumnTree in
example : (pair (leaf 5) (wrap true (leaf 6))).rebase 5 = pair (leaf 0) (wrap true (leaf 1)) := rfl
open ColumnTree in
example : columnSlice (pair (leaf 0) (wrap true (leaf 1))) (wrap true (leaf 1))
    ([.inl (some 1), .inl none, .inr 1, .inr (-1)] : List (SlotCell Nat)) =
      [.inl none, .inr (-1)] := rfl

-- An absent position, a NULL member and a present all-NULL record differ.
example : readMembers ([some none] : List (FrameSlot Nat)) = [] := rfl
example : readMembers ([none] : List (FrameSlot Nat)) = [none] := rfl
example : readMembers ([some (some none)] : List (FrameSlot Nat)) = [some none] := rfl
example : readMembers ([none,some (some (some 3)),some none] : List (FrameSlot Nat)) =
    [none,some (some 3)] := rfl
example :
    let s : MemberStage Nat := ⟨1,false,fun _ => .error "22004"⟩
    s.run [none] = .ok [none] := rfl
example :
    let s : MemberStage Nat := ⟨1,true,Except.ok⟩
    s.run [none] = .error "22004" := rfl
example :
    let s : MemberStage Nat := ⟨1,true,Except.ok⟩
    s.run [some none] = .ok [some none] := rfl
example :
    let s : MemberStage Nat := ⟨1,false,fun _ => .error "22004"⟩
    s.run [some (some none)] = .error "22004" := rfl
example :
    let s : MemberStage Nat := ⟨1,false,Except.ok⟩
    s.run [none,some (some none)] = .error "2202F" := rfl
example :
    let s : MemberStage Nat := ⟨1,true,Except.ok⟩
    storeSteps MemberStage.run [s,{s with limit := 2}] [some (some none),none] =
      .ok [some (some none),some none] := rfl

-- Three different layouts with equal width, then a wider trailing pair.
open FixedCases in
example : (more 1 (pair 2 3)).size (fun _ => 1) 1 = 3 := rfl
open FixedCases in
example : (more 1 (pair 2 3)).size (fun _ => 1) 2 = 1 := rfl
open FixedCases in
example : (more 1 (pair 2 3)).size (fun _ => 1) 3 = 2 := rfl
open FixedCases in
example : (more 1 (more 2 (pair 9 8))).size id 1 = 12 := rfl
open FixedCases in
example : (more 1 (more 2 (pair 9 8))).dispatch id 11 = 2 := rfl
open FixedCases in
example : (more 1 (more 2 (pair 9 8))).dispatch id 8 = 8 := rfl
open FixedCases in
example : (more 1 (pair 2 3)).packet (fun _ => 1) 1 [some 7] = [some 7,none,none] := rfl
open FixedCases in
example : (more 1 (pair 2 3)).transfer (fun _ => 1)
    (fun x => if x == some 2 then .error "22004" else .ok (some 4)) (.ok (some 2)) =
    .error "22004" := rfl
open FixedCases in
example : (more 1 (pair 2 3)).transfer (fun _ => 1)
    (fun x => if x == some 2 then .error "22004" else .ok (some 4)) (.ok (some 1)) =
    .ok (some 4) := rfl
open FixedCases in
example : (more 1 (pair 2 3)).transfer (fun _ => 1) Except.ok (.ok none) = .ok none := rfl

example : vendorCode "V001" && !vendorCode "V01" && !vendorCode "V0a9" := by decide
example : translateFlags (publishFeature true)
    [("GG01",3),("PGGQL_FLOAT53",9),("PGGQL_AGGREGATE_EXISTS_SHORTHAND",17)] =
    some [("GG01",3),("V040",9),("V001",17)] := by decide
example : publishFeature true "PGGQL_UNREGISTERED" = none := by decide
example : readFeature "V041" = some "PGGQL_ZERO_PATH_UPPER_BOUND" := by decide

example : (Diagnostic.success.primary [.noData,.failure .syntax,.failure .rollback]) =
    .failure .rollback := by decide
example : (ExecutionOutcome.ok (.scalar none)).status.code = "00000" := by decide
example : (ExecutionOutcome.ok (.table .unit) [.nullEliminated]).status.code =
    "01G11" := by decide
example : (ExecutionFrame.root.child [("k",some 8)]).record.lookup "k" =
    some (some 8) := by decide
-- A null outer record lifts the declared type of a material nested field.
example : selectedFieldTypePath ["a","v"]
    (.nullable (.record [("a",.record [("v",.scalar .int32Type)])])) =
    some (.nullable (.scalar .int32Type)) := rfl

example : selectedFieldValuePath ["a","v"] (.record [("a",.null)]) =
    some .null := rfl

example : selectedFieldTypePath ["a","v"]
    (.record [("a",.record [("v",.scalar .int32Type)])]) =
    some (.scalar .int32Type) := rfl

example : selectedFieldTypePath ["a","missing"]
    (.record [("a",.record [("v",.scalar .int32Type)])]) =
    none := rfl

example : typeCatalog ⟨[("v","INT")],[("x","STRING")]⟩ [.create ['g'],.drop ['g']] =
    some (⟨[("v","INT")],[("x","STRING")]⟩,.empty) := by decide

/-- The request publishes successful statuses as PostgreSQL notices.
Keep their SQLSTATEs separate from the SQL-level value comparisons. -/
private def scopeCheck (label sql : String) (result : ExecutionOutcome)
    (value : String := "") : IO Unit := do
  let status := result.status.code
  let expected := if result.result?.isSome then value else status
  IO.println s!"\\warn LEAN-SCOPE {label} {status}"
  conversionCheck ("scope " ++ label) sql (sqlText expected)
  IO.println "\\warn LEAN-SCOPE-END"

private def scopeDdl (query : String) :=
  s!"(SELECT count(*)::text FROM (SELECT gql.request({sqlText query})) AS effects)"

private def scopeCatalog (s : RootSchema) (ops : List CatalogOp) :=
  (RequestContext.start [] []).execute s none (fun _ => executeCatalog false s ops)

/-- The child can observe the outer row while a sibling and the parent
continue to see their suspended state. The SQL projects both observations. -/
private def scopeCorrelation (params : RowFields) (i : Int) : String :=
  let p := ExecutionFrame.root.child [("i",some i)]
  let q := RequestContext.start [("k",some 7)] params
  let c := p.child []
  let test := fun (f : ExecutionFrame) => f.record.lookup "i" == q.params.lookup "k"
  let run := fun (f : ExecutionFrame) =>
    {f with record := [], outcome := .ok (.scalar (some (if test f then 1 else 0)))}
  match (((q.push p).push c).modifyTop run).pop with
  | some (.ok (.scalar (some x)) _,{stack := restored :: _, ..}) =>
    s!"{x == 1}/{test restored}"
  | _ => "lost parent"

private def emitExecutionChecks : IO Unit := do
  let name := "lean_scope".toList
  let probe := "lean_scope_probe".toList
  let missing := "lean_scope_missing".toList
  let initial := scopeCatalog [] [.create name]
  let fail := scopeCatalog initial.catalog [.drop name,.create probe,.drop missing]
  let success := ExecutionOutcome.ok (.table .unit)
  let empty := ExecutionOutcome.ok (.table ⟨[("v","INTEGER")],[]⟩)
  IO.println "\\set VERBOSITY sqlstate
SET client_min_messages = notice;"
  scopeCheck "create" (scopeDdl "CREATE GRAPH lean_scope ANY") initial.outcome "0"
  -- No GQL result declaration means no row descriptor on the SQL bridge.
  -- The host API rejects an attempted descriptor before touching the schema.
  let descriptor := match typeCatalog ⟨[],[]⟩ [.create probe] with
    | some (_,.empty) => "0A000"
    | _ => "unexpected declaration"
  conversionCheck "scope descriptor"
    "(SELECT count(*)::text FROM gql.request('CREATE GRAPH lean_scope_probe ANY') AS t(v integer))"
    (sqlText descriptor)
  conversionCheck "scope untouched"
    "(SELECT count(*)::text FROM gql.graphs WHERE graph_name = 'lean_scope_probe')" "'0'"
  scopeCheck "rollback" (scopeDdl
    "DROP GRAPH lean_scope CREATE GRAPH lean_scope_probe ANY DROP GRAPH lean_scope_missing") fail.outcome
  conversionCheck "scope catalog"
    "(SELECT string_agg(graph_name,',' ORDER BY graph_name) FROM gql.graphs WHERE graph_name IN ('lean_scope','lean_scope_probe'))"
    (sqlText (String.intercalate "," (fail.catalog.map (String.ofList ∘ Prod.fst))))
  let transient := scopeCatalog initial.catalog [.create probe,.drop probe]
  scopeCheck "sequence" (scopeDdl
    "CREATE GRAPH lean_scope_probe ANY DROP GRAPH lean_scope_probe") transient.outcome "0"
  conversionCheck "scope sequenceafter"
    "(SELECT count(*)::text FROM gql.graphs WHERE graph_name IN ('lean_scope','lean_scope_probe'))"
    (sqlText (toString transient.catalog.length))
  scopeCheck "parameter" (scopeDdl "SESSION SET VALUE $k = 7") (.ok .omitted) "0"
  let variables : RowFields := [("k",some 7)]
  let override : RowFields := [("k",some 9)]
  let supplied := ",ARRAY[ROW('k',gql.pack_exact_scalar(9::numeric))::gql.parameter]"
  for depth in [0,1,2] do
    let params := if depth == 1 then override else []
    let q := RequestContext.start variables params
    let some (some k) := q.params.lookup "k" | throw (IO.userError "missing dynamic binding")
    let program := (String.join (List.replicate depth "{ ")) ++ "RETURN $k AS v" ++
      (String.join (List.replicate depth " }"))
    let args := if params.isEmpty then "" else supplied
    scopeCheck s!"depth{depth}"
      s!"(SELECT v::text FROM gql.request({sqlText program}{args}) AS t(v numeric))"
      success (toString k)
  let divide := "{ RETURN $k / 0 AS v }"
  IO.println "BEGIN;"
  scopeCheck "error"
    s!"(SELECT v::text FROM gql.request({sqlText divide}{supplied}) AS t(v numeric))"
    (.failed .zeroDivision)
  IO.println "ROLLBACK;"
  scopeCheck "restored"
    "(SELECT v::text FROM gql.request('RETURN $k AS v') AS t(v numeric))" success "7"
  scopeCheck "insert" (scopeDdl "USE lean_scope INSERT (:P {i:7}),(:P {i:9})") (.ok .omitted) "0"
  let stmt := "USE lean_scope MATCH (p:P) RETURN EXISTS { (q:P) WHERE q.i = p.i AND q.i = $k } AS a, p.i = $k AS b"
  scopeCheck "correlated"
    s!"(SELECT string_agg(a::text || '/' || b::text,',' ORDER BY a,b) FROM gql.request({sqlText stmt}) AS t(a boolean,b boolean))"
    success (String.intercalate "," ([9,7].map (scopeCorrelation [])))
  scopeCheck "empty"
    "(SELECT count(*)::text FROM gql.request('USE lean_scope MATCH (n:Missing) RETURN 1 AS v') AS t(v numeric))"
    empty "0"
  scopeCheck "warning"
    "(SELECT n::text FROM gql.request('RETURN COUNT(NULL) AS n') AS t(n bigint))"
    (.ok (.table .unit) [.nullEliminated]) "0"
  scopeCheck "precedence"
    "(SELECT count(*)::text FROM gql.request('RETURN COUNT(NULL) AS n LIMIT 0') AS t(n bigint))"
    (.ok (.table ⟨[("n","INTEGER")],[]⟩) [.nullEliminated]) "0"
  IO.println "BEGIN READ ONLY;"
  scopeCheck "readonly" (scopeDdl "DROP GRAPH lean_scope")
    (executeCatalog true initial.catalog [.drop name] .root).2.outcome
  IO.println "ROLLBACK;
BEGIN;"
  scopeCheck "pending" (scopeDdl "DROP GRAPH lean_scope")
    (scopeCatalog initial.catalog [.drop name]).outcome "0"
  IO.println "ROLLBACK;"
  let reverted := (scopeCatalog initial.catalog [.drop name]).terminate (some initial.catalog) true
  conversionCheck "scope hostrollback"
    "(SELECT count(*)::text FROM gql.graphs WHERE graph_name = 'lean_scope')"
    (sqlText (toString reverted.catalog.length))
  scopeCheck "drop" (scopeDdl "DROP GRAPH lean_scope")
    (scopeCatalog reverted.catalog [.drop name]).outcome "0"
  scopeCheck "close" (scopeDdl "SESSION CLOSE") (.ok .omitted) "0"
  scopeCheck "closed"
    "(SELECT v::text FROM gql.request('RETURN $k AS v') AS t(v numeric))"
    (.failed .syntax)
  IO.println "\\set VERBOSITY default
RESET client_min_messages;"

private def emitTypedComparisons : IO Unit := do
  IO.println "SELECT gql.request('CREATE GRAPH lean_typed ANY');
SELECT gql.request('USE lean_typed INSERT (:S {i:1})-[:R {x:1}]->(:M)-[:R {x:2}]->(:T {i:3})');
SELECT gql.request('USE lean_typed MATCH (s:S),(t:T) INSERT (s)-[:R {x:9}]->(t)');"
  emitSyntaxChecks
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
  IO.println "BEGIN;"
  emitArithmeticChecks
  IO.println "ROLLBACK;"
  IO.println "SELECT gql.request('DROP GRAPH lean_typed');"

private def emitSubtypeProbe : IO Unit := do
  let shapes : List (Nat × Bool) := [(1,false),(1,true),(2,false),(2,true)]
  for ((a, aNull), i) in shapes.zipIdx do
    for ((b, bNull), j) in shapes.zipIdx do
      for (items, witness) in (boundedBoolListProbes b).zipIdx do
        let src := if boundedBoolListAccepts a aNull items then 1 else 0
        let dst := if boundedBoolListAccepts b bNull items then 1 else 0
        IO.println s!"subtype|{i}|{j}|{witness}|{src}|{dst}"

def main (args : List String) : IO Unit := do
  if args == ["--subtype-probe"] then return ← emitSubtypeProbe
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
  emitExecutionChecks


#guard BindingOctets.encodedName "a𠮷" == [97, 240, 160, 174, 183]
#guard compare (BindingOctets.encodedName "é") (BindingOctets.encodedName "é") == .gt
#guard compare (BindingOctets.encodedName "é") (BindingOctets.encodedName "éa") == .lt
#guard compare (BindingOctets.encodedName "東") (BindingOctets.encodedName "𠮷") == .lt

example : bindingColumnIndex
    ([("A",0),("a",1),("aa",2),("é",3),("é",4),("東",5),("𠮷",6)] : FieldRow Nat)
    (fun a b => compare (BindingOctets.encodedName a) (BindingOctets.encodedName b))
    "é" = some 4 := by decide

example : bindingColumnIndex
    ([("a",0),("aa",1),("é",2),("é",3),("東",4),("𠮷",5)] : FieldRow Nat)
    (fun a b => compare (BindingOctets.encodedName a) (BindingOctets.encodedName b))
    "éa" = none := by decide
