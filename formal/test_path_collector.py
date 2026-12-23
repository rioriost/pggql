#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import unittest

from check_path_collector import parse_trace, validate_parser_trace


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
        with self.assertRaises(ValueError):
            parse_trace(TRACE, "one", "MATCH ()-[]->()-[]->() RETURN TRUE AS v")
        with self.assertRaises(ValueError):
            parse_trace(TRACE + "NOTICE: PTRACE token 1 7 7\n", "one")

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


def snapshot(stage, owner, nodes, edges):
    events = [("snapshot", (stage, owner, len(edges)))]
    for ordinal, anchor in enumerate(nodes):
        events.append(("anchor", (owner, 1, ordinal, *anchor)))
        if ordinal < len(edges):
            events.append(("anchor", (owner, 0, ordinal, *edges[ordinal])))
    return events + [("snapshot_end", (owner,))]


UTF8_QUERY = "/*é界🙂*/ MATCH ()-[]->() RETURN TRUE AS v"
COPY_QUERY = "/*é界🙂*/ MATCH (()-[]->())(()-[]->()) RETURN TRUE AS v"
UTF8_EVENTS = [
    ("token", (1, 21, 15)), ("token", (0, 23, 17)), ("token", (1, 28, 22)),
    ("owner", (0, 1)),
    ("resolved_anchor", (1, 1, 0, 21, 15)),
    ("resolved_anchor", (1, 0, 0, 23, 17)),
    ("resolved_anchor", (1, 1, 1, 28, 22)),
]
COPY_EVENTS = (
    [("token", (1, 22, 16)), ("token", (0, 24, 18)), ("token", (1, 29, 23))] +
    snapshot(0, 1, [(0, 0)], []) +
    snapshot(1, 2, [(22, 16), (29, 23)], [(24, 18)]) +
    [("copy", (1, 2, 0, 1, 0))] +
    snapshot(2, 1, [(22, 16), (29, 23)], [(24, 18)]) +
    [("token", (1, 33, 27)), ("token", (0, 35, 29)), ("token", (1, 40, 34))] +
    snapshot(0, 1, [(22, 16), (29, 23)], [(24, 18)]) +
    snapshot(1, 3, [(33, 27), (40, 34)], [(35, 29)]) +
    [("copy", (1, 3, 1, 1, 1))] +
    snapshot(2, 1, [(22, 16), (29, 23), (40, 34)], [(24, 18), (35, 29)]) +
    [("owner", (0, 1)),
     ("resolved_anchor", (1, 1, 0, 22, 16)),
     ("resolved_anchor", (1, 0, 0, 24, 18)),
     ("resolved_anchor", (1, 1, 1, 29, 23)),
     ("resolved_anchor", (1, 0, 1, 35, 29)),
     ("resolved_anchor", (1, 1, 2, 40, 34))]
)


class ParserAnchorTests(unittest.TestCase):
    def test_utf8_bytes_are_not_character_positions(self):
        kinds = ["node", "edge", "node"]
        positions = [(0, 0, 0, 1), (0, 0, 1, 1, 1, 0), (0, 1, 2, 1)]
        anchors, copies = validate_parser_trace(UTF8_EVENTS, UTF8_QUERY, kinds, positions, "utf8")
        self.assertEqual(anchors[0], (0, 1, 0, 21, 15))
        self.assertEqual(copies, ())
        for invalid in (
            UTF8_EVENTS[1:],
            [("token", (1, 15, 15))] + UTF8_EVENTS[1:],
            [("token", (1, 4, 4))] + UTF8_EVENTS[1:],
            UTF8_EVENTS + [UTF8_EVENTS[-1]],
        ):
            with self.subTest(events=invalid), self.assertRaises(ValueError):
                validate_parser_trace(invalid, UTF8_QUERY, kinds, positions, "utf8")

    def test_shared_boundary_uses_one_resolved_slot(self):
        kinds = ["node", "edge", "node", "edge", "node"]
        positions = [(0, 0, 0, 1), (0, 0, 1, 1, 1, 0), (0, 1, 2, 1),
                     (0, 1, 3, 3, 1, 0), (0, 2, 4, 1)]
        anchors, copies = validate_parser_trace(COPY_EVENTS, COPY_QUERY, kinds, positions, "copy")
        self.assertEqual(len(anchors), 5)
        self.assertEqual(copies[-1], (1, 1, 1, (33, 27), (29, 23)))
        for old, new in (
            (("copy", (1, 3, 1, 1, 1)), ("copy", (1, 3, 0, 1, 1))),
            (("copy", (1, 3, 1, 1, 1)), ("copy", (1, 2, 1, 1, 1))),
            (("resolved_anchor", (1, 1, 1, 29, 23)), ("resolved_anchor", (1, 1, 1, 33, 27))),
        ):
            with self.subTest(event=new), self.assertRaises(ValueError):
                validate_parser_trace([new if event == old else event for event in COPY_EVENTS],
                                      COPY_QUERY, kinds, positions, "copy")
        with self.assertRaises(ValueError):
            validate_parser_trace([e for e in COPY_EVENTS if e[0] != "copy"],
                                  COPY_QUERY, kinds, positions, "copy")


if __name__ == "__main__":
    unittest.main()
