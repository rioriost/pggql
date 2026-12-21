/* SPDX-License-Identifier: MIT */

/* Observe the two calls for one checked scalar column. The named C
 * fragments are shared with production. Buffer growth and execution
 * of the delayed SQL check are external. */
typedef struct WpDistinctDomainColumn
{
    int count;
    bool and_branch;
    int column;
    bool request;
} *WpDistinctDomainColumn;

static const char distinct_domain_where[];
static const char distinct_domain_and[];

/*@ requires \valid(sql) && sql->count == 0;
    requires fragment == &distinct_domain_where[0] || fragment == &distinct_domain_and[0];
    assigns sql->count,sql->and_branch;
    ensures sql->count == 1;
    ensures sql->and_branch <==> fragment == &distinct_domain_and[0];
*/
extern void wp_distinct_column_prefix(WpDistinctDomainColumn sql, const char *fragment);

/*@ requires \valid(sql) && sql->count == 1 && column > 0;
    assigns sql->count,sql->column,sql->request;
    ensures sql->count == 2 && sql->column == column && sql->request == request;
*/
extern void wp_emit_delayed_scalar_domain(WpDistinctDomainColumn sql, int column, bool request);

/* The constructor-specific path lies outside the two behaviors. */
/*@ requires \false;
    assigns \result \from \nothing;
*/
extern char *wp_unused_domain_name(const char *format, int column);
/*@ requires \false;
    assigns \nothing;
*/
extern void wp_unused_distinct_format(WpDistinctDomainColumn sql, const char *format, int column);
/*@ requires \false;
    assigns \nothing;
*/
extern void wp_unused_constructor_domains(WpDistinctDomainColumn sql, const List *items, const char *input);
/*@ requires \false;
    assigns \nothing;
*/
extern void wp_unused_domain_free(void *input);

#define StringInfo WpDistinctDomainColumn
#define appendStringInfoString wp_distinct_column_prefix
#define appendStringInfo wp_unused_distinct_format
#define emit_scalar_domain_after_projection wp_emit_delayed_scalar_domain
#define psprintf wp_unused_domain_name
#define emit_constructor_domain_checks wp_unused_constructor_domains
#define pfree wp_unused_domain_free
#include "../../src/query/distinct_domain_column.h"
#undef pfree
#undef emit_constructor_domain_checks
#undef psprintf
#undef emit_scalar_domain_after_projection
#undef appendStringInfo
#undef appendStringInfoString
#undef StringInfo
