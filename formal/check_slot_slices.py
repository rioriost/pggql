#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compare actual PostgreSQL evaluation of the emitted slices with Lean."""
import argparse
from collections import Counter
from pathlib import Path
import re
import subprocess

from check_sites import HERE, store_guard, store_observations

ORACLE = """import PggqlFormal
open PggqlFormal
namespace SliceTrials

def arrayText (strings : List String) := "{" ++ String.intercalate "," strings ++ "}"
def encode : SlotCell Nat → String
  | .inl none => "NULL"
  | .inl (some n) => toString n
  | .inr t => toString t

-- One row for each negative prefix, then every present list and NULL mask.
def fields (width : Nat) : List (List (FrameSlot Nat)) :=
  ((List.range width).map fun k => negativeSlots Nat k (width-k-1)) ++
    ((List.range (width+1)).flatMap fun n => (List.range (2^n)).map fun mask =>
      frameInput (width-n) (some ((List.range n).map fun i =>
        if mask.testBit i then none else some (10+i))))

def sample (total start count : Nat) (tagged : Bool) (child : List (FrameSlot Nat)) :=
  let neighbor := fun n => (some (some (some n)) : FrameSlot Nat)
  let xs := ((List.range start).map fun i => neighbor (30+i)) ++ child ++
    ((List.range (total-start-count)).map fun i => neighbor (60+i))
  let packet := slotPacket xs
  let answer := match slotProjection tagged packet total start count with
    | none => "N"
    | some vs => arrayText (vs.map encode)
  String.intercalate "|" [toString total, toString start, toString (start+count),
    toString tagged.toNat, arrayText (packet.map encode),
    arrayText (xs.map (fun x => toString (FrameSlot.tag x))),answer]

#eval show IO Unit from do
  for total in [1:6] do
    for start in [:total] do
      for stop in [start+1:total+1] do
        for tagged in [false,true] do
          for child in fields (stop-start) do
            IO.println (sample total start (stop-start) tagged child)
end SliceTrials
"""


def fragments(query):
    """Use the C output only after validating every fragment independently."""
    data = store_observations(query)
    store_guard(data)
    codes = iter(data[2:-4])
    result = {}
    for width in range(1, 6):
        tags = next(codes)
        for start in range(width):
            for end in range(start + 1, width + 1):
                for flag in (0, 1):
                    result[width, start, end, flag] = tags, next(codes)
    if next(codes, None) is not None:
        raise ValueError("unexpected trailing SQL fragments")
    return result


def oracle(rows):
    parts = {}
    expected = []
    for row in rows:
        width, start, end, flag, wire, tags, answer = row.split("|")
        key = tuple(map(int, (width, start, end, flag)))
        if not re.fullmatch(r"\{(?:-?\d+|NULL)(?:,(?:-?\d+|NULL))*\}", wire):
            raise ValueError("invalid slot vector")
        if wire.count(",") + 1 != 2 * key[0]:
            raise ValueError("invalid slot vector width")
        index = len(expected)
        parts.setdefault(key, []).append((index, wire))
        expected.append(f"SLOT|{index}|{tags}|{answer}")
    counts = Counter({(w, i, j, t): j - i + 2 ** (j - i + 1) - 1
                      for w in range(1, 6) for i in range(w)
                      for j in range(i + 1, w + 1) for t in (0, 1)})
    if counts != Counter({k: len(v) for k, v in parts.items()}):
        raise ValueError("incomplete slice trials")
    return parts, expected


def emit(probes, parts):
    if probes.keys() != parts.keys():
        raise ValueError("incomplete slice fragments")
    yield r"\set ON_ERROR_STOP 1"
    yield "SET search_path = pg_catalog;"
    yield "CREATE EXTENSION IF NOT EXISTS pg_gql;"
    for key, cases in parts.items():
        tags, value = probes[key]
        rows = ",\n".join(f"({i}, '{wire}'::int4[])" for i, wire in cases)
        yield f"""SELECT 'SLOT|' || id || '|' || prior::text || '|' ||
       CASE WHEN v IS NULL THEN 'N' ELSE ARRAY(
         SELECT gql._property_scalar_numeric(x, true)::int4
         FROM unnest(v) WITH ORDINALITY AS item(x, pos) ORDER BY pos
       )::text END
FROM (SELECT id, {value} AS v{tags}
      FROM (SELECT id, ARRAY(
               SELECT CASE WHEN x IS NULL THEN NULL::gql.property_scalar ELSE gql.pack_property_scalar(x) END
               FROM unnest(raw) WITH ORDINALITY AS item(x, pos) ORDER BY pos
             ) AS f FROM (VALUES {rows}) AS t(id,raw) OFFSET 0) AS source
      OFFSET 0) AS computed ORDER BY id;"""


def compare(expected, rows):
    observed = [s for s in rows if s.startswith("SLOT|")]
    if observed != expected:
        mismatch = next(((i, a, b) for i, (a, b) in enumerate(zip(expected, observed)) if a != b), None)
        raise ValueError(f"slice mismatch, {len(observed)} of {len(expected)} rows, first {mismatch}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sql", type=Path, help="write SQL for psql -XAtq")
    parser.add_argument("logs", nargs="*", type=Path, help="compare psql output with Lean")
    args = parser.parse_args()
    if not args.sql and not args.logs:
        parser.error("provide --sql FILE or a psql log")
    rows = subprocess.check_output(["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
                                   cwd=HERE, input=ORACLE, text=True)
    parts, expected = oracle(rows.splitlines())
    if args.sql:
        code = emit(fragments(HERE.parent / "src/query"), parts)
        args.sql.write_text("\n".join(code) + "\n")
        print(args.sql, len(expected), "slice trials generated")
    for log in args.logs:
        compare(expected, log.read_text().splitlines())
        print(log, len(expected), "slice trials agree with Lean")


if __name__ == "__main__":
    main()
