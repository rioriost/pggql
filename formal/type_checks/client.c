/* SPDX-License-Identifier: MIT */
#include <stdio.h>
#include "../../src/client_status.h"

int
main(void)
{
	for (unsigned i = 0; i < 64; i++)
		printf("client|%u|%d\n", i, (int) pggql_client_condition(
				   i & 1u, i & 2u, i & 4u, i & 8u, i & 16u, i & 32u));
	return 0;
}
