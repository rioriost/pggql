#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Regenerate the review index for PggqlFormal, without copying ISO text.

Run with an output directory. --iso requires a local copy of the 2024 PDF,
pdftotext and the ISO XML files. The links are manual review annotations.
They are never a claim that an entire clause, feature or proof is correct.
"""
import argparse
import csv
from pathlib import Path
import re
import subprocess
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
DOCS = HERE.parent / "docs"

# Groups start at the named declaration and extend to the next boundary.
# The declaration inventory below is specific to this file's Lean layout.
GROUPS = {
    "Id": ("4.3.5.1", "One visible graph, unique IDs assumed"),
    "Direction": ("16.7 22.3", "Endpoint placements, including loops"),
    "Hop": ("4.11.2 22.2", "Ordered IDs only"),
    "Mode": ("4.11.7 16.6", "Whole paths only"),
    "Value": ("4.4.5 4.11.4", "Elements, edge groups and NULL only"),
    "mapGroup": ("22.7", "One flat group and fixed context, no reduction"),
    "roundNearestEven": ("4.16.5.5 20.8", "Natural input in binary64 range"),
    "Binding": ("4.11.4 16.4", "Unique names, equality on model values"),
    "NodeAtom": ("16.7 22.3", "At most one label per atom"),
    "Quantifier": ("16.11 22.3", "Finite bounds supplied"),
    "Selector": ("4.11.8 16.6", "Normalized prefix, positive counts assumed"),
    "Pattern": ("16.7 22.2 22.3", "Flat terms, singleton names and edge groups"),
    "shorterForPair": ("22.4", "Finite candidates, input order breaks ties"),
    "matchPattern": ("16.4 22.3 22.4", "Predicate provided, no exceptions"),
    "matchPathAlternatives": ("16.7 22.3", "Path-only output, endpoint sharing"),
    "ClauseMatch": ("4.11.9 16.4", "No full scope checker"),
    "MatchStep": ("14.4 16.3", "Predicate supplied by caller"),
    "unitWorkingTable": ("4.3.6", "One empty row"),
    "pageRows": ("14.9", "Comparator and natural counts supplied"),
    "returnAll": ("14.11", "Non-aggregating projection"),
    "trimSpaces": ("20.24", "Space trim and nonnegative character slices"),
    "compareCharacters": ("19.3 22.14", "Fixed scalar order and Boolean comparison"),
    "addNullable": ("20.21", "Unbounded integer addition"),
    "andNullable": ("20.20", "Truth operators on optional Booleans"),
    "returnStarNames": ("14.11", "Element columns only, declared names supplied"),
    "qualifyMatch": ("14.4 16.3", "Existing bindings, NULL extension, supplied predicate"),
    "fixedCandidates": ("14.4 16.3", "Fixed nonselective fragment"),
    "existsFixedMatch": ("19.4", "Fixed inner match only"),
    "matchChainFrom": ("14.3 14.4", "Fixed nonselective chain"),
    "selectWhere": ("16.13", "Only true survives, predicate supplied"),
    "optionalMatchClause": ("14.4 16.3", "Leading optional match"),
    "Reaches": ("22.3", "Exact finite hop count"),
    "mem_bounded_counts_iff": ("16.11", "Inclusive bounds"),
    "trail_iff_nodup_edges": ("16.6", "Edge identity only"),
    "mem_allShortest_iff": ("22.4", "All ties in a finite set"),
    "Mode.walk_admits": ("16.6", "Whole-path mode implications"),
    "LabelExpr": ("16.8 22.5", "Separate algebra, not wired into NodeAtom"),
    "Direction.flip": ("16.7 22.3", "Reversal of a single edge"),
    "ScalarType": ("22.19", "Finite scalar representatives, precision abstracted"),
    "ScalarType.rank": ("22.20", "Fixed scalar order, no structural comparison"),
    "noPrecedenceTriangle": ("22.20", "Inconsistency if three strict pair constraints cycle"),
    "ScalarUnion": ("22.18", "Scalar partitions and nullability, no open ANY"),
    "assignInOrder": ("22.10", "Eligible targets ordered by caller, conversion supplied"),
    "setProperties": ("13.3", "IA017, snapshot and duplicate keys only"),
    "flatMap_comp": ("", "Implementation optimization, independent branches"),
    "RefKind": ("4.4.4 4.13.2 22.10", "Graph identity and current incarnation"),
    "NodeProfile": ("4.13.2.3 4.13.2.4", "Resolved directed or undirected endpoints, scalar fields and exact labels"),
    "ElementShape": ("4.4.4 4.13.2 22.10", "Snapshot reference check including two resolved endpoint profiles"),
    "ConstructedType": ("4.14 4.15.3 4.15.4 19.6", "Finite nested membership with integer bounds and reference revalidation"),
    "keyPart": ("22.10 22.20", "Static eligibility assumed, signed integer, list and closed field keys, ties in input order"),
    "Checked": ("22.10", "Checked recursive assignment, bounded lists and closed records, exact scalar tags or signed integers"),
    "tryMember": ("22.10 22.20", "First candidate success or first error in the modeled precedence order"),
    "Included": ("4.12", "Set inclusion over a common semantic universe"),
    "typeDenotation": ("4.12 4.14 4.15.3 4.15.4", "Universal snapshot inclusion, record depth, nullable, lists, closed unions"),
    "SubtypeOf.ref_iff": ("4.12 4.13.2 22.10", "Shape inclusion, assuming externally resolved snapshots"),
    "TypeFamily": ("22.20", "Normalized descriptor IDs supplied, integer capacity compares effective precision"),
    "requiresBefore": ("22.20", "Finite catalog precedence obligations, two readings of SR 5n iv 1A"),
    "triangleCatalog": ("22.20", "Specific forced cycle via scalar, named-field and node constraints"),
    "insertPositions": ("22.20", "Exhaustive reference solver for small dependency-closed catalogs"),
    "UnionTree": ("18.9 22.20", "Nested union syntax, nullable and universal markers, static material IDs"),
    "UnionSchema": ("18.9", "Supplied intern table and scalar bound metadata, regular list images"),
    "normalizeForm": ("18.9 22.20", "Survivors pass checkedOrder, component order and idempotence"),
    "pairRank": ("22.20", "Model of pair updates and rank writes under an explicit sign hypothesis"),
    "familyMask": ("18.9 22.20", "Mask interpretation and canonical key abstraction, no C memory semantics"),
    "any_same": ("18.9 22.20", "Duplicate and order independence under a fixed catalog"),
    "horizontalAll": ("20.9 22.7", "Horizontal ALL, empty and missing groups, no DISTINCT"),
    "verticalAll": ("20.9", "Vertical ALL, integer SUM, no overflow or warnings"),
    "setProperties_snapshot": ("13.3", "Successful edits on a prior snapshot"),
    "removeProperties": ("13.4", "Removing property keys, no label changes"),
    "detachDelete": ("13.5", "Single graph after target selection, DETACH only"),
    "precisionUnits": ("22.20", "Finite binary precision through 256, arbitrary decimal precision and signed scale"),
    "precisionLt": ("22.20", "Unbounded radix comparison and refinement on the supported domain"),
    "mergeCommon": ("22.20", "Sorted unique label lists, child ranks and canonical tie break supplied"),
    "targetKeyAt": ("18.9 22.10 22.20", "Reduced union, checked catalog order and supplied descriptor IDs"),
    "Descriptors": ("4.12 18.9 22.10 22.20", "Finite descriptor table and canonical fields"),
    "familyCode": ("22.20", "Anonymous closed descriptors, supported precision and sorted unique labels"),
    "variantMembers": ("4.12 22.20", "Uniform nullable variants of closed unions, material static members"),
    "descriptorSchema": ("4.12 18.9 22.10 22.20", "Checked table, bottom-up material links and reduced members"),
    "packForm": ("4.12 22.18 22.20", "Closed nullable and nested unions, list and record children, known scalar tags"),
    "targetIndex": ("18.9 22.10 22.20", "Checked table, reduced outer conversion candidates"),
    "retag": ("4.12 22.20", "Rank and nullable member image, descriptor round trip with successful interning"),
    "recursive_node": ("22.20", "Closed anonymous references with supported labels, fields and endpoints"),
    "childStep_refines": ("22.20", "Accepted finite certificates, children strictly earlier in the table"),
    "AssignPlan": ("22.10", "Decoded sites with contiguous child slots, equal alternative widths and modeled leaf results"),
    "AssignedSlot": ("22.10 22.18 22.20", "Supported closed descriptor IDs and finite constructor inputs, selected family and exact integer frames"),
    "assignment_order": ("22.20", "Shape filtering at any unpacked ID of a certified descriptor table"),
    "rememberFailure": ("22.10", "First applicable failure and partial writes across an arbitrary number of candidates"),
    "WireBranch": ("22.10", "Constructor word streams, structural validity and prefix reads"),
    "ReaderLaw": ("22.10", "Decoder soundness and completeness for finite integer streams"),
    "WireSlot": ("22.10", "Uniform contiguous slots, NULL and exact binary integer conversions"),
    "PendingSite": ("22.10", "Lowering finite plans to constructor sites, retry offsets and status words"),
    "AssignPlan.eraseSlots": ("22.10", "Translation validation of emitted plans including each leaf and status"),
    "FixedValue": ("22.10", "Bounded exact numeric assignment without loss of significant digits"),
    "inDoubleRange": ("22.10", "Floating-point endpoint checks with supplied rounding envelope"),
    "dayMicros": ("20.8 22.10", "Normalized temporal fields, minute offsets, day carry and target tags"),
    "evenQuotient": ("4.16.5.3 22.10", "Nearest-even grid, magnitude bounds and binary64 endpoint classification"),
    "BinaryGrid.encode": ("4.16.5.3 22.10", "IEEE binary interchange fields and binary64 to binary32 narrowing"),
    "SiteValue": ("20.8 22.10", "Numeric frames and selected temporal tags on contiguous constructor slots"),
    "run_component": ("20.8 22.10", "Composition of a one-leaf integer program with each supported conversion"),
    "double_words_ok": ("4.16.5.3 22.10", "Floating-point program success, selected tag and output bits"),
    "FixedValue.singleFrame": ("4.16.5.3 22.10", "Exact widening of a finite binary32 result for the binary64 property frame"),
    "finish_slot_position": ("20.8 22.10", "Tag and slot preservation after temporal assignment"),
    "clockNumberProgram": ("20.8 22.10", "Two-field numeric retry with a temporal sibling"),
    "fitsBinaryInteger": ("4.16.5.3 19.6", "Signed and unsigned binary integer ranges"),
}


def write_table(path, fields, rows):
    with path.open("w", encoding="utf-8", newline="") as out:
        writer = csv.writer(out, lineterminator="\n")
        writer.writerow(fields)
        writer.writerows(rows)


def declarations(out):
    source = (HERE / "PggqlFormal.lean").read_text()
    tests = (HERE / "PggqlFormalTests.lean").read_text()
    decl = re.compile(r"^(?:private )?(theorem|def|abbrev|structure|inductive|instance) (\S+)")
    rows, seen, theorems, links = [], set(), [], {}
    for number, line in enumerate(source.splitlines(), 1):
        match = decl.match(line)
        if not match:
            continue
        kind, name = match.groups()
        if name == "(e" and kind == "instance":
            name = "Decidable (EdgePlacement.holds)"
        if name in GROUPS:
            clauses, limit = GROUPS[name]
            seen.add(name)
        if kind == "theorem":
            theorems.append(name)
        rows.append((number, kind, name, clauses, limit))
        for clause in clauses.split():
            links.setdefault(clause, []).append(name)
    examples = len(re.findall(r"^example\b", tests, re.M))
    if set(GROUPS) != seen or (len(rows), len(theorems), examples) != (637, 293, 207):
        raise ValueError("Lean inventory changed, review the declaration boundaries")
    write_table(out / "declarations.csv", ["line", "kind", "name", "clauses", "scope"], rows)
    commands = "\n".join("#print axioms " + name for name in theorems)
    (out / "axioms.lean").write_text(source.replace("end PggqlFormal", commands + "\nend PggqlFormal"))
    test_proofs = re.findall(r"^(?:private )?theorem (\S+)", tests, re.M)
    if test_proofs != ["fixture_order", "observed_agreement", "ordered_ref_candidates", "ref_success"]:
        raise ValueError("Review test module proof inventory")
    commands = "\n".join("#print axioms " + name for name in test_proofs)
    (out / "test-axioms.lean").write_text(tests + "\n" + commands + "\n")
    print(f"{len(test_proofs)} named test theorems")
    print(f"{len(rows)} declarations, {len(theorems)} named theorems, {examples} examples")
    return links


def inventory(out, links):
    pdf = DOCS / "ISO_IEC_39075_2024.pdf"
    text = subprocess.check_output(["pdftotext", "-layout", pdf, "-"], text=True)
    toc = text.split("Annex A (informative)", 1)[0]
    toc = toc[re.search(r"^1\s+Scope\.", toc, re.M).start():]
    ids = re.findall(r"^(\d+(?:\.\d+)*)\s", toc, re.M)
    if len(ids) != 360 or len(set(ids)) != 360 or set(links) - set(ids):
        raise ValueError("Unexpected clause index")
    rows = []
    for key in ids:
        status = "unmapped"
        if key in links:
            status = "partial"
        elif any(k.startswith(key + ".") for k in links):
            status = "parent"
        rows.append((key, status, " ".join(links.get(key, []))))
    write_table(out / "clauses.csv", ["clause", "status", "declarations"], rows)
    for status in ("partial", "parent", "unmapped"):
        print(status, sum(row[1] == status for row in rows))
    expected = {"features": 228, "implementationDefined": 117,
                "implementationDependent": 20, "conditions": 80, "grammar": 814}
    examples = {"22G0M": "setProperties", "IA017": "setProperties", "GQ17": "mapGroup",
                "IW021": "orderedTypes", "UA005": "Selector.select", "US005": "Selector.select"}
    rows = []
    for path in sorted((DOCS / "iso39075").glob("ISO_IEC_39075(en)*.xml")):
        root = ET.parse(path).getroot()
        kind = root.tag
        if kind == "conditions":
            keys = [x.attrib["code"] + "000" for x in root]
            keys.extend(x.attrib["code"] + y.attrib["code"] for x in root for y in x)
        elif kind == "grammar":
            # Only the one-based ordinal of each production, no grammar text.
            keys = [str(i) for i in range(1, len(root) + 1)]
        else:
            keys = [x.findtext("code") for x in root]
        if not all(keys) or len(set(keys)) != len(keys) or expected.pop(kind) != len(keys):
            raise ValueError(f"Unexpected index for {kind}")
        print(kind, len(keys))
        for key in keys:
            rows.append((kind, key, "no complete item proof", examples.get(key, "")))
    if expected:
        raise ValueError(f"Missing ISO XML files for {list(expected)}")
    write_table(out / "catalog.csv", ["catalog", "id_or_ordinal", "status", "explicit_case"], rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--iso", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    mapping = declarations(args.output)
    if args.iso:
        inventory(args.output, mapping)
