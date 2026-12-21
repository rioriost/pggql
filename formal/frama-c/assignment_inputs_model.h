/* SPDX-License-Identifier: MIT */

/* A snapshot of PostgreSQL's metadata and published slots. The input
 * and null arrays are the observations of successful deconstruction.
 * This model does not interpret varlena headers or allocate storage. */
typedef struct
{
	int ndim;
	int length;
	bool hasnull;
	Oid elemtype;
	const int32 *words;
	Datum *slots;
	bool *nulls;
} ArrayType;

/*@ predicate assignment_array_shape{L}(ArrayType *values, ArrayType *program) =
      values->ndim == 1 && program->ndim == 1 && !program->hasnull;
    logic integer assignment_array_length{L}(ArrayType *array) = array->length;
    logic int32 *assignment_array_words{L}(ArrayType *array) = array->words;
    logic Datum *assignment_array_slots{L}(ArrayType *array) = array->slots;
    logic bool *assignment_array_nulls{L}(ArrayType *array) = array->nulls;
*/
/*@ requires \valid_read(array) && array->ndim == 1 && array->length >= 0;
    requires element_type == array->elemtype && element_length == -1 && !by_value && alignment == 'i';
    requires \valid_read(array->slots+(0..array->length-1)) && \valid_read(array->nulls+(0..array->length-1));
    requires \valid(slots) && \valid(nulls) && \valid(width);
    requires \separated(array,slots,nulls,width);
    assigns *slots \from array,array->slots;
    assigns *nulls \from array,array->nulls;
    assigns *width \from array,array->length;
    ensures *slots == array->slots && *nulls == array->nulls && *width == array->length;
    ensures \valid_read(*slots+(0..*width-1)) && \valid_read(*nulls+(0..*width-1));
*/
extern void deconstruct_array(ArrayType *array, Oid element_type, int element_length,
							  bool by_value, char alignment, Datum **slots, bool **nulls, int *width);

#define ARR_NDIM(array) ((array)->ndim)
#define ARR_HASNULL(array) ((array)->hasnull)
#define ARR_DATA_PTR(array) ((array)->words)
#define ARR_DIMS(array) (&(array)->length)
#define ARR_ELEMTYPE(array) ((array)->elemtype)
#define TYPALIGN_INT 'i'
#include "../../src/query/assignment_inputs.h"
#undef TYPALIGN_INT
#undef ARR_ELEMTYPE
#undef ARR_DIMS
#undef ARR_DATA_PTR
#undef ARR_HASNULL
#undef ARR_NDIM
