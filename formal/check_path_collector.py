#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Collect fixed-path binding events from a temporarily instrumented PG build."""
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
FORMAL = ROOT / "formal"
IMAGES = ("pggql-q196-resume:18-bookworm", "pggql-q196-resume:19-bookworm")
CASES = (
    ("one", "MATCH ()-[]->()-[]->() RETURN TRUE AS v"),
    ("two", "MATCH ()-[]->(), ()-[]->() RETURN TRUE AS v"),
    ("reuse", "MATCH (a)-[e]-(b), (a)-[e]-(b) RETURN TRUE AS v"),
    ("utf8", "/*é界🙂*/ MATCH ()-[]->() RETURN TRUE AS v"),
    ("copy", "/*é界🙂*/ MATCH (()-[]->())(()-[]->()) RETURN TRUE AS v"),
)
SHAPES = {
    "one": [("node", 0, 0), ("edge", 0, 0), ("node", 0, 1),
            ("edge", 0, 1), ("node", 0, 2)],
    "two": [("node", 0, 0), ("edge", 0, 0), ("node", 0, 1),
            ("node", 1, 0), ("edge", 1, 0), ("node", 1, 1)],
    "reuse": [("node", 0, 0), ("edge", 0, 0), ("node", 0, 1),
              ("node", 1, 0), ("edge", 1, 0), ("node", 1, 1)],
    "utf8": [("node", 0, 0), ("edge", 0, 0), ("node", 0, 1)],
    "copy": [("node", 0, 0), ("edge", 0, 0), ("node", 0, 1),
             ("edge", 0, 1), ("node", 0, 2)],
}
PARSER_EVENTS = {"token", "snapshot", "anchor", "snapshot_end", "copy", "owner", "resolved_anchor"}


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"instrumentation anchor occurs {text.count(old)} times: {old!r}")
    return text.replace(old, new)


def instrument_header(source):
    fields = "\n\tint trace_byte;\n\tint trace_character;\n"
    source = replace_once(source, "\n} GqlNodePattern;", fields + "} GqlNodePattern;")
    source = replace_once(source, "\n} GqlEdgePattern;", fields + "} GqlEdgePattern;")
    return replace_once(source, "\n} GqlPattern;", "\n\tint trace_owner;\n} GqlPattern;")


def instrument_parser(source):
    source = replace_once(
        source, "node_pattern(GqlParser *parser)\n{\n\tGqlNodePattern node;\n",
        "node_pattern(GqlParser *parser)\n{\n\tGqlNodePattern node;\n"
        "\tconst char *trace_start = parser->start;\n")
    source = replace_once(
        source, "\tnode.predicate = parse_element_condition(parser, node.name, GQL_TYPED_NODE);\n"
        "\texpect_token(parser, ')');\n\treturn node;",
        "\tnode.predicate = parse_element_condition(parser, node.name, GQL_TYPED_NODE);\n"
        "\texpect_token(parser, ')');\n"
        "\tnode.trace_byte = trace_start - parser->source + 1;\n"
        "\tnode.trace_character = source_position(parser, trace_start);\n"
        '\telog(NOTICE, "PTRACE token 1 %d %d", node.trace_byte, node.trace_character);\n'
        "\treturn node;")
    source = replace_once(
        source, "\t*edge = match_edge(parser);\n\tif (parser->token == '?')",
        "\t*edge = match_edge(parser);\n"
        "\tedge->trace_byte = start - parser->source + 1;\n"
        "\tedge->trace_character = source_position(parser, start);\n"
        '\telog(NOTICE, "PTRACE token 0 %d %d", edge->trace_byte, edge->trace_character);\n'
        "\tif (parser->token == '?')")
    source = replace_once(source, "static void\nreserve_path_terms(",
                          "static int trace_owner_serial;\n\nstatic void\nreserve_path_terms(")
    source = replace_once(
        source, "\tif (old == 0)\n\t{\n\t\tpattern->nodes = palloc0_array",
        "\tif (old == 0)\n\t{\n\t\tpattern->trace_owner = ++trace_owner_serial;\n"
        "\t\tpattern->nodes = palloc0_array")
    snapshot = """
static void
trace_path_snapshot(const GqlPattern *path, int stage)
{
    elog(NOTICE, "PTRACE snapshot %d %d %d", stage, path->trace_owner, path->nedges);
    for (int i = 0; i <= path->nedges; i++)
    {
        elog(NOTICE, "PTRACE anchor %d 1 %d %d %d", path->trace_owner, i,
             path->nodes[i].trace_byte, path->nodes[i].trace_character);
        if (i < path->nedges)
            elog(NOTICE, "PTRACE anchor %d 0 %d %d %d", path->trace_owner, i,
                 path->edges[i].trace_byte, path->edges[i].trace_character);
    }
    elog(NOTICE, "PTRACE snapshot_end %d", path->trace_owner);
}

"""
    source = replace_once(source, "static void\nappend_path_body(",
                          snapshot + "static void\nappend_path_body(")
    source = replace_once(
        source, "\treserve_path_terms(path, term + body->nedges);\n",
        "\ttrace_path_snapshot(path, 0);\n\ttrace_path_snapshot(body, 1);\n"
        '\telog(NOTICE, "PTRACE copy %d %d %d %d %d", path->trace_owner, body->trace_owner, '
        "term, body->nedges, has_boundary);\n"
        "\treserve_path_terms(path, term + body->nedges);\n")
    return replace_once(
        source, "\tpath->has_outer_node |= body->has_outer_node;\n",
        "\tpath->has_outer_node |= body->has_outer_node;\n\ttrace_path_snapshot(path, 2);\n")


def instrument(source):
    # These probes are inserted only in a temporary copy; the real functions,
    # allocation decisions, and parser are otherwise left intact.
    source = replace_once(source, "\tint\t\t\tprior = -1;\n\n\tif (!bindings->no_path_declarations",
                          "\tint\t\t\tprior = -1;\n\tint trace_before = bindings->count;\n\n"
                          "\tif (!bindings->no_path_declarations")
    source = replace_once(source, "\treturn binding;\n}\n\nstatic uint32\nedge_orientation_hash",
                          '\telog(NOTICE, "PTRACE bind %d %d %d %d %d", pattern, binding, '
                          'trace_before, node, name == NULL);\n'
                          "\treturn binding;\n}\n\nstatic uint32\nedge_orientation_hash")
    source = replace_once(
        source,
        "\t\t\tnode->binding = bind_entity(query, bindings, node->name, true, i, GQL_BIND_SINGLETON, NULL);\n",
        "\t\t\tnode->binding = bind_entity(query, bindings, node->name, true, i, GQL_BIND_SINGLETON, NULL);\n"
        '\t\t\telog(NOTICE, "PTRACE node %d %d %d %d", i, j, node->binding, node->name == NULL);\n'
        '\t\t\telog(NOTICE, "PTRACE resolved_anchor %d 1 %d %d %d", pattern->trace_owner, j, '
        'node->trace_byte, node->trace_character);\n')
    source = replace_once(
        source, "\t\t\t\t\tbind_edge(query, bindings, i, j, &orientations);\n",
        "\t\t\t\t\tbind_edge(query, bindings, i, j, &orientations);\n"
        '\t\t\t\telog(NOTICE, "PTRACE edge %d %d %d %d %d %d", i, j, edge->binding, '
        'edge->match_binding, edge->name == NULL, edge->direction);\n'
        '\t\t\t\telog(NOTICE, "PTRACE resolved_anchor %d 0 %d %d %d", pattern->trace_owner, j, '
        'edge->trace_byte, edge->trace_character);\n')
    source = replace_once(
        source, "\t\tHTAB\t   *orientations = NULL;\n",
        "\t\tHTAB\t   *orientations = NULL;\n\n"
        '\t\telog(NOTICE, "PTRACE owner %d %d", i, pattern->trace_owner);\n')
    source = replace_once(source, "\tbindings->witness_clause = 0;\n}\n\n#include \"binding_column_order.h\"",
                          '\telog(NOTICE, "PTRACE end %d %d", bindings->first_local, bindings->count);\n'
                          "\tbindings->witness_clause = 0;\n}\n\n#include \"binding_column_order.h\"")
    source = replace_once(
        source,
        "\t\tif (i == skip_edge || i == skip_node || i == target || (oriented && binding->orientation_of == target))\n"
        "\t\t\tcontinue;\n\t\tappendStringInfoString(sql, has_from ? \", \" : \" FROM \");",
        "\t\tif (i == skip_edge || i == skip_node || i == target || (oriented && binding->orientation_of == target))\n"
        "\t\t\tcontinue;\n"
        '\t\telog(NOTICE, "PTRACE source %d %d %d", i, binding->name == NULL, oriented);\n'
        "\t\tappendStringInfoString(sql, has_from ? \", \" : \" FROM \");")
    source = replace_once(
        source, '\tedges = quote_qualified_identifier(graph, "edges");\n'
        "\tAssert(leaf == NULL || (skip_edge < 0 && target < 0 && only_pattern < 0 && !recheck_witness));",
        '\tedges = quote_qualified_identifier(graph, "edges");\n'
        '\telog(NOTICE, "PTRACE relations %s %s", nodes, edges);\n'
        "\tAssert(leaf == NULL || (skip_edge < 0 && target < 0 && only_pattern < 0 && !recheck_witness));")
    source = replace_once(
        source, "\t\tfor (int j = 0; j < pattern->nedges; j++)\n\t\t{\n"
        "\t\t\tif (pattern->edges[j].binding == skip_edge)\n",
        "\t\tfor (int j = 0; j < pattern->nedges; j++)\n\t\t{\n"
        "\t\t\tint trace_connection_start;\n\n"
        "\t\t\tif (pattern->edges[j].binding == skip_edge)\n")
    source = replace_once(
        source, "\t\tconst GqlBinding *binding = &bindings[i];\n"
        "\t\tbool\t\toriented = binding->oriented_pattern != 0 &&\n",
        "\t\tconst GqlBinding *binding = &bindings[i];\n"
        "\t\tint trace_start;\n"
        "\t\tbool\t\toriented = binding->oriented_pattern != 0 &&\n")
    source = replace_once(
        source, "\t\thas_from = true;\n\t\tif (leaf_edge != NULL && i == leaf_edge->binding)\n",
        "\t\thas_from = true;\n\t\ttrace_start = sql->len;\n"
        "\t\tif (leaf_edge != NULL && i == leaf_edge->binding)\n")
    source = replace_once(
        source, "\t\t\t\t\t\t\t\t\tquery->npatterns > 1 ? plan->exists_scan_guard : NULL);\n\t}\n"
        "\tif (recheck_witness)",
        "\t\t\t\t\t\t\t\t\tquery->npatterns > 1 ? plan->exists_scan_guard : NULL);\n"
        '\t\telog(NOTICE, "PTRACE rendered %d %s", i, sql->data + trace_start);\n\t}\n'
        "\tif (recheck_witness)")
    source = replace_once(
        source, '\t\t\tappendStringInfoString(sql, *has_where ? " AND " : " WHERE ");\n'
        "\t\t\tif (leaf_edge == &pattern->edges[j])\n",
        '\t\t\tappendStringInfoString(sql, *has_where ? " AND " : " WHERE ");\n'
        "\t\t\ttrace_connection_start = sql->len;\n"
        "\t\t\tif (leaf_edge == &pattern->edges[j])\n")
    source = replace_once(
        source, "\t\t\t\temit_edge_connections(sql, pattern, j, target);\n"
        "\t\t\t*has_where = true;\n",
        "\t\t\t\temit_edge_connections(sql, pattern, j, target);\n"
        '\t\t\telog(NOTICE, "PTRACE connection %d %d %d %d %d %d %s", i, j, '
        "pattern->edges[j].binding, pattern->edges[j].match_binding, "
        "pattern->nodes[j].binding, pattern->nodes[j + 1].binding, "
        "sql->data + trace_connection_start);\n"
        "\t\t\t*has_where = true;\n")
    return source


def parse_trace(text, name, query=None):
    events = []
    relations = []
    rendered = []
    connections = []
    for line in text.splitlines():
        if "PTRACE" not in line:
            continue
        if match := re.search(r"PTRACE relations (\S+) (\S+)$", line):
            relations.append(match.groups())
            continue
        if match := re.search(r"PTRACE rendered (\d+) (.+)$", line):
            rendered.append((int(match[1]), match[2]))
            continue
        if match := re.search(r"PTRACE connection ((?:\d+ ){6})(.+)$", line):
            connections.append((tuple(map(int, match[1].split())), match[2]))
            continue
        match = re.search(r"PTRACE ([a-z_]+) ([0-9 ]+)$", line)
        if not match:
            raise ValueError(f"{name}: malformed trace line: {line}")
        kind, values = match.groups()
        if kind not in {"bind", "node", "edge", "end", "source"} | PARSER_EVENTS:
            raise ValueError(f"{name}: unsupported event {kind}")
        events.append((kind, tuple(map(int, values.split()))))
    ends = [e for k, e in events if k == "end"]
    if len(ends) != 1:
        raise ValueError(f"{name}: missing or multiple complete binding traces: {events}")
    first, end = ends[0]
    if first != 0:
        raise ValueError(f"{name}: inherited bindings are outside this collector")
    binds = [e for k, e in events if k == "bind"]
    positions = [e for k, e in events if k in ("node", "edge")]
    kinds = [k for k, _ in events if k in ("node", "edge")]
    if any(len(e) != 5 for e in binds) or len(positions) == 0:
        raise ValueError(f"{name}: malformed events")
    if name in SHAPES and [(k, e[0], e[1]) for k, e in zip(kinds, positions, strict=True)] != SHAPES[name]:
        raise ValueError(f"{name}: missing or extra path position: {positions}")
    claimed = []
    auxiliary = []
    for kind, event in zip(kinds, positions, strict=True):
        if kind == "node":
            pattern, ordinal, binding, anonymous = event
            match = binding
            node = 1
        else:
            pattern, ordinal, binding, match, anonymous, _ = event
            node = 0
        claimed.append((pattern, ordinal, binding, node, anonymous))
        if match != binding:
            auxiliary.append((pattern, ordinal, binding, match))
    # Every bind invocation must be accounted for: an edge may create a
    # second, explicitly identified orientation slot. Named reuse is not a job.
    remaining = list(binds)
    for pattern, ordinal, binding, node, anonymous in claimed:
        candidates = [b for b in remaining if b[0] == pattern and b[1] == binding
                      and b[3:] == (node, anonymous)]
        if not candidates:
            raise ValueError(f"{name}: missing binding event for position {pattern}:{ordinal}")
        remaining.remove(candidates[0])
    for pattern, ordinal, binding, match in auxiliary:
        candidates = [b for b in remaining if b[0] == pattern and b[1] == match
                      and b[1] == b[2] and b[3:] == (0, 1)]
        if not candidates:
            raise ValueError(f"{name}: missing orientation event at {pattern}:{ordinal}")
        remaining.remove(candidates[0])
    if remaining:
        raise ValueError(f"{name}: unclassified binding events: {remaining}")
    sources = [e for k, e in events if k == "source"]
    aliases = validate_rendered(name, binds, positions, kinds, sources, relations, rendered, connections)
    alias_map = dict(aliases)
    mapping = [(kind, e[0], e[1], e[2], alias_map[e[2]],
                alias_map[e[3]] if kind == "edge" else None)
               for kind, e in zip(kinds, positions, strict=True)]
    signature = (tuple(binds), tuple(claimed), tuple(auxiliary), tuple(sources), tuple(mapping),
                 tuple(relations), tuple(rendered), tuple(connections), tuple(positions))
    parser_events = [(kind, values) for kind, values in events if kind in PARSER_EVENTS]
    if query is not None:
        anchors = validate_parser_trace(parser_events, query, kinds, positions, name)
        signature += (anchors,)
    elif parser_events:
        raise ValueError(f"{name}: parser observations require the actual query source")
    if name == "reuse":
        if not auxiliary or not any(index < before for _, index, before, _, _ in binds):
            raise ValueError("reuse: expected reuse and an auxiliary orientation binding")
        auxiliary_indices = {x[3] for x in auxiliary}
        if ([s[0] for s in sources] != list(range(first, end)) or
                {index for index, anonymous, _ in sources if anonymous} != auxiliary_indices or
                any(not oriented for index, _, oriented in sources if index in auxiliary_indices)):
            raise ValueError(f"reuse: unclassified fixed source: {sources}")
        return None, (len(claimed), len(auxiliary), len(sources)), aliases, signature
    if auxiliary or any(not item[4] for item in claimed):
        raise ValueError(f"{name}: named or orientation binding outside anonymous family")
    allocated = [index for _, index, before, _, _ in binds if index == before]
    if allocated != list(range(first, end)) or [x[2] for x in claimed] != allocated:
        raise ValueError(f"{name}: non-contiguous or reused anonymous bindings")
    if sources != [(index, 1, 0) for index in allocated]:
        raise ValueError(f"{name}: fixed producer sources do not match anonymous slots: {sources}")
    return [index for index, _, _ in sources], (len(claimed), len(auxiliary), len(sources)), aliases, signature


def validate_parser_trace(events, query, kinds, positions, name):
    source = query.encode("utf-8")
    tokens = set()
    snapshots = {}
    copies = []
    merged = set()
    owners = {}
    resolved = {}

    def checked_anchor(node, byte, character):
        if node not in (0, 1) or byte < 1 or byte > len(source):
            raise ValueError(f"{name}: invalid byte anchor")
        try:
            prefix = source[:byte - 1].decode("utf-8")
        except UnicodeDecodeError as error:
            raise ValueError(f"{name}: byte anchor splits a UTF8 code point") from error
        if character != len(prefix) + 1 or source[byte - 1:byte] not in (
                (b"(",) if node else (b"-", b"<", b"~")):
            raise ValueError(f"{name}: byte/character/token mismatch")
        return node, byte, character

    def snapshot(at, stage):
        if at >= len(events) or events[at][0] != "snapshot":
            raise ValueError(f"{name}: missing copy snapshot")
        actual_stage, owner, count = events[at][1]
        if actual_stage != stage or owner < 1:
            raise ValueError(f"{name}: wrong copy snapshot")
        slots = {}
        at += 1
        for i in range(count + 1):
            for node in ([1, 0] if i < count else [1]):
                if at >= len(events) or events[at][0] != "anchor":
                    raise ValueError(f"{name}: missing snapshot slot")
                actual_owner, actual_node, ordinal, byte, character = events[at][1]
                if (actual_owner, actual_node, ordinal) != (owner, node, i):
                    raise ValueError(f"{name}: wrong snapshot slot owner/ordinal")
                if (byte, character) != (0, 0):
                    if checked_anchor(node, byte, character) not in tokens:
                        raise ValueError(f"{name}: unobserved snapshot token")
                slots[node, i] = byte, character
                at += 1
        if at >= len(events) or events[at] != ("snapshot_end", (owner,)):
            raise ValueError(f"{name}: incomplete copy snapshot")
        observed = {(node, *anchor) for (node, _), anchor in slots.items() if anchor != (0, 0)}
        if len(observed) != sum(anchor != (0, 0) for anchor in slots.values()):
            raise ValueError(f"{name}: duplicate anchor within a path snapshot")
        return at + 1, owner, count, slots

    at = 0
    while at < len(events):
        kind, values = events[at]
        if kind == "token":
            anchor = checked_anchor(*values)
            if anchor in tokens:
                raise ValueError(f"{name}: duplicate token event")
            tokens.add(anchor)
        elif kind == "snapshot":
            at, parent, n, before = snapshot(at, 0)
            at, body, m, inner = snapshot(at, 1)
            if at >= len(events) or events[at][0] != "copy":
                raise ValueError(f"{name}: missing copy event")
            p, b, offset, width, boundary = events[at][1]
            if (p, b, offset, width) != (parent, body, n, m) or p == b or boundary not in (0, 1):
                raise ValueError(f"{name}: invalid copy owners or offset")
            if parent in snapshots and snapshots[parent] != before:
                raise ValueError(f"{name}: earlier copy state was not preserved")
            at, after_owner, after_count, after = snapshot(at + 1, 2)
            expected = dict(before)
            for (node, i), anchor in inner.items():
                if not (boundary and node == 1 and i == 0):
                    expected[node, n + i] = anchor
            if (after_owner, after_count, after) != (parent, n + m, expected):
                raise ValueError(f"{name}: copy changed a slot or failed to preserve the shared boundary")
            if boundary:
                merged.add((1, *inner[1, 0]))
            snapshots[parent] = after
            copies.append((n, m, boundary, inner[1, 0], after[1, n]))
            continue
        elif kind == "owner":
            pattern, owner = values
            if owner < 1 or pattern in owners or owner in owners.values():
                raise ValueError(f"{name}: duplicate or invalid resolved owner")
            owners[pattern] = owner
        elif kind == "resolved_anchor":
            owner, node, ordinal, byte, character = values
            key = owner, node, ordinal
            anchor = checked_anchor(node, byte, character)
            if owner not in owners.values() or key in resolved or anchor not in tokens:
                raise ValueError(f"{name}: missing, duplicate or unobserved resolved anchor")
            resolved[key] = byte, character
        else:
            raise ValueError(f"{name}: unsupported parser event {kind}")
        at += 1
    expected_keys = [(owners.get(e[0]), int(kind == "node"), e[1])
                     for kind, e in zip(kinds, positions, strict=True)]
    if set(expected_keys) != set(resolved) or set(owners) != {e[0] for e in positions}:
        raise ValueError(f"{name}: parser/binder slot correspondence is incomplete")
    for owner, after in snapshots.items():
        if owner in owners.values() and after != {
                (node, ordinal): anchor for (p, node, ordinal), anchor in resolved.items() if p == owner}:
            raise ValueError(f"{name}: flattened anchors were not transferred to the resolver")
    live = {(node, *anchor) for (_, node, _), anchor in resolved.items()}
    if tokens != live | merged or len(live) != len(resolved):
        raise ValueError(f"{name}: tokens were dropped or invented during copy/binding")
    if name == "copy" and (len(copies) != 2 or [c[2] for c in copies] != [0, 1]):
        raise ValueError("copy: expected two flatten operations and one shared boundary")
    if name != "copy" and copies:
        raise ValueError(f"{name}: unexpected flatten operation")
    if name in {"utf8", "copy"} and not any(byte != character for _, byte, character in tokens):
        raise ValueError(f"{name}: UTF8 byte/character divergence was not observed")
    return tuple((e[0], node, ordinal, *resolved[owner, node, ordinal])
                 for e, (owner, node, ordinal) in zip(positions, expected_keys, strict=True)), tuple(copies)


def validate_rendered(name, binds, positions, kinds, sources, relations, rendered, connections):
    if len(relations) != 1 or len(rendered) != len(sources):
        raise ValueError(f"{name}: missing or duplicate rendered source events")
    node_relation, edge_relation = relations[0]
    allocated = {index: node for _, index, before, node, _ in binds if index == before}
    aliases = {}
    for (index, _, oriented), (rendered_index, fragment) in zip(sources, rendered, strict=True):
        match = re.fullmatch(r"(.+) AS ([a-z_][a-z_0-9$]*)", fragment)
        if index != rendered_index or index not in allocated or not match or index in aliases:
            raise ValueError(f"{name}: malformed or duplicate rendered source: {fragment}")
        body, alias = match.groups()
        if alias in aliases.values():
            raise ValueError(f"{name}: duplicate relation alias {alias}")
        if oriented:
            if allocated[index] or re.findall(r"\bFROM\s+([^\s)]+)", body) != [edge_relation, edge_relation]:
                raise ValueError(f"{name}: unsupported oriented source: {body}")
        elif body != (node_relation if allocated[index] else edge_relation):
            raise ValueError(f"{name}: unexpected relation source: {body}")
        aliases[index] = alias

    nodes = {(event[0], event[1]): event[2] for kind, event in zip(kinds, positions, strict=True)
             if kind == "node"}
    edges = {(event[0], event[1]): (event[2], event[3], event[5])
             for kind, event in zip(kinds, positions, strict=True) if kind == "edge"}
    if len(nodes) + len(edges) != len(positions) or len(connections) != len(edges):
        raise ValueError(f"{name}: missing or duplicate position/connection events")
    sql_id = r"[a-z_][a-z_0-9$]*"
    eq = r" OPERATOR\(gql\.=\) "
    connection_pattern = re.compile(
        rf"({sql_id})\.(source|target|left_id|right_id){eq}({sql_id})\.id AND "
        rf"({sql_id})\.(source|target|left_id|right_id){eq}({sql_id})\.id"
        rf"(?: AND ({sql_id})\.directed)?"
        rf"(?: AND ({sql_id})\.id{eq}({sql_id})\.id)?")
    seen = set()
    orientation = {index: oriented for index, _, oriented in sources}
    columns = {0: ("source", "target"), 1: ("target", "source"), 2: ("left_id", "right_id")}
    for (pattern, ordinal, binding, match_binding, left, right), fragment in connections:
        key = (pattern, ordinal)
        if (key in seen or key not in edges or edges[key][:2] != (binding, match_binding) or
                nodes.get((pattern, ordinal)) != left or nodes.get((pattern, ordinal + 1)) != right):
            raise ValueError(f"{name}: connection does not match observed positions: {key}")
        seen.add(key)
        m = connection_pattern.fullmatch(fragment)
        if not m or any(i not in aliases for i in (binding, match_binding, left, right)):
            raise ValueError(f"{name}: unsupported rendered connection: {fragment}")
        a, c1, l, b, c2, r, directed, identity_left, identity_right = m.groups()
        if (a, l, b, r) != (aliases[match_binding], aliases[left], aliases[match_binding], aliases[right]):
            raise ValueError(f"{name}: SQL connection captured the wrong relation alias: {fragment}")
        direction = edges[key][2]
        if (direction not in columns or (c1, c2) != columns[direction] or
                orientation[match_binding] != int(direction == 2)):
            raise ValueError(f"{name}: unsupported endpoint columns: {fragment}")
        if directed is not None and directed != aliases[match_binding]:
            raise ValueError(f"{name}: wrong directed relation: {fragment}")
        expected_identity = ((aliases[match_binding], aliases[binding])
                             if match_binding != binding else (None, None))
        if (identity_left, identity_right) != expected_identity:
            raise ValueError(f"{name}: wrong orientation identity: {fragment}")
    return [(index, aliases[index]) for index, _, _ in sources]


def lean_guard(rows):
    # This is an observed anonymous-only binding row, not proof that all SQL
    # projections contain exactly these slots or that offsets are source bytes.
    row_roles = "[" + ",".join("[" + ",".join(".anonymous" for _ in row) + "]" for row in rows) + "]"
    addresses = "[" + ",".join(
        f"⟨{scope}, .inl {index}⟩" for scope, row in enumerate(rows) for index in row) + "]"
    return f"""import PggqlFormal
open PggqlFormal
def collectedRows : List (List InternalRole) := {row_roles}
def collectedAddresses : List WorkTableAddress := {addresses}
def collectedSites : List GenerationPoint :=
  (List.range collectedRows.flatten.length).map fun i => {{ offset := i, implicitElement := true }}
def collectedInput : GenerationInput := {{ sites := collectedSites }}
#guard (resolvedSlots 0 collectedRows).map Prod.fst == collectedAddresses
#guard (resolvedSlots 0 collectedRows).map Prod.snd == collectedInput.jobs
"""


def main():
    if not os.environ.get("TMPDIR"):
        raise RuntimeError("TMPDIR must designate the user's temporary area")
    with tempfile.TemporaryDirectory(prefix="pggql-path-collector-", dir=os.environ["TMPDIR"]) as temporary:
        work = Path(temporary)
        work.chmod(0o711)
        repo = work / "repo"
        repo.mkdir()
        for directory in ("src", "sql", "test", "LICENSES", "tools"):
            shutil.copytree(ROOT / directory, repo / directory)
        for filename in ("Makefile.pgxs", "pg_gql.control", "LICENSE", "NOTICE"):
            shutil.copy2(ROOT / filename, repo / filename)
        planner = repo / "src/query/plan.c"
        planner.write_text(instrument(planner.read_text()))
        parser = repo / "src/query/parse.c"
        parser.write_text(instrument_parser(parser.read_text()))
        header = repo / "src/query/query.h"
        header.write_text(instrument_header(header.read_text()))
        drive = work / "drive.sh"
        lines = ["#!/bin/sh", "set -eu",
                 "psql -X -v ON_ERROR_STOP=1 -c 'CREATE EXTENSION pg_gql'",
                 "psql -X -v ON_ERROR_STOP=1 -c \"SELECT gql.create_graph('collector_graph')\""]
        seed = ("DO $$ DECLARE a gql.graphid; b gql.graphid; BEGIN "
                "a := gql.create_node('collector_graph'); b := gql.create_node('collector_graph'); "
                "PERFORM gql.create_edge('collector_graph',a,b,'E'); "
                "PERFORM gql.create_edge('collector_graph',b,a,'E'); END $$")
        lines.append(f"psql -X -v ON_ERROR_STOP=1 -c {shlex.quote(seed)}")
        for caller in ("query", "request"):
            for name, query in CASES:
                target = (f"gql.query('collector_graph', '{query}') AS t(v jsonb)" if caller == "query"
                          else f"gql.request('{query}') AS t(v boolean)")
                setup = ("DO $$ BEGIN PERFORM gql.request('SESSION SET GRAPH collector_graph'); END $$; "
                         if caller == "request" else "")
                sql = setup + "SELECT 1 / CASE WHEN count(*) > 0 THEN 1 ELSE 0 END FROM " + target
                output = f"/tmp/collector/{caller}_{name}.out"
                lines.append(f"psql -X -v ON_ERROR_STOP=1 -c {shlex.quote(sql)} > {output} 2>&1"
                             f" || {{ cat {output} >&2; exit 1; }}")
        drive.write_text("\n".join(lines) + "\n")
        rows_by_version = []
        observations_by_version = []
        container = os.environ.get("CONTAINER", "container")
        for image, version in zip(IMAGES, ("18.7", "19.0"), strict=True):
            command = [container, "run", "--rm", "--cpus", "2", "--memory", "4g",
                       "-v", f"{work}:/work", "--entrypoint", "/bin/sh", image, "-ec",
                       f"pg_config --version | grep -E '^PostgreSQL {version.replace('.', '[.]')}( |$)' && "
                       ". /etc/os-release && test \"$VERSION_CODENAME\" = bookworm && "
                       "cd /work/repo && make -s -f Makefile.pgxs clean && "
                       "make -s -j2 -f Makefile.pgxs && "
                       "make -s -f Makefile.pgxs install && "
                       "mkdir -m 777 /tmp/collector && "
                       "runuser -u postgres -- sh tools/test-container.sh sh /work/drive.sh && "
                       "cp /tmp/collector/*.out /work/"]
            subprocess.run(command, check=True)
            rows = []
            observed_callers = {}
            for caller in ("query", "request"):
                observations = []
                for name, query in CASES:
                    row, counts, aliases, signature = parse_trace(
                        (work / f"{caller}_{name}.out").read_text(), name, query)
                    print(f"{image} {caller} {name}: positions={counts[0]} orientation={counts[1]} "
                          f"sources={counts[2]} aliases={aliases}", flush=True)
                    print(f"  observed positions: {signature[4]}", flush=True)
                    print(f"  observed anchors/copies: {signature[-1]}", flush=True)
                    observations.append((row, counts, aliases, signature))
                    if row is not None:
                        rows.append(row)
                observed_callers[caller] = observations
            if observed_callers["query"] != observed_callers["request"]:
                raise ValueError(f"{image}: query/request producer observations differ")
            rows_by_version.append(rows)
            observations_by_version.append(observed_callers)
        if observations_by_version[0] != observations_by_version[1]:
            raise ValueError("PG18 and PG19 observations differ")
        env = os.environ.copy()
        # Build the model in the same disposable directory rather than the worktree.
        subprocess.run(["lake", "env", "lean", "-o", str(work / "PggqlFormal.olean"),
                        str(FORMAL / "PggqlFormal.lean")], cwd=FORMAL, env=env, check=True)
        env["LEAN_PATH"] = str(work)
        subprocess.run(["lean", "-DwarningAsError=true", "--stdin"], cwd=FORMAL,
                       env=env, input=lean_guard(rows_by_version[0]), text=True, check=True)
        print("Lean compared observed anonymous binding rows with resolvedSlots and sampled jobs.")


if __name__ == "__main__":
    main()
