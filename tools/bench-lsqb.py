# SPDX-License-Identifier: MIT

import argparse
from collections import Counter, defaultdict
import csv
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

from bench_read import compare, extract_tar_safely, safe_child_path, write_table


HERE = Path(__file__).resolve().parent
LSQB_REVISION = "3e455f6255cbbf017f0bcb0144b50d3f1b582f58"
ARCHIVE_HASHES = {
    "example": "fbf9ab8ce197fea786d1d94f2cf7df499a419292a089cef6644b60d0da0019a8",
    "0.1": "20b08cfbc0b765bb066135a4c8d99367fb4f0d5c500a63b725e258dcb91b7005",
}
# ldbc/lsqb expected-output/expected-output.csv at LSQB_REVISION.
EXPECTED_COUNTS = {
    "example": {"q1": 8, "q2": 3, "q4": 8, "q5": 3},
    "0.1": {"q1": 8773828, "q2": 82990, "q4": 784511, "q5": 1079722},
}
EDGES = (
    ("City", "isPartOf", "Country", "IS_PART_OF"),
    ("Person", "isLocatedIn", "City", "IS_LOCATED_IN"),
    ("Forum", "hasMember", "Person", "HAS_MEMBER"),
    ("Forum", "containerOf", "Post", "CONTAINER_OF"),
    ("Comment", "replyOf", "Post", "REPLY_OF"),
    ("Comment", "replyOf", "Comment", "REPLY_OF"),
    ("Comment", "hasTag", "Tag", "HAS_TAG"),
    ("Post", "hasTag", "Tag", "HAS_TAG"),
    ("Tag", "hasType", "TagClass", "HAS_TYPE"),
    ("Person", "knows", "Person", "KNOWS"),
    ("Comment", "hasCreator", "Person", "HAS_CREATOR"),
    ("Post", "hasCreator", "Person", "HAS_CREATOR"),
    ("Person", "likes", "Comment", "LIKES"),
    ("Person", "likes", "Post", "LIKES"),
)
PATTERNS = {
    "q1": """
        (:TagClass)<-[:HAS_TYPE]-(:Tag)<-[:HAS_TAG]-(:Comment)-[:REPLY_OF]->(:Post)
                    <-[:CONTAINER_OF]-(:Forum)-[:HAS_MEMBER]->(:Person)
                    -[:IS_LOCATED_IN]->(:City)-[:IS_PART_OF]->(:Country)
    """,
    "q2": """
        (c:Comment)-[:REPLY_OF]->(p:Post)-[:HAS_CREATOR]->(author:Person),
        (c)-[:HAS_CREATOR]->(replier:Person)-[:KNOWS]-(author)
    """,
    # A REPLY_OF target is already a Post or Comment by construction.
    "q4": """
        (:Comment)-[:REPLY_OF]->(m)-[:HAS_TAG]->(:Tag),
        (m)-[:HAS_CREATOR]->(:Person), (:Person)-[:LIKES]->(m)
    """,
    "q5": """
        (x:Tag)<-[:HAS_TAG]-(c:Comment)-[:REPLY_OF]->(m)-[:HAS_TAG]->(y:Tag)
    """,
}
ANALYTICS = {
    "country_membership": (
        "(:Forum)-[:HAS_MEMBER]->(p:Person)-[:IS_LOCATED_IN]->(:City)-[:IS_PART_OF]->(c:Country)",
        "c", "p", "ORDER BY bucket",
    ),
    "forum_replies": (
        "(f:Forum)-[:CONTAINER_OF]->(p:Post)<-[:REPLY_OF]-(:Comment)",
        "f", "p", "ORDER BY path_count DESC, bucket LIMIT 20",
    ),
}


def extract(work, archive, scale):
    dataset = f"social-network-sf{scale}-projected-fk"
    if scale == "example":
        name = f"lsqb-{LSQB_REVISION}.tar.gz"
        url = f"https://codeload.github.com/ldbc/lsqb/tar.gz/{LSQB_REVISION}"
        members = ["--strip-components", "2", f"lsqb-{LSQB_REVISION}/data/{dataset}"]
    else:
        name = f"{dataset}.tar.zst"
        url = "https://datasets.ldbcouncil.org/lsqb/" + name
        members = []
    if archive is None:
        archive = safe_child_path(work, name)
        subprocess.run(["curl", "-fsSL", "--retry", "2", "-o", str(archive), url], check=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != ARCHIVE_HASHES[scale]:
        raise ValueError(f"SHA-256 mismatch: {archive}")
    extract_tar_safely(archive, work, members)
    print(f"# archive={name} sha256={ARCHIVE_HASHES[scale]}")
    return safe_child_path(work, dataset)


def id_rows(source, table, columns):
    with safe_child_path(source, f"{table}.csv").open(encoding="utf-8", newline="") as stream:
        reader = csv.reader(stream, delimiter="|")
        if next(reader, [])[:len(columns)] != list(columns):
            raise ValueError(f"unexpected column header for {table}")
        for row in reader:
            if len(row) < len(columns):
                raise ValueError(f"incomplete row in {table} at line {reader.line_num}")
            yield tuple(map(int, row[:len(columns)]))


def endpoints(source, start, relationship, end):
    return id_rows(source, f"{start}_{relationship}_{end}", (f":START_ID({start})", f":END_ID({end})"))


def analytics_rows(source, ids, query):
    # Fold source edge multiplicities before scoring groups, without using the engine queries.
    groups = defaultdict(Counter)
    if query == "country_membership":
        memberships = Counter(person for _, person in endpoints(source, "Forum", "hasMember", "Person"))
        countries = defaultdict(list)
        for city, country in endpoints(source, "City", "isPartOf", "Country"):
            countries[city].append(country)
        for person, city in endpoints(source, "Person", "isLocatedIn", "City"):
            if memberships[person]:
                for country in countries[city]:
                    groups[ids["Country", country]][person] += memberships[person]
    elif query == "forum_replies":
        replies = Counter(post for _, post in endpoints(source, "Comment", "replyOf", "Post"))
        for forum, post in endpoints(source, "Forum", "containerOf", "Post"):
            if replies[post]:
                groups[ids["Forum", forum]][post] += replies[post]
    else:
        raise ValueError(f"no analytics oracle for {query}")

    rows = [dict(bucket=bucket, path_count=sum(counts.values()), entity_count=len(counts))
            for bucket, counts in groups.items()]
    if query == "forum_replies":
        return sorted(rows, key=lambda row: (-row["path_count"], row["bucket"]))[:20]
    return sorted(rows, key=lambda row: row["bucket"])


def prepare(source, fixture, queries, analytics, scale):
    ids = {}
    labels = sorted({label for src, _, dst, _ in EDGES for label in (src, dst)})
    for label in labels:
        for sid, in id_rows(source, label, (f"id:ID({label})",)):
            key = label, sid
            if key in ids:
                raise ValueError(f"duplicate {label} ID: {sid}")
            ids[key] = len(ids) + 1
    edges = []
    for src, relation, dst, label in EDGES:
        for a, b in endpoints(source, src, relation, dst):
            edges.append((ids[src, a], ids[dst, b], label))
    inputs = []
    expected = {}
    for name in queries:
        if analytics:
            pattern, group, entity, order = ANALYTICS[name]
            counts = f"COUNT(*) AS path_count, COUNT(DISTINCT {entity}) AS entity_count"
            gql = (f"MATCH {pattern} RETURN CAST({group}.sid AS BIGINT) AS bucket, {counts} "
                   f"GROUP BY bucket {order}")
            cypher = f"MATCH {pattern} RETURN {group}.sid AS bucket, {counts} {order}"
            inputs.append((name, 1, gql, cypher, cypher))
            expected[name, 1] = analytics_rows(source, ids, name)
            continue
        match = f"MATCH {' '.join(PATTERNS[name].split())}"
        gql = age = neo = match
        if name == "q5":
            gql += " WHERE GRAPH_ID(x) <> GRAPH_ID(y)"
            age += " WHERE id(x) <> id(y)"
            neo += " WHERE x <> y"
        inputs.append((name, 1, gql + " RETURN COUNT(*) AS hits",
                       age + " RETURN count(*) AS hits", neo + " RETURN count(*) AS hits"))
        expected[name, 1] = [{"hits": EXPECTED_COUNTS[scale][name]}]
    write_table(fixture, "vertex", ("sid", "label"), ((sid, label) for (label, _), sid in ids.items()))
    write_table(fixture, "edge", ("src", "dst", "label"), edges)
    write_table(fixture, "parameters", ("workload", "seq", "gql", "age", "neo"), inputs)
    return (len(ids), len(edges)), expected


def main():
    parser = argparse.ArgumentParser(description="Compare LSQB or BI-style reads on the projected-FK graph")
    parser.add_argument("pggql_image")
    parser.add_argument("age_image")
    parser.add_argument("neo4j_image")
    parser.add_argument("cpus")
    parser.add_argument("memory")
    parser.add_argument("--engines", nargs="+", choices=("pggql", "age", "neo4j"),
                        default=("pggql", "age", "neo4j"))
    parser.add_argument("--scale", choices=ARCHIVE_HASHES, default="0.1")
    parser.add_argument("--archive", type=Path, help="local archive for the selected scale")
    parser.add_argument("--suite", choices=("lsqb", "analytics"), default="lsqb")
    parser.add_argument("--queries", nargs="+", choices=(*PATTERNS, *ANALYTICS),
                        help="run selected queries (LSQB defaults: Q1/Q2/Q4/Q5 on example, Q4/Q5 on SF0.1; "
                             "analytics default: both analytical queries)")
    parser.add_argument("--warmup", type=int, default=2, choices=range(1, 21), metavar="1..20")
    parser.add_argument("--samples", type=int, default=6, choices=range(1, 101), metavar="1..100")
    parser.add_argument("--pggql-edge-indexes", choices=("off", "covering"), default="off",
                        help="add benchmark-only label-leading edge indexes (default: built-in indexes only)")
    parser.add_argument("--pggql-label-statistics", type=int, choices=range(1, 10001), metavar="N",
                        help="override the statistics target on pggql node and edge labels before ANALYZE")
    parser.add_argument("--pggql-profile", choices=("off", "on"), default="off",
                        help="log pggql's nested SQL plans and buffers after the timed rounds")
    parser.add_argument("--pggql-join-mode", choices=("default", "no-nestloop", "hash-preferred"),
                        default="default",
                        help="pggql-only diagnostic: discourage nested loops, or also discourage "
                             "merge joins and default to 32 MB work_mem (hash-preferred)")
    parser.add_argument("--pggql-work-mem-mb", type=int,
                        help="override pggql's read-session work_mem independently of join mode")
    parser.add_argument("--pggql-fixed-cycle-count", choices=("auto", "off", "on"), default="auto",
                        help="leave the server default or override automatic fixed-cycle counting")
    parser.add_argument("--pggql-fixed-leaf-count", choices=("auto", "off", "on"), default="auto",
                        help="leave the server default or override fixed-pattern leaf optimizations")
    args = parser.parse_args()
    if args.pggql_work_mem_mb is not None and args.pggql_work_mem_mb < 1:
        parser.error("--pggql-work-mem-mb must be positive")
    analytics = args.suite == "analytics"
    allowed = ANALYTICS if analytics else PATTERNS
    defaults = tuple(allowed) if analytics or args.scale == "example" else ("q4", "q5")
    queries = args.queries or defaults
    if len(queries) != len(set(queries)):
        parser.error("--queries must not repeat a workload")
    if not set(queries) <= allowed.keys():
        parser.error(f"--suite {args.suite} allows only: {', '.join(allowed)}")
    with tempfile.TemporaryDirectory(prefix="pggql-lsqb-") as directory:
        work = Path(directory).resolve()
        fixture = work / "fixture"
        fixture.mkdir()
        print(f"# LSQB projected-FK dataset suite={args.suite} scale={args.scale} queries={','.join(queries)} "
              f"warmup={args.warmup} samples={args.samples} "
              f"cpus={args.cpus} memory={args.memory}")
        counts, expected = prepare(extract(work, args.archive, args.scale), fixture, queries, analytics, args.scale)
        print(f"# pggql edge indexes: {args.pggql_edge_indexes}")
        print(f"# pggql join mode: {args.pggql_join_mode}", flush=True)
        pg_vars = [f"analytics={'on' if analytics else 'off'}",
                   f"covering_edges={'on' if args.pggql_edge_indexes == 'covering' else 'off'}",
                   f"pggql_profile={args.pggql_profile}",
                   f"pggql_join_mode={args.pggql_join_mode}"]
        if args.pggql_label_statistics is not None:
            print(f"# pggql label statistics target: {args.pggql_label_statistics}", flush=True)
            pg_vars.append(f"label_statistics={args.pggql_label_statistics}")
        if args.pggql_work_mem_mb is not None:
            print(f"# pggql work_mem override: {args.pggql_work_mem_mb}MB")
            pg_vars.append(f"pggql_work_mem={args.pggql_work_mem_mb}MB")
        if args.pggql_fixed_cycle_count != "auto":
            pg_vars.append(f"pggql_fixed_cycle_count={args.pggql_fixed_cycle_count}")
        if args.pggql_fixed_leaf_count != "auto":
            pg_vars.append(f"pggql_fixed_leaf_count={args.pggql_fixed_leaf_count}")
        print(f"# pggql fixed cycle count: {args.pggql_fixed_cycle_count}", flush=True)
        print(f"# pggql fixed leaf count: {args.pggql_fixed_leaf_count}", flush=True)
        print("# vertices=%d edges=%d" % counts)
        for name in queries:
            if analytics:
                print(f"# {name} expected rows={len(expected[name, 1])}")
            else:
                print(f"# {name} expected count={EXPECTED_COUNTS[args.scale][name]}")
        compare(args, fixture, expected, {"loaded": counts}, HERE / "bench-lsqb.sql", "BenchLsqb.java",
                pg_vars=pg_vars)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"LSQB benchmark: {error}")
