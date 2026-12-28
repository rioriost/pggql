#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise the proof evidence checks without requiring a second compiler."""
import contextlib
import io
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree as ET

import check_pdd as pdd
from audit import declarations
from check_proofs import audit as audit_axioms, verify_sources
from check_sites import (alias_branch, alias_guard, case_guard, case_sources, certificates,
                         descriptor_guard, distinct_guard, distinct_tail,
                         exists_guard, exists_projection, frame_guard, guards, mandatory_guards,
                         path_guard, path_probe, private_guard, private_sources, recursive_forms, recursive_guards,
                         repeated_routes, session_guard, session_probe, site_form, slot_guard, slot_sources,
                         source_guard, source_probe, terminal_guard,
                         substitution_guard, syntax_parts, temporal_guard, temporal_probe, written_part)
from check_sql import (average_expectations, clock_expectations, exact_expectations,
                       expected_result, mantissa_expectations, octet_expectations,
                       operation_expectations)


class AuditTests(unittest.TestCase):
    def test_site_structure(self):
        expr = ET.fromstring("<rhs><opt><kw>TEST</kw><BNF/><repeat/></opt></rhs>")
        self.assertEqual(site_form(expr), "(.optional (.followed .terminal (.copies .child)))")
        choice = ET.fromstring("<rhs><alt><BNF/></alt><alt><kw/></alt></rhs>")
        self.assertEqual(site_form(choice), "(.either .child .terminal)")
        grammar = ET.fromstring("<root><def><rhs><BNF/></rhs></def>"
                               "<def><rhs><seeTheRules/></rhs></def></root>")
        self.assertEqual(list(guards(grammar, [("1", "1"), ("2", "opaque")])),
                         ["#guard checkSite .child [1] -- 1"])
        for rows in ([("1", "1")], [("1", "1"), ("2", "0")], [("1", "1"), ("1", "opaque")],
                     [("1", "opaque"), ("2", "opaque")], [("1", "1 3"), ("2", "opaque")]):
            with self.assertRaises(ValueError):
                list(guards(grammar, rows))
        with self.assertRaises(ValueError):
            site_form(ET.fromstring("<rhs><repeat/></rhs>"))

    def test_recursive_sites(self):
        xml = ET.fromstring(
            '<root><def name="opaqueName"><rhs><seeTheRules/></rhs></def>'
            '<def name="cycle"><rhs><BNF name="cycle"/></rhs></def>'
            '<def name="caller"><rhs><BNF name="opaqueName"/><repeat/></rhs></def>'
            '<def name="leaf"><rhs><opt><BNF name="cycle"/></opt></rhs></def></root>')
        forms = recursive_forms(xml)
        self.assertEqual(certificates(forms, False), [None, None, None, "0"])
        self.assertEqual(certificates(forms, True), ["0", None, "000", "0"])
        rows = [("1", "opaque"), ("2", ""), ("3", "1 2"), ("4", "0")]
        source, totals = recursive_guards(xml, rows)
        self.assertEqual(totals, (1, 3, 2, 0, 2))
        self.assertNotIn("opaqueName", source)
        self.assertIn("boundaryCheck", source)
        with self.assertRaises(ValueError):
            recursive_guards(xml, rows[:2] + [("3", "1")] + rows[3:])
        xml[2][0][0].set("name", "missing")
        with self.assertRaises(ValueError):
            recursive_forms(xml)
        xml[1].set("name", "leaf")
        with self.assertRaises(ValueError):
            recursive_forms(xml)

    def test_lexical_projection(self):
        grammar = ET.fromstring(
            '<root><def name="hidden"><rhs><terminalsymbol>9</terminalsymbol>'
            '<terminalsymbol>E</terminalsymbol><kw>untrusted</kw>'
            '<terminalsymbol>untrusted</terminalsymbol></rhs></def></root>')
        rows = [("1", "0")]
        script, _ = recursive_guards(grammar, rows)
        self.assertIn('(.literal "9")', script)
        self.assertIn('(.literal "E")', script)
        self.assertNotIn("untrusted", script)
        with self.assertRaisesRegex(ValueError, "lexical ordinal"):
            recursive_guards(grammar, rows, lexical=True)

    def test_mandatory_routes(self):
        grammar = ET.fromstring(
            '<root><def name="parent"><rhs><BNF name="x"/><BNF name="x"/>'
            '<BNF name="opt"/></rhs></def><def name="x"><rhs><kw/></rhs></def>'
            '<def name="opt"><rhs><kw/></rhs></def>'
            '<def name="external"><rhs><seeTheRules/></rhs></def></root>')
        rows = [("1:BNF1", "required", "2", "other"), ("1:BNF2", "required", "0", "other"),
                ("1:BNF3", "excluded", "0", "other"), ("1:BNF4", "required", "opaque", "opaque")]
        entries = [dict(path="1/2", kind="case", slots="ir")]
        script, totals = mandatory_guards(grammar, rows, entries)
        self.assertEqual(totals, (0, 2, 1, 2, 1, 0, 1))
        self.assertIn("checkRequired 0 (some false) [1, 1, 2] [1, 1, 2]", script)
        self.assertIn("checkRequired 3 none [] []", script)
        self.assertIn("checkDeclaredRoute [0, 1] true false false false false", script)
        self.assertNotIn("#guard checkRequired 2 ", script)
        for bad in (rows[:-1], rows + rows[:1], rows[:-1] + [("1:BNF4", "required", "1", "unary")]):
            with self.assertRaises(ValueError):
                mandatory_guards(grammar, bad, entries)
        with self.assertRaises(ValueError):
            mandatory_guards(grammar, rows, [dict(path="1/3")])

    def test_repeated_steps(self):
        grammar = ET.fromstring(
            '<root><def name="a"><rhs><BNF name="b"/><BNF name="b"/></rhs></def>'
            '<def name="b"><rhs><BNF name="c"/><BNF name="c"/></rhs></def>'
            '<def name="c"><rhs><kw/></rhs></def></root>')
        paths = [dict(path="1/2/3"), dict(path="1/2"), dict(path="1")]
        patterns, rows, choices = repeated_routes(grammar, paths)
        self.assertEqual(patterns, {(1, 2): 2, (2, 3): 1})
        self.assertEqual((rows, choices), (2, 6))
        with self.assertRaisesRegex(ValueError, "direct expansion"):
            repeated_routes(grammar, [dict(path="1/3")])

    def test_written_supplement(self):
        ids = {"a": 643, "b": 644, "c": 805, "m": 668, "e": 669}
        a, b, c, m, e = [f'<BNF name="{x}"/>' for x in "abcme"]
        alternatives = f"<alt>{a}</alt><alt>{b}</alt>"
        exponent = f"{m}<terminalsymbol>E</terminalsymbol>{e}"

        def check(n, body, end="<seeTheRules/>"):
            return written_part(ET.fromstring(f"<rhs>{body}{end}</rhs>"), ids, n)

        self.assertEqual(check(640, alternatives), "(.choice (.named 642) (.named 643))")
        self.assertEqual(check(644, c + c), "(.sequence (.named 804) (.named 804))")
        self.assertIn('(.literal "E")', check(667, exponent))
        for n, body in [(640, a + b), (640, alternatives.replace(b, a)),
                        (640, alternatives + "<alt/>"), (644, c), (644, c + b),
                        (644, c + c + c), (667, exponent.replace(">E<", ">+<")),
                        (667, exponent.replace(m, e))]:
            with self.assertRaises(ValueError):
                check(n, body)
        for marker in ("", "<seeTheRules/><seeTheRules/>", "<seeTheRules><alt/></seeTheRules>"):
            with self.assertRaises(ValueError):
                check(644, c + c, marker)

    def test_exists_observations(self):
        args = ["0" * 32, "1," * 56, "0," * 392]
        self.assertIn("ExistsWindow.threshold", exists_guard(*args))
        for i in range(3):
            for invalid in (args[i][:-1], args[i] + args[i], args[i].replace(args[i][0], '"')):
                with self.assertRaises(ValueError):
                    exists_guard(*args[:i], invalid, *args[i + 1:])
        for n in (-1, 2**63, 10**19):
            with self.assertRaises(ValueError):
                exists_guard(args[0], f"{n}," + "1," * 55, args[2])

    def test_exists_projection(self):
        src = Path(__file__).resolve().parents[1] / "src/query"
        query, plan = [(src / name).read_text() for name in ("query.h", "plan_domain.h")]
        self.assertIn("complete_distinct_match", exists_projection(query, plan))
        for bad in (query + query, query.replace("has_scalar_where;", "other;"),
                    query.replace("request_semantics;", "other;")):
            with self.assertRaises(ValueError):
                exists_projection(bad, plan)
        for bad in (plan + plan, plan.replace("complete_distinct_match", "other")):
            with self.assertRaises(ValueError):
                exists_projection(query, bad)

    def test_local_syntax(self):
        layouts = ["U-00100" * 7, "1-" * 6, "1" * 8]
        self.assertIn("placementSyntax", substitution_guard(*layouts))
        for i in range(3):
            for bad in (layouts[i][1:], layouts[i] * 2, layouts[i][:-1] + '"'):
                with self.assertRaises(ValueError):
                    substitution_guard(*layouts[:i], bad, *layouts[i + 1:])

    def test_parser_fragments(self):
        src = Path(__file__).resolve().parents[1] / "src/query"
        parser, decl = [(src / name).read_text() for name in ("parse.c", "query.h")]
        mode, order = syntax_parts(parser, decl)
        self.assertIn("parse_match_mode", mode)
        self.assertIn("gql_nulls_first", order)
        for bad in (parser + parser, parser.replace("parse_match_mode", "other"),
                    parser.replace('keyword(parser, "NULLS")', 'keyword(parser, "OTHER")')):
            with self.assertRaises(ValueError):
                syntax_parts(bad, decl)
        with self.assertRaises(ValueError):
            syntax_parts(parser, decl.replace("gql_path_requires_distinct_edges", "other"))

    def test_flag_sources(self):
        from check_sites import flag_sources
        query = Path(__file__).resolve().parents[1] / "src/query"
        observed = flag_sources(query)
        self.assertIn("source_positions[block]", observed["flag_functions.h"])
        self.assertIn("tuplestore_putvalues", observed["flag_output.h"])
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for file in ("parse.c", "utf8_domain.h"):
                (tmp / file).write_text((query / file).read_text())
            for file, target in (("utf8_domain.h", "utf8_position_advance("),
                                 ("parse.c", "set_parser_source("), ("parse.c", "source_position("),
                                 ("parse.c", "flag_feature_at("), ("parse.c", "flag_feature("),
                                 ("parse.c", "flag_unique_feature("), ("parse.c", "foreach(cell, flags)"),
                                 ("parse.c", "pg_gql_flag(PG_FUNCTION_ARGS)")):
                text = (query / file).read_text()
                for changed in (text.replace(target, "changed"), text + "\n" + text):
                    (tmp / file).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review flag source"):
                        flag_sources(tmp)
                (tmp / file).write_text(text)

    def test_flag_vectors(self):
        from check_sites import flag_guard
        positions = "1,;" * 7
        reports = "GA04@1,;" * 1029 + "!;"
        self.assertIn("flagReport", flag_guard(positions + "\n" + reports))
        for bad in (reports[8:], reports + ";", reports + "\n", '"' + reports[1:],
                    reports.replace("@1", "@-1")):
            with self.assertRaises(ValueError):
                flag_guard(positions + "\n" + bad)
        for bad in (positions[:-1], positions + ";", '"' + positions[1:]):
            with self.assertRaises(ValueError):
                flag_guard(bad + "\n" + reports)

    def test_declaration_sources(self):
        from check_sites import declaration_parts
        query = Path(__file__).resolve().parents[1] / "src/query"
        observed = declaration_parts(query)
        self.assertIn("compare_field_names", observed["field_loop.h"])
        self.assertIn("entry->last_element", observed["declaration_parser.h"])
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for file in ("parse.c", "descriptor_variant.h", "descriptor_fields.h", "descriptor_constructors.h", "variant_members.h"):
                (tmp / file).write_text((query / file).read_text())
            for file, target in (("descriptor_fields.h", "field_order("),
                                 ("descriptor_constructors.h", "gql_type_field("),
                                 ("parse.c", "parse_property_types("), ("parse.c", "compare_field_names("),
                                 ("parse.c", "GqlTypeTest "), ("descriptor_variant.h", "gql_type_variant(")):
                text = (query / file).read_text()
                for changed in (text.replace(target, "changed"), text + "\n" + text):
                    (tmp / file).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review declaration source"):
                        declaration_parts(tmp)
                (tmp / file).write_text(text)

    def test_declaration_observations(self):
        from check_sites import declaration_guard
        aliases = "INT:int4," * 30
        rows = "a:text1,é:bool0,;" * 424 + "!;"
        self.assertIn("propertyDescriptors", declaration_guard(aliases + "\n" + rows))
        for bad in (rows[:-2], rows + ";", rows + "\n", rows.replace("text1", "text2"),
                    '"' + rows[1:]):
            with self.assertRaises(ValueError):
                declaration_guard(aliases + "\n" + bad)
        for bad in (aliases[9:], aliases + ",", '"' + aliases[1:]):
            with self.assertRaises(ValueError):
                declaration_guard(bad + "\n" + rows)

    def test_probe_extraction(self):
        from check_sites import probe_parts
        src = Path(__file__).resolve().parents[1] / "src/query"
        observed = probe_parts(src)
        self.assertIn("gql_restore_evaluation", observed["probe_evaluation.h"])
        self.assertIn("gql_run_exists_values", observed["probe_pages.h"])
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for file in ("query.h", "execute.c", "request_dispatch.h"):
                (tmp / file).write_text((src / file).read_text())
            for file, target in (("query.h", "gql_capture_arg("), ("query.h", "gql_capture_width("),
                                 ("execute.c", "gql_run_exists_values("),
                                 ("execute.c", "pg_gql_run_initial_page_batches("),
                                 ("execute.c", "foreach(cell, fragments)"),
                                 ("request_dispatch.h", "request_dispatch_plan(")):
                text = (src / file).read_text()
                for changed in (text.replace(target, "changed"), text + "\n" + text):
                    (tmp / file).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review probe source"):
                        probe_parts(tmp)
                (tmp / file).write_text(text)

    def test_probe_guard(self):
        from check_sites import probe_guard
        parts = ["0" * 504, "1v;" * 70, "s:001;" * 162, "110:083;" * 128]
        self.assertIn("initialProbes", probe_guard("\n".join(parts)))
        for i, part in enumerate(parts):
            for bad in (part[:-1], part + part, part + "\n", '"' + part[1:]):
                with self.assertRaises(ValueError):
                    probe_guard("\n".join(parts[:i] + [bad] + parts[i+1:]))

    def test_sign_extraction(self):
        from check_sites import sign_parts
        src = Path(__file__).resolve().parents[1] / "src/query"
        observed = sign_parts(src)
        self.assertIn("numeric_precedence_step", observed["sign_order.h"])
        self.assertIn("compare_descriptor_children", observed["sign_order.h"])
        self.assertIn("exact_numeric_candidate", observed["sign_calls.h"])
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for file in ("query.h", "type_domain.h", "descriptor_inspection.h", "numeric_precision.h",
                         "descriptor_rank.h", "type_decision.h", "descriptor_children.h", "types.c", "property.c"):
                (tmp / file).write_text((src / file).read_text())
            for file, target in (("query.h", "GQL_TYPED_BOOL"),
                                 ("descriptor_rank.h", "precision_units("),
                                 ("type_decision.h", "numeric_precedence_step("),
                                 ("descriptor_children.h", "compare_descriptor_children("),
                                 ("types.c", "gql_type_precedence("),
                                 ("property.c", "exact_numeric_candidate("),
                                 ("property.c", "apply_property_sign(")):
                text = (src / file).read_text()
                for changed in (text.replace(target, "changed"), text + "\n" + text):
                    (tmp / file).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review sign"):
                        sign_parts(tmp)
                (tmp / file).write_text(text)

    def test_sign_observations(self):
        from check_sites import sign_guard
        signs = "1i-1:0;" * 718 + "2!2:22003;0r0:18;"
        self.assertIn("signExactProperty", sign_guard(signs))
        for bad in (signs[:-8], signs + signs, signs + "\n", '"' + signs[1:],
                    signs.replace("22003", "2200"), signs.replace("0r0", "0r-")):
            with self.assertRaises(ValueError):
                sign_guard(bad)

    def test_assignment_extraction(self):
        from check_sites import assignment_parts
        src = Path(__file__).resolve().parents[1] / "src/query"
        observed = assignment_parts(src)
        self.assertIn("assign_site(", observed["assignment_nodes.h"])
        self.assertIn("assign_leaf(", observed["assignment_nodes.h"])
        self.assertIn("assignment_take(", observed["assignment_nodes.h"])
        self.assertIn("assignment_site_count(", observed["assignment_nodes.h"])
        self.assertIn("assignment_branch_status(", observed["assignment_nodes.h"])
        self.assertIn("assignment_first_diagnostic(", observed["assignment_nodes.h"])
        self.assertIn("try_assignment(", observed["assignment_loop.h"])
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for file in ("assignment_word.h", "assignment_leaf.h", "assignment_retry.h", "assignment_site.h", "property.c"):
                (tmp / file).write_text((src / file).read_text())
            for file, target in (("assignment_word.h", "typedef struct AssignmentTree"),
                                 ("assignment_word.h", "assignment_word("),
                                 ("assignment_word.h", "assignment_take("),
                                 ("assignment_word.h", "assignment_site_count("),
                                 ("assignment_word.h", "assignment_branch_status("),
                                 ("assignment_word.h", "assignment_leaf_header_valid("),
                                 ("assignment_leaf.h", "assign_leaf("),
                                 ("assignment_retry.h", "assignment_child_visit("),
                                 ("assignment_retry.h", "assignment_child_status("),
                                 ("assignment_retry.h", "assignment_first_diagnostic("),
                                 ("assignment_site.h", "assign_site("),
                                 ("property.c", '#include "assignment_site.h"'),
                                 ("property.c", "pg_gql_assign_components("),
                                 ("property.c", "for (int pos = 0; pos < count;)")):
                text = (src / file).read_text()
                for changed in (text.replace(target, "changed"), text + "\n" + text):
                    (tmp / file).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review assignment"):
                        assignment_parts(tmp)
                (tmp / file).write_text(text)

    def test_assignment_observations(self):
        from check_sites import assignment_guard
        data = "0" * 2048 + "099" * 5184
        self.assertIn("checkedScan", assignment_guard(data))
        for bad in (data[:-1], data * 2, data + "\n", '"' + data[1:],
                    "2" + data[1:], data[:-3] + "599", data[:-2] + "29"):
            with self.assertRaises(ValueError):
                assignment_guard(bad)

    def test_cast_extraction(self):
        from check_sites import cast_parts
        src = Path(__file__).resolve().parents[1] / "src/query"
        observed = cast_parts(src)
        self.assertIn("pg_strncasecmp", observed["cast_scalar.h"])
        self.assertIn("gql_record_request_warning", observed["cast_resize.h"])
        self.assertIn("character_spaces", observed["cast_domain.h"])
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for file in ("character_domain.h", "property.c"):
                (tmp / file).write_text((src / file).read_text())
            for file, target in (("character_domain.h", "character_adjustment("),
                                 ("character_domain.h", "character_spaces("),
                                 ("character_domain.h", "character_suffix_fits("),
                                 ("property.c", "convert_property("),
                                 ("property.c", "eval_character_cast("),
                                 ("property.c", "n = pg_mbstrlen_with_len(data, bytes);")):
                text = (src / file).read_text()
                for changed in (text.replace(target, "changed"), text + "\n" + text):
                    (tmp / file).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review character cast"):
                        cast_parts(tmp)
                (tmp / file).write_text(text)

    def test_cast_observations(self):
        from check_sites import cast_guard
        data = "M" * 2148 + "S;" * 1259 + "W65.32.;"
        self.assertIn("requestBoolean", cast_guard(data))
        self.assertIn("requestText", cast_guard(data))
        for bad in (data[:-1], data * 2, data + "\n", '"' + data[1:],
                    "E" + data[1:], data.replace("W65.", "W65"), data.replace("W65.", "E65.")):
            with self.assertRaises(ValueError):
                cast_guard(bad)

    def test_set_extraction(self):
        from check_sites import set_parts
        src = Path(__file__).resolve().parents[1] / "src/query"
        observed = set_parts(src)
        self.assertIn("emit_set_domains(", observed["set_emit.h"])
        self.assertIn("gql_distinct_domains_compatible(", observed["set_domain.h"])
        self.assertIn("GQL_PROPERTY_FLOAT", observed["set_update.h"])
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for file in ("truth_domain.h", "property.c", "plan.c"):
                (tmp / file).write_text((src / file).read_text())
            for file, target in (("truth_domain.h", "typedef enum GqlDistinctScalarDomain"),
                                 ("truth_domain.h", "gql_distinct_domains_compatible("),
                                 ("plan.c", "emit_result_columns("),
                                 ("plan.c", "emit_set_domains("),
                                 ("property.c", "switch (scalar.kind)"),
                                 ("property.c", "pg_gql_distinct_scalar_domain_trans(")):
                text = (src / file).read_text()
                for changed in (text.replace(target, "changed"), text + "\n" + text):
                    (tmp / file).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review set guard"):
                        set_parts(tmp)
                (tmp / file).write_text(text)

    def test_set_observations(self):
        from check_sites import set_guard, set_template
        data = ["0" * 1296, "", set_template(["ARRAY[c2]"]), set_template(["c3"]),
                set_template(["ARRAY[c2]", "c3"])]
        self.assertIn("DistinctDomain.setCheck", set_guard(data))
        for changed in (data[:-1], data * 2, ["0" * 1295, *data[1:]], ['"' * 1296, *data[1:]],
                        [*data[:-1], data[-1].replace("has_l AND has_r", "has_l OR has_r")],
                        [*data[:-1], data[-1].replace("PARTITION BY ord", "")],
                        [*data[:-1], data[-1].replace("c3", "c2")]):
            with self.assertRaises(ValueError):
                set_guard(changed)

    def test_store_extraction(self):
        from check_sites import store_parts
        src = Path(__file__).resolve().parents[1] / "src/query"
        observed = store_parts(src)
        self.assertIn("typed_inputs.prior", observed["store_leaf.h"])
        self.assertIn("assigned.frames", observed["store_prior.h"])
        self.assertIn("assign_site(", observed["assignment_nodes.h"])
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for file in ("assignment_word.h", "assignment_leaf.h", "assignment_retry.h", "assignment_site.h", "property.c", "plan.c", "site_domain.h",
                         "character_domain.h", "constructor_checks.h", "query.h"):
                (tmp / file).write_text((src / file).read_text())
            for file, target in (("site_domain.h", "gql_list_keep("),
                                 ("character_domain.h", "character_adjustment("),
                                 ("plan.c", "emit_site_leaf("),
                                 ("plan.c", "if (site->prior)"),
                                 ("plan.c", "emit_site_null("),
                                 ("plan.c", "emit_slot_tags("),
                                 ("plan.c", "emit_slot_slice("),
                                 ("constructor_checks.h", "first_frame_column("),
                                 ("plan.c", "last_frame_leaf("),
                                 ("plan.c", "last_frame_column("),
                                 ("plan.c", "rebase_frame_fields("),
                                 ("constructor_checks.h", "list_frame_start("),
                                 ("plan.c", "fixed_frame_element("),
                                 ("plan.c", "element_tag("),
                                 ("plan.c", "mark_nullable_lists("),
                                 ("plan.c", "emit_site_choices("),
                                 ("plan.c", "emit_prior_stores("),
                                 ("plan.c", "emit_site_temporal("),
                                 ("plan.c", "emit_assigned_projection_slot(")):
                text = (src / file).read_text()
                for changed in (text.replace(target, "changed"), text + "\n" + text):
                    (tmp / file).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review prior store"):
                        store_parts(tmp)
                (tmp / file).write_text(text)

    def test_constructor_layout_observations(self):
        from check_sites import layout_guard
        data = "009900990099;" * 280
        self.assertIn("child.rebase child.first", layout_guard([data]))
        for changed in ([], [data, data], [data[1:]], [data + data],
                        ["5" + data[1:]], ['"' + data[1:]], ["0090" + data[4:]]):
            with self.assertRaisesRegex(ValueError, "invalid constructor layout"):
                layout_guard(changed)

    def test_fixed_planner_extraction(self):
        from check_fixed_cases import planner
        src = (Path(__file__).resolve().parents[1] / "src/query/plan.c").read_text()
        selected = planner(src)
        for name in ("last_frame_leaf", "last_frame_column", "merge_frame_fields", "fixed_frame_chain",
                     "primary_frame_width", "fixed_frame_padding", "emit_frame_padding", "emit_framed_store"):
            self.assertIn(name + "(", selected)
            with self.assertRaisesRegex(ValueError, "review fixed CASE"):
                planner(src.replace(name + "(", "changed("))
        with self.assertRaisesRegex(ValueError, "review fixed CASE"):
            planner(src + "\n" + selected)

    def test_fixed_planner_results(self):
        from check_fixed_cases import compare, compare_programs, template
        log = ["CASE|0|-1|N", "CASE|0|0|{0,0,0}", "CASE|0|1|{1,1,1,NULL}"]
        compare(log, ["SET", *log])
        for changed in (log * 2, log[1:], log[::-1], [*log[:2], "CASE|0|1|{1,1,1}"]):
            with self.assertRaisesRegex(ValueError, "CASE mismatch"):
                compare(log, changed)
        row = "2|0|12|01|33|01"
        sql = "2|0|12|" + template("12", "01", "33", "01")
        with self.assertRaisesRegex(ValueError, "incomplete fixed CASE"):
            compare_programs([sql], [row])
        for changed in (sql.replace("12|", "21|"), sql.replace(" = 1 THEN", " = 2 THEN"),
                        sql.replace("expected,0", "expected,1"), sql.replace("ARRAY[1]", "ARRAY[2]")):
            with self.assertRaisesRegex(ValueError, "unexpected fixed CASE"):
                compare_programs([changed] * 360, [row] * 360)

    def test_member_programs(self):
        from check_sites import member_template, member_fragments
        data = [member_template(i) for i in range(8)]
        self.assertEqual(member_fragments(data), data)
        for changed in (data[:-1], data * 2, data[::-1],
                        [data[0].replace("prior[3] <= 0", "prior[3] = 0"), *data[1:]],
                        [*data[:2], data[2].replace("< 0 THEN 1", "< 0 THEN 0"), *data[3:]],
                        [*data[:4], data[4].replace("IS NULL THEN 1", "IS NULL THEN 0"), *data[5:]]):
            with self.assertRaisesRegex(ValueError, "unexpected structured member"):
                member_fragments(changed)

    def test_member_results(self):
        from check_member_stores import compare, oracle
        rows = ["MEMBER|0|{0,0,0,0}", "MEMBER|1|22004"]
        compare(rows, ["SET", *rows])
        for changed in (rows[::-1], rows[:1], rows * 2, [rows[0], "MEMBER|1|2202F"]):
            with self.assertRaisesRegex(ValueError, "member mismatch"):
                compare(rows, changed)
        row = "{0,0,0,0}|{NULL,NULL,NULL,NULL}|0|7|{0,0,0,0}"
        for changed in ([], [row] * 1984, [row.replace("NULL", "NULL'")], [row.replace("|7|", "|8|")]):
            with self.assertRaisesRegex(ValueError, "incomplete member|invalid structured member"):
                oracle(changed)

    def test_store_observations(self):
        from check_sites import store_guard, prior_template, slice_templates
        data = ["0--;B;D;F;G;420;" + "2--;" * 4090, "nn-;" * 5632,
                *slice_templates(), *(prior_template(n) for n in range(4))]
        self.assertIn("StoreStage.physical", store_guard(data))
        for changed in (data[:-1], data * 2, [data[0][1:], *data[1:]], ['";' * 4096, *data[1:]],
                        [data[0], data[1][1:], *data[2:]], [data[0], '"n-;' * 5632, *data[2:]],
                        [*data[:2], data[2].replace("f[2]", "f[1]"), *data[3:]],
                        [*data[:3], data[3].replace("< 0", "= 0"), *data[4:]],
                        [*data[:4], data[4].replace("||", "+"), *data[5:]],
                        [*data[:-1], data[-1].replace("prior[1]", "prior[2]")],
                        [*data[:-1], data[-1].replace("<= 0", "= 0")],
                        [*data[:-1], data[-1].replace("< 0 THEN 1", "< 0 THEN 0")],
                        [*data[:-1], data[-1].replace("tags", "frames")]):
            with self.assertRaises(ValueError):
                store_guard(changed)

    def test_slot_slice_log(self):
        from check_slot_slices import compare
        rows = ["SLOT|0|{-1}|N", "SLOT|1|{0}|{}", "SLOT|2|{1}|{NULL}"]
        compare(rows, ["server started", *rows, "server stopped"])
        for bad in (rows[:-1], rows * 2, rows[::-1], [rows[0].replace("N", "{}"), *rows[1:]],
                    [rows[0], rows[1].replace("{0}", "{-1}"), rows[2]]):
            with self.assertRaises(ValueError):
                compare(rows, bad)

    def test_slot_slice_input(self):
        from check_slot_slices import emit, oracle
        for bad in ("{NULL,1}';", "{1}", "{NULL,NULL,1}", "{,1}"):
            with self.assertRaisesRegex(ValueError, "invalid slot vector"):
                oracle([f"1|0|1|0|{bad}|{{1}}|{{NULL}}"])
        with self.assertRaisesRegex(ValueError, "incomplete slice trials"):
            oracle(["1|0|1|0|{NULL,1}|{1}|{NULL}"])
        with self.assertRaisesRegex(ValueError, "incomplete slice fragments"):
            list(emit({}, {(1, 0, 1, 0): [(0, "{NULL,1}")]}))

    def test_exit_observations(self):
        from check_sites import exit_guard
        data = "0A1L2H0D" * 1024
        self.assertIn("exitBarrier", exit_guard(data))
        for bad in (data[:-1], data * 2, "3A" + data[2:], "0M" + data[2:], '0"' + data[2:]):
            with self.assertRaises(ValueError):
                exit_guard(bad)

    def test_exit_routes(self):
        from check_sites import gap_clauses, exit_routes
        tests = {"-": [5, 7, 9], "or": [6, 7, 9], "ot": [5, 8, 9], "result": [5, 7, 10],
                 "or ot": [6, 8, 9], "or result": [6, 7, 10], "ot result": [5, 8, 10],
                 "or ot result": [6, 8, 10]}
        for absent, expected in tests.items():
            self.assertEqual(gap_clauses(absent), expected)
        for bad in ("", " ", "or or", "ot or", "ir", "ot  result", "or "):
            with self.assertRaises(ValueError):
                gap_clauses(bad)
        rows = [{"outer": 1, "direction": "output", "absent": "or ot"}, {"direction": "input"}]
        grammar = ET.fromstring("<root><def><rhs><BNF/></rhs></def></root>")
        code = exit_routes(grammar, rows)
        self.assertEqual(code.count("#guard checkExitRoute"), 1)
        self.assertIn("⟨⟨none,none⟩,some .integer⟩ [6, 8, 9]", code)
        with self.assertRaises(ValueError):
            exit_routes(ET.fromstring("<root><def><rhs><seeTheRules/></rhs></def></root>"), rows)

    def test_property_trace(self):
        from check_sites import property_guard
        samples = ["1" * 100, "3" * 15625, "0" * 2560, "1" * 512, "0" * 1600, "1" * 128,
                   "1" * 12288, "1" * 8192]
        guard = property_guard("\n".join(samples))
        for name in ("propertyFits", "propertyWalk", "PropertyNode.consistent",
                     "PropertyNode.matchesLabels", "PropertyNode.covers", "normalizeEnds", "nodeStep",
                     "PropertyEdge.scanPair", "StoredEdge.scan"):
            self.assertIn(name, guard)
        for i, part in enumerate(samples):
            for bad in (part[:-1], part + "0", '"' + part[1:], "4" + part[1:]):
                fields = samples.copy()
                fields[i] = bad
                with self.assertRaises(ValueError):
                    property_guard("\n".join(fields))

    def test_correlated_inputs(self):
        from check_sites import correlation_parts
        query = Path(__file__).resolve().parents[1] / "src/query"
        sections = correlation_parts(query)
        self.assertIn("bind_cached_child_input", sections["correlation_load.h"])
        self.assertIn("bind_child_record", sections["correlation_functions.h"])
        self.assertIn("resolve_predicate_internal", sections["correlation_scope.h"])
        self.assertIn("select_input_column", sections["ambient_path.h"])

    def test_child_record_sources(self):
        from check_sites import correlation_parts
        query = Path(__file__).resolve().parents[1] / "src/query"
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for name in ("query.h", "working_types.h", "descriptor_defaults.h", "plan.c",
                         "child_records.h", "cached_child_input.h"):
                (tmp / name).write_text((query / name).read_text())
            self.assertEqual(correlation_parts(tmp), correlation_parts(query))
            for name, needle in (("plan.c", '#include "child_records.h"'),
                                 ("plan.c", '#include "cached_child_input.h"'),
                                 ("cached_child_input.h", "bind_cached_child_input("),
                                 ("child_records.h", "return_record("),
                                 ("child_records.h", "bind_child_record("),
                                 ("child_records.h", "amended_row_types(")):
                src = (query / name).read_text()
                for changed in (src.replace(needle, "missing"), src + "\n" + src):
                    (tmp / name).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review correlation"):
                        correlation_parts(tmp)
                (tmp / name).write_text(src)

    def test_correlated_trace_sizes(self):
        from check_sites import correlation_guard
        fields = ["1" * 16, "L1" * 1152, "-01" * 170 + "45"]
        self.assertIn("scopedReads", correlation_guard("\n".join(fields)))
        for i, old in enumerate(fields):
            for bad in (old[:-1], old + old, '"' + old[1:]):
                vector = fields.copy()
                vector[i] = bad
                with self.assertRaises(ValueError):
                    correlation_guard("\n".join(vector))

    def test_binding_constructor_sources(self):
        from check_sites import binding_parts
        query = Path(__file__).resolve().parents[1] / "src/query"
        actual = binding_parts(query)
        self.assertIn("return init_value_type(type, family, nullable);", actual)
        self.assertIn("list_sort(sorted, field_order);", actual)
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            for name in ("types.c", "query.h", "working_types.h", "working_state.h",
                         "descriptor_constructors.h", "descriptor_fields.h", "record_constructor.h",
                         "working_records.h"):
                (tmp / name).write_text((query / name).read_text())
            self.assertEqual(binding_parts(tmp), actual)
            for name, needle in (("types.c", '#include "record_constructor.h"'),
                                 ("types.c", '#include "descriptor_constructors.h"'),
                                 ("record_constructor.h", "gql_record_type("),
                                 ("types.c", '#include "working_records.h"'),
                                 ("working_records.h", "select_record_fields("),
                                 ("working_records.h", "gql_amend_record_type("),
                                 ("working_state.h", "gql_record_merge_step("),
                                 ("working_state.h", "gql_amended_nullable("),
                                 ("descriptor_fields.h", "gql_closed_field_type("),
                                 ("descriptor_constructors.h", "init_value_type(")):
                src = (query / name).read_text()
                for changed in (src.replace(needle, "missing"), src + "\n" + src):
                    (tmp / name).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review binding"):
                        binding_parts(tmp)
                (tmp / name).write_text(src)

    def test_variant_sources(self):
        from check_type_variants import variant_parts
        query = Path(__file__).resolve().parents[1] / "src/query"
        self.assertIn("copy_nullable_descriptor(", variant_parts(query))
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            targets = {"query.h": "typedef struct GqlValueType",
                       "descriptor_constructors.h": "copy_nullable_descriptor(",
                       "descriptor_variant.h": "gql_type_variant(",
                       "variant_members.h": "nullable_union_members(",
                       "numeric_precision.h": "floating_scale(",
                       "working_types.h": "gql_material_row(",
                       "working_state.h": "gql_field_narrow(",
                       "descriptor_fields.h": "gql_closed_field_type(",
                       "projected_field_type.h": "gql_projected_field_type("}
            for name in targets:
                (tmp / name).write_text((query / name).read_text())
            self.assertEqual(variant_parts(tmp), variant_parts(query))
            for name, token in targets.items():
                source = (query / name).read_text()
                for invalid in (source.replace(token, "missing"), source + "\n" + source):
                    (tmp / name).write_text(invalid)
                    with self.assertRaisesRegex(ValueError, "review variant"):
                        variant_parts(tmp)
                (tmp / name).write_text(source)

    def test_variant_observations(self):
        from check_type_variants import variant_guard
        line = "z1(:)|z0(:)|z1(:);" * 256
        data = "\n".join([line] * 9)
        projected = "0" + "1" * 511
        guard = variant_guard(data + "\n" + projected)
        self.assertIn("#guard batch 8", guard)
        self.assertIn("#guard projectionBatch", guard)
        for invalid in (data + line, data[:-1], '"' + data[1:], data.replace("|", ";", 1)):
            with self.assertRaisesRegex(ValueError, "invalid descriptor variant"):
                variant_guard(invalid + "\n" + projected)
        for invalid in (projected[:-1], projected + "1", projected[:-1] + "x"):
            with self.assertRaisesRegex(ValueError, "invalid field projection"):
                variant_guard(data + "\n" + invalid)

    def test_literal_table_sources(self):
        from check_sites import literal_table_parts
        query = Path(__file__).resolve().parents[1] / "src/query"
        self.assertIn("table_literal_field(", literal_table_parts(query))
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            inputs = {"query.h": "#define GQL_DEFAULT_NULL_OID", "parse.c": "table_literal_field(",
                      "descriptor_constructors.h": "gql_null_static_type(", "numeric_precision.h": "floating_scale("}
            include = '#include "table_literal_field.h"'
            if include in (query / "parse.c").read_text():
                inputs.update({"parse.c": include, "table_literal_field.h": "table_literal_field("})
            for name in inputs:
                (tmp / name).write_text((query / name).read_text())
            self.assertEqual(literal_table_parts(tmp), literal_table_parts(query))
            for name, tag in inputs.items():
                source = (query / name).read_text()
                for changed in (source.replace(tag, "missing"), source + "\n" + source):
                    (tmp / name).write_text(changed)
                    with self.assertRaisesRegex(ValueError, "review literal table"):
                        literal_table_parts(tmp)
                (tmp / name).write_text(source)

    def test_literal_table_observations(self):
        from check_sites import literal_table_guard
        headings = "0:-|-|-|-|-|;" * 5394
        scales = "0|" * 16384
        self.assertIn("closedProbe t.2", literal_table_guard(headings + "\n" + scales))
        for bad in (headings[:-1], headings + "0:-|-|-|-|-|;", '"' + headings[1:]):
            with self.assertRaisesRegex(ValueError, "invalid literal table headings"):
                literal_table_guard(bad + "\n" + scales)
        for bad in (scales[:-1], scales + "0|", '"' + scales[1:]):
            with self.assertRaisesRegex(ValueError, "invalid literal field scales"):
                literal_table_guard(headings + "\n" + bad)

    def test_working_table_vectors(self):
        from check_sites import binding_guard
        layout = "00...00...00....;" + "!;" * 1759
        gate = "0" * 512
        width = "110100000"
        def observe(headings=layout, flags=gate, bounds=width):
            return binding_guard("\n".join((headings, flags, bounds)))
        self.assertIn("publishesWorking", observe())
        for bad in (layout[:-2], layout + "!;", "X" + layout[1:], ";" * 1760):
            with self.assertRaises(ValueError):
                observe(headings=bad)
        for bad in (gate + "1", gate[1:], '"' + gate[1:]):
            with self.assertRaises(ValueError):
                observe(flags=bad)
        with self.assertRaises(ValueError):
            observe(bounds=width[:-1])

    def test_closed_update_vectors(self):
        from check_sites import update_guard
        vector = "0.--------;" * 1023 + "12104.-2-1--4-;"
        self.assertIn("closedProbe", update_guard(vector))
        for bad in (vector[:-1], vector[1:], '"' + vector[1:], vector + "\n",
                    vector.replace("12104.", "121048."), vector.replace("1--4", "1--8")):
            with self.assertRaises(ValueError):
                update_guard(bad)

    def test_select_observations(self):
        from check_sites import select_guard
        vector = "01" * 118
        self.assertIn("selectFirstDistinct", select_guard(vector))
        for bad in (vector[:-1], "0" + vector, '"' + vector[1:], vector + "\n"):
            with self.assertRaises(ValueError):
                select_guard(bad)

    def test_select_fixture(self):
        from check_sites import select_fixture
        sql = (Path(__file__).resolve().parents[1] / "test/sql/query_select_distinct.sql").read_text()
        self.assertIn("selectLast", select_fixture(sql))
        for bad in (sql + sql, sql.replace("GROUP BY n ORDER BY k", "ORDER BY k"),
                    sql.replace("{i:2,k:1}", "{i:1,k:1}")):
            with self.assertRaises(ValueError):
                select_fixture(bad)

    def test_case_source_checks(self):
        query = Path(__file__).resolve().parents[1] / "src/query"
        enums, bodies = case_sources(query)
        self.assertIn("GQL_SCALAR_CASE", enums)
        self.assertIn("compile_boolean_simple_case", bodies)
        self.assertIn("eval_boolean_simple_case", bodies)
        self.assertIn("expand_simple_case_condition", bodies)
        parser = (query / "parse.c").read_text()
        self.assertIn("find_let_binding", alias_branch(parser))
        for bad in (parser + parser, parser.replace("find_let_binding", "other"),
                    parser.replace("start.start = parser->start;", "start.start = parser->cursor;")):
            with self.assertRaises(ValueError):
                alias_branch(bad)

    def test_case_and_alias_vectors(self):
        words = "-N" * 1440
        self.assertIn("caseAdmitted", case_guard(words))
        for bad in (words[:-1], words + "XX", "NX" + words[2:], 'X"' + words[2:]):
            with self.assertRaises(ValueError):
                case_guard(bad)
        self.assertIn("returnedName", alias_guard("-" * 20))
        for bad in ("X" * 19, "K" * 21, "X" * 19 + '"'):
            with self.assertRaises(ValueError):
                alias_guard(bad)

    def test_session_trace(self):
        trace = ("1," * 400, "1" * 16, "GS04GS08/20," * 11)
        self.assertIn("SessionReset", session_guard(*trace))
        for i, field in enumerate(trace):
            for bad in ("", field[:-1], '"' + field[1:]):
                with self.assertRaises(ValueError):
                    session_guard(*trace[:i], bad, *trace[i+1:])

    def test_session_fragments(self):
        query = Path(__file__).resolve().parents[1] / "src/query"
        source = session_probe(query)
        for fragment in ("session_offset(", "gql_offset_pair(", "reset_session_characteristics(",
                         "GS04", "GS08", "GS16", "a.type == b.type"):
            self.assertIn(fragment, source)
        read = Path.read_text
        for needle in ("session_offset", "session_assignable", "GS09", "GS17", "GS18"):
            with patch.object(Path, "read_text", lambda p: read(p).replace(needle, "missing")):
                with self.assertRaises(ValueError):
                    session_probe(query)

    def test_packed_path_trace(self):
        trace = ("XXX1,2,3,4,5,", "ABC" * 512)
        self.assertIn("packedSlots", path_guard(*trace))
        for i, field in enumerate(trace):
            for bad in ("", field[:-1], '"' + field[1:]):
                with self.assertRaises(ValueError):
                    path_guard(*trace[:i], bad, *trace[i+1:])

    def test_path_assembly(self):
        query = Path(__file__).resolve().parents[1] / "src/query"
        element, packed = path_probe(query)
        self.assertIn("emit_element_id", element)
        self.assertIn("missing[indices[i]]", packed)
        read = Path.read_text
        for needle in ("int8out", "step % 2 = 1", "ORDER BY step", "graphid_check",
                       "pg_gql_packed_path_ids", "emit_element_id"):
            with patch.object(Path, "read_text", lambda p: read(p).replace(needle, "missing")):
                with self.assertRaises(ValueError):
                    path_probe(query)

    def test_temporal_sites(self):
        trace = ("1," * 7, "-" * 512, "0," * 256)
        self.assertIn("datetimeResult", temporal_guard(*trace))
        for i, field in enumerate(trace):
            for bad in ("", field[:-1], '"' + field[1:]):
                with self.assertRaises(ValueError):
                    temporal_guard(*trace[:i], bad, *trace[i+1:])
        query = Path(__file__).resolve().parents[1] / "src/query"
        self.assertIn("duration_family", temporal_probe(query))
        read = Path.read_text
        for needle in ("GQL_TYPED_ZONED_TIME", "datetime_arithmetic_type", "duration_family"):
            with patch.object(Path, "read_text", lambda p: read(p).replace(needle, "missing")):
                with self.assertRaises(ValueError):
                    temporal_probe(query)

    def test_clock_fixtures(self):
        fixtures = clock_expectations()
        self.assertEqual(len(fixtures), 72)
        def find(label, day):
            matches = [expected for (name, query), expected in fixtures.items()
                       if name == label and f"({day})::int" in query]
            self.assertEqual(len(matches), 1)
            return matches[0]
        shifted = find("clock timestamptz to timestamp 0 (some -30)", 0)
        self.assertIn("(-1)::int", shifted)
        self.assertIn("84600000000 microseconds", shifted)
        self.assertIn("-00:30", find("clock timestamp to timestamptz 0 none", 59))
        self.assertIn("+00:00", find("clock timestamptz to timestamptz 0 (some 0)", 59))

    def test_terminal_scalars(self):
        # Use small synthetic alphabets at the ordinals that terminal_guard
        # reads. The licensed grammar is checked separately by check_sites.py.
        tree = ET.Element("grammar")
        tree.extend(ET.Element("def", name=f"p{i}") for i in range(1, 815))
        alternatives = {
            772: (773, 814), 773: (774, 778, 783), 774: (775, 776),
            775: "ab", 776: "AB", 777: (779, 776, 775),
            778: (779, 782), 779: "01", 783: (784, 785),
        }
        for ordinal, atoms in alternatives.items():
            rhs = ET.SubElement(tree[ordinal - 1], "rhs")
            for atom in atoms:
                alt = ET.SubElement(rhs, "alt")
                if isinstance(atom, int):
                    ET.SubElement(alt, "BNF", name=f"p{atom}")
                else:
                    ET.SubElement(alt, "terminalsymbol").text = atom
        for ordinal in (782, 814):
            rhs = ET.SubElement(tree[ordinal - 1], "rhs")
            ET.SubElement(rhs, "seeTheRules")
        for ordinal, scalar, displayed in ((784, "0020", "\u00a0"), (785, "0021", "!")):
            rhs = ET.SubElement(tree[ordinal - 1], "rhs")
            ET.SubElement(rhs, "terminalsymbol", unicode=scalar).text = displayed

        self.assertIn("#guard ([32, 33] : List Nat) == (List.range 128).filter gqlSpecial",
                      terminal_guard(tree))
        # Misinterpreting the displayed NBSP as the actual space.
        atom = tree[783].find("rhs/terminalsymbol")
        atom.set("unicode", "00A0")
        with self.assertRaises(ValueError):
            terminal_guard(tree)
        atom.set("unicode", "0020")
        tree[772].find("rhs/alt/BNF").set("name", "p772")
        with self.assertRaises(ValueError):
            terminal_guard(tree)

    def test_escape_evidence(self):
        items = ("0,55296,57344,65536,", "0,55296,57344,1114112,", "1" * 256, "1," * 128)
        self.assertIn("escape_bands", source_guard(*items))
        for i, field in enumerate(items):
            for bad in ("", field[:-1], '"' + field[1:]):
                with self.assertRaises(ValueError):
                    source_guard(*items[:i], bad, *items[i+1:])
        query = Path(__file__).resolve().parents[1] / "src/query"
        self.assertIn("unicode_escape_step", source_probe(query))
        read = Path.read_text
        with patch.object(Path, "read_text", lambda p: read(p) + read(p)):
            with self.assertRaises(ValueError):
                source_probe(query)

    def test_private_trace(self):
        items = ("0" * 514, "\x01x," * 100, "1,2,")
        self.assertIn("visibleBindingName", private_guard(*items))
        for i, column in enumerate(items):
            for bad in ("", column[1:], '"' + column[1:]):
                with self.assertRaises(ValueError):
                    private_guard(*items[:i], bad, *items[i+1:])

    def test_slot_sources(self):
        query = Path(__file__).resolve().parents[1] / "src/query"
        source = slot_sources(query)
        self.assertIn("gql_closed_field_type(available, name)", source)
        self.assertIn("repalloc0_array", source)
        read = Path.read_text
        for needle in ("reserve_path_terms(", "next_order_column_name("):
            with patch.object(Path, "read_text", lambda p: read(p).replace(needle, "missing(")):
                with self.assertRaises(ValueError):
                    slot_sources(query)

    def test_slot_observations(self):
        columns = ("1," * 3072, "1," * 192)
        self.assertIn("orderNameScan", slot_guard(*columns))
        for i, column in enumerate(columns):
            for bad in (column[:-1], column + "1,", '"' + column[1:]):
                with self.assertRaises(ValueError):
                    slot_guard(*columns[:i], bad, *columns[i+1:])

    def test_private_sites(self):
        query = Path(__file__).resolve().parents[1] / "src/query"
        inventory = private_sources(query)
        self.assertIn("#define ORDER_NAME", inventory)
        self.assertIn("#define CALL_REFERENCE_NAME", inventory)
        self.assertIn('#define FOR_TABLE_NAME GQL_PRIVATE_PREFIX "for_table"', inventory)
        self.assertIn("graphType:ERASED_OPEN_GRAPH_TYPE", inventory)
        self.assertIn("anonymous:OWNER", inventory)
        self.assertIn("operand:CALL_REFERENCE:2", inventory)
        read = Path.read_text
        for needle in ("++parser->nyield_hidden", "++id)", "gql_visible_binding_name(",
                       "list_length(plan->order_inputs)", "while (select_output_alias", "foreach_current_index(cell)",
                       "list_length(capture->projections) + 1", '"call_reference%d"', '"for_table"',
                       "Leave this private name unmaterialized",
                       "binding_name_in_list(bound, prior_names)",
                       "binding_name_in_list(binding->name, parser->pattern_let_names)",
                       "producer->projections = list_make1(field)",
                       "gql_closed_field_type(available, name)",
                       "predicate->owner_position = expression_position(parser)",
                       "gql_closed_field_type(sites.sanitized, key)", '"owner%d"',
                       "if (gql_visible_binding_name(field->name))",
                       "query->is_select && query->ambient_query",
                       'fields = list_make1(gql_type_field(GQL_PRIVATE_PREFIX "exists"'):
            with patch.object(Path, "read_text", lambda p: read(p).replace(needle, "missing")):
                with self.assertRaises(ValueError):
                    private_sources(query)

    def test_descriptor_codes(self):
        walks, primary = "A" * 4096, "0" * 32
        observed = descriptor_guard(walks + primary)
        self.assertIn("descriptorWalk", observed)
        self.assertIn("primaryCode", observed)
        for bad in (walks + primary[:-1], walks + primary + "0",
                    walks[:-1] + "J" + primary, walks[:-1] + '"' + primary,
                    walks + primary[:-1] + "P", walks + primary[:-1] + "/"):
            with self.assertRaisesRegex(ValueError, "origin code"):
                descriptor_guard(bad)

    def test_distinct_evidence(self):
        domains, memory, equality = "0" * 25, "A" * 25, "1" * 4
        self.assertIn("x.remember y", distinct_guard(domains, memory, equality))
        for field in range(3):
            for change in (lambda s: s[1:], lambda s: s + "0", lambda s: s[:-1] + '"'):
                args = [domains, memory, equality]
                args[field] = change(args[field])
                with self.assertRaises(ValueError):
                    distinct_guard(*args)

    def test_distinct_extraction(self):
        src = (Path(__file__).resolve().parents[1] / "src/query/property.c").read_text()
        tail = distinct_tail(src)
        self.assertIn("PG_RETURN_INT32(", tail)
        for bad in (src + src, src.replace(tail, ""), src.replace(tail, "return 1;\n" + tail),
                    src.replace("GQL_STATUS_VALUES_NOT_COMPARABLE", "OTHER_ERROR")):
            with self.assertRaises(ValueError):
                distinct_tail(bad)

    def test_frame_evidence(self):
        self.assertIn("nestedReturn", frame_guard("0,65536,", "A" * 432))
        for order in ("", "65536,0,", "0,0,", "131072,", "-1,", "0,1"):
            with self.assertRaises(ValueError):
                frame_guard(order, "R" * 432)
        for vector in ("A" * 431, "S" * 432, "A" * 431 + '"'):
            with self.assertRaises(ValueError):
                frame_guard("0,65536,", vector)

    def test_assignment_domains(self):
        cases = exact_expectations()
        self.assertEqual(len(cases), 142)
        self.assertEqual(sum(label.startswith("full-width") for label, _ in cases), 4)
        check = {label: result for (label, _), result in cases.items() if label.startswith("fixed")}
        self.assertEqual(check["fixed to integer true 8 -1280"], "('-128e-0'::numeric)::text")
        self.assertEqual(check["fixed to integer true 8 1280"], "'22003'")
        self.assertEqual(check["fixed to integer false 8 -10"], "'22003'")
        self.assertEqual(check["fixed to integer true 8 15"], "'22003'")

    def test_average_rounding(self):
        cases = average_expectations()
        self.assertEqual(len(cases), 1323)
        self.assertEqual(cases["-2001 2 2"][1], "('-1001e-2'::numeric)::text")
        self.assertEqual(cases["2001 2 2"][1], "('1001e-2'::numeric)::text")
        self.assertEqual(cases["-1 3 16383"][1], "'22003'")
        self.assertEqual(cases["0 3 16383"][1], "('0e-16383'::numeric)::text")

    def test_literal_and_quotient_statuses(self):
        cases = mantissa_expectations()
        for minus, bits in (("false", "7fefffffffffffff"), ("true", "ffefffffffffffff")):
            self.assertEqual(cases[f"mantissa raw 13 {minus}"][1], bits)
            for i in (14, 15):
                self.assertEqual(cases[f"mantissa raw {i} {minus}"][1], "42000")
            self.assertEqual(cases[f"mantissa divide 1 {minus}"][1], "22012")
            self.assertEqual(cases[f"mantissa divide 2 {minus}"][1], "22003")

    def test_exact_product_publication(self):
        cases = operation_expectations()
        for sign in ("false", "true"):
            self.assertEqual(cases[f"operation 8 * {sign}"][1], "22003")
        for i, nested, chain in ((1, "22012", "22012"), (8, "true", "22012"), (11, "22003", "22003")):
            self.assertEqual(cases[f"operation {i} nested"][1], nested)
            self.assertEqual(cases[f"operation {i} chain"][1], chain)
            self.assertEqual(cases[f"operation {i} guarded"][1], "true")
            self.assertIn("(v IS NULL)::text", cases[f"operation {i} guarded"][0])
        self.assertIn("(v IS NULL)::text", cases["operation 8 nested"][0])

    def test_octet_null_length(self):
        cases = octet_expectations()
        for i in range(6):
            for op in ("LEFT", "RIGHT"):
                for length, expected in (("NULL", "42000"), ("CAST(NULL AS INT)", "null")):
                    query, answer = cases[f"octet slice {i} {op} {length}"]
                    self.assertIn(f",{length}) AS v", query)
                    self.assertEqual(answer, expected)

    def test_direct_binary32_rounding(self):
        # These decimals collapse to one binary64 value but round to
        # opposite binary32 neighbors when converted in a single step.
        tie = "1.000000059604644775390625"
        above = "1.000000059604644775390626"
        self.assertEqual(float(tie), float(above))
        self.assertIn("'3f800000','3ff0000000000000'", expected_result(tie, 24))
        self.assertIn("'3f800001','3ff0000020000000'", expected_result(above, 24))
        self.assertIn("'bf800001','bff0000020000000'", expected_result("-" + above, 24))
        self.assertEqual(expected_result("1.4e-45", 24), "'22003'")
        self.assertEqual(expected_result(str((2**24 - 1) * 2**104 + 1), 24), "'22003'")

    def test_wrapped_axiom_rows(self):
        output = ("'PggqlFormal.first' depends on axioms: [propext,\n"
                  " Classical.choice, Quot.sound]\n"
                  "'PggqlFormal.second' does not depend on any axioms\n")
        with tempfile.TemporaryDirectory() as tmp, patch("check_proofs.subprocess.run") as run:
            path = Path(tmp) / "axioms.lean"
            path.write_text("#print axioms first\n#print axioms second\n")
            run.return_value.stdout = output
            with contextlib.redirect_stdout(io.StringIO()):
                audit_axioms(path)
            self.assertEqual(path.with_suffix(".log").read_text(), output)
            run.return_value.stdout = output.replace("Quot.sound", "unknown")
            with self.assertRaisesRegex(ValueError, "unapproved axiom"):
                audit_axioms(path)
            run.return_value.stdout = output + "unexpected diagnostic\n"
            with self.assertRaisesRegex(ValueError, "unexpected trailing"):
                audit_axioms(path)

    def test_stale_or_short_input(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            out = Path(tmp)
            declarations(out)
            verify_sources(out)
            for name in ("axioms.lean", "test-axioms.lean"):
                path = out / name
                source = path.read_text()
                for bad in ("-- stale\n" + source, re.sub(r"^#print axioms .*", "", source,
                                                            count=1, flags=re.M)):
                    path.write_text(bad)
                    with self.assertRaisesRegex(ValueError, "current sources"):
                        verify_sources(out)
                path.write_text(source)

    def test_replay_report(self):
        def row(name, module="PggqlFormal", kind="theorem"):
            return dict(name=name, user_name=name, module=module, kind=kind,
                        axioms=[], declared=True, extern=False, implemented_by=None)

        headers = [{"module": m} for m in pdd.MODULES]
        main, tests = row("PggqlFormal.a"), row("b", "PggqlFormalTests")
        definition = row("PggqlFormal.f", kind="def")
        projections = [dict(row(name), type=signature, axioms=list(axioms))
                       for name, (signature, axioms) in pdd.PROJECTIONS.items()]
        counts = {"PggqlFormal": {"theorem": 1 + len(projections), "def": 1},
                  "PggqlFormalTests": {"theorem": 1}}
        with tempfile.TemporaryDirectory() as tmp, patch.object(pdd, "EXPECTED", counts):
            out = Path(tmp)
            for name, script in zip(["a", "b"], pdd.MODULES.values()):
                (out / script).write_text("#print axioms " + name + "\n")
            base = headers + [main, tests, definition]
            end = [{"constants": 3 + len(projections)}]
            good = base + projections + end
            with contextlib.redirect_stdout(io.StringIO()):
                pdd.check(good, out)
            for i, projection in enumerate(projections):
                for change in (dict(axioms=["propext"]), dict(type="True"), dict(declared=False)):
                    changed = projections.copy()
                    changed[i] = {**projection, **change}
                    with self.assertRaisesRegex(ValueError, "unexpected proof projection"):
                        pdd.check(base + changed + end, out)
                with self.assertRaises(ValueError):
                    pdd.check(base + projections[:i] + projections[i + 1:] + end, out)
            for bad in (good[1:], good[:-1], good + headers,
                        headers + [main, tests, {"constants": 2}],
                        headers + [main, main, definition, {"constants": 3}]):
                with self.assertRaises(ValueError):
                    pdd.check(bad, out)
            for change in (dict(axioms=["sorryAx"]), dict(extern=True), dict(implemented_by="other"),
                           dict(user_name="wrong")):
                with self.assertRaises(ValueError):
                    pdd.check(headers + [{**main, **change}, *good[3:]], out)


if __name__ == "__main__":
    unittest.main()
