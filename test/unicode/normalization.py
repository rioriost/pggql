#!/usr/bin/env python3
# SPDX-License-Identifier: MIT

"""Check Unicode 16.0 and 17.0 normalization, full case mapping, and lexical profiles."""

from collections.abc import Iterator
import hashlib
import io
from pathlib import Path
import subprocess
import sys


NORMALIZATION_HASH = "d811971453e7075e1ad56fb1b301eece5aa80757b81f6156e74a1bfb3ae5ceb1"
UNICODE_DATA_HASH = "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f"
DERIVED_PROPERTIES_HASH = "39d35161f2954497f69e08bdb9e701493f476a3d30222de20028feda36c1dabd"
SPECIAL_CASING_HASH = "8d5de354eef79f2395a54c9c7dcebbaf3d30fc962d0f85611ea97aa973a0c451"
PROFILES = {
    NORMALIZATION_HASH: ("16.0", UNICODE_DATA_HASH, DERIVED_PROPERTIES_HASH, SPECIAL_CASING_HASH),
    "5019ffd530751a741900c849c0e010332f142a3612234639bd200b82138a87db": (
        "17.0",
        "2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c",
        "24c7fed1195c482faaefd5c1e7eb821c5ee1fb6de07ecdbaa64b56a99da22c08",
        "efc25faf19de21b92c1194c111c932e03d2a5eaf18194e33f1156e96de4c9588",
    ),
}
CODE_POINT_LIMIT = 0x110000

SETUP = r"""
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
DO $$
BEGIN
    IF getdatabaseencoding() <> 'UTF8' OR unicode_version() <> '@UCD@' THEN
        RAISE EXCEPTION 'expected a UTF-8 database with Unicode @UCD@ tables';
    END IF;
END $$;

CREATE TEMP TABLE corpus (line integer, part integer, c1 text, c2 text, c3 text, c4 text, c5 text);
COPY corpus FROM STDIN;
"""

RANGES = r"""
CREATE TEMP TABLE assigned_ranges (first integer, last integer);
COPY assigned_ranges FROM STDIN;
"""

CHECK = r"""
CREATE TEMP TABLE samples AS
SELECT row_number() OVER (ORDER BY line, col)::integer AS case_id, line, col,
       decode(input, 'hex') AS input,
       decode(CASE WHEN col <= 3 THEN c2 ELSE c4 END, 'hex') AS nfc,
       decode(CASE WHEN col <= 3 THEN c3 ELSE c5 END, 'hex') AS nfd,
       decode(c4, 'hex') AS nfkc, decode(c5, 'hex') AS nfkd
FROM corpus
CROSS JOIN LATERAL unnest(ARRAY[c1, c2, c3, c4, c5]) WITH ORDINALITY AS s(input, col);

SELECT gql.request('CREATE GRAPH normalization_probe ANY');
ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'normalization_probe';
SELECT gql.request('SESSION CLOSE');
BEGIN;
WITH ids AS (
    INSERT INTO normalization_probe._ids (kind) SELECT 'n' FROM samples RETURNING id
), numbered AS (
    SELECT id, row_number() OVER (ORDER BY id) AS case_id FROM ids
)
INSERT INTO normalization_probe.nodes (id, properties)
SELECT id, gql.pack_property_map(ARRAY['case_id', 'source_text'],
           ARRAY[gql.pack_property_scalar(samples.case_id),
                 gql.pack_property_scalar(input || '\x00'::bytea || input)])
FROM samples JOIN numbered USING (case_id);
COMMIT;

CREATE TEMP TABLE normalized AS
SELECT (gql.unpack_property_scalar(case_id)).whole AS case_id,
       (gql.unpack_property_scalar(normal_c)).utf8 AS normal_c,
       (gql.unpack_property_scalar(normal_d)).utf8 AS normal_d,
       (gql.unpack_property_scalar(normal_kc)).utf8 AS normal_kc,
       (gql.unpack_property_scalar(normal_kd)).utf8 AS normal_kd,
       yes_c, yes_d, yes_kc, yes_kd
FROM gql.request('MATCH (n) RETURN n.case_id AS case_id,
    NORMALIZE(n.source_text, NFC) AS normal_c, NORMALIZE(n.source_text, NFD) AS normal_d,
    NORMALIZE(n.source_text, NFKC) AS normal_kc, NORMALIZE(n.source_text, NFKD) AS normal_kd,
    n.source_text IS NFC NORMALIZED AS yes_c, n.source_text IS NFD NORMALIZED AS yes_d,
    n.source_text IS NFKC NORMALIZED AS yes_kc, n.source_text IS NFKD NORMALIZED AS yes_kd',
    p_max_rows => (SELECT count(*)::int FROM samples))
AS t(case_id gql.property_scalar,
     normal_c gql.property_scalar, normal_d gql.property_scalar,
     normal_kc gql.property_scalar, normal_kd gql.property_scalar,
     yes_c boolean, yes_d boolean, yes_kc boolean, yes_kd boolean);

DO $$
DECLARE bad record;
BEGIN
    IF (SELECT count(*) FROM normalized) <> (SELECT count(*) FROM samples) THEN
        RAISE EXCEPTION 'GQL returned the wrong number of normalization samples';
    END IF;
    SELECT line, col, form, encode(input, 'hex') AS input INTO bad
    FROM samples FULL JOIN normalized USING (case_id)
    CROSS JOIN LATERAL (VALUES
        ('NFC', nfc, normal_c, yes_c),
        ('NFD', nfd, normal_d, yes_d),
        ('NFKC', nfkc, normal_kc, yes_kc),
        ('NFKD', nfkd, normal_kd, yes_kd)
    ) AS results(form, expected, framed, predicate)
    WHERE line IS NULL
       OR convert_to(gql._string_normalize(convert_from(input, 'UTF8'), form, true), 'UTF8')
          IS DISTINCT FROM expected
       OR framed IS DISTINCT FROM (expected || '\x00'::bytea || expected)
       OR predicate IS DISTINCT FROM (input = expected)
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'normalization mismatch at corpus line %, column %, form %, input %',
            bad.line, bad.col, bad.form, bad.input;
    END IF;
END $$;
SELECT format('Unicode @UCD@ normalization: %s corpus rows; %s comparisons per path',
              (SELECT count(*) FROM corpus), (SELECT count(*) * 4 FROM samples));

CREATE TEMP TABLE invariants AS
WITH assigned AS (
    SELECT cp, CASE WHEN cp = 0 THEN '\x00'::bytea ELSE convert_to(chr(cp), 'UTF8') END AS input
    FROM assigned_ranges, LATERAL generate_series(first, last) AS code(cp)
)
SELECT cp, input, gql.pack_property_scalar(input) AS framed FROM assigned
WHERE input NOT IN (SELECT decode(c1, 'hex') FROM corpus WHERE part = 1);

DO $$
DECLARE bad record;
BEGIN
    SELECT cp, form INTO bad
    FROM invariants CROSS JOIN (VALUES ('NFC'), ('NFD'), ('NFKC'), ('NFKD')) AS forms(form)
    WHERE CASE WHEN cp <> 0 THEN
           convert_to(gql._string_normalize(convert_from(input, 'UTF8'), form, true), 'UTF8')
               IS DISTINCT FROM input ELSE false END
       OR (gql.unpack_property_scalar(gql._property_string_normalize(framed, form, true))).utf8
           IS DISTINCT FROM input
       OR gql._property_string_normalized(framed, form, true) IS DISTINCT FROM true
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'normalization changed unlisted assigned scalar U+% in %',
            upper(to_hex(bad.cp)), bad.form;
    END IF;
END $$;
SELECT format('Unicode @UCD@ identity: %s assigned scalars outside Part 1, all four forms',
              count(*)) FROM invariants;
"""

CASE_MAPPINGS = r"""
CREATE TEMP TABLE case_mappings (cp integer, upper_hex text, lower_hex text);
COPY case_mappings FROM STDIN;
"""

CHECK_CASE_MAPPINGS = r"""
DO $$
DECLARE bad record;
BEGIN
    WITH inputs AS (
        SELECT cp, chr(cp) AS input, to_upper, convert_from(decode(mapping, 'hex'), 'UTF8') AS mapped
        FROM case_mappings
        CROSS JOIN LATERAL (VALUES (upper_hex, true), (lower_hex, false)) AS direction(mapping, to_upper)
    ), outputs AS (
        SELECT cp, input, to_upper,
               convert_to(CASE WHEN input IS NFC NORMALIZED THEN normalize(mapped, NFC)
                               ELSE mapped END, 'UTF8') AS expected
        FROM inputs
    )
    SELECT cp, to_upper INTO bad FROM outputs
    WHERE convert_to(gql._string_case(input, to_upper, true), 'UTF8') IS DISTINCT FROM expected
       OR (gql.unpack_property_scalar(gql._property_string_case(
               gql.pack_property_scalar(convert_to(input, 'UTF8') || '\x00'::bytea ||
                                        convert_to(input, 'UTF8')), to_upper, true))).utf8
           IS DISTINCT FROM (expected || '\x00'::bytea || expected)
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION '% case mapping mismatch for U+%',
            CASE WHEN bad.to_upper THEN 'upper' ELSE 'lower' END, upper(to_hex(bad.cp));
    END IF;
    IF NOT EXISTS (
        SELECT FROM gql.request($gql$RETURN LOWER('\u039F\u03A3') AS folded$gql$) AS t(folded text)
        WHERE convert_to(folded, 'UTF8') = decode('cebfcf83', 'hex')
    ) THEN
        RAISE EXCEPTION 'GQL lowercasing must not apply the contextual final sigma rule';
    END IF;
END $$;
SELECT format('Unicode @UCD@ full case mapping: %s points, %s comparisons per path',
              count(*), count(*) * 2) FROM case_mappings;
"""

DECIMAL_DIGITS = r"""
CREATE TEMP TABLE decimal_digits (cp integer, digit integer);
COPY decimal_digits FROM STDIN;
"""

CHECK_DECIMAL_DIGITS = r"""
DO $$
DECLARE witness record;
BEGIN
    FOR witness IN SELECT cp, digit, chr(cp) AS spelling FROM decimal_digits LOOP
        IF (SELECT integer_value = to_jsonb(witness.digit)
                   AND fraction_value::text = '0.' || witness.digit
                   AND mantissa_value = witness.digit * 10
                   AND exponent_value = power(10::double precision, witness.digit)
            FROM gql.request(format('RETURN %1$s AS i, .%1$s AS f, %1$se1 AS m, 1e%1$s AS e', witness.spelling))
                AS t(integer_value jsonb, fraction_value jsonb, mantissa_value double precision,
                     exponent_value double precision)) IS DISTINCT FROM true THEN
            RAISE EXCEPTION 'wrong decimal numeric value for U+%', upper(to_hex(witness.cp));
        END IF;
    END LOOP;
END $$;
SELECT format('Unicode @UCD@ decimal digits: %s code points in four numeric positions', count(*))
FROM decimal_digits;
"""

XID_CASES = r"""
CREATE TEMP TABLE xid_cases (cp integer, at_start boolean, expected boolean);
COPY xid_cases FROM STDIN;
"""

CHECK_XID = r"""
DO $$
DECLARE
    witness record;
    alias_name text;
    accepted boolean;
BEGIN
    FOR witness IN SELECT * FROM xid_cases ORDER BY cp, at_start LOOP
        -- A leading separator must not expose a valid alias on its own.
        alias_name := CASE WHEN witness.at_start THEN chr(witness.cp) || 'MATCH'
                           ELSE 'x' || chr(witness.cp) || 'z' END;
        BEGIN
            PERFORM FROM gql.request('RETURN TRUE AS ' || alias_name) AS t(value boolean)
            WHERE value IS TRUE;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'expected a true result for U+%', upper(to_hex(witness.cp));
            END IF;
            accepted := true;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            accepted := false;
        WHEN feature_not_supported THEN
            -- The lexer reserves @ for optional raw quoted sequences.
            IF witness.cp <> ascii('@') THEN
                RAISE;
            END IF;
            accepted := false;
        END;
        IF accepted <> witness.expected THEN
            RAISE EXCEPTION 'XID U+% in % position: expected acceptance %, got %',
                upper(to_hex(witness.cp)),
                CASE WHEN witness.at_start THEN 'leading' ELSE 'continuation' END,
                witness.expected, accepted;
        END IF;
    END LOOP;
END $$;
SELECT format('Unicode @UCD@ XID: %s lexer cases', count(*)) FROM xid_cases;
"""


def read_ucd(directory: Path, filename: str, expected_hash: str) -> str:
    source = (directory / filename).read_bytes()
    if hashlib.sha256(source).hexdigest() != expected_hash:
        raise SystemExit(f"unexpected Unicode data or version mismatch for {filename}")
    return source.decode("utf-8")


def unicode_ranges(unicode_data: str) -> Iterator[tuple[int, int, str]]:
    for line in unicode_data.splitlines():
        code, name, category, *_ = line.split(";")
        cp = int(code, 16)
        if name.endswith(", First>"):
            first = cp
            continue
        if not name.endswith(", Last>"):
            first = cp
        yield first, cp, category


def case_mappings(unicode_data: str, special_casing: str) -> Iterator[tuple[int, str, str]]:
    def decode_mapping(points: str) -> str:
        return "".join(chr(int(cp, 16)) for cp in points.split())

    mappings = {}
    for line in unicode_data.splitlines():
        fields = line.split(";")
        upper, lower = fields[12:14]
        if upper or lower:
            cp = int(fields[0], 16)
            mappings[cp] = (decode_mapping(upper or fields[0]),
                            decode_mapping(lower or fields[0]))
    for line in special_casing.splitlines():
        data = line.partition("#")[0].strip()
        if data:
            code, lower, _, upper, condition, *_ = data.split(";")
            if not condition.strip():
                mappings[int(code, 16)] = (decode_mapping(upper), decode_mapping(lower))
    for cp, (upper, lower) in sorted(mappings.items()):
        if upper != chr(cp) or lower != chr(cp):
            yield cp, upper.encode("utf-8").hex(), lower.encode("utf-8").hex()


def xid_cases(properties: str, unicode_data: str, exhaustive: bool = False) -> Iterator[tuple[int, bool, int]]:
    profiles = {name: bytearray(CODE_POINT_LIMIT) for name in ("XID_Start", "XID_Continue")}
    boundaries = {ord("_") - 1, ord("_"), ord("_") + 1}
    for line in properties.splitlines():
        fields = line.partition("#")[0].split(";")
        if len(fields) != 2 or fields[1].strip() not in profiles:
            continue
        bounds = fields[0].strip().split("..")
        first, last = int(bounds[0], 16), int(bounds[-1], 16)
        profiles[fields[1].strip()][first:last + 1] = b"\x01" * (last - first + 1)
        boundaries.update((first - 1, first, last, last + 1))

    profiles["XID_Start"][ord("_")] = 1
    for first, last, category in unicode_ranges(unicode_data):
        if category in {"Cc", "Cf", "Cn", "Cs", "Zl", "Zp", "Zs"}:
            for profile in profiles.values():
                profile[first:last + 1] = bytes(last - first + 1)

    # PostgreSQL text cannot carry U+0000 or surrogate code points.
    # Check every other scalar in both positions through the real lexer.
    points = range(1, CODE_POINT_LIMIT) if exhaustive else sorted(boundaries)
    for cp in points:
        if 0 < cp < CODE_POINT_LIMIT and not 0xD800 <= cp <= 0xDFFF:
            yield cp, True, profiles["XID_Start"][cp]
            yield cp, False, profiles["XID_Continue"][cp]


def run_probe(command: list[str], sql: str, completion: str) -> None:
    result = subprocess.run(command, input=sql, text=True, stdout=subprocess.PIPE)
    print(result.stdout, end="")
    if result.returncode:
        raise SystemExit(result.returncode)
    if completion not in result.stdout.splitlines():
        raise SystemExit(f"probe returned without its completion result: {completion}")


def main() -> None:
    exhaustive = sys.argv[1:2] == ["--all-xid"]
    args = sys.argv[2:] if exhaustive else sys.argv[1:]
    if len(args) < 2:
        raise SystemExit(f"usage: {sys.argv[0]} [--all-xid] UCD_DIRECTORY PSQL_COMMAND [ARG ...]")
    directory = Path(args[0])
    data = (directory / "NormalizationTest.txt").read_bytes()
    profile = PROFILES.get(hashlib.sha256(data).hexdigest())
    if not profile:
        raise SystemExit("expected the original Unicode 16.0 or 17.0 NormalizationTest.txt")
    version, unicode_hash, derived_hash, casing_hash = profile
    corpus = data.decode("utf-8")
    unicode_data = read_ucd(directory, "UnicodeData.txt", unicode_hash)
    derived_properties = read_ucd(directory, "DerivedCoreProperties.txt", derived_hash)
    special_casing = read_ucd(directory, "SpecialCasing.txt", casing_hash)

    sql = io.StringIO()
    sql.write(SETUP)
    part = 0
    for line_no, line in enumerate(corpus.splitlines(), 1):
        data = line.partition("#")[0].strip()
        if data.startswith("@Part"):
            part = int(data.removeprefix("@Part"))
            continue
        if not data:
            continue
        fields = data.rstrip(";").split(";")
        columns = ["".join(chr(int(cp, 16)) for cp in field.split()).encode("utf-8").hex()
                   for field in fields]
        sql.write("\t".join([str(line_no), str(part), *columns]) + "\n")
    sql.write("\\.\n")
    sql.write(RANGES)
    for first, last, category in unicode_ranges(unicode_data):
        if category != "Cs":
            sql.write(f"{first}\t{last}\n")
    sql.write("\\.\n")
    sql.write(CHECK)

    sql.write(CASE_MAPPINGS)
    for cp, upper, lower in case_mappings(unicode_data, special_casing):
        sql.write(f"{cp}\t{upper}\t{lower}\n")
    sql.write("\\.\n")
    sql.write(CHECK_CASE_MAPPINGS)

    sql.write(DECIMAL_DIGITS)
    for line in unicode_data.splitlines():
        cp, _, category, _, _, _, decimal, *_ = line.split(";")
        if category == "Nd":
            sql.write(f"{int(cp, 16)}\t{decimal}\n")
    sql.write("\\.\n")
    sql.write(CHECK_DECIMAL_DIGITS)

    sql.write(XID_CASES)
    cases = xid_cases(derived_properties, unicode_data, exhaustive)
    count = 0
    for cp, leading, expected in cases:
        count += 1
        sql.write(f"{cp}\t{int(leading)}\t{expected}\n")
    sql.write("\\.\n")
    sql.write(CHECK_XID)
    run_probe(args[1:], sql.getvalue().replace("@UCD@", version), f"Unicode {version} XID: {count} lexer cases")


if __name__ == "__main__":
    main()
