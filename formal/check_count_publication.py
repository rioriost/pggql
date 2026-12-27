#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Run the native COUNT reduction and publication statements on supplied terms."""

import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent

PROBE = r'''
#include <inttypes.h>
#include <setjmp.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "count_domain.h"

typedef __int128 int128;
typedef int64_t int64;
typedef struct { bool request_semantics; } GqlQueryPlan;
typedef struct { int max_rows; bool request_semantics; } GqlResultPage;
typedef struct { GqlResultPage page; } GqlQueryOutput;

#define PG_INT64_MAX INT64_MAX
#define ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE "22003"
#define ERRCODE_PROGRAM_LIMIT_EXCEEDED "54000"
#define errcode(code) code
#define errmsg(...) 0
#define errhint(...) 0
#define ereport(level, args) raise_sqlstate args

static jmp_buf exception;
static const char *failure;
static size_t reached;
static int64 total;
static int limit_details;

static _Noreturn void raise_sqlstate(const char *code, ...)
{
    failure = code;
    longjmp(exception, 1);
}

static int gql_status_detail(const char *code)
{
    return strcmp(code, "22003") == 0;
}

static int gql_request_limit_detail(void)
{
    limit_details++;
    return 0;
}

/* RANGE_ERROR */
/* ROW_BOUND */

static void reduce_and_publish(const uint64_t *terms, size_t length, bool chain, int max_rows,
                               bool request)
{
    GqlQueryPlan state = {.request_semantics = request};
    GqlQueryPlan *plan = &state;
    GqlQueryOutput result = {.page = {.max_rows = max_rows, .request_semantics = request}};
    GqlQueryOutput *output = &result;
    int128 sum = 0;

    for (size_t id = 0; id < length; id++)
    {
        uint64_t prod = terms[id];

        reached = id;
        if (chain)
        {
            uint64_t cur_w[] = {prod};
            uint64_t last_deg[] = {1};
            size_t id = 0;

            /* CHAIN_ADD */
        }
        else
        {
            /* STAR_ADD */
        }
    }

    /* OUTPUT_VALUE */
}

static void evaluate(const uint64_t *terms, size_t length, bool chain, int max_rows, bool request)
{
    failure = "ok";
    reached = length;
    total = 0;
    limit_details = 0;
    if (setjmp(exception) == 0)
        reduce_and_publish(terms, length, chain, max_rows, request);
    if (limit_details != (request && strcmp(failure, "54000") == 0))
    {
        fprintf(stderr, "unexpected row limit detail count %d for request=%d, status=%s\n",
                limit_details, request, failure);
        exit(EXIT_FAILURE);
    }
}

static void observe(const uint64_t *terms, size_t length, bool chain, int max_rows)
{
    /* Both interfaces must agree on the outcome checked against Lean. */
    evaluate(terms, length, chain, max_rows, false);
    const char *direct = failure;
    size_t direct_index = reached;
    int64 direct_total = total;
    evaluate(terms, length, chain, max_rows, true);
    if (strcmp(failure, direct) != 0 || reached != direct_index || total != direct_total)
    {
        fprintf(stderr, "direct SQL and request COUNT outcomes differ\n");
        exit(EXIT_FAILURE);
    }
    printf("%d", max_rows);
    for (size_t id = 0; id < length; id++)
        printf(" %" PRIu64, terms[id]);
    printf(" : ");
    printf("%s %" PRId64 " %zu\n", failure, total, reached);
}

int main(void)
{
    const uint64_t terms[][4] = {
        {0}, {0, 2, 0}, {7, 11}, {INT64_MAX},
        {INT64_MAX - 1, 1}, {INT64_MAX - 1, 2, 0}, {INT64_MAX, 0, 1, 2},
        {0, GQL_COUNT_EXCESS, 0}, {GQL_COUNT_EXCESS / 2, GQL_COUNT_EXCESS / 2},
        {INT64_MAX, GQL_COUNT_EXCESS, 1},
    };
    const size_t lengths[] = {0, 3, 2, 1, 2, 3, 4, 3, 2, 3};

    for (int chain = 0; chain < 2; chain++)
        for (int max_rows = 0; max_rows < 2; max_rows++)
            for (size_t i = 0; i < sizeof(lengths) / sizeof(lengths[0]); i++)
                observe(terms[i], lengths[i], chain != 0, max_rows);
}
'''


def extract(source, expression):
    hits = re.findall(expression, source, re.S)
    if len(hits) != 1:
        raise ValueError(f"expected one production COUNT fragment for {expression}")
    return hits[0]


def compiled_probe():
    source_dir = HERE.parent / "src/query"
    execute = (source_dir / "execute.c").read_text()
    domain = (source_dir / "execute_domain.h").read_text()
    fragments = {
        "RANGE_ERROR": extract(execute,
            r"static void\nfixed_count_range_error\(const GqlQueryPlan \*plan\)\n\{.*?\n\}"),
        "ROW_BOUND": extract(domain,
            r"static inline void\ncheck_row_bound\(int rows, const GqlResultPage \*page\)\n\{.*?\n\}"),
        "STAR_ADD": extract(execute,
            r"sum \+= prod;\s*if \(sum >=? PG_INT64_MAX\)\s*fixed_count_range_error\(plan\);"),
        "CHAIN_ADD": extract(execute,
            r"sum \+= gql_count_product\(cur_w\[id\], last_deg\[id\]\);"
            r"\s*if \(sum >=? PG_INT64_MAX\)\s*fixed_count_range_error\(plan\);"),
        "OUTPUT_VALUE": extract(execute,
            r"total = \(int64\) sum;\s*check_row_bound\(1, &output->page\);"),
    }
    contents = PROBE
    for marker, fragment in fragments.items():
        contents = contents.replace(f"/* {marker} */", fragment)
    with tempfile.TemporaryDirectory() as directory:
        temp = Path(directory)
        source = temp / "count_publication.c"
        probe = temp / "count_publication"
        source.write_text(contents)
        subprocess.run([
            *shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-Wall", "-Wextra", "-Werror",
            "-I", str(source_dir), str(source), "-o", str(probe),
        ], check=True)
        return subprocess.check_output([str(probe)], text=True).splitlines()


def guards(rows):
    lines = ["import PggqlFormal", "open PggqlFormal"]
    for row in rows:
        match = re.fullmatch(r"([01])((?: \d+)*) : (ok|22003|54000) (\d+) (\d+)", row)
        if match is None:
            raise ValueError("unexpected publication observation: " + row)
        budget, terms, status, total, index = match.groups()
        terms = "[" + ", ".join(terms.split()) + "]"
        reduction = f"reduceFixedContributions 0 {terms}"
        publication = f"publishFixedReduction {budget} {terms}"
        correct = f"| .error n => n == {index}" if status == "22003" else f"| .ok n => n == {total}"
        result = f"| .ok n => n == {total}" if status == "ok" else f'| .error e => e == "{status}"'
        lines.append(f"#guard (match {reduction} with {correct} | _ => false)")
        lines.append(f"#guard (match {publication} with {result} | _ => false)")
    if len(rows) != 40:
        raise ValueError(f"unexpected publication observation count: {len(rows)}")
    return "\n".join(lines) + "\n"


def main():
    with tempfile.TemporaryDirectory() as directory:
        check = Path(directory) / "CountPublicationProbe.lean"
        rows = compiled_probe()
        check.write_text(guards(rows))
        subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", str(check)], cwd=HERE, check=True)
        print(f"{len(rows)} native COUNT reduction and publication cases matched Lean")


if __name__ == "__main__":
    main()
