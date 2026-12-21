/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_FIXED_COUNT_GROUPS_H
#define PG_GQL_FIXED_COUNT_GROUPS_H

#ifndef GQL_COUNT_SORT_ARG
#define GQL_COUNT_SORT_ARG(type) void
#endif

typedef struct GqlLeafAnchorItem
{
	int64		bucket;
	uint32		mult;
	int32		anchor_id;
	bool		bucket_isnull;
} GqlLeafAnchorItem;

typedef struct GqlLeafGroupResult
{
	int64		cols[3];
	bool		isnull[3];
} GqlLeafGroupResult;

/*@ logic integer fixed_anchor_order{L}(GqlLeafAnchorItem *a, GqlLeafAnchorItem *b) =
      a->bucket_isnull != b->bucket_isnull ? (a->bucket_isnull ? 1 : -1) :
      !a->bucket_isnull && a->bucket != b->bucket ? (a->bucket < b->bucket ? -1 : 1) :
      a->anchor_id == b->anchor_id ? 0 : a->anchor_id < b->anchor_id ? -1 : 1;
*/

/*@ requires \valid_read((GqlLeafAnchorItem *) lhs) && \valid_read((GqlLeafAnchorItem *) rhs);
    assigns \nothing;
    ensures \result == fixed_anchor_order((GqlLeafAnchorItem *) lhs, (GqlLeafAnchorItem *) rhs);
*/
static int
compare_leaf_anchor_items(const GQL_COUNT_SORT_ARG(GqlLeafAnchorItem) *lhs,
						  const GQL_COUNT_SORT_ARG(GqlLeafAnchorItem) *rhs)
{
	const GqlLeafAnchorItem *a = (const GqlLeafAnchorItem *) lhs;
	const GqlLeafAnchorItem *b = (const GqlLeafAnchorItem *) rhs;

	if (a->bucket_isnull != b->bucket_isnull)
		return a->bucket_isnull ? 1 : -1;
	if (!a->bucket_isnull && a->bucket != b->bucket)
		return a->bucket < b->bucket ? -1 : 1;
	if (a->anchor_id != b->anchor_id)
		return a->anchor_id < b->anchor_id ? -1 : 1;
	return 0;
}

/*@ logic integer fixed_group_order{L}(GqlLeafGroupResult *a, GqlLeafGroupResult *b,
                                      GqlFixedCountPlan *plan, integer k) =
      \let col = plan->order_col[k];
      a->isnull[col] != b->isnull[col] ? (a->isnull[col] == plan->order_nulls_first[k] ? -1 : 1) :
      a->isnull[col] || a->cols[col] == b->cols[col] ? 0 :
      (a->cols[col] < b->cols[col]) == plan->order_desc[k] ? 1 : -1;
*/

/*@ axiomatic FixedGroupOrder {
      logic integer fixed_group_first{L}(GqlLeafGroupResult *a, GqlLeafGroupResult *b, GqlFixedCountPlan *plan)
        reads a->isnull[0..2], a->cols[0..2], b->isnull[0..2], b->cols[0..2],
              plan->norder_keys, plan->order_col[0..2], plan->order_desc[0..2], plan->order_nulls_first[0..2];
    }
*/

/*@ requires \valid_read((GqlLeafGroupResult *) lhs) && \valid_read((GqlLeafGroupResult *) rhs);
    requires \valid_read((GqlFixedCountPlan *) arg);
    requires 0 <= ((GqlFixedCountPlan *) arg)->norder_keys <= 3;
    requires \forall integer k; 0 <= k < ((GqlFixedCountPlan *) arg)->norder_keys ==>
       0 <= ((GqlFixedCountPlan *) arg)->order_col[k] < 3;
    requires -1 <= fixed_group_first((GqlLeafGroupResult *) lhs, (GqlLeafGroupResult *) rhs,
                                    (GqlFixedCountPlan *) arg) < ((GqlFixedCountPlan *) arg)->norder_keys;
    requires \let a = (GqlLeafGroupResult *) lhs;
             \let b = (GqlLeafGroupResult *) rhs;
             \let plan = (GqlFixedCountPlan *) arg;
             \let first = fixed_group_first(a,b,plan);
             first >= 0 ==> fixed_group_order(a,b,plan,first) != 0;
    requires \let a = (GqlLeafGroupResult *) lhs;
             \let b = (GqlLeafGroupResult *) rhs;
             \let plan = (GqlFixedCountPlan *) arg;
             \let first = fixed_group_first(a,b,plan);
             \forall integer k; 0 <= k < plan->norder_keys && (first < 0 || k < first) ==>
                  fixed_group_order(a,b,plan,k) == 0;
    assigns \nothing;
    ensures -1 <= \result <= 1;
    ensures \let a = (GqlLeafGroupResult *) lhs;
            \let b = (GqlLeafGroupResult *) rhs;
            \let plan = (GqlFixedCountPlan *) arg;
            \let first = fixed_group_first(a,b,plan);
            \result == (first < 0 ? 0 : fixed_group_order(a,b,plan,first));
*/
static int
compare_leaf_group_results(const GQL_COUNT_SORT_ARG(GqlLeafGroupResult) *lhs,
						   const GQL_COUNT_SORT_ARG(GqlLeafGroupResult) *rhs,
						   GQL_COUNT_SORT_ARG(GqlFixedCountPlan) *arg)
{
	const GqlLeafGroupResult *a = (const GqlLeafGroupResult *) lhs;
	const GqlLeafGroupResult *b = (const GqlLeafGroupResult *) rhs;
	const GqlFixedCountPlan *fc = (const GqlFixedCountPlan *) arg;

	/*@ loop invariant 0 <= i <= fc->norder_keys;
	    loop invariant fixed_group_first(a,b,fc) >= 0 ==> i <= fixed_group_first(a,b,fc);
	    loop assigns i;
	    loop variant fc->norder_keys - i;
	*/
	for (int i = 0; i < fc->norder_keys; i++)
	{
		int			col = fc->order_col[i];
		bool		a_null = a->isnull[col];
		bool		b_null = b->isnull[col];
		int			cmp = gql_order_int64(a_null ? 0 : a->cols[col], a_null,
										b_null ? 0 : b->cols[col], b_null,
										fc->order_desc[i], fc->order_nulls_first[i]);

		/*@ assert cmp == fixed_group_order(a,b,fc,i); */
		if (cmp != 0)
			return cmp;
	}
	return 0;
}

#undef GQL_COUNT_SORT_ARG

#endif /* PG_GQL_FIXED_COUNT_GROUPS_H */
