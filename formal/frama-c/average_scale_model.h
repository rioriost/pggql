/* SPDX-License-Identifier: MIT */

/* Read an immutable Numeric value in integer units at the given scale.
 * A value observed at scale zero is an exact integer. The adapters
 * assume successful PostgreSQL conversion and arithmetic; pointer
 * lifetimes, allocation and the Numeric codec are outside the model. */
/*@ axiomatic ExactAverageNumeric {
      predicate average_units_valid(integer datum, integer scale);
      logic integer average_units(integer datum, integer scale);
      logic integer average_observed_scale(Datum value);
      logic integer average_decimal_power(integer scale);
      axiom average_unit_scale:
          average_decimal_power(0) == 1;
      axiom positive_average_scale:
          \forall integer scale; 0 <= scale <= GQL_MAX_EXACT_SCALE ==> average_decimal_power(scale) > 0;
      logic Datum average_decimal_source(char *digits);
    }
    predicate average_observed_numeric(Datum value) =
        0 <= average_observed_scale(value) <= GQL_MAX_EXACT_SCALE &&
        average_units_valid(value,average_observed_scale(value));
    logic integer average_max_observed_scale(integer left, integer right) = left < right ? right : left;
    predicate average_units_at_larger_scale(Datum value, integer from, integer to) =
       average_units_valid(value,to) &&
       average_units(value,to) == average_units(value,from)*average_decimal_power(to-from);
    logic integer average_correction_units(integer remainder, integer count) =
        2 * remainder >= count ? 1 : 2 * remainder <= -count ? -1 : 0;
    logic integer average_trunc_quotient(integer n, integer d) =
        n < 0 ? -((-n) / d) : n / d;
    logic integer average_trunc_remainder(integer n, integer d) =
        n - average_trunc_quotient(n,d) * d;
    logic integer average_divide_coefficient(integer total, integer count, integer power) =
        \let whole = average_trunc_quotient(total,count*power);
        \let shifted = average_trunc_remainder(total,count*power);
        whole*power + average_trunc_quotient(shifted,count) +
            average_correction_units(average_trunc_remainder(shifted,count),count);
*/
/*@ requires error == \null && average_units_valid(value,0);
    requires -9223372036854775808 <= average_units(value,0) <= 9223372036854775807;
    assigns \nothing;
    ensures \result == average_units(value,0);
*/
extern int64 wp_average_residue(Datum value, bool *error);
/*@ assigns \nothing;
    ensures average_units_valid(\result,0) && average_units(\result,0) == value;
    ensures average_observed_scale(\result) == 0;
*/
extern Datum wp_average_integer(int64 value);
/*@ requires 0 <= scale <= GQL_MAX_EXACT_SCALE && average_units_valid(left,0);
    requires average_units_valid(right,0) || average_units_valid(right,scale);
    assigns \nothing;
    ensures average_units_valid(right,0) ==> average_units_valid(\result,0) &&
            average_units(\result,0) == average_units(left,0) + average_units(right,0);
    ensures average_units_valid(right,scale) ==> average_units_valid(\result,scale) &&
            average_units(\result,scale) ==
                average_units(left,0) * average_decimal_power(scale) + average_units(right,scale);
    ensures average_observed_scale(\result) ==
       average_max_observed_scale(average_observed_scale(left),average_observed_scale(right));
*/
extern Datum wp_average_add(Datum left, Datum right, int scale);
/*@ requires average_units_valid(value,0) || average_units_valid(value,scale);
    assigns \result \from value,scale, { *p | char *p; \valid_read(p) };
    ensures \result != \null && average_decimal_source(\result) == value;
*/
extern char *wp_average_decimal(Datum value, int scale);
/*@ requires digits != \null && -GQL_MAX_EXACT_SCALE <= exponent <= GQL_MAX_EXACT_SCALE;
    requires (exponent >= 0 && average_units_valid(average_decimal_source(digits),exponent)) ||
             (exponent <= 0 && average_units_valid(average_decimal_source(digits),0));
    assigns \nothing;
    ensures exponent >= 0 && average_units_valid(average_decimal_source(digits),exponent) ==>
            average_units_valid(\result,0) &&
            average_units(\result,0) == average_units(average_decimal_source(digits),exponent);
    ensures exponent <= 0 && average_units_valid(average_decimal_source(digits),0) ==>
            average_units_valid(\result,-exponent) &&
            average_units(\result,-exponent) == average_units(average_decimal_source(digits),0);
    ensures exponent <= 0 && average_observed_scale(average_decimal_source(digits)) == 0 ==>
       average_observed_scale(\result) == -exponent;
*/
extern Datum wp_average_decimal_shift(const char *digits, int exponent);
/* Numeric divides toward zero to an integral result. Multiplication of
 * integers is exact and subtraction of an integer preserves the units
 * of its left operand at any observed scale. PostgreSQL owns allocation
 * and releases the product temporary after the remainder is built. */
/*@ requires 0 <= scale <= GQL_MAX_EXACT_SCALE;
    requires average_units_valid(right,0) && average_units(right,0) > 0;
    requires average_units_valid(left,0) || average_units_valid(left,scale);
    assigns \nothing;
    ensures average_units_valid(\result,0) && average_observed_scale(\result) == 0;
    ensures average_units_valid(left,0) ==> average_units(\result,0) ==
       average_trunc_quotient(average_units(left,0),average_units(right,0));
    ensures average_units_valid(left,scale) ==> average_units(\result,0) ==
       average_trunc_quotient(average_units(left,scale),average_units(right,0)*average_decimal_power(scale));
*/
extern Datum wp_average_qr_numeric_div_trunc(Datum left, Datum right, int scale);
/*@ requires average_units_valid(left,0) && average_units_valid(right,0);
    assigns \nothing;
    ensures \result != 0 && average_units_valid(\result,0) &&
       average_units(\result,0) == average_units(left,0) * average_units(right,0);
    ensures average_observed_scale(left) == 0 && average_observed_scale(right) == 0 ==>
       average_observed_scale(\result) == 0;
*/
extern Datum wp_average_qr_numeric_mul(Datum left, Datum right, int scale);
/*@ requires 0 <= scale <= GQL_MAX_EXACT_SCALE && average_units_valid(right,0);
    requires average_units_valid(left,0) || average_units_valid(left,scale);
    assigns \nothing;
    ensures average_units_valid(left,0) ==> average_units_valid(\result,0) &&
       average_units(\result,0) == average_units(left,0) - average_units(right,0);
    ensures average_units_valid(left,scale) ==> average_units_valid(\result,scale) &&
       average_units(\result,scale) ==
          average_units(left,scale) - average_units(right,0)*average_decimal_power(scale);
    ensures average_observed_scale(\result) ==
       average_max_observed_scale(average_observed_scale(left),average_observed_scale(right));
*/
extern Datum wp_average_qr_numeric_sub(Datum left, Datum right, int scale);
/*@ assigns \nothing; */
extern void wp_average_qr_release(Datum product);

/* The extra proof argument selects the units to observe in host Numeric
 * values. Production uses the same function body and takes no scale. */
#define numeric_quotient_remainder(value,divisor,remainder) numeric_quotient_remainder(value,divisor,remainder,int scale)
#define DirectFunctionCall2(fn,left,right) wp_average_qr_ ## fn(left,right,scale)
#define DatumGetPointer(value) (value)
#define pfree(product) wp_average_qr_release(product)
#include "../../src/query/average_divrem.h"
#undef pfree
#undef DatumGetPointer
#undef DirectFunctionCall2
#undef numeric_quotient_remainder

#define numeric_int8_opt_error(value,error) wp_average_residue(value,error)
#define int64_to_numeric(value) wp_average_integer(value)
#define DatumGetNumeric(value) (value)
#define NumericGetDatum(value) (value)
#define DatumGetCString(value) (value)
#define DirectFunctionCall1(fn,value) wp_average_decimal(value,scale)
#define DirectFunctionCall2(fn,left,right) wp_average_add(left,right,scale)
#define numeric_from_decimal(digits,exponent) wp_average_decimal_shift(digits,exponent)
#define numeric_quotient_remainder(value,divisor,remainder) numeric_quotient_remainder(value,divisor,remainder,scale)
#include "../../src/query/average_scale.h"
#undef numeric_quotient_remainder
#undef numeric_from_decimal
#undef DirectFunctionCall2
#undef DirectFunctionCall1
#undef DatumGetCString
#undef NumericGetDatum
#undef DatumGetNumeric
#undef int64_to_numeric
#undef numeric_int8_opt_error

/* PostgreSQL ERROR does not return to the caller. This models the
 * normal-return frame, leaving SQLSTATE and error memory to native tests. */
/*@ assigns \nothing;
    ensures \false;
*/
extern void wp_average_error(void);

#define ereport(...) wp_average_error()
#define PG_INT64_MAX INT64_MAX
#include "../../src/query/average_state.h"
#undef PG_INT64_MAX

enum WpAverageOp { numeric_add, numeric_sub, numeric_mul, numeric_div, numeric_eq, numeric_cmp };

/* The low part is observed at an arbitrary fixed scale. The high part,
 * zero, the split base, and the adjustment unit are exact integers. */
/*@ axiomatic AverageAlignment {
      logic integer average_align_scale;
    }
    logic integer average_align_base(Datum base) =
       average_units(base,0) * average_decimal_power(average_align_scale);
    logic integer average_align_change(integer op, integer amount) =
       op == numeric_add ? amount : -amount;
*/
/*@ requires 0 <= average_align_scale <= GQL_MAX_EXACT_SCALE;
    requires average_units_valid(left,0) || average_units_valid(left,average_align_scale);
    requires average_units_valid(right,0);
    requires op == numeric_cmp ==> average_units(right,0) == 0;
    assigns \nothing;
    ensures op == numeric_cmp && average_units_valid(left,0) ==>
       (((int)\result > 0) <==> average_units(left,0) > 0) &&
       (((int)\result < 0) <==> average_units(left,0) < 0);
    ensures op == numeric_cmp && average_units_valid(left,average_align_scale) ==>
       (((int)\result > 0) <==> average_units(left,average_align_scale) > 0) &&
       (((int)\result < 0) <==> average_units(left,average_align_scale) < 0);
    ensures (op == numeric_add || op == numeric_sub) && average_units_valid(left,0) ==>
       average_units_valid(\result,0) && average_units(\result,0) ==
       average_units(left,0) + average_align_change(op,average_units(right,0));
    ensures (op == numeric_add || op == numeric_sub) && average_units_valid(left,average_align_scale) ==>
       average_units_valid(\result,average_align_scale) && average_units(\result,average_align_scale) ==
       average_units(left,average_align_scale) + average_align_change(op,average_align_base(right));
    ensures op == numeric_add || op == numeric_sub ==>
       average_observed_scale(\result) == average_max_observed_scale(average_observed_scale(left),average_observed_scale(right));
*/
extern Datum wp_average_align_binary(enum WpAverageOp op, Datum left, Datum right);

#define DatumGetInt32(value) ((int) (value))
#define int64_to_numeric(value) wp_average_integer(value)
#define NumericGetDatum(value) (value)
#define DirectFunctionCall2(fn,left,right) wp_average_align_binary((fn),left,right)
#include "../../src/query/average_align.h"
#undef DirectFunctionCall2
#undef NumericGetDatum
#undef int64_to_numeric
#undef DatumGetInt32

/* The production constructor yields the positive integral split base.
 * Conservation holds for any such base. Numeric addition preserves the
 * common scale when either operand is an exact integer. */
/*@ axiomatic AverageSplitBase {
      logic integer average_split_base_amount;
    }
    logic integer average_split_base_coeff(integer scale) =
       average_split_base_amount * average_decimal_power(scale);
    logic integer average_split_parts(Datum high, Datum low, integer scale) =
       average_units(high,0) * average_split_base_coeff(scale) + average_units(low,scale);
    logic integer average_state_total_units(Datum high, Datum low, integer scale) =
       high == 0 ? average_units(low,scale) : average_split_parts(high,low,scale);
    predicate average_split_prefix_nonzero(Datum high, Datum low, integer count, integer scale) =
       (average_units(high,0) > count || average_units(high,0) < -count) &&
       -average_split_base_coeff(scale) < average_units(low,scale) < average_split_base_coeff(scale);
    logic integer average_whole_units(Datum whole) =
       whole == 0 ? 0 : average_units(whole,0);
    predicate average_final_parts(integer total, integer count, integer scale, integer result,
                                  integer prefix, integer dividend) =
       prefix * count + dividend == total &&
       (prefix > 0 ==> dividend >= 0) && (prefix < 0 ==> dividend <= 0) &&
       result == prefix + average_divide_coefficient(dividend,count,average_decimal_power(scale));

*/
/*@ assigns \nothing;
    ensures average_units_valid(\result,0) && average_units(\result,0) == average_split_base_amount;
    ensures average_split_base_amount > 0;
    ensures average_observed_scale(\result) == 0;
*/
extern Datum avg_split_base(void);
/*@ requires 0 <= scale <= GQL_MAX_EXACT_SCALE;
    requires (average_units_valid(left,0) && (average_units_valid(right,0) || average_units_valid(right,scale))) ||
             (average_units_valid(left,scale) && average_units_valid(right,0));
    assigns \nothing;
    ensures average_units_valid(left,0) && average_units_valid(right,0) ==>
       average_units_valid(\result,0) && average_units(\result,0) == average_units(left,0) + average_units(right,0);
    ensures average_units_valid(left,0) && average_units_valid(right,scale) ==>
       average_units_valid(\result,scale) && average_units(\result,scale) ==
          average_units(left,0) * average_decimal_power(scale) + average_units(right,scale);
    ensures average_units_valid(left,scale) && average_units_valid(right,0) ==>
       average_units_valid(\result,scale) && average_units(\result,scale) ==
          average_units(left,scale) + average_units(right,0) * average_decimal_power(scale);
    ensures average_observed_numeric(\result) &&
       average_observed_scale(\result) == average_max_observed_scale(average_observed_scale(left),average_observed_scale(right));
    ensures \forall integer target; scale <= target <= GQL_MAX_EXACT_SCALE && average_units_valid(\result,scale) ==>
       average_units_valid(\result,target) &&
       average_units(\result,target) == average_units(\result,scale)*average_decimal_power(target-scale);
*/
extern Datum wp_average_parts_numeric_add(Datum left, Datum right, int scale);
/*@ requires (average_units_valid(left,0) || average_units_valid(left,scale)) &&
       average_units_valid(right,0) && average_units(right,0) == 0;
    assigns \nothing;
    ensures average_units_valid(left,0) ==> (\result != 0 <==> average_units(left,0) == 0);
    ensures average_units_valid(left,scale) ==> (\result != 0 <==> average_units(left,scale) == 0);
*/
extern Datum wp_average_parts_numeric_eq(Datum left, Datum right, int scale);

#define DatumGetBool(value) ((value) != 0)
#define wp_average_parts_numeric_mul wp_average_qr_numeric_mul
#define DirectFunctionCall2(fn,left,right) wp_average_parts_ ## fn(left,right,scale)
#define numeric_quotient_remainder(value,divisor,remainder) numeric_quotient_remainder(value,divisor,remainder,scale)
#define average_split_dividend(high,low,divisor,zero,whole) average_split_dividend(high,low,divisor,zero,whole,int scale)
#include "../../src/query/average_recompose.h"
#undef average_split_dividend
#undef numeric_quotient_remainder
#undef DirectFunctionCall2
#undef wp_average_parts_numeric_mul
#undef DatumGetBool

/* Numeric's display scale is preserved by a direct Numeric copy, and
 * addition uses the larger display scale even for a zero result. The
 * upper/lower split reuses the implemented quotient and remainder. */
/*@ assigns \nothing; */
extern Datum wp_average_step_numeric_abs(Datum value);
/*@ assigns \nothing; */
extern Datum wp_average_step_numeric_cmp(Datum left, Datum right);
/*@ requires average_observed_numeric(left) && average_observed_numeric(right);
    assigns \nothing;
    ensures \result != 0 && average_observed_numeric(\result);
    ensures average_observed_scale(\result) ==
       average_max_observed_scale(average_observed_scale(left),average_observed_scale(right));
*/
extern Datum wp_average_step_numeric_add(Datum left, Datum right);
/*@ requires average_observed_numeric(value);
    assigns \nothing;
    ensures \result != 0 && average_observed_numeric(\result);
    ensures average_observed_scale(\result) == average_observed_scale(value);
*/
extern Datum wp_average_step_copy(Datum value);

#define DatumGetInt32(value) ((int) (value))
#define DatumGetPointer(value) (value)
#define DatumGetNumericCopy(value) wp_average_step_copy(value)
#define NumericGetDatum(value) (value)
#define pfree(value) wp_average_qr_release(value)
#define DirectFunctionCall1(fn,value) wp_average_step_ ## fn(value)
#define DirectFunctionCall2(fn,left,right) wp_average_step_ ## fn(left,right)
#define numeric_quotient_remainder(value,divisor,remainder) numeric_quotient_remainder(value,divisor,remainder,scale)
#define average_accumulate_parts(low,state,high) average_accumulate_parts(low,state,high,int scale)
#include "../../src/query/average_transition.h"
#undef average_accumulate_parts
#undef numeric_quotient_remainder
#undef DirectFunctionCall2
#undef DirectFunctionCall1
#undef pfree
#undef NumericGetDatum
#undef DatumGetNumericCopy
#undef DatumGetPointer
#undef DatumGetInt32

#define NUMERIC_MAX_DISPLAY_SCALE 1000
/*@ axiomatic AverageScaleSelection {
      logic integer average_decimal_length(integer n);
      axiom average_decimal_length_zero:
          average_decimal_length(0) == 0;
      axiom average_decimal_length_nonnegative:
          \forall integer n; n >= 0 ==> average_decimal_length(n) >= 0;
      axiom average_decimal_length_step:
          \forall integer n; n > 0 ==> average_decimal_length(n) == 1 + average_decimal_length(n / 10);
    }
    logic integer average_fallback_scale(integer observed, integer count) =
       \let extended = observed + average_decimal_length(count - 1);
       extended < GQL_MAX_EXACT_SCALE ? extended : GQL_MAX_EXACT_SCALE;
    logic integer average_certified_final_scale(integer requested, integer observed, integer count) =
       requested >= 0 ? requested : observed <= NUMERIC_MAX_DISPLAY_SCALE ? observed :
          average_fallback_scale(observed,count);
    logic integer average_ordinary_coefficient(Datum low, integer count, integer ordinary_scale) =
       average_divide_coefficient(average_units(low,ordinary_scale),count,average_decimal_power(ordinary_scale));
    predicate average_retry_ordinary(Datum low, integer count, integer ordinary_scale) =
       average_ordinary_coefficient(low,count,ordinary_scale) == 0 && average_units(low,average_observed_scale(low)) != 0;
    logic integer average_low_final_scale(Datum low, integer requested, integer count, integer ordinary_scale) =
       requested >= 0 ? requested :
       average_observed_scale(low) > NUMERIC_MAX_DISPLAY_SCALE ||
       (average_ordinary_coefficient(low,count,ordinary_scale) == 0 && average_units(low,average_observed_scale(low)) != 0) ?
          average_fallback_scale(average_observed_scale(low),count) : ordinary_scale;

*/
#include "../../src/query/average_result_scale.h"

/* PostgreSQL selects the ordinary quotient's scale for the callback.
 * Its division rounds at that scale, and numeric_eq tests numeric zero. */
/*@ requires average_observed_numeric(low) &&
       average_observed_scale(low) <= ordinary_scale <= NUMERIC_MAX_DISPLAY_SCALE;
    requires average_units_valid(low,ordinary_scale);
    requires average_units_valid(divisor,0) && average_units(divisor,0) > 0;
    assigns \nothing;
    ensures \result != 0 && average_observed_numeric(\result) && average_observed_scale(\result) == ordinary_scale;
    ensures average_units(\result,ordinary_scale) == average_ordinary_coefficient(low,average_units(divisor,0),ordinary_scale);
    ensures average_units(low,average_observed_scale(low)) == 0 ==> average_units(\result,ordinary_scale) == 0;
*/
extern Datum wp_average_ordinary_numeric_div(Datum low, Datum divisor, int ordinary_scale);
/*@ requires average_observed_numeric(left) && average_units_valid(right,0) && average_units(right,0) == 0;
    assigns \nothing;
    ensures \result != 0 <==> average_units(left,average_observed_scale(left)) == 0;
*/
extern Datum wp_average_ordinary_numeric_eq(Datum left, Datum right, int ordinary_scale);

#define DatumGetBool(value) ((value) != 0)
#define DirectFunctionCall2(fn,left,right) wp_average_ordinary_ ## fn(left,right,ordinary_scale)
#define average_try_ordinary_division(low,divisor,zero) average_try_ordinary_division(low,divisor,zero,int ordinary_scale)
#include "../../src/query/average_ordinary_division.h"
#undef average_try_ordinary_division
#undef DirectFunctionCall2
#undef DatumGetBool

/*@ requires \exists integer observed; 0 <= observed <= GQL_MAX_EXACT_SCALE && average_units_valid(value,observed);
    assigns \nothing;
    ensures 0 <= \result <= GQL_MAX_EXACT_SCALE && \result == average_observed_scale(value);
    ensures \forall integer scale; \result <= scale <= GQL_MAX_EXACT_SCALE ==> average_units_valid(value,scale);
    ensures \forall integer scale; \result <= scale <= GQL_MAX_EXACT_SCALE ==>
       (average_units(value,scale) == 0 <==> average_units(value,\result) == 0);
    ensures \forall integer target; \result <= target <= GQL_MAX_EXACT_SCALE ==>
       average_units_at_larger_scale(value,\result,target);
    ensures \forall integer target; \result <= target <= GQL_MAX_EXACT_SCALE ==>
       average_decimal_power(target) == average_decimal_power(\result)*average_decimal_power(target-\result);
*/
extern int wp_average_display_scale(Datum value);
#define DatumGetInt32(value) ((int) (value))
#define DatumGetBool(value) ((value) != 0)
#define int64_to_numeric(value) wp_average_integer(value)
#define NumericGetDatum(value) (value)
#define DirectFunctionCall1(fn,value) wp_average_display_scale(value)
#define average_try_ordinary_division(low,divisor,zero) average_try_ordinary_division(low,divisor,zero,ordinary_scale)
/* The exact final routes observe both halves at the scale selected
 * by the callback. The argument is local to this proof harness. */
#define average_split_dividend(high,low,divisor,zero,whole) average_split_dividend(high,low,divisor,zero,whole,split_scale)
#define average_final_result(state) average_final_result(state,int split_scale,int ordinary_scale)
#include "../../src/query/average_final.h"
#undef average_final_result
#undef average_split_dividend
#undef average_try_ordinary_division
#undef DirectFunctionCall1
#undef NumericGetDatum
#undef int64_to_numeric
#undef DatumGetBool
#undef DatumGetInt32
#undef NUMERIC_MAX_DISPLAY_SCALE
#undef ereport
