#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compare C descriptor compaction, rank updates, placement and cycle witnesses against Lean."""

import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent

PROBE = r'''
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

typedef int GqlValueType;

typedef struct List
{
    GqlValueType *ids[4];
} List;

static int observed;
static int remaining;
static int matrix;
static bool in_order;

static GqlValueType *list_nth(const List *types, int i)
{
    if (i < 0 || i >= 4)
        abort();
    return types->ids[i];
}

static int gql_type_precedence(const int *later_id, const int *earlier_id)
{
    int later = *later_id;
    int earlier = *earlier_id;
    int index = later * (later - 1) / 2 + earlier;
    int comparison;

    if (earlier >= later)
        abort();
    if (in_order)
    {
        if (observed++ != index)
            abort();
        comparison = remaining % 3;
        remaining /= 3;
    }
    else
    {
        int values = matrix;

        for (int i = 0; i < index; i++)
            values /= 3;
        comparison = values % 3;
    }
    return comparison == 0 ? INT_MIN : comparison == 1 ? 0 : INT_MAX;
}

#define NIL NULL
static int slots;
static const int *trace_rank;

static void
show_prefix(void)
{
    if (observed != slots * (slots - 1) / 2 || slots > 4)
        abort();
    for (int slot = 0; slot < 4; slot++)
        printf("%d", slot < slots ? trace_rank[slot] : 0);
}

static List *lappend(List *list, void *value)
{
    static List output;

    if (value != NULL || list != (slots == 0 ? NULL : &output))
        abort();
    slots++;
    show_prefix();
    return &output;
}

#define CHECK_FOR_INTERRUPTS() ((void) 0)

#include "pair_ranks.h"

typedef struct ListCell { const int *id; } ListCell;
#define lfirst(slot) ((slot)->id)
#include "rank_placement.h"

static int
canonical_order(const ListCell *a, const ListCell *b)
{
    return *lfirst(a) - *lfirst(b);
}

static bool
needs_pair_order(const GqlValueType *type)
{
    return *type % 2 != 0;
}

#include "rank_compaction.h"
#include "union_votes.h"

static void
check_union_vote_scans(void)
{
    const int votes[] = {INT_MIN, -1, 0, 1, INT_MAX};
    int combinations = 1;

    for (int width = 0; width <= 4; width++)
    {
        for (int mask = 0; mask < combinations; mask++)
        {
            for (int start = 0; start < 5; start++)
            {
                int current = votes[start];
                int code = mask;
                bool resolved = true;

                for (int i = 0; i < width; i++)
                {
                    if (!gql_union_vote(&current, votes[code % 5]))
                    {
                        resolved = false;
                        break;
                    }
                    code /= 5;
                }
                if (!resolved)
                    putchar('0');
                else
                {
                    int index = 0;

                    while (index < 5 && votes[index] != current)
                        index++;
                    if (index == 5)
                        abort();
                    putchar('1' + index);
                }
                putchar('\n');
            }
        }
        combinations *= 5;
    }
}


static void
check_compaction(void)
{
    for (int width = 0; width <= 5; width++)
    {
        for (int mask = 0; mask < 1 << (2 * width); mask++)
        {
            GqlValueType keys[5];
            int radix = mask;

            for (int i = 0; i < width; i++)
            {
                keys[i] = radix % 4;
                radix /= 4;
            }
            for (int initially = 0; initially <= 1; initially++)
            {
                ListCell cells[5];
                bool pairs = initially != 0;

                for (int i = 0; i < width; i++)
                    cells[i].id = &keys[i];
                int kept = gql_compact_rank_candidates(cells, width, &pairs);

                printf("%d%d", kept, pairs);
                for (int i = 0; i < width; i++)
                    printf("%td", cells[i].id - keys);
                putchar('\n');
            }
        }
    }
}


int main(void)
{
    GqlValueType ids[] = {0, 1, 2, 3};
    const List types = {{&ids[0], &ids[1], &ids[2], &ids[3]}};
    check_union_vote_scans();
    check_compaction();
    for (int mask = 0; mask < 729; mask++)
    {
        int rank[4] = {-11, -7, -3, -1};
        List *ordered = NIL;
        observed = 0;
        remaining = matrix = mask;
        in_order = true;
        slots = 0;
        trace_rank = rank;
        show_prefix();
        gql_build_pair_ranks(&types, rank, 4, &ordered);
        if (observed != 6 || slots != 4)
            abort();
        for (int slot = 0; slot < 4; slot++)
            printf("%d", rank[slot]);
        for (int slot = 0; slot < 4; slot++)
            printf("%d", gql_first_rank_member(rank, slot));
        ListCell placed[4] = {0};
        printf("%d", gql_place_ranked_types(&types, rank, placed, 4));
        for (int slot = 0; slot < 4; slot++)
            printf("%d", placed[slot].id ? *placed[slot].id + 1 : 0);
        in_order = false;
        for (int a = 0; a < 4; a++)
            for (int b = 0; b < 4; b++)
                printf("%d%d", gql_rank_precedes(&types, a, b),
                       gql_rank_cycle_member(&types, 4, a, b) + 1);
        putchar('\n');
    }
}
'''

ORACLE = '''
import PggqlFormal
open PggqlFormal

private def comparison (mask later earlier : Nat) : Int :=
  let digit := mask / 3 ^ (later * (later - 1) / 2 + earlier) % 3
  if digit = 0 then -1 else if digit = 1 then 0 else 1

private def negative (mask later earlier : Nat) : Bool :=
  decide (comparison mask later earlier < 0)

private def ids := [0,1,2,3]

private def witnessRow (mask : Nat) : String :=
  let before := pairOrientation (negative mask) ids
  String.join (ids.flatMap fun a => ids.map fun b =>
    (if before a b then "1" else "0") ++
    toString (((ids.find? fun c => before b c && before c a).map (· + 1)).getD 0))

private def prefixRow (mask : Nat) : String :=
  String.join ((List.range 5).flatMap fun seen =>
    ids.map fun slot => toString (accumulatePairPrefix (comparison mask) seen slot))

private def placementRow (ranks : List Nat) : String :=
  let stop := (ids.find? fun i => (ranks.take i).contains ranks[i]!).getD 4
  let prefixRanks := ranks.take stop
  toString stop ++ String.join (ids.map fun slot =>
    let origin := prefixRanks.idxOf slot
    toString (if origin < stop then origin + 1 else 0))

private def votes : List Int := [-2147483648, -1, 0, 1, 2147483647]

private def unionScanLine (width mask start : Nat) : String :=
  let samples := (List.range width).map fun i => votes[mask / 5 ^ i % 5]!
  toString (match scanUnionVotes votes[start]! samples with
    | none => 0
    | some sign => votes.idxOf sign + 1) ++ "\\n"

private def unionScanLines : String :=
  String.join ((List.range 5).flatMap fun width =>
    (List.range (5 ^ width)).flatMap fun mask =>
      (List.range 5).map (unionScanLine width mask))

private def compactionLine (width mask : Nat) (initially : Bool) : String :=
  let entries := (List.range width).map fun i => (mask / 4 ^ i % 4, i)
  let (kept, gap) := match entries with
    | [] => ([], [])
    | first :: rest => finishRankBuffer Prod.fst first [first] [] rest
  let pairs := initially || kept.any (fun item => item.1 % 2 != 0)
  toString kept.length ++ (if pairs then "1" else "0") ++ String.join ((kept ++ gap).map fun item =>
    toString item.2) ++ "\\n"

private def compactionLines : String :=
  String.join ((List.range 6).flatMap fun width =>
    (List.range (4 ^ width)).flatMap fun mask =>
      [compactionLine width mask false, compactionLine width mask true])

private def rankLines : String := String.join ((List.range 729).map fun mask =>
  let ranks := ids.map (fun slot => pairRank (negative mask) slot ids)
  prefixRow mask ++ String.join (ranks.map toString) ++ String.join
    (ranks.map fun r => toString ((ranks.idxOf r))) ++ placementRow ranks ++ witnessRow mask ++ "\\n")
'''


def main():
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        source = work / "rank.c"
        executable = work / "rank"
        source.write_text(PROBE)
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-Wall", "-Wextra",
                        "-Werror", "-I", str(HERE.parent / "src/query"), str(source), "-o", str(executable)],
                       check=True)
        output = subprocess.check_output([str(executable)], text=True).splitlines(keepends=True)
    vote_scans = "".join(output[:3905])
    compact = "".join(output[3905:6635])
    ranks = "".join(output[6635:])
    if not re.fullmatch(r"(?:[0-5]\n){3905}", vote_scans):
        raise ValueError("invalid union direction observations")
    if not re.fullmatch(r"(?:[0-5][01][0-4]{0,5}\n){2730}", compact):
        raise ValueError("invalid descriptor compaction observations")
    if not re.fullmatch(r"(?:[0-3]{28}[0-4]{5}(?:[01][0-4]){16}\n){729}", ranks):
        raise ValueError("invalid pair rank observations")
    vote_expected = vote_scans.replace("\n", "\\n")
    compact_expected = compact.replace("\n", "\\n")
    rank_expected = ranks.replace("\n", "\\n")
    subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", "--stdin"], cwd=HERE,
                   input=ORACLE + f'\n#guard unionScanLines == "{vote_expected}"\n'
                   f'#guard compactionLines == "{compact_expected}"\n'
                   f'#guard rankLines == "{rank_expected}"\n', text=True, check=True)
    print("Lean matched 3,905 union sign scans, 2,730 complete in-place descriptor scans, 3,645 pair rank prefixes, 729 final rank vectors, "
          "11,664 cycle searches, 2,916 first-rank lookups and 729 result placements from C.")


if __name__ == "__main__":
    main()
