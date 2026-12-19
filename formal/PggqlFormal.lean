import Std

namespace PggqlFormal

abbrev Id := Nat

structure Node where
  id : Id
  labels : List String := []
  deriving Repr, DecidableEq

structure Edge where
  id : Id
  src : Id
  dst : Id
  label : String
  directed : Bool := true
  deriving Repr, DecidableEq

/-- One caller-visible graph. Node IDs and edge IDs are unique in their respective lists. -/
structure Graph where
  nodes : List Node
  edges : List Edge
  deriving Repr

inductive Direction where
  | outgoing | incoming | anyDirected | anyDirection
  | undirected | outgoingOrUndirected | incomingOrUndirected
  deriving Repr, DecidableEq

inductive EdgePlacement where
  | forward | reverse | unoriented

def EdgePlacement.holds (e : Edge) (left right : Id) : EdgePlacement → Prop
  | .forward => e.directed = true ∧ (left, right) = (e.src, e.dst)
  | .reverse => e.directed = true ∧ (left, right) = (e.dst, e.src)
  | .unoriented => e.directed = false ∧
      ((left, right) = (e.src, e.dst) ∨ (left, right) = (e.dst, e.src))

instance (e : Edge) (left right : Id) (placement : EdgePlacement) :
    Decidable (placement.holds e left right) := by
  cases placement <;> unfold EdgePlacement.holds <;> infer_instance

/-- Allowed endpoint placements for the edge pattern alternatives (§16.7, §22.3). -/
def Direction.placements : Direction → List EdgePlacement
  | .outgoing => [.forward]
  | .incoming => [.reverse]
  | .anyDirected => [.forward, .reverse]
  | .anyDirection => [.forward, .reverse, .unoriented]
  | .undirected => [.unoriented]
  | .outgoingOrUndirected => [.forward, .unoriented]
  | .incomingOrUndirected => [.reverse, .unoriented]

def Direction.connects (dir : Direction) (e : Edge) (left right : Id) : Bool :=
  dir.placements.any fun placement => decide (placement.holds e left right)

theorem Direction.connects_iff {dir : Direction} {e : Edge} {left right : Id} :
    dir.connects e left right = true ↔
      ∃ placement ∈ dir.placements, placement.holds e left right := by
  simp [Direction.connects]

structure Hop where
  edge : Id
  target : Id
  deriving Repr, DecidableEq

structure Path where
  start : Id
  hops : List Hop := []
  deriving Repr, DecidableEq

def Path.finish (p : Path) : Id := (p.hops.getLast?.map Hop.target).getD p.start
def Path.length (p : Path) : Nat := p.hops.length
def Path.nodes (p : Path) : List Id := p.start :: p.hops.map Hop.target
def Path.edges (p : Path) : List Id := p.hops.map Hop.edge
def Path.push (p : Path) (e : Edge) (dest : Node) : Path :=
  { p with hops := p.hops ++ [⟨e.id, dest.id⟩] }
def Path.endpoints (p : Path) : Id × Id := (p.start, p.finish)

inductive Mode where
  | walk | trail | simple | acyclic
  deriving Repr, DecidableEq

def Mode.admits (mode : Mode) (p : Path) : Bool :=
  match mode with
  | .walk => true
  | .trail => decide p.edges.Nodup
  | .simple => decide p.nodes.dropLast.Nodup && (p.finish == p.start || decide p.nodes.Nodup)
  | .acyclic => decide p.nodes.Nodup

inductive Value where
  | node (id : Id)
  | edge (id : Id)
  | edgeGroup (ids : List Id)
  | null
  deriving Repr, DecidableEq

/-- Evaluate an already-specified scalar operation over one flat group, with fixed context. -/
def mapGroup (context : γ) (eval : γ → α → β) (members : List α) : List β :=
  members.map (eval context)

theorem getElem?_mapGroup (context : γ) (eval : γ → α → β) (members : List α) (i : Nat) :
    (mapGroup context eval members)[i]? = members[i]?.map (eval context) := by
  simp [mapGroup]

private def roundNearestEven (n step : Nat) : Nat :=
  let q := n / step
  let r := n % step
  (if 2 * r < step ∨ (2 * r = step ∧ q % 2 = 0) then q else q + 1) * step

private theorem roundNearestEven_error (n step : Nat) (positive : 0 < step) :
    2 * n ≤ 2 * roundNearestEven n step + step ∧
      2 * roundNearestEven n step ≤ 2 * n + step := by
  have hdiv := Nat.mod_add_div n step
  rw [Nat.mul_comm step (n / step)] at hdiv
  have hmod := Nat.mod_lt n positive
  unfold roundNearestEven
  dsimp only
  split
  · omega
  · rw [Nat.add_mul, Nat.one_mul]
    omega

/-- In-range natural-to-binary64 conversion (§4.16.5, §20.8). Model
nearest-even rounding on the binade's integer grid, not parsing or overflow. -/
def roundFloatNat (n : Nat) : Nat :=
  roundNearestEven n (2 ^ (n.log2 - 52))

theorem roundFloatNat_error (n : Nat) :
    2 * n ≤ 2 * roundFloatNat n + 2 ^ (n.log2 - 52) ∧
      2 * roundFloatNat n ≤ 2 * n + 2 ^ (n.log2 - 52) :=
  roundNearestEven_error n _ (Nat.two_pow_pos _)

abbrev Binding := List (String × Value)

def Binding.bind (b : Binding) (name : String) (value : Value) : Option Binding :=
  match b.lookup name with
  | none => some (b ++ [(name, value)])
  | some old => if old = value then some b else none

def Binding.bindOptional (b : Binding) (name : Option String) (value : Value) : Option Binding :=
  match name with
  | none => some b
  | some x => b.bind x value

/-- Combine consistent variable assignments (§16.4); each input has unique names. -/
def Binding.merge (left right : Binding) : Option Binding :=
  if right.all (fun (name, value) => (left.lookup name).all (· == value)) then
    some (left ++ right.filter (fun (name, _) => (left.lookup name).isNone))
  else none

theorem Binding.merge_isSome_iff {left right : Binding} :
    (left.merge right).isSome = true ↔
      ∀ entry ∈ right, ∀ old, left.lookup entry.1 = some old → old = entry.2 := by
  unfold Binding.merge
  split
  · rename_i agrees
    simp only [Option.isSome_some, true_iff]
    intro entry hmem old hlookup
    have h := List.all_eq_true.mp agrees entry hmem
    simpa [hlookup] using h
  · rename_i disagrees
    simp only [Option.isSome_none, Bool.false_eq_true, false_iff]
    intro agrees
    apply disagrees
    apply List.all_eq_true.mpr
    intro entry hmem
    cases hlookup : left.lookup entry.1 with
    | none => simp [hlookup]
    | some old => simp [hlookup, agrees entry hmem old hlookup]

structure NodeAtom where
  name : Option String := none
  label : Option String := none
  deriving Repr

def NodeAtom.matches (atom : NodeAtom) (n : Node) : Bool :=
  atom.label.all (fun label => n.labels.contains label)

structure EdgeAtom where
  direction : Direction := .outgoing
  name : Option String := none
  label : Option String := none
  deriving Repr

def EdgeAtom.matches (atom : EdgeAtom) (e : Edge) (left right : Id) : Bool :=
  atom.label.all (· == e.label) && atom.direction.connects e left right

/-- Enumerate each admissible edge/target pair once, even for an either-direction self-loop. -/
def oneHop (g : Graph) (atom : EdgeAtom) (p : Path) : List Path :=
  g.edges.flatMap fun e =>
    g.nodes.filterMap fun v =>
      if atom.matches e p.finish v.id then some (p.push e v) else none

/-- Enumerate concatenations of exactly `k` edge matches (§16.11, §22.3). -/
def repeatHops (g : Graph) (atom : EdgeAtom) : Nat → Path → List Path
  | 0, p => [p]
  | k + 1, p => (oneHop g atom p).flatMap (repeatHops g atom k)

inductive Quantifier where
  | single
  | bounded (lo hi : Nat)
  deriving Repr

def Quantifier.counts : Quantifier → List Nat
  | .single => [1]
  | .bounded lo hi => (List.range (hi + 1 - lo)).map (lo + ·)

def Quantifier.edgeValue (quantifier : Quantifier) (added : List Id) : Option Value :=
  match quantifier, added with
  | .single, [e] => some (.edge e)
  | .single, _ => none
  | .bounded .., _ => some (.edgeGroup added)

structure Term where
  atom : EdgeAtom
  quantifier : Quantifier := .single
  dest : NodeAtom := {}
  deriving Repr

inductive Selector where
  | all | allShortest | anyShortest
  | anyPaths (n : Nat) | shortest (n : Nat) | shortestGroups (n : Nat)
  deriving Repr

def Selector.isSelective : Selector → Bool
  | .all => false
  | _ => true

structure Pattern where
  start : NodeAtom := {}
  terms : List Term := []
  mode : Mode := .walk
  selector : Selector := .all
  deriving Repr

structure Match where
  path : Path
  binding : Binding
  deriving Repr, DecidableEq

def seedMatches (g : Graph) (atom : NodeAtom) : List Match :=
  g.nodes.filterMap fun n => do
    if !atom.matches n then none else
    let binding ← Binding.bindOptional [] atom.name (.node n.id)
    pure ⟨{ start := n.id }, binding⟩

def Term.finishBinding (term : Term) (m : Match) (path : Path) (dest : Node) : Option Binding := do
  if dest.id != path.finish || !term.dest.matches dest then none else
  let value ← term.quantifier.edgeValue (path.edges.drop m.path.length)
  let binding ← m.binding.bindOptional term.atom.name value
  binding.bindOptional term.dest.name (.node dest.id)

def matchTerm (g : Graph) (term : Term) (m : Match) : List Match :=
  term.quantifier.counts.flatMap fun k =>
    (repeatHops g term.atom k m.path).flatMap fun path =>
      g.nodes.filterMap fun dest =>
        (term.finishBinding m path dest).map fun binding => ⟨path, binding⟩

def shorterForPair (candidate other : Match) : Bool :=
  other.path.endpoints == candidate.path.endpoints && other.path.length < candidate.path.length

def allShortest (candidates : List Match) : List Match :=
  candidates.filter fun m => !(candidates.any (shorterForPair m))

/-- §22.4 GR 12–13. Input is deduplicated. Enumeration order resolves
UA005 and ties within a length. Counts have passed the range checks. -/
def selectByPair (candidates : List Match) (choose : List Match → List Match) : List Match :=
  (candidates.map (·.path.endpoints)).eraseDups.flatMap fun pair =>
    choose (candidates.filter (·.path.endpoints == pair))

def Selector.select (selector : Selector) (candidates : List Match) : List Match :=
  match selector with
  | .all => candidates
  | .allShortest => PggqlFormal.allShortest candidates
  | .anyShortest => (PggqlFormal.allShortest candidates).eraseDupsBy (fun a b =>
      a.path.endpoints == b.path.endpoints)
  | .anyPaths n => selectByPair candidates (·.take n)
  | .shortest n => selectByPair candidates fun part =>
      part.zipIdx.filterMap fun (m, i) =>
        let shorter := part.filter (shorterForPair m)
        let earlier := (part.take i).filter (·.path.length == m.path.length)
        if shorter.length + earlier.length < n then some m else none
  | .shortestGroups n => candidates.filter fun m =>
      let shorter := candidates.filter (shorterForPair m)
      ((shorter.map (·.path.length)).eraseDups.length < n)

theorem shortestGroups_one (xs : List Match) :
    Selector.select (.shortestGroups 1) xs = allShortest xs := by
  unfold Selector.select allShortest
  apply List.filter_congr
  intro m _
  have empty (ns : List Nat) : ns.eraseDups = [] ↔ ns = [] := by
    cases ns <;> simp [List.eraseDups_cons]
  apply Bool.eq_iff_iff.mpr
  simp [Nat.lt_one_iff, empty]

/-- The distinct match key is the full path and bindings, not the projected row.
Binding order is fixed by the pattern, independent of how the hops split across terms. -/
def matchPattern (g : Graph) (pattern : Pattern) (differentEdges : Bool := false)
    (inlineFilter : Match → Option Bool := fun _ => some true) : List Match :=
  let candidates := pattern.terms.foldl
    (fun rows term => rows.flatMap (matchTerm g term)) (seedMatches g pattern.start)
  let eligible := candidates.filter fun m =>
    pattern.mode.admits m.path && (!differentEdges || Mode.trail.admits m.path) &&
      inlineFilter m == some true
  pattern.selector.select (eligible.eraseDupsBy (fun a b => decide (a = b)))

/-- Alternatives sharing only their endpoint bindings. Match each entire
    branch before taking the set or multiset union of its path witnesses. -/
def matchPathAlternatives (g : Graph) (branches : List Pattern) (multiset : Bool) : List Path :=
  let paths := branches.flatMap fun branch => (matchPattern g branch).map (·.path)
  if multiset then paths else paths.eraseDups

theorem multisetAlternatives_append (g : Graph) (a b : List Pattern) :
    matchPathAlternatives g (a ++ b) true =
    matchPathAlternatives g a true ++ matchPathAlternatives g b true := by
  simp [matchPathAlternatives]

structure ClauseMatch where
  paths : List Path
  binding : Binding
  deriving Repr, DecidableEq

/-- Combine compatible path matches, enforcing the match mode on the joint witness (§16.4). -/
def joinMatches (left : List ClauseMatch) (right : List Match)
    (differentEdges : Bool) : List ClauseMatch :=
  left.flatMap fun l =>
    right.filterMap fun r => do
      let paths := l.paths ++ [r.path]
      if differentEdges && !(decide (paths.flatMap Path.edges).Nodup) then none else
      let binding ← l.binding.merge r.binding
      pure ⟨paths, binding⟩

/-- `none` rejects the §16.4 `DIFFERENT EDGES`/selector combination after prefix
normalization. Other syntax and binding rules are assumed checked. -/
def matchClause (g : Graph) (patterns : List Pattern) (differentEdges : Bool := false) :
    Option (List ClauseMatch) :=
  if differentEdges && patterns.length > 1 && patterns.any (·.selector.isSelective) then none
  else some (patterns.foldl
    (fun rows p => joinMatches rows (matchPattern g p differentEdges) differentEdges) [⟨[], []⟩])

structure MatchStep where
  patterns : List Pattern
  differentEdges : Bool := false
  optional : Bool := false
  whereClause : Binding → ClauseMatch → Option Bool := fun _ _ => some true

structure WorkingMatch where
  paths : List (Option Path)
  binding : Binding
  deriving Repr, DecidableEq

/-- The unit binding table has one row with no fields (§4.3.6). -/
def unitWorkingTable : List WorkingMatch := [⟨[], []⟩]

/-- Reorder the whole working table before discarding a prefix and taking a page (§14.9). -/
def pageRows (rows : List α) (order : Option (α → α → Bool)) (offset : Nat)
    (limit : Option Nat) : List α :=
  let ordered := match order with
    | none => rows
    | some le => rows.mergeSort le
  let rest := ordered.drop offset
  match limit with
  | none => rest
  | some n => rest.take n

theorem pageRows_orderOnly_perm (rows : List α) (order : α → α → Bool) :
    (pageRows rows (some order) 0 none).Perm rows := by
  simpa [pageRows] using List.mergeSort_perm rows order

theorem pageRows_limit (rows : List α) (order : Option (α → α → Bool)) (offset limit : Nat) :
    (pageRows rows order offset (some limit)).length ≤ limit := by
  simp [pageRows, Nat.min_le_left]

theorem pageRows_sorted (rows : List α) (le : α → α → Bool) (offset : Nat) (limit : Option Nat)
    (trans : ∀ a b c, le a b = true → le b c = true → le a c = true)
    (total : ∀ a b, (le a b || le b a) = true) :
    (pageRows rows (some le) offset limit).Pairwise (fun a b => le a b = true) := by
  have remaining := (List.pairwise_mergeSort trans total rows).drop (i := offset)
  cases limit with
  | none => exact remaining
  | some n => exact remaining.take (i := n)

theorem pageRows_unit (order : Option (WorkingMatch → WorkingMatch → Bool)) (offset : Nat)
    (limit : Option Nat) :
    pageRows unitWorkingTable order offset limit =
      if offset = 0 ∧ limit ≠ some 0 then unitWorkingTable else [] := by
  cases limit with
  | none => cases order <;> cases offset <;> simp [pageRows, unitWorkingTable]
  | some limit => cases order <;> cases offset <;> cases limit <;> simp [pageRows, unitWorkingTable]

/-- Non-aggregating `RETURN ALL` projects each incoming row (§14.11).
The caller supplies the evaluation of the return items. -/
def returnAll (incoming : List WorkingMatch) (project : WorkingMatch → α) : List α :=
  incoming.map project

theorem returnAll_cardinality (incoming : List WorkingMatch) (project : WorkingMatch → α) :
    (returnAll incoming project).length = incoming.length := by
  simp [returnAll]

/-- Default `TRIM` removes only U+0020 from both ends of a string (§20.24). -/
def trimSpaces (input : List Char) : List Char :=
  ((input.dropWhile (· == ' ')).reverse.dropWhile (· == ' ')).reverse

theorem trimSpaces_length_le (input : List Char) : (trimSpaces input).length ≤ input.length := by
  have left := (List.dropWhile_sublist (l := input) (· == ' ')).length_le
  have right := (List.dropWhile_sublist (l := (input.dropWhile (· == ' ')).reverse)
    (· == ' ')).length_le
  simpa [trimSpaces] using Nat.le_trans right (by simpa using left)

/-- `LEFT` and `RIGHT` with nonnegative integer counts operate on characters (§20.24). -/
def leftCharacters (input : List Char) (count : Nat) : List Char :=
  input.take count

def rightCharacters (input : List Char) (count : Nat) : List Char :=
  (input.reverse.take count).reverse

theorem sliceCharacters_length (input : List Char) (count : Nat) :
    (leftCharacters input count).length = min count input.length ∧
      (rightCharacters input count).length = min count input.length := by
  simp [leftCharacters, rightCharacters]

/-- Lexicographic Unicode scalar order, choosing UCS_BASIC and no padding (§19.3, §22.14). -/
def compareCharacters : List Char → List Char → Ordering
  | [], [] => .eq
  | [], _ :: _ => .lt
  | _ :: _, [] => .gt
  | a :: as, b :: bs =>
    match compare a.toNat b.toNat with
    | .eq => compareCharacters as bs
    | ord => ord

theorem compareCharacters_self (xs : List Char) : compareCharacters xs xs = .eq := by
  induction xs with
  | nil => rfl
  | cons _ _ ih => simp [compareCharacters, ih]

/-- False precedes True, and null operands yield Unknown (§19.3). -/
def compareBooleans : Option Bool → Option Bool → Option Ordering
  | some false, some true => some .lt
  | some true, some false => some .gt
  | some _, some _ => some .eq
  | _, _ => none

/-- Integer addition propagates a null operand (§20.21), ignoring finite precision here. -/
def addNullable (left right : Option Int) : Option Int := do
  pure ((← left) + (← right))

theorem addNullable_eq_none (left right : Option Int) :
    addNullable left right = none ↔ left = none ∨ right = none := by
  cases left <;> cases right <;> simp [addNullable]

/-- Boolean conjunction uses three-valued logic (§20.20). -/
def andNullable : Option Bool → Option Bool → Option Bool
  | some false, _ | _, some false => some false
  | some true, some true => some true
  | _, _ => none

theorem andNullable_false (input : Option Bool) :
    andNullable (some false) input = some false ∧ andNullable input (some false) = some false := by
  rcases input with _ | (_ | _) <;> decide

/-- Boolean negation preserves unknown (§20.20). -/
def notNullable (input : Option Bool) : Option Bool :=
  input.map not

/-- Boolean disjunction uses three-valued logic (§20.20). -/
def orNullable : Option Bool → Option Bool → Option Bool
  | some true, _ | _, some true => some true
  | some false, some false => some false
  | _, _ => none

/-- A Boolean truth test compares truth values, including unknown, with no unknown result (§20.20). -/
def truthTest (actual expected : Option Bool) (negated : Bool := false) : Bool :=
  (actual == expected) != negated

/-- The declared column names, not the rows, determine star expansion (§14.11). -/
def returnStarNames (declared : List String) : List String :=
  declared.eraseDups.mergeSort (fun a b => decide (a ≤ b))

theorem returnStarNames_ordered (declared : List String) :
    (returnStarNames declared).Pairwise (· ≤ ·) := by
  simpa only [returnStarNames, decide_eq_true_eq] using
    List.pairwise_mergeSort (le := fun (a b : String) => decide (a ≤ b))
      (by
        intro a b c hab hbc
        exact decide_eq_true (String.le_trans (of_decide_eq_true hab) (of_decide_eq_true hbc)))
      (by
        intro a b
        rcases String.le_total a b with h | h <;> simp [h])
      declared.eraseDups

/-- Project the named element columns. An absent field is not a bound NULL. -/
def returnStar (declared : List String) (incoming : List WorkingMatch) (distinct : Bool := false) :
    Option (List String × List (List Value)) := do
  let names := returnStarNames declared
  if names.isEmpty then none else
    let rows ← incoming.mapM (fun row => names.mapM (fun name => row.binding.lookup name))
    pure (names, if distinct then rows.eraseDups else rows)

theorem returnStar_typed_empty (declared : List String) (distinct : Bool)
    (h : returnStarNames declared ≠ []) :
    returnStar declared [] distinct = some (returnStarNames declared, []) := by
  simp [returnStar, List.isEmpty_iff, h]

private def qualifyMatch (step : MatchStep) (prior : Binding) (current : ClauseMatch) :
    Option Binding := do
  let merged ← prior.merge current.binding
  let ambient := prior.filter fun (name, _) => (current.binding.lookup name).isNone
  if step.whereClause ambient current = some true then some merged else none

/-- Fixed candidates bind material elements. A shared NULL cannot join one
of those elements (ISO §4.3, §4.4.5, §16.3). -/
theorem Binding.merge_rejects_null {prior candidate : Binding} {name : String} {value : Value}
    (hprior : prior.lookup name = some .null) (hvalue : value ≠ .null)
    (hcurrent : (name, value) ∈ candidate) : prior.merge candidate = none := by
  cases h : prior.merge candidate with
  | none => rfl
  | some merged =>
    have hs : (prior.merge candidate).isSome = true := by simp [h]
    exact False.elim (hvalue ((Binding.merge_isSome_iff.mp hs) _ hcurrent _ hprior).symm)

private def Pattern.names (p : Pattern) : List String :=
  p.start.name.toList ++ p.terms.flatMap (fun t => t.atom.name.toList ++ t.dest.name.toList)

def Binding.nullExtend (prior : Binding) (names : List String) : Binding :=
  prior ++ (names.eraseDups.filter (fun n => (prior.lookup n).isNone)).map (fun n => (n, .null))

theorem Binding.lookup_nullExtend (prior : Binding) (names : List String)
    (name : String) (value : Value) (h : prior.lookup name = some value) :
    (prior.nullExtend names).lookup name = some value := by
  simp [Binding.nullExtend, List.lookup_append, h]

private def qualifyingRows (step : MatchStep) (prior : WorkingMatch) (candidates : List ClauseMatch) :
    List WorkingMatch :=
  candidates.filterMap fun current => do
    let binding ← qualifyMatch step prior.binding current
    pure ⟨prior.paths ++ current.paths.map some, binding⟩

def extendMatchRow (step : MatchStep) (prior : WorkingMatch) (candidates : List ClauseMatch) :
    List WorkingMatch :=
  match qualifyingRows step prior candidates with
  | [] =>
    if step.optional then
      [⟨prior.paths ++ List.replicate step.patterns.length none,
        prior.binding.nullExtend (step.patterns.flatMap Pattern.names)⟩]
    else []
  | rows => rows

theorem extendOptionalRow_length (step : MatchStep) (prior : WorkingMatch)
    (candidates : List ClauseMatch) (h : step.optional = true) :
    (extendMatchRow step prior candidates).length =
      max 1 (qualifyingRows step prior candidates).length := by
  unfold extendMatchRow
  cases qualifyingRows step prior candidates <;> simp [h, Nat.max_eq_right]

theorem extendOptionalRow_no_true (step : MatchStep) (prior : WorkingMatch)
    (candidates : List ClauseMatch) (hoptional : step.optional = true)
    (hwhere : ∀ current ∈ candidates, ∀ merged, prior.binding.merge current.binding = some merged →
      step.whereClause (prior.binding.filter fun (name, _) => (current.binding.lookup name).isNone)
        current ≠ some true) :
    extendMatchRow step prior candidates =
      [⟨prior.paths ++ List.replicate step.patterns.length none,
        prior.binding.nullExtend (step.patterns.flatMap Pattern.names)⟩] := by
  have empty : qualifyingRows step prior candidates = [] := by
    apply List.filterMap_eq_nil_iff.mpr
    intro current hmem
    cases hmerge : prior.binding.merge current.binding with
    | none => simp [qualifyMatch, hmerge]
    | some merged => simp [qualifyMatch, hmerge, hwhere current hmem merged hmerge]
  simp [extendMatchRow, empty, hoptional]

/-- Join shared names, then qualify fixed non-selective candidates in the
unshadowed ambient bindings (§14.3, §14.4, §16.3, §16.13). Preserve an empty input
bag, and treat repeated input rows independently including optional misses. -/
def extendMatchRows (step : MatchStep) (incoming : List WorkingMatch) (candidates : List ClauseMatch) :
    List WorkingMatch :=
  incoming.flatMap fun prior => extendMatchRow step prior candidates

theorem extendMatchRows_append (step : MatchStep) (a b : List WorkingMatch)
    (candidates : List ClauseMatch) :
    extendMatchRows step (a ++ b) candidates =
      extendMatchRows step a candidates ++ extendMatchRows step b candidates := by
  simp [extendMatchRows]

theorem extendMatchRows_page_unit (step : MatchStep) (candidates : List ClauseMatch)
    (order : Option (WorkingMatch → WorkingMatch → Bool)) (offset : Nat) (limit : Option Nat) :
    extendMatchRows step (pageRows unitWorkingTable order offset limit) candidates =
      if offset = 0 ∧ limit ≠ some 0 then extendMatchRow step ⟨[], []⟩ candidates else [] := by
  rw [pageRows_unit]
  split <;> simp [extendMatchRows, unitWorkingTable]

private def fixedCandidates (g : Graph) (step : MatchStep) : Option (List ClauseMatch) :=
  let unsupported := step.patterns.any fun p =>
    p.selector.isSelective || p.terms.any fun t => match t.quantifier with
      | .single => false
      | .bounded .. => true
  if unsupported then none else matchClause g step.patterns step.differentEdges

/-- A fixed graph pattern witnesses EXISTS if a qualifying match shares
the inherited bindings (ISO §16.3, §19.4). -/
def existsFixedMatch (g : Graph) (ambient : Binding) (step : MatchStep) : Option Bool := do
  let candidates ← fixedCandidates g step
  pure (candidates.any (fun candidate => (qualifyMatch step ambient candidate).isSome))

def matchChainFrom (g : Graph) (incoming : List WorkingMatch) (steps : List MatchStep) :
    Option (List WorkingMatch) :=
  steps.foldlM (fun incoming step => do
    let candidates ← fixedCandidates g step
    pure (extendMatchRows step incoming candidates)) incoming

def matchChain (g : Graph) (steps : List MatchStep) : Option (List WorkingMatch) :=
  matchChainFrom g unitWorkingTable steps

/-- A standalone `WHERE` keeps just the rows whose condition is True (§16.13). -/
def selectWhere (rows : List α) (condition : α → Option Bool) : List α :=
  rows.filter (fun row => condition row == some true)

theorem selectWhere_eq_nil_iff (rows : List α) (condition : α → Option Bool) :
    selectWhere rows condition = [] ↔ ∀ row ∈ rows, condition row ≠ some true := by
  simp [selectWhere, List.filter_eq_nil_iff]

theorem selectWhere_not (rows : List α) (condition : α → Option Bool) :
    selectWhere rows (fun row => notNullable (condition row)) =
      rows.filter (fun row => condition row == some false) := by
  apply List.filter_congr
  intro row _
  rcases h : condition row with _ | (_ | _) <;> simp [notNullable, h]

/-- `IS NOT TRUE`, unlike `NOT`, keeps all rows excluded by the original condition. -/
theorem selectWhere_isNotTrue (rows : List α) (condition : α → Option Bool) :
    (selectWhere rows condition).length +
      (selectWhere rows (fun row => some (truthTest (condition row) (some true) true))).length =
    rows.length := by
  induction rows with
  | nil => rfl
  | cons row rest ih =>
    rcases h : condition row with _ | (_ | _) <;>
      simp [selectWhere, truthTest, h] at ih ⊢ <;> omega

/-- Leading `OPTIONAL MATCH` has one empty input binding (§14.4, §16.3).
An absent inner row represents null for every newly introduced variable. -/
def optionalMatchClause (g : Graph) (patterns : List Pattern)
    (differentEdges : Bool := false) (whereClause : ClauseMatch → Option Bool := fun _ => some true) :
    Option (List (Option ClauseMatch)) :=
  (matchClause g patterns differentEdges).map fun rows =>
    match selectWhere rows whereClause with
    | [] => [none]
    | kept => kept.map some

theorem optionalMatchClause_no_true (g : Graph) (patterns : List Pattern)
    (differentEdges : Bool) (condition : ClauseMatch → Option Bool) (rows : List ClauseMatch)
    (hmatch : matchClause g patterns differentEdges = some rows)
    (hwhere : ∀ row ∈ rows, condition row ≠ some true) :
    optionalMatchClause g patterns differentEdges condition = some [none] := by
  simp [optionalMatchClause, hmatch, (selectWhere_eq_nil_iff rows condition).mpr hwhere]

/-! Relational characterization of the bounded traversal, independent of list order. -/

inductive Reaches (g : Graph) (atom : EdgeAtom) : Path → Nat → Path → Prop where
  | zero (p : Path) : Reaches g atom p 0 p
  | step {k : Nat} {p q : Path} {e : Edge} {v : Node} :
      e ∈ g.edges → v ∈ g.nodes → atom.matches e p.finish v.id = true →
      Reaches g atom (p.push e v) k q → Reaches g atom p (k + 1) q

theorem mem_oneHop_iff {g : Graph} {atom : EdgeAtom} {p q : Path} :
    q ∈ oneHop g atom p ↔ ∃ e ∈ g.edges, ∃ v ∈ g.nodes,
      atom.matches e p.finish v.id = true ∧ p.push e v = q := by
  simp [oneHop]

theorem mem_repeatHops_iff {g : Graph} {atom : EdgeAtom} {p q : Path} {k : Nat} :
    q ∈ repeatHops g atom k p ↔ Reaches g atom p k q := by
  induction k generalizing p with
  | zero =>
    constructor
    · intro h
      have eq : q = p := by simpa [repeatHops] using h
      subst q
      exact .zero p
    · intro h
      cases h
      simp [repeatHops]
  | succ k ih =>
    constructor
    · intro h
      obtain ⟨mid, hm, hq⟩ := List.mem_flatMap.mp h
      obtain ⟨e, he, v, hv, ha, rfl⟩ := mem_oneHop_iff.mp hm
      exact .step he hv ha (ih.mp hq)
    · intro h
      cases h with
      | step he hv ha hq =>
        exact List.mem_flatMap.mpr ⟨_, mem_oneHop_iff.mpr ⟨_, he, _, hv, ha, rfl⟩, ih.mpr hq⟩

theorem Reaches.length_eq {g : Graph} {atom : EdgeAtom} {p q : Path} {k : Nat}
    (h : Reaches g atom p k q) : q.length = p.length + k := by
  induction h with
  | zero => rfl
  | step _ _ _ _ ih => simp [Path.push, Path.length] at ih ⊢; omega

theorem mem_bounded_counts_iff {lo hi k : Nat} :
    k ∈ (Quantifier.bounded lo hi).counts ↔ lo ≤ k ∧ k ≤ hi := by
  simp only [Quantifier.counts, List.mem_map, List.mem_range]
  constructor
  · rintro ⟨i, hi', rfl⟩
    omega
  · intro h
    exact ⟨k - lo, by omega, by omega⟩

theorem matchTerm_bounded_length {g : Graph} {term : Term} {before after : Match}
    {lo hi : Nat} (bounds : term.quantifier = .bounded lo hi)
    (h : after ∈ matchTerm g term before) :
    ∃ k, lo ≤ k ∧ k ≤ hi ∧ after.path.length = before.path.length + k := by
  obtain ⟨k, hk, h⟩ := List.mem_flatMap.mp h
  obtain ⟨p, hp, h⟩ := List.mem_flatMap.mp h
  obtain ⟨_, _, h⟩ := List.mem_filterMap.mp h
  obtain ⟨b, _, h⟩ := Option.map_eq_some_iff.mp h
  cases h
  rw [bounds, mem_bounded_counts_iff] at hk
  exact ⟨k, hk.1, hk.2, (mem_repeatHops_iff.mp hp).length_eq⟩

theorem trail_iff_nodup_edges {p : Path} : Mode.trail.admits p = true ↔ p.edges.Nodup := by
  simp [Mode.admits]

theorem mem_allShortest_iff {m : Match} {candidates : List Match} :
    m ∈ allShortest candidates ↔ m ∈ candidates ∧
      ∀ candidate ∈ candidates, candidate.path.endpoints = m.path.endpoints →
        m.path.length ≤ candidate.path.length := by
  simp [allShortest, shorterForPair, Nat.not_lt]

/-!
## Path Mode Inclusion Hierarchy (§16.6, §22.3)

Proves the mode inclusion laws for `Mode.admits`:
- Every path is admitted by `Mode.walk` (`Mode.walk_admits`).
- Every `Mode.acyclic` path is admitted by `Mode.simple` (`Mode.acyclic_implies_simple`).
- An open `Mode.simple` path (`p.finish ≠ p.start`) is `Mode.acyclic` (`Mode.simple_open_iff_acyclic`).
-/

theorem Mode.walk_admits (p : Path) : Mode.walk.admits p = true := rfl

theorem mem_of_mem_dropLast {α : Type} :
    ∀ {x : α} {xs : List α}, x ∈ xs.dropLast → x ∈ xs
  | _, [], h => False.elim (List.not_mem_nil h)
  | _, [_], h => False.elim (List.not_mem_nil h)
  | _, a :: b :: rest, h => by
    simp only [List.dropLast, List.mem_cons] at h
    rcases h with rfl | htail
    · exact List.mem_cons_self ..
    · exact List.mem_cons_of_mem a (@mem_of_mem_dropLast α _ (b :: rest) htail)

theorem nodup_dropLast_of_nodup {α : Type} :
    ∀ {xs : List α}, xs.Nodup → xs.dropLast.Nodup
  | [], _ => List.Pairwise.nil
  | [_], _ => List.Pairwise.nil
  | _ :: _ :: _, List.Pairwise.cons hhead htail =>
    List.Pairwise.cons
      (fun y hy => hhead y (mem_of_mem_dropLast hy))
      (nodup_dropLast_of_nodup htail)

theorem Mode.acyclic_implies_simple {p : Path}
    (h : Mode.acyclic.admits p = true) :
    Mode.simple.admits p = true := by
  simp only [Mode.admits, decide_eq_true_eq] at h
  simp only [Mode.admits, Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq]
  exact ⟨nodup_dropLast_of_nodup h, Or.inr h⟩

theorem Mode.simple_open_iff_acyclic {p : Path} (hopen : p.finish ≠ p.start) :
    Mode.simple.admits p = true ↔ Mode.acyclic.admits p = true := by
  constructor
  · intro h
    have hfalse : (p.finish == p.start) = false := beq_false_of_ne hopen
    simp only [Mode.admits, hfalse, Bool.false_or, Bool.and_eq_true] at h
    simpa [Mode.admits] using h.2
  · exact Mode.acyclic_implies_simple

/-!
## Pattern Matching: Label Expression Algebra & Edge Direction Reversal (§16.7, §16.8, §22.5)

Formalizes ISO GQL label expressions (`:`, `&`, `|`, `!`, `%`) evaluated against
element label lists, proving commutativity, associativity, double negation, and
De Morgan laws, plus `Direction.flip` endpoint reversal symmetry used by
reverse-scan planner rewrites.
-/

inductive LabelExpr where
  | wildcard
  | label (name : String)
  | conj (left right : LabelExpr)
  | disj (left right : LabelExpr)
  | neg (inner : LabelExpr)
  deriving Repr, DecidableEq

def LabelExpr.matches (expr : LabelExpr) (labels : List String) : Bool :=
  match expr with
  | .wildcard => !labels.isEmpty
  | .label name => labels.contains name
  | .conj a b => a.matches labels && b.matches labels
  | .disj a b => a.matches labels || b.matches labels
  | .neg a => !(a.matches labels)

theorem LabelExpr.conj_comm (a b : LabelExpr) (labels : List String) :
    (LabelExpr.conj a b).matches labels = (LabelExpr.conj b a).matches labels := by
  simp [LabelExpr.matches, Bool.and_comm]

theorem LabelExpr.disj_comm (a b : LabelExpr) (labels : List String) :
    (LabelExpr.disj a b).matches labels = (LabelExpr.disj b a).matches labels := by
  simp [LabelExpr.matches, Bool.or_comm]

theorem LabelExpr.conj_assoc (a b c : LabelExpr) (labels : List String) :
    (LabelExpr.conj (LabelExpr.conj a b) c).matches labels =
      (LabelExpr.conj a (LabelExpr.conj b c)).matches labels := by
  simp [LabelExpr.matches, Bool.and_assoc]

theorem LabelExpr.disj_assoc (a b c : LabelExpr) (labels : List String) :
    (LabelExpr.disj (LabelExpr.disj a b) c).matches labels =
      (LabelExpr.disj a (LabelExpr.disj b c)).matches labels := by
  simp [LabelExpr.matches, Bool.or_assoc]

theorem LabelExpr.neg_neg (a : LabelExpr) (labels : List String) :
    (LabelExpr.neg (LabelExpr.neg a)).matches labels = a.matches labels := by
  simp [LabelExpr.matches]

theorem LabelExpr.deMorgan_conj (a b : LabelExpr) (labels : List String) :
    (LabelExpr.neg (LabelExpr.conj a b)).matches labels =
      (LabelExpr.disj (LabelExpr.neg a) (LabelExpr.neg b)).matches labels := by
  simp [LabelExpr.matches, Bool.not_and]

theorem LabelExpr.deMorgan_disj (a b : LabelExpr) (labels : List String) :
    (LabelExpr.neg (LabelExpr.disj a b)).matches labels =
      (LabelExpr.conj (LabelExpr.neg a) (LabelExpr.neg b)).matches labels := by
  simp [LabelExpr.matches, Bool.not_or]

def Direction.flip : Direction → Direction
  | .outgoing => .incoming
  | .incoming => .outgoing
  | .anyDirected => .anyDirected
  | .anyDirection => .anyDirection
  | .undirected => .undirected
  | .outgoingOrUndirected => .incomingOrUndirected
  | .incomingOrUndirected => .outgoingOrUndirected

theorem Direction.flip_flip (d : Direction) : d.flip.flip = d := by
  cases d <;> rfl

theorem EdgePlacement.holds_unoriented_swap (e : Edge) (u v : Id) :
    decide (EdgePlacement.holds e v u .unoriented) =
      decide (EdgePlacement.holds e u v .unoriented) := by
  apply decide_eq_decide.mpr
  simp [EdgePlacement.holds, Prod.ext_iff, and_comm, or_comm]

theorem Direction.connects_flip (dir : Direction) (e : Edge) (u v : Id) :
    dir.flip.connects e v u = dir.connects e u v := by
  have hun : decide (EdgePlacement.holds e v u .unoriented) =
      decide (EdgePlacement.holds e u v .unoriented) :=
    EdgePlacement.holds_unoriented_swap e u v
  have hfr : decide (EdgePlacement.holds e v u .reverse) =
      decide (EdgePlacement.holds e u v .forward) := by
    apply decide_eq_decide.mpr
    simp [EdgePlacement.holds, Prod.ext_iff, and_comm]
  have hrf : decide (EdgePlacement.holds e v u .forward) =
      decide (EdgePlacement.holds e u v .reverse) := by
    apply decide_eq_decide.mpr
    simp [EdgePlacement.holds, Prod.ext_iff, and_comm]
  cases dir <;>
    simp only [Direction.flip, Direction.connects, Direction.placements, List.any_cons,
      List.any_nil, Bool.or_false, hun, hfr, hrf]
  · cases decide (EdgePlacement.holds e u v .forward) <;>
      cases decide (EdgePlacement.holds e u v .reverse) <;> rfl
  · cases decide (EdgePlacement.holds e u v .forward) <;>
      cases decide (EdgePlacement.holds e u v .reverse) <;>
      cases decide (EdgePlacement.holds e u v .unoriented) <;> rfl

theorem EdgeAtom.matches_flip (atom : EdgeAtom) (e : Edge) (u v : Id) :
    ({ atom with direction := atom.direction.flip } : EdgeAtom).matches e v u =
      atom.matches e u v := by
  simp [EdgeAtom.matches, Direction.connects_flip]

/-!
## Scalar projection of §§22.18–22.20

This finite fragment abstracts decimal precision and excludes structured
types. `incompatible` signals failed static combination within a pair.
A closed union retains separate partitions. Open ANY is outside this model.
-/

inductive ScalarType where
  | nullType
  | boolType
  | int32Type
  | int64Type
  | decimalType
  | float64Type
  | stringType
  | bytesType
  | dateType
  | timeType
  | timetzType
  | datetimeType
  | datetimetzType
  | dayTimeType
  | yearMonthType
  | incompatible
  deriving Repr, DecidableEq

def ScalarType.isNumeric : ScalarType → Bool
  | .int32Type | .int64Type | .decimalType | .float64Type => true
  | _ => false

def ScalarType.numericRank : ScalarType → Nat
  | .int32Type => 1
  | .int64Type => 2
  | .decimalType => 3
  | .float64Type => 4
  | _ => 0

def ScalarType.fromNumericRank : Nat → ScalarType
  | 1 => .int32Type
  | 2 => .int64Type
  | 3 => .decimalType
  | 4 => .float64Type
  | _ => .incompatible

def ScalarType.commonType (a b : ScalarType) : ScalarType :=
  match a, b with
  | .nullType, t => t
  | t, .nullType => t
  | .timeType, .timetzType | .timetzType, .timeType => .timetzType
  | .datetimeType, .datetimetzType | .datetimetzType, .datetimeType => .datetimetzType
  | _, _ =>
    if a = b then
      a
    else if a.isNumeric && b.isNumeric then
      ScalarType.fromNumericRank (Nat.max a.numericRank b.numericRank)
    else
      .incompatible

theorem ScalarType.commonType_idem (t : ScalarType) :
    ScalarType.commonType t t = t := by
  cases t <;> rfl

theorem ScalarType.commonType_null_left (t : ScalarType) :
    ScalarType.commonType .nullType t = t := by
  cases t <;> rfl

theorem ScalarType.commonType_null_right (t : ScalarType) :
    ScalarType.commonType t .nullType = t := by
  cases t <;> rfl

theorem ScalarType.commonType_comm (a b : ScalarType) :
    ScalarType.commonType a b = ScalarType.commonType b a := by
  cases a <;> cases b <;> rfl

theorem ScalarType.commonType_assoc (a b c : ScalarType) :
    ScalarType.commonType (ScalarType.commonType a b) c =
      ScalarType.commonType a (ScalarType.commonType b c) := by
  cases a <;> cases b <;> cases c <;> rfl

theorem ScalarType.commonType_numeric_closed (a b : ScalarType)
    (ha : a.isNumeric = true) (hb : b.isNumeric = true) :
    (ScalarType.commonType a b).isNumeric = true := by
  cases a <;> cases b <;> first | contradiction | rfl

/-- Order on material representatives, with decimal represented by the
unbounded exact type. Smaller exact widths precede wider widths. -/
def ScalarType.rank : ScalarType → Nat
  | .nullType => 0
  | .boolType => 1
  | .int32Type => 2
  | .int64Type => 3
  | .decimalType => 4
  | .float64Type => 5
  | .stringType => 6
  | .bytesType => 7
  | .dateType => 8
  | .timeType => 9
  | .timetzType => 10
  | .datetimeType => 11
  | .datetimetzType => 12
  | .dayTimeType => 13
  | .yearMonthType => 14
  | .incompatible => 15

def orderedTypes (ts : List ScalarType) : List ScalarType :=
  ts.eraseDups.mergeSort (fun a b => decide (a.rank ≤ b.rank))

theorem orderedTypes_perm (ts : List ScalarType) :
    (orderedTypes ts).Perm ts.eraseDups := List.mergeSort_perm _ _

theorem orderedTypes_sorted (ts : List ScalarType) :
    (orderedTypes ts).Pairwise (fun a b => a.rank ≤ b.rank) := by
  simpa only [orderedTypes, decide_eq_true_eq] using
    List.pairwise_mergeSort (le := fun (a b : ScalarType) => decide (a.rank ≤ b.rank))
      (by intro a b c h k; exact decide_eq_true (Nat.le_trans (of_decide_eq_true h) (of_decide_eq_true k)))
      (by intro a b; rcases Nat.le_total a.rank b.rank with h|h <;> simp [h]) ts.eraseDups

private theorem dedup_spec (ts : List ScalarType) :
    ts.eraseDups.Nodup ∧ ∀ x, x ∈ ts.eraseDups ↔ x ∈ ts := by
  cases ts with
  | nil => simp
  | cons a rest =>
    obtain ⟨nd, eq⟩ := dedup_spec (rest.filter fun b => !(b == a))
    rw [List.eraseDups_cons, List.nodup_cons]
    refine ⟨⟨?_, nd⟩, ?_⟩
    · simp [eq]
    · intro x
      by_cases h : x = a <;> simp [eq, h]
termination_by ts.length
decreasing_by exact Nat.lt_succ_of_le (List.length_filter_le _ _)

theorem orderedTypes_once (ts : List ScalarType) :
    (orderedTypes ts).Nodup ∧ ∀ x, x ∈ orderedTypes ts ↔ x ∈ ts := by
  obtain ⟨nd, eq⟩ := dedup_spec ts
  exact ⟨(orderedTypes_perm ts).symm.nodup nd,
    fun x => (orderedTypes_perm ts).mem_iff.trans (eq x)⟩

private theorem dedup_fixed (ts : List ScalarType) (nd : ts.Nodup) : ts.eraseDups = ts := by
  induction ts with
  | nil => rfl
  | cons a rest ih =>
    obtain ⟨fresh, tail⟩ := List.nodup_cons.mp nd
    have keep : (rest.filter fun b => !(b == a)) = rest := by
      apply List.filter_eq_self.mpr
      intro x hx
      have h : x ≠ a := fun e => fresh (e ▸ hx)
      simp [h]
    rw [List.eraseDups_cons, keep, ih tail]

theorem orderedTypes_idem (ts : List ScalarType) :
    orderedTypes (orderedTypes ts) = orderedTypes ts := by
  change (orderedTypes ts).eraseDups.mergeSort (fun a b => decide (a.rank ≤ b.rank)) = _
  rw [dedup_fixed _ (orderedTypes_once ts).1]
  exact List.mergeSort_of_pairwise ((orderedTypes_sorted ts).imp (fun h => decide_eq_true h))

/-- §22.20 SR 5 u. A directed triangle in required pairwise precedences
cannot be embedded in the positions of a single output permutation. -/
theorem noPrecedenceTriangle {α : Type} (pos : α → Nat) (a b c : α)
    (ab : pos a < pos b) (bc : pos b < pos c) : ¬pos c < pos a :=
  Nat.lt_asymm (Nat.lt_trans ab bc)

structure ScalarUnion where
  nullable : Bool
  members : List ScalarType
  deriving Repr, DecidableEq

private def insertPartition (t : ScalarType) : List ScalarType → List ScalarType
  | [] => [t]
  | u :: rest =>
    let joined := t.commonType u
    if joined == .incompatible then u :: insertPartition t rest else joined :: rest

/-- §22.18 for a list of static scalar inputs, keeping nullability separately.
The empty list represents the empty type. -/
def combineScalars (ts : List ScalarType) : Option ScalarUnion :=
  if ts.contains .incompatible then none else
    let material := ts.filter (· != .nullType)
    some ⟨ts.contains .nullType, orderedTypes (material.foldr insertPartition [])⟩

/-- §22.10 GR 4 b i. The caller supplies the applicable destinations in
precedence order and the conversion of one original value. -/
def assignInOrder (attempt : α → Except ε β) (missing : ε) : List α → Except ε β
  | [] => .error missing
  | x :: xs =>
    match attempt x with
    | .ok v => .ok v
    | .error first =>
      match assignInOrder attempt missing xs with
      | .ok v => .ok v
      | .error _ => .error first

theorem assignFirstSuccess (attempt : α → Except ε β) (missing : ε)
    (before after : List α) (x : α) (v : β)
    (failed : ∀ t ∈ before, ∃ e, attempt t = .error e) (hit : attempt x = .ok v) :
    assignInOrder attempt missing (before ++ x :: after) = .ok v := by
  induction before with
  | nil => simp [assignInOrder, hit]
  | cons y ys ih =>
    obtain ⟨e, he⟩ := failed y (by simp)
    simp [assignInOrder, he, ih (fun t ht => failed t (by simp [ht]))]

theorem assignFirstError (attempt : α → Except ε β) (missing : ε)
    (x : α) (xs : List α) (e : ε) (h : attempt x = .error e)
    (failed : ∀ t ∈ xs, ∃ f, attempt t = .error f) :
    assignInOrder attempt missing (x :: xs) = .error e := by
  induction xs generalizing x e with
  | nil => simp [assignInOrder, h]
  | cons y ys ih =>
    obtain ⟨f, hf⟩ := failed y (by simp)
    rw [assignInOrder, h, ih y f hf (fun t ht => failed t (by simp [ht]))]

/-- Value conversion for an entire constructor succeeds only when each
site succeeds. The destination alternatives are already ordered. -/
def assignList (attempt : α → β → Except ε γ) (missing : ε)
    (targets : List α) (values : List β) : Except ε (List γ) :=
  assignInOrder (fun t => values.mapM (attempt t)) missing targets

/-- IA017 choice §13.3 GR 7 a. Keys include graph, kind and element identity.
RHS expressions are evaluated against a common starting state. -/
def setProperties {κ α : Type} [DecidableEq κ] (prior : κ → α) (edits : List (κ × ((κ → α) → α))) :
    Except String (κ → α) :=
  if (edits.map Prod.fst).Nodup then
    .ok (fun key => ((edits.lookup key).map (· prior)).getD (prior key))
  else .error "22G0M"

theorem setProperties_conflict {κ α : Type} [DecidableEq κ] (prior : κ → α)
    (edits : List (κ × ((κ → α) → α))) (dup : ¬(edits.map Prod.fst).Nodup) :
    setProperties prior edits = .error "22G0M" := by simp [setProperties, dup]

/-!
## Optimization Equivalence Proofs

1. **Bounded path hop decomposition (`repeatHops_add`)**: splitting an
   `(m + n)`-hop expansion into an `m`-hop prefix followed by an `n`-hop suffix
   produces the exact same path list as a single `(m + n)`-hop unrolling.
2. **Star-pattern degree-product factorization (`factorizedStarCount_eq_starMatchCount`)**:
   counting star matches around a center node by multiplying per-arm incident
   edge degrees equals the cardinality of the full Cartesian arm expansion,
   provided the arms are independent. Applicability to a plan is a separate obligation.
-/

theorem flatMap_comp {α β γ : Type} (xs : List α) (f : α → List β) (g : β → List γ) :
    (xs.flatMap f).flatMap g = xs.flatMap (fun x => (f x).flatMap g) := by
  induction xs with
  | nil => rfl
  | cons x rest ih =>
    simp [List.flatMap_cons, List.flatMap_append, ih]

theorem flatMap_ext {α β : Type} (xs : List α) (f g : α → List β)
    (h : ∀ x, f x = g x) :
    xs.flatMap f = xs.flatMap g := by
  induction xs with
  | nil => rfl
  | cons x rest ih =>
    simp [List.flatMap_cons, h x, ih]

theorem repeatHops_add (g : Graph) (atom : EdgeAtom) (m n : Nat) (p : Path) :
    repeatHops g atom (m + n) p =
      (repeatHops g atom m p).flatMap (repeatHops g atom n) := by
  induction m generalizing p with
  | zero =>
    simp [repeatHops]
  | succ k ih =>
    simp only [Nat.succ_add, repeatHops, flatMap_comp]
    exact flatMap_ext (oneHop g atom p) _ _ ih

def starMatches {α : Type} : List (List α) → List (List α)
  | [] => [[]]
  | branch :: rest =>
    let tailMatches := starMatches rest
    branch.flatMap (fun e => tailMatches.map (fun m => e :: m))

def starMatchCount {α : Type} (branches : List (List α)) : Nat :=
  (starMatches branches).length

def factorizedStarCount {α : Type} : List (List α) → Nat
  | [] => 1
  | branch :: rest => branch.length * factorizedStarCount rest

theorem length_flatMap_const {α β : Type} (xs : List α) (f : α → List β) (k : Nat)
    (hk : ∀ x ∈ xs, (f x).length = k) :
    (xs.flatMap f).length = xs.length * k := by
  induction xs with
  | nil => simp
  | cons x rest ih =>
    have hx : (f x).length = k := hk x (List.mem_cons_self ..)
    have hrest : ∀ y ∈ rest, (f y).length = k := by
      intro y hy
      exact hk y (List.mem_cons_of_mem x hy)
    simp [List.flatMap_cons, List.length_append, hx, ih hrest, Nat.succ_mul, Nat.add_comm]

theorem factorizedStarCount_eq_starMatchCount {α : Type} (branches : List (List α)) :
    factorizedStarCount branches = starMatchCount branches := by
  induction branches with
  | nil => rfl
  | cons branch rest ih =>
    unfold factorizedStarCount starMatchCount starMatches
    rw [ih]
    unfold starMatchCount
    symm
    apply length_flatMap_const
    intro e _
    exact List.length_map _

/-- Endpoints for nonempty signed and unsigned binary integer domains. -/
def fitsBinaryInteger (signed : Bool) (bits : Nat) (x : Int) : Bool :=
  let limit := (2 : Int) ^ (if signed then bits - 1 else bits)
  decide (0 < bits ∧ (if signed then -limit else 0) ≤ x ∧ x < limit)

theorem unsigned_rejects_negative (bits : Nat) (x : Int) (h : x < 0) :
    fitsBinaryInteger false bits x = false := by
  simp [fitsBinaryInteger, Int.not_le.mpr h]

/-! ## Constrained references and finite constructed values

A reference includes the graph and incarnation. A lookup is a snapshot and
returns none for deleted objects. Shapes use unique labels and property names,
with exact scalar tags (no subtyping, bounds or SQL null coercion here). -/

inductive RefKind where
  | node | edge
  deriving DecidableEq, Repr

structure RefKey where
  graph : Id
  kind : RefKind
  id : Id
  incarnation : Nat
  deriving DecidableEq, Repr

/-- A snapshot resolves both endpoints in the same graph before shape
checking. Endpoint node constraints have no further endpoints. -/
structure NodeProfile where
  labels : List String
  fields : List (String × ScalarType) := []
  deriving DecidableEq, Repr

structure NodeConstraint where
  labels : List String
  fields : Option (List (String × ScalarType)) := none
  deriving Repr

def NodeConstraint.accepts (c : NodeConstraint) (v : NodeProfile) : Bool :=
  decide (c.labels.Perm v.labels) && match c.fields with
    | none => true
    | some fs => decide (fs.Perm v.fields)

structure Ends (α : Type) where
  directed : Bool
  left : α
  right : α
  deriving DecidableEq, Repr

/-- §4.13.2.4. A directed constraint fixes the source and destination.
For undirected edges the endpoint types may coincide. -/
def endpointsFit (c : Ends NodeConstraint) (e : Ends NodeProfile) : Bool :=
  c.directed == e.directed &&
    ((c.left.accepts e.left && c.right.accepts e.right) ||
     (!c.directed && c.left.accepts e.right && c.right.accepts e.left))

theorem directed_endpoints_iff (a b : NodeConstraint) (x y : NodeProfile) (d : Bool) :
    endpointsFit ⟨true,a,b⟩ ⟨d,x,y⟩ = true ↔
    d = true ∧ a.accepts x = true ∧ b.accepts y = true := by
  cases d <;> simp [endpointsFit]

/-- The two possible pairings implement the left-total and right-total
relation of the standard, including a loop or identical endpoint types. -/
theorem undirected_endpoints_iff (a b : NodeConstraint) (x y : NodeProfile) (d : Bool) :
    endpointsFit ⟨false,a,b⟩ ⟨d,x,y⟩ = true ↔ d = false ∧
      (a.accepts x = true ∨ b.accepts x = true) ∧
      (a.accepts y = true ∨ b.accepts y = true) ∧
      (a.accepts x = true ∨ a.accepts y = true) ∧
      (b.accepts x = true ∨ b.accepts y = true) := by
  cases d <;> simp [endpointsFit] <;> grind

theorem undirected_swap (a b : NodeConstraint) (x y : NodeProfile) :
    endpointsFit ⟨false,a,b⟩ ⟨false,x,y⟩ = endpointsFit ⟨false,a,b⟩ ⟨false,y,x⟩ := by
  simp [endpointsFit, Bool.or_comm]

structure ElementShape where
  labels : List String
  fields : List (String × ScalarType) := []
  ends : Option (Ends NodeProfile) := none
  deriving DecidableEq, Repr

structure RefTarget where
  kind : RefKind
  labels : List String
  fields : Option (List (String × ScalarType)) := none
  ends : Option (Ends NodeConstraint) := none
  deriving Repr

def RefTarget.matches (t : RefTarget) (s : ElementShape) : Bool :=
  NodeConstraint.accepts ⟨t.labels,t.fields⟩ ⟨s.labels,s.fields⟩ &&
    match t.ends with
    | none => true
    | some c => t.kind == .edge && s.ends.any (endpointsFit c)

abbrev Snapshot := RefKey → Option ElementShape

def assignRef (read : Snapshot) (t : RefTarget) (r : RefKey) : Except String RefKey :=
  if r.kind ≠ t.kind then .error "22G0V" else
    match read r with
    | none => .error "22G11"
    | some s => if t.matches s then .ok r else .error "22G0W"

theorem assignRef_ok_iff (read : Snapshot) (t : RefTarget) (r out : RefKey) :
    assignRef read t r = .ok out ↔
      r = out ∧ r.kind = t.kind ∧ ∃ s, read r = some s ∧ t.matches s = true := by
  unfold assignRef
  by_cases h : r.kind = t.kind
  · cases hr : read r with
    | none => simp [h]
    | some s => cases hm : t.matches s <;> simp [h, hm]
  · simp [h]

theorem assignRef_deleted (read : Snapshot) (t : RefTarget) (r : RefKey)
    (base : r.kind = t.kind) (deleted : read r = none) :
    assignRef read t r = .error "22G11" := by simp [assignRef, base, deleted]

theorem assignRef_changed (read : Snapshot) (t : RefTarget) (r : RefKey) (s : ElementShape)
    (base : r.kind = t.kind) (found : read r = some s) (mismatch : t.matches s = false) :
    assignRef read t r = .error "22G0W" := by simp [assignRef, base, found, mismatch]

/-- Normalized non-null members. A nullable wrapper admits the null value.
A closed union denotes membership, independent of candidate selection order. -/
inductive ConstructedType where
  | scalar (tag : ScalarType)
  | ref (target : RefTarget)
  | nullable (element : ConstructedType)
  | list (bound : Option Nat) (element : ConstructedType)
  | record (fields : List (String × ConstructedType))
  | union (choices : List ConstructedType)

def integerFits (n : Int) : ScalarType → Bool
  | .int32Type => fitsBinaryInteger true 32 n
  | .int64Type => fitsBinaryInteger true 64 n
  | _ => false

inductive ConstructedValue where
  | integer (n : Int) (tag : ScalarType)
  | null
  | scalar (tag : ScalarType)
  | ref (key : RefKey)
  | list (items : List ConstructedValue)
  | record (fields : List (String × ConstructedValue))

/-- Structural membership for finite values. Records have an exact set of
distinct named fields. A bound limits the list at its own nesting depth. -/
inductive Admits (read : Snapshot) : ConstructedValue → ConstructedType → Prop where
  | scalar {t} : t ≠ ScalarType.nullType → t ≠ .incompatible → integerFits 0 t = false →
      Admits read (.scalar t) (.scalar t)
  | integer {n src t} : integerFits n src = true → integerFits n t = true →
      Admits read (.integer n src) (.scalar t)
  | ref {r t} : assignRef read t r = .ok r → Admits read (.ref r) (.ref t)
  | null {t} : Admits read .null (.nullable t)
  | lift {v t} : Admits read v t → Admits read v (.nullable t)
  | list {vs b t} : (∀ n ∈ b, vs.length ≤ n) → (∀ v ∈ vs, Admits read v t) →
      Admits read (.list vs) (.list b t)
  | record {vs ts} : (vs.map Prod.fst).Nodup → (vs.map Prod.fst).Perm (ts.map Prod.fst) →
      (∀ k v t, (k,v) ∈ vs → (k,t) ∈ ts → Admits read v t) →
      Admits read (.record vs) (.record ts)
  | union {v t ts} : t ∈ ts → Admits read v t → Admits read v (.union ts)

theorem Admits.list_iff {read : Snapshot} {vs : List ConstructedValue} {b t} :
    Admits read (.list vs) (.list b t) ↔
    (∀ n ∈ b, vs.length ≤ n) ∧ (∀ v ∈ vs, Admits read v t) := by
  constructor
  · intro h; cases h with | list size each => exact ⟨size, each⟩
  · exact fun ⟨size, each⟩ => .list size each

theorem Admits.record_perm {read : Snapshot} {vs ws ts} (h : Admits read (.record vs) (.record ts))
    (p : vs.Perm ws) : Admits read (.record ws) (.record ts) := by
  cases h with
  | record unique keys each =>
    apply Admits.record ((p.map Prod.fst).nodup_iff.mp unique) ((p.map Prod.fst).symm.trans keys)
    intro k v t hv ht
    exact each k v t (p.mem_iff.mpr hv) ht

theorem Admits.union_iff {read : Snapshot} {v ts} :
    Admits read v (.union ts) ↔ ∃ t ∈ ts, Admits read v t := by
  constructor
  · intro h; cases h with | union mem ok => exact ⟨_,mem,ok⟩
  · exact fun ⟨_,mem,ok⟩ => .union mem ok

/-- Revalidation under a change of snapshot. Even deeply nested references
are safe if all previously successful constraint checks still succeed. -/
theorem Admits.revalidate {before after : Snapshot} {v t} (h : Admits before v t)
    (stable : ∀ r target, assignRef before target r = .ok r → assignRef after target r = .ok r) :
    Admits after v t := by
  induction h with
  | scalar a b c => exact .scalar a b c
  | integer src h => exact .integer src h
  | ref h => exact .ref (stable _ _ h)
  | null => exact .null
  | lift _ ih => exact .lift ih
  | list size _ ih => exact .list size ih
  | record unique keys _ ih => exact .record unique keys ih
  | union mem _ ih => exact .union mem ih

/-- Delimit child keys so a shorter key sorts first even when a sibling follows. -/
def keyPart (xs : List Nat) := xs.map Nat.succ ++ [0]

/-- §22.10, §22.20. Signed integer precision, an outer list bound before
its element, and closed fields in name order. Equal keys (e.g. reference
constraints) retain the supplied component order. -/
def targetKey (t : ConstructedType) : List Nat :=
  match t with
  | .scalar s => [s.rank]
  | .nullable ty => targetKey ty ++ [1]
  | .list (some n) ty => 20 :: 0 :: n :: keyPart (targetKey ty)
  | .list none ty => 20 :: 1 :: keyPart (targetKey ty)
  | .record fs =>
    let fields := fs.attach.mergeSort (fun a b => decide (a.val.1 ≤ b.val.1))
    21 :: fs.length :: fields.flatMap (fun f =>
      keyPart (f.val.1.toList.map Char.toNat) ++ keyPart (targetKey f.val.2))
  | .ref _ => [22]
  | .union _ => [23]
termination_by sizeOf t
decreasing_by
  all_goals simp_wf
  all_goals first
    | omega
    | have lt := List.sizeOf_lt_of_mem f.property
      have smaller : sizeOf f.val.2 < sizeOf f.val := by
        generalize f.val = pair
        cases pair; simp; omega
      omega

/-- Value shape filter for normalized targets with the static assignment
checks discharged by the caller. Numeric range and live constraints are
checked at conversion time, never during the shape filter. -/
def applicable : ConstructedType → ConstructedValue → Bool
  | .nullable _, .null => true
  | .nullable t, v => applicable t v
  | .scalar t, .integer .. => t == .int32Type || t == .int64Type
  | .scalar t, .scalar s => t == s
  | .ref t, .ref r => decide (t.kind = r.kind)
  | .record _, .record _ => true
  | .list _ _, .list _ => true
  | _, _ => false

def candidates (ts : List ConstructedType) (v : ConstructedValue)
    (key : ConstructedType → List Nat := targetKey) :=
  (ts.attach.filter (fun t => applicable t.val v)).mergeSort
    (fun a b => decide (key a.val ≤ key b.val))

theorem candidates_perm (ts : List ConstructedType) (v : ConstructedValue)
    (key : ConstructedType → List Nat) :
    (candidates ts v key).Perm (ts.attach.filter (fun t => applicable t.val v)) :=
  List.mergeSort_perm _ _

theorem candidates_iff (ts : List ConstructedType) (v : ConstructedValue) (t : {a // a ∈ ts})
    (key : ConstructedType → List Nat) :
    t ∈ candidates ts v key ↔ applicable t.val v = true := by
  rw [(candidates_perm ts v key).mem_iff]
  simp

theorem candidates_sorted (ts : List ConstructedType) (v : ConstructedValue)
    (key : ConstructedType → List Nat) :
    (candidates ts v key).Pairwise (fun a b => key a.val ≤ key b.val) := by
  simpa only [candidates, decide_eq_true_eq] using
    List.pairwise_mergeSort (le := fun a b : {a // a ∈ ts} => decide (key a.val ≤ key b.val))
      (by intro a b c h k; exact decide_eq_true (List.le_trans (of_decide_eq_true h) (of_decide_eq_true k)))
      (by intro a b; rcases List.le_total (key a.val) (key b.val) with h|h <;> simp [h])
      (ts.attach.filter (fun t => applicable t.val v))

abbrev Checked (read : Snapshot) (t : ConstructedType) := {v // Admits read v t}

theorem Admits.record_cons {read : Snapshot} {k : String} {v t vs ts}
    (fresh : k ∉ ts.map Prod.fst) (hv : Admits read v t)
    (rest : Admits read (.record vs) (.record ts)) :
    Admits read (.record ((k,v)::vs)) (.record ((k,t)::ts)) := by
  cases rest with
  | record unique keys each =>
    apply Admits.record (vs := (k,v)::vs) (ts := (k,t)::ts)
      (List.nodup_cons.mpr ⟨fun h => fresh (keys.mem_iff.mp h), unique⟩)
      (List.Perm.cons _ keys)
    intro name x y hx hy
    rcases List.mem_cons.mp hx with h|h <;> rcases List.mem_cons.mp hy with j|j
    · cases h; cases j; exact hv
    · cases h; exact False.elim (fresh (List.mem_map_of_mem j))
    · cases j; exact False.elim (fresh (keys.mem_iff.mp (List.mem_map_of_mem h)))
    · exact each name x y h j

def assembleRecord (read : Snapshot) (ts : List (String × ConstructedType))
    (next : ∀ k t, (k,t) ∈ ts → Except String (Checked read t)) :
    Except String {vs // Admits read (.record vs) (.record ts)} :=
  match ts with
  | [] => .ok ⟨[], .record (by simp) (by simp) (by simp)⟩
  | (k,t)::tail => do
    if dup : k ∈ tail.map Prod.fst then throw "42000" else
      let v ← next k t (by simp)
      let rest ← assembleRecord read tail (fun name ty h => next name ty (List.mem_cons_of_mem _ h))
      return ⟨(k,v.val)::rest.val, .record_cons dup v.property rest.property⟩

def assembleList (read : Snapshot) (t : ConstructedType) (b : Option Nat)
    (xs : List (Checked read t)) : Except String (Checked read (.list b t)) :=
  if size : ∀ n ∈ b, xs.length ≤ n then
    .ok ⟨.list (xs.map Subtype.val), .list (by simpa using size) (by
      intro v hv
      obtain ⟨x,_,rfl⟩ := List.mem_map.mp hv
      exact x.property)⟩
  else .error "2202F"

/-- A failed candidate cannot mutate the input of a later candidate.
A union at the list level selects a single target for the entire list. -/
def convert (read : Snapshot) (t : ConstructedType) (v : ConstructedValue)
    (key : ConstructedType → List Nat := targetKey) :
    Except String (Checked read t) :=
  match t with
  | .scalar s =>
    match v with
    | .integer n _ =>
      if h : integerFits n s = true then .ok ⟨.integer n s, .integer h h⟩
      else .error "22003"
    | .scalar tag =>
      if h : tag = s ∧ s ≠ .nullType ∧ s ≠ .incompatible ∧ integerFits 0 s = false then
        .ok ⟨.scalar s, .scalar h.2.1 h.2.2.1 h.2.2.2⟩
      else .error "22G03"
    | _ => .error "22G03"
  | .ref target =>
    match v with
    | .ref r =>
      match h : assignRef read target r with
      | .error e => .error e
      | .ok key => .ok ⟨.ref r, .ref (by rw [h, ((assignRef_ok_iff ..).mp h).1])⟩
    | _ => .error "22G03"
  | .nullable ty =>
    match v with
    | .null => .ok ⟨.null, .null⟩
    | _ => do
      let x ← convert read ty v key
      return ⟨x.val, .lift x.property⟩
  | .list b ty =>
    match v with
    | .list vs => do
      let n := b.getD vs.length
      unless (vs.drop n).all (fun x => match x with | .null => true | _ => false) do
        throw "2202F"
      let xs ← (vs.take n).mapM (fun x => convert read ty x key)
      assembleList read ty b xs
    | _ => .error "22G03"
  | .record ts =>
    match v with
    | .record vs => do
      unless (vs.map Prod.fst).Nodup do throw "42000"
      if vs.any (fun x => !(ts.map Prod.fst).contains x.1) then throw "22G0X"
      if ts.any (fun x => !(vs.map Prod.fst).contains x.1) then throw "22G0Y"
      let fields ← assembleRecord read ts (fun k ty h =>
        match vs.lookup k with
        | none => .error "22G0Y"
        | some x => convert read ty x key)
      return ⟨.record fields.val, fields.property⟩
    | _ => .error "22G03"
  | .union ts =>
    assignInOrder (fun a : {ty // ty ∈ ts} => do
      let x ← convert read a.val v key
      return ⟨x.val, .union a.property x.property⟩) "22G03" (candidates ts v key)
termination_by sizeOf t
decreasing_by
  all_goals simp_wf
  all_goals first
    | omega
    | have lt := List.sizeOf_lt_of_mem h; simp at lt; omega
    | have lt := List.sizeOf_lt_of_mem a.property; omega

def converted (read : Snapshot) (t : ConstructedType) (v : ConstructedValue)
    (key : ConstructedType → List Nat := targetKey) :=
  (convert read t v key).map Subtype.val

theorem converted_sound {key : ConstructedType → List Nat} {read : Snapshot} {t : ConstructedType} {v out : ConstructedValue}
    (ok : converted read t v key = .ok out) : Admits read out t := by
  unfold converted at ok
  cases h : convert read t v key <;> rw [h] at ok
  case error => contradiction
  case ok result => cases ok; exact result.property

def tryMember (read : Snapshot) (ts : List ConstructedType) (v : ConstructedValue)
    (key : ConstructedType → List Nat)
    (a : {ty // ty ∈ ts}) : Except String (Checked read (.union ts)) := do
  let x ← convert read a.val v key
  return ⟨x.val, .union a.property x.property⟩

theorem convert_union (read : Snapshot) (ts : List ConstructedType) (v : ConstructedValue)
    (key : ConstructedType → List Nat) :
    convert read (.union ts) v key =
    assignInOrder (tryMember read ts v key) "22G03" (candidates ts v key) := by
  rw [convert]; rfl

theorem convert_first_success {key : ConstructedType → List Nat} {read : Snapshot} {ts : List ConstructedType} {v}
    {before after} {x : {ty // ty ∈ ts}} {w : Checked read x.val}
    (order : candidates ts v key = before ++ x :: after)
    (failed : ∀ a ∈ before, ∃ e, convert read a.val v key = .error e)
    (hit : convert read x.val v key = .ok w) :
    converted read (.union ts) v key = .ok w.val := by
  unfold converted
  rw [convert_union, order, assignFirstSuccess _ _ _ _ _ ⟨w.val, .union x.property w.property⟩]
  · rfl
  · intro a h
    obtain ⟨e, bad⟩ := failed a h
    exact ⟨e, by unfold tryMember; rw [bad]; rfl⟩
  · unfold tryMember; rw [hit]; rfl

theorem convert_first_error {key : ConstructedType → List Nat} {read : Snapshot} {ts : List ConstructedType} {v e}
    {x : {ty // ty ∈ ts}} {xs} (order : candidates ts v key = x :: xs)
    (first : convert read x.val v key = .error e)
    (failed : ∀ a ∈ xs, ∃ f, convert read a.val v key = .error f) :
    converted read (.union ts) v key = .error e := by
  unfold converted
  rw [convert_union, order, assignFirstError _ _ _ _ e]
  · rfl
  · unfold tryMember; rw [first]; rfl
  · intro a h
    obtain ⟨f, bad⟩ := failed a h
    exact ⟨f, by unfold tryMember; rw [bad]; rfl⟩

theorem convert_no_candidate {key : ConstructedType → List Nat} {read : Snapshot} {ts : List ConstructedType} {v}
    (none : ∀ t ∈ ts, applicable t v = false) :
    converted read (.union ts) v key = .error "22G03" := by
  have empty : candidates ts v key = [] := by
    apply List.eq_nil_iff_forall_not_mem.mpr
    intro t hit
    simpa [none _ t.property] using (candidates_iff _ _ _ key).mp hit
  unfold converted
  rw [convert_union, empty]; rfl

/-- §4.12. Subtyping is inclusion of denotations. The universe may
contain values, objects or sites. Descriptor identity is not required. -/
def Included {α : Type} (a b : α → Prop) : Prop := ∀ x, a x → b x

theorem Included.refl (a : α → Prop) : Included a a := fun _ h => h

theorem Included.trans {a b c : α → Prop} (ab : Included a b) (bc : Included b c) :
    Included a c := fun x h => bc x (ab x h)

theorem Included.antisymm {a b : α → Prop} (ab : Included a b) (ba : Included b a) :
    a = b := funext fun x => propext ⟨ab x, ba x⟩

theorem Included.bottom (a : α → Prop) : Included (fun _ => False) a :=
  fun _ h => False.elim h

theorem Included.top (a : α → Prop) : Included a (fun _ => True) := fun _ _ => trivial

/-- A constructed type denotes all of its inhabitants at every snapshot.
Descriptor subtyping is a preorder. Mutual inclusion gives equivalence. -/
def typeDenotation (t : ConstructedType) (x : Snapshot × ConstructedValue) :=
  Admits x.1 x.2 t

def SubtypeOf (s t : ConstructedType) : Prop := Included (typeDenotation s) (typeDenotation t)

theorem SubtypeOf.refl (s : ConstructedType) : SubtypeOf s s := Included.refl _

theorem SubtypeOf.trans {s t u} (st : SubtypeOf s t) (tu : SubtypeOf t u) :
    SubtypeOf s u := Included.trans st tu

theorem SubtypeOf.compatible {s t} (st : SubtypeOf s t) (ts : SubtypeOf t s) :
    typeDenotation s = typeDenotation t := Included.antisymm st ts

theorem SubtypeOf.nullable {s t} (st : SubtypeOf s t) :
    SubtypeOf (.nullable s) (.nullable t) := by
  rintro ⟨r,v⟩ (h : Admits r v (.nullable s))
  cases h with
  | null => exact Admits.null
  | lift h => exact Admits.lift (st (r,v) h)

theorem SubtypeOf.material (s) : SubtypeOf s (.nullable s) :=
  fun _ h => Admits.lift h

theorem SubtypeOf.union_iff {ss t} :
    SubtypeOf (.union ss) t ↔ ∀ s ∈ ss, SubtypeOf s t := by
  constructor
  · exact fun h _ mem x hx => h x (.union mem hx)
  · intro h x hx
    obtain ⟨s,mem,ok⟩ := Admits.union_iff.mp hx
    exact h s mem x ok

theorem SubtypeOf.member {s t ts} (h : SubtypeOf s t) (mem : t ∈ ts) :
    SubtypeOf s (.union ts) := fun x hx => Admits.union mem (h x hx)

theorem SubtypeOf.empty (t) : SubtypeOf (.union []) t := by
  simp [SubtypeOf.union_iff]

theorem SubtypeOf.nullType (t) : SubtypeOf (.nullable (.union [])) (.nullable t) :=
  SubtypeOf.nullable (SubtypeOf.empty _)

/-- The stored integer width describes the representation. A value can
inhabit any integer type whose range contains it. Opaque tag-only values
are reserved for the other scalar domains. -/
theorem SubtypeOf.integer_iff {s t : ScalarType} (integer : integerFits 0 s = true) :
    SubtypeOf (.scalar s) (.scalar t) ↔ ∀ n, integerFits n s = true → integerFits n t = true := by
  constructor
  · intro h n fits
    have out : Admits (fun _ => none) (.integer n s) (.scalar t) :=
      h (_,_) (Admits.integer fits fits)
    cases out with | integer _ ok => exact ok
  · rintro h ⟨r,v⟩ (mem : Admits r v (.scalar s))
    cases mem with
    | scalar _ _ opaqueTag => simp [integer] at opaqueTag
    | integer src ok => exact Admits.integer src (h _ ok)

theorem SubtypeOf.int32_strict :
    SubtypeOf (.scalar .int32Type) (.scalar .int64Type) ∧
    ¬SubtypeOf (.scalar .int64Type) (.scalar .int32Type) := by
  constructor
  · apply (SubtypeOf.integer_iff (by decide)).mpr
    intro n small
    simp [integerFits, fitsBinaryInteger] at small ⊢
    omega
  · intro sub
    have impossible := (SubtypeOf.integer_iff (by decide)).mp sub 2147483648 (by decide)
    contradiction

theorem SubtypeOf.list {s t b c} (st : SubtypeOf s t)
    (bound : ∀ k : Nat, (∀ n ∈ b, k ≤ n) → ∀ n ∈ c, k ≤ n) :
    SubtypeOf (.list b s) (.list c t) := by
  rintro ⟨r,v⟩ (h : Admits r v (.list b s))
  cases h with
  | list size each =>
    exact Admits.list (bound _ size) (fun v mem => st (r,v) (each _ mem))

/-- Depth subtyping with the same field names in either order. -/
theorem SubtypeOf.record {ss ts : List (String × ConstructedType)}
    (keys : (ss.map Prod.fst).Perm (ts.map Prod.fst))
    (depth : ∀ k t, (k,t) ∈ ts → ∃ s, (k,s) ∈ ss ∧ SubtypeOf s t) :
    SubtypeOf (.record ss) (.record ts) := by
  rintro ⟨r,v⟩ (h : Admits r v (.record ss))
  cases h with
  | record unique names each =>
    apply Admits.record unique (names.trans keys)
    intro k x t hx ht
    obtain ⟨s,hs,sub⟩ := depth k t ht
    exact sub (r,x) (each _ _ _ hx hs)

/-- Reference constraints are covariant in their accepted live shapes.
The reverse implication uses a singleton snapshot as a distinguishing model. -/
theorem SubtypeOf.ref_iff (s t : RefTarget) :
    SubtypeOf (.ref s) (.ref t) ↔
      ∀ shape, s.matches shape = true → s.kind = t.kind ∧ t.matches shape = true := by
  constructor
  · intro sub shape hs
    let key : RefKey := ⟨1,s.kind,1,1⟩
    let read : Snapshot := fun _ => some shape
    have hit : Admits read (.ref key) (.ref t) :=
      sub (read,.ref key) (.ref ((assignRef_ok_iff ..).mpr ⟨rfl,rfl,shape,rfl,hs⟩))
    cases hit with
    | ref ok =>
      obtain ⟨_,kind,found,eq,accept⟩ := (assignRef_ok_iff ..).mp ok
      change some shape = some found at eq
      cases eq
      exact ⟨kind,accept⟩
  · rintro sub ⟨r,v⟩ (h : Admits r v (.ref s))
    cases h with
    | ref ok =>
      obtain ⟨_,kind,shape,eq,accept⟩ := (assignRef_ok_iff ..).mp ok
      obtain ⟨same,ok'⟩ := sub shape accept
      exact Admits.ref ((assignRef_ok_iff ..).mpr ⟨rfl,kind.trans same,shape,eq,ok'⟩)

theorem converted_subtype {key : ConstructedType → List Nat} {read : Snapshot} {s t : ConstructedType} {v out}
    (sub : SubtypeOf s t) (success : converted read s v key = .ok out) : Admits read out t :=
  sub (read,out) (converted_sound success)

/-- §22.20. IDs identify distinct normalized descriptors in a finite
catalog. Components refer to descriptors in that same catalog. In
particular a property set points to its material closed record (§3),
and endpoints point to closed node references (§4). -/
inductive TypeFamily where
  | immaterial | boolean | character | bytes | exact | approx | instant | duration
  | path | list | record | node | edge | table | graph | dynamic
  deriving DecidableEq, Repr

structure NumericSpec where
  decimal : Bool
  precision : Nat
  scale : Int
  deriving DecidableEq, Repr

/-- Compare radix^precision exactly, avoiding a floating log2(10). -/
def NumericSpec.capacity (p : NumericSpec) : Nat :=
  (if p.decimal then 10 else 2) ^ p.precision

theorem capacity_strict (p q : NumericSpec) (base : p.decimal = q.decimal)
    (h : p.precision < q.precision) : p.capacity < q.capacity := by
  unfold NumericSpec.capacity
  rw [base]
  apply Nat.pow_lt_pow_right _ h
  split <;> decide

def numericBefore (a b : NumericSpec) : Bool :=
  decide (a.capacity < b.capacity ∨ (a.capacity = b.capacity ∧ a.scale < b.scale))

structure EdgeSpec where
  labels : List String
  properties : Nat
  ends : Ends Nat
  deriving DecidableEq, Repr

/-- A single representation for the material static types and unions.
The payload of an open descriptor is ignored in closed-only rules. -/
inductive TypeBody where
  | nothing | nullType | boolean | path
  | character (maximum : Nat)
  | bytes (minimum maximum : Nat)
  | number (exact : Bool) (spec : NumericSpec)
  | date | time (zoned : Bool) | datetime (zoned : Bool)
  | dayTime | yearMonth
  | list (group : Bool) (maximum : Option Nat) (element : Nat)
  | record (fields : List (String × Nat))
  | node (labels : List String) (properties : Nat)
  | edge (spec : EdgeSpec)
  | table (row : Nat)
  | graph (elements : List Nat)
  | union (members : List Nat)
  deriving DecidableEq, Repr

def TypeBody.family : TypeBody → TypeFamily
  | .nothing | .nullType => .immaterial
  | .boolean => .boolean
  | .path => .path
  | .character .. => .character
  | .bytes .. => .bytes
  | .number true _ => .exact
  | .number false _ => .approx
  | .date | .time .. | .datetime .. => .instant
  | .dayTime | .yearMonth => .duration
  | .list .. => .list
  | .record .. => .record
  | .node .. => .node
  | .edge .. => .edge
  | .table .. => .table
  | .graph .. => .graph
  | .union .. => .dynamic

def TypeBody.numeric (t : TypeBody) : Bool :=
  decide (t.family = .exact ∨ t.family = .approx)

structure OrderType where
  body : TypeBody
  isOpen : Bool := false
  material : Option Nat := none  -- material variant ID of a nullable descriptor
  deriving DecidableEq, Repr

def OrderType.children (t : OrderType) : List Nat :=
  t.material.toList ++ (if t.isOpen then [] else match t.body with
    | .list _ _ e | .table e | .node _ e => [e]
    | .record fs => fs.map Prod.snd
    | .edge e => [e.properties, e.ends.left, e.ends.right]
    | .graph es | .union es => es
    | _ => [])

def properPart [DecidableEq α] (a b : List α) : Bool :=
  a.all (b.contains ·) && b.any (fun x => !a.contains x)

def incomparableLabels (a b : List String) : Bool :=
  a.any (fun x => !b.contains x) && b.any (fun x => !a.contains x)

def smallerMaximum : Option Nat → Option Nat → Bool
  | some a, some b => decide (a < b)
  | some _, none => true
  | _, _ => false

def orderedEnds (pos : Nat → Nat) (e : Ends Nat) : Nat × Nat :=
  if e.directed || decide (pos e.left < pos e.right) then (e.left,e.right) else (e.right,e.left)

theorem orderedEnds_swap (pos : Nat → Nat) (x y : Nat) (inj : pos x = pos y → x = y) :
    orderedEnds pos ⟨false,x,y⟩ = orderedEnds pos ⟨false,y,x⟩ := by
  simp [orderedEnds]
  split <;> split <;> grind

/-- SR 5n iv 1A names O2 in the first destination slot in the 2024
text. Keep that reading explicit alongside the symmetric interpretation. -/
inductive FirstDestination where
  | text2024 | symmetric
  deriving DecidableEq, Repr

def edgeBefore (policy : FirstDestination) (pos : Nat → Nat) (a b : EdgeSpec) : Bool :=
  let x := orderedEnds pos a.ends
  let y := orderedEnds pos b.ends
  let dest := if policy = .text2024 ∧ a.ends.directed then b.ends.right else x.2
  properPart b.labels a.labels ||
    (incomparableLabels a.labels b.labels &&
      ((a.ends.directed && !b.ends.directed) ||
       (a.ends.directed == b.ends.directed &&
        (decide (pos a.properties < pos b.properties) ||
         (pos a.properties == pos b.properties &&
          (decide (pos x.1 < pos y.1) ||
           (pos x.1 == pos y.1 && decide (pos dest < pos y.2))))))))

/-- SR 5f through 5p. No arbitrary tie-break is a required comparison.
A record forces a direction only if all fields force that direction in
the proposed order. Distinct empty records are excluded by normalization. -/
def materialBefore (policy : FirstDestination) (pos : Nat → Nat) : TypeBody → TypeBody → Bool
  | .nullType, .nothing => true
  | .character a, .character b => decide (a < b)
  | .bytes a b, .bytes c d => decide (b - a < d - c)
  | .number x a, .number y b => (x && !y) || (x == y && numericBefore a b)
  | .date, .time .. | .date, .datetime .. | .time .., .datetime .. => true
  | .time false, .time true | .datetime false, .datetime true | .dayTime, .yearMonth => true
  | .list ga ma a, .list gb mb b =>
    (ga && !gb) || (ga == gb && (smallerMaximum ma mb || (ma == mb && decide (pos a < pos b))))
  | .record a, .record b =>
    decide ((a.map Prod.fst).Perm (b.map Prod.fst)) &&
      a.all (fun f => (b.lookup f.1).any (fun t => decide (pos f.2 < pos t)))
  | .node la a, .node lb b =>
    properPart lb la || (incomparableLabels la lb && decide (pos a < pos b))
  | .edge a, .edge b => edgeBefore policy pos a b
  | .table a, .table b => decide (pos a < pos b)
  | .graph a, .graph b => properPart a b
  | _, _ => false

def comparableBases (a b : TypeBody) : Bool :=
  decide (a.family = b.family) || (a.numeric && b.numeric)

def hasEarlierPair (catalog : Nat → OrderType) (pos : Nat → Nat) (a b : List Nat) : Bool :=
  a.any (fun i => b.any (fun j =>
    comparableBases (catalog i).body (catalog j).body && decide (pos i < pos j)))

def unionBefore (catalog : Nat → OrderType) (pos : Nat → Nat) (a b : List Nat) : Bool :=
  hasEarlierPair catalog pos a b && !hasEarlierPair catalog pos b a

theorem unionBefore_asymm (cat : Nat → OrderType) (pos : Nat → Nat) (a b : List Nat)
    (h : unionBefore cat pos a b = true) : unionBefore cat pos b a = false := by
  simp [unionBefore] at *
  grind

/-- SR 5b,d and 5q–t, in addition to the material comparisons. The
direction in 5s is union-to-static. Unspecified pairs remain free.
For identical material variants we choose non-nullable first (IW021). -/
def requiresBefore (policy : FirstDestination) (cat : Nat → OrderType) (pos : Nat → Nat)
    (i j : Nat) : Bool :=
  let a := cat i
  let b := cat j
  if i = j then false
  else if a.body.family = .immaterial ∧ b.body.family ≠ .immaterial then true
  else if a.body.family = b.body.family ∧ a.isOpen ≠ b.isOpen then b.isOpen
  else if a.body.family = b.body.family ∧ (a.material.isSome ∨ b.material.isSome) then
    let x := a.material.getD i
    let y := b.material.getD j
    -- SR 5d ii 2 requires a nullable second type. The closed graph
    -- subset rule in 5p is stated for both nullabilities.
    let graphSubset := match a.body, b.body with
      | .graph as', .graph bs => !a.isOpen && properPart as' bs
      | _, _ => false
    graphSubset || (b.material.isSome && (if x = y then a.material.isNone else decide (pos x < pos y)))
  else match a.body, b.body with
    | .union xs, .union ys => !a.isOpen && !b.isOpen && unionBefore cat pos xs ys
    | .union xs, _ => !a.isOpen && a.material.isNone && b.material.isNone &&
      unionBefore cat pos xs [j]
    | _, .union _ => b.isOpen && a.material.isNone && b.material.isNone
    | x, y => !a.isOpen && !b.isOpen && a.material.isNone && b.material.isNone &&
      materialBefore policy pos x y

/-- Check a finite candidate order against its complete dependency
closure. The caller supplies normalized descriptors and an IW021 order. -/
def orderValid (policy : FirstDestination) (cat : Nat → OrderType) (order : List Nat) : Bool :=
  decide order.Nodup && order.all (fun i =>
    (cat i).children.all (order.contains ·) &&
    order.all (fun j => !requiresBefore policy cat (fun x => order.idxOf x) i j ||
      decide (order.idxOf i < order.idxOf j)))

theorem orderValid_iff (policy : FirstDestination) (cat : Nat → OrderType) (order : List Nat) :
    orderValid policy cat order = true ↔ order.Nodup ∧
    ∀ i ∈ order, (∀ x ∈ (cat i).children, x ∈ order) ∧
      ∀ j ∈ order, requiresBefore policy cat (fun x => order.idxOf x) i j = true →
        order.idxOf i < order.idxOf j := by
  have rule (b : Bool) (q : Prop) : (b = false ∨ q) ↔ (b = true → q) := by
    cases b <;> simp
  simp [orderValid, rule]

/-- Restrict the same catalog order for every application of NTSEQ. -/
def ntseq (order ts : List Nat) := order.filter (ts.contains ·)

theorem ntseq_once {order ts : List Nat} (nd : order.Nodup) (known : ∀ x ∈ ts, x ∈ order) :
    (ntseq order ts).Nodup ∧ ∀ x, x ∈ ntseq order ts ↔ x ∈ ts := by
  refine ⟨nd.filter _, fun x => ?_⟩
  simp [ntseq]
  exact fun h => known _ h

/-- SR 5c,e. Filtering by any base predicate is the unique longest
subsequence confined to that predicate. -/
theorem longest_family (xs : List Nat) (p : Nat → Bool) {ys : List Nat}
    (sub : ys.Sublist xs) (onlyP : ∀ x ∈ ys, p x = true) :
    ys.length ≤ (xs.filter p).length ∧
    (ys.length = (xs.filter p).length → ys = xs.filter p) := by
  have h := sub.filter p
  rw [List.filter_eq_self.mpr onlyP] at h
  exact ⟨h.length_le, h.eq_of_length⟩

theorem ntseq_restrict (order xs ys : List Nat) (sub : ∀ x ∈ xs, x ∈ ys) :
    ntseq (ntseq order ys) xs = ntseq order xs := by
  unfold ntseq
  rw [List.filter_filter]
  apply List.filter_congr
  intro x _
  by_cases mem : x ∈ xs
  · simp [mem,sub x mem]
  · simp [mem]

theorem ntseq_idem (order ts : List Nat) :
    ntseq order (ntseq order ts) = ntseq order ts := by
  unfold ntseq
  apply List.filter_congr
  intro x hx
  simp [hx]

theorem ntseq_invariant (order : List Nat) {xs ys : List Nat} (same : ∀ x, x ∈ xs ↔ x ∈ ys) :
    ntseq order xs = ntseq order ys := by
  unfold ntseq
  apply List.filter_congr
  intro x _
  simp [same]

/-- Filtering a sequence preserves the relative position of any
retained pair, including when other descriptors are added (SR 5u). -/
theorem filter_positions (xs : List Nat) (p : Nat → Bool) (a b : Nat)
    (ha : p a = true) (hb : p b = true) :
    (xs.filter p).idxOf a < (xs.filter p).idxOf b ↔ xs.idxOf a < xs.idxOf b := by
  induction xs with
  | nil => simp
  | cons h t ih =>
    by_cases ea : h = a
    · subst h
      by_cases eb : a = b
      · simp [eb]
      · have h : (a == b) = false := by simp [eb]
        simp [List.idxOf_cons,ha,h]
    by_cases eb : h = b
    · subst h; simp [hb]
    have fa : (h == a) = false := by simp [ea]
    have fb : (h == b) = false := by simp [eb]
    cases ph : p h <;> simp [List.idxOf_cons,ph,fa,fb,ih]

theorem ntseq_pair_consistency (order xs ys : List Nat) (a b : Nat)
    (ax : a ∈ xs) (bx : b ∈ xs) (ay : a ∈ ys) (by' : b ∈ ys) :
    (ntseq order xs).idxOf a < (ntseq order xs).idxOf b ↔
    (ntseq order ys).idxOf a < (ntseq order ys).idxOf b := by
  unfold ntseq
  rw [filter_positions order (xs.contains ·) a b (by simp [ax]) (by simp [bx]),
      filter_positions order (ys.contains ·) a b (by simp [ay]) (by simp [by'])]

def checkedOrder (policy : FirstDestination) (cat : Nat → OrderType) (order ts : List Nat) :
    Option (List Nat) :=
  if orderValid policy cat order && ts.all (order.contains ·) then some (ntseq order ts) else none

theorem checkedOrder_sound {p cat order ts result} (h : checkedOrder p cat order ts = some result) :
    result.Nodup ∧ (∀ x, x ∈ result ↔ x ∈ ts) ∧
    ∀ i ∈ result, ∀ j ∈ result, requiresBefore p cat (fun x => order.idxOf x) i j = true →
      result.idxOf i < result.idxOf j := by
  unfold checkedOrder at h
  split at h
  · rename_i valid
    cases h
    obtain ⟨ok,known⟩ := Bool.and_eq_true_iff.mp valid
    obtain ⟨nd,pairs⟩ := (orderValid_iff ..).mp ok
    simp at known
    obtain ⟨once,mem⟩ := ntseq_once nd known
    refine ⟨once,mem,?_⟩
    intro i hi j hj cmp
    have ih := (mem i).mp hi
    have jh := (mem j).mp hj
    apply (filter_positions order (ts.contains ·) i j (by simp [ih]) (by simp [jh])).mpr
    exact (pairs i (known i ih)).2 j (known j jh) cmp
  · contradiction

/-- A concrete SR 5h,l,m cycle. IDs 0–2 are scalar types, 3–5 their
single-property records and 6–8 node references A, B and C. -/
def triangleCatalog (id : Nat) : OrderType :=
  { body := match id with
    | 0 => .number true ⟨false,31,0⟩
    | 1 => .number true ⟨false,63,0⟩
    | 2 => .number false ⟨false,53,0⟩
    | 3 => .record [("x",0)]
    | 4 => .record [("x",1)]
    | 5 => .record [("x",2)]
    | 6 => .node ["L","M"] 5
    | 7 => .node ["L"] 3
    | 8 => .node ["N"] 4
    | _ => .boolean }

theorem triangle_impossible (p : FirstDestination) (pos : Nat → Nat)
    (honor : ∀ i < 9, ∀ j < 9, requiresBefore p triangleCatalog pos i j = true → pos i < pos j) :
    False := by
  have small : pos 0 < pos 1 := honor 0 (by decide) 1 (by decide) (by rfl)
  have exactFirst : pos 1 < pos 2 := honor 1 (by decide) 2 (by decide) (by rfl)
  have r34 : pos 3 < pos 4 := by
    apply honor 3 (by decide) 4 (by decide)
    change decide (pos 0 < pos 1) && true = true
    simp [small]
  have r45 : pos 4 < pos 5 := by
    apply honor 4 (by decide) 5 (by decide)
    change decide (pos 1 < pos 2) && true = true
    simp [exactFirst]
  have ab := honor 6 (by decide) 7 (by decide) (by rfl)
  have bc : pos 7 < pos 8 := by
    apply honor 7 (by decide) 8 (by decide)
    change decide (pos 3 < pos 4) = true
    simp [r34]
  have ca : pos 8 < pos 6 := by
    apply honor 8 (by decide) 6 (by decide)
    change decide (pos 4 < pos 5) = true
    simp [r45]
  exact noPrecedenceTriangle pos 6 7 8 ab bc ca

theorem triangle_rejected (p : FirstDestination) (order : List Nat)
    (complete : ∀ i < 9, i ∈ order) : orderValid p triangleCatalog order = false := by
  cases eq : orderValid p triangleCatalog order with
  | false => rfl
  | true =>
    have rules := ((orderValid_iff ..).mp eq).2
    exact (triangle_impossible p (fun x => order.idxOf x)
      (fun i hi j hj => (rules i (complete i hi)).2 j (complete j hj))).elim

/-- A finite reference solver for small dependency-closed catalogs.
It constructs the catalog order once. Re-sorting each subset in
isolation would lose the cross-set consistency guaranteed by SR 5u. -/
def insertPositions (a : Nat) : List Nat → List (List Nat)
  | [] => [[a]]
  | b::bs => (a::b::bs) :: (insertPositions a bs).map (b :: ·)

theorem insertPositions_all (a : Nat) (l r : List Nat) :
    l ++ a::r ∈ insertPositions a (l ++ r) := by
  induction l with
  | nil => cases r <;> simp [insertPositions]
  | cons b bs ih =>
    simp only [List.cons_append, insertPositions]
    exact List.mem_cons_of_mem _ (List.mem_map_of_mem ih)

theorem insertPositions_perm (a : Nat) (xs ys : List Nat) (mem : ys ∈ insertPositions a xs) :
    ys.Perm (a :: xs) := by
  induction xs generalizing ys with
  | nil => simp [insertPositions] at mem; rw [mem]
  | cons b bs ih =>
    rw [insertPositions] at mem
    rcases List.mem_cons.mp mem with h|h
    · rw [h]
    obtain ⟨tail,hit,rfl⟩ := List.mem_map.mp h
    exact ((ih tail hit).cons b).trans (.swap a b bs)

def possibleOrders : List Nat → List (List Nat)
  | [] => [[]]
  | a::xs => (possibleOrders xs).flatMap (insertPositions a)

theorem possibleOrders_iff (xs ys : List Nat) : ys ∈ possibleOrders xs ↔ ys.Perm xs := by
  induction xs generalizing ys with
  | nil => simp [possibleOrders]
  | cons a xs ih =>
    rw [possibleOrders,List.mem_flatMap]
    constructor
    · rintro ⟨other,mem,place⟩
      exact (insertPositions_perm a other ys place).trans (((ih other).mp mem).cons a)
    · intro h
      obtain ⟨l,r,eq⟩ := List.append_of_mem (h.mem_iff.mpr (List.mem_cons_self (a := a)))
      subst ys
      exact ⟨l ++ r, (ih _).mpr (List.Perm.cons_inv (List.perm_middle.symm.trans h)),
        insertPositions_all a l r⟩

def solveOrder (policy : FirstDestination) (cat : Nat → OrderType) (ids : List Nat) :=
  (possibleOrders ids).find? (orderValid policy cat)

theorem solveOrder_sound {p cat ids result} (ok : solveOrder p cat ids = some result) :
    result.Perm ids ∧ orderValid p cat result = true :=
  ⟨(possibleOrders_iff ids result).mp (List.mem_of_find?_eq_some ok), List.find?_some ok⟩

theorem solveOrder_none_iff (p cat ids) : solveOrder p cat ids = none ↔
    ¬∃ result, List.Perm result ids ∧ orderValid p cat result = true := by
  simp only [solveOrder, List.find?_eq_none, possibleOrders_iff]
  grind

theorem triangle_unsatisfiable (p : FirstDestination) :
    solveOrder p triangleCatalog (List.range 9) = none := by
  rw [solveOrder_none_iff]
  rintro ⟨order,perm,ok⟩
  have bad := triangle_rejected p order (fun i h => perm.mem_iff.mpr (List.mem_range.mpr h))
  exact Bool.noConfusion (bad.symm.trans ok)

/-! ## Union normal forms and the §22.20 order

The leaf IDs are interned material static types. Unions occur only at
the current depth: a record field or list element is itself a catalog
reference, never a second source of components at this depth. -/
inductive UnionTree where
  | empty | null | any | atom (id : Nat)
  | join (left right : UnionTree)
  deriving Repr

/-- An empty component list represents NOTHING, or NULL if nullable.
The same bit applies to every component. One ID is a static result. -/
structure UnionForm where
  nullable : Bool
  universal : Bool
  ids : List Nat
  deriving Repr, DecidableEq

def UnionForm.merge (a b : UnionForm) : UnionForm :=
  ⟨a.nullable || b.nullable, a.universal || b.universal, a.ids ++ b.ids⟩

def flattenUnion : UnionTree → UnionForm
  | .empty => ⟨false,false,[]⟩
  | .null => ⟨true,false,[]⟩
  | .any => ⟨false,true,[]⟩
  | .atom i => ⟨false,false,[i]⟩
  | .join a b => (flattenUnion a).merge (flattenUnion b)

theorem flatten_assoc (a b c : UnionTree) :
    flattenUnion (.join (.join a b) c) = flattenUnion (.join a (.join b c)) := by
  simp [flattenUnion, UnionForm.merge, Bool.or_assoc]

/-- The C descriptor distinguishes omitted scalar bounds from an
explicit bound. The intern table supplies that bit and the ID of a
regular list with the same bound and element type as a group list. -/
structure UnionSchema where
  cat : Nat → OrderType
  unbounded : Nat → Bool
  regular : Nat → Nat

def UnionSchema.staticAtom (s : UnionSchema) (i : Nat) : Bool :=
  let t := s.cat i
  t.material.isNone && t.body.family != .immaterial && t.body.family != .dynamic

def UnionSchema.openTop (s : UnionSchema) (i : Nat) : Bool :=
  (s.cat i).isOpen && match (s.cat i).body with
    | .list _ bound _ => bound.isNone
    | _ => true

def UnionSchema.unboundedScalar (s : UnionSchema) (i : Nat) : Bool :=
  match (s.cat i).body with
  | .character .. | .bytes .. | .number .. => s.unbounded i
  | _ => false

def UnionSchema.absorbs (s : UnionSchema) (i j : Nat) : Bool :=
  (s.cat i).body.family == (s.cat j).body.family &&
    ((s.openTop i && !s.openTop j) || (s.unboundedScalar i && !s.unboundedScalar j))

def regularList (t : OrderType) : Bool :=
  match t.body with | .list false .. => true | _ => false

def groupList (t : OrderType) : Bool :=
  match t.body with | .list true .. => true | _ => false

def UnionSchema.listImageOK (s : UnionSchema) (i : Nat) : Bool :=
  let t := s.cat i
  let u := s.cat (s.regular i)
  match t.body, u.body with
  | .list true b x, .list false c y => t.isOpen == u.isOpen && b == c && x == y
  | _, _ => false

def UnionSchema.asRegular (s : UnionSchema) (mix : Bool) (i : Nat) : Nat :=
  if mix && groupList (s.cat i) then s.regular i else i

def UnionSchema.prepare (s : UnionSchema) (xs : List Nat) : List Nat :=
  let mix := xs.any (regularList ∘ s.cat)
  (xs.filter fun i => !xs.any (s.absorbs · i)).map (s.asRegular mix)

/-- A certificate for the canonical component set. It also prevents a
malformed intern table from introducing an invalid replacement ID. -/
def UnionSchema.reduced (s : UnionSchema) (xs : List Nat) : Bool :=
  xs.all fun i => s.staticAtom i && !xs.any (s.absorbs · i) &&
    !(xs.any (regularList ∘ s.cat) && groupList (s.cat i))

theorem UnionSchema.prepare_reduced {s : UnionSchema} {xs} (ok : s.reduced xs) :
    s.prepare xs = xs := by
  simp only [UnionSchema.reduced, List.all_eq_true, Bool.and_eq_true] at ok
  unfold UnionSchema.prepare
  rw [List.filter_eq_self.mpr (fun i hi => (ok i hi).1.2)]
  apply List.map_congr_left (g := id) (l := xs) _ |>.trans (List.map_id _)
  intro i hi
  unfold asRegular
  split
  · rename_i bad
    have h := (ok i hi).2
    rw [bad] at h
    contradiction
  · rfl

/-- SR 89j. Check precedence on the surviving IDs. The order may
include additional dependencies such as record types for properties. -/
def normalizeForm (p : FirstDestination) (s : UnionSchema) (order : List Nat) (u : UnionForm) :
    Option UnionForm := do
  if !u.ids.all s.staticAtom then none
  else if u.universal then some ⟨u.nullable,true,[]⟩
  else
    let mix := u.ids.any (regularList ∘ s.cat)
    if !u.ids.all (fun i => !(mix && groupList (s.cat i)) || s.listImageOK i) then none
    else
      let ids ← checkedOrder p s.cat order (s.prepare u.ids)
      if s.reduced ids then some ⟨u.nullable,false,ids⟩ else none

def normalizeUnion (p : FirstDestination) (s : UnionSchema) (order : List Nat) (u : UnionTree) :=
  normalizeForm p s order (flattenUnion u)

theorem normalize_closed {p s order u r}
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false) :
    r.nullable = u.nullable ∧ r.universal = false ∧ s.reduced r.ids ∧
    checkedOrder p s.cat order (s.prepare u.ids) = some r.ids := by
  unfold normalizeForm at ok
  simp only [closed, Bool.false_eq_true, ↓reduceIte, Option.bind_eq_bind] at ok
  split at ok
  · contradiction
  split at ok
  · contradiction
  cases eq : checkedOrder p s.cat order (s.prepare u.ids) with
  | none => simp [eq] at ok
  | some ids =>
    by_cases red : s.reduced ids = true
    · simp [eq,red] at ok
      subst r
      exact ⟨rfl,rfl,red,rfl⟩
    · simp [eq,red] at ok

theorem normalize_ordered {p s order u r}
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false) :
    r.ids.Nodup ∧ (∀ x, x ∈ r.ids ↔ x ∈ s.prepare u.ids) ∧
    ∀ i ∈ r.ids, ∀ j ∈ r.ids, requiresBefore p s.cat (fun x => order.idxOf x) i j = true →
      r.ids.idxOf i < r.ids.idxOf j :=
  checkedOrder_sound (normalize_closed ok closed).2.2.2

theorem checkedOrder_again {p cat order xs ys}
    (ok : checkedOrder p cat order xs = some ys) : checkedOrder p cat order ys = some ys := by
  unfold checkedOrder at *
  split at ok
  · rename_i good
    cases ok
    have inside : (ntseq order xs).all (order.contains ·) = true := by
      simp only [List.all_eq_true]
      intro x hx
      exact List.contains_iff_mem.mpr (List.mem_filter.mp hx).1
    rw [inside, (Bool.and_eq_true_iff.mp good).1, ntseq_idem]
    rfl
  · contradiction

theorem normalize_idem {p s order u r} (ok : normalizeForm p s order u = some r) :
    normalizeForm p s order r = some r := by
  cases op : u.universal with
  | true =>
    unfold normalizeForm at ok
    split at ok
    · contradiction
    simp at ok
    subst r
    simp [normalizeForm]
  | false =>
    obtain ⟨_,closed,red,seq⟩ := normalize_closed ok op
    have atoms : r.ids.all s.staticAtom = true :=
      List.all_eq_true.mpr fun i hi => (Bool.and_eq_true_iff.mp
        (Bool.and_eq_true_iff.mp (List.all_eq_true.mp red i hi)).1).1
    have image : r.ids.all (fun i => !(r.ids.any (regularList ∘ s.cat) &&
        groupList (s.cat i)) || s.listImageOK i) = true :=
      List.all_eq_true.mpr fun i hi => Bool.or_eq_true_iff.mpr
        (.inl (Bool.and_eq_true_iff.mp (List.all_eq_true.mp red i hi)).2)
    simp only [normalizeForm, atoms, closed, image, UnionSchema.prepare_reduced red,
      checkedOrder_again seq, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
      Option.bind_eq_bind, Option.bind_some, red]
    rw [← closed]


/-! ## Pair ranks in src/query/types.c, gql_order_types

For each later/earlier pair the C loop increments exactly one rank:
the earlier slot when the later descriptor sorts first, the later slot
otherwise. Project the array updates onto a fixed descriptor. The
canonical input is already deduplicated. -/
def pairRank (lt : Nat → Nat → Bool) (x : Nat) : List Nat → Nat
  | [] => 0
  | a :: rest =>
    if x = a then (rest.filter (lt · x)).length
    else pairRank lt x rest + (if lt x a then 0 else 1)

def precedesAt (order : List Nat) (i j : Nat) : Bool := decide (order.idxOf i < order.idxOf j)

theorem idx_member {α : Type} [DecidableEq α] (xs : List α) (x : α) (hx : x ∈ xs) :
    xs[xs.idxOf x]? = some x := by
  induction xs with
  | nil => contradiction
  | cons a xs ih =>
    by_cases eq : a = x
    · subst a; simp
    · have no : (a == x) = false := by simp [eq]
      simp [List.idxOf_cons,no,ih (by simpa [eq,Ne.symm eq] using hx)]

theorem idx_injective {xs : List Nat} {a b : Nat} (ha : a ∈ xs) (hb : b ∈ xs)
    (same : xs.idxOf a = xs.idxOf b) : a = b := by
  have both := idx_member xs a ha
  rw [same,idx_member xs b hb] at both
  exact (Option.some.inj both).symm

theorem pairRank_count {xs order : List Nat} {lt : Nat → Nat → Bool}
    (nd : xs.Nodup) (known : ∀ i ∈ xs, i ∈ order)
    (cmp : ∀ i ∈ xs, ∀ j ∈ xs, lt i j = precedesAt order i j)
    (x : Nat) (hx : x ∈ xs) :
    pairRank lt x xs = (xs.filter (fun i => precedesAt order i x)).length := by
  induction xs with
  | nil => contradiction
  | cons a xs ih =>
    obtain ⟨fresh,tail⟩ := List.nodup_cons.mp nd
    have sub : ∀ i ∈ xs, i ∈ a :: xs := fun i hi => .tail a hi
    have head : a ∈ a :: xs := .head _
    by_cases eq : x = a
    · subst x
      have same := List.filter_congr (l := xs) (fun i hi => cmp i (sub i hi) a head)
      simp [pairRank, same, precedesAt]
    · have mem : x ∈ xs := (List.mem_cons.mp hx).resolve_left eq
      have recEq := ih tail (fun i hi => known i (sub i hi))
        (fun i hi j hj => cmp i (sub i hi) j (sub j hj)) mem
      have ne : order.idxOf x ≠ order.idxOf a :=
        fun h => eq (idx_injective (known x hx) (known a head) h)
      rw [pairRank, if_neg eq,recEq,cmp x hx a head,List.filter_cons]
      by_cases smaller : order.idxOf x < order.idxOf a
      · simp [precedesAt, smaller, Nat.not_lt_of_ge (Nat.le_of_lt smaller)]
      · have other : order.idxOf a < order.idxOf x := by omega
        simp [precedesAt, smaller, other]

theorem preceding_count (xs : List Nat) (nd : xs.Nodup) (x : Nat) (hx : x ∈ xs) :
    (xs.filter (fun i => precedesAt xs i x)).length = xs.idxOf x := by
  induction xs with
  | nil => contradiction
  | cons a xs ih =>
    obtain ⟨fresh,tail⟩ := List.nodup_cons.mp nd
    by_cases eq : a = x
    · subst a; simp [precedesAt]
    · have no : (a == x) = false := by simp [eq]
      have mem : x ∈ xs := (List.mem_cons.mp hx).resolve_left (Ne.symm eq)
      have same : xs.filter (fun i => precedesAt (a :: xs) i x) =
          xs.filter (fun i => precedesAt xs i x) := by
        apply List.filter_congr
        intro i hi
        have ne : a ≠ i := fun h => fresh (h.symm ▸ hi)
        have noI : (a == i) = false := by simp [ne]
        simp [precedesAt,List.idxOf_cons,no,noI]
      rw [List.filter_cons,same]
      have head : precedesAt (a :: xs) a x := by simp [precedesAt,List.idxOf_cons,no]
      simp [head,ih tail mem,List.idxOf_cons,no]

theorem count_unique {xs : List Nat} (nd : xs.Nodup) (x : Nat) (mem : x ∈ xs) :
    xs.count x = 1 := by
  induction xs with
  | nil => contradiction
  | cons a xs ih =>
    obtain ⟨fresh,tail⟩ := List.nodup_cons.mp nd
    by_cases eq : a = x
    · subst a
      simp [List.count_eq_zero_of_not_mem fresh]
    · have no : (a == x) = false := by simp [eq]
      simp [List.count_cons,no,ih tail ((List.mem_cons.mp mem).resolve_left (Ne.symm eq))]

theorem dedup_perm {xs ys : List Nat} (nx : xs.Nodup) (ny : ys.Nodup)
    (same : ∀ i, i ∈ xs ↔ i ∈ ys) : xs.Perm ys := by
  apply List.perm_iff_count.mpr
  intro i
  by_cases h : i ∈ xs
  · rw [count_unique nx i h,count_unique ny i ((same i).mp h)]
  · have no := mt (same i).mpr h
    rw [List.count_eq_zero_of_not_mem h,List.count_eq_zero_of_not_mem no]

/-- If the C sign agrees with the certified global order on surviving
pairs, every rank is the corresponding index of NTSEQ. In particular,
the positions are in range, distinct and independent of input order. -/
theorem pairRank_index {order ids xs : List Nat} {lt : Nat → Nat → Bool}
    (valid : order.Nodup) (known : ∀ i ∈ ids, i ∈ order)
    (unique : xs.Nodup) (dedup : ∀ i, i ∈ xs ↔ i ∈ ids)
    (cmp : ∀ i ∈ xs, ∀ j ∈ xs, lt i j = precedesAt order i j)
    (x : Nat) (hx : x ∈ xs) :
    pairRank lt x xs = (ntseq order ids).idxOf x := by
  obtain ⟨nd,mem⟩ := ntseq_once valid known
  have perm := dedup_perm unique nd (fun i => (dedup i).trans (mem i).symm)
  have known' : ∀ i ∈ xs, i ∈ order := fun i h => known _ ((dedup i).mp h)
  rw [pairRank_count unique known' cmp x hx, (perm.filter (precedesAt order · x)).length_eq]
  refine Eq.trans ?_ (preceding_count _ nd x (perm.mem_iff.mp hx))
  apply congrArg List.length
  apply List.filter_congr
  intro i hi
  unfold precedesAt
  let rel := (filter_positions order (ids.contains ·) i x
    (by simp [(mem i).mp hi]) (by simp [(dedup x).mp hx])).symm
  exact decide_eq_decide.mpr rel

/-- The postcondition of writing ID x to ordered[rank[x]] in the C loop. -/
def RankLayout (lt : Nat → Nat → Bool) (xs out : List Nat) : Prop :=
  out.Perm xs ∧ ∀ x ∈ xs, out[pairRank lt x xs]? = some x

theorem normalize_rank_layout {p s order u r xs lt}
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false)
    (unique : List.Nodup xs) (dedup : ∀ i, i ∈ xs ↔ i ∈ s.prepare u.ids)
    (cmp : ∀ i ∈ xs, ∀ j ∈ xs, lt i j = precedesAt order i j) :
    RankLayout lt xs r.ids := by
  have checked := (normalize_closed ok closed).2.2.2
  unfold checkedOrder at checked
  split at checked
  · rename_i good
    obtain ⟨valid,allIn⟩ := Bool.and_eq_true_iff.mp good
    have nd := ((orderValid_iff ..).mp valid).1
    have known : ∀ i ∈ s.prepare u.ids, i ∈ order := by simpa using allIn
    obtain ⟨n,mem⟩ := ntseq_once nd known
    rw [← Option.some.inj checked]
    refine ⟨dedup_perm n unique (fun i => (mem i).trans (dedup i).symm),?_⟩
    intro x hx
    rw [pairRank_index nd known unique dedup cmp x hx]
    exact idx_member _ _ ((mem x).mpr ((dedup x).mp hx))
  · contradiction

theorem RankLayout.no_collision {lt xs out} (h : RankLayout lt xs out)
    {x y} (hx : x ∈ xs) (hy : y ∈ xs) (eq : pairRank lt x xs = pairRank lt y xs) : x = y := by
  have a := h.2 x hx
  rw [eq,h.2 y hy] at a
  exact (Option.some.inj a).symm

theorem index_at {xs : List Nat} (nd : xs.Nodup) (i : Nat) (hi : i < xs.length) :
    xs.idxOf xs[i] = i := by
  induction xs generalizing i with
  | nil => simp at hi
  | cons a xs ih =>
    obtain ⟨fresh,tail⟩ := List.nodup_cons.mp nd
    cases i with
    | zero => simp
    | succ i =>
      have h : i < xs.length := by simpa using hi
      have ne : (a == xs[i]) = false := by
        have neq : a ≠ xs[i] := by
          intro eq
          apply fresh
          rw [eq]
          exact List.getElem_mem h
        simp [neq]
      simp [List.idxOf_cons, ne, ih tail i h]

theorem normalize_rank_unique {p s order u r xs lt out}
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false)
    (unique : List.Nodup xs) (dedup : ∀ i, i ∈ xs ↔ i ∈ s.prepare u.ids)
    (cmp : ∀ i ∈ xs, ∀ j ∈ xs, lt i j = precedesAt order i j)
    (written : RankLayout lt xs out) : out = r.ids := by
  have spec := normalize_rank_layout ok closed unique dedup cmp
  have nd := (normalize_ordered ok closed).1
  apply List.ext_getElem (written.1.trans spec.1.symm).length_eq
  intro i hi hj
  have mem := spec.1.mem_iff.mp (List.getElem_mem hj)
  have slot := spec.2 _ mem
  have pos := (List.getElem?_eq_some_iff.mp slot)
  obtain ⟨h,eq⟩ := pos
  have ix := index_at nd _ h
  rw [eq,index_at nd i hj] at ix
  have actual := written.2 _ mem
  rw [← ix] at actual
  exact (List.getElem?_eq_some_iff.mp actual).choose_spec


/-! ## Refinement of the two scans and adjacent deduplication

At this layer a family mask is its membership predicate. Open list
bounds and unbounded scalar metadata are supplied by the schema. -/
def familyMask (s : UnionSchema) (xs : List Nat) (flag : Nat → Bool) (f : TypeFamily) : Bool :=
  xs.any fun i => (s.cat i).body.family == f && flag i

def keepComponent (s : UnionSchema) (xs : List Nat) (i : Nat) : Bool :=
  let f := (s.cat i).body.family
  !(familyMask s xs s.openTop f && !s.openTop i) &&
    !(familyMask s xs s.unboundedScalar f && !s.unboundedScalar i)

def maskPrepare (s : UnionSchema) (xs : List Nat) : List Nat :=
  let regular := xs.any (regularList ∘ s.cat)
  (xs.filter (keepComponent s xs)).map (s.asRegular regular)

theorem mask_absorption (s : UnionSchema) (xs : List Nat) (i : Nat) :
    keepComponent s xs i = !xs.any (s.absorbs · i) := by
  unfold keepComponent familyMask
  induction xs with
  | nil => simp
  | cons a xs ih =>
    simp only [List.any_cons,UnionSchema.absorbs] at *
    grind

theorem mask_prepare_eq (s : UnionSchema) (xs : List Nat) :
    maskPrepare s xs = s.prepare xs := by
  unfold maskPrepare UnionSchema.prepare
  rw [List.filter_congr (fun i _ => mask_absorption s xs i)]

/-- Consecutive equal IDs have identical payloads, so retaining the
first or last copy is unobservable. -/
def compactRuns : List Nat → List Nat
  | [] => []
  | [x] => [x]
  | x :: y :: xs =>
    if x = y then compactRuns (y :: xs) else x :: compactRuns (y :: xs)

theorem compact_members (xs : List Nat) (x : Nat) :
    x ∈ compactRuns xs ↔ x ∈ xs := by
  match xs with
  | [] | [_] => simp [compactRuns]
  | a :: b :: rest =>
    rw [compactRuns]
    split
    · rename_i eq
      simp [compact_members (b :: rest) x,eq]
    · simp [compact_members (b :: rest) x]

theorem compact_unique {key : Nat → Nat} (injective : ∀ a b, key a = key b → a = b)
    (xs : List Nat) (sorted : xs.Pairwise (fun a b => key a ≤ key b)) :
    (compactRuns xs).Nodup := by
  match xs with
  | [] | [_] => simp [compactRuns]
  | a :: b :: rest =>
    obtain ⟨all,tail⟩ := List.pairwise_cons.mp sorted
    have ih := compact_unique injective (b :: rest) tail
    rw [compactRuns]
    split
    · exact ih
    · rename_i ne
      refine List.nodup_cons.mpr ⟨?_,ih⟩
      intro h
      have occurs := (compact_members _ _).mp h
      have after := (List.mem_cons.mp occurs).resolve_left ne
      exact ne (injective a b (Nat.le_antisymm (all b (.head _))
        ((List.pairwise_cons.mp tail).1 a after)))

def canonicalIds (key : Nat → Nat) (xs : List Nat) :=
  compactRuns (xs.mergeSort (fun a b => decide (key a ≤ key b)))

theorem canonical_set {key : Nat → Nat} (injective : ∀ a b, key a = key b → a = b)
    (xs : List Nat) : (canonicalIds key xs).Nodup ∧ ∀ i, i ∈ canonicalIds key xs ↔ i ∈ xs := by
  unfold canonicalIds
  constructor
  · apply compact_unique injective
    simpa only [decide_eq_true_eq] using
      List.pairwise_mergeSort (le := fun a b => decide (key a ≤ key b))
        (by intro a b c h k; exact decide_eq_true (Nat.le_trans (of_decide_eq_true h) (of_decide_eq_true k)))
        (by intro a b; rcases Nat.le_total (key a) (key b) with h|h <;> simp [h]) xs
  · intro i
    exact (compact_members _ _).trans (List.mergeSort_perm xs _).mem_iff

/-- For any injective canonical key, compatible comparison sign and
successful closed normalization, the rank writes yield precisely its
component order. The hypothesis on lt is limited to surviving IDs. -/
theorem normalization_refinement {p s order u r key lt out}
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false)
    (injective : ∀ a b, key a = key b → a = b)
    (cmp : ∀ i ∈ r.ids, ∀ j ∈ r.ids, lt i j = precedesAt order i j)
    (written : RankLayout lt (canonicalIds key (maskPrepare s u.ids)) out) :
    out = r.ids := by
  rw [mask_prepare_eq] at written
  obtain ⟨nd,mem⟩ := canonical_set injective (s.prepare u.ids)
  have same := (normalize_ordered ok closed).2.1
  exact normalize_rank_unique ok closed nd mem (fun i hi j hj =>
    cmp i ((same i).mpr ((mem i).mp hi)) j ((same j).mpr ((mem j).mp hj))) written

theorem any_same (f : Nat → Bool) {xs ys : List Nat}
    (same : ∀ i, i ∈ xs ↔ i ∈ ys) : xs.any f = ys.any f := by
  apply Bool.eq_iff_iff.mpr
  simp only [List.any_eq_true,same]

theorem prepared_same (s : UnionSchema) {xs ys : List Nat}
    (same : ∀ i, i ∈ xs ↔ i ∈ ys) (x : Nat) :
    x ∈ s.prepare xs ↔ x ∈ s.prepare ys := by
  have test : (fun i => !xs.any (s.absorbs · i)) = (fun i => !ys.any (s.absorbs · i)) :=
    funext (fun i => congrArg Bool.not (any_same (s.absorbs · i) same))
  unfold UnionSchema.prepare
  rw [test,any_same (regularList ∘ s.cat) same]
  simp only [List.mem_map,List.mem_filter,same]

/-- Duplicate and input-order independence, including rejection for
unknown IDs or incomplete dependencies. -/
theorem normalize_invariant (p s order nullable universal) {xs ys : List Nat}
    (same : ∀ i, i ∈ xs ↔ i ∈ ys) :
    normalizeForm p s order ⟨nullable,universal,xs⟩ =
    normalizeForm p s order ⟨nullable,universal,ys⟩ := by
  simp only [normalizeForm,checkedOrder,
    any_same (regularList ∘ s.cat) same, ntseq_invariant order (prepared_same s same)]
  have all_eq (f : Nat → Bool) : xs.all f = ys.all f := by
    apply Bool.eq_iff_iff.mpr
    simp only [List.all_eq_true,same]
  have checked : ((s.prepare xs).all (order.contains ·)) =
      ((s.prepare ys).all (order.contains ·)) := by
    apply Bool.eq_iff_iff.mpr
    simp only [List.all_eq_true,prepared_same s same]
  simp only [all_eq,checked]

theorem normalize_comm (p s order a b) :
    normalizeUnion p s order (.join a b) = normalizeUnion p s order (.join b a) := by
  unfold normalizeUnion
  simp only [flattenUnion,UnionForm.merge]
  rw [Bool.or_comm (flattenUnion a).nullable, Bool.or_comm (flattenUnion a).universal]
  apply normalize_invariant
  intro i
  simp [or_comm]


/-- §20.9 GR 5a. Missing group, empty group and NULL member are distinct.
For ALL, the sequence produced by §22.7 is already the collection. -/
def horizontalAll (f : α → Option β) (group : Option (List α)) : Option (List (Option β)) :=
  group.map (mapGroup () (fun _ x => f x))

def countAll (xs : Option (List α)) : Option Nat := xs.map List.length

theorem horizontal_count (f : α → Option β) (group : Option (List α)) :
    countAll (horizontalAll f group) = countAll group := by
  cases group <;> simp [countAll, horizontalAll, mapGroup]

theorem horizontal_append (f : α → Option β) (xs ys : List α) :
    horizontalAll f (some (xs ++ ys)) =
    some ((xs.map f) ++ (ys.map f)) := by simp [horizontalAll, mapGroup]

/-- §20.9 GR 5b. Vertical ALL drops nulls before reduction. Warning and
precision handling are not modeled. -/
def verticalAll (xs : List (Option α)) : List α := xs.filterMap id

def sumValues : List Int → Option Int
  | [] => none
  | x :: xs => some (x + xs.sum)

theorem vertical_count_le (xs : List (Option α)) :
    (verticalAll xs).length ≤ xs.length := by
  induction xs with
  | nil => exact Nat.le_refl _
  | cons x xs ih =>
    unfold verticalAll at *
    cases x <;> simp <;> omega

theorem vertical_sum_null (xs : List (Option Int)) :
    sumValues (verticalAll (none :: xs)) = sumValues (verticalAll xs) := rfl

theorem sumValues_some_iff (xs : List Int) (n : Int) :
    sumValues xs = some n ↔ xs ≠ [] ∧ xs.sum = n := by
  cases xs <;> simp [sumValues]

/-- Every successful SET reads its right-hand sides from the prior snapshot. -/
theorem setProperties_snapshot {κ α : Type} [DecidableEq κ] (prior after : κ → α)
    (edits : List (κ × ((κ → α) → α))) (k : κ) (f : (κ → α) → α)
    (ok : setProperties prior edits = .ok after) (hit : edits.lookup k = some f) :
    after k = f prior := by
  unfold setProperties at ok
  split at ok
  · cases ok; simp [hit]
  · contradiction

theorem setProperties_untouched {κ α : Type} [DecidableEq κ] (prior after : κ → α)
    (edits : List (κ × ((κ → α) → α))) (k : κ)
    (ok : setProperties prior edits = .ok after) (miss : edits.lookup k = none) :
    after k = prior k := by
  unfold setProperties at ok
  split at ok
  · cases ok; simp [miss]
  · contradiction

def removeProperties [DecidableEq κ] (prior : κ → Option α) (keys : List κ) (k : κ) : Option α :=
  if k ∈ keys then none else prior k

theorem removeProperties_idempotent [DecidableEq κ] (prior : κ → Option α) (keys : List κ) :
    removeProperties (removeProperties prior keys) keys = removeProperties prior keys := by
  funext k; by_cases h : k ∈ keys <;> simp [removeProperties, h]

/-- Effect on a single graph, after selecting the nodes and edges to delete. -/
def detachDelete (g : Graph) (nodes edges : List Id) : Graph :=
  { nodes := g.nodes.filter (fun n => !nodes.contains n.id)
    edges := g.edges.filter (fun e =>
      !edges.contains e.id && !nodes.contains e.src && !nodes.contains e.dst) }

theorem detachDelete_edge (g : Graph) (nodes edges : List Id) (e : Edge) :
    e ∈ (detachDelete g nodes edges).edges ↔
      e ∈ g.edges ∧ e.id ∉ edges ∧ e.src ∉ nodes ∧ e.dst ∉ nodes := by
  simp [detachDelete, and_assoc]

theorem detachDelete_node (g : Graph) (nodes edges : List Id) (n : Node) :
    n ∈ (detachDelete g nodes edges).nodes ↔ n ∈ g.nodes ∧ n.id ∉ nodes := by
  simp [detachDelete]

/-! ## Effective precision in src/query/types.c

Only the sign of an effective precision difference is observable.
At binary precisions through 256, 3322 / 1000 separates every pair
exactly. The certificate uses integer powers, not logarithm evaluation. -/
def precisionUnits (p : NumericSpec) : Nat :=
  if p.decimal then 3322 * p.precision else 1000 * p.precision

set_option maxHeartbeats 2000000 in
theorem decimal_window (n : Nat) (lo : 0 < n) (hi : n < 78) :
    2 ^ (3322 * n / 1000) < 10 ^ n ∧ 10 ^ n < 2 ^ (3322 * n / 1000 + 1) ∧
    3322 * n % 1000 ≠ 0 := by
  have h : (List.range 78).all (fun k => decide (k = 0 ∨
      (2 ^ (3322 * k / 1000) < 10 ^ k ∧ 10 ^ k < 2 ^ (3322 * k / 1000 + 1) ∧
        3322 * k % 1000 ≠ 0))) = true := by decide +kernel
  exact (of_decide_eq_true (List.all_eq_true.mp h n (List.mem_range.mpr hi))).resolve_left (by omega)

theorem mixed_precision (b d : Nat) (bound : b ≤ 256) :
    (1000 * b < 3322 * d ↔ 2 ^ b < 10 ^ d) ∧
    (3322 * d < 1000 * b ↔ 10 ^ d < 2 ^ b) := by
  by_cases zero : d = 0
  · subst d
    by_cases z : b = 0
    · simp [z]
    have h : 2 ^ 0 < 2 ^ b := Nat.pow_lt_pow_right (by decide) (by omega)
    simp only [Nat.pow_zero] at h ⊢
    omega
  by_cases small : d < 78
  · obtain ⟨low,high,rem⟩ := decimal_window d (by omega) small
    by_cases lt : b ≤ 3322 * d / 1000
    · have h := Nat.pow_le_pow_right (n := 2) (by decide) lt
      omega
    · have h := Nat.pow_le_pow_right (n := 2) (by decide)
        (show 3322 * d / 1000 + 1 ≤ b by omega)
      omega
  · have low := Nat.pow_le_pow_right (n := 2) (by decide) bound
    have high := Nat.pow_le_pow_right (n := 10) (by decide) (show 78 ≤ d by omega)
    have gap : 2 ^ 256 < 10 ^ 78 := by decide
    omega

def NumericSpec.supported (a : NumericSpec) : Prop := a.decimal = true ∨ a.precision ≤ 256

theorem precisionUnits_lt (a b : NumericSpec) (ha : a.supported) (hb : b.supported) :
    precisionUnits a < precisionUnits b ↔ a.capacity < b.capacity := by
  by_cases same : a.decimal = b.decimal
  · have left : precisionUnits a < precisionUnits b ↔ a.precision < b.precision := by
      unfold precisionUnits
      rw [same]
      split <;> omega
    rw [left]
    constructor
    · exact capacity_strict a b same
    · intro lt
      by_cases eq : a.precision = b.precision
      · simp [NumericSpec.capacity, same, eq] at lt
      apply Classical.byContradiction
      intro h
      have := capacity_strict b a same.symm (by omega)
      omega
  · cases x : a.decimal <;> cases y : b.decimal <;>
      simp [NumericSpec.supported, precisionUnits, NumericSpec.capacity, x, y] at ha hb same ⊢
    · exact (mixed_precision _ _ ha).1
    · exact (mixed_precision _ _ hb).2

/-- Arithmetic comparison before C's structural tie-break. -/
def numberLt (a b : NumericSpec) : Bool :=
  if precisionUnits a = precisionUnits b then decide (a.scale < b.scale)
  else decide (precisionUnits a < precisionUnits b)

theorem numberLt_iff (a b : NumericSpec) (ha : a.supported) (hb : b.supported) :
    numberLt a b = numericBefore a b := by
  have := precisionUnits_lt a b ha hb
  have := precisionUnits_lt b a hb ha
  unfold numberLt numericBefore
  split <;> apply Bool.eq_iff_iff.mpr <;> simp only [decide_eq_true_eq] <;> omega

theorem number_material (p pos ex ey a b) (ha : NumericSpec.supported a) (hb : NumericSpec.supported b) :
    (if ex = ey then numberLt a b else ex) =
      materialBefore p pos (.number ex a) (.number ey b) := by
  cases ex <;> cases ey <;> simp [materialBefore, numberLt_iff a b ha hb]


/-- Unbounded mixed-radix comparator. In the binary/decimal direction
the top bit may be shared, so test the exact power-of-two boundary. -/
def precisionLt (a b : NumericSpec) : Bool :=
  if a.decimal = b.decimal then decide (a.precision < b.precision)
  else if a.decimal then decide (a.capacity.log2 < b.precision)
  else decide (a.precision < b.capacity.log2 ∨
    (a.precision = b.capacity.log2 ∧ 2 ^ b.capacity.log2 ≠ b.capacity))

theorem power_boundary (n d : Nat) (pos : 0 < d) :
    (d.log2 < n ↔ d < 2 ^ n) ∧
    ((n < d.log2 ∨ (n = d.log2 ∧ 2 ^ d.log2 ≠ d)) ↔ 2 ^ n < d) := by
  have lo := Nat.log2_self_le (n := d) (by omega)
  have hi := Nat.lt_log2_self (n := d)
  rcases Nat.lt_trichotomy n d.log2 with lt|eq|gt
  · have := Nat.pow_lt_pow_right (a := 2) (by decide) lt
    omega
  · subst n
    omega
  · have := Nat.pow_le_pow_right (n := 2) (by decide) (show d.log2 + 1 ≤ n by omega)
    omega

theorem precisionLt_spec (a b : NumericSpec) :
    precisionLt a b = decide (a.capacity < b.capacity) := by
  unfold precisionLt
  split
  · rename_i same
    apply decide_eq_decide.mpr
    refine ⟨capacity_strict a b same, ?_⟩
    intro lt
    rcases Nat.lt_trichotomy a.precision b.precision with h|h|h
    · exact h
    · simp [NumericSpec.capacity,same,h] at lt
    · have := capacity_strict b a same.symm h
      omega
  · rename_i diff
    cases x : a.decimal <;> cases y : b.decimal <;>
      simp [NumericSpec.capacity,x,y] at diff ⊢
    · have := (power_boundary a.precision (10 ^ b.precision) (Nat.pow_pos (by decide))).2
      grind
    · exact (power_boundary b.precision (10 ^ a.precision) (Nat.pow_pos (by decide))).1

def compareNumber (a b : NumericSpec) : Bool :=
  if precisionLt a b then true else if precisionLt b a then false else decide (a.scale < b.scale)

theorem compareNumber_spec (a b : NumericSpec) : compareNumber a b = numericBefore a b := by
  simp only [compareNumber,precisionLt_spec,numericBefore,decide_eq_true_eq]
  grind

theorem precision_units_refine (a b : NumericSpec) (ha : a.supported) (hb : b.supported) :
    numberLt a b = compareNumber a b := by
  rw [numberLt_iff a b ha hb,compareNumber_spec]


/-! ## Constrained node and edge precedence

Model the two advancing cursors of compare_labels on the sorted,
duplicate-free label lists constructed by gql_reference_type. -/
def mergeCommon : List String → List String → Nat
  | [], _ | _, [] => 0
  | x :: xs, y :: ys =>
    if x = y then 1 + mergeCommon xs ys
    else if x < y then mergeCommon xs (y :: ys)
    else mergeCommon (x :: xs) ys
termination_by a b => a.length + b.length

abbrev OrderedLabels (xs : List String) := xs.Pairwise (· < ·)

theorem mergeCommon_spec (a b : List String) (sa : OrderedLabels a) (sb : OrderedLabels b) :
    mergeCommon a b ≤ a.length ∧ mergeCommon a b ≤ b.length ∧
    (mergeCommon a b = a.length ↔ ∀ x ∈ a, x ∈ b) ∧
    (mergeCommon a b = b.length ↔ ∀ x ∈ b, x ∈ a) := by
  induction a, b using mergeCommon.induct with
  | case1 b =>
    cases b with
    | nil => simp [mergeCommon]
    | cons x _ => simp [mergeCommon]; exact ⟨x, by simp⟩
  | case2 a _ =>
    cases a with
    | nil => simp [mergeCommon]
    | cons x _ => simp [mergeCommon]; exact ⟨x, by simp⟩
  | case3 xs x ys ih =>
    obtain ⟨ax,as'⟩ := List.pairwise_cons.mp sa
    obtain ⟨by',bs⟩ := List.pairwise_cons.mp sb
    have na : x ∉ xs := fun h => String.lt_irrefl x (ax x h)
    have nb : x ∉ ys := fun h => String.lt_irrefl x (by' x h)
    have recStep := ih as' bs
    simp only [mergeCommon, ↓reduceIte,List.length_cons,List.mem_cons]
    grind
  | case4 x xs y ys ne lt ih =>
    have step := ih (List.pairwise_cons.mp sa).2 sb
    have nx : x ∉ ys := fun h => String.lt_asymm lt ((List.pairwise_cons.mp sb).1 x h)
    simp only [mergeCommon, ne, lt, ↓reduceIte, List.length_cons, List.mem_cons]
    simp only [List.length_cons, List.mem_cons] at step
    grind
  | case5 x xs y ys ne ge ih =>
    have step := ih sa (List.pairwise_cons.mp sb).2
    have ny : y ∉ xs := fun h => ge ((List.pairwise_cons.mp sa).1 y h)
    simp only [mergeCommon, ne, ge, ↓reduceIte, List.length_cons, List.mem_cons]
    simp only [List.length_cons, List.mem_cons] at step
    grind

/-- The recursive comparator after label comparison is passed as a
signed test. It is also used when both label sets are identical. -/
def labelLt (a b : List String) (rest : Bool) : Bool :=
  if mergeCommon a b ≠ min a.length b.length then rest
  else if a.length = b.length then rest else decide (b.length < a.length)

def sameLabels (a b : List String) : Bool :=
  a.all (b.contains ·) && b.all (a.contains ·)

theorem labelLt_spec (a b : List String) (sa : OrderedLabels a) (sb : OrderedLabels b)
    (rest : Bool) : labelLt a b rest =
    (properPart b a || (incomparableLabels a b && rest) || (sameLabels a b && rest)) := by
  have step := mergeCommon_spec a b sa sb
  apply Bool.eq_iff_iff.mpr
  simp only [labelLt, properPart, incomparableLabels, sameLabels, Bool.or_eq_true,
    Bool.and_eq_true, List.all_eq_true, List.contains_iff_mem, List.any_eq_true,
    Bool.not_eq_true', Bool.eq_false_iff]
  grind

/-- Final type-name and canonical-label tie breaks are IW021 choices.
For arbitrary child comparisons, pos represents their checked ranks. -/
def nodeLt (pos : Nat → Nat) (a b : List String) (i j : Nat) (tie : Bool) : Bool :=
  labelLt a b (if pos i = pos j then tie else decide (pos i < pos j))

theorem nodeLt_spec (pos : Nat → Nat) (a b : List String) (i j : Nat)
    (sa : OrderedLabels a) (sb : OrderedLabels b) (tie : Bool) :
    nodeLt pos a b i j tie =
      (materialBefore .symmetric pos (.node a i) (.node b j) ||
       (sameLabels a b && decide (pos i < pos j)) ||
       ((sameLabels a b || incomparableLabels a b) && (pos i == pos j) && tie)) := by
  rw [nodeLt, labelLt_spec _ _ sa sb]
  simp only [materialBefore]
  grind

def edgeFields (pos : Nat → Nat) (a : EdgeSpec) : List Nat :=
  let pair := orderedEnds pos a.ends
  [if a.ends.directed then 0 else 1, pos a.properties, pos pair.1, pos pair.2]

def edgeLt (pos : Nat → Nat) (a b : EdgeSpec) (tie : Bool) : Bool :=
  labelLt a.labels b.labels (if edgeFields pos a = edgeFields pos b then tie
    else decide (edgeFields pos a < edgeFields pos b))

theorem edgeLt_spec (pos : Nat → Nat) (a b : EdgeSpec)
    (sa : OrderedLabels a.labels) (sb : OrderedLabels b.labels) (tie : Bool) :
    edgeLt pos a b tie =
      (materialBefore .symmetric pos (.edge a) (.edge b) ||
       (sameLabels a.labels b.labels && decide (edgeFields pos a < edgeFields pos b)) ||
       ((sameLabels a.labels b.labels || incomparableLabels a.labels b.labels) &&
         (edgeFields pos a == edgeFields pos b) && tie)) := by
  rw [edgeLt, labelLt_spec _ _ sa sb]
  have core : materialBefore .symmetric pos (.edge a) (.edge b) =
      (properPart b.labels a.labels ||
       (incomparableLabels a.labels b.labels && decide (edgeFields pos a < edgeFields pos b))) := by
    cases da : a.ends.directed <;> cases db : b.ends.directed <;>
      simp [materialBefore, edgeBefore, edgeFields, List.cons_lt_cons_iff, da, db] <;> grind
  rw [core]
  have irr : ¬edgeFields pos a < edgeFields pos a := List.lt_irrefl _
  grind

/-- The asymmetric destination slot in the printed 2024 rule can
leave a directed pair unspecified. It cannot reverse a required sign. -/
theorem edge_text_refined (pos : Nat → Nat) (a b : EdgeSpec)
    (sa : OrderedLabels a.labels) (sb : OrderedLabels b.labels) (tie : Bool)
    (forced : edgeBefore .text2024 pos a b = true) : edgeLt pos a b tie = true := by
  rw [edgeLt_spec pos a b sa sb]
  simp only [Bool.or_eq_true]
  left
  left
  cases da : a.ends.directed <;> cases db : b.ends.directed <;>
    simp [materialBefore,edgeBefore,da,db,orderedEnds] at forced ⊢ <;> grind

/-! ## §22.10 GR 4b. Drive recursive assignment from the checked order

The descriptor interner supplies idOf. The key uses the full catalog
so nested union attempts share the same order. Only equal ranks consult
the older structural key. -/
def targetKeyAt (idOf : ConstructedType → Nat) (order : List Nat) (t : ConstructedType) :=
  order.idxOf (idOf t) :: targetKey t

theorem targetKeyAt_lt {idOf : ConstructedType → Nat} {order : List Nat} {a b}
    (ha : idOf a ∈ order) (hb : idOf b ∈ order) (ne : idOf a ≠ idOf b) :
    targetKeyAt idOf order a < targetKeyAt idOf order b ↔
      order.idxOf (idOf a) < order.idxOf (idOf b) := by
  have h : order.idxOf (idOf a) ≠ order.idxOf (idOf b) :=
    fun eq => ne (idx_injective ha hb eq)
  simp [targetKeyAt, List.cons_lt_cons_iff, h]

theorem normalized_target_positions {p s order u r}
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false) :
    (∀ i ∈ r.ids, i ∈ order) ∧
    ∀ i ∈ r.ids, ∀ j ∈ r.ids,
      order.idxOf i < order.idxOf j ↔ r.ids.idxOf i < r.ids.idxOf j := by
  have checked := (normalize_closed ok closed).2.2.2
  unfold checkedOrder at checked
  split at checked
  · rw [← Option.some.inj checked]
    refine ⟨fun _ h => (List.mem_filter.mp h).1, ?_⟩
    intro i hi j hj
    exact (filter_positions _ _ i j (List.mem_filter.mp hi).2 (List.mem_filter.mp hj).2).symm
  · contradiction

theorem normalized_targetKey {p s order u r idOf a b}
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false)
    (ha : idOf a ∈ r.ids) (hb : idOf b ∈ r.ids) (ne : idOf a ≠ idOf b) :
    targetKeyAt idOf order a < targetKeyAt idOf order b ↔
      r.ids.idxOf (idOf a) < r.ids.idxOf (idOf b) := by
  obtain ⟨mem,rel⟩ := normalized_target_positions ok closed
  exact (targetKeyAt_lt (mem _ ha) (mem _ hb) ne).trans (rel _ ha _ hb)

theorem rankLayout_targetKey {p s order u r xs lt out idOf a b}
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false)
    (unique : List.Nodup xs) (dedup : ∀ i, i ∈ xs ↔ i ∈ s.prepare u.ids)
    (cmp : ∀ i ∈ xs, ∀ j ∈ xs, lt i j = precedesAt order i j)
    (written : RankLayout lt xs out)
    (ha : idOf a ∈ out) (hb : idOf b ∈ out) (ne : idOf a ≠ idOf b) :
    targetKeyAt idOf order a < targetKeyAt idOf order b ↔
      out.idxOf (idOf a) < out.idxOf (idOf b) := by
  have eq := normalize_rank_unique ok closed unique dedup cmp written
  subst out
  exact normalized_targetKey ok closed ha hb ne

theorem normalized_candidates {p s order u r} (idOf : ConstructedType → Nat)
    (ts : List ConstructedType) (v : ConstructedValue)
    (ok : normalizeForm p s order u = some r) (closed : u.universal = false)
    (members : (ts.map idOf).Perm r.ids) :
    (candidates ts v (targetKeyAt idOf order)).Pairwise (fun a b =>
      r.ids.idxOf (idOf a.val) < r.ids.idxOf (idOf b.val)) := by
  let key := targetKeyAt idOf order
  let f := fun a : {x // x ∈ ts} => idOf a.val
  have nd : (ts.attach.map f).Nodup := by
    rw [show ts.attach.map f = ts.map idOf from List.attach_map_val]
    exact members.symm.nodup (normalize_ordered ok closed).1
  have keep := (List.pairwise_map.mp nd).filter (fun a => applicable a.val v)
  have distinct := List.pairwise_map.mp (((candidates_perm ts v key).symm.map f).nodup
    (List.pairwise_map.mpr keep))
  have mem (x : {x // x ∈ ts}) : idOf x.val ∈ r.ids :=
    members.mem_iff.mp (List.mem_map.mpr ⟨_,x.property,rfl⟩)
  apply ((candidates_sorted ts v key).and distinct).imp
  intro a b pair
  obtain ⟨le,ne⟩ := pair
  obtain ⟨known,rel⟩ := normalized_target_positions ok closed
  apply (rel _ (mem a) _ (mem b)).mp
  rcases List.cons_le_cons_iff.mp le with lt|eq
  · exact lt
  · exact False.elim (ne (idx_injective (known _ (mem a)) (known _ (mem b)) eq.1))

/-- Entry point for a closed, non-null union of already reduced targets.
Missing IDs, duplicate candidates and rejected orders cannot fall back
to the input order. The ID-to-descriptor correspondence is a premise. -/
def normalizedConvert (p : FirstDestination) (s : UnionSchema) (order : List Nat)
    (idOf : ConstructedType → Nat) (read : Snapshot) (ts : List ConstructedType)
    (v : ConstructedValue) : Option (Except String ConstructedValue) := do
  let r ← normalizeForm p s order ⟨false,false,ts.map idOf⟩
  if (ts.map idOf).Perm r.ids then
    some (converted read (.union ts) v (targetKeyAt idOf order))
  else none

theorem normalizedConvert_sound {p s order idOf read ts v out}
    (ok : normalizedConvert p s order idOf read ts v = some (.ok out)) :
    Admits read out (.union ts) ∧
    ∃ r, normalizeForm p s order ⟨false,false,ts.map idOf⟩ = some r ∧
      (candidates ts v (targetKeyAt idOf order)).Pairwise (fun a b =>
        r.ids.idxOf (idOf a.val) < r.ids.idxOf (idOf b.val)) := by
  unfold normalizedConvert at ok
  cases eq : normalizeForm p s order ⟨false,false,ts.map idOf⟩ with
  | none => simp [eq] at ok
  | some r =>
    simp only [eq, Option.bind_eq_bind, Option.bind_some] at ok
    split at ok
    · rename_i perm
      exact ⟨converted_sound (Option.some.inj ok), r, rfl,
        normalized_candidates _ _ _ eq rfl perm⟩
    · contradiction

/-- Children of an interned descriptor are earlier entries in a finite table.
A missing descriptor has no ID. In particular zero is an ordinary ID. -/
abbrev Descriptors := List OrderType

def lookupType (ds : Descriptors) (t : OrderType) : Option Nat :=
  if t ∈ ds then some (ds.idxOf t) else none

theorem lookupType_sound {ds t i} (h : lookupType ds t = some i) : ds[i]? = some t := by
  unfold lookupType at h
  split at h
  · rename_i mem
    exact Option.some.inj h ▸ idx_member ds t mem
  · contradiction

theorem lookupType_iff {ds : Descriptors} (nd : ds.Nodup) (t : OrderType) (i : Nat) :
    lookupType ds t = some i ↔ ds[i]? = some t := by
  refine ⟨lookupType_sound, fun get => ?_⟩
  have mem := List.mem_of_getElem? get
  rw [lookupType, if_pos mem]
  congr 1
  induction ds generalizing i with
  | nil => contradiction
  | cons a ds ih =>
    obtain ⟨fresh,tail⟩ := List.nodup_cons.mp nd
    cases i with
    | zero => simp at get; simp [get]
    | succ i =>
      simp at get
      have rest := List.mem_of_getElem? get
      have neq : (a == t) = false := by
        simp only [beq_eq_false_iff_ne]; exact fun eq => fresh (eq.symm ▸ rest)
      simp [List.idxOf_cons,neq,ih tail i get rest]

def scalarBody : ScalarType → Option TypeBody
  | .boolType => some .boolean
  | .int32Type => some (.number true ⟨false,31,0⟩)
  | .int64Type => some (.number true ⟨false,63,0⟩)
  | .float64Type => some (.number false ⟨false,53,0⟩)
  | .dateType => some .date
  | .timeType => some (.time false)
  | .timetzType => some (.time true)
  | .datetimeType => some (.datetime false)
  | .datetimetzType => some (.datetime true)
  | .dayTimeType => some .dayTime
  | .yearMonthType => some .yearMonth
  | _ => none

def closedType (b : TypeBody) : OrderType := {body := b}

def fieldId (ds : Descriptors) (fs : Option (List (String × ScalarType))) : Option Nat := do
  let fields ← fs
  let children ← fields.mapM fun (k,tag) => do
    let b ← scalarBody tag
    return (k, ← lookupType ds (closedType b))
  lookupType ds (closedType (.record children))

def describeNode (ds : Descriptors) (n : NodeConstraint) : Option OrderType := do
  return closedType (.node n.labels (← fieldId ds n.fields))

/-- Material, anonymous descriptors. IW021 uses the C family numbers. -/
def familyCode : TypeBody → Nat
  | .boolean => 1
  | .number true _ => 2
  | .number false _ => 3
  | .character _ => 4
  | .bytes .. => 5
  | .date => 6
  | .time false => 7
  | .time true => 8
  | .datetime false => 9
  | .datetime true => 10
  | .dayTime => 11
  | .yearMonth => 12
  | .path => 13
  | .list .. => 14
  | .record .. => 15
  | .node .. => 16
  | .edge .. => 17
  | .union .. => 20
  | _ => 0

def labelTie (a b : List String) : Bool :=
  if a.length = b.length then decide (a < b) else decide (b.length < a.length)

abbrev ChildLt := Nat → Nat → Bool

def childThen (lt : ChildLt) (i j : Nat) (tie : Bool) : Bool :=
  if lt i j then true else if lt j i then false else tie

def fieldStep (lt : ChildLt) : List (String × Nat) → List (String × Nat) → Bool
  | (k,i)::xs, (l,j)::ys =>
    if k = l then childThen lt i j (fieldStep lt xs ys) else decide (k < l)
  | _, _ => false

def nodeStep (lt : ChildLt) (a b : List String) (i j : Nat) : Bool :=
  labelLt a b (childThen lt i j (labelTie a b))

def edgePair (lt : ChildLt) (e : Ends Nat) : Nat × Nat :=
  if e.directed || lt e.left e.right then (e.left,e.right) else (e.right,e.left)

def edgeStep (lt : ChildLt) (a b : EdgeSpec) : Bool :=
  let x := edgePair lt a.ends
  let y := edgePair lt b.ends
  labelLt a.labels b.labels (if a.ends.directed != b.ends.directed then a.ends.directed else
    childThen lt a.properties b.properties
      (childThen lt x.1 y.1 (childThen lt x.2 y.2 (labelTie a.labels b.labels))))

theorem childThen_rank (o : List Nat) (i j : Nat) (tie : Bool) :
    childThen (precedesAt o) i j tie =
      (if o.idxOf i = o.idxOf j then tie else decide (o.idxOf i < o.idxOf j)) := by
  simp only [childThen,precedesAt,decide_eq_true_eq]
  grind

theorem nodeStep_rank (o : List Nat) (a b : List String) (i j : Nat) :
    nodeStep (precedesAt o) a b i j = nodeLt o.idxOf a b i j (labelTie a b) := by
  rw [nodeStep,childThen_rank,nodeLt]

theorem edgeStep_rank (o : List Nat) (a b : EdgeSpec) :
    edgeStep (precedesAt o) a b = edgeLt o.idxOf a b (labelTie a.labels b.labels) := by
  have pair (e) : edgePair (precedesAt o) e = orderedEnds o.idxOf e := rfl
  simp only [edgeStep, pair, childThen_rank, edgeLt, edgeFields, List.cons.injEq,
    List.cons_lt_cons_iff, List.not_lt_nil]
  cases da : a.ends.directed <;> cases db : b.ends.directed <;> simp <;> grind

def typeStep (lt : ChildLt) (x y : OrderType) : Bool :=
  let a := x.body
  let b := y.body
  if familyCode a ≠ familyCode b then decide (familyCode a < familyCode b)
  else if x.isOpen || y.isOpen then !x.isOpen
  else match a, b with
  | .number _ p, .number _ q => numberLt p q
  | .character u, .character v => decide (u < v)
  | .list g m i, .list h n j =>
    if g ≠ h then g else if m ≠ n then smallerMaximum m n else lt i j
  | .record fs, .record gs =>
    if fs.length = gs.length then fieldStep lt fs gs else decide (fs.length < gs.length)
  | .node ls i, .node rs j => nodeStep lt ls rs i j
  | .edge e, .edge f => edgeStep lt e f
  | _, _ => false

def descriptorAt (ds : Descriptors) (i : Nat) : OrderType :=
  ds[i]?.getD (closedType .nothing)

/-- Compare two non-union variants. Immaterial NULL sorts before NOTHING.
The nullable bit of a material type is the last tie breaker. -/
def staticStep (lt : ChildLt) (x y : OrderType) : Bool :=
  match x.body, y.body with
  | .nullType, .nothing => true
  | _, _ => typeStep lt x y ||
    (x.material.isNone && y.material.isSome && !(typeStep lt y x))

/-- In a closed C union gql_type_variant changes the root and the
immediate members, leaving descendants of each static member untouched. -/
def variantMembers (ds : Descriptors) (d : OrderType) : List OrderType :=
  match d.body with
  | .union ids => ids.map fun i =>
      {descriptorAt ds i with material := if d.material.isSome then some i else none}
  | _ => [d]

def memberDirection (lt : ChildLt) (xs ys : List OrderType) : Bool :=
  xs.any fun x => ys.any fun y =>
    (familyCode x.body == familyCode y.body || (x.body.numeric && y.body.numeric)) &&
    staticStep lt x y

def memberLex (lt : ChildLt) : List OrderType → List OrderType → Bool
  | x::xs, y::ys => staticStep lt x y || (!staticStep lt y x && memberLex lt xs ys)
  | _, _ => false

/-- type_key with precedence enabled. A mixed direction falls back to
the first member, then family, arity and lexicographic member comparisons.
Expanding one layer here keeps every *recursive* call below the parent IDs. -/
def variantStep (ds : Descriptors) (lt : ChildLt) (x y : OrderType) : Bool :=
  if (x.body.family == .dynamic || y.body.family == .dynamic) &&
     x.body.family != .immaterial && y.body.family != .immaterial then
    let xs := variantMembers ds x
    let ys := variantMembers ds y
    let f := memberDirection lt xs ys
    let r := memberDirection lt ys xs
    if f != r then f else
    match xs, ys with
    | a::_, b::_ =>
      if staticStep lt a b then true else if staticStep lt b a then false
      else if familyCode x.body != familyCode y.body then typeStep lt x y
      else if xs.length != ys.length then decide (xs.length < ys.length)
      else memberLex lt xs ys
    | _, _ => false
  else staticStep lt x y

def childStep (ds : Descriptors) (lt : ChildLt) (i j : Nat) : Bool :=
  variantStep ds (fun a b => if max a b < max i j then lt a b else false)
    (descriptorAt ds i) (descriptorAt ds j)

def recursiveLt (ds : Descriptors) : Nat → ChildLt
  | 0 => fun _ _ => false
  | n+1 => childStep ds (recursiveLt ds n)

/-- Check one level against the proposed positions. No recursive comparison
or equivalence hypothesis is used in this check. -/
def localRanks (ds : Descriptors) (o : List Nat) : Bool :=
  (List.range ds.length).all fun i => (List.range ds.length).all fun j =>
    childStep ds (precedesAt o) i j == precedesAt o i j

theorem recursive_sign {ds o} (localOK : localRanks ds o) (fuel i j : Nat)
    (hi : i < ds.length) (hj : j < ds.length) (deep : max i j < fuel) :
    recursiveLt ds fuel i j = precedesAt o i j := by
  induction fuel generalizing i j with
  | zero => omega
  | succ n ih =>
    simp only [localRanks,List.all_eq_true,List.mem_range,beq_iff_eq] at localOK
    rw [recursiveLt, ← localOK i hi j hj]
    unfold childStep
    congr 1
    funext a b
    split
    · apply ih <;> omega
    · rfl

def insertId (lt : ChildLt) (x : Nat) : List Nat → List Nat
  | [] => [x]
  | y::ys => if lt x y then x::y::ys else y::insertId lt x ys

theorem insertId_mem (lt : ChildLt) (x i : Nat) (xs : List Nat) :
    i ∈ insertId lt x xs ↔ i = x ∨ i ∈ xs := by
  induction xs with
  | nil => simp [insertId]
  | cons y ys ih =>
    simp only [insertId]
    split <;> simp [ih, or_left_comm]

def descriptorOrder (ds : Descriptors) : List Nat :=
  (List.range ds.length).foldr (insertId (recursiveLt ds ds.length)) []

theorem descriptorOrder_mem {ds i} : i ∈ descriptorOrder ds ↔ i < ds.length := by
  have mem (lt : ChildLt) (xs : List Nat) : i ∈ xs.foldr (insertId lt) [] ↔ i ∈ xs := by
    induction xs <;> simp_all [insertId_mem]
  rw [descriptorOrder,mem,List.mem_range]

def descriptorSchema (ds : Descriptors) : UnionSchema :=
  ⟨descriptorAt ds,fun _ => false,id⟩

def supportedEntry (ds : Descriptors) (i : Nat) : Bool :=
  let t := descriptorAt ds i
  let family := fun c => (descriptorAt ds c).body.family
  let materialOK := match t.material with
    | none => true
    | some j => decide (descriptorAt ds j = closedType t.body) && t.body.family != .immaterial
  materialOK && !t.isOpen && t.children.all (· < i) &&
    match t.body with
    | .number _ p => p.decimal || decide (p.precision ≤ 256)
    | .record fs => decide (OrderedLabels (fs.map Prod.fst))
    | .node labels p => decide (OrderedLabels labels) && family p == .record
    | .edge e => decide (OrderedLabels e.labels) && family e.properties == .record &&
        family e.ends.left == .node && family e.ends.right == .node
    | .union ids => decide (2 ≤ ids.length) &&
        ids == ntseq (descriptorOrder ds) ids && (descriptorSchema ds).reduced ids
    | .bytes .. | .table .. | .graph .. => false
    | _ => true

/-- Reject duplicate descriptors, non-bottom-up dependencies, unsupported
shapes and cycles. Sorting proposes an order, never a proof. -/
def certified (ds : Descriptors) : Bool :=
  decide ds.Nodup && (List.range ds.length).all (supportedEntry ds) &&
    orderValid .symmetric (descriptorAt ds) (descriptorOrder ds) &&
    localRanks ds (descriptorOrder ds)

theorem certified_sign {ds} (ok : certified ds) {i j}
    (hi : i ∈ descriptorOrder ds) (hj : j ∈ descriptorOrder ds) :
    recursiveLt ds ds.length i j = precedesAt (descriptorOrder ds) i j := by
  have ranks := (Bool.and_eq_true_iff.mp ok).2
  rw [descriptorOrder_mem] at hi hj
  exact recursive_sign ranks _ _ _ hi hj (by omega)

/-- Encode a normalized closed form. A nullable descriptor links to the
material descriptor with exactly the same body, not to a nullable child. -/
def packForm (ds : Descriptors) (f : UnionForm) : Option OrderType := do
  if f.universal then none else
  match f.ids with
  | [] => return closedType (if f.nullable then .nullType else .nothing)
  | i::is =>
    let d ← if is.isEmpty then ds[i]? else some (closedType (.union f.ids))
    if f.nullable then return {d with material := some (← lookupType ds d)}
    else return d

def describeAtom (ds : Descriptors) (d : OrderType) : Option UnionForm := do
  return ⟨false,false,[← lookupType ds d]⟩

def internForm (ds : Descriptors) (f : UnionForm) : Option Nat := do
  lookupType ds (← packForm ds f)

/-- Union syntax is flattened before interning. Structural children are
interned separately, so a nullable list differs from a list of nullable
elements. Lossy scalar abstractions still fail closed. -/
def describeForm (ds : Descriptors) (t : ConstructedType) : Option UnionForm := do
  match t with
  | .nullable x =>
    let f ← describeForm ds x
    return {f with nullable := true}
  | .union ts =>
    let fs ← ts.attach.mapM fun t => describeForm ds t.val
    let u := fs.foldl UnionForm.merge ⟨false,false,[]⟩
    normalizeForm .symmetric (descriptorSchema ds) (descriptorOrder ds) u
  | .scalar tag => describeAtom ds (closedType (← scalarBody tag))
  | .list bound x =>
    let i ← internForm ds (← describeForm ds x)
    describeAtom ds (closedType (.list false bound i))
  | .record fs =>
    let fields ← fs.attach.mapM fun f => do
      let i ← internForm ds (← describeForm ds f.val.2)
      return (f.val.1,i)
    describeAtom ds (closedType (.record fields))
  | .ref r =>
    match r.kind, r.ends with
    | .node, none => describeAtom ds (← describeNode ds ⟨r.labels,r.fields⟩)
    | .edge, some e =>
      let p ← fieldId ds r.fields
      let x ← lookupType ds (← describeNode ds e.left)
      let y ← lookupType ds (← describeNode ds e.right)
      describeAtom ds (closedType (.edge ⟨r.labels,p,⟨e.directed,x,y⟩⟩))
    | _, _ => none
termination_by sizeOf t
decreasing_by
  all_goals simp_wf
  all_goals first
    | omega
    | have lt := List.sizeOf_lt_of_mem t.property; omega
    | have lt := List.sizeOf_lt_of_mem f.property
      have smaller : sizeOf f.val.2 < sizeOf f.val := by
        generalize f.val = pair
        cases pair; simp; omega
      omega

def describeTarget (ds : Descriptors) (t : ConstructedType) : Option OrderType :=
  (describeForm ds t).bind (packForm ds)

def targetId? (ds : Descriptors) (t : ConstructedType) : Option Nat :=
  (describeTarget ds t).bind (lookupType ds)

theorem targetId_iff {ds : Descriptors} (nd : ds.Nodup) (t : ConstructedType) (i : Nat) :
    targetId? ds t = some i ↔ ∃ d, describeTarget ds t = some d ∧ ds[i]? = some d := by
  simp [targetId?,Option.bind_eq_some_iff,lookupType_iff nd]

theorem targetId_unique {ds a b i da db}
    (ha : targetId? ds a = some i) (hb : targetId? ds b = some i)
    (ea : describeTarget ds a = some da) (eb : describeTarget ds b = some db) : da = db := by
  simp [targetId?,ea,eb] at ha hb
  exact Option.some.inj ((lookupType_sound ha).symm.trans (lookupType_sound hb))

def targetIndex (ds : Descriptors) (t : ConstructedType) : Nat :=
  (targetId? ds t).getD ds.length

/-- The out-of-range fallback for the total key function is unreachable
for all checked candidates. -/
def admittedTargets (ds : Descriptors) (ts : List ConstructedType) : Bool :=
  certified ds && ts.all fun t => (targetId? ds t).isSome

theorem admittedTarget {ds ts t} (ok : admittedTargets ds ts) (h : t ∈ ts) :
    targetId? ds t = some (targetIndex ds t) ∧ targetIndex ds t ∈ descriptorOrder ds ∧
    describeTarget ds t = some (descriptorAt ds (targetIndex ds t)) := by
  have present := List.all_eq_true.mp (Bool.and_eq_true_iff.mp ok).2 t h
  cases eq : targetId? ds t with
  | none => simp [eq] at present
  | some i =>
    have found := eq
    simp only [targetId?,Option.bind_eq_some_iff] at found
    obtain ⟨d,hd,lookup⟩ := found
    have get := lookupType_sound lookup
    obtain ⟨hi,val⟩ := List.getElem?_eq_some_iff.mp get
    simp [targetIndex,eq,descriptorOrder_mem,hi,hd,descriptorAt,val]

theorem descriptorKey_sign {ds ts a b} (ok : admittedTargets ds ts)
    (ha : a ∈ ts) (hb : b ∈ ts) (ne : describeTarget ds a ≠ describeTarget ds b) :
    targetKeyAt (targetIndex ds) (descriptorOrder ds) a <
      targetKeyAt (targetIndex ds) (descriptorOrder ds) b ↔
    recursiveLt ds ds.length (targetIndex ds a) (targetIndex ds b) = true := by
  obtain ⟨_,ma,da⟩ := admittedTarget ok ha
  obtain ⟨_,mb,db⟩ := admittedTarget ok hb
  have diff : targetIndex ds a ≠ targetIndex ds b := by
    intro e
    exact ne (by rw [da,db,e])
  rw [targetKeyAt_lt ma mb diff,certified_sign (Bool.and_eq_true_iff.mp ok).1 ma mb]
  exact (decide_eq_true_eq).symm.to_iff

theorem descriptorLayout {ds u r xs} (valid : certified ds)
    (ok : normalizeForm .symmetric (descriptorSchema ds) (descriptorOrder ds) u = some r)
    (closed : u.universal = false) (unique : List.Nodup xs)
    (dedup : ∀ i, i ∈ xs ↔ i ∈ (descriptorSchema ds).prepare u.ids) :
    RankLayout (recursiveLt ds ds.length) xs r.ids := by
  apply normalize_rank_layout ok closed unique dedup
  have checked := (normalize_closed ok closed).2.2.2
  unfold checkedOrder at checked
  split at checked
  · rename_i good
    have mem : ∀ i ∈ xs, i ∈ descriptorOrder ds :=
      fun i h => List.all_eq_true.mp (Bool.and_eq_true_iff.mp good).2 i ((dedup i).mp h)
        |> List.contains_iff_mem.mp
    exact fun i hi j hj => certified_sign valid (mem i hi) (mem j hj)
  · contradiction

def descriptorConvert (ds : Descriptors) (read : Snapshot) (ts : List ConstructedType)
    (v : ConstructedValue) : Option (Except String ConstructedValue) :=
  if admittedTargets ds ts then
    normalizedConvert .symmetric (descriptorSchema ds) (descriptorOrder ds) (targetIndex ds) read ts v
  else none

theorem descriptorConvert_sound {ds read ts v out}
    (ok : descriptorConvert ds read ts v = some (.ok out)) :
    Admits read out (.union ts) ∧
    (∀ t ∈ ts, describeTarget ds t = some (descriptorAt ds (targetIndex ds t))) ∧
    (candidates ts v (targetKeyAt (targetIndex ds) (descriptorOrder ds))).Pairwise
      (fun a b => recursiveLt ds ds.length (targetIndex ds a.val) (targetIndex ds b.val) = true) := by
  unfold descriptorConvert at ok
  split at ok
  · rename_i good
    obtain ⟨result,_,_,pw⟩ := normalizedConvert_sound ok
    refine ⟨result,fun _ h => (admittedTarget good h).2.2,?_⟩
    apply (pw.and (candidates_sorted ts v (targetKeyAt (targetIndex ds) (descriptorOrder ds)))).imp
    intro a b pair
    have ma := (admittedTarget good a.property).2.1
    have mb := (admittedTarget good b.property).2.1
    rw [certified_sign (Bool.and_eq_true_iff.mp good).1 ma mb,precedesAt,decide_eq_true_eq]
    rcases List.cons_le_cons_iff.mp pair.2 with lt|eq
    · exact lt
    · have same := idx_injective ma mb eq.1
      have lt := pair.1
      rw [same] at lt
      exact False.elim ((Nat.lt_irrefl _) lt)
  · contradiction

/-- At any parent, substituting recursive child comparisons for the
checked ranks preserves the whole step, including endpoint ordering. -/
theorem childStep_refines {ds} (ok : certified ds) {i j}
    (hi : i < ds.length) (hj : j < ds.length) :
    childStep ds (recursiveLt ds ds.length) i j =
      childStep ds (precedesAt (descriptorOrder ds)) i j := by
  unfold childStep
  congr 1
  funext a b
  split
  · apply certified_sign ok <;> rw [descriptorOrder_mem] <;> omega
  · rfl

theorem descriptorIndex {ds d i} (ok : certified ds) :
    lookupType ds d = some i ↔ ds[i]? = some d := by
  have nd := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp ok).1).1).1
  exact lookupType_iff (of_decide_eq_true nd) d i

/-- After interning, any canonical enumeration of the IDs suffices for
deduplication. Here we use the IDs themselves. No order is supplied by
the caller, and the pair-rank output exists and is unique. -/
theorem descriptorRefinement {ds u r} (valid : certified ds)
    (ok : normalizeForm .symmetric (descriptorSchema ds) (descriptorOrder ds) u = some r)
    (closed : u.universal = false) (out : List Nat) :
    RankLayout (recursiveLt ds ds.length)
      (canonicalIds id (maskPrepare (descriptorSchema ds) u.ids)) out ↔ out = r.ids := by
  have inj : ∀ a b : Nat, id a = id b → a = b := fun _ _ h => h
  constructor
  · have known := (normalized_target_positions ok closed).1
    exact normalization_refinement ok closed inj (fun i hi j hj =>
      certified_sign valid (known i hi) (known j hj))
  · rintro rfl
    rw [mask_prepare_eq]
    obtain ⟨nd,mem⟩ := canonical_set inj ((descriptorSchema ds).prepare u.ids)
    exact descriptorLayout valid ok closed nd mem

/-- For material components, C sets the common nullable bit *before*
ranking. The structural children are unchanged, even if a child is a
nullable union in its own right. -/
def retag (d : OrderType) (i : Nat) (n : Bool) : OrderType :=
  {d with material := if n then some i else none}

theorem retag_step (ds : Descriptors) (lt : ChildLt) (n : Bool) (i j : Nat)
    (a b : OrderType) (ma : a.material = none) (mb : b.material = none)
    (sa : a.body.family ≠ .dynamic) (sb : b.body.family ≠ .dynamic) :
    variantStep ds lt (retag a i n) (retag b j n) = variantStep ds lt a b := by
  have body (d : OrderType) (k) : (retag d k n).body = d.body := rfl
  have tie : typeStep lt (retag a i n) (retag b j n) = typeStep lt a b := rfl
  simp only [variantStep,body,beq_eq_false_iff_ne.mpr sa,beq_eq_false_iff_ne.mpr sb,
    Bool.false_or,Bool.false_and,Bool.false_eq_true,↓reduceIte,staticStep,tie]
  cases n <;> simp [retag,ma,mb]

def uniformLt (ds : Descriptors) (n : Bool) (i j : Nat) : Bool :=
  variantStep ds (fun a b => if max a b < max i j then recursiveLt ds (ds.length - 1) a b else false)
    (retag (descriptorAt ds i) i n) (retag (descriptorAt ds j) j n)

theorem uniform_sign {ds u r} (valid : certified ds)
    (ok : normalizeForm .symmetric (descriptorSchema ds) (descriptorOrder ds) u = some r)
    (closed : u.universal = false) (n : Bool) (i : Nat) (hi : i ∈ r.ids)
    (j : Nat) (hj : j ∈ r.ids) :
    uniformLt ds n i j = precedesAt (descriptorOrder ds) i j := by
  have member (k) (h : k ∈ r.ids) : (descriptorSchema ds).staticAtom k :=
    (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp
      (List.all_eq_true.mp (normalize_closed ok closed).2.2.1 k h)).1).1
  have ai := member i hi
  have aj := member j hj
  simp [UnionSchema.staticAtom,descriptorSchema] at ai aj
  have known := (normalized_target_positions ok closed).1
  rw [← certified_sign valid (known i hi) (known j hj)]
  have pos := descriptorOrder_mem.mp (known i hi)
  rw [show ds.length = ds.length - 1 + 1 by omega]
  rw [uniformLt,recursiveLt,childStep,retag_step ds _ n i j _ _ ai.1.1 aj.1.1 ai.2 aj.2]

theorem uniform_layout {ds u r} (valid : certified ds)
    (ok : normalizeForm .symmetric (descriptorSchema ds) (descriptorOrder ds) u = some r)
    (closed : u.universal = false) (out : List Nat) :
    RankLayout (uniformLt ds u.nullable)
      (canonicalIds id (maskPrepare (descriptorSchema ds) u.ids)) out ↔ out = r.ids := by
  have inj : ∀ a b : Nat, id a = id b → a = b := fun _ _ h => h
  have cmp := uniform_sign valid ok closed u.nullable
  constructor
  · exact normalization_refinement ok closed inj cmp
  · rintro rfl
    rw [mask_prepare_eq]
    obtain ⟨nd,mem⟩ := canonical_set inj ((descriptorSchema ds).prepare u.ids)
    have same := (normalize_ordered ok closed).2.1
    exact normalize_rank_layout ok closed nd mem (fun i hi j hj =>
      cmp i ((same i).mpr ((mem i).mp hi)) j ((same j).mpr ((mem j).mp hj)))

/-- The C image has one common nullability bit, also copied into each
static member. Keeping the root bit distinguishes NULL from NOTHING. -/
def variantImage (n : Bool) (ids : List Nat) : Bool × List (Nat × Bool) :=
  (n,ids.map fun i => (i,n))

theorem variantImage_injective {n m xs ys} :
    variantImage n xs = variantImage m ys ↔ n = m ∧ xs = ys := by
  constructor
  · intro h
    have ids := congrArg (fun p : Bool × List (Nat × Bool) => p.2.map Prod.fst) h
    exact ⟨congrArg Prod.fst h, by simpa [variantImage,Function.comp_def] using ids⟩
  · rintro ⟨rfl,rfl⟩; rfl

/-- Mask components and rank their uniform nullable variants.
The normalization result determines exactly one such C image. -/
theorem variantImage_refines {ds u r} (valid : certified ds)
    (ok : normalizeForm .symmetric (descriptorSchema ds) (descriptorOrder ds) u = some r)
    (closed : u.universal = false) (image : Bool × List (Nat × Bool)) :
    (∃ out, RankLayout (uniformLt ds u.nullable)
      (canonicalIds id (maskPrepare (descriptorSchema ds) u.ids)) out ∧
      image = variantImage u.nullable out) ↔ image = variantImage r.nullable r.ids := by
  simp only [uniform_layout valid ok closed, (normalize_closed ok closed).1, exists_eq_left]

theorem nullableTargetId (ds : Descriptors) (t : ConstructedType) :
    targetId? ds (.nullable t) =
      (describeForm ds t).bind fun f => internForm ds {f with nullable := true} := by
  rw [targetId?,describeTarget,describeForm]
  cases describeForm ds t <;> rfl

theorem nullable_idempotent (ds : Descriptors) (t : ConstructedType) :
    targetId? ds (.nullable (.nullable t)) = targetId? ds (.nullable t) := by
  rw [nullableTargetId,nullableTargetId,describeForm]
  cases describeForm ds t <;> rfl

/-- Recover material component IDs directly from the stored descriptor.
For a single nullable atom, follow its material link exactly once. -/
def unpackId (ds : Descriptors) (i : Nat) : Option UnionForm := do
  let d ← ds[i]?
  match d.body with
  | .nullType => return ⟨true,false,[]⟩
  | .nothing => return ⟨false,false,[]⟩
  | .union ids => return ⟨d.material.isSome,false,ids⟩
  | _ => return ⟨d.material.isSome,false,[d.material.getD i]⟩

theorem intern_roundtrip {ds : Descriptors} {f : UnionForm} {i} (nd : ds.Nodup)
    (closed : f.universal = false) (reduced : (descriptorSchema ds).reduced f.ids)
    (ok : internForm ds f = some i) : unpackId ds i = some f := by
  obtain ⟨n,u,ids⟩ := f
  change u = false at closed
  subst u
  simp only [internForm,Option.bind_eq_bind,Option.bind_eq_some_iff] at ok
  obtain ⟨d,pack,h⟩ := ok
  have get := lookupType_sound h
  unfold unpackId
  rw [get]
  cases ids with
  | nil =>
    cases n <;> simp [packForm,closedType] at pack <;> subst d <;> rfl
  | cons j rest =>
    cases rest with
    | cons k ks =>
      cases n <;> simp [packForm,Option.bind_eq_bind,Option.bind_eq_some_iff] at pack
      · subst d; rfl
      · obtain ⟨m,_,rfl⟩ := pack; rfl
    | nil =>
      have atom : (descriptorSchema ds).staticAtom j :=
        (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp (List.all_eq_true.mp reduced j (by simp))).1).1
      cases ej : ds[j]? with
      | none => simp [packForm,ej] at pack
      | some a =>
        have lookup := (lookupType_iff nd a j).mpr ej
        simp [UnionSchema.staticAtom,descriptorSchema,descriptorAt,ej] at atom
        obtain ⟨⟨mat,imm⟩,dyn⟩ := atom
        cases n <;> simp [packForm,ej,lookup] at pack <;> subst d
        · have eq := Option.some.inj (lookup.symm.trans h)
          subst i
          cases a with
          | mk b o m =>
            simp at mat; subst m
            cases b <;> first | rfl | contradiction | simp [TypeBody.family] at imm dyn
        · cases a with
          | mk b o m =>
            cases b <;> first | rfl | contradiction | simp [TypeBody.family] at imm dyn

/-- The raw fold is computed from recursively resolved children. The
only table lookup required at this level is for the final packed type. -/
def unionInput (ds : Descriptors) (ts : List ConstructedType) : Option UnionForm := do
  let fs ← ts.attach.mapM fun t => describeForm ds t.val
  return fs.foldl UnionForm.merge ⟨false,false,[]⟩

theorem unionInput_form (ds : Descriptors) (ts : List ConstructedType) :
    describeForm ds (.union ts) = (unionInput ds ts).bind
      (normalizeForm .symmetric (descriptorSchema ds) (descriptorOrder ds)) := by
  rw [describeForm,unionInput]
  cases ts.attach.mapM (fun t => describeForm ds t.val) <;> rfl

/-- Link the syntax tree and its table ID to the unique material ranking
and member variants. Neither an ID function nor child signs are supplied. -/
theorem unionId_refines {ds ts i} (valid : certified ds)
    (ok : targetId? ds (.union ts) = some i) :
    ∃ u r, unionInput ds ts = some u ∧ unpackId ds i = some r ∧
      r.nullable = u.nullable ∧
      ∀ out, RankLayout (uniformLt ds u.nullable)
        (canonicalIds id (maskPrepare (descriptorSchema ds) u.ids)) out ↔
        variantImage u.nullable out = variantImage r.nullable r.ids := by
  simp only [targetId?,describeTarget,unionInput_form,Option.bind_eq_some_iff] at ok
  obtain ⟨d,⟨r,⟨u,raw,norm⟩,pack⟩,look⟩ := ok
  have closed : u.universal = false := by
    cases yes : u.universal with
    | false => rfl
    | true =>
      simp [normalizeForm,yes] at norm
      obtain ⟨_,rfl⟩ := norm
      simp [packForm] at pack
  obtain ⟨same,noAny,red,_⟩ := normalize_closed norm closed
  have nd := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp
    (Bool.and_eq_true_iff.mp valid).1).1).1
  have intern : internForm ds r = some i := by simp [internForm,pack,look]
  refine ⟨u,r,raw,intern_roundtrip (of_decide_eq_true nd) noAny red intern,same,fun out => ?_⟩
  rw [uniform_layout valid norm closed, variantImage_injective,same,and_iff_right rfl]

theorem recursive_node {ds} (valid : certified ds) (a b : List String) {i j}
    (hi : i < ds.length) (hj : j < ds.length) :
    nodeStep (recursiveLt ds ds.length) a b i j =
      nodeLt (descriptorOrder ds).idxOf a b i j (labelTie a b) := by
  rw [← nodeStep_rank]
  have mi := descriptorOrder_mem.mpr hi
  have mj := descriptorOrder_mem.mpr hj
  simp only [nodeStep,childThen,certified_sign valid mi mj,certified_sign valid mj mi]

def edgeIn (ds : Descriptors) (a : EdgeSpec) : Prop :=
  a.properties < ds.length ∧ a.ends.left < ds.length ∧ a.ends.right < ds.length

theorem recursive_edge {ds} (valid : certified ds) (a b : EdgeSpec)
    (ha : edgeIn ds a) (hb : edgeIn ds b) :
    edgeStep (recursiveLt ds ds.length) a b =
      edgeLt (descriptorOrder ds).idxOf a b (labelTie a.labels b.labels) := by
  let lt := recursiveLt ds ds.length
  let rank := precedesAt (descriptorOrder ds)
  have sign {i j} (x : i < ds.length) (y : j < ds.length) : lt i j = rank i j :=
    certified_sign valid (descriptorOrder_mem.mpr x) (descriptorOrder_mem.mpr y)
  have pair (e : EdgeSpec) (h : edgeIn ds e) :
      edgePair lt e.ends = edgePair rank e.ends := by
    simp only [edgePair,sign h.2.1 h.2.2]
  have inside (e : EdgeSpec) (h : edgeIn ds e) :
      (edgePair rank e.ends).1 < ds.length ∧ (edgePair rank e.ends).2 < ds.length := by
    unfold edgePair
    split
    · exact h.2
    · exact h.2.symm
  have x := inside a ha
  have y := inside b hb
  rw [← edgeStep_rank]
  change edgeStep lt a b = edgeStep rank a b
  simp only [edgeStep,pair a ha,pair b hb,childThen,sign ha.1 hb.1,sign hb.1 ha.1,
    sign x.1 y.1,sign y.1 x.1,sign x.2 y.2,sign y.2 x.2]

/-- Decoded constructor sites. Products own consecutive disjoint slices.
Alternatives cover the same slice. A rejected bound precedes all children.
The leaf callback models the outcome of one conversion, including its tag. -/
inductive AssignPlan (α : Type) where
  | write (value : α) (error : Option String := none)
  | product (first rest : AssignPlan α)
  | retry (first rest : AssignPlan α)
  | truncate (children : AssignPlan α)
  | empty

def AssignPlan.width : AssignPlan α → Nat
  | .write .. => 1
  | .product a b => a.width + b.width
  | .retry a _ | .truncate a => a.width
  | .empty => 0

/-- §22.10 GR 4b. A dynamically incompatible alternative contributes no
conversion exception. Only after exhausting all trials is an error visible. -/
def AssignPlan.result : AssignPlan α → Except String (List α)
  | .write x none => .ok [x]
  | .write _ (some e) => .error e
  | .product a b => do
    let xs ← a.result
    let ys ← b.result
    return xs ++ ys
  | .retry a b =>
    match a.result with
    | .ok xs => .ok xs
    | .error "22G03" => b.result
    | .error e =>
      match b.result with
      | .ok ys => .ok ys
      | .error _ => .error e
  | .truncate _ => .error "2202F"
  | .empty => .ok []

/-- State of assign_site in property.c after decoding the program words.
Even a failed leaf writes its slot. A retry receives those partial writes,
and an inactive sibling leaves the input slice unchanged. -/
def AssignPlan.scan (p : AssignPlan α) (active : Bool) (slots : List α) :
    Option String × List α :=
  if !active then (none, slots) else
  match p with
  | .write x status => (status, [x])
  | .product a b =>
    let (failure, left) := a.scan true (slots.take a.width)
    let (status, right) := b.scan failure.isNone (slots.drop a.width)
    (failure.or status, left ++ right)
  | .retry a b =>
    let (first, changed) := a.scan true slots
    let (status, last) := b.scan first.isSome changed
    let selected := first.isNone || status.isNone
    let failure := if first == some "22G03" then status else first
    (if selected then none else failure, last)
  | .truncate children => (some "2202F", (children.scan false slots).2)
  | .empty => (none, [])

def observedScan (s : Option String × List α) : Except String (List α) :=
  match s.1 with
  | none => .ok s.2
  | some e => .error e

theorem AssignPlan.inactive (p : AssignPlan α) (s : List α) :
    p.scan false s = (none, s) := by
  rw [scan.eq_def]; rfl

theorem AssignPlan.scan_result (p : AssignPlan α) (s : List α) :
    observedScan (p.scan true s) = p.result := by
  induction p generalizing s with
  | empty => rfl
  | write x status => cases status <;> rfl
  | truncate => rfl
  | product a b ih jh =>
    rw [result, ← ih (s.take a.width), ← jh (s.drop a.width), scan]
    cases h : a.scan true (s.take a.width) with
    | mk e xs =>
      cases e with
      | some _ => rfl
      | none =>
        simp only [Option.isNone_none, Bool.not_true, Bool.false_eq_true, if_false]
        cases b.scan true (s.drop a.width) with
        | mk f ys => cases f <;> rfl
  | retry a b ih jh =>
    rw [result, ← ih s, scan]
    cases h : a.scan true s with
    | mk e xs =>
      cases e with
      | none => simp [observedScan, inactive]
      | some e =>
        rw [← jh xs]
        simp only [Bool.not_true, Bool.false_eq_true, if_false, Option.isSome_some]
        cases b.scan true xs with
        | mk f ys =>
          cases f <;> by_cases eq : e = "22G03" <;> simp [observedScan, eq]

/-- Executable layout check before splitting the arrays into child slices. -/
def AssignPlan.uniform : AssignPlan α → Bool
  | .write .. | .empty => true
  | .product a b => a.uniform && b.uniform
  | .retry a b => a.uniform && b.uniform && a.width == b.width
  | .truncate a => a.uniform

theorem AssignPlan.result_length {p : AssignPlan α} (layout : p.uniform)
    {out} (ok : p.result = .ok out) : out.length = p.width := by
  induction p generalizing out with
  | empty => cases ok; rfl
  | write _ err => cases err <;> cases ok; rfl
  | truncate => contradiction
  | product a b ih jh =>
    simp only [uniform, Bool.and_eq_true] at layout
    rw [result] at ok
    cases ha : a.result <;> rw [ha] at ok
    · contradiction
    cases hb : b.result <;> rw [hb] at ok
    · contradiction
    cases ok
    rw [List.length_append, ih layout.1 ha, jh layout.2 hb, width]
  | retry a b ih jh =>
    simp only [uniform, Bool.and_eq_true, beq_iff_eq] at layout
    rw [result] at ok
    cases ha : a.result with
    | ok xs =>
      rw [ha] at ok
      cases ok
      exact ih layout.1.1 ha
    | error e =>
      rw [width, layout.2]
      apply jh layout.1.2
      cases hb : b.result <;> by_cases eq : e = "22G03" <;> simp [ha,hb,eq] at ok ⊢ <;> assumption

/-- Slot tags use GQL_TYPED_* masks. Frame values are recorded for exact
integers. Other supported leaves retain the source or use the selected
temporal family for a subsequent conversion. Tag zero denotes a dropped slot. -/
structure AssignedSlot where
  member : Option Nat
  tag : Nat
  exact : Option Int := none
  deriving Repr, DecidableEq

def assignmentScalar (body : TypeBody) : Option (ScalarType × Nat) :=
  match body with
  | .boolean => some (.boolType,1)
  | .number true ⟨false,31,0⟩ => some (.int32Type,4)
  | .number true ⟨false,63,0⟩ => some (.int64Type,4)
  | .number false ⟨false,53,0⟩ => some (.float64Type,8)
  | .date => some (.dateType,64)
  | .time false => some (.timeType,32768)
  | .time true => some (.timetzType,65536)
  | .datetime false => some (.datetimeType,131072)
  | .datetime true => some (.datetimetzType,262144)
  | .dayTime => some (.dayTimeType,524288)
  | .yearMonth => some (.yearMonthType,1048576)
  | _ => none

theorem assignmentScalar_roundtrip {s b} (h : scalarBody s = some b) :
    (assignmentScalar b).map Prod.fst = some s := by
  cases s <;> cases h <;> rfl

def assignmentFields (ds : Descriptors) (i : Nat) : Option (List (String × ScalarType)) := do
  let .record fields := (← ds[i]?).body | none
  fields.mapM fun (k,j) => do
    let d ← ds[j]?
    guard d.material.isNone
    return (k, (← assignmentScalar d.body).1)

def assignmentEndpoint (ds : Descriptors) (i : Nat) : Option NodeConstraint := do
  let .node labels fields := (← ds[i]?).body | none
  return ⟨labels, some (← assignmentFields ds fields)⟩

def assignmentRef (ds : Descriptors) (body : TypeBody) : Option RefTarget := do
  match body with
  | .node labels fields => return ⟨.node, labels, some (← assignmentFields ds fields), none⟩
  | .edge e =>
    let l ← assignmentEndpoint ds e.ends.left
    let r ← assignmentEndpoint ds e.ends.right
    return ⟨.edge,e.labels,some (← assignmentFields ds e.properties),some ⟨e.ends.directed,l,r⟩⟩
  | _ => none

def assignmentLeaf (ds : Descriptors) (read : Snapshot) (v : ConstructedValue)
    (nullable : Bool) (i : Nat) : Option (AssignPlan AssignedSlot) := do
  let b := (← ds[i]?).body
  let nullError := if nullable then none else some "22004"
  match v, b with
  | .null, .list .. => return .write ⟨some i,256,none⟩ nullError
  | .null, .record .. => return .write ⟨some i,128,none⟩ nullError
  | _, _ => pure ()
  if let some target := assignmentRef ds b then
    let tag := if target.kind == .node then 1024 else 2048
    let slot : AssignedSlot := ⟨some i,tag,none⟩
    match v with
    | .null => return .write slot nullError
    | .ref r =>
      if target.kind != r.kind then return .write slot (some "22G03")
      match assignRef read target r with
      | .ok _ => return .write slot
      | .error e => return .write slot (some e)
    | _ => return .write slot (some "22G03")
  let (s,tag) ← assignmentScalar b
  let slot : AssignedSlot := ⟨some i,tag,none⟩
  match v with
  | .null => return .write slot nullError
  | .integer n _ =>
    if !s.isNumeric then return .write slot (some "22G03")
    if s == .float64Type then
      guard (integerFits n .int64Type)
      return .write slot
    if integerFits n s then return .write {slot with exact := some n}
    return .write slot (some "22003")
  | .scalar src =>
    if src == s || ([src,s].all fun t => t == .timeType || t == .timetzType) ||
        ([src,s].all fun t => t == .datetimeType || t == .datetimetzType) then return .write slot
    if src.isNumeric && s.isNumeric then none else return .write slot (some "22G03")
  | _ => return .write slot (some "22G03")

def assignSeries (xs : List (AssignPlan α)) : AssignPlan α :=
  xs.foldr AssignPlan.product .empty

def assignAlternatives : List (AssignPlan α) → Option (AssignPlan α)
  | [] => none
  | [x] => some x
  | x :: y :: ys => (assignAlternatives (y :: ys)).map (.retry x ·)

def assignmentShape (b : TypeBody) (v : ConstructedValue) : Bool :=
  match v, b with
  | .list _, .list false .. => true
  | .record vs, .record fs =>
    decide ((vs.map Prod.fst).Nodup ∧ (vs.map Prod.fst).Perm (fs.map Prod.fst))
  | .list _, _ | .record _, _ => false
  | _, _ => true

/-- Compile finite constructor values from a checked descriptor table.
Every field and list item restarts selection at its own normalized ID.
Missing descriptors, unsupported leaf conversions and absent static shapes
are outside this model. The recursion follows the input, with no depth cap. -/
def buildAssignment (ds : Descriptors) (read : Snapshot) (i : Nat)
    (v : ConstructedValue) : Option (AssignPlan AssignedSlot) := do
  let f ← unpackId ds i
  if f.ids.isEmpty then
    match v with
    | .null => if f.nullable then return .write ⟨none,16384,none⟩ else none
    | _ => none
  let ids := f.ids.filter fun j => assignmentShape (descriptorAt ds j).body v
  let trials ← ids.mapM fun j => do
    match v with
    | .list vs =>
      let .list false bound child := (← ds[j]?).body | none
      let keep := bound.getD vs.length
      let bad := (vs.drop keep).any fun x => match x with | .null => false | _ => true
      let parts ← vs.attach.take keep |>.mapM fun x => buildAssignment ds read child x.val
      let dropped := List.replicate (vs.length - keep) (.write ⟨none,0,none⟩)
      let p := assignSeries (parts ++ dropped)
      return if bad then .truncate p else p
    | .record vs =>
      let .record fs := (← ds[j]?).body | none
      let parts ← vs.attach.mapM fun x => do
        let child ← fs.lookup x.val.1
        buildAssignment ds read child x.val.2
      return assignSeries parts
    | _ => assignmentLeaf ds read v f.nullable j
  assignAlternatives trials
termination_by sizeOf v
decreasing_by
  all_goals simp_wf
  all_goals
    have lt := List.sizeOf_lt_of_mem x.property
    first
    | omega
    | have smaller : sizeOf x.val.2 < sizeOf x.val := by
        generalize x.val = pair
        cases pair; simp; omega
      omega

def assignmentProgram (ds : Descriptors) (read : Snapshot) (t : ConstructedType)
    (v : ConstructedValue) : Option (AssignPlan AssignedSlot) := do
  guard (certified ds)
  let p ← buildAssignment ds read (← targetId? ds t) v
  guard p.uniform
  return p

def assignDescriptor (ds : Descriptors) (read : Snapshot) (t : ConstructedType)
    (v : ConstructedValue) :=
  (assignmentProgram ds read t v).map AssignPlan.result

/-- All successful compilations agree on SQLSTATE or the entire visible
slot array, independently of the array contents before entry. -/
theorem assignment_refines {ds read t v p}
    (ok : assignmentProgram ds read t v = some p) (slots : List AssignedSlot) :
    certified ds ∧ (∃ i, targetId? ds t = some i ∧ buildAssignment ds read i v = some p) ∧
    assignDescriptor ds read t v = some (observedScan (p.scan true slots)) ∧
    ∀ xs, observedScan (p.scan true slots) = .ok xs → xs.length = p.width := by
  simp only [assignDescriptor,ok,Option.map_some,AssignPlan.scan_result]
  cases cert : certified ds <;> simp [assignmentProgram,cert,guard,Option.bind_eq_some_iff] at ok
  obtain ⟨i,hi,h,good⟩ := ok
  exact ⟨rfl,⟨i,hi,h⟩,trivial,fun _ => AssignPlan.result_length good⟩

/-- Every site, including an arbitrary child reached by buildAssignment,
tries the shape-compatible members in strict recursive descriptor order. -/
theorem assignment_order {ds : Descriptors} {i : Nat} {f : UnionForm}
    (ok : certified ds) (form : unpackId ds i = some f) (v : ConstructedValue) :
    (f.ids.filter fun j => assignmentShape (descriptorAt ds j).body v).Pairwise
      (fun a b => recursiveLt ds ds.length a b = true) := by
  have ⟨entries,valid⟩ := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp ok).1)
  have nd := ((orderValid_iff ..).mp valid).1
  have ranked : (descriptorOrder ds).Pairwise (fun a b => recursiveLt ds ds.length a b = true) := by
    apply List.pairwise_iff_getElem.mpr
    intro x y hx hy lt
    rw [certified_sign ok (List.getElem_mem hx) (List.getElem_mem hy), precedesAt,
      index_at nd x hx,index_at nd y hy]
    exact decide_eq_true lt
  apply List.Pairwise.filter
  cases look : ds[i]? with
  | none => simp [unpackId,look] at form
  | some d =>
    have member := (List.getElem?_eq_some_iff.mp look).choose
    have entry := List.all_eq_true.mp (Bool.and_eq_true_iff.mp entries).2 i (List.mem_range.mpr member)
    cases body : d.body <;> simp [unpackId,look,body] at form <;> subst f <;> try simp
    rename_i ids
    simp [supportedEntry,descriptorAt,look,body] at entry
    have ordered : ids = ntseq (descriptorOrder ds) ids := by
      exact entry.2.1.2
    change ids.Pairwise _
    rw [ordered]
    exact ranked.filter _


/-- The C loop updates the first error from left to right. The sentinel
22G03 has the same observable effect as an initially empty error register. -/
def rememberFailure (first next : String) : String :=
  if first = "22G03" then next else first

def withFailure (first : String) : Except String α → Except String α
  | .ok x => .ok x
  | .error e => .error (rememberFailure first e)

def trialLoop : List (AssignPlan α) → String → List α → Except String (List α)
  | [], first, _ => .error first
  | p :: ps, first, slots =>
    let (failure, updated) := p.scan true slots
    match failure with
    | none => .ok updated
    | some e => trialLoop ps (rememberFailure first e) updated

theorem remember_assoc (a b c : String) :
    rememberFailure (rememberFailure a b) c = rememberFailure a (rememberFailure b c) := by
  by_cases h : a = "22G03" <;> simp [rememberFailure,h]

theorem trialLoop_result {xs : List (AssignPlan α)} {p}
    (compiled : assignAlternatives xs = some p) (first : String) (slots : List α) :
    trialLoop xs first slots = withFailure first p.result := by
  induction xs generalizing first slots p with
  | nil => contradiction
  | cons x xs ih =>
    rw [trialLoop]
    have eq := x.scan_result slots
    cases h : x.scan true slots with
    | mk err changed =>
      rw [h] at eq
      cases xs with
      | nil =>
        simp [assignAlternatives] at compiled
        subst p
        rw [← eq]
        cases err <;> rfl
      | cons y ys =>
        rw [assignAlternatives,Option.map_eq_some_iff] at compiled
        obtain ⟨q,hq,rfl⟩ := compiled
        rw [AssignPlan.result,← eq]
        cases err with
        | none => rfl
        | some e =>
          change trialLoop _ (rememberFailure first e) changed = _
          rw [ih hq]
          cases q.result <;> by_cases he : e = "22G03" <;>
            simp [observedScan,withFailure,he,remember_assoc] <;> simp [rememberFailure, he]

theorem alternatives_refine {xs : List (AssignPlan α)} {p}
    (compiled : assignAlternatives xs = some p) (slots : List α) :
    trialLoop xs "22G03" slots = p.result := by
  rw [trialLoop_result compiled]
  cases p.result <;> rfl

/-! ## Constructor assignment word streams (§22.10) -/

/-- Integer array emitted by emit_site_choices. Each site is a nonempty
list of alternatives. A positive arity introduces a list of child sites.
An arity of -1 also carries four scalar conversion words. -/
inductive WireBranch where
  | leaf (slot : Nat) (tag : Int) (status : Nat) (conversion : Option (Int × Int × Int × Int))
  | group (discarded : Int) (children : List (List WireBranch))

def WireBranch.words : WireBranch → List Int
  | .leaf i t s none => [0,i,t,s]
  | .leaf i t s (some (a,b,c,d)) => [-1,i,t,s,a,b,c,d]
  | .group bad children =>
    (children.length : Int) :: bad ::
      children.flatMap (fun xs => (xs.length : Int) :: xs.flatMap WireBranch.words)
termination_by w => sizeOf w
decreasing_by
  all_goals simp_wf
  all_goals
    have small := List.sizeOf_lt_of_mem (by assumption : _ ∈ children)
    have smaller := List.sizeOf_lt_of_mem (by assumption : _ ∈ xs)
    omega

def siteWords (xs : List WireBranch) : List Int :=
  (xs.length : Int) :: xs.flatMap WireBranch.words

/-- Structural checks performed even on skipped branches. Component
validation by try_assignment belongs to active, non-null conversion. -/
inductive WireOK (width : Nat) : WireBranch → Prop where
  | leaf {i t s c} (slot : i < width) (status : s ≤ 3) :
      WireOK width (.leaf i t s c)
  | group {bad children} (nonempty : children ≠ [])
      (sites : ∀ xs ∈ children, xs ≠ [])
      (branches : ∀ xs ∈ children, ∀ x ∈ xs, WireOK width x) :
      WireOK width (.group bad children)

abbrev WordReader (α : Type) := List Int → Option (α × List Int)

def readCounted (reader : WordReader α) : Nat → WordReader (List α)
  | 0, ws => some ([],ws)
  | n+1, ws => do
    let (x,more) ← reader ws
    let (xs,rest) ← readCounted reader n more
    return (x :: xs, rest)

def readSite (reader : WordReader WireBranch) : WordReader (List WireBranch)
  | n :: ws => if n > 0 then readCounted reader n.toNat ws else none
  | [] => none

def readBranch (width : Nat) : Nat → WordReader WireBranch
  | 0, _ => none
  | fuel+1, count :: ws => do
    if count > 0 then
      let bad :: more := ws | none
      let (children,rest) ← readCounted (readSite (readBranch width fuel)) count.toNat more
      return (.group bad children,rest)
    let i :: t :: s :: more := ws | none
    guard (0 ≤ i ∧ i.toNat < width ∧ 0 ≤ s ∧ s ≤ 3)
    if count = 0 then return (.leaf i.toNat t s.toNat none,more)
    guard (count = -1)
    let a :: b :: c :: d :: rest := more | none
    return (.leaf i.toNat t s.toNat (some (a,b,c,d)),rest)
  | _+1, [] => none

def decodeAssignment (width : Nat) (words : List Int) : Option (List WireBranch) := do
  let (xs,rest) ← readSite (readBranch width words.length) words
  guard rest.isEmpty
  return xs

theorem counted_prefix {encode : α → List Int} {reader : WordReader α} {xs : List α}
    (ok : ∀ x ∈ xs, ∀ rest, reader (encode x ++ rest) = some (x,rest)) (tail : List Int) :
    readCounted reader xs.length (xs.flatMap encode ++ tail) = some (xs,tail) := by
  induction xs with
  | nil => rfl
  | cons x xs ih =>
    rw [List.flatMap_cons,List.append_assoc,List.length_cons,readCounted,ok x (by simp)]
    have sub := ih (fun y hy => ok y (by simp [hy]))
    simp [sub]

theorem site_prefix {reader : WordReader WireBranch} {xs : List WireBranch}
    (nonempty : xs ≠ [])
    (ok : ∀ x ∈ xs, ∀ rest, reader (x.words ++ rest) = some (x,rest)) (tail : List Int) :
    readSite reader (siteWords xs ++ tail) = some (xs,tail) := by
  have pos : (xs.length : Int) > 0 := by exact_mod_cast List.length_pos_iff.mpr nonempty
  simp only [siteWords,List.cons_append,readSite,pos,↓reduceIte,Int.toNat_natCast]
  exact counted_prefix ok tail

theorem words_in_batch (encode : α → List Int) {x : α} {xs : List α} (mem : x ∈ xs) :
    (encode x).length ≤ (xs.flatMap encode).length := by
  induction xs with
  | nil => contradiction
  | cons a xs ih =>
    rw [List.flatMap_cons,List.length_append]
    rcases List.mem_cons.mp mem with rfl|h
    · omega
    · exact Nat.le_trans (ih h) (by omega)

/-- The reader consumes precisely one branch, even with later siblings or
an arbitrary trailing payload. A word count is sufficient recursion fuel. -/
theorem branch_prefix {width : Nat} {x : WireBranch} (valid : WireOK width x)
    (fuel : Nat) (enough : x.words.length ≤ fuel) (tail : List Int) :
    readBranch width fuel (x.words ++ tail) = some (x,tail) := by
  induction valid generalizing fuel tail with
  | @leaf i t s c slot status =>
    cases fuel with
    | zero => rcases c with _|⟨a,b,c,d⟩ <;> simp [WireBranch.words] at enough
    | succ n =>
      have hs : (s : Int) ≤ 3 := by omega
      rcases c with _|⟨a,b,c,d⟩ <;> simp [WireBranch.words,readBranch,guard,slot,hs]
  | @group bad children nonempty sites branches ih =>
    have len : (WireBranch.group bad children).words.length =
        (children.flatMap siteWords).length + 2 := by
      rw [WireBranch.words]; simp [siteWords]
    cases fuel with
    | zero => omega
    | succ n =>
      have parse : ∀ xs ∈ children, ∀ rest,
          readSite (readBranch width n) (siteWords xs ++ rest) = some (xs,rest) := by
        intro xs mem rest
        apply site_prefix (sites xs mem) _ rest
        intro y h more
        apply ih xs mem y h n _ more
        have sub := words_in_batch siteWords mem
        have item := words_in_batch WireBranch.words h
        simp only [siteWords,List.length_cons] at sub
        omega
      rw [WireBranch.words]
      change readBranch width (n+1) ((children.length : Int) :: bad ::
        (children.flatMap siteWords ++ tail)) = _
      simp [readBranch,nonempty,counted_prefix parse]

theorem read_assignment_prefix {width : Nat} {xs : List WireBranch}
    (nonempty : xs ≠ []) (ok : ∀ x ∈ xs, WireOK width x) (tail : List Int) :
    readSite (readBranch width (siteWords xs ++ tail).length) (siteWords xs ++ tail) =
      some (xs,tail) := by
  apply site_prefix nonempty _ tail
  intro x mem rest
  apply branch_prefix (ok x mem) _ _ rest
  have len := words_in_batch WireBranch.words mem
  simp only [List.length_append,siteWords,List.length_cons]
  omega

theorem decode_assignment_iff {width : Nat} {xs : List WireBranch}
    (nonempty : xs ≠ []) (ok : ∀ x ∈ xs, WireOK width x) (tail : List Int) :
    decodeAssignment width (siteWords xs ++ tail) =
      if tail.isEmpty then some xs else none := by
  unfold decodeAssignment
  rw [read_assignment_prefix nonempty ok]
  cases tail <;> rfl

def ReaderLaw (r : WordReader α) (encode : α → List Int) (valid : α → Prop) :=
  ∀ input x rest, r input = some (x,rest) → input = encode x ++ rest ∧ valid x

theorem counted_law {r : WordReader α} {encode : α → List Int} {valid : α → Prop}
    (law : ReaderLaw r encode valid) (n : Nat) :
    ReaderLaw (readCounted r n) (List.flatMap encode) (fun xs => xs.length = n ∧ ∀ x ∈ xs, valid x) := by
  induction n with
  | zero =>
    intro input xs rest ok
    simp [readCounted] at ok
    rcases ok with ⟨rfl,rfl⟩
    simp
  | succ n ih =>
    intro input xs rest ok
    simp [readCounted,Option.bind_eq_some_iff] at ok
    obtain ⟨a,more,h,xs',hs,rfl⟩ := ok
    obtain ⟨rfl,va⟩ := law _ _ _ h
    obtain ⟨rfl,len,vs⟩ := ih _ _ _ hs
    simp [len,va]
    exact vs

theorem site_law {width r} (law : ReaderLaw r WireBranch.words (WireOK width)) :
    ReaderLaw (readSite r) siteWords (fun xs => xs ≠ [] ∧ ∀ x ∈ xs, WireOK width x) := by
  intro input xs rest ok
  cases input with
  | nil => contradiction
  | cons count more =>
    rw [readSite] at ok
    split at ok
    · rename_i pos
      obtain ⟨consumed,len,all⟩ := counted_law law count.toNat _ _ _ ok
      refine ⟨?_,?_,all⟩
      · simp [siteWords,consumed,len,Int.toNat_of_nonneg (by omega : 0 ≤ count)]
      · intro empty
        rw [empty,List.length_nil] at len
        omega
    · contradiction

theorem branch_law (width fuel : Nat) :
    ReaderLaw (readBranch width fuel) WireBranch.words (WireOK width) := by
  induction fuel with
  | zero => intro _ _ _ h; contradiction
  | succ fuel ih =>
    intro words x tail ok
    cases words with
    | nil => contradiction
    | cons count ws =>
      rw [readBranch.eq_def] at ok
      simp only at ok
      split at ok
      · cases ws with
        | nil => contradiction
        | cons flag more =>
          simp [Option.bind_eq_some_iff] at ok
          obtain ⟨children,h,rfl⟩ := ok
          obtain ⟨consumed,len,all⟩ := counted_law (site_law ih) count.toNat _ _ _ h
          constructor
          · simp [WireBranch.words,consumed,len,Int.toNat_of_nonneg (by omega : 0 ≤ count)]
            rfl
          · apply WireOK.group _ (fun xs mem => (all xs mem).1) (fun xs mem => (all xs mem).2)
            intro empty
            rw [empty,List.length_nil] at len
            omega
      · match ws with
        | i :: tag :: s :: more =>
          simp [guard,Option.bind_eq_some_iff] at ok
          obtain ⟨⟨ipos,slot,spos,status⟩,ok⟩ := ok
          split at ok
          · rename_i eq
            subst count
            cases ok
            exact ⟨by simp [WireBranch.words,Int.toNat_of_nonneg ipos,Int.toNat_of_nonneg spos],
                WireOK.leaf slot (by omega)⟩
          · split at ok
            · rename_i eq
              subst count
              match more with
              | a :: b :: c :: d :: rest =>
                cases ok
                exact ⟨by simp [WireBranch.words,Int.toNat_of_nonneg ipos,Int.toNat_of_nonneg spos],
                    WireOK.leaf slot (by omega)⟩
              | [] | [_] | [_,_] | [_,_,_] => contradiction
            · contradiction
        | [] | [_] | [_,_] => contradiction

theorem decode_sound {width words xs} (ok : decodeAssignment width words = some xs) :
    words = siteWords xs ∧ xs ≠ [] ∧ ∀ x ∈ xs, WireOK width x := by
  simp [decodeAssignment,guard,Option.bind_eq_some_iff] at ok
  obtain ⟨_,_,parsed,rfl,rfl⟩ := ok
  simpa using site_law (branch_law width words.length) _ _ _ parsed

/-- The entire domain of the structural decoder, including malformed
and truncated streams. This does not assume a well-formed input. -/
theorem decoded_iff {width words xs} :
    decodeAssignment width words = some xs ↔
      words = siteWords xs ∧ xs ≠ [] ∧ ∀ x ∈ xs, WireOK width x := by
  refine ⟨decode_sound, ?_⟩
  rintro ⟨rfl,nonempty,valid⟩
  simpa using decode_assignment_iff nonempty valid []

/-- Slot numbers refer to the input and output arrays of _assign_tree.
Tags are retained as signed words. The payload model covers NULL and
integer frames with signed or unsigned binary bounds. -/
structure WireSlot where
  index : Nat
  tag : Int
  exact : Option Int := none
  deriving Repr, DecidableEq

def wireLeaf (values : List (Option Int)) (slot : Nat) (tag : Int) (status : Nat)
    (conversion : Option (Int × Int × Int × Int)) : Option (AssignPlan WireSlot) := do
  let v ← values[slot]?
  let x : WireSlot := ⟨slot,tag,none⟩
  match status with
  | 1 => return .write x (some "22004")
  | 2 => return .write x (some "22G0W")
  | 3 => return .write x (some "22G03")
  | 0 =>
    let some n := v | return .write x
    let some (family,kind,lo,bits) := conversion | return .write x
    guard ((family = 2 ∨ family = 4) ∧ (kind = 1 ∨ kind = 2) ∧ lo = 0 ∧
      1 ≤ bits ∧ bits ≤ 256)
    if fitsBinaryInteger (kind == 1) bits.toNat n then return .write {x with exact := some n}
    return .write x (some "22003")
  | _ => none

def mapWireBranch (leaf : Nat → Int → Nat → Option (Int × Int × Int × Int) →
    Option (AssignPlan α)) (w : WireBranch) : Option (AssignPlan α) := do
  match w with
  | .leaf i t s c => leaf i t s c
  | .group flag children =>
    let ps ← children.mapM fun xs => do
      assignAlternatives (← xs.mapM (mapWireBranch leaf))
    let p := assignSeries ps
    return if flag = 0 then p else .truncate p
termination_by sizeOf w
decreasing_by
  all_goals simp_wf
  all_goals
    have small := List.sizeOf_lt_of_mem (by assumption : _ ∈ children)
    have smaller := List.sizeOf_lt_of_mem (by assumption : _ ∈ xs)
    omega

def wirePlan (values : List (Option Int)) : WireBranch → Option (AssignPlan WireSlot) :=
  mapWireBranch (wireLeaf values)

/-- The slice execution model requires consecutive slots in child order
and an identical slice for every alternative at a site. -/
def slotLayout : AssignPlan WireSlot → Nat → Bool
  | .empty, _ => true
  | .write x _, start => x.index == start
  | .truncate p, start => slotLayout p start
  | .product a b, start => slotLayout a start && slotLayout b (start + a.width)
  | .retry a b, start => slotLayout a start && slotLayout b start && a.width == b.width

theorem slotLayout_result {p : AssignPlan WireSlot} {start : Nat} (layout : slotLayout p start)
    {xs} (ok : p.result = .ok xs) : xs.map WireSlot.index = List.range' start p.width := by
  induction p generalizing xs start with
  | empty => cases ok; rfl
  | write v status =>
    cases status <;> cases ok
    simpa [slotLayout,AssignPlan.width] using layout
  | truncate => contradiction
  | product a b ih jh =>
    simp only [slotLayout,Bool.and_eq_true] at layout
    rw [AssignPlan.result] at ok
    cases ha : a.result <;> rw [ha] at ok
    · contradiction
    cases hb : b.result <;> rw [hb] at ok
    · contradiction
    cases ok
    rw [List.map_append,ih layout.1 ha,jh layout.2 hb,List.range'_append_1,AssignPlan.width]
  | retry a b ih jh =>
    simp only [slotLayout,Bool.and_eq_true,beq_iff_eq] at layout
    rw [AssignPlan.result] at ok
    cases ha : a.result with
    | ok ys =>
      rw [ha] at ok
      cases ok
      exact ih layout.1.1 ha
    | error e =>
      rw [AssignPlan.width,layout.2]
      apply jh layout.1.2
      cases hb : b.result <;> by_cases eq : e = "22G03" <;> simp [ha,hb,eq] at ok ⊢ <;> assumption

def compileSite (values : List (Option Int)) (xs : List WireBranch) : Option (AssignPlan WireSlot) := do
  let p ← assignAlternatives (← xs.mapM (wirePlan values))
  guard (slotLayout p 0 && p.width == values.length)
  return p

def executeWords (values : List (Option Int)) (words : List Int) (initial : List WireSlot) :=
  (decodeAssignment values.length words).bind fun xs =>
    (compileSite values xs).map fun p => observedScan (p.scan true initial)

theorem encoded_execution {values : List (Option Int)} {xs : List WireBranch} {p}
    (nonempty : xs ≠ []) (ok : ∀ x ∈ xs, WireOK values.length x)
    (compiled : compileSite values xs = some p) (initial : List WireSlot) :
    executeWords values (siteWords xs) initial = some p.result ∧
      ∀ out, p.result = .ok out → out.map WireSlot.index = List.range values.length := by
  have decoded := decode_assignment_iff nonempty ok []
  simp only [List.append_nil,List.isEmpty_nil,↓reduceIte] at decoded
  constructor
  · simp [executeWords,decoded,compiled,AssignPlan.scan_result]
  · intro out result
    simp [compileSite,guard,Option.bind_eq_some_iff] at compiled
    obtain ⟨_,_,_,layout,width⟩ := compiled
    rw [slotLayout_result layout result,width,List.range_eq_range']

/-! ## Constructor code generation (§22.10)

The plan has a right-associated product for each child list and a retry
chain for each site. A suspended children list is closed only at a site
boundary. The siblings of a retry all start at the same slot. -/
inductive PendingSite where
  | children (xs : List (List WireBranch))
  | choices (xs : List WireBranch)

def PendingSite.finish : PendingSite → Option (List WireBranch)
  | .children [] => none
  | .children xs => some [.group 0 xs]
  | .choices xs => some xs

/-- The status word precedes execution of the scalar conversion.
In particular 22003 is a conversion outcome, never a status word. -/
def leafStatus : Option String → Option Nat
  | none | some "22003" => some 0
  | some "22004" => some 1
  | some "22G0W" => some 2
  | some "22G03" => some 3
  | _ => none

def integerComponent (ds : Descriptors) (x : AssignedSlot) : Option (Int × Int × Int × Int) := do
  let .number true ⟨false,p,0⟩ := (← ds[← x.member]?).body | none
  return (x.tag,1,0,Int.ofNat (p+1))

def lowerSite (ds : Descriptors) : AssignPlan AssignedSlot → Nat → Option PendingSite
  | .empty, _ => some (.children [])
  | .write x err, i => do
    let s ← leafStatus err
    -- The plan carries no floating-point, string or Boolean frame.
    -- Do not substitute a zero-arity tag write for a framed conversion.
    guard (x.tag ≠ 1 ∧ x.tag ≠ 8 ∧ x.tag ≠ 16)
    let component := integerComponent ds x
    guard (x.tag ≠ 4 ∨ component.isSome)
    return .choices [.leaf i x.tag s component]
  | .product a b, i => do
    let first ← (← lowerSite ds a i).finish
    let .children rest ← lowerSite ds b (i+a.width) | none
    return .children (first :: rest)
  | .retry a b, i => do
    let first ← (← lowerSite ds a i).finish
    let rest ← (← lowerSite ds b i).finish
    return .choices (first ++ rest)
  | .truncate p, i => do
    let .children (x :: xs) ← lowerSite ds p i | none
    return .choices [.group 1 (x :: xs)]

def emittedSite (ds : Descriptors) (p : AssignPlan AssignedSlot) : Option (List WireBranch) :=
  (lowerSite ds p 0).bind PendingSite.finish

theorem retry_offset {ds a b i x y}
    (left : (lowerSite ds a i).bind PendingSite.finish = some x)
    (right : (lowerSite ds b i).bind PendingSite.finish = some y) :
    lowerSite ds (.retry a b) i = some (.choices (x ++ y)) := by
  cases l : lowerSite ds a i <;> simp [l] at left
  cases r : lowerSite ds b i <;> simp [r] at right
  simp [lowerSite,l,r,left,right]

theorem next_slot {ds a b i x ys}
    (left : (lowerSite ds a i).bind PendingSite.finish = some x)
    (right : lowerSite ds b (i+a.width) = some (.children ys)) :
    lowerSite ds (.product a b) i = some (.children (x :: ys)) := by
  cases l : lowerSite ds a i <;> simp [l] at left
  simp [lowerSite,l,right,left]

/-- A structural comparison checks the leaf data before any candidate
is selected. Member identifiers are private to the descriptor model. -/
def AssignPlan.eraseSlots (f : α → β) : AssignPlan α → AssignPlan β
  | .empty => .empty
  | .write x e => .write (f x) e
  | .product a b => .product (a.eraseSlots f) (b.eraseSlots f)
  | .retry a b => .retry (a.eraseSlots f) (b.eraseSlots f)
  | .truncate a => .truncate (a.eraseSlots f)

def slotResult (f : α → β) : Except String (List α) → Except String (List β)
  | .ok xs => .ok (xs.map f)
  | .error e => .error e

theorem erase_slots_result (p : AssignPlan α) (f : α → β) :
    (p.eraseSlots f).result = slotResult f p.result := by
  induction p with
  | empty | truncate => rfl
  | write x err => cases err <;> rfl
  | product a b ih jh =>
    cases ha : a.result <;> cases hb : b.result <;>
      simp only [AssignPlan.eraseSlots,AssignPlan.result,ih,jh,ha,hb] <;> try rfl
    exact congrArg Except.ok (List.map_append.symm)
  | retry a b ih jh =>
    cases ha : a.result with
    | ok => simp [AssignPlan.eraseSlots,AssignPlan.result,ih,ha,slotResult]
    | error e =>
      cases hb : b.result <;> by_cases h : e = "22G03" <;>
        simp [AssignPlan.eraseSlots,AssignPlan.result,ih,jh,ha,hb,slotResult,h]

deriving instance DecidableEq for AssignPlan

def assignedData (x : AssignedSlot) := (Int.ofNat x.tag, x.exact)
def wireData (x : WireSlot) := (x.tag, x.exact)

/-- Check each generated leaf and branch against the source plan.
This is translation validation. No output or final SQLSTATE is compared. -/
def checkSite (values : List (Option Int)) (p : AssignPlan AssignedSlot)
    (xs : List WireBranch) : Option (AssignPlan WireSlot) := do
  let q ← compileSite values xs
  guard (q.eraseSlots wireData = p.eraseSlots assignedData)
  return q

theorem checkSite_correct {values p xs q} (h : checkSite values p xs = some q) :
    compileSite values xs = some q ∧ slotResult wireData q.result = slotResult assignedData p.result := by
  simp [checkSite,guard,Option.bind_eq_some_iff] at h
  obtain ⟨compiled,same⟩ := h
  exact ⟨compiled,by rw [← erase_slots_result,← erase_slots_result,same]⟩

def safeBranch (width : Nat) : WireBranch → Bool
  | .leaf i _ s _ => decide (i < width ∧ s ≤ 3)
  | .group _ children => !children.isEmpty &&
      (children.map fun xs => !xs.isEmpty && (xs.map (safeBranch width)).all id).all id
termination_by x => sizeOf x
decreasing_by
  all_goals simp_wf
  all_goals
    have small := List.sizeOf_lt_of_mem (by assumption : _ ∈ children)
    have smaller := List.sizeOf_lt_of_mem (by assumption : _ ∈ xs)
    omega

theorem safeBranch_ok {width : Nat} {x : WireBranch} (h : safeBranch width x) :
    WireOK width x := by
  cases hx0 : x with
  | leaf =>
    simp [hx0, safeBranch] at h
    exact .leaf h.1 h.2
  | group _ children =>
    simp [hx0, safeBranch] at h
    refine .group h.1 (fun xs hx => (h.2 xs hx).1) ?_
    intro xs hx y hy
    exact safeBranch_ok ((h.2 xs hx).2 y hy)
termination_by sizeOf x
decreasing_by
  have small := List.sizeOf_lt_of_mem hx
  have smaller := List.sizeOf_lt_of_mem hy
  subst x
  simp_wf
  omega

def emitProgram (ds : Descriptors) (values : List (Option Int))
    (p : AssignPlan AssignedSlot) : Option (List Int) := do
  let xs ← emittedSite ds p
  guard (!xs.isEmpty && xs.all (safeBranch values.length))
  let _ ← checkSite values p xs
  return siteWords xs

theorem emitProgram_correct {ds values p words} (ok : emitProgram ds values p = some words)
    (initial : List WireSlot) :
    (executeWords values words initial).map (slotResult wireData) =
      some (slotResult assignedData p.result) := by
  simp [emitProgram,guard,Option.bind_eq_some_iff] at ok
  obtain ⟨xs,_,⟨hne,valid⟩,⟨_,hq⟩,rfl⟩ := ok
  obtain ⟨compiled,eq⟩ := checkSite_correct hq
  rw [(encoded_execution hne (fun _ h => safeBranch_ok (valid _ h)) compiled initial).1]
  exact congrArg some eq

def generateAssignment (ds : Descriptors) (read : Snapshot) (t : ConstructedType)
    (v : ConstructedValue) (values : List (Option Int)) : Option (List Int) := do
  emitProgram ds values (← assignmentProgram ds read t v)

theorem generated_assignment {ds read t v values words}
    (ok : generateAssignment ds read t v values = some words) (initial : List WireSlot) :
    (executeWords values words initial).map (slotResult wireData) =
      (assignDescriptor ds read t v).map (slotResult assignedData) := by
  simp [generateAssignment,Option.bind_eq_some_iff] at ok
  obtain ⟨p,plan,h⟩ := ok
  rw [emitProgram_correct h,assignDescriptor,plan]
  rfl

/-! ## Exact numeric conversion (§22.10 GR 4 b vii)

A finite exact value denotes coefficient / 10^scale. IA021 uses the
exception branch for loss of significant digits in the bounded targets.
The tests compare the exact value and scale, including trailing zeroes. -/
structure FixedValue where
  coefficient : Int
  scale : Nat
  deriving DecidableEq, Repr

inductive ExactBound where
  | binary (signed : Bool) (bits : Nat)
  | decimal (signed : Bool) (precision scale : Nat)
  deriving DecidableEq, Repr

def ExactBound.valid : ExactBound → Bool
  | .binary _ bits => decide (0 < bits ∧ bits ≤ 256)
  | .decimal _ p s => decide (0 < p ∧ p ≤ 1000 ∧ s ≤ p)

def ExactBound.scale : ExactBound → Nat
  | .binary .. => 0
  | .decimal _ _ s => s

def ExactBound.admits (n : Int) : ExactBound → Bool
  | .binary signed bits => fitsBinaryInteger signed bits n
  | .decimal signed p _ =>
    let limit := (10 : Int)^p
    decide ((if signed then -limit < n else 0 ≤ n) ∧ n < limit)

def ExactBound.component : ExactBound → Int × Int × Int × Int
  | .binary signed bits => (4, if signed then 1 else 2, 0, bits)
  | .decimal signed p s => (4, if signed then 3 else 5, s, p)

def FixedValue.equivalent (x y : FixedValue) : Prop :=
  x.coefficient * (10 : Int)^y.scale = y.coefficient * (10 : Int)^x.scale

def exactAssignment (x : FixedValue) (b : ExactBound) : Except String FixedValue :=
  if !b.valid then .error "22023" else
  let numerator := x.coefficient * (10 : Int)^b.scale
  let divisor := (10 : Int)^x.scale
  let n := numerator / divisor
  if numerator % divisor = 0 ∧ b.admits n then .ok ⟨n,b.scale⟩ else .error "22003"

theorem exact_iff (x y : FixedValue) (b : ExactBound) :
    exactAssignment x b = .ok y ↔
      b.valid ∧ y.scale = b.scale ∧ b.admits y.coefficient ∧ x.equivalent y := by
  rcases y with ⟨n,s⟩
  unfold exactAssignment FixedValue.equivalent
  simp only [Bool.not_eq_true']
  split
  · rename_i h
    simp [h]
  · rename_i h
    have valid : b.valid = true := by simpa using h
    split
    · rename_i ok
      constructor
      · intro eq
        cases eq
        exact ⟨valid,rfl,ok.2,(Int.ediv_mul_cancel (Int.dvd_of_emod_eq_zero ok.1)).symm⟩
      · rintro ⟨_,rfl,_,equal⟩
        have nz : (10 : Int)^x.scale ≠ 0 := Int.ne_of_gt (Int.pow_pos (by decide))
        rw [← Int.eq_ediv_of_mul_eq_left nz equal.symm]
    · rename_i no
      refine ⟨by intro h; contradiction, ?_⟩
      rintro ⟨_,rfl,fits,equal⟩
      have nz : (10 : Int)^x.scale ≠ 0 := Int.ne_of_gt (Int.pow_pos (by decide))
      apply False.elim
      apply no
      rw [← Int.eq_ediv_of_mul_eq_left nz equal.symm]
      exact ⟨Int.emod_eq_zero_of_dvd ⟨n,by rw [equal,Int.mul_comm]⟩,fits⟩

theorem exact_failure {x : FixedValue} {b : ExactBound} (ok : b.valid) :
    exactAssignment x b = .error "22003" ↔
      ¬∃ y, y.scale = b.scale ∧ b.admits y.coefficient ∧ x.equivalent y := by
  have iff : ∀ y, exactAssignment x b = .ok y ↔
      y.scale = b.scale ∧ b.admits y.coefficient ∧ x.equivalent y :=
    fun y => by simp [exact_iff,ok]
  simp only [← iff]
  unfold exactAssignment
  simp only [ok, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
  split <;> simp

theorem exact_integer_bridge {bits : Nat} {signed : Bool} (n : Int)
    (valid : (ExactBound.binary signed bits).valid) :
    exactAssignment ⟨n,0⟩ (.binary signed bits) =
      if fitsBinaryInteger signed bits n then .ok ⟨n,0⟩ else .error "22003" := by
  simp [exactAssignment,valid,ExactBound.admits,ExactBound.scale]

/-- Endpoints of the finite nonzero IEEE binary64 range. -/
def inDoubleRange (x : FixedValue) : Bool :=
  let n := x.coefficient.natAbs
  let d := 10^x.scale
  decide (n = 0 ∨ (d ≤ n * 2^1074 ∧ n ≤ d * ((2^53 - 1) * 2^971)))

inductive RoundedClass where
  | nonfinite | zero | smallest | interior | largest

/-- The endpoint tests of assignment_float_in_range, using magnitudes.
The class of the rounded float comes from the PostgreSQL conversion. -/
def doubleEndpointCheck (x : FixedValue) : RoundedClass → Bool
  | .nonfinite => false
  | .zero => decide (x.coefficient.natAbs = 0)
  | .smallest => decide (10^x.scale ≤ x.coefficient.natAbs * 2^1074)
  | .interior => true
  | .largest => decide (x.coefficient.natAbs ≤ 10^x.scale * ((2^53 - 1) * 2^971))

/-- Rounding can only hide an overflow at the largest finite value
and an underflow at zero or the smallest subnormal. This assumption
does not specify tie breaking or require exact binary representability. -/
def roundingEnvelope (x : FixedValue) (r : RoundedClass) : Prop :=
  let n := x.coefficient.natAbs
  let d := 10^x.scale
  let top := d * ((2^53-1)*2^971)
  match r with
  | .nonfinite => top < n ∧ n ≠ 0
  | .zero => n * 2^1074 < d
  | .smallest => n ≠ 0 ∧ n ≤ top
  | .interior => d ≤ n * 2^1074 ∧ n ≤ top
  | .largest => d ≤ n * 2^1074

theorem double_endpoints (x : FixedValue) (r : RoundedClass) (h : roundingEnvelope x r) :
    doubleEndpointCheck x r = inDoubleRange x := by
  apply Bool.eq_iff_iff.mpr
  cases r <;> simp only [roundingEnvelope,doubleEndpointCheck,inDoubleRange,decide_eq_true_eq] at h ⊢
  · simp only [Bool.false_eq_true, h.2, Nat.not_le.mpr h.1, and_false, or_self]
  · simp only [Nat.not_le.mpr h, false_and, or_false]
  · simp only [h.1,h.2,false_or,and_true]
  · simp only [h.1,h.2,and_self,or_true]
  · have nz : x.coefficient.natAbs ≠ 0 := by
      intro eq
      simp only [eq,Nat.zero_mul] at h
      exact Nat.not_le.mpr (Nat.pow_pos (by decide)) h
    simp only [nz,h,false_or,true_and]

/-- Under round-to-nearest-even a finite binary64 operand halfway
between zero and the first binary32 subnormal rounds to zero. Here
x represents the binary64 operand exactly, after the first conversion. -/
def inSingleRange (x : FixedValue) : Bool :=
  let n := x.coefficient.natAbs
  let d := 10^x.scale
  decide (n ≤ d * ((2^24 - 1) * 2^104) ∧ (n = 0 ∨ d < n * 2^150))

theorem single_half_underflow (x : FixedValue) (tie : 10^x.scale = x.coefficient.natAbs * 2^150) :
    inSingleRange x = false := by
  have nz : x.coefficient.natAbs ≠ 0 := by
    intro eq
    simp [eq] at tie
  simp [inSingleRange,nz,tie]

/-! ## Temporal assignment (§20.8, §22.10 GR 4 b viii)

Days are ordinals, time is in microseconds, and UTC displacement is in
signed minutes. Calendar parsing and SQL timestamp range are external.
For a TIME converted to DATETIME, attach today's date after wrapping.
For a DATETIME converted to LOCAL DATETIME, retain the day carry. -/
def dayMicros : Int := 86400000000

structure ClockValue where
  day : Option Int
  ticks : Int
  zone : Option Int
  deriving DecidableEq, Repr

def ClockValue.valid (x : ClockValue) : Prop :=
  0 ≤ x.ticks ∧ x.ticks < dayMicros ∧ -840 ≤ x.zone.getD 0 ∧ x.zone.getD 0 ≤ 840

def ClockValue.convert (x : ClockValue) (today session : Int)
    (datetime zoned : Bool) : ClockValue :=
  let shifted := x.ticks + (if zoned then 0 else x.zone.getD 0 * 60000000)
  let day := x.day.map (fun d => d + shifted / dayMicros)
  ⟨if datetime then some (day.getD today) else none, shifted % dayMicros,
    if zoned then some (x.zone.getD session) else none⟩

theorem clock_valid (x : ClockValue) (hx : x.valid) (today session : Int)
    (hz : -840 ≤ session ∧ session ≤ 840) (dt zoned : Bool) :
    (x.convert today session dt zoned).valid := by
  unfold ClockValue.valid ClockValue.convert
  dsimp
  refine ⟨Int.emod_nonneg _ (by decide), Int.emod_lt_of_pos _ (by decide), ?_⟩
  cases zoned <;> cases h : x.zone <;> simp [ClockValue.valid,h] at hx ⊢ <;> omega

theorem clock_zoned (x : ClockValue) (hx : x.valid) (today session : Int) (dt : Bool) :
    x.convert today session dt true =
      ⟨if dt then some (x.day.getD today) else none, x.ticks, some (x.zone.getD session)⟩ := by
  have zero := Int.ediv_eq_zero_of_lt hx.1 hx.2.1
  have rem := Int.emod_eq_of_lt hx.1 hx.2.1
  simp [ClockValue.convert,zero,rem]

theorem local_time_wrap (t zone today session : Int) :
    (ClockValue.mk none t (some zone)).convert today session true false =
      ⟨some today,(t + zone * 60000000) % dayMicros,none⟩ := by rfl

theorem datetime_shift (d t zone today session : Int) :
    let out := (ClockValue.mk (some d) t (some zone)).convert today session true false
    out.day.getD today * dayMicros + out.ticks = d * dayMicros + t + zone * 60000000 := by
  simp only [ClockValue.convert,Option.getD_some,Option.map_some,↓reduceIte,Bool.false_eq_true,
    Int.add_mul]
  have eq := Int.ediv_mul_add_emod (t + zone * 60000000) dayMicros
  omega

/-- The four target tags used by emit_site_temporal. Store assignment
only crosses the zone boundary within the same TIME/DATETIME family. -/
def ClockValue.tag (x : ClockValue) : Int :=
  if x.day.isSome then (if x.zone.isSome then 262144 else 131072)
  else (if x.zone.isSome then 65536 else 32768)

def ClockValue.assign (x : ClockValue) (session target : Int) : Except String ClockValue :=
  if target = x.tag then .ok x
  else if x.day.isSome && (target == 131072 || target == 262144) then
    .ok (x.convert 0 session true (target == 262144))
  else if x.day.isNone && (target == 32768 || target == 65536) then
    .ok (x.convert 0 session false (target == 65536))
  else .error "22G03"

theorem assigned_clock_tag (x y : ClockValue) (session target : Int)
    (ok : x.assign session target = .ok y) : y.tag = target ∧ y.day.isSome = x.day.isSome := by
  unfold ClockValue.assign at ok
  split at ok
  · cases ok
    exact ⟨by symm; assumption,rfl⟩
  · split at ok
    · rename_i h
      cases ok
      simp at h
      rcases h with ⟨h,rfl|rfl⟩ <;> simp [ClockValue.tag,ClockValue.convert,h]
    · split at ok
      · rename_i h
        cases ok
        simp at h
        rcases h with ⟨h,rfl|rfl⟩ <;> simp [ClockValue.tag,ClockValue.convert,h]
      · contradiction

/-! ## Binary rounding (§22.10, IEEE 754-2019 §4.3.1)

Measure a nonnegative rational in units of the least subnormal.
Spacing doubles at each binade above the first normal binade. Cap
the spacing at the last finite binade so the overflow midpoint is
rounded on that grid too. The sign is applied after rounding. -/
def evenQuotient (n d : Nat) : Nat :=
  let q := n / d
  let r := n % d
  if 2*r < d ∨ (2*r = d ∧ q % 2 = 0) then q else q+1

theorem evenQuotient_spec (n d : Nat) (hd : 0 < d) :
    let k := evenQuotient n d
    (2*n ≤ 2*(k*d)+d ∧ 2*(k*d) ≤ 2*n+d) ∧
    ((2*n = 2*(k*d)+d ∨ 2*(k*d) = 2*n+d) → k % 2 = 0) := by
  have eq := Nat.mod_add_div n d
  rw [Nat.mul_comm d (n/d)] at eq
  have lt := Nat.mod_lt n hd
  unfold evenQuotient
  dsimp only
  split
  · omega
  · rw [Nat.add_mul, Nat.one_mul]
    omega

theorem evenQuotient_sandwich (n d m : Nat) (hd : 0 < d) :
    (n ≤ m*d → evenQuotient n d ≤ m) ∧ (m*d ≤ n → m ≤ evenQuotient n d) := by
  have h := (evenQuotient_spec n d hd).1
  constructor
  · intro hn
    apply Nat.le_of_not_gt
    intro gt
    have l := Nat.mul_le_mul_right d (show m+1 ≤ evenQuotient n d from gt)
    rw [Nat.add_mul,Nat.one_mul] at l
    omega
  · intro hn
    apply Nat.le_of_not_gt
    intro gt
    have l := Nat.mul_le_mul_right d (show evenQuotient n d + 1 ≤ m from gt)
    rw [Nat.add_mul,Nat.one_mul] at l
    omega

structure BinaryGrid where
  fraction : Nat
  lastShift : Nat

def binary64Grid : BinaryGrid := ⟨52,2045⟩
def binary32Grid : BinaryGrid := ⟨23,253⟩

def BinaryGrid.step (b : BinaryGrid) (n d : Nat) :=
  2 ^ min ((n / d).log2 - b.fraction) b.lastShift

def BinaryGrid.top (b : BinaryGrid) : Nat :=
  (2^(b.fraction+1)-1) * 2^b.lastShift

def BinaryGrid.round (b : BinaryGrid) (n d : Nat) : Nat :=
  let step := b.step n d
  evenQuotient n (step*d) * step

theorem grid_rounding (b : BinaryGrid) (n d : Nat) (hd : 0 < d) :
    let r := b.round n d
    let step := b.step n d
    step ∣ r ∧ 2*n ≤ 2*(r*d)+step*d ∧ 2*(r*d) ≤ 2*n+step*d ∧
      ((2*n = 2*(r*d)+step*d ∨ 2*(r*d) = 2*n+step*d) → (r/step)%2 = 0) := by
  have hs : 0 < b.step n d := Nat.pow_pos (by decide)
  have h := evenQuotient_spec n _ (Nat.mul_pos hs hd)
  dsimp only [BinaryGrid.round]
  rw [Nat.mul_div_cancel _ hs,Nat.mul_assoc]
  exact ⟨Nat.dvd_mul_left _ _,h.1.1,h.1.2,h.2⟩

theorem grid_upper (b : BinaryGrid) (n d : Nat) (hd : 0 < d) :
    (n ≤ b.top*d → b.round n d ≤ b.top) ∧
    (b.top*d ≤ n → b.top ≤ b.round n d) := by
  have hs : 0 < b.step n d := Nat.pow_pos (by decide)
  have dv : b.step n d ∣ b.top :=
    Nat.dvd_mul_left_of_dvd (Nat.pow_dvd_pow 2 (Nat.min_le_right _ _)) _
  obtain ⟨k,hk⟩ := dv
  rw [Nat.mul_comm _ k] at hk
  have h := evenQuotient_sandwich n _ k (Nat.mul_pos hs hd)
  rw [hk,Nat.mul_assoc]
  exact ⟨fun hn => Nat.mul_le_mul_right _ (h.1 hn),fun hn => Nat.mul_le_mul_right _ (h.2 hn)⟩

theorem grid_lower (b : BinaryGrid) (n d : Nat) (hd : 0 < d) :
    (n < d → b.round n d ≤ 1) ∧ (d ≤ n → 1 ≤ b.round n d) ∧
    (n = 0 → b.round n d = 0) := by
  have hs : 0 < b.step n d := Nat.pow_pos (by decide)
  have h := evenQuotient_sandwich n _ 1 (Nat.mul_pos hs hd)
  constructor
  · intro hn
    have e : b.step n d = 1 := by simp [BinaryGrid.step,Nat.div_eq_of_lt hn]
    unfold BinaryGrid.round
    simp only [e,Nat.one_mul,Nat.mul_one] at *
    exact h.1 (Nat.le_of_lt hn)
  constructor
  · intro hn
    have nz := (Nat.le_div_iff_mul_le hd).mpr (show 1*d ≤ n by omega)
    have l : b.step n d ≤ n/d :=
      Nat.le_trans (Nat.pow_le_pow_right (by decide : 0 < 2)
        (Nat.le_trans (Nat.min_le_left _ _) (Nat.sub_le _ _))) (Nat.log2_self_le (by omega))
    have hp := h.2 (by rw [Nat.one_mul]; exact (Nat.le_div_iff_mul_le hd).mp l)
    exact Nat.mul_pos hp hs
  · intro hn
    have h0 := evenQuotient_sandwich n _ 0 (Nat.mul_pos hs hd)
    have e := Nat.eq_zero_of_le_zero (h0.1 (by omega))
    simp [BinaryGrid.round,e]

def classifyGrid (b : BinaryGrid) (r : Nat) : RoundedClass :=
  if b.top < r then .nonfinite
  else if r = 0 then .zero
  else if r = 1 then .smallest
  else if r = b.top then .largest
  else .interior

def FixedValue.doubleUnits (x : FixedValue) :=
  binary64Grid.round (x.coefficient.natAbs * 2^1074) (10^x.scale)

section
set_option exponentiation.threshold 4096
set_option maxRecDepth 8192
set_option maxHeartbeats 800000

theorem double_classification (x : FixedValue) :
    roundingEnvelope x (classifyGrid binary64Grid x.doubleUnits) := by
  let n := x.coefficient.natAbs
  let d := 10^x.scale
  let r := x.doubleUnits
  let t : Nat := (2^53-1)*2^971
  have hd : 0 < d := Nat.pow_pos (by decide)
  have top : binary64Grid.top = t * 2^1074 := by decide +kernel
  have upper := grid_upper binary64Grid (n*2^1074) d hd
  have lower := grid_lower binary64Grid (n*2^1074) d hd
  rw [top, Nat.mul_right_comm t, Nat.mul_comm t d,
    Nat.mul_le_mul_right_iff (Nat.pow_pos (by decide) : 0 < 2^1074),
    Nat.mul_le_mul_right_iff (Nat.pow_pos (by decide) : 0 < 2^1074)] at upper
  have above : n ≤ d*t → r ≤ binary64Grid.top := by rw [top]; exact upper.1
  have below : d*t ≤ n → binary64Grid.top ≤ r := by rw [top]; exact upper.2
  have lo : n*2^1074 < d → r ≤ 1 := lower.1
  have hi : d ≤ n*2^1074 → 1 ≤ r := lower.2.1
  have z : n = 0 → r = 0 := fun h => lower.2.2 (by rw [h,Nat.zero_mul])
  have big : 1 < binary64Grid.top := by decide +kernel
  unfold classifyGrid
  change roundingEnvelope x (if binary64Grid.top < r then _ else _)
  split
  · change d*t < n ∧ n ≠ 0
    omega
  split
  · change n*2^1074 < d
    omega
  split
  · change n ≠ 0 ∧ n ≤ d*t
    omega
  split
  · change d ≤ n*2^1074
    omega
  · change d ≤ n*2^1074 ∧ n ≤ d*t
    omega

theorem rounded_double_endpoints (x : FixedValue) :
    doubleEndpointCheck x (classifyGrid binary64Grid x.doubleUnits) = inDoubleRange x :=
  double_endpoints x _ (double_classification x)
end

/-- IEEE interchange bits for a rounded magnitude, including the
overflow encoding. Normal values include an implicit leading one. -/
def BinaryGrid.encode (b : BinaryGrid) (negative : Bool) (units : Nat) : Nat :=
  let shift := units.log2 - b.fraction
  let sign := if negative then (b.lastShift+3) * 2^b.fraction else 0
  let mag := if b.top < units then (b.lastShift+2) * 2^b.fraction
             else shift * 2^b.fraction + units / 2^shift
  sign + mag

theorem subnormal_bits (b : BinaryGrid) (u : Nat) (hu : u ≤ b.top)
    (small : u < 2^b.fraction) : b.encode false u = u := by
  by_cases z : u = 0
  · simp [BinaryGrid.encode,z]
  have lt := (Nat.log2_lt z).mpr small
  simp [BinaryGrid.encode,Nat.sub_eq_zero_of_le (Nat.le_of_lt lt),Nat.not_lt.mpr hu]

/-- property.c first calls numeric_float8_no_overflow, then checks
the exact endpoints before any narrowing cast. The binary32 conversion
is applied to the rounded binary64 value, including halfway cases. -/
def assignBinary (x : FixedValue) (single : Bool) : Except String Nat :=
  let r := x.doubleUnits
  let neg := decide (x.coefficient < 0)
  if !doubleEndpointCheck x (classifyGrid binary64Grid r) then .error "22003"
  else if single then
    let r32 := binary32Grid.round r (2^925)
    if r > binary32Grid.top * 2^925 ∨ (r ≠ 0 ∧ r32 = 0) then .error "22003"
    else .ok (binary32Grid.encode neg r32)
  else .ok (binary64Grid.encode neg r)

theorem assignDouble_ok (x : FixedValue) (bits : Nat) :
    assignBinary x false = .ok bits ↔
      inDoubleRange x ∧ bits = binary64Grid.encode (decide (x.coefficient < 0)) x.doubleUnits := by
  unfold assignBinary
  dsimp only
  rw [rounded_double_endpoints]
  cases h : inDoubleRange x <;> simp [eq_comm]

/-- The zero/subnormal boundary is strict. The midpoint belongs to zero. -/
theorem grid_zero (b : BinaryGrid) (n d : Nat) (hd : 0 < d) :
    b.round n d = 0 ↔ 2*n ≤ d := by
  by_cases small : n < d
  · have e : b.step n d = 1 := by simp [BinaryGrid.step,Nat.div_eq_of_lt small]
    simp only [BinaryGrid.round,e,Nat.one_mul,Nat.mul_one,evenQuotient,
      Nat.div_eq_of_lt small,Nat.mod_eq_of_lt small,Nat.zero_mod,and_true]
    split <;> omega
  · have lo := (grid_lower b n d hd).2.1 (by omega)
    omega

theorem grid_ceiling (b : BinaryGrid) : b.top < 2^(b.fraction+1+b.lastShift) := by
  rw [Nat.pow_add]
  exact Nat.mul_lt_mul_of_pos_right (Nat.sub_lt (Nat.pow_pos (by decide)) (by decide))
    (Nat.pow_pos (by decide))

/-- Rounding may carry into the next binade. In that case the result
is exactly the power of two at the boundary, so the new spacing divides
the result as well. -/
theorem rounded_spacing (b : BinaryGrid) (n d : Nat) (hd : 0 < d)
    (finite : b.round n d ≤ b.top) :
    2^((b.round n d).log2 - b.fraction) ∣ b.round n d := by
  let k := min ((n / d).log2 - b.fraction) b.lastShift
  let r := b.round n d
  have pow : 0 < 2^k := Nat.pow_pos (by decide)
  have bound : r ≤ 2^(b.fraction+1+k) := by
    by_cases cap : k = b.lastShift
    · rw [cap]
      exact Nat.le_trans finite (Nat.le_of_lt (grid_ceiling b))
    have e : (n/d).log2 + 1 ≤ b.fraction+1+k := by unfold k at *; omega
    have h := Nat.lt_of_lt_of_le Nat.lt_log2_self (Nat.pow_le_pow_right (by decide : 0 < 2) e)
    have ha := Nat.le_of_lt (Nat.lt_mul_of_div_lt h hd)
    rw [Nat.pow_add,Nat.mul_assoc] at ha
    rw [Nat.pow_add]
    exact Nat.mul_le_mul_right _ ((evenQuotient_sandwich n _ _ (Nat.mul_pos pow hd)).1 ha)
  change 2^(r.log2 - b.fraction) ∣ r
  by_cases z : r = 0
  · rw [z]; exact Nat.dvd_zero _
  rcases Nat.eq_or_lt_of_le bound with eq | lt
  · rw [eq,Nat.log2_two_pow]
    exact Nat.pow_dvd_pow _ (Nat.sub_le _ _)
  · have l := (Nat.log2_lt z).mpr lt
    exact Nat.dvd_trans (Nat.pow_dvd_pow _ (show r.log2 - b.fraction ≤ k by omega))
      (grid_rounding b n d hd).1

/-- The fraction field and biased exponent reconstruct every finite
normal result, including a carry out of the subnormal interval. -/
theorem normal_bits (b : BinaryGrid) (n d : Nat) (hd : 0 < d) (neg : Bool)
    (normal : 2^b.fraction ≤ b.round n d) (finite : b.round n d ≤ b.top) :
    ∃ s f : Nat, s ≤ b.lastShift ∧ f < 2^b.fraction ∧
      b.round n d = (2^b.fraction + f) * 2^s ∧
      b.encode neg (b.round n d) =
        (if neg then (b.lastShift+3)*2^b.fraction else 0) + ((s+1)*2^b.fraction + f) := by
  let r := b.round n d
  let s := r.log2 - b.fraction
  have hp : 0 < 2^s := Nat.pow_pos (by decide)
  have nz : r ≠ 0 := Nat.ne_of_gt (Nat.lt_of_lt_of_le (Nat.pow_pos (by decide)) normal)
  have l := (Nat.le_log2 nz).mpr normal
  have u := (Nat.log2_lt nz).mpr (Nat.lt_of_le_of_lt finite (grid_ceiling b))
  have e : b.fraction + s = r.log2 := by unfold s; omega
  have lo : 2^b.fraction ≤ r / 2^s := by
    rw [Nat.le_div_iff_mul_le hp,← Nat.pow_add,e]
    exact Nat.log2_self_le nz
  have hi : r / 2^s < 2^(b.fraction+1) := by
    rw [Nat.div_lt_iff_lt_mul hp,← Nat.pow_add,show b.fraction+1+s = r.log2+1 by omega]
    exact Nat.lt_log2_self
  rw [Nat.pow_succ] at hi
  refine ⟨s, r/2^s - 2^b.fraction, by omega, by omega, ?_, ?_⟩
  · rw [Nat.add_sub_of_le lo]
    exact (Nat.div_mul_cancel (rounded_spacing b n d hd finite)).symm
  · simp only [BinaryGrid.encode,Nat.not_lt.mpr finite,↓reduceIte]
    congr 1
    change s * 2^b.fraction + r / 2^s = _
    rw [Nat.add_mul,Nat.one_mul]
    omega

set_option exponentiation.threshold 4096 in
/-- The binary32 guard in the C conversion is applied to the rounded
binary64 input. Express its exact thresholds in units of 2^(-1074). -/
theorem assignSingle_ok (x : FixedValue) (bits : Nat) :
    assignBinary x true = .ok bits ↔
      inDoubleRange x ∧ x.doubleUnits ≤ binary32Grid.top * 2^925 ∧
      (x.doubleUnits = 0 ∨ 2^925 < 2*x.doubleUnits) ∧
      bits = binary32Grid.encode (decide (x.coefficient < 0))
        (binary32Grid.round x.doubleUnits (2^925)) := by
  unfold assignBinary
  dsimp only
  rw [rounded_double_endpoints]
  have z := grid_zero binary32Grid x.doubleUnits (2^925) (Nat.pow_pos (by decide))
  cases h : inDoubleRange x
  · simp
  · simp only [Bool.not_true,Bool.false_eq_true,↓reduceIte,true_and,z]
    split
    · rename_i fail
      rcases fail with hi | ⟨nz,lo⟩
      · simp [Nat.not_le.mpr hi]
      · simp [nz,Nat.not_lt.mpr lo]
    · rename_i pass
      have upper := Nat.le_of_not_gt (fun h => pass (Or.inl h))
      have lower : x.doubleUnits = 0 ∨ 2^925 < 2*x.doubleUnits := by
        by_cases ez : x.doubleUnits = 0
        · exact Or.inl ez
        exact Or.inr (Nat.lt_of_not_ge (fun h => pass (Or.inr ⟨ez,h⟩)))
      simp [upper,lower]
      exact eq_comm

/-- Source values of a mixed constructor. Time data bypasses the
property frames and is converted from the selected tag after the scan. -/
inductive SiteValue where
  | missing
  | exact (x : FixedValue)
  | bits (single : Bool) (word : Nat)
  | clock (x : ClockValue)
  deriving DecidableEq, Repr

structure ValueSlot where
  index : Nat
  tag : Int
  value : SiteValue
  deriving DecidableEq, Repr

def parseBound (family kind lo hi : Int) : Option ExactBound := do
  guard ((family = 2 ∨ family = 4) ∧ 0 ≤ lo ∧ 0 < hi)
  let b ← match kind with
    | 1 | 2 => do
      guard (lo = 0)
      pure (ExactBound.binary (kind == 1) hi.toNat)
    | 3 | 5 => some (.decimal (kind == 3) hi.toNat lo.toNat)
    | _ => none
  guard b.valid
  return b

theorem component_bound (b : ExactBound) (ok : b.valid) :
    let c := b.component
    parseBound c.1 c.2.1 c.2.2.1 c.2.2.2 = some b := by
  cases b with
  | binary signed bits =>
    cases signed <;> simp [ExactBound.valid] at ok <;>
      simp [ExactBound.component,parseBound,guard,ExactBound.valid,ok]
  | decimal signed p s =>
    cases signed <;> simp [ExactBound.valid] at ok <;>
      simp [ExactBound.component,parseBound,guard,ExactBound.valid,ok]

def convertComponent (x : FixedValue) (c : Int × Int × Int × Int) :
    Option (Except String SiteValue) := do
  let (family,kind,lo,hi) := c
  if family = 8 then
    guard (kind = 0 ∨ (kind = 6 ∧ lo = 0 ∧ hi = 32))
    return (assignBinary x (kind == 6)).map (SiteValue.bits (kind == 6))
  if family = 4 ∧ kind = 0 then return .ok (.exact x)
  let b ← parseBound family kind lo hi
  return (exactAssignment x b).map SiteValue.exact

theorem exact_component (x : FixedValue) (b : ExactBound) (ok : b.valid) :
    convertComponent x b.component = some ((exactAssignment x b).map SiteValue.exact) := by
  have h := component_bound b ok
  cases b with
  | binary signed bits =>
    cases signed <;> simp [ExactBound.component,convertComponent] at h ⊢ <;> simp [h]
  | decimal signed p s =>
    cases signed <;> simp [ExactBound.component,convertComponent] at h ⊢ <;> simp [h]

def valueLeaf (values : List SiteValue) (i : Nat) (tag : Int) (status : Nat)
    (c : Option (Int × Int × Int × Int)) : Option (AssignPlan ValueSlot) := do
  let v ← values[i]?
  let slot : ValueSlot := ⟨i,tag,.missing⟩
  match status with
  | 1 => return .write slot (some "22004")
  | 2 => return .write slot (some "22G0W")
  | 3 => return .write slot (some "22G03")
  | 0 =>
    match v,c with
    | .exact x,some component =>
      match ← convertComponent x component with
      | .ok y => return .write {slot with value := y}
      | .error e => return .write slot (some e)
    | .missing,_ | .clock _,none => return .write slot
    | _,_ => none
  | _ => none

def ValueSlot.layout (x : ValueSlot) : WireSlot := ⟨x.index,x.tag,none⟩

def compileValues (values : List SiteValue) (xs : List WireBranch) :
    Option (AssignPlan ValueSlot) := do
  let p ← assignAlternatives (← xs.mapM (mapWireBranch (valueLeaf values)))
  let layout := p.eraseSlots ValueSlot.layout
  guard (slotLayout layout 0 && layout.width == values.length)
  return p

def finishSlot (values : List SiteValue) (session : Int) (slot : ValueSlot) :
    Except String ValueSlot := do
  match values[slot.index]? with
  | some (.clock x) =>
    let y ← x.assign session slot.tag
    return {slot with value := .clock y}
  | _ => return slot

theorem finish_clock {values : List SiteValue} {session i tag x y}
    (source : values[i]? = some (.clock x))
    (ok : finishSlot values session ⟨i,tag,.missing⟩ = .ok y) :
    ∃ z, y = ⟨i,tag,.clock z⟩ ∧ z.tag = tag ∧ z.day.isSome = x.day.isSome := by
  unfold finishSlot at ok
  rw [source] at ok
  dsimp only at ok
  cases hx : x.assign session tag with
  | error e => rw [hx] at ok; cases ok
  | ok z =>
    rw [hx] at ok
    cases ok
    exact ⟨z,rfl,assigned_clock_tag _ _ _ _ hx⟩

def finishValues (values : List SiteValue) (session : Int)
    (out : Except String (List ValueSlot)) :=
  out.bind fun slots => slots.mapM (finishSlot values session)

def executeValues (values : List SiteValue) (session : Int) (words : List Int)
    (initial : List ValueSlot) : Option (Except String (List ValueSlot)) := do
  let xs ← decodeAssignment values.length words
  let p ← compileValues values xs
  return finishValues values session (observedScan (p.scan true initial))

theorem converted_execution {values xs p} (nonempty : xs ≠ [])
    (ok : ∀ x ∈ xs, WireOK values.length x)
    (compiled : compileValues values xs = some p) (session : Int) (initial : List ValueSlot) :
    executeValues values session (siteWords xs) initial = some (finishValues values session p.result) := by
  have h := decoded_iff.mpr ⟨rfl,nonempty,ok⟩
  simp [executeValues,h,compiled,AssignPlan.scan_result]

theorem converted_layout {values xs p out} (compiled : compileValues values xs = some p)
    (ok : p.result = .ok out) : out.map ValueSlot.index = List.range values.length := by
  simp [compileValues,guard,Option.bind_eq_some_iff] at compiled
  obtain ⟨_,_,_,layout,width⟩ := compiled
  have h := erase_slots_result p ValueSlot.layout
  rw [ok] at h
  change (p.eraseSlots ValueSlot.layout).result = Except.ok (out.map ValueSlot.layout) at h
  have indices := slotLayout_result layout h
  rw [width,← List.range_eq_range'] at indices
  simpa [slotResult,Function.comp_def,ValueSlot.layout] using indices

theorem run_component {x c result} (converted : convertComponent x c = some result)
    (tag session : Int) (initial : List ValueSlot) :
    executeValues [.exact x] session (siteWords [.leaf 0 tag 0 (some c)]) initial =
      some (result.map fun y => [ValueSlot.mk 0 tag y]) := by
  let branch := WireBranch.leaf 0 tag 0 (some c)
  have decoded : decodeAssignment 1 (siteWords [branch]) = some [branch] :=
    decoded_iff.mpr ⟨rfl,by simp,by
      intro b hb
      obtain rfl : b = branch := by simpa using hb
      exact WireOK.leaf (by decide) (by decide)⟩
  change executeValues [.exact x] session (siteWords [branch]) initial = _
  simp only [executeValues,List.length_cons,List.length_nil,decoded,AssignPlan.scan_result]
  cases result <;> simp [compileValues,branch,mapWireBranch,assignAlternatives,valueLeaf,converted,
    List.mapM_cons,List.mapM_nil,AssignPlan.eraseSlots,slotLayout,ValueSlot.layout,AssignPlan.width,
    guard,AssignPlan.result] <;> rfl

theorem run_exact (x : FixedValue) (b : ExactBound) (ok : b.valid)
    (session : Int) (initial : List ValueSlot) :
    executeValues [.exact x] session (siteWords [.leaf 0 4 0 (some b.component)]) initial =
      some ((exactAssignment x b).map fun y => [ValueSlot.mk 0 4 (.exact y)]) := by
  rw [run_component (exact_component x b ok)]
  cases exactAssignment x b <;> rfl

theorem run_double (x : FixedValue) (session : Int) (initial : List ValueSlot) :
    executeValues [.exact x] session (siteWords [.leaf 0 8 0 (some (8,0,0,0))]) initial =
      some ((assignBinary x false).map fun bits => [ValueSlot.mk 0 8 (.bits false bits)]) := by
  have h : convertComponent x (8,0,0,0) =
      some ((assignBinary x false).map (SiteValue.bits false)) := by rfl
  rw [run_component h]
  cases assignBinary x false <;> rfl

theorem run_single (x : FixedValue) (session : Int) (initial : List ValueSlot) :
    executeValues [.exact x] session (siteWords [.leaf 0 8 0 (some (8,6,0,32))]) initial =
      some ((assignBinary x true).map fun bits => [ValueSlot.mk 0 8 (.bits true bits)]) := by
  have h : convertComponent x (8,6,0,32) =
      some ((assignBinary x true).map (SiteValue.bits true)) := by rfl
  rw [run_component h]
  cases assignBinary x true <;> rfl

theorem run_clock (x : ClockValue) (tag session : Int) (initial : List ValueSlot) :
    executeValues [.clock x] session (siteWords [.leaf 0 tag 0 none]) initial =
      some ((x.assign session tag).map fun y => [ValueSlot.mk 0 tag (.clock y)]) := by
  have decoded : decodeAssignment 1 (siteWords [.leaf 0 tag 0 none]) = some [.leaf 0 tag 0 none] :=
    decoded_iff.mpr ⟨rfl,by simp,by simp; exact WireOK.leaf (by decide) (by decide)⟩
  simp [executeValues,decoded,compileValues,mapWireBranch,assignAlternatives,valueLeaf,
    List.mapM_cons,List.mapM_nil,AssignPlan.eraseSlots,slotLayout,ValueSlot.layout,AssignPlan.width,
    guard,AssignPlan.scan_result,AssignPlan.result]
  change ((finishSlot [.clock x] session ⟨0,tag,.missing⟩).bind fun v => Except.ok [v]) = _
  simp only [finishSlot,List.getElem?_cons_zero]
  cases x.assign session tag <;> rfl

/-- Exact success criteria for the floating-point programs read by
_assign_tree, with their resulting tag and interchange bits. -/
theorem double_words_ok (x : FixedValue) (session : Int) (initial : List ValueSlot) (bits : Nat) :
    executeValues [.exact x] session (siteWords [.leaf 0 8 0 (some (8,0,0,0))]) initial =
      some (.ok [⟨0,8,.bits false bits⟩]) ↔
      inDoubleRange x ∧ bits = binary64Grid.encode (decide (x.coefficient < 0)) x.doubleUnits := by
  rw [run_double, ← assignDouble_ok]
  cases assignBinary x false <;> simp [Except.map]

set_option exponentiation.threshold 4096 in
theorem single_words_ok (x : FixedValue) (session : Int) (initial : List ValueSlot) (bits : Nat) :
    executeValues [.exact x] session (siteWords [.leaf 0 8 0 (some (8,6,0,32))]) initial =
      some (.ok [⟨0,8,.bits true bits⟩]) ↔
      inDoubleRange x ∧ x.doubleUnits ≤ binary32Grid.top * 2^925 ∧
      (x.doubleUnits = 0 ∨ 2^925 < 2*x.doubleUnits) ∧
      bits = binary32Grid.encode (decide (x.coefficient < 0))
        (binary32Grid.round x.doubleUnits (2^925)) := by
  rw [run_single, ← assignSingle_ok]
  cases assignBinary x true <;> simp [Except.map]

/-- Widen a rounded binary32 value into the binary64 property frame.
The two unit scales differ by 1074 - 149 binary places. -/
def FixedValue.singleFrame (x : FixedValue) : Nat :=
  let units := binary32Grid.round x.doubleUnits (2^925)
  binary64Grid.encode (decide (x.coefficient < 0)) (units * 2^925)

section
set_option exponentiation.threshold 4096
set_option maxRecDepth 8192
set_option maxHeartbeats 800000

/-- Including subnormal binary32 results, the binary64 frame can represent
the rounded value without any further rounding or overflow. -/
theorem single_widen_exact (n : Nat) (ok : n ≤ binary32Grid.top * 2^925) :
    let r := binary32Grid.round n (2^925)
    let w := r * 2^925
    w ≤ binary64Grid.top ∧ binary64Grid.round w 1 = w := by
  let r := binary32Grid.round n (2^925)
  let w := r * 2^925
  have hd : 0 < 2^925 := Nat.pow_pos (by decide)
  have small : r ≤ binary32Grid.top := (grid_upper binary32Grid n _ hd).1 ok
  have top : binary32Grid.top * 2^925 ≤ binary64Grid.top := by decide +kernel
  refine ⟨Nat.le_trans (Nat.mul_le_mul_right _ small) top, ?_⟩
  change binary64Grid.round w 1 = w
  have divides : binary64Grid.step w 1 ∣ w := by
    by_cases z : w = 0
    · rw [z]; exact Nat.dvd_zero _
    have lt : w < 2^(r.log2 + 1 + 925) := by
      rw [Nat.pow_add]
      exact Nat.mul_lt_mul_of_pos_right Nat.lt_log2_self hd
    have l := (Nat.log2_lt z).mpr lt
    have dv : 2^(r.log2 - 23 + 925) ∣ w := by
      rw [Nat.pow_add]
      exact Nat.mul_dvd_mul (rounded_spacing binary32Grid n _ hd small) (Nat.dvd_refl _)
    apply Nat.dvd_trans _ dv
    apply Nat.pow_dvd_pow
    simp only [Nat.div_one,binary64Grid]
    omega
  obtain ⟨k,hk⟩ := divides
  have pos : 0 < binary64Grid.step w 1 := Nat.pow_pos (by decide)
  rw [Nat.mul_comm] at hk
  have h := evenQuotient_sandwich w _ k pos
  simp only [BinaryGrid.round,Nat.mul_one,Nat.le_antisymm (h.1 (Nat.le_of_eq hk)) (h.2 (Nat.le_of_eq hk.symm))]
  exact hk.symm

theorem single_words_frame {x : FixedValue} {session : Int} {bits : Nat} {initial : List ValueSlot}
    (ok : executeValues [.exact x] session (siteWords [.leaf 0 8 0 (some (8,6,0,32))]) initial =
      some (.ok [⟨0,8,.bits true bits⟩])) :
    let r := binary32Grid.round x.doubleUnits (2^925)
    let neg := decide (x.coefficient < 0)
    bits = binary32Grid.encode neg r ∧
    x.singleFrame = binary64Grid.encode neg (binary64Grid.round (r * 2^925) 1) := by
  have success := (single_words_ok x session initial bits).mp ok
  have widened := single_widen_exact _ success.2.1
  dsimp only [FixedValue.singleFrame]
  rw [widened.2]
  exact ⟨success.2.2.2,rfl⟩

end

/-- Selection of a temporal tag must not move its field or change
the chosen tag when the actual clock value is populated afterwards. -/
theorem finish_slot_position {values session slot result}
    (ok : finishSlot values session slot = .ok result) :
    result.index = slot.index ∧ result.tag = slot.tag := by
  unfold finishSlot at ok
  split at ok
  · rename_i x _
    cases h : x.assign session slot.tag <;> rw [h] at ok <;> cases ok <;> exact ⟨rfl,rfl⟩
  · cases ok; exact ⟨rfl,rfl⟩

theorem finish_positions {values session} {slots results : List ValueSlot}
    (ok : slots.mapM (finishSlot values session) = (Except.ok results : Except String _)) :
    results.map ValueSlot.index = slots.map ValueSlot.index ∧
    results.map ValueSlot.tag = slots.map ValueSlot.tag := by
  induction slots generalizing results with
  | nil =>
    rw [List.mapM_nil] at ok
    cases ok
    exact ⟨rfl,rfl⟩
  | cons slot slots ih =>
    rw [List.mapM_cons] at ok
    cases h : finishSlot values session slot with
    | error e => rw [h] at ok; contradiction
    | ok y =>
      rw [h] at ok
      cases rest : slots.mapM (finishSlot values session) with
      | error e => rw [rest] at ok; contradiction
      | ok ys =>
        rw [rest] at ok
        cases ok
        have eq := finish_slot_position h
        have tail := ih rest
        simp only [List.map_cons,eq.1,eq.2,tail.1,tail.2,and_self]

theorem executeValues_layout {values session words initial results}
    (ok : executeValues values session words initial = some (.ok results)) :
    results.map ValueSlot.index = List.range values.length := by
  unfold executeValues at ok
  cases dec : decodeAssignment values.length words with
  | none => rw [dec] at ok; contradiction
  | some xs =>
    rw [dec] at ok
    cases comp : compileValues values xs with
    | none => simp [comp] at ok
    | some p =>
      simp [comp,AssignPlan.scan_result] at ok
      unfold finishValues at ok
      cases raw : p.result with
      | error e => rw [raw] at ok; contradiction
      | ok slots =>
        rw [raw] at ok
        exact (finish_positions (slots := slots) (values := values) (session := session) ok).1.trans (converted_layout comp raw)

theorem clock_assignment_valid {x y : ClockValue} {session tag : Int}
    (valid : x.valid) (zone : -840 ≤ session ∧ session ≤ 840)
    (ok : x.assign session tag = .ok y) : y.valid := by
  unfold ClockValue.assign at ok
  split at ok
  · cases ok; exact valid
  split at ok
  · cases ok; exact clock_valid x valid _ session zone _ _
  split at ok
  · cases ok; exact clock_valid x valid _ session zone _ _
  contradiction

/-- The alternatives in a mixed temporal/numeric constructor can belong
to the record as a whole, or only to its second field. -/
def clockNumberProgram (field : Bool) (tag next : Int) (c d : Int × Int × Int × Int) : List WireBranch :=
  let time := WireBranch.leaf 0 tag 0 none
  let other := WireBranch.leaf 0 next 0 none
  let fixed := WireBranch.leaf 1 4 0 (some c)
  let double := WireBranch.leaf 1 8 0 (some d)
  if field then [.group 0 [[time],[fixed,double]]]
  else [.group 0 [[time],[fixed]],.group 0 [[other],[double]]]

set_option maxRecDepth 8192 in
set_option maxHeartbeats 1000000 in
/-- After an exact numeric conversion fails, a successful binary64 retry
replaces the temporal tag only when retrying the whole record. -/
theorem retry_clock_number (field : Bool) (tag next : Int) (c d : Int × Int × Int × Int)
    (x : FixedValue) (t : ClockValue) (bits : Nat) (session : Int) (initial : List ValueSlot)
    (exactFailed : convertComponent x c = some (.error "22003"))
    (doubleOK : convertComponent x d = some (.ok (.bits false bits))) :
    let chosen := if field then tag else next
    executeValues [.clock t, .exact x] session (siteWords (clockNumberProgram field tag next c d)) initial =
      some ((t.assign session chosen).map fun y =>
        [ValueSlot.mk 0 chosen (.clock y), ValueSlot.mk 1 8 (.bits false bits)]) := by
  have decoded : decodeAssignment 2 (siteWords (clockNumberProgram field tag next c d)) =
      some (clockNumberProgram field tag next c d) := by
    apply decoded_iff.mpr
    refine ⟨rfl,by cases field <;> simp [clockNumberProgram],?_⟩
    cases field <;> simp [clockNumberProgram] <;>
      repeat' first | constructor | simp
  simp only [executeValues,List.length_cons,List.length_nil,decoded,AssignPlan.scan_result]
  cases field <;> simp [clockNumberProgram,compileValues,mapWireBranch,assignAlternatives,
    assignSeries,valueLeaf,List.mapM_cons,List.mapM_nil,AssignPlan.eraseSlots,slotLayout,
    ValueSlot.layout,AssignPlan.width,guard,AssignPlan.result,exactFailed,doubleOK,Except.map]
  · change ((finishSlot [.clock t,.exact x] session ⟨0,next,.missing⟩).bind fun v =>
        Except.ok [v,⟨1,8,.bits false bits⟩]) = _
    simp only [finishSlot,List.getElem?_cons_zero]
    cases t.assign session next <;> rfl
  · change ((finishSlot [.clock t,.exact x] session ⟨0,tag,.missing⟩).bind fun v =>
        Except.ok [v,⟨1,8,.bits false bits⟩]) = _
    simp only [finishSlot,List.getElem?_cons_zero]
    cases t.assign session tag <;> rfl

/-- Specialization to the components generated for bounded exact numbers
with binary64 fallback. The session and initial slots remain arbitrary. -/
theorem retry_exact_clock (field : Bool) (tag next : Int) (b : ExactBound)
    (x : FixedValue) (t : ClockValue) (bits : Nat) (session : Int) (initial : List ValueSlot)
    (valid : b.valid) (fail : exactAssignment x b = .error "22003")
    (success : assignBinary x false = .ok bits) :
    let chosen := if field then tag else next
    let program := clockNumberProgram field tag next b.component (8,0,0,0)
    executeValues [.clock t, .exact x] session (siteWords program) initial =
      some ((t.assign session chosen).map fun y =>
        [ValueSlot.mk 0 chosen (.clock y), ValueSlot.mk 1 8 (.bits false bits)]) := by
  apply retry_clock_number
  · rw [exact_component x b valid,fail]
    rfl
  · change some ((assignBinary x false).map (SiteValue.bits false)) = _
    rw [success]
    rfl

end PggqlFormal
