#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the size and floating-point expectations of generated Lean tests."""

from fractions import Fraction
from pathlib import Path
import re
from struct import pack, unpack
import sys


def expected_result(token, precision):
    """Independently apply the range checks and host IEEE conversions."""
    magnitude = abs(Fraction(token))
    if magnitude and not Fraction(1, 2**1074) <= magnitude <= (2**53 - 1) * 2**971:
        return "'22003'"
    value = float(token)
    if precision == 53:
        bits = [pack(">d", value)]
    else:
        if abs(value) > (2**24 - 1) * 2**104 or 0 < abs(value) <= 2.0**-150:
            return "'22003'"
        single = pack(">f", value)
        bits = [single, pack(">d", unpack(">f", single)[0])]
    fields = ",".join(f"'{b.hex()}'" for b in bits)
    return f"jsonb_build_array(ARRAY[8],{fields})::text"


def check(sql):
    if len(re.findall(r"^DO \$", sql, re.M)) != 711 or sql.count("Lean/SQL mismatch for") != 726:
        raise SystemExit("Review the generated SQL inventory")
    pending = {(p, i, sign) for p in (24, 53) for i in range(26) for sign in (-1, 1)}
    for block in re.findall(r"DO \$conversion\$(.*?)END \$conversion\$;", sql, re.S):
        key = re.search(r"wire float (24|53) (\d+) (-?1):", block)
        if not key:
            continue
        precision, index, sign = map(int, key.groups())
        pending.remove((precision, index, sign))
        token = re.search(r"gql.pack_property_scalar\('(-?\d+e-\d+)'", block)[1]
        actual = block.split("IF actual IS DISTINCT FROM ")[1].split(" THEN")[0]
        if sign * Fraction(token) < 0 or actual != expected_result(token, precision):
            raise SystemExit(f"Inconsistent float fixture {precision} {index} {sign}")
    if pending:
        raise SystemExit(f"Missing float fixtures {sorted(pending)}")
    print("Checked 711 SQL blocks, 726 comparisons and 104 floating-point expectations.")


if __name__ == "__main__":
    check(Path(sys.argv[1]).read_text(encoding="utf-8"))
