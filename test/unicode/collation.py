#!/usr/bin/env python3
# SPDX-License-Identifier: MIT

"""Check pggql's UCS_BASIC and CLDR 46/48 root collation profiles."""

import hashlib
import io
from pathlib import Path
import sys

from normalization import PROFILES, read_ucd, run_probe


CLDR_FILE = "CollationTest_CLDR_NON_IGNORABLE.txt"
CLDR_PROFILES = {
    "f1c8db88e40e6500bfe543dc6c7397be08479905aa79187afb760b9d56284849": ("46", "16.0"),
    "a409a9253563c2062cf7df0834b8afe18e4c1d68ee30990ce30fc3723b7a8b43": ("48", "17.0"),
}

SETUP = r"""
CREATE DATABASE gql_uca_host TEMPLATE template0 LOCALE_PROVIDER icu ICU_LOCALE 'und';
\connect gql_uca_host
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
DO $$
DECLARE a gql.property_scalar := gql.pack_property_scalar('\x610062'::bytea);
        b gql.property_scalar := gql.pack_property_scalar('\x610063'::bytea);
BEGIN
    IF getdatabaseencoding() <> 'UTF8' OR icu_unicode_version() <> '@unicode@' THEN
        RAISE EXCEPTION 'expected a UTF-8 database with ICU Unicode @unicode@ tables';
    END IF;
    IF gql.uca_compare(a, b) IS DISTINCT FROM -1 OR gql.uca_compare(b, a) IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'UCA comparison did not compare the suffix following U+0000';
    END IF;
    IF gql.uca_compare(a, NULL) IS NOT NULL THEN
        RAISE EXCEPTION 'UCA comparison did not propagate NULL';
    END IF;
    IF EXISTS (
        SELECT FROM (VALUES
            ('a', 'b'), ('a', U&'\00E4'), ('a', 'A')
        ) AS levels(lo, hi)
        WHERE gql.uca_compare(gql.pack_property_scalar(convert_to(lo, 'UTF8')),
                              gql.pack_property_scalar(convert_to(hi, 'UTF8'))) IS DISTINCT FROM -1
    ) THEN
        RAISE EXCEPTION 'expected primary, secondary, and tertiary differences at tertiary strength';
    END IF;
    BEGIN
        PERFORM gql.uca_compare(a, gql.pack_property_scalar(1));
        RAISE EXCEPTION 'UCA comparison accepted a non-string value';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    IF (SELECT different AND gql.uca_compare(composed, decomposed) = 0
        FROM gql.request($gql$
            RETURN '\u00E9\u0000z' AS composed, 'e\u0301\u0000z' AS decomposed,
                   '\u00E9' <> 'e\u0301' AS different
        $gql$) AS r(composed gql.property_scalar, decomposed gql.property_scalar,
                    different boolean)) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'expected distinct UCS_BASIC strings and equal UCA strings';
    END IF;
END $$;
SELECT format('Server Unicode %s, ICU Unicode %s, synchronized: %s',
              unicode_version(), icu_unicode_version(), unicode_version() = icu_unicode_version());
"""

CHECK_UCS_BASIC = r"""
DO $$
DECLARE
    statement text;
    expected bytea[];
    actual bytea[];
    hit boolean;
BEGIN
    IF NOT ('a'::text < 'Z'::text) THEN
        RAISE EXCEPTION 'this test requires an ICU host order different from code-point order';
    END IF;
    PERFORM gql.request('CREATE GRAPH probe ANY');
    EXECUTE format('ALTER ROLE %I IN DATABASE gql_uca_host SET pg_gql.home_graph TO probe', session_user);
    PERFORM gql.request('SESSION CLOSE');
    INSERT INTO probe._ids(id, kind) VALUES ('1', 'n'), ('2', 'n'), ('3', 'n'), ('4', 'n'), ('5', 'n');
    INSERT INTO probe.nodes(id, labels, properties)
    SELECT id::gql.graphid, ARRAY[label], gql.pack_property_map(ARRAY['s'], ARRAY[gql.pack_property_scalar(val)])
    FROM (VALUES
        ('1', 'Ordered', '\x61'::bytea), ('2', 'Ordered', '\x5a'::bytea),
        ('3', 'Canonical', '\xc3a9'::bytea), ('4', 'Canonical', '\x65cc81'::bytea),
        ('5', 'Padded', '\x6120'::bytea)
    ) AS nodes(id, label, val);
    FOR statement, expected IN SELECT * FROM (VALUES
        ('MATCH (n:Ordered) ORDER BY n.s RETURN n.s AS s', ARRAY['\x5a', '\x61']::bytea[]),
        ('MATCH (n:Ordered) ORDER BY n.s LIMIT 1 MATCH (n) RETURN n.s AS s', ARRAY['\x5a']::bytea[]),
        ('MATCH (n:Ordered) RETURN n.s AS s ORDER BY s', ARRAY['\x5a', '\x61']::bytea[]),
        ('MATCH (n:Ordered) RETURN MIN(n.s) AS s GROUP BY ()', ARRAY['\x5a']::bytea[]),
        ('MATCH (n:Ordered) RETURN MAX(n.s) AS s GROUP BY ()', ARRAY['\x61']::bytea[]),
        ($gql$MATCH (n) RETURN DISTINCT COALESCE(n.s, '') AS s ORDER BY s$gql$,
            ARRAY['\x5a', '\x61', '\x6120', '\x65cc81', '\xc3a9']::bytea[])
    ) AS tests(statement, expected) LOOP
        SELECT ARRAY(SELECT (gql.unpack_property_scalar(s)).utf8
                     FROM gql.request(statement) AS r(s gql.property_scalar)) INTO actual;
        IF actual IS DISTINCT FROM expected THEN
            RAISE EXCEPTION 'GQL code-point order mismatch for %: expected %, got %', statement, expected, actual;
        END IF;
    END LOOP;
    FOREACH statement IN ARRAY ARRAY[
        $gql$RETURN 'Z' < 'a' AND 'a' <> 'a ' AND '\u00e9' <> 'e\u0301' AS hit$gql$,
        $gql$MATCH (n:Ordered) WHERE EXISTS { (n WHERE n.s < 'a') } RETURN n.s = 'Z' AS hit$gql$,
        $gql$MATCH (n:Canonical) WHERE n.s = '\u00e9' RETURN NULLIF(n.s, 'e\u0301') IS NOT NULL AS hit$gql$
    ] LOOP
        SELECT result INTO STRICT hit FROM gql.request(statement) AS r(result boolean);
        IF hit IS DISTINCT FROM true THEN
            RAISE EXCEPTION 'GQL code-point comparison mismatch for %', statement;
        END IF;
    END LOOP;
END $$;
SELECT 'UCS_BASIC vs ICU host: passed';

CREATE TEMP TABLE corpus (line integer, encoded text, weight text);
COPY corpus FROM STDIN;
"""

CHECK_ORDER = r"""
CREATE TEMP TABLE comparisons AS
SELECT line, lag(line) OVER seq AS previous_line,
       framed, lag(framed) OVER seq AS previous_framed,
       CASE WHEN weight = lag(weight) OVER seq THEN 0 ELSE -1 END AS expected,
       gql.uca_compare(lag(framed) OVER seq, framed) AS actual
FROM (
    SELECT line, weight, gql.pack_property_scalar(decode(encoded, 'hex')) AS framed
    FROM corpus
) AS strings
WINDOW seq AS (ORDER BY line);

DO $$
DECLARE bad record;
BEGIN
    SELECT line, previous_line, expected, actual INTO bad
    FROM comparisons
    WHERE previous_line IS NOT NULL AND actual IS DISTINCT FROM expected
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'CLDR root comparison mismatch at lines % and %: expected %, got %',
            bad.previous_line, bad.line, bad.expected, bad.actual;
    END IF;
END $$;
SELECT format('CLDR @cldr@ root: %s adjacent comparisons at tertiary strength', count(*) - 1) FROM corpus;

-- UTS #10 S3.10 and the conformance test procedure use identical strength.
-- Only tertiary ties need the NFD code-point tie-break. UTF-8 byte order
-- preserves scalar order and bytea retains U+0000. The server normalizes,
-- so a mixed-version installation can only report the tertiary checks.
CREATE TEMP TABLE ties AS
SELECT line, previous_line,
       (gql.unpack_property_scalar(gql._property_string_normalize(previous_framed, 'NFD', true))).utf8 AS lo,
       (gql.unpack_property_scalar(gql._property_string_normalize(framed, 'NFD', true))).utf8 AS hi
FROM comparisons
WHERE previous_line IS NOT NULL AND actual = 0 AND unicode_version() = icu_unicode_version();

DO $$
DECLARE bad record;
BEGIN
    SELECT line, previous_line INTO bad FROM ties
    WHERE (lo <= hi) IS DISTINCT FROM true
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'CLDR identical order mismatch at lines % and %', bad.previous_line, bad.line;
    END IF;
END $$;
SELECT format('CLDR @cldr@ identical: %s adjacent comparisons, %s tertiary ties, %s NFD differences',
              (SELECT count(previous_line) FROM comparisons), count(*), count(*) FILTER (WHERE lo < hi))
FROM ties HAVING unicode_version() = icu_unicode_version();

CREATE TEMP TABLE canonical (line integer, source text, nfc text, nfd text, nfkc text, nfkd text);
COPY canonical FROM STDIN;
"""

CHECK_EQUIVALENCE = r"""
DO $$
DECLARE bad record;
BEGIN
    SELECT line, left_hex, right_hex INTO bad FROM canonical
    CROSS JOIN LATERAL (VALUES (source, nfc), (source, nfd), (nfkc, nfkd)) AS pairs(left_hex, right_hex)
    WHERE gql.uca_compare(gql.pack_property_scalar(decode(left_hex, 'hex')),
                          gql.pack_property_scalar(decode(right_hex, 'hex'))) IS DISTINCT FROM 0
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'UCA canonical equivalence mismatch at line %: % and %',
            bad.line, bad.left_hex, bad.right_hex;
    END IF;
END $$;
SELECT format('UCA @unicode@ canonical equivalence: %s comparisons', count(*) * 3) FROM canonical;
"""


def encode_sequence(field: str) -> str:
    return "".join(chr(int(cp, 16)) for cp in field.split()).encode("utf-8").hex()


def main() -> None:
    if len(sys.argv) < 3:
        raise SystemExit(f"usage: {sys.argv[0]} DATA_DIRECTORY PSQL_COMMAND [ARG ...]")
    directory = Path(sys.argv[1])
    source = (directory / CLDR_FILE).read_bytes()
    profile = CLDR_PROFILES.get(hashlib.sha256(source).hexdigest())
    if profile is None:
        raise SystemExit(f"expected the original CLDR 46 or 48 {CLDR_FILE}")
    cldr, unicode_version = profile
    checksum = next(key for key, value in PROFILES.items() if value[0] == unicode_version)
    canonical = read_ucd(directory, "NormalizationTest.txt", checksum)

    sql = io.StringIO()
    sql.write(SETUP.replace("@unicode@", unicode_version))
    sql.write(CHECK_UCS_BASIC)
    for line_no, line in enumerate(source.decode("utf-8").splitlines(), 1):
        sequence = line.partition("#")[0].strip().removesuffix(";")
        if not sequence:
            continue
        try:
            encoded = encode_sequence(sequence)
        except UnicodeEncodeError:
            # The corpus includes isolated surrogates, which are not UTF-8 scalars.
            continue
        weight = " ".join(line.rsplit("[", 1)[1].removesuffix("]").split())
        sql.write(f"{line_no}\t{encoded}\t{weight}\n")
    sql.write("\\.\n")
    sql.write(CHECK_ORDER.replace("@cldr@", cldr))
    canonical_count = 0
    for line_no, line in enumerate(canonical.splitlines(), 1):
        data = line.partition("#")[0].strip()
        if data and not data.startswith("@"):
            columns = [encode_sequence(field) for field in data.rstrip(";").split(";")]
            sql.write("\t".join([str(line_no), *columns]) + "\n")
            canonical_count += 1
    sql.write("\\.\n")
    sql.write(CHECK_EQUIVALENCE.replace("@unicode@", unicode_version))
    run_probe(sys.argv[2:], sql.getvalue(),
              f"UCA {unicode_version} canonical equivalence: {canonical_count * 3} comparisons")


if __name__ == "__main__":
    main()
