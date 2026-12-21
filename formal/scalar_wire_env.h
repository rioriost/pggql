/* SPDX-License-Identifier: MIT */
#ifndef PGGQL_FORMAL_SCALAR_WIRE_ENV_H
#define PGGQL_FORMAL_SCALAR_WIRE_ENV_H
#include <assert.h>
#include <inttypes.h>
#include <math.h>
#include <setjmp.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "record_layout.h"

typedef size_t Size;
typedef uint32_t uint32;
typedef uint64_t uint64;
typedef struct
{
	Size		size;
	char		data[];
} bytea;

#define VARHDRSZ offsetof(bytea, data)
#define SET_VARSIZE(frame,n) ((frame)->size = (n))
#define VARDATA(frame) ((frame)->data)
#define Assert(c) assert(c)
#define elog(...) abort()
#define ereport(...) scalar_error()

static jmp_buf rejected_scalar;
static bool expect_error;

static void
scalar_error(void)
{
	if (!expect_error)
		abort();
	longjmp(rejected_scalar, 1);
}

static void *
palloc(Size n)
{
	void	   *bytes = malloc(n);

	if (!bytes)
		abort();
	return bytes;
}

static bool
valid_exact_scalar(const char *data, Size size)
{
	(void) data;
	(void) size;
	abort();
}

static uint64
network_order(uint64 value)
{
	const uint16_t little = 1;

	return *(const unsigned char *) &little ? __builtin_bswap64(value) : value;
}

#define pg_hton64 network_order
#define pg_ntoh64 network_order
#include "property_bytes.h"
#endif /* PGGQL_FORMAL_SCALAR_WIRE_ENV_H */
