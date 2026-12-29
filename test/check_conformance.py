#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the ISO ledger without requiring the licensed ISO documents or a database."""

from collections import Counter, defaultdict
from copy import deepcopy
import csv
from pathlib import Path
import re
import runpy
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools import iso_coverage as iso


class InventoryTests(unittest.TestCase):
    def test_xml_ebnf_interpretation(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        match = indexer["xml_matches"]
        rhs = ET.fromstring(
            "<rhs><kw>A</kw><group><kw>B</kw><kw>C</kw></group><repeat/>"
            "<opt><kw>D</kw><kw>E</kw></opt><group><alt><kw>F</kw></alt>"
            "<alt><kw>G</kw><group><kw>H</kw></group></alt></group></rhs>")
        for source, accepted in (("ABCF", True), ("ABCBCDEGH", True),
                                 ("AF", False), ("ABCCF", False), ("ABCDF", False),
                                 ("ABCDE", False), ("ABCFG", False)):
            atoms = [("token", word) for word in source]
            with self.subTest(source=source):
                self.assertEqual(len(atoms) in match(rhs, atoms), accepted)
        events = match(rhs, [("token", c) for c in "ABCBCDEGH"])[9]
        self.assertIn(("rhs/3", "repeat", "many"), events)
        self.assertIn(("rhs/4", "option", "present"), events)
        # A self-consistent corrupted CFG must not satisfy the XML audit.
        grammar = ET.Element("grammar")
        definition = ET.SubElement(grammar, "BNFdef", name="GQL-program")
        definition.append(rhs)
        a, f = ("token", "A"), ("token", "F")
        tree = indexer["token_derivation"]({"GQL-program": [(a, f)]}, "GQL-program", [a, f])
        self.assertIsNotNone(tree)
        with self.assertRaisesRegex(ValueError, "disagrees with XML"):
            indexer["XmlDerivationAudit"](grammar).check(tree, {})

    def test_derivation_corpus_and_runtime(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        extract = indexer["corpus_cases"]
        sql = (iso.ROOT / "test/sql/query_binding_tables.sql").read_text()
        cases = list(extract(sql))
        self.assertEqual(len(cases), 298)
        expression = [case for case in cases if case.corpus == "expression"]
        catalog = [case for case in cases if case.corpus == "catalog"]
        self.assertEqual(sum(case.valid for case in expression), 42)
        self.assertEqual(sum(case.valid for case in catalog), 13)
        lexical = [case for case in cases if case.corpus == "lexical"]
        self.assertEqual(len(lexical), 24)
        self.assertTrue(all(case.valid for case in lexical[:22]))
        self.assertFalse(any(case.valid for case in lexical[22:]))
        simple = [case for case in cases if case.corpus == "simple_case"]
        self.assertEqual(len(simple), 4)
        self.assertEqual([case.valid for case in simple], [True, True, True, False])
        self.assertEqual(simple[0].fields[1],
                         "'CASE TRUE WHEN FALSE, UNKNOWN, TRUE THEN FALSE ELSE UNKNOWN END'")
        self.assertEqual(simple[1].fields[1],
                         "'CASE TRUE WHEN FALSE, TRUE THEN TRUE ELSE FALSE END'")
        self.assertEqual(simple[2].fields[1],
                         "'CASE FALSE WHEN TRUE THEN TRUE WHEN FALSE THEN FALSE END'")
        patterns = [case for case in cases if case.corpus == "pattern"]
        self.assertEqual(len(patterns), 18)
        self.assertTrue(all(case.valid for case in patterns[:-3]))
        self.assertFalse(any(case.valid for case in patterns[-3:]))
        aggregates = [case for case in cases if case.corpus == "aggregate"]
        self.assertEqual(len(aggregates), 22)
        self.assertTrue(all(case.valid for case in aggregates[:16]))
        self.assertFalse(any(case.valid for case in aggregates[16:]))
        for damaged in (sql.replace("'MATCH (n) RETURN n IS NULL AS x', true, 1",
                                    "'MATCH (n) RETURN n IS NULL AS x', TRUE, 1", 1),
                        sql.replace("END $sort_derivation$;", "", 1),
                        sql.replace("END $pattern_derivation$;", "", 1),
                        sql.replace("END $aggregate_derivation$;", "", 1),
                        sql.replace("END $lexical_derivation$;", "", 1),
                        sql.replace("END $expression_derivation$;", "", 1),
                        sql.replace("END $catalog_derivation$;", "", 1)):
            with self.subTest(), self.assertRaises(ValueError):
                list(extract(damaged))
        case = next(c for c in cases if c.corpus == "sort" and c.valid)
        trace = "word:0-6"
        row = dict(corpus=case.corpus, source=case.source, valid="t", public_accepted="t",
                   ast=case.fields[1][1:-1], lexemes=trace)
        with tempfile.TemporaryDirectory(prefix="pggql-runtime-evidence-") as directory:
            path = Path(directory) / "runtime.csv"

            def write(rows):
                with path.open("w") as stream:
                    out = csv.DictWriter(stream, fieldnames=row)
                    out.writeheader()
                    out.writerows(rows)

            check = indexer["check_runtime_evidence"]
            traces = {(case.corpus, case.source): trace}
            write([row])
            check(path, [case], traces)
            for rows in ([], [row, row], [dict(row, public_accepted="f")],
                         [dict(row, lexemes="word:0-5")], [dict(row, ast="x:DESC")]):
                write(rows)
                with self.subTest(rows=rows), self.assertRaises(ValueError):
                    check(path, [case], traces)
            aggregate = next(c for c in aggregates if "DISTINCT" in c.source and c.valid)
            row = dict(corpus=aggregate.corpus, source=aggregate.source, valid="t",
                       public_accepted="t", ast=aggregate.fields[1][1:-1], lexemes=trace)
            write([row])
            check(path, [aggregate], {(aggregate.corpus, aggregate.source): trace})
            write([dict(row, ast=row["ast"].replace("DISTINCT", "ALL"))])
            with self.assertRaises(ValueError):
                check(path, [aggregate], {(aggregate.corpus, aggregate.source): trace})
        with tempfile.TemporaryDirectory(prefix="pggql-token-evidence-") as directory:
            path = Path(directory) / "runtime.csv"
            case = lexical[0]
            row = dict(corpus=case.corpus, source=case.source, valid="t", public_accepted="t",
                       ast="", lexemes=trace, token_value=case.fields[1][1:-1])
            def write_token(value):
                with path.open("w") as stream:
                    out = csv.DictWriter(stream, fieldnames=row)
                    out.writeheader()
                    out.writerow(dict(row, token_value=value))
            write_token(row["token_value"])
            check(path, [case], {(case.corpus, case.source): trace})
            write_token("00")
            with self.assertRaisesRegex(ValueError, "decoded token value"):
                check(path, [case], {(case.corpus, case.source): trace})

    def test_quoted_xml_decoding_and_external_recursion(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        token = lambda text: ("token", text)
        rules = {
            "character string literal": [("unbroken single quoted character sequence",)],
            "unbroken single quoted character sequence": [(token("'"), "single quoted character representation", token("'"))],
            "single quoted character representation": [("character representation",), ("double single quote",)],
            "double single quote": [(token("'"), token("'"))],
            "escaped character": [("escaped newline",), ("escaped reverse solidus",)],
            "escaped newline": [(token("\\"), token("n"))],
            "escaped reverse solidus": [(token("\\"), token("\\"))],
        }
        for spelling, expected in [(r"'\n'", "0a"), (r"'\\'", "5c"), ("''''", "27"), ("'A'", "41")]:
            self.assertEqual(indexer["quoted_xml_value"](rules, spelling), expected)
        with self.assertRaisesRegex(ValueError, "invalid quoted"):
            indexer["quoted_xml_value"](rules, r"'\x'")
        grammar = ET.fromstring(
            '<grammar><BNFdef name="character representation"><rhs><seeTheRules/></rhs></BNFdef>'
            '<BNFdef name="escaped character"><rhs><BNF name="escaped newline"/></rhs></BNFdef>'
            '<BNFdef name="escaped newline"><rhs><terminalsymbol>x</terminalsymbol></rhs></BNFdef></grammar>')
        node = indexer["Derivation"]
        leaf = node("escaped newline", (token("x"),), ())
        child = node("escaped character", ("escaped newline",), (leaf,))
        tree = node("character representation", ("escaped character",), (child,))
        audit = indexer["XmlDerivationAudit"](grammar)
        audit.witness = "lexical:1:valid"
        audit.check(tree, {"character representation": [("escaped character",)]})
        self.assertIn("lexical:1:valid", audit.hits[3, "rhs", "production", "derived"])

    def test_expression_shape_preserves_boolean_precedence(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        token = lambda text: ("token", text)
        rules = {
            "GQL-program": [("return item",)],
            "return item": [("boolean value expression",)],
            "boolean value expression": [("boolean term",),
                                         ("boolean value expression", token("OR"), "boolean term")],
            "boolean term": [("boolean literal",), ("boolean term", token("AND"), "boolean literal")],
            "boolean literal": [(token("TRUE"),), (token("FALSE"),)],
        }
        source = "TRUE OR FALSE AND FALSE"
        tree = indexer["token_derivation"](rules, "GQL-program", [token(w) for w in source.split()])
        shape, _ = indexer["expression_shape"](rules, tree, source)
        self.assertEqual(shape, "OR[TRUE,AND[FALSE,FALSE]]")
        self.assertNotEqual(shape, "AND[OR[TRUE,FALSE],FALSE]")

    def test_token_occurrences_preserve_bytes_values_and_gaps(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        grammar = ET.fromstring(
            '<grammar><BNFdef name="token"><rhs><alt><BNF name="non-delimiter token"/></alt>'
            '<alt><BNF name="delimiter token"/></alt></rhs></BNFdef>'
            '<BNFdef name="non-delimiter token"><rhs><alt><BNF name="keyword"/></alt>'
            '<alt><BNF name="regular identifier"/></alt></rhs></BNFdef>'
            '<BNFdef name="keyword"><rhs><BNF name="reserved word"/></rhs></BNFdef>'
            '<BNFdef name="reserved word"><rhs><alt><kw>RETURN</kw></alt><alt><kw>AS</kw></alt></rhs></BNFdef>'
            '<BNFdef name="regular identifier"><rhs><seeTheRules/></rhs></BNFdef>'
            '<BNFdef name="delimiter token"><rhs><alt><BNF name="character string literal"/></alt>'
            '<alt><terminalsymbol>&lt;=</terminalsymbol></alt>'
            '<alt><terminalsymbol>..</terminalsymbol></alt>'
            '<alt><terminalsymbol>.</terminalsymbol></alt></rhs></BNFdef>'
            '<BNFdef name="character string literal"><rhs><BNF name="quote"/>'
            '<opt><BNF name="character representation"/><repeat/></opt><BNF name="quote"/></rhs></BNFdef>'
            '<BNFdef name="quote"><rhs><terminalsymbol>\'</terminalsymbol></rhs></BNFdef>'
            '<BNFdef name="character representation"><rhs><seeTheRules/></rhs></BNFdef>'
            '<BNFdef name="string literal character"><rhs><seeTheRules/></rhs></BNFdef></grammar>')
        with patch.dict(indexer["TokenOccurrenceAudit"].__init__.__globals__,
                        corrected_grammar=lambda tree: tree):
            audit = indexer["TokenOccurrenceAudit"](grammar)
        source = "RETURN '\u00e9' AS x"
        trace = ("word:0:0:6:52455455524e:52455455524e "
                 "single-quoted:6:7:11:27c3a927:c3a9 word:11:12:14:4153:4153 "
                 "word:14:15:16:78:78 end:16:16:16::-")
        _, rows = audit.check(source, trace)
        self.assertEqual([(r[1], r[2]) for r in rows if r[0] == "gap"], [(6, 7), (11, 12), (14, 15)])
        self.assertTrue(all(r[-1] for r in rows if r[0] != "gap"))
        self.assertIn("4:rhs/1/1:terminal:matched", rows[0][-1])
        for damaged in (trace.replace(":7:11:", ":7:10:"),
                        trace.replace(":c3a9 ", ":65 "),
                        trace.replace("27c3a927", "276527"),
                        trace.replace("word:11:12:", "word:10:12:"),
                        trace.replace("single-quoted:", "word:"),
                        trace.rsplit(" ", 1)[0]):
            with self.subTest(damaged=damaged), self.assertRaisesRegex(ValueError, "occurrence disagrees"):
                audit.check(source, damaged)
        commented = "/*\u00e9*/" + source + " "
        observed, comment_rows = audit.source(commented)
        self.assertIn("word:0:6:12:", observed)
        self.assertEqual(comment_rows[0][:3], ("gap", 0, 6))
        self.assertEqual(comment_rows[-1][:3], ("gap", 22, 23))
        self.assertEqual(audit.check("RETURN x /*unterminated", ""), (None, []))
        with self.assertRaisesRegex(ValueError, "occurrence disagrees"):
            audit.check("RETURN x /*unterminated", "end:0:0:0::-")
        comparison = ("word:0:0:6:52455455524e:52455455524e word:6:7:8:78:78 "
                      "less-equal:8:8:10:3c3d:- word:10:10:11:78:78 end:11:11:11::-")
        audit.check("RETURN x<=x", comparison)
        with self.assertRaisesRegex(ValueError, "occurrence disagrees"):
            audit.check("RETURN x<=x", comparison.replace("less-equal:", "greater-equal:"))
        with self.assertRaisesRegex(ValueError, "outside the bounded"):
            audit.source("RETURN '\u03a9' AS x")
        parent = ("word:0:0:6:52455455524e:52455455524e "
                  "double-period:6:7:9:2e2e:- word:9:10:11:78:78 end:11:11:11::-")
        audit.check("RETURN .. x", parent)
        with self.assertRaisesRegex(ValueError, "occurrence disagrees"):
            audit.check("RETURN .. x", parent.replace("double-period:6:7:9:2e2e:-",
                                                     "ascii-2e:6:7:8:2e:- ascii-2e:8:8:9:2e:-"))

    def test_directory_fixture_extraction_is_strict(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        extract = indexer["directory_cases"]
        sql = (iso.ROOT / "test/sql/query_graph_ddl.sql").read_text()
        cases = extract(sql)
        self.assertEqual(len(cases), 22)
        self.assertEqual(sum(accepted for _, accepted in cases), 2)
        self.assertTrue(all(source.startswith(("CREATE GRAPH ", "DROP GRAPH ")) for source, _ in cases))
        for damaged in (sql.replace("END $directory_boundary$;", "", 1),
                        sql.replace("('CREATE GRAPH /dir_host/s/dir_child ANY')",
                                    "('CREATE GRAPH /dir_host/s/dir_child ANY'), junk", 1),
                        sql.replace("gql.request('DROP GRAPH . /* gap */ / ddl_open_probe')",
                                    "gql.request('DROP GRAPH ./other')", 1)):
            with self.subTest(damaged=damaged != sql), self.assertRaises(ValueError):
                extract(damaged)

    def test_descriptor_scope_rejects_written_required_parent(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_descriptor_scope"]
        grammar = ET.Element("grammar")
        for ordinal in range(1, 362):
            definition = ET.SubElement(grammar, "BNFdef", name=f"synthetic {ordinal}")
            ET.SubElement(definition, "rhs")
        grammar[358].set("name", "value type")
        grammar[360].set("name", "predefined type")
        ET.SubElement(grammar[0][0], "BNF", name="value type")
        ET.SubElement(grammar[358][0], "BNF", name="predefined type")
        parents = {359: ("value type", {1}), 361: ("predefined type", {359})}
        scopes = {1: "excluded", 359: "required", 361: "required", 372: "excluded"}
        with patch.dict(check.__globals__, DESCRIPTOR_PARENTS=parents, corrected_grammar=lambda root: root):
            check(grammar, scopes)
            with self.assertRaisesRegex(ValueError, "parent scope changed"):
                check(grammar, {**scopes, 1: "required"})
            ET.SubElement(grammar[1][0], "BNF", name="value type")
            with self.assertRaisesRegex(ValueError, "written parents changed"):
                check(grammar, scopes)

    def test_feature_arm_scope_requires_exact_sites_and_feature_decisions(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_feature_arm_scope"]
        grammar = ET.Element("grammar")
        for ordinal in range(1, 722):
            definition = ET.SubElement(grammar, "BNFdef", name=f"synthetic {ordinal}")
            ET.SubElement(definition, "rhs")
        grammar[4].set("name", "arm")
        ET.SubElement(grammar[2][0], "BNF", name="arm")
        ET.SubElement(grammar[720][0], "BNF", name="arm")
        rules = {
            3: SimpleNamespace(scope="excluded", reason="optional G001"),
            5: SimpleNamespace(scope="required", reason=""),
            721: SimpleNamespace(scope="required", reason=""),
        }
        selected = {"GC04", "GG01"}
        with patch.dict(check.__globals__, FEATURE_ARM_PARENTS={5: ("arm", "3:rhs/1 721:rhs/1")},
                        FEATURE_ARM_PARENT_REASONS={3: "optional G001"},
                        FEATURE_ARM_PARENT_NAMES={3: "synthetic 3", 721: "synthetic 721"},
                        corrected_grammar=lambda root: root):
            self.assertEqual(check(grammar, rules, selected)[5],
                             ("arm", ("721:rhs/1",), ("3:rhs/1",)))
            extra = deepcopy(grammar)
            ET.SubElement(extra[1][0], "BNF", name="arm")
            moved = deepcopy(grammar)
            moved[2][0].insert(0, ET.Element("kw"))
            renamed = deepcopy(grammar)
            renamed[4].set("name", "other")
            renamed_parent = deepcopy(grammar)
            renamed_parent[2].set("name", "other parent")
            for modified in (extra, moved, renamed, renamed_parent):
                with self.subTest(modified=modified), self.assertRaises(ValueError):
                    check(modified, rules, selected)
            for modified in (
                {**rules, 3: SimpleNamespace(scope="required", reason="optional G001")},
                {**rules, 3: SimpleNamespace(scope="excluded", reason="optional G002")},
                {**rules, 5: SimpleNamespace(scope="excluded", reason="")},
                {**rules, 721: SimpleNamespace(scope="excluded", reason="")},
            ):
                with self.subTest(modified=modified), self.assertRaises(ValueError):
                    check(grammar, modified, selected)
            with self.assertRaisesRegex(ValueError, "profile changed"):
                check(grammar, rules, {"GC04", "GG02"})

    def test_external_root_scope_requires_exact_direct_parent_paths(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_external_root_scope"]
        grammar = ET.Element("grammar")
        for ordinal in range(1, 815):
            definition = ET.SubElement(grammar, "BNFdef", name=f"synthetic {ordinal}")
            ET.SubElement(definition, "rhs")

        names = {
            203: "element variable declaration", 456: "value specification",
            605: "authorization identifier", 622: "graph pattern variable",
            623: "path or subpath variable", 624: "element variable", 628: "literal",
            630: "general literal", 662: "signed numeric literal", 663: "sign",
            664: "unsigned numeric literal", 706: "identifier",
            707: "general parameter reference",
            708: "non-delimited identifier", 709: "regular identifier",
            710: "extended identifier", 757: "truncating whitespace",
            758: "bidirectional control character", 772: "GQL terminal character",
            773: "GQL language character", 814: "other language character",
        }
        for ordinal, name in names.items():
            grammar[ordinal - 1].set("name", name)

        def add_ref(owner, path, target):
            current = grammar[owner - 1].find("rhs")
            indexes = [int(part) for part in path.split("/")[1:]]
            for position, index in enumerate(indexes):
                while len(current) < index:
                    current.append(ET.Element("alt"))
                child = current[index - 1]
                if position == len(indexes) - 1:
                    child.tag = "BNF"
                    child.set("name", target)
                else:
                    current = child

        references = {
            605: (("rhs/1", "identifier"),),
            622: (("rhs/1/1", "element variable"), ("rhs/2/1", "path or subpath variable")),
            628: (("rhs/1/1", "signed numeric literal"), ("rhs/2/1", "general literal")),
            662: (("rhs/1/1", "sign"), ("rhs/2", "unsigned numeric literal")),
            708: (("rhs/1/1", "regular identifier"), ("rhs/2/1", "extended identifier")),
            757: (), 758: (),
            772: (("rhs/1/1", "GQL language character"), ("rhs/2/1", "other language character")),
        }
        for owner, refs in references.items():
            for path, target in refs:
                add_ref(owner, path, target)
        for ordinal in (757, 758):
            ET.SubElement(grammar[ordinal - 1].find("rhs"), "seeTheRules")
        add_ref(456, "rhs/1/1", "literal")
        add_ref(628, "rhs/1/1", "signed numeric literal")
        add_ref(203, "rhs/2", "element variable")
        for parent_path in indexer["EXTERNAL_ROOT_BRANCH_PARENTS"][709]:
            parent, path = parent_path.split(":", 1)
            add_ref(int(parent), path, "regular identifier")
        for parent_path in indexer["EXTERNAL_ROOT_BRANCH_PARENTS"][710]:
            parent, path = parent_path.split(":", 1)
            add_ref(int(parent), path, "extended identifier")

        reason = "No direct production references. Value conformance tests occur in optional session and procedure bindings"
        branch_reason = "G004 G048 path or subpath variables"
        rules = {ordinal: SimpleNamespace(scope="required", reason="")
                 for ordinal in set(indexer["EXTERNAL_ROOT_EXPECTATIONS"]) |
                 {203, 622, 624, 628, 630, 662, 706, 707, 709, 710, 773, 814}}
        rules[456] = SimpleNamespace(scope="excluded", reason=reason)
        rules[623] = SimpleNamespace(scope="excluded", reason=branch_reason)
        for ordinal, (_, branch_reason) in indexer["EXTERNAL_ROOT_BRANCH_SCOPES"].items():
            rules[ordinal] = SimpleNamespace(scope="required" if ordinal != 623 else "excluded",
                                             reason=branch_reason)
        groups = set(indexer["EXTERNAL_ROOT_EXPECTATIONS"])
        with patch.dict(check.__globals__, corrected_grammar=lambda root: root):
            result = check(grammar, rules, groups, {"GC04", "GG01"})
            self.assertEqual(result[628][1], ("456:rhs/1/1",))
            self.assertEqual(result[662][1], ("628:rhs/1/1",))
            self.assertEqual(result[605][1], ())
            self.assertEqual(result[758][1], ())

            corrupted = deepcopy(grammar)
            ET.SubElement(ET.SubElement(corrupted[1][0], "group"),
                          "BNF", name="authorization identifier")
            with self.assertRaisesRegex(ValueError, "direct parents changed: 605"):
                check(corrupted, rules, groups, {"GC04", "GG01"})

            for ordinal in (757, 758):
                for replacement in ("literal", "empty"):
                    corrupted = deepcopy(grammar)
                    rhs = corrupted[ordinal - 1].find("rhs")
                    rhs.clear()
                    if replacement == "literal":
                        ET.SubElement(rhs, "terminalsymbol").text = "x"
                    with self.subTest(ordinal=ordinal, replacement=replacement):
                        with self.assertRaisesRegex(ValueError, f"opaque RHS changed: {ordinal}"):
                            check(corrupted, rules, groups, {"GC04", "GG01"})

    def test_separator_gap_uses_corrected_xml_and_bounded_prose(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        grammar = ET.fromstring(
            '<grammar><BNFdef name="separator"><rhs><group><alt><BNF name="comment"/></alt>'
            '<alt><BNF name="whitespace"/></alt></group><repeat/></rhs></BNFdef>'
            '<BNFdef name="whitespace"><rhs><seeTheRules/></rhs></BNFdef>'
            '<BNFdef name="comment"><rhs><alt><BNF name="simple comment"/></alt>'
            '<alt><BNF name="bracketed comment"/></alt></rhs></BNFdef>'
            '<BNFdef name="simple comment"><rhs><terminalsymbol>//</terminalsymbol>'
            '<opt><BNF name="simple comment character"/><repeat/></opt><BNF name="newline"/></rhs></BNFdef>'
            '<BNFdef name="simple comment character"><rhs><seeTheRules/></rhs></BNFdef>'
            '<BNFdef name="newline"><rhs><seeTheRules/></rhs></BNFdef>'
            '<BNFdef name="bracketed comment"><rhs><terminalsymbol>/*</terminalsymbol>'
            '<BNF name="bracketed comment contents"/><terminalsymbol>*/</terminalsymbol></rhs></BNFdef>'
            '<BNFdef name="bracketed comment contents"><rhs><seeTheRules/></rhs></BNFdef></grammar>')
        with patch.dict(indexer["SeparatorOccurrenceAudit"].__init__.__globals__,
                        corrected_grammar=lambda tree: tree):
            audit = indexer["SeparatorOccurrenceAudit"](grammar)
        scope, sites = audit.separator(" /*é*/\t//note\r\n")
        self.assertEqual(scope, "bounded-prose-atoms")
        self.assertIn("1:rhs:production:derived", sites)
        self.assertIn("2:rhs:production:instantiated", sites)
        self.assertIn("8:rhs:production:instantiated", sites)
        self.assertEqual(audit.separator("//note"), ("optional-eof-extension", ""))
        for invalid in ("/*unterminated", "@", "/*界*/"):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                audit.separator(invalid)

    def test_separator_fixture_extraction_is_strict(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        extract = indexer["separator_cases"]
        sql = (iso.ROOT / "test/sql/query_binding_tables.sql").read_text()
        cases = extract(sql)
        self.assertEqual(len(cases), 12)
        self.assertIn(("RETURN--note\r\nTRUE AS v", "ok", "GB02"), cases)
        for damaged in (sql.replace("END $separator_occurrences$;", "", 1),
                        sql.replace("'GB03-eof'", "'unknown'", 1)):
            with self.subTest(damaged=damaged != sql), self.assertRaises(ValueError):
                extract(damaged)

    def test_separator_csv_preserves_crlf_source(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_separator_occurrences"]
        source = "RETURN\r\nTRUE"

        class FakeAudit:
            def __init__(self, grammar):
                pass

            def check(self, actual, trace):
                if actual != source or trace != "trace":
                    raise ValueError("wrong source or trace")
                return trace, []

        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "evidence.csv"
            with path.open("w", newline="") as stream:
                writer = csv.writer(stream)
                writer.writerow(("source", "public_state", "public_value", "feature", "token_state", "tokens"))
                writer.writerow((source, "00000", "t", "", "00000", "trace"))
            with patch.dict(check.__globals__,
                            separator_cases=lambda _: [(source, "ok", "mandatory")],
                            SeparatorOccurrenceAudit=FakeAudit):
                check(None, [path])

    def test_extended_parameter_evidence_rejects_mutations(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_extended_parameter_evidence"]
        row = ["RETURN $\u0301 AS v", "P[\u0301]",
               "word:0:0:6:52455455524e:52455455524e "
               "parameter:6:7:10:24cc81:cc81 word:10:11:13:4153:4153 "
               "word:13:14:15:76:76 end:15:15:15::-", "t"]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "parameter.csv"
            for column in range(-1, len(row)):
                altered = row.copy()
                if column >= 0:
                    altered[column] += "x"
                with path.open("w", newline="") as stream:
                    writer = csv.writer(stream)
                    writer.writerow(("source", "syntax", "tokens", "public_value"))
                    writer.writerow(altered)
                if column < 0:
                    check([path])
                else:
                    with self.subTest(column=column), self.assertRaises(ValueError):
                        check([path])
            with self.assertRaises(ValueError):
                check([])

    def test_other_digit_evidence_rejects_mutations(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_other_digit_evidence"]
        rows = [
            ["RETURN 5 AS v", "5",
             "word:0:0:6:52455455524e:52455455524e integer:6:7:8:35:35 "
             "word:8:9:11:4153:4153 word:11:12:13:76:76 end:13:13:13::-", "5", "0"],
            ["RETURN \u0665 AS v", "5",
             "word:0:0:6:52455455524e:52455455524e integer:6:7:9:d9a5:35 "
             "word:9:10:12:4153:4153 word:12:13:14:76:76 end:14:14:14::-", "5", "0"],
            ["RETURN \U000104a5 AS v", "5",
             "word:0:0:6:52455455524e:52455455524e integer:6:7:11:f09092a5:35 "
             "word:11:12:14:4153:4153 word:14:15:16:76:76 end:16:16:16::-", "5", "0"],
        ]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "digits.csv"
            other = Path(directory) / "other.csv"

            def write(target, entries, server="180007", unicode="16.0"):
                with target.open("w", newline="") as stream:
                    writer = csv.writer(stream)
                    writer.writerow(("source", "syntax", "tokens", "public_value", "feature_count",
                                     "server_version_num", "unicode_version"))
                    writer.writerows([*row, server, unicode] for row in entries)

            write(other, rows, "190000", "17.0")
            for column in range(-1, len(rows[0])):
                altered = [row.copy() for row in rows]
                if column >= 0:
                    altered[2][column] += "x"
                write(path, altered)
                if column < 0:
                    check([path, other])
                else:
                    with self.subTest(column=column), self.assertRaises(ValueError):
                        check([path, other])
            for old, new in (("integer:6:7:11:", "integer:6:7:10:"),
                             ("f09092a5:35", "f09092a5:36"),
                             ("integer:6:7:11:", "word:6:7:11:"),
                             ("f09092a5:35", "f09092a4:35")):
                altered = [row.copy() for row in rows]
                altered[2][2] = altered[2][2].replace(old, new)
                write(path, altered)
                with self.subTest(old=old, new=new), self.assertRaises(ValueError):
                    check([path, other])
            for entries in (rows + rows[:1], rows[:2]):
                write(path, entries)
                with self.assertRaises(ValueError):
                    check([path, other])
            write(path, rows)
            for paths in ([], [path], [other], [path, path], [other, other],
                          [path, other, other]):
                with self.subTest(paths=paths), self.assertRaises(ValueError):
                    indexer["check_other_digit"](None, [], paths)
            for server, unicode in (("180008", "16.0"), ("180007", "17.0"),
                                    ("190000", "16.0"), ("190000", "17.0.0"),
                                    ("200000", "17.0"), ("invalid", "16.0")):
                write(other, rows, server, unicode)
                with self.subTest(server=server, unicode=unicode), self.assertRaises(ValueError):
                    indexer["check_other_digit"](None, [], [path, other])
            write(other, rows, "190042", "17.0")
            write(path, rows, "180099")
            check([other, path])  # Input order and patch versions are not fixed.
            path.write_text(path.read_text().replace("180099,16.0", "180098,16.0", 1))
            with self.assertRaisesRegex(ValueError, "inconsistent"):
                indexer["check_other_digit"](None, [], [path, other])
            write(path, rows)
            path.write_text(path.read_text().replace("180007,16.0", "180007,17.0", 1))
            with self.assertRaisesRegex(ValueError, "inconsistent"):
                indexer["check_other_digit"](None, [], [path, other])

    def test_other_digit_requires_official_sources(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "modified"
            path.write_text("<grammar/>")
            check = indexer["check_other_digit"]
            with patch.dict(check.__globals__, check_other_digit_evidence=lambda _: None):
                with self.assertRaisesRegex(ValueError, "official original BNF"):
                    check(path, [], [])
            with self.assertRaisesRegex(ValueError, "UnicodeData version"):
                indexer["check_other_digit_ucd"]([path, path])

    def test_quoted_repertoire_bridge_rejects_mutations(self):
        sys.path.insert(0, str(iso.DATA))
        try:
            bridge = runpy.run_path(str(iso.DATA / "quoted_repertoire_bridge.py"))
        finally:
            sys.path.pop(0)
        expected = bridge["expected_rows"]
        check = bridge["check_evidence"]
        fields = bridge["FIELDS"]
        with tempfile.TemporaryDirectory() as directory:
            pg18, pg19 = (Path(directory) / name for name in ("18.csv", "19.csv"))

            def write(path, rows):
                with path.open("w", newline="", encoding="utf-8") as stream:
                    writer = csv.DictWriter(stream, fieldnames=fields)
                    writer.writeheader()
                    writer.writerows(rows)

            rows18 = list(expected("180007", "16.0").values())
            rows19 = list(expected("190000", "17.0").values())
            write(pg18, rows18)
            write(pg19, rows19)
            check([pg19, pg18])
            self.assertEqual(len(rows18), 432)
            for key, column in (
                    (("string-single", "32", "raw"), "tokens"),
                    (("string-single", "65279", "raw"), "syntax"),
                    (("string-double", "888", "raw"), "token_state"),
                    (("string-double", "888", "escape"), "public_value"),
                    (("identifier-accent", "9", "raw"), "syntax_state"),
                    (("identifier-double", "65279", "raw"), "token_state"),
                    (("identifier-double", "47", "comment"), "graph_flags"),
                    (("string-single", "0", "split"), "public_state")):
                altered = deepcopy(rows18)
                row = next(row for row in altered
                           if (row["context"], row["codepoint"], row["form"]) == key)
                row[column] += "x"
                write(pg18, altered)
                with self.subTest(key=key, column=column), self.assertRaises(ValueError):
                    check([pg18, pg19])
            for altered in (rows18[:-1], rows18 + rows18[:1]):
                write(pg18, altered)
                with self.assertRaises(ValueError):
                    check([pg18, pg19])
            write(pg18, rows18)
            for paths in ([], [pg18], [pg18, pg18], [pg19, pg19], [pg18, pg19, pg19]):
                with self.subTest(paths=paths), self.assertRaises(ValueError):
                    check(paths)
            write(pg19, list(expected("190000", "16.0").values()))
            with self.assertRaises(ValueError):
                check([pg18, pg19])
            write(pg19, rows19)
            altered = deepcopy(rows18)
            altered[0]["unicode_version"] = "17.0"
            write(pg18, altered)
            with self.assertRaisesRegex(ValueError, "inconsistent"):
                check([pg18, pg19])
            write(pg18, rows18)
            bad = Path(directory) / "modified"
            bad.write_text("<grammar/>")
            with self.assertRaisesRegex(ValueError, "UnicodeData"):
                bridge["check_ucd"]([bad, bad])
            with patch.dict(bridge["check"].__globals__, check_ucd=lambda _: None):
                with self.assertRaisesRegex(ValueError, "official original BNF"):
                    bridge["check"](bad, [], [pg18, pg19])

    def test_whitespace_bridge_rejects_mutations(self):
        sys.path.insert(0, str(iso.DATA))
        try:
            bridge = runpy.run_path(str(iso.DATA / "whitespace_bridge.py"))
        finally:
            sys.path.pop(0)
        check = bridge["check"]
        sql = bridge["SQL"].read_text(encoding="utf-8")
        self.assertEqual(len(bridge["fixture_points"](sql)), 25)
        with self.assertRaises(ValueError):
            bridge["fixture_points"](sql.replace("8193,8194", "8193,8193", 1))
        with self.assertRaisesRegex(ValueError, "fixture source changed"):
            bridge["fixture_points"](sql.replace(
                "format('%1$sRETURN%1$s%1$sTRUE", "format('RETURN%1$s%1$sTRUE", 1))
        self.assertEqual(bridge["expected_trace"](12288).split()[0],
                         "word:0:3:9:52455455524e:52455455524e")

        fields = ("codepoint", "source", "public_outcome", "flag_count", "token_state",
                  "tokens", "server_version_num", "unicode_version")

        def row(cp, major):
            version, unicode = ("180007", "16.0") if major == 18 else ("190000", "17.0")
            if cp == 32:
                return [str(cp), " RETURN  TRUE AS v ", "accepted", "0", "00000",
                        bridge["expected_trace"](cp), version, unicode]
            return [str(cp), f"RETURN{chr(cp)}TRUE AS v", "rejected", "", "42000", "", version, unicode]

        with tempfile.TemporaryDirectory() as directory:
            pg18, pg19 = (Path(directory) / name for name in ("18.csv", "19.csv"))

            def write(path, rows, header=fields):
                with path.open("w", newline="", encoding="utf-8") as stream:
                    writer = csv.writer(stream)
                    writer.writerow(header)
                    writer.writerows(rows)

            rows18 = [row(cp, 18) for cp in (32, 28, 8203, 65279)]
            rows19 = [row(cp, 19) for cp in (32, 28, 8203, 65279)]
            write(pg18, rows18)
            write(pg19, rows19)
            with patch.dict(check.__globals__, unicode_points=lambda *_: {32},
                            fixture_points=lambda _: {32}, check_xml=lambda *_: None):
                check(None, ["16", "17"], [pg19, pg18])
                old_source = deepcopy(rows18)
                old_source[0][1] = "RETURN  TRUE AS v "
                wrong_spans = []
                first, rest = rows18[0][5].split(" ", 1)
                for bad_first in (
                        first.replace("word:0:1:7:", "word:1:1:7:", 1),
                        first.replace("word:0:1:7:", "word:0:0:7:", 1),
                        first.replace("word:0:1:7:", "word:0:1:6:", 1)):
                    altered = deepcopy(rows18)
                    altered[0][5] = f"{bad_first} {rest}"
                    wrong_spans.append(altered)
                for altered in (old_source, *wrong_spans):
                    write(pg18, altered)
                    with self.subTest(altered=altered[0]), self.assertRaisesRegex(
                            ValueError, "whitespace evidence disagrees"):
                        check(None, ["16", "17"], [pg18, pg19])
                for column in (1, 2, 3, 4, 5, 6, 7):
                    altered = deepcopy(rows18)
                    altered[0][column] += "x"
                    write(pg18, altered)
                    with self.subTest(column=column), self.assertRaises(ValueError):
                        check(None, ["16", "17"], [pg18, pg19])
                for altered in (rows18[:-1], rows18 + rows18[:1]):
                    write(pg18, altered)
                    with self.assertRaises(ValueError):
                        check(None, ["16", "17"], [pg18, pg19])
                for error, header, altered in (
                        ("columns", (*fields, "source"), [entry + [entry[1]] for entry in rows18]),
                        ("columns", (*fields, "extra"), [entry + ["extra"] for entry in rows18]),
                        ("columns", tuple(reversed(fields)), [list(reversed(entry)) for entry in rows18]),
                        ("row width", fields, [rows18[0] + ["extra"], *rows18[1:]]),
                        ("row width", fields, [rows18[0][:-1], *rows18[1:]])):
                    write(pg18, altered, header)
                    with self.subTest(header=header, width=len(altered[0])), self.assertRaisesRegex(ValueError, error):
                        check(None, ["16", "17"], [pg18, pg19])
                write(pg18, rows18)
                for paths in ([], [pg18], [pg18, pg18], [pg18, pg19, pg19]):
                    with self.assertRaises(ValueError):
                        check(None, ["16", "17"], paths)
            with self.assertRaisesRegex(ValueError, "PropList"):
                bridge["unicode_points"](pg18, bridge["UCD_HASHES"][0])

    def test_whitespace_bridge_checks_xml_alternative_and_repeat(self):
        sys.path.insert(0, str(iso.DATA))
        try:
            bridge = runpy.run_path(str(iso.DATA / "whitespace_bridge.py"))
        finally:
            sys.path.pop(0)
        grammar = ET.Element("grammar")
        for i in range(754):
            definition = ET.SubElement(grammar, "BNFdef", name=f"unused{i}")
            ET.SubElement(ET.SubElement(definition, "rhs"), "kw").text = "X"
        grammar.extend(ET.fromstring(
            '<root><BNFdef name="separator"><rhs><group><alt><BNF name="comment"/></alt>'
            '<alt><BNF name="whitespace"/></alt></group><repeat/></rhs></BNFdef>'
            '<BNFdef name="whitespace"><rhs><seeTheRules/></rhs></BNFdef>'
            '<BNFdef name="comment"><rhs><kw>COMMENT</kw></rhs></BNFdef></root>'))
        with patch.object(bridge["index"], "corrected_grammar", lambda value: value):
            bridge["check_xml"](grammar, {32})
            swapped = deepcopy(grammar)
            group = swapped[754].find("rhs/group")
            group[:] = list(reversed(group))
            missing_repeat = deepcopy(grammar)
            missing_repeat[754].find("rhs").remove(missing_repeat[754].find("rhs/repeat"))
            wrong_external = deepcopy(grammar)
            wrong_external[755].find("rhs/seeTheRules").tag = "kw"
            for modified in (swapped, missing_repeat, wrong_external):
                with self.subTest(modified=modified), self.assertRaises(ValueError):
                    bridge["check_xml"](modified, {32})

    def test_keyword_bridge_requires_complete_corrected_family(self):
        sys.path.insert(0, str(iso.DATA))
        try:
            bridge = runpy.run_path(str(iso.DATA / "keyword_bridge.py"))
        finally:
            sys.path.pop(0)
        names = bridge["fixture_names"](bridge["SQL"].read_text(encoding="utf-8"))
        self.assertEqual(len(names), 47)
        with patch.dict(bridge["export_sql"].__globals__, check_family=lambda *_: None):
            generated = bridge["export_sql"](None)
        self.assertTrue(generated.isascii())
        self.assertEqual(len(re.findall(r"\('[A-Za-z_]+','[A-Za-z_]+'\)", generated)), 49)
        self.assertNotIn("MATCH", generated)

        grammar = ET.Element("grammar")
        for i in range(719):
            definition = ET.SubElement(grammar, "BNFdef", name=f"unused{i}")
            ET.SubElement(definition, "rhs")
        grammar[718].set("name", "non-reserved word")
        for name in sorted(names):
            ET.SubElement(ET.SubElement(grammar[718][0], "alt"), "kw").text = name
        check = bridge["check_family"]
        with patch.object(bridge["index"], "corrected_grammar", lambda root: root):
            self.assertEqual(len(check(grammar, names)), 47)
            for kind in ("missing", "literal", "TYPE", "duplicate"):
                damaged = deepcopy(grammar)
                rhs = damaged[718][0]
                if kind == "missing":
                    rhs.remove(rhs[0])
                elif kind == "literal":
                    rhs[0][0].tag = "terminalsymbol"
                elif kind == "TYPE":
                    rhs[0][0].text = "TYPE"
                else:
                    rhs[0][0].text = rhs[1][0].text
                with self.subTest(kind=kind), self.assertRaises(ValueError):
                    check(damaged, names)

    def test_keyword_bridge_checks_alias_reference_and_reserved_control(self):
        sys.path.insert(0, str(iso.DATA))
        try:
            bridge = runpy.run_path(str(iso.DATA / "keyword_bridge.py"))
        finally:
            sys.path.pop(0)
        names = {"GRAPH": "graph"}
        fields = bridge["FIELDS"]
        rows = []
        for name, reference in bridge["cases"](names):
            source = f"RETURN TRUE AS {name} ORDER BY {reference}"
            rows.append([source, bridge["index"].identifier_bridge_trace(name, reference),
                         f"TRUE AS {name} ORDER {reference}:ASC" if name != "TYPE" else "",
                         "{t}" if name == reference and name != "TYPE" else "", "00000",
                         "42000" if name == "TYPE" else "00000",
                         "00000" if name == reference and name != "TYPE" else "42000",
                         "0" if name == reference and name != "TYPE" else "", "", ""])
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory) / f"{major}.csv" for major in (18, 19)]

            def write(path, data, major, header=fields):
                with path.open("w", encoding="utf-8", newline="") as stream:
                    writer = csv.writer(stream)
                    writer.writerow(header)
                    writer.writerows([*row[:8], f"{major}0000",
                                      "17.0" if major == 18 else "16.0"] for row in data)

            for path, major in zip(paths, (18, 19)):
                write(path, rows, major)
            bridge["check_evidence"](paths, names)  # Unicode version is metadata, not a gate.
            for row, column, value in ((0, 1, "wrong-byte-span"), (0, 2, "TRUE AS other ORDER graph:ASC"),
                                       (0, 3, "{f}"), (1, 5, "00000"), (2, 6, "00000")):
                damaged = deepcopy(rows)
                damaged[row][column] = value
                write(paths[0], damaged, 18)
                with self.subTest(row=row, column=column), self.assertRaisesRegex(ValueError, "evidence disagrees"):
                    bridge["check_evidence"](paths, names)
            write(paths[0], rows + rows[:1], 18)
            with self.assertRaises(ValueError):
                bridge["check_evidence"](paths, names)
            write(paths[0], rows, 18, (*fields, "source"))
            with self.assertRaisesRegex(ValueError, "columns"):
                bridge["check_evidence"](paths, names)
            write(paths[0], rows, 18)
            with self.assertRaises(ValueError):
                bridge["check_evidence"]([paths[0], paths[0]], names)

    def test_return_alias_evidence_rejects_mutations(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_return_alias_evidence"]
        fields = ("source", "syntax", "syntax_state", "public_values", "public_state",
                  "feature_count", "graph_feature_count", "identity_ok", "server_version_num")
        rows = [
            ["MATCH (n:N) RETURN n", "VAR[n] AS n", "00000", "{7,11}", "00000", "1", "1", "t"],
            ["MATCH (n:N) RETURN n AS n", "VAR[n] AS n", "00000", "{7,11}", "00000", "1", "1", "t"],
            ["MATCH (n:N) RETURN TRUE", "", "42000", "", "42000", "", "", ""],
        ]
        with tempfile.TemporaryDirectory() as directory:
            path, other = (Path(directory) / name for name in ("18.csv", "19.csv"))

            def write(target, entries, server):
                with target.open("w", newline="") as stream:
                    writer = csv.writer(stream)
                    writer.writerow(fields)
                    writer.writerows([*row, server] for row in entries)

            write(other, rows, "190000")
            write(path, rows, "180007")
            check([other, path])
            stale = deepcopy(rows)
            stale[0][5:7] = ["0", "0"]
            write(path, stale, "180007")
            with self.assertRaises(ValueError):
                check([other, path])
            for row in range(len(rows)):
                for column in range(len(rows[row])):
                    altered = deepcopy(rows)
                    altered[row][column] += "x"
                    write(path, altered, "180007")
                    with self.subTest(row=row, column=column), self.assertRaises(ValueError):
                        check([path, other])
            for entries in ([], rows[:2], rows + rows[:1]):
                write(path, entries, "180007")
                with self.assertRaises(ValueError):
                    check([path, other])
            write(path, rows, "180099")
            for paths in ([], [path], [path, path], [other, other], [path, other, other]):
                with self.subTest(paths=paths), self.assertRaises(ValueError):
                    indexer["check_return_alias"](None, paths)
            for server in ("180008", "200000", "invalid"):
                write(other, rows, server)
                with self.subTest(server=server), self.assertRaises(ValueError):
                    check([path, other])
            write(other, rows, "190042")
            check([other, path])
            path.write_text(path.read_text().replace("180099", "180098", 1))
            with self.assertRaisesRegex(ValueError, "inconsistent"):
                check([path, other])
            write(path, rows, "180007")
            forged = Path(directory) / "forged.xml"
            forged.write_text("<grammar/>")
            with self.assertRaisesRegex(ValueError, "official original BNF"):
                indexer["check_return_alias"](forged, [path, other])

    def test_identifier_bridge_occurrences_and_versions(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_identifier_evidence"]
        prefix = ("word:0:0:6:52455455524e:52455455524e "
                  "word:6:7:11:54525545:54525545 word:11:12:14:4153:4153 ")
        traces = {
            "a": prefix + "word:14:15:16:61:61 word:16:17:22:4f52444552:4f52444552 "
                 "word:22:23:25:4259:4259 word:25:26:27:61:61 end:27:27:27::-",
            "\u03b1\u0308": prefix +
                 "word:14:15:19:ceb1cc88:ceb1cc88 word:19:20:25:4f52444552:4f52444552 "
                 "word:25:26:28:4259:4259 word:28:29:33:ceb1cc88:ceb1cc88 end:33:33:33::-",
            "\U00010940\u0308": prefix +
                 "word:14:15:21:f090a580cc88:f090a580cc88 word:21:22:27:4f52444552:4f52444552 "
                 "word:27:28:30:4259:4259 word:30:31:37:f090a580cc88:f090a580cc88 end:37:37:37::-",
            "ABSTRACT": prefix +
                 "word:14:15:23:4142535452414354:4142535452414354 word:23:24:29:4f52444552:4f52444552 "
                 "word:29:30:32:4259:4259 word:32:33:41:4142535452414354:4142535452414354 end:41:41:41::-",
            "ABSTRACTx": prefix +
                 "word:14:15:24:414253545241435478:414253545241435478 word:24:25:30:4f52444552:4f52444552 "
                 "word:30:31:33:4259:4259 word:33:34:43:414253545241435478:414253545241435478 end:43:43:43::-",
        }
        fields = ("source", "tokens", "syntax", "public_values", "token_state", "syntax_state",
                  "public_state", "feature_count", "server_version_num", "unicode_version")

        def rows(major):
            result = []
            cases = [(name, name) for name in ("a", "\u03b1\u0308", "\U00010940\u0308", "\u0308a")]
            cases += [("\u03b1\u0308", "a"), ("\U00010940\u0308", "a")]
            cases += [("ABSTRACT", "ABSTRACT"), ("ABSTRACTx", "ABSTRACTx")]
            for name, reference in cases:
                lexical = name in traces and (major == 19 or name != "\U00010940\u0308")
                parsed = lexical and name != "ABSTRACT"
                accepted = parsed and name == reference
                trace = traces.get(name, "")
                if reference != name and name == "\u03b1\u0308":
                    trace = trace.replace("word:28:29:33:ceb1cc88:ceb1cc88 end:33:33:33::-",
                                          "word:28:29:30:61:61 end:30:30:30::-")
                if reference != name and name == "\U00010940\u0308":
                    trace = trace.replace("word:30:31:37:f090a580cc88:f090a580cc88 end:37:37:37::-",
                                          "word:30:31:32:61:61 end:32:32:32::-")
                result.append([f"RETURN TRUE AS {name} ORDER BY {reference}",
                               trace if lexical else "",
                               f"TRUE AS {name} ORDER {reference}:ASC" if parsed else "",
                               "{t}" if accepted else "", "00000" if lexical else "42000",
                               "00000" if parsed else "42000",
                               "00000" if accepted else "42000",
                               "0" if accepted else "", f"{major}0000", f"{major - 2}.0"])
            return result

        with tempfile.TemporaryDirectory() as directory:
            p18, p19 = (Path(directory) / f"pg{v}.csv" for v in (18, 19))

            def write(path, data):
                with path.open("w", newline="") as stream:
                    out = csv.writer(stream)
                    out.writerow(fields)
                    out.writerows(data)

            write(p18, rows(18))
            write(p19, rows(19))
            check([p19, p18])
            for column in range(len(fields)):
                altered = rows(19)
                altered[1][column] += "x"
                write(p19, altered)
                with self.subTest(column=column), self.assertRaises(ValueError):
                    check([p18, p19])
            for old, new in (("word:14:15:19:", "word:14:15:17:"),
                             ("word:28:29:33:", "word:28:29:31:"),
                             ("ceb1cc88:ceb1cc88", "ceb1cc88:ceb1"),
                             ("word:14:15:19:", "parameter:14:15:19:")):
                altered = rows(19)
                altered[1][1] = altered[1][1].replace(old, new)
                write(p19, altered)
                with self.subTest(old=old), self.assertRaises(ValueError):
                    check([p18, p19])
            altered = rows(19)
            altered[2] = rows(18)[2][:-2] + altered[2][-2:]
            write(p19, altered)
            with self.assertRaises(ValueError):
                check([p18, p19])  # New Unicode17 spelling must not reject on PG19.
            for column, value in ((2, "TRUE AS \u03b1\u0308 ORDER a:ASC"),
                                  (3, "{f}"), (7, "1")):
                altered = rows(19)
                altered[1][column] = value
                write(p19, altered)
                with self.subTest(column=column, value=value), self.assertRaises(ValueError):
                    check([p18, p19])
            altered = rows(19)
            altered[4][4:7] = ["42000", "42000", "42000"]
            write(p19, altered)
            with self.assertRaises(ValueError):
                check([p18, p19])  # Undefined reference must pass the scanner and C parser.
            altered = rows(19)
            altered[4][3], altered[4][6], altered[4][7] = "{t}", "00000", "0"
            write(p19, altered)
            with self.assertRaises(ValueError):
                check([p18, p19])  # A constant result must not bypass undefined-name rejection.
            altered = rows(19)
            altered[6][2:8] = ["TRUE AS ABSTRACT ORDER ABSTRACT:ASC", "{t}", "00000", "00000", "00000", "0"]
            write(p19, altered)
            with self.assertRaises(ValueError):
                check([p18, p19])  # A pre-reserved token must not become a bare alias.
            altered = rows(19)
            altered[7][2:8] = ["", "", "00000", "42000", "42000", ""]
            write(p19, altered)
            with self.assertRaises(ValueError):
                check([p18, p19])  # A keyword prefix alone must not reserve the longer name.
            write(p19, rows(19))
            for paths in ([p18], [p18, p18], [p19, p19], []):
                with self.assertRaises(ValueError):
                    indexer["check_identifier_bridge"](None, [], [], paths)

    def test_token_boundary_fixture_is_strict(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        sql = (iso.ROOT / "test/sql/query_binding_tables.sql").read_text()
        self.assertEqual(len(indexer["token_boundary_cases"](sql)), 3)
        with self.assertRaises(ValueError):
            indexer["token_boundary_cases"](sql.replace("END $token_boundaries$;", "", 1))

    def test_expression_runtime_rejects_changed_normal_form(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        cases = list(indexer["corpus_cases"]((iso.ROOT / "test/sql/query_binding_tables.sql").read_text()))
        case = next(c for c in cases if c.corpus == "expression" and "IS NFC NORMALIZED" in c.source)
        trace = "fixture-token-trace"
        row = dict(corpus=case.corpus, source=case.source, valid="t", public_accepted="t",
                   ast=case.fields[1][1:-1], lexemes=trace)
        with tempfile.TemporaryDirectory(prefix="pggql-expression-evidence-") as directory:
            path = Path(directory) / "runtime.csv"
            for damaged in (False, True):
                with path.open("w") as stream:
                    out = csv.DictWriter(stream, fieldnames=row)
                    out.writeheader()
                    out.writerow(dict(row, ast=row["ast"].replace("NFC", "NFD") if damaged else row["ast"]))
                if damaged:
                    with self.assertRaisesRegex(ValueError, "C AST disagrees"):
                        indexer["check_runtime_evidence"](path, [case], {(case.corpus, case.source): trace})
                else:
                    indexer["check_runtime_evidence"](path, [case], {(case.corpus, case.source): trace})

    def test_lexical_sites_require_same_token_witness(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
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
        witness = "lexical:1:valid"
        audit = SimpleNamespace(definitions={name: (number, None) for number, name in required.items()},
                                hits=defaultdict(set),
                                token_witnesses={number: {witness} for number in required})
        sites = {
            **{(n, "rhs/1", "option"): ("absent",) for n in (633, 634, 635)},
            **{(n, "rhs/2", "option"): ("absent", "present") for n in (637, 638)},
            (639, "rhs/2", "option"): ("present",),
            **{(n, "rhs/2/2", "repeat"): ("one", "many") for n in (637, 638, 639)},
            **{(n, "rhs", "choice"): ("1", "2") for n in (640, 641, 642, 658, 711)},
            (648, "rhs", "choice"): tuple(str(i) for i in range(1, 11)),
        }
        for (number, route, op), outcomes in sites.items():
            for outcome in outcomes:
                audit.hits[number, route, op, outcome].add(witness)
        cases = [SimpleNamespace(valid=True)]
        indexer["check_c16_lexical_sites"](audit, cases)
        audit.token_witnesses[648].clear()
        with self.assertRaisesRegex(ValueError, "lacks a checked C token"):
            indexer["check_c16_lexical_sites"](audit, cases)

    def test_aggregate_xml_shape_preserves_function_quantifier_and_operand(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        token = lambda text: ("token", text)
        number = ("lexeme", "2")
        rules = {
            "aggregate function": [(token("COUNT"), token("("), token("*"), token(")")),
                                   ("general set function",)],
            "general set function": [("general set function type", token("("),
                                      "value expression", token(")")),
                                     ("general set function type", token("("),
                                      "set quantifier", "value expression", token(")"))],
            "general set function type": [(token("SUM"),), (token("AVG"),)],
            "set quantifier": [(token("ALL"),), (token("DISTINCT"),)],
            "value expression": [("numeric value expression",)],
            "numeric value expression": [("unsigned decimal integer",)],
            "unsigned decimal integer": [(number,)],
        }
        for source, expected in [
                (["COUNT", "(", "*", ")"], "COUNT[STAR]"),
                (["SUM", "(", "2", ")"], "SUM[ALL,2]"),
                (["SUM", "(", "ALL", "2", ")"], "SUM[ALL,2]"),
                (["AVG", "(", "DISTINCT", "2", ")"], "AVG[DISTINCT,2]")]:
            atoms = [number if word == "2" else token(word) for word in source]
            tree = indexer["token_derivation"](rules, "aggregate function", atoms)
            self.assertIsNotNone(tree)
            self.assertEqual(indexer["aggregate_shape"](rules, tree), expected)

    def test_aggregate_sites_require_each_same_input_combination(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        check = indexer["check_c16_aggregate_sites"]
        required = {479: "aggregate function", 480: "general set function",
                    482: "general set function type", 483: "set quantifier"}
        cases = [SimpleNamespace(valid=True, source="RETURN COUNT(*) AS v")]
        for name in ("AVG", "COUNT", "MAX", "MIN", "SUM"):
            for quantifier in ("", "ALL ", "DISTINCT "):
                cases.append(SimpleNamespace(valid=True, source=f"RETURN {name}({quantifier}2) AS v"))
        witnesses = {f"aggregate:{i}:valid" for i in range(1, len(cases) + 1)}
        audit = SimpleNamespace(definitions={name: (number, None) for number, name in required.items()},
                                hits=defaultdict(set),
                                c_ast_witnesses=defaultdict(set))
        for number in required:
            audit.hits[number, "rhs", "production", "derived"] = set(witnesses)
            audit.c_ast_witnesses[number] = set(witnesses)
        sites = {
            (479, "rhs", "choice"): ("1", "2"),
            **{(479, f"rhs/1/{i}", "reference"): ("expanded",) for i in (2, 3, 4)},
            (479, "rhs/2/1", "reference"): ("expanded",),
            **{(480, f"rhs/{i}", "reference"): ("expanded",) for i in (1, 2, 4, 5)},
            (480, "rhs/3", "option"): ("absent", "present"),
            (480, "rhs/3/1", "reference"): ("expanded",),
            (482, "rhs", "choice"): ("1", "2", "3", "4", "5"),
            (483, "rhs", "choice"): ("1", "2"),
        }
        for (number, path, operation), outcomes in sites.items():
            for outcome in outcomes:
                audit.hits[number, path, operation, outcome] = set(witnesses)
        check(audit, cases)
        witness = next(f"aggregate:{i}:valid" for i, case in enumerate(cases, 1)
                       if case.source == "RETURN MAX(ALL 2) AS v")
        audit.hits[482, "rhs", "choice", "3"].remove(witness)
        with self.assertRaisesRegex(ValueError, "same-input XML/C witness"):
            check(audit, cases)

    def test_leftmost_replay(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        derives = indexer["derives"]
        replay = indexer["replay_derivation"]
        node = indexer["Derivation"]
        first, last = ("token", "A"), ("token", "B")
        rules = {"GQL-program": [("prefix", "suffix")],
                 "prefix": [(), ("prefix", first)],
                 "suffix": [(last,)]}
        for source, expected in (("B", True), ("A A B", True), ("A B A", False), ("A", False)):
            with self.subTest(source=source):
                self.assertEqual(derives(rules, source), expected)
        prefix = node("prefix", (), ())
        suffix = node("suffix", (last,), ())
        heading = ("prefix", "suffix")
        correct = node("GQL-program", heading, (prefix, suffix))
        self.assertEqual(list(replay(rules, "GQL-program", correct)), [last])
        for altered in (node("GQL-program", heading, (suffix, prefix)),
                        node("GQL-program", heading, (prefix,)),
                        node("GQL-program", heading, (prefix, suffix, suffix)),
                        node("GQL-program", ("extra",), (prefix, suffix))):
            with self.subTest(derivation=altered), self.assertRaises(ValueError):
                list(replay(rules, "GQL-program", altered))

    def test_pattern_tree_preserves_label_precedence(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        token = lambda text: ("token", text)
        rules = {
            "GQL-program": [("path pattern expression",)],
            "path pattern expression": [("node pattern",)],
            "node pattern": [(token("("), "element pattern filler", token(")"))],
            "element pattern filler": [("element variable declaration", "is label expression")],
            "element variable declaration": [("element variable",)],
            "element variable": [(token("id"),)],
            "is label expression": [(token(":"), "label expression")],
            "label expression": [("label term",), ("label disjunction",)],
            "label disjunction": [("label expression", token("|"), "label term")],
            "label term": [("label factor",), ("label conjunction",)],
            "label conjunction": [("label term", token("&"), "label factor")],
            "label factor": [("label primary",)],
            "label primary": [("label name",)],
            "label name": [(token("id"),)],
        }
        source = "(a:P|B&C)"
        tokens = [token(word if word in "():|&" else "id")
                  for word in ("(", "a", ":", "P", "|", "B", "&", "C", ")")]
        tree = indexer["token_derivation"](rules, "GQL-program", tokens)
        shape, _ = indexer["pattern_shape"](tree, source)
        self.assertEqual(shape, "N(a,|[P,&[B,C]],_)")

    def test_site_ast_witness_requires_matching_runtime_case(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        write = indexer["write_required_site_report"]
        namespace = write.__globals__
        previous = namespace["production_site_rows"]
        namespace["production_site_rows"] = lambda audit: iter([
            (195, "rhs/1", "reference", "expanded", "expanded",
             "pattern:1:valid", "pattern:2:valid", "sampled"),
            (195, "rhs/2", "reference", "expanded", "expanded",
             "pattern:2:valid", "pattern:2:valid", "sampled"),
        ])
        try:
            with tempfile.TemporaryDirectory(prefix="pggql-pattern-sites-") as directory:
                path = Path(directory) / "sites.csv"
                for verified in (False, True):
                    write(path, SimpleNamespace(definitions={"path": (195, None)},
                                                token_witnesses={195: {"pattern:2:valid"}}), verified)
                    with path.open() as stream:
                        rows = list(csv.DictReader(stream))
                    self.assertEqual(rows[0]["site_c_ast_witnesses"], "")
                    self.assertEqual(rows[1]["site_c_ast_witnesses"],
                                     "pattern:2:valid" if verified else "")
                    self.assertEqual(rows[0]["site_token_witnesses"], "")
                    self.assertEqual(rows[1]["site_token_witnesses"],
                                     "pattern:2:valid" if verified else "")
        finally:
            namespace["production_site_rows"] = previous

    def test_immediate_children(self):
        indexer = runpy.run_path(str(iso.DATA / "index.py"))
        arities = indexer["immediate_arities"]
        for body, expected in [
                ("<kw/>", {0}),
                ("<kw/><group><BNF/></group>", {1}),
                ("<alt><BNF/></alt><alt><kw/><BNF/></alt>", {1}),
                ("<opt><BNF/></opt>", {0, 1}),
                ("<opt><BNF/><BNF/></opt>", {0, 2}),
                ("<BNF/><repeat/>", {1, 2}),
                ("<opt><BNF/></opt><repeat/>", {0, 1, 2}),
                ("<alt><BNF/></alt><alt><seeTheRules/></alt>", None)]:
            self.assertEqual(arities(ET.fromstring("<rhs>" + body + "</rhs>")), expected, body)
        with self.assertRaises(ValueError):
            arities(ET.fromstring("<rhs><repeat/></rhs>"))
        rules = iso.index()
        iso.evidence(rules)
        inventory = list(iso.site_candidates(rules))
        self.assertEqual(len(inventory), 814)
        self.assertEqual(Counter(r[3] for r in inventory), dict(unary=330, opaque=23, other=461))
        self.assertEqual(Counter(r[3] for r in inventory if r[1] == "required"),
                         dict(unary=124, opaque=18, other=185))
        for key in ("18.9:BNF387", "18.9:BNF395", "18.9:BNF397", "18.9:BNF398",
                    "18.9:BNF400", "21.3:BNF768", "21.3:BNF770"):
            self.assertEqual(rules[key].scope, "excluded", key)
        for key in ("18.9:SR3", "18.9:SR60", "18.9:SR61", "18.9:SR63", "18.9:SR64",
                    "18.9:GR11", "18.9:GR13"):
            self.assertEqual(rules[key].scope, "required", key)
            self.assertIn("query_graph_ddl/open_identity", rules[key].tests.split())
        for key, _, counts, _ in inventory:
            if key in ("17.1:BNF295", "18.9:BNF413"):
                self.assertEqual(counts, "2")

    def test_site_probe_links(self):
        rules = iso.index()
        iso.evidence(rules)
        declarations = iso.site_overrides(rules)
        probes = list(iso.site_probes(rules, declarations))
        self.assertEqual(len(probes), 124)
        self.assertFalse(any(hit for _, _, hit in probes))
        self.assertEqual(len({probe.partition("=")[0] for _, probe, _ in probes}), 91)
        row = dict(source="14.1:SR2", part="-", path="96", block="output_sites")
        for bad in ([], [row, row], [dict(row, part="a")], [dict(row, path="101")],
                    [dict(row, block="return_rows")], [dict(row, block="table_rows")],
                    [dict(row, source="20.9:SR6", path="479/480/443",
                          block="query_minimum/aggregate_inheritance")],
                    [dict(row, block="query_binding_tables/output_sites")],
                    [dict(row, block="query_minimum/../output_sites")]):
            with self.subTest(rows=bad), self.assertRaises(ValueError):
                list(iso.site_probes(rules, declarations, bad))
        before = {k: r.verdict for k, r in rules.items()}
        passed = {t if t.startswith("tap/") else t.partition("/")[0]
                  for r in rules.values() for t in r.tests.split()}
        iso.evaluate(rules, passed, True)
        sites = {s["key"]: s for s in iso.site_review(rules)}
        self.assertEqual({key for key, r in sites.items() if r["runtime"] == "sampled"},
                         {"6:BNF1", "9.1:BNF32", "9.2:BNF34", "9.2:BNF38", "12.1:BNF54",
                          "14.1:BNF96", "14.2:BNF97", "14.3:BNF101", "14.3:BNF109",
                          "14.4:BNF111", "14.9:BNF126", "14.10:BNF127", "14.11:BNF128",
                          "16.17:BNF281", "16.17:BNF283", "19.1:BNF417", "20.1:BNF443",
                          "16.16:BNF280", "14.11:BNF131", "16.3:BNF152", "20.3:BNF459",
                          "20.4:BNF460", "20.7:BNF465", "20.9:BNF479", "20.11:BNF488",
                          "20.12:BNF490", "20.20:BNF515", "20.20:BNF522", "20.21:BNF523",
                          "20.21:BNF524", "20.21:BNF525", "20.22:BNF528", "20.23:BNF554",
                          "20.24:BNF560", "20.24:BNF561", "20.24:BNF563", "20.24:BNF569",
                          "21.2:BNF631", "21.2:BNF632", "21.2:BNF665", "21.2:BNF677",
                          "21.2:BNF701"})
        for ref, number, block in (("20.7:SR5/-", 465, "case"), ("20.11:SR3/b", 488, "property"),
                                   ("21.2:SR18/-", 665, "literal"), ("21.2:SR19/-", 677, "literal"),
                                   ("21.2:SR21/-", 631, "literal"), ("21.2:SR53/-", 632, "literal")):
            key = f"{ref.partition(':')[0]}:BNF{number}"
            self.assertEqual(set(sites[key]["probes"].split()),
                             {f"{ref}@{number}=query_minimum/{test}"
                              for test in ("result_sites", block + "_inheritance")})
        self.assertEqual(set(sites["20.9:BNF479"]["probes"].split()),
                         {f"20.9:{part}@479=query_minimum/{block}"
                          for part in ("SR7/b", "SR8/c", "SR8/d")
                          for block in ("result_sites", "aggregate_inheritance")})
        self.assertEqual(set(sites["9.1:BNF32"]["probes"].split()),
                         {"9.1:SR2/-@32=query_binding_tables/working_types",
                          "14.3:SR3/-@101/107/32=query_minimum/linear_sites",
                          "14.3:SR4/-@101/107/32=query_minimum/linear_sites"})
        self.assertIn("16.17:SR5/e@281/282/283=query_binding_tables/page_bindings",
                      sites["16.17:BNF283"]["probes"])
        for site, paths in {
            "6:BNF1": ("6:SR9/-@1", "6:SR10/-@1"),
            "9.2:BNF34": ("9.2:SR13/-@34",),
            "9.2:BNF38": ("9.2:SR10/b@34/37/38", "9.2:SR11/-@34/37/38"),
            "12.1:BNF54": ("12.1:SR2/-@54", "12.1:SR3/-@54", "12.1:SR4/-@54"),
        }.items():
            self.assertEqual(set(sites[site]["probes"].split()),
                             {f"{path}=query_binding_tables/working_types" for path in paths})
        self.assertEqual(set(sites["14.11:BNF131"]["probes"].split()),
                         {f"14.11:SR10/b.{part}@128/129/130/131=query_binding_tables/return_rows"
                          for part in ("i", "ii")})
        self.assertEqual(set(sites["16.16:BNF280"]["probes"].split()),
                         {f"14.9:SR{n}/-@126/280=query_binding_tables/{block}"
                          for n in (4, 5) for block in ("working_types", "return_rows", "page_bindings")} |
                         {"16.16:SR3/-@280=query_binding_tables/page_bindings"})
        self.assertEqual(sites["16.17:BNF281"]["probes"],
                         "16.17:SR7/-@281=query_binding_tables/page_bindings")
        self.assertIn("14.2:SR9/-@97/100/101=query_minimum/child_sites", sites["14.3:BNF101"]["probes"])
        self.assertIn("14.3:SR4/-@101/107/127=query_minimum/linear_sites", sites["14.10:BNF127"]["probes"])
        elements = [f"152/156/162/163/191/194/196/199/200/{step}/202/206"
                    for step in ("201", "211/212/213", "211/212/215", "211/212/219")]
        for key, paths in {
            "19.1:BNF417": ["152/156/166/417", *(f"{e}/207/417" for e in elements)],
            "20.1:BNF443": [f"{e}/208/209/210/443" for e in elements],
        }.items():
            self.assertEqual(set(sites[key]["probes"].split()),
                             {f"16.3:SR25/{part}@{path}=query_minimum/pattern_sites"
                              for part in ("a", "b") for path in paths})
        self.assertEqual(sites["16.17:BNF283"]["runtime"], "sampled")
        self.assertIn("14.1:SR2/-@96=query_binding_tables/output_sites", sites["14.1:BNF96"]["probes"])
        self.assertEqual(rules["16.17:SR5"].result, "partial")
        self.assertEqual(before, {k: r.verdict for k, r in rules.items()})
        iso.evaluate(rules, None, False)
        self.assertTrue(all(s["runtime"] == "unverified" for s in iso.site_review(rules)))

    def test_site_routes(self):
        grammar = ET.fromstring('<grammar><rule name="a"><rhs><BNF name="c"/></rhs></rule>'
                                '<rule name="b"><rhs><BNF name="c"/><BNF name="c"/></rhs></rule>'
                                '<rule name="c"><rhs><kw/></rhs></rule></grammar>')
        required = {"1": "unary", "2": "other", "3": "other"}
        declaration = dict(kind="case", slots="it", source="test", path="2/3")
        hits = [("3", "input", "1/3=probe", True), ("1", "output", "1/3=probe", False)]
        self.assertEqual(list(iso.site_routes(grammar, required, [declaration], hits)), [
            ("1", "3", "input", 1, "sampled", "", "probe"),
            ("1", "3", "output", 1, "unverified", "", "probe"),
            ("2", "3", "input", 2, "override", "test", "")])
        self.assertEqual(iso.site_position_counts(iso.site_routes(grammar, required, [declaration], hits)),
                         {"input": {"sampled": 1, "repeated": 2}, "output": {"unverified": 1}})
        repeated = [("3", "input", "2/3=probe", True)]
        self.assertEqual(iso.site_position_counts(iso.site_routes(grammar, required, [], repeated)),
                         {"input": {"review": 1, "repeated": 2}, "output": {"review": 1}})
        self.assertEqual(len(list(iso.site_routes(grammar, {"2": "other", "3": "other"}, [], []))), 1)
        for path in ["1/2", "2/3"]:
            with self.assertRaises(ValueError):
                list(iso.site_routes(grammar, required, [declaration], [("3", "input", path+"=probe", True)]))
        with self.assertRaises(ValueError):
            list(iso.site_routes(grammar, required, [dict(declaration, path="1/2/3")], []))

    def test_site_defaults(self):
        rules = iso.index()
        iso.evidence(rules)
        declarations = iso.site_overrides(rules)
        defaults = list(iso.site_defaults(rules, declarations))
        self.assertEqual(len(defaults), 150)
        for block, edges in (("sort_inheritance", {"280/281", "281/282", "281/788", "282/284", "283/451"}),
                             ("return_inheritance", {"129/483", "129/786", "130/788", "131/132", "132/706",
                                                     "706/709", "706/711", "711/634", "711/635"})):
            self.assertEqual({(target, direction, link.partition("=")[0])
                              for target, direction, link, _ in defaults
                              if link.endswith("=query_minimum/" + block)},
                             {(edge.split("/")[1], "input", edge) for edge in edges})
        pairs = {(443, 444), (444, 523), (444, 552), (444, 445), (445, 448),
                 (445, 449), (448, 452), (449, 452), (452, 454), (454, 490)}
        self.assertEqual({(target, direction, link.partition("=")[0])
                          for target, direction, link, _ in defaults
                          if link.endswith("=query_minimum/common_value_sites")},
                         {(str(target), direction, f"{a}/{b}") for a, b in pairs
                          for target, direction in ((b, "input"), (a, "output"))})
        # Only the unary wrappers inherit the aggregate result. The general
        # set function and its argument still inherit both incoming sites.
        self.assertEqual({(target, direction, link.partition("=")[0])
                          for target, direction, link, _ in defaults
                          if link.endswith("=query_minimum/aggregate_inheritance")},
                         {("455", "input", "454/455"), ("454", "output", "454/455"),
                          ("479", "input", "455/479"), ("455", "output", "455/479"),
                          ("480", "input", "479/480"), ("443", "input", "480/443")})
        # Only count effective searched syntax (§5.3.2.6). Do not give
        # the abbreviation or simple CASE its own inherited declaration.
        for block, unary, incoming in (
                ("case", {(455, 463), (463, 465), (470, 474), (474, 475), (475, 443)},
                 {(465, 467), (467, 469), (467, 470), (469, 417), (469, 474)}),
                ("literal", {(455, 457), (457, 629), (629, 630), (629, 664),
                             (630, 631), (630, 632), (664, 665), (664, 677)}, set()),
                ("property", {(455, 488), (489, 448), (489, 449)}, {(488, 489)})):
            with self.subTest(block=block):
                actual = {(target, direction, link.partition("=")[0])
                          for target, direction, link, _ in defaults
                          if link.endswith(f"=query_minimum/{block}_inheritance")}
                self.assertEqual(actual,
                                 {(str(b), "input", f"{a}/{b}") for a, b in unary | incoming} |
                                 {(str(a), "output", f"{a}/{b}") for a, b in unary})
        unary = {(552, 553), (553, 554), (553, 555), (555, 452), (555, 559), (559, 561)}
        inputs = unary | {(554, 553), (554, 555), (561, 553)}
        self.assertEqual({(target, direction, link.partition("=")[0])
                          for target, direction, link, _ in defaults
                          if link.endswith("=query_minimum/string_sites")},
                         {(str(b), "input", f"{a}/{b}") for a, b in inputs} |
                         {(str(a), "output", f"{a}/{b}") for a, b in unary})
        self.assertEqual({(target, direction, link.partition("=")[0])
                          for target, direction, link, _ in defaults
                          if link.endswith("=query_minimum/slice_context")},
                         {("560", "input", "559/560"), ("559", "output", "559/560"),
                          ("553", "input", "560/553"), ("571", "input", "560/571"),
                          ("523", "input", "571/523"), ("571", "output", "571/523")})
        numeric = {(526, 452), (526, 527), (527, 528)}
        inputs = numeric | {(523, 523), (523, 524), (524, 524), (524, 525),
                            (525, 526), (528, 531), (531, 553)}
        self.assertEqual({(target, direction, link.partition("=")[0])
                          for target, direction, link, _ in defaults
                          if link.endswith("=query_minimum/numeric_sites")},
                         {(str(b), "input", f"{a}/{b}") for a, b in inputs} |
                         {(str(a), "output", f"{a}/{b}") for a, b in numeric})
        self.assertFalse(any(hit for _, _, _, hit in defaults))
        row = dict(outer="100", inner="101", direction="output", absent="-",
                   block="query_minimum/inherited_sites", review="primary")
        for bad in ([], [row, row], [dict(row, outer="97")], [dict(row, inner="0")],
                    [dict(row, outer="127", inner="126", direction="input")],
                    [dict(row, outer="101", inner="107")], [dict(row, direction="input")],
                    [dict(row, block="query_minimum/child_sites", review="")],
                    [dict(row, absent="ot or")], [dict(row, absent="result")], [dict(row, absent="or or")],
                    [dict(row, absent="ir")], [dict(row, outer="96", inner="97", direction="input", absent="ot")],
                    [dict(row, direction="inputs")], [dict(row, block="query_minimum/aggregate_contexts")]):
            with self.subTest(rows=bad), self.assertRaises(ValueError):
                list(iso.site_defaults(rules, declarations, bad))
        passed = {t if t.startswith("tap/") else t.partition("/")[0]
                  for r in rules.values() for t in r.tests.split()}
        iso.evaluate(rules, passed, True)
        sites = {s["key"]: s for s in iso.site_review(rules)}
        self.assertEqual({k for k, r in sites.items() if r["inheritance_runtime"] == "sampled"},
                         {"16.17:BNF281", "16.17:BNF282", "16.17:BNF284",
                          "14.11:BNF132", "21.3:BNF706", "21.3:BNF709", "21.3:BNF711",
                          "21.2:BNF634", "21.2:BNF635",
                          "20.9:BNF483", "21.4:BNF786", "21.4:BNF788",
                          "9.1:BNF28", "9.1:BNF29", "9.1:BNF33", "14.4:BNF112", "14.4:BNF113",
                          "16.3:BNF152", "16.4:BNF156",
                          "9.2:BNF38", "12.1:BNF54", "14.1:BNF96", "14.3:BNF107", "14.3:BNF108",
                          "14.2:BNF97", "14.2:BNF100", "14.3:BNF109", "14.3:BNF110",
                          "14.4:BNF111", "14.9:BNF126", "14.11:BNF129", "14.11:BNF130",
                          "19.1:BNF417", "19.2:BNF418", "19.5:BNF424", "20.20:BNF520",
                          "20.1:BNF451", "20.1:BNF443", "20.20:BNF515",
                          "20.1:BNF444", "20.1:BNF445", "20.1:BNF448", "20.1:BNF449",
                          "20.2:BNF452", "20.2:BNF454", "20.2:BNF455",
                          "20.3:BNF457", "20.7:BNF463", "20.7:BNF465", "20.7:BNF467",
                          "20.7:BNF469", "20.7:BNF470", "20.7:BNF474", "20.7:BNF475",
                          "20.11:BNF488", "20.11:BNF489", "21.2:BNF629", "21.2:BNF630",
                          "21.2:BNF631", "21.2:BNF632", "21.2:BNF664", "21.2:BNF665", "21.2:BNF677",
                          "20.9:BNF479", "20.9:BNF480", "20.12:BNF490",
                          "20.21:BNF523", "20.21:BNF524", "20.21:BNF525", "20.21:BNF526",
                          "20.22:BNF527", "20.22:BNF528", "20.22:BNF531",
                          "20.23:BNF552", "20.23:BNF553", "20.23:BNF554",
                          "20.23:BNF555", "20.24:BNF559", "20.24:BNF560", "20.24:BNF561",
                          "20.24:BNF571"})
        self.assertEqual(set(sites["9.1:BNF28"]["inherited_outputs"].split()),
                         {"28/29=query_minimum/statement_sites", "28/33=query_minimum/statement_sites"})
        for slot in ("inherited_inputs", "inherited_outputs"):
            self.assertIn("query_minimum/simple_match_sites", sites["14.4:BNF112"][slot])
        self.assertIn("32/33=query_minimum/nested_optional_sites", sites["9.1:BNF33"]["inherited_inputs"])
        self.assertEqual(sites["14.4:BNF113"]["inherited_inputs"], "111/113=query_minimum/nested_optional_sites")
        self.assertEqual(sites["14.4:BNF113"]["inherited_outputs"], "")
        self.assertIn("283/451=query_minimum/sort_inheritance", sites["20.1:BNF451"]["inherited_inputs"])
        primary = sites["14.2:BNF100"]
        self.assertEqual(primary["inherited_inputs"], "97/100=query_minimum/inherited_sites")
        self.assertEqual(primary["inherited_outputs"], "100/101=query_minimum/inherited_sites")
        self.assertEqual(primary["runtime"], "unverified")
        self.assertEqual(len(sites["14.3:BNF110"]["inherited_outputs"].split()), 2)
        self.assertEqual(sites["19.2:BNF418"]["inherited_outputs"],
                         "418/424=query_minimum/predicate_inheritance")
        rules["4.8.1:D10"].observed = False
        sites = {s["key"]: s for s in iso.site_review(rules)}
        self.assertEqual(sites["19.2:BNF418"]["inheritance_runtime"], "unverified")
        self.assertEqual(sites["19.1:BNF417"]["inheritance_runtime"], "sampled")
        self.assertEqual(sites["20.2:BNF455"]["inheritance_runtime"], "sampled")
        rules["4.8.1:D10"].observed = True
        for n in (6, 8, 9):
            rules[f"4.8.1:D{n}"].observed = False
            checks = {r["key"]: r for r in iso.site_review(rules)}
            self.assertEqual(checks["20.1:BNF443"]["inheritance_runtime"], "unverified")
            self.assertEqual(checks["20.2:BNF455"]["inheritance_runtime"], "unverified")
            for key in ("20.7:BNF463", "20.7:BNF475", "21.2:BNF664", "20.11:BNF489"):
                self.assertEqual(checks[key]["inheritance_runtime"], "unverified")
            for key in ("20.7:BNF465", "20.11:BNF488", "21.2:BNF665"):
                self.assertEqual(checks[key]["inheritance_runtime"], "sampled")
            self.assertEqual(checks["20.9:BNF479"]["inheritance_runtime"], "sampled")
            self.assertEqual(checks["14.2:BNF100"]["inheritance_runtime"],
                             "unverified" if n == 9 else "sampled")
            rules[f"4.8.1:D{n}"].observed = True
        rules["4.8.1:D7"].observed = False
        sites = {s["key"]: s for s in iso.site_review(rules)}
        self.assertEqual(sites["14.2:BNF100"]["inheritance_runtime"], "unverified")
        self.assertEqual(sites["14.2:BNF97"]["inheritance_runtime"], "sampled")

    def test_site_review(self):
        rules = iso.index()
        iso.evidence(rules)
        targets = {r["key"]: r for r in iso.site_review(rules)}
        self.assertEqual(list(targets), [key for key, scope, _, _ in iso.site_candidates(rules)
                                         if scope == "required"])
        self.assertEqual(len(targets), 327)
        self.assertTrue(all(r["runtime"] == "unverified" and r["next_check"] for r in targets.values()))
        self.assertEqual(Counter(r["output_review"] for r in targets.values()),
                         {"mapped-paths": 36, "unknown-arity": 18, "review-unary": 113, "non-unary": 160})
        self.assertEqual(sum(bool(r["ir"] or r["it"]) for r in targets.values()), 13)
        # A result alone blocks the output default, even for a unary production.
        linear = targets["14.3:BNF101"]
        self.assertEqual((linear["structure"], linear["or"], linear["ot"], linear["output_review"]),
                         ("unary", "", "", "mapped-paths"))
        self.assertEqual(linear["result"], "set:14.3:SR6/-@101")
        self.assertTrue(all(targets["14.1:BNF96"][s] for s in iso.SITE_OUTPUT))
        self.assertEqual(targets["14.9:BNF126"]["ot"], "")
        # Same symbol, different occurrences. Do not synthesize a combined mask.
        self.assertIn("case:14.3:SR5/b@101/107/108/109", targets["14.3:BNF109"]["it"])
        self.assertIn("case:14.10:SR4/c.ii@127", targets["14.10:BNF127"]["result"])
        self.assertNotIn("c.ii@", targets["14.10:BNF127"]["ot"])
        self.assertEqual(len(targets["19.1:BNF417"]["ir"].split()), 5)
        self.assertEqual(len(targets["20.1:BNF443"]["it"].split()), 4)
        # SR6 reads the operand declaration without setting any slot.
        argument = targets["20.1:BNF443"]
        self.assertIn("derive:20.9:SR6/-@479/480/443", argument["related"].split())
        self.assertEqual(argument["result"], "")
        self.assertIn("query_minimum/aggregate_inheritance", rules["20.9:SR6"].tests.split())
        self.assertIn("rewrite:19.4:SR2", targets["19.4:BNF423"]["related"])
        ref = targets["20.1:BNF448"]
        self.assertEqual(ref["output_review"], "review-unary")
        self.assertEqual(ref["result"], "")
        self.assertIn("require:20.1:SR4", ref["related"])

    def test_site_override_validation(self):
        rules = iso.index()
        iso.evidence(rules)
        rows = iso.site_overrides(rules)
        self.assertEqual(Counter(row["kind"] for row in rows),
                         dict(set=51, case=40, require=7, rewrite=10, derive=4))
        for change in (dict(source="6:SR999"), dict(source="6:BNF1"), dict(path="3"),
                       dict(path="1/3/2"), dict(path="32"), dict(slots="ir ir"),
                       dict(slots="it or"), dict(slots="-"), dict(applies=""),
                       dict(next_check=""), dict(kind="rewrite"), dict(kind="pass")):
            with self.subTest(change=change), self.assertRaises(ValueError):
                iso.site_overrides(rules, [dict(rows[0], **change)])
        with self.assertRaises(ValueError):
            iso.site_overrides(rules, [rows[0], rows[0]])
        with self.assertRaises(ValueError):
            iso.site_overrides(rules, [])
        # Same-clause ordinals alone do not imply an immediate-child edge.
        check = runpy.run_path(str(iso.ROOT / "formal/check_sites.py"))["annotation_guards"]
        grammar = ET.fromstring('<g><d name="a"><rhs><BNF name="b"/></rhs></d>'
                                '<d name="b"><rhs><kw/></rhs></d></g>')
        self.assertEqual(len(list(check(grammar, [dict(rows[0], path="1/2")]))), 1)
        with self.assertRaises(ValueError):
            list(check(grammar, [dict(rows[0], path="1/1")]))

    def test_index(self):
        rules = iso.index()
        counts = Counter(re.split(r"\d", key.split(":")[1])[0] for key in rules)
        for kind, total in dict(SR=1021, GR=457, CR=276, ICR=2, BNF=814, L=56, TEXT=133, P=20).items():
            self.assertEqual(counts[kind], total, kind)
        self.assertEqual(sum(key.startswith("23.1:") for key in rules), 82)
        self.assertEqual(sum(key.startswith("24.2:") for key in rules), 12)
        self.assertEqual({r.key for r in rules.values() if r.scope == "relaxed"},
                         {"12.4:CR1", "12.4:CR3", "12.5:CR1"})
        self.assertEqual(rules["14.10:CR2"].feature, "GQ16")
        self.assertEqual(rules["14.10:CR2-C1"].feature, "GQ27")
        self.assertNotIn("14.7:SR7", rules)
        self.assertNotIn("14.12:CR3", rules)
        self.assertEqual(rules["14.12:SR12"].edition, "Cor.1")
        self.assertEqual(rules["21.2:CR11.1"].feature, "GV35")
        self.assertEqual({r.key for r in rules.values() if ":CR" in r.key and not r.feature},
                         {"14.11:CR1", "16.3:CR1", "16.7:CR1", "18.9:CR1", "18.9:CR51"})

    def test_inventory_never_grants_pass(self):
        rules = iso.index()
        iso.evidence(rules)
        self.assertFalse([k for k, r in rules.items()
                          if not r.reason and not r.feature and not k.endswith(":TEXT")
                          and not k.startswith("23.1:")])
        self.assertEqual(iso.evaluate(rules, None, False)["confirmed"], 0)
        self.assertIsNone(iso.evaluate(rules, None, False)["conformance_percent"])
        with self.assertRaises(ValueError):
            iso.evaluate(rules, {"query_minimum"}, False)

    def test_minimum_claim_dependencies(self):
        rules = iso.index()
        iso.evidence(rules)
        passed = {t if t.startswith("tap/") else t.partition("/")[0]
                  for r in rules.values() for t in r.tests.split()}
        iso.evaluate(rules, passed, True)
        for key, child, case in (
            ("24.2:1", "12.4:SR1", "query_graph_ddl/catalog_default_acl"),
            ("24.2:3.all", "24.2:3.integer", "query_type_propagation/property_profile"),
        ):
            self.assertEqual(rules[key].result, "pass")
            self.assertIn(case, rules[key].tests.split())
            self.assertEqual(rules[child].scope, "required")
            rules[child].verdict = "partial"
            iso.evaluate(rules, passed, True)
            self.assertEqual(rules[key].result, "partial")

    def test_whole_claims_need_independent_review_and_prerequisites(self):
        claims = ("24.2:model", "24.2:semantics")
        rules = {key: iso.Rule(key, scope="required", tests="sample", verdict="pass")
                 for key in (*claims, "4.3.1:D1", "4.10.2.4:D3", "24.2:1")}
        rules["4.3.1:D1"].verdict = "partial"
        summary = iso.evaluate(rules, {"sample"}, True)
        for key in claims:
            self.assertEqual(rules[key].result, "partial")
        self.assertEqual(summary["prerequisites"][claims[0]], {"partial": 1})
        self.assertEqual(summary["prerequisites"][claims[1]], {"pass": 1, "partial": 1})
        rules["4.3.1:D1"].verdict = "pass"
        rules["4.10.2.4:D3"].verdict = "partial"
        iso.evaluate(rules, {"sample"}, True)
        self.assertEqual(rules[claims[0]].result, "pass")
        self.assertEqual(rules[claims[1]].result, "partial")
        rules["4.10.2.4:D3"].verdict = "pass"
        for key in claims:
            rules[key].tests = rules[key].verdict = ""
        iso.evaluate(rules, {"sample"}, True)
        for key in claims:
            self.assertEqual(rules[key].result, "unverified")

    def test_minimum_samples_do_not_certify_the_whole_profile(self):
        rules = iso.index()
        iso.evidence(rules)
        samples = {
            "24.2:model": ("open_model_probe", "path_orientations", "mixed_graph_model"),
            "24.2:semantics": (
                "syntax_semantics_probe", "path_orientations", "scalar_comparison_matrix",
                "fixed_match_natural_join", "mixed_graph_model",
                "pattern_record_headings", "parameter_domain_bindings", "parameter_null_nested",
            ),
        }
        passed = {t if t.startswith("tap/") else t.partition("/")[0]
                  for r in rules.values() for t in r.tests.split()}
        for inputs in (None, passed):
            summary = iso.evaluate(rules, inputs, True)
            for key, blocks in samples.items():
                expected = {f"query_minimum/{block}" for block in blocks}
                if key == "24.2:model":
                    expected.add("query_semantics/anonymous_patterns")
                self.assertEqual(set(rules[key].tests.split()), expected)
                self.assertEqual(rules[key].observed, inputs is not None)
                self.assertEqual(rules[key].result, "partial")
                self.assertGreater(summary["prerequisites"][key]["partial"], 0)
            self.assertIsNone(summary["conformance_percent"])

    def test_profile_evidence(self):
        rules = iso.index()
        iso.evidence(rules)
        for key in ("4.16.5.1:D9", "20.21:SR2"):
            self.assertIn("query_minimum/reference_signed_scale_limits", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for probe, keys in (
            ("computed_choice_sites", ("4.16.5.1:D9", "4.16.5.2:D19", "20.7:GR2", "20.9:SR8")),
            ("fractional_sites", ("4.16.5.1:D9", "4.16.5.2:D19", "20.7:GR2", "20.9:SR8", "20.9:GR3", "20.21:GR5")),
            ("integer_choice_sites", ("4.16.5.1:D9", "4.16.5.2:D19", "20.7:GR2", "20.9:SR8", "20.21:SR2")),
            ("wide_choice_aggregates", ("4.16.5.2:D19", "20.7:GR2", "20.9:GR3", "20.21:GR5")),
            ("wide_unit_null_tests", ("4.16.5.2:D19", "19.5:GR1", "19.5:GR2", "19.5:GR3",
                                      "20.9:SR8", "20.9:GR3", "20.9:GR5", "20.9:GR7", "20.21:GR5")),
            ("wide_unit_boolean", ("19.5:GR1", "19.5:GR2", "19.5:GR3", "20.9:GR3",
                                   "20.9:GR5", "20.9:GR7", "20.20:GR1", "20.20:GR2", "20.20:GR3", "20.21:GR5")),
            ("wide_open_product", ("4.14.4.3:L1.6", "19.5:GR1", "19.5:GR2", "19.5:GR3",
                                  "20.21:GR1", "20.21:GR5", "20.21:GR6")),
            ("wide_open_peers", ("4.14.4.3:L1.6", "19.3:GR3", "19.5:GR1", "19.5:GR2",
                                "19.5:GR3", "20.21:GR1", "20.21:GR5", "20.21:GR6")),
            ("wide_open_depth", ("4.14.4.3:L1.6", "19.3:GR3", "19.5:GR1", "19.5:GR2",
                                "19.5:GR3", "20.21:GR1", "20.21:GR4", "20.21:GR5", "20.21:GR6")),
            ("nested_reference_peers", ("4.16.5.1:D9", "19.3:SR2", "20.7:SR1", "20.7:SR5",
                                       "20.9:SR8", "20.21:SR1", "20.21:SR2", "21.2:SR67", "22.13:SR2")),
            ("reference_scale_transitions", ("4.16.5.1:D9", "19.3:SR2", "20.7:SR1", "20.7:SR5",
                                            "20.9:SR8", "20.21:SR1", "20.21:SR2", "21.2:SR67", "22.13:SR2")),
            ("signed_reference_peers", ("19.3:SR2", "20.7:SR1", "20.7:SR2", "20.7:SR5",
                                       "20.21:SR2", "21.2:SR67", "22.13:SR2")),
            ("signed_choice_peers", ("19.3:SR2", "20.7:SR1", "20.7:SR2", "20.21:SR2",
                                    "20.21:SR3", "21.2:SR67", "22.13:SR2")),
            ("wide_open_choices", ("4.14.4.3:L1.6", "19.3:GR3", "20.7:SR1", "20.7:SR2",
                                  "20.7:GR2", "20.21:GR5")),
            ("wide_choice_boundaries", ("4.14.4.3:L1.6", "19.3:GR3", "20.7:SR1", "20.7:SR2",
                                       "20.7:GR2", "20.21:GR5", "22.19:SR4")),
            ("wide_open_aggregates", ("4.14.4.3:L1.6", "20.9:SR6", "20.9:SR8", "20.9:GR3",
                                     "20.9:GR5", "20.9:GR7", "20.21:GR5", "20.21:GR6")),
            ("wide_unit_consumers", ("19.3:GR3", "20.7:SR2", "20.9:SR6", "20.9:SR8",
                                    "20.9:GR3", "20.9:GR5", "20.9:GR7", "20.21:GR5", "20.21:GR6")),
            ("wide_exists_projection", ("4.16.5.2:D19", "19.4:GR1", "20.9:GR3", "20.21:GR5")),
            ("wide_reference_bound", ("4.16.5.1:D9", "20.21:SR2")),
        ):
            for key in keys:
                self.assertIn("query_minimum/" + probe, rules[key].tests.split(), key)
        for key in ("4.16.5.1:D8", "4.16.5.1:D9", "20.9:SR6", "20.9:SR8", "20.11:SR3", "20.21:SR2"):
            self.assertIn("query_minimum/reference_integer_casts", rules[key].tests.split(), key)
        for key in ("4.16.5.1:D9", "19.3:SR2", "19.3:GR2", "20.9:SR6", "20.9:SR8", "20.11:SR3",
                    "20.21:SR1", "20.21:SR2", "21.2:SR67", "22.13:SR2"):
            self.assertIn("query_minimum/reference_peer_context", rules[key].tests.split(), key)
            verdict = "pass" if key in ("19.3:GR2", "20.11:SR3") else "partial"
            self.assertEqual(rules[key].verdict, verdict, key)
        for key in ("20.8:SR6", "20.22:SR4"):
            self.assertEqual(rules[key].scope, "excluded", key)
        for case, keys in (
            ("simple_extremum_peers", (
                "19.3:SR2", "19.3:GR2", "20.7:SR2", "20.9:SR6",
                "20.9:SR8", "20.21:SR2", "21.2:SR67", "22.13:SR2")),
            ("case_extremum_parameters", (
                "19.3:SR2", "19.3:GR2", "20.4:SR3", "20.7:SR2",
                "20.9:SR6", "20.9:SR8", "20.21:SR2", "21.2:SR67",
                "22.1:SR5", "22.13:SR2")),
            ("case_extremum_signs", (
                "20.7:SR2", "20.21:SR2", "21.2:SR67", "23.1:42000")),
            ("reference_implicit_peers", (
                "19.3:SR2", "19.3:GR2", "20.7:SR1", "20.7:SR2",
                "20.7:SR5", "20.21:SR2", "21.2:SR67", "22.13:SR2")),
            ("extremum_numeric_peers", (
                "19.3:SR2", "19.3:GR2", "20.4:SR3", "20.9:SR6",
                "20.9:SR8", "20.21:SR2", "21.2:SR67", "22.1:SR5",
                "22.13:SR2")),
            ("extremum_saved_peers", (
                "20.4:SR3", "20.9:SR6", "20.9:SR8", "20.21:SR2",
                "21.2:SR67", "22.1:SR5")),
            ("signed_set_sites", (
                "20.9:SR6", "20.9:SR7", "20.9:SR8", "20.21:SR2")),
        ):
            for key in keys:
                self.assertIn(f"query_minimum/{case}", rules[key].tests.split(), key)
                verdict = "pass" if key in ("19.3:GR2", "20.7:SR2", "20.9:SR7") else "partial"
                self.assertEqual(rules[key].verdict, verdict, key)
        extrema = "query_minimum/reference_signed_extrema"
        for key in ("4.16.5.1:D9", "20.9:SR6", "20.9:SR8", "20.21:SR2"):
            self.assertIn(extrema, rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("20.2:BNF452", "20.2:BNF453", "20.2:BNF454", "20.2:BNF455", "20.9:GR5", "20.9:GR7"):
            self.assertIn(extrema, rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "pass", key)
        self.assertEqual(rules["20.1:SR7"].scope, "excluded")
        # The regression checks NULL elimination with client warnings suppressed.
        self.assertNotIn(extrema, rules["23.1:01G11"].tests.split())
        for key in ("14.11:SR11", "20.9:SR8", "20.21:SR2", "20.21:SR3", "20.24:SR1", "21.2:SR67"):
            self.assertIn("query_minimum/shared_exists_null_lengths", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("4.8.2:D4", "4.8.2:D5", "14.11:SR11", "14.11:GR3",
                    "19.4:GR1", "20.9:SR6", "20.9:SR8", "20.24:SR1"):
            self.assertIn("query_minimum/shared_exists_unit_slices", rules[key].tests.split(), key)
            self.assertIn("query_minimum/shared_exists_unit_scope", rules[key].tests.split(), key)
            verdict = "pass" if key in ("4.8.2:D5", "19.4:GR1") else "partial"
            self.assertEqual(rules[key].verdict, verdict, key)
        for key in ("14.11:SR11", "20.24:SR1"):
            self.assertIn("query_minimum/shared_exists_slice_headings", rules[key].tests.split(), key)
            self.assertIn("query_minimum/shared_slice_choices", rules[key].tests.split(), key)
        for key in ("16.17:SR5", "20.24:SR1"):
            self.assertIn("query_minimum/slice_numeric_lengths", rules[key].tests.split(), key)
        for key in ("20.9:SR6", "20.9:SR8", "20.21:SR3", "20.24:SR1", "21.2:SR67"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/slice_extrema", rules[key].tests.split(), key)
            self.assertIn("query_minimum/slice_extremum_parameters", rules[key].tests.split(), key)
        for key in ("19.3:SR2", "20.9:SR6", "20.9:SR8", "20.21:SR2", "20.21:SR3",
                    "21.2:SR67", "22.13:SR2"):
            self.assertEqual(rules[key].verdict, "partial", key)
            for case in ("extremum_arithmetic_comparisons", "extremum_typed_peers"):
                self.assertIn("query_minimum/" + case, rules[key].tests.split(), key)
        for key in ("20.9:SR6", "20.9:SR8", "20.21:SR1", "20.21:SR2", "20.21:SR3", "21.2:SR67"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/unit_extremum_arithmetic", rules[key].tests.split(), key)
        for key in ("4.17.4.3:L1.1", "4.17.4.3:L1.2", "20.9:SR8", "20.24:SR1"):
            self.assertIn("query_minimum/slice_input_types", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/slice_character_choices", rules[key].tests.split(), key)
        for key in ("20.4:SR3", "20.21:SR3", "22.1:SR5"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/numeric_parameter_peers", rules[key].tests.split(), key)
        for key in ("20.4:SR3", "20.9:SR6", "20.9:SR8", "20.21:SR2", "20.21:SR3", "22.1:SR5"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/extremum_parameter_peers", rules[key].tests.split(), key)
        for key in ("20.4:SR3", "20.9:SR6", "20.9:SR8", "22.1:SR5"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/parameter_aggregate_arguments", rules[key].tests.split(), key)
        for key in ("20.4:SR3", "20.9:SR8", "20.21:SR2", "22.1:SR5"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/parameter_numeric_extrema", rules[key].tests.split(), key)
        for key in ("14.11:SR11", "20.4:SR3", "22.1:SR5"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/parameter_null_projections", rules[key].tests.split(), key)
            self.assertIn("query_minimum/parameter_projection_peers", rules[key].tests.split(), key)
        for key in ("20.4:SR3", "20.21:SR3", "20.24:SR1", "22.1:SR5"):
            self.assertIn("query_minimum/parameter_slice_lengths", rules[key].tests.split(), key)
            if key != "20.21:SR3":
                self.assertIn("query_minimum/parameter_character_operands", rules[key].tests.split(), key)
                self.assertIn("query_minimum/parameter_character_controls", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("20.4:SR3", "22.1:SR5"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/saved_parameter_overrides", rules[key].tests.split(), key)
            self.assertIn("query_minimum/saved_parameter_mixed", rules[key].tests.split(), key)
            self.assertIn("query_minimum/parameter_null_families", rules[key].tests.split(), key)
            self.assertIn("query_minimum/property_parameter_uses", rules[key].tests.split(), key)
            self.assertIn("query_minimum/comparison_parameter_peers", rules[key].tests.split(), key)
            self.assertIn("query_minimum/comparison_parameter_sites", rules[key].tests.split(), key)
        for key in ("4.3.6:D20", "4.3.6:D24", "4.15.4:D13"):
            self.assertEqual(rules[key].verdict, "pass" if key == "4.15.4:D13" else "partial", key)
            joins = {"query_minimum/join_fixed_fields", "query_minimum/join_bags", "query_minimum/join_widths",
                     "query_binding_tables/working_types", "query_binding_tables/record_amendment"}
            self.assertTrue(joins.issubset(rules[key].tests.split()), key)
        for key in ("4.3.6:D20", "4.3.6:D24", "4.12.6:D1", "4.12.6:D2"):
            self.assertIn("query_type_resolution/join_record_candidates", rules[key].tests.split(), key)
        for key in ("4.12.6:D1", "4.12.6:D2", "4.14.1:D3"):
            self.assertIn("query_type_resolution/material_scalar_types", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("4.3.6:D21", "16.3:GR6"):
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("14.10:SR4", "16.3:SR20", "16.3:SR25", "16.17:SR5", "19.4:GR1", "22.6:GR4", "22.13:SR2"):
            self.assertIn("query_iso_flags/where_exists_order_headings", rules[key].tests.split(), key)
            self.assertIn("query_iso_flags/where_exists_case_headings", rules[key].tests.split(), key)
        for key in ("16.3:SR20", "16.3:SR25", "16.3:GR6", "19.4:GR1", "22.6:GR4", "22.13:SR2"):
            self.assertIn("query_iso_flags/where_exists_headings", rules[key].tests.split(), key)
        for key in ("16.3:SR25", "22.6:GR4"):
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("22.6:GR5", "22.6:GR6", "22.6:GR7"):
            self.assertEqual(rules[key].verdict, "pass", key)
        for key in ("16.3:SR20", "16.3:GR6", "19.4:SR2", "19.4:GR1", "22.13:SR2"):
            self.assertIn("query_iso_flags/exists_match_headings", rules[key].tests.split(), key)
        for key in ("16.3:SR20", "16.3:GR6", "22.13:SR2", "14.10:SR4", "16.17:SR1"):
            self.assertIn("query_iso_flags/optional_page_headings", rules[key].tests.split(), key)
        for key in ("16.17:SR1", "19.3:SR2", "22.13:SR2"):
            self.assertIn("query_iso_flags/flag_graph_order_types", rules[key].tests.split(), key)
        for key in ("16.3:SR20", "16.3:GR6", "22.13:SR2"):
            self.assertTrue({"query_iso_flags/optional_predicate_headings",
                             "query_iso_flags/match_heading_flags",
                             "query_iso_flags/optional_match_heading_flags",
                             "query_semantics/anonymous_patterns"} <= set(rules[key].tests.split()), key)
        for key in ("14.10:SR4", "14.11:SR11", "16.17:SR5"):
            self.assertIn("query_minimum/correlated_order", rules[key].tests.split(), key)
        for key in ("14.10:SR4", "16.17:SR5"):
            self.assertIn("query_minimum/terminal_tail", rules[key].tests.split(), key)
            self.assertIn("query_minimum/terminal_aliases", rules[key].tests.split(), key)
            self.assertIn("query_minimum/concat_order", rules[key].tests.split(), key)
        for key in ("4.17.4.3:D1", "4.17.4.3:L1.1", "4.17.4.3:L1.2", "16.17:SR5", "20.24:SR1"):
            self.assertIn("query_minimum/slice_lengths", rules[key].tests.split(), key)
        for key in ("5.3.2.4:D4", "14.11:SR11", "20.7:SR5", "20.21:SR3", "21.2:SR67"):
            self.assertIn("query_minimum/grouped_null_inputs", rules[key].tests.split(), key)
        for key in ("5.3.2.4:D4", "20.7:SR1", "20.7:SR2", "20.21:SR3", "21.2:SR67"):
            self.assertIn("query_minimum/selector_choices", rules[key].tests.split(), key)
        for key in ("20.7:SR2", "20.21:SR3", "21.2:SR67"):
            self.assertIn("query_minimum/when_arithmetic", rules[key].tests.split())
        for key in ("4.7.3:L1.4", "5.3.2.4:D4", "20.7:SR1", "20.21:SR3", "21.2:SR67", "23.1:42000"):
            self.assertIn("query_minimum/exists_numeric_inputs", rules[key].tests.split())
        for key in ("4.7.3:L1.4", "21.2:SR18", "21.2:SR20", "23.1:42000", "23.1:22003"):
            self.assertIn("query_semantics/literal_range_status", rules[key].tests.split(), key)
            if key != "23.1:22003":
                self.assertIn("query_semantics/numeric_literals", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "pass" if key in ("21.2:SR18", "21.2:SR20") else "partial", key)
        for key in ("16.17:SR5", "20.7:SR1", "20.21:SR1", "21.2:SR67"):
            self.assertIn("query_minimum/approximate_context", rules[key].tests.split())
        for key in ("20.21:GR1", "20.21:GR4", "20.21:GR6"):
            self.assertIn("query_minimum/wide_mixed_arithmetic", rules[key].tests.split(), key)
        for key in ("20.7:SR1", "20.7:SR5", "20.21:SR1", "20.21:SR2"):
            self.assertIn("query_minimum/signed_open_choices", rules[key].tests.split(), key)
        for key in ("19.3:GR2", "19.3:GR3", "20.7:SR1", "20.7:SR2", "20.7:GR2", "20.21:GR5"):
            self.assertIn("query_minimum/wide_comparison_peers", rules[key].tests.split(), key)
        for key in ("20.9:SR8", "20.9:GR3", "21.2:SR67"):
            self.assertIn("query_type_resolution/average_peer", rules[key].tests.split(), key)
        for key in ("20.9:SR6", "20.9:SR8", "21.2:SR67"):
            for case in ("extremum_null_tests", "extremum_boolean_peers", "nested_extremum_tests", "logical_extrema",
                         "extremum_typed_peers", "extremum_fixed_arguments"):
                self.assertIn(f"query_minimum/{case}", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("19.3:SR2", "20.9:SR8", "21.2:SR67", "22.13:SR2"):
            self.assertIn("query_iso_flags/extremum_comparison_flags", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("19.3:SR2", "20.7:SR1", "21.2:SR67", "22.13:SR2"):
            self.assertIn("query_iso_flags/null_choice_comparisons", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("4.16.5.1:D9", "20.9:SR7", "20.9:SR8", "20.21:SR1", "20.21:SR2", "20.22:SR1"):
            self.assertIn("query_minimum/product_factor_scales", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "pass" if key in ("20.9:SR7", "20.22:SR1") else "partial", key)
        for key in ("20.7:SR1", "20.7:SR5", "20.21:SR2", "20.21:SR3", "21.2:SR67"):
            self.assertIn("query_minimum/choice_factor_sites", rules[key].tests.split(), key)
            self.assertIn("query_minimum/signed_nullif_sites", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("4.16.5.1:D9", "20.21:SR1", "20.21:SR2", "21.2:SR67"):
            self.assertIn("query_minimum/captured_term_scales", rules[key].tests.split(), key)
            self.assertIn("query_minimum/closed_operand_scales", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        self.assertIn("query_minimum/captured_term_peers", rules["20.21:SR1"].tests.split())
        for key in ("4.16.5.1:D9", "20.4:SR3", "20.21:SR1"):
            self.assertIn("query_minimum/parameter_sum_scales", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("4.16.5.1:D9", "20.21:SR1"):
            self.assertIn("query_minimum/open_scale_limits", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for case, keys in (
            ("reference_scale_limits", ("4.16.5.1:D9", "20.4:SR3", "20.9:SR8", "20.21:SR1", "20.21:SR2")),
            ("choice_scale_limits", ("4.16.5.1:D9", "20.4:SR3", "20.7:SR5", "20.21:SR1")),
        ):
            for key in keys:
                self.assertIn(f"query_minimum/{case}", rules[key].tests.split(), key)
                self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("4.16.5.1:D8", "4.16.5.1:D9", "20.9:SR6", "20.9:SR8", "20.21:SR2"):
            for case in ("numeric_names", "projected_extrema", "numeric_extrema", "keyed_extrema"):
                self.assertIn(f"query_minimum/{case}", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "pass" if key == "4.16.5.1:D8" else "partial", key)
        for key in ("4.16.5.1:D8", "4.16.5.1:D9", "20.9:SR8", "20.21:SR2"):
            self.assertIn("query_minimum/projected_integer_casts", rules[key].tests.split(), key)
        for key in ("4.16.5.1:D9", "20.21:SR2"):
            self.assertIn("query_minimum/signed_integer_casts", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        self.assertIn("query_minimum/unit_ranges", rules["20.9:GR3"].tests.split())
        for key in ("23.1:2202F", "23.1:22G0B"):
            self.assertEqual(rules[key].scope, "excluded", key)
            self.assertIn("Cor.1", rules[key].reason, key)
        unit_pass = {"20.9:GR3", "20.9:GR5"}
        for key in ("20.7:GR2", "20.9:GR3", "20.9:GR5", "20.21:GR5"):
            self.assertIn("query_minimum/product_choices", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "pass" if key in unit_pass else "partial", key)
        for key in ("4.8.2:D9", "4.8.2:D10", "20.9:GR3", "20.9:GR5", "20.21:GR5"):
            self.assertIn("query_minimum/nested_reductions", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "pass" if key in unit_pass else "partial", key)
        for key in ("20.9:GR3", "20.21:GR5"):
            self.assertIn("tap/005_client", rules[key].tests.split())
        for key in ("20.21:SR2", "20.21:GR5", "20.9:GR3", "20.9:GR5"):
            self.assertIn("query_minimum/unit_math", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "pass" if key in unit_pass else "partial", key)
        for key in ("20.7:SR1", "20.7:GR2", "20.9:GR3", "20.9:GR5"):
            self.assertIn("query_minimum/nullif_sum", rules[key].tests.split())
            self.assertIn("tap/004_session", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "pass" if key in unit_pass else "partial", key)
        for key in ("20.7:GR2", "20.7:SR5", "22.19:SR4"):
            for block in ("bound_numeric_choice", "wide_choice_conversion", "bound_reference_choice"):
                self.assertIn("query_minimum/" + block, rules[key].tests.split(), key)
        for key in ("20.7:SR1", "21.2:SR67", "22.18:SR2"):
            self.assertIn("query_minimum/bound_reference_choice", rules[key].tests.split(), key)
        for key in ("20.7:SR1", "20.7:SR5", "20.7:GR2", "22.18:SR2", "22.19:SR4"):
            self.assertIn("query_minimum/mixed_reference_choice", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, "partial", key)
        for key in ("20.7:SR1", "20.7:SR5", "22.18:SR2"):
            self.assertIn("query_type_resolution/case_types", rules[key].tests.split(), key)
        for key in ("20.7:SR1", "20.7:SR5", "22.18:SR2", "22.19:SR4"):
            self.assertIn("query_iso_flags/nested_choice_flags", rules[key].tests.split(), key)
        for key in ("20.7:SR1", "20.7:SR5", "20.21:SR1", "20.21:SR2", "20.24:SR1",
                    "22.18:SR2", "22.19:SR4"):
            self.assertIn("query_iso_flags/operator_choice_flags", rules[key].tests.split(), key)
        self.assertIn("query_minimum/wide_choice_conversion", rules["20.21:GR5"].tests.split())
        for key in ("20.7:SR1", "20.7:SR5", "20.7:GR2", "20.21:SR1", "20.21:GR5",
                    "22.18:SR2", "22.19:SR4", "23.1:22003", "4.16.5.1:D9",
                    "4.16.5.2:D15", "4.16.5.2:D19"):
            self.assertIn("query_minimum/wide_integer_choices", rules[key].tests.split(), key)
            if key != "20.7:SR1":
                self.assertIn("query_minimum/wide_integer_boundaries", rules[key].tests.split(), key)
        for key in ("20.7:GR2", "22.19:SR4", "4.16.5.2:D15", "4.16.5.2:D19"):
            self.assertIn("query_minimum/wide_integer_widths", rules[key].tests.split(), key)
        admission = rules["4.16.5.2:D15"]
        self.assertEqual(admission.verdict, "pass")
        for site in ("query_type_propagation/numeric_admissibility", "query_minimum/union_components",
                     "query_minimum/wide_mixed_arithmetic"):
            self.assertIn(site, admission.tests.split())
        for key in ("20.21:GR1", "20.21:GR4", "20.21:GR5", "20.21:GR6"):
            self.assertIn("query_minimum/mixed_replay", rules[key].tests.split(), key)
        for key in ("20.21:SR1", "20.21:SR2", "20.21:SR3", "21.2:SR67"):
            self.assertIn("query_minimum/product_factors", rules[key].tests.split(), key)
        for key in ("20.7:SR2", "20.21:SR2", "20.21:SR3", "21.2:SR67"):
            self.assertIn("query_minimum/shared_when_signs", rules[key].tests.split(), key)
        for key in ("20.7:SR2", "20.21:SR2", "21.2:SR67"):
            self.assertIn("query_minimum/signed_comparisons", rules[key].tests.split(), key)
        for key in ("20.7:SR1", "20.7:SR2", "20.7:SR5", "20.21:SR3", "21.2:SR67"):
            self.assertIn("query_minimum/untyped_comparisons", rules[key].tests.split(), key)
        for block in ("signed_numeric_results", "signed_factors", "signed_parameter_sites"):
            self.assertIn("query_minimum/" + block, rules["20.21:SR2"].tests.split())
        for key in ("16.17:SR5", "20.21:SR1", "20.21:SR2"):
            self.assertIn("query_minimum/numeric_sites", rules[key].tests.split())
        for key in ("16.17:SR5", "20.7:SR1", "20.7:SR5", "20.9:SR6", "20.21:SR3",
                    "20.24:SR1", "21.2:SR67"):
            self.assertIn("query_minimum/recursive_choice_inputs", rules[key].tests.split(), key)
        for key in ("16.17:SR5", "20.7:SR5", "20.9:SR6", "20.21:SR1", "20.21:SR2",
                    "20.21:SR3", "20.24:SR1", "21.2:SR67"):
            self.assertIn("query_minimum/dyadic_nulls", rules[key].tests.split(), key)
        for key in ("16.17:SR5", "20.21:SR2", "20.21:SR3", "20.24:SR1", "21.2:SR67",
                    "20.24:BNF559", "20.24:BNF560", "20.24:BNF571"):
            self.assertIn("query_minimum/slice_context", rules[key].tests.split(), key)
        for key in ("16.17:SR5", "20.23:SR1", "20.23:SR2", "20.23:GR1", "20.24:SR2"):
            self.assertIn("query_minimum/string_sites", rules[key].tests.split(), key)
        self.assertIn("query_minimum/computed_property_sites", rules["20.11:SR3"].tests.split())
        self.assertTrue({"query_minimum/common_value_sites", "query_minimum/computed_property_sites",
                         "query_minimum/sort_key_pair", "query_binding_tables/sort_derivation",
                         "query_minimum/anonymous_sort_keys", "query_minimum/conditional_sort_keys",
                         "query_minimum/prefix_sort_keys",
                         "query_minimum/property_sort_keys"} <= set(rules["16.17:SR5"].tests.split()))
        for key in ("16.17:SR1", "20.9:SR8"):
            self.assertIn("query_iso_flags/aggregate_alias_order", rules[key].tests.split(), key)
        for key in ("16.17:SR5", "20.9:SR8"):
            self.assertTrue({"query_minimum/extremum_sort_keys", "query_minimum/conditional_sort_keys"}
                            <= set(rules[key].tests.split()), key)
        for key in ("16.17:SR5", "20.9:SR6", "20.21:SR3", "21.2:SR67"):
            self.assertTrue({"query_minimum/input_sort_aggregate_signs",
                             "query_minimum/projected_count_signs"} <= set(rules[key].tests.split()), key)
        self.assertTrue({"query_minimum/empty_sort_children", "query_minimum/repeated_sort_children"}
                        <= set(rules["4.8.2:D9"].tests.split()))
        for key in ("4.8.2:D9", "4.8.2:D10", "5.3.2.4:D9"):
            self.assertTrue({"query_minimum/element_conditions", "tap/005_client"}
                            <= set(rules[key].tests.split()), key)
        for key in ("4.8.2:D9", "4.8.2:D10"):
            self.assertTrue({"query_minimum/aggregate_contexts", "query_minimum/inherited_page_rows",
                             "tap/005_client"} <= set(rules[key].tests.split()), key)
            self.assertEqual(rules[key].verdict, "partial")
        for key in ("4.8.2:D9", "4.8.2:D10", "14.11:GR3"):
            self.assertIn("query_minimum/wrapped_unit_aggregate", rules[key].tests.split(), key)
        for key in ("20.9:SR6", "20.21:SR3", "21.2:SR67"):
            self.assertTrue({"query_minimum/wrapped_count_signs", "query_minimum/wrapped_unit_aggregate"}
                            <= set(rules[key].tests.split()), key)
        for key in ("21.1:BNF608", "21.1:BNF609", "21.1:GR4", "21.1:GR5",
                    "4.3.4:D2", "5.3.3:D4", "17.6:SR1", "4.8.2:L1.2", "4.8.2:L1.5", "18.9:CR51",
                    "24.2:1", "24.2:3.all", "24.2:3.string", "24.2:3.boolean", "24.2:3.integer", "24.2:3.float"):
            self.assertTrue(rules[key].tests, key)
            self.assertEqual(rules[key].verdict, "pass", key)
        for key in ("4.3.6:D10", "4.3.6:D11", "4.3.6:D25", "4.3.6:D26"):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("query_binding_tables/table_joins", rules[key].tests.split())
        for key in ("5.3.2.4:D6", "5.3.2.4:D7"):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("query_binding_tables/predicate_order", rules[key].tests.split())
            self.assertIn("query_semantics/match_labels", rules[key].tests.split())
        for key, witness in (("4.15.4:P1", "query_binding_tables/record_width"),
                             ("4.4.1:D1", "query_binding_tables/value_copy"),
                             ("4.11.5:P1", "query_minimum/nonlocal_singleton"),
                             ("4.12.6:P1", "query_minimum/material_static_base"),
                             ("4.15.4:D14", "query_semantics/pattern_join"),
                             ("4.14.4.2:L1.5", "query_type_resolution/strict_candidates"),
                             ("4.14.4.3:L1.2", "query_type_resolution/strict_candidates"),
                             ("14.1:SR2", "query_binding_tables/output_sites"),
                             ("14.2:SR8", "query_minimum/child_sites"),
                             ("22.6:GR7", "query_minimum/pattern_sites"),
                             ("14.2:SR9", "query_binding_tables/working_types"),
                             ("14.4:SR6", "query_binding_tables/working_types"),
                             ("14.4:GR3", "query_semantics/match_completion"),
                             ("14.11:GR7", "query_semantics/return_completion"),
                             ("14.11:SR10", "query_binding_tables/return_rows"),
                             ("4.3.6:D6", "query_binding_tables/table_stages"),
                             ("4.3.6:D18", "query_binding_tables/table_stages"),
                             ("14.11:SR12", "query_binding_tables/table_stages"),
                             ("19.3:GR3", "query_minimum/comparison_status"),
                             ("19.3:GR3", "query_type_propagation/numeric_comparability"),
                             ("19.3:SR4", "query_minimum/comparison_rewrites"),
                             ("19.5:BNF424", "query_minimum/null_primaries"),
                             ("14.11:SR13", "query_binding_tables/return_rows"),
                             ("14.11:SR14", "query_binding_tables/return_rows"),
                             ("4.16.5.2:D14", "query_type_propagation/numeric_comparability"),
                             ("4.16.5.2:D16", "query_type_propagation/aggregate_assignment"),
                             ("4.16.5.2:D17", "query_type_propagation/shared_numeric_assignment"),
                             ("4.16.5.2:D18", "query_type_propagation/aggregate_assignment"),
                             ("4.16.5.2:D27", "query_type_propagation/shared_numeric_assignment"),
                             ("23.1:22001", "query_type_resolution/truncation_status"),
                             ("23.1:22012", "query_type_resolution/division_status"),
                             ("20.21:GR4", "query_type_resolution/shared_arithmetic"),
                             ("20.21:GR6", "query_type_resolution/shared_float_bounds"),
                             ("20.21:GR1", "query_type_resolution/null_predicates"),
                             ("20.21:GR3", "query_type_resolution/float_extrema_signs")):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn(witness, rules[key].tests.split())
        for key in ("22.12:GR2", "14.11:GR4", "23.1:22G04"):
            for probe in ("distinct_domains", "distinct_containers", "distinct_frames"):
                self.assertIn("query_binding_tables/" + probe, rules[key].tests.split(), key)
        for key in ("20.21:GR5", "20.21:GR6"):
            self.assertIn("query_type_resolution/captured_range", rules[key].tests.split())
        self.assertEqual(rules["20.21:GR5"].verdict, "partial")
        for probe in ("signed_extrema", "projected_exact_bounds", "material_product_scale"):
            self.assertIn("query_type_resolution/" + probe, rules["20.21:GR5"].tests.split())
        self.assertEqual(rules["4.8.2:D5"].verdict, "pass")
        for witness in ("query_binding_tables/child_tables", "query_minimum/child_predicate_unit",
                        "query_minimum/child_sort_unit", "query_minimum/pattern_sites",
                        "query_minimum/child_dispatch", "query_binding_tables/return_split"):
            self.assertIn(witness, rules["4.8.2:D5"].tests.split())
        for key in ("4.7.6:D3", "4.8.2:D7"):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("query_minimum/child_overrides", rules[key].tests.split())
            self.assertIn("query_binding_tables/request_context", rules[key].tests.split())
        for witness in ("query_minimum/pattern_sites", "query_semantics/pattern_context"):
            self.assertIn(witness, rules["4.8.2:D7"].tests.split())
        for key in ("4.8.2:L2.3", "4.8.2:D4", "4.8.2:D9", "4.8.2:D10"):
            self.assertIn("query_minimum/correlated_probe_sites", rules[key].tests.split(), key)
            self.assertIn("query_minimum/correlated_probe_warnings", rules[key].tests.split(), key)
        for key in ("4.8.2:D4", "4.8.2:D9", "4.8.2:D10"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/child_candidate_value", rules[key].tests.split())
        for probe in ("child_witnesses", "child_distinct_witnesses", "child_distinct_candidates",
                      "root_distinct_candidates"):
            self.assertIn("query_minimum/" + probe, rules["4.8.2:D9"].tests.split())
        for key in ("4.8.2:D9", "20.9:GR5"):
            for probe in ("sort_occurrences", "sort_repeated", "sort_child_batch", "sort_key_batch",
                          "sort_hidden_warnings", "sort_group_warnings", "sort_shared_warnings",
                          "sort_distinct_warnings", "sort_group_batch", "sort_distinct_hidden",
                          "sort_distinct_grouped", "sort_mixed_aggregates", "sort_compound_aggregates",
                          "sort_aggregate_alias"):
                self.assertIn("query_minimum/" + probe, rules[key].tests.split(), key)
        self.assertIn("query_minimum/sort_cast_batch", rules["4.8.2:D9"].tests.split())
        self.assertEqual(rules["4.8.2:D6"].verdict, "pass")
        self.assertIn("query_binding_tables/request_context", rules["4.8.2:D6"].tests.split())
        for key in ("4.8.1:D2", "4.8.1:D12", "4.8.2:D4", "4.8.2:D5", "4.8.2:D6",
                    "4.8.2:L2.1", "4.8.2:L2.2", "4.8.2:L2.3"):
            self.assertIn("query_semantics/child_aggregate", rules[key].tests.split())
        self.assertIn("query_binding_tables/result_sites", rules["4.8.1:D12"].tests.split())
        for ordinal in (*range(3, 11), 12):
            key = f"4.8.1:D{ordinal}"
            self.assertIn("query_binding_tables/primary_sites", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "partial")
        self.assertIn("query_binding_tables/site_types", rules["4.12.8:L1.4"].tests.split())
        self.assertEqual(rules["4.12.8:L1.4"].verdict, "pass")
        self.assertEqual(rules["4.12.3:D1"].verdict, "partial")
        self.assertEqual(rules["4.12.3:D2"].verdict, "pass")
        self.assertIn("query_binding_column_order/fixed_return_heading", rules["4.12.3:D2"].tests.split())
        for key, verdict in (("18.8:SR2", "pass"), ("4.13.3:D1", "pass"),
                             ("4.13.3:D2", "partial"), ("4.13.3:D3", "pass")):
            self.assertIn("query_binding_tables/table_normal_form", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, verdict, key)
        for probe in ("fixed_return_heading", "child_return_heading", "optional_element_row"):
            self.assertIn("query_binding_column_order/" + probe, rules["4.13.3:D1"].tests.split())
        self.assertIn("query_binding_column_order/child_return_heading", rules["4.13.3:D3"].tests.split())
        for key in ("4.13.3:D1", "4.13.3:D2", "4.13.3:D3", "4.13.3:D6", "4.8.1:D12"):
            self.assertIn("query_binding_tables/next_headings", rules[key].tests.split())
        self.assertEqual(rules["4.13.3:D6"].verdict, "pass")
        self.assertIn("query_binding_tables/working_types", rules["4.13.3:D6"].tests.split())
        self.assertIn("query_minimum/shared_distinct_headings", rules["14.11:SR11"].tests.split())
        for key in ("4.4.2:L1.1", "4.4.4:D1", "4.4.4:D2", "4.4.4:D3", "14.11:GR4", "19.3:GR2", "22.12:GR2"):
            self.assertIn("query_minimum/reference_distinct_parameters", rules[key].tests.split(), key)
            self.assertIn("query_minimum/reference_distinct_incarnations", rules[key].tests.split(), key)
        for key in ("4.4.4:D4", "4.4.4:D6", "4.4.4:D7", "23.1:22G11"):
            self.assertIn("query_minimum/reference_distinct_incarnations", rules[key].tests.split(), key)
        for key in ("20.9:GR5", "23.1:01G11"):
            self.assertIn("query_minimum/reference_distinct_counts", rules[key].tests.split(), key)
        self.assertEqual(rules["4.4.2:L1.1"].verdict, "partial")
        for key in ("14.11:GR4", "22.11:GR1", "22.11:GR2", "22.12:GR2"):
            for site in ("numeric_identity_parameters", "numeric_identity_frames"):
                self.assertIn("query_type_resolution/" + site, rules[key].tests.split())
        self.assertEqual(rules["22.12:GR2"].verdict, "partial")
        for key in ("14.11:GR4", "22.12:GR2"):
            for probe in ("distinct_anonymous_rows", "distinct_dynamic_rows", "distinct_reference_rows"):
                self.assertIn("query_binding_tables/" + probe, rules[key].tests.split(), key)
            self.assertIn("query_binding_tables/offset_keys", rules[key].tests.split())
        for key in ("14.11:GR3", "4.8.1:D12"):
            self.assertIn("query_path_pages/quantified_results", rules[key].tests.split())
        self.assertIn("query_graph_ddl/type_name_image", rules["21.1:BNF612"].tests.split())
        self.assertEqual(rules["21.1:BNF612"].verdict, "pass")
        canonical_name = rules["21.1:SR3"]
        self.assertEqual(canonical_name.verdict, "pass")
        self.assertEqual(set(canonical_name.tests.split()),
                         {"query_graph_ddl/private_type_targets", "query_minimum/private_names"})
        graph_type_name = rules["21.1:GR8"]
        self.assertEqual(graph_type_name.scope, "required")
        self.assertEqual(graph_type_name.verdict, "pass")
        self.assertEqual(set(graph_type_name.tests.split()),
                         {"query_graph_ddl/catalog_open", "query_graph_ddl/private_type_targets"})
        for key in ("4.8.2:D9", "20.9:GR5"):
            for probe in ("sort_distinct_alias", "sort_distinct_alias_page"):
                self.assertIn("query_minimum/" + probe, rules[key].tests.split())
        for key in ("4.7.6:D2", "4.7.6:D3", "4.7.6:D4"):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("query_graph_ddl/stack_children", rules[key].tests.split())
            self.assertIn("query_shortest/stack_fallback", rules[key].tests.split())
        for witness in ("query_binding_tables/request_context", "query_minimum/current_frame",
                        "query_minimum/existential_completion", "query_graph_ddl/request_stack"):
            self.assertIn(witness, rules["4.7.6:D4"].tests.split())
        for key in ("4.7.7:D2", "4.10.2.4:D3"):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("query_minimum/read_effects", rules[key].tests.split())
        self.assertIn("query_minimum/catalog_action", rules["4.7.7:D2"].tests.split())
        self.assertIn("query_minimum/terminal_projection_completion", rules["14.11:GR3"].tests.split())
        for key in ("14.11:SR11", "14.11:GR3", "20.9:SR8", "16.17:SR5"):
            self.assertIn("query_minimum/shared_fixed_aggregates", rules[key].tests.split(), key)
        for key in ("14.11:SR11", "14.11:GR3", "14.11:GR4", "16.17:SR5"):
            self.assertIn("query_minimum/shared_unit_pairs", rules[key].tests.split(), key)
        for key in ("14.11:GR3", "14.11:GR4"):
            self.assertIn("tap/005_client", rules[key].tests.split(), key)
            for probe in ("return_occurrences", "return_split", "return_distinct_keys"):
                self.assertIn(f"query_binding_tables/{probe}", rules[key].tests.split())
        self.assertEqual(rules["14.11:SR4"].verdict, "pass")
        self.assertIn("query_binding_tables/distinct_owners", rules["14.11:SR4"].tests.split())
        self.assertEqual(rules["4.2.1:D2"].verdict, "partial")
        self.assertIn("tap/008_agents", rules["4.2.1:D2"].tests.split())
        for key in ("21.2:SR67", "22.13:SR2", "22.14:SR1", "22.14:SR2"):
            self.assertIn("query_iso_flags/published_null_comparisons", rules[key].tests.split(), key)
        self.assertEqual(rules["4.6.2:D6"].verdict, "partial")
        self.assertIn("tap/004_session", rules["4.6.2:D6"].tests.split())
        for key in ("4.6.1:D1", "4.6.2:D5", "4.6.2:P1", "4.6.4:D1", "4.7.3:L1.4"):
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("tap/007_enclosing", rules[key].tests.split(), key)
        for key in ("4.6.1:D2", "4.6.1:D3", "4.6.1:D7", "8.3:GR2", "8.3:GR3", "12.4:GR2"):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("tap/007_enclosing", rules[key].tests.split(), key)
        for key in ("4.6.2:D5", "4.7.3:L1.7", "4.7.3:L1.9", "8.4:GR1",
                    "4.8.2:L1.3", "4.8.2:L1.4"):
            if key != "4.6.2:D5":
                self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("tap/005_client", rules[key].tests.split())
            self.assertIn("query_minimum/host_recovery", rules[key].tests.split())
        self.assertEqual(rules["4.2.3.2:D2"].verdict, "pass")
        self.assertIn("tap/005_client", rules["4.2.3.2:D2"].tests.split())
        self.assertEqual(rules["4.9.1:D1"].verdict, "pass")
        self.assertIn("tap/005_client", rules["4.9.1:D1"].tests.split())
        isolation = rules["4.6.3:D1"]
        self.assertEqual(isolation.verdict, "pass")
        for witness in ("tap/002_storage", "tap/004_session", "tap/005_client", "tap/006_isolation",
                        "query_graph_ddl/catalog_sequences", "query_graph_ddl/graph_instance",
                        "storage_conditional_ddl/b_request", "storage_conditional_ddl/b_drop_wait",
                        "storage_conditional_ddl/b_replace_wait"):
            self.assertIn(witness, isolation.tests.split())
        self.assertEqual(rules["4.9.2:D5"].verdict, "partial")
        self.assertIn("query_minimum/request_row_limit", rules["4.9.2:D5"].tests.split())
        for key in ("4.4.4:D6", "4.9.2:D5", "23.1:42000", "23.1:22G11"):
            self.assertIn("query_graph_ddl/reference_origin", rules[key].tests.split(), key)
        for key in ("4.12.6:D4", "4.12.6:D6"):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("query_minimum/null_sites", rules[key].tests.split())
            self.assertIn("query_binding_tables/working_types", rules[key].tests.split())
        for key in ("4.3.6:D1", "14.11:SR11", "14.10:SR4", "19.3:SR2",
                    "23.1:22G04"):
            self.assertEqual(rules[key].verdict, "partial", key)
        self.assertEqual(rules["19.3:GR2"].verdict, "pass")
        self.assertIn("query_minimum/essential_comparison", rules["19.3:GR2"].tests.split())
        for key, verdict in (("4.16.8:D9", "pass"), ("5.3.1:D6", "partial"), ("19.3:GR2", "pass"),
                             ("20.7:SR1", "partial"), ("23.1:22G04", "partial")):
            self.assertIn("query_minimum/nullif_numeric_comparison", rules[key].tests.split(), key)
            if key != "4.16.8:D9":
                self.assertIn("query_minimum/nullif_numeric_order", rules[key].tests.split(), key)
            self.assertEqual(rules[key].verdict, verdict, key)
        self.assertEqual(rules["22.13:CR1"].feature, "GA04")
        self.assertEqual(rules["22.13:CR1"].scope, "restriction")
        self.assertEqual(rules["5.3.2.4:D11"].scope, "reference")
        for key in ("4.8.1:D2", "4.8.2:L2.1", "4.8.2:L2.2", "4.8.2:L2.3",
                    "4.8.2:D4", "4.8.2:D5", "14.1:SR2", "16.17:SR5"):
            self.assertIn("query_binding_tables/sort_children", rules[key].tests.split(), key)
        for key in ("20.9:SR6", "20.9:SR8"):
            self.assertIn("query_type_resolution/aggregate_fields", rules[key].tests.split())
        for site in ("query_binding_tables/alias_sort_scope", "query_binding_tables/compound_return_order",
                     "query_semantics/implicit_names", "query_binding_tables/renamed_element_order"):
            self.assertIn(site, rules["14.10:SR4"].tests.split())
        self.assertIn("query_semantics/implicit_names", rules["14.11:SR8"].tests.split())
        self.assertIn("query_value_types/nested_nullif_components", rules["20.7:SR1"].tests.split())
        self.assertIn("query_binding_tables/amended_sort", rules["16.17:SR5"].tests.split())
        for key in ("16.17:SR1", "22.14:SR1", "22.14:SR2"):
            self.assertIn("query_type_resolution/sort_domains", rules[key].tests.split(), key)
        for key in ("22.14:SR1", "22.14:SR2"):
            self.assertEqual(rules[key].verdict, "pass", key)
            self.assertIn("query_iso_flags/ordering_sites", rules[key].tests.split(), key)
        self.assertIn("query_binding_tables/sort_references", rules["16.17:GR1"].tests.split())
        for key in ("5.3.2.6:D1", "5.3.2.6:D2"):
            self.assertIn("query_semantics/implicit_syntax", rules[key].tests.split())
            self.assertIn("query_semantics/implicit_names", rules[key].tests.split())
        for key in ("4.15.4:D16", "4.15.4:D24"):
            self.assertIn("query_minimum/correlated_probe_sites", rules[key].tests.split(), key)
            self.assertIn("query_minimum/join_bags", rules[key].tests.split(), key)
        for key in ("4.15.4:D16", "5.3.2.6:D1"):
            self.assertIn("query_minimum/nested_record_inputs", rules[key].tests.split(), key)
        self.assertIn("query_binding_tables/distinct_whole_rows", rules["4.15.4:D23"].tests.split())
        self.assertIn("query_binding_column_order/fixed_row_membership", rules["4.15.4:D24"].tests.split())
        self.assertIn("query_minimum/set_operand_types", rules["20.9:SR6"].tests.split())
        self.assertEqual(rules["5.3.2.6:D1"].verdict, "pass")
        for probe in ("query_semantics/anonymous_patterns", "query_minimum/pattern_sites",
                      "query_binding_tables/aggregate_derivation", "query_minimum/set_operand_types"):
            self.assertIn(probe, rules["5.3.2.6:D1"].tests.split())
        self.assertEqual(rules["5.3.2.6:D2"].verdict, "pass")
        self.assertIn("query_semantics/implicit_endpoints", rules["5.3.2.6:D2"].tests.split())
        self.assertEqual(rules["20.7:SR2"].verdict, "pass")
        self.assertEqual(rules["16.17:GR1"].verdict, "pass")
        self.assertEqual(rules["19.4:GR1"].verdict, "pass")
        self.assertIn("query_minimum/exists_policy_completion", rules["19.4:GR1"].tests.split())
        self.assertIn("query_minimum/exists_edge_policy_completion", rules["19.4:GR1"].tests.split())
        self.assertIn("query_minimum/exists_total_policy", rules["19.4:GR1"].tests.split())
        self.assertIn("query_minimum/existential_chain", rules["19.4:GR1"].tests.split())
        self.assertIn("query_minimum/existential_pages", rules["19.4:GR1"].tests.split())
        for key in ("4.8.2:D9", "4.8.2:D10", "19.4:GR1"):
            self.assertIn("query_minimum/existential_completion", rules[key].tests.split())
        for key in ("16.3:SR20", "16.3:GR4", "16.3:GR6", "16.3:SR26", "14.4:SR5", "22.13:SR2"):
            self.assertIn("query_minimum/pattern_boundaries", rules[key].tests.split())
        for key in ("16.3:SR20", "16.3:GR6", "22.13:SR2"):
            self.assertIn("query_minimum/pattern_candidate_order", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "partial", key)
            self.assertIn("query_minimum/pattern_sites", rules[key].tests.split())
        for key in ("21.2:SR67", "4.17.4.3:L1.1", "4.17.4.3:L1.2"):
            self.assertIn("query_minimum/predicate_nulls", rules[key].tests.split())
            self.assertIn("query_minimum/aggregate_nulls", rules[key].tests.split())
        for key, verdict in (("14.10:SR4", "partial"), ("14.11:GR3", "partial"),
                             ("14.11:GR4", "pass")):
            self.assertIn("query_binding_tables/group_order_fields", rules[key].tests.split())
            self.assertIn("query_binding_tables/distinct_terminal_aggregate", rules[key].tests.split())
            self.assertIn("query_binding_tables/compound_terminal_aggregate", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, verdict, key)
        self.assertEqual(rules["4.7.1:P1"].verdict, "pass")
        for site in ("query_semantics/source_repertoire", "query_semantics/string_lengths"):
            self.assertIn(site, rules["4.7.1:P1"].tests.split())
        for key in ("14.10:SR4", "21.3:SR22", "21.3:SR23"):
            self.assertIn("query_minimum/generated_sort", rules[key].tests.split())
        for key, verdict in (("19.4:SR2", "pass"), ("21.3:SR23", "partial")):
            self.assertIn("query_minimum/witness_scope", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, verdict)
        for key, verdict in (("16.3:SR21", "pass"), ("16.3:SR25", "partial"),
                             ("21.3:SR22", "partial"), ("21.3:SR23", "partial")):
            self.assertIn("query_minimum/owner_scope", rules[key].tests.split())
            self.assertIn("query_minimum/pattern_sites", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, verdict)
        for key, verdict in (("4.14.4.2:L1.5", "pass"), ("4.14.4.3:L1.2", "pass"),
                             ("21.3:SR22", "partial"), ("21.3:SR23", "partial")):
            self.assertIn("query_minimum/dynamic_scope", rules[key].tests.split())
            if key != "4.14.4.2:L1.5":
                self.assertIn("query_type_resolution/dynamic_repeated", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, verdict)
        for key in ("4.14.3:D8", "4.15.4:D24"):
            self.assertIn("query_minimum/union_components", rules[key].tests.split())
        self.assertIn("query_minimum/implicit_property_rows", rules["4.14.3:D8"].tests.split())
        self.assertIn("query_type_resolution/property_value_assignment", rules["4.14.3:D8"].tests.split())
        self.assertEqual(rules["4.14.3:D8"].verdict, "pass")
        for site in ("parameter_rows", "conditional_rows", "row_masks"):
            self.assertIn("query_minimum/" + site, rules["4.15.4:D24"].tests.split())
        self.assertEqual(rules["4.15.4:D24"].verdict, "partial")
        for key in ("4.17.3:D3", "4.17.3:D6", "4.17.3:D7"):
            for site in ("parameter_rows", "conditional_rows", "implicit_property_rows", "bound_reference_choice"):
                self.assertIn("query_minimum/" + site, rules[key].tests.split())
            if key != "4.17.3:D3":
                self.assertIn("query_minimum/optional_null_rows", rules[key].tests.split())
                self.assertEqual(rules[key].verdict, "pass")
        self.assertIn("query_type_resolution/fixed_null_target", rules["4.17.3:D6"].tests.split())
        for key in ("4.17.3:D3", "4.17.3:D4", "4.17.3:D5"):
            self.assertEqual(rules[key].verdict, "partial")
        for key in ("5.3.4:D2", "20.7:GR2", "22.11:GR1", "22.11:GR2", "22.12:GR1", "22.12:GR2"):
            for site in ("packed_string_pairs", "bound_reference_choice"):
                self.assertIn("query_minimum/" + site, rules[key].tests.split())
            if not key.startswith("22.12:"):
                self.assertIn("query_minimum/packed_comparands", rules[key].tests.split())
            expected = "pass" if key.endswith(":GR1") or key == "22.11:GR2" else "partial"
            self.assertEqual(rules[key].verdict, expected, key)
        for key in ("22.11:GR1", "22.11:GR2"):
            self.assertIn("query_type_resolution/identity_copies", rules[key].tests.split())
            for site in ("open_model_probe", "canonical_names", "parameter_rows", "shared_bound_parameter_sites",
                         "implicit_property_rows", "reference_distinct_parameters", "reference_distinct_incarnations",
                         "join_bags"):
                self.assertIn("query_minimum/" + site, rules[key].tests.split())
        for site in ("invocation_sites", "invocation_patterns"):
            self.assertIn("query_minimum/" + site, rules["5.3.4:D2"].tests.split())
        for key in ("5.3.4:D2", "4.12.6:D1", "4.12.6:D2", "22.20:SR5", "22.20:SR6",
                    "4.14.4.2:L1.1", "4.14.4.2:L1.2", "4.14.4.2:L1.3", "4.14.4.2:L1.4",
                    "4.14.4.3:L1.1"):
            self.assertIn("query_type_resolution/exact_order", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "partial")
        for key in ("5.3.4:D2", "4.14.4.2:L1.1", "4.14.4.3:L1.1"):
            self.assertIn("query_type_resolution/candidate_ranges", rules[key].tests.split())
        for key in ("4.14.4.2:L1.1", "4.14.4.2:L1.2", "4.14.4.2:L1.3", "4.14.4.2:L1.4",
                    "4.14.4.3:L1.1", "22.20:SR5"):
            self.assertIn("query_type_resolution/arithmetic_choices", rules[key].tests.split())
            self.assertIn("query_minimum/result_sites", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "partial")
        for key in ("4.14.4.3:L1.3", "4.14.4.3:L1.4", "4.14.4.3:L1.6", "20.21:SR1"):
            self.assertIn("query_type_resolution/dyadic_choices", rules[key].tests.split())
            self.assertIn("query_minimum/result_sites", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "partial")
        for key in ("20.21:SR1", "22.19:SR4"):
            self.assertIn("query_type_resolution/combined_scales", rules[key].tests.split())
            self.assertIn("query_minimum/result_sites", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "partial")
        for n in range(6, 10):
            self.assertEqual(rules[f"22.18:SR{n}"].scope, "excluded")
        for key in ("20.7:GR2", "22.19:SR4"):
            self.assertIn("query_type_resolution/case_rounding", rules[key].tests.split())
            self.assertIn("query_minimum/result_sites", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "partial")
        self.assertEqual(rules["20.8:GR4"].scope, "excluded")
        for key in ("4.16.5.1:D8", "4.16.5.1:D9", "20.21:SR1", "20.21:SR2"):
            self.assertIn("query_minimum/dynamic_scale", rules[key].tests.split())
            self.assertIn("query_minimum/integer_product", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "pass" if key == "4.16.5.1:D8" else "partial")
        for key in ("20.21:SR1", "20.21:GR5", "20.9:GR3"):
            self.assertIn("query_type_resolution/wide_replay_scale64", rules[key].tests.split(), key)
            if key != "20.9:GR3":
                self.assertIn("query_type_resolution/wide_exact_scale64", rules[key].tests.split(), key)
        for key in ("4.16.5.1:D8", "4.16.5.1:D9", "20.21:SR1", "22.20:SR2"):
            self.assertIn("query_minimum/declared_precision", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "pass" if key in ("4.16.5.1:D8", "22.20:SR2") else "partial")
        for key in ("4.16.5.1:D8", "4.16.5.1:D9", "20.21:SR2", "20.9:SR8"):
            self.assertIn("query_minimum/signed_extrema", rules[key].tests.split())
            self.assertIn("query_type_resolution/integer_property_casts", rules[key].tests.split())
            self.assertIn("query_type_resolution/reduction_fields", rules[key].tests.split())
            self.assertIn("query_minimum/result_sites", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "pass" if key == "4.16.5.1:D8" else "partial")
        for key in ("20.7:SR5", "20.9:SR6", "20.9:GR5"):
            self.assertIn("query_type_resolution/count_case_program", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "pass" if key == "20.9:GR5" else "partial", key)
        self.assertIn("tap/005_client", rules["20.9:GR5"].tests.split())
        self.assertEqual(rules["19.4:SR3"].scope, "excluded")
        for key in ("14.10:SR4", "21.3:SR23"):
            self.assertIn("query_minimum/sort_scope", rules[key].tests.split())
            self.assertEqual(rules[key].verdict, "partial")
        for key in ("21.3:SR22", "21.3:SR23"):
            self.assertIn("query_minimum/private_slots", rules[key].tests.split())
        for key in ("21.3:SR22", "21.3:SR23", "6:SR7", "20.21:SR1", "20.21:SR2", "20.21:SR3",
                    "24.2:model", "24.2:semantics", "4.6.4:D1", "4.6.2:P1",
                    "4.16.5.2:D19", "23.1:22003", "21.2:SR67",
                    "4.17.4.3:L1.1", "4.17.4.3:L1.2"):
            self.assertNotEqual(rules[key].verdict, "pass", key)
        for key in ("11.1:BNF49", "11.2:BNF51", "21.1:BNF607", "21.1:GR3"):
            self.assertEqual(rules[key].scope, "excluded", key)
        for key in ("5.3.3:D13", "5.3.3:D14", "5.3.3:D15"):
            self.assertIn("query_minimum/auxiliary_objects", rules[key].tests.split())
        self.assertFalse(any(k.endswith(":TEXT") for k in rules))
        self.assertEqual({k.partition(":")[0] for k in rules if ":D" in k},
                         {k[:-5] for k in iso.index() if k.endswith(":TEXT")})
        self.assertTrue(all(not r.verdict and not r.tests for r in rules.values()
                            if r.scope == "reference"))

    def test_prose_and_vendor_inventory(self):
        rules = iso.index()
        iso.evidence(rules)
        parts = [k for k in rules if re.search(r":D[1-9]\d*$", k)]
        self.assertEqual(len(parts), 913)
        self.assertEqual(len({k.split(":")[0] for k in parts}), 133)
        self.assertEqual(rules["4.8.4:D1"].edition, "Cor.1")
        self.assertEqual(rules["4.2.1:D1"].scope, "reference")
        self.assertIn("tap/005_client", rules["23.1:08007"].tests)
        # Request limit exceptions use class 54 with no subclass.
        for item in (3, 4, 5, 6, 7, 9, 13):
            rule = rules[f"23.1:D{item}"]
            self.assertEqual(rule.scope, "required", rule.key)
            self.assertIn("query_minimum/request_source_limit", rule.tests.split())
            self.assertIn("query_minimum/request_term_limit", rule.tests.split())
            self.assertIn("query_minimum/request_row_limit", rule.tests.split())
            self.assertIn("tap/005_client", rule.tests.split())
        self.assertEqual(rules["23.1:D10"].scope, "excluded")
        self.assertIn(("24.2:semantics", "23.1:D9"),
                      {(claim, child.key) for claim, child in iso.prerequisites(rules)})
        header = (iso.ROOT / "src/query/vendor_features.h").read_text()
        parser = (iso.ROOT / "src/query/parse.c").read_text()
        mapping = re.findall(r'\{"(PGGQL_[A-Z0-9_]+)", "(V[0-9]{3})"\}', header)
        self.assertEqual(len(mapping), 41)
        self.assertEqual(len(dict(mapping)), 41)
        self.assertEqual({alias for alias, _ in mapping}, set(re.findall(r'"(PGGQL_[A-Z0-9_]+)"', parser)))
        self.assertEqual([code for _, code in mapping], [f"V{i:03d}" for i in range(1, 42)])
        tests = (iso.ROOT / "test/sql/query_iso_flags.sql").read_text()
        for alias, code in mapping:
            self.assertEqual(tests.count(f"('{code}', '{alias}',"), 1)

    def test_review_and_runtime_are_both_needed(self):
        rules = {
            "a": iso.Rule("a", scope="required", tests="foo/block", verdict="pass"),
            "b": iso.Rule("b", scope="required", tests="foo/block"),
            "c": iso.Rule("c", scope="required", tests="foo/block", verdict="partial"),
            "d": iso.Rule("d", scope="review", tests="foo/block"),
            "e": iso.Rule("e", scope="excluded"),
            "24.2:2.version": iso.Rule("24.2:2.version", scope="required", verdict="pass"),
        }
        s = iso.evaluate(rules, {"foo"}, False)
        self.assertEqual((s["confirmed"], s["required"], s["pending"]), (1, 4, 1))
        self.assertEqual(s["progress_percent"], 20.0)
        self.assertIsNone(s["conformance_percent"])
        self.assertEqual(iso.evaluate(rules, {"foo"}, True)["confirmed"], 2)
        self.assertEqual(iso.evaluate(rules, None, False)["confirmed"], 0)
        for key in ("b", "c"):
            rules[key].verdict = "fail"
        rules["d"].scope = "excluded"
        self.assertEqual(iso.evaluate(rules, {"foo"}, True)["conformance_percent"], 50.0)

    def test_identifier_and_normalization_require_server_unicode_and_sql(self):
        rules = iso.index()
        iso.evidence(rules)
        for key in iso.XID | iso.NORMALIZATION:
            with self.subTest(key=key):
                case = {key: rules[key]}
                required = {witness.split("/")[0] for witness in rules[key].tests.split()}
                self.assertTrue(required)
                self.assertEqual(iso.evaluate(case, required, False)["confirmed"], 0)
                self.assertEqual(iso.evaluate(case, None, False, server_unicode_ok=True)["confirmed"], 0)
                for missing in required:
                    with self.assertRaises(ValueError):
                        iso.evaluate(case, required - {missing}, False, server_unicode_ok=True)
                self.assertEqual(iso.evaluate(case, required, False, server_unicode_ok=True)["confirmed"], 1)
                self.assertEqual(iso.evaluate(case, required, True)["confirmed"], 1)
        claims = {key: rules[key] for key in iso.UNICODE}
        self.assertEqual(iso.evaluate(claims, set(), False, server_unicode_ok=True)["confirmed"], 0)
        self.assertEqual(iso.evaluate(claims, set(), True)["confirmed"], 4)

    def test_isolation_wait_requires_checked_recovery(self):
        spec = (iso.ROOT / "test/specs/storage_conditional_ddl.spec.in").read_text()
        log = (iso.ROOT / "test/expected/storage_conditional_ddl.out").read_text()
        iso.check_isolation_wait(spec, log, "b_drop_wait")
        for invalid in (log.replace("<waiting ...>", ""),
                        log.replace("step b_drop_wait: <... completed>", ""),
                        log.replace("step check_protected:", "step skipped:"),
                        log.replace("step check_protected:", "ERROR: failed\nstep check_protected:"),
                        log + log):
            with self.assertRaises(ValueError):
                iso.check_isolation_wait(spec, invalid, "b_drop_wait")
        with self.assertRaises(ValueError):
            iso.check_isolation_wait(spec, log, "b_missing")

    def test_log_rejects_wrong_server_missing_and_failed_tests(self):
        makefile = (iso.ROOT / "Makefile.pgxs").read_text().replace("\\\n", " ")
        log = "PostgreSQL 18.7\n"
        for suite in ("REGRESS", "ISOLATION"):
            names = re.search(r"^" + suite + r" = (.*)$", makefile, re.M)[1].split()
            log += "".join(f"ok {i} - {name} 20 ms\n" for i, name in enumerate(names, 1))
            log += f"# All {len(names)} tests passed.\n"
        taps = list((iso.ROOT / "test/t").glob("*.pl"))
        log += "".join(f"test/t/{t.name} .. ok\n" for t in taps)
        # Check fixed plans against the fixture even when no live TAP log
        # is available. The other six files use done_testing().
        plans = [int(count) for t in taps for count in
                 re.findall(r"^use Test::More tests => (\d+);$", t.read_text(), re.M)]
        self.assertEqual(8 + 84 + 52 + 86 + 10 + 19 + sum(plans), 427)
        log += f"Files={len(taps)}, Tests=427,  3 wallclock secs\nResult: PASS\n"
        self.assertIn("tap/004_session", iso.check_log(log, 18))
        self.assertIn("tap/006_isolation", iso.check_log(log, 18))
        self.assertIn("tap/007_enclosing", iso.check_log(log, 18))
        self.assertIn("tap/008_agents", iso.check_log(log, 18))
        for invalid in (log.replace("18.7", "19.0"), log + log,
                        *(log.replace("Tests=427,", f"Tests={n},") for n in (426, 428, 425, 424, 423, 422, 405, 404, 406, 403, 402, 401, 400, 399, 398, 397, 396, 298, 297, 299, 250, 249, 248, 247, 239, 238, 231, 230,
                            226, 225, 223, 222, 219, 209, 191, 196, 197, 206, 205, 185, 162, 251)),
                        log + "not ok 1\n",
                        log.replace("ok 2 - ", "ok 1 - ", 1), log + "ok 1 - bootstrap 20 ms\n",
                        log.replace("bootstrap", "swap_suite").replace("reference_integrity", "bootstrap")
                        .replace("swap_suite", "reference_integrity"),
                        log + "Result: FAIL\n", log.replace("Result: PASS", "Result: PASSING"),
                        log.replace("query_minimum", "query_wrong"), log.replace("004_session", "001_reference"),
                        log.replace("Result: PASS", "Result: FAIL"), log.replace(".. ok", ".. skipped")):
            with self.assertRaises(ValueError):
                iso.check_log(invalid, 18)

    def test_unicode_profiles(self):
        log = """PostgreSQL 18.7
Inputs SHA-256: digest
Unicode 16.0 normalization: 19965 corpus rows; 399300 comparisons per path
Unicode 16.0 identity: 275446 assigned scalars outside Part 1, all four forms
Unicode 16.0 full case mapping: 2981 points, 5962 comparisons per path
Unicode 16.0 decimal digits: 760 code points in four numeric positions
Unicode 16.0 XID: 2224126 lexer cases
Server Unicode 16.0, host ICU Unicode 16.0, extension ICU/Unicode/UCA/CLDR 76.1/16.0/16.0/46.0
UCS_BASIC vs ICU host: passed
CLDR 46 root: 204518 adjacent comparisons at tertiary strength
CLDR 46 identical: 204518 adjacent comparisons, 25199 tertiary ties, 20876 NFD differences
UCA 16.0 canonical equivalence: 59895 comparisons
Unicode suite complete"""
        iso.check_unicode(log, 18, "digest")
        for invalid in (log.replace("digest", "old"), log.replace("2224126", "7432"),
                        log.replace("76.1", "72.1"), log.replace("20876", "20875"), log[:-10]):
            with self.assertRaises(ValueError):
                iso.check_unicode(invalid, 18, "digest")
        private = log.replace("host ICU Unicode 16.0", "host ICU Unicode 15.0")
        iso.check_unicode(private, 18, "digest", bookworm_icu=True)
        with self.assertRaises(ValueError):
            iso.check_unicode(private, 18, "digest")
        for invalid in (log, private.replace("16.0/16.0", "15.0/16.0"),
                        private.replace("16.0/16.0", "16.0/15.0"), private.replace("46.0", "48.0"),
                        private.replace("host ICU Unicode 15.0", "host ICU Unicode 17.0"),
                        private.replace("CLDR 46 identical:", "skipped:")):
            with self.assertRaises(ValueError):
                iso.check_unicode(invalid, 18, "digest", bookworm_icu=True)
        server = log.partition("\nServer Unicode 16.0,")[0] + "\nServer Unicode suite complete"
        iso.check_unicode(server, 18, "digest", server_only=True)
        with self.assertRaises(ValueError):
            iso.check_unicode(server, 18, "digest", server_only=True, bookworm_icu=True)
        server19 = """PostgreSQL 19.0
Inputs SHA-256: digest
Unicode 17.0 normalization: 20034 corpus rows; 400680 comparisons per path
Unicode 17.0 identity: 280248 assigned scalars outside Part 1, all four forms
Unicode 17.0 full case mapping: 3037 points, 6074 comparisons per path
Unicode 17.0 decimal digits: 770 code points in four numeric positions
Unicode 17.0 XID: 2224126 lexer cases
Server Unicode suite complete"""
        iso.check_unicode(server19, 19, "digest", server_only=True)
        with self.assertRaises(ValueError):
            iso.check_unicode(server, 18, "digest")
        for invalid in (log, server.replace("digest", "old"), server.replace("2224126", "7432"),
                        server.replace("16.0", "17.0"), server + "\nUnicode suite complete",
                        server.replace("Server Unicode suite complete", ""),
                        server.replace("Unicode 16.0 XID:", "CLDR skipped\nUnicode 16.0 XID:")):
            with self.assertRaises(ValueError):
                iso.check_unicode(invalid, 18, "digest", server_only=True)


if __name__ == "__main__":
    unittest.main()
