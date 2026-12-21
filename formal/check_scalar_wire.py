#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Verify the required BOOLEAN, regular INTEGER and FLOAT storage frames."""

import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent

MODEL = """
import PggqlFormal
open PggqlFormal

namespace CheckedScalarWire

def booleanCases (size : Nat) : String :=
  String.ofList ((List.range 256).map fun octet =>
    let frame := (0x11 : UInt8) :: (UInt8.ofNat octet :: [0,0]).take size
    match RequiredPropertyWire.read frame with
    | some (.boolean true) => 'T'
    | some (.boolean false) => 'F'
    | _ => '-')

def integerCases (lead : Nat) : String :=
  String.join ([0,1,0x003c5a69,0x00ffffff].flatMap fun suffix =>
    let frame := wordBytes (lead * 16777216 + suffix) ++ [0,0]
    (List.range 7).map fun size =>
      match RequiredPropertyWire.read (0x12 :: frame.take size) with
      | some (.regularInteger x) => toString x ++ ";"
      | _ => "-")

def floatCases (sign chunk : Nat) : String :=
  String.ofList ((List.range 64).flatMap fun i =>
    [0,1,0x000a55aa55aa55aa,0x000fffffffffffff].map fun fraction =>
      let bits := sign * 9223372036854775808 + (chunk * 64 + i) * 4503599627370496 + fraction
      match RequiredPropertyWire.read (0x13 :: floatWireBytes bits) with
      | some (.approximate x) => if x == bits then '1' else 'x'
      | _ => '0')
"""


def production_body(source, name):
    """Use a production body and fail if its source boundary is ambiguous."""
    functions = re.findall(
        rf"^[a-zA-Z *]+\n{name}\([^;{{]*\)\n\{{\n.*?^\}}",
        source,
        re.M | re.S,
    )
    if len(functions) != 1:
        raise ValueError(f"could not identify the production body for {name}")
    return functions[0]


def production_codec(source, *, string=False):
    names = ("gql_pack_property_scalar", "gql_property_scalar_view")
    if string:
        names = ("gql_property_string_length", *names)
    return "\n".join(production_body(source, name) for name in names) + "\n"


def compiled_observations(src=HERE.parent / "src"):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "scalar_codec.h").write_text(production_codec((src / "record.c").read_text()))
        binary = work / "scalar_codec"
        subprocess.run(
            [*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
             "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(src),
             str(HERE / "scalar_wire.c"), "-o", str(binary)],
            check=True,
        )
        return subprocess.check_output([str(binary)], text=True)


def lean_guards(observed):
    rows = observed.splitlines()
    if len(rows) != 321:
        raise ValueError("expected observations for one Boolean, 256 INTEGER and 64 FLOAT rows")
    booleans, integers, floats = rows[0], rows[1:257], rows[257:]
    if not re.fullmatch("[TF-]{1024}", booleans):
        raise ValueError("invalid Boolean storage observations")
    if any(not re.fullmatch("[-0-9;]+", row) for row in integers):
        raise ValueError("invalid INTEGER storage observations")
    if any(not re.fullmatch("[01]{256}", row) for row in floats):
        raise ValueError("invalid FLOAT storage observations")
    guards = [
        f'#guard booleanCases {n} == "{booleans[256*n:256*(n+1)]}"'
        for n in range(4)
    ]
    guards += [f'#guard integerCases {n} == "{row}"' for n, row in enumerate(integers)]
    guards += [f'#guard floatCases {n//32} {n%32} == "{row}"' for n, row in enumerate(floats)]
    return MODEL + "\n".join(guards) + "\nend CheckedScalarWire\n"


def verify(src=HERE.parent / "src"):
    subprocess.run(
        ["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
        input=lean_guards(compiled_observations(src)),
        cwd=HERE,
        text=True,
        check=True,
    )
    print("Lean compared 1,024 BOOLEAN frames, 7,168 INTEGER frames and 16,384 FLOAT bit patterns against C.")


if __name__ == "__main__":
    verify()
