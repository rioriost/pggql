#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import unittest

from check_exists_scope import decode_scope_trace, validate_observation
from check_sibling_exists import check_flag, public_rows, rename_emitted_alias
from test_exists_scope import fixture


class SiblingPublicTests(unittest.TestCase):
    def test_exact_bags(self):
        original = "ROW|first|true|false\nROW|second|false|true\n"
        swapped = "ROW|first|false|true\nROW|second|true|false\n"
        self.assertEqual(len(public_rows(original, "original")), 2)
        self.assertEqual(len(public_rows(swapped, "swapped")), 2)
        for invalid in (
            original.replace("ROW|second|false|true", ""),
            original + "ROW|first|true|false\n",
            original.replace("ROW|first|true|false", "ROW|first|NULL|false"),
            original.replace("ROW|first|true|false", "ROW|NULL_OR_UNKNOWN|true|false"),
            original.replace("ROW|first|true|false", "ROW|first|true|true"),
            swapped,
        ):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                public_rows(invalid, "original")

    def test_graph_aware_flags(self):
        check_flag("")
        check_flag("NOTICE:  PTRACE token 1 7 7\n")
        for flag in ("GA04|56\n", "GQ22|80\n"):
            with self.assertRaises(ValueError):
                check_flag(flag)

    def test_alias_rename_preserves_source_connections_and_scope(self):
        text = fixture()
        original = validate_observation(text, "")
        for emission, old, mapping, binding in ((0, "g7", 1, 7), (1, "g1", 2, 1)):
            with self.subTest(emission=emission):
                renamed = validate_observation(rename_emitted_alias(text, emission, old), "")
                self.assertEqual(renamed[0], original[0])
                self.assertEqual(renamed[3], original[3])
                self.assertEqual(dict(renamed[mapping])[binding], old + "_renamed")
                self.assertEqual(renamed[3 - mapping], original[3 - mapping])

    def test_single_scope_decoder_still_rejects_unexpected_name_event(self):
        text = fixture() + "\nNOTICE:  CTRACE name 0 g1"
        with self.assertRaisesRegex(ValueError, "unclassified scope event"):
            validate_observation(text, "")
        self.assertEqual(decode_scope_trace(text, binding_names=True)[3], [(0, "g1")])


if __name__ == "__main__":
    unittest.main()
