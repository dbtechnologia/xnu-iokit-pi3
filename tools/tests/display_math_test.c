/* Host test for iokit/BCM2837Display/BCM2837DisplayMath.h (VIDEO).
 * cc -I iokit/BCM2837Display -o /tmp/display_math_test tools/tests/display_math_test.c && /tmp/display_math_test */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "BCM2837DisplayMath.h"

/* struct set_plane, Linux drivers/gpu/drm/vc4/vc4_firmware_kms.c */
struct set_plane {
	uint8_t display, plane_id, vc_image_type;
	int8_t layer;
	uint16_t width, height, pitch, vpitch;
	uint32_t src_x, src_y, src_w, src_h;
	int16_t dst_x, dst_y;
	uint16_t dst_w, dst_h;
	uint8_t alpha, num_planes, is_vu, color_encoding;
	uint32_t planes[4];
	uint32_t transform;
};

int main(void)
{
	assert(sizeof(struct set_plane) == kPlaneWords * 4);

	/* the second buffer starts on a page at every size, with the firmware's pitch */
	for (uint32_t w = 320; w <= 2560; w += 2)
		for (uint32_t h = 200; h <= 1600; h += 7) {
			uint32_t pitch = (w * 4 + 63) & ~63u, row = bcm2837_back_row(h);
			assert(row >= h && row < h + 64 && ((uint64_t)row * pitch & 4095) == 0);
		}

	/* the pointer, everywhere around the edges, with and without overscan and scaling */
	BCM2837Rect screens[] = { { 0, 0, 1920, 1080 }, { 48, 32, 1824, 1016 }, { 0, 0, 1280, 720 } };
	for (int s = 0; s < 3; s++)
		for (int32_t x = -70; x <= 1990; x += 3)
			for (int32_t y = -70; y <= 1150; y += 5) {
				uint32_t words[kPlaneWords];
				struct set_plane p;
				BCM2837Rect r = screens[s];
				int part = bcm2837_cursor_plane(words, 0xc0123000u, 256, 24, 32, x, y, 1920, 1080, r, 7, 127);
				int inside = x > -24 && y > -32 && x < 1920 && y < 1080;

				memcpy(&p, words, sizeof(p));
				assert(p.plane_id == 7);
				assert((part != 0) == inside);
				if (!part) {
					assert(p.vc_image_type == 0);
					continue;
				}
				assert(p.vc_image_type == kPlaneARGB8888 && p.layer == 127 && p.alpha == 255);
				assert(p.num_planes == 1 && p.is_vu == 0 && p.planes[0] == 0xc0123000u);
				assert(p.width == 24 && p.height == 32 && p.pitch == 256);
				assert((p.src_x >> 16) + (p.src_w >> 16) <= 24 && (p.src_y >> 16) + (p.src_h >> 16) <= 32);
				assert(p.src_w && p.src_h && p.dst_w && p.dst_h);
				assert(p.dst_x >= r.x && p.dst_y >= r.y);
				assert(p.dst_x + p.dst_w <= r.x + (int32_t)r.w + 1 && p.dst_y + p.dst_h <= r.y + (int32_t)r.h + 1);
				if (s == 0 && part == 2)
					assert(p.dst_x == x && p.dst_y == y && p.dst_w == 24 && p.dst_h == 32);
			}

	/* a display list with the frame and the pointer, as the scaler keeps it */
	uint32_t list[64] = { 0 };
	list[10] = 0x40000000u | 7u << 24;       /* the frame: seven words */
	list[14] = 0xfe000000u;                  /* its address through one cache alias */
	list[17] = 0x40000000u | 8u << 24;       /* the pointer */
	list[21] = 0xc0123000u;
	list[25] = 0x80000000u;                  /* the end */
	list[30] = 0xc0555000u;                  /* another list's words */
	assert(bcm2837_list_reads(list, 10, 64, 0xfe000000u, 0x7e9000));
	assert(bcm2837_list_reads(list, 10, 64, 0xbe000000u, 0x7e9000));
	assert(bcm2837_list_reads(list, 10, 64, 0xc0123000u, 0x4000));
	assert(!bcm2837_list_reads(list, 10, 64, 0xfe7f8000u, 0x7e9000));
	assert(!bcm2837_list_reads(list, 10, 64, 0xc0555000u, 0x1000));
	/* rubbish ends the walk instead of running away */
	memset(list, 0xff, sizeof(list));
	assert(!bcm2837_list_reads(list, 0, 64, 0xc0000000u, 0x1000));
	memset(list, 0x40, sizeof(list));
	assert(!bcm2837_list_reads(list, 60, 64, 0xc0000000u, 0x1000));
	assert(!bcm2837_list_reads(list, 64, 64, 0xc0000000u, 0x1000));
	puts("display arithmetic: ok");
	return 0;
}
