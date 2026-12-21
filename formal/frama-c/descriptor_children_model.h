/* SPDX-License-Identifier: MIT */

/* The recursive comparator sees immutable descriptors. Each result is
 * stable for its two arguments and comparison mode. Descent into a
 * child is abstract in this unit, including the checks on stack depth. */
/*@ axiomatic DescriptorKeys {
      logic integer descriptor_key(GqlValueType *a, GqlValueType *b, integer precedence);
    }
*/
/*@ requires a == \null || \valid_read(a);
    requires b == \null || \valid_read(b);
    assigns \result \from a,b,precedence;
    ensures \result == descriptor_key(a,b,precedence);
    ensures a == b ==> \result == 0;
    ensures a != b && a == \null ==> \result == 1;
    ensures a != b && b == \null ==> \result == -1;
*/
extern int type_key(const GqlValueType *a, const GqlValueType *b, bool precedence);

/* The field name uses the established bytewise name observation.
 * Keep its proof call site independent of the other name searches. */
/*@ requires valid_read_string(a) && valid_read_string(b);
    assigns \nothing;
    ensures \result == key_cmp(a,b);
*/
extern int wp_descriptor_field_name_cmp(const char *a, const char *b);

#define strcmp wp_descriptor_field_name_cmp
#include "../../src/query/descriptor_children.h"
#undef strcmp
