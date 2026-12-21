/* SPDX-License-Identifier: MIT */

/* Framed strings contain explicit lengths. Model PostgreSQL's UTF-8
 * width on one readable byte. The server validates encoding separately.
 * Use the original char pointer in the model to avoid byte type punning. */
#include <stdbool.h>
#include <stddef.h>

/*@ requires \valid_read(p);
    assigns \result \from *p;
    ensures 1 <= \result <= 4;
    ensures 0 <= *p <= 127 ==> \result == 1;
*/
extern int GQL_UTF8_WIDTH(const char *p);

/*@ requires n > 0;
    requires \valid_read(a+(0..n-1)) && \valid_read(b+(0..n-1));
    assigns \result \from n,a[0..n-1],b[0..n-1];
    ensures (\result == 0) <==> (\forall integer i; 0 <= i < n ==> a[i] == b[i]);
*/
extern int GQL_UTF8_COMPARE(const char *a, const char *b, int n);
#include "../../src/query/utf8_domain.h"
