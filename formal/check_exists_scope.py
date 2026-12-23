#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Observe one correlated fixed EXISTS using temporary instrumented C sources."""
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile

from check_path_collector import (
    IMAGES, ROOT, instrument, instrument_header, instrument_parser, replace_once,
    validate_rendered,
)

QUERY = ("MATCH (a:Root)-[:Outer]->(), ()-[:Inner]->() "
         "RETURN a AS root, EXISTS { (a)-[:Inner]->() } AS hit")


def instrument_scope(source):
    source = instrument(source)
    source = replace_once(
        source,
        "\t\tint\t\t\tindex = find_visible_entity(bindings, name, visible_end);\n\n"
        "\t\tif (index < 0 && find_ambient_path(match, name, NULL, NULL) != NULL)",
        "\t\tint\t\t\tindex = find_visible_entity(bindings, name, visible_end);\n\n"
        '\t\telog(NOTICE, "CTRACE map %d %d %d %d", i, index, '
        'inner->entities[i].node, name == NULL);\n'
        "\t\tif (index < 0 && find_ambient_path(match, name, NULL, NULL) != NULL)")
    return replace_once(
        source,
        "\tparent->can_warn_on_evaluation |= plan->can_warn_on_evaluation;\n"
        "\tif (plan->read_batches != NIL)",
        '\telog(NOTICE, "CTRACE nested_sql %s", result);\n'
        "\tparent->can_warn_on_evaluation |= plan->can_warn_on_evaluation;\n"
        "\tif (plan->read_batches != NIL)")


def decode_scope_trace(text, *, binding_names=False):
    events = []
    emissions = []
    maps = []
    names = []
    nested = []
    rows = []
    for line in text.splitlines():
        if line.startswith("ROW|"):
            rows.append(line)
        if "PTRACE " in line:
            data = line.split("PTRACE ", 1)[1]
            kind, _, values = data.partition(" ")
            if kind == "relations":
                emissions.append({"relations": [tuple(values.split())], "sources": [],
                                  "rendered": [], "connections": []})
            elif kind in ("source", "rendered", "connection"):
                if not emissions:
                    raise ValueError("emitter event before relations")
                if kind == "source":
                    emissions[-1]["sources"].append(tuple(map(int, values.split())))
                elif kind == "rendered":
                    index, fragment = values.split(" ", 1)
                    emissions[-1]["rendered"].append((int(index), fragment))
                else:
                    parts = values.split(" ", 6)
                    emissions[-1]["connections"].append((tuple(map(int, parts[:6])), parts[6]))
            elif kind in {"token", "owner", "bind", "node", "edge", "resolved_anchor", "end"}:
                events.append((kind, tuple(map(int, values.split()))))
            else:
                raise ValueError(f"unclassified parser/binder event {kind}")
        if "CTRACE " in line:
            data = line.split("CTRACE ", 1)[1]
            if data.startswith("map "):
                maps.append(tuple(map(int, data[4:].split())))
            elif binding_names and data.startswith("name "):
                index, name = data[5:].split(" ", 1)
                names.append((int(index), name))
            elif data.startswith("nested_sql "):
                nested.append(data[11:])
            else:
                raise ValueError(f"unclassified scope event {data}")
    return events, emissions, maps, names, nested, rows


def run_scope_guest(work, image, version, script):
    command = [os.environ.get("CONTAINER", "container"), "run", "--rm",
               "--cpus", "2", "--memory", "4g", "-v", f"{work}:/work",
               "--entrypoint", "/bin/sh", image, "-ec",
               f"pg_config --version | grep -E '^PostgreSQL {version.replace('.', '[.]')}( |$)' && "
               ". /etc/os-release && test \"$VERSION_CODENAME\" = bookworm && "
               "cd /work/repo && " + script]
    subprocess.run(command, check=True)


def validate_observation(text, flag):
    events, emissions, maps, _, nested, rows = decode_scope_trace(text)
    if rows != ["ROW|first|true", "ROW|second|false"]:
        raise ValueError(f"unexpected public rows: {rows}")
    flag_lines = [line for line in flag.splitlines() if not line.startswith("NOTICE:  PTRACE ")]
    if flag_lines:
        raise ValueError(f"feature flags present: {flag_lines}")

    tokens = [event for kind, event in events if kind == "token"]
    expected_offsets = [(1, 7), (0, 15), (1, 26), (1, 30), (0, 32),
                        (1, 43), (1, 73), (0, 76), (1, 87)]
    if tokens != [(node, offset, offset) for node, offset in expected_offsets]:
        raise ValueError("unexpected parsed token anchors")
    for node, offset in expected_offsets:
        if QUERY.encode()[offset - 1:offset] != (b"(" if node else b"-"):
            raise ValueError("token anchor does not point into the actual query")
    binding_events = [(kind, value) for kind, value in events if kind != "token"]
    owners = [value[1] for kind, value in binding_events if kind == "owner"]
    if len(owners) != 3 or len(set(owners)) != 3 or min(owners) < 1:
        raise ValueError("expected three distinct observed pattern owners")
    expected = []
    for pattern, index, owner, start, named in (
            (0, 0, owners[0], 7, True), (1, 3, owners[1], 30, False),
            (0, 6, owners[2], 73, True)):
        edge = {7: 15, 30: 32, 73: 76}[start]
        end = {7: 26, 30: 43, 73: 87}[start]
        expected += [
            ("owner", (pattern, owner)),
            ("bind", (pattern, index, index, 1, int(not named))),
            ("node", (pattern, 0, index, int(not named))),
            ("resolved_anchor", (owner, 1, 0, start, start)),
            ("bind", (pattern, index + 1, index + 1, 0, 1)),
            ("edge", (pattern, 0, index + 1, index + 1, 1, 0)),
            ("resolved_anchor", (owner, 0, 0, edge, edge)),
            ("bind", (pattern, index + 2, index + 2, 1, 1)),
            ("node", (pattern, 1, index + 2, 1)),
            ("resolved_anchor", (owner, 1, 1, end, end)),
        ]
        if pattern == 1:
            expected.append(("end", (0, 6)))
        elif index == 6:
            expected.append(("end", (6, 9)))
    if binding_events != expected:
        raise ValueError("scope allocation, owner, ordinal or anchor mismatch")
    if maps != [(6, 0, 1, 0), (7, -1, 0, 1), (8, -1, 1, 1)]:
        raise ValueError(f"unexpected correlation mapping: {maps}")
    if len(emissions) != 2 or len(nested) != 1:
        raise ValueError("expected one inner and one outer emitter")

    def render(group, allowed):
        subset = [(kind, value) for kind, value in binding_events
                  if kind in {"bind", "node", "edge"} and
                  ((value[2] if kind in {"node", "edge"} else value[1]) in allowed)]
        binds = [value for kind, value in subset if kind == "bind"]
        kinds = [kind for kind, _ in subset if kind in {"node", "edge"}]
        positions = [value for kind, value in subset if kind in {"node", "edge"}]
        anonymous = {index: is_anonymous for _, index, _, _, is_anonymous in binds}
        if any(anonymous.get(index) != is_anonymous
               for index, is_anonymous, _ in group["sources"]):
            raise ValueError("emitted source classification does not match its binding")
        return dict(validate_rendered("exists", binds, positions, kinds, group["sources"],
                                      group["relations"], group["rendered"], group["connections"]))

    inner = render(emissions[0], set(range(6, 9)))
    outer = render(emissions[1], set(range(6)))
    if set(inner) != {6, 7, 8} or set(outer) != set(range(6)):
        raise ValueError("emitted sources do not cover the observed binding scopes")
    if set(inner.values()) & set(outer.values()):
        raise ValueError("inner and outer SQL source aliases overlap")
    sql = nested[0]
    projection = re.search(rf"\b{re.escape(inner[6])}\.id AS ([a-z_][a-z_0-9$]*)\b", sql)
    if not projection or not sql.endswith(
            f"AS witnesses WHERE witnesses.{projection[1]} OPERATOR(gql.=) {outer[0]}.id)"):
        raise ValueError("rendered SQL does not join the observed named correlation")
    for _, fragment in emissions[0]["rendered"] + emissions[0]["connections"]:
        if fragment not in sql:
            raise ValueError("nested SQL is missing an observed source or connection")
    return tuple(maps), tuple(inner.items()), tuple(outer.items()), tuple(rows), sql


def main():
    if not os.environ.get("TMPDIR"):
        raise RuntimeError("TMPDIR must designate the user's temporary area")
    with tempfile.TemporaryDirectory(prefix="pggql-exists-scope-", dir=os.environ["TMPDIR"]) as temporary:
        work = Path(temporary)
        work.chmod(0o711)
        repo = work / "repo"
        repo.mkdir()
        for directory in ("src", "sql", "test", "LICENSES", "tools"):
            shutil.copytree(ROOT / directory, repo / directory)
        for filename in ("Makefile.pgxs", "pg_gql.control", "LICENSE", "NOTICE"):
            shutil.copy2(ROOT / filename, repo / filename)
        planner = repo / "src/query/plan.c"
        planner.write_text(instrument_scope(planner.read_text()))
        parser = repo / "src/query/parse.c"
        parser.write_text(instrument_parser(parser.read_text()))
        header = repo / "src/query/query.h"
        header.write_text(instrument_header(header.read_text()))
        seed = """DO $$ DECLARE a gql.graphid; b gql.graphid; x gql.graphid;
                     y gql.graphid; z gql.graphid;
BEGIN
  a := gql.create_node('scope_graph', '{"i":1}');
  b := gql.create_node('scope_graph', '{"i":2}');
  INSERT INTO scope_seed VALUES ('first',a),('second',b);
  x := gql.create_node('scope_graph'); y := gql.create_node('scope_graph');
  z := gql.create_node('scope_graph');
  UPDATE scope_graph.nodes SET labels = ARRAY['Root']
    WHERE id OPERATOR(gql.=) a OR id OPERATOR(gql.=) b;
  PERFORM gql.create_edge('scope_graph',a,x,'Outer');
  PERFORM gql.create_edge('scope_graph',b,y,'Outer');
  PERFORM gql.create_edge('scope_graph',a,z,'Inner');
END $$"""
        drive = work / "drive.sh"
        lines = ["#!/bin/sh", "set -eu",
                 "psql -X -v ON_ERROR_STOP=1 -c 'CREATE EXTENSION pg_gql'",
                 "psql -X -v ON_ERROR_STOP=1 -c \"SELECT gql.create_graph('scope_graph')\"",
                 "psql -X -v ON_ERROR_STOP=1 -c "
                 "'CREATE TABLE scope_seed (marker text PRIMARY KEY, id gql.graphid NOT NULL)'",
                 f"psql -X -v ON_ERROR_STOP=1 -c {shlex.quote(seed)}"]
        for caller in ("query", "request"):
            target = (f"gql.query('scope_graph', '{QUERY}') AS t(root gql.node_value,hit boolean)"
                      if caller == "query" else
                      f"gql.request('{QUERY}') AS t(root gql.node_value,hit boolean)")
            setup = ("DO $$ BEGIN PERFORM gql.request('SESSION SET GRAPH scope_graph'); END $$; "
                     if caller == "request" else "")
            sql = (setup + "SELECT 'ROW|' || coalesce(s.marker,'NULL_OR_UNKNOWN') || '|' || "
                   "coalesce(hit::text,'NULL') FROM " + target +
                   " LEFT JOIN scope_seed s ON (root).id OPERATOR(gql.=) s.id ORDER BY s.marker")
            lines.append(f"psql -X -A -t -v ON_ERROR_STOP=1 -c {shlex.quote(sql)} "
                         f"> /tmp/scope/{caller}.out 2>&1 || "
                         f"{{ cat /tmp/scope/{caller}.out >&2; exit 1; }}")
        flag_sql = f"SELECT * FROM gql.flag('{QUERY}', 'scope_graph')"
        lines.append(f"psql -X -A -t -v ON_ERROR_STOP=1 -c {shlex.quote(flag_sql)} "
                     "> /tmp/scope/flag.out 2>&1 || { cat /tmp/scope/flag.out >&2; exit 1; }")
        drive.write_text("\n".join(lines) + "\n")
        observations = []
        for image, version in zip(IMAGES, ("18.7", "19.0"), strict=True):
            run_scope_guest(work, image, version,
                            "make -s -f Makefile.pgxs clean && "
                            "make -s -j2 -f Makefile.pgxs && make -s -f Makefile.pgxs install && "
                            "mkdir -m 777 /tmp/scope && "
                            "runuser -u postgres -- sh tools/test-container.sh sh /work/drive.sh && "
                            "cp /tmp/scope/*.out /work/")
            flag = (work / "flag.out").read_text()
            version_observations = []
            for caller in ("query", "request"):
                observation = validate_observation((work / (caller + ".out")).read_text(), flag)
                print(f"{image} {caller}: map/aliases/rows/sql={observation}", flush=True)
                version_observations.append(observation)
            if version_observations[0] != version_observations[1]:
                raise ValueError(f"{image}: query/request observations differ")
            observations.append(version_observations[0])
        if observations[0] != observations[1]:
            raise ValueError("PG18 and PG19 observations differ")


if __name__ == "__main__":
    main()
