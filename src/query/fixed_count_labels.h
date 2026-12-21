/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_FIXED_COUNT_LABELS_H
#define PG_GQL_FIXED_COUNT_LABELS_H

/* A zero label slot is the unrestricted case. Named slots are stable
 * across spokes and stages, and each one keeps its byte length. */
/*@ logic integer fixed_count_label_bit(integer k) = 1 << (k + 1); */

/* The observed position is the first bytewise match. A negative
 * position means every occupied slot compares unequal. */
/*@ requires \valid(nreq) && 0 <= *nreq <= GQL_QUERY_MAX_EDGE_TERMS;
    requires \valid(req_labels + (0 .. *nreq)) && \valid(req_lens + (0 .. *nreq));
    requires label == \null || valid_read_string(label);
    requires \forall integer k; 0 <= k < *nreq ==> valid_read_string(req_labels[k]);
    requires \separated(nreq, req_labels + (0 .. *nreq), req_lens + (0 .. *nreq));
    requires label != \null ==>
        \separated(label + (0 .. strlen(label)), nreq, req_labels + (0 .. *nreq), req_lens + (0 .. *nreq));
    requires label != \null ==>
       -1 <= fixed_count_label_position(req_labels, *nreq, label) < *nreq;
    requires label != \null ==>
       (\let found = fixed_count_label_position(req_labels, *nreq, label);
        found >= 0 ==> key_cmp(req_labels[found], label) == 0);
    requires label != \null ==>
       (\let found = fixed_count_label_position(req_labels, *nreq, label);
        \forall integer k; 0 <= k < *nreq && (found < 0 || k < found) ==> key_cmp(req_labels[k], label) != 0);
    assigns req_labels[*nreq] \from label, req_labels[0 .. *nreq], *nreq;
    assigns *nreq, req_lens[*nreq];
    ensures label == \null ==> \result == 1 && *nreq == \old(*nreq);
    ensures label != \null && \old(fixed_count_label_position(req_labels, *nreq, label)) < 0 ==>
       *nreq == \old(*nreq) + 1 && req_labels[\old(*nreq)] == label &&
       req_lens[\old(*nreq)] == strlen(label) && \result == fixed_count_label_bit(\old(*nreq));
    ensures label != \null && \old(fixed_count_label_position(req_labels, *nreq, label)) >= 0 ==>
       *nreq == \old(*nreq) &&
       \result == fixed_count_label_bit(\old(fixed_count_label_position(req_labels, *nreq, label)));
    behavior existing:
      assumes label == \null || fixed_count_label_position(req_labels, *nreq, label) >= 0;
      assigns \nothing;
*/
static uint16
register_fixed_count_label(const char *label, const char **req_labels,
						   Size *req_lens, int *nreq)
{
	if (label == NULL)
		return 0x01;
	/*@ loop invariant 0 <= i <= *nreq;
	    loop invariant fixed_count_label_position{Pre}(req_labels, *nreq, label) >= 0 ==>
	        i <= fixed_count_label_position{Pre}(req_labels, *nreq, label);
	    loop assigns i;
	    loop variant *nreq - i;
	*/
	for (int i = 0; i < *nreq; i++)
		if (strcmp(req_labels[i], label) == 0)
			return (uint16) (1u << (i + 1));
	req_labels[*nreq] = label;
	req_lens[*nreq] = strlen(label);
	(*nreq)++;
	return (uint16) (1u << *nreq);
}

#endif /* PG_GQL_FIXED_COUNT_LABELS_H */
