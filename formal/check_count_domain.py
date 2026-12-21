#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compare both native count helpers with their Lean definitions at integer boundaries."""

import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
PROBE = r'''
#include <inttypes.h>
#include <stdio.h>
#include "count_domain.h"

int main(void)
{
    const uint64_t counts[] = {
        0, 1, 2, INT32_MAX - 1, INT32_MAX, (uint64_t) INT32_MAX + 1,
        UINT32_MAX, GQL_COUNT_EXCESS / 2 - 1, GQL_COUNT_EXCESS / 2,
        INT64_MAX - 1, INT64_MAX, GQL_COUNT_EXCESS
    };
    const uint64_t degrees[] = {
        0, 1, 2, 3, INT32_MAX, (uint64_t) INT32_MAX + 1, UINT32_MAX - 1,
        UINT32_MAX, (uint64_t) UINT32_MAX + 1, INT64_MAX, GQL_COUNT_EXCESS, UINT64_MAX
    };

    for (size_t i = 0; i < sizeof(counts) / sizeof(counts[0]); i++)
    {
        uint64_t x = counts[i];

        for (size_t j = 0; j < sizeof(degrees) / sizeof(degrees[0]); j++)
            printf("fixedCountProduct %" PRIu64 " %" PRIu64 " %" PRIu64 "\n",
                   x, degrees[j], gql_count_product(x, degrees[j]));
        for (size_t j = 0; j < sizeof(counts) / sizeof(counts[0]); j++)
            printf("fixedCountPrefix %" PRIu64 " %" PRIu64 " %" PRIu64 "\n",
                   x, counts[j], gql_count_prefix(x, counts[j]));
    }
}
'''


def main():
    with tempfile.TemporaryDirectory() as directory:
        temp = Path(directory)
        source = temp / "count_probe.c"
        probe = temp / "count_probe"
        guards = temp / "CountProbe.lean"
        source.write_text(PROBE)
        subprocess.run([
            *shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-Wall", "-Wextra", "-Werror",
            "-I", str(HERE.parent / "src/query"), str(source), "-o", str(probe),
        ], check=True)
        rows = subprocess.check_output([str(probe)], text=True).splitlines()
        cases = set()
        checks = ["import PggqlFormal", "open PggqlFormal"]
        for row in rows:
            match = re.fullmatch(r"(fixedCountProduct|fixedCountPrefix) (\d+) (\d+) (\d+)", row)
            if match is None:
                raise ValueError("unexpected native count row: " + row)
            function, x, y, result = match.groups()
            case = (function, x, y)
            if case in cases:
                raise ValueError("duplicate native count row: " + row)
            cases.add(case)
            checks.append(f"#guard {function} {x} {y} == {result}")
        if len(cases) != 288:
            raise ValueError(f"unexpected count observation total: {len(cases)}")
        guards.write_text("\n".join(checks) + "\n")
        subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", str(guards)], cwd=HERE, check=True)
        print(f"{len(cases)} native count observations matched Lean")


if __name__ == "__main__":
    main()
