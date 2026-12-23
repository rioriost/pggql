#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reproduce the numeric index from a licensed 2024 PDF. No standard text is exported."""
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
    doubled_quotes = {"double single quote": "quote", "double double quote": "double quote"}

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


def derive_corpus_program(rules, source):
    """Return a program derivation and the spans of its recognized lexemes."""
    scientific_type = "unsigned decimal in scientific notation"
    scientific = r"(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]*)[Ee][+-]?[A-Za-z_0-9]*"
    single_quoted = r"'(?:''|\\[A-Za-z]|[A-Za-z ])*'"
    double_quoted = r'"(?:""|\\[A-Za-z]|[A-Za-z ])*"'
    words = list(re.finditer(rf"{scientific}|[A-Za-z_0-9]+|{single_quoted}|{double_quoted}|[()+*/,{{}}-]", source))
    cursor = 0
    for word in words:
        if source[cursor:word.start()].strip(" \t\n\r"):
            raise ValueError("unexpected test terminal")
        cursor = word.end()
    if source[cursor:].strip(" \t\n\r"):
        raise ValueError("unexpected test terminal")
    # §21.2 SR31–32 and SR40–41. The two opaque productions
    # are instantiated for the witnessed ASCII repertoire only.
    quoted_rules = dict(rules)
    quoted_rules["character representation"] = [("string literal character",), ("escaped newline",)]
    quoted_rules["string literal character"] = [(("token", c),) for c in ascii_letters + " "]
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
            symbol = "character string literal"
            kind = "single-quoted" if word[0] == "'" else "double-quoted"
        else:
            symbol = None
            kind = {"+": "plus", "-": "minus"}.get(word, "word" if word[0].isalnum() or word[0] == "_" else "punctuation")
        if symbol is None:
            tokens.append(("token", word.upper() if word.upper() in terminals else "id"))
        else:
            if word not in lexical[symbol]:
                if symbol == "character string literal":
                    start = f"unbroken {kind.replace('-', ' ')} character sequence"
                    derivation = token_derivation(quoted_rules, start, [("token", c) for c in word])
                else:
                    derivation = token_derivation(rules, symbol, [("token", c) for c in word.upper()])
                if derivation is None:
                    return None, None
                lexical[symbol].add(word)
            tokens.append(("lexeme", word))
        trace.append(f"{kind}:{match.start()}-{match.end()}")
    # Keep each recognized lexeme atomic in the program chart. Two
    # integers separated by whitespace cannot become a single integer.
    program = dict(rules)
    for symbol, spellings in lexical.items():
        program[symbol] = [(("lexeme", spelling),) for spelling in sorted(spellings)]
    return token_derivation(program, "GQL-program", tokens), " ".join(trace)


def derives(rules, source):
    """Check the lexical productions before deriving a complete program."""
    return derive_corpus_program(rules, source)[0] is not None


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


def check_arithmetic_derivations(rules, sql):
    block = sql.split("DO $arithmetic_derivation$", 1)[1].split("END $arithmetic_derivation$;", 1)[0]
    cases = re.findall(
        r"^\s*\('([0-9()+*/ -]+)', ('[^']+'|NULL), (-?[0-9]+(?:\.[0-9]+)?|NULL)\),?$",
        block, re.M,
    )
    if len({expr for expr, _, _ in cases}) != 55 or len(cases) != 55:
        raise ValueError("unexpected §5.2 arithmetic witness count")
    # Select existing numeric productions for the shape witness.
    # Whole-program recognition still uses the unrestricted grammar.
    numeric = dict(rules)
    for lhs, rhs in (("value expression", ("common value expression",)),
                     ("common value expression", ("numeric value expression",))):
        if rhs not in rules[lhs]:
            raise ValueError(f"missing numeric alternative of {lhs}")
        numeric[lhs] = [rhs]
    for expression, expected_shape, expected_value in cases:
        source = f"RETURN {expression} AS v"
        valid = expected_shape != "NULL"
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


def check_character_derivations(rules, sql):
    block = sql.split("DO $character_derivation$", 1)[1].split("END $character_derivation$;", 1)[0]
    cases = re.findall(
        r"^\s*\(\$q\$(.*?)\$q\$, (\$q\$.*?\$q\$|NULL), ('[^']*'|NULL), '([^']+)'\),?$", block, re.M,
    )
    if len({src for src, _, _, _ in cases}) != 19 or len(cases) != 19:
        raise ValueError("unexpected §5.2 character function witness count")
    selected = dict(rules)
    for lhs, rhs in (("value expression", ("common value expression",)),
                     ("common value expression", ("string value expression",)),
                     ("string value expression", ("character string value expression",))):
        if rhs not in rules[lhs]:
            raise ValueError(f"missing character function alternative of {lhs}")
        selected[lhs] = [rhs]
    for source, expected_shape, expected_value, expected_trace in cases:
        valid = expected_shape != "NULL"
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
        elif expected_value != "NULL":
            raise ValueError(f"rejected XML character function cannot have a value for {source!r}")


def check_sort_derivations(rules, sql):
    block = sql.split("DO $sort_derivation$", 1)[1].split("END $sort_derivation$;", 1)[0]
    cases = re.findall(r"^\s*\(\$q\$(.*?)\$q\$, ('[^']+'|NULL)\),?$", block, re.M)
    if len(cases) != 10 or len({source for source, _ in cases}) != 10:
        raise ValueError("unexpected §5.2 sort witness count")

    def sort_specs(node):
        if node.symbol == "sort specification":
            yield node
        for child in node.children:
            yield from sort_specs(child)

    for source, expected in cases:
        tree, _ = derive_corpus_program(rules, source)
        if (tree is not None) != (expected != "NULL"):
            raise ValueError(f"unexpected XML sort derivation for {source!r}")
        if tree is not None:
            actual = []
            for spec in sort_specs(tree):
                words = [value for _, value in replay_derivation(rules, spec.symbol, spec)]
                direction = "DESC" if words[-1] in ("DESC", "DESCENDING") else "ASC"
                actual.append(direction)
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


def check_derivations(grammar):
    """Check the expected decisions in the actual SQL corpus against the XML."""
    sql = (Path(__file__).resolve().parents[1] / "sql/query_binding_tables.sql").read_text()
    block = sql.split("DO $grammar_derivation$", 1)[1].split("END $grammar_derivation$;", 1)[0]
    cases = re.findall(r"^\s*\('([^']+)', (true|false), [0-3]\)", block, re.M)
    if len({src for src, _ in cases}) != 43 or len(cases) != 43:
        raise ValueError("unexpected §5.2 witness count")
    literals = sql.split("DO $literal_derivation$", 1)[1].split("END $literal_derivation$;", 1)[0]
    literal_cases = re.findall(
        r"^\s*\(\$q\$(.+?)\$q\$, (true|false), '[a-z]+', "
        r"(?:'[^']*'|NULL|\$value\$.*?\$value\$|E'[^']*'), ('[^']*'|NULL)\),?$",
        literals, re.M,
    )
    if len({src for src, _, _ in literal_cases}) != 26 or len(literal_cases) != 26:
        raise ValueError("unexpected §5.2 literal witness count")
    rules = productions(grammar)
    check_corrections(rules)
    for source, valid in cases:
        if derives(rules, source) != (valid == "true"):
            raise ValueError(f"unexpected XML derivation for {source!r}")
    for source, valid, expected in literal_cases:
        accepted, trace = derive_corpus_program(rules, source)
        if (accepted is not None) != (valid == "true") or trace != (None if expected == "NULL" else expected[1:-1]):
            raise ValueError(f"unexpected XML literal derivation or token spans for {source!r}")
    cases_block = sql.split("DO $case_derivation$", 1)[1].split("END $case_derivation$;", 1)[0]
    case_cases = re.findall(r"^\s*\(\$q\$(.+?)\$q\$, ('[^']+'|NULL), (?:true|false|NULL)\),?$",
                            cases_block, re.M)
    if len({source for source, _ in case_cases}) != 9 or len(case_cases) != 9:
        raise ValueError("unexpected §5.2 CASE witness count")
    for source, expected in case_cases:
        program, _ = derive_corpus_program(rules, source)
        shape = None
        if program is not None:
            (case,) = case_derivations(program)
            shape = " ".join(word for _, word in replay_derivation(rules, case.symbol, case))
        if shape != (None if expected == "NULL" else expected[1:-1]):
            raise ValueError(f"unexpected XML CASE production for {source!r}")
    check_arithmetic_derivations(rules, sql)
    check_character_derivations(rules, sql)
    check_sort_derivations(rules, sql)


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


def inventory(pdf, annex):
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
    check_derivations(grammar)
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
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["section", "productions", "lists", "syntax", "general", "restrictions", "conditions", "choices"])
    out.writerows(inventory(Path(sys.argv[1]), Path(sys.argv[2])))
