#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Verify the STRING property wire format, optionally using a real PostgreSQL UTF-8 verifier."""

import argparse
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

from check_scalar_wire import HERE, production_codec

PG_WRAPPER = """
#include "postgres_fe.h"
#include "mb/pg_wchar.h"

int
verify_utf8(const char *data, int length)
{
    return pg_encoding_verifymbchar(PG_UTF8, data, length);
}
"""

MODEL = """
import PggqlFormal
open PggqlFormal

namespace CheckedStringWire

def code (bytes : Array UInt8) : Char :=
  Char.ofNat ((rawStringPropertyLength (ByteArray.mk bytes) + 49).toNat)

def short (a : UInt8) : String :=
  String.ofList (code #[a] :: (List.range 256).map fun b => code #[a,UInt8.ofNat b])

def tail : List UInt8 := [0,0x7f,0x80,0xbf,0xc0,0xff]
def second : List UInt8 := [0,0x41,0x7f,0x80,0x8f,0x90,0x9f,0xa0,0xbf,0xc0,0xc2,0xed,0xf4,0xff]

def longer (a : UInt8) : String :=
  String.ofList (second.flatMap fun b => tail.flatMap fun c =>
    code #[a,b,c] :: tail.map fun d => code #[a,b,c,d])

def repeatAndBadEnd (width : Nat) : String :=
  let m := stringPropertyLimit
  let count := fun n : Nat => if width * n > 4 * m then m + 1 else n
  String.join ([m - 1,m,m + 1].map fun n => toString (count n) ++ ",") ++
    toString (if width * m + 1 > 4 * m then (m + 1 : Int) else -1)

def scalarCounts : List Nat :=
  [0x80,0x800 - 0x80,0x10000 - 0x800 - (0xe000 - 0xd800),0x110000 - 0x10000]

def samples : List Char := [Char.ofNat 0,'y',Char.ofNat 0x301,Char.ofNat 0x20ac,Char.ofNat 0x10ffff]
def mixedPrefixLengths : String :=
  String.join (samples.zipIdx.map fun (c,n) =>
    toString (rawStringPropertyLength ((String.ofList (List.replicate n 'x' ++ [c])).toByteArray)) ++ ",")
"""


def postgres_options(pg_config, work):
    def pg(key):
        return subprocess.check_output([pg_config, key], text=True).strip()

    wrapper = work / "pg_utf8.c"
    wrapper.write_text(PG_WRAPPER)
    search = (Path(pg("--pkglibdir")), Path(pg("--libdir")))
    libraries = next(
        (directory for directory in search if (directory / "libpgcommon.a").is_file()), None
    )
    if libraries is None:
        raise ValueError("PostgreSQL server static libraries are required")
    return ["-DGQL_WIRE_POSTGRES", "-D_GNU_SOURCE",
            "-isystem", pg("--includedir"), "-isystem", pg("--includedir-server"),
            str(wrapper), str(libraries / "libpgcommon.a"), str(libraries / "libpgport.a")]


def compiled_observations(src, pg_config=None):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "scalar_codec.h").write_text(
            production_codec((src / "record.c").read_text(), string=True)
        )
        binary = work / "string_codec"
        postgres = postgres_options(pg_config, work) if pg_config else []
        subprocess.run(
            [*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
             "-Wall", "-Wextra", "-Werror", "-I", str(work), "-I", str(src),
             str(HERE / "string_wire.c"), *postgres, "-o", str(binary)],
            check=True,
        )
        return subprocess.check_output([str(binary)], text=True)


def lean_guards(observed):
    rows = observed.splitlines()
    if len(rows) != 520:
        raise ValueError("expected a scalar count, an empty value, 512 byte grids, and six boundary rows")
    scalars, empty = rows[:2]
    short, longer, boundaries, mixed = rows[2:258], rows[258:514], rows[514:519], rows[519]
    if (not re.fullmatch(r"[0-9]+(?:,[0-9]+){3}", scalars) or
            not re.fullmatch(r"-?[0-9]+", empty) or
            any(not re.fullmatch(r"[0-3]{257}", row) for row in short) or
            any(not re.fullmatch(r"[0-5]{588}", row) for row in longer) or
            any(not re.fullmatch(r"[0-9]+,[0-9]+,[0-9]+,-?[0-9]+", row) for row in boundaries) or
            not re.fullmatch(r"(?:[0-9]+,){5}", mixed)):
        raise ValueError("invalid STRING codec observations")
    guards = [f"#guard scalarCounts == [{scalars}]",
              f"#guard rawStringPropertyLength ByteArray.empty == {empty}"]
    guards += [f'#guard short {n} == "{row}"' for n, row in enumerate(short)]
    guards += [f'#guard longer {n} == "{row}"' for n, row in enumerate(longer)]
    guards += [f'#guard repeatAndBadEnd {width} == "{row}"'
               for width, row in zip((1,1,2,3,4), boundaries, strict=True)]
    guards.append(f'#guard mixedPrefixLengths == "{mixed}"')
    return MODEL + "\n".join(guards) + "\nend CheckedStringWire\n"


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
    print("C round-tripped 1,112,064 scalars. Lean checked the counts, 216,321 short payloads and 25 boundary probes.")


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
