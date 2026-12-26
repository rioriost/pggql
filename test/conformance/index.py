#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reproduce the numeric index from a licensed 2024 PDF. No standard text is exported."""
import argparse
import csv
import hashlib
import operator
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from collections import defaultdict
from copy import deepcopy
from dataclasses import dataclass
from fractions import Fraction
from pathlib import Path
from string import ascii_letters


CORPORA = {
    "grammar": (43, r"'([^']+)', (true|false), ([0-3])"),
    "literal": (26, r"\$q\$(.+?)\$q\$, (true|false), '([a-z]+)', "
               r"('[^']*'|NULL|\$value\$.*?\$value\$|E'[^']*'), ('[^']*'|NULL)"),
    "lexical": (24, r"\$q\$(.+?)\$q\$, ('[0-9a-f:]*'|NULL), '(text|name)'"),
    "expression": (50, r"\$q\$(.+?)\$q\$, ('[^']*'|NULL), ('[^']*'|NULL), '(boolean|integer|numeric|text|node|edge|property)'"),
    "catalog": (18, r"\$q\$(.+?)\$q\$, ('[^']*'|NULL), (true|false)"),
    "case": (9, r"\$q\$(.+?)\$q\$, ('[^']+'|NULL), (true|false|NULL)"),
    "simple_case": (4, r"\$q\$(.+?)\$q\$, ('[^']+'|NULL), (true|false|NULL)"),
    "pattern": (18, r"\$q\$(.+?)\$q\$, ('[^']+'|NULL), (ARRAY\[[0-9, ]*\]|NULL)"),
    "aggregate": (22, r"\$q\$(.+?)\$q\$, ('[^']+'|NULL), ([0-9]+|NULL)"),
    "arithmetic": (55, r"'([0-9()+*/ -]+)', ('[^']+'|NULL), (-?[0-9]+(?:\.[0-9]+)?|NULL)"),
    "character": (19, r"\$q\$(.*?)\$q\$, (\$q\$.*?\$q\$|NULL), ('[^']*'|NULL), '([^']+)'"),
    "sort": (10, r"\$q\$(.*?)\$q\$, ('[^']+'|NULL)"),
}


@dataclass(frozen=True)
class CorpusCase:
    corpus: str
    source: str
    valid: bool
    fields: tuple


def corpus_cases(sql):
    """Extract every row of the shared SQL fixtures, never a matching subset."""
    for corpus, (count, pattern) in CORPORA.items():
        label = f"{corpus}_derivation"
        opening, closing = f"DO ${label}$", f"END ${label}$;"
        if sql.count(opening) != 1 or sql.count(closing) != 1:
            raise ValueError(f"missing or duplicate {label} block")
        block = sql.split(opening)[1].split(closing)[0]
        values = re.search(r"FOR item IN SELECT \* FROM \(VALUES\s*\n(.*?)^\s*\) AS (?:cases|c)\(",
                           block, re.M | re.S)
        if values is None:
            raise ValueError(f"unrecognized {label} VALUES fixture")
        rows = values[1]
        found = []
        for line in rows.strip().splitlines():
            match = re.fullmatch(r"\s*\(" + pattern + r"\),?\s*", line)
            if match is None:
                raise ValueError(f"unrecognized {label} fixture row: {line!r}")
            fields = match.groups()
            source = f"RETURN {fields[0]} AS v" if corpus == "arithmetic" else fields[0]
            valid = fields[1] == "true" if corpus in ("grammar", "literal") else fields[1] != "NULL"
            found.append(CorpusCase(corpus, source, valid, fields))
        if len(found) != count or len({case.source for case in found}) != count:
            raise ValueError(f"unexpected {label} witness count or duplicate source")
        yield from found


def corrected_grammar(grammar):
    """Apply Cor.1 to a fresh XML tree for both derivation and counting."""
    amended = deepcopy(grammar)
    table = {d.attrib["name"]: d.find("rhs") for d in amended}

    def move(source, target, tag, value):
        def matches(alt):
            return (len(alt) == 1 and alt.tag == "alt" and alt[0].tag == tag
                    and alt[0].attrib.get("name", alt[0].text) == value)
        found = [a for a in table[source] if matches(a)]
        if len(found) != 1 or any(matches(a) for a in table[target]):
            raise ValueError("unexpected original alternative for " + source)
        table[source].remove(found[0])
        table[target].append(found[0])

    # §17.1 removes only the last two atoms from the scope of the option.
    path = table["relative directory path"]
    if ([p.tag for p in path] != ["BNF", "opt"] or
            [p.tag for p in path[1]] != ["group", "repeat", "BNF", "opt"]):
        raise ValueError("unexpected original directory production")
    for atom in list(path[1])[2:]:
        path[1].remove(atom)
        path.append(atom)
    # §18.9 makes the repeated suffix mandatory.
    components = table["component type list"]
    if ([p.tag for p in components] != ["BNF", "opt"] or
            [p.tag for p in components[1]] != ["group", "repeat"]):
        raise ValueError("unexpected original component production")
    components[1].tag = "group"
    move("non-delimiter token", "delimiter token", "BNF", "multiset alternation operator")
    # In the published 2024 XML the source is the non-reserved list.
    move("non-reserved word", "reserved word", "kw", "TYPE")
    return amended


def check_keywords(grammar):
    """Apply the Cor.1 TYPE correction and check both sides of the partition."""
    root = Path(__file__).resolve().parents[2]
    words = {node.attrib["name"]: {kw.text for kw in node.iter("kw")} for node in corrected_grammar(grammar)}
    reserved = words["reserved word"] | words["pre-reserved word"]
    ordinary = words["non-reserved word"]
    if len(reserved) != 263 or len(ordinary) != 47 or reserved & ordinary:
        raise ValueError("unexpected keyword partition")
    table = (root / "src/query/reserved_words.h").read_text()
    if re.findall(r'"([A-Z][A-Z0-9_]*)"', table) != sorted(reserved):
        raise ValueError("reserved table differs from corrected annex")
    tests = (root / "test/sql/query_minimum.sql").read_text()
    loop = tests.split("-- §21.1/§21.3. Non-reserved words", 1)[1].split("] LOOP", 1)[0]
    exercised = {word.upper() for word in re.findall(r"'([A-Za-z_0-9]+)'", loop)}
    if ordinary - exercised or exercised & reserved:
        raise ValueError("non-reserved binding tests differ from corrected annex")


def immediate_arities(node):
    """Possible immediate nonterminal counts, saturated at 2. None means opaque."""
    if node.tag == "seeTheRules":
        return None
    if node.tag == "BNF":
        return {1}
    if node.tag in ("kw", "terminalsymbol"):
        return {0}
    if node.tag not in ("alt", "opt", "rhs", "group"):
        raise ValueError(f"unrecognized EBNF construct {node.tag}")
    union = node.find("alt") is not None
    terms = []
    for child in node:
        if child.tag == "repeat":
            if not terms or union:
                raise ValueError("repeat requires a preceding atom")
            # One or more copies. Two already suffice for the 2+ category.
            if 1 in terms[-1]:
                terms[-1].add(2)
            continue
        term = immediate_arities(child)
        if term is None:
            return None
        if union and child.tag != "alt":
            raise ValueError("mixed alternative and sequence")
        terms.append(term)
    if union:
        counts = set().union(*terms)
    else:
        counts = {0}
        for term in terms:
            counts = {min(2, a + b) for a in counts for b in term}
    if node.tag == "opt":
        counts.add(0)
    return counts


def site_arities(grammar):
    """§4.8.1 uses every possible instance, including optional branches."""
    for ordinal, definition in enumerate(corrected_grammar(grammar), 1):
        counts = immediate_arities(definition.find("rhs"))
        yield str(ordinal), "opaque" if counts is None else " ".join(map(str, sorted(counts)))


def check_arities(grammar):
    path = Path(__file__).with_name("site-arities.csv")
    with path.open() as stream:
        if list(csv.reader(stream)) != [["production", "arities"], *map(list, site_arities(grammar))]:
            raise ValueError("§4.8.1 production arities do not match the corrected grammar")


def productions(grammar):
    """Compile the XML EBNF into alternatives without distributing nested groups."""
    rules = defaultdict(list)
    names = {definition.attrib["name"] for definition in grammar}
    synthetic = 0
    doubled_quotes = {"double single quote": "quote", "double double quote": "double quote",
                      "double grave accent": "grave accent"}

    def group(node, lhs):
        nonlocal synthetic
        if node.tag == "opt":
            rules[lhs].append(())
        if node.find("alt") is not None:
            for alt in node:
                if alt.tag == "seeTheRules":
                    continue
                if alt.tag != "alt":
                    raise ValueError("mixed alternative and sequence")
                group(alt, lhs)
            return
        seq = []
        for part in node:
            if part.tag == "BNF":
                name = part.attrib["name"]
                if name not in names:
                    raise ValueError("unresolved grammar reference")
                seq.append(name)
            elif part.tag in ("kw", "terminalsymbol"):
                seq.append(("token", part.text))
            elif part.tag == "seeTheRules":
                # The scientific witness is a single ASCII lexeme. Its
                # chart folds E/e under §21.2 SR9 before replaying this RHS.
                if lhs == "unsigned decimal in scientific notation" and part is node[-1]:
                    continue
                # The quoted lexeme chart uses the source characters
                # without skipping separators between a doubled pair.
                if lhs in doubled_quotes and part is node[-1] and seq == [doubled_quotes[lhs]] * 2:
                    continue
                # Opaque lexical predicates have no transitions in this corpus.
                return
            elif part.tag in ("opt", "group"):
                synthetic += 1
                seq.append(synthetic)
                group(part, synthetic)
            elif part.tag == "repeat":
                # Only the immediately preceding atom is repeated, at least once.
                synthetic += 1
                atom = seq.pop()
                rules[synthetic] = [(atom,), (atom, synthetic)]
                seq.append(synthetic)
            else:
                raise ValueError(f"unknown EBNF operator {part.tag}")
        rules[lhs].append(tuple(seq))

    corrected = corrected_grammar(grammar)
    for definition in corrected:
        group(definition.find("rhs"), definition.attrib["name"])
    # A word can have a literal production and also be a regular identifier
    # in the ASCII corpus. Reserve only the catalogued keyword classes.
    reserved = {kw.text for d in corrected
                if d.attrib["name"] in ("reserved word", "pre-reserved word")
                for kw in d.iter("kw")}
    identifiers = {"id"}
    identifiers.update(part.text for d in corrected for part in d.iter()
                       if part.tag in ("kw", "terminalsymbol")
                       and re.fullmatch(r"[A-Z_][A-Z_0-9]*", part.text)
                       and part.text not in reserved)
    rules["regular identifier"] = [(("token", word),) for word in sorted(identifiers)]
    return rules


@dataclass(frozen=True)
class Derivation:
    symbol: str | int
    rhs: tuple
    children: tuple


def replay_derivation(rules, symbol, derivation):
    """Emit the leaves by expanding the leftmost remaining nonterminal."""
    if derivation.symbol != symbol or derivation.rhs not in rules.get(symbol, ()):
        raise ValueError(f"invalid production in derivation of {symbol!r}")
    children = iter(derivation.children)
    for part in derivation.rhs:
        if isinstance(part, tuple):
            yield part
        else:
            child = next(children, None)
            if child is None:
                raise ValueError(f"missing child in derivation of {symbol!r}")
            yield from replay_derivation(rules, part, child)
    if next(children, None) is not None:
        raise ValueError(f"extra child in derivation of {symbol!r}")


def xml_matches(node, atoms, start=0, path="rhs", terminal_events=False):
    """Interpret EBNF on immediate atoms, independently of CFG lowering."""
    event = lambda kind, outcome: (path, kind, outcome)
    if node.tag in ("BNF", "kw", "terminalsymbol"):
        atom = ("BNF", node.attrib["name"]) if node.tag == "BNF" else ("token", node.text)
        if start >= len(atoms) or atoms[start] != atom:
            return {}
        events = ((event("reference", "expanded"),) if node.tag == "BNF" else
                  (event("terminal", "matched"),) if terminal_events else ())
        return {start + 1: events}
    if node.tag == "seeTheRules":
        return {start: (event("constraint", "external"),)}
    if node.tag not in ("rhs", "alt", "opt", "group"):
        raise ValueError(f"unexpected XML audit construct {node.tag}")
    if node.find("alt") is not None:
        found = {}
        constraints = tuple((f"{path}/{i}", "constraint", "external")
                            for i, child in enumerate(node, 1) if child.tag == "seeTheRules")
        for i, child in enumerate(node, 1):
            if child.tag == "seeTheRules":
                continue
            if child.tag != "alt":
                raise ValueError("mixed XML alternative and sequence")
            for end, events in xml_matches(child, atoms, start, f"{path}/{i}", terminal_events).items():
                found.setdefault(end, (event("choice", str(i)),) + events + constraints)
    else:
        found = {start: ()}
        children = list(node)
        i = 0
        while i < len(children):
            child, child_path = children[i], f"{path}/{i + 1}"
            if child.tag == "repeat":
                raise ValueError("XML repeat has no preceding atom")
            repeated = i + 1 < len(children) and children[i + 1].tag == "repeat"
            following = {}
            for begin, prefix in found.items():
                matches = xml_matches(child, atoms, begin, child_path, terminal_events)
                if repeated:
                    pending = [(end, events, 1) for end, events in matches.items()]
                    matches = {}
                    while pending:
                        end, events, count = pending.pop()
                        if end in matches:
                            continue
                        outcome = "one" if count == 1 else "many"
                        matches[end] = events + ((f"{path}/{i + 2}", "repeat", outcome),)
                        for after, extra in xml_matches(child, atoms, end, child_path, terminal_events).items():
                            if after > end:
                                pending.append((after, events + extra, count + 1))
                for end, events in matches.items():
                    following.setdefault(end, prefix + events)
            found = following
            i += 2 if repeated else 1
    if node.tag == "group":
        found = {end: (event("group", "entered"),) + events for end, events in found.items()}
    if node.tag == "opt":
        found = {end: (event("option", "present"),) + events for end, events in found.items()}
        found[start] = (event("option", "absent"),)
    return found


def xml_sites(node, path="rhs"):
    if node.find("alt") is not None:
        yield path, "choice", tuple(str(i) for i, child in enumerate(node, 1) if child.tag == "alt")
    kinds = {"opt": ("option", ("absent", "present")), "group": ("group", ("entered",)),
             "repeat": ("repeat", ("one", "many")), "BNF": ("reference", ("expanded",)),
             "seeTheRules": ("constraint", ("external",))}
    if node.tag in kinds:
        yield path, *kinds[node.tag]
    for i, child in enumerate(node, 1):
        yield from xml_sites(child, f"{path}/{i}")


class XmlDerivationAudit:
    """Check selected named expansions directly against the corrected XML."""
    def __init__(self, corrected, terminal_events=False):
        self.definitions = {d.attrib["name"]: (i, d.find("rhs"))
                            for i, d in enumerate(corrected, 1)}
        self.hits = defaultdict(set)
        self.c_ast_witnesses = defaultdict(set)
        self.token_witnesses = defaultdict(set)
        self.witness = ""
        self.terminal_events = terminal_events

    def check(self, tree, substitutions):
        ordinal, rhs = self.definitions[tree.symbol]
        if tree.symbol in substitutions:
            if tree.rhs not in substitutions[tree.symbol]:
                raise ValueError(f"unapproved lexical substitution in {tree.symbol!r}")
            self.hits[ordinal, "rhs", "production", "instantiated"].add(self.witness)
            for child in tree.children:
                self.check(child, substitutions)
            return
        atoms = []

        def flatten(node):
            children = iter(node.children)
            for symbol in node.rhs:
                if isinstance(symbol, tuple):
                    atoms.append(symbol)
                else:
                    child = next(children, None)
                    if child is None or child.symbol != symbol:
                        raise ValueError("wrong or missing XML derivation child")
                    if isinstance(symbol, int):
                        flatten(child)
                    else:
                        atoms.append(("BNF", symbol))
                        self.check(child, substitutions)
            if next(children, None) is not None:
                raise ValueError("extra XML derivation child")

        flatten(tree)
        if len(rhs) == 1 and rhs[0].tag == "seeTheRules":
            raise ValueError(f"opaque XML production requires an explicit fixture: {tree.symbol!r}")
        match = xml_matches(rhs, atoms, terminal_events=self.terminal_events).get(len(atoms))
        if match is None:
            raise ValueError(f"CFG expansion disagrees with XML for {tree.symbol!r}")
        self.hits[ordinal, "rhs", "production", "derived"].add(self.witness)
        for path, operation, outcome in match:
            self.hits[ordinal, path, operation, outcome].add(self.witness)


def record_c_ast_subtree(audit, node):
    """Associate named XML productions inside an explicitly checked C AST subtree."""
    ordinal = audit.definitions.get(node.symbol)
    if ordinal is not None:
        audit.c_ast_witnesses[ordinal[0]].add(audit.witness)
    for child in node.children:
        record_c_ast_subtree(audit, child)


def record_token_subtree(audit, node):
    ordinal = audit.definitions.get(node.symbol)
    if ordinal is not None:
        audit.token_witnesses[ordinal[0]].add(audit.witness)
    for child in node.children:
        record_token_subtree(audit, child)


def production_site_rows(audit):
    """Yield every XML site of each required production, including unvisited sites."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    scopes = {int(key.split(":BNF")[1]): rule.scope for key, rule in classified.items()
              if ":BNF" in key}
    for ordinal, rhs in audit.definitions.values():
        if scopes[ordinal] != "required":
            continue
        sites = [("rhs", "production", ("derived",)), *xml_sites(rhs)]
        for route, operation, expected in sites:
            observed = {outcome: witnesses for (number, path, op, outcome), witnesses in audit.hits.items()
                        if (number, path, op) == (ordinal, route, operation)}
            status = "sampled" if set(expected) <= observed.keys() else "unverified"
            if observed and status == "unverified":
                status = "partial"
            if operation == "constraint" or "instantiated" in observed:
                status = "external"
            witnesses = sorted(set().union(*observed.values())) if observed else []
            c_ast = sorted(audit.c_ast_witnesses.get(ordinal, ()))
            yield (ordinal, f"{route}", operation, " ".join(expected),
                   " ".join(sorted(observed)), " ".join(witnesses),
                   " ".join(c_ast), status)


def write_required_site_report(path, audit, runtime_verified):
    """Write the reproducible required-production/site and AST-witness inventory."""
    names = {ordinal: name for name, (ordinal, _) in audit.definitions.items()}
    with Path(path).open("w") as stream:
        out = csv.writer(stream, lineterminator="\n")
        out.writerow(("production", "name", "xml_path", "operation", "expected",
                      "observed", "xml_witnesses", "c_ast_witnesses",
                      "site_c_ast_witnesses", "token_witnesses", "site_token_witnesses", "status"))
        for ordinal, route, operation, expected, observed, witnesses, c_ast, status in production_site_rows(audit):
            site_c_ast = " ".join(sorted(set(witnesses.split()) & set(c_ast.split())))
            tokens = sorted(audit.token_witnesses.get(ordinal, ()))
            site_tokens = " ".join(sorted(set(witnesses.split()) & set(tokens)))
            out.writerow((ordinal, names[ordinal], route, operation, expected, observed,
                          witnesses, c_ast if runtime_verified else "", site_c_ast if runtime_verified else "",
                          " ".join(tokens) if runtime_verified else "",
                          site_tokens if runtime_verified else "", status))


def write_derivation_report(path, audit):
    """Report unvisited sites too; required parents can contain optional features."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    scopes = {int(key.split(":BNF")[1]): rule.scope for key, rule in classified.items()
              if ":BNF" in key}
    with Path(path).open("w") as stream:
        out = csv.writer(stream, lineterminator="\n")
        out.writerow(("production", "parent_scope", "xml_path", "operation", "expected",
                      "observed", "witnesses", "status"))
        for ordinal, rhs in audit.definitions.values():
            sites = [("rhs", "production", ("derived",)), *xml_sites(rhs)]
            for route, operation, expected in sites:
                observed = {outcome: witnesses for (number, p, op, outcome), witnesses in audit.hits.items()
                            if (number, p, op) == (ordinal, route, operation)}
                status = "sampled" if set(expected) <= observed.keys() else "unverified"
                if observed and status == "unverified":
                    status = "partial"
                if operation == "constraint" or "instantiated" in observed:
                    status = "external"
                witnesses = sorted(set().union(*observed.values())) if observed else []
                out.writerow((ordinal, scopes[ordinal], route, operation, " ".join(expected),
                              " ".join(sorted(observed)), " ".join(witnesses), status))


def syntax_groups():
    """Partition the fixed 230-input baseline's 119 missing IDs, not all grammar."""
    groups = {}
    with Path(__file__).with_name("syntax-groups.csv").open() as stream:
        for row in csv.DictReader(stream):
            for number in row["productions"].split():
                ordinal = int(number)
                if ordinal in groups:
                    raise ValueError(f"duplicate syntax classification for {ordinal}")
                groups[ordinal] = row
    if len(groups) != 119:
        raise ValueError("incomplete 230-input baseline syntax classification")
    return groups


def write_syntax_group_report(path, audit, runtime_verified):
    """Keep lexical/prose/optional-parent limits alongside each fixed baseline ID."""
    groups = syntax_groups()
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    rules = {int(key.split(":BNF")[1]): rule for key, rule in classified.items() if ":BNF" in key}
    required = {row[0] for row in production_site_rows(audit)}
    baseline = {number for (number, _, op, _), witnesses in audit.hits.items()
                if op == "production" and any(w.split(":")[0] not in ("expression", "catalog")
                                              for w in witnesses)}
    if groups.keys() != required - baseline:
        raise ValueError("syntax classification differs from fixed 230-input missing set")
    parents = defaultdict(list)
    parent_conditions = defaultdict(set)

    def references(number, node, route="rhs"):
        if node.tag == "BNF":
            child, _ = audit.definitions[node.attrib["name"]]
            parents[child].append(f"{number}:{route}")
            rule = rules[number]
            parent_conditions[child].add(f"{number}:{rule.scope}:{rule.reason}")
        for i, child in enumerate(node, 1):
            references(number, child, f"{route}/{i}")

    for ordinal, rhs in audit.definitions.values():
        references(ordinal, rhs)
    names = {ordinal: name for name, (ordinal, _) in audit.definitions.items()}
    with Path(path).open("w") as stream:
        out = csv.writer(stream, lineterminator="\n")
        out.writerow(("production", "name", "group", "parents", "parent_conditions", "parser", "condition",
                      "xml_witnesses", "c_ast_witnesses", "token_witnesses"))
        for ordinal, group in sorted(groups.items()):
            witnesses = set().union(*(found for (number, _, op, _), found in audit.hits.items()
                                      if number == ordinal and op == "production"))
            out.writerow((ordinal, names[ordinal], group["group"], " ".join(parents[ordinal]),
                          " ; ".join(sorted(parent_conditions[ordinal])),
                          group["parser"], group["condition"], " ".join(sorted(witnesses)),
                          " ".join(sorted(audit.c_ast_witnesses[ordinal])) if runtime_verified else "",
                          " ".join(sorted(audit.token_witnesses[ordinal])) if runtime_verified else ""))


def check_runtime_evidence(path, cases, traces):
    with Path(path).open() as stream:
        rows = list(csv.DictReader(stream))
    keyed = {(row["corpus"], row["source"]): row for row in rows}
    expected = {(case.corpus, case.source): case for case in cases}
    if len(keyed) != len(rows) or keyed.keys() != expected.keys():
        raise ValueError(f"incomplete, duplicate or foreign runtime corpus in {path}")
    for key, row in keyed.items():
        case = expected[key]
        valid = "t" if case.valid else "f"
        if row["valid"] != valid or row["public_accepted"] != valid:
            raise ValueError(f"runtime acceptance disagrees for {key!r}")
        if row["lexemes"] != (traces[key] or ""):
            raise ValueError(f"C token spans disagree with XML lexemes for {key!r}")
        if case.corpus == "lexical" and row["token_value"] != (
                "" if case.fields[1] == "NULL" else case.fields[1][1:-1]):
            raise ValueError(f"C decoded token value disagrees for {key!r}")
        if case.corpus in ("case", "simple_case", "pattern", "aggregate", "arithmetic", "character", "sort",
                           "expression", "catalog"):
            shape = case.fields[1]
            expected_shape = "" if shape == "NULL" else shape[3:-3] if shape.startswith("$q$") else shape[1:-1]
            if row["ast"] != expected_shape:
                raise ValueError(f"C AST disagrees with the XML-checked fixture for {key!r}")


def corpus_words(source):
    scientific = r"(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]*)[Ee][+-]?[A-Za-z_0-9]*"
    single_quoted = r"'(?:''|\\.|[A-Za-z0-9_ ])*'"
    double_quoted = r'"(?:""|\\.|[A-Za-z0-9_ ])*"'
    accent_quoted = r"`(?:``|\\.|[A-Za-z0-9_ ])*`"
    parameter = rf'\$(?:{double_quoted}|{accent_quoted})'
    return list(re.finditer(
        rf"{parameter}|{scientific}|[A-Za-z_0-9]+|{single_quoted}|{double_quoted}|{accent_quoted}"
        r"|<-\[|\]->|-\[|\]-|<=|>=|<>|\|\||::|\.\.|[\[\]()+*/,{}:.=&|!<>-]", source))


def quoted_lexical_rules(rules, characters=ascii_letters + " _0123456789"):
    quoted = dict(rules)
    quoted["character representation"] = [("string literal character",), ("escaped character",)]
    quoted["string literal character"] = [(("token", c),) for c in characters]
    return quoted


def quoted_xml_value(rules, word, characters=ascii_letters + " _0123456789"):
    """Decode the bounded ASCII spelling through its selected XML representation nodes."""
    quoted = quoted_lexical_rules(rules, characters)
    symbol = "delimited identifier" if word[0] == "`" else "character string literal"
    tree = token_derivation(quoted, symbol, [("token", c) for c in word])
    if tree is None:
        raise ValueError("invalid quoted lexical witness")
    mappings = {"escaped reverse solidus": "\\", "escaped quote": "'",
                "escaped double quote": '"', "escaped grave accent": "`",
                "escaped tab": "\t", "escaped backspace": "\b",
                "escaped newline": "\n", "escaped carriage return": "\r",
                "escaped form feed": "\f", "double single quote": "'",
                "double double quote": '"', "double grave accent": "`"}

    def decode(node):
        if node.symbol in mappings:
            return mappings[node.symbol]
        if node.symbol in ("unicode 4 digit escape value", "unicode 6 digit escape value"):
            spelling = "".join(part for _, part in replay_derivation(quoted, node.symbol, node))
            codepoint = int(spelling[2:], 16)
            if codepoint > 0x10ffff or 0xd800 <= codepoint <= 0xdfff:
                raise ValueError("Unicode escape is not a scalar")
            return chr(codepoint)
        if node.symbol == "string literal character":
            return "".join(part for _, part in replay_derivation(quoted, node.symbol, node))
        if node.symbol in ("quote", "double quote", "grave accent"):
            return ""
        return "".join(decode(child) for child in node.children)

    return decode(tree).encode("utf-8").hex()


def derive_corpus_program(rules, source, audit=None):
    """Return a program derivation and the spans of its recognized lexemes."""
    scientific_type = "unsigned decimal in scientific notation"
    scientific = r"(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]*)[Ee][+-]?[A-Za-z_0-9]*"
    words = corpus_words(source)
    cursor = 0
    for word in words:
        if source[cursor:word.start()].strip(" \t\n\r"):
            raise ValueError("unexpected test terminal")
        cursor = word.end()
    if source[cursor:].strip(" \t\n\r"):
        raise ValueError("unexpected test terminal")
    # §21.2 SR31–32 and SR40–41. The two opaque productions
    # are instantiated for the witnessed ASCII repertoire only.
    quoted_rules = quoted_lexical_rules(rules)
    terminals = {symbol[1] for alternatives in rules.values() for rhs in alternatives
                 for symbol in rhs if isinstance(symbol, tuple)}
    lexical = defaultdict(set)
    # The program chart must never construct a scientific literal from
    # separate source lexemes, even when it sees no complete one.
    lexical[scientific_type] = set()
    tokens = []
    trace = []
    for match in words:
        word = match.group()
        if re.fullmatch(scientific, word):
            symbol = scientific_type
            kind = "scientific"
        elif word[0].isdigit():
            symbol = "unsigned decimal integer"
            kind = "extended-integer" if "_" in word or (len(word) > 1 and word[0] == "0") else "integer"
        elif word[0] in ("'", '"'):
            # The bounded corpus uses double-quoted names only after ':' or '.'.
            symbol = ("delimited identifier" if word[0] == '"' and tokens and
                      tokens[-1] in (("token", "."), ("token", ":")) else "character string literal")
            kind = "single-quoted" if word[0] == "'" else "double-quoted"
        elif word[0] == "`":
            symbol = "delimited identifier"
            kind = "delimited-identifier"
        elif word[0] == "$":
            symbol = "general parameter reference"
            kind = "parameter"
        else:
            symbol = None
            kind = {"+": "plus", "-": "minus"}.get(word, "word" if word[0].isalnum() or word[0] == "_" else "punctuation")
        if symbol is None:
            tokens.append(("token", word.upper() if word.upper() in terminals else "id"))
        else:
            if word not in lexical[symbol]:
                if symbol in ("character string literal", "delimited identifier", "general parameter reference"):
                    derivation = token_derivation(quoted_rules, symbol, [("token", c) for c in word])
                else:
                    derivation = token_derivation(rules, symbol, [("token", c) for c in word.upper()])
                if derivation is None:
                    return None, None
                if audit is not None:
                    audit.check(derivation, {
                        name: quoted_rules[name] for name in
                        ("character representation", "string literal character")
                    } if symbol in ("character string literal", "delimited identifier",
                                    "general parameter reference") else {})
                    if audit.witness.startswith(("lexical:", "expression:")) and symbol in (
                            "character string literal", "delimited identifier", "general parameter reference"):
                        record_token_subtree(audit, derivation)
                lexical[symbol].add(word)
            tokens.append(("lexeme", word))
        trace.append(f"{kind}:{match.start()}-{match.end()}")
    # Keep each recognized lexeme atomic in the program chart. Two
    # integers separated by whitespace cannot become a single integer.
    program = dict(rules)
    for symbol, spellings in lexical.items():
        program[symbol] = [(("lexeme", spelling),) for spelling in sorted(spellings)]
    tree = token_derivation(program, "GQL-program", tokens)
    if tree is not None and audit is not None:
        audit.check(tree, {name: program[name] for name in
                          (*lexical, "regular identifier") if name in program})
    return tree, " ".join(trace)


def derives(rules, source):
    """Check the lexical productions before deriving a complete program."""
    return derive_corpus_program(rules, source)[0] is not None


def token_boundary_cases(sql):
    block = re.search(r"DO \$token_boundaries\$(.*?)END \$token_boundaries\$;", sql, re.S)
    if block is None:
        raise ValueError("missing token boundary fixture")
    values = block[1].split("FROM (VALUES\n", 1)[1].split(") AS cases", 1)[0]
    matches = list(re.finditer(r"\(\$q\$(.*?)\$q\$, ('[0-9a-f]*'|NULL)\)", values, re.S))
    if len(matches) != 3 or re.sub(r"[\s,]", "", re.sub(
            r"\(\$q\$.*?\$q\$, ('[0-9a-f]*'|NULL)\)", "", values, flags=re.S)):
        raise ValueError("invalid token boundary fixture")
    return [("boundary", match[1]) for match in matches]


class TokenOccurrenceAudit:
    """Derive lexical wrappers from source spelling, never from C token output."""
    characters = ascii_letters + " _0123456789\u00e9"
    scientific = r"(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]*)[Ee][+-]?[A-Za-z_0-9]*"
    quoted = r"""'(?:''|\\.|[^'\\])*'|"(?:""|\\.|[^"\\])*"|`(?:``|\\.|[^`\\])*`"""
    word = re.compile(rf"\$(?:{quoted})|{scientific}|[A-Za-z_0-9]+|{quoted}"
                      r"|<-\[|\]->|-\[|\]-|<=|>=|<>|\|\||::|\.\.|[\[\]()+*/,{}:.=&|!<>-]", re.S)
    gap = re.compile(r"(?:[ \t\r\n]+|/\*.*?\*/)*", re.S)

    def __init__(self, grammar):
        self.grammar = corrected_grammar(grammar)
        self.rules = productions(grammar)
        self.keywords = {part.text for definition in self.grammar
                         if definition.attrib["name"] in ("reserved word", "pre-reserved word",
                                                         "non-reserved word")
                         for part in definition.iter("kw")}

    def check(self, source, trace):
        expected, rows = self.source(source)
        if trace != (expected or ""):
            raise ValueError(f"C token occurrence disagrees for {source!r}")
        return expected, rows

    def source(self, source):
        if any(ord(character) >= 128 and character != "\u00e9" for character in source):
            raise ValueError("source is outside the bounded occurrence repertoire")
        offsets = [0]
        for character in source:
            offsets.append(offsets[-1] + len(character.encode("utf-8")))
        cursor, trace, rows = 0, [], []
        previous = None
        while True:
            before = cursor
            cursor = self.gap.match(source, cursor).end()
            if source.startswith("/*", cursor):
                return None, []  # Explicitly malformed bounded bracketed comment.
            if cursor == len(source):
                trace.append(f"end:{offsets[before]}:{offsets[cursor]}:{offsets[cursor]}::-")
                if cursor != before:
                    rows.append(("gap", offsets[before], offsets[cursor],
                                 source[before:cursor].encode("utf-8").hex(), "-", "unexpanded-separator", ""))
                return " ".join(trace), rows
            match = self.word.match(source, cursor)
            if match is None:
                raise ValueError(f"source is outside the bounded occurrence scanner: {source!r}")
            word = match[0]
            cursor = match.end()
            upper = word.upper()
            symbol, value = None, "-"
            if re.fullmatch(self.scientific, word):
                symbol, kind = "unsigned decimal in scientific notation", "scientific"
            elif word[0].isdigit():
                symbol = "unsigned decimal integer"
                kind = "extended-integer" if "_" in word or (len(word) > 1 and word[0] == "0") else "integer"
            elif word[0] in ("'", '"', '`', '$'):
                quoted = word[1:] if word[0] == "$" else word
                raw = re.sub(r"\\.", "", quoted[1:-1], flags=re.S).replace(quoted[0] * 2, "")
                if any(character not in self.characters for character in raw):
                    raise ValueError("quoted source is outside the bounded occurrence repertoire")
                symbol = ("general parameter reference" if word[0] == "$" else
                          "delimited identifier" if word[0] == "`" or
                          (word[0] == '"' and previous in (":", ".")) else "character string literal")
                kind = {"'": "single-quoted", '"': "double-quoted", "`": "delimited-identifier",
                        "$": "parameter"}[word[0]]
            elif re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", word):
                kind = "word"
                if upper not in self.keywords:
                    symbol = "regular identifier"
            else:
                kind = {"+": "plus", "-": "minus"}.get(word, "punctuation")
            rules = quoted_lexical_rules(self.rules, self.characters)
            substitutions = {name: rules[name] for name in
                             ("character representation", "string literal character")}
            child = None
            if symbol == "regular identifier":
                # Spelling is checked, but XID membership stays an external obligation.
                rules[symbol] = [(("token", word),)]
                substitutions[symbol] = rules[symbol]
                child = token_derivation(rules, symbol, [("token", word)])
            elif symbol is not None:
                spelling = word.upper() if kind in ("scientific", "integer", "extended-integer") else word
                child = token_derivation(rules, symbol, [("token", c) for c in spelling])
                if child is None:
                    return None, []
            if kind in ("single-quoted", "double-quoted", "delimited-identifier", "parameter"):
                try:
                    value = quoted_xml_value(rules, word[1:] if kind == "parameter" else word,
                                             self.characters)
                except ValueError:
                    return None, []
            elif kind in ("word", "scientific", "integer", "extended-integer"):
                value = word.encode("utf-8").hex()
            wrapper = dict(rules)
            if kind == "word" and symbol is None:
                wrapper["regular identifier"] = []
            if child is not None:
                wrapper[symbol] = [(("lexeme", word),)]
            atoms = [("lexeme", word)] if child is not None else [("token", upper)]
            tree = token_derivation(wrapper, "token", atoms)
            if tree is None:
                raise ValueError(f"no lexical XML wrapper for {word!r}")

            def expand(node):
                if child is not None and node.symbol == symbol:
                    return child
                return Derivation(node.symbol, node.rhs, tuple(expand(c) for c in node.children))

            audit = XmlDerivationAudit(self.grammar, terminal_events=True)
            audit.check(expand(tree), substitutions)
            sites = " ".join(f"{n}:{path}:{op}:{outcome}" for n, path, op, outcome in sorted(audit.hits))
            constraints = " ".join(str(n) for n, path, op, outcome in sorted(audit.hits)
                                   if outcome == "instantiated" or op == "constraint")
            start, end = offsets[match.start()], offsets[match.end()]
            if kind == "punctuation":
                named = {"<>": "not-equal", "<=": "less-equal", ">=": "greater-equal",
                         "||": "concat", "::": "typed", "..": "double-period", "<-[": "left-arrow-bracket",
                         "]->": "bracket-right-arrow", "-[": "minus-bracket", "]-": "bracket-minus"}
                kind = named[word] if word in named else f"ascii-{ord(word):02x}"
            if match.start() != before:
                rows.append(("gap", offsets[before], start,
                             source[before:match.start()].encode("utf-8").hex(), "-", "unexpanded-separator", ""))
            rows.append((kind, start, end, word.encode("utf-8").hex(), value, constraints, sites))
            trace.append(f"{kind}:{offsets[before]}:{start}:{end}:{word.encode('utf-8').hex()}:{value}")
            previous = word


def check_token_occurrences(grammar, paths, report=None):
    sql = (Path(__file__).resolve().parents[1] / "sql/query_binding_tables.sql").read_text()
    expected = {(case.corpus, case.source) for case in corpus_cases(sql)}
    expected.update(token_boundary_cases(sql))
    audit = TokenOccurrenceAudit(grammar)
    checked = {}
    for path in paths:
        with Path(path).open() as stream:
            rows = list(csv.DictReader(stream))
        keyed = {(row["corpus"], row["source"]): row for row in rows}
        if len(rows) != len(keyed) or keyed.keys() != expected:
            raise ValueError("incomplete, duplicate or foreign token-occurrence evidence")
        for key, row in keyed.items():
            if key not in checked:
                checked[key] = audit.check(key[1], row["tokens"])
            trace, _ = checked[key]
            if row["tokens"] != (trace or ""):
                raise ValueError(f"C token occurrence disagrees for {key!r}")
    if not paths:
        raise ValueError("token-occurrence audit requires actual C evidence")
    if report is not None:
        with Path(report).open("w") as stream:
            out = csv.writer(stream, lineterminator="\n")
            out.writerow(("corpus", "source", "occurrence", "kind", "start_byte", "end_byte",
                          "spelling_hex", "value_hex", "external", "xml_sites"))
            for (corpus, source), (trace, rows) in sorted(checked.items()):
                if trace is None:
                    out.writerow((corpus, source, "", "rejected-unobserved", "", "", "", "", "", ""))
                for occurrence, row in enumerate(rows, 1):
                    out.writerow((corpus, source, occurrence, *row))


def check_extended_parameter(grammar, paths):
    """Check one written mandatory parameter with a bounded XID_Continue atom."""
    name = "\u0301"
    rules = productions(grammar)
    rules["identifier extend"] = [(("token", name),)]
    parameter = token_derivation(rules, "general parameter reference",
                                 [("token", "$"), ("token", name)])
    if parameter is None:
        raise ValueError("extended parameter has no XML derivation")
    audit = XmlDerivationAudit(corrected_grammar(grammar), terminal_events=True)
    audit.check(parameter, {"identifier extend": rules["identifier extend"]})
    for ordinal in (621, 707, 710, 713, 715, 790):
        if (ordinal, "rhs", "production", "instantiated" if ordinal == 713 else "derived") not in audit.hits:
            raise ValueError(f"extended parameter XML path omitted {ordinal}")
    selected = dict(rules)
    selected["general parameter reference"] = [(("lexeme", f"${name}"),)]
    # The public SQL carrier is integer; avoid an unrelated optional expression family.
    selected["value expression"] = [("common value expression",)]
    selected["common value expression"] = [("numeric value expression",)]
    program = token_derivation(selected, "GQL-program", [
        ("token", "RETURN"), ("lexeme", f"${name}"), ("token", "AS"), ("token", "id")])
    if program is None:
        raise ValueError("extended parameter RETURN has no program derivation")
    audit.check(program, {"general parameter reference": selected["general parameter reference"],
                          "regular identifier": selected["regular identifier"]})
    if not {(459, "rhs", "production", "derived"), (460, "rhs", "production", "derived")} <= audit.hits.keys():
        raise ValueError("mandatory dynamic parameter expression path was not selected")
    check_extended_parameter_evidence(paths)


def check_extended_parameter_evidence(paths):
    # These are independently fixed source-byte expectations, not C-derived.
    name = "\u0301"
    source = f"RETURN ${name} AS v"
    trace = ("word:0:0:6:52455455524e:52455455524e "
             "parameter:6:7:10:24cc81:cc81 word:10:11:13:4153:4153 "
             "word:13:14:15:76:76 end:15:15:15::-")
    if not paths:
        raise ValueError("extended parameter audit requires actual C and public evidence")
    for path in paths:
        with Path(path).open(newline="") as stream:
            rows = list(csv.DictReader(stream))
        if len(rows) != 1 or rows[0] != {
                "source": source, "syntax": f"P[{name}]", "tokens": trace, "public_value": "t"}:
            raise ValueError("extended parameter C/public evidence disagrees")


OTHER_DIGIT_UCD_SHA256 = (
    "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f",
    "2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c",
)


def check_other_digit_ucd(paths):
    """Verify the bounded external §21.4 SR2 witnesses against both UCDs."""
    if len(paths) != 2:
        raise ValueError("other digit audit requires Unicode 16 and 17 UnicodeData")
    expected = {"0035": ("Nd", "5"), "0665": ("Nd", "5"),
                "104A5": ("Nd", "5"), "00B2": ("No", "")}
    for path, digest in zip(paths, OTHER_DIGIT_UCD_SHA256):
        data = Path(path).read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError("unexpected UnicodeData version or contents")
        records = [line.split(";") for line in data.decode("utf-8").splitlines()]
        selected = [row for row in records if row[0] in expected]
        if len(selected) != len(expected) or {
                row[0]: (row[2], row[6]) for row in selected} != expected:
            raise ValueError("unexpected decimal-digit UCD properties")


def check_other_digit_derivation(grammar, digit):
    """Expand a complete mandatory RETURN down to one independently chosen digit."""
    if digit not in ("5", "\u0665", "\U000104a5"):
        raise ValueError("digit is outside the bounded fixture")
    corrected = corrected_grammar(grammar)
    if (corrected[781].attrib["name"] != "other digit" or
            [part.tag for part in corrected[781].find("rhs")] != ["seeTheRules"]):
        raise ValueError("other digit is not the expected external XML production")
    rules = productions(grammar)
    rules["regular identifier"] = [(("token", "v"),)]
    substitutions = {"regular identifier": rules["regular identifier"]}
    if digit != "5":
        rules["other digit"] = [(("token", digit),)]
        substitutions["other digit"] = rules["other digit"]
    integer = token_derivation(rules, "unsigned decimal integer", [("token", digit)])
    if integer is None:
        raise ValueError("digit has no unsigned decimal integer derivation")
    selected = dict(rules)
    selected["unsigned decimal integer"] = [(("lexeme", digit),)]
    selected["procedure specification"] = [("query specification",)]
    selected["value expression"] = [("common value expression",)]
    selected["common value expression"] = [("numeric value expression",)]
    tree = token_derivation(selected, "GQL-program", [
        ("token", "RETURN"), ("lexeme", digit), ("token", "AS"), ("token", "v")])
    if tree is None:
        raise ValueError("mandatory numeric RETURN has no XML derivation")

    def expand(node):
        if node.symbol == "unsigned decimal integer":
            return integer
        return Derivation(node.symbol, node.rhs, tuple(expand(child) for child in node.children))

    audit = XmlDerivationAudit(corrected, terminal_events=True)
    audit.check(expand(tree), substitutions)
    required = (1, 2, 4, 28, 33, 34, 37, 38, 96, 97, 100, 101, 107, 127,
                128, 129, 130, 131, 451, 443, 444, 523, 524, 525, 526,
                452, 454, 455, 457, 629, 664, 665, 671, 673, 778)
    if any((ordinal, "rhs", "production", "derived") not in audit.hits for ordinal in required):
        raise ValueError("mandatory numeric RETURN XML path changed")
    external = (782, "rhs", "production", "instantiated") in audit.hits
    if external != (digit != "5"):
        raise ValueError("wrong standard/other digit alternative")


def check_other_digit_evidence(paths):
    # These spellings, spans, scanner values and AST values are fixture expectations,
    # independent of the C output. Offsets count UTF-8 bytes, not characters.
    expected = {
        "RETURN 5 AS v": ("integer:6:7:8:35:35", 8),
        "RETURN \u0665 AS v": ("integer:6:7:9:d9a5:35", 9),
        "RETURN \U000104a5 AS v": ("integer:6:7:11:f09092a5:35", 11),
    }
    if len(paths) != 2:
        raise ValueError("other digit audit requires one PG18 and one PG19 evidence file")
    rows_expected = {}
    for source, (number, end) in expected.items():
        trace = (f"word:0:0:6:52455455524e:52455455524e {number} "
                 f"word:{end}:{end + 1}:{end + 3}:4153:4153 "
                 f"word:{end + 3}:{end + 4}:{end + 5}:76:76 "
                 f"end:{end + 5}:{end + 5}:{end + 5}::-")
        rows_expected[source] = {"source": source, "syntax": "5", "tokens": trace,
                                 "public_value": "5", "feature_count": "0"}
    versions = set()
    for path in paths:
        with Path(path).open(newline="") as stream:
            reader = csv.DictReader(stream)
            fields = (*next(iter(rows_expected.values())), "server_version_num", "unicode_version")
            if (reader.fieldnames is None or len(reader.fieldnames) != len(fields) or
                    set(reader.fieldnames) != set(fields)):
                raise ValueError("other digit evidence has missing or unexpected columns")
            rows = list(reader)
        identities = {(row["server_version_num"], row["unicode_version"]) for row in rows}
        if len(identities) != 1:
            raise ValueError("inconsistent server/Unicode identity within evidence file")
        server, unicode = identities.pop()
        if not re.fullmatch(r"[0-9]{6}", server):
            raise ValueError("invalid observed server_version_num")
        identity = (int(server) // 10000, unicode)
        if identity not in {(18, "16.0"), (19, "17.0")} or identity in versions:
            raise ValueError("other digit evidence requires distinct PG18/16 and PG19/17 observations")
        versions.add(identity)
        rows = [{key: value for key, value in row.items()
                 if key not in ("server_version_num", "unicode_version")} for row in rows]
        keyed = {row["source"]: row for row in rows}
        if len(rows) != len(keyed) or keyed != rows_expected:
            raise ValueError("other digit C/public evidence disagrees")


def check_other_digit(xml_path, ucd_paths, evidence_paths):
    check_other_digit_evidence(evidence_paths)
    data = Path(xml_path).read_bytes()
    if hashlib.sha256(data).hexdigest() != "24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f":
        raise ValueError("unexpected official original BNF contents")
    grammar = ET.fromstring(data)
    check_other_digit_ucd(ucd_paths)
    for digit in ("5", "\u0665", "\U000104a5"):
        check_other_digit_derivation(grammar, digit)


def check_return_alias_evidence(paths):
    if len(paths) != 2:
        raise ValueError("return alias bridge requires one PG18 and one PG19 file")
    versions = set()
    for path in paths:
        with Path(path).open(newline="") as stream:
            reader = csv.DictReader(stream)
            fields = ("source", "syntax", "syntax_state", "public_values", "public_state",
                      "feature_count", "graph_feature_count", "identity_ok", "server_version_num")
            if reader.fieldnames != list(fields):
                raise ValueError("unexpected return alias evidence columns")
            rows = list(reader)
        servers = {row["server_version_num"] for row in rows}
        if len(servers) != 1:
            raise ValueError("inconsistent return alias server version")
        server = servers.pop()
        if not re.fullmatch(r"[0-9]{6}", server):
            raise ValueError("invalid return alias server version")
        major = int(server) // 10000
        if major not in (18, 19) or major in versions:
            raise ValueError("return alias evidence requires distinct PG18 and PG19")
        versions.add(major)
        expected = {}
        for suffix in ("n", "n AS n", "TRUE"):
            accepted = suffix != "TRUE"
            source = f"MATCH (n:N) RETURN {suffix}"
            expected[source] = dict(zip(fields, (
                source, "VAR[n] AS n" if accepted else "",
                "00000" if accepted else "42000", "{7,11}" if accepted else "",
                "00000" if accepted else "42000", "1" if accepted else "",
                "1" if accepted else "", "t" if accepted else "", server)))
        keyed = {row["source"]: row for row in rows}
        if len(rows) != len(keyed) or keyed != expected:
            raise ValueError("return alias AST/public evidence disagrees")


def check_return_alias_derivations(grammar):
    corrected = corrected_grammar(grammar)
    rules = productions(grammar)
    for parent, child in (("procedure specification", "query specification"),
                          ("statement", "composite query statement"),
                          ("linear query statement", "ambient linear query statement")):
        rules[parent] = [(child,)]
    for suffix in ("n", "n AS n", "TRUE"):
        audit = XmlDerivationAudit(corrected)
        audit.witness = source = f"MATCH (n:N) RETURN {suffix}"
        tree, _ = derive_corpus_program(rules, source, audit)
        if tree is None:
            raise ValueError("return alias program has no corrected XML derivation")
        for ordinal in (33, 38, 101, 107, 128, 129, 130, 131):
            if (ordinal, "rhs", "production", "derived") not in audit.hits:
                raise ValueError(f"mandatory return alias path omitted {ordinal}")
        outcomes = {key[3] for key in audit.hits if key[:3] == (131, "rhs/2", "option")}
        explicit = suffix == "n AS n"
        if outcomes != ({"present"} if explicit else {"absent"}):
            raise ValueError("wrong return item alias XML option branch")
        if ((132, "rhs", "production", "derived") in audit.hits) != explicit:
            raise ValueError("wrong return item alias XML child")
        # TRUE derives in BNF, but is rejected by the separate SR8(b) condition.


def check_return_alias(xml_path, evidence_paths):
    check_return_alias_evidence(evidence_paths)
    data = Path(xml_path).read_bytes()
    if hashlib.sha256(data).hexdigest() != "24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f":
        raise ValueError("unexpected official original BNF contents")
    check_return_alias_derivations(ET.fromstring(data))


IDENTIFIER_BRIDGE_NAMES = ("a", "\u03b1\u0308", "\U00010940\u0308", "\u0308a")


def identifier_bridge_ucd(ucd_paths, property_paths):
    """Resolve only this slice's code points, never a Python XID approximation."""
    digests = ("39d35161f2954497f69e08bdb9e701493f476a3d30222de20028feda36c1dabd",
               "24c7fed1195c482faaefd5c1e7eb821c5ee1fb6de07ecdbaa64b56a99da22c08")
    if len(ucd_paths) != 2 or len(property_paths) != 2:
        raise ValueError("identifier bridge requires Unicode 16 and 17 data")
    characters = set("".join(IDENTIFIER_BRIDGE_NAMES) + "ABSTRACTx")
    result = []
    for version, ucd, properties, ucd_hash, property_hash in zip(
            (16, 17), ucd_paths, property_paths, OTHER_DIGIT_UCD_SHA256, digests):
        data, props = Path(ucd).read_bytes(), Path(properties).read_bytes()
        if (hashlib.sha256(data).hexdigest() != ucd_hash or
                hashlib.sha256(props).hexdigest() != property_hash):
            raise ValueError("unexpected identifier Unicode data version or contents")
        records = {int(row[0], 16): row[2] for line in data.decode().splitlines()
                   if (row := line.split(";"))}
        if (records[0x03b1] != "Ll" or records[0x0308] != "Mn" or
                records.get(0x10940) != ("Lo" if version == 17 else None)):
            raise ValueError("unexpected identifier code-point categories")
        allowed = {"XID_Start": set(), "XID_Continue": set()}
        for line in props.decode().splitlines():
            parts = line.split("#")[0].strip().split(";")
            if len(parts) != 2 or parts[1].strip() not in allowed:
                continue
            bounds = parts[0].strip().split("..")
            lo, hi = int(bounds[0], 16), int(bounds[-1], 16)
            allowed[parts[1].strip()].update(c for c in characters if lo <= ord(c) <= hi)
        if ("\u03b1" not in allowed["XID_Start"] or "\u0308" in allowed["XID_Start"] or
                "\u0308" not in allowed["XID_Continue"] or
                ("\U00010940" in allowed["XID_Start"]) != (version == 17)):
            raise ValueError("unexpected bounded XID properties")
        result.append(allowed)
    return result


def identifier_bridge_cases():
    return [(name, name) for name in IDENTIFIER_BRIDGE_NAMES] + [
        ("\u03b1\u0308", "a"), ("\U00010940\u0308", "a"),
        ("ABSTRACT", "ABSTRACT"), ("ABSTRACTx", "ABSTRACTx")]


def identifier_bridge_source(name, reference=None):
    return f"RETURN TRUE AS {name} ORDER BY {name if reference is None else reference}"


def identifier_bridge_trace(name, reference=None):
    reference = name if reference is None else reference
    source = identifier_bridge_source(name, reference)
    # This fixture schedule is independent of observed token kinds/boundaries.
    words = ("RETURN", "TRUE", "AS", name, "ORDER", "BY", reference)
    cursor, trace = 0, []
    for word in words:
        start = source.index(word, cursor)
        end = start + len(word)
        before, begin, after = (len(source[:p].encode("utf-8")) for p in (cursor, start, end))
        spelling = word.encode("utf-8").hex()
        trace.append(f"word:{before}:{begin}:{after}:{spelling}:{spelling}")
        cursor = end
    end = len(source.encode("utf-8"))
    trace.append(f"end:{end}:{end}:{end}::-")
    return " ".join(trace)


def check_identifier_derivation(grammar, name, allowed, reference=None):
    reference = name if reference is None else reference
    if name not in (*IDENTIFIER_BRIDGE_NAMES, "ABSTRACTx"):
        raise ValueError("identifier is outside the bounded fixture")
    if name[0] not in allowed["XID_Start"] or any(
            c not in allowed["XID_Continue"] for c in name[1:]):
        return False
    corrected = corrected_grammar(grammar)
    for ordinal, symbol in ((712, "identifier start"), (713, "identifier extend")):
        definition = corrected[ordinal - 1]
        if (definition.attrib["name"] != symbol or
                [part.tag for part in definition.find("rhs")] != ["seeTheRules"]):
            raise ValueError("unexpected external identifier XML production")
    rules = productions(grammar)
    substitutions = {}
    for symbol, property in (("identifier start", "XID_Start"), ("identifier extend", "XID_Continue")):
        rules[symbol] = [(("token", c),) for c in sorted(allowed[property])]
        substitutions[symbol] = rules[symbol]
    # The older program compiler folds names to atomic "id"; restore this
    # bounded expansion and check it independently against XML below.
    repeated = max(key for key in rules if isinstance(key, int)) + 1
    rules[repeated] = [("identifier extend",), ("identifier extend", repeated)]
    rules["regular identifier"] = [("identifier start",), ("identifier start", repeated)]
    trees = {word: token_derivation(rules, "regular identifier", [("token", c) for c in word])
             for word in (name, reference)}
    if any(tree is None for tree in trees.values()):
        raise ValueError("regular identifier has no XML derivation")
    selected = dict(rules)
    selected["regular identifier"] = [(("lexeme", word),) for word in trees]
    selected["procedure specification"] = [("query specification",)]
    selected["statement"] = [("composite query statement",)]
    selected["linear query statement"] = [("ambient linear query statement",)]
    selected["value expression"] = [("boolean value expression",)]
    tokens = [("lexeme", word) if word in trees else ("token", word)
              for word in ("RETURN", "TRUE", "AS", name, "ORDER", "BY", reference)]
    tree = token_derivation(selected, "GQL-program", tokens)
    if tree is None:
        raise ValueError("identifier alias/reference query has no XML derivation")

    def expand(node):
        if node.symbol == "regular identifier":
            return trees[node.rhs[0][1]]
        return Derivation(node.symbol, node.rhs, tuple(expand(child) for child in node.children))

    audit = XmlDerivationAudit(corrected, terminal_events=True)
    audit.check(expand(tree), substitutions)
    for ordinal in (33, 38, 101, 107, 128, 132, 280, 283, 706, 709):
        if (ordinal, "rhs", "production", "derived") not in audit.hits:
            raise ValueError(f"mandatory alias/reference path omitted {ordinal}")
    for ordinal, expected in ((712, True), (713, len(name) > 1 or len(reference) > 1)):
        if ((ordinal, "rhs", "production", "instantiated") in audit.hits) != expected:
            raise ValueError("wrong bounded start/extend instantiation")
    return True


def check_identifier_evidence(paths):
    if len(paths) != 2:
        raise ValueError("identifier bridge requires one PG18 and one PG19 file")
    versions = set()
    for path in paths:
        with Path(path).open(newline="") as stream:
            reader = csv.DictReader(stream)
            fields = ("source", "tokens", "syntax", "public_values", "token_state", "syntax_state",
                      "public_state", "feature_count", "server_version_num", "unicode_version")
            if reader.fieldnames != list(fields):
                raise ValueError("unexpected identifier evidence columns")
            rows = list(reader)
        identities = {(row["server_version_num"], row["unicode_version"]) for row in rows}
        if len(identities) != 1:
            raise ValueError("inconsistent identifier evidence version")
        server, unicode = identities.pop()
        if not re.fullmatch(r"[0-9]{6}", server):
            raise ValueError("invalid identifier evidence server version")
        identity = (int(server) // 10000, unicode)
        if identity not in {(18, "16.0"), (19, "17.0")} or identity in versions:
            raise ValueError("identifier evidence requires distinct PG18/16 and PG19/17")
        versions.add(identity)
        expected = {}
        for name, reference in identifier_bridge_cases():
            lexical = name != "\u0308a" and (name != "\U00010940\u0308" or identity[0] == 19)
            parsed = lexical and name != "ABSTRACT"
            accepted = parsed and name == reference
            expected[identifier_bridge_source(name, reference)] = dict(
                source=identifier_bridge_source(name, reference),
                tokens=identifier_bridge_trace(name, reference) if lexical else "",
                syntax=f"TRUE AS {name} ORDER {reference}:ASC" if parsed else "",
                public_values="{t}" if accepted else "",
                token_state="00000" if lexical else "42000",
                syntax_state="00000" if parsed else "42000",
                public_state="00000" if accepted else "42000",
                feature_count="0" if accepted else "",
                server_version_num=server, unicode_version=unicode)
        keyed = {row["source"]: row for row in rows}
        if len(rows) != len(keyed) or keyed != expected:
            raise ValueError("identifier token/AST/public evidence disagrees")


def check_identifier_bridge(xml_path, ucd_paths, property_paths, evidence_paths):
    check_identifier_evidence(evidence_paths)
    data = Path(xml_path).read_bytes()
    if hashlib.sha256(data).hexdigest() != "24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f":
        raise ValueError("unexpected official original BNF contents")
    grammar = ET.fromstring(data)
    check_pre_reserved_tokens(grammar, evidence_paths)
    for version, allowed in zip((16, 17), identifier_bridge_ucd(ucd_paths, property_paths)):
        for name, reference in identifier_bridge_cases():
            if name == "ABSTRACT":
                continue  # Valid pre-reserved token, not a valid written regular identifier.
            expected = name != "\u0308a" and (name != "\U00010940\u0308" or version == 17)
            if check_identifier_derivation(grammar, name, allowed, reference) != expected:
                raise ValueError("bounded identifier admissibility changed")


def check_pre_reserved_tokens(grammar, paths):
    audit = TokenOccurrenceAudit(grammar)
    for path in paths:
        with Path(path).open(newline="") as stream:
            rows = list(csv.DictReader(stream))
        for name in ("ABSTRACT", "ABSTRACTx"):
            matches = [row for row in rows if row["source"] == identifier_bridge_source(name)]
            if len(matches) != 1:
                raise ValueError("missing or duplicate pre-reserved branch evidence")
            _, occurrences = audit.check(matches[0]["source"], matches[0]["tokens"])
            selected = [row for row in occurrences if row[3] == name.encode().hex()]
            if len(selected) != 2:
                raise ValueError("pre-reserved alias/reference occurrence count changed")
            for occurrence in selected:
                sites = occurrence[6].split()
                if (("718:rhs:production:derived" in sites) != (name == "ABSTRACT") or
                        ("709:rhs:production:instantiated" in sites) != (name == "ABSTRACTx")):
                    raise ValueError("pre-reserved keyword/regular identifier XML branch changed")


def separator_cases(sql):
    opening, closing = "DO $separator_occurrences$", "END $separator_occurrences$;"
    if sql.count(opening) != 1 or sql.count(closing) != 1:
        raise ValueError("missing or duplicate separator fixture")
    block = sql.split(opening)[1].split(closing)[0]
    match = re.search(r"FOR item IN SELECT \* FROM \(VALUES\s*(.*?)\s*\) AS cases", block, re.S)
    if match is None:
        raise ValueError("missing separator fixture rows")
    pattern = r"\(\$q\$(.*?)\$q\$, '(ok|parse-error|lex-error)', '(mandatory|GB02|GB03|GB03-eof)'\)"
    rows = re.findall(pattern, match[1], re.S)
    if len(rows) != 12 or re.sub(r"[\s,]", "", re.sub(pattern, "", match[1], flags=re.S)):
        raise ValueError("invalid separator fixture rows")
    result = [(source.replace("<TAB>", "\t").replace("<CR>", "\r").replace("<LF>", "\n"), outcome, feature)
              for source, outcome, feature in rows]
    if len({source for source, _, _ in result}) != len(result):
        raise ValueError("duplicate separator fixture")
    return result


class SeparatorOccurrenceAudit(TokenOccurrenceAudit):
    """Keep optional simple comments separate from the original occurrence metric."""
    gap = re.compile(r"(?:[ \t\r\n]+|/\*.*?\*/|//[^\r\n]*(?:\r\n|\r|\n|$)"
                     r"|--[^\r\n]*(?:\r\n|\r|\n|$))*", re.S)

    def separator(self, text):
        """Check written gap pieces against XML, with explicit bounded prose atoms."""
        atoms, whitespace, contents, simple, newlines = [], set(), set(), set(), set()
        cursor = 0
        while cursor < len(text):
            c = text[cursor]
            if c in " \t\r\n":
                atoms.append(("white", c))
                whitespace.add(c)
                cursor += 1
            elif text.startswith("/*", cursor):
                end = text.find("*/", cursor + 2)
                if end < 0:
                    raise ValueError("unterminated bracketed separator")
                body = text[cursor + 2:end]
                if any(c not in " abcdefilmnorstw\u00e9\n" for c in body):
                    raise ValueError("bracketed separator outside bounded prose")
                contents.add(body)
                atoms.extend((("token", "/*"), ("content", body), ("token", "*/")))
                cursor = end + 2
            elif text.startswith(("//", "--"), cursor):
                end = cursor + 2
                while end < len(text) and text[end] not in "\r\n":
                    end += 1
                if end == len(text):
                    return "optional-eof-extension", ""
                body = text[cursor + 2:end]
                if any(c not in " acdenotil" for c in body):
                    raise ValueError("simple comment outside bounded prose")
                newline = "\r\n" if text.startswith("\r\n", end) else text[end]
                atoms.append(("token", text[cursor:cursor + 2]))
                atoms.extend(("simple", char) for char in body)
                simple.update(body)
                atoms.append(("newline", newline))
                newlines.add(newline)
                cursor = end + len(newline)
            else:
                raise ValueError("separator outside bounded repertoire")
        rules = dict(self.rules)
        substitutions = {
            "whitespace": [(("white", c),) for c in sorted(whitespace)],
            "bracketed comment contents": [(("content", c),) for c in sorted(contents)],
            "simple comment character": [(("simple", c),) for c in sorted(simple)],
            "newline": [(("newline", c),) for c in sorted(newlines)],
        }
        rules.update(substitutions)
        tree = token_derivation(rules, "separator", atoms)
        if tree is None:
            raise ValueError(f"gap has no bounded separator XML derivation: {text!r}")
        audit = XmlDerivationAudit(self.grammar, terminal_events=True)
        audit.check(tree, substitutions)
        sites = " ".join(f"{n}:{path}:{op}:{outcome}" for n, path, op, outcome in sorted(audit.hits))
        return "bounded-prose-atoms", sites


def check_separator_occurrences(grammar, paths, report=None):
    sql = (Path(__file__).resolve().parents[1] / "sql/query_binding_tables.sql").read_text()
    cases = {source: (outcome, feature) for source, outcome, feature in separator_cases(sql)}
    audit = SeparatorOccurrenceAudit(grammar)
    checked = {}
    if not paths:
        raise ValueError("separator audit requires actual C and public evidence")
    for path in paths:
        with Path(path).open(newline="") as stream:
            rows = list(csv.DictReader(stream))
        keyed = {row["source"]: row for row in rows}
        if len(rows) != len(keyed) or keyed.keys() != cases.keys():
            raise ValueError("incomplete, duplicate or foreign separator evidence")
        for source, row in keyed.items():
            outcome, feature = cases[source]
            expected = ("00000", "t", feature.removesuffix("-eof") if feature != "mandatory" else "",
                        "00000") if outcome == "ok" else (
                            "42000", "", "", "42000" if outcome == "lex-error" else "00000")
            actual = tuple(row[name] for name in ("public_state", "public_value", "feature", "token_state"))
            if actual != expected:
                raise ValueError(f"separator public/flag/token state disagrees for {source!r}")
            if outcome == "lex-error":
                if row["tokens"]:
                    raise ValueError(f"rejected separator has a token trace: {source!r}")
                continue
            _, occurrences = audit.check(source, row["tokens"])
            gaps = []
            raw = source.encode("utf-8")
            for kind, start, end, spelling, _, _, _ in occurrences:
                if kind == "gap":
                    text = raw[start:end].decode("utf-8")
                    if text.encode("utf-8").hex() != spelling:
                        raise ValueError("separator byte span disagrees")
                    status, sites = audit.separator(text)
                    if status == "optional-eof-extension" and feature != "GB03-eof":
                        raise ValueError("unapproved simple comment EOF extension")
                    gaps.append((start, end, spelling, status, sites))
            if source in checked and checked[source] != gaps:
                raise ValueError(f"separator evidence disagrees between servers: {source!r}")
            checked[source] = gaps
    if report is not None:
        with Path(report).open("w") as stream:
            out = csv.writer(stream, lineterminator="\n")
            out.writerow(("source", "outcome", "feature", "start_byte", "end_byte",
                          "spelling_hex", "scope", "xml_sites"))
            for source, gaps in sorted(checked.items()):
                for start, end, spelling, scope, sites in gaps:
                    out.writerow((source, *cases[source], start, end, spelling, scope, sites))


def directory_cases(sql):
    """Reuse the existing GC04 rejects and root controls, not optional USE inputs."""
    def block(label):
        opening, closing = f"DO ${label}$", f"END ${label}$;"
        if sql.count(opening) != 1 or sql.count(closing) != 1:
            raise ValueError(f"missing or duplicate {label} block")
        return sql.split(opening)[1].split(closing)[0]

    def strings(values, count):
        pattern = r"\('((?:''|[^'])*)'\)"
        found = re.findall(pattern, values)
        if len(found) != count or re.sub(r"[\s,]", "", re.sub(pattern, "", values)):
            raise ValueError("unrecognized directory VALUES fixture")
        return [value.replace("''", "'") for value in found]

    catalog = block("catalog_open")
    values = re.findall(r"FOR definition IN VALUES\s+(.*?)\s+LOOP", catalog, re.S)
    if len(values) != 1:
        raise ValueError("missing or duplicate catalog directory fixture")
    cases = [(f"CREATE GRAPH {path} ANY", False) for path in strings(values[0], 14)]
    values = re.findall(r"FOR stmt IN VALUES\s+(.*?)\s+LOOP", block("directory_boundary"), re.S)
    if len(values) != 2:
        raise ValueError("missing or duplicate directory boundary fixture")
    for rows, count in zip(values, (4, 2)):
        cases.extend((source, False) for source in strings(rows, count))
    controls = re.findall(r"PERFORM pg_temp.record_directory_evidence\('([^']+)','00000',''\);", catalog)
    if len(controls) != 2 or any(catalog.count(f"gql.request('{source}')") != 1 for source in controls):
        raise ValueError("missing or unexecuted directory root control")
    cases.extend((source, True) for source in controls)
    if len({source for source, _ in cases}) != 22:
        raise ValueError("duplicate directory source")
    return cases


DESCRIPTOR_PARENTS = {
    359: ("value type", {47, 357, 403, 414, 416, 427, 478}),
    361: ("predefined type", {359}),
    362: ("boolean type", {361}),
    363: ("character string type", {361}),
    368: ("numeric type", {361}),
    369: ("exact numeric type", {368}),
    370: ("binary exact numeric type", {369}),
    371: ("signed binary exact numeric type", {370}),
    373: ("verbose binary exact numeric type", {371, 372}),
    377: ("approximate numeric type", {368}),
}

EXTERNAL_ROOT_EXPECTATIONS = {
    605: ("authorization identifier", {"rhs/1": "identifier"}, ()),
    622: ("graph pattern variable",
         {"rhs/1/1": "element variable", "rhs/2/1": "path or subpath variable"}, ()),
    628: ("literal", {"rhs/1/1": "signed numeric literal", "rhs/2/1": "general literal"},
          ("456:rhs/1/1",)),
    662: ("signed numeric literal", {"rhs/1/1": "sign", "rhs/2": "unsigned numeric literal"},
          ("628:rhs/1/1",)),
    708: ("non-delimited identifier",
          {"rhs/1/1": "regular identifier", "rhs/2/1": "extended identifier"}, ()),
    757: ("truncating whitespace", {}, ()),
    758: ("bidirectional control character", {}, ()),
    772: ("GQL terminal character",
          {"rhs/1/1": "GQL language character", "rhs/2/1": "other language character"}, ()),
}
EXTERNAL_ROOT_BRANCH_SCOPES = {
    623: ("excluded", "G004 G048 path or subpath variables"),
    624: ("required", "Names of labels properties parameters and element bindings"),
    630: ("required", "Quoted literals and identifier escapes with embedded zero"),
    706: ("required", "Regular and delimited identifiers"),
    707: ("required", "Token boundaries and equivalence of identifiers including parameters"),
    709: ("required", "Regular and delimited identifiers"),
    710: ("required", "Token boundaries and equivalence of identifiers including parameters"),
    773: ("required", "Character repertoire including escape digits and punctuation"),
    814: ("required", "Character repertoire including escape digits and punctuation"),
}
EXTERNAL_ROOT_BRANCH_PARENTS = {
    623: ("622:rhs/2/1",),
    624: ("203:rhs/2", "622:rhs/1/1"),
    709: ("318:rhs/1", "350:rhs/1", "351:rhs/1", "607:rhs/1",
          "610:rhs/1/1", "615:rhs/1/1", "626:rhs/1", "627:rhs/1",
          "705:rhs/1/1", "706:rhs/1/1", "708:rhs/1/1"),
    710: ("707:rhs/1/1", "708:rhs/2/1"),
}


# Exact direct references, including distinct repeated references in one parent.
# Lexical union/repertoire parents are not written-program witnesses.
FEATURE_ARM_PARENTS = {
    720: ("multiset alternation operator", "192:rhs/2 192:rhs/4/1/1 250:rhs/2 250:rhs/4/1/1 721:rhs/38/1"),
    723: ("bracket tilde right arrow", "217:rhs/3 721:rhs/3/1"),
    731: ("left arrow", "220:rhs/1/1 346:rhs/3 721:rhs/14/1"),
    732: ("left arrow tilde", "220:rhs/4/1 263:rhs/1 721:rhs/16/1"),
    734: ("left arrow tilde bracket", "216:rhs/1 721:rhs/17/1"),
    735: ("left minus right", "220:rhs/6/1 721:rhs/18/1"),
    736: ("left minus slash", "241:rhs/1 246:rhs/1 721:rhs/19/1"),
    737: ("left tilde slash", "244:rhs/1 721:rhs/20/1"),
    741: ("minus slash", "243:rhs/1 247:rhs/1 721:rhs/24/1"),
    743: ("right arrow", "220:rhs/3/1 348:rhs/2/1 721:rhs/26/1"),
    745: ("right bracket tilde", "174:rhs/3 214:rhs/3 216:rhs/3 338:rhs/3 721:rhs/28/1"),
    746: ("right double arrow", "721:rhs/29/1 771:rhs/1/1"),
    747: ("slash minus", "241:rhs/3 247:rhs/3 721:rhs/30/1"),
    748: ("slash minus right", "243:rhs/3 246:rhs/3 721:rhs/31/1"),
    749: ("slash tilde", "242:rhs/3 244:rhs/3 721:rhs/32/1"),
    750: ("slash tilde right", "245:rhs/3 721:rhs/33/1"),
    751: ("tilde left bracket", "174:rhs/1 214:rhs/1 217:rhs/1 338:rhs/1 721:rhs/34/1"),
    752: ("tilde right arrow", "220:rhs/5/1 721:rhs/35/1"),
    753: ("tilde slash", "242:rhs/1 245:rhs/1 721:rhs/36/1"),
    789: ("commercial at", "636:rhs/1 783:rhs/7/1"),
    797: ("left bracket", "403:rhs/2/1 496:rhs/2 508:rhs/2 783:rhs/14/1"),
    801: ("percent", "231:rhs/1 783:rhs/29/1"),
    804: ("question mark", "198:rhs/2 257:rhs/2 783:rhs/20/1"),
    808: ("right bracket", "403:rhs/2/3 496:rhs/4 508:rhs/4 783:rhs/24/1"),
    811: ("tilde", "220:rhs/2/1 261:rhs/1 264:rhs/1 349:rhs/2/1 783:rhs/30/1"),
}
FEATURE_ARM_PARENT_REASONS = {
    **dict.fromkeys((192, 198, 214, 216, 217, 220),
                    "Exclude alternation union quantified parenthesized and extended edge forms G030 to G038 and G043 to G045"),
    **dict.fromkeys((241, 242, 243, 244, 245, 246, 247, 250, 257, 261, 263, 264),
                    "G080 through G082"),
    **dict.fromkeys((338, 346, 348, 349),
                    "Edge definitions and endpoint declarations belong to graph types or constrained references"),
    174: "GD01",
    231: "Exclude explicit wildcard G074",
    403: "List types and constructors need GV50 including the internal group list characteristic",
    496: "GE06 path construction",
    508: "GV50 list constructors",
    636: "GL11 escape disabling",
    771: "Written node or edge type key label sets containing implies require GG21 under 18.2 CR2 and 18.3 CR3. Inferred GG01 bindings do not write this production",
}
FEATURE_ARM_PARENT_NAMES = {
    174: "insert edge undirected",
    192: "path multiset alternation",
    198: "questioned path primary",
    214: "full edge undirected",
    216: "full edge left or undirected",
    217: "full edge undirected or right",
    220: "abbreviated edge pattern",
    231: "wildcard label",
    241: "simplified defaulting left",
    242: "simplified defaulting undirected",
    243: "simplified defaulting right",
    244: "simplified defaulting left or undirected",
    245: "simplified defaulting undirected or right",
    246: "simplified defaulting left or right",
    247: "simplified defaulting any direction",
    250: "simplified multiset alternation",
    257: "simplified questioned",
    261: "simplified override undirected",
    263: "simplified override left or undirected",
    264: "simplified override undirected or right",
    338: "arc type undirected",
    346: "endpoint pair pointing left",
    348: "connector pointing right",
    349: "connector undirected",
    403: "list value type",
    496: "path value constructor by enumeration",
    508: "list value constructor by enumeration",
    636: "no escape",
    721: "delimiter token",
    771: "implies",
    783: "GQL special character",
}


def bnf_reference_paths(node, path="rhs"):
    """Map BNF reference locations to targets without interpreting wrappers."""
    found = {}
    if node.tag == "BNF":
        found[path] = node.attrib["name"]
    for i, child in enumerate(node, 1):
        found.update(bnf_reference_paths(child, f"{path}/{i}"))
    return found


def check_feature_arm_scope(grammar, rules, selected_features):
    """Audit direct written parents; opaque character contexts remain unresolved."""
    if set(selected_features) != {"GC04", "GG01"}:
        raise ValueError("feature-arm selected profile changed")
    definitions = list(corrected_grammar(grammar))
    names = {definition.attrib["name"]: ordinal for ordinal, definition in enumerate(definitions, 1)}
    occurrences = defaultdict(set)

    for parent, definition in enumerate(definitions, 1):
        for path, target in bnf_reference_paths(definition.find("rhs")).items():
            if target in names:
                occurrences[names[target]].add(f"{parent}:{path}")
    result = {}
    for ordinal, (name, expected) in FEATURE_ARM_PARENTS.items():
        if names.get(name) != ordinal or rules[ordinal].scope != "required":
            raise ValueError(f"feature-arm production changed: {ordinal}")
        if occurrences[ordinal] != set(expected.split()):
            raise ValueError(f"feature-arm direct parent occurrences changed: {ordinal}")
        lexical, excluded = [], []
        for occurrence in sorted(occurrences[ordinal]):
            parent = int(occurrence.split(":", 1)[0])
            if names.get(FEATURE_ARM_PARENT_NAMES.get(parent)) != parent:
                raise ValueError(f"feature-arm parent production changed: {parent}")
            if parent in (721, 783):
                if rules[parent].scope != "required":
                    raise ValueError(f"feature-arm lexical parent scope changed: {parent}")
                lexical.append(occurrence)
            else:
                reason = FEATURE_ARM_PARENT_REASONS.get(parent)
                if reason is None or rules[parent].scope != "excluded" or rules[parent].reason != reason:
                    raise ValueError(f"feature-arm written parent classification changed: {parent}")
                excluded.append(occurrence)
        if len(lexical) != 1 or not excluded:
            raise ValueError(f"feature-arm parent partition changed: {ordinal}")
        result[ordinal] = (name, tuple(lexical), tuple(excluded))
    return result


def feature_arm_profile(grammar):
    """Use existing feature decisions, without promoting any token arm to a program."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    rules = {int(key.split(":BNF")[1]): rule
             for key, rule in classified.items() if ":BNF" in key}
    actual = {ordinal for ordinal, row in syntax_groups().items()
              if row["group"] == "feature-token-arms"}
    if actual != FEATURE_ARM_PARENTS.keys():
        raise ValueError("feature-arm fixed baseline partition changed")
    return check_feature_arm_scope(grammar, rules, coverage.PROFILE)


def check_external_root_scope(grammar, rules, group_ids, selected_features):
    """Keep lexical/prose roots distinct from their required written consumers."""
    expected_ids = set(EXTERNAL_ROOT_EXPECTATIONS)
    if set(group_ids) != expected_ids:
        raise ValueError("external-root fixed inventory changed")
    if set(selected_features) != {"GC04", "GG01"}:
        raise ValueError("external-root selected profile changed")
    definitions = list(corrected_grammar(grammar))
    names = {definition.attrib["name"]: ordinal for ordinal, definition in enumerate(definitions, 1)}
    by_name = {definition.attrib["name"]: definition for definition in definitions}

    incoming = defaultdict(set)
    for parent, definition in enumerate(definitions, 1):
        for path, target in bnf_reference_paths(definition.find("rhs")).items():
            if target in names:
                incoming[names[target]].add(f"{parent}:{path}")

    for ordinal, (name, rhs_expected, incoming_expected) in EXTERNAL_ROOT_EXPECTATIONS.items():
        if names.get(name) != ordinal or ordinal not in rules or rules[ordinal].scope != "required":
            raise ValueError(f"external-root production or scope changed: {ordinal}")
        rhs = by_name[name].find("rhs")
        if ordinal in (757, 758) and [part.tag for part in rhs] != ["seeTheRules"]:
            raise ValueError(f"external-root opaque RHS changed: {ordinal}")
        if bnf_reference_paths(rhs) != rhs_expected:
            raise ValueError(f"external-root RHS reference paths changed: {ordinal}")
        if tuple(sorted(incoming[ordinal])) != tuple(sorted(incoming_expected)):
            raise ValueError(f"external-root direct parents changed: {ordinal}")

    for ordinal, (scope, reason) in EXTERNAL_ROOT_BRANCH_SCOPES.items():
        rule = rules.get(ordinal)
        if rule is None or rule.scope != scope or rule.reason != reason:
            raise ValueError(f"external-root branch classification changed: {ordinal}")
    for ordinal, expected in EXTERNAL_ROOT_BRANCH_PARENTS.items():
        if tuple(sorted(incoming[ordinal])) != tuple(sorted(expected)):
            raise ValueError(f"external-root branch parents changed: {ordinal}")

    # These are the only incoming written parents in the eight-root set.
    # The value-specification chain is excluded; numeric expressions use other
    # productions, and cannot be substituted as derivations of these roots.
    value_spec = rules.get(456)
    if (names.get("value specification") != 456 or value_spec is None or
            value_spec.scope != "excluded" or
            value_spec.reason != "No direct production references. Value conformance tests occur in optional session and procedure bindings" or
            incoming[456]):
        raise ValueError("external-root value-specification exclusion changed")
    return {
        ordinal: (name, tuple(sorted(incoming[ordinal])), tuple(sorted(rhs_expected.items())))
        for ordinal, (name, rhs_expected, _) in EXTERNAL_ROOT_EXPECTATIONS.items()
    }


def external_root_profile(grammar):
    """Use the fixed coverage decisions without treating root membership as derivation."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    rules = {int(key.split(":BNF")[1]): rule
             for key, rule in classified.items() if ":BNF" in key}
    groups = {ordinal for ordinal, row in syntax_groups().items()
              if row["group"] == "external-root"}
    return check_external_root_scope(grammar, rules, groups, coverage.PROFILE)


def check_descriptor_scope(grammar, scopes):
    """Keep written type syntax separate from required implicit descriptors."""
    definitions = list(corrected_grammar(grammar))
    names = {definition.attrib["name"]: ordinal for ordinal, definition in enumerate(definitions, 1)}
    for ordinal, (name, expected) in DESCRIPTOR_PARENTS.items():
        if names.get(name) != ordinal or scopes.get(ordinal) != "required":
            raise ValueError(f"type descriptor production changed: {ordinal}")
        actual = {parent for parent, definition in enumerate(definitions, 1)
                  if any(ref.attrib.get("name") == name for ref in definition.iter("BNF"))}
        if actual != expected:
            raise ValueError(f"type descriptor written parents changed: {ordinal}")
    excluded = DESCRIPTOR_PARENTS[359][1] | {372}
    if any(scopes.get(ordinal) != "excluded" for ordinal in excluded):
        raise ValueError("written type descriptor parent scope changed")


def descriptor_profile(grammar):
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    scopes = {int(key.split(":BNF")[1]): rule.scope
              for key, rule in classified.items() if ":BNF" in key}
    check_descriptor_scope(grammar, scopes)


DIRECTORY_IDS = {294, 295, 296, 606, 608, 609, 728}


def directory_profile(grammar):
    """Retain required/excluded parent scopes, without inferring branch admissibility."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    rules = {int(key.split(":BNF")[1]): rule for key, rule in classified.items() if ":BNF" in key}
    corrected = corrected_grammar(grammar)
    definitions = {d.attrib["name"]: i for i, d in enumerate(corrected, 1)}
    if {n for n in DIRECTORY_IDS if rules[n].scope == "required"} != DIRECTORY_IDS:
        raise ValueError("directory required profile changed")
    parents = defaultdict(set)
    for definition in corrected:
        parent = definitions[definition.attrib["name"]]
        for reference in definition.iter("BNF"):
            child = definitions[reference.attrib["name"]]
            if child in DIRECTORY_IDS:
                parents[child].add(f"{parent}:{rules[parent].scope}")
    return parents


def check_directory_evidence(grammar, paths, report=None):
    """Separate whole-source grammar from root-profile rejection and actual parsing."""
    sql = (Path(__file__).resolve().parents[1] / "sql/query_graph_ddl.sql").read_text()
    cases = dict(directory_cases(sql))
    parents = directory_profile(grammar)
    tokens = TokenOccurrenceAudit(grammar)
    rules = productions(grammar)
    rules["of graph type"] = []
    rules["graph source"] = []
    checked = {}
    if not paths:
        raise ValueError("directory audit requires actual C and public evidence")
    for path in paths:
        with Path(path).open() as stream:
            rows = list(csv.DictReader(stream))
        keyed = {row["source"]: row for row in rows}
        if len(rows) != len(keyed) or keyed.keys() != cases.keys():
            raise ValueError("incomplete, duplicate or foreign directory evidence")
        for source, row in keyed.items():
            if source not in checked:
                _, lexical = tokens.check(source, row["tokens"])
                normalized = " ".join(bytes.fromhex(r[3]).decode("utf-8") for r in lexical if r[-1])
                selected = dict(rules)
                selected["primitive catalog-modifying statement"] = [
                    ("create graph statement" if source.startswith("CREATE") else "drop graph statement",)]
                audit = XmlDerivationAudit(corrected_grammar(grammar))
                audit.witness = "directory"
                tree, _ = derive_corpus_program(selected, normalized, audit)
                if cases[source] and tree is None:
                    raise ValueError(f"directory root control has no XML derivation: {source!r}")
                visits = {n for n, _, op, _ in audit.hits if op == "production"} if tree else set()
                target = visits & DIRECTORY_IDS
                spans = derivation_spans(tree, normalized) if tree else {}

                def invalid_separator(node):
                    if node.symbol == "catalog object parent reference" and tuple(spans[id(node)]) in (
                            (".",), ("HOME_SCHEMA",), ("CURRENT_SCHEMA",), ("/", "/")):
                        return True
                    return any(invalid_separator(child) for child in node.children)

                separator_error = tree is not None and invalid_separator(tree)
                if cases[source] and (target or separator_error):
                    raise ValueError("directory root control has a non-root or malformed parent")
                condition = ("root-control" if cases[source] else
                             "malformed-program" if tree is None else
                             "17.1:SR6/IL020=0" if 295 in target else
                             "17.1:SR5/IL020=0" if target & {294, 609} else
                             "12.4:SR3/12.5:SR2/17.6" if 606 in target else
                             "17.6:SR1/separator-prose" if separator_error else "")
                if not condition:
                    raise ValueError(f"directory source lacks a classified rejection condition: {source!r}")
                shape = catalog_shape(selected, tree, normalized)[0] if cases[source] else ""
                checked[source] = (tree is not None, target, condition, shape, audit, row["tokens"])
            derived, target, condition, shape, audit, trace = checked[source]
            state = "00000" if cases[source] else "42000"
            if (row["tokens"] != trace or row["parser_state"] != state or row["public_state"] != state or
                    row["parser_message"] != row["public_message"] or row["parser_ast"] != shape):
                raise ValueError(f"directory parser/public/token evidence disagrees for {source!r}")
            message = {"17.1:SR6/IL020=0": "GQL directory path climbs above the catalog root",
                       "17.1:SR5/IL020=0": "GQL graph parent must identify the catalog root schema",
                       "12.4:SR3/12.5:SR2/17.6": "GQL graph parent must identify the catalog root schema"}
            if condition in message and row["public_message"] != message[condition]:
                raise ValueError(f"directory profile diagnostic disagrees for {source!r}")
    if set().union(*(row[1] for row in checked.values())) != DIRECTORY_IDS:
        raise ValueError("existing directory witnesses omit a selected production")
    if report is not None:
        with Path(report).open("w") as stream:
            out = csv.writer(stream, lineterminator="\n")
            out.writerow(("source", "xml_derived", "required_ids", "parent_scopes", "condition",
                          "parser_state", "public_state", "message", "xml_sites"))
            for source, (derived, target, condition, _, audit, _) in sorted(checked.items()):
                row = keyed[source]
                sites = " ".join(f"{n}:{route}:{op}:{outcome}" for n, route, op, outcome in sorted(audit.hits)
                                 if derived and n in DIRECTORY_IDS)
                out.writerow((source, derived, " ".join(map(str, sorted(target))),
                              " ".join(f"{n}<-{p}" for n in sorted(target) for p in sorted(parents[n])),
                              condition, row["parser_state"], row["public_state"], row["public_message"], sites))


def token_derivation(rules, start_symbol, tokens):
    """Recognize the tokens and replay one accepted expansion from the chart."""
    chart = [{} for _ in range(len(tokens) + 1)]
    entry = (start_symbol,)
    chart[0][(None, entry, 0)] = (entry, ())
    for end, states in enumerate(chart):
        pending = list(states)
        nullable = {}
        while pending:
            lhs, tail, start = pending.pop()
            rhs, children = states[lhs, tail, start]
            if not tail:
                if lhs is None:
                    continue
                child = Derivation(lhs, rhs, children)
                if start == end:
                    nullable.setdefault(lhs, child)
                additions = [((head, rest[1:], pos), (parent, descent + (child,)))
                             for (head, rest, pos), (parent, descent) in chart[start].items()
                             if rest and rest[0] == lhs]
            elif isinstance(tail[0], tuple):
                if end < len(tokens) and tokens[end] == tail[0]:
                    chart[end + 1].setdefault((lhs, tail[1:], start), (rhs, children))
                continue
            else:
                symbol = tail[0]
                additions = [((symbol, choice, end), (choice, ())) for choice in rules.get(symbol, ())]
                if symbol in nullable:
                    additions.append(((lhs, tail[1:], start), (rhs, children + (nullable[symbol],))))
            for state, witness in additions:
                if state not in states:
                    states[state] = witness
                    pending.append(state)
    accepted = chart[-1].get((None, (), 0))
    if accepted is None:
        return None
    _, (root,) = accepted
    if list(replay_derivation(rules, start_symbol, root)) != tokens:
        raise ValueError("leftmost derivation did not reproduce the source tokens")
    return root


def case_derivations(node):
    if node.symbol in {"searched case", "case abbreviation"}:
        yield node
    for child in node.children:
        yield from case_derivations(child)


def simple_case_derivations(node):
    if node.symbol == "simple case":
        yield node
    for child in node.children:
        yield from simple_case_derivations(child)


def derivation_spans(program, source):
    """Associate selected expansion nodes with the actual written lexemes."""
    words = [match.group() for match in corpus_words(source)]
    spans = {}
    cursor = 0

    def locate(node):
        nonlocal cursor
        start = cursor
        children = iter(node.children)
        for part in node.rhs:
            if isinstance(part, tuple):
                cursor += 1
            else:
                locate(next(children))
        spans[id(node)] = words[start:cursor]

    locate(program)
    if cursor != len(words):
        raise ValueError("derivation does not span the source")
    return spans


def pattern_shape(program, source):
    """Interpret selected XML pattern, label and filler nodes as a C-tree shape."""
    spans = derivation_spans(program, source)
    def descendants(node, name):
        if node.symbol == name:
            yield node
        else:
            for child in node.children:
                yield from descendants(child, name)

    def optional(node, name):
        found = list(descendants(node, name))
        if len(found) > 1:
            raise ValueError(f"multiple {name} nodes in restricted pattern")
        return found[0] if found else None

    def named_children(node):
        for child in node.children:
            if isinstance(child.symbol, int):
                yield from named_children(child)
            else:
                yield child

    def label(node):
        children = list(named_children(node))
        if node.symbol == "label name":
            (word,) = spans[id(node)]
            return word
        if node.symbol in ("label disjunction", "label conjunction"):
            operands = [child for child in children if child.symbol in
                        ("label expression", "label term", "label factor")]
            if len(operands) != 2:
                raise ValueError("unexpected label operator operands")
            op = "|" if node.symbol == "label disjunction" else "&"
            return f"{op}[{label(operands[0])},{label(operands[1])}]"
        if node.symbol == "label negation":
            (primary,) = (child for child in children if child.symbol == "label primary")
            return f"![{label(primary)}]"
        operands = [child for child in children if child.symbol.startswith("label ") or
                    child.symbol == "parenthesized label expression"]
        if len(operands) != 1:
            raise ValueError(f"unexpected label alternative in {node.symbol}")
        return label(operands[0])

    def filler(node):
        declaration = optional(node, "element variable declaration")
        names = spans[id(declaration)] if declaration else []
        if len(names) > 1:
            raise ValueError("unexpected element declaration")
        name = names[0] if names else "_"
        label_node = optional(node, "is label expression")
        label_value = label(optional(label_node, "label expression")) if label_node else "_"
        properties = optional(node, "element property specification")
        where = optional(node, "element pattern where clause")
        if properties and where:
            raise ValueError("unexpected combined element predicates")
        if properties:
            pairs = []
            for pair in descendants(properties, "property key value pair"):
                key = optional(pair, "property name")
                value = optional(pair, "value expression")
                pairs.append("".join(spans[id(key)]) + "=" + "".join(spans[id(value)]))
            condition = f"map[{','.join(pairs)}]"
        elif where:
            condition = f"where[{''.join(spans[id(where)][1:])}]"
        else:
            condition = "_"
        return name, label_value, condition

    (path,) = descendants(program, "path pattern expression")
    parts = []

    def collect(node):
        if node.symbol == "node pattern":
            parts.append("N(" + ",".join(filler(optional(node, "element pattern filler"))) + ")")
        elif node.symbol == "full edge pattern":
            children = list(named_children(node))
            (edge,) = children
            directions = {"full edge pointing right": ">", "full edge pointing left": "<",
                          "full edge any direction": "-"}
            if edge.symbol not in directions:
                raise ValueError("excluded edge alternative in pattern fixture")
            parts.append("E(" + directions[edge.symbol] + "," +
                         ",".join(filler(optional(edge, "element pattern filler"))) + ")")
        else:
            for child in node.children:
                collect(child)

    collect(path)
    return " ".join(parts), path


def arithmetic_roots(node):
    if node.symbol == "numeric value expression":
        yield node
        return
    for child in node.children:
        yield from arithmetic_roots(child)


ARITHMETIC_OPERATORS = {
    "plus sign": ("+", operator.add),
    "minus sign": ("-", operator.sub),
    "asterisk": ("*", operator.mul),
    "solidus": ("/", operator.truediv),
}


def expression_shape(rules, program, source):
    """Interpret the bounded expression fixture from named XML boundaries."""
    spans = derivation_spans(program, source)

    def shape(node):
        name, children = node.symbol, node.children
        words = spans[id(node)]
        if name == "return item":
            return shape(children[0])
        if name == "unsigned decimal integer":
            return words[0]
        if name == "character string literal":
            return f"S[{quoted_xml_value(rules, words[0])}]"
        if name == "boolean literal":
            return words[0].upper()
        if name == "general parameter reference":
            decoded = bytes.fromhex(quoted_xml_value(rules, words[0][1:])).decode("utf-8")
            return f"P[{decoded}]"
        if name == "general value specification" and words == ["SESSION_USER"]:
            return "USER"
        if name == "binding variable reference":
            return f"VAR[{words[0]}]"
        if name == "element variable reference":
            return f"VAR[{words[0]}]"
        if name == "property reference":
            return f"PROPERTY[{words[0]},{words[-1]}]"
        if name in ("parenthesized value expression", "parenthesized boolean value expression"):
            return f"({shape(children[1])})"
        if name in ("numeric value expression", "term", "character string concatenation") and len(children) == 3:
            left, op, right = children
            return f"{spans[id(op)][0]}[{shape(left)},{shape(right)}]"
        if name == "factor":
            option, operand = children
            inner = shape(operand)
            return f"u{spans[id(option)][0]}[{inner}]" if spans[id(option)] else inner
        if name in ("boolean value expression", "boolean term") and len(children) == 2:
            left, right = children
            op = words[len(spans[id(left)])].upper()
            return f"{op}[{shape(left)},{shape(right)}]"
        if name == "boolean factor":
            option, operand = children
            inner = shape(operand)
            return f"NOT[{inner}]" if spans[id(option)] else inner
        if name == "boolean test":
            operand, option = children
            inner = shape(operand)
            suffix = spans[id(option)]
            return f"{'_'.join(suffix)}[{inner}]" if suffix else inner
        if name == "comparison predicate":
            left, suffix = children
            op, right = suffix.children
            return f"{spans[id(op)][0]}[{shape(left)},{shape(right)}]"
        if name == "normalized predicate":
            left, suffix = children
            tail = spans[id(suffix)]
            form = next((w for w in tail if w in ("NFC", "NFD", "NFKC", "NFKD")), "NFC")
            inner = f"NORMALIZED[{form},{shape(left)}]"
            return f"NOT[{inner}]" if "NOT" in tail else inner
        if name == "char length expression":
            return f"LEN[{shape(children[2])}]"
        if name == "substring function":
            op, _, arg, _, count, _ = children
            return f"{spans[id(op)][0]}[{shape(arg)},{shape(count)}]"
        if name == "simple case":
            def named(current):
                for child in current.children:
                    if isinstance(child.symbol, int):
                        yield from named(child)
                    else:
                        yield child
            operand, when, otherwise = named(node)
            operands, result = when.children
            (argument,) = named(operands)
            return (f"SIMPLE[{shape(operand)},CASE[=[OPERAND,{shape(argument)}],"
                    f"{shape(result)},{shape(otherwise)}]]")
        if len(children) == 1:
            return shape(children[0])
        raise ValueError(f"unhandled bounded expression production {name!r}")

    def items(node):
        if node.symbol == "return item":
            yield node
        else:
            for child in node.children:
                yield from items(child)

    (item,) = items(program)
    return shape(item), item.children[0]


def expression_rules(rules, case):
    """Select the grammar family independently checked by the SQL result carrier."""
    selected = dict(rules)
    carrier = case.fields[-1]
    family = {"numeric": "numeric value expression", "integer": "numeric value expression", "text": "string value expression",
              "node": "reference value expression", "edge": "reference value expression"}
    if "RETURN CASE n " in case.source:
        selected["case operand"] = [("element variable reference",)]
        selected["when operand"] = [("non-parenthesized value expression primary",)]
    elif carrier == "boolean":
        selected["value expression"] = [("boolean value expression",)]
    elif carrier in family:
        selected["value expression"] = [("common value expression",)]
        selected["common value expression"] = [(family[carrier],)]
        if carrier == "text":
            selected["string value expression"] = [("character string value expression",)]
        if carrier in ("node", "edge"):
            selected["reference value expression"] = [(f"{carrier} reference value expression",)]
    if case.fields[1] == "'PROPERTY[e,k]'":
        selected["property source"] = [("edge reference value expression",)]
    return selected


def catalog_shape(rules, program, source):
    spans = derivation_spans(program, source)

    def statements(node):
        if node.symbol in ("create graph statement", "drop graph statement"):
            yield node
        else:
            for child in node.children:
                yield from statements(child)

    def names(node):
        if node.symbol == "graph name":
            yield node
        else:
            for child in node.children:
                yield from names(child)

    shapes, roots = [], list(statements(program))
    for node in roots:
        words = spans[id(node)]
        (name,) = names(node)
        (spelling,) = spans[id(name)]
        if spelling.startswith(('"', '`')):
            spelling = bytes.fromhex(quoted_xml_value(rules, spelling)).decode("utf-8")
        shapes.append(f"{words[0]}[{spelling},{int('IF' in words)},{int('REPLACE' in words)}]")
    return " ".join(shapes), roots


def arithmetic_shape_and_value(node):
    """Read the restricted integer corpus from the selected XML productions."""
    if node.symbol == "unsigned decimal integer":
        ((kind, text),) = node.rhs
        if kind != "lexeme":
            raise ValueError("arithmetic integer must be a complete lexeme")
        return text, Fraction(text)
    if node.symbol == "parenthesized value expression":
        _, expression, _ = node.children
        shape, value = arithmetic_shape_and_value(expression)
        return f"({shape})", value
    if node.symbol in {"numeric value expression", "term"} and len(node.children) == 3:
        left, binary, right = node.children
        op, apply = ARITHMETIC_OPERATORS[binary.symbol]
        lhs, first = arithmetic_shape_and_value(left)
        rhs, second = arithmetic_shape_and_value(right)
        return f"{op}[{lhs},{rhs}]", apply(first, second)
    if node.symbol == "factor":
        option, primary = node.children
        shape, value = arithmetic_shape_and_value(primary)
        if not option.children:
            return shape, value
        (sign,) = option.children
        (unary,) = sign.children
        op, apply = ARITHMETIC_OPERATORS[unary.symbol]
        return f"u{op}[{shape}]", apply(Fraction(0), value)
    (child,) = node.children
    return arithmetic_shape_and_value(child)


def aggregate_shape(rules, node):
    """Interpret one XML aggregate subtree independently of the C serializer."""
    def descendants(current, name):
        if current.symbol == name:
            yield current
        else:
            for child in current.children:
                yield from descendants(child, name)

    def words(tree):
        return [word for _, word in replay_derivation(rules, tree.symbol, tree)]

    general = list(descendants(node, "general set function"))
    if not general:
        if words(node) != ["COUNT", "(", "*", ")"]:
            raise ValueError("unexpected non-general aggregate")
        return "COUNT[STAR]"
    (general,) = general
    (kind,) = descendants(general, "general set function type")
    (name,) = words(kind)
    if name not in ("COUNT", "SUM", "AVG", "MIN", "MAX"):
        raise ValueError("excluded aggregate in minimum fixture")
    quantifiers = list(descendants(general, "set quantifier"))
    if len(quantifiers) > 1:
        raise ValueError("multiple aggregate quantifiers")
    quantifier = words(quantifiers[0])[0] if quantifiers else "ALL"
    if quantifier not in ("ALL", "DISTINCT"):
        raise ValueError("unexpected aggregate quantifier")
    (operand,) = descendants(general, "value expression")
    (numeric,) = arithmetic_roots(operand)
    shape, _ = arithmetic_shape_and_value(numeric)
    return f"{name}[{quantifier},{shape}]"


def numeric_rules(rules):
    numeric = dict(rules)
    for lhs, rhs in (("value expression", ("common value expression",)),
                     ("common value expression", ("numeric value expression",))):
        if rhs not in rules[lhs]:
            raise ValueError(f"missing numeric alternative of {lhs}")
        numeric[lhs] = [rhs]
    return numeric


def check_arithmetic_derivations(rules, cases, audit=None):
    # Whole-program recognition still uses the unrestricted grammar.
    numeric = numeric_rules(rules)
    for index, case in enumerate(cases, 1):
        _, expected_shape, expected_value = case.fields
        source, valid = case.source, case.valid
        if derives(rules, source) != valid:
            raise ValueError(f"unexpected XML arithmetic derivation for {source!r}")
        program, _ = derive_corpus_program(numeric, source)
        if (program is not None) != valid:
            raise ValueError(f"unexpected XML numeric production for {source!r}")
        if program is not None:
            (root,) = arithmetic_roots(program)
            shape, value = arithmetic_shape_and_value(root)
            if shape != expected_shape[1:-1] or value != Fraction(expected_value):
                raise ValueError(f"unexpected XML arithmetic tree or value for {source!r}")
            if audit is not None:
                audit.witness = f"arithmetic:{index}:valid"
                record_c_ast_subtree(audit, root)
        elif expected_value != "NULL":
            raise ValueError(f"rejected XML arithmetic cannot have a value for {source!r}")


def character_function_roots(node):
    if node.symbol == "character string function":
        yield node
        return
    for child in node.children:
        yield from character_function_roots(child)


def character_shape_and_value(rules, node):
    """Evaluate the ASCII inputs of the short character-function corpus."""
    if node.symbol == "character string literal":
        ((kind, spelling),) = node.rhs
        if kind != "lexeme":
            raise ValueError("character function argument must have a complete lexeme")
        return spelling, spelling[1:-1]
    if node.symbol == "numeric value expression":
        shape, value = arithmetic_shape_and_value(node)
        if value.denominator != 1 or value < 0:
            raise ValueError("character function corpus uses nonnegative integer lengths")
        return shape, int(value)
    if node.symbol == "substring function":
        operator, _, source, _, length, _ = node.children
        ((_, name),) = replay_derivation(rules, operator.symbol, operator)
        arg, value = character_shape_and_value(rules, source)
        width, count = character_shape_and_value(rules, length)
        value = value[:count] if name == "LEFT" else value[max(0, len(value) - count):]
        return f"{name}({arg},{width})", value
    if node.symbol == "fold":
        operator, _, source, _ = node.children
        ((_, name),) = replay_derivation(rules, operator.symbol, operator)
        arg, value = character_shape_and_value(rules, source)
        return f"{name}({arg})", value.upper() if name == "UPPER" else value.lower()
    if node.symbol == "single-character trim function":
        _, operands, _ = node.children
        options, source = operands.children
        if options.children:
            raise ValueError("character function corpus uses the short TRIM form")
        arg, value = character_shape_and_value(rules, source)
        return f"TRIM({arg})", value.strip(" ")
    if node.symbol == "normalize function":
        _, source, options, _ = node.children
        arg, value = character_shape_and_value(rules, source)
        form = "NFC"
        if options.children:
            (_, _), (_, form) = replay_derivation(rules, options.symbol, options)
        return f"NORMALIZE({arg},{form})", value
    (child,) = node.children
    return character_shape_and_value(rules, child)


def check_character_derivations(rules, cases, audit=None):
    selected = dict(rules)
    for lhs, rhs in (("value expression", ("common value expression",)),
                     ("common value expression", ("string value expression",)),
                     ("string value expression", ("character string value expression",))):
        if rhs not in rules[lhs]:
            raise ValueError(f"missing character function alternative of {lhs}")
        selected[lhs] = [rhs]
    for index, case in enumerate(cases, 1):
        source, expected_shape, expected_value, expected_trace = case.fields
        valid = case.valid
        program, trace = derive_corpus_program(rules, source)
        if (program is not None) != valid or trace != expected_trace:
            raise ValueError(f"unexpected XML character function derivation or token spans for {source!r}")
        tree, _ = derive_corpus_program(selected, source)
        if (tree is not None) != valid:
            raise ValueError(f"unexpected XML character function production for {source!r}")
        if tree is not None:
            (root,) = character_function_roots(tree)
            shape, value = character_shape_and_value(selected, root)
            if shape != expected_shape[3:-3] or value != expected_value[1:-1]:
                raise ValueError(f"unexpected XML character function tree or value for {source!r}")
            if audit is not None:
                audit.witness = f"character:{index}:valid"
                record_c_ast_subtree(audit, root)
        elif expected_value != "NULL":
            raise ValueError(f"rejected XML character function cannot have a value for {source!r}")


def check_sort_derivations(rules, cases, audit=None):
    def sort_specs(node):
        if node.symbol == "sort specification":
            yield node
        for child in node.children:
            yield from sort_specs(child)

    for index, case in enumerate(cases, 1):
        source, expected = case.fields
        tree, _ = derive_corpus_program(rules, source)
        if (tree is not None) != (expected != "NULL"):
            raise ValueError(f"unexpected XML sort derivation for {source!r}")
        if tree is not None:
            actual = []
            for spec in sort_specs(tree):
                words = [value for _, value in replay_derivation(rules, spec.symbol, spec)]
                direction = "DESC" if words[-1] in ("DESC", "DESCENDING") else "ASC"
                actual.append(direction)
                if audit is not None:
                    audit.witness = f"sort:{index}:valid"
                    record_c_ast_subtree(audit, spec)
            expected_directions = [item.split(":")[1] for item in expected[1:-1].split(",")]
            if actual != expected_directions:
                raise ValueError(f"unexpected XML sort directions for {source!r}")


def check_corrections(rules):
    """Exercise the changed branches independently of the program examples."""
    # Replace each immediate child by a distinct terminal. This leaves the
    # grouping, repetition and optionality of the parent in the compiled CFG.
    first, second, third = probes = ("PROBE_A0", "PROBE_B0", "PROBE_C0")
    cases = (
        ("relative directory path", ("double period", "solidus", "simple directory path"),
         ((first, False), (f"{first} {second}", True), (f"{first} {second} {third}", True),
          (f"{first} {second} {first} {second}", True))),
        ("component type list", ("component type", "vertical bar"),
         ((first, False), (f"{first} {second}", False), (f"{first} {second} {first}", True),
          (f"{first} {second} {first} {second} {first}", True))),
        ("non-delimiter token", ("multiset alternation operator",), ((first, False),)),
        ("delimiter token", ("multiset alternation operator",), ((first, True),)),
        ("reserved word", (), (("TYPE", True),)),
        ("non-reserved word", (), (("TYPE", False),)),
    )
    for parent, children, witnesses in cases:
        local = dict(rules)
        local["GQL-program"] = [(parent,)]
        for child, token in zip(children, probes):
            local[child] = [(("token", token),)]
        for source, expected in witnesses:
            if derives(local, source) != expected:
                raise ValueError(f"incorrect Cor.1 derivation for {parent}: {source!r}")


def check_derivations(grammar, report=None, runtime=(), required_site_report=None,
                      syntax_group_report=None, cases=None, token_runtime=(), token_occurrence_report=None,
                      directory_runtime=(), directory_report=None, separator_runtime=(), separator_report=None,
                      parameter_runtime=()):
    """Check the expected decisions in the actual SQL corpus against the XML."""
    descriptor_profile(grammar)
    feature_arm_profile(grammar)
    external_root_profile(grammar)
    sql = (Path(__file__).resolve().parents[1] / "sql/query_binding_tables.sql").read_text()
    cases = list(corpus_cases(sql)) if cases is None else list(cases)
    groups = {name: [case for case in cases if case.corpus == name] for name in CORPORA}
    rules = productions(grammar)
    check_corrections(rules)
    audit = XmlDerivationAudit(corrected_grammar(grammar))
    traces = {}
    for case in cases:
        audit.witness = f"{case.corpus}:{groups[case.corpus].index(case) + 1}:{'valid' if case.valid else 'invalid'}"
        selected = expression_rules(rules, case) if case.corpus == "expression" else rules
        accepted, trace = derive_corpus_program(selected, case.source, audit)
        if (accepted is not None) != case.valid:
            raise ValueError(f"unexpected XML derivation for {case.source!r}")
        traces[case.corpus, case.source] = trace
        if case.corpus == "lexical" and case.valid:
            values = [quoted_xml_value(rules, word.group()) for word in corpus_words(case.source)
                      if word.group()[0] in ("'", '"', "`")]
            if ":".join(values) != case.fields[1][1:-1]:
                raise ValueError(f"XML decoded value disagrees for {case.source!r}")
        if case.corpus == "literal":
            expected = case.fields[-1]
            if trace != (None if expected == "NULL" else expected[1:-1]):
                raise ValueError(f"unexpected XML token spans for {case.source!r}")
    for index, fixture in enumerate(groups["case"], 1):
        source, expected, _ = fixture.fields
        program, _ = derive_corpus_program(rules, source)
        shape = None
        if program is not None:
            (case,) = case_derivations(program)
            shape = " ".join(word for _, word in replay_derivation(rules, case.symbol, case))
            audit.witness = f"case:{index}:valid"
            record_c_ast_subtree(audit, case)
        if shape != (None if expected == "NULL" else expected[1:-1]):
            raise ValueError(f"unexpected XML CASE production for {source!r}")
    for index, case in enumerate(groups["simple_case"], 1):
        source, expected, _ = case.fields
        program, _ = derive_corpus_program(rules, source)
        shape = None
        if program is not None:
            (simple_case,) = simple_case_derivations(program)
            words = [word for _, word in replay_derivation(rules, simple_case.symbol, simple_case)]
            shape = " ".join(words).replace(" ,", ",")
            audit.witness = f"simple_case:{index}:valid"
            record_c_ast_subtree(audit, simple_case)
        if shape != (None if expected == "NULL" else expected[1:-1]):
            raise ValueError(f"unexpected XML simple CASE production for {source!r}")
    check_c16_simple_case_sites(audit, groups["simple_case"])
    for index, case in enumerate(groups["pattern"], 1):
        source, expected, _ = case.fields
        program, _ = derive_corpus_program(rules, source)
        shape = None
        if program is not None:
            shape, path = pattern_shape(program, source)
            audit.witness = f"pattern:{index}:valid"
            record_c_ast_subtree(audit, path)
        if shape != (None if expected == "NULL" else expected[1:-1]):
            raise ValueError(f"unexpected XML pattern structure for {source!r}")
    check_c16_pattern_sites(audit, groups["pattern"])
    check_c16_lexical_sites(audit, groups["lexical"])
    numeric = numeric_rules(rules)
    for index, case in enumerate(groups["aggregate"], 1):
        source, expected, _ = case.fields
        audit.witness = f"aggregate:{index}:{'valid' if case.valid else 'invalid'}"
        program, _ = derive_corpus_program(numeric, source, audit)
        shape = None
        if program is not None:
            def aggregates(node):
                if node.symbol == "aggregate function":
                    yield node
                else:
                    for child in node.children:
                        yield from aggregates(child)
            (aggregate,) = aggregates(program)
            shape = aggregate_shape(numeric, aggregate)
            record_c_ast_subtree(audit, aggregate)
        if shape != (None if expected == "NULL" else expected[1:-1]):
            raise ValueError(f"unexpected XML aggregate structure for {source!r}")
    check_c16_aggregate_sites(audit, groups["aggregate"])
    check_arithmetic_derivations(rules, groups["arithmetic"], audit)
    check_character_derivations(rules, groups["character"], audit)
    check_sort_derivations(rules, groups["sort"], audit)
    for corpus in ("expression", "catalog"):
        for index, case in enumerate(groups[corpus], 1):
            selected = expression_rules(rules, case) if corpus == "expression" else rules
            audit.witness = f"{corpus}:{index}:{'valid' if case.valid else 'invalid'}"
            program, _ = derive_corpus_program(selected, case.source, audit)
            if (program is not None) != case.valid:
                raise ValueError(f"unexpected focused {corpus} derivation for {case.source!r}")
            shape = None
            if program is not None:
                if corpus == "expression":
                    shape, root = expression_shape(selected, program, case.source)
                    roots = [root]
                else:
                    shape, roots = catalog_shape(selected, program, case.source)
                for root in roots:
                    record_c_ast_subtree(audit, root)
            expected = case.fields[1]
            if shape != (None if expected == "NULL" else expected[1:-1]):
                raise ValueError(f"unexpected XML {corpus} shape for {case.source!r}: {shape!r}")
    if groups["expression"] or groups["catalog"]:
        check_c16_expression_catalog_sites(audit, groups)
    for path in runtime:
        check_runtime_evidence(path, cases, traces)
    if report is not None:
        write_derivation_report(report, audit)
    if required_site_report is not None:
        write_required_site_report(required_site_report, audit, bool(runtime))
    if syntax_group_report is not None:
        write_syntax_group_report(syntax_group_report, audit, bool(runtime))
    if token_runtime or token_occurrence_report is not None:
        check_token_occurrences(grammar, token_runtime, token_occurrence_report)
    if directory_runtime or directory_report is not None:
        check_directory_evidence(grammar, directory_runtime, directory_report)
    if separator_runtime or separator_report is not None:
        check_separator_occurrences(grammar, separator_runtime, separator_report)
    if parameter_runtime:
        check_extended_parameter(grammar, parameter_runtime)


def check_c16_expression_catalog_sites(audit, groups):
    """Guard the selected mandatory parent sites, not merely production visits."""
    expected = {
        (421, "rhs", "choice"): {"1", "2", "3", "4", "5", "6"},
        (429, "rhs/2", "option"): {"absent", "present"},
        (429, "rhs/3", "option"): {"absent", "present"},
        (519, "rhs", "choice"): {"1", "2", "3"},
        (471, "rhs", "choice"): {"2"},
        (531, "rhs/1", "choice"): {"1", "2"},
        (560, "rhs/1", "choice"): {"1", "2"},
        (707, "rhs", "choice"): {"2"},
        (60, "rhs/1", "option"): {"absent", "present"},
        (60, "rhs/3", "option"): {"absent", "present"},
        (60, "rhs/3/1", "option"): {"absent", "present"},
        (360, "rhs", "choice"): {"1", "2"},
        (298, "rhs/1", "option"): {"absent", "present"},
        (293, "rhs", "choice"): {"1", "2", "3"},
        (54, "rhs/2", "repeat"): {"one", "many"},
    }
    witnesses = {f"{corpus}:{i}:valid" for corpus in ("expression", "catalog")
                 for i, case in enumerate(groups[corpus], 1) if case.valid}
    for (number, route, op), required in expected.items():
        observed = {outcome for (n, path, operation, outcome), found in audit.hits.items()
                    if (n, path, operation) == (number, route, op) and found & witnesses}
        if not required <= observed:
            raise ValueError(f"expression/catalog site is unvisited: {number}:{route} {required - observed}")


def check_c16_lexical_sites(audit, cases):
    """Keep the selected quoted XML alternatives tied to actual decoded tokens."""
    required = {
        633: "single quoted character sequence", 634: "double quoted character sequence",
        635: "accent quoted character sequence", 637: "unbroken single quoted character sequence",
        638: "unbroken double quoted character sequence", 639: "unbroken accent quoted character sequence",
        640: "single quoted character representation", 641: "double quoted character representation",
        642: "accent quoted character representation", 646: "double grave accent",
        648: "escaped character", 649: "escaped reverse solidus", 650: "escaped quote",
        651: "escaped double quote", 652: "escaped grave accent", 653: "escaped tab",
        654: "escaped backspace", 655: "escaped newline", 656: "escaped carriage return",
        657: "escaped form feed", 658: "unicode escape value", 659: "unicode 4 digit escape value",
        660: "unicode 6 digit escape value", 711: "delimited identifier",
    }
    definitions = {ordinal: name for name, (ordinal, _) in audit.definitions.items()}
    if any(definitions.get(ordinal) != name for ordinal, name in required.items()):
        raise ValueError("corrected XML lexical production ordinals changed")
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    mandatory = {int(key.split(":BNF")[1]) for key, rule in classified.items()
                 if ":BNF" in key and rule.scope == "required"}
    if not required.keys() <= mandatory:
        raise ValueError("lexical site link includes a non-required production")
    witnesses = {f"lexical:{i}:valid" for i, case in enumerate(cases, 1) if case.valid}
    for ordinal in required:
        if not audit.token_witnesses.get(ordinal, set()) & witnesses:
            raise ValueError(f"lexical production {ordinal} lacks a checked C token")
    sites = {
        (633, "rhs/1", "option"): {"absent"},
        (634, "rhs/1", "option"): {"absent"},
        (635, "rhs/1", "option"): {"absent"},
        (637, "rhs/2", "option"): {"absent", "present"},
        (637, "rhs/2/2", "repeat"): {"one", "many"},
        (638, "rhs/2", "option"): {"absent", "present"},
        (638, "rhs/2/2", "repeat"): {"one", "many"},
        (639, "rhs/2", "option"): {"present"},
        (639, "rhs/2/2", "repeat"): {"one", "many"},
        (640, "rhs", "choice"): {"1", "2"},
        (641, "rhs", "choice"): {"1", "2"},
        (642, "rhs", "choice"): {"1", "2"},
        (648, "rhs", "choice"): {str(i) for i in range(1, 11)},
        (658, "rhs", "choice"): {"1", "2"},
        (711, "rhs", "choice"): {"1", "2"},
    }
    for (number, path, operation), expected in sites.items():
        observed = {outcome for (prod, route, op, outcome), found in audit.hits.items()
                    if (prod, route, op) == (number, path, operation) and
                    found & witnesses & audit.token_witnesses.get(number, set())}
        if not expected <= observed:
            raise ValueError(f"lexical XML/C site is unvisited: {number}:{path} {expected - observed}")


def check_c16_aggregate_sites(audit, cases):
    """Bind the required aggregate choices and delimiters to C AST witnesses."""
    required = {479: "aggregate function", 480: "general set function",
                482: "general set function type", 483: "set quantifier"}
    definitions = {ordinal: name for name, (ordinal, _) in audit.definitions.items()}
    if any(definitions.get(ordinal) != name for ordinal, name in required.items()):
        raise ValueError("corrected XML aggregate production ordinals changed")
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    mandatory = {int(key.split(":BNF")[1]) for key, rule in classified.items()
                 if ":BNF" in key and rule.scope == "required"}
    if not required.keys() <= mandatory:
        raise ValueError("aggregate site link includes a non-required production")
    witnesses = {f"aggregate:{i}:valid" for i, case in enumerate(cases, 1) if case.valid}
    for ordinal in required:
        if not audit.hits.get((ordinal, "rhs", "production", "derived"), set()) & witnesses:
            raise ValueError(f"aggregate fixture omits required production {ordinal}")
        if not audit.c_ast_witnesses.get(ordinal, set()) & witnesses:
            raise ValueError(f"aggregate production {ordinal} is outside the checked C AST subtree")
    sites = {
        (479, "rhs", "choice"): {"1", "2"},
        (479, "rhs/1/2", "reference"): {"expanded"},
        (479, "rhs/1/3", "reference"): {"expanded"},
        (479, "rhs/1/4", "reference"): {"expanded"},
        (479, "rhs/2/1", "reference"): {"expanded"},
        (480, "rhs/1", "reference"): {"expanded"},
        (480, "rhs/2", "reference"): {"expanded"},
        (480, "rhs/3", "option"): {"absent", "present"},
        (480, "rhs/3/1", "reference"): {"expanded"},
        (480, "rhs/4", "reference"): {"expanded"},
        (480, "rhs/5", "reference"): {"expanded"},
        (482, "rhs", "choice"): {"1", "2", "3", "4", "5"},
        (483, "rhs", "choice"): {"1", "2"},
    }
    for site, expected in sites.items():
        number, path, operation = site
        observed = {outcome for (prod, route, op, outcome), found in audit.hits.items()
                    if (prod, route, op) == site and found & witnesses &
                    audit.c_ast_witnesses.get(number, set())}
        if not expected <= observed:
            raise ValueError(f"aggregate XML/C site is unvisited: {number}:{path} {expected - observed}")
    functions = {"AVG": "1", "COUNT": "2", "MAX": "3", "MIN": "4", "SUM": "5"}
    combinations = set()
    star = False
    for i, case in enumerate(cases, 1):
        if not case.valid:
            continue
        witness = f"aggregate:{i}:valid"
        words = [match.group().upper() for match in corpus_words(case.source)]
        if len(words) < 5 or words[0] != "RETURN" or words[2] != "(":
            raise ValueError("unexpected aggregate fixture source")
        name, written = words[1], words[3]
        if written == "*":
            star = name == "COUNT" and witness in audit.hits[479, "rhs", "choice", "1"]
            continue
        if name not in functions:
            raise ValueError("non-minimum aggregate fixture")
        quantifier = written if written in ("ALL", "DISTINCT") else "omitted"
        if (witness not in audit.hits[482, "rhs", "choice", functions[name]] or
                witness not in audit.c_ast_witnesses[482] or
                witness not in audit.hits[480, "rhs/3", "option",
                                          "absent" if quantifier == "omitted" else "present"]):
            raise ValueError("aggregate function or quantifier lacks its same-input XML/C witness")
        if quantifier != "omitted":
            choice = "1" if quantifier == "DISTINCT" else "2"
            if (witness not in audit.hits[483, "rhs", "choice", choice] or
                    witness not in audit.c_ast_witnesses[483]):
                raise ValueError("aggregate quantifier lacks its same-input XML/C witness")
        combinations.add((name, quantifier))
    if not star or combinations != {(name, quantifier) for name in functions
                                    for quantifier in ("omitted", "ALL", "DISTINCT")}:
        raise ValueError("aggregate fixture omits a required function/quantifier combination")


def check_c16_simple_case_sites(audit, cases):
    """Bind the unvisited §20.7 simple CASE sites to XML and pre-planning AST witnesses."""
    required = {
        466: "simple case",
        468: "simple when clause",
        471: "case operand",
        472: "when operand list",
        473: "when operand",
    }
    definitions = {ordinal: name for name, (ordinal, _) in audit.definitions.items()}
    if any(definitions.get(ordinal) != name for ordinal, name in required.items()):
        raise ValueError("corrected XML CASE production ordinals changed")
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    mandatory = {int(key.split(":BNF")[1]) for key, rule in classified.items()
                 if ":BNF" in key and rule.scope == "required"}
    if not required.keys() <= mandatory:
        raise ValueError("simple CASE site link includes a non-required production")
    witnesses = {f"simple_case:{i}:valid" for i, case in enumerate(cases, 1) if case.valid}
    production_witnesses = {
        ordinal: audit.hits.get((ordinal, "rhs", "production", "derived"), set()) & witnesses
        for ordinal in required
    }
    if any(not found for found in production_witnesses.values()):
        raise ValueError("simple CASE witness omits a required production")
    expected_sites = {
        (466, "rhs/4", "repeat"): {"one", "many"},
        (466, "rhs/5", "option"): {"absent", "present"},
        (468, "rhs/2", "reference"): {"expanded"},
        (468, "rhs/4", "reference"): {"expanded"},
        (471, "rhs", "choice"): {"1"},
        (471, "rhs/1/1", "reference"): {"expanded"},
        (472, "rhs/2", "option"): {"absent", "present"},
        (472, "rhs/2/1", "group"): {"entered"},
        (472, "rhs/2/2", "repeat"): {"one", "many"},
        (472, "rhs/2/1/2", "reference"): {"expanded"},
        (473, "rhs", "choice"): {"1"},
        (473, "rhs/1/1", "reference"): {"expanded"},
    }
    for site, expected in expected_sites.items():
        number, path, operation = site
        observed = {outcome for (prod, xml_path, op, outcome), found in audit.hits.items()
                    if (prod, xml_path, op) == site and found & witnesses}
        if not expected <= observed:
            raise ValueError(f"simple CASE XML site is unvisited: {number}:{path} {expected - observed}")
    if any(not audit.c_ast_witnesses.get(ordinal, set()) & witnesses for ordinal in required):
        raise ValueError("simple CASE XML production is outside the checked C AST subtree")


def check_c16_pattern_sites(audit, cases):
    """Keep the selected minimum pattern sites tied to observed XML and C trees."""
    required = {
        195: "path concatenation", 202: "element pattern filler",
        204: "is label expression", 205: "is or colon",
        206: "element pattern predicate", 207: "element pattern where clause",
        208: "element property specification", 209: "property key value pair list",
        210: "property key value pair", 211: "edge pattern", 212: "full edge pattern",
        213: "full edge pointing left", 215: "full edge pointing right",
        219: "full edge any direction", 224: "label expression",
        225: "label disjunction", 226: "label term", 227: "label conjunction",
        228: "label factor", 229: "label negation", 230: "label primary",
        232: "parenthesized label expression",
    }
    definitions = {ordinal: name for name, (ordinal, _) in audit.definitions.items()}
    if any(definitions.get(ordinal) != name for ordinal, name in required.items()):
        raise ValueError("corrected XML pattern production ordinals changed")
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from tools import iso_coverage as coverage
    classified = coverage.index()
    coverage.evidence(classified)
    mandatory = {int(key.split(":BNF")[1]) for key, rule in classified.items()
                 if ":BNF" in key and rule.scope == "required"}
    if not required.keys() <= mandatory:
        raise ValueError("pattern site link includes a non-required production")
    witnesses = {f"pattern:{i}:valid" for i, case in enumerate(cases, 1) if case.valid}
    for ordinal in required:
        if not audit.hits.get((ordinal, "rhs", "production", "derived"), set()) & witnesses:
            raise ValueError(f"pattern fixture omits required production {ordinal}")
        if not audit.c_ast_witnesses.get(ordinal, set()) & witnesses:
            raise ValueError(f"pattern production {ordinal} is outside the checked C AST subtree")
    sites = {
        (195, "rhs/1", "reference"): {"expanded"},
        (195, "rhs/2", "reference"): {"expanded"},
        (202, "rhs/1", "option"): {"absent", "present"},
        (202, "rhs/2", "option"): {"absent", "present"},
        (202, "rhs/3", "option"): {"absent", "present"},
        (205, "rhs", "choice"): {"1", "2"},
        (206, "rhs", "choice"): {"1", "2"},
        (209, "rhs/2", "option"): {"absent", "present"},
        (209, "rhs/2/1", "group"): {"entered"},
        (209, "rhs/2/2", "repeat"): {"one", "many"},
        (212, "rhs", "choice"): {"1", "3", "7"},
        (224, "rhs", "choice"): {"1", "2"},
        (226, "rhs", "choice"): {"1", "2"},
        (228, "rhs", "choice"): {"1", "2"},
        (230, "rhs", "choice"): {"1", "3"},
    }
    for site, expected in sites.items():
        number, path, operation = site
        observed = {outcome for (prod, xml_path, op, outcome), found in audit.hits.items()
                    if (prod, xml_path, op) == site and found & witnesses}
        if not expected <= observed:
            raise ValueError(f"pattern XML site is unvisited: {number}:{path} {expected - observed}")


def check_descriptions(conditions):
    """§4.9.2. Rebuild the test digest from licensed condition names."""
    catalog = {}
    for cls in conditions:
        category = cls.attrib["category"]
        prefix = {"S": "note", "N": "note", "X": "error", "I": "info", "W": "warn"}[category]
        name = cls.attrib["name"]
        for sub in cls:
            text = sub.attrib["name"]
            if category in "SNX":
                text = name + " - " + text
            catalog[cls.attrib["code"] + sub.attrib["code"]] = prefix + ": " + text
        if category in "SNX":
            catalog[cls.attrib["code"] + "000"] = prefix + ": " + name

    root = Path(__file__).resolve().parents[2]
    sql = (root / "test/sql/query_minimum.sql").read_text()
    block = sql.split("DO $status_descriptions$", 1)[1].split("END $status_descriptions$;", 1)[0]
    codes = re.findall(r"'([0-9A-Z]{5})'", block.split("] LOOP")[0])
    if len(codes) != 25 or codes != sorted(set(codes)):
        raise ValueError("unexpected server condition inventory")
    text = "".join(code + " " + catalog[code] + "\n" for code in codes)
    digest = hashlib.sha256(text.encode("utf-8")).hexdigest()
    if re.findall(r"'([0-9a-f]{64})'", block) != [digest]:
        raise ValueError("status descriptions disagree with the XML")
    client = (root / "src/pggql_client.h").read_text()
    known = re.findall(
        r'static const PggqlClientStatus pggql_response_([0-9A-Z]{5})\s*=\s*'
        r'\{\s*"([0-9A-Z]{5})",\s*"([^"]+)"\s*\};', client)
    if len(known) != 5 or {code for _, code, _ in known} != {
            "40000", "40003", "08007", "42000", "40PGA"}:
        raise ValueError("unexpected client condition inventory")
    for label, code, desc in known:
        if label != code or (code != "40PGA" and desc != catalog[code]):
            raise ValueError(f"unexpected client description for {code}")


def inventory(pdf, annex, report=None, runtime=(), required_site_report=None, syntax_group_report=None,
              token_runtime=(), token_occurrence_report=None, directory_runtime=(), directory_report=None,
              separator_runtime=(), separator_report=None, parameter_runtime=()):
    text = subprocess.check_output(["pdftotext", "-layout", pdf, "-"], text=True)
    toc = text.split("Annex A (informative)", 1)[0]
    toc = toc[re.search(r"^1\s+Scope\.", toc, re.M).start():]
    sections = [s for s in re.findall(r"^(\d+(?:\.\d+)*)\s", toc, re.M)
                if 4 <= int(s.split('.')[0]) <= 23]
    if len(set(sections)) != 334 or len(sections) != 334:
        raise ValueError("Unexpected table of contents")
    headings = []
    parts = defaultdict(list)
    labels = {"Syntax Rules": "SR", "General Rules": "GR", "Conformance Rules": "CR",
              "Format": "FMT", "Function": "Function"}
    section = None
    for line in text[re.search(r"^4\s+Concepts$", text, re.M).start():].splitlines():
        header = re.match(r"^(\d+(?:\.\d+)*)\s+\S", line)
        if header and header[1] == '24':
            break
        if header and header[1] in sections:
            section = header[1]
            headings.append(section)
            part = "DM"
        if not section:
            continue
        if line in labels:
            part = labels[line]
        parts[section, part].append(line)
    if headings != sections:
        raise ValueError("Body does not match contents")

    # Compare every implementation choice ID referenced in the body. IA012
    # belongs to the flagger outside this minimum inventory. Cor.1 adds UA003.
    choices = set()
    for suffix, expected in (("defined", 117), ("dependent", 20)):
        xml = ET.parse(annex / f"ISO_IEC_39075(en)-implementation-{suffix}.xml")
        ids = {node.findtext("code") for node in xml.getroot()}
        if len(ids) != expected or choices & ids:
            raise ValueError("unexpected implementation choice catalog")
        choices |= ids
    references = {s: set() for s in sections}
    for (s, _), lines in parts.items():
        references[s].update(re.findall(r"\b[IU][A-Z]\d{3}\b", " ".join(lines)))
    if set.union(*references.values()) != choices - {"IA012"}:
        raise ValueError("implementation choices disagree with XML")

    grammar = ET.parse(annex / "ISO_IEC_39075(en).bnf.xml").getroot()
    names = [line.split("::=")[0].strip().strip("<> ")
             for (section, part), lines in parts.items() if part == "FMT"
             for line in lines if "::=" in line]
    if len(names) != 814 or names != [node.attrib["name"] for node in grammar]:
        raise ValueError("grammar ordinals disagree with the supplied XML")
    check_keywords(grammar)
    check_arities(grammar)
    check_derivations(grammar, report, runtime, required_site_report, syntax_group_report,
                      token_runtime=token_runtime, token_occurrence_report=token_occurrence_report,
                      directory_runtime=directory_runtime, directory_report=directory_report,
                      separator_runtime=separator_runtime, separator_report=separator_report,
                      parameter_runtime=parameter_runtime)
    conditions = ET.parse(annex / "ISO_IEC_39075(en)-conditions.xml").getroot()
    check_descriptions(conditions)
    codes = [node.attrib["code"] + code for node in conditions
             for code in ["000", *(x.attrib["code"] for x in node)]]
    if len(set(codes)) != 80:
        raise ValueError("unexpected condition codes")
    rows = []
    for section in sections:
        columns = []
        for kind in ("DM", "SR", "GR", "CR"):
            numbers = []
            for line in parts[section, kind]:
                match = re.match(r"^(\d+)\)\s*(.*)", line)
                if not match:
                    continue
                n = int(match[1])
                if kind == "CR":
                    if n != len(numbers) + 1:
                        raise ValueError((section, line[:4]))
                    gate = re.match(r"Without Feature ([A-Z0-9]{4})\b", match[2])
                    numbers.append(gate[1] if gate else "-")
                else:
                    numbers.append(n)
            if kind == "CR":
                columns.append(" ".join(numbers))
                continue
            # Two nested sublists start at the left margin in the PDF layout.
            if kind == "GR" and section == "13.2":
                if numbers[4:11] != list(range(5, 12)):
                    raise ValueError(section)
                del numbers[4:11]
            if kind == "GR" and section == "22.3":
                if numbers[3:5] != [1, 2]:
                    raise ValueError(section)
                del numbers[3:5]
            if kind == "DM":
                # Distinguish lists with restarted numbering in §§4.7.4, 4.8.2.
                counts = []
                for n in numbers:
                    if n == 1:
                        counts.append(0)
                    if n != counts[-1] + 1:
                        raise ValueError(section)
                    counts[-1] = n
                columns.append(" ".join(map(str, counts)))
            else:
                if numbers != list(range(1, len(numbers) + 1)):
                    raise ValueError((section, kind, numbers))
                columns.append(len(numbers))
        count = sum("::=" in line for line in parts[section, "FMT"])
        rows.append([section, count, *columns, " ".join(codes) if section == "23.1" else "",
                     " ".join(sorted(references[section]))])
    return rows


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pdf", type=Path)
    parser.add_argument("annex", type=Path)
    parser.add_argument("--derivation-report", type=Path,
                        help="write all corrected XML operator sites, including unobserved sites")
    parser.add_argument("--runtime-evidence", type=Path, action="append", default=[],
                        help="check a query_binding_tables derivation evidence CSV (repeat per server)")
    parser.add_argument("--required-site-report", type=Path,
                        help="write required XML production sites and checked AST witnesses")
    parser.add_argument("--syntax-group-report", type=Path,
                        help="classify the fixed 230-input baseline's 119 missing required productions")
    parser.add_argument("--token-evidence", type=Path, action="append", default=[],
                        help="check actual per-occurrence C token evidence (repeat per server)")
    parser.add_argument("--token-occurrence-report", type=Path,
                        help="write separately checked token occurrences, not production coverage")
    parser.add_argument("--directory-evidence", type=Path, action="append", default=[],
                        help="check actual root-profile parser/public/token evidence (repeat per server)")
    parser.add_argument("--directory-report", type=Path,
                        help="write constrained directory evidence without changing the program corpus")
    parser.add_argument("--separator-evidence", type=Path, action="append", default=[],
                        help="check actual bounded C separator and public evidence (repeat per server)")
    parser.add_argument("--separator-report", type=Path,
                        help="write bounded gap derivations separately from token occurrence coverage")
    parser.add_argument("--parameter-evidence", type=Path, action="append", default=[],
                        help="check the bounded extended parameter XML/C/public bridge")
    args = parser.parse_args()
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["section", "productions", "lists", "syntax", "general", "restrictions", "conditions", "choices"])
    out.writerows(inventory(args.pdf, args.annex, args.derivation_report, args.runtime_evidence,
                            args.required_site_report, args.syntax_group_report,
                            args.token_evidence, args.token_occurrence_report,
                            args.directory_evidence, args.directory_report,
                            args.separator_evidence, args.separator_report, args.parameter_evidence))
