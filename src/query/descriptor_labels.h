/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_DESCRIPTOR_LABELS_H
#define PG_GQL_DESCRIPTOR_LABELS_H

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(a) && \valid_read(b); // @{
    requires valid_read_string(a->label) && valid_read_string(b->label); // @{
    assigns \nothing; // @{
    ensures \result == key_cmp(a->label,b->label); // @{
*/
static int
label_order(const ListCell *a, const ListCell *b)
{
	return strcmp(lfirst(a), lfirst(b));
}

/* Canonical ordering compares cardinality before the first difference.
 * Precedence ignores unequal label sets of the same cardinality.
 * With unequal sizes it may suppress the cardinality decision, but
 * never reverse it. */
// codeql[cpp/commented-out-code]
/*@ predicate label_names{L}(List *m) =
      \forall integer i; 0 <= i < type_count(m) ==> valid_read_string(label_at(m,i)); // @{
    predicate common_prefix(List *a, List *b) =
      0 <= prefix_length(a,b) <= type_count(a) && prefix_length(a,b) <= type_count(b) &&
      (\forall integer i; 0 <= i < prefix_length(a,b) ==> key_cmp(label_at(a,i),label_at(b,i)) == 0) &&
      (prefix_length(a,b) < type_count(a) && prefix_length(a,b) < type_count(b) ==>
          key_cmp(label_at(a,prefix_length(a,b)),label_at(b,prefix_length(a,b))) != 0); // @{
*/
// codeql[cpp/commented-out-code]
/*@ requires label_names(a) && label_names(b) && common_prefix(a,b); // @{
    assigns \nothing; // @{
    ensures type_count(a) != type_count(b) ==>
            \result == type_count(b) - type_count(a) || (precedence && \result == 0); // @{
    ensures type_count(a) == type_count(b) && precedence ==> \result == 0; // @{
    ensures prefix_length(a,b) == type_count(a) || prefix_length(a,b) == type_count(b) ==>
            \result == type_count(b) - type_count(a); // @{
    ensures !precedence && type_count(a) == type_count(b) && prefix_length(a,b) < type_count(a) ==>
            \result == key_cmp(label_at(a,prefix_length(a,b)),label_at(b,prefix_length(a,b))); // @{
*/
static int
compare_labels(const List *a, const List *b, bool precedence)
{
	int			i = 0;
	int			j = 0;
	int			first = 0;
	int			common = 0;

	/*@ loop invariant 0 <= common <= i <= type_count(a);
	    loop invariant common <= j <= type_count(b);
	    loop invariant first == 0 ==> i == common && i == j && i <= prefix_length(a,b);
	    loop invariant first != 0 ==> (common < i || common < j);
	    loop invariant first != 0 ==> prefix_length(a,b) < type_count(a) &&
	                   prefix_length(a,b) < type_count(b) &&
	                   first == key_cmp(label_at(a,prefix_length(a,b)),label_at(b,prefix_length(a,b)));
	    loop assigns i, j, common, first;
	    loop variant type_count(a) - i + type_count(b) - j;
	*/
	while (i < list_length(a) && j < list_length(b))
	{
		int			diff = strcmp(list_nth(a, i), list_nth(b, j));

		if (!first)
			first = diff;
		if (diff == 0)
			common++;
		if (diff <= 0)
			i++;
		if (diff >= 0)
			j++;
	}
	if (precedence && common != Min(list_length(a), list_length(b)))
		return 0;
	if (list_length(a) != list_length(b))
		return list_length(b) - list_length(a);
	return first;
}

#endif
