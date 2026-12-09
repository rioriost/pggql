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

def Selector.select (selector : Selector) (candidates : List Match) : List Match :=
  match selector with
  | .all => candidates
  | .allShortest => PggqlFormal.allShortest candidates
  | .anyShortest => (PggqlFormal.allShortest candidates).eraseDupsBy (fun a b =>
      a.path.endpoints == b.path.endpoints)

/-- The distinct match key is the full path and bindings, not the projected row.
Binding order is fixed by the pattern, independent of how the hops split across terms. -/
def matchPattern (g : Graph) (pattern : Pattern) (differentEdges : Bool := false) : List Match :=
  let candidates := pattern.terms.foldl
    (fun rows term => rows.flatMap (matchTerm g term)) (seedMatches g pattern.start)
  let eligible := candidates.filter fun m =>
    pattern.mode.admits m.path && (!differentEdges || Mode.trail.admits m.path)
  pattern.selector.select (eligible.eraseDupsBy (fun a b => decide (a = b)))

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

/-- Lexicographic Unicode scalar order, choosing UCS_BASIC and no padding (§19.3, §22.16). -/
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

/-- Leading `OPTIONAL MATCH` has one empty input binding (§14.4, §15.1).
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

end PggqlFormal
