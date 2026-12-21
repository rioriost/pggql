#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Optional independent check with the unmodified PDD Kit 0.0.12 Lean audit.

Run after audit.py. Supply the local helper and an output directory. This
does not install a toolchain, edit the project's pin or load an agent.
"""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from check_proofs import ALLOWED, HERE, verify_sources

AUDIT_SHA256 = "873e605f041e1219fd47d92454c2a7f527d1d8c9884183652bc9e613ca8850c8"
PIN = "leanprover/lean4:v4.37.0"
MODULES = {"PggqlFormal": "axioms.lean", "PggqlFormalTests": "test-axioms.lean"}


# Review counts together with audit.py when changing a model or the compiler.
EXPECTED = {
    "PggqlFormal": {"theorem": 11179, "def": 8031, "constructor": 825,
                    "recursor": 343, "inductive": 331},
    "PggqlFormalTests": {"theorem": 83, "def": 866, "constructor": 2,
                         "recursor": 2, "inductive": 2},
}


# Lean exports Prop-valued structure projections as declared theorems.
# Verify their types and axiom sets separately from the hand-written inventory.
PROJECTIONS = {
    "PggqlFormal.RuleScan.covers": (
        "∀ {t : PggqlFormal.TableImage} (self : PggqlFormal.RuleScan t), @List.Perm.{0} "
        "PggqlFormal.RowFields (@PggqlFormal.RuleScan.chosen t self) (PggqlFormal.WorkTable.rows "
        "(PggqlFormal.TableImage.data t))",
        (),
    ),
    "PggqlFormal.RankPlacementCorrect.slots": (
        "∀ {rank : Nat → Nat} {past xs : List.{0} Nat} {result : PggqlFormal.RankPlacement} (self : "
        "PggqlFormal.RankPlacementCorrect rank past xs result), @Eq.{1} (Nat → Option.{0} Nat) "
        "(PggqlFormal.RankPlacement.slots result) (PggqlFormal.rankSlotLookup rank "
        "(@HAppend.hAppend.{0, 0, 0} (List.{0} Nat) (List.{0} Nat) (List.{0} Nat) "
        "(@instHAppendOfAppend.{0} (List.{0} Nat) (@List.instAppend.{0} Nat)) past (@List.take.{0} Nat "
        "(PggqlFormal.RankPlacement.placed result) xs)))",
        ('Classical.choice', 'propext'),
    ),
    "PggqlFormal.RankPlacementCorrect.status": (
        "∀ {rank : Nat → Nat} {past xs : List.{0} Nat} {result : PggqlFormal.RankPlacement} (self : "
        "PggqlFormal.RankPlacementCorrect rank past xs result), "
        "PggqlFormal.RankPlacementCorrect.match_1.{1} (fun (x : Option.{0} (Prod.{0, 0} Nat Nat)) => "
        "Prop) (PggqlFormal.RankPlacement.collision result) (fun (_ : Unit) => @Eq.{1} Nat "
        "(PggqlFormal.RankPlacement.placed result) (@List.length.{0} Nat xs)) fun (old x : Nat) => And "
        "(@Eq.{1} (Option.{0} Nat) (@GetElem?.getElem?.{0, 0, 0} (List.{0} Nat) Nat Nat (fun (as : "
        "List.{0} Nat) (i : Nat) => @LT.lt.{0} Nat instLTNat i (@List.length.{0} Nat as)) "
        "(@List.instGetElem?NatLtLength.{0} Nat) xs (PggqlFormal.RankPlacement.placed result)) "
        "(@Option.some.{0} Nat x)) (And (@Membership.mem.{0, 0} Nat (List.{0} Nat) "
        "(@List.instMembership.{0} Nat) (@HAppend.hAppend.{0, 0, 0} (List.{0} Nat) (List.{0} Nat) "
        "(List.{0} Nat) (@instHAppendOfAppend.{0} (List.{0} Nat) (@List.instAppend.{0} Nat)) past "
        "(@List.take.{0} Nat (PggqlFormal.RankPlacement.placed result) xs)) old) (@Eq.{1} Nat (rank "
        "old) (rank x)))",
        ('Classical.choice', 'propext'),
    ),
    "PggqlFormal.RankPlacementCorrect.unique": (
        "∀ {rank : Nat → Nat} {past xs : List.{0} Nat} {result : PggqlFormal.RankPlacement} (self : "
        "PggqlFormal.RankPlacementCorrect rank past xs result), @List.Nodup.{0} Nat (@List.map.{0, 0} "
        "Nat Nat rank (@HAppend.hAppend.{0, 0, 0} (List.{0} Nat) (List.{0} Nat) (List.{0} Nat) "
        "(@instHAppendOfAppend.{0} (List.{0} Nat) (@List.instAppend.{0} Nat)) past (@List.take.{0} Nat "
        "(PggqlFormal.RankPlacement.placed result) xs)))",
        ('Classical.choice', 'propext'),
    ),
    "PggqlFormal.RankPlacementCorrect.within": (
        "∀ {rank : Nat → Nat} {past xs : List.{0} Nat} {result : PggqlFormal.RankPlacement} (self : "
        "PggqlFormal.RankPlacementCorrect rank past xs result), @LE.le.{0} Nat instLENat "
        "(PggqlFormal.RankPlacement.placed result) (@List.length.{0} Nat xs)",
        ('Classical.choice', 'propext'),
    ),
}


def check(rows, inventory):
    projections = set()
    counts = {m: Counter() for m in MODULES}
    modules, constants, theorems = set(), set(), set()
    count = None
    for row in rows:
        if count is not None:
            raise ValueError("unexpected trailing audit data")
        if set(row) == {"constants"}:
            count = row["constants"]
        elif set(row) == {"module"}:
            if row["module"] in modules:
                raise ValueError("duplicate module")
            modules.add(row["module"])
        elif set(row) == {"states"}:
            continue
        else:
            name = row["name"]
            if row["module"] not in MODULES or name in constants:
                raise ValueError("unexpected declaration: " + name)
            # Lean supplies a compiled alternative for generated constructor
            # indices. Only allow that exact pattern on synthetic definitions.
            synthetic = (row["kind"] == "def" and not row["declared"]
                         and name.endswith(".ctorIdx") and row["implemented_by"] == name + "._impl")
            if (row["kind"] == "axiom" or set(row["axioms"]) - ALLOWED
                    or row["extern"] or (row["implemented_by"] is not None and not synthetic)):
                raise ValueError("review assumptions or external implementation: " + name)
            constants.add(name)
            counts[row["module"]][row["kind"]] += 1
            if name in PROJECTIONS:
                signature, axioms = PROJECTIONS[name]
                if (row["module"] != "PggqlFormal" or row["user_name"] != name
                        or not row["declared"] or row["kind"] != "theorem"
                        or tuple(sorted(row["axioms"])) != axioms or row["type"] != signature):
                    raise ValueError("unexpected proof projection: " + name)
                projections.add(name)
            elif row["declared"] and row["kind"] == "theorem":
                theorems.add((row["module"], row["user_name"]))
    if modules != set(MODULES) or not constants or count != len(constants):
        raise ValueError("incomplete module or constant inventory")
    if projections != set(PROJECTIONS):
        raise ValueError("incomplete proof projection inventory")
    if counts != EXPECTED:
        raise ValueError(f"review the constant inventory: {counts}")
    expected = set()
    for module, filename in MODULES.items():
        prefix = "PggqlFormal." if module == "PggqlFormal" else ""
        names = re.findall(r"^#print axioms (\S+)", (inventory / filename).read_text(), re.M)
        if not names:
            raise ValueError("missing theorem inventory for " + module)
        expected.update((module, prefix + name) for name in names)
    if theorems != expected:
        raise ValueError(f"theorem inventories disagree: {theorems ^ expected}")
    print(f"{len(modules)} modules, {count} constants, {len(theorems)} named theorems, {len(projections)} proof projections")


def run(helper, inventory, output):
    verify_sources(inventory)
    if os.environ.get("ELAN_TOOLCHAIN"):
        raise ValueError("unset ELAN_TOOLCHAIN so the temporary pin takes effect")
    source = helper.read_bytes()
    if hashlib.sha256(source).hexdigest() != AUDIT_SHA256:
        raise ValueError("expected the PddKitAudit.lean shipped with 0.0.12")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for name in ["lakefile.toml", "lake-manifest.json", *(m + ".lean" for m in MODULES)]:
            shutil.copyfile(HERE / name, root / name)
        (root / "lean-toolchain").write_text(PIN + "\n")
        audit = root / "PddKitAudit.lean"
        audit.write_bytes(source)
        version = subprocess.check_output(["lake", "env", "lean", "--version"], cwd=root, text=True)
        if not version.startswith("Lean (version 4.37.0,"):
            raise ValueError("unexpected compiler: " + version)
        print(version.strip())
        output.mkdir(parents=True, exist_ok=True)
        result = output / "audit.jsonl"
        result.unlink(missing_ok=True)
        subprocess.run(["lake", "build", "--wfail", *MODULES], cwd=root, check=True)
        with (root / "report").open("w+") as data:
            subprocess.run(["lake", "env", "lean", "--run", audit, *MODULES],
                           cwd=root, stdout=data, check=True)
            data.seek(0)
            check(map(json.loads, data), inventory)
        shutil.copyfile(root / "report", result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", type=Path)
    parser.add_argument("inventory", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.helper, args.inventory, args.output)
