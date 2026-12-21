#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generate an independent binary64 conversion test for a fresh database."""
import argparse
from decimal import Decimal, localcontext
from struct import pack, unpack


def binary64(bits):
    return unpack("!d", pack("!Q", bits))[0]


def pairs(transitions):
    if transitions:
        # Every exponent transition, plus the last two finite numbers.
        for exponent in range(1, 2047):
            yield (exponent << 52) - 1
        yield (2047 << 52) - 2
    else:
        # Sample both low significand parities inside each finite bin.
        for exponent in range(2047):
            for parity in (0, 1):
                yield (exponent << 52) + (2 if exponent == 0 else 0) + parity


def cases(transitions=False):
    with localcontext() as ctx:
        ctx.prec = 1400
        for bits in pairs(transitions):
            low, high = binary64(bits), binary64(bits + 1)
            tie = (Decimal.from_float(low) + Decimal.from_float(high)) / 2
            for side in (-1, 0, 1):
                value = tie + Decimal(side).scaleb(tie.as_tuple().exponent - 8)
                nearest = high if side > 0 or (side == 0 and bits % 2) else low
                for sign in (1, -1):
                    yield value * sign, pack("!d", sign * nearest).hex()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--transitions", action="store_true",
                        help="probe exponent boundaries and compare direct and compiled paths")
    transitions = parser.parse_args().transitions
    print(r"""\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
CREATE TEMP TABLE cases (v numeric, want bytea);
COPY cases FROM STDIN;""")
    for value, expected in cases(transitions):
        print(f"{value:f}", r"\\x" + expected, sep="\t")
    print(r"""\.
DO $t$
DECLARE
    r record;
    n int := 0;
    a gql.parameter[];
    b bytea;
    projected record;
    ok boolean;
    predicate text := 'USE tt MATCH (n:A) RETURN ' || repeat('n.i=0 OR ',256) ||
        'COALESCE(n.m,$x,0e0)=$y AS v';
BEGIN
    PERFORM gql.request('CREATE GRAPH tt ANY');
    PERFORM gql.request('USE tt INSERT (:A {i:1})');
    FOR r IN SELECT * FROM cases LOOP
        a := ARRAY[ROW('x',gql.pack_exact_scalar(r.v))::gql.parameter];""")
    if transitions:
        print("""        SELECT * INTO STRICT projected FROM gql.request('USE tt MATCH (n:A) RETURN
            CASE WHEN TRUE THEN $x ELSE 0e0 END AS v,
            CASE n.i WHEN 1 THEN $x ELSE 0e0 END AS w,
            COALESCE($x,0e0) AS x, COALESCE(n.m,$x,0e0) AS z',a)
            AS t(v float8,w float8,x float8,z gql.property_scalar);
        ASSERT float8send(projected.v)=r.want AND float8send(projected.w)=r.want
            AND float8send(projected.x)=r.want AND substr(gql.property_scalar_send(projected.z),2)=r.want,n;
        a := a || ROW('y',gql.pack_property_scalar(projected.v))::gql.parameter;
        SELECT v INTO STRICT ok FROM gql.request(predicate,a) AS t(v boolean);
        ASSERT ok,n;""")
    else:
        print("""        SELECT substr(gql.property_scalar_send(v),2) INTO STRICT b
        FROM gql.request('USE tt MATCH (n:A) RETURN COALESCE(n.m,$x,0e0) AS v',a)
            AS q(v gql.property_scalar);
        ASSERT b = r.want, n;""")
    print(f"""        n := n + 1;
    END LOOP;
    ASSERT n = {12282 if transitions else 24564};
    RAISE NOTICE '% midpoint and neighbouring decimal cases matched',n;
END $t$;
ROLLBACK;""")


if __name__ == "__main__":
    main()
