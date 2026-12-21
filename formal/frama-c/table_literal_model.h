/* SPDX-License-Identifier: MIT */

/* Only the active JSONB scalar arm is observed. PostgreSQL supplies
 * the scale of the decoded Numeric. The type allocation is fresh. */
typedef enum { jbvNull, jbvString, jbvNumeric, jbvBool } WpJsonbScalarKind;
typedef struct
{
	WpJsonbScalarKind type;
	union
	{
		Numeric numeric;
	} val;
} JsonbValue;

/*@ axiomatic LiteralNumericDimensions {
      logic integer literal_numeric_scale(Numeric value);
    }
*/
/*@ assigns \result \from value;
    ensures \result == literal_numeric_scale(value);
    ensures 0 <= \result <= 16383;
*/
extern int wp_literal_numeric_scale(Numeric value);
#define elog(...) wp_record_error()
#define pg_unreachable() return NULL
#define DirectFunctionCall1(function,value) wp_literal_numeric_scale(value)
#define DatumGetInt32(value) (value)
#define NumericGetDatum(value) (value)
#include "../../src/query/table_literal_field.h"
#undef NumericGetDatum
#undef DatumGetInt32
#undef DirectFunctionCall1
#undef pg_unreachable
#undef elog
