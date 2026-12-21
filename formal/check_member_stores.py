#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Execute C-generated structured member programs and compare with Lean."""
import argparse
from pathlib import Path
import re
import subprocess

from check_sites import HERE, member_fragments, store_observations


ORACLE = """import PggqlFormal
open PggqlFormal
namespace MemberTrials

-- A present record has two fields. Zero present fields gives the
-- all-NULL record, which is distinct from a missing record.
def records : List (Option (Option Nat)) :=
  [none,some none,some (some 1),some (some 2),some (some 3)]

def inputs := [[]] ++ records.map (fun x => [x]) ++
  records.flatMap (fun x => records.map (fun y => [x,y]))

def stage (mode : Nat) : MemberStage Nat :=
  ⟨1+mode%2, mode.testBit 1, fun x =>
    if mode.testBit 2 && x != some 3 then .error "22004" else .ok x⟩

def showTags (xs : List (FrameSlot Nat)) : String :=
  let tag := fun x => if FrameSlot.tag x > 0 then "16" else toString x.tag
  "{" ++ String.intercalate "," (xs.flatMap fun x => [tag x,tag x]) ++ "}"

def sample (xs : List (Option (Option Nat))) (a b : Nat) : String :=
  let row := memberRows xs (2-xs.length)
  let payload := row.flatMap fun x =>
    let mask := x.join.join.getD 0
    [if mask.testBit 0 then "1" else "NULL",if mask.testBit 1 then "1" else "NULL"]
  let result := match storeSteps MemberStage.run [stage a,stage b] row with
    | .ok ys => showTags ys
    | .error e => e
  String.intercalate "|" [showTags row,"{" ++ String.intercalate "," payload ++ "}",
    toString a,toString b,result]

#eval show IO Unit from do
  for xs in inputs do
    for a in [:8] do
      for b in [:8] do
        IO.println (sample xs a b)
end MemberTrials
"""


def oracle(rows):
    cases = []
    expected = []
    seen = set()
    for i, row in enumerate(rows):
        tags, payload, a, b, answer = row.split("|")
        if (not re.fullmatch(r"\{(?:-1,-1|0,0|16,16),(?:-1,-1|0,0|16,16)\}", tags)
                or not re.fullmatch(r"\{(?:NULL|1)(?:,(?:NULL|1)){3}\}", payload)
                or not re.fullmatch(r"[0-7]{2}", a + b) or len(a) != 1):
            raise ValueError("invalid structured member input")
        seen.add((tags, payload, a, b))
        cases.append(f"({i},'{tags}'::int4[],'{payload}'::int4[],{a},{b})")
        expected.append(f"MEMBER|{i}|{answer}")
    if len(cases) != 31 * 8 * 8 or len(seen) != len(cases):
        raise ValueError("incomplete member trials")
    return cases, expected


def emit(data, cases):
    branches = "\n".join(f"WHEN {mode} THEN ARRAY[{program}]"
                         for mode, program in enumerate(member_fragments(data)))
    rows = ",\n".join(cases)
    return r"""\set ON_ERROR_STOP 1
SET search_path = pg_catalog;
CREATE EXTENSION IF NOT EXISTS pg_gql;
""" + f"""
CREATE OR REPLACE FUNCTION pg_temp.member_trial(incoming int4[], payload int4[], a int4, b int4)
RETURNS text LANGUAGE plpgsql AS $test$
DECLARE
    stage int4;
    state_tags int4[] := incoming;
    program int4[];
BEGIN
    FOREACH stage IN ARRAY ARRAY[a,b] LOOP
        SELECT CASE stage {branches} END INTO STRICT program
        FROM (SELECT state_tags AS prior, payload[1] AS c0, payload[2] AS c1,
                     payload[3] AS c2, payload[4] AS c3) AS typed_inputs;
        SELECT assigned.tags INTO STRICT state_tags
        FROM gql._assign_tree(ARRAY[NULL,NULL,NULL,NULL]::gql.property_scalar[],program) AS assigned;
    END LOOP;
    RETURN state_tags::text;
EXCEPTION WHEN SQLSTATE '22004' OR SQLSTATE '2202F' THEN
    RETURN SQLSTATE;
END
$test$;
SELECT 'MEMBER|' || id || '|' || pg_temp.member_trial(tags,payload,a,b)
FROM (VALUES {rows}) AS t(id,tags,payload,a,b) ORDER BY id;
"""


def compare(expected, rows):
    observed = [s for s in rows if s.startswith("MEMBER|")]
    if observed != expected:
        mismatch = next(((a, b) for a, b in zip(expected, observed) if a != b), None)
        raise ValueError(f"member mismatch, {len(observed)} of {len(expected)} rows, first {mismatch}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sql", type=Path, help="write SQL for psql -XAtq")
    parser.add_argument("logs", nargs="*", type=Path, help="compare psql output with Lean")
    args = parser.parse_args()
    if not args.sql and not args.logs:
        parser.error("provide --sql FILE or a psql log")
    rows = subprocess.check_output(["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
                                   cwd=HERE, input=ORACLE, text=True)
    cases, expected = oracle(rows.splitlines())
    if args.sql:
        data = store_observations(HERE.parent / "src/query", members_only=True)
        args.sql.write_text(emit(data, cases))
        print(args.sql, len(expected), "member trials generated")
    for log in args.logs:
        compare(expected, log.read_text().splitlines())
        print(log, len(expected), "member trials agree with Lean")


if __name__ == "__main__":
    main()
