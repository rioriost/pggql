#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check selection of assignment branches for fixed CASE alternatives."""
import argparse
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def planner(source):
    pieces = []
    for result, name in ((r"const GqlConstructorItem \*", "last_frame_leaf"),
                         ("int", "last_frame_column"),
                         (r"const GqlScalarExpr \*", "merge_frame_fields"),
                         (r"const GqlScalarExpr \*", "fixed_frame_chain"),
                         ("int", "primary_frame_width"), ("int", "fixed_frame_padding"),
                         ("void", "emit_frame_padding"), ("bool", "emit_framed_store")):
        matches = re.findall(r"^static " + result + r"\n" + name + r"\([^;{]*\)\n\{.*?^\}",
                             source, re.M | re.S)
        if len(matches) != 1:
            raise ValueError("review fixed CASE planner " + name)
        pieces.extend(matches)
    return "\n".join(pieces) + "\n"


def run_planner(source):
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "fixed_planner.h").write_text(planner(source))
        exe = work / "cases"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-Wall", "-Wextra",
                        "-Werror", "-I", str(work), str(HERE / "fixed_cases.c"), "-o", str(exe)], check=True)
        return subprocess.check_output([str(exe)], text=True).splitlines()


ORACLE = """import PggqlFormal
open PggqlFormal
namespace FixedTrials

def classes (first : Nat) : Nat → FixedCases Nat
  | 0 => .pair first (first+1)
  | n+1 => .more first (classes (first+1) n)

def trial (n code : Nat) : String :=
  let input := classes 0 (n-2)
  let output := classes 0 (n-3)
  let width := fun i => 1 + code / (3^i) % 3
  let target := fun i => if n > 2 && i == n-1 then 0 else i
  let stored := fun i => 4 - width i
  let digits := fun (f : Nat → Nat) => String.join ((List.range n).map fun i => toString (f i))
  let winner := fun i => input.dispatch width (input.size width i)
  String.intercalate "|" [toString n,toString code,digits (input.size width),digits winner,
    digits (fun i => stored (target (winner i))),
    digits (fun i => output.padding stored (target (winner i)))]

#eval show IO Unit from do
  for n in [2:6] do
    for code in [:3^n] do
      IO.println (trial n code)
end FixedTrials
"""


def template(sizes, selected, widths, padding):
    sql = "(CASE WHEN gql._check_assignment(f,true,false) IS NULL THEN NULL::gql.property_scalar[]"
    for i, size in enumerate(sizes):
        sql += f" WHEN pg_catalog.cardinality(f) = {size} THEN " if i + 1 < len(sizes) else " ELSE "
        sql += f"pg_temp.route_arm(expected,{selected[i]},{widths[i]})"
        if padding[i] != "0":
            sql += (" OPERATOR(pg_catalog.||) pg_catalog.array_fill(NULL::gql.property_scalar, "
                    f"ARRAY[{padding[i]}])")
    return sql + " END)"


def compare_programs(actual, oracle):
    keys = [(n, code) for n in range(2, 6) for code in range(3 ** n)]
    if len(oracle) != len(keys) or len(actual) != len(keys):
        raise ValueError("incomplete fixed CASE programs")
    probes = []
    expected = []
    for k, ((n, code), row, observed) in enumerate(zip(keys, oracle, actual)):
        count, mask, sizes, selected, widths, padding = row.split("|")
        if ((count, mask) != (str(n), str(code)) or selected != "01234"[:n]
                or len(set(sizes)) != n or not re.fullmatch(f"[1-7]{{{n}}}", sizes)
                or not re.fullmatch(f"[1-3]{{{n}}}", widths)
                or not re.fullmatch(f"[0-6]{{{n}}}", padding)):
            raise ValueError("invalid fixed CASE oracle")
        head, sql = observed.split("|(", 1)
        sql = "(" + sql
        if head != f"{n}|{code}|{sizes}" or sql != template(sizes, selected, widths, padding):
            raise ValueError(f"unexpected fixed CASE output for {n}, {code}")
        expected.append(f"CASE|{k}|-1|N")
        for pos in range(n):
            result = [selected[pos]] * int(widths[pos]) + ["NULL"] * int(padding[pos])
            expected.append(f"CASE|{k}|{pos}|{{" + ",".join(result) + "}")
        probes.append((sizes, sql))
    return probes, expected


def checked():
    source = (HERE.parent / "src/query/plan.c").read_text()
    rows = subprocess.check_output(["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
                                   cwd=HERE, input=ORACLE, text=True).splitlines()
    return compare_programs(run_planner(source), rows)


def emit(probes):
    yield r"""\set ON_ERROR_STOP 1
SET search_path = pg_catalog;
CREATE EXTENSION IF NOT EXISTS pg_gql;
CREATE OR REPLACE FUNCTION pg_temp.route_arm(expected int4, chosen int4, width int4)
RETURNS gql.property_scalar[] LANGUAGE plpgsql AS $test$
BEGIN
    IF expected IS DISTINCT FROM chosen THEN
        RAISE EXCEPTION 'unexpected CASE branch %, expected %', chosen, expected;
    END IF;
    RETURN array_fill(gql.pack_property_scalar(chosen), ARRAY[width]);
END
$test$;"""
    for k, (sizes, sql) in enumerate(probes):
        rows = [f"({i},array_fill(NULL::gql.property_scalar, ARRAY[{n}]))" for i, n in enumerate(sizes)]
        rows.append("(-1,NULL::gql.property_scalar[])")
        yield f"""SELECT 'CASE|{k}|' || expected || '|' ||
       CASE WHEN result IS NULL THEN 'N' ELSE ARRAY(
          SELECT gql._property_scalar_numeric(x,true)::int4
          FROM unnest(result) WITH ORDINALITY AS el(x,pos) ORDER BY pos
       )::text END
FROM (SELECT expected, {sql} AS result
      FROM (VALUES {','.join(rows)}) AS t(expected,f) OFFSET 0) AS assigned
ORDER BY expected;"""


def compare(expected, rows):
    observed = [s for s in rows if s.startswith("CASE|")]
    if observed != expected:
        mismatch = next(((a, b) for a, b in zip(expected, observed) if a != b), None)
        raise ValueError(f"CASE mismatch, {len(observed)} of {len(expected)} rows, first {mismatch}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sql", type=Path, help="write SQL for psql -XAtq")
    parser.add_argument("logs", nargs="*", type=Path, help="compare psql output with Lean")
    args = parser.parse_args()
    probes, expected = checked()
    print(len(probes), "fixed CASE programs agree with Lean")
    if args.sql:
        args.sql.write_text("\n".join(emit(probes)) + "\n")
        print(args.sql, len(expected), "CASE trials generated")
    for log in args.logs:
        compare(expected, log.read_text().splitlines())
        print(log, len(expected), "CASE trials agree with Lean")


if __name__ == "__main__":
    main()
