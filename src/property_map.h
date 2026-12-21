/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_PROPERTY_MAP_H
#define PG_GQL_PROPERTY_MAP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "property_bytes.h"

#define GQL_PROPERTY_MAP_V1 1
#define GQL_PROPERTY_MAP_V2 2
#define GQL_PROPERTY_MAP_MAX_BYTES (16 * 1024 * 1024)
#define GQL_PROPERTY_MAP_MIN_ENTRY_BYTES (2 * sizeof(uint32_t) + 2)

/*
 * The fixed prefix is one version byte plus a network-order entry count.
 * Each entry needs an offset, a name length, and at least one byte each
 * for the name and value. Offsets and lengths need not be aligned.
 */
typedef struct GqlMapEntry
{
	const char *name;
	size_t		name_size;
	const char *value;
	size_t		value_size;
} GqlMapEntry;

// codeql[cpp/commented-out-code]
/*@ requires count <= GQL_PROPERTY_MAP_MAX_BYTES / 10; // @{
    assigns \nothing; // @{
    ensures \result == 5 + 4 * count; // @{
    ensures \result <= GQL_PROPERTY_MAP_MAX_BYTES; // @{
*/
static size_t
property_map_header_size(uint32_t count)
{
	return 1 + sizeof(uint32_t) + (size_t) count * sizeof(uint32_t);
}

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. size - 1)); // @{
    requires \valid(count); // @{
    requires \separated(count, data + (0 .. size - 1)); // @{
    assigns *count; // @{
    ensures 5 <= size <= GQL_PROPERTY_MAP_MAX_BYTES &&
        (data[0] == 1 || data[0] == 2) && 5 + 10 * map_word(data + 1) <= size &&
        (map_word(data + 1) > 0 || size == 5) ==> \result; // @{
    ensures \result ==> 5 <= size <= GQL_PROPERTY_MAP_MAX_BYTES; // @{
    ensures \result ==> data[0] == 1 || data[0] == 2; // @{
    ensures \result ==> *count == map_word(data + 1); // @{
    ensures \result ==> 5 + 10 * *count <= size; // @{
    ensures \result && *count == 0 ==> size == 5; // @{
*/
static bool
map_count(const char *data, size_t size, uint32_t *count)
{
	if (size < property_map_header_size(0) ||
		size > GQL_PROPERTY_MAP_MAX_BYTES ||
		(data[0] != GQL_PROPERTY_MAP_V1 && data[0] != GQL_PROPERTY_MAP_V2))
		return false;
	*count = map_uint32(data + 1);
	return *count == 0 ? size == property_map_header_size(0) :
		*count <= (size - property_map_header_size(0)) /
		GQL_PROPERTY_MAP_MIN_ENTRY_BYTES;
}

/* map_count supplies the size bound. Validate each entry before reading it. */
/*@ logic char *map_entry_value_at{L}(char *data, integer index) =
      \let start = map_word(data + (5 + 4 * index));
      data + (start + 4 + map_word(data + start));
*/
// codeql[cpp/commented-out-code]
/*@ requires \valid_read(data + (0 .. size - 1)); // @{
    requires \valid(entry); // @{
    requires \separated(entry, data + (0 .. size - 1)); // @{
    requires 5 + 10 * count <= size <= GQL_PROPERTY_MAP_MAX_BYTES; // @{
    requires index < count; // @{
    assigns *entry; // @{
    ensures \let start = map_word(data + (5 + 4 * index)); // @{
            \let end = index + 1 < count ? map_word(data + (5 + 4 * (index + 1))) : size; // @{
            (5 + 4 * count <= start && (index > 0 || start == 5 + 4 * count) &&
             start + 4 < end <= size && 0 < map_word(data + start) < end - start - 4) ==> \result; // @{
    ensures \result ==> 5 + 4 * count <= map_word(data + (5 + 4 * index)); // @{
    ensures \result && index == 0 ==> map_word(data + 5) == 5 + 4 * count; // @{
    ensures \result && index + 1 < count ==> map_word(data + (5 + 4 * (index + 1))) <= size; // @{
    ensures \result ==> entry->name_size == map_word(data + map_word(data + (5 + 4 * index))); // @{
    ensures \result ==> entry->name_size > 0 && entry->value_size > 0; // @{
    ensures \result ==> entry->name == data + map_word(data + 5 + 4 * index) + 4; // @{
    ensures \result ==> entry->value == entry->name + entry->name_size; // @{
    ensures \result ==> entry->value == map_entry_value_at(data,index); // @{
    ensures \result ==> entry->value_size ==
        (index + 1 < count ? map_word(data + (5 + 4 * (index + 1))) : size) -
        map_word(data + (5 + 4 * index)) - 4 - entry->name_size; // @{
    ensures \result ==> \valid_read(entry->name + (0 .. entry->name_size - 1)); // @{
    ensures \result ==> \valid_read(entry->value + (0 .. entry->value_size - 1)); // @{
    ensures \result && index + 1 == count ==> entry->value + entry->value_size == data + size; // @{
    ensures \result && index + 1 < count ==>
        entry->value + entry->value_size == data + map_word(data + (5 + 4 * (index + 1))); // @{
*/
static bool
map_entry(const char *data, size_t size, uint32_t count, uint32_t index, GqlMapEntry *entry)
{
	size_t		header = property_map_header_size(count);
	size_t		start = map_uint32(data + property_map_header_size(index));
	uint32_t	next = index + 1;
	size_t		end = next < count ?
		map_uint32(data + property_map_header_size(next)) : size;

	// codeql[cpp/commented-out-code]
	/*@ assert next == index + 1; */
	// codeql[cpp/commented-out-code]
	/*@ assert next < count ==> end == map_word(data + (5 + 4 * next)); */
	if ((index == 0 ? start != header : start < header) ||
		end > size || end <= start || end - start <= sizeof(uint32_t))
		return false;
	entry->name_size = map_uint32(data + start);
	if (entry->name_size == 0 || entry->name_size >= end - start - sizeof(uint32_t))
		return false;
	entry->name = data + start + sizeof(uint32_t);
	entry->value = entry->name + entry->name_size;
	entry->value_size = end - start - sizeof(uint32_t) - entry->name_size;
	return true;
}

static const char property_map_null = '\0';

// codeql[cpp/commented-out-code]
/*@ requires \valid_read(entry); // @{
    requires entry->value_size == 1 ==> \valid_read(entry->value); // @{
    assigns \nothing; // @{
    ensures \result <==> entry->value_size == 1 && entry->value[0] == 0; // @{
*/
static bool
map_entry_is_null(const GqlMapEntry *entry)
{
	return entry->value_size == 1 && entry->value[0] == property_map_null;
}

#endif
