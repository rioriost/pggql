/* SPDX-License-Identifier: MIT */

/* Observe the immutable bytea payload and its length. PostgreSQL's
 * detoasting and varlena header layout are external to this proof. */
struct varlena
{
	const unsigned char *data;
	size_t size;
};

/*@ logic unsigned char *null_view_data{L}(bytea *frame) = frame->data;
    logic integer null_view_size{L}(bytea *frame) = frame->size;
*/
#define VARDATA_ANY(frame) ((frame)->data)
#define VARSIZE_ANY_EXHDR(frame) ((frame)->size)
#include "../../src/request_null_view.h"
#undef VARSIZE_ANY_EXHDR
#undef VARDATA_ANY
