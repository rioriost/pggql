# SPDX-License-Identifier: MIT

import argparse
import csv
import hashlib
import heapq
from pathlib import Path
import subprocess
import sys
import tempfile
from collections import Counter, defaultdict, deque

from bench_read import compare, extract_tar_safely, safe_child_path, write_table


HERE = Path(__file__).resolve().parent
SNB_URL = "https://datasets.ldbcouncil.org/"
ARCHIVE_HASHES = {
    "0.1": ("5c476e25e9074f5b37cfe569f718aa43bef0187747b2c3bb2f02d5714c96820b",
            "c1ac2db1c1b8166dd2d466341e9682fb92e12d856f0b40e1be65da9cb9d008ff"),
    "0.3": ("07a403a93d0f1136d7c8564ca2cf8fdcb408a6e1d46a730cf1a4ca71a64c29e1",
            "0cb1a5a950a57dd398fec640f711addb2cc28dfc1029b58e5ec76c20ed6990c4"),
    "1": ("3c34eca7f8e8632d5f3bf95921d3adc9cf0dce080acd6a94e3d2624ab704eb63",
          "35ed6bd8d86e9911b826421a0d514a764b2141c09e6a0df087239ae0b1d595cb"),
}
COLUMNS = {
    "is3": ("person_id", "first_name", "last_name", "created"),
    "ic6": ("tag_name", "post_count"),
    "ic8": ("person_id", "first_name", "last_name", "comment_id", "content", "created"),
    "ic9": ("person_id", "first_name", "last_name", "message_id", "content", "created"),
    "ic13": ("hops",),
}


def extract_archives(work, archive_dir, scale):
    graph = f"social_network-sf{scale}-CsvBasic-LongDateFormatter"
    parameters = f"substitution_parameters-sf{scale}"
    graph_hash, parameter_hash = ARCHIVE_HASHES[scale]
    for collection, name, digest in (
        ("snb-interactive-v1", graph, graph_hash),
        ("snb-interactive-v1-parameters", parameters, parameter_hash),
    ):
        filename = f"{name}.tar.zst"
        archive = safe_child_path(archive_dir or work, filename)
        if archive_dir is None:
            subprocess.run(
                ["curl", "-fsSL", "--retry", "2", "-o", str(archive), SNB_URL + collection + "/" + filename],
                check=True,
            )
        fingerprint = hashlib.sha256()
        with archive.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                fingerprint.update(block)
        if fingerprint.hexdigest() != digest:
            raise ValueError(f"SHA-256 mismatch: {archive}")
        extract_tar_safely(archive, work)
        print(f"# archive={filename} sha256={digest}", flush=True)
    return safe_child_path(work, graph), safe_child_path(work, parameters)


def table_rows(directory, name):
    files = sorted(directory.glob(f"{name}_[0-9]*.csv"))
    if not files:
        raise ValueError(f"missing LDBC table {name} in {directory}")
    for file in files:
        with file.open(encoding="utf-8", newline="") as stream:
            reader = csv.reader(stream, delimiter="|", quoting=csv.QUOTE_NONE)
            next(reader)
            yield from reader


def read_parameters(directory, query, count):
    with safe_child_path(directory, f"interactive_{query}_param.txt").open(encoding="utf-8", newline="") as stream:
        reader = csv.reader(stream, delimiter="|")
        next(reader)
        params = list(dict.fromkeys(map(tuple, reader)))[:count]
    if len(params) != count:
        raise ValueError(f"IC{query} has only {len(params)} distinct parameter sets")
    return params


def shortest_distance(adjacency, start, end):
    queue = deque([(start, 0)])
    seen = {start}
    while queue:
        node, depth = queue.popleft()
        if node == end:
            return depth
        for friend in adjacency[node]:
            if friend not in seen:
                seen.add(friend)
                queue.append((friend, depth + 1))
    return -1


def friends_within_two(adjacency, start):
    friends = set(adjacency[start])
    friends.update(other for friend in adjacency[start] for other in adjacency[friend])
    friends.discard(start)
    return friends


def prepare_extended(graph, parameters, fixture, count, people, adjacency, messages, post_ids):
    dynamic = graph / "dynamic"
    by_id = {i: (author, date, content) for i, author, date, content in messages}
    comment_ids = by_id.keys() - post_ids
    replies = {}
    by_parent_author = defaultdict(list)
    for parent_type, parent_ids in (("post", post_ids), ("comment", comment_ids)):
        for i, parent in table_rows(dynamic, f"comment_replyOf_{parent_type}"):
            i, parent = int(i), int(parent)
            if i not in comment_ids or parent not in parent_ids or i == parent or i in replies:
                raise ValueError(f"invalid or duplicate reply: {i} to {parent}")
            replies[i] = parent
            author, date, content = by_id[i]
            by_parent_author[by_id[parent][0]].append((author, *people[author], i, content, date))
    if replies.keys() != comment_ids:
        raise ValueError("missing parent relationship for a comment")

    tags = {int(i): name for i, name, *_ in table_rows(graph / "static", "tag")}
    tag_id = {name: i for i, name in tags.items()}
    if len(tag_id) != len(tags):
        raise ValueError("ambiguous tag name")
    tags_by_post = defaultdict(set)
    posts_by_tag = defaultdict(list)
    for post, tag in table_rows(dynamic, "post_hasTag_tag"):
        post, tag = int(post), int(tag)
        if post not in post_ids or tag not in tags or tag in tags_by_post[post]:
            raise ValueError(f"invalid or duplicate tag assignment: {post}, {tag}")
        tags_by_post[post].add(tag)
        posts_by_tag[tag].append(post)

    inputs = []
    expected = {}
    for seq, (a,) in enumerate(read_parameters(parameters, 8, count), 1):
        a = int(a)
        if a not in people:
            raise ValueError(f"unknown IC8 person: {a}")
        inputs.append(("ic8", seq, a, 0))
        rows = heapq.nsmallest(20, by_parent_author[a], key=lambda row: (-row[5], row[3]))
        expected["ic8", seq] = [dict(zip(COLUMNS["ic8"], row)) for row in rows]
    for seq, (a, name) in enumerate(read_parameters(parameters, 6, count), 1):
        a, t = int(a), tag_id[name]
        inputs.append(("ic6", seq, a, t))
        friends = friends_within_two(adjacency, a)
        counts = Counter(tags[other] for post in posts_by_tag[t] if by_id[post][0] in friends
                         for other in tags_by_post[post] if other != t)
        rows = heapq.nsmallest(10, counts.items(), key=lambda row: (-row[1], row[0]))
        expected["ic6", seq] = [dict(zip(COLUMNS["ic6"], row)) for row in rows]

    write_table(fixture, "reply", ("comment_id", "parent_id"), replies.items())
    write_table(fixture, "tag", ("id", "name"), tags.items())
    write_table(fixture, "post_tag", ("post_id", "tag_id"),
                ((post, tag) for tag, posts in posts_by_tag.items() for post in posts))
    return inputs, expected, (len(replies), len(tags), sum(map(len, posts_by_tag.values())))


def prepare(graph, parameters, fixture, count, extended=False):
    dynamic = graph / "dynamic"
    people = {int(i): (first, last) for i, first, last, *_ in table_rows(dynamic, "person")}
    adjacency = {i: {} for i in people}
    knows = []
    for a, b, date in table_rows(dynamic, "person_knows_person"):
        a, b, date = int(a), int(b), int(date)
        if a == b or b in adjacency[a]:
            raise ValueError(f"duplicate or self-loop KNOWS relationship: {a}, {b}")
        adjacency[a][b] = adjacency[b][a] = date
        knows.append((a, b, date))

    messages = []
    by_author = defaultdict(list)
    message_ids = set()
    post_ids = set()
    for label in ("post", "comment"):
        creators = {int(i): int(p) for i, p in table_rows(dynamic, f"{label}_hasCreator_person")}
        for fields in table_rows(dynamic, label):
            if label == "post":
                i, image, date, _, _, _, text, _ = fields
                if image and text:
                    raise ValueError(f"post {i} has both image and text")
                text = text or image
            else:
                i, date, _, _, text, _ = fields
            i, date = int(i), int(date)
            author = creators.pop(i)
            if i in message_ids or author not in people:
                raise ValueError(f"duplicate message or missing author for message {i}")
            message_ids.add(i)
            if extended and label == "post":
                post_ids.add(i)
            messages.append((i, author, date, text))
            by_author[author].append((i, date, text))
        if creators:
            raise ValueError(f"orphaned {label} creator relationships")

    ic9 = [(int(a), int(b)) for a, b in read_parameters(parameters, 9, count)]
    ic13 = [(int(a), int(b)) for a, b in read_parameters(parameters, 13, count)]
    is3 = [(a, 0) for a, _ in ic9]
    if len(set(is3)) != count:
        raise ValueError("the selected IC9 parameters repeat an IS3 person")
    inputs = []
    expected = {}
    for workload, params in (("is3", is3), ("ic9", ic9), ("ic13", ic13)):
        for seq, (a, b) in enumerate(params, 1):
            inputs.append((workload, seq, a, b))
            if workload == "is3":
                friends = sorted(adjacency[a].items(), key=lambda item: (-item[1], item[0]))
                rows = [(person, *people[person], date) for person, date in friends]
            elif workload == "ic9":
                friends = friends_within_two(adjacency, a)
                candidates = (
                    (person, *people[person], i, text, date)
                    for person in friends for i, date, text in by_author[person] if date < b
                )
                rows = heapq.nsmallest(20, candidates, key=lambda row: (-row[5], row[3]))
            else:
                rows = [(shortest_distance(adjacency, a, b),)]
            expected[workload, seq] = [dict(zip(COLUMNS[workload], row)) for row in rows]

    counts = (len(people), len(knows), len(messages))
    if extended:
        more_inputs, more_expected, extra_counts = prepare_extended(
            graph, parameters, fixture, count, people, adjacency, messages, post_ids
        )
        inputs.extend(more_inputs)
        expected.update(more_expected)
        counts += extra_counts
    write_table(fixture, "person", ("id", "first_name", "last_name"), ((i, *names) for i, names in people.items()))
    write_table(fixture, "knows", ("src", "dst", "created"), knows)
    write_table(fixture, "message", ("id", "author", "created", "content"), messages)
    write_table(fixture, "parameters", ("workload", "seq", "a", "b"), inputs)
    return expected, counts


def main():
    parser = argparse.ArgumentParser(description="Compare the SNB Interactive v1 read subset")
    parser.add_argument("pggql_image")
    parser.add_argument("age_image")
    parser.add_argument("neo4j_image")
    parser.add_argument("cpus")
    parser.add_argument("memory")
    parser.add_argument("--engines", nargs="+", choices=("pggql", "age", "neo4j"),
                        default=("pggql", "age", "neo4j"))
    parser.add_argument("--suite", choices=("core", "extended"), default="core")
    parser.add_argument("--scale", choices=ARCHIVE_HASHES, default="0.1")
    parser.add_argument("--pggql-edge-indexes", choices=("off", "covering", "covering-paths"), default="off",
                        help="add covering endpoint/label indexes to the pggql fixture only "
                             "(covering-paths also covers edge IDs)")
    parser.add_argument("--parameters", type=int, default=8, choices=range(1, 16), metavar="1..15")
    parser.add_argument("--warmup", type=int, default=2, choices=range(1, 21), metavar="1..20")
    parser.add_argument("--samples", type=int, default=6, choices=range(1, 101), metavar="1..100")
    parser.add_argument("--archive-dir", type=Path, help="directory with the two official .tar.zst archives")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="pggql-snb-") as directory:
        work = Path(directory).resolve()
        fixture = work / "fixture"
        fixture.mkdir()
        print(f"# SNB Interactive v1 SF{args.scale} read subset suite={args.suite} parameters={args.parameters} "
              f"warmup={args.warmup} samples={args.samples} cpus={args.cpus} memory={args.memory}", flush=True)
        graph, parameters = extract_archives(work, args.archive_dir, args.scale)
        expected, counts = prepare(graph, parameters, fixture, args.parameters, extended=args.suite == "extended")
        print("# persons=%d knows=%d messages=%d" % counts[:3])
        if args.suite == "extended":
            print("# replies=%d tags=%d post_tags=%d" % counts[3:])
        print("# pggql IC9 uses GQL+SQL; other cases use the engines' graph queries or shortest-path APIs")
        print(f"# pggql edge indexes: {args.pggql_edge_indexes}")
        loaded = {"loaded": counts[:3]}
        if args.suite == "extended":
            loaded["loaded_extended"] = counts[3:]
        compare(args, fixture, expected, loaded, HERE / "bench-snb.sql", "BenchSnb.java",
                pg_vars=(f"extended={'on' if args.suite == 'extended' else 'off'}",
                         f"covering_edges={'on' if args.pggql_edge_indexes == 'covering' else 'off'}",
                         f"covering_paths={'on' if args.pggql_edge_indexes == 'covering-paths' else 'off'}"),
                java_args=(str(args.suite == "extended").lower(),))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"SNB benchmark: {error}")
