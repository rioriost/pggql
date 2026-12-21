#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reject stale, incomplete, or mismatched local WP reports."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

# Avoid resolving the unrelated coverage.py package under test runners.
spec = spec_from_file_location("wp_inventory", Path(__file__).with_name("coverage.py"))
wp = module_from_spec(spec)
spec.loader.exec_module(wp)


class ProofInputs(unittest.TestCase):
    def test_pointer_declarators(self):
        pairs = [
            "/* src/a.c:5:NF */ static sigjmp_buf (*frame (sigjmp_buf (*p)));",
            "/* src/a.c:6:NF */ static sigjmp_buf (*restore (void));",
            "/* src/a.c:7:NF */ static char *copy (void (*cb) (void));",
        ]
        self.assertEqual(wp.inventory(pairs), {
            ("src/a.c", "frame"): 5, ("src/a.c", "restore"): 6, ("src/a.c", "copy"): 7})
        with self.assertRaises(ValueError):
            wp.inventory([*pairs, pairs[0].replace(":5:", ":8:")])
        with self.assertRaises(ValueError):
            wp.inventory(["/* src/a.c:5:NF */ static sigjmp_buf (*broken);"])

    def test_distinct_functions_inside_report(self):
        with tempfile.TemporaryDirectory() as work, patch.object(wp, "ROOT", Path(work).resolve()):
            (wp.ROOT / "Makefile").write_text("\ntest-frama-c:\n\t-wp-fct f formal/frama-c/a.c\n\n")
            src = wp.ROOT / "formal/frama-c/a.c"
            src.parent.mkdir(parents=True)
            src.write_text("static int f(void) {return 1;}\n")
            stamp = "WP inputs SHA-256: " + wp.proof_fingerprint() + "\n"
            annotation = "[rte:annot] annotating function f\n"
            goal = "[wp] [Qed] Goal typed_f_ensures : Valid (1ms)\n"
            summary = "[wp] Proved goals: 1 / 1\n"
            entries = {("src/a.c", "f"): 1}
            good = stamp + annotation + goal + summary + stamp
            self.assertEqual(wp.contracts(good, entries), {"f"})
            rte = goal.replace("_ensures", "_assert_rte_mem_access")
            complete = good.replace(goal, goal + rte).replace("1 / 1", "2 / 2")
            self.assertEqual(wp.contracts(complete, entries), {"f"})
            for bad in (stamp + annotation + annotation + goal + summary + stamp,
                        stamp + annotation + annotation.replace(" f\n", " f_0\n") + goal + summary + stamp,
                        annotation + stamp + goal + summary + stamp,
                        stamp + annotation + summary + stamp + goal,
                        complete.replace(rte, ""),
                        complete.replace(rte, goal),
                        complete.replace(rte, rte.replace("Valid", "Unknown")),
                        complete.replace(rte, rte.replace("Valid", "Validating")),
                        good.replace(summary, summary + "[wp] Proved goals: incomplete\n"),
                        good.replace("1 / 1", "1 / 2")):
                with self.subTest(log=bad), self.assertRaises(ValueError):
                    wp.contracts(bad, entries)
            with self.assertRaises(ValueError):
                wp.contracts(good, {**entries, ("src/b.c", "f"): 2})

    def test_partitioned_postconditions(self):
        for name, source, cases, partition in (
            ("character_suffix_fits", "character_domain.h", ("strict", "truncate"), "strict_truncate"),
            ("qualifies_length", "shortest_qualification.h",
             ("qualified", "unconditional"), "qualified_unconditional"),
            ("add_native_reference_domain", "native_reference_domain.h",
             ("incompatible_oid", "matching_oid"), "incompatible_oid"),
            ("bind_cached_child_input", "cached_child_input.h",
             ("different_prefix", "matching_prefix"), "different_prefix_matching"),
            ("gql_type_variant", "descriptor_variant.h", ("same", "copy"), "copy_same"),
            ("table_projection_skip_metadata", "table_projection_metadata.h",
             ("keep_public", "other_string", "omit_metadata"), "keep_public_omit"),
        ):
            with self.subTest(function=name), tempfile.TemporaryDirectory() as work, \
                    patch.object(wp, "ROOT", Path(work)), \
                    patch.object(wp, "check_fingerprint", side_effect=lambda log: log):
                entries = {(f"src/query/{source}", name): 87}
                (wp.ROOT / "Makefile").write_text(f"\t-wp-fct {name}\n")
                report = f"[rte:annot] annotating function {name}\n"
                suffixes = [f"{case}_ensures" for case in cases]
                suffixes.extend((f"complete_{partition}", f"disjoint_{partition}"))
                for suffix in suffixes:
                    report += f"[wp] [Qed] Goal typed_{name}_{suffix} : Valid\n"
                report += f"[wp] Proved goals: {len(suffixes)} / {len(suffixes)}\n"
                self.assertEqual(wp.contracts(report, entries), {name})
                for row in report.splitlines():
                    if "Goal" in row:
                        wrong = row.replace(name, name + "_other")
                        with self.subTest(row=row), self.assertRaises(ValueError):
                            wp.contracts(report.replace(row, wrong), entries)

    def test_inputs(self):
        with tempfile.TemporaryDirectory() as work, patch.object(wp, "ROOT", Path(work).resolve()):
            base = wp.ROOT / "formal/frama-c"
            base.mkdir(parents=True)
            make = wp.ROOT / "Makefile"
            make.write_text("\ntest-frama-c:\n\t-wp-fct f formal/frama-c/a.c\n\n")
            unit = base / "a.c"
            header = base / "one.h"
            child = base / "two.h"
            unit.write_text('#include "one.h"\n')
            header.write_text('#include "two.h"\n')
            child.write_text("static int f(void) {return 1;}\n")
            stamp = "WP inputs SHA-256: " + wp.proof_fingerprint() + "\n"
            score = "[wp] Proved goals: 1 / 1\n"
            good = stamp + score + stamp
            wp.check_fingerprint(good)
            for bad in (stamp + score, score + stamp, score + stamp * 2, stamp * 2 + score, good * 2):
                with self.assertRaises(ValueError):
                    wp.check_fingerprint(bad)
            for path in (make, unit, header, child):
                old = path.read_text()
                path.write_text(old.replace("fct f", "fct g") if path == make else old + "/* changed */\n")
                with self.assertRaises(ValueError):
                    wp.check_fingerprint(good)
                path.write_text(old)


if __name__ == "__main__":
    unittest.main()
