#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Connect a bounded quoted-character repertoire to XML and paired runtime evidence."""

import argparse
import csv
from copy import deepcopy
import hashlib
from pathlib import Path
import re
import xml.etree.ElementTree as ET

import index

FIELDS = ("context", "codepoint", "form", "source", "tokens", "token_state",
          "syntax", "syntax_state", "public_value", "public_state", "free_flags",
          "graph_flags", "server_num", "unicode_version")
CONTEXTS = {
    "string-single": ("'", False),
    "string-double": ('"', False),
    "identifier-accent": ("`", True),
    "identifier-double": ('"', True),
}
SPECIAL = {32, 38, 42, 58, 61, 44, 64, 36, 34, 33, 96, 62, 123, 91, 40,
           60, 45, 46, 43, 63, 39, 92, 125, 93, 41, 47, 95, 124, 37, 126}
OTHER = {9, 10, 35, 59, 94, 233, 65279, 128512}
BNF_SHA256 = "24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f"


def cases():
    chars = [(cp, "raw") for cp in (*range(32, 127), 233, 128512, 9, 10, 65279, 888)]
    chars += [(cp, "escape") for cp in (9, 10, 65279, 888)]
    chars += [(47, "comment"), (0, "split"), (0, "escape-gap")]
    for cp, form in chars:
        for context, (delimiter, name) in CONTEXTS.items():
            if form == "comment":
                spelling, decoded = "/*x*/", "/*x*/"
            elif form == "split":
                spelling, decoded = delimiter + " " + delimiter, None
            elif form == "escape-gap":
                spelling, decoded = "\\ t", None
            elif form == "escape":
                spelling, decoded = f"\\u{cp:04x}", chr(cp)
            else:
                decoded = chr(cp)
                spelling = delimiter * 2 if decoded == delimiter else (
                    "\\\\" if cp == 92 else decoded)
            quoted = delimiter + "x" + spelling + "y" + delimiter
            source = ("RETURN TRUE AS " + quoted if name else
                      "RETURN " + quoted + " AS v")
            accepted = form not in ("split", "escape-gap") and not (
                form == "raw" and cp == 888) and not (
                name and cp in (9, 10, 888, 65279) and form in ("raw", "escape"))
            lexes = form != "escape-gap" and not (form == "raw" and cp == 888) and not (
                name and context == "identifier-accent" and cp in (9, 10, 888, 65279))
            yield context, cp, form, delimiter, name, quoted, source, decoded, accepted, lexes


def token_trace(source, delimiter, name, quoted, decoded, form):
    kind = ("delimited-identifier" if delimiter == "`" else
            "single-quoted" if delimiter == "'" else "double-quoted")
    if form == "split":
        pieces = [(kind, delimiter + "x" + delimiter, "x"),
                  (kind, delimiter + "y" + delimiter, "y")]
    else:
        pieces = [(kind, quoted, "x" + decoded + "y")]
    words = ([("word", "RETURN", "RETURN"), ("word", "TRUE", "TRUE"),
              ("word", "AS", "AS"), *pieces] if name else
             [("word", "RETURN", "RETURN"), *pieces,
              ("word", "AS", "AS"), ("word", "v", "v")])
    cursor, result = 0, []
    for token_kind, spelling, value in words:
        start = source.index(spelling, cursor)
        end = start + len(spelling)
        before, begin, after = (len(source[:p].encode("utf-8")) for p in (cursor, start, end))
        result.append(f"{token_kind}:{before}:{begin}:{after}:"
                      f"{spelling.encode('utf-8').hex()}:{value.encode('utf-8').hex()}")
        cursor = end
    end = len(source.encode("utf-8"))
    result.append(f"end:{end}:{end}:{end}::-")
    return " ".join(result)


def expected_rows(server, unicode_version):
    rows = {}
    for context, cp, form, delimiter, name, quoted, source, decoded, accepted, lexes in cases():
        value = "x" + decoded + "y" if decoded is not None else ""
        fields = (context, str(cp), form, source,
                  token_trace(source, delimiter, name, quoted, decoded, form) if lexes else "",
                  "00000" if lexes else "42000",
                  ("TRUE AS " + value if name else f"S[{value.encode('utf-8').hex()}]") if accepted else "",
                  "00000" if accepted else "42000",
                  ("true" if name else value.encode("utf-8").hex()) if accepted else "",
                  "00000" if accepted else "42000",
                  "0" if accepted else "", "0" if accepted else "", server, unicode_version)
        key = (context, str(cp), form)
        if key in rows:
            raise ValueError("duplicate expected repertoire case")
        rows[key] = dict(zip(FIELDS, fields))
    return rows


def check_evidence(paths):
    if len(paths) != 2:
        raise ValueError("expected one PG18 and one PG19 evidence file")
    majors = set()
    for path in paths:
        with Path(path).open(newline="", encoding="utf-8") as stream:
            reader = csv.DictReader(stream)
            if reader.fieldnames != list(FIELDS):
                raise ValueError("unexpected repertoire evidence columns")
            rows = list(reader)
        identities = {(row["server_num"], row["unicode_version"]) for row in rows}
        if len(identities) != 1:
            raise ValueError("inconsistent repertoire server or Unicode version")
        server, unicode_version = identities.pop()
        if not re.fullmatch(r"[0-9]{6}", server):
            raise ValueError("invalid repertoire server version")
        major = int(server) // 10000
        if (major, unicode_version) not in ((18, "16.0"), (19, "17.0")) or major in majors:
            raise ValueError("expected distinct PG18/Unicode16 and PG19/Unicode17 observations")
        majors.add(major)
        keyed = {(row["context"], row["codepoint"], row["form"]): row for row in rows}
        if len(keyed) != len(rows) or keyed != expected_rows(server, unicode_version):
            raise ValueError("quoted repertoire lexer/AST/public evidence disagrees")


def check_ucd(paths):
    if len(paths) != 2:
        raise ValueError("expected Unicode 16 and 17 UnicodeData")
    expected = {"0009": "Cc", "000A": "Cc", "00E9": "Ll", "FEFF": "Cf", "1F600": "So"}
    for path, digest in zip(paths, index.OTHER_DIGIT_UCD_SHA256):
        data = Path(path).read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError("unexpected UnicodeData version or contents")
        lines = [line.split(";") for line in data.decode("utf-8").splitlines()]
        records = {row[0]: row[2] for row in lines if row[0] in (*expected, "0378")}
        if records != expected:
            raise ValueError("bounded Unicode category assumptions changed")
        start = None
        for row in lines:
            if row[1].endswith(", First>"):
                start = int(row[0], 16)
            elif row[1].endswith(", Last>"):
                if start is None or start <= 0x0378 <= int(row[0], 16):
                    raise ValueError("unassigned sample belongs to an assigned range")
                start = None
        if start is not None:
            raise ValueError("incomplete UnicodeData range")


def lexical_grammar(grammar):
    grammar = deepcopy(grammar)
    space = grammar[783]
    terminal = space.find("./rhs/terminalsymbol")
    if (space.attrib.get("name") != "space" or terminal is None or
            terminal.attrib.get("unicode") != "0020" or terminal.text != "\u00a0"):
        raise ValueError("unexpected XML space encoding")
    # The published XML uses NBSP as a display placeholder with unicode=0020.
    terminal.text = " "
    corrected = index.corrected_grammar(grammar)
    symbols = [alt[0].attrib["name"] for alt in corrected[782].find("rhs")]
    definitions = {d.attrib["name"]: d for d in corrected}
    encoded = set()
    for symbol in symbols:
        node = definitions[symbol].find("./rhs/terminalsymbol")
        if node is None or not re.fullmatch(r"[0-9A-Fa-f]{4}", node.attrib.get("unicode", "")):
            raise ValueError("unexpected special character terminal")
        cp = int(node.attrib["unicode"], 16)
        if node.text != chr(cp):
            raise ValueError("special character spelling differs from Unicode value")
        encoded.add(cp)
    if len(symbols) != 30 or encoded != SPECIAL:
        raise ValueError("special-character alternatives changed")
    return grammar


def check_derivations(grammar):
    grammar = lexical_grammar(grammar)
    corrected = index.corrected_grammar(grammar)
    for ordinal, name in ((643, "character representation"), (647, "string literal character"),
                          (814, "other language character")):
        definition = corrected[ordinal - 1]
        if (definition.attrib.get("name") != name or
                [node.tag for node in definition.find("rhs")] != ["seeTheRules"]):
            raise ValueError(f"unexpected opaque lexical production {ordinal}")
    base = index.productions(grammar)
    # SR40-41 external substitutions are bounded to the selected characters.
    other = [(("token", chr(cp)),) for cp in sorted(OTHER)]
    base["other language character"] = other
    derivations = {}
    for cp in sorted(set(range(32, 127)) | OTHER):
        tree = index.token_derivation(base, "GQL terminal character", [("token", chr(cp))])
        if tree is None:
            raise ValueError(f"no terminal character derivation for U+{cp:04X}")
        derivations[chr(cp)] = tree
    for context, cp, form, delim, name, quoted, source, decoded, accepted, _ in cases():
        if not accepted:
            continue
        local = dict(base)
        chars = set("x" + decoded + "y") - {delim, "\\"}
        local["string literal character"] = [(("token", char),) for char in sorted(chars)]
        local["character representation"] = [("string literal character",), ("escaped character",)]
        symbol = "delimited identifier" if name else "character string literal"
        tree = index.token_derivation(local, symbol, [("token", char) for char in quoted])
        if tree is None:
            raise ValueError(f"no corrected XML quoted derivation: {source!r}")

        def expand_character(node):
            if node.symbol == "string literal character":
                char = node.rhs[0][1]
                return index.Derivation(node.symbol, ("GQL terminal character",), (derivations[char],))
            return index.Derivation(node.symbol, node.rhs,
                                    tuple(expand_character(child) for child in node.children))

        tree = expand_character(tree)
        local[symbol] = [(("lexeme", quoted),)]
        local["procedure specification"] = [("query specification",)]
        local["statement"] = [("composite query statement",)]
        local["linear query statement"] = [("ambient linear query statement",)]
        words = ([("token", "RETURN"), ("token", "TRUE"), ("token", "AS"), ("lexeme", quoted)]
                 if name else [("token", "RETURN"), ("lexeme", quoted), ("token", "AS"), ("token", "id")])
        program = index.token_derivation(local, "GQL-program", words)
        if program is None:
            raise ValueError(f"no mandatory program derivation: {source!r}")

        def expand_lexeme(node):
            if node.symbol == symbol:
                return tree
            return index.Derivation(node.symbol, node.rhs,
                                    tuple(expand_lexeme(child) for child in node.children))

        audit = index.XmlDerivationAudit(corrected, terminal_events=True)
        audit.witness = source
        audit.check(expand_lexeme(program), {
            "regular identifier": local["regular identifier"],
            "character representation": local["character representation"],
            "string literal character": [("GQL terminal character",)],
            "other language character": other,
        })
        for ordinal in (33, 38, 101, 107, 128, 131, 132, 711 if name else 632):
            if (ordinal, "rhs", "production", "derived") not in audit.hits:
                raise ValueError(f"quoted program omitted mandatory production {ordinal}")
        if form == "raw" and cp == 32 and (784, "rhs", "production", "derived") not in audit.hits:
            raise ValueError("space terminal not derived")
        if form == "raw" and cp in OTHER and (814, "rhs", "production", "instantiated") not in audit.hits:
            raise ValueError("other language character not instantiated")


def check(xml_path, ucd_paths, evidence_paths):
    check_evidence(evidence_paths)
    check_ucd(ucd_paths)
    data = Path(xml_path).read_bytes()
    if hashlib.sha256(data).hexdigest() != BNF_SHA256:
        raise ValueError("unexpected official original BNF contents")
    check_derivations(ET.fromstring(data))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("xml", type=Path)
    parser.add_argument("ucd16", type=Path)
    parser.add_argument("ucd17", type=Path)
    parser.add_argument("pg18", type=Path)
    parser.add_argument("pg19", type=Path)
    args = parser.parse_args()
    check(args.xml, [args.ucd16, args.ucd17], [args.pg18, args.pg19])
