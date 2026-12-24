#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Connect the fixed non-reserved keyword family to alias/reference occurrences."""

import argparse
import csv
import hashlib
import re
import xml.etree.ElementTree as ET
from pathlib import Path

import index

SQL = Path(__file__).resolve().parents[1] / "sql/query_minimum.sql"
TEMPLATE = SQL.with_name("identifier_bridge.sql")
XML_HASH = "24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f"
FIELDS = ("source", "tokens", "syntax", "public_values", "token_state", "syntax_state",
          "public_state", "feature_count", "server_version_num", "unicode_version")


def fixture_names(sql):
    marker = "-- §21.1/§21.3. Non-reserved words"
    if sql.count(marker) != 1:
        raise ValueError("missing or duplicate non-reserved fixture")
    match = re.match(r".*?FOREACH stmt IN ARRAY ARRAY\[(.*?)\] LOOP",
                     sql.split(marker)[1], re.S)
    if match is None or re.sub(r"'[^']*'|[\s,]", "", match[1]):
        raise ValueError("unexpected non-reserved fixture list")
    words = re.findall(r"'([^']*)'", match[1])
    names = {}
    for word in words:
        if re.fullmatch(r"[A-Za-z_]+", word) and word.upper() != "NAN":
            names.setdefault(word.upper(), word)
    return names


def check_family(grammar, names):
    corrected = index.corrected_grammar(grammar)
    definition = corrected[718]
    if definition.attrib["name"] != "non-reserved word":
        raise ValueError("non-reserved XML production changed")
    choices = {}
    for position, alternative in enumerate(definition.find("rhs"), 1):
        if (alternative.tag != "alt" or len(alternative) != 1 or
                alternative[0].tag != "kw" or alternative[0].text in choices):
            raise ValueError("non-reserved XML alternatives changed")
        choices[alternative[0].text] = position
    if len(choices) != 47 or set(choices) != set(names) or "TYPE" in choices:
        raise ValueError("corrected non-reserved family and fixture disagree")
    return choices


def cases(names):
    positive = [(names[word], names[word]) for word in sorted(names)]
    return [*positive, ("TYPE", "TYPE"), (positive[0][0], "missing_keyword_alias")]


def export_sql(grammar):
    names = fixture_names(SQL.read_text(encoding="utf-8"))
    check_family(grammar, names)
    values = ",\n        ".join(f"('{name}','{reference}')" for name, reference in cases(names))
    template = TEMPLATE.read_text(encoding="utf-8")
    sql, count = re.subn(
        r"(FOR name,reference IN SELECT \* FROM \(VALUES\n).*?(\) AS cases\(alias,reference\))",
        lambda match: match[1] + "        " + values + match[2], template, flags=re.S)
    if count != 1 or not sql.isascii():
        raise ValueError("identifier observer template changed")
    return sql


def check_derivations(grammar, names):
    choices = check_family(grammar, names)
    lexical = index.TokenOccurrenceAudit(grammar)
    rules = index.productions(grammar)
    corrected = index.corrected_grammar(grammar)
    seen = set()
    for name, reference in cases(names):
        source = index.identifier_bridge_source(name, reference)
        trace = index.identifier_bridge_trace(name, reference)
        _, occurrences = lexical.check(source, trace)
        if name == "TYPE":
            selected = [row for row in occurrences if row[3] == name.encode("ascii").hex()]
            if len(selected) != 2 or any(
                    "717:rhs:production:derived" not in row[6].split() or
                    "719:rhs:production:derived" in row[6].split() for row in selected):
                raise ValueError("corrected TYPE reserved branch changed")
            continue
        if name != reference:
            continue
        selected = [row for row in occurrences if row[3] == name.encode("ascii").hex()]
        if len(selected) != 2:
            raise ValueError("non-reserved alias/reference occurrence count changed")
        for occurrence in selected:
            required = {
                "704:rhs:production:derived", "705:rhs:production:derived",
                "716:rhs:production:derived", "719:rhs:production:derived",
                "704:rhs:choice:1", "704:rhs/1/1:reference:expanded",
                "705:rhs:choice:4", "705:rhs/4/1:reference:expanded",
                "716:rhs:choice:2", "716:rhs/2/1:reference:expanded",
                f"719:rhs:choice:{choices[name.upper()]}",
                f"719:rhs/{choices[name.upper()]}/1:terminal:matched",
            }
            if not required <= set(occurrence[6].split()):
                raise ValueError("non-reserved lexical parent/choice path changed")
        audit = index.XmlDerivationAudit(corrected)
        tree, _ = index.derive_corpus_program(rules, source, audit)
        if tree is None:
            raise ValueError("non-reserved alias program has no XML derivation")
        for site in ((131, "rhs/2", "option", "present"),
                     (132, "rhs", "production", "derived"),
                     (127, "rhs/1/2", "option", "present"),
                     (281, "rhs/2", "option", "absent"),
                     (282, "rhs/2", "option", "absent"),
                     (282, "rhs/3", "option", "absent")):
            if site not in audit.hits:
                raise ValueError("non-reserved alias written parent changed")
        seen.add(name.upper())
    if seen != set(choices):
        raise ValueError("non-reserved alternative coverage changed")


def check_evidence(paths, names):
    if len(paths) != 2:
        raise ValueError("require distinct PG18 and PG19 observations")
    versions = set()
    for path in paths:
        with Path(path).open(encoding="utf-8", newline="") as stream:
            reader = csv.DictReader(stream)
            if reader.fieldnames != list(FIELDS):
                raise ValueError("unexpected keyword evidence columns")
            rows = list(reader)
        if any(None in row or any(value is None for value in row.values()) for row in rows):
            raise ValueError("unexpected keyword evidence row width")
        identities = {(row["server_version_num"], row["unicode_version"]) for row in rows}
        if len(identities) != 1:
            raise ValueError("inconsistent keyword evidence version")
        server, unicode = identities.pop()
        if not re.fullmatch(r"[0-9]{6}", server) or not re.fullmatch(r"[0-9]+\.[0-9]+", unicode):
            raise ValueError("invalid keyword evidence version")
        major = int(server) // 10000
        if major not in (18, 19) or major in versions:
            raise ValueError("require distinct PG18 and PG19 observations")
        versions.add(major)
        expected = {}
        for name, reference in cases(names):
            parsed = name != "TYPE"
            accepted = parsed and name == reference
            source = index.identifier_bridge_source(name, reference)
            expected[source] = dict(
                source=source, tokens=index.identifier_bridge_trace(name, reference),
                syntax=f"TRUE AS {name} ORDER {reference}:ASC" if parsed else "",
                public_values="{t}" if accepted else "", token_state="00000",
                syntax_state="00000" if parsed else "42000",
                public_state="00000" if accepted else "42000",
                feature_count="0" if accepted else "",
                server_version_num=server, unicode_version=unicode)
        keyed = {row["source"]: row for row in rows}
        if len(rows) != len(keyed) or keyed != expected:
            raise ValueError("keyword token/AST/public evidence disagrees")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("xml", type=Path)
    parser.add_argument("evidence", nargs="*", type=Path)
    parser.add_argument("--write-sql", type=Path)
    args = parser.parse_args()
    data = args.xml.read_bytes()
    if hashlib.sha256(data).hexdigest() != XML_HASH:
        raise ValueError("unexpected official original BNF")
    grammar = ET.fromstring(data)
    if args.write_sql is not None:
        if args.evidence:
            parser.error("--write-sql does not consume observations")
        args.write_sql.write_text(export_sql(grammar), encoding="utf-8")
    else:
        names = fixture_names(SQL.read_text(encoding="utf-8"))
        check_derivations(grammar, names)
        check_evidence(args.evidence, names)
        print("47 non-reserved choices, 94 alias/reference occurrences and two controls agree on PG18/19")
