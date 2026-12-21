#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compare instrumented STRING loop cursors with Lean."""

import argparse
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

from check_scalar_wire import HERE, production_body
from check_string_wire import postgres_options

MODEL = """
import PggqlFormal
open PggqlFormal

namespace CheckedStringScan

def chunks : Array (Array UInt8) :=
  #[#[0x61],#[0],#[0xc2,0x80],#[0xe0,0xa0,0x80],#[0xf4,0x8f,0xbf,0xbf],
    #[0x65,0xcc,0x81],#[0x7f],#[0xf0,0x90,0x80,0x80]]

def tails : Array (Array UInt8) :=
  #[#[],#[0],#[0xc2],#[0xc0,0x80],#[0xed,0xa0,0x80],#[0xf4,0x90,0x80,0x80],
    #[0xff],#[0xe2,0x82],#[0xf0,0x9f,0x99],#[0xe0,0xa0,0x80],#[0,0x80],#[0xa0],
    #[0xc2,0x41],#[0xe0,0x80,0xff],#[0xf4,0x8f,0xbf,0xbf],#[0xc2,0x80,0xcc,0x81,0]]

def probe (n start tail : Nat) : ByteArray :=
  ByteArray.mk (((List.range n).foldl (fun bytes i => bytes ++ chunks[(start + i) % 8]!) #[])
    ++ tails[tail]!)

def emit (bytes : ByteArray) : String :=
  String.join ((stringScanCursors bytes).map fun cursor =>
    s!"{cursor.consumed}:{cursor.remaining}:{cursor.positions};") ++ s!"={stringScanReturn bytes}"

def shortGroup (length seed : Nat) : List String :=
  (List.range 16).map fun tail => emit (probe length seed tail)

def exhausted (count width : Nat) : String := s!"{count+1}:{count * width}:0:{count}={count}"

def boundaries : List String :=
  let n := stringPropertyLimit
  [exhausted (n-1) 1,exhausted n 1,exhausted (n+1) 1,exhausted (n*4) 1,exhausted n 4,
   s!"0:0:0:0={n+1}",s!"{n+3}:{n*4-1}:1:{n+2}=-1"]
"""


def observed_scanner(source):
    body = production_body(source, "gql_property_string_length")
    for anchor in ("\twhile (size != 0)\n\t{\n", "\treturn length;"):
        if body.count(anchor) != 1:
            raise ValueError("review STRING scanner observation points")
    return (
        body.replace("\twhile (size != 0)\n\t{\n",
                     "\twhile (size != 0)\n\t{\n\t\tobserve_cursor(data, size, length);\n")
        .replace("\treturn length;", "\tobserve_cursor(data, size, length);\n\treturn length;")
    )


def compiled_observations(src, pg_config=None):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "observed_string_scan.h").write_text(observed_scanner((src / "record.c").read_text()))
        binary = work / "string_scan"
        postgres = postgres_options(pg_config, work) if pg_config else []
        subprocess.run(
            [*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
             "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(src),
             str(HERE / "string_scan.c"), *postgres, "-o", str(binary)],
            check=True,
        )
        return subprocess.check_output([str(binary)], text=True)


def lean_guards(observed):
    rows = observed.splitlines()
    if len(rows) != 1031:
        raise ValueError("expected 1,024 STRING scan traces and seven boundary results")
    short, boundaries = rows[:1024], rows[1024:]
    if any(not re.fullmatch(r"(?:[0-9]+:[0-9]+:[0-9]+;)+=-?[0-9]+", row) for row in short):
        raise ValueError("invalid STRING scan trace")
    if any(not re.fullmatch(r"[0-9]+:[0-9]+:[0-9]+:[0-9]+=-?[0-9]+", row) for row in boundaries):
        raise ValueError("invalid STRING scan boundary result")

    def literals(lines):
        return "[" + ",".join(f'"{line}"' for line in lines) + "]"

    guards = [
        f"#guard shortGroup {group//8} {group%8} == {literals(short[16*group:16*(group+1)])}"
        for group in range(64)
    ]
    guards.append(f"#guard boundaries == {literals(boundaries)}")
    return MODEL + "\n".join(guards) + "\nend CheckedStringScan\n"


def verify(observed=None, src=HERE.parent / "src", pg_config=None):
    if observed is None:
        observed = compiled_observations(src, pg_config)
    subprocess.run(
        ["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
        input=lean_guards(observed),
        cwd=HERE,
        text=True,
        check=True,
    )
    print("Lean compared 1,024 complete STRING scan traces and seven boundary results against C.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pg-config", help="link to this server's UTF-8 verifier")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--emit", action="store_true", help="emit C observations without running Lean")
    action.add_argument("--compare", type=Path, help="compare observations collected on another host")
    args = parser.parse_args()
    if args.emit:
        sys.stdout.write(compiled_observations(HERE.parent / "src", args.pg_config))
    elif args.compare:
        verify(args.compare.read_text())
    else:
        verify(pg_config=args.pg_config)


if __name__ == "__main__":
    main()
