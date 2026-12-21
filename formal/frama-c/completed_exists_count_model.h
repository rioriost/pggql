/* SPDX-License-Identifier: MIT */

/* The result of one successful formatting call, indexed by the
 * completed child text and its threshold slot. Buffer allocation
 * and SQL evaluation remain outside this model. */
/*@ axiomatic CompletedCountRendering {
      logic char *wp_completed_count_text{L}(char *child_sql, integer threshold)
          reads { *p | char *p; \valid_read(p) };
    }
*/
static const char completed_exists_count_sql[];

/*@ requires format == &completed_exists_count_sql[0];
    requires valid_read_string(child_sql) && threshold > 0;
    assigns \result \from child_sql,threshold,{ *p | char *p; \valid_read(p) };
    ensures \result == wp_completed_count_text(child_sql,threshold);
*/
extern char *wp_format_completed_exists(const char *format, const char *child_sql, int threshold);

#define psprintf wp_format_completed_exists
#include "../../src/query/completed_exists_count.h"
#undef psprintf
