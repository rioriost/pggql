#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import unittest

from check_path_collector import parse_trace


TRACE = """\
NOTICE: PTRACE bind 0 0 0 1 1
NOTICE: PTRACE node 0 0 0 1
NOTICE: PTRACE bind 0 1 1 0 1
NOTICE: PTRACE edge 0 0 1 1 1
NOTICE: PTRACE bind 0 2 2 1 1
NOTICE: PTRACE node 0 1 2 1
NOTICE: PTRACE bind 0 3 3 0 1
NOTICE: PTRACE edge 0 1 3 3 1
NOTICE: PTRACE bind 0 4 4 1 1
NOTICE: PTRACE node 0 2 4 1
NOTICE: PTRACE end 0 5
NOTICE: PTRACE source 0 1 0
NOTICE: PTRACE source 1 1 0
NOTICE: PTRACE source 2 1 0
NOTICE: PTRACE source 3 1 0
NOTICE: PTRACE source 4 1 0
"""

REUSE = """\
NOTICE: PTRACE bind 0 0 0 1 0
NOTICE: PTRACE node 0 0 0 0
NOTICE: PTRACE bind 0 1 1 0 0
NOTICE: PTRACE edge 0 0 1 1 0
NOTICE: PTRACE bind 0 2 2 1 0
NOTICE: PTRACE node 0 1 2 0
NOTICE: PTRACE bind 1 0 3 1 0
NOTICE: PTRACE node 1 0 0 0
NOTICE: PTRACE bind 1 1 3 0 0
NOTICE: PTRACE bind 1 3 3 0 1
NOTICE: PTRACE edge 1 0 1 3 0
NOTICE: PTRACE bind 1 2 4 1 0
NOTICE: PTRACE node 1 1 2 0
NOTICE: PTRACE end 0 4
NOTICE: PTRACE source 0 0 0
NOTICE: PTRACE source 1 0 1
NOTICE: PTRACE source 2 0 0
NOTICE: PTRACE source 3 1 1
"""


class PathCollectorTests(unittest.TestCase):
    def test_observed_row(self):
        self.assertEqual(parse_trace(TRACE, "one"), ([0, 1, 2, 3, 4], (5, 0, 5)))

    def test_missing_or_unexpected_events_fail(self):
        for trace in (
            TRACE.replace("NOTICE: PTRACE bind 0 3 3 0 1\n", ""),
            TRACE.replace("NOTICE: PTRACE source 3 1 0\n", ""),
            TRACE + "NOTICE: PTRACE unsupported 1\n",
            TRACE.replace("NOTICE: PTRACE source 1 1 0", "NOTICE: PTRACE source 1 1 1"),
        ):
            with self.subTest(trace=trace), self.assertRaises(ValueError):
                parse_trace(trace, "one")

    def test_orientation_is_not_an_anonymous_path_role(self):
        self.assertEqual(parse_trace(REUSE, "reuse"), (None, (6, 1, 4)))
        with self.assertRaises(ValueError):
            parse_trace(REUSE.replace("NOTICE: PTRACE bind 1 3 3 0 1\n", ""), "reuse")


if __name__ == "__main__":
    unittest.main()
