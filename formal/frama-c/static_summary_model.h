/* SPDX-License-Identifier: MIT */

/* Observe the result of recursive compatibility after outer alignment. */
/*@ axiomatic StaticReferenceCompatibility {
      predicate same_static_reference(GqlValueType *first, GqlValueType *type);
    }
*/
/*@ requires \valid_read(first) && \valid_read(material) && \valid_read(type);
    requires *material == { *type \with .nullable = first->nullable };
    assigns \nothing;
    ensures \result <==> same_static_reference(first,type);
*/
extern bool wp_static_reference_compare(const GqlValueType *first,
                                        const GqlValueType *material,
                                        const GqlValueType *type);

#define GQL_COMPARE_STATIC_REFERENCE wp_static_reference_compare
#include "../../src/query/static_type_summary.h"
