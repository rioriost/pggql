#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check individual ISO GQL rule statements and their reviewed C links."""

import argparse
import csv
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent

# Each record supplies the exact proposition expected from the theorem.
# The propositions use the model's vocabulary.
RULES = (
    ("4.17.3:D6", "PggqlFormal.assignment_check_null_policy",
     "Null input given an explicit destination flag for the runtime guard", "assignment_check_status",
     "∀ (t : PlainType) (compatible : Option Bool), "
     "assignmentCheckStatus true compatible (some (!t.nullable)) = AssignmentCheckStatus.accepted ↔ t.nullable"),
    ("4.17.4.1:D2", "PggqlFormal.nullability_alignment",
     "Both source and target nullability flags", "gql_nullability_aligned",
     "∀ source target : Bool, nullAligned source target ↔ "
     "source = target ∨ (source = false ∧ target = true)"),
    ("4.17.4.1:D3", "PggqlFormal.declared_site_nullability",
     "An existing descriptor with a nullability indication", "",
     "∀ b : Bool, siteNullable (some b) = b"),
    ("4.17.4.1:D4", "PggqlFormal.unmarked_site_material",
     "An existing descriptor without a nullability indication", "",
     "siteNullable none = false"),
    ("4.17.4.2:D1", "PggqlFormal.required_site",
     "Plain types with the required type's covers premise", "",
     "∀ a b : PlainType, b.covers a → nullAligned a.nullable b.nullable"),
)

C_PROBE = r"""
#include <assert.h>
#include <stdio.h>
#include "site_domain.h"

typedef struct
{
    bool isnull;
    bool value;
} Argument;

typedef struct CallInfo
{
    Argument args[3];
} *FunctionCallInfo;

#define PG_ARGISNULL(index) (fcinfo->args[index].isnull)
#define PG_GETARG_BOOL(index) (assert(!PG_ARGISNULL(index)), fcinfo->args[index].value)
enum
{
    ERRCODE_NULL_VALUE_NOT_ALLOWED = 1,
    GQL_STATUS_INVALID_VALUE_TYPE,
    GQL_STATUS_INVALID_CONSTRAINT
};
#include "assignment_check.h"

int
main(void)
{
    for (int source = 0; source <= 1; source++)
        for (int target = 0; target <= 1; target++)
            putchar(gql_nullability_aligned(source, target) ? '1' : '0');
    putchar('\n');

    for (int null_input = 0; null_input <= 1; null_input++)
        for (int compatible = 0; compatible <= 2; compatible++)
            for (int required = 0; required <= 2; required++)
            {
                // A flag slot is NULL, false or true, in that order.
                struct CallInfo info = {{
                    {null_input, false},
                    {compatible == 0, compatible == 2},
                    {required == 0, required == 2}
                }};
                putchar('0' + assignment_check_status(&info));
            }
    putchar('\n');
    return 0;
}
"""


def observe_checks(query):
    """Exercise both flags and every nullable Boolean slot in the runtime guard."""
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        source, program = root / "nullability.c", root / "nullability"
        source.write_text(C_PROBE)
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-Wall", "-Wextra",
                        "-Werror", "-I", str(query), str(source), "-o", str(program)],
                       check=True)
        bits = subprocess.check_output([str(program)], text=True).splitlines()
    if (len(bits) != 2 or len(bits[0]) != 4 or len(bits[1]) != 18 or
            set(bits[0]) - {"0", "1"} or set(bits[1]) - {"0", "1", "2", "3"}):
        raise ValueError("invalid C assignment observations")
    alignment = ", ".join("true" if value == "1" else "false" for value in bits[0])
    codes = ("accepted", "nullNotAllowed", "incompatibleType", "invalidConstraint")
    assignment = ", ".join(f".{codes[int(value)]}" for value in bits[1])
    return alignment, assignment


def verify(output_path=None, query=ROOT / "src/query"):
    sys.path.insert(0, str(ROOT))
    from tools import iso_coverage

    catalog = iso_coverage.index()
    iso_coverage.evidence(catalog)
    seen = set()
    for key, theorem, _, _, _ in RULES:
        if key in seen or key not in catalog or catalog[key].scope != "required" or not theorem:
            raise ValueError(f"invalid proof record for {key}")
        seen.add(key)
    aligned, statuses = observe_checks(query)
    source = "import PggqlFormal\nopen PggqlFormal\n" + "".join(
        f"example : {statement} := {theorem}\n" for _, theorem, _, _, statement in RULES)
    source += f"""
#guard ([false, true].flatMap fun a => [false, true].map (nullAligned a)) ==
  [{aligned}]
def checkedAssignmentFlags : List (Option Bool) := [none, some false, some true]
#guard ([false, true].flatMap fun v => checkedAssignmentFlags.flatMap fun c =>
  checkedAssignmentFlags.map (assignmentCheckStatus v c)) == [{statuses}]
example (target : PlainType) (compatible : Option Bool) :
    assignmentCheckStatus true compatible (some (!target.nullable)) =
        AssignmentCheckStatus.accepted ↔ target.store .null = .ok .null :=
  assignment_check_null_store target compatible
"""
    subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
                   input=source, cwd=HERE, text=True, check=True)
    if output_path:
        with output_path.open("w", encoding="utf-8", newline="") as output:
            writer = csv.writer(output, lineterminator="\n")
            writer.writerow(("rule", "theorem", "domain", "c_function"))
            writer.writerows(row[:4] for row in RULES)
    print(f"Checked {len(RULES)} rule statements and all 4 static and 18 runtime C nullability inputs.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", nargs="?", type=Path, help="write the checked rule records to CSV")
    args = parser.parse_args()
    verify(args.output)


if __name__ == "__main__":
    main()
