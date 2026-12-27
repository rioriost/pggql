#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the §4.8.1 Lean child counts against the local XML and public ledger."""
from collections import Counter
import csv
import json
import os
import re
import shlex
import tempfile
import unicodedata
from pathlib import Path
import runpy
import subprocess
from xml.etree import ElementTree as ET

HERE = Path(__file__).resolve().parent
DATA = HERE.parent / "test/conformance"


def site_form(node):
    """Encode only tree structure. An external predicate has unknown arity."""
    if node.tag == "BNF":
        return ".child"
    if node.tag in ("terminalsymbol", "kw"):
        return ".terminal"
    if node.tag == "seeTheRules":
        return None
    if node.tag not in ("rhs", "group", "opt", "alt"):
        raise ValueError(f"unknown site operator {node.tag}")
    choice = node.find("alt") is not None
    terms = []
    for child in node:
        if child.tag == "repeat":
            if not terms or choice:
                raise ValueError("repetition without a preceding atom")
            terms[-1] = f"(.copies {terms[-1]})"
            continue
        part = site_form(child)
        if part is None:
            return None
        if choice and child.tag != "alt":
            raise ValueError("mixed sequence and alternatives")
        terms.append(part)
    if not terms:
        raise ValueError("empty site expression")
    # Balance long keyword choices to bound Lean's elaboration depth.
    op = "either" if choice else "followed"
    while len(terms) > 1:
        pairs = [f"(.{op} {a} {b})" for a, b in zip(terms[::2], terms[1::2])]
        terms = pairs + (terms[-1:] if len(terms) % 2 else [])
    return f"(.optional {terms[0]})" if node.tag == "opt" else terms[0]


def guards(grammar, rows):
    """Keep the ordinal correspondence. Never interpolate XML text into Lean."""
    for n, (definition, row) in enumerate(zip(grammar, rows, strict=True), 1):
        ordinal, expected = row
        if ordinal != str(n):
            raise ValueError(f"unexpected production number at {n}")
        form = site_form(definition.find("rhs"))
        if form is None:
            if expected != "opaque":
                raise ValueError(f"missing external predicate marker at {n}")
            continue
        counts = expected.split()
        if not counts or counts != sorted(set(counts)) or not set(counts) <= {"0", "1", "2"}:
            raise ValueError(f"invalid arities at {n}")
        yield f"#guard checkSite {form} [{','.join(counts)}] -- {n}"


def recursive_forms(grammar):
    """Retain ordinal references. Treat each externally constrained RHS as a hole."""
    names = {d.attrib["name"]: n for n, d in enumerate(grammar)}
    if len(names) != len(grammar):
        raise ValueError("duplicate production name")

    def read(node):
        if node.tag == "BNF":
            ref = names.get(node.attrib.get("name"))
            if ref is None:
                raise ValueError("unknown grammar reference")
            return "named", ref
        if node.tag in ("kw", "terminalsymbol"):
            # Only scientific notation and doubled delimiter witnesses need terminal spellings.
            code = node.text if node.tag == "terminalsymbol" and node.text in ("9", "E", "'", '"', "`") else ""
            return "literal", code
        if node.tag not in ("rhs", "group", "opt", "alt"):
            raise ValueError("unknown grammar node")
        choice = node.find("alt") is not None
        terms = []
        for child in node:
            if child.tag == "repeat":
                if choice or not terms or terms[-1][0] == "plus":
                    raise ValueError("repeat requires a single preceding atom")
                terms[-1] = ("plus", terms[-1])
            elif choice != (child.tag == "alt"):
                raise ValueError("mixed grammar operators")
            else:
                terms.append(read(child))
        if not terms:
            raise ValueError("empty grammar expression")
        op = "choice" if choice else "sequence"
        while len(terms) > 1:
            pairs = [(op, a, b) for a, b in zip(terms[::2], terms[1::2])]
            terms = pairs + (terms[-1:] if len(terms) % 2 else [])
        if node.tag in ("group", "opt"):
            return ("optional" if node.tag == "opt" else "group", terms[0])
        return terms[0]

    result = []
    for d in grammar:
        if any(ref.attrib.get("name") not in names for ref in d.iter("BNF")):
            raise ValueError("unknown grammar reference")
        if len(d) != 1 or d[0].tag != "rhs":
            raise ValueError("invalid grammar definition")
        result.append(None if d[0].find(".//seeTheRules") is not None else read(d[0]))
    return result


def certificates(forms, upper):
    """Supply one finite expansion per productive symbol. Lean checks every claim."""
    def plan(a):
        if a is None:
            return "0" if upper else None
        op = a[0]
        if op in ("literal", "optional"):
            return "0"
        x = traces[a[1]] if op == "named" else plan(a[1])
        if op == "choice":
            y = plan(a[2])
            if x is None or (y is not None and len(y) < len(x)):
                return None if y is None else "1" + y
        if op == "sequence":
            y = plan(a[2])
            return None if x is None or y is None else "0" + x + y
        return None if x is None else "0" + x

    traces = [None] * len(forms)
    while True:
        current = [plan(a) for a in forms]
        if current == traces:
            return current
        traces = current


def direct_counts(a, traces):
    if a[0] == "literal":
        return {0}
    if a[0] == "named":
        return {1} if traces[a[1]] is not None else set()
    left = direct_counts(a[1], traces)
    if a[0] == "optional":
        return left | {0}
    if a[0] == "group":
        return left
    if a[0] == "plus":
        return left | {2} if 1 in left else left
    right = direct_counts(a[2], traces)
    if a[0] == "choice":
        return left | right
    return {min(2, i + j) for i in left for j in right}


def checked_ordinals(grammar):
    """Pin only the external symbols used by the executable witnesses."""
    expected = {
        667: "unsigned decimal in scientific notation",
        668: "mantissa",
        669: "exponent",
        712: "identifier start",
        713: "identifier extend",
        766: "bracketed comment contents",
        767: "newline",
    }
    for i, name in expected.items():
        if i > len(grammar) or grammar[i - 1].attrib.get("name") != name:
            raise ValueError(f"unexpected lexical ordinal {i}")
    rhs = grammar[666].find("rhs")
    if ([p.tag for p in rhs] != ["BNF", "terminalsymbol", "BNF", "seeTheRules"]
            or rhs[0].attrib.get("name") != expected[668] or rhs[1].text != "E"
            or rhs[2].attrib.get("name") != expected[669]):
        raise ValueError("unexpected scientific notation structure")
    for i in (712, 713, 766, 767):
        if [p.tag for p in grammar[i - 1].find("rhs")] != ["seeTheRules"]:
            raise ValueError(f"unexpected lexical structure at {i}")


def profile_guards(grammar, forms, lo, hi):
    """The four external atoms and the scientific word are checked in Lean.
    The shape at 667 has been verified against the XML and uses the actual
    mantissa and exponent definitions, with the original lower grammar.
    """
    checked_ordinals(grammar)
    selected = (667, 712, 713, 766, 767)
    profile = [("literal",) if i in selected else a for i, a in enumerate(forms, 1)]
    plans = certificates(profile, False)
    if any((x is not None) != (a is not None) for a, x in zip(profile, plans, strict=True)):
        raise ValueError("external witnesses did not establish productivity")
    for i, a in enumerate(forms, 1):
        if a is not None and direct_counts(a, plans) != direct_counts(a, hi):
            raise ValueError(f"unsettled lexical arity at {i}")
    # Each sequence and named call takes one deterministic step.
    numeric = "000" + lo[667] + "00" + lo[668]
    chunks = []
    parts = []
    for i in range(0, len(forms), 32):
        parts.append("plans" + str(i))
        entries = ",".join("none" if x is None else f'tracePlan "{x}"'
                           for x in plans[i:i+32])
        chunks.append(f"def plans{i} : Array (Option (List Bool)) := #[{entries}]")
    return """
def scientific : Rhs Key String := .sequence (.sequence (.named 667) (.literal "E")) (.named 668)
def scientificPlan := "NUMERIC".toList.map (· == '1')
#guard leftEmit (grammarFloor source) scientificPlan [scientific] ==
       some ["9","E","9"]
def words (k : Key) := lexicalWitness (k.val + 1)
#guard (List.finRange SIZE).all fun k =>
  match words k with
  | none => true
  | some w => (source k).isNone && witnessShape (k.val + 1) w
PLAN_DEFS
def plans := PLAN_SUM
#guard plans.size == SIZE
def lowerProfile (k : Key) := plans[k.val]?.join
#guard boundaryCheck (withWitnesses source words) "" (List.finRange SIZE) lowerProfile upper

def profileExact (k : Key) : Bool :=
  let row := atKey k
  let lo := fun j => (lowerProfile j).isSome
  let hi := fun j => (upper j).isSome
  match row.shape with
  | none => lo k == (words k).isSome
  | some a =>
    lo k && counts (a.site lo) == row.greatest &&
      boundedUnary a lo hi == some (row.greatest == [1])
#guard (List.finRange SIZE).all profileExact
#guard ((List.finRange SIZE).filter fun k => (words k).isSome).length == 5
#guard ((List.finRange SIZE).filter fun k => (atKey k).greatest == [1]).length == 330
""".replace("PLAN_DEFS", "\n".join(chunks)).replace("PLAN_SUM", " ++ ".join(parts)).replace(
        "NUMERIC", numeric)


def recursive_guards(grammar, rows, *, lexical=False):
    """Send anonymous shapes, trace bits, counts and selected terminal codes."""
    forms = recursive_forms(grammar)
    lo = certificates(forms, False)
    hi = certificates(forms, True)
    evidence = []

    def render(a):
        if a[0] == "literal":
            return f'(.literal {json.dumps(a[1])})'
        if a[0] == "named":
            return f"(.named {a[1]})"
        return "(." + a[0] + " " + " ".join(map(render, a[1:])) + ")"

    def witness(x):
        return "none" if x is None else f'(tracePlan "{x}")'

    same = yes = no = 0
    for i, (a, row) in enumerate(zip(forms, rows, strict=True)):
        if row[0] != str(i + 1):
            raise ValueError("bad ledger ordinal")
        body, lower, upper, answer = "none", [], [], "none"
        if a is None:
            if row[1] != "opaque":
                raise ValueError("missing opaque ledger row")
        else:
            body = "some " + render(a)
            lower, upper = sorted(direct_counts(a, lo)), sorted(direct_counts(a, hi))
            if " ".join(map(str, upper)) != row[1]:
                raise ValueError(f"recursive arities disagree at {i+1}")
            same += lower == upper
            if lower == upper == [1]:
                answer = "some true"
                yes += 1
            elif 1 not in upper or any(n != 1 for n in lower):
                answer = "some false"
                no += 1
        evidence.append(f"⟨{body},{witness(lo[i])},{witness(hi[i])},{lower},{upper},{answer}⟩")

    counts = (len(forms)-lo.count(None), len(forms)-hi.count(None), same, yes, no)
    chunks = []
    parts = []
    for i in range(0, len(forms), 16):
        parts.append("chunk" + str(i))
        entries = ",\n".join(evidence[i:i+16])
        chunks.append(f"def chunk{i} : Array Entry := #[{entries}]")
    source = """
namespace RecursiveSites
abbrev Key := Fin SIZE
structure Entry where
  shape : Option (Rhs Key String)
  lower : Option (List Bool)
  upper : Option (List Bool)
  least : List Nat
  greatest : List Nat
  answer : Option Bool

def tracePlan (s : String) := some (s.toList.map (· == '1'))

CHUNKS
def entries := PARTS
#guard entries.size == SIZE

def atKey (k : Key) := entries[k.val]?.getD ⟨none,none,none,[],[],none⟩
def lower (k : Key) := (atKey k).lower
def upper (k : Key) := (atKey k).upper
def source (k : Key) := (atKey k).shape
#guard boundaryCheck source "" (List.finRange SIZE) lower upper

example : ∀ k : Key, k ∈ List.finRange SIZE := by simp

def counts (a : SiteForm) := [0,1,2].filter (a.arities.contains ·)
def matchesEntry (k : Key) : Bool :=
  let row := atKey k
  let lo := fun j => (lower j).isSome
  let hi := fun j => (upper j).isSome
  match row.shape with
  | none => row.answer.isNone && row.least.isEmpty && row.greatest.isEmpty
  | some a =>
    counts (a.site lo) == row.least && counts (a.site hi) == row.greatest &&
      boundedUnary a lo hi == row.answer
#guard (List.finRange SIZE).all matchesEntry
PROFILE
end RecursiveSites
"""
    profile = profile_guards(grammar, forms, lo, hi) if lexical else ""
    source = source.replace("PROFILE", profile)
    return (source.replace("SIZE", str(len(forms))).replace("CHUNKS", "\n".join(chunks))
            .replace("PARTS", " ++ ".join(parts))), counts


def annotation_guards(grammar, entries):
    """Check occurrence paths here. Send only anonymous shapes and slot bits to Lean."""
    children = {n: {atom.attrib["name"] for atom in d.find("rhs").iter("BNF")}
                for n, d in enumerate(grammar, 1)}
    for row in entries:
        path = list(map(int, row["path"].split("/")))
        for parent, child in zip(path, path[1:]):
            if grammar[child - 1].attrib["name"] not in children[parent]:
                raise ValueError(f"invalid site path at {parent}/{child}")
        if row["kind"] not in ("set", "case"):
            continue
        form = site_form(grammar[path[-1] - 1].find("rhs"))
        if form is None:
            raise ValueError(f"cannot check an opaque annotation at {path[-1]}")
        slots = row["slots"].split()
        bits = " ".join("true" if s in slots else "false" for s in ("ir", "it", "or", "ot", "result"))
        yield f"#guard checkAnnotation {form} {bits} -- {path[-1]}"


def mandatory_guards(grammar, candidates, entries):
    """Use the full grammar for the universal premise, then select the
    required outer productions. Test conditional actions for each group.
    No absence is inferred from a missing row of the overrides ledger.
    """
    names = {d.attrib["name"]: n for n, d in enumerate(grammar)}
    scope = {}
    for key, level, counts, kind in candidates:
        ordinal = int(key.split(":BNF")[1]) - 1
        if ordinal in scope or ordinal not in range(len(grammar)):
            raise ValueError("unexpected mandatory site ordinal")
        if (level == "required" and
                kind != ("opaque" if counts == "opaque" else "unary" if counts == "1" else "other")):
            raise ValueError("inconsistent mandatory site shape")
        scope[ordinal] = level, kind
    if len(scope) != len(grammar):
        raise ValueError("missing mandatory site ordinal")

    live = {i for i, d in enumerate(grammar) if d.find(".//seeTheRules") is None}
    live.update(i - 1 for i in (667, 712, 713, 766, 767))
    required = {i for i, (level, _) in scope.items() if level == "required"}
    guards = []
    unary = other = opaque = edges = optional = unresolved = 0
    positions = {}
    for i in sorted(required):
        rhs = grammar[i].find("rhs")
        kind = scope[i][1]
        if (kind == "opaque") != (rhs.find(".//seeTheRules") is not None):
            raise ValueError("inconsistent external production")
        if kind == "opaque":
            guards.append(f"#guard checkRequired {i} none [] []")
            opaque += 1
            continue
        unary += kind == "unary"
        other += kind == "other"
        refs = [names[node.attrib["name"]] for node in rhs.iter("BNF")]
        active = [j for j in refs if j in live]
        positions[i] = active
        edges += sum(j in required for j in active)
        optional += sum(j not in required for j in active)
        unresolved += len(refs) - len(active)
        answer = "true" if kind == "unary" else "false"
        guards.append(f"#guard checkRequired {i} (some {answer}) {refs} {active}")

    repeated = 0
    for row in entries:
        path = [int(n) - 1 for n in row["path"].split("/")]
        if any(i not in required for i in path):
            raise ValueError("not a required route")
        repeated += any(positions.get(a, []).count(b) > 1 for a, b in zip(path, path[1:]))
        if row["kind"] in ("set", "case"):
            slots = set(row["slots"].split())
            bits = " ".join("true" if name in slots else "false"
                            for name in ("ir", "it", "or", "ot", "result"))
            guards.append(f"#guard checkDeclaredRoute {path} {bits}")
        else:
            guards.append(f"#guard checkRoute source lowerLive ({path} : List Key)")

    code = """
namespace RecursiveSites

def lowerLive (k : Key) := (lowerProfile k).isSome
def upperLive (k : Key) := (upper k).isSome

-- Distinct synthetic descriptors keep wrong-direction copies observable.
def incoming (k : Key) : SiteTypes := ⟨some [(toString k.val,"R")],some []⟩
def outgoing (k : Key) : ExitTypes := ⟨⟨none,some [(toString k.val,"T")]⟩,some .integer⟩
def inputMasks : List SiteTypes :=
  [.unset,⟨some [],none⟩,⟨none,some []⟩,⟨some [],some []⟩]
def outputMasks : List ExitTypes :=
  inputMasks.flatMap fun i => [⟨i,none⟩,⟨i,some (.statement .empty)⟩]

def checkInput (parent : Key) (child : Key) : Bool :=
  let p := incoming parent
  lowerLive child &&
    decide (decideInput p .unreviewed = .unknown) &&
    decide (decideInput p .absent = .inheritGroup p) &&
    inputMasks.all fun i =>
      decide (decideInput p (.explicit i) = .specified i) &&
        (i.implicitInput || decide (p.fill i = i))

def checkOutput (computed expected : Option Bool) (child : ExitTypes) : Bool :=
  let result := match expected with
    | some true => SiteAction.inheritGroup child
    | some false => .noDefault
    | none => .unknown
  decide (decideOutput computed [child] .absent = result) &&
    decide (decideOutput computed [child] .unreviewed = .unknown) &&
    outputMasks.all fun o =>
      decide (decideOutput computed [child] (.explicit o) = .specified o) &&
        (o.implicitOutput true || decide (o.fill child (computed.getD false) = o))

-- A ledger row tested in isolation may establish an explicit group.
-- It never implies that the group on the other side is absent.
def checkDeclaredRoute (path : List Key) (ir it outR outT res : Bool) : Bool :=
  checkRoute source lowerLive path &&
  match path.getLast? with
  | none => false
  | some k =>
    let i : SiteTypes := ⟨if ir then some [] else none, if it then some [] else none⟩
    let o : ExitTypes :=
      ⟨⟨if outR then some [] else none, if outT then some [] else none⟩,
        if res then some .integer else none⟩
    let one := (source k).bind fun a => boundedUnary a lowerLive upperLive
    let incomingClaim := if ir || it then SiteClaim.explicit i else .unreviewed
    let outgoingClaim := if outR || outT || res then SiteClaim.explicit o else .unreviewed
    decide (decideInput (incoming k) incomingClaim =
      if i.implicitInput then .unknown else .specified i) &&
    decide (decideOutput one [outgoing k] outgoingClaim =
      if o.implicitOutput true then .unknown else .specified o)

def checkRequired (k : Key) (expected : Option Bool) (refs active : List Key) : Bool :=
  match source k with
  | none =>
    expected.isNone && refs.isEmpty && active.isEmpty && checkOutput none expected (outgoing k)
  | some a =>
    let one := boundedUnary a lowerLive upperLive
    lowerLive k && expected.isSome && one == expected &&
      a.references upperLive == refs && a.references lowerLive == active &&
      active.all (checkInput k) &&
      checkOutput one expected .unset &&
      checkOutput one expected (outgoing k) &&
      active.all fun j => checkOutput one expected (outgoing j)
"""
    return (code + "\n".join(guards) + "\nend RecursiveSites\n",
            (unary, other, opaque, edges, optional, unresolved, repeated))


def case_sources(query):
    """Keep the exact bodies of the list parser, compiler and evaluator."""
    enums, bodies = [], []
    for file, names in (("query.h", ("GqlScalarKind", "GqlBooleanOperand")),
                        ("truth_domain.h", ("GqlBooleanTruth",))):
        source = (query / file).read_text()
        for name in names:
            matches = re.findall(rf"^typedef enum {name}\n\{{[^{{}}]+\}} {name};$", source, re.M)
            if len(matches) != 1:
                raise ValueError(f"unexpected CASE enum {name}")
            enums.append(matches[0])
    for file, names in (("parse.c", ("parse_case_result", "expand_simple_case_condition", "parse_case")),
                        ("plan.c", ("finish_boolean_span", "compile_boolean_conditional",
                                    "compile_boolean_simple_case")),
                        ("property_program.h", ("read_boolean_end",)),
                        ("property.c", ("eval_boolean_conditional", "eval_boolean_simple_case"))):
        source = (query / file).read_text()
        for name in names:
            matches = re.findall(rf"^static [^;\n]+\n{name}\([^;{{}}]*?\n\{{\n.*?^\}}$",
                                 source, re.MULTILINE | re.DOTALL)
            if len(matches) != 1:
                raise ValueError(f"unexpected CASE function {name}")
            bodies.append(matches[0])
    return "\n".join(enums) + "\n", "\n".join(bodies) + "\n"


def compiled_case(query):
    enums, bodies = case_sources(query)
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "case_enums.h").write_text(enums)
        (work / "case_functions.h").write_text(bodies)
        exe = work / "choices"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work),
                        str(HERE / "case_chain.c"), "-o", str(exe)], check=True)
        return case_guard(subprocess.check_output([str(exe)], text=True))


def case_guard(data):
    if not re.fullmatch(r"(?:XX|[-NABE][NABFE]){1440}", data):
        raise ValueError("invalid CASE observation")
    return """
namespace CheckedCase
abbrev Arm := ChoiceArm Unit Char
def choices (v : Char) : List Arm :=
  [.bare,.expression () (.ok none),.expression () (.ok (some v)),.expression () (.error "leaf")]

def code : ChoiceValue Char → Char
  | .ok (some v) => v
  | .ok none => 'N'
  | .error _ => 'E'

def observe (x y : Option Bool) (a b : Arm) (fallback : Option Arm) : List Char :=
  if !caseAdmitted [a,b] fallback then ['X','X'] else
  let tests := [(x,a.outcome),(y,b.outcome)]
  let selected := ((selectPrefix tests).map code).getD '-'
  let result := searchedValue Except.ok (caseSyntax fallback).value.outcome tests
  [selected,code result]

def truths : List (Option Bool) := [some false,none,some true]
def observations := String.ofList (truths.flatMap fun x => truths.flatMap fun y =>
  (choices 'A').flatMap fun a => (choices 'B').flatMap fun b =>
    (none :: (choices 'F').map some).flatMap (observe x y a b))
#guard observations == "SEARCHED"
#guard observations == "SIMPLE"
end CheckedCase
""".replace("SEARCHED", data[:1440]).replace("SIMPLE", data[1440:])


def private_sources(query):
    """Inventory every private-name construction and retain the tested formats."""
    header = (query / "query.h").read_text()
    labels = (query.parent / "labels.h").read_text()
    parser = (query / "parse.c").read_text()
    plan = (query / "plan.c").read_text()
    ddl = (query / "ddl.c").read_text()

    def one(text, pattern):
        matches = re.findall(pattern, text, re.MULTILINE)
        if len(matches) != 1:
            raise ValueError(f"unexpected private name fragment {pattern}")
        return matches[0]

    definitions = [
        one(header, r'^#define GQL_PRIVATE_PREFIX "\\[0-7]{3}"$'),
        one(header, r"^static inline bool\ngql_visible_binding_name\(const char \*name\)\n\{[^{}]+\}$"),
        one(labels, r"^static inline bool\ngql_identifier_has_forbidden_chars\([^;{}]+\n\{\n[\s\S]+?^\}$"),
    ]
    if ddl.count("fresh graph type target") != 1 or ddl.count("Leave this private name unmaterialized") != 1:
        raise ValueError("review erased graph type generation site")
    implicit_inputs = (query / "implicit_call_inputs.h").read_text()
    if (parser.count("GQL_PRIVATE_PREFIX") != 3 or plan.count("GQL_PRIVATE_PREFIX") != 10
            or plan.count("gql_visible_binding_name(") != 10
            or implicit_inputs.count("gql_visible_binding_name(") != 1):
        raise ValueError("review private name sites")
    # These are local collision decisions, not proofs that the model's
    # program-wide exclusion lists or physical slot lifetimes are complete.
    for source, pattern in (
            (parser, r'if \(!binding_name_in_list\(bound, yielded_names\) &&\s*'
                     r'!binding_name_in_list\(bound, prior_names\)\)\s*\{\s*'
                     r'char\s+\*hidden = psprintf\(GQL_PRIVATE_PREFIX "yield_%d_%s"'),
            (parser, r'if \(binding->owner == NULL \|\| !binding_name_in_list\(binding->name, declared\) \|\|\s*'
                     r'binding_name_in_list\(binding->name, parser->pattern_let_names\)\)\s*continue;\s*'
                     r'hidden = psprintf\(GQL_PRIVATE_PREFIX "let_%d_%s"'),
            (parser, r'\.alias = GQL_PRIVATE_PREFIX "for_table",[^;]+;\s*'
                     r'producer->projections = list_make1\(field\)'),
            (plan, r'if \(gql_visible_binding_name\(field->name\)\)\s*'
                   r'fields = lappend\(fields, lfirst\(cell\)\);'),
            (plan, r'while \(gql_closed_field_type\(names, name\) \|\| '
                   r'gql_closed_field_type\(available, name\)\);'),
            (plan, r'if \(query->is_select && query->ambient_query\)\s*'
                   r'name = psprintf\(GQL_PRIVATE_PREFIX "select%d"'),
            (parser, r'if \(!name\)\s*\{[^{};]*predicate->owner_family = family;\s*'
                     r'predicate->owner_position = expression_position\(parser\);'),
            (plan, r'while \(gql_closed_field_type\(sites.sanitized, key\)\);\s*'
                   r'projected = lappend\(projected, gql_type_field\(pstrdup\(key\), '
                   r'gql_value_type\(predicate->owner_family, false\)\)\);'),
            (plan, r'fields = list_make1\(gql_type_field\(GQL_PRIVATE_PREFIX "exists"')):
        one(source, pattern)
    # The type trace and both aggregate projection branches generate
    # hidden aggregate keys. Compare their formats before sharing a probe.
    order_pattern = r'psprintf\((GQL_PRIVATE_PREFIX "[a-z_]+%d"), \+\+id\)'
    if re.findall(r'expr->alias = ' + order_pattern, plan) != [one(plan, r'name = ' + order_pattern)] * 2:
        raise ValueError("inconsistent hidden aggregate names")
    first = one(plan, r'psprintf\((GQL_PRIVATE_PREFIX "call_reference%d"), foreach_current_index\(cell\) \+ 1\)')
    captured = one(plan, r'psprintf\((GQL_PRIVATE_PREFIX "call_reference%d"), column\)')
    if first != captured:
        raise ValueError("inconsistent private reference names")
    definitions.append(f"#define CALL_REFERENCE_NAME {first}")
    # Limit each format to the expected conversions before compiling it.
    for tag, source, pattern in (
            ("FOR_TABLE", parser, r'\.alias = (GQL_PRIVATE_PREFIX "for_table"),'),
            ("YIELD", parser, r'psprintf\((GQL_PRIVATE_PREFIX "[a-z_]+%d_%s"), \+\+parser->nyield_hidden, bound\)'),
            ("LET", parser, r'psprintf\((GQL_PRIVATE_PREFIX "[a-z_]+%d_%s"), \+\+parser->nyield_hidden, binding->name\)'),
            ("SELECT", plan, r'psprintf\((GQL_PRIVATE_PREFIX "[a-z_]+%d"), list_length\(plan->order_inputs\)\)'),
            ("SHADOW", plan, r'psprintf\((GQL_PRIVATE_PREFIX "[a-z_]+%d"), foreach_current_index\(cell\)\)'),
            ("CALL", plan, r'psprintf\((GQL_PRIVATE_PREFIX "call_capture%d"), list_length\(capture->projections\) \+ 1\)'),
            ("EXTEND", plan, r'while \(select_output_alias\(query, name\)\)\s+name = psprintf\(("%s_+"), name\)'),
            ("OWNER", plan, r'snprintf\(key, sizeof\(key\), (GQL_PRIVATE_PREFIX "owner%d"), id\+\+\)'),
            ("ORDER", plan, r'name = ' + order_pattern),
            ("EXISTS", plan, r'gql_type_field\((GQL_PRIVATE_PREFIX "[a-z_]+"), gql_value_type\(GQL_TYPED_BOOL, false\)')):
        definitions.append(f"#define {tag}_NAME {one(source, pattern)}")
    inventory = [
        "leaf:FOR_TABLE",
        "anonymous:YIELD",
        "anonymous:LET",
        "orderKey:SELECT_ORDER",
        "operand:SELECT_SHADOW",
        "orderKey:PROJECTED_ORDER:2",
        "operand:CALL_CAPTURE",
        "operand:CALL_REFERENCE:2",
        "orderKey:TYPE_ORDER",
        "anonymous:OWNER",
        "witness:EXISTS",
        "graphType:ERASED_OPEN_GRAPH_TYPE",
    ]
    definitions.append(f"/* GENERATION_INVENTORY {','.join(inventory)} */")
    return "\n".join(definitions) + "\n"


def private_guard(ascii_codes, names, lengths):
    if (not re.fullmatch("[01]{514}", ascii_codes)
            or not re.fullmatch(r"(?:\x01[a-z_0-9]+,){100}", names)
            or not re.fullmatch(r"(?:[1-9][0-9]{0,2},)+", lengths)):
        raise ValueError("invalid private name observation")
    widths = [int(n) for n in lengths[:-1].split(",")]
    labels = [s[1:] for s in names[:-1].split(",")]
    return """
namespace CheckedStorage
def bit (b : Bool) : Char := if b then '1' else '0'
def sample (n : Nat) : List Char :=
  let c := Char.ofNat n
  let ascii := identifierScalar (fun _ => ⟨0,0,false⟩) 0 n
  [bit (visibleBindingName (some (String.singleton c))),bit (identifierChar (fun _ => .other) c),
    bit (ascii true),bit (ascii false)]
#guard String.ofList ([bit (visibleBindingName none),bit (visibleBindingName (some ""))] ++
  (List.range 128).flatMap sample) == "ASCII_CODES"
def keys (i : Nat) : List String :=
  let internal : List InternalKey :=
    (["exists","sort1","x_y"].flatMap fun k => [.yielded i k,.bound i k]) ++
    [.sort i 0,.sort (i-1) 0,.sort (i-1) 1,.sort (i-1) 2,.select (i-1),
      .capture i,.reference i,.owner i]
  internal.map InternalKey.render
#guard ([InternalKey.witness,.table].map InternalKey.render ++
    [1,2,9,10,127,512,8192].flatMap keys) ==
  ((LABELS : List String).map fun s => String.ofList (Char.ofNat 1 :: s.toList))
#guard (WIDTHS : List Nat).all (· < 63)
#guard ([InternalKey.table.role,InternalKey.yielded 1 "x"|>.role,
    InternalKey.bound 1 "x"|>.role,InternalKey.sort 1 0|>.role,
    InternalKey.select 1|>.role,InternalKey.capture 1|>.role,
    InternalKey.reference 1|>.role,InternalKey.owner 1|>.role,InternalKey.witness.role]).all
      (fun role => [InternalRole.leaf, .operand, .orderKey, .anonymous, .witness].contains role)
end CheckedStorage
""".replace("ASCII_CODES", ascii_codes).replace("LABELS", json.dumps(labels)).replace(
        "WIDTHS", str(widths))


def slot_sources(query):
    parts = []
    for file, result, name in (("parse.c", "void", "reserve_path_terms"),
                               ("plan.c", r"char \*", "next_order_column_name")):
        source = (query / file).read_text()
        matches = re.findall(rf"^static {result}\n{name}\([^;{{}}]*\)\n\{{\n.*?^\}}$",
                             source, re.MULTILINE | re.DOTALL)
        if len(matches) != 1:
            raise ValueError(f"review slot allocator {name}")
        parts.append(matches[0])
    return "\n".join(parts) + "\n"


def compiled_slots(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "slot_functions.h").write_text(slot_sources(query))
        exe = work / "slots"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work),
                        str(HERE / "slot_scopes.c"), "-o", str(exe)], check=True)
        orders, capacities = subprocess.check_output([str(exe)], text=True).splitlines()
    return slot_guard(orders, capacities)


def slot_guard(orders, capacities):
    if (not re.fullmatch(r"(?:[1-7],){3072}", orders)
            or not re.fullmatch(r"(?:[1-9][0-9]*,){192}", capacities)):
        raise ValueError("invalid slot allocator observations")
    return """
namespace CheckedSlotScopes
def blocked (mask : Nat) : List Nat :=
  (List.range 4).filterMap fun i => if mask / 2^i % 2 == 1 then some (i+1) else none
def orderCalls (excluded : List Nat) : Nat → Nat → List Nat
  | _,0 => []
  | after,n+1 =>
    match orderNameScan excluded after 5 with
    | none => []
    | some next => next :: orderCalls excluded next n
#guard ((List.range 16).flatMap fun left => (List.range 16).flatMap fun right =>
  (List.range 4).flatMap fun start => orderCalls (blocked left ++ blocked right) start 3) ==
  (ORDERS : List Nat)
def capacities (step : Nat) : Nat → Nat → List Nat
  | _,0 => []
  | current,n+1 =>
    let remaining := 64-n
    let next := if remaining*step ≤ current then current else max (remaining*step) (2*current)
    next :: capacities step next n
#guard ([1,4,7].flatMap fun step => capacities step 0 64) == (CAPACITIES : List Nat)
end CheckedSlotScopes
""".replace("ORDERS", str([int(n) for n in orders[:-1].split(",")])).replace(
        "CAPACITIES", str([int(n) for n in capacities[:-1].split(",")]))


def source_probe(query):
    """Extract the production inner loops and their numeric helpers."""
    parser = (query / "parse.c").read_text()
    numeric = (query / "numeric_lexeme.h").read_text()
    digit_width = (query / "number_digit_width.h").read_text()
    parts = []
    for source, name in ((numeric, "digit"), (numeric, "integer_digit"),
                         (digit_width, "number_digit_width"), (parser, "append_quoted_escape")):
        pattern = rf"^static (?:bool|int|void)\n{name}\([^;{{}}]+\n\{{\n[\s\S]+?^\}}$"
        matches = re.findall(pattern, source, re.MULTILINE)
        if len(matches) != 1:
            raise ValueError(f"unexpected definition of {name}")
        parts.append(matches[0])
    return "\n".join(parts) + "\n"


def source_guard(small, large, ascii_bits, case_codes):
    if (small != "0,55296,57344,65536," or large != "0,55296,57344,1114112,"
            or not re.fullmatch("[01]{256}", ascii_bits)
            or not re.fullmatch("(?:[0-9]{1,3},){128}", case_codes)):
        raise ValueError("unexpected Unicode escape bands or ASCII observations")
    letters = [int(n) for n in case_codes[:-1].split(",")]
    bands = [int(n) for n in large[:-1].split(",")]
    return """
namespace CheckedSource
example (u : Nat) : scalarRange u ↔ START ≤ u ∧ u < FIRST ∨ SECOND ≤ u ∧ u < LAST := by
  rw [escape_bands]
  simp
def bits (u : Nat) : List Char :=
  let category := fun _ : Char => if u < 32 ∨ u = 127 then IdentifierCategory.cc else .other
  [CheckedStorage.bit (decide (48 ≤ u ∧ u ≤ 57)),
   CheckedStorage.bit (rawQuoted category (Char.ofNat u))]
#guard String.ofList ((List.range 128).flatMap bits) == "ASCII_BITS"
#guard ((List.range 128).map fun u => (latinKeyword (Char.ofNat u)).toNat) == CASE_CODES
end CheckedSource
""".replace("START", str(bands[0])).replace("FIRST", str(bands[1])).replace(
        "SECOND", str(bands[2])).replace("LAST", str(bands[3])).replace(
        "ASCII_BITS", ascii_bits).replace("CASE_CODES", str(letters))


def terminal_guard(grammar):
    """Connect the fixed alternatives in the corrected XML to §21.4."""
    names = {d.attrib["name"]: i for i, d in enumerate(grammar, 1)}

    def atoms(i, stack=()):
        if i in stack or not 772 <= i <= 814:
            raise ValueError("unexpected character reference")
        rhs = grammar[i-1].find("rhs")
        if len(rhs) == 1 and rhs[0].tag == "seeTheRules" and i in (782, 814):
            return [-i]
        if 784 <= i <= 813:
            if len(rhs) != 1 or rhs[0].tag != "terminalsymbol":
                raise ValueError("unexpected special character definition")
            # XML renders ordinary space as NBSP. Its unicode attribute is 0020.
            u = int(rhs[0].attrib["unicode"], 16)
            if (i == 784 and u != 32) or (i != 784 and rhs[0].text != chr(u)):
                raise ValueError("incorrect special character scalar")
            return [u]
        values = []
        for alt in rhs:
            if alt.tag != "alt" or len(alt) != 1 or len(alt[0]):
                raise ValueError("unexpected character alternative")
            atom = alt[0]
            if atom.tag == "BNF":
                values.extend(atoms(names.get(atom.attrib.get("name"), 0), (*stack, i)))
            elif atom.tag == "terminalsymbol" and len(atom.text or "") == 1:
                values.append(ord(atom.text))
            else:
                raise ValueError("unexpected character atom")
        return values

    lower, upper, digits, special = [atoms(i) for i in (775, 776, 779, 783)]
    letters = lower + upper
    if (atoms(774) != letters or atoms(778) != digits + [-782]
            or atoms(773) != letters + digits + [-782] + special
            or atoms(772) != atoms(773) + [-814]
            or atoms(777) != digits + upper[:6] + lower[:6]):
        raise ValueError("unexpected terminal composition")
    return f"""
#guard ({lower} : List Nat) == (List.range 26).map (97 + ·)
#guard ({upper} : List Nat) == (List.range 26).map (65 + ·)
#guard ({digits} : List Nat) == (List.range 10).map (48 + ·)
#guard ({sorted(special)} : List Nat) == (List.range 128).filter gqlSpecial
#guard ({sorted(letters + digits + special)} : List Nat) ==
  (List.range 128).filter (languagePoint (fun _ => false))
"""


def temporal_probe(query):
    """Compile the same family flags, traversal and datetime dispatch as the planner."""
    header = (query / "query.h").read_text()
    defs = []
    for tag in ("DATE", "LOCAL_TIME", "ZONED_TIME", "LOCAL_DATETIME",
                "ZONED_DATETIME", "DAY_TIME", "YEAR_MONTH"):
        lines = re.findall(rf"^#define GQL_TYPED_{tag}[ \t]+\(1u << [0-9]+\)$", header, re.M)
        if len(lines) != 1:
            raise ValueError(f"unexpected temporal flag {tag}")
        defs.append(lines[0])
    for file, name in (("plan.c", "duration_family"), ("plan_domain.h", "datetime_arithmetic_type")):
        pat = rf"^static (?:inline Oid|uint32)\n{name}\([^;{{}}]+\n\{{\n[\s\S]+?^\}}$"
        hits = re.findall(pat, (query / file).read_text(), re.MULTILINE)
        if len(hits) != 1:
            raise ValueError(f"unexpected temporal function {name}")
        defs.append(hits[0])
    return "\n".join(defs) + "\n"


def temporal_guard(tags, ops, groups):
    if (not re.fullmatch(r"(?:[0-9]{1,10},){7}", tags)
            or not re.fullmatch(r"[-LZ]{512}", ops)
            or not re.fullmatch(r"(?:[0-9]{1,10},){256}", groups)):
        raise ValueError("invalid temporal trace")
    return """
namespace CheckedTemporal
def shapes : List TemporalShape :=
  [.date,.time false,.time true,.datetime false,.datetime true,.duration false,.duration true]
#guard shapes.map TemporalShape.code == TAGS
def inputs := shapes.map some ++ [none]
def results := [false,true].flatMap fun req =>
  ([.add,.sub,.mul,.div] : List DecimalOp).flatMap fun op =>
    inputs.flatMap fun a => inputs.map fun b =>
      match datetimeResult req op a b with
      | none => '-'
      | some false => 'L'
      | some true => 'Z'
#guard String.ofList results == "OPS"
def units : List DurationChoice := [.term [],.term [false],.term [true],.term [false,true]]
def paths := units.flatMap fun a => units.flatMap fun b => units.flatMap fun c =>
  let test := DurationChoice.cases b c
  let arms := DurationChoice.simple a test
  let drop := DurationChoice.nullif a arms
  [test,arms,drop,.coalesce drop b].map DurationChoice.code
#guard paths == GROUPS
end CheckedTemporal
""".replace("TAGS", str([int(t) for t in tags[:-1].split(",")])).replace(
        "OPS", ops).replace("GROUPS", str([int(g) for g in groups[:-1].split(",")]))


def path_probe(query):
    """Check SQL ordinals and extract the C projection and packing loops."""
    def one(text, pattern):
        hits = re.findall(pattern, text, re.M | re.S)
        if len(hits) != 1:
            raise ValueError("unexpected path projection source")
        return hits[0]

    ddl = (query.parent.parent / "sql/pg_gql--1.0.0.sql").read_text()
    for prefix in ("", "typed_"):
        signature = f"CREATE FUNCTION gql._path_elements(p_path gql.{prefix}path_value)"
        body = one(ddl, "^" + re.escape(signature) + r"(.*?)^\s*\);")
        expected = f"""
RETURNS gql.{prefix}path_element[] LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp RETURN ARRAY(
SELECT CASE WHEN step % 2 = 1
THEN ROW(((p_path).nodes)[step / 2 + 1], NULL)::gql.{prefix}path_element
ELSE ROW(NULL, ((p_path).edges)[step / 2])::gql.{prefix}path_element END
FROM pg_catalog.generate_series(1, pg_catalog.cardinality((p_path).nodes) +
pg_catalog.cardinality((p_path).edges)) AS s(step) ORDER BY step"""
        if body.split() != expected.split():
            raise ValueError("unexpected ELEMENTS indexing")
    if not re.search(r"CREATE FUNCTION gql\.graphid_out\(gql\.graphid\)\s+"
                     r"RETURNS pg_catalog\.cstring\s+AS 'int8out'", ddl):
        raise ValueError("review graph ID serialization")
    emit = one((query / "plan.c").read_text(), r"^static void\nemit_element_id\([^;{}]+?\n\{.*?^\}$")
    check = one((query.parent / "graphid.c").read_text(),
                r"^static bool\ngraphid_check\([^;{}]+?\n\{.*?^\}$")
    body = one((query / "execute.c").read_text(), r"^pg_gql_packed_path_ids\(.*?^\}$")
    loops = re.findall(r"^\tfor \(int i = 0; i < nslots; i\+\+\)\n\t\{.*?^\t\}$", body, re.M | re.S)
    if len(loops) != 2:
        raise ValueError("review packed path loops")
    return check + "\n" + emit + "\n", "\n".join(loops) + "\n"


def path_guard(ids, packed):
    if (not re.fullmatch(r"XXX(?:[0-9]{1,19},){5}", ids)
            or not re.fullmatch(r"(?:X|[ABC-]{3}){512}", packed)):
        raise ValueError("unexpected packed projection")
    values = ids[3:-1].split(",")
    return """
namespace CheckedPaths
#guard ([1,9,10,4294967296,9223372036854775807] : List Nat).map
  (fun i => elementId (some ⟨0,.node,i,0⟩)) == (IDS : List String).map some
def slots := List.range 4
def trace (mask : Nat) :=
  let row := (List.range 3).map fun i => if mask.testBit i then none else some (65+i)
  slots.flatMap fun a => slots.flatMap fun b => slots.flatMap fun c =>
    match packedSlots row [a,b,c] with
    | none => ['X']
    | some xs => xs.map fun n => Char.ofNat (n.getD 45)
#guard String.ofList ((List.range 8).flatMap trace) == "PACKED"
end CheckedPaths
""".replace("IDS", json.dumps(values)).replace("PACKED", packed)


def session_probe(query):
    """Retain complete RESET and offset branches, plus the scalar gate."""
    parser = (query / "parse.c").read_text()
    executor = (query / "execute.c").read_text()

    def take(text, pattern):
        matches = re.findall(pattern, text, re.M | re.S)
        if len(matches) != 1:
            raise ValueError("review session command source")
        return matches[0]

    offset = take(parser, r"^static char \*\nsession_offset\([^;{}]+\n\{.*?^\}$")
    all_reset = take(parser, r"^static void\nreset_session_characteristics\([^;{}]+\n\{.*?^\}$")
    command = take(parser, r"^static bool\nparse_one_session_command\([^;{}]+\n\{.*?^\}$")
    reset = take(command, r'^\tif \(keyword\(parser, "RESET"\)\)\n\t\{.*?^\t\}$')
    gate = take(executor, r"^static bool\nsession_assignable\([^;{}]+\n\{.*?^\}$")
    scalar = take(gate, r"^\t\treturn a.type == b.type[^;]+;")
    close = take(parser, r"^static const char \*\nparse_session_close\([^;{}]+\n\{.*?^\}$")
    for body, flag, at in ((command, "GS09", "session_start"), (command, "GS17", "session_start"),
                           (close, "GS18", "start")):
        if body.count(f'flag_feature(parser, "{flag}", {at});') != 1:
            raise ValueError(f"review {flag} at session command")
    return offset + "\n" + all_reset + """
static bool
reset_command(GqlParser *parser, GqlQuery *query)
{
    const char *session_start = parser->text;
""" + reset + """
    return false;
}

static bool
scalar_gate(ScalarTag a, ScalarTag b)
{
""" + scalar + "\n}\n"


def session_guard(ranges, gates, edits):
    if (not re.fullmatch(r"(?:[0-9]{1,3},){400}", ranges)
            or not re.fullmatch("[01]{16}", gates)
            or not re.fullmatch(r"(?:(?:GS[0-9]{2}){1,2}/[0-7][01],){11}", edits)):
        raise ValueError("invalid session observations")
    return """
namespace CheckedSession
def slots := [false,true].flatMap fun sign => (List.range 100).flatMap fun hour =>
  let span := sessionMinutes sign hour
  [span.1,span.2]
#guard slots == RANGES
def kinds : List SessionScalar := [.number,.text,.truth,.unknown]
#guard String.ofList (kinds.flatMap fun a => kinds.map fun b =>
    CheckedStorage.bit (a.accepts b)) == "GATES"
def forms : List SessionReset := [.everything,.everything,.everything,.schema,.graph,.graph,
  .zone,.parameters,.parameters,.parameter "x",.parameter "x"]
def trace (r : SessionReset) : String :=
  let s : AgentSession :=
    { principal := "p", graph := some ⟨1,none⟩,zone := ⟨true,0,30⟩,
      settings := [("x",none),("y",some 1)]}
  let after := r.apply (some ⟨2,none⟩) s
  let g := if after.graph == s.graph then 0 else if after.graph == some ⟨2,none⟩ then 1 else 8
  let p := if after.settings == s.settings then 0 else if after.settings.isEmpty then 2
    else if after.settings == [("y",some 1)] then 4 else 8
  let z := if after.zone == s.zone then "0" else if after.zone == ⟨false,0,0⟩ then "1" else "?"
  String.join r.features ++ "/" ++ toString (g+p) ++ z ++ ","
#guard String.join (forms.map trace) == "EDITS"
end CheckedSession
""".replace("RANGES", str([int(n) for n in ranges[:-1].split(",")])).replace(
        "GATES", gates).replace("EDITS", edits)


def exit_guard(codes):
    """Observe missing record/table/result separately, plus the declared empty case."""
    if not re.fullmatch(r"(?:[0-2][A-L]){4096}", codes):
        raise ValueError("invalid exit gap trace")
    return """
namespace CheckedExits
def output (n : Nat) : ExitTypes :=
  let t := match n / 4 with
    | 0 => none
    | 1 => some (ResultType.statement .empty)
    | 2 => some (.statement (.bindingTable []))
    | _ => some .integer -- represents any present, nonempty value type
  ⟨⟨if n.testBit 0 then some [] else none,if n.testBit 1 then some [] else none⟩,t⟩

def step (owner n : Nat) : DescriptorStep Nat :=
  ⟨(.unset,owner),(output (n%8),owner),n >= 8⟩

def observe (a b m : Nat) : List Char :=
  let o := (exitBarrier [step 1 a,step 2 b]).getD (output m,0)
  let g := o.1.gap
  [Char.ofNat (48 + o.2),Char.ofNat (65 + g.record.toNat + 2*g.table.toNat +
    4*g.result.toNat + 8*o.1.emptyResult.toNat)]

#guard String.ofList ((List.range 16).flatMap fun a =>
  (List.range 16).flatMap fun b => (List.range 16).flatMap (observe a b)) == "CODES"
end CheckedExits
""".replace("CODES", codes)


def gap_clauses(absent):
    """Read the same three declared omissions as the site-default ledger."""
    slots = ("or", "ot", "result")
    missing = [] if absent == "-" else absent.split()
    if absent != "-" and (not missing or absent != " ".join(k for k in slots if k in missing)):
        raise ValueError("invalid exit gaps")
    return [n + int(slot in missing) for n, slot in zip((5, 7, 9), slots)]


def exit_routes(grammar, rows):
    """Rows have already passed the direct-edge and explicit declaration checks."""
    code = """
def checkExitRoute (g : SiteForm) (o : ExitTypes) (ds : List Nat) :=
  inheritedClauses (decideOutput (some g.unary) [o] .absent) == some ds
"""
    for row in rows:
        if row["direction"] != "output":
            continue
        parent = int(row["outer"])
        form = site_form(grammar[parent - 1].find("rhs"))
        if form is None:
            raise ValueError("opaque output route")
        absent = row["absent"]
        clauses = gap_clauses(absent)
        missing = absent.split()
        r, t, v = ["none" if k in missing else "some " + typ
                   for k, typ in (("or", "[]"), ("ot", "[]"), ("result", ".integer"))]
        code += f"#guard checkExitRoute {form} ⟨⟨{r},{t}⟩,{v}⟩ {clauses}\n"
    return code


def compiled_walks(query):
    """Run the production inline functions and DISTINCT transition on synthetic payloads."""
    declarations = (query / "query.h").read_text()
    records = []
    for name in ("GqlWorkingTypes", "GqlStatementTypes", "GqlQuerySites", "GqlComparison",
                 "GqlMatchMode", "GqlPathMode"):
        kind = "enum" if name in ("GqlComparison", "GqlMatchMode", "GqlPathMode") else "struct"
        match = re.findall(rf"^typedef {kind} {name}\n\{{[^{{}}]+\}} {name};$",
                           declarations, re.MULTILINE)
        if len(match) != 1:
            raise ValueError(f"unexpected declaration of {name}")
        records.append(match[0])
    records.append(exists_projection(declarations, (query / "plan_domain.h").read_text()))
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "site_descriptors.h").write_text("\n".join(records) + "\n")
        transition = distinct_tail((query / "property.c").read_text())
        (work / "distinct_tail.h").write_text(transition)
        parser = (query / "parse.c").read_text()
        mode, order = syntax_parts(parser, declarations)
        (work / "return_alias.h").write_text(alias_branch(parser))
        (work / "match_syntax.h").write_text(mode)
        (work / "null_syntax.h").write_text(order)
        (work / "private_names.h").write_text(private_sources(query))
        (work / "source_probe.h").write_text(source_probe(query))
        (work / "temporal_probe.h").write_text(temporal_probe(query))
        element, packed = path_probe(query)
        (work / "element_probe.h").write_text(element)
        (work / "packed_probe.h").write_text(packed)
        (work / "session_probe.h").write_text(session_probe(query))
        exe = work / "compare"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(query),
                        str(HERE / "site_chain.c"), "-o", str(exe)], check=True)
        codes = subprocess.check_output([str(exe)], text=True)
    (walks, gaps, layouts, dispatch, domains, memory, equality, masks, cuts, sizes,
     modes, orders, flags, aliases, ascii_codes, names, lengths,
     small, large, bits, cases, tags, ops, groups, ids, packed,
     ranges, gates, edits) = codes.split("\n")
    return (descriptor_guard(walks) + exit_guard(gaps) + frame_guard(layouts, dispatch)
            + distinct_guard(domains, memory, equality) + exists_guard(masks, cuts, sizes)
            + substitution_guard(modes, orders, flags) + alias_guard(aliases)
            + private_guard(ascii_codes, names, lengths)
            + source_guard(small, large, bits, cases)
            + temporal_guard(tags, ops, groups)
            + path_guard(ids, packed)
            + session_guard(ranges, gates, edits))


def alias_branch(parser):
    pattern = (r'^\t+if \(keyword\(parser, "AS"\)\)\n\t+\{\n\t+next_token\(parser\);\n'
               r'(?:\t+/\*(?:(?!\*/).)*\*/\n)?\t+start\.start = parser->start;\n'
               r'\t+record_name_span\(parser, &expr->alias_span\);.*?(?=^\t+if \(expr->alias != NULL\))')
    branches = re.findall(pattern, parser, re.MULTILINE | re.DOTALL)
    if len(branches) != 1 or "find_let_binding" not in branches[0]:
        raise ValueError("unexpected RETURN alias branch")
    return branches[0]


def alias_guard(aliases):
    if not re.fullmatch("[-XKY]{20}", aliases):
        raise ValueError("invalid RETURN aliases")
    return """
namespace CheckedAlias
def inputs : List (Option String) := [some "X",some "K",none,none,none]
def aliases : List (Option String) := [none,some "X",some "K",some "Y"]
#guard String.join (inputs.flatMap fun name =>
  aliases.map fun given => (returnedName name given).getD "-") == "ALIASES"
end CheckedAlias
""".replace("ALIASES", aliases)


def syntax_parts(parser, declarations):
    """Extract the actual mode parser, local NULLS branch and edge predicate."""
    def single(text, pattern):
        found = re.findall(pattern, text, re.MULTILINE)
        if len(found) != 1:
            raise ValueError("unexpected default syntax fragment")
        return found[0]
    mode = single(parser, r"^static void\nparse_match_mode\(GqlParser \*parser, GqlQuery \*query\)"
                          r"\n\{[^{}]+\}$")
    order = single(parser, r'^\t+if \(keyword\(parser, "NULLS"\)\)\n\t+\{[^{}]+\}\n'
                           r'\t+else\n\t+key->nulls_first = [^;{}]+;(?=\n\t+page->order_by =)')
    edges = single(declarations, r"^static inline bool\ngql_path_requires_distinct_edges\("
                                 r"const GqlQuery \*query, const GqlPattern \*pattern\)\n\{[^{}]+\}$")
    return mode + "\n" + edges + "\n", order + "\n"


def substitution_guard(modes, orders, flags):
    if (not re.fullmatch(r"(?:[URD][-23][01]{5}){7}", modes)
            or not re.fullmatch(r"(?:[01][-3]){6}", orders) or not re.fullmatch("[01]{8}", flags)):
        raise ValueError("invalid syntax observations")
    return """
namespace CheckedDefaults
def bit (b : Bool) : Char := if b then '1' else '0'
def observeMode (d : Option Bool) : List Char :=
  let source := match (matchSyntax d).recover with
    | none => 'U' | some false => 'R' | some true => 'D'
  let flag := match matchFeatures d with
    | [] => '-' | ["G002"] => '2' | ["G003"] => '3' | _ => '?'
  source :: flag :: [.walk,.walk,.trail,.simple,.acyclic].map (bit ∘ requiresEdgeCheck d)
#guard String.ofList ([none,some false,some false,some true,some true,none,none].flatMap
    observeMode) == "MODES"

def observeOrder (d : Bool) (o : Option Bool) : List Char :=
  let parsed := placementSyntax ⟨d,o⟩
  let flag := match parsed.features (fun _ => ["GA03"]) with
    | [] => '-' | ["GA03"] => '3' | _ => '?'
  [bit parsed.value,flag]
#guard String.ofList ([false,true].flatMap fun d =>
  [none,some true,some false].flatMap (observeOrder d)) == "ORDERS"
#guard String.ofList ((List.range 8).map fun m =>
  bit (placementSyntax ⟨m.testBit 0, if m.testBit 1 then some (m.testBit 2) else none⟩).value) == "FLAGS"
end CheckedDefaults
""".replace("MODES", modes).replace("ORDERS", orders).replace("FLAGS", flags)


def exists_projection(declarations, plan):
    """Project just the fields read by the plan and parser fragments."""
    records = []
    for name, fields in (("GqlQuery", ("distinct", "has_scalar_where", "is_select", "quantified",
                                      "match_mode")),
                         ("GqlPattern", ("path_mode",)),
                         ("GqlQueryPlan", ("request_semantics",))):
        parts = declarations.split(f"\ntypedef struct {name}\n{{\n")
        if len(parts) != 2 or parts[1].count(f"\n}} {name};") != 1:
            raise ValueError(f"unexpected declaration of {name}")
        body = parts[1].split(f"\n}} {name};")[0]
        members = []
        for field in fields:
            ty = {"match_mode": "GqlMatchMode", "path_mode": "GqlPathMode"}.get(field, "bool")
            matches = re.findall(rf"^\s*({ty}\s+{field};)", body, re.MULTILINE)
            if len(matches) != 1:
                raise ValueError(f"unexpected declaration of {name}.{field}")
            members.append(matches[0])
        records.append(f"typedef struct {name} {{ {' '.join(members)} }} {name};")
    functions = re.findall(r"^static inline bool\ncomplete_distinct_match\("
                           r"const GqlQuery \*query, const GqlQueryPlan \*plan\)\n\{[^{}]+\}$",
                           plan, re.MULTILINE)
    if len(functions) != 1:
        raise ValueError("unexpected MATCH completion predicate")
    return "\n".join(records + functions)


def exists_guard(masks, cuts, sizes):
    """Compare exact thresholds and page lengths, including a zero limit."""
    def counters(data, n):
        if not re.fullmatch(r"(?:[0-9]{1,19},)+", data):
            raise ValueError("invalid EXISTS counters")
        values = [int(v) for v in data[:-1].split(",")]
        if len(values) != n or max(values) > 2**63 - 1:
            raise ValueError("invalid EXISTS counters")
        return values

    if not re.fullmatch("[01]{32}", masks):
        raise ValueError("invalid MATCH guards")
    thresholds = counters(cuts, 56)
    observed = counters(sizes, 392)
    chunks = [observed[i:i + 56] for i in range(0, 392, 56)]
    return """
namespace CheckedExists
def gate (m : Nat) : Char :=
  let c : MatchCompletion := ⟨m.testBit 0,m.testBit 1,m.testBit 2,m.testBit 3,m.testBit 4⟩
  if c.drain then '1' else '0'
#guard String.ofList ((List.range 32).map gate) == "MASKS"

def counts : List Nat := [0,1,2,127,2147483647,existsMax - 1,existsMax]
def windows : List ExistsWindow :=
  counts.flatMap fun n => (none :: counts.map some).map (ExistsWindow.mk n)
#guard windows.map ExistsWindow.threshold == CUTS
def sizes (n : Nat) : List Nat :=
  windows.map fun w => min (w.limit.getD n) (n - w.offset)
#guard counts.map sizes == SIZES
end CheckedExists
""".replace("MASKS", masks).replace("CUTS", str(thresholds)).replace("SIZES", str(chunks))


def distinct_tail(source):
    """Compile the final branch unchanged, after the input has been tagged."""
    heads = source.split("\npg_gql_distinct_scalar_domain_trans(PG_FUNCTION_ARGS)\n{\n")
    if len(heads) == 2:
        body, close, _ = heads[1].partition("\n}\n")
        _, after, tail = body.rpartition("\n\t\tPG_FREE_IF_COPY(input, 1);\n\t}\n")
        if close and after and re.fullmatch(
                r"\tif \(!gql_distinct_domains_compatible\(previous, current\)\)\n"
                r"\s*ereport\(ERROR,\s*\(errcode\(GQL_STATUS_VALUES_NOT_COMPARABLE\)[^;{}]*\);\n"
                r"\tPG_RETURN_INT32\([^;{}]+\);", tail):
            return tail + "\n"
    raise ValueError("unexpected DISTINCT transition")


def distinct_guard(domains, memory, equality):
    """Never include unaudited driver text in a Lean expression."""
    if (not re.fullmatch("[01]{25}", domains) or not re.fullmatch("[A-F]{25}", memory)
            or not re.fullmatch("[01]{4}", equality)):
        raise ValueError("invalid DISTINCT observation")
    return """
namespace CheckedDistinct
def tags : List DistinctDomain := [.missing,.number,.text,.truth,.container]
def bit (b : Bool) : Char := if b then '1' else '0'
def code : Option DistinctDomain → Char
  | none => 'A'
  | some .missing => 'B'
  | some .number => 'C'
  | some .text => 'D'
  | some .truth => 'E'
  | some .container => 'F'
#guard String.ofList (tags.flatMap fun x => tags.map fun y => bit (x.compatible y)) == "DOMAINS"
#guard String.ofList (tags.flatMap fun x => tags.map fun y => code (x.remember y)) == "MEMORY"
#guard String.ofList ([false,true].flatMap fun x => [false,true].map fun y =>
  bit ((Observed.compare (.truth x) (.truth y)).equal == some true)) == "EQUALITY"
end CheckedDistinct
""".replace("DOMAINS", domains).replace("MEMORY", memory).replace("EQUALITY", equality)


def descriptor_guard(codes):
    """Each letter records input and output origins for a pair of masks."""
    if not re.fullmatch(r"[A-I]{4096}[0-O]{32}", codes):
        raise ValueError("invalid origin code")
    return """
namespace CheckedDescriptors
def packet (origin mask : Nat) : DescriptorStep Nat :=
  let bit := fun n => mask.testBit n
  let i : SiteTypes := ⟨if bit 0 then some [] else none, if bit 1 then some [] else none⟩
  let o : ExitTypes := ⟨⟨if bit 2 then some [] else none, if bit 3 then some [] else none⟩,
                        if bit 4 then some .integer else none⟩
  ⟨(i,origin),(o,origin),bit 5⟩

def walkCode (a b : Nat) : Char :=
  let leaf := packet 0 31
  let x := packet 1 a
  let y := packet 2 b
  let i := y.down (x.down leaf.input)
  let o := descriptorWalk leaf.input (fun _ => leaf.output) [x,y]
  Char.ofNat (65 + 3*i.2 + o.2)
#guard String.ofList ((List.range 64).flatMap fun i => (List.range 64).map (walkCode i)) == "CODES"
def primaryCode (m : Nat) : Char :=
  let q := packet 0 m
  let i := (q.input.1.fill .unset).fill .unset
  let o := ExitTypes.unset.fill q.output.1 true
  Char.ofNat (48 + i.record.isSome.toNat + 2*i.table.isSome.toNat +
    4*o.sites.record.isSome.toNat + 8*o.sites.table.isSome.toNat + 16*o.result.isSome.toNat)
#guard String.ofList ((List.range 32).map primaryCode) == "PRIMARY"
end CheckedDescriptors
""".replace("CODES", codes[:4096]).replace("PRIMARY", codes[4096:])


def frame_guard(layouts, dispatch):
    """Only accepted mask numbers and compact post-pop observations."""
    if not re.fullmatch(r"(?:[0-9]{1,6},)+", layouts) or not re.fullmatch("[A-R]{432}", dispatch):
        raise ValueError("invalid frame observation")
    accepted = [int(n) for n in layouts[:-1].split(",")]
    if accepted != sorted(set(accepted)) or accepted[-1] >= (1 << 17):
        raise ValueError("invalid descriptor order")
    return """
namespace CheckedFrames
def slot (m n : Nat) : SlotShape :=
  ⟨!m.testBit n, !m.testBit (n+1), m.testBit (n+2), m.testBit (n+3)⟩

def acceptedSeed (m : Nat) : Bool :=
  let s : UnitLayout := ⟨slot m 0, slot m 4, slot m 8, if m.testBit 12 then [("x","T")] else [],
    m.testBit 13, m.testBit 14, if m.testBit 15 then ["x"] else []⟩
  let fields := if m.testBit 16 then [("fixed","T")] else []
  let caller : SiteTypes := ⟨none,some [("caller","T")]⟩
  decide (s.bind fields (caller,true) = some (⟨some fields,some []⟩,false))

#guard ((List.range 512).flatMap fun i =>
  ((List.range 256).map (fun j => 256*i+j)).filter acceptedSeed) == ACCEPTED

def warn : Nat → Int
  | 0 => 0
  | 1 => 17
  | _ => 23

def reply (i : Nat) : FrameReply :=
  ⟨match i / 3 with | 0 => .omitted | 1 => .empty | _ => .table, warn (i % 3)⟩

def observe (evaluation : Bool) (p a : Nat) (publish : Bool) : Char :=
  let parent : FrameSnapshot := ⟨reply p, some 1⟩
  let child := parent.enter evaluation
  let final := if a < 9 then reply a else ((child.reply.keep (warn (a - 9))).keep 23).page
  let next := nestedReturn true true publish parent.reply final
  let visible := next.getD parent.reply
  let status := match visible.result with | .omitted => 0 | .empty => 3 | .table => 6
  let index := if visible.warning == 0 then 0 else if visible.warning == 17 then 1 else 2
  Char.ofNat (65 + (if next.isSome then 9 else 0) + status + index)

#guard String.ofList ([false,true].flatMap fun e =>
  (List.range 9).flatMap fun p => (List.range 12).flatMap fun a =>
    [false,true].map (observe e p a)) == "DISPATCH"
end CheckedFrames
""".replace("ACCEPTED", str(accepted)).replace("DISPATCH", dispatch)


DEFERRED = ((637, 640), (638, 641), (639, 642), (755, 756), (772, 814), (778, 782))


def check_extra_words(grammar):
    """Verify the XML identities and the external facts behind six words.
    The other-language witness is a single character. It cannot be formed
    by concatenating terminal atoms that never contain this character.
    """
    names = {d.attrib["name"]: i for i, d in enumerate(grammar, 1)}
    expected = {640: "single quoted character representation",
                641: "double quoted character representation",
                642: "accent quoted character representation",
                643: "character representation", 647: "string literal character",
                756: "whitespace", 773: "GQL language character", 779: "standard digit",
                782: "other digit", 814: "other language character"}
    if any(names.get(value) != ordinal for ordinal, value in expected.items()):
        raise ValueError("unexpected external witness ordinal")
    for i in (640, 641, 642):
        rhs = grammar[i - 1].find("rhs")
        if ([n.tag for n in rhs] != ["alt", "alt", "seeTheRules"] or len(rhs[0]) != 1
                or rhs[0][0].tag != "BNF" or rhs[0][0].attrib.get("name") != expected[643]):
            raise ValueError("unexpected quote alternatives")
    for i in (643, 647, 756, 782, 814):
        if [n.tag for n in grammar[i - 1].find("rhs")] != ["seeTheRules"]:
            raise ValueError("expected an externally defined atom")
    if (unicodedata.category("x") != "Ll" or unicodedata.category("١") != "Nd"
            or unicodedata.decimal("١") != 1 or unicodedata.category("é") == "Nd"):
        raise ValueError("unexpected character profile")
    for start, excluded, holes in ((773, "é", {782}), (779, "١", set())):
        pending, visited, external = [start], set(), set()
        while pending:
            i = pending.pop()
            if i in visited:
                continue
            visited.add(i)
            body = grammar[i - 1].find("rhs")
            for node in body.iter():
                if node.tag == "BNF":
                    pending.append(names[node.attrib["name"]])
                elif node.tag == "seeTheRules":
                    external.add(i)
                elif node.tag in ("terminalsymbol", "kw") and excluded in (node.text or ""):
                    raise ValueError("witness in the excluded terminal alphabet")
        if external != holes:
            raise ValueError("unverified external character production")


# Ordinals, counts and direct references only. A marker without a
# preceding written body supplies no structural evidence.
MIXED_EXTERNAL = {
    640: (1, (643, 644)), 641: (1, (643, 645)), 642: (1, (643, 646)),
    644: (2, (805, 805)), 645: (2, (791, 791)), 646: (2, (795, 795)),
    667: (2, (668, 669)),
}
RULE_ONLY = (643, 647, 712, 713, 756, 757, 758, 766, 767, 782, 814)


def written_part(rhs, names, number):
    """Recognize only the three mixed shapes that were individually reviewed."""
    n, refs = MIXED_EXTERNAL[number]
    expected = (["alt", "alt"] if n == 1 else
                ["BNF", "terminalsymbol", "BNF"] if number == 667 else ["BNF", "BNF"])
    if ([x.tag for x in rhs] != expected + ["seeTheRules"] or len(rhs[-1])
            or any(len(x) != 1 or x[0].tag != "BNF" for x in rhs.findall("alt"))
            or any(len(x) for x in rhs.iter("BNF"))
            or tuple(names.get(x.attrib.get("name")) for x in rhs.iter("BNF")) != refs
            or (number == 667 and (len(rhs[1]) or rhs[1].text != "E"))):
        raise ValueError(f"unreviewed syntax supplement {number}")
    a, b = (r - 1 for r in refs)
    if number == 667:
        return f'(.sequence (.sequence (.named {a}) (.literal "E")) (.named {b}))'
    return f'(.{"choice" if n == 1 else "sequence"} (.named {a}) (.named {b}))'


def required_external_guards(grammar, candidates):
    """Split the mandatory opaque rows independently of the base arity table."""
    selected = [int(key.split(":BNF")[1]) for key, level, _, kind in candidates
                if level == "required" and kind == "opaque"]
    if sorted(selected) != sorted([*RULE_ONLY, *MIXED_EXTERNAL]):
        raise ValueError("unexpected mandatory external inventory")
    names = {d.attrib["name"]: i for i, d in enumerate(grammar, 1)}
    if (names.get("truncating whitespace") != 757 or names.get("bidirectional control character") != 758
            or any(unicodedata.category(chr(u)) != "Cf"
                   for u in (*range(0x202A, 0x202F), *range(0x2066, 0x206A)))):
        raise ValueError("unexpected character classification")
    for n in RULE_ONLY:
        rhs = grammar[n - 1].find("rhs")
        if [x.tag for x in rhs] != ["seeTheRules"] or len(rhs[0]):
            raise ValueError(f"unexpected written body at {n}")
    for n, c in ((805, "'"), (791, '"'), (795, "`")):
        rhs = grammar[n - 1].find("rhs")
        if [x.tag for x in rhs] != ["terminalsymbol"] or rhs[0].text != c:
            raise ValueError("unexpected doubled delimiter")

    checks = []
    for i, (n, refs) in MIXED_EXTERNAL.items():
        a = written_part(grammar[i - 1].find("rhs"), names, i)
        trace = 'scientificPlan' if i == 667 else '(List.replicate 3 false)' if n == 1 else '(List.replicate 5 false)'
        checks.append(f"#guard supplemental {i - 1} {a} {n} {[r - 1 for r in refs]} {trace}")
    return """
namespace RecursiveSites
def recognized (k : Key) := requiredWord (k.val + 1)
def requiredPlan (k : Key) :=
  (lowerProfile k).orElse fun _ => (recognized k).map fun _ => [false]
def admitted (k : Key) := (requiredPlan k).isSome
def lexicon := withWitnesses source recognized

#guard boundaryCheck lexicon "" (List.finRange 814) requiredPlan upper
#guard ((List.finRange 814).filter admitted).length == 809
#guard ((List.finRange 814).filter fun k => (recognized k).isSome) == REQUIRED
#guard (List.finRange 814).all fun k => (recognized k).all fun w =>
  (source k).isNone && requiredShape (k.val + 1) w
#guard (UNKNOWN : List Key).all fun k =>
  (source k).isNone && checkOutput none none (outgoing k)

def supplemental (k : Key) (a : Rhs Key String) (n : Nat) (refs : List Key)
    (plan : List Bool) : Bool :=
  (source k).isNone && a.fixedSize == some n &&
  a.references admitted == refs &&
  ((leftEmit (grammarFloor lexicon) plan [a]).any fun pieces =>
    recognized k == some (String.join pieces) && requiredShape (k.val + 1) (String.join pieces)) &&
  refs.all (fun child => admitted child &&
    decide (decideInput (incoming k) .absent = .inheritGroup (incoming k)) &&
    decide (decideInput (incoming k) .unreviewed = .unknown) &&
    checkOutput (a.fixedSize.map (· == 1)) (some (n == 1)) (outgoing child))
""".replace("REQUIRED", str(sorted(i - 1 for i in selected))).replace(
        "UNKNOWN", str([i - 1 for i in RULE_ONLY])) + "\n".join(checks) + "\nend RecursiveSites\n"


def repeated_routes(grammar, entries):
    """Count static choices, not dynamic repetitions or applicable rules."""
    names = {d.attrib["name"]: i for i, d in enumerate(grammar, 1)}
    refs = {i: [names[n.attrib["name"]] for n in d.iter("BNF")]
            for i, d in enumerate(grammar, 1)}
    patterns = Counter()
    variants = rows = 0
    for row in entries:
        route = list(map(int, row["path"].split("/")))
        count = 1
        for parent, child in zip(route, route[1:]):
            copies = refs[parent].count(child)
            if not copies:
                raise ValueError("path has no direct expansion")
            if copies > 1:
                patterns[parent, child] += 1
                count *= copies
        if count > 1:
            variants += count
            rows += 1
    return patterns, rows, variants


def refinement_guards(grammar, entries):
    check_extra_words(grammar)
    patterns, rows, variants = repeated_routes(grammar, entries)
    if (patterns != {(97, 100): 2, (130, 131): 3, (162, 163): 16,
                     (209, 210): 8, (281, 282): 4} or (rows, variants) != (25, 66)):
        raise ValueError("unexpected repeated path inventory")
    if grammar[787].findtext("rhs/terminalsymbol") != ",":
        raise ValueError("unexpected list separator")
    guards = []
    for parent, child in patterns:
        predicate = ("isCompositeBody 96 97 99" if parent == 97
                     else f"isListBody {child - 1} 787")
        guards.append(f"#guard (source {parent - 1}).any ({predicate})")
    for parent, child in DEFERRED:
        guards.append(f"#guard deferredEdge {parent - 1} {child - 1}")
    return """
namespace RecursiveSites
def expanded (k : Key) := extraWord (k.val + 1)
def expandedPlan (k : Key) :=
  match lowerProfile k with
  | some xs => some xs
  | none => (expanded k).map fun _ => [false]
def expandedLive (k : Key) := (expandedPlan k).isSome
#guard boundaryCheck (withWitnesses source expanded) "" (List.finRange 814) expandedPlan upper
#guard ((List.finRange 814).filter expandedLive).length == 802

def deferredEdge (parent child : Key) : Bool :=
  let extra := (expanded child).any (extraShape (child.val + 1))
  extra && (source child).isNone && (words child).isNone &&
    !checkRoute source lowerLive [parent,child] &&
    checkRoute source expandedLive [parent,child] &&
    checkInputForExtra parent child
where
  checkInputForExtra (p c : Key) :=
    expandedLive c && decide (decideInput (incoming p) .absent = .inheritGroup (incoming p)) &&
      decide (decideInput (incoming p) .unreviewed = .unknown)
""" + "\n".join(guards) + "\nend RecursiveSites\n"


def compiled_select(query):
    """Check planner decisions on preclassified SELECT inputs and free names."""
    source = (query / "plan.c").read_text() + (query / "expression_checks.h").read_text()
    bodies = []
    for function in ("same_name", "select_input_binding", "select_output_alias",
                     "select_alias_binding", "not_grouping_name", "ungrouped_sort_alias",
                     "check_grouped_select_order", "select_first_distinct"):
        matches = re.findall(r"^static (?:bool|void)\n" + function + r"\([^\n]*\)\n\{\n.*?^\}",
                             source, re.M | re.S)
        if len(matches) != 1:
            raise ValueError(f"review SELECT body {function}")
        bodies.extend(matches)
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "select_functions.h").write_text("\n".join(bodies))
        exe = work / "select_actions"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work),
                        str(HERE / "select_chain.c"), "-o", str(exe)], check=True)
        return select_guard(subprocess.check_output([str(exe)], text=True))


def select_guard(data):
    if not re.fullmatch("[01]{236}", data):
        raise ValueError("invalid SELECT observation")
    return """
namespace CheckedSelect
def flags := [false,true]
def encode (bits : List Bool) := String.ofList (bits.map fun b => if b then '1' else '0')
def first := flags.flatMap fun s => flags.flatMap fun legacy => flags.flatMap fun body =>
  flags.flatMap fun q => flags.flatMap fun a => flags.flatMap fun b => flags.map fun c =>
    selectFirstDistinct s legacy body (some q)
      [⟨false,false,false⟩,⟨false,false,false⟩,⟨false,false,false⟩,
       ⟨false,false,false⟩,⟨a,b,c⟩]
def names := ["n","h","a","i","p","u"]
def aliases := ["n","h","a","i","p"]
def late := [["n","i","p","h"],["n","i","p"]].flatMap fun inputs =>
  names.map (selectLaterName inputs aliases)
def grouped := [[],["n","h"]].flatMap fun groups => names.flatMap fun x =>
  let bare := SortTerm.variable x
  let terms := bare :: .combine bare .constant ::
    names.map (fun y => SortTerm.combine bare (.variable y))
  terms.map (selectGroupedKey aliases groups)
#guard encode first == "FIRST_BITS"
#guard encode late == "LATE_BITS"
#guard encode grouped == "GROUP_BITS"
end CheckedSelect
""".replace("FIRST_BITS", data[:128]).replace("LATE_BITS", data[128:140]).replace("GROUP_BITS", data[140:])


def select_fixture(sql):
    """Relate a real grouped SQL assertion to the bag model, before more inserts."""
    fixture = " ".join(sql.split())
    graph = re.findall(r"USE gr INSERT \(:S \{i:(\d+),k:(\d+)\}\)-\[:R \{x:2\}\]->"
                       r"\(:M \{i:(\d+),k:(\d+)\}\)-\[:R \{x:1\}\]->"
                       r"\(:T \{i:(\d+),k:(\d+)\}\)", fixture)
    test = re.findall(r"ASSERT ARRAY\(SELECT k FROM gql\.request\('SELECT DISTINCT CAST\(n\.k AS INT\) "
                      r"AS k, COUNT\(\*\) AS c' \|\| q \|\| ' GROUP BY n ORDER BY k'\) "
                      r"AS t\(k int,c bigint\)\) = ARRAY\[([0-9]+(?:,[0-9]+)*)\];", fixture)
    if len(test) != 1 or len(graph) != 1 or "q text := ' FROM gr MATCH (n)';" not in fixture:
        raise ValueError("review SELECT SQL fixture")
    pairs = list(zip(graph[0][::2], graph[0][1::2], strict=True))
    if len({int(i) for i, _ in pairs}) != len(pairs):
        raise ValueError("review SELECT node identities")
    return """
namespace CheckedSelectSql
def rows : List (Int × Int) := PAIRS
def first : List RowFields := rows.map fun pair => [("n",some pair.1),("count",some 1)]
def project (r : RowFields) : RowFields :=
  [("k",(r.lookup "n").join.bind (fun n => rows.lookup n)),("c",(r.lookup "count").join)]
def answer := selectLast (some true) [⟨false,false,false⟩,⟨true,false,false⟩] first
  (fun _ => true) project
#guard answer.all (fun r => r.lookup "c" == some (some 1) && (r.lookup "k").join.isSome)
#guard (answer.filterMap fun r => (r.lookup "k").join).mergeSort == [EXPECTED]
end CheckedSelectSql
""".replace("PAIRS", str([(int(i), int(k)) for i, k in pairs])).replace("EXPECTED", test[0])


def flag_sources(query):
    """Extract the UTF-8 index, the two collection policies and the actual publication loop."""
    parser = (query / "parse.c").read_text()
    utf8 = (query / "utf8_domain.h").read_text()

    def single(source, pattern):
        found = re.findall(pattern, source, re.S | re.M)
        if len(found) != 1:
            raise ValueError("review flag source " + pattern[:60])
        return found[0]

    types = single(parser, r"^typedef struct GqlFeatureFlag\n\{[^{}]*\} GqlFeatureFlag;$")
    width = single(parser, r"^#define GQL_POSITION_BLOCK_BYTES [0-9]+$")
    functions = []
    for name in ("utf8_position_advance", "set_parser_source", "source_position",
                 "flag_feature_at", "flag_feature", "flag_unique_feature"):
        source = utf8 if name == "utf8_position_advance" else parser
        result = r"GqlFeatureFlag \*" if name == "flag_feature_at" else r"(?:int|void)"
        functions.append(single(source, rf"^static (?:inline )?{result}\n{name}\([^;{{]*\)\n\{{\n.*?^\}}$"))
    publish = single(parser, r"^pg_gql_flag\(PG_FUNCTION_ARGS\)\n\{\n.*?^\}$")
    loop = single(publish, r"^\tforeach\(cell, flags\)\n\t\{\n.*?^\t\}$")
    return {"flag_types.h": types + "\n" + width,
            "flag_functions.h": "\n".join(functions), "flag_output.h": loop}


def compiled_flags(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, body in flag_sources(query).items():
            (work / file).write_text(body + "\n")
        exe = work / "flags"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(query),
                        str(HERE / "flag_chain.c"), "-o", str(exe)], check=True)
        return flag_guard(subprocess.check_output([str(exe)], text=True))


def flag_guard(data):
    positions, reports = data.split("\n")
    if (len(positions) > 2048 or not re.fullmatch(r"(?:(?:[0-9]{1,5},)+;){7}", positions)
            or len(reports) > 80000 or reports.count(";") != 1030
            or not re.fullmatch(r"(?:!;|(?:[A-Z0-9_]+@[0-9]{1,3},)*;)+", reports)):
        raise ValueError("invalid flag observation")
    return """
namespace CheckedFlag
def encoded (i : Nat) : List UInt8 :=
  [[240,159,153,130],[227,129,130],[195,169],[120],[121]][i % 5]!
def positions (n : Nat) : String :=
  let bytes := (List.range n).flatMap encoded
  let indices := (List.range (n+1)).filter fun i =>
    i == n || i % 127 == 0 || (i >= 24 && i <= 40)
  String.join (indices.map fun i =>
    let offset := ((List.range i).flatMap encoded).length
    toString (staticPosition bytes offset 64) ++ ",") ++ ";"
def step (x : Nat) : FlagSignal :=
  let offset := if x.testBit 0 then 7 else 0
  let p := staticPosition ((List.range 5).flatMap encoded) offset 64
  ((if x.testBit 1 then "PGGQL_FLOAT53" else "GA04",p),x.testBit 2)
def emit (enabled : Bool) (calls : List FlagSignal) : String :=
  match flagReport enabled calls with
  | none => "!;"
  | some rows => String.join (rows.map fun (name,p) => name ++ "@" ++ toString p ++ ",") ++ ";"
def samples (enabled : Bool) :=
  let registered : List FlagSignal := vendorBook.zipIdx.map fun (row,i) => ((row.1,i+1),false)
  String.join ((List.range 512).map fun i =>
    emit enabled [step i, step (i/8), step (i/64)]) ++
  emit enabled [] ++ emit enabled registered ++
  emit enabled (registered ++ [(("PGGQL_UNKNOWN",1),true)])
#guard String.join ([0,1,6,1860,1861,1862,3723].map positions) == "CURSORS"
#guard samples false ++ samples true == "REPORTS"
end CheckedFlag
""".replace("CURSORS", positions).replace("REPORTS", reports)


def declaration_parts(query):
    """Use both local uniqueness checks, with tokenized names and synthetic payloads."""
    parser = (query / "parse.c").read_text()

    def single(source, pattern):
        hits = re.findall(pattern, source, re.M | re.S)
        if len(hits) != 1:
            raise ValueError("review declaration source " + pattern[:80])
        return hits[0]

    def function(source, name):
        return single(source, rf"^(?:static (?:inline )?)?(?:void|int|GqlTypeField \*|GqlValueType(?: \*)?)\n"
                              rf"{name}\([^;{{]*\)\n\{{\n.*?^\}}$")

    field = (query / "descriptor_fields.h").read_text()
    types = [function(field, "field_order"), function(field, "check_record_width"),
             function((query / "descriptor_constructors.h").read_text(), "gql_type_field"),
             function((query / "descriptor_constructors.h").read_text(), "copy_nullable_descriptor"),
             function((query / "descriptor_variant.h").read_text(), "gql_type_variant"),
             single(parser, r"^typedef struct GqlPropertyDeclaration\n\{[^{}]*\} GqlPropertyDeclaration;$")]
    loops = [function(parser, "compare_field_names"), function(parser, "parse_property_types")]
    fields = single(parser, r"^\t{3}if \(parser->token != '\}'\)\n\t{3}\{\n\t{4}for \(;;\)\n"
                            r"\t{4}\{\n\t{5}char[ \t]+\*name = identifier\(parser\);\n"
                            r"\t{5}GqlTypeTest [^\n]*\n.*?^\t{3}expect_token\(parser, '\}'\);$")
    return {"declaration_types.h": "\n".join(types),
            "variant_members.h": (query / "variant_members.h").read_text(),
            "declaration_parser.h": "\n".join(loops), "field_loop.h": fields}


def compiled_declarations(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, body in declaration_parts(query).items():
            (work / file).write_text(body + "\n")
        exe = work / "declarations"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(query),
                        str(HERE / "declaration_chain.c"), "-o", str(exe)], check=True)
        return declaration_guard(subprocess.check_output([str(exe)], text=True))


def declaration_guard(data):
    aliases, rows = data.split("\n")
    if (len(aliases) > 1024 or not re.fullmatch(r"(?:[A-Z0-9]+:[a-z0-9]+,){30}", aliases)
            or len(rows) > 20000
            or not re.fullmatch(r"(?:!;|(?:(?:a|aa|é|あ):[a-z0-9]+[01],){0,3};){425}", rows)):
        raise ValueError("invalid declaration observation")
    return """
namespace CheckedDeclarations
def registry : FieldRow String :=
  [("BOOLEAN","bool"),("INTEGER","int4"),("BIGINT","int8"),("DECIMAL","numeric"),
   ("FLOAT","float8"),("STRING","text"),("BOOL","bool"),("INT","int4"),("INT32","int4"),
   ("INTEGER32","int4"),("INT64","int8"),("INTEGER64","int8"),("DEC","numeric"),
   ("REAL","float8"),("DOUBLE","float8"),("FLOAT64","float8"),("VARCHAR","text"),
   ("INT16","int4"),("INTEGER16","int4"),("SMALLINT","int4"),("FLOAT32","float8"),
   ("CHAR","text"),("BYTES","bytea"),("BYTEA","bytea"),("DATE","date"),("TIME","time"),
   ("TIMETZ","timetz"),("TIMESTAMP","timestamp"),("TIMESTAMPTZ","timestamptz"),
   ("DURATION","interval")]
def aliases := String.join (registry.map fun p => p.1 ++ ":" ++ (registry.lookup p.1).getD "?" ++ ",")
def input (mode n code : Nat) : List (PropertyDecl String) :=
  (List.range n).map fun i =>
    let name := ["a","aa","é","あ"][code / 4^i % 4]!
    let ty := if mode == 4 && i+1 == n then "other" else ["int4","text","bool"][i]!
    ⟨name,ty,mode != 0 && (mode+i) % 2 == 1⟩
def showFields (result : Option (PropertyFields String)) :=
  match result with
  | none => "!;"
  | some xs => String.join (xs.map fun (p : String × String × Bool) =>
      p.1 ++ ":" ++ p.2.1 ++ (if p.2.2 then "1," else "0,")) ++ ";"
def one (mode n code : Nat) :=
  let ds := input mode n code
  let last := fun k => if k == "a" && (mode == 2 || mode == 3) then some mode else none
  showFields (if mode == 0 then fieldDescriptors (ds.map fun d => (d.name,d.material,false))
    else propertyDescriptors (propertySupported registry) 3 last ds)
def rows := String.join ((List.range 5).flatMap fun mode =>
  (List.range 4).flatMap fun n => (List.range (4^n)).map (one mode n))
#guard aliases == "ALIAS_RESULTS"
#guard rows == "DECLARATION_RESULTS"
end CheckedDeclarations
""".replace("ALIAS_RESULTS", aliases).replace("DECLARATION_RESULTS", rows)


def probe_parts(query):
    """Extract the actual evaluator and initial page traversal."""
    header = (query / "query.h").read_text()
    execute = (query / "execute.c").read_text()
    dispatch = (query / "request_dispatch.h").read_text()

    def single(source, pattern):
        hits = re.findall(pattern, source, re.M | re.S)
        if len(hits) != 1:
            raise ValueError("review probe source " + pattern[:80])
        return hits[0]

    layout = [single(header, r"^typedef struct GqlExistsFragment\n\{[^{}]*\} GqlExistsFragment;$")]
    for fn in ("gql_capture_width", "gql_capture_arg"):
        layout.append(single(header, rf"^static inline int\n{fn}\([^;{{]*\)\n\{{\n.*?^\}}$"))
    layout.append(single(dispatch, r"^static const GqlQueryPlan \*\nrequest_dispatch_plan\(void\)\n\{\n.*?^\}$"))
    run = single(execute, r"^bool\ngql_run_exists_values\([^;{]*\)\n\{\n.*?^\}$")
    pages = single(execute, r"^pg_gql_run_initial_page_batches\(PG_FUNCTION_ARGS\)\n\{\n.*?^\}$")
    loop = single(pages, r"^\tforeach\(cell, fragments\)\n\t\{\n.*?^\t\}\n\tsurvived = [^\n]*;$")
    return {"probe_layout.h": "\n".join(layout), "probe_evaluation.h": run, "probe_pages.h": loop}


def compiled_probes(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, body in probe_parts(query).items():
            (work / file).write_text(body + "\n")
        exe = work / "probes"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(query),
                        str(HERE / "probe_chain.c"), "-o", str(exe)], check=True)
        return probe_guard(subprocess.check_output([str(exe)], text=True))


def probe_guard(data):
    widths, slots, restores, pages = data.split("\n")
    if (not re.fullmatch(r"[0-5]{504}", widths)
            or not re.fullmatch(r"(?:(?:[0-9]{1,2}[nv]){1,5};){70}", slots)
            or not re.fullmatch(r"(?:[bs]:[0-2][0-9][01];){162}", restores)
            or not re.fullmatch(r"(?:[01]{1,3}:[0-2][0-9][1-3];){128}", pages)):
        raise ValueError("invalid probe observation")
    return """
namespace CheckedProbe
def small (n : Nat) := (List.range n).map (fun i => Int.ofNat i - 1)
def widths := String.join ((small 7).flatMap fun n => (small 8).flatMap fun o =>
  (small 9).map fun f => toString (ProbeLayout.width ⟨n,o,f⟩))
def args (n o f m : Nat) : String :=
  let layout : ProbeLayout := ⟨n,o,f⟩
  let slot := probeWrites layout (fun i => (i,i%2 == 1))
    (fun i => (6+i,(i+m)%2 == 1)) layout.width
  String.join ((List.range n).map fun i =>
    toString (slot i).1 ++ if (slot i).2 then "n" else "v") ++ ";"
def slots := String.join ((List.range 6).flatMap fun n => (List.range n).flatMap fun i =>
  (List.range (n-i)).flatMap fun j => [0,1].map fun m => args n (i+1) (i+j+2) m)
def parent (r w : Nat) : ProbeContext :=
  ⟨[],.unit,⟨⟨if r == 0 then .omitted else if r == 1 then .empty else .table,w⟩,some 1⟩⟩
def bit (b : Bool) := if b then "1" else "0"
def showAnswer (a : Option Bool) (q : ProbeContext) (count : Nat) :=
  ":" ++ (a.map bit).getD "2" ++ toString q.snapshot.reply.warning ++ toString count ++ ";"
def warning (a : Nat) : Int := if a == 0 then 0 else if a == 2 then 8 else 7
def one (m r w a : Nat) :=
  let p := parent r w
  let c := p.enter none
  let reply := c.snapshot.reply.keep (warning a)
  let result := if a == 4 then FrameResult.table else reply.result
  let child := {c with snapshot := ⟨⟨result,if a == 7 then 9 else reply.warning⟩,some 2⟩}
  let fail := a == 3 || (m != 2 && (a == 6 || a == 8))
  let (b,q) := probeRestore p child true (a != 5) (if fail then none else some (a == 2))
  (if m == 2 then "b" else "s") ++ showAnswer b q (if m == 0 then 1 else 0)
def restores := String.join ((List.range 3).flatMap fun m => (List.range 3).flatMap fun r =>
  [0,1].flatMap fun w => (List.range 9).map (one m r w))
def script (seed : Bool) (code : Nat) :=
  let steps : List ProbeStep := (List.range 3).map fun i =>
    let a := code / 4^i % 4
    (if a == 3 then none else some (a == 2),[warning a])
  let r := initialProbes (parent 0 0) seed steps
  String.join (r.seeds.map bit) ++ showAnswer r.answer r.parent r.seeds.length
def pages := String.join ([false,true].flatMap fun seed => (List.range 64).map (script seed))
#guard widths == "WIDTHS"
#guard slots == "SLOTS"
#guard restores == "RESTORES"
#guard pages == "PAGES"
end CheckedProbe
""".replace("WIDTHS", widths).replace("SLOTS", slots).replace("RESTORES", restores).replace("PAGES", pages)


def sign_parts(query):
    """Compile the exact sign path with its production precedence comparator."""
    def function(file, name):
        source = (query / file).read_text()
        found = re.findall(r"^[a-zA-Z0-9_ *]+\n" + name + r"\([^{;]*\)\n\{\n.*?^\}", source, re.M | re.S)
        if len(found) != 1:
            raise ValueError("review sign source " + name)
        return found[0]

    header = (query / "query.h").read_text()
    families = re.findall(r"^#define GQL_TYPED_BOOL\b.*?^#define GQL_TYPED_ANY\b[^\n]*", header, re.M | re.S)
    if len(families) != 1:
        raise ValueError("review sign families")
    order = [function("type_domain.h", "gql_is_numeric_family"),
             function("descriptor_inspection.h", "family_order"),
             function("numeric_precision.h", "compare_int"),
             function("numeric_precision.h", "binary_precision_units"),
             function("numeric_precision.h", "decimal_precision_units"),
             function("descriptor_rank.h", "precision_units"),
             function("type_decision.h", "numeric_precedence_step"),
             "static int type_key(const GqlValueType *, const GqlValueType *, bool);",
             function("descriptor_children.h", "compare_descriptor_children"),
             function("descriptor_children.h", "compare_descriptor_field"),
             function("types.c", "type_key"), function("types.c", "gql_type_precedence")]
    calls = [function("property.c", name) for name in
             ("report_request_negation_overflow", "negate_integer", "exact_numeric_candidate",
              "apply_property_sign")]
    return {"families.h": families[0], "sign_order.h": "\n".join(order), "sign_calls.h": "\n".join(calls)}


def compiled_signs(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, body in sign_parts(query).items():
            (work / file).write_text(body + "\n")
        exe = work / "signs"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(query),
                        str(HERE / "sign_chain.c"), "-o", str(exe)], check=True)
        return sign_guard(subprocess.check_output([str(exe)], text=True))


def sign_guard(data):
    if not re.fullmatch(r"(?:[012](?:![12]:[0-9]{5}|[rid]-?[0-9]{1,38}:[0-9]{1,2});){720}", data):
        raise ValueError("invalid exact sign observation")
    return """
namespace CheckedSign
def carrier (a : ExactArm) :=
  match a with
  | .general => "0"
  | .i32 => "1"
  | .i64 => "2"
def one (x : FixedValue) (neg cure : Bool) :=
  let a := propertyArm x
  let selected := if cure then a else .general
  let tag := if selected == .i32 then "i" else if !neg && selected == .general then "r" else "d"
  let result := match signExactProperty x neg cure with
    | .ok y => tag ++ toString y.coefficient ++ ":" ++ toString y.scale
    | .error code => "!" ++ carrier selected ++ ":" ++ code
  carrier a ++ result ++ ";"
def centers : List Int := [-9223372036854775808,-2147483648,0,2147483648,9223372036854775808]
def shifts : List Int := [-1,0,1]
def signs := String.join (centers.flatMap fun c => shifts.flatMap fun offset =>
  ([0,1,4,18] : List Nat).flatMap fun s => shifts.flatMap fun d =>
    [false,true].flatMap fun neg =>
      [false,true].map (one ⟨(c+offset)*10^s+d,s⟩ neg))
#guard signs == "SIGN_DATA"
end CheckedSign
""".replace("SIGN_DATA", data)


def assignment_parts(query):
    """Read the actual flat and recursive coordinators, with mock scalar callbacks."""
    source = (query / "property.c").read_text()
    header = (query / "assignment_word.h").read_text()

    def one(text, pattern):
        found = re.findall(pattern, text, re.M | re.S)
        if len(found) != 1:
            raise ValueError("review assignment source " + pattern)
        return found[0]

    tree = one(header, r"^typedef struct AssignmentTree\n.*?^\} AssignmentTree;")
    word = one(header, r"^static int\nassignment_word\([^;{]*\)\n\{.*?^\}")
    prologue = [one(header, r"^static inline int\n" + name + r"\([^;{]*\)\n\{.*?^\}")
                for name in ("assignment_site_count", "assignment_branch_status")]
    cursor = one(header, r"^static inline const int32 \*\nassignment_take\([^;{]*\)\n\{.*?^\}")
    heading = one(header, r"^static inline bool\nassignment_leaf_header_valid\([^;{]*\)\n\{.*?^\}")
    leaf = one((query / "assignment_leaf.h").read_text(), r"^static inline int\nassign_leaf\([^;{]*\)\n\{.*?^\}")
    retry = (query / "assignment_retry.h").read_text()
    visit = one(retry, r"^typedef struct GqlAssignmentVisit\n.*?^\} GqlAssignmentVisit;")
    choices = [one(retry, r"^static inline [a-zA-Z]+\n" + name + r"\([^;{]*\)\n\{.*?^\}")
               for name in ("assignment_child_visit", "assignment_child_status", "assignment_first_diagnostic")]
    one(source, r'^#include "assignment_site\.h"$')
    site_header = (query / "assignment_site.h").read_text()
    site = one(site_header, r"^static int\nassign_site\([^;{]*\)\n\{.*?^\}")
    flat = one(source, r"^Datum\npg_gql_assign_components\(PG_FUNCTION_ARGS\)\n\{.*?^\}")
    loop = one(flat, r"^\tfor \(int pos = 0; pos < count;\)\n.*?^\t\}(?=\n\tif \(selected >= 0\))")
    return {"assignment_nodes.h": "\n".join([tree, word, *prologue, cursor, heading, leaf, visit, *choices, site]),
            "assignment_loop.h": loop}


def compiled_assignments(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, body in assignment_parts(query).items():
            (work / file).write_text(body + "\n")
        exe = work / "assignments"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work),
                        str(HERE / "assignment_chain.c"), "-o", str(exe)], check=True)
        data = subprocess.check_output([str(exe)], text=True)
        ordered = subprocess.check_output([str(exe), "--ordered"], text=True)
        return assignment_guard(data) + ordered_assignment_guard(ordered)


def assignment_guard(data):
    if not re.fullmatch(r"[013456]{2048}(?:[012346][149][2359]){5184}", data):
        raise ValueError("invalid assignment observation")
    return """
namespace CheckedAssignment
def codes : List (Option String) :=
  [none, some "22004", some "22G0W", some "22G03", some "22003", some "22001", some "2202F"]
def showCode (e : Option String) := toString (codes.idxOf e)
def field (nullInput : Bool) (k : Nat) : AssignPlan Nat :=
  let code := if nullInput then k % 2 else [0,3,4,5][k]!
  .write 0 codes[code]!
def flat (mask t i : Nat) :=
  let x := field (mask % 2 == 1)
  let y := field (mask >= 2)
  let a := (x (i/64)).product (y (i/16%4))
  let b := (x (i/4%4)).product ((y (i%4)).product (.write 0))
  let p := if t == 1 then a.truncate else a
  showCode ((p.retry b).checkedScan false [0,0,0]).1
def leaf (k tag : Nat) : AssignPlan Nat :=
  .write tag codes[if k == 5 then 3 else k]!
def nested (check t i : Nat) :=
  let a := (leaf (i/216) 1).product ((leaf (i/36%6) 2).retry (leaf (i/6%6) 3))
  let b := (leaf (i%6) 4).product (leaf (i/6%6) 5)
  let p := if t == 1 then a.truncate else a
  let out := (p.retry b).checkedScan (check == 1) [9,9]
  showCode out.1 ++ String.join (out.2.map toString)
def run (f : Nat → Nat → Nat → String) (m n : Nat) :=
  String.join ((List.range m).flatMap fun x =>
    [0,1].flatMap fun t => (List.range n).map (f x t))
#guard run flat 4 256 == "FLAT_DATA"
#guard run nested 2 1296 == "NESTED_DATA"
end CheckedAssignment
""".replace("FLAT_DATA", data[:2048]).replace("NESTED_DATA", data[2048:])


def ordered_assignment_guard(data):
    if not re.fullmatch(r"(?:[0-6][0-9a-v]{3}){65536}", data):
        raise ValueError("invalid ordered assignment observations")
    model = """
namespace CheckedOrderedAssignment
open CheckedAssignment

def modes : Array (Array Nat) :=
  #[#[0,0,0],#[4,0,0],#[0,5,0],#[4,3,0],#[3,0,0],#[0,0,2],#[1,0,4],#[0,0,0]]
def trial (plan i : Nat) : AssignPlan Nat :=
  let shape := plan / (8^i) % 8
  let fields := assignSeries ((List.range 3).map fun j => .write (3*i+j+1) codes[modes[shape]![j]!]!)
  if shape == 7 then .truncate fields else fields
def digits : Array Char := "0123456789abcdefghijklmnopqrstuv".toList.toArray
def run (check : Bool) (index : Nat) : String :=
  let init := [29,30,31]
  let trials := (List.range 5).map (trial index)
  match assignAlternatives trials with
  | none => "!"
  | some plan =>
    let (status,tags) := plan.checkedScan check init
    let expected := if check then status else
      match orderedStoreResult (trials.map (·.trialObservation init)) with
      | .ok _ => none
      | .error code => some code
    showCode expected ++ String.ofList (tags.map fun t => digits[t]!)
def group (check : Bool) (base : Nat) : String :=
  String.join ((List.range 512).map fun i => run check (512*base+i))
"""
    guards = [
        f'#guard group {"true" if group >= 64 else "false"} {group%64} == "{data[group*2048:(group+1)*2048]}"'
        for group in range(128)
    ]
    return model + "\n".join(guards) + "\nend CheckedOrderedAssignment\n"


def cast_parts(query):
    """Extract complete scalar branches and the post-conversion resize block."""
    source = (query / "property.c").read_text()
    header = (query / "character_domain.h").read_text()

    def one(text, pattern):
        found = re.findall(pattern, text, re.M | re.S)
        if len(found) != 1:
            raise ValueError("review character cast source " + pattern)
        return found[0]

    cast = one(source, r"^static GqlPropertyStatus\nconvert_property\([^;{]*\)\n\{.*?^\}")
    scalar = one(cast, r"^\tif \(scalar.type == jbvNull\).*?(?=^\tif \(scalar.type == jbvString &&\n)")
    text = one(source, r"^static Jsonb \*\neval_character_cast\([^;{]*\)\n\{.*?^\}")
    resize = one(text, r"^\tn = pg_mbstrlen_with_len\(data, bytes\);.*?^\tresult.val.string.len = bytes;")
    helpers = [one(header, r"^static inline \w+\n" + name + r"\([^;{]*\)\n\{.*?^\}")
               for name in ("character_adjustment", "character_spaces", "character_suffix_fits")]
    return {"cast_scalar.h": scalar, "cast_resize.h": resize, "cast_domain.h": "\n".join(helpers)}


def compiled_casts(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, body in cast_parts(query).items():
            (work / file).write_text(body + "\n")
        exe = work / "casts"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work),
                        str(HERE / "cast_chain.c"), "-o", str(exe)], check=True)
        return cast_guard(subprocess.check_output([str(exe)], text=True))


def cast_guard(data):
    if not re.fullmatch(r"[TFNIM]{2148}(?:(?:[NME]|[SW](?:[0-9]{1,3}\.){0,28});){1260}", data):
        raise ValueError("invalid character cast observation")
    return r"""
namespace CheckedCast
def samples : List PlainValue :=
  [.null, .boolean false, .boolean true] ++
  ["", " ", "  ", "TRUE", "FALSE", "UNKNOWN", "true   ", "fAlSe ", "T", "1",
   "a\tb ", "あ😀  ", "a　", "éa X", "漢字🙂\t"].map fun s => .chars s.toList
def forms (s : String) : List PlainValue :=
  (List.range (2^s.length)).flatMap fun mask =>
    let v := String.ofList (s.toList.zipIdx.map fun (c,i) => if mask.testBit i then c.toLower else c)
    [v, "   " ++ v ++ "  ", "\t" ++ v, v ++ "　", v ++ "x", "x" ++ v].map fun t => .chars t.toList
def asBool (request : Bool) (v : PlainValue) :=
  match PlainValue.requestBoolean request v with
  | .ok .null => "N"
  | .ok (.boolean x) => if x then "T" else "F"
  | .error "22018" => "I"
  | .error "22G03" => "M"
  | _ => "?"
def asText (request : Bool) (b : CharBand) (v : PlainValue) :=
  match b.requestText request v with
  | .ok (.null, none) => "N;"
  | .ok (.chars xs, warning) =>
    let tag := match warning with
      | none => "S"
      | some "01004" => "W"
      | _ => "?"
    tag ++ String.join ((String.ofList xs).toUTF8.data.toList.map fun (x : UInt8) => toString x.toNat ++ ".") ++ ";"
  | .error "22001" => "E;"
  | .error "22G03" => "M;"
  | _ => "?"
def boolTrials := String.join ([false,true].flatMap fun request =>
  (samples ++ ["TRUE","FALSE","UNKNOWN"].flatMap forms).map (asBool request))
def textTrials := String.join ([false,true].flatMap fun request =>
  (List.range 7).flatMap fun n =>
    (List.range (n+2)).flatMap fun m => samples.map (asText request ⟨m,n+1⟩))
#guard boolTrials == "BOOL_DATA"
#guard textTrials == "TEXT_DATA"
end CheckedCast
""".replace("BOOL_DATA", data[:2148]).replace("TEXT_DATA", data[2148:])


def set_parts(query):
    """Use the production renderer, scalar classification and transition."""
    plan = (query / "plan.c").read_text()
    source = (query / "property.c").read_text()
    domain = (query / "truth_domain.h").read_text()

    def one(text, pattern):
        found = re.findall(pattern, text, re.M | re.S)
        if len(found) != 1:
            raise ValueError("review set guard source " + pattern)
        return found[0]

    renderer = [one(plan, r"^static \w+\n" + name + r"\([^;{]*\)\n\{.*?^\}")
                for name in ("emit_result_columns", "emit_set_domains")]
    tags = one(domain, r"^typedef enum GqlDistinctScalarDomain\n\{.*?^\} GqlDistinctScalarDomain;")
    compare = one(domain, r"^static inline bool\ngql_distinct_domains_compatible\([^;{]*\)\n\{.*?^\}")
    trans = one(source, r"^Datum\npg_gql_distinct_scalar_domain_trans\(PG_FUNCTION_ARGS\)\n\{.*?^\}")
    classify = one(trans, r"^\t\tswitch \(scalar.kind\)\n\t\t\{.*?^\t\t\}")
    return {"set_emit.h": "\n".join(renderer), "set_domain.h": tags + "\n" + compare,
            "set_update.h": classify + "\n" + distinct_tail(source)}


def set_observations(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, body in set_parts(query).items():
            (work / file).write_text(body + "\n")
        exe = work / "sets"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work),
                        str(HERE / "set_chain.c"), "-o", str(exe)], check=True)
        return subprocess.check_output([str(exe)], text=True).splitlines()


def set_template(columns):
    """Check SQL structure separately from the simulated transition."""
    if not columns:
        return ""
    guard = """(SELECT pg_catalog.bool_and(ok) FROM (
        SELECT gql._distinct_scalar_domain(v, true) FILTER (WHERE has_l AND has_r)
        IS NOT NULL AS ok FROM (SELECT v, ord, pg_catalog.bool_or(l) OVER w AS has_l,
        pg_catalog.bool_or(NOT l) OVER w AS has_r FROM (
        SELECT true AS l, {values} AS vals FROM gql_set_l UNION ALL
        SELECT false, {values} FROM gql_set_r) AS sides
        CROSS JOIN LATERAL pg_catalog.unnest(vals) WITH ORDINALITY AS u(v, ord)
        WHERE v IS NOT NULL WINDOW w AS (PARTITION BY ord)) AS leaves
        GROUP BY ord) AS domains) IS NOT FALSE"""
    return ("SELECT * FROM (WITH gql_set_l(c1, c2, c3) AS MATERIALIZED (SELECT * FROM lhs), "
            "gql_set_r(c1, c2, c3) AS MATERIALIZED (SELECT * FROM rhs) SELECT * FROM "
            "(TABLE gql_set_l INTERSECT ALL TABLE gql_set_r) AS set_rows WHERE "
            + " AND ".join(guard.format(values=c) for c in columns) + ") AS checked_set")


def set_guard(data):
    if len(data) != 5 or not re.fullmatch("[01]{1296}", data[0]):
        raise ValueError("invalid set comparison observation")
    for columns, sql in zip([[], ["ARRAY[c2]"], ["c3"], ["ARRAY[c2]", "c3"]], data[1:]):
        if re.sub(r"\s+", "", sql) != re.sub(r"\s+", "", set_template(columns)):
            raise ValueError("unexpected set comparison SQL")
    return """
namespace CheckedSets
def tag (k : Nat) : DistinctDomain :=
  match k with
  | 0 => .missing
  | 4 => .text
  | 5 => .truth
  | _ => .number
def compareSides (i : Nat) :=
  DistinctDomain.setCheck [tag (i/216), tag (i/36%6)] [tag (i/6%6), tag (i%6)]
#guard String.ofList ((List.range 1296).map fun i =>
  if compareSides i then '1' else '0') == "RESULTS"
end CheckedSets
""".replace("RESULTS", data[0])


def compiled_sets(query):
    return set_guard(set_observations(query))


def store_parts(query):
    """Reuse the decoded assignment interpreter. Extract the planner's stage loop separately."""
    plan = (query / "plan.c").read_text()

    def one(text, pattern):
        found = re.findall(pattern, text, re.M | re.S)
        if len(found) != 1:
            raise ValueError("review prior store source " + pattern)
        return found[0]

    limits = []
    for name in ("gql_list_keep", "character_adjustment", "character_spaces", "character_suffix_fits"):
        source = "site_domain.h" if name == "gql_list_keep" else "character_domain.h"
        limits.append(one((query / source).read_text(),
                          r"^static inline \w+\n" + name + r"\([^;{]*\)\n\{.*?^\}"))
    null, leaf, prior, tags, slices = [one(plan, r"^static void\n" + name + r"\([^;{]*\)\n\{.*?^\}")
                         for name in ("emit_site_null", "emit_site_leaf", "emit_prior_stores",
                                      "emit_slot_tags", "emit_slot_slice")]
    empty = one(plan, r"^static bool\nempty_list_arm\([^;{]*\)\n\{.*?^\}")
    literal = one(leaf, r"^\tif \(empty_list_arm\(leaf->left\)\)\n\t\{.*?^\t\}")
    tag = one(leaf, r"^\tif \(site->prior\)\n.*?^\tappendStringInfo\(sql, \" THEN %d \", nullable \? 0 : 1\);")
    assigned_slot = one(plan, r"^static void\nemit_assigned_projection_slot\([^;{]*\)\n\{.*?^\}")
    temporal = one(plan, r"^static void\nemit_site_temporal\([^;{]*\)\n\{.*?^\}")
    families = re.findall(r"^#define GQL_TYPED_(?:LOCAL|ZONED)_(?:TIME|DATETIME)\b[^\n]*",
                          (query / "query.h").read_text(), re.M)
    if len(families) != 4:
        raise ValueError("invalid temporal assignment families")
    first = one((query / "constructor_checks.h").read_text(),
                r"^static int\nfirst_frame_column\([^;{]*\)\n\{.*?^\}")
    last_leaf = one(plan, r"^static const GqlConstructorItem \*\nlast_frame_leaf\([^;{]*\)\n\{.*?^\}")
    last = one(plan, r"^static int\nlast_frame_column\([^;{]*\)\n\{.*?^\}")
    rebase = one(plan, r"^static GqlScalarExpr \*\nrebase_frame_fields\([^;{]*\)\n\{.*?^\}")
    start = one((query / "constructor_checks.h").read_text(),
                r"^static int\nlist_frame_start\([^;{]*\)\n\{.*?^\}")
    members = [one(plan, r"^static " + result + r"\n" + name + r"\([^;{]*\)\n\{.*?^\}")
               for result, name in (("bool", "fixed_frame_element"), ("int", "element_tag"),
                                    ("void", "mark_nullable_lists"), ("void", "emit_site_choices"))]
    retention = [one(plan, r"^static bool\n" + name + r"\([^;{]*\)\n\{.*?^\}")
                 for name in ("structured_list_items", "retain_member_tags")]
    return {"store_members.h": "\n".join([start, *members]),
            "store_layout.h": "\n".join([first, last_leaf, last, rebase]),
            "store_limits.h": "\n".join(limits), "store_leaf.h": literal + "\n" + tag,
            "store_slice.h": "\n".join([*retention, tags, slices]),
            "store_empty.h": empty, "store_null.h": null,
            "store_prior.h": "\n".join([*families, temporal, assigned_slot, prior]),
            "assignment_nodes.h": assignment_parts(query)["assignment_nodes.h"]}


def store_observations(query, *, include_layouts=False, members_only=False):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, body in store_parts(query).items():
            (work / file).write_text(body + "\n")
        exe = work / "stores"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work),
                        str(HERE / "store_chain.c"), "-o", str(exe)], check=True)
        if members_only:
            return subprocess.check_output([str(exe), "members"], text=True).splitlines()
        data = subprocess.check_output([str(exe)], text=True).splitlines()
        if include_layouts:
            return data, subprocess.check_output([str(exe), "layouts"], text=True).splitlines()
        return data


def prior_template(count):
    """Four layouts per depth. Length guards use the local index, tags the global slot."""
    def slot_null(n, empty):
        if empty and n == 1:
            return "false"
        test = f"typed_inputs.c{n} IS NULL"
        return test + (" OR typed_inputs.c1 = 'null'::pg_catalog.jsonb" if n == 1 else "")

    def fragment(first=None, empty=False):
        head = "assigned.frames[1] AS c0, typed_inputs.c1, assigned.frames[3] AS c2"
        if first is not None:
            head += ", typed_inputs.kept"
        sql = (head + ", assigned.tags AS prior FROM (SELECT ") * count + "raw"
        for index, tag in enumerate([2, 256, 2097151][:count]):
            sql += (" OFFSET 0) AS typed_inputs CROSS JOIN LATERAL "
                    "gql._assign_tree(ARRAY[frames]::gql.property_scalar[], ARRAY[")
            for n in range(3):
                if empty and n == 1:
                    sql += f",0,1,{tag},{3 if tag == 2 else 0}"
                    continue
                prior = f"typed_inputs.prior[{n+1}]"
                guard = f"WHEN {prior} < 0 THEN {int(n == 2)} WHEN {prior} = 0 THEN 0 "
                sql += f",{0 if n == 1 else -1},{n},"
                sql += (f"CASE WHEN {prior} <= 0 THEN {prior} ELSE {tag} END,CASE {guard}"
                        if index else f"{tag},CASE ")
                if first is not None and n >= first:
                    sql += f"WHEN typed_inputs.kept <= {n-first} THEN 0 "
                sql += f"WHEN {slot_null(n, empty)} THEN 1 ELSE 0 END"
            sql += "]::pg_catalog.int4[]) AS assigned"
        return sql + "|" + slot_null(1, empty)

    return "|".join([fragment(), fragment(0), fragment(1), fragment(empty=True)])


def slice_templates():
    """Every nonempty contiguous child of a 1..5-slot enclosing frame."""
    for width in range(1, 6):
        tags = [f"gql._property_scalar_numeric(f[{n}], true)" for n in range(width + 1, 2 * width + 1)]
        yield ", ARRAY[" + ", ".join(t + "::pg_catalog.int4" for t in tags) + "] AS prior"
        for start in range(width):
            for end in range(start + 1, width + 1):
                cases = "".join(f"WHEN {tags[i]} = 0 THEN {i} " for i in range(start, end))
                yield (f"CASE WHEN {tags[start]} < 0 THEN NULL::gql.property_scalar[] "
                       f"ELSE f[{start+1}:(CASE {cases}ELSE {end} END)] END")
                yield (f"(f[{start+1}:{end}] OPERATOR(pg_catalog.||) "
                       f"f[{width+start+1}:{width+end}])")


def store_guard(data):
    if len(data) != 81 or not re.fullmatch(r"(?:(?:[BDFG]|[0-6-]{3});){4096}", data[0]):
        raise ValueError("invalid store chain observation")
    if not re.fullmatch(r"(?:(?:[BDFG]|[0-6n-]{3});){5632}", data[1]):
        raise ValueError("invalid signed slot observation")
    if data[2:-4] != list(slice_templates()):
        raise ValueError("unexpected frame slices")
    if data[-4:] != [prior_template(n) for n in range(4)]:
        raise ValueError("unexpected prior store fragments")
    return """
namespace CheckedStores
abbrev Value := Option (List Char)
def initial : Nat → Option Value
  | 0 => none
  | 1 => some (some ['a'])
  | 2 => some (some ['a','b'])
  | _ => some none
def target (mode : Nat) : StoreStage Value :=
  let width := if mode == 8 then 2 else if mode%2 == 1 then 3 else 1
  ⟨1 + mode%3, mode >= 4, fun x =>
    match x with
    | none => .error "22G03"
    | some xs => (CharBand.store ⟨width,width⟩ xs).map some⟩
def encode : PriorSlot Value → String
  | none => "-"
  | some none => "0"
  | some (some (some ['a',' '])) => "4"
  | some (some (some ['a','b'])) => "2"
  | _ => "?"
def trial (x a b : Nat) :=
  let xs := [initial (x/16), initial (x/4%4), initial (x%4)]
  match storeSteps StoreStage.physical [target a,target b,target 8] (taggedSlots xs 0) with
  | .ok ys => String.join (ys.map encode) ++ ";"
  | .error "22004" => "B;"
  | .error "22G03" => "D;"
  | .error "22001" => "F;"
  | .error "2202F" => "G;"
  | _ => "?"
def trials := String.join ((List.range 64).flatMap fun x =>
  (List.range 8).flatMap fun a => (List.range 8).map (trial x a))
#guard trials == "RESULTS"
def signedInput (x : Nat) : List (FrameSlot Value) :=
  if x >= 85 then negativeSlots Value (x-85) (87-x)
  else
    let xs := if x == 0 then [] else if x < 5 then [initial (x-1)] else if x < 21 then
        [initial ((x-5)/4),initial ((x-5)%4)]
      else [initial ((x-21)/16),initial ((x-21)/4%4),initial ((x-21)%4)]
    frameInput (3-xs.length) (some xs)
def signedTarget (n : Nat) : FrameStage Value :=
  let s := target (if n%4 < 2 then n%4 else n%4+2)
  ⟨s.limit-1, n >= 4, s.nullable, s.convert⟩
def signedValue : FrameSlot Value → String
  | none => "n"
  | some (some (some (some ['a']))) => "1"
  | some (some (some (some ['a',' ',' ']))) => "5"
  | some (some (some (some ['a','b',' ']))) => "6"
  | some x => encode x
def signedTrial (x a b : Nat) :=
  match storeSteps FrameStage.physical [signedTarget a,signedTarget b] (signedInput x) with
  | .ok ys => String.join (ys.map signedValue) ++ ";"
  | .error "22004" => "B;"
  | .error "22G03" => "D;"
  | .error "22001" => "F;"
  | .error "2202F" => "G;"
  | _ => "?"
def signedTrials := String.join ((List.range 88).flatMap fun x =>
  (List.range 8).flatMap fun a => (List.range 8).map (signedTrial x a))
#guard signedTrials == "SIGNED"
end CheckedStores
""".replace("RESULTS", data[0]).replace("SIGNED", data[1])


def layout_guard(data):
    """35 intervals times all eight subsets of varying wrappers."""
    if len(data) != 1 or not re.fullmatch(r"(?:(?:[0-4]{2}(?:99|[0-4]{2})){3};){280}", data[0]):
        raise ValueError("invalid constructor layout observation")
    return """
namespace CheckedLayouts
open ColumnTree

def leaves (start count : Nat) : ColumnTree :=
  match count with
  | 0 => .leaf start
  | n+1 => .pair (.leaf start) (leaves (start+1) n)

def boundsText (t : ColumnTree) : String :=
  toString t.first ++ toString t.last ++
    match t.trailing with
    | none => "99"
    | some (k,n) => toString k ++ toString (k+n-1)

def observe (width start extra mask : Nat) : String :=
  let tail := wrap (mask % 2 == 1) (leaves (min extra 1) (extra-1))
  let body := if extra == 0 then tail else pair (leaf 0) tail
  let localTree := wrap (mask / 2 % 2 == 1) body
  let child := localTree.rebase (-Int.ofNat start)
  let left := if start == 0 then child else pair (leaves 0 (start-1)) child
  let after := start+extra+1
  let full := if after == width then left else pair left (leaves after (width-after-1))
  let root := wrap (mask >= 4) full
  boundsText root ++ boundsText child ++ boundsText (child.rebase child.first) ++ ";"

#guard String.join (((List.range 5).flatMap fun n =>
  (List.range (n+1)).flatMap fun k =>
    (List.range (n+1-k)).flatMap fun extra =>
      (List.range 8).map fun m => observe (n+1) k extra m)) == "RESULTS"
end CheckedLayouts
""".replace("RESULTS", data[0])


def member_template(mode):
    """Two records of width two. Only their first columns own the negative guard."""
    truncation = "" if mode & 1 else " AND typed_inputs.prior[3] <= 0"
    code = f"1,2,CASE WHEN true{truncation} THEN 0 ELSE 1 END"
    for first in (0, 2):
        if first == 2 and truncation:
            code += ",1,2,0,1,0,2,0,0,1,0,3,0,0"
            continue
        code += ",1,2,CASE WHEN true THEN 0 ELSE 1 END"
        for i in range(first, first + 2):
            prior = f"typed_inputs.prior[{i+1}]"
            required = int(i == first and bool(mode & 2))
            code += (f",1,0,{i},CASE WHEN {prior} <= 0 THEN {prior} ELSE 16 END,"
                     f"CASE WHEN {prior} < 0 THEN {required} WHEN {prior} = 0 THEN 0 "
                     f"WHEN typed_inputs.c{i} IS NULL THEN {int(bool(mode & 4))} ELSE 0 END")
    return code


def member_fragments(data):
    if data != [member_template(i) for i in range(8)]:
        raise ValueError("unexpected structured member programs")
    return data


def compiled_stores(query):
    member_fragments(store_observations(query, members_only=True))
    data, layouts = store_observations(query, include_layouts=True)
    return store_guard(data) + layout_guard(layouts)


def binding_parts(query):
    """Extract the constructors used by types.c, including their initializer."""
    decl = (query / "query.h").read_text()
    blocks = []
    for name in ("GqlWorkingTypes", "GqlStatementTypes"):
        matches = re.findall(rf"^typedef struct {name}\n\{{[^{{}}]+\}} {name};$", decl, re.M)
        if len(matches) != 1:
            raise ValueError(f"review working descriptor {name}")
        blocks.extend(matches)
    parts = {
        "working_types.h": ("gql_closed_record", "gql_material_row", "gql_returns_working_table",
                            "gql_effective_columns"),
        "working_state.h": ("gql_field_midpoint", "gql_field_narrow",
                            "gql_record_merge_step", "gql_amended_nullable"),
        "descriptor_constructors.h": ("init_value_type", "gql_value_type", "gql_binding_table_type"),
        "descriptor_fields.h": ("field_order", "check_record_width", "gql_closed_field_type",
                                "gql_disjoint_record_types"),
        "record_constructor.h": ("gql_record_type",),
        "working_records.h": ("select_record_fields", "gql_filter_record_type", "gql_working_table",
                              "gql_without_columns", "gql_amend_record_type"),
    }
    includes = (query / "types.c").read_text().splitlines()
    for header in ("descriptor_constructors.h", "descriptor_fields.h", "record_constructor.h",
                   "working_records.h"):
        if includes.count(f'#include "{header}"') != 1:
            raise ValueError(f"review binding include {header}")
    for file, names in parts.items():
        source = (query / file).read_text()
        for name in names:
            matches = re.findall(r"^[a-zA-Z *]+\n" + name + r"\([^\n]*\)\n\{\n.*?^\}",
                                 source, re.M | re.S)
            if len(matches) != 1:
                raise ValueError(f"review binding function {name}")
            blocks.extend(matches)
    return "\n".join(blocks)


def literal_table_parts(query):
    """Read the literal classifier and the scalar descriptor constructors."""
    source = (query / "query.h").read_text()
    default = re.findall(r"^#define GQL_DEFAULT_NULL_OID [A-Z0-9_]+$", source, re.M)
    if len(default) != 1:
        raise ValueError("review literal table default")
    parts = {
        "descriptor_constructors.h": ("gql_numeric_type", "gql_type_field", "gql_null_static_type"),
        "numeric_precision.h": ("floating_scale",),
    }
    parser = (query / "parse.c").read_text()
    include = parser.splitlines().count('#include "table_literal_field.h"')
    if include > 1 or (include and re.search(r"^table_literal_field\(", parser, re.M)):
        raise ValueError("review literal table classifier source")
    parts["table_literal_field.h" if include else "parse.c"] = ("table_literal_field",)
    blocks = list(default)
    for file, names in parts.items():
        source = (query / file).read_text()
        for name in names:
            matches = re.findall(r"^[a-zA-Z0-9_ *]+\n" + name + r"\([^\n]*\)\n\{\n.*?^\}",
                                 source, re.M | re.S)
            if len(matches) != 1:
                raise ValueError(f"review literal table function {name}")
            blocks.extend(matches)
    return "\n".join(blocks)


def literal_table_guard(data):
    """Observe table-level nullability, canonical column order and named lookup."""
    rows, scales = data.split("\n")
    column = r"(?:-|[BSDF][01],-?[0-9]{1,5})[|]"
    if (len(rows) > 280000 or rows.count(";") != 5394 or
            not re.fullmatch(rf"(?:[01][0-4]{{0,3}}:(?:{column}){{5}};)+", rows)):
        raise ValueError("invalid literal table headings")
    if scales.count("|") != 16384 or not re.fullmatch(r"(?:-?[0-9]{1,5}[|])+", scales):
        raise ValueError("invalid literal field scales")
    return """
namespace CheckedLiteralTables
def keys := ["a","A","aa","é","あ"]
def fields : List LiteralTableField :=
  [.missing,.truth,.text,.approximate,.exact 0,.exact 1,.exact 3,.exact 16383]
def column (t : Option (TypeFamily × Bool × Int)) : String :=
  match t with
  | none => "-|"
  | some (base, nullable, scale) =>
    let family := match base with
      | .boolean => "B"
      | .character => "S"
      | .exact => "D"
      | .approx => "F"
      | _ => "?"
    family ++ (if nullable then "1" else "0") ++ "," ++ toString scale ++ "|"
def source : List Nat → Nat → FieldRow LiteralTableField
  | [], _ => []
  | k :: ks, n =>
    (keys[k]!, fields[n % fields.length]?.getD .missing) :: source ks (n / fields.length)
def observe (order : List Nat) (n : Nat) (nullable : Bool) :=
  let t := literalTableType nullable (source order n)
  (if t.1 then "1" else "0") ++ String.join (t.2.map fun f => toString (keys.idxOf f.1)) ++
    ":" ++ String.join (keys.map fun k => column (closedProbe t.2 k)) ++ ";"
def choices : List (List Nat) :=
  [[],[3],[1,0],[2,0],[2,4,1],[3,1,0],[4,3,1],[1,2,3],[3,2,1]]
def observations := String.join (choices.flatMap fun order =>
  (List.range (fields.length ^ order.length)).flatMap fun n => [false,true].map (observe order n))
def scales := String.join ((List.range 16384).map fun n =>
  toString (LiteralTableField.exact n).column.2.2 ++ "|")
#guard observations == "TABLELITERALS"
#guard scales == "EXACTSCALES"
end CheckedLiteralTables
""".replace("TABLELITERALS", rows).replace("EXACTSCALES", scales)


def compiled_binding(query):
    """Exercise the production constructors, column removal and publication."""
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "binding_functions.h").write_text(binding_parts(query))
        (work / "literal_table_functions.h").write_text(literal_table_parts(query))
        exe = work / "binding"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(query),
                        str(HERE / "binding_chain.c"), "-o", str(exe)], check=True)
        observations, updates = subprocess.check_output([str(exe)], text=True).rsplit("\n", 1)
        literals = subprocess.check_output([str(exe), "--literals"], text=True)
        return binding_guard(observations) + update_guard(updates) + literal_table_guard(literals)


def binding_guard(data):
    layouts, publication, width = data.split("\n")
    token = re.compile(r"!;|(?:[01]{2}(?:[a-d]{0,3}\.){3}){3}[a-d]{0,3}\.;")
    if (len(layouts) > 90000 or layouts.count(";") != 1760 or
            "".join(token.findall(layouts)) != layouts or
            not re.fullmatch("[01]{512}", publication) or not re.fullmatch("[01]{9}", width)):
        raise ValueError("invalid binding table observation")
    return """
namespace CheckedBindings
def flags := [false,true]
def encode (b : Bool) := if b then "1" else "0"
def names (labels : String) : List String := labels.toList.map String.singleton
def header (labels : String) : TableHeader := (names labels).map fun n => (n,"T")
def emit (xs : List String) := String.join xs ++ "."
def observe (t : TableImage) := encode t.ordered ++ encode t.preferred.isSome ++
  emit t.names ++ emit (t.preferred.getD []) ++ emit t.effective
def layout (fixed heading remove : String) (prefer ordered : Bool) : String :=
  match workingSite (header fixed) (header heading) prefer [] with
  | none => "!;"
  | some t =>
    let original := {t with ordered := ordered}
    let reduced := original.project (fun k => !(names remove).contains k)
    observe t ++ observe reduced ++ observe original ++ emit (names heading) ++ ";"
def result := String.join (["","a","c","ac","d"].flatMap fun fixed =>
  ["","a","c","ab","ba","cab","bca","cba","aa","aba","d"].flatMap fun heading =>
  ["","a","b","c","ab","bc","ac","abc"].flatMap fun remove =>
  flags.flatMap fun prefer => flags.map (layout fixed heading remove prefer))
def slots : List SlotShape :=
  flags.flatMap fun p => flags.flatMap fun f => flags.flatMap fun o => flags.map fun n =>
    ⟨p,f,o,n⟩
def gate := String.join (flags.flatMap fun same => slots.flatMap fun t =>
  slots.map fun r => encode (publishesWorking same t r))
def widthBits := String.join ([524287,524288,524289].flatMap fun n =>
  [0,1,2].map fun k => encode (decide (n + k ≤ 524288)))
#guard widthBits == "WIDTH"
#guard result == "LAYOUTS"
#guard gate == "PUBLICATIONS"
end CheckedBindings
""".replace("LAYOUTS", layouts).replace("PUBLICATIONS", publication).replace("WIDTH", width)


def update_guard(data):
    """Compare ordered payload identities and binary searches after a closed amendment."""
    if len(data) > 15360 or not re.fullmatch(r"(?:[01][0-7]{0,4}\.[0-7-]{8};){1024}", data):
        raise ValueError("invalid closed amendment observation")
    return """
namespace CheckedUpdates
def fields (mask start : Nat) : FieldRow Nat :=
  ([("🙂",0),("ab",1),("a",2),("あ",3)] : FieldRow Nat).filterMap fun p =>
    if mask.testBit p.2 then some (p.1,p.2 + start) else none
def one (left right mode : Nat) : String :=
  let row := mergeClosed (bindingNormal (fields left 0)) (bindingNormal (fields right 4).reverse)
  let a : ClosedShape := ⟨[],mode.testBit 0⟩
  let b : ClosedShape := ⟨[],mode.testBit 1⟩
  let keys := ["A","a","aa","ab","あ","う","🙂","🙃"]
  CheckedBindings.encode (a.amend b).nullable ++ String.join (row.map fun p => toString p.2) ++
    "." ++ String.join (keys.map fun k => ((closedProbe row k).map toString).getD "-") ++ ";"
def results := String.join ((List.range 16).flatMap fun left =>
  (List.range 16).flatMap fun right => (List.range 4).map (one left right))
#guard results == "UPDATES"
end CheckedUpdates
""".replace("UPDATES", data)


def correlation_parts(query):
    """Extract just the cache transition after an eligible boundary."""
    def one(text, regex):
        found = re.findall(regex, text, re.M | re.S)
        if len(found) != 1:
            raise ValueError("review correlation source " + regex[:70])
        return found[0]

    def body(text, name):
        return one(text, r"^[a-zA-Z *]+\n" + name + r"\([^{;]*\)\n\{\n.*?^\}")

    header = (query / "query.h").read_text()
    working = (query / "working_types.h").read_text()
    defaults = (query / "descriptor_defaults.h").read_text()
    plan = (query / "plan.c").read_text()
    types = [one(header, rf"^typedef struct {name}\n\{{[^{{}}]+\}} {name};$")
             for name in ("GqlWorkingTypes", "GqlStatementTypes")]
    functions = [body(working, name) for name in ("gql_closed_record", "gql_material_row",
                                                  "gql_unit_child_input")]
    functions.append(body(defaults, "gql_unit_working_types"))
    child = (query / "child_records.h").read_text()
    one(plan, r'^#include "child_records.h"$')
    functions.extend(body(child, name) for name in ("return_record", "bind_child_record",
                                                   "amended_row_types"))
    cached = (query / "cached_child_input.h").read_text()
    one(plan, r'^#include "cached_child_input.h"$')
    functions.append(body(cached, "bind_cached_child_input"))
    functions.extend(body(plan, name) for name in ("same_name", "find_pattern_path"))
    load = one(body(plan, "init_exists_types"),
               r"^\tif \(bind_cached_child_input\(&query->program_input, bindings, end\)\).*?"
               r"^\tbindings->child_record_end = end;$")
    scope = one(body(plan, "resolve_predicate"),
                r"^\tconst GqlPredicate \*outer_predicate = .*?^\tbindings->child_record_end = outer_end;$")
    return {"correlation_sites.h": "\n".join(types), "correlation_functions.h": "\n".join(functions),
            "ambient_path.h": body(plan, "find_ambient_path"),
            "correlation_load.h": load, "correlation_scope.h": scope}


def compiled_correlation(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for name, text in correlation_parts(query).items():
            (work / name).write_text(text + "\n")
        exe = work / "correlation"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-I", str(work),
                        str(HERE / "correlation_chain.c"), "-o", str(exe)], check=True)
        return correlation_guard(subprocess.check_output([str(exe)], text=True))


def correlation_guard(data):
    layouts, traces, paths = data.split("\n")
    if (not re.fullmatch("[01]{16}", layouts) or not re.fullmatch("(?:[A-L][01]){1152}", traces)
            or not re.fullmatch("[-0-5]{512}", paths)):
        raise ValueError("invalid correlation observations")
    return """
namespace CheckedCorrelation
def flags := [false,true]
def bit (b : Bool) := if b then "1" else "0"
def layouts := String.join (flags.flatMap fun n => flags.flatMap fun o => flags.flatMap fun p =>
  flags.map fun c => bit (UnitLayout.accept {
    fixed := {nullable := n}, ordered := o,
    preference := p, columns := if c then ["c"] else []}))
def fields (n : Nat) : TableHeader :=
  if n == 0 then [] else [(String.ofList (List.replicate n 'x'),"T")]
def scope (p : Nat) : ExistsScope :=
  ⟨fun i => ⟨fields (i % 2), fields (i / 2 * 2)⟩, p != 0, fun i => fields (4 * p + i)⟩
def emit (entry : LinearInput) (miss : Bool) :=
  String.singleton (Char.ofNat (65 + (entry.sites.record.map (fun f => f.1.length)).sum)) ++ bit miss
def script (p i j k : Nat) : String :=
  let s := scope p
  let a := s.readMany none [i,j]
  let b := scopedReads (scope 2) a.2 [j,k]
  let c := s.readMany b.2 [j,k]
  String.join (((a.1 ++ b.1 ++ c.1).zipWith emit [true,i != j,true,j != k,false,j != k]))
def scripts := String.join ([0,1,0].flatMap fun p => (List.range 4).flatMap fun i =>
  (List.range 4).flatMap fun j => (List.range 4).map (script p i j))
def layers : List PathLayer := [.absent,.column,.path,.subpath,.path,.subpath,.absent,.column]
def pathCode (xs : List PathLayer) := match inheritedPath xs with
  | none => "-"
  | some (n,part) => toString (2 * n + part.toNat)
def paths := String.join (layers.flatMap fun a => layers.flatMap fun b =>
  layers.map fun c => pathCode [a,b,c])
#guard layouts == "LAYOUTS"
#guard scripts == "TRACES"
#guard paths == "PATHS"
end CheckedCorrelation
""".replace("LAYOUTS", layouts).replace("TRACES", traces).replace("PATHS", paths)


def compiled_property(query):
    """Keep the production recursive comparator, abort on unsupported branches."""
    def function(file, name):
        text = (query / file).read_text()
        matches = re.findall(r"^[a-zA-Z *]+\n" + name + r"\([^{;]*\)\n\{\n.*?^\}", text, re.M | re.S)
        if len(matches) != 1:
            raise ValueError("review property comparator " + name)
        return matches[0]

    header = (query / "query.h").read_text()
    families = re.findall(r"^#define GQL_TYPED_BOOL\b.*?^#define GQL_TYPED_ANY\b[^\n]*", header, re.M | re.S)
    if len(families) != 1:
        raise ValueError("review property families")
    comparator = [function("type_domain.h", "gql_is_numeric_family"),
                  function("descriptor_inspection.h", "family_order"),
                  function("numeric_precision.h", "compare_int"),
                  "static int type_key(const GqlValueType *, const GqlValueType *, bool);",
                  function("descriptor_children.h", "compare_descriptor_children"),
                  function("descriptor_children.h", "compare_descriptor_field"),
                  function("types.c", "type_key"), function("types.c", "gql_type_precedence")]
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "property_families.h").write_text(families[0] + "\n")
        (work / "property_comparison.h").write_text("\n".join(comparator) + "\n")
        labels = [function("type_labels.h", name) for name in
                  ("same_type_labels", "node_type_matches_labels", "contains_type_labels")]
        (work / "property_labels.h").write_text("\n".join(labels) + "\n")
        (work / "property_reference.h").write_text(
            function("reference_constructor.h", "gql_reference_type") + "\n")
        exe = work / "properties"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-Wall", "-Wextra",
                        "-Werror", "-I", str(work), "-I", str(query),
                        str(HERE / "property_chain.c"), "-o", str(exe)], check=True)
        return property_guard(subprocess.check_output([str(exe)], text=True))


def property_guard(data):
    types, shapes, nodes, lookup, covers, normalized, pairs, wildcards = data.split("\n")
    if (not re.fullmatch("[01]{100}", types) or not re.fullmatch("[0-3]{15625}", shapes)
            or not re.fullmatch("[01]{2560}", nodes) or not re.fullmatch("[01]{512}", lookup)
            or not re.fullmatch("[01]{1600}", covers) or not re.fullmatch("[01]{128}", normalized)
            or not re.fullmatch("[01]{12288}", pairs) or not re.fullmatch("[01]{8192}", wildcards)):
        raise ValueError("invalid property observation")
    return """
namespace CheckedProperty
def bit (b : Bool) := if b then '1' else '0'
def ty (i : Nat) := (i / 2, i % 2 == 1)
def types := String.ofList ((List.range 10).flatMap fun i =>
  (List.range 10).map fun j => bit (propertyFits (ty i) (ty j)))
def alphabet := ["a","b","c"]
def fields (mask : Nat) : PropertyFields Nat :=
  alphabet.zipIdx.filterMap fun (name,i) =>
    let value := (mask / (5 ^ i)) % 5
    if value == 0 then none else some (name,ty (value-1))
def rows := (List.range 125).map fields
def shapes := String.ofList (rows.flatMap fun x =>
  rows.map fun y => Char.ofNat (48 + propertyWalk x y))
def labels (n : Nat) := alphabet.zipIdx.filterMap fun (name,i) =>
  if n.testBit i then some name else none
def masks := List.range 8
def nodes := String.ofList (masks.flatMap fun a => masks.flatMap fun b => masks.flatMap fun k =>
  (List.range 5).map fun x => bit (PropertyNode.consistent
    ⟨labels a,none,fields x⟩ ⟨labels b,if k == 0 then none else some (labels k),fields 2⟩))
def lookup := String.ofList (masks.flatMap fun a => masks.flatMap fun k => masks.map fun b =>
  bit (PropertyNode.matchesLabels (α := Nat)
    ⟨labels a,if k == 0 then none else some (labels k),[]⟩ (labels b)))
def covers := String.ofList (masks.flatMap fun a => masks.flatMap fun b =>
  (List.range 5).flatMap fun x => (List.range 5).map fun y =>
  bit (PropertyNode.covers ⟨labels a,none,fields x⟩ ⟨labels b,none,fields y⟩))
def later (a b : Nat) := nodeStep (fun _ _ => false) (labels b) (labels a) 0 0
def normalized := String.ofList ([false,true].flatMap fun d => masks.flatMap fun a => masks.map fun b =>
  bit ((normalizeEnds ⟨d,a,b⟩ later).left != a))
def shapesByKey : List (PropertyNode Nat) :=
  [(1,none,1),(1,some 0,1),(1,some 1,1),(1,some 1,2),(2,some 2,2),(2,some 0,1),
    (3,some 1,1),(3,none,0)].map fun (label,key,f) => ⟨labels label,key.map labels,fields f⟩
def edgeCases (i : Nat) : List (PropertyEdge Nat) :=
  let ns : List (PropertyNode Nat) := [⟨labels 1,none,fields 1⟩,
    ⟨labels (if i == 0 then 2 else if i == 1 then 3 else 1),none,fields (if i == 2 then 2 else 1)⟩]
  shapesByKey.flatMap fun s => [true,false].flatMap fun d => ns.flatMap fun l =>
    ns.map fun r => ⟨s,⟨d,l,r⟩⟩
def edgePairs := String.ofList ((List.range 3).flatMap fun i =>
  let es := edgeCases i
  es.flatMap fun s => es.map fun t => bit (PropertyEdge.scanPair s t))
#guard edgePairs == "EDGEPAIRS"
def wildcardCases (n : PropertyNode Nat) : List (StoredEdge Nat) :=
  let ns := [none,some n]
  shapesByKey.flatMap fun s => [true,false].flatMap fun d => ns.flatMap fun l =>
    ns.map fun r => ⟨s,⟨d,l,r⟩⟩
def wildcardPairs := String.ofList
  (([⟨[],none,[]⟩,⟨labels 1,none,fields 1⟩] : List (PropertyNode Nat)).flatMap fun n =>
    let es := wildcardCases n
    es.flatMap fun s => es.map fun t => bit (StoredEdge.scan s t))
#guard wildcardPairs == "WILDCARDPAIRS"
#guard lookup == "LOOKUP"
#guard covers == "COVERS"
#guard normalized == "NORMALIZED"
#guard types == "TYPES"
#guard shapes == "SHAPES"
#guard nodes == "NODES"
end CheckedProperty
""".replace("TYPES", types).replace("SHAPES", shapes).replace("NODES", nodes).replace(
        "LOOKUP", lookup).replace("COVERS", covers).replace("NORMALIZED", normalized).replace(
        "EDGEPAIRS", pairs).replace("WILDCARDPAIRS", wildcards)


def main():
    xml = HERE.parent / "docs/iso39075/ISO_IEC_39075(en).bnf.xml"
    index = runpy.run_path(str(DATA / "index.py"))
    grammar = index["corrected_grammar"](ET.parse(xml).getroot())
    with (DATA / "site-arities.csv").open() as f:
        rows = csv.reader(f)
        if next(rows) != ["production", "arities"]:
            raise ValueError("invalid ledger header")
        rows = list(rows)
        checks = list(guards(grammar, rows))
    if len(grammar) != 814 or len(checks) != 791:
        raise ValueError("unexpected site coverage")
    recursive, totals = recursive_guards(grammar, rows, lexical=True)
    if totals != (722, 814, 717, 296, 448):
        raise ValueError(f"unexpected recursive bounds {totals}")
    iso = runpy.run_path(str(HERE.parent / "tools/iso_coverage.py"))
    catalog = iso["index"]()
    iso["evidence"](catalog)
    entries = iso["site_overrides"](catalog)
    annotations = list(annotation_guards(grammar, entries))
    # An inheritance witness must cross exactly one actual grammar edge.
    # These are not explicit declarations and must not set any slot bits.
    for _, _, link, _ in iso["site_defaults"](catalog, entries):
        parent, child = map(int, link.split("=")[0].split("/"))
        children = grammar[parent - 1].find("rhs").iter("BNF")
        if not any(t.attrib["name"] == grammar[child - 1].attrib["name"] for t in children):
            raise ValueError(f"invalid default edge {parent}/{child}")
    with (DATA / "site-defaults.csv").open() as f:
        extra = exit_routes(grammar, csv.DictReader(f))
    extra += refinement_guards(grammar, entries)
    extra += required_external_guards(grammar, iso["site_candidates"](catalog))
    walk = compiled_walks(HERE.parent / "src/query")
    walk += compiled_slots(HERE.parent / "src/query")
    walk += terminal_guard(grammar)
    walk += compiled_case(HERE.parent / "src/query")
    walk += compiled_select(HERE.parent / "src/query")
    walk += compiled_binding(HERE.parent / "src/query")
    from check_type_variants import observe as variant_observations, variant_guard
    walk += variant_guard(variant_observations(HERE.parent / "src/query"))
    walk += compiled_property(HERE.parent / "src/query")
    walk += compiled_stores(HERE.parent / "src/query")
    from check_fixed_cases import checked as fixed_programs
    cases, _ = fixed_programs()
    print(f"Lean compared {len(cases)} fixed CASE programs against C.")
    walk += compiled_sets(HERE.parent / "src/query")
    walk += compiled_casts(HERE.parent / "src/query")
    walk += compiled_assignments(HERE.parent / "src/query")
    walk += compiled_signs(HERE.parent / "src/query")
    walk += compiled_probes(HERE.parent / "src/query")
    walk += compiled_declarations(HERE.parent / "src/query")
    walk += compiled_flags(HERE.parent / "src/query")
    walk += compiled_correlation(HERE.parent / "src/query")
    walk += select_fixture((HERE.parent / "test/sql/query_select_distinct.sql").read_text())
    mandatory, stats = mandatory_guards(grammar, iso["site_candidates"](catalog), entries)
    if stats != (124, 185, 18, 570, 171, 6, 25):
        raise ValueError(f"unexpected mandatory site totals {stats}")
    source = """import PggqlFormal
open PggqlFormal
def checkSite (g : SiteForm) (w : List Nat) : Bool :=
  [0,1,2].all (fun n => g.arities.contains n == w.contains n) && (g.unary == (w == [1]))

-- Check each declaration alone. Other clauses can specify further sites.
def checkAnnotation (g : SiteForm) (ir it outR outT res : Bool) : Bool :=
  let i : SiteTypes := ⟨if ir then some [] else none, if it then some [] else none⟩
  let o : ExitTypes :=
    ⟨⟨if outR then some [] else none, if outT then some [] else none⟩,
      if res then some .integer else none⟩
  let present : SiteTypes := ⟨some [], some []⟩
  let child : ExitTypes := ⟨present, some (.statement .empty)⟩
  let hasInput := ir || it
  let hasOutput := outR || outT || res
  (hasInput != hasOutput) &&
    decide (present.fill i = if hasInput then i else present) &&
    decide (o.fill child g.unary = if hasOutput || !g.unary then o else child)
"""
    subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
                   cwd=HERE, input=source + "\n".join(checks + annotations) + recursive + mandatory + extra + walk,
                   text=True, check=True)
    print(f"Lean checked {len(checks)} productions. {len(grammar) - len(checks)} opaque productions excluded.")
    low, high, stable, unary, nonunary = totals
    print(f"Lean checked both boundaries for {len(grammar)} productions. "
          f"{low} productive without external bodies, {high} if all external bodies are productive.")
    print(f"{stable} invariant arities. {unary} unary, {nonunary} non-unary, "
          f"{len(checks)-unary-nonunary} undecided, {len(grammar)-len(checks)} opaque.")
    print("With five lexical witnesses, 796 productive and 18 unresolved. "
          "All 791 concrete bodies match the ledger, 330 unary and 461 non-unary. "
          "The 23 external child counts remain opaque.")
    unary, other, opaque, edges, optional, unresolved, repeated = stats
    print(f"Required bodies with checked output conditions: {unary} unary, {other} non-unary, "
          f"{opaque} opaque. Grounded input references: {edges} required, {optional} outside "
          f"the required set. {unresolved} unresolved references in concrete bodies.")
    print(f"{repeated} clause rows traverse duplicate names. "
          "Route availability does not select an occurrence or prove absence of a declaration.")
    print("Separate lexical profile checked 809 expansions. Seven mandatory supplements have "
          "fixed written counts (three unary and four non-unary), eleven are rule-only.")
    print("Checked 33 repeated steps, 66 static position combinations and six additional "
          "lexical witnesses in a separate profile. Checked 4096 paired descriptor walks against C.")
    print("Lean compared 131072 descriptor layouts and 432 nested frame transitions "
          "against working_types.h and request_context.h.")
    print("Checked 92 fixed terminals, ASCII raw character rules and 4/6-digit scalar bands.")
    print("Lean compared seven temporal tags, 512 operator dispatches and 256 duration paths.")
    print("Checked graph ID boundaries, two SQL ELEMENTS bodies and 512 packed projections.")
    print("Checked 40200 numeric offsets, 16 scalar gates and 11 RESET spellings.")
    print("Lean compared ASCII admission and visibility, 100 private keys and reserved word lengths.")
    print("Lean compared 3072 ORDER cursor results and 192 anonymous path-array capacities against C.")
    print("Lean compared UTF-8 flag positions and 1030 flag reports against C.")
    print("Lean compared 30 type aliases, 85 field and 340 property specifications against C.")
    print("Lean compared 504 probe widths, 70 argument arrays, 162 child returns and 128 page scripts against C.")
    print("Lean compared 720 exact property signs and candidate selections against C.")
    print("Lean compared 2048 flat and 5184 nested assignment trials against C.")
    print("Lean compared 32768 ordered assignment programs in conversion and check-only modes against C.")
    print("Lean compared 2148 Boolean and 1260 character cast trials against C.")
    print("Lean compared 1296 set domain trials against C.")
    print("Lean compared 4096 output-owner and omission cases against C.")
    print("Lean compared 5632 signed LIST assignments against C and checked 75 SQL fragments.")
    print("Lean compared 4096 sequential assignment trials against C.")
    print("Lean compared 16 child layouts, 192 correlated EXISTS traces and 512 path lookups against C.")
    print("Lean compared 12288 resolved and 8192 wildcard edge implication decisions against C.")
    print("Lean compared 512 key lookups, 1600 endpoint shapes and 128 reference normalizations against C.")
    print("Lean compared 100 property type pairs, 15625 field scans and 2560 node implications against C.")
    print("Lean compared 1760 working table constructions, 512 result layouts and nine field limits against C.")
    print("Lean compared 1024 closed record amendments and 8192 binary searches against C.")
    print("Lean compared 5394 literal table headings, 26970 column lookups and 16384 exact field scales against C.")
    print("Lean compared 2304 nullability changes and round trips against C.")
    print("Lean compared 128 SELECT DISTINCT gates, 12 alias and 96 grouped key decisions, and one SQL assertion.")
    print("Lean compared 20 RETURN aliases and prefix and complete CASE behaviour for 720 simple and 720 searched inputs.")
    print("Lean compared 7 mode spellings, 35 edge checks, 6 NULL orders and 8 placement masks against C.")
    print("Lean compared 32 MATCH guards, 56 EXISTS thresholds and 392 page sizes against C.")
    print("Lean compared all 25 DISTINCT tag pairs and updates, and four Boolean equality pairs against C.")
    from check_rule_proofs import verify
    verify()
    from check_scalar_wire import verify as verify_scalar_wire
    verify_scalar_wire()
    from check_string_wire import verify as verify_string_wire
    verify_string_wire()
    from check_string_scan import verify as verify_string_scan
    verify_string_scan()
    from check_projected_refs import verify as verify_projected_refs
    verify_projected_refs()
    print(f"Checked {len(entries)} clause paths against XML and {len(annotations)} site masks in Lean.")


if __name__ == "__main__":
    main()
