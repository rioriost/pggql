/* SPDX-License-Identifier: MIT */

/* The leaf interpreter observes the result of a normally completed
 * scalar conversion on a well-formed candidate. The mock does not
 * model detoasting, scalar codecs, allocation or conversion arithmetic. */
/*@ axiomatic LeafConversion {
      logic bytea *leaf_frame(integer datum);
      logic integer leaf_datum(bytea *frame);
      logic integer scalar_leaf_status{L}(bytea *frame, int32 *options, integer check_only)
        reads options[0..3];
      logic bytea *scalar_leaf_result{L}(bytea *frame, int32 *options, integer check_only)
        reads options[0..3];
    }
*/
/*@ requires datum != 0;
    assigns \result \from datum;
    ensures \result == leaf_frame(datum) && \result != \null;
*/
extern bytea *wp_leaf_frame(Datum datum);
/*@ requires frame != \null;
    assigns \nothing;
    ensures \result == leaf_datum(frame);
*/
extern Datum wp_leaf_datum(bytea *frame);
/*@ requires frame != \null && count == 4 && assignment_component_words(items);
    requires \valid(error) && *error == 0 && \separated(error,items+(0..count-1));
    assigns *error;
    assigns \result \from frame,items[0..count-1],check_only;
    ensures *error == scalar_leaf_status(frame,items,check_only);
    ensures \result == scalar_leaf_result(frame,items,check_only);
    ensures (\result != \null) <==> *error == 0;
*/
extern bytea *try_assignment(bytea *frame, const int32 *items, int count, int *error, bool check_only);

#define ERRCODE_NULL_VALUE_NOT_ALLOWED MAKE_SQLSTATE('2', '2', '0', '0', '4')
#define Int32GetDatum(v) ((Datum)(int32)(v))
#define DatumGetByteaPP(v) wp_leaf_frame(v)
#define PointerGetDatum(v) wp_leaf_datum(v)
#include "../../src/query/assignment_leaf.h"
#undef PointerGetDatum
#undef DatumGetByteaPP
#undef Int32GetDatum
#undef ERRCODE_NULL_VALUE_NOT_ALLOWED
