#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Observe sibling correlated EXISTS with a user name resembling a SQL alias."""
import os
from pathlib import Path
import re
import shlex
import shutil
import tempfile

from check_exists_scope import decode_scope_trace, instrument_scope, run_scope_guest
from check_path_collector import (IMAGES, ROOT, instrument_header, instrument_parser,
                                  replace_once, validate_rendered)

QUERY = ("MATCH (g1:Root)-[:Outer]->() RETURN g1 AS root, "
         "EXISTS { (g1)-[:Alpha]->() } AS lhs, EXISTS { (g1)-[:Beta]->() } AS rhs")


def instrument_names(source):
    source = instrument_scope(source)
    return replace_once(
        source, '\telog(NOTICE, "PTRACE bind %d %d %d %d %d", pattern, binding, '
        'trace_before, node, name == NULL);\n',
        '\telog(NOTICE, "PTRACE bind %d %d %d %d %d", pattern, binding, '
        'trace_before, node, name == NULL);\n'
        '\telog(NOTICE, "CTRACE name %d %s", binding, name == NULL ? "<anonymous>" : name);\n')


def public_rows(text, phase):
    actual = [line for line in text.splitlines() if line.startswith("ROW|")]
    expected = {
        "original": ["ROW|first|true|false", "ROW|second|false|true"],
        "swapped": ["ROW|first|false|true", "ROW|second|true|false"],
    }[phase]
    if actual != expected:
        raise ValueError(f"{phase}: unexpected public bag {actual}")
    return tuple(actual)


def check_flag(text):
    lines = [line for line in text.splitlines() if not line.startswith("NOTICE:  PTRACE ")]
    if lines:
        raise ValueError(f"feature flags present: {lines}")


def validate_trace(text, phase):
    rows = public_rows(text, phase)
    decoded, emissions, maps, names, nested, _ = decode_scope_trace(text, binding_names=True)
    tokens = [value for kind, value in decoded if kind == "token"]
    events = [(kind, value) for kind, value in decoded if kind != "token"]
    anchors = ((7, 16, 27), (58, 62, 73), (95, 99, 109))
    expected_tokens = [(node, offset, offset) for triple in anchors
                       for node, offset in zip((1, 0, 1), triple, strict=True)]
    if tokens != expected_tokens:
        raise ValueError("unexpected parsed token anchors")
    for node, offset, _ in tokens:
        if QUERY.encode()[offset - 1:offset] != (b"(" if node else b"-"):
            raise ValueError("token anchor does not point into the actual query")
    owners = [value[1] for kind, value in events if kind == "owner"]
    if len(owners) != 3 or len(set(owners)) != 3 or min(owners) < 1:
        raise ValueError("expected three distinct observed pattern owners")
    expected = []
    for owner, index, (start, edge, end) in zip(owners, (0, 3, 3), anchors, strict=True):
        expected += [
            ("owner", (0, owner)),
            ("bind", (0, index, index, 1, 0)),
            ("node", (0, 0, index, 0)),
            ("resolved_anchor", (owner, 1, 0, start, start)),
            ("bind", (0, index + 1, index + 1, 0, 1)),
            ("edge", (0, 0, index + 1, index + 1, 1, 0)),
            ("resolved_anchor", (owner, 0, 0, edge, edge)),
            ("bind", (0, index + 2, index + 2, 1, 1)),
            ("node", (0, 1, index + 2, 1)),
            ("resolved_anchor", (owner, 1, 1, end, end)),
            ("end", (index, index + 3)),
        ]
    if events != expected:
        raise ValueError("scope allocation, owner, ordinal or anchor mismatch")
    if names != [(i, n) for index in (0, 3, 3) for i, n in (
            (index, "g1"), (index + 1, "<anonymous>"), (index + 2, "<anonymous>"))]:
        raise ValueError(f"unexpected actual binding names: {names}")
    if maps != [(3, 0, 1, 0), (4, -1, 0, 1), (5, -1, 1, 1)] * 2:
        raise ValueError(f"unexpected sibling correlation mapping: {maps}")
    if len(emissions) != 3 or len(nested) != 2:
        raise ValueError("expected two sibling and one outer emitter")

    def render(group, index):
        binds = [(0, index, index, 1, 0), (0, index + 1, index + 1, 0, 1),
                 (0, index + 2, index + 2, 1, 1)]
        kinds = ["node", "edge", "node"]
        positions = [(0, 0, index, 0), (0, 0, index + 1, index + 1, 1, 0),
                     (0, 1, index + 2, 1)]
        if group["sources"] != [(index, 0, 0), (index + 1, 1, 0), (index + 2, 1, 0)]:
            raise ValueError("emitted source classification does not match bindings")
        return dict(validate_rendered("sibling", binds, positions, kinds, group["sources"],
                                      group["relations"], group["rendered"], group["connections"]))

    left = render(emissions[0], 3)
    right = render(emissions[1], 3)
    outer = render(emissions[2], 0)
    for group, aliases, sql, label in zip(emissions[:2], (left, right), nested,
                                          ("Alpha", "Beta"), strict=True):
        projection = re.search(rf"\b{re.escape(aliases[3])}\.id AS ([a-z_][a-z_0-9$]*)\b", sql)
        if not projection or not sql.endswith(
                f"AS witnesses WHERE witnesses.{projection[1]} OPERATOR(gql.=) {outer[0]}.id)"):
            raise ValueError("child SQL does not join the observed outer binding")
        if f"{aliases[4]}.label OPERATOR(pg_catalog.=) '{label}'::pg_catalog.text" not in sql:
            raise ValueError("child label mismatch or swapped child SQL")
        for _, fragment in group["rendered"] + group["connections"]:
            if fragment not in sql:
                raise ValueError("nested SQL is missing an observed source or connection")
    if outer[1] != names[0][1]:
        raise ValueError("outer anonymous edge alias does not equal the observed user name")
    if left != right:
        raise ValueError("sibling aliases are not reused in their separate SQL scopes")
    return tuple(maps), tuple(left.items()), tuple(right.items()), tuple(outer.items()), rows, tuple(nested)


def rename_emitted_alias(text, emission, old):
    lines = []
    current = -1
    changed = 0
    for line in text.splitlines():
        if "PTRACE relations " in line:
            current += 1
        if current == emission and any(event in line for event in (
                "PTRACE rendered ", "PTRACE connection ", "CTRACE nested_sql ")):
            line, count = re.subn(rf"\b{re.escape(old)}\b", old + "_renamed", line)
            changed += count
        lines.append(line)
    if changed < 2:
        raise ValueError("alias mutation did not rename both declaration and use")
    return "\n".join(lines)


def reject_mutations(text, phase):
    mutations = (
        ("CTRACE name 0 g1", "CTRACE name 0 g0"),
        ("CTRACE map 3 0 1 0", "CTRACE map 3 1 1 0"),
        ("CTRACE map 4 -1 0 1", "CTRACE map 4 1 0 1"),
        ("witnesses.g3_id OPERATOR(gql.=) g0.id",
         "witnesses.g3_id OPERATOR(gql.=) g1.id"),
        ("'Alpha'::pg_catalog.text", "'Beta'::pg_catalog.text"),
        ("ROW|first|", "ROW|NULL_OR_UNKNOWN|"),
    )
    for old, new in mutations:
        if old not in text:
            raise ValueError(f"mutation target was not observed: {old}")
        try:
            validate_trace(text.replace(old, new, 1), phase)
        except ValueError:
            continue
        raise ValueError(f"checker accepted mutated observation: {old}")
    observed = validate_trace(text, phase)
    for emission, old, reason in (
            (2, dict(observed[3])[1],
             "outer anonymous edge alias does not equal the observed user name"),
            (0, dict(observed[1])[4],
             "sibling aliases are not reused in their separate SQL scopes")):
        try:
            validate_trace(rename_emitted_alias(text, emission, old), phase)
        except ValueError as error:
            if str(error) != reason:
                raise ValueError(f"consistent alias rename broke more than its witness: {error}") from error
        else:
            raise ValueError(f"checker accepted consistent alias rename in emitter {emission}")


def main():
    if not os.environ.get("TMPDIR"):
        raise RuntimeError("TMPDIR must designate the user's temporary area")
    with tempfile.TemporaryDirectory(prefix="pggql-sibling-exists-", dir=os.environ["TMPDIR"]) as temporary:
        work = Path(temporary)
        work.chmod(0o711)
        repo = work / "repo"
        repo.mkdir()
        for directory in ("src", "sql", "test", "LICENSES", "tools"):
            shutil.copytree(ROOT / directory, repo / directory)
        for filename in ("Makefile.pgxs", "pg_gql.control", "LICENSE", "NOTICE"):
            shutil.copy2(ROOT / filename, repo / filename)
        probes = work / "probes"
        probes.mkdir()
        originals = work / "originals"
        originals.mkdir()
        for filename, instrument in (("plan.c", instrument_names), ("parse.c", instrument_parser),
                                     ("query.h", instrument_header)):
            source = (repo / "src/query" / filename).read_text()
            (originals / filename).write_text(source)
            (probes / filename).write_text(instrument(source))
        seed = """DO $$ DECLARE a gql.graphid; b gql.graphid; x gql.graphid; y gql.graphid;
BEGIN
  a := gql.create_node('scope_graph'); b := gql.create_node('scope_graph');
  x := gql.create_node('scope_graph'); y := gql.create_node('scope_graph');
  INSERT INTO scope_seed VALUES ('first',a),('second',b);
  UPDATE scope_graph.nodes SET labels = ARRAY['Root']
    WHERE id OPERATOR(gql.=) a OR id OPERATOR(gql.=) b;
  PERFORM gql.create_edge('scope_graph',a,x,'Outer');
  PERFORM gql.create_edge('scope_graph',b,y,'Outer');
  PERFORM gql.create_edge('scope_graph',a,x,'Alpha');
  PERFORM gql.create_edge('scope_graph',b,y,'Beta');
END $$"""
        drive = work / "drive.sh"
        lines = ["#!/bin/sh", "set -eu",
                 "psql -X -v ON_ERROR_STOP=1 -c 'CREATE EXTENSION pg_gql'",
                 "psql -X -v ON_ERROR_STOP=1 -c \"SELECT gql.create_graph('scope_graph')\"",
                 "psql -X -v ON_ERROR_STOP=1 -c "
                 "'CREATE TABLE scope_seed (marker text PRIMARY KEY, id gql.graphid NOT NULL)'",
                 f"psql -X -v ON_ERROR_STOP=1 -c {shlex.quote(seed)}"]
        for phase in ("original", "swapped"):
            if phase == "swapped":
                lines.append('psql -X -v ON_ERROR_STOP=1 -c "UPDATE scope_graph.edges '
                             "SET label = CASE label WHEN 'Alpha' THEN 'Beta' "
                             "WHEN 'Beta' THEN 'Alpha' ELSE label END\"")
            reference = (
                "SELECT 'ROW|' || s.marker || '|' || "
                "(EXISTS (SELECT 1 FROM scope_graph.edges e JOIN scope_graph.nodes n "
                "ON n.id OPERATOR(gql.=) e.target WHERE e.source OPERATOR(gql.=) s.id "
                "AND e.label = 'Alpha'))::text || '|' || "
                "(EXISTS (SELECT 1 FROM scope_graph.edges e JOIN scope_graph.nodes n "
                "ON n.id OPERATOR(gql.=) e.target WHERE e.source OPERATOR(gql.=) s.id "
                "AND e.label = 'Beta'))::text FROM scope_seed s ORDER BY s.marker")
            output = f'/tmp/sibling/"$1"_{phase}_reference.out'
            lines.append(f"psql -X -A -t -v ON_ERROR_STOP=1 -c {shlex.quote(reference)} "
                         f"> {output} 2>&1 || {{ cat {output} >&2; exit 1; }}")
            for caller in ("query", "request"):
                target = (f"gql.query('scope_graph', '{QUERY}')" if caller == "query"
                          else f"gql.request('{QUERY}')")
                setup = ("DO $$ BEGIN PERFORM gql.request('SESSION SET GRAPH scope_graph'); END $$; "
                         if caller == "request" else "")
                sql = (setup + "SELECT 'ROW|' || coalesce(s.marker,'NULL_OR_UNKNOWN') || '|' || "
                       "coalesce(lhs::text,'NULL') || '|' || coalesce(rhs::text,'NULL') FROM " +
                       target + " AS t(root gql.node_value,lhs boolean,rhs boolean)"
                       " LEFT JOIN scope_seed s ON (root).id OPERATOR(gql.=) s.id ORDER BY s.marker")
                output = f'/tmp/sibling/"$1"_{phase}_{caller}.out'
                lines.append(f"psql -X -A -t -v ON_ERROR_STOP=1 -c {shlex.quote(sql)} "
                             f"> {output} 2>&1 || {{ cat {output} >&2; exit 1; }}")
            flag_sql = f"SELECT * FROM gql.flag('{QUERY}', 'scope_graph')"
            output = f'/tmp/sibling/"$1"_{phase}_flag.out'
            lines.append(f"psql -X -A -t -v ON_ERROR_STOP=1 -c {shlex.quote(flag_sql)} "
                         f"> {output} 2>&1 || {{ cat {output} >&2; exit 1; }}")
        drive.write_text("\n".join(lines) + "\n")
        observations = []
        for image, version in zip(IMAGES, ("18.7", "19.0"), strict=True):
            run_scope_guest(work, image, version,
                            "cp /work/originals/plan.c /work/originals/parse.c "
                            "/work/originals/query.h src/query/ && make -s -f Makefile.pgxs clean && "
                            "make -s -j2 -f Makefile.pgxs && make -s -f Makefile.pgxs install && "
                            "mkdir -m 777 /tmp/sibling && "
                            "runuser -u postgres -- sh tools/test-container.sh sh /work/drive.sh plain && "
                            "cp /work/probes/plan.c /work/probes/parse.c /work/probes/query.h src/query/ && "
                            "make -s -f Makefile.pgxs clean && make -s -j2 -f Makefile.pgxs && "
                            "make -s -f Makefile.pgxs install && "
                            "runuser -u postgres -- sh tools/test-container.sh sh /work/drive.sh traced && "
                            "cp /tmp/sibling/*.out /work/")
            per_version = []
            for phase in ("original", "swapped"):
                for build in ("plain", "traced"):
                    flag = (work / f"{build}_{phase}_flag.out").read_text()
                    if build == "plain" and "PTRACE " in flag:
                        raise ValueError("plain flag unexpectedly contains instrumentation")
                    check_flag(flag)
                    reference = (work / f"{build}_{phase}_reference.out").read_text()
                    if "PTRACE " in reference or "CTRACE " in reference:
                        raise ValueError("SQL reference unexpectedly contains instrumentation")
                    public_rows(reference, phase)
                per_caller = []
                for caller in ("query", "request"):
                    plain_text = (work / f"plain_{phase}_{caller}.out").read_text()
                    if "PTRACE " in plain_text or "CTRACE " in plain_text:
                        raise ValueError("plain execution unexpectedly contains instrumentation")
                    plain = public_rows(plain_text, phase)
                    trace = (work / f"traced_{phase}_{caller}.out").read_text()
                    observed = validate_trace(trace, phase)
                    reject_mutations(trace, phase)
                    if plain != observed[4]:
                        raise ValueError(f"{image}: instrumented and plain public bags differ")
                    print(f"{image} {phase} {caller}: map/aliases/rows/sql={observed}", flush=True)
                    per_caller.append(observed)
                if per_caller[0] != per_caller[1]:
                    raise ValueError(f"{image}: query/request observations differ")
                per_version.append(per_caller[0])
            observations.append(per_version)
        if observations[0] != observations[1]:
            raise ValueError("PG18 and PG19 observations differ")


if __name__ == "__main__":
    main()
