#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import unittest

from check_exists_scope import validate_observation


def fixture():
    lines = []
    def trace(message):
        lines.append("NOTICE:  " + message)

    for node, offset in ((1, 7), (0, 15), (1, 26), (1, 30), (0, 32),
                         (1, 43), (1, 73), (0, 76), (1, 87)):
        trace(f"PTRACE token {node} {offset} {offset}")
    for pattern, index, owner, start, edge, end, named in (
            (0, 0, 1, 7, 15, 26, 1), (1, 3, 2, 30, 32, 43, 0),
            (0, 6, 3, 73, 76, 87, 1)):
        for event in (
            f"owner {pattern} {owner}",
            f"bind {pattern} {index} {index} 1 {1 - named}",
            f"node {pattern} 0 {index} {1 - named}",
            f"resolved_anchor {owner} 1 0 {start} {start}",
            f"bind {pattern} {index + 1} {index + 1} 0 1",
            f"edge {pattern} 0 {index + 1} {index + 1} 1 0",
            f"resolved_anchor {owner} 0 0 {edge} {edge}",
            f"bind {pattern} {index + 2} {index + 2} 1 1",
            f"node {pattern} 1 {index + 2} 1",
            f"resolved_anchor {owner} 1 1 {end} {end}",
        ):
            trace("PTRACE " + event)
        if index == 3:
            trace("PTRACE end 0 6")
        if index == 6:
            trace("PTRACE end 6 9")
    for event in ("6 0 1 0", "7 -1 0 1", "8 -1 1 1"):
        trace("CTRACE map " + event)

    eq = " OPERATOR(gql.=) "
    def connection(edge, left, right):
        return f"g{edge}.source{eq}g{left}.id AND g{edge}.target{eq}g{right}.id"
    def sources(indices):
        trace("PTRACE relations scope_graph.nodes scope_graph.edges")
        for i in indices:
            node = i % 3 != 1
            trace(f"PTRACE source {i} {int(i not in (0, 6))} 0")
            trace(f"PTRACE rendered {i} scope_graph.{'nodes' if node else 'edges'} AS g{i}")
    sources(range(6, 9))
    inner_connection = connection(7, 6, 8)
    trace(f"PTRACE connection 0 0 7 7 6 8 {inner_connection}")
    trace("CTRACE nested_sql EXISTS (SELECT 1 FROM (SELECT 1, g6.id AS g6_id "
          "FROM scope_graph.nodes AS g6, scope_graph.edges AS g7, scope_graph.nodes AS g8 WHERE "
          + inner_connection + ") AS witnesses WHERE witnesses.g6_id OPERATOR(gql.=) g0.id)")
    sources(range(6))
    trace("PTRACE connection 0 0 1 1 0 2 " + connection(1, 0, 2))
    trace("PTRACE connection 1 0 4 4 3 5 " + connection(4, 3, 5))
    lines.extend(["ROW|first|true", "ROW|second|false"])
    return "\n".join(lines)


class ExistsScopeTests(unittest.TestCase):
    def test_recorded_shape_and_rejections(self):
        text = fixture()
        observed = validate_observation(text, "")
        self.assertEqual(observed[0], ((6, 0, 1, 0), (7, -1, 0, 1), (8, -1, 1, 1)))
        for old, new in (
            ("CTRACE map 6 0 1 0", "CTRACE map 6 3 1 0"),
            ("CTRACE map 7 -1 0 1", "CTRACE map 7 4 0 1"),
            ("PTRACE owner 0 3", "PTRACE owner 0 2"),
            ("PTRACE resolved_anchor 3 1 1 87 87", "PTRACE resolved_anchor 3 1 0 87 87"),
            ("witnesses.g6_id OPERATOR(gql.=) g0.id", "witnesses.g6_id OPERATOR(gql.=) g3.id"),
            ("PTRACE source 7 1 0", "PTRACE source 7 0 0"),
            ("ROW|second|false", "ROW|second|true"),
            ("ROW|second|false", "ROW|NULL_OR_UNKNOWN|false"),
            ("ROW|first|true", "ROW|first|NULL"),
            ("ROW|first|true", "ROW|first|true\nROW|first|true"),
            ("ROW|second|false", ""),
        ):
            with self.subTest(mutation=(old, new)), self.assertRaises(ValueError):
                validate_observation(text.replace(old, new), "")
        with self.assertRaises(ValueError):
            validate_observation(text, "GQ22|72")
        with self.assertRaises(ValueError):
            validate_observation(text, "GA04|56")


if __name__ == "__main__":
    unittest.main()
