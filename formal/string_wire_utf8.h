/* SPDX-License-Identifier: MIT */
#ifndef PGGQL_FORMAL_STRING_WIRE_UTF8_H
#define PGGQL_FORMAL_STRING_WIRE_UTF8_H
#ifdef GQL_WIRE_POSTGRES
extern int verify_utf8(const char *data, int length);
#else
static int
verify_utf8(const char *data, int length)
{
	unsigned char first = (unsigned char) data[0];
	int			width;

	if (first < 0xc2 || first > 0xf4)
		return -1;
	width = first < 0xe0 ? 2 : first < 0xf0 ? 3 : 4;
	if (length < width)
		return -1;
	for (int i = 1; i < width; i++)
	{
		unsigned char next = (unsigned char) data[i];

		if (next < 0x80 || next > 0xbf)
			return -1;
	}
	if ((first == 0xe0 && (unsigned char) data[1] < 0xa0) ||
		(first == 0xed && (unsigned char) data[1] > 0x9f) ||
		(first == 0xf0 && (unsigned char) data[1] < 0x90) ||
		(first == 0xf4 && (unsigned char) data[1] > 0x8f))
		return -1;
	return width;
}
#endif
#endif /* PGGQL_FORMAL_STRING_WIRE_UTF8_H */
