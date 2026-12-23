#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import unittest

from check_path_collector import parse_trace


TRACE = """\
NOTICE: PTRACE bind 0 0 0 1 1
NOTICE: PTRACE node 0 0 0 1
NOTICE: PTRACE bind 0 1 1 0 1
NOTICE: PTRACE edge 0 0 1 1 1 0
NOTICE: PTRACE bind 0 2 2 1 1
NOTICE: PTRACE node 0 1 2 1
NOTICE: PTRACE bind 0 3 3 0 1
NOTICE: PTRACE edge 0 1 3 3 1 0
NOTICE: PTRACE bind 0 4 4 1 1
NOTICE: PTRACE node 0 2 4 1
NOTICE: PTRACE end 0 5
NOTICE: PTRACE relations collector_graph.nodes collector_graph.edges
NOTICE: PTRACE source 0 1 0
NOTICE: PTRACE rendered 0 collector_graph.nodes AS a0
NOTICE: PTRACE source 1 1 0
NOTICE: PTRACE rendered 1 collector_graph.edges AS a1
NOTICE: PTRACE source 2 1 0
NOTICE: PTRACE rendered 2 collector_graph.nodes AS a2
NOTICE: PTRACE source 3 1 0
NOTICE: PTRACE rendered 3 collector_graph.edges AS a3
NOTICE: PTRACE source 4 1 0
NOTICE: PTRACE rendered 4 collector_graph.nodes AS a4
NOTICE: PTRACE connection 0 0 1 1 0 2 a1.source OPERATOR(gql.=) a0.id AND a1.target OPERATOR(gql.=) a2.id
NOTICE: PTRACE connection 0 1 3 3 2 4 a3.source OPERATOR(gql.=) a2.id AND a3.target OPERATOR(gql.=) a4.id
"""

REUSE = """\
NOTICE: PTRACE bind 0 0 0 1 0
NOTICE: PTRACE node 0 0 0 0
NOTICE: PTRACE bind 0 1 1 0 0
NOTICE: PTRACE edge 0 0 1 1 0 2
NOTICE: PTRACE bind 0 2 2 1 0
NOTICE: PTRACE node 0 1 2 0
NOTICE: PTRACE bind 1 0 3 1 0
NOTICE: PTRACE node 1 0 0 0
NOTICE: PTRACE bind 1 1 3 0 0
NOTICE: PTRACE bind 1 3 3 0 1
NOTICE: PTRACE edge 1 0 1 3 0 2
NOTICE: PTRACE bind 1 2 4 1 0
NOTICE: PTRACE node 1 1 2 0
NOTICE: PTRACE end 0 4
NOTICE: PTRACE relations collector_graph.nodes collector_graph.edges
NOTICE: PTRACE source 0 0 0
NOTICE: PTRACE rendered 0 collector_graph.nodes AS a0
NOTICE: PTRACE source 1 0 1
NOTICE: PTRACE rendered 1 (SELECT * FROM collector_graph.edges UNION ALL SELECT * FROM collector_graph.edges) AS a1
NOTICE: PTRACE source 2 0 0
NOTICE: PTRACE rendered 2 collector_graph.nodes AS a2
NOTICE: PTRACE source 3 1 1
NOTICE: PTRACE rendered 3 (SELECT * FROM collector_graph.edges UNION ALL SELECT * FROM collector_graph.edges) AS a3
NOTICE: PTRACE connection 0 0 1 1 0 2 a1.left_id OPERATOR(gql.=) a0.id AND a1.right_id OPERATOR(gql.=) a2.id
NOTICE: PTRACE connection 1 0 1 3 0 2 a3.left_id OPERATOR(gql.=) a0.id AND a3.right_id OPERATOR(gql.=) a2.id AND a3.id OPERATOR(gql.=) a1.id
"""


class PathCollectorTests(unittest.TestCase):
    def test_observed_row(self):
        row, counts, aliases, signature = parse_trace(TRACE, "one")
        self.assertEqual(row, [0, 1, 2, 3, 4])
        self.assertEqual(counts, (5, 0, 5))
        self.assertEqual(aliases, [(0, "a0"), (1, "a1"), (2, "a2"), (3, "a3"), (4, "a4")])
        self.assertEqual(signature[4][1], ("edge", 0, 0, 1, "a1", "a1"))

    def test_missing_or_unexpected_events_fail(self):
        for trace in (
            TRACE.replace("NOTICE: PTRACE bind 0 3 3 0 1\n", ""),
            TRACE.replace("NOTICE: PTRACE source 3 1 0\n", ""),
            TRACE + "NOTICE: PTRACE unsupported 1\n",
            TRACE.replace("NOTICE: PTRACE source 1 1 0", "NOTICE: PTRACE source 1 1 1"),
            TRACE.replace("NOTICE: PTRACE rendered 3 collector_graph.edges AS a3\n", ""),
            TRACE.replace("collector_graph.edges AS a3", "collector_graph.edges AS a1"),
            TRACE.replace("a1.source OPERATOR(gql.=) a0.id", "a1.source OPERATOR(gql.=) a2.id"),
            TRACE.replace("PTRACE connection 0 1 3 3 2 4", "PTRACE connection 0 0 3 3 2 4"),
            TRACE.replace("collector_graph.edges AS a3", "collector_graph.nodes AS a3"),
            TRACE.replace("a1.source", "a1.target").replace("a1.target OPERATOR(gql.=) a2.id",
                                                            "a1.source OPERATOR(gql.=) a2.id"),
        ):
            with self.subTest(trace=trace), self.assertRaises(ValueError):
                parse_trace(trace, "one")

    def test_orientation_is_not_an_anonymous_path_role(self):
        row, counts, aliases, signature = parse_trace(REUSE, "reuse")
        self.assertIsNone(row)
        self.assertEqual(counts, (6, 1, 4))
        self.assertEqual(signature[4][4], ("edge", 1, 0, 1, "a1", "a3"))
        with self.assertRaises(ValueError):
            parse_trace(REUSE.replace("NOTICE: PTRACE bind 1 3 3 0 1\n", ""), "reuse")
        with self.assertRaises(ValueError):
            parse_trace(REUSE.replace("AND a3.id OPERATOR(gql.=) a1.id", ""), "reuse")
        with self.assertRaises(ValueError):
            parse_trace(REUSE.replace("a3.left_id", "a1.left_id"), "reuse")
        with self.assertRaises(ValueError):
            parse_trace(REUSE.replace("PTRACE edge 1 0 1 3 0 2", "PTRACE edge 1 0 1 3 0 0"), "reuse")


if __name__ == "__main__":
    unittest.main()
