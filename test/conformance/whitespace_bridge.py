#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Connect the existing whitespace regression to fixed UCD and lexer spans."""

import csv
import hashlib
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import index

FIELDS = ("codepoint", "source", "public_outcome", "flag_count", "token_state",
          "tokens", "server_version_num", "unicode_version")
UCD_HASHES = (
    "53d614508e2a0b2305a8aa21cd60d993de9326cdf65993660dfcce4503548583",
    "130dcddcaadaf071008bdfce1e7743e04fdfbc910886f017d9f9ac931d8c64dd",
)
NEGATIVE = {28, 8203, 65279}
SQL = Path(__file__).resolve().parents[1] / "sql/query_minimum.sql"
XML_HASH = "24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f"


def fixture_points(sql):
    if sql.count("DO $token_separation$") != 1 or sql.count("END $token_separation$;") != 1:
        raise ValueError("missing or duplicate whitespace fixture")
    block = sql.split("DO $token_separation$")[1].split("END $token_separation$;")[0]
    matches = re.findall(r"FOREACH cp IN ARRAY ARRAY\[([0-9,\s]+)\] LOOP", block)
    if len(matches) != 1 or "q := format('%1$sRETURN%1$s%1$sTRUE%1$sAS%1$sv%1$s',gap);" not in block:
        raise ValueError("whitespace fixture source changed")
    points = [int(x) for x in matches[0].split(",")]
    if len(points) != len(set(points)):
        raise ValueError("duplicate whitespace point")
    return set(points)


def unicode_points(path, digest):
    data = Path(path).read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("unexpected PropList version or content")
    points = set()
    for line in data.decode("utf-8").splitlines():
        match = re.fullmatch(r"\s*([0-9A-F]+)(?:\.\.([0-9A-F]+))?\s*;\s*White_Space\s*(?:#.*)?", line)
        if match:
            first = int(match[1], 16)
            last = int(match[2] or match[1], 16)
            group = set(range(first, last + 1))
            if points & group:
                raise ValueError("overlapping White_Space records")
            points.update(group)
    if len(points) != 25 or points & NEGATIVE:
        raise ValueError("unexpected White_Space property")
    return points


def expected_trace(cp):
    gap = chr(cp).encode("utf-8")
    cursor = 0
    tokens = []
    for preceding, word in ((gap, b"RETURN"), (gap * 2, b"TRUE"),
                            (gap, b"AS"), (gap, b"v")):
        start = cursor + len(preceding)
        end = start + len(word)
        tokens.append(f"word:{cursor}:{start}:{end}:{word.hex()}:{word.hex()}")
        cursor = end
    end = cursor + len(gap)
    tokens.append(f"end:{cursor}:{end}:{end}::-")
    return " ".join(tokens)


def check_xml(grammar, points):
    corrected = index.corrected_grammar(grammar)
    if (corrected[754].attrib["name"] != "separator" or
            corrected[755].attrib["name"] != "whitespace" or
            [part.tag for part in corrected[755].find("rhs")] != ["seeTheRules"]):
        raise ValueError("unexpected separator or external whitespace definition")
    rules = index.productions(grammar)
    for cp in points:
        char = chr(cp)
        substitutions = {"whitespace": [(("white", char),)]}
        local = dict(rules)
        local.update(substitutions)
        for count in (1, 2):
            tree = index.token_derivation(local, "separator", [("white", char)] * count)
            if tree is None:
                raise ValueError("whitespace gap has no XML derivation")
            audit = index.XmlDerivationAudit(corrected, terminal_events=True)
            audit.check(tree, substitutions)
            required = {(755, "rhs", "production", "derived"),
                        (755, "rhs/1", "group", "entered"),
                        (755, "rhs/1", "choice", "2"),
                        (755, "rhs/1/2/1", "reference", "expanded"),
                        (755, "rhs/2", "repeat", "one" if count == 1 else "many"),
                        (756, "rhs", "production", "instantiated")}
            if not required <= audit.hits.keys():
                raise ValueError("whitespace XML branch changed")
            if any(hit[0] == 759 for hit in audit.hits):
                raise ValueError("whitespace unexpectedly used comment branch")


def check(grammar, ucd_paths, evidence_paths):
    if len(ucd_paths) != 2 or len(evidence_paths) != 2:
        raise ValueError("require two UCDs and two actual server observations")
    sets = [unicode_points(path, digest) for path, digest in zip(ucd_paths, UCD_HASHES)]
    points = fixture_points(SQL.read_text(encoding="utf-8"))
    if sets != [points, points]:
        raise ValueError("SQL fixture and Unicode White_Space differ")
    check_xml(grammar, points)
    versions = set()
    for path in evidence_paths:
        with Path(path).open(newline="", encoding="utf-8") as stream:
            reader = csv.DictReader(stream)
            if reader.fieldnames != list(FIELDS):
                raise ValueError("unexpected whitespace evidence columns")
            rows = list(reader)
        if any(None in row or any(value is None for value in row.values()) for row in rows):
            raise ValueError("unexpected whitespace evidence row width")
        try:
            keyed = {int(row["codepoint"]): row for row in rows}
        except (KeyError, ValueError) as error:
            raise ValueError("invalid whitespace evidence") from error
        if len(rows) != len(keyed) or set(keyed) != points | NEGATIVE:
            raise ValueError("missing, duplicate or foreign whitespace evidence")
        for cp, row in keyed.items():
            try:
                major = int(row["server_version_num"]) // 10000
                version = row["unicode_version"]
            except (KeyError, ValueError) as error:
                raise ValueError("invalid server identity") from error
            if (major, version) not in {(18, "16.0"), (19, "17.0")}:
                raise ValueError("unexpected server or Unicode version")
            versions.add((major, version))
            if cp in points:
                gap = chr(cp)
                expected = (f"{gap}RETURN{gap}{gap}TRUE{gap}AS{gap}v{gap}",
                            "accepted", "0", "00000", expected_trace(cp))
            else:
                expected = (f"RETURN{chr(cp)}TRUE AS v", "rejected", "", "42000", "")
            actual = tuple(row[name] for name in
                           ("source", "public_outcome", "flag_count", "token_state", "tokens"))
            if actual != expected:
                raise ValueError(f"C/public whitespace evidence disagrees for U+{cp:04X}")
        if len({(row["server_version_num"], row["unicode_version"]) for row in rows}) != 1:
            raise ValueError("inconsistent server identity within evidence")
    if versions != {(18, "16.0"), (19, "17.0")}:
        raise ValueError("require distinct PG18 and PG19 observations")


if __name__ == "__main__":
    if len(sys.argv) != 6:
        sys.exit("usage: whitespace_bridge.py XML PropList16 PropList17 PG18.csv PG19.csv")
    data = Path(sys.argv[1]).read_bytes()
    if hashlib.sha256(data).hexdigest() != XML_HASH:
        raise ValueError("unexpected official original BNF")
    check(ET.fromstring(data), sys.argv[2:4], sys.argv[4:6])
    print("25 White_Space characters and three negative controls agree on PG18 and PG19")
