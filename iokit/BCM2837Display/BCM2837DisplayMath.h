/*
 * The arithmetic of BCM2837Display, apart from IOKit so that
 * tools/tests/display_math_test.c runs it on the build machine.
 */
#ifndef _BCM2837DISPLAYMATH_H
#define _BCM2837DISPLAYMATH_H

#include <stdint.h>

typedef struct { int32_t x, y; uint32_t w, h; } BCM2837Rect;

/*
 * struct set_plane of Linux's vc4_firmware_kms.c (rpi-6.12.y), the value of
 * property tag 0x00048015, as words. Laid out by hand: the firmware reads 60
 * bytes at fixed places.
 */
enum { kPlaneWords = 15 };
enum { kPlaneARGB8888 = 43 /* VC_IMAGE_ARGB8888, vc_image_types.h */ };

/* the second buffer starts on a multiple of 64 rows: with the firmware's
 * pitch, a multiple of 64 bytes, that is a page boundary at every size */
static inline uint32_t
bcm2837_back_row(uint32_t height)
{
	return (height + 63u) & ~63u;
}

/*
 * A pointer image of w x h (row bytes `pitch`, at bus address `bus`) with its
 * corner at x,y of a framebuffer of fbW x fbH that the display shows in
 * `screen`. Fills the plane with the part that is inside. Returns 0 when
 * nothing is, 1 when part of it is and 2 when all of it is.
 */
static inline int
bcm2837_cursor_plane(uint32_t out[kPlaneWords], uint32_t bus, uint32_t pitch, uint32_t w, uint32_t h,
    int32_t x, int32_t y, uint32_t fbW, uint32_t fbH, BCM2837Rect screen, uint8_t plane, int8_t layer)
{
	int64_t left = x < 0 ? -(int64_t)x : 0, top = y < 0 ? -(int64_t)y : 0;
	int64_t right = (int64_t)x + w > fbW ? (int64_t)fbW - x : (int64_t)w;
	int64_t bottom = (int64_t)y + h > fbH ? (int64_t)fbH - y : (int64_t)h;
	uint32_t i;

	for (i = 0; i < kPlaneWords; i++)
		out[i] = 0;
	out[0] = (uint32_t)plane << 8;       /* display 0; a type of 0 removes the plane */
	if (w == 0 || h == 0 || fbW == 0 || fbH == 0 || right <= left || bottom <= top)
		return 0;

	uint32_t sw = (uint32_t)(right - left), sh = (uint32_t)(bottom - top);
	uint32_t dx = (uint32_t)(((uint64_t)(x + left) * screen.w) / fbW) + (uint32_t)screen.x;
	uint32_t dy = (uint32_t)(((uint64_t)(y + top) * screen.h) / fbH) + (uint32_t)screen.y;
	uint32_t dw = (uint32_t)(((uint64_t)sw * screen.w + fbW - 1) / fbW);
	uint32_t dh = (uint32_t)(((uint64_t)sh * screen.h + fbH - 1) / fbH);

	out[0] |= (uint32_t)kPlaneARGB8888 << 16 | (uint32_t)(uint8_t)layer << 24;
	out[1] = w | h << 16;                /* the image */
	out[2] = pitch;                      /* pitch, vpitch */
	out[3] = (uint32_t)left << 16;       /* the part shown, 16.16 */
	out[4] = (uint32_t)top << 16;
	out[5] = sw << 16;
	out[6] = sh << 16;
	out[7] = (dx & 0xffff) | dy << 16;   /* its place on the display */
	out[8] = (dw & 0xffff) | dh << 16;
	out[9] = 0xff | 1u << 8;             /* alpha, one plane, not vu, no colour encoding */
	out[10] = bus;
	return sw == w && sh == h ? 2 : 1;
}

/*
 * Whether the display list at `start` (words, bounded by `count`) reads from
 * [bus, bus + size). Entries are SCALER_CTL0 (END bit 31, VALID bit 30, SIZE
 * 29:24, Linux vc4_regs.h) and the words they announce; the pointer comes
 * after the position words. Bits 31:30 of an address are only its cache alias.
 */
static inline int
bcm2837_list_reads(volatile const uint32_t *words, uint32_t start, uint32_t count, uint32_t bus, uint32_t size)
{
	uint32_t at = start, entries = 0;

	while (at < count && entries++ < 64) {
		uint32_t ctl = words[at], length = (ctl >> 24) & 0x3f, i;

		if (ctl & 0x80000000u)
			return 0;
		if (length == 0 || !(ctl & 0x40000000u))
			return 0;
		for (i = 3; i < length && at + i < count; i++) {
			uint32_t address = words[at + i] & 0x3fffffffu;
			if (address >= (bus & 0x3fffffffu) && address - (bus & 0x3fffffffu) < size)
				return 1;
		}
		at += length;
	}
	return 0;
}

#endif
