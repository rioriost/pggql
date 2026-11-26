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
  deriving Repr, DecidableEq

/-- One caller-visible graph. Node IDs and edge IDs are unique in their respective lists. -/
structure Graph where
  nodes : List Node
  edges : List Edge
  deriving Repr

inductive Direction where
  | outgoing | incoming | either
  deriving Repr, DecidableEq

/-- MGQL `phiD` specialized to stored directed edges (`either` = `anyDirected`). -/
def Direction.connects (dir : Direction) (e : Edge) (left right : Id) : Bool :=
  let forward := e.src == left && e.dst == right
  let reverse := e.src == right && e.dst == left
  match dir with
  | .outgoing => forward
  | .incoming => reverse
  | .either => forward || reverse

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
  deriving Repr, DecidableEq

/-- Evaluate an already-specified scalar operation over one flat group, with fixed context. -/
def mapGroup (context : γ) (eval : γ → α → β) (members : List α) : List β :=
  members.map (eval context)

theorem getElem?_mapGroup (context : γ) (eval : γ → α → β) (members : List α) (i : Nat) :
    (mapGroup context eval members)[i]? = members[i]?.map (eval context) := by
  simp [mapGroup]

abbrev Binding := List (String × Value)

def Binding.bind (b : Binding) (name : String) (value : Value) : Option Binding :=
  match b.lookup name with
  | none => some (b ++ [(name, value)])
  | some old => if old = value then some b else none

def Binding.bindOptional (b : Binding) (name : Option String) (value : Value) : Option Binding :=
  match name with
  | none => some b
  | some x => b.bind x value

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

/-- Exact-length frontier, using the zero and successor cases of MGQL bounded repetition. -/
def repeatHops (g : Graph) (atom : EdgeAtom) (p : Path) : Nat → List Path
  | 0 => [p]
  | k + 1 => (repeatHops g atom p k).flatMap (oneHop g atom)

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
    (repeatHops g term.atom m.path k).flatMap fun path =>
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

/-- MGQL `bindingTableJoin` adapted to carry the selected paths. A cross-path edge
conflict discards the combination; it does not rerun an individual selector. -/
def joinMatches (left : List ClauseMatch) (right : List Match)
    (differentEdges : Bool) : List ClauseMatch :=
  left.flatMap fun l =>
    right.filterMap fun r => do
      let paths := l.paths ++ [r.path]
      if differentEdges && !(decide (paths.flatMap Path.edges).Nodup) then none else
      let binding ← r.binding.foldlM (fun b (name, value) => Binding.bind b name value) l.binding
      pure ⟨paths, binding⟩

/-- `none` rejects the §16.4 `DIFFERENT EDGES`/selector combination after prefix
normalization. Other syntax and binding rules are assumed checked. -/
def matchClause (g : Graph) (patterns : List Pattern) (differentEdges : Bool := false) :
    Option (List ClauseMatch) :=
  if differentEdges && patterns.length > 1 && patterns.any (·.selector.isSelective) then none
  else some (patterns.foldl
    (fun rows p => joinMatches rows (matchPattern g p differentEdges) differentEdges) [⟨[], []⟩])

/-! Relational characterization of the bounded traversal, independent of list order. -/

inductive Reaches (g : Graph) (atom : EdgeAtom) (p : Path) : Nat → Path → Prop where
  | zero : Reaches g atom p 0 p
  | step {k : Nat} {q : Path} {e : Edge} {v : Node} :
      Reaches g atom p k q → e ∈ g.edges → v ∈ g.nodes → atom.matches e q.finish v.id = true →
      Reaches g atom p (k + 1) (q.push e v)

theorem mem_oneHop_iff {g : Graph} {atom : EdgeAtom} {p q : Path} :
    q ∈ oneHop g atom p ↔ ∃ e ∈ g.edges, ∃ v ∈ g.nodes,
      atom.matches e p.finish v.id = true ∧ p.push e v = q := by
  simp [oneHop]

theorem mem_repeatHops_iff {g : Graph} {atom : EdgeAtom} {p q : Path} {k : Nat} :
    q ∈ repeatHops g atom p k ↔ Reaches g atom p k q := by
  induction k generalizing q with
  | zero =>
    constructor
    · intro h
      have eq : q = p := by simpa [repeatHops] using h
      subst q
      exact .zero
    · intro h
      cases h
      simp [repeatHops]
  | succ k ih =>
    constructor
    · intro h
      obtain ⟨mid, hm, hq⟩ := List.mem_flatMap.mp h
      obtain ⟨e, he, v, hv, ha, rfl⟩ := mem_oneHop_iff.mp hq
      exact .step (ih.mp hm) he hv ha
    · intro h
      cases h with
      | step hm he hv ha =>
        exact List.mem_flatMap.mpr ⟨_, ih.mpr hm, mem_oneHop_iff.mpr ⟨_, he, _, hv, ha, rfl⟩⟩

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
