# SPDX-License-Identifier: MIT

import argparse
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile
from collections import Counter, defaultdict

from bench_read import compare, write_table


HERE = Path(__file__).resolve().parent
GROUPS = 64
INPUT_GROUPS = (0, 17, 34, 51)
FIXED = "(a:Vertex)-[:LINK]->(b)-[:LINK]->(c:Vertex)"
PATTERNS = {
    "fixed": FIXED,
    "selective": FIXED,
    "wide": FIXED,
    "fork": FIXED + ", (b)-[:LINK]->(d)",
    "cycle": FIXED + "-[:`CLOSE`]->(a)",
    "bounded": "(a:Vertex)-[:LINK]->{1,2}(c:Vertex)",
    "segmented": "(a:Vertex)-[:LINK]->{1,2}(c:Vertex)-[:`CLOSE`]->(a)",
    "distinct": FIXED,
    "topn": FIXED,
}


def statements(name, pattern):
    gql_filter = "GRAPH_ID(a) = $a"
    age_filter = "id(a) = %1$s"
    neo_filter = ""
    if name == "selective":
        gql_filter += " AND GRAPH_ID(c) = $c"
        age_filter += " AND id(c) = %2$s"
        neo_filter = " WHERE c.sid = $c"
    elif name == "fork":
        gql_filter += " AND GRAPH_ID(c) <> GRAPH_ID(d)"
        age_filter += " AND id(c) <> id(d)"
        neo_filter = " WHERE c <> d"

    mode = " TRAIL" if name in ("bounded", "segmented") else ""
    result = "DISTINCT " if name == "distinct" else ""
    gql_result = result + "CAST(c.sid AS BIGINT) AS sid"
    cypher_result = result + "c.sid AS sid"
    if name == "wide":
        gql_result += ", CAST(c.payload AS STRING) AS payload"
        cypher_result += ", c.payload AS payload"
    elif name == "fork":
        gql_result += ", CAST(d.sid AS BIGINT) AS other"
        cypher_result += ", d.sid AS other"
    elif name == "topn":
        order = " ORDER BY hits DESC, sid LIMIT 8"
        gql_result += ", COUNT(*) AS hits GROUP BY sid" + order
        cypher_result += ", count(*) AS hits" + order

    age_pattern = pattern.replace("[:LINK]->{1,2}", "[:LINK*1..2]->")
    neo_pattern = pattern.replace("(a:Vertex)", "(a:Vertex {sid:$a})", 1)
    return (
        f"MATCH{mode} {pattern} WHERE {gql_filter} RETURN {gql_result}",
        f"MATCH {age_pattern} WHERE {age_filter} RETURN {cypher_result}",
        f"MATCH {neo_pattern} USING INDEX SEEK a:Vertex(sid){neo_filter} RETURN {cypher_result}",
    )


def prepare(fixture, width):
    vertices = {}
    edges = {"link": [], "close": []}
    starts = []
    for group in range(GROUPS):
        root = group * (2 * width + 1) + 1
        first_leaf = root + width + 1
        degree = width // 4 + group % 4
        if group in INPUT_GROUPS:
            starts.append((root, first_leaf))
        for sid in range(root, first_leaf + width):
            vertices[sid] = hashlib.shake_128(str(sid).encode("ascii")).hexdigest(512)
        for i in range(width):
            mid = root + i + 1
            edges["link"].append((root, mid))
            for step in range(degree):
                edges["link"].append((mid, first_leaf + (i + step) % width))
            if i % 4 == group % 4:
                edges["close"].append((first_leaf + i, root))
        edges["link"].append((root, root + 1))

    adjacency = {kind: defaultdict(list) for kind in edges}
    for kind, pairs in edges.items():
        for src, dst in pairs:
            adjacency[kind][src].append(dst)
    link, close = adjacency["link"], adjacency["close"]
    expected = {}
    inputs = []
    for seq, (root, leaf) in enumerate(starts, 1):
        two_hops = [c for m in link[root] for c in link[m]]
        bounded = link[root] + two_hops
        counts = Counter(two_hops)
        rows = {
            "fixed": [{"sid": c} for c in two_hops],
            "selective": [{"sid": c} for c in two_hops if c == leaf],
            "wide": [{"sid": c, "payload": vertices[c]} for c in two_hops],
            "fork": [{"sid": c, "other": d} for m in link[root]
                     for c in link[m] for d in link[m] if c != d],
            "cycle": [{"sid": c} for c in two_hops for d in close[c] if d == root],
            "bounded": [{"sid": c} for c in bounded],
            "segmented": [{"sid": c} for c in bounded for d in close[c] if d == root],
            "distinct": [{"sid": c} for c in counts],
            "topn": [{"sid": c, "hits": n}
                     for c, n in sorted(counts.items(), key=lambda item: (-item[1], item[0]))[:8]],
        }
        for name, pattern in PATTERNS.items():
            inputs.append((name, seq, root, leaf, *statements(name, pattern)))
            expected[name, seq] = rows[name]

    write_table(fixture, "vertex", ("sid", "payload"), vertices.items())
    for kind, pairs in edges.items():
        write_table(fixture, kind, ("src", "dst"), pairs)
    write_table(fixture, "parameters", ("workload", "seq", "a", "c", "gql", "age", "neo"), inputs)
    return expected, (len(vertices), len(edges["link"]), len(edges["close"]))


def main():
    parser = argparse.ArgumentParser(description="Compare synthetic read patterns across three graph engines")
    parser.add_argument("pggql_image")
    parser.add_argument("age_image")
    parser.add_argument("neo4j_image")
    parser.add_argument("cpus")
    parser.add_argument("memory")
    parser.add_argument("--engines", nargs="+", choices=("pggql", "age", "neo4j"),
                        default=("pggql", "age", "neo4j"))
    parser.add_argument("--width", type=int, default=16, choices=range(8, 65), metavar="8..64")
    parser.add_argument("--warmup", type=int, default=10, choices=range(1, 101), metavar="1..100")
    parser.add_argument("--samples", type=int, default=30, choices=range(1, 201), metavar="1..200")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="pggql-patterns-") as directory:
        fixture = Path(directory).resolve()
        expected, counts = prepare(fixture, args.width)
        print(f"# read patterns width={args.width} inputs={len(INPUT_GROUPS)} warmup={args.warmup} "
              f"samples={args.samples} cpus={args.cpus} memory={args.memory}")
        print("# vertices=%d link=%d close=%d" % counts)
        for path in sorted(fixture.glob("*.csv")):
            print(f"# fixture={path.name} sha256={hashlib.sha256(path.read_bytes()).hexdigest()}")
        for name in PATTERNS:
            counts_by_input = [len(expected[name, seq]) for seq in range(1, len(INPUT_GROUPS) + 1)]
            print(f"# {name} rows: " + ",".join(map(str, counts_by_input)))
        compare(args, fixture, expected, {"loaded": counts}, HERE / "bench-patterns.sql",
                "BenchPatterns.java", unordered=PATTERNS.keys() - {"topn"})


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Read pattern benchmark: {error}")
