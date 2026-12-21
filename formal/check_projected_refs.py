#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check fixed constructor projection and dispatch against the planner's C."""

import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

from check_scalar_wire import HERE, production_body

MODEL = """
import PggqlFormal
open PggqlFormal

namespace CheckedProjectedRefs

def gateLeaf (n : Nat) : ProjectedLeafInfo :=
  let families : Array (Option ScalarType) :=
    #[some .int32Type,some .float64Type,some .stringType,some .dateType,none,none,
      some .bytesType,some .float64Type,none,none,some .timeType,some .nullType]
  ⟨if n == 4 then some ⟨42,.node⟩ else if n == 5 then some ⟨42,.edge⟩ else none,
    families[n]!, n == 7 || n == 9⟩

def gates (a : Nat) : String :=
  String.ofList ((List.range 12).flatMap fun b => (List.range 12).map fun c =>
    if fixedProjectionEligible ([a,b,c].map gateLeaf) then '1' else '0')

def step (s : ProjectionStep) : String :=
  match s with
  | .field name => ", '" ++ name ++ "'"
  | .index idx => ", '" ++ toString idx ++ "'"
def slot (col : Nat) (path : ProjectionPath) : String :=
  "NULLIF(pg_catalog.jsonb_extract_path(raw.v" ++ String.join (path.map step) ++
    "), 'null'::pg_catalog.jsonb) AS c" ++ toString col
def paths : List String :=
  [String.intercalate ", " [slot 0 [.field "a"],slot 1 [.field "b",.index 0],
    slot 2 [.field "b",.index 1,.field "x"]],
   String.intercalate ", " [slot 1 [.index 0],slot 2 [.index 1,.field "x"]]]

def masks : Array Nat := #[2,8,64,16,1024,2048]
def sourceFamilies : Array ScalarType := #[.int32Type,.float64Type,.dateType,.stringType]
def bit (b : Bool) := if b then "1" else "0"
def projectedFamilyCases (mask : Nat) (nullable : Bool) : String :=
  String.join (([⟨none,1⟩,⟨some false,31⟩,⟨some true,31⟩,⟨some false,64⟩,
    ⟨some true,2^15⟩,⟨some true,2^18⟩] : List (FixedProjectionFrameSlot Bool)).map fun slot =>
    bit (testFixedProjectedFamily slot nullable id mask))

def dispatch (mode producer value target : Nat) (nullable : Bool) : String :=
  let mask := masks[target]!
  let lookupGraph := 17 + producer
  if mode == 0 then
    if value < 4 then
      let family := sourceFamilies[value]?.getD .incompatible
      let route :=
        if projectionTemporal family then "T" ++ bit (value == target)
        else if family == .float64Type then "A" else "N"
      s!"J:{masks[value]!}:{mask}:{bit nullable}:{route}"
    else
      s!"R:{lookupGraph}:{masks[value]!}:{mask}:{bit nullable}"
  else if mode == 1 then
    s!"F:{mask}:{bit nullable}"
  else if mode == 2 then
    s!"T:{lookupGraph}:{mask}:{bit nullable}"
  else
    s!"P:{mode}:{mask}:{projectedFamilyCases mask nullable}"

def dispatchGroup (mode producer : Nat) : List String :=
  (List.range 6).flatMap fun value => (List.range 6).flatMap fun target =>
    [false,true].map (dispatch mode producer value target)
"""


def exactly_one(pattern, source):
    matches = re.findall(pattern, source, re.M | re.S)
    if len(matches) != 1:
        raise ValueError(f"review projected constructor source: {pattern[:100]}")
    return matches[0]


def extracted_fragments(query):
    plan = (query / "plan.c").read_text()
    header = (query / "query.h").read_text()
    families = exactly_one(r"^#define GQL_TYPED_BOOL\b.*?^#define GQL_TYPED_ANY\b[^\n]*", header)
    assignable = exactly_one(r"^#define GQL_ASSIGNABLE_SCALARS\b[^\n]*", plan)
    projection = production_body(plan, "emit_projected_reference_test")
    gate = exactly_one(
        r"(^\tforeach\(cell, leaves\).*?^\tif \(!known_reference\)\n\t\{.*?^\t\})\n\tinputs = ",
        projection,
    )
    gate = (
        "static bool\nprojected_leaf_gate(List *leaves)\n{\n"
        "\tListCell *cell;\n\tbool known_reference = false;\n"
        + gate + "\n\treturn true;\n}\n"
    )
    classify = production_body(plan, "emit_json_type_test")
    approximate = exactly_one(
        r"(^\tif \(declared && declared->family == GQL_TYPED_FLOAT\)\n\t\tapproximate = (?:true|false);)",
        classify,
    )
    temporal_and_json = exactly_one(
        r"(^\tif \(declared && declared->family != GQL_TYPED_ANY\b.*?)(?=^\t/\* Evaluate the operand once)",
        classify,
    )
    scalar = (
        "static void\nemit_projected_scalar_body(StringInfo sql, uint32 mask, bool nullable,"
        " bool approximate, GqlValueType *declared)\n{\n"
        "\tconst char *null_sql = nullable ? \"true\" : \"false\";\n"
        + approximate + "\n" + temporal_and_json
        + '\tappendStringInfoString(sql, " END");\n}\n'
    )
    paths = "\n".join(
        production_body(plan, name)
        for name in ("fixed_reference_leaf", "emit_projected_leaves", "emit_choice_reference",
                     "emit_typed_item")
    )
    return {"projected_families.h": families + "\n" + assignable,
            "projected_paths.h": paths + "\n" + gate, "projected_scalar_body.h": scalar}


def compiled_observations(query):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for file, source in extracted_fragments(query).items():
            (work / file).write_text(source + "\n")
        exe = work / "projected_refs"
        subprocess.run(
            [*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
             "-Wall", "-Wextra", "-Werror", "-I", str(work),
             str(HERE / "projected_refs.c"), "-o", str(exe)],
            check=True,
        )
        return subprocess.check_output([str(exe)], text=True)


def typed_dispatch(sql):
    framed = re.fullmatch(
        r"CASE WHEN typed_inputs\.c0 IS NULL THEN (true|false) WHEN \(typed_inputs\.tags\[1\] & 31\)"
        r" <> 0 THEN COALESCE\(gql\._scalar_is_typed\(typed_inputs\.c0, (\d+)\), false\)"
        r" ELSE \(typed_inputs\.tags\[1\] & (\d+)\) <> 0 END", sql,
    )
    direct = re.fullmatch(
        r"CASE WHEN typed_inputs\.c0 IS NULL THEN (true|false) "
        r"WHEN \(\(typed_inputs\.c0 OPERATOR\(pg_catalog\.->>\) 0\)::pg_catalog\.int4 & 31\) <> 0 "
        r"THEN COALESCE\(gql\._scalar_is_typed\("
        r"\(typed_inputs\.c0 OPERATOR\(pg_catalog\.->>\) 1\)::gql\.property_scalar, (\d+)\), false\)"
        r" ELSE \(\(typed_inputs\.c0 OPERATOR\(pg_catalog\.->>\) 0\)::pg_catalog\.int4 & (\d+)\) <> 0 END",
        sql,
    )
    if framed or direct:
        nullable, scalar_mask, temporal_mask = (framed or direct).groups()
        if scalar_mask != temporal_mask:
            raise ValueError("projected predicate uses different masks for scalar and temporal dispatch")
        mode = 3 if framed else 4
        temporal = "".join("1" if int(temporal_mask) & tag else "0" for tag in (64, 1 << 15, 1 << 18))
        return f"P:{mode}:{scalar_mask}:{int(nullable == 'true')}01{temporal}"
    scalar = re.fullmatch(
        r"\(SELECT JSON\((\d+),(\d+),([01])\):(.+) FROM \(SELECT typed_inputs\.c0 AS v OFFSET 0\) AS typed_test\)",
        sql,
    )
    if scalar:
        family, mask, nullable, predicate = scalar.groups()
        numeric = re.search(r"WHEN 'number' THEN CASE WHEN (true|false) THEN 8\b", predicate)
        temporal = re.fullmatch(
            r"CASE WHEN .* THEN (true|false) ELSE (true|false) END", predicate
        )
        if numeric:
            route = "A" if numeric[1] == "true" else "N"
        elif temporal:
            route = "T" + ("1" if temporal[2] == "true" else "0")
        else:
            raise ValueError("invalid fixed scalar predicate")
        return f"J:{family}:{mask}:{nullable}:{route}"
    reference = re.fullmatch(
        r"\(SELECT \(NULLABLE\(([01])\):REF\((\d+),(1024|2048),(\d+)\)\)::pg_catalog.bool "
        r"FROM \(SELECT typed_inputs\.c0 AS operand\) AS simple_case\)", sql
    )
    if reference:
        nullable, graph, kind, mask = reference.groups()
        return f"R:{graph}:{kind}:{mask}:{nullable}"
    start = re.fullmatch(
        r"CASE WHEN typed_inputs\.c0 IS NULL THEN (true|false) WHEN \(typed_inputs\.tags\[1\] & 31\)"
        r" <> 0 THEN gql\._scalar_is_typed\(typed_inputs\.frames\[1\], (\d+)\)(.*?)"
        r" ELSE \(typed_inputs\.tags\[1\] & (\d+)\) <> 0 END", sql
    )
    if not start or start[2] != start[4]:
        raise ValueError("invalid tagged projection predicate")
    nullable, mask, extra, _ = start.groups()
    flag = "1" if nullable == "true" else "0"
    if not extra:
        return f"F:{mask}:{flag}"
    ref = re.fullmatch(
        r" WHEN typed_inputs\.tags\[1\] = 1024 THEN \(SELECT REF\((\d+),1024,(\d+)\)"
        r" FROM \(SELECT typed_inputs\.c0 AS v\) AS gql_ref\)"
        r" WHEN typed_inputs\.tags\[1\] = 2048 THEN \(SELECT REF\((\d+),2048,(\d+)\)"
        r" FROM \(SELECT typed_inputs\.c0 AS v\) AS gql_ref\)", extra
    )
    if not ref or ref[1] != ref[3] or ref[2] != mask or ref[4] != mask:
        raise ValueError("invalid graph or kind dispatch for a tagged element")
    return f"T:{ref[1]}:{mask}:{flag}"


def projected_reference_guard(observed):
    rows = observed.splitlines()
    if len(rows) != 1094 or any(not re.fullmatch(r"[01]{144}", row) for row in rows[:12]):
        raise ValueError("invalid projected constructor witness count")
    gates, paths, dispatch = rows[:12], rows[12:14], list(map(typed_dispatch, rows[14:]))
    guards = [f'#guard gates {n} == "{row}"' for n, row in enumerate(gates)]
    guards.append(f"#guard paths == {json.dumps(paths)}")
    guards += [
        f"#guard dispatchGroup {group//3} {group%3} == {json.dumps(dispatch[group*72:(group+1)*72])}"
        for group in range(15)
    ]
    return MODEL + "\n".join(guards) + "\nend CheckedProjectedRefs\n"


def verify(query=HERE.parent / "src/query"):
    subprocess.run(
        ["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
        input=projected_reference_guard(compiled_observations(query)), cwd=HERE, text=True, check=True,
    )
    print("Lean compared 1,728 projected leaf gates, two layouts and 1,080 constructor dispatches against C.")


if __name__ == "__main__":
    verify()
