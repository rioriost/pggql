/* SPDX-License-Identifier: MIT */
#ifndef PG_GQL_PROJECTED_ORDER_TYPE_H
#define PG_GQL_PROJECTED_ORDER_TYPE_H

/* A projected sort key carries the same SQL type and property mode
 * as the column chosen by its one-based slot. */
/*@ requires \valid_read(key) && \valid(key->expr);
    requires 1 <= key->column <= type_count(projections);
    requires \valid_read(projection_at(projections,key->column-1));
    requires \separated(key,key->expr);
    requires key->expr == projection_at(projections,key->column-1) ||
             \separated(key->expr,projection_at(projections,key->column-1));
    assigns \result \from projections,key,key->column;
    assigns key->expr->type, key->expr->map_property;
    ensures key->column == \old(key->column) && key->expr == \old(key->expr);
    ensures \result == \old(projection_at(projections,key->column-1));
    ensures key->expr->type == \old(projection_at(projections,key->column-1)->type);
    ensures key->expr->map_property == \old(projection_at(projections,key->column-1)->map_property);
*/
static const GqlExpr *
bind_projected_order_type(const List *projections, const GqlOrderKey *key)
{
	const GqlExpr *item = list_nth(projections, key->column - 1);

	key->expr->type = item->type;
	key->expr->map_property = item->map_property;
	return item;
}

#endif /* PG_GQL_PROJECTED_ORDER_TYPE_H */
