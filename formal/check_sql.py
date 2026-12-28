#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the inventory, numerical expectations and execution diagnostics of generated Lean tests."""

import argparse
from datetime import timedelta
from fractions import Fraction
from itertools import permutations
from pathlib import Path
import re
from struct import pack, unpack
import sys
import unicodedata


def expected_result(token, precision):
    """Independently apply the range checks and host IEEE conversions."""
    magnitude = abs(Fraction(token))
    if magnitude and not Fraction(1, 2**1074) <= magnitude <= (2**53 - 1) * 2**971:
        return "'22003'"
    if precision == 53:
        bits = [pack(">d", float(token))]
    else:
        if magnitude and not Fraction(1, 2**149) <= magnitude <= (2**24 - 1) * 2**104:
            return "'22003'"
        # A preliminary conversion to float can erase a one-digit change
        # at a binary32 tie. Fraction.__round__ rounds to even exactly.
        exponent = magnitude.numerator.bit_length() - magnitude.denominator.bit_length()
        if magnitude < Fraction(2) ** exponent:
            exponent -= 1
        step = Fraction(2) ** max(-149, exponent - 23)
        rounded = round(Fraction(token) / step) * step
        single = pack(">f", float(rounded))
        bits = [single, pack(">d", unpack(">f", single)[0])]
    fields = ",".join(f"'{b.hex()}'" for b in bits)
    return f"jsonb_build_array(ARRAY[8],{fields})::text"


def quoted_decode(body, delim, verbatim):
    """Read ordinary, doubled and escaped source characters using Python's Unicode data."""
    short = {"\\": "\\", "'": "'", '"': '"', "\x60": "\x60",
             "t": "\t", "b": "\b", "n": "\n", "r": "\r", "f": "\f"}
    # The Python whitespace predicate also includes U+001C through U+001F.
    control_space = "\t\n\v\f\r\x85"
    chars = []
    i = 0
    while i < len(body):
        c = body[i]
        i += 1
        if c == delim:
            if body[i:i+1] != delim:
                return None
            i += 1
        elif c == "\\" and not verbatim:
            match = re.match(r"u[0-9A-Fa-f]{4}|U[0-9A-Fa-f]{6}|.", body[i:])
            if not match:
                return None
            tag = match[0]
            i += len(tag)
            if len(tag) > 1:
                cp = int(tag[1:], 16)
                if cp > 0x10ffff or 0xd800 <= cp <= 0xdfff:
                    return None
                c = chr(cp)
            elif tag in short:
                c = short[tag]
            else:
                return None
        elif (unicodedata.category(c) == "Cn" or
              (unicodedata.category(c) == "Cc" and c not in control_space) or
              unicodedata.bidirectional(c) in {"LRE", "RLE", "PDF", "LRO", "RLO", "LRI", "RLI", "FSI", "PDI"}):
            return None
        chars.append(c)
    return "".join(chars)


def quoted_expectations():
    """Compare source bytes, decoded bytes and diagnostic status, including U+0000."""
    def text(s):
        return f"convert_from(decode('{s.encode().hex()}','hex'),'UTF8')"

    expected = {}
    for q in (39, 34, 96):
        d = chr(q)
        normal = ["", "ab", "東京", "a" + d*2 + "b", "a" + d + " " + d + "b",
                  "\\", "\\\\", "\\'", '\\"', "\\\x60", r"\t", r"\b", r"\n", r"\r", r"\f",
                  r"\N", r"\ n", r"\x41", r"\u00", r"\U12345", r"\u123G", r"\u1_23",
                  r"\u１２３４", r"\u0000", r"a\u0000b", r"\u0008", r"\u00e9", r"\u202A",
                  r"\u0378", r"\ud7ff", r"\uD800", r"\udfff", r"\uE000", r"\uffff", r"\U010000",
                  r"\U020bB7", r"\U10FFFF", r"\U110000", r"\UFFFFFF", r"\u0041B",
                  r"\U000041B", r"\uD83D\uDE00", r"\u005Cn"]
        normal += list(map(chr, [8, 9, 10, 11, 12, 13, 31, 127, 133, 0x378, 0x200e, 0x2028, 0x2029,
                                 *range(0x202a, 0x202f), *range(0x2066, 0x206a)]))
        verbatim = [r"\n", "\\", "\\\\", r"\uD800", d*2, r"\u0041", r"\q"]
        cases = [("", b) for b in normal] + [("@", b) for b in verbatim] + [("@ ", "abc")]
        for i, (marker, body) in enumerate(cases):
            source = marker + d + body + d
            value = quoted_decode(body, d, bool(marker)) if marker != "@ " else None
            if q == 96:
                invalid = {"Cc", "Cn", "Cs", "Cf", "Zl", "Zp", "Zs"}
                ok = bool(value) and all(c == " " or unicodedata.category(c) not in invalid for c in value)
                query = text(f"RETURN ${source} = 7 AS v")
                row = f"ROW({text(value if ok else 'x')},gql.pack_property_scalar(7))"
            else:
                ok = value is not None
                query = text(f"RETURN {source} = $x AS v")
                row = f"ROW('x',gql.pack_property_scalar(decode('{(value or '').encode().hex()}','hex')))"
            sql = f"(SELECT v::text FROM gql.request({query},ARRAY[{row}::gql.parameter]) AS t(v boolean))"
            expected[f"quoted {q} {i}"] = (sql, "true" if ok else "42000")
    return expected


def table_expectations():
    """Independently apply the projection, order and row limit to a three-row input bag."""
    expected = {}
    for names in ("za", "z", "a"):
        order = "a DESC" if names == "a" else "z"
        output = ", ".join("x=1 AS z" if n == "z" else "x=2 AS a" for n in names)
        types = ",".join(f"{n} boolean" for n in names)
        fields = "||".join(f"coalesce({n}::int::text,'?')" for n in names)
        rows = [{"z": int(x == 1), "a": int(x == 2)} for x in [2, 2, 1]]
        rows.sort(key=lambda row: row[order[0]], reverse=order.endswith("DESC"))
        for n in range(5):
            gql = f"FOR x IN [2,2,1] RETURN {output} ORDER BY {order} LIMIT {n}"
            query = (f"(SELECT coalesce(string_agg({fields},',' ORDER BY pos),'') FROM "
                     f"ROWS FROM(gql.request('{gql}') AS ({types})) WITH ORDINALITY AS t({','.join(names)},pos))")
            result = ",".join("".join(str(row[k]) for k in names) for row in rows[:n])
            expected[f"table {names} {n}"] = (query, result)
    return expected


CAST_INPUTS = (None, b"", b"\xff", b"\x80\0", b"\x80\0\0", b"\x80\0\xff")
CAST_TYPES = (("BINARY(2)", 2, 2), ("VARBINARY(1)", 0, 1), ("BYTES(1,2)", 1, 2))
CAST_STATUSES = [(str(j), str(i), "01004" if xs and len(xs) > hi else "00000")
                 for j, (_, _, hi) in enumerate(CAST_TYPES) for i, xs in enumerate(CAST_INPUTS)]


def candidate_expectations(sql):
    """Test all signed carrier boundaries with exact rational values and independent scale rules."""
    fixtures = {
        "d": "7.250", "u": "7.000", "i": "7", "p": "2147483648.000",
        "w": "9223372036854775808.000", "m": "-2147483648.000", "r": "-9223372036854775808.000",
    }
    names = ",".join(f"'{k}'" for k in [*fixtures, "s"])
    atoms = [f"gql.pack_exact_scalar({v}::numeric)" if k != "i" else f"gql.pack_property_scalar({v}::integer)"
             for k, v in fixtures.items()]
    atoms.append("gql.pack_property_scalar(decode('73','hex'))")
    frame = f"ARRAY[{names}],\n  ARRAY[" + ",\n        ".join(atoms) + "]) FROM k;"
    if sql.count(frame) != 1:
        raise SystemExit("Missing or changed exact candidate fixture")
    expected = {}
    value_sql = "(gql.unpack_numeric_scalar(v)).exact"

    def record(expr, value, scale=0):
        if isinstance(value, str):
            check, expected_result = "v::text", value
        elif value is None:
            check, expected_result = "(v IS NULL)::text", "true"
        else:
            num = Fraction(value) * 10**scale
            if num.denominator != 1:
                raise SystemExit(f"Candidate fixture lost precision in {expr}")
            check = f"({value_sql} = {num.numerator}e-{scale} AND scale({value_sql}) = {scale})::text"
            expected_result = "true"
        stmt = f"USE lean_arms MATCH (n:N) RETURN {expr} AS v"
        query = f"(SELECT {check} FROM gql.request('{stmt}') AS t(v gql.property_scalar))"
        expected["candidate " + expr.replace(":", "=")] = (query, expected_result)

    def choose(source):
        value = Fraction(source)
        for width in (32, 64):
            edge = 2**(width - 1)
            if value.denominator == 1 and -edge <= value < edge:
                return value, 0, value == -edge
        return value, len(source.partition(".")[2]), False

    for name, raw in fixtures.items():
        a = f"n.{name}"
        x, sx, minimum = choose(raw)
        for other, rhs in fixtures.items():
            y, sy, _ = choose(rhs)
            record(f"{a}+n.{other}", x + y, max(sx, sy))
            record(f"{a}-n.{other}", x - y, max(sx, sy))
            record(f"{a}*n.{other}", x * y, sx + sy)
        record(f"+{a}", x, sx)
        record(f"-{a}", "22003" if minimum else -x, sx)
        record(f"-(-{a})", "22003" if minimum else x, sx)
        record(f"LET a={a},b=n.d IN a+b END", x + Fraction("7.250"), 3)
        record(f"{{a:{a},b:n.d}}.a+{{b:n.d,a:{a}}}.b", x + Fraction("7.250"), 3)
    for expr in ("n.d*4*2", "(n.d*4)*2", "LET a=n.d*4 IN a*2 END", "{x:n.d*4}.x*2"):
        record(expr, 58, 3)
    record("(n.d-n.d)*2", 0, 3)
    record("n.i/n.i+1", 2, 1000)
    record("-(n.i-2147483655)", 2**31)
    record("n.i/0", "22012")
    record("n.z/0", None)
    record("n.s+n.i", "22G03")

    # Static exact branches retain scale. A raw property in either arm
    # reopens the result, even when the other branch supplies its value.
    for expr, derived, declared_scale in (("n.d*4", 29, 3), ("n.m+0", -2**31, 0), ("n.r+0", -2**63, 0)):
        for alt in ("NULL", expr, "n.d", "n.s"):
            for condition in ("TRUE", "FALSE"):
                case = f"CASE WHEN {condition} THEN {expr} ELSE {alt} END"
                active = expr if condition == "TRUE" else alt
                if active in ("NULL", "n.s"):
                    outcome = None if active == "NULL" else "22G03"
                    record(case + "*2", outcome)
                    record(f"-({case})", outcome)
                    continue
                selected = Fraction(fixtures["d"]) if active == "n.d" else Fraction(derived)
                dynamic = alt in ("n.d", "n.s")
                scale = (0 if selected.denominator == 1 else 3) if dynamic else declared_scale
                record(case + "*2", 2 * selected, scale)
                minimum = dynamic and selected in (-2**31, -2**63)
                record(f"-({case})", "22003" if minimum else -selected, scale)
    for stmt, typ in (("USE lean_arms RETURN VALUE { RETURN COUNT(1) AS n } AS v", "bigint"),
                      ("RETURN COALESCE(VALUE { RETURN SUM(1) AS v },0) AS v", "numeric")):
        expected["candidate " + stmt] = (f"(SELECT v::text FROM gql.request('{stmt}') AS t(v {typ}))", "1")
    return expected


def correlated_expectations():
    """Compute sorted observational bags from outer rows and each call's local answers."""
    expected = {}

    def record(tag, stmt, names, rows=None):
        expr = "||'/'||".join(f"COALESCE({n}::text,'_')" for n in names)
        shape = ",".join(f"{n} numeric" for n in names)
        query = (f"(SELECT COALESCE(string_agg({expr},',' ORDER BY {','.join(names)}),'') "
                 f"FROM gql.request('{stmt}') AS t({shape}))")
        value = "42000" if rows is None else ",".join(
            "/".join("_" if v is None else str(v) for v in row) for row in sorted(rows))
        expected[f"correlated {tag}"] = query, value

    for label, start, inputs in (
        ("empty", "RETURN 0 AS x,1 AS z LIMIT 0", []),
        ("one", "RETURN 4 AS x,7 AS z", [(4, 7)]),
        ("bag", "RETURN -1 AS x,7 AS z UNION ALL RETURN -1 AS x,7 AS z UNION ALL RETURN 2 AS x,3 AS z",
         [(-1, 7), (-1, 7), (2, 3)]),
    ):
        for opt, call in (("true", "OPTIONAL CALL "), ("false", "CALL ")):
            prefix = f"{label} {opt} "
            source = start + " NEXT " + call
            for tag, clause, result in (
                ("all", "{ RETURN x+z AS y }", lambda x, z: [x + z]),
                ("reverse", "(z,x) { RETURN x+z AS y }", lambda x, z: [x + z]),
                ("partial", "(x) { RETURN x+2 AS y }", lambda x, z: [x + 2]),
                ("filter", "(x) { FILTER x>0 RETURN x+2 AS y }", lambda x, z: [x + 2] if x > 0 else []),
                ("empty", "(x) { RETURN x+2 AS y LIMIT 0 }", lambda x, z: []),
                ("twice", "() { RETURN 2 AS y UNION ALL RETURN 2 AS y }", lambda x, z: [2, 2]),
                ("union", "(x) { RETURN x+1 AS y UNION ALL RETURN x+3 AS y }", lambda x, z: [x + 1, x + 3]),
            ):
                pad = [None] if opt == "true" else []
                rows = [(x, z, y) for x, z in inputs for y in (result(x, z) or pad)]
                record(prefix + tag, source + clause + " RETURN x,z,y", "xzy", rows)
            for tag, clause in (("hidden", "() { RETURN x+2 AS y }"),
                                ("partial hidden", "(x) { RETURN x+z AS y }"),
                                ("repeated", "(x,x) { RETURN x+2 AS y }"),
                                ("missing", "(x,missing) { RETURN x+2 AS y }")):
                record(prefix + tag, source + clause + " RETURN x,z,y", "xzy")
            record(prefix + "collision", source + "(x) { RETURN x+2 AS z } RETURN x,z", "xz")
    for opt, call in (("true", "OPTIONAL CALL "), ("false", "CALL ")):
        for filtered, test in (("true", "FILTER x>0 "), ("false", "")):
            stmt = "RETURN CAST(NULL AS DECIMAL(3,0)) AS x NEXT " + call + "(x) { " + test + "RETURN x+1 AS y } RETURN x,y"
            rows = [] if opt == "false" and test else [(None, None)]
            record(f"null {opt} {filtered}", stmt, "xy", rows)
    record("unit", "OPTIONAL CALL { RETURN 1 AS y LIMIT 0 } RETURN y", "y", [(None,)])
    for n in (-3, 1, 7):
        for tag, body in (("forward", f"y=x+1,x={n}"), ("backward", f"x={n},y=x+1"), ("self", f"y=y+({n})")):
            record(f"let {tag} {n}", f"LET {body} RETURN y", "y")
    return expected


def inline_expectations():
    """Check supported inline calls and LET using scalar arithmetic and explicit scopes."""
    expected = {}

    def record(tag, stmt, names, value):
        expr = "||'/'||".join(f"{name}::text" for name in names)
        shape = ",".join(f"{name} numeric" for name in names)
        query = f"(SELECT COALESCE(string_agg({expr},','),'') FROM gql.request('{stmt}') AS t({shape}))"
        expected[f"inline {n} {tag}"] = query, value

    for n in (-4, 0, 7, 42):
        start = f"LET x={n} "
        for scope, syntax in (("implicit", ""), ("explicit", "(x) "), ("closed", "() ")):
            prefix = start + "CALL " + syntax + "{ RETURN "
            for delta in (1, 3):
                expression = str(delta) if scope == "closed" else f"x+{delta}"
                result = delta if scope == "closed" else n + delta
                for empty in ("true", "false"):
                    suffix = " LIMIT 0" if empty == "true" else ""
                    stmt = prefix + expression + " AS z" + suffix + " } RETURN x,z"
                    record(f"{scope} {delta} {empty}", stmt, "xz", "" if suffix else f"{n}/{result}")
            record(f"{scope} collision", prefix + "1 AS x } RETURN x", "x", "42000")
        for shift in (1, 4):
            prefix = start + f"LET a=x+{shift}"
            record(f"let {shift} parallel", prefix + ",b=x+2 RETURN x,a,b", "xab",
                   f"{n}/{n + shift}/{n + 2}")
            record(f"let {shift} sequential", prefix + " LET b=a+2 RETURN x,a,b", "xab",
                   f"{n}/{n + shift}/{n + shift + 2}")
    return expected


def closed_expectations():
    """Decode the SQL spelling directly, validate the closed site and compare by name."""
    from decimal import Decimal

    def decode(text):
        return {k: None if raw == "NULL" else Decimal(raw)
                for k, raw in (part.split(":") for part in text.split(","))}

    def compare(row, rhs):
        if set(row) != {"a", "b"}:
            return "42000"
        a, b = row["a"], row["b"]
        if a is None:
            return "22004"
        if not (-128 <= a <= 127) or a != int(a):
            return "22003"
        if b is not None and (abs(b) >= 100 or b != b.quantize(Decimal(".01"))):
            return "22003"
        if any(row[k] != rhs[k] for k in row if row[k] is not None and rhs[k] is not None):
            return "false"
        return "unknown" if None in row.values() or None in rhs.values() else "true"

    expected = {}

    def record(tag, typ, source, target, value):
        stmt = f"LET x TYPED RECORD {typ} = {source} RETURN x={target} AS v"
        sql = f"(SELECT COALESCE(v::text,'unknown') FROM gql.request('{stmt}') AS t(v boolean))"
        expected["closed " + tag] = sql, value

    samples = ("a:1,b:1.25", "b:1.250,a:1.0", "a:1,b:NULL", "b:NULL,a:2",
               "a:127,b:99.99", "b:-99.99,a:-128", "a:128,b:1", "a:-129,b:1",
               "b:100,a:1", "b:1.251,a:1", "a:NULL,b:1", "a:1", "a:1,b:NULL,c:1", "b:1,c:1")
    for rev, typ in (("false", "{a INT8 NOT NULL,b DECIMAL(4,2)}"),
                     ("true", "{b DECIMAL(4,2),a INT8 NOT NULL}")):
        for i, text in enumerate(samples):
            row = decode(text)
            for j, rhs in enumerate(("b:1.250,a:1", "a:1,b:NULL")):
                record(f"simple {rev} {i} {j}", typ, "{" + text + "}", "{" + rhs + "}",
                       compare(row, decode(rhs)))
            # The other nested field is equal except for nulls, so it changes True to Unknown.
            observed = compare(row, decode("a:1,b:1.25"))
            record(f"nested {rev} {i}", "{p RECORD " + typ + ",q RECORD " + typ + "}",
                   "{q:{a:2,b:NULL},p:{" + text + "}}", "{p:{a:1,b:1.25},q:{b:NULL,a:2}}",
                   "unknown" if observed == "true" else observed)
    return expected


def transfer_expectations(sql):
    """Resolve aliases against the old row in one pass and compare exact SQL column types."""
    setup = ("SELECT gql.request('CREATE GRAPH lean_yield ANY');\n"
             "SELECT gql.request('USE lean_yield INSERT (:N {x:1,y:7}),(:N {x:1,y:8}),"
             "(:N {x:2}),(:N {x:3,y:1})');\n"
             "SELECT gql.request('SESSION SET GRAPH lean_yield');")
    if sql.count(setup) != 1 or sql.count("SELECT gql.request('DROP GRAPH lean_yield');") != 1:
        raise SystemExit("Review YIELD graph lifecycle")

    def display(rows):
        def key(row):
            return tuple((v is None, v) for v in row)

        return ",".join("/".join("_" if v is None else str(v) for v in row)
                        for row in sorted(rows, key=key))

    expected = {}
    for label in ("N", "Missing"):
        def record(name, statement, value, carrier="a int,b int"):
            query = ("(SELECT COALESCE(string_agg(COALESCE(a::text,'_')||'/'||COALESCE(b::text,'_'),"
                     f"',' ORDER BY a NULLS LAST,b NULLS LAST),'') FROM gql.request('{statement}') "
                     f"AS t({carrier}))")
            expected[f"transfer {label} {name}"] = query, value

        rows = [(1, 7), (1, 8), (2, None), (3, 1)] if label == "N" else []
        start = f"MATCH (n:{label}) RETURN CAST(n.x AS INT) AS x, CAST(n.y AS INT) AS y NEXT "
        for left, right in (("x", "y"), ("y", "x"), ("x", "x"), ("y", "y"), ("missing", "x")):
            for filt in ("false", "true"):
                condition = " FILTER WHERE b > 1" if filt == "true" else ""
                for more in ("false", "true"):
                    tail = " NEXT YIELD b AS d,a AS c RETURN c,d" if more == "true" else ""
                    statement = f"{start}YIELD {right} AS b,{left} AS a{condition} RETURN *{tail}"
                    if left == "missing":
                        value = "42000"
                    else:
                        pairs = [(r["xy".index(left)], r["xy".index(right)]) for r in rows]
                        value = display([r for r in pairs if not condition or (r[1] is not None and r[1] > 1)])
                    record(f"{left} {right} {filt} {more}", statement, value)
        record("collision", start + "YIELD x AS a,y AS a RETURN *", "42000")
        record("swap", start + "YIELD x AS y,y AS x RETURN *", display([(y, x) for x, y in rows]))
        record("dropped", start + "YIELD x AS a RETURN a,y AS b", "42000")
        initial = f"MATCH (n:{label}) RETURN CAST(n.x AS INT) AS x, CAST(n.y AS INT64) AS y"
        for form, tail in (("direct", ""), ("project", " NEXT RETURN y AS a,x AS b"),
                           ("yield", " NEXT YIELD x AS b,y AS a RETURN *")):
            for wide, carrier in (("true", "a bigint,b int"), ("false", "a int,b bigint")):
                swap = form != "direct"
                values = [(y, x) for x, y in rows] if swap else rows
                value = display(values) if (wide == "true") == swap else "42804"
                record(f"{form} {wide}", initial + tail, value, carrier)
    return expected


def bag_expectations(sql):
    """Rebuild endpoint and property classes independently from labeled edge occurrences."""
    from collections import Counter
    from decimal import Decimal

    setup = ("SELECT gql.request('CREATE GRAPH lean_bag ANY');\n"
             "SELECT gql.request('USE lean_bag INSERT (a:N {k:1})-[:E]->(z:Z), (a)-[:E]->(z), "
             "(b:N {k:1.00})-[:E]->(z), (b)-[:E]->(z)');\n"
             "SELECT gql.request('USE lean_bag MATCH (z:Z) INSERT (c:N {k:2})-[:E]->(z), "
             "(d:N)-[:E]->(z), (e:N)-[:E]->(z)');")
    if sql.count(setup) != 1 or sql.count("SELECT gql.request('DROP GRAPH lean_bag');") != 1:
        raise SystemExit("Review bag graph setup and cleanup")

    labels = dict.fromkeys("abcde", "N") | {"z": "Z"}
    props = {"a": 1, "b": Decimal("1.00"), "c": 2}
    edges = [(i, n, "z") for i, n in enumerate("aabbcde")]
    expected = {}
    for src, dst in (("N", "Z"), ("N", "N"), ("Absent", "Z")):
        matches = [e for e in edges if labels[e[1]] == src and labels[e[2]] == dst]
        columns = {"n": [n for _, n, _ in matches], "z": [z for _, _, z in matches],
                   "r": [r for r, _, _ in matches], "n.k": [props.get(n) for _, n, _ in matches]}
        for tag in ("ALL", "DISTINCT"):
            def quantify(values):
                return list(values) if tag == "ALL" else set(values)

            def record(label, tail, counts):
                gql = f"USE lean_bag MATCH (n:{src})-[r:E]->(z:{dst}) {tail}"
                query = ("(SELECT COALESCE(string_agg(c::text,',' ORDER BY c),'') "
                         f"FROM gql.request('{gql}') AS t(c bigint))")
                expected[f"bag {src} {dst} {tag} {label}"] = query, ",".join(map(str, sorted(counts)))

            group = f"RETURN {tag} COUNT(*) AS c GROUP BY "
            total = " NEXT RETURN COUNT(*) AS c GROUP BY ()"
            record("unit", group + "()", [len(matches)])
            for name, values in columns.items():
                record("project " + name, f"RETURN {tag} {name} AS v" + total, [len(quantify(values))])
                if name != "n.k":
                    record("by " + name, group + name, quantify(Counter(values).values()))
            for kind, expr in (("property", "n.k"), ("cast", "CAST(n.k AS INT)")):
                values = columns["n.k"]
                if kind == "cast":
                    values = [None if x is None else int(x) for x in values]
                record(kind + " group", f"RETURN {expr} AS k NEXT {group}k",
                       quantify(Counter(values).values()))
            record("regroup", group + "n" + total, [len(quantify(Counter(columns["n"]).values()))])
    return expected


def private_expectations(sql):
    """Independently allocate canonical names and check public observations across scopes."""
    expected = {}
    words = lexical_tables()
    if any(len(word) >= 63 for word in words):
        raise SystemExit("Review the generated-name exclusion proof against the keyword table")

    def name(i):
        return "z" + format(i, "062b")[::-1].translate(str.maketrans("01", "ab"))

    def command(tag, stmt, status="0"):
        query = f"(SELECT count(*)::text FROM (SELECT gql.request('{stmt}')) AS effects)"
        expected["private " + tag] = query, status

    graph, session, dynamic, target, ty = map(name, [0, 2, 3, 5, 7])
    command("catalog", f"CREATE GRAPH {graph} ANY")
    command("session", f"SESSION SET VALUE ${session} = 1")
    command("second", f"CREATE GRAPH `{target}` ANY")
    command("fresh", f"CREATE GRAPH {ty} ANY")
    command("duplicate", f"CREATE GRAPH {target} ANY", "42000")
    setup = (f"SELECT gql.request('USE {graph} INSERT "
             "(a:T {k:1,v:TRUE})-[:R {k:1}]->(b:T {k:2,v:FALSE})-[:R {k:2}]->(c:T {k:3,v:TRUE}), (:T {k:2,v:TRUE})');")
    if sql.count(setup) != 1:
        raise SystemExit("Review private binding fixture")
    rows = [(1, True), (2, False), (3, True), (2, True)]
    links = {(1, 1, 2), (2, 2, 3)}
    keys = [k for k, _ in rows]
    ordered = ",".join(map(str, sorted(set(keys), key=lambda k: (-keys.count(k), k))))
    computed = ",".join(f"{k}/{v}" for k, v in sorted((k, k+k if b else 0) for k, b in rows))
    exists = ",".join(f"{k}/{int((k, 1, 2) in links)}" for k in sorted(keys))
    args = f",ARRAY[ROW('{dynamic}',gql.pack_property_scalar(2))::gql.parameter]"
    for i, key in enumerate([1, 4, *range(8, 15), 2**62-1]):
        binding = name(key)
        available = [n for n in range(8, 16) if n != key]
        probe = name(available[i % 7])
        if not probe.isidentifier() or probe.upper() in words or len(probe.encode()) != 63:
            raise SystemExit("Invalid generated identifier")
        prefix = f"USE {graph} MATCH ({binding}:T) RETURN CAST({binding}.k AS INT) AS {session}"
        sorted_req = prefix + f" GROUP BY {session} ORDER BY COUNT(*) DESC,{session} NEXT RETURN "
        dispatch = prefix + f", CASE WHEN {binding}.v THEN {binding}.k+{binding}.k ELSE 0 END AS {dynamic} ORDER BY {session},{dynamic}"
        witness = prefix + f", EXISTS {{ ({binding})-[:R {{k:${session}}}]->(:T {{k:${dynamic}}}) }} AS {target}"
        hidden = (sorted_req if i % 2 == 0 else witness + " NEXT RETURN ") + name(63) + " AS v"

        def put(tag, query, value):
            expected[f"private {tag} {i}"] = query, value

        put("regular", f"(SELECT v::text FROM gql.request('RETURN TRUE AS {probe}') AS t(v boolean))", "true")
        put("order", "(SELECT string_agg(k::text,',' ORDER BY pos) FROM ROWS FROM("
            f"gql.request('{sorted_req}*') AS (k int)) WITH ORDINALITY t(k,pos))", ordered)
        put("dispatch", "(SELECT string_agg(k::text||'/'||(gql.unpack_numeric_scalar(v)).exact::text,',' "
            f"ORDER BY k,(gql.unpack_numeric_scalar(v)).exact) FROM gql.request('{dispatch}') AS t(k int,v gql.property_scalar))",
            computed)
        put("witness", "(SELECT string_agg(k::text||'/'||ok::int::text,',' ORDER BY k,ok) FROM "
            f"gql.request('{witness}'{args}) AS t(k int,ok boolean))", exists)
        put("scope", f"(SELECT v::text FROM gql.request('{hidden}'{args}) AS t(v int))", "42000")

    command("cleanup", f"DROP GRAPH {ty} DROP GRAPH {target} DROP GRAPH {graph} SESSION CLOSE")
    if re.findall(r"Lean/SQL mismatch for (private [^:]+):", sql) != list(expected):
        raise SystemExit("Review generated name schedule")
    return expected


def agent_expectations(sql):
    """Replay one session and host savepoint, checking operation order as well as results."""
    expected = {}

    def put(label, query, value):
        expected["agent " + label] = query, str(value)

    def cmd(label, stmt, value="0"):
        request = stmt.replace("'", "''")
        put(label, f"(SELECT count(*)::text FROM (SELECT gql.request('{request}')) AS effects)", value)

    def zone(label, offset):
        put(label, "coalesce(gql.session_time_zone_displacement(),'closed')", offset)

    cmd("close", "SESSION CLOSE")
    zone("unopened", "closed")
    cmd("invalid", "RETURN", "42000")
    zone("after error", "+00:00")
    put("principal", "(SELECT (v=SESSION_USER)::text FROM gql.request('RETURN SESSION_USER AS v') AS t(v text))", "true")
    shifts = ["Z", "+00", "+0000", "+01:01", "-00:01", "-0030", "+1359", "-14",
              "-00", "-00:00", "-14:01", "+1460", "+15", "-12:60", "+14:00"]
    offset = "+00:00"
    for i, token in enumerate(shifts):
        digits = ("+0000" if token == "Z" else token.replace(":", "")).ljust(5, "0")
        minutes = 60 * int(digits[1:3]) + int(digits[3:])
        valid = int(digits[3:]) < 60 and minutes <= 840 and not (digits[0] == "-" and minutes == 0)
        if valid:
            offset = digits[:3] + ":" + digits[3:]
        cmd(f"set {i}", f"SESSION SET TIME ZONE '{token}'", "0" if valid else "42000")
        zone(f"zone {i}", offset)

    cmd("create", "CREATE GRAPH lean_agent_trial ANY")
    cmd("vars", "SESSION SET VALUE $u = 42 SESSION SET TIME ZONE '+09:30'")
    for label, count in [("tentative", 1), ("undone", 0)]:
        put(label, "(SELECT count(*)::text FROM gql.graphs WHERE graph_name = 'lean_agent_trial')", count)
    zone("retained", "+09:30")
    for i, arg in enumerate([None, 11, -3, None]):
        args = "" if arg is None else f",ARRAY[ROW('u',gql.pack_exact_scalar({arg}::numeric))::gql.parameter]"
        put(f"slots {i}", f"(SELECT v::text FROM gql.request('LET u = 10 RETURN u+$u AS v'{args}) AS t(v numeric))",
            10 + (42 if arg is None else arg))

    def graph(tag, req, value):
        put(tag, f"(SELECT g#>>ARRAY[]::text[] FROM gql.request('{req}') AS t(g jsonb))", value)

    current = "USE CURRENT_GRAPH RETURN CURRENT_GRAPH AS g"
    graph("absent", current, "42000")
    cmd("pair", "CREATE GRAPH lean_outside ANY CREATE GRAPH lean_inside ANY")
    cmd("pin", "SESSION SET GRAPH lean_outside")
    graph("default", current, "lean_outside")
    graph("use", "USE lean_inside RETURN CURRENT_GRAPH AS g", "lean_inside")
    for i, target in enumerate(["CURRENT_GRAPH", "lean_outside"]):
        req = ("USE lean_inside CALL { USE " + target +
               " RETURN CURRENT_GRAPH AS g } RETURN g, CURRENT_GRAPH AS h")
        graph_name = "lean_inside" if target == "CURRENT_GRAPH" else target
        put(f"nested {i}", "(SELECT (g#>>ARRAY[]::text[])||'/'||(h#>>ARRAY[]::text[]) FROM "
            f"gql.request('{req}') AS t(g jsonb,h jsonb))", graph_name + "/lean_inside")
    graph("restored", "USE lean_inside RETURN TRUE AS ok NEXT " + current, "lean_outside")
    cmd("remove", "DROP GRAPH lean_outside")
    graph("stale", current, "22G11")
    cmd("end", "SESSION CLOSE")
    zone("closed", "closed")
    put("cleared", "(SELECT v::text FROM gql.request('RETURN $u AS v') AS t(v numeric))", "42000")
    zone("reopened", "+00:00")
    cmd("cleanup", "SESSION CLOSE")

    if re.findall(r"Lean/SQL mismatch for (agent [^:]+):", sql) != list(expected):
        raise SystemExit("Review session checks and operation order")
    for left, step, right in [("zone 14", "BEGIN;\nSAVEPOINT lean_agent_snapshot;", "create"),
                              ("tentative", "ROLLBACK TO SAVEPOINT lean_agent_snapshot;", "undone"),
                              ("closed", "ROLLBACK;", "cleared")]:
        interval = sql.split(f"mismatch for agent {left}:", 1)[1].split(f"mismatch for agent {right}:", 1)[0]
        if f"END $conversion$;\n{step}\nDO $conversion$" not in interval:
            raise SystemExit(f"Missing transaction boundary after {left}")
    return expected


def site_expectations(sql):
    """Check normalization with Python Unicode, then reference kinds and field order."""
    setup = ("SELECT gql.request('CREATE GRAPH lean_scalar_site ANY');\n"
             "SELECT gql.request('USE lean_scalar_site INSERT (a:T)-[:R]->(b:T)-[:R]->(c:T)');")
    if sql.count(setup) != 1 or sql.count("SELECT gql.request('DROP GRAPH lean_scalar_site');") != 1:
        raise SystemExit("Review reference graph fixture")
    expected = {}

    def check(label, expr, result):
        query = f"(SELECT coalesce(v::text,'null') FROM gql.request('{expr}') AS t(v boolean))"
        expected["site " + label] = query, result

    samples = [None, "", "e", "é", "e\u0301", "Ａ", "ﬀ", "Ａé", "e\u0301ﬀ",
               "e\0\u0301", "\0é", "é\0e\u0301", "Ａ\0ﬀ", "\0"]
    for f, form in enumerate(["", "NFC", "NFD", "NFKC", "NFKD"]):
        suffix = form + " " if form else ""
        for i, text in enumerate(samples):
            token = "NULL" if text is None else "''" + text.replace("\0", r"\u0000") + "''"
            for neg in [False, True]:
                op = "NOT " if neg else ""
                expr = f"RETURN (({token})) IS {op}{suffix}NORMALIZED AS v"
                result = ("null" if text is None else
                          str(unicodedata.is_normalized(form or "NFC", text) != neg).lower())
                check(f"unicode {f} {i} {str(neg).lower()}", expr, result)

    match = "USE lean_scalar_site MATCH (n:T)-[e:R]->(m:T)-[f:R]->(z:T) RETURN "
    for left in "nmef":
        for right in "nmef":
            for op in ["=", "<>"]:
                neg = op == "<>"
                expr = match + f"(({left})) {op} ({right}) AS v"
                same_kind = (left in "nm") == (right in "nm")
                result = str((left == right) != neg).lower() if same_kind else "42000"
                check(f"ref {left} {right} {str(neg).lower()}", expr, result)

    fields = {"z": ("1", "1"), "a": ("TRUE", "true"), "c": ("''hi''", "hi")}
    for keys in permutations(fields):
        items = ",".join(f"{fields[k][0]} AS {k}" for k in keys)
        query = ("(SELECT a::text || '/' || c || '/' || z::text FROM "
                 f"gql.request('RETURN {items} NEXT RETURN *') AS t(a boolean,c text,z numeric))")
        expected["site header " + "".join(keys)] = query, "/".join(fields[k][1] for k in sorted(fields))
    return expected


def terminal_expectations(sql):
    """Replay the DDL states and compute visible orders, joins and UTF-8 order independently."""
    setup = ("SELECT gql.request('CREATE GRAPH lean_terminal ANY');\n"
             "SELECT gql.request('USE lean_terminal INSERT (a:T {k:1,s:''b''})-[:R]->(b:T {k:2,s:''a''})-[:R]->(c:T {k:3,s:''c''})');")
    if sql.count(setup) != 1 or sql.count("SELECT gql.request('DROP GRAPH lean_terminal');") != 1:
        raise SystemExit("Review the terminal graph fixture")
    expected = {}
    paths = ["", "/", "./", "HOME_SCHEMA/", "CURRENT_SCHEMA/", "../", "../../",
             "../d/", "/s/", "/d/s/", "./p.", "p.", "HOME_SCHEMA/p.q.",
             "HOME_SCHEMA ", ". ", "/ /* gap */ /"]
    exists = False
    ddl_sequence = []

    def ddl(label, path, create):
        nonlocal exists
        stmt = ("CREATE GRAPH " if create else "DROP GRAPH ") + path + "lean_terminal"
        if create:
            stmt += " ANY"
        ok = path in paths[:5] and exists != create
        if ok:
            exists = create
        query = f"(SELECT count(*)::text FROM (SELECT gql.request('{stmt}')) AS effects)"
        expected["terminal " + label] = query, "0" if ok else "42000"
        ddl_sequence.append(label)

    for i, path in enumerate(paths):
        ddl(f"create {i}", path, True)
        if exists:
            alt = paths[(i+1) % 5]
            ddl(f"duplicate {i}", alt, True)
            ddl(f"drop {i}", alt, False)
            ddl(f"missing {i}", path, False)
    if re.findall(r"Lean/SQL mismatch for terminal ((?:create|duplicate|drop|missing) \d+):", sql) != ddl_sequence:
        raise SystemExit("Review the terminal graph operations")

    records = {1: "b", 2: "a", 3: "c"}
    proj = "CAST(n.k AS INT) AS id"
    cases = [("hidden", proj, "n.s NEXT RETURN *", sorted(records, key=records.get)),
             ("distinct", "DISTINCT " + proj, "n.s", None),
             ("aggregate", proj, "COUNT(*)", None),
             ("group", proj + " GROUP BY id", "COUNT(*) DESC,id", sorted(records)),
             ("alias", "DISTINCT " + proj, "id DESC", sorted(records, reverse=True))]
    for tag, projection, keys, ids in cases:
        request = f"USE lean_terminal MATCH (n:T) RETURN {projection} ORDER BY {keys}"
        query = ("(SELECT string_agg(id::text,',' ORDER BY pos) FROM ROWS FROM("
                 f"gql.request('{request}') AS (id int)) WITH ORDINALITY t(id,pos))")
        expected["terminal " + tag] = query, "42000" if ids is None else ",".join(map(str, ids))

    edges = [(1, "ab", 2), (2, "bc", 3)]
    for i, names in enumerate(["xfz", "mfz", "nfz", "xez", "nez", "mez", "xfm", "xen"]):
        a, e, b = names
        request = ("USE lean_terminal MATCH (n:T)-[e:R]->(m:T) MATCH "
                   f"({a}:T)-[{e}:R]->({b}:T) RETURN CAST(n.k AS INT) AS v")
        count = sum(all(left["nem".index(k)] == v for k, v in zip(names, right) if k in "nem")
                    for left in edges for right in edges)
        expected[f"terminal join {i}"] = f"(SELECT count(*)::text FROM gql.request('{request}') AS t(v int))", str(count)

    strings = ["", "A", "Aa", "a", "\u00e9", "e\u0301", "\u07ff", "\u0800", "\uff21", "\U00010000", "\U0001f981"]
    for i, a in enumerate(strings):
        for j, b in enumerate(strings):
            request = f"RETURN ''{a}'' < ''{b}'' AS v"
            query = f"(SELECT v::text FROM gql.request('{request}') AS t(v boolean))"
            expected[f"terminal collation {i} {j}"] = query, str(a.encode() < b.encode()).lower()
    return expected


def choice_expectations(sql):
    """Resolve nullable parameter, CASE and MATCH results independently of Lean and SQL."""
    setup = ("SELECT gql.request('CREATE GRAPH lean_choice ANY');\n"
             "SELECT gql.request('USE lean_choice INSERT (a:T {k:1})-[:R {k:2}]->(b:T {k:2})-[:R]->(c:T {k:3}), (d:T)');")
    if sql.count(setup) != 1 or sql.count("SELECT gql.request('DROP GRAPH lean_choice');") != 1:
        raise SystemExit("Review the conditional expression graph")
    expected = {}
    simple = "CASE $k WHEN IS NULL, 1 THEN 7 WHEN < 3 THEN 9 WHEN 2 THEN 3 END"
    searched = "CASE WHEN $k IS NULL OR $k = 1 THEN 7 WHEN $k < 3 THEN 9 WHEN $k = 2 THEN 3 END"
    raising = "CASE WHEN $k IS NULL THEN 1/0 WHEN $k < 3 THEN 2 ELSE 1/0 END"
    values = (None, -1, 0, 1, 2, 3)

    def args(x):
        value = "NULL::gql.property_scalar" if x is None else f"gql.pack_property_scalar({x})"
        return f",ARRAY[ROW('k',{value})::gql.parameter]"

    def put(label, expr, value, params="", frame=False):
        read, ty = ("v", "jsonb") if frame else ("trim_scale(v)", "numeric")
        query = (f"(SELECT coalesce({read}::text,'null') FROM "
                 f"gql.request('RETURN {expr} AS v'{params}) AS t(v {ty}))")
        expected["choice " + label] = query, "null" if value is None else str(value)

    for i, x in enumerate(values):
        output = 7 if x is None or x == 1 else 9 if x < 3 else None
        put(f"simple {i}", simple, output, args(x))
        put(f"searched {i}", searched, output, args(x))
        put(f"raise {i}", raising, 2 if x is not None and x < 3 else "22012", args(x))
        for j, y in enumerate(values):
            token = "NULL" if y is None else str(y)
            put(f"nullif {i} {j}", f"NULLIF($k,{token})", None if x == y else x, args(x), True)
            result = next((z for z in (x, y) if z is not None), "22012")
            put(f"coalesce {i} {j}", f"COALESCE($k,{token},1/0)", result, args(x))
    put("unbound", simple, "42000")
    expected["choice user"] = ("(SELECT (v = SESSION_USER)::text FROM "
                               "gql.request('RETURN SESSION_USER AS v') AS t(v text))", "true")
    rows = ((1, 2, 2), (2, None, 3))
    fields = " || '/' || ".join(f"coalesce(gql._property_frame_to_jsonb({k})::text,'null')" for k in "aeb")
    for j, key in enumerate("aeb"):
        for i, x in enumerate(values):
            predicate, params = ("IS NULL", "") if x is None else ("= $k", args(x))
            statement = (f"USE lean_choice MATCH (a:T)-[e:R]->(b:T) WHERE {key}.k {predicate} "
                         "YIELD a,e,b RETURN a.k AS a, e.k AS e, b.k AS b")
            query = (f"(SELECT coalesce(string_agg({fields},',' ORDER BY {fields}),'') "
                     f"FROM gql.request('{statement}'{params}) "
                     "AS t(a gql.property_scalar,e gql.property_scalar,b gql.property_scalar))")
            selected = ["/".join("null" if v is None else str(v) for v in row) for row in rows if row[j] == x]
            expected[f"choice match {j} {i}"] = query, ",".join(sorted(selected))
    return expected


def mantissa_expectations():
    """Check decimal position and binary64 at literal and quotient boundaries independently."""
    expected = {}

    def add(name, token, answer, exact=False):
        projection = ("trim_scale(v * power(10::numeric,scale(v)))::text || ':' || scale(v)::text"
                      if exact else "encode(float8send(v),'hex')")
        ty = "numeric" if exact else "float8"
        query = f"(SELECT {projection} FROM gql.request('RETURN {token} AS v') AS t(v {ty}))"
        expected["mantissa " + name] = query, answer

    for i, token in enumerate(("000", "00123.0400", ".01", "1.0", "9007199254740993", "999999999999999999999.00001")):
        for sign in "+-":
            signed = sign + token
            scale = len(token.partition(".")[2])
            label = f"exact {i} {str(sign == '-').lower()}"
            add(label, signed, f"{int(signed.replace('.', ''))}:{scale}", True)

    midpoint = 5**1075
    largest = 2**1024 - 2**971
    sources = ("0e0", "1e-324", "3e-324", "25e-324",
               *(f"{n}e-1075" for n in (midpoint-1, midpoint, midpoint+1)),
               "1.00000000000000011102230246251565404236316680908203125e0",
               "1.00000000000000011102230246251565404236316680908203126e0",
               "1.00000000000000033306690738754696212708950042724609375e0",
               "125.00e-3", "0.125e2", "9007199254740993e0", f"{largest}e0", f"{largest+1}e0", "1e309")
    for i, token in enumerate(sources):
        for sign in "+-":
            signed = sign + token
            label = f"{i} {str(sign == '-').lower()}"
            if Fraction(token) > largest:
                add("raw " + label, signed, "42000")
                continue
            value = float(signed)
            add("raw " + label, signed, pack(">d", value).hex())
            if i < 7:
                add("sign " + label, f"-({signed})", pack(">d", -value).hex())
            if i < 7 or i in (10, 13):
                if not value:
                    result = "22012"
                else:
                    ratio = 1 / Fraction.from_float(value)
                    result = ("22003" if abs(ratio) > largest or abs(ratio) < Fraction(1, 2**1074)
                              else pack(">d", float(ratio)).hex())
                add("divide " + label, f"1e0 / ({signed})", result)
    return expected


def octet_expectations():
    """Independent byte operations and two's-complement packing, with the exact query text."""
    expected = {}
    values = [bytes.fromhex(h) for h in ("", "00", "0000", "0080", "00ff", "00ff00", "00ff01", "ff")]

    def literal(value):
        return f"X'{value.hex()}'"

    def add(name, query, result, ty="bytea", projection="coalesce(encode(v,'hex'),'null')"):
        source = query.replace("'", "''")
        expected["octet " + name] = f"(SELECT {projection} FROM gql.request('{source}') AS t(v {ty}))", result

    for spelling, lo, hi in (("BINARY(2)", 2, 2), ("VARBINARY(1)", 0, 1), ("BYTES(1,2)", 1, 2)):
        for i, xs in enumerate(values):
            add(f"member {spelling} {i}", f"RETURN {literal(xs)} IS TYPED {spelling} AS v",
                str(lo <= len(xs) <= hi).lower(), "boolean", "v::text")
            output = "22001" if any(xs[hi:]) else xs[:hi].ljust(lo, b"\0").hex()
            add(f"store {spelling} {i}", f"LET x TYPED {spelling} = {literal(xs)} RETURN x", output)

    for j, (spelling, lo, hi) in enumerate(CAST_TYPES):
        for i, xs in enumerate(CAST_INPUTS):
            x = "NULL" if xs is None else literal(xs)
            result = "null" if xs is None else xs[:hi].ljust(lo, b"\0").hex()
            add(f"cast {j} {i}", f"RETURN CAST({x} AS {spelling}) AS v", result)
    for i, xs in enumerate(CAST_INPUTS):
        x = "CAST(NULL AS BYTES(3))" if xs is None else literal(xs)
        for op in ("LEFT", "RIGHT"):
            # The length grammar requires a number. Bare NULL defaults to
            # BOOL under ID085 before either operand can propagate NULL.
            for size, result in (("NULL", "42000"), ("CAST(NULL AS INT)", "null")):
                add(f"slice {i} {op} {size}", f"RETURN {op}({x},{size}) AS v", result)
            for n in (-1, 0, 1, 2, 2**64):
                size = str(n)
                if xs is None:
                    result = "null"
                elif n < 0:
                    result = "22011"
                elif not n:
                    result = ""
                else:
                    result = (xs[:n] if op == "LEFT" else xs[-n:]).hex()
                add(f"slice {i} {op} {size}", f"RETURN {op}({x},{size}) AS v", result)

    for i, xs in enumerate(values):
        for j, ys in enumerate(values):
            x, y = literal(xs), literal(ys)
            result = "lt" if xs < ys else "eq" if xs == ys else "gt"
            add(f"order {i} {j}", f"RETURN CASE WHEN {x} < {y} THEN 'lt' WHEN {x} = {y} THEN 'eq' ELSE 'gt' END AS v",
                result, "text", "v")
        expr = f"{literal(xs)} || X'00ff'"
        value = xs + b"\0\xff"
        add(f"concat {i}", f"RETURN {expr} AS v, BYTE_LENGTH({expr}) AS n",
            f"{value.hex()}:{len(value)}", "bytea,n int", "encode(v,'hex') || ':' || n::text")

    for i, xs in enumerate((b"", b"\0\0", b"\0\xff\0\x80\0")):
        for mode, strip in (("LEADING", bytes.lstrip), ("TRAILING", bytes.rstrip), ("BOTH", bytes.strip)):
            add(f"trim {i} {mode}", f"RETURN TRIM({mode} X'00' FROM {literal(xs)}) AS v", strip(xs, b"\0").hex())
    for arg in (b"", b"\0\xff"):
        add(f"bad trim {len(arg)}", f"RETURN TRIM({literal(arg)} FROM X'ff') AS v", "22027")
    add("null concat", "RETURN X'ff' || NULL AS v", "null")

    for x in (-2**31, 1-2**31, -65537, -257, -256, -1, 0, 1, 255, 256, 65536, 0x01020304, 2**31-1):
        payload = x.to_bytes(4, "big", signed=True).hex()
        expected[f"integer encode {x}"] = f"right(gql.pack_property_scalar('{x}'::int)::text,8)", payload
        query = f"(gql.unpack_property_scalar('\\x12{payload}'::gql.property_scalar)).whole::text"
        expected[f"integer decode {payload}"] = query, str(x)
    return expected


def union_expectations(sql):
    """Independently test set membership and strict scalar contexts."""
    setup = ("SELECT gql.request('CREATE GRAPH lean_union ANY');\n"
             "SELECT gql.request('USE lean_union INSERT (:T {i:2,f:4E0,s:''3'',b:TRUE,z:NULL})');")
    drop = "SELECT gql.request('DROP GRAPH lean_union');"
    if sql.count(setup) != 1 or sql.count(drop) != 1:
        raise SystemExit("Review the union property fixture")
    expected = {}
    sources = "bifszm"
    absent = "zm"

    def check(label, expression, value):
        q = f"USE lean_union MATCH (n:T) RETURN {expression} AS v"
        statement = f"(SELECT v::text FROM gql.request('{q}') AS t(v boolean))"
        expected["union " + label] = statement, value

    for nullable in (False, True):
        b, i, f, s = [name if nullable else name + " NOT NULL"
                      for name in ("BOOLEAN", "DECIMAL", "FLOAT64", "STRING")]
        targets = [(f"{b}|{s}", "bs"), (f"{s}|{b}", "bs"), (f"{i}|{f}", "if"),
                   (f"{s}|{s}", "s"), (f"{s}|ANY<{b}|{f}>", "bsf")]
        for pos, (items, members) in enumerate(targets):
            for field in sources:
                answer = field in members or (field in absent and nullable)
                check(f"test {str(nullable).lower()} {pos} {field}",
                      f"n.{field} IS TYPED ANY<{items}>", str(answer).lower())
    for a in sources:
        answer = "false" if a in absent else "true" if a == "b" else "22G03"
        check(f"condition {a}", f"CASE WHEN n.{a} THEN TRUE ELSE FALSE END", answer)
        for b in sources:
            null = a in absent or b in absent
            concat = str(null).lower() if a in "szm" and b in "szm" else "22G03"
            plus = "true" if null else "false" if a in "if" and b in "if" else "22G03"
            check(f"concat {a} {b}", f"(n.{a} || n.{b}) IS NULL", concat)
            check(f"sum {a} {b}", f"(n.{a} + n.{b}) IS NULL", plus)
    section = sql.split(setup, 1)[1].split(drop, 1)[0]
    if re.findall(r"Lean/SQL mismatch for (union [^:]+):", section) != list(expected):
        raise SystemExit("Review ordering of union property tests")
    return expected


def model_expectations(sql):
    """Validate pinned references, scalar tag sets and nullability of typed LET."""
    setup = ("SELECT gql.request('CREATE GRAPH /lean_model ANY');\n"
             "SELECT gql.request('USE ./lean_model INSERT (:N {b:TRUE,i:7,d:1.5,f:2.5E0,s:''a'',z:NULL})');\n"
             "SELECT gql.request('SESSION SET GRAPH CURRENT_SCHEMA/lean_model SESSION SET GRAPH $saved = CURRENT_GRAPH');")
    replace = ("SELECT gql.request('CREATE OR REPLACE GRAPH HOME_SCHEMA/lean_model ANY');\n"
               "SELECT gql.request('USE /lean_model INSERT (:N {i:8})');")
    finish = "SELECT gql.request('DROP GRAPH lean_model SESSION CLOSE');"
    if any(sql.count(cmd) != 1 for cmd in (setup, replace, finish)):
        raise SystemExit("Review the model graph fixture")
    section = sql.split(setup, 1)[1].split(finish, 1)[0]
    before, separator, after = section.partition(replace)
    if not separator or before.count("mismatch for model property ") != 8 or after.count("mismatch for model ") != 7:
        raise SystemExit("Review the model replacement schedule")
    expected = {}
    names = "bidfsz"
    bits = "||".join(k + "::int::text" for k in names)
    decl = ",".join(k + " boolean" for k in names)
    for kind, members in [("BOOLEAN", "b"), ("DECIMAL", "id"), ("FLOAT64", "f"), ("STRING", "s")]:
        for nullable in (False, True):
            target = kind if nullable else kind + " NOT NULL"
            items = ",".join(f"n.{k} IS TYPED {target} AS {k}" for k in names)
            query = f"(SELECT {bits} FROM gql.request('USE $saved MATCH (n:N) RETURN {items}') AS t({decl}))"
            answer = "".join("1" if k in members or k == "z" and nullable else "0" for k in names)
            expected[f"model property {kind} {str(nullable).lower()}"] = (query, answer)
    for i, source in enumerate(["", "USE $saved "]):
        old = f"{source}MATCH (n:N) RETURN TRUE AS v"
        expected[f"model stale {i}"] = (f"(SELECT v::text FROM gql.request('{old}') AS t(v boolean))", "22G11")
    for i, path in enumerate(["", "/", "./", "HOME_SCHEMA/", "CURRENT_SCHEMA/"]):
        new = f"USE {path}lean_model MATCH (n:N) RETURN n.i = 8 AS v"
        expected[f"model name {i}"] = (f"(SELECT v::text FROM gql.request('{new}') AS t(v boolean))", "true")
    if re.findall(r"Lean/SQL mismatch for (model [^:]+):", section) != list(expected):
        raise SystemExit("Review ordering of model graph tests")
    for nullable in (False, True):
        label = str(nullable).lower()
        suffix = "" if nullable else " NOT NULL"
        null = "?" if nullable else "22004"
        for i, literal in enumerate(["TRUE", "FALSE", "NULL"]):
            cmd = f"LET x TYPED BOOLEAN{suffix} = {literal} RETURN x"
            query = f"(SELECT coalesce(v::text,'?') FROM gql.request('{cmd}') AS t(v boolean))"
            expected[f"model assignment boolean {label} {i}"] = (query, null if i == 2 else literal.lower())
        for lo, hi in [(0, 1), (1, 2), (2, 4)]:
            for i, value in enumerate([None, "", "a", "東b", "a   ", "abcde"]):
                literal = "NULL" if value is None else f"''{value}''"
                cmd = f"LET x TYPED STRING({lo},{hi}){suffix} = {literal} RETURN x"
                query = f"(SELECT coalesce('['||v||']','?') FROM gql.request('{cmd}') AS t(v text))"
                answer = null
                if value is not None:
                    answer = "22001" if value[hi:].strip(" ") else "[" + value[:hi].ljust(lo) + "]"
                expected[f"model assignment string {label} {hi} {i}"] = (query, answer)
    return expected


def join_expectations(sql):
    """Compute projected rows independently from the five edge occurrences."""
    setup = ("SELECT gql.request('CREATE GRAPH lean_join ANY');\n"
             "SELECT gql.request('USE lean_join INSERT (a:N {k:1})-[:E]->(b:N {k:2})"
             "-[:E]->(c:N {k:3})-[:E]->(d:N {k:4}),(a)-[:E]->(b),(c)-[:E]->(b)');")
    drop = "SELECT gql.request('DROP GRAPH lean_join');"
    if sql.count(setup) != 1 or sql.count(drop) != 1:
        raise SystemExit("Review the join graph fixture")
    section = sql.split(setup, 1)[1].split(drop, 1)[0]
    expected = {}
    edges = [(1, 2), (2, 3), (3, 4), (1, 2), (3, 2)]
    source = "USE lean_join MATCH (z:N)-[:E]->(a:N) MATCH "
    clauses = [
        ("(a:N)-[:E]->(c:N)", lambda z, a: [y for x, y in edges if x == a]),
        ("(c:N)-[:E]->(a:N)", lambda z, a: [x for x, y in edges if y == a]),
        ("(z:N)-[:E]->(c:N)", lambda z, a: [y for x, y in edges if x == z]),
        ("(c:N)", lambda z, a: range(1, 5)),
        ("(:N)-[:E]->(c:N)", lambda z, a: [y for _, y in edges]),
        ("(a:N)-[:Missing]->(c:N)", lambda z, a: []),
    ]
    for i, (clause, matches) in enumerate(clauses):
        rows = [(z, a, c) for z, a in edges for c in matches(z, a)]
        for desc in (False, True):
            key = "z DESC,a,c" if desc else "z,a,c"
            ordered = sorted(rows, key=lambda r: (-r[0] if desc else r[0], r[1], r[2]))
            for page in (False, True):
                selected = ordered[1:4] if page else ordered
                bounds = " OFFSET 1 LIMIT 3" if page else ""
                for drop_name, items, tail, left, right in [
                    ("a", "z,c", "*", 2, 0), ("c", "z,a", "z,a", 0, 1), ("z", "a,c", "*", 1, 2),
                ]:
                    stmt = (source + clause + " RETURN CAST(z.k AS INT) AS z,CAST(a.k AS INT) AS a,"
                            f"CAST(c.k AS INT) AS c ORDER BY {key}{bounds} NEXT YIELD {items} RETURN {tail}")
                    query = ("(SELECT coalesce(string_agg(x::text||y::text,',' ORDER BY ord),'') "
                             f"FROM ROWS FROM (gql.request('{stmt}') AS (x int,y int)) WITH ORDINALITY AS t(x,y,ord))")
                    label = f"join order {i} {str(desc).lower()} {str(page).lower()} {drop_name}"
                    expected[label] = (query, ",".join(f"{r[left]}{r[right]}" for r in selected))
    for i, clause in enumerate(["(z:N)-[:E]->(a:N)", "(a:N)-[:E]->(z:N)"]):
        cmd = source + clause + " RETURN TRUE AS x"
        count = sum(edges.count((y, x) if i else (x, y)) for x, y in edges)
        query = f"(SELECT count(*)::text FROM gql.request('{cmd}') AS t(x boolean))"
        expected[f"join both {i}"] = (query, str(count))
    if re.findall(r"Lean/SQL mismatch for (join [^:]+):", section) != list(expected):
        raise SystemExit("Review the join fixture ordering")
    return expected


def linear_expectations(sql):
    """Recompute correlated EXISTS bags and check when each snapshot was read."""
    setup = "SELECT gql.request('CREATE GRAPH linear_work ANY');"
    drop = "SELECT gql.request('DROP GRAPH linear_work');"
    if sql.count(setup) != 1 or sql.count(drop) != 1:
        raise SystemExit("Review the linear query fixture")
    section = sql.split(setup, 1)[1].split(drop, 1)[0]
    schedule = ["SELECT gql.request('USE linear_work INSERT (:N {x:1}),(:N {x:2}),(:N {x:2})');"]
    expected = {}

    def check(label, query, value):
        schedule.append("linear " + label)
        expected["linear " + label] = (query, value)

    for order, cmd in [("before", "CREATE GRAPH linear_temp ANY NEXT RETURN 1 AS x"),
                       ("after", "RETURN 1 AS x NEXT CREATE GRAPH linear_temp ANY")]:
        check("mixed " + order, f"(SELECT count(*)::text FROM (SELECT gql.request('{cmd}')) AS effects)", "42000")

    items = [1, 2, 2]
    catalog = ("(SELECT string_agg(graph_name,',' ORDER BY graph_name) FROM gql.graphs "
               "WHERE graph_name IN ('linear_work','linear_temp'))")
    schedule.append("BEGIN;")
    for stage, command, graph, size in [
        ("insert", "SELECT gql.request('USE linear_work INSERT (:N {x:7})');", "linear_work", len(items) + 1),
        ("replace", "SELECT gql.request('DROP GRAPH linear_work CREATE GRAPH linear_temp ANY');", "linear_temp", 0),
        ("restored", "ROLLBACK;", "linear_work", len(items)),
    ]:
        schedule.append(command)
        check("graph " + stage, catalog, graph)
        check("data " + stage, "(SELECT count(*)::text FROM gql.request("
              f"'USE {graph} MATCH (n:N) RETURN n.x = 7 AS x') AS t(x boolean))", str(size))

    for key in range(3):
        pattern = f"(m:N) WHERE m.x = n.x AND m.x = {key}"
        block = "MATCH " + pattern
        forms = ["{" + pattern + "}", "(" + pattern + ")", "{" + block + "}"]
        forms.extend("{" + block + " RETURN " + value + " AS z}" for value in ("TRUE", "FALSE", "DISTINCT NULL"))
        answers = [str(int(any(m == n == key for m in items))) for n in items]
        for i, form in enumerate(forms):
            for distinct in (False, True):
                qualifier = "DISTINCT " if distinct else ""
                stmt = f"USE linear_work MATCH (n:N) RETURN {qualifier}EXISTS {form} AS x"
                result = ",".join(sorted(set(answers) if distinct else answers))
                for nested in (False, True):
                    cmd = "{ " + stmt + " }" if nested else stmt
                    query = ("(SELECT coalesce(string_agg(x::int::text,',' ORDER BY x),'') "
                             f"FROM gql.request('{cmd}') AS t(x boolean))")
                    check(f"exists {key} {i} {str(distinct).lower()} {str(nested).lower()}", query, result)
    observed = re.sub(r"DO \$conversion\$.*?Lean/SQL mismatch for (linear [^:]+):.*?END \$conversion\$;",
                      r"\1", section, flags=re.S)
    if observed.strip().splitlines() != schedule:
        raise SystemExit("Review the order of transaction and linear query checks")
    return expected


def working_expectations(sql):
    """Check column order and bags against a separately evaluated four-node graph."""
    setup = ("SELECT gql.request('CREATE GRAPH lean_working ANY');\n"
             "SELECT gql.request('USE lean_working INSERT (:W {n:1}),(:W {n:2}),(:W {n:2}),(:W {n:7})');\n")
    if sql.count(setup) != 1 or sql.count("SELECT gql.request('DROP GRAPH lean_working');") != 1:
        raise SystemExit("Review the working-table graph fixture")
    expected = {}

    def add(label, query, rows, grouped=False):
        second = "bigint" if grouped else "boolean"
        right = "b::text" if grouped else "coalesce(b::int::text,'?')"
        sql_query = ("(SELECT coalesce(string_agg(s,',' ORDER BY s COLLATE \"C\"),'') "
                     f"FROM (SELECT coalesce(a::int::text,'?')||{right} AS s FROM "
                     f"gql.request('{query}') AS t(a boolean,b {second})) z)")
        expected["working " + label] = (sql_query, ",".join(sorted(rows)))

    stages = ["", " NEXT RETURN *", " NEXT RETURN z,a", " NEXT RETURN DISTINCT *",
              " NEXT RETURN * NEXT RETURN z,a"]
    fields = ["p.n=7", "p.missing=1", "e IS NULL"]
    for optional in (False, True):
        for empty in (False, True):
            source = "USE lean_working MATCH (p:W)" + (" WHERE FALSE" if empty else "")
            if optional:
                source += " OPTIONAL MATCH (p)-[e]->()"
            for i, field in enumerate(fields if optional else fields[:2]):
                label = f"{optional} {empty} {i}".lower()
                rows = [] if empty else [(str(int(n == 2)), (str(int(n == 7)), "?", "1")[i])
                                         for n in (1, 2, 2, 7)]
                for distinct in (False, True):
                    quantifier = " DISTINCT" if distinct else ""
                    first = f"{source} RETURN{quantifier} p.n=2 AS z,{field} AS a"
                    for j, tail in enumerate(stages):
                        selected = set(rows) if distinct or j == 3 else rows
                        output = [a+z if j in (1, 3) else z+a for z, a in selected]
                        add(f"{label} {str(distinct).lower()} {j}", first + tail, output)
                keys = [a for _, a in rows]
                add("group " + label, f"{source} RETURN {field} AS a,COUNT(*) AS c GROUP BY a",
                    [key + str(keys.count(key)) for key in set(keys)], grouped=True)
    return expected


def identity_expectations():
    """Compare three-valued predicates separately from DISTINCT cardinality."""
    expected = {}
    unknown, yes, no = "?/?", "true/false", "false/true"

    def predicate(name, left, right, outcome):
        expression = f"RETURN {left} = {right} AS x, {left} <> {right} AS y".replace("'", "''")
        query = ("(SELECT (coalesce(x::text,'?')||'/'||coalesce(y::text,'?')) FROM "
                 f"gql.request('{expression}') AS t(x boolean,y boolean))")
        expected["identity " + name] = (query, outcome)

    samples = [(None, None), (1, None), (None, 1), (1, 1), (1, 2), (2, 1)]
    for i, x in enumerate(samples):
        for j, y in enumerate(samples):
            mismatch = any(u != v for u, v in zip(x, y) if None not in (u, v))
            outcome = no if mismatch else unknown if None in x + y else yes
            a, b, c, d = ("NULL" if n is None else str(n) for n in x + y)
            records = ("{a:" + a + ",b:" + b + "}", "{b:" + d + ",a:" + c + "}")
            lists = (f"[{a},{b}]", f"[{c},{d}]")
            for kind, (left, right) in (("record", records), ("list", lists)):
                label = f"{kind} {i} {j}"
                predicate(label, left, right, outcome)
                expression = f"FOR v IN [{left},{right}] RETURN DISTINCT v"
                query = f"(SELECT count(*)::text FROM gql.request('{expression}') AS t(v jsonb))"
                expected["identity count " + label] = (query, "1" if x == y else "2")
            if i == j or j == 0:
                predicate(f"nested {i} {j}", f"[{records[0]}]", f"[{records[1]}]", outcome)
    for i, text in enumerate(("NULL", "UNKNOWN", "TRUE", "FALSE", "0", "1.0", "1e0", "'abc'", "{}", "[1]")):
        predicate(f"left {i}", "NULL", text, unknown)
        predicate(f"right {i}", text, "NULL", unknown)
    predicate("empty record", "{}", "{}", yes)
    predicate("empty list", "[]", "[]", yes)
    predicate("size", "[NULL]", "[NULL,1]", no)
    predicate("names", "{a:1}", "{b:1}", "42000")
    predicate("types", "{a:1}", "{a:TRUE}", "42000")
    predicate("mixed", "1.0", "1e0", yes)
    predicate("scale", "1.0", "1", yes)
    predicate("unicode", "'é'", "'e\u0301'", no)
    return expected


def operation_expectations():
    """Use rational arithmetic and declared scales independently of the Lean coefficients."""
    pairs = [((125, -2), (4, 0)), ((100, -2), (0, -3)), ((0, -2), (3, 0)),
             ((1, -1000), (2, 0)), ((49, -1002), (1, 0)), ((51, -1002), (1, 0)),
             ((1, -1001), (3, -1)), ((1, -8191), (1, -8192)), ((1, -8192), (1, -8192)),
             ((1, -16383), (1, -16383)), ((9, 131071), (1, 131071)),
             ((1, 131071), (10, 0)), ((1, 131071), (1, -1))]
    expected = {}

    integer_limit = 10**131072

    def operand(atom):
        n, e = atom
        return n * Fraction(10)**e, max(0, -e)

    def evaluate(left, right, op):
        # Parenthesized primaries can already have failed. A NULL only
        # suppresses the local operation, not a failure in a primary.
        for value in (left, right):
            if isinstance(value, str):
                return value
        if left is None or right is None:
            return None
        x, s = left
        y, t = right
        if op == "/" and not y:
            return "22012"
        r = {"+": lambda: x+y, "-": lambda: x-y, "*": lambda: x*y, "/": lambda: x/y}[op]()
        scale = {"*": s+t, "/": 1000}.get(op, max(s, t))
        if op == "/":
            q, rem = divmod(abs(r.numerator) * 10**scale, r.denominator)
            q += int(rem * 2 >= r.denominator)
            if r and not q:
                return "22003"
            r = Fraction(-q if r < 0 else q, 10**scale)
        # ID065/ID066 give every intermediate 131072 integral digits.
        # The declared scale can exceed the PostgreSQL numeric limit.
        if abs(r) >= integer_limit:
            return "22003"
        return r, scale

    def publish(result):
        if result is None or isinstance(result, str):
            return result
        r, declared = result
        scale = min(declared, 16383)
        coefficient = r * 10**scale
        if coefficient.denominator != 1:
            # Only trailing zeros may be discarded at the SQL boundary.
            return "22003"
        q = abs(coefficient.numerator)
        shift = 0 if q < 10**2048 else 131070
        q, tail = divmod(q, 10**shift)
        assert tail == 0
        return (q if r >= 0 else -q, shift-scale, scale)

    def add(name, expr, a, b, result, integer=False):
        result = publish(result)
        first = (f"gql.pack_property_scalar(({a[0]})::integer)" if integer else
                 f"gql.pack_exact_scalar({a[0]}e{a[1]})")
        args = (f"ARRAY[('a',{first})::gql.parameter,"
                f"('b',gql.pack_exact_scalar({b[0]}e{b[1]}))::gql.parameter]")
        if result is None:
            projection = "(v IS NULL)::text"
        elif isinstance(result, str):
            projection = "v::text"
        else:
            n, e, scale = result
            projection = f"(v = {n}e{e} AND scale(v) = {scale})::text"
        query = f"(SELECT {projection} FROM gql.request('RETURN {expr} AS v',{args}) AS q(v numeric))"
        expected["operation " + name] = (query, result if isinstance(result, str) else "true")

    for i, (a, b) in enumerate(pairs):
        for op in ("+-*/" if i < 11 else "*/"):
            for negative in (False, True):
                x = (-a[0] if negative else a[0], a[1])
                y = (b[0] if i % 2 else -b[0], b[1])
                expr = ("-" if negative else "+") + f"$a {op} " + ("$b" if i % 2 else "-$b")
                add(f"{i} {op} {str(negative).lower()}", expr, a, b, evaluate(operand(x), operand(y), op))
    for i in (1, 8, 11):
        a, b = pairs[i]
        op = "/" if i == 1 else "*"
        inner = evaluate(operand(a), operand(b), op)
        expr = f"$a {op} $b"
        add(f"{i} nested", f"({expr}) * NULL", a, b, evaluate(inner, None, "*"))
        # Without parentheses the NULL is in the same product region.
        add(f"{i} guarded", f"{expr} * NULL", a, b, None)
        add(f"{i} chain", f"{expr} / 0", a, b, evaluate(inner, operand((0, 0)), "/"))
    for n in (-2147483648, 2147483647):
        for b in ((1, -3), (3, -1000)):
            for op in "+-*/":
                add(f"int {n} {op} {b[1]}", f"$a {op} $b", (n, 0), b,
                    evaluate(operand((n, 0)), operand(b), op), True)
    return expected


def frame_expectations():
    """Resolve the CASE operand for each current row, group or entire table."""
    rows = [2, 3, 2, 1]
    source = "FOR x IN [2,3,2,1] "
    empty = source + "FILTER FALSE "
    shapes = [("", "1", "", [1]), (source, "x", "", rows),
              (source, "COUNT(*)", " GROUP BY x", [rows.count(x) for x in set(rows)]),
              (source, "COUNT(*)", " GROUP BY ()", [len(rows)]),
              (empty, "COUNT(*)", " GROUP BY ()", [0]),
              (empty, "x", "", [])]
    cases = [(1, "7", 2, "5", "-9"), (1, "NULL", 2, "8", "NULL"),
             (5, "1/0", 4, "NULL", "9"), (2, "7", 1, "1/0", "NULL"),
             (0, "1/0", 2, "NULL", "-3")]
    expected = {}
    for i, (prefix, selector, suffix, operands) in enumerate(shapes):
        for j, (a, u, b, v, fallback) in enumerate(cases):
            arms = {a: u, b: v}
            values = [arms.get(key, fallback) for key in operands]
            result = "22012" if "1/0" in values else ",".join(sorted(
                "?" if value == "NULL" else value for value in values))
            body = (f"{prefix}RETURN CASE {selector} WHEN {a} THEN {u} WHEN {b} THEN {v}"
                    f" ELSE {fallback} END AS v{suffix}")
            for depth in (0, 1, 2, 4):
                stmt = "{ " * depth + body + " }" * depth
                query = ("(SELECT coalesce(string_agg(s,',' ORDER BY s COLLATE \"C\"),'') "
                         "FROM (SELECT coalesce(trim_scale(v)::text,'?') AS s FROM "
                         f"gql.request('{stmt}') AS t(v numeric)) a)")
                expected[f"frame {i} {j} {depth}"] = (query, result)
    return expected


def sorting_expectations(sql):
    """Sort each column stably from last to first, independently of Lean's lexicographic merge."""
    source = [(2, "B", True), (2, "a", False), (1, "東", None), (1, "Z", True),
              (1, None, False), (2, None, None), (None, "B", None), (None, None, True),
              (2, "B", True), (None, None, None)]
    rows = [dict(i=i, k=k, s=s, b=b) for i, (k, s, b) in enumerate(source, 1)]

    def node(row):
        def literal(v):
            if isinstance(v, str):
                return f"''{v}''"
            return str(v).upper()
        props = ",".join(f"{name}:{literal(v)}" for name, v in row.items() if v is not None)
        return "(:PageRows {" + props + "})"

    setup = ["SELECT gql.request('CREATE GRAPH lean_sort ANY');"]
    for i in range(0, len(rows), 4):
        nodes = ", ".join(map(node, rows[i:i+4]))
        setup.append(f"SELECT gql.request('USE lean_sort INSERT {nodes}');")
    if sql.count("\n".join(setup)) != 1 or sql.count("SELECT gql.request('DROP GRAPH lean_sort');") != 1:
        raise SystemExit("Review sorting graph setup and cleanup")
    keys = ("k", "k DESC", "k,i", "k DESCENDING,i", "s,i DESC", "b DESC,i ASCENDING", "k,s,b,i",
            "s DESC,b ASC,i DESC", "b,k DESC,s,i", "k ASC NULLS FIRST,i",
            "s DESC NULLS LAST,b ASC NULLS FIRST,i", "k DESC NULLS FIRST,s NULLS LAST,i DESC", "")
    pages = ("", " OFFSET 0", " OFFSET 2 LIMIT 4", " SKIP 1 LIMIT 5", " LIMIT 0", " LIMIT 4",
             " OFFSET 9 LIMIT 4", " SKIP 12")
    expected = {}
    for i, order in enumerate(keys):
        specs = order.split(",") if order else []
        ordered = rows[:]
        for spec in reversed(specs):
            name = spec[0]
            desc = " DESC" in spec
            first = " FIRST" in spec if " NULLS" in spec else desc
            nulls = [row for row in ordered if row[name] is None]
            data = [row for row in ordered if row[name] is not None]
            data.sort(key=lambda row: row[name], reverse=desc)
            ordered = nulls + data if first else data + nulls
        for j, page in enumerate(pages):
            if not specs and not page:
                continue
            skip = re.search(r"(?:OFFSET|SKIP) (\d+)", page)
            limit = re.search(r"LIMIT (\d+)", page)
            left = int(skip[1]) if skip else 0
            subset = ordered[left:left + int(limit[1])] if limit else ordered[left:]
            # Ties on the only key are indistinguishable. Without ORDER BY
            # the selected subset is implementation dependent.
            field = "k" if len(specs) == 1 else "i"
            value = (",".join("_" if r[field] is None else str(r[field]) for r in subset)
                     if specs else str(len(subset)))
            for before in (True, False):
                clause = ""
                if specs:
                    clause = " ORDER BY " + ",".join(("p." if before else "") + s for s in specs)
                clause += page
                output = " RETURN p.k AS k,p.s AS s,p.b AS b,p.i AS i"
                gql = "USE lean_sort MATCH (p:PageRows)" + (clause + output if before else output + clause)
                cols = ",".join(f"{n} gql.property_scalar" for n in "ksbi")
                agg = (f"coalesce(string_agg(coalesce(gql._property_frame_to_jsonb({field})::text,'_'),"
                       "',' ORDER BY pos),'')" if specs else "count(*)::text")
                query = (f"(SELECT {agg} FROM ROWS FROM(gql.request('{gql}') AS ({cols})) "
                         "WITH ORDINALITY AS t(k,s,b,i,pos))")
                expected[f"sorting {i} {j} {str(before).lower()}"] = (query, value)
    for count in (2, 3, 65, 129):
        for tag in ("i", "i DESC", "k", "k DESC", "literal"):
            literal = tag == "literal"
            field = "k" if tag.startswith("k") else "i"
            orders = "".join(" ORDER BY " + (str(j + 1) if literal else "p." + tag) for j in range(count))
            gql = f"USE lean_sort MATCH (p:PageRows){orders} RETURN p.{field} AS v"
            if literal:
                agg = "count(*)::text"
                result = str(len(rows))
            else:
                sequence = sorted((r[field] for r in rows), key=lambda v: (v is None, v), reverse=tag.endswith(" DESC"))
                result = ",".join("_" if v is None else str(v) for v in sequence)
                agg = "coalesce(string_agg(coalesce(gql._property_frame_to_jsonb(v)::text,'_'),',' ORDER BY pos),'')"
            query = (f"(SELECT {agg} FROM ROWS FROM(gql.request('{gql}') AS (v gql.property_scalar)) "
                     "WITH ORDINALITY AS t(v,pos))")
            expected[f"sorting repeat {count} {tag}"] = (query, result)
    return expected


def lexical_tables():
    """Check the order and bounds assumed by lexical_search_iff for both C profiles."""
    src = Path(__file__).resolve().parents[1] / "src/query"
    for path, count in (("unicode_xid.h", 1074), ("unicode_xid_17.h", 1088)):
        rows = (src / path).read_text(encoding="utf-8").split("gql_xid_ranges[] = {")[1].split("};")[0]
        previous = 127
        for row in rows.strip().splitlines():
            match = re.fullmatch(r"\s*\{(0x[0-9A-F]+), (0x[0-9A-F]+), (true|false)\},?", row)
            if not match or not previous < int(match[1], 16) <= int(match[2], 16) <= 0x10ffff:
                raise SystemExit(f"Invalid or overlapping XID ranges in {path}: {row}")
            previous = int(match[2], 16)
        if len(rows.strip().splitlines()) != count:
            raise SystemExit(f"Review Unicode table revision in {path}")
    body = (src / "reserved_words.h").read_text(encoding="utf-8").split("reserved_words[] = {")[1].split("};")[0]
    if not re.fullmatch(r'(?:\s*"[A-Z_0-9]{1,127}",){262}\s*"[A-Z_0-9]{1,127}",?\s*', body):
        raise SystemExit("Review ASCII GQL reserved word table")
    words = re.findall(r'"([^"]+)"', body)
    if sorted(set(words)) != words or "TYPE" not in words:
        raise SystemExit("Check ordering, duplicates and TYPE in reserved words")
    return set(words)


def lexical_expectations():
    """Check queries as well as outcomes. The sampled Unicode mappings are stable across profiles."""
    words = lexical_tables()
    expected = {}

    def add(key, args, ok):
        query = f"(SELECT v::text FROM gql.request({args}) AS t(v boolean))"
        expected[key] = (query, "true" if ok else "42000")

    def param(name, n=7):
        return f"ROW('{name}',gql.pack_property_scalar({n}))::gql.parameter"

    names = ["all_different", "TyPe", "ſelect", "seßion", "oﬀset", "ﬁlter", "ﬂoat", "lımıt",
             "caﬅ", "caﬆ", "xﬃ", "xﬄ", "Graph", "type_", "ſelect_", "0", "_", "e\u0301", "é", "\u0301a", "東京"]
    for i, name in enumerate(names):
        free = name.upper() not in words
        add(f"regular {i}", f"'rEtUrN TRUE aS {name}'", free and name.isidentifier())
        add(f"extended {i}", f"'RETURN ${name} = 7 AS v',ARRAY[{param(name)}]", free and ("_" + name).isidentifier())
    for i, name in enumerate(names + ["two words", "a\x60b", 'a"b', "a\\b"]):
        for delim in ('"', "\x60"):
            body = name.replace("\\", "\\\\").replace(delim, delim * 2)
            add(f"quoted {i} {ord(delim)}",
                f"'RETURN ${delim}{body}{delim} = 7 AS v',ARRAY[{param(name)}]", True)
    for i, (a, b) in enumerate([("A", "a"), ("é", "e\u0301"), ("ß", "ss")]):
        add(f"distinct {i}", f"'RETURN ${a} = 7 AND ${b} = 9 AS v',ARRAY[{param(a)},{param(b, 9)}]", a != b)
    for cp in [*range(8, 15), 32, 133, 160, 5760, *range(8192, 8204), 8232, 8233, 8239, 8287, 8288, 12288]:
        add(f"space {cp}", f"'RETURN' || chr({cp}) || 'TRUE AS v'", chr(cp).isspace())
    for cp in (0x200e, 0x200f, *range(0x202a, 0x202f), *range(0x2066, 0x206a)):
        ok = cp in (0x200e, 0x200f)
        add(f"line {cp}", f"'RETURN//' || chr({cp}) || chr(10) || 'TRUE AS v'", ok)
        add(f"bracket {cp}", f"'RETURN/*' || chr({cp}) || '*/TRUE AS v'", ok)
    for i, gap in enumerate(["", " ", "/**/", "/*x*/"]):
        add(f"adjacency {i}", f"'RETURN{gap}$x = 7 AS v',ARRAY[{param('x')}]", bool(gap))
    return expected


def syntax_expectations():
    """Independently check the five restrictions, boundary names and byte pairs."""
    expected = {case: "true" for case in (
        "projection", "yield no", "regular name", "plain list", "duplicate types")}
    expected.update({case: "42000" for case in (
        "no projection", "yield no bindings", "temporary variable", "group list", "singleton union")})
    for n in (0, 1, 127, 128):
        expected[f"identifier {n}"] = "true" if 1 <= n <= 127 else "42000"
    for i, parts in enumerate((("41", "42"), ("4", "142"), ("ff", ""))):
        for j, newline in enumerate((False, True, False, True, True)):
            value = "42000"
            if newline and all(len(p) % 2 == 0 for p in parts):
                value = b"".join(bytes.fromhex(p) for p in parts).hex()
            expected[f"bytes {i} {j}"] = value
    return expected


def average_expectations():
    """Round an exact integer ratio once, independently of the split C and Lean algorithms."""
    expected = {}
    magnitudes = (1, 2, 3, 4, 5, 7, 10, 11, 1000, 2001)
    for n in (0, *magnitudes, *(-i for i in magnitudes)):
        for d in (1, 2, 3, 4, 5, 6, 7, 10, 11):
            rounded = (2 * abs(n) + d) // (2 * d)
            if n < 0:
                rounded = -rounded
            for scale in (0, 1, 2, 7, 1000, 1001, 16383):
                operand = f"'{n}e-{scale}'::numeric"
                query = (f"(SELECT gql._avg_exact(CASE WHEN j = 1 THEN {operand} ELSE 0 END,{scale})::text "
                         f"FROM generate_series(1,{d}) AS t(j))")
                result = "'22003'" if n and not rounded else f"('{rounded}e-{scale}'::numeric)::text"
                expected[f"{n} {d} {scale}"] = (query, result)
    return expected


def arithmetic_expectations():
    """Finite endpoints and SQLSTATE after rounding *each* FLOAT operation."""
    expected = {case: "22003" for case in (
        "p.hi + 1", "p.lo - 1", "1e0 + p.hi", "1e0 - p.lo",
        "p.hi + 1.0", "p.lo - 1.0", "p.hi * p.up", "p.lo / p.down",
        "p.tiny * p.down", "p.tiny / p.up", "(p.hi - 1) + 1",
        "(p.hi + 1) - 1", "1 - (p.lo + 1)", "1 + (p.lo - 1)", "(p.hi * p.down) * p.up")}
    expected["p.hi / 0"] = "22012"
    for value, cases in (
            (sys.float_info.max, ("p.hi - 1", "p.down * p.hi")),
            (-sys.float_info.max, ("p.lo + 1.0", "p.lo / p.up")),
            (2.0**-1074, ("p.up * p.tiny", "p.tiny / p.down")),
            (0.0, ("p.hi + p.lo", "(p.hi - 1) + p.lo"))):
        for case in cases:
            expected[case] = pack(">d", value).hex()
    return expected


# Expected value (or caught SQLSTATE), and the primary diagnostic expected
# in the psql log. A failed statement must not emit a completion notice.
SCOPE = {
    "create": ("0", "00001"), "descriptor": ("0A000", None),
    "untouched": ("0", None), "rollback": ("42000", "42000"),
    "catalog": ("lean_scope", None), "sequence": ("0", "00001"),
    "sequenceafter": ("1", None), "parameter": ("0", "00001"),
    "depth0": ("7", "00000"), "depth1": ("9", "00000"),
    "depth2": ("7", "00000"), "error": ("22012", "22012"),
    "restored": ("7", "00000"), "insert": ("0", "00001"),
    "correlated": ("false/false,true/true", "00000"), "empty": ("0", "02000"),
    "warning": ("0", "01G11"), "precedence": ("0", "02000"),
    "readonly": ("25G03", "25G03"), "pending": ("0", "00001"),
    "hostrollback": ("1", None), "drop": ("0", "00001"),
    "close": ("0", "00001"), "closed": ("42000", "42000"),
}
STATUSES = [(key, code) for key, (_, code) in SCOPE.items() if code]


def check_log(log):
    """Check stderr from a single ON_ERROR_STOP run, not the SQL comments."""
    markers = re.findall(r"LEAN-SCOPE (\w+) (\w{5})\s*(.*?)LEAN-SCOPE-END", log, re.S)
    if ([(key, code) for key, code, _ in markers] != STATUSES or
            log.count("LEAN-SCOPE-END") != len(STATUSES) or
            re.search(r"\b(?:ERROR|FATAL|PANIC):", log)):
        raise SystemExit("Missing or failed SQL execution in diagnostic log")
    for key, code, body in markers:
        actual = re.findall(r"\b(NOTICE|WARNING):\s+([0-9A-Z]{5})\b", body)
        expected = [("WARNING", "01G11")] if key in ("warning", "precedence") else []
        if code[:2] in ("00", "01", "02"):
            expected.append(("NOTICE", code))
        if actual != expected:
            raise SystemExit(f"Incorrect execution status {key}: {actual} instead of {expected}")
    casts = re.findall(r"LEAN-CAST (\d+) (\d+) (\w{5})\s*(.*?)LEAN-CAST-END", log, re.S)
    if ([(j, i, code) for j, i, code, _ in casts] != CAST_STATUSES or
            log.count("LEAN-CAST-END") != len(CAST_STATUSES)):
        raise SystemExit("Missing or inconsistent CAST diagnostic markers")
    for j, i, code, body in casts:
        actual = re.findall(r"\b(NOTICE|WARNING):\s+([0-9A-Z]{5})\b", body)
        expected = ([("WARNING", code)] if code == "01004" else []) + [("NOTICE", code)]
        if actual != expected:
            raise SystemExit(f"Incorrect CAST diagnostics {j} {i}: {actual} instead of {expected}")
    print(f"Checked {len(casts)} CAST diagnostic sequences.")
    print(f"Checked {len(markers)} request diagnostic sequences.")


def exact_expectations():
    """Check each packed source, target vector and expected value independently."""
    fixtures = {}

    def add(label, n, s, kind, scale, width):
        value = Fraction(n, 10**s)
        units = value * 10**scale
        if kind in (1, 2):
            limit = 2**(width - (kind == 1))
            fits = (-limit if kind == 1 else 0) <= units < limit
        else:
            fits = abs(units) < 10**width and (kind == 3 or units >= 0)
        result = (f"('{units.numerator}e-{scale}'::numeric)::text"
                  if fits and units.denominator == 1 else "'22003'")
        query = (f"gql._property_frame_to_jsonb(gql._assign_scalar(gql.pack_property_scalar("
                 f"'{n}e-{s}'::numeric),ARRAY[4,{kind},{scale},{width}]))::text")
        if (label, query) in fixtures:
            raise ValueError(f"Duplicate exact assignment fixture {label}")
        fixtures[label, query] = result

    for signed in (False, True):
        name = str(signed).lower()
        kind = 3 if signed else 5
        for p, s in ((1, 0), (3, 2), (4, 4), (20, 9), (1000, 1000), (1002, 1)):
            m = 10**p
            for n, src in [(a, s) for a in (-m, 1-m, -1, 0, m-1, m)] + [(125, s+1), (120, s+1), (1, 0)]:
                add(f"decimal {name} {p} {s} input scale {src}", n, src, kind, s, p)
        for s in (0, 16383):
            add(f"full-width decimal {name} {s}", -1 if signed else 1, s, kind, s, 131072+s)
        for bits in (8, 64, 256):
            limit = 2**(bits-signed)
            for n in (-10*limit, 10*(limit-1), 10*limit, 15, -10):
                add(f"fixed to integer {name} {bits} {n}", n, 1, 1 if signed else 2, 0, bits)
    return fixtures


def clock_expectations():
    """Check the §20.8 field conversions independently using signed timedeltas."""
    def offset(minutes):
        hours, rest = divmod(abs(minutes), 60)
        return f"{'-' if minutes < 0 else '+'}{hours:02d}:{rest:02d}"

    def clock(day, ticks, zone):
        base = ("time '00:00:00'" if day is None else
                f"(date '2000-01-01' + ({day})::int)::timestamp")
        value = f"to_jsonb({base} + interval '{ticks} microseconds')"
        if zone is None:
            return value
        return f"to_jsonb(({value} #>> '{{}}') || '{offset(zone)}')"

    fixtures = {}
    for day in (None, 0, 59):
        base = "time" if day is None else "timestamp"
        for ticks, session in ((0, -30), (86399999999, 345)):
            for zone in (None, -840, -30, 0, 345, 840):
                source = base if zone is None else base + "tz"
                option = "none" if zone is None else f"(some {zone})"
                for zoned in (False, True):
                    target = base + "tz" if zoned else base
                    z = (zone if zone is not None else session) if zoned else None
                    change = timedelta(microseconds=ticks, minutes=0 if zoned else (zone or 0))
                    date = day + change.days if day is not None else None
                    time = change.seconds * 1000000 + change.microseconds
                    query = (f"gql._temporal_value({clock(day, ticks, zone)},'{source}',"
                             f"'{target}','{offset(session)}')::text")
                    name = f"clock {source} to {target} {ticks} {option}"
                    fixtures[name, query] = f"({clock(date, time, z)})::text"
    return fixtures


def check(sql):
    if len(re.findall(r"^DO \$", sql, re.M)) != 5142 or sql.count("Lean/SQL mismatch for") != 5157:
        raise SystemExit("Review the generated SQL inventory")
    if re.findall(r"^\\warn LEAN-SCOPE (\w+) (\w{5})$", sql, re.M) != STATUSES:
        raise SystemExit("Review the generated request diagnostic markers")
    casts = re.findall(r"^\\warn LEAN-CAST (\d+) (\d+) (\w{5})\n(.*?)^\\warn LEAN-CAST-END$", sql, re.M | re.S)
    if ([(j, i, code) for j, i, code, _ in casts] != CAST_STATUSES or
            any(f"Lean/SQL mismatch for octet cast {j} {i}:" not in body for j, i, _, body in casts)):
        raise SystemExit("Review CAST SQL and diagnostic pairing")
    clocks = clock_expectations()
    exact = exact_expectations()
    scope = SCOPE.copy()
    averages = average_expectations()
    syntax = syntax_expectations()
    lexical = {"lexical " + k: v for k, v in lexical_expectations().items()}
    lexical.update(quoted_expectations())
    lexical.update(table_expectations())
    lexical.update(sorting_expectations(sql))
    lexical.update(frame_expectations())
    lexical.update(operation_expectations())
    lexical.update(identity_expectations())
    lexical.update(working_expectations(sql))
    lexical.update(linear_expectations(sql))
    lexical.update(join_expectations(sql))
    lexical.update(model_expectations(sql))
    lexical.update(union_expectations(sql))
    lexical.update(octet_expectations())
    lexical.update(mantissa_expectations())
    lexical.update(choice_expectations(sql))
    lexical.update(terminal_expectations(sql))
    lexical.update(site_expectations(sql))
    lexical.update(agent_expectations(sql))
    lexical.update(private_expectations(sql))
    lexical.update(bag_expectations(sql))
    lexical.update(transfer_expectations(sql))
    lexical.update(closed_expectations())
    lexical.update(inline_expectations())
    lexical.update(correlated_expectations())
    lexical.update(candidate_expectations(sql))
    arithmetic = arithmetic_expectations()
    pending = {(p, i, sign) for p in (24, 53) for i in range(26) for sign in (-1, 1)}
    for block in re.findall(r"DO \$conversion\$(.*?)END \$conversion\$;", sql, re.S):
        case = re.search(r"Lean/SQL mismatch for ((?:decimal|full-width decimal|fixed to integer) [^:]+):", block)
        if case:
            query = re.search(r"SELECT (.+) INTO actual;", block)
            expected = exact.pop((case[1], query[1]), None) if query else None
            if expected is None or f"IF actual IS DISTINCT FROM {expected} THEN" not in block:
                raise SystemExit(f"Inconsistent exact assignment fixture {case[1]}")
            continue
        case = re.search(r"Lean/SQL mismatch for (clock [^:]+):", block)
        if case:
            query = re.search(r"SELECT (.+) INTO actual;", block)
            expected = clocks.pop((case[1], query[1]), None) if query else None
            if expected is None or f"IF actual IS DISTINCT FROM {expected} THEN" not in block:
                raise SystemExit(f"Inconsistent clock fixture {case[1]}")
            continue
        case = re.search(r"Lean/SQL mismatch for scope ([^:]+):", block)
        if case:
            expected, _ = scope.pop(case[1], (None, None))
            if expected is None or f"IF actual IS DISTINCT FROM '{expected}' THEN" not in block:
                raise SystemExit(f"Inconsistent execution fixture {case[1]}")
            continue
        case = re.search(r"Lean/SQL mismatch for ((?:lexical|quoted|table|sorting|frame|operation|identity|working|linear|join|model|union|octet|integer|mantissa|choice|terminal|site|agent|private|bag|transfer|closed|inline|correlated|candidate) [^:]+):", block)
        if case:
            query, expected = lexical.pop(case[1], (None, None))
            if (query is None or f"SELECT {query} INTO actual;" not in block or
                    f"IF actual IS DISTINCT FROM '{expected}' THEN" not in block):
                raise SystemExit(f"Inconsistent SQL fixture {case[1]}")
            continue
        case = re.search(r"Lean/SQL mismatch for syntax ([^:]+):", block)
        if case:
            expected = syntax.pop(case[1], None)
            if (expected is None or "FROM gql.request(" not in block or
                    f"IF actual IS DISTINCT FROM '{expected}' THEN" not in block):
                raise SystemExit(f"Inconsistent syntax fixture {case[1]}")
            continue
        case = re.search(r"Lean/SQL mismatch for exact AVG ([^:]+):", block)
        if case:
            query, expected = averages.pop(case[1], (None, None))
            if (query is None or f"SELECT {query} INTO actual;" not in " ".join(block.split()) or
                    f"IF actual IS DISTINCT FROM {expected} THEN" not in block):
                raise SystemExit(f"Inconsistent exact AVG fixture {case[1]}")
            continue
        case = re.search(r"Lean/SQL mismatch for arithmetic ([^:]+):", block)
        if case:
            expected = arithmetic.pop(case[1], None)
            if (expected is None or f"MATCH (p:Z) RETURN {case[1]} AS v" not in block or
                    f"IF actual IS DISTINCT FROM '{expected}' THEN" not in block):
                raise SystemExit(f"Inconsistent arithmetic fixture {case[1]}")
            continue
        key = re.search(r"wire float (24|53) (\d+) (-?1):", block)
        if not key:
            continue
        precision, index, sign = map(int, key.groups())
        pending.remove((precision, index, sign))
        token = re.search(r"gql.pack_property_scalar\('(-?\d+e-\d+)'", block)[1]
        actual = block.split("IF actual IS DISTINCT FROM ")[1].split(" THEN")[0]
        if sign * Fraction(token) < 0 or actual != expected_result(token, precision):
            raise SystemExit(f"Inconsistent float fixture {precision} {index} {sign}")
    if clocks:
        raise SystemExit(f"Missing {len(clocks)} clock fixtures")
    if exact:
        raise SystemExit(f"Missing {len(exact)} exact assignment fixtures")
    if scope:
        raise SystemExit(f"Missing execution fixtures {sorted(scope)}")
    if pending:
        raise SystemExit(f"Missing float fixtures {sorted(pending)}")
    if lexical:
        raise SystemExit(f"Missing SQL fixtures {sorted(lexical)}")
    if syntax:
        raise SystemExit(f"Missing syntax fixtures {sorted(syntax)}")
    if averages:
        raise SystemExit(f"Missing {len(averages)} exact AVG fixtures")
    if arithmetic:
        raise SystemExit(f"Missing arithmetic fixtures {sorted(arithmetic)}")
    print("Checked 5142 SQL blocks, 5157 comparisons, 24 execution, 29 syntax, 150 lexical, 219 quoted, 15 table, 226 sorting, 120 frame, 121 exact operations, 183 identity, 110 working, 80 linear, 74 joins, 57 model, 138 union, 234 octet, 76 mantissa, 110 choice, 165 terminal, 178 site, 59 agent, 56 private, 66 bag, 58 transfer, 84 closed, 76 inline, 86 correlated, 242 candidate, 26 integer payload, 142 exact assignments, 72 clock conversions, 1323 exact AVG, 24 arithmetic and 104 floating-point expectations.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sql", type=Path)
    parser.add_argument("--log", type=Path, help="psql stderr from the corresponding SQL run")
    args = parser.parse_args()
    check(args.sql.read_text(encoding="utf-8"))
    if args.log:
        check_log(args.log.read_text(encoding="utf-8"))
