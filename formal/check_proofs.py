#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check Lean's reported dependencies. Exercise specification and implementation mutations."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from audit import declarations

HERE = Path(__file__).resolve().parent
ALLOWED = {"propext", "Classical.choice", "Quot.sound"}


def verify_sources(inventory):
    # A short or stale #print script can be internally consistent.
    with tempfile.TemporaryDirectory() as tmp:
        generated = Path(tmp)
        declarations(generated)
        for filename in ("axioms.lean", "test-axioms.lean"):
            if (inventory / filename).read_bytes() != (generated / filename).read_bytes():
                raise ValueError("inventory does not match current sources: " + filename)


def audit(path):
    source = path.read_text()
    expected = re.findall(r"^#print axioms (\S+)", source, re.M)
    if not expected or len(expected) != len(set(expected)):
        raise ValueError(f"empty or duplicate theorem inventory: {path}")
    result = subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", str(path.resolve())],
                            cwd=HERE, text=True, stdout=subprocess.PIPE, check=True)
    # Lean may wrap the axiom list when a qualified theorem name is long.
    pattern = re.compile(r"'(\S+)' (?:does not depend on any axioms|depends on axioms: \[([^]]+)\])(?:\n|$)")
    offset = 0
    for name in expected:
        row = pattern.match(result.stdout, offset)
        if not row or not (row[1] == name or row[1].endswith("." + name)):
            raise ValueError(f"unexpected axiom audit row for {name}")
        if row[2] and {axiom.strip() for axiom in row[2].split(",")} - ALLOWED:
            raise ValueError("unapproved axiom: " + row[0].strip())
        offset = row.end()
    if offset != len(result.stdout):
        raise ValueError(f"unexpected trailing axiom audit output for {path}")
    path.with_suffix(".log").write_text(result.stdout)
    print(f"{path.name}: {len(expected)} named theorems, no extra axioms")


def mutations():
    # This pair is self-contained in Std. Extract the checked-in code and
    # statement together. Only a failed proof at the expected tactic counts.
    src = (HERE / "PggqlFormal.lean").read_text()
    start = src.index("def commentControl (")
    end = src.index("\n/--", start)
    original = "import Std\n\n" + src[start:end]
    cases = [("implementation", "u ≤ 0x2069", "u < 0x2069"),
             ("statement", "0x2066,0x2067", "0x2067")]
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "Control.lean"
        path.write_text(original)
        subprocess.run(["lake", "env", "lean", str(path)], cwd=HERE, check=True)
        for label, before, after in cases:
            if original.count(before) != 1:
                raise ValueError("review the control mutation")
            path.write_text(original.replace(before, after))
            result = subprocess.run(["lake", "env", "lean", "--json", str(path)], cwd=HERE,
                                    text=True, stdout=subprocess.PIPE)
            errors = [msg for msg in map(json.loads, result.stdout.splitlines()) if msg["severity"] == "error"]
            if (result.returncode != 1 or len(errors) != 1 or
                    original.splitlines()[errors[0]["pos"]["line"] - 1].strip() != "omega" or
                    "omega" not in errors[0]["data"]):
                raise ValueError(f"{label} mutation did not fail at the intended proof: {result.stdout[:500]}")
            print(f"commentControl_iff: {label} mutation detected")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inventory", type=Path, help="output directory of audit.py")
    args = parser.parse_args()
    verify_sources(args.inventory)
    for filename in ("axioms.lean", "test-axioms.lean"):
        audit(args.inventory / filename)
    mutations()
