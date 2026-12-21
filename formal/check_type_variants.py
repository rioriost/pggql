#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compare the extracted nullability switch with the Lean descriptor model."""

import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def variant_parts(query):
    """Use the production structure, constructors, copy contract body and tree walk."""
    declarations = (query / "query.h").read_text()
    blocks = []
    for kind, name in (("enum", "GqlBoundKind"), ("struct", "GqlTypeBounds"),
                       ("struct", "GqlValueType"), ("struct", "GqlTypeField")):
        matches = re.findall(rf"^typedef {kind} {name}\n\{{[^{{}}]*\}} {name};$",
                             declarations, re.M)
        if len(matches) != 1:
            raise ValueError(f"review variant declaration {name}")
        blocks.extend(matches)
    macros = re.findall(r"^#define GQL_TYPED_[A-Z_]+\s+[^\n]*(?<!\\)$",
                        declarations.replace("\\\n", ""), re.M)
    if len(macros) != 26:
        raise ValueError("review variant family definitions")
    blocks.extend(macros)

    parts = {
        "numeric_precision.h": ("floating_scale",),
        "working_types.h": ("gql_closed_record", "gql_material_row"),
        "descriptor_constructors.h": ("init_value_type", "gql_value_type",
                                      "gql_binding_table_type", "gql_numeric_type",
                                      "gql_type_field", "copy_nullable_descriptor"),
        "variant_members.h": ("nullable_union_members",),
        "descriptor_variant.h": ("gql_type_variant",),
        "working_state.h": ("gql_field_midpoint", "gql_field_narrow"),
        "descriptor_fields.h": ("gql_closed_field_type",),
        "projected_field_type.h": ("gql_projected_field_type",),
    }
    for file, names in parts.items():
        if file == "variant_members.h":
            blocks.append("GqlValueType *gql_type_variant(GqlValueType *type, bool nullable);")
        source = (query / file).read_text()
        for name in names:
            matches = re.findall(r"^[a-zA-Z0-9_ *]+\n" + name + r"\([^\n]*\)\n\{\n.*?^\}",
                                 source, re.M | re.S)
            if len(matches) != 1:
                raise ValueError(f"review variant function {name}")
            blocks.extend(matches)
    return "\n".join(blocks) + "\n"


def observe(query):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        (work / "variant_functions.h").write_text(variant_parts(query))
        exe = work / "variants"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-Wall", "-Wextra",
                        "-Werror", "-I", str(work), str(HERE / "variant_chain.c"), "-o", str(exe)],
                       check=True)
        return subprocess.check_output([str(exe)], text=True)


ORACLE = """
namespace CheckedTypeVariants
def flag (b : Bool) := if b then "1" else "0"
def term (tag : String) (nullable : Bool) : VariantTree String :=
  .node tag nullable false [] []
def terminal (seed : Nat) (nullable : Bool) :=
  term (["b","d","f","a","z","s"][seed % 6]?.getD "?") nullable
def record (nullable : Bool) (v : VariantTree String)
    (other : Option (VariantTree String) := none) : VariantTree String :=
  .node "r" nullable false [] (other.toList ++ [v])
def vertex (v : VariantTree String) (nullable : Bool) : VariantTree String :=
  .node "n" nullable false [] [record false v]
def tree (seed : Nat) (nullable : Bool) : Nat → VariantTree String
  | 0 => terminal seed nullable
  | depth + 1 =>
    let slot := seed % 8
    let v := tree (seed / 2 + 3 * (depth + 1)) (if slot == 2 then nullable else !nullable) depth
    match slot with
    | 0 => .node "l" nullable false [] [v]
    | 1 => record nullable v (some (term "b" false))
    | 2 => .node "u" nullable true [v, term "d" nullable] []
    | 3 => vertex v nullable
    | 4 => .node "e" nullable false []
        [record false (term "s" true),vertex (term "d" false) false,vertex v false]
    | 5 => .node "g" nullable false [vertex v false,vertex (term "f" false) false] []
    | 6 => .node "t" nullable false [] [record false v]
    | _ => record nullable v (some (term "a" true))
def emit : VariantTree String → String
  | .node tag n _ members retained =>
    tag ++ flag n ++ "(" ++ String.join (members.attach.map fun m => emit m.val) ++ ":" ++
      String.join (retained.attach.map fun m => emit m.val) ++ ")"
termination_by t => sizeOf t
decreasing_by all_goals simp_wf; have lt := List.sizeOf_lt_of_mem m.property; omega
def trial (depth seed : Nat) (start stop : Bool) :=
  let t := tree seed start depth
  let x := t.change stop
  let y := x.change start
  emit t ++ "|" ++ emit x ++ "|" ++ emit y ++ ";"
def batch (depth : Nat) := String.join ((List.range 64).flatMap fun seed =>
  [false,true].flatMap fun start => [false,true].map (trial depth seed start))
def projectionTree (mask : Nat) : Nat → ConstructedType
  | 0 =>
    let t := ConstructedType.scalar .decimalType
    if mask % 2 == 1 then .nullable t else t
  | depth + 1 =>
    let t := ConstructedType.record [("aux",.scalar .boolType),("v",projectionTree mask depth)]
    if (mask / (2 ^ (depth + 1))) % 2 == 1 then .nullable t else t
def projectionFlag (mask : Nat) : Char :=
  match selectedFieldTypePath (List.replicate 8 "v") (projectionTree mask 8) with
  | some (.nullable (.scalar .decimalType)) => '1'
  | some (.scalar .decimalType) => '0'
  | _ => 'x'
def projectionBatch := String.ofList ((List.range 512).map projectionFlag)
"""


def variant_guard(data):
    """Reject missing runs and characters that could alter the Lean test."""
    lines = data.splitlines()
    if len(lines) != 10 or any(len(s) > 500000 or s.count(";") != 256 or
                               s.count("|") != 512 or not re.fullmatch(r"[bdfazslrnegut01():|;]+", s)
                               for s in lines[:9]):
        raise ValueError("invalid descriptor variant observation")
    if not re.fullmatch(r"[01]{512}", lines[9]):
        raise ValueError("invalid field projection observation")
    return (ORACLE + "\n".join(f'#guard batch {d} == "{value}"'
                                for d, value in enumerate(lines[:9]))
            + f'\n#guard projectionBatch == "{lines[9]}"\nend CheckedTypeVariants\n')


def main():
    query = HERE.parent / "src/query"
    guard = "import PggqlFormal\nopen PggqlFormal\n" + variant_guard(observe(query))
    subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
                   cwd=HERE, input=guard, text=True, check=True)
    print("Lean compared 2304 nullability changes and round trips against C.")
    print("Lean compared 512 eight-field projected paths against C.")


if __name__ == "__main__":
    main()
